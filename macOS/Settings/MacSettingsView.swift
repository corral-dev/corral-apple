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
    case notifications
    case machines
    case plugins

    var id: String { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .general: "mac.settings.general"
        case .notifications: "settings.notifications"
        case .machines: "nav.hosts"
        case .plugins: "settings.plugins"
        }
    }

    @ViewBuilder
    var sidebarLabel: some View {
        switch self {
        case .general: Label("mac.settings.general", systemImage: "gearshape")
        case .notifications: Label("settings.notifications", systemImage: "bell")
        case .machines: Label("nav.hosts", systemImage: "desktopcomputer")
        case .plugins: Label("settings.plugins", systemImage: "puzzlepiece.extension")
        }
    }
}

/// Left category list for full-window settings (shared between main split view
/// and empty-host fallback wrapper).
struct MacSettingsSidebar: View {
    @Bindable var state: MacSettingsState

    var body: some View {
        List(MacSettingsPane.allCases, selection: $state.pane) { pane in
            pane.sidebarLabel
                .background(NativeSidebarSelection(isSelected: state.pane == pane))
                .tag(pane)
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)
    }
}

/// Centered grouped-Form settings detail view.
struct MacSettingsDetail: View {
    let state: MacSettingsState

    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        ScrollView {
            paneContent
                .scrollContentBackground(.hidden)
                .scrollDisabled(true)
                .frame(maxWidth: 680 * interfaceScale)
                .padding(.horizontal, 8 * interfaceScale)
                .padding(.vertical, 8 * interfaceScale)
                .frame(maxWidth: .infinity)
        }
        .background(Color(.windowBackgroundColor))
    }

    @ViewBuilder
    private var paneContent: some View {
        switch state.pane {
        case .general:
            MacGeneralSettings()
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
                    min: 190 * interfaceScale,
                    ideal: 216 * interfaceScale,
                    max: 250 * interfaceScale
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

private struct MacGeneralSettings: View {
    var body: some View {
        Form {
            MacDisplaySettingsSection()
            MacConnectionSettingsSection()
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
    @AppStorage(MacWorkspace.newSessionModeKey) private var newSessionMode = MacWorkspace.PaneMode.chat

    var body: some View {
        @Bindable var model = appModel
        Section("settings.display") {
            Picker("settings.language", selection: $model.appLanguage) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.title).tag(language)
                }
            }
            Picker("settings.appearance", selection: $model.appAppearance) {
                ForEach(AppAppearance.allCases) { appearance in
                    Text(appearance.title).tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            MacZoomPickerRow()
            Picker("settings.session_text_size", selection: $model.sessionTextSize) {
                ForEach(SessionTextSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
            Picker("mac.settings.new_session_view", selection: $newSessionMode) {
                Text("mac.pane.chat").tag(MacWorkspace.PaneMode.chat)
                Text("mac.pane.terminal").tag(MacWorkspace.PaneMode.terminal)
            }
            .pickerStyle(.segmented)
            .help(Text("mac.settings.new_session_view.help"))
            Toggle("settings.show_agent_activity", isOn: $model.showAgentActivity)
                .help(Text("settings.show_agent_activity.help"))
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
                Text(verbatim: "\(percentage)%").tag(percentage)
            }
        }
        if zoom.persistenceFailed {
            Text("mac.zoom.save_failed").foregroundStyle(.red)
        }
    }
}

private struct MacConnectionSettingsSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var model = appModel
        Section("settings.connection") {
            Toggle("hosts.prefer_direct", isOn: $model.preferDirectConnection)
                .help(Text("hosts.prefer_direct.help"))
        }
    }
}

private struct MacNotificationSettings: View {
    @State private var notifications = MacNotifications.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Toggle("settings.notifications", isOn: Binding(
                    get: { notifications.enabled },
                    set: { value in Task { await notifications.setEnabled(value) } }
                ))
                if notifications.enabled {
                    Toggle("settings.notifications.waiting", isOn: $notifications.waiting)
                    Toggle("settings.notifications.completed", isOn: $notifications.completed)
                    Toggle("settings.notifications.aborted", isOn: $notifications.aborted)
                    Toggle("settings.notifications.transient", isOn: $notifications.transient)
                    NotificationSoundPicker()
                        .pickerStyle(.radioGroup)
                    if notifications.authorization == .denied {
                        LabeledContent {
                            Button("action.open_settings") { notifications.openSystemSettings() }
                        } label: {
                            Label("settings.notifications.denied", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.secondary)
                        }
                    } else if notifications.authorization == .notDetermined {
                        LabeledContent("settings.notifications") {
                            Button("settings.notifications.enable") {
                                Task { await notifications.setEnabled(true) }
                            }
                        }
                    }
                }
                if let failure = notifications.failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .task { await notifications.refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await notifications.refreshAuthorization() } }
        }
    }
}

private struct MacMachinesSettings: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands
    @State private var selectedHostID: String?
    @State private var customName = ""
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
                    Text("hosts.empty.title")
                        .foregroundStyle(.secondary)
                    Button("mac.pair_machine") { commands.pairRequest += 1 }
                }
            } else {
                Section {
                    Picker("mac.settings.machine", selection: Binding(
                        get: { selectedHost?.hostID ?? "" },
                        set: { selectedHostID = $0 }
                    )) {
                        ForEach(appModel.hosts) { host in
                            Text(verbatim: host.displayName).tag(host.hostID)
                        }
                    }
                    if let host = selectedHost {
                        TextField("hosts.custom_name", text: $customName,
                                  prompt: Text("hosts.custom_name.placeholder"))
                            .autocorrectionDisabled()
                            .onSubmit { saveCustomName(host) }
                            .help(Text("hosts.custom_name.default_value \(host.name)"))
                    }
                    Button("mac.pair_machine") { commands.pairRequest += 1 }
                }
                if let host = selectedHost {
                    Section("mac.settings.device_fingerprint") {
                        HStack(alignment: .center, spacing: Space.sm) {
                            Text(verbatim: fingerprint.isEmpty ? "…" : fingerprint)
                                .interfaceFont(.caption.monospaced())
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
                                    Image(systemName: copiedFingerprint ? "checkmark" : "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .tint(.primary)
                                .help(copiedFingerprint ? Text("action.copied") : Text("action.copy"))
                                .accessibilityLabel(copiedFingerprint ? Text("action.copied") : Text("action.copy"))
                            }
                        }
                    }
                    Section {
                        LabeledContent {
                            Button("hosts.unpair", role: .destructive) { confirmUnpair = true }
                                .tint(.red)
                        } label: {
                            Text(verbatim: host.displayName)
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
            customName = selectedHost?.customName ?? ""
        }
    }

    private static var cachedFingerprint: String?

    private static func loadDeviceFingerprint() -> String {
        if let cachedFingerprint { return cachedFingerprint }
        let hex = (try? HostStore.shared.devicePublicKeyHex()) ?? ""
        if !hex.isEmpty { cachedFingerprint = hex }
        return hex
    }

    private func saveCustomName(_ host: HostInfo) {
        HostStore.shared.setCustomName(hostID: host.hostID, name: customName)
        appModel.refreshHosts()
    }
}

private struct MacSettingsAboutRow: View {
    #if CORRAL_DIRECT_DOWNLOAD
    @State private var updater = MacUpdater.shared
    #endif
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interfaceFrame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Corral").fontWeight(.medium)
                Text(verbatim: Self.appVersion)
                    .interfaceFont(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            #if CORRAL_DIRECT_DOWNLOAD
            Button("mac.updates.check") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
            #endif
        }
    }
}
