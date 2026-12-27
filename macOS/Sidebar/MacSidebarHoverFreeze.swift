import AppKit
import Observation
import SwiftUI

/// Tracks pointer hover over the sidebar list container so background structural
/// mutations stay frozen while the user is aiming to click, and flush cleanly on exit.
@MainActor
@Observable
final class MacSidebarHoverFreezeState {
    /// Kept `@ObservationIgnored` so hover enter/exit never triggers an unnecessary
    /// SwiftUI body evaluation unless a deferred structural update actually needs to flush.
    @ObservationIgnored private(set) var isPointerHoveringList = false
    /// Invoked synchronously when the pointer enters the list container so the buffer
    /// anchors its last rendered non-empty sections before any background arrival.
    @ObservationIgnored var onHoverWillEnter: (() -> Void)?
    /// Queried on exit to decide whether SwiftUI must re-evaluate to flush deferred diffs.
    @ObservationIgnored var hasDeferredStructuralUpdate: (() -> Bool)?
    /// Invoked on exit when no structural diff was deferred so the buffer clears cleanly.
    @ObservationIgnored var onHoverDidExitWithoutFlush: (() -> Void)?
    @ObservationIgnored private var pendingExitWorkItem: DispatchWorkItem?

    /// Bumped by explicit user actions (filter, mode switch, host switch, pin/delete/new,
    /// locate current session) so they apply immediately and rebase the freeze.
    private(set) var rebaseGeneration: UInt64 = 0
    /// Bumped when pointer exits with pending deferred updates so the sidebar flushes cleanly.
    private(set) var exitFlushGeneration: UInt64 = 0

    func setHovering(_ hovering: Bool, graceDelay: TimeInterval = 0) {
        pendingExitWorkItem?.cancel()
        pendingExitWorkItem = nil

        if hovering {
            guard !isPointerHoveringList else { return }
            isPointerHoveringList = true
            onHoverWillEnter?()
            return
        }

        guard isPointerHoveringList else { return }
        if graceDelay > 0 {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.commitExit()
                }
            }
            pendingExitWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + graceDelay, execute: item)
        } else {
            commitExit()
        }
    }

    private func commitExit() {
        pendingExitWorkItem = nil
        guard isPointerHoveringList else { return }
        isPointerHoveringList = false
        if hasDeferredStructuralUpdate?() ?? true {
            exitFlushGeneration &+= 1
        } else {
            onHoverDidExitWithoutFlush?()
        }
    }

    func rebase() {
        rebaseGeneration &+= 1
    }
}

/// Container-level AppKit hover tracker attached to the sidebar `NSScrollView`.
/// Uses `.activeAlways` + `.inVisibleRect` so even visible inactive windows
/// never jump right before a first click, excludes `.safeAreaBar` footer chrome,
/// keeps freeze intact while a right-click `NSMenu` is open, clears immediately
/// on window close/miniaturize/occlusion/app-hide, and returns `nil` from `hitTest(_:)`
/// so it never intercepts clicks or drag gestures.
struct MacSidebarHoverFreezeTracker: NSViewRepresentable {
    let state: MacSidebarHoverFreezeState

    func makeNSView(context: Context) -> TrackerHostView {
        let view = TrackerHostView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: TrackerHostView, context: Context) {
        context.coordinator.state = state
        context.coordinator.attachIfNeeded(from: nsView)
    }

    static func dismantleNSView(_ nsView: TrackerHostView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    final class TrackerHostView: NSView {
        weak var coordinator: Coordinator?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                coordinator?.attachIfNeeded(from: self)
            } else {
                coordinator?.tearDown()
            }
        }
    }

    @MainActor
    final class Coordinator: NSResponder {
        /// Brief pointer-exit grace so crossing a thin edge or scrollbar never flickers,
        /// cancelled immediately if the pointer re-enters.
        private static let exitGraceDelay: TimeInterval = 0.15

        var state: MacSidebarHoverFreezeState
        private weak var observedScrollView: NSScrollView?
        private weak var observedWindow: NSWindow?
        private var trackingArea: NSTrackingArea?
        private var notificationTokens: [NSObjectProtocol] = []
        private var attachRetryCount = 0
        private var activeMenuDepth = 0

        init(state: MacSidebarHoverFreezeState) {
            self.state = state
            super.init()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        isolated deinit {
            if let trackingArea {
                observedScrollView?.removeTrackingArea(trackingArea)
            }
            for token in notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func attachIfNeeded(from host: NSView) {
            guard let window = host.window else { return }
            if let scrollView = observedScrollView, scrollView.window === window, trackingArea != nil {
                return
            }
            guard let scrollView = findSidebarScrollView(near: host) else {
                if attachRetryCount < 6 {
                    attachRetryCount += 1
                    let delay = 0.08 * Double(attachRetryCount)
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak host] in
                        guard let self, let host, host.window != nil else { return }
                        self.attachIfNeeded(from: host)
                    }
                }
                return
            }
            attachRetryCount = 0
            detach()
            observedScrollView = scrollView
            observedWindow = window

            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            trackingArea = area
            scrollView.addTrackingArea(area)

            let center = NotificationCenter.default
            notificationTokens.append(
                center.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.tearDown()
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSWindow.didMiniaturizeNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.activeMenuDepth = 0
                        self?.state.setHovering(false)
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self, weak window] _ in
                    Task { @MainActor in
                        guard let self, let window else { return }
                        if !window.occlusionState.contains(.visible) {
                            self.activeMenuDepth = 0
                            self.state.setHovering(false)
                        }
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSApplication.didHideNotification,
                    object: NSApp,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.activeMenuDepth = 0
                        self?.state.setHovering(false)
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSMenu.didBeginTrackingNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.activeMenuDepth += 1
                    }
                }
            )
            notificationTokens.append(
                center.addObserver(
                    forName: NSMenu.didEndTrackingNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.activeMenuDepth = max(0, self.activeMenuDepth - 1)
                        if self.activeMenuDepth == 0 {
                            self.syncPointerContainment()
                        }
                    }
                }
            )

            // Sync immediately if the pointer is already inside the list container.
            syncPointerContainment()
        }

        func tearDown() {
            detach()
            activeMenuDepth = 0
            state.setHovering(false)
        }

        private func detach() {
            if let trackingArea {
                observedScrollView?.removeTrackingArea(trackingArea)
                self.trackingArea = nil
            }
            for token in notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notificationTokens.removeAll()
            observedScrollView = nil
            observedWindow = nil
        }

        override func mouseEntered(with event: NSEvent) {
            guard let trackingArea, event.trackingArea === trackingArea,
                  let scrollView = observedScrollView else { return }
            if containsListPoint(event.locationInWindow, in: scrollView) {
                state.setHovering(true)
            }
        }

        override func mouseMoved(with event: NSEvent) {
            // AppKit only permits `event.trackingArea` on mouseEntered/mouseExited/cursorUpdate;
            // accessing it on mouseMoved raises NSInternalInconsistencyException (NSEvent.m:3861).
            guard trackingArea != nil,
                  let scrollView = observedScrollView,
                  let window = scrollView.window,
                  event.window === window else { return }
            if containsListPoint(event.locationInWindow, in: scrollView) {
                state.setHovering(true)
            } else if activeMenuDepth == 0 {
                state.setHovering(false, graceDelay: Self.exitGraceDelay)
            }
        }

        override func mouseExited(with event: NSEvent) {
            guard let trackingArea, event.trackingArea === trackingArea else { return }
            guard activeMenuDepth == 0 else { return }
            state.setHovering(false, graceDelay: Self.exitGraceDelay)
        }

        /// Excludes SwiftUI's `.safeAreaBar` footer chrome reserved via `contentInsets`
        /// so hovering the bottom machine/settings bar does not freeze the session list.
        private func containsListPoint(_ pointInWindow: NSPoint, in scrollView: NSScrollView) -> Bool {
            let frame = scrollView.convert(scrollView.visibleRect, to: nil)
            let insets = scrollView.contentInsets
            return NSRect(
                x: frame.minX + insets.left,
                y: frame.minY + insets.bottom,
                width: max(0, frame.width - insets.left - insets.right),
                height: max(0, frame.height - insets.top - insets.bottom)
            ).contains(pointInWindow)
        }

        private func syncPointerContainment() {
            guard let scrollView = observedScrollView,
                  let window = scrollView.window,
                  window.isVisible,
                  window.occlusionState.contains(.visible),
                  !NSApp.isHidden else {
                state.setHovering(false)
                return
            }
            let ptInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            state.setHovering(containsListPoint(ptInWindow, in: scrollView))
        }

        private func findSidebarScrollView(near view: NSView) -> NSScrollView? {
            if let scroll = view.enclosingScrollView, scroll.documentView is NSOutlineView {
                return scroll
            }
            var ancestor: NSView? = view
            for _ in 0..<8 {
                guard let current = ancestor else { break }
                if let outline = firstOutline(in: current), let scroll = outline.enclosingScrollView {
                    return scroll
                }
                ancestor = current.superview
            }
            return nil
        }

        private func firstOutline(in root: NSView) -> NSOutlineView? {
            if let outline = root as? NSOutlineView { return outline }
            for sub in root.subviews {
                if let found = firstOutline(in: sub) { return found }
            }
            return nil
        }
    }
}
