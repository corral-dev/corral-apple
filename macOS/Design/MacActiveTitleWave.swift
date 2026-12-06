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

/// Post-layout glyph renderer that rolls a restrained per-glyph lighten wave
/// across the focused pane title without altering layout metrics, truncation,
/// or full-color emoji rendering.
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

/// Applies the focused-pane rolling per-glyph lighten wave to a `Text` title
/// while the pane is active, the window is key, and Reduce Motion is off.
private struct MacActiveTitleWaveModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    let isActive: Bool

    @State private var activationDate: Date = .now

    private var inspectionPhase: Double? {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_TITLE_WAVE_PHASE"],
           let value = Double(raw) {
            return min(max(value, 0), 1)
        }
        #endif
        return nil
    }

    private var shouldAnimate: Bool {
        guard isActive, !reduceMotion else { return false }
        if inspectionPhase != nil { return true }
        return controlActiveState == .key
    }

    func body(content: Content) -> some View {
        Group {
            if let fixedPhase = inspectionPhase, isActive, !reduceMotion {
                content
                    .textRenderer(MacActiveTitleWaveRenderer(sweepProgress: fixedPhase))
            } else if shouldAnimate {
                TimelineView(MacActiveTitleWaveSchedule(origin: activationDate)) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(activationDate))
                    let progress = MacActiveTitleWaveMath.sweepProgress(elapsed: elapsed)
                    content
                        .textRenderer(MacActiveTitleWaveRenderer(sweepProgress: progress))
                }
            } else {
                content
            }
        }
        .onChange(of: isActive) { _, nowActive in
            if nowActive {
                activationDate = .now
            }
        }
        .onChange(of: controlActiveState) { _, state in
            if state == .key && isActive {
                activationDate = .now
            }
        }
    }
}

/// Emits 30 Hz ticks only during the active sweep phase and sleeps through the
/// rest phase with a single settled frame instead of redrawing at 60 FPS idle.
private nonisolated struct MacActiveTitleWaveSchedule: TimelineSchedule {
    let origin: Date
    private static let frameInterval: TimeInterval = 1.0 / 30.0

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(origin: origin, current: startDate, lowFrequency: mode == .lowFrequency)
    }

    nonisolated struct Entries: Sequence, IteratorProtocol {
        let origin: Date
        var current: Date
        let lowFrequency: Bool

        mutating func next() -> Date? {
            let emitted = current
            let elapsed = Swift.max(0, emitted.timeIntervalSince(origin))
            let cycle = MacActiveTitleWaveMath.cycleDuration
            let sweep = MacActiveTitleWaveMath.sweepDuration
            let cycleIndex = floor(elapsed / cycle)
            let cycleStart = origin.addingTimeInterval(cycleIndex * cycle)
            let sweepEnd = cycleStart.addingTimeInterval(sweep)
            let nextCycleStart = cycleStart.addingTimeInterval(cycle)

            if lowFrequency {
                current = nextCycleStart
                return emitted
            }
            if emitted < sweepEnd {
                let candidate = emitted.addingTimeInterval(frameInterval)
                current = candidate < sweepEnd ? candidate : sweepEnd
            } else {
                current = nextCycleStart
            }
            return emitted
        }
    }
}

extension View {
    func macActivePaneTitleWave(isActive: Bool) -> some View {
        modifier(MacActiveTitleWaveModifier(isActive: isActive))
    }
}
