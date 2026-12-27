#if os(iOS)
import SwiftUI

/// Compact, content-sized native capsule chip for New Session choices and Quick Start.
/// Uses soft accent wash + crisp accent border when selected so monochrome official
/// assistant logos keep full contrast in both light and dark appearances.
struct NewSessionChoiceButton<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    var selected = false
    var isAction = false
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    private var fillColor: Color {
        if selected {
            return Palette.accent.opacity(colorScheme == .dark ? 0.22 : 0.13)
        }
        return Palette.pageCanvas
    }

    private var strokeColor: Color {
        if selected {
            return Palette.accent
        }
        return Palette.inkPrimary.opacity(colorScheme == .dark ? 0.12 : 0.08)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { content() }
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Palette.inkHeading : Palette.inkPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(minHeight: 34)
                .background(fillColor, in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(strokeColor, lineWidth: selected ? 1.5 : 0.5)
                }
                // Preserve a full 44pt vertical touch target without inflating visual chrome.
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Each native button keeps its ideal width; only a full row causes wrapping.
struct NewSessionChoiceFlow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Horizontal 8pt gap; vertical spacing is 0 because each chip carries 5pt
        // vertical touch padding (yielding a clean 10pt visual gap between rows).
        NewSessionWrappingLayout(horizontalSpacing: Space.sm, verticalSpacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Uses native layout proposals, including a bounded proposal for a long label.
/// Measurement and placement share the same arrangement and child sizes.
private struct NewSessionWrappingLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = idealSizes.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing
        let available = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for (subview, ideal) in zip(subviews, idealSizes) {
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, available), height: nil))
            if x > 0 && x + size.width > available + 0.5 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: available, height: y + rowHeight), frames)
    }
}
#endif
