#if os(iOS)
import SwiftUI
import UserNotifications

struct HostSettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let host: HostInfo
    @State private var confirmUnpair = false
    @State private var fingerprint = ""
    @State private var customName = ""
    @State private var customNameSaved = ""
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var notificationPreferences = CompletionNotificationPreferences.shared
    @State private var hapticScope = HapticScope()

    var body: some View {
        Form {
            Section("settings.display") {
                Picker("settings.language", selection: Bindable(appModel).appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                Picker("settings.appearance", selection: Bindable(appModel).appAppearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                NavigationLink {
                    SessionTextSizeSettingsView()
                } label: {
                    LabeledContent("settings.session_text_size") {
                        chatTextSizeSummary
                            .foregroundStyle(.secondary)
                    }
                }
                if ProductFeatures.terminalPaneEnabled {
                    Picker("mac.settings.new_session_view", selection: Binding(
                        get: { SessionDetailModeStore.shared.defaultMode },
                        set: { SessionDetailModeStore.shared.defaultMode = $0 }
                    )) {
                        ForEach(SessionDetailMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
                Toggle("settings.show_agent_activity", isOn: Bindable(appModel).showAgentActivity)
            }

            Section("settings.notifications") {
                notificationSettingsRow
                Toggle("settings.notifications.completed", isOn: $notificationPreferences.completed)
                Toggle("settings.notifications.aborted", isOn: $notificationPreferences.aborted)
                Toggle("settings.notifications.transient", isOn: $notificationPreferences.transient)
                if let error = notificationPreferences.registrationError {
                    Text(verbatim: error).foregroundStyle(.red)
                    Button("action.retry") { Task { await syncNotificationPreferences() } }
                }
            }

            Section("settings.notifications.sound") {
                NotificationSoundPicker()
                    .pickerStyle(.inline)
                    .labelsHidden()
            }

            Section("settings.connection") {
                Toggle("hosts.prefer_direct", isOn: Bindable(appModel).preferDirectConnection)
            }

            if showsPluginsLink || VoiceInputPluginRegistry.shared.isAvailable {
                Section {
                    NavigationLink {
                        HostPluginsView(host: host)
                    } label: {
                        LabeledContent {
                            if let count = cachedPluginCount {
                                Text("plugins.count \(count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } label: {
                            Label("settings.plugins", systemImage: "puzzlepiece.extension")
                        }
                    }
                }
            }

            Section("hosts.device_fingerprint") {
                Text(fingerprint.isEmpty ? "…" : fingerprint)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

            Section("hosts.custom_name") {
                TextField("hosts.custom_name.placeholder", text: $customName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { saveCustomName() }
                if !customNameSaved.isEmpty {
                    Text("hosts.custom_name.default_value \(customNameSaved)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("hosts.unpair", role: .destructive) {
                    confirmUnpair = true
                }
            }
        }
        .navigationTitle(currentDisplayName)
        .hapticScope(hapticScope)
        .confirmationDialog("settings.unpair_confirm.title", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("hosts.unpair", role: .destructive) {
                appModel.removeHost(host)
                if !appModel.hosts.contains(where: { $0.hostID == host.hostID }) {
                    HapticFeedback.shared.emit(.committed, scope: hapticScope)
                }
                dismiss()
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("settings.unpair_confirm.message")
        }
        .task {
            fingerprint = (try? HostStore.shared.devicePublicKeyHex()) ?? ""
            loadCustomName()
            await refreshNotificationStatus()
        }
        .onChange(of: notificationPreferences.completed) { _, _ in
            Task { await syncNotificationPreferences() }
        }
        .onChange(of: notificationPreferences.aborted) { _, _ in
            Task { await syncNotificationPreferences() }
        }
        .onChange(of: notificationPreferences.transient) { _, _ in
            Task { await syncNotificationPreferences() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshNotificationStatus() }
        }
    }

    @ViewBuilder
    private var notificationSettingsRow: some View {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral:
            LabeledContent("settings.notifications") {
                Text("settings.notifications.on")
                    .foregroundStyle(.secondary)
            }
        case .denied:
            VStack(alignment: .leading, spacing: Space.sm) {
                Text("settings.notifications.denied")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("action.open_settings") {
                    PushRegistrar.shared.openSystemSettings()
                }
            }
        case .notDetermined:
            Button("settings.notifications.enable") {
                Task {
                    await PushRegistrar.shared.requestAuthorizationIfNeeded()
                    await refreshNotificationStatus()
                }
            }
        @unknown default:
            EmptyView()
        }
    }

    private func syncNotificationPreferences() async {
        guard appModel.isConnected(to: host), let client = appModel.client else { return }
        await PushRegistrar.shared.registerIfNeeded(client: client)
    }

    private func refreshNotificationStatus() async {
        await PushRegistrar.shared.refreshAuthorizationStatus()
        notificationStatus = PushRegistrar.shared.authorizationStatus
    }

    /// 设置页标题与输入框初值：别名优先，否则默认名。
    private var currentDisplayName: String {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.displayName : trimmed
    }

    private func loadCustomName() {
        let stored = HostStore.shared.host(for: host.hostID)
        customName = stored?.customName ?? ""
        customNameSaved = stored?.name ?? host.name
    }

    /// 回车即保存；清空即恢复默认名。只写本机 paired-hosts.json，不发服务端。
    private func saveCustomName() {
        HostStore.shared.setCustomName(hostID: host.hostID, name: customName)
        appModel.refreshHosts()
        loadCustomName()
    }

    @ViewBuilder
    private var chatTextSizeSummary: some View {
        if let preset = SessionTextSize.matching(scale: CGFloat(appModel.mobileChatZoomScale)) {
            Text(preset.title)
        } else {
            Text(verbatim: "\(Int((appModel.mobileChatZoomScale * 100).rounded()))%")
                .monospacedDigit()
        }
    }

    private var showsPluginsLink: Bool {
        if appModel.connectedHostID == host.hostID, let client = appModel.client {
            return client.hostCapabilities.pluginManagement
        }
        return true
    }

    private var cachedPluginCount: Int? {
        HostPluginCache.load(hostID: host.hostID)?.snapshot.plugins.count
    }
}

struct SessionTextSizeSettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme

    private var activeScale: CGFloat { CGFloat(appModel.mobileChatZoomScale) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    MessageBubbleView(
                        message: RichMessage(
                            seq: 1,
                            role: "user",
                            text: String(localized: "settings.session_text_size.preview.user")
                        ),
                        interfaceScale: interfaceScale,
                        sessionTextScale: activeScale,
                        colorScheme: colorScheme
                    )
                    MessageBubbleView(
                        message: RichMessage(
                            seq: 2,
                            role: "assistant",
                            text: String(localized: "settings.session_text_size.preview.assistant")
                        ),
                        interfaceScale: interfaceScale,
                        sessionTextScale: activeScale,
                        colorScheme: colorScheme
                    )
                }
                .padding(Space.base)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.pageCanvas)

            VStack(spacing: Space.sm) {
                scaleLabel
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: Space.md) {
                    Text("A")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: Binding(
                            get: { SessionTextSize.nearest(to: activeScale).sliderIndex },
                            set: { appModel.sessionTextSize = SessionTextSize.from(sliderIndex: $0) }
                        ),
                        in: 0 ... Double(SessionTextSize.allCases.count - 1),
                        step: 1
                    )
                    .accessibilityLabel(Text("settings.session_text_size"))
                    .accessibilityValue(accessibilityScaleValue)
                    Text("A")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Space.base)
            .padding(.vertical, Space.md)
            .background(.bar)
        }
        .environment(\.sessionTextScale, activeScale)
        .navigationTitle("settings.session_text_size")
        .navigationBarTitleDisplayMode(.inline)
        .background(Palette.pageCanvas)
    }

    @ViewBuilder
    private var scaleLabel: some View {
        if let preset = SessionTextSize.matching(scale: activeScale) {
            Text(preset.title)
        } else {
            Text(verbatim: "\(Int((activeScale * 100).rounded()))%")
                .monospacedDigit()
        }
    }

    private var accessibilityScaleValue: Text {
        if let preset = SessionTextSize.matching(scale: activeScale) {
            return Text(preset.title)
        }
        return Text(verbatim: "\(Int((activeScale * 100).rounded()))%")
    }
}
#endif
