import AppKit
import SwiftUI

/// Surface and geometry tokens for the Corral Mac elevated-card Settings window.
/// Light mode lifts crisp `#FFFFFF` hairline cards over a quiet Pine-tinted stone canvas;
/// dark mode lifts Cool Charcoal graphite cards with subtle top-lit specular rims over obsidian.
enum MacSettingsSurface {
    static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.075, green: 0.086, blue: 0.106) // #13161B Cool Charcoal
            : Color(red: 0.949, green: 0.957, blue: 0.953) // #F2F4F3 Pine Slate paper
    }

    static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.114, green: 0.129, blue: 0.157) // #1D2128 Lifted graphite
            : Color.white
    }

    /// Top-lit specular hairline border giving cards subtle machined depth in both appearances.
    static func cardBorderGradient(for scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.13),
                    Color.white.opacity(0.05),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.black.opacity(0.055),
                    Color.black.opacity(0.095),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    static func divider(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.07)
            : Color.black.opacity(0.06)
    }

    static func subtleWell(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.06)
            : Color.black.opacity(0.038)
    }

    static func subtleWellHover(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.105)
            : Color.black.opacity(0.07)
    }

    static func subtleHairline(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.075)
    }

    static func cardContactShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .clear : Color.black.opacity(0.04)
    }

    static func cardAmbientShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .clear : Color.black.opacity(0.028)
    }

    static func cornerRadius(scale: CGFloat) -> CGFloat {
        12 * scale
    }
}

// MARK: - Refined Action Button Hierarchy (Eliminates Clunky Default Gray Form Buttons)

enum MacSettingsButtonRole {
    case primary
    case subtle
    case ghost
    case destructive
}

struct MacSettingsPillButton: View {
    let title: LocalizedStringKey
    var systemImage: String? = nil
    var trailingSystemImage: String? = nil
    var role: MacSettingsButtonRole = .subtle
    var disabled: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var isHovered = false

    var body: some View {
        let radius = 7.5 * interfaceScale
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Button(action: action) {
            HStack(spacing: 5 * interfaceScale) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .interfaceFont(.caption.weight(.semibold))
                        .foregroundStyle(foregroundColor)
                }
                Text(title)
                    .interfaceFont(.caption.weight(.medium))
                    .foregroundStyle(foregroundColor)
                    .lineLimit(1)
                if let trailingSystemImage {
                    Image(systemName: trailingSystemImage)
                        .interfaceFont(.caption2.weight(.semibold))
                        .foregroundStyle(trailingColor)
                }
            }
            .padding(.horizontal, horizontalPadding * interfaceScale)
            .padding(.vertical, 5.5 * interfaceScale)
            .background(shape.fill(backgroundColor))
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: 0.5)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .fixedSize()
    }

    private var horizontalPadding: CGFloat {
        role == .ghost ? 9 : 11
    }

    private var foregroundColor: Color {
        switch role {
        case .primary:
            return Palette.onAccent
        case .subtle:
            return Palette.inkHeading
        case .ghost:
            return isHovered ? Palette.inkHeading : Palette.inkSecondary
        case .destructive:
            return isHovered ? Palette.danger : Palette.danger.opacity(0.88)
        }
    }

    private var trailingColor: Color {
        switch role {
        case .primary:
            return Palette.onAccent.opacity(0.85)
        case .subtle, .ghost:
            return Palette.inkSecondary
        case .destructive:
            return Palette.danger
        }
    }

    private var backgroundColor: Color {
        switch role {
        case .primary:
            return isHovered ? Palette.accent.opacity(0.90) : Palette.accent
        case .subtle:
            return isHovered
                ? MacSettingsSurface.subtleWellHover(for: colorScheme)
                : MacSettingsSurface.subtleWell(for: colorScheme)
        case .ghost:
            return isHovered ? MacSettingsSurface.subtleWell(for: colorScheme) : .clear
        case .destructive:
            if isHovered {
                return Palette.danger.opacity(colorScheme == .dark ? 0.18 : 0.11)
            }
            return Palette.danger.opacity(colorScheme == .dark ? 0.08 : 0.05)
        }
    }

    private var borderColor: Color {
        switch role {
        case .primary:
            return Color.white.opacity(colorScheme == .dark ? 0.20 : 0.16)
        case .subtle:
            return MacSettingsSurface.subtleHairline(for: colorScheme)
        case .ghost:
            return isHovered ? MacSettingsSurface.subtleHairline(for: colorScheme).opacity(0.6) : .clear
        case .destructive:
            return Palette.danger.opacity(isHovered ? 0.30 : 0.16)
        }
    }
}

/// Tactile hover-illuminated icon button for row trailing accessories (settings gear, trash, refresh).
struct MacSettingsIconButton: View {
    let systemImage: String
    var helpKey: LocalizedStringKey
    var tint: Color? = nil
    var hoverTint: Color? = nil
    var disabled: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var isHovered = false

    var body: some View {
        let size = 26 * interfaceScale
        let shape = RoundedRectangle(cornerRadius: 6.5 * interfaceScale, style: .continuous)

        Button(action: action) {
            Image(systemName: systemImage)
                .interfaceFont(.callout.weight(.regular))
                .foregroundStyle(isHovered ? (hoverTint ?? Palette.inkHeading) : (tint ?? Palette.inkSecondary))
                .frame(width: size, height: size)
                .background(shape.fill(isHovered ? MacSettingsSurface.subtleWell(for: colorScheme) : .clear))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(Text(helpKey))
        .accessibilityLabel(Text(helpKey))
    }
}

// MARK: - Page Header & Card Primitives

/// Top-of-pane title aligned to the card column's leading edge, with an optional
/// trailing primary action (e.g. "+ Add Runtime" or "+ Pair Machine").
struct MacSettingsPageHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.interfaceScale) private var interfaceScale

    init(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12 * interfaceScale) {
            VStack(alignment: .leading, spacing: 3 * interfaceScale) {
                Text(title)
                    .interfaceFont(.title2.weight(.semibold))
                    .foregroundStyle(Palette.inkHeading)
                if let subtitle {
                    Text(subtitle)
                        .interfaceFont(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8 * interfaceScale)
            trailing()
        }
        .padding(.horizontal, 2 * interfaceScale)
        .padding(.top, 0)
        .padding(.bottom, 2 * interfaceScale)
    }
}

extension MacSettingsPageHeader where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = { EmptyView() }
    }
}

/// Elevated hairline card with top-lit specular rim, soft dual-layer shadow in Light mode,
/// and optional quiet header & footer.
struct MacSettingsCard<Header: View, Content: View, Footer: View>: View {
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale

    init(
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.header = header
        self.content = content
        self.footer = footer
    }

    var body: some View {
        let radius = MacSettingsSurface.cornerRadius(scale: interfaceScale)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            header()
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape
                    .fill(MacSettingsSurface.cardFill(for: colorScheme))
                    .shadow(
                        color: MacSettingsSurface.cardContactShadow(for: colorScheme),
                        radius: 1,
                        x: 0,
                        y: 0.5
                    )
                    .shadow(
                        color: MacSettingsSurface.cardAmbientShadow(for: colorScheme),
                        radius: 6,
                        x: 0,
                        y: 2
                    )
            )
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(MacSettingsSurface.cardBorderGradient(for: colorScheme), lineWidth: 0.5)
            )

            footer()
        }
    }
}

extension MacSettingsCard where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content) {
        self.header = { EmptyView() }
        self.content = content
        self.footer = { EmptyView() }
    }
}

extension MacSettingsCard where Header == MacSettingsSectionTitle, Footer == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.header = { MacSettingsSectionTitle(title) }
        self.content = content
        self.footer = { EmptyView() }
    }
}

extension MacSettingsCard where Header == MacSettingsSectionTitle {
    init(
        _ title: LocalizedStringKey,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.header = { MacSettingsSectionTitle(title) }
        self.content = content
        self.footer = footer
    }
}

extension MacSettingsCard where Footer == EmptyView {
    init(
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.header = header
        self.content = content
        self.footer = { EmptyView() }
    }
}

struct MacSettingsSectionTitle: View {
    let title: LocalizedStringKey
    @Environment(\.interfaceScale) private var interfaceScale

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .interfaceFont(.caption.weight(.semibold))
            .foregroundStyle(Palette.inkSecondary)
            .padding(.leading, 4 * interfaceScale)
            .padding(.bottom, 7 * interfaceScale)
    }
}

struct MacSettingsSectionFooter: View {
    let text: Text
    @Environment(\.interfaceScale) private var interfaceScale

    init(_ key: LocalizedStringKey) {
        self.text = Text(key)
    }

    init(verbatim: String) {
        self.text = Text(verbatim: verbatim)
    }

    var body: some View {
        text
            .interfaceFont(.caption)
            .foregroundStyle(Palette.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4 * interfaceScale)
            .padding(.top, 7 * interfaceScale)
    }
}

/// Crisp `0.5pt` hairline inset to match card row padding.
struct MacSettingsDivider: View {
    var inset: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        Rectangle()
            .fill(MacSettingsSurface.divider(for: colorScheme))
            .frame(height: 0.5)
            .padding(.horizontal, inset * interfaceScale)
            .accessibilityHidden(true)
    }
}

/// Standard two-column settings row (`Leading label [+ optional subtitle]` | `Trailing control`).
struct MacSettingsRow<LabelContent: View, Trailing: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder var label: () -> LabelContent
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        HStack(alignment: alignment, spacing: 14 * interfaceScale) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 16 * interfaceScale)
        .padding(.vertical, 9 * interfaceScale)
        .frame(minHeight: 40 * interfaceScale)
    }
}

/// Simple text-title (+ optional caption subtitle) label for standard rows.
struct MacSettingsRowLabel: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5 * interfaceScale) {
            Text(title)
                .interfaceFont(.body.weight(.medium))
                .foregroundStyle(Palette.inkHeading)
            if let subtitle {
                Text(subtitle)
                    .interfaceFont(.caption)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Standard native switch toggle row inside a `MacSettingsCard`.
struct MacSettingsToggleRow: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        MacSettingsRow(alignment: .center) {
            MacSettingsRowLabel(title: title, subtitle: subtitle)
                .opacity(disabled ? 0.55 : 1)
        } trailing: {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
                .accessibilityLabel(Text(title))
        }
    }
}

/// Unified continuous-corner semantic icon tile with subtle top sheen and inner rim.
struct MacSettingsIconWell: View {
    let symbol: String
    let tint: Color
    let fill: Color
    var size: CGFloat = 36
    var cornerRadius: CGFloat = 9.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius * interfaceScale, style: .continuous)
        ZStack {
            shape.fill(fill)
            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.10 : 0.32),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.22 : 0.14), lineWidth: 0.5)
            Image(systemName: symbol)
                .interfaceFont(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size * interfaceScale, height: size * interfaceScale)
        .accessibilityHidden(true)
    }
}

/// Compact pill status indicator (`● Connected`, `✓ Active`, etc.).
struct MacSettingsStatusPill: View {
    let title: LocalizedStringKey
    let foreground: Color
    let background: Color
    var dotColor: Color? = nil
    var symbol: String? = nil

    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 5.5 * interfaceScale) {
            if let dotColor {
                ZStack {
                    Circle()
                        .fill(dotColor.opacity(0.28))
                        .frame(width: 10 * interfaceScale, height: 10 * interfaceScale)
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5.5 * interfaceScale, height: 5.5 * interfaceScale)
                }
            } else if let symbol {
                Image(systemName: symbol)
                    .interfaceFont(.caption2.weight(.semibold))
            }
            Text(title)
                .interfaceFont(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 9 * interfaceScale)
        .padding(.vertical, 4 * interfaceScale)
        .background(Capsule().fill(background))
        .overlay(Capsule().strokeBorder(foreground.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
    }
}

// MARK: - Visual Appearance Theme Preview Cards (General Pane)

struct MacAppearancePreviewStrip: View {
    @Binding var selection: AppAppearance
    @Environment(\.interfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 9 * interfaceScale) {
            Text("settings.appearance")
                .interfaceFont(.body.weight(.medium))
                .foregroundStyle(Palette.inkHeading)

            HStack(spacing: 12 * interfaceScale) {
                ForEach(AppAppearance.allCases) { appearance in
                    MacAppearanceTile(
                        appearance: appearance,
                        isSelected: selection == appearance,
                        action: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                selection = appearance
                            }
                        }
                    )
                }
            }
        }
        .padding(.horizontal, 16 * interfaceScale)
        .padding(.vertical, 12 * interfaceScale)
    }
}

private struct MacAppearanceTile: View {
    let appearance: AppAppearance
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var isHovered = false

    var body: some View {
        let innerRadius = 8.5 * interfaceScale
        let outerRadius = 11 * interfaceScale

        Button(action: action) {
            VStack(spacing: 7 * interfaceScale) {
                ZStack(alignment: .bottomTrailing) {
                    thumbnail
                        .clipShape(RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark
                                        ? Color.white.opacity(0.12)
                                        : Color.black.opacity(0.10),
                                    lineWidth: 0.5
                                )
                        )
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                            radius: 3,
                            x: 0,
                            y: 1.5
                        )

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .interfaceFont(.caption.weight(.bold))
                            .foregroundStyle(Palette.onAccent, Palette.accent)
                            .padding(5 * interfaceScale)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? Palette.accent
                                : (isHovered ? Color.primary.opacity(0.18) : .clear),
                            lineWidth: isSelected ? 2 : 1
                        )
                )
                .frame(height: 68 * interfaceScale)

                Text(appearance.title)
                    .interfaceFont(.caption.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Palette.inkHeading : Palette.inkSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(Text(appearance.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var thumbnail: some View {
        switch appearance {
        case .light:
            miniWindowCanvas(isDark: false)
        case .dark:
            miniWindowCanvas(isDark: true)
        case .system:
            GeometryReader { proxy in
                let half = proxy.size.width / 2
                ZStack(alignment: .leading) {
                    miniWindowCanvas(isDark: true)
                    miniWindowCanvas(isDark: false)
                        .frame(width: proxy.size.width)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: half)
                        }
                    Rectangle()
                        .fill(Color.primary.opacity(0.16))
                        .frame(width: 0.5)
                        .offset(x: half)
                }
            }
        }
    }

    private func miniWindowCanvas(isDark: Bool) -> some View {
        let sidebarBg = isDark
            ? Color(red: 0.122, green: 0.137, blue: 0.169)
            : Color(red: 0.922, green: 0.937, blue: 0.929)
        let detailBg = isDark
            ? Color(red: 0.075, green: 0.086, blue: 0.106)
            : Color(red: 0.992, green: 0.992, blue: 0.988)
        let linePrimary = isDark
            ? Color.white.opacity(0.28)
            : Color.black.opacity(0.18)
        let lineMuted = isDark
            ? Color.white.opacity(0.12)
            : Color.black.opacity(0.085)
        let accentBar = isDark
            ? Color(red: 0.353, green: 0.820, blue: 0.604) // #5AD19A
            : Color(red: 0.180, green: 0.490, blue: 0.357) // #2E7D5B
        let bubbleFill = isDark
            ? Color(red: 0.082, green: 0.290, blue: 0.227) // #154A3A
            : Color(red: 0.820, green: 0.910, blue: 0.847) // #D1E8D8
        let composerFill = isDark
            ? Color(red: 0.125, green: 0.141, blue: 0.173)
            : Color.white

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5.5) {
                HStack(spacing: 3) {
                    Circle().fill(Color(hex: 0xFF5F57).opacity(0.75)).frame(width: 4, height: 4)
                    Circle().fill(Color(hex: 0xFEBC2E).opacity(0.75)).frame(width: 4, height: 4)
                    Circle().fill(Color(hex: 0x28C840).opacity(0.75)).frame(width: 4, height: 4)
                }
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(accentBar.opacity(0.88))
                    .frame(height: 6)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(lineMuted)
                    .frame(width: 24, height: 4)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(lineMuted)
                    .frame(width: 18, height: 4)
                Spacer(minLength: 0)
            }
            .padding(7.5)
            .frame(width: 46)
            .background(sidebarBg)

            Rectangle()
                .fill(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
                .frame(width: 0.5)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(bubbleFill)
                        .frame(width: 46, height: 11)
                }
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(linePrimary)
                    .frame(width: 62, height: 4.5)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(lineMuted)
                    .frame(width: 46, height: 4.5)
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(composerFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .strokeBorder(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07), lineWidth: 0.5)
                    )
                    .frame(height: 12)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(detailBg)
        }
    }
}

// MARK: - Subtle Sidebar Brand & Version Anchor

struct MacSettingsSidebarFooter: View {
    #if CORRAL_DIRECT_DOWNLOAD
    @State private var updater = MacUpdater.shared
    #endif
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme

    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private static let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    private var versionLabel: String {
        if Self.appBuild.isEmpty {
            return "v\(Self.appVersion)"
        }
        return "v\(Self.appVersion) (\(Self.appBuild))"
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(MacSettingsSurface.divider(for: colorScheme))
                .frame(height: 0.5)
                .padding(.horizontal, 12 * interfaceScale)
                .accessibilityHidden(true)

            HStack(spacing: 9 * interfaceScale) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 24 * interfaceScale, height: 24 * interfaceScale)
                    .shadow(color: Color.black.opacity(0.10), radius: 1.5, x: 0, y: 0.5)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Corral")
                        .interfaceFont(.caption.weight(.semibold))
                        .foregroundStyle(Palette.inkHeading)
                    Text(verbatim: versionLabel)
                        .interfaceFont(.caption2.monospacedDigit())
                        .foregroundStyle(Palette.inkTertiary)
                }
                .accessibilityElement(children: .combine)

                Spacer(minLength: 4)

                #if CORRAL_DIRECT_DOWNLOAD
                MacSettingsIconButton(
                    systemImage: "arrow.triangle.2.circlepath",
                    helpKey: "mac.updates.check",
                    disabled: !updater.canCheckForUpdates
                ) {
                    updater.checkForUpdates()
                }
                #endif
            }
            .padding(.horizontal, 12 * interfaceScale)
            .padding(.vertical, 10 * interfaceScale)
        }
    }
}
