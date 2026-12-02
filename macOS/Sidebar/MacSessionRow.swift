import AppKit
import SwiftUI

/// Desktop session row: exactly two lines at every content state.
/// Line 1 is the assistant glyph, title, status dot and compact time; line 2
/// is the project (omitted when the enclosing group already names it) and the
/// preview. See docs/design/MACOS_CLIENT_DESIGN.md, sidebar density redesign.
struct MacSessionRow: View, Equatable {
    let session: SessionSummary
    /// Present for every host split member, even when its peers are filtered out.
    var splitHelp: String?
    /// Primary workflow run initiated by this session, when present.
    var attachedWorkflow: WorkflowRunSummary? = nil
    var isSelected = false
    /// Passed explicitly so `.equatable()` can short-circuit all unchanged
    /// sidebar rows when selection moves between two sessions.
    var interfaceScale: CGFloat = 1
    var rowSize: SidebarRowSize = .medium
    let clock: SessionClock

    var body: some View {
        let preview = SessionPresentation.preview(for: session)
        HStack(alignment: .top, spacing: Space.xs * interfaceScale) {
            RuntimeGlyph(runtimeID: session.runtime, size: MacSidebarMetrics.glyph(rowSize))
                .interfaceFrame(height: MacSidebarMetrics.titleLineHeight, alignment: .center)

            VStack(alignment: .leading, spacing: MacSidebarMetrics.lineSpacing * interfaceScale) {
                HStack(spacing: Space.xs * interfaceScale) {
                    Text(verbatim: SessionPresentation.displayTitle(for: session))
                        .interfaceFont(.system(size: 14))
                        .foregroundStyle(needsPerson ? Palette.inkHeading : Palette.inkPrimary)
                        .fontWeight(needsPerson ? .semibold : nil)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Space.xs * interfaceScale)
                    statusDot
                    MacSidebarTimestamp(session: session, clock: clock)
                }
                .interfaceFrame(height: MacSidebarMetrics.titleLineHeight)

                HStack(spacing: Space.xs * interfaceScale) {
                    if let splitHelp {
                        Image(systemName: "rectangle.split.2x1")
                            .imageScale(.small)
                            .help(Text(verbatim: splitHelp))
                            .accessibilityLabel(Text("mac.session.in_split"))
                    }
                    if let wf = attachedWorkflow {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .imageScale(.small)
                            .foregroundStyle(
                                wf.isActive || wf.isProblem
                                    ? MacWorkflowFormatting.statusColor(wf.status, counts: wf.counts)
                                    : Palette.inkSecondary
                            )
                            .help(Text(verbatim: "\(wf.name) · \(wf.counts.completed)/\(wf.counts.total)"))
                            .accessibilityLabel(Text("workflows.section.workflows"))
                    }
                    secondaryLine(preview: preview)
                        .truncationMode(.tail)
                    if let loopCount = SessionPresentation.positiveLoopCount(for: session),
                       let loopText = SessionPresentation.compactLoopCount(loopCount) {
                        Spacer(minLength: Space.xs * interfaceScale)
                        SessionLoopCountLabel(count: loopCount, text: loopText, font: .system(size: 11))
                            .fixedSize()
                    }
                }
                .interfaceFont(.system(size: 12))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
            }
        }
        .interfacePadding(.vertical, MacSidebarMetrics.rowPadding)
        .interfaceFrame(height: MacSidebarMetrics.rowHeight)
        .help(Text(verbatim: tooltip(preview: preview)))
        .accessibilityElement(children: .combine)
    }

    /// Any status dot keeps the title semibold, the Mail convention
    /// (design: Visual guidance pass); the trailing dots stay.
    /// Yellow waiting, green working/recent and red unread all count:
    /// owner request 2026-10-16, every dotted row emphasizes its title.
    private var needsPerson: Bool {
        SessionPresentation.activityMarker(for: session) != nil
            || SessionPresentation.hasUnread(for: session)
    }

    /// Project then preview; a blank string keeps the line when both are empty.
    /// The project uses semibold green ink before the secondary preview.
    private func secondaryLine(preview: String) -> Text {
        let projectName = resolvedProjectName
        switch (projectName, preview.isEmpty) {
        case (nil, true):
            return Text(verbatim: " ")
        case (nil, false):
            return Text(verbatim: preview)
        case (let name?, true):
            return Text(verbatim: name)
                .fontWeight(.semibold)
                .foregroundStyle(Palette.sessionProject(selected: isSelected))
        case (let name?, false):
            var attributed = AttributedString(name)
            attributed.inlinePresentationIntent = nil
            attributed.font = Font.system(size: 12 * interfaceScale, weight: .semibold)
            attributed.foregroundColor = Palette.sessionProject(selected: isSelected)
            attributed.append(AttributedString("    \(preview)"))
            return Text(attributed)
        }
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
                    Circle()
                        .fill(dots[index].color)
                        .interfaceFrame(width: 7, height: 7)
                        .accessibilityLabel(Text(dots[index].label))
                }
            }
            .fixedSize()
        }
    }

    /// Activity first, then the independent red unread overlay.
    private var statusDots: [(color: Color, label: LocalizedStringKey)] {
        var dots: [(color: Color, label: LocalizedStringKey)] = []
        switch SessionPresentation.activityMarker(for: session) {
        case .waiting:
            dots.append((MacSidebarMetrics.color(for: .waiting), MacSidebarMetrics.label(for: .waiting)))
        case .working:
            dots.append((MacSidebarMetrics.color(for: .working), MacSidebarMetrics.label(for: .working)))
        case .recent:
            dots.append((MacSidebarMetrics.color(for: .recent), MacSidebarMetrics.label(for: .recent)))
        case .unread, nil:
            break
        }
        if SessionPresentation.hasUnread(for: session) {
            dots.append((MacSidebarMetrics.color(for: .unread), MacSidebarMetrics.label(for: .unread)))
        }
        return dots
    }

    private func tooltip(preview: String) -> String {
        let truncated = String(preview.prefix(280))
        let loopNote = SessionPresentation.positiveLoopCount(for: session).map { "\($0) loops" } ?? ""
        return [
            SessionPresentation.displayTitle(for: session),
            SessionPresentation.fullWorkspacePath(from: session),
            loopNote,
            truncated,
            splitHelp ?? "",
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }
}

private struct MacSidebarTimestamp: View {
    let session: SessionSummary
    let clock: SessionClock

    var body: some View {
        let now = Date(timeIntervalSince1970: Double(clock.minute) * 60)
        Text(verbatim: MacSidebarMetrics.compactTime(for: session, now: now))
            .interfaceFont(.subheadline.monospacedDigit())
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(1)
            .fixedSize()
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
    /// Line height of the body-sized title line; the glyph centers on it.
    static let titleLineHeight: CGFloat = 20
    /// Sidebar hierarchy and spacing (owner request, 2026-10-16).
    static let lineSpacing: CGFloat = 4
    static let rowPadding: CGFloat = 8
    /// Equal two-line session height; supporting entries remain compact.
    static let rowHeight: CGFloat = 60
    static let compactRowHeight: CGFloat = 32
    static let sectionHeight: CGFloat = 24
    static let filterHeight: CGFloat = 28
    static let sidebarFilterHeight: CGFloat = 28

    /// Follows the system sidebar icon size (General → Sidebar icon size).
    static func glyph(_ rowSize: SidebarRowSize) -> CGFloat {
        switch rowSize {
        case .small: 14
        case .large: 18
        default: 16
        }
    }

    /// Keep sidebar and search times aligned with the shared session-list policy.
    static func compactTime(for session: SessionSummary, now: Date) -> String {
        SessionPresentation.timeLabel(for: session, now: now)
    }

    static func color(for marker: SessionPresentation.StatusMarker) -> Color {
        switch marker {
        case .waiting: Palette.attentionWaiting
        case .working, .recent: Palette.attentionWorking
        case .unread: Palette.attentionUnread
        }
    }

    static func label(for marker: SessionPresentation.StatusMarker) -> LocalizedStringKey {
        switch marker {
        case .waiting: "sessions.attention.waiting"
        case .working: "sessions.attention.working"
        case .unread: "sessions.attention.unread"
        case .recent: "sessions.live"
        }
    }
}
