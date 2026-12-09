import AppKit
import SwiftUI

/// Resolved scaled dimensions and drag bounds for `MacPromptsCard` inside its pane.
struct MacPromptsCardLayout: Equatable {
    let width: CGFloat
    let maxListHeight: CGFloat
    let explicitHeight: CGFloat?
    let maxResizeWidth: CGFloat
    let maxResizeHeight: CGFloat
}

/// Observe the card's actual limits inside the overlay. Once its width is
/// capped, a divider step can reposition it without publishing new card size.
struct MacPromptsCardViewport<Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var paneSize: CGSize = .zero
    let fitsBeside: Bool
    var preferredWidth: CGFloat? = nil
    var preferredHeight: CGFloat? = nil
    @ViewBuilder let content: (MacPromptsCardLayout) -> Content

    private var layout: MacPromptsCardLayout {
        Self.resolveLayout(
            paneSize: paneSize,
            fitsBeside: fitsBeside,
            interfaceScale: interfaceScale,
            preferredWidth: preferredWidth,
            preferredHeight: preferredHeight
        )
    }

    static func resolveLayout(
        paneSize: CGSize,
        fitsBeside: Bool,
        interfaceScale: CGFloat,
        preferredWidth: CGFloat?,
        preferredHeight: CGFloat?
    ) -> MacPromptsCardLayout {
        let margin = Space.md * 2 * interfaceScale
        let minScaledWidth = MacPromptsCard.minWidth * interfaceScale
        let maxScaledWidth = MacPromptsCard.maxWidth * interfaceScale
        let minScaledHeight = MacPromptsCard.minHeight * interfaceScale
        let maxScaledHeight = MacPromptsCard.maxHeight * interfaceScale

        let availableWidth = max(0, paneSize.width - margin)
        let availableHeight = max(0, paneSize.height - margin)
        let maxResizeWidth = min(maxScaledWidth, availableWidth)
        let maxResizeHeight = max(minScaledHeight, min(maxScaledHeight, availableHeight))

        let width: CGFloat
        if let preferredWidth {
            let target = min(max(preferredWidth, MacPromptsCard.minWidth), MacPromptsCard.maxWidth) * interfaceScale
            let rawWidth = max(0, min(target, maxResizeWidth))
            width = rawWidth == target ? target : (rawWidth / 4).rounded(.down) * 4
        } else {
            let full = MacPromptsCard.width * interfaceScale
            let minimum = MacPromptsCard.overContentMinimumWidth * interfaceScale
            let widthFraction = MacPromptsCard.overContentWidthFraction
            let preferred = fitsBeside ? full : max(minimum, paneSize.width * widthFraction)
            let rawWidth = max(0, min(full, preferred, availableWidth))
            width = rawWidth == full ? full : (rawWidth / 4).rounded(.down) * 4
        }

        let heightFraction = fitsBeside ? 0.7 : MacPromptsCard.overContentHeightFraction
        let rawListHeight = max(120, paneSize.height * heightFraction - 56)
        let maxListHeight = max(120, (rawListHeight / 4).rounded(.down) * 4)

        let explicitHeight: CGFloat? = preferredHeight.map { pref in
            let target = min(max(pref, MacPromptsCard.minHeight), MacPromptsCard.maxHeight) * interfaceScale
            return max(minScaledHeight, min(target, maxResizeHeight))
        }

        return MacPromptsCardLayout(
            width: width,
            maxListHeight: maxListHeight,
            explicitHeight: explicitHeight,
            maxResizeWidth: max(minScaledWidth, maxResizeWidth),
            maxResizeHeight: maxResizeHeight
        )
    }

    var body: some View {
        let resolved = layout
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGSize.self) { geometry in
                // Quantize pane size to 4 pt while sliding so live split drags
                // never re-evaluate the card's SwiftUI layout on every pixel.
                CGSize(
                    width: (geometry.size.width / 4).rounded(.down) * 4,
                    height: (geometry.size.height / 4).rounded(.down) * 4
                )
            } action: { next in
                if paneSize != next { paneSize = next }
            }
            .overlay(alignment: .topTrailing) {
                if resolved.width > 0 { content(resolved) }
            }
    }
}

/// The pane's Your prompts card (design: Prompts card). It floats at the
/// pane's top trailing corner: beside the conversation when the pane has
/// room (the pane shifts the conversation aside by `reserve`), over it in
/// narrow panes, where it starts collapsed into the circular bubble button
/// at the same corner.
/// Only its own surface collapses it (header, count, collapse button, a
/// terminal prompt row and, over content, the footer). A click outside it —
/// in this pane or in another split pane — never closes it and never changes
/// another session's card (owner correction 2026-11-15).
struct MacPromptsCard: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let prompts: [RichMessage]
    @Binding var isOpen: Bool
    var width: CGFloat = MacPromptsCard.width
    /// Floating over content in a narrow pane rather than beside it.
    var overContent = false
    var onTerminal = false
    var maxListHeight: CGFloat = 360
    /// Explicit scaled card height when the user resized the card vertically.
    var explicitHeight: CGFloat? = nil
    /// Maximum scaled width/height the card may be dragged to inside its pane.
    var maxResizeWidth: CGFloat? = nil
    var maxResizeHeight: CGFloat? = nil
    /// The clicked row's jump status, shown in place of its time.
    var status: TerminalPromptRowStatus? = nil
    var onSelect: (RichMessage) -> Void = { _ in }
    /// Fixed footer: return the pane to the latest position (owner 2026-10-25,
    /// pinned to the bottom 2026-10-31).
    var onJumpLatest: () -> Void = {}
    /// Called when the user finishes resizing (base unscaled points; `nil` resets to default).
    var onCommitWidth: ((CGFloat?) -> Void)? = nil
    var onCommitHeight: ((CGFloat?) -> Void)? = nil

    static let width: CGFloat = 300
    static let minWidth: CGFloat = 220
    static let maxWidth: CGFloat = 640
    static let minHeight: CGFloat = 160
    static let maxHeight: CGFloat = 1200
    /// Identity of the fixed footer row, which is not a prompt.
    static let latestRowID = "corral-prompts-latest"
    private static let listBottomID = "corral-prompts-list-bottom"
    /// Over content the card leaves part of the narrow pane visible.
    static let overContentWidthFraction: CGFloat = 0.6
    static let overContentMinimumWidth: CGFloat = 220
    /// Over content the whole card stays within about a third of the pane.
    static let overContentHeightFraction: CGFloat = 1.0 / 3
    /// Trailing space the conversation gives up when the card sits beside it.
    static let reserve: CGFloat = width + Space.md * 2
    static func reserve(for width: CGFloat) -> CGFloat { width + Space.md * 2 }
    /// Narrowest reading column the conversation keeps beside the card.
    static let minimumReadingWidth: CGFloat = 600
    static let cornerRadius: CGFloat = 14
    private static let rowInset: CGFloat = 6
    private static let resizeEdgeThickness: CGFloat = 8
    private static let resizeCornerSize: CGFloat = 14

    private enum ResizeEdge: Equatable {
        case leading, bottom, bottomLeading

        var resizesWidth: Bool { self == .leading || self == .bottomLeading }
        var resizesHeight: Bool { self == .bottom || self == .bottomLeading }

        var cursor: NSCursor {
            switch self {
            case .leading:
                return .frameResize(position: .left, directions: .all)
            case .bottom:
                return .frameResize(position: .bottom, directions: .all)
            case .bottomLeading:
                return .frameResize(position: .bottomLeft, directions: .all)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var listHeight: CGFloat = 0
    @State private var renderedCardHeight: CGFloat = 0
    @State private var hoveredID: RichMessage.ID?
    @State private var hoveredLatest = false
    @State private var currentID: RichMessage.ID?
    @State private var followsLatest = true
    @State private var userScrolling = false
    @State private var activeDragEdge: ResizeEdge?
    @State private var hoveredResizeEdge: ResizeEdge?
    @State private var dragStartSize: CGSize?
    @State private var dragWidth: CGFloat?
    @State private var dragHeight: CGFloat?
    @State private var pushedCursorEdge: ResizeEdge?

    private var effectiveWidth: CGFloat { dragWidth ?? width }
    private var effectiveHeight: CGFloat? { dragHeight ?? explicitHeight }
    private var desiredCursorEdge: ResizeEdge? { activeDragEdge ?? hoveredResizeEdge }
    private var supportsResize: Bool { onCommitWidth != nil || onCommitHeight != nil }

    var body: some View {
        // Collapsed, only the circular bubble button shows (owned by the
        // pane); the card itself renders nothing.
        Group {
            if isOpen {
                card
                    .transition(.scale(scale: 0.96, anchor: .topTrailing).combined(with: .opacity))
            }
        }
    }

    // MARK: - Open

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2 * interfaceScale) {
                        ForEach(prompts) { prompt in
                            row(prompt).id(prompt.id)
                        }
                        // Keep the marker in the lazy layout so the final row
                        // is realized when SwiftUI scrolls to it. Its height plus
                        // stack spacing matches the original bottom padding.
                        Color.clear.interfaceFrame(height: Self.rowInset - 2).id(Self.listBottomID)
                    }
                    .nativeOverlayScrollers()
                    .interfacePadding(.horizontal, Self.rowInset)
                    .interfacePadding(.top, Self.rowInset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: {
                        if abs(listHeight - $0) >= 0.5 { listHeight = $0 }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(followsLatest ? .bottom : nil, for: .sizeChanges)
                .defaultScrollAnchor(.top, for: .alignment)
                .onScrollPhaseChange { _, phase in
                    userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    let top = -geometry.contentInsets.top
                    let bottom = max(top, geometry.contentSize.height - geometry.containerSize.height - geometry.contentInsets.top)
                    return bottom - geometry.contentOffset.y <= 2
                } action: { _, atBottom in
                    if userScrolling { followsLatest = atBottom }
                }
                .frame(
                    minHeight: effectiveHeight == nil ? min(max(listHeight, 1), maxListHeight) : 0,
                    maxHeight: effectiveHeight == nil ? min(max(listHeight, 1), maxListHeight) : .infinity
                )
                .task(id: prompts.count) {
                    followsLatest = true
                    await Task.yield()
                    guard !Task.isCancelled, !prompts.isEmpty else { return }
                    // The footer is fixed outside the scroll view. Target the
                    // list's bottom marker, not the last row's edge.
                    proxy.scrollTo(Self.listBottomID, anchor: .bottom)
                }
                .task(id: effectiveHeight ?? min(max(listHeight, 1), maxListHeight)) {
                    await Task.yield()
                    guard !Task.isCancelled, followsLatest, !prompts.isEmpty else { return }
                    proxy.scrollTo(Self.listBottomID, anchor: .bottom)
                }
            }
            // Fixed footer: returns to the latest message, never scrolls away.
            VStack(spacing: 0) {
                Divider()
                    .opacity(0.4)
                latestRow
                    .id(Self.latestRowID)
                    .interfacePadding(Self.rowInset)
            }
        }
        .frame(width: effectiveWidth, height: effectiveHeight, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(renderedCardHeight - height) >= 0.5 { renderedCardHeight = height }
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous)
            shape.fill(onTerminal ? Color(nsColor: TerminalAppearance.background) : Palette.elevatedCanvas)
        }
        .overlay {
            let isResizing = activeDragEdge != nil
            RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous)
                .strokeBorder(
                    isResizing
                        ? Color.accentColor.opacity(0.45)
                        : Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                    lineWidth: isResizing ? 1 : 0.5
                )
        }
        .overlay {
            if supportsResize {
                resizeHandles
            }
        }
        .shadow(color: .black.opacity(overContent ? 0.10 : 0.06), radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous))
        .onChange(of: desiredCursorEdge) { _, next in
            syncCursor(to: next)
        }
        .onDisappear {
            syncCursor(to: nil)
        }
    }

    // MARK: - Edge resize (anchored at top-trailing)

    private var resizeHandles: some View {
        let edge = Self.resizeEdgeThickness
        let corner = Self.resizeCornerSize
        return ZStack {
            if onCommitWidth != nil {
                resizeHandle(.leading)
                    .frame(width: edge)
                    .padding(.bottom, corner)
                    .offset(x: -edge / 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .accessibilityIdentifier("corral.prompts.resize.leading")
            }
            if onCommitHeight != nil {
                resizeHandle(.bottom)
                    .frame(height: edge)
                    .padding(.leading, corner)
                    .offset(y: edge / 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .accessibilityIdentifier("corral.prompts.resize.bottom")
            }
            if onCommitWidth != nil || onCommitHeight != nil {
                resizeHandle(.bottomLeading)
                    .frame(width: corner, height: corner)
                    .offset(x: -edge / 4, y: edge / 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .accessibilityIdentifier("corral.prompts.resize.bottomLeading")
            }
        }
    }

    private func resizeHandle(_ edge: ResizeEdge) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    hoveredResizeEdge = edge
                } else if hoveredResizeEdge == edge {
                    hoveredResizeEdge = nil
                }
            }
            .onTapGesture(count: 2) {
                if edge.resizesWidth { onCommitWidth?(nil) }
                if edge.resizesHeight { onCommitHeight?(nil) }
            }
            .highPriorityGesture(resizeGesture(for: edge))
    }

    private func resizeGesture(for edge: ResizeEdge) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if activeDragEdge == nil {
                    activeDragEdge = edge
                    let startHeight = effectiveHeight ?? max(renderedCardHeight, Self.minHeight * interfaceScale)
                    dragStartSize = CGSize(width: effectiveWidth, height: startHeight)
                }
                guard let start = dragStartSize else { return }
                let dx = value.location.x - value.startLocation.x
                let dy = value.location.y - value.startLocation.y
                if edge.resizesWidth, onCommitWidth != nil {
                    let minW = Self.minWidth * interfaceScale
                    let maxW = max(minW, maxResizeWidth ?? (Self.maxWidth * interfaceScale))
                    dragWidth = min(max(start.width - dx, minW), maxW)
                }
                if edge.resizesHeight, onCommitHeight != nil {
                    let minH = Self.minHeight * interfaceScale
                    let maxH = max(minH, maxResizeHeight ?? (Self.maxHeight * interfaceScale))
                    dragHeight = min(max(start.height + dy, minH), maxH)
                }
            }
            .onEnded { _ in
                let scale = max(interfaceScale, 0.1)
                if edge.resizesWidth, let finalWidth = dragWidth {
                    onCommitWidth?((finalWidth / scale).rounded())
                }
                if edge.resizesHeight, let finalHeight = dragHeight {
                    onCommitHeight?((finalHeight / scale).rounded())
                }
                activeDragEdge = nil
                dragStartSize = nil
                dragWidth = nil
                dragHeight = nil
            }
    }

    private func syncCursor(to next: ResizeEdge?) {
        guard next != pushedCursorEdge else { return }
        if pushedCursorEdge != nil {
            NSCursor.pop()
        }
        if let next {
            next.cursor.push()
        }
        pushedCursorEdge = next
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm * interfaceScale) {
            Text("session.detail.user_prompts")
                .interfaceFont(.headline)
                .foregroundStyle(Palette.inkHeading)
            Text(verbatim: prompts.count.formatted())
                .interfaceFont(.subheadline.monospacedDigit())
                .foregroundStyle(Palette.inkSecondary)
            Spacer(minLength: Space.sm * interfaceScale)
            Button {
                setOpen(false)
            } label: {
                Image(systemName: "chevron.up")
                    .interfaceFont(.callout.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .help(Text("mac.prompts.hide"))
            .accessibilityLabel(Text("mac.prompts.hide"))
            .accessibilityIdentifier("corral.prompts.hide")
        }
        .interfacePadding(.horizontal, Space.md + Self.rowInset / 2)
        .interfacePadding(.top, Space.md)
        .interfacePadding(.bottom, Space.xs)
        .contentShape(Rectangle())
        .onTapGesture { setOpen(false) }
    }

    private func row(_ prompt: RichMessage) -> some View {
        Button {
            currentID = prompt.id
            onSelect(prompt)
        } label: {
            Group {
                if overContent {
                    compactRowContent(prompt)
                } else {
                    rowContent(prompt)
                }
            }
            .interfacePadding(.horizontal, Space.sm + 2)
            .interfacePadding(.vertical, overContent ? 5 : 7)
            .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            .background(rowFill(prompt.id), in: rowShape)
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("corral.prompt.\(prompt.seq)")
        .onHover { inside in
            if inside { hoveredID = prompt.id } else if hoveredID == prompt.id { hoveredID = nil }
        }
        // Compact rows cut long prompts at two lines; hovering shows the rest.
        .help(overContent ? Text(verbatim: Self.hoverText(prompt)) : Text("mac.prompts.jump"))
    }

    /// Fixed footer: returns the pane to the latest position, never to a
    /// prompt (owner requirement 2026-10-25). The card stays open in both
    /// presentations (owner correction 2026-11-15): jumping is not a
    /// dismissal, so a floating card no longer closes first.
    private var latestRow: some View {
        Button {
            onJumpLatest()
        } label: {
            HStack(spacing: Space.sm * interfaceScale) {
                Image(systemName: "arrow.down.to.line.compact")
                    .interfaceFont(.caption.weight(.semibold))
                    .foregroundStyle(Palette.inkSecondary)
                Text("session.detail.user_prompts.jump_latest")
                    .interfaceFont(.body)
                    .foregroundStyle(Palette.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .interfacePadding(.horizontal, Space.sm + 2)
            .interfacePadding(.vertical, overContent ? 5 : 7)
            .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.inkPrimary.opacity(hoveredLatest ? 0.06 : 0), in: rowShape)
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("corral.prompt.latest")
        .help(Text("session.detail.user_prompts.jump_latest"))
        .onHover { hoveredLatest = $0 }
    }

    private func rowContent(_ prompt: RichMessage) -> some View {
        VStack(alignment: .leading, spacing: 2 * interfaceScale) {
            if let kind = statusKind(prompt) {
                statusText(kind)
            } else if let stamp = Self.timeLabel(prompt) {
                stampText(stamp)
            }
            promptText(prompt, lineLimit: 4)
        }
    }

    /// Over content the card is small, so the time moves beside the text
    /// and the text keeps two lines (design: Prompts card rule 4).
    private func compactRowContent(_ prompt: RichMessage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm * interfaceScale) {
            promptText(prompt, lineLimit: 2)
            Spacer(minLength: 0)
            if let kind = statusKind(prompt) {
                statusText(kind)
                    .fixedSize()
            } else if let stamp = Self.timeLabel(prompt) {
                stampText(stamp)
                    .fixedSize()
            }
        }
    }

    private func statusKind(_ prompt: RichMessage) -> TerminalPromptRowStatus.Kind? {
        status?.seq == prompt.seq ? status?.kind : nil
    }

    private func statusText(_ kind: TerminalPromptRowStatus.Kind) -> some View {
        TerminalPromptStatusLabel(kind: kind)
            .interfaceFont(.caption)
    }

    private func stampText(_ stamp: String) -> some View {
        Text(verbatim: stamp)
            .interfaceFont(.caption.monospacedDigit())
            .foregroundStyle(Palette.inkSecondary)
    }

    private func promptText(_ prompt: RichMessage, lineLimit: Int) -> some View {
        Text(verbatim: Self.oneLine(prompt))
            .interfaceFont(.body)
            .foregroundStyle(Palette.inkPrimary)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
    }

    /// Concentric with the card: card radius minus the row inset.
    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: (Self.cornerRadius - Self.rowInset) * interfaceScale, style: .continuous)
    }

    private func rowFill(_ id: RichMessage.ID) -> Color {
        if currentID == id { return Color.accentColor.opacity(0.16) }
        if hoveredID == id { return Palette.inkPrimary.opacity(0.06) }
        return .clear
    }

    private func setOpen(_ open: Bool) {
        withAnimation(MacMotion.disclosure(reduceMotion: reduceMotion)) { isOpen = open }
    }

    private static func oneLine(_ prompt: RichMessage) -> String {
        (prompt.text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Bounded so a very long prompt does not open a screen-sized tooltip.
    private static func hoverText(_ prompt: RichMessage) -> String {
        let text = oneLine(prompt)
        return text.count > 800 ? String(text.prefix(800)) + "…" : text
    }

    /// `HH:mm` today, `MM-dd HH:mm` earlier; nothing when the history has no time.
    private static func timeLabel(_ prompt: RichMessage) -> String? {
        guard let timestamp = prompt.timestamp, timestamp > 0 else { return nil }
        let date = Date(timeIntervalSince1970: timestamp)
        return (Calendar.current.isDateInToday(date) ? todayFormatter : olderFormatter).string(from: date)
    }

    private static let todayFormatter = formatter("HH:mm")
    private static let olderFormatter = formatter("MM-dd HH:mm")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }
}
