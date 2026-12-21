#if os(iOS)
import SwiftUI

/// Pinned first row in the iPhone/iPad session list for Coco — matches the
/// Telegram Saved Messages / Doubao mental model with live latest snippet,
/// timestamp, and unread indicator without adding floating chrome.
struct CocoPinnedRow: View {
    @Environment(AppModel.self) private var appModel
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

    private var showsUnreadDot: Bool {
        guard let attention = previewSession?.attention else { return false }
        return attention == .unread || attention == .waiting
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Palette.accent.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("personal.title")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.inkHeading)
                        Spacer(minLength: 4)
                        if let mtime = previewSession?.mtime, mtime > 0 {
                            Text(Date(timeIntervalSince1970: mtime), format: .relative(presentation: .numeric))
                                .font(.caption2)
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(1)
                        }
                        if showsUnreadDot {
                            Circle()
                                .fill(Palette.accent)
                                .frame(width: 8, height: 8)
                        }
                    }
                    Text(verbatim: snippetText)
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 3)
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
