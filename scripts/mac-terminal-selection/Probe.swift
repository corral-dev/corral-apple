import AppKit
import Carbon.HIToolbox
import Metal
import SwiftTerm

/// Offscreen native events exercise selection without moving the user's pointer.
@main
struct TerminalSelectionProbe {
    @MainActor private static var windows: [NSWindow] = []

    @MainActor
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        defer { windows.forEach { $0.close() } }
        let view = makeView()
        view.resize(cols: 80, rows: 24)
        feed(view, "Select this stable reply\r\n中文回复 keeps its selection")
        select(view, start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
        for tick in 0..<30 {
            feed(view, "\u{1b}[?2026h\u{1b}[6;1H\u{1b}[2Kspinner \(tick)\r\n\u{1b}[?2026l")
            require(view.selectionActive, "selection survives an unrelated live redraw")
            require(view.getSelection() == "Select", "selected reply text remains unchanged")
        }
        extend(view, to: Position(col: 11, row: 0))
        require(view.getSelection() == "Select this", "range still extends after redraws")
        require(view.allowMouseReporting, "agent mouse reporting remains enabled")
        verifyCopy(view, expected: "Select this")
        view.allowMouseReporting = false
        view.feedFromHost(Data())
        feed(view, "\u{1b}[6;1Hstatus without newline")
        require(!view.allowMouseReporting && view.selectionActive,
                "empty and cursor-only chunks preserve selection and a disabled mouse gate")
        view.allowMouseReporting = true
        select(view, start: Position(col: 0, row: 1), end: Position(col: 8, row: 1))
        let unicode = view.getSelection()
        feed(view, "\u{1b}[6;1Hstatus\r\n")
        require(view.selectionActive && view.getSelection() == unicode, "Unicode selection survives output")
        feed(view, "\u{1b}[?1003h\u{1b}[?1006h\u{1b}[6;1Hstatus\r\n")
        require(view.selectionActive && view.getSelection() == unicode,
                "selection survives output in a mouse-aware terminal")
        feed(view, "\u{1b}[?1003l\u{1b}[?1006l\u{1b}[2;4r\u{1b}[2;1Hfirst\u{1b}[3;1Hselected\u{1b}[4;1Hlast")
        select(view, start: Position(col: 0, row: 2), end: Position(col: 8, row: 2))
        feed(view, "\u{1b}[4;1H\r\n")
        require(view.selectionActive && view.getSelection() == "selected", "scrolling moves selection with its text")
        feed(view, "\u{1b}[4;1H\r\n")
        require(!view.selectionActive, "scrolling invalidates text that left the region")
        select(view, start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
        feed(view, "\u{1b}[?1049h")
        require(!view.selectionActive, "alternate screen discards normal selection")
        feed(view, "ALT text")
        select(view, start: Position(col: 0, row: 0), end: Position(col: 3, row: 0))
        feed(view, "\u{1b}[?1049l")
        require(!view.selectionActive, "normal screen discards alternate selection")
        select(view, start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
        view.resetToInitialState()
        require(!view.selectionActive, "snapshot reset discards old selection")
        verifyPromptNavigation()
        verifyResyncViewport()
        verifyBackingStorePolicy()
        verifyCommandToControlAndPaste()
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let index = arguments.firstIndex(of: "--prompt-snapshot"), arguments.indices.contains(index + 1) {
            verifyPromptSnapshot(arguments[index + 1])
        } else if let path = arguments.first { verifyPiOutput(path) }
        print("PASS live redraws, native range extension/Copy, Unicode, mouse modes and scroll invalidation")
    }

    @MainActor
    private static func makeView() -> StreamTerminalView {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = StreamTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        // Selection/engine acceptance is independent of the GPU surface. The
        // installed-window scenario separately verifies the default renderer.
        do { try view.setUseMetal(false) } catch { preconditionFailure("renderer setup: \(error)") }
        view.changeScrollback(10_000)
        window.contentView = view
        windows.append(window)
        return view
    }

    @MainActor
    private static func mouse(_ view: StreamTerminalView, _ type: NSEvent.EventType,
                              _ position: Position, shift: Bool = false) {
        guard let window = view.window else { preconditionFailure("missing fixture window") }
        let grid = view.terminalDimensions
        let optimal = view.getOptimalFrameSize()
        let point = NSPoint(x: (CGFloat(position.col) + 0.2) * optimal.width / CGFloat(grid.cols),
                            y: view.bounds.maxY - (CGFloat(position.row) + 0.5) * optimal.height / CGFloat(grid.rows))
        guard let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
            modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        else { preconditionFailure("fixture event") }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: preconditionFailure("unexpected event")
        }
    }

    @MainActor
    private static func select(_ view: StreamTerminalView, start: Position, end: Position) {
        view.selectNone()
        mouse(view, .leftMouseDown, start)
        mouse(view, .leftMouseDragged, end)
        mouse(view, .leftMouseUp, end)
    }

    @MainActor
    private static func extend(_ view: StreamTerminalView, to end: Position) {
        mouse(view, .leftMouseDown, end, shift: true)
        mouse(view, .leftMouseUp, end, shift: true)
    }

    @MainActor
    private static func verifyPromptNavigation() {
        let view = makeView()
        view.resize(cols: 40, rows: 12)
        let chinese = "USER_15 中文提问需要跨行匹配以及保留正确定位，这是目标文字"
        for index in 0..<120 { feed(view, (index == 15 ? chinese : "synthetic row \(index)") + "\r\n") }
        let bottom = view.scrollPosition
        require(view.revealPrompt(chinese), "CJK wrap preserves final wide glyph")
        require(view.scrollPosition < bottom, "prompt reveals actual retained history")
        view.resize(cols: 24, rows: 12)
        require(view.revealPrompt(chinese), "prompt re-resolves after resize")
        feed(view, "duplicate query\r\nduplicate query\r\n")
        let previous = view.scrollPosition
        require(!view.revealPrompt("duplicate query"), "ambiguous text refuses ordinal guessing")
        require(view.scrollPosition == previous, "ambiguity leaves viewport unchanged")
        for index in 0..<50 { feed(view, "middle \(index)\r\n") }
        feed(view, "duplicate query\r\n")
        for index in 0..<30 { feed(view, "tail \(index)\r\n") }
        require(view.revealPrompt("duplicate query", occurrence: 0, total: 3), "first duplicate is located")
        let first = view.scrollPosition
        require(view.revealPrompt("duplicate query", occurrence: 2, total: 3), "last duplicate is located")
        require(view.scrollPosition > first, "duplicate identity chooses different buffer row")
        let selected = view.scrollPosition
        require(!view.revealPrompt("duplicate query", occurrence: 2, total: 4), "partial history refuses guessing")
        require(view.scrollPosition == selected, "incomplete evidence leaves viewport unchanged")
        feed(view, "\u{1b}[?1049h\u{1b}[2J\u{1b}[HCURRENT_ALT_PROMPT")
        require(view.revealPrompt("CURRENT_ALT_PROMPT"), "active alternate text available")
        feed(view, "\u{1b}[5;1HLOWER_ALT_PROMPT")
        require(!view.revealPrompt("LOWER_ALT_PROMPT"), "lower unscrollable alternate row is not top-edge success")
        require(!view.revealPrompt(chinese), "normal history cannot leak through alternate screen")
        feed(view, "\u{1b}[2J\u{1b}[Hnew screen")
        require(!view.revealPrompt("CURRENT_ALT_PROMPT"), "overwritten text unavailable")
        print("PASS prompt CJK wrap, resize, duplicate identity, partial history and alternate overwrite")
    }

    @MainActor
    private static func verifyResyncViewport() {
        let view = makeView()
        view.resize(cols: 80, rows: 24)
        let recent = (500..<2000).map { "retained row \($0)" }.joined(separator: "\r\n")
        view.feedFromHost(Data(recent.utf8))
        view.scrollTo(row: 100)
        let top = view.visibleRowsText(0..<1).first
        view.preservingViewportDuringSnapshot {
            view.resetToInitialState()
            view.feedFromHost(Data((0..<2000).map { "retained row \($0)" }.joined(separator: "\r\n").utf8))
        }
        require(view.visibleRowsText(0..<1).first == top, "resync preserves another reader's visible row")
        view.scroll(toPosition: 0)
        view.preservingViewportDuringSnapshot {
            view.resetToInitialState()
            view.feedFromHost(Data((0..<2000).map { "retained row \($0)" }.joined(separator: "\r\n").utf8))
        }
        require(view.terminalStateSnapshot().viewportRow == 0, "top-edge reader survives resync")
        view.scroll(toPosition: 1)
        view.preservingViewportDuringSnapshot { view.resetToInitialState(); view.feedFromHost(Data(recent.utf8)) }
        require(view.scrollPosition == 1, "live viewer remains live after resync")
        view.scrollUp(lines: 5)
        view.preservingViewportDuringSnapshot {
            view.resize(cols: 90, rows: 30)
            view.resetToInitialState()
            view.feedFromHost(Data((0..<2000).map { "retained row \($0)" }.joined(separator: "\r\n").utf8))
        }
        require(view.scrollPosition == 1, "resized resync returns a reader to live output, not the top")
        view.scrollUp(lines: 5)
        view.preservingViewportDuringSnapshot(hostGridChanged: true) {
            view.resetToInitialState()
            view.feedFromHost(Data((0..<1200).map { "retained row \($0)" }.joined(separator: "\r\n").utf8))
        }
        require(view.scrollPosition == 1, "a host grid change already applied to the emulator still returns to live")
        print("PASS resync viewport retention and live edge")
        verifyHistoryErase()
    }

    /// Pi's full redraw (`tui-main-screen.js` fullRender) erases scrollback and
    /// rewrites the whole transcript; a reader must not be left on its first line.
    @MainActor
    private static func verifyHistoryErase() {
        func transcript(_ count: Int, _ tag: String) -> String {
            (0..<count).map { "\(tag) row \($0)" }.joined(separator: "\r\n")
        }
        let redraw = "\u{1b}[?2026h\u{1b}[2J\u{1b}[H\u{1b}[3J" + transcript(3000, "new") + "\u{1b}[?2026l"
        for (label, chunks) in [("one chunk", [redraw]),
                                ("split after ED 3", [String(redraw.prefix(40)), String(redraw.dropFirst(40))])] {
            let view = makeView()
            view.resize(cols: 80, rows: 24)
            feed(view, transcript(3000, "old"))
            view.scrollUp(lines: 5)
            chunks.forEach { feed(view, $0) }
            require(view.scrollPosition == 1 && view.visibleRowsText(23..<24).first == "new row 2999",
                    "reader returns to live output after a full redraw (\(label))")
        }
        let live = makeView()
        live.resize(cols: 80, rows: 24)
        feed(live, transcript(12_000, "old"))
        feed(live, redraw)
        require(live.scrollPosition == 1, "live viewer stays live through a full redraw")
        let reader = makeView()
        reader.resize(cols: 80, rows: 24)
        feed(reader, transcript(12_000, "old"))
        reader.scrollUp(lines: 200)
        let top = reader.visibleRowsText(0..<1).first
        feed(reader, "\r\n" + transcript(500, "more"))
        require(reader.scrollPosition < 1 && reader.visibleRowsText(0..<1).first == top,
                "ordinary output keeps a reader's text in place at full scrollback")
        print("PASS history erase returns readers to live output")
    }

    @MainActor
    private static func verifyBackingStorePolicy() {
        let detached = StreamTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        require(detached.wantsUpdateLayer, "detached terminal skips AppKit backing store")
        detached.releaseBackingStoreIfIdle()
        require(detached.layer?.contents == nil, "detached terminal has no backing contents")

        let view = makeView()
        require(!view.isUsingMetalRenderer && !view.isHiddenOrHasHiddenAncestor, "fixture starts visible CG")
        require(!view.wantsUpdateLayer, "visible CoreGraphics fallback keeps draw(_:) path")
        view.displayIfNeeded()
        view.isHidden = true
        require(view.wantsUpdateLayer, "hidden terminal switches to wantsUpdateLayer")
        view.releaseBackingStoreIfIdle()
        require(view.layer?.contents == nil, "hidden terminal drops layer backing contents")
        view.isHidden = false
        require(!view.wantsUpdateLayer, "re-shown CG terminal restores draw(_:) path")

        if MTLCreateSystemDefaultDevice() != nil, (try? view.setUseMetal(true)) != nil {
            require(view.isUsingMetalRenderer && view.wantsUpdateLayer, "Metal terminal opts into wantsUpdateLayer")
            view.releaseBackingStoreIfIdle()
            require(view.layer?.contents == nil, "Metal terminal drops redundant AppKit layer contents")
            try? view.setUseMetal(false)
            require(!view.wantsUpdateLayer, "reverting to visible CG disables wantsUpdateLayer")
        }
        print("PASS StreamTerminalView wantsUpdateLayer and idle backing-store release")
    }

    @MainActor
    private static func verifyPromptSnapshot(_ path: String) {
        struct Fixture: Decodable { let cols: Int; let rows: Int; let data: String; let query: String; let expectedReveal: Bool? }
        do {
            let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let view = makeView()
            view.resize(cols: fixture.cols, rows: fixture.rows)
            guard let data = Data(base64Encoded: fixture.data) else { preconditionFailure("invalid snapshot") }
            view.feedFromHost(data)
            let bottom = view.scrollPosition
            let found = view.revealPrompt(fixture.query)
            if fixture.expectedReveal == false {
                require(!found, "baseline physical-line snapshot reproduces lost-wrap miss")
                print("PASS old physical-row snapshot baseline")
                return
            }
            require(found, "real tmux snapshot preserves CJK query beyond 500 rows")
            require(view.scrollPosition < bottom, "real snapshot moves native viewport")
            require(view.visibleRowsText(0..<1).first?.contains("native prompt margin prefix") == true,
                    "selected real prompt lands at top edge")
            print("PASS actual host capture, wrapping, retention and top-edge arrival")
        } catch { preconditionFailure("snapshot fixture: \(error)") }
    }

    @MainActor
    private static func verifyPiOutput(_ path: String) {
        do {
            let chunks = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let view = makeView()
            view.resize(cols: 80, rows: 24)
            let marker = "Corral stable selection reply"
            var selected = false
            var checked = 0
            for (index, encoded) in chunks.enumerated() {
                guard let bytes = Data(base64Encoded: encoded) else { preconditionFailure("invalid capture") }
                view.feedFromHost(bytes)
                if selected {
                    require(view.selectionActive && view.getSelection() == marker, "real Pi redraw retains selected text")
                    checked += 1
                } else if index >= chunks.count / 2 {
                    for (row, line) in view.visibleRowsText(0..<view.terminalDimensions.rows).enumerated() {
                        guard let range = line.range(of: marker) else { continue }
                        let col = line.distance(from: line.startIndex, to: range.lowerBound)
                        select(view, start: Position(col: col, row: row), end: Position(col: col + marker.count, row: row))
                        selected = true
                        break
                    }
                }
            }
            require(checked >= 10, "Pi fixture contains enough subsequent redraws")
            verifyCopy(view, expected: marker)
            print("PASS actual Pi output: \(checked) subsequent chunks retain native selection/Copy")
        } catch { preconditionFailure("Pi capture: \(error)") }
    }

    @MainActor
    private static func verifyCopy(_ view: StreamTerminalView, expected: String) {
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            let snapshot = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { snapshot.setData(data, forType: type) } }
            return snapshot
        }
        defer { pasteboard.clearContents(); if !saved.isEmpty { pasteboard.writeObjects(saved) } }
        view.copy(view)
        require(pasteboard.string(forType: .string) == expected, "native Copy returns selected text")
    }

    @MainActor private static func feed(_ view: StreamTerminalView, _ text: String) {
        view.feedFromHost(Data(text.utf8))
    }

    @MainActor
    private final class CapturingDelegate: NSObject, TerminalViewDelegate {
        var sent: [[UInt8]] = []
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(Array(data)) }
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
    }

    @MainActor
    private final class MenuTarget: NSObject, NSMenuItemValidation {
        var fired: [String] = []
        @objc func toggleView(_ sender: Any?) { fired.append("toggleView") }
        @objc func search(_ sender: Any?) { fired.append("search") }
        @objc func disabledSplit(_ sender: Any?) { fired.append("disabledSplit") }
        @objc func disabledZoomIn(_ sender: Any?) { fired.append("disabledZoomIn") }
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            menuItem.action != #selector(disabledSplit(_:))
                && menuItem.action != #selector(disabledZoomIn(_:))
        }
    }

    @MainActor
    private static func keyEvent(
        _ type: NSEvent.EventType = .keyDown,
        window: NSWindow,
        chars: String,
        ignoring: String? = nil,
        mods: NSEvent.ModifierFlags,
        keyCode: UInt16
    ) -> NSEvent {
        guard let event = NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: mods,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: ignoring ?? chars,
            isARepeat: false,
            keyCode: keyCode
        ) else { preconditionFailure("failed creating key event") }
        return event
    }

    @MainActor
    private static func verifyCommandToControlAndPaste() {
        let view = makeView()
        view.resize(cols: 80, rows: 24)
        feed(view, "Select this agent output")
        guard let window = view.window else { preconditionFailure("missing window") }
        require(window.makeFirstResponder(view), "terminal accepts first responder")

        let delegate = CapturingDelegate()
        view.terminalDelegate = delegate
        let target = MenuTarget()
        let mainMenu = NSMenu()
        let editTop = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.autoenablesItems = true
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let search = NSMenuItem(title: "Search", action: #selector(MenuTarget.search(_:)), keyEquivalent: "f")
        search.target = target
        editMenu.addItem(search)
        editTop.submenu = editMenu
        mainMenu.addItem(editTop)

        let sessionTop = NSMenuItem(title: "Session", action: nil, keyEquivalent: "")
        let sessionMenu = NSMenu(title: "Session")
        sessionMenu.autoenablesItems = true
        let toggle = NSMenuItem(title: "Switch View", action: #selector(MenuTarget.toggleView(_:)), keyEquivalent: "e")
        toggle.target = target
        sessionMenu.addItem(toggle)
        let split = NSMenuItem(title: "Open in Split", action: #selector(MenuTarget.disabledSplit(_:)), keyEquivalent: "d")
        split.target = target
        sessionMenu.addItem(split)
        let zoomIn = NSMenuItem(title: "Zoom In", action: #selector(MenuTarget.disabledZoomIn(_:)), keyEquivalent: "+")
        zoomIn.target = target
        zoomIn.keyEquivalentModifierMask = .command
        sessionMenu.addItem(zoomIn)
        sessionTop.submenu = sessionMenu
        mainMenu.addItem(sessionTop)

        view.commandMenuProvider = { mainMenu }
        view.mapsCommandToControl = true

        var pasted: [String] = []
        view.onPaste = { pasted.append($0) }

        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            let snapshot = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { snapshot.setData(data, forType: type) } }
            return snapshot
        }
        defer { pasteboard.clearContents(); if !saved.isEmpty { pasteboard.writeObjects(saved) } }

        @MainActor
        func dispatchKey(_ event: NSEvent) -> Bool {
            guard let delivered = view.interceptKeyEvent(event) else { return true }
            if delivered === event {
                if mainMenu.performKeyEquivalent(with: delivered) { return true }
                return false
            }
            if delivered.type == .keyDown {
                view.keyDown(with: delivered)
            } else if delivered.type == .keyUp {
                view.keyUp(with: delivered)
            }
            return true
        }

        // 1. Direct ⌘V and ⌥⇧⌘V paste in Agent TUI.
        pasteboard.clearContents()
        pasteboard.setString("pasted-agent-text", forType: .string)
        require(dispatchKey(keyEvent(window: window, chars: "v", mods: .command, keyCode: UInt16(kVK_ANSI_V))),
                "⌘V is handled directly by StreamTerminalView")
        require(pasted == ["pasted-agent-text"] && delegate.sent.isEmpty,
                "⌘V triggers onPaste without sending Ctrl+V")
        require(dispatchKey(keyEvent(window: window, chars: "v", mods: [.command, .option, .shift], keyCode: UInt16(kVK_ANSI_V))),
                "⌥⇧⌘V is handled directly by StreamTerminalView")
        require(pasted == ["pasted-agent-text", "pasted-agent-text"] && delegate.sent.isEmpty,
                "⌥⇧⌘V triggers onPaste")

        // 2. ⌘C copies when text is selected, and maps to Ctrl+C (0x03) when nothing is selected.
        select(view, start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
        require(view.selectionActive, "selection active before ⌘C copy")
        require(dispatchKey(keyEvent(window: window, chars: "c", mods: .command, keyCode: UInt16(kVK_ANSI_C))),
                "⌘C handled when selection active")
        require(pasteboard.string(forType: .string) == "Select" && delegate.sent.isEmpty,
                "⌘C copies selection without sending Ctrl+C")

        view.selectNone()
        require(!view.selectionActive, "selection cleared")
        require(dispatchKey(keyEvent(window: window, chars: "c", mods: .command, keyCode: UInt16(kVK_ANSI_C))),
                "⌘C without selection handled in Agent TUI")
        require(delegate.sent == [[0x03]], "⌘C without selection sends Ctrl+C (0x03)")
        delegate.sent.removeAll()

        // 3. Unclaimed ⌘ chords & disabled Edit items remap to Control in legacy mode.
        require(dispatchKey(keyEvent(window: window, chars: "o", mods: .command, keyCode: UInt16(kVK_ANSI_O))),
                "⌘O remapped in Agent TUI")
        require(delegate.sent == [[0x0f]], "⌘O sends Ctrl+O (0x0f)")
        delegate.sent.removeAll()

        require(dispatchKey(keyEvent(window: window, chars: "x", mods: .command, keyCode: UInt16(kVK_ANSI_X))),
                "⌘X (disabled Cut) remapped in Agent TUI")
        require(delegate.sent == [[0x18]], "⌘X sends Ctrl+X (0x18)")
        delegate.sent.removeAll()

        require(dispatchKey(keyEvent(window: window, chars: "z", mods: .command, keyCode: UInt16(kVK_ANSI_Z))),
                "⌘Z (disabled Undo) remapped in Agent TUI")
        require(delegate.sent == [[0x1a]], "⌘Z sends Ctrl+Z (0x1a)")
        delegate.sent.removeAll()

        // 4. Enabled Corral shortcuts stay with the menu; disabled Corral shortcuts stay reserved.
        require(dispatchKey(keyEvent(window: window, chars: "e", mods: .command, keyCode: UInt16(kVK_ANSI_E))),
                "⌘E stays with Session menu")
        require(dispatchKey(keyEvent(window: window, chars: "f", mods: .command, keyCode: UInt16(kVK_ANSI_F))),
                "⌘F stays with Edit menu")
        require(target.fired == ["toggleView", "search"] && delegate.sent.isEmpty,
                "enabled Corral shortcuts fire menu actions instead of Ctrl bytes")

        let disabledD = keyEvent(window: window, chars: "d", mods: .command, keyCode: UInt16(kVK_ANSI_D))
        require(view.interceptKeyEvent(disabledD) === disabledD,
                "disabled ⌘D Open in Split passes through untouched instead of remapping to Ctrl+D")
        let disabledPlus = keyEvent(window: window, chars: "+", mods: [.command, .shift], keyCode: UInt16(kVK_ANSI_Equal))
        require(view.interceptKeyEvent(disabledPlus) === disabledPlus,
                "disabled ⌘+ Zoom In passes through untouched")
        let sysChord = keyEvent(window: window, chars: "s", mods: [.command, .control], keyCode: UInt16(kVK_ANSI_S))
        require(view.interceptKeyEvent(sysChord) === sysChord,
                "⌃⌘S system chord is never remapped")
        require(delegate.sent.isEmpty && !target.fired.contains("disabledSplit") && !target.fired.contains("disabledZoomIn"),
                "reserved/system shortcuts send no bytes and fire no disabled actions")

        // 5. Kitty keyboard protocol (disambiguate + report events): ⌘O and ⌘C send Ctrl (mod 5), not Super (mod 9).
        feed(view, "\u{1b}[>3u")
        require(dispatchKey(keyEvent(window: window, chars: "o", mods: .command, keyCode: UInt16(kVK_ANSI_O))),
                "⌘O handled in Kitty mode")
        _ = dispatchKey(keyEvent(.keyUp, window: window, chars: "o", mods: .command, keyCode: UInt16(kVK_ANSI_O)))
        let kittyO = delegate.sent.map { String(decoding: $0, as: UTF8.self) }
        require(kittyO == ["\u{1b}[111;5u", "\u{1b}[111;5:3u"],
                "Kitty ⌘O press+release encode Ctrl (5), got \(kittyO)")
        delegate.sent.removeAll()

        require(dispatchKey(keyEvent(window: window, chars: "c", mods: .command, keyCode: UInt16(kVK_ANSI_C))),
                "⌘C handled in Kitty mode")
        let kittyC = delegate.sent.map { String(decoding: $0, as: UTF8.self) }
        require(kittyC == ["\u{1b}[99;5u"], "Kitty ⌘C encodes Ctrl+C (5), got \(kittyC)")
        delegate.sent.removeAll()

        require(dispatchKey(keyEvent(window: window, chars: "F", mods: [.command, .shift], keyCode: UInt16(kVK_ANSI_F))),
                "⇧⌘F handled in Kitty mode")
        let kittyShiftF = delegate.sent.map { String(decoding: $0, as: UTF8.self) }
        require(kittyShiftF.count == 1 && kittyShiftF[0].contains(";6u"),
                "Kitty ⇧⌘F encodes Ctrl+Shift (6), got \(kittyShiftF)")
        delegate.sent.removeAll()
        feed(view, "\u{1b}[<u")

        // 6. Project Shell (mapsCommandToControl = false): ⌘V still pastes, ⌘O / ⌘C(no sel) are NOT remapped.
        view.mapsCommandToControl = false
        pasted.removeAll()
        pasteboard.clearContents()
        pasteboard.setString("shell-paste", forType: .string)
        require(dispatchKey(keyEvent(window: window, chars: "v", mods: .command, keyCode: UInt16(kVK_ANSI_V))),
                "⌘V still pastes directly in Project Shell")
        require(pasted == ["shell-paste"], "Project Shell ⌘V invokes onPaste")
        let shellO = keyEvent(window: window, chars: "o", mods: .command, keyCode: UInt16(kVK_ANSI_O))
        let shellC = keyEvent(window: window, chars: "c", mods: .command, keyCode: UInt16(kVK_ANSI_C))
        require(view.interceptKeyEvent(shellO) === shellO,
                "Project Shell does not remap ⌘O")
        require(view.interceptKeyEvent(shellC) === shellC,
                "Project Shell does not remap ⌘C without selection")
        require(delegate.sent.isEmpty, "Project Shell sends no remapped Ctrl bytes")

        print("PASS Agent TUI Command->Control mapping (legacy + Kitty), reserved shortcuts, Project Shell isolation, and direct Cmd+V paste")
    }
    private static func require(_ condition: Bool, _ message: String) { precondition(condition, message) }
}
