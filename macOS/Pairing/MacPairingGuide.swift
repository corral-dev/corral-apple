import SwiftUI

/// The trust caption and link adapt once for the entire pairing screen.
struct MacPairingGuide: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.openURL) private var openURL

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Space.md * interfaceScale) {
                trustCaption
                Spacer(minLength: Space.sm * interfaceScale)
                installGuideLink
            }
            VStack(alignment: .leading, spacing: Space.xs * interfaceScale) {
                trustCaption
                installGuideLink
            }
        }
    }

    private var trustCaption: some View {
        Text("mac.pairing.trust")
            .interfaceFont(.caption)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var installGuideLink: some View {
        Button {
            openURL(CorralLinks.installGuide)
        } label: {
            HStack(spacing: 3 * interfaceScale) {
                Text("mac.pairing.install_cli")
                Image(systemName: "arrow.up.right")
                    .interfaceFont(.caption2.weight(.semibold))
            }
            .interfaceFont(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isLink)
    }
}
