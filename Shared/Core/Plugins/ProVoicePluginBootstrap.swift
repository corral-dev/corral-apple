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
@MainActor
private final class CorralVoicePluginAdapter: VoiceInputPlugin {
    let id = "com.x0c.corral.voice-pro"
    let name = "voice"
    let version = "0.1.0"
    let isAvailable = true
    private let account = CorralVoiceAccountManager.shared
    private let settings = CorralVoiceSettingsStore.shared
    private lazy var controller = CorralVoiceController(
        settings: settings,
        entitlementProvider: account
    )

    var isUserEnabled: Bool {
        get { settings.isEnabled }
        set { settings.isEnabled = newValue }
    }

    var isEntitled: Bool {
        account.accountState.isEntitled
    }

    var statusSummary: String {
        switch account.accountState {
        case .signedInPro:
            return String(localized: "voice.plugin.status_pro")
        case .signedInFree:
            return String(localized: "voice.plugin.status_upgrade")
        case .signedOut:
            return String(localized: "voice.plugin.status_sign_in")
        }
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

    func makeSettingsSheet() -> AnyView {
        AnyView(
            CorralVoiceSettingsView(
                store: settings,
                account: account
            )
        )
    }

    private static func mapSnapshot(_ raw: CorralVoiceSnapshot) -> VoiceInputSnapshot {
        let phase: VoiceInputPhase = switch raw.phase {
        case .idle: .idle
        case .connecting: .connecting
        case .listening: .listening
        case .finishing: .finishing
        case .error(let msg): .error(msg)
        }
        return VoiceInputSnapshot(
            phase: phase,
            rmsLevel: raw.rmsLevel,
            committedText: raw.committedText,
            interimText: raw.interimText,
            errorMessage: raw.errorMessage
        )
    }
}
#endif
