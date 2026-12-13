#if os(iOS)
import SwiftUI
import UIKit

/// Focused sheet for pairing with an auto-discovered LAN Mac by entering its
/// 16-character pairing code (no QR camera scan required).
struct NearbyHostPairingSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let endpoint: NearbyHostDiscovery.DiscoveredEndpoint
    var onPaired: (() -> Void)?

    @State private var code = ""
    @State private var isPairing = false
    @State private var errorMessage: String?
    @FocusState private var codeFocused: Bool

    private var canPair: Bool {
        !isPairing && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    hostHeaderCard
                    codeInputSection
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, Space.md)
                            .padding(.vertical, Space.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.dangerFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    }
                    pairButton
                }
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.lg)
            }
            .background(Palette.pageCanvas.ignoresSafeArea())
            .navigationTitle("hosts.nearby.sheet.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("action.cancel") { dismiss() }
                        .disabled(isPairing)
                }
            }
            .onAppear { codeFocused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private var hostHeaderCard: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        return HStack(spacing: Space.md) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Palette.inkPrimary)
                .frame(width: 40, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.pageCanvas)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: endpoint.hostName)
                    .font(.headline)
                    .foregroundStyle(Palette.inkHeading)
                Text(verbatim: endpoint.preferredAddress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Palette.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.md)
        .background(shape.fill(Palette.elevatedCanvas))
    }

    private var codeInputSection: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return VStack(alignment: .leading, spacing: Space.sm) {
            Text("hosts.nearby.code_instruction")
                .font(.subheadline)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Space.sm) {
                TextField("hosts.nearby.code_placeholder", text: $code)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($codeFocused)
                    .disabled(isPairing)
                    .onSubmit { startPairing() }

                if let clip = UIPasteboard.general.string, !clip.isEmpty, code.isEmpty {
                    Button("action.paste") {
                        code = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(Palette.accent)
                }
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, 12)
            .background(shape.fill(Palette.elevatedCanvas))
        }
    }

    private var pairButton: some View {
        Button {
            startPairing()
        } label: {
            Group {
                if isPairing {
                    ProgressView()
                        .tint(Palette.onAccent)
                } else {
                    Text("mac.pairing.pair")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(Palette.onAccent)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(canPair ? Palette.accent : Palette.accent.opacity(0.4))
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canPair)
    }

    private func startPairing() {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isPairing else { return }
        isPairing = true
        errorMessage = nil
        Task {
            defer { isPairing = false }
            do {
                let payload = try endpoint.makePairingPayload(pairingCode: trimmed)
                _ = try await appModel.completePairing(payload, deviceName: UIDeviceName.current)
                dismiss()
                onPaired?()
            } catch is CancellationError {
                dismiss()
                onPaired?()
            } catch {
                errorMessage = ConnectionFailureMessage.text(for: error)
            }
        }
    }
}
#endif
