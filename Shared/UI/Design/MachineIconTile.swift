import SwiftUI

/// Paired-machine mark in the app-icon hat colors: pine tile, warm-yellow glyph.
struct MachineIconTile: View {
    @Environment(\.interfaceScale) private var interfaceScale
    var size: CGFloat = 44

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27 * interfaceScale, style: .continuous)
        return shape
            .fill(Palette.brandPine.gradient)
            .overlay {
                shape
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .interfaceFrame(width: size, height: size)
            .overlay {
                Image(systemName: "desktopcomputer")
                    .interfaceFont(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(Palette.brandYellow)
            }
            .accessibilityHidden(true)
    }
}
