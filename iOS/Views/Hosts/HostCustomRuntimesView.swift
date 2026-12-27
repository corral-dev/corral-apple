#if os(iOS)
import SwiftUI

struct HostCustomRuntimesView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.colorScheme) private var colorScheme

    let host: HostInfo
    @State private var store = HostCustomRuntimeStore()
    @State private var editorTarget: EditorTarget?

    private struct EditorTarget: Identifiable {
        let id = UUID()
        let item: CustomRuntimeItem?
    }

    var body: some View {
        Form {
            if let actionError = store.actionError, !actionError.isEmpty {
                Section {
                    Text(verbatim: actionError)
                        .foregroundStyle(Palette.danger)
                        .font(.callout)
                }
            }

            switch store.state {
            case .loading:
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            case .hostUnsupported:
                Section {
                    ContentUnavailableView {
                        Label("settings.runtimes", systemImage: "cpu")
                    } description: {
                        Text("settings.runtimes.unsupported")
                    }
                }
            case .failed(let message):
                Section {
                    ContentUnavailableView {
                        Label("settings.runtimes", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: message)
                    } actions: {
                        Button("action.retry") { Task { await store.refresh() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            case .loaded:
                Section {
                    if store.customRuntimes.isEmpty {
                        Text("settings.runtimes.empty")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.customRuntimes) { item in
                            Button {
                                guard !store.isReadonlyPairing else { return }
                                editorTarget = EditorTarget(item: item)
                            } label: {
                                HStack(spacing: Space.md) {
                                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                                        .frame(width: 32, height: 32)
                                        .overlay {
                                            if let logo = Palette.runtimeLogoName(item.baseRuntime) {
                                                Image(logo)
                                                    .resizable()
                                                    .renderingMode(.original)
                                                    .scaledToFit()
                                                    .frame(width: 19, height: 19)
                                                    .opacity(item.enabled ? 1.0 : 0.45)
                                            } else {
                                                Image(systemName: "cpu")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(Palette.inkSecondary)
                                            }
                                        }
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(verbatim: item.displayName)
                                                .fontWeight(.medium)
                                                .foregroundStyle(item.enabled ? Palette.inkHeading : Palette.inkSecondary)
                                                .lineLimit(1)
                                            Text(verbatim: "corral \(item.id)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(Palette.inkSecondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(
                                                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                                                )
                                                .lineLimit(1)
                                                .fixedSize()
                                        }
                                        Text(verbatim: item.summaryLine)
                                            .font(.caption)
                                            .foregroundStyle(Palette.inkSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: Space.xs)
                                    if !store.isReadonlyPairing {
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Palette.inkTertiary)
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                if !store.isReadonlyPairing {
                                    Button("settings.runtimes.delete", role: .destructive) {
                                        Task { await store.remove(id: item.id) }
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("settings.runtimes.custom")
                        .font(.footnote.weight(.medium))
                        .textCase(nil)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.pageCanvas)
        .navigationTitle("settings.runtimes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .loaded = store.state, !store.isReadonlyPairing, !store.baseRuntimes.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editorTarget = EditorTarget(item: nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .tint(.primary)
                    .accessibilityLabel("settings.runtimes.add")
                }
            }
        }
        .task(id: appModel.connectedHostID) {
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
        }
    }
}
#endif
