#if os(iOS)
import Observation
import SwiftUI
import UIKit

/// Coordinates real-time voice dictation across iOS Agent Terminal and Project Shell screens.
@MainActor
@Observable
final class MobileTerminalVoiceCoordinator {
    static let shared = MobileTerminalVoiceCoordinator()

    private(set) var activeKey: String?
    private(set) var snapshot = VoiceInputSnapshot()
    private(set) var isKeyboardVisible = false
    var showUpgradeSheet = false
    @ObservationIgnored private var didEmitCaptureReadyHaptic = false

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isKeyboardVisible = true
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isKeyboardVisible = false
            }
        }
    }

    func showsOverlay(for sessionKey: String?) -> Bool {
        guard let sessionKey, !sessionKey.isEmpty, activeKey == sessionKey else { return false }
        if snapshot.isActive { return true }
        if let err = snapshot.errorMessage, !err.isEmpty { return true }
        return false
    }

    func toggle(stream: RemoteTerminalStream?, isShell: Bool) {
        let registry = VoiceInputPluginRegistry.shared
        guard registry.isEnabled else { return }
        let plugin = registry.plugin

        if let stream, activeKey == stream.sessionKey, snapshot.isActive {
            plugin.stopDictation()
            return
        }

        if snapshot.isActive {
            plugin.cancelDictation()
        }

        guard let stream, stream.phase == .live else { return }
        guard plugin.isEntitled else {
            showUpgradeSheet = true
            return
        }

        let boundKey = stream.sessionKey
        activeKey = boundKey
        didEmitCaptureReadyHaptic = false
        snapshot = VoiceInputSnapshot(phase: .connecting)
        plugin.startDictation(
            contextSummary: nil,
            onChange: { [weak self] snap in
                guard let self, self.activeKey == boundKey else { return }
                let captureReady = snap.isCaptureReady || snap.rmsLevel > 0
                if captureReady && !self.didEmitCaptureReadyHaptic {
                    self.didEmitCaptureReadyHaptic = true
                    HapticFeedback.shared.emit(.committed)
                }
                self.snapshot = snap
                if snap.phase == .idle {
                    self.activeKey = nil
                    self.didEmitCaptureReadyHaptic = false
                }
            },
            onCommit: { [weak self, weak stream] finalText in
                guard let self, self.activeKey == boundKey else { return }
                self.activeKey = nil
                self.didEmitCaptureReadyHaptic = false
                self.snapshot = VoiceInputSnapshot()
                guard !finalText.isEmpty else { return }
                stream?.input.insertDictation(finalText, isShell: isShell)
            }
        )
    }

    func stopIfActive(for sessionKey: String?) {
        guard let sessionKey, activeKey == sessionKey else { return }
        if snapshot.isActive {
            VoiceInputPluginRegistry.shared.plugin.stopDictation()
        } else {
            dismiss(for: sessionKey)
        }
    }

    func cancelIfActive(for sessionKey: String?) {
        guard let sessionKey, activeKey == sessionKey else { return }
        if snapshot.isActive {
            VoiceInputPluginRegistry.shared.plugin.cancelDictation()
        }
        activeKey = nil
        didEmitCaptureReadyHaptic = false
        snapshot = VoiceInputSnapshot()
    }

    private func dismiss(for sessionKey: String) {
        guard activeKey == sessionKey else { return }
        activeKey = nil
        didEmitCaptureReadyHaptic = false
        snapshot = VoiceInputSnapshot()
    }
}

struct MobileTerminalVoiceModifier: ViewModifier {
    let stream: RemoteTerminalStream?
    let isShell: Bool
    let allowsInput: Bool

    @State private var coordinator = MobileTerminalVoiceCoordinator.shared

    private var sessionKey: String? { stream?.sessionKey }
    private var voiceEnabled: Bool { VoiceInputPluginRegistry.shared.isEnabled }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if voiceEnabled && allowsInput {
                    if coordinator.showsOverlay(for: sessionKey) {
                        TerminalVoiceOverlay(
                            snapshot: coordinator.snapshot,
                            onCommitStop: { coordinator.stopIfActive(for: sessionKey) },
                            onCancel: { coordinator.cancelIfActive(for: sessionKey) }
                        )
                    } else if !coordinator.isKeyboardVisible && stream?.phase == .live {
                        HStack {
                            Spacer()
                            Button {
                                coordinator.toggle(stream: stream, isShell: isShell)
                            } label: {
                                Image(systemName: "mic")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 44, height: 44)
                                    .background(.regularMaterial, in: Circle())
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                                    .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
                            }
                            .buttonStyle(PressableButtonStyle())
                            .accessibilityLabel(Text("voice.input.start"))
                            .accessibilityIdentifier("terminal.voice.trigger")
                        }
                        .padding(.trailing, Space.base)
                        .padding(.bottom, Space.sm)
                    }
                }
            }
            .onChange(of: VoiceInputPluginRegistry.shared.terminalToggleRequest) { _, _ in
                guard allowsInput, let key = sessionKey,
                      VoiceInputPluginRegistry.shared.requestedTerminalKey == key else { return }
                coordinator.toggle(stream: stream, isShell: isShell)
            }
            .sheet(isPresented: $coordinator.showUpgradeSheet) {
                AccountPluginRegistry.shared.plugin.makeUpgradeSheet()
            }
            .task(id: voiceEnabled && allowsInput) {
                if voiceEnabled && allowsInput {
                    VoiceInputPluginRegistry.shared.plugin.warmUp()
                }
            }
            .onDisappear {
                coordinator.cancelIfActive(for: sessionKey)
            }
    }
}

extension View {
    func mobileTerminalVoiceOverlay(
        stream: RemoteTerminalStream?,
        isShell: Bool,
        allowsInput: Bool
    ) -> some View {
        modifier(MobileTerminalVoiceModifier(stream: stream, isShell: isShell, allowsInput: allowsInput))
    }
}
#endif
