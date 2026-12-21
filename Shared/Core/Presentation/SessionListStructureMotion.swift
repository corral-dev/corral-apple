import Foundation

/// Ordered visible identities of a session list. Equality compares only the
/// section and row identities in display order, so content-only updates
/// (title, preview, timestamp, status, count) never change a signature.
nonisolated struct SessionListStructureSignature: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let id: String
        let rowIDs: [String]

        init(id: String, rowIDs: [String]) {
            self.id = id
            self.rowIDs = rowIDs
        }
    }

    let sections: [Section]

    init(sections: [Section]) {
        self.sections = sections
    }

    var isEmpty: Bool { sections.isEmpty }
}

/// Tracks the last rendered structure to animate only real ordered visible
/// changes. The first non-empty structure establishes the baseline; empty
/// placeholders clear it so later first appearances stay still.
nonisolated struct SessionListStructureMotionTracker: Equatable, Sendable {
    private(set) var baseline: SessionListStructureSignature?

    init(baseline: SessionListStructureSignature? = nil) {
        self.baseline = baseline
    }

    func shouldAnimate(to next: SessionListStructureSignature, reduceMotion: Bool = false) -> Bool {
        guard !reduceMotion, !next.isEmpty, let baseline, !baseline.isEmpty else { return false }
        return baseline != next
    }

    mutating func record(_ next: SessionListStructureSignature) {
        baseline = next.isEmpty ? nil : next
    }

    @discardableResult
    mutating func consume(_ next: SessionListStructureSignature, reduceMotion: Bool = false) -> Bool {
        let animates = shouldAnimate(to: next, reduceMotion: reduceMotion)
        record(next)
        return animates
    }

    mutating func reset() {
        baseline = nil
    }
}

nonisolated enum SessionListStructureMotionTiming {
    /// Native smooth spring duration in seconds; extra bounce is zero.
    static let duration: Double = 0.28
}
