import AppKit
import Observation
import SwiftUI

struct ChatPromptsCardState: Equatable {}
enum ConversationTimelineItem: Equatable, Identifiable {
    case message(RichMessage)
    case toolGroup(id: Int, sourceSeqs: [Int], tools: [ToolCall])

    var id: String {
        switch self {
        case .message(let message): "message-\(message.seq)"
        case .toolGroup(let id, _, _): "tools-\(id)"
        }
    }
}
struct ChatActivityState: Equatable {}
extension EnvironmentValues {
    @Entry var chatImageLoader: ChatImageLoader? = nil
    @Entry var chatFileLoader: ChatFileLoader? = nil
}

final class ChatImageLoader {
    final class Diagrams {
        func revision(text: String, dark: Bool) -> Int { 0 }
        func prepare(text: String, dark: Bool) async {}
    }
    let diagrams = Diagrams()
    func rendered(text: String, dark: Bool, seq: Int) -> AttributedString? { nil }
    func prepareImages(in text: String, seq: Int) async {}
}
enum ChatImageReferenceCache {
    static func references(in text: String) -> [ChatImageReference] { [] }
}
struct MessageImagesView: View {
    let seq: Int
    let references: [ChatImageReference]
    let isUser: Bool
    var userForeground: Color = Palette.userBubbleForeground
    var body: some View { EmptyView() }
}
struct LocalEchoImagesView: View {
    let payloads: [Data]
    let isUser: Bool
    var body: some View { EmptyView() }
}
final class ChatFileLoader {
    func open(seq: Int, link: ChatFileLink) {}
}
struct MessageFileAttachmentsView: View {
    let seq: Int
    let localFiles: [LocalFileAttachment]
    let hostFilePaths: [String]
    let isUser: Bool
    let userForeground: Color
    var body: some View { EmptyView() }
}

@MainActor
private func nativeDescriptor(for message: RichMessage, separator: String? = nil, gap: CGFloat = 0) -> MacNativeMessageDescriptor? {
    guard let body = message.chatBodyText, !body.allSatisfy(\.isWhitespace) else { return nil }
    let isUser = message.role.lowercased() == "user"
    let isFailedUser = isUser && (message.delivery == .failed || message.delivery == .needsReview)
    guard !isFailedUser else { return nil }
    return MacNativeMessageDescriptor(
        seq: message.seq,
        isUser: isUser,
        copySource: body,
        separatorLabel: separator,
        separatorAccessibilityLabel: separator,
        gap: gap,
        isStreaming: false,
        copyAlwaysVisible: false
    )
}

private struct HoverScreen: View {
    let messages: [RichMessage]
    let owner: NSObject

    var rows: [MacConversationRow] {
        var result: [MacConversationRow] = []
        for (idx, msg) in messages.enumerated() {
            let sep = (idx % 4 == 0 && idx > 0) ? "17:\(String(format: "%02d", idx))" : nil
            let gap: CGFloat = sep != nil ? 12 : 4
            result.append(MacConversationRow(
                id: "message-\(msg.seq)",
                value: .timeline(.message(msg), separator: sep != nil ? Date() : nil, gap: gap),
                nativeMessage: nativeDescriptor(for: msg, separator: sep, gap: gap)
            ))
            if msg.role == "assistant" {
                result.append(MacConversationRow(
                    id: "tools-\(msg.seq)",
                    value: .timeline(.toolGroup(id: msg.seq, sourceSeqs: [msg.seq], tools: [ToolCall(id: "bash-\(msg.seq)")]),
                                     separator: nil, gap: 2)
                ))
            }
        }
        return result
    }

    var body: some View {
        MacConversationScroller(
            rows: rows,
            renderKey: .init(
                interfaceScale: 1.0,
                sessionTextScale: 1.0,
                colorScheme: .light,
                runtimeID: nil,
                document: ObjectIdentifier(owner)
            ),
            rowContent: { row in
                switch row.value {
                case .timeline(.message(let message), _, let gap):
                    return AnyView(
                        MessageBubbleView(
                            message: message,
                            interfaceScale: 1.0,
                            sessionTextScale: 1.0,
                            colorScheme: .light,
                            bubbleTextCap: nil,
                            selectionDocumentID: ObjectIdentifier(owner)
                        )
                        .padding(.top, gap)
                    )
                case .timeline(.toolGroup(_, let seqs, let tools), _, let gap):
                    return AnyView(
                        ToolActivityView(
                            tools: tools,
                            sourceSeqs: seqs,
                            runtimeID: nil,
                            interfaceScale: 1.0,
                            sessionTextScale: 1.0,
                            colorScheme: .light
                        )
                        .padding(.top, gap)
                    )
                default:
                    return AnyView(EmptyView())
                }
            },
            prepSettled: true,
            scrollToLatestRequest: 0,
            scrollToMessageID: .constant(nil),
            onLoadEarlier: nil
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.gray.opacity(0.1).frame(height: 44)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.gray.opacity(0.1).frame(height: 92)
        }
        .modifier(MacConversationTextSelection(identity: ObjectIdentifier(owner), messages: messages))
    }
}

@MainActor
private func pump(_ seconds: TimeInterval = 0.03) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }
}

@MainActor
private func descendants(_ root: NSView) -> [NSView] {
    var out = [root]
    for sub in root.subviews {
        out.append(contentsOf: descendants(sub))
    }
    return out
}

@main
struct HoverCopyProbe {
    @MainActor
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)

        var messages: [RichMessage] = []
        for i in 1...24 {
            if i == 10 {
                // Fallback SwiftUI RowCell (failed user message -> nativeDescriptor == nil)
                messages.append(RichMessage(seq: i, text: "回退 SwiftUI 行消息 #\(i)", role: "user", delivery: .failed, failureDetail: "timeout"))
            } else if i % 3 == 0 {
                // Short right-aligned user bubble
                messages.append(RichMessage(seq: i, text: "可以", role: "user"))
            } else if i == 4 {
                messages.append(RichMessage(
                    seq: i,
                    text: "代码块结尾消息：\n```swift\nlet ok = true\n```",
                    role: "assistant"
                ))
            } else {
                messages.append(RichMessage(
                    seq: i,
                    text: "CorralMac Release 正在编译依赖并链接（阶段 #\(i)），待编译结束后继续跑单测与安装验收。",
                    role: "assistant"
                ))
            }
        }

        let owner = NSObject()
        let host = NSHostingView(rootView: HoverScreen(messages: messages, owner: owner))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        pump(0.12)
        host.layoutSubtreeIfNeeded()
        pump(0.08)

        guard let scroll = descendants(host).compactMap({ $0 as? MacConversationTable.ConversationScrollView }).first,
              let table = scroll.documentView as? MacConversationTable.ConversationTableView,
              let coordinator = scroll.coordinator else {
            fatalError("Failed to locate ConversationScrollView / ConversationTableView / Coordinator")
        }

        func visibleNativeCells() -> [MacConversationTable.MacMessageRowCell] {
            var cells: [MacConversationTable.MacMessageRowCell] = []
            table.enumerateAvailableRowViews { rowView, _ in
                if rowView.numberOfColumns > 0,
                   let cell = rowView.view(atColumn: 0) as? MacConversationTable.MacMessageRowCell {
                    cells.append(cell)
                }
            }
            return cells
        }

        func countVisibleNativeCopyIcons() -> [String] {
            visibleNativeCells()
                .filter(\.isCopyVisibleForTesting)
                .map { $0.rowID ?? "<nil>" }
        }

        // 1. Initial mount without pointer hover: 0 visible copy icons.
        let initialVisible = countVisibleNativeCopyIcons()
        precondition(initialVisible.isEmpty, "Initial mount must have 0 visible copy icons, got \(initialVisible)")
        precondition(coordinator.hoveredRowID == nil, "Initial hoveredRowID must be nil")

        // Scroll to top first so we can deterministically inspect rows from top to bottom.
        let clip = scroll.contentView
        let topOrigin = NSPoint(x: 0, y: -scroll.contentInsets.top)
        clip.scroll(to: topOrigin)
        scroll.reflectScrolledClipView(clip)
        table.layoutSubtreeIfNeeded()
        pump(0.06)

        // 2. Hover over row 0 (assistant message-1), then immediately jump to row 2 (assistant message-2) mid-animation.
        guard let cell0 = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
              let cell2 = table.view(atColumn: 0, row: 2, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
              let band0 = cell0.hoverBandForTesting,
              let band2 = cell2.hoverBandForTesting else {
            fatalError("Expected native cells at rows 0 and 2")
        }

        let pt0 = cell0.convert(NSPoint(x: band0.midX, y: band0.midY), to: nil)
        coordinator.simulatePointerForTesting(windowPoint: pt0, animated: true)
        precondition(coordinator.hoveredRowID == "message-1", "Expected message-1 hovered, got \(String(describing: coordinator.hoveredRowID))")
        precondition(countVisibleNativeCopyIcons() == ["message-1"], "Expected only message-1 visible")

        // Interrupt fade-in immediately onto message-2!
        let pt2 = cell2.convert(NSPoint(x: band2.midX, y: band2.midY), to: nil)
        coordinator.simulatePointerForTesting(windowPoint: pt2, animated: true)
        precondition(coordinator.hoveredRowID == "message-2", "Expected message-2 hovered")
        precondition(countVisibleNativeCopyIcons() == ["message-2"], "Outgoing row must snap off immediately: got \(countVisibleNativeCopyIcons())")
        pump(0.25)
        precondition(countVisibleNativeCopyIcons() == ["message-2"], "After animation settle, outgoing row must remain hidden: got \(countVisibleNativeCopyIcons())")

        // 3. Hover over a tool row (row 1: tools-1) -> 0 visible copy icons.
        let toolRect = table.rect(ofRow: 1)
        let ptTool = table.convert(NSPoint(x: 160, y: toolRect.midY), to: nil)
        coordinator.simulatePointerForTesting(windowPoint: ptTool, animated: true)
        precondition(coordinator.hoveredRowID == nil, "Tool activity row must clear hoveredRowID")
        precondition(countVisibleNativeCopyIcons().isEmpty, "Tool activity row must show 0 copy icons")

        // 4. Short right-aligned user bubble (message-3): left empty space must NOT hover; bubble & copy slot MUST hover.
        var userRowIdx: Int?
        for r in 0..<table.numberOfRows {
            if let c = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
               c.rowID == "message-3" {
                userRowIdx = r
                break
            }
        }
        guard let uIdx = userRowIdx,
              let userCell = table.view(atColumn: 0, row: uIdx, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
              let userBand = userCell.hoverBandForTesting else {
            fatalError("Expected visible user cell message-3")
        }
        let userLeftEmpty = userCell.convert(NSPoint(x: 90, y: userBand.midY), to: nil)
        coordinator.simulatePointerForTesting(windowPoint: userLeftEmpty, animated: false)
        precondition(coordinator.hoveredRowID == nil, "Empty space far left of short user bubble must not trigger hover")
        precondition(countVisibleNativeCopyIcons().isEmpty, "Empty space far left of user bubble must show 0 copy icons")

        let userOnCopySlot = userCell.convert(NSPoint(x: userBand.minX + 12, y: userBand.maxY - 8), to: nil)
        coordinator.simulatePointerForTesting(windowPoint: userOnCopySlot, animated: false)
        precondition(coordinator.hoveredRowID == "message-3", "Hovering user bubble copy slot must hover message-3")
        precondition(countVisibleNativeCopyIcons() == ["message-3"], "Expected only message-3 copy icon")

        // 5. Continuous stationary-pointer scroll sweep down & up across all 24 messages + tool rows + separators + fallback row!
        let stationaryWindowPt = NSPoint(x: 260, y: 340)
        coordinator.simulatePointerForTesting(windowPoint: stationaryWindowPt, animated: false)

        let maxScrollY = max(0, table.frame.height - (clip.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom))
        var maxSimultaneousVisible = 0
        var sawToolClear = false
        var sawFallbackHover = false
        var distinctHoveredIDs: Set<String> = []

        let steps = 48
        for step in 0...(steps * 2) {
            let progress = step <= steps
                ? CGFloat(step) / CGFloat(steps)
                : CGFloat(steps * 2 - step) / CGFloat(steps)
            let y = progress * maxScrollY - scroll.contentInsets.top
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            table.layoutSubtreeIfNeeded()
            pump(0.008)

            let vis = countVisibleNativeCopyIcons()
            if vis.count > maxSimultaneousVisible {
                maxSimultaneousVisible = vis.count
            }
            precondition(vis.count <= 1, "Scroll step \(step) (y=\(y)) leaked multiple copy icons: \(vis)")

            if let hid = coordinator.hoveredRowID {
                distinctHoveredIDs.insert(hid)
                if hid == "message-10" {
                    sawFallbackHover = true
                    precondition(vis.isEmpty, "When fallback RowCell message-10 is hovered, 0 native cells may show copy: \(vis)")
                } else {
                    precondition(vis == [hid], "Hovered native row \(hid) must match sole visible icon \(vis)")
                }
            } else {
                sawToolClear = true
                precondition(vis.isEmpty, "When hoveredRowID is nil at step \(step), 0 native cells may show copy: \(vis)")
            }
        }

        precondition(maxSimultaneousVisible == 1, "Expected maxSimultaneousVisible == 1, got \(maxSimultaneousVisible)")
        precondition(distinctHoveredIDs.count >= 10, "Expected scroll sweep to traverse >=10 messages, saw \(distinctHoveredIDs.count)")
        precondition(sawToolClear, "Expected tool/separator gaps during scroll to clear hover")
        precondition(sawFallbackHover, "Expected fallback SwiftUI RowCell message-10 to be cleanly hovered during scroll")

        // 6. Safe-area composer / header occlusion: pointer inside top header (y=620) or bottom composer (y=40) must NOT hover underlying rows!
        coordinator.simulatePointerForTesting(windowPoint: NSPoint(x: 260, y: 40), animated: false)
        precondition(coordinator.hoveredRowID == nil && countVisibleNativeCopyIcons().isEmpty,
                     "Pointer over bottom ComposerBar safe-area inset must not hover underlying message")

        coordinator.simulatePointerForTesting(windowPoint: NSPoint(x: 260, y: 618), animated: false)
        precondition(coordinator.hoveredRowID == nil && countVisibleNativeCopyIcons().isEmpty,
                     "Pointer over top header safe-area inset must not hover underlying message")

        // 7. Floating ChatJumpToLatestButton occlusion while scrolled up (!followsLatest):
        // Trigger reader scroll state so !followsLatest mounts ChatJumpToLatestButton.
        clip.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(clip)
        coordinator.readerScrollWillChange(phase: [], momentum: [])
        coordinator.readerScrollDidChange(phase: [], momentum: [])
        pump(0.08)
        host.layoutSubtreeIfNeeded()
        pump(0.05)

        if let jumpButton = descendants(host).first(where: { !($0.isDescendant(of: scroll)) && $0 is NSButton }) {
            let btnCenter = jumpButton.convert(NSPoint(x: jumpButton.bounds.midX, y: jumpButton.bounds.midY), to: nil)
            coordinator.simulatePointerForTesting(windowPoint: btnCenter, animated: false)
            precondition(coordinator.hoveredRowID == nil && countVisibleNativeCopyIcons().isEmpty,
                         "Pointer over floating ChatJumpToLatestButton must not hover message behind it")
        }

        // 8. Re-hover a row, then verify pointer exit clears immediately.
        coordinator.simulatePointerForTesting(windowPoint: stationaryWindowPt, animated: false)
        coordinator.pointerDidExit()
        precondition(coordinator.hoveredRowID == nil && countVisibleNativeCopyIcons().isEmpty,
                     "pointerDidExit must immediately hide all copy icons")

        // 9. Verify Scheme 1 full-width reading column, trailing-end inline placement,
        //    fenced-code corner-pill fallback, narrow full-line fallback, and unhovered hitTest pass-through.
        clip.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(clip)
        table.layoutSubtreeIfNeeded()
        pump(0.06)

        guard let topAssistant = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell else {
            fatalError("Expected assistant cell at row 0")
        }
        let expectedColW = min(topAssistant.bounds.width, (ChatLayout.readableWidth ?? topAssistant.bounds.width) + 2 * Space.base) - 2 * Space.base
        precondition(abs(topAssistant.textFrameForTesting.width - expectedColW) <= 0.5,
                     "Assistant text must reclaim full reading column width (expected \(expectedColW), got \(topAssistant.textFrameForTesting.width))")
        precondition(!topAssistant.copyUsesOverlayPillForTesting,
                     "Short-tail assistant message at 820pt must place copy icon inline after last glyph without overlay pill")
        let inlineCopyFrame = topAssistant.copyFrameForTesting
        precondition(inlineCopyFrame.minX > topAssistant.textFrameForTesting.minX + 40 && inlineCopyFrame.maxX <= topAssistant.textFrameForTesting.maxX + 0.5,
                     "Inline trailing copy icon must sit inside reading column after final glyph, got \(inlineCopyFrame) vs text \(topAssistant.textFrameForTesting)")

        // Unhovered copy button must return nil on hitTest so clicks on the final line pass through to text selection.
        let inlineCenter = NSPoint(x: inlineCopyFrame.midX, y: inlineCopyFrame.midY)
        precondition(topAssistant.hitTestCopyButtonForTesting(cellPoint: inlineCenter) == nil,
                     "Unhovered copy button must not intercept hitTest")
        let hoverWinPt = topAssistant.convert(inlineCenter, to: nil)
        coordinator.simulatePointerForTesting(windowPoint: hoverWinPt, animated: false)
        precondition(topAssistant.hitTestCopyButtonForTesting(cellPoint: inlineCenter) != nil,
                     "Hovered copy button must accept hitTest")
        coordinator.pointerDidExit()

        // Code-block-ending assistant message (message-4) must use bottom-right translucent pill fallback.
        var codeCellFound: MacConversationTable.MacMessageRowCell?
        for r in 0..<table.numberOfRows {
            if let c = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
               c.rowID == "message-4" {
                codeCellFound = c
                break
            }
        }
        guard let codeCell = codeCellFound else {
            fatalError("Expected realized message-4 code-ending cell")
        }
        precondition(codeCell.copyUsesOverlayPillForTesting,
                     "Message ending with full-width fenced code card must use bottom-right corner pill fallback")

        // Narrow window width so message-1's final line fills to the right edge -> automatic pill fallback!
        var sawFullLineFallback = false
        for testW in stride(from: 460.0, through: 310.0, by: -6.0) {
            window.setContentSize(NSSize(width: testW, height: 640))
            host.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            if let c0 = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacConversationTable.MacMessageRowCell,
               c0.copyUsesOverlayPillForTesting {
                sawFullLineFallback = true
                let cf = c0.copyFrameForTesting
                let tf = c0.textFrameForTesting
                precondition(abs(cf.maxX - (tf.maxX - 2)) <= 1.5,
                             "Full-line fallback pill must hug bottom-right corner: copy=\(cf) text=\(tf)")
                break
            }
        }
        precondition(sawFullLineFallback, "Expected narrow-width sweep to hit full-last-line corner-pill fallback")

        print("PASS: mac message hover-copy exclusivity & trailing-end layout verified (maxSimultaneous=\(maxSimultaneousVisible), traversedMessages=\(distinctHoveredIDs.count), fallback=\(sawFallbackHover), fullLinePill=\(sawFullLineFallback))")
    }
}
