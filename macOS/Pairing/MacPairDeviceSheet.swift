import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Server-mode QR code sheet on macOS: runs `corral remote pair --json` on
/// this Mac and renders a razor-sharp scannable QR code + 16-char pairing code
/// so iPhone / iPad can pair via camera scan or PocketDesktop-style LAN discovery.
struct MacPairDeviceSheet: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = false
    @State private var session: MacHostCommand.PairingSessionInfo?
    @State private var qrImage: NSImage?
    @State private var errorMessage: String?
    @State private var remainingSeconds = 0
    @State private var copiedCode = false
    @State private var copiedLink = false
    @State private var generationTask: Task<Void, Never>?
    @State private var countdownTask: Task<Void, Never>?
    @State private var copyResetTask: Task<Void, Never>?

    private static let defaultTTLSeconds = 300

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg * interfaceScale) {
            headerRow
            contentCard
        }
        .interfacePadding(Space.xl)
        .frame(width: 400 * interfaceScale)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { generatePairingSession() }
        .onDisappear {
            generationTask?.cancel()
            countdownTask?.cancel()
            copyResetTask?.cancel()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: Space.md * interfaceScale) {
            ZStack {
                RoundedRectangle(cornerRadius: 10 * interfaceScale, style: .continuous)
                    .fill(Palette.accent.opacity(colorScheme == .dark ? 0.22 : 0.12))
                    .frame(width: 38 * interfaceScale, height: 38 * interfaceScale)
                Image(systemName: "qrcode")
                    .font(.system(size: 18 * interfaceScale, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                Text("mac.pair_device.title")
                    .interfaceFont(.title3.weight(.semibold))
                Text("mac.pair_device.subtitle")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.sm * interfaceScale)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .interfaceFont(.title3)
                    .foregroundStyle(Color.secondary)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(Text("action.cancel"))
        }
    }

    private var contentCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 18 * interfaceScale, style: .continuous)
        return VStack(spacing: Space.md * interfaceScale) {
            if isLoading && session == nil {
                VStack(spacing: Space.md * interfaceScale) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("mac.pair_device.generating")
                        .interfaceFont(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 240 * interfaceScale)
            } else if let errorMessage {
                VStack(spacing: Space.md * interfaceScale) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28 * interfaceScale))
                        .foregroundStyle(.secondary)
                    Text(verbatim: errorMessage)
                        .interfaceFont(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("connection.recovery.action.try_again") {
                        generatePairingSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 200 * interfaceScale)
                .interfacePadding(Space.md)
            } else if let session {
                if let qrImage {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14 * interfaceScale, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 8, y: 2)
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(14 * interfaceScale)
                            .opacity(remainingSeconds == 0 ? 0.25 : 1)
                        if remainingSeconds == 0 {
                            Button {
                                generatePairingSession()
                            } label: {
                                Label("mac.pair_device.refresh", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                        }
                    }
                    .frame(width: 216 * interfaceScale, height: 216 * interfaceScale)
                }

                VStack(spacing: Space.xs * interfaceScale) {
                    Text("mac.pair_device.code_label")
                        .interfaceFont(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: Space.sm * interfaceScale) {
                        Text(verbatim: formattedCode(session.code))
                            .font(.system(.title3, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                        Button {
                            copyText(session.code, isCode: true)
                        } label: {
                            Image(systemName: copiedCode ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(copiedCode ? Palette.accent : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(Text("action.copy"))
                    }
                    .padding(.horizontal, Space.md * interfaceScale)
                    .padding(.vertical, 6 * interfaceScale)
                    .background(
                        RoundedRectangle(cornerRadius: 10 * interfaceScale, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                    )
                }

                HStack(spacing: Space.sm * interfaceScale) {
                    if remainingSeconds > 0 {
                        Text(String(format: String(localized: "mac.pair_device.expires_in"), formattedCountdown))
                            .interfaceFont(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("mac.pair_device.expired")
                            .interfaceFont(.caption.weight(.medium))
                            .foregroundStyle(Palette.attentionUnread)
                    }
                    Spacer()
                    Button {
                        copyText(session.url, isCode: false)
                    } label: {
                        Label(
                            copiedLink ? "action.copied" : "mac.pair_device.copy_link",
                            systemImage: copiedLink ? "checkmark" : "link"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        generatePairingSession()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isLoading)
                    .help(Text("mac.pair_device.refresh"))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .interfacePadding(Space.lg)
        .background(
            Color(nsColor: colorScheme == .dark ? .controlBackgroundColor : .white),
            in: cardShape
        )
        .overlay(
            cardShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                lineWidth: 0.75
            )
        )
    }

    private var formattedCountdown: String {
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func formattedCode(_ code: String) -> String {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 16 else { return cleaned }
        var chunks: [String] = []
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 4, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
            chunks.append(String(cleaned[idx..<next]))
            idx = next
        }
        return chunks.joined(separator: " ")
    }

    private func generatePairingSession() {
        generationTask?.cancel()
        countdownTask?.cancel()
        isLoading = true
        errorMessage = nil

        generationTask = Task {
            defer { isLoading = false }
            guard !MacHostCommand.isSandboxed else {
                errorMessage = String(localized: "mac.pair_device.sandboxed")
                return
            }
            guard let corral = await MacHostCommand.locateCorral() else {
                errorMessage = String(localized: "mac.pairing.corral_missing_after_install")
                return
            }
            do {
                let info = try await MacHostCommand.pairingSession(
                    corral: corral,
                    mode: "full",
                    ttlSecs: Self.defaultTTLSeconds
                )
                guard !Task.isCancelled else { return }
                session = info
                qrImage = Self.makeQRImage(from: info.url)
                startCountdown(seconds: info.ttlSecs)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startCountdown(seconds: Int) {
        countdownTask?.cancel()
        remainingSeconds = max(0, seconds)
        countdownTask = Task {
            while !Task.isCancelled && remainingSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if remainingSeconds > 0 {
                    remainingSeconds -= 1
                }
            }
        }
    }

    private func copyText(_ text: String, isCode: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if isCode {
            copiedCode = true
        } else {
            copiedLink = true
        }
        copyResetTask?.cancel()
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            copiedCode = false
            copiedLink = false
        }
    }

    private nonisolated static func makeQRImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let transform = CGAffineTransform(scaleX: 10, y: 10)
        let scaled = outputImage.transformed(by: transform)
        let rep = NSCIImageRep(ciImage: scaled)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
