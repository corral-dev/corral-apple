import AppKit
import Observation
import SwiftUI
import UserNotifications

/// Isolated observable owner for the active settings category and window
/// visibility (shared between the main window's deep-link requests and the
/// dedicated `Window(id: "settings")` scene).
@MainActor
@Observable
final class MacSettingsState {
    private static let storageKey = "corral.mac.settingsPane"

    var isVisible = false
    @ObservationIgnored weak var window: NSWindow?
    var pane: MacSettingsPane {
        didSet {
            guard pane != oldValue else { return }
            UserDefaults.standard.set(pane.rawValue, forKey: Self.storageKey)
        }
    }

    init() {
        #if DEBUG
        if let forced = Self.debugInitialPane() {
            pane = forced
            return
        }
        #endif
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        pane = MacSettingsPane(rawValue: raw) ?? .general
    }

    #if DEBUG
    private static func debugInitialPane() -> MacSettingsPane? {
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-CorralInspectSettingsPane"), idx + 1 < args.count {
            return MacSettingsPane(rawValue: args[idx + 1].lowercased())
        }
        return nil
    }
    #endif
}

enum MacSettingsPane: String, CaseIterable, Identifiable {
    case general
    case account
    case notifications
    case machines
    case runtimes
    case plugins

    var id: String { rawValue }

    @MainActor
    static var visibleCases: [MacSettingsPane] {
        if AccountPluginRegistry.shared.isAvailable {
            return [.general, .account, .notifications, .machines, .runtimes, .plugins]
        }
        return [.general, .notifications, .machines, .runtimes, .plugins]
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .general: "mac.settings.general"
        case .account: "settings.account"
        case .notifications: "settings.notifications"
        case .machines: "nav.hosts"
        case .runtimes: "settings.runtimes"
        case .plugins: "settings.plugins"
        }
    }

    var windowTitle: String {
        switch self {
        case .general: String(localized: "mac.settings.general")
        case .account: String(localized: "settings.account")
        case .notifications: String(localized: "settings.notifications")
        case .machines: String(localized: "nav.hosts")
        case .runtimes: String(localized: "settings.runtimes")
        case .plugins: String(localized: "settings.plugins")
        }
    }

    var sidebarIcon: Image {
        switch self {
        case .general: Image(systemName: "gearshape")
        case .account: Image(systemName: "person.crop.circle")
        case .notifications: Image(systemName: "bell")
        case .machines: Image(systemName: "desktopcomputer")
        case .runtimes: Image(systemName: "cpu")
        case .plugins: Image(systemName: "puzzlepiece.extension")
        }
    }
}

/// Left category list for full-window settings, anchored by a quiet bottom brand footer.
struct MacSettingsSidebar: View {
    @Bindable var state: MacSettingsState
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        List(MacSettingsPane.visibleCases, selection: $state.pane) { pane in
            let isSelected = state.pane == pane
            HStack(spacing: 9 * interfaceScale) {
                pane.sidebarIcon
                    .symbolRenderingMode(.hierarchical)
                    .interfaceFont(.body.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Palette.accent : Palette.inkSecondary)
                    .frame(width: 18 * interfaceScale, alignment: .center)
                    .accessibilityHidden(true)

                Text(pane.titleKey)
                    .interfaceFont(.body.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Palette.inkHeading : Palette.inkPrimary)
                    .lineLimit(1)
            }
            .padding(.vertical, 4 * interfaceScale)
            .background(NativeSidebarSelection(isSelected: isSelected))
            .tag(pane)
        }
        .listStyle(.sidebar)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            MacSettingsSidebarFooter()
        }
        .toolbar(removing: .sidebarToggle)
    }
}

/// Centered elevated-card settings detail canvas.
/// Uses `.scrollBounceBehavior(.basedOnSize)` so compact panes stay static while
/// taller panes (`Plugins` or zoomed layouts) scroll cleanly without clipping.
struct MacSettingsDetail: View {
    let state: MacSettingsState

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            MacSettingsSurface.canvas(for: colorScheme)
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16 * interfaceScale) {
                    paneContent
                }
                .frame(maxWidth: 620 * interfaceScale, alignment: .leading)
                .padding(.horizontal, 26 * interfaceScale)
                .padding(.top, 2 * interfaceScale)
                .padding(.bottom, 22 * interfaceScale)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private var paneContent: some View {
        switch state.pane {
        case .general:
            MacGeneralSettings()
        case .account:
            if AccountPluginRegistry.shared.isAvailable {
                MacSettingsPageHeader("settings.account")
                AccountPluginRegistry.shared.plugin.makeAccountSettingsView()
            } else {
                MacGeneralSettings()
            }
        case .notifications:
            MacNotificationSettings()
        case .machines:
            MacMachinesSettings()
        case .runtimes:
            MacRuntimesSettings(isActive: state.isVisible)
        case .plugins:
            MacPluginsSettings(isActive: state.isVisible)
        }
    }
}

/// Dedicated spacious `NavigationSplitView` settings window (`Window(id: "settings")`).
struct MacSettingsView: View {
    let state: MacSettingsState

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSettingsSidebar(state: state)
                .navigationSplitViewColumnWidth(
                    min: 192 * interfaceScale,
                    ideal: 210 * interfaceScale,
                    max: 244 * interfaceScale
                )
        } detail: {
            MacSettingsDetail(state: state)
                .tint(Palette.accent)
                .navigationTitle("")
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacSettingsSurface.canvas(for: colorScheme))
        .background {
            Group {
                MacSettingsWindowAnchor(state: state, title: state.pane.windowTitle)
                Button("") { dismissWindow(id: "settings") }
                    .keyboardShortcut(.escape, modifiers: [])
                Button("") { dismissWindow(id: "settings") }
                    .keyboardShortcut("w", modifiers: .command)
            }
            .hidden()
        }
        .onAppear { state.isVisible = true }
        .onDisappear {
            state.isVisible = false
            state.window = nil
        }
    }
}

private struct MacSettingsWindowAnchor: NSViewRepresentable {
    let state: MacSettingsState
    let title: String

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.state = state
        view.desiredTitle = title
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.state = state
        nsView.desiredTitle = title
        nsView.syncWindow()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.clearWindow()
    }

    final class AnchorView: NSView {
        weak var state: MacSettingsState?
        var desiredTitle = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindow()
        }

        func syncWindow() {
            guard let window else { return }
            state?.window = window
            let targetTitle = desiredTitle
            // Apply after SwiftUI's `.navigationTitle("")` pass so the toolbar stays
            // visually clean while Mission Control, Window menu, and AX see the pane title.
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                if window.titleVisibility != .hidden {
                    window.titleVisibility = .hidden
                }
                if window.titlebarSeparatorStyle != .none {
                    window.titlebarSeparatorStyle = .none
                }
                if !targetTitle.isEmpty && window.title != targetTitle {
                    window.title = targetTitle
                }
            }
        }

        func clearWindow() {
            if state?.window === window {
                state?.window = nil
            }
        }
    }
}

// MARK: - 1. General Pane (Visual Appearance / Display / Sessions / Updates)

private struct MacGeneralSettings: View {
    var body: some View {
        MacSettingsPageHeader("mac.settings.general")
        MacDisplaySettingsSection()
        MacSessionBehaviorSection()
        #if CORRAL_DIRECT_DOWNLOAD
        MacUpdateSettings()
        #endif
    }
}

private struct MacDisplaySettingsSection: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        @Bindable var model = appModel
        MacSettingsCard("settings.display") {
            MacAppearancePreviewStrip(selection: $model.appAppearance)

            MacSettingsDivider()

            MacSettingsRow {
                MacSettingsRowLabel(title: "settings.language")
            } trailing: {
                Picker("", selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .labelsHidden()
                .frame(width: 156 * interfaceScale, alignment: .trailing)
                .accessibilityLabel(Text("settings.language"))
            }

            MacSettingsDivider()

            MacZoomPickerRow()

            MacSettingsDivider()

            MacSettingsRow {
                MacSettingsRowLabel(title: "settings.session_text_size")
            } trailing: {
                Picker("", selection: $model.sessionTextSize) {
                    ForEach(SessionTextSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .labelsHidden()
                .frame(width: 156 * interfaceScale, alignment: .trailing)
                .accessibilityLabel(Text("settings.session_text_size"))
            }
        }
    }
}

private struct MacSessionBehaviorSection: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @AppStorage(MacWorkspace.newSessionModeKey) private var newSessionMode = MacWorkspace.PaneMode.chat
    @AppStorage(MacSessionHoverPreviewController.enabledPreferenceKey)
    private var sessionHoverPreviewEnabled = MacSessionHoverPreviewController.defaultEnabled

    var body: some View {
        @Bindable var model = appModel
        MacSettingsCard("settings.sessions") {
            MacSettingsRow {
                MacSettingsRowLabel(title: "mac.settings.new_session_view")
            } trailing: {
                Picker("", selection: $newSessionMode) {
                    Text("mac.pane.chat").tag(MacWorkspace.PaneMode.chat)
                    Text("mac.pane.terminal").tag(MacWorkspace.PaneMode.terminal)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 184 * interfaceScale)
                .accessibilityLabel(Text("mac.settings.new_session_view"))
            }
            .help(Text("mac.settings.new_session_view.help"))

            MacSettingsDivider()

            MacSettingsToggleRow(
                title: "mac.settings.session_hover_preview",
                subtitle: "mac.settings.session_hover_preview.subtitle",
                isOn: $sessionHoverPreviewEnabled
            )

            MacSettingsDivider()

            MacSettingsToggleRow(
                title: "settings.show_agent_activity",
                subtitle: "settings.show_agent_activity.subtitle",
                isOn: $model.showAgentActivity
            )

            MacSettingsDivider()

            MacSettingsToggleRow(
                title: "settings.auto_collapse_turns",
                subtitle: "settings.auto_collapse_turns.subtitle",
                isOn: $model.autoCollapseCompletedTurns
            )

            MacSettingsDivider()

            MacSettingsToggleRow(
                title: "settings.coco.toggle",
                subtitle: "settings.coco.subtitle",
                isOn: Binding(
                    get: { appModel.hostCapabilities.cocoEnabled },
                    set: { newValue in
                        guard let client = appModel.client else { return }
                        Task {
                            _ = try? await client.setCocoEnabled(newValue)
                        }
                    }
                ),
                disabled: appModel.client == nil
            )
        }
    }
}

private struct MacZoomPickerRow: View {
    @Environment(MacInterfaceZoom.self) private var zoom
    @Environment(\.interfaceScale) private var interfaceScale

    private static let percentages = Array(
        stride(from: MacInterfaceZoom.minimum, through: MacInterfaceZoom.maximum, by: MacInterfaceZoom.step)
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacSettingsRow {
                MacSettingsRowLabel(title: "mac.zoom.size")
            } trailing: {
                Picker("", selection: Binding(
                    get: { zoom.percentage }, set: { zoom.setPercentage($0) }
                )) {
                    ForEach(Self.percentages, id: \.self) { percentage in
                        Text(verbatim: "\(percentage)%")
                            .monospacedDigit()
                            .tag(percentage)
                    }
                }
                .labelsHidden()
                .frame(width: 156 * interfaceScale, alignment: .trailing)
                .accessibilityLabel(Text("mac.zoom.size"))
            }

            if zoom.persistenceFailed {
                Text("mac.zoom.save_failed")
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.danger)
                    .padding(.horizontal, 16 * interfaceScale)
                    .padding(.bottom, 10 * interfaceScale)
            }
        }
    }
}

// MARK: - 2. Notifications Pane (Conditional Disclosure & Acoustic Chime Selector)

private struct MacNotificationSettings: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.scenePhase) private var scenePhase
    @State private var notifications = MacNotifications.shared

    var body: some View {
        Group {
            MacSettingsPageHeader("settings.notifications")

            MacSettingsCard {
                MacSettingsToggleRow(
                    title: "settings.notifications.allow",
                    isOn: Binding(
                        get: { notifications.enabled },
                        set: { value in Task { await notifications.setEnabled(value) } }
                    )
                )

                if notifications.authorization == .denied {
                    MacSettingsDivider()
                    MacSettingsRow {
                        HStack(alignment: .center, spacing: 8 * interfaceScale) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .interfaceFont(.subheadline)
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text("settings.notifications.denied")
                                .interfaceFont(.caption)
                                .foregroundStyle(Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        MacSettingsPillButton(title: "action.open_settings", role: .subtle) {
                            notifications.openSystemSettings()
                        }
                    }
                } else if notifications.authorization == .notDetermined && notifications.enabled {
                    MacSettingsDivider()
                    MacSettingsRow {
                        MacSettingsRowLabel(title: "settings.notifications.system_permission")
                    } trailing: {
                        MacSettingsPillButton(title: "settings.notifications.enable", role: .primary) {
                            Task { await notifications.setEnabled(true) }
                        }
                    }
                }

                if let failure = notifications.failure {
                    MacSettingsDivider()
                    Text(verbatim: failure)
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.danger)
                        .padding(.horizontal, 16 * interfaceScale)
                        .padding(.vertical, 10 * interfaceScale)
                }
            }

            if notifications.enabled {
                MacSettingsCard("settings.notifications.events") {
                    MacSettingsToggleRow(
                        title: "settings.notifications.waiting",
                        subtitle: "settings.notifications.waiting.detail",
                        isOn: $notifications.waiting
                    )
                    MacSettingsDivider()
                    MacSettingsToggleRow(
                        title: "settings.notifications.completed",
                        subtitle: "settings.notifications.completed.detail",
                        isOn: $notifications.completed
                    )
                    MacSettingsDivider()
                    MacSettingsToggleRow(
                        title: "settings.notifications.aborted",
                        subtitle: "settings.notifications.aborted.detail",
                        isOn: $notifications.aborted
                    )
                    MacSettingsDivider()
                    MacSettingsToggleRow(
                        title: "settings.notifications.transient",
                        subtitle: "settings.notifications.transient.detail",
                        isOn: $notifications.transient
                    )
                    if appModel.hostCapabilities.hasSubswapPlugin {
                        MacSettingsDivider()
                        MacSettingsToggleRow(
                            title: "settings.notifications.quota_recovered",
                            subtitle: "settings.notifications.quota_recovered.detail",
                            isOn: $notifications.quotaRecovered
                        )
                    }
                }

                MacSettingsCard("settings.notifications.sound") {
                    NotificationSoundPicker()
                } footer: {
                    MacSettingsSectionFooter("settings.notifications.sound.footer")
                }
            } else {
                Text("settings.notifications.paused")
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.inkTertiary)
                    .padding(.horizontal, 4 * interfaceScale)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: notifications.enabled)
        .task { await notifications.refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await notifications.refreshAuthorization() } }
        }
    }
}

// MARK: - 3. Machines Pane (Hero Machine Card / Pairing / Security)

private struct MacMachinesSettings: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedHostID: String?
    @State private var customName = ""
    @State private var loadedHostIDForName: String?
    @State private var fingerprint = ""
    @State private var copiedFingerprint = false
    @State private var confirmUnpair = false

    private var selectedHost: HostInfo? {
        appModel.hosts.first { $0.hostID == selectedHostID } ?? appModel.hosts.first
    }

    private var abbreviatedFingerprint: String {
        guard fingerprint.count > 16 else { return fingerprint }
        return "\(fingerprint.prefix(8))…\(fingerprint.suffix(8))"
    }

    var body: some View {
        Group {
            MacSettingsPageHeader("nav.hosts") {
                if !appModel.hosts.isEmpty {
                    MacSettingsPillButton(
                        title: "mac.pair_machine",
                        systemImage: "plus",
                        role: .primary
                    ) {
                        commands.pairRequest += 1
                    }
                }
            }

            if appModel.hosts.isEmpty {
                MacSettingsCard {
                    ContentUnavailableView {
                        Label("hosts.empty.title", systemImage: "desktopcomputer")
                    } description: {
                        Text("hosts.welcome.subtitle")
                    } actions: {
                        Button("mac.pair_machine") { commands.pairRequest += 1 }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28 * interfaceScale)
                }
            } else {
                if appModel.hosts.count > 1 {
                    MacSettingsCard {
                        MacSettingsRow {
                            MacSettingsRowLabel(title: "mac.settings.machine")
                        } trailing: {
                            Picker("", selection: Binding(
                                get: { selectedHost?.hostID ?? "" },
                                set: { nextID in
                                    persistCustomNameIfNeeded()
                                    selectedHostID = nextID
                                }
                            )) {
                                ForEach(appModel.hosts) { host in
                                    Text(verbatim: host.displayName).tag(host.hostID)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 180 * interfaceScale, alignment: .trailing)
                            .accessibilityLabel(Text("mac.settings.machine"))
                        }
                    }
                }

                if let host = selectedHost {
                    let connected = appModel.isConnected(to: host)
                    let trimmedCustom = customName.trimmingCharacters(in: .whitespacesAndNewlines)

                    // Hero Machine Identity Card
                    MacSettingsCard {
                        HStack(alignment: .center, spacing: 14 * interfaceScale) {
                            MacSettingsIconWell(
                                symbol: "desktopcomputer",
                                tint: connected ? Palette.accent : Palette.inkSecondary,
                                fill: connected
                                    ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.11)
                                    : MacSettingsSurface.subtleWell(for: colorScheme),
                                size: 42,
                                cornerRadius: 11
                            )

                            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                                Text(verbatim: host.displayName)
                                    .interfaceFont(.headline.weight(.semibold))
                                    .foregroundStyle(Palette.inkHeading)
                                    .lineLimit(1)

                                if !trimmedCustom.isEmpty {
                                    Text("hosts.custom_name.default_value \(host.name)")
                                        .interfaceFont(.caption)
                                        .foregroundStyle(Palette.inkSecondary)
                                        .lineLimit(1)
                                } else {
                                    Text(verbatim: host.name)
                                        .interfaceFont(.caption)
                                        .foregroundStyle(Palette.inkTertiary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MacSettingsStatusPill(
                                title: connected ? "settings.machine.status_connected" : "settings.machine.status_standby",
                                foreground: connected ? Palette.accent : Palette.inkSecondary,
                                background: connected
                                    ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.11)
                                    : MacSettingsSurface.subtleWell(for: colorScheme),
                                dotColor: connected ? Palette.accent : Palette.inkTertiary
                            )
                        }
                        .padding(.horizontal, 16 * interfaceScale)
                        .padding(.vertical, 14 * interfaceScale)

                        MacSettingsDivider()

                        MacSettingsRow {
                            MacSettingsRowLabel(title: "hosts.custom_name")
                        } trailing: {
                            ZStack(alignment: .trailing) {
                                TextField(
                                    "",
                                    text: $customName,
                                    prompt: Text(verbatim: host.name)
                                )
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.leading)
                                .frame(width: 220 * interfaceScale)
                                .autocorrectionDisabled()
                                .onSubmit { persistCustomNameIfNeeded() }

                                if !trimmedCustom.isEmpty {
                                    Button {
                                        customName = ""
                                        saveCustomName(host, value: "")
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .interfaceFont(.caption)
                                            .foregroundStyle(Palette.inkTertiary)
                                            .padding(.trailing, 6 * interfaceScale)
                                    }
                                    .buttonStyle(.plain)
                                    .help(Text("hosts.custom_name.default_value \(host.name)"))
                                }
                            }
                        }
                    }

                    // Pairing Card (Phone / iPad QR pairing; top-right button owns adding another machine)
                    if !MacHostCommand.isSandboxed {
                        MacSettingsCard("settings.machine.pairing") {
                            MacSettingsRow {
                                MacSettingsRowLabel(title: "mac.pair_device.title")
                            } trailing: {
                                MacSettingsPillButton(
                                    title: "mac.pair_device.button",
                                    systemImage: "qrcode",
                                    role: .subtle
                                ) {
                                    commands.pairDeviceRequest += 1
                                }
                            }
                        }
                    }

                    // Security & Unpair Card
                    MacSettingsCard("settings.machine.security") {
                        MacSettingsRow {
                            MacSettingsRowLabel(title: "mac.settings.device_fingerprint")
                        } trailing: {
                            fingerprintCopyChip
                        }

                        MacSettingsDivider()

                        MacSettingsRow {
                            MacSettingsRowLabel(
                                title: "hosts.unpair",
                                subtitle: "settings.machine.unpair_detail"
                            )
                        } trailing: {
                            MacSettingsPillButton(title: "hosts.unpair", role: .destructive) {
                                confirmUnpair = true
                            }
                        }
                    } footer: {
                        MacSettingsSectionFooter("settings.machine.fingerprint_footer")
                    }
                    .confirmationDialog("settings.unpair_confirm.title", isPresented: $confirmUnpair, titleVisibility: .visible) {
                        Button("hosts.unpair", role: .destructive) {
                            appModel.removeHost(host)
                            selectedHostID = appModel.hosts.first?.hostID
                        }
                        Button("action.cancel", role: .cancel) {}
                    } message: {
                        Text("settings.unpair_confirm.message")
                    }
                }
            }
        }
        .task(id: selectedHost?.hostID) {
            if fingerprint.isEmpty {
                fingerprint = Self.loadDeviceFingerprint()
            }
            loadedHostIDForName = selectedHost?.hostID
            customName = selectedHost?.customName ?? ""
        }
        .onChange(of: customName) { _, next in
            guard let host = selectedHost, host.hostID == loadedHostIDForName else { return }
            saveCustomName(host, value: next)
        }
        .onDisappear {
            persistCustomNameIfNeeded()
        }
    }

    @State private var fingerprintHovered = false

    @ViewBuilder
    private var fingerprintCopyChip: some View {
        let shape = RoundedRectangle(cornerRadius: 7.5 * interfaceScale, style: .continuous)
        if fingerprint.isEmpty {
            Text(verbatim: "…")
                .interfaceFont(.caption.monospaced())
                .foregroundStyle(Palette.inkTertiary)
        } else {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fingerprint, forType: .string)
                withAnimation(.easeOut(duration: 0.14)) {
                    copiedFingerprint = true
                }
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    withAnimation(.easeOut(duration: 0.18)) {
                        copiedFingerprint = false
                    }
                }
            } label: {
                HStack(spacing: 7 * interfaceScale) {
                    Image(systemName: copiedFingerprint ? "checkmark" : "key.horizontal")
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(copiedFingerprint ? Palette.accent : Palette.inkTertiary)
                    Text(verbatim: copiedFingerprint ? String(localized: "action.copied") : abbreviatedFingerprint)
                        .interfaceFont(copiedFingerprint ? .caption.weight(.medium) : .caption.monospaced())
                        .foregroundStyle(copiedFingerprint ? Palette.accent : Palette.inkPrimary)
                    if !copiedFingerprint {
                        Image(systemName: "doc.on.doc")
                            .interfaceFont(.caption2)
                            .foregroundStyle(fingerprintHovered ? Palette.inkPrimary : Palette.inkTertiary)
                    }
                }
                .padding(.horizontal, 10 * interfaceScale)
                .padding(.vertical, 5.5 * interfaceScale)
                .background(
                    shape.fill(
                        copiedFingerprint
                            ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                            : (fingerprintHovered
                                ? MacSettingsSurface.subtleWellHover(for: colorScheme)
                                : MacSettingsSurface.subtleWell(for: colorScheme))
                    )
                )
                .overlay(
                    shape.strokeBorder(
                        copiedFingerprint
                            ? Palette.accent.opacity(0.35)
                            : MacSettingsSurface.subtleHairline(for: colorScheme),
                        lineWidth: 0.5
                    )
                )
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    fingerprintHovered = hovering
                }
            }
            .help(fingerprint)
            .accessibilityLabel(Text("action.copy"))
            .fixedSize()
        }
    }

    private static var cachedFingerprint: String?

    private static func loadDeviceFingerprint() -> String {
        if let cachedFingerprint { return cachedFingerprint }
        let hex = (try? HostStore.shared.devicePublicKeyHex()) ?? ""
        if !hex.isEmpty { cachedFingerprint = hex }
        return hex
    }

    private func persistCustomNameIfNeeded() {
        guard let id = loadedHostIDForName,
              let host = appModel.hosts.first(where: { $0.hostID == id }) else { return }
        saveCustomName(host, value: customName)
    }

    private func saveCustomName(_ host: HostInfo, value: String) {
        let currentStored = HostStore.shared.host(for: host.hostID)?.customName ?? ""
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard currentStored != trimmed else { return }
        HostStore.shared.setCustomName(hostID: host.hostID, name: trimmed)
        appModel.refreshHosts()
    }
}
