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
        Section {
            if VoiceInputPluginRegistry.shared.isAvailable {
                voiceClientPluginRow
            }
            if snapshot.plugins.isEmpty && !VoiceInputPluginRegistry.shared.isAvailable {
                Text("plugins.empty")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.plugins) { plugin in
                    installedRow(plugin: plugin, feed: feed)
                }
            }
        } header: {
            HStack(spacing: 8) {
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

        if !snapshot.pathPlugins.isEmpty {
            Section {
                ForEach(snapshot.pathPlugins) { ext in
                    HStack(spacing: 10 * interfaceScale) {
                        pluginIconBadge(symbol: "terminal", tint: .secondary, fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                        Text(verbatim: "corral-\(ext.command)")
                            .fontWeight(.medium)
                        Spacer(minLength: 12 * interfaceScale)
                        Text(verbatim: ext.entrypoint)
                            .interfaceFont(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            } header: {
                sectionHeader("plugins.path_extensions")
            }
        }
    }

    @ViewBuilder
    private var voiceClientPluginRow: some View {
        let plugin = VoiceInputPluginRegistry.shared.plugin
        let proInk = Palette.proAccent(for: colorScheme)
        let proBg = Palette.proBadgeFill(for: colorScheme)

        HStack(alignment: .top, spacing: 12 * interfaceScale) {
            pluginIconBadge(symbol: "waveform", tint: proInk, fill: proBg)
                .padding(.top, 2 * interfaceScale)

            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text("voice.input.settings")
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text("voice.plugin.badge_pro")
                        .interfaceFont(.caption2.weight(.bold))
                        .foregroundStyle(proInk)
                        .padding(.horizontal, 6 * interfaceScale)
                        .padding(.vertical, 1.5 * interfaceScale)
                        .background(Capsule().fill(proBg))
                        .lineLimit(1)
                        .fixedSize()
                }
                Text("voice.plugin.description")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "⌘I · \(plugin.statusSummary(for: locale))")
                    .interfaceFont(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !plugin.isEntitled && AccountPluginRegistry.shared.isAvailable {
                    Button {
                        showProUpgrade = true
                    } label: {
                        HStack(spacing: 4 * interfaceScale) {
                            Image(systemName: "sparkles")
                                .interfaceFont(.caption2.weight(.semibold))
                            Text("voice.plugin.status_upgrade")
                                .interfaceFont(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(proInk)
                        .padding(.horizontal, 9 * interfaceScale)
                        .padding(.vertical, 3.5 * interfaceScale)
                        .background(Capsule().fill(proBg))
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 3 * interfaceScale)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8 * interfaceScale) {
                Button("voice.plugin.configure") {
                    showVoiceSettings = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .lineLimit(1)
                .fixedSize()

                Toggle("", isOn: Binding(
                    get: { plugin.isUserEnabled },
                    set: { plugin.isUserEnabled = $0 }
                ))
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(Text("voice.input.settings"))
            }
            .fixedSize()
            .padding(.top, 2 * interfaceScale)
        }
        .padding(.vertical, 3 * interfaceScale)
    }

    @ViewBuilder
    private func installedRow(plugin: HostPluginItem, feed: HostPluginFeed) -> some View {
        let isRunning = plugin.operation?.isRunning == true || feed.pendingPlugins.contains(plugin.name)

        HStack(alignment: .center, spacing: 12 * interfaceScale) {
            pluginIconBadge(
                symbol: Self.symbol(forPluginName: plugin.name),
                tint: plugin.enabled ? Palette.accent : .secondary,
                fill: plugin.enabled
                    ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
            )

            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text(verbatim: plugin.name)
                        .fontWeight(.medium)
                    if !plugin.version.isEmpty {
                        Text(verbatim: "v\(plugin.version)")
                            .interfaceFont(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6 * interfaceScale)
                            .padding(.vertical, 1 * interfaceScale)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            )
                    }
                    if !plugin.isHealthy {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .interfaceFont(.caption)
                            .help(Text(verbatim: plugin.issue ?? plugin.status))
                    }
                }
                if !plugin.description.isEmpty {
                    Text(verbatim: plugin.description)
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !plugin.isHealthy, let issue = plugin.issue, !issue.isEmpty {
                    Text(verbatim: issue)
                        .interfaceFont(.caption)
                        .foregroundStyle(.orange)
                }
                if !plugin.commands.isEmpty {
                    Text(verbatim: plugin.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .interfaceFont(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 12 * interfaceScale)

            HStack(spacing: 10 * interfaceScale) {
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
                if isRunning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Toggle("", isOn: Binding(
                        get: { plugin.enabled },
                        set: { next in Task { await feed.setEnabled(name: plugin.name, enabled: next) } }
                    ))
                    .labelsHidden()
                    .accessibilityLabel(Text(verbatim: plugin.name))
                    .disabled(feed.isReadonlyPairing)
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
                        Label("action.more", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .tint(.secondary)
                    .fixedSize()
                    .help(Text("action.more"))
                }
            }
        }
        .padding(.vertical, 2 * interfaceScale)
    }

    @ViewBuilder
    private func catalogRow(item: CatalogPluginItem, feed: HostPluginFeed) -> some View {
        let isRunning = item.operation?.isRunning == true || feed.pendingPlugins.contains(item.name)

        HStack(alignment: .center, spacing: 12 * interfaceScale) {
            pluginIconBadge(
                symbol: Self.symbol(forPluginName: item.name),
                tint: .secondary,
                fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
            )

            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text(verbatim: item.name)
                        .fontWeight(.medium)
                    if !item.latestVersion.isEmpty {
                        Text(verbatim: "v\(item.latestVersion)")
                            .interfaceFont(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6 * interfaceScale)
                            .padding(.vertical, 1 * interfaceScale)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            )
                    }
                }
                if !item.description.isEmpty {
                    Text(verbatim: item.description)
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.commands.isEmpty {
                    Text(verbatim: item.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .interfaceFont(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 12 * interfaceScale)

            if isRunning {
                ProgressView()
                    .controlSize(.small)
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
        .padding(.vertical, 2 * interfaceScale)
    }

    private func pluginIconBadge(symbol: String, tint: Color, fill: Color) -> some View {
        RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
            .fill(fill)
            .frame(width: 30 * interfaceScale, height: 30 * interfaceScale)
            .overlay {
                Image(systemName: symbol)
                    .interfaceFont(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }

    static func symbol(forPluginName name: String) -> String {
        switch name.lowercased() {
        case "a2a": "arrow.left.arrow.right"
        case "smartlist": "sparkles.rectangle.stack"
        case "subswap": "gauge.with.dots.needle.33percent"
        case "workflow": "point.3.connected.trianglepath.dotted"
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
