import Foundation
import Observation
import os

/// Isolates high-frequency (~17 Hz) microphone RMS level updates and hardware
/// capture readiness from `ComposerBar.body` so audio metering never re-evaluates
/// `MacComposerTextView` or the composer card.
@MainActor
@Observable
final class ComposerVoiceMeterState {
    var level: Float = 0
    var isCaptureReady = false
}

/// Single authoritative owner of active composer voice dictation across all open panes.
///
/// Decouples the process-wide `VoiceInputPlugin` singleton from individual `ComposerBar`
/// view lifecycles so closing, switching, or remounting an inactive split pane can never
/// cancel an active dictation owned by another pane.
@MainActor
@Observable
final class ComposerVoiceSessionCoordinator {
    enum PendingSubmit: Equatable {
        case send
        case followUp
    }

    enum ToggleOutcome: Equatable {
        case started
        case stopped
        case needsUpgrade
        case disabled
    }

    static let shared = ComposerVoiceSessionCoordinator()
    private static let logger = Logger(subsystem: "com.caozc.corral.voice", category: "ComposerVoice")

    /// Owning composer instance currently actively recording (`.connecting` / `.listening`).
    /// Only changes on dictation start/stop/cancel/error — never on 17 Hz RMS meter ticks.
    private(set) var activeOwnerID: UUID?

    /// Dedicated observable meter box read exclusively by `ComposerVoiceActionButton`.
    @ObservationIgnored let meter = ComposerVoiceMeterState()

    @ObservationIgnored private let registry: VoiceInputPluginRegistry
    @ObservationIgnored private var sessionToken: UInt64 = 0
    @ObservationIgnored private var draftPrefix: String = ""
    @ObservationIgnored private var lastCombinedText: String = ""
    @ObservationIgnored private var stopBaselineText: String?
    @ObservationIgnored private var pendingSubmit: PendingSubmit?
    @ObservationIgnored private var getText: (() -> String)?
    @ObservationIgnored private var setText: ((String) -> Void)?
    @ObservationIgnored private var onSubmitReady: ((PendingSubmit) -> Void)?
    @ObservationIgnored private var onInterrupted: ((String?) -> Void)?
    @ObservationIgnored private var onCaptureReady: (() -> Void)?

    init(registry: VoiceInputPluginRegistry = .shared) {
        self.registry = registry
    }

    func isDictating(ownerID: UUID) -> Bool {
        activeOwnerID == ownerID
    }

    /// Routes keyboard shortcut toggles (`⌘⇧M`): when any composer is dictating,
    /// always route to that active owner (even if focus briefly shifted to another
    /// split pane); otherwise route to the currently focused non-receding pane.
    func shouldHandleToggleShortcut(ownerID: UUID, recedes: Bool) -> Bool {
        if let activeOwnerID {
            return activeOwnerID == ownerID
        }
        return !recedes
    }

    @discardableResult
    func toggle(
        ownerID: UUID,
        getText: @escaping @MainActor () -> String,
        setText: @escaping @MainActor (String) -> Void,
        onSubmitReady: @escaping @MainActor (PendingSubmit) -> Void,
        onInterrupted: @escaping @MainActor (String?) -> Void,
        onCaptureReady: (@MainActor () -> Void)? = nil
    ) -> ToggleOutcome {
        guard registry.isEnabled else { return .disabled }
        let plugin = registry.plugin

        if activeOwnerID == ownerID {
            // Immediately restore the mic icon with zero spinner while letting any
            // in-flight trailing words settle silently in the background.
            pendingSubmit = nil
            stopBaselineText = getText()
            activeOwnerID = nil
            meter.level = 0
            meter.isCaptureReady = false
            lastCombinedText = ""
            plugin.stopDictation()
            return .stopped
        }

        guard plugin.isEntitled else { return .needsUpgrade }

        // If a sibling pane still owned an active session, cancel it cleanly
        // before handing ownership to the newly clicked pane.
        if let previousOwner = activeOwnerID, previousOwner != ownerID {
            cancelIfOwned(by: previousOwner, reason: "switched_owner")
        }

        sessionToken &+= 1
        let token = sessionToken
        activeOwnerID = ownerID
        stopBaselineText = nil
        pendingSubmit = nil
        draftPrefix = getText()
        meter.level = 0
        meter.isCaptureReady = false
        lastCombinedText = ""
        self.getText = getText
        self.setText = setText
        self.onSubmitReady = onSubmitReady
        self.onInterrupted = onInterrupted
        self.onCaptureReady = onCaptureReady

        plugin.startDictation(
            contextSummary: nil,
            onChange: { [weak self] snap in
                self?.handleChange(snap, ownerID: ownerID, token: token)
            },
            onCommit: { [weak self] finalText in
                self?.handleCommit(finalText, ownerID: ownerID, token: token)
            }
        )
        return .started
    }

    /// Cancels active dictation **only** if `ownerID` is the current owner.
    /// Closing or switching a sibling split pane is a strict no-op.
    func cancelIfOwned(by ownerID: UUID, reason: String) {
        guard activeOwnerID == ownerID else { return }
        Self.logger.info("Cancelling owned voice dictation (reason=\(reason, privacy: .public))")
        sessionToken &+= 1
        activeOwnerID = nil
        pendingSubmit = nil
        stopBaselineText = nil
        meter.level = 0
        meter.isCaptureReady = false
        lastCombinedText = ""
        clearCallbacks()
        registry.plugin.cancelDictation()
    }

    /// Coordinates Enter/Send pressed while dictating.
    /// - Returns `true` if the caller should submit immediately (0 ms).
    /// - Returns `false` if the composer is currently empty and submission is
    ///   deferred until the trailing final transcript commits.
    func prepareSubmitIfOwned(
        by ownerID: UUID,
        mode: PendingSubmit,
        canSendNow: Bool
    ) -> Bool {
        guard activeOwnerID == ownerID else { return true }
        if canSendNow {
            pendingSubmit = nil
            stopBaselineText = nil
            sessionToken &+= 1
            activeOwnerID = nil
            meter.level = 0
            meter.isCaptureReady = false
            lastCombinedText = ""
            clearCallbacks()
            registry.plugin.cancelDictation()
            return true
        }
        // Composer is still empty (user tapped Send right after speaking before text arrived):
        // restore mic icon immediately and auto-send once the final transcript commits.
        pendingSubmit = mode
        stopBaselineText = getText?()
        activeOwnerID = nil
        meter.level = 0
        meter.isCaptureReady = false
        lastCombinedText = ""
        let plugin = registry.plugin
        plugin.stopDictation()
        if !plugin.snapshot.isActive, pendingSubmit != nil {
            pendingSubmit = nil
            return true
        }
        return false
    }

    // MARK: - Plugin Callbacks

    private func handleChange(_ snap: VoiceInputSnapshot, ownerID: UUID, token: UInt64) {
        guard sessionToken == token else { return }
        let isStillActiveOwner = (activeOwnerID == ownerID)
        guard isStillActiveOwner else {
            if !snap.isActive {
                pendingSubmit = nil
                stopBaselineText = nil
            }
            return
        }

        meter.level = snap.rmsLevel

        if case .error(let rawErr) = snap.phase {
            preserveTextIfLonger(snap.committedText)
            activeOwnerID = nil
            meter.level = 0
            meter.isCaptureReady = false
            lastCombinedText = ""
            pendingSubmit = nil
            let detail = (snap.errorMessage ?? rawErr).trimmingCharacters(in: .whitespacesAndNewlines)
            let interrupted = onInterrupted
            clearCallbacks()
            interrupted?(detail.isEmpty ? nil : detail)
            return
        }

        let stillRecording = snap.phase == .connecting || snap.phase == .listening
        if !stillRecording {
            preserveTextIfLonger(snap.committedText)
            activeOwnerID = nil
            meter.level = 0
            meter.isCaptureReady = false
            lastCombinedText = ""
            if !snap.isActive {
                pendingSubmit = nil
            }
            if snap.phase == .idle {
                Self.logger.warning("Voice dictation ended unexpectedly to idle while composer was recording")
                let interrupted = onInterrupted
                clearCallbacks()
                interrupted?(nil)
            }
            return
        }

        let captureReady = snap.isCaptureReady || snap.rmsLevel > 0
        if captureReady && !meter.isCaptureReady {
            meter.isCaptureReady = true
            onCaptureReady?()
        } else if !captureReady && meter.isCaptureReady {
            meter.isCaptureReady = false
        }

        let combined = snap.combinedText
        if combined != lastCombinedText {
            lastCombinedText = combined
            let nextDraft = Self.mergedVoiceDraft(prefix: draftPrefix, spoken: combined)
            if let currentText = getText?(), nextDraft != currentText {
                setText?(nextDraft)
            }
        }
    }

    private func handleCommit(_ finalText: String, ownerID: UUID, token: UInt64) {
        guard sessionToken == token else { return }
        let baseline = stopBaselineText
        stopBaselineText = nil
        let wasStillRecording = (activeOwnerID == ownerID)
        if wasStillRecording {
            activeOwnerID = nil
        }
        meter.level = 0
        meter.isCaptureReady = false
        lastCombinedText = ""

        if !finalText.isEmpty,
           let currentText = getText?(),
           wasStillRecording || baseline == nil || currentText == baseline {
            let merged = Self.mergedVoiceDraft(prefix: draftPrefix, spoken: finalText)
            // Never roll back already-displayed text to a strict shorter prefix on background commit.
            if wasStillRecording || baseline == nil || merged.count >= currentText.count || !currentText.hasPrefix(merged) {
                setText?(merged)
            }
        }
        let submit = pendingSubmit
        pendingSubmit = nil
        let submitCallback = onSubmitReady
        clearCallbacks()
        if let submit {
            submitCallback?(submit)
        }
    }

    private func preserveTextIfLonger(_ spoken: String) {
        guard !spoken.isEmpty, let currentText = getText?() else { return }
        let merged = Self.mergedVoiceDraft(prefix: draftPrefix, spoken: spoken)
        if merged.count >= currentText.count || !currentText.hasPrefix(merged) {
            setText?(merged)
        }
    }

    private func clearCallbacks() {
        getText = nil
        setText = nil
        onSubmitReady = nil
        onInterrupted = nil
        onCaptureReady = nil
    }

    // MARK: - Text Merging

    nonisolated static func mergedVoiceDraft(prefix: String, spoken: String) -> String {
        guard !spoken.isEmpty else { return prefix }
        let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return spoken }
        guard !prefix.hasSuffix(" "), !prefix.hasSuffix("\n"),
              let lastScalar = prefix.unicodeScalars.last,
              let firstScalar = spoken.unicodeScalars.first else {
            return prefix + spoken
        }
        let needsSpace = !isCJKOrPunctuation(lastScalar) && !isCJKOrPunctuation(firstScalar)
        return needsSpace ? "\(prefix) \(spoken)" : "\(prefix)\(spoken)"
    }

    nonisolated private static func isCJKOrPunctuation(_ scalar: UnicodeScalar) -> Bool {
        if CharacterSet.punctuationCharacters.contains(scalar)
            || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return true
        }
        switch scalar.value {
        case 0x3000...0x30FF, // CJK symbols, Hiragana, Katakana
             0x3400...0x4DBF, // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF00...0xFFEF: // Fullwidth forms
            return true
        default:
            return false
        }
    }
}
