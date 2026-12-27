import AppKit
import MacKitLifecycle
import SwiftUI
import UserNotifications

@main
enum CorralMacEntry {
    @MainActor static func main() {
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
                let pqSeed = try? HostKeychain.readDeviceMLDSA65Seed()
                LaunchHandshakePrewarmer.prewarm(
                    host: host,
                    devicePrivateKey: key,
                    deviceMLDSA65Seed: pqSeed,
                    includeLocal: true,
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
    @State private var commands = MacCommandCenter()
    @State private var settingsState = MacSettingsState()
    @State private var zoom = MacInterfaceZoom()

    /// One-pane floor once the sidebar has stepped aside; additional panes
    /// raise it through the split's `WindowMinimumWidthKey`.
    private static let baseMinimumWidth: CGFloat = MacSidebarSizing.baseWindowMinimum

    init() {
        LaunchClock.markLaunch()
        LegacyDefaultsMigration.migrateIfNeeded()
        ClientMemoryPressure.install()
        ProAccountPluginBootstrap.registerIfAvailable()
        ProVoicePluginBootstrap.registerIfAvailable()
        let model = AppModel()
        _appModel = State(initialValue: model)
        MacAppearanceApplier.apply(model.appAppearance)
        // Install before launch finishes so a cold-launch notification tap is retained.
        UNUserNotificationCenter.current().delegate = MacNotifications.shared
        let ws = MacWorkspace()
        if let host = model.selectedHost {
            let (feed, _) = MacNotifications.shared.startSessionFeed(host: host, model: model)
            ws.selectHost(host.hostID)
            ws.feed = feed
        }
        _workspace = State(initialValue: ws)
        #if CORRAL_DIRECT_DOWNLOAD
        MacUpdater.shared.scheduleDeferredStart()
        #endif
    }

    var body: some Scene {
        Window(Text(verbatim: "Corral"), id: "main") {
            MacWindowMinWidthContainer(baseMinimumWidth: Self.baseMinimumWidth) {
                MacRootView(
                    workspace: workspace,
                    initialHost: appModel.selectedHost,
                    initialCapabilities: appModel.hostCapabilities
                )
            }
                .modifier(MacZoomScope(zoom: zoom))
                .onAppear {
                    MacNotifications.shared.configure(model: appModel)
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
                    if !commands.isCocoPresented,
                       ProcessInfo.processInfo.arguments.contains("-CorralInspectQuestionPolish") {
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
        .handlesExternalEvents(matching: Set(arrayLiteral: "*"))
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
        .handlesExternalEvents(matching: Set<String>())
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified)
    }
}

/// Single source of truth for process-wide macOS appearance.
///
/// SwiftUI's `.preferredColorScheme(_:)` on macOS has a known bug when
/// transitioning from an explicit `.light`/`.dark` back to `nil` (`.system`):
/// AppKit resets window chrome (`NSToolbar`, sidebar `NSVisualEffectView`) to
/// the system appearance while SwiftUI's `@Environment(\.colorScheme)` stays
/// stuck on the previous explicit scheme, producing a half-dark/half-light
/// split across Main and Settings windows. Owning appearance strictly through
/// `NSApp.appearance` updates every window, toolbar, sidebar material, menu,
/// alert, and SwiftUI `colorScheme` environment atomically in one pass.
@MainActor
enum MacAppearanceApplier {
    static func targetAppearance(for appearance: AppAppearance) -> NSAppearance? {
        #if DEBUG
        if let forced = InspectionLaunchOptions.forcedColorScheme {
            return NSAppearance(named: forced == .dark ? .darkAqua : .aqua)
        }
        #endif
        switch appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func apply(_ appearance: AppAppearance) {
        let target = targetAppearance(for: appearance)
        let app = NSApplication.shared
        guard app.appearance?.name != target?.name else { return }
        app.appearance = target
        for window in app.windows {
            if window.appearance != nil {
                window.appearance = nil
            }
            window.viewsNeedDisplay = true
        }
    }
}

/// Applies appearance and locale in an isolated modifier scope so toggling them
/// in Settings never re-evaluates `CorralMacApp.body` or `MacRootView.init`.
private struct MacSceneAppearanceAndLocale: ViewModifier {
    let appModel: AppModel

    private var resolvedLocale: Locale {
        appModel.appLanguage.locale ?? Locale.autoupdatingCurrent
    }

    func body(content: Content) -> some View {
        content
            .environment(\.locale, resolvedLocale)
            .onChange(of: appModel.appAppearance, initial: true) { _, next in
                MacAppearanceApplier.apply(next)
            }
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
    var pairRequest = 0
    var pairDeviceRequest = 0
    var toggleTerminalRequest = 0
    var newTerminalTabRequest = 0
    var openInSplitRequest = 0
    var toggleVoiceInputRequest = 0
    var showQuotasRequest = 0
    var showPersonalRequest = 0
    /// Coco owns the main window: Corral's coding commands and shortcuts are
    /// absent until the user returns to the coding workspace.
    var isCocoPresented = false
    /// Mirrors the connected host's Coco feature toggle (default OFF).
    var isCocoEnabled = false
    var copyDiagnosticsRequest = 0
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

/// Command-key shortcuts for CorralMac; physical Control combinations and
/// unclaimed Command combinations in Agent TUI panes go to the agent.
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
            if !center.isCocoPresented {
                Button("mac.settings.open") { openWindow(id: "settings") }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        CommandGroup(replacing: .newItem) {
            if !center.isCocoPresented {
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
                if !MacHostCommand.isSandboxed {
                    Button("mac.pair_device.menu") { center.pairDeviceRequest += 1 }
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                }
            }
        }
        CommandGroup(after: .textEditing) {
            if !center.isCocoPresented {
                Button("mac.search.title") { center.searchRequest += 1 }
                    .keyboardShortcut("f", modifiers: .command)
            }
        }
        if !center.isCocoPresented {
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
                    .keyboardShortcut("p", modifiers: .command)
                    .disabled(!center.hasFocusedPane || !center.canCreateSession)
                if VoiceInputPluginRegistry.shared.isEnabled {
                    Button("voice.input.toggle") { center.toggleVoiceInputRequest += 1 }
                        .keyboardShortcut("i", modifiers: .command)
                        .disabled(!center.hasFocusedPane)
                }
            }
        }
        CommandGroup(after: .toolbar) {
            if !center.isCocoPresented {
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
            }
            if center.isCocoEnabled {
                Button("personal.title") { center.showPersonalRequest += 1 }
                    .keyboardShortcut("j", modifiers: .command)
            }
            if center.isCocoPresented, VoiceInputPluginRegistry.shared.isEnabled {
                Button("voice.input.toggle") { center.toggleVoiceInputRequest += 1 }
                    .keyboardShortcut("i", modifiers: .command)
            }
            if !center.isCocoPresented {
                Button("quotas.title") { center.showQuotasRequest += 1 }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(!center.canShowQuotas)
            }
        }
        if !center.isCocoPresented {
            SidebarCommands()
        }
        CommandGroup(after: .help) {
            if !center.isCocoPresented {
                Divider()
                Button("mac.help.copy_diagnostics") { center.copyDiagnosticsRequest += 1 }
            }
        }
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
