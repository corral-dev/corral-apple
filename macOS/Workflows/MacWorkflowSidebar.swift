import AppKit
import SwiftUI

/// Compact two-line workflow row rendered inside `MacSidebar` for standalone
/// (terminal / playbook / unattached) workflow runs, matching `MacSessionRow`
/// density and equal row height.
struct MacWorkflowRow: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sidebarRowSize) private var rowSize
    let run: WorkflowRunSummary
    var isSelected: Bool = false

    private var emphasizesTitle: Bool {
        run.isActive || run.isProblem
    }

    private var rowDotColor: Color? {
        if run.counts.waitingInput > 0 || run.counts.blocked > 0
            || run.status == "waiting_input" || run.status == "waiting" || run.status == "blocked" {
            return Palette.attentionWaiting
        }
        if run.counts.failed > 0 || run.status == "failed" {
            return Palette.danger
        }
        if run.status == "running" || run.status == "cancelling" {
            return Palette.attentionWorking
        }
        return nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.xs * interfaceScale) {
            // Keep leading glyph neutral monochrome (like `RuntimeGlyph` in `MacSessionRow`)
            // so status color never duplicates across both sides of the row.
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .interfaceFont(.system(size: MacSidebarMetrics.glyph(rowSize) * 0.88, weight: .medium))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .interfaceFrame(width: MacSidebarMetrics.glyph(rowSize), height: MacSidebarMetrics.titleLineHeight, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: MacSidebarMetrics.lineSpacing * interfaceScale) {
                HStack(spacing: Space.xs * interfaceScale) {
                    Text(verbatim: run.name)
                        .interfaceFont(.system(size: 14))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .fontWeight(emphasizesTitle ? .semibold : nil)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Space.xs * interfaceScale)
                    if let dotColor = rowDotColor {
                        Circle()
                            .fill(dotColor)
                            .interfaceFrame(width: 7, height: 7)
                    }
                    Text(verbatim: "\(run.counts.completed)/\(run.counts.total)")
                        .interfaceFont(.subheadline.monospacedDigit())
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                        .lineLimit(1)
                        .fixedSize()
                }
                .interfaceFrame(height: MacSidebarMetrics.titleLineHeight)

                HStack(spacing: Space.xs * interfaceScale) {
                    Text(verbatim: secondaryLabel)
                        .truncationMode(.tail)
                    Spacer(minLength: Space.xs * interfaceScale)
                    if let elapsed = MacWorkflowFormatting.durationText(milliseconds: run.elapsedMs) {
                        Text(verbatim: elapsed)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .interfaceFont(.system(size: 12))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .lineLimit(1)
            }
        }
        .interfacePadding(.vertical, MacSidebarMetrics.rowPadding)
        .interfaceFrame(height: MacSidebarMetrics.rowHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: run.name))
        .accessibilityValue(Text(verbatim: "\(MacWorkflowFormatting.localizedStatusText(run.status)), \(run.counts.completed)/\(run.counts.total)"))
    }

    private var secondaryLabel: String {
        if let phase = run.activePhase, !phase.isEmpty {
            return phase
        }
        return MacWorkflowFormatting.localizedStatusText(run.status)
    }
}

enum MacWorkflowFormatting {
    static func statusColor(_ status: String, counts: WorkflowCounts? = nil) -> Color {
        if let counts {
            if counts.waitingInput > 0 || counts.blocked > 0 { return Palette.attentionWaiting }
            if counts.failed > 0 { return Palette.danger }
        }
        switch status {
        case "running", "cancelling":
            return Palette.attentionWorking
        case "waiting_input", "waiting", "blocked", "paused", "interrupted":
            return Palette.attentionWaiting
        case "failed":
            return Palette.danger
        case "completed":
            return Palette.accent
        case "cancelled", "queued":
            return Color.secondary.opacity(0.55)
        default:
            return Color.secondary
        }
    }

    /// Readable small-text color for semantic status pills/labels in Light & Dark modes.
    static func statusTextColor(_ status: String, counts: WorkflowCounts? = nil, colorScheme: ColorScheme) -> Color {
        if let counts {
            if counts.waitingInput > 0 || counts.blocked > 0 {
                return colorScheme == .dark
                    ? Color(red: 0.96, green: 0.78, blue: 0.24)
                    : Color(red: 0.58, green: 0.39, blue: 0.0)
            }
            if counts.failed > 0 {
                return Palette.danger
            }
        }
        switch status {
        case "running", "cancelling", "completed":
            return Palette.sessionProject()
        case "waiting_input", "waiting", "blocked", "paused", "interrupted":
            return colorScheme == .dark
                ? Color(red: 0.96, green: 0.78, blue: 0.24)
                : Color(red: 0.58, green: 0.39, blue: 0.0)
        case "failed":
            return Palette.danger
        default:
            return .secondary
        }
    }

    static func statusTintBackground(_ status: String, counts: WorkflowCounts? = nil, colorScheme: ColorScheme) -> Color {
        let base = statusColor(status, counts: counts)
        if status == "queued" || status == "cancelled" {
            return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        }
        return base.opacity(colorScheme == .dark ? 0.18 : 0.12)
    }

    static func statusSymbol(_ status: String) -> String {
        switch status {
        case "completed": "checkmark.circle.fill"
        case "running", "cancelling": "play.circle.fill"
        case "paused": "pause.circle.fill"
        case "interrupted": "exclamationmark.triangle.fill"
        case "waiting_input", "waiting": "exclamationmark.bubble.fill"
        case "blocked": "hand.raised.fill"
        case "failed": "xmark.octagon.fill"
        case "cancelled": "slash.circle"
        default: "clock"
        }
    }

    static func localizedStatusText(_ status: String) -> String {
        switch status {
        case "queued": String(localized: "workflows.status.queued")
        case "running": String(localized: "workflows.status.running")
        case "paused": String(localized: "workflows.status.paused")
        case "interrupted": String(localized: "workflows.status.interrupted")
        case "cancelling": String(localized: "workflows.status.cancelling")
        case "waiting_input", "waiting": String(localized: "workflows.status.waiting_input")
        case "blocked": String(localized: "workflows.status.blocked")
        case "completed": String(localized: "workflows.status.completed")
        case "failed": String(localized: "workflows.status.failed")
        case "cancelled": String(localized: "workflows.status.cancelled")
        default: status
        }
    }

    static func durationText(milliseconds: Int?) -> String? {
        guard let ms = milliseconds, ms >= 0 else { return nil }
        if ms < 1000 { return "\(ms)ms" }
        let seconds = Double(ms) / 1000.0
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let mins = Int(seconds) / 60
        let rem = Int(seconds) % 60
        return "\(mins)m \(rem)s"
    }

    static func canvasBackground(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.086, green: 0.090, blue: 0.098)
            : Color(red: 0.949, green: 0.957, blue: 0.969)
    }

    static func cardSurface(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.149, green: 0.157, blue: 0.173)
            : Color.white
    }

    static func cardStroke(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.13)
            : Color.black.opacity(0.09)
    }

    static func waitingTextColor(colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.96, green: 0.78, blue: 0.24)
            : Color(red: 0.58, green: 0.39, blue: 0.0)
    }
}
