#if os(macOS)
import AppKit
import SwiftUI

extension MacConversationTable.Coordinator {
    // MARK: Heights

    var canMeasure: Bool {
        guard let table, let scroll, table.window != nil, !table.isHiddenOrHasHiddenAncestor else { return false }
        return scroll.contentView.bounds.width > 1 && rowWidth > 1
    }

    /// The single native column spans the clip view, even when its row
    /// content is centered in a narrower readable column.
    var rowWidth: CGFloat {
        table?.tableColumns.first?.width ?? 0
    }

    var measurementWidth: CGFloat { measurementWidth(for: rowWidth) }

    func measurementWidth(for columnWidth: CGFloat) -> CGFloat {
        guard let readableWidth = ChatLayout.readableWidth else { return columnWidth }
        return min(columnWidth, readableWidth * environment.interfaceScale + 2 * Self.rowHorizontalPadding)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 1 }
        let item = rows[row]
        let width = measurementWidth
        #if DEBUG
        MacConversationTableCounters.heightQueries &+= 1
        #endif
        guard canMeasure, let contentKey = contentKey(for: item, isFirst: row == 0) else {
            // Hidden or not yet sized: keep the last known height and
            // measure every row before this table is next laid out.
            needsRemeasure = true
            return heights.measured[item.id]?.height ?? 1
        }
        let keyWidth = effectiveHeightWidth(for: item, width: width)
        let key = HeightKey(content: contentKey, width: keyWidth)
        if let cached = heights.measured[item.id], cached.key == key { return cached.height }
        #if DEBUG
        MacConversationTableCounters.heightMisses &+= 1
        #endif
        let height = measure(item, isFirst: row == 0, width: width)
        heights.measured[item.id] = Measured(key: key, height: height)
        // One delegate query must not acknowledge a width change for all
        // rows. tableWillLayout invalidates the table-wide geometry.
        return height
    }

    /// Returns a constant cache width (`0`) for single-line non-native rows
    /// whose height never wraps across ordinary desktop pane widths, avoiding
    /// per-pixel `NSHostingController` / `NSButtonCell` re-measurements during resize.
    func effectiveHeightWidth(for row: MacConversationRow, width: CGFloat) -> CGFloat {
        let minStableWidth = 260 * max(environment.interfaceScale, 0.5)
        guard width >= minStableWidth else { return width }
        switch row.value {
        case .timeline(.toolGroup, _, _), .timeline(.turnFold, _, _), .timeline(.turnFoldCollapse, _, _), .earlierHistory, .activity:
            return 0
        default:
            return width
        }
    }

    func cachedNativeGeometry(
        rowID: String,
        cellWidth: CGFloat,
        descriptor: MacNativeMessageDescriptor,
        isFirst: Bool,
        interfaceScale: CGFloat,
        sessionTextScale: CGFloat,
        document: MacConversationTextDocument
    ) -> NativeMessageGeometry? {
        let key = NativeGeometryKey(
            effectiveRowWidth: NativeMessageGeometry.effectiveRowWidth(for: cellWidth, interfaceScale: interfaceScale),
            descriptor: descriptor,
            isFirst: isFirst,
            interfaceScale: interfaceScale,
            sessionTextScale: sessionTextScale,
            documentID: ObjectIdentifier(document),
            textIdentity: document.text(for: descriptor.seq).map(ObjectIdentifier.init)
        )
        guard let cached = lastNativeGeometries[rowID], cached.key == key else { return nil }
        return cached.value.translated(forCellWidth: cellWidth)
    }

    func measure(_ row: MacConversationRow, isFirst: Bool, width: CGFloat) -> CGFloat {
        if let descriptor = row.nativeMessage,
           let renderKey,
           let document = environment.macConversationTextDocument,
           document.container(for: descriptor.seq) != nil {
            #if DEBUG
            let w1Start = DispatchTime.now().uptimeNanoseconds
            #endif
            let geometry = NativeMessageGeometry.compute(
                cellWidth: width,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: renderKey.interfaceScale,
                sessionTextScale: renderKey.sessionTextScale,
                document: document,
                commitContainerWidth: true
            )
            let geoKey = NativeGeometryKey(
                effectiveRowWidth: geometry.effectiveRowWidth,
                descriptor: descriptor,
                isFirst: isFirst,
                interfaceScale: renderKey.interfaceScale,
                sessionTextScale: renderKey.sessionTextScale,
                documentID: ObjectIdentifier(document),
                textIdentity: document.text(for: descriptor.seq).map(ObjectIdentifier.init)
            )
            lastNativeGeometries[row.id] = (geoKey, geometry)
            let height = geometry.totalHeight
            #if DEBUG
            let w1Ms = Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000
            MacConversationTableCounters.measurements &+= 1
            MacConversationTableCounters.measureMs += w1Ms
            Self.w1BatchMeasures += 1
            Self.w1BatchMeasureMs += w1Ms
            #endif
            return height
        }
        measurer.rootView = content(for: row, isFirst: isFirst, measuring: true)
        #if DEBUG
        let w1Start = DispatchTime.now().uptimeNanoseconds
        #endif
        let size = measurer.sizeThatFits(in: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        #if DEBUG
        let w1Ms = Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000
        MacConversationTableCounters.measurements &+= 1
        MacConversationTableCounters.measureMs += w1Ms
        Self.w1BatchMeasures += 1
        Self.w1BatchMeasureMs += w1Ms
        #endif
        guard size.height.isFinite, size.height > 0 else { return 1 }
        return ceil(size.height)
    }

    func tableWillLayout() {
        inTableLayout = true
        guard let table, let scroll, table.window != nil, !table.isHiddenOrHasHiddenAncestor, !measuringViewport else {
            return
        }
        let clipWidth = scroll.contentView.bounds.width
        guard clipWidth > 1 else { return }
        if abs(scroll.contentView.bounds.minX) > 0.25 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if abs(clipWidth - fittedClipWidth) > 0.25 || abs(table.frame.width - clipWidth) > 0.25 {
            fittedClipWidth = clipWidth
            if abs(table.frame.width - clipWidth) > 0.25 {
                table.frame.size.width = clipWidth
            }
            table.sizeLastColumnToFit()
        }
        guard canMeasure else { return }
        defer { scheduleHistoryCheck() }
        let width = measurementWidth
        guard needsRemeasure || needsReloadRealized || abs(width - measuredWidth) > 0.25 else {
            // Scrolling before the settle sweep can expose previously
            // offscreen rows. Bring them current before native tiling.
            if !reflowBacklog.isEmpty {
                let stale = IndexSet(visibleRowIndexes().filter { needsHeight(at: $0, width: width) })
                measureViewport(stale)
            }
            return
        }
        // Opening a conversation must never use estimated heights. Once
        // mounted, only rows that can be seen need measuring on each step.
        let firstPass = measuredWidth <= 1
        let shouldReloadRealized = needsReloadRealized
        needsRemeasure = false
        needsReloadRealized = false
        measuredWidth = width
        if firstPass {
            reflowBacklog.removeAll()
            reflowGeneration &+= 1
            reflowTask?.cancel()
            reflowTask = nil
            measureAllRows()
        } else {
            reflowViewportFirst()
        }
        if shouldReloadRealized {
            var realized = IndexSet()
            table.enumerateAvailableRowViews { _, row in realized.insert(row) }
            if !realized.isEmpty {
                withoutAnimation {
                    table.reloadData(forRowIndexes: realized, columnIndexes: IndexSet(integer: 0))
                }
            }
        }
    }

    func tableDidLayout() {
        inTableLayout = false
        if !measuringViewport && !isInLiveResize && table?.inLiveResize != true {
            syncHoveredRow(animated: false)
        }
    }

    func tableDidMoveToWindow() {
        updateWindowObserversIfNeeded()
        if table?.window == nil {
            clearHoveredRow()
        }
        guard canMeasure else { return }
        healRealizedNativeCells()
        table?.needsLayout = true
    }

    func tableDidUnhide() {
        guard canMeasure else { return }
        healRealizedNativeCells()
        if needsRemeasure || needsReloadRealized {
            table?.needsLayout = true
        }
    }

    func shouldUseNativeCell(for item: MacConversationRow) -> Bool {
        guard let descriptor = item.nativeMessage,
              renderKey != nil,
              let document = environment.macConversationTextDocument else { return false }
        return document.container(for: descriptor.seq) != nil
    }

    func staleRealizedRows(in realized: IndexSet, changed: IndexSet) -> IndexSet {
        guard let table else { return [] }
        let document = environment.macConversationTextDocument
        var stale = realized.intersection(changed)
        for row in realized where rows.indices.contains(row) && !stale.contains(row) {
            let item = rows[row]
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
            if shouldUseNativeCell(for: item), let descriptor = item.nativeMessage, let document {
                if let nativeCell = cell as? MacMessageRowCell {
                    nativeCell.ensureTextViewAttached()
                    if nativeCell.rowID != item.id || !nativeCell.matchesNativeBinding(seq: descriptor.seq, document: document) {
                        stale.insert(row)
                    }
                } else {
                    stale.insert(row)
                }
            } else if cell is MacMessageRowCell {
                stale.insert(row)
            } else if let fallbackCell = cell as? RowCell {
                fallbackCell.healTextMounts()
            }
        }
        return stale
    }

    func healRealizedNativeCells() {
        guard let table else { return }
        table.enumerateAvailableRowViews { rowView, _ in
            guard rowView.numberOfColumns > 0 else { return }
            let cell = rowView.view(atColumn: 0)
            if let native = cell as? MacMessageRowCell {
                native.ensureTextViewAttached()
            } else if let fallback = cell as? RowCell {
                fallback.healTextMounts()
            }
        }
    }

    func measureAllRows() {
        guard let table, !rows.isEmpty else { return }
        let anchor = followsLatest ? nil : currentAnchor()
        withoutAnimation {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
        }
        restore(anchor)
    }

    /// Width changed while the reader is dragging: rewrap what is visible now
    /// and leave the rest of the conversation for after the drag settles.
    /// A text-scale change reuses this path: widths are unchanged but the
    /// full height keys are stale, so the same viewport-then-sweep
    /// scheduling applies.
    /// - Returns: whether there was a visible range to reflow.
    @discardableResult
    func reflowViewportFirst() -> Bool {
        guard table != nil, !rows.isEmpty else { return false }
        reflowGeneration &+= 1
        reflowTask?.cancel()
        reflowTask = nil
        let visible = visibleRowIndexes()
        guard !visible.isEmpty else {
            // No realized viewport (hidden or mid-rebuild pane): fall back to
            // the exact pass rather than leaving rows at a stale width.
            reflowBacklog.removeAll()
            measureAllRows()
            return false
        }
        let staleVisible = IndexSet(visible.filter { needsHeight(at: $0, width: measuredWidth) })
        let measured = staleVisible.isEmpty ? IndexSet() : measureViewport(staleVisible)
        reflowBacklog = rows.indices.reversed().compactMap { index in
            needsHeight(at: index, width: measuredWidth) ? rows[index].id : nil
        }
        #if DEBUG
        MacConversationTableCounters.reflows &+= 1
        MacConversationTableCounters.reflowLow = measured.first ?? 0
        MacConversationTableCounters.reflowHigh = (measured.last ?? -1) + 1
        MacConversationTableCounters.deferredRemeasures &+= reflowBacklog.count
        #endif
        scheduleReflowSweep()
        return true
    }

    func needsHeight(at index: Int, width: CGFloat) -> Bool {
        let row = rows[index]
        guard let cached = heights.measured[row.id] else { return true }
        let keyWidth = effectiveHeightWidth(for: row, width: width)
        // A width mismatch already settles staleness, and the backlog scan
        // over every row must not build a full content key per row per step.
        if abs(cached.key.width - keyWidth) > 0.25 { return true }
        guard let content = contentKey(for: row, isFirst: index == 0) else { return true }
        // Staleness includes style and content; zoom can leave the width unchanged.
        return cached.key != HeightKey(content: content, width: keyWidth)
    }

    @discardableResult
    func measureViewport(_ indexes: IndexSet) -> IndexSet {
        guard let table, !indexes.isEmpty else { return [] }
        measuringViewport = true
        defer { measuringViewport = false }
        let anchor = followsLatest ? nil : currentAnchor()
        var visible = indexes
        var measured = IndexSet()
        while !visible.isEmpty {
            withoutAnimation { table.noteHeightOfRows(withIndexesChanged: visible) }
            restore(anchor)
            measured.formUnion(visible)
            // Widening can reveal more rows after heights shrink. Measure
            // them too, without taxing every step for offscreen neighbors.
            visible = visibleRowIndexes().subtracting(measured)
        }
        return measured
    }

    /// Pure style/text-scale change over unchanged row ids: rewrap the
    /// viewport now, settle the rest in the sweep. noteHeightOfRows
    /// re-measures heights but does not rebuild row content, so every
    /// realized row is also reloaded to show the new style; heights inside
    /// the viewport range are already exact, which leaves only the few
    /// realized rows outside it to be measured here.
    func reflowRenderChange() {
        guard let table else { return }
        guard canMeasure else {
            // Hidden/dormant pane: defer remeasure and cell reload until
            // reveal so layout is never suppressed by a hidden host view.
            needsRemeasure = true
            needsReloadRealized = true
            reflowBacklog.removeAll()
            reflowTask?.cancel()
            reflowTask = nil
            reflowGeneration &+= 1
            return
        }
        // Interface zoom moves the readable cap even if the native column
        // stays the same width. Use that new width for the deferred sweep.
        if measuredWidth > 1 { measuredWidth = measurementWidth }
        _ = reflowViewportFirst()
        var realized = IndexSet()
        table.enumerateAvailableRowViews { _, row in realized.insert(row) }
        guard !realized.isEmpty else { return }
        withoutAnimation {
            table.reloadData(forRowIndexes: realized, columnIndexes: IndexSet(integer: 0))
        }
    }

    /// Drained after the drag stops, bottom-first so heights that only change
    /// the content length cannot shift the reading position.
    func scheduleReflowSweep() {
        guard !reflowBacklog.isEmpty, !isInLiveResize else { return }
        let generation = reflowGeneration
        reflowTask = Task { @MainActor [weak self] in
            // Every new width step cancels this task, so a drag costs one
            // sweep instead of one sweep per step.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, generation == self.reflowGeneration else { return }
            await self.drainReflow(generation: generation)
        }
    }

    func drainReflow(generation: Int) async {
        guard let table else {
            reflowBacklog.removeAll()
            return
        }
        while !reflowBacklog.isEmpty, generation == reflowGeneration {
            guard abs(measurementWidth - measuredWidth) <= 0.25 else {
                // The reader changed the width again; that pass owns the rewrite.
                reflowBacklog.removeAll()
                return
            }
            // A hidden or rebuilt table cannot host a measurement; the rows
            // keep their last height until the table is measurable again.
            guard canMeasure else { return }
            let count = min(Self.reflowBatchRows, reflowBacklog.count)
            let chunk = reflowBacklog.suffix(count)
            reflowBacklog.removeLast(count)
            let indexes = IndexSet(chunk.compactMap { indexByID[$0] }
                .filter { needsHeight(at: $0, width: measuredWidth) })
            guard !indexes.isEmpty else { continue }
            // The table owns its row-height cache, so it must be the one to
            // invalidate: handing it these indexes makes it re-ask this
            // batch's heights now, and only this batch's.
            let anchor = followsLatest ? nil : currentAnchor()
            withoutAnimation { table.noteHeightOfRows(withIndexesChanged: indexes) }
            restore(anchor)
            #if DEBUG
            MacConversationTableCounters.reflowBatches &+= 1
            #endif
            // Let input, display and scrolling run between batches.
            await Task.yield()
        }
        if generation == reflowGeneration { reflowBacklog.removeAll() }
    }

    /// A displayed row reports its natural height. It only differs from the
    /// measured one when the row's own state changed (an image finished
    /// loading, a question was expanded); apply that as a content change.
    func row(_ id: String, content: ContentKey?, reportedHeight height: CGFloat, width: CGFloat) {
        // Reports from a cell still showing older message content are not news.
        // Allow live height corrections even if `renderKey` metadata (e.g.
        // media availability/generation) refreshed after the cell mounted, as
        // long as the cell still displays this row's current value at this width.
        guard table != nil, abs(width - rowWidth) <= 0.5,
              let index = indexByID[id], rows.indices.contains(index),
              let content, rows[index].value == content.value,
              let measured = heights.measured[id],
              abs(measured.key.width - measurementWidth(for: width)) <= 0.5,
              abs(measured.height - ceil(height)) > 0.5 else { return }
        let liveKey = contentKey(for: rows[index], isFirst: index == 0)
        if let liveKey, measured.key.content != liveKey {
            heights.measured[id] = Measured(
                key: HeightKey(content: liveKey, width: measured.key.width),
                height: ceil(height)
            )
        } else {
            heights.measured[id]?.height = ceil(height)
        }
        #if DEBUG
        MacConversationTableCounters.liveCorrections &+= 1
        #endif
        pendingLiveCorrections.insert(rows[index].id)
        guard !liveCorrectionScheduled else { return }
        liveCorrectionScheduled = true
        // Never change row heights inside the table's own layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, let table = self.table else { return }
            self.liveCorrectionScheduled = false
            let indexes = IndexSet(self.pendingLiveCorrections.compactMap { self.indexByID[$0] })
            self.pendingLiveCorrections.removeAll()
            let anchor = self.followsLatest ? nil : self.currentAnchor()
            self.withoutAnimation { table.noteHeightOfRows(withIndexesChanged: indexes) }
            self.restore(anchor)
        }
    }

    // MARK: Cells

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        #if DEBUG
        let w1Start = DispatchTime.now().uptimeNanoseconds
        #endif
        let item = rows[row]
        if let descriptor = item.nativeMessage,
           let renderKey,
           let document = environment.macConversationTextDocument,
           document.container(for: descriptor.seq) != nil {
            let cell: MacMessageRowCell
            #if DEBUG
            let w1IsNew: Bool
            if let reused = tableView.makeView(withIdentifier: MacMessageRowCell.identifier, owner: nil) as? MacMessageRowCell {
                cell = reused
                w1IsNew = false
            } else {
                cell = MacMessageRowCell()
                w1IsNew = true
            }
            #else
            if let reused = tableView.makeView(withIdentifier: MacMessageRowCell.identifier, owner: nil) as? MacMessageRowCell {
                cell = reused
            } else {
                cell = MacMessageRowCell()
            }
            #endif
            cell.onDidCopy = { [weak self] copiedCell in
                self?.noteCellDidCopy(copiedCell)
            }
            cell.geometryLookup = { [weak self] rowID, cellWidth, desc, isFirst, iScale, tScale, doc in
                self?.cachedNativeGeometry(
                    rowID: rowID,
                    cellWidth: cellWidth,
                    descriptor: desc,
                    isFirst: isFirst,
                    interfaceScale: iScale,
                    sessionTextScale: tScale,
                    document: doc
                )
            }
            cell.configure(
                rowID: item.id,
                descriptor: descriptor,
                isFirst: row == 0,
                isHovered: hoveredRowID == item.id,
                interfaceScale: renderKey.interfaceScale,
                sessionTextScale: renderKey.sessionTextScale,
                colorScheme: renderKey.colorScheme,
                document: document,
                mediaAvailable: renderKey.mediaAvailable,
                mediaGeneration: renderKey.mediaGeneration,
                onPrepareMedia: onPrepareMedia
            )
            #if DEBUG
            Self.w1NoteViewFor((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000), isNew: w1IsNew)
            #endif
            return cell
        }
        let cell: RowCell
        #if DEBUG
        let w1IsNew: Bool
        if let reused = tableView.makeView(withIdentifier: RowCell.identifier, owner: nil) as? RowCell {
            cell = reused
            w1IsNew = false
        } else {
            cell = RowCell()
            w1IsNew = true
            // macOS 27 SwiftUI keeps hover/tooltip hit-test references to
            // hosting views; one freed while its window lives crashes the
            // next mouse movement. Cells live as long as the table (the
            // pool is bounded by the rows realized at once).
            cells.append(cell)
        }
        #else
        if let reused = tableView.makeView(withIdentifier: RowCell.identifier, owner: nil) as? RowCell {
            cell = reused
        } else {
            cell = RowCell()
            // macOS 27 SwiftUI keeps hover/tooltip hit-test references to
            // hosting views; one freed while its window lives crashes the
            // next mouse movement. Cells live as long as the table (the
            // pool is bounded by the rows realized at once).
            cells.append(cell)
        }
        #endif
        cell.show(content(for: item, isFirst: row == 0, measuring: false), id: item.id)
        #if DEBUG
        Self.w1NoteViewFor((Double(DispatchTime.now().uptimeNanoseconds - w1Start) / 1_000_000), isNew: w1IsNew)
        #endif
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func contentKey(for row: MacConversationRow, isFirst: Bool) -> ContentKey? {
        guard let renderKey else { return nil }
        let text = row.nativeMessage.flatMap { environment.macConversationTextDocument?.text(for: $0.seq) }
        return ContentKey(value: row.value, mediaRevision: row.mediaRevision,
                          nativeMessage: row.nativeMessage, nativeTextIdentity: text.map(ObjectIdentifier.init),
                          isFirst: isFirst,
                          render: renderKey)
    }

    func content(for row: MacConversationRow, isFirst: Bool, measuring: Bool) -> AnyView {
        let base = rowContent?(row) ?? AnyView(EmptyView())
        let contentKey = contentKey(for: row, isFirst: isFirst)
        let content = base
            .frame(maxWidth: .infinity, alignment: .leading)
            .chatReadableColumn()
            // The lazy stack's spacing and content margins, now per row.
            .interfacePadding(.top, isFirst ? 0 : Space.xs)
            .padding(.horizontal, Self.rowHorizontalPadding)
            .environment(\.macRowMeasurement, measuring)
        guard !measuring else {
            return AnyView(
                content
                    .modifier(InheritedEnvironment(environment: environment, hoverState: nil))
                    .id("\(row.id)|\(row.mediaRevision)")
            )
        }
        let id = row.id
        return AnyView(
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                    self?.row(id, content: contentKey, reportedHeight: size.height, width: size.width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .modifier(InheritedEnvironment(environment: environment, hoverState: hoverState))
                // A reused cell must realize this row's own views.
                .id(id)
        )
    }

}

#endif
