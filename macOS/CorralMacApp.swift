import AppKit
import SwiftUI
import UserNotifications

@main
enum CorralMacEntry {
    static func main() {
        MacScrollerPreference.install()
        LaunchPrewarmer.start()
        CorralMacApp.main()
    }
}

/// Starts off-main I/O and encrypted WebSocket handshake racing at process entry
/// before AppKit/SwiftUI finish spinning up the main window.
private enum LaunchPrewarmer {
    static func start() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CORRAL_INSPECTION_CONNECTION_ERROR"] != nil {
            return
        }
        #endif
        let preferDirect: Bool
        if UserDefaults.standard.object(forKey: "corral.preferDirect") == nil {
            preferDirect = true
        } else {
            preferDirect = UserDefaults.standard.bool(forKey: "corral.preferDirect")
        }
        let deviceName = UIDeviceName.current
        let terminalTheme: TerminalTheme = {
            let stored = AppAppearance.resolve(
                stored: UserDefaults.standard.string(forKey: AppAppearance.storageKey)
            )
            let isDark: Bool
            switch stored {
            case .dark: isDark = true
            case .light: isDark = false
            case .system: isDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
            }
            return (isDark ? TerminalColorScheme.dark : .light).theme
        }()
        Task.detached(priority: .userInitiated) {
            let hosts = HostStore.preloadFromDisk()
            guard let host = hosts.first else { return }
            async let sessionWarm: Void = SessionListCache.preload(hostID: host.hostID)
            HostKeychain.preloadDevicePrivateKey()
            if let key = try? HostKeychain.readDevicePrivateKey() {
                LaunchHandshakePrewarmer.prewarm(
                    host: host,
                    devicePrivateKey: key,
                    includeLocal: preferDirect,
                    deviceName: deviceName,
                    terminalTheme: terminalTheme
                )
            }
            _ = await sessionWarm
        }
    }
}

struct CorralMacApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appModel: AppModel
    @State private var workspace: MacWorkspace
    @State private var initialWorkflowFeed: HostWorkflowFeed?
    @State private var commands = MacCommandCenter()
    @State private var settingsState = MacSettingsState()
    @State private var zoom = MacInterfaceZoom()

    /// One-pane floor once the sidebar has stepped aside; additional panes
    /// raise it through the split's `WindowMinimumWidthKey`.
    private static let baseMinimumWidth: CGFloat = MacSidebarSizing.baseWindowMinimum

    init() {
        LaunchClock.markLaunch()
        ClientMemoryPressure.install()
        ProVoicePluginBootstrap.registerIfAvailable()
        let model = AppModel()
        _appModel = State(initialValue: model)
        // Install before launch finishes so a cold-launch notification tap is retained.
        UNUserNotificationCenter.current().delegate = MacNotifications.shared
        let ws = MacWorkspace()
        var workflowFeed: HostWorkflowFeed?
        if let host = model.selectedHost {
            let (feed, _) = MacNotifications.shared.startSessionFeed(host: host, model: model)
            ws.selectHost(host.hostID)
            ws.feed = feed
            if model.hostCapabilities.hasWorkflowPlugin {
                workflowFeed = HostWorkflowFeed(host: host)
            }
        }
        _workspace = State(initialValue: ws)
        _initialWorkflowFeed = State(initialValue: workflowFeed)
    }

    var body: some Scene {
        Window(Text(verbatim: "Corral"), id: "main") {
            MacWindowMinWidthContainer(baseMinimumWidth: Self.baseMinimumWidth) {
                MacRootView(
                    workspace: workspace,
                    initialHost: appModel.selectedHost,
                    initialCapabilities: appModel.hostCapabilities,
                    initialWorkflowFeed: initialWorkflowFeed
                )
            }
                .modifier(MacZoomScope(zoom: zoom))
                .onAppear {
                    MacNotifications.shared.configure(model: appModel)
                    #if CORRAL_DIRECT_DOWNLOAD
                    MacUpdater.shared.scheduleDeferredStart()
                    #endif
                }
                .task { MacCLISync.shared.syncOnLaunch(hasPairedHosts: !appModel.hosts.isEmpty) }
                .environment(appModel)
                .environment(commands)
                .environment(settingsState)
                .tint(Palette.accent)
                .focusEffectDisabled()
                .modifier(MacSceneAppearanceAndLocale(appModel: appModel))
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        appModel.handleSceneBecameActive()
                        Task { await MacNotifications.shared.refreshAuthorization() }
                    }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    appModel.handleSceneBecameActive()
                }
                #if DEBUG
                .draftImageInspection()
                // Standalone polish fixture: real question/error views over the
                // main window, no pairing or session. Captured by window id.
                .overlay {
                    if ProcessInfo.processInfo.arguments.contains("-CorralInspectQuestionPolish") {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            QuestionPolishFixtureView()
                                .frame(width: 480)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground))
                    }
                }
                #if CORRAL_DIRECT_DOWNLOAD
                .modifier(MacUpdateInspection(commands: commands))
                #endif
                .task { await MacResizeInspection.runIfRequested() }
                .task { await MacSessionIdentityInspection.runIfRequested() }
                .task { await MacChatMediaInspection.runIfRequested(model: appModel) }
                #endif
        }
        .defaultSize(width: 1180, height: 760)
        // The minimum follows the visible content: the split raises it by pane
        // count, and the sidebar adds width only while it is shown.
        .windowResizability(.contentMinSize)
        // The main window always opens at launch, even if it was closed when the
        // app last quit (a restored-closed state otherwise leaves no window).
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unified)
        .commands {
            MacCommands(center: commands, settingsState: settingsState)
            MacZoomCommands(zoom: zoom)
            #if CORRAL_DIRECT_DOWNLOAD
            MacUpdateCommands()
            #endif
        }

        // Dedicated spacious NavigationSplitView Settings window (standard
        // macOS System Settings / Xcode / Raycast pattern). Opening or closing
        // it never mutates the main window's NSToolbar, .searchable field, or
        // live split workspace.
        Window(Text("nav.settings"), id: "settings") {
            MacSettingsView(state: settingsState)
                .modifier(MacZoomScope(zoom: zoom))
                .modifier(MacZoomContent())
                .environment(appModel)
                .environment(commands)
                .tint(Palette.accent)
                .focusEffectDisabled()
                .modifier(MacSceneAppearanceAndLocale(appModel: appModel))
                .frame(minWidth: 640, minHeight: 440)
        }
        .defaultSize(width: 780, height: 680)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified)
    }
}

/// Applies appearance and locale in an isolated modifier scope so toggling them
/// in Settings never re-evaluates `CorralMacApp.body` or `MacRootView.init`.
private struct MacSceneAppearanceAndLocale: ViewModifier {
    let appModel: AppModel

    private var resolvedColorScheme: ColorScheme? {
        #if DEBUG
        InspectionLaunchOptions.forcedColorScheme ?? appModel.appAppearance.colorScheme
        #else
        appModel.appAppearance.colorScheme
        #endif
    }

    private var resolvedLocale: Locale {
        appModel.appLanguage.locale ?? Locale.autoupdatingCurrent
    }

    func body(content: Content) -> some View {
        content
            .environment(\.locale, resolvedLocale)
            .preferredColorScheme(resolvedColorScheme)
    }
}

/// Menu and keyboard requests routed to the main window. Each counter bump is
/// one request; the window observes the change and performs it in place.
@MainActor
@Observable
final class MacCommandCenter {
    var newSessionRequest = 0
    var closePaneRequest = 0
    var toggleViewRequest = 0
    var searchRequest = 0
    var pinRequest = 0
    /// Focus-pane requests need a counter, not an assigned index: pressing ⌘2
    /// twice before the window clears the value must deliver two requests.
    var focusPaneIndex = 0
    var focusPaneRequest = 0
    var pairRequest = 0
    var nextAttentionRequest = 0
    var previousAttentionRequest = 0
    var toggleTerminalRequest = 0
    var newTerminalTabRequest = 0
    var openInSplitRequest = 0
    var restartRequest = 0
    var toggleVoiceInputRequest = 0
    var showQuotasRequest = 0
    var openSettingsRequest = 0
    var requestedSettingsPane: MacSettingsPane?

    func openSettings(pane: MacSettingsPane? = nil) {
        requestedSettingsPane = pane
        openSettingsRequest += 1
    }
    /// The sidebar's single selection; Session ▸ Open in Split acts on it.
    /// Non-observed so sidebar clicks do not trigger a menu-bar transaction;
    /// `MacRootWorkspaceSync` reconciles `canOpenInSplit` via `onSidebarSelectionChange`.
    @ObservationIgnored var sidebarSelection: String? {
        didSet {
            if sidebarSelection != oldValue {
                onSidebarSelectionChange?()
            }
        }
    }
    @ObservationIgnored var onSidebarSelectionChange: (() -> Void)?
    var canOpenInSplit = false
    var canRestartSession = false
    var paneCount = 0
    /// The machine runs project shells and this pairing may use them.
    var canUseTerminal = false
    /// Whether the main window currently has a connected, writable machine.
    var canCreateSession = false
    var canShowQuotas = false
    var hasFocusedPane = false
    var focusedPaneMode: MacWorkspace.PaneMode?
    var focusedSessionPinned = false
    var backRequest = 0
    var forwardRequest = 0
    var canGoBack = false
    var canGoForward = false
}

/// Command-key shortcuts (owner decision 2026-10-04): every Control
/// combination stays with the agent in terminal view.
struct MacCommands: Commands {
    let center: MacCommandCenter
    let settingsState: MacSettingsState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var isSettingsWindowKey: Bool {
        guard settingsState.isVisible, let keyWindow = NSApp.keyWindow else { return false }
        return keyWindow === settingsState.window
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("mac.settings.open") { openWindow(id: "settings") }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("sessions.new") { center.newSessionRequest += 1 }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!center.canCreateSession)
            Button("mac.pane.close") {
                if isSettingsWindowKey {
                    dismissWindow(id: "settings")
                } else {
                    center.closePaneRequest += 1
                }
            }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!center.hasFocusedPane && !settingsState.isVisible)
            Divider()
            Button("mac.pair_machine") { center.pairRequest += 1 }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("mac.search.title") { center.searchRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
        }
        CommandMenu("mac.menu.session") {
            Button(toggleViewTitle) { center.toggleViewRequest += 1 }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(center.focusedPaneMode == nil)
            Button("mac.session.open_in_split") { center.openInSplitRequest += 1 }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!center.canOpenInSplit)
            Button { center.pinRequest += 1 } label: {
                Label(center.focusedSessionPinned ? "mac.session.unpin" : "mac.session.pin",
                      systemImage: center.focusedSessionPinned ? "pin.slash" : "pin")
            }
                .labelStyle(.titleAndIcon)
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(!center.hasFocusedPane || !center.canCreateSession)
            Button("session.actions.restart") { center.restartRequest += 1 }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!center.canRestartSession)
            if VoiceInputPluginRegistry.shared.isEnabled {
                Button("voice.input.toggle") { center.toggleVoiceInputRequest += 1 }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(!center.hasFocusedPane)
            }
            Divider()
            ForEach(0..<4, id: \.self) { index in
                Button("mac.pane.focus \(index + 1)") {
                    center.focusPaneIndex = index
                    center.focusPaneRequest += 1
                }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .disabled(index >= center.paneCount)
            }
            Divider()
            Button("mac.menu.next_needs_you") { center.nextAttentionRequest += 1 }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button("mac.menu.previous_needs_you") { center.previousAttentionRequest += 1 }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
        }
        CommandGroup(after: .toolbar) {
            Button("mac.navigation.back") { center.backRequest += 1 }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!center.canGoBack)
            Button("mac.navigation.forward") { center.forwardRequest += 1 }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!center.canGoForward)
            Divider()
            // ⌥F12 as in the IntelliJ terminal tool window (owner reference).
            Button("terminal.panel.toggle") { center.toggleTerminalRequest += 1 }
                .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF12FunctionKey)!)), modifiers: .option)
                .disabled(!center.canUseTerminal)
            Button("terminal.pane.new") { center.newTerminalTabRequest += 1 }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(!center.canUseTerminal)
            Divider()
            Button("quotas.title") { center.showQuotasRequest += 1 }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!center.canShowQuotas)
        }
        SidebarCommands()
    }

    private var toggleViewTitle: LocalizedStringKey {
        switch center.focusedPaneMode {
        case .chat: "mac.pane.switch_to_terminal"
        case .terminal: "mac.pane.switch_to_chat"
        case nil: "mac.pane.toggle_view"
        }
    }
}

/// Isolates `WindowMinimumWidthKey` updates from `CorralMacApp.body` so window
/// minimum-width changes never re-evaluate the App scene or re-run `MacRootView.init`.
private struct MacWindowMinWidthContainer<Content: View>: View {
    let baseMinimumWidth: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var minimumWidth: CGFloat

    init(baseMinimumWidth: CGFloat, @ViewBuilder content: @escaping () -> Content) {
        self.baseMinimumWidth = baseMinimumWidth
        self.content = content
        _minimumWidth = State(initialValue: baseMinimumWidth)
    }

    var body: some View {
        content()
            .frame(minWidth: minimumWidth, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
            .onPreferenceChange(WindowMinimumWidthKey.self) { required in
                let next = max(baseMinimumWidth, required)
                if abs(minimumWidth - next) >= 0.5 { minimumWidth = next }
            }
    }
}
