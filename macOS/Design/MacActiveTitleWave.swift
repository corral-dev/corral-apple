import AppKit
import QuartzCore
import SwiftUI

/// Pure wave timing and spatial envelope for the focused Mac pane title.
/// Kept free of SwiftUI views so timing and intensity math can be unit-tested
/// deterministically.
nonisolated enum MacActiveTitleWaveMath {
    /// Total loop period: a calm 1.6 s left-to-right sweep followed by a 1.6 s rest.
    static let cycleDuration: TimeInterval = 3.2
    static let sweepDuration: TimeInterval = 1.6

    /// Normalized sweep progress in `0...1` while sweeping, or `nil` during the rest phase.
    static func sweepProgress(elapsed: TimeInterval) -> Double? {
        guard elapsed >= 0 else { return 0 }
        let cycleTime = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        guard cycleTime < sweepDuration else { return nil }
        return cycleTime / sweepDuration
    }

    /// Gaussian wave intensity in `0...1` for a glyph at normalized horizontal position `u` (`0...1`).
    static func intensity(at u: Double, sweepProgress: Double?) -> Double {
        guard let raw = sweepProgress else { return 0 }
        let t = min(max(raw, 0), 1)
        // Smooth cosine ease-in-out so the wave accelerates gently and settles without harsh starts.
        let eased = 0.5 - 0.5 * cos(t * .pi)
        // Travel from -0.22 to 1.22 so entry and exit fade naturally past both edges.
        let center = -0.22 + 1.44 * eased
        let sigma = 0.16
        let distance = u - center
        let value = exp(-(distance * distance) / (2.0 * sigma * sigma))
        return value < 0.008 ? 0 : value
    }

    /// Glyph opacity for a given wave intensity (`1.0` at rest, `0.42` at crest).
    static func glyphOpacity(intensity: Double) -> Double {
        1.0 - 0.58 * min(max(intensity, 0), 1)
    }
}

/// Post-layout glyph renderer retained for deterministic `#if DEBUG`
/// fixed-phase wave inspection (`CORRAL_INSPECTION_TITLE_WAVE_PHASE`).
struct MacActiveTitleWaveRenderer: TextRenderer {
    let sweepProgress: Double?

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        guard let sweepProgress else {
            for line in layout {
                ctx.draw(line)
            }
            return
        }

        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        for line in layout {
            for run in line {
                for glyph in run {
                    let rect = glyph.typographicBounds.rect
                    if rect.minX < minX { minX = rect.minX }
                    if rect.maxX > maxX { maxX = rect.maxX }
                }
            }
        }

        let span = max(maxX - minX, 1)

        for line in layout {
            for run in line {
                for glyph in run {
                    let rect = glyph.typographicBounds.rect
                    let u = span > 1 ? Double((rect.midX - minX) / span) : 0.5
                    let w = MacActiveTitleWaveMath.intensity(at: u, sweepProgress: sweepProgress)
                    guard w > 0 else {
                        ctx.draw(glyph)
                        continue
                    }

                    var copy = ctx
                    copy.opacity *= MacActiveTitleWaveMath.glyphOpacity(intensity: w)
                    copy.draw(glyph)
                }
            }
        }
    }
}

/// Focused pane title rendered by a single AppKit `NSTextField` with a pure-GPU
/// `CAGradientLayer` alpha mask animation (`CAKeyframeAnimation` on `position.x`).
/// Runs entirely on WindowServer's compositor with zero SwiftUI `ViewGraph` updates,
/// zero CoreText redraws, and zero `AccessibilityViewGraph` invalidations per frame.
struct MacActivePaneTitleView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    let text: String
    let font: NSFont
    let color: NSColor
    let isActive: Bool

    var body: some View {
        MacActiveTitleWaveText(
            text: text,
            font: font,
            color: color,
            isActive: isActive,
            reduceMotion: reduceMotion,
            layoutDirection: layoutDirection
        )
    }
}

struct MacActiveTitleWaveText: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: NSColor
    let isActive: Bool
    let reduceMotion: Bool
    let layoutDirection: LayoutDirection

    func makeNSView(context: Context) -> ContainerView {
        let view = ContainerView()
        view.configure(
            text: text,
            font: font,
            color: color,
            isActive: isActive,
            reduceMotion: reduceMotion,
            isRTL: layoutDirection == .rightToLeft
        )
        return view
    }

    func updateNSView(_ nsView: ContainerView, context: Context) {
        nsView.configure(
            text: text,
            font: font,
            color: color,
            isActive: isActive,
            reduceMotion: reduceMotion,
            isRTL: layoutDirection == .rightToLeft
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ContainerView, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicTextSize()
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = min(max(0, proposedWidth), intrinsic.width)
        } else {
            width = intrinsic.width
        }
        return CGSize(width: width, height: intrinsic.height)
    }

    final class ContainerView: NSView {
        private static let animationKey = "corral.titleWave"
        private static let gradientStops: [Double] = [
            -2.0, -0.55, -0.45, -0.38, -0.32, -0.26, -0.20, -0.15, -0.10, -0.05,
            0.0,
            0.05, 0.10, 0.15, 0.20, 0.26, 0.32, 0.38, 0.45, 0.55, 2.0,
        ]
        private static let gradientLocations: [NSNumber] = gradientStops.map {
            NSNumber(value: ($0 / 4.0) + 0.5)
        }
        private static let gradientColors: [CGColor] = gradientStops.map { d in
            let intensity = abs(d) >= 0.55 ? 0.0 : exp(-(d * d) / (2.0 * 0.16 * 0.16))
            let alpha = 1.0 - 0.58 * (intensity < 0.008 ? 0.0 : intensity)
            return CGColor(gray: 1.0, alpha: alpha)
        }

        private let textField: NSTextField = {
            let field = NSTextField(labelWithString: "")
            field.isBezeled = false
            field.isEditable = false
            field.isSelectable = false
            field.drawsBackground = false
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingTail
            field.usesSingleLineMode = true
            field.cell?.truncatesLastVisibleLine = true
            field.wantsLayer = true
            field.layerContentsRedrawPolicy = .onSetNeedsDisplay
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.required, for: .horizontal)
            field.setAccessibilityElement(false)
            return field
        }()

        private let maskRoot = CALayer()
        private let gradientLayer: CAGradientLayer = {
            let layer = CAGradientLayer()
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.locations = ContainerView.gradientLocations
            layer.colors = ContainerView.gradientColors
            return layer
        }()

        private var isActive = false
        private var reduceMotion = false
        private var isRTL = false
        private var appliedText: String?
        private var appliedFont: NSFont?
        private var appliedColor: NSColor?
        private var cachedIntrinsicSize: CGSize = .zero
        private var animatedWidth: CGFloat = 0
        private var animatedRTL = false
        private var windowObservers: [NSObjectProtocol] = []

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            maskRoot.masksToBounds = true
            maskRoot.addSublayer(gradientLayer)
            addSubview(textField)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(
            text: String,
            font: NSFont,
            color: NSColor,
            isActive: Bool,
            reduceMotion: Bool,
            isRTL: Bool
        ) {
            var needsRedraw = false
            if appliedText != text {
                appliedText = text
                textField.stringValue = text
                cachedIntrinsicSize = .zero
                needsRedraw = true
            }
            if appliedFont != font {
                appliedFont = font
                textField.font = font
                cachedIntrinsicSize = .zero
                needsRedraw = true
            }
            if appliedColor != color {
                appliedColor = color
                textField.textColor = color
                needsRedraw = true
            }
            if needsRedraw {
                textField.needsDisplay = true
                invalidateIntrinsicContentSize()
            }

            let motionChanged = self.isActive != isActive
                || self.reduceMotion != reduceMotion
                || self.isRTL != isRTL
            self.isActive = isActive
            self.reduceMotion = reduceMotion
            self.isRTL = isRTL
            if motionChanged || needsRedraw {
                syncWaveAnimation()
            }
        }

        func intrinsicTextSize() -> CGSize {
            if cachedIntrinsicSize == .zero {
                let raw = textField.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
                cachedIntrinsicSize = CGSize(
                    width: max(0, ceil(raw.width)),
                    height: max(0, ceil(raw.height))
                )
            }
            return cachedIntrinsicSize
        }

        override func layout() {
            super.layout()
            if textField.frame != bounds {
                textField.frame = bounds
            }
            if window?.inLiveResize != true {
                syncWaveAnimation()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            textField.needsDisplay = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers = []
            guard let window else {
                stopWaveAnimation()
                return
            }
            let center = NotificationCenter.default
            windowObservers = [
                center.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopWaveAnimation() }
                },
                center.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncWaveAnimation() }
                },
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncWaveAnimation() }
                },
                center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncWaveAnimation() }
                },
                center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopWaveAnimation() }
                },
            ]
            syncWaveAnimation()
        }

        private func syncWaveAnimation() {
            guard isActive,
                  !reduceMotion,
                  let window,
                  window.isKeyWindow,
                  window.occlusionState.contains(.visible),
                  !window.inLiveResize,
                  bounds.width > 1,
                  bounds.height > 1,
                  let fieldLayer = textField.layer else {
                stopWaveAnimation()
                return
            }

            let width = bounds.width
            let height = bounds.height
            let alreadyRunning = fieldLayer.mask === maskRoot
                && gradientLayer.animation(forKey: Self.animationKey) != nil
                && abs(width - animatedWidth) < 2
                && animatedRTL == isRTL
            if alreadyRunning { return }

            animatedWidth = width
            animatedRTL = isRTL

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            maskRoot.frame = textField.bounds
            let stripWidth = 4.0 * width
            gradientLayer.bounds = CGRect(x: 0, y: 0, width: stripWidth, height: height)
            let startPos = isRTL ? 1.55 * width : -0.55 * width
            gradientLayer.position = CGPoint(x: startPos, y: height * 0.5)
            fieldLayer.mask = maskRoot

            gradientLayer.removeAnimation(forKey: Self.animationKey)
            let animation = CAKeyframeAnimation(keyPath: "position.x")
            animation.duration = MacActiveTitleWaveMath.cycleDuration
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            animation.calculationMode = .linear

            var values: [NSNumber] = []
            var keyTimes: [NSNumber] = []
            let steps = 16
            values.reserveCapacity(steps + 2)
            keyTimes.reserveCapacity(steps + 2)
            for k in 0...steps {
                let t = Double(k) / Double(steps)
                let eased = 0.5 - 0.5 * cos(t * .pi)
                let rawPos = (-0.55 + 2.10 * eased) * Double(width)
                let pos = isRTL ? Double(width) - rawPos : rawPos
                values.append(NSNumber(value: pos))
                keyTimes.append(NSNumber(value: 0.5 * t))
            }
            let endPos = isRTL ? -0.55 * Double(width) : 1.55 * Double(width)
            values.append(NSNumber(value: endPos))
            keyTimes.append(1.0)

            animation.values = values
            animation.keyTimes = keyTimes
            gradientLayer.add(animation, forKey: Self.animationKey)
            CATransaction.commit()
        }

        private func stopWaveAnimation() {
            animatedWidth = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.removeAnimation(forKey: Self.animationKey)
            if textField.layer?.mask === maskRoot {
                textField.layer?.mask = nil
            }
            CATransaction.commit()
        }

        isolated deinit {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

/// Applies `MacActiveTitleWaveRenderer` only when `#if DEBUG` fixed-phase
/// inspection is explicitly requested via `CORRAL_INSPECTION_TITLE_WAVE_PHASE`.
private struct MacActiveTitleWaveModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isActive: Bool

    private var inspectionPhase: Double? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_TITLE_WAVE_PHASE"],
           let value = Double(raw) {
            return min(max(value, 0), 1)
        }
        #endif
        return nil
    }

    func body(content: Content) -> some View {
        if isActive, !reduceMotion, let phase = inspectionPhase {
            content.textRenderer(MacActiveTitleWaveRenderer(sweepProgress: phase))
        } else {
            content
        }
    }
}

extension View {
    func macActivePaneTitleWave(isActive: Bool) -> some View {
        modifier(MacActiveTitleWaveModifier(isActive: isActive))
    }
}
