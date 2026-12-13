import AppKit
import SwiftUI

/// Resolved scaled dimensions and width-drag bound for `MacPromptsCard` inside its pane.
struct MacPromptsCardLayout: Equatable {
    let width: CGFloat
    let maxListHeight: CGFloat
    let maxResizeWidth: CGFloat
}

/// Observe the card's actual limits inside the overlay. Once its width is
/// capped, a divider step can reposition it without publishing new card size.
struct MacPromptsCardViewport<Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var paneSize: CGSize = .zero
    let fitsBeside: Bool
    var preferredWidth: CGFloat? = nil
    @ViewBuilder let content: (MacPromptsCardLayout) -> Content

    private var layout: MacPromptsCardLayout {
        Self.resolveLayout(
            paneSize: paneSize,
            fitsBeside: fitsBeside,
            interfaceScale: interfaceScale,
            preferredWidth: preferredWidth
        )
    }

    static func resolveLayout(
        paneSize: CGSize,
        fitsBeside: Bool,
        interfaceScale: CGFloat,
        preferredWidth: CGFloat?
    ) -> MacPromptsCardLayout {
        let margin = Space.md * 2 * interfaceScale
        let minScaledWidth = MacPromptsCard.minWidth * interfaceScale
        let maxScaledWidth = MacPromptsCard.maxWidth * interfaceScale

        let availableWidth = max(0, paneSize.width - margin)
        let maxResizeWidth = min(maxScaledWidth, availableWidth)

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

        return MacPromptsCardLayout(
            width: width,
            maxListHeight: maxListHeight,
            maxResizeWidth: max(minScaledWidth, maxResizeWidth)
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
    /// Maximum scaled width the card may be dragged to inside its pane.
    var maxResizeWidth: CGFloat? = nil
    /// The clicked row's jump status, shown in place of its time.
    var status: TerminalPromptRowStatus? = nil
    /// Whether the session allows composing new input (false for read-only pairings).
    var canInsertIntoComposer = true
    /// True when the user saved a custom card width so the card menu can offer Reset Width.
    var isCustomWidth = false
    var onSelect: (RichMessage) -> Void = { _ in }
    var onCopy: ((RichMessage) -> Void)? = nil
    var onInsertIntoComposer: ((RichMessage) -> Void)? = nil
    var onCopyAll: (() -> Void)? = nil
    /// Fixed footer: return the pane to the latest position (owner 2026-10-25,
    /// pinned to the bottom 2026-10-31).
    var onJumpLatest: () -> Void = {}
    /// Called when the user finishes resizing width (base unscaled points; `nil` resets to default).
    var onCommitWidth: ((CGFloat?) -> Void)? = nil

    static let width: CGFloat = 300
    static let minWidth: CGFloat = 220
    static let maxWidth: CGFloat = 640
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var listHeight: CGFloat = 0
    @State private var hoveredID: RichMessage.ID?
    @State private var hoveredLatest = false
    @State private var currentID: RichMessage.ID?
    @State private var followsLatest = true
    @State private var userScrolling = false
    @State private var resizingWidth = false
    @State private var hoveringResizeEdge = false
    @State private var dragStartWidth: CGFloat?
    @State private var dragWidth: CGFloat?
    @State private var resizeCursorPushed = false

    private var effectiveWidth: CGFloat { dragWidth ?? width }
    private var wantsResizeCursor: Bool { resizingWidth || hoveringResizeEdge }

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
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .contextMenu { cardContextMenu }
                    }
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
                .frame(height: min(max(listHeight, 1), maxListHeight))
                .task(id: prompts.count) {
                    followsLatest = true
                    await Task.yield()
                    guard !Task.isCancelled, !prompts.isEmpty else { return }
                    // The footer is fixed outside the scroll view. Target the
                    // list's bottom marker, not the last row's edge.
                    proxy.scrollTo(Self.listBottomID, anchor: .bottom)
                }
                .task(id: min(max(listHeight, 1), maxListHeight)) {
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
            .contentShape(Rectangle())
            .contextMenu { cardContextMenu }
        }
        .frame(width: effectiveWidth)
        .background {
            let shape = RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous)
            shape.fill(onTerminal ? Color(nsColor: TerminalAppearance.background) : Palette.elevatedCanvas)
                .contentShape(shape)
                .contextMenu { cardContextMenu }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous)
                .strokeBorder(
                    resizingWidth
                        ? Color.accentColor.opacity(0.45)
                        : Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                    lineWidth: resizingWidth ? 1 : 0.5
                )
        }
        .overlay(alignment: .leading) {
            if onCommitWidth != nil {
                leadingResizeHandle
            }
        }
        .shadow(color: .black.opacity(overContent ? 0.10 : 0.06), radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius * interfaceScale, style: .continuous))
        .onChange(of: wantsResizeCursor) { _, active in
            syncResizeCursor(active)
        }
        .onDisappear {
            syncResizeCursor(false)
        }
    }

    // MARK: - Leading-edge width resize (anchored at top-trailing)

    private var leadingResizeHandle: some View {
        let edge = Self.resizeEdgeThickness
        return Color.clear
            .frame(width: edge)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .offset(x: -edge / 4)
            .onHover { hovering in
                hoveringResizeEdge = hovering
            }
            .onTapGesture(count: 2) {
                onCommitWidth?(nil)
            }
            .highPriorityGesture(leadingResizeGesture)
            .contextMenu { cardContextMenu }
            .accessibilityIdentifier("corral.prompts.resize.leading")
    }

    private var leadingResizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if !resizingWidth {
                    resizingWidth = true
                    dragStartWidth = effectiveWidth
                }
                guard let start = dragStartWidth else { return }
                let dx = value.location.x - value.startLocation.x
                let minW = Self.minWidth * interfaceScale
                let maxW = max(minW, maxResizeWidth ?? (Self.maxWidth * interfaceScale))
                dragWidth = min(max(start - dx, minW), maxW)
            }
            .onEnded { _ in
                let scale = max(interfaceScale, 0.1)
                if let finalWidth = dragWidth {
                    onCommitWidth?((finalWidth / scale).rounded())
                }
                resizingWidth = false
                dragStartWidth = nil
                dragWidth = nil
            }
    }

    private func syncResizeCursor(_ active: Bool) {
        guard active != resizeCursorPushed else { return }
        if active {
            NSCursor.frameResize(position: .left, directions: .all).push()
        } else {
            NSCursor.pop()
        }
        resizeCursorPushed = active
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
        .contextMenu { cardContextMenu }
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
        .contextMenu { promptRowContextMenu(for: prompt) }
        .onHover { inside in
            if inside { hoveredID = prompt.id } else if hoveredID == prompt.id { hoveredID = nil }
        }
        // Compact rows cut long prompts at two lines; hovering shows the rest.
        .help(overContent ? Text(verbatim: Self.hoverText(prompt)) : Text("mac.prompts.jump"))
    }

    // MARK: - Context menus (owner request 2026-12-13)

    private var hasCopyablePrompts: Bool {
        !UserPromptActions.copyAllText(from: prompts).isEmpty
    }

    @ViewBuilder
    private func promptRowContextMenu(for prompt: RichMessage) -> some View {
        let promptText = UserPromptActions.copyableText(for: prompt)
        Group {
            Button {
                performCopy(prompt)
            } label: {
                Label("prompts.menu.copy", systemImage: "doc.on.doc")
            }
            .disabled(promptText.isEmpty)

            if let onInsertIntoComposer {
                Button {
                    onInsertIntoComposer(prompt)
                } label: {
                    Label("prompts.menu.insert_into_composer", systemImage: "square.and.pencil")
                }
                .disabled(!canInsertIntoComposer || promptText.isEmpty)
            }

            Button {
                currentID = prompt.id
                onSelect(prompt)
            } label: {
                Label("prompts.menu.jump", systemImage: "arrow.turn.down.right")
            }

            Divider()

            Button {
                performCopyAll()
            } label: {
                Label("prompts.menu.copy_all", systemImage: "list.bullet.clipboard")
            }
            .disabled(!hasCopyablePrompts)
        }
        .labelStyle(.titleAndIcon)
        .tint(nil)
    }

    @ViewBuilder
    private var cardContextMenu: some View {
        Group {
            Button {
                performCopyAll()
            } label: {
                Label("prompts.menu.copy_all", systemImage: "list.bullet.clipboard")
            }
            .disabled(!hasCopyablePrompts)

            Button {
                onJumpLatest()
            } label: {
                Label("session.detail.user_prompts.jump_latest", systemImage: "arrow.down.to.line.compact")
            }

            Divider()

            if isCustomWidth, let onCommitWidth {
                Button {
                    onCommitWidth(nil)
                } label: {
                    Label("prompts.menu.reset_width", systemImage: "arrow.left.and.right")
                }
            }

            Button {
                setOpen(false)
            } label: {
                Label("mac.prompts.hide", systemImage: "chevron.up")
            }
        }
        .labelStyle(.titleAndIcon)
        .tint(nil)
    }

    private func performCopy(_ prompt: RichMessage) {
        if let onCopy {
            onCopy(prompt)
            return
        }
        let text = UserPromptActions.copyableText(for: prompt)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func performCopyAll() {
        if let onCopyAll {
            onCopyAll()
            return
        }
        let text = UserPromptActions.copyAllText(from: prompts)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
        let raw = prompt.chatBodyText ?? prompt.text ?? ""
        let body = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !body.isEmpty { return body }
        if HostPasteAttachment.hasAttachments(in: prompt.text) || prompt.hasLocalImages {
            return String(localized: "chat.image.attachment_label")
        }
        return ""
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
