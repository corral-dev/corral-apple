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

/// Minimal native completion list floating directly above `ComposerBar`.
/// Skills show `/<name>` with zero prefix glyph; files show a quiet doc symbol + filename + relative directory.
struct ComposerCompletionPopup: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let items: [ComposerCompletionItem]
    let query: String
    let selectedIndex: Int
    let onSelect: (ComposerCompletionItem) -> Void

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md * interfaceScale, style: .continuous)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        row(item: item, isSelected: index == selectedIndex)
                            .id(item.id)
                    }
                }
                .padding(5 * interfaceScale)
            }
            .frame(maxHeight: 220 * interfaceScale)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selectedIndex) { _, newIndex in
                guard items.indices.contains(newIndex) else { return }
                proxy.scrollTo(items[newIndex].id, anchor: .center)
            }
        }
        .background(Palette.elevatedCanvas, in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 4)
        .chatReadableColumn()
        .interfacePadding(.horizontal, Space.base)
        .interfacePadding(.bottom, Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.completion.popup")
    }

    @ViewBuilder
    private func row(item: ComposerCompletionItem, isSelected: Bool) -> some View {
        Button {
            onSelect(item)
        } label: {
            HStack(spacing: Space.sm * interfaceScale) {
                switch item {
                case .skill(let skill):
                    Text(highlightedText("/" + skill.name, query: query, leadingSlash: true))
                        .interfaceFont(.subheadline.weight(.medium).monospaced())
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
                    #if os(iOS)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(highlightedText(file.name, query: query, leadingSlash: false))
                            .interfaceFont(.subheadline.weight(.medium).monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !file.dir.isEmpty {
                            Text(file.dir + "/")
                                .interfaceFont(.caption.monospaced())
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    #else
                    Text(highlightedText(file.name, query: query, leadingSlash: false))
                        .interfaceFont(.subheadline.weight(.medium).monospaced())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if !file.dir.isEmpty {
                        Text(file.dir + "/")
                            .interfaceFont(.footnote.monospaced())
                            .foregroundStyle(Palette.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    #endif
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, Space.sm * interfaceScale)
            .padding(.vertical, 7 * interfaceScale)
            #if os(iOS)
            .frame(minHeight: 40)
            #endif
            .background(
                RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous)
                    .fill(isSelected ? Palette.accent.opacity(0.11) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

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
