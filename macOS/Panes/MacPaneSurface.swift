import AppKit
import Observation
import SwiftUI

/// Only the presented native surface owns a conversation subscription.
@MainActor
@Observable
final class MacPaneLifetime {
    /// Observed only by the pane's tiny visible-read observer so a warm cached
    /// pane returning to screen reevaluates unread; the conversation surface
    /// itself stays isolated from presentation changes.
    private(set) var isPresented = false
    /// Observed only by `MacTerminalPaneSlot` when a pane has actually visited
    /// terminal mode; chat-only panes never write or observe it.
    private(set) var terminalIsPresented = false
    @ObservationIgnored var tracksTerminalPresentation = false {
        didSet {
            if tracksTerminalPresentation, terminalIsPresented != isPresented {
                terminalIsPresented = isPresented
            }
        }
    }
    @ObservationIgnored var onPresentationChange: ((Bool) -> Void)?
    @ObservationIgnored private weak var store: ConversationStore?
    @ObservationIgnored private var suspension: Task<Void, Never>?
    @ObservationIgnored private var lease = 0

    func bind(_ store: ConversationStore) { self.store = store }
    var boundStore: ConversationStore? { store }

    /// Terminals are not part of a pane's lifetime: they live in
    /// `MacTerminalSessions` and keep their stream while the pane sleeps.
    func present() -> Int {
        lease &+= 1
        isPresented = true
        if tracksTerminalPresentation, !terminalIsPresented {
            terminalIsPresented = true
        }
        onPresentationChange?(true)
        return lease
    }

    func suspend(lease: Int) {
        guard self.lease == lease, isPresented else { return }
        isPresented = false
        if tracksTerminalPresentation, terminalIsPresented {
            terminalIsPresented = false
        }
        onPresentationChange?(false)
        guard let store else { return }
        let previous = suspension
        suspension = Task {
            await previous?.value
            await store.stop()
        }
    }

    func waitForSuspension() async {
        await suspension?.value
    }

    /// A pane is warm-retainable only while its whole rebuildable payload fits
    /// one pane budget. Text alone used to decide this; long tool bodies,
    /// question prompts and per-message objects are retained too and must count.
    static let maxRetainedBytes = 4 * 1024 * 1024

    var canRetain: Bool {
        guard let store else { return true }
        return store.messages.count <= ConversationHistoryBudget.maxOfficialMessagesPerSession
            && store.retainedByteEstimate <= Self.maxRetainedBytes
    }

    #if DEBUG
    var inspectionStore: ConversationStore? { store }
    #endif
}

private struct MacPaneLifetimeKey: EnvironmentKey {
    static let defaultValue: MacPaneLifetime? = nil
}

extension EnvironmentValues {
    var macPaneLifetime: MacPaneLifetime? {
        get { self[MacPaneLifetimeKey.self] }
        set { self[MacPaneLifetimeKey.self] = newValue }
    }
}

/// Inputs that make a mounted pane reevaluate its visible-read acknowledgement.
/// `isPresented` is observed so a cached pane re-presented on screen reevaluates
/// unread even when its session key, store identity and `mtime` are unchanged.
struct MacVisiblePaneReadTrigger: Equatable {
    let isPresented: Bool
    let isKeyWindow: Bool
    let isUnread: Bool
    let mtime: Double
    let storeID: ObjectIdentifier?
    let isConnected: Bool

    var isVisiblyActive: Bool {
        SessionPresentation.VisibleReadPolicy.isMacPaneVisible(
            isPanePresented: isPresented,
            isWindowKey: isKeyWindow
        )
    }
}

/// Per-pane acknowledgement memory: changing key-window, connection or store
/// inputs does not repeat the host read for the same unread activity, while a
/// new activity time (or unread returning after being read) does.
struct MacPaneReadAcknowledgementState {
    private var acknowledgedMtime: Double?
    private var hasAcknowledged = false

    mutating func reset() {
        acknowledgedMtime = nil
        hasAcknowledged = false
    }

    mutating func markAcknowledged(_ trigger: MacVisiblePaneReadTrigger) {
        acknowledgedMtime = trigger.mtime
        hasAcknowledged = true
    }

    func needsAcknowledgement(_ trigger: MacVisiblePaneReadTrigger) -> Bool {
        guard trigger.isVisiblyActive, trigger.isUnread else { return false }
        return !hasAcknowledged || acknowledgedMtime != trigger.mtime
    }
}

/// Bounded native hosts retain exact reading/composer state. Dormant hosts
/// remain hidden at their measured size and suspend their subscriptions.
@MainActor
final class MacPaneSurfaceCache {
    static let maxDormant = 8
    /// Aggregate warm-pane payload across retained dormant panes; immediately
    /// released under system memory pressure.
    static let maxDormantBytes = 24 * 1024 * 1024

    final class Entry {
        let lifetime = MacPaneLifetime()
        let view = MacPaneHostingView(rootView: AnyView(EmptyView()))
        var configuration: MacPaneSurface.Configuration?
        var lease = 0
        /// Conversation data retained with the native pane, including when
        /// a lazy row retires without a new history read.
        /// Bounded by `retainedKeys` (visible + at most `maxDormant` eligible);
        /// eviction and host reset release them with the entry.
        var store: ConversationStore?
        /// Type-erased `ChatImageLoader` retained with the entry so cold mounts
        /// supply a non-nil loader on frame 0 without triggering a renderKey reflow.
        var imageLoaderStorage: AnyObject?
        /// The conversation's native text network (glyphs, views,
        /// measurements), owned here instead of by a view so teardown keeps
        /// it. Released with the entry.
        var document: MacConversationTextDocument?
        /// Last measured window frame, restored while the next layout pass
        /// measures the rebuilt pane (click-to-focus stays accurate).
        var lastFrame: CGRect?

        init() {
            view.sizingOptions = []
            view.autoresizingMask = [.width, .height]
        }

        /// Retained document for a session, created on first presentation.
        func textDocument() -> MacConversationTextDocument {
            if let document { return document }
            let created = MacConversationTextDocument()
            document = created
            return created
        }
    }
    private var entries: [String: Entry] = [:]
    /// Optional factory configured by `MacWorkspace` so cold mounts hydrate
    /// their `ConversationStore` before constructing `MacPaneView`, skipping an
    /// empty `ProgressView` frame and redundant SwiftUI layout pass.
    var makeStore: ((SessionSummary, AppModel, SessionListStore?) -> ConversationStore)?

    func entry(for key: String) -> Entry {
        if let entry = entries[key] { return entry }
        let entry = Entry()
        entries[key] = entry
        return entry
    }

    func existingEntry(for key: String) -> Entry? { entries[key] }

    /// A pane renamed to its canonical session key keeps its native host and promotes its store.
    func rename(_ old: String, to new: String) {
        guard entries[new] == nil, let entry = entries.removeValue(forKey: old) else { return }
        entry.store?.promoteSessionKey(to: new)
        entry.configuration = nil
        entries[new] = entry
    }

    func present(_ entry: Entry) {
        entry.lease = entry.lifetime.present()
    }

    func suspend(_ entry: Entry, key: String, lease: Int, keepingMounted: Bool = false) {
        guard entry.lease == lease else { return }
        if let window = entry.view.window, let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: entry.view) {
            window.makeFirstResponder(nil)
        }
        entry.lifetime.suspend(lease: lease)
        #if DEBUG
        let hideStart = ContinuousClock.now
        entry.view.isHidden = true
        MacSwitchPhaseTimers.recordHide(hideStart.duration(to: .now))
        #else
        entry.view.isHidden = true
        #endif
        if keepingMounted {
            // Defer detached-view cleanup off the active switch frame.
            DispatchQueue.main.async { [weak entry] in
                guard let entry, !entry.lifetime.isPresented, entry.view.isHidden else { return }
                entry.document?.releaseDetachedViews()
                entry.document?.compactDormantGlyphCaches(keepingRecentBlocks: 24)
            }
        } else {
            entry.view.removeFromSuperview()
            entry.view.rootView = AnyView(EmptyView())
            entry.configuration = nil
            entry.store = nil
            entry.imageLoaderStorage = nil
            entry.document = nil
            if entries[key] === entry { entries[key] = nil }
        }
    }

    /// Releases detached text views across live and warm pane documents.
    func releaseDetachedTextViews() {
        for entry in entries.values {
            entry.document?.releaseDetachedViews()
        }
    }

    /// Drop a retained dormant entry and release its conversation data.
    func evict(_ key: String) {
        guard let entry = entries[key] else { return }
        suspend(entry, key: key, lease: entry.lease)
    }

    func retainedKeys(visible: [String], previous: [String], eligible: (String) -> Bool) -> [String] {
        var kept: [String] = []
        var keptBytes = 0
        for key in previous where !visible.contains(key) {
            if kept.count >= Self.maxDormant { break }
            guard eligible(key), let entry = entries[key], entry.lifetime.canRetain else { continue }
            let bytes = entry.store?.retainedByteEstimate ?? 0
            // Always allow the first dormant pane; later ones must fit together.
            if !kept.isEmpty, keptBytes + bytes > Self.maxDormantBytes { continue }
            kept.append(key)
            keptBytes += bytes
        }
        return visible + kept
    }

    /// Release warm panes under system memory pressure. Visible panes keep
    /// their data, drafts, reading position, selection and terminal state.
    func evictDormant(visible: Set<String>) {
        let dormant = entries.filter { !visible.contains($0.key) && !$0.value.lifetime.isPresented }
        for (key, entry) in dormant {
            suspend(entry, key: key, lease: entry.lease)
        }
    }

    func reset() {
        for (key, entry) in entries { suspend(entry, key: key, lease: entry.lease) }
        entries.removeAll()
    }

    static func retireResponder(in frame: CGRect?) {
        guard let frame, let window = NSApp.windows.first(where: { $0.title == "Corral" && $0.isVisible }),
              let content = window.contentView, let responder = window.firstResponder as? NSView else { return }
        let point = responder.convert(CGPoint(x: responder.bounds.midX, y: responder.bounds.midY), to: content)
        let global = CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)
        if frame.contains(global) { window.makeFirstResponder(nil) }
    }

    #if DEBUG
    func isMounted(_ key: String) -> Bool { entries[key]?.lifetime.isPresented == true }
    var dormantCount: Int { entries.values.filter { !$0.lifetime.isPresented }.count }
    func store(for key: String) -> ConversationStore? { entries[key]?.lifetime.inspectionStore }
    #endif
}

/// A dormant pane keeps its hosting root for an instant return, but laying
/// out what nobody can see cost about a third of each warm switch (measured
/// 2026-10-11). Layout is deferred while hidden and runs once on reveal.
class MacPaneHostingView: NSHostingView<AnyView>, MacSessionContextMenuProviding {
    private var deferredLayout = false
    var sessionContextMenu: (() -> NSMenu?)?

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        configurePaneHost()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configurePaneHost() {
        // Nested pane/chat hosts sit inside `NavigationSplitView`'s detail safe
        // area already; clearing AppKit safe-area inheritance prevents double
        // sidebar/titlebar insets while preserving inner SwiftUI `.safeAreaInset`
        // (such as `ChatScreen`'s bottom composer).
        safeAreaRegions = []
        clipsToBounds = true
    }

    func makeSessionContextMenu() -> NSMenu? { sessionContextMenu?() }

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

    override func layout() {
        if isHidden || isHiddenOrHasHiddenAncestor {
            deferredLayout = true
            return
        }
        super.layout()
    }

    override var isHidden: Bool {
        didSet {
            if !isHidden, deferredLayout {
                deferredLayout = false
                needsLayout = true
            }
        }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if deferredLayout {
            deferredLayout = false
            needsLayout = true
        }
    }
}

/// Native hosting boundary with bounded dormant mounts. Equivalent inputs
/// keep the root intact; hidden mounts suspend watches and retire responders.
struct MacPaneSurface: NSViewRepresentable {
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    @Environment(HostSessionFeed.self) private var sessionFeed: HostSessionFeed?
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.font) private var font
    @Environment(\.controlSize) private var controlSize
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: SessionSummary
    let metadataStore: SessionListStore?
    var allowsClose = true
    var autoFocusComposer = false
    var isPresented = true
    /// Known split slot size for cold mounts so first layout starts at the
    /// final pane width instead of (0, 0).
    var estimatedSize: CGSize = .zero
    struct Configuration: Equatable {
        let sessionKey: String
        let sessionRuntime: String?
        let sessionCwd: String
        let client: ObjectIdentifier?
        let metadata: ObjectIdentifier?
        let sessionFeed: ObjectIdentifier?
        let allowsClose: Bool
        let autoFocusComposer: Bool
        let interfaceScale: CGFloat
        let colorScheme: ColorScheme
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let layoutDirection: LayoutDirection
        let font: Font?
        let controlSize: ControlSize
        let dynamicTypeSize: DynamicTypeSize
        let reduceMotion: Bool
    }

    final class Coordinator {
        let cache: MacPaneSurfaceCache
        let key: String
        var entry: MacPaneSurfaceCache.Entry
        var lease = 0
        init(cache: MacPaneSurfaceCache, key: String) {
            self.cache = cache
            self.key = key
            entry = cache.entry(for: key)
        }
    }

    final class Mount: NSView {
        weak var workspace: MacWorkspace?
        weak var entry: MacPaneSurfaceCache.Entry?
        var key = ""

        /// Dormant mounts stay in the window at their last frame (often under
        /// the visible pane) and must never take its clicks. Doing this in
        /// AppKit instead of SwiftUI hit-testing modifiers keeps a switch
        /// from re-inserting every mounted host into the window.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let entry, entry.lifetime.isPresented, !entry.view.isHidden else { return nil }
            return super.hitTest(point)
        }

        override func layout() {
            if let entry = self.entry, entry.view.superview === self,
               bounds.width > 1, bounds.height > 1, entry.view.frame != bounds {
                entry.view.frame = bounds
            }
            super.layout()
            // Synchronous: click-to-focus reads paneFrames on the click event,
            // and a deferred write is always one layout behind during resizes.
            // AppKit layout runs outside SwiftUI body evaluation, so assigning
            // the observable here is safe.
            guard let entry = self.entry, entry.lifetime.isPresented,
                  entry.view.superview === self, let content = self.window?.contentView,
                  let workspace = self.workspace else { return }
            let native = self.convert(self.bounds, to: content)
            let frame = CGRect(x: native.minX,
                               y: content.isFlipped ? native.minY : content.bounds.height - native.maxY,
                               width: native.width, height: native.height)
            entry.lastFrame = frame
            if workspace.paneFrames[self.key] != frame { workspace.paneFrames[self.key] = frame }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(cache: workspace.paneSurfaces, key: session.key)
    }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let entry = coordinator.entry
        let initialSize = entry.view.bounds.size.width > 1 && entry.view.bounds.size.height > 1
            ? entry.view.bounds.size
            : (estimatedSize.width > 1 && estimatedSize.height > 1 ? estimatedSize : entry.view.bounds.size)
        let mount = Mount(frame: NSRect(origin: .zero, size: initialSize))
        mount.clipsToBounds = true
        mount.workspace = workspace
        mount.entry = entry
        mount.key = session.key
        // Always align the retained hosting view to the mount's local bounds so
        // warm re-mounts never inherit a stale origin or oversized frame.
        if initialSize.width > 1, initialSize.height > 1 {
            entry.view.frame = mount.bounds
        }
        entry.view.removeFromSuperview()
        mount.addSubview(entry.view)
        update(coordinator)
        return mount
    }

    func updateNSView(_ mount: NSView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.cache.existingEntry(for: coordinator.key) !== coordinator.entry {
            // Memory pressure released this dormant pane while its mount stayed
            // in the roster: rebuild it in the same mount instead of showing
            // an empty pane.
            coordinator.entry = coordinator.cache.entry(for: coordinator.key)
            (mount as? Mount)?.entry = coordinator.entry
            coordinator.entry.view.frame = mount.bounds
            mount.addSubview(coordinator.entry.view)
        } else if mount.bounds.width > 1, mount.bounds.height > 1,
                  coordinator.entry.view.superview === mount,
                  coordinator.entry.view.frame != mount.bounds {
            coordinator.entry.view.frame = mount.bounds
        }
        update(coordinator)
        if !isPresented { workspace.paneFrames[session.key] = nil }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ mount: NSView, coordinator: Coordinator) {
        guard coordinator.entry.lease == coordinator.lease,
              coordinator.entry.view.superview === mount else { return }
        (mount as? Mount)?.workspace?.paneFrames[coordinator.key] = nil
        coordinator.cache.suspend(coordinator.entry, key: coordinator.key,
                                  lease: coordinator.lease, keepingMounted: true)
    }

    private func update(_ coordinator: Coordinator) {
        let entry = coordinator.entry
        if isPresented, !entry.lifetime.isPresented {
            coordinator.cache.present(entry)
            coordinator.lease = entry.lease
            #if DEBUG
            let revealStart = ContinuousClock.now
            entry.view.isHidden = false
            MacSwitchPhaseTimers.recordReveal(revealStart.duration(to: .now))
            #else
            entry.view.isHidden = false
            #endif
        } else if isPresented, coordinator.lease != entry.lease {
            // A renamed pane's new mount adopts the presented host; its old
            // mount is dismantled and must not keep the hiding lease.
            coordinator.lease = entry.lease
        } else if !isPresented, entry.lifetime.isPresented {
            coordinator.cache.suspend(entry, key: session.key, lease: coordinator.lease, keepingMounted: true)
        }
        guard isPresented else { return }
        let configuration = Configuration(
            sessionKey: session.key, sessionRuntime: session.runtime, sessionCwd: session.cwd,
            client: appModel.clientIdentity,
            metadata: metadataStore.map(ObjectIdentifier.init),
            sessionFeed: sessionFeed.map(ObjectIdentifier.init),
            allowsClose: allowsClose, autoFocusComposer: autoFocusComposer,
            interfaceScale: interfaceScale, colorScheme: colorScheme,
            locale: locale, calendar: calendar, timeZone: timeZone, layoutDirection: layoutDirection,
            font: font, controlSize: controlSize, dynamicTypeSize: dynamicTypeSize, reduceMotion: reduceMotion)
        guard entry.configuration != configuration else { return }
        entry.configuration = configuration
        let fallbackSession = session
        let sessionKey = session.key
        let menuLocale = locale
        entry.view.sessionContextMenu = { [weak appModel, weak workspace, weak metadataStore] in
            guard let appModel, let workspace else { return nil }
            let current = metadataStore?.session(for: sessionKey) ?? fallbackSession
            return NSHostingMenu(rootView: MacSessionMenuItems(session: current)
                .environment(appModel)
                .environment(workspace)
                .environment(\.locale, menuLocale))
        }
        let initialWidth = estimatedSize.width > 1 ? estimatedSize.width : (entry.lastFrame?.width ?? 0)
        if entry.store == nil || (appModel.clientIdentity != nil && entry.store?.clientIdentity != appModel.clientIdentity),
           let created = coordinator.cache.makeStore?(session, appModel, metadataStore) {
            entry.store = created
            entry.lifetime.bind(created)
        }
        entry.view.rootView = AnyView(MacPaneView(session: session, metadataStore: metadataStore,
                    allowsClose: allowsClose, autoFocusComposer: autoFocusComposer,
                    retainedStore: entry.store?.clientIdentity == appModel.clientIdentity || appModel.clientIdentity == nil ? entry.store : nil,
                    retainedPaneWidth: initialWidth)
            .environment(appModel)
            .environment(workspace)
            .environment(sessionFeed)
            .environment(\.macPaneLifetime, entry.lifetime)
            .environment(\.interfaceScale, interfaceScale)
            .environment(\.colorScheme, colorScheme)
            .environment(\.locale, locale)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, timeZone)
            .environment(\.layoutDirection, layoutDirection)
            .environment(\.font, font)
            .environment(\.controlSize, controlSize)
            .environment(\.dynamicTypeSize, dynamicTypeSize))
    }
}

#if DEBUG
/// Lightweight unsampled attribution of native hide/reveal work per switch.
@MainActor
enum MacSwitchPhaseTimers {
    static var totalHideMs: Double = 0
    static var totalRevealMs: Double = 0
    static var totalHideCount: Int = 0
    static var totalRevealCount: Int = 0

    static func reset() {
        totalHideMs = 0
        totalRevealMs = 0
        totalHideCount = 0
        totalRevealCount = 0
    }

    static func recordHide(_ duration: Duration) {
        totalHideMs += milliseconds(duration)
        totalHideCount &+= 1
    }

    static func recordReveal(_ duration: Duration) {
        totalRevealMs += milliseconds(duration)
        totalRevealCount &+= 1
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
#endif
