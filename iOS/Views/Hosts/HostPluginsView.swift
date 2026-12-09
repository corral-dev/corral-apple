#if os(iOS)
import SwiftUI

struct HostPluginsView: View {
    @Environment(AppModel.self) private var appModel

    let host: HostInfo
    @State private var feed: HostPluginFeed
    @State private var hapticScope = HapticScope()
    @State private var removeTarget: HostPluginItem?
    @State private var purgeDataOnRemove = false
    @State private var showVoiceSettings = false

    init(host: HostInfo) {
        self.host = host
        _feed = State(initialValue: HostPluginFeed(host: host))
    }

    var body: some View {
        Form {
            if feed.isReadonlyPairing {
                Section {
                    Label("plugins.error.readonly", systemImage: "lock")
                        .foregroundStyle(.secondary)
                }
            }

            if let error = feed.actionError, !error.isEmpty {
                Section {
                    Label {
                        Text(verbatim: error)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Button("action.retry") {
                        Task { await feed.refresh() }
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
                }

            case .hostUnsupported:
                Section {
                    ContentUnavailableView {
                        Label("settings.plugins", systemImage: "puzzlepiece.extension")
                    } description: {
                        Text("plugins.error.host_unsupported")
                    }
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
                }

            case .ready(let snapshot):
                readySections(snapshot: snapshot)
            }
        }
        .navigationTitle("settings.plugins")
        .hapticScope(hapticScope)
        .refreshable {
            await feed.refresh()
        }
        .task {
            await feed.activate(appModel: appModel)
        }
        .onDisappear {
            feed.deactivate()
        }
        .sheet(isPresented: $showVoiceSettings) {
            VoiceInputPluginRegistry.shared.plugin.makeSettingsSheet()
        }
        .sheet(item: $removeTarget) { plugin in
            NavigationStack {
                Form {
                    Section {
                        Text("plugins.remove_confirm.message \(plugin.name)")
                        Toggle("plugins.remove_confirm.purge_data", isOn: $purgeDataOnRemove)
                    }
                    Section {
                        Button("plugins.remove", role: .destructive) {
                            let purge = purgeDataOnRemove
                            removeTarget = nil
                            purgeDataOnRemove = false
                            Task {
                                await feed.remove(name: plugin.name, purgeState: purge)
                                HapticFeedback.shared.emit(.committed, scope: hapticScope)
                            }
                        }
                    }
                }
                .navigationTitle(Text("plugins.remove_confirm.title \(plugin.name)"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("action.cancel") {
                            removeTarget = nil
                            purgeDataOnRemove = false
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    @ViewBuilder
    private func readySections(snapshot: HostPluginsSnapshot) -> some View {
        Section {
            if VoiceInputPluginRegistry.shared.isAvailable {
                voiceClientPluginRow
            }
            if snapshot.plugins.isEmpty && !VoiceInputPluginRegistry.shared.isAvailable {
                Text("plugins.empty")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.plugins) { plugin in
                    installedRow(plugin: plugin)
                }
            }
        } header: {
            Text("plugins.installed")
        } footer: {
            if let backend = snapshot.skillSyncBackend, !backend.isEmpty, backend != "none" {
                Text("plugins.skills_synced_via \(backend)")
            }
        }

        if !snapshot.healthy && !feed.isReadonlyPairing {
            Section {
                Button("plugins.repair") {
                    Task {
                        await feed.repair()
                        HapticFeedback.shared.emit(.committed, scope: hapticScope)
                    }
                }
                .disabled(feed.isBusy)
            }
        }

        let installable = snapshot.catalog.filter { !$0.installed }
        if !installable.isEmpty {
            Section("plugins.available") {
                ForEach(installable) { item in
                    catalogRow(item: item)
                }
            }
        }

        if !snapshot.pathPlugins.isEmpty {
            Section("plugins.path_extensions") {
                ForEach(snapshot.pathPlugins) { ext in
                    LabeledContent {
                        Text(verbatim: ext.entrypoint)
                            .font(.caption.monospaced())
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
        HStack(spacing: 12) {
            Button {
                showVoiceSettings = true
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: plugin.name)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                        if !plugin.version.isEmpty {
                            Text(verbatim: "v\(plugin.version)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("voice.plugin.badge_pro")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(plugin.isEntitled ? Palette.accent : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill((plugin.isEntitled ? Palette.accent : Color.secondary).opacity(0.14))
                            )
                    }
                    Text("voice.plugin.description")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: plugin.statusSummary)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { plugin.isUserEnabled },
                set: { plugin.isUserEnabled = $0 }
            ))
            .labelsHidden()
            .accessibilityLabel(Text(verbatim: plugin.name))
        }
    }

    @ViewBuilder
    private func installedRow(plugin: HostPluginItem) -> some View {
        let isRunning = plugin.operation?.isRunning == true || feed.pendingPlugins.contains(plugin.name)
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                HStack(spacing: Space.xs) {
                    Text(verbatim: plugin.name)
                        .fontWeight(.medium)
                    if !plugin.version.isEmpty {
                        Text(verbatim: "v\(plugin.version)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !plugin.isHealthy {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                if isRunning {
                    ProgressView()
                } else {
                    Toggle("", isOn: Binding(
                        get: { plugin.enabled },
                        set: { next in
                            Task {
                                await feed.setEnabled(name: plugin.name, enabled: next)
                                HapticFeedback.shared.emit(.committed, scope: hapticScope)
                            }
                        }
                    ))
                    .labelsHidden()
                    .accessibilityLabel(Text(verbatim: plugin.name))
                    .disabled(feed.isReadonlyPairing)
                }
            }
            if !plugin.description.isEmpty {
                Text(verbatim: plugin.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !plugin.isHealthy, let issue = plugin.issue, !issue.isEmpty {
                Text(verbatim: issue)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if !plugin.commands.isEmpty {
                Text(verbatim: plugin.commands.map { "corral \($0)" }.joined(separator: " · "))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !feed.isReadonlyPairing {
                Button("plugins.remove", role: .destructive) {
                    purgeDataOnRemove = false
                    removeTarget = plugin
                }
                if let latest = plugin.updateAvailable, !latest.isEmpty {
                    Button("plugins.upgrade") {
                        Task { await feed.upgrade(name: plugin.name) }
                    }
                    .tint(.accentColor)
                }
            }
        }
        .contextMenu {
            if !feed.isReadonlyPairing {
                if let latest = plugin.updateAvailable, !latest.isEmpty {
                    Button("plugins.upgrade") {
                        Task { await feed.upgrade(name: plugin.name) }
                    }
                }
                Button("plugins.remove", role: .destructive) {
                    purgeDataOnRemove = false
                    removeTarget = plugin
                }
            }
        }
    }

    @ViewBuilder
    private func catalogRow(item: CatalogPluginItem) -> some View {
        let isRunning = item.operation?.isRunning == true || feed.pendingPlugins.contains(item.name)
        HStack {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Text(verbatim: item.name)
                        .fontWeight(.medium)
                    if !item.latestVersion.isEmpty {
                        Text(verbatim: "v\(item.latestVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !item.description.isEmpty {
                    Text(verbatim: item.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !item.commands.isEmpty {
                    Text(verbatim: item.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if isRunning {
                ProgressView()
            } else {
                Button("plugins.install") {
                    Task { await feed.install(spec: item.name) }
                }
                .buttonStyle(.bordered)
                .disabled(feed.isReadonlyPairing)
            }
        }
    }
}
#endif
