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
    var statusMarker: SessionPresentation.StatusMarker? = nil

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
                .font(.system(size: 11 * interfaceScale, weight: .semibold))
                .tracking(0.2)
                .foregroundStyle(isHovered ? Palette.inkPrimary : Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            VStack(spacing: 0) {
                Divider()
                    .overlay(Color(nsColor: .separatorColor).opacity(0.24))
            }
            .frame(maxWidth: .infinity)
            trailingMeta(
                countFont: .system(size: 10.5 * interfaceScale, weight: .medium).monospacedDigit(),
                countColor: isHovered ? Palette.inkPrimary : Palette.inkTertiary
            )
        }
        .frame(height: MacSidebarMetrics.sectionHeight * interfaceScale)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var smartBody: some View {
        let titleSize: CGFloat = (isDocked ? 11 : 11.5) * interfaceScale
        let titleColor: Color = isDocked
            ? (isHovered ? Palette.inkHeading : Palette.inkPrimary)
            : (isHovered ? Palette.inkHeading : Palette.inkSecondary)
        let rowHeight: CGFloat = (isDocked ? MacSidebarMetrics.sectionHeight : MacSidebarMetrics.smartSectionHeight) * interfaceScale

        return HStack(spacing: 6 * interfaceScale) {
            Text(verbatim: title)
                .font(.system(size: titleSize, weight: .semibold))
                .tracking(0.15)
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6 * interfaceScale)
            trailingMeta(
                countFont: .system(size: 10.5 * interfaceScale, weight: .medium).monospacedDigit(),
                countColor: Palette.inkSecondary
            )
        }
        .frame(height: rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func trailingMeta(countFont: Font, countColor: Color) -> some View {
        let dotSize: CGFloat = 6 * interfaceScale
        return HStack(spacing: 5 * interfaceScale) {
            if let statusMarker {
                Circle()
                    .fill(Palette.statusDotColor(for: statusMarker))
                    .frame(width: dotSize, height: dotSize)
                    .accessibilityLabel(Text(Palette.statusDotLabel(for: statusMarker)))
            }
            Text(verbatim: count.formatted())
                .font(countFont)
                .foregroundStyle(countColor)
                .fixedSize()
        }
        .fixedSize()
    }
}

/// Non-invalidating width box for the sidebar `List` so per-pixel window
/// resizes update only the tiny top separator leaf view instead of rebuilding
/// the entire `MacSidebar` body and `ForEach`.
@MainActor
@Observable
final class MacSidebarListWidthBox {
    var width: CGFloat = 0
}

private struct MacSidebarSectionTopSeparator: View {
    let listWidthBox: MacSidebarListWidthBox?
    let fallbackWidth: CGFloat
    let interfaceScale: CGFloat

    var body: some View {
        let resolvedWidth = listWidthBox?.width ?? fallbackWidth
        if resolvedWidth > 0 {
            // The chevron can narrow the header's relative container too. The
            // outer list measurement excludes that change; keep 14/16 pt margins.
            Divider()
                .overlay(Color(nsColor: .separatorColor).opacity(0.24))
                .frame(width: max(0, resolvedWidth - 14 - 16))
                .allowsHitTesting(false)
        }
    }
}

/// Interactive inline section header button carrying its own hover state and
/// optional top inter-group spacing + hairline separator for smart sections.
struct MacSidebarInlineSectionHeader: View {
    let title: String
    let count: Int
    let interfaceScale: CGFloat
    let style: MacSidebarSectionHeaderContent.HeaderStyle
    var statusMarker: SessionPresentation.StatusMarker? = nil
    var listWidth: CGFloat = 0
    var listWidthBox: MacSidebarListWidthBox? = nil
    let showsTopSeparator: Bool
    let action: () -> Void

    private final class WidthTracker {
        var lastListWidth: CGFloat = 0
        var fullWidth: CGFloat = 0
    }

    @State private var isHovered = false
    @State private var widthTracker = WidthTracker()
    @State private var isChevronNarrowed = false

    var body: some View {
        // Only drop the 14 pt trailing inset when AppKit actually narrows the
        // container for a visible disclosure chevron — never on bare hover, or
        // the trailing count capsule jumps 12 pt to the right edge under the pointer.
        let trailingInset: CGFloat = isChevronNarrowed ? 2 : 14
        Button(action: action) {
            MacSidebarSectionHeaderContent(
                title: title,
                count: count,
                interfaceScale: interfaceScale,
                isHovered: isHovered,
                isDocked: false,
                style: style,
                statusMarker: statusMarker
            )
            // Native headers extend 14 pt beyond session content when no disclosure
            // chevron is visible. Drop the extra inset only when AppKit narrows the
            // container for the chevron. Every inline SmartList header keeps one
            // invariant height (`MacSidebarMetrics.smartSectionHeight`) regardless
            // of `showsTopSeparator` so section reordering never invalidates or
            // overflows AppKit's cached group-row height.
            .padding(.trailing, trailingInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            guard width > 0 else { return }
            let currentListWidth = listWidthBox?.width ?? listWidth
            if currentListWidth > 0, abs(widthTracker.lastListWidth - currentListWidth) > 0.5 {
                widthTracker.lastListWidth = currentListWidth
                widthTracker.fullWidth = width
                if isChevronNarrowed { isChevronNarrowed = false }
                return
            }
            if widthTracker.fullWidth == 0 || width > widthTracker.fullWidth {
                widthTracker.fullWidth = width
            }
            let delta = widthTracker.fullWidth - width
            // AppKit's trailing disclosure chevron narrows the header by ~12-24 pt.
            let narrowed = delta > 6 && delta < 30
            if isChevronNarrowed != narrowed {
                isChevronNarrowed = narrowed
            }
        }
        .onChange(of: listWidth) { _, newListWidth in
            guard listWidthBox == nil else { return }
            widthTracker.lastListWidth = newListWidth
            widthTracker.fullWidth = 0
            if isChevronNarrowed { isChevronNarrowed = false }
        }
        .overlay(alignment: .topLeading) {
            if showsTopSeparator {
                MacSidebarSectionTopSeparator(
                    listWidthBox: listWidthBox,
                    fallbackWidth: listWidth,
                    interfaceScale: interfaceScale
                )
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
                    Divider().opacity(0.22)
                }
                ForEach(sections) { section in
                    DockRow(
                        title: title(section),
                        count: section.items.count,
                        style: Self.headerStyle(for: section.kind),
                        statusMarker: section.headerStatusDot(surface: .stackedDock),
                        interfaceScale: interfaceScale,
                        action: { onJump(section) }
                    )
                    .accessibilityIdentifier("corral.sticky-section.\(edge == .top ? "top" : "bottom").\(section.id)")
                }
                if edge == .top {
                    Divider().opacity(0.22)
                }
            }
            .background(.ultraThinMaterial)
        }
    }

    static func headerStyle(for kind: DesktopSidebarProjection.Section.Kind) -> MacSidebarSectionHeaderContent.HeaderStyle {
        kind.isSmartSection ? .smart : .standard
    }

    private struct DockRow: View {
        let title: String
        let count: Int
        var style: MacSidebarSectionHeaderContent.HeaderStyle = .standard
        var statusMarker: SessionPresentation.StatusMarker? = nil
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
                    style: style,
                    statusMarker: statusMarker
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
        let structureChanged = coord.descriptors != descriptors
        let changed = structureChanged || coord.rowHeight != rowHeight
            || coord.focusedSessionKey != focusedSessionKey
            || coord.hasFocusedSession != hasFocusedSession
        coord.hostView = nsView
        if structureChanged {
            coord.descriptors = descriptors
            coord.invalidateRows()
            state.orderedSectionIDs = descriptors.map(\.id)
        }
        coord.rowHeight = rowHeight
        coord.focusedSessionKey = focusedSessionKey
        coord.hasFocusedSession = hasFocusedSession
        state.rowHeight = rowHeight
        coord.attachIfNeeded(from: nsView)
        if changed || state.pendingScrollTarget != nil || state.pendingSessionScrollKey != nil {
            coord.scheduleRecompute()
        }
        if structureChanged { coord.scheduleSettledRecompute() }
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
        private var settledWork: DispatchWorkItem?
        private var overlapRepairWork: DispatchWorkItem?
        private var indexedRowCount = -1
        private var headerRows: [Int] = []
        private var lastHeaderHeightRepairKey = ""

        func invalidateRows() {
            indexedRowCount = -1
            headerRows.removeAll(keepingCapacity: true)
            lastHeaderHeightRepairKey = ""
            state.sectionRowIndices = [:]
            state.sessionRowIndices = [:]
        }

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
            settledWork?.cancel()
            settledWork = nil
            overlapRepairWork?.cancel()
            overlapRepairWork = nil
            invalidateRows()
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
            if notification.name != NSView.frameDidChangeNotification { invalidateRows() }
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
            settledWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                // SwiftUI can replace rows without changing their total count.
                self?.invalidateRows()
                self?.recomputeNow()
            }
            settledWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)

            // After the 280 ms structure spring settles, verify AppKit's outline
            // did not strand a detached or overlapping NSTableRowView on top of
            // an active row (macOS 26/27 animated List(.sidebar) glitch).
            overlapRepairWork?.cancel()
            let repair = DispatchWorkItem { [weak self] in
                self?.repairSettledRowOverlapIfNeeded()
            }
            overlapRepairWork = repair
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40, execute: repair)
        }

        private func repairSettledRowOverlapIfNeeded() {
            guard let outline = observedOutline, outline.window != nil else { return }
            let rowCount = outline.numberOfRows
            guard rowCount > 0 else { return }

            var detachedRows: [NSTableRowView] = []
            var activeFrames: [NSRect] = []
            activeFrames.reserveCapacity(rowCount)
            for subview in outline.subviews {
                guard let rowView = subview as? NSTableRowView,
                      !rowView.isHidden,
                      rowView.alphaValue > 0.05 else { continue }
                let rowIndex = outline.row(for: rowView)
                if rowIndex < 0 {
                    detachedRows.append(rowView)
                } else {
                    activeFrames.append(rowView.frame)
                }
            }

            for orphan in detachedRows {
                orphan.removeFromSuperview()
            }

            var hasOverlap = false
            if activeFrames.count > 1 {
                activeFrames.sort { $0.minY < $1.minY }
                for idx in 1..<activeFrames.count {
                    if activeFrames[idx - 1].maxY > activeFrames[idx].minY + 2 {
                        hasOverlap = true
                        break
                    }
                }
            }

            if hasOverlap || !detachedRows.isEmpty {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                outline.noteHeightOfRows(withIndexesChanged: IndexSet(0..<rowCount))
                outline.needsLayout = true
                outline.layoutSubtreeIfNeeded()
                NSAnimationContext.endGrouping()
                invalidateRows()
                recomputeNow()
                return
            }

            repairStaleHeaderHeightsIfNeeded(in: outline)
        }

        private func expectedInlineHeaderHeight(for desc: SectionDescriptor) -> CGFloat {
            let scale = max(0.5, rowHeight / MacSidebarMetrics.sectionHeight)
            let base = desc.id.hasPrefix("smart-")
                ? MacSidebarMetrics.smartSectionHeight
                : MacSidebarMetrics.sectionHeight
            return base * scale
        }

        private func repairStaleHeaderHeightsIfNeeded(in outline: NSOutlineView) {
            guard !descriptors.isEmpty,
                  headerRows.count == descriptors.count else { return }
            let rowCount = outline.numberOfRows
            var stale = IndexSet()
            for (idx, desc) in descriptors.enumerated() {
                let row = headerRows[idx]
                guard row >= 0, row < rowCount,
                      outline.rowView(atRow: row, makeIfNecessary: false) != nil else { continue }
                let rect = outline.rect(ofRow: row)
                guard rect.height > 0 else { continue }
                let expected = expectedInlineHeaderHeight(for: desc)
                if abs(rect.height - expected) > 1.5 {
                    stale.insert(row)
                }
            }
            guard !stale.isEmpty else { return }
            let key = "\(rowCount)|\(Int(rowHeight.rounded()))|\(stale.map(String.init).joined(separator: ","))"
            guard lastHeaderHeightRepairKey != key else { return }
            lastHeaderHeightRepairKey = key
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            outline.noteHeightOfRows(withIndexesChanged: stale)
            outline.needsLayout = true
            outline.layoutSubtreeIfNeeded()
            NSAnimationContext.endGrouping()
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
                cursor += 1
                if desc.isExpanded { cursor += desc.displayItemKeys.count }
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
            // The row identities are stable across bounds changes. Geometry is not:
            // read current header rects on every scroll, including animated reflow.
            let rowCount = outline.numberOfRows
            if indexedRowCount != rowCount {
                guard let rows = resolveSectionRows(in: outline) else { return }
                var headers: [String: Int] = [:]
                var sessions: [String: Int] = [:]
                for (idx, desc) in descriptors.enumerated() {
                    let row = rows[idx]
                    headers[desc.id] = row
                    let end = idx + 1 < rows.count ? rows[idx + 1] : rowCount
                    if desc.isExpanded {
                        for (offset, key) in desc.displayItemKeys.enumerated() {
                            guard row + 1 + offset < end else { break }
                            sessions[key] = row + 1 + offset
                        }
                    }
                }
                headerRows = rows
                indexedRowCount = rowCount
                state.sectionRowIndices = headers
                state.sessionRowIndices = sessions
            }
            var metrics: [DesktopSidebarSectionDock.SectionMetrics] = []
            metrics.reserveCapacity(descriptors.count)
            var staleHeaderRows = IndexSet()
            for (idx, desc) in descriptors.enumerated() {
                let row = headerRows[idx]
                let rect = outline.rect(ofRow: row)
                if rect.height > 0,
                   outline.rowView(atRow: row, makeIfNecessary: false) != nil,
                   abs(rect.height - expectedInlineHeaderHeight(for: desc)) > 1.5 {
                    staleHeaderRows.insert(row)
                }
                metrics.append(.init(
                    id: desc.id,
                    isPinned: desc.isPinned,
                    isToday: desc.isToday,
                    minY: Double(rect.minY),
                    maxY: Double(rect.maxY)
                ))
            }
            if !staleHeaderRows.isEmpty {
                repairStaleHeaderHeightsIfNeeded(in: outline)
                metrics.removeAll(keepingCapacity: true)
                for (idx, desc) in descriptors.enumerated() {
                    let rect = outline.rect(ofRow: headerRows[idx])
                    metrics.append(.init(
                        id: desc.id,
                        isPinned: desc.isPinned,
                        isToday: desc.isToday,
                        minY: Double(rect.minY),
                        maxY: Double(rect.maxY)
                    ))
                }
            }
            let sessionMap = state.sessionRowIndices
            if let pending = state.pendingScrollTarget, state.sectionRowIndices[pending] != nil {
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
