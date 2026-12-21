import SwiftUI

/// Shared session-list structure motion tokens and scoped animator for Mac and
/// iOS. Only ordered visible structure changes animate; content updates, first
/// loads and Reduce Motion stay still.
enum SessionListStructureMotion {
    /// Native smooth spring with zero bounce (~280 ms).
    static let animation: Animation = .smooth(
        duration: SessionListStructureMotionTiming.duration,
        extraBounce: 0
    )

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

extension SessionListStructureSignature {
    init(sections: [(id: String, rowIDs: [String])]) {
        self.init(sections: sections.map { Section(id: $0.id, rowIDs: $0.rowIDs) })
    }
}

/// Applies `.animation(_:value:)` to a list only when the ordered visible
/// structure changes by stable identity. `context` resets the baseline without
/// animation for host, list-mode or first-smart-snapshot transitions.
struct SessionListStructureAnimation<Context: Equatable>: ViewModifier {
    let signature: SessionListStructureSignature
    let context: Context

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var baseline: SessionListStructureSignature?
    @State private var recordedContext: Context?

    func body(content: Content) -> some View {
        let tracker = SessionListStructureMotionTracker(baseline: baseline)
        let animates = recordedContext == context
            && tracker.shouldAnimate(to: signature, reduceMotion: reduceMotion)
        content
            .animation(
                animates ? SessionListStructureMotion.animation : nil,
                value: signature
            )
            .onChange(of: signature, initial: true) { _, next in
                recordedContext = context
                baseline = next.isEmpty ? nil : next
            }
            .onChange(of: context) { _, next in
                recordedContext = next
                baseline = signature.isEmpty ? nil : signature
            }
    }
}

extension View {
    func sessionListStructureAnimation(
        signature: SessionListStructureSignature,
        context: String
    ) -> some View {
        modifier(SessionListStructureAnimation(signature: signature, context: context))
    }
}
