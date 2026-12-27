import SwiftUI

/// Where the currently focused workspace session sits relative to the
/// unobstructed viewport of `MacSidebar`'s `List(.sidebar)`.
enum MacSidebarFocusedVisibility: Equatable {
    /// Currently visible inside the sidebar viewport (or no active session).
    case visible
    /// Scrolled past the top edge (or behind the top sticky section dock).
    case above
    /// Scrolled past the bottom edge (or behind the bottom sticky section dock).
    case below
    /// Exists on the host, but is currently hidden by an active search/filter,
    /// a collapsed section, or a Smart Group preview cap.
    case hidden
}

/// Floating directional Liquid Glass capsule that appears at the top or bottom
/// edge of `MacSidebar` only when the active session leaves the visible area.
struct MacSidebarLocatePill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let session: SessionSummary
    let visibility: MacSidebarFocusedVisibility
    let interfaceScale: CGFloat
    let action: () -> Void

    @State private var isHovered = false

    private var directionIcon: Image {
        switch visibility {
        case .above: Image(systemName: "arrow.up")
        case .below: Image(systemName: "arrow.down")
        case .hidden, .visible: Image(systemName: "scope")
        }
    }

    private var helpKey: LocalizedStringKey {
        visibility == .hidden
            ? "mac.sidebar.locate_current.filtered"
            : "mac.sidebar.locate_current"
    }

    private var iconOffsetY: CGFloat {
        guard isHovered, !reduceMotion else { return 0 }
        switch visibility {
        case .above: return -1.5 * interfaceScale
        case .below: return 1.5 * interfaceScale
        case .hidden, .visible: return 0
        }
    }

    private var iconScale: CGFloat {
        guard isHovered, !reduceMotion, visibility == .hidden else { return 1 }
        return 1.08
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5 * interfaceScale) {
                directionIcon
                    .font(.system(size: (visibility == .hidden ? 11.5 : 10.5) * interfaceScale, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 12 * interfaceScale, height: 12 * interfaceScale)
                    .offset(y: iconOffsetY)
                    .scaleEffect(iconScale)
                    .animation(reduceMotion ? nil : MacMotion.state, value: isHovered)

                Text(verbatim: SessionPresentation.displayTitle(for: session))
                    .font(.system(size: 11.5 * interfaceScale, weight: .medium))
                    .foregroundStyle(Palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10 * interfaceScale)
            .padding(.vertical, 5.5 * interfaceScale)
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: Capsule())
            .background(
                reduceTransparency
                    ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor))
                    : AnyShapeStyle(.clear),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        reduceTransparency
                            ? AnyShapeStyle(Color(nsColor: .separatorColor).opacity(0.65))
                            : AnyShapeStyle(LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.18), Color.white.opacity(0.07)]
                                    : [Color.white.opacity(0.88), Palette.inkPrimary.opacity(0.09)],
                                startPoint: .top,
                                endPoint: .bottom
                            )),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.12),
                radius: isHovered ? 11 : 8,
                y: isHovered ? 3.5 : 2.5
            )
            .scaleEffect(isHovered && !reduceMotion ? 1.015 : 1.0)
            .animation(reduceMotion ? nil : MacMotion.state, value: isHovered)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.md * interfaceScale)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(Text(helpKey))
        .accessibilityLabel(Text(helpKey))
        .accessibilityValue(Text(verbatim: SessionPresentation.displayTitle(for: session)))
        .accessibilityIdentifier("corral.sidebar.locate-current")
    }
}

/// Subtle one-shot accent pulse overlaid on a sidebar row after jumping to it
/// so the eye immediately locks onto the revealed session without lasting clutter.
struct MacSessionRevealPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isPulsing: Bool
    let pulseSerial: Int
    let interfaceScale: CGFloat

    @State private var opacity: Double = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if !isPulsing && opacity <= 0.001 {
            content
        } else {
            content
                .overlay {
                if opacity > 0.001 {
                    RoundedRectangle(cornerRadius: 6 * interfaceScale, style: .continuous)
                        .fill(Palette.accent.opacity(0.20 * opacity))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6 * interfaceScale, style: .continuous)
                                .strokeBorder(Palette.accent.opacity(0.45 * opacity), lineWidth: 1)
                        }
                        .padding(.horizontal, -4 * interfaceScale)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: pulseSerial) { _, _ in
                guard isPulsing else { return }
                triggerPulse()
            }
            .onAppear {
                if isPulsing { triggerPulse() }
            }
        }
    }

    private func triggerPulse() {
        opacity = 1.0
        if reduceMotion {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                opacity = 0
            }
        } else {
            withAnimation(.easeOut(duration: 0.65).delay(0.12)) {
                opacity = 0
            }
        }
    }
}
