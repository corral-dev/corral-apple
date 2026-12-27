#if os(iOS)
import SwiftUI
import UserNotifications

@main
struct CorralApp: App {
    @UIApplicationDelegateAdaptor(CorralAppDelegate.self) private var appDelegate
    @State private var appModel: AppModel
    /// Ticket already routed for the pending tap. A new ticket replaces the
    /// notification path with the tapped host; repeats of the routed ticket no-op.
    @State private var routedTicket: UInt64?
    @State private var deepLinkError: String?
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    /// Standalone polish fixture: real question/error views, no pairing or session.
    @State private var showQuestionPolish =
        ProcessInfo.processInfo.arguments.contains("-CorralInspectQuestionPolish")
    #endif

    init() {
        LegacyDefaultsMigration.migrateIfNeeded()
        ProAccountPluginBootstrap.registerIfAvailable()
        ProVoicePluginBootstrap.registerIfAvailable()
        // Release rebuildable image/text caches on a memory warning; history,
        // drafts, reading position and terminal state stay untouched.
        ClientMemoryPressure.install()
        // Apple requires the notification-center delegate before the app finishes
        // launching; a cold-launch tap response must never arrive before first
        // appear. configure() keeps the idempotent re-set plus categories/status.
        UNUserNotificationCenter.current().delegate = PushRegistrar.shared
        let initialModel = AppModel()
        if let request = PushRegistrar.shared.pendingOpen.request,
           let host = initialModel.hosts.first(where: { $0.hostID == request.hostID }) {
            initialModel.selectHost(host)
        }
        _appModel = State(initialValue: initialModel)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectMarkdownTables") {
                    MarkdownTableInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectMarkdownViewer") {
                    MarkdownFileViewerInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectDeletion") {
                    SessionDeletionInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSessionListLayout") {
                    SessionListLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSessionListTap") {
                    SessionListTapInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSessionDateGroups") {
                    SessionDateGroupsInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSmartOtherLayout") {
                    SmartOtherLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectComposerPopover") {
                    ComposerPopoverLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectComposerCompletions") {
                    ComposerCompletionLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalStrip") {
                    TerminalShortcutStripInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSettingsTextSize") {
                    SettingsTextSizeLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectChatTurnAndExpand") {
                    ChatTurnAndExpandInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectCocoChatLayout") {
                    CocoChatLayoutInspection()
                } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectNewSessionLayout") {
                    NewSessionLayoutInspection()
                } else {
                    SessionSplitRoot()
                }
                #else
                SessionSplitRoot()
                #endif
            }
            .tint(Palette.accent)
            .environment(appModel)
            .environment(\.locale, appModel.appLanguage.locale ?? Locale.autoupdatingCurrent)
            #if DEBUG
            // Inspection captures keep precedence; otherwise the Settings choice
            // applies. Release builds carry no inspection override.
            .preferredColorScheme(InspectionLaunchOptions.forcedColorScheme ?? appModel.appAppearance.colorScheme)
            #else
            .preferredColorScheme(appModel.appAppearance.colorScheme)
            #endif
            .task {
                let arguments = ProcessInfo.processInfo.arguments
                #if DEBUG
                // Simulator acceptance pairs without the system's open-URL
                // confirmation, which would need a pointer tap.
                if appModel.hosts.isEmpty,
                   let link = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PAIRING_URL"],
                   let url = URL(string: link), let payload = try? PairingPayload.parse(url: url) {
                    _ = try? await appModel.completePairing(payload, deviceName: UIDeviceName.current)
                }
                #endif
                guard arguments.contains("-CorralInspectConversation")
                    || arguments.contains("-CorralInspectLoadEarlier") else { return }
                if appModel.hosts.isEmpty {
                    try? await Task.sleep(for: .milliseconds(400))
                }
                let connectedID = appModel.connectedHostID
                let host = appModel.hosts.first(where: { $0.hostID == connectedID })
                    ?? appModel.hosts.first
                guard let host else { return }
                appModel.selectHost(host)
            }
            #if DEBUG
            .draftImageInspection()
            .task {
                guard let raw = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PAIR_URL"],
                      let url = URL(string: raw),
                      let payload = try? PairingPayload.parse(url: url) else { return }
                _ = try? await appModel.completePairing(payload, deviceName: "Corral UI Review Simulator")
            }

            .task {
                guard ProcessInfo.processInfo.arguments.contains("-CorralInspectSessions")
                    || ProcessInfo.processInfo.arguments.contains("-CorralInspectNewSession"),
                      let host = appModel.hosts.first else { return }
                appModel.selectHost(host)
            }
            .fullScreenCover(isPresented: $showQuestionPolish) {
                NavigationStack {
                    QuestionPolishFixtureView()
                }
                .tint(Palette.accent)
                .preferredColorScheme(InspectionLaunchOptions.forcedColorScheme)
            }
            #endif
            .onAppear {
                PushRegistrar.shared.configure(appModel: appModel)
                appDelegate.appModel = appModel
                // A cold-launch tap may have stored its request before this view
                // (and its NotificationCenter subscription) existed; route it now
                // instead of waiting for the next event or connection change.
                openPendingNotificationIfReady()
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
                isPresented: Binding(get: { deepLinkError != nil }, set: { if !$0 { deepLinkError = nil } })
            ) {
                Button("action.ok", role: .cancel) { deepLinkError = nil }
            } message: {
                Text(verbatim: deepLinkError ?? "")
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    appModel.handleSceneBecameActive()
                    Task { await PushRegistrar.shared.refreshAuthorizationStatus() }
                    openPendingNotificationIfReady()
                    if VoiceInputPluginRegistry.shared.isEnabled {
                        VoiceInputPluginRegistry.shared.plugin.warmUp()
                    }
                }
            }
            .onChange(of: PushRegistrar.shared.pendingOpen.ticket) { _, _ in
                openPendingNotificationIfReady()
            }
            .onReceive(NotificationCenter.default.publisher(for: .corralPendingNotificationOpen)) { _ in
                openPendingNotificationIfReady()
            }
            .onChange(of: appModel.connectedHostID) { _, _ in
                openPendingNotificationIfReady()
            }
        }
        .commands { CorralIOSCommands() }
    }

    private func handleOpenURL(_ url: URL) async {
        do {
            let link = try CorralDeepLink.parse(url: url)
            switch link {
            case .pair(let payload):
                _ = try? await appModel.completePairing(payload, deviceName: UIDeviceName.current)
            case .session(let target):
                let resolution = CorralDeepLink.resolveHost(
                    hostHint: target.hostHint,
                    sessionRef: target.sessionRef,
                    hosts: appModel.hosts,
                    selectedHostID: appModel.selectedHost?.hostID,
                    cachedSessionsForHost: { hostID in
                        SessionListCache.load(hostID: hostID)?.sessions ?? []
                    }
                )
                switch resolution {
                case .resolved(let host):
                    PushRegistrar.shared.openDeepLink(
                        hostID: host.hostID,
                        sessionKey: target.sessionRef,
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
            case .coco(let hostHint):
                let resolution = CorralDeepLink.resolveHost(
                    hostHint: hostHint,
                    sessionRef: "coco:main",
                    hosts: appModel.hosts,
                    selectedHostID: appModel.selectedHost?.hostID,
                    cachedSessionsForHost: { _ in [] }
                )
                switch resolution {
                case .resolved(let host):
                    PushRegistrar.shared.openDeepLink(hostID: host.hostID, sessionKey: "coco:main")
                case .noPairedHosts:
                    deepLinkError = String(localized: "deeplink.error.no_hosts")
                case .hostNotFound(let hint):
                    deepLinkError = String(localized: "deeplink.error.host_not_found \(hint)")
                case .ambiguousHost(let hint):
                    deepLinkError = String(localized: "deeplink.error.host_ambiguous \(hint)")
                }
            }
        } catch {
            deepLinkError = error.localizedDescription
        }
    }

    /// Notification-tap host leg: each new request ticket selects the tapped
    /// host on paired identity alone, never waiting for a
    /// live connection; repeats of the routed ticket no-op. The explicit body tap
    /// authorizes navigation to that host and session. The session leg is owned
    /// by `SessionSplitView` so it routes immediately even while another session
    /// or sheet is open; unknown hosts are dropped.
    private func openPendingNotificationIfReady() {
        let registrar = PushRegistrar.shared
        guard let request = registrar.pendingOpen.request else {
            routedTicket = nil
            return
        }
        let ticket = registrar.pendingOpen.ticket
        guard NotificationReply.shouldRouteNotification(ticket: ticket, routedTicket: routedTicket) else {
            return
        }
        guard NotificationReply.routablePendingHost(
            requestHostID: request.hostID,
            pairedHostIDs: appModel.hosts.map(\.hostID)
        ) != nil,
        let host = appModel.hosts.first(where: { $0.hostID == request.hostID }) else {
            NotificationTapTrace.log(
                "app.route.unpaired host=\(request.hostID.prefix(8)) paired=\(appModel.hosts.map { String($0.hostID.prefix(8)) }.joined(separator: ","))"
            )
            registrar.clearPendingOpen(hostID: request.hostID)
            return
        }
        NotificationTapTrace.log("app.route.selectHost ticket=\(ticket) host=\(host.hostID.prefix(8))")
        appModel.selectHost(host)
        registrar.kickPendingHostConnection()
        routedTicket = ticket
    }
}

/// 接 APNs 设备令牌回调。
final class CorralAppDelegate: NSObject, UIApplicationDelegate {
    weak var appModel: AppModel?

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = PushRegistrar.shared
        return true
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if #available(iOS 26.0, *) {
            // Corral has no in-text find; without this the system Find group's
            // ⌘F / ⌘E conflict with Search and Switch Chat / Terminal in the
            // menu bar. SwiftUI's commands still build (no custom handler).
            let menu = UIMainMenuSystem.Configuration()
            menu.findingPreference = .removed
            UIMainMenuSystem.shared.setBuildConfiguration(menu)
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            PushRegistrar.shared.didRegister(deviceToken: deviceToken)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task { @MainActor in PushRegistrar.shared.didFailToRegister() }
    }
}
#endif
