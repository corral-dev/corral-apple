import CoreGraphics
import Foundation

/// Deterministic top-to-bottom layered layout for `WorkflowGraphSnapshot`, with
/// collapsible compound cluster cards for high-concurrency `parallel` / `pipeline` batches.
nonisolated enum WorkflowGraphLayout {
    static let defaultAutoCollapseThreshold = 4

    static let canvasPadding: CGFloat = 40
    static let bandPaddingX: CGFloat = 24
    static let bandHeaderHeight: CGFloat = 38
    static let bandHeaderBodyGap: CGFloat = 16
    static let bandBottomPadding: CGFloat = 20
    static let bandSpacingY: CGFloat = 38

    static let nodeSize = CGSize(width: 260, height: 92)
    static let clusterSize = CGSize(width: 348, height: 132)
    static let emptyClusterSize = CGSize(width: 260, height: 54)
    static let expandedHeaderHeight: CGFloat = 46
    static let expandedHeaderChildGapY: CGFloat = 34
    static let expandedContainerPaddingX: CGFloat = 14
    static let expandedContainerPaddingTop: CGFloat = 8
    static let expandedContainerPaddingBottom: CGFloat = 14
    static let nodeSpacingX: CGFloat = 24
    static let nodeSpacingY: CGFloat = 26
    static let expandedRowSpacingY: CGFloat = 16
    static let maxExpandedGridColumns = 3

    struct PhaseBand: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let status: String
        let frame: CGRect
    }

    struct ClusterContainer: Sendable, Equatable, Identifiable {
        let id: String
        let status: String
        let frame: CGRect
    }

    struct ClusterItem: Sendable, Equatable {
        let groupNode: WorkflowNodeSummary
        let children: [WorkflowNodeSummary]
        let counts: WorkflowCounts
        /// Children sorted with `waiting_input`, `blocked`, and `failed` first for the mini status matrix.
        let matrixChildren: [WorkflowNodeSummary]
    }

    enum ItemKind: Sendable, Equatable {
        case step(WorkflowNodeSummary)
        case clusterCollapsed(ClusterItem)
        case clusterExpandedHeader(ClusterItem)
    }

    struct LayoutItem: Sendable, Equatable, Identifiable {
        let id: String
        let phaseID: String?
        let frame: CGRect
        let kind: ItemKind
    }

    struct LayoutEdge: Sendable, Equatable, Identifiable {
        let id: String
        let from: CGPoint
        let to: CGPoint
        let isActive: Bool
        let isDashed: Bool
        let status: String

        init(
            id: String,
            from: CGPoint,
            to: CGPoint,
            isActive: Bool,
            isDashed: Bool,
            status: String = "queued"
        ) {
            self.id = id
            self.from = from
            self.to = to
            self.isActive = isActive
            self.isDashed = isDashed
            self.status = status
        }
    }

    struct Result: Sendable, Equatable {
        let bands: [PhaseBand]
        let clusterContainers: [ClusterContainer]
        let items: [LayoutItem]
        let edges: [LayoutEdge]
        let contentSize: CGSize
    }

    static func statusPriority(_ status: String) -> Int {
        switch status {
        case "waiting_input": 0
        case "blocked": 1
        case "failed": 2
        case "cancelling": 3
        case "running": 4
        case "queued": 5
        case "cancelled": 6
        case "completed": 7
        default: 8
        }
    }

    static func summarizeCounts(for children: [WorkflowNodeSummary]) -> WorkflowCounts {
        var counts = WorkflowCounts(total: children.count)
        for child in children {
            switch child.status {
            case "queued": counts.queued += 1
            case "running", "cancelling": counts.running += 1
            case "waiting_input", "waiting": counts.waitingInput += 1
            case "blocked": counts.blocked += 1
            case "completed": counts.completed += 1
            case "failed": counts.failed += 1
            case "cancelled": counts.cancelled += 1
            default: break
            }
        }
        return counts
    }

    static func isGroupCollapsed(
        nodeID: String,
        childCount: Int,
        expandedGroupIDs: Set<String>,
        collapsedGroupIDs: Set<String>
    ) -> Bool {
        if expandedGroupIDs.contains(nodeID) { return false }
        if collapsedGroupIDs.contains(nodeID) { return true }
        return childCount >= defaultAutoCollapseThreshold
    }

    static func compute(
        snapshot: WorkflowGraphSnapshot,
        expandedGroupIDs: Set<String> = [],
        collapsedGroupIDs: Set<String> = []
    ) -> Result {
        let nodes = snapshot.nodes
        if nodes.isEmpty {
            return Result(
                bands: [],
                clusterContainers: [],
                items: [],
                edges: [],
                contentSize: CGSize(width: 480, height: 320)
            )
        }

        let rawPhases = nodes.filter { $0.nodeType == "phase" }
        var parentByID: [String: String] = [:]
        for node in nodes {
            if let parentID = node.parentID, !parentID.isEmpty {
                parentByID[node.nodeID] = parentID
            }
        }
        let phaseIDSet = Set(rawPhases.map(\.nodeID))
        func ancestorPhaseID(for nodeID: String) -> String? {
            var current: String? = nodeID
            var hops = 0
            while let cur = current, hops < 16 {
                if phaseIDSet.contains(cur) { return cur }
                current = parentByID[cur]
                hops += 1
            }
            return nil
        }

        let phases: [WorkflowNodeSummary]
        if rawPhases.count <= 1 {
            phases = rawPhases
        } else {
            let phaseByID = Dictionary(uniqueKeysWithValues: rawPhases.map { ($0.nodeID, $0) })
            let indexByID = Dictionary(uniqueKeysWithValues: rawPhases.enumerated().map { ($0.element.nodeID, $0.offset) })
            var adj: [String: Set<String>] = [:]
            var inDegree: [String: Int] = Dictionary(uniqueKeysWithValues: rawPhases.map { ($0.nodeID, 0) })

            for edge in snapshot.edges {
                guard let fromPhase = ancestorPhaseID(for: edge.from),
                      let toPhase = ancestorPhaseID(for: edge.to),
                      fromPhase != toPhase
                else { continue }
                if adj[fromPhase, default: []].insert(toPhase).inserted {
                    inDegree[toPhase, default: 0] += 1
                }
            }

            func sortTieBreak(_ a: String, _ b: String) -> Bool {
                let na = phaseByID[a]
                let nb = phaseByID[b]
                let ta = na?.startedAt ?? Double.greatestFiniteMagnitude
                let tb = nb?.startedAt ?? Double.greatestFiniteMagnitude
                if ta != tb { return ta < tb }
                return (indexByID[a] ?? 0) < (indexByID[b] ?? 0)
            }

            var ready = rawPhases.map(\.nodeID).filter { (inDegree[$0] ?? 0) == 0 }.sorted(by: sortTieBreak)
            var orderedIDs: [String] = []
            while !ready.isEmpty {
                let nextID = ready.removeFirst()
                orderedIDs.append(nextID)
                for dst in adj[nextID] ?? [] {
                    let updated = (inDegree[dst] ?? 0) - 1
                    inDegree[dst] = updated
                    if updated == 0 {
                        ready.append(dst)
                    }
                }
                ready.sort(by: sortTieBreak)
            }
            if orderedIDs.count < rawPhases.count {
                let seen = Set(orderedIDs)
                let remaining = rawPhases.map(\.nodeID).filter { !seen.contains($0) }.sorted(by: sortTieBreak)
                orderedIDs.append(contentsOf: remaining)
            }
            phases = orderedIDs.compactMap { phaseByID[$0] }
        }
        var childrenByParent: [String: [WorkflowNodeSummary]] = [:]
        var rootNodes: [WorkflowNodeSummary] = []

        for node in nodes where node.nodeType != "phase" {
            if let parentID = node.parentID, !parentID.isEmpty {
                childrenByParent[parentID, default: []].append(node)
            } else {
                rootNodes.append(node)
            }
        }

        struct RawSection {
            let id: String
            let title: String?
            let status: String
            let directNodes: [WorkflowNodeSummary]
        }

        var rawSections: [RawSection] = []
        if phases.isEmpty {
            rawSections.append(RawSection(
                id: "__root__",
                title: nil,
                status: snapshot.workflow.status,
                directNodes: rootNodes
            ))
        } else {
            if !rootNodes.isEmpty {
                rawSections.append(RawSection(
                    id: "__root__",
                    title: nil,
                    status: snapshot.workflow.status,
                    directNodes: rootNodes
                ))
            }
            for phase in phases {
                rawSections.append(RawSection(
                    id: phase.nodeID,
                    title: phase.role,
                    status: phase.status,
                    directNodes: childrenByParent[phase.nodeID] ?? []
                ))
            }
        }

        struct BuiltElement {
            let id: String
            let itemKind: ItemKind
            let localRect: CGRect
            let centerOffsetX: CGFloat
            let connectFromID: String?
            let isExpandedChild: Bool
            let status: String
            let isActive: Bool
        }

        struct BuiltContainer {
            let id: String
            let status: String
            let width: CGFloat
            let minY: CGFloat
            let height: CGFloat
        }

        struct BuiltSection {
            let raw: RawSection
            let elements: [BuiltElement]
            let containers: [BuiltContainer]
            let contentWidth: CGFloat
            let contentHeight: CGFloat
        }

        var builtSections: [BuiltSection] = []
        var maxSectionContentWidth: CGFloat = nodeSize.width

        for section in rawSections {
            var elements: [BuiltElement] = []
            var containers: [BuiltContainer] = []
            var localY: CGFloat = 0
            var sectionMaxW: CGFloat = nodeSize.width

            for node in section.directNodes {
                if node.nodeType == "group" {
                    let groupChildren = childrenByParent[node.nodeID] ?? []
                    let counts = summarizeCounts(for: groupChildren)
                    let matrix = groupChildren.sorted { lhs, rhs in
                        let lp = statusPriority(lhs.status)
                        let rp = statusPriority(rhs.status)
                        if lp != rp { return lp < rp }
                        return lhs.nodeID < rhs.nodeID
                    }
                    let cluster = ClusterItem(
                        groupNode: node,
                        children: groupChildren,
                        counts: counts,
                        matrixChildren: matrix
                    )
                    let collapsed = isGroupCollapsed(
                        nodeID: node.nodeID,
                        childCount: groupChildren.count,
                        expandedGroupIDs: expandedGroupIDs,
                        collapsedGroupIDs: collapsedGroupIDs
                    )
                    if groupChildren.isEmpty {
                        let rect = CGRect(origin: CGPoint(x: 0, y: localY), size: emptyClusterSize)
                        elements.append(BuiltElement(
                            id: node.nodeID,
                            itemKind: .clusterCollapsed(cluster),
                            localRect: rect,
                            centerOffsetX: -emptyClusterSize.width / 2,
                            connectFromID: nil,
                            isExpandedChild: false,
                            status: node.status,
                            isActive: node.status == "running" || node.status == "waiting_input"
                        ))
                        localY += emptyClusterSize.height + nodeSpacingY
                        sectionMaxW = max(sectionMaxW, emptyClusterSize.width)
                    } else if collapsed {
                        let rect = CGRect(origin: CGPoint(x: 0, y: localY), size: clusterSize)
                        elements.append(BuiltElement(
                            id: node.nodeID,
                            itemKind: .clusterCollapsed(cluster),
                            localRect: rect,
                            centerOffsetX: -clusterSize.width / 2,
                            connectFromID: nil,
                            isExpandedChild: false,
                            status: node.status,
                            isActive: node.status == "running" || node.status == "waiting_input"
                        ))
                        localY += clusterSize.height + nodeSpacingY
                        sectionMaxW = max(sectionMaxW, clusterSize.width)
                    } else {
                        let cols = max(1, min(groupChildren.count, maxExpandedGridColumns))
                        let gridW = CGFloat(cols) * nodeSize.width + CGFloat(cols - 1) * nodeSpacingX
                        let headerW = max(clusterSize.width, gridW)
                        let innerW = max(headerW, gridW)
                        let containerW = innerW + expandedContainerPaddingX * 2
                        let containerTopY = localY
                        let headerY = containerTopY + expandedContainerPaddingTop
                        let headerRect = CGRect(
                            x: (containerW - headerW) / 2,
                            y: headerY,
                            width: headerW,
                            height: expandedHeaderHeight
                        )
                        elements.append(BuiltElement(
                            id: node.nodeID,
                            itemKind: .clusterExpandedHeader(cluster),
                            localRect: headerRect,
                            centerOffsetX: -headerW / 2,
                            connectFromID: nil,
                            isExpandedChild: false,
                            status: node.status,
                            isActive: node.status == "running" || node.status == "waiting_input"
                        ))

                        let childrenTopY = headerRect.maxY + expandedHeaderChildGapY
                        let gridOriginX = (containerW - gridW) / 2
                        for (idx, child) in groupChildren.enumerated() {
                            let col = idx % cols
                            let row = idx / cols
                            let x = gridOriginX + CGFloat(col) * (nodeSize.width + nodeSpacingX)
                            let y = childrenTopY + CGFloat(row) * (nodeSize.height + expandedRowSpacingY)
                            let childRect = CGRect(x: x, y: y, width: nodeSize.width, height: nodeSize.height)
                            elements.append(BuiltElement(
                                id: child.nodeID,
                                itemKind: .step(child),
                                localRect: childRect,
                                centerOffsetX: x - containerW / 2,
                                connectFromID: node.nodeID,
                                isExpandedChild: true,
                                status: child.status,
                                isActive: child.status == "running" || child.status == "waiting_input"
                            ))
                        }
                        let totalRows = Int(ceil(Double(groupChildren.count) / Double(cols)))
                        let childrenBottomY = childrenTopY
                            + CGFloat(totalRows) * nodeSize.height
                            + CGFloat(max(0, totalRows - 1)) * expandedRowSpacingY
                        let containerHeight = (childrenBottomY - containerTopY) + expandedContainerPaddingBottom
                        containers.append(BuiltContainer(
                            id: node.nodeID,
                            status: node.status,
                            width: containerW,
                            minY: containerTopY,
                            height: containerHeight
                        ))
                        localY = containerTopY + containerHeight + nodeSpacingY
                        sectionMaxW = max(sectionMaxW, containerW)
                    }
                } else {
                    let rect = CGRect(origin: CGPoint(x: 0, y: localY), size: nodeSize)
                    elements.append(BuiltElement(
                        id: node.nodeID,
                        itemKind: .step(node),
                        localRect: rect,
                        centerOffsetX: -nodeSize.width / 2,
                        connectFromID: nil,
                        isExpandedChild: false,
                        status: node.status,
                        isActive: node.status == "running" || node.status == "waiting_input"
                    ))
                    localY += nodeSize.height + nodeSpacingY
                    sectionMaxW = max(sectionMaxW, nodeSize.width)
                }
            }

            let contentH = max(localY > 0 ? localY - nodeSpacingY : 44, 44)
            maxSectionContentWidth = max(maxSectionContentWidth, sectionMaxW)
            builtSections.append(BuiltSection(
                raw: section,
                elements: elements,
                containers: containers,
                contentWidth: sectionMaxW,
                contentHeight: contentH
            ))
        }

        let bandWidth = max(maxSectionContentWidth + bandPaddingX * 2, 420)
        let centerX = canvasPadding + bandWidth / 2
        var currentY = canvasPadding
        var bands: [PhaseBand] = []
        var clusterContainers: [ClusterContainer] = []
        var items: [LayoutItem] = []
        var frameByID: [String: CGRect] = [:]
        var containerFrameByID: [String: CGRect] = [:]
        var statusByID: [String: String] = [:]
        var activeByID: [String: Bool] = [:]
        var sectionSpineAnchors: [(id: String, topPoint: CGPoint, bottomPoint: CGPoint, status: String)] = []
        var edges: [LayoutEdge] = []

        for section in builtSections {
            let hasTitle = section.raw.title != nil
            let headerH = hasTitle ? bandHeaderHeight : 8
            let bodyTopGap: CGFloat = hasTitle ? bandHeaderBodyGap : 6
            let bodyBottomPad: CGFloat = hasTitle ? bandBottomPadding : 8
            let bandHeight = headerH + bodyTopGap + section.contentHeight + bodyBottomPad
            let bandFrame = CGRect(x: canvasPadding, y: currentY, width: bandWidth, height: bandHeight)
            if let title = section.raw.title {
                bands.append(PhaseBand(id: section.raw.id, title: title, status: section.raw.status, frame: bandFrame))
            }

            let contentOriginY = currentY + headerH + bodyTopGap

            for container in section.containers {
                let cFrame = CGRect(
                    x: centerX - container.width / 2,
                    y: contentOriginY + container.minY,
                    width: container.width,
                    height: container.height
                )
                clusterContainers.append(ClusterContainer(id: container.id, status: container.status, frame: cFrame))
                containerFrameByID[container.id] = cFrame
            }

            var topLevelIDs: [String] = []
            for element in section.elements {
                let frame = CGRect(
                    x: centerX + element.centerOffsetX,
                    y: contentOriginY + element.localRect.minY,
                    width: element.localRect.width,
                    height: element.localRect.height
                )
                let phaseID = section.raw.title != nil ? section.raw.id : nil
                items.append(LayoutItem(id: element.id, phaseID: phaseID, frame: frame, kind: element.itemKind))
                frameByID[element.id] = frame
                statusByID[element.id] = element.status
                activeByID[element.id] = element.isActive

                if !element.isExpandedChild {
                    topLevelIDs.append(element.id)
                }
                if let parentGroupID = element.connectFromID, let parentFrame = frameByID[parentGroupID] {
                    edges.append(LayoutEdge(
                        id: "group:\(parentGroupID)->\(element.id)",
                        from: CGPoint(x: parentFrame.midX, y: parentFrame.maxY),
                        to: CGPoint(x: frame.midX, y: frame.minY),
                        isActive: element.isActive,
                        isDashed: false,
                        status: element.status
                    ))
                }
            }

            if topLevelIDs.count > 1 {
                for pairIndex in 0..<(topLevelIDs.count - 1) {
                    let fromID = topLevelIDs[pairIndex]
                    let toID = topLevelIDs[pairIndex + 1]
                    if let f1 = containerFrameByID[fromID] ?? frameByID[fromID],
                       let f2 = containerFrameByID[toID] ?? frameByID[toID] {
                        let targetStatus = statusByID[toID] ?? "queued"
                        edges.append(LayoutEdge(
                            id: "seq:\(fromID)->\(toID)",
                            from: CGPoint(x: f1.midX, y: f1.maxY),
                            to: CGPoint(x: f2.midX, y: f2.minY),
                            isActive: activeByID[toID] ?? false,
                            isDashed: false,
                            status: targetStatus
                        ))
                    }
                }
            }
            if hasTitle {
                sectionSpineAnchors.append((
                    id: section.raw.id,
                    topPoint: CGPoint(x: bandFrame.midX, y: bandFrame.minY),
                    bottomPoint: CGPoint(x: bandFrame.midX, y: bandFrame.maxY),
                    status: section.raw.status
                ))
            } else if let first = topLevelIDs.first,
                      let last = topLevelIDs.last,
                      let firstFrame = containerFrameByID[first] ?? frameByID[first],
                      let lastFrame = containerFrameByID[last] ?? frameByID[last] {
                sectionSpineAnchors.append((
                    id: section.raw.id,
                    topPoint: CGPoint(x: firstFrame.midX, y: firstFrame.minY),
                    bottomPoint: CGPoint(x: lastFrame.midX, y: lastFrame.maxY),
                    status: section.raw.status
                ))
            }

            currentY += bandHeight + bandSpacingY
        }

        if sectionSpineAnchors.count > 1 {
            for idx in 0..<(sectionSpineAnchors.count - 1) {
                let fromAnchor = sectionSpineAnchors[idx]
                let toAnchor = sectionSpineAnchors[idx + 1]
                let isActive = toAnchor.status == "running" || toAnchor.status == "waiting_input"
                edges.append(LayoutEdge(
                    id: "phase:\(fromAnchor.id)->\(toAnchor.id)",
                    from: fromAnchor.bottomPoint,
                    to: toAnchor.topPoint,
                    isActive: isActive,
                    isDashed: true,
                    status: toAnchor.status
                ))
            }
        }

        let totalWidth = bandWidth + canvasPadding * 2
        let totalHeight = max(currentY - bandSpacingY + canvasPadding, 320)
        return Result(
            bands: bands,
            clusterContainers: clusterContainers,
            items: items,
            edges: edges,
            contentSize: CGSize(width: totalWidth, height: totalHeight)
        )
    }
}
