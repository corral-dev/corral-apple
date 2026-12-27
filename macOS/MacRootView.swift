import AppKit
import SwiftUI

/// Main window, modelled on the desktop TUI: session sidebar on the left, the
/// split workspace (up to four panes, a TUI session group) on the right. With no paired machine it is the pairing page.
struct MacRootView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(MacInterfaceZoom.self) private var zoom
    #if DEBUG
    @State private var inspectedNewSession = false
    #endif

    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands
    @Environment(MacSettingsState.self) private var settingsState

    @State private var notifications = MacNotifications.shared
    let workspace: MacWorkspace
    @State private var feed: HostSessionFeed?
    @State private var feedConnectionEpoch = 0
    @State private var feedClientIdentity: ObjectIdentifier?
    /// A session created here opens with the composer focused (new-session rule).
    @State private var autoFocusKey: String?
    @State private var showNewSession = false
    @State private var showPairing = false
    @State private var showPairDevice = false
    @State private var showSearch = false
    @State private var showQuotas = false
    @State private var showPersonal = false
    @State private var pairingError: String?
    @State private var deepLinkError: String?
    @State private var terminalVoiceActive = false
    @State private var terminalVoiceSnapshot = VoiceInputSnapshot()
    @State private var terminalVoiceTargetKey: String?
    @State private var showVoiceSetupSheet = false
    /// Non-observed bridge to the isolated `@SceneStorage` owner so persisting
    /// panes after a session switch never re-evaluates `NavigationSplitView`.
    @State private var panesPersistence = ScenePanesBridge()
    /// A manual sidebar choice survives relaunches. Automatic collapse is kept
    /// separately so a narrow relaunch stays collapsed without turning into a
    /// manual hide that would never reopen.
    @SceneStorage("corral.mac.sidebarHidden") private var sidebarHidden = false
    @SceneStorage("corral.mac.sidebarAutoCollapsed") private var sidebarAutoCollapsed = false
    @State private var sidebarFitGeometry = SidebarFitGeometry()
    /// The host runs project shells and this pairing may use them (terminal panes).
    @State private var shellSupported = false
    @State private var restoringHostID: String?
    @Environment(\.openWindow) private var openWindow

    init(
        workspace: MacWorkspace = MacWorkspace(),
        initialHost: HostInfo? = nil,
        initialCapabilities: HostCapabilities = .empty
    ) {
        self.workspace = workspace
        let initialHostID = initialHost?.hostID
        let initialFeed = initialHostID.flatMap { MacNotifications.shared.existingFeed(for: $0) }
        _feed = State(initialValue: initialFeed)
        _restoringHostID = State(initialValue: initialHostID)
        _shellSupported = State(initialValue: initialCapabilities.projectShell)
    }

    var body: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectWelcome") {
                MacPairingView(
                    localSetup: MacLocalHostSetup(
                        inspectionState: .ready(corral: URL(fileURLWithPath: "/usr/local/bin/corral"))
                    )
                )
                .modifier(MacZoomContent())
            } else if appModel.hosts.isEmpty {
                pairingSurface
            } else {
                splitView
            }
            #else
            if appModel.hosts.isEmpty {
                pairingSurface
            } else {
                splitView
            }
            #endif
        }
        .overlay(alignment: .bottom) {
            if !showPersonal {
                MacTransientFeedbackOverlay()
            }
        }
        .environment(workspace)
        .environment(feed)
        .onChange(of: showPersonal, initial: true) { _, visible in
            commands.isCocoPresented = visible
        }
        .onChange(of: appModel.hostCapabilities.cocoEnabled, initial: true) { _, enabled in
            commands.isCocoEnabled = enabled
            if !enabled && showPersonal {
                setPersonal(false)
            }
        }
        .onChange(of: commands.toggleVoiceInputRequest) { _, _ in toggleVoiceInput() }
        .task(id: VoiceInputPluginRegistry.shared.isEnabled) {
            if VoiceInputPluginRegistry.shared.isEnabled {
                VoiceInputPluginRegistry.shared.plugin.warmUp()
            } else {
                VoiceInputPluginRegistry.shared.plugin.releaseStandby()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if VoiceInputPluginRegistry.shared.isEnabled {
                VoiceInputPluginRegistry.shared.plugin.warmUp()
            }
        }
        .onChange(of: notifications.openCocoRequest) { _, _ in
            guard appModel.hostCapabilities.cocoEnabled else { return }
            setPersonal(true)
        }
        .onChange(of: interfaceScale, initial: true) { _, scale in workspace.interfaceScale = scale }
        .sheet(isPresented: $showPairing) {
            MacPairingView(isSheet: true)
                .modifier(MacZoomContent())
                .interfaceFrame(width: 480)
        }
        .sheet(isPresented: $showPairDevice) {
            MacPairDeviceSheet()
                .modifier(MacZoomContent())
        }
        .sheet(isPresented: $showVoiceSetupSheet) {
            AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
                .modifier(MacZoomContent())
        }
        .onOpenURL { url in
            Task { await handleOpenURL(url) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .corralOpenURL)) { note in
            guard let url = note.object as? URL else { return }
            Task { await handleOpenURL(url) }
        }
        .environment(\.openURL, OpenURLAction { url in
            if CorralDeepLink.isCorralURL(url) {
                Task { await handleOpenURL(url) }
                return .handled
            }
            return .systemAction
        })
        .alert(
            "deeplink.error.title",
            isPresented: Binding(get: { !showPersonal && deepLinkError != nil }, set: { if !$0 { deepLinkError = nil } })
        ) {
            Button("action.ok", role: .cancel) { deepLinkError = nil }
        } message: {
            Text(verbatim: deepLinkError ?? "")
        }
        .alert(
            "pairing.failed.title",
            isPresented: Binding(get: { !showPersonal && pairingError != nil }, set: { if !$0 { pairingError = nil } })
        ) {
            Button("action.ok", role: .cancel) { pairingError = nil }
        } message: {
            Text(verbatim: pairingError ?? "")
        }
        // Presentation bindings are written back with `false` whenever the root
        // re-renders; clearing an already-empty observable value still
        // notifies, which cost every session switch an extra update pass.
        .alert(
            "mac.action.failed",
            isPresented: Binding(get: { !showPersonal && workspace.actionError != nil }, set: { if !$0, workspace.actionError != nil { workspace.actionError = nil } })
        ) {
            Button("action.ok", role: .cancel) { workspace.actionError = nil }
        } message: {
            Text(verbatim: workspace.actionError ?? "")
        }
        .alert("settings.notifications", isPresented: Binding(
            get: { !showPersonal && notifications.failure != nil }, set: { if !$0, notifications.failure != nil { notifications.failure = nil } }
        )) {
            Button("action.ok", role: .cancel) { notifications.failure = nil }
        } message: { Text(verbatim: notifications.failure ?? "") }
        .task(id: notifications.pendingOpen.ticket) {
            if let feed { await notifications.resolvePending(feed: feed, workspace: workspace) }
        }
        .onChange(of: appModel.connectedHostID) { _, _ in
            if let feed, notifications.pendingOpen.request?.hostID == feed.host.hostID {
                Task { await notifications.resolvePending(feed: feed, workspace: workspace) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .corralPendingNotificationOpen)) { _ in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                workspace.navigation.host.inspectionEvents.append("notification open")
            }
            #endif
            openWindow(id: "main")
            showNewSession = false
            showPairing = false
            showPairDevice = false
            showSearch = false
            showQuotas = false
            NSApp.activate(ignoringOtherApps: true)
        }
        .onChange(of: commands.showPersonalRequest) { _, _ in
            guard appModel.hostCapabilities.cocoEnabled else { return }
            setPersonal(!showPersonal)
        }
        .onChange(of: commands.pairRequest) { _, _ in
            guard !showPersonal else { return }
            showPairing = true
        }
        .onChange(of: commands.pairDeviceRequest) { _, _ in
            guard !showPersonal else { return }
            showPairDevice = true
        }
        .onChange(of: commands.openSettingsRequest) { _, _ in
            guard !showPersonal else { return }
            if let requested = commands.requestedSettingsPane {
                settingsState.pane = requested
                commands.requestedSettingsPane = nil
            }
            openWindow(id: "settings")
        }
        .onAppear {
            appModel.refreshHosts()
            workspace.attach(appModel: appModel)
        }
        #if DEBUG
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            if let sizeIdx = arguments.firstIndex(of: "-CorralInspectWindowSize"),
               sizeIdx + 1 < arguments.count {
                let parts = arguments[sizeIdx + 1].split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    for _ in 0..<20 {
                        if let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) {
                            let size = NSSize(width: max(parts[0], window.minSize.width), height: max(parts[1], window.minSize.height))
                            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            }
            if arguments.contains("-CorralInspectSettings") {
                if let idx = arguments.firstIndex(of: "-CorralInspectSettingsPane"),
                   idx + 1 < arguments.count,
                   let requested = MacSettingsPane(rawValue: arguments[idx + 1]) {
                    settingsState.pane = requested
                }
                openWindow(id: "settings")
                // App rendering of the opened Settings pane, not a desktop screenshot.
                if let path = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SETTINGS_IMAGE"] {
                    try? await Task.sleep(for: .seconds(2.5))
                    let targetWindow = settingsState.window
                        ?? NSApp.windows.first(where: { $0.isVisible && $0.frame.width < 900 && $0.contentView != nil })
                    if let view = targetWindow?.contentView,
                       let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                }
            }
            if arguments.contains("-CorralInspectPairing") { showPairing = true }
            if arguments.contains("-CorralInspectAccountPane") && AccountPluginRegistry.shared.isAvailable {
                settingsState.pane = .account
                openWindow(id: "settings")
            }
            if arguments.contains("-CorralInspectPluginsPane") {
                settingsState.pane = .plugins
                openWindow(id: "settings")
            }
            if arguments.contains("-CorralInspectMacPaywall") && AccountPluginRegistry.shared.isAvailable {
                showVoiceSetupSheet = true
            }
            if arguments.contains("-CorralInspectStopFeedback") {
                let done = arguments.contains("-CorralInspectStopFeedbackDone")
                workspace.setInspectionTransientFeedback(done ? .stopped("inspect") : .stopping("inspect"))
            }
            Task {
                await MacSearchNavigationInspection.runIfRequested(workspace: workspace, model: appModel,
                    presentSearch: {
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                            workspace.navigation.host.inspectionEvents.append("search presented")
                        }
                        #endif
                        showSearch = true
                    }, dismissSearch: {
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                            workspace.navigation.host.inspectionEvents.append("search dismissed")
                        }
                        #endif
                        showSearch = false
                    })
            }
            Task {
                await MacTitleMenuInspection.run(appModel: appModel, workspace: workspace) {
                    workspace.focusedKey.flatMap { feed?.listStore.session(for: $0) }
                }
            }
            // Isolated capture hosts (scripts/readme-captures) pair without the pointer.
            if let raw = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PAIR_URL"], let url = URL(string: raw) {
                await pair(url: url, deviceName: "Corral README Capture")
            }
            if arguments.contains("-CorralInspectQuotas") {
                for _ in 0..<40 where !subswapPluginAvailable {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if subswapPluginAvailable {
                    showQuotas = true
                }
            }
        }
        #endif
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            if let feed {
                MacSidebar(
                    feed: feed,
                    isCocoSelected: showPersonal,
                    onSelectCoco: { setPersonal(true) },
                    onSelectCodingSession: {
                        if showPersonal { setPersonal(false) }
                    },
                    onNewSession: startNewSession,
                    onPair: { showPairing = true }
                )
                .onGeometryChange(for: CGFloat.self) { ($0.size.width / 8).rounded() * 8 } action: { width in
                    guard width > 0 else { return }
                    let firstMeasurement = sidebarFitGeometry.sidebarWidth == 0
                    sidebarFitGeometry.sidebarWidth = width
                    // The first real width is more accurate than the ideal
                    // fallback; re-apply the fit rule once it is known.
                    if firstMeasurement { reevaluateSidebarFit() }
                }
                .navigationSplitViewColumnWidth(min: 260 * interfaceScale, ideal: 310 * interfaceScale, max: 440 * interfaceScale)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationSplitViewColumnWidth(min: 260 * interfaceScale, ideal: 310 * interfaceScale, max: 440 * interfaceScale)
            }
        } detail: {
            // Fill the detail column directly. The previous GeometryReader
            // measured the column and then pinned the child to that exact size,
            // forcing a second layout pass over every pane (and every chat row)
            // on each window-resize step. The column already sizes this content.
            detail
                .modifier(MacZoomContent())
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(
                    min: CGFloat(paneCount) * MacSplitArea.paneMinimum,
                    ideal: 760
                )
                // The app name leads the window bar (owner decision 2026-10-18);
                // each pane, single or split, titles its session in its header.
                .navigationTitle(Text(verbatim: "Corral"))
                .toolbar { detailToolbar }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacMouseNavigation { step in
            Task { await workspace.navigateHistory(by: step) }
        })
        .background(MacWindowWidthReader { width in
            sidebarFitGeometry.windowWidth = width
            updateSidebarAutomation(width: width)
        })
        .onChange(of: paneCount) { _, _ in reevaluateSidebarFit() }
        .onChange(of: interfaceScale) { _, _ in reevaluateSidebarFit() }
        .task(id: FeedConnectionKey(hostID: appModel.selectedHost?.hostID, epoch: feedConnectionEpoch)) {
            await runFeed(for: appModel.selectedHost)
        }
        .onChange(of: appModel.connectionState) { _, state in
            if state == .connected {
                if let previous = feedClientIdentity, previous != appModel.clientIdentity {
                    feedClientIdentity = nil
                    feedConnectionEpoch += 1
                } else {
                    workspace.startLayoutWatch()
                }
            }
        }
        .background {
            MacRootWorkspaceSync(
                feed: feed,
                canCreateSession: canCreateSession,
                canUseTerminal: canUseTerminal,
                canShowQuotas: subswapPluginAvailable,
                restoringHostID: restoringHostID,
                autoFocusKey: $autoFocusKey,
                panesPersistence: panesPersistence
            )
        }
        #if DEBUG
        .onChange(of: canCreateSession, initial: true) { _, ready in
            if ready, !inspectedNewSession,
               ProcessInfo.processInfo.arguments.contains("-CorralInspectNewSession") {
                inspectedNewSession = true
                startNewSession()
            }
        }
        #endif
        .onChange(of: commands.newSessionRequest) { _, _ in startNewSession() }
        .onChange(of: commands.searchRequest) { _, _ in showSearch = true }
        .onChange(of: commands.openInSplitRequest) { _, _ in openSelectionInSplit() }
        .onChange(of: commands.backRequest) { _, _ in Task { await workspace.navigateHistory(by: -1) } }
        .onChange(of: commands.forwardRequest) { _, _ in Task { await workspace.navigateHistory(by: 1) } }
        .onChange(of: commands.closePaneRequest) { _, _ in
            if let key = workspace.focusedKey { workspace.requestClose(key) }
        }
        .confirmationDialog(
            "terminal.panel.close_running.title",
            isPresented: Binding(
                get: { workspace.pendingTerminalClose != nil },
                set: { if !$0, workspace.pendingTerminalClose != nil { workspace.pendingTerminalClose = nil } }
            ),
            presenting: workspace.pendingTerminalClose
        ) { shell in
            Button("terminal.panel.close_running.confirm", role: .destructive) { workspace.endTerminal(shell.key) }
            Button("action.cancel", role: .cancel) { workspace.pendingTerminalClose = nil }
        } message: { shell in
            Text("terminal.panel.close_running.message \(shell.command)")
        }
        .onChange(of: commands.toggleViewRequest) { _, _ in workspace.toggleModeOfFocusedPane() }
        .onChange(of: commands.toggleTerminalRequest) { _, _ in openTerminal() }
        .onChange(of: commands.newTerminalTabRequest) { _, _ in
            guard canUseTerminal else { return }
            Task { await workspace.newTerminal(project: focusedProject) }
        }
        .onChange(of: commands.showQuotasRequest) { _, _ in
            guard subswapPluginAvailable else { return }
            showQuotas = true
        }
        .onChange(of: commands.copyDiagnosticsRequest) { _, _ in
            Task { @MainActor in
                await workspace.copyDiagnostics()
            }
        }
        .onChange(of: notifications.openQuotasRequest) { _, _ in
            guard subswapPluginAvailable else { return }
            showQuotas = true
        }
        .onChange(of: subswapPluginAvailable, initial: true) { _, available in
            if !available, showQuotas { showQuotas = false }
        }
        .onChange(of: appModel.connectionState, initial: true) { _, state in
            guard state == .connected, let client = appModel.client else { return }
            let supported = client.hostCapabilities.projectShell
                && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
            if shellSupported != supported { shellSupported = supported }
        }
        .onChange(of: appModel.selectedHost?.hostID) { _, _ in
            if shellSupported { shellSupported = false }
        }
        .onChange(of: commands.pinRequest) { _, _ in
            if let key = workspace.focusedKey { Task { await workspace.togglePin(key) } }
        }
        .sheet(isPresented: $showNewSession) {
            if let host = appModel.selectedHost {
                NewSessionSheet(host: host, preferredProject: focusedProject) { session in
                    autoFocusKey = session.key
                    workspace.openCreated(session, asPane: false)
                }
                .modifier(MacZoomContent())
            }
        }
        .sheet(isPresented: $showSearch) {
            MacFulltextSearch(onOpen: { key, target, session in
                try await workspace.openSearchResult(key, target: target, prefetchedSession: session)
            }, state: workspace.navigation.host.search)
            .modifier(MacZoomContent())
        }
        .sheet(isPresented: $showQuotas) {
            if let host = appModel.selectedHost {
                MacQuotasSheet(host: host)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        detailContent
            .overlay(alignment: .bottom) {
                if terminalVoiceActive {
                    MacTerminalVoiceOverlay(
                        snapshot: terminalVoiceSnapshot,
                        onCommitStop: {
                            VoiceInputPluginRegistry.shared.plugin.stopDictation()
                        },
                        onCancel: {
                            if terminalVoiceSnapshot.isActive {
                                VoiceInputPluginRegistry.shared.plugin.cancelDictation()
                            }
                            terminalVoiceActive = false
                            terminalVoiceTargetKey = nil
                            terminalVoiceSnapshot = VoiceInputSnapshot()
                        }
                    )
                }
            }
            .confirmationDialog(
                deleteTitle,
                isPresented: Binding(
                    get: { !workspace.pendingDeleteTargets.isEmpty },
                    set: { if !$0, !workspace.pendingDeleteTargets.isEmpty { workspace.pendingDeleteTargets = [] } }
                ),
                titleVisibility: .visible,
                presenting: workspace.pendingDeleteTargets
            ) { targets in
                Button(role: .destructive) {
                    workspace.pendingDeleteTargets = []
                    workspace.performBatchAction(.delete, on: targets) { key in
                        targets.first(where: { $0.key == key }).map { SessionPresentation.displayTitle(for: $0) } ?? key
                    }
                } label: {
                    Label("sessions.action.delete", systemImage: "trash")
                }
                Button("action.cancel", role: .cancel) { workspace.pendingDeleteTargets = [] }
            } message: { targets in
                Text(verbatim: deleteMessage(targets))
            }
            .alert("mac.sessions.action_failed", isPresented: Binding(
                get: { workspace.batchError != nil }, set: { if !$0, workspace.batchError != nil { workspace.batchError = nil } }
            )) {
                Button("action.ok", role: .cancel) { workspace.batchError = nil }
            } message: {
                Text(verbatim: workspace.batchError ?? "")
            }
    }

    private var cocoSurface: some View {
        MacCocoSurface(
            onClose: { setPersonal(false) },
            onRequestPair: {
                setPersonal(false)
                showPairing = true
            },
            showsCloseButton: sidebarVisibility.wrappedValue == .detailOnly
        )
        .modifier(MacZoomContent())
        .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pairingSurface: some View {
        MacPairingView()
            .modifier(MacZoomContent())
    }

    private func setPersonal(_ visible: Bool) {
        if visible {
            showNewSession = false
            showPairing = false
            showPairDevice = false
            showSearch = false
            showQuotas = false
            showVoiceSetupSheet = false
            pairingError = nil
        }
        showPersonal = visible
        commands.isCocoPresented = visible
    }

    @ViewBuilder
    private var detailContent: some View {
        if showPersonal {
            cocoSurface
        } else if let feed, workspace.hasDrawnPanes {
            MacSplitArea(feed: feed, autoFocusKey: autoFocusKey) {
                AnyView(emptyDetailView)
            }
            .id(feed.host.hostID)
        } else {
            emptyDetailView
        }
    }

    private var emptyDetailView: some View {
        let hasNoSessions = feed?.listStore.windowSessions.isEmpty == true
        return Color(.systemGroupedBackground)
            .overlay {
                Group {
                    if let host = appModel.selectedHost, !appModel.isConnected(to: host) {
                        let isLocal = MacLocalHostRecovery.shared.isSameMachine(host: host)
                        if let issue = appModel.currentConnectionIssue(
                            for: host,
                            isLocalHost: isLocal,
                            feedLoadError: feed?.loadError,
                            feedIsLoading: feed?.isLoading ?? false
                        ) {
                            MacConnectionRecoveryView(
                                host: host,
                                issueKind: issue.kind,
                                detailMessage: issue.detailMessage,
                                isLocalHost: isLocal,
                                onRetry: {
                                    if let feed {
                                        await feed.reconnect()
                                    } else {
                                        await appModel.connect(to: host)
                                    }
                                },
                                onPairMachine: { showPairing = true }
                            )
                        } else {
                            MacConnectingWorkspaceView(hostName: host.displayName)
                        }
                    } else {
                        MacEmptyWorkspaceView(
                            hasNoSessions: hasNoSessions,
                            canCreateSession: canCreateSession,
                            showQuotasAction: subswapPluginAvailable,
                            onNewSession: startNewSession,
                            onSearch: { showSearch = true },
                            onShowQuotas: { showQuotas = true }
                        )
                    }
                }
                .opacity(showNewSession || showSearch || showQuotas ? 0 : 1)
            }
    }

    private func toggleVoiceInput() {
        let registry = VoiceInputPluginRegistry.shared
        guard registry.isEnabled else { return }

        if showPersonal {
            registry.composerToggleRequest += 1
            return
        }

        if terminalVoiceActive && terminalVoiceSnapshot.isActive {
            registry.plugin.stopDictation()
            return
        }
        terminalVoiceActive = false
        terminalVoiceTargetKey = nil

        guard let focusedKey = workspace.focusedKey else { return }
        let isTerminalTarget = ProjectShell.isShellKey(focusedKey) || focusedAgentPaneMode == .terminal

        if !isTerminalTarget {
            registry.composerToggleRequest += 1
            return
        }

        let plugin = registry.plugin
        guard plugin.isEntitled else {
            showVoiceSetupSheet = true
            return
        }

        let boundKey = focusedKey
        terminalVoiceTargetKey = boundKey
        terminalVoiceActive = true
        terminalVoiceSnapshot = VoiceInputSnapshot(phase: .connecting)
        plugin.startDictation(
            contextSummary: nil,
            onChange: { snap in
                guard terminalVoiceTargetKey == boundKey else { return }
                terminalVoiceSnapshot = snap
                if snap.phase == .idle {
                    terminalVoiceActive = false
                    terminalVoiceTargetKey = nil
                }
            },
            onCommit: { finalText in
                guard terminalVoiceTargetKey == boundKey else { return }
                terminalVoiceActive = false
                terminalVoiceTargetKey = nil
                terminalVoiceSnapshot = VoiceInputSnapshot()
                guard !finalText.isEmpty,
                      let terminal = workspace.terminals.terminal(for: boundKey, client: appModel.client) else {
                    return
                }
                terminal.stream.input.insertDictation(finalText, isShell: ProjectShell.isShellKey(boundKey))
            }
        )
    }

    private var focusedAgentPaneMode: MacWorkspace.PaneMode? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return workspace.mode(for: key)
    }

    private var deleteTitle: Text {
        if workspace.pendingDeleteTargets.count == 1 { Text("sessions.delete_confirm.title") }
        else { Text("mac.sessions.delete_confirm \(workspace.pendingDeleteTargets.count)") }
    }

    private func deleteMessage(_ targets: [SessionSummary]) -> String {
        let titles = targets.prefix(5).map { SessionPresentation.displayTitle(for: $0) }
        let extra = targets.count > 5 ? [String(localized: "mac.sessions.more \(targets.count - 5)")] : []
        return (titles + extra + [String(localized: "mac.sessions.delete_warning")]).joined(separator: "\n")
    }

    private var focusedSessionIsPinned: Bool {
        guard let key = workspace.focusedKey else { return false }
        return workspace.layout.isPinned(key)
    }

    private var paneCount: Int { max(workspace.visiblePaneCount, 1) }

    // MARK: - Sidebar fit (owner decision 2026-10-24)

    // Geometry feeds the fit decision; it does not drive the view tree. Only
    // changes to the stored visibility flags should update the native columns.
    private final class SidebarFitGeometry {
        var windowWidth: CGFloat = 0
        var sidebarWidth: CGFloat = 0
        var previousAutomationWidth: CGFloat?
    }

    private var sidebarIsCollapsed: Bool { sidebarHidden || sidebarAutoCollapsed }

    private var sidebarFitWidth: CGFloat {
        sidebarFitGeometry.sidebarWidth > 0
            ? sidebarFitGeometry.sidebarWidth
            : MacSidebarSizing.fallbackSidebarWidth * interfaceScale
    }

    private var sidebarCollapseWidth: CGFloat {
        MacSidebarSizing.collapseWidth(panes: paneCount, sidebarWidth: sidebarFitWidth)
    }

    private var sidebarExpandWidth: CGFloat {
        MacSidebarSizing.expandWidth(panes: paneCount, sidebarWidth: sidebarFitWidth)
    }

    /// The setter sees only user sidebar commands (toolbar, ⌃⌘S); automatic
    /// changes write the stored flags instead.
    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { sidebarIsCollapsed ? .detailOnly : .all },
            set: { visibility in
                // AppKit/SwiftUI writes the applied value back after an
                // automatic collapse. Only a real change is a user command.
                let current: NavigationSplitViewVisibility = sidebarIsCollapsed ? .detailOnly : .all
                guard visibility != current else { return }
                sidebarHidden = visibility == .detailOnly
                sidebarAutoCollapsed = false
            }
        )
    }

    private func updateSidebarAutomation(width: CGFloat) {
        let previous = sidebarFitGeometry.previousAutomationWidth
        sidebarFitGeometry.previousAutomationWidth = width
        let collapsed = MacSidebarSizing.nextAutoCollapse(
            currentlyCollapsed: sidebarAutoCollapsed,
            manuallyHidden: sidebarHidden,
            width: width,
            previousWidth: previous,
            collapseAt: sidebarCollapseWidth,
            expandAt: sidebarExpandWidth
        )
        guard collapsed != sidebarAutoCollapsed else { return }
        sidebarAutoCollapsed = collapsed
        #if DEBUG
        debugTrace("sidebar fit width=\(Int(width)) collapse=\(Int(sidebarCollapseWidth)) expand=\(Int(sidebarExpandWidth)) auto=\(collapsed) manualHidden=\(sidebarHidden)")
        #endif
    }

    /// Pane count and interface scale move the thresholds without a width
    /// change; a manually hidden sidebar still keeps its choice.
    private func reevaluateSidebarFit() {
        let width = sidebarFitGeometry.windowWidth
        guard width > 0 else { return }
        let collapsed = MacSidebarSizing.fitAfterLayoutChange(
            currentlyCollapsed: sidebarAutoCollapsed,
            manuallyHidden: sidebarHidden,
            width: width,
            collapseAt: sidebarCollapseWidth,
            expandAt: sidebarExpandWidth
        )
        sidebarFitGeometry.previousAutomationWidth = width
        guard collapsed != sidebarAutoCollapsed else { return }
        sidebarAutoCollapsed = collapsed
        #if DEBUG
        debugTrace("sidebar fit after layout width=\(Int(width)) collapse=\(Int(sidebarCollapseWidth)) expand=\(Int(sidebarExpandWidth)) auto=\(collapsed) manualHidden=\(sidebarHidden)")
        #endif
    }

    // MARK: - Window top bar (design: Window top bar)

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        if !showPersonal {
            ToolbarItem(placement: .navigation) {
                MacHistoryControls()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    ForEach(runtimeChoices, id: \.id) { runtime in
                        Button(runtime.name ?? runtime.id) {
                            Task { await workspace.newSessionPane(runtimeID: runtime.id) }
                        }
                    }
                    if canUseTerminal {
                        Divider()
                        Button(action: openTerminal) {
                            Label("terminal.panel.title", systemImage: "terminal")
                        }
                        Button("terminal.pane.new") {
                            Task { await workspace.newTerminal(project: focusedProject) }
                        }
                    }
                } label: {
                    Label("mac.pane.add", systemImage: "plus.rectangle.on.rectangle")
                }
                .help(Text("mac.pane.add.help"))
                .disabled(!canCreateSession)
                Button {
                    showSearch = true
                } label: {
                    Label("mac.search.title", systemImage: "magnifyingglass")
                }
                .help(Text("mac.search.title"))
                if subswapPluginAvailable {
                    Button {
                        showQuotas = true
                    } label: {
                        Label("quotas.title", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .help(Text("quotas.title"))
                }
            }
        }
    }

    // MARK: - Derived state

    private var subswapPluginAvailable: Bool {
        appModel.selectedHost != nil && appModel.hostCapabilities.hasSubswapPlugin
    }

    private var runtimeChoices: [RuntimeEntry] {
        workspace.runtimes.filter { $0.isUsable && $0.isActive }
    }

    private var focusedProject: String {
        guard let key = workspace.focusedKey else { return "" }
        return workspace.projectPath(of: key)
    }

    /// Full pairing to a host that runs project shells. Kept through a
    /// reconnect so the panel does not vanish while the connection recovers.
    private var canUseTerminal: Bool { shellSupported }

    private var canCreateSession: Bool {
        guard let host = appModel.selectedHost else { return false }
        return appModel.isConnected(to: host)
            && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }

    /// Session ▸ Open in Split acts on the sidebar's single selection.
    private var openInSplitAvailable: Bool {
        guard canCreateSession, let key = commands.sidebarSelection,
              let session = feed?.listStore.session(for: key) else { return false }
        return !workspace.paneKeys.isEmpty && workspace.canAddSessionToSplit(session)
    }

    // MARK: - Actions

    /// ⌥F12 / toolbar: the focused project's terminal as a split pane.
    private func openTerminal() {
        guard canUseTerminal else { return }
        Task { await workspace.openTerminal(project: focusedProject) }
    }

    private func startNewSession() {
        guard canCreateSession else { return }
        showNewSession = true
    }

    /// ⌘D: the sidebar selection joins the split, like the row's Open in Split.
    private func openSelectionInSplit() {
        guard let key = commands.sidebarSelection,
              let session = feed?.listStore.session(for: key) else { return }
        workspace.addPane(session.key, project: session.cwd)
    }

    /// One feed per selected machine; switching machines tears the old one down
    /// (unwatch on its own client) before the new one subscribes.
    private func runFeed(for host: HostInfo?) async {
        if restoringHostID == nil, let previous = workspace.hostID {
            persistPanes(workspace.paneKeys, hostID: previous)
        }
        restoringHostID = host?.hostID
        feedClientIdentity = nil
        workspace.selectHost(host?.hostID)
        guard let host else {
            notifications.stopFeed()
            feed = nil
            restoringHostID = nil
            return
        }
        let (current, readyTask) = notifications.startSessionFeed(host: host, model: appModel)
        guard !Task.isCancelled, appModel.selectedHost?.hostID == host.hostID else {
            restoringHostID = nil
            return
        }
        feedClientIdentity = nil
        if feed !== current { feed = current }
        if workspace.feed !== current { workspace.feed = current }
        current.onSessionMigrated = { [weak workspace] old, new in workspace?.sessionMigrated(from: old, to: new) }
        current.onListChanged = { [weak current, weak workspace, weak appModel, hostID = host.hostID] in
            workspace?.canonicalizePaneKeys()
            if let current {
                appModel?.syncFollowUpQueueFromSessionList(current.listStore.windowSessions, hostID: hostID)
                if let workspace { await notifications.resolvePending(feed: current, workspace: workspace) }
            }
        }
        // Stale-While-Revalidate: paint cached sessions and panes on frame 0 without
        // waiting on network connect/list RPCs.
        var renderedCacheImmediately = false
        if !current.listStore.windowSessions.isEmpty {
            restorePanes(from: current)
            appModel.syncFollowUpQueueFromSessionList(current.listStore.windowSessions, hostID: host.hostID)
            restoringHostID = nil
            renderedCacheImmediately = true
        }
        let uiMs = LaunchClock.millisSinceLaunch()
        await readyTask.value
        guard !Task.isCancelled, appModel.selectedHost?.hostID == host.hostID,
              feed === current else {
            restoringHostID = nil
            return
        }
        feedClientIdentity = appModel.clientIdentity
        workspace.startLayoutWatch()
        if renderedCacheImmediately {
            workspace.canonicalizePaneKeys()
        } else {
            restorePanes(from: current)
            restoringHostID = nil
        }
        // Launch anchor: cumulative ms since process start. Bounded poll below
        // resolves the remaining gap to user-perceived ready (control + data).
        if let ms = uiMs ?? LaunchClock.millisSinceLaunch(), let client = appModel.client {
            client.diagnose(.launchStage, durationMs: ms, stage: "ui")
            let hostID = host.hostID
            let clientID = ObjectIdentifier(client)
            Task { @MainActor [weak appModel] in
                var firstCheckRecorded = false
                for iteration in 0..<400 {
                    if iteration > 0 {
                        try? await Task.sleep(for: .milliseconds(iteration < 40 ? 20 : 200))
                    }
                    guard let appModel, appModel.selectedHost?.hostID == hostID,
                          let live = appModel.client, ObjectIdentifier(live) == clientID else { return }
                    if !firstCheckRecorded {
                        firstCheckRecorded = true
                        if let pollMs = LaunchClock.millisSinceLaunch() {
                            live.diagnose(.launchStage, durationMs: pollMs, stage: "pollAlive")
                        }
                    }
                    let state = live.diagnosticState
                    guard state.connection == "ready", state.dataAttached else { continue }
                    if let readyMs = LaunchClock.millisSinceLaunch() {
                        live.diagnose(.launchStage, durationMs: readyMs, stage: "ready")
                        live.diagnostics.persist(state: state, force: true)
                    }
                    return
                }
            }
        }
        await notifications.resolvePending(feed: current, workspace: workspace)
        #if DEBUG
        MacInspection.apply(feed: current, workspace: workspace)
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPopupMenus") {
            Task { await MacZoomInspection.inspectPopupMenus(zoom: zoom) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPaneReorder") {
            Task { await MacPaneReorderInspection.run(feed: current, workspace: workspace) }
        }
        if MacSessionSwitchInspection.enabled {
            Task { await MacSessionSwitchInspection.run(feed: current, workspace: workspace, zoom: zoom) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebarSwitches") {
            Task { await MacScrollbarInspection.inspectSidebarIfRequested(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectZoom") {
            Task { await MacZoomInspection.run(zoom: zoom, workspace: workspace, feed: current, showSettings: { commands.openSettings(pane: .general) }) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectNotifications") {
            Task { await MacNotificationInspection.run(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectConnectionRecovery") {
            Task { await MacConnectionInspection.run(model: appModel, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPairingStates") {
            MacLocalHostSetupInspection.renderStates(appModel: appModel)
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectLocalHostSetup") {
            Task { await MacLocalHostSetupInspection.run(appModel: appModel) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectLifecycle") {
            Task { await MacLifecycleInspection.run(appModel: appModel, workspace: workspace, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalLatest") {
            Task { await MacLatestInspection.prepare(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalSwitch") {
            Task { await MacTerminalSwitchInspection.run(workspace: workspace, appModel: appModel, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPiRedraw") {
            Task { await MacPiRedrawInspection.run(workspace: workspace, appModel: appModel, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalTyping") {
            Task { await MacTerminalTypingInspection.run(workspace: workspace, appModel: appModel, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalScroll") {
            Task { await MacTerminalScrollInspection.run(workspace: workspace, appModel: appModel, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectModeSwitch") {
            Task { await MacModeSwitchInspection.run(workspace: workspace, feed: current) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectInteraction") {
            Task { await MacInteractionInspection.run(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPromptsCard") {
            Task { await MacPromptsCardInspection.start(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPendingPane") {
            Task { await MacPendingPaneInspection.run(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPaneInput") {
            Task { await MacPaneInputInspection.run(feed: current, workspace: workspace) }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearch") {
            let delay = Double(ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SEARCH_DELAY"] ?? "") ?? 0
            if delay.isFinite, delay > 0 {
                Task {
                    try? await Task.sleep(for: .seconds(min(delay, 30)))
                    guard !Task.isCancelled, workspace.feed === current else { return }
                    showSearch = true
                }
            } else {
                showSearch = true
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectProjectTerminal") {
            // A disposable folder keeps acceptance typing out of real shells.
            if let folder = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SHELL_FOLDER"] {
                Task {
                    // Motion acceptance: open after the split settles, then close
                    // again after `CORRAL_INSPECTION_SHELL_CLOSE_AFTER` seconds;
                    // frame pacing of both goes to /tmp/corral-shell-motion.json.
                    let recorder = MotionRecorder()
                    var steps: [[String: Any]] = []
                    for _ in 0..<60 where appModel.connectionState != .connected || !shellSupported {
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    try? await Task.sleep(for: .seconds(3))
                    try? "open".write(toFile: "/tmp/corral-shell-motion.txt", atomically: true, encoding: .utf8)
                    let probe = MainThreadStallProbe()
                    recorder.begin(name: "open terminal")
                    probe.begin()
                    let priorKeys = Set(workspace.paneKeys)
                    await workspace.newTerminal(project: folder)
                    if ProcessInfo.processInfo.arguments.contains("-CorralInspectProjectTerminalPair") {
                        await workspace.newTerminal(project: folder)
                    }
                    let openedKeys = workspace.paneKeys.filter { ProjectShell.isShellKey($0) && !priorKeys.contains($0) }
                    try? await Task.sleep(for: .seconds(MacMotion.seconds(1.2)))
                    steps.append(recorder.end().merging(probe.end()) { $1 })
                    guard let after = Double(ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SHELL_CLOSE_AFTER"] ?? ""),
                          !openedKeys.isEmpty else { return }
                    try? await Task.sleep(for: .seconds(after))
                    try? "close".write(toFile: "/tmp/corral-shell-motion.txt", atomically: true, encoding: .utf8)
                    recorder.begin(name: "close terminal")
                    probe.begin()
                    for key in openedKeys { workspace.endTerminal(key) }
                    try? await Task.sleep(for: .seconds(MacMotion.seconds(1.2)))
                    steps.append(recorder.end().merging(probe.end()) { $1 })
                    // Baseline: the same add and close with a chat pane.
                    if let compare = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_COMPARE_KEY"],
                       let session = feed?.listStore.session(for: compare) {
                        try? await Task.sleep(for: .seconds(3))
                        recorder.begin(name: "open chat pane")
                        probe.begin()
                        workspace.addPane(compare, project: session.cwd)
                        try? await Task.sleep(for: .seconds(MacMotion.seconds(1.2)))
                        steps.append(recorder.end().merging(probe.end()) { $1 })
                        try? await Task.sleep(for: .seconds(3))
                        recorder.begin(name: "close chat pane")
                        probe.begin()
                        workspace.closePane(compare)
                        try? await Task.sleep(for: .seconds(MacMotion.seconds(1.2)))
                        steps.append(recorder.end().merging(probe.end()) { $1 })
                    }
                    if let data = try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted, .sortedKeys]) {
                        try? data.write(to: URL(fileURLWithPath: "/tmp/corral-shell-motion.json"))
                    }
                }
            } else {
                openTerminal()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectMotion") {
            Task { await MacMotionInspection.run(feed: current, workspace: workspace) }
        }
        #endif
        // The app-owned notification feed keeps watching when this view closes.
    }

    private var savedPanes: [String: [String]] {
        panesPersistence.savedPanes()
    }

    private func persistPanes(_ keys: [String], hostID: String) {
        panesPersistence.persistNow(keys, hostID)
    }

    private func restorePanes(from feed: HostSessionFeed) {
        guard workspace.paneKeys.isEmpty else { return }
        // Terminal panes come back too; one whose shell ended closes itself.
        let keys = (savedPanes[feed.host.hostID] ?? [])
            .filter { feed.listStore.session(for: $0) != nil || ProjectShell.isShellKey($0) }
        workspace.restorePanes(keys)
    }

    private func handleOpenURL(_ url: URL) async {
        do {
            let link = try CorralDeepLink.parse(url: url)
            switch link {
            case .pair:
                await pair(url: url)
            case .session(let target):
                await openSessionDeepLink(target)
            case .coco(let hostHint):
                await openCocoDeepLink(hostHint: hostHint)
            }
        } catch let error as PairingParseError {
            pairingError = ConnectionFailureMessage.text(for: error)
        } catch {
            deepLinkError = error.localizedDescription
        }
    }

    private func openSessionDeepLink(_ target: CorralDeepLink.SessionTarget) async {
        let resolution = CorralDeepLink.resolveHost(
            hostHint: target.hostHint,
            sessionRef: target.sessionRef,
            hosts: appModel.hosts,
            selectedHostID: appModel.selectedHost?.hostID,
            cachedSessionsForHost: { hostID in
                if let feed, feed.host.hostID == hostID {
                    feed.loadCacheIfNeeded()
                    return feed.listStore.windowSessions
                }
                return SessionListCache.load(hostID: hostID)?.sessions ?? []
            }
        )
        switch resolution {
        case .resolved(let host):
            if showPersonal { setPersonal(false) }
            await notifications.open(
                hostID: host.hostID,
                key: target.sessionRef,
                preferredView: target.preferredView,
                openInSplit: target.openInSplit
            )
        case .noPairedHosts:
            deepLinkError = String(localized: "deeplink.error.no_hosts")
        case .hostNotFound(let hint):
            deepLinkError = String(localized: "deeplink.error.host_not_found \(hint)")
        case .ambiguousHost(let hint):
            deepLinkError = String(localized: "deeplink.error.host_ambiguous \(hint)")
        }
    }

    private func openCocoDeepLink(hostHint: String?) async {
        let resolution = CorralDeepLink.resolveHost(
            hostHint: hostHint,
            sessionRef: "coco:main",
            hosts: appModel.hosts,
            selectedHostID: appModel.selectedHost?.hostID,
            cachedSessionsForHost: { _ in [] }
        )
        switch resolution {
        case .resolved(let host):
            await notifications.open(hostID: host.hostID, key: "coco:main")
        case .noPairedHosts:
            deepLinkError = String(localized: "deeplink.error.no_hosts")
        case .hostNotFound(let hint):
            deepLinkError = String(localized: "deeplink.error.host_not_found \(hint)")
        case .ambiguousHost(let hint):
            deepLinkError = String(localized: "deeplink.error.host_ambiguous \(hint)")
        }
    }

    private func pair(url: URL, deviceName: String = UIDeviceName.current) async {
        do {
            let payload = try PairingPayload.parse(url: url)
            _ = try await appModel.completePairing(payload, deviceName: deviceName)
        } catch is CancellationError {
            // The window starts its own connection as soon as the paired machine
            // appears; that supersedes the pairing connection, not the pairing.
        } catch {
            pairingError = ConnectionFailureMessage.text(for: error)
        }
    }
}

/// Calm, centered empty state for the detail workspace when no pane is open.
private struct MacEmptyWorkspaceView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    let hasNoSessions: Bool
    let canCreateSession: Bool
    let showQuotasAction: Bool
    let onNewSession: () -> Void
    let onSearch: () -> Void
    let onShowQuotas: () -> Void

    private var prominentForeground: Color {
        activeState == .inactive ? .primary : Palette.onAccent
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10 * interfaceScale) {
                emblem
                Text(verbatim: "Corral")
                    .interfaceFont(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.inkHeading)
            }
            .padding(.bottom, Space.md * interfaceScale)

            VStack(spacing: Space.xs * interfaceScale) {
                Text(hasNoSessions ? "mac.detail.empty_host.title" : "mac.detail.empty.title")
                    .interfaceFont(.system(size: 15, weight: .medium))
                    .foregroundStyle(Palette.inkPrimary)
                    .multilineTextAlignment(.center)

                Text("mac.detail.empty.description")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2 * interfaceScale)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320 * interfaceScale)
            }
            .padding(.bottom, Space.xl * interfaceScale)

            Button(action: onNewSession) {
                HStack(spacing: 6 * interfaceScale) {
                    Image(systemName: "plus")
                        .interfaceFont(.system(size: 12, weight: .semibold))
                    Text("sessions.new")
                        .interfaceFont(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, Space.sm * interfaceScale)
                .padding(.vertical, 2 * interfaceScale)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .foregroundStyle(prominentForeground)
            .controlSize(.large)
            .disabled(!canCreateSession)

            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                .frame(width: 248 * interfaceScale, height: 1)
                .padding(.vertical, Space.xl * interfaceScale)

            VStack(spacing: 2 * interfaceScale) {
                EmptyWorkspaceActionRow(
                    icon: "magnifyingglass",
                    title: "mac.search.title",
                    shortcut: "⌘F",
                    action: onSearch
                )
                if showQuotasAction {
                    EmptyWorkspaceActionRow(
                        icon: "gauge.with.dots.needle.67percent",
                        title: "quotas.title",
                        shortcut: "⇧⌘U",
                        action: onShowQuotas
                    )
                }
            }
            .frame(width: 248 * interfaceScale)
        }
        .padding(Space.xxl * interfaceScale)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emblem: some View {
        Group {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 56 * interfaceScale, height: 56 * interfaceScale)
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                        radius: 12 * interfaceScale,
                        y: 4 * interfaceScale
                    )
            } else {
                RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
                    .fill(Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.1))
                    .frame(width: 52 * interfaceScale, height: 52 * interfaceScale)
                    .overlay {
                        Image(systemName: "rectangle.split.2x1")
                            .interfaceFont(.system(size: 22, weight: .medium))
                            .foregroundStyle(Palette.accent)
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct EmptyWorkspaceActionRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    let icon: String
    let title: LocalizedStringKey
    let shortcut: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.sm * interfaceScale) {
                Image(systemName: icon)
                    .interfaceFont(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovering ? Palette.inkPrimary : Palette.inkSecondary)
                    .frame(width: 16 * interfaceScale)
                Text(title)
                    .interfaceFont(.system(size: 13))
                    .foregroundStyle(isHovering ? Palette.inkHeading : Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: Space.sm * interfaceScale)
                Text(verbatim: shortcut)
                    .interfaceFont(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.horizontal, 6 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
                        in: RoundedRectangle(cornerRadius: 5 * interfaceScale, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5 * interfaceScale, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.08), lineWidth: 0.5)
                    )
            }
            .padding(.horizontal, Space.sm * interfaceScale)
            .padding(.vertical, 7 * interfaceScale)
            .background(
                Color.primary.opacity(isHovering ? (colorScheme == .dark ? 0.06 : 0.045) : 0),
                in: RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

private struct FeedConnectionKey: Hashable {
    let hostID: String?
    let epoch: Int
}

/// Non-observed bridge so `MacRootView` can read/flush `@SceneStorage`
/// without owning the property wrapper (which invalidates `NavigationSplitView`
/// on every pane write).
@MainActor
private final class ScenePanesBridge {
    var savedPanes: () -> [String: [String]] = { [:] }
    var persistNow: ([String], String) -> Void = { _, _ in }
}

/// Isolated bottom feedback overlay so CLI sync status and workspace toasts
/// never invalidate `MacRootView` or its `NavigationSplitView`.
private struct MacTransientFeedbackOverlay: View {
    @Environment(MacWorkspace.self) private var workspace
    @State private var cliSync = MacCLISync.shared

    var body: some View {
        Group {
            if let feedback = workspace.transientFeedback {
                transientCapsule(
                    isBusy: feedback.isBusy,
                    title: transientFeedbackText(for: feedback),
                    canCancel: false
                )
            } else if let banner = cliSync.banner {
                transientCapsule(
                    isBusy: banner.isBusy,
                    title: Text(verbatim: banner.message),
                    canCancel: banner.canCancel
                )
            }
        }
        .animation(.easeInOut(duration: 0.18), value: workspace.transientFeedback)
        .animation(.easeInOut(duration: 0.18), value: cliSync.banner)
    }

    @ViewBuilder
    private func transientCapsule(isBusy: Bool, title: Text, canCancel: Bool) -> some View {
        HStack(spacing: 6) {
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            title
                .interfaceFont(.system(size: 12, weight: .medium))
            if canCancel {
                Button("action.cancel") { cliSync.cancel() }
                    .buttonStyle(.borderless)
                    .interfaceFont(.system(size: 12, weight: .medium))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 16)
        .allowsHitTesting(canCancel)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func transientFeedbackText(for feedback: MacWorkspace.TransientFeedback) -> Text {
        switch feedback {
        case .exporting: Text("mac.session.exporting")
        case .copied: Text("mac.session.exported")
        case .copiedLink: Text("session.actions.copied_link")
        case .copiedCorralID: Text("session.actions.copied_corral_id")
        case .copiedPrompt: Text("prompts.feedback.copied")
        case .copiedAllPrompts: Text("prompts.feedback.copied_all")
        case .copiedDiagnostics: Text("mac.help.diagnostics_copied")
        case .stopping: Text("sessions.status.stopping")
        case .stopped: Text("sessions.status.stopped")
        case .stoppingBatch(let count): Text("mac.sessions.stopping \(count)")
        case .stoppedBatch(let count): Text("mac.sessions.stopped \(count)")
        }
    }
}

/// Zero-layout leaf observer that keeps menu-bar command availability, Dock
/// badge and `@SceneStorage` pane persistence out of `MacRootView`'s body.
/// Defers menu-bar and persistence work past the active switch frame so
/// clicking a session in the sidebar never pays for menu/storage updates.
private struct MacRootWorkspaceSync: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    @Environment(MacCommandCenter.self) private var commands
    @SceneStorage("corral.mac.panesByHost") private var restoredPanesByHost = ""
    @State private var syncState = SyncState()

    private final class SyncState {
        var persistTask: Task<Void, Never>?
        var commandSyncPending = false
    }

    let feed: HostSessionFeed?
    let canCreateSession: Bool
    let canUseTerminal: Bool
    let canShowQuotas: Bool
    let restoringHostID: String?
    @Binding var autoFocusKey: String?
    let panesPersistence: ScenePanesBridge

    private var focusedAgentPaneMode: MacWorkspace.PaneMode? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return workspace.mode(for: key)
    }

    private var focusedSessionIsPinned: Bool {
        guard let key = workspace.focusedKey else { return false }
        return workspace.layout.isPinned(key)
    }

    private var openInSplitAvailable: Bool {
        guard canCreateSession, let key = commands.sidebarSelection,
              let session = feed?.listStore.session(for: key) else { return false }
        return !workspace.paneKeys.isEmpty && workspace.canAddSessionToSplit(session)
    }

    private func decodeSavedPanes() -> [String: [String]] {
        guard let data = restoredPanesByHost.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }

    private func writeSavedPanes(_ keys: [String], hostID: String) {
        var saved = decodeSavedPanes()
        guard saved[hostID] != keys else { return }
        saved[hostID] = keys
        if let data = try? JSONEncoder().encode(saved) {
            restoredPanesByHost = String(decoding: data, as: UTF8.self)
        }
    }

    private func scheduleCommandSync() {
        guard !syncState.commandSyncPending else { return }
        syncState.commandSyncPending = true
        DispatchQueue.main.async {
            syncState.commandSyncPending = false
            syncCommandsNow()
        }
    }

    private func syncCommandsNow() {
        if commands.canCreateSession != canCreateSession { commands.canCreateSession = canCreateSession }
        if commands.canUseTerminal != canUseTerminal { commands.canUseTerminal = canUseTerminal }
        if commands.canShowQuotas != canShowQuotas { commands.canShowQuotas = canShowQuotas }
        let hasFocused = workspace.focusedKey != nil
        if commands.hasFocusedPane != hasFocused { commands.hasFocusedPane = hasFocused }
        let mode = focusedAgentPaneMode
        if commands.focusedPaneMode != mode { commands.focusedPaneMode = mode }
        let pinned = focusedSessionIsPinned
        if commands.focusedSessionPinned != pinned { commands.focusedSessionPinned = pinned }
        let splitAvail = openInSplitAvailable
        if commands.canOpenInSplit != splitAvail { commands.canOpenInSplit = splitAvail }
        let history = workspace.navigation.host.history
        if commands.canGoBack != history.canGoBack { commands.canGoBack = history.canGoBack }
        if commands.canGoForward != history.canGoForward { commands.canGoForward = history.canGoForward }
    }

    var body: some View {
        let _ = {
            panesPersistence.savedPanes = { decodeSavedPanes() }
            panesPersistence.persistNow = { keys, hostID in
                syncState.persistTask?.cancel()
                writeSavedPanes(keys, hostID: hostID)
            }
            commands.onSidebarSelectionChange = { scheduleCommandSync() }
        }()
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: workspace.paneKeys, initial: true) { _, keys in
                if let key = autoFocusKey, !keys.contains(key) { autoFocusKey = nil }
                scheduleCommandSync()
                if restoringHostID == nil, let hostID = workspace.hostID {
                    syncState.persistTask?.cancel()
                    syncState.persistTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        writeSavedPanes(keys, hostID: hostID)
                    }
                }
            }
            .onChange(of: canCreateSession) { _, _ in scheduleCommandSync() }
            .onChange(of: canUseTerminal) { _, _ in scheduleCommandSync() }
            .onChange(of: canShowQuotas) { _, _ in scheduleCommandSync() }
            .onChange(of: workspace.focusedKey, initial: true) { _, _ in scheduleCommandSync() }
            .onChange(of: focusedAgentPaneMode) { _, _ in scheduleCommandSync() }
            .onChange(of: focusedSessionIsPinned) { _, _ in scheduleCommandSync() }
            .onChange(of: openInSplitAvailable) { _, _ in scheduleCommandSync() }
            .onChange(of: workspace.navigation.host.history) { _, _ in scheduleCommandSync() }
            .onDisappear { syncState.persistTask?.cancel() }
    }
}

#if DEBUG
/// Debug-only screen inspection, so acceptance captures never drive the pointer:
/// `-CorralInspectConversation` opens the newest session (or
/// `CORRAL_INSPECTION_SESSION_KEY`; several keys separated by commas open a
/// split), `-CorralInspectTerminal` switches the last of them to terminal view,
/// `-CorralInspectPromptsOpen`
/// opens every pane's prompts card, `-CorralInspectPromptsClosed` closes
/// them (shows the collapsed circular bubble button),
/// `-CorralInspectAddPaneSession` creates a
/// Claude session beside the first pane, `-CorralInspectPreferredOpen` opens the
/// requested session the way a person's click does, after the list settles.
/// Release has none.
enum MacInspection {
    static func apply(feed: HostSessionFeed, workspace: MacWorkspace) {
        let arguments = ProcessInfo.processInfo.arguments
        let sessions = feed.listStore.windowSessions
        if arguments.contains("-CorralInspectSidebarResize"), arguments.contains("-CorralInspectConversation") {
            Task { await mountResizeFixture(feed: feed, workspace: workspace, arguments: arguments) }
            return
        }
        if arguments.contains("-CorralInspectPreferredOpen") {
            // The native sidebar selects its first row when the list arrives, so
            // this open waits for that and starts from an empty workspace: the
            // capture then shows which view one externally created session took.
            let requested = (ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] ?? "")
                .split(separator: ",").map(String.init)
            guard let first = requested.first else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                workspace.inspectionRestoreWorkspace(keys: [], focus: nil)
                workspace.open(first, sessions: feed.listStore.windowSessions, takeKeys: true)
                workspace.focus(first)
            }
            return
        }
        if arguments.contains("-CorralInspectConversation") || arguments.contains("-CorralInspectFollowUpQueue") {
            let requested = (ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] ?? "")
                .split(separator: ",").map(String.init)
            let keys = requested.isEmpty ? Array(sessions.prefix(1).map(\.key)) : requested
            guard let first = keys.first else { return }
            if arguments.contains("-CorralInspectTerminal"),
               arguments.contains("-CorralInspectTerminalFirst"), keys.count > 1, let live = keys.last {
                // A hosted (live) session only opens through the click path; a
                // fresh split slot accepts listed history. Inspect a chat pane
                // beside a running agent terminal in that order.
                workspace.open(live, sessions: sessions)
                for key in keys.dropLast() {
                    workspace.addPane(key, project: feed.listStore.session(for: key)?.cwd ?? "")
                }
            } else {
                workspace.open(first, sessions: sessions)
                for key in keys.dropFirst() {
                    workspace.addPane(key, project: feed.listStore.session(for: key)?.cwd ?? "")
                }
            }
            if arguments.contains("-CorralInspectTerminal") {
                // The last pane switches to the terminal view; the others stay chat.
                if let last = keys.last { workspace.setMode(.terminal, for: last) }
            } else if arguments.contains("-CorralInspectChat") {
                for key in keys { workspace.setMode(.chat, for: key) }
            }
            workspace.focus(first)
            if arguments.contains("-CorralInspectAddPaneSession"),
               feed.listStore.session(for: first) != nil {
                // Creates a Claude session beside the first pane through the
                // production Add Pane path (new-session default view check).
                Task {
                    for _ in 0..<60 where !workspace.runtimes.contains(where: { $0.id == "claude" }) {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    await workspace.newSessionPane(runtimeID: "claude")
                }
            }
        }
        if arguments.contains("-CorralInspectPromptsOpen") {
            for key in workspace.paneKeys { workspace.setPromptsCardOpen(true, for: key) }
        }
        if arguments.contains("-CorralInspectPromptsClosed") {
            for key in workspace.paneKeys { workspace.setPromptsCardOpen(false, for: key) }
        }
        Task { await MacPaneHeaderInspection.run(workspace: workspace) }
    }

    /// Fixed native-divider workloads wait for host metadata so the same-
    /// project rule sees real projects, not empty placeholders during pairing.
    /// Restore only local panes; do not create or focus a shared host group.
    private static func mountResizeFixture(feed: HostSessionFeed, workspace: MacWorkspace,
                                           arguments: [String]) async {
        let keys = (ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] ?? "")
            .split(separator: ",").map(String.init)
        guard !keys.isEmpty else { return }
        for _ in 0..<120 {
            guard !Task.isCancelled, workspace.feed === feed else { return }
            if keys.allSatisfy({ feed.listStore.session(for: $0) != nil }) {
                workspace.restorePanes(keys)
                for key in keys {
                    let terminal = arguments.contains("-CorralInspectTerminal") && key == keys.last
                    workspace.setMode(terminal ? .terminal : .chat, for: key)
                    if arguments.contains("-CorralInspectPromptsOpen") { workspace.setPromptsCardOpen(true, for: key) }
                    if arguments.contains("-CorralInspectPromptsClosed") { workspace.setPromptsCardOpen(false, for: key) }
                }
                return
            }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }
}
#endif
