import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif
import XCTest
@testable import Corral

/// Regression suite for the 2026-12-12 infinite earlier-history spinner bug
/// (reproduced on `pi:0c2cf90d`: 12-message warmed/cached tail collapsing to
/// 1 tool capsule + 1 error line, where auto-`loadEarlier()` raced `start()`,
/// dropped the fetched page, and leaked `isLoadingHistory == true` forever).
@MainActor
final class ConversationLoadEarlierLifecycleTests: XCTestCase {
    private var scratch: URL!

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-load-earlier-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
    }

    override func tearDown() async throws {
        ConversationTailCache.flushPendingWrites()
        ConversationTailCache.directoryOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    private func makeClient() -> RemoteClient {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        _ = client.installPlaneForTesting(isControl: true)
        client.controlConfirmed = true
        return client
    }

    private func request(_ method: String, on client: RemoteClient, excluding excluded: Set<Int> = []) async throws -> Int {
        for _ in 0..<2_000 {
            if let id = client.pendingRequests.first(where: { !excluded.contains($0.key) && $0.value.method == method })?.key {
                return id
            }
            await Task.yield()
        }
        return try XCTUnwrap(
            client.pendingRequests.first(where: { !excluded.contains($0.key) && $0.value.method == method })?.key,
            "Missing request: \(method)"
        )
    }

    private func reply(_ id: Int, on client: RemoteClient, data: [String: Any]) {
        client.dispatch(["t": "res", "id": id, "ok": true, "d": data])
    }

    /// Seeds the exact `pi:0c2cf90d` tail shape: 11 consecutive tool-only turns
    /// (`seq 88..98`) followed by 1 terminal assistant error line (`seq 99`).
    private func seedShortToolHeavyTail(hostID: String, key: String, generation: Int = 42) {
        var messages: [RichMessage] = (88...98).map { seq in
            RichMessage(
                seq: seq,
                role: "assistant",
                text: nil,
                tools: [ToolCall(callID: "call-\(seq)", name: "bash", kind: "command", summary: "step \(seq)")]
            )
        }
        messages.append(
            RichMessage(
                seq: 99,
                role: "assistant",
                text: "Codex error: The usage limit has been reached",
                delivery: .sent
            )
        )
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: hostID,
            sessionKey: key,
            messages: messages,
            oldestSequence: 88,
            newestSequence: 99,
            hasMoreHistory: true,
            generation: generation,
            savedAt: Date()
        ))
    }

    private func wireMessages(seqs: ClosedRange<Int>) -> [[String: Any]] {
        seqs.map { seq in
            if seq == 5 {
                return ["seq": seq, "role": "user", "text": "快点落地实现啊"]
            }
            return [
                "seq": seq,
                "role": seq.isMultiple(of: 2) ? "assistant" : "user",
                "text": "History message \(seq)",
            ]
        }
    }

    /// Core state-layer regression: `loadEarlier()` triggered before `start()`
    /// (Mac's 16 ms history check vs 45 ms `MacPaneConnection` grace sleep, or
    /// iOS first geometry pass vs `.task`) must survive `start()`, apply the
    /// fetched page, clear `isLoadingHistory`, and leave further pagination working.
    func testLoadEarlierStartedBeforeStartCompletesAndClearsSpinner() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-race", key = "pi:0c2cf90d"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 42)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        XCTAssertEqual(store.messages.count, 12)
        XCTAssertEqual(store.oldestSequence, 88)
        XCTAssertTrue(store.hasMoreHistory)
        XCTAssertFalse(store.isLoadingHistory)

        // 1. Auto-load fires before `start()` (e.g. 16 ms vs 45 ms).
        let loadTask = Task { await store.loadEarlier() }
        let pageReq = try await request(WireProtocol.mSessionMessages, on: client)
        XCTAssertTrue(store.isLoadingHistory)

        // 2. `start()` runs while `session.messages` is still in flight.
        let startTask = Task { await store.start() }
        let watchReq = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watchReq, on: client, data: [
            "messages": [],
            "generation": 42,
            "oldest_seq": 99,
            "newest_seq": 99,
            "has_more": false,
            "resume": "replay",
        ])
        let promptsReq = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(promptsReq, on: client, data: ["prompts": []])
        await startTask.value

        // 3. The in-flight earlier page arrives after `start()` bumped `lifecycleRevision`.
        reply(pageReq, on: client, data: [
            "messages": wireMessages(seqs: 8...87),
            "generation": 42,
            "oldest_seq": 8,
            "newest_seq": 87,
            "has_more": true,
            "resume": "tail",
        ])
        await loadTask.value

        XCTAssertFalse(store.isLoadingHistory, "isLoadingHistory must never leak true after start() overlaps loadEarlier()")
        XCTAssertEqual(store.oldestSequence, 8, "In-flight earlier page must be applied rather than discarded by start()")
        XCTAssertEqual(store.messages.count, 92)
        XCTAssertTrue(store.hasMoreHistory)

        // 4. Subsequent pagination must remain unblocked and reach seq 1.
        let secondLoad = Task { await store.loadEarlier() }
        let secondReq = try await request(WireProtocol.mSessionMessages, on: client, excluding: [pageReq])
        reply(secondReq, on: client, data: [
            "messages": wireMessages(seqs: 1...7),
            "generation": 42,
            "oldest_seq": 1,
            "newest_seq": 7,
            "has_more": false,
            "resume": "tail",
        ])
        await secondLoad.value

        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertFalse(store.hasMoreHistory)
        XCTAssertEqual(store.messages.count, 99)
    }

    /// `stop()` must invalidate an in-flight `loadEarlier()` and clear `isLoadingHistory`,
    /// so a stale reply arriving after reopen cannot overwrite data or clear a new load's spinner.
    func testStopInvalidatesInFlightLoadEarlierWithoutClearingReplacementLoad() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-stop", key = "pi:stop-race"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 7)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)

        let staleLoad = Task { await store.loadEarlier() }
        let staleReq = try await request(WireProtocol.mSessionMessages, on: client)
        XCTAssertTrue(store.isLoadingHistory)

        let stopTask = Task { await store.stop() }
        let unwatchReq = try await request(WireProtocol.mSessionUnwatch, on: client)
        XCTAssertFalse(store.isLoadingHistory, "stop() must clear isLoadingHistory immediately")
        reply(unwatchReq, on: client, data: ["ok": true])
        await stopTask.value

        // Reopen the same store and start a fresh `loadEarlier()`.
        let startTask = Task { await store.start() }
        let watchReq = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watchReq, on: client, data: [
            "messages": [],
            "generation": 7,
            "oldest_seq": 99,
            "newest_seq": 99,
            "has_more": false,
            "resume": "replay",
        ])
        let promptsReq = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(promptsReq, on: client, data: ["prompts": []])
        await startTask.value

        let freshLoad = Task { await store.loadEarlier() }
        let freshReq = try await request(WireProtocol.mSessionMessages, on: client, excluding: [staleReq])
        XCTAssertTrue(store.isLoadingHistory)

        // Late reply for the pre-stop load must be ignored and must not clear the fresh spinner.
        reply(staleReq, on: client, data: [
            "messages": [["seq": 87, "role": "user", "text": "Stale page"]],
            "generation": 7,
            "oldest_seq": 87,
            "newest_seq": 87,
            "has_more": false,
        ])
        await staleLoad.value
        XCTAssertTrue(store.isLoadingHistory, "Stale pre-stop loadEarlier() must not clear the active replacement load")
        XCTAssertEqual(store.oldestSequence, 88)

        // Fresh load completes cleanly.
        reply(freshReq, on: client, data: [
            "messages": wireMessages(seqs: 1...87),
            "generation": 7,
            "oldest_seq": 1,
            "newest_seq": 87,
            "has_more": false,
        ])
        await freshLoad.value
        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertFalse(store.hasMoreHistory)
    }

    /// Dormant pane return: a Mac table's 16 ms check can call `loadEarlier()` while
    /// `hasStopped == true` (during `MacPaneConnection`'s 45 ms grace period).
    /// Deferring until `start()` fills the short viewport without deadlocking.
    func testLoadEarlierRequestedWhileStoppedRunsOnNextStart() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-dormant", key = "pi:dormant-return"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 9)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        let stopTask = Task { await store.stop() }
        let unwatchReq = try await request(WireProtocol.mSessionUnwatch, on: client)
        reply(unwatchReq, on: client, data: ["ok": true])
        await stopTask.value

        await store.loadEarlier()
        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertTrue(client.pendingRequests.isEmpty, "Stopped store must not send RPCs before start()")

        let startTask = Task { await store.start() }
        let watchReq = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watchReq, on: client, data: [
            "messages": [],
            "generation": 9,
            "oldest_seq": 99,
            "newest_seq": 99,
            "has_more": false,
            "resume": "replay",
        ])
        let promptsReq = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(promptsReq, on: client, data: ["prompts": []])

        // `start()` automatically dispatches the deferred earlier-history fill.
        let pageReq = try await request(WireProtocol.mSessionMessages, on: client)
        reply(pageReq, on: client, data: [
            "messages": wireMessages(seqs: 1...87),
            "generation": 9,
            "oldest_seq": 1,
            "newest_seq": 87,
            "has_more": false,
        ])
        await startTask.value

        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertFalse(store.hasMoreHistory)
        XCTAssertEqual(store.messages.count, 99)
    }

    /// Clicking an earlier prompt in Your prompts (`loadEarlier(through:)`) while an
    /// automatic `loadEarlier()` is already in flight must wait for the in-flight page
    /// and continue paging rather than failing immediately.
    func testPromptJumpLoadEarlierCoalescesWithInFlightAutoLoad() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-jump", key = "pi:jump-coalesce"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 11)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        let autoLoad = Task { await store.loadEarlier() }
        let firstReq = try await request(WireProtocol.mSessionMessages, on: client)
        XCTAssertTrue(store.isLoadingHistory)

        let jumpTask = Task { await store.loadEarlier(through: 5) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(
            client.pendingRequests.values.filter { $0.method == WireProtocol.mSessionMessages }.count,
            1,
            "Coalesced caller must wait for the in-flight page instead of sending a duplicate RPC"
        )

        reply(firstReq, on: client, data: [
            "messages": wireMessages(seqs: 10...87),
            "generation": 11,
            "oldest_seq": 10,
            "newest_seq": 87,
            "has_more": true,
        ])
        await autoLoad.value

        // Jump continues to the second page containing seq 5.
        let secondReq = try await request(WireProtocol.mSessionMessages, on: client, excluding: [firstReq])
        reply(secondReq, on: client, data: [
            "messages": wireMessages(seqs: 1...9),
            "generation": 11,
            "oldest_seq": 1,
            "newest_seq": 9,
            "has_more": false,
        ])
        let reached = await jumpTask.value
        XCTAssertTrue(reached)
        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertTrue(store.messages.contains { $0.seq == 5 && $0.text == "快点落地实现啊" })
    }

    /// A generation change reported by `session.messages` must clear `isLoadingHistory`
    /// and request a full snapshot catch-up so pagination is never stranded on an old generation.
    func testLoadEarlierGenerationMismatchClearsSpinnerAndTriggersFullCatchUp() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-gen", key = "pi:gen-mismatch"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 10)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        let loadTask = Task { await store.loadEarlier() }
        let pageReq = try await request(WireProtocol.mSessionMessages, on: client)

        reply(pageReq, on: client, data: [
            "messages": wireMessages(seqs: 1...10),
            "generation": 11,
            "oldest_seq": 1,
            "newest_seq": 10,
            "has_more": false,
        ])
        await loadTask.value
        XCTAssertFalse(store.isLoadingHistory)

        let catchUpWatch = try await request(WireProtocol.mSessionWatch, on: client)
        reply(catchUpWatch, on: client, data: [
            "messages": wireMessages(seqs: 1...12),
            "generation": 11,
            "oldest_seq": 1,
            "newest_seq": 12,
            "has_more": false,
            "resume": "tail",
        ])
        let promptsReq = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(promptsReq, on: client, data: ["prompts": []])
        for _ in 0..<200 where store.oldestSequence != 1 { await Task.yield() }
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertFalse(store.hasMoreHistory)
        XCTAssertFalse(store.isLoadingHistory)
    }

    /// If a concurrent snapshot already loaded older history (`oldestSequence == 1, hasMore == false`),
    /// an earlier `loadEarlier()` response covering a narrower window must not rewind cursors.
    func testConcurrentOlderTailDoesNotRewindOldestOrHasMore() async throws {
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-mono", key = "pi:monotonic"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 21)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        let loadTask = Task { await store.loadEarlier() }
        let pageReq = try await request(WireProtocol.mSessionMessages, on: client)

        let fullSnapshot = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": wireMessages(seqs: 1...99),
            "generation": 21,
            "oldest_seq": 1,
            "newest_seq": 99,
            "has_more": false,
            "resume": "tail",
        ])
        store.applySnapshot(fullSnapshot)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertFalse(store.hasMoreHistory)

        reply(pageReq, on: client, data: [
            "messages": wireMessages(seqs: 8...87),
            "generation": 21,
            "oldest_seq": 8,
            "newest_seq": 87,
            "has_more": true,
        ])
        await loadTask.value

        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertEqual(store.oldestSequence, 1, "Older cursor must not rewind from 1 back to 8")
        XCTAssertFalse(store.hasMoreHistory, "hasMoreHistory must stay false once seq 1 is loaded")
    }

#if os(iOS)
    /// View-layer regression on a real `UIWindow` + `ChatView`: mounting a short
    /// tool-heavy tail (`hasMoreHistory == true`) while `start()` runs 45 ms later
    /// must auto-load and render the earlier prompt with no stuck activity spinner.
    func testShortToolHeavyTailAutoLoadsEarlierWithoutStuckSpinnerInChatView() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let client = makeClient()
        defer { client.disconnect() }
        let hostID = "host-view", key = "pi:0c2cf90d-view"
        seedShortToolHeavyTail(hostID: hostID, key: key, generation: 55)

        let store = ConversationStore(sessionKey: key, client: client, live: true, hostID: hostID)
        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(store: store, runtimeID: "pi", sessionTitle: "排查 Xcode 内存占用过高")
                } composer: {
                    Color.clear.frame(height: 72)
                }
                .navigationTitle("排查 Xcode 内存占用过高")
                .navigationBarTitleDisplayMode(.inline)
            }
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }

        // Wait for ChatView's short-viewport auto-load to fire `session.messages`.
        let pageReq = try await request(WireProtocol.mSessionMessages, on: client)
        XCTAssertTrue(store.isLoadingHistory)

        // Now start() overlaps the in-flight `session.messages` just as in production.
        let startTask = Task { await store.start() }
        let watchReq = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watchReq, on: client, data: [
            "messages": [],
            "generation": 55,
            "oldest_seq": 99,
            "newest_seq": 99,
            "has_more": false,
            "resume": "replay",
        ])
        let promptsReq = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(promptsReq, on: client, data: ["prompts": []])
        await startTask.value

        reply(pageReq, on: client, data: [
            "messages": wireMessages(seqs: 1...87),
            "generation": 55,
            "oldest_seq": 1,
            "newest_seq": 87,
            "has_more": false,
        ])

        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if !store.isLoadingHistory && !store.hasMoreHistory && store.oldestSequence == 1 {
                let animatingSpinners = descendants(of: window)
                    .compactMap { $0 as? UIActivityIndicatorView }
                    .filter(\.isAnimating)
                if animatingSpinners.isEmpty { break }
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        XCTAssertFalse(store.isLoadingHistory, "ChatView must clear isLoadingHistory after overlapping start()")
        XCTAssertFalse(store.hasMoreHistory)
        XCTAssertEqual(store.oldestSequence, 1)
        let animatingSpinners = descendants(of: window)
            .compactMap { $0 as? UIActivityIndicatorView }
            .filter(\.isAnimating)
        XCTAssertTrue(animatingSpinners.isEmpty, "No ProgressView spinner may remain animating after earlier history finishes loading")
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
#endif
}
