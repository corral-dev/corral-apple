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
    @Environment(\.interfaceScale) private var interfaceScale
    var load: (() async -> Bool)?
    @Binding var progress: Double?
    @State private var requested = false
    @State private var pull = ChatHistoryPullState()
    @State private var didPulse = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
                } action: { _, distance in
                    guard load != nil, !requested else { return }
                    pull.update(distance: Double(distance))
                    // Fast scrolling reports geometry every frame: only touch the
                    // owner's state when the ring value actually changes, or the
                    // whole conversation rebuilds per frame.
                    let next = pull.progress
                    if progress != next { progress = next }
                    pulseIfArmed()
                }
                .onScrollPhaseChange { oldPhase, phase, context in
                    if phase == .interacting, oldPhase != .interacting {
                        pull.begin()
                        didPulse = false
                        let distance = max(0, -(context.geometry.contentOffset.y + context.geometry.contentInsets.top))
                        pull.update(distance: Double(distance))
                        pulseIfArmed()
                    }
                    // Release precedes deceleration. Waiting for idle loses the
                    // armed state as the rubber band returns to zero.
                    if oldPhase == .interacting,
                       phase == .decelerating || phase == .idle {
                        let shouldLoad = pull.release()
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
                    pull.reset()
                    requested = false
                    if progress != nil { progress = nil }
                }
        } else {
            content
        }
    }

    private func pulseIfArmed() {
        guard pull.progress == 1, !didPulse else { return }
        didPulse = true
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
    @State private var position = ScrollPosition(idType: String.self)
    @State private var followsLatest = true
    @State private var isUserScrolling = false
    @State private var isReadingScroll = false
    /// Readable height between top and bottom scroll insets (`bounds - top - bottom`).
    @State private var readableHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var bottomInset: CGFloat = 0
    @State private var distanceFromTop: CGFloat = 0
    @State private var userHasScrolled = false
    @State private var topVisibleID: String?
    @State private var isAutoLoading = false
    /// A fetch that brought nothing waits for the next scroll gesture, never per frame.
    @State private var autoLoadHeld = false
    /// A message jump is settling; automatic earlier loading would shift its target.
    @State private var isJumping = false
    @State private var jumpGeneration = 0
    /// An explicit latest request (composer focus, send, jump button) arrived
    /// while the reader's fling was still coasting. Coasting must not cancel it:
    /// it lands again once the scroll comes to rest; a new drag withdraws it.
    @State private var latestPending = false
    /// Geometry fires every frame while scrolling: read acknowledgements are
    /// throttled here (the phase change already acks the gesture start).
    /// Without this each frame sent its own mark-read RPC.
    @State private var lastReadAck = Date.distantPast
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
            if topVisibleID != next { topVisibleID = next }
        }
        .onScrollPhaseChange { oldPhase, phase, context in
            let wasUserScrolling = isUserScrolling
            let scrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            if wasUserScrolling != scrolling { isUserScrolling = scrolling }
            // Tracking is only a touch, and animating can be an automatic jump.
            let reading = phase == .interacting || phase == .decelerating
            if isReadingScroll != reading { isReadingScroll = reading }
            if phase == .interacting {
                acknowledgeRead()
                lastReadAck = Date.now
            }
            if scrolling, !wasUserScrolling {
                if !userHasScrolled { userHasScrolled = true }
                if autoLoadHeld { autoLoadHeld = false }
            }
            // A fresh drag is the reader's own choice and withdraws a pending request.
            if latestPending, phase == .interacting, oldPhase != .interacting { latestPending = false }
            // Idle alone must not clear the initial follow: at open the viewport
            // briefly reports top before the bottom anchor settles, and clearing
            // here would strand a long transcript at the oldest messages.
            // User-driven phases already cover drag + momentum end state.
            if scrolling, !latestPending {
                let nearBottom = isNearBottom(context.geometry)
                if followsLatest != nearBottom { followsLatest = nearBottom }
            }
            if latestPending, !scrolling {
                latestPending = false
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
            let residual = Self.bottomResidual(geometry)
            let topOffset = max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            return ChatScrollState(
                readableHeight: readable,
                contentHeight: geometry.contentSize.height,
                bottomInset: geometry.contentInsets.bottom,
                nearBottom: residual <= 44,
                distanceFromTop: topOffset
            )
        } action: { _, state in
            // Geometry fires every display frame during a fling: only promote
            // values that actually moved, or every frame rebuilds this view and
            // re-drives the pull-progress owner above it.
            if abs(readableHeight - state.readableHeight) > 0.5 { readableHeight = state.readableHeight }
            if abs(contentHeight - state.contentHeight) > 0.5 { contentHeight = state.contentHeight }
            if abs(bottomInset - state.bottomInset) > 0.5 { bottomInset = state.bottomInset }
            if abs(distanceFromTop - state.distanceFromTop) > 0.5 { distanceFromTop = state.distanceFromTop }
            // A result arriving during this drag/momentum is read on its next move,
            // throttled: the gesture start already acked above.
            // The metadata store gates duplicates before any write or RPC.
            if isReadingScroll, Date.now.timeIntervalSince(lastReadAck) > 1.5 {
                lastReadAck = Date.now
                acknowledgeRead()
            }
            // Resizing for the keyboard is not a request to stop following.
            if isUserScrolling, !latestPending, followsLatest != state.nearBottom { followsLatest = state.nearBottom }
            loadEarlierIfReading()
        }
    }

    var body: some View {
        measuredTimeline
        .onChange(of: onPullToLoadEarlier == nil) { _, isNil in
            if !isNil { autoLoadHeld = false }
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
            autoLoadHeld = false
            // Later arrivals while still following stay pinned; history reading
            // (followsLatest == false) never steals position here. Load-earlier
            // prepends keep the same latestID so they never trigger this.
            if followsLatest {
                showLatest()
            }
            loadEarlierIfReading()
        }
        #if os(macOS)
        .onChange(of: contentHeight) { _, newHeight in
            // Replacing the loaded window (cached tail, then the host's newer
            // window) leaves the lazy stack at an offset computed from
            // estimated rows, with none realized there: the pane stays blank
            // until the reader scrolls. Re-anchor once the real height lands.
            guard followsLatest, !isUserScrolling, latestID != nil, newHeight > 0 else { return }
            showLatest()
        }
        #endif
        #if os(iOS)
        .onChange(of: contentHeight) { _, newHeight in
            // Re-pin on both growth and shrinkage (lazy row realization, compact
            // tool-capsule collapse, cached-tail to watch-snapshot replacement, or
            // question card dismissal) while following latest and not dragging.
            guard followsLatest, !isUserScrolling, !isJumping, newHeight > 0 else { return }
            showLatest()
        }
        .onChange(of: readableHeight) { oldHeight, newHeight in
            // Safe-area, composer, and keyboard resizes follow latest accurately.
            guard followsLatest, !isUserScrolling, !isJumping, newHeight > 0, oldHeight != newHeight else { return }
            showLatest()
        }
        .onChange(of: bottomInset) { oldInset, newInset in
            guard followsLatest, !isUserScrolling, !isJumping, oldInset != newInset else { return }
            showLatest()
        }
        #endif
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
        userHasScrolled = true
        isJumping = true
        jumpGeneration += 1
        let generation = jumpGeneration
        withoutAnimation { position.scrollTo(id: messageID, anchor: .top) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard generation == jumpGeneration else { return }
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
        jumpGeneration += 1
        isJumping = false
        latestPending = false
        followsLatest = false
        userHasScrolled = true
        autoLoadHeld = false
        withoutAnimation { position.scrollTo(edge: .top) }
        loadEarlierIfReading()
    }
    #endif

    private func loadEarlierIfReading() {
        guard let load = onPullToLoadEarlier, !isAutoLoading, !autoLoadHeld, !isJumping,
              ChatAutoLoadEarlierPolicy.shouldLoad(
                  contentHeight: contentHeight,
                  containerHeight: readableHeight,
                  distanceFromTop: distanceFromTop,
                  userHasScrolled: userHasScrolled
              ) else { return }
        isAutoLoading = true
        #if os(macOS)
        let anchor = followsLatest ? nil : topVisibleID
        #endif
        Task { @MainActor in
            let loaded = await load()
            #if os(iOS)
            // Use the last visible row before the prepend lays out. The reader
            // can reach a different row (or return to latest) during the fetch.
            let anchor = followsLatest || isJumping ? nil : topVisibleID
            #endif
            if loaded, let anchor {
                withoutAnimation { position.scrollTo(id: anchor, anchor: .top) }
            }
            if !loaded { autoLoadHeld = true }
            isAutoLoading = false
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
        return ChatLatestFollowPolicy.shouldScrollToEdge(
            contentHeight: contentHeight,
            containerHeight: readableHeight
        ) ? .bottom : .top
        #endif
    }

    /// The reader asked for the latest messages. It outranks work already in
    /// flight: a message jump's delayed settle would otherwise drag the view back
    /// into history (reproduced 2026-10-13 when the keyboard rose right after a
    /// Your prompts jump), and a coasting fling would clear following before the
    /// keyboard inset lands.
    private func requestLatest() {
        if isJumping {
            jumpGeneration += 1
            isJumping = false
        }
        if isUserScrolling { latestPending = true }
        showLatest()
    }

    private func showLatest() {
        followsLatest = true
        #if os(iOS)
        reconcileToken &+= 1
        #endif
        guard ChatLatestFollowPolicy.shouldScrollToEdge(
            contentHeight: contentHeight,
            containerHeight: readableHeight
        ) else {
            if distanceFromTop > 1 {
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

/// One geometry observer feeds container/content size plus the follow flag, so the
/// ScrollView doesn't fan out into separate LazyPreference combiners per metric
/// (2026-10-01真机 AttributeGraph realloc crash during DisplayList commit).
private struct ChatScrollState: Equatable {
    var readableHeight: CGFloat
    var contentHeight: CGFloat
    var bottomInset: CGFloat
    var nearBottom: Bool
    var distanceFromTop: CGFloat
}

struct ChatJumpToLatestButton: View {
    @Environment(\.interfaceScale) private var interfaceScale
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .interfaceFont(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .interfaceFrame(width: TouchTarget.minimum, height: TouchTarget.minimum)
                .contentShape(Circle())
                .background(.bar, in: Circle())
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text("chat.jump_to_latest"))
        .interfacePadding(.trailing, Space.base)
        .interfacePadding(.bottom, Space.sm)
    }
}
