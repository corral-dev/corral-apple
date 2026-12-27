import SwiftUI

struct CustomRuntimeEditorSheet: View {
    let existing: CustomRuntimeItem?
    let baseRuntimes: [RuntimeEntry]
    let existingIDs: Set<String>
    let loadModels: (String) async -> [RuntimeModelChoice]
    let onSave: (CustomRuntimeItem) async -> String?

    @Environment(\.dismiss) private var dismiss

    @State private var idText: String
    @State private var idManuallyEdited: Bool
    @State private var nameText: String
    @State private var baseRuntime: String
    @State private var modelText: String
    @State private var effortText: String
    @State private var extraArgsText: String
    @State private var enabled: Bool

    @State private var models: [RuntimeModelChoice] = []
    @State private var isLoadingModels = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        existing: CustomRuntimeItem?,
        baseRuntimes: [RuntimeEntry],
        existingIDs: Set<String> = [],
        loadModels: @escaping (String) async -> [RuntimeModelChoice],
        onSave: @escaping (CustomRuntimeItem) async -> String?
    ) {
        self.existing = existing
        self.baseRuntimes = baseRuntimes
        self.existingIDs = existingIDs
        self.loadModels = loadModels
        self.onSave = onSave
        _idText = State(initialValue: existing?.id ?? "")
        _idManuallyEdited = State(initialValue: existing != nil)
        _nameText = State(initialValue: existing?.name ?? "")
        let initialBase = existing?.baseRuntime ?? baseRuntimes.first?.id ?? "pi"
        _baseRuntime = State(initialValue: initialBase)
        _modelText = State(initialValue: existing?.model ?? "")
        _effortText = State(initialValue: existing?.effort ?? "")
        _extraArgsText = State(initialValue: (existing?.extraArgs ?? []).joined(separator: " "))
        _enabled = State(initialValue: existing?.enabled ?? true)
    }

    private var suggestedIDPlaceholder: String {
        let suggested = CustomRuntimeItem.suggestShortID(
            baseRuntime: baseRuntime,
            model: modelText,
            effort: supportsEffort ? effortText : nil,
            existingIDs: existingIDs
        )
        return suggested.isEmpty ? "ds" : suggested
    }

    private var shortNameBinding: Binding<String> {
        Binding(
            get: { idText },
            set: { newValue in
                idText = newValue
                idManuallyEdited = !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        )
    }

    private func syncSuggestedID() {
        guard !isEditing && !idManuallyEdited else { return }
        idText = CustomRuntimeItem.suggestShortID(
            baseRuntime: baseRuntime,
            model: modelText,
            effort: supportsEffort ? effortText : nil,
            existingIDs: existingIDs
        )
    }

    private var isEditing: Bool { existing != nil }

    private var supportsEffort: Bool {
        let low = baseRuntime.lowercased()
        return low != "cursor" && low != "opencode"
    }

    private var availableEfforts: [String] {
        let trimmed = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let matched = models.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }),
           !matched.efforts.isEmpty {
            return matched.efforts
        }
        return ["low", "medium", "high", "xhigh", "max"]
    }

    private var commandPreview: String? {
        let trimmedID = idText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedModel = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty || !trimmedModel.isEmpty else { return nil }
        let idLabel = trimmedID.isEmpty ? "<id>" : trimmedID
        let shortModel = trimmedModel.isEmpty
            ? "<model>"
            : (trimmedModel.split(separator: "/").last.map(String.init) ?? trimmedModel)
        var parts = [baseRuntime, "--model", shortModel]
        let eff = effortText.trimmingCharacters(in: .whitespacesAndNewlines)
        if supportsEffort && !eff.isEmpty {
            if baseRuntime.lowercased() == "pi" {
                parts.append(contentsOf: ["--thinking", eff])
            } else if baseRuntime.lowercased() == "codex" {
                parts.append("effort=\(eff)")
            } else {
                parts.append(contentsOf: ["--effort", eff])
            }
        }
        let args = extraArgsText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !args.isEmpty {
            parts.append(args)
        }
        return "corral \(idLabel) → \(parts.joined(separator: " "))"
    }

    private var canSubmit: Bool {
        !isSaving
            && !idText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !baseRuntime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        #if os(macOS)
        editorForm
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
        #else
        NavigationStack {
            editorForm
                .navigationTitle(isEditing ? "settings.runtimes.edit" : "settings.runtimes.add")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("action.cancel") { dismiss() }
                            .disabled(isSaving)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("settings.runtimes.save") {
                            Task { await save() }
                        }
                        .disabled(!canSubmit)
                    }
                }
        }
        #endif
    }

    private var editorForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            Text(isEditing ? "settings.runtimes.edit" : "settings.runtimes.add")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 6)
            #endif

            Form {
                Section {
                    Picker("settings.runtimes.field.base", selection: $baseRuntime) {
                        ForEach(baseRuntimes) { rt in
                            HStack(spacing: 6) {
                                if let logo = Palette.runtimeLogoName(rt.id) {
                                    Image(logo)
                                        .resizable()
                                        .renderingMode(.original)
                                        .scaledToFit()
                                        .frame(width: 15, height: 15)
                                }
                                Text(verbatim: rt.displayName)
                            }
                            .tag(rt.id)
                        }
                    }

                    LabeledContent("settings.runtimes.field.model") {
                        HStack(spacing: 6) {
                            TextField("", text: $modelText, prompt: Text("provider/model"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                            if isLoadingModels {
                                ProgressView()
                                    .controlSize(.small)
                            } else if !models.isEmpty {
                                Menu {
                                    ForEach(models) { m in
                                        Button {
                                            modelText = m.id
                                            if !effortText.isEmpty && !m.efforts.isEmpty && !m.efforts.contains(effortText) {
                                                effortText = ""
                                            }
                                            syncSuggestedID()
                                        } label: {
                                            Text(verbatim: m.label == m.id ? m.id : "\(m.label) (\(m.id))")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
                                }
                                #if os(macOS)
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                #endif
                            }
                        }
                    }

                    if supportsEffort {
                        Picker("settings.runtimes.field.effort", selection: $effortText) {
                            Text("settings.runtimes.effort.default").tag("")
                            ForEach(availableEfforts, id: \.self) { level in
                                Text(verbatim: level).tag(level)
                            }
                        }
                    }
                }

                Section {
                    if isEditing {
                        LabeledContent("settings.runtimes.field.id") {
                            Text(verbatim: idText)
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        TextField("settings.runtimes.field.id", text: shortNameBinding, prompt: Text(verbatim: suggestedIDPlaceholder))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                    }

                    TextField("settings.runtimes.field.name", text: $nameText, prompt: Text("DeepSeek Flash"))

                    TextField("settings.runtimes.field.extra_args", text: $extraArgsText, prompt: Text("--no-skills"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    if isEditing {
                        Toggle("settings.runtimes.field.enabled", isOn: $enabled)
                    }
                } footer: {
                    if let preview = commandPreview {
                        Text(verbatim: preview)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if let errorMessage, !errorMessage.isEmpty {
                    Section {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(Palette.danger)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            .scrollContentBackground(.hidden)
            .background(Palette.pageCanvas)
            #endif
            #if os(macOS)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            #endif

            #if os(macOS)
            HStack {
                Spacer()
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("action.cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button("settings.runtimes.save") {
                    Task { await save() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .padding(.top, 4)
            #endif
        }
        .onChange(of: baseRuntime) { _, newBase in
            let wasSuggested = !modelText.isEmpty && models.contains {
                $0.id.caseInsensitiveCompare(modelText) == .orderedSame
            }
            effortText = ""
            if !isEditing && wasSuggested {
                modelText = ""
            }
            if newBase.lowercased() == "cursor" || newBase.lowercased() == "opencode" {
                effortText = ""
            }
            syncSuggestedID()
        }
        .onChange(of: modelText) { _, _ in
            syncSuggestedID()
        }
        .onChange(of: effortText) { _, _ in
            syncSuggestedID()
        }
        .task(id: baseRuntime) {
            isLoadingModels = true
            models = await loadModels(baseRuntime)
            isLoadingModels = false
        }
    }

    private func save() async {
        guard canSubmit else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let parsedArgs = Self.splitArgs(extraArgsText)
        let effectiveEffort = supportsEffort ? effortText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let item = CustomRuntimeItem(
            id: idText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            name: nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : nameText.trimmingCharacters(in: .whitespacesAndNewlines),
            baseRuntime: baseRuntime,
            model: modelText.trimmingCharacters(in: .whitespacesAndNewlines),
            effort: effectiveEffort.isEmpty ? nil : effectiveEffort,
            extraArgs: parsedArgs,
            enabled: enabled,
            available: true
        )
        if let err = await onSave(item) {
            errorMessage = err
        } else {
            dismiss()
        }
    }

    static func splitArgs(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escape = false
        for ch in raw {
            if escape {
                current.append(ch)
                escape = false
                continue
            }
            if ch == "\\" && quote != "'" {
                escape = true
                continue
            }
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
