import Foundation
import XCTest
@testable import Corral

@MainActor
final class ChatImageStateMachineTests: XCTestCase {
    func testColdLoadTransitionsIdleLoadingReadyAndNeverReschedules() {
        var sm = ChatImageStateMachine(retryDelays: [0.5, 2.0, 5.0])
        let key = ChatImageRefKey(seq: 190, ref: "tmp/activity-acceptance/lock-screen.png")

        XCTAssertEqual(sm.phase(for: key), .idle)
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .loadNow)
        XCTAssertTrue(sm.shouldShowPlaceholder(for: key, hasCachedImage: false))

        sm.markLoading(key)
        XCTAssertEqual(sm.phase(for: key), .loading)
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .skip)

        XCTAssertTrue(sm.recordSuccess(key, tier: .high))
        XCTAssertEqual(sm.phase(for: key), .ready(highestTier: .high))
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .skip)
        XCTAssertFalse(sm.shouldShowPlaceholder(for: key, hasCachedImage: true))
        // Same-or-lower tier success is a no-op; higher-tier upgrade returns true.
        XCTAssertFalse(sm.recordSuccess(key, tier: .high))
        XCTAssertTrue(sm.recordSuccess(key, tier: .full))
    }

    func testTransientFailureSchedulesBoundedBackoffAndRecoversOnReset() {
        var sm = ChatImageStateMachine(retryDelays: [0.5, 2.0, 5.0])
        let key = ChatImageRefKey(seq: 190, ref: "tmp/activity-acceptance/lock-screen.png")
        let t0 = Date(timeIntervalSince1970: 1_000)

        let d1 = sm.recordFailure(key, isDefinitiveMissing: false, hasLowerTierCache: false, now: t0)
        XCTAssertEqual(d1, 0.5)
        XCTAssertTrue(sm.shouldShowPlaceholder(for: key, hasCachedImage: false))
        XCTAssertFalse(sm.isTransientRetryExhausted(key))
        let decision = sm.scheduleDecision(for: key, hasCachedImage: false, now: t0.addingTimeInterval(0.2))
        if case let .retryAfter(remaining) = decision {
            XCTAssertEqual(remaining, 0.3, accuracy: 0.001)
        } else {
            XCTFail("Expected retryAfter(~0.3), got \(decision)")
        }
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false, now: t0.addingTimeInterval(0.6)), .loadNow)

        let d2 = sm.recordFailure(key, isDefinitiveMissing: false, hasLowerTierCache: false, now: t0.addingTimeInterval(1))
        XCTAssertEqual(d2, 2.0)

        let d3 = sm.recordFailure(key, isDefinitiveMissing: false, hasLowerTierCache: false, now: t0.addingTimeInterval(4))
        XCTAssertEqual(d3, 5.0)
        XCTAssertTrue(sm.isTransientRetryExhausted(key))

        // 4th failure exhausts automatic retries; no further auto-schedule until revisit/reconnect.
        let d4 = sm.recordFailure(key, isDefinitiveMissing: false, hasLowerTierCache: false, now: t0.addingTimeInterval(10))
        XCTAssertNil(d4)
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false, now: t0.addingTimeInterval(999)), .skip)

        // Pane revisit / app foreground resets transient failures so images self-heal immediately.
        let resetKeys = sm.resetTransientFailures()
        XCTAssertEqual(resetKeys, [key])
        XCTAssertEqual(sm.phase(for: key), .idle)
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .loadNow)
    }

    func testDefinitiveMissingHidesPlaceholderAndClearsOnlyOnReconnectReset() {
        var sm = ChatImageStateMachine()
        let key = ChatImageRefKey(seq: 42, ref: "/tmp/missing.png")

        let retry = sm.recordFailure(key, isDefinitiveMissing: true, hasLowerTierCache: false)
        XCTAssertNil(retry)
        XCTAssertTrue(sm.isDefinitiveMissing(key))
        XCTAssertFalse(sm.shouldShowPlaceholder(for: key, hasCachedImage: false))
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .skip)

        // Pane revisit does NOT retry definitive not_found.
        XCTAssertTrue(sm.resetTransientFailures().isEmpty)
        XCTAssertTrue(sm.isDefinitiveMissing(key))

        // Client/host/connection rebind clears negative state so recovered host files load.
        sm.resetAllNegativeState()
        XCTAssertEqual(sm.phase(for: key), .idle)
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .loadNow)
    }

    func testLightboxFullTierSuccessOverridesTransientFailure() {
        var sm = ChatImageStateMachine()
        let key = ChatImageRefKey(seq: 190, ref: "tmp/activity-acceptance/island.png")

        _ = sm.recordFailure(key, isDefinitiveMissing: false, hasLowerTierCache: false)
        XCTAssertTrue(sm.recordSuccess(key, tier: .full))
        XCTAssertEqual(sm.phase(for: key), .ready(highestTier: .full))
        XCTAssertEqual(sm.scheduleDecision(for: key, hasCachedImage: false), .skip)
    }

    func testLowerTierCachePreventsFailurePoisoning() {
        var sm = ChatImageStateMachine()
        let key = ChatImageRefKey(seq: 45, ref: "/tmp/coco.png")

        let retry = sm.recordFailure(key, isDefinitiveMissing: true, hasLowerTierCache: true)
        XCTAssertNil(retry)
        XCTAssertFalse(sm.isDefinitiveMissing(key))
        XCTAssertEqual(sm.phase(for: key), .ready(highestTier: .low))
    }

    func testDiagnosticsRecordsMethodAndRemoteErrorCodeOnRejection() {
        let diag = ClientDiagnostics(directory: nil)
        diag.record(.responseRejected, plane: "data", method: WireProtocol.mMediaImage, remoteErrorCode: WireProtocol.eNotFound)
        diag.record(.mediaRetryExhausted, method: WireProtocol.mMediaImage)

        XCTAssertEqual(diag.events.count, 2)
        XCTAssertEqual(diag.events[0].event, .responseRejected)
        XCTAssertEqual(diag.events[0].plane, "data")
        XCTAssertEqual(diag.events[0].method, WireProtocol.mMediaImage)
        XCTAssertEqual(diag.events[0].remoteErrorCode, WireProtocol.eNotFound)
        XCTAssertEqual(diag.events[1].event, .mediaRetryExhausted)
        XCTAssertEqual(diag.events[1].method, WireProtocol.mMediaImage)
    }
}
