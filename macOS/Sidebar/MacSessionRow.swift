import AppKit
import SwiftUI

/// Desktop session row: exactly two lines at every content state.
/// Line 1 is the assistant glyph, title, status dot and compact time; line 2
/// is the project (omitted when the enclosing group already names it) and the
/// preview. See docs/design/MACOS_CLIENT_DESIGN.md, sidebar density redesign.
struct MacSessionRow: View, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    let session: SessionSummary
    /// Present for every host split member, even when its peers are filtered out.
    var splitHelp: String?
    var isSelected = false
    /// Passed explicitly so `.equatable()` can short-circuit all unchanged
    /// sidebar rows when selection moves between two sessions.
    var interfaceScale: CGFloat = 1
    var rowSize: SidebarRowSize = .medium
    let clock: SessionClock

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session
            && lhs.splitHelp == rhs.splitHelp
            && lhs.isSelected == rhs.isSelected
            && lhs.interfaceScale == rhs.interfaceScale
            && lhs.rowSize == rhs.rowSize
            && lhs.clock == rhs.clock
    }

    var body: some View {
        let rawPreview = SessionPresentation.preview(for: session)
        let preview = rawPreview.count > 160 ? String(rawPreview.prefix(160)) : rawPreview
        HStack(alignment: .center, spacing: 10 * interfaceScale) {
            RuntimeIconWell(
                runtimeID: session.runtime,
                tileSize: MacSidebarMetrics.iconWell(rowSize),
                glyphSize: MacSidebarMetrics.glyph(rowSize),
                isSelected: isSelected
            )

            VStack(alignment: .leading, spacing: MacSidebarMetrics.lineSpacing * interfaceScale) {
                HStack(spacing: Space.xs * interfaceScale) {
                    Text(verbatim: SessionPresentation.displayTitle(for: session))
                        .interfaceFont(.system(size: 13, weight: needsPerson ? .semibold : .medium))
                        .foregroundStyle(needsPerson ? Palette.inkHeading : Palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Space.xs * interfaceScale)
                    statusDot
                    MacSidebarTimestamp(session: session, clock: clock)
                }
                .interfaceFrame(height: MacSidebarMetrics.titleLineHeight)

                HStack(spacing: 5 * interfaceScale) {
                    if let splitHelp {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 10 * interfaceScale, weight: .medium))
                            .foregroundStyle(Palette.inkTertiary)
                            .help(Text(verbatim: splitHelp))
                            .accessibilityLabel(Text("mac.session.in_split"))
                    }
                    if let projectName = resolvedProjectName {
                        projectTag(projectName)
                    }
                    if !preview.isEmpty {
                        Text(verbatim: preview)
                            .interfaceFont(.system(size: 11.5))
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if resolvedProjectName == nil {
                        Text(verbatim: " ")
                            .interfaceFont(.system(size: 11.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2 * interfaceScale)
                    if let loopCount = SessionPresentation.positiveLoopCount(for: session),
                       let loopText = SessionPresentation.compactLoopCount(loopCount) {
                        SessionLoopCountLabel(count: loopCount, text: loopText, font: .system(size: 10.5))
                            .opacity(0.82)
                            .fixedSize()
                    }
                }
                .interfaceFrame(height: MacSidebarMetrics.secondaryLineHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .interfacePadding(.vertical, MacSidebarMetrics.rowPadding)
        .interfaceFrame(height: MacSidebarMetrics.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func projectTag(_ name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4.5 * interfaceScale, style: .continuous)
        let fillOpacity: Double = colorScheme == .dark
            ? (isSelected ? 0.22 : 0.15)
            : (isSelected ? 0.14 : 0.085)
        return Text(verbatim: name)
            .interfaceFont(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Palette.sessionProject(selected: isSelected))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5 * interfaceScale)
            .padding(.vertical, 1.5 * interfaceScale)
            .background(Palette.accent.opacity(fillOpacity), in: shape)
            .fixedSize(horizontal: true, vertical: false)
    }

    /// Any status dot keeps the title semibold, the Mail convention
    /// (design: Visual guidance pass); the trailing dots stay.
    /// Yellow waiting, green working/recent and red unread all count:
    /// owner request 2026-10-16, every dotted row emphasizes its title.
    private var needsPerson: Bool {
        SessionPresentation.activityMarker(for: session) != nil
            || SessionPresentation.hasUnread(for: session)
    }

    private var resolvedProjectName: String? {
        let name = SessionPresentation.projectName(from: session)
        switch name {
        case "~": return String(localized: "sessions.project.home")
        case "": return String(localized: "sessions.project.unknown")
        default: return name
        }
    }

    /// Activity dot plus the independent red unread dot; both can show at once.
    @ViewBuilder
    private var statusDot: some View {
        let dots = statusDots
        if !dots.isEmpty {
            HStack(spacing: 4 * interfaceScale) {
                ForEach(dots.indices, id: \.self) { index in
                    let dot = dots[index]
                    ZStack {
                        if dot.glows {
                            Circle()
                                .fill(dot.color.opacity(0.24))
                                .interfaceFrame(width: 11, height: 11)
                        }
                        Circle()
                            .fill(dot.color)
                            .interfaceFrame(width: 6.5, height: 6.5)
                    }
                    .interfaceFrame(width: 9, height: 9)
                    .accessibilityLabel(Text(dot.label))
                }
            }
            .fixedSize()
        }
    }

    /// Activity first, then the independent red unread overlay.
    private var statusDots: [(color: Color, label: LocalizedStringKey, glows: Bool)] {
        var dots: [(color: Color, label: LocalizedStringKey, glows: Bool)] = []
        switch SessionPresentation.activityMarker(for: session) {
        case .waiting:
            dots.append((MacSidebarMetrics.color(for: .waiting), MacSidebarMetrics.label(for: .waiting), true))
        case .working:
            dots.append((MacSidebarMetrics.color(for: .working), MacSidebarMetrics.label(for: .working), true))
        case .recent, .unread, nil:
            break
        }
        if SessionPresentation.hasUnread(for: session) {
            dots.append((MacSidebarMetrics.color(for: .unread), MacSidebarMetrics.label(for: .unread), false))
        }
        return dots
    }

}

private struct MacSidebarTimestamp: View {
    let session: SessionSummary
    let clock: SessionClock

    var body: some View {
        let now = Date(timeIntervalSince1970: Double(clock.minute) * 60)
        Text(verbatim: MacSidebarMetrics.compactTime(for: session, now: now))
            .interfaceFont(.system(size: 11).monospacedDigit())
            .foregroundStyle(Palette.inkTertiary)
            .lineLimit(1)
            .fixedSize()
    }
}

/// Soft rounded squircle well for Mac sidebar assistant logos, unifying visual
/// rhythm with Coco's icon tile and iPhone's `RuntimeBadge`.
private struct RuntimeIconWell: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let runtimeID: String?
    let tileSize: CGFloat
    let glyphSize: CGFloat
    var isSelected = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 7.5 * interfaceScale, style: .continuous)
    }

    var body: some View {
        let fill: Color = colorScheme == .dark
            ? Palette.inkPrimary.opacity(isSelected ? 0.13 : 0.08)
            : (isSelected ? Color.white.opacity(0.85) : Palette.inkPrimary.opacity(0.045))
        let border: Color = colorScheme == .dark
            ? Color.white.opacity(isSelected ? 0.14 : 0.09)
            : Palette.inkPrimary.opacity(isSelected ? 0.10 : 0.065)
        ZStack {
            shape.fill(fill)
            shape.strokeBorder(border, lineWidth: 0.5)
            RuntimeGlyph(runtimeID: runtimeID, size: glyphSize)
        }
        .interfaceFrame(width: tileSize, height: tileSize)
        .accessibilityHidden(true)
    }
}

/// Official assistant artwork as a bare sidebar glyph, without the phone's tile.
struct RuntimeGlyph: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let runtimeID: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let name = Palette.runtimeLogoName(runtimeID) {
                Image(name)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: Palette.runtimeSymbol(runtimeID))
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.runtime(runtimeID))
            }
        }
        .interfaceFrame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Sidebar sizing and the shared status-dot vocabulary.
enum MacSidebarMetrics {
    /// Line height of the title line.
    static let titleLineHeight: CGFloat = 19
    /// Line height of the project-tag + preview line.
    static let secondaryLineHeight: CGFloat = 18
    /// Sidebar hierarchy and spacing (Direction A refinement, 2026-12-27).
    static let lineSpacing: CGFloat = 5
    static let rowPadding: CGFloat = 10
    /// Equal two-line session height; supporting entries remain compact.
    static let rowHeight: CGFloat = 64
    static let compactRowHeight: CGFloat = 32
    static let sectionHeight: CGFloat = 24
    /// Uniform inline height for every SmartList section header (first and
    /// non-first alike) so reordering never changes row height or leaves
    /// AppKit's group-row cache stale.
    static let smartSectionHeight: CGFloat = 32
    static let filterHeight: CGFloat = 28
    static let sidebarFilterHeight: CGFloat = 28

    /// Outer icon well following the system sidebar icon size.
    static func iconWell(_ rowSize: SidebarRowSize) -> CGFloat {
        switch rowSize {
        case .small: 24
        case .large: 28
        default: 26
        }
    }

    /// Inner assistant glyph inside `RuntimeIconWell`.
    static func glyph(_ rowSize: SidebarRowSize) -> CGFloat {
        switch rowSize {
        case .small: 13
        case .large: 16
        default: 14.5
        }
    }

    /// Keep sidebar and search times aligned with the shared session-list policy.
    static func compactTime(for session: SessionSummary, now: Date) -> String {
        SessionPresentation.timeLabel(for: session, now: now)
    }

    static func color(for marker: SessionPresentation.StatusMarker) -> Color {
        Palette.statusDotColor(for: marker)
    }

    static func label(for marker: SessionPresentation.StatusMarker) -> LocalizedStringKey {
        Palette.statusDotLabel(for: marker)
    }
}
