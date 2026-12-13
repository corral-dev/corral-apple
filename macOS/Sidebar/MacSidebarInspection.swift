#if DEBUG
import AppKit
import SwiftUI

extension MacSidebar {
    /// Drives the real sidebar binding and host metadata search without pointer
    /// input. The expected session must start outside the ordinary host window
    /// to reproduce the owner-reported miss; the report keeps that distinction.
    func inspectSidebarSearch() async {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["CORRAL_INSPECTION_SIDEBAR_SEARCH_OUTPUT"],
              let query = environment["CORRAL_INSPECTION_SEARCH"],
              let expected = environment["CORRAL_INSPECTION_SESSION_KEY"] else { return }
        for _ in 0..<100 where sessions.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let original = filter
        let originalExpansion = sectionExpansion
        let outsideInitialWindow = !sessions.contains { $0.key == expected }
        updateFilter(query)
        var found = false
        for _ in 0..<100 {
            if filteredSessions.contains(where: { $0.key == expected }) {
                found = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Search deliberately does not auto-expand date groups in production.
        // Expand only this inspection's target section so the capture proves
        // the mounted row as well as the model hit.
        let targetSection = sidebarSections.first { $0.items.contains { $0.session.key == expected } }
        if let targetSection { sectionExpansion.setExpanded(true, for: targetSection.id, hasActiveScope: true) }
        let rowVisible = visibleKeys.contains(expected)
        let report: [String: Any] = [
            "query": query,
            "expected": expected,
            "outsideInitialWindow": outsideInitialWindow,
            "found": found,
            "rowVisible": rowVisible,
            "section": targetSection?.id ?? "",
            "matchingKeys": filteredSessions.map(\.key),
            "passed": outsideInitialWindow && found && rowVisible,
        ]
        let url = URL(fileURLWithPath: output)
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: url, options: .atomic)
        // Leave the result mounted for a fresh window capture. The harness
        // creates this sentinel after capture; filter state is then restored.
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: output + ".capture-done") { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        updateFilter(original)
        sectionExpansion = originalExpansion
    }

    func recordNavigationReveal(_ key: String) {
        func marker(_ view: NSView) -> NativeSidebarSelection.SelectionAppearanceView? {
            if let found = view as? NativeSidebarSelection.SelectionAppearanceView, found.debugKey == key {
                return found
            }
            return view.subviews.lazy.compactMap(marker).first
        }
        let root = NSApp.windows.first(where: { $0.title == "Corral" })?.contentView
        let state = root.flatMap(marker)?.debugRowState()
        workspace.navigation.host.inspectionSidebarKey = key
        workspace.navigation.host.inspectionSidebar = [
            "membership": sessions.contains { $0.key == key },
            "expanded": visibleKeys.contains(key),
            "selected": selectedKeys == [key],
            "nativeSelected": state?.selected == true,
            "rowVisible": state?.visible == true,
            "conflictingFiltersCleared": filter.isEmpty && quickFilter == .all,
        ]
    }

    /// Exercise the mounted native List without posting pointer/key events.
    /// Reuses the restored pane and changes no session/group membership.
    func inspectPaneSelection() async {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func mountedOutline() -> NSOutlineView? {
            NSApp.windows.compactMap(\.contentView).flatMap(descendants)
                .compactMap { $0 as? NSOutlineView }.first { $0.window != nil }
        }
        func markers(in outline: NSOutlineView) -> [NativeSidebarSelection.SelectionAppearanceView] {
            descendants(outline).compactMap { $0 as? NativeSidebarSelection.SelectionAppearanceView }
        }
        func mountedRows() -> [(key: String, row: Int, selected: Bool)] {
            guard let table = mountedOutline() else { return [] }
            let visible = visibleKeys
            return markers(in: table).compactMap { marker in
                guard let key = marker.debugKey, visible.contains(key),
                      let state = marker.debugRowState(), state.visible else { return nil }
                return (key, state.row, state.selected)
            }
        }
        for _ in 0..<100 {
            if mountedRows().count >= 2 { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let mountedKeys = mountedRows().map(\.key)
        guard let outline = mountedOutline(), mountedKeys.count >= 2,
              let key = workspace.focusedKey.flatMap({ mountedKeys.contains($0) ? $0 : nil })
                ?? mountedKeys.first else { return }
        let original = selectedKeys
        let originalPanes = workspace.paneKeys, originalFocus = workspace.focusedKey
        defer {
            workspace.inspectionRestoreWorkspace(keys: originalPanes, focus: originalFocus)
            selectedKeys = original.intersection(visibleKeys)
        }
        // Local restoration avoids any layout write or new assistant launch.
        workspace.restorePanes([key])
        try? await Task.sleep(for: .milliseconds(350))
        func nativeKeys() -> Set<String> {
            Set(mountedRows().filter(\.selected).map(\.key))
        }
        func settleSelection() async {
            for _ in 0..<50 {
                if selectedKeys == [key], nativeKeys() == [key] { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let availableRows = mountedRows()
        let pair = Set([key, availableRows.first(where: { $0.key != key })?.key].compactMap { $0 })
        let rowIndexes = IndexSet(availableRows.filter { pair.contains($0.key) }.map(\.row))
        mountedOutline()?.selectRowIndexes(rowIndexes, byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        var checks = ["nativeBatchPreservesPane": selectedKeys.count >= 2 && workspace.focusedKey == key]
        let activationTargets = mountedOutline().map { table in
            markers(in: table).compactMap { $0.debugAcceptsActivationClick(in: table) }
        } ?? []
        checks["mountedSessionCellsAcceptActivationClick"] = activationTargets.count >= 2
            && activationTargets.allSatisfy { $0 }
        workspace.focus(key)
        await settleSelection()
        checks["reactivationClearsBatch"] = selectedKeys == [key] && nativeKeys() == [key]
        let batchResult: [String: Any] = ["selected": selectedKeys.sorted(), "native": nativeKeys().sorted(),
                                          "outlineReplaced": mountedOutline() !== outline,
                                          "focused": workspace.focusedKey ?? "", "serial": workspace.paneFocusSerial]
        mountedOutline()?.deselectAll(nil)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeClearKeepsCurrent"] = selectedKeys == [key] && nativeKeys() == [key]
        mountedOutline()?.selectRowIndexes(rowIndexes, byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        clearBatchSelection()
        await settleSelection()
        checks["clearBatchKeepsCurrent"] = selectedKeys == [key] && nativeKeys() == [key]
        workspace.focus(key)
        await settleSelection()
        checks["reactivationRestoresClearedRow"] = selectedKeys == [key] && nativeKeys() == [key]
        var selectAllAvailable = false
        if let table = mountedOutline() {
            table.window?.makeFirstResponder(table)
            let dispatched = NSApp.sendAction(NSSelectorFromString("selectAll:"), to: nil, from: nil)
            try? await Task.sleep(for: .milliseconds(350))
            selectAllAvailable = dispatched && selectedKeys.count >= 2
            if selectAllAvailable {
                workspace.focus(key)
                await settleSelection()
                checks["reactivationAfterSelectAllAction"] = selectedKeys == [key] && nativeKeys() == [key]
            }
        }
        let output = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PANE_SELECTION_OUTPUT"]
            ?? "/tmp/corral-pane-selection.json"
        let evidence: [String: Any] = ["checks": checks, "selected": selectedKeys.sorted(),
                                      "focused": workspace.focusedKey ?? "", "expected": key,
                                      "visible": visibleKeys.sorted(),
                                      "mounted": mountedRows().map { ["key": $0.key, "row": $0.row, "selected": $0.selected] as [String: Any] },
                                      "selectAllActionAvailable": selectAllAvailable,
                                      "activationTargets": activationTargets.count,
                                      "batchResult": batchResult,
                                      "nativeSelected": nativeKeys().sorted(),
                                      "physicalInput": "not exercised; native List selection and production workspace focus"]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPaneSelectionHold") {
            try? await Task.sleep(for: .seconds(8))
        }
    }

    /// Move the native clip in both directions without moving the pointer.
    func inspectSmartList(_ outline: NSOutlineView) async -> [[String: Any]] {
        guard let scroll = outline.enclosingScrollView else { return [] }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let sections = sidebarSections
        var samples: [[String: Any]] = []
        for delta in [48.0, -48.0] {
            let stall = MainThreadStallProbe()
            let builds = orderBox.smartBuilds
            let start = clip.bounds.minY
            var steps: [Double] = []
            stall.begin()
            for _ in 0..<32 {
                let t = ContinuousClock.now
                clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta)).origin)
                scroll.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .milliseconds(12))
                steps.append(MacSessionSwitchInspection.milliseconds(t.duration(to: .now)))
            }
            var record = stall.end()
            record["phase"] = delta > 0 ? "down" : "up"
            record["travel"] = clip.bounds.minY - start
            record["stepsMs"] = steps
            record["sections"] = sections.count
            record["smartBuilds"] = orderBox.smartBuilds - builds
            samples.append(record)
        }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        try? await Task.sleep(for: .milliseconds(350))
        guard let group = sections.first(where: {
            if case .smartGroup = $0.kind { return expansion(for: $0).wrappedValue }
            return false
        }) else { return samples }
        for _ in 0..<3 {
            for phase in ["collapse", "expand"] {
                let count = outline.numberOfRows
                let stall = MainThreadStallProbe()
                let builds = orderBox.smartBuilds
                stall.begin()
                let t = ContinuousClock.now
                toggleSection(group)
                for _ in 0..<500 where outline.numberOfRows == count {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                let elapsed = MacSessionSwitchInspection.milliseconds(t.duration(to: .now))
                try? await Task.sleep(for: .milliseconds(350))
                var record = stall.end(splitAtMs: elapsed)
                record["phase"] = phase
                record["rowsChanged"] = outline.numberOfRows - count
                record["rowsMs"] = elapsed
                record["smartBuilds"] = orderBox.smartBuilds - builds
                samples.append(record)
            }
        }
        return samples
    }

    /// Drive native selection on ended chats; measure highlight, realized rows and trailing stalls.
    func inspectSidebarClickSwitch() async {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func mountedOutline() -> NSOutlineView? {
            NSApp.windows.compactMap(\.contentView).flatMap(descendants)
                .compactMap { $0 as? NSOutlineView }.first { $0.window != nil }
        }
        var outline: NSOutlineView?
        for _ in 0..<100 {
            outline = mountedOutline()
            if outline != nil, workspace.layout.revision > 0, !sidebarSections.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard let outline else { return }
        let smart = ProcessInfo.processInfo.arguments.contains("-CorralInspectSmartList")
        if smart {
            for _ in 0..<100 {
                if isSmartModeActive, smartListFeed?.snapshot != nil, !sectionDock.sessionRowIndices.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard isSmartModeActive, smartListFeed?.snapshot != nil else { return }
            try? await Task.sleep(for: .seconds(4))
        }
        let originalExpansion = sectionExpansion
        let originalSelected = selectedKeys
        let originalPanes = workspace.paneKeys
        let originalFocus = workspace.focusedKey
        let originalRuntimes = runtimeFilter
        defer {
            runtimeFilter = originalRuntimes
            sectionExpansion = originalExpansion
            selectedKeys = originalSelected.intersection(visibleKeys)
            workspace.inspectionRestoreWorkspace(keys: originalPanes, focus: originalFocus)
        }
        var samples = smart ? await inspectSmartList(outline) : []

        func collectCandidates() -> [(key: String, row: Int)] {
            // Native indices include Show More/Less and exclude hidden preview members.
            let rows = sectionDock.sessionRowIndices.map { (key: $0.key, row: $0.value) }.sorted { $0.row < $1.row }
            return rows.filter { row in
                guard let summary = feed.listStore.session(for: row.key) else { return false }
                return !summary.live && !summary.hosted && summary.attention == .none
                    && workspace.layout.group(containing: row.key) == nil
                    && workspace.mode(for: row.key) == .chat
                    && !workspace.paneKeys.contains(row.key)
                    && workspace.paneSurfaces.existingEntry(for: row.key) == nil
            }
        }
        var candidates = collectCandidates()
        if candidates.count < 4 {
            for section in sidebarSections where !expansion(for: section).wrappedValue {
                sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: hasActiveScope)
            }
            try? await Task.sleep(for: .milliseconds(250))
            candidates = collectCandidates()
        }
        guard candidates.count >= 4 else {
            sectionExpansion = originalExpansion
            return
        }

        let targets = Array(candidates.prefix(2))
        // Cycle 0: cold native sidebar clicks; Cycles 1-2: warm native sidebar clicks.
        for cycle in 0..<3 {
            for target in targets {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                guard sectionDock.sessionRowIndices[target.key] == target.row else { return }
                let builds = orderBox.smartBuilds
                MacSwitchPhaseTimers.reset()
                let clock = ContinuousClock()
                let started = clock.now
                let stall = MainThreadStallProbe()
                stall.begin()
                outline.selectRowIndexes(IndexSet(integer: target.row), byExtendingSelection: false)
                let sidebarSelectMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                var highlightMs = -1.0
                var realizedMs = -1.0
                for _ in 0..<1000 {
                    if highlightMs < 0, selectedKeys == [target.key], outline.selectedRow == target.row {
                        highlightMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                    }
                    if workspace.focusedKey == target.key,
                       MacSessionSwitchInspection.hasRealizedContent(
                           workspace.paneSurfaces.existingEntry(for: target.key)?.view,
                           store: workspace.paneSurfaces.store(for: target.key)
                       ) {
                        realizedMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                try? await Task.sleep(for: .milliseconds(350))
                var record = stall.end(splitAtMs: realizedMs >= 0 ? realizedMs : nil)
                record["phase"] = cycle == 0 ? "cold" : "warm"
                record["cycle"] = cycle
                record["smartBuilds"] = orderBox.smartBuilds - builds
                record["row"] = target.row
                record["sidebarSelectMs"] = sidebarSelectMs
                record["sidebarHighlightMs"] = highlightMs
                record["realizedContentMs"] = realizedMs
                record["hideMs"] = MacSwitchPhaseTimers.totalHideMs
                record["revealMs"] = MacSwitchPhaseTimers.totalRevealMs
                samples.append(record)
            }
        }

        // Rapid cold burst: click two cold sessions back-to-back in the same turn
        // and confirm the intermediate cold session is skipped (not mounted).
        let burst = Array(candidates.dropFirst(2).prefix(2))
        let burstClock = ContinuousClock()
        let burstStart = burstClock.now
        let burstStall = MainThreadStallProbe()
        burstStall.begin()
        outline.selectRowIndexes(IndexSet(integer: burst[0].row), byExtendingSelection: false)
        outline.selectRowIndexes(IndexSet(integer: burst[1].row), byExtendingSelection: false)
        let burstSelectMs = MacSessionSwitchInspection.milliseconds(burstStart.duration(to: burstClock.now))
        var burstRealizedMs = -1.0
        for _ in 0..<1000 {
            if workspace.focusedKey == burst[1].key,
               MacSessionSwitchInspection.hasRealizedContent(
                   workspace.paneSurfaces.existingEntry(for: burst[1].key)?.view,
                   store: workspace.paneSurfaces.store(for: burst[1].key)
               ) {
                burstRealizedMs = MacSessionSwitchInspection.milliseconds(burstStart.duration(to: burstClock.now))
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        try? await Task.sleep(for: .milliseconds(350))
        var burstRecord = burstStall.end(splitAtMs: burstRealizedMs >= 0 ? burstRealizedMs : nil)
        burstRecord["phase"] = "rapid-cold-burst"
        burstRecord["sidebarSelectMs"] = burstSelectMs
        burstRecord["realizedContentMs"] = burstRealizedMs
        burstRecord["skippedIntermediateColdMount"] = workspace.paneSurfaces.existingEntry(for: burst[0].key) == nil
        samples.append(burstRecord)

        if smart && ProcessInfo.processInfo.arguments.contains("-CorralInspectSmartRuntimes") {
            for runtime in SessionRuntimeFilter.ordered where runtime != .all {
                runtimeFilter = [runtime]
                for section in sidebarSections {
                    sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: true)
                }
                try? await Task.sleep(for: .milliseconds(450))
                let rows = sectionDock.sessionRowIndices.sorted { $0.value < $1.value }
                var result: [String: Any] = ["phase": "runtime", "runtime": runtime.rawValue, "rows": rows.count]
                defer { samples.append(result) }
                guard let target = rows.first(where: { row in
                    guard let summary = feed.listStore.session(for: row.key) else { return false }
                    return runtime.matches(summary) && !summary.live && !summary.hosted
                        && summary.attention == .none && workspace.layout.group(containing: row.key) == nil
                        && workspace.mode(for: row.key) == .chat && workspace.focusedKey != row.key
                }) else { continue }
                outline.selectRowIndexes(IndexSet(integer: target.value), byExtendingSelection: false)
                for _ in 0..<150 {
                    if selectedKeys == [target.key], workspace.focusedKey == target.key,
                       MacSessionSwitchInspection.hasRealizedContent(
                           workspace.paneSurfaces.existingEntry(for: target.key)?.view,
                           store: workspace.paneSurfaces.store(for: target.key)) {
                        result["realized"] = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        let report: [String: Any] = ["samples": samples]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-sidebar-click-switch.json"), options: .atomic)
        }

    }

    /// Public native selection, a non-posted context-menu query and native
    /// menu actions only. No input event is posted; host data is untouched.
    func inspectSessionMultiSelection() async {
        for _ in 0..<80 where visibleKeys.count < 3 { try? await Task.sleep(for: .milliseconds(250)) }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func hasOutline(_ window: NSWindow) -> Bool {
            window.contentView.map { descendants($0).contains { $0 is NSOutlineView } } == true
        }
        for _ in 0..<80 {
            if NSApp.windows.contains(where: hasOutline) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let window = NSApp.windows.first(where: hasOutline), let root = window.contentView,
        let outline = descendants(root).compactMap({ $0 as? NSOutlineView }).first else { return }
        var rows: [(key: String, row: Int)] = []
        var index = 0
        for section in sidebarSections {
            index += 1
            if expansion(for: section).wrappedValue {
                for item in section.items { rows.append((item.session.key, index)); index += 1 }
            }
        }
        for _ in 0..<80 where outline.numberOfRows != index { try? await Task.sleep(for: .milliseconds(250)) }
        guard rows.count >= 3, outline.numberOfRows == index else {
            NSLog("Multi-selection inspection row mismatch: native=%d projected=%d", outline.numberOfRows, index)
            return
        }
        let original = selectedKeys
        let panes = workspace.paneKeys, focus = workspace.focusedKey
        var checks: [String: Bool] = [:]
        outline.selectRowIndexes(IndexSet(rows.prefix(2).map(\.row)), byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeMultipleSelection"] = selectedKeys == Set(rows.prefix(2).map(\.key))
        outline.selectRowIndexes(IndexSet(integer: rows[2].row), byExtendingSelection: true)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeAdditiveSelection"] = selectedKeys == Set(rows.prefix(3).map(\.key))
        outline.selectAll(nil)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeSelectAllVisible"] = selectedKeys == visibleKeys
        checks["conversationAndPanesPreserved"] = workspace.paneKeys == panes && workspace.focusedKey == focus
        let oldFilter = filter
        filter = "corral-no-matching-session-multiselection-probe"
        for _ in 0..<40 {
            if sidebarSections.isEmpty && selectedKeys.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        checks["filterActuallyChanged"] = sidebarSections.isEmpty
        checks["filterPrunesHiddenTargets"] = selectedKeys.isEmpty
        filter = oldFilter
        try? await Task.sleep(for: .milliseconds(400))
        var menuRows = Array(rows.prefix(2))
        if let unpinned = rows.first(where: { !workspace.layout.isPinned($0.key) }) {
            menuRows.append(unpinned)
        } else {
            menuRows.append(rows[2])
        }
        switch ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PIN_MENU"] {
        case "split", "split-pinned":
            if let split = rows.first(where: {
                workspace.layout.group(containing: $0.key) != nil && workspace.layout.isPinned($0.key)
            }) ?? rows.first(where: { workspace.layout.group(containing: $0.key) != nil }) {
                menuRows = [split]
            }
        case "split-unpinned":
            if let split = rows.first(where: {
                workspace.layout.group(containing: $0.key) != nil && !workspace.layout.isPinned($0.key)
            }) {
                menuRows = [split]
            }
        case "session":
            if let standalone = rows.first(where: { workspace.layout.group(containing: $0.key) == nil }) {
                menuRows = [standalone]
            }
        default:
            break
        }
        selectedKeys = Set(menuRows.map(\.key))
        for _ in 0..<40 {
            let current = descendants(root).compactMap { $0 as? NSOutlineView }.first
            if current?.selectedRowIndexes.count == menuRows.count { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(1))
        let currentOutline = descendants(root).compactMap { $0 as? NSOutlineView }.first ?? outline
        let output = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_MULTISELECT_OUTPUT"]
            ?? "/tmp/corral-multiselect.json"
        let buttons = descendants(root).compactMap { $0 as? NSButton }
        let button = buttons.first { $0.accessibilityIdentifier() == "corral.session.selection-actions" }
            ?? buttons.first { $0.title == String(localized: "mac.sessions.actions") }
            ?? buttons.first { $0.accessibilityLabel() == String(localized: "mac.sessions.actions") }
            ?? buttons.first {
                $0 is NSPopUpButton && $0.convert($0.bounds, to: nil).maxY < 100
            }
        let targetRow = menuRows.count > 1 ? menuRows[1] : menuRows[0]
        let point = currentOutline.convert(NSPoint(x: 80, y: currentOutline.rect(ofRow: targetRow.row).midY), to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 0)
        let contextMenu = event.flatMap { currentOutline.menu(for: $0) }
        let evidence: [String: Any] = ["checks": checks, "selectedCount": selectedKeys.count,
                                      "selectedKeys": selectedKeys.sorted(),
                                      "nativeSelectedCount": currentOutline.selectedRowIndexes.count,
                                      "nativeTables": descendants(root).compactMap { $0 as? NSTableView }.map { $0.numberOfRows },
                                      "filter": filter, "visibleCount": visibleKeys.count,
                                      "menuButtonFound": button != nil,
                                      "contextMenuAvailable": contextMenu != nil,
                                      "buttons": buttons.map {
                                          ["title": $0.title, "id": $0.accessibilityIdentifier(),
                                           "label": $0.accessibilityLabel() ?? "",
                                           "class": String(describing: type(of: $0)),
                                           "frame": NSStringFromRect($0.convert($0.bounds, to: nil))]
                                      },
                                      "physicalInput": "not exercised; public selection APIs, non-posted menu query and native menu actions"]
        let recorder = MacSessionMenuInspection(output: URL(fileURLWithPath: output)) { evidence }
        defer { recorder.stop() }
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output + ".selection"), options: .atomic)
        }
        if let contextMenu {
            contextMenu.popUp(positioning: nil, at: NSPoint(x: 120, y: currentOutline.rect(ofRow: targetRow.row).midY),
                              in: currentOutline)
        } else if let button, let action = button.action {
            NSApp.sendAction(action, to: button.target, from: button)
        } else if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        try? await Task.sleep(for: .seconds(15))
        selectedKeys = original.intersection(visibleKeys)
    }

    /// Exercise production header actions with a project scope; never drive input.
    func inspectDateDisclosures() async {
        for _ in 0..<40 where sessions.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        let paths = Dictionary(grouping: sessions, by: SessionListFiltering.directoryIdentity)
        guard let path = paths.filter({ !$0.key.isEmpty }).max(by: { $0.value.count < $1.value.count })?.key else { return }
        let previous = projectFilter
        defer { projectFilter = previous }
        projectFilter = [.project(path: path)]
        try? await Task.sleep(for: .milliseconds(500))
        let sections = DesktopSidebarProjection.sections(
            sessions: filteredSessions, layout: sidebarLayout, filter: filter, order: &orderBox.order
        )
        func inventory() -> [NSObject] {
            guard let root = NSApp.windows.first(where: { $0.title == "Corral" })?.contentView else { return [] }
            var seen = Set<ObjectIdentifier>()
            func walk(_ object: NSObject) -> [NSObject] {
                guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
                let children = ((object as? any NSAccessibilityProtocol)?.accessibilityChildren() ?? []).compactMap { $0 as? NSObject }
                return [object] + children.flatMap(walk) + ((object as? NSView)?.subviews.flatMap(walk) ?? [])
            }
            return walk(root)
        }
        func rowCount() -> Int { inventory().compactMap { $0 as? NSOutlineView }.first?.numberOfRows ?? -1 }
        var outcomes: [[String: Any]] = []
        for section in sections {
            let before = expansion(for: section).wrappedValue
            let beforeRows = rowCount()
            toggleSection(section)
            try? await Task.sleep(for: .milliseconds(300))
            let collapsed = !expansion(for: section).wrappedValue
            let afterRows = rowCount()
            toggleSection(section)
            try? await Task.sleep(for: .milliseconds(300))
            outcomes.append(["section": section.id, "initialExpanded": before,
                             "collapsed": collapsed,
                             "expanded": expansion(for: section).wrappedValue,
                             "rowsBefore": beforeRows, "rowsCollapsed": afterRows, "rowsExpanded": rowCount()])
        }
        let evidence: [String: Any] = ["projectScoped": hasActiveScope, "matchedSessions": filteredSessions.count,
                                      "ordinaryOverridesUnchanged": sectionExpansion.unfiltered.isEmpty, "outcomes": outcomes,
                                      "actionRoute": "same production title-button callback; physical/AX click not exercised"]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-date-disclosures.json"), options: .atomic)
        }
    }

    /// Read mounted native row geometry; no pointer, key or host-data actions.
    func recordSidebarGeometry() {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        guard let window = NSApp.windows.first(where: { $0.title == "Corral" }),
              let root = window.contentView,
              let outline = descendants(root).compactMap({ $0 as? NSOutlineView }).first else { return }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectAllSpaces") {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.orderBack(nil)
        }
        let rows: [[String: Any]] = (0..<min(outline.numberOfRows, 30)).map { row in
            ["row": row, "height": outline.rect(ofRow: row).height,
             "y": outline.rect(ofRow: row).minY,
             "level": outline.level(forRow: row)]
        }
        let projected = DesktopSidebarProjection.sections(
            sessions: filteredSessions, layout: sidebarLayout, filter: filter, order: &orderBox.order,
            now: feed.listStore.presentationDate, calendar: feed.listStore.presentationCalendar
        ).flatMap(\.items)
        let evidence: [String: Any] = ["rows": rows, "runtimeCount": runtimeFilter.count,
                                       "projectCount": projectFilter.count,
                                       "matchedSessions": filteredSessions.count,
                                       "projectedRows": projected.count,
                                       "splitMemberRows": projected.filter { $0.split != nil }.count,
                                       "uniqueSessionRows": Set(projected.map(\.id)).count,
                                       "layoutRevision": workspace.layout.revision]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: .prettyPrinted) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-sidebar-geometry.json"), options: .atomic)
        }
        // Export the app's own content for spacing review when desktop capture
        // is unavailable. This does not include WindowServer compositing.
        if !sessions.isEmpty,
           let path = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SIDEBAR_OUTPUT"],
           !FileManager.default.fileExists(atPath: path),
           let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.layoutSubtreeIfNeeded()
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: root.bounds, to: bitmap)
            }
            if let data = bitmap.representation(using: .png, properties: [:]) {
                do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
                catch { NSLog("Sidebar inspection export failed: %@", error.localizedDescription) }
            }
        }
    }
}
#endif
