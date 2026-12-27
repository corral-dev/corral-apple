import AppKit
import Foundation
import Observation
import SwiftUI

/// The right side of the main window, modelled on the TUI's split area: up to
/// four panes, one focused pane, and the shared
/// group layout (`layout.*`). Two or more panes are a TUI session group, so the
/// same split shows up in every TUI window of the host and vice versa.
@MainActor
@Observable
final class MacWorkspace {
    /// Presentation only, used to size a new project terminal at its current font.
    var interfaceScale: CGFloat = 1
    typealias PaneMode = MacSessionPresentationPreferences.Mode

    static let maxPanes = 4

    /// A pane that is on screen before its host session exists (owner request
    /// 2026-11-07: the split appears immediately, hosting follows). The key is
    /// `__pending__:<uuid>`; it is not a session, so it never enters the shared
    /// layout group, the surface pool or the composer, and it is promoted in
    /// place when creation completes.
    struct PendingPane: Equatable {
        let key: String
        let runtimeID: String
        let project: String
        let title: String
        static func isPending(_ key: String) -> Bool { key.hasPrefix("__pending__:") }
    }
    private(set) var pendingPanes: [String: PendingPane] = [:]
    func pendingPane(for key: String) -> PendingPane? { pendingPanes[key] }

    private(set) var hostID: String?
    @ObservationIgnored private var layoutGeneration = UUID()

    /// Per-pane isolated observation cell so a session switch only notifies
    /// panes whose own presentation state actually changes, leaving dormant
    /// hosts and unaffected peers untouched.
    @MainActor
    @Observable
    final class PaneSignal {
        var isFocused = false
        var showsFocus = false
        var composerRecedes = false
        var composerFocusSerial = 0
        var scrollRequest: ChatScrollRequest?
        var composerInsertRequest: ComposerInsertRequest?
        var latestScrollSerial = 0
        var terminalLatestSerial = 0
    }

    /// Coarse summaries for the root split column: switching between two
    /// single panes leaves both values unchanged, avoiding `NavigationSplitView`
    /// invalidation.
    private(set) var visiblePaneCount = 0
    private(set) var hasDrawnPanes = false
    @ObservationIgnored private var paneSignals: [String: PaneSignal] = [:]
    @ObservationIgnored private var lastSignaledPaneKeys: [String] = []

    private(set) var paneKeys: [String] = [] {
        didSet {
            if paneKeys != oldValue { syncPaneSignals() }
        }
    }
    var focusedKey: String? {
        willSet {
            if newValue != focusedKey { rememberReadingPosition() }
        }
        didSet {
            if focusedKey != oldValue {
                navigation.visit(focusedKey)
                syncPaneSignals()
            }
        }
    }
    let navigation = MacNavigationState()
    /// Explicit pane activation also reconciles sidebar selection when the
    /// pane was already focused (for example after a native batch selection).
    private(set) var paneFocusSerial = 0
    /// Panes the user added, which fade in. Panes opened by a sidebar click,
    /// restoration or a machine switch are absent.
    private(set) var pendingEntrances: Set<String> = []
    /// Split motion (design: Motion design, round 2): per pane, the horizontal
    /// offset back to where it was drawn before a pane was added or closed (a
    /// new last pane: beyond the trailing edge), animated to zero once the new
    /// layout is on screen. Widths change in one step; only offsets travel.
    private(set) var paneShifts: [String: CGFloat] = [:]
    /// Closed panes still drawn while they fade out, by key → slot.
    private(set) var leavingPanes: [String: Int] = [:] {
        didSet {
            let hasDrawn = !paneKeys.isEmpty || !leavingPanes.isEmpty
            if hasDrawnPanes != hasDrawn { hasDrawnPanes = hasDrawn }
        }
    }
    /// Live header drag (design: Pane header reordering): the pane follows the
    /// pointer while the others glide aside; the group is written on release.
    struct PaneReorder: Equatable {
        let key: String
        let original: [String]
        let origin: Int
        /// The dragged pane's drawn offset from its current slot.
        var offset: CGFloat = 0
    }
    private(set) var paneReorder: PaneReorder?
    /// The dragged pane draws above its neighbours until it has settled.
    private(set) var liftedPane: String?
    /// Width of the split area (set by it), for the slot positions.
    @ObservationIgnored var splitWidth: CGFloat = 0
    /// Height of the split area (set by it), for a new terminal's starting grid.
    @ObservationIgnored var splitHeight: CGFloat = 0
    @ObservationIgnored private var glideSerial = 0
    @ObservationIgnored private var searchLocateTask: Task<Void, Never>?
    private(set) var layout: DesktopLayout = .empty
    /// Incremented by explicit user sidebar mutations (pin/unpin, delete, new
    /// session) so `MacSidebar` rebases any active pointer-hover freeze right away.
    private(set) var sidebarMutationRevision: UInt64 = 0
    /// True while `layout` holds a cached SWR snapshot prior to the first live
    /// host `layout.watch` response for this host (allows lower revisions after host restart).
    @ObservationIgnored private var layoutHydratedFromCache = false
    @ObservationIgnored private let layoutWatchDriver = DurableWatchDriver()
    /// A failed action's message for the window alert.
    var actionError: String?
    /// Transient feedback for long-running or clipboard/lifecycle actions.
    enum TransientFeedback: Equatable {
        case exporting(String)
        case copied(String)
        case copiedLink(String)
        case copiedCorralID(String)
        case copiedPrompt(String)
        case copiedAllPrompts(String)
        case copiedDiagnostics
        case stopping(String)
        case stopped(String)
        case stoppingBatch(Int)
        case stoppedBatch(Int)

        var isBusy: Bool {
            switch self {
            case .exporting, .stopping, .stoppingBatch: true
            case .copied, .copiedLink, .copiedCorralID, .copiedPrompt, .copiedAllPrompts, .copiedDiagnostics, .stopped, .stoppedBatch: false
            }
        }
    }
    private(set) var transientFeedback: TransientFeedback?
    private(set) var stoppingKeys: Set<String> = []
    @ObservationIgnored private var transientFeedbackTask: Task<Void, Never>?
    /// Sessions awaiting confirmation before permanent deletion, shared across sidebar and panes.
    var pendingDeleteTargets: [SessionSummary] = []
    let batch = MacSessionBatch()
    var batchError: String?
    /// Assistants installed on the host (for "Add pane" and Continue with…).
    let runtimeCatalog = RuntimeCatalog()
    var runtimes: [RuntimeEntry] { feed?.listStore.installedRuntimes ?? runtimeCatalog.runtimes }
    /// Selecting a pane is where the keys go: the pane whose composer should
    /// hold the caret, and a serial bumped on every request.
    @ObservationIgnored private(set) var keyFocusTarget: String?
    @ObservationIgnored private(set) var keyFocusSerial = 0
    /// Prompts card → scroll that pane's conversation to a prompt.
    @ObservationIgnored private(set) var scrollRequests: [String: ChatScrollRequest] = [:]
    /// Prompts card → insert a prompt's text into that pane's composer.
    @ObservationIgnored private(set) var composerInsertRequests: [String: ComposerInsertRequest] = [:]
    /// Prompts card's last row → return that pane to the latest position.
    @ObservationIgnored private(set) var latestScrollRequests: [String: Int] = [:]
    @ObservationIgnored private(set) var terminalLatestRequests: [String: Int] = [:]
    /// Project shells of this machine (terminal panes look their titles up here).
    let shells = ProjectShellStore()
    let paneSurfaces = MacPaneSurfaceCache()
    /// Agent and project-shell terminals; they outlive the panes showing them.
    let terminals = MacTerminalSessions()
    /// A terminal pane whose shell runs a program, waiting for close confirmation.
    var pendingTerminalClose: ProjectShell?

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var layoutTask: Task<Void, Never>?
    @ObservationIgnored private var layoutClient: RemoteClient?
    @ObservationIgnored private var readyHandlerID: UUID?
    @ObservationIgnored private var pressureHandler: UUID?
    @ObservationIgnored weak var feed: HostSessionFeed? {
        didSet {
            guard let feed, feed !== oldValue else { return }
            reconcilePresentationAliases()
        }
    }
    static let newSessionModeKey = MacSessionPresentationPreferences.newSessionModeKey
    private let sessionPresentation: MacSessionPresentationPreferences

    init(sessionPresentation: MacSessionPresentationPreferences = MacSessionPresentationPreferences()) {
        self.sessionPresentation = sessionPresentation
        paneSurfaces.makeStore = { session, appModel, metadataStore in
            #if DEBUG
            let preparationStart = ContinuousClock.now
            #endif
            let hostID = appModel.selectedHost?.hostID ?? appModel.connectedHostID ?? ""
            let created = ConversationStore(
                sessionKey: session.key,
                client: appModel.client,
                live: session.live,
                attention: session.attention,
                hostID: hostID
            )
            if let metadataStore {
                created.bindMetadataStore(metadataStore)
            }
            #if DEBUG
            if MacSessionSwitchInspection.enabled {
                MacSessionSwitchInspection.stores[session.key] = created
                MacSessionSwitchInspection.preparationMs[session.key] = MacSessionSwitchInspection.milliseconds(
                    preparationStart.duration(to: .now)
                )
            }
            #endif
            return created
        }
    }

    private func reconcilePresentationAliases() {
        sessionPresentation.reconcileAliases(host: hostID, resolve: canonicalPaneKey)
    }

    func attach(appModel: AppModel) {
        self.appModel = appModel
        ClientMemoryPressure.install()
        guard pressureHandler == nil else { return }
        pressureHandler = ClientMemoryPressure.addHandler { [weak self] in
            self?.releaseRebuildableResources()
        }
    }

    /// System memory pressure releases warm panes; the open pane keeps its
    /// subscription, drafts, reading position, selection and terminal state.
    private func releaseRebuildableResources() {
        paneSurfaces.releaseDetachedTextViews()
        paneSurfaces.evictDormant(visible: Set(paneKeys))
        terminals.releaseHiddenRenderers(
            staggered: ClientMemoryPressure.isHandlingSystemPressure,
            keepMostRecent: ClientMemoryPressure.isHandlingSystemPressure && !ClientMemoryPressure.systemPressureIsCritical
        )
        ConversationTailCache.clearMemoryCache()
    }

    /// Reset host-owned state before showing another machine's cached list.
    func selectHost(_ id: String?) {
        guard hostID != id else { return }
        rememberReadingPosition()
        stopLayoutWatch()
        paneSurfaces.reset()
        terminals.reset()
        hostID = id
        if let id, let cached = Self.loadCachedLayout(for: id) {
            layout = cached
            layoutHydratedFromCache = true
        } else {
            layout = .empty
            layoutHydratedFromCache = false
        }
        paneKeys = []
        focusedKey = nil
        navigation.selectHost(id)
        runtimeCatalog.reset()
        pendingEntrances = []
        cancelSplitMotion()
        keyFocusTarget = nil
        scrollRequests = [:]
        composerInsertRequests = [:]
        latestScrollRequests = [:]
        terminalLatestRequests = [:]
        paneFrames = [:]
        paneSignals.removeAll()
        lastSignaledPaneKeys.removeAll()
        if visiblePaneCount != 0 { visiblePaneCount = 0 }
        if hasDrawnPanes { hasDrawnPanes = false }
        actionError = nil
        transientFeedbackTask?.cancel()
        transientFeedbackTask = nil
        transientFeedback = nil
        stoppingKeys = []
        pendingDeleteTargets = []
        batchError = nil
        feed = nil
        shells.reset()
        pendingTerminalClose = nil
        sessionPresentation.discardEmptyEntries()
    }

    /// Per-pane observation cell; keeps switches from invalidating dormant or
    /// unrelated pane hosting views.
    func paneSignal(for key: String) -> PaneSignal {
        if let existing = paneSignals[key] { return existing }
        let signal = PaneSignal()
        let activeCount = paneKeys.count
        let focused = focusedKey
        let shown = isShownPane(key)
        signal.isFocused = focused == key
        signal.showsFocus = focused == key || (activeCount == 1 && shown)
        signal.composerRecedes = activeCount > 1 && focused != nil && focused != key && paneKeys.contains(focused!)
        signal.composerFocusSerial = composerFocusRequest(for: key)
        signal.scrollRequest = scrollRequests[key]
        signal.composerInsertRequest = composerInsertRequests[key]
        signal.latestScrollSerial = latestScrollRequests[key] ?? 0
        signal.terminalLatestSerial = terminalLatestRequests[key] ?? 0
        paneSignals[key] = signal
        return signal
    }

    /// Expected slot width for a newly created pane before its first layout pass.
    var estimatedPaneWidth: CGFloat {
        guard splitWidth > 0 else { return 0 }
        let count = max(paneKeys.count, 1)
        return max(0, (splitWidth - CGFloat(count - 1)) / CGFloat(count))
    }

    private func syncPaneSignals() {
        let count = paneKeys.count
        if visiblePaneCount != count { visiblePaneCount = count }
        let hasDrawn = count > 0 || !leavingPanes.isEmpty
        if hasDrawnPanes != hasDrawn { hasDrawnPanes = hasDrawn }

        let focused = focusedKey
        let focusInSplit = count > 1 && focused != nil && paneKeys.contains(focused!)
        for key in paneKeys {
            guard let signal = paneSignals[key] else { continue }
            let nextIsFocused = focused == key
            if signal.isFocused != nextIsFocused { signal.isFocused = nextIsFocused }
            let nextShowsFocus = nextIsFocused || count == 1
            if signal.showsFocus != nextShowsFocus { signal.showsFocus = nextShowsFocus }
            let nextRecedes = focusInSplit && !nextIsFocused
            if signal.composerRecedes != nextRecedes { signal.composerRecedes = nextRecedes }
        }
        for oldKey in lastSignaledPaneKeys where !paneKeys.contains(oldKey) {
            // Dormant chat panes keep their last showsFocus/composerRecedes so
            // hiding and re-revealing a single pane triggers zero invalidations.
            // Only terminal focus (`isFocused`) clears while hidden.
            if let signal = paneSignals[oldKey], signal.isFocused {
                signal.isFocused = false
            }
        }
        lastSignaledPaneKeys = paneKeys
    }

    // MARK: - Session presentation

    func promptsCardChoice(for key: String) -> Bool? {
        sessionPresentation.promptsOpen(for: canonicalPaneKey(key), host: hostID)
    }

    func setPromptsCardOpen(_ open: Bool, for key: String) {
        sessionPresentation.setPromptsOpen(open, for: canonicalPaneKey(key), host: hostID)
    }

    var promptsCardDefaultWidth: CGFloat? {
        sessionPresentation.promptsCardWidth
    }

    func setPromptsCardDefaultWidth(_ width: CGFloat?) {
        sessionPresentation.setPromptsCardWidth(width)
    }

    #if DEBUG
    func promptsCardChoicesSnapshot() -> [String: Bool] { sessionPresentation.promptsSnapshot() }
    func restorePromptsCardChoices(_ snapshot: [String: Bool]) { sessionPresentation.restorePrompts(snapshot) }
    #endif

    func mode(for key: String) -> PaneMode {
        if ProjectShell.isShellKey(key) { return .terminal }
        return sessionPresentation.mode(for: canonicalPaneKey(key), host: hostID) ?? .chat
    }

    func setMode(_ mode: PaneMode, for key: String) {
        sessionPresentation.setMode(mode, for: canonicalPaneKey(key), host: hostID)
    }

    /// The host can report promotion for a session that is not in a pane.
    func sessionMigrated(from oldKey: String, to newKey: String) {
        let canonicalNew = canonicalPaneKey(newKey)
        sessionPresentation.promote(oldKey, to: canonicalNew, host: hostID)
        terminals.migrate(from: oldKey, to: newKey)
        if let hostID {
            appModel?.followUpQueue.migrate(hostID: hostID, from: oldKey, to: canonicalNew)
        }
        canonicalizePaneKeys()
    }

    /// Pane identity is the canonical session key. Shell keys have no aliases.
    func canonicalPaneKey(_ key: String) -> String {
        ProjectShell.isShellKey(key) ? key : feed?.listStore.resolvedKey(key) ?? key
    }

    func canonicalizePaneKeys() {
        for key in paneKeys {
            let canonical = canonicalPaneKey(key)
            if canonical != key { replaceKey(key, with: canonical) }
        }
        let resolvedLayout = layout.canonicalized(using: canonicalPaneKey)
        if layout != resolvedLayout {
            layout = resolvedLayout
        }
    }

    private func applyNewSessionMode(to key: String) {
        let preferred = sessionPresentation.defaultMode
        if preferred != .chat { setMode(preferred, for: key) }
    }

    /// Deliberate first opens may adopt the local preference. Browsing and
    /// launch restoration never adopt it; a session running elsewhere
    /// initially stays in Chat so the preview is usable.
    private func adoptPreferredModeIfUnset(for key: String, sessions: [SessionSummary] = []) {
        guard !ProjectShell.isShellKey(key),
              sessionPresentation.mode(for: canonicalPaneKey(key), host: hostID) == nil else { return }
        let session = sessions.first { $0.key == key } ?? feed?.listStore.session(for: key)
        if let session, session.live, !session.hosted { return }
        applyNewSessionMode(to: key)
    }

    func toggleModeOfFocusedPane() {
        guard let key = focusedKey, !ProjectShell.isShellKey(key) else { return }
        setMode(mode(for: key) == .chat ? .terminal : .chat, for: key)
        requestKeyFocus(key)
    }

    /// Switch a session's view mode and bring it into the workspace if it was
    /// acted on from the sidebar before being opened.
    func switchModeAndOpen(_ mode: PaneMode, for session: SessionSummary) {
        let key = canonicalPaneKey(session.key)
        guard !ProjectShell.isShellKey(key) else { return }
        setMode(mode, for: key)
        if isShownPane(key) {
            focus(key)
            requestKeyFocus(key)
        } else {
            open(key, sessions: feed?.listStore.windowSessions ?? [session], takeKeys: true)
        }
    }

    // MARK: - Opening and closing panes (TUI semantics)

    /// Sidebar click: a member of a shown group opens the whole group with that
    /// pane focused; any other session replaces the workspace with itself.
    /// `takeKeys` nil infers it: a mouse click on a sidebar row moves the caret
    /// into the opened pane, arrow-key browsing keeps focus in the sidebar.
    func open(_ key: String, sessions: [SessionSummary], takeKeys: Bool? = nil) {
        if !pendingEntrances.isEmpty { pendingEntrances = [] }
        canonicalizePaneKeys()
        let key = canonicalPaneKey(key)
        let deliberate = takeKeys ?? Self.selectionCameFromPointer
        defer { if deliberate { requestKeyFocus(key) } }
        if paneKeys.contains(key) {
            focus(key)
            return
        }
        if let group = layout.group(containing: key) {
            let members = matchingGroupMembers(group, sessions: sessions, selected: key)
            if members.count >= 2 {
                cancelSplitMotion()
                paneKeys = Array(members.prefix(Self.maxPanes))
                if deliberate { adoptPreferredModes(for: paneKeys, sessions: sessions) }
                focus(key)
                return
            }
        }
        cancelSplitMotion()
        if paneKeys != [key] { paneKeys = [key] }
        if focusedKey != key { focusedKey = key }
        // Arrow-key browsing of the sidebar only selects: it never swaps a
        // session into terminal view, which would resume ended sessions.
        if deliberate { adoptPreferredModes(for: [key], sessions: sessions) }
    }

    private func adoptPreferredModes(for keys: [String], sessions: [SessionSummary]) {
        for key in keys { adoptPreferredModeIfUnset(for: key, sessions: sessions) }
    }

    /// Search can find history outside the current list window. Resolve and
    /// retain its summary before the split area attempts to render the pane.
    /// Message location runs asynchronously after the session opens so the
    /// search sheet dismisses immediately instead of blocking on an RPC.
    func openSearchResult(
        _ key: String,
        target: FulltextJumpTarget? = nil,
        prefetchedSession: SessionSummary? = nil
    ) async throws -> Bool {
        searchLocateTask?.cancel()
        searchLocateTask = nil
        let request = UUID()
        navigation.requestID = request
        guard let session = try await resolveNavigationSession(key, prefetchedSession: prefetchedSession),
              let feed,
              navigation.requestID == request else { return false }
        feed.listStore.revealSession(session)
        open(session.key, sessions: feed.listStore.windowSessions, takeKeys: true)
        navigation.reveal(session.key)
        if let target {
            let targetKey = session.key
            let client = appModel?.client
            let loaded = paneSurfaces.existingEntry(for: targetKey)?.store?.visibleMessages ?? []
            searchLocateTask = Task { [weak self] in
                let seq = await FulltextSearchLocator.locateMessageSeq(
                    key: targetKey,
                    target: target,
                    client: client,
                    loadedMessages: loaded
                )
                guard let self, !Task.isCancelled, self.navigation.requestID == request,
                      self.focusedKey == targetKey, let seq else { return }
                self.scrollToPrompt("message-\(seq)", in: targetKey)
            }
        }
        return true
    }

    /// Cached history remains navigable while disconnected. An obsolete lookup
    /// must not change another host's list, selection or history cursor.
    func resolveNavigationSession(
        _ key: String,
        prefetchedSession: SessionSummary? = nil
    ) async throws -> SessionSummary? {
        guard let feed, !feed.listStore.isDeleted(key) else {
            throw NSError(domain: "Corral", code: 1, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "notification.unavailable")])
        }
        let host = hostID
        let client = appModel?.client
        let session: SessionSummary
        if let cached = feed.listStore.session(for: key) {
            session = cached
        } else if let prefetchedSession, prefetchedSession.key == key {
            session = prefetchedSession
        } else {
            guard let client else {
                throw NSError(domain: "Corral", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    String(localized: "error.not_connected")])
            }
            session = try await client.call(WireProtocol.mSessionGet, params: ["key": key], as: SessionSummary.self)
        }
        guard !Task.isCancelled, hostID == host, self.feed === feed, appModel?.client === client,
              feed.listStore.isRuntimeVisible(session) else { return nil }
        guard !feed.listStore.isDeleted(session.key) else {
            throw NSError(domain: "Corral", code: 2, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "notification.unavailable")])
        }
        return session
    }

    func openGroup(_ group: DesktopGroup, sessions: [SessionSummary]) {
        let byKey = Dictionary(uniqueKeysWithValues: sessions.map { ($0.key, $0) })
        let selected = byKey[group.focus] != nil ? group.focus : group.members.first { byKey[$0] != nil }
        guard let selected else { return }
        let members = matchingGroupMembers(group, sessions: sessions, selected: selected)
        pendingEntrances = []
        cancelSplitMotion()
        paneKeys = Array(members.prefix(Self.maxPanes))
        focus(selected)
        if Self.selectionCameFromPointer { requestKeyFocus(selected) }
    }

    private func matchingGroupMembers(
        _ group: DesktopGroup, sessions: [SessionSummary], selected: String
    ) -> [String] {
        let byKey = Dictionary(uniqueKeysWithValues: sessions.map { ($0.key, $0) })
        guard let project = byKey[selected]?.cwd else { return [] }
        return group.members.filter {
            guard let session = byKey[$0] else { return false }
            return Self.projectIdentity(session.cwd) == Self.projectIdentity(project)
        }
    }

    /// Relaunch: show the panes from the last run without writing the layout.
    /// The host's groups may have changed in the TUI meanwhile; a restored
    /// split must not overwrite them. The next pane change syncs as usual.
    func restorePanes(_ keys: [String]) {
        reconcilePresentationAliases()
        let agentProject = keys.lazy
            .filter { !ProjectShell.isShellKey($0) }
            .compactMap { self.feed?.listStore.session(for: $0)?.cwd }
            .first
        pendingEntrances = []
        cancelSplitMotion()
        var unique: [String] = []
        for key in keys.map(canonicalPaneKey) where !unique.contains(key) {
            guard ProjectShell.isShellKey(key) || ActiveRuntimeVisibility.isListVisible(
                runtime: feed?.listStore.session(for: key)?.runtime, key: key,
                installedIDs: feed?.listStore.installedRuntimeIDs
            ) else { continue }
            if !ProjectShell.isShellKey(key), let agentProject,
               let session = feed?.listStore.session(for: key),
               Self.projectIdentity(session.cwd) != Self.projectIdentity(agentProject) {
                continue
            }
            unique.append(key)
        }
        guard let first = unique.first else { return }
        paneKeys = Array(unique.prefix(Self.maxPanes))
        focusedKey = first
    }

    #if DEBUG
    /// Restore local acceptance state, including an initially empty workspace,
    /// without changing the host's shared session groups.
    func inspectionRestoreWorkspace(keys: [String], focus: String?) {
        cancelSplitMotion()
        if paneKeys != keys { paneKeys = keys }
        if focusedKey != focus { focusedKey = focus }
    }
    #endif

    /// Split: add a session as another pane (replaces the focused pane when full).
    func addPane(_ key: String, project: String) {
        if PendingPane.isPending(key) {
            addPendingPane(key)
            return
        }
        canonicalizePaneKeys()
        let key = canonicalPaneKey(key)
        if paneKeys.contains(key) {
            focus(key)
            return
        }
        let agentProject = feed?.listStore.session(for: key)?.cwd ?? project
        guard ProjectShell.isShellKey(key) || canAddAgent(project: agentProject) else {
            actionError = String(localized: "mac.split.project_mismatch")
            return
        }
        leavingPanes[key] = nil
        adoptPreferredModeIfUnset(for: key)
        let before = drawnPaneKeys
        if paneKeys.count >= Self.maxPanes, let focusedKey, let index = paneKeys.firstIndex(of: focusedKey) {
            // Full split: the replaced pane fades out of its slot like a close.
            let replaced = paneKeys[index]
            paneKeys[index] = key
            let slot = before.firstIndex(of: replaced) ?? index
            beginLeaving(replaced, slot: slot)
            paneSurfaces.evict(replaced)
        } else {
            paneKeys.append(key)
        }
        pendingEntrances.insert(key)
        glide(from: before, entering: key)
        focusedKey = key
        requestKeyFocus(key)
        syncGroup()
    }

    /// Reserve a slot immediately (owner request 2026-11-07): the pane is on
    /// screen while the host session is still being created. Layout, focus and
    /// the entrance glide are the same ones a real pane uses; only the content
    /// and the shared group membership wait for creation.
    private func addPendingPane(_ key: String) {
        guard !paneKeys.contains(key) else {
            focus(key)
            return
        }
        let project = projectPath(of: key)
        guard canAddAgent(project: project) || paneKeys.isEmpty else {
            pendingPanes.removeValue(forKey: key)
            actionError = String(localized: "mac.split.project_mismatch")
            return
        }
        let before = drawnPaneKeys
        if paneKeys.count >= Self.maxPanes, let focusedKey,
           let index = paneKeys.firstIndex(of: focusedKey) {
            let replaced = paneKeys[index]
            paneKeys[index] = key
            let slot = before.firstIndex(of: replaced) ?? index
            beginLeaving(replaced, slot: slot)
            paneSurfaces.evict(replaced)
        } else {
            paneKeys.append(key)
        }
        pendingEntrances.insert(key)
        glide(from: before, entering: key)
        focusedKey = key
        requestKeyFocus(key)
        // Deliberately no syncGroup(): a pending pane is not a session yet.
    }

    /// Creation failed or the slot was replaced: withdraw the placeholder.
    func abortPendingPane(_ key: String) {
        guard pendingPanes.removeValue(forKey: key) != nil else { return }
        if let index = paneKeys.firstIndex(of: key) {
            paneKeys.remove(at: index)
            pendingEntrances.remove(key)
            paneSurfaces.evict(key)
            if focusedKey == key {
                focusedKey = paneKeys.isEmpty ? nil : paneKeys[min(index, paneKeys.count - 1)]
                requestKeyFocus(focusedKey)
            }
        }
    }

    /// Agent members define a split's project even while a terminal has focus.
    var splitAgentProject: String {
        if let agent = paneKeys.first(where: { !ProjectShell.isShellKey($0) }) {
            return projectPath(of: agent)
        }
        return focusedKey.map(projectPath(of:)) ?? ""
    }

    func canAddSessionToSplit(_ session: SessionSummary) -> Bool {
        paneKeys.contains(session.key) || canAddAgent(project: session.cwd)
    }

    func canOpenAsSplit(_ sessions: [SessionSummary]) -> Bool {
        let unique = canonicalUniqueSessions(sessions)
        guard (2...Self.maxPanes).contains(unique.count) else { return false }
        return Set(unique.map { Self.projectIdentity($0.cwd) }).count == 1
    }

    func openSplit(_ sessions: [SessionSummary]) {
        let unique = canonicalUniqueSessions(sessions)
        guard canOpenAsSplit(unique) else { return }
        let keys = unique.map(\.key)
        cancelSplitMotion()
        adoptPreferredModes(for: keys, sessions: unique)
        paneKeys = keys
        focusedKey = keys[0]
        requestKeyFocus(keys[0])
        syncGroup()
    }

    private func canonicalUniqueSessions(_ sessions: [SessionSummary]) -> [SessionSummary] {
        var seen: Set<String> = []
        var result: [SessionSummary] = []
        for session in sessions {
            let key = canonicalPaneKey(session.key)
            guard !ProjectShell.isShellKey(key), seen.insert(key).inserted else { continue }
            var resolved = session
            if resolved.key != key, let stored = feed?.listStore.session(for: key) {
                resolved = stored
            }
            result.append(resolved)
        }
        return result
    }

    private func canAddAgent(project: String) -> Bool {
        guard let existing = paneKeys.first(where: {
            !ProjectShell.isShellKey($0) && !PendingPane.isPending($0)
        }) else { return true }
        return Self.projectIdentity(projectPath(of: existing)) == Self.projectIdentity(project)
    }

    private static func projectIdentity(_ path: String) -> String {
        SessionListFiltering.directoryIdentity(ofPath: path)
    }

    /// Pane ✕ / ⌘W: the hosted session keeps running; the pane leaves the split
    /// and its group (which dissolves below two members), focus stays on a
    /// remaining pane and never jumps to the closed session.
    func closePane(_ key: String) {
        guard let index = paneKeys.firstIndex(of: key) else { return }
        if PendingPane.isPending(key) {
            // Nothing is running yet: leave the slot without a group write.
            paneKeys.remove(at: index)
            pendingPanes.removeValue(forKey: key)
            pendingEntrances.remove(key)
            paneSurfaces.evict(key)
            if focusedKey == key {
                focusedKey = paneKeys.isEmpty ? nil : paneKeys[min(index, paneKeys.count - 1)]
            }
            return
        }
        let wasGrouped = paneKeys.count >= 2 && layout.group(containing: key) != nil
        let slot = drawnPaneKeys.firstIndex(of: key) ?? index
        paneKeys.remove(at: index)
        beginLeaving(key, slot: slot)
        if focusedKey == key {
            focusedKey = paneKeys.isEmpty ? nil : paneKeys[min(index, paneKeys.count - 1)]
            requestKeyFocus(focusedKey)
        }
        guard wasGrouped else { return }
        scheduleLayout(WireProtocol.mLayoutRemoveSession, ["key": key])
    }

    /// Focus always names a shown pane, so the sidebar selection and pane
    /// headers cannot follow a session that is not on screen.
    func focus(_ key: String) {
        guard isShownPane(key) else { return }
        acknowledgeUnreadIfNeeded(for: key)
        paneFocusSerial &+= 1
        guard focusedKey != key else { return }
        focusedKey = key
        if PendingPane.isPending(key) { return }
        guard paneKeys.count >= 2, layout.group(containing: key) != nil else { return }
        let project = projectPath(of: key)
        scheduleLayout(WireProtocol.mLayoutSetFocus, ["key": key, "project": project])
    }

    /// Clicking or focusing an already-open/split pane clears any unread dot
    /// locally and sends `session.markRead` to the host even when `MacPaneView`
    /// does not remount or re-present.
    private func acknowledgeUnreadIfNeeded(for key: String) {
        let canonical = canonicalPaneKey(key)
        guard !PendingPane.isPending(canonical), !ProjectShell.isShellKey(canonical) else { return }
        guard feed?.listStore.markReadLocally(key: canonical) == true else { return }
        if let store = paneSurfaces.existingEntry(for: canonical)?.lifetime.boundStore
            ?? paneSurfaces.existingEntry(for: key)?.lifetime.boundStore {
            Task { await store.markRead() }
            return
        }
        guard let client = appModel?.client else { return }
        Task { _ = try? await client.call(WireProtocol.mSessionMarkRead, params: ["key": canonical]) }
    }

    func isShownPane(_ key: String) -> Bool {
        paneKeys.contains(key) || paneKeys.contains { canonicalPaneKey($0) == key }
    }

    /// A lone pane is the focus by definition; gray titles only tell split
    /// panes apart.
    func showsFocus(_ key: String) -> Bool {
        focusedKey == key || (paneKeys.count == 1 && isShownPane(key))
    }

    var canReorderPanes: Bool { paneKeys.count > 1 && leavingPanes.isEmpty }

    /// Called once per press. Updates cannot restart an interrupted gesture.
    func beginPaneDrag(_ key: String) {
        guard paneReorder == nil, canReorderPanes, splitWidth > 0,
              let origin = paneKeys.firstIndex(of: key) else { return }
        paneReorder = PaneReorder(key: key, original: paneKeys, origin: origin)
        withAnimation(MacMotion.state) { liftedPane = key }
    }

    /// One live drag step: `travel` is the pointer's horizontal distance
    /// from the press, in window points. Reposition existing identities only:
    /// focus, surfaces and subscriptions stay as they are.
    func dragPane(_ key: String, travel: CGFloat) {
        guard var drag = paneReorder, drag.key == key else { return }
        // Something else changed the split mid-drag: let it win.
        guard paneKeys.count == drag.original.count, Set(paneKeys) == Set(drag.original),
              let current = paneKeys.firstIndex(of: key) else {
            abandonPaneReorder()
            return
        }
        let geometry = MacPaneDragGeometry(width: splitWidth, count: paneKeys.count)
        let target = geometry.slot(origin: drag.origin, travel: travel)
        if target != current {
            let before = paneKeys
            paneKeys.remove(at: current)
            paneKeys.insert(key, at: target)
            glide(from: before, excluding: key)
        }
        drag.offset = geometry.slotX(drag.origin) + geometry.clampedTravel(travel, from: drag.origin)
            - geometry.slotX(target)
        paneReorder = drag
    }

    /// Release (or a cancelled gesture, which restores the order it started
    /// from): the pane glides into its slot and a changed order is written once.
    func endPaneDrag(_ key: String, cancelled: Bool = false) {
        guard let drag = paneReorder, drag.key == key else { return }
        paneReorder = nil
        // Validate again on release: a roster change may happen after the
        // last mouse move, with no further update to invalidate the drag.
        guard paneKeys.count == drag.original.count, Set(paneKeys) == Set(drag.original) else {
            abandonPaneReorder()
            return
        }
        var offset = drag.offset
        if cancelled, paneKeys != drag.original, Set(paneKeys) == Set(drag.original),
           let current = paneKeys.firstIndex(of: key) {
            let geometry = MacPaneDragGeometry(width: splitWidth, count: paneKeys.count)
            let before = paneKeys
            paneKeys = drag.original
            offset += geometry.slotX(current) - geometry.slotX(drag.origin)
            glide(from: before, excluding: key)
        }
        settle(key, from: offset)
        if !cancelled, paneKeys != drag.original { syncGroup() }
    }

    /// VoiceOver Move Left / Move Right: one slot, written immediately.
    func movePane(_ key: String, by step: Int) {
        guard canReorderPanes, paneReorder == nil, let index = paneKeys.firstIndex(of: key),
              paneKeys.indices.contains(index + step) else { return }
        let before = paneKeys
        paneKeys.swapAt(index, index + step)
        glide(from: before)
        syncGroup()
    }

    private func abandonPaneReorder() {
        paneReorder = nil
        liftedPane = nil
    }

    /// The released pane is drawn where the pointer left it and glides home;
    /// it stays lifted until it has landed.
    private func settle(_ key: String, from offset: CGFloat) {
        guard abs(offset) >= 1, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            // A neighbour may still be waiting for its first glide frame.
            // Keep its reset alive when this pane already sits in its slot.
            withAnimation(MacMotion.state) { liftedPane = nil }
            return
        }
        glideSerial += 1
        let serial = glideSerial
        paneShifts[key] = offset
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.glideSerial == serial else { return }
            withAnimation(MacMotion.paneGlide) { self.paneShifts = [:] }
            try? await Task.sleep(for: .seconds(MacMotion.seconds(MacMotion.paneGlideSeconds)))
            guard self.glideSerial == serial, self.paneReorder == nil, self.liftedPane == key else { return }
            withAnimation(MacMotion.state) { self.liftedPane = nil }
        }
    }

    // MARK: - Split motion

    /// Panes on screen in the split: the split's panes plus closed ones that
    /// are still fading out in their old slots.
    var drawnPaneKeys: [String] {
        guard !leavingPanes.isEmpty else { return paneKeys }
        var keys = paneKeys
        for (key, slot) in leavingPanes.sorted(by: { $0.value < $1.value }) where !keys.contains(key) {
            keys.insert(key, at: min(slot, keys.count))
        }
        return keys
    }

    /// Navigation replaces the split in one step: drop exits and glides.
    /// Assigning an equal value still notifies Observation and walks the whole
    /// retained hierarchy, so only touch state that actually changes.
    private func cancelSplitMotion() {
        glideSerial += 1
        if !paneShifts.isEmpty { paneShifts = [:] }
        if !leavingPanes.isEmpty { leavingPanes = [:] }
        if paneReorder != nil || liftedPane != nil { abandonPaneReorder() }
    }

    /// The closed pane stays in its slot while it fades out, then leaves the
    /// layout and the panes after it glide into the freed space.
    private func beginLeaving(_ key: String, slot: Int) {
        pendingEntrances.remove(key)
        leavingPanes[key] = slot
        glideSerial += 1
        let serial = glideSerial
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(MacMotion.seconds(MacMotion.paneExitSeconds)))
            guard let self, self.glideSerial == serial,
                  self.leavingPanes[key] != nil, !self.paneKeys.contains(key) else { return }
            let before = self.drawnPaneKeys
            self.leavingPanes[key] = nil
            self.glide(from: before)
        }
    }

    /// Draw every pane whose slot moved at its previous position (and a new
    /// last pane just beyond the trailing edge) in the same update as the
    /// layout change, then animate the offsets home once that frame is on
    /// screen; building a pane can block long enough to swallow an animation
    /// started with the change.
    private func glide(from before: [String], entering: String? = nil, excluding dragged: String? = nil) {
        glideSerial += 1
        let after = drawnPaneKeys
        var shifts: [String: CGFloat] = [:]
        if splitWidth > 0, !before.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for (index, key) in after.enumerated() where key != dragged {
                if let old = before.firstIndex(of: key) {
                    let delta = slotX(old, of: before.count) - slotX(index, of: after.count)
                    if abs(delta) >= 1 { shifts[key] = delta }
                } else if key == entering, index == after.count - 1, after.count > before.count {
                    shifts[key] = splitWidth - slotX(index, of: after.count)
                }
            }
        }
        paneShifts = shifts
        guard !shifts.isEmpty else { return }
        let serial = glideSerial
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, self.glideSerial == serial else { return }
            withAnimation(MacMotion.paneGlide) { self.paneShifts = [:] }
        }
    }

    /// Leading edge of a slot: the split shares its width equally.
    private func slotX(_ index: Int, of count: Int) -> CGFloat {
        splitWidth * CGFloat(index) / CGFloat(max(count, 1))
    }

    // MARK: - Keyboard focus follows the selected pane

    func requestKeyFocus(_ key: String?) {
        guard let key else { return }
        keyFocusTarget = key
        keyFocusSerial += 1
        if mode(for: key) == .chat, let signal = paneSignals[key] {
            signal.composerFocusSerial = keyFocusSerial
        }
    }

    /// The composer focus request a pane passes down (zero: leave focus alone).
    func composerFocusRequest(for key: String) -> Int {
        keyFocusTarget == key && mode(for: key) == .chat ? keyFocusSerial : 0
    }

    /// The caret entered a pane's composer by itself (Tab or a click on it):
    /// that pane becomes the selected one.
    func composerDidGainFocus(_ key: String) {
        keyFocusTarget = key
        focus(key)
    }

    /// After a click inside a chat pane: keep selectable text or the pane's
    /// own composer, otherwise move the caret into the pane's composer. Runs
    /// once the click finished, so the clicked view already took focus.
    func claimKeysAfterClick(in key: String, window: NSWindow?) {
        guard paneFrames[key] != nil, mode(for: key) == .chat else { return }
        if let textView = window?.firstResponder as? NSTextView,
           let frame = paneFrames[key], let content = window?.contentView {
            // A long message's document centre can lie outside its pane.
            // Use the clipped portion, and keep focus even before a drag has
            // produced its first selected character.
            let rect = textView.convert(textView.visibleRect, to: nil)
            let topLeft = CGPoint(x: rect.midX, y: content.bounds.height - rect.midY)
            if !rect.isEmpty, frame.contains(topLeft), textView.isEditable || textView.isSelectable {
                keyFocusTarget = key
                return
            }
        }
        requestKeyFocus(key)
    }

    /// A click or key in the last half second (a stale current event from
    /// earlier input does not count).
    private static var selectionCameFromPerson: Bool {
        guard let event = NSApp.currentEvent,
              ProcessInfo.processInfo.systemUptime - event.timestamp < 0.5 else { return false }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown: return true
        default: return false
        }
    }

    /// True when opening `key` can switch strictly among already-mounted panes
    /// (zero cold pane creation), so the sidebar can open synchronously in the
    /// click frame; cold targets defer one runloop turn so the selection paints
    /// immediately and rapid clicks coalesce.
    func isWarmOpen(_ key: String, sessions: [SessionSummary]) -> Bool {
        let canonical = canonicalPaneKey(key)
        if paneKeys.contains(canonical) { return true }
        if let group = layout.group(containing: canonical) {
            let members = matchingGroupMembers(group, sessions: sessions, selected: canonical)
            if members.count >= 2 {
                return members.prefix(Self.maxPanes).allSatisfy {
                    paneSurfaces.existingEntry(for: canonicalPaneKey($0)) != nil
                }
            }
        }
        return paneSurfaces.existingEntry(for: canonical) != nil
    }

    static var selectionCameFromPointer: Bool {
        selectionCameFromPerson && NSApp.currentEvent?.type != .keyDown
    }

    // MARK: - Prompts card jump

    /// Scroll a pane's chat to one prompt; a terminal pane switches to chat.
    func scrollToPrompt(_ messageID: String, in key: String) {
        if mode(for: key) == .terminal { setMode(.chat, for: key) }
        focus(key)
        let request = ChatScrollRequest(messageID: messageID)
        scrollRequests[key] = request
        paneSignals[key]?.scrollRequest = request
    }

    /// Insert a prompt's text into the pane's chat composer and focus it;
    /// a terminal pane switches to chat so the composer is visible.
    func insertIntoComposer(_ text: String, in key: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        if mode(for: key) == .terminal { setMode(.chat, for: key) }
        focus(key)
        requestKeyFocus(key)
        let request = ComposerInsertRequest(text: cleaned)
        composerInsertRequests[key] = request
        paneSignals[key]?.composerInsertRequest = request
    }

    /// The prompts card's last row: keep the current presentation and return
    /// this pane to its latest position (chat bottom, or live terminal output).
    func scrollToLatest(in key: String) {
        focus(key)
        scrollRequests[key] = nil
        paneSignals[key]?.scrollRequest = nil
        if mode(for: key) == .terminal {
            let next = (terminalLatestRequests[key] ?? 0) + 1
            terminalLatestRequests[key] = next
            paneSignals[key]?.terminalLatestSerial = next
        } else {
            let next = (latestScrollRequests[key] ?? 0) + 1
            latestScrollRequests[key] = next
            paneSignals[key]?.latestScrollSerial = next
        }
    }

    /// Follow a promoted session key: history, reading position, search
    /// selection and the pane itself (its slot, focus and native host).
    func replaceKey(_ old: String, with new: String) {
        sessionPresentation.promote(old, to: new, host: hostID)
        navigation.host.history.replace(old, with: new)
        if let position = navigation.host.reading.removeValue(forKey: old) {
            navigation.host.reading[new] = position
        }
        if navigation.host.search.selection == old { navigation.host.search.selection = new }
        if paneSignals[new] == nil, let migrated = paneSignals.removeValue(forKey: old) {
            paneSignals[new] = migrated
        }
        var promotedPane = false
        if let index = paneKeys.firstIndex(of: old) {
            promotedPane = true
            // The renamed pane keeps its native host; a pane already showing
            // the canonical session wins and the duplicate leaves the split.
            cancelSplitMotion()
            if paneKeys.contains(new) {
                paneKeys.remove(at: index)
            } else {
                paneKeys[index] = new
                paneSurfaces.rename(old, to: new)
            }
            pendingEntrances.remove(old)
            paneFrames[old] = nil
            if keyFocusTarget == old { keyFocusTarget = new }
        }
        if focusedKey == old { focusedKey = new }
        if promotedPane { syncGroup() }
    }

    /// Only sessions form a TUI group: terminal panes stay local to the Mac.
    private func syncGroup() {
        let sessionKeys = paneKeys.filter {
            !ProjectShell.isShellKey($0) && !PendingPane.isPending($0)
        }
        guard sessionKeys.count >= 2 else { return }
        let groupProject = Self.projectIdentity(projectPath(of: sessionKeys[0]))
        var params: [String: Any] = ["project": groupProject, "keys": sessionKeys]
        if let focusedKey, sessionKeys.contains(focusedKey) { params["focus"] = focusedKey }
        scheduleLayout(WireProtocol.mLayoutSetGroup, params)
    }

    private func scheduleLayout(_ method: String, _ params: [String: Any]) {
        #if DEBUG
        // Presentation inspections never change the person's shared host groups.
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-CorralInspectToolActivity"),
              !arguments.contains("-CorralInspectPaneReorder") else { return }
        #endif
        guard let client = appModel?.client else { return }
        let host = hostID
        Task { [weak self] in
            guard let self, self.hostID == host, self.appModel?.client === client else { return }
            _ = await self.call(method, params, background: true)
        }
    }

    /// The pane finished (or skipped) its entrance.
    func clearEntrance(_ key: String) {
        pendingEntrances.remove(key)
    }

    // MARK: - Layout watch (shared with the TUI)

    func startLayoutWatch() {
        guard let client = appModel?.client else { return }
        guard client.hostCapabilities.desktopLayout else {
            stopLayoutWatch()
            layout = .empty
            Task { await loadRuntimes(client) }
            return
        }
        guard layoutClient !== client else { return }
        stopLayoutWatch()
        layoutClient = client
        let generation = layoutGeneration
        let events = client.subscribe(channel: WireProtocol.chLayout)
        layoutTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled, self.layoutClient === client,
                      self.layoutGeneration == generation else { break }
                let snapshot: DesktopLayout?
                if let raw = event.rawEnvelopeData {
                    snapshot = try? await RemoteJSONDecoder.decodeEnvelopeDataOffMain(DesktopLayout.self, from: raw)
                    guard !Task.isCancelled, self.layoutClient === client,
                          self.layoutGeneration == generation else { break }
                } else {
                    snapshot = try? RemoteJSONDecoder.decode(DesktopLayout.self, from: event.data)
                }
                if let snapshot {
                    self.applyLayout(snapshot)
                }
            }
        }
        readyHandlerID = client.addReadyHandler { [weak self] in
            guard let self, self.layoutClient === client, self.layoutGeneration == generation else { return }
            Task { await self.pullLayout() }
            Task { await self.loadRuntimes(client) }
        }
        // Catalog loading must not wait behind an unrelated layout request.
        Task { await pullLayout() }
        Task { await loadRuntimes(client) }
    }

    func stopLayoutWatch() {
        runtimeCatalog.reset()
        layoutGeneration = UUID()
        layoutWatchDriver.cancel()
        layoutTask?.cancel()
        layoutTask = nil
        let readyID = readyHandlerID
        let client = layoutClient
        readyHandlerID = nil
        layoutClient = nil
        // Unwatch the exact client that was watched. A bare Task would race a
        // just-started watch on the new host and could unwatch the new
        // subscription; binding the call to the captured client avoids that.
        if let readyID, let client {
            client.removeReadyHandler(readyID)
        }
        if let client {
            let captured = client
            Task { _ = try? await captured.call(WireProtocol.mLayoutUnwatch) }
        }
    }

    func retryRuntimes() async {
        guard let client = appModel?.client else { return }
        await loadRuntimes(client, retry: true)
    }

    private func loadRuntimes(_ client: RemoteClient, retry: Bool = false) async {
        guard appModel?.client === client else { return }
        await runtimeCatalog.load(for: client, retry: retry) {
            try await client.call(WireProtocol.mRuntimesList)
        }
    }

    private func pullLayout() async {
        guard let client = layoutClient else { return }
        let generation = layoutGeneration
        await layoutWatchDriver.run(
            isStillActive: { [weak self] in
                guard let self else { return false }
                return self.layoutClient === client && self.layoutGeneration == generation
            },
            attempt: { [weak self] _ in
                let snapshot = try await client.call(WireProtocol.mLayoutWatch, as: DesktopLayout.self)
                guard let self, !Task.isCancelled, self.layoutClient === client, self.layoutGeneration == generation else { return }
                self.applyLayout(snapshot)
            }
        )
    }

    private func applyLayout(_ snapshot: DesktopLayout) {
        #if DEBUG
        guard !ProcessInfo.processInfo.arguments.contains("-CorralInspectToolActivity") else { return }
        #endif
        let fromCache = layoutHydratedFromCache
        layoutHydratedFromCache = false
        // Revision 0 means the host reset its counter: only accept it over an
        // empty or cache-hydrated layout, otherwise a reset snapshot could roll back newer state.
        if !fromCache {
            if snapshot.revision == 0 {
                guard layout.revision == 0 else { return }
            } else {
                guard snapshot.revision >= layout.revision else { return }
            }
        }
        let canonicalSnapshot = snapshot.canonicalized(using: canonicalPaneKey)
        if layout != canonicalSnapshot {
            layout = canonicalSnapshot
            if let hostID {
                Self.saveCachedLayout(canonicalSnapshot, for: hostID)
            }
        }
    }

    private static func cachedLayoutKey(for hostID: String) -> String {
        "corral.mac.cachedDesktopLayout.\(hostID)"
    }

    private static func loadCachedLayout(for hostID: String) -> DesktopLayout? {
        guard let data = UserDefaults.standard.data(forKey: cachedLayoutKey(for: hostID)) else { return nil }
        return try? JSONDecoder().decode(DesktopLayout.self, from: data)
    }

    private static func saveCachedLayout(_ layout: DesktopLayout, for hostID: String) {
        guard !hostID.isEmpty else { return }
        let key = cachedLayoutKey(for: hostID)
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(layout) else { return }
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - Session actions (pane header, sidebar menu and menu bar share these)

    func togglePin(_ key: String) async {
        do {
            try await setPinned(!layout.isPinned(key), key: key)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// TUI pin semantics: a member pins or unpins its whole visible split;
    /// a standalone session pins only itself. Already-desired targets are
    /// skipped so repeated members in one batch cannot toggle the split back.
    private func setPinned(_ pinned: Bool, key: String) async throws {
        let method: String
        let params: [String: Any]
        if let group = layout.group(containing: key) {
            guard group.pinned != pinned else { return }
            method = WireProtocol.mLayoutPinGroup
            params = ["group_id": group.id]
        } else {
            guard (layout.pinnedSessions[key] != nil) != pinned else { return }
            method = WireProtocol.mLayoutPin
            params = ["key": key]
        }
        var failure: String?
        guard await call(method, params, onFailure: { failure = $0 }) != nil else {
            throw MacSessionBatch.Failure(message: failure ?? String(localized: "error.not_connected"))
        }
        sidebarMutationRevision &+= 1
    }

    func applySessionAction(_ action: MacSessionBatch.Action, key: String) async throws {
        if action == .pin || action == .unpin {
            try await setPinned(action == .pin, key: key)
            return
        }
        let method: String
        var params: [String: Any] = ["key": key]
        switch action {
        case .stop:
            method = WireProtocol.mSessionStop
        case .delete:
            method = WireProtocol.mSessionDelete
        case .pin, .unpin:
            return
        }
        params["confirm"] = true
        var failure: String?
        guard await call(method, params, onFailure: { failure = $0 }) != nil else {
            throw MacSessionBatch.Failure(message: failure ?? String(localized: "error.not_connected"))
        }
        if action == .delete {
            let canonicalKey = canonicalPaneKey(key)
            navigation.host.history.remove(key)
            navigation.host.reading[key] = nil
            if canonicalKey != key {
                navigation.host.history.remove(canonicalKey)
                navigation.host.reading[canonicalKey] = nil
            }
            feed?.listStore.removeSession(key: key)
            sidebarMutationRevision &+= 1
            if let hostID {
                appModel?.followUpQueue.clearSession(hostID: hostID, sessionKey: key)
            }
            if canonicalKey != key {
                feed?.listStore.removeSession(key: canonicalKey)
                if let hostID {
                    appModel?.followUpQueue.clearSession(hostID: hostID, sessionKey: canonicalKey)
                }
            }
            closePane(key)
            terminals.close(key)
            paneSurfaces.evict(key)
            if canonicalKey != key {
                closePane(canonicalKey)
                terminals.close(canonicalKey)
                paneSurfaces.evict(canonicalKey)
            }
        }
    }

    func setCollapsed(_ group: DesktopGroup, collapsed: Bool) async {
        await call(WireProtocol.mLayoutCollapse, ["group_id": group.id, "collapsed": collapsed])
    }

    /// Fork / continue with another assistant: the new session opens in a pane
    /// beside its source, as the TUI's advanced actions do.
    func fork(_ source: SessionSummary) async {
        await createBeside(source, method: WireProtocol.mSessionCopy, params: ["key": source.key])
    }

    func handoff(_ source: SessionSummary, to runtimeID: String) async {
        await createBeside(source, method: WireProtocol.mSessionHandoff, params: ["key": source.key, "runtime": runtimeID])
    }

    /// The shared tracker shows the cue in the pane header and composer in the
    /// same frame as the menu selection; the call only settles it.
    var restarts: SessionRestartTracker? { appModel?.restarts }

    func restart(_ key: String) async {
        guard let restarts, restarts.begin(key) else { return }
        let result = await call(WireProtocol.mSessionRestart, ["key": key])
        restarts.finish(key, succeeded: result != nil)
    }

    func isStopping(_ key: String) -> Bool {
        let resolved = canonicalPaneKey(key)
        return stoppingKeys.contains(key) || stoppingKeys.contains(resolved)
    }

    #if DEBUG
    func setInspectionTransientFeedback(_ feedback: TransientFeedback?) {
        transientFeedbackTask?.cancel()
        transientFeedbackTask = nil
        transientFeedback = feedback
    }
    #endif

    private func showTransientFeedback(_ feedback: TransientFeedback, dismissAfter: Duration? = .seconds(2.2)) {
        transientFeedbackTask?.cancel()
        transientFeedbackTask = nil
        transientFeedback = feedback
        guard let dismissAfter else { return }
        transientFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: dismissAfter)
            guard !Task.isCancelled else { return }
            self?.transientFeedback = nil
        }
    }

    func stop(_ key: String) async {
        let resolvedKey = canonicalPaneKey(key)
        guard !isStopping(resolvedKey) else { return }
        stoppingKeys.insert(resolvedKey)
        defer { stoppingKeys.remove(resolvedKey) }
        showTransientFeedback(.stopping(resolvedKey), dismissAfter: nil)
        let host = hostID
        let result = await call(WireProtocol.mSessionStop, ["key": key, "confirm": true])
        guard hostID == host else {
            if transientFeedback == .stopping(resolvedKey) { transientFeedback = nil }
            return
        }
        guard result != nil else {
            if transientFeedback == .stopping(resolvedKey) { transientFeedback = nil }
            return
        }
        await feed?.refresh(showLoading: false)
        showTransientFeedback(.stopped(resolvedKey))
    }

    func copySessionLink(_ link: String, key: String) {
        guard !link.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        showTransientFeedback(.copiedLink(canonicalPaneKey(key)))
    }

    func copyCorralID(_ corralID: String, key: String) {
        guard !corralID.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(corralID, forType: .string)
        showTransientFeedback(.copiedCorralID(canonicalPaneKey(key)))
    }

    func copyCorralIDs(_ corralIDs: [String]) {
        guard !corralIDs.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(corralIDs.joined(separator: "\n"), forType: .string)
        showTransientFeedback(.copiedCorralID("batch"))
    }

    func copyPrompt(_ text: String, key: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cleaned, forType: .string)
        showTransientFeedback(.copiedPrompt(canonicalPaneKey(key)))
    }

    func copyAllPrompts(_ text: String, key: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cleaned, forType: .string)
        showTransientFeedback(.copiedAllPrompts(canonicalPaneKey(key)))
    }

    func copyDiagnostics() async {
        let text: String
        if let client = appModel?.client {
            text = await client.collectDiagnosticsJSON()
        } else {
            text = "{\"client\":{\"state\":{\"connection\":\"disconnected\"}},\"host\":{\"available\":false,\"error_code\":\"not_connected\"}}"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showTransientFeedback(.copiedDiagnostics)
    }

    func exportSession(_ key: String) async {
        let resolvedKey = canonicalPaneKey(key)
        guard !ProjectShell.isShellKey(resolvedKey), !PendingPane.isPending(resolvedKey) else { return }
        showTransientFeedback(.exporting(resolvedKey), dismissAfter: nil)
        let host = hostID
        let payload = await call(WireProtocol.mSessionExport, ["key": resolvedKey], refreshLayout: false)
        guard hostID == host, !Task.isCancelled else {
            if transientFeedback == .exporting(resolvedKey) { transientFeedback = nil }
            return
        }
        guard let dict = payload as? [String: Any],
              let path = dict["path"] as? String,
              !path.isEmpty else {
            if transientFeedback == .exporting(resolvedKey) { transientFeedback = nil }
            if payload != nil {
                actionError = String(localized: "error.unknown")
            }
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showTransientFeedback(.copied(resolvedKey))
    }

    func requestDelete(_ targets: [SessionSummary]) {
        guard !batch.isRunning, !targets.isEmpty else { return }
        pendingDeleteTargets = targets
    }

    func performBatchAction(
        _ action: MacSessionBatch.Action,
        on targets: [SessionSummary],
        labelForKey: @escaping (String) -> String
    ) {
        guard let client = appModel?.client, let host = hostID, !batch.isRunning, !targets.isEmpty else { return }
        Task {
            if action == .stop {
                showTransientFeedback(.stoppingBatch(targets.count), dismissAfter: nil)
            }
            let result = await batch.run(keys: targets.map(\.key), isCurrent: {
                self.hostID == host && self.appModel?.client === client
            }) { key in
                try await self.applySessionAction(action, key: key)
            }
            guard self.hostID == host else { return }
            if action == .stop {
                await feed?.refresh(showLoading: false)
                if result.failures.isEmpty, !result.succeeded.isEmpty {
                    showTransientFeedback(.stoppedBatch(result.succeeded.count))
                } else if transientFeedback == .stoppingBatch(targets.count) {
                    transientFeedback = nil
                }
            }
            if !result.failures.isEmpty {
                let names = Dictionary(targets.map { ($0.key, labelForKey($0.key)) },
                                       uniquingKeysWith: { first, _ in first })
                batchError = String(localized: "mac.sessions.result \(result.succeeded.count) \(targets.count)")
                    + "\n\n" + result.failures.map { "\(names[$0.key] ?? $0.key): \($0.message)" }.joined(separator: "\n")
            }
        }
    }

    func resume(_ key: String) async -> Bool {
        await call(WireProtocol.mSessionResume, ["key": key]) != nil
    }

    /// Terminal view starting an ended session: the failure belongs to the
    /// pane that asked, so it is returned instead of raised as a window alert.
    func resumeInPane(_ key: String) async -> Error? {
        guard let client = appModel?.client else { return RemoteClient.ConnectionError.notConnected }
        let host = hostID
        do {
            let result = try await client.call(WireProtocol.mSessionResume, params: ["key": key])
            guard !Task.isCancelled, appModel?.client === client, hostID == host else {
                return CancellationError()
            }
            if let session = try? SessionActionsMenu.decodeNewSession(from: result) {
                feed?.listStore.patchSession(session)
            }
            return nil
        } catch {
            return error
        }
    }

    /// TUI top bar: click an assistant to add a pane with a new session in the
    /// split's existing agent project, even when a terminal has focus.
    func newSessionPane(runtimeID: String) async {
        guard let client = appModel?.client, let host = hostID else {
            actionError = String(localized: "error.not_connected")
            return
        }
        guard runtimes.contains(where: { $0.id == runtimeID }) else { return }
        let project = splitAgentProject
        // Reserve the pane before the RPC (owner request 2026-11-07): creation
        // receipt polling can take seconds, and until now the split showed
        // nothing for all of it. The placeholder is promoted in place.
        let pendingKey = "__pending__:\(UUID().uuidString.lowercased().prefix(8))"
        let title = runtimes.first(where: { $0.id == runtimeID })?.name ?? runtimeID
        pendingPanes[pendingKey] = PendingPane(
            key: pendingKey, runtimeID: runtimeID, project: project,
            title: String(localized: "session.new.creating") + " " + title
        )
        addPane(pendingKey, project: project)
        sidebarMutationRevision &+= 1
        do {
            let created = try await SessionCreationCoordinator.create(
                hostID: host, runtimeID: runtimeID, cwd: project,
                supportsReceipts: client.hostCapabilities.sessionCreateReceipts,
                call: { method, params in try await client.call(method, params: params) }
            )
            guard !Task.isCancelled, appModel?.client === client, hostID == host else { return }
            openCreated(created, asPane: true, replacing: pendingKey)
        } catch {
            guard !Task.isCancelled, appModel?.client === client, hostID == host else { return }
            abortPendingPane(pendingKey)
            actionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    /// Pane frames in window coordinates (top-left origin), for click-to-focus.
    @ObservationIgnored var paneFrames: [String: CGRect] = [:]

    /// Only shown panes, in slot order: a retained dormant or departing host
    /// can still have a frame under the visible pane and must never take focus.
    func paneKey(atWindowPoint point: CGPoint) -> String? {
        // Canonical key per shown slot, computed once (resolvedKey hits the store).
        let canonicals = paneKeys.map(canonicalPaneKey)
        // Cheap path first: direct and canonical frames without scanning aliases.
        for (index, key) in paneKeys.enumerated() {
            if paneFrames[key]?.contains(point) == true { return key }
            let canonical = canonicals[index]
            if canonical != key, paneFrames[canonical]?.contains(point) == true { return key }
        }
        // Alias frames (a frame stored under a migrated provisional key):
        // single scan, only frames resolving to a shown pane can claim focus.
        let shown = Set(canonicals)
        for (frameKey, frame) in paneFrames where frame.contains(point) {
            if shown.contains(canonicalPaneKey(frameKey)) {
                // Slot order wins when overlapping frames resolve alike.
                for (index, key) in paneKeys.enumerated() {
                    if canonicals[index] == canonicalPaneKey(frameKey) { return key }
                }
            }
        }
        return nil
    }

    func openCreated(_ session: SessionSummary, asPane: Bool, replacing pendingKey: String? = nil) {
        sidebarMutationRevision &+= 1
        if let pendingKey, pendingPanes.removeValue(forKey: pendingKey) != nil,
           paneKeys.firstIndex(of: pendingKey) == nil {
            // The person closed the reserved slot while creation ran: the
            // session exists on the host now, so list it, but do not bring a
            // pane back that they just dismissed.
            feed?.listStore.patchSession(session)
            feed?.listStore.rememberOpened(session)
            return
        }
        if let pendingKey, let index = paneKeys.firstIndex(of: pendingKey) {
            // Promote in place: same slot, same width, no second column.
            pendingEntrances.remove(pendingKey)
            let key = session.key
            feed?.listStore.patchSession(session)
            feed?.listStore.rememberOpened(session)
            applyNewSessionMode(to: key)
            paneKeys[index] = key
            paneSurfaces.rename(pendingKey, to: key)
            if focusedKey == pendingKey { focusedKey = key }
            if keyFocusTarget == pendingKey { keyFocusTarget = key }
            paneFrames[pendingKey] = nil
            syncGroup()
            return
        }
        feed?.listStore.patchSession(session)
        feed?.listStore.rememberOpened(session)
        applyNewSessionMode(to: session.key)
        if asPane, !paneKeys.isEmpty, canAddSessionToSplit(session) {
            addPane(session.key, project: session.cwd)
        } else {
            cancelSplitMotion()
            paneKeys = [session.key]
            focusedKey = session.key
            requestKeyFocus(session.key)
        }
    }

    private func createBeside(_ source: SessionSummary, method: String, params: [String: Any]) async {
        guard let payload = await call(method, params, refreshLayout: false),
              let created = try? SessionActionsMenu.decodeNewSession(from: payload) else { return }
        if !paneKeys.contains(source.key) {
            cancelSplitMotion()
            paneKeys = [source.key]
        }
        openCreated(created, asPane: true)
    }

    /// `background` marks syncs that follow pane changes (group, focus,
    /// removal): a failure there is retried by the next change, so it must not
    /// interrupt with an alert the way a failed user action does.
    @discardableResult
    private func call(
        _ method: String, _ params: [String: Any] = [:], refreshLayout: Bool = true, background: Bool = false,
        onFailure: ((String) -> Void)? = nil
    ) async -> Any? {
        let report: (String) -> Void = { message in
            if let onFailure { onFailure(message) } else if !background { self.actionError = message }
        }
        guard let client = appModel?.client else {
            report(String(localized: String.LocalizationValue("error.not_connected")))
            return nil
        }
        let host = hostID
        do {
            let result = try await client.call(method, params: params)
            guard !Task.isCancelled, appModel?.client === client, hostID == host else { return nil }
            if [WireProtocol.mSessionResume, WireProtocol.mSessionRestart].contains(method),
               let session = try? SessionActionsMenu.decodeNewSession(from: result) {
                feed?.listStore.patchSession(session)
            }
            if refreshLayout, method.hasPrefix("layout."),
               let snapshot = try? RemoteJSONDecoder.decode(DesktopLayout.self, from: result) {
                applyLayout(snapshot)
            }
            return result
        } catch {
            guard !Task.isCancelled, appModel?.client === client, hostID == host else { return nil }
            if !(error is CancellationError) {
                if background {
                    // Background group/focus/remove syncs retry on the next
                    // change; trace the drop so a permanently forked split is diagnosable.
                    debugTrace("mac layout background \(method) failed: \(error)")
                } else {
                    report(SessionActionsMenu.failureMessage(for: error))
                }
            }
            return nil
        }
    }

    /// Folder of a pane: the session's project or the shell's start folder.
    func projectPath(of key: String) -> String {
        if let pending = pendingPanes[key] { return pending.project }
        if ProjectShell.isShellKey(key) { return shells.shell(for: key)?.project ?? "" }
        return feed?.listStore.session(for: key)?.cwd ?? ""
    }

    // MARK: - Terminal panes (design: Project terminal)

    /// ⌥F12 / toolbar: focus the folder's terminal pane, bring back a shell of
    /// that folder still running on the host, or start a new one.
    func openTerminal(project: String) async {
        guard let client = appModel?.client else {
            actionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        let host = hostID
        await shells.refresh(client: client)
        guard hostID == host else { return }
        let ofProject = shells.shells.filter { $0.project == project }
        if let shown = paneKeys.last(where: { key in ofProject.contains { $0.key == key } }) {
            focus(shown)
            requestKeyFocus(shown)
        } else if let running = ofProject.last {
            showTerminalPane(running.key)
        } else {
            await newTerminal(project: project)
        }
    }

    /// ⌥⌘T / Add Pane ▸ Terminal: a new shell in `project`, as a pane.
    func newTerminal(project: String) async {
        guard let client = appModel?.client else {
            actionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        let host = hostID
        let shell = await shells.open(project: project, grid: newPaneTerminalGrid(), client: client)
        guard hostID == host else { return }
        guard let shell else {
            actionError = shells.failure
            shells.failure = nil
            return
        }
        showTerminalPane(shell.key)
    }

    /// The grid the new terminal pane's body will fit: its slot width once it
    /// joins the split (it replaces the focused pane when the split is full),
    /// the split height below the pane header.
    private func newPaneTerminalGrid() -> TerminalGrid? {
        guard splitWidth > 0, splitHeight > 0 else { return nil }
        let joining = paneKeys.isEmpty ? 1 : min(paneKeys.count + 1, Self.maxPanes)
        let width = (splitWidth - CGFloat(joining - 1)) / CGFloat(joining)
        return TerminalAppearance.fittingGrid(for: CGSize(width: width, height: splitHeight - Self.paneHeaderHeight * interfaceScale), interfaceScale: interfaceScale)
    }

    /// Pane header plus its divider (`MacPaneHeader`, `MacShellPane`).
    static let paneHeaderHeight: CGFloat = 31

    private func showTerminalPane(_ key: String) {
        if paneKeys.isEmpty {
            pendingEntrances = []
            cancelSplitMotion()
            paneKeys = [key]
            focusedKey = key
            requestKeyFocus(key)
        } else {
            addPane(key, project: "")
        }
    }

    /// Pane ✕ / ⌘W. A terminal pane ends its shell (asking first while a
    /// program runs in it); a session pane only leaves the split.
    func requestClose(_ key: String) {
        guard ProjectShell.isShellKey(key) else {
            closePane(key)
            return
        }
        guard let client = appModel?.client else {
            closePane(key)
            return
        }
        Task {
            if await shells.isBusy(key, client: client), let shell = shells.shell(for: key) {
                pendingTerminalClose = shell
            } else {
                endTerminal(key)
            }
        }
    }

    func endTerminal(_ key: String) {
        pendingTerminalClose = nil
        closePane(key)
        terminals.close(key)
        guard let client = appModel?.client else { return }
        Task { await shells.close(key, client: client) }
    }

    /// The shell exited (`exit`) or is gone from the host: drop its pane.
    func terminalEnded(_ key: String) {
        shells.removeEnded(key)
        closePane(key)
        terminals.close(key)
    }
}
