#if os(macOS)
import AppKit
import SwiftUI

extension MacConversationTable {
    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        typealias MacMessageRowCell = MacConversationTable.MacMessageRowCell
        typealias RowCell = MacConversationTable.RowCell
        typealias NativeMessageGeometry = MacConversationTable.NativeMessageGeometry
        /// Everything a row's rendering depends on besides its width.
        struct ContentKey: Equatable {
            var value: MacConversationRowValue
            var mediaRevision: Int = 0
            var nativeMessage: MacNativeMessageDescriptor? = nil
            var nativeTextIdentity: ObjectIdentifier?
            var isFirst: Bool
            var render: MacConversationRenderKey
        }

        struct HeightKey: Equatable {
            var content: ContentKey
            var width: CGFloat
        }

        struct NativeGeometryKey: Equatable {
            let effectiveRowWidth: CGFloat
            let descriptor: MacNativeMessageDescriptor
            let isFirst: Bool
            let interfaceScale: CGFloat
            let sessionTextScale: CGFloat
            let documentID: ObjectIdentifier
            let textIdentity: ObjectIdentifier?
        }

        struct Measured {
            var key: HeightKey
            var height: CGFloat
        }

        /// A reading position: a row and its top edge relative to the viewport top.
        struct Anchor {
            var id: String
            var offset: CGFloat
        }

        weak var scroll: ConversationScrollView?
        weak var table: ConversationTableView?
        var rows: [MacConversationRow] = []
        var indexByID: [String: Int] = [:]
        var renderKey: MacConversationRenderKey?
        var rowContent: ((MacConversationRow) -> AnyView)?
        var environment = EnvironmentValues()
        var insets = NSEdgeInsets()
        var onLoadEarlier: (() async -> Bool)?
        var onFollowChange: ((Bool) -> Void)?
        var onPrepareMedia: ((Int, String) -> Void)?
        var scrollToMessageID: Binding<String?>?
        var lastLatestRequest: Int?

        var heights = MacConversationRowHeights()
        var lastNativeGeometries: [String: (key: NativeGeometryKey, value: NativeMessageGeometry)] = [:]
        var appliedDocumentRevision: UInt64?
        var cells: [RowCell] = []
        let measurer = NSHostingController(rootView: AnyView(EmptyView()))
        /// Effective content width the current row heights were measured for.
        var measuredWidth: CGFloat = 0
        /// Clip width the single column was last fitted to (`sizeLastColumnToFit`).
        /// Settling column width before the first height query avoids measuring
        /// cold rows at AppKit's 100 pt default column width.
        var fittedClipWidth: CGFloat = 0
        static let rowHorizontalPadding = Space.base
        var needsRemeasure = false
        var needsReloadRealized = false
        /// Offscreen rows still measured at an older width, drained in bounded
        /// batches once a resize stops. Measuring every row on every width step
        /// blocked the main thread for 136 ms per 4 pt at 120 messages and 479 ms
        /// at 300 (2026-11-16 probe), so a live drag remeasures only what the
        /// reader can see and the rest follows after the drag settles.
        var reflowBacklog: [String] = []
        var reflowTask: Task<Void, Never>?
        /// Bumped on every width change so a running sweep abandons its work.
        var reflowGeneration = 0
        var measuringViewport = false
        /// Rows per deferred batch; each costs one hosting measurement (~1.2 ms).
        static let reflowBatchRows = 6

        #if DEBUG
        /// W1 first-scroll attribution: row realizations are grouped by the
        /// bounds change that revealed them. A batch closes on the next
        /// bounds change, so batch #0 is the open and batch #1 the first
        /// scroll. Prints only when CORRAL_W1_BATCH_LOG is set.
        static let w1LogEnabled = ProcessInfo.processInfo.environment["CORRAL_W1_BATCH_LOG"] != nil
        static var w1BatchIndex = 0
        static var w1BatchViews = 0
        static var w1BatchNewCells = 0
        static var w1BatchViewMs: Double = 0
        static var w1BatchViewMaxMs: Double = 0
        static var w1BatchLayouts = 0
        static var w1BatchLayoutMs: Double = 0
        static var w1BatchMeasures = 0
        static var w1BatchMeasureMs: Double = 0
        static var w1BatchMakes = 0
        static var w1BatchRowLayouts = 0
        static var w1BatchRowLayoutMs: Double = 0
        static var w1BatchCellLayouts = 0
        static var w1BatchCellLayoutMs: Double = 0
        static var w1BatchDismantles = 0
        static var w1BatchCorrections = 0
        static var w1PrevMakes = 0
        static var w1PrevDismantles = 0
        static var w1PrevCorrections = 0
        #endif

        var followsLatest = true
        var userHasScrolled = false
        var isReaderScrolling = false
        var isInLiveResize = false
        var isAutoLoading = false
        var autoLoadHeld = false
        var historyCheckScheduled = false
        var lastHistoryLoadRows: [MacConversationRow]?
        var lastReadAck = Date.distantPast
        var adjustingPosition = false
        var observers: [NSObjectProtocol] = []
        var liveCorrectionScheduled = false
        var pinScheduled = false
        var appliedPrepSettled = false
        var pendingLiveCorrections: Set<String> = []
        let hoverState = MacConversationHoverState()
        var hoveredRowID: String?
        weak var activeCopiedCell: MacMessageRowCell?
        var activeHoverMonitor: Any?
        weak var observedWindow: NSWindow?
        var windowObservers: [NSObjectProtocol] = []
        var inTableLayout = false
        #if DEBUG
        var debugSimulatedWindowPoint: NSPoint?
        #endif

        override init() {
            super.init()
            measurer.sizingOptions = []
        }

        func attach(scroll: ConversationScrollView, table: ConversationTableView) {
            self.scroll = scroll
            self.table = table
            let center = NotificationCenter.default
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            table.postsFrameChangedNotifications = true
            observers = [
                center.addObserver(forName: NSView.frameDidChangeNotification, object: table,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.geometryDidChange() }
                },
                center.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.geometryDidChange() }
                },
                center.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.viewportDidScroll() }
                },
                center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.liveScroll(started: true) }
                },
                center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.liveScroll(started: false) }
                },
            ]
            center.addObserver(self, selector: #selector(selectionDidChange(_:)),
                               name: NSTextView.didChangeSelectionNotification, object: nil)
        }

        func detach() {
            clearHoveredRow()
            removeWindowObservers()
            removeActiveHoverMonitor()
            reflowTask?.cancel()
            reflowTask = nil
            reflowBacklog.removeAll()
            reflowGeneration &+= 1
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification,
                                                      object: nil)
            scroll?.contentView.postsBoundsChangedNotifications = false
            measurer.rootView = AnyView(EmptyView())
            rows.removeAll()
            indexByID.removeAll()
            lastNativeGeometries.removeAll()
            rowContent = nil
            onPrepareMedia = nil
            table?.coordinator = nil
            scroll?.coordinator = nil
        }

        // MARK: Updates

        func update(_ view: MacConversationTable, environment: EnvironmentValues) {
            self.environment = environment
            if let document = environment.macConversationTextDocument {
                if let shared = document.tableRowHeights as? MacConversationRowHeights {
                    if shared !== heights { heights = shared }
                } else {
                    document.tableRowHeights = heights
                }
            }
            rowContent = view.rowContent
            onLoadEarlier = view.onLoadEarlier
            onFollowChange = view.onFollowChange
            onPrepareMedia = view.onPrepareMedia
            scrollToMessageID = view.$scrollToMessageID
            view.insetBridge?.coordinator = self
            let effectiveInsets = view.insetBridge?.latest ?? view.insets
            let renderChanged = renderKey != view.renderKey
            renderKey = view.renderKey
            // Settle insets before row updates so open/prepend pays at most one
            // native tile + anchor pass instead of two.
            let insetsChanged = updateSafeAreaInsets(effectiveInsets, shouldRestore: false)
            let rowsApplied = applyRows(view.rows, renderChanged: renderChanged, prepSettled: view.prepSettled)
            if insetsChanged, !rowsApplied {
                restore(followsLatest ? nil : currentAnchor())
            }
            if lastLatestRequest != view.scrollToLatestRequest {
                let isFirst = lastLatestRequest == nil
                lastLatestRequest = view.scrollToLatestRequest
                if !isFirst { requestLatest() }
            }
            if let target = view.scrollToMessageID {
                DispatchQueue.main.async { view.$scrollToMessageID.wrappedValue = nil }
                jump(to: target)
            }
            scheduleHistoryCheck()
        }

        func applySafeAreaInsets(_ edgeInsets: EdgeInsets) {
            _ = updateSafeAreaInsets(edgeInsets, shouldRestore: true)
        }

        @discardableResult
        func updateSafeAreaInsets(_ edgeInsets: EdgeInsets, shouldRestore: Bool) -> Bool {
            let newInsets = NSEdgeInsets(top: edgeInsets.top + Space.base, left: 0,
                                         bottom: edgeInsets.bottom + Space.base, right: 0)
            guard let scroll, !NSEdgeInsetsEqual(scroll.contentInsets, newInsets) else { return false }
            let anchor = (shouldRestore && !followsLatest) ? currentAnchor() : nil
            insets = newInsets
            scroll.contentInsets = newInsets
            if shouldRestore { restore(anchor) }
            return true
        }

        @discardableResult
        func applyRows(_ newRows: [MacConversationRow], renderChanged: Bool, prepSettled: Bool = false) -> Bool {
            guard let table else { return false }
            let settledNow = prepSettled && !appliedPrepSettled
            if !prepSettled { appliedPrepSettled = false }
            let old = rows
            // A retained pane can receive the same rows after TextKit preparation.
            // Its fallback measurements no longer describe the mounted text.
            let documentChanged = environment.macConversationTextDocument?.layoutRevision != appliedDocumentRevision
            appliedDocumentRevision = environment.macConversationTextDocument?.layoutRevision
            guard renderChanged || old != newRows || settledNow || documentChanged else { return false }
            let oldHadLoadError = old.contains {
                if case .loadError = $0.value { return true }
                return false
            }
            let newHasLoadError = newRows.contains {
                if case .loadError = $0.value { return true }
                return false
            }
            let oldTimelineIDs = old.compactMap { row -> String? in
                if case .timeline = row.value { return row.id }
                return nil
            }
            let newTimelineIDs = newRows.compactMap { row -> String? in
                if case .timeline = row.value { return row.id }
                return nil
            }
            if (oldHadLoadError && !newHasLoadError) || oldTimelineIDs != newTimelineIDs {
                autoLoadHeld = false
                lastHistoryLoadRows = nil
            }
            let oldIDs = old.map(\.id)
            let newIDs = newRows.map(\.id)
            var expandedFoldAnchorID: String?
            var collapsedFoldAnchor: (rowID: String, newIdx: Int)?
            if oldIDs != newIDs {
                for (newIdx, row) in newRows.enumerated() {
                    if case .timeline(.turnFold(_, let nowExpanded), _, _) = row.value,
                       let oldRow = old.first(where: { $0.id == row.id }),
                       case .timeline(.turnFold(_, let wasExpanded), _, _) = oldRow.value {
                        if nowExpanded && !wasExpanded {
                            expandedFoldAnchorID = row.id
                            break
                        } else if wasExpanded && !nowExpanded {
                            collapsedFoldAnchor = (row.id, newIdx)
                            break
                        }
                    }
                }
            }
            var anchor = (canMeasure && !followsLatest) ? currentAnchor() : nil
            if canMeasure, followsLatest, let foldID = expandedFoldAnchorID, let foldIdx = indexByID[foldID] {
                let offset = table.rect(ofRow: foldIdx).minY - readingRect.minY
                anchor = Anchor(id: foldID, offset: offset)
                setFollowsLatest(false)
                userHasScrolled = true
            } else if canMeasure, !followsLatest, let collapsed = collapsedFoldAnchor {
                if let oldFoldIdx = indexByID[collapsed.rowID],
                   table.rect(ofRow: oldFoldIdx).intersects(readingRect) {
                    let offset = table.rect(ofRow: oldFoldIdx).minY - readingRect.minY
                    anchor = Anchor(id: collapsed.rowID, offset: offset)
                } else if collapsed.newIdx + 1 < newRows.count,
                          let oldFinalIdx = indexByID[newRows[collapsed.newIdx + 1].id],
                          table.rect(ofRow: oldFinalIdx).intersects(readingRect) {
                    let finalID = newRows[collapsed.newIdx + 1].id
                    let offset = table.rect(ofRow: oldFinalIdx).minY - readingRect.minY
                    anchor = Anchor(id: finalID, offset: offset)
                } else {
                    anchor = Anchor(id: collapsed.rowID, offset: 0)
                }
            }
            rows = newRows
            indexByID = Dictionary(newRows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            heights.prune(keeping: indexByID)
            if oldIDs != newIDs {
                // A structural change updates the row sequence; the width sweep's
                // remaining ids are no longer a valid work list.
                reflowBacklog.removeAll()
                reflowTask?.cancel()
                reflowTask = nil
                reflowGeneration &+= 1
            }
            if oldIDs == newIDs {
                if renderChanged {
                    // Pure style/text-scale change, no structural edit:
                    // measuring every row synchronously costs ~270 ms at 120
                    // rows (W2 2026-11-16), so rewrap the viewport now and
                    // settle the rest in post-interaction batches. Offscreen
                    // rows are briefly stale by owner decision, then exact.
                    reflowRenderChange()
                } else {
                    var changed = IndexSet()
                    for index in newRows.indices {
                        let row = newRows[index]
                        if row != old[index]
                            || heights.measured[row.id]?.key.content != contentKey(for: row, isFirst: index == 0) {
                            changed.insert(index)
                        }
                    }
                    // The table also keeps prepared rows outside the viewport;
                    // every realized row must show its current content.
                    if !canMeasure {
                        needsRemeasure = true
                        needsReloadRealized = true
                    } else {
                        var realized = IndexSet()
                        table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                        let stale = staleRealizedRows(in: realized, changed: changed)
                        withoutAnimation {
                            // Settle AppKit's offscreen insertion estimates, but also
                            // replace visible fallback cells whose native text is ready.
                            let refresh = settledNow && followsLatest && canMeasure
                                ? IndexSet(integersIn: newRows.indices) : changed
                            if !refresh.isEmpty {
                                table.noteHeightOfRows(withIndexesChanged: refresh)
                            }
                            if !stale.isEmpty {
                                table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                            }
                        }
                    }
                }
            } else if applyIncrementalStructuralDiff(table: table, old: old, oldIDs: oldIDs,
                                                     newRows: newRows, newIDs: newIDs,
                                                     renderChanged: renderChanged) {
                if settledNow && followsLatest && canMeasure {
                    appliedPrepSettled = true
                }
            } else {
                // Initial load, prepends/middle structural edits (which trigger
                // macOS 13+ NSTableView offscreen row-height estimation and
                // strand realized NSTableRowViews if applied via insertRows),
                // wholesale replacement, or hidden/unmeasured tables.
                if !canMeasure { needsRemeasure = true }
                withoutAnimation { table.reloadData() }
            }
            if prepSettled { appliedPrepSettled = true }
            restore(anchor)
            syncHoveredRow(animated: false)
            return true
        }

        /// Apply tail-only contiguous append/removal via native `NSTableView`
        /// updates so streaming replies, new messages and footer toggles never
        /// rebuild realized visible cells.
        ///
        /// Prepends and middle edits (`suffix > 0`) intentionally return `false`
        /// so the caller uses `reloadData()`: on macOS 13–27, `insertRows(at:)`
        /// above realized rows estimates offscreen heights from the rolling
        /// average instead of calling `heightOfRow` and leaves realized
        /// `NSTableRowView`s stranded thousands of points away from
        /// `table.rect(ofRow:)` (causing blank viewports and bottom clipping
        /// behind the composer bar).
        func applyIncrementalStructuralDiff(
            table: ConversationTableView,
            old: [MacConversationRow],
            oldIDs: [String],
            newRows: [MacConversationRow],
            newIDs: [String],
            renderChanged: Bool
        ) -> Bool {
            guard canMeasure, !renderChanged, !old.isEmpty, table.numberOfRows == old.count else {
                return false
            }
            let minCount = min(oldIDs.count, newIDs.count)
            var prefix = 0
            while prefix < minCount, oldIDs[prefix] == newIDs[prefix] {
                prefix += 1
            }
            if newRows.count > old.count, prefix == old.count {
                let inserted = IndexSet(integersIn: old.count..<newRows.count)
                var changedPreserved = IndexSet()
                for i in 0..<prefix {
                    if newRows[i] != old[i]
                        || heights.measured[newRows[i].id]?.key.content != contentKey(for: newRows[i], isFirst: i == 0) {
                        changedPreserved.insert(i)
                    }
                }
                withoutAnimation {
                    table.beginUpdates()
                    table.insertRows(at: inserted, withAnimation: [])
                    table.endUpdates()
                    let toMeasure = inserted.union(changedPreserved)
                    var realized = IndexSet()
                    table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                    if !toMeasure.isEmpty {
                        table.noteHeightOfRows(withIndexesChanged: toMeasure)
                    }
                    let stale = staleRealizedRows(in: realized, changed: changedPreserved)
                    if !stale.isEmpty {
                        table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                    }
                }
                return true
            }
            if newRows.count < old.count, prefix == newRows.count {
                let removed = IndexSet(integersIn: newRows.count..<old.count)
                var changedPreserved = IndexSet()
                for i in 0..<prefix {
                    if newRows[i] != old[i]
                        || heights.measured[newRows[i].id]?.key.content != contentKey(for: newRows[i], isFirst: i == 0) {
                        changedPreserved.insert(i)
                    }
                }
                withoutAnimation {
                    table.beginUpdates()
                    table.removeRows(at: removed, withAnimation: [])
                    table.endUpdates()
                    var realized = IndexSet()
                    table.enumerateAvailableRowViews { _, row in realized.insert(row) }
                    if !changedPreserved.isEmpty {
                        table.noteHeightOfRows(withIndexesChanged: changedPreserved)
                    }
                    let stale = staleRealizedRows(in: realized, changed: changedPreserved)
                    if !stale.isEmpty {
                        table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0))
                    }
                }
                return true
            }
            return false
        }

    }
}

#endif
