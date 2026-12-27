import Foundation
import XCTest
@testable import Corral

@MainActor
final class ConversationPresentationTests: XCTestCase {
    private func client() -> RemoteClient {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        _ = client.installPlaneForTesting(isControl: true)
        client.controlConfirmed = true
        return client
    }

    private func request(_ method: String, on client: RemoteClient) async throws -> Int {
        for _ in 0..<2_000 {
            if let id = client.pendingRequests.first(where: { $0.value.method == method })?.key {
                return id
            }
            await Task.yield()
        }
        return try XCTUnwrap(client.pendingRequests.first(where: { $0.value.method == method })?.key,
                             "Missing request: \(method)")
    }

    private func reply(_ id: Int, on client: RemoteClient, data: [String: Any]) {
        client.dispatch(["t": "res", "id": id, "ok": true, "d": data])
    }

    private func finishSnapshot(on client: RemoteClient, text: String) async throws {
        let watch = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watch, on: client, data: [
            "messages": [
                ["seq": 1, "role": "user", "text": "Question"],
                ["seq": 2, "role": "assistant", "text": text],
            ],
            "generation": 1, "oldest_seq": 1, "newest_seq": 2,
            "has_more": false, "resume": "tail",
        ])
        let prompts = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(prompts, on: client, data: ["prompts": []])
    }

    private func present(_ owner: ConversationPresentation, client: RemoteClient, key: String = "pi:test") -> ConversationStore {
        owner.present(sessionKey: key, hostID: "", client: client, live: true, attention: .none)
    }

    private func waitForLoaded(_ store: ConversationStore) async {
        for _ in 0..<2_000 where store.isLoading { await Task.yield() }
        XCTAssertFalse(store.isLoading)
    }

    func testRenderingTaskCancellationKeepsInitialSnapshotAndAssistantEvents() async throws {
        let client = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); client.disconnect() }
        let render = Task {
            _ = present(owner, client: client)
            while !Task.isCancelled { await Task.yield() }
        }
        _ = try await request(WireProtocol.mSessionWatch, on: client)
        render.cancel()
        await render.value
        let store = try XCTUnwrap(owner.store)
        XCTAssertTrue(store.isLoading)
        try await finishSnapshot(on: client, text: "Initial assistant reply")
        await waitForLoaded(store)
        XCTAssertEqual(store.messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(store.messages.last?.text, "Initial assistant reply")

        client.dispatch(["t": "evt", "c": "session:pi:test", "d": [
            "messages": [["seq": 3, "role": "assistant", "text": "Live assistant reply"]],
        ]])
        for _ in 0..<2_000 where store.messages.count < 3 { await Task.yield() }
        XCTAssertEqual(store.messages.last?.text, "Live assistant reply")
        XCTAssertEqual(store.timelineItems.count, 3)
    }

    func testSameSelectionReusesStoreAndDoesNotRestartWatch() async throws {
        let client = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); client.disconnect() }
        let first = present(owner, client: client, key: "claude:test")
        try await finishSnapshot(on: client, text: "Claude reply")
        await waitForLoaded(first)
        let requestID = client.nextRequestID
        let again = present(owner, client: client, key: "claude:test")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(first === again)
        XCTAssertEqual(client.nextRequestID, requestID)
        XCTAssertEqual(again.messages.last?.text, "Claude reply")
    }

    func testReturningToSameKeyWaitsForOldUnwatch() async throws {
        let client = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); client.disconnect() }
        let old = present(owner, client: client)
        let oldWatch = try await request(WireProtocol.mSessionWatch, on: client)
        owner.dismiss()
        let replacement = present(owner, client: client)
        XCTAssertFalse(old === replacement)
        let unwatch = try await request(WireProtocol.mSessionUnwatch, on: client)
        XCTAssertFalse(client.pendingRequests.values.contains { $0.method == WireProtocol.mSessionWatch })
        // A delayed response from the old detail must never populate its replacement.
        reply(oldWatch, on: client, data: ["messages": [["seq": 1, "role": "assistant", "text": "Stale"]]])
        XCTAssertTrue(replacement.messages.isEmpty)
        reply(unwatch, on: client, data: [:])
        try await finishSnapshot(on: client, text: "Replacement reply")
        await waitForLoaded(replacement)
        XCTAssertEqual(replacement.messages.last?.text, "Replacement reply")
        XCTAssertEqual(old.messages.count, 0)
    }

    func testClientReplacementRebindsSameSelectedSession() async throws {
        let oldClient = client(), newClient = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); oldClient.disconnect(); newClient.disconnect() }
        let first = present(owner, client: oldClient)
        try await finishSnapshot(on: oldClient, text: "Before reconnect")
        await waitForLoaded(first)
        let replacement = present(owner, client: newClient)
        XCTAssertFalse(first === replacement)
        XCTAssertTrue(replacement.boundClient === newClient)
        let unwatch = try await request(WireProtocol.mSessionUnwatch, on: oldClient)
        XCTAssertTrue(newClient.pendingRequests.isEmpty)
        reply(unwatch, on: oldClient, data: [:])
        try await finishSnapshot(on: newClient, text: "After reconnect")
        await waitForLoaded(replacement)
        XCTAssertEqual(replacement.messages.last?.text, "After reconnect")
    }

    func testDifferentSessionCannotReceivePreviousSessionsHistory() async throws {
        let client = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); client.disconnect() }
        let first = present(owner, client: client, key: "claude:first")
        try await finishSnapshot(on: client, text: "First reply")
        await waitForLoaded(first)
        let second = present(owner, client: client, key: "pi:second")
        let unwatch = try await request(WireProtocol.mSessionUnwatch, on: client)
        XCTAssertTrue(second.messages.isEmpty)
        reply(unwatch, on: client, data: [:])
        try await finishSnapshot(on: client, text: "Second reply")
        await waitForLoaded(second)
        XCTAssertEqual(first.messages.last?.text, "First reply")
        XCTAssertEqual(second.messages.last?.text, "Second reply")
        owner.dismiss()
        let finalUnwatch = try await request(WireProtocol.mSessionUnwatch, on: client)
        reply(finalUnwatch, on: client, data: [:])
        XCTAssertNil(owner.store)
        for _ in 0..<2_000 where client.diagnosticState.subscriptions > 0 { await Task.yield() }
        XCTAssertEqual(client.diagnosticState.subscriptions, 0)
    }

    func testRecentUnreadPreviewWarmsCanonicalBodyBeforeTheDetailWatchReplies() async throws {
        let client = client(), owner = ConversationPresentation()
        let hostID = "test-\(UUID())", key = "pi:preview"
        let previousRoot = ConversationTailCache.directoryOverride
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(hostID)
        ConversationTailCache.directoryOverride = directory
        defer {
            owner.dismiss()
            client.disconnect()
            ConversationTailCache.flushPendingWrites()
            ConversationTailCache.directoryOverride = previousRoot
            try? FileManager.default.removeItem(at: directory)
        }
        ConversationTailCache.save(ConversationHistoryBudget.snapshot(
            hostID: hostID, sessionKey: key,
            messages: [RichMessage(seq: 1, role: "assistant", text: "Previous result", delivery: .sent)],
            hasMoreHistory: false, generation: 16
        ))
        let hint = SessionSummary(key: key, mtime: Date().timeIntervalSince1970,
                                  attention: .unread, lastAgent: "New result")
        client.warmRecentConversationTail([hint])
        XCTAssertTrue(client.pendingRequests.isEmpty, "Do not prefetch on the control plane")
        _ = client.installPlaneForTesting(isControl: false)
        client.dataPlaneConfirmed = true
        client.warmRecentConversationTail([hint])
        let warmRequest = try await request(WireProtocol.mSessionMessages, on: client)
        XCTAssertEqual(client.diagnosticState.subscriptions, 0, "A list hint must not start a conversation watch")
        reply(warmRequest, on: client, data: [
            "messages": [["seq": 2, "role": "assistant", "text": "New result, with the full answer"]],
            "generation": 16, "oldest_seq": 2, "newest_seq": 2, "has_more": true,
        ])
        let deadline = ContinuousClock.now + .seconds(1)
        while client.conversationTailWarmup.page(for: key) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(ConversationTailCache.load(hostID: hostID, sessionKey: key)?.newestSequence, 1,
                       "Speculation must not overwrite the persistent browsing cache")
        let store = owner.present(sessionKey: key, hostID: hostID, client: client, live: false, attention: .unread)
        XCTAssertEqual(store.timelineItems.count, 2)
        XCTAssertEqual(store.messages.map(\.text), ["Previous result", "New result, with the full answer"],
                       "First render must have the canonical body before the detail RPC starts")
        let watch = try await request(WireProtocol.mSessionWatch, on: client)
        XCTAssertEqual(store.messages.last?.text, "New result, with the full answer")
        reply(watch, on: client, data: [
            "messages": [["seq": 1, "role": "assistant", "text": "Previous result"]],
            "generation": 16, "oldest_seq": 1, "newest_seq": 1, "resume": "tail",
        ])
        let prompts = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(prompts, on: client, data: ["prompts": []])
        XCTAssertEqual(store.messages.last?.text, "New result, with the full answer", "A slower reply must not rewind the tail")
        store.applySnapshot(try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [["seq": 1, "role": "assistant", "text": "Replacement history"]],
            "generation": 17, "oldest_seq": 1, "newest_seq": 1, "resume": "tail",
        ]))
        XCTAssertEqual(store.messages.map(\.text), ["Replacement history"])
        owner.dismiss()
        let unwatch = try await request(WireProtocol.mSessionUnwatch, on: client)
        reply(unwatch, on: client, data: [:])
    }

    func testSpeculativeTailCannotReplaceNewerCachedGeneration() async throws {
        let client = client()
        defer { client.disconnect() }
        let previousRoot = ConversationTailCache.directoryOverride
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ConversationTailCache.directoryOverride = directory
        defer {
            ConversationTailCache.flushPendingWrites()
            ConversationTailCache.directoryOverride = previousRoot
            try? FileManager.default.removeItem(at: directory)
        }
        let key = "pi:replaced", hostID = "test-host"
        ConversationTailCache.save(ConversationHistoryBudget.snapshot(
            hostID: hostID, sessionKey: key,
            messages: [RichMessage(seq: 1, role: "assistant", text: "Current history", delivery: .sent)],
            hasMoreHistory: false, generation: 18
        ))
        let hint = SessionSummary(key: key, mtime: Date().timeIntervalSince1970,
                                  attention: .unread, lastAgent: "Previous generation")
        client.conversationTailWarmup.offer([hint]) { _, _ in
            try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
                "messages": [["seq": 20, "role": "assistant", "text": "Previous generation"]],
                "generation": 17, "oldest_seq": 20, "newest_seq": 20,
            ])
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while client.conversationTailWarmup.page(for: key) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNotNil(client.conversationTailWarmup.page(for: key))
        let store = ConversationStore(sessionKey: key, client: client, live: false, hostID: hostID)
        XCTAssertEqual(store.messages.map(\.text), ["Current history"])
        client.disconnect()
        XCTAssertNil(client.conversationTailWarmup.page(for: key))
    }

#if DEBUG
    @MainActor private final class SnapshotApplyGate {
        var entered = false
        private var continuation: CheckedContinuation<Void, Never>?

        func wait() async {
            entered = true
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private func streamSnapshot(_ text: String, revision: Int) -> [String: Any] {
        ["messages": [], "generation": 1, "oldest_seq": 0, "newest_seq": 0,
         "active_streams": [["stream_id": "answer", "rev": revision, "text": text,
                             "after_seq": 0, "complete": false]]]
    }

    func testWatchAppliesBeforeLaterStreamEventOnBothPlanes() async throws {
        for useDataPlane in [false, true] {
            let client = client()
            if useDataPlane {
                _ = client.installPlaneForTesting(isControl: false)
                client.dataPlaneConfirmed = true
            }
            let key = "codex:watch-order-\(useDataPlane)"
            let store = ConversationStore(sessionKey: key, client: client, live: true)
            let gate = SnapshotApplyGate()
            store.beforeSnapshotApplyForTesting = { await gate.wait() }
            let start = Task { await store.start() }
            defer { gate.release(); start.cancel(); client.disconnect() }
            let watch = try await request(WireProtocol.mSessionWatch, on: client)
            reply(watch, on: client, data: streamSnapshot("A", revision: 1))
            for _ in 0..<2_000 where !gate.entered { await Task.yield() }
            XCTAssertTrue(gate.entered)

            client.dispatch(["t": "evt", "c": "session:\(key)", "d": [
                "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 2, "delta": "B",
            ]])
            for _ in 0..<100 { await Task.yield() }
            XCTAssertTrue(store.streamingDrafts.isEmpty, "Live data must wait for its watch baseline")
            store.beforeSnapshotApplyForTesting = nil
            gate.release()
            for _ in 0..<2_000 where store.streamingDrafts.first?.text != "AB" { await Task.yield() }
            XCTAssertEqual(store.streamingDrafts.first?.text, "AB", "The later delta must not be lost")
        }
    }

    func testSupersededWatchResponseRequestsFreshBaseline() async throws {
        let client = client()
        let key = "codex:overlapping-watches"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let start = Task { await store.start() }
        defer { start.cancel(); client.disconnect() }
        let first = try await request(WireProtocol.mSessionWatch, on: client)
        client.notifyReadyHandlers()
        for _ in 0..<2_000 where client.pendingRequests.values.filter({ $0.method == WireProtocol.mSessionWatch }).count < 2 {
            await Task.yield()
        }
        let second = try XCTUnwrap(client.pendingRequests.first(where: {
            $0.key != first && $0.value.method == WireProtocol.mSessionWatch
        })?.key)
        reply(second, on: client, data: streamSnapshot("A", revision: 1))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "A" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "A")
        let prompts = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(prompts, on: client, data: ["prompts": []])

        // The older request can be processed later on the server, and its
        // baseline can already include text absent from the accepted response.
        reply(first, on: client, data: streamSnapshot("AB", revision: 2))
        let recovery = try await request(WireProtocol.mSessionWatch, on: client)
        XCTAssertNotEqual(recovery, first)
        XCTAssertNotEqual(recovery, second)
        reply(recovery, on: client, data: streamSnapshot("AB", revision: 2))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "AB" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "AB")
    }

    func testSupersededWatchResponseWaitsForActiveBaselineBeforeRecovery() async throws {
        let client = client()
        let key = "codex:overlapping-watches-deferred"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let start = Task { await store.start() }
        defer { start.cancel(); client.disconnect() }
        let first = try await request(WireProtocol.mSessionWatch, on: client)
        client.notifyReadyHandlers()
        for _ in 0..<2_000 where client.pendingRequests.values.filter({ $0.method == WireProtocol.mSessionWatch }).count < 2 {
            await Task.yield()
        }
        let second = try XCTUnwrap(client.pendingRequests.first(where: {
            $0.key != first && $0.value.method == WireProtocol.mSessionWatch
        })?.key)
        reply(first, on: client, data: streamSnapshot("A", revision: 1))
        for _ in 0..<100 { await Task.yield() }
        let pending = client.pendingRequests.filter { $0.value.method == WireProtocol.mSessionWatch }
        XCTAssertEqual(Array(pending.keys), [second], "Recovery must not supersede the active watch")
        reply(second, on: client, data: streamSnapshot("AB", revision: 2))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "AB" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "AB")
        let prompts = try await request(WireProtocol.mSessionPrompts, on: client)
        reply(prompts, on: client, data: ["prompts": []])
        let recovery = try await request(WireProtocol.mSessionWatch, on: client)
        XCTAssertNotEqual(recovery, first)
        XCTAssertNotEqual(recovery, second)
        reply(recovery, on: client, data: streamSnapshot("ABC", revision: 3))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "ABC" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "ABC")
    }

    func testPreResponseNewerDeltaRequestsFreshSnapshot() async throws {
        let client = client()
        let key = "codex:watch-pre-response-delta"
        let channel = "session:\(key)"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let gate = SnapshotApplyGate()
        store.beforeSnapshotApplyForTesting = { await gate.wait() }
        let start = Task { await store.start() }
        defer { gate.release(); start.cancel(); client.disconnect() }
        let first = try await request(WireProtocol.mSessionWatch, on: client)
        let subscriber = try XCTUnwrap(client.channelSubscribers[channel]?.values.first)
        // Older hosts can send a newer delta after snapshot capture but before
        // writing the response. It must trigger recovery, not be discarded.
        client.dispatch(["t": "evt", "c": channel, "d": [
            "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 2, "delta": "B",
        ]])
        for _ in 0..<2_000 where subscriber.retentionDepth.events != 0 { await Task.yield() }
        XCTAssertEqual(subscriber.retentionDepth.events, 0)
        reply(first, on: client, data: streamSnapshot("A", revision: 1))
        for _ in 0..<2_000 where !gate.entered { await Task.yield() }
        XCTAssertTrue(gate.entered)
        store.beforeSnapshotApplyForTesting = nil
        gate.release()
        let recovery = try await request(WireProtocol.mSessionWatch, on: client)
        reply(recovery, on: client, data: streamSnapshot("AB", revision: 2))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "AB" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "AB")
    }

    func testPreResponseClearDoesNotEraseWatchSnapshot() async throws {
        let client = client()
        let key = "codex:watch-clear"
        let channel = "session:\(key)"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let gate = SnapshotApplyGate()
        store.beforeSnapshotApplyForTesting = { await gate.wait() }
        let start = Task { await store.start() }
        defer { gate.release(); start.cancel(); client.disconnect() }
        let watch = try await request(WireProtocol.mSessionWatch, on: client)
        let subscriber = try XCTUnwrap(client.channelSubscribers[channel]?.values.first)
        client.dispatch(["t": "evt", "c": channel, "d": [
            "kind": "stream", "stream_id": "answer", "op": "clear",
        ]])
        for _ in 0..<2_000 where subscriber.retentionDepth.events != 0 { await Task.yield() }
        XCTAssertEqual(subscriber.retentionDepth.events, 0)
        reply(watch, on: client, data: streamSnapshot("Current", revision: 1))
        for _ in 0..<2_000 where !gate.entered { await Task.yield() }
        XCTAssertTrue(gate.entered)
        store.beforeSnapshotApplyForTesting = nil
        gate.release()
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "Current" { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "Current", "An old clear must not erase the new baseline")
    }

    func testEventDecodedBeforeRewatchCannotClearNewBaseline() async throws {
        let client = client()
        let key = "codex:decoding-rewatch"
        let channel = "session:\(key)"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let start = Task { await store.start() }
        let gate = SnapshotApplyGate()
        defer { gate.release(); start.cancel(); client.disconnect() }
        let first = try await request(WireProtocol.mSessionWatch, on: client)
        reply(first, on: client, data: streamSnapshot("Old", revision: 1))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "Old" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "Old")

        store.beforeRawEventApplyForTesting = { await gate.wait() }
        let raw = try WireMessage.dumps(WireMessage.event(channel: channel, data: [
            "kind": "stream", "stream_id": "answer", "op": "clear",
        ]))
        let header = try JSONDecoder().decode(WireFrameEnvelopeHeader.self, from: raw)
        client.dispatch(WireResponseBox(rawData: raw, header: header))
        for _ in 0..<2_000 where !gate.entered { await Task.yield() }
        XCTAssertTrue(gate.entered)
        client.notifyReadyHandlers()
        let rewatch = try await request(WireProtocol.mSessionWatch, on: client)
        reply(rewatch, on: client, data: streamSnapshot("Current", revision: 1))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "Current" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "Current")
        store.beforeRawEventApplyForTesting = nil
        gate.release()
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "Current", "Old decoded frames must not cross the rewatch boundary")
    }

    func testMergedDeltaOverlappingWatchSnapshotRequestsFreshBaseline() async throws {
        let client = client()
        let key = "codex:watch-overlap"
        let channel = "session:\(key)"
        let store = ConversationStore(sessionKey: key, client: client, live: true)
        let gate = SnapshotApplyGate()
        store.beforeSnapshotApplyForTesting = { await gate.wait() }
        let start = Task { await store.start() }
        defer { gate.release(); start.cancel(); client.disconnect() }
        let watch = try await request(WireProtocol.mSessionWatch, on: client)
        reply(watch, on: client, data: streamSnapshot("AB", revision: 2))
        for _ in 0..<2_000 where !gate.entered { await Task.yield() }
        XCTAssertTrue(gate.entered)

        // Park the consumer on one event, then deliver a server-merged delta
        // whose revision interval overlaps the still-unapplied snapshot.
        client.dispatch(["t": "evt", "c": channel, "d": ["kind": "attention", "attention": "working"]])
        let subscriber = try XCTUnwrap(client.channelSubscribers[channel]?.values.first)
        for _ in 0..<2_000 where subscriber.retentionDepth.events != 0 { await Task.yield() }
        XCTAssertEqual(subscriber.retentionDepth.events, 0)
        client.dispatch(["t": "evt", "c": channel, "d": [
            "kind": "stream", "stream_id": "answer", "op": "delta", "first_rev": 2, "rev": 3, "delta": "BC",
        ]])
        XCTAssertEqual(subscriber.retentionDepth.events, 1)
        store.beforeSnapshotApplyForTesting = nil
        gate.release()
        let recoveryWatch = try await request(WireProtocol.mSessionWatch, on: client)
        XCTAssertEqual(store.streamingDrafts.first?.text, "AB", "An overlapping batch must never produce ABBC")
        reply(recoveryWatch, on: client, data: streamSnapshot("ABC", revision: 3))
        for _ in 0..<2_000 where store.streamingDrafts.first?.text != "ABC" { await Task.yield() }
        XCTAssertEqual(store.streamingDrafts.first?.text, "ABC")
    }
#endif

    func testInitialWatchSelfHealsOnHostStartingError() async throws {
        let client = client(), owner = ConversationPresentation()
        defer { owner.dismiss(); client.disconnect() }
        let store = present(owner, client: client, key: "codex:starting")
        let firstWatch = try await request(WireProtocol.mSessionWatch, on: client)
        client.dispatch([
            "t": "res",
            "id": firstWatch,
            "ok": false,
            "e": [
                "code": "unavailable",
                "message": "The development machine is still starting up. Please try again in a moment",
            ],
        ])
        for _ in 0..<40 { await Task.yield() }
        XCTAssertNil(store.loadError, "Recoverable startup errors must not surface a load failure screen")
        XCTAssertTrue(store.isLoading)

        let deadline = ContinuousClock.now + .seconds(2)
        while !client.pendingRequests.values.contains(where: { $0.method == WireProtocol.mSessionWatch }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await finishSnapshot(on: client, text: "Recovered after host startup")
        await waitForLoaded(store)
        XCTAssertNil(store.loadError)
        XCTAssertEqual(store.messages.last?.text, "Recovered after host startup")
    }

#if DEBUG
    @MainActor private final class MarkReadProbe {
        var attempts: [String] = []
        var shouldFail = true
    }

    func testMarkReadRetriesAfterTransientFailureAndFlushesOnReconnect() async throws {
        let client = client()
        defer { client.disconnect() }
        let store = ConversationStore(sessionKey: "antigravity:retry-read", client: client, live: true, attention: .unread)
        let probe = MarkReadProbe()
        store.markReadRequestForTesting = { key in
            probe.attempts.append(key)
            if probe.shouldFail {
                throw URLError(.networkConnectionLost)
            }
        }

        await store.markRead()
        XCTAssertEqual(probe.attempts, ["antigravity:retry-read"])
        XCTAssertTrue(store.hasPendingMarkRead, "Failed markRead must remain pending for retry")

        // Reconnect / ready flush must retry and clear pending state.
        probe.shouldFail = false
        let repull = Task { await store.repullAfterReconnect() }
        try await finishSnapshot(on: client, text: "Reconnected reply")
        await repull.value

        XCTAssertEqual(probe.attempts, ["antigravity:retry-read", "antigravity:retry-read"])
        XCTAssertFalse(store.hasPendingMarkRead, "Successful reconnect flush must clear pending markRead")
    }

    func testMarkReadQueuedWhileNotReadyFlushesOnReconnect() async throws {
        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        defer { client.disconnect() }
        // Client is not ready yet: markRead() must queue instead of dropping silently.
        let store = ConversationStore(sessionKey: "claude:wake-read", client: client, live: false, attention: .unread)
        await store.markRead()
        XCTAssertTrue(store.hasPendingMarkRead)
        XCTAssertTrue(client.pendingRequests.isEmpty)

        // Once the plane connects and repullAfterReconnect runs, session.markRead is sent.
        _ = client.installPlaneForTesting(isControl: true)
        client.controlConfirmed = true
        let repull = Task { await store.repullAfterReconnect() }
        let readReq = try await request(WireProtocol.mSessionMarkRead, on: client)
        reply(readReq, on: client, data: ["marked": true, "attention": "none"])
        try await finishSnapshot(on: client, text: "After wake")
        await repull.value

        XCTAssertFalse(store.hasPendingMarkRead)
    }

    func testMarkReadReSendsForCanonicalKeyAfterSessionPromotion() async throws {
        let client = client()
        defer { client.disconnect() }
        let store = ConversationStore(sessionKey: "codex:provisional-1", client: client, live: true, attention: .unread)
        var sentKeys: [String] = []
        let gate = SnapshotApplyGate()
        store.markReadRequestForTesting = { key in
            sentKeys.append(key)
            if key == "codex:provisional-1" {
                await gate.wait()
            }
        }

        let first = Task { await store.markRead() }
        for _ in 0..<2_000 where !gate.entered { await Task.yield() }
        XCTAssertEqual(sentKeys, ["codex:provisional-1"])

        // While the provisional markRead is in flight, promote to canonical key.
        store.promoteSessionKey(to: "codex:canonical-1")
        gate.release()
        await first.value

        for _ in 0..<2_000 where sentKeys.count < 2 { await Task.yield() }
        XCTAssertEqual(sentKeys, ["codex:provisional-1", "codex:canonical-1"])
        XCTAssertFalse(store.hasPendingMarkRead)
    }
#endif
}
