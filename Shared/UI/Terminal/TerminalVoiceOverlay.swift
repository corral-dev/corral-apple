import SwiftUI

/// Compact floating dictation HUD shown over terminal panes while streaming voice input
/// before injecting finalized UTF-8 text into the live terminal stream.
struct TerminalVoiceOverlay: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let snapshot: VoiceInputSnapshot
    let onCommitStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: Space.sm * interfaceScale) {
            if !previewText.isEmpty {
                Text(verbatim: previewText)
                    .interfaceFont(.subheadline)
                    .foregroundStyle(snapshot.errorMessage == nil ? Palette.inkPrimary : Palette.danger)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: 420 * interfaceScale, alignment: .leading)
            } else if (snapshot.phase == .connecting || snapshot.phase == .listening) && !snapshot.isCaptureReady {
                Text("voice.input.connecting")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            } else if snapshot.isCaptureReady && (snapshot.phase == .connecting || snapshot.phase == .listening) {
                Text("voice.input.listening")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            } else if snapshot.phase == .finishing {
                Text("voice.input.finishing")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            }

            Spacer(minLength: Space.xs * interfaceScale)

            if snapshot.isActive {
                Button(action: onCommitStop) {
                    HStack(spacing: Space.xs * interfaceScale) {
                        if snapshot.isCaptureReady || snapshot.phase == .finishing {
                            VoiceInputMeter(level: snapshot.rmsLevel, barCount: 5, maxBarHeight: 18)
                                .interfaceFont(.subheadline.weight(.semibold))
                        } else {
                            Image(systemName: "mic")
                                .interfaceFont(.subheadline.weight(.semibold))
                        }
                        Text("voice.input.insert")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("terminal.voice.insert")
            }

            Button(role: .cancel, action: onCancel) {
                Image(systemName: "xmark")
                    .interfaceFont(.caption.weight(.semibold))
                    .frame(width: 28 * interfaceScale, height: 28 * interfaceScale)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.inkSecondary)
            #if os(macOS)
            .keyboardShortcut(.escape, modifiers: [])
            .help(Text("action.cancel"))
            #endif
            .accessibilityLabel(Text("action.cancel"))
            .accessibilityIdentifier("terminal.voice.cancel")
        }
        .padding(.horizontal, Space.base * interfaceScale)
        .padding(.vertical, Space.sm * interfaceScale)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Radius.composer * interfaceScale, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.composer * interfaceScale, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 12, y: 4)
        .padding(.horizontal, Space.base * interfaceScale)
        .padding(.bottom, Space.base * interfaceScale)
        .accessibilityIdentifier("terminal.voice.overlay")
    }

    private var previewText: String {
        if let err = snapshot.errorMessage, !err.isEmpty {
            return err
        }
        return snapshot.combinedText
    }
}
