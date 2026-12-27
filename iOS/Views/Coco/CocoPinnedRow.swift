#if os(iOS)
import SwiftUI

/// Pinned first row in the iPhone/iPad session list for Coco — matches the
/// Telegram Saved Messages / Doubao mental model with live latest snippet,
/// timestamp, and unread indicator without adding floating chrome.
struct CocoPinnedRow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.sessionClock) private var clock
    let hostID: String
    let action: () -> Void

    @State private var cocoAgent = CocoAgentSessionStore.shared

    private var previewSession: SessionSummary? {
        guard cocoAgent.previewHostID == hostID else { return nil }
        return cocoAgent.previewSession
    }

    private var snippetText: String {
        CocoSessionPolicy.previewSnippet(for: previewSession)
            ?? String(localized: "personal.subtitle")
    }

    private var statusDotColor: Color? {
        guard let attention = previewSession?.attention else { return nil }
        switch attention {
        case .waiting: return Palette.attentionWaiting
        case .unread: return Palette.attentionUnread
        case .working: return Palette.attentionWorking
        case .none: return nil
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.accent.opacity(0.12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Palette.accent.opacity(0.20), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                        .frame(width: SessionRowLayout.badgeSize, height: SessionRowLayout.badgeSize)
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: Space.xs) {
                        Text("personal.title")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.inkHeading)
                        Spacer(minLength: Space.xs)
                        if let session = previewSession {
                            let time = SessionPresentation.timeLabel(for: session, now: clock?.date ?? .now)
                            if !time.isEmpty {
                                Text(time)
                                    .font(Typography.sessionMeta)
                                    .foregroundStyle(Palette.inkSecondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                        if let dotColor = statusDotColor {
                            Circle()
                                .fill(dotColor)
                                .frame(width: TouchTarget.attentionDot, height: TouchTarget.attentionDot)
                        }
                    }
                    Text(verbatim: snippetText)
                        .font(Typography.sessionPreview)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkTertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("personal.open")
        .task(id: "\(hostID)|\(appModel.connectedHostID ?? "")|\(appModel.connectionState == .connected)") {
            await cocoAgent.refreshPreview(appModel: appModel, hostID: hostID)
        }
    }
}
#endif
