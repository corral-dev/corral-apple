import AppKit
import Observation
import SwiftUI

// Non-rendered row data and optional media service are fixture-only. The table,
// document, Markdown, native text representable and row sizing are production.
struct ChatPromptsCardState: Equatable {}
struct ChatActivityState: Equatable {}
extension EnvironmentValues { @Entry var chatImageLoader: NSObject? = nil }
nonisolated final class ChatImageAttachment: NSTextAttachment {
    var ref: String = ""
    var animatedData: Data? = nil
}

@Observable @MainActor final class BoundaryState {
    var messages: [RichMessage] = []
}

@Observable @MainActor final class FallbackRowsState {
    var rows: [MacConversationRow] = []
}

@Observable @MainActor final class RevealRenderState {
    var mediaAvailable = false
    var mediaGeneration = 0
}

@Observable @MainActor final class GrowthState {
    var expanded = false
    var mediaAvailable = false
    var mediaGeneration = 0
}

@Observable @MainActor final class PrependBatchState {
    var messages: [RichMessage] = []
    var prepSettled = false
}

@Observable @MainActor final class FailedRetryCycleState {
    var failed = true
}

@Observable @MainActor final class ImageMediaBubbleState {
    var rows: [MacConversationRow] = []
    var messages: [RichMessage] = []
    var mediaRevisions: [Int: Int] = [:]
    var imageLoaded = false
    var hoverTick = 0
}

private struct BoundaryScreen: View {
    let state: BoundaryState
    let owner: NSObject

    var body: some View {
        // A persistent non-text header keeps isFirst=false for the target even
        // when it gains/loses its preceding text container.
        let rows = [MacConversationRow(id: "header", value: .earlierHistory(isLoading: false))]
            + state.messages.map {
                MacConversationRow(id: "message-\($0.seq)", value: .timeline(.message($0), separator: nil, gap: 0))
            }
        MacConversationTable(rows: rows,
                             renderKey: .init(interfaceScale: 1, sessionTextScale: 1, colorScheme: .dark,
                                              runtimeID: nil, document: ObjectIdentifier(owner)),
                             rowContent: { row in
            if case .timeline(.message(let message), _, _) = row.value {
                return AnyView(SelectableAttributedText(attributed: ChatMarkdown.attributed(message.text ?? ""))
                    .environment(\.macMessageSelectionID, message.seq))
            }
            return AnyView(Color.clear.frame(height: 8))
        }, insets: EdgeInsets(), scrollToLatestRequest: 0, scrollToMessageID: .constant(nil),
                             onLoadEarlier: nil, onFollowChange: { _ in })
            .modifier(MacConversationTextSelection(identity: ObjectIdentifier(owner), messages: state.messages))
    }
}

@main struct BoundaryProbe {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for width in [420.0, 760] {
            let state = BoundaryState(), owner = NSObject()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: BoundaryScreen(state: state, owner: owner))
            window.contentView = host
            window.orderBack(nil)
            let before = RichMessage(seq: 1, text: "Earlier message.", role: "user")
            let target = RichMessage(seq: 2, text: "**Bold 中文 lead**\n\nBody text wraps with a final readable line.\n\n最后一行必须完整显示。", role: "assistant")
            let after = RichMessage(seq: 3, text: "Later message.", role: "user")
            for messages in [[target], [target, after], [before, target, after], [before, target], [target]] {
                state.messages = messages
                for _ in 0..<3 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                    host.layoutSubtreeIfNeeded()
                    let texts = descendants(host).compactMap { $0 as? NSTextView }.filter { !$0.visibleRect.isEmpty }
                    precondition(!texts.isEmpty, "Table rendered no native text")
                    for view in texts {
                        guard let layout = view.layoutManager, let container = view.textContainer else {
                            preconditionFailure("Table lost its native text network")
                        }
                        layout.ensureLayout(for: container)
                        let used = layout.usedRect(for: container).maxY
                        precondition(ceil(used) == view.bounds.height,
                                     "Cached row clips or pads text: used=\(used), frame=\(view.bounds), width=\(width)")
                    }
                }
            }
            window.close()
        }
        checkRowCellResizePreservesContainerWidth()
        checkNativeTailAfterDocumentPreparation()
        checkFallbackRowAdoptsDocumentTextWhenPrepared()
        checkNativeRowSelfHealsAfterDetachAndResize()
        checkHiddenRenderChangeReloadsOnReveal()
        checkMediaPrepareRetriesWhenMediaBecomesAvailable()
        checkFallbackRowGrowthUpdatesTableHeightWithoutOverlap()
        checkPrependBatchesKeepRowViewsAlignedWithTableRects()
        checkReusedEquatableFallbackRowHealsStolenTextView()
        checkPooledFallbackRowObservableUpdateCannotStealVisibleTextView()
        print("PASS production table boundary-cache transitions: append, prepend, tail removal, history eviction, resize container width, fallback adoption, native self-heal, hidden render-change reveal, media-ready retry, fallback live-height growth without overlap, multi-batch prepend row-view alignment, reused equatable fallback RowCell self-heal, and pooled fallback observable update cannot steal visible textView")
    }

    @MainActor static func checkRowCellResizePreservesContainerWidth() {
        let paragraph = """
        对，特意做了浅色和深色双套实机/真窗截图，并在 README 里用了 GitHub 原生支持的 HTML `<picture>` + `prefers-color-scheme` 媒体查询：

        ```html
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-terminal-dark.png">
        </picture>
        ```

        1. **双套原生渲染抓图**：Mac 端和 iPhone 端都在每次抓图时分别生成了 `-light.png` 和 `-dark.png` 两套真实截图。
        """
        let text = String(repeating: paragraph + "\n\n", count: 6)
        let owner = NSObject()
        let doc = MacConversationTextDocument()
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1.0)
        let style = MacConversationTextDocument.Style(font: font, foreground: .white, userForeground: .white, isDark: true)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 2, text: text, isUser: false)], style: style) { src in
            let att = ChatMarkdown.attributed(src.text)
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(att))
            mutable.addAttribute(.font, value: font, range: NSRange(location: 0, length: mutable.length))
            ChatMarkdownDecorator.applyInPlaceStyles(to: mutable, source: att, bodyFont: font, isUser: false)
            ChatMarkdownDecorator.insertCodeCardHeaders(into: mutable)
            return mutable
        }
        let msg = RichMessage(seq: 2, text: text, role: "assistant")
        let rows = [MacConversationRow(id: "m2", value: .timeline(.message(msg), separator: nil, gap: 0), nativeMessage: nil)]
        let rkey = MacConversationRenderKey(
            interfaceScale: 1, sessionTextScale: 1, colorScheme: .dark,
            runtimeID: "antigravity", document: ObjectIdentifier(doc)
        )
        let scroller = MacConversationScroller(
            rows: rows, renderKey: rkey,
            rowContent: { _ in
                AnyView(
                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 8) {
                            SelectableAttributedText(
                                attributed: ChatMarkdown.attributed(text),
                                fontStyle: .bubbleBody,
                                sourceMarkdown: text,
                                isUserBubble: false,
                                hugWidth: false
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .environment(\.macMessageSelectionID, 2)
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.gray.opacity(0.2))
                                .frame(width: 200, height: 140)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(width: 24, height: 24)
                    }
                )
            },
            prepSettled: true,
            scrollToLatestRequest: 0,
            scrollToMessageID: .constant(nil)
        ).environment(\.macConversationTextDocument, doc)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ChatScreen {
            scroller
        } composer: {
            Color.gray.frame(height: 110)
        })
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let table = descendants(host).compactMap({ $0 as? NSTableView }).first,
              let scroll = table.enclosingScrollView else { preconditionFailure("No conversation table") }
        func checkTail() {
            let last = table.rect(ofRow: table.numberOfRows - 1)
            let end = table.convert(last, to: nil).minY
            let composerTop = host.convert(host.bounds, to: nil).minY + 110
            print("tail", end, "composer", composerTop, "row", last, "clip", scroll.contentView.bounds, "insets", scroll.contentInsets)
            precondition(end >= composerTop - 1, "Last row is underneath the composer")
        }
        checkTail()
        window.setContentSize(NSSize(width: 960, height: 700))
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        checkTail()
        let textViews = descendants(host).compactMap { $0 as? MacDirectMessageTextView }
        precondition(!textViews.isEmpty, "Missing MacDirectMessageTextView after resize")
        for tv in textViews {
            let cw = tv.textContainer?.size.width ?? 0
            precondition(tv.bounds.width > 500 && abs(cw - tv.bounds.width) <= 0.5,
                         "Speculative probe corrupted mounted textContainer width: container=\(cw), bounds=\(tv.bounds)")
            precondition(tv.layer?.drawsAsynchronously != true,
                         "NSTextView must not enable drawsAsynchronously (loses dark NSAppearance)")
            precondition(tv.layerContentsRedrawPolicy != .onSetNeedsDisplay,
                         "NSTextView must not suppress resize redraws via .onSetNeedsDisplay")
        }
    }

    @MainActor static func checkNativeTailAfterDocumentPreparation() {
        let doc = MacConversationTextDocument()
        let owner = NSObject()
        let text = String(repeating: "提交与交付：测试已经完成，检查窄分栏下的换行。\n", count: 48) + "最后一行"
        let message = RichMessage(seq: 7, text: text, role: "assistant")
        let descriptor = MacNativeMessageDescriptor(seq: 7, isUser: false, copySource: text,
            separatorLabel: nil, separatorAccessibilityLabel: nil, gap: 0, isStreaming: false, copyAlwaysVisible: false)
        let row = MacConversationRow(id: "m7", value: .timeline(.message(message), separator: nil, gap: 0),
                                      nativeMessage: descriptor)
        let key = MacConversationRenderKey(interfaceScale: 1, sessionTextScale: 1, colorScheme: .dark,
                                            runtimeID: "antigravity", document: ObjectIdentifier(doc))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func mount() -> NSView {
            let host = NSHostingView(rootView: ChatScreen {
                MacConversationScroller(rows: [row], renderKey: key,
                    rowContent: { _ in AnyView(Color.clear.frame(height: 560)) },
                    prepSettled: true, scrollToLatestRequest: 0, scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil).environment(\.macConversationTextDocument, doc)
            } composer: { Color.gray.frame(height: 96) })
            window.contentView = host
            window.orderBack(nil)
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            return host
        }
        // A cold pane can cache a fallback row before its native text is ready.
        _ = mount()
        window.contentView = nil
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1)
        let style = MacConversationTextDocument.Style(font: font, foreground: .white, userForeground: .white, isDark: true)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 7, text: text, isUser: false)], style: style) {
            NSAttributedString(string: $0.text, attributes: [.font: font])
        }
        let host = mount()
        guard let view = descendants(host).compactMap({ $0 as? MacDirectMessageTextView }).first,
              let table = view.enclosingScrollView?.documentView as? NSTableView else {
            preconditionFailure("Missing native assistant row")
        }
        guard let scroll = table.enclosingScrollView else { preconditionFailure("Missing native scroller") }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(clip)
        var limit = clip.bounds
        limit.origin.y = table.frame.maxY
        clip.scroll(to: clip.constrainBoundsRect(limit).origin)
        scroll.reflectScrolledClipView(clip)
        host.layoutSubtreeIfNeeded()
        let bottom = view.convert(view.bounds, to: nil).minY
        print("native last line", bottom, "row height", table.rect(ofRow: 0).height, "text height", view.bounds.height)
        precondition(bottom >= 96 && bottom < 140, "Native text extends underneath the composer")
    }

    @MainActor static func renderedInkPixels(in view: NSView) -> Int {
        guard view.bounds.width > 1, view.bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        var ink = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.alphaComponent > 0.1 && (c.redComponent < 0.85 || c.greenComponent < 0.85 || c.blueComponent < 0.85) {
                    ink += 1
                }
            }
        }
        return ink
    }

    /// Regression (2026-12-13): A fallback `RowCell` mounted before `document`
    /// prepared `selectionID` must adopt the document's `NSTextView` once ready
    /// instead of keeping an empty standalone view while reporting full height.
    @MainActor static func checkFallbackRowAdoptsDocumentTextWhenPrepared() {
        let doc = MacConversationTextDocument()
        let owner = NSObject()
        let box = FallbackRowsState()
        let longText = String(repeating: "已完成本次会话的 `doc-update`，将跨项目可复用的踩坑提升至全局共享文档。\n\n", count: 32)
        let emptyMsg = RichMessage(seq: 147, text: "", role: "assistant")
        let fullMsg = RichMessage(seq: 147, text: longText, role: "assistant")
        box.rows = [MacConversationRow(id: "message-147", value: .timeline(.message(emptyMsg), separator: nil, gap: 8), nativeMessage: nil)]
        let key = MacConversationRenderKey(interfaceScale: 1.2, sessionTextScale: 1, colorScheme: .light,
                                           runtimeID: "antigravity", document: ObjectIdentifier(doc))
        struct Screen: View {
            let box: FallbackRowsState
            let key: MacConversationRenderKey
            let doc: MacConversationTextDocument
            var body: some View {
                MacConversationScroller(
                    rows: box.rows,
                    renderKey: key,
                    rowContent: { row in
                        if case .timeline(.message(let m), _, let gap) = row.value {
                            return AnyView(
                                SelectableAttributedText(attributed: ChatMarkdown.attributed(m.text ?? ""), hugWidth: false)
                                    .environment(\.macMessageSelectionID, m.seq)
                                    .padding(.top, gap)
                            )
                        }
                        return AnyView(EmptyView())
                    },
                    prepSettled: true,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil
                )
                .background(Color.white)
                .environment(\.interfaceScale, 1.2)
                .environment(\.macConversationTextDocument, doc)
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 557, height: 860),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Screen(box: box, key: key, doc: doc))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1.2)
        let style = MacConversationTextDocument.Style(font: font, foreground: .black, userForeground: .black, isDark: false)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 147, text: longText, isUser: false)], style: style) { src in
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(ChatMarkdown.attributed(src.text)))
            mutable.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        box.rows = [MacConversationRow(id: "message-147", value: .timeline(.message(fullMsg), separator: nil, gap: 8), nativeMessage: nil)]
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let tv = descendants(host).compactMap({ $0 as? MacDirectMessageTextView }).first else {
            preconditionFailure("Missing MacDirectMessageTextView in fallback RowCell")
        }
        precondition(tv.textContainer === doc.container(for: 147), "Fallback RowCell stayed on empty standalone engine after document became ready")
        precondition(tv.layoutManager?.backgroundLayoutEnabled == false, "MacSingleTextEngine must disable backgroundLayoutEnabled")
        let ink557 = renderedInkPixels(in: tv)
        precondition(ink557 > 1000, "Fallback RowCell painted blank pixels at 557pt: ink=\(ink557)")
        window.setContentSize(NSSize(width: 485, height: 860))
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let ink485 = renderedInkPixels(in: tv)
        precondition(ink485 > 1000, "Fallback RowCell painted blank pixels after resize to 485pt: ink=\(ink485)")
    }

    /// Regression (2026-12-13): A live `MacMessageRowCell` whose text view was
    /// detached must self-heal in `layout()` instead of staying blank across resizes.
    @MainActor static func checkNativeRowSelfHealsAfterDetachAndResize() {
        let doc = MacConversationTextDocument()
        let owner = NSObject()
        let longText = String(repeating: "已完成本次会话的 `doc-update`，并同步更新相关文档与测试验证。\n\n", count: 32)
        let msg = RichMessage(seq: 147, text: longText, role: "assistant")
        let descriptor = MacNativeMessageDescriptor(seq: 147, isUser: false, copySource: longText,
                                                    separatorLabel: nil, separatorAccessibilityLabel: nil,
                                                    gap: 8, isStreaming: false, copyAlwaysVisible: false)
        let row = MacConversationRow(id: "message-147", value: .timeline(.message(msg), separator: nil, gap: 8), nativeMessage: descriptor)
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1.2)
        let style = MacConversationTextDocument.Style(font: font, foreground: .black, userForeground: .black, isDark: false)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 147, text: longText, isUser: false)], style: style) { src in
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(ChatMarkdown.attributed(src.text)))
            mutable.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        let key = MacConversationRenderKey(interfaceScale: 1.2, sessionTextScale: 1, colorScheme: .light,
                                           runtimeID: "antigravity", document: ObjectIdentifier(doc))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 557, height: 860),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MacConversationScroller(
            rows: [row], renderKey: key, rowContent: { _ in AnyView(EmptyView()) },
            prepSettled: true, scrollToLatestRequest: 0, scrollToMessageID: .constant(nil), onLoadEarlier: nil
        ).background(Color.white).environment(\.interfaceScale, 1.2).environment(\.macConversationTextDocument, doc))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        // Detach the shared text view via a second mount, then narrow 557 -> 485.
        let rogue = MacMessageTextMount()
        if let tv = doc.textView(for: 147) {
            rogue.attach(tv)
            rogue.releaseTextView()
        }
        window.setContentSize(NSSize(width: 485, height: 860))
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let tv = doc.textView(for: 147) as? MacDirectMessageTextView,
              tv.superview is MacMessageTextMount,
              tv.window === window else {
            preconditionFailure("MacMessageRowCell failed to self-heal detached text view on layout")
        }
        let ink = renderedInkPixels(in: tv)
        precondition(ink > 1000, "MacMessageRowCell stayed blank after detach+resize: ink=\(ink)")
    }

    /// Regression (2026-12-13): A renderKey change while a pane host is hidden
    /// must remeasure and reload realized rows cleanly on reveal.
    @MainActor static func checkHiddenRenderChangeReloadsOnReveal() {
        let doc = MacConversationTextDocument()
        let owner = NSObject()
        let box = RevealRenderState()
        let text = String(repeating: "隐藏面板恢复后必须完整绘制正文，不能停留在空白行。\n\n", count: 20)
        let msg = RichMessage(seq: 10, text: text, role: "assistant")
        let descriptor = MacNativeMessageDescriptor(seq: 10, isUser: false, copySource: text,
                                                    separatorLabel: nil, separatorAccessibilityLabel: nil,
                                                    gap: 8, isStreaming: false, copyAlwaysVisible: false)
        let row = MacConversationRow(id: "message-10", value: .timeline(.message(msg), separator: nil, gap: 8), nativeMessage: descriptor)
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1.0)
        let style = MacConversationTextDocument.Style(font: font, foreground: .black, userForeground: .black, isDark: false)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 10, text: text, isUser: false)], style: style) { src in
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(ChatMarkdown.attributed(src.text)))
            mutable.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        struct Screen: View {
            let box: RevealRenderState
            let row: MacConversationRow
            let doc: MacConversationTextDocument
            var body: some View {
                MacConversationScroller(
                    rows: [row],
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1, sessionTextScale: 1, colorScheme: .light,
                        runtimeID: "antigravity", document: ObjectIdentifier(doc),
                        imageLoader: nil, mediaAvailable: box.mediaAvailable
                    ),
                    rowContent: { _ in AnyView(EmptyView()) },
                    prepSettled: true,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil
                )
                .background(Color.white)
                .environment(\.macConversationTextDocument, doc)
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Screen(box: box, row: row, doc: doc))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        host.isHidden = true
        box.mediaAvailable = true
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        host.isHidden = false
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let tv = doc.textView(for: 10) as? MacDirectMessageTextView,
              tv.superview is MacMessageTextMount,
              tv.window === window else {
            preconditionFailure("Hidden renderKey change left row unmounted on reveal")
        }
        let ink = renderedInkPixels(in: tv)
        precondition(ink > 500, "Hidden renderKey change left row blank on reveal: ink=\(ink)")
    }

    /// Regression (2026-12-13): When a cold-launched pane prepares a native row
    /// before `appModel.client` connects (`mediaAvailable == false`), switching
    /// to connected (`mediaAvailable = true`, `mediaGeneration = 1`) must re-fire
    /// `onPrepareMedia` so inline images load instead of stalling forever.
    @MainActor static func checkMediaPrepareRetriesWhenMediaBecomesAvailable() {
        let doc = MacConversationTextDocument()
        let owner = NSObject()
        let box = RevealRenderState()
        let text = "### 验证图\n![preview](file:///tmp/example.png)"
        let msg = RichMessage(seq: 193, text: text, role: "assistant")
        let descriptor = MacNativeMessageDescriptor(seq: 193, isUser: false, copySource: text,
                                                    separatorLabel: nil, separatorAccessibilityLabel: nil,
                                                    gap: 8, isStreaming: false, copyAlwaysVisible: false)
        let row = MacConversationRow(id: "message-193", value: .timeline(.message(msg), separator: nil, gap: 8), nativeMessage: descriptor)
        let font = Typography.sessionUIFont(.bubbleBody, scale: 1.0)
        let style = MacConversationTextDocument.Style(font: font, foreground: .black, userForeground: .black, isDark: false)
        doc.update(identity: ObjectIdentifier(owner), sources: [.init(id: 193, text: text, isUser: false)], style: style) { src in
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(ChatMarkdown.attributed(src.text)))
            mutable.addAttribute(.foregroundColor, value: NSColor.black, range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        var prepareCalls: [Int] = []
        struct Screen: View {
            let box: RevealRenderState
            let row: MacConversationRow
            let doc: MacConversationTextDocument
            let onPrepare: (Int, String) -> Void
            var body: some View {
                MacConversationScroller(
                    rows: [row],
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1, sessionTextScale: 1, colorScheme: .light,
                        runtimeID: "antigravity", document: ObjectIdentifier(doc),
                        imageLoader: nil,
                        mediaAvailable: box.mediaAvailable,
                        mediaGeneration: box.mediaGeneration
                    ),
                    rowContent: { _ in AnyView(EmptyView()) },
                    prepSettled: true,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil,
                    onPrepareMedia: onPrepare
                )
                .background(Color.white)
                .environment(\.macConversationTextDocument, doc)
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Screen(box: box, row: row, doc: doc) { seq, _ in
            prepareCalls.append(seq)
        })
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let callsBeforeConnect = prepareCalls.count
        precondition(callsBeforeConnect >= 1, "Expected initial prepare call while disconnected")
        box.mediaAvailable = true
        box.mediaGeneration = 1
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        precondition(prepareCalls.count > callsBeforeConnect,
                     "onPrepareMedia did not re-fire after mediaAvailable/mediaGeneration updated: before=\(callsBeforeConnect) after=\(prepareCalls.count)")
    }

    /// Regression (2026-12-13): A SwiftUI fallback `RowCell` (such as a user
    /// bubble with uploaded screenshots) whose live content grows after mount
    /// (even after `renderKey.mediaAvailable` / `mediaGeneration` updates) must
    /// push down subsequent rows with zero overlap.
    @MainActor static func checkFallbackRowGrowthUpdatesTableHeightWithoutOverlap() {
        let state = GrowthState()
        let owner = NSObject()
        let m1 = RichMessage(seq: 200, text: "User screenshot turn", role: "user")
        let m2 = RichMessage(seq: 201, text: "Assistant reply below", role: "assistant")
        let rows = [
            MacConversationRow(id: "message-200", value: .timeline(.message(m1), separator: nil, gap: 8), nativeMessage: nil),
            MacConversationRow(id: "message-201", value: .timeline(.message(m2), separator: nil, gap: 8), nativeMessage: nil),
        ]
        struct GrowingRow: View {
            let state: GrowthState
            var body: some View {
                VStack(alignment: .trailing, spacing: 8) {
                    Text("User screenshot turn")
                    if state.expanded {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.green.opacity(0.3))
                            .frame(width: 240, height: 180)
                    }
                }
                .padding(12)
            }
        }
        struct Screen: View {
            let state: GrowthState
            let rows: [MacConversationRow]
            let owner: NSObject
            var body: some View {
                MacConversationScroller(
                    rows: rows,
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1.2, sessionTextScale: 1, colorScheme: .light,
                        runtimeID: "antigravity", document: ObjectIdentifier(owner),
                        imageLoader: nil,
                        mediaAvailable: state.mediaAvailable,
                        mediaGeneration: state.mediaGeneration
                    ),
                    rowContent: { row in
                        if row.id == "message-200" {
                            return AnyView(GrowingRow(state: state))
                        }
                        return AnyView(Text("Assistant reply below").padding(12))
                    },
                    prepSettled: true,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil
                )
                .background(Color.white)
                .environment(\.interfaceScale, 1.2)
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Screen(state: state, rows: rows, owner: owner))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        guard let table = descendants(host).compactMap({ $0 as? NSTableView }).first else {
            preconditionFailure("Missing NSTableView in overlap regression test")
        }
        let initialHeight = table.rect(ofRow: 0).height
        state.mediaAvailable = true
        state.mediaGeneration = 1
        state.expanded = true
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        }
        let rect0 = table.rect(ofRow: 0)
        let rect1 = table.rect(ofRow: 1)
        precondition(rect0.height >= initialHeight + 170,
                     "Growing fallback RowCell failed to expand table row height: initial=\(initialHeight) after=\(rect0.height)")
        precondition(rect1.minY >= rect0.maxY - 0.5,
                     "Row 1 overlaps grown Row 0: rect0=\(rect0) rect1=\(rect1)")
    }

    /// Regression for 2026-12-13 blank pane (z5g2ag1m) & clipped-bottom composer
    /// overlap (sk2swwv0 / edaa9091): incrementally prepending short or very tall
    /// rows above a tall bottom message must never strand realized NSTableRowViews
    /// away from table.rect(ofRow:) or leave clip.bounds out of sync with contentHeight.
    @MainActor static func checkPrependBatchesKeepRowViewsAlignedWithTableRects() {
        struct PrependScreen: View {
            let state: PrependBatchState
            let owner: NSObject
            let doc: MacConversationTextDocument
            var body: some View {
                let rows = [MacConversationRow(id: "earlier-history", value: .earlierHistory(isLoading: false))]
                    + state.messages.map { m in
                        MacConversationRow(
                            id: "message-\(m.seq)",
                            value: .timeline(.message(m), separator: nil, gap: 8),
                            nativeMessage: MacNativeMessageDescriptor(
                                seq: m.seq, isUser: m.role == "user", copySource: m.text,
                                separatorLabel: nil, separatorAccessibilityLabel: nil,
                                gap: 8, isStreaming: false, copyAlwaysVisible: false
                            )
                        )
                    }
                MacConversationTable(
                    rows: rows,
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1.2, sessionTextScale: 1.0, colorScheme: .light,
                        runtimeID: "antigravity", document: ObjectIdentifier(doc)
                    ),
                    rowContent: { _ in AnyView(Color.clear.frame(height: 44)) },
                    insets: EdgeInsets(top: 0, leading: 0, bottom: 116, trailing: 0),
                    prepSettled: state.prepSettled,
                    documentRevision: doc.layoutRevision,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil,
                    onFollowChange: { _ in }
                )
                .modifier(MacConversationTextSelection(
                    identity: ObjectIdentifier(owner),
                    messages: state.messages,
                    documentOverride: doc
                ))
                .environment(\.interfaceScale, 1.2)
                .environment(\.sessionTextScale, 1.0)
                .environment(\.colorScheme, .light)
            }
        }

        let shortBody = "ok"
        let tallBody = String(repeating: "已完成本轮通知链路性能优化的文档归档与抽升，所有检查通过并保持原貌。\n\n", count: 28)
        let giantBody = String(repeating: "1. INFRA_KNOWLEDGE_BASE.md：修正拥塞控制记录与网关缓存基线，完整校验通过。\n\n", count: 70)

        for (label, prependKind) in [("short-above-tall-z5g", shortBody), ("giant-above-tall-sk2", giantBody)] {
            let state = PrependBatchState()
            let owner = NSObject()
            let doc = MacConversationTextDocument()
            // Start with 5 fast-open bottom messages where the last is tall (~1,100pt).
            state.messages = [
                RichMessage(seq: 135, text: tallBody, role: "assistant"),
                RichMessage(seq: 136, text: "收到", role: "user"),
                RichMessage(seq: 137, text: "好的", role: "assistant"),
                RichMessage(seq: 138, text: "继续", role: "user"),
                RichMessage(seq: 147, text: tallBody, role: "assistant"),
            ]
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 800),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: PrependScreen(state: state, owner: owner, doc: doc))
            window.contentView = host
            window.orderBack(nil)
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            guard let scroll = descendants(host).compactMap({ $0 as? NSScrollView }).first,
                  let table = descendants(host).compactMap({ $0 as? NSTableView }).first else {
                preconditionFailure("\(label): missing scroll/table")
            }

            // Prepend 16 batches of 2 rows just like MacConversationPrepScheduler.
            var nextSeq = 134
            for batch in 0..<16 {
                let m2 = RichMessage(seq: nextSeq, text: batch == 5 ? prependKind : shortBody, role: "assistant")
                nextSeq -= 1
                let m1 = RichMessage(seq: nextSeq, text: shortBody, role: "user")
                nextSeq -= 1
                state.messages.insert(contentsOf: [m1, m2], at: 0)
                if batch == 15 { state.prepSettled = true }
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }

            let lastRow = table.numberOfRows - 1
            guard let rowView = table.rowView(atRow: lastRow, makeIfNecessary: false) else {
                preconditionFailure("\(label): last rowView missing (blank pane!)")
            }
            let expectedRect = table.rect(ofRow: lastRow)
            let yDrift = abs(rowView.frame.minY - expectedRect.minY)
            precondition(yDrift <= 0.5,
                         "\(label): realized NSTableRowView drifted from table.rect(ofRow:) by \(yDrift)pt (rowView=\(rowView.frame) tableRect=\(expectedRect))")
            let clip = scroll.contentView
            let readingMaxY = clip.bounds.minY + scroll.contentInsets.top + (clip.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom)
            let bottomGap = abs(expectedRect.maxY - readingMaxY)
            precondition(bottomGap <= 1.0,
                         "\(label): bottom row misaligned with reading viewport above composer (expectedMaxY=\(expectedRect.maxY) readingMaxY=\(readingMaxY))")
            let tv = descendants(rowView).compactMap { $0 as? MacDirectMessageTextView }.first
            precondition(tv != nil && !(tv!.visibleRect.isEmpty),
                         "\(label): last message text view has empty visibleRect (blank pane!)")
        }
    }

    /// Regression for 2026-12-13 empty green failed-user bubble:
    /// `.failed` (RowCell #1) -> Retry `.pending` (MacMessageRowCell steals shared NSTextView)
    /// -> `.failed` again (AppKit dequeues pooled RowCell #1 whose `Equatable` SwiftUI body
    /// short-circuits `updateNSView`). `MacMessageTextMount` must self-heal on re-entry.
    @MainActor static func checkReusedEquatableFallbackRowHealsStolenTextView() {
        struct EquatableFailedBubble: View, Equatable {
            let text: String
            let seq: Int
            var body: some View {
                VStack(alignment: .trailing, spacing: 4) {
                    SelectableAttributedText(
                        attributed: ChatMarkdown.attributed(text),
                        foreground: Color.black,
                        tint: Color.black,
                        fontStyle: .bubbleBody,
                        maxHeight: nil,
                        isUserBubble: true,
                        hugWidth: true
                    )
                    .frame(maxWidth: nil, alignment: .trailing)
                    .environment(\.macMessageSelectionID, seq)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.green.opacity(0.25))
                    Text("Not sent Retry")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        struct RetryCycleScreen: View {
            let state: FailedRetryCycleState
            let owner: NSObject
            let doc: MacConversationTextDocument
            let text = "那个电热毯我在米家 App 里面重新配对了，你重新拉一下设备，然后再测试一下看看。"
            var body: some View {
                let msg = RichMessage(seq: -8, text: text, role: "user")
                let desc: MacNativeMessageDescriptor? = state.failed ? nil : MacNativeMessageDescriptor(
                    seq: -8, isUser: true, copySource: text, separatorLabel: "15:38",
                    separatorAccessibilityLabel: "15:38", gap: 8, isStreaming: false, copyAlwaysVisible: false
                )
                let rows = [
                    MacConversationRow(
                        id: "message--8",
                        value: .timeline(.message(msg), separator: Date(timeIntervalSince1970: 1700000000), gap: 8),
                        nativeMessage: desc
                    )
                ]
                MacConversationTable(
                    rows: rows,
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1.2, sessionTextScale: 1.0, colorScheme: .light,
                        runtimeID: "antigravity", document: ObjectIdentifier(doc)
                    ),
                    rowContent: { _ in AnyView(EquatableFailedBubble(text: text, seq: -8)) },
                    insets: EdgeInsets(top: 0, leading: 0, bottom: 116, trailing: 0),
                    prepSettled: true,
                    documentRevision: doc.layoutRevision,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil,
                    onFollowChange: { _ in }
                )
                .modifier(MacConversationTextSelection(
                    identity: ObjectIdentifier(owner),
                    messages: [msg],
                    documentOverride: doc
                ))
                .environment(\.interfaceScale, 1.2)
                .environment(\.sessionTextScale, 1.0)
                .environment(\.colorScheme, .light)
            }
        }

        let state = FailedRetryCycleState(), owner = NSObject(), doc = MacConversationTextDocument()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: RetryCycleScreen(state: state, owner: owner, doc: doc))
        window.contentView = host
        window.orderBack(nil)
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard let table = descendants(host).compactMap({ $0 as? NSTableView }).first,
              let firstCell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) else {
            preconditionFailure("Missing initial failed RowCell")
        }
        // Retry (.pending) -> native cell borrows document.textView(for: -8)
        state.failed = false
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        // Second fail (.failed) -> AppKit dequeues pooled RowCell #1 whose Equatable body skips updateNSView
        state.failed = true
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard let secondCell = table.view(atColumn: 0, row: 0, makeIfNecessary: false),
              let mount = descendants(secondCell).compactMap({ $0 as? MacMessageTextMount }).first,
              let tv = doc.textView(for: -8) else {
            preconditionFailure("Missing reused RowCell / mount / document text view after retry failure")
        }
        precondition(secondCell === firstCell, "Expected AppKit to reuse the pooled RowCell")
        precondition(mount.textView === tv && tv.superview === mount && tv.window != nil,
                     "Reused Equatable RowCell failed to re-attach stolen NSTextView: mount.tv=\(mount.textView != nil) subviews=\(mount.subviews.count) hasWin=\(tv.window != nil)")
        precondition(tv.bounds.width > 100 && tv.bounds.height > 10,
                     "Recovered NSTextView has collapsed bounds: \(tv.bounds)")
    }

    /// Regression for 2026-12-13 empty text in green user bubble with image:
    /// When a fallback RowCell with an image reloads (`mediaRevision: 0 -> 1`),
    /// NSTableView replaces RowCell #1 with RowCell #2 and parks RowCell #1 in
    /// the reuse pool (`window == nil`). An `@Observable` tick (image loader or
    /// hover state) delivered to the pooled RowCell #1 must NEVER let its
    /// offscreen `MacMessageTextMount` steal the shared `NSTextView` out of the
    /// live on-screen RowCell #2.
    @MainActor static func checkPooledFallbackRowObservableUpdateCannotStealVisibleTextView() {
        struct EquatableImageBubble: View, Equatable {
            let text: String
            let seq: Int
            let mediaRevision: Int
            let imageLoaded: Bool
            var body: some View {
                VStack(alignment: .trailing, spacing: 8) {
                    SelectableAttributedText(
                        attributed: ChatMarkdown.attributed(text),
                        foreground: Color.black,
                        tint: Color.black,
                        fontStyle: .bubbleBody,
                        maxHeight: nil,
                        isUserBubble: true,
                        hugWidth: true
                    )
                    .frame(maxWidth: nil, alignment: .trailing)
                    .environment(\.macMessageSelectionID, seq)
                    if imageLoaded {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.blue.opacity(0.4))
                            .frame(width: 220, height: 150)
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.2))
                            .frame(width: 220, height: 40)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.green.opacity(0.25))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        struct ImageBubbleScreen: View {
            let media: ImageMediaBubbleState
            let owner: NSObject
            let doc: MacConversationTextDocument
            var body: some View {
                MacConversationTable(
                    rows: media.rows,
                    renderKey: MacConversationRenderKey(
                        interfaceScale: 1.2, sessionTextScale: 1.0, colorScheme: .light,
                        runtimeID: "pi", document: ObjectIdentifier(doc)
                    ),
                    rowContent: { row in
                        switch row.value {
                        case .timeline(.message(let m), _, _):
                            return AnyView(EquatableImageBubble(
                                text: m.text ?? "",
                                seq: m.seq,
                                mediaRevision: row.mediaRevision,
                                imageLoaded: media.imageLoaded || m.seq < 0
                            ))
                        case .timeline(.toolGroup(_, _, let tools), _, _):
                            return AnyView(Text("Agent activity \(tools.count) tools").frame(height: 28))
                        case .activity:
                            return AnyView(Text("Working...").frame(height: 24))
                        default:
                            return AnyView(EmptyView())
                        }
                    },
                    insets: EdgeInsets(top: 0, leading: 0, bottom: 116, trailing: 0),
                    prepSettled: true,
                    documentRevision: doc.layoutRevision,
                    scrollToLatestRequest: 0,
                    scrollToMessageID: .constant(nil),
                    onLoadEarlier: nil,
                    onFollowChange: { _ in }
                )
                .modifier(MacConversationTextSelection(
                    identity: ObjectIdentifier(owner),
                    messages: media.messages,
                    documentOverride: doc,
                    mediaRevisions: media.mediaRevisions
                ))
                .environment(\.interfaceScale, 1.2)
                .environment(\.sessionTextScale, 1.0)
                .environment(\.colorScheme, .light)
            }
        }

        let text = "我在网上看到有人用astra模型做这种游戏出来 看得我心痒痒 但是我压根一点都没做过游戏，怎么写提示词，怎么优化资源占用，怎么做美术，哪里找素材，怎么做策划都不懂。你觉得我有戏吗？"
        let sep = Date(timeIntervalSince1970: 1700000000)
        let localMsg = RichMessage(seq: -1, text: text, role: "user")
        let officialMsg = RichMessage(seq: 1, text: text, role: "user")
        func makeTool(_ idx: Int) -> ToolCall {
            ToolCall(id: "t\(idx)")
        }
        let media = ImageMediaBubbleState(), owner = NSObject(), doc = MacConversationTextDocument()
        // Step 1: local echo (-1) + activity
        media.messages = [localMsg]
        media.rows = [
            MacConversationRow(id: "message--1", value: .timeline(.message(localMsg), separator: sep, gap: 8), mediaRevision: 0, nativeMessage: nil),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: ImageBubbleScreen(media: media, owner: owner, doc: doc))
        window.contentView = host
        window.orderBack(nil)

        func pump(_ label: String, expectedSeq: Int) {
            for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            guard let table = descendants(host).compactMap({ $0 as? NSTableView }).first,
                  let liveCell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) else {
                preconditionFailure("[\(label)] Missing live RowCell at row 0")
            }
            let mounts = descendants(liveCell).compactMap { $0 as? MacMessageTextMount }
            guard let mount = mounts.first, let tv = doc.textView(for: expectedSeq) else {
                preconditionFailure("[\(label)] Missing mount(\(mounts.count)) or doc tv for seq \(expectedSeq)")
            }
            precondition(mount.textView === tv && tv.superview === mount && tv.window === window,
                         "[\(label)] Visible image RowCell lost its NSTextView! mount.tv=\(mount.textView != nil) superIsMount=\(tv.superview === mount) win=\(tv.window === window)")
            precondition(tv.bounds.width > 100 && tv.bounds.height > 10,
                         "[\(label)] Visible image RowCell NSTextView has collapsed bounds: \(tv.bounds)")
            // Also prove an offscreen or hidden sibling mount cannot steal the live textView.
            let hiddenMount = MacMessageTextMount(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
            hiddenMount.attach(tv)
            precondition(mount.textView === tv && tv.superview === mount && tv.window === window,
                         "[\(label)] Offscreen MacMessageTextMount stole NSTextView from visible mount!")
            let hiddenInWindow = MacMessageTextMount(frame: NSRect(x: 0, y: 0, width: 300, height: 60))
            hiddenInWindow.isHidden = true
            window.contentView?.addSubview(hiddenInWindow)
            hiddenInWindow.attach(tv)
            hiddenInWindow.removeFromSuperview()
            precondition(mount.textView === tv && tv.superview === mount && tv.window === window,
                         "[\(label)] Hidden in-window MacMessageTextMount stole NSTextView from visible mount!")
            // Verify actual rendered dark-ink glyphs inside the text mount bitmap.
            if let rep = mount.bitmapImageRepForCachingDisplay(in: mount.bounds) {
                mount.cacheDisplay(in: mount.bounds, to: rep)
                var inkPixels = 0
                for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                    for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                        if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                           color.alphaComponent > 0.25,
                           color.redComponent < 0.5 && color.greenComponent < 0.5 && color.blueComponent < 0.5 {
                            inkPixels += 1
                        }
                    }
                }
                precondition(inkPixels > 20, "[\(label)] Image RowCell MacMessageTextMount drew blank pixels (ink=\(inkPixels))")
            }
        }

        pump("step1-local-echo", expectedSeq: -1)
        // Step 2: official msg (seq=1, mediaRevision=0) + activity
        media.messages = [officialMsg]
        media.mediaRevisions = [1: 0]
        media.rows = [
            MacConversationRow(id: "message-1", value: .timeline(.message(officialMsg), separator: sep, gap: 8), mediaRevision: 0, nativeMessage: nil),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        pump("step2-official-loading", expectedSeq: 1)
        // Step 3: image finishes loading (mediaRevision: 0 -> 1)
        media.imageLoaded = true
        media.mediaRevisions = [1: 1]
        media.rows = [
            MacConversationRow(id: "message-1", value: .timeline(.message(officialMsg), separator: sep, gap: 8), mediaRevision: 1, nativeMessage: nil),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        pump("step3-image-loaded", expectedSeq: 1)
        // Step 4: tools-2 inserted between message-1 and activity -> triggers table.reloadData()!
        media.rows = [
            MacConversationRow(id: "message-1", value: .timeline(.message(officialMsg), separator: sep, gap: 8), mediaRevision: 1, nativeMessage: nil),
            MacConversationRow(id: "tools-2", value: .timeline(.toolGroup(id: 2, sourceSeqs: [2], tools: [makeTool(1)]), separator: nil, gap: 4)),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        pump("step4-tools-inserted", expectedSeq: 1)
        // Step 5: tools-2 grows to 2 tools -> reloadData(forRowIndexes: [1])
        media.rows = [
            MacConversationRow(id: "message-1", value: .timeline(.message(officialMsg), separator: sep, gap: 8), mediaRevision: 1, nativeMessage: nil),
            MacConversationRow(id: "tools-2", value: .timeline(.toolGroup(id: 2, sourceSeqs: [2, 3], tools: [makeTool(1), makeTool(2)]), separator: nil, gap: 4)),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        pump("step5-tools-2", expectedSeq: 1)
        // Step 6: tools-2 grows to 3 tools -> reloadData(forRowIndexes: [1])
        media.rows = [
            MacConversationRow(id: "message-1", value: .timeline(.message(officialMsg), separator: sep, gap: 8), mediaRevision: 1, nativeMessage: nil),
            MacConversationRow(id: "tools-2", value: .timeline(.toolGroup(id: 2, sourceSeqs: [2, 3, 4], tools: [makeTool(1), makeTool(2), makeTool(3)]), separator: nil, gap: 4)),
            MacConversationRow(id: "activity", value: .activity(ChatActivityState())),
        ]
        pump("step6-tools-3", expectedSeq: 1)
    }

    @MainActor static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
