import XCTest
@testable import Corral

@MainActor
final class SessionListStructureMotionTests: XCTestCase {
    private func signature(_ sections: [(String, [String])]) -> SessionListStructureSignature {
        SessionListStructureSignature(sections: sections.map {
            .init(id: $0.0, rowIDs: $0.1)
        })
    }

    func testFirstNonEmptyStructureEstablishesBaselineWithoutAnimation() {
        var tracker = SessionListStructureMotionTracker()
        let initial = signature([("today", ["a", "b"])])
        XCTAssertFalse(tracker.shouldAnimate(to: initial))
        XCTAssertFalse(tracker.consume(initial))
        XCTAssertEqual(tracker.baseline, initial)
    }

    func testContentOnlyUpdateDoesNotAnimate() {
        var tracker = SessionListStructureMotionTracker()
        let first = signature([("today", ["a", "b"])])
        XCTAssertFalse(tracker.consume(first))
        // Same stable identities and order represent title/preview/time/status updates.
        let contentChanged = signature([("today", ["a", "b"])])
        XCTAssertFalse(tracker.consume(contentChanged))
        XCTAssertEqual(tracker.baseline, contentChanged)
    }

    func testInsertRemoveAndReorderAnimate() {
        var tracker = SessionListStructureMotionTracker()
        let base = signature([("today", ["a", "b", "c"])])
        XCTAssertFalse(tracker.consume(base))
        XCTAssertTrue(tracker.consume(signature([("today", ["a", "b", "c", "d"])])))
        XCTAssertTrue(tracker.consume(signature([("today", ["a", "b", "c"])])))
        XCTAssertTrue(tracker.consume(signature([("today", ["c", "a", "b"])])))
    }

    func testCrossGroupMoveAndSectionOrderAnimate() {
        var tracker = SessionListStructureMotionTracker()
        XCTAssertFalse(tracker.consume(signature([("g1", ["a", "b"]), ("g2", ["c"])])))
        // b moves from g1 to g2; flattened row order may be unchanged.
        XCTAssertTrue(tracker.consume(signature([("g1", ["a"]), ("g2", ["b", "c"])])))
        // Sections swap while rows stay inside their groups.
        XCTAssertTrue(tracker.consume(signature([("g2", ["b", "c"]), ("g1", ["a"])])))
    }

    func testPreviewControlAppearanceAnimates() {
        var tracker = SessionListStructureMotionTracker()
        let preview = signature([("smart-group-g", ["a", "b", "c"])])
        XCTAssertFalse(tracker.consume(preview))
        // Hidden count changes without altering visible rows or the control identity.
        XCTAssertFalse(tracker.consume(preview))
        let withControl = signature([("smart-group-g", ["a", "b", "c", "control:smart-group-g"])])
        XCTAssertTrue(tracker.consume(withControl))
    }

    func testCollapsedSectionHidesRowsFromSignature() {
        var tracker = SessionListStructureMotionTracker()
        XCTAssertFalse(tracker.consume(signature([("today", ["a"]), ("earlier", [])])))
        // Rows change inside a collapsed section: signature stays equal, no animation.
        XCTAssertFalse(tracker.consume(signature([("today", ["a"]), ("earlier", [])])))
        // Expanding reveals rows: ordered visible structure changed.
        XCTAssertTrue(tracker.consume(signature([("today", ["a"]), ("earlier", ["b"])])))
    }

    func testEmptyPlaceholderClearsBaselineAndReappearanceStaysStill() {
        var tracker = SessionListStructureMotionTracker()
        XCTAssertFalse(tracker.consume(signature([("today", ["a"])])))
        XCTAssertFalse(tracker.consume(signature([])))
        XCTAssertNil(tracker.baseline)
        XCTAssertFalse(tracker.consume(signature([("today", ["a", "b"])])))
        XCTAssertEqual(tracker.baseline, signature([("today", ["a", "b"])]))
    }

    func testReduceMotionSuppressesAnimationButStillRecordsStructure() {
        var tracker = SessionListStructureMotionTracker()
        XCTAssertFalse(tracker.consume(signature([("today", ["a"])]), reduceMotion: true))
        XCTAssertFalse(tracker.consume(signature([("today", ["b"])]), reduceMotion: true))
        XCTAssertEqual(tracker.baseline, signature([("today", ["b"])]))
        // Once Reduce Motion turns off, the next real change animates against the latest baseline.
        XCTAssertTrue(tracker.consume(signature([("today", ["b", "c"])])))
    }

    func testResetDropsBaseline() {
        var tracker = SessionListStructureMotionTracker()
        XCTAssertFalse(tracker.consume(signature([("today", ["a"])])))
        tracker.reset()
        XCTAssertNil(tracker.baseline)
        XCTAssertFalse(tracker.consume(signature([("smart-group-g", ["a"])])))
    }

    func testMotionTimingIsNativeSmoothNoBounceDuration() {
        XCTAssertEqual(SessionListStructureMotionTiming.duration, 0.28, accuracy: 0.001)
    }
}
