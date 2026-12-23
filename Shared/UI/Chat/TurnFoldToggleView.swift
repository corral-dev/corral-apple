import SwiftUI

/// Centered editorial hairline disclosure divider folding non-final assistant
/// messages and tool activities above a turn's final reply.
struct TurnFoldToggleView: View, Equatable {
    let summary: TurnFoldSummary
    let isExpanded: Bool
    var onToggle: () -> Void
    var interfaceScale: CGFloat = 1
    var sessionTextScale: CGFloat = SessionTextSize.default.scale
    var colorScheme: ColorScheme = .light

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @State private var isHovering = false
    #endif

    static func == (lhs: TurnFoldToggleView, rhs: TurnFoldToggleView) -> Bool {
        lhs.summary == rhs.summary
            && lhs.isExpanded == rhs.isExpanded
            && lhs.interfaceScale == rhs.interfaceScale
            && lhs.sessionTextScale == rhs.sessionTextScale
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: TurnFoldDividerMetrics.ruleGap * interfaceScale) {
                hairline
                HStack(spacing: TurnFoldDividerMetrics.chevronSpacing * interfaceScale) {
                    Text(verbatim: formattedLabel)
                        .turnFoldLabelFont(interfaceScale: interfaceScale)
                        .foregroundStyle(labelForeground)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.right")
                        .interfaceFont(.system(size: TurnFoldDividerMetrics.chevronSize, weight: .semibold))
                        .foregroundStyle(chevronForeground)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isExpanded)
                }
                .interfacePadding(.horizontal, TurnFoldDividerMetrics.chipHorizontalPadding)
                .interfacePadding(.vertical, TurnFoldDividerMetrics.chipVerticalPadding)
                .background {
                    #if os(macOS)
                    Capsule(style: .continuous)
                        .fill(Palette.inkPrimary.opacity(isHovering ? 0.06 : 0))
                        .animation(reduceMotion ? nil : MacMotion.state, value: isHovering)
                    #endif
                }
                hairline
            }
            .frame(maxWidth: .infinity)
            .interfaceFrame(minHeight: TurnFoldDividerMetrics.rowMinHeight)
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.borderless)
        .tint(Palette.inkPrimary)
        .allowsWindowActivationEvents()
        .onHover { isHovering = $0 }
        #else
        .buttonStyle(PressableButtonStyle())
        #endif
        .accessibilityLabel(Text(verbatim: formattedLabel))
        .accessibilityValue(Text(isExpanded ? "chat.turn_fold.state.expanded" : "chat.turn_fold.state.collapsed"))
        .accessibilityHint(Text(isExpanded ? "chat.turn_fold.collapse_hint" : "chat.turn_fold.expand_hint"))
        .accessibilityIdentifier("chat.turn_fold.toggle.\(summary.turnKey)")
    }

    private var hairline: some View {
        Rectangle()
            .fill(Palette.inkTertiary.opacity(colorScheme == .dark ? 0.28 : 0.24))
            .frame(maxWidth: .infinity)
            .frame(height: max(0.5, 1 / max(displayScale, 1)))
    }

    private var labelForeground: Color {
        #if os(macOS)
        isHovering ? Palette.inkPrimary : Palette.inkSecondary
        #else
        Palette.inkSecondary
        #endif
    }

    private var chevronForeground: Color {
        #if os(macOS)
        isHovering ? Palette.inkSecondary : Palette.inkTertiary
        #else
        Palette.inkTertiary
        #endif
    }

    private var formattedLabel: String {
        if let dur = summary.durationSeconds, dur.isFinite, dur >= 0 {
            let formatted = TurnFoldSummary.formatDuration(dur)
            return String(format: String(localized: "chat.turn_fold.worked_for %@"), formatted)
        }
        return String(localized: "chat.turn_fold.steps")
    }
}

/// Centered editorial hairline collapse divider rendered after expanded
/// intermediate steps directly above a turn's final reply.
struct TurnFoldCollapseButtonView: View, Equatable {
    var turnKey: String = ""
    var onCollapse: () -> Void
    var interfaceScale: CGFloat = 1
    var sessionTextScale: CGFloat = SessionTextSize.default.scale
    var colorScheme: ColorScheme = .light

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @State private var isHovering = false
    #endif

    static func == (lhs: TurnFoldCollapseButtonView, rhs: TurnFoldCollapseButtonView) -> Bool {
        lhs.turnKey == rhs.turnKey
            && lhs.interfaceScale == rhs.interfaceScale
            && lhs.sessionTextScale == rhs.sessionTextScale
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        Button(action: onCollapse) {
            HStack(spacing: TurnFoldDividerMetrics.ruleGap * interfaceScale) {
                hairline
                HStack(spacing: TurnFoldDividerMetrics.chevronSpacing * interfaceScale) {
                    Text("chat.turn_fold.collapse")
                        .turnFoldLabelFont(interfaceScale: interfaceScale)
                        .foregroundStyle(labelForeground)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.up")
                        .interfaceFont(.system(size: TurnFoldDividerMetrics.chevronSize, weight: .semibold))
                        .foregroundStyle(chevronForeground)
                }
                .interfacePadding(.horizontal, TurnFoldDividerMetrics.chipHorizontalPadding)
                .interfacePadding(.vertical, TurnFoldDividerMetrics.chipVerticalPadding)
                .background {
                    #if os(macOS)
                    Capsule(style: .continuous)
                        .fill(Palette.inkPrimary.opacity(isHovering ? 0.06 : 0))
                        .animation(reduceMotion ? nil : MacMotion.state, value: isHovering)
                    #endif
                }
                hairline
            }
            .frame(maxWidth: .infinity)
            .interfaceFrame(minHeight: TurnFoldDividerMetrics.rowMinHeight)
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.borderless)
        .tint(Palette.inkPrimary)
        .allowsWindowActivationEvents()
        .onHover { isHovering = $0 }
        #else
        .buttonStyle(PressableButtonStyle())
        #endif
        .accessibilityLabel(Text("chat.turn_fold.collapse"))
        .accessibilityHint(Text("chat.turn_fold.collapse_hint"))
        .accessibilityIdentifier("chat.turn_fold.collapse.\(turnKey)")
    }

    private var hairline: some View {
        Rectangle()
            .fill(Palette.inkTertiary.opacity(colorScheme == .dark ? 0.28 : 0.24))
            .frame(maxWidth: .infinity)
            .frame(height: max(0.5, 1 / max(displayScale, 1)))
    }

    private var labelForeground: Color {
        #if os(macOS)
        isHovering ? Palette.inkPrimary : Palette.inkSecondary
        #else
        Palette.inkSecondary
        #endif
    }

    private var chevronForeground: Color {
        #if os(macOS)
        isHovering ? Palette.inkSecondary : Palette.inkTertiary
        #else
        Palette.inkTertiary
        #endif
    }
}

private enum TurnFoldDividerMetrics {
    #if os(macOS)
    static let ruleGap: CGFloat = 10
    static let chevronSpacing: CGFloat = 5
    static let chevronSize: CGFloat = 9
    static let chipHorizontalPadding: CGFloat = 8
    static let chipVerticalPadding: CGFloat = 3
    static let rowMinHeight: CGFloat = 24
    #else
    static let ruleGap: CGFloat = 10
    static let chevronSpacing: CGFloat = 5
    static let chevronSize: CGFloat = 10
    static let chipHorizontalPadding: CGFloat = 10
    static let chipVerticalPadding: CGFloat = 4
    static let rowMinHeight: CGFloat = 32
    #endif
}

private extension View {
    @ViewBuilder
    func turnFoldLabelFont(interfaceScale: CGFloat) -> some View {
        #if os(macOS)
        font(.system(size: 11.5 * interfaceScale, weight: .medium))
        #else
        interfaceFont(.footnote.weight(.medium))
        #endif
    }
}
