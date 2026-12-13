import Foundation
@testable import Corral
import XCTest

/// Your prompts covers the whole session, and paging earlier is never undone by the cache budget.
@MainActor
final class SessionUserPromptsTests: XCTestCase {
    private var scratch: URL!

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-prompts-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        ConversationTailCache.directoryOverride = scratch
        PendingCommandStore.directoryOverride = scratch.appendingPathComponent("pending", isDirectory: true)
    }

    override func tearDown() async throws {
        ConversationTailCache.flushPendingWrites()
        ConversationTailCache.directoryOverride = nil
        PendingCommandStore.directoryOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    func testOpenConversationKeepsPagesBeyondCacheBudget() async throws {
        let total = ConversationHistoryBudget.maxOfficialMessagesPerSession + 50
        let rows: [[String: Any]] = (1...total).map { ["seq": $0, "role": "assistant", "text": "m\($0)"] }
        let store = ConversationStore(sessionKey: "claude:deep", client: nil, live: false, hostID: "host-a")
        store.applySnapshot(try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": rows, "generation": 1, "oldest_seq": 1, "newest_seq": total, "has_more": true,
        ]))
        await store.stop()
        // Only the saved cache is bounded; the open window keeps what was paged in.
        XCTAssertEqual(store.messages.count, total)
        XCTAssertEqual(store.oldestSequence, 1)
        XCTAssertTrue(store.hasMoreHistory)
        let cached = ConversationTailCache.load(hostID: "host-a", sessionKey: "claude:deep")
        XCTAssertEqual(cached?.messages.count, ConversationHistoryBudget.maxOfficialMessagesPerSession)
    }

    func testHostUserPromptsDecodeAndMergeWithLoadedMessages() throws {
        let response = try RemoteJSONDecoder.decode(SessionUserPromptsResponse.self, from: [
            "prompts": [
                ["seq": 3, "role": "user", "text": "first…"],
                ["seq": 900, "role": "user", "text": "loaded…"],
                ["seq": 0, "role": "user", "text": "bad"],
            ],
            "generation": 4,
        ])
        XCTAssertEqual(response.prompts.map(\.seq), [3, 900])
        XCTAssertEqual(response.generation, 4)
        let loaded = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [
                ["seq": 900, "role": "user", "text": "loaded full text"],
                ["seq": 901, "role": "assistant", "text": "answer"],
            ], "generation": 4, "oldest_seq": 900, "newest_seq": 901,
        ]).messages
        let merged = ConversationMessagePolicy.userPrompts(loaded: loaded, session: response.prompts)
        XCTAssertEqual(merged.map(\.seq), [3, 900])
        XCTAssertEqual(merged.map(\.text), ["first…", "loaded full text"])
    }

    func testHostListIsTheFilterAuthorityUpToItsNewestPrompt() throws {
        let loaded = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [
                ["seq": 10, "role": "user", "text": "This session is being continued from a previous conversation…"],
                ["seq": 11, "role": "user", "text": "Task: relay\n\nYou are picking up a session from Codex."],
                ["seq": 12, "role": "assistant", "text": "answer"],
                ["seq": 13, "role": "user", "text": "<system-reminder>later injected</system-reminder>"],
                ["seq": 14, "role": "user", "text": "typed after the list"],
            ], "generation": 4, "oldest_seq": 10, "newest_seq": 14,
        ]).messages
        // The host filtered seq 10 and kept the relay prompt it renders natively.
        let host = [RichMessage(seq: 11, role: "user", text: "Task: relay…")]
        let merged = ConversationMessagePolicy.userPrompts(loaded: loaded, session: host)
        XCTAssertEqual(merged.map(\.seq), [11, 14])
    }

    /// Owner report 2026-11-15: the Mac card showed "Your prompts 4" for three
    /// real prompts because the host list had the confirmed copy and the local
    /// echo survived beside it.
    func testHostListAndLocalEchoAreOnePrompt() throws {
        let loaded = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [
                ["seq": 85, "role": "assistant", "text": "thinking"],
                ["seq": -2, "role": "user", "text": "4.\t归档候选", "local_after_seq": 85],
                ["seq": 87, "role": "user", "text": "4.    归档候选"],
            ], "generation": 4, "oldest_seq": 85, "newest_seq": 87,
        ]).messages
        let host = [RichMessage(seq: 87, role: "user", text: "4.    归档候选")]
        let merged = ConversationMessagePolicy.userPrompts(loaded: loaded, session: host)
        XCTAssertEqual(merged.map(\.seq), [87])
    }

    func testHostListKeepsAnUnconfirmedEcho() throws {
        let loaded = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [
                ["seq": 85, "role": "assistant", "text": "thinking"],
                ["seq": -2, "role": "user", "text": "还在路上", "local_after_seq": 85],
            ], "generation": 4, "oldest_seq": 85, "newest_seq": 85,
        ]).messages
        let host = [RichMessage(seq: 83, role: "user", text: "早先那句")]
        let merged = ConversationMessagePolicy.userPrompts(loaded: loaded, session: host)
        XCTAssertEqual(merged.map(\.seq), [83, -2])
    }

    func testMergedPromptsUseTimeRatherThanArrivalOrder() {
        let host = [
            RichMessage(seq: 11, role: "user", text: "18:06", timestamp: 366),
            RichMessage(seq: 14, role: "user", text: "18:10", timestamp: 610),
            RichMessage(seq: 18, role: "user", text: "18:27", timestamp: 1620),
            RichMessage(seq: 21, role: "user", text: "18:42", timestamp: 2521),
        ]
        let loaded = [
            RichMessage(seq: -1, role: "user", text: "18:05 earlier", timestamp: 302, localAfterSeq: 18),
            RichMessage(seq: -2, role: "user", text: "18:05 later", timestamp: 340, localAfterSeq: 18),
            RichMessage(seq: -3, role: "user", text: "18:42", timestamp: 2520, localAfterSeq: 18),
            RichMessage(seq: 21, role: "user", text: "18:42", timestamp: 2521),
        ]

        let merged = ConversationMessagePolicy.userPrompts(loaded: loaded, session: host)
        XCTAssertEqual(merged.map(\.seq), [-1, -2, 11, 14, 18, 21])
    }

    func testImagePromptShowsOnceWhenRuntimeStoresMediaSeparately() {
        let earlier = RichMessage(seq: 146, role: "user", text: "Earlier prompt", timestamp: 294)
        let echo = RichMessage(
            seq: -1, role: "user", text: "Check this screenshot", delivery: .sent, timestamp: 301.8,
            localAfterSeq: 146, localImageData: [Data([0xFF, 0xD8])]
        )
        let official = RichMessage(seq: 147, role: "user", text: echo.text, timestamp: 302)
        let loaded = [earlier, echo, official]
        for hostPrompts in [[], [earlier], [earlier, official]] {
            let prompts = ConversationMessagePolicy.userPrompts(loaded: loaded, session: hostPrompts)
            XCTAssertEqual(prompts.map(\.seq), [146, 147])
        }
        let combined = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(combined.map(\.seq), [147])
        XCTAssertEqual(combined.first?.localImageData, echo.localImageData)
    }

    func testLoadedOnlyPromptsKeepEqualTimeOrderAndUntimedSlots() {
        let messages = [
            RichMessage(seq: 5, role: "user", text: "Second at time 100", timestamp: 100),
            RichMessage(seq: 1, role: "user", text: "Late entry", timestamp: 300),
            RichMessage(seq: 2, role: "user", text: "No time"),
            RichMessage(seq: 3, role: "user", text: "First at time 100", timestamp: 100),
            RichMessage(seq: 4, role: "user", text: "Invalid time", timestamp: .infinity),
        ]

        XCTAssertEqual(ConversationMessagePolicy.userPrompts(from: messages).map(\.seq), [3, 2, 5, 4, 1])
    }

    func testHelloDecodesUserPromptsCapability() throws {
        let hello = try RemoteJSONDecoder.decode(HelloResponse.self, from: [
            "paired": true, "capabilities": ["user_prompts": true],
        ])
        XCTAssertTrue(hello.capabilities.userPrompts)
        XCTAssertFalse(HostCapabilities.empty.userPrompts)
    }

    func testDirectPromptCapabilityIsExplicitAndSurvivesHostCacheRoundTrip() throws {
        let old = try JSONDecoder().decode(HostCapabilities.self, from: Data(#"{"terminal_prompt":true}"#.utf8))
        XCTAssertTrue(old.terminalPrompt)
        XCTAssertFalse(old.terminalPromptDirect)
        let direct = try JSONDecoder().decode(HostCapabilities.self,
            from: Data(#"{"terminal_prompt":true,"terminal_prompt_direct":true}"#.utf8))
        XCTAssertTrue(direct.terminalPromptDirect)
        let restored = try JSONDecoder().decode(HostCapabilities.self, from: JSONEncoder().encode(direct))
        XCTAssertTrue(restored.terminalPrompt)
        XCTAssertTrue(restored.terminalPromptDirect)
    }

    func testPromptCacheUpdatesWhenTextOrRoleChangesAtSameSequence() throws {
        let store = ConversationStore(sessionKey: "claude:corrected", client: nil, live: false)
        func apply(_ text: String, role: String = "user") throws {
            store.applySnapshot(try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
                "messages": [["seq": 7, "role": role, "text": text]],
                "generation": 1, "oldest_seq": 7, "newest_seq": 7,
            ]))
        }
        try apply("Original prompt")
        XCTAssertEqual(store.userPrompts.map(\.text), ["Original prompt"])
        try apply("Corrected prompt")
        XCTAssertEqual(store.userPrompts.map(\.text), ["Corrected prompt"])
        try apply("Corrected prompt", role: "assistant")
        XCTAssertTrue(store.userPrompts.isEmpty)
    }

    func testPromptActionsCopyableAndCopyAllFormatting() {
        let multiLine = RichMessage(seq: 1, role: "user", text: "  Line one\nLine two  ")
        let attachmentOnly = RichMessage(seq: 2, role: "user", text: "   ", localImageData: [Data([0xFF, 0xD8])])
        let second = RichMessage(seq: 3, role: "user", text: "Follow up question")

        XCTAssertEqual(UserPromptActions.copyableText(for: multiLine), "Line one\nLine two")
        XCTAssertEqual(UserPromptActions.copyableText(for: attachmentOnly), "")
        XCTAssertEqual(UserPromptActions.copyAllText(from: []), "")
        XCTAssertEqual(UserPromptActions.copyAllText(from: [attachmentOnly]), "")
        XCTAssertEqual(UserPromptActions.copyAllText(from: [multiLine, attachmentOnly]), "Line one\nLine two")
        XCTAssertEqual(
            UserPromptActions.copyAllText(from: [multiLine, attachmentOnly, second]),
            "1. Line one\nLine two\n\n2. Follow up question"
        )
    }

    func testPromptActionsInsertIntoComposerPreservesExistingDraft() {
        XCTAssertEqual(UserPromptActions.inserting("Hello", into: ""), "Hello")
        XCTAssertEqual(UserPromptActions.inserting("  Hello  ", into: "   \n "), "Hello")
        XCTAssertEqual(UserPromptActions.inserting("Second", into: "First"), "First\nSecond")
        XCTAssertEqual(UserPromptActions.inserting("Second", into: "First\n"), "First\nSecond")
        XCTAssertEqual(UserPromptActions.inserting("   ", into: "Keep me"), "Keep me")
    }
}
