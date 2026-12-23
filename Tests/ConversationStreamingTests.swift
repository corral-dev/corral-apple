import XCTest
@testable import Corral

@MainActor
final class ConversationStreamingTests: XCTestCase {
    private var cacheTempDir: URL?

    override func tearDown() async throws {
        ConversationTailCache.flushPendingWrites()
        ConversationTailCache.directoryOverride = nil
        if let dir = cacheTempDir {
            try? FileManager.default.removeItem(at: dir)
            cacheTempDir = nil
        }
        try await super.tearDown()
    }

    private func useIsolatedCacheDir() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-stream-tests-\(UUID().uuidString)", isDirectory: true)
        cacheTempDir = dir
        ConversationTailCache.directoryOverride = dir
    }

    private func makeStore(sessionKey: String = "codex:stream-test", hostID: String = "host-stream-test") -> ConversationStore {
        ConversationTailCache.removeAll(hostID: hostID)
        return ConversationStore(sessionKey: sessionKey, client: nil, live: true, hostID: hostID)
    }

    func testWireHelloRequestsChatStreamingAndDecodesCapability() throws {
        let params = WireProtocol.controlHelloParams(name: "Test Device")
        XCTAssertEqual(params[WireProtocol.wantChatStreamingKey] as? Bool, true)
        XCTAssertTrue(WireProtocol.supportsChatStreaming(fromHelloPayload: [
            "capabilities": ["chat_streaming": true]
        ]))

        let data = try JSONSerialization.data(withJSONObject: [
            "paired": true,
            "capabilities": [
                "command_receipts": true,
                "tool_detail": true,
                "chat_streaming": true,
            ],
        ])
        let hello = try JSONDecoder().decode(HelloResponse.self, from: data)
        XCTAssertTrue(hello.capabilities.chatStreaming)

        let legacyData = try JSONSerialization.data(withJSONObject: ["paired": true, "capabilities": [:]])
        let legacyHello = try JSONDecoder().decode(HelloResponse.self, from: legacyData)
        XCTAssertFalse(legacyHello.capabilities.chatStreaming)
    }

    func testRemoteEventDeliveryCoalescesConsecutiveStreamDeltasWithoutResync() async {
        let delivery = RemoteEventDelivery(channel: "session:codex:s1")
        for rev in 1 ... 40 {
            let payload: [String: Any] = [
                "kind": "stream",
                "session": "codex:s1",
                "stream_id": "item_1",
                "op": rev == 1 ? "replace" : "delta",
                "rev": rev,
                "text": rev == 1 ? "H" : NSNull(),
                "delta": rev == 1 ? NSNull() : "x",
                "after_seq": 3,
                "complete": rev == 40,
            ]
            let outcome = delivery.push(RemoteEvent(channel: "session:codex:s1", data: payload), size: 64)
            XCTAssertEqual(outcome, .enqueued)
        }
        XCTAssertFalse(delivery.isGapped)
        XCTAssertEqual(delivery.retentionDepth.events, 1)

        delivery.finish()
        let coalesced = RemoteEventDelivery(channel: "session:codex:s1")
        _ = coalesced.push(RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "item_1", "op": "replace", "rev": 1, "text": "Hello", "complete": false,
        ]), size: 32)
        _ = coalesced.push(RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "item_1", "op": "delta", "rev": 2, "delta": " world", "complete": true,
        ]), size: 32)
        let first = await coalesced.next()
        XCTAssertEqual(first?.data["text"] as? String, "Hello world")
        XCTAssertEqual(first?.data["rev"] as? Int, 2)
        XCTAssertEqual(first?.data["complete"] as? Bool, true)

        // Intervening durable messages prevent coalescing across message boundaries.
        let ordered = RemoteEventDelivery(channel: "session:codex:s1")
        _ = ordered.push(RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "item_1", "op": "delta", "rev": 1, "delta": "a",
        ]), size: 16)
        _ = ordered.push(RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "messages", "messages": [],
        ]), size: 16)
        _ = ordered.push(RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "item_1", "op": "delta", "rev": 2, "delta": "b",
        ]), size: 16)
        XCTAssertEqual(ordered.retentionDepth.events, 3)
    }

    func testStreamDeliveryTracksRevisionIntervalsAndSnapshotBoundary() async {
        let channel = "session:codex:s1"
        let delivery = RemoteEventDelivery(channel: channel)
        for (rev, chunk) in [(2, "B"), (3, "C")] {
            _ = delivery.push(RemoteEvent(channel: channel, data: [
                "kind": "stream", "stream_id": "answer", "op": "delta", "rev": rev, "delta": chunk,
            ]), size: 16)
        }
        let merged = await delivery.next()
        XCTAssertEqual(merged?.data["first_rev"] as? Int, 2)
        XCTAssertEqual(merged?.data["rev"] as? Int, 3)
        XCTAssertEqual(merged?.data["delta"] as? String, "BC")

        _ = delivery.push(RemoteEvent(channel: channel, data: [
            "kind": "stream", "stream_id": "answer", "op": "clear",
        ]), size: 16)
        _ = delivery.push(RemoteEvent(channel: channel, data: ["kind": "attention", "attention": "working"]), size: 16)
        delivery.markSnapshotBoundary()
        XCTAssertEqual(delivery.retentionDepth.events, 2)
        let retainedClear = await delivery.next()
        XCTAssertEqual(retainedClear?.data["op"] as? String, "clear")
        let remaining = await delivery.next()
        XCTAssertEqual(remaining?.data["kind"] as? String, "attention")
        XCTAssertLessThanOrEqual(merged?.deliverySequence ?? .max, delivery.snapshotBoundarySequence)

        _ = delivery.push(RemoteEvent(channel: channel, data: [
            "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 4, "delta": "D",
        ]), size: 16)
        delivery.markSnapshotBoundary()
        _ = delivery.push(RemoteEvent(channel: channel, data: [
            "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 5, "delta": "E",
        ]), size: 16)
        XCTAssertEqual(delivery.retentionDepth.events, 2, "Do not merge across a watch response")
        delivery.finish()
    }

    func testRawStreamRevisionIntervalIsDecodedBeforeApplyingDelta() async throws {
        let key = "codex:raw-interval"
        let channel = "session:\(key)"
        let store = ConversationStore(sessionKey: key, client: nil, live: true)
        store.applySnapshot(try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "messages": [], "generation": 1,
            "active_streams": [["stream_id": "answer", "rev": 1, "text": "A", "after_seq": 0]],
        ]))
        func send(first: Int, last: Int, delta: String) async throws {
            let raw = try WireMessage.dumps(WireMessage.event(channel: channel, data: [
                "kind": "stream", "stream_id": "answer", "op": "delta", "first_rev": first,
                "rev": last, "delta": delta,
            ]))
            await store.handle(RemoteEvent(channel: channel, rawEnvelopeData: raw))
        }
        try await send(first: 2, last: 3, delta: "BC")
        XCTAssertEqual(store.streamingDrafts.first?.text, "ABC")
        try await send(first: 3, last: 4, delta: "CD")
        XCTAssertEqual(store.streamingDrafts.first?.text, "ABC", "An overlapping batch must not be appended")
    }

    func testCoalescedStreamStillRespectsSubscriberByteLimit() async {
        let delivery = RemoteEventDelivery(channel: "session:codex:s1")
        let first = RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 1, "delta": "A",
        ])
        let next = RemoteEvent(channel: "session:codex:s1", data: [
            "kind": "stream", "stream_id": "answer", "op": "delta", "rev": 2, "delta": "B",
        ])
        XCTAssertEqual(delivery.push(first, size: RemoteEventDelivery.maxPendingBytes), .enqueued)
        XCTAssertEqual(delivery.push(next, size: 1), .crossedGap)
        XCTAssertTrue(delivery.isGapped)
        let marker = await delivery.next()
        XCTAssertEqual(marker?.data["resync"] as? Bool, true)
        delivery.finish()
    }

    func testStreamingLifecycleReconcilesAtomicallyWithoutPollutingCacheOrPrompts() async {
        useIsolatedCacheDir()
        let hostID = "host-stream-\(UUID().uuidString)"
        let sessionKey = "codex:conv-1"
        let store = ConversationStore(sessionKey: sessionKey, client: nil, live: true, hostID: hostID)

        let baseline = try! JSONDecoder().decode(
            SessionMessagesResponse.self,
            from: JSONSerialization.data(withJSONObject: [
                "messages": [["seq": 1, "role": "user", "text": "Say hi"]],
                "oldest_seq": 1,
                "newest_seq": 1,
                "has_more": false,
                "generation": 1,
            ])
        )
        store.applySnapshot(baseline)
        XCTAssertEqual(store.newestSequence, 1)

        await store.handle(RemoteEvent(channel: "session:\(sessionKey)", data: [
            "kind": "stream",
            "session": sessionKey,
            "stream_id": "item-1",
            "op": "replace",
            "rev": 1,
            "text": "Hello",
            "after_seq": 1,
            "complete": false,
        ]))
        await store.handle(RemoteEvent(channel: "session:\(sessionKey)", data: [
            "kind": "stream",
            "session": sessionKey,
            "stream_id": "item-1",
            "op": "delta",
            "rev": 2,
            "delta": ", world!",
            "after_seq": 1,
            "complete": true,
        ]))

        XCTAssertEqual(store.streamingDrafts.count, 1)
        XCTAssertEqual(store.streamingDrafts.first?.text, "Hello, world!")
        XCTAssertEqual(store.newestSequence, 1)
        XCTAssertEqual(store.messages.count, 1)
        XCTAssertEqual(store.userPrompts.count, 1)
        guard case .message(let draftMsg, _)? = store.timelineItems.last else {
            return XCTFail("Expected streaming message in timeline")
        }
        XCTAssertTrue(draftMsg.isStreaming)
        XCTAssertFalse(draftMsg.isLocal)
        XCTAssertEqual(draftMsg.text, "Hello, world!")
        XCTAssertLessThanOrEqual(draftMsg.seq, -1_000_000)

        // Tail cache must never retain ephemeral streaming drafts.
        ConversationTailCache.flushPendingWrites()
        XCTAssertNil(ConversationTailCache.load(hostID: hostID, sessionKey: sessionKey))

        // Atomic handoff when official seq 2 arrives.
        await store.handle(RemoteEvent(channel: "session:\(sessionKey)", data: [
            "messages": [[
                "seq": 2,
                "role": "assistant",
                "text": "Hello, world!",
                "ts": 1234.0,
            ]],
            "from_seq": 2,
        ]))

        XCTAssertTrue(store.streamingDrafts.isEmpty)
        XCTAssertEqual(store.newestSequence, 2)
        XCTAssertEqual(store.timelineItems.count, 2)
        guard case .message(let officialMsg, _)? = store.timelineItems.last else {
            return XCTFail("Expected official message in timeline")
        }
        XCTAssertEqual(officialMsg.seq, 2)
        XCTAssertFalse(officialMsg.isStreaming)

        ConversationTailCache.flushPendingWrites()
        let cached = ConversationTailCache.load(hostID: hostID, sessionKey: sessionKey)
        XCTAssertEqual(cached?.messages.map(\.seq), [1, 2])
    }

    func testLongHistoryStreamBurst() async throws {
        let store = ConversationStore(sessionKey: "codex:stream-perf", client: nil, live: true)
        let messageCount = 300
        let markdown = String(repeating: "Here is a **detailed** explanation of the change. ", count: 24)
        let messages = (1...messageCount).map { seq in
            ["seq": seq, "role": seq.isMultiple(of: 3) ? "user" : "assistant", "text": "\(seq) \(markdown)"] as [String: Any]
        }
        let snapshot = try JSONDecoder().decode(SessionMessagesResponse.self, from: JSONSerialization.data(withJSONObject: [
            "messages": messages, "oldest_seq": 1, "newest_seq": messageCount, "generation": 1,
        ]))
        store.applySnapshot(snapshot)
        let committed = store.timelineItems
        XCTAssertEqual(committed.count, messageCount)
        let events = (1...240).map { revision in
            RemoteEvent(channel: "session:codex:stream-perf", data: [
                "kind": "stream", "stream_id": "answer", "op": "delta", "rev": revision,
                "delta": "chunk \(revision) ", "after_seq": messageCount,
            ])
        }
        let clock = ContinuousClock()
        let start = clock.now
        for event in events {
            await store.handle(event)
        }
        let elapsed = start.duration(to: clock.now).components
        let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        print("Conversation stream projection: \(ms) ms for \(events.count) events over \(messageCount) committed messages")
        XCTAssertEqual(Array(store.timelineItems.dropLast()), committed)
        XCTAssertEqual(store.messages.count, messageCount)
        XCTAssertEqual(store.newestSequence, messageCount)
        guard case .message(let draft, _)? = store.timelineItems.last else {
            return XCTFail("Missing streaming message")
        }
        XCTAssertTrue(draft.isStreaming)
        XCTAssertEqual(draft.text, (1...events.count).map { "chunk \($0) " }.joined())
    }

    func testDraftSuffixSurvivesHistoryChangesAndDoesNotPublishInvisibleUpdates() async throws {
        useIsolatedCacheDir()
        let key = "codex:stream-test"
        let store = makeStore(sessionKey: key)
        let snapshot = try JSONDecoder().decode(SessionMessagesResponse.self, from: Data(
            #"{"messages":[{"seq":5,"role":"user","text":"Original prompt"}],"oldest_seq":5,"newest_seq":5,"has_more":true,"generation":1}"#.utf8
        ))
        store.applySnapshot(snapshot)
        let original = store.timelineItems
        XCTAssertEqual(store.userPrompts.map(\.text), ["Original prompt"])
        #if DEBUG
        let promptRecomputes = ConversationStore.promptsRecomputes
        #endif

        func send(_ fields: [String: Any]) async throws {
            let channel = "session:\(key)"
            let payload = fields.merging(["session": key]) { value, _ in value }
            let wire = try WireMessage.dumps(WireMessage.event(channel: channel, data: payload))
            await store.handle(RemoteEvent(channel: channel, rawEnvelopeData: wire))
        }
        try await send(["kind": "stream", "stream_id": "a", "op": "replace", "rev": 1, "text": "First", "after_seq": 5])
        try await send(["kind": "stream", "stream_id": "b", "op": "replace", "rev": 1, "text": "Second", "after_seq": 5])
        let draftIDs = store.timelineItems.dropFirst().map(\.id)
        XCTAssertEqual(Array(store.timelineItems.prefix(1)), original)
        XCTAssertEqual(draftIDs.count, 2)
        XCTAssertEqual(store.userPrompts.map(\.text), ["Original prompt"])
        #if DEBUG
        XCTAssertEqual(ConversationStore.promptsRecomputes, promptRecomputes)
        let rebuilds = ConversationStore.timelineRebuilds
        #endif
        try await send(["kind": "stream", "stream_id": "a", "op": "delta", "rev": 2, "complete": false])
        XCTAssertEqual(store.streamingDrafts.first?.rev, 2)
        #if DEBUG
        XCTAssertEqual(ConversationStore.timelineRebuilds, rebuilds)
        #endif
        try await send(["kind": "stream", "stream_id": "a", "op": "replace", "rev": 3, "text": "   "])
        XCTAssertEqual(store.timelineItems.dropFirst().map(\.id), Array(draftIDs.suffix(1)))

        try await send(["kind": "messages", "messages": [["seq": 6, "role": "user", "text": "A newer prompt"]], "from_seq": 6])
        XCTAssertEqual(store.userPrompts.map(\.text), ["Original prompt", "A newer prompt"])
        XCTAssertEqual(store.timelineItems.map(\.id), ["message-5", "message-6"] + draftIDs.suffix(1))

        try await send(["kind": "stream", "stream_id": "b", "op": "clear"])
        XCTAssertEqual(store.timelineItems.map(\.id), ["message-5", "message-6"])
        try await send(["kind": "stream", "stream_id": "a", "op": "delta", "rev": 4, "delta": "Visible"])
        XCTAssertEqual(store.timelineItems.map(\.id), ["message-5", "message-6"] + draftIDs.prefix(1))
        try await send(["kind": "history_reset", "messages": [], "oldest_seq": 0, "newest_seq": 0, "generation": 2])
        XCTAssertTrue(store.timelineItems.isEmpty)
    }

    func testMidTurnSnapshotRestoresActiveStreamsAndResetClearsThem() async {
        useIsolatedCacheDir()
        let store = makeStore()
        let data = try! JSONSerialization.data(withJSONObject: [
            "messages": [["seq": 1, "role": "user", "text": "Hi"]],
            "oldest_seq": 1,
            "newest_seq": 1,
            "has_more": false,
            "generation": 2,
            "active_streams": [[
                "stream_id": "item-live",
                "rev": 3,
                "text": "Partial answer",
                "after_seq": 1,
                "complete": false,
            ]],
        ])
        let snapshot = try! JSONDecoder().decode(SessionMessagesResponse.self, from: data)
        store.applySnapshot(snapshot)

        XCTAssertEqual(store.streamingDrafts.count, 1)
        XCTAssertEqual(store.streamingDrafts.first?.text, "Partial answer")

        await store.handle(RemoteEvent(channel: "session:codex:stream-test", data: [
            "kind": "history_reset",
            "session": "codex:stream-test",
            "messages": [],
            "oldest_seq": 0,
            "newest_seq": 0,
            "has_more": false,
            "generation": 3,
        ]))
        XCTAssertTrue(store.streamingDrafts.isEmpty)
    }

    func testRemoteEventDeliveryCoalescesContiguousTermOutputWithoutResync() async {
        let delivery = RemoteEventDelivery(channel: "term:codex:t1")
        var expected = ""
        for seq in 1...60 {
            let chunk = "line-\(seq)\n"
            expected += chunk
            let payload: [String: Any] = [
                "kind": "output",
                "seq": seq,
                "data": Data(chunk.utf8).base64EncodedString(),
            ]
            let outcome = delivery.push(RemoteEvent(channel: "term:codex:t1", data: payload), size: 64)
            XCTAssertEqual(outcome, .enqueued)
        }
        XCTAssertFalse(delivery.isGapped, "contiguous terminal output burst must coalesce without triggering a gap")
        XCTAssertEqual(delivery.retentionDepth.events, 1)

        let first = await delivery.next()
        delivery.finish()
        XCTAssertEqual(first?.data["first_seq"] as? Int, 1)
        XCTAssertEqual(first?.data["seq"] as? Int, 60)
        let decoded = (first?.data["data"] as? String).flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(decoded, expected)

        // Feed the coalesced output into RemoteTerminalStream and ensure contiguity stays intact.
        let client = RemoteClient(devicePrivateKey: Data(repeating: 0, count: 32))
        defer { client.disconnect() }
        final class RecordingSink: TerminalStreamSink {
            var fed = Data()
            func terminalReset(grid: TerminalGrid, data: Data) { fed = data }
            func terminalFeed(_ data: Data) { fed.append(data) }
            func terminalRevealPrompt(_ query: String) -> Bool { false }
        }
        let sink = RecordingSink()
        let stream = RemoteTerminalStream(sessionKey: "codex:t1", client: client)
        stream.sink = sink
        stream.inspectionHandle([
            "kind": "snapshot",
            "seq": 0,
            "cols": 80,
            "rows": 24,
            "data": Data("boot".utf8).base64EncodedString(),
        ])
        XCTAssertEqual(stream.phase, .live)
        if let first {
            stream.inspectionHandle(first.data)
        }
        XCTAssertEqual(stream.phase, .live)
        XCTAssertEqual(String(decoding: sink.fed, as: UTF8.self), "boot" + expected)
    }
}
