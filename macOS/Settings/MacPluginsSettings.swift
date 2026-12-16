import AppKit
import SwiftUI

struct MacPluginsSettings: View {
    var isActive: Bool = true
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    @State private var selectedHostID: String?
    @State private var feed: HostPluginFeed?
    @State private var removeTarget: HostPluginItem?
    @State private var purgeDataOnRemove = false
    @State private var showVoiceSettings = false
    @State private var showProUpgrade = false

    private var selectedHost: HostInfo? {
        if let selectedHostID, let matched = appModel.hosts.first(where: { $0.hostID == selectedHostID }) {
            return matched
        }
        return appModel.selectedHost ?? appModel.hosts.first
    }

    private var trailingAccessorySize: CGFloat { 24 * interfaceScale }
    private var toggleSlotWidth: CGFloat { 38 * interfaceScale }

    var body: some View {
        Form {
            if appModel.hosts.isEmpty {
                if VoiceInputPluginRegistry.shared.isAvailable {
                    Section {
                        voiceClientPluginRow
                    } header: {
                        sectionHeader("plugins.installed")
                    }
                }
                Section {
                    ContentUnavailableView("hosts.empty.title", systemImage: "desktopcomputer")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16 * interfaceScale)
                }
            } else {
                if appModel.hosts.count > 1 {
                    Section {
                        Picker("mac.settings.machine", selection: Binding(
                            get: { selectedHost?.hostID ?? "" },
                            set: { selectedHostID = $0 }
                        )) {
                            ForEach(appModel.hosts) { host in
                                Text(verbatim: host.displayName).tag(host.hostID)
                            }
                        }
                    }
                }

                if let feed {
                    pluginSections(feed: feed)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .task(id: PluginActivationKey(hostID: selectedHost?.hostID, isActive: isActive)) {
            if isActive {
                await activateFeed(for: selectedHost)
            } else {
                feed?.deactivate()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isActive, let feed, !feed.isRefreshing else { return }
            Task { await feed.refresh() }
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectVoiceSheet") {
                showVoiceSettings = true
            }
        }
        #endif
        .onDisappear {
            feed?.deactivate()
        }
        .sheet(isPresented: $showVoiceSettings) {
            VoiceInputPluginRegistry.shared.plugin.makeSettingsSheet()
                .modifier(MacZoomContent())
        }
        .sheet(isPresented: $showProUpgrade) {
            AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
                .modifier(MacZoomContent())
        }
        .sheet(item: $removeTarget) { plugin in
            RemovePluginConfirmSheet(
                plugin: plugin,
                purgeData: $purgeDataOnRemove,
                onConfirm: {
                    let purge = purgeDataOnRemove
                    removeTarget = nil
                    purgeDataOnRemove = false
                    Task { await feed?.remove(name: plugin.name, purgeState: purge) }
                },
                onCancel: {
                    removeTarget = nil
                    purgeDataOnRemove = false
                }
            )
            .modifier(MacZoomContent())
        }
    }

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.footnote.weight(.medium))
            .textCase(nil)
    }

    @ViewBuilder
    private func pluginSections(feed: HostPluginFeed) -> some View {
        if feed.isReadonlyPairing {
            Section {
                Label("plugins.error.readonly", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
        }

        if let actionError = feed.actionError, !actionError.isEmpty {
            Section {
                LabeledContent {
                    Button("action.retry") {
                        Task { await feed.refresh() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } label: {
                    Label {
                        Text(verbatim: actionError)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }

        switch feed.state {
        case .loading:
            Section {
                if VoiceInputPluginRegistry.shared.isAvailable {
                    voiceClientPluginRow
                }
                HStack {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Spacer()
                }
                .padding(.vertical, 10 * interfaceScale)
            } header: {
                sectionHeader("plugins.installed")
            }

        case .hostUnsupported:
            if VoiceInputPluginRegistry.shared.isAvailable {
                Section {
                    voiceClientPluginRow
                } header: {
                    sectionHeader("plugins.installed")
                }
            }
            Section {
                ContentUnavailableView {
                    Label("settings.plugins", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("plugins.error.host_unsupported")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12 * interfaceScale)
            }

        case .failed(let message):
            if VoiceInputPluginRegistry.shared.isAvailable {
                Section {
                    voiceClientPluginRow
                } header: {
                    sectionHeader("plugins.installed")
                }
            }
            Section {
                ContentUnavailableView {
                    Label("settings.plugins", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("action.retry") {
                        Task { await feed.refresh() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12 * interfaceScale)
            }

        case .ready(let snapshot):
            readySections(feed: feed, snapshot: snapshot)
        }
    }

    @ViewBuilder
    private func readySections(feed: HostPluginFeed, snapshot: HostPluginsSnapshot) -> some View {
        let reserveAccessoryColumn = VoiceInputPluginRegistry.shared.isAvailable || !feed.isReadonlyPairing

        Section {
            if VoiceInputPluginRegistry.shared.isAvailable {
                voiceClientPluginRow
            }
            if snapshot.plugins.isEmpty && !VoiceInputPluginRegistry.shared.isAvailable {
                Text("plugins.empty")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.plugins) { plugin in
                    installedRow(
                        plugin: plugin,
                        feed: feed,
                        reserveAccessoryColumn: reserveAccessoryColumn
                    )
                }
            }
        } header: {
            HStack(spacing: 8 * interfaceScale) {
                sectionHeader("plugins.installed")
                if feed.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                if !snapshot.healthy && !feed.isReadonlyPairing {
                    Button("plugins.repair") {
                        Task { await feed.repair() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(feed.isBusy)
                }
            }
        } footer: {
            if let backend = snapshot.skillSyncBackend, !backend.isEmpty, backend != "none" {
                Text("plugins.skills_synced_via \(backend)")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        let installable = snapshot.catalog.filter { !$0.installed }
        if !installable.isEmpty {
            Section {
                ForEach(installable) { item in
                    catalogRow(item: item, feed: feed)
                }
            } header: {
                sectionHeader("plugins.available")
            }
        }
    }

    // MARK: - Unified Plugin Rows

    @ViewBuilder
    private var voiceClientPluginRow: some View {
        let plugin = VoiceInputPluginRegistry.shared.plugin
        let isEnabled = plugin.isUserEnabled
        let proInk = Palette.proAccent(for: colorScheme)
        let proBg = Palette.proBadgeFill(for: colorScheme)
        let showUpgradeAction = !plugin.isEntitled && AccountPluginRegistry.shared.isAvailable
        let metadata: String = showUpgradeAction
            ? "⌘I"
            : "⌘I · \(plugin.statusSummary(for: locale))"

        pluginRow(
            symbol: "waveform",
            iconTint: isEnabled ? proInk : .secondary,
            iconFill: isEnabled ? proBg : neutralIconFill,
            title: Text("voice.input.settings"),
            badge: {
                pluginPillBadge(
                    label: Text("voice.plugin.badge_pro"),
                    foreground: proInk,
                    background: proBg,
                    monospaced: false,
                    bold: true
                )
            },
            warning: nil,
            description: Text("voice.plugin.description"),
            issue: nil,
            metadata: metadata,
            trailing: {
                HStack(alignment: .center, spacing: 8 * interfaceScale) {
                    if showUpgradeAction {
                        Button("voice.plugin.status_upgrade") {
                            showProUpgrade = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(proInk)
                        .lineLimit(1)
                        .fixedSize()
                    }

                    toggleSlot {
                        Toggle("", isOn: Binding(
                            get: { plugin.isUserEnabled },
                            set: { plugin.isUserEnabled = $0 }
                        ))
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel(Text("voice.input.settings"))
                    }

                    Button {
                        showVoiceSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .interfaceFont(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: trailingAccessorySize, height: trailingAccessorySize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(Text("voice.plugin.configure"))
                    .accessibilityLabel(Text("voice.plugin.configure"))
                }
            }
        )
    }

    @ViewBuilder
    private func installedRow(
        plugin: HostPluginItem,
        feed: HostPluginFeed,
        reserveAccessoryColumn: Bool
    ) -> some View {
        let isRunning = plugin.operation?.isRunning == true || feed.pendingPlugins.contains(plugin.name)
        let metadata = plugin.commands.isEmpty
            ? nil
            : plugin.commands.map { "corral \($0)" }.joined(separator: " · ")

        pluginRow(
            symbol: Self.symbol(forPluginName: plugin.name),
            iconTint: plugin.enabled ? Palette.accent : .secondary,
            iconFill: plugin.enabled
                ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                : neutralIconFill,
            title: Text(verbatim: plugin.name),
            badge: {
                if !plugin.version.isEmpty {
                    pluginPillBadge(
                        label: Text(verbatim: "v\(plugin.version)"),
                        foreground: .secondary,
                        background: neutralBadgeFill,
                        monospaced: true,
                        bold: false
                    )
                }
            },
            warning: !plugin.isHealthy ? (plugin.issue ?? plugin.status) : nil,
            description: plugin.description.isEmpty ? nil : Text(verbatim: plugin.description),
            issue: (!plugin.isHealthy && !(plugin.issue ?? "").isEmpty) ? plugin.issue : nil,
            metadata: metadata,
            trailing: {
                HStack(alignment: .center, spacing: 8 * interfaceScale) {
                    if !plugin.isHealthy && !feed.isReadonlyPairing {
                        Button("plugins.repair") {
                            Task { await feed.repair() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize()
                        .disabled(feed.isBusy)
                    }

                    toggleSlot {
                        if isRunning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Toggle("", isOn: Binding(
                                get: { plugin.enabled },
                                set: { next in Task { await feed.setEnabled(name: plugin.name, enabled: next) } }
                            ))
                            .labelsHidden()
                            .fixedSize()
                            .accessibilityLabel(Text(verbatim: plugin.name))
                            .disabled(feed.isReadonlyPairing)
                        }
                    }

                    if !feed.isReadonlyPairing {
                        Menu {
                            Group {
                                if let latest = plugin.updateAvailable, !latest.isEmpty {
                                    Button("plugins.upgrade") {
                                        Task { await feed.upgrade(name: plugin.name) }
                                    }
                                    Divider()
                                }
                                Button("plugins.remove", role: .destructive) {
                                    purgeDataOnRemove = false
                                    removeTarget = plugin
                                }
                            }
                            .tint(nil)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .interfaceFont(.callout)
                                .foregroundStyle(.secondary)
                                .frame(width: trailingAccessorySize, height: trailingAccessorySize)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .tint(.secondary)
                        .frame(width: trailingAccessorySize, height: trailingAccessorySize)
                        .help(Text("action.more"))
                        .accessibilityLabel(Text("action.more"))
                    } else if reserveAccessoryColumn {
                        Color.clear
                            .frame(width: trailingAccessorySize, height: trailingAccessorySize)
                            .accessibilityHidden(true)
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func catalogRow(item: CatalogPluginItem, feed: HostPluginFeed) -> some View {
        let isRunning = item.operation?.isRunning == true || feed.pendingPlugins.contains(item.name)
        let metadata = item.commands.isEmpty
            ? nil
            : item.commands.map { "corral \($0)" }.joined(separator: " · ")

        pluginRow(
            symbol: Self.symbol(forPluginName: item.name),
            iconTint: .secondary,
            iconFill: neutralIconFill,
            title: Text(verbatim: item.name),
            badge: {
                if !item.latestVersion.isEmpty {
                    pluginPillBadge(
                        label: Text(verbatim: "v\(item.latestVersion)"),
                        foreground: .secondary,
                        background: neutralBadgeFill,
                        monospaced: true,
                        bold: false
                    )
                }
            },
            warning: nil,
            description: item.description.isEmpty ? nil : Text(verbatim: item.description),
            issue: nil,
            metadata: metadata,
            trailing: {
                if isRunning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: toggleSlotWidth, alignment: .trailing)
                } else {
                    Button("plugins.install") {
                        Task { await feed.install(spec: item.name) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .lineLimit(1)
                    .fixedSize()
                    .disabled(feed.isReadonlyPairing)
                }
            }
        )
    }

    // MARK: - Shared Row Primitives

    private var neutralIconFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
    }

    private var neutralBadgeFill: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05)
    }

    @ViewBuilder
    private func pluginRow<Badge: View, Trailing: View>(
        symbol: String,
        iconTint: Color,
        iconFill: Color,
        title: Text,
        @ViewBuilder badge: () -> Badge,
        warning: String?,
        description: Text?,
        issue: String?,
        metadata: String?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 12 * interfaceScale) {
            pluginIconBadge(symbol: symbol, tint: iconTint, fill: iconFill)

            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(alignment: .center, spacing: 6 * interfaceScale) {
                    title
                        .fontWeight(.medium)
                        .lineLimit(1)
                    badge()
                    if let warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .interfaceFont(.caption)
                            .help(Text(verbatim: warning))
                    }
                }
                if let description {
                    description
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let issue {
                    Text(verbatim: issue)
                        .interfaceFont(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let metadata {
                    Text(verbatim: metadata)
                        .interfaceFont(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
                .fixedSize()
        }
        .padding(.vertical, 4 * interfaceScale)
    }

    private func toggleSlot<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: toggleSlotWidth, alignment: .center)
    }

    private func pluginIconBadge(symbol: String, tint: Color, fill: Color) -> some View {
        RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
            .fill(fill)
            .frame(width: 32 * interfaceScale, height: 32 * interfaceScale)
            .overlay {
                Image(systemName: symbol)
                    .interfaceFont(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }

    private func pluginPillBadge(
        label: Text,
        foreground: Color,
        background: Color,
        monospaced: Bool,
        bold: Bool
    ) -> some View {
        let baseFont: Font = if monospaced {
            .caption2.monospaced()
        } else if bold {
            .caption2.weight(.semibold)
        } else {
            .caption2
        }
        return label
            .interfaceFont(baseFont)
            .foregroundStyle(foreground)
            .padding(.horizontal, 6 * interfaceScale)
            .padding(.vertical, 1.5 * interfaceScale)
            .background(Capsule().fill(background))
            .lineLimit(1)
            .fixedSize()
    }

    static func symbol(forPluginName name: String) -> String {
        switch name.lowercased() {
        case "a2a": "arrow.left.arrow.right"
        case "smartlist": "sparkles.rectangle.stack"
        case "subswap": "gauge.with.dots.needle.33percent"
        default: "puzzlepiece.extension"
        }
    }

    private struct PluginActivationKey: Equatable {
        let hostID: String?
        let isActive: Bool
    }

    private func activateFeed(for host: HostInfo?) async {
        feed?.deactivate()
        guard let host else {
            feed = nil
            return
        }
        let nextFeed = HostPluginFeed(host: host)
        feed = nextFeed
        await nextFeed.activate(appModel: appModel)
    }
}

private struct RemovePluginConfirmSheet: View {
    let plugin: HostPluginItem
    @Binding var purgeData: Bool
    var onConfirm: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("plugins.remove_confirm.message \(plugin.name)")
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("plugins.remove_confirm.purge_data", isOn: $purgeData)
                } header: {
                    Text("plugins.remove_confirm.title \(plugin.name)")
                        .font(.footnote.weight(.medium))
                        .textCase(nil)
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollDisabled(true)

            Divider().opacity(0.6)

            HStack(spacing: 10) {
                Spacer()
                Button("action.cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("plugins.remove", role: .destructive, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .interfaceFrame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
