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
                let shape = RoundedRectangle(cornerRadius: 7.5 * interfaceScale, style: .continuous)
                ZStack {
                    shape.fill(Palette.accent.opacity(isSelected ? 0.22 : 0.12))
                    shape.strokeBorder(Palette.accent.opacity(0.22), lineWidth: 0.5)
                    Image(systemName: "sparkles")
                        .font(.system(size: 12.5 * interfaceScale, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
                .frame(width: 26 * interfaceScale, height: 26 * interfaceScale)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: MacSidebarMetrics.lineSpacing * interfaceScale) {
                    HStack(spacing: 6 * interfaceScale) {
                        Text("personal.title")
                            .interfaceFont(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.inkHeading)
                        Spacer(minLength: 4)
                        if let mtime = previewSession?.mtime, mtime > 0 {
                            Text(Date(timeIntervalSince1970: mtime), format: .relative(presentation: .numeric))
                                .interfaceFont(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Palette.inkTertiary)
                                .lineLimit(1)
                        }
                        if isWorking {
                            Circle()
                                .fill(Palette.attentionWorking)
                                .interfaceFrame(width: 6.5, height: 6.5)
                        } else if showsUnreadDot {
                            Circle()
                                .fill(Palette.accent)
                                .interfaceFrame(width: 6.5, height: 6.5)
                        }
                    }
                    .interfaceFrame(height: MacSidebarMetrics.titleLineHeight)

                    Text(verbatim: snippetText)
                        .interfaceFont(.system(size: 11.5))
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(1)
                        .interfaceFrame(height: MacSidebarMetrics.secondaryLineHeight, alignment: .leading)
                }
            }
            .padding(.horizontal, 18 * interfaceScale)
            .interfacePadding(.vertical, MacSidebarMetrics.rowPadding)
            .interfaceFrame(height: MacSidebarMetrics.rowHeight)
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
                    .padding(.horizontal, 10 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 8 * interfaceScale, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .padding(.horizontal, 10 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
            } else {
                Color.clear
            }
        }
    }
}
#endif
