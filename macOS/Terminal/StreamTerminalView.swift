import AppKit
import Carbon.HIToolbox
import SwiftTerm

@objc private protocol TerminalStandardEditActions {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
}

/// SwiftTerm's view with the host stream's rules: replies the emulator
/// generates while drawing host output are dropped (tmux already answered the
/// agent's queries), mouse reports go to the host under the pane's focus
/// rule, and paste goes to the host paste path.
final class StreamTerminalView: SwiftTerm.TerminalView {
    var onPaste: ((String) -> Void)?
    var contextMenuCellSize: CGSize = .zero
    /// Maps unclaimed Command combinations (and ⌘C without selection) to Control
    /// for Agent TUI panes. Project shell panes leave this disabled.
    var mapsCommandToControl = false
    /// Overridable menu lookup for headless tests; production uses `NSApp.mainMenu`.
    var commandMenuProvider: (() -> NSMenu?)?
    private var keyMonitor: Any?
    private var remappedCommandKeyCodes: Set<UInt16> = []

    private static let nonReservedDisabledMenuActions: Set<Selector> = [
        #selector(NSText.copy(_:)),
        #selector(NSText.cut(_:)),
        #selector(TerminalStandardEditActions.undo(_:)),
        #selector(TerminalStandardEditActions.redo(_:)),
    ]

    /// Metal owns a `CAMetalLayer` subview, while AppKit still allocates a full
    /// Retina backing-store IOSurface whenever a subclass overrides `draw(_:)`
    /// without opting into `wantsUpdateLayer`. Skip layer backing while Metal
    /// renders, while hidden, or before window attachment; keep `draw(_:)` active
    /// for visible CoreGraphics fallback.
    override var wantsUpdateLayer: Bool {
        isUsingMetalRenderer || isHiddenOrHasHiddenAncestor || window == nil
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.contents = nil
    }

    /// Drops any previously created AppKit layer contents once the terminal is
    /// backed by Metal or idle offscreen.
    func releaseBackingStoreIfIdle() {
        guard wantsUpdateLayer else { return }
        layer?.contents = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if !selectionActive, let sessionMenu = paneSessionContextMenu() {
            return sessionMenu
        }
        let menu = NSMenu()
        menu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) {
            menu.automaticallyInsertsWritingToolsItems = false
        }
        for (title, action) in [
            (String(localized: "action.copy"), #selector(copy(_:))),
            (String(localized: "composer.key.paste"), #selector(paste(_:))),
            (String(localized: "action.select_all"), #selector(selectAll(_:)))
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        return menu
    }

    private var suppressNextRightMouseUp = false

    /// SwiftTerm's `rightMouseDown` forwards right-clicks to mouse-tracking TUIs
    /// (Claude Code, Codex, OpenCode, Pi) instead of calling `super.rightMouseDown`,
    /// which prevents AppKit from ever invoking `menu(for:)`. Keep Option+right-click
    /// for raw TUI mouse reporting, and let normal right-click always open the native
    /// context menu.
    override func rightMouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            suppressNextRightMouseUp = false
            super.rightMouseDown(with: event)
            return
        }
        if let menu = menu(for: event) {
            suppressNextRightMouseUp = true
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        suppressNextRightMouseUp = false
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        if suppressNextRightMouseUp {
            suppressNextRightMouseUp = false
            return
        }
        super.rightMouseUp(with: event)
    }

    func isText(at point: NSPoint) -> Bool {
        guard bounds.contains(point), contextMenuCellSize.width > 0, contextMenuCellSize.height > 0 else {
            return false
        }
        let col = Int(point.x / contextMenuCellSize.width)
        let row = Int((bounds.height - point.y) / contextMenuCellSize.height)
        guard let snapshot = terminalContentSnapshot(region: .viewport),
              snapshot.rows.indices.contains(row) else { return false }
        let cells = snapshot.rows[row].cells
        guard cells.indices.contains(col) else { return false }
        let cell = cells[col].width == 0 && col > 0 ? cells[col - 1] : cells[col]
        return !cell.text.isEmpty && cell.text != "\0" && !cell.text.allSatisfy(\.isWhitespace)
    }

    /// The person's mouse reports (wheel, click, drag, motion) with the type
    /// of the event that produced them.
    var onMouseReport: ((ArraySlice<UInt8>, NSEvent.EventType?) -> Void)?
    /// True only during the synchronous parse of host output, on the main thread.
    private var feedingHost = false

    func feedFromHost(_ data: Data) {
        #if DEBUG
        Self.feedCount += 1
        Self.feedBytes += data.count
        #endif
        feedingHost = true
        defer { feedingHost = false }
        feedPreservingSelection(data)
    }

    #if DEBUG
    private var inspectionMouseEventType: NSEvent.EventType?

    /// Direct fixture delivery has no NSApp.currentEvent of its own. Scope the
    /// event type to this native call instead of borrowing unrelated live input.
    func inspectionScrollWheel(with event: NSEvent) {
        let previous = inspectionMouseEventType
        inspectionMouseEventType = .scrollWheel
        defer { inspectionMouseEventType = previous }
        scrollWheel(with: event)
    }

    /// Streaming diagnostics; compiled out of Release. `setNeedsDisplay` is the
    /// row range SwiftTerm asks AppKit to repaint, so counting its height in
    /// rows tells whether a frame's damage is a few rows or the whole screen.
    static var feedCount = 0
    static var feedBytes = 0
    static var invalidations = 0
    static var invalidatedRows = 0.0
    static var totalRows = 0

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        Self.invalidations += 1
        let rows = max(1, terminalDimensions.rows)
        Self.totalRows = rows
        let rowHeight = bounds.height > 0 ? bounds.height / CGFloat(rows) : 0
        if rowHeight > 0 {
            Self.invalidatedRows += min(Double(rows), Double(invalidRect.height / rowHeight))
        }
        super.setNeedsDisplay(invalidRect)
    }
    #endif

    /// Coalesced mouse reports emitted synchronously within one AppKit event
    /// (for example SwiftTerm emitting 4–6 SGR wheel reports inside one
    /// `scrollWheel` call) so the entire event travels in one `terminal.input`
    /// RPC instead of splitting 1 + (N-1) across two round trips.
    private var pendingMouseReportBytes: [UInt8] = []
    private var pendingMouseReportType: NSEvent.EventType?
    private var pendingMouseReportFlushScheduled = false

    private func flushPendingMouseReports() {
        pendingMouseReportFlushScheduled = false
        guard !pendingMouseReportBytes.isEmpty else { return }
        let bytes = pendingMouseReportBytes
        let type = pendingMouseReportType
        pendingMouseReportBytes.removeAll(keepingCapacity: true)
        pendingMouseReportType = nil
        onMouseReport?(bytes[...], type)
    }

    /// SwiftTerm 1.99 sends parser replies and mouse reports through this one
    /// callback (keyboard input uses TerminalViewDelegate). Replies arise only
    /// while host output is parsed, synchronously on the main thread; tmux
    /// already answered them, so they are dropped. Anything else comes from
    /// SwiftTerm's own mouse handlers on the main thread, inside its terminal
    /// lock: capture the dispatching event now and deliver after the lock.
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            guard !feedingHost, onMouseReport != nil else { return }
            #if DEBUG
            let type = inspectionMouseEventType ?? NSApp.currentEvent?.type
            #else
            let type = NSApp.currentEvent?.type
            #endif
            if !pendingMouseReportBytes.isEmpty && pendingMouseReportType != type {
                let bytes = pendingMouseReportBytes
                let prevType = pendingMouseReportType
                pendingMouseReportBytes.removeAll(keepingCapacity: true)
                DispatchQueue.main.async { [weak self] in self?.onMouseReport?(bytes[...], prevType) }
            }
            pendingMouseReportType = type
            pendingMouseReportBytes.append(contentsOf: data)
            if !pendingMouseReportFlushScheduled {
                pendingMouseReportFlushScheduled = true
                DispatchQueue.main.async { [weak self] in self?.flushPendingMouseReports() }
            }
        }
    }

    /// A click into the terminal takes the keyboard, whichever of SwiftTerm's
    /// subviews received it.
    override func mouseDown(with event: NSEvent) {
        if let window, window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
        super.mouseDown(with: event)
    }

    // MARK: - IME anchoring under Metal

    /// SwiftTerm's Metal path draws the cursor itself and leaves `caretView`
    /// (which `firstRect` and the marked-text overlay anchor to) frozen at
    /// its pre-Metal frame, so the input-method candidate window and the
    /// inline composition preview appear at a stale position. While the Metal
    /// renderer is active, anchor both to the live cursor from the content
    /// snapshot instead; otherwise defer to SwiftTerm.
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        if isUsingMetalRenderer, let cursor = liveCursorRect(), let window {
            return window.convertToScreen(convert(cursor, to: nil))
        }
        return super.firstRect(forCharacterRange: range, actualRange: actualRange)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        guard isUsingMetalRenderer, let cursor = liveCursorRect() else { return }
        repositionMarkedTextOverlay(cursorMaxY: cursor.maxY, caretX: cursor.minX, cellHeight: cursor.height)
    }

    /// Cursor cell in this view's coordinates, mirroring SwiftTerm's cursor
    /// math (non-flipped: row 0 at the top). Nil when the snapshot is
    /// unavailable or the cursor is outside the visible viewport, in which
    /// case the caller falls back to SwiftTerm's answer.
    private func liveCursorRect() -> NSRect? {
        guard let snapshot = terminalContentSnapshot(region: .viewport),
              let top = snapshot.rows.first else { return nil }
        let screenRow = snapshot.cursorRow - top.absoluteRow
        guard screenRow >= 0, screenRow < snapshot.rows.count else { return nil }
        let row = snapshot.rows[screenRow]
        guard row.absoluteRow == snapshot.cursorRow else { return nil }
        let col = min(max(0, snapshot.cursorColumn), row.cells.count)
        let xCells = row.cells.prefix(col).reduce(0) { $0 + max(0, $1.width) }
        let cell = TerminalAppearance.cellSize(fontSize: font.pointSize, scale: window?.backingScaleFactor)
        let width = col < row.cells.count
            ? CGFloat(max(1, row.cells[col].width)) * cell.width
            : cell.width
        return NSRect(
            x: CGFloat(xCells) * cell.width,
            y: bounds.height - CGFloat(screenRow + 1) * cell.height,
            width: width,
            height: cell.height
        )
    }

    /// The overlay is SwiftTerm-private, so it is found by class name and
    /// only its stale origin/exclusion (both derived from the frozen caret)
    /// are corrected; size and text stay as SwiftTerm laid them out.
    private func repositionMarkedTextOverlay(cursorMaxY: CGFloat, caretX: CGFloat, cellHeight: CGFloat) {
        guard let overlay = subviews.first(where: {
            $0 is NSTextView && NSStringFromClass(type(of: $0)).contains("DictationOverlay")
        }) as? NSTextView,
              let container = overlay.textContainer else { return }
        var frame = overlay.frame
        frame.origin.y = cursorMaxY - frame.height
        overlay.frame = frame
        let overlayX = frame.minX
        let exclusionWidth = max(0, caretX - overlayX)
        container.exclusionPaths = exclusionWidth > 0
            ? [NSBezierPath(rect: NSRect(x: 0, y: 0, width: exclusionWidth, height: cellHeight + 1))]
            : []
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) || item.action == #selector(pasteAsPlainText(_:)) {
            return Self.pasteableText(from: .general) != nil
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any) {
        guard let text = Self.pasteableText(from: .general) else { return }
        // Cap a single paste at 1 MiB: larger blobs go through the host paste
        // path via TerminalInputSender, but one paste event must not queue
        // gigabytes behind the typing order.
        let capped = text.count > 1_048_576 ? String(text.prefix(1_048_576)) : text
        onPaste?(capped)
    }

    @objc func pasteAsPlainText(_ sender: Any?) {
        paste(sender as Any)
    }

    static func pasteableText(from pasteboard: NSPasteboard) -> String? {
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return text
        }
        if let url = pasteboard.string(forType: .URL), !url.isEmpty {
            return url
        }
        return nil
    }

    // MARK: - Command-to-Control mapping (Agent TUI) & direct Paste

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopKeyMonitor()
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.interceptKeyEvent(event)
        }
    }

    func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        remappedCommandKeyCodes.removeAll()
    }

    /// Intercepts focused terminal key events before AppKit menu dispatch:
    /// - ⌘V / ⌥⇧⌘V paste directly into the terminal (returning `nil`).
    /// - ⌘C copies when text is selected (returning `nil`).
    /// - In Agent TUI panes (`mapsCommandToControl == true`), unclaimed ⌘ chords
    ///   (and ⌘C without selection, plus terminal-inapplicable Edit items ⌘X/⌘Z/⇧⌘Z)
    ///   are rewritten to Control on both `keyDown` and `keyUp` so SwiftTerm encodes
    ///   standard C0/xterm Control or Kitty `.ctrl` sequences.
    /// - Enabled and reserved Corral/system menu shortcuts pass through untouched.
    func interceptKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let window,
              event.window === window,
              (window.isKeyWindow || commandMenuProvider != nil),
              window.firstResponder === self,
              window.attachedSheet == nil,
              NSApp.modalWindow == nil else {
            return event
        }
        if event.type == .keyUp {
            if remappedCommandKeyCodes.remove(event.keyCode) != nil,
               let remapped = Self.remapCommandToControl(event) {
                return remapped
            }
            return event
        }
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else {
            return event
        }
        // Handle Paste directly so SwiftUI's Edit menu or sibling `.onPasteCommand`
        // modifiers never swallow or disable terminal paste.
        if Self.isPasteShortcut(event) {
            paste(self)
            return nil
        }
        // Keep ⌘C as Copy whenever text is selected; without a selection in Agent TUI,
        // ⌘C falls through below and remaps to Ctrl+C.
        if Self.isPlainCommandKey(event, key: "c", keyCode: UInt16(kVK_ANSI_C)), selectionActive {
            copy(self)
            return nil
        }
        // Only Agent TUI panes remap Command → Control; never intercept Control+Command chords.
        guard mapsCommandToControl, !event.modifierFlags.contains(.control) else {
            return event
        }
        if let menu = commandMenuProvider?() ?? NSApp.mainMenu,
           let matched = Self.matchingMenuItem(for: event, in: menu) {
            // Let enabled shortcuts run natively via AppKit's menu bar, and keep
            // temporarily disabled Corral/system shortcuts reserved (for example
            // disabled ⌘D Open in Split must not turn into EOF Ctrl+D). Only
            // terminal-inapplicable disabled Edit items (copy without selection,
            // cut, undo, redo) fall through to Control mapping.
            if matched.isEnabled || !Self.isNonReservedDisabledMenuItem(matched) {
                return event
            }
        }
        guard let remapped = Self.remapCommandToControl(event) else {
            return event
        }
        remappedCommandKeyCodes.insert(event.keyCode)
        return remapped
    }

    static func isPlainCommandKey(_ event: NSEvent, key: String, keyCode: UInt16) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == .command else { return false }
        return matchesBaseKey(event, key: key, keyCode: keyCode)
    }

    static func isPasteShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods == .command || mods == [.command, .option, .shift] else { return false }
        return matchesBaseKey(event, key: "v", keyCode: UInt16(kVK_ANSI_V))
    }

    private static func matchesBaseKey(_ event: NSEvent, key: String, keyCode: UInt16) -> Bool {
        if let raw = event.charactersIgnoringModifiers, !raw.isEmpty {
            if raw.unicodeScalars.allSatisfy(\.isASCII) {
                return raw.lowercased() == key
            }
        }
        return event.keyCode == keyCode
    }

    static func remapCommandToControl(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        var flags = event.modifierFlags
        guard flags.contains(.command), !flags.contains(.control) else { return nil }
        flags.remove(.command)
        flags.insert(.control)
        let characters = event.characters ?? ""
        let charactersIgnoringModifiers = event.charactersIgnoringModifiers ?? characters
        return NSEvent.keyEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: flags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        )
    }

    static func matchingMenuItem(for event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
        guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return nil }
        let eventMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        menu.update()
        for item in menu.items {
            if let submenu = item.submenu, let hit = matchingMenuItem(for: event, in: submenu) {
                return hit
            }
            if item.isHidden && !item.allowsKeyEquivalentWhenHidden { continue }
            guard !item.keyEquivalent.isEmpty else { continue }
            var itemMods = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
            if item.keyEquivalent != item.keyEquivalent.lowercased() {
                itemMods.insert(.shift)
            }
            guard item.keyEquivalent.lowercased() == key else { continue }
            if itemMods == eventMods {
                return item
            }
            // Non-letter shifted punctuation such as ⌘+ (Shift+=) registers with
            // keyEquivalent "+" and mask [.command] while the NSEvent carries .shift.
            let isNonLetter = item.keyEquivalent.unicodeScalars.allSatisfy { !CharacterSet.letters.contains($0) }
            if isNonLetter && itemMods.union(.shift) == eventMods {
                return item
            }
        }
        return nil
    }

    private static func isNonReservedDisabledMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        return nonReservedDisabledMenuActions.contains(action)
    }
}

