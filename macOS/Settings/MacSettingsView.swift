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
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? ""
        pane = MacSettingsPane(rawValue: raw) ?? .general
    }
}

enum MacSettingsPane: String, CaseIterable, Identifiable {
    case general
    case account
    case notifications
    case machines
    case plugins

    var id: String { rawValue }

    @MainActor
    static var visibleCases: [MacSettingsPane] {
        if AccountPluginRegistry.shared.isAvailable {
            return [.general, .account, .notifications, .machines, .plugins]
        }
        return [.general, .notifications, .machines, .plugins]
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .general: "mac.settings.general"
        case .account: "settings.account"
        case .notifications: "settings.notifications"
        case .machines: "nav.hosts"
        case .plugins: "settings.plugins"
        }
    }

    @ViewBuilder
    var sidebarLabel: some View {
        switch self {
        case .general: Label("mac.settings.general", systemImage: "gearshape")
        case .account: Label("settings.account", systemImage: "person.crop.circle")
        case .notifications: Label("settings.notifications", systemImage: "bell.badge")
        case .machines: Label("nav.hosts", systemImage: "desktopcomputer")
        case .plugins: Label("settings.plugins", systemImage: "puzzlepiece.extension")
        }
    }
}

/// Left category list for full-window settings.
struct MacSettingsSidebar: View {
    @Bindable var state: MacSettingsState

    var body: some View {
        List(MacSettingsPane.visibleCases, selection: $state.pane) { pane in
            pane.sidebarLabel
                .symbolRenderingMode(.hierarchical)
                .padding(.vertical, 3)
                .background(NativeSidebarSelection(isSelected: state.pane == pane))
                .tag(pane)
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)
    }
}

/// Centered grouped-Form settings detail view.
/// Uses `.scrollBounceBehavior(.basedOnSize)` so compact panes stay static while
/// multi-section panes (`Plugins` or zoomed layouts) scroll cleanly without clipping.
struct MacSettingsDetail: View {
    let state: MacSettingsState

    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        ScrollView {
            paneContent
                .scrollContentBackground(.hidden)
                .frame(maxWidth: 680 * interfaceScale)
                .padding(.horizontal, 10 * interfaceScale)
                .padding(.vertical, 8 * interfaceScale)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.windowBackgroundColor))
    }

    @ViewBuilder
    private var paneContent: some View {
        switch state.pane {
        case .general:
            MacGeneralSettings()
        case .account:
            if AccountPluginRegistry.shared.isAvailable {
                AccountPluginRegistry.shared.plugin.makeAccountSettingsView()
            } else {
                MacGeneralSettings()
            }
        case .notifications:
            MacNotificationSettings()
        case .machines:
            MacMachinesSettings()
        case .plugins:
            MacPluginsSettings(isActive: state.isVisible)
        }
    }
}

/// Dedicated spacious `NavigationSplitView` settings window (`Window(id: "settings")`).
struct MacSettingsView: View {
    let state: MacSettingsState

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSettingsSidebar(state: state)
                .navigationSplitViewColumnWidth(
                    min: 192 * interfaceScale,
                    ideal: 218 * interfaceScale,
                    max: 252 * interfaceScale
                )
        } detail: {
            MacSettingsDetail(state: state)
                .tint(Palette.accent)
                .navigationTitle(state.pane.titleKey)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.windowBackgroundColor))
        .background {
            Group {
                MacSettingsWindowAnchor(state: state)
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

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.state = state
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.state = state
        nsView.syncWindow()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.clearWindow()
    }

    final class AnchorView: NSView {
        weak var state: MacSettingsState?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindow()
        }

        func syncWindow() {
            if let window {
                state?.window = window
            }
        }

        func clearWindow() {
            if state?.window === window {
                state?.window = nil
            }
        }
    }
}

// MARK: - 1. General Pane (Appearance & Display / Sessions / Updates / About)

private struct MacGeneralSettings: View {
    var body: some View {
        Form {
            MacDisplaySettingsSection()
            MacSessionBehaviorSection()
            #if CORRAL_DIRECT_DOWNLOAD
            MacUpdateSettings()
            #endif
            Section {
                MacSettingsAboutRow()
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }
}

private struct MacDisplaySettingsSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var model = appModel
        Section {
            Picker("settings.appearance", selection: $model.appAppearance) {
                ForEach(AppAppearance.allCases) { appearance in
                    Text(appearance.title).tag(appearance)
                }
            }
            .pickerStyle(.segmented)

            Picker("settings.language", selection: $model.appLanguage) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.title).tag(language)
                }
            }

            MacZoomPickerRow()

            Picker("settings.session_text_size", selection: $model.sessionTextSize) {
                ForEach(SessionTextSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
        } header: {
            Text("settings.display")
                .font(.footnote.weight(.medium))
                .textCase(nil)
        }
    }
}

private struct MacSessionBehaviorSection: View {
    @Environment(AppModel.self) private var appModel
    @AppStorage(MacWorkspace.newSessionModeKey) private var newSessionMode = MacWorkspace.PaneMode.chat

    var body: some View {
        @Bindable var model = appModel
        Section {
            Picker("mac.settings.new_session_view", selection: $newSessionMode) {
                Text("mac.pane.chat").tag(MacWorkspace.PaneMode.chat)
                Text("mac.pane.terminal").tag(MacWorkspace.PaneMode.terminal)
            }
            .pickerStyle(.segmented)
            .help(Text("mac.settings.new_session_view.help"))

            Toggle(isOn: $model.showAgentActivity) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.show_agent_activity")
                    Text("settings.show_agent_activity.subtitle")
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle(isOn: $model.autoCollapseCompletedTurns) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.auto_collapse_turns")
                    Text("settings.auto_collapse_turns.subtitle")
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle(isOn: Binding(
                get: { appModel.hostCapabilities.cocoEnabled },
                set: { newValue in
                    guard let client = appModel.client else { return }
                    Task {
                        _ = try? await client.setCocoEnabled(newValue)
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.coco.toggle")
                    Text("settings.coco.subtitle")
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(appModel.client == nil)
        } header: {
            Text("settings.sessions")
                .font(.footnote.weight(.medium))
                .textCase(nil)
        }
    }
}

private struct MacZoomPickerRow: View {
    @Environment(MacInterfaceZoom.self) private var zoom

    private static let percentages = Array(
        stride(from: MacInterfaceZoom.minimum, through: MacInterfaceZoom.maximum, by: MacInterfaceZoom.step)
    )

    var body: some View {
        Picker("mac.zoom.size", selection: Binding(
            get: { zoom.percentage }, set: { zoom.setPercentage($0) }
        )) {
            ForEach(Self.percentages, id: \.self) { percentage in
                Text(verbatim: "\(percentage)%")
                    .monospacedDigit()
                    .tag(percentage)
            }
        }
        if zoom.persistenceFailed {
            Text("mac.zoom.save_failed").foregroundStyle(.red)
        }
    }
}

// MARK: - 2. Notifications Pane (Master Switch / Explained Events / Interactive Sound Preview)

private struct MacNotificationSettings: View {
    @Environment(AppModel.self) private var appModel
    @State private var notifications = MacNotifications.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Toggle("settings.notifications", isOn: Binding(
                    get: { notifications.enabled },
                    set: { value in Task { await notifications.setEnabled(value) } }
                ))

                if notifications.authorization == .denied {
                    LabeledContent {
                        Button("action.open_settings") { notifications.openSystemSettings() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } label: {
                        Label {
                            Text("settings.notifications.denied")
                                .interfaceFont(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                } else if notifications.authorization == .notDetermined && notifications.enabled {
                    LabeledContent("settings.notifications.system_permission") {
                        Button("settings.notifications.enable") {
                            Task { await notifications.setEnabled(true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if let failure = notifications.failure {
                    Text(verbatim: failure)
                        .interfaceFont(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                eventToggle(
                    title: "settings.notifications.waiting",
                    detail: "settings.notifications.waiting.detail",
                    isOn: $notifications.waiting
                )
                eventToggle(
                    title: "settings.notifications.completed",
                    detail: "settings.notifications.completed.detail",
                    isOn: $notifications.completed
                )
                eventToggle(
                    title: "settings.notifications.aborted",
                    detail: "settings.notifications.aborted.detail",
                    isOn: $notifications.aborted
                )
                eventToggle(
                    title: "settings.notifications.transient",
                    detail: "settings.notifications.transient.detail",
                    isOn: $notifications.transient
                )
                if appModel.hostCapabilities.hasSubswapPlugin {
                    eventToggle(
                        title: "settings.notifications.quota_recovered",
                        detail: "settings.notifications.quota_recovered.detail",
                        isOn: $notifications.quotaRecovered
                    )
                }
            } header: {
                Text("settings.notifications.events")
                    .font(.footnote.weight(.medium))
                    .textCase(nil)
            }
            .disabled(!notifications.enabled)

            Section {
                NotificationSoundPicker()
            }
            .disabled(!notifications.enabled)
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .task { await notifications.refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await notifications.refreshAuthorization() } }
        }
    }

    private func eventToggle(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 3. Machines Pane (Live Auto-Saved Nickname / Connection Status / Key Verification)

private struct MacMachinesSettings: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var selectedHostID: String?
    @State private var customName = ""
    @State private var loadedHostIDForName: String?
    @State private var fingerprint = ""
    @State private var copiedFingerprint = false
    @State private var confirmUnpair = false

    private var selectedHost: HostInfo? {
        appModel.hosts.first { $0.hostID == selectedHostID } ?? appModel.hosts.first
    }

    var body: some View {
        Form {
            if appModel.hosts.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("hosts.empty.title", systemImage: "desktopcomputer")
                    } description: {
                        Text("hosts.welcome.subtitle")
                    } actions: {
                        Button("mac.pair_machine") { commands.pairRequest += 1 }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16 * interfaceScale)
                }
            } else {
                Section {
                    if appModel.hosts.count > 1 {
                        Picker("mac.settings.machine", selection: Binding(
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
                    }

                    if let host = selectedHost {
                        let connected = appModel.isConnected(to: host)
                        LabeledContent("settings.machine.status") {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(connected ? Palette.accent : Color.secondary.opacity(0.45))
                                    .frame(width: 7, height: 7)
                                Text(connected ? "settings.machine.status_connected" : "settings.machine.status_standby")
                                    .foregroundStyle(connected ? .primary : .secondary)
                            }
                        }

                        LabeledContent("hosts.custom_name") {
                            HStack(spacing: 6) {
                                TextField(
                                    "",
                                    text: $customName,
                                    prompt: Text(verbatim: host.name)
                                )
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: 220 * interfaceScale)
                                .autocorrectionDisabled()
                                .onSubmit { persistCustomNameIfNeeded() }

                                if !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Button {
                                        customName = ""
                                        saveCustomName(host, value: "")
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.tertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(Text("hosts.custom_name.default_value \(host.name)"))
                                }
                            }
                        }
                    }

                    LabeledContent("settings.machine.add_another") {
                        Button("mac.pair_machine") { commands.pairRequest += 1 }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    if !MacHostCommand.isSandboxed {
                        LabeledContent("mac.pair_device.title") {
                            Button("mac.pair_device.button") { commands.pairDeviceRequest += 1 }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                } header: {
                    Text("mac.settings.machine")
                        .font(.footnote.weight(.medium))
                        .textCase(nil)
                } footer: {
                    if let host = selectedHost,
                       !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("hosts.custom_name.default_value \(host.name)")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let host = selectedHost {
                    Section {
                        HStack(alignment: .center, spacing: Space.sm) {
                            Image(systemName: "key.horizontal")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(verbatim: fingerprint.isEmpty ? "…" : fingerprint)
                                .interfaceFont(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Space.sm)
                            if !fingerprint.isEmpty {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(fingerprint, forType: .string)
                                    copiedFingerprint = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedFingerprint = false
                                    }
                                } label: {
                                    Label(
                                        copiedFingerprint ? "action.copied" : "action.copy",
                                        systemImage: copiedFingerprint ? "checkmark" : "doc.on.doc"
                                    )
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize()
                            }
                        }
                    } header: {
                        Text("mac.settings.device_fingerprint")
                            .font(.footnote.weight(.medium))
                            .textCase(nil)
                    } footer: {
                        Text("settings.machine.fingerprint_footer")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section {
                        LabeledContent {
                            Button("hosts.unpair", role: .destructive) { confirmUnpair = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(.red)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: host.displayName)
                                    .fontWeight(.medium)
                                Text("settings.machine.unpair_detail")
                                    .interfaceFont(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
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
        .formStyle(.grouped)
        .toggleStyle(.switch)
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

// MARK: - About Card

private struct MacSettingsAboutRow: View {
    #if CORRAL_DIRECT_DOWNLOAD
    @State private var updater = MacUpdater.shared
    #endif
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interfaceFrame(width: 36, height: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Corral")
                    .fontWeight(.semibold)
                if Self.appBuild.isEmpty {
                    Text(verbatim: Self.appVersion)
                        .interfaceFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text("mac.about.version \(Self.appVersion) (\(Self.appBuild))")
                        .interfaceFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 12)

            #if CORRAL_DIRECT_DOWNLOAD
            Button("mac.updates.check") { updater.checkForUpdates() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!updater.canCheckForUpdates)
            #endif
        }
        .padding(.vertical, 2)
    }
}
