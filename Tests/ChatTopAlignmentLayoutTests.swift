#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import Corral

@MainActor
final class ChatTopAlignmentLayoutTests: XCTestCase {
    func testEdgeFollowAllowedOnlyWhenTranscriptOverflows() {
        XCTAssertFalse(ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: 200, containerHeight: 600))
        XCTAssertFalse(ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: 600, containerHeight: 600))
        XCTAssertTrue(ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: 800, containerHeight: 600))
        XCTAssertFalse(ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: 0, containerHeight: 600))
        XCTAssertFalse(ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: 200, containerHeight: 0))
    }

    /// WeChat-style: a two-bubble transcript rests at the top and the empty
    /// space stays below — never a giant blank band above the first bubble.
    func testShortTranscriptRestsAtTopWithEmptySpaceBelow() async throws {
        try await assertShortTranscriptRestsAtTop(live: false)
    }

    func testAsyncShortWorkingTranscriptRestsAtTop() async throws {
        try await assertShortTranscriptRestsAtTop(live: true)
    }

    private func assertShortTranscriptRestsAtTop(live: Bool) async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-top-align-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        let snapshot = ConversationTailSnapshot(
                hostID: "layout-host",
                sessionKey: "pi:top-align-layout",
                messages: [
                    RichMessage(seq: 40, role: "user", text: "Top aligned first bubble.", delivery: .sent),
                    RichMessage(seq: 41, role: "assistant", text: "Short reply.", delivery: .sent),
                ],
                oldestSequence: 40,
                newestSequence: 41,
                hasMoreHistory: false,
                generation: 1,
                savedAt: Date()
            )
        if !live { ConversationTailCache.save(snapshot) }
        let store = ConversationStore(
            sessionKey: "pi:top-align-layout",
            client: nil,
            live: live,
            attention: live ? .working : .none,
            hostID: "layout-host"
        )

        var targetID: String?
        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(store: store, scrollToMessageID: Binding(
                        get: { targetID },
                        set: { targetID = $0 }
                    ))
                } composer: {
                    Color.clear.frame(height: 72)
                }
                .navigationTitle("Top alignment layout")
                .navigationBarTitleDisplayMode(.inline)
            }
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }

        if live {
            // Mount empty first, then let a live snapshot introduce the bubbles
            // and Working cue together, as on the real open path.
            try await Task.sleep(for: .milliseconds(100))
            ConversationTailCache.save(snapshot)
            store.loadPersistedTail()
        }

        let deadline = Date().addingTimeInterval(8)
        var message: UIView?
        while Date() < deadline {
            message = descendants(of: window).compactMap { $0 as? UITextView }.first {
                !$0.isEditable && $0.text.contains("Top aligned first bubble")
            }
            if message != nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        try await Task.sleep(for: .milliseconds(400))
        let firstMessage = try XCTUnwrap(message)
        let scroll = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UIScrollView }
            .first(where: { !($0 is UITextView) }))
        let viewport = scroll.convert(scroll.bounds, to: window)
        let messageRect = firstMessage.convert(firstMessage.bounds, to: window)
        let expectedTop = viewport.minY + scroll.adjustedContentInset.top
            + MessageBubbleLayout.bubbleVerticalPadding / 2
        XCTAssertEqual(
            messageRect.minY, expectedTop, accuracy: Space.base,
            "Short bubbles must sit at the viewport's top inset, including live asynchronous entry"
        )
        XCTAssertEqual(
            scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 2,
            "A short transcript must keep its top offset instead of an explicit latest-item offset"
        )
    }

    /// Opening a long transcript whose rows vary wildly in height (long replies
    /// next to one-line prompts) must settle on the real last line: the lazy
    /// stack's first bottom landing uses estimated row heights, and the
    /// 2026-10-05 defect left a blank band under the latest message.
    func testLongMixedTranscriptOpensOnTrueBottom() async throws {
        try await assertLongTranscriptOpensOnTrueBottom(asyncArrival: false, widthChange: false)
    }

    func testAsyncLongTranscriptOpensOnTrueBottom() async throws {
        try await assertLongTranscriptOpensOnTrueBottom(asyncArrival: true, widthChange: false)
    }

    /// A Mac split pane is resized while it opens (another pane joins), so every
    /// realized row reflows after the first bottom landing.
    func testLongTranscriptStaysOnTrueBottomAcrossWidthChange() async throws {
        try await assertLongTranscriptOpensOnTrueBottom(asyncArrival: false, widthChange: true)
    }

    private func assertLongTranscriptOpensOnTrueBottom(asyncArrival: Bool, widthChange: Bool) async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-open-bottom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        let longReply = (1...24).map { "- Line \($0) of a long reply that wraps across the bubble width." }
            .joined(separator: "\n")
        var messages: [RichMessage] = []
        for index in 0..<60 {
            let seq = 100 + index * 2
            messages.append(RichMessage(seq: seq, role: "user", text: "Short \(index)", delivery: .sent))
            let reply = index.isMultiple(of: 3) ? longReply : "Ok \(index)."
            messages.append(RichMessage(seq: seq + 1, role: "assistant", text: reply, delivery: .sent))
        }
        let lastSeq = 100 + 60 * 2
        messages.append(RichMessage(
            seq: lastSeq, role: "assistant",
            text: "## Summary\n\n\(longReply)\n\nFinal bottom marker line.",
            delivery: .sent
        ))
        let snapshot = ConversationTailSnapshot(
            hostID: "layout-host",
            sessionKey: "pi:open-bottom-layout",
            messages: messages,
            oldestSequence: 100,
            newestSequence: lastSeq,
            hasMoreHistory: false,
            generation: 1,
            savedAt: Date()
        )
        if !asyncArrival { ConversationTailCache.save(snapshot) }
        let store = ConversationStore(
            sessionKey: "pi:open-bottom-layout",
            client: nil,
            live: false,
            attention: .none,
            hostID: "layout-host"
        )

        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(store: store)
                } composer: {
                    Color.clear.frame(height: 72)
                }
                .navigationTitle("Open bottom layout")
                .navigationBarTitleDisplayMode(.inline)
            }
        )
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        if asyncArrival {
            try await Task.sleep(for: .milliseconds(100))
            ConversationTailCache.save(snapshot)
            store.loadPersistedTail()
        }

        let deadline = Date().addingTimeInterval(8)
        var marker: UIView?
        while Date() < deadline {
            marker = finalMarker(in: window)
            if marker != nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        if widthChange {
            try await Task.sleep(for: .milliseconds(300))
            let full = window.bounds
            for width in stride(from: full.width, through: full.width * 0.6, by: -full.width * 0.05) {
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: full.height)
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(300))
            for width in stride(from: full.width * 0.6, through: full.width, by: full.width * 0.05) {
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: full.height)
                try await Task.sleep(for: .milliseconds(16))
            }
            host.view.frame = full
        }
        try await Task.sleep(for: .milliseconds(800))
        let lastMessage = try XCTUnwrap(finalMarker(in: window), "The latest message must be on screen after opening")
        let scroll = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UIScrollView }
            .first(where: { !($0 is UITextView) }))
        let viewport = scroll.convert(scroll.bounds, to: window)
        let visibleBottom = viewport.maxY - scroll.adjustedContentInset.bottom
        let messageRect = lastMessage.convert(lastMessage.bounds, to: window)
        XCTAssertLessThanOrEqual(messageRect.maxY, visibleBottom + 1, "The latest line must not sit under the composer")
        XCTAssertLessThanOrEqual(
            visibleBottom - messageRect.maxY, Space.base * 3,
            "Opening must not leave a blank band under the latest message"
        )
        let maxOffset = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        XCTAssertEqual(scroll.contentOffset.y, maxOffset, accuracy: 2, "Opening must rest on the real bottom edge")
    }

    /// Regression for the 2026-12-02 iPhone screenshot (`antigravity:xqbvmskq`):
    /// opening a live tool-heavy working session with a capped 50%-screen report,
    /// collapsed tool capsules (74 tools + 8 tools), `latestID == "activity"`,
    /// and a shrinking `contentSize` (streaming draft / taller cache replaced by
    /// compact snapshot + composer model label settling) must never leave
    /// `contentOffset.y > maxOffset` with a blank void above the composer.
    func testToolHeavyWorkingSessionEliminatesBottomOverscrollVoidOnShrink() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-working-shrink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        let hugeReport = (1...65)
            .map { "### Section \($0)\n- Detailed VPN wake-up analysis line \($0) that exceeds half the screen height so the bubble caps at 50%." }
            .joined(separator: "\n\n")
        var baseMessages: [RichMessage] = [
            RichMessage(seq: 1, role: "user", text: "排查手机解锁偶发触发系统 VPN 重连断网 10 秒的根因。", delivery: .sent),
            RichMessage(seq: 2, role: "assistant", text: hugeReport, delivery: .sent),
            RichMessage(seq: 3, role: "user", text: "可以的 帮我按你建议的来全部优化", delivery: .sent),
            RichMessage(seq: 4, role: "assistant", text: "收到，按全套方案直接默认生效落地（作为内置运行策略，不增加多余设置项）。先检查现有回归脚本、原生补丁与关联实现细节，再按规范先更新设计记录、逐项实施编译校验并发布上架。", delivery: .sent),
        ]
        for index in 0..<74 {
            baseMessages.append(RichMessage(
                seq: 5 + index,
                role: "assistant",
                text: nil,
                tools: [ToolCall(callID: "t-\(index)", name: "read_file", kind: "read", summary: "Inspect file \(index)")]
            ))
        }
        baseMessages.append(RichMessage(
            seq: 80,
            role: "assistant",
            text: "已完成 FEASIBILITY.md 与 ios-vpn-lifecycle.md 的设计落盘。接下来为 sing-box 编写 LibboxContinuity 原生补丁并重新编译 Libbox.xcframework。",
            delivery: .sent
        ))

        // Initial cached/in-flight state includes a tall multi-paragraph draft at the tail.
        let tallDraft = (1...18)
            .map { "Streaming intermediate reasoning paragraph \($0) before tool calls collapse." }
            .joined(separator: "\n\n")
        var initialMessages = baseMessages
        initialMessages.append(RichMessage(seq: 81, role: "assistant", text: tallDraft, delivery: .sent))

        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "layout-host",
            sessionKey: "antigravity:vpn-repro",
            messages: initialMessages,
            oldestSequence: 1,
            newestSequence: 81,
            hasMoreHistory: false,
            generation: 1,
            savedAt: Date()
        ))

        let store = ConversationStore(
            sessionKey: "antigravity:vpn-repro",
            client: nil,
            live: true,
            attention: .working,
            hostID: "layout-host"
        )

        var draft = ""
        var attachments: [DraftImageAttachment] = []
        var files: [DraftFileAttachment] = []
        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(
                        store: store,
                        runtimeID: "antigravity",
                        sessionTitle: "🔍 排查手机 VPN 重连断网问题",
                        sessionMarker: .working
                    )
                } composer: {
                    ComposerBar(
                        text: Binding(get: { draft }, set: { draft = $0 }),
                        attachments: Binding(get: { attachments }, set: { attachments = $0 }),
                        fileAttachments: Binding(get: { files }, set: { files = $0 }),
                        onStop: {},
                        modelParts: ComposerModelFormatter.parts(model: "Gemini 4 Carbon", reasoningLevel: "high")
                    ) { _, _, _ in }
                }
                .navigationTitle("🔍 排查手机 VPN 重连断网问题")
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

        try await Task.sleep(for: .milliseconds(300))

        // Now `session.watch` replaces the tall tail with 8 compact tool calls while
        // `latestID` remains `"activity"`, shrinking `contentSize.height` by ~300 pt.
        var shrunkPayloadMessages: [[String: Any]] = baseMessages.map { message in
            var dict: [String: Any] = ["seq": message.seq, "role": message.role]
            if let text = message.text { dict["text"] = text }
            if let tools = message.tools {
                dict["tools"] = tools.map {
                    ["id": $0.callID, "name": $0.name, "kind": $0.kind, "summary": $0.summary]
                }
            }
            return dict
        }
        for index in 0..<8 {
            let seq = 81 + index
            shrunkPayloadMessages.append([
                "seq": seq,
                "role": "assistant",
                "tools": [["id": "patch-\(index)", "name": "edit_file", "kind": "edit", "summary": "Patch \(index)"]],
            ])
        }
        let watchData = try JSONSerialization.data(withJSONObject: [
            "messages": shrunkPayloadMessages,
            "version": 1,
            "kind": "history_reset",
            "oldest_seq": 1,
            "newest_seq": 88,
            "has_more": false,
            "generation": 2,
            "attention": "working",
            "live": true,
            "model": "Gemini 4 Carbon",
            "reasoning_level": "high",
        ])
        let watch = try JSONDecoder().decode(SessionMessagesResponse.self, from: watchData)
        store.applySnapshot(watch)

        try await Task.sleep(for: .milliseconds(500))

        let scroll = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UIScrollView }
            .first(where: { !($0 is UITextView) }))
        let maxOffset = max(
            -scroll.adjustedContentInset.top,
            scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        )
        XCTAssertEqual(
            scroll.contentOffset.y,
            maxOffset,
            accuracy: 2,
            "Shrinking content while following latest must clamp flush to maxOffset instead of leaving a dead overscroll void"
        )
        XCTAssertEqual(
            scroll.contentOffset.x,
            -scroll.adjustedContentInset.left,
            accuracy: 1,
            "Horizontal content margin inset must stay intact"
        )

        let lastBubble = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UITextView }.first {
            !$0.isEditable && $0.text.contains("LibboxContinuity")
        })
        let viewport = scroll.convert(scroll.bounds, to: window)
        let visibleBottom = viewport.maxY - scroll.adjustedContentInset.bottom
        let bubbleRect = lastBubble.convert(lastBubble.bounds, to: window)
        // Below `lastBubble` sit only the 8-tool capsule (~36 pt) + Working row (~28 pt) + gaps.
        XCTAssertLessThanOrEqual(
            visibleBottom - bubbleRect.maxY,
            130,
            "Latest assistant bubble + tool capsule + Working cue must sit flush above the composer without a ~260 pt gap"
        )
    }

    /// Transcripts taller than the readable area (`bounds - topInset - bottomInset`)
    /// yet shorter than raw `scroll.bounds.height` must still pin to the true bottom.
    func testMediumTranscriptBetweenReadableAndBoundsHeightPinsToBottom() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-medium-bottom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        // ~720 pt of bubbles: overflows the ~600 pt readable area between nav bar
        // and composer, while remaining < 852 pt `scroll.bounds.height`.
        let paragraph = "Medium transcript paragraph that wraps across a few lines so four items plus Working sit between readableHeight (~600 pt) and boundsHeight (852 pt)."
        let messages = (1...4).map { index in
            RichMessage(
                seq: index,
                role: index.isMultiple(of: 2) ? "assistant" : "user",
                text: index == 4 ? "\(paragraph)\n\nFinal medium marker line." : paragraph,
                delivery: .sent
            )
        }
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "layout-host",
            sessionKey: "pi:medium-bottom",
            messages: messages,
            oldestSequence: 1,
            newestSequence: 4,
            hasMoreHistory: false,
            generation: 1,
            savedAt: Date()
        ))
        let store = ConversationStore(
            sessionKey: "pi:medium-bottom",
            client: nil,
            live: true,
            attention: .working,
            hostID: "layout-host"
        )

        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(store: store, sessionMarker: .working)
                } composer: {
                    Color.clear.frame(height: 112)
                }
                .navigationTitle("Medium overflow")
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

        try await Task.sleep(for: .milliseconds(500))
        let scroll = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UIScrollView }
            .first(where: { !($0 is UITextView) }))
        let readableHeight = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        XCTAssertGreaterThan(scroll.contentSize.height, readableHeight + 20)
        XCTAssertLessThan(scroll.contentSize.height, scroll.bounds.height)

        let maxOffset = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        XCTAssertEqual(
            scroll.contentOffset.y,
            maxOffset,
            accuracy: 2,
            "Medium overflowing transcript must rest on true bottom rather than ignoring safe-area insets"
        )
    }

    /// When an overflowing conversation resets/shrinks back to a short transcript,
    /// it must return to WeChat-style top alignment instead of staying scrolled down.
    func testOverflowShrinkToShortTranscriptReturnsToTopRest() async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-shrink-short-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: scratch)
        }

        let initial = (1...30).map { index in
            RichMessage(seq: index, role: index.isMultiple(of: 2) ? "assistant" : "user", text: "Overflow row \(index)", delivery: .sent)
        }
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "layout-host",
            sessionKey: "pi:shrink-short",
            messages: initial,
            oldestSequence: 1,
            newestSequence: 30,
            hasMoreHistory: false,
            generation: 1,
            savedAt: Date()
        ))
        let store = ConversationStore(sessionKey: "pi:shrink-short", client: nil, live: false, hostID: "layout-host")
        let host = UIHostingController(
            rootView: NavigationStack {
                ChatScreen {
                    ChatView(store: store)
                } composer: {
                    Color.clear.frame(height: 96)
                }
                .navigationTitle("Shrink to short")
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

        try await Task.sleep(for: .milliseconds(400))
        let scroll = try XCTUnwrap(descendants(of: window).compactMap { $0 as? UIScrollView }
            .first(where: { !($0 is UITextView) }))
        XCTAssertGreaterThan(scroll.contentOffset.y, 100)

        let watchData = try JSONSerialization.data(withJSONObject: [
            "messages": [
                ["seq": 1, "role": "user", "text": "Fresh short question."],
                ["seq": 2, "role": "assistant", "text": "Concise answer."],
            ],
            "version": 1,
            "kind": "history_reset",
            "oldest_seq": 1,
            "newest_seq": 2,
            "has_more": false,
            "generation": 2,
        ])
        store.applySnapshot(try JSONDecoder().decode(SessionMessagesResponse.self, from: watchData))

        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(
            scroll.contentOffset.y,
            -scroll.adjustedContentInset.top,
            accuracy: 2,
            "Shortened non-overflowing transcript must return to top rest"
        )
    }

    private func finalMarker(in window: UIWindow) -> UIView? {
        descendants(of: window).compactMap { $0 as? UITextView }.first {
            !$0.isEditable && $0.text.contains("Final bottom marker line")
        }
    }

    private func descendants(of view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}
#endif
