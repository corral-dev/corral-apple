import SwiftUI

/// 会话列表与活动卡左侧的助手标识：官方图形优先，未知助手才回退系统符号。
struct RuntimeBadge: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let runtimeID: String?
    var size: CGFloat = 36

    private var badgeShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 10 * interfaceScale, style: .continuous)
    }

    var body: some View {
        badgeShape
            .fill(Color(.secondarySystemFill))
            .overlay {
                badgeShape
                    .strokeBorder(
                        Palette.inkPrimary.opacity(colorScheme == .dark ? 0.11 : 0.065),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .interfaceFrame(width: size, height: size)
            .overlay {
                if let name = Palette.runtimeLogoName(runtimeID) {
                    Image(name)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .interfacePadding(size * 0.16)
                } else {
                    Image(systemName: Palette.runtimeSymbol(runtimeID))
                        .interfaceFont(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.runtime(runtimeID))
                }
            }
            .accessibilityHidden(true)
    }
}
