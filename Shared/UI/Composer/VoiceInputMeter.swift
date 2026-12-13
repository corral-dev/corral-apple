import SwiftUI

/// Live acoustic equalizer that reacts immediately to voice level and cadence changes.
/// Bars inherit the foreground style. Metering is decorative; the parent button supplies
/// the accessible action and hit target.
struct VoiceInputMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.interfaceScale) private var interfaceScale
    let level: Float
    var barCount: Int = 5
    var maxBarHeight: CGFloat = 18

    private struct BarProfile {
        let weight: Double
        let freq: Double
        let phase: Double
    }

    /// Symmetric arch envelope with per-bar harmonic speed and phase so vocal pitch
    /// and volume variations produce lively, high-contrast wave motion.
    private static func profiles(count: Int) -> [BarProfile] {
        let n = max(count, 1)
        return (0..<n).map { index in
            let t = n == 1 ? 0.5 : Double(index) / Double(n - 1)
            let arch = sin(t * .pi)
            return BarProfile(
                weight: 0.48 + 0.52 * arch,
                freq: 11.4 + Double((index * 7) % 5) * 1.35,
                phase: Double(index) * 1.32
            )
        }
    }

    var body: some View {
        let clamped = Double(min(max(level, 0), 1))
        // Perceptual gain calibrated for conversational mic RMS (0.03-0.25) so normal speech
        // drives full, expressive bar travel without waiting for shouting.
        let boosted = min(clamped * 2.8, 1.0)
        let energy = pow(boosted, 0.48)
        let profiles = Self.profiles(count: barCount)

        if reduceMotion {
            bars(profiles, at: 0, energy: energy, animated: false)
                .accessibilityHidden(true)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                bars(profiles, at: context.date.timeIntervalSinceReferenceDate, energy: energy, animated: true)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func bars(_ profiles: [BarProfile], at time: TimeInterval, energy: Double, animated: Bool) -> some View {
        let scale = Double(interfaceScale)
        let maxHeight = Double(maxBarHeight) * scale
        let minHeight = 3.0 * scale
        let barWidth = max(2.2, 2.5 * scale)
        let spacing = max(2.0, 2.3 * scale)

        HStack(alignment: .center, spacing: spacing) {
            ForEach(profiles.indices, id: \.self) { index in
                let fraction = Self.barFraction(
                    profile: profiles[index],
                    time: time,
                    energy: energy,
                    animated: animated
                )
                Capsule(style: .continuous)
                    .frame(width: barWidth, height: minHeight + (maxHeight - minHeight) * fraction)
            }
        }
        .frame(height: maxHeight)
        .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 380, damping: 22), value: energy)
    }

    private static func barFraction(
        profile: BarProfile,
        time: TimeInterval,
        energy: Double,
        animated: Bool
    ) -> Double {
        guard animated else {
            return min(max(0.18 + energy * 0.82 * profile.weight, 0.12), 1.0)
        }
        // Expressive breathing ripple while listening, opening into deep trough-to-crest waves on speech.
        let idleWave = 0.10 + 0.22 * profile.weight * (0.5 + 0.5 * sin(time * 4.2 + profile.phase))
        let primary = 0.5 + 0.5 * sin(time * profile.freq + profile.phase)
        let harmonic = 0.5 + 0.5 * sin(time * (profile.freq * 0.57) - profile.phase * 1.4)
        let wave = primary * 0.72 + harmonic * 0.28
        let vocalWave = 0.12 + 0.88 * pow(wave, 1.15)
        let driven = energy * (0.30 + 0.70 * profile.weight) * vocalWave
        return min(max(idleWave * (1.0 - energy * 0.65) + driven, 0.10), 1.0)
    }
}
