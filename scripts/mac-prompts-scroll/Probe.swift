import AppKit
import Observation
import SwiftUI

// Only non-scrolling dependencies are substituted. Both prompt surfaces,
// their scroll views, row rendering and sizing are the production sources.
struct RichMessage: Identifiable, Equatable {
    let seq: Int
    let text: String?
    var timestamp: Double? = nil
    var id: Int { seq }
}
struct TerminalPromptRowStatus {
    enum Kind { case locating }
    var seq: Int
    var kind: Kind
}
struct TerminalPromptStatusLabel: View {
    let kind: TerminalPromptRowStatus.Kind
    var body: some View { Text("locating") }
}
enum Palette {
    static let elevatedCanvas = Color(nsColor: .windowBackgroundColor)
    static let inkHeading = Color.primary
    static let inkPrimary = Color.primary
    static let inkSecondary = Color.secondary
    static let pageCanvas = Color(nsColor: .windowBackgroundColor)
    static let warmSurface = Color.gray
    static let assistantBubble = Color(nsColor: .controlBackgroundColor)
}
enum TerminalAppearance { static let background = NSColor.black }
enum MacMotion { static func disclosure(reduceMotion: Bool) -> Animation? { nil } }
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
private struct SessionTextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    var sessionTextScale: CGFloat {
        get { self[SessionTextScaleKey.self] }
        set { self[SessionTextScaleKey.self] = newValue }
    }
}
enum SessionFontStyle { case bubbleBody }
extension View {
    func sessionFont(_ style: SessionFontStyle) -> some View { font(.body) }
    func inlineNavigationTitle() -> some View { self }
}
extension ToolbarItemPlacement { static var corralTrailing: Self { .primaryAction } }

@Observable @MainActor final class PromptsState {
    var prompts: [RichMessage] = []
    var open = true
    var height: CGFloat = 160
}

private struct PromptSurface: View {
    let state: PromptsState
    let mobile: Bool
    var body: some View {
        if mobile {
            UserPromptsView(prompts: state.prompts)
        } else {
            MacPromptsCard(prompts: state.prompts, isOpen: Bindable(state).open,
                           width: 300, maxListHeight: state.height)
        }
    }
}

@main struct PromptScrollProbe {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--capture") {
            showCaptureFixture()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failures: [String] = []
        for mobile in [false, true] {
            let state = PromptsState()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: mobile ? 400 : 420, height: 300),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: PromptSurface(state: state, mobile: mobile))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            state.prompts = messages(0..<40)
            pump(0.8)
            let label = mobile ? "mobile sheet" : "Mac card"
            guard let scroll = scrollView(host), let doc = scroll.documentView else {
                failures.append("\(label): scroll view missing")
                window.close()
                continue
            }
            func checkBottom(_ stage: String) {
                let remaining = distanceToBottom(scroll, document: doc)
                print("\(label) \(stage): remaining=\(remaining) document=\(doc.bounds.height) viewport=\(scroll.contentView.bounds.height)")
                if remaining > 2 { failures.append("\(label) \(stage): newest prompt is \(remaining)pt below viewport") }
            }
            checkBottom("open")
            // Real user-driven scroll phases cannot be synthesized in this
            // locked-session fixture. The iOS hosted test separately covers
            // reading history and confirmation before the appended prompt.
            state.prompts.append(RichMessage(seq: 1001, text: "NEWEST PROMPT 40"))
            pump(0.8)
            checkBottom("append")
            if !mobile {
                state.height = 120
                pump(0.5)
                checkBottom("resize")
                state.open = false
                pump(0.2)
                state.open = true
                pump(0.6)
                if let reopened = scrollView(host), let document = reopened.documentView {
                    let remaining = distanceToBottom(reopened, document: document)
                    print("\(label) reopen: remaining=\(remaining)")
                    if remaining > 2 { failures.append("\(label) reopen: newest prompt is below viewport") }
                } else { failures.append("\(label) reopen: scroll view missing") }
            }
            window.close()
        }
        if !failures.isEmpty {
            for failure in failures { print("FAIL \(failure)") }
            exit(1)
        }
        print("PASS production prompt views: initial and append layout, Mac resize and reopen; user gestures not covered")
    }

    @MainActor static func showCaptureFixture() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let state = PromptsState()
        state.prompts = messages(0..<40)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Corral Prompt Scroll Fixture"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PromptSurface(state: state, mobile: false))
        window.orderBack(nil)
        print("PROMPTS_CAPTURE_READY")
        fflush(stdout)
        if CommandLine.arguments.contains("--append") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                state.prompts.append(RichMessage(seq: 40, text: "LATEST PROMPT 40 — newly appended"))
                try? await Task.sleep(for: .seconds(1))
                print("PROMPTS_APPEND_READY")
                fflush(stdout)
            }
        }
        NSApplication.shared.run()
    }

    @MainActor static func messages(_ range: Range<Int>) -> [RichMessage] {
        range.map { RichMessage(seq: $0, text: "Prompt \($0) " + String(repeating: "Chinese 中文 wrapped text ", count: $0 % 4 + 1)) }
    }
    @MainActor static func descendants(_ root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants)
    }
    @MainActor static func scrollView(_ root: NSView) -> NSScrollView? {
        descendants(root).compactMap { $0 as? NSScrollView }
            .max { ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0) }
    }
    @MainActor static func distanceToBottom(_ scroll: NSScrollView, document: NSView) -> CGFloat {
        let visible = scroll.contentView.documentVisibleRect
        return max(0, document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY)
    }
    @MainActor static func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
