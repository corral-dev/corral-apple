import AppKit
import Observation
import SwiftUI

// Non-rendered row data and the optional media service are fixture-only. The
// table, its native message cells, the SwiftUI row host and ToolActivityView are
// production code. The probe measures where each row's visible content begins.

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

// Fixture-only stand-ins for the production media path, which the probe
// deliberately does not compile (ChatImageLoader pulls RemoteClient, Network
// and CryptoKit; MessageImagesView pulls QuickLook). Fixture texts contain no
// image references, diagrams or local payloads, so every media branch is
// inert: each bubble renders its Markdown text through the production
// ChatMarkdown + SelectableAttributedText path, exactly as the conversation
// does when no loader is installed. The stubs exist only so the production
// MessageBubbleView.swift compiles unchanged in the probe.
final class ChatImageLoader {
    final class Diagrams {
        func revision(text: String, dark: Bool) -> Int { 0 }
        func prepare(text: String, dark: Bool) async {}
    }
    let diagrams = Diagrams()
    func rendered(text: String, dark: Bool, seq: Int) -> AttributedString? { nil }
    func prepareImages(in text: String, seq: Int) async {}
}
struct ChatImageReference: Hashable {
    enum Kind { case mention, explicit }
    var kind: Kind = .mention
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

private let longText = "业务命令代理交回，6 个全部通过。进入集成：先跑全量，再看失败项。两个失败：跨月多索引被拒，是实现的问题。"

@MainActor
private func descriptor(_ message: RichMessage) -> MacNativeMessageDescriptor {
    MacNativeMessageDescriptor(seq: message.seq, isUser: false, copySource: message.text,
                               separatorLabel: nil, separatorAccessibilityLabel: nil, gap: 0,
                               isStreaming: false, copyAlwaysVisible: false)
}

@Observable @MainActor final class ZoomState { var scale: CGFloat = 1; var text: CGFloat = 1 }

private struct AlignmentScreen: View {
    let messages: [RichMessage]
    let owner: NSObject
    let zoom: ZoomState
    var scale: CGFloat { zoom.scale }

    var body: some View {
        var rows = messages.map {
            MacConversationRow(id: "message-\($0.seq)",
                               value: .timeline(.message($0), separator: nil, gap: 0),
                               nativeMessage: descriptor($0))
        }
        rows.insert(MacConversationRow(
            id: "tools-1",
            value: .timeline(.toolGroup(id: 1, sourceSeqs: [1], tools: [ToolCall(id: "fixture")]),
                             separator: nil, gap: 0)), at: 1)
        return MacConversationTable(
            rows: rows,
            renderKey: .init(interfaceScale: scale, sessionTextScale: zoom.text, colorScheme: .light,
                             runtimeID: nil, document: ObjectIdentifier(owner)),
            rowContent: { row in
                guard case .timeline(.toolGroup(_, let seqs, let tools), _, _) = row.value else {
                    return AnyView(Color.clear.frame(height: 8))
                }
                return AnyView(VStack(alignment: .leading, spacing: 0) {
                    ToolActivityView(tools: tools, sourceSeqs: seqs, runtimeID: nil,
                                     interfaceScale: scale, sessionTextScale: zoom.text, colorScheme: .light)
                })
            },
            insets: EdgeInsets(), scrollToLatestRequest: 0, scrollToMessageID: .constant(nil),
            onLoadEarlier: nil, onFollowChange: { _ in })
        .modifier(MacConversationTextSelection(identity: ObjectIdentifier(owner), messages: messages))
        .ignoresSafeArea(.container, edges: .horizontal)
        .environment(\.interfaceScale, scale)
        .environment(\.sessionTextScale, zoom.text)
        .controlSize(scale >= 1.25 ? .large : .regular)
        .font(Font.body.scaled(by: scale))
    }
}

@main struct AlignmentProbe {
    struct Edges { var textMinX: CGFloat; var textMaxX: CGFloat; var capsuleMinX: CGFloat; var capsuleMaxX: CGFloat }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures: [String] = []
        // Fixed widths, then live resizes in both directions: a stale native or
        // SwiftUI layout after a resize is the same defect as a wrong first layout.
        let sequences: [(scale: CGFloat, widths: [CGFloat], zooms: [CGFloat], text: CGFloat)] = [
            (1.0, [420], [], 1.0), (1.0, [900], [], 1.0),
            (1.1, [510], [], 1.0), (1.1, [510], [], 1.1), (1.1, [510], [], 1.3), (1.1, [700], [], 1.1), (1.1, [1000], [], 1.1),
            (1.1, [1000], [], 1.3), (1.1, [1400], [], 1.2),
            (1.0, [510], [1.1, 1.2, 1.3, 1.4, 1.5, 1.2, 1.0], 1.1),
            (1.0, [1000], [1.1, 1.2, 1.3, 1.4, 1.5, 1.2, 1.0], 1.3),
        ]
        for (startScale, widths, zooms, textScale) in sequences {
            let owner = NSObject()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: widths[0], height: 500),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            let messages = [RichMessage(seq: 0, text: longText, role: "assistant"),
                            RichMessage(seq: 2, text: longText, role: "assistant")]
            let zoomState = ZoomState()
            zoomState.scale = startScale
            zoomState.text = textScale
            let host = NSHostingView(rootView: AlignmentScreen(messages: messages, owner: owner, zoom: zoomState))
            window.contentView = host
            window.orderFront(nil)
            // The Mac window floats its sidebar over the conversation, so the pane
            // reports a leading safe-area inset. SwiftUI hosting views inherit that
            // inset; the AppKit text cells never read it. Simulate a pane whose
            // table spans under the inset (the straddling case) when requested.
            let safeInset = CGFloat(Double(ProcessInfo.processInfo.environment["CORRAL_ALIGNMENT_SAFE_AREA"] ?? "") ?? 6)
            host.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: safeInset, bottom: 0, right: 0)
            let steps: [(CGFloat, CGFloat?)] = widths.map { ($0, nil) } + zooms.map { (widths[0], $0) }
            for (step, change) in steps.enumerated() {
                if step > 0 && change.1 == nil { window.setContentSize(NSSize(width: change.0, height: 500)) }
                if let zoom = change.1 { zoomState.scale = zoom }
                for _ in 0..<12 {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                }
                let scale = zoomState.scale
                let label = "scale \(scale) text \(textScale) widths \(widths.map { Int($0) }) step \(step) (\(Int(host.bounds.width))pt)"
                guard let edges = measure(host) else { failures.append("\(label): table rendered no text or capsule"); continue }
                dump(host, name: "alignment-\(startScale)-\(widths.map { String(Int($0)) }.joined(separator: "_"))-\(step)")
                let left = edges.capsuleMinX - edges.textMinX
                print("\(label): text \(edges.textMinX)...\(edges.textMaxX) capsule \(edges.capsuleMinX)...\(edges.capsuleMaxX) leftDelta=\(left)")
                if abs(left) > 1 { failures.append("\(label): capsule is \(left)pt off the text's leading edge") }
                if edges.textMaxX > host.bounds.width + 0.5 {
                    failures.append("\(label): native text overflows the window (\(edges.textMaxX) > \(host.bounds.width))")
                }
                if edges.capsuleMaxX > host.bounds.width + 0.5 {
                    failures.append("\(label): capsule overflows the window (\(edges.capsuleMaxX) > \(host.bounds.width))")
                }
            }
            window.close()
        }
        if failures.isEmpty {
            print("PASS tool activity capsule shares the message text's leading edge")
        } else {
            failures.forEach { print("FAIL \($0)") }
            exit(1)
        }
    }

    @MainActor static func dump(_ host: NSView, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["CORRAL_ALIGNMENT_DUMP"],
              let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    /// Text edges come from the native text frames; the capsule's edges are its
    /// painted pixels on the row's centre line, so the capsule fill is what is compared.
    @MainActor static func measure(_ host: NSView) -> Edges? {
        let texts = descendants(host).compactMap { $0 as? MacDirectMessageTextView }
        let frames = texts.map { $0.convert($0.bounds, to: nil) }
        guard let textMinX = frames.map(\.minX).min(), let textMaxX = frames.map(\.maxX).max() else { return nil }
        let cells = descendants(host).compactMap { $0 as? MacConversationTable.RowCell }
        for cell in cells where !descendants(cell).contains(where: { $0 is MacDirectMessageTextView }) {
            guard let rep = cell.bitmapImageRepForCachingDisplay(in: cell.bounds) else { continue }
            cell.cacheDisplay(in: cell.bounds, to: rep)
            let factor = CGFloat(rep.pixelsWide) / cell.bounds.width
            // Row cells carry top inter-row padding (`Space.xs * scale`), so the
            // capsule's vertical centre sits slightly below `rep.pixelsHigh / 2`.
            // Scan all rows to find the capsule's true horizontal extent.
            var first: Int?
            var last: Int?
            for y in 0..<rep.pixelsHigh {
                guard let background = rep.colorAt(x: rep.pixelsWide - 3, y: y) else { continue }
                for x in 0..<rep.pixelsWide {
                    guard let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
                    if abs(color.redComponent - background.redComponent) > 0.015
                        || abs(color.greenComponent - background.greenComponent) > 0.015
                        || abs(color.blueComponent - background.blueComponent) > 0.015 {
                        first = first.map { min($0, x) } ?? x
                        last = last.map { max($0, x) } ?? x
                    }
                }
            }
            guard let first, let last else { continue }
            let minX = cell.convert(NSPoint(x: CGFloat(first) / factor, y: 0), to: nil).x
            let maxX = cell.convert(NSPoint(x: CGFloat(last + 1) / factor, y: 0), to: nil).x
            return Edges(textMinX: textMinX, textMaxX: textMaxX, capsuleMinX: minX, capsuleMaxX: maxX)
        }
        return nil
    }

    @MainActor static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
