#if os(iOS)
import SwiftUI

struct HostPluginsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase

    let host: HostInfo
    @State private var feed: HostPluginFeed
    @State private var hapticScope = HapticScope()
    @State private var removeTarget: HostPluginItem?
    @State private var purgeDataOnRemove = false
    @State private var showVoiceSettings = false
    @State private var showProUpgrade = false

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
                    LabeledContent {
                        Button("action.retry") {
                            Task { await feed.refresh() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .lineLimit(1)
                        .fixedSize()
                    } label: {
                        Label {
                            Text(verbatim: error)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Palette.attentionWaiting)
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
                        Spacer()
                    }
                    .padding(.vertical, 8)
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
                }

            case .ready(let snapshot):
                readySections(snapshot: snapshot)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas)
        .navigationTitle("settings.plugins")
        .navigationBarTitleDisplayMode(.inline)
        .hapticScope(hapticScope)
        .refreshable {
            await feed.refresh()
        }
        .task {
            await feed.activate(appModel: appModel)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !feed.isRefreshing {
                Task { await feed.refresh() }
            }
        }
        .onDisappear {
            feed.deactivate()
        }
        .sheet(isPresented: $showVoiceSettings) {
            VoiceInputPluginRegistry.shared.plugin.makeSettingsSheet()
        }
        .sheet(isPresented: $showProUpgrade) {
            AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
        }
        .sheet(item: $removeTarget) { plugin in
            NavigationStack {
                Form {
                    Section {
                        Text("plugins.remove_confirm.message \(plugin.name)")
                            .font(.subheadline)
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
                .scrollContentBackground(.hidden)
                .background(Palette.pageCanvas)
                .navigationTitle(Text("plugins.remove_confirm.title \(plugin.name)"))
                .navigationBarTitleDisplayMode(.inline)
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

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .font(.footnote.weight(.medium))
            .textCase(nil)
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
            sectionHeader("plugins.installed")
        } footer: {
            if let backend = snapshot.skillSyncBackend, !backend.isEmpty, backend != "none" {
                Text("plugins.skills_synced_via \(backend)")
                    .font(.footnote)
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
            Section {
                ForEach(installable) { item in
                    catalogRow(item: item)
                }
            } header: {
                sectionHeader("plugins.available")
            }
        }

        if !snapshot.pathPlugins.isEmpty {
            Section {
                ForEach(snapshot.pathPlugins) { ext in
                    HStack(spacing: 10) {
                        pluginIconBadge(
                            symbol: "terminal",
                            tint: .secondary,
                            fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
                        )
                        Text(verbatim: "corral-\(ext.command)")
                            .fontWeight(.medium)
                        Spacer(minLength: 8)
                        Text(verbatim: ext.entrypoint)
                            .font(.caption.monospaced())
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

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                pluginIconBadge(symbol: "waveform", tint: proInk, fill: proBg)
                    .padding(.top, 2)

                Button {
                    showVoiceSettings = true
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("voice.input.settings")
                                .fontWeight(.medium)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("voice.plugin.badge_pro")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(proInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(proBg))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Text("voice.plugin.description")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 4) {
                            Text(verbatim: plugin.statusSummary(for: locale))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.secondary.opacity(0.6))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle("", isOn: Binding(
                    get: { plugin.isUserEnabled },
                    set: { plugin.isUserEnabled = $0 }
                ))
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(Text("voice.input.settings"))
            }

            if !plugin.isEntitled && AccountPluginRegistry.shared.isAvailable {
                Button {
                    showProUpgrade = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                        Text("voice.plugin.status_upgrade")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(proInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(proBg))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .padding(.leading, 44)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func installedRow(plugin: HostPluginItem) -> some View {
        let isRunning = plugin.operation?.isRunning == true || feed.pendingPlugins.contains(plugin.name)

        HStack(alignment: .top, spacing: 12) {
            pluginIconBadge(
                symbol: Self.symbol(forPluginName: plugin.name),
                tint: plugin.enabled ? Palette.accent : .secondary,
                fill: plugin.enabled
                    ? Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.10)
                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
            )
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: plugin.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if !plugin.version.isEmpty {
                        Text(verbatim: "v\(plugin.version)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            )
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let latest = plugin.updateAvailable, !latest.isEmpty {
                        Text(verbatim: "↑ v\(latest)")
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(Palette.accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                            )
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if !plugin.isHealthy {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Palette.attentionWaiting)
                    }
                }
                if !plugin.description.isEmpty {
                    Text(verbatim: plugin.description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !plugin.isHealthy, let issue = plugin.issue, !issue.isEmpty {
                    Text(verbatim: issue)
                        .font(.caption)
                        .foregroundStyle(Palette.attentionWaiting)
                }
                if !plugin.commands.isEmpty {
                    Text(verbatim: plugin.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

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
                .fixedSize()
                .accessibilityLabel(Text(verbatim: plugin.name))
                .disabled(feed.isReadonlyPairing)
            }
        }
        .padding(.vertical, 2)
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

        HStack(alignment: .center, spacing: 12) {
            pluginIconBadge(
                symbol: Self.symbol(forPluginName: item.name),
                tint: .secondary,
                fill: Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if !item.latestVersion.isEmpty {
                        Text(verbatim: "v\(item.latestVersion)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            )
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if !item.description.isEmpty {
                    Text(verbatim: item.description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.commands.isEmpty {
                    Text(verbatim: item.commands.map { "corral \($0)" }.joined(separator: " · "))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

            if isRunning {
                ProgressView()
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
        .padding(.vertical, 2)
    }

    private func pluginIconBadge(symbol: String, tint: Color, fill: Color) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(fill)
            .frame(width: 32, height: 32)
            .overlay {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
    }

    private static func symbol(forPluginName name: String) -> String {
        switch name.lowercased() {
        case "a2a": "arrow.left.arrow.right"
        case "smartlist": "sparkles.rectangle.stack"
        case "subswap": "gauge.with.dots.needle.33percent"
        default: "puzzlepiece.extension"
        }
    }
}
#endif
