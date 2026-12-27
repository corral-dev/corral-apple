#if os(iOS)
import SwiftUI
import UIKit
import UserNotifications

struct HostSettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let host: HostInfo
    @State private var confirmUnpair = false
    @State private var fingerprint = ""
    @State private var copiedFingerprint = false
    @State private var copiedVersion = false
    @State private var copyVersionTask: Task<Void, Never>?
    @State private var customName = ""
    @State private var customNameSaved = ""
    @State private var didLoadCustomName = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var hapticScope = HapticScope()


    var body: some View {
        Form {
            if AccountPluginRegistry.shared.isAvailable {
                AccountPluginRegistry.shared.plugin.makeOverviewSection()
            }

            Section {
                Picker("settings.appearance", selection: Bindable(appModel).appAppearance) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }

                Picker("settings.language", selection: Bindable(appModel).appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }

                NavigationLink {
                    SessionTextSizeSettingsView()
                } label: {
                    LabeledContent("settings.session_text_size") {
                        chatTextSizeSummary
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                sectionHeader("settings.display")
            }

            Section {
                NavigationLink {
                    HostSessionBehaviorSettingsView(host: host)
                } label: {
                    LabeledContent {
                        if ProductFeatures.terminalPaneEnabled {
                            Text(SessionDetailModeStore.shared.defaultMode.title)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        settingsRowLabel("settings.sessions", systemImage: "bubble.left.and.bubble.right")
                    }
                }

                NavigationLink {
                    HostNotificationSettingsView(
                        host: host,
                        showsSubswapQuotaNotificationToggle: showsSubswapQuotaNotificationToggle
                    )
                } label: {
                    LabeledContent {
                        Text(notificationsEnabledSummary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } label: {
                        settingsRowLabel("settings.notifications", systemImage: "bell.badge")
                    }
                }

                NavigationLink {
                    HostCustomRuntimesView(host: host)
                } label: {
                    settingsRowLabel("settings.runtimes", systemImage: "cpu")
                }

                if showsPluginsLink || VoiceInputPluginRegistry.shared.isAvailable {
                    NavigationLink {
                        HostPluginsView(host: host)
                    } label: {
                        LabeledContent {
                            if let count = cachedPluginCount {
                                Text("plugins.count \(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } label: {
                            settingsRowLabel("settings.plugins", systemImage: "puzzlepiece.extension")
                        }
                    }
                }
            } header: {
                sectionHeader("settings.preferences")
            }

            Section {
                let connected = appModel.isConnected(to: host)
                LabeledContent {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(connected ? Palette.attentionWorking : Color.secondary.opacity(0.45))
                            .frame(width: 7, height: 7)
                        Text(connected ? "settings.machine.status_connected" : "settings.machine.status_standby")
                            .font(.subheadline)
                            .foregroundStyle(connected ? .primary : .secondary)
                    }
                } label: {
                    Text("settings.machine.status")
                }

                LabeledContent {
                    HStack(spacing: 6) {
                        TextField(customNameSaved.isEmpty ? host.name : customNameSaved, text: $customName)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { saveCustomName() }

                        if !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                customName = ""
                                saveCustomName()
                                HapticFeedback.shared.emit(.selection, scope: hapticScope)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } label: {
                    Text("hosts.custom_name")
                }

                if !fingerprint.isEmpty {
                    Button {
                        UIPasteboard.general.string = fingerprint
                        HapticFeedback.shared.emit(.selection, scope: hapticScope)
                        copiedFingerprint = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedFingerprint = false
                        }
                    } label: {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Text(verbatim: abbreviatedFingerprint)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.secondary)
                                Image(systemName: copiedFingerprint ? "checkmark" : "doc.on.doc")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(copiedFingerprint ? Palette.accent : Palette.inkTertiary)
                            }
                        } label: {
                            Text("hosts.device_fingerprint")
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                sectionHeader("mac.settings.machine")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !customNameSaved.isEmpty && !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("hosts.custom_name.default_value \(customNameSaved)")
                    }
                    if !fingerprint.isEmpty {
                        Text("settings.machine.fingerprint_footer")
                    }
                }
                .font(.footnote)
            }

            Section {
                Button("hosts.unpair", role: .destructive) {
                    confirmUnpair = true
                }
                .confirmationDialog(
                    "settings.unpair_confirm.title",
                    isPresented: $confirmUnpair,
                    titleVisibility: .visible
                ) {
                    Button("hosts.unpair", role: .destructive) {
                        HapticFeedback.shared.emit(.committed, scope: hapticScope)
                        appModel.removeHost(host)
                        dismiss()
                    }
                    Button("action.cancel", role: .cancel) {}
                } message: {
                    Text("settings.unpair_confirm.message")
                }
            } footer: {
                Text("settings.machine.unpair_detail")
                    .font(.footnote)
            }

            Section {
                Button {
                    copyAppVersion()
                } label: {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text(verbatim: Self.appVersionDisplay)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: copiedVersion ? "checkmark" : "doc.on.doc")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(copiedVersion ? Palette.accent : Palette.inkTertiary)
                        }
                    } label: {
                        Text("settings.version")
                            .foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.app_version")
            } header: {
                sectionHeader("settings.about")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas)
        .navigationTitle(currentDisplayName)
        .hapticScope(hapticScope)

        .task {
            fingerprint = (try? HostStore.shared.devicePublicKeyHex()) ?? ""
            loadCustomName()
            await refreshNotificationStatus()
        }
        .onChange(of: customName) { _, _ in
            guard didLoadCustomName else { return }
            saveCustomName()
        }
        .onDisappear {
            copyVersionTask?.cancel()
            guard didLoadCustomName else { return }
            saveCustomName()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshNotificationStatus() }
        }
    }

    private static var appVersionDisplay: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private func copyAppVersion() {
        UIPasteboard.general.string = "Corral \(Self.appVersionDisplay)"
        HapticFeedback.shared.emit(.selection, scope: hapticScope)
        copiedVersion = true
        copyVersionTask?.cancel()
        copyVersionTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedVersion = false
        }
    }

    private func settingsRowLabel(_ key: LocalizedStringKey, systemImage: String) -> some View {
        Label {
            Text(key)
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
        }
    }

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.footnote.weight(.medium))
            .textCase(nil)
    }

    private var notificationsEnabledSummary: LocalizedStringKey {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral:
            return "settings.notifications.on"
        case .denied, .notDetermined:
            return "settings.notifications.off"
        @unknown default:
            return "settings.notifications.off"
        }
    }

    private var abbreviatedFingerprint: String {
        guard fingerprint.count > 14 else { return fingerprint }
        return "\(fingerprint.prefix(6))…\(fingerprint.suffix(6))"
    }

    private func refreshNotificationStatus() async {
        await PushRegistrar.shared.refreshAuthorizationStatus()
        notificationStatus = PushRegistrar.shared.authorizationStatus
    }

    private var currentDisplayName: String {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? host.displayName : trimmed
    }

    private func loadCustomName() {
        let stored = HostStore.shared.host(for: host.hostID)
        customName = stored?.customName ?? ""
        customNameSaved = stored?.name ?? host.name
        didLoadCustomName = true
    }

    private func saveCustomName() {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentStored = HostStore.shared.host(for: host.hostID)?.customName ?? ""
        guard currentStored != trimmed else { return }
        HostStore.shared.setCustomName(hostID: host.hostID, name: trimmed)
        appModel.refreshHosts()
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

    private var showsSubswapQuotaNotificationToggle: Bool {
        if appModel.connectedHostID == host.hostID, let client = appModel.client {
            return client.hostCapabilities.hasSubswapPlugin
        }
        if let cached = HostPluginCache.load(hostID: host.hostID)?.snapshot.plugins {
            if cached.contains(where: { $0.name == "subswap" && $0.enabled }) {
                return true
            }
        }
        return appModel.hostCapabilities.hasSubswapPlugin
    }

    private var cachedPluginCount: Int? {
        let remoteCount = HostPluginCache.load(hostID: host.hostID)?.snapshot.plugins.count
        let localCount = VoiceInputPluginRegistry.shared.isAvailable ? 1 : 0
        if let remoteCount {
            return remoteCount + localCount
        }
        return localCount > 0 ? localCount : nil
    }
}

/// Progressive-disclosure 2nd-level Session & Chat behavior preferences.
private struct HostSessionBehaviorSettingsView: View {
    @Environment(AppModel.self) private var appModel
    let host: HostInfo

    var body: some View {
        Form {
            if ProductFeatures.terminalPaneEnabled {
                Section {
                    Picker("mac.settings.new_session_view", selection: Binding(
                        get: { SessionDetailModeStore.shared.defaultMode },
                        set: { SessionDetailModeStore.shared.defaultMode = $0 }
                    )) {
                        ForEach(SessionDetailMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                }
            }

            Section {
                Toggle(isOn: Bindable(appModel).showAgentActivity) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("settings.show_agent_activity")
                        Text("settings.show_agent_activity.subtitle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle(isOn: Bindable(appModel).autoCollapseCompletedTurns) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("settings.auto_collapse_turns")
                        Text("settings.auto_collapse_turns.subtitle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { appModel.hostCapabilities.cocoEnabled },
                    set: { newValue in
                        guard appModel.connectedHostID == host.hostID,
                              let client = appModel.client else { return }
                        Task {
                            _ = try? await client.setCocoEnabled(newValue)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("settings.coco.toggle")
                        Text("settings.coco.subtitle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(appModel.connectedHostID != host.hostID || appModel.client == nil)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas)
        .navigationTitle("settings.sessions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Progressive-disclosure 2nd-level Notification preferences & sound picker.
private struct HostNotificationSettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase

    let host: HostInfo
    let showsSubswapQuotaNotificationToggle: Bool

    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var notificationPreferences = CompletionNotificationPreferences.shared

    private var isAuthorized: Bool {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    var body: some View {
        Form {
            Section {
                notificationAuthorizationCard
                if let error = notificationPreferences.registrationError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.danger)
                        Text(verbatim: error)
                            .font(.footnote)
                            .foregroundStyle(Palette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("action.retry") {
                            Task { await syncNotificationPreferences() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize()
                    }
                }
            }

            Section {
                eventToggle(
                    title: "settings.notifications.completed",
                    detail: "settings.notifications.completed.detail",
                    isOn: $notificationPreferences.completed
                )
                eventToggle(
                    title: "settings.notifications.aborted",
                    detail: "settings.notifications.aborted.detail",
                    isOn: $notificationPreferences.aborted
                )
                eventToggle(
                    title: "settings.notifications.transient",
                    detail: "settings.notifications.transient.detail",
                    isOn: $notificationPreferences.transient
                )
                if showsSubswapQuotaNotificationToggle {
                    eventToggle(
                        title: "settings.notifications.quota_recovered",
                        detail: "settings.notifications.quota_recovered.detail",
                        isOn: $notificationPreferences.quotaRecovered
                    )
                }
            } header: {
                Text("settings.notifications.events")
                    .font(.footnote.weight(.medium))
                    .textCase(nil)
            }
            .disabled(!isAuthorized)

            Section {
                NotificationSoundPicker()
            } header: {
                Text("settings.notifications.sound")
                    .font(.footnote.weight(.medium))
                    .textCase(nil)
            }
            .disabled(!isAuthorized)
        }
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas)
        .navigationTitle("settings.notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task {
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
        .onChange(of: notificationPreferences.quotaRecovered) { _, _ in
            Task { await syncNotificationPreferences() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await refreshNotificationStatus() }
        }
    }

    @ViewBuilder
    private var notificationAuthorizationCard: some View {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral:
            LabeledContent {
                Text("settings.notifications.on")
                    .font(.subheadline)
                    .foregroundStyle(Palette.accent)
            } label: {
                Label {
                    Text("settings.notifications")
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "bell.badge.fill")
                        .foregroundStyle(Palette.accent)
                }
            }

        case .denied:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bell.slash.fill")
                        .foregroundStyle(Palette.attentionWaiting)
                        .font(.body)
                    Text("settings.notifications.denied")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("action.open_settings") {
                    PushRegistrar.shared.openSystemSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 4)

        case .notDetermined:
            LabeledContent {
                Button("settings.notifications.enable") {
                    Task {
                        await PushRegistrar.shared.requestAuthorizationIfNeeded()
                        await refreshNotificationStatus()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .lineLimit(1)
                .fixedSize()
            } label: {
                Label {
                    Text("settings.notifications")
                } icon: {
                    Image(systemName: "bell.badge")
                        .foregroundStyle(.secondary)
                }
            }

        @unknown default:
            EmptyView()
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
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
}

struct SessionTextSizeSettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var hapticScope = HapticScope()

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
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkHeading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Palette.pageCanvas, in: Capsule())

                HStack(spacing: Space.md) {
                    Text("A")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: Binding(
                            get: { SessionTextSize.nearest(to: activeScale).sliderIndex },
                            set: { nextValue in
                                let target = SessionTextSize.from(sliderIndex: nextValue)
                                if target != appModel.sessionTextSize {
                                    appModel.sessionTextSize = target
                                    HapticFeedback.shared.emit(.selection, scope: hapticScope)
                                }
                            }
                        ),
                        in: 0 ... Double(SessionTextSize.allCases.count - 1),
                        step: 1
                    )
                    .accessibilityLabel(Text("settings.session_text_size"))
                    .accessibilityValue(accessibilityScaleValue)
                    Text("A")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .accessibilityHidden(true)
                }

                // Discrete preset tick dots aligned under the slider track.
                HStack(spacing: 0) {
                    ForEach(Array(SessionTextSize.allCases.enumerated()), id: \.element.id) { index, preset in
                        let isActive = SessionTextSize.nearest(to: activeScale) == preset
                        let isDefault = preset == .default
                        Circle()
                            .fill(isActive ? Palette.accent : (isDefault ? Palette.inkSecondary : Palette.inkTertiary.opacity(0.45)))
                            .frame(width: isActive ? 7 : (isDefault ? 5 : 4), height: isActive ? 7 : (isDefault ? 5 : 4))
                        if index < SessionTextSize.allCases.count - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 34)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, Space.base)
            .padding(.top, Space.md)
            .padding(.bottom, Space.base)
            .background(Palette.elevatedCanvas)
            .overlay(alignment: .top) {
                Divider().opacity(0.6)
            }
        }
        .environment(\.sessionTextScale, activeScale)
        .navigationTitle("settings.session_text_size")
        .navigationBarTitleDisplayMode(.inline)
        .background(Palette.pageCanvas)
        .hapticScope(hapticScope)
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
