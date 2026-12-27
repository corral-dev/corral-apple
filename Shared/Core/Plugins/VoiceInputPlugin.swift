import Observation
import SwiftUI

/// Lifecycle state of an active voice dictation session.
enum VoiceInputPhase: Equatable, Sendable {
    case idle
    case connecting
    case listening
    case finishing
    case error(String)
}

/// Immutable snapshot emitted by a voice input plugin during dictation.
struct VoiceInputSnapshot: Equatable, Sendable {
    var phase: VoiceInputPhase = .idle
    /// True once local microphone capture is actually open and recording PCM audio
    /// (independent of network `.connecting` vs `.listening`, since early audio is buffered).
    var isCaptureReady: Bool = false
    var rmsLevel: Float = 0
    var committedText: String = ""
    var interimText: String = ""
    var errorMessage: String? = nil

    var combinedText: String {
        if interimText.isEmpty { return committedText }
        if committedText.isEmpty { return interimText }
        let trimmedCommitted = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInterim = interimText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedInterim.isEmpty { return committedText }
        if trimmedCommitted.isEmpty { return interimText }
        if interimText.hasPrefix(committedText) || trimmedInterim.hasPrefix(trimmedCommitted) {
            return interimText
        }
        if trimmedCommitted.hasSuffix(trimmedInterim) {
            return committedText
        }
        return committedText + interimText
    }

    var isActive: Bool {
        switch phase {
        case .connecting, .listening, .finishing:
            return true
        case .idle, .error:
            return false
        }
    }
}

/// Open-core client extension contract for voice dictation plugins.
/// The open-source repository ships only this protocol and `DisabledVoiceInputPlugin`;
/// closed-source Pro builds register a concrete implementation at launch.
@MainActor
protocol VoiceInputPlugin: AnyObject {
    var id: String { get }
    var name: String { get }
    var version: String { get }
    var isAvailable: Bool { get }
    var isUserEnabled: Bool { get set }
    var isEntitled: Bool { get }
    var statusSummary: String { get }
    var snapshot: VoiceInputSnapshot { get }

    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    )
    func stopDictation()
    func cancelDictation()
    func warmUp()
    func releaseStandby()
    func makeSettingsSheet() -> AnyView
}

extension VoiceInputPlugin {
    func warmUp() {}
    func releaseStandby() {}
    func statusSummary(for locale: Locale) -> String { statusSummary }
}

@MainActor
final class DisabledVoiceInputPlugin: VoiceInputPlugin {
    let id = "disabled"
    let name = "voice"
    let version = ""
    let isAvailable = false
    var isUserEnabled = false
    let isEntitled = false
    let statusSummary = ""
    let snapshot = VoiceInputSnapshot()

    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    ) {}

    func stopDictation() {}
    func cancelDictation() {}

    func makeSettingsSheet() -> AnyView {
        AnyView(EmptyView())
    }
}

/// Global registry for the active client-side voice input plugin.
@MainActor
@Observable
final class VoiceInputPluginRegistry {
    static let shared = VoiceInputPluginRegistry()

    private(set) var plugin: any VoiceInputPlugin = DisabledVoiceInputPlugin()
    /// Incremented by the voice input command when the focused pane is in Chat mode.
    var composerToggleRequest = 0
    /// Incremented by mobile terminal controls (`TerminalShortcutStrip` / `⌘⇧M`) to toggle terminal dictation.
    var terminalToggleRequest = 0
    var requestedTerminalKey: String?

    func requestTerminalToggle(sessionKey: String?) {
        requestedTerminalKey = sessionKey
        terminalToggleRequest &+= 1
    }

    /// True when the closed-source plugin is compiled into this build.
    var isAvailable: Bool { plugin.isAvailable }

    /// True when the plugin is compiled in AND enabled by the user's toggle in Settings → Plugins.
    var isEnabled: Bool { plugin.isAvailable && plugin.isUserEnabled }

    func register(_ plugin: any VoiceInputPlugin) {
        self.plugin = plugin
    }
}
