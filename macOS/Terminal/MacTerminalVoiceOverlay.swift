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
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.16))
                    .frame(width: 28 * interfaceScale, height: 28 * interfaceScale)
                Image(systemName: iconName)
                    .interfaceFont(.subheadline.weight(.semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                Text(statusTitle)
                    .interfaceFont(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                if !previewText.isEmpty {
                    Text(verbatim: previewText)
                        .interfaceFont(.subheadline)
                        .foregroundStyle(Palette.inkPrimary)
                        .lineLimit(2)
                        .truncationMode(.head)
                }
            }
            .frame(maxWidth: 420 * interfaceScale, alignment: .leading)

            Spacer(minLength: Space.xs * interfaceScale)

            if snapshot.isActive {
                Button("voice.input.insert", action: onCommitStop)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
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

    private var iconName: String {
        switch snapshot.phase {
        case .error: return "exclamationmark.triangle.fill"
        case .connecting, .finishing: return "waveform"
        case .listening, .idle: return "mic.fill"
        }
    }

    private var statusColor: Color {
        switch snapshot.phase {
        case .error: return Palette.danger
        case .listening: return Palette.danger
        case .connecting, .finishing: return Palette.accent
        case .idle: return Palette.inkSecondary
        }
    }

    private var statusTitle: LocalizedStringKey {
        switch snapshot.phase {
        case .connecting: return "voice.input.connecting"
        case .listening: return "voice.input.listening"
        case .finishing: return "voice.input.finishing"
        case .error: return "voice.input.toggle"
        case .idle: return "voice.input.toggle"
        }
    }

    private var previewText: String {
        if let err = snapshot.errorMessage, !err.isEmpty {
            return err
        }
        return snapshot.combinedText
    }
}
