import AppKit

@main
struct TextSelectionProbe {
    @MainActor static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    @MainActor static func require<T>(_ value: T?, _ message: String) -> T {
        guard let value else { fatalError(message) }
        return value
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let owner = NSObject()
        let document = MacConversationTextDocument()
        var style = MacConversationTextDocument.Style(
            font: .systemFont(ofSize: 14), foreground: .labelColor, userForeground: .labelColor
        )
        var sources: [MacConversationTextDocument.Source] = [
            .init(id: 1, text: "First 中文🙂\nSecond paragraph", isUser: false),
            .init(id: 3, text: "let answer = 42\nprint(answer)", isUser: false),
            .init(id: 4, text: "Last reply", isUser: true),
        ]
        var renderCount = 0
        func update() {
            document.update(identity: ObjectIdentifier(owner), sources: sources, style: style) { source in
                renderCount += 1
                return NSAttributedString(string: source.text, attributes: [
                    .font: source.id == 3 ? NSFont.monospacedSystemFont(ofSize: style.font.pointSize, weight: .regular) : style.font,
                ])
            }
        }
        update()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        window.contentView = root
        var views: [MacDirectMessageTextView] = []
        for (index, source) in sources.enumerated() {
            let view = require(document.textView(for: source.id) as? MacDirectMessageTextView, "missing message view")
            view.frame = NSRect(x: 20, y: index * 170, width: 540, height: 150)
            view.isEditable = false
            view.isSelectable = true
            view.textContainerInset = .zero
            view.isVerticallyResizable = true
            view.isHorizontallyResizable = false
            view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            view.autoresizingMask = [.width]
            root.addSubview(view)
            views.append(view)
        }
        check(window.makeFirstResponder(views[0]), "could not focus native message")
        for source in sources {
            let container = require(document.container(for: source.id), "missing message container")
            let layout = require(document.layout(for: source.id), "missing message layout")
            layout.ensureLayout(for: container)
            let drawn = layout.characterRange(
                forGlyphRange: layout.glyphRange(for: container), actualGlyphRange: nil
            )
            let expected = require(document.range(for: source.id), "missing message range")
            check(drawn.location == 0 && drawn.length == expected.length,
                  "message \(source.id) spilled: drawn \(drawn), expected \(expected)")
        }

        // Cross-block selection spanning block 1 (index 6..) through block 3 (..18).
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func copied(_ view: MacDirectMessageTextView) -> String? {
            pasteboard.declareTypes([.string], owner: nil)
            check(view.writeSelection(to: pasteboard, types: [.rtf, .string]),
                  "native Copy failed (hasSel=\(document.hasSelection), multi=\(document.hasMultiBlockSelection), local=\(view.selectedRange()))")
            return pasteboard.string(forType: .string)
        }
        document.selectAll(from: views[0])
        check(document.hasMultiBlockSelection, "selectAll did not select across multiple blocks")
        // Narrow to partial cross-block selection: block 1 from 6 to end, block 3 from 0 to 18.
        let p0 = document.position(at: views[0].convert(NSPoint(x: 50, y: 10), to: nil), in: window,
                                   anchor: MacConversationTextDocument.Position(id: 1, offset: 6))
        _ = p0
        let expectedFirst = (require(document.storage(for: 1), "missing s1").string as NSString).substring(from: 6)
        let expectedLast = (require(document.storage(for: 3), "missing s3").string as NSString).substring(to: 18)
        let expectedCopy = expectedFirst + "\n\n" + expectedLast
        // Drive single-view selection reset, then set multi-block selection via mouse drag simulation.
        views[0].setSelectedRange(NSRange(location: 6, length: require(document.storage(for: 1), "s1").length - 6))
        // Directly set cross-block selection by calling singleViewDidChangeSelection? No, test real drag or document API:
        // Simulate a drag from views[0] (offset 6) to views[1] (offset 18).
        let layout0 = require(document.layout(for: 1), "l0"), c0 = require(document.container(for: 1), "c0")
        let layout1 = require(document.layout(for: 3), "l1"), c1 = require(document.container(for: 3), "c1")
        layout0.ensureLayout(for: c0); layout1.ensureLayout(for: c1)
        let g0 = layout0.glyphIndexForCharacter(at: 6)
        let r0 = layout0.boundingRect(forGlyphRange: NSRange(location: g0, length: 1), in: c0)
        let startWin = views[0].convert(NSPoint(x: r0.minX + 0.1, y: r0.midY), to: nil)
        let g1 = layout1.glyphIndexForCharacter(at: 18)
        let r1 = layout1.boundingRect(forGlyphRange: NSRange(location: g1, length: 1), in: c1)
        let endWin = views[1].convert(NSPoint(x: r1.minX + 0.1, y: r1.midY), to: nil)
        func mouseEvent(_ type: NSEvent.EventType, _ pt: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        NSApp.postEvent(mouseEvent(.leftMouseDragged, endWin), atStart: false)
        NSApp.postEvent(mouseEvent(.leftMouseUp, endWin), atStart: false)
        views[0].mouseDown(with: mouseEvent(.leftMouseDown, startWin))
        check(document.hasMultiBlockSelection, "drag did not create multi-block selection")
        check(copied(views[0]) == expectedCopy && copied(views[1]) == expectedCopy,
              "Copy lost Unicode or a message boundary: got \((copied(views[0]) ?? "nil").debugDescription) expected \(expectedCopy.debugDescription)")
        check(pasteboard.data(forType: .rtf) != nil, "rich-text copying was lost")

        let before = renderCount
        update()
        check(renderCount == before, "unchanged messages were rerendered")
        sources.insert(.init(id: 0, text: "Earlier history", isUser: false), at: 0)
        update()
        check(renderCount == before + 1, "prepending history rerendered unchanged messages")
        check(copied(views[0]) == expectedCopy, "prepending history changed selected content")
        check(window.firstResponder === views[0], "history update stole keyboard focus")
        for source in sources {
            let layout = require(document.layout(for: source.id), "missing layout")
            let container = require(document.container(for: source.id), "missing container")
            layout.ensureLayout(for: container)
        }
        sources[3] = .init(id: 4, text: "Last reply is still streaming…", isUser: true)
        update()
        check(copied(views[0]) == expectedCopy, "later streaming text cleared selection")
        sources[0] = .init(id: 0, text: "Earlier history grew before the selection", isUser: false)
        update()
        check(copied(views[0]) == expectedCopy, "earlier text growth moved message-relative selection")

        for percentage in [80, 150, 100] {
            style = .init(font: .systemFont(ofSize: 14 * CGFloat(percentage) / 100),
                          foreground: .labelColor, userForeground: .labelColor)
            update()
            check(copied(views[0]) == expectedCopy, "zoom cleared or moved cross-block selection")
            check(window.firstResponder === views[0], "zoom stole selection keyboard focus")
        }

        let other = MacConversationTextDocument()
        other.update(identity: ObjectIdentifier(NSObject()), sources: [.init(id: 1, text: "Other pane", isUser: false)], style: style) {
            NSAttributedString(string: $0.text, attributes: [.font: style.font])
        }
        let otherView = require(other.textView(for: 1) as? MacDirectMessageTextView, "missing other view")
        check(otherView.layoutManager !== views[0].layoutManager, "panes share a text network")
        otherView.setSelectedRange(NSRange(location: 0, length: 5))
        check(copied(views[0]) == expectedCopy, "another pane changed this selection")

        // Native text tables have their own paragraph geometry and remain isolated.
        let tableDocument = MacConversationTextDocument()
        let table = NSTextTable()
        table.numberOfColumns = 1
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = [NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1,
                                                startingColumn: 0, columnSpan: 1)]
        tableDocument.update(identity: ObjectIdentifier(owner), sources: [
            .init(id: 10, text: "Cell\n", isUser: false), .init(id: 11, text: "After table", isUser: false),
        ], style: style) { source in
            NSAttributedString(string: source.text, attributes: source.id == 10
                               ? [.font: style.font, .paragraphStyle: paragraph] : [.font: style.font])
        }
        for id in [10, 11] {
            let container = require(tableDocument.container(for: id), "missing table container")
            let layout = require(tableDocument.layout(for: id), "missing table layout")
            layout.ensureLayout(for: container)
            let range = layout.characterRange(
                forGlyphRange: layout.glyphRange(for: container), actualGlyphRange: nil
            )
            let expected = require(tableDocument.range(for: id), "missing table range")
            check(range.location == 0 && range.length == expected.length, "table broke message boundaries")
        }
        // Exercise actual deallocation; retaining retired views masks native
        // selection/input-context lifetime defects. Keep another row alive.
        let recycled = MacConversationTextDocument()
        let recycledOwner = NSObject()
        func recycleUpdate(_ index: Int) {
            let nextStyle = MacConversationTextDocument.Style(
                font: .systemFont(ofSize: index.isMultiple(of: 2) ? 11.2 : 21),
                foreground: .labelColor, userForeground: .labelColor)
            recycled.update(identity: ObjectIdentifier(recycledOwner), sources: [
                .init(id: 1, text: "Recycled 中文 row \(index)", isUser: false),
                .init(id: 2, text: "Visible sibling", isUser: false)
            ], style: nextStyle) {
                NSAttributedString(string: $0.text, attributes: [.font: nextStyle.font])
            }
        }
        recycleUpdate(0)
        let sibling = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100),
                                 textContainer: recycled.container(for: 2))
        root.addSubview(sibling)
        for index in 0..<120 {
            weak var retired: NSTextView?
            autoreleasepool {
                let container = require(recycled.container(for: 1), "missing recycled container")
                let layout = require(recycled.layout(for: 1), "missing recycled layout")
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
                let view = MacDirectMessageTextView(frame: scroll.bounds, textContainer: container)
                view.document = recycled
                view.messageID = 1
                retired = view
                scroll.documentView = view
                root.addSubview(scroll)
                view.setSelectedRange(NSRange(location: 0, length: 3))
                layout.ensureLayout(for: container)
                check(window.makeFirstResponder(view), "could not focus recycled row")
                MacConversationTextDocument.retireTextView(view)
                check(window.firstResponder === sibling, "retired row kept keyboard focus")
                scroll.removeFromSuperview()
            }
            let retireDeadline = Date().addingTimeInterval(2)
            while retired != nil && Date() < retireDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            check(retired == nil, "retired row was retained")
            recycleUpdate(index + 1)
            sibling.setSelectedRange(NSRange(location: 0, length: 3))
        }
        // Product rows reuse a single native view per loaded block, and the
        // document owns only the currently loaded cohort (no global cache).
        let stable = require(recycled.textView(for: 1), "missing stable native row")
        check(stable === recycled.textView(for: 1), "native row was recreated")
        stable.setSelectedRange(NSRange(location: 0, length: 3))
        for index in 122..<242 {
            autoreleasepool {
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
                scroll.documentView = recycled.textView(for: 1)
                root.addSubview(scroll)
                recycleUpdate(index)
                check(stable === recycled.textView(for: 1), "zoom replaced the native view")
                check(stable.selectedRange().length == 3, "row reuse cleared selection")
                scroll.removeFromSuperview()
            }
        }
        // Single-authority sizing matches the drawing container at every width and indent.
        for indent in [0.0, 18, 40] {
            for width in [220.0, 400, 760] {
                let paragraph = NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent = indent
                paragraph.headIndent = indent
                paragraph.lineSpacing = 4
                let measuredText = NSAttributedString(
                    string: String(repeating: "Some 中文 words with wrapping. ", count: 12),
                    attributes: [.font: style.font, .paragraphStyle: paragraph])
                let measuredDoc = MacConversationTextDocument()
                measuredDoc.update(identity: ObjectIdentifier(owner), sources: [
                    .init(id: 1, text: measuredText.string, isUser: false),
                    .init(id: 2, text: "Following", isUser: false)
                ], style: style) { $0.id == 1 ? measuredText : NSAttributedString(string: $0.text, attributes: [.font: style.font]) }
                let size = require(measuredDoc.size(for: 1, proposalWidth: width, font: style.font), "missing measured size")
                let measuredContainer = require(measuredDoc.container(for: 1), "missing measured container")
                let measuredLayout = require(measuredDoc.layout(for: 1), "missing measured layout")
                measuredLayout.ensureLayout(for: measuredContainer)
                let drawn = measuredLayout.usedRect(for: measuredContainer)
                check(drawn.maxY <= size.height + 0.5 && abs(drawn.maxY - size.height) < 1,
                      "Single-authority height mismatch: \(size) vs \(drawn), indent \(indent)")
            }
        }

        let tallText = NSAttributedString(string: String(repeating: "Long line\n", count: 8000),
                                          attributes: [.font: style.font])
        let tallEngine = MacSingleTextEngine()
        tallEngine.setText(tallText, font: style.font)
        let tallSize = tallEngine.size(forProposalWidth: 240, font: style.font)
        check(tallSize.height > 100_000,
              "Measurement canvas truncated a long message")

        // Replacing a representable must leave the retired mount powerless:
        // delayed layout/teardown cannot move or remove its replacement's text.
        let oldMount = MacMessageTextMount(frame: NSRect(x: 0, y: 0, width: 500, height: 180))
        let newMount = MacMessageTextMount(frame: NSRect(x: 0, y: 200, width: 300, height: 220))
        root.addSubview(oldMount)
        root.addSubview(newMount)
        oldMount.attach(stable)
        oldMount.layoutSubtreeIfNeeded()
        check(stable.frame.size == oldMount.bounds.size, "initial text mount failed layout")
        let selected = stable.selectedRange()
        newMount.attach(stable)
        newMount.layoutSubtreeIfNeeded()
        let replacementFrame = stable.frame
        oldMount.frame.size = NSSize(width: 90, height: 20)
        oldMount.needsLayout = true
        oldMount.layoutSubtreeIfNeeded()
        oldMount.releaseTextView()
        check(oldMount.textView == nil, "retired mount still owns replacement text")
        check(stable.superview === newMount && stable.frame == replacementFrame,
              "stale mount changed replacement text geometry or attachment")
        check(stable.selectedRange() == selected, "reattachment cleared native selection")
        newMount.frame.size = .zero
        newMount.needsLayout = true
        newMount.layoutSubtreeIfNeeded()
        check(stable.frame == replacementFrame, "zero-sized placement collapsed text layout")
        newMount.frame.size = NSSize(width: 450, height: 260)
        newMount.needsLayout = true
        newMount.layoutSubtreeIfNeeded()
        check(stable.frame.size == newMount.bounds.size, "current mount did not reflow")
        newMount.releaseTextView()
        check(stable.superview == nil, "active mount did not retire its text")
        oldMount.removeFromSuperview()
        newMount.removeFromSuperview()

        weak var pruned: NSTextView?
        let bounded = MacConversationTextDocument()
        autoreleasepool {
            bounded.update(identity: ObjectIdentifier(owner), sources: [.init(id: 1, text: "Removed", isUser: false)], style: style) {
                NSAttributedString(string: $0.text, attributes: [.font: style.font])
            }
            pruned = bounded.textView(for: 1)
            bounded.update(identity: ObjectIdentifier(owner), sources: [.init(id: 2, text: "Replacement", isUser: false)], style: style) {
                NSAttributedString(string: $0.text, attributes: [.font: style.font])
            }
            check(bounded.textView(for: 1) == nil, "removed block remains cached")
            _ = bounded.textView(for: 2)
        }
        let pruneDeadline = Date().addingTimeInterval(2)
        while pruned != nil && Date() < pruneDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        check(pruned == nil && bounded.textView(for: 1) == nil, "removed block's native view leaked")

        weak var detachedView: NSTextView?
        let detachedDoc = MacConversationTextDocument()
        let keepMount = MacMessageTextMount(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        var hostWindow: NSWindow? = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        hostWindow?.isReleasedWhenClosed = false
        hostWindow?.contentView = keepMount
        var mountedView: MacDirectMessageTextView?
        autoreleasepool {
            detachedDoc.update(
                identity: ObjectIdentifier(owner),
                sources: [
                    .init(id: 1, text: "Detached paragraph alpha", isUser: false),
                    .init(id: 2, text: "Mounted paragraph beta", isUser: false),
                ],
                style: style
            ) {
                NSAttributedString(string: $0.text, attributes: [.font: style.font])
            }
            detachedView = detachedDoc.textView(for: 1)
            guard let mounted = detachedDoc.textView(for: 2) as? MacDirectMessageTextView else {
                preconditionFailure("expected MacDirectMessageTextView for block 2")
            }
            mountedView = mounted
            keepMount.attach(mounted)
            detachedDoc.selectAll(from: mounted)
            check(detachedDoc.hasSelection && detachedDoc.selectedPlainText().contains("Detached paragraph alpha"),
                  "cross-block selection includes detached and mounted blocks")
            detachedDoc.releaseDetachedViews()
            check(mounted.superview === keepMount && detachedDoc.textView(for: 2) === mounted,
                  "mounted view must remain intact when releasing detached views")
            check(detachedDoc.hasSelection && detachedDoc.selectedPlainText().contains("Detached paragraph alpha"),
                  "cross-block selection must survive releaseDetachedViews")
            check(detachedDoc.container(for: 1)?.textView == nil,
                  "detached container must clear textView reference")
        }
        let detachDeadline = Date().addingTimeInterval(2)
        while detachedView != nil && Date() < detachDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        check(detachedView == nil, "detached native text view leaked across releaseDetachedViews")
        let recreated = detachedDoc.textView(for: 1)
        check(recreated != nil
                && recreated?.selectedRange() == NSRange(location: 0, length: "Detached paragraph alpha".count),
              "re-materialized block should restore active selection")
        _ = mountedView
        keepMount.releaseTextView()
        hostWindow?.close()
        hostWindow = nil

        weak var released: NSTextView?
        weak var releasedDocument: MacConversationTextDocument?
        autoreleasepool {
            let temporary = MacConversationTextDocument()
            releasedDocument = temporary
            temporary.update(identity: ObjectIdentifier(owner), sources: [.init(id: 1, text: "Temporary", isUser: false)], style: style) {
                NSAttributedString(string: $0.text, attributes: [.font: style.font])
            }
            released = temporary.textView(for: 1)
        }
        check(releasedDocument == nil, "conversation owner leaked")
        // AppKit's initial text checking briefly retains a new text view until
        // the next run-loop turn, independently of the document's ownership.
        let deadline = Date().addingTimeInterval(2)
        while released != nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        check(released == nil, "conversation native-view cohort leaked")

        verifyMarkdownCodeBlockDragSelection()
        print("PASS native multi-block selection: Unicode/RTF Copy, history/streaming/zoom preservation, pane isolation, tables, Markdown code-block drag/footer/header/pixels, 120 actual row deallocations, 120 stable-view reattachments, focus transfers and bounded cohort release")
    }

    @MainActor private static func renderMarkdown(_ markdown: String, font: NSFont, isUser: Bool) -> NSAttributedString {
        let attributed = ChatMarkdown.attributed(markdown)
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(attributed))
        let full = NSRange(location: 0, length: mutable.length)
        let reference = ChatMarkdown.referenceBodyPointSize
        mutable.enumerateAttributes(in: full, options: []) { attrs, range, _ in
            if let existing = attrs[.font] as? NSFont {
                let ratio = existing.pointSize / max(reference, 1)
                let resolved = NSFont(descriptor: existing.fontDescriptor, size: font.pointSize * ratio) ?? font
                mutable.addAttribute(.font, value: resolved, range: range)
            } else {
                mutable.addAttribute(.font, value: font, range: range)
            }
            if attrs[.foregroundColor] == nil {
                mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
        }
        ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: attributed, bodyFont: font, isUser: isUser)
        MacMarkdownTable.apply(to: mutable, source: attributed, bodyFont: font)
        ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
        MacPathLinks.apply(to: mutable, workingDirectory: nil)
        return mutable
    }

    @MainActor private static func verifyMarkdownCodeBlockDragSelection() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        defer { window.close() }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 640))
        window.contentView = root
        let owner = NSObject()
        let document = MacConversationTextDocument()
        let font = NSFont.systemFont(ofSize: 14)
        let style = MacConversationTextDocument.Style(font: font, foreground: .labelColor, userForeground: .labelColor)

        let block1Markdown = """
        Intro line before code.

        ```swift
        let firstCodeValue = 111
        let secondCodeValue = 222
        let thirdCodeValue = 333
        ```
        """
        let block2Markdown = "Following block summary."
        document.update(
            identity: ObjectIdentifier(owner),
            sources: [
                .init(id: 1, text: block1Markdown, isUser: false),
                .init(id: 2, text: block2Markdown, isUser: false),
            ],
            style: style
        ) { renderMarkdown($0.text, font: style.font, isUser: $0.isUser) }

        let s1 = require(document.size(for: 1, proposalWidth: 460, font: font, hugWidth: false), "missing block1 size")
        let s2 = require(document.size(for: 2, proposalWidth: 460, font: font, hugWidth: false), "missing block2 size")
        let v1 = require(document.textView(for: 1) as? MacDirectMessageTextView, "missing block1 view")
        let v2 = require(document.textView(for: 2) as? MacDirectMessageTextView, "missing block2 view")
        for v in [v1, v2] {
            v.isEditable = false
            v.isSelectable = true
            v.drawsBackground = false
            v.isVerticallyResizable = false
            v.isHorizontallyResizable = false
        }
        // Stack top-to-bottom visually inside AppKit's bottom-up root view.
        let m1 = MacMessageTextMount(frame: NSRect(x: 20, y: 200, width: 460, height: s1.height))
        let m2 = MacMessageTextMount(frame: NSRect(x: 20, y: 120, width: 460, height: s2.height))
        root.addSubview(m1)
        root.addSubview(m2)
        m1.attach(v1)
        m2.attach(v2)
        root.layoutSubtreeIfNeeded()

        let storage1 = require(document.storage(for: 1), "missing storage1")
        let layout1 = require(document.layout(for: 1), "missing layout1")
        let container1 = require(document.container(for: 1), "missing container1")
        layout1.ensureLayout(for: container1)
        let ns1 = storage1.string as NSString

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func copyText(from view: MacDirectMessageTextView) -> String {
            check(document.copySelection(to: pasteboard, types: [.rtf, .string]),
                  "document.copySelection failed on code block")
            let docString = require(pasteboard.string(forType: .string), "missing pasteboard string from copySelection")
            pasteboard.declareTypes([.string], owner: nil)
            check(view.writeSelection(to: pasteboard, type: .string),
                  "writeSelection(type: .string) failed on code block")
            let viewString = require(pasteboard.string(forType: .string), "missing pasteboard string from writeSelection")
            check(docString == viewString, "copySelection and writeSelection disagreed: \(docString) vs \(viewString)")
            return docString
        }
        func postDrag(from view: MacDirectMessageTextView, startWin: NSPoint, endWin: NSPoint) {
            func evt(_ type: NSEvent.EventType, _ pt: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: pt, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                )!
            }
            NSApp.postEvent(evt(.leftMouseDragged, endWin), atStart: false)
            NSApp.postEvent(evt(.leftMouseUp, endWin), atStart: false)
            view.mouseDown(with: evt(.leftMouseDown, startWin))
        }
        func rectForSubstring(_ needle: String) -> CGRect {
            let r = ns1.range(of: needle)
            check(r.location != NSNotFound, "missing needle \(needle)")
            let gr = layout1.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            return layout1.boundingRect(forGlyphRange: gr, in: container1)
        }

        // 1. Horizontal single-line drag inside fenced code block
        let rLine1 = rectForSubstring("firstCodeValue = 111")
        postDrag(
            from: v1,
            startWin: v1.convert(NSPoint(x: rLine1.minX + 1, y: rLine1.midY), to: nil),
            endWin: v1.convert(NSPoint(x: rLine1.maxX - 1, y: rLine1.midY), to: nil)
        )
        check(v1.selectedRange().length > 0, "horizontal code-block drag left empty selection")
        let singleCopied = copyText(from: v1)
        check(singleCopied.contains("firstCodeValue"), "horizontal code drag lost expected token: \(singleCopied.debugDescription)")
        check(!singleCopied.contains("swift") && !singleCopied.contains("Copy"), "code Copy leaked header chrome: \(singleCopied)")

        // Verify pixels visibly change inside selected line vs unselected line 2
        let rLine2 = rectForSubstring("secondCodeValue = 222")
        let rep = require(v1.bitmapImageRepForCachingDisplay(in: v1.bounds), "missing bitmap rep")
        v1.cacheDisplay(in: v1.bounds, to: rep)
        let sx = CGFloat(rep.pixelsWide) / max(v1.bounds.width, 1)
        let sy = CGFloat(rep.pixelsHigh) / max(v1.bounds.height, 1)
        let selColor = rep.colorAt(x: Int((rLine1.minX + 2) * sx), y: Int((rLine1.minY + 1) * sy))!.usingColorSpace(.sRGB)!
        let unselColor = rep.colorAt(x: Int((rLine2.minX + 2) * sx), y: Int((rLine2.minY + 1) * sy))!.usingColorSpace(.sRGB)!
        let delta = max(abs(selColor.redComponent - unselColor.redComponent), abs(selColor.blueComponent - unselColor.blueComponent))
        check(delta > 0.03, "drag-selected code block background must visibly contrast unselected line (delta=\(delta))")

        // 2. Multi-line drag from line 1 down to line 3 inside code block
        let rLine3 = rectForSubstring("thirdCodeValue = 333")
        postDrag(
            from: v1,
            startWin: v1.convert(NSPoint(x: rLine1.minX + 1, y: rLine1.midY), to: nil),
            endWin: v1.convert(NSPoint(x: rLine3.maxX - 1, y: rLine3.midY), to: nil)
        )
        let multiLineCopied = copyText(from: v1)
        check(multiLineCopied.contains("firstCodeValue") && multiLineCopied.contains("secondCodeValue") && multiLineCopied.contains("thirdCodeValue"),
              "multi-line code drag missed lines: \(multiLineCopied.debugDescription)")

        // 3. Drag starting inside trailing bottom 6pt ChatCodeFooterAttachment spacer -> must NOT swallow mouseDown
        var footerLineRect: CGRect?
        storage1.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage1.length)) { val, range, _ in
            guard val is ChatCodeFooterAttachment else { return }
            let g = layout1.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            footerLineRect = layout1.lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil)
        }
        let footerRect = require(footerLineRect, "missing ChatCodeFooterAttachment")
        postDrag(
            from: v1,
            startWin: v1.convert(NSPoint(x: footerRect.minX + 24, y: footerRect.midY), to: nil),
            endWin: v1.convert(NSPoint(x: rLine3.minX + 2, y: rLine3.midY), to: nil)
        )
        let footerDragCopied = copyText(from: v1)
        check(footerDragCopied.contains("thirdCodeValue"),
              "drag starting from ChatCodeFooterAttachment spacer was swallowed: \(footerDragCopied.debugDescription)")

        // 4. Right blank area & left card margin drag on short line
        postDrag(
            from: v1,
            startWin: v1.convert(NSPoint(x: 420, y: rLine1.midY), to: nil),
            endWin: v1.convert(NSPoint(x: 4, y: rLine1.midY), to: nil)
        )
        let marginDragCopied = copyText(from: v1)
        check(marginDragCopied.contains("firstCodeValue = 111"),
              "right-to-left card margin drag failed: \(marginDragCopied.debugDescription)")

        // 5. Cross-message drag starting in block 1 code card down into block 2 prose
        let rIntro2 = layout1 // unused alias check
        _ = rIntro2
        let crossCopiedBefore = document.hasMultiBlockSelection
        _ = crossCopiedBefore
        let g2 = document.layout(for: 2)!.glyphRange(forCharacterRange: NSRange(location: 5, length: 4), actualCharacterRange: nil)
        let r2 = document.layout(for: 2)!.boundingRect(forGlyphRange: g2, in: document.container(for: 2)!)
        postDrag(
            from: v1,
            startWin: v1.convert(NSPoint(x: rLine2.minX + 2, y: rLine2.midY), to: nil),
            endWin: v2.convert(NSPoint(x: r2.maxX, y: r2.midY), to: nil)
        )
        check(document.hasMultiBlockSelection, "cross-block drag from code card into next block failed")
        let crossCopied = document.selectedPlainText()
        check(crossCopied.contains("thirdCodeValue = 333") && crossCopied.contains("Following"),
              "cross-block copy missing trailing code or following block: \(crossCopied.debugDescription)")

        // 6. Click on ChatCodeHeaderAttachment copies raw code cleanly without broken selection
        var headerAttachment: ChatCodeHeaderAttachment?
        var headerRect: CGRect?
        storage1.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage1.length)) { val, range, _ in
            guard let att = val as? ChatCodeHeaderAttachment else { return }
            headerAttachment = att
            let g = layout1.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            headerRect = layout1.lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil)
        }
        let header = require(headerAttachment, "missing ChatCodeHeaderAttachment")
        let hRect = require(headerRect, "missing header rect")
        let hPoint = v1.convert(NSPoint(x: hRect.minX + 20, y: hRect.midY), to: nil)
        v1.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown, location: hPoint, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        )!)
        check(header.isCopied, "clicking code card header strip did not mark isCopied")

        m1.releaseTextView()
        m2.releaseTextView()
    }
}
