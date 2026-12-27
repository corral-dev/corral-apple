import SwiftUI

/// Two-column model & per-model reasoning effort picker anchored to `ComposerBar`.
/// Left column lists available models; right column dynamically shows the selected
/// model's supported reasoning efforts so model + effort switch atomically in one RPC.
struct ComposerModelPickerPopover: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let catalog: SessionModelsResponse
    let currentModelRaw: String?
    let currentEffortRaw: String?
    let onApply: (_ model: String?, _ effort: String?) -> Void
    let onDismiss: () -> Void

    @State private var selectedModelID: String = ""
    @State private var searchText: String = ""
    @State private var hoveredModelID: String?
    @State private var hoveredEffort: String?

    private var duplicateShortNames: Set<String> {
        var seen: Set<String> = []
        var dups: Set<String> = []
        for opt in catalog.models {
            let key = ComposerModelFormatter.shortenModel(opt.label).lowercased()
            if !seen.insert(key).inserted { dups.insert(key) }
        }
        return dups
    }

    private var filteredModels: [SessionModelOption] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return catalog.models }
        return catalog.models.filter { opt in
            opt.id.lowercased().contains(q)
                || opt.label.lowercased().contains(q)
                || (opt.provider?.lowercased().contains(q) == true)
        }
    }

    private var resolvedActive: (model: SessionModelOption?, effort: String?) {
        catalog.resolvedSelection(model: currentModelRaw, effort: currentEffortRaw)
    }

    private var selectedModel: SessionModelOption? {
        catalog.models.first(where: { $0.id == selectedModelID })
            ?? resolvedActive.model
    }

    private var activeModelID: String? {
        resolvedActive.model?.id
            ?? currentModelRaw
            ?? catalog.currentModel
    }

    private var activeEffortKey: String? {
        resolvedActive.effort?.lowercased()
    }

    private var selectedEfforts: [String] {
        guard catalog.canSwitchEffort else { return [] }
        if let model = selectedModel {
            return model.efforts
        }
        return catalog.efforts
    }

    private var showsModelColumn: Bool {
        catalog.canSwitchModel && catalog.models.count > 1
    }

    private var showsEffortColumn: Bool {
        catalog.canSwitchEffort && (
            catalog.models.contains(where: { $0.efforts.count > 1 })
                || catalog.efforts.count > 1
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if showsModelColumn {
                modelColumn
                    .frame(width: modelColumnWidth, alignment: .topLeading)
            }
            if showsModelColumn && showsEffortColumn {
                Divider()
                    .opacity(0.45)
            }
            if showsEffortColumn {
                effortColumn
                    .frame(width: effortColumnWidth, alignment: .topLeading)
            }
        }
        .frame(height: popoverHeight)
        .onAppear {
            if selectedModelID.isEmpty {
                selectedModelID = activeModelID ?? ""
            }
        }
        // Effort hover is cleared only by its own row's exit. Resetting it when the
        // hover-previewed model changes races the pointer entering an effort row and
        // left the reasoning-effort column without any hover highlight.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.model_picker.popover")
    }

    private var modelColumnWidth: CGFloat {
        #if os(iOS)
        showsEffortColumn ? 196 : 250
        #else
        (showsEffortColumn ? 236 : 268) * interfaceScale
        #endif
    }

    private var effortColumnWidth: CGFloat {
        #if os(iOS)
        136
        #else
        160 * interfaceScale
        #endif
    }

    private var popoverHeight: CGFloat {
        let rowCount = max(catalog.models.count, selectedEfforts.count)
        let clamped = min(max(rowCount, 4), 9)
        let extraSearch: CGFloat = catalog.models.count > 10 ? 34 : 0
        #if os(iOS)
        // The native presentation adds 13 pt outside the content frame.
        let contentLimit: CGFloat = 290 - 13
        return min(CGFloat(clamped) * 34 + 44 + extraSearch, contentLimit)
        #else
        return (CGFloat(clamped) * 28 + 38 + extraSearch) * interfaceScale
        #endif
    }

    private var modelColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("composer.model_section")
                .interfaceFont(.caption.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12 * interfaceScale)
                .padding(.top, 10 * interfaceScale)
                .padding(.bottom, 6 * interfaceScale)

            if catalog.models.count > 10 {
                HStack(spacing: 6 * interfaceScale) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11 * interfaceScale))
                        .foregroundStyle(Palette.inkTertiary)
                    TextField("composer.model_search", text: $searchText)
                        .textFieldStyle(.plain)
                        .interfaceFont(.caption)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11 * interfaceScale))
                                .foregroundStyle(Palette.inkTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8 * interfaceScale)
                .padding(.vertical, 5 * interfaceScale)
                .background(
                    RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .padding(.horizontal, 8 * interfaceScale)
                .padding(.bottom, 6 * interfaceScale)
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2 * interfaceScale) {
                    ForEach(filteredModels) { option in
                        modelRow(option)
                    }
                }
                .padding(.horizontal, 6 * interfaceScale)
                .padding(.bottom, 8 * interfaceScale)
            }
        }
    }

    private func modelRow(_ option: SessionModelOption) -> some View {
        let isPreviewed = option.id == selectedModel?.id
        let isActive = option.id == activeModelID
        let isHovered = hoveredModelID == option.id
        let shortName = ComposerModelFormatter.shortenModel(option.label)
        let showProvider = duplicateShortNames.contains(shortName.lowercased())
            && (option.provider?.isEmpty == false)
        let hasMultipleEfforts = catalog.canSwitchEffort && option.efforts.count > 1

        return Button {
            handleModelTap(option, hasMultipleEfforts: hasMultipleEfforts)
        } label: {
            HStack(spacing: 6 * interfaceScale) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: shortName)
                        .interfaceFont(.subheadline.weight(isActive || isPreviewed ? .semibold : .regular))
                        .foregroundStyle(isPreviewed || isHovered ? Color.primary : Palette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if showProvider, let provider = option.provider {
                        Text(verbatim: provider)
                            .interfaceFont(.caption2)
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 4)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10 * interfaceScale, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                } else if hasMultipleEfforts && isPreviewed {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9 * interfaceScale, weight: .semibold))
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .padding(.horizontal, 8 * interfaceScale)
            #if os(iOS)
            .padding(.vertical, 7)
            #else
            .padding(.vertical, 5 * interfaceScale)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
                    .fill(
                        isPreviewed
                            ? Palette.accent.opacity(0.14)
                            : (isHovered ? Palette.accent.opacity(0.08) : Color.clear)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredModelID = option.id
                #if os(macOS)
                if showsEffortColumn {
                    selectedModelID = option.id
                }
                #endif
            } else if hoveredModelID == option.id {
                hoveredModelID = nil
            }
        }
    }

    private var effortColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("composer.effort_section")
                .interfaceFont(.caption.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12 * interfaceScale)
                .padding(.top, 10 * interfaceScale)
                .padding(.bottom, 6 * interfaceScale)

            if selectedEfforts.count > 1 {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                        ForEach(selectedEfforts, id: \.self) { level in
                            effortRow(level)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6 * interfaceScale)
                    .padding(.bottom, 8 * interfaceScale)
                }
            } else {
                Text("composer.effort_unsupported")
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.inkTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12 * interfaceScale)
                    .padding(.top, 4 * interfaceScale)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func effortRow(_ level: String) -> some View {
        let normalizedLevel = level.lowercased()
        let isViewingActiveModel = selectedModel?.id == activeModelID || !showsModelColumn
        let isCurrentEffort = isViewingActiveModel && activeEffortKey == normalizedLevel
        let isDefaultEffort = !isViewingActiveModel
            && selectedModel?.defaultEffort?.lowercased() == normalizedLevel
        let isHovered = hoveredEffort == normalizedLevel
        let title = ComposerModelFormatter.formatEffort(level) ?? level
        let rowFill: Color = if isHovered {
            Palette.accent.opacity(0.14)
        } else if isCurrentEffort {
            Palette.accent.opacity(0.10)
        } else {
            Color.clear
        }

        return Button {
            handleEffortTap(level)
        } label: {
            HStack(spacing: 6 * interfaceScale) {
                Text(verbatim: title)
                    .interfaceFont(.subheadline.weight(isCurrentEffort || isHovered ? .semibold : .regular))
                    .foregroundStyle(isCurrentEffort || isHovered ? Color.primary : Palette.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isCurrentEffort {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10 * interfaceScale, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                } else if isDefaultEffort {
                    Text("composer.effort_default")
                        .interfaceFont(.caption2)
                        .foregroundStyle(Palette.inkTertiary)
                }
            }
            .padding(.horizontal, 8 * interfaceScale)
            #if os(iOS)
            .padding(.vertical, 7)
            #else
            .padding(.vertical, 5 * interfaceScale)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
                    .fill(rowFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredEffort = normalizedLevel
            } else if hoveredEffort == normalizedLevel {
                hoveredEffort = nil
            }
        }
    }

    private func handleModelTap(_ option: SessionModelOption, hasMultipleEfforts: Bool) {
        let isAlreadyPreviewed = selectedModelID == option.id
        selectedModelID = option.id

        // If the model has no selectable effort or the user taps the already-previewed model,
        // commit immediately (keeping current effort if valid, else falling back to model default).
        if !hasMultipleEfforts || !showsEffortColumn || isAlreadyPreviewed {
            let isSameModel = option.id == activeModelID
            guard !isSameModel else {
                onDismiss()
                return
            }
            let nextEffort: String? = {
                guard hasMultipleEfforts else { return nil }
                if let cur = activeEffortKey,
                   option.efforts.contains(where: { $0.lowercased() == cur }) {
                    return cur
                }
                return option.defaultEffort ?? option.efforts.first
            }()
            onApply(option.id, nextEffort)
            onDismiss()
        }
    }

    private func handleEffortTap(_ level: String) {
        let targetModel = showsModelColumn ? selectedModel?.id : nil
        let isSameModel = targetModel == nil || targetModel == activeModelID
        let isSameEffort = activeEffortKey == level.lowercased()
        if isSameModel && isSameEffort {
            onDismiss()
            return
        }
        onApply(isSameModel ? nil : targetModel, level)
        onDismiss()
    }
}
