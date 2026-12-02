import SwiftUI

enum ComposerCompletionItem: Identifiable, Equatable {
    case skill(ComposerSkillItem)
    case file(ComposerFileItem)

    var id: String {
        switch self {
        case .skill(let s): return "skill:\(s.name)"
        case .file(let f): return "file:\(f.path)"
        }
    }
}

/// Native press feedback for touch completion rows without a static keyboard selection bar on iOS.
private struct CompletionRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat
    var isKeyboardSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .contentShape(Rectangle())
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isPressed {
            return Color.primary.opacity(0.07)
        }
        if isKeyboardSelected {
            return Palette.accent.opacity(0.11)
        }
        return Color.clear
    }
}

/// Minimal native completion sheet floating directly above `ComposerBar`.
/// Matches `ComposerFollowUpQueueView`'s curvature (`Radius.lg`), material, and hairline stroke.
/// Skills display `/<name>` with zero prefix icon; files show a quiet baseline-aligned doc glyph.
struct ComposerCompletionPopup: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.composerRecedes) private var recedes
    let items: [ComposerCompletionItem]
    let query: String
    let selectedIndex: Int
    let onSelect: (ComposerCompletionItem) -> Void

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                #if os(iOS)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider()
                                .opacity(0.38)
                                .padding(.leading, item.separatorLeadingInset)
                        }
                        iosRow(item: item)
                            .id(item.id)
                    }
                }
                .padding(.vertical, 4)
                #else
                VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        macRow(item: item, isSelected: index == selectedIndex)
                            .id(item.id)
                    }
                }
                .padding(5 * interfaceScale)
                #endif
            }
            #if os(iOS)
            .frame(maxHeight: 248)
            #else
            .frame(maxHeight: 224 * interfaceScale)
            #endif
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selectedIndex) { _, newIndex in
                guard items.indices.contains(newIndex) else { return }
                proxy.scrollTo(items[newIndex].id, anchor: .center)
            }
        }
        .background {
            if reduceTransparency {
                cardShape.fill(Palette.elevatedCanvas)
            } else {
                cardShape.fill(.regularMaterial)
            }
        }
        .overlay(cardShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
        .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 3)
        .opacity(recedes ? 0.5 : 1)
        .chatReadableColumn()
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.bottom, Space.sm)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.completion.popup")
    }

    #if os(iOS)
    @ViewBuilder
    private func iosRow(item: ComposerCompletionItem) -> some View {
        Button {
            onSelect(item)
        } label: {
            Group {
                switch item {
                case .skill(let skill):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(highlightedText("/" + skill.name, query: query, leadingSlash: true))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !skill.description.isEmpty {
                            Text(skill.description)
                                .font(.caption)
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .file(let file):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "doc")
                            .font(.footnote)
                            .foregroundStyle(Palette.inkTertiary)
                            .frame(width: 16, alignment: .center)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(highlightedText(file.name, query: query, leadingSlash: false))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !file.dir.isEmpty {
                                Text(file.dir + "/")
                                    .font(.caption)
                                    .foregroundStyle(Palette.inkTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 44, alignment: .leading)
        }
        .buttonStyle(CompletionRowButtonStyle(cornerRadius: 0, isKeyboardSelected: false))
    }
    #else
    @ViewBuilder
    private func macRow(item: ComposerCompletionItem, isSelected: Bool) -> some View {
        Button {
            onSelect(item)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm * interfaceScale) {
                switch item {
                case .skill(let skill):
                    Text(highlightedText("/" + skill.name, query: query, leadingSlash: true))
                        .interfaceFont(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if !skill.description.isEmpty {
                        Text(skill.description)
                            .interfaceFont(.footnote)
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                case .file(let file):
                    Image(systemName: "doc")
                        .interfaceFont(.footnote)
                        .foregroundStyle(isSelected ? Palette.accent : Palette.inkTertiary)
                        .frame(width: 15 * interfaceScale)
                    Text(highlightedText(file.name, query: query, leadingSlash: false))
                        .interfaceFont(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if !file.dir.isEmpty {
                        Text(file.dir + "/")
                            .interfaceFont(.footnote)
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10 * interfaceScale)
            .padding(.vertical, 7 * interfaceScale)
        }
        .buttonStyle(
            CompletionRowButtonStyle(
                cornerRadius: Radius.sm * interfaceScale,
                isKeyboardSelected: isSelected
            )
        )
    }
    #endif

    private func highlightedText(_ full: String, query: String, leadingSlash: Bool) -> AttributedString {
        var attributed = AttributedString(full)
        attributed.foregroundColor = Palette.inkPrimary
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return attributed }
        let searchStart = leadingSlash && full.hasPrefix("/") ? full.index(after: full.startIndex) : full.startIndex
        if let range = full.range(of: trimmed, options: .caseInsensitive, range: searchStart..<full.endIndex),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = Palette.accent
        }
        return attributed
    }
}

private extension ComposerCompletionItem {
    var separatorLeadingInset: CGFloat {
        switch self {
        case .skill: return 14
        case .file: return 40
        }
    }
}
