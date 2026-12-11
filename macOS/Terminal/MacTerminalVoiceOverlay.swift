import SwiftUI

/// Compact floating dictation HUD shown over macOS terminal panes while
/// streaming voice input via `⌘⇧M`, before injecting finalized UTF-8 text.
struct MacTerminalVoiceOverlay: View {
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
            }

            Spacer(minLength: Space.xs * interfaceScale)

            if snapshot.isActive {
                Button(action: onCommitStop) {
                    HStack(spacing: Space.xs * interfaceScale) {
                        VoiceInputMeter(level: snapshot.rmsLevel)
                            .interfaceFont(.subheadline.weight(.semibold))
                        Text("voice.input.insert")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(snapshot.phase == .finishing)
            }

            Button(role: .cancel, action: onCancel) {
                Image(systemName: "xmark")
                    .interfaceFont(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.inkSecondary)
            .keyboardShortcut(.escape, modifiers: [])
            .help(Text("action.cancel"))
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
    }

    private var previewText: String {
        if let err = snapshot.errorMessage, !err.isEmpty {
            return err
        }
        return snapshot.combinedText
    }
}
