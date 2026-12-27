#if os(macOS)
import AppKit
import SwiftUI

extension MacConversationTable.Coordinator {
    // MARK: Position

    var navigationPosition: (id: String?, offset: CGFloat, followsLatest: Bool) {
        let anchor = currentAnchor()
        return (anchor?.id, anchor?.offset ?? 0, followsLatest)
    }

    /// Reuse row/offset anchoring after a browser return, including reflow.
    @discardableResult
    func restoreNavigationPosition(id: String?, offset: CGFloat, followsLatest: Bool) -> Bool {
        guard !rows.isEmpty, followsLatest || id.map({ indexByID[$0] != nil }) == true else { return false }
        setFollowsLatest(followsLatest)
        userHasScrolled = !followsLatest
        restore(id.map { Anchor(id: $0, offset: offset) })
        return true
    }

    var visibleRect: NSRect {
        scroll?.contentView.documentVisibleRect ?? .zero
    }

    /// The reading viewport, excluding the content insets.
    var readingRect: NSRect {
        guard let clip = scroll?.contentView else { return .zero }
        let bounds = clip.bounds
        return NSRect(x: bounds.minX, y: bounds.minY + insets.top, width: bounds.width,
                      height: max(bounds.height - insets.top - insets.bottom, 0))
    }

    /// Height of the rows themselves; the table frame also stretches to
    /// fill a viewport taller than the conversation.
    var contentHeight: CGFloat {
        guard let table, !rows.isEmpty else { return 0 }
        return table.rect(ofRow: rows.count - 1).maxY
    }

    func visibleRowIndexes() -> IndexSet {
        guard let table else { return [] }
        let range = table.rows(in: visibleRect)
        guard range.location != NSNotFound, range.length > 0 else { return [] }
        return IndexSet(integersIn: range.location..<min(rows.count, range.location + range.length))
    }

    func readingRowIndexes() -> IndexSet {
        guard let table else { return [] }
        let range = table.rows(in: readingRect)
        guard range.location != NSNotFound, range.length > 0 else { return [] }
        return IndexSet(integersIn: range.location..<min(rows.count, range.location + range.length))
    }

    func currentAnchor() -> Anchor? {
        guard let table, let first = readingRowIndexes().first, rows.indices.contains(first) else { return nil }
        return Anchor(id: rows[first].id, offset: table.rect(ofRow: first).minY - readingRect.minY)
    }

    /// Keeps what the reader sees: the latest edge while following,
    /// otherwise the anchored row's place in the viewport.
    func restore(_ anchor: Anchor?) {
        guard let table, canMeasure else { return }
        // Row height changes resize the table lazily; position against
        // the size the reader is about to see.
        table.tile()
        if followsLatest {
            pinToLatest()
        } else if let anchor, let index = indexByID[anchor.id] {
            setReadingTop(table.rect(ofRow: index).minY - anchor.offset)
        }
    }

    var overflows: Bool {
        ChatLatestFollowPolicy.shouldScrollToEdge(contentHeight: contentHeight,
                                                  containerHeight: readingRect.height)
    }

    /// Short conversations rest at the top; longer ones show their end.
    func pinToLatest() {
        guard let table, table.numberOfRows > 0 else { return }
        if overflows {
            setReadingTop(contentHeight - readingRect.height)
        } else {
            setReadingTop(0)
        }
    }

    func setReadingTop(_ y: CGFloat) {
        guard let scroll else { return }
        let clip = scroll.contentView
        let maxTop = max(contentHeight - readingRect.height, 0)
        let origin = NSPoint(x: 0, y: min(max(y, 0), maxTop) - insets.top)
        guard abs(clip.bounds.origin.y - origin.y) > 0.25 || abs(clip.bounds.origin.x) > 0.25 else { return }
        adjustingPosition = true
        defer { adjustingPosition = false }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }

    func setFollowsLatest(_ value: Bool) {
        guard followsLatest != value else { return }
        followsLatest = value
        let report = onFollowChange
        DispatchQueue.main.async { report?(value) }
    }

    func requestLatest() {
        setFollowsLatest(true)
        pinToLatest()
    }

    func showLatest() { requestLatest() }

    // MARK: Reader scrolling

    func readerScrollWillChange(phase: NSEvent.Phase, momentum: NSEvent.Phase) {
        if phase.contains(.began) || phase.contains(.mayBegin) || (phase.isEmpty && momentum.isEmpty) {
            isReaderScrolling = true
            if !userHasScrolled { userHasScrolled = true }
            autoLoadHeld = false
            lastHistoryLoadRows = nil
            acknowledgeRead(force: phase.contains(.began))
        }
    }

    func readerScrollDidChange(phase: NSEvent.Phase, momentum: NSEvent.Phase) {
        let discrete = phase.isEmpty && momentum.isEmpty
        if discrete || momentum.contains(.ended) || momentum.contains(.cancelled)
            || (phase.contains(.ended) && momentum.isEmpty) || phase.contains(.cancelled) {
            updateFollowFromViewport()
            if discrete || momentum.contains(.ended) || momentum.contains(.cancelled) {
                isReaderScrolling = false
            }
        }
        // At the top, a wheel can leave clip bounds unchanged. The input
        // still requests earlier history; a bounds notification is optional.
        scheduleHistoryCheck()
    }

    func liveScroll(started: Bool) {
        if started {
            isReaderScrolling = true
            if !userHasScrolled { userHasScrolled = true }
            autoLoadHeld = false
            lastHistoryLoadRows = nil
        } else {
            updateFollowFromViewport()
            isReaderScrolling = false
        }
        scheduleHistoryCheck()
    }

    /// Content or viewport size changed outside a row update (layout,
    /// window or pane resize): keep the latest edge while following.
    /// Deferred: scrolling inside the table's own layout pass is unsafe.
    func geometryDidChange() {
        scheduleHistoryCheck()
        guard followsLatest, !isReaderScrolling, !pinScheduled else { return }
        pinScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pinScheduled = false
            if self.followsLatest, !self.isReaderScrolling { self.pinToLatest() }
        }
    }

    func viewportDidScroll() {
        #if DEBUG
        Self.w1CloseBatch()
        #endif
        publishInspection()
        if !measuringViewport {
            syncHoveredRow(animated: false)
        }
        guard !adjustingPosition, !measuringViewport else { return }
        if !reflowBacklog.isEmpty { table?.needsLayout = true }
        if isReaderScrolling {
            updateFollowFromViewport()
            acknowledgeRead(force: false)
        }
        loadEarlierIfReading()
    }

    func updateFollowFromViewport() {
        let distance = contentHeight - readingRect.maxY
        setFollowsLatest(distance <= 44)
    }

    func acknowledgeRead(force: Bool) {
        guard force || Date.now.timeIntervalSince(lastReadAck) > 1.5 else { return }
        lastReadAck = Date.now
        environment.conversationScrollReadAction()
    }

    @objc func selectionDidChange(_ note: Notification) {
        guard followsLatest, let view = note.object as? NSTextView,
              let table, view.isDescendant(of: table),
              view.window?.firstResponder === view, view.selectedRange().length > 0 else { return }
        // Selecting is reading: zoom or new rows must not move the selection away.
        setFollowsLatest(false)
    }

    /// Evaluate outside native tiling and after SwiftUI can publish a new
    /// slice. This also fills a short, unscrollable initial viewport.
    func scheduleHistoryCheck() {
        guard !historyCheckScheduled else { return }
        historyCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self else { return }
            self.historyCheckScheduled = false
            self.loadEarlierIfReading()
        }
    }

    func loadEarlierIfReading() {
        guard canMeasure, !needsRemeasure, measuredWidth > 1,
              let load = onLoadEarlier, !isAutoLoading, !autoLoadHeld,
              lastHistoryLoadRows != rows,
              ChatAutoLoadEarlierPolicy.shouldLoad(
                  contentHeight: contentHeight,
                  containerHeight: readingRect.height,
                  distanceFromTop: max(0, readingRect.minY),
                  userHasScrolled: userHasScrolled
              ) else { return }
        isAutoLoading = true
        lastHistoryLoadRows = rows
        Task { @MainActor [weak self] in
            let loaded = await load()
            guard let self else { return }
            if !loaded { self.autoLoadHeld = true }
            self.isAutoLoading = false
            if loaded { self.scheduleHistoryCheck() }
        }
    }

    // MARK: Jumps

    /// Prompt jumps land the target in one unanimated move (owner,
    /// 2026-10-19); row heights are exact, so no settle pass is needed.
    func jump(to id: String) {
        guard table != nil, let index = indexByID[id] else { return }
        setFollowsLatest(false)
        userHasScrolled = true
        setReadingTop(jumpTarget(id, fallback: index))
        loadEarlierIfReading()
    }

    /// Lands the target row on the reading viewport's top edge.
    func jumpTarget(_ id: String, fallback: Int) -> CGFloat {
        guard let table else { return 0 }
        return table.rect(ofRow: indexByID[id] ?? fallback).minY
    }

    // MARK: Single-Row Message Hover

    func pointerDidMove() {
        syncHoveredRow(animated: true)
    }

    func pointerDidExit() {
        clearHoveredRow()
    }

    func clearHoveredRow() {
        applyHoveredRow(id: nil, fallbackSeq: nil, animated: false)
    }

    #if DEBUG
    func simulatePointerForTesting(windowPoint: NSPoint?, animated: Bool = false) {
        debugSimulatedWindowPoint = windowPoint
        if windowPoint == nil {
            clearHoveredRow()
        } else {
            syncHoveredRow(animated: animated)
        }
    }
    #endif

    func noteCellDidCopy(_ cell: MacMessageRowCell) {
        if let previous = activeCopiedCell, previous !== cell {
            previous.resetCopied()
        }
        activeCopiedCell = cell
    }

    func syncHoveredRow(animated: Bool) {
        let resolved = resolveHoveredRow()
        applyHoveredRow(id: resolved?.id, fallbackSeq: resolved?.fallbackSeq, animated: animated)
    }

    func resolveHoveredRow() -> (id: String, fallbackSeq: Int?)? {
        guard let scroll, let table, let window = table.window,
              window.isVisible, !table.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        let windowPoint: NSPoint
        #if DEBUG
        if let simulated = debugSimulatedWindowPoint {
            windowPoint = simulated
        } else {
            guard NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil else {
                return nil
            }
            windowPoint = window.mouseLocationOutsideOfEventStream
            let screenPoint = window.convertPoint(toScreen: windowPoint)
            if let children = window.childWindows {
                for child in children where child.isVisible && !child.ignoresMouseEvents && child.frame.contains(screenPoint) {
                    return nil
                }
            }
        }
        #else
        guard NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil else {
            return nil
        }
        windowPoint = window.mouseLocationOutsideOfEventStream
        let screenPoint = window.convertPoint(toScreen: windowPoint)
        if let children = window.childWindows {
            for child in children where child.isVisible && !child.ignoresMouseEvents && child.frame.contains(screenPoint) {
                return nil
            }
        }
        #endif

        let clip = scroll.contentView
        let clipPoint = clip.convert(windowPoint, from: nil)
        guard readingRect.contains(clipPoint) else { return nil }

        if let contentView = window.contentView {
            let hitPoint = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
            guard let hitView = contentView.hitTest(hitPoint),
                  hitView === scroll || hitView.isDescendant(of: scroll) else {
                return nil
            }
        }

        let tablePoint = table.convert(windowPoint, from: nil)
        let rowIndex = table.row(at: tablePoint)
        guard rows.indices.contains(rowIndex) else { return nil }
        let item = rows[rowIndex]

        if let native = item.nativeMessage {
            guard let source = native.copySource, !source.allSatisfy(\.isWhitespace) else { return nil }
            guard let cell = table.view(atColumn: 0, row: rowIndex, makeIfNecessary: false) as? MacMessageRowCell else {
                return nil
            }
            let cellPoint = cell.convert(windowPoint, from: nil)
            guard cell.containsHoverPoint(cellPoint) else { return nil }
            return (item.id, nil)
        }

        if case .timeline(.message(let message, _), _, _) = item.value,
           let source = message.chatBodyText,
           !source.allSatisfy(\.isWhitespace) {
            return (item.id, message.seq)
        }

        return nil
    }

    func applyHoveredRow(id newID: String?, fallbackSeq newFallbackSeq: Int?, animated: Bool) {
        let oldID = hoveredRowID
        hoveredRowID = newID

        if let table {
            if oldID != newID, let oldID, let oldIndex = indexByID[oldID],
               oldIndex < table.numberOfRows,
               let oldCell = table.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? MacMessageRowCell {
                oldCell.setHovered(false, animated: false)
            }
            // Enforce the global single-row invariant across every realized cell in the pool.
            table.enumerateAvailableRowViews { rowView, _ in
                guard rowView.numberOfColumns > 0,
                      let cell = rowView.view(atColumn: 0) as? MacMessageRowCell else { return }
                if let newID, cell.rowID == newID {
                    cell.setHovered(true, animated: animated)
                } else {
                    cell.forceUnhoverIfNeeded()
                }
            }
            if let newID, let newIndex = indexByID[newID],
               newIndex < table.numberOfRows,
               let newCell = table.view(atColumn: 0, row: newIndex, makeIfNecessary: false) as? MacMessageRowCell {
                newCell.setHovered(true, animated: animated)
            }
        }

        if hoverState.hoveredFallbackSeq != newFallbackSeq {
            if inTableLayout {
                let target = newFallbackSeq
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hoveredRowID == newID else { return }
                    if self.hoverState.hoveredFallbackSeq != target {
                        self.hoverState.hoveredFallbackSeq = target
                    }
                }
            } else {
                hoverState.hoveredFallbackSeq = newFallbackSeq
            }
        }

        if newID != nil {
            installActiveHoverMonitorIfNeeded()
        } else {
            removeActiveHoverMonitor()
        }
    }

    func updateWindowObserversIfNeeded() {
        let currentWindow = table?.window
        guard observedWindow !== currentWindow else { return }
        removeWindowObservers()
        observedWindow = currentWindow
        guard let window = currentWindow else { return }
        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isInLiveResize = true
                    self.reflowTask?.cancel()
                    self.reflowTask = nil
                    self.clearHoveredRow()
                }
            },
            center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isInLiveResize = false
                    self.scroll?.updateTrackingAreas()
                    self.syncHoveredRow(animated: false)
                    if !self.reflowBacklog.isEmpty {
                        self.scheduleReflowSweep()
                    }
                }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clearHoveredRow() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clearHoveredRow() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clearHoveredRow() }
            },
        ]
    }

    func removeWindowObservers() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        observedWindow = nil
    }

    func installActiveHoverMonitorIfNeeded() {
        #if DEBUG
        if debugSimulatedWindowPoint != nil { return }
        #endif
        guard activeHoverMonitor == nil else { return }
        activeHoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.syncHoveredRow(animated: true)
            }
            return event
        }
    }

    func removeActiveHoverMonitor() {
        if let monitor = activeHoverMonitor {
            NSEvent.removeMonitor(monitor)
            activeHoverMonitor = nil
        }
    }

    // MARK: Helpers

    func withoutAnimation(_ body: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            body()
        }
    }

    #if DEBUG
    /// W1 attribution helpers. All batch state is DEBUG-only; the print
    /// gate keeps every other probe and test run quiet.
    static func w1NoteViewFor(_ ms: Double, isNew: Bool) {
        MacConversationTableCounters.viewForCalls &+= 1
        MacConversationTableCounters.viewForMs += ms
        if ms > MacConversationTableCounters.viewForMaxMs { MacConversationTableCounters.viewForMaxMs = ms }
        if isNew { MacConversationTableCounters.viewForNewCells &+= 1 }
        w1BatchViews &+= 1
        if isNew { w1BatchNewCells &+= 1 }
        w1BatchViewMs += ms
        if ms > w1BatchViewMaxMs { w1BatchViewMaxMs = ms }
    }

    static func w1NoteLayoutPass(_ ms: Double) {
        MacConversationTableCounters.layoutPasses &+= 1
        MacConversationTableCounters.layoutPassMs += ms
        if ms > MacConversationTableCounters.layoutMaxMs { MacConversationTableCounters.layoutMaxMs = ms }
        w1BatchLayouts &+= 1
        w1BatchLayoutMs += ms
    }

    static func w1NoteRowLayout(_ ms: Double) {
        MacConversationTableCounters.rowLayouts &+= 1
        MacConversationTableCounters.rowLayoutMs += ms
        if ms > MacConversationTableCounters.rowLayoutMaxMs { MacConversationTableCounters.rowLayoutMaxMs = ms }
        w1BatchRowLayouts &+= 1
        w1BatchRowLayoutMs += ms
    }

    static func w1NoteCellLayout(_ ms: Double) {
        w1BatchCellLayouts &+= 1
        w1BatchCellLayoutMs += ms
    }

    static func w1CloseBatch() {
        w1BatchMakes = MacTextRowSwitchCounters.makes - w1PrevMakes
        w1BatchDismantles = MacTextRowSwitchCounters.dismantles - w1PrevDismantles
        w1BatchCorrections = MacConversationTableCounters.liveCorrections - w1PrevCorrections
        let active = w1BatchViews > 0 || w1BatchLayouts > 0 || w1BatchMeasures > 0
            || w1BatchRowLayouts > 0 || w1BatchCellLayouts > 0
            || w1BatchMakes > 0 || w1BatchDismantles > 0 || w1BatchCorrections > 0
        if Self.w1LogEnabled, active {
            print(String(format: "w1 batch #%d: views=%d newCells=%d viewFor=%6.1fms max=%5.1f layouts=%d layoutMs=%6.1f rowLayouts=%d rowMs=%7.1f cellLayouts=%d cellMs=%6.1f measures=%d measureMs=%5.1f makes=+%d dismantles=+%d corrections=+%d",
                         w1BatchIndex, w1BatchViews, w1BatchNewCells, w1BatchViewMs, w1BatchViewMaxMs,
                         w1BatchLayouts, w1BatchLayoutMs, w1BatchRowLayouts, w1BatchRowLayoutMs,
                         w1BatchCellLayouts, w1BatchCellLayoutMs,
                         w1BatchMeasures, w1BatchMeasureMs,
                         w1BatchMakes, w1BatchDismantles, w1BatchCorrections))
            fflush(stdout)
        }
        w1BatchIndex &+= 1
        w1BatchViews = 0
        w1BatchNewCells = 0
        w1BatchViewMs = 0
        w1BatchViewMaxMs = 0
        w1BatchLayouts = 0
        w1BatchLayoutMs = 0
        w1BatchRowLayouts = 0
        w1BatchRowLayoutMs = 0
        w1BatchCellLayouts = 0
        w1BatchCellLayoutMs = 0
        w1BatchMeasures = 0
        w1BatchMeasureMs = 0
        w1PrevMakes = MacTextRowSwitchCounters.makes
        w1PrevDismantles = MacTextRowSwitchCounters.dismantles
        w1PrevCorrections = MacConversationTableCounters.liveCorrections
        w1BatchMakes = 0
        w1BatchDismantles = 0
        w1BatchCorrections = 0
    }
    #endif

    func publishInspection() {
        #if DEBUG
        guard let key = environment.macConversationTextDocument?.debugIdentity, let table else { return }
        let reading = readingRect
        let ids = readingRowIndexes().map { rows[$0].id }
        MacChatScrollGeometryProbe.latest[key, default: [:]].merge([
            "visibleMinY": reading.minY - insets.top,
            "readingMinY": reading.minY, "insetsTop": insets.top,
            "visibleHeight": scroll?.contentView.bounds.height ?? 0, "wheelEvents": MacConversationTableCounters.wheelEvents,
            "contentHeight": contentHeight, "tableHeight": table.frame.height, "bottomInset": insets.bottom,
            "followsLatest": followsLatest, "latestID": rows.last?.id ?? "", "visibleIDs": ids,
            "measurements": MacConversationTableCounters.measurements,
            "columnWidth": table.tableColumns.first?.width ?? 0, "rowWidth": rowWidth,
            // Never query row views here: this runs inside table layout.
            "rowDetails": readingRowIndexes().map { index -> String in
                let id = rows[index].id
                return "\(id) h=\(table.rect(ofRow: index).height) measuredW=\(heights.measured[id]?.key.width ?? -1)"
            },
            "liveCorrections": MacConversationTableCounters.liveCorrections,
        ]) { $1 }
        #endif
    }
}

#endif
