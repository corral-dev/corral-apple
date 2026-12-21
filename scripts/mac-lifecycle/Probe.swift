import Foundation
import AppKit
import Observation
import os

extension Duration {
    var milliseconds: Double { Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15 }
}

/// Transport double deliberately ignores cancellation, like an in-flight RPC.
@MainActor
final class RemoteClient {
    enum ConnectionError: Error {
        case notConnected
        case handshakeFailed(String)
        case handshakeRejectedByPeer
        case sendFailed(String)
        case timeout
        case invalidResponse
        case pairingRequired
    }
    var calls: [(String, [String: Any])] = []
    var terminalTraces: [TerminalDiagnosticContext] = []
    func traceTerminal(_ context: TerminalDiagnosticContext, durationMs: Double?, error: (any Error)?,
                       stage: String? = nil) {
        terminalTraces.append(context)
    }
    struct Capabilities {
        var sessionCreateReceipts = false
        var desktopLayout = true
        var terminalPrompt = true
        var terminalPromptDirect = false
        var terminalLatest = false
    }
    var hostCapabilities = Capabilities()
    var readyHandlers: [UUID: @MainActor () -> Void] = [:]
    var subscriptions: [String: AsyncStream<RemoteEvent>.Continuation] = [:]
    func subscribe(channel: String) -> AsyncStream<RemoteEvent> {
        AsyncStream { subscriptions[channel] = $0 }
    }
    func addReadyHandler(onEventGap: Bool = true, _ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID(); readyHandlers[id] = handler; return id
    }
    func removeReadyHandler(_ id: UUID) { readyHandlers[id] = nil }
    func emit(_ payload: [String: Any], channel: String) { subscriptions[channel]?.yield(RemoteEvent(data: payload)) }
    func ready() { for handler in Array(readyHandlers.values) { handler() } }
    var handler: (@MainActor (String, [String: Any]) async throws -> Any)?

    @discardableResult
    func call(_ method: String, params: [String: Any] = [:]) async throws -> Any {
        calls.append((method, params))
        return try await handler?(method, params) ?? [:]
    }

    func call<T: Decodable>(_ method: String, params: [String: Any] = [:], as type: T.Type) async throws -> T {
        let value = try await call(method, params: params)
        if let typed = value as? T { return typed }
        return try RemoteJSONDecoder.decode(type, from: value)
    }

    func collectDiagnosticsJSON() async -> String {
        "{\"client\":{},\"host\":{\"available\":false,\"error_code\":\"not_connected\"}}"
    }
}

struct RemoteCallError: Error { let message: String; var code = "" }

struct RemoteEvent: @unchecked Sendable {
    let data: [String: Any]
    var rawEnvelopeData: Data? { nil }
}
enum WireProtocol {
    static let mShellList = "shell.list", mShellOpen = "shell.open", mShellClose = "shell.close"
    static let mSearchFulltext = "search.fulltext", chLayout = "layout", eUsage = "usage_error"
    static let mLayoutRemoveSession = "layout.removeSession", mLayoutSetFocus = "layout.setFocus"
    static let mLayoutSetGroup = "layout.setGroup", mLayoutWatch = "layout.watch", mLayoutUnwatch = "layout.unwatch"
    static let mLayoutRenameGroup = "layout.renameGroup"
    static let mLayoutPin = "layout.pin", mLayoutPinGroup = "layout.pinGroup", mLayoutCollapse = "layout.collapse"
    static let mRuntimesList = "runtimes.list", mSessionCopy = "session.copy", mSessionHandoff = "session.handoff"
    static let mSessionRestart = "session.restart", mSessionStop = "session.stop", mSessionResume = "session.resume"
    static let mSessionUserPrompts = "session.userPrompts"
    static let mSessionLocateMessage = "session.locate_message"
    static let mSessionNew = "session.new", mSessionGet = "session.get", mSessionDelete = "session.delete"
    static let mSessionExport = "session.export"
    static let mSessionMarkRead = "session.markRead"
    static let mTerminalAttach = "terminal.attach", mTerminalDetach = "terminal.detach"
    static let mTerminalResize = "terminal.resize", mTerminalInput = "terminal.input"
    static let mTerminalResync = "terminal.resync", mInputText = "input.text"
    static let mTerminalLatest = "terminal.latest", mTerminalPrompt = "terminal.prompt"
    static let mTerminalTheme = "terminal.theme"
    static func terminalChannel(sessionKey: String) -> String { "term:" + sessionKey }
}
struct SessionSummary: Codable {
    var key: String
    var runtime: String?
    var attention: String?
    var cwd = ""
    var hosted = false
    var live = false
    init(key: String, cwd: String = "", hosted: Bool = false, live: Bool = false) {
        self.key = key
        self.cwd = cwd
        self.hosted = hosted
        self.live = live
    }
    /// Host payloads omit false flags, so a test double must not require them.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        hosted = try container.decodeIfPresent(Bool.self, forKey: .hosted) ?? false
        live = try container.decodeIfPresent(Bool.self, forKey: .live) ?? false
    }
}
struct RichMessage {
    let seq: Int
    let role: String
    let chatBodyText: String?
    let timestamp: Double?
}
struct SessionUserPromptsResponse: Decodable {
    struct Prompt: Decodable { let seq: Int; let text: String? }
    let prompts: [Prompt]
    let generation: Int
}
enum ActiveRuntimeVisibility {
    static func isListVisible(_ session: SessionSummary) -> Bool { true }
    static func isListVisible(runtime: String?, key: String, installedIDs: Set<String>?) -> Bool {
        guard let runtime, let installedIDs else { return true }
        return installedIDs.contains(runtime)
    }
}
struct RuntimeEntry: Decodable {
    var id: String
    var name: String { id }
    var isActive: Bool { true }
    var isInstalled: Bool { true }
}
@MainActor final class FollowUpQueueStub {
    func migrate(hostID: String, from oldKey: String, to newKey: String) {}
    func clearSession(hostID: String, sessionKey: String) {}
}
@MainActor final class AppModel {
    struct Host { let hostID: String }
    var selectedHost: Host?
    var connectedHostID: String?
    var client: RemoteClient?
    let restarts = SessionRestartTracker()
    let followUpQueue = FollowUpQueueStub()
}
@MainActor final class SessionListStore {
    var installedRuntimes: [RuntimeEntry]?
    var installedRuntimeIDs: Set<String>?
    func isRuntimeVisible(_ session: SessionSummary) -> Bool {
        ActiveRuntimeVisibility.isListVisible(runtime: session.runtime, key: session.key, installedIDs: installedRuntimeIDs)
    }
    var sessions: [String: SessionSummary] = [:]
    var windowSessions: [SessionSummary] { Array(sessions.values) }
    var opened: Set<String> = []
    func patchSession(_ session: SessionSummary) { sessions[session.key] = session }
    func applySessionEvent(_ session: SessionSummary) { sessions[session.key] = session }
    func rememberOpened(_ session: SessionSummary) { opened.insert(session.key) }
    func revealSession(_ session: SessionSummary) { rememberOpened(session); patchSession(session) }
    func isDeleted(_ key: String) -> Bool { false }
    /// Provisional → canonical keys, resolved like the production store.
    var aliases: [String: String] = [:]
    func session(for key: String) -> SessionSummary? { sessions[resolvedKey(key)] }
    func resolvedKey(_ key: String) -> String { aliases[key] ?? key }
    func removeSession(key: String) { sessions[key] = nil }
    /// Mirrors the production store: only an unread row reports a local clear.
    func markReadLocally(key: String) -> Bool {
        let resolved = resolvedKey(key)
        guard var session = sessions[resolved], session.attention == "unread" else { return false }
        session.attention = nil
        sessions[resolved] = session
        return true
    }
}
@MainActor final class HostSessionFeed {
    var listStore = SessionListStore()
    func refresh(showLoading: Bool) async {}
}
// Lifecycle fixtures have no mounted conversation views or disk-backed tails.
enum ConversationTailCache { static func clearMemoryCache() {} }
@MainActor final class ConversationStore {
    let visibleMessages: [RichMessage] = []
    init(sessionKey: String, client: RemoteClient?, live: Bool, attention: String?, hostID: String) {}
    func bindMetadataStore(_ store: SessionListStore) {}
}
@MainActor final class MacPaneSurfaceCache {
    struct Entry { let store: ConversationStore? }
    var makeStore: ((SessionSummary, AppModel, SessionListStore?) -> ConversationStore)?
    func existingEntry(for key: String) -> Entry? { nil }
    var renames: [(String, String)] = []
    func reset() {}
    func evict(_ key: String) {}
    func evictDormant(visible: Set<String>) {}
    func releaseDetachedTextViews() {}
    func rename(_ old: String, to new: String) { renames.append((old, new)) }
}
// Transport-only fixture: memory pressure and emulator rendering are tested elsewhere.
@MainActor enum ClientMemoryPressure {
    static var isHandlingSystemPressure: Bool { false }
    static var systemPressureIsCritical: Bool { false }
    static func install() {}
    static func addHandler(_ handler: @escaping @MainActor () -> Void) -> UUID { UUID() }
}
@MainActor final class MacTerminalSessions {
    func reset() {}
    func close(_ key: String) {}
    func releaseHiddenRenderers(staggered: Bool = false, keepMostRecent: Bool = false) {}
    func migrate(from oldKey: String, to newKey: String) {}
}

// This transport-only harness has no mounted views. Native reading restoration
// is verified by the real app/table scenario instead.
extension MacWorkspace { func rememberReadingPosition() {} }

// The standalone lifecycle probe does not link the SwiftTerm view. Its
// workspace fixtures have no laid-out terminal body; fitting is an Xcode/runtime check.
enum TerminalAppearance {
    static func fittingGrid(for size: CGSize, interfaceScale: CGFloat = 1) -> TerminalGrid? {
        preconditionFailure("Terminal geometry requires the native app acceptance path")
    }
}

enum SessionActionsMenu {
    static func decodeNewSession(from value: Any) throws -> SessionSummary {
        if let session = value as? SessionSummary { return session }
        guard let payload = value as? [String: Any], let session = payload["session"] else { throw ProbeError.failed }
        return try RemoteJSONDecoder.decode(SessionSummary.self, from: session)
    }
    static func failureMessage(for error: Error) -> String { error.localizedDescription }
}

@MainActor
final class Gate {
    struct Value: @unchecked Sendable { let raw: Any }
    var continuation: CheckedContinuation<Value, any Error>?
    func wait() async throws -> Any {
        try await withCheckedThrowingContinuation { continuation = $0 }.raw
    }
    func succeed(_ value: Any) { continuation?.resume(returning: Value(raw: value)); continuation = nil }
    func fail() { continuation?.resume(throwing: ProbeError.failed); continuation = nil }
}
enum ProbeError: Error { case failed }
@MainActor final class Flag { var value = false }
@MainActor final class Sink: TerminalStreamSink {
    var reveals: [String] = []
    var revealResult = true
    func terminalRevealPrompt(_ query: String) -> Bool { reveals.append(query); return revealResult }
    var resets = 0, outputs = 0
    func terminalReset(grid: TerminalGrid, data: Data) { resets += 1 }
    func terminalFeed(_ data: Data) { outputs += 1 }
}

@main
struct LifecycleProbe {
    @MainActor static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message)
    }
    @MainActor static func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
    @MainActor static func response(_ key: String) throws -> FulltextSearchResponse {
        try RemoteJSONDecoder.decode(FulltextSearchResponse.self, from: [
            "total": 1, "matches": [["key": key, "title": key, "lines": []]],
        ])
    }
    @MainActor static func searchRegressions() async throws {
        let client = RemoteClient(), store = FulltextSearchStore(), old = Gate(), fresh = Gate()
        client.handler = { _, params in try await (params["q"] as? String == "old" ? old : fresh).wait() }
        let a = Task { await store.search("old", client: client) { $0 === client } }
        await settle()
        store.invalidate()
        let b = Task { await store.search("new", client: client) { $0 === client } }
        await settle()
        fresh.succeed(try response("new")); await b.value
        old.fail(); await a.value
        check(store.result?.matches.first?.key == "new" && store.errorMessage == nil,
              "old failure replaced a newer successful search")

        let pending = Gate()
        client.handler = { _, _ in try await pending.wait() }
        let c = Task { await store.search("same", client: client) { $0 === client } }
        await settle(); store.invalidate()
        check(!store.isSearching && store.result == nil && store.errorMessage == nil,
              "clearing/dismissing a search retained old presentation")
        pending.succeed(try response("stale")); await c.value
        check(store.result == nil, "late response repopulated cleared search")

        let canceled = Gate()
        client.handler = { _, _ in try await canceled.wait() }
        let d = Task { await store.search("cancel", client: client) { $0 === client } }
        await settle(); d.cancel(); canceled.fail(); await d.value
        check(store.errorMessage == nil && !store.isSearching, "cancelled failure became a visible error")

        let replaced = Gate(); var current = true
        client.handler = { _, _ in try await replaced.wait() }
        let e = Task { await store.search("host", client: client) { _ in current } }
        await settle(); current = false
        replaced.succeed(try response("other-host")); await e.value
        check(store.result == nil, "replaced client's response was accepted")
        var attempts = 0
        client.handler = { _, _ in
            attempts += 1
            if attempts == 1 { throw ProbeError.failed }
            return try response("recovered")
        }
        await store.search("retry", client: client) { $0 === client }
        check(attempts == 2 && store.result?.matches.first?.key == "recovered" && store.errorMessage == nil,
              "transient read-only search failure was not retried")
        let calls = client.calls.count
        store.prepare("  retry  ", client: client)
        check(!store.isSearching && store.result != nil, "equal trimmed query discarded completed result")
        await store.search("  retry  ", client: client) { $0 === client }
        check(client.calls.count == calls, "equal trimmed query repeated remote search")
        store.cancelPending()
        await store.search("retry", client: client) { $0 === client }
        check(client.calls.count == calls && store.result?.matches.first?.key == "recovered",
              "closing and reopening search discarded accepted results")
        let browser = MacNavigationState()
        browser.selectHost("first")
        browser.host.search.query = "remember"
        browser.host.search.selection = "old"
        browser.host.history.visit("old")
        browser.selectHost("second")
        check(browser.host.search.query.isEmpty && browser.host.history.keys.isEmpty, "host search/history leaked")
        browser.selectHost("first")
        check(browser.host.search.query == "remember" && browser.host.search.selection == "old"
              && browser.host.history.current == "old", "host search/history was lost on return")
        store.prepare("edited", client: client)
        check(store.isSearching && store.result == nil, "debounce interval has no loading feedback")
        store.prepare("  ", client: client)
        check(!store.isSearching && store.result == nil, "blank query retained loading")

        // Hosts before search.fulltext answer usage_error: no retries, no error, no repeat calls.
        let legacy = RemoteClient(), legacyStore = FulltextSearchStore()
        legacy.handler = { _, _ in throw RemoteCallError(message: "unsupported", code: "usage_error") }
        await legacyStore.search("body", client: legacy) { $0 === legacy }
        check(legacyStore.isUnsupported && legacyStore.errorMessage == nil && legacy.calls.count == 1,
              "older host was retried or reported as a failure")
        legacyStore.prepare("next", client: legacy)
        await legacyStore.search("next", client: legacy) { $0 === legacy }
        check(!legacyStore.isSearching && legacy.calls.count == 1, "known older host was asked again")
        print("PASS search: stale failure, cleared query, cancellation, replaced client, transient retry, older host")
    }
    @MainActor static func searchOpeningRegressions() async throws {
        let model = AppModel(), client = RemoteClient(), feed = HostSessionFeed(), workspace = MacWorkspace()
        model.client = client
        workspace.attach(appModel: model)
        workspace.selectHost("a")
        workspace.feed = feed
        client.handler = { _, _ in SessionSummary(key: "old-history", cwd: "acceptance") }
        let opened = try await workspace.openSearchResult("old-history")
        check(opened && workspace.focusedKey == "old-history" && feed.listStore.session(for: "old-history") != nil,
              "uncached full-text hit opened a pane without a summary")
        check(feed.listStore.opened.contains("old-history"), "opened history was not retained")
        let calls = client.calls.count
        _ = try await workspace.openSearchResult("old-history")
        check(client.calls.count == calls, "cached history repeated session.get")
        let pending = Gate()
        client.handler = { _, _ in try await pending.wait() }
        let task = Task { try await workspace.openSearchResult("other-history") }
        await settle()
        workspace.selectHost("b")
        pending.succeed(SessionSummary(key: "other-history"))
        let staleOpened = try await task.value
        check(!staleOpened && workspace.paneKeys.isEmpty && feed.listStore.session(for: "other-history") == nil,
              "late lookup opened history on another host")
        workspace.feed = feed
        let canceled = Gate()
        client.handler = { _, _ in try await canceled.wait() }
        let canceledTask = Task { try await workspace.openSearchResult("canceled") }
        await settle(); canceledTask.cancel()
        canceled.succeed(SessionSummary(key: "canceled"))
        let canceledOpened = try await canceledTask.value
        check(!canceledOpened && workspace.paneKeys.isEmpty, "dismissed search still navigated")
        client.handler = { _, _ in throw ProbeError.failed }
        do {
            _ = try await workspace.openSearchResult("missing")
            preconditionFailure("lookup failure opened a pane")
        } catch { check(workspace.paneKeys.isEmpty, "lookup failure changed workspace") }
        print("PASS search opening: uncached history, cached fast path, host switch, cancellation, failure")
    }
    @MainActor static func resumeRegressions() async throws {
        let model = AppModel(), client = RemoteClient(), feed = HostSessionFeed(), workspace = MacWorkspace()
        model.client = client; workspace.attach(appModel: model); workspace.selectHost("a"); workspace.feed = feed
        feed.listStore.patchSession(SessionSummary(key: "ended"))
        client.handler = { _, _ in ["session": ["key": "ended", "cwd": "acceptance", "hosted": true]] }
        let resumed = await workspace.resume("ended")
        check(resumed && feed.listStore.session(for: "ended")?.hosted == true,
              "successful resume waited for a list broadcast to mark the pane hosted")
        feed.listStore.patchSession(SessionSummary(key: "ended"))
        await workspace.restart("ended")
        check(feed.listStore.session(for: "ended")?.hosted == true,
              "explicit restart waited for a list broadcast to mark the pane hosted")
        let pending = Gate()
        client.handler = { _, _ in try await pending.wait() }
        let old = Task { await workspace.resume("ended") }
        await settle(); workspace.selectHost("b")
        let next = HostSessionFeed(); workspace.feed = next
        pending.succeed(["session": ["key": "ended", "cwd": "acceptance", "hosted": true]])
        let accepted = await old.value
        check(!accepted && next.listStore.session(for: "ended") == nil,
              "a late resume response changed the next host's feed")
        print("PASS resume: immediate hosted state, explicit restart, stale host response")
    }
    @MainActor static func workspaceRegressions() async throws {
        let model = AppModel(), workspace = MacWorkspace(), a = RemoteClient(), b = RemoteClient()
        let oldLayout = Gate(), fork = Gate()
        let delayed = Flag()
        a.handler = { method, _ in
            if method == WireProtocol.mLayoutWatch {
                if delayed.value { return try await oldLayout.wait() }
                return DesktopLayout(revision: 100, groups: [], pinnedSessions: ["a": 1])
            }
            if method == WireProtocol.mSessionCopy { return try await fork.wait() }
            return ["runtimes": []] as [String: Any]
        }
        b.handler = { method, _ in
            if method == WireProtocol.mLayoutWatch {
                return DesktopLayout(revision: 5, groups: [], pinnedSessions: ["b": 1])
            }
            return ["runtimes": []] as [String: Any]
        }
        model.client = a; workspace.attach(appModel: model); workspace.selectHost("a")
        workspace.startLayoutWatch(); await settle()
        check(workspace.layout.revision == 100, "host A layout did not load")
        workspace.restorePanes(["same", "a"]); workspace.setMode(.terminal, for: "same")
        workspace.setPromptsCardOpen(true, for: "a")
        delayed.value = true; a.ready(); await settle()
        let creating = Task { await workspace.fork(SessionSummary(key: "a")) }
        await settle()
        model.client = b; workspace.selectHost("b"); workspace.startLayoutWatch(); await settle()
        check(workspace.layout.revision == 5 && workspace.layout.pinnedSessions["b"] != nil,
              "lower revision on host B was rejected")
        check(workspace.paneKeys.isEmpty && workspace.focusedKey == nil
              && workspace.promptsCardChoice(for: "a") == nil && workspace.mode(for: "same") == .chat,
              "switching hosts retained another machine's workspace state")
        oldLayout.succeed(DesktopLayout(revision: 200, groups: [], pinnedSessions: ["a": 1]))
        fork.succeed(SessionSummary(key: "late-a")); await creating.value; await settle()
        check(workspace.layout.revision == 5 && workspace.paneKeys.isEmpty,
              "obsolete host response changed new host layout or panes")
        // A queued background layout change must not execute on the next host.
        model.client = b; workspace.selectHost("b"); workspace.restorePanes(["b"])
        workspace.addPane("b2", project: "b-project")
        let writesBefore = a.calls.count
        model.client = a; workspace.selectHost("a"); await settle()
        check(a.calls.count == writesBefore, "queued host B group write ran on host A")
        check(workspace.mode(for: "same") == .terminal, "host-scoped pane mode was not remembered")
        workspace.stopLayoutWatch()
        print("PASS workspace: lower host revision, clean switch, late layout/fork, scoped modes")
    }
    @MainActor static func terminalRegressions() async throws {
        let client = RemoteClient(), stream = RemoteTerminalStream(sessionKey: "reconnect", client: client), sink = Sink()
        stream.sink = sink; stream.start(); stream.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle()
        let snapshot: [String: Any] = ["kind": "snapshot", "seq": 100, "cols": 80, "rows": 24,
                                        "data": Data("screen".utf8).base64EncodedString()]
        client.emit(snapshot, channel: "term:reconnect"); await settle()
        check(stream.phase == .live, "initial snapshot was not live")
        client.ready(); await settle()
        check(client.calls.filter { $0.0 == WireProtocol.mTerminalAttach }.count == 2,
              "connection recovery did not reattach")
        check(stream.phase == .connecting, "reconnect retained a stale live state")
        var fresh = snapshot; fresh["seq"] = 1
        client.emit(fresh, channel: "term:reconnect"); await settle()
        check(sink.resets == 2 && stream.phase == .live, "reconnect rejected reset stream sequence")
        stream.stop(); await settle()
        check(client.readyHandlers.isEmpty, "stopped terminal retained a ready handler")

        let slow = RemoteClient(), gate = Gate()
        slow.handler = { method, _ in
            if method == WireProtocol.mTerminalAttach { return try await gate.wait() }
            return [:] as [String: Any]
        }
        let closed = RemoteTerminalStream(sessionKey: "close", client: slow)
        closed.start(); closed.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle()
        closed.stop(); gate.succeed([:] as [String: Any]); await settle()
        check(slow.calls.map(\.0) == [WireProtocol.mTerminalAttach, WireProtocol.mTerminalDetach],
              "close during attach did not release the host subscription")

        let replacementClient = RemoteClient(), firstAttach = Gate()
        let delayedAttach = Flag()
        replacementClient.handler = { method, _ in
            if method == WireProtocol.mTerminalAttach, !delayedAttach.value {
                delayedAttach.value = true; return try await firstAttach.wait()
            }
            return [:] as [String: Any]
        }
        let old = RemoteTerminalStream(sessionKey: "replace", client: replacementClient)
        old.start(); old.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle(); old.stop()
        let new = RemoteTerminalStream(sessionKey: "replace", client: replacementClient)
        new.start(); new.updateFit(TerminalGrid(cols: 90, rows: 30)); await settle()
        firstAttach.succeed([:] as [String: Any]); await settle()
        check(replacementClient.calls.map(\.0) == [WireProtocol.mTerminalAttach, WireProtocol.mTerminalDetach,
                                                  WireProtocol.mTerminalAttach],
              "old view detached a replacement attachment")
        new.stop(); await settle()

        let resizing = RemoteClient(), failed = Flag()
        resizing.handler = { method, _ in
            if method == WireProtocol.mTerminalResize, !failed.value { failed.value = true; throw ProbeError.failed }
            return [:] as [String: Any]
        }
        let fitted = RemoteTerminalStream(sessionKey: "resize", client: resizing)
        fitted.start(); fitted.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle()
        fitted.updateFit(TerminalGrid(cols: 100, rows: 30))
        try? await Task.sleep(for: .milliseconds(600)); await settle()
        check(resizing.calls.filter { $0.0 == WireProtocol.mTerminalResize }.count == 2,
              "transient resize failure did not retry unchanged fit")
        fitted.updateFit(TerminalGrid(cols: 100, rows: 30))
        try? await Task.sleep(for: .milliseconds(200))
        check(resizing.calls.filter { $0.0 == WireProtocol.mTerminalResize }.count == 2,
              "successful resize acknowledgement was not retained")
        fitted.stop(); await settle()
        print("PASS terminal: reattach/snapshot, close during attach, replacement ordering, resize retry")
    }
    @MainActor static func terminalFirstFrameRegressions() async {
        let client = RemoteClient()
        let stream = RemoteTerminalStream(sessionKey: "lost-first-frame", client: client)
        let sink = Sink()
        stream.sink = sink
        client.handler = { method, _ in
            if method == WireProtocol.mTerminalResync {
                client.emit(["kind": "snapshot", "seq": 2, "cols": 80, "rows": 24,
                             "data": Data("recovered first frame".utf8).base64EncodedString()],
                            channel: "term:lost-first-frame")
            }
            return [:] as [String: Any]
        }
        stream.start()
        stream.updateFit(TerminalGrid(cols: 80, rows: 24))
        // The attach reply succeeds, but its first snapshot never arrives.
        // Unsynchronized output must not masquerade as a complete screen.
        client.emit(["kind": "output", "seq": 1, "data": Data("partial".utf8).base64EncodedString()],
                    channel: "term:lost-first-frame")
        let deadline = ContinuousClock.now + .seconds(8)
        while stream.phase == .connecting, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(stream.phase == .live && sink.resets == 1,
              "successful attach without a first snapshot stayed Connecting instead of resyncing")
        check(client.calls.filter { $0.0 == WireProtocol.mTerminalAttach }.count == 1,
              "first-frame recovery reattached or started the agent")
        check(client.calls.filter { $0.0 == WireProtocol.mTerminalResync }.count == 1,
              "first-frame recovery did not request exactly one fresh snapshot")
        stream.stop(); await settle()

        let silent = RemoteClient(), missing = RemoteTerminalStream(sessionKey: "silent", client: silent)
        missing.start(); missing.updateFit(TerminalGrid(cols: 80, rows: 24))
        let failureDeadline = ContinuousClock.now + .seconds(8)
        while silent.calls.filter({ $0.0 == WireProtocol.mTerminalResync }).count < 2,
              ContinuousClock.now < failureDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(missing.phase == .connecting, "terminal without snapshots stayed self-healing instead of entering a failure/Retry screen")
        check(silent.calls.filter { $0.0 == WireProtocol.mTerminalResync }.count == 2,
              "missing-frame recovery was not rate-limited by backoff")
        silent.emit(["kind": "snapshot", "seq": 3, "cols": 80, "rows": 24,
                     "data": Data("self-healed frame".utf8).base64EncodedString()], channel: "term:silent")
        await settle()
        check(missing.phase == .live, "missing-frame stream did not self-heal when a snapshot arrived")
        missing.stop(); await settle()

        let startingClient = RemoteClient(), starting = RemoteTerminalStream(sessionKey: "host-starting", client: startingClient)
        var attachAttempts = 0
        startingClient.handler = { method, _ in
            if method == WireProtocol.mTerminalAttach {
                attachAttempts += 1
                if attachAttempts < 3 {
                    throw RemoteCallError(message: "The development machine is still starting up. Please try again in a moment",
                                          code: "unavailable")
                }
                startingClient.emit(["kind": "snapshot", "seq": 1, "cols": 80, "rows": 24,
                                     "data": Data("healed".utf8).base64EncodedString()], channel: "term:host-starting")
            }
            return [:] as [String: Any]
        }
        starting.start(); starting.updateFit(TerminalGrid(cols: 80, rows: 24))
        let healDeadline = ContinuousClock.now + .seconds(5)
        while starting.phase == .connecting, ContinuousClock.now < healDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(starting.phase == .live && attachAttempts == 3,
              "terminal attach did not self-heal after host-starting errors")
        starting.stop(); await settle()

        let delayed = RemoteClient(), resyncGate = Gate()
        let stopped = RemoteTerminalStream(sessionKey: "late-frame", client: delayed)
        delayed.handler = { method, _ in
            if method == WireProtocol.mTerminalResync { return try await resyncGate.wait() }
            return [:] as [String: Any]
        }
        stopped.start(); stopped.updateFit(TerminalGrid(cols: 80, rows: 24))
        let resyncDeadline = ContinuousClock.now + .seconds(6)
        while resyncGate.continuation == nil, ContinuousClock.now < resyncDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(resyncGate.continuation != nil, "missing first frame never requested resync")
        stopped.stop(); await settle()
        delayed.handler = { method, _ in
            if method == WireProtocol.mTerminalAttach {
                delayed.emit(["kind": "snapshot", "seq": 4, "cols": 80, "rows": 24,
                              "data": Data("new generation".utf8).base64EncodedString()],
                             channel: "term:late-frame")
            }
            return [:] as [String: Any]
        }
        stopped.start(); await settle()
        check(stopped.phase == .live, "reopened terminal did not receive its new frame")
        resyncGate.fail(); await settle()
        check(stopped.phase == .live, "retired resync failure replaced a new live terminal")
        delayed.emit(["kind": "ended", "seq": 5], channel: "term:late-frame"); await settle()
        try? await Task.sleep(for: .milliseconds(3200))
        check(stopped.phase == .ended && delayed.calls.filter { $0.0 == WireProtocol.mTerminalResync }.count == 1,
              "a live or ended terminal retained first-frame recovery")
        check(delayed.calls.allSatisfy { [WireProtocol.mTerminalAttach, WireProtocol.mTerminalDetach,
                                          WireProtocol.mTerminalResync].contains($0.0) },
              "frame recovery sent input or restarted an agent")
        stopped.stop(); await settle()
        print("PASS terminal first frame: lost frame, bounded failure, retry, retired RPC and ended cleanup")
    }

    @MainActor static func promptNavigationRegressions() async {
        let client = RemoteClient(), stream = RemoteTerminalStream(sessionKey: "prompt", client: client), sink = Sink()
        stream.sink = sink; stream.start(); stream.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle()
        client.emit(["kind": "snapshot", "seq": 1, "cols": 80, "rows": 24,
                     "data": Data("screen".utf8).base64EncodedString()], channel: "term:prompt")
        await settle()
        client.handler = { _, _ in ["query": "host resolved text"] }
        let error = await stream.navigatePrompt(seq: 7, historyGeneration: 9)
        check(error == .landed && sink.reveals == ["host resolved text"], "local navigation did not use host identity")
        check(!client.calls.contains { $0.1["native"] as? Bool == true }, "local jump sent agent input")
        sink.revealResult = false
        let attempts = sink.reveals.count
        let miss = await stream.navigatePrompt(seq: 8, historyGeneration: 9)
        check(miss == .failed, "missing buffer did not report a row-level failure")
        check(sink.reveals.count == attempts + 1, "unavailable host text was repeatedly searched without a new snapshot")
        check(!client.calls.contains { $0.1["native"] as? Bool == true }, "history miss sent native navigation")
        // The offset proves the host still retains the target. Only an
        // ordered snapshot supplies it; a resolve response cannot move a view.
        let resets = sink.resets
        client.handler = { method, params in
            if method == "terminal.prompt" { return ["query": "older retained text", "offset": 1800] }
            if method == WireProtocol.mTerminalResync {
                check(params["history"] as? Int == 10_000, "prompt resync did not request retained history")
                sink.revealResult = true
                client.emit(["kind": "snapshot", "seq": 2, "cols": 80, "rows": 24,
                             "data": Data("older history".utf8).base64EncodedString()], channel: "term:prompt")
            }
            return [:]
        }
        let retainedResult = await stream.navigatePrompt(seq: 8, historyGeneration: 9)
        check(retainedResult == .landed, "retained history did not report arrival")
        check(sink.resets > resets && sink.reveals.last == "older retained text", "extended snapshot was not revealed")
        client.handler = { _, _ in throw NSError(domain: "fixture", code: 1) }
        let failedResult = await stream.navigatePrompt(seq: 8, historyGeneration: 9)
        check(failedResult == .failed && stream.phase == .live,
              "optional lookup failure affected the live terminal")
        let gate = Gate()
        client.handler = { method, _ in
            if method == "terminal.prompt" { return try await gate.wait() }
            return [:]
        }
        let pending = Task { await stream.navigatePrompt(seq: 9, historyGeneration: 9) }
        await settle()
        let reveals = sink.reveals.count
        stream.stop()
        gate.succeed(["query": "late old session"])
        _ = await pending.value
        check(sink.reveals.count == reveals, "late resolve navigated a retired terminal")
        stream.start(); stream.updateFit(TerminalGrid(cols: 80, rows: 24)); await settle()
        client.emit(["kind": "snapshot", "seq": 1, "cols": 80, "rows": 24,
                     "data": Data("screen".utf8).base64EncodedString()], channel: "term:prompt")
        await settle()
        let older = Gate()
        client.handler = { method, params in
            if method == "terminal.prompt", params["seq"] as? Int == 10 { return try await older.wait() }
            return ["query": "new selection"]
        }
        sink.revealResult = true
        let oldRequest = Task { await stream.navigatePrompt(seq: 10, historyGeneration: 9) }
        await settle()
        _ = await stream.navigatePrompt(seq: 11, historyGeneration: 9)
        let latestReveals = sink.reveals
        older.succeed(["query": "obsolete selection"])
        _ = await oldRequest.value
        check(sink.reveals == latestReveals, "older selection navigated after a newer selection")
        let typingGate = Gate()
        client.handler = { method, _ in
            if method == "terminal.prompt" { return try await typingGate.wait() }
            return [:]
        }
        let beforeTyping = sink.reveals
        let interrupted = Task { await stream.navigatePrompt(seq: 12, historyGeneration: 9) }
        await settle()
        stream.input.send(Array("next ordinary message\r".utf8)[...])
        await settle()
        typingGate.succeed(["query": "old selection", "offset": 1800])
        _ = await interrupted.value
        check(sink.reveals == beforeTyping, "late prompt lookup took over after ordinary input")
        check(client.calls.contains { $0.0 == WireProtocol.mTerminalInput }, "prompt lookup blocked ordinary input")
        client.hostCapabilities.terminalPromptDirect = true
        let nativeStart = client.calls.count
        let localReveals = sink.reveals
        client.handler = { _, params in
            if params["native"] as? Bool == true { return [:] }
            return ["query": "fullscreen native prompt", "occurrence": 2, "total": 3]
        }
        _ = await stream.navigatePrompt(seq: 35, historyGeneration: 9)
        let nativeCalls = Array(client.calls.dropFirst(nativeStart)).filter { $0.0 == "terminal.prompt" }
        check(nativeCalls.count == 2, "fullscreen host was not asked to locate the selected prompt")
        check(nativeCalls.last?.1["native"] as? Bool == true, "native capability was ignored")
        check(nativeCalls[0].1["navigation"] as? String == nativeCalls[1].1["navigation"] as? String,
              "native phase lost navigation identity")
        check(nativeCalls[1].1["seq"] as? Int == 35 && nativeCalls[1].1["generation"] as? Int == 9,
              "native phase used card text instead of history identity")
        check(sink.reveals == localReveals, "fullscreen target was falsely resolved from a pinned local header")
        client.handler = { _, params in
            if params["native"] as? Bool == true { throw NSError(domain: "native fixture", code: 2) }
            return ["query": "native miss"]
        }
        let nativeMiss = await stream.navigatePrompt(seq: 36, historyGeneration: 9)
        check(nativeMiss == .failed && stream.phase == .live, "native failure damaged the terminal")
        stream.input.send(Array("ordinary typing after native failure".utf8)[...])
        await settle()
        check(client.calls.last?.0 == WireProtocol.mTerminalInput, "native failure blocked ordinary typing")
        // Latest invalidates old prompt replies and never reclaims after typing.
        let oldPrompt = Gate()
        client.hostCapabilities.terminalLatest = true
        client.handler = { method, _ in
            if method == "terminal.prompt" { return try await oldPrompt.wait() }
            return ["ok": true]
        }
        let pendingPrompt = Task { await stream.navigatePrompt(seq: 40, historyGeneration: 9) }
        await settle()
        let beforeLatest = sink.reveals
        let returnedLatest = await stream.returnToLatest()
        check(returnedLatest, "native latest request did not complete")
        oldPrompt.succeed(["query": "obsolete prompt"])
        _ = await pendingPrompt.value
        check(sink.reveals == beforeLatest, "latest allowed a late prompt reveal")
        check(client.calls.contains { $0.0 == WireProtocol.mTerminalLatest && $0.1["navigation"] is String },
              "latest did not use a session-scoped navigation identity")
        let delayedLatest = Gate()
        client.handler = { method, _ in
            if method == WireProtocol.mTerminalLatest { return try await delayedLatest.wait() }
            return [:]
        }
        let pendingLatest = Task { await stream.returnToLatest() }
        await settle()
        stream.input.send(Array("typing while latest returns".utf8)[...])
        delayedLatest.succeed(["ok": true])
        let typedLatest = await pendingLatest.value
        check(!typedLatest, "late latest completion took over after typing")
        let retiredLatest = Gate()
        client.handler = { _, _ in try await retiredLatest.wait() }
        let retiring = Task { await stream.returnToLatest() }
        await settle()
        stream.stop()
        retiredLatest.succeed(["ok": true])
        let retiredResult = await retiring.value
        check(!retiredResult, "retired stream accepted a latest response")
        print("PASS prompt/latest lifecycle: native latest, stale prompt, typing and retired responses")
    }

    @MainActor static func selectionCopyRegressions() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 620, height: 2000))
        text.isEditable = false
        text.isSelectable = true
        text.string = "Selected message range\n" + String(repeating: "Long reply\n", count: 200)
        scroll.documentView = text
        window.contentView = scroll
        check(window.makeFirstResponder(text), "message text could not become responder")
        let workspace = MacWorkspace()
        workspace.paneFrames["message"] = CGRect(x: 0, y: 0, width: 640, height: 400)
        let serial = workspace.keyFocusSerial
        text.setSelectedRange(NSRange(location: 0, length: 0))
        workspace.claimKeysAfterClick(in: "message", window: window)
        check(workspace.keyFocusSerial == serial && window.firstResponder === text,
              "starting a message selection requested composer focus")
        text.setSelectedRange(NSRange(location: 0, length: 8))
        workspace.claimKeysAfterClick(in: "message", window: window)
        check(workspace.keyFocusSerial == serial && window.firstResponder === text,
              "long clipped message selection requested composer focus")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        let copied = text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes)
        check(copied && pasteboard.string(forType: .string) == "Selected",
              "native selection did not copy exactly the selected range")
        window.makeFirstResponder(nil)
        workspace.claimKeysAfterClick(in: "message", window: window)
        check(workspace.keyFocusSerial == serial + 1,
              "non-text pane click stopped requesting composer focus")
        print("PASS selection: drag start, long clipped text, native range copy, blank-pane focus")
    }

    @MainActor static func splitProjectRegressions() async {
        _ = NSApplication.shared
        let model = AppModel(), client = RemoteClient(), feed = HostSessionFeed(), workspace = MacWorkspace()
        model.client = client
        workspace.attach(appModel: model)
        workspace.selectHost("host")
        workspace.feed = feed
        let a = SessionSummary(key: "a", cwd: "/tmp/project-a/")
        let a2 = SessionSummary(key: "a2", cwd: "/tmp/project-a")
        let b = SessionSummary(key: "b", cwd: "/tmp/project-b")
        for session in [a, a2, b] { feed.listStore.patchSession(session) }
        workspace.restorePanes([a.key])
        check(!workspace.canAddSessionToSplit(b), "another project's session was offered for this split")
        workspace.addPane(b.key, project: a.cwd)
        check(workspace.paneKeys == [a.key], "a mismatched session entered a split")
        workspace.addPane(a2.key, project: a2.cwd)
        check(workspace.paneKeys == [a.key, a2.key], "matching project path with trailing slash was rejected")
        workspace.addPane("shell:12345678", project: b.cwd)
        check(workspace.splitAgentProject == a.cwd, "focused terminal changed the split's agent project")
        feed.listStore.installedRuntimes = [RuntimeEntry(id: "claude")]
        var releaseCreation: CheckedContinuation<Void, Never>?
        client.handler = { method, _ in
            if method == WireProtocol.mSessionNew {
                await withCheckedContinuation { releaseCreation = $0 }
                return ["session": ["key": "new", "cwd": "/tmp/project-a", "hosted": true]]
            }
            return [:]
        }
        let creationTask = Task { await workspace.newSessionPane(runtimeID: "claude") }
        try? await Task.sleep(for: .milliseconds(200))
        check(workspace.paneKeys.contains(where: { MacWorkspace.PendingPane.isPending($0) }),
              "the reserved pane must appear before the host session exists")
        check(workspace.paneKeys.contains("new") == false,
              "the real session must not appear before creation completes")
        releaseCreation?.resume()
        await creationTask.value
        let creation = client.calls.first { $0.0 == WireProtocol.mSessionNew }
        check(creation?.1["cwd"] as? String == a.cwd, "quick Add Pane ignored the existing agent project")
        check(workspace.paneKeys.contains("new"), "same-project quick session did not join the split")
        check(workspace.pendingPanes.isEmpty, "creation left a stale pending pane behind")
        workspace.openCreated(b, asPane: true)
        check(workspace.paneKeys == [b.key], "cross-project creation mixed agents in one split")
        let legacy = DesktopGroup(id: "legacy", name: "", project: a.cwd,
                                  members: [a.key, b.key, a2.key], focus: a.key)
        workspace.openGroup(legacy, sessions: [a, b, a2])
        check(workspace.paneKeys == [a.key, a2.key], "legacy mixed group opened cross-project panes")
        var otherFocused = legacy
        otherFocused.focus = b.key
        workspace.openGroup(otherFocused, sessions: [a, b, a2])
        check(workspace.paneKeys == [b.key], "legacy group ignored its focused agent project")
        workspace.restorePanes([a.key, b.key, a2.key])
        check(workspace.paneKeys == [a.key, a2.key], "restoration reopened cross-project panes")
        print("PASS split project: membership, terminal focus, quick creation, cross-project result, legacy group")
    }

    @MainActor static func sidebarSplitRestorationRegressions() async {
        let model = AppModel(), client = RemoteClient(), workspace = MacWorkspace()
        let a = SessionSummary(key: "flat-a", cwd: "/tmp/flat-project")
        let b = SessionSummary(key: "flat-b", cwd: "/tmp/flat-project")
        let c = SessionSummary(key: "flat-c", cwd: "/tmp/other-project")
        let split = DesktopGroup(id: "flat-split", name: "", project: a.cwd,
                                 members: [a.key, b.key], focus: a.key, collapsed: true)
        client.handler = { method, _ in
            if method == WireProtocol.mLayoutWatch {
                return DesktopLayout(revision: 1, groups: [split], pinnedSessions: [:])
            }
            return [:]
        }
        model.client = client
        workspace.attach(appModel: model)
        workspace.selectHost("flat-sidebar-fixture")
        workspace.startLayoutWatch()
        await settle()
        workspace.open(a.key, sessions: [a, b, c], takeKeys: false)
        check(workspace.paneKeys == [a.key, b.key] && workspace.focusedKey == a.key,
              "flat member did not restore its collapsed host split")
        workspace.open(b.key, sessions: [a, b, c], takeKeys: false)
        check(workspace.paneKeys == [a.key, b.key] && workspace.focusedKey == b.key,
              "selecting another flat member replaced the existing split")
        workspace.open(c.key, sessions: [a, b, c], takeKeys: false)
        check(workspace.paneKeys == [c.key], "standalone session did not open alone")
        workspace.open(b.key, sessions: [a, b, c], takeKeys: false)
        check(workspace.paneKeys == [a.key, b.key] && workspace.focusedKey == b.key,
              "returning to a flat member did not restore its saved split")
        workspace.stopLayoutWatch()
        print("PASS flat sidebar: collapsed split restoration, member focus, standalone, saved split return")
    }

    @MainActor static func modeObservationRegressions() {
        let suiteKey = "corral.mac.paneModes"
        let saved = UserDefaults.standard.object(forKey: suiteKey)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: suiteKey) }
            else { UserDefaults.standard.removeObject(forKey: suiteKey) }
        }
        for initial in [MacWorkspace.PaneMode.chat, .terminal] {
            let host = "mode-observation-fixture"
            UserDefaults.standard.set(["\(host):subject": initial.rawValue], forKey: suiteKey)
            let workspace = MacWorkspace()
            workspace.selectHost(host)
            let changes = ModeChangeCounter()
            withObservationTracking {
                check(workspace.mode(for: "subject") == initial, "initial persisted mode was lost")
            } onChange: { changes.increment() }
            workspace.setMode(initial == .chat ? .terminal : .chat, for: "subject")
            check(changes.value == 1, "first persisted-mode toggle did not notify its observer")
            let peer = ModeChangeCounter()
            withObservationTracking { _ = workspace.mode(for: "peer") }
                onChange: { peer.increment() }
            workspace.setMode(initial, for: "subject")
            check(peer.value == 0, "one pane's mode toggle invalidated its peer")
        }
        print("PASS first mode toggle: persisted Chat/Terminal observation and pane isolation")
    }

    @MainActor static func sessionPresentationRegressions() {
        let suite = "corral-presentation-probe-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("Could not create probe defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let modes = "corral.mac.paneModes", cards = "corral.mac.promptsCardOpen"
        defaults.set(["one:old": "terminal", "one:peer": "chat", "two:canonical": "chat", "one:bad": "unknown"],
                     forKey: modes)
        defaults.set(["one:old": false, "one:peer": true, "two:canonical": true], forKey: cards)

        let choices = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        let workspace = MacWorkspace(sessionPresentation: choices), feed = HostSessionFeed()
        workspace.selectHost("one")
        feed.listStore.aliases["old"] = "canonical"
        workspace.feed = feed
        workspace.restorePanes(["canonical", "peer"])
        check(workspace.mode(for: "canonical") == .terminal && workspace.promptsCardChoice(for: "canonical") == false,
              "an alias already in the cached list lost the old choices on restore")
        check(defaults.dictionary(forKey: modes)?["one:old"] == nil
              && defaults.dictionary(forKey: cards)?["one:old"] == nil, "cached alias migration was not persisted")
        check(choices.mode(for: "bad", host: "one") == nil && choices.mode(for: "peer", host: "one") == .chat,
              "malformed choices must not erase valid siblings")

        let ownCard = ModeChangeCounter(), otherCard = ModeChangeCounter(), ownMode = ModeChangeCounter()
        withObservationTracking { _ = workspace.promptsCardChoice(for: "canonical") }
            onChange: { ownCard.increment() }
        withObservationTracking { _ = workspace.promptsCardChoice(for: "peer") }
            onChange: { otherCard.increment() }
        withObservationTracking { _ = workspace.mode(for: "canonical") }
            onChange: { ownMode.increment() }
        workspace.setPromptsCardOpen(true, for: "canonical")
        check(ownCard.value == 1 && otherCard.value == 0 && ownMode.value == 0,
              "changing one card refreshed its peer or its unchanged view mode")
        workspace.setPromptsCardOpen(true, for: "canonical")
        check(workspace.mode(for: "old") == .terminal && workspace.promptsCardChoice(for: "old") == true,
              "the retired ID did not resolve to the same choices")
        workspace.selectHost("two")
        check(workspace.mode(for: "canonical") == .chat && workspace.promptsCardChoice(for: "canonical") == true,
              "same session IDs on different hosts shared a preference")
        workspace.selectHost("one")
        workspace.feed = feed

        workspace.setMode(.terminal, for: "mounted-old")
        workspace.setPromptsCardOpen(false, for: "mounted-old")
        workspace.restorePanes(["mounted-old"])
        feed.listStore.aliases["mounted-old"] = "mounted-new"
        workspace.canonicalizePaneKeys()
        check(workspace.paneKeys == ["mounted-new"] && workspace.mode(for: "mounted-new") == .terminal
              && workspace.promptsCardChoice(for: "mounted-new") == false,
              "a list-driven pane rename lost its preferences")

        workspace.setMode(.terminal, for: "closed-old")
        workspace.setPromptsCardOpen(false, for: "closed-old")
        workspace.setMode(.chat, for: "closed-new")
        feed.listStore.aliases["closed-old"] = "closed-new"
        workspace.sessionMigrated(from: "closed-old", to: "closed-new")
        let reloaded = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        check(reloaded.mode(for: "closed-new", host: "one") == .chat
              && reloaded.promptsOpen(for: "closed-new", host: "one") == false,
              "closed-session migration overwrote a canonical choice or failed to keep the other field")

        let dry = MacSessionPresentationPreferences(defaults: defaults, persists: false, limit: 2)
        dry.setMode(.terminal, for: "inspection", host: "one")
        dry.setPromptsOpen(true, for: "inspection", host: "one")
        check(defaults.dictionary(forKey: modes)?["one:inspection"] == nil
              && defaults.dictionary(forKey: cards)?["one:inspection"] == nil,
              "an inspection wrote the person's choices")
        check(dry.mode(for: "canonical", host: "two") == nil
              && dry.promptsOpen(for: "canonical", host: "two") == nil
              && dry.mode(for: "inspection", host: "one") == .terminal,
              "bounded preferences did not evict another host first")

        let bounded = MacSessionPresentationPreferences(defaults: defaults, persists: false, limit: 1)
        bounded.setPromptsOpen(true, for: "oldest", host: "one")
        let eviction = ModeChangeCounter()
        withObservationTracking { _ = bounded.promptsOpen(for: "oldest", host: "one") }
            onChange: { eviction.increment() }
        bounded.setPromptsOpen(false, for: "latest", host: "one")
        check(eviction.value == 1 && bounded.promptsOpen(for: "oldest", host: "one") == nil,
              "eviction did not invalidate the previously read value")

        // Default prompts card width persistence, clamping, observation and reset.
        let widthChanged = ModeChangeCounter()
        withObservationTracking { _ = workspace.promptsCardDefaultWidth }
            onChange: { widthChanged.increment() }
        workspace.setPromptsCardDefaultWidth(412.4)
        check(workspace.promptsCardDefaultWidth == 412 && widthChanged.value == 1,
              "setting prompts card default width did not round, observe, or store")
        let reloadedSize = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        check(reloadedSize.promptsCardWidth == 412,
              "prompts card default width did not persist across relaunch")
        workspace.setPromptsCardDefaultWidth(100)
        check(workspace.promptsCardDefaultWidth == MacSessionPresentationPreferences.promptsCardMinWidth,
              "prompts card default width did not clamp to minimum")
        workspace.setPromptsCardDefaultWidth(2000)
        check(workspace.promptsCardDefaultWidth == MacSessionPresentationPreferences.promptsCardMaxWidth,
              "prompts card default width did not clamp to maximum")
        dry.setPromptsCardWidth(350)
        check(defaults.double(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) == Double(MacSessionPresentationPreferences.promptsCardMaxWidth),
              "dry-run inspection overwrote persisted prompts card default width")
        workspace.setPromptsCardDefaultWidth(nil)
        check(workspace.promptsCardDefaultWidth == nil
              && defaults.object(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) == nil,
              "resetting prompts card default width did not clear persisted value")
        print("PASS presentation choices: legacy reload, isolated fields/hosts, three promotion paths, bounded eviction, prompts card default width and inspection")
    }

    /// Settings → "New Sessions Open In" also fills the first open of a session
    /// this client did not create; explicit choices, sidebar browsing and
    /// sessions running elsewhere are not overridden.
    @MainActor static func preferredOpenModeRegressions() {
        _ = NSApplication.shared
        let preferenceKey = MacWorkspace.newSessionModeKey
        let modesKey = "corral.mac.paneModes"
        let savedPreference = UserDefaults.standard.object(forKey: preferenceKey)
        let savedModes = UserDefaults.standard.object(forKey: modesKey)
        defer {
            if let savedPreference { UserDefaults.standard.set(savedPreference, forKey: preferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: preferenceKey) }
            if let savedModes { UserDefaults.standard.set(savedModes, forKey: modesKey) }
            else { UserDefaults.standard.removeObject(forKey: modesKey) }
        }
        UserDefaults.standard.set(MacWorkspace.PaneMode.terminal.rawValue, forKey: preferenceKey)
        UserDefaults.standard.removeObject(forKey: modesKey)
        let host = "preferred-open-fixture"
        let model = AppModel(), feed = HostSessionFeed(), workspace = MacWorkspace()
        workspace.attach(appModel: model)
        workspace.selectHost(host)
        workspace.feed = feed
        let ended = SessionSummary(key: "ended", cwd: "/tmp/preferred-open")
        let elsewhere = SessionSummary(key: "elsewhere", cwd: "/tmp/preferred-open", hosted: false, live: true)
        let remembered = SessionSummary(key: "remembered", cwd: "/tmp/preferred-open")
        let browsed = SessionSummary(key: "browsed", cwd: "/tmp/preferred-open")
        for session in [ended, elsewhere, remembered, browsed] { feed.listStore.patchSession(session) }

        workspace.setMode(.chat, for: remembered.key)
        workspace.open(remembered.key, sessions: [remembered], takeKeys: true)
        check(workspace.mode(for: remembered.key) == .chat,
              "the Terminal preference overrode an explicit Chat choice")

        workspace.open(elsewhere.key, sessions: [elsewhere], takeKeys: true)
        check(workspace.mode(for: elsewhere.key) == .chat,
              "a session running in another terminal opened into the terminal view's dead end")

        workspace.open(browsed.key, sessions: [browsed], takeKeys: false)
        check(workspace.mode(for: browsed.key) == .chat,
              "sidebar browsing adopted the Terminal preference")

        workspace.open(ended.key, sessions: [ended], takeKeys: true)
        check(workspace.mode(for: ended.key) == .terminal,
              "an externally created session ignored the Terminal preference")

        workspace.setMode(.chat, for: ended.key)
        workspace.open(browsed.key, sessions: [browsed], takeKeys: true)
        check(workspace.mode(for: ended.key) == .chat, "an explicit Chat choice changed while its pane was closed")
        workspace.open(ended.key, sessions: [ended], takeKeys: true)
        check(workspace.mode(for: ended.key) == .chat,
              "reopening overrode the choice the person made in the header")

        // A created session keeps its own path: openCreated always sets the
        // preference, and the alias carries it to the canonical key.
        let created = SessionSummary(key: "created", cwd: "/tmp/preferred-open")
        feed.listStore.patchSession(created)
        workspace.restorePanes([browsed.key])
        workspace.openCreated(created, asPane: true)
        check(workspace.mode(for: created.key) == .terminal, "a session created here ignored the preference")

        // Launch restoration draws last run's panes; adopting the preference
        // there would resume ended sessions without an open.
        UserDefaults.standard.removeObject(forKey: modesKey)
        let restored = MacWorkspace()
        restored.selectHost(host)
        restored.feed = feed
        restored.restorePanes([ended.key])
        check(restored.mode(for: ended.key) == .chat, "restoring a pane adopted the Terminal preference")

        UserDefaults.standard.set(MacWorkspace.PaneMode.chat.rawValue, forKey: preferenceKey)
        let chatPreference = MacWorkspace()
        chatPreference.selectHost(host)
        chatPreference.feed = feed
        chatPreference.open(browsed.key, sessions: [browsed], takeKeys: true)
        check(chatPreference.mode(for: browsed.key) == .chat, "a session opened in terminal view with Chat preferred")
        print("PASS preferred open view: external sessions follow the setting, browsing and explicit choices win")
    }

    @MainActor static func paneActivationRegressions() {
        let workspace = MacWorkspace()
        workspace.restorePanes(["first", "second"])
        let initial = workspace.paneFocusSerial
        let same = ModeChangeCounter()
        withObservationTracking { _ = workspace.paneFocusSerial }
            onChange: { same.increment() }
        workspace.focus("first")
        check(same.value == 1 && workspace.paneFocusSerial == initial + 1,
              "reactivating the focused pane did not notify sidebar selection")
        check(workspace.focusedKey == "first", "reactivation changed the focused identity")
        workspace.focus("second")
        workspace.requestKeyFocus("second")
        check(workspace.focusedKey == "second" && workspace.paneFocusSerial == initial + 2,
              "selecting a different pane did not reconcile sidebar selection")
        workspace.composerDidGainFocus("second")
        check(workspace.paneFocusSerial == initial + 3,
              "returning to the focused composer did not reconcile sidebar selection")
        workspace.restorePanes(["first", "second"])
        check(workspace.paneFocusSerial == initial + 3,
              "passive pane restoration synthesized explicit activation")
        print("PASS pane activation: repeated focus, pane selection, composer and passive restoration")
        shownPaneFocusRegressions()
    }

    /// Owner report 2026-11-02: one pane showed a HandySwitch session with a
    /// gray title while the sidebar selected a Subswap session. A retained
    /// dormant host kept its frame under the visible pane and won the click.
    @MainActor static func shownPaneFocusRegressions() {
        let workspace = MacWorkspace()
        let frame = CGRect(x: 300, y: 0, width: 800, height: 900)
        workspace.restorePanes(["shown"])
        for _ in 0..<32 {
            workspace.paneFrames = ["dormant": frame, "shown": frame]
            check(workspace.paneKey(atWindowPoint: CGPoint(x: 600, y: 400)) == "shown",
                  "a click resolved to a dormant pane under the visible one")
            workspace.paneFrames = ["shown": frame, "dormant": frame]
            check(workspace.paneKey(atWindowPoint: CGPoint(x: 600, y: 400)) == "shown",
                  "a click resolved to a dormant pane under the visible one")
        }
        workspace.paneFrames = ["dormant": frame]
        check(workspace.paneKey(atWindowPoint: CGPoint(x: 600, y: 400)) == nil,
              "a dormant frame alone took a click")
        let serial = workspace.paneFocusSerial
        workspace.focus("dormant")
        workspace.composerDidGainFocus("dormant")
        check(workspace.focusedKey == "shown" && workspace.paneFocusSerial == serial,
              "focus moved to a session that is not shown")
        workspace.focusedKey = nil
        check(workspace.showsFocus("shown") && !workspace.showsFocus("dormant"),
              "a lone pane did not draw the focused header")
        workspace.restorePanes(["shown", "peer"])
        workspace.focus("peer")
        check(!workspace.showsFocus("shown") && workspace.showsFocus("peer"),
              "split panes lost their focus distinction")
        // Owner report 2026-11-06: three-pane split, third-pane click did not
        // activate the third pane (frame kept under a migrated provisional
        // alias, click landed on the retained dormant pane underneath).
        let split = MacWorkspace()
        split.restorePanes(["first", "second", "third"])
        let feed = HostSessionFeed()
        feed.listStore.aliases["third-alias"] = "third"
        split.feed = feed
        let third = CGRect(x: 1600, y: 0, width: 800, height: 900)
        // Alias frame alone still focuses the shown third pane.
        split.paneFrames = [
            "first": CGRect(x: 0, y: 0, width: 800, height: 900),
            "second": CGRect(x: 800, y: 0, width: 800, height: 900),
            "third-alias": third,
        ]
        check(split.paneKey(atWindowPoint: CGPoint(x: 2000, y: 400)) == "third",
              "third-pane click on its alias frame did not focus the third pane")
        // A retained dormant frame under the same rect must not steal it.
        split.paneFrames["dormant"] = third
        check(split.paneKey(atWindowPoint: CGPoint(x: 2000, y: 400)) == "third",
              "third-pane click resolved to a dormant pane under the visible one")
        // An unmapped alias frame takes no click.
        split.feed = nil
        check(split.paneKey(atWindowPoint: CGPoint(x: 2000, y: 400)) == nil,
              "third-pane alias frame without canonical mapping took a click")
        print("PASS shown-pane focus: dormant frames, hidden focus requests, lone-pane header")
    }

    /// Owner report 2026-10-28: a pane kept a promoted provisional key, the
    /// sidebar reopened the split under the canonical key and both mounted
    /// one native surface, leaving the visible slot blank.
    @MainActor static func keyMigrationRegressions() {
        let feed = HostSessionFeed()
        let pi = SessionSummary(key: "pi:ab0bbd67", cwd: "/p")
        let claude = SessionSummary(key: "claude:173ff007", cwd: "/p")
        feed.listStore.sessions = [pi.key: pi, claude.key: claude]

        // Alias learned from a list reply (no migration event): the sidebar's
        // canonical row reopens the same split, renaming the pane in place.
        let workspace = MacWorkspace()
        workspace.feed = feed
        workspace.restorePanes([pi.key, "claude:46e947ff"])
        workspace.focus("claude:46e947ff")
        feed.listStore.aliases["claude:46e947ff"] = claude.key
        workspace.open(claude.key, sessions: [pi, claude], takeKeys: false)
        check(workspace.paneKeys == [pi.key, claude.key], "sidebar open kept the provisional pane key")
        check(workspace.focusedKey == claude.key, "renamed pane lost focus")
        check(workspace.paneSurfaces.renames.count == 1
              && workspace.paneSurfaces.renames[0] == ("claude:46e947ff", claude.key),
              "renamed pane did not keep its native host")

        // Migration event: the pane follows without any navigation.
        let migrated = MacWorkspace()
        migrated.feed = feed
        feed.listStore.aliases = [:]
        migrated.restorePanes(["claude:1111", pi.key])
        feed.listStore.aliases["claude:1111"] = claude.key
        migrated.sessionMigrated(from: "claude:1111", to: claude.key)
        check(migrated.paneKeys == [claude.key, pi.key] && migrated.focusedKey == claude.key,
              "migration event did not rename the pane")

        // Both identities already on screen: one slot remains.
        let duplicate = MacWorkspace()
        duplicate.feed = feed
        feed.listStore.aliases = [:]
        duplicate.restorePanes(["claude:2222", claude.key])
        feed.listStore.aliases["claude:2222"] = claude.key
        duplicate.canonicalizePaneKeys()
        check(duplicate.paneKeys == [claude.key], "alias and canonical key both kept a pane")
        check(duplicate.focusedKey == claude.key, "focus stayed on the retired alias")
        duplicate.restorePanes(["claude:2222", claude.key])
        check(duplicate.paneKeys == [claude.key], "restoration reintroduced the alias")
        duplicate.addPane("claude:2222", project: "/p")
        check(duplicate.paneKeys == [claude.key], "adding the alias opened a second pane")
        print("PASS key migration: rename in place, list-learned aliases, duplicate removal")
    }

    @MainActor static func sessionMenuActionsRegressions() async {
        let defaults = UserDefaults.standard
        let savedModes = defaults.object(forKey: "corral.mac.paneModes")
        let savedOrder = defaults.object(forKey: "corral.mac.paneModesOrder")
        let savedNewMode = defaults.object(forKey: MacWorkspace.newSessionModeKey)
        defer {
            for (key, value) in [
                ("corral.mac.paneModes", savedModes),
                ("corral.mac.paneModesOrder", savedOrder),
                (MacWorkspace.newSessionModeKey, savedNewMode),
            ] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.removeObject(forKey: MacWorkspace.newSessionModeKey)

        let appModel = AppModel()
        let client = RemoteClient()
        appModel.client = client

        let s1 = SessionSummary(key: "codex:s1", cwd: "/repo/app")
        let s2 = SessionSummary(key: "claude:s2", cwd: "/repo/app")
        let sOther = SessionSummary(key: "pi:s3", cwd: "/repo/other")
        let feed = HostSessionFeed()
        feed.listStore.sessions = [s1.key: s1, s2.key: s2, sOther.key: sOther]

        let workspace = MacWorkspace()
        workspace.attach(appModel: appModel)
        workspace.selectHost("session-menu-actions-fixture")
        workspace.feed = feed

        // switchModeAndOpen opens an unshown session directly into the requested mode.
        workspace.switchModeAndOpen(.terminal, for: s1)
        check(workspace.paneKeys == [s1.key] && workspace.focusedKey == s1.key,
              "switchModeAndOpen did not open and focus an unopened session")
        check(workspace.mode(for: s1.key) == .terminal,
              "switchModeAndOpen did not persist the requested terminal mode")

        // Multi-select Open in Split allows 2..4 same-project agent sessions only.
        check(workspace.canOpenAsSplit([s1, s2]),
              "canOpenAsSplit rejected two same-project sessions")
        check(!workspace.canOpenAsSplit([s1]),
              "canOpenAsSplit allowed single session")
        check(!workspace.canOpenAsSplit([s1, sOther]),
              "canOpenAsSplit allowed mixed-project sessions")
        check(!workspace.canOpenAsSplit([s1, SessionSummary(key: "shell:1", cwd: "/repo/app")]),
              "canOpenAsSplit allowed a shell pane")

        workspace.openSplit([s1, s2])
        check(workspace.paneKeys == [s1.key, s2.key] && workspace.focusedKey == s1.key,
              "openSplit did not replace workspace with the selected split")
        for _ in 0..<4 { await Task.yield() }
        check(client.calls.contains { $0.0 == WireProtocol.mLayoutSetGroup },
              "openSplit did not sync the new split group to host")

        // exportSession copies file path and transitions transientFeedback cleanly, restoring prior pasteboard.
        let previousPasteboard = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let previousPasteboard {
                NSPasteboard.general.setString(previousPasteboard, forType: .string)
            }
        }
        let expectedExportPath = "/Users/example/.cache/corral/share/codex_s1-20261125-120000.json"
        client.handler = { method, params in
            if method == WireProtocol.mSessionExport {
                check(params["key"] as? String == s1.key, "exportSession sent wrong key")
                return ["path": expectedExportPath]
            }
            if method == WireProtocol.mSessionStop {
                check(params["key"] as? String == s1.key && (params["confirm"] as? Bool) == true,
                      "stop sent wrong params")
                return ["ok": true]
            }
            return [:]
        }
        await workspace.exportSession(s1.key)
        check(NSPasteboard.general.string(forType: .string) == expectedExportPath,
              "exportSession did not copy share file path to pasteboard")
        check(workspace.transientFeedback == .copied(s1.key),
              "exportSession did not enter .copied feedback state")
        check(workspace.actionError == nil, "successful exportSession set actionError")

        // Legacy {"json": ...} payload without path must fail instead of dumping raw JSON to pasteboard.
        client.handler = { method, _ in
            if method == WireProtocol.mSessionExport {
                return ["json": "{\"ok\":true}"]
            }
            return [:]
        }
        await workspace.exportSession(s1.key)
        check(NSPasteboard.general.string(forType: .string) == expectedExportPath,
              "legacy json-only exportSession overwrote pasteboard")
        check(workspace.transientFeedback == nil && !(workspace.actionError ?? "").isEmpty,
              "legacy json-only exportSession did not surface error cleanly")
        workspace.actionError = nil

        // Single stop transitions transientFeedback and releases stoppingKeys cleanly.
        await workspace.stop(s1.key)
        check(!workspace.isStopping(s1.key), "stop left session key marked busy")
        check(workspace.transientFeedback == .stopped(s1.key), "successful stop did not set .stopped feedback")
        check(workspace.actionError == nil, "successful stop set actionError")

        // Failure resets transientFeedback and surfaces actionError for both export and stop.
        client.handler = { method, _ in
            if method == WireProtocol.mSessionExport {
                throw RemoteCallError(message: "export blocked")
            }
            if method == WireProtocol.mSessionStop {
                throw RemoteCallError(message: "stop refused")
            }
            return [:]
        }
        await workspace.exportSession(s2.key)
        check(workspace.transientFeedback == nil && !(workspace.actionError ?? "").isEmpty,
              "failed exportSession did not surface error cleanly")
        workspace.actionError = nil
        await workspace.stop(s2.key)
        check(!workspace.isStopping(s2.key) && workspace.transientFeedback == nil && !(workspace.actionError ?? "").isEmpty,
              "failed stop did not clear busy state or surface actionError")
        print("PASS session menu actions: switchModeAndOpen, openSplit, exportSession, stopFeedback")
    }

    @MainActor static func main() async throws {
        paneActivationRegressions()
        keyMigrationRegressions()
        await sessionMenuActionsRegressions()
        await sessionBatchRegressions()
        modeObservationRegressions()
        sessionPresentationRegressions()
        preferredOpenModeRegressions()
        await sidebarSplitRestorationRegressions()
        await splitProjectRegressions()
        selectionCopyRegressions()
        try await searchRegressions()
        try await searchOpeningRegressions()
        try await resumeRegressions()
        try await workspaceRegressions()
        try await terminalRegressions()
        await terminalFirstFrameRegressions()
        await terminalRecoveryRegressions()
        await promptNavigationRegressions()
    }
}

@MainActor enum SessionCreationCoordinator {
    static func create(hostID: String, runtimeID: String, cwd: String, supportsReceipts: Bool,
                       call: (String, [String: Any]) async throws -> Any) async throws -> SessionSummary {
        let payload = try await call(WireProtocol.mSessionNew, ["runtime": runtimeID, "cwd": cwd])
        return try SessionActionsMenu.decodeNewSession(from: payload)
    }
}


/// Observation callbacks are Sendable; count synchronously under a lock.
private final class ModeChangeCounter: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: 0)
    nonisolated func increment() { lock.withLock { $0 += 1 } }
    nonisolated var value: Int { lock.withLock { $0 } }
}
