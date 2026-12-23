import Foundation
@testable import Corral
import XCTest

/// One send is one bubble (owner report 2026-11-15).
///
/// The host attaches phone images by pasting a saved path
/// (`<cwd>/.corral-pastes/paste-….jpg`) into the agent composer, so the
/// confirmed user turn reads `"<path><typed text>"`. Echo de-duplication and
/// the bubble body must treat that path as the attachment, otherwise one
/// image+text send shows three bubbles: the typed text, `[image]`, and the
/// confirmed turn (screenshot order).
@MainActor
final class ConversationEchoAttachmentTests: XCTestCase {
    private let pastePath = "/Users/example/Codes/Corral/.corral-pastes/paste-moofu3ap.jpg"
    private let typed = "这不对 最新消息早就不是这条报错了"

    // MARK: - Body derivation

    func testPastedPathIsAnAttachmentNotBodyText() {
        let text = pastePath + typed
        XCTAssertEqual(HostPasteAttachment.paths(in: text), [pastePath])
        XCTAssertEqual(HostPasteAttachment.body(text), typed)
        XCTAssertTrue(HostPasteAttachment.isAttachmentOnly(pastePath))
    }

    func testBodyCoversTempFallbackAndMidSentencePastes() {
        let temp = "/var/folders/x/T/corral-pastes/paste-a1b2c3d4.png"
        XCTAssertEqual(HostPasteAttachment.body("看这个\(temp)然后继续"), "看这个然后继续")
        XCTAssertEqual(HostPasteAttachment.body("\(temp) \(pastePath)"), "")
        // Ordinary prose that merely mentions a file is untouched.
        XCTAssertEqual(HostPasteAttachment.body("看 /tmp/notes.jpg 这个"), "看 /tmp/notes.jpg 这个")
        XCTAssertEqual(HostPasteAttachment.paths(in: "普通的句子"), [])
    }

    // MARK: - Echo merge

    func testOfficialUploadAndBroadcastInEitherOrderKeepOneImageBubble() async {
        let path = "/tmp/corral/remote/uploads/1797097464236-image.jpg"
        for officialFirst in [true, false] {
            let store = ConversationStore(sessionKey: "k", client: nil, live: true)
            store.enqueueLocalUser(typed, commandID: "send", images: [Data([1])])
            let official = RemoteEvent(channel: "session:k", data: [
                "kind": "message", "session": "k", "message": [
                    "seq": 62, "role": "user", "text": path + " " + typed, "ts": 1797097464.844
                ] as [String: Any]
            ])
            let echo = RemoteEvent(channel: "session:k", data: [
                "kind": "echo", "session": "k", "command_id": "send", "text": typed
            ])
            await store.handle(officialFirst ? official : echo)
            await store.handle(officialFirst ? echo : official)
            await store.handle(echo)
            XCTAssertEqual(store.messages.map(\.seq), [62])
            XCTAssertEqual(store.messages.first?.chatBodyText, typed)
            XCTAssertTrue(HostPasteAttachment.hasAttachments(in: store.messages.first?.text))
            XCTAssertFalse(HostPasteAttachment.hasAttachments(in: store.messages.first?.chatBodyText))
            XCTAssertEqual(ChatImageReference.references(in: store.messages.first?.text).map(\.ref), [path])
            store.enqueueLocalUser(typed, commandID: "another")
            XCTAssertEqual(store.messages.count, 2)
        }
    }

    func testReopenRepairsLateSentUploadEchoWithoutDeletingPendingRepeat() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        ConversationTailCache.directoryOverride = root
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        let raw = "/tmp/corral/remote/uploads/1797097464236-image.jpg " + typed
        let official = RichMessage(seq: 62, role: "user", text: raw, timestamp: 1797097464.844)
        let duplicate = RichMessage(seq: -2, role: "user", text: typed, delivery: .sent,
                                    timestamp: 1797097465.034, commandID: "send", localAfterSeq: 62)
        let repeatSend = RichMessage(seq: -3, role: "user", text: typed, delivery: .pending,
                                     timestamp: 1797097465.1, commandID: "another", localAfterSeq: 62)
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "host", sessionKey: "k", messages: [official, duplicate, repeatSend],
            oldestSequence: 62, newestSequence: 62, hasMoreHistory: false, generation: 1, savedAt: Date()))
        let store = ConversationStore(sessionKey: "k", client: nil, live: false, hostID: "host")
        XCTAssertEqual(store.messages.map(\.seq), [62, -3])
    }

    func testRemoteUploadEchoAndReplayKeepOnePreviewAndOneBody() throws {
        let image = "/Users/example/.cache/corral/remote/uploads/1797087310284-image.jpg"
        let body = "为什么  这里有两条？\n请修复"
        let official = RichMessage(seq: 9, role: "user", text: "\(image) \(body)")
        let echo = RichMessage(seq: -1, role: "user", text: body, delivery: .accepted,
                               localAfterSeq: 8, localImageData: [Data([1])])
        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [9])
        let replay = ConversationMessageMerge.combining(merged, with: [official])
        XCTAssertEqual(replay.map(\.seq), [9])
        let message = try XCTUnwrap(replay.first)
        XCTAssertEqual(message.chatBodyText, body)
        XCTAssertTrue(message.localImageData.isEmpty)
        XCTAssertEqual(ChatImageReference.references(in: message.text).map(\.ref), [image])
        let next = RichMessage(seq: -2, role: "user", text: body, delivery: .accepted,
                               localAfterSeq: 9, localImageData: [Data([2])])
        XCTAssertEqual(ConversationMessageMerge.combining([next], with: replay).count, 2)
    }

    func testRemoteAttachmentOnlyMixedBatchAndUnrelatedPaths() {
        let root = "/tmp/xdg/corral/remote/uploads/1797087310284-"
        let image = root + "1-image.JPG"
        let file = root + "archive.tar.gz"
        let raw = "\(image) \(file)"
        XCTAssertEqual(HostPasteAttachment.paths(in: raw), [image])
        XCTAssertEqual(HostPasteAttachment.filePaths(in: raw), [file])
        XCTAssertEqual(HostPasteAttachment.displayName(forPastedFilePath: file), "archive.tar.gz")
        XCTAssertTrue(HostPasteAttachment.isAttachmentOnly(raw))
        let echo = RichMessage(seq: -1, role: "user", text: "", delivery: .accepted,
                               localAfterSeq: 8, localImageData: [Data([1])])
        let official = RichMessage(seq: 9, role: "user", text: image)
        XCTAssertEqual(ConversationMessageMerge.combining([echo], with: [official]).map(\.seq), [9])
        for literal in ["检查 \(image)", root + "folder/image.jpg", "/tmp/remote/uploads/1797087310284-image.jpg"] {
            XCTAssertEqual(HostPasteAttachment.body(literal), literal)
        }
    }

    func testOneImageTextSendEndsAsOneBubble() {
        let official = RichMessage(seq: 9, role: "user", text: pastePath + typed)
        var echo = RichMessage(
            seq: -1, role: "user", text: typed, delivery: .accepted, localAfterSeq: 8
        )
        echo.localImageData = [Data([0xFF, 0xD8])]

        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [9])
    }

    func testImageOnlySendEndsAsOneBubble() {
        let official = RichMessage(seq: 9, role: "user", text: pastePath)
        var echo = RichMessage(seq: -1, role: "user", text: "", delivery: .accepted, localAfterSeq: 8)
        echo.localImageData = [Data([0xFF, 0xD8])]

        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [9])
    }

    func testTwoImagesStageOneBubbleAndKeepTheirReceipts() async throws {
        let coordinator = ConversationSendCoordinator()
        let store = FakeSendStore()
        store.supportsCommandReceipts = true
        let display = FakeSendDisplay()
        let images = [
            StagedSendImage(id: UUID(), base64: "a", commandID: nil),
            StagedSendImage(id: UUID(), base64: "b", commandID: nil),
        ]

        let plan = try XCTUnwrap(coordinator.beginComposerSend(
            store: store, display: display, text: "看图", images: images,
            isBusy: false, isHostReady: true
        ))
        // One bubble for the whole send, carrying both images and the text.
        XCTAssertEqual(store.messages.count, 1)
        let bubble = try XCTUnwrap(store.messages.first)
        XCTAssertEqual(bubble.text, "看图")
        XCTAssertEqual(bubble.localImageData.count, 2)
        XCTAssertEqual(plan.echoSeq, bubble.seq)
        XCTAssertFalse(store.messages.contains { $0.text == "[image]" })

        await coordinator.runComposerSend(plan, store: store, display: display)

        XCTAssertEqual(store.orderedEvents, ["image:a", "image:b", "text:看图"])
        // Both image identities and the text identity belong to this one send.
        XCTAssertEqual(Set(plan.ownCommandIDs).count, 3)
        XCTAssertEqual(store.messages.count, 1)
    }

    func testImageOnlySendStagesOneBubbleWithItsImages() async throws {
        let coordinator = ConversationSendCoordinator()
        let store = FakeSendStore()
        store.supportsCommandReceipts = false
        let display = FakeSendDisplay()
        let images = [StagedSendImage(id: UUID(), base64: "a", commandID: nil)]

        let plan = try XCTUnwrap(coordinator.beginComposerSend(
            store: store, display: display, text: "", images: images,
            isBusy: false, isHostReady: true
        ))
        XCTAssertEqual(store.messages.count, 1)
        XCTAssertEqual(store.messages.first?.text, "")
        XCTAssertEqual(store.messages.first?.localImageData.count, 1)
        XCTAssertEqual(plan.echoSeq, store.messages.first?.seq)

        await coordinator.runComposerSend(plan, store: store, display: display)

        // Legacy host: the acknowledged image settles the single bubble.
        XCTAssertEqual(store.messages.first?.delivery, .sent)
        XCTAssertEqual(store.sentTexts.map(\.text), [""])
    }

    func testTimelineKeepsAttachmentOnlyBubbles() {
        var echo = RichMessage(seq: -1, role: "user", text: "", delivery: .pending)
        echo.localImageData = [Data([0xFF, 0xD8])]
        let official = RichMessage(seq: 9, role: "user", text: pastePath)

        let items = ConversationMessagePolicy.timelineItems(from: [echo, official])
        XCTAssertEqual(items.compactMap { item -> Int? in
            guard case .message(let message, _) = item else { return nil }
            return message.seq
        }, [-1, 9])
    }

    func testSameTextSentTwicePairsEchoesInOrder() {
        let first = RichMessage(seq: -1, role: "user", text: "继续", delivery: .accepted, localAfterSeq: 4)
        let second = RichMessage(seq: -2, role: "user", text: "继续", delivery: .pending, localAfterSeq: 4)
        let official = RichMessage(seq: 5, role: "user", text: "继续")

        let merged = ConversationMessageMerge.combining([first, second], with: [official])
        // Only the confirmed first send is consumed; the pending second stays.
        XCTAssertEqual(merged.map(\.seq), [-2, 5])
    }

    func testEchoBeforeSendAnchorIsNotConsumed() {
        let pending = RichMessage(seq: -1, role: "user", text: "继续", delivery: .pending, localAfterSeq: 7)
        let older = RichMessage(seq: 6, role: "user", text: "继续")

        let merged = ConversationMessageMerge.combining([pending], with: [older])
        XCTAssertEqual(Set(merged.map(\.seq)), [-1, 6])
    }

    func testImageReceiptSettlesTheSharedBubble() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-echo-pending-\(UUID().uuidString)", isDirectory: true)
        PendingCommandStore.directoryOverride = root
        defer {
            PendingCommandStore.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        let store = ConversationStore(sessionKey: "k", client: nil, live: false, hostID: "host")
        let seq = store.enqueueLocalUser(
            "", commandID: "image-1", reusingSeq: nil, images: [Data([0xFF, 0xD8])]
        )
        // The second image's identity is not on the bubble; the pending record
        // still resolves its late receipt to the single bubble.
        store.recordPendingCommand(commandID: "image-2", text: "", localSeq: seq)
        store.applyCommandStatus(commandID: "image-2", status: "rejected", failureDetail: "upload failed")

        XCTAssertEqual(store.messages.first?.delivery, .failed)
        XCTAssertEqual(store.messages.first?.failureDetail, "upload failed")
    }

    // MARK: - Legacy cache

    func testLegacyImagePlaceholdersAreDroppedOnCacheLoad() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-echo-cache-\(UUID().uuidString)", isDirectory: true)
        ConversationTailCache.directoryOverride = root
        defer {
            ConversationTailCache.directoryOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        let official = RichMessage(seq: 9, role: "user", text: pastePath + typed)
        // A cache written by the previous build: one `[image]` bubble per image
        // plus the text bubble, neither able to pair with the confirmed turn.
        let legacy = [
            RichMessage(seq: -1, role: "user", text: typed, delivery: .accepted, localAfterSeq: 8),
            RichMessage(seq: -2, role: "user", text: "[image]", delivery: .sent, localAfterSeq: 8),
            official,
        ]
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "host", sessionKey: "k", messages: legacy,
            oldestSequence: 9, newestSequence: 9, hasMoreHistory: false,
            generation: 1, savedAt: Date()
        ))

        let store = ConversationStore(sessionKey: "k", client: nil, live: false, hostID: "host")
        let userSeqs = store.visibleMessages.filter { $0.role == "user" }.map(\.seq)
        XCTAssertEqual(userSeqs, [9])
    }

    func testFilePastePathsStripCleanlyAndKeepFileOnlyTurnsVisible() {
        let pastedFile = "/Users/example/project/.corral-pastes/paste-ab12cd34-设计方案.md"
        let multiDot = "/Users/example/project/.corral-pastes/paste-xy99zz11-archive.tar.gz"
        XCTAssertEqual(HostPasteAttachment.filePaths(in: pastedFile + "帮我看看"), [pastedFile])
        XCTAssertEqual(HostPasteAttachment.filePaths(in: multiDot + " please check"), [multiDot])
        XCTAssertEqual(HostPasteAttachment.displayName(forPastedFilePath: multiDot), "archive.tar.gz")
        XCTAssertEqual(HostPasteAttachment.body(multiDot + " please check"), "please check")
        XCTAssertEqual(HostPasteAttachment.displayName(forPastedFilePath: pastedFile), "设计方案.md")
        XCTAssertEqual(HostPasteAttachment.body(pastedFile + "帮我看看"), "帮我看看")
        XCTAssertTrue(HostPasteAttachment.isAttachmentOnly(pastedFile))
        XCTAssertFalse(HostPasteAttachment.isAttachmentOnly(pastedFile + " 帮我看看"))

        let officialFileOnly = RichMessage(seq: 11, role: "user", text: pastedFile)
        let echoFileOnly = RichMessage(
            seq: -1,
            role: "user",
            text: "",
            delivery: .pending,
            localFiles: [LocalFileAttachment(name: "spec.pdf", byteCount: 1024)]
        )
        let rows = ConversationMessagePolicy.timelineItems(from: [officialFileOnly, echoFileOnly])
        XCTAssertEqual(rows.compactMap { row -> Int? in
            if case let .message(msg, _) = row { return msg.seq }
            return nil
        }, [-1, 11])
    }

    func testAntigravityUploadedMediaPathIsTreatedAsHostAttachment() {
        let uploaded = "/Users/example/.gemini/antigravity-cli/brain/abc/.user_uploaded/uploaded_media_1797059478534.jpg"
        let raw = "这个 smart list 项要有状态小圆点\n" + uploaded
        XCTAssertEqual(HostPasteAttachment.paths(in: raw), [uploaded])
        XCTAssertEqual(HostPasteAttachment.body(raw), "这个 smart list 项要有状态小圆点")

        let official = RichMessage(seq: 1, role: "user", text: raw)
        var echo = RichMessage(seq: -1, role: "user", text: "这个 smart list 项要有状态小圆点", delivery: .sent, localAfterSeq: 0)
        echo.localImageData = [Data([0xFF, 0xD8, 0xFF])]

        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [1])
        XCTAssertEqual(merged.first?.chatBodyText, "这个 smart list 项要有状态小圆点")
    }

    func testOfficialTextMatchWithoutHostAttachmentInheritsLocalImageAndSurvivesRefresh() {
        let payload = Data([0x89, 0x50, 0x4E, 0x47])
        var echo = RichMessage(
            seq: -1,
            role: "user",
            text: "看下这张截图",
            delivery: .sent,
            localAfterSeq: 0
        )
        echo.localImageData = [payload]

        // Older host or runtime that strips image path from official text.
        let official = RichMessage(seq: 1, role: "user", text: "看下这张截图")
        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [1], "must collapse to one bubble without duplicating")
        XCTAssertEqual(merged.first?.localImageData, [payload], "must inherit local image instead of dropping it")

        // Subsequent snapshot refresh delivering the same official seq must preserve inherited image.
        let refreshed = ConversationMessageMerge.combining(merged, with: [official])
        XCTAssertEqual(refreshed.map(\.seq), [1])
        XCTAssertEqual(refreshed.first?.localImageData, [payload])
    }

    func testProvisionalToCanonicalMigrationPreservesLocalPendingAndImagesInTailCache() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-migrate-\(UUID().uuidString)", isDirectory: true)
        let previousOverride = ConversationTailCache.directoryOverride
        ConversationTailCache.directoryOverride = tmp
        defer {
            ConversationTailCache.directoryOverride = previousOverride
            try? FileManager.default.removeItem(at: tmp)
        }

        let payload = Data([0xFF, 0xD8, 0xAA])
        let localMsg = RichMessage(
            seq: -1,
            role: "user",
            text: "新会话带图首条消息",
            delivery: .sent,
            localAfterSeq: 0,
            localImageData: [payload]
        )
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: "host-mig",
            sessionKey: "antigravity:provisional-1",
            messages: [localMsg],
            oldestSequence: 0,
            newestSequence: 0,
            hasMoreHistory: false,
            generation: 0,
            savedAt: Date()
        ))

        ConversationTailCache.migrateLocalPending(
            hostID: "host-mig",
            from: "antigravity:provisional-1",
            to: "antigravity:canonical-uuid"
        )

        let migrated = ConversationTailCache.load(hostID: "host-mig", sessionKey: "antigravity:canonical-uuid")
        XCTAssertNotNil(migrated)
        XCTAssertEqual(migrated?.messages.first?.text, "新会话带图首条消息")
        XCTAssertEqual(migrated?.messages.first?.localImageData, [payload])
    }

    func testSessionPresentationPreviewStripsUploadedMediaPaths() throws {
        let uploaded = "/Users/example/.gemini/antigravity-cli/brain/abc/.user_uploaded/uploaded_media_1.jpg"
        let dict: [String: Any] = [
            "key": "antigravity:1",
            "title": "Test",
            "cwd": "/tmp",
            "cwd_display": "/tmp",
            "mtime": 100.0,
            "time": "now",
            "size_kb": 1.0,
            "status": "idle",
            "live": false,
            "hosted": false,
            "attention": "none",
            "last_user": "请看这张图\n" + uploaded,
            "last_agent": "",
            "last_msg_role": "user",
            "rich": true,
            "completion_id": "",
        ]
        let summary = try RemoteJSONDecoder.decode(SessionSummary.self, from: dict)
        XCTAssertEqual(SessionPresentation.preview(for: summary), "请看这张图")
    }

    func testLateBroadcastEchoAfterTabAndCarriageReturnNormalizationDoesNotDuplicate() async {
        let store = ConversationStore(sessionKey: "k", client: nil, live: true)
        let official = RemoteEvent(channel: "session:k", data: [
            "kind": "message",
            "session": "k",
            "message": [
                "seq": 10,
                "role": "user",
                "text": "fn    main()\n    check()",
                "ts": 1_797_833_735.0,
            ] as [String: Any],
        ])
        let lateEcho = RemoteEvent(channel: "session:k", data: [
            "kind": "echo",
            "session": "k",
            "command_id": "cmd-tab-cr",
            "text": "fn\tmain()\r\tcheck()",
        ])
        await store.handle(official)
        await store.handle(lateEcho)
        XCTAssertEqual(store.messages.map(\.seq), [10])
    }

    func testHostClipped40kPromptConsumesLocalOptimisticBubble() {
        let huge = String(repeating: "a ", count: 25_000).trimmingCharacters(in: .whitespaces)
        let clipped = String(huge.prefix(40_000)) + "…"
        let echo = RichMessage(seq: -1, role: "user", text: huge, delivery: .accepted, localAfterSeq: 5)
        let official = RichMessage(seq: 6, role: "user", text: clipped)
        let merged = ConversationMessageMerge.combining([echo], with: [official])
        XCTAssertEqual(merged.map(\.seq), [6])
    }
}
