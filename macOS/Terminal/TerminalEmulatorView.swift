import AppKit
import SwiftTerm
import SwiftUI

/// The agent's own TUI in a pane: SwiftTerm's AppKit terminal fed by the
/// host's raw stream. Scrollback, selection and copy are local; keys, input
/// methods and mouse reports go to the agent; app/system ⌘ shortcuts stay with
/// the app while unclaimed ⌘ chords map to Control in Agent TUI panes.
/// The terminal belongs to `MacTerminalSessions`, not to this pane: the pane
/// only lends it a place, so hiding or rebuilding the pane keeps its screen.
struct TerminalEmulator: NSViewRepresentable {
    let host: TerminalHostView
    let isFocusedPane: Bool
    let isPresented: Bool
    var usesIdentityBackground = false
    var mapsCommandToControl = false
    var textScale: CGFloat = 1
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.conversationScrollReadAction) private var acknowledgeRead

    func makeNSView(context: Context) -> TerminalSlot {
        let slot = TerminalSlot()
        update(slot)
        return slot
    }

    func updateNSView(_ slot: TerminalSlot, context: Context) {
        update(slot)
    }

    private func update(_ slot: TerminalSlot) {
        // Only a presented pane takes the terminal. A dormant pane it has left
        // (the same session under its provisional key) must neither pull it
        // back nor hide it.
        if host.superview !== slot {
            guard isPresented else { return }
            slot.adopt(host)
        }
        host.setIdentityBackgroundEnabled(usesIdentityBackground)
        host.setMapsCommandToControl(mapsCommandToControl)
        host.onManualScroll = acknowledgeRead
        host.updateScale(interfaceScale: interfaceScale, textScale: textScale)
        host.setPresented(isPresented)
        host.wantsKeyboardFocus = isFocusedPane
    }

    static func dismantleNSView(_ slot: TerminalSlot, coordinator: ()) {
        slot.release()
    }

    /// Take whatever the split offers: the host grid must never become the
    /// pane's minimum width (it would push the whole window out of bounds).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalSlot, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 480, height: proposal.height ?? 320)
    }
}

/// A pane's place for a terminal that outlives it.
final class TerminalSlot: NSView {
    override var isFlipped: Bool { true }

    func adopt(_ host: TerminalHostView) {
        host.removeFromSuperview()
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    /// The pane went away: the terminal hides and leaves the window, keeping
    /// its screen and stream for the next pane that shows it.
    func release() {
        for case let host as TerminalHostView in subviews {
            host.setPresented(false)
            host.removeFromSuperview()
        }
    }
}

/// Hosts the emulator at the host's grid. Reports the grid this pane fits at
/// the base font so the host can size the shared pane to the viewer the user
/// used last; while another viewer's larger grid is in charge the font shrinks
/// to fit (to 9 pt), and whatever still does not fit is cropped right and top,
/// keeping the agent's input row.
final class TerminalHostView: NSView, TerminalStreamSink, TerminalViewDelegate {
    private var interfaceScale: CGFloat = 1
    private var textScale: CGFloat = 1
    private var pendingScaleClaim = false
    private var baseSize: CGFloat {
        TerminalAppearance.scaledBaseSize(interfaceScale: interfaceScale, textScale: textScale)
    }
    private var minimumSize: CGFloat {
        TerminalAppearance.fittingMinimumSize(
            for: baseSize, usableWidth: bounds.width - inset * 2 - scrollerReserve,
            scale: window?.backingScaleFactor
        )
    }
    private var inset: CGFloat { TerminalAppearance.inset * interfaceScale }
    // The host withdraws votes below 40 × 10 to avoid narrow wraps in shared
    // scrollback. A 220 pt split pane can fit fewer than 40 cols at 13 pt.
    private static let minimumFit = TerminalGrid(cols: TerminalAppearance.minimumColumns, rows: 10)

    private let terminal: StreamTerminalView
    private(set) weak var stream: RemoteTerminalStream?
    private var grid: TerminalGrid?
    private var fontSize = TerminalAppearance.baseSize
    private var presentationEnabled = true
    var onManualScroll: (@MainActor @Sendable () -> Void)?
    private var readScrollMonitor: Any?
    private var frontObservers: [NSObjectProtocol] = []
    private static let hiddenMetalReleaseDelay: Duration = .seconds(10)
    private var metalEnableAttempted = false
    private var metalExplicitlyDisabled = false
    private var metalReleaseTask: Task<Void, Never>?
    private var lastLayoutGeometry: FitGeometry?
    private var resizeFitTask: Task<Void, Never>?

    private struct FitGeometry: Equatable {
        let size: CGSize
        let interfaceScale: CGFloat
        let textScale: CGFloat
        let backingScale: CGFloat?
    }

    /// Metal is disabled by default in SwiftTerm 1.99.1 and must be enabled
    /// after the view gains a window (`setUseMetal` throws on no device /
    /// pipeline). Failure keeps the existing CoreGraphics path, so a missing
    /// GPU never breaks the terminal. Called from `viewDidMoveToWindow`.
    private func enableMetalIfNeeded() {
        metalReleaseTask?.cancel()
        metalReleaseTask = nil
        guard !metalExplicitlyDisabled, !metalEnableAttempted, presentationEnabled, window != nil else { return }
        if terminal.isUsingMetalRenderer {
            terminal.releaseBackingStoreIfIdle()
            return
        }
        metalEnableAttempted = true
        do {
            try terminal.setUseMetal(true)
            #if DEBUG
            if InspectionLaunchOptions.forcesKeyWindowControls {
                terminal.suspendsRenderingWhenNotVisible = false
            }
            #endif
            terminal.releaseBackingStoreIfIdle()
        } catch {
            #if DEBUG
            debugTrace("metal enablement fell back to CoreGraphics: \(error)")
            #endif
        }
    }

    private func scheduleHiddenMetalRelease() {
        guard !isShown, terminal.isUsingMetalRenderer else {
            metalReleaseTask?.cancel()
            metalReleaseTask = nil
            return
        }
        guard metalReleaseTask == nil else { return }
        metalReleaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.hiddenMetalReleaseDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.metalReleaseTask = nil
            self?.releaseMetalRendererIfHidden(retriesRemaining: 2)
        }
    }

    /// Drops Metal drawables and glyph atlases for hidden terminals while
    /// keeping scrollback, selection and the host stream intact.
    func releaseMetalRendererIfHidden(retriesRemaining: Int = 0) {
        metalReleaseTask?.cancel()
        metalReleaseTask = nil
        guard !isShown, terminal.isUsingMetalRenderer else { return }
        if terminal.window?.inLiveResize == true, retriesRemaining > 0 {
            metalReleaseTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.releaseMetalRendererIfHidden(retriesRemaining: retriesRemaining - 1)
            }
            return
        }
        do {
            try terminal.setUseMetal(false)
            metalEnableAttempted = false
            terminal.releaseBackingStoreIfIdle()
        } catch {
            if retriesRemaining > 0 {
                metalReleaseTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    self?.releaseMetalRendererIfHidden(retriesRemaining: retriesRemaining - 1)
                }
            }
            #if DEBUG
            debugTrace("metal release deferred: \(error)")
            #endif
        }
    }

    init() {
        terminal = StreamTerminalView(frame: .zero, font: TerminalAppearance.font(size: TerminalAppearance.baseSize))
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        terminal.terminalDelegate = self
        terminal.changeScrollback(10_000)
        terminal.onPaste = { [weak self] text in
            self?.terminal.scroll(toPosition: 1)
            self?.stream?.input.paste(text)
        }
        terminal.onMouseReport = { [weak self] data, eventType in
            self?.forward(data, eventType: eventType)
        }
        addSubview(terminal)
        // A terminal pane shows no scroll bar (owner decision 2026-10-06).
        // SwiftTerm's own scroller reserves a column and, outside a scroll
        // view, never hides; a hidden one reserves nothing.
        terminal.subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
        applyPalette()
        #if DEBUG
        if InspectionLaunchOptions.forcesKeyWindowControls {
            terminal.suspendsRenderingWhenNotVisible = false
        }
        Self.inspectionLatest = self
        Self.startRenderLoggingIfRequested()
        #endif
    }

    #if DEBUG
    /// `CORRAL_INSPECTION_DRAW_LOG=1` appends a two-second render summary to
    /// `/tmp/corral-inspect.log`. Debug builds only.
    private static var renderLoggingStarted = false

    private static func startRenderLoggingIfRequested() {
        guard !renderLoggingStarted,
              ProcessInfo.processInfo.environment["CORRAL_INSPECTION_DRAW_LOG"] == "1" else { return }
        renderLoggingStarted = true
        Task { @MainActor in
            var lastFeeds = StreamTerminalView.feedCount
            var lastBytes = StreamTerminalView.feedBytes
            var lastInvalidations = StreamTerminalView.invalidations
            var lastRows = StreamTerminalView.invalidatedRows
            while true {
                try? await Task.sleep(for: .seconds(2))
                let feeds = StreamTerminalView.feedCount
                let bytes = StreamTerminalView.feedBytes
                let invalidations = StreamTerminalView.invalidations
                let rows = StreamTerminalView.invalidatedRows
                let newInvalidations = invalidations - lastInvalidations
                let meanRows = newInvalidations > 0 ? (rows - lastRows) / Double(newInvalidations) : 0
                debugTrace(String(format: "terminal-render feeds=%d bytes=%d redraws=%d meanRows=%.1f of %d",
                                  feeds - lastFeeds, bytes - lastBytes, newInvalidations, meanRows,
                                  StreamTerminalView.totalRows))
                lastFeeds = feeds; lastBytes = bytes; lastInvalidations = invalidations; lastRows = rows
            }
        }
    }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func updateScale(interfaceScale value: CGFloat, textScale text: CGFloat = 1) {
        let nextInterface = min(max(value, 0.8), 1.5)
        let nextText = min(max(text, 0.85), 1.3)
        guard nextInterface != interfaceScale || nextText != textScale else { return }
        interfaceScale = nextInterface
        textScale = nextText
        if NSApp.isActive && isShown { pendingScaleClaim = true }
        // Layout and the stream's existing fit debounce coalesce repeated keys.
        needsLayout = true
    }

    /// A new stream keeps the current screen on display until its snapshot;
    /// it needs this view's fit to attach, so the fit is reported again.
    func bind(_ stream: RemoteTerminalStream) {
        resetResizeFit()
        self.stream?.sink = nil
        self.stream = stream
        lastReportedFit = nil
        stream.sink = self
        stream.isInFront = { [weak self] in self?.isInFront ?? false }
        stream.updateTheme(palette.theme)
        needsLayout = true
        if !inLiveResize { reportFit() }
        observeReadScrollIfNeeded()
    }

    /// The emulator has drawn a host snapshot.
    var hasScreen: Bool { grid != nil }

    /// In a window and not hidden by this pane or any ancestor.
    var isShown: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

    private func observeReadScrollIfNeeded() {
        guard presentationEnabled, readScrollMonitor == nil, window != nil, stream != nil else { return }
        readScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // Observe only the terminal actually under the pointer, including an
            // unfocused pane; overlays, other windows and host output cannot read it.
            if let self, let window = self.window, event.window === window,
               event.scrollingDeltaY != 0, let content = window.contentView,
               let target = content.hitTest(content.convert(event.locationInWindow, from: nil)),
               target === self.terminal || target.isDescendant(of: self.terminal) {
                self.onManualScroll?()
            }
            return event
        }
    }

    private func removeReadScrollMonitor() {
        if let readScrollMonitor { NSEvent.removeMonitor(readScrollMonitor) }
        readScrollMonitor = nil
    }

    func terminalRevealPrompt(_ query: String) -> Bool { terminal.revealPrompt(query) }
    func terminalRevealPrompt(_ query: String, occurrence: Int, total: Int) -> Bool {
        terminal.revealPrompt(query, occurrence: occurrence, total: total)
    }

    // MARK: - Appearance

    private var palette = TerminalPalette.dark
    private var usesIdentityBackground = false

    /// Only session panes with a title icon reveal their solid SwiftUI backdrop.
    /// Project shells and titles without icons keep the original opaque surface.
    func setIdentityBackgroundEnabled(_ enabled: Bool) {
        guard usesIdentityBackground != enabled else { return }
        usesIdentityBackground = enabled
        applyPalette()
    }

    func setMapsCommandToControl(_ enabled: Bool) {
        terminal.mapsCommandToControl = enabled
    }

    /// Light or dark with the window; the host learns the colours so agents
    /// that query the terminal background pick the matching theme.
    private func applyPalette() {
        let next = TerminalPalette.matching(effectiveAppearance)
        let changed = next != palette
        palette = next
        layer?.backgroundColor = usesIdentityBackground ? NSColor.clear.cgColor : next.background.cgColor
        next.apply(to: terminal)
        if usesIdentityBackground { terminal.backgroundOpacity = 0 }
        if changed { stream?.updateTheme(next.theme) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPalette()
    }

    /// Return the viewport to live output. Used by the prompts card's last
    /// row, which is not a prompt jump (owner requirement 2026-10-25).
    func scrollToLiveOutput() { terminal.scroll(toPosition: 1) }

    #if DEBUG
    static weak var inspectionLatest: TerminalHostView?
    var inspectionFeedTiming: ((TimeInterval, TimeInterval, Data) -> Void)?
    private var lastInspectedFit: TerminalGrid?
    var inspectionPalette: String { palette == .light ? "light" : "dark" }
    private(set) var inspectionFirstReset: Date?
    var inspectionHasKeyboardFocus: Bool { window?.firstResponder === terminal }
    var inspectionFontSize: CGFloat { fontSize }
    var inspectionUsesMetal: Bool { terminal.isUsingMetalRenderer }
    var inspectionUsesIdentityBackground: Bool { usesIdentityBackground }
    var inspectionBackgroundOpacity: Double { terminal.backgroundOpacity }
    var inspectionUsesRenderLoop: Bool { terminal.isUsingRenderLoop }
    var inspectionDiagnostics: SwiftTerm.TerminalView.Diagnostics { terminal.diagnostics }
    func inspectionResetDiagnostics() { terminal.resetDiagnostics() }
    func inspectionUseMetal(_ enabled: Bool) throws {
        metalExplicitlyDisabled = !enabled
        if enabled {
            metalEnableAttempted = true
        } else {
            metalReleaseTask?.cancel()
            metalReleaseTask = nil
            metalEnableAttempted = false
        }
        guard terminal.isUsingMetalRenderer != enabled else {
            terminal.releaseBackingStoreIfIdle()
            return
        }
        try terminal.setUseMetal(enabled)
        terminal.releaseBackingStoreIfIdle()
    }

    func inspectionReleaseHiddenMetalNow() {
        releaseMetalRendererIfHidden()
    }
    var inspectionMouseMode: String { String(describing: terminal.currentMouseMode) }
    var inspectionCellHeight: CGFloat { cell.height }
    var inspectionSuspendsRenderingWhenNotVisible: Bool {
        get { terminal.suspendsRenderingWhenNotVisible }
        set { terminal.suspendsRenderingWhenNotVisible = newValue }
    }
    var inspectionBottomVisible: Bool { terminal.frame.maxY <= bounds.maxY - inset + 1 }
    var inspectionVisibleText: [String] {
        terminal.visibleRowsText(0..<terminal.terminalDimensions.rows)
    }
    var inspectionVisibleRows: Int {
        inspectionVisibleText.filter { !$0.isEmpty }.count
    }

    /// Delivers key-down events through the window, as the keyboard does,
    /// so focus and SwiftTerm's key handling are both exercised.
    func inspectionPressKeys(_ characters: [String]) {
        guard let window else { return }
        for character in characters {
            let keyCode: UInt16 = character == "\u{7f}" ? 51 : (character == "\r" ? 36 : 0)
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: keyCode
            ) else { continue }
            window.sendEvent(event)
        }
    }

    func inspectionFocus() { window?.makeFirstResponder(terminal) }

    /// Pointer movement over the terminal, through SwiftTerm's own handler
    /// (it reports motion when the program enabled any-event tracking).
    func inspectionHover(steps: Int) {
        guard let window else { return }
        for step in 0..<steps {
            let local = CGPoint(x: terminal.bounds.midX + CGFloat(step * 7), y: terminal.bounds.midY)
            let point = terminal.convert(local, to: nil)
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 0, pressure: 0) else { continue }
            terminal.mouseMoved(with: event)
        }
    }

    func inspectionScrollUp(lines: Int) { terminal.scrollUp(lines: lines) }

    /// A line-based wheel event handed straight to SwiftTerm's own handler;
    /// nothing is posted to the system and the pointer does not move.
    func inspectionScrollWheel(lines: Int32) -> Bool {
        guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                    wheel1: lines, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: cgEvent) else { return false }
        terminal.inspectionScrollWheel(with: event)
        return true
    }

    /// A pixel-precise trackpad event handed straight to SwiftTerm, without
    /// posting to the system event stream or moving the pointer.
    func inspectionScrollWheel(pixels: Int32) -> (precise: Bool, delta: Double)? {
        guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: pixels, wheel2: 0, wheel3: 0),
              let event = NSEvent(cgEvent: cgEvent) else { return nil }
        terminal.inspectionScrollWheel(with: event)
        return (event.hasPreciseScrollingDeltas, event.scrollingDeltaY)
    }
    var inspectionScrollPosition: Double { terminal.scrollPosition }
    var inspectionGrid: TerminalGrid? { grid }
    var inspectionFit: TerminalGrid? { lastReportedFit }
    private(set) var inspectionFitVotes = 0
    private(set) var inspectionFontChanges = 0

    func inspectionContains(_ text: String) -> Bool {
        inspectionVisibleText.joined().contains(text)
    }
    #endif

    /// The window the user is looking at: the host pane follows this view.
    private var isInFront: Bool { presentationEnabled && NSApp.isActive && window?.isKeyWindow == true }

    func setPresented(_ presented: Bool) {
        guard presentationEnabled != presented else { return }
        presentationEnabled = presented
        if presented {
            // Re-enable Metal before clearing `isHidden` so `viewDidUnhide()`
            // draws the first revealed frame through Metal cleanly.
            enableMetalIfNeeded()
            isHidden = false
            if !terminal.isUsingMetalRenderer {
                terminal.needsDisplay = true
            }
            observeReadScrollIfNeeded()
            needsLayout = true
            if wantsKeyboardFocus { focusTerminal() }
            // Showing a session is using it: the shared grid follows this view.
            if isInFront { stream?.claimSize() }
        } else {
            resetResizeFit()
            isHidden = true
            if let window, let responder = window.firstResponder as? NSView,
               responder === terminal || responder.isDescendant(of: terminal) {
                window.makeFirstResponder(nil)
            }
            removeReadScrollMonitor()
            terminal.releaseBackingStoreIfIdle()
            scheduleHiddenMetalRelease()
        }
    }

    /// Coming back to this window (it becomes key, or the app is activated
    /// with it key) takes the shared agent grid back from the TUI or another view.
    private func observeFront() {
        frontObservers.forEach(NotificationCenter.default.removeObserver)
        frontObservers = []
        guard let window else { return }
        let claim: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isInFront else { return }
                self.stream?.claimSize()
            }
        }
        frontObservers = [
            NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main, using: claim
            ),
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: claim
            ),
        ]
    }

    func unbind() {
        resetResizeFit()
        metalReleaseTask?.cancel()
        metalReleaseTask = nil
        frontObservers.forEach(NotificationCenter.default.removeObserver)
        frontObservers = []
        removeReadScrollMonitor()
        terminal.stopKeyMonitor()
        onManualScroll = nil
        stream?.sink = nil
        stream = nil
    }

    /// The focused pane's terminal takes the keyboard, including when it is
    /// created already focused (switching a pane to terminal view), before it
    /// has a window.
    var wantsKeyboardFocus = false {
        didSet { if wantsKeyboardFocus { focusTerminal() } }
    }

    private func focusTerminal() {
        guard presentationEnabled, let window, window.firstResponder !== terminal else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationEnabled, self.wantsKeyboardFocus,
                  let window = self.window else { return }
            window.makeFirstResponder(self.terminal)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeReadScrollMonitor()
        observeReadScrollIfNeeded()
        observeFront()
        if window != nil {
            if presentationEnabled {
                enableMetalIfNeeded()
            } else {
                terminal.releaseBackingStoreIfIdle()
                scheduleHiddenMetalRelease()
            }
        } else {
            resetResizeFit()
            terminal.releaseBackingStoreIfIdle()
            scheduleHiddenMetalRelease()
        }
        // The pinned emulator owns its native render loop and visibility pause.
        guard window != nil, wantsKeyboardFocus else { return }
        focusTerminal()
    }

    override func layout() {
        super.layout()
        updateFitForLayout()
        placeTerminal()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        resetResizeFit()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        resetResizeFit()
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func updateFitForLayout() {
        guard isShown, bounds.width > 0, bounds.height > 0, !inLiveResize else { return }
        let geometry = FitGeometry(size: bounds.size, interfaceScale: interfaceScale,
                                   textScale: textScale, backingScale: window?.backingScaleFactor)
        let previous = lastLayoutGeometry
        guard previous != geometry else { return }
        lastLayoutGeometry = geometry
        resizeFitTask?.cancel()
        resizeFitTask = nil
        let scaleChanged = previous.map {
            $0.interfaceScale != geometry.interfaceScale || $0.textScale != geometry.textScale
        } ?? false
        // AppKit's live-resize callbacks cover the window edge, not a divider
        // in a fixed window. Keep the native grid drawing in the new clip and
        // coalesce geometry-driven votes and font changes at the pane boundary.
        // Scale changes (zoom / text size) vote immediately so RemoteTerminalStream's
        // debounce alone coalesces repeated shortcut presses.
        if !scaleChanged, grid != nil, let previous, previous.size != geometry.size {
            resizeFitTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(90)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                self.resizeFitTask = nil
                guard self.isShown, !self.inLiveResize else { return }
                self.fitTerminalToPane()
                self.placeTerminal()
            }
        } else {
            // The first real frame must vote immediately so the stream can attach.
            fitTerminalToPane()
        }
    }

    private func resetResizeFit() {
        resizeFitTask?.cancel()
        resizeFitTask = nil
        lastLayoutGeometry = nil
    }

    private func fitTerminalToPane() {
        let claiming = pendingScaleClaim
        let voteChanged = reportFit()
        // The front viewer's new vote will bring a correctly sized snapshot.
        // Fitting the old grid here would shrink then grow the font and request
        // a redundant snapshot. A background viewer fits the current grid; if
        // the host keeps the existing grid after a vote, `terminalResizeSettled`
        // applies the updated font.
        if !(voteChanged && (isInFront || claiming)) { applyFittingFont(refreshing: true) }
    }

    // MARK: - Geometry

    private var cell: CGSize { cellSize(for: fontSize) }
    /// Last grid voted to the host: layout() runs on every drag/scroll step,
    /// but the host only needs to hear about actual grid changes.
    private var lastReportedFit: TerminalGrid?
    /// Cell size exactly as SwiftTerm computes it (advance of "W", line height
    /// snapped to the backing scale), so a frame of N cells yields N columns.
    private func cellSize(for size: CGFloat) -> CGSize {
        TerminalAppearance.cellSize(fontSize: size, scale: window?.backingScaleFactor)
    }

    /// Width SwiftTerm keeps beside the cells for its scroller.
    private var scrollerReserve: CGFloat {
        let terminalGrid = terminal.terminalDimensions
        let optimal = terminal.getOptimalFrameSize()
        return max(0, optimal.width - cell.width * CGFloat(terminalGrid.cols))
    }

    /// Columns at the base font, floored at the host's accepted minimum; rows
    /// at the font those columns need. A narrow pane must not vote fewer than
    /// 40 cols (the host would withdraw it and keep another viewer's height).
    /// Rows never follow a font shrunk for rows (that would run away).
    /// Returns whether a new vote was sent (used to skip fitting the stale
    /// grid while its snapshot is on the way; see layout()).
    @discardableResult
    private func reportFit() -> Bool {
        guard let stream, bounds.width > 0, bounds.height > 0 else { return false }
        let cell = cellSize(for: baseSize)
        let usableWidth = bounds.width - inset * 2 - scrollerReserve
        let usableHeight = bounds.height - inset * 2
        let cols = max(Self.minimumFit.cols, Int(usableWidth / cell.width))
        let rowCell = cellSize(for: widthFittingFontSize(cols: cols))
        let fit = TerminalGrid(
            cols: cols,
            rows: max(Self.minimumFit.rows, Int(usableHeight / rowCell.height))
        )
        let claim = pendingScaleClaim
        pendingScaleClaim = false
        guard fit != lastReportedFit || claim else { return false }
        lastReportedFit = fit
        #if DEBUG
        inspectionFitVotes &+= 1
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalFit"), fit != lastInspectedFit {
            lastInspectedFit = fit
            debugTrace(String(format: "terminal fit pane %.0fx%.0f, vote %dx%d, row cell %.1f, front %@",
                              bounds.width, bounds.height, fit.cols, fit.rows, rowCell.height,
                              isInFront ? "yes" : "no"))
        }
        #endif
        stream.updateFit(fit, claim: claim)
        return true
    }

    /// Largest size, in half points from the base down to the scaled minimum,
    /// at which `cols` fit the pane width.
    private func widthFittingFontSize(cols: Int) -> CGFloat {
        let usableWidth = bounds.width - inset * 2 - scrollerReserve
        return TerminalAppearance.widthFittingFontSize(
            cols: cols, usableWidth: usableWidth, baseSize: baseSize,
            minimumSize: minimumSize, scale: window?.backingScaleFactor
        )
    }

    /// Largest size, in half points from the base down to the scaled minimum,
    /// at which the host grid fits this pane.
    private func fittingFontSize(for grid: TerminalGrid) -> CGFloat {
        let usableWidth = bounds.width - inset * 2 - scrollerReserve
        let usableHeight = bounds.height - inset * 2
        let floor = minimumSize
        var size = baseSize
        while size > floor {
            let cell = cellSize(for: size)
            if CGFloat(grid.cols) * cell.width <= usableWidth, CGFloat(grid.rows) * cell.height <= usableHeight {
                break
            }
            size -= 0.5
        }
        return max(size, floor)
    }

    /// SwiftTerm resets terminal modes when its font changes, so a change
    /// outside a snapshot asks the host for a fresh one.
    private func applyFittingFont(refreshing: Bool) {
        guard let grid, bounds.width > 0, bounds.height > 0 else { return }
        let size = fittingFontSize(for: grid)
        guard size != fontSize else { return }
        fontSize = size
        #if DEBUG
        inspectionFontChanges &+= 1
        #endif
        terminal.font = TerminalAppearance.font(size: size)
        placeTerminal()
        if refreshing { stream?.refreshSnapshot() }
    }

    private func placeTerminal() {
        let cell = cell
        terminal.contextMenuCellSize = cell
        let size: CGSize
        if let grid {
            // Half a point of slack so SwiftTerm's floor() lands on the grid exactly.
            size = CGSize(
                width: CGFloat(grid.cols) * cell.width + scrollerReserve + 0.5,
                height: CGFloat(grid.rows) * cell.height + 0.5
            )
        } else {
            size = CGSize(width: bounds.width - inset * 2, height: bounds.height - inset * 2)
        }
        // Too tall even at the smallest font: keep the bottom (the agent's
        // input row) and crop the top.
        let overflow = size.height - (bounds.height - inset * 2)
        let origin = CGPoint(x: inset, y: overflow > 0 ? inset - overflow : inset)
        let frame = CGRect(origin: origin, size: size)
        if terminal.frame != frame {
            terminal.frame = frame
        }
    }

    // MARK: - TerminalStreamSink

    func terminalReset(grid: TerminalGrid, data: Data) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectTerminalFit") {
            debugTrace("terminal snapshot grid \(grid.cols)x\(grid.rows)")
        }
        #endif
        #if DEBUG
        if inspectionFirstReset == nil { inspectionFirstReset = Date() }
        #endif
        // placeTerminal already re-wraps the emulator at the new grid, so the
        // reader's row is compared against the host grid it was read on.
        let hostGridChanged = self.grid.map { $0 != grid } ?? false
        let deferFit = self.grid != nil && (inLiveResize || resizeFitTask != nil)
        self.grid = grid
        if !deferFit { applyFittingFont(refreshing: false) }
        placeTerminal()
        if !deferFit, !inLiveResize { reportFit() }
        terminal.preservingViewportDuringSnapshot(hostGridChanged: hostGridChanged) {
            if terminal.terminalDimensions.cols != grid.cols || terminal.terminalDimensions.rows != grid.rows {
                terminal.resize(cols: grid.cols, rows: grid.rows)
            }
            terminal.resetToInitialState()
            terminal.feedFromHost(data)
        }
    }

    func terminalFeed(_ data: Data) {
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        #endif
        terminal.feedFromHost(data)
        #if DEBUG
        inspectionFeedTiming?(started, ProcessInfo.processInfo.systemUptime, data)
        #endif
    }

    func terminalResizeSettled(effectiveGrid: TerminalGrid?) {
        // When the host kept the same grid (another viewer won, readonly access,
        // or the voted grid matched the current size), no resize snapshot arrives.
        // Re-evaluate the fitting font so zoom/text-size changes still take effect.
        guard let current = grid, effectiveGrid == nil || effectiveGrid == current else { return }
        applyFittingFont(refreshing: true)
    }

    // MARK: - TerminalViewDelegate

    /// Keyboard and input-method bytes. Mouse reports arrive through
    /// `StreamTerminalView.onMouseReport` with their own event type.
    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        let recent = NSApp.currentEvent.flatMap {
            ProcessInfo.processInfo.systemUptime - $0.timestamp < 0.5 ? $0.type : nil
        }
        forward(data, eventType: recent)
    }

    private static let pointerEvents: Set<NSEvent.EventType> = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    ]

    private func forward(_ data: ArraySlice<UInt8>, eventType: NSEvent.EventType?) {
        // Mouse motion/click reports belong only to the focused terminal.
        // A deliberate wheel still scrolls the pane under the pointer.
        if let eventType, Self.pointerEvents.contains(eventType),
           !(window?.isKeyWindow == true && window?.firstResponder === terminal) { return }
        #if DEBUG
        debugTrace("emulator send \(data.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " "))")
        #endif
        // Typing returns to the live screen, as in iTerm2 and Terminal.app;
        // SwiftTerm only scrolls when the caret is off screen, so after a
        // small scroll back a shell `clear` drew its prompt rows below the top.
        if eventType == .keyDown { terminal.scroll(toPosition: 1) }
        stream?.input.send(data, passive: Self.isEmulatorReply(data, eventType: eventType))
    }

    /// An escape sequence the emulator produced by itself, not after a
    /// person's key, click or scroll in the last half second (focus reports).
    private static func isEmulatorReply(_ data: ArraySlice<UInt8>, eventType: NSEvent.EventType?) -> Bool {
        guard data.count >= 3, data.first == 0x1b,
              let kind = data.dropFirst().first, kind == 0x5b || kind == 0x5d || kind == 0x50 else { return false }
        // Hover motion is passive too: it must not take the shared grid.
        guard let eventType, eventType != .mouseMoved else { return true }
        return !(eventType == .keyDown || eventType == .scrollWheel || pointerEvents.contains(eventType))
    }

    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {
        // The host decides the grid; fits are reported from this view's bounds.
    }

    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}

    func scrolled(source: SwiftTerm.TerminalView, position: Double) {}

    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}

    func requestOpenLink(source: SwiftTerm.TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return }
        if scheme == "corral" {
            NotificationCenter.default.post(name: .corralOpenURL, object: url)
            return
        }
        guard ["http", "https"].contains(scheme) else { return }
        NSWorkspace.shared.open(url)
    }

    /// OSC 52 from host output. Project shells run arbitrary programs, so they
    /// may not write the clipboard (iTerm2's default; security review
    /// 2026-10-07). Agent panes keep it for the agents' own copy commands, but
    /// only while this pane is the focused, frontmost view: background output
    /// must never silently replace what the person copied.
    func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {
        guard let key = stream?.sessionKey, !ProjectShell.isShellKey(key),
              presentationEnabled, wantsKeyboardFocus, isInFront,
              content.count <= 1_048_576,
              let text = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Terminal font. Colours live in `TerminalPalette`.
enum TerminalAppearance {
    /// Matches Corral Mac's 14 pt reading/conversation typography (SF Mono and
    /// SF Pro share identical cap-height and x-height at equal point sizes).
    static let baseSize: CGFloat = 14
    static let minimumSize: CGFloat = 9
    static let minimumColumns = 40
    /// Margin between the pane edge and the cell grid.
    static let inset: CGFloat = 6

    static func scaledBaseSize(interfaceScale: CGFloat, textScale: CGFloat = 1) -> CGFloat {
        ((baseSize * interfaceScale * textScale) * 2).rounded() / 2
    }

    /// Keep the zoom-responsive floor unless it would crop the minimum grid.
    static func fittingMinimumSize(for targetBaseSize: CGFloat, usableWidth: CGFloat, scale: CGFloat?) -> CGFloat {
        let scaledFloor = max(minimumSize, ((targetBaseSize * 0.8) * 2).rounded() / 2)
        return widthFittingFontSize(
            cols: minimumColumns, usableWidth: usableWidth, baseSize: scaledFloor, scale: scale
        )
    }

    /// Cell size exactly as SwiftTerm computes it (advance of "W", line height
    /// snapped to the backing scale), so a frame of N cells yields N columns.
    static func cellSize(fontSize: CGFloat, scale: CGFloat?) -> CGSize {
        let font = font(size: fontSize)
        let scale = scale ?? NSScreen.main?.backingScaleFactor ?? 2
        let width = font.advancement(forGlyph: font.glyph(withName: "W")).width
        let ctFont = font as CTFont
        let height = ceil(CTFontGetAscent(ctFont) + CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont))
        return CGSize(
            width: max(1, (width * scale).rounded() / scale),
            height: max(1, ceil(height * scale) / scale)
        )
    }

    static func widthFittingFontSize(cols: Int, usableWidth: CGFloat, baseSize: CGFloat,
                                     minimumSize: CGFloat = TerminalAppearance.minimumSize,
                                     scale: CGFloat?) -> CGFloat {
        var size = baseSize
        while size > minimumSize, CGFloat(cols) * cellSize(fontSize: size, scale: scale).width > usableWidth {
            size -= 0.5
        }
        return max(size, minimumSize)
    }

    /// Initial grid for a new shell, using the same host minimum as the live
    /// pane vote. Narrow slots start at 40 columns and fit with a smaller font.
    static func fittingGrid(for size: CGSize, interfaceScale: CGFloat = 1) -> TerminalGrid? {
        guard size.width > 0, size.height > 0 else { return nil }
        let targetBase = scaledBaseSize(interfaceScale: interfaceScale)
        let usableWidth = size.width - inset * 2 * interfaceScale
        let minSize = fittingMinimumSize(for: targetBase, usableWidth: usableWidth, scale: nil)
        let cell = cellSize(fontSize: targetBase, scale: nil)
        let cols = Int(usableWidth / cell.width)
        let rows = Int((size.height - inset * 2 * interfaceScale) / cell.height)
        guard cols >= 20, rows >= 5 else { return nil }
        let votedCols = max(minimumColumns, cols)
        let rowFontSize = widthFittingFontSize(
            cols: votedCols, usableWidth: usableWidth,
            baseSize: targetBase, minimumSize: minSize, scale: nil
        )
        let rowCell = cellSize(fontSize: rowFontSize, scale: nil)
        let votedRows = max(10, Int((size.height - inset * 2 * interfaceScale) / rowCell.height))
        return TerminalGrid(cols: votedCols, rows: votedRows)
    }

    static func font(size: CGFloat) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Pane background around the emulator, following the view's appearance.
    static let background = NSColor(name: "CorralTerminalBackground") { appearance in
        TerminalPalette.matching(appearance).background
    }
}

/// The shared `TerminalColorScheme` as AppKit colours for one appearance.
struct TerminalPalette: Equatable {
    let scheme: TerminalColorScheme

    var background: NSColor { Self.color(scheme.background) }
    var foreground: NSColor { Self.color(scheme.foreground) }

    static func == (lhs: TerminalPalette, rhs: TerminalPalette) -> Bool {
        lhs.scheme.background == rhs.scheme.background && lhs.scheme.foreground == rhs.scheme.foreground
    }

    static let dark = TerminalPalette(scheme: .dark)
    static let light = TerminalPalette(scheme: .light)

    static func matching(_ appearance: NSAppearance) -> TerminalPalette {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// `#rrggbb` pair reported to the host.
    var theme: TerminalTheme { scheme.theme }

    @MainActor
    func apply(to view: SwiftTerm.TerminalView) {
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = NSColor.controlAccentColor
        view.installColors(scheme.ansi.map { SwiftTerm.Color(red8: UInt16($0.red), green8: UInt16($0.green), blue8: UInt16($0.blue)) })
    }

    private static func color(_ rgb: TerminalColorScheme.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }
}
