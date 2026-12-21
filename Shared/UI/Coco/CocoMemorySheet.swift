import SwiftUI

/// Clean, native sheet for inspecting, searching, adding, editing, pinning, and
/// deleting Coco's daemon-owned personal memories grouped by topic kind.
struct CocoMemorySheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    @State private var store = CocoMemoryStore()
    @State private var searchQuery = ""
    @State private var editingDraft: MemoryEditorDraft?

    private struct MemoryEditorDraft: Identifiable {
        let id = UUID()
        var existingID: String?
        var kind: CocoMemoryKind
        var pinned: Bool
        var content: String
        var tags: [String]
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("coco.memory.title")
                    .font(.headline)
                    .foregroundStyle(Palette.inkHeading)
                Spacer(minLength: 0)
                Button {
                    editingDraft = MemoryEditorDraft(
                        existingID: nil,
                        kind: .preference,
                        pinned: false,
                        content: "",
                        tags: []
                    )
                } label: {
                    Label("coco.memory.add", systemImage: "plus")
                }
                .disabled(appModel.client?.state != .ready)
                Button("action.done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.inkSecondary)
                    .font(.footnote)
                TextField("coco.memory.search.placeholder", text: $searchQuery)
                    .textFieldStyle(.plain)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Palette.inkSecondary)
                            .font(.footnote)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider()

            stateContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let error = store.errorMessage {
                Divider()
                Text(verbatim: error)
                    .font(.footnote)
                    .foregroundStyle(Palette.danger)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.pageCanvas)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 380, idealHeight: 480)
        .task(id: searchQuery) {
            try? await Task.sleep(for: .milliseconds(searchQuery.isEmpty ? 0 : 180))
            guard !Task.isCancelled else { return }
            await store.load(client: appModel.client, query: searchQuery)
        }
        .sheet(item: $editingDraft) { draft in
            CocoMemoryEditorSheet(
                initialKind: draft.kind,
                initialPinned: draft.pinned,
                initialContent: draft.content,
                isEditing: draft.existingID != nil,
                isSaving: store.isSaving
            ) { kind, pinned, content in
                await store.upsert(
                    client: appModel.client,
                    id: draft.existingID,
                    kind: kind,
                    pinned: pinned,
                    content: content,
                    tags: draft.tags
                )
            }
        }
        #else
        NavigationStack {
            stateContent
            .navigationTitle("coco.memory.title")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, prompt: Text("coco.memory.search.placeholder"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editingDraft = MemoryEditorDraft(
                            existingID: nil,
                            kind: .preference,
                            pinned: false,
                            content: "",
                            tags: []
                        )
                    } label: {
                        Label("coco.memory.add", systemImage: "plus")
                    }
                    .disabled(appModel.client?.state != .ready)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = store.errorMessage {
                    Text(verbatim: error)
                        .font(.footnote)
                        .foregroundStyle(Palette.danger)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.bar)
                }
            }
        }
        .task(id: searchQuery) {
            try? await Task.sleep(for: .milliseconds(searchQuery.isEmpty ? 0 : 180))
            guard !Task.isCancelled else { return }
            await store.load(client: appModel.client, query: searchQuery)
        }
        .sheet(item: $editingDraft) { draft in
            CocoMemoryEditorSheet(
                initialKind: draft.kind,
                initialPinned: draft.pinned,
                initialContent: draft.content,
                isEditing: draft.existingID != nil,
                isSaving: store.isSaving
            ) { kind, pinned, content in
                await store.upsert(
                    client: appModel.client,
                    id: draft.existingID,
                    kind: kind,
                    pinned: pinned,
                    content: content,
                    tags: draft.tags
                )
            }
        }
        #endif
    }

    @ViewBuilder
    private var stateContent: some View {
        if appModel.connectionState != .connected || appModel.client?.state != .ready,
           !store.hasLoadedOnce {
            ContentUnavailableView(
                "coco.memory.offline.title",
                systemImage: "wifi.slash",
                description: Text("coco.memory.offline.body")
            )
        } else if store.isLoading && !store.hasLoadedOnce {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.memories.isEmpty {
            ContentUnavailableView(
                searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "coco.memory.empty.title"
                    : "coco.memory.empty.search",
                systemImage: "brain.head.profile",
                description: Text("coco.memory.empty.body")
            )
        } else {
            memoryList
        }
    }

    private var memoryList: some View {
        #if os(macOS)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(store.groupedMemories, id: \.kind) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(LocalizedStringKey(group.kind.localizationKey))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.inkSecondary)
                            .padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, record in
                                if index > 0 {
                                    Divider()
                                        .padding(.leading, 12)
                                }
                                memoryRow(record)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                            }
                        }
                        .background(
                            Palette.elevatedCanvas,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                }
            }
            .padding(16)
        }
        #else
        List {
            ForEach(store.groupedMemories, id: \.kind) { group in
                Section(LocalizedStringKey(group.kind.localizationKey)) {
                    ForEach(group.items) { record in
                        memoryRow(record)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await store.load(client: appModel.client, query: searchQuery)
        }
        #endif
    }

    private func memoryRow(_ record: CocoMemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(verbatim: record.content)
                    .font(.body)
                    .foregroundStyle(Palette.inkPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if record.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Palette.accent)
                        .accessibilityLabel(Text("coco.memory.pinned"))
                }
            }
            HStack(spacing: 8) {
                Text(verbatim: record.id)
                    .font(.caption2.monospaced())
                    .foregroundStyle(Palette.inkSecondary)
                Spacer(minLength: 0)
                Text(Date(timeIntervalSince1970: TimeInterval(record.updatedAt) / 1000), style: .relative)
                    .font(.caption2)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            editingDraft = MemoryEditorDraft(
                existingID: record.id,
                kind: record.kind,
                pinned: record.pinned,
                content: record.content,
                tags: record.tags
            )
        }
        .contextMenu {
            Button {
                editingDraft = MemoryEditorDraft(
                    existingID: record.id,
                    kind: record.kind,
                    pinned: record.pinned,
                    content: record.content,
                    tags: record.tags
                )
            } label: {
                Label("coco.memory.edit", systemImage: "pencil")
            }
            Button {
                Task { await store.togglePin(record, client: appModel.client) }
            } label: {
                Label(
                    record.pinned ? "coco.memory.unpin" : "coco.memory.pin",
                    systemImage: record.pinned ? "pin.slash" : "pin"
                )
            }
            Divider()
            Button(role: .destructive) {
                Task { await store.delete(id: record.id, client: appModel.client) }
            } label: {
                Label("coco.memory.delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                Task { await store.delete(id: record.id, client: appModel.client) }
            } label: {
                Label("coco.memory.delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                Task { await store.togglePin(record, client: appModel.client) }
            } label: {
                Label(
                    record.pinned ? "coco.memory.unpin" : "coco.memory.pin",
                    systemImage: record.pinned ? "pin.slash" : "pin"
                )
            }
            .tint(Palette.accent)
        }
    }
}

private struct CocoMemoryEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var kind: CocoMemoryKind
    @State private var pinned: Bool
    @State private var content: String
    let isEditing: Bool
    let isSaving: Bool
    let onSave: (CocoMemoryKind, Bool, String) async -> Bool

    init(
        initialKind: CocoMemoryKind,
        initialPinned: Bool,
        initialContent: String,
        isEditing: Bool,
        isSaving: Bool,
        onSave: @escaping (CocoMemoryKind, Bool, String) async -> Bool
    ) {
        _kind = State(initialValue: initialKind)
        _pinned = State(initialValue: initialPinned)
        _content = State(initialValue: initialContent)
        self.isEditing = isEditing
        self.isSaving = isSaving
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("coco.memory.field.kind", selection: $kind) {
                    ForEach(CocoMemoryKind.allCases) { item in
                        Text(LocalizedStringKey(item.localizationKey)).tag(item)
                    }
                }
                Toggle("coco.memory.field.pinned", isOn: $pinned)
                Section("coco.memory.field.content") {
                    TextEditor(text: $content)
                        .frame(minHeight: 110)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEditing ? "coco.memory.edit" : "coco.memory.add")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("coco.memory.save") {
                        Task {
                            if await onSave(kind, pinned, content) {
                                dismiss()
                            }
                        }
                    }
                    .disabled(isSaving || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 280, idealHeight: 320)
        #endif
    }
}
