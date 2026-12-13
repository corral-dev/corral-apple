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
    var chatBodyText: String? { text }
    var hasLocalImages: Bool { false }
}
enum HostPasteAttachment {
    static func hasAttachments(in text: String?) -> Bool { false }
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
        failures.append(contentsOf: verifyPromptsContextMenuRouting())
        if !failures.isEmpty {
            for failure in failures { print("FAIL \(failure)") }
            exit(1)
        }
        print("PASS production prompt views: initial and append layout, Mac resize, top-right anchor, persistence and reopen; user gestures not covered")
    }

    @MainActor static func verifyResizeLayoutAndPreferences() -> [String] {
        var failures: [String] = []

        // 1. Default width persistence, clamping, dry-run protection and reset.
        let suite = "corral-prompts-resize-probe-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            return ["could not create probe UserDefaults suite"]
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        if prefs.promptsCardWidth != nil {
            failures.append("fresh preferences should start with nil prompts card width")
        }
        prefs.setPromptsCardWidth(412.4)
        if prefs.promptsCardWidth != 412 {
            failures.append("prompts card width did not round/store: w=\(String(describing: prefs.promptsCardWidth))")
        }
        let reloaded = MacSessionPresentationPreferences(defaults: defaults, persists: true)
        if reloaded.promptsCardWidth != 412 {
            failures.append("prompts card width did not persist across reload")
        }
        prefs.setPromptsCardWidth(100)
        if prefs.promptsCardWidth != MacSessionPresentationPreferences.promptsCardMinWidth {
            failures.append("prompts card width did not clamp to minimum")
        }
        prefs.setPromptsCardWidth(2000)
        if prefs.promptsCardWidth != MacSessionPresentationPreferences.promptsCardMaxWidth {
            failures.append("prompts card width did not clamp to maximum")
        }
        let dry = MacSessionPresentationPreferences(defaults: defaults, persists: false)
        dry.setPromptsCardWidth(340)
        if defaults.double(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) != Double(MacSessionPresentationPreferences.promptsCardMaxWidth) {
            failures.append("dry-run preferences overwrote persisted prompts card width")
        }
        prefs.setPromptsCardWidth(nil)
        if prefs.promptsCardWidth != nil
            || defaults.object(forKey: MacSessionPresentationPreferences.promptsCardWidthKey) != nil {
            failures.append("resetting prompts card width did not clear persisted value")
        }

        // 2. Layout resolution and clamping across scales and pane bounds.
        let defaultLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 1200, height: 800),
            fitsBeside: true,
            interfaceScale: 1,
            preferredWidth: nil
        )
        if defaultLayout.width != MacPromptsCard.width {
            failures.append("default layout changed unexpectedly: \(defaultLayout)")
        }
        let customLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 1200, height: 800),
            fitsBeside: true,
            interfaceScale: 1.5,
            preferredWidth: 400
        )
        if customLayout.width != 600 {
            failures.append("scaled custom layout mismatch: \(customLayout)")
        }
        let clampedLayout = MacPromptsCardViewport<EmptyView>.resolveLayout(
            paneSize: CGSize(width: 360, height: 300),
            fitsBeside: false,
            interfaceScale: 1,
            preferredWidth: 500
        )
        if clampedLayout.width > 360 - Space.md * 2 {
            failures.append("custom layout overflowed narrow pane: \(clampedLayout)")
        }

        // 3. Top-right anchor + content-hugging height verification in a mounted AppKit window.
        let fixtureState = ResizeFixtureState()
        fixtureState.prompts = messages(0..<3)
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
        host.layoutSubtreeIfNeeded()
        pump(0.25)
        let afterRect = beforeScroll.convert(beforeScroll.bounds, to: host)
        window.close()
        let beforeTopY = host.isFlipped ? beforeRect.minY : beforeRect.maxY
        let afterTopY = host.isFlipped ? afterRect.minY : afterRect.maxY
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
        if afterRect.height > beforeRect.height + 2 {
            failures.append("wider card should hug content (same or shorter height, never empty growth): before=\(beforeRect.height) after=\(afterRect.height)")
        }
        print("Mac card top-right anchor (width-only): maxX \(beforeRect.maxX)->\(afterRect.maxX) topY \(beforeTopY)->\(afterTopY) width \(beforeRect.width)->\(afterRect.width) height \(beforeRect.height)->\(afterRect.height)")
        return failures
    }

    /// Verify real AppKit right-click `menu(for:)` dispatch inside a pane
    /// hosting view: prompt rows get the prompt row menu, the card header gets
    /// the card menu, and blank pane space outside the card keeps the session menu.
    @MainActor static func verifyPromptsContextMenuRouting() -> [String] {
        final class PaneHost: NSHostingView<AnyView>, MacSessionContextMenuProviding {
            func makeSessionContextMenu() -> NSMenu? {
                let menu = NSMenu()
                menu.addItem(withTitle: "SESSION_FALLBACK", action: nil, keyEquivalent: "")
                return menu
            }

            override func menu(for event: NSEvent) -> NSMenu? {
                if let menu = super.menu(for: event), !menu.items.isEmpty {
                    menu.allowsContextMenuPlugIns = false
                    if #available(macOS 15.2, *) {
                        menu.automaticallyInsertsWritingToolsItems = false
                    }
                    return menu
                }
                return paneSessionContextMenu()
            }
        }

        func rightClick(_ hostPoint: NSPoint, in host: NSView, window: NSWindow) -> NSEvent {
            let windowPoint = host.convert(hostPoint, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: windowPoint,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            ) else { fatalError("right-click event") }
            return event
        }

        func resolveMenu(at hostPoint: NSPoint, in host: NSView, window: NSWindow) -> NSMenu? {
            let windowPoint = host.convert(hostPoint, to: nil)
            let hit = window.contentView?.hitTest(windowPoint) ?? host
            let event = rightClick(hostPoint, in: host, window: window)
            var current: NSView? = hit
            while let view = current {
                if let menu = view.menu(for: event), !menu.items.isEmpty {
                    return menu
                }
                current = view.superview
            }
            return nil
        }

        var failures: [String] = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let samplePrompts = [
            RichMessage(seq: 1, text: "First prompt line"),
            RichMessage(seq: 2, text: "Second prompt line"),
        ]
        let root = ZStack(alignment: .topTrailing) {
            Color.clear
                .frame(width: 900, height: 600)
            MacPromptsCard(
                prompts: samplePrompts,
                isOpen: .constant(true),
                width: 300,
                overContent: false,
                maxListHeight: 360,
                isCustomWidth: true,
                onSelect: { _ in },
                onCopy: { _ in },
                onInsertIntoComposer: { _ in },
                onCopyAll: {},
                onJumpLatest: {},
                onCommitWidth: { _ in }
            )
            .padding(.top, 16)
            .padding(.trailing, 16)
        }
        let host = PaneHost(rootView: AnyView(root))
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        pump(0.35)

        // 1. Blank pane area on the left must keep the session fallback menu.
        let blankTitles = resolveMenu(at: NSPoint(x: 120, y: 300), in: host, window: window)?
            .items.map(\.title) ?? []
        if blankTitles != ["SESSION_FALLBACK"] {
            failures.append("blank pane area lost session menu: \(blankTitles)")
        }

        // Locate the prompts scroll view so we target exact prompt row, header, and footer points.
        guard let scroll = scrollView(host) else {
            failures.append("context menu fixture: missing prompts scroll view")
            return failures
        }
        let scrollRect = scroll.convert(scroll.bounds, to: host)
        let firstRowPoint = NSPoint(x: scrollRect.midX, y: scrollRect.minY + 18)
        let rowMenu = resolveMenu(at: firstRowPoint, in: host, window: window)
        let rowTitles = rowMenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        print("Prompts row context menu titles (scrollRect=\(scrollRect)): \(rowTitles)")
        if !rowTitles.contains("prompts.menu.copy") || !rowTitles.contains("prompts.menu.insert_into_composer")
            || !rowTitles.contains("prompts.menu.jump") || !rowTitles.contains("prompts.menu.copy_all") {
            failures.append("prompt row did not return prompt context menu: \(rowTitles)")
        }
        if rowTitles.contains("SESSION_FALLBACK") {
            failures.append("prompt row leaked session menu: \(rowTitles)")
        }
        if rowMenu?.allowsContextMenuPlugIns != false {
            failures.append("prompt row menu should suppress system context menu plugins")
        }

        // Scroll padding and leading resize edge must stay on the prompts card menu, never session fallback.
        for (label, point) in [
            ("leading edge", NSPoint(x: scrollRect.minX + 2, y: scrollRect.midY)),
            ("trailing padding", NSPoint(x: scrollRect.maxX - 3, y: scrollRect.midY)),
        ] {
            let titles = resolveMenu(at: point, in: host, window: window)?
                .items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
            print("Prompts \(label) context menu titles: \(titles)")
            if titles.contains("SESSION_FALLBACK") || !titles.contains("prompts.menu.copy_all") {
                failures.append("\(label) leaked session menu: \(titles)")
            }
        }

        // Header sits just above the scroll view inside the card.
        let headerY = host.isFlipped ? (scrollRect.minY - 18) : (scrollRect.maxY + 18)
        let headerPoint = NSPoint(x: scrollRect.midX, y: headerY)
        let headerTitles = resolveMenu(at: headerPoint, in: host, window: window)?
            .items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        print("Prompts card header context menu titles: \(headerTitles)")
        if !headerTitles.contains("prompts.menu.copy_all") || !headerTitles.contains("mac.prompts.hide")
            || !headerTitles.contains("prompts.menu.reset_width") {
            failures.append("card header did not return prompts card context menu: \(headerTitles)")
        }
        if headerTitles.contains("SESSION_FALLBACK") {
            failures.append("card header leaked session menu: \(headerTitles)")
        }

        // Footer ("Back to latest message") sits just below the scroll view inside the card.
        let footerY = host.isFlipped ? (scrollRect.maxY + 18) : (scrollRect.minY - 18)
        let footerPoint = NSPoint(x: scrollRect.midX, y: footerY)
        let footerTitles = resolveMenu(at: footerPoint, in: host, window: window)?
            .items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        print("Prompts card footer context menu titles: \(footerTitles)")
        if !footerTitles.contains("prompts.menu.copy_all") || !footerTitles.contains("session.detail.user_prompts.jump_latest") {
            failures.append("card footer did not return prompts card context menu: \(footerTitles)")
        }
        if footerTitles.contains("SESSION_FALLBACK") {
            failures.append("card footer leaked session menu: \(footerTitles)")
        }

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
    var prompts: [RichMessage] = []
}

private struct ResizeFixtureView: View {
    @Bindable var state: ResizeFixtureState
    var body: some View {
        MacPromptsCardViewport(
            fitsBeside: true,
            preferredWidth: state.preferredWidth
        ) { layout in
            MacPromptsCard(
                prompts: state.prompts,
                isOpen: .constant(true),
                width: layout.width,
                overContent: false,
                maxListHeight: layout.maxListHeight,
                maxResizeWidth: layout.maxResizeWidth,
                onCommitWidth: { state.preferredWidth = $0 }
            )
            .interfacePadding(.top, Space.md)
            .interfacePadding(.trailing, Space.md)
        }
        .frame(width: 900, height: 700)
    }
}
