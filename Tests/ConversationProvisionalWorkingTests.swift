import XCTest
@testable import Corral

/// Working must appear the instant text is submitted, then hand over to the
/// host's authoritative attention.
@MainActor
final class ConversationProvisionalWorkingTests: XCTestCase {
    private func store(attention: AttentionKind = .none) -> ConversationStore {
        ConversationStore(sessionKey: "claude:provisional", client: nil, live: true, attention: attention)
    }

    func testProvisionalShowsWorkingBeforeHostConfirms() {
        let store = store()
        XCTAssertEqual(store.displayAttention, .none)
        store.beginProvisionalWorking()
        XCTAssertEqual(store.displayAttention, .working)
        XCTAssertTrue(store.isAssistantWorking)
        XCTAssertEqual(store.attention, .none, "provisional never rewrites the authoritative value")
    }

    func testAuthoritativeWorkingTakesOver() async {
        let store = store()
        store.beginProvisionalWorking()
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "working",
        ]))
        XCTAssertNil(store.provisionalWorkingSince)
        XCTAssertEqual(store.displayAttention, .working)
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "none",
        ]))
        XCTAssertEqual(store.displayAttention, .none)
    }

    func testEarlyIdleSignalDoesNotCancelProvisional() async {
        let store = store()
        store.beginProvisionalWorking()
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "none",
        ]))
        XCTAssertEqual(store.displayAttention, .working, "an idle event inside the grace predates the send")
    }

    func testLateIdleSignalCancelsProvisional() async {
        let store = store()
        store.beginProvisionalWorking(now: Date().addingTimeInterval(-5))
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "none",
        ]))
        XCTAssertEqual(store.displayAttention, .none)
    }

    func testHostProvisionalHintStartsCueWithoutAuthority() async {
        let store = store()
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "working",
            "provisional": true, "live": true,
        ]))
        XCTAssertNotNil(store.provisionalWorkingSince)
        XCTAssertEqual(store.attention, .none)
        XCTAssertEqual(store.displayAttention, .working)
    }

    func testWaitingIsNotMaskedByProvisional() async {
        let store = store(attention: .waiting)
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "working",
            "provisional": true,
        ]))
        XCTAssertNil(store.provisionalWorkingSince)
        XCTAssertEqual(store.displayAttention, .waiting)
    }

    func testRejectedReceiptCancelsProvisional() {
        let store = store()
        store.beginProvisionalWorking()
        store.applyCommandStatus(commandID: "cmd-1", status: "rejected")
        XCTAssertNil(store.provisionalWorkingSince)
        XCTAssertEqual(store.displayAttention, .none)
    }

    func testAttentionEventUpdatesLiveFlag() async {
        let store = store()
        XCTAssertTrue(store.isLive)
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "none", "live": false,
        ]))
        XCTAssertFalse(store.isLive, "attention event with live=false must update ConversationStore.isLive")
        await store.handle(RemoteEvent(channel: "session:claude:provisional", data: [
            "kind": "attention", "session": "claude:provisional", "attention": "working", "live": true,
        ]))
        XCTAssertTrue(store.isLive, "attention event with live=true must restore ConversationStore.isLive")
    }

    func testAuthoritativeAttentionClearsFrozenListWorkingMarkerAndStopButton() async {
        let key = "antigravity:frozen-list-1"
        let listStore = SessionListStore()
        listStore.patchSession(SessionSummary(
            key: key, runtime: "antigravity", sessionID: "frozen-list-1", shortID: "frozenli",
            title: "Forenote", live: true, hosted: true,
            attention: .working, marker: "working"
        ))
        let conv = ConversationStore(sessionKey: key, client: nil, live: true, attention: .working)
        conv.bindMetadataStore(listStore)

        // Before host idle event: both list marker and chat activity show working + stop button.
        let beforeSession = try! XCTUnwrap(listStore.observedSession(for: key))
        let beforeMarker = SessionPresentation.activityMarker(for: beforeSession)
        XCTAssertEqual(beforeMarker, .working)
        XCTAssertEqual(ChatActivityState.resolve(store: conv, connected: true, marker: beforeMarker), .working)

        // Authoritative idle event with explicit empty marker clears frozen list marker.
        await conv.handle(RemoteEvent(channel: "session:\(key)", data: [
            "kind": "attention", "session": key, "attention": "none", "marker": "", "live": true,
        ]))
        let afterSession = try! XCTUnwrap(listStore.observedSession(for: key))
        let afterMarker = SessionPresentation.activityMarker(for: afterSession)
        XCTAssertEqual(afterSession.attention, .none)
        XCTAssertEqual(afterSession.marker, "")
        XCTAssertNil(afterMarker)
        let afterState = ChatActivityState.resolve(store: conv, connected: true, marker: afterMarker)
        XCTAssertNil(afterState)
        XCTAssertFalse(ChatActivityState.hasRunningTurn(
            state: afterState, attention: conv.displayAttention,
            hasRunningTool: conv.hasRunningTool, marker: afterMarker
        ))
    }

    func testMessagesDeltaAndLegacyHostOmittedMarkerClearFrozenWorkingState() async throws {
        let key = "antigravity:frozen-list-2"
        let listStore = SessionListStore()
        listStore.patchSession(SessionSummary(
            key: key, runtime: "antigravity", sessionID: "frozen-list-2", shortID: "frozenl2",
            title: "Forenote", live: true, hosted: true,
            attention: .working, marker: "working"
        ))
        let conv = ConversationStore(sessionKey: key, client: nil, live: true, attention: .working)
        conv.bindMetadataStore(listStore)

        // Messages delta arriving with completed turn + unread attention clears working marker.
        await conv.handle(RemoteEvent(channel: "session:\(key)", data: [
            "kind": "messages",
            "session": key,
            "generation": 1,
            "from_seq": 10,
            "newest_seq": 10,
            "live": true,
            "attention": "unread",
            "marker": "unread",
            "messages": [
                ["seq": 10, "role": "assistant", "text": "Done delivering both apps."],
            ],
        ]))
        let afterDelta = try XCTUnwrap(listStore.observedSession(for: key))
        let deltaMarker = SessionPresentation.activityMarker(for: afterDelta)
        XCTAssertEqual(conv.attention, .unread)
        XCTAssertNil(deltaMarker)
        XCTAssertNil(ChatActivityState.resolve(store: conv, connected: true, marker: deltaMarker))

        // Legacy host omitting `marker` on idle transition still clears stale `working`.
        listStore.patchSession(SessionSummary(
            key: key, runtime: "antigravity", sessionID: "frozen-list-2", shortID: "frozenl2",
            title: "Forenote", live: true, hosted: true,
            attention: .working, marker: "working"
        ))
        await conv.handle(RemoteEvent(channel: "session:\(key)", data: [
            "kind": "attention", "session": key, "attention": "none", "live": true,
        ]))
        let afterLegacy = try XCTUnwrap(listStore.observedSession(for: key))
        XCTAssertEqual(afterLegacy.attention, .none)
        XCTAssertNil(SessionPresentation.activityMarker(for: afterLegacy))
    }

    func testSessionMessagesResponseDecodesOptionalMarker() throws {
        let withEmpty = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "version": 1, "kind": "snapshot", "oldest_seq": 1, "newest_seq": 1,
            "has_more": false, "generation": 1, "live": true,
            "attention": "none", "marker": "", "messages": [],
        ])
        XCTAssertEqual(withEmpty.marker, "")

        let omitted = try RemoteJSONDecoder.decode(SessionMessagesResponse.self, from: [
            "version": 1, "kind": "snapshot", "oldest_seq": 1, "newest_seq": 1,
            "has_more": false, "generation": 1, "live": true,
            "attention": "none", "messages": [],
        ])
        XCTAssertNil(omitted.marker)
    }
}
