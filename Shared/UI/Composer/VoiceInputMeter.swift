import SwiftUI

/// Metering is decorative; the native button supplies the accessible action and hit target.
struct VoiceInputMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let level: Float

    var body: some View {
        Image(systemName: "waveform")
            .scaleEffect(x: 1, y: reduceMotion ? 1 : 0.55 + 0.65 * CGFloat(min(max(level, 0), 1)).squareRoot())
            .animation(reduceMotion ? nil : .easeOut(duration: Motion.pressDuration), value: level)
            .accessibilityHidden(true)
    }
}
