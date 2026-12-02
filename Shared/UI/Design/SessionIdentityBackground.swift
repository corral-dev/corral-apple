import SwiftUI

/// Viewport-anchored decoration. Always mount behind content, not as an overlay;
/// native text, selection and opaque message/ANSI surfaces keep their own ink.
struct SessionIdentityBackground: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String

    /// Owner request 2026-11-16: the balanced 0.10 (light) / 0.14 (dark) mark was
    /// too faint to recognize at a glance. A bright emoji fades into a white pane
    /// faster than into a dark one, so the light value is higher for the same
    /// seen weight. Increased contrast keeps the decoration below content ink at
    /// roughly half weight instead of removing it.
    private var markOpacity: Double {
        if contrast == .increased { return colorScheme == .dark ? 0.12 : 0.16 }
        return colorScheme == .dark ? 0.22 : 0.30
    }

    var body: some View {
        if let icon = SessionPresentation.titleIcon(in: title) {
            let maxSide = 240 * interfaceScale
            let inset = Space.base * interfaceScale
            GeometryReader { geometry in
                let rawSide = max(0, min(maxSide,
                                         (geometry.size.width - 2 * inset) * 0.40,
                                         (geometry.size.height - 2 * inset) * 0.40))
                // Quantize below the cap so live split drags never re-rasterize
                // a ~200pt Apple Color Emoji bitmap on every fractional point.
                let side = rawSide >= maxSide ? maxSide : (rawSide / 8).rounded(.down) * 8
                if side > 0 {
                    Text(verbatim: icon)
                        .font(.system(size: max(1, side * 0.82)))
                        .lineLimit(1)
                        .frame(width: side, height: side)
                        .opacity(markOpacity)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(inset)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
