import SwiftUI

/// Right side of the window: the split panes (a TUI session group when two or
/// more). Panes share the width equally, as in
/// the TUI's split (no draggable dividers).
struct MacSplitArea: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(MacWorkspace.self) private var workspace
    let feed: HostSessionFeed
    var autoFocusKey: String?
    var emptyContent: (() -> AnyView)? = nil

    /// Debounced floating-sidebar inset used only for `WindowMinimumWidthKey`.
    /// Updating `@State` on every pixel of a sidebar divider drag invalidated
    /// `MacSplitArea` and the root window minimum-width preference at 60 Hz;
    /// collapse/expand (`0 <-> >0`) publishes immediately while live drags
    /// settle once after the divider stops moving.
    @State private var sidebarInset: CGFloat = 0
    @State private var insetDebounce = SidebarInsetDebounce()

    private final class SidebarInsetDebounce {
        var task: Task<Void, Never>?
        deinit { task?.cancel() }
    }

    var body: some View {
        // Closed panes stay drawn in their slots while they fade out. Terminal
        // panes (`shell:` keys) sit in the split like session panes.
        let keys = Self.drawnKeys(workspace.drawnPaneKeys, store: feed.listStore)
        Group {
            if keys.isEmpty, let emptyContent {
                emptyContent()
            } else {
                MacRetainedPanes(keys: keys, feed: feed, autoFocusKey: autoFocusKey)
                    .id(workspace.hostID)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading.rounded() } action: { next in
            let crossedCollapse = (sidebarInset == 0) != (next == 0)
            if crossedCollapse {
                insetDebounce.task?.cancel()
                insetDebounce.task = nil
                if sidebarInset != next { sidebarInset = next }
                return
            }
            guard abs(sidebarInset - next) >= 1 else { return }
            insetDebounce.task?.cancel()
            insetDebounce.task = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                if abs(sidebarInset - next) >= 1 { sidebarInset = next }
            }
        }
        .preference(key: WindowMinimumWidthKey.self, value: Self.requiredWidth(panes: keys.count, sidebar: sidebarInset))
    }

    nonisolated static let paneMinimum: CGFloat = MacSidebarSizing.paneMinimum

    /// One slot per session. Keys that resolve to the same session (a
    /// provisional key and its canonical key) share one native surface, so a
    /// second slot would draw nothing (design: One pane per session across
    /// key migration).
    static func drawnKeys(_ keys: [String], store: SessionListStore) -> [String] {
        var sessions: Set<String> = []
        return keys.filter { key in
            if ProjectShell.isShellKey(key) { return true }
            // A reserved pane draws before its session exists (owner request
            // 2026-11-07); it is promoted to the real key in the same slot.
            if MacWorkspace.PendingPane.isPending(key) { return true }
            guard let session = store.observedSession(for: key) else { return false }
            return sessions.insert(session.key).inserted
        }
    }

    /// Only a canonical key whose session is not on screen may stay warm;
    /// an alias would mount a second host over the visible pane's surface.
    static func canRetain(_ key: String, visible: [String], store: SessionListStore) -> Bool {
        guard !ProjectShell.isShellKey(key), let session = store.observedSession(for: key), session.key == key else {
            return false
        }
        return !visible.contains { store.observedSession(for: $0)?.key == key }
    }

    /// The window must hold the sidebar plus every pane at its minimum while
    /// the sidebar is shown; a narrower window would push the split out of both
    /// window edges. Once the sidebar auto-collapses its inset becomes zero and
    /// the minimum follows the panes alone.
    static func requiredWidth(panes: Int, sidebar: CGFloat) -> CGFloat {
        guard panes > 0 else { return 0 }
        return sidebar + CGFloat(panes) * paneMinimum + CGFloat(panes - 1)
    }
}

/// Keep at most four dormant native hosts at their last measured geometry.
/// Hidden hosts keep reading/composer or terminal screen state, suspend
/// watches and size votes, and never own focus or hit targets. Eviction
/// releases their data and hosting roots.
private struct MacRetainedPanes: View {
    @Environment(MacWorkspace.self) private var workspace
    let keys: [String]
    let feed: HostSessionFeed
    var autoFocusKey: String?
    /// Non-observed roster storage so updating retained keys never triggers a
    /// second SwiftUI pass on every switch, and evicting dropped panes runs
    /// asynchronously after the switch frame.
    @State private var rosterBox = RosterBox()

    private final class RosterBox {
        var recent: [String] = []
        /// Preserve each dormant pane's last divider state so slots 1–3 never
        /// change width by 1 pt while hidden and trigger a warm-return reflow.
        var showsDivider: [String: Bool] = [:]
    }

    var body: some View {
        let previous = rosterBox.recent
        let roster = workspace.paneSurfaces.retainedKeys(visible: keys, previous: previous) {
            MacSplitArea.canRetain($0, visible: keys, store: feed.listStore)
        }
        let dropped = previous.filter { !roster.contains($0) }
        let _ = {
            rosterBox.recent = roster
            for key in dropped { rosterBox.showsDivider.removeValue(forKey: key) }
            if !dropped.isEmpty {
                let surfaces = workspace.paneSurfaces
                let box = rosterBox
                DispatchQueue.main.async {
                    for key in dropped where !box.recent.contains(key) {
                        surfaces.evict(key)
                    }
                }
            }
        }()
        let estimatedSize = CGSize(width: workspace.estimatedPaneWidth, height: workspace.splitHeight)
        let shellVisibleKeys = keys.contains(where: ProjectShell.isShellKey)
            ? keys.filter { workspace.leavingPanes[$0] == nil } : []
        MacRetainedPaneLayout(visibleKeys: keys, workspace: workspace) {
            // Visible order is supplied by the layout, not this retained roster.
            // Warm switches should not reorder the mounted hosting boundaries.
            ForEach(roster.sorted(), id: \.self) { key in
                let visible = keys.contains(key)
                let showsDivider: Bool = {
                    if visible {
                        let shown = (keys.firstIndex(of: key) ?? 0) > 0
                        rosterBox.showsDivider[key] = shown
                        return shown
                    }
                    return rosterBox.showsDivider[key] ?? false
                }()
                MacRetainedPaneSlot(
                    key: key,
                    visible: visible,
                    showsDivider: showsDivider,
                    isShownPane: visible && workspace.isShownPane(key),
                    session: feed.listStore.observedSession(for: key),
                    pending: workspace.pendingPane(for: key),
                    autoFocusComposer: autoFocusKey == key,
                    entering: workspace.pendingEntrances.contains(key),
                    shift: (workspace.paneShifts[key] ?? 0) + dragOffset(key),
                    leaving: workspace.leavingPanes[key] != nil,
                    lifted: workspace.liftedPane == key,
                    estimatedSize: visible ? estimatedSize : .zero,
                    shellVisibleKeys: ProjectShell.isShellKey(key) ? shellVisibleKeys : [],
                    feed: feed
                )
                .equatable()
                .layoutValue(key: MacRetainedPaneKey.self, value: key)
            }
        }
    }
}

/// Equatable slot wrapper so dormant panes whose visibility and inputs did not
/// change skip `MacPaneSurface.updateNSView` and `MacPaneInteraction` updates.
private struct MacRetainedPaneSlot: View, Equatable {
    let key: String
    let visible: Bool
    let showsDivider: Bool
    let isShownPane: Bool
    let session: SessionSummary?
    let pending: MacWorkspace.PendingPane?
    let autoFocusComposer: Bool
    let entering: Bool
    let shift: CGFloat
    let leaving: Bool
    let lifted: Bool
    let estimatedSize: CGSize
    let shellVisibleKeys: [String]
    let feed: HostSessionFeed

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
            && lhs.visible == rhs.visible
            && lhs.showsDivider == rhs.showsDivider
            && lhs.isShownPane == rhs.isShownPane
            && lhs.session == rhs.session
            && lhs.pending == rhs.pending
            && lhs.autoFocusComposer == rhs.autoFocusComposer
            && lhs.entering == rhs.entering
            && lhs.shift == rhs.shift
            && lhs.leaving == rhs.leaving
            && lhs.lifted == rhs.lifted
            && (!lhs.visible || lhs.estimatedSize == rhs.estimatedSize)
            && lhs.shellVisibleKeys == rhs.shellVisibleKeys
            && lhs.feed === rhs.feed
    }

    var body: some View {
        HStack(spacing: 0) {
            Divider().frame(width: showsDivider ? 1 : 0)
                .opacity(visible ? 0.65 : 0)
            Group {
                if let pending {
                    MacPendingPaneView(pending: pending)
                } else if ProjectShell.isShellKey(key) {
                    MacShellPane(shellKey: key)
                        .environment(\.macVisiblePaneKeys, shellVisibleKeys)
                } else if let session {
                    MacPaneSurface(session: session, metadataStore: feed.listStore,
                                   allowsClose: true, autoFocusComposer: autoFocusComposer,
                                   isPresented: visible, estimatedSize: estimatedSize)
                }
            }
            .overlay {
                if visible {
                    MacInactivePaneVeil(key: key)
                }
            }
            .modifier(PaneEntrance(key: key, entering: entering))
        }
        .background {
            MacPaneInteractionSlot(
                key: key,
                isPresented: isShownPane,
                isShell: ProjectShell.isShellKey(key),
                feed: feed
            )
        }
        .modifier(PaneSlot(shift: shift, leaving: leaving, lifted: lifted))
    }
}

/// Isolates per-pane focus/mode observation for `MacPaneInteraction` so
/// focusing or toggling one pane never invalidates `MacRetainedPanes`.
private struct MacPaneInteractionSlot: View {
    @Environment(MacWorkspace.self) private var workspace
    let key: String
    let isPresented: Bool
    let isShell: Bool
    let feed: HostSessionFeed

    var body: some View {
        let signal = workspace.paneSignal(for: key)
        MacPaneInteraction(
            isPresented: isPresented,
            isActive: signal.showsFocus,
            isChat: !isShell && workspace.mode(for: key) == .chat,
            inputRoot: {
                guard let session = feed.listStore.session(for: key) else { return nil }
                return workspace.paneSurfaces.existingEntry(for: session.key)?.view
            },
            activate: { workspace.focus(key) }
        )
    }
}

/// Isolates per-pane focus observation for the inactive-split grayscale veil so
/// focusing one pane never invalidates `MacRetainedPanes` or dormant hosts.
private struct MacInactivePaneVeil: View {
    @Environment(MacWorkspace.self) private var workspace
    @Environment(\.colorScheme) private var colorScheme
    let key: String

    var body: some View {
        let isDimmed = workspace.paneSignal(for: key).composerRecedes
        Rectangle()
            .fill(veilColor)
            .opacity(isDimmed ? 1 : 0)
            .animation(MacMotion.state, value: isDimmed)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Subtle grayscale veil matching the TUI's contrast-preserving inactive split
    /// dimming: clearly identifies the active pane at a glance while keeping
    /// neighboring conversations and terminal output crisp and readable.
    private var veilColor: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.18)
            : Color(white: 0.45).opacity(0.085)
    }
}

private extension MacRetainedPanes {
    func dragOffset(_ key: String) -> CGFloat {
        workspace.paneReorder?.key == key ? workspace.paneReorder?.offset ?? 0 : 0
    }
}

nonisolated private struct MacRetainedPaneKey: LayoutValueKey {
    static let defaultValue = ""
}

/// Delegate visible placement to the existing equal-slot layout. Hidden
/// children remain at their last proposal without contributing to its width.
private struct MacRetainedPaneLayout: Layout {
    let visibleKeys: [String]
    let workspace: MacWorkspace
    struct Cache { var frames: [String: CGRect] = [:] }
    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        let keys = Set(subviews.map { $0[MacRetainedPaneKey.self] })
        cache.frames = cache.frames.filter { keys.contains($0.key) }
    }
    private var equal: EqualPaneLayout { EqualPaneLayout(minimumWidth: MacSplitArea.paneMinimum) }

    private func visibleIndices(_ subviews: Subviews) -> [Int] {
        visibleKeys.compactMap { key in subviews.indices.first { subviews[$0][MacRetainedPaneKey.self] == key } }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        var empty: Void = ()
        return equal.sizeThatFits(proposal: proposal, subviews: subviews[visibleIndices(subviews)], cache: &empty)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let indices = visibleIndices(subviews)
        var empty: Void = ()
        equal.placeSubviews(in: bounds, proposal: proposal, subviews: subviews[indices], cache: &empty)
        let count = indices.count
        // Only real placements are remembered for dormant panes. SwiftUI also
        // places this layout in degenerate measuring passes (seen: 220 x 0);
        // remembering those shrank every pane as it went dormant, so each
        // return reflowed the whole conversation from a collapsed size.
        if count > 0, bounds.width > 0, bounds.height > 0 {
            MainActor.assumeIsolated {
                workspace.splitWidth = bounds.width
                workspace.splitHeight = bounds.height
            }
            let paneWidth = max(0, (bounds.width - CGFloat(count - 1)) / CGFloat(count))
            var x: CGFloat = 0
            for (slot, index) in indices.enumerated() {
                let width = paneWidth + (slot > 0 ? 1 : 0)
                cache.frames[subviews[index][MacRetainedPaneKey.self]] = CGRect(
                    x: x, y: 0, width: width, height: bounds.height)
                x += width
            }
        }
        let liveKeys = Set(subviews.map { $0[MacRetainedPaneKey.self] })
        cache.frames = cache.frames.filter { liveKeys.contains($0.key) }
        for index in subviews.indices where !indices.contains(index) {
            let key = subviews[index][MacRetainedPaneKey.self]
            let frame = cache.frames[key] ?? CGRect(origin: .zero, size: bounds.size)
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                 anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Minimum window width requested by the split (largest wins); the window
/// grows to it when a pane is added and cannot be dragged narrower.
struct WindowMinimumWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A pane's entrance (design: Motion design). The layout has already changed
/// in one step; the pane starts hidden and fades in only after its first
/// frame is committed, because
/// building a pane can block the main thread long enough to swallow an
/// animation that started with the change. Panes without a pending entrance
/// render as they are.
private struct PaneEntrance: ViewModifier {
    @Environment(MacWorkspace.self) private var workspace
    let key: String
    @State private var entered: Bool

    init(key: String, entering: Bool) {
        self.key = key
        // Decided once, when the pane is created.
        _entered = State(initialValue: !entering)
    }

    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .task {
                guard !entered else { return }
                // Let the first frame (and any build stall) pass before fading.
                try? await Task.sleep(for: .milliseconds(16))
                withAnimation(MacMotion.paneEntrance) {
                    entered = true
                }
                workspace.clearEntrance(key)
            }
    }
}

extension ContainerValues {
    /// Session key of a split pane, so the split can move and fade it.
    @Entry var macPaneKey: String?
}

/// Equal-width panes separated by hairlines. Plain layout instead of an
/// AppKit split view: under the floating sidebar a split view kept stale pane
/// widths and pushed the whole window content past both edges. Each pane
/// carries the hairline before it, so the line travels and fades with it.
struct EqualPanes<Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(MacWorkspace.self) private var workspace
    @ViewBuilder var content: Content

    var body: some View {
        Group(subviews: content) { panes in
            EqualPaneLayout(minimumWidth: MacSplitArea.paneMinimum) {
                ForEach(Array(panes.enumerated()), id: \.element.id) { index, pane in
                    let key = pane.containerValues.macPaneKey
                    HStack(spacing: 0) {
                        if index > 0 {
                            Divider()
                        }
                        pane.frame(minWidth: MacSplitArea.paneMinimum, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .modifier(PaneSlot(
                        shift: key.flatMap { workspace.paneShifts[$0] } ?? 0,
                        leaving: key.map { workspace.leavingPanes[$0] != nil } ?? false
                    ))
                }
            }
        }
    }
}

/// Split motion of one pane (design: Motion design, round 2): drawn offset
/// from its slot while it glides home (the workspace animates the offset; the
/// frame never interpolates), and faded out, inert, while it is closing.
private struct PaneSlot: ViewModifier {
    @Environment(\.interfaceScale) private var interfaceScale
    let shift: CGFloat
    let leaving: Bool
    /// A pane being dragged by its header rides above its neighbours. The
    /// shadow comes from a plain backing shape, never from the AppKit content.
    var lifted = false

    func body(content: Content) -> some View {
        content
            .background {
                Rectangle()
                    .fill(Palette.pageCanvas)
                    .shadow(color: .black.opacity(lifted ? 0.28 : 0), radius: 18, x: 0, y: 4)
                    .opacity(lifted ? 1 : 0)
                    .allowsHitTesting(false)
            }
            // A visual effect, not `.offset`: the pane's geometry stays in its
            // slot while it travels, so a conversation's lazy stack does not
            // re-place its rows on every frame of the glide (measured
            // 2026-10-07: that was most of the stall when adding or closing a
            // pane beside a long conversation).
            .visualEffect { effect, _ in effect.offset(x: shift) }
            .opacity(leaving ? 0 : 1)
            .animation(MacMotion.paneExit, value: leaving)
            .allowsHitTesting(!leaving)
            .accessibilityHidden(leaving)
            .zIndex(lifted ? 1 : 0)
    }
}
