import SwiftUI

enum ToolCallPresentation {
    static func title(for tool: ToolCall) -> String {
        tool.name.isEmpty ? tool.kind : tool.name
    }

    static func iconName(for kind: String) -> String {
        switch kind.lowercased() {
        case "bash", "shell", "terminal": "terminal"
        case "read", "file_read": "doc.text"
        case "write", "edit", "file_write": "pencil"
        case "search", "grep", "glob": "magnifyingglass"
        case "ask", "question", "prompt": "questionmark.circle"
        case "web", "fetch": "globe"
        default: "wrench.and.screwdriver"
        }
    }
}

/// Compact summary row shown in the Agent Activity list (icon, title, up to two
/// lines of summary, and a disclosure chevron). Tapping opens `ToolDetailView`.
struct ToolCardView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let tool: ToolCall
    #if os(macOS)
    var isGrouped = false
    #endif

    @ViewBuilder
    var body: some View {
        #if os(macOS)
        if isGrouped {
            rowContent
                .contentShape(Rectangle())
        } else {
            standaloneCard
        }
        #else
        standaloneCard
        #endif
    }

    private var rowContent: some View {
        HStack(spacing: Space.sm * interfaceScale) {
            Image(systemName: ToolCallPresentation.iconName(for: tool.kind))
                .interfaceFont(.subheadline)
                .foregroundStyle(Palette.inkSecondary)
                .interfaceFrame(width: 22)
            VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                Text(ToolCallPresentation.title(for: tool))
                    .sessionFont(.toolTitle)
                    .foregroundStyle(Palette.inkHeading)
                    .lineLimit(1)
                if !tool.summary.isEmpty {
                    Text(tool.summary)
                        .sessionFont(.toolMeta)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .interfaceFont(.caption2.weight(.semibold))
                .foregroundStyle(Palette.inkTertiary)
        }
    }

    private var standaloneCard: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
        return rowContent
            .interfacePadding(Space.md)
            .background(Palette.elevatedCanvas, in: shape)
            .overlay {
                shape
                    .strokeBorder(
                        Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.065),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.03),
                radius: 6,
                y: 2
            )
            .contentShape(shape)
    }
}

/// Full detail view for a single tool action selected from the Agent Activity list.
struct ToolDetailView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let tool: ToolCall
    var isLoadingDetail: Bool = false
    var detailError: String? = nil
    #if os(macOS)
    var isGrouped: Bool = false
    #endif
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md * interfaceScale) {
            headerSection

            if isLoadingDetail && tool.needsDetailFetch {
                ProgressView()
                    #if os(macOS)
                    .interfaceControlSize(.small)
                    #endif
                    .interfaceFrame(maxWidth: .infinity)
                    .interfacePadding(.vertical, Space.base)
            } else if tool.needsDetailFetch, let detailError, !detailError.isEmpty {
                VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
                    Text(detailError)
                        .sessionFont(.toolMeta)
                        .foregroundStyle(Palette.inkSecondary)
                    if let onRetry {
                        Button("action.retry", action: onRetry)
                            .buttonStyle(.bordered)
                            #if os(macOS)
                            .interfaceControlSize(.small)
                            #endif
                    }
                }
                .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            }

            if let detail = tool.detail, !detail.isEmpty {
                codeSection(
                    label: "chat.tool.input",
                    text: detail,
                    foreground: Palette.inkPrimary
                )
            }

            if let output = tool.output, !output.isEmpty {
                codeSection(
                    label: "chat.tool.output",
                    text: output,
                    foreground: Palette.inkSecondary
                )
            }
        }
        .interfaceFrame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var headerSection: some View {
        let content = VStack(alignment: .leading, spacing: Space.sm * interfaceScale) {
            HStack(alignment: .top, spacing: Space.sm * interfaceScale) {
                Image(systemName: ToolCallPresentation.iconName(for: tool.kind))
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                    .interfaceFrame(width: 22)
                    .padding(.top, 2 * interfaceScale)
                VStack(alignment: .leading, spacing: 4 * interfaceScale) {
                    Text(ToolCallPresentation.title(for: tool))
                        .sessionFont(.toolTitle)
                        .foregroundStyle(Palette.inkHeading)
                        .textSelection(.enabled)
                    if !tool.summary.isEmpty {
                        Text(tool.summary)
                            .sessionFont(.toolMeta)
                            .foregroundStyle(Palette.inkSecondary)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
            }

            if let options = tool.options, !options.isEmpty {
                FlowLayout(spacing: Space.sm * interfaceScale) {
                    ForEach(options, id: \.self) { option in
                        Text(option)
                            .sessionFont(.toolMeta)
                            .interfacePadding(.horizontal, Space.sm)
                            .interfacePadding(.vertical, Space.xs)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                }
            }
        }

        #if os(macOS)
        if isGrouped {
            content
        } else {
            cardWrapper { content }
        }
        #else
        cardWrapper { content }
        #endif
    }

    private func cardWrapper<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg * interfaceScale, style: .continuous)
        return content()
            .interfacePadding(Space.md)
            .background(Palette.elevatedCanvas, in: shape)
            .overlay {
                shape
                    .strokeBorder(
                        Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.065),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
    }

    private func codeSection(label: LocalizedStringKey, text: String, foreground: Color) -> some View {
        VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
            Text(label)
                .sessionFont(.toolMeta)
                .foregroundStyle(Palette.inkSecondary)
            SelectableAttributedText(
                attributed: AttributedString(text),
                foreground: foreground,
                fontStyle: .code
            )
            .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            .interfacePadding(Space.sm)
            .background(Palette.codeSurface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.sm * interfaceScale, style: .continuous))
        }
    }
}

/// 简单流式布局，用于工具选项标签。
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: .unspecified
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (CGSize(width: maxWidth, height: y + rowHeight), frames)
    }
}
