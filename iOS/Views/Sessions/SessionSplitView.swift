#if os(iOS)
import SwiftUI

/// The one adaptive iOS container (owner decisions 2026-11-01): a regular
/// width (iPad, unfolded iPhone Duo) shows a Mac-like sidebar of the selected
/// machine's sessions beside the selected conversation; a compact width
/// (iPhone, folded Duo, narrow windows) collapses it natively to a stack.
/// Folding is a resize of this same tree, so the open conversation, draft,
/// scroll position and chat/terminal mode carry over. Never chosen by idiom.
/// Without a paired machine it is the machines page with its pairing state.
struct SessionSplitRoot: View {
    @Environment(AppModel.self) private var appModel
    @State private var showPairing = false

    var body: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectEmptyWelcome")
                || ProcessInfo.processInfo.arguments.contains("-CorralInspectAccountSheet")
                || ProcessInfo.processInfo.arguments.contains("-CorralInspectPaywallSheet") {
                NavigationStack { HostListView() }
            } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectHostSettings") {
                NavigationStack {
                    HostSettingsView(
                        host: appModel.selectedHost ?? HostInfo(
                            hostID: "inspect-mac",
                            name: "MacBook Pro",
                            publicKeyHex: String(repeating: "a1b2c3d4", count: 8)
                        )
                    )
                }
            } else if let host = appModel.selectedHost {
                SessionSplitView(host: host, onPair: { showPairing = true })
                    .id(host.hostID)
            } else {
                NavigationStack { HostListView() }
                    .onAppear { PushRegistrar.shared.updateAppIconBadge(0) }
            }
            #else
            if let host = appModel.selectedHost {
                SessionSplitView(host: host, onPair: { showPairing = true })
                    // A machine switch starts a fresh feed and clears the selection.
                    .id(host.hostID)
            } else {
                NavigationStack { HostListView() }
                    .onAppear { PushRegistrar.shared.updateAppIconBadge(0) }
            }
            #endif
        }
        .sheet(isPresented: $showPairing) {
            PairingScannerView()
        }
        .onChange(of: PushRegistrar.shared.pendingOpen.ticket) { _, _ in
            if PushRegistrar.shared.pendingOpen.request != nil {
                showPairing = false
            }
        }
        .focusedSceneValue(\.corralPairMachine, CorralCommandAction(id: "pair") { showPairing = true })
        .onAppear {
            appModel.refreshHosts()
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectPairing") {
                showPairing = true
            }
        }
    }
}

private struct SessionSplitView: View {
    let host: HostInfo
    let onPair: () -> Void

    /// The window's width class, read outside the columns (a sidebar column
    /// always reports compact). Compact means the split shows one stack.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var appModel
    @State private var feed: HostSessionFeed
    @State private var presentation: ConversationPresentation
    @State private var terminals = MobileTerminalSessions()
    @State private var selection: SessionRoute?
    /// A conversation opened by New Session (or copy/hand-off) focuses its composer once.
    @State private var autoFocusKey: String?
    @State private var modeRequestCounter = 0
    @State private var requestedMode: SessionModeRequest?
    @State private var pendingScrollRequest: ChatScrollRequest?
    @State private var searchLocateTask: Task<Void, Never>?
    @State private var showSettings = false
    @State private var showQuotas = false
    @State private var showCoco = false
    @State private var newSessionRequest = 0
    @State private var notificationDismissNonce = 0
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Explicit compact-column binding (iOS 17+): on iPhone, programmatic
    /// `selection` mutations alone leave `NavigationSplitView` stuck on `.sidebar`
    /// unless `preferredCompactColumn` is also driven to `.detail`.
    @State private var preferredCompactColumn: NavigationSplitViewColumn
    /// Guards against `NavigationSplitView` bouncing `preferredCompactColumn` back
    /// to `.sidebar` during initial layout or foreground-resume sync right after a
    /// programmatic navigation.
    @State private var programmaticDetailUntil: ContinuousClock.Instant?
    /// Single cancellable task for delayed programmatic compact-column re-asserts.
    @State private var compactColumnTask: Task<Void, Never>?
    /// Uncached notification tap currently resolving in the detail column so the
    /// user lands on the target route immediately without waiting for `sessions.list`.
    @State private var pendingNotificationRequest: NotificationOpenRequest?
    @State private var pendingLookupTicket: UInt64?
    @State private var pendingLookupError: String?
    @State private var missingNotificationKey: String?
    private let modeStore = SessionDetailModeStore.shared

    init(host: HostInfo, onPair: @escaping () -> Void) {
        self.host = host
        self.onPair = onPair
        let initialFeed = HostSessionFeed(host: host)
        // Peek only (NEVER consume!) in init(): SwiftUI invokes View.init() on
        // every parent re-render while discarding @State(initialValue:) for
        // already-mounted views. Consuming the ticket here would destroy warm-start
        // notification taps before resolvePendingNotification() runs.
        let hasPendingTap = PushRegistrar.shared.pendingRequest(for: host.hostID).map { !$0.sessionKey.hasPrefix("quotas:") } ?? false
        _feed = State(initialValue: initialFeed)
        _presentation = State(initialValue: ConversationPresentation())
        _selection = State(initialValue: nil)
        _preferredCompactColumn = State(initialValue: hasPendingTap ? .detail : .sidebar)
        _programmaticDetailUntil = State(initialValue: hasPendingTap ? ContinuousClock.now.advanced(by: .milliseconds(800)) : nil)
        _pendingNotificationRequest = State(initialValue: nil)
    }

    var body: some View {
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            SessionListView(
                host: host,
                feed: feed,
                split: SessionSplitContext(
                    selection: Binding(
                        get: { selection },
                        set: { select($0, focusComposer: false, driveCompactColumn: false) }
                    ),
                    open: { select($0, focusComposer: $1, driveCompactColumn: true, armBounceGuard: false) },
                    openCreated: { select($0, focusComposer: true, isCreated: true, driveCompactColumn: true, armBounceGuard: false) },
                    openMode: { select($0, focusComposer: false, initialMode: $1, driveCompactColumn: true, armBounceGuard: false) },
                    openSearchResult: { openSearchResult($0, target: $1) },
                    acknowledgeRead: { acknowledgeVisibleSessionIfNeeded(key: $0, forceHostSync: true) },
                    showSettings: { showSettings = true },
                    showPairing: onPair,
                    showQuotas: { showQuotas = true },
                    showCoco: {
                        guard appModel.hostCapabilities.cocoEnabled else { return }
                        showCoco = true
                    },
                    newSessionRequest: newSessionRequest,
                    notificationDismissNonce: notificationDismissNonce,
                    isCollapsed: horizontalSizeClass != .regular
                )
            )
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 420)
            .modifier(HorizontalBars())
        } detail: {
            NavigationStack { detail.modifier(HorizontalBars()) }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(terminals)
        .background {
            SessionSplitListObservers(
                listStore: feed.listStore,
                observesMetadataEpoch: pendingNotificationRequest != nil
                    || PushRegistrar.shared.pendingRequest(for: host.hostID) != nil,
                onBadgeChange: syncAppIconBadge,
                onMetadataEpochChange: {
                    Task { await resolvePendingNotification() }
                }
            )
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncAppIconBadge()
                Task { await resolvePendingNotification() }
            }
        }
        .onChange(of: appModel.clientIdentity) { _, _ in
            prepareSelectedConversation()
        }
        .onChange(of: appModel.connectedHostID) { _, _ in
            prepareSelectedConversation()
            Task { await resolvePendingNotification() }
        }
        .onChange(of: PushRegistrar.shared.pendingOpen.ticket) { _, _ in
            Task { await resolvePendingNotification() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .corralPendingNotificationOpen)) { _ in
            Task { await resolvePendingNotification() }
        }
        .onChange(of: preferredCompactColumn) { oldColumn, newColumn in
            NotificationTapTrace.log(
                "split.colChange old=\(oldColumn == .detail ? "detail" : "sidebar") new=\(newColumn == .detail ? "detail" : "sidebar") sel=\(selection?.key.prefix(16) ?? "nil")"
            )
            guard oldColumn == .detail, newColumn == .sidebar, horizontalSizeClass != .regular else { return }
            if let guardUntil = programmaticDetailUntil, ContinuousClock.now < guardUntil, selection != nil {
                NotificationTapTrace.log("split.colBounceReassert sel=\(selection?.key.prefix(16) ?? "nil")")
                preferredCompactColumn = .detail
                return
            }
            compactColumnTask?.cancel()
            compactColumnTask = nil
            programmaticDetailUntil = nil
            if pendingNotificationRequest != nil || missingNotificationKey != nil {
                clearPendingNotificationState(cancelPendingOpen: true)
            }
            if selection != nil {
                selection = nil
                presentation.dismiss()
            }
        }
        .onAppear {
            prepareSelectedConversation()
            if selection != nil {
                driveCompactColumnToDetail(for: selection?.key)
            }
            // Cold launch straight into a conversation keeps SessionListView offscreen
            // on compact widths, so kick host connection here if not already connected.
            if selection != nil, !appModel.isConnected(to: host) {
                Task { await appModel.connect(to: host) }
            }
            Task { await resolvePendingNotification() }
        }
        .onDisappear {
            compactColumnTask?.cancel()
            compactColumnTask = nil
            presentation.dismiss()
            terminals.reset()
            modeStore.discardEmptyEntries()
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectNotifications") {
                showSettings = true
            }
        }
        #endif
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                HostSettingsView(host: host)
                    .toolbar {
                        ToolbarItem(placement: .corralTrailing) {
                            if #available(iOS 26.0, *) {
                                Button(role: .close) { showSettings = false }
                                    .tint(.primary)
                            } else {
                                Button("action.done") { showSettings = false }
                                    .tint(.primary)
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showQuotas) {
            IOSQuotasSheet(host: host)
        }
        .fullScreenCover(isPresented: $showCoco) {
            IOSCocoView(
                host: host,
                onClose: { showCoco = false }
            )
        }
        .onChange(of: appModel.hostCapabilities.cocoEnabled, initial: true) { _, enabled in
            if !enabled && showCoco {
                showCoco = false
            }
        }
        .focusedSceneValue(\.corralShowQuotas, CorralCommandAction(id: "quotas-\(host.hostID)") { showQuotas = true })
    }

    private func syncAppIconBadge() {
        guard appModel.selectedHost?.hostID == host.hostID else { return }
        feed.loadCacheIfNeeded()
        PushRegistrar.shared.updateAppIconBadge(feed.listStore.appIconBadgeCount)
    }

    private func openSearchResult(_ route: SessionRoute, target: FulltextJumpTarget?) {
        searchLocateTask?.cancel()
        pendingScrollRequest = nil
        select(
            route,
            focusComposer: false,
            initialMode: target != nil ? .chat : nil,
            driveCompactColumn: true,
            armBounceGuard: false
        )
        guard let target else { return }
        let targetKey = route.key
        let client = appModel.client
        let loaded = presentation.store?.visibleMessages ?? []
        searchLocateTask = Task {
            let seq = await FulltextSearchLocator.locateMessageSeq(
                key: targetKey,
                target: target,
                client: client,
                loadedMessages: loaded
            )
            guard !Task.isCancelled, selection?.key == targetKey, let seq else { return }
            pendingScrollRequest = ChatScrollRequest(messageID: "message-\(seq)")
        }
    }

    private func select(
        _ route: SessionRoute?,
        focusComposer: Bool,
        isCreated: Bool = false,
        initialMode: SessionDetailMode? = nil,
        driveCompactColumn: Bool = true,
        armBounceGuard: Bool = true
    ) {
        if selection?.key != route?.key {
            searchLocateTask?.cancel()
            pendingScrollRequest = nil
        }
        if let pending = pendingNotificationRequest, route?.key != pending.sessionKey {
            clearPendingNotificationState(cancelPendingOpen: true)
        } else if let missing = missingNotificationKey, route?.key != missing {
            missingNotificationKey = nil
        }
        var resolvedMode: SessionDetailMode = .chat
        if let initialMode, let route {
            recordMode(initialMode, for: route.key)
            modeRequestCounter &+= 1
            requestedMode = SessionModeRequest(id: modeRequestCounter, mode: initialMode)
            resolvedMode = initialMode
        } else if let route, selection?.key != route.key {
            requestedMode = nil
            let canonicalKey = canonicalSessionKey(for: route.key)
            if isCreated {
                resolvedMode = modeStore.applyDefaultModeForCreatedSession(
                    sessionKey: canonicalKey,
                    hostID: host.hostID
                )
            } else {
                let session = feed.listStore.session(for: route.key)
                let runsElsewhere = (session?.live == true) && (session?.hosted == false)
                resolvedMode = modeStore.adoptDefaultModeIfUnset(
                    for: canonicalKey,
                    hostID: host.hostID,
                    runsElsewhere: runsElsewhere
                )
            }
        } else {
            if selection?.key != route?.key {
                requestedMode = nil
            }
            if let route {
                resolvedMode = rememberedMode(for: route.key)
            }
        }
        let terminalAvailable = ProductFeatures.terminalPaneEnabled
            && appModel.client?.hostCapabilities.terminalStream == true
        autoFocusKey = (focusComposer && !(resolvedMode == .terminal && terminalAvailable))
            ? route?.key
            : nil
        selection = route
        prepareSelectedConversation()
        if let targetKey = route?.key {
            if driveCompactColumn {
                if armBounceGuard {
                    driveCompactColumnToDetail(for: targetKey)
                } else {
                    compactColumnTask?.cancel()
                    compactColumnTask = nil
                    programmaticDetailUntil = nil
                    preferredCompactColumn = .detail
                }
            } else {
                compactColumnTask?.cancel()
                compactColumnTask = nil
                programmaticDetailUntil = nil
            }
            acknowledgeVisibleSessionIfNeeded(key: targetKey, forceHostSync: true)
        } else {
            compactColumnTask?.cancel()
            compactColumnTask = nil
            programmaticDetailUntil = nil
            if preferredCompactColumn != .sidebar {
                preferredCompactColumn = .sidebar
            }
        }
    }

    private func driveCompactColumnToDetail(for targetKey: String?) {
        guard let targetKey else { return }
        compactColumnTask?.cancel()
        programmaticDetailUntil = ContinuousClock.now.advanced(by: .milliseconds(800))
        preferredCompactColumn = .detail
        compactColumnTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, selection?.key == targetKey else { return }
            if preferredCompactColumn != .detail {
                preferredCompactColumn = .detail
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, selection?.key == targetKey else { return }
            if preferredCompactColumn != .detail {
                NotificationTapTrace.log("split.delayedReassert sel=\(targetKey.prefix(16))")
                preferredCompactColumn = .detail
            }
        }
    }

    private func recoverCompactEmptyDetail() {
        guard horizontalSizeClass != .regular else { return }
        compactColumnTask?.cancel()
        compactColumnTask = nil
        programmaticDetailUntil = nil
        if selection != nil {
            selection = nil
            presentation.dismiss()
        }
        if preferredCompactColumn != .sidebar {
            preferredCompactColumn = .sidebar
        }
    }

    // MARK: - Notification deep-link routing

    /// Always-mounted session leg for notification taps. Routes immediately even
    /// while another conversation or modal sheet is open: cached sessions switch
    /// without waiting for the network; uncached sessions navigate into an
    /// in-place loading detail backed by a direct `session.get` upon connect.
    private func resolvePendingNotification() async {
        let registrar = PushRegistrar.shared
        guard let request = registrar.pendingRequest(for: host.hostID) else {
            if pendingNotificationRequest != nil {
                pendingNotificationRequest = nil
                pendingLookupTicket = nil
                pendingLookupError = nil
            }
            return
        }
        if request.sessionKey.hasPrefix("quotas:") {
            if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                if showSettings { showSettings = false }
                if showCoco { showCoco = false }
                notificationDismissNonce &+= 1
                showQuotas = true
            }
            return
        }
        if CocoSessionIsolation.isIsolated(key: request.sessionKey) || request.sessionKey.hasPrefix("coco:") {
            if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                guard appModel.hostCapabilities.cocoEnabled else { return }
                if showSettings { showSettings = false }
                if showQuotas { showQuotas = false }
                notificationDismissNonce &+= 1
                showCoco = true
            }
            return
        }
        let ticket = registrar.pendingOpen.ticket
        // Dismiss any presented modals/sheets so the target conversation is immediately visible.
        if showSettings { showSettings = false }
        if showQuotas { showQuotas = false }
        if showCoco { showCoco = false }
        notificationDismissNonce &+= 1
        feed.loadCacheIfNeeded()

        if missingNotificationKey != nil, missingNotificationKey != request.sessionKey {
            missingNotificationKey = nil
        }

        let cachedMatch = feed.listStore.session(matchingRef: request.sessionKey)
        switch NotificationReply.resolveTap(found: cachedMatch != nil) {
        case .push:
            let resolvedKey = cachedMatch?.key ?? request.sessionKey
            NotificationTapTrace.log("split.resolve.push ticket=\(ticket) key=\(resolvedKey.prefix(16))")
            clearPendingNotificationState(cancelPendingOpen: false)
            if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                if let preferredView = request.preferredView {
                    let mode: SessionDetailMode = preferredView == .terminal ? .terminal : .chat
                    SessionDetailModeStore.shared.setMode(mode, for: resolvedKey, hostID: host.hostID)
                }
                select(SessionRoute(key: resolvedKey), focusComposer: false)
                appModel.client?.refreshAfterNotification(hostID: host.hostID, sessionKey: resolvedKey)
            }
        case .wait:
            NotificationTapTrace.log(
                "split.resolve.wait ticket=\(ticket) key=\(request.sessionKey.prefix(16)) connected=\(appModel.isConnected(to: host))"
            )
            pendingNotificationRequest = request
            if selection?.key != request.sessionKey {
                selection = SessionRoute(key: request.sessionKey)
                presentation.dismiss()
            }
            driveCompactColumnToDetail(for: request.sessionKey)
            if !appModel.isConnected(to: host) {
                Task { await appModel.connect(to: host) }
                return
            }
            await lookupPendingNotificationSession(request: request, ticket: ticket)
        case .unavailable:
            break
        }
    }

    /// Direct `session.get` lookup for an uncached notification target. Runs as
    /// soon as the host connects (never blocked by `sessions.list`). One lookup
    /// per ticket; every await rechecks host, client, and ticket ownership.
    private func lookupPendingNotificationSession(request: NotificationOpenRequest, ticket: UInt64) async {
        let registrar = PushRegistrar.shared
        guard NotificationReply.shouldStartLookup(ticket: ticket, inflightTicket: pendingLookupTicket) else { return }
        guard appModel.connectedHostID == host.hostID, let client = appModel.client else { return }
        pendingLookupTicket = ticket
        pendingLookupError = nil
        do {
            let summary = try await client.call(
                WireProtocol.mSessionGet,
                params: ["key": request.sessionKey],
                as: SessionSummary.self
            )
            guard !Task.isCancelled,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID,
                  registrar.pendingSessionKey(for: host.hostID) == request.sessionKey,
                  registrar.pendingOpen.ticket == ticket else {
                if pendingLookupTicket == ticket { pendingLookupTicket = nil }
                return
            }
            guard feed.listStore.isRuntimeVisible(summary) else {
                if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                    pendingLookupTicket = nil
                    pendingNotificationRequest = nil
                    pendingLookupError = nil
                    missingNotificationKey = request.sessionKey
                } else if pendingLookupTicket == ticket {
                    pendingLookupTicket = nil
                }
                return
            }
            if summary.key != request.sessionKey && !CorralID.matches(summary, query: request.sessionKey) {
                feed.listStore.migrateSession(from: request.sessionKey, to: summary.key)
                SessionDetailModeStore.shared.promote(oldKey: request.sessionKey, to: summary.key, hostID: host.hostID)
                terminals.migrate(from: request.sessionKey, to: summary.key)
            }
            feed.listStore.patchSession(summary)
            feed.listStore.rememberOpened(summary)
            clearPendingNotificationState(cancelPendingOpen: false)
            if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                if let preferredView = request.preferredView {
                    let mode: SessionDetailMode = preferredView == .terminal ? .terminal : .chat
                    SessionDetailModeStore.shared.setMode(mode, for: summary.key, hostID: host.hostID)
                }
                select(SessionRoute(key: summary.key), focusComposer: false)
            }
        } catch {
            if pendingLookupTicket == ticket { pendingLookupTicket = nil }
            guard !Task.isCancelled,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID,
                  registrar.pendingSessionKey(for: host.hostID) == request.sessionKey,
                  registrar.pendingOpen.ticket == ticket else { return }
            switch NotificationReply.classifyLookupError(error) {
            case .unavailable:
                if registrar.consumePendingOpen(hostID: host.hostID, sessionKey: request.sessionKey) {
                    pendingNotificationRequest = nil
                    pendingLookupError = nil
                    missingNotificationKey = request.sessionKey
                }
            case .wait:
                pendingLookupError = HostSessionFeed.remoteErrorMessage(error)
            case .push:
                break
            }
        }
    }

    private func retryPendingNotification() async {
        pendingLookupError = nil
        pendingLookupTicket = nil
        if !appModel.isConnected(to: host) {
            await appModel.connect(to: host)
        }
        guard !Task.isCancelled else { return }
        await resolvePendingNotification()
    }

    private func clearPendingNotificationState(cancelPendingOpen: Bool) {
        pendingNotificationRequest = nil
        pendingLookupTicket = nil
        pendingLookupError = nil
        missingNotificationKey = nil
        if cancelPendingOpen {
            PushRegistrar.shared.clearPendingOpen(hostID: host.hostID)
        }
    }

    private var pendingDetailErrorText: String? {
        if let pendingLookupError { return pendingLookupError }
        if case let .failed(message) = appModel.connectionState { return message }
        return nil
    }

    private func canonicalSessionKey(for key: String) -> String {
        feed.listStore.resolvedKey(key)
    }

    private func rememberedMode(for sessionKey: String) -> SessionDetailMode {
        modeStore.effectiveMode(for: canonicalSessionKey(for: sessionKey), hostID: host.hostID)
    }

    private func recordMode(_ mode: SessionDetailMode, for sessionKey: String) {
        modeStore.setMode(mode, for: canonicalSessionKey(for: sessionKey), hostID: host.hostID)
    }

    private func prepareSelectedConversation() {
        guard let route = selection,
              let session = feed.listStore.session(for: route.key) else {
            presentation.dismiss()
            return
        }
        let store = presentation.present(
            sessionKey: session.key, hostID: host.hostID, client: appModel.client,
            live: session.live, attention: session.attention
        )
        let listStore = feed.listStore
        store.bindMetadataStore(listStore)
    }

    private var isDetailVisible: Bool {
        SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: selection != nil,
            isRegularWidth: horizontalSizeClass == .regular,
            isCompactDetailColumn: preferredCompactColumn == .detail,
            isSceneActive: scenePhase == .active,
            isCoveredByModal: showSettings || showQuotas || showCoco
        )
    }

    private struct VisibleDetailReadTrigger: Equatable {
        let sessionKey: String
        let isVisible: Bool
        let isUnread: Bool
        let mtime: Double
        let storeID: ObjectIdentifier
        let isConnected: Bool
    }

    private func acknowledgeVisibleSessionIfNeeded(
        key: String? = nil,
        forceHostSync: Bool = false
    ) {
        guard isDetailVisible else { return }
        let targetKey = key ?? selection?.key
        guard let targetKey else { return }
        let canonicalKey = canonicalSessionKey(for: targetKey)
        let clearedLocally = feed.listStore.markReadLocally(key: canonicalKey)
        guard clearedLocally || forceHostSync else { return }
        if let store = presentation.store,
           canonicalSessionKey(for: store.sessionKey) == canonicalKey {
            Task { await store.markRead() }
        } else if let client = appModel.client, client.state == .ready {
            Task { _ = try? await client.call(WireProtocol.mSessionMarkRead, params: ["key": canonicalKey]) }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let route = selection, let session = feed.listStore.observedSession(for: route.key),
           let store = presentation.store {
            let detailUnread = SessionPresentation.hasUnread(for: session)
            let readTrigger = VisibleDetailReadTrigger(
                sessionKey: session.key,
                isVisible: isDetailVisible,
                isUnread: detailUnread,
                mtime: session.mtime,
                storeID: ObjectIdentifier(store),
                isConnected: appModel.isConnected(to: host)
            )
            SessionDetailView(
                session: session,
                autoFocusComposer: autoFocusKey == route.key,
                initialMode: rememberedMode(for: session.key),
                modeRequest: requestedMode,
                onModeChange: { mode in
                    requestedMode = nil
                    recordMode(mode, for: session.key)
                },
                metadataStore: feed.listStore,
                injectedStore: store,
                scrollRequest: selection?.key == session.key ? pendingScrollRequest : nil,
                onDidCreateSession: { created in
                    feed.listStore.patchSession(created)
                    feed.listStore.rememberOpened(created)
                    select(SessionRoute(key: created.key), focusComposer: true, isCreated: true)
                },
                onPin: { Task { try? await feed.togglePin(session) } },
                onStop: { _ = try await feed.stop(session) },
                onDelete: { target in
                    Task {
                        do {
                            let canonicalKey = canonicalSessionKey(for: target.key)
                            try await feed.delete(target)
                            terminals.close(target.key)
                            if canonicalKey != target.key {
                                terminals.close(canonicalKey)
                            }
                            if selection?.key == target.key {
                                compactColumnTask?.cancel()
                                compactColumnTask = nil
                                programmaticDetailUntil = nil
                                selection = nil
                                preferredCompactColumn = .sidebar
                                presentation.dismiss()
                            }
                        } catch {
                            // Error is surfaced by feed.loadError.
                        }
                    }
                }
            )
            // A replaced client owns a different store even for the same key.
            // Rebuild the detail's local @State binding, not the selected route.
            .id(ObjectIdentifier(store))
            .onAppear {
                feed.listStore.revealSession(session)
                acknowledgeVisibleSessionIfNeeded(key: session.key, forceHostSync: true)
            }
            .onChange(of: readTrigger, initial: true) { oldValue, newValue in
                guard newValue.isVisible else { return }
                if newValue.isUnread {
                    acknowledgeVisibleSessionIfNeeded(key: newValue.sessionKey, forceHostSync: true)
                } else if newValue.isConnected && !oldValue.isConnected {
                    Task { await store.flushPendingMarkRead() }
                }
            }
        } else if let route = selection, feed.listStore.observedSession(for: route.key) != nil {
            // Defensive recovery if presentation.store was dismissed mid-transition
            // while a valid session is still selected.
            Palette.pageCanvas
                .ignoresSafeArea()
                .onAppear { prepareSelectedConversation() }
        } else if let route = selection, missingNotificationKey == route.key {
            ContentUnavailableView {
                Label("sessions.notification_missing.title", systemImage: "bell.slash")
            } actions: {
                Button("action.dismiss") {
                    compactColumnTask?.cancel()
                    compactColumnTask = nil
                    programmaticDetailUntil = nil
                    missingNotificationKey = nil
                    selection = nil
                    preferredCompactColumn = .sidebar
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .foregroundStyle(Palette.onAccent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.pageCanvas)
            .navigationBarTitleDisplayMode(.inline)
        } else if let route = selection,
                  let pending = pendingNotificationRequest,
                  pending.sessionKey == route.key {
            Group {
                if let errorText = pendingDetailErrorText {
                    ContentUnavailableView {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("action.retry") {
                            Task { await retryPendingNotification() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.accent)
                        .foregroundStyle(Palette.onAccent)
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.pageCanvas)
            .navigationTitle(pending.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
        } else if horizontalSizeClass == .regular {
            Group {
                if !appModel.isConnected(to: host) {
                    if let issue = appModel.currentConnectionIssue(
                        for: host,
                        isLocalHost: false,
                        feedLoadError: feed.loadError,
                        feedIsLoading: feed.isLoading
                    ) {
                        ContentUnavailableView {
                            Label(
                                issue.kind == .pairingRequired
                                    ? String(format: String(localized: "connection.recovery.pairing.title"), host.displayName)
                                    : (issue.kind == .keychainBlocked
                                        ? String(localized: "connection.recovery.keychain.title")
                                        : String(format: String(localized: "connection.recovery.unreachable.title"), host.displayName)),
                                systemImage: issue.kind == .pairingRequired
                                    ? "link.badge.plus"
                                    : (issue.kind == .keychainBlocked ? "key.horizontal" : "wifi.exclamationmark")
                            )
                        } description: {
                            Text(
                                issue.kind == .pairingRequired
                                    ? "connection.recovery.pairing.remote_desc"
                                    : (issue.kind == .keychainBlocked
                                        ? "connection.recovery.keychain.remote_desc"
                                        : "connection.recovery.unreachable.desc")
                            )
                        } actions: {
                            if issue.kind == .pairingRequired {
                                Button("connection.recovery.action.pair_again", action: onPair)
                                    .buttonStyle(.borderedProminent)
                                    .tint(Palette.accent)
                                    .foregroundStyle(Palette.onAccent)
                            } else {
                                Button("connection.recovery.action.try_again") {
                                    Task { await feed.reconnect() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Palette.accent)
                                .foregroundStyle(Palette.onAccent)
                            }
                        }
                    } else {
                        ProgressView()
                    }
                } else {
                    ContentUnavailableView {
                        Label("mac.detail.empty.title", systemImage: "bubble.left.and.bubble.right")
                    } actions: {
                        Button("sessions.new") { newSessionRequest += 1 }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                            .foregroundStyle(Palette.onAccent)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.pageCanvas)
        } else {
            // The route can outlive its list record after a host-side removal.
            // Delay just long enough for a concurrent navigation or list update.
            let missingRouteKey = selection?.key
            Palette.pageCanvas
                .ignoresSafeArea()
                .toolbar(.hidden, for: .navigationBar)
                .task(id: missingRouteKey) {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, selection?.key == missingRouteKey else { return }
                    if let key = missingRouteKey {
                        guard feed.listStore.session(for: key) == nil,
                              pendingNotificationRequest?.sessionKey != key,
                              missingNotificationKey != key,
                              PushRegistrar.shared.pendingRequest(for: host.hostID)?.sessionKey != key else { return }
                    }
                    recoverCompactEmptyDetail()
                }
        }
    }
}

/// Every screen keeps horizontal bars (owner reports 2026-11-01). On the iPhone
/// Duo outer display the iOS 27.1 vertical bar spans the status column, so the
/// conversation's composer was short and Send sat out of a right thumb's
/// reach. Opting out on the conversation alone made a push from the list (rail)
/// animate through a broken state: "⋯" parked under the composer and no Back.
/// One axis everywhere also keeps controls in one place across screens.
/// Apple's documented opt-out case covers bottom-heavy screens.
private struct HorizontalBars: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.toolbarVerticalBehavior(.disabled)
        } else {
            content
        }
    }
}

/// The session list title, as on the Mac sidebar's machine switcher: the
/// current machine and its connection route, opening every paired machine
/// (check mark on the current one) and pairing.
struct SessionMachineSwitcher: View {
    @Environment(AppModel.self) private var appModel
    let host: HostInfo
    let onPair: () -> Void

    var body: some View {
        Menu {
            ForEach(appModel.hosts) { candidate in
                Button {
                    appModel.selectHost(candidate)
                } label: {
                    if candidate.hostID == host.hostID {
                        Label(candidate.displayName, systemImage: "checkmark")
                    } else {
                        Text(verbatim: candidate.displayName)
                    }
                }
            }
            Divider()
            Button(action: onPair) {
                Label("mac.pair_machine", systemImage: "qrcode.viewfinder")
            }
        } label: {
            SessionPrincipalHeader(
                deviceName: host.displayName,
                state: appModel.connectionState,
                transport: appModel.activeTransport
            )
        }
        .accessibilityLabel(Text("mac.machine_switcher"))
    }
}

/// Menu bar and hardware-keyboard commands (iPadOS menu bar, ⌘-hold overlay).
/// Shortcuts match the Mac where the action exists; each command dims when
/// the focused scene offers no action, and every action stays reachable by touch.
struct CorralIOSCommands: Commands {
    @FocusedValue(\.corralNewSession) private var newSession
    @FocusedValue(\.corralPairMachine) private var pairMachine
    @FocusedValue(\.corralSearchSessions) private var searchSessions
    @FocusedValue(\.corralToggleSessionMode) private var toggleSessionMode
    @FocusedValue(\.corralFocusedSessionMode) private var focusedSessionMode
    @FocusedValue(\.corralShowQuotas) private var showQuotas
    @FocusedValue(\.corralToggleVoiceInput) private var toggleVoiceInput

    private var toggleViewTitle: LocalizedStringKey {
        switch focusedSessionMode {
        case .chat: "mac.pane.switch_to_terminal"
        case .terminal: "mac.pane.switch_to_chat"
        case nil: "mac.pane.toggle_view"
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("sessions.new") { newSession?() }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(newSession == nil)
            Button("mac.pair_machine") { pairMachine?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(pairMachine == nil)
        }
        // The system Find group is removed at launch (CorralAppDelegate) so
        // ⌘F and ⌘E belong to these commands, as on the Mac.
        CommandGroup(after: .textEditing) {
            Button("sessions.search") { searchSessions?() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(searchSessions == nil)
        }
        CommandMenu("mac.menu.session") {
            Button(toggleViewTitle) { toggleSessionMode?() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(toggleSessionMode == nil)
            if VoiceInputPluginRegistry.shared.isEnabled {
                Button("voice.input.toggle") { toggleVoiceInput?() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(toggleVoiceInput == nil)
            }
            Divider()
            Button("quotas.title") { showQuotas?() }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(showQuotas == nil)
        }
        SidebarCommands()
    }
}

/// A menu command's action published by the focused scene. Equality is the
/// publisher's identity, not the closure, so routine view updates do not
/// invalidate the menu bar; the closure only writes the publisher's own state.
struct CorralCommandAction: Equatable {
    let id: String
    let perform: () -> Void

    func callAsFunction() { perform() }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Isolates whole-list observation (`appIconBadgeCount`, and `metadataEpoch` only
/// while a pending notification tap is resolving) from `SessionSplitView` so
/// unrelated sidebar watch updates never invalidate the split shell or open chat.
private struct SessionSplitListObservers: View {
    let listStore: SessionListStore
    let observesMetadataEpoch: Bool
    let onBadgeChange: () -> Void
    let onMetadataEpochChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: listStore.appIconBadgeCount, initial: true) { _, _ in
                onBadgeChange()
            }
            .background {
                if observesMetadataEpoch {
                    MetadataEpochObserver(
                        listStore: listStore,
                        onChange: onMetadataEpochChange
                    )
                }
            }
    }

    private struct MetadataEpochObserver: View {
        let listStore: SessionListStore
        let onChange: () -> Void

        var body: some View {
            Color.clear
                .onChange(of: listStore.metadataEpoch) { _, _ in
                    onChange()
                }
        }
    }
}

extension FocusedValues {
    @Entry var corralToggleVoiceInput: CorralCommandAction?
    @Entry var corralNewSession: CorralCommandAction?
    @Entry var corralPairMachine: CorralCommandAction?
    @Entry var corralSearchSessions: CorralCommandAction?
    @Entry var corralToggleSessionMode: CorralCommandAction?
    @Entry var corralFocusedSessionMode: SessionDetailMode?
    @Entry var corralShowQuotas: CorralCommandAction?
}
#endif
