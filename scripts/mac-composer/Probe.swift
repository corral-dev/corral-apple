import AppKit
import SwiftUI
import Observation

@MainActor
private final class ProbeVoicePlugin: VoiceInputPlugin {
    let id = "probe-voice"
    let name = "Probe Voice"
    let version = "1.0"
    let isAvailable = true
    var isUserEnabled = true
    var isEntitled = true
    var snapshot: VoiceInputSnapshot = VoiceInputSnapshot()
    var statusSummary: String = "Auto"
    var startCount = 0
    var stopCount = 0
    var cancelCount = 0
    private var activeOnChange: (@MainActor (VoiceInputSnapshot) -> Void)?

    func warmUp() {}
    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    ) {
        startCount += 1
        activeOnChange = onChange
        snapshot = VoiceInputSnapshot(phase: .listening)
        onChange(snapshot)
    }
    func stopDictation() {
        stopCount += 1
        snapshot = VoiceInputSnapshot(phase: .idle)
    }
    func cancelDictation() {
        cancelCount += 1
        snapshot = VoiceInputSnapshot(phase: .idle)
        activeOnChange?(snapshot)
        activeOnChange = nil
    }
    func makeSettingsSheet() -> AnyView { AnyView(EmptyView()) }
}

@Observable @MainActor final class ComposerState {
    var text = ""
    var attachments: [DraftImageAttachment] = []
    var fileAttachments: [DraftFileAttachment] = []
    var revision = 0
    var sends = 0
    var followUps: [String] = []
    var recalls = 0
    var interfaceScale: CGFloat = 1.0
    var showSiblingComposer = false
}

struct ComposerScreen: View {
    let state: ComposerState
    var body: some View {
        @Bindable var state = state
        VStack {
            Text("Incoming message revision \(state.revision)")
            if state.showSiblingComposer {
                ComposerBar(
                    text: .constant(""),
                    attachments: .constant([]),
                    fileAttachments: .constant([]),
                    onSend: { _, _, _ in }
                )
            }
            Spacer()
            ComposerBar(text: $state.text, attachments: $state.attachments,
                        fileAttachments: $state.fileAttachments,
                        history: ["Older prompt", "Newest 中文🙂 prompt"],
                        showsFollowUpContextAction: true,
                        onSend: { _, _, _ in state.sends += 1 },
                        onFollowUp: { text, _, _ in state.followUps.append(text) },
                        onRecallQueued: {
                            guard let popped = state.followUps.popLast() else { return false }
                            state.text = popped
                            state.recalls += 1
                            return true
                        })
        }
        .padding()
        .environment(\.interfaceScale, state.interfaceScale)
    }
}

@main struct ComposerProbe {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--model-geometry") {
            try ModelGeometryProbe.run()
            return
        }
        let inspect = CommandLine.arguments.contains("--inspect")
        NSApplication.shared.setActivationPolicy(inspect ? .accessory : .prohibited)
        let state = ComposerState()
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Corral composer continuity verification"
        let host = NSHostingView(rootView: AnyView(ComposerScreen(state: state)))
        window.contentView = host
        // Never activate the app or move the user's pointer.
        window.orderBack(nil)
        defer { window.close() }
        let document = MacConversationTextDocument(), owner = NSObject()
        let style = MacConversationTextDocument.Style(font: .systemFont(ofSize: 14),
                                                      foreground: .labelColor, userForeground: .labelColor)
        var sources = [MacConversationTextDocument.Source(id: 1, text: "Streaming reply", isUser: false)]
        func render() {
            document.update(identity: ObjectIdentifier(owner), sources: sources, style: style) {
                NSAttributedString(string: $0.text, attributes: [.font: style.font])
            }
        }
        render()
        let message = NSTextView(frame: NSRect(x: 20, y: 130, width: 590, height: 80),
                                 textContainer: document.container(for: 1))
        message.isEditable = false
        host.addSubview(message)
        pump(host)
        guard let editor = MacComposerInputAnchor.textView(in: host) as? ComposerNSTextView,
              window.makeFirstResponder(editor) else { fatalError("No native composer") }
        pump(host)
        func replaceDraft(_ text: String) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            pump(host)
            precondition(state.text == text, "Native edit failed to update the draft binding")
        }
        func refresh() {
            state.revision += 1
            // The streaming reply is the last source; earlier history may be
            // prepended during the run, so never assume index zero.
            sources[sources.count - 1] = .init(id: 1, text: "Streaming reply \(state.revision)", isUser: false)
            render()
            host.rootView = AnyView(ComposerScreen(state: state))
            pump(host)
        }
        func preserve(_ range: NSRange, label: String) {
            editor.setSelectedRange(range)
            pump(host)
            let text = editor.string
            for _ in 0..<8 {
                refresh()
                precondition(window.firstResponder === editor, "\(label): focus stolen")
                precondition(editor.string == text && state.text == text, "\(label): draft changed")
                precondition(editor.selectedRange() == range,
                             "\(label): caret moved from \(range) to \(editor.selectedRange())")
            }
            print("PASS \(label): \(range) after 8 production message updates")
        }
        replaceDraft("Draft 中文🙂 middle text")
        preserve(NSRange(location: (editor.string as NSString).length, length: 0), label: "end caret")
        preserve(NSRange(location: 6, length: 0), label: "middle caret")
        preserve(NSRange(location: 6, length: 4), label: "Unicode selection")
        sources.insert(.init(id: 0, text: "Earlier history", isUser: false), at: 0)
        render(); pump(host)
        precondition(editor.selectedRange() == NSRange(location: 6, length: 4), "Prepending history moved composer selection")
        replaceDraft("First line\nSecond 中文🙂 line\nThird line")
        preserve(NSRange(location: 16, length: 0), label: "multiline caret")
        editor.setMarkedText("输入", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: editor.selectedRange())
        pump(host)
        let marked = editor.markedRange(), caret = editor.selectedRange(), composed = editor.string
        for _ in 0..<8 {
            refresh()
            precondition(editor.hasMarkedText() && editor.markedRange() == marked, "Message update ended IME composition")
            precondition(editor.selectedRange() == caret && editor.string == composed, "Message update moved IME caret")
        }
        editor.unmarkText()
        print("PASS Chinese IME marked text after 8 production message updates")
        replaceDraft("Draft kept")
        func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else {
                fatalError("No native key event")
            }
            window.sendEvent(event)
            pump(host)
        }
        key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!), modifiers: [.function, .numericPad])
        precondition(state.text == "Newest 中文🙂 prompt", "Up did not recall newest prompt")
        precondition(editor.selectedRange() == NSRange(location: (editor.string as NSString).length, length: 0), "Recall caret is not at end")
        key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!), modifiers: [.function, .numericPad])
        precondition(state.text == "Draft kept", "Down did not restore draft")
        editor.setSelectedRange(NSRange(location: 5, length: 0)); pump(host)
        key(36, "\r", modifiers: [.shift])
        precondition(state.text == "Draft\n kept" && editor.selectedRange() == NSRange(location: 6, length: 0),
                     "Shift-Return did not insert at native caret")
        precondition(state.sends == 0, "Inspection sent a prompt")
        print("PASS native Up/Down recall, draft restoration and Shift-Return; no sends")

        // Verify Option+Return follow-up trigger, IME composition guard, and Option+Up queue recall.
        replaceDraft("Follow up 中文🙂")
        key(36, "\r", modifiers: [.option])
        precondition(state.followUps == ["Follow up 中文🙂"] && state.text.isEmpty && state.sends == 0,
                     "Option+Return did not trigger follow-up cleanly")
        editor.setMarkedText("待确认", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: editor.selectedRange())
        pump(host)
        key(36, "\r", modifiers: [.option])
        precondition(state.followUps == ["Follow up 中文🙂"], "Option+Return must not bypass active IME marked text")
        editor.unmarkText()
        replaceDraft("")
        key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!), modifiers: [.option, .function, .numericPad])
        precondition(state.followUps.isEmpty && state.text == "Follow up 中文🙂" && state.recalls == 1,
                     "Option+Up did not recall the last queued follow-up item")
        replaceDraft("")
        print("PASS Option+Return follow-up trigger, IME guard, and Option+Up recall")

        // Verify TextKit 1 wrapping of mixed CJK + ASCII timestamps across 100%, 120%, and 140% zoom has zero blank line gaps.
        let repro = "允许 tw-1 混跑，毕竟不能浪费资源，然后没有装zerotier这些事情你可以帮我做好。caozc.com到期时间是2029-09-05 19:22:00，然后caozc.top到期时间是2027-09-26 12:11:55，计划到期之后就不再续费了。"
        for fontSize in [CGFloat(14.0), CGFloat(16.8), CGFloat(19.6)] {
            editor.font = .systemFont(ofSize: fontSize)
            editor.applyTypingAttributes(font: .systemFont(ofSize: fontSize), textColor: .labelColor)
            replaceDraft(repro)
            precondition(editor.layoutManager != nil && editor.textContainer != nil, "Expected TextKit 1 stack")
            for width in stride(from: CGFloat(640), through: 760, by: 2) {
                let measured = editor.measuredContentHeight(forWidth: width)
                guard let lm = editor.layoutManager, let tc = editor.textContainer else { fatalError("Missing TextKit 1") }
                var rects: [CGRect] = []
                let glyphs = lm.glyphRange(for: tc)
                lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                    rects.append(rect)
                }
                precondition(rects.count >= 2, "Expected multi-line wrap at width \(width), fontSize \(fontSize)")
                for i in 1..<rects.count {
                    let gap = rects[i].minY - rects[i - 1].maxY
                    precondition(gap >= -1.0 && gap <= 4.0, "Unexpected blank line gap \(gap) at width \(width), fontSize \(fontSize)")
                }
                let expectedMaxY = ceil(rects.last?.maxY ?? 0)
                precondition(abs(measured.contentHeight - expectedMaxY) <= 2.0,
                             "Measured height \(measured.contentHeight) mismatches layout \(expectedMaxY) at width \(width)")
            }
        }
        editor.font = .systemFont(ofSize: 16.8)
        editor.applyTypingAttributes(font: .systemFont(ofSize: 16.8), textColor: .labelColor)

        // Verify IME marked-text callback & typingAttributes survival after clearing draft on send.
        replaceDraft("")
        var markedEvents: [Bool] = []
        let prevMarkedHandler = editor.onMarkedTextChange
        editor.onMarkedTextChange = {
            markedEvents.append($0)
            prevMarkedHandler?($0)
        }
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: editor.selectedRange())
        precondition(editor.hasMarkedText() && markedEvents.last == true, "Expected marked text active")
        editor.unmarkText()
        precondition(!editor.hasMarkedText() && markedEvents.last == false, "Expected marked text cleared")
        editor.onMarkedTextChange = prevMarkedHandler
        replaceDraft("line1\nline2")
        state.text = ""
        pump(host)
        let typingFont = editor.typingAttributes[.font] as? NSFont
        precondition(abs((typingFont?.pointSize ?? 0) - 14.0) < 0.2,
                     "Typing font should keep ComposerBar font (14.0pt) after clear, got \(typingFont?.pointSize ?? 0)")
        let afterClear = editor.measuredContentHeight(forWidth: 680)
        precondition(abs(afterClear.contentHeight - afterClear.lineHeight) <= 2.0,
                     "Cleared composer should shrink back to single line, got \(afterClear)")

        // Verify zoom font parity (100% / 120% / 140%) and zero height shrink across typing lifecycle.
        for (scale, expectedPt) in [(CGFloat(1.0), CGFloat(14.0)), (CGFloat(1.2), CGFloat(16.8)), (CGFloat(1.4), CGFloat(19.6))] {
            state.interfaceScale = scale
            state.text = ""
            pump(host)
            precondition(abs((editor.font?.pointSize ?? 0) - expectedPt) < 0.05,
                         "Composer font size at scale \(scale) should be \(expectedPt), got \(editor.font?.pointSize ?? 0)")
            precondition(!editor.placeholderText.isEmpty, "Composer placeholder should be set natively")
            let expectedBubblePt = Typography.sessionUIFont(.bubbleBody, scale: 1.0 * scale).pointSize
            precondition(abs((editor.font?.pointSize ?? 0) - expectedBubblePt) < 0.05,
                         "Composer font \(editor.font?.pointSize ?? 0) must match bubble font \(expectedBubblePt)")

            guard let scrollView = editor.enclosingScrollView else { fatalError("Missing NSScrollView") }
            let hEmpty = scrollView.frame.height
            precondition(hEmpty > 0, "Expected positive empty composer height at scale \(scale)")

            editor.insertText("a", replacementRange: NSRange(location: 0, length: 0))
            pump(host)
            let hASCII = scrollView.frame.height
            precondition(abs(hASCII - hEmpty) < 0.5,
                         "Composer height changed on ASCII at scale \(scale): empty=\(hEmpty) ascii=\(hASCII)")

            replaceDraft("")
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
            pump(host)
            let hIME = scrollView.frame.height
            precondition(abs(hIME - hEmpty) < 0.5,
                         "Composer height changed on IME at scale \(scale): empty=\(hEmpty) ime=\(hIME)")

            editor.insertText("你好", replacementRange: editor.markedRange())
            pump(host)
            let hCJK = scrollView.frame.height
            precondition(abs(hCJK - hEmpty) < 0.5,
                         "Composer height changed on CJK at scale \(scale): empty=\(hEmpty) cjk=\(hCJK)")
            let storedFont = editor.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            precondition(abs((storedFont?.pointSize ?? 0) - expectedPt) < 0.2,
                         "Stored text font pointSize should be \(expectedPt), got \(storedFont?.pointSize ?? 0)")

            editor.insertText("🙂", replacementRange: editor.selectedRange())
            pump(host)
            let hEmoji = scrollView.frame.height
            precondition(abs(hEmoji - hEmpty) < 0.5,
                         "Composer height changed on emoji at scale \(scale): empty=\(hEmpty) emoji=\(hEmoji)")

            // Grow to 4 lines then clear back to empty and confirm exact restore to hEmpty.
            replaceDraft("Line 1\nLine 2\nLine 3\nLine 4")
            precondition(scrollView.frame.height > hEmpty + 20, "Expected multi-line growth before clear check")
            state.text = ""
            pump(host)
            let hCleared = scrollView.frame.height
            precondition(abs(hCleared - hEmpty) < 0.5,
                         "Composer height changed after clear at scale \(scale): empty=\(hEmpty) cleared=\(hCleared)")
            precondition(abs(editor.frame.height - hCleared) < 0.5,
                         "Document textView frame height \(editor.frame.height) must shrink back to \(hCleared)")
        }
        state.interfaceScale = 1.2
        pump(host)
        print("PASS zoom font parity (14.0/16.8/19.6pt) and zero height delta across empty/ASCII/IME/CJK/emoji/clear")

        // Verify Finder fileURL-first pasteboard priority (.pdf, .svg, .zip, .png), screenshot image paste, and rich text fallback.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("corral-probe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let pdfURL = tmpDir.appendingPathComponent("report.pdf")
        let svgURL = tmpDir.appendingPathComponent("diagram.svg")
        let zipURL = tmpDir.appendingPathComponent("bundle.zip")
        try? Data("%PDF-1.4\ntest".utf8).write(to: pdfURL)
        try? Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8).write(to: svgURL)
        try? Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00]).write(to: zipURL)

        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        board.writeObjects([pdfURL as NSURL])
        board.setString("report.pdf", forType: .string)
        board.setData(Data([0x4D, 0x4D, 0x00, 0x2A]), forType: .tiff)
        precondition(ComposerPasteboard.classify(board) == .fileURLs([pdfURL]), "Finder fileURL must beat string/tiff")
        precondition(ComposerPasteboard.canPaste(from: board), "fileURL pasteboard must validate Paste")
        replaceDraft("")
        state.attachments = []
        state.fileAttachments = []
        precondition(editor.handlePasteboard(board), "PDF paste should succeed")
        pump(host)
        precondition(state.fileAttachments.map(\.name) == ["report.pdf"] && state.text.isEmpty,
                     "PDF paste should attach file without inserting filename string")

        // SVG and ZIP must also attach losslessly as DraftFileAttachment (not rasterized).
        for url in [svgURL, zipURL] {
            board.clearContents()
            board.writeObjects([url as NSURL])
            precondition(editor.handlePasteboard(board), "File paste \(url.lastPathComponent) should succeed")
            pump(host)
        }
        precondition(state.fileAttachments.map(\.name) == ["report.pdf", "diagram.svg", "bundle.zip"],
                     "Expected .pdf, .svg, .zip file attachments, got \(state.fileAttachments.map(\.name))")

        // PNG fileURL and raw PNG data both attach as image thumbnails.
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        let pngURL = tmpDir.appendingPathComponent("shot.png")
        try? pngData.write(to: pngURL)
        board.clearContents()
        board.writeObjects([pngURL as NSURL])
        precondition(editor.handlePasteboard(board), "PNG fileURL paste should succeed")
        pump(host)
        precondition(state.attachments.count == 1, "PNG fileURL should add image attachment")

        board.clearContents()
        board.setData(pngData, forType: .png)
        precondition(ComposerPasteboard.canPaste(from: board), "Image-only pasteboard must validate Paste")
        precondition(editor.handlePasteboard(board), "PNG paste should succeed")
        pump(host)
        precondition(state.attachments.count == 2, "PNG paste should add second image attachment")

        board.clearContents()
        board.setString("plain\r\nline2", forType: .string)
        board.setString("<p>plain</p>", forType: .html)
        precondition(editor.handlePasteboard(board), "HTML+string text paste should insert normalized text")
        pump(host)
        precondition(state.text == "plain\nline2", "Expected normalized text paste, got \(state.text)")

        print("PASS TextKit 1 mixed-script wrap (0 blank gap) and Finder/image/text pasteboard handling")

        // Regression: ComposerNSTextView must never self-resize during drawRect:
        // (which mutates autoresizing constraints in NSDisplayCycle and crashes
        // AppKit with _postWindowNeedsUpdateConstraints).
        precondition(!editor.isVerticallyResizable && !editor.isHorizontallyResizable,
                     "ComposerNSTextView must not enable TextKit self-resizing inside SwiftUI")
        precondition(editor.autoresizingMask.isEmpty,
                     "ComposerNSTextView must leave frame sizing to ComposerScrollView.layout()")
        let longDraft = (1...12).map { "Line \($0): draw-time resize regression check 中文🙂" }.joined(separator: "\n")
        state.text = longDraft
        host.rootView = AnyView(ComposerScreen(state: state))
        pump(host)
        if let scroll = editor.enclosingScrollView {
            precondition(editor.frame.height > scroll.contentSize.height + 1,
                         "Multi-line draft > maxLines must grow document height for scrolling (\(editor.frame.height) vs \(scroll.contentSize.height))")
        }
        if let lm = editor.layoutManager, let storage = editor.textStorage {
            let beforeDraw = editor.frame.size
            lm.invalidateLayout(forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
            editor.needsDisplay = true
            window.displayIfNeeded()
            precondition(editor.frame.size == beforeDraw,
                         "Drawing with layout holes must not resize ComposerNSTextView (\(beforeDraw) -> \(editor.frame.size))")
        }
        print("PASS draw-time resize guard (no _postWindowNeedsUpdateConstraints crash, scrolling height preserved)")

        // Regression: streaming voice dictation updates on a stable multi-line draft
        // must update incrementally without resetting caret to 0 or shifting earlier lines.
        replaceDraft("第一行固定不变的文字，用来验证语音输入流式增量更新时前面几行绝不抖动。\n第二行：")
        guard let scrollForVoice = editor.enclosingScrollView, let lmVoice = editor.layoutManager else {
            fatalError("Missing scrollView or layoutManager")
        }
        let firstLineBefore = lmVoice.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let heightBefore = scrollForVoice.frame.height
        for step in 1...12 {
            state.text += "词"
            pump(host)
            let expectedEnd = (state.text as NSString).length
            precondition(editor.selectedRange() == NSRange(location: expectedEnd, length: 0),
                         "Streaming update \(step) moved caret from end \(expectedEnd) to \(editor.selectedRange())")
            let firstLineNow = lmVoice.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            precondition(abs(firstLineNow.minY - firstLineBefore.minY) < 0.1 && abs(firstLineNow.height - firstLineBefore.height) < 0.1,
                         "Streaming update \(step) shifted line 0 geometry: \(firstLineBefore) -> \(firstLineNow)")
            precondition(abs(scrollForVoice.frame.height - heightBefore) < 0.5,
                         "Same-line streaming update \(step) changed composer height: \(heightBefore) -> \(scrollForVoice.frame.height)")
        }
        print("PASS streaming voice incremental storage update (0 caret jump, 0 line-0 geometry shift, 0 height thrash)")

        // Regression: microphone button hit target must cover the ENTIRE 32x32 visual box
        // (including transparent outer corners outside the thin mic glyph), AND an unrelated
        // sibling ComposerBar disappearing must NEVER cancel an active dictation!
        let probeVoice = ProbeVoicePlugin()
        VoiceInputPluginRegistry.shared.register(probeVoice)
        state.interfaceScale = 1.0
        state.text = ""
        host.rootView = AnyView(ComposerScreen(state: state))
        pump(host)
        guard let editorScroll = editor.enclosingScrollView else {
            fatalError("Missing composer scroll view for voice geometry")
        }
        let scrollWinRect = editorScroll.convert(editorScroll.bounds, to: nil)
        // ComposerBar layout at scale 1.0:
        // - actionRow sits `Space.sm` (8pt) below `textField` with height `sendVisual` (32pt)
        // - trailing HStack aligns `sendButton` (32pt) to `scrollWinRect.maxX`, followed by
        //   `trailingActionSpacing` (12pt), then `voiceButton` (32pt) on its left.
        let voiceWinRect = NSRect(
            x: scrollWinRect.maxX - 32 - ComposerBar.trailingActionSpacing - 32,
            y: scrollWinRect.minY - Space.sm - 32,
            width: 32,
            height: 32
        )
        func sendWindowClick(at point: NSPoint) {
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 0
            )!
            NSApp.sendEvent(down)
            NSApp.sendEvent(up)
            pump(host)
        }
        let testPoints: [(String, NSPoint)] = [
            ("center", NSPoint(x: voiceWinRect.midX, y: voiceWinRect.midY)),
            ("top-left inner corner", NSPoint(x: voiceWinRect.minX + 2, y: voiceWinRect.maxY - 2)),
            ("top-right inner corner", NSPoint(x: voiceWinRect.maxX - 2, y: voiceWinRect.maxY - 2)),
            ("bottom-left inner corner", NSPoint(x: voiceWinRect.minX + 2, y: voiceWinRect.minY + 2)),
            ("bottom-right inner corner", NSPoint(x: voiceWinRect.maxX - 2, y: voiceWinRect.minY + 2)),
            ("left outer slop", NSPoint(x: voiceWinRect.minX - 4, y: voiceWinRect.midY)),
            ("right outer slop", NSPoint(x: voiceWinRect.maxX + 4, y: voiceWinRect.midY)),
            ("bottom outer slop", NSPoint(x: voiceWinRect.midX, y: voiceWinRect.minY - 4)),
            ("top outer slop", NSPoint(x: voiceWinRect.midX, y: voiceWinRect.maxY + 4)),
        ]
        for (name, pt) in testPoints {
            let startsBefore = probeVoice.startCount
            sendWindowClick(at: pt)
            precondition(probeVoice.startCount == startsBefore + 1,
                         "Clicking composer.voice at \(name) (\(pt), rect=\(voiceWinRect)) did NOT trigger startDictation!")
            sendWindowClick(at: NSPoint(x: voiceWinRect.midX, y: voiceWinRect.midY))
            precondition(probeVoice.stopCount == startsBefore + 1,
                         "Stopping composer.voice after \(name) failed")
        }
        // Verify sibling ComposerBar unmount NEVER cancels active dictation in the primary pane!
        state.showSiblingComposer = true
        host.rootView = AnyView(ComposerScreen(state: state))
        pump(host)
        let startBeforeSibling = probeVoice.startCount
        let cancelBeforeSibling = probeVoice.cancelCount
        sendWindowClick(at: NSPoint(x: voiceWinRect.midX, y: voiceWinRect.midY))
        precondition(probeVoice.startCount == startBeforeSibling + 1 && probeVoice.snapshot.isActive,
                     "Expected active dictation before sibling unmount")
        state.showSiblingComposer = false
        host.rootView = AnyView(ComposerScreen(state: state))
        pump(host)
        precondition(probeVoice.cancelCount == cancelBeforeSibling && probeVoice.snapshot.isActive,
                     "Sibling ComposerBar onDisappear must NEVER cancel another pane's active dictation!")
        sendWindowClick(at: NSPoint(x: voiceWinRect.midX, y: voiceWinRect.midY))
        print("PASS composer.voice full-rect + 44pt slop hit-testing (9/9 points) and sibling onDisappear isolation")

        // Regression: unmarkText() must sync text back to SwiftUI binding, and submitting
        // while marked text exists must unmark and clear the native NSTextView cleanly.
        replaceDraft("")
        editor.setMarkedText("中文提交", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: editor.selectedRange())
        pump(host)
        editor.unmarkText()
        pump(host)
        precondition(!editor.hasMarkedText() && state.text == "中文提交" && editor.string == "中文提交",
                     "unmarkText() failed to sync committed text to SwiftUI binding: state=\(state.text) editor=\(editor.string)")

        editor.setMarkedText("尾缀", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        pump(host)
        precondition(editor.hasMarkedText(), "Expected marked text before send button click")
        let sendsBeforeMarkedSubmit = state.sends
        let sendWinRect = NSRect(
            x: scrollWinRect.maxX - 32,
            y: scrollWinRect.minY - Space.sm - 32,
            width: 32,
            height: 32
        )
        sendWindowClick(at: NSPoint(x: sendWinRect.midX, y: sendWinRect.midY))
        precondition(state.sends == sendsBeforeMarkedSubmit + 1,
                     "Clicking send with active marked text did not submit")
        precondition(state.text.isEmpty && editor.string.isEmpty && !editor.hasMarkedText(),
                     "Submitting with active marked text left stale native text: state='\(state.text)' editor='\(editor.string)' marked=\(editor.hasMarkedText())")

        // Regression: focusRequest arriving before the NSTextView is attached to a window
        // must be fulfilled once viewDidMoveToWindow() runs.
        let deferredState = ComposerState()
        let deferredHost = NSHostingView(rootView: AnyView(
            ComposerBar(
                text: Binding(get: { deferredState.text }, set: { deferredState.text = $0 }),
                attachments: Binding(get: { deferredState.attachments }, set: { deferredState.attachments = $0 }),
                fileAttachments: Binding(get: { deferredState.fileAttachments }, set: { deferredState.fileAttachments = $0 }),
                focusRequest: 1,
                onSend: { _, _, _ in }
            )
            .padding()
        ))
        deferredHost.frame = NSRect(x: 0, y: 0, width: 640, height: 120)
        pump(deferredHost)
        let deferredWindow = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 640, height: 160),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
        deferredWindow.isReleasedWhenClosed = false
        deferredWindow.contentView = deferredHost
        deferredWindow.orderBack(nil)
        defer { deferredWindow.close() }
        pump(deferredHost)
        guard let deferredEditor = MacComposerInputAnchor.textView(in: deferredHost) as? ComposerNSTextView else {
            fatalError("Missing deferred ComposerNSTextView")
        }
        precondition(deferredWindow.firstResponder === deferredEditor,
                     "Deferred focusRequest before window attachment did not focus ComposerNSTextView")
        print("PASS unmarkText sync, marked-text submit clear, and deferred window-attach focus")

        // Regression: SwiftUI sizeThatFits probes at narrow widths (e.g. 112pt) must NEVER
        // leave the live NSTextContainer stuck at the probe width while bounds stay wide.
        replaceDraft("这是一段非常非常长的测试文本，用来验证 SwiftUI sizeThatFits 探测窄宽度后，原生输入框的 textContainer 宽度不会被污染成窄条，依然按完整输入框宽度正常换行显示。")
        pump(host)
        let liveWidth = editor.bounds.width
        precondition(liveWidth > 400, "Expected wide live composer bounds, got \(liveWidth)")
        _ = editor.measuredContentHeight(forWidth: 112, commitContainerWidth: false)
        let containerWidthAfterProbe = editor.textContainer?.containerSize.width ?? 0
        precondition(abs(containerWidthAfterProbe - liveWidth) <= 0.5,
                     "Narrow sizeThatFits probe clobbered live textContainer width: expected \(liveWidth), got \(containerWidthAfterProbe)")
        print("PASS narrow sizeThatFits probe preserves live textContainer width (\(liveWidth)pt)")

        PaneInteractionProbe.run()
        if inspect {
            replaceDraft("Keep typing 中文🙂 right here while messages arrive")
            preserve(NSRange(location: 12, length: 0), label: "visible native composer")
            for _ in 0..<60 { refresh() }
        }
    }

    @MainActor static func pump(_ host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
    }

    @MainActor static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
