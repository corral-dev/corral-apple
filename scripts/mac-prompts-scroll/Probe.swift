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
        failures.append(contentsOf: verifyResizeLayoutAndPreferences())
        if !failures.isEmpty {
            for failure in failures { print("FAIL \(failure)") }
            exit(1)
        }
        print("PASS production prompt views: initial and append layout, Mac resize, top-right anchor, persistence and reopen; user gestures not covered")
    }

    @MainActor static func verifyResizeLayoutAndPreferences() -> [String] {
        var failures: [String] = []

        // 1. Default size persistence, clamping, observation and reset.
        let suite = "corral-prompts-resize-probe-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["could not create probe UserDefaults suite"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        if prefs.promptsCardWidth != nil || prefs.promptsCardHeight != nil {
            failures.append("fresh preferences should start with nil prompts card width/height")
        }
        prefs.setPromptsCardWidth(412.4)
        prefs.setPromptsCardHeight(480.6)
        if prefs.promptsCardWidth != 412 || prefs.promptsCardHeight != 481 {
            failures.append("prompts card size did not round/store: w=\(String(describing: prefs.promptsCardWidth)) h=\(String(describing: prefs.promptsCardHeight))")
        }
        let reloaded = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        if reloaded.promptsCardWidth != 412 || reloaded.promptsCardHeight != 481 {
            failures.append("prompts card size did not persist across reload")
        }
        prefs.setPromptsCardWidth(100)
        prefs.setPromptsCardHeight(50)
        if prefs.promptsCardWidth != MacSessionPresentationPreferences.promptsCardMinWidth
            || prefs.promptsCardHeight != MacSessionPresentationPreferences.promptsCardMinHeight {
            failures.append("prompts card size did not clamp to minimum")
        }
        prefs.setPromptsCardWidth(2000)
        prefs.setPromptsCardHeight(3000)
        if prefs.promptsCardWidth != MacSessionPresentationPreferences.promptsCardMaxWidth
            || prefs.promptsCardHeight != MacSessionPresentationPreferences.promptsCardMaxHeight {
            failures.append("prompts card size did not clamp to maximum")
        }
        let dry = MacSessionPresentationPreferences(defaults: defaults, persists: false)
        dry.setPromptsCardWidth(340)
        dry.setPromptsCardHeight(350)
        if defaults.double(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) != Double(MacSessionPresentationPreferences.promptsCardMaxWidth)
            || defaults.double(forKey: MacSessionPresentationPreferences.promptsCardHeightKey) != Double(MacSessionPresentationPreferences.promptsCardMaxHeight) {
            failures.append("dry-run preferences overwrote persisted prompts card size")
        }
        prefs.setPromptsCardWidth(nil)
        prefs.setPromptsCardHeight(nil)
        if prefs.promptsCardWidth != nil || prefs.promptsCardHeight != nil
            || defaults.object(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) != nil
            || defaults.object(forKey: MacSessionPresentationPreferences.promptsCardHeightKey) != nil {
            failures.append("resetting prompts card size did not clear persisted values")
        }

        // 2. Layout resolution and clamping across scales and pane bounds.
        let defaultLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 1200, height: 800),
            fitsBeside: true,
            interfaceScale: 1,
            preferredWidth: nil,
            preferredHeight: nil
        )
        if defaultLayout.width != MacPromptsCard.width || defaultLayout.explicitHeight != nil {
            failures.append("default layout changed unexpectedly: \(defaultLayout)")
        }
        let customLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 1200, height: 800),
            fitsBeside: true,
            interfaceScale: 1.5,
            preferredWidth: 400,
            preferredHeight: 360
        )
        if customLayout.width != 600 || customLayout.explicitHeight != 540 {
            failures.append("scaled custom layout mismatch: \(customLayout)")
        }
        let clampedLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 360, height: 300),
            fitsBeside: false,
            interfaceScale: 1,
            preferredWidth: 500,
            preferredHeight: 600
        )
        if clampedLayout.width > 360 - Space.md * 2 || (clampedLayout.explicitHeight ?? 0) > 300 - Space.md * 2 {
            failures.append("custom layout overflowed narrow pane: \(clampedLayout)")
        }

        // 3. Top-right anchor verification in a mounted AppKit window.
        let fixtureState = ResizeFixtureState()
        fixtureState.prompts = messages(0..<30)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ResizeFixtureView(state: fixtureState))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        pump(0.25)
        guard let beforeScroll = scrollView(host) else {
            window.close()
            failures.append("anchor fixture: missing scroll view before resize")
            return failures
        }
        let beforeRect = beforeScroll.convert(beforeScroll.bounds, to: host)
        fixtureState.preferredWidth = 440
        fixtureState.preferredHeight = 560
        host.layoutSubtreeIfNeeded()
        pump(0.25)
        let afterRect = beforeScroll.convert(beforeScroll.bounds, to: host)
        window.close()
        let beforeTopY = host.isFlipped ? beforeRect.minY : beforeRect.maxY
        let afterTopY = host.isFlipped ? afterRect.minY : afterRect.maxY
        let beforeHeight = beforeRect.height
        let afterHeight = afterRect.height
        if abs(afterRect.maxX - beforeRect.maxX) > 2 {
            failures.append("top-right anchor drifted horizontally: beforeMaxX=\(beforeRect.maxX) afterMaxX=\(afterRect.maxX)")
        }
        if abs(afterTopY - beforeTopY) > 2 {
            failures.append("top-right anchor drifted vertically: beforeTopY=\(beforeTopY) afterTopY=\(afterTopY)")
        }
        if afterRect.width - beforeRect.width < 120 {
            failures.append("card width did not grow after preferredWidth resize: before=\(beforeRect.width) after=\(afterRect.width)")
        }
        if afterRect.minX >= beforeRect.minX - 120 {
            failures.append("card leading edge did not move left: beforeMinX=\(beforeRect.minX) afterMinX=\(afterRect.minX)")
        }
        if afterHeight <= beforeHeight + 40 {
            failures.append("card height did not grow after preferredHeight resize: before=\(beforeHeight) after=\(afterHeight)")
        }
        print("Mac card top-right anchor: maxX \(beforeRect.maxX)->\(afterRect.maxX) topY \(beforeTopY)->\(afterTopY) width \(beforeRect.width)->\(afterRect.width) height \(beforeHeight)->\(afterHeight)")
        return failures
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

@MainActor @Observable
private final class ResizeFixtureState {
    var preferredWidth: CGFloat? = nil
    var preferredHeight: CGFloat? = nil
    var prompts: [RichMessage] = []
}

private struct ResizeFixtureView: View {
    @Bindable var state: ResizeFixtureState
    var body: some View {
        MacPromptsCardViewport(
            fitsBeside: true,
            preferredWidth: state.preferredWidth,
            preferredHeight: state.preferredHeight
        ) { layout in
            MacPromptsCard(
                prompts: state.prompts,
                isOpen: .constant(true),
                width: layout.width,
                overContent: false,
                maxListHeight: layout.maxListHeight,
                explicitHeight: layout.explicitHeight,
                maxResizeWidth: layout.maxResizeWidth,
                maxResizeHeight: layout.maxResizeHeight,
                onCommitWidth: { state.preferredWidth = $0 },
                onCommitHeight: { state.preferredHeight = $0 }
            )
            .interfacePadding(.top, Space.md)
            .interfacePadding(.trailing, Space.md)
        }
        .frame(width: 900, height: 700)
    }
}
