import AppKit
import SwiftUI

/// Requests AppKit's neutral row selection while retaining native keyboard focus.
struct NativeSidebarSelection: NSViewRepresentable {
    var revealSerial: Int? = nil
    var isSelected: Bool = false
    var onReveal: () -> Void = {}
    /// nil means this marker no longer belongs to the current list structure.
    var selectedState: (() -> Bool?)? = nil

    /// Native repairs must not be interpreted as user navigation or batch edits.
    static var isReconcilingSelection = false

    #if DEBUG
    /// Debug acceptance harnesses drive `NSOutlineView.selectRowIndexes` directly
    /// without a physical `NSEvent`.
    private static let allowsProgrammaticInspectionSelection: Bool = {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-CorralInspectPaneSelection")
            || args.contains("-CorralInspectSmartList")
            || args.contains("-CorralInspectSessionSwitch")
            || args.contains("-CorralInspectBatchSelection")
            || args.contains("-CorralInspectSearchNavigation")
    }()
    #endif

    /// Returns true only when `event` is a fresh pointer gesture inside a mounted
    /// sidebar list or a key press while that sidebar list owns first responder.
    /// Structural `NSOutlineView` refreshes while typing in the composer or
    /// receiving background snapshots return false so they cannot hijack focus.
    @MainActor
    static func isUserInitiatedSidebarInteraction(event: NSEvent? = NSApp.currentEvent) -> Bool {
        #if DEBUG
        if allowsProgrammaticInspectionSelection { return true }
        #endif
        guard let event,
              ProcessInfo.processInfo.systemUptime - event.timestamp < 0.5 else {
            return false
        }
        return TableSelectionHub.isEventTargetedAtSidebar(event)
    }

    @MainActor
    static func reconcileAllSelections(singleSelection: Bool) {
        TableSelectionHub.reconcileAll(singleSelection: singleSelection)
    }

    /// Set only by the debug acceptance harness; unavailable in release UI.
    var debugKey: String? = nil

    func makeNSView(context: Context) -> SelectionAppearanceView {
        SelectionAppearanceView()
    }

    func updateNSView(_ nsView: SelectionAppearanceView, context: Context) {
        nsView.setRevealSerial(revealSerial)
        nsView.onReveal = onReveal
        nsView.selectedState = selectedState
        #if DEBUG
        nsView.debugKey = debugKey
        #endif
        let boundNewRow = nsView.bindRow()
        nsView.revealIfNeeded()
        let previous = nsView.lastKnownSelected
        if previous != isSelected {
            nsView.lastKnownSelected = isSelected
            // Unselected rows mounted on initial launch do not need an async
            // table-selection pass unless the row was previously selected or
            // is becoming selected.
            if isSelected || previous == true {
                nsView.reconcileSelection()
            }
        } else if boundNewRow && isSelected {
            nsView.reconcileSelection()
        }
    }

    static func dismantleNSView(_ nsView: SelectionAppearanceView, coordinator: ()) {
        nsView.unbindRow()
        nsView.selectedState = nil
    }

    /// One NotificationCenter observer per mounted `NSTableView` instead of one
    /// per sidebar row, avoiding O(rows) notification broadcasts on every selection.
    @MainActor
    private final class TableSelectionHub: NSObject {
        private static var hubs: [ObjectIdentifier: TableSelectionHub] = [:]
        private weak var table: NSTableView?
        private var tableID: ObjectIdentifier
        private var members = NSHashTable<SelectionAppearanceView>.weakObjects()
        private var reconcilePending = false

        private init(table: NSTableView) {
            self.table = table
            self.tableID = ObjectIdentifier(table)
            super.init()
            let didChangeNotification = table is NSOutlineView
                ? NSOutlineView.selectionDidChangeNotification
                : NSTableView.selectionDidChangeNotification
            let isChangingNotification = table is NSOutlineView
                ? NSOutlineView.selectionIsChangingNotification
                : NSTableView.selectionIsChangingNotification
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionIsChanging(_:)),
                name: isChangingNotification,
                object: table
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionDidChange(_:)),
                name: didChangeNotification,
                object: table
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        static func register(_ member: SelectionAppearanceView, for table: NSTableView) -> TableSelectionHub {
            let id = ObjectIdentifier(table)
            let hub = hubs[id] ?? {
                let created = TableSelectionHub(table: table)
                hubs[id] = created
                return created
            }()
            hub.members.add(member)
            return hub
        }

        static func isEventTargetedAtSidebar(_ event: NSEvent) -> Bool {
            let liveTables = hubs.values.compactMap(\.table).filter { $0.window != nil }
            guard !liveTables.isEmpty else { return false }
            switch event.type {
            case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                 .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
                guard let eventWindow = event.window else { return false }
                let point = event.locationInWindow
                return liveTables.contains { table in
                    guard table.window === eventWindow else { return false }
                    let container: NSView = table.enclosingScrollView ?? table
                    let rectInWindow = container.convert(container.bounds, to: nil)
                    return rectInWindow.contains(point)
                }
            case .keyDown:
                guard let eventWindow = event.window,
                      let responder = eventWindow.firstResponder as? NSView,
                      !(responder is NSTextView) else {
                    return false
                }
                return liveTables.contains { table in
                    table.window === eventWindow && (responder === table || responder.isDescendant(of: table))
                }
            default:
                return false
            }
        }

        static func reconcileAll(singleSelection: Bool) {
            for hub in hubs.values {
                guard let table = hub.table, table.window != nil else { continue }
                hub.reconcileNow(table, singleSelection: singleSelection)
            }
        }

        func unregister(_ member: SelectionAppearanceView) {
            members.remove(member)
            if members.count == 0 || table == nil {
                NotificationCenter.default.removeObserver(self)
                Self.hubs.removeValue(forKey: tableID)
            }
        }

        private func reconcileNow(_ table: NSTableView, singleSelection: Bool) {
            let mounted = members.allObjects
            if singleSelection {
                var desired = IndexSet()
                for member in mounted {
                    guard let idx = member.desiredSelectedRowIndex(in: table) else { continue }
                    desired.insert(idx)
                }
                if !desired.isEmpty, table.selectedRowIndexes != desired {
                    NativeSidebarSelection.isReconcilingSelection = true
                    defer { NativeSidebarSelection.isReconcilingSelection = false }
                    table.selectRowIndexes(desired, byExtendingSelection: false)
                    return
                }
            }
            for member in mounted {
                member.reconcileAgainstTableNow(table)
            }
        }

        private static func suppressSelectionEmphasis(in table: NSTableView) {
            table.selectedRowIndexes.forEach { index in
                if let row = table.rowView(atRow: index, makeIfNecessary: false), row.isEmphasized {
                    row.isEmphasized = false
                }
            }
        }

        @objc private func selectionIsChanging(_ notification: Notification) {
            guard let table else { return }
            Self.suppressSelectionEmphasis(in: table)
        }

        @objc private func selectionDidChange(_ notification: Notification) {
            if let table {
                Self.suppressSelectionEmphasis(in: table)
            }
            guard !NativeSidebarSelection.isReconcilingSelection, !reconcilePending else { return }
            reconcilePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reconcilePending = false
                guard let table = self.table, table.window != nil else { return }
                self.reconcileNow(table, singleSelection: false)
            }
        }
    }

    final class SelectionAppearanceView: NSView {
        private weak var row: NSTableRowView?
        private var observation: NSKeyValueObservation?
        var revealSerial: Int?
        var onReveal: () -> Void = {}
        private var completedReveal: Int?
        private weak var selectionHub: TableSelectionHub?
        private var selectionRepairPending = false
        var lastKnownSelected: Bool?
        var selectedState: (() -> Bool?)?
        #if DEBUG
        var debugKey: String?
        #endif

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            guard window != nil else { return }
            bindRow()
            revealIfNeeded()
            if lastKnownSelected == true { reconcileSelection() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            bindRow()
            revealIfNeeded()
            if lastKnownSelected == true { reconcileSelection() }
        }

        @discardableResult
        func bindRow() -> Bool {
            if let existing = row, existing.window != nil, isDescendant(of: existing) {
                if existing.isEmphasized { existing.isEmphasized = false }
                return false
            }
            var ancestor = superview
            while let view = ancestor, !(view is NSTableRowView) {
                ancestor = view.superview
            }
            let enclosingRow = ancestor as? NSTableRowView
            guard row !== enclosingRow else { return false }
            unbindRow()
            guard let enclosingRow else { return false }
            row = enclosingRow
            // Observe every mounted row (selected and unselected alike): during
            // mouseDown / long-press / drag tracking, AppKit sets `isEmphasized = true`
            // synchronously on unselected rows inside NSEventTrackingRunLoopMode before
            // SwiftUI updates `isSelected`. Keeping KVO attached prevents Pine-green flashes.
            enclosingRow.isEmphasized = false
            observation = enclosingRow.observe(\.isEmphasized, options: [.new]) { row, _ in
                MainActor.assumeIsolated {
                    if row.isEmphasized { row.isEmphasized = false }
                }
            }
            if let table = enclosingScrollView?.documentView as? NSTableView {
                selectionHub = TableSelectionHub.register(self, for: table)
            }
            return true
        }

        func unbindRow() {
            selectionHub?.unregister(self)
            selectionHub = nil
            observation?.invalidate()
            observation = nil
            row = nil
        }

        fileprivate func desiredSelectedRowIndex(in table: NSTableView) -> Int? {
            guard window != nil, let row = self.row,
                  self.selectedState?() == true else { return nil }
            let index = table.row(for: row)
            return index >= 0 ? index : nil
        }

        fileprivate func reconcileAgainstTableNow(_ table: NSTableView) {
            guard window != nil, let row = self.row,
                  let selected = self.selectedState?() else { return }
            let index = table.row(for: row)
            guard index >= 0, table.selectedRowIndexes.contains(index) != selected else { return }
            NativeSidebarSelection.isReconcilingSelection = true
            defer { NativeSidebarSelection.isReconcilingSelection = false }
            if row.isEmphasized { row.isEmphasized = false }
            if selected {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: true)
            } else {
                table.deselectRow(index)
            }
        }

        /// SwiftUI can preserve a Set binding while its mounted outline loses
        /// selection. Reconcile after its transaction, reading live model state
        /// rather than the value captured before a native selection gesture.
        func reconcileSelection() {
            guard selectedState != nil, !selectionRepairPending else { return }
            selectionRepairPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.selectionRepairPending = false
                guard self.window != nil,
                      let table = self.enclosingScrollView?.documentView as? NSTableView else { return }
                if self.selectionHub == nil {
                    self.selectionHub = TableSelectionHub.register(self, for: table)
                }
                self.reconcileAgainstTableNow(table)
            }
        }

        func setRevealSerial(_ serial: Int?) {
            if serial == nil { completedReveal = nil }
            revealSerial = serial
        }

        func revealIfNeeded() {
            guard let serial = revealSerial, completedReveal != serial, window != nil,
                  let row, let table = enclosingScrollView?.documentView as? NSTableView else { return }
            DispatchQueue.main.async { [weak self, weak table, weak row] in
                guard let self, let table, let row, self.row === row,
                      self.revealSerial == serial, self.window != nil else { return }
                let index = table.row(for: row)
                guard index >= 0 else { return }
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                table.scrollRowToVisible(index)
                self.completedReveal = serial
                self.onReveal()
            }
        }

        #if DEBUG
        /// Query AppKit's actual hit view without dispatching the click or changing focus.
        func debugAcceptsActivationClick(in outline: NSOutlineView) -> Bool? {
            guard enclosingScrollView?.documentView === outline, let row, let window,
                  let content = window.contentView, let container = content.superview else { return nil }
            let visible = convert(bounds, to: outline).intersection(outline.visibleRect)
            guard !visible.isEmpty else { return nil }
            let samples = [0.1, 0.5, 0.9].compactMap { fraction -> Bool? in
                let location = outline.convert(
                    NSPoint(x: visible.minX + visible.width * fraction, y: visible.midY), to: nil)
                // Insets can put mounted, clipped rows behind the filter/footer chrome.
                guard let target = content.hitTest(container.convert(location, from: nil)),
                      target.isDescendant(of: row) else { return nil }
                guard let click = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
                return target.acceptsFirstMouse(for: click)
            }
            return samples.isEmpty ? nil : samples.allSatisfy { $0 }
        }

        /// Read-only probe for the acceptance harness: the row this marker is
        /// mounted in, whether it is selected and whether it intersects the
        /// native list's visible rect.
        func debugRowState() -> (row: Int, selected: Bool, visible: Bool)? {
            guard let row, let table = enclosingScrollView?.documentView as? NSTableView else { return nil }
            let index = table.row(for: row)
            guard index >= 0 else { return nil }
            return (index, table.selectedRowIndexes.contains(index),
                table.rect(ofRow: index).intersects(table.visibleRect))
        }
        #endif
    }
}
