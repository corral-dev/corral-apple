#if os(macOS)
import SwiftUI

/// Fixed first-row Coco entry in the macOS sidebar — matches iPhone's `CocoPinnedRow`
/// so all three Corral surfaces (iPhone, Mac, TUI) keep Coco pinned at the top of the
/// session list with live snippet, relative time, and unread/working indicator.
struct MacCocoPinnedRow: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.interfaceScale) private var interfaceScale

    let hostID: String
    let isSelected: Bool
    let action: () -> Void

    @State private var cocoAgent = CocoAgentSessionStore.shared
    @State private var isHovered = false

    private var previewSession: SessionSummary? {
        if cocoAgent.activeHostID == hostID, let active = cocoAgent.activeSession {
            return active
        }
        guard cocoAgent.previewHostID == hostID else { return nil }
        return cocoAgent.previewSession
    }

    private var snippetText: String {
        CocoSessionPolicy.previewSnippet(for: previewSession)
            ?? String(localized: "personal.subtitle")
    }

    private var showsUnreadDot: Bool {
        guard !isSelected, let attention = previewSession?.attention else { return false }
        return attention == .unread || attention == .waiting
    }

    private var isWorking: Bool {
        previewSession?.attention == .working
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10 * interfaceScale) {
                ZStack {
                    Circle()
                        .fill(Palette.accent.opacity(isSelected ? 0.24 : 0.14))
                        .frame(width: 28 * interfaceScale, height: 28 * interfaceScale)
                    Image(systemName: "sparkles")
                        .font(.system(size: 13 * interfaceScale, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                    HStack(spacing: 6 * interfaceScale) {
                        Text("personal.title")
                            .font(.system(size: 13 * interfaceScale, weight: .semibold))
                            .foregroundStyle(Palette.inkHeading)
                        Spacer(minLength: 4)
                        if let mtime = previewSession?.mtime, mtime > 0 {
                            Text(Date(timeIntervalSince1970: mtime), format: .relative(presentation: .numeric))
                                .font(.system(size: 10 * interfaceScale))
                                .foregroundStyle(Palette.inkSecondary)
                                .lineLimit(1)
                        }
                        if isWorking {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7 * interfaceScale, height: 7 * interfaceScale)
                        } else if showsUnreadDot {
                            Circle()
                                .fill(Palette.accent)
                                .frame(width: 7 * interfaceScale, height: 7 * interfaceScale)
                        }
                    }
                    Text(verbatim: snippetText)
                        .font(.system(size: 11.5 * interfaceScale))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10 * interfaceScale)
            .padding(.vertical, 8 * interfaceScale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("personal.open")
        .task(id: "\(hostID)|\(appModel.connectedHostID ?? "")|\(appModel.connectionState == .connected)") {
            await cocoAgent.refreshPreview(appModel: appModel, hostID: hostID)
        }
    }

    private var rowBackground: some View {
        Group {
            if isSelected {
                RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
                    .fill(Palette.accent.opacity(0.14))
                    .padding(.horizontal, 6 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .padding(.horizontal, 6 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
            } else {
                Color.clear
            }
        }
    }
}
#endif
