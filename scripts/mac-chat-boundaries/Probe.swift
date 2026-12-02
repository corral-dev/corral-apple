import AppKit
import Observation
import SwiftUI

// Non-rendered row data and optional media service are fixture-only. The table,
// document, Markdown, native text representable and row sizing are production.
struct ChatPromptsCardState: Equatable {}
struct ChatActivityState: Equatable {}
extension EnvironmentValues { @Entry var chatImageLoader: NSObject? = nil }

@Observable @MainActor final class BoundaryState {
    var messages: [RichMessage] = []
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
            window.orderFront(nil)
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
        print("PASS production table boundary-cache transitions: append, prepend, tail removal, history eviction, and resize container width")
    }

    @MainActor static func checkRowCellResizePreservesContainerWidth() {
        let text = """
        对，特意做了浅色和深色双套实机/真窗截图，并在 README 里用了 GitHub 原生支持的 HTML `<picture>` + `prefers-color-scheme` 媒体查询：

        ```html
        <picture>
          <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-terminal-dark.png">
        </picture>
        ```

        1. **双套原生渲染抓图**：Mac 端和 iPhone 端都在每次抓图时分别生成了 `-light.png` 和 `-dark.png` 两套真实截图。
        """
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
        let host = NSHostingView(rootView: scroller)
        window.contentView = host
        window.orderFront(nil)
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        window.setContentSize(NSSize(width: 960, height: 700))
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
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

    @MainActor static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
