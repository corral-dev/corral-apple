import SwiftUI

extension EnvironmentValues {
    /// Session-list minute clock, ticked once by the owning list so rows do not
    /// register independent timers. Relative times read it in a leaf label.
    @Entry var sessionClock: SessionClock?
}

/// One minute clock per mounted session list. Only timestamp labels read its
/// values, so a boundary refreshes relative times without rebuilding the list,
/// its rows, section headers or the selection bindings.
@MainActor @Observable
final class SessionClock: Equatable {
    private(set) var minute: Int
    private(set) var date: Date

    init(now: Date = .now) {
        minute = Int(now.timeIntervalSince1970 / 60)
        date = now
    }

    nonisolated static func == (lhs: SessionClock, rhs: SessionClock) -> Bool {
        lhs === rhs
    }

    func refresh(at date: Date) {
        let next = Int(date.timeIntervalSince1970 / 60)
        guard minute != next else { return }
        minute = next
        self.date = date
    }

    func run() async {
        while !Task.isCancelled {
            let now = Date.now
            refresh(at: now)
            let nextMinute = Date(timeIntervalSince1970: (Double(minute) + 1) * 60)
            // A wall-clock change can move the boundary arbitrarily far away.
            let interval = min(60, max(1, nextMinute.timeIntervalSince(now)))
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                return
            }
        }
    }
}

/// Session row: at ordinary text sizes exactly three lines — one-line title,
/// one-line preview (blank when genuinely empty), project + time + status.
/// Height never depends on title length or preview presence and no unused line
/// is reserved; see docs/UI_DESIGN_KNOWLEDGE_BASE.md#row-height-contract.
/// Accessibility sizes reflow for readability.
struct SessionRowView: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let session: SessionSummary

    private var isAccessibility: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        HStack(alignment: .top, spacing: Space.md * interfaceScale) {
            runtimeBadge

            VStack(alignment: .leading, spacing: SessionRowLayout.textStackSpacing) {
                titleLine
                previewLine
                metaLine
                    .interfacePadding(.top, 2)
            }
            .interfaceFrame(maxWidth: .infinity, alignment: .leading)
        }
        .interfacePadding(.vertical, SessionRowLayout.rowVerticalPadding)
        .accessibilityElement(children: .combine)
    }

    private var titleLine: some View {
        Group {
            if isAccessibility {
                titleText
                    .lineLimit(nil)
            } else {
                titleText
                    .lineLimit(SessionRowLayout.titleLineLimit)
            }
        }
        .truncationMode(.tail)
        .multilineTextAlignment(.leading)
        .interfaceFrame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(SessionPresentation.displayTitle(for: session))
            .interfaceFont(.body.weight(.medium))
            .foregroundStyle(Palette.inkHeading)
    }

    /// Always one line at ordinary sizes so every row has the same height; an
    /// empty preview stays blank rather than inventing text.
    @ViewBuilder
    private var previewLine: some View {
        let preview = SessionPresentation.preview(for: session)
        if isAccessibility {
            if !preview.isEmpty {
                Text(preview)
                    .interfaceFont(Typography.sessionPreview)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(3)
                    .interfaceFrame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(preview.isEmpty ? " " : preview)
                .interfaceFont(Typography.sessionPreview)
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .interfaceFrame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(preview.isEmpty)
        }
    }

    /// 末行：位置在左，时间+状态在右。置顶标不占新行；无状态时占位保持时间不跳。
    private var metaLine: some View {
        HStack(spacing: Space.xs * interfaceScale) {
            SessionProjectLabel(session: session)
            if session.pinned == true {
                Image(systemName: "pin.fill")
                    .interfaceFont(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("sessions.section.pinned"))
            }

            Spacer(minLength: Space.sm * interfaceScale)

            let loopCount = SessionPresentation.positiveLoopCount(for: session)
            let loopText = loopCount.flatMap(SessionPresentation.compactLoopCount)
            HStack(spacing: 4 * interfaceScale) {
                if let loopCount, let loopText {
                    SessionLoopCountLabel(count: loopCount, text: loopText, font: Typography.sessionMeta)
                        .fixedSize()
                }
                SessionTimeLabel(session: session, precededByLoopCount: loopText != nil)
            }
            SessionStatusDots(session: session)
                .fixedSize()
        }
    }

    /// 官方助手标识；未知助手才回退系统符号。
    private var runtimeBadge: some View {
        RuntimeBadge(runtimeID: session.runtime, size: SessionRowLayout.badgeSize)
    }
}

/// Relative time of a session row. Reading the list clock here instead of in
/// the row keeps a minute boundary to this leaf: the row, the list, section
/// headers and the selection bindings are not rebuilt.
struct SessionTimeLabel: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sessionClock) private var clock
    let session: SessionSummary
    /// A loop count precedes the time, so it needs the separator between them.
    var precededByLoopCount = false

    var body: some View {
        let time = SessionPresentation.timeLabel(for: session, now: clock?.date ?? .now)
        if !time.isEmpty {
            HStack(spacing: 4 * interfaceScale) {
                if precededByLoopCount {
                    Text(verbatim: "·")
                        .interfaceFont(Typography.sessionMeta)
                        .foregroundStyle(Palette.inkTertiary)
                }
                Text(time)
                    .interfaceFont(Typography.sessionMeta)
                    .foregroundStyle(Palette.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// Project name in project ink: list rows and search results.
struct SessionProjectLabel: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    let session: SessionSummary

    /// Compact translucent jade-mist micro-tag separating project identity from preview text.
    var body: some View {
        let project = SessionPresentation.projectName(from: session)
        let shape = RoundedRectangle(cornerRadius: 4.5 * interfaceScale, style: .continuous)
        Group {
            if project == "~" {
                Text("sessions.project.home")
            } else if project.isEmpty {
                Text("sessions.project.unknown")
            } else {
                Text(project)
            }
        }
        .interfaceFont(Typography.sessionMeta.weight(.semibold))
        .foregroundStyle(Palette.sessionProject())
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 5 * interfaceScale)
        .padding(.vertical, 1 * interfaceScale)
        .background(
            Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.09),
            in: shape
        )
    }
}

/// Activity and unread dots; an empty row keeps one dot of space.
struct SessionStatusDots: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let session: SessionSummary

    /// Activity dot plus the independent red unread dot. Both can show at
    /// once; an empty row keeps one dot of space so the time baseline holds.
    @ViewBuilder
    var body: some View {
        let dots = statusDots
        if dots.isEmpty {
            Color.clear
                .interfaceFrame(width: TouchTarget.attentionDot, height: TouchTarget.attentionDot)
                .accessibilityHidden(true)
        } else {
            HStack(spacing: 4 * interfaceScale) {
                ForEach(dots.indices, id: \.self) { index in
                    Circle()
                        .fill(dots[index].color)
                        .interfaceFrame(width: TouchTarget.attentionDot, height: TouchTarget.attentionDot)
                        .accessibilityLabel(Text(dots[index].label))
                }
            }
            .fixedSize()
        }
    }

    /// Activity first, then the independent red unread overlay.
    /// `recent` shares the working green.
    private var statusDots: [(color: Color, label: LocalizedStringKey)] {
        var dots: [(color: Color, label: LocalizedStringKey)] = []
        if let marker = SessionPresentation.activityMarker(for: session), marker != .unread {
            dots.append((Palette.statusDotColor(for: marker), Palette.statusDotLabel(for: marker)))
        }
        if SessionPresentation.hasUnread(for: session) {
            dots.append((Palette.statusDotColor(for: .unread), Palette.statusDotLabel(for: .unread)))
        }
        return dots
    }
}

/// 列表行布局常量：行内三段间距与标题行数集中在此，验收只调这里。
enum SessionRowLayout {
    /// One line at ordinary sizes (row height contract); accessibility reflows.
    static let titleLineLimit = 1
    /// 标题→预览、预览/标题→末行：紧凑但不断行粘连。
    static let textStackSpacing: CGFloat = 4
    /// 每行上下内边距：系统留白之上只补这一层，不叠加。
    static let rowVerticalPadding: CGFloat = 8
    /// 助手标识与标题顶部对齐的固定尺寸。
    static let badgeSize: CGFloat = 32
}

/// Compact agent-loop count (`repeat` symbol + monospaced digit) shared by iPhone and Mac rows.
struct SessionLoopCountLabel: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let count: Int
    let text: String
    let font: Font

    var body: some View {
        HStack(spacing: 2 * interfaceScale) {
            Image(systemName: "repeat")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .monospacedDigit()
        }
        .interfaceFont(font)
        .foregroundStyle(foregroundStyle)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(count) loops"))
    }

    private var foregroundStyle: AnyShapeStyle {
        switch SessionPresentation.loopTier(for: count) {
        case .light: AnyShapeStyle(Palette.inkTertiary)
        case .medium: AnyShapeStyle(Palette.inkSecondary)
        case .heavy: AnyShapeStyle(Palette.inkPrimary.opacity(0.84))
        }
    }
}
