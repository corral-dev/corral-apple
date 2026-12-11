import AppKit
import SwiftUI

/// Hybrid interactive DAG canvas: infinite dot-grid workspace, immediate-mode
/// `SwiftUI.Canvas` batch-drawn edges with port anchors, phase containers, and
/// floating macOS 26 Liquid Glass HUD controls.
struct MacWorkflowCanvasView: View {
    let detail: HostWorkflowDetail
    let graph: WorkflowGraphSnapshot
    let isReadonly: Bool

    var body: some View {
        let layout = WorkflowGraphLayout.compute(
            snapshot: graph,
            expandedGroupIDs: detail.expandedGroupIDs,
            collapsedGroupIDs: detail.collapsedGroupIDs
        )
        MacWorkflowCanvasViewport(detail: detail, graph: graph, layout: layout, isReadonly: isReadonly)
    }
}

/// Isolates high-frequency pan/zoom viewport state from `WorkflowGraphLayout.compute`
/// so trackpad gestures never recompute the DAG layout on every frame.
private struct MacWorkflowCanvasViewport: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let detail: HostWorkflowDetail
    let graph: WorkflowGraphSnapshot
    let layout: WorkflowGraphLayout.Result
    let isReadonly: Bool

    @State private var zoom: CGFloat = 1.0
    @State private var pan: CGSize = .zero
    @State private var viewportSize: CGSize = .zero
    @State private var topHUDHeight: CGFloat = 34
    @State private var fittedWorkflowID: String?
    @State private var hasUserAdjustedViewport = false
    @State private var showCancelConfirmation = false

    private static let minZoom: CGFloat = 0.45
    private static let maxZoom: CGFloat = 1.8

    private var topHUDClearance: CGFloat {
        topHUDHeight + 22
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                MacWorkflowFormatting.canvasBackground(colorScheme: colorScheme)
                    .ignoresSafeArea(.container, edges: .top)

                dotGridBackground(viewport: geo.size)
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)

                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay(alignment: .topLeading) {
                        worldLayer(layout: layout)
                            .frame(width: layout.contentSize.width, height: layout.contentSize.height, alignment: .topLeading)
                            .scaleEffect(zoom, anchor: .topLeading)
                            .offset(x: pan.width, y: pan.height)
                    }
                    .clipped()

                MacWorkflowViewportGesture(
                    onScroll: { dx, dy in
                        hasUserAdjustedViewport = true
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            pan.width += dx
                            pan.height += dy
                        }
                    },
                    onMagnify: { delta in
                        hasUserAdjustedViewport = true
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) {
                            let factor = max(0.5, 1.0 + delta)
                            zoom = min(Self.maxZoom, max(Self.minZoom, zoom * factor))
                        }
                    }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .top) {
                workflowHeaderHUD
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                        guard newHeight > 0, abs(newHeight - topHUDHeight) > 1 else { return }
                        topHUDHeight = newHeight
                        if !hasUserAdjustedViewport, viewportSize.width > 40 {
                            fitCanvas(layout: layout, viewport: viewportSize)
                        }
                    }
            }
            .overlay(alignment: .bottomTrailing) {
                zoomControlPill(layout: layout, viewport: geo.size)
                    .padding(.trailing, Space.base)
                    .padding(.bottom, Space.base)
            }
            .onAppear {
                viewportSize = geo.size
                fitIfNeeded(layout: layout, viewport: geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                viewportSize = newSize
                if !hasUserAdjustedViewport {
                    fitCanvas(layout: layout, viewport: newSize)
                }
            }
            .onChange(of: graph.workflow.wfID) { _, _ in
                hasUserAdjustedViewport = false
                fitIfNeeded(layout: layout, viewport: viewportSize)
            }
        }
        .confirmationDialog(
            "workflows.cancel_confirm.title",
            isPresented: $showCancelConfirmation,
            titleVisibility: .visible
        ) {
            Button("workflows.action.cancel", role: .destructive) {
                Task { await detail.controlWorkflow(action: "cancel") }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text(verbatim: graph.workflow.name)
        }
    }

    // MARK: - Infinite Dot Grid

    private func dotGridBackground(viewport: CGSize) -> some View {
        Canvas { context, size in
            let rawStep = 24.0 * zoom
            let step = rawStep < 14.0 ? rawStep * 2.0 : rawStep
            guard step >= 8.0 else { return }

            let offsetX = pan.width.truncatingRemainder(dividingBy: step)
            let offsetY = pan.height.truncatingRemainder(dividingBy: step)
            let startX = offsetX < 0 ? offsetX + step : offsetX
            let startY = offsetY < 0 ? offsetY + step : offsetY

            let dotRadius: CGFloat = zoom >= 0.8 ? 1.1 : 0.9
            let dotColor = colorScheme == .dark
                ? Color.white.opacity(0.09)
                : Color.black.opacity(0.11)

            var y = startY
            while y <= size.height {
                var x = startX
                while x <= size.width {
                    let rect = CGRect(
                        x: x - dotRadius,
                        y: y - dotRadius,
                        width: dotRadius * 2,
                        height: dotRadius * 2
                    )
                    context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                    x += step
                }
                y += step
            }
        }
    }

    // MARK: - Floating Liquid Glass HUD

    private var workflowHeaderHUD: some View {
        let run = graph.workflow
        let dotColor = MacWorkflowFormatting.statusColor(run.status, counts: run.counts)
        let statusTextColor = MacWorkflowFormatting.statusTextColor(run.status, counts: run.counts, colorScheme: colorScheme)
        let statusTint = MacWorkflowFormatting.statusTintBackground(run.status, counts: run.counts, colorScheme: colorScheme)
        let folderName = run.cwd.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).lastPathComponent }

        return ViewThatFits(in: .horizontal) {
            // 1. Wide layout: full name + status + folder + metrics + action
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    identityPill(
                        run: run,
                        dotColor: dotColor,
                        statusTextColor: statusTextColor,
                        statusTint: statusTint,
                        folderName: folderName,
                        fixNameWidth: true
                    )
                    Spacer(minLength: 8)
                    metricsPill(run: run)
                    runActionButton(run: run)
                }
            }

            // 2. Standard layout: drop folder chip, keep name readable on one row
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    identityPill(
                        run: run,
                        dotColor: dotColor,
                        statusTextColor: statusTextColor,
                        statusTint: statusTint,
                        folderName: nil,
                        fixNameWidth: false,
                        minNameWidth: 120
                    )
                    Spacer(minLength: 8)
                    metricsPill(run: run)
                    runActionButton(run: run)
                }
            }

            // 3. Narrow layout: two tidy rows so action button and metrics never clip off-canvas
            GlassEffectContainer(spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        identityPill(
                            run: run,
                            dotColor: dotColor,
                            statusTextColor: statusTextColor,
                            statusTint: statusTint,
                            folderName: nil,
                            fixNameWidth: false,
                            minNameWidth: 0
                        )
                        Spacer(minLength: 6)
                        runActionButton(run: run)
                    }
                    metricsPill(run: run)
                }
            }
        }
    }

    private func identityPill(
        run: WorkflowRunSummary,
        dotColor: Color,
        statusTextColor: Color,
        statusTint: Color,
        folderName: String?,
        fixNameWidth: Bool,
        minNameWidth: CGFloat = 0
    ) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
            Text(verbatim: run.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: fixNameWidth, vertical: false)
                .frame(minWidth: minNameWidth > 0 ? minNameWidth : nil, alignment: .leading)
            Text(verbatim: MacWorkflowFormatting.localizedStatusText(run.status))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(statusTextColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(statusTint, in: Capsule())
                .fixedSize()
            if let folderName {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                    Text(verbatim: folderName)
                        .lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize()
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .glassEffect(reduceTransparency ? .identity : .regular, in: Capsule())
        .background(
            reduceTransparency ? AnyShapeStyle(MacWorkflowFormatting.cardSurface(colorScheme: colorScheme)) : AnyShapeStyle(.clear),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                reduceTransparency ? MacWorkflowFormatting.cardStroke(colorScheme: colorScheme) : .clear,
                lineWidth: 0.5
            )
        )
    }

    private func metricsPill(run: WorkflowRunSummary) -> some View {
        HStack(spacing: 9) {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 11))
                Text(verbatim: "\(run.counts.completed)/\(run.counts.total)")
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()

            if run.counts.waitingInput > 0 {
                HStack(spacing: 3.5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                    Text(verbatim: "\(run.counts.waitingInput)")
                }
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(MacWorkflowFormatting.waitingTextColor(colorScheme: colorScheme))
                .fixedSize()
            }
            if run.counts.failed > 0 {
                HStack(spacing: 3.5) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 10.5))
                    Text(verbatim: "\(run.counts.failed)")
                }
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.danger)
                .fixedSize()
            }
            if let elapsed = MacWorkflowFormatting.durationText(milliseconds: run.elapsedMs) {
                Text(verbatim: elapsed)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .glassEffect(reduceTransparency ? .identity : .regular, in: Capsule())
        .background(
            reduceTransparency ? AnyShapeStyle(MacWorkflowFormatting.cardSurface(colorScheme: colorScheme)) : AnyShapeStyle(.clear),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                reduceTransparency ? MacWorkflowFormatting.cardStroke(colorScheme: colorScheme) : .clear,
                lineWidth: 0.5
            )
        )
        .fixedSize()
    }

    @ViewBuilder
    private func runActionButton(run: WorkflowRunSummary) -> some View {
        if !isReadonly {
            if run.isActive {
                Button("workflows.action.cancel") {
                    showCancelConfirmation = true
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .fixedSize()
            } else if run.status == "paused" || run.status == "interrupted" || run.status == "failed" || run.status == "blocked" || run.status == "cancelled" {
                Button("workflows.action.resume") {
                    Task { await detail.controlWorkflow(action: "resume") }
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(Palette.accent)
                .controlSize(.regular)
                .fixedSize()
            }
        }
    }

    // MARK: - World Layer

    @ViewBuilder
    private func worldLayer(layout: WorkflowGraphLayout.Result) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.bands) { band in
                phaseBandView(band)
            }

            ForEach(layout.clusterContainers) { container in
                clusterContainerView(container)
            }

            edgesCanvas(layout: layout)
                .frame(width: layout.contentSize.width, height: layout.contentSize.height)
                .allowsHitTesting(false)

            ForEach(layout.items) { item in
                itemView(item)
                    .frame(width: item.frame.width, height: item.frame.height)
                    .offset(x: item.frame.minX, y: item.frame.minY)
            }

            portsCanvas(layout: layout)
                .frame(width: layout.contentSize.width, height: layout.contentSize.height)
                .allowsHitTesting(false)
        }
    }

    private func edgesCanvas(layout: WorkflowGraphLayout.Result) -> some View {
        return Canvas { context, _ in
            // Draw all curves and target arrowheads below node cards.
            for edge in layout.edges {
                let color = edgeColor(for: edge)
                let lineWidth: CGFloat = edge.isActive ? 2.2 : 1.6
                let targetStop = CGPoint(x: edge.to.x, y: edge.to.y - 5.5)

                var path = Path()
                path.move(to: edge.from)
                let dx = abs(edge.to.x - edge.from.x)
                let dySpan = max(0, targetStop.y - edge.from.y)
                if dx < 1.5 {
                    path.addLine(to: targetStop)
                } else {
                    // Keep control points monotonically descending (<= 0.5 * dySpan) so short fan-outs never invert.
                    let ctrlDy = dySpan * 0.5
                    let c1 = CGPoint(x: edge.from.x, y: edge.from.y + ctrlDy)
                    let c2 = CGPoint(x: targetStop.x, y: targetStop.y - ctrlDy)
                    path.addCurve(to: targetStop, control1: c1, control2: c2)
                }

                let style = edge.isDashed
                    ? StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [5, 4])
                    : StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                context.stroke(path, with: .color(color), style: style)

                // Crisp downward-pointing filled arrowhead stopping cleanly at target border
                var arrow = Path()
                arrow.move(to: CGPoint(x: edge.to.x, y: edge.to.y - 1))
                arrow.addLine(to: CGPoint(x: edge.to.x - 4.2, y: edge.to.y - 7.5))
                arrow.addLine(to: CGPoint(x: edge.to.x + 4.2, y: edge.to.y - 7.5))
                arrow.closeSubpath()
                context.fill(arrow, with: .color(color))
            }
        }
    }

    /// Draw deduplicated source port dots above cards so card fills never clip port rings in half.
    private func portsCanvas(layout: WorkflowGraphLayout.Result) -> some View {
        let canvasBg = MacWorkflowFormatting.canvasBackground(colorScheme: colorScheme)
        return Canvas { context, _ in
            var drawnPorts: [(point: CGPoint, color: Color, active: Bool)] = []
            for edge in layout.edges {
                if let idx = drawnPorts.firstIndex(where: { abs($0.point.x - edge.from.x) < 1 && abs($0.point.y - edge.from.y) < 1 }) {
                    if edge.isActive {
                        drawnPorts[idx] = (edge.from, edgeColor(for: edge), true)
                    }
                } else {
                    drawnPorts.append((edge.from, edgeColor(for: edge), edge.isActive))
                }
            }
            for port in drawnPorts {
                let portRect = CGRect(x: port.point.x - 3.5, y: port.point.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: portRect), with: .color(canvasBg))
                context.stroke(Path(ellipseIn: portRect), with: .color(port.color), lineWidth: 1.5)
                if port.active {
                    let coreRect = CGRect(x: port.point.x - 1.5, y: port.point.y - 1.5, width: 3, height: 3)
                    context.fill(Path(ellipseIn: coreRect), with: .color(port.color))
                }
            }
        }
    }

    private func edgeColor(for edge: WorkflowGraphLayout.LayoutEdge) -> Color {
        switch edge.status {
        case "running", "cancelling":
            return Palette.accent
        case "waiting_input", "waiting":
            return Palette.attentionWaiting
        case "failed", "blocked":
            return Palette.danger.opacity(0.8)
        case "completed":
            return Palette.accent.opacity(colorScheme == .dark ? 0.55 : 0.45)
        default:
            return Color.secondary.opacity(colorScheme == .dark ? 0.36 : 0.32)
        }
    }

    private func phaseBandView(_ band: WorkflowGraphLayout.PhaseBand) -> some View {
        let isRunning = band.status == "running" || band.status == "cancelling"
        let bandBg = colorScheme == .dark
            ? Color(red: 0.122, green: 0.129, blue: 0.141).opacity(0.86)
            : Color.white.opacity(0.65)
        let headerBg: Color = {
            if isRunning { return Palette.accent.opacity(colorScheme == .dark ? 0.08 : 0.055) }
            return Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.024)
        }()
        let borderColor: Color = {
            if isRunning { return Palette.accent.opacity(colorScheme == .dark ? 0.38 : 0.30) }
            return colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
        }()
        let parsed = parsePhaseTitle(band.title)
        let statusColor = MacWorkflowFormatting.statusColor(band.status)
        let statusTextColor = MacWorkflowFormatting.statusTextColor(band.status, colorScheme: colorScheme)
        let statusBg = MacWorkflowFormatting.statusTintBackground(band.status, colorScheme: colorScheme)

        return VStack(spacing: 0) {
            // Dedicated top stage header strip (edges never cross this zone)
            HStack(spacing: 8) {
                if let index = parsed.index {
                    Text(verbatim: index)
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(statusTextColor)
                        .frame(width: 20, height: 20)
                        .background(statusBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                }

                Text(verbatim: parsed.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                    Text(verbatim: MacWorkflowFormatting.localizedStatusText(band.status))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(statusTextColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(statusBg, in: Capsule())
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .frame(height: WorkflowGraphLayout.bandHeaderHeight)
            .background(headerBg)

            Divider()
                .opacity(0.45)

            Spacer(minLength: 0)
        }
        .frame(width: band.frame.width, height: band.frame.height)
        .background(bandBg)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isRunning ? 1.2 : 1.0)
        )
        .offset(x: band.frame.minX, y: band.frame.minY)
        .allowsHitTesting(false)
    }

    private func clusterContainerView(_ container: WorkflowGraphLayout.ClusterContainer) -> some View {
        let fill = Palette.accent.opacity(colorScheme == .dark ? 0.05 : 0.035)
        let stroke = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.13)
        return RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(stroke, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            )
            .frame(width: container.frame.width, height: container.frame.height)
            .offset(x: container.frame.minX, y: container.frame.minY)
            .allowsHitTesting(false)
    }

    private func parsePhaseTitle(_ raw: String) -> (index: String?, name: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dotRange = trimmed.range(of: ". "),
              let number = Int(trimmed[..<dotRange.lowerBound]),
              number > 0, number < 100 else {
            return (nil, trimmed)
        }
        return (String(number), String(trimmed[dotRange.upperBound...]))
    }

    @ViewBuilder
    private func itemView(_ item: WorkflowGraphLayout.LayoutItem) -> some View {
        switch item.kind {
        case .step(let node):
            MacWorkflowNodeCard(
                node: node,
                isSelected: detail.selectedNodeID == node.nodeID,
                onSelect: {
                    Task { await detail.selectNode(node.nodeID) }
                }
            )
        case .clusterCollapsed(let cluster):
            if cluster.children.isEmpty {
                MacWorkflowEmptyClusterCard(
                    cluster: cluster,
                    isSelected: detail.selectedNodeID == cluster.groupNode.nodeID,
                    onSelect: {
                        Task { await detail.selectNode(cluster.groupNode.nodeID) }
                    }
                )
            } else {
                MacWorkflowClusterCard(
                    cluster: cluster,
                    selectedNodeID: detail.selectedNodeID,
                    onToggle: {
                        detail.toggleCluster(groupID: cluster.groupNode.nodeID, isCurrentlyCollapsed: true)
                    },
                    onSelectNode: { nodeID in
                        Task { await detail.selectNode(nodeID) }
                    }
                )
            }
        case .clusterExpandedHeader(let cluster):
            MacWorkflowClusterHeaderCard(
                cluster: cluster,
                isSelected: detail.selectedNodeID == cluster.groupNode.nodeID,
                onSelect: {
                    Task { await detail.selectNode(cluster.groupNode.nodeID) }
                },
                onCollapse: {
                    detail.toggleCluster(groupID: cluster.groupNode.nodeID, isCurrentlyCollapsed: false)
                }
            )
        }
    }

    // MARK: - Bottom-Right Liquid Glass Zoom Pill

    private func zoomControlPill(layout: WorkflowGraphLayout.Result, viewport: CGSize) -> some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 2) {
                Button {
                    hasUserAdjustedViewport = true
                    zoom = max(Self.minZoom, zoom - 0.15)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(zoom <= Self.minZoom + 0.01)
                .help(Text("workflows.zoom.out"))
                .accessibilityLabel(Text("workflows.zoom.out"))

                Button {
                    hasUserAdjustedViewport = true
                    zoom = 1.0
                    centerCanvas(layout: layout, viewport: viewport, targetZoom: 1.0)
                } label: {
                    Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .frame(minWidth: 42)
                }
                .buttonStyle(.borderless)
                .help(Text("workflows.zoom.reset"))
                .accessibilityLabel(Text("workflows.zoom.reset"))

                Button {
                    hasUserAdjustedViewport = true
                    zoom = min(Self.maxZoom, zoom + 0.15)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(zoom >= Self.maxZoom - 0.01)
                .help(Text("workflows.zoom.in"))
                .accessibilityLabel(Text("workflows.zoom.in"))

                Divider()
                    .frame(height: 14)
                    .padding(.horizontal, 2)

                Button {
                    hasUserAdjustedViewport = false
                    fitCanvas(layout: layout, viewport: viewport)
                } label: {
                    Text("workflows.zoom.fit")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderless)
                .help(Text("workflows.zoom.fit_help"))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .glassEffect(reduceTransparency ? .identity : .regular.interactive(), in: Capsule())
            .background(
                reduceTransparency ? AnyShapeStyle(MacWorkflowFormatting.cardSurface(colorScheme: colorScheme)) : AnyShapeStyle(.clear),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    reduceTransparency ? MacWorkflowFormatting.cardStroke(colorScheme: colorScheme) : .clear,
                    lineWidth: 0.5
                )
            )
        }
    }

    // MARK: - Viewport Fit

    private func fitIfNeeded(layout: WorkflowGraphLayout.Result, viewport: CGSize) {
        guard viewport.width > 40, viewport.height > 40 else { return }
        guard fittedWorkflowID != graph.workflow.wfID else { return }
        fittedWorkflowID = graph.workflow.wfID
        fitCanvas(layout: layout, viewport: viewport)
    }

    private func fitCanvas(layout: WorkflowGraphLayout.Result, viewport: CGSize) {
        guard viewport.width > 40, viewport.height > 40 else { return }
        let usableHeight = max(120, viewport.height - topHUDClearance - 24)
        let fitW = (viewport.width - 44) / max(layout.contentSize.width, 1)
        let fitH = usableHeight / max(layout.contentSize.height, 1)
        let targetZoom = min(1.0, max(Self.minZoom, min(fitW, fitH)))
        zoom = targetZoom
        centerCanvas(layout: layout, viewport: viewport, targetZoom: targetZoom)
    }

    private func centerCanvas(layout: WorkflowGraphLayout.Result, viewport: CGSize, targetZoom: CGFloat) {
        let scaledW = layout.contentSize.width * targetZoom
        let scaledH = layout.contentSize.height * targetZoom
        let x = max(20, (viewport.width - scaledW) / 2)
        let usableTop = topHUDClearance
        let availableH = max(0, viewport.height - usableTop)
        let y = scaledH < availableH ? usableTop + (availableH - scaledH) / 2 : usableTop + 12
        pan = CGSize(width: x, height: y)
    }
}

// MARK: - Step Node Card

private struct MacWorkflowNodeCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var appModel
    let node: WorkflowNodeSummary
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    private var visibleRuntime: String? {
        guard let runtime = node.effectiveRuntime,
              appModel.connectedRuntimes.contains(where: { $0.id.lowercased() == runtime.lowercased() }) else { return nil }
        return runtime
    }

    var body: some View {
        let cardBg = MacWorkflowFormatting.cardSurface(colorScheme: colorScheme)
        let selectedFill = isSelected
            ? Palette.accent.opacity(colorScheme == .dark ? 0.10 : 0.045)
            : Color.clear
        let shadowColor = isSelected
            ? Palette.accent.opacity(colorScheme == .dark ? 0.30 : 0.22)
            : Color.black.opacity(colorScheme == .dark ? 0.30 : 0.06)

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    nodeBadge
                    Text(verbatim: node.role)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .labelColor))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Circle()
                        .fill(MacWorkflowFormatting.statusColor(node.status))
                        .frame(width: 7.5, height: 7.5)
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    Text(verbatim: visibleRuntime == nil && node.effectiveRuntime != nil
                         ? (node.requested?.capability ?? node.kind) : node.effectiveTargetLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if node.degraded, let runtime = visibleRuntime {
                        Text(verbatim: "↪ \(Palette.runtimeDisplayName(runtime))")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MacWorkflowFormatting.waitingTextColor(colorScheme: colorScheme))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Palette.attentionWaiting.opacity(colorScheme == .dark ? 0.18 : 0.14), in: Capsule())
                            .fixedSize()
                    }

                    Spacer(minLength: 4)

                    if let dur = MacWorkflowFormatting.durationText(milliseconds: node.durationMs) {
                        Text(verbatim: dur)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }

                if let err = node.error {
                    Text(verbatim: err.message)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.danger)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, 4)
                } else if let note = node.progressNote, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.top, 4)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .fill(cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .fill(selectedFill)
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isSelected ? 2.0 : 1.0)
            )
            .shadow(color: shadowColor, radius: isSelected ? 7 : 4, y: isSelected ? 2 : 1.5)
        }
        .buttonStyle(.plain)
        .onHover { hovering in isHovered = hovering }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: node.role))
        .accessibilityValue(Text(verbatim: MacWorkflowFormatting.localizedStatusText(node.status)))
    }

    private var borderColor: Color {
        if isSelected { return Palette.accent }
        switch node.status {
        case "waiting_input", "waiting":
            return Palette.attentionWaiting.opacity(0.65)
        case "failed", "blocked":
            return Palette.danger.opacity(0.65)
        case "running", "cancelling":
            return Palette.accent.opacity(0.50)
        default:
            if isHovered {
                return colorScheme == .dark ? Color.white.opacity(0.24) : Color.black.opacity(0.18)
            }
            return MacWorkflowFormatting.cardStroke(colorScheme: colorScheme)
        }
    }

    @ViewBuilder
    private var nodeBadge: some View {
        if node.kind == "agent", let runtime = visibleRuntime {
            RuntimeBadge(runtimeID: runtime, size: 22)
        } else {
            let symbol = switch node.kind {
            case "shell": "terminal"
            case "llm": "sparkles"
            default: "cpu"
            }
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(.secondarySystemFill))
                .frame(width: 22, height: 22)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
        }
    }
}

// MARK: - Empty Group Compact Card

private struct MacWorkflowEmptyClusterCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let cluster: WorkflowGraphLayout.ClusterItem
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .frame(width: 22, height: 22)
                    .overlay {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }

                Text(verbatim: cluster.groupNode.role)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text("workflows.cluster.empty_steps")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                MacWorkflowFormatting.cardSurface(colorScheme: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(
                        isSelected ? Palette.accent : MacWorkflowFormatting.cardStroke(colorScheme: colorScheme),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 4, y: 1.5)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: cluster.groupNode.role))
    }
}

// MARK: - Fan-Out Cluster Card (12-col Prioritized Matrix)

private struct MacWorkflowClusterCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let cluster: WorkflowGraphLayout.ClusterItem
    let selectedNodeID: String?
    let onToggle: () -> Void
    let onSelectNode: (String) -> Void

    private var isSelected: Bool {
        selectedNodeID == cluster.groupNode.nodeID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button {
                    onSelectNode(cluster.groupNode.nodeID)
                } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                            .frame(width: 22, height: 22)
                            .overlay {
                                Image(systemName: "square.stack.3d.up.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.accent)
                            }
                        Text(verbatim: cluster.groupNode.role)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button(action: onToggle) {
                    Label("workflows.cluster.expand", systemImage: "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }

            HStack(spacing: 8) {
                if cluster.counts.completed > 0 {
                    summaryChip(
                        text: Text("workflows.cluster.count.done \(cluster.counts.completed)"),
                        dot: Palette.accent,
                        foreground: .secondary
                    )
                }
                if cluster.counts.running > 0 {
                    summaryChip(
                        text: Text("workflows.cluster.count.running \(cluster.counts.running)"),
                        dot: Palette.attentionWorking,
                        foreground: Palette.sessionProject()
                    )
                }
                if cluster.counts.waitingInput > 0 {
                    summaryChip(
                        text: Text("workflows.cluster.count.waiting \(cluster.counts.waitingInput)"),
                        dot: Palette.attentionWaiting,
                        foreground: MacWorkflowFormatting.waitingTextColor(colorScheme: colorScheme)
                    )
                }
                if cluster.counts.failed > 0 {
                    summaryChip(
                        text: Text("workflows.cluster.count.failed \(cluster.counts.failed)"),
                        dot: Palette.danger,
                        foreground: Palette.danger
                    )
                }
                if cluster.counts.queued > 0 {
                    summaryChip(
                        text: Text("workflows.cluster.count.queued \(cluster.counts.queued)"),
                        dot: Color.secondary.opacity(0.45),
                        foreground: .secondary
                    )
                }
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .lineLimit(1)

            // Prioritized 12-column status matrix (waiting & failed lead; 24 nodes = exact 12×2 rows).
            let previewNodes = Array(cluster.matrixChildren.prefix(36))
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(21), spacing: 5.5), count: 12),
                alignment: .leading,
                spacing: 5.5
            ) {
                ForEach(previewNodes) { child in
                    let isTileSelected = selectedNodeID == child.nodeID
                    Button {
                        onSelectNode(child.nodeID)
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(tileFill(for: child.status))
                            if child.status == "waiting_input" || child.status == "waiting" {
                                Image(systemName: "exclamationmark")
                                    .font(.system(size: 9.5, weight: .heavy))
                                    .foregroundStyle(Color.black.opacity(0.8))
                            } else if child.status == "failed" || child.status == "blocked" {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .heavy))
                                    .foregroundStyle(Color.white)
                            }
                        }
                        .frame(width: 21, height: 21)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(
                                    isTileSelected ? Color.primary : tileBorder(for: child.status),
                                    lineWidth: isTileSelected ? 2 : 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(Text(verbatim: "\(child.role) · \(MacWorkflowFormatting.localizedStatusText(child.status))"))
                    .accessibilityLabel(Text(verbatim: child.role))
                    .accessibilityValue(Text(verbatim: MacWorkflowFormatting.localizedStatusText(child.status)))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            MacWorkflowFormatting.cardSurface(colorScheme: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    isSelected ? Palette.accent : MacWorkflowFormatting.cardStroke(colorScheme: colorScheme),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .shadow(
            color: isSelected
                ? Palette.accent.opacity(0.22)
                : Color.black.opacity(colorScheme == .dark ? 0.30 : 0.06),
            radius: isSelected ? 7 : 5,
            y: 2
        )
    }

    private func summaryChip(text: Text, dot: Color, foreground: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(dot)
                .frame(width: 6, height: 6)
            text
                .foregroundStyle(foreground)
                .fixedSize()
        }
    }

    private func tileFill(for status: String) -> Color {
        switch status {
        case "waiting_input", "waiting":
            return Palette.attentionWaiting
        case "failed", "blocked":
            return Palette.danger
        case "running", "cancelling":
            return Palette.attentionWorking
        case "completed":
            return Palette.accent.opacity(colorScheme == .dark ? 0.85 : 0.78)
        default:
            return Color.secondary.opacity(colorScheme == .dark ? 0.28 : 0.22)
        }
    }

    private func tileBorder(for status: String) -> Color {
        switch status {
        case "waiting_input", "waiting":
            return Color.black.opacity(0.18)
        case "failed", "blocked":
            return Color.black.opacity(0.15)
        default:
            return Color.primary.opacity(0.08)
        }
    }
}

private struct MacWorkflowClusterHeaderCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let cluster: WorkflowGraphLayout.ClusterItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onCollapse: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Palette.accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        .frame(width: 22, height: 22)
                        .overlay {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.accent)
                        }
                    Text(verbatim: cluster.groupNode.role)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(verbatim: "\(cluster.counts.completed)/\(cluster.counts.total)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            Button(action: onCollapse) {
                Label("workflows.cluster.collapse", systemImage: "chevron.up")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            MacWorkflowFormatting.cardSurface(colorScheme: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    isSelected ? Palette.accent : MacWorkflowFormatting.cardStroke(colorScheme: colorScheme),
                    lineWidth: isSelected ? 2 : 1
                )
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.04), radius: 3, y: 1)
    }
}

/// Captures trackpad two-finger scroll (pan) and pinch magnification without
/// interfering with card clicks or stealing focus.
private struct MacWorkflowViewportGesture: NSViewRepresentable {
    var onScroll: (CGFloat, CGFloat) -> Void
    var onMagnify: (CGFloat) -> Void

    func makeNSView(context: Context) -> GestureOverlayNSView {
        let view = GestureOverlayNSView()
        view.onScroll = onScroll
        view.onMagnify = onMagnify
        return view
    }

    func updateNSView(_ nsView: GestureOverlayNSView, context: Context) {
        nsView.onScroll = onScroll
        nsView.onMagnify = onMagnify
    }

    final class GestureOverlayNSView: NSView {
        var onScroll: ((CGFloat, CGFloat) -> Void)?
        var onMagnify: ((CGFloat) -> Void)?
        private var scrollMonitor: Any?
        private var magnifyMonitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitors()
            guard window != nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.isPointInside(event.locationInWindow, eventWindow: event.window) else {
                    return event
                }
                self.onScroll?(event.scrollingDeltaX, event.scrollingDeltaY)
                return nil
            }
            magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
                guard let self, self.isPointInside(event.locationInWindow, eventWindow: event.window) else {
                    return event
                }
                self.onMagnify?(event.magnification)
                return nil
            }
        }

        private func isPointInside(_ windowPoint: NSPoint, eventWindow: NSWindow?) -> Bool {
            guard !isHiddenOrHasHiddenAncestor, let window, window === eventWindow,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
            let local = convert(windowPoint, from: nil)
            return bounds.contains(local)
        }

        private func removeMonitors() {
            if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
            if let magnifyMonitor { NSEvent.removeMonitor(magnifyMonitor) }
            scrollMonitor = nil
            magnifyMonitor = nil
        }

        isolated deinit {
            removeMonitors()
        }
    }
}
