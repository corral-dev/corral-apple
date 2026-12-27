import SwiftUI
#if canImport(CorralVoicePlugin)
import CorralVoicePlugin
#endif

@MainActor
enum ProVoicePluginBootstrap {
    static func registerIfAvailable() {
        #if canImport(CorralVoicePlugin)
        VoiceInputPluginRegistry.shared.register(CorralVoicePluginAdapter())
        #endif
    }
}

#if canImport(CorralVoicePlugin)
private struct RegistryBackedVoiceCredentials: CorralVoiceCredentialsProvider {
    @MainActor var isSignedIn: Bool { AccountPluginRegistry.shared.plugin.isSignedIn }
    @MainActor var isEntitled: Bool { AccountPluginRegistry.shared.plugin.isEntitled }
    @MainActor func validAccessToken(forceRefresh: Bool) async -> String? {
        await AccountPluginRegistry.shared.plugin.validAccessToken(forceRefresh: forceRefresh)
    }
}

@MainActor
private final class CorralVoicePluginAdapter: VoiceInputPlugin {
    let id = "com.caozc.corral.voice-pro"
    let name = "voice"
    let version = "0.2.0"
    let isAvailable = true
    private let settings = CorralVoiceSettingsStore.shared
    private lazy var controller = CorralVoiceController(
        settings: settings,
        credentialsProvider: RegistryBackedVoiceCredentials()
    )

    var isUserEnabled: Bool {
        get { settings.isEnabled }
        set {
            settings.isEnabled = newValue
            if newValue {
                controller.warmUp()
            } else {
                controller.releaseStandby()
            }
        }
    }

    var isEntitled: Bool {
        AccountPluginRegistry.shared.plugin.isEntitled
    }

    var statusSummary: String {
        settings.statusSummary(for: nil)
    }

    func statusSummary(for locale: Locale) -> String {
        settings.statusSummary(for: locale)
    }

    var snapshot: VoiceInputSnapshot {
        Self.mapSnapshot(controller.snapshot)
    }

    func startDictation(
        contextSummary: String?,
        onChange: @escaping @MainActor (VoiceInputSnapshot) -> Void,
        onCommit: @escaping @MainActor (String) -> Void
    ) {
        controller.start(
            contextSummary: contextSummary,
            onChange: { snap in
                onChange(Self.mapSnapshot(snap))
            },
            onCommit: onCommit
        )
    }

    func stopDictation() {
        controller.stop()
    }

    func cancelDictation() {
        controller.cancel()
    }

    func warmUp() {
        controller.warmUp()
    }

    func releaseStandby() {
        controller.releaseStandby()
    }

    func makeSettingsSheet() -> AnyView {
        AnyView(
            CorralVoiceSettingsView(
                store: settings,
                onPreferredDeviceChanged: { [weak self] in
                    guard let self else { return }
                    self.controller.releaseStandby()
                    if self.isUserEnabled {
                        self.controller.warmUp()
                    }
                }
            )
        )
    }

    private static func mapSnapshot(_ raw: CorralVoiceSnapshot) -> VoiceInputSnapshot {
        // A failed capture is never a commit. Release both terminal and chat
        // owners without replacing the last visible draft or leaking diagnostics.
        let phase: VoiceInputPhase
        switch raw.phase {
        case .error: return VoiceInputSnapshot()
        case .idle: phase = .idle
        case .connecting: phase = .connecting
        case .listening: phase = .listening
        case .finishing: phase = .finishing
        }
        return VoiceInputSnapshot(
            phase: phase,
            isCaptureReady: raw.isCaptureReady,
            rmsLevel: raw.rmsLevel,
            committedText: raw.committedText,
            interimText: raw.interimText
        )
    }
}
#endif
