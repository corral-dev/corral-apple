import AppKit
import Observation
import SwiftUI

/// Live state and scroll controller for bidirectional vertical stacked sticky
/// section headers in `MacSidebar`.
///
/// The top and bottom docks render as pure overlays on top of a **fixed-frame**
/// `List(.sidebar)` so scrolling never resizes `List` or mutates `contentInsets`.
@MainActor
@Observable
final class MacSidebarSectionDockState {
    var topIDs: [String] = []
    var bottomIDs: [String] = []
    var focusedVisibility: MacSidebarFocusedVisibility = .visible

    @ObservationIgnored weak var outlineView: NSOutlineView?
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored var sectionRowIndices: [String: Int] = [:]
    @ObservationIgnored var sessionRowIndices: [String: Int] = [:]
    @ObservationIgnored var orderedSectionIDs: [String] = []
    @ObservationIgnored var rowHeight: CGFloat = MacSidebarMetrics.sectionHeight
    @ObservationIgnored var pendingScrollTarget: String?
    @ObservationIgnored var pendingSessionScrollKey: String?

    func scrollToSection(_ id: String) {
        guard let outlineView, let scrollView else {
            pendingScrollTarget = id
            return
        }
        guard let row = sectionRowIndices[id], row >= 0, row < outlineView.numberOfRows else {
            pendingScrollTarget = id
            return
        }
        pendingScrollTarget = nil
        let rowRect = outlineView.rect(ofRow: row)
        guard !rowRect.isEmpty else { return }

        // Keep leading sections (up to 3) cleanly docked above the target header
        // so the target header lands visible right below them rather than underneath.
        let leadingSlots: Int
        if let idx = orderedSectionIDs.firstIndex(of: id) {
            leadingSlots = min(idx, 3)
        } else {
            leadingSlots = 0
        }
        let clipView = scrollView.contentView
        let minY = -scrollView.contentInsets.top
        let desiredY = rowRect.minY - scrollView.contentInsets.top - CGFloat(leadingSlots) * rowHeight
        let maxY = max(minY, outlineView.bounds.height - clipView.bounds.height + scrollView.contentInsets.bottom)
        let targetY = min(max(minY, desiredY), maxY)
        let origin = NSPoint(x: clipView.bounds.origin.x, y: targetY)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clipView.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak scrollView, weak clipView] in
                Task { @MainActor in
                    guard let scrollView, let clipView else { return }
                    scrollView.reflectScrolledClipView(clipView)
                }
            }
        }
    }

    @discardableResult
    func scrollToSession(_ key: String) -> Bool {
        guard let outlineView, let scrollView else {
            pendingSessionScrollKey = key
            return false
        }
        guard let row = sessionRowIndices[key], row >= 0, row < outlineView.numberOfRows else {
            pendingSessionScrollKey = key
            return false
        }
        pendingSessionScrollKey = nil
        let rowRect = outlineView.rect(ofRow: row)
        guard !rowRect.isEmpty else { return false }

        let clipView = scrollView.contentView
        let insets = scrollView.contentInsets
        let viewportHeight = max(0, clipView.bounds.height - insets.top - insets.bottom)
        let topDockHeight = CGFloat(topIDs.count) * rowHeight
        let bottomDockHeight = CGFloat(bottomIDs.count) * rowHeight
        let unobstructedHeight = max(rowRect.height, viewportHeight - topDockHeight - bottomDockHeight)
        let minY = -insets.top
        let desiredY = rowRect.midY - insets.top - topDockHeight - unobstructedHeight * 0.38
        let maxY = max(minY, outlineView.bounds.height - clipView.bounds.height + insets.bottom)
        let targetY = min(max(minY, desiredY), maxY)
        let origin = NSPoint(x: clipView.bounds.origin.x, y: targetY)
        let distance = abs(targetY - clipView.bounds.origin.y)

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || distance > max(viewportHeight * 2.5, 900) {
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clipView.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak scrollView, weak clipView] in
                Task { @MainActor in
                    guard let scrollView, let clipView else { return }
                    scrollView.reflectScrolledClipView(clipView)
                }
            }
        }
        return true
    }
}

/// Shared native sidebar section header layout (`Title ─────── Count`), reused
/// identically by inline `List` section headers and top/bottom stacked sticky
/// section headers so scrolling never introduces a second visual style.
struct MacSidebarSectionHeaderContent: View {
    enum HeaderStyle: Equatable {
        case standard
        case smart

        var isSmart: Bool { self == .smart }
    }

    let title: String
    let count: Int
    let interfaceScale: CGFloat
    var isHovered: Bool = false
    var isDocked: Bool = false
    var style: HeaderStyle = .standard

    var body: some View {
        Group {
            if style.isSmart {
                smartBody
            } else {
                standardBody
            }
        }
        .textCase(nil)
        .controlSize(.regular)
        .contentShape(Rectangle())
    }

    private var standardBody: some View {
        HStack(spacing: Space.sm * interfaceScale) {
            Text(verbatim: title)
                .font(.system(size: 12 * interfaceScale, weight: .semibold))
                .foregroundStyle(isHovered ? Palette.inkPrimary : Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            VStack(spacing: 0) {
                Divider()
                    .overlay(Color(nsColor: .separatorColor).opacity(0.65))
            }
            .frame(maxWidth: .infinity)
            Text(verbatim: count.formatted())
                .font(.system(size: 11 * interfaceScale, weight: .regular).monospacedDigit())
                .foregroundStyle(isHovered ? Palette.inkSecondary : Palette.inkTertiary)
                .fixedSize()
        }
        .frame(height: MacSidebarMetrics.sectionHeight * interfaceScale)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var smartBody: some View {
        let barWidth: CGFloat = (isDocked ? 2.5 : 3) * interfaceScale
        let barHeight: CGFloat = (isDocked ? 11 : 14) * interfaceScale
        let titleSize: CGFloat = (isDocked ? 12 : 13.5) * interfaceScale
        let titleWeight: Font.Weight = isDocked ? .semibold : .bold
        let titleColor: Color = isDocked ? Palette.inkPrimary : Palette.inkHeading
        let rowHeight: CGFloat = (isDocked ? MacSidebarMetrics.sectionHeight : MacSidebarMetrics.smartSectionHeight) * interfaceScale

        return HStack(spacing: (isDocked ? 6 : 7) * interfaceScale) {
            RoundedRectangle(cornerRadius: barWidth * 0.5, style: .continuous)
                .fill(Palette.accent)
                .frame(width: barWidth, height: barHeight)
            Text(verbatim: title)
                .font(.system(size: titleSize, weight: titleWeight))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6 * interfaceScale)
            Text(verbatim: count.formatted())
                .font(.system(size: (isDocked ? 11 : 11.5) * interfaceScale, weight: .medium).monospacedDigit())
                .foregroundStyle(isDocked ? Palette.inkTertiary : Palette.inkSecondary)
                .fixedSize()
        }
        .frame(height: rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Interactive inline section header button carrying its own hover state and
/// optional top inter-group spacing + hairline separator for smart sections.
struct MacSidebarInlineSectionHeader: View {
    let title: String
    let count: Int
    let interfaceScale: CGFloat
    let style: MacSidebarSectionHeaderContent.HeaderStyle
    var separatorListWidth: CGFloat?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            MacSidebarSectionHeaderContent(
                title: title,
                count: count,
                interfaceScale: interfaceScale,
                isHovered: isHovered,
                isDocked: false,
                style: style
            )
            // Native headers extend 14 pt beyond session content, independent of text zoom.
            .padding(.trailing, 14)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        // The native chevron centers on the entire header. Keep the count there too.
        .padding(.vertical, separatorListWidth == nil ? 0 : 7 * interfaceScale)
        .overlay(alignment: .topLeading) {
            if let listWidth = separatorListWidth, listWidth > 0 {
                // The chevron can narrow the header's relative container too. The
                // outer list measurement excludes that change; keep 14/16 pt margins.
                Divider()
                    .overlay(Color(nsColor: .separatorColor).opacity(0.65))
                    .frame(width: max(0, listWidth - 14 - 16))
                    .padding(.top, 4 * interfaceScale)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Vertical stack of clickable sticky section headers overlaid at the top or
/// bottom edge of `MacSidebar`, reusing `MacSidebarSectionHeaderContent` verbatim
/// with compact docked typography when stacked.
struct MacSidebarSectionDockStack: View {
    enum Edge { case top, bottom }

    let edge: Edge
    let sections: [DesktopSidebarProjection.Section]
    let title: (DesktopSidebarProjection.Section) -> String
    let interfaceScale: CGFloat
    let onJump: (DesktopSidebarProjection.Section) -> Void

    static let baseRowHeight: CGFloat = MacSidebarMetrics.sectionHeight

    var body: some View {
        if !sections.isEmpty {
            VStack(spacing: 0) {
                if edge == .bottom {
                    Divider().opacity(0.35)
                }
                ForEach(sections) { section in
                    DockRow(
                        title: title(section),
                        count: section.items.count,
                        style: Self.headerStyle(for: section.kind),
                        interfaceScale: interfaceScale,
                        action: { onJump(section) }
                    )
                    .accessibilityIdentifier("corral.sticky-section.\(edge == .top ? "top" : "bottom").\(section.id)")
                }
                if edge == .top {
                    Divider().opacity(0.35)
                }
            }
            .background(.regularMaterial)
        }
    }

    static func headerStyle(for kind: DesktopSidebarProjection.Section.Kind) -> MacSidebarSectionHeaderContent.HeaderStyle {
        switch kind {
        case .smartGroup, .smartStagingNew, .smartPinnedActive, .smartFallback: .smart
        case .pinned, .bucket: .standard
        }
    }

    private struct DockRow: View {
        let title: String
        let count: Int
        var style: MacSidebarSectionHeaderContent.HeaderStyle = .standard
        let interfaceScale: CGFloat
        let action: () -> Void

        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                MacSidebarSectionHeaderContent(
                    title: title,
                    count: count,
                    interfaceScale: interfaceScale,
                    isHovered: isHovered,
                    isDocked: true,
                    style: style
                )
                .padding(.leading, Space.md * interfaceScale)
                .padding(.trailing, 14)
                .background(isHovered ? Color.primary.opacity(0.05) : Color.clear)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovered = hovering
            }
        }
    }
}

/// Observes the native `NSOutlineView` / `NSScrollView` backing `MacSidebar`'s
/// `List(.sidebar)`, disables AppKit's redundant `floatsGroupRows`, and feeds
/// exact section header geometry into `DesktopSidebarSectionDock.compute`.
struct MacSidebarSectionDockBridge: NSViewRepresentable {
    struct SectionDescriptor: Equatable {
        let id: String
        let isPinned: Bool
        let isToday: Bool
        let isExpanded: Bool
        let itemCount: Int
        let displayItemKeys: [String]
    }

    let state: MacSidebarSectionDockState
    let descriptors: [SectionDescriptor]
    let rowHeight: CGFloat
    let focusedSessionKey: String?
    let hasFocusedSession: Bool

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> ObserverHostView {
        let view = ObserverHostView()
        view.coordinator = context.coordinator
        context.coordinator.hostView = view
        return view
    }

    func updateNSView(_ nsView: ObserverHostView, context: Context) {
        let coord = context.coordinator
        let changed = coord.descriptors != descriptors
            || coord.rowHeight != rowHeight
            || coord.focusedSessionKey != focusedSessionKey
            || coord.hasFocusedSession != hasFocusedSession
        coord.hostView = nsView
        coord.descriptors = descriptors
        coord.rowHeight = rowHeight
        coord.focusedSessionKey = focusedSessionKey
        coord.hasFocusedSession = hasFocusedSession
        state.orderedSectionIDs = descriptors.map(\.id)
        state.rowHeight = rowHeight
        coord.attachIfNeeded(from: nsView)
        coord.scheduleRecompute()
        if changed {
            coord.scheduleSettledRecompute()
        }
    }

    static func dismantleNSView(_ nsView: ObserverHostView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverHostView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.hostView = self
            coordinator?.attachIfNeeded(from: self)
            coordinator?.scheduleRecompute()
            coordinator?.scheduleSettledRecompute()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let state: MacSidebarSectionDockState
        var descriptors: [SectionDescriptor] = []
        var rowHeight: CGFloat = MacSidebarMetrics.sectionHeight
        var focusedSessionKey: String?
        var hasFocusedSession = false
        weak var hostView: NSView?
        private weak var observedClip: NSClipView?
        private weak var observedOutline: NSOutlineView?
        private weak var observedScroll: NSScrollView?
        private var recomputePending = false
        private var attachRetryCount = 0

        init(state: MacSidebarSectionDockState) {
            self.state = state
        }

        func attachIfNeeded(from host: NSView) {
            guard host.window != nil else { return }
            if let outline = observedOutline, outline.window != nil { return }
            guard let outline = findSidebarOutline(near: host),
                  let scroll = outline.enclosingScrollView else {
                if attachRetryCount < 6 {
                    attachRetryCount += 1
                    let delay = 0.08 * Double(attachRetryCount)
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self, let host = self.hostView else { return }
                        self.attachIfNeeded(from: host)
                        if self.observedOutline != nil {
                            self.recomputeNow()
                        }
                    }
                }
                return
            }
            attachRetryCount = 0
            detach()
            // Prevent AppKit from drawing a second native floating copy of the active
            // group header underneath our top stacked overlay.
            if outline.floatsGroupRows {
                outline.floatsGroupRows = false
            }
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            outline.postsFrameChangedNotifications = true
            observedOutline = outline
            observedScroll = scroll
            observedClip = clip
            state.outlineView = outline
            state.scrollView = scroll

            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(handleBoundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
            nc.addObserver(self, selector: #selector(handleLayoutChanged(_:)), name: NSView.frameDidChangeNotification, object: clip)
            nc.addObserver(self, selector: #selector(handleLayoutChanged(_:)), name: NSView.frameDidChangeNotification, object: outline)
            nc.addObserver(self, selector: #selector(handleLayoutChanged(_:)), name: NSOutlineView.itemDidExpandNotification, object: outline)
            nc.addObserver(self, selector: #selector(handleLayoutChanged(_:)), name: NSOutlineView.itemDidCollapseNotification, object: outline)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            observedClip = nil
            observedOutline = nil
            observedScroll = nil
        }

        @objc private func handleBoundsChanged(_ notification: Notification) {
            // Recompute synchronously in the same CoreAnimation commit as scroll so
            // overlay handoff is frame-locked with zero 1-frame lag or flicker.
            recomputeNow()
        }

        @objc private func handleLayoutChanged(_ notification: Notification) {
            scheduleRecompute()
            scheduleSettledRecompute()
        }

        func scheduleRecompute() {
            guard !recomputePending else { return }
            recomputePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.recomputePending = false
                self.recomputeNow()
            }
        }

        func scheduleSettledRecompute() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.recomputeNow()
            }
        }

        private func resolveSectionRows(in outline: NSOutlineView) -> [Int]? {
            let rowCount = outline.numberOfRows
            guard rowCount > 0, !descriptors.isEmpty else { return nil }

            // 1. Primary: SwiftUI List(.sidebar) marks section headers as group items.
            var groupRows: [Int] = []
            groupRows.reserveCapacity(descriptors.count)
            for r in 0..<rowCount {
                if let item = outline.item(atRow: r),
                   outline.delegate?.outlineView?(outline, isGroupItem: item) == true {
                    groupRows.append(r)
                }
            }
            if groupRows.count == descriptors.count {
                return groupRows
            }

            // 2. Fallback: level-0 rows in hierarchical NSOutlineView.
            var level0Rows: [Int] = []
            level0Rows.reserveCapacity(descriptors.count)
            for r in 0..<rowCount where outline.level(forRow: r) == 0 {
                level0Rows.append(r)
            }
            if level0Rows.count == descriptors.count {
                return level0Rows
            }

            // 3. Deterministic structure fallback from section expansion + item counts.
            var computed: [Int] = []
            computed.reserveCapacity(descriptors.count)
            var cursor = 0
            for desc in descriptors {
                guard cursor < rowCount else { return nil }
                computed.append(cursor)
                cursor += 1 + (desc.isExpanded ? desc.itemCount : 0)
            }
            if cursor == rowCount {
                return computed
            }
            return nil
        }

        private func recomputeNow() {
            if observedOutline == nil || observedOutline?.window == nil, let host = hostView {
                attachIfNeeded(from: host)
            }
            guard let outline = observedOutline, let scroll = observedScroll, outline.window != nil else {
                return
            }
            if outline.floatsGroupRows {
                outline.floatsGroupRows = false
            }
            guard !descriptors.isEmpty else {
                if !state.topIDs.isEmpty { state.topIDs = [] }
                if !state.bottomIDs.isEmpty { state.bottomIDs = [] }
                state.sectionRowIndices = [:]
                state.sessionRowIndices = [:]
                let nextVisibility: MacSidebarFocusedVisibility = (focusedSessionKey != nil && hasFocusedSession) ? .hidden : .visible
                if state.focusedVisibility != nextVisibility {
                    state.focusedVisibility = nextVisibility
                }
                return
            }
            guard let sectionRows = resolveSectionRows(in: outline) else { return }

            var metrics: [DesktopSidebarSectionDock.SectionMetrics] = []
            metrics.reserveCapacity(descriptors.count)
            var rowMap: [String: Int] = [:]
            rowMap.reserveCapacity(descriptors.count)
            var sessionMap: [String: Int] = [:]
            let rowCount = outline.numberOfRows
            for (idx, desc) in descriptors.enumerated() {
                let row = sectionRows[idx]
                rowMap[desc.id] = row
                let rect = outline.rect(ofRow: row)
                metrics.append(.init(
                    id: desc.id,
                    isPinned: desc.isPinned,
                    isToday: desc.isToday,
                    minY: Double(rect.minY),
                    maxY: Double(rect.maxY)
                ))
                if desc.isExpanded {
                    for (itemIdx, key) in desc.displayItemKeys.enumerated() {
                        let candidateRow = row + 1 + itemIdx
                        if candidateRow < rowCount {
                            sessionMap[key] = candidateRow
                        }
                    }
                }
            }
            state.sectionRowIndices = rowMap
            state.sessionRowIndices = sessionMap

            if let pending = state.pendingScrollTarget, rowMap[pending] != nil {
                state.scrollToSection(pending)
            }
            if let pendingSession = state.pendingSessionScrollKey, sessionMap[pendingSession] != nil {
                state.scrollToSession(pendingSession)
            }

            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let visibleMinY = Double(clip.bounds.minY + insets.top)
            let viewportHeight = max(0.0, Double(clip.bounds.height - insets.top - insets.bottom))
            let placement = DesktopSidebarSectionDock.compute(
                sections: metrics,
                visibleMinY: visibleMinY,
                viewportHeight: viewportHeight,
                rowHeight: Double(rowHeight)
            )
            if state.topIDs != placement.topIDs {
                state.topIDs = placement.topIDs
            }
            if state.bottomIDs != placement.bottomIDs {
                state.bottomIDs = placement.bottomIDs
            }

            let nextVisibility: MacSidebarFocusedVisibility
            if let key = focusedSessionKey, hasFocusedSession {
                if let targetRow = sessionMap[key], targetRow >= 0, targetRow < rowCount {
                    let rowRect = outline.rect(ofRow: targetRow)
                    if rowRect.isEmpty {
                        nextVisibility = .visible
                    } else {
                        let effectiveTop = visibleMinY + Double(placement.topIDs.count) * Double(rowHeight)
                        let effectiveBottom = visibleMinY + viewportHeight - Double(placement.bottomIDs.count) * Double(rowHeight)
                        let margin = min(Double(rowRect.height) * 0.35, 16.0)
                        if Double(rowRect.maxY) <= effectiveTop + margin {
                            nextVisibility = .above
                        } else if Double(rowRect.minY) >= effectiveBottom - margin {
                            nextVisibility = .below
                        } else {
                            nextVisibility = .visible
                        }
                    }
                } else {
                    nextVisibility = .hidden
                }
            } else {
                nextVisibility = .visible
            }
            if state.focusedVisibility != nextVisibility {
                state.focusedVisibility = nextVisibility
            }
        }

        private func findSidebarOutline(near view: NSView) -> NSOutlineView? {
            var current: NSView? = view
            while let node = current {
                if let found = firstOutline(in: node) {
                    return found
                }
                current = node.superview
            }
            if let root = view.window?.contentView {
                return firstOutline(in: root)
            }
            return nil
        }

        private func firstOutline(in root: NSView) -> NSOutlineView? {
            if let outline = root as? NSOutlineView { return outline }
            for sub in root.subviews {
                if let found = firstOutline(in: sub) { return found }
            }
            return nil
        }
    }
}
