import SwiftUI

/// Split detail surface for the Workflows tab: full-bleed DAG canvas + right Inspector.
struct MacWorkflowsDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.macPaneLifetime) private var lifetime
    let feed: HostWorkflowFeed
    let sessionFeed: HostSessionFeed?
    let isReadonly: Bool
    let onOpenSession: (String) -> Void
    @State private var detail: HostWorkflowDetail

    init(
        feed: HostWorkflowFeed, wfID: String, sessionFeed: HostSessionFeed?,
        isReadonly: Bool, onOpenSession: @escaping (String) -> Void
    ) {
        self.feed = feed
        self.sessionFeed = sessionFeed
        self.isReadonly = isReadonly
        self.onOpenSession = onOpenSession
        _detail = State(initialValue: HostWorkflowDetail(wfID: wfID, hostFeed: feed))
    }

    var body: some View {
        content
            .onChange(of: lifetime?.isPresented ?? true, initial: true) { _, presented in
                guard presented else {
                    feed.releaseGraph(wfID: detail.wfID, owner: detail.owner)
                    return
                }
                feed.retainGraph(wfID: detail.wfID, owner: detail.owner)
                #if DEBUG
                if detail.selectedNodeID == nil, feed.inspectionWorkflowID == detail.wfID,
                   let nodeID = feed.inspectionNodeID {
                    Task { await detail.selectNode(nodeID) }
                }
                #endif
            }
            .onDisappear { feed.releaseGraph(wfID: detail.wfID, owner: detail.owner) }
    }

    @ViewBuilder private var content: some View {
        if let graph = feed.graphsByID[detail.wfID] {
            let selectedNode = graph.nodes.first { $0.nodeID == detail.selectedNodeID }
            GeometryReader { geo in
                let inspectorWidth = min(352, max(256, geo.size.width * 0.34))
                HStack(spacing: 0) {
                    MacWorkflowCanvasView(
                        detail: detail,
                        graph: graph,
                        isReadonly: isReadonly
                    )
                    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    if let selectedNode {
                        Divider()
                        MacWorkflowInspectorView(
                            detail: detail,
                            node: selectedNode,
                            sessionFeed: sessionFeed,
                            isReadonly: isReadonly,
                            onOpenSession: onOpenSession
                        )
                        .frame(width: inspectorWidth)
                    }
                }
            }
            .preference(key: WindowMinimumWidthKey.self, value: selectedNode != nil ? 860 : 580)
            .overlay(alignment: .bottom) {
                if let controlError = detail.controlError {
                    Text(verbatim: controlError)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Palette.dangerFill, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                        .padding(.bottom, 18)
                }
            }
        } else if let error = feed.graphErrors[detail.wfID] {
            ContentUnavailableView {
                Label("workflows.error.title", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: error)
            } actions: {
                Button("action.retry") {
                    Task { await feed.refreshGraph(wfID: detail.wfID) }
                }
                .buttonStyle(.borderedProminent)
            }
            .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacWorkflowFormatting.canvasBackground(colorScheme: colorScheme))
        } else {
            ContentUnavailableView {
                Label("workflows.detail.empty.title", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacWorkflowFormatting.canvasBackground(colorScheme: colorScheme))
        }
    }
}
