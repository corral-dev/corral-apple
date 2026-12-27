import Foundation
import SwiftUI
import XCTest
@testable import Corral

@MainActor
private final class MockVoicePlugin: VoiceInputPlugin {
    let id = "mock-voice"
    let name = "Mock Voice"
    let version = "1.0"
    let isAvailable = true
    var isUserEnabled = true
    var isEntitled = true
    var snapshot = VoiceInputSnapshot()
    var statusSummary = "Auto"

    var startCount = 0
    var stopCount = 0
    var cancelCount = 0
    var onChange: (@MainActor (VoiceInputSnapshot) -> Void)?
    var onCommit: (@MainActor (String) -> Void)?

    func warmUp() {}

    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    ) {
        startCount += 1
        self.onChange = onChange
        self.onCommit = onCommit
        snapshot = VoiceInputSnapshot(phase: .listening)
        onChange(snapshot)
    }

    func stopDictation() {
        stopCount += 1
        snapshot = VoiceInputSnapshot(phase: .finishing, committedText: snapshot.committedText, interimText: snapshot.interimText)
    }

    func cancelDictation() {
        cancelCount += 1
        snapshot = VoiceInputSnapshot(phase: .idle)
        let cb = onChange
        onChange = nil
        onCommit = nil
        cb?(snapshot)
    }

    func emitChange(_ next: VoiceInputSnapshot) {
        snapshot = next
        onChange?(next)
    }

    func emitCommit(_ finalText: String) {
        snapshot = VoiceInputSnapshot(phase: .idle, committedText: finalText)
        let cb = onCommit
        onChange = nil
        onCommit = nil
        cb?(finalText)
    }

    func makeSettingsSheet() -> AnyView { AnyView(EmptyView()) }
}

final class ComposerVoiceCoordinatorTests: XCTestCase {
    @MainActor
    func testSiblingPaneDisappearNeverCancelsActiveDictation() {
        let registry = VoiceInputPluginRegistry()
        let plugin = MockVoicePlugin()
        registry.register(plugin)
        let coordinator = ComposerVoiceSessionCoordinator(registry: registry)

        let paneA = UUID()
        let paneB = UUID()
        var draftA = ""
        var interruptions = 0

        let outcome = coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { _ in interruptions += 1 }
        )
        XCTAssertEqual(outcome, .started)
        XCTAssertTrue(coordinator.isDictating(ownerID: paneA))
        XCTAssertFalse(coordinator.isDictating(ownerID: paneB))

        // Unrelated sibling pane disappearing must be a strict no-op.
        coordinator.cancelIfOwned(by: paneB, reason: "onDisappear")
        XCTAssertEqual(plugin.cancelCount, 0)
        XCTAssertTrue(coordinator.isDictating(ownerID: paneA))
        XCTAssertEqual(interruptions, 0)

        // Incoming speech still streams cleanly into Pane A.
        plugin.emitChange(VoiceInputSnapshot(phase: .listening, rmsLevel: 0.6, committedText: "继续录音", interimText: ""))
        XCTAssertEqual(draftA, "继续录音")
        XCTAssertEqual(coordinator.meter.level, 0.6)

        // Closing the actual owning pane DOES cancel cleanly.
        coordinator.cancelIfOwned(by: paneA, reason: "onDisappear")
        XCTAssertEqual(plugin.cancelCount, 1)
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
    }

    @MainActor
    func testShortcutRoutesToActiveDictatingPaneEvenWhenFocusMoved() {
        let registry = VoiceInputPluginRegistry()
        let plugin = MockVoicePlugin()
        registry.register(plugin)
        let coordinator = ComposerVoiceSessionCoordinator(registry: registry)

        let paneA = UUID()
        let paneB = UUID()
        var draftA = ""

        // Idle: only focused (non-receding) pane handles shortcut.
        XCTAssertTrue(coordinator.shouldHandleToggleShortcut(ownerID: paneA, recedes: false))
        XCTAssertFalse(coordinator.shouldHandleToggleShortcut(ownerID: paneB, recedes: true))

        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { _ in }
        )

        // Focus shifted to Pane B (so Pane A recedes, Pane B does not): shortcut still
        // routes exclusively to Pane A so ⌘⇧M stops the active dictation cleanly.
        XCTAssertTrue(coordinator.shouldHandleToggleShortcut(ownerID: paneA, recedes: true))
        XCTAssertFalse(coordinator.shouldHandleToggleShortcut(ownerID: paneB, recedes: false))
    }

    @MainActor
    func testUnexpectedIdleOrErrorPreservesTextAndAlertsUser() {
        let registry = VoiceInputPluginRegistry()
        let plugin = MockVoicePlugin()
        registry.register(plugin)
        let coordinator = ComposerVoiceSessionCoordinator(registry: registry)

        let paneA = UUID()
        var draftA = "前缀"
        var alerts: [String?] = []

        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { alerts.append($0) }
        )
        plugin.emitChange(VoiceInputSnapshot(phase: .listening, committedText: "第一句", interimText: ""))
        XCTAssertEqual(draftA, "前缀第一句")

        // Unexpected error must preserve text and fire alert callback.
        plugin.emitChange(VoiceInputSnapshot(phase: .error("network dropped"), committedText: "第一句第二句", errorMessage: "网络中断"))
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
        XCTAssertEqual(draftA, "前缀第一句第二句")
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first ?? nil, "网络中断")

        // Unexpected idle transition must never be silent either.
        draftA = ""
        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { alerts.append($0) }
        )
        plugin.emitChange(VoiceInputSnapshot(phase: .idle, committedText: "保留内容"))
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
        XCTAssertEqual(draftA, "保留内容")
        XCTAssertEqual(alerts.count, 2)
    }

    @MainActor
    func testSubmitWhileDictatingImmediateAndDeferredPaths() {
        let registry = VoiceInputPluginRegistry()
        let plugin = MockVoicePlugin()
        registry.register(plugin)
        let coordinator = ComposerVoiceSessionCoordinator(registry: registry)

        let paneA = UUID()
        var draftA = ""
        var deferredSubmits: [ComposerVoiceSessionCoordinator.PendingSubmit] = []

        // Path 1: text already present -> immediate 0ms send + cancel plugin without clobbering draft.
        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { deferredSubmits.append($0) },
            onInterrupted: { _ in }
        )
        draftA = "已经录好的提示词"
        let sendNow = coordinator.prepareSubmitIfOwned(by: paneA, mode: .send, canSendNow: true)
        XCTAssertTrue(sendNow)
        XCTAssertEqual(plugin.cancelCount, 1)
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
        XCTAssertEqual(draftA, "已经录好的提示词")

        // Path 2: empty composer -> stops plugin, waits for trailing commit, then auto-submits.
        draftA = ""
        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { deferredSubmits.append($0) },
            onInterrupted: { _ in }
        )
        let immediate = coordinator.prepareSubmitIfOwned(by: paneA, mode: .followUp, canSendNow: false)
        XCTAssertFalse(immediate)
        XCTAssertEqual(plugin.stopCount, 1)
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
        plugin.emitCommit("尾音文字")
        XCTAssertEqual(draftA, "尾音文字")
        XCTAssertEqual(deferredSubmits, [.followUp])
    }

    func testMergedVoiceDraftSpacingRules() {
        XCTAssertEqual(ComposerVoiceSessionCoordinator.mergedVoiceDraft(prefix: "", spoken: "你好"), "你好")
        XCTAssertEqual(ComposerVoiceSessionCoordinator.mergedVoiceDraft(prefix: "你好", spoken: "世界"), "你好世界")
        XCTAssertEqual(ComposerVoiceSessionCoordinator.mergedVoiceDraft(prefix: "hello", spoken: "world"), "hello world")
        XCTAssertEqual(ComposerVoiceSessionCoordinator.mergedVoiceDraft(prefix: "hello ", spoken: "world"), "hello world")
        XCTAssertEqual(ComposerVoiceSessionCoordinator.mergedVoiceDraft(prefix: "测试", spoken: "API"), "测试API")
    }

    @MainActor
    func testCaptureReadinessSeparatesPreparingFromLiveWaveform() {
        let registry = VoiceInputPluginRegistry()
        let plugin = MockVoicePlugin()
        registry.register(plugin)
        let coordinator = ComposerVoiceSessionCoordinator(registry: registry)

        let paneA = UUID()
        var draftA = ""
        var readyCount = 0

        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { _ in },
            onCaptureReady: { readyCount += 1 }
        )
        // Initial connecting snapshot before mic hardware opens keeps isCaptureReady false.
        plugin.emitChange(VoiceInputSnapshot(phase: .connecting, isCaptureReady: false, rmsLevel: 0))
        XCTAssertTrue(coordinator.isDictating(ownerID: paneA))
        XCTAssertFalse(coordinator.meter.isCaptureReady)
        XCTAssertEqual(readyCount, 0)

        // The instant local capture opens (even while network is still .connecting), isCaptureReady flips true once.
        plugin.emitChange(VoiceInputSnapshot(phase: .connecting, isCaptureReady: true, rmsLevel: 0))
        XCTAssertTrue(coordinator.meter.isCaptureReady)
        XCTAssertEqual(readyCount, 1)

        // Subsequent RMS/listening updates do not re-fire the ready callback.
        plugin.emitChange(VoiceInputSnapshot(phase: .listening, isCaptureReady: true, rmsLevel: 0.4))
        XCTAssertEqual(readyCount, 1)

        // Stopping resets capture readiness immediately.
        coordinator.toggle(
            ownerID: paneA,
            getText: { draftA },
            setText: { draftA = $0 },
            onSubmitReady: { _ in },
            onInterrupted: { _ in }
        )
        XCTAssertFalse(coordinator.meter.isCaptureReady)
        XCTAssertFalse(coordinator.isDictating(ownerID: paneA))
    }
}
