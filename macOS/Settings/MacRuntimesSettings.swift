import SwiftUI

struct MacRuntimesSettings: View {
    var isActive: Bool = true
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedHostID: String?
    @State private var store = HostCustomRuntimeStore()
    @State private var editorTarget: EditorTarget?

    private struct EditorTarget: Identifiable {
        let id = UUID()
        let item: CustomRuntimeItem?
    }

    private var selectedHost: HostInfo? {
        if let selectedHostID, let matched = appModel.hosts.first(where: { $0.hostID == selectedHostID }) {
            return matched
        }
        return appModel.selectedHost ?? appModel.hosts.first
    }

    private var canAddCustomRuntime: Bool {
        store.state == .loaded && !store.isReadonlyPairing && !store.baseRuntimes.isEmpty
    }

    var body: some View {
        Group {
            MacSettingsPageHeader("settings.runtimes") {
                if canAddCustomRuntime {
                    MacSettingsPillButton(
                        title: "settings.runtimes.add",
                        systemImage: "plus",
                        role: .primary
                    ) {
                        editorTarget = EditorTarget(item: nil)
                    }
                }
            }

            if appModel.hosts.isEmpty {
                MacSettingsCard {
                    ContentUnavailableView("hosts.empty.title", systemImage: "desktopcomputer")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24 * interfaceScale)
                }
            } else {
                if appModel.hosts.count > 1 {
                    MacSettingsCard {
                        MacSettingsRow {
                            MacSettingsRowLabel(title: "mac.settings.machine")
                        } trailing: {
                            Picker("", selection: Binding(
                                get: { selectedHost?.hostID ?? "" },
                                set: { selectedHostID = $0 }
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

                runtimeSections
            }
        }
        .task(id: ActivationKey(hostID: selectedHost?.hostID, isActive: isActive, connected: appModel.connectedHostID)) {
            guard isActive, let host = selectedHost else { return }
            let client = appModel.connectedHostID == host.hostID ? appModel.client : nil
            store.attach(client: client, hostID: host.hostID, access: appModel.connectedAccess)
            await store.refresh()
        }
        .sheet(item: $editorTarget) { target in
            CustomRuntimeEditorSheet(
                existing: target.item,
                baseRuntimes: store.baseRuntimes,
                existingIDs: Set(store.customRuntimes.map(\.id)),
                loadModels: { base in await store.loadModels(for: base) },
                onSave: { item in await store.save(item) }
            )
            .modifier(MacZoomContent())
        }
    }

    private struct ActivationKey: Hashable {
        let hostID: String?
        let isActive: Bool
        let connected: String?
    }

    @ViewBuilder
    private var runtimeSections: some View {
        if let actionError = store.actionError, !actionError.isEmpty {
            MacSettingsCard {
                MacSettingsRow {
                    HStack(spacing: 8 * interfaceScale) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(verbatim: actionError)
                            .interfaceFont(.caption)
                            .foregroundStyle(Palette.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } trailing: {
                    Button("action.retry") { Task { await store.refresh() } }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }

        switch store.state {
        case .loading:
            MacSettingsCard {
                HStack {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Spacer()
                }
                .padding(.vertical, 24 * interfaceScale)
            }

        case .hostUnsupported:
            MacSettingsCard {
                ContentUnavailableView {
                    Label("settings.runtimes", systemImage: "cpu")
                } description: {
                    Text("settings.runtimes.unsupported")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24 * interfaceScale)
            }

        case .failed(let message):
            MacSettingsCard {
                ContentUnavailableView {
                    Label("settings.runtimes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("action.retry") { Task { await store.refresh() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24 * interfaceScale)
            }

        case .loaded:
            if !store.baseRuntimes.isEmpty {
                builtInRuntimesCard
            }

            customRuntimesCard
        }
    }

    private var builtInRuntimesCard: some View {
        let columns = [
            GridItem(.flexible(), spacing: 8 * interfaceScale),
            GridItem(.flexible(), spacing: 8 * interfaceScale),
            GridItem(.flexible(), spacing: 8 * interfaceScale),
        ]

        return MacSettingsCard("settings.runtimes.builtin") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8 * interfaceScale) {
                ForEach(store.baseRuntimes, id: \.id) { runtime in
                    let logoName = Palette.runtimeLogoName(runtime.id) ?? Palette.runtimeLogoName(runtime.name)
                    let displayLabel = Palette.runtimeDisplayName(runtime.id).isEmpty
                        ? (runtime.name ?? runtime.id)
                        : Palette.runtimeDisplayName(runtime.id)
                    HStack(spacing: 8 * interfaceScale) {
                        Group {
                            if let logo = logoName {
                                Image(logo)
                                    .resizable()
                                    .renderingMode(.original)
                                    .scaledToFit()
                            } else {
                                Image(systemName: Palette.runtimeSymbol(runtime.id))
                                    .interfaceFont(.caption)
                                    .foregroundStyle(Palette.inkSecondary)
                            }
                        }
                        .frame(width: 16 * interfaceScale, height: 16 * interfaceScale)
                        .accessibilityHidden(true)

                        Text(verbatim: displayLabel)
                            .interfaceFont(.callout.weight(.medium))
                            .foregroundStyle(Palette.inkHeading)
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 5.5 * interfaceScale, height: 5.5 * interfaceScale)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 11 * interfaceScale)
                    .padding(.vertical, 9.5 * interfaceScale)
                    .background(
                        RoundedRectangle(cornerRadius: 8.5 * interfaceScale, style: .continuous)
                            .fill(MacSettingsSurface.subtleWell(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5 * interfaceScale, style: .continuous)
                            .strokeBorder(MacSettingsSurface.subtleHairline(for: colorScheme).opacity(0.65), lineWidth: 0.5)
                    )
                }
            }
            .padding(12 * interfaceScale)
        }
    }

    private var customRuntimesCard: some View {
        MacSettingsCard("settings.runtimes.custom") {
            if store.customRuntimes.isEmpty {
                HStack(alignment: .center, spacing: 14 * interfaceScale) {
                    MacSettingsIconWell(
                        symbol: "slider.horizontal.3",
                        tint: Palette.inkSecondary,
                        fill: MacSettingsSurface.subtleWell(for: colorScheme)
                    )

                    VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                        Text("settings.runtimes.empty")
                            .interfaceFont(.body.weight(.medium))
                            .foregroundStyle(Palette.inkHeading)
                        Text("settings.runtimes.empty_detail")
                            .interfaceFont(.caption)
                            .foregroundStyle(Palette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !store.isReadonlyPairing && !store.baseRuntimes.isEmpty {
                        MacSettingsPillButton(
                            title: "settings.runtimes.add",
                            systemImage: "plus",
                            role: .subtle
                        ) {
                            editorTarget = EditorTarget(item: nil)
                        }
                    }
                }
                .padding(.horizontal, 16 * interfaceScale)
                .padding(.vertical, 16 * interfaceScale)
            } else {
                ForEach(Array(store.customRuntimes.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        MacSettingsDivider()
                    }
                    runtimeRow(item)
                }
            }
        }
    }

    private func runtimeRow(_ item: CustomRuntimeItem) -> some View {
        MacSettingsRow {
            HStack(spacing: 12 * interfaceScale) {
                RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
                    .fill(MacSettingsSurface.subtleWell(for: colorScheme))
                    .frame(width: 32 * interfaceScale, height: 32 * interfaceScale)
                    .overlay {
                        if let logo = Palette.runtimeLogoName(item.baseRuntime) {
                            Image(logo)
                                .resizable()
                                .renderingMode(.original)
                                .scaledToFit()
                                .frame(width: 17 * interfaceScale, height: 17 * interfaceScale)
                                .opacity(item.enabled ? 1.0 : 0.45)
                        } else {
                            Image(systemName: Palette.runtimeSymbol(item.baseRuntime))
                                .interfaceFont(.caption)
                                .foregroundStyle(Palette.inkSecondary)
                        }
                    }
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2.5 * interfaceScale) {
                    HStack(spacing: 6 * interfaceScale) {
                        Text(verbatim: item.displayName)
                            .interfaceFont(.body.weight(.medium))
                            .foregroundStyle(item.enabled ? Palette.inkHeading : Palette.inkSecondary)
                            .lineLimit(1)
                        Text(verbatim: "corral \(item.id)")
                            .interfaceFont(.caption2.monospaced())
                            .foregroundStyle(Palette.inkSecondary)
                            .padding(.horizontal, 6 * interfaceScale)
                            .padding(.vertical, 1.5 * interfaceScale)
                            .background(Capsule().fill(MacSettingsSurface.subtleWell(for: colorScheme)))
                            .lineLimit(1)
                    }
                    Text(verbatim: item.summaryLine)
                        .interfaceFont(.caption)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        } trailing: {
            if !store.isReadonlyPairing {
                HStack(spacing: 6 * interfaceScale) {
                    MacSettingsPillButton(title: "settings.runtimes.edit_short", role: .subtle) {
                        editorTarget = EditorTarget(item: item)
                    }

                    MacSettingsIconButton(
                        systemImage: "trash",
                        helpKey: "settings.runtimes.delete",
                        hoverTint: Palette.danger
                    ) {
                        Task { await store.remove(id: item.id) }
                    }
                }
            }
        }
        .contextMenu {
            if !store.isReadonlyPairing {
                Button("settings.runtimes.edit_short") {
                    editorTarget = EditorTarget(item: item)
                }
                Button("settings.runtimes.delete", role: .destructive) {
                    Task { await store.remove(id: item.id) }
                }
            }
        }
    }
}
