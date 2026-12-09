import SwiftUI

struct MacPluginsSettings: View {
    var isActive: Bool = true
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale

    @State private var selectedHostID: String?
    @State private var feed: HostPluginFeed?
    @State private var removeTarget: HostPluginItem?
    @State private var purgeDataOnRemove = false
    @State private var showVoiceSettings = false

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
                    Section("plugins.installed") {
                        voiceClientPluginRow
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
        .onDisappear {
            feed?.deactivate()
        }
        .sheet(isPresented: $showVoiceSettings) {
            VoiceInputPluginRegistry.shared.plugin.makeSettingsSheet()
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
            Section("plugins.installed") {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12 * interfaceScale)
            }

        case .hostUnsupported:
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
            HStack {
                Text("plugins.installed")
                Spacer()
                if !snapshot.healthy && !feed.isReadonlyPairing {
                    Button("plugins.repair") {
                        Task { await feed.repair() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(feed.isBusy)
                }
                Button {
                    Task { await feed.refresh() }
                } label: {
                    Label("plugins.refresh", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .tint(.secondary)
                .disabled(feed.isRefreshing)
                .help(Text("plugins.refresh"))
            }
        } footer: {
            if let backend = snapshot.skillSyncBackend, !backend.isEmpty, backend != "none" {
                Text("plugins.skills_synced_via \(backend)")
            }
        }

        let installable = snapshot.catalog.filter { !$0.installed }
        if !installable.isEmpty {
            Section("plugins.available") {
                ForEach(installable) { item in
                    catalogRow(item: item, feed: feed)
                }
            }
        }

        if !snapshot.pathPlugins.isEmpty {
            Section("plugins.path_extensions") {
                ForEach(snapshot.pathPlugins) { ext in
                    LabeledContent {
                        Text(verbatim: ext.entrypoint)
                            .interfaceFont(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } label: {
                        Text(verbatim: "corral-\(ext.command)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var voiceClientPluginRow: some View {
        let plugin = VoiceInputPluginRegistry.shared.plugin
        LabeledContent {
            HStack(spacing: 10 * interfaceScale) {
                Toggle("", isOn: Binding(
                    get: { plugin.isUserEnabled },
                    set: { plugin.isUserEnabled = $0 }
                ))
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: plugin.name))

                Menu {
                    Button("voice.plugin.configure") {
                        showVoiceSettings = true
                    }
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
        } label: {
            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text(verbatim: plugin.name)
                        .fontWeight(.medium)
                    if !plugin.version.isEmpty {
                        Text(verbatim: "v\(plugin.version)")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("voice.plugin.badge_pro")
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(plugin.isEntitled ? Palette.accent : Palette.inkSecondary)
                        .padding(.horizontal, 5 * interfaceScale)
                        .padding(.vertical, 1 * interfaceScale)
                        .background(
                            Capsule().fill((plugin.isEntitled ? Palette.accent : Palette.inkSecondary).opacity(0.14))
                        )
                }
                Text("voice.plugin.description")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: "⌘⇧M · \(plugin.statusSummary)")
                    .interfaceFont(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func installedRow(plugin: HostPluginItem, feed: HostPluginFeed) -> some View {
        let isRunning = plugin.operation?.isRunning == true || feed.pendingPlugins.contains(plugin.name)
        LabeledContent {
            HStack(spacing: 10 * interfaceScale) {
                if !plugin.isHealthy && !feed.isReadonlyPairing {
                    Button("plugins.repair") {
                        Task { await feed.repair() }
                    }
                    .controlSize(.small)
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
        } label: {
            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text(verbatim: plugin.name)
                        .fontWeight(.medium)
                    if !plugin.version.isEmpty {
                        Text(verbatim: "v\(plugin.version)")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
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
        }
    }

    @ViewBuilder
    private func catalogRow(item: CatalogPluginItem, feed: HostPluginFeed) -> some View {
        let isRunning = item.operation?.isRunning == true || feed.pendingPlugins.contains(item.name)
        LabeledContent {
            if isRunning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("plugins.install") {
                    Task { await feed.install(spec: item.name) }
                }
                .disabled(feed.isReadonlyPairing)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                HStack(spacing: 6 * interfaceScale) {
                    Text(verbatim: item.name)
                        .fontWeight(.medium)
                    if !item.latestVersion.isEmpty {
                        Text(verbatim: "v\(item.latestVersion)")
                            .interfaceFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !item.description.isEmpty {
                    Text(verbatim: item.description)
                        .interfaceFont(.caption)
                        .foregroundStyle(.secondary)
                }
                if !item.commands.isEmpty {
                    Text(verbatim: item.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .interfaceFont(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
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
        Form {
            Section {
                Text("plugins.remove_confirm.message \(plugin.name)")
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("plugins.remove_confirm.purge_data", isOn: $purgeData)
            } header: {
                Text("plugins.remove_confirm.title \(plugin.name)")
            }
            Section {
                HStack {
                    Spacer()
                    Button("action.cancel", role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button("plugins.remove", role: .destructive, action: onConfirm)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .interfaceFrame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
