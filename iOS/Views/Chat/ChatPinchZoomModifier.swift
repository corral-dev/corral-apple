#if os(iOS)
import SwiftUI
import UIKit

/// Configuration passed from `SessionDetailView` to the enclosing `UIScrollView`
/// pinch installer inside `ChatScrollView`.
struct ChatPinchZoomConfig {
    var isEnabled: Bool
    var currentScale: Double
    var onLiveScaleChange: (Double?) -> Void
    var onCommitScale: (Double) -> Void
}

private struct ChatPinchZoomConfigKey: EnvironmentKey {
    static let defaultValue: ChatPinchZoomConfig? = nil
}

extension EnvironmentValues {
    var chatPinchZoomConfig: ChatPinchZoomConfig? {
        get { self[ChatPinchZoomConfigKey.self] }
        set { self[ChatPinchZoomConfigKey.self] = newValue }
    }
}

extension View {
    func chatPinchZoom(
        isEnabled: Bool,
        currentScale: Double,
        onLiveScaleChange: @escaping (Double?) -> Void,
        onCommitScale: @escaping (Double) -> Void
    ) -> some View {
        environment(\.chatPinchZoomConfig, ChatPinchZoomConfig(
            isEnabled: isEnabled,
            currentScale: currentScale,
            onLiveScaleChange: onLiveScaleChange,
            onCommitScale: onCommitScale
        ))
    }

    /// Attach to the native timeline for pinch over `UITextView` bubbles,
    /// status-bar scroll-to-top routing, and idle resting-offset reconciliation.
    func installChatScrollInteractions(
        onScrollToTop: (() -> Void)? = nil,
        reconcilesRestingOffset: Bool = false,
        followsLatest: Bool = false,
        isJumping: Bool = false,
        isUserScrolling: Bool = false,
        reconcileToken: Int = 0
    ) -> some View {
        background {
            ChatScrollPinchInstaller(
                onScrollToTop: onScrollToTop,
                reconcilesRestingOffset: reconcilesRestingOffset,
                followsLatest: followsLatest,
                isJumping: isJumping,
                isUserScrolling: isUserScrolling,
                reconcileToken: reconcileToken
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct ChatScrollPinchInstaller: UIViewRepresentable {
    @Environment(\.chatPinchZoomConfig) private var config
    var onScrollToTop: (() -> Void)?
    var reconcilesRestingOffset: Bool
    var followsLatest: Bool
    var isJumping: Bool
    var isUserScrolling: Bool
    var reconcileToken: Int

    func makeCoordinator() -> ChatPinchZoomCoordinator {
        ChatPinchZoomCoordinator(config: config)
    }

    func makeUIView(context: Context) -> ChatPinchAnchorView {
        let view = ChatPinchAnchorView()
        view.coordinator = context.coordinator
        view.onScrollToTop = onScrollToTop
        view.updateReconcileState(
            enabled: reconcilesRestingOffset,
            followsLatest: followsLatest,
            isJumping: isJumping,
            isUserScrolling: isUserScrolling,
            token: reconcileToken
        )
        view.attachIfNeeded()
        return view
    }

    func updateUIView(_ uiView: ChatPinchAnchorView, context: Context) {
        context.coordinator.update(config: config)
        uiView.coordinator = context.coordinator
        uiView.onScrollToTop = onScrollToTop
        uiView.attachIfNeeded()
        uiView.updateReconcileState(
            enabled: reconcilesRestingOffset,
            followsLatest: followsLatest,
            isJumping: isJumping,
            isUserScrolling: isUserScrolling,
            token: reconcileToken
        )
    }

    static func dismantleUIView(_ uiView: ChatPinchAnchorView, coordinator: ChatPinchZoomCoordinator) {
        uiView.detach()
    }
}

final class ChatPinchAnchorView: UIView {
    private static let maxConsecutiveCorrections = 8

    weak var coordinator: ChatPinchZoomCoordinator?
    var onScrollToTop: (() -> Void)?
    private var reconcilesRestingOffset = false
    private var followsLatest = false
    private var isJumping = false
    private var isUserScrolling = false
    private var appliedReconcileToken: Int?
    private var reconcileScheduled = false
    private var isPerformingReconcile = false
    private var consecutiveCorrections = 0
    private weak var attachedScrollView: UIScrollView?
    private var scrollToTopDelegate: ChatHistoryTopDelegate?
    private var retryScheduled = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil {
            detach()
        } else {
            attachIfNeeded()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachIfNeeded()
            if reconcilesRestingOffset {
                consecutiveCorrections = 0
                scheduleReconcile()
            }
        }
    }

    func updateReconcileState(
        enabled: Bool,
        followsLatest: Bool,
        isJumping: Bool,
        isUserScrolling: Bool,
        token: Int
    ) {
        let followBecameActive = !self.followsLatest && followsLatest
        let stoppedUserScroll = self.isUserScrolling && !isUserScrolling
        let tokenChanged = appliedReconcileToken != token
        self.reconcilesRestingOffset = enabled
        self.followsLatest = followsLatest
        self.isJumping = isJumping
        self.isUserScrolling = isUserScrolling
        self.appliedReconcileToken = token
        if let scroll = attachedScrollView {
            installScrollDelegate(on: scroll)
        }
        guard enabled else {
            consecutiveCorrections = 0
            return
        }
        if tokenChanged || followBecameActive || stoppedUserScroll {
            consecutiveCorrections = 0
            scheduleReconcile()
        }
    }

    func attachIfNeeded() {
        if let scroll = enclosingScrollView {
            let needsAttach = attachedScrollView !== scroll
            if needsAttach {
                detach()
                attachedScrollView = scroll
                coordinator?.attach(to: scroll)
            }
            let needsDelegate = scrollToTopDelegate == nil || scroll.delegate !== scrollToTopDelegate
            if needsAttach || needsDelegate {
                installScrollDelegate(on: scroll)
                if reconcilesRestingOffset {
                    consecutiveCorrections = 0
                    scheduleReconcile()
                }
            } else if let delegate = scrollToTopDelegate {
                delegate.onScrollToTop = onScrollToTop
            }
        } else if superview != nil {
            scheduleRetry()
        }
    }

    func detach() {
        retryScheduled = false
        reconcileScheduled = false
        consecutiveCorrections = 0
        if let scroll = attachedScrollView {
            coordinator?.detach(from: scroll)
            removeScrollDelegate(from: scroll)
            attachedScrollView = nil
        }
    }

    private func installScrollDelegate(on scroll: UIScrollView) {
        guard onScrollToTop != nil || reconcilesRestingOffset else {
            removeScrollDelegate(from: scroll)
            return
        }
        let insetHandler: (() -> Void)? = reconcilesRestingOffset ? { [weak self] in
            self?.handleAdjustedInsetChange()
        } : nil
        let idleScrollHandler: ((UIScrollView) -> Void)? = reconcilesRestingOffset ? { [weak self] scroll in
            self?.handleIdleProgrammaticScroll(scroll)
        } : nil
        if let delegate = scrollToTopDelegate {
            delegate.onScrollToTop = onScrollToTop
            delegate.onAdjustedContentInsetChange = insetHandler
            delegate.onDidScroll = idleScrollHandler
            if scroll.delegate !== delegate {
                if let wrapped = scroll.delegate as? ChatHistoryTopDelegate {
                    delegate.forwardingDelegate = wrapped.forwardingDelegate
                } else {
                    delegate.forwardingDelegate = scroll.delegate
                }
                scroll.delegate = delegate
            }
        } else {
            let target = (scroll.delegate as? ChatHistoryTopDelegate)?.forwardingDelegate ?? scroll.delegate
            let delegate = ChatHistoryTopDelegate(
                forwarding: target,
                onScrollToTop: onScrollToTop,
                onAdjustedContentInsetChange: insetHandler,
                onDidScroll: idleScrollHandler
            )
            scrollToTopDelegate = delegate
            scroll.delegate = delegate
        }
    }

    private func removeScrollDelegate(from scroll: UIScrollView) {
        if let delegate = scrollToTopDelegate, scroll.delegate === delegate {
            scroll.delegate = delegate.forwardingDelegate
        }
        scrollToTopDelegate = nil
    }

    private func handleAdjustedInsetChange() {
        guard reconcilesRestingOffset else { return }
        consecutiveCorrections = 0
        scheduleReconcile()
    }

    private func handleIdleProgrammaticScroll(_ scroll: UIScrollView) {
        guard reconcilesRestingOffset,
              !isPerformingReconcile,
              !isJumping,
              !isUserScrolling,
              !scroll.isTracking,
              !scroll.isDragging,
              !scroll.isDecelerating,
              scroll.panGestureRecognizer.state == .possible,
              scroll.bounds.height > 1,
              scroll.contentSize.height > 0 else { return }
        let insets = scroll.adjustedContentInset
        let minY = -insets.top
        let maxY = max(minY, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
        let y = scroll.contentOffset.y
        if (followsLatest && abs(y - maxY) > 1) || (!followsLatest && (y > maxY + 1 || y < minY - 1)) {
            scheduleReconcile()
        }
    }

    private func scheduleReconcile() {
        guard reconcilesRestingOffset, !reconcileScheduled else { return }
        reconcileScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reconcileScheduled = false
            self.performReconcile()
        }
    }

    /// Clamps dead overscroll when `LazyVStack` shrinks content at rest and pins
    /// overflowing transcripts flush to `maxOffsetY` while `followsLatest` is active.
    private func performReconcile() {
        guard reconcilesRestingOffset,
              let scroll = attachedScrollView,
              scroll.window != nil,
              scroll.bounds.width > 1,
              scroll.bounds.height > 1,
              scroll.contentSize.height > 0,
              !isJumping,
              !isUserScrolling,
              !scroll.isTracking,
              !scroll.isDragging,
              !scroll.isDecelerating,
              scroll.panGestureRecognizer.state == .possible else {
            consecutiveCorrections = 0
            return
        }
        let insets = scroll.adjustedContentInset
        let targetX = -insets.left
        let minY = -insets.top
        let maxY = max(minY, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
        let current = scroll.contentOffset
        let targetY: CGFloat
        if followsLatest {
            targetY = maxY
        } else if current.y > maxY + 0.5 {
            targetY = maxY
        } else if current.y < minY - 0.5 {
            targetY = minY
        } else {
            consecutiveCorrections = 0
            return
        }
        guard abs(current.x - targetX) > 0.5 || abs(current.y - targetY) > 0.5 else {
            consecutiveCorrections = 0
            return
        }
        guard consecutiveCorrections < Self.maxConsecutiveCorrections else { return }
        consecutiveCorrections += 1
        let previousContentHeight = scroll.contentSize.height
        isPerformingReconcile = true
        scroll.setContentOffset(CGPoint(x: targetX, y: targetY), animated: false)
        scroll.layoutIfNeeded()
        isPerformingReconcile = false
        let settledInsets = scroll.adjustedContentInset
        let settledMinY = -settledInsets.top
        let settledMaxY = max(
            settledMinY,
            scroll.contentSize.height + settledInsets.bottom - scroll.bounds.height
        )
        let needsFollowUp = abs(scroll.contentSize.height - previousContentHeight) > 0.5
            || (followsLatest && abs(scroll.contentOffset.y - settledMaxY) > 0.5)
            || (!followsLatest && scroll.contentOffset.y > settledMaxY + 0.5)
        if needsFollowUp {
            scheduleReconcile()
        } else {
            consecutiveCorrections = 0
        }
    }

    private var enclosingScrollView: UIScrollView? {
        var cursor = superview
        while let view = cursor {
            if let scroll = view as? UIScrollView {
                return scroll
            }
            cursor = view.superview
        }
        return nil
    }

    private func scheduleRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            retryScheduled = false
            guard attachedScrollView == nil, enclosingScrollView != nil else { return }
            attachIfNeeded()
        }
    }
}

/// Intercepts the status-bar callback and observes inset updates while forwarding
/// all public and private UIKit/SwiftUI scroll-view delegate selectors via ObjC fast forwarding.
@MainActor
private final class ChatHistoryTopDelegate: NSObject, UIScrollViewDelegate {
    nonisolated(unsafe) weak var forwardingDelegate: (any UIScrollViewDelegate)?
    var onScrollToTop: (() -> Void)?
    var onAdjustedContentInsetChange: (() -> Void)?
    var onDidScroll: ((UIScrollView) -> Void)?

    init(
        forwarding delegate: (any UIScrollViewDelegate)?,
        onScrollToTop: (() -> Void)?,
        onAdjustedContentInsetChange: (() -> Void)? = nil,
        onDidScroll: ((UIScrollView) -> Void)? = nil
    ) {
        forwardingDelegate = delegate
        self.onScrollToTop = onScrollToTop
        self.onAdjustedContentInsetChange = onAdjustedContentInsetChange
        self.onDidScroll = onDidScroll
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        guard let aSelector else { return false }
        return forwardingDelegate?.responds(to: aSelector) ?? false
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let aSelector,
           !super.responds(to: aSelector),
           let target = forwardingDelegate,
           target.responds(to: aSelector) {
            return target
        }
        return super.forwardingTarget(for: aSelector)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        forwardingDelegate?.scrollViewDidScroll?(scrollView)
        onDidScroll?(scrollView)
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard let onScrollToTop else {
            return forwardingDelegate?.scrollViewShouldScrollToTop?(scrollView) ?? true
        }
        if forwardingDelegate?.scrollViewShouldScrollToTop?(scrollView) != false {
            onScrollToTop()
        }
        return false
    }

    func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        forwardingDelegate?.scrollViewDidChangeAdjustedContentInset?(scrollView)
        onAdjustedContentInsetChange?()
    }
}

@MainActor
final class ChatPinchZoomCoordinator: NSObject, UIGestureRecognizerDelegate {
    var isEnabled: Bool
    var currentScale: Double
    var onLiveScaleChange: (Double?) -> Void
    var onCommitScale: (Double) -> Void

    let recognizer = UIPinchGestureRecognizer()
    private var startScale: Double?
    private var appliedLiveScale: Double?

    init(config: ChatPinchZoomConfig?) {
        self.isEnabled = config?.isEnabled ?? false
        self.currentScale = config?.currentScale ?? MobileZoomPreferences.chatDefaultScale
        self.onLiveScaleChange = config?.onLiveScaleChange ?? { _ in }
        self.onCommitScale = config?.onCommitScale ?? { _ in }
        super.init()
        recognizer.cancelsTouchesInView = true
        recognizer.isEnabled = self.isEnabled
        recognizer.delegate = self
        recognizer.addTarget(self, action: #selector(handle(_:)))
    }

    func update(config: ChatPinchZoomConfig?) {
        let nextEnabled = config?.isEnabled ?? false
        isEnabled = nextEnabled
        currentScale = config?.currentScale ?? MobileZoomPreferences.chatDefaultScale
        onLiveScaleChange = config?.onLiveScaleChange ?? { _ in }
        onCommitScale = config?.onCommitScale ?? { _ in }
        recognizer.isEnabled = nextEnabled
        if !nextEnabled {
            startScale = nil
            appliedLiveScale = nil
        }
    }

    func attach(to scrollView: UIScrollView) {
        if let previous = recognizer.view, previous !== scrollView {
            previous.removeGestureRecognizer(recognizer)
        }
        if recognizer.view !== scrollView {
            scrollView.addGestureRecognizer(recognizer)
        }
    }

    func detach(from scrollView: UIScrollView) {
        if recognizer.view === scrollView {
            scrollView.removeGestureRecognizer(recognizer)
        }
        startScale = nil
        appliedLiveScale = nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        isEnabled
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Cooperate with vertical ScrollView and capped bubble inner pan gestures,
        // without interfering with long-press range selection or taps.
        otherGestureRecognizer is UIPanGestureRecognizer
    }

    @objc func handle(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard isEnabled else { return }
            if let scroll = recognizer.view as? UIScrollView {
                let pan = scroll.panGestureRecognizer
                if pan.state == .began || pan.state == .changed {
                    pan.isEnabled = false
                    pan.isEnabled = true
                }
            }
            startScale = currentScale
            appliedLiveScale = nil
        case .changed:
            guard isEnabled else { return }
            let base = startScale ?? currentScale
            if startScale == nil {
                startScale = base
            }
            let candidate = MobileZoomPreferences.scaledChatScale(
                from: base,
                magnification: Double(recognizer.scale)
            )
            if MobileZoomPreferences.shouldApplyLiveChatScale(
                candidate,
                current: appliedLiveScale ?? base
            ) {
                appliedLiveScale = candidate
                onLiveScaleChange(candidate)
            }
        case .ended:
            guard let base = startScale else { return }
            let final = MobileZoomPreferences.scaledChatScale(
                from: base,
                magnification: Double(recognizer.scale)
            )
            startScale = nil
            appliedLiveScale = nil
            onLiveScaleChange(nil)
            onCommitScale(final)
        case .cancelled, .failed:
            guard startScale != nil else { return }
            let committed = appliedLiveScale
            startScale = nil
            appliedLiveScale = nil
            onLiveScaleChange(nil)
            if let committed {
                onCommitScale(committed)
            }
        default:
            break
        }
    }
}
#endif
