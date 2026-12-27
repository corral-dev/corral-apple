import SwiftUI

/// Scoped to the rendered conversation so list/composer scrolling cannot read it.
private struct ConversationScrollReadActionKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var conversationScrollReadAction: @MainActor @Sendable () -> Void {
        get { self[ConversationScrollReadActionKey.self] }
        set { self[ConversationScrollReadActionKey.self] = newValue }
    }
}

/// Automatic latest scrolling, including item anchors, requires measured overflow.
/// Short transcripts belong to native top alignment; explicitly pinning their
/// last item during asynchronous layout can leave a blank band above the bubbles.
enum ChatLatestFollowPolicy {
    static func shouldScrollToEdge(contentHeight: CGFloat, containerHeight: CGFloat) -> Bool {
        guard containerHeight > 0,
              contentHeight > 0,
              contentHeight.isFinite, containerHeight.isFinite else { return false }
        return contentHeight - containerHeight > 1
    }
}

/// Reading toward the oldest loaded message fetches the next older page by itself
/// (owner requirement 2026-10-06), so nobody has to tap Load earlier.
enum ChatAutoLoadEarlierPolicy {
    static func shouldLoad(
        contentHeight: CGFloat,
        containerHeight: CGFloat,
        distanceFromTop: CGFloat,
        userHasScrolled: Bool
    ) -> Bool {
        guard containerHeight > 0, contentHeight > 0 else { return false }
        // A window shorter than the screen cannot be scrolled: fill it right away.
        guard ChatLatestFollowPolicy.shouldScrollToEdge(
            contentHeight: contentHeight,
            containerHeight: containerHeight
        ) else { return true }
        // The initial landing passes the top before the bottom anchor settles;
        // only the reader's own scroll counts.
        return userHasScrolled && distanceFromTop < containerHeight
    }

    /// Topmost timeline row among visible scroll targets ("message-<seq>",
    /// "tools-<seq>"); the anchor that keeps reading position across a prepend.
    static func topmostTimelineID(_ ids: [String]) -> String? {
        ids.compactMap { id -> (Int, String)? in
            guard let dash = id.lastIndex(of: "-"),
                  let seq = Int(id[id.index(after: dash)...]), seq > 0 else { return nil }
            return (seq, id)
        }
        .min { $0.0 < $1.0 }?.1
    }
}

/// Owns reading position only. Keyboard avoidance belongs to SwiftUI's safe area.
///
/// WeChat-style top alignment (user ruling 2026-09-14): short transcripts rest
/// at the top and the empty space stays below them. Entering a long transcript
/// still lands on the latest messages via the initial bottom offset; size
/// changes keep following the bottom only while the user reads the latest.
/// The header always leads the scroll content — no viewport overlay, since the
/// empty band is below the messages now, not above them.
struct ChatScrollView<Header: View, Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let scrollToLatestRequest: Int
    /// Bottom-most element id ("activity" cue, else "prompts" while a questionnaire is pinned,
    /// otherwise the last timeline item). Sends scroll to this instead of the
    /// raw bottom edge so a short transcript never overshoots into blank.
    let latestID: String?
    @Binding var scrollToMessageID: String?
    /// Nil when no older pages exist. Returns whether older messages arrived.
    /// Pulled by gesture, and loaded automatically while reading near the top.
    var onPullToLoadEarlier: (() async -> Bool)?
    /// 下拉进度回传（0..1, nil = 未触碰）：header 进度环用，拥有方传入 Binding。
    var pullProgress: Binding<Double?> = .constant(nil)
    var header: Header
    var content: Content

    init(
        scrollToLatestRequest: Int,
        latestID: String? = nil,
        scrollToMessageID: Binding<String?>,
        onPullToLoadEarlier: (() async -> Bool)? = nil,
        pullProgress: Binding<Double?> = .constant(nil),
        @ViewBuilder header: () -> Header,
        @ViewBuilder content: () -> Content
    ) {
        self.scrollToLatestRequest = scrollToLatestRequest
        self.latestID = latestID
        self._scrollToMessageID = scrollToMessageID
        self.header = header()
        self.content = content()
        self.onPullToLoadEarlier = onPullToLoadEarlier
        self.pullProgress = pullProgress
    }

    var body: some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            NativeChatScrollView(
                scrollToLatestRequest: scrollToLatestRequest,
                latestID: latestID,
                scrollToMessageID: $scrollToMessageID,
                onPullToLoadEarlier: onPullToLoadEarlier,
                pullProgress: pullProgress,
                header: header,
                content: content
            )
        } else {
            CompatibleChatScrollView(
                scrollToLatestRequest: scrollToLatestRequest,
                latestID: latestID,
                scrollToMessageID: $scrollToMessageID,
                onPullToLoadEarlier: onPullToLoadEarlier,
                pullProgress: pullProgress,
                header: header,
                content: content
            )
        }
    }
}

/// Top overscroll loads earlier history on release: pulling past the
/// threshold arms one page load, releasing fires it (guarded by the store's
/// hasMore/isLoading flags). Pulling back above the threshold before release
/// cancels. One pull loads exactly one page.
///
/// Progress reporting: the modifier reports overscroll depth through
/// `progress` (0 = untouched, 1 = release-to-load) so the header button can
/// render a filling ring without owning scroll geometry itself.
private struct ChatPullToLoadEarlier: ViewModifier {
    @MainActor
    private final class PullRuntime {
        var pull = ChatHistoryPullState()
        var didPulse = false
    }

    @Environment(\.interfaceScale) private var interfaceScale
    var load: (() async -> Bool)?
    @Binding var progress: Double?
    @State private var requested = false
    @State private var runtime = PullRuntime()

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
                } action: { _, distance in
                    guard load != nil, !requested else { return }
                    runtime.pull.update(distance: Double(distance))
                    // Fast scrolling reports geometry every frame: only touch the
                    // owner's state when the ring value actually changes, or the
                    // whole conversation rebuilds per frame.
                    let next = runtime.pull.progress
                    if progress != next { progress = next }
                    pulseIfArmed()
                }
                .onScrollPhaseChange { oldPhase, phase, context in
                    if phase == .interacting, oldPhase != .interacting {
                        runtime.pull.begin()
                        runtime.didPulse = false
                        let distance = max(0, -(context.geometry.contentOffset.y + context.geometry.contentInsets.top))
                        runtime.pull.update(distance: Double(distance))
                        pulseIfArmed()
                    }
                    // Release precedes deceleration. Waiting for idle loses the
                    // armed state as the rubber band returns to zero.
                    if oldPhase == .interacting,
                       phase == .decelerating || phase == .idle {
                        let shouldLoad = runtime.pull.release()
                        if shouldLoad, load != nil, !requested { requested = true }
                        if progress != nil { progress = nil }
                    }
                }
                .task(id: requested) {
                    guard requested, let load else { return }
                    _ = await load()
                    requested = false
                }
                .onDisappear {
                    runtime.pull.reset()
                    requested = false
                    if progress != nil { progress = nil }
                }
        } else {
            content
        }
    }

    private func pulseIfArmed() {
        guard runtime.pull.progress == 1, !runtime.didPulse else { return }
        runtime.didPulse = true
        HapticFeedback.shared.emit(.committed)
    }
}

@available(iOS 18.0, *)
private struct NativeChatScrollView<Header: View, Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let scrollToLatestRequest: Int
    let latestID: String?
    @Binding var scrollToMessageID: String?
    var onPullToLoadEarlier: (() async -> Bool)?
    var pullProgress: Binding<Double?> = .constant(nil)
    let header: Header
    let content: Content

    @Environment(\.conversationScrollReadAction) private var acknowledgeRead
    #if os(macOS)
    @Environment(\.macConversationTextDocument) private var selectionDocument
    #endif
    /// Non-observable mutable scroll runtime state: values that are never read
    /// directly inside `body` must not live in `@State`, otherwise every scroll
    /// frame invalidates `NativeChatScrollView` and re-diffs the scroll subtree.
    @MainActor
    private final class ScrollRuntime {
        var hasContent = false
        var overflows = false
        var nearTop = false
        var pastTop = false
        var userHasScrolled = false
        var topVisibleID: String?
        var isAutoLoading = false
        /// A fetch that brought nothing waits for the next scroll gesture, never per frame.
        var autoLoadHeld = false
        var jumpGeneration = 0
        /// An explicit latest request (composer focus, send, jump button) arrived
        /// while the reader's fling was still coasting. Coasting must not cancel it:
        /// it lands again once the scroll comes to rest; a new drag withdraws it.
        var latestPending = false
        var lastReadAck = Date.distantPast
        var lastPinnedLayout: ChatScrollState.PinnedLayout?
    }

    @State private var position = ScrollPosition(idType: String.self)
    @State private var followsLatest = true
    @State private var isUserScrolling = false
    /// A message jump is settling; automatic earlier loading would shift its target.
    @State private var isJumping = false
    @State private var overflowsViewport = false
    @State private var runtime = ScrollRuntime()
    #if os(iOS)
    @State private var reconcileToken = 0
    #endif

    private var measuredTimeline: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                header
                content
            }
            .scrollTargetLayout()
            .chatReadableColumn()
            .nativeOverlayScrollers()
            #if os(iOS)
            .installChatScrollInteractions(
                onScrollToTop: scrollToHistoryTop,
                reconcilesRestingOffset: true,
                followsLatest: followsLatest,
                isJumping: isJumping,
                isUserScrolling: isUserScrolling,
                reconcileToken: reconcileToken
            )
            #endif
        }
        #if os(macOS)
        // Messages pass under the window toolbar; a hard edge keeps the title legible.
        .scrollEdgeEffectStyle(.hard, for: .top)
        #else
        .modifier(IOSChatTopEdgeEffect())
        #endif
        .modifier(ChatPullToLoadEarlier(load: onPullToLoadEarlier, progress: pullProgress))
        .contentMargins(Space.base, for: .scrollContent)
        #if os(macOS)
        .scrollIndicators(.automatic)
        #else
        .scrollIndicators(.hidden)
        #endif
        #if os(iOS)
        .scrollDismissesKeyboard(.immediately)
        #endif
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { notification in
            guard let view = notification.object as? MacDirectMessageTextView,
                  let document = selectionDocument,
                  view.document === document,
                  let window = view.window,
                  document.isActivelyFocused(in: window),
                  followsLatest, view.selectedRange().length > 0 else { return }
            followsLatest = false
            // Selecting is a reading interaction: release the previous explicit
            // latest-message anchor before font metrics reflow the conversation.
            position.isPositionedByUser = true
        }
        #endif
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(sizeChangeAnchor, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
            let next = ChatAutoLoadEarlierPolicy.topmostTimelineID(ids)
            // While an earlier-page load is in flight and the reader is not actively
            // scrolling, preserve the established pre-prepend top anchor so newly
            // prepended rows laying out at edge .top cannot clobber it before the
            // continuation restores the reading position.
            if runtime.isAutoLoading, !isUserScrolling, runtime.topVisibleID != nil {
                return
            }
            if runtime.topVisibleID != next { runtime.topVisibleID = next }
        }
        .onScrollPhaseChange { oldPhase, phase, context in
            let wasUserScrolling = isUserScrolling
            let scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            if wasUserScrolling != scrolling { isUserScrolling = scrolling }
            // Tracking is only a touch, and animating can be an automatic jump.
            if phase == .interacting {
                acknowledgeRead()
                runtime.lastReadAck = Date.now
            } else if phase == .idle, oldPhase == .decelerating || oldPhase == .interacting,
                      Date.now.timeIntervalSince(runtime.lastReadAck) > 1.5 {
                runtime.lastReadAck = Date.now
                acknowledgeRead()
            }
            if scrolling, !wasUserScrolling {
                runtime.userHasScrolled = true
                runtime.autoLoadHeld = false
            }
            // A fresh drag is the reader's own choice and withdraws a pending request.
            if runtime.latestPending, phase == .interacting, oldPhase != .interacting {
                runtime.latestPending = false
            }
            // Idle alone must not clear the initial follow: at open the viewport
            // briefly reports top before the bottom anchor settles, and clearing
            // here would strand a long transcript at the oldest messages.
            // User-driven phases already cover drag + momentum end state.
            if scrolling, !runtime.latestPending {
                let nearBottom = isNearBottom(context.geometry)
                if followsLatest != nearBottom { followsLatest = nearBottom }
            }
            if runtime.latestPending, !scrolling {
                runtime.latestPending = false
                showLatest()
            } else if phase == .idle, !isJumping, followsLatest {
                let geometry = context.geometry
                let readable = Self.readableViewportHeight(geometry)
                let residual = Self.bottomResidual(geometry)
                let overflows = ChatLatestFollowPolicy.shouldScrollToEdge(
                    contentHeight: geometry.contentSize.height,
                    containerHeight: readable
                )
                if (overflows && abs(residual) > 1)
                    || (!overflows && geometry.contentOffset.y + geometry.contentInsets.top > 1) {
                    showLatest()
                }
            }
        }
        .onScrollGeometryChange(for: ChatScrollState.self) { geometry in
            let readable = Self.readableViewportHeight(geometry)
            let contentH = geometry.contentSize.height
            let hasContent = readable > 0 && contentH > 0
            let overflows = ChatLatestFollowPolicy.shouldScrollToEdge(
                contentHeight: contentH,
                containerHeight: readable
            )
            let residual = Self.bottomResidual(geometry)
            let topOffset = max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            // While the user is actively dragging/flinging, avoid reporting continuous
            // pixel coordinates so SwiftUI never fires per-frame geometry actions or
            // rebuilds `NativeChatScrollView` at 120 Hz. Only discrete threshold flips
            // (nearTop / nearBottom / pastTop / overflows) cross this boundary.
            let pinnedLayout: ChatScrollState.PinnedLayout? = (followsLatest && !isUserScrolling && !isJumping && hasContent)
                ? ChatScrollState.PinnedLayout(
                    readableHeight: Int(readable.rounded()),
                    contentHeight: Int(contentH.rounded()),
                    bottomInset: Int(geometry.contentInsets.bottom.rounded())
                )
                : nil
            return ChatScrollState(
                hasContent: hasContent,
                overflows: overflows,
                nearBottom: residual <= 44,
                nearTop: hasContent && topOffset < readable,
                pastTop: topOffset > 1,
                pinnedLayout: pinnedLayout
            )
        } action: { _, state in
            runtime.hasContent = state.hasContent
            runtime.overflows = state.overflows
            runtime.nearTop = state.nearTop
            runtime.pastTop = state.pastTop
            if overflowsViewport != state.overflows {
                overflowsViewport = state.overflows
            }
            // Resizing for the keyboard is not a request to stop following.
            if isUserScrolling, !runtime.latestPending, followsLatest != state.nearBottom {
                followsLatest = state.nearBottom
            }
            if let pinned = state.pinnedLayout {
                let previous = runtime.lastPinnedLayout
                runtime.lastPinnedLayout = pinned
                #if os(macOS)
                if previous?.contentHeight != pinned.contentHeight,
                   followsLatest, !isUserScrolling, latestID != nil, pinned.contentHeight > 0 {
                    showLatest()
                }
                #elseif os(iOS)
                if previous != pinned,
                   followsLatest, !isUserScrolling, !isJumping, pinned.contentHeight > 0 {
                    showLatest()
                }
                #endif
            } else {
                runtime.lastPinnedLayout = nil
            }
            loadEarlierIfReading()
        }
    }

    var body: some View {
        measuredTimeline
        .onChange(of: onPullToLoadEarlier == nil) { _, isNil in
            if !isNil { runtime.autoLoadHeld = false }
            loadEarlierIfReading()
        }
        .onChange(of: scrollToLatestRequest) { _, _ in
            requestLatest()
        }
        .onAppear {
            // Explicit landing is needed for overflowing async transcripts only.
            if followsLatest {
                showLatest()
            }
        }
        .onChange(of: latestID) { _, _ in
            runtime.autoLoadHeld = false
            // Later arrivals while still following stay pinned; history reading
            // (followsLatest == false) never steals position here. Load-earlier
            // prepends keep the same latestID so they never trigger this.
            if followsLatest {
                showLatest()
            }
            loadEarlierIfReading()
        }
        .onChange(of: scrollToMessageID) { _, messageID in
            guard let messageID else { return }
            scrollToMessageID = nil
            jump(to: messageID)
        }
        .overlay(alignment: .bottomTrailing) {
            if !followsLatest { ChatJumpToLatestButton(action: requestLatest) }
        }
    }

    /// Lands a message (Your prompts) at the top edge in one unanimated move
    /// (owner, 2026-10-19). Rows far from the viewport only have estimated
    /// heights, so once the rows around the target have realized it settles on
    /// the target again, still without motion.
    private func jump(to messageID: String) {
        followsLatest = false
        // A jump to a message is reading history, like the reader's own scroll.
        runtime.userHasScrolled = true
        isJumping = true
        runtime.jumpGeneration += 1
        let generation = runtime.jumpGeneration
        withoutAnimation { position.scrollTo(id: messageID, anchor: .top) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard generation == runtime.jumpGeneration else { return }
            withoutAnimation { position.scrollTo(id: messageID, anchor: .top) }
            isJumping = false
            loadEarlierIfReading()
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    #if os(iOS)
    private func scrollToHistoryTop() {
        // UIKit delivered the status-bar intent. Let the same SwiftUI position
        // own its landing instead of also running UIKit's offset animation.
        runtime.jumpGeneration += 1
        isJumping = false
        runtime.latestPending = false
        followsLatest = false
        runtime.userHasScrolled = true
        runtime.autoLoadHeld = false
        runtime.topVisibleID = nil
        withoutAnimation { position.scrollTo(edge: .top) }
        loadEarlierIfReading()
    }
    #endif

    private func loadEarlierIfReading() {
        guard let load = onPullToLoadEarlier,
              !runtime.isAutoLoading,
              !runtime.autoLoadHeld,
              !isJumping,
              runtime.hasContent else { return }
        let shouldLoad = !runtime.overflows || (runtime.userHasScrolled && runtime.nearTop)
        guard shouldLoad else { return }
        runtime.isAutoLoading = true
        #if os(macOS)
        let anchor = followsLatest ? nil : runtime.topVisibleID
        #endif
        Task { @MainActor in
            let loaded = await load()
            #if os(iOS)
            // Use the last visible row before the prepend lays out. The reader
            // can reach a different row (or return to latest) during the fetch.
            let anchor = followsLatest || isJumping ? nil : runtime.topVisibleID
            #endif
            if loaded, let anchor {
                withoutAnimation { position.scrollTo(id: anchor, anchor: .top) }
            }
            if !loaded { runtime.autoLoadHeld = true }
            runtime.isAutoLoading = false
        }
    }

    private static func readableViewportHeight(_ geometry: ScrollGeometry) -> CGFloat {
        // SwiftUI's `ScrollGeometry.containerSize` already subtracts `contentInsets`.
        max(0, geometry.containerSize.height)
    }

    private static func bottomResidual(_ geometry: ScrollGeometry) -> CGFloat {
        let minY = -geometry.contentInsets.top
        let maxY = max(minY, geometry.contentSize.height - geometry.containerSize.height - geometry.contentInsets.top)
        return maxY - geometry.contentOffset.y
    }

    private func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        Self.bottomResidual(geometry) <= 44
    }

    private var sizeChangeAnchor: UnitPoint? {
        guard followsLatest else { return nil }
        #if os(macOS)
        // Native anchoring owns reflow; .alignment keeps short conversations at
        // the top. Explicit scroll requests during lazy size estimation can
        // overshoot when a zoom or window resize changes the same geometry.
        return .bottom
        #else
        return overflowsViewport ? .bottom : .top
        #endif
    }

    /// The reader asked for the latest messages. It outranks work already in
    /// flight: a message jump's delayed settle would otherwise drag the view back
    /// into history (reproduced 2026-10-13 when the keyboard rose right after a
    /// Your prompts jump), and a coasting fling would clear following before the
    /// keyboard inset lands.
    private func requestLatest() {
        if isJumping {
            runtime.jumpGeneration += 1
            isJumping = false
        }
        if isUserScrolling { runtime.latestPending = true }
        showLatest()
    }

    private func showLatest() {
        followsLatest = true
        #if os(iOS)
        reconcileToken &+= 1
        #endif
        guard runtime.overflows else {
            if runtime.pastTop {
                withoutAnimation { position.scrollTo(edge: .top) }
            }
            return
        }
        // Once overflow is established, prefer the layout-anchored item without
        // implicit animation so opening/reflow never glides across row estimates.
        withoutAnimation {
            if let latestID {
                position.scrollTo(id: latestID, anchor: .bottom)
            } else {
                position.scrollTo(edge: .bottom)
            }
        }
    }
}

/// iOS 17 keeps the same native safe-area ownership with its ID-based scroll API.
private struct CompatibleChatScrollView<Header: View, Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    private static var bottomID: String { "chat-bottom-anchor" }
    let scrollToLatestRequest: Int
    let latestID: String?
    @Binding var scrollToMessageID: String?
    var onPullToLoadEarlier: (() async -> Bool)?
    var pullProgress: Binding<Double?> = .constant(nil)
    let header: Header
    let content: Content
    @Environment(\.conversationScrollReadAction) private var acknowledgeRead
    @State private var positionID: String?
    @State private var followsLatest = true
    @State private var containerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    #if os(iOS)
    @State private var reconcileToken = 0
    #endif

    var body: some View {
        let verticalMargin = Space.base * 2
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                    header
                    content
                    Color.clear.interfaceFrame(height: 1).id(Self.bottomID)
                }
                .scrollTargetLayout()
                #if os(iOS)
                .installChatScrollInteractions(
                    reconcilesRestingOffset: true,
                    followsLatest: followsLatest,
                    reconcileToken: reconcileToken
                )
                #endif
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    contentHeight = $0
                    if followsLatest { showLatest(proxy) }
                }
            }
            .modifier(ChatPullToLoadEarlier(load: onPullToLoadEarlier, progress: pullProgress))
            .contentMargins(Space.base, for: .scrollContent)
            .scrollIndicators(.hidden)
            #if os(iOS)
            .scrollDismissesKeyboard(.immediately)
            #endif
            // iOS 17 has no scroll-phase callback. Observe the vertical drag alongside
            // native scrolling, without replacing its gesture or scroll-position owner.
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                acknowledgeRead()
            })
            .defaultScrollAnchor(.top)
            .scrollPosition(id: $positionID, anchor: .bottom)
            .onGeometryChange(for: CGFloat.self) {
                max(0, $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom - verticalMargin)
            } action: {
                containerHeight = $0
                if followsLatest { showLatest(proxy) }
            }
            .onChange(of: positionID) { _, next in
                if let next {
                    followsLatest = (next == latestID || next == Self.bottomID)
                }
            }
            .onChange(of: latestID) { _, _ in
                if followsLatest { showLatest(proxy) }
            }
            .onChange(of: scrollToLatestRequest) { _, _ in
                followsLatest = true
                showLatest(proxy)
            }
            .onChange(of: scrollToMessageID) { _, messageID in
                guard let messageID else { return }
                scrollToMessageID = nil
                followsLatest = false
                // The Your prompts landing is the viewport's top edge, reached
                // without motion. `positionID` would use the bottom anchor.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(messageID, anchor: .top) }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsLatest {
                    ChatJumpToLatestButton {
                        followsLatest = true
                        showLatest(proxy)
                    }
                }
            }
        }
    }

    private func showLatest(_ proxy: ScrollViewProxy) {
        #if os(iOS)
        reconcileToken &+= 1
        #endif
        guard ChatLatestFollowPolicy.shouldScrollToEdge(
            contentHeight: contentHeight,
            containerHeight: containerHeight
        ) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(latestID ?? Self.bottomID, anchor: .bottom)
        }
    }
}

/// One geometry observer feeds discrete viewport thresholds plus rest-time
/// layout metrics, so continuous scrolling never fans out into per-frame SwiftUI
/// updates (and avoids the 2026-10-01 AttributeGraph realloc crash).
private struct ChatScrollState: Equatable {
    struct PinnedLayout: Equatable {
        var readableHeight: Int
        var contentHeight: Int
        var bottomInset: Int
    }

    var hasContent: Bool
    var overflows: Bool
    var nearBottom: Bool
    var nearTop: Bool
    var pastTop: Bool
    var pinnedLayout: PinnedLayout?
}

struct ChatJumpToLatestButton: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .interfaceFont(.body.weight(.semibold))
                .foregroundStyle(Palette.inkPrimary)
                .interfaceFrame(width: TouchTarget.minimum, height: TouchTarget.minimum)
                .contentShape(Circle())
                .modifier(FloatingCapsuleSurface(shape: Circle(), interactive: true, reduceTransparency: reduceTransparency, colorScheme: colorScheme))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text("chat.jump_to_latest"))
        .interfacePadding(.trailing, Space.base)
        .interfacePadding(.bottom, Space.sm)
    }
}

#if os(iOS)
private struct IOSChatTopEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}
#endif

/// Shared floating surface for transient notices, jump buttons, and terminal overlays:
/// uses iOS/macOS 26 Liquid Glass when available with solid Reduce Transparency fallback.
struct FloatingCapsuleSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive: Bool = false
    let reduceTransparency: Bool
    let colorScheme: ColorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Palette.elevatedCanvas, in: shape)
                .overlay(shape.strokeBorder(Palette.inkPrimary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 6, y: 2)
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Palette.inkPrimary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.10), radius: 8, y: 2)
        }
    }
}
