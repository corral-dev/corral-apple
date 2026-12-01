#if DEBUG
import SwiftUI

/// Deterministic non-user image for same-app preview inspection without pointer input.
enum DraftImageInspection {
    static func attachment() -> DraftImageAttachment? {
        makeAttachment(
            background: CGColor(red: 0.15, green: 0.45, blue: 0.3, alpha: 1),
            accent: CGColor(red: 0.95, green: 0.8, blue: 0.35, alpha: 1),
            shape: .circle
        )
    }

    static func attachments() -> [DraftImageAttachment] {
        [
            makeAttachment(
                background: CGColor(red: 0.15, green: 0.45, blue: 0.3, alpha: 1),
                accent: CGColor(red: 0.95, green: 0.8, blue: 0.35, alpha: 1),
                shape: .circle
            ),
            makeAttachment(
                background: CGColor(red: 0.14, green: 0.24, blue: 0.42, alpha: 1),
                accent: CGColor(red: 0.94, green: 0.45, blue: 0.36, alpha: 1),
                shape: .roundedRect
            ),
            makeAttachment(
                background: CGColor(red: 0.30, green: 0.18, blue: 0.36, alpha: 1),
                accent: CGColor(red: 0.45, green: 0.86, blue: 0.68, alpha: 1),
                shape: .diamond
            ),
        ].compactMap { $0 }
    }

    private enum AccentShape {
        case circle
        case roundedRect
        case diamond
    }

    private static func makeAttachment(
        background: CGColor,
        accent: CGColor,
        shape: AccentShape
    ) -> DraftImageAttachment? {
        guard let context = CGContext(
            data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        context.setFillColor(accent)
        switch shape {
        case .circle:
            context.fillEllipse(in: CGRect(x: 200, y: 120, width: 240, height: 240))
        case .roundedRect:
            let path = CGPath(
                roundedRect: CGRect(x: 180, y: 120, width: 280, height: 240),
                cornerWidth: 36,
                cornerHeight: 36,
                transform: nil
            )
            context.addPath(path)
            context.fillPath()
        case .diamond:
            context.move(to: CGPoint(x: 320, y: 90))
            context.addLine(to: CGPoint(x: 470, y: 240))
            context.addLine(to: CGPoint(x: 320, y: 390))
            context.addLine(to: CGPoint(x: 170, y: 240))
            context.closePath()
            context.fillPath()
        }
        guard let bitmap = context.makeImage() else { return nil }
        let image = PlatformImage(corralCGImage: bitmap)
        guard let data = image.corralJPEGData(quality: 0.75) else { return nil }
        return DraftImageAttachment(id: UUID(), base64: data.base64EncodedString(), preview: image)
    }
}

extension View {
    func draftImageInspection() -> some View {
        modifier(DraftImageInspectionModifier())
    }
}

private struct DraftImageInspectionModifier: ViewModifier {
    @State private var presented = ProcessInfo.processInfo.arguments.contains("-CorralInspectDraftImage")
    @State private var draft = ""
    @State private var attachments: [DraftImageAttachment] = []

    func body(content: Content) -> some View {
        content.sheet(isPresented: $presented) {
            NavigationStack {
                VStack {
                    Spacer()
                    ComposerBar(
                        text: $draft,
                        attachments: $attachments,
                        fileAttachments: .constant([]),
                        onSend: { _, _, _ in }
                    )
                }
                .navigationTitle("Attachment preview inspection")
                .toolbar {
                    ToolbarItem(placement: .corralTrailing) {
                        Button("action.done") { presented = false }
                    }
                }
            }
        }
    }
}
#endif
