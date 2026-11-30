import Foundation
import Testing
@testable import Corral

@Suite("WorkflowGraphLayout")
struct WorkflowGraphLayoutTests {
    @Test("HostCapabilities decodes plugins map cleanly and detects workflow capability")
    func hostCapabilitiesPluginsDecoding() throws {
        let json = Data(#"{"command_receipts":true,"tool_detail":true,"plugins":{"workflow":{"version":"0.1.0","namespaces":["workflow."]}}}"#.utf8)
        let caps = try JSONDecoder().decode(HostCapabilities.self, from: json)
        #expect(caps.hasWorkflowPlugin)
        #expect(caps.plugins["workflow"]?.version == "0.1.0")

        let legacy = try JSONDecoder().decode(HostCapabilities.self, from: Data(#"{"command_receipts":true,"tool_detail":false}"#.utf8))
        #expect(!legacy.hasWorkflowPlugin)
        #expect(legacy.plugins.isEmpty)
    }

    @Test("WorkflowGraphLayout collapses >=4 fan-out groups and prioritizes waiting/failed nodes")
    func layoutCollapsesDenseClusterAndPrioritizesProblems() {
        let wf = WorkflowRunSummary(
            wfID: "wf_1",
            name: "audit",
            status: "running",
            activePhase: "2. Audit",
            cwd: "/tmp",
            counts: WorkflowCounts(total: 6, running: 1, waitingInput: 1, completed: 3, failed: 1),
            startedAt: 1,
            finishedAt: nil,
            elapsedMs: 1200,
            updatedAt: 2,
            error: nil
        )
        let nodes: [WorkflowNodeSummary] = [
            WorkflowNodeSummary(nodeID: "p1", nodeType: "phase", kind: "phase", role: "1. Prep", status: "completed"),
            WorkflowNodeSummary(nodeID: "s1", stepKey: "prep", parentID: "p1", nodeType: "step", kind: "shell", role: "Collect", status: "completed"),
            WorkflowNodeSummary(nodeID: "p2", nodeType: "phase", kind: "phase", role: "2. Audit", status: "running"),
            WorkflowNodeSummary(nodeID: "g1", parentID: "p2", nodeType: "group", kind: "parallel", role: "Workers", status: "running"),
            WorkflowNodeSummary(nodeID: "c1", parentID: "g1", nodeType: "step", kind: "agent", role: "Done 1", status: "completed"),
            WorkflowNodeSummary(nodeID: "c2", parentID: "g1", nodeType: "step", kind: "agent", role: "Wait 1", status: "waiting_input"),
            WorkflowNodeSummary(nodeID: "c3", parentID: "g1", nodeType: "step", kind: "agent", role: "Fail 1", status: "failed"),
            WorkflowNodeSummary(nodeID: "c4", parentID: "g1", nodeType: "step", kind: "agent", role: "Run 1", status: "running"),
        ]
        let snap = WorkflowGraphSnapshot(kind: "graph_snapshot", workflow: wf, nodes: nodes, edges: [], nextCursor: 1)

        let collapsedResult = WorkflowGraphLayout.compute(snapshot: snap)
        #expect(collapsedResult.bands.count == 2)
        let clusterItem = collapsedResult.items.first(where: { $0.id == "g1" })
        guard case .clusterCollapsed(let cluster)? = clusterItem?.kind else {
            Issue.record("Expected collapsed cluster for 4-child parallel group")
            return
        }
        #expect(cluster.counts.waitingInput == 1)
        #expect(cluster.counts.failed == 1)
        #expect(cluster.matrixChildren.map(\.nodeID) == ["c2", "c3", "c4", "c1"])
        #expect(collapsedResult.items.allSatisfy { !$0.id.hasPrefix("c") })

        let expandedResult = WorkflowGraphLayout.compute(snapshot: snap, expandedGroupIDs: ["g1"])
        #expect(expandedResult.items.filter { $0.id.hasPrefix("c") }.count == 4)
        #expect(expandedResult.edges.filter { $0.id.hasPrefix("group:g1->") }.count == 4)
        #expect(expandedResult.clusterContainers.count == 1)

        // Phase edges connect band-to-band outside phase header bars (no header overlap).
        let phaseEdges = expandedResult.edges.filter { $0.id.hasPrefix("phase:") }
        #expect(phaseEdges.count == 1)
        if let edge = phaseEdges.first, expandedResult.bands.count == 2 {
            #expect(edge.from.y == expandedResult.bands[0].frame.maxY)
            #expect(edge.to.y == expandedResult.bands[1].frame.minY)
        }
    }

    @Test("WorkflowGraphLayout keeps 0-child empty groups compact and routes expanded fan-out cleanly")
    func emptyGroupCompactAndNoEdgeOverlap() {
        let wf = WorkflowRunSummary(
            wfID: "wf_empty_group",
            name: "resume-run",
            status: "completed",
            activePhase: nil,
            cwd: "/tmp",
            counts: WorkflowCounts(total: 2, completed: 2),
            startedAt: 1,
            finishedAt: 2,
            elapsedMs: 1000,
            updatedAt: 2,
            error: nil
        )
        let nodes: [WorkflowNodeSummary] = [
            WorkflowNodeSummary(nodeID: "p1", nodeType: "phase", kind: "phase", role: "1. Collect", status: "completed"),
            WorkflowNodeSummary(nodeID: "g_full", parentID: "p1", nodeType: "group", kind: "parallel", role: "Dual Review", status: "completed"),
            WorkflowNodeSummary(nodeID: "c1", parentID: "g_full", nodeType: "step", kind: "agent", role: "Pi", status: "completed"),
            WorkflowNodeSummary(nodeID: "c2", parentID: "g_full", nodeType: "step", kind: "agent", role: "Codex", status: "completed"),
            WorkflowNodeSummary(nodeID: "p2", nodeType: "phase", kind: "phase", role: "2. Orphaned", status: "completed"),
            WorkflowNodeSummary(nodeID: "g_empty", parentID: "p2", nodeType: "group", kind: "parallel", role: "Empty Group", status: "completed"),
        ]
        let snap = WorkflowGraphSnapshot(kind: "graph_snapshot", workflow: wf, nodes: nodes, edges: [], nextCursor: 1)
        let result = WorkflowGraphLayout.compute(snapshot: snap)

        let emptyItem = result.items.first { $0.id == "g_empty" }
        #expect(emptyItem?.frame.size == WorkflowGraphLayout.emptyClusterSize)

        let fullContainer = result.clusterContainers.first { $0.id == "g_full" }
        #expect(fullContainer != nil)

        // Inter-phase spine edge runs strictly between bands, never across child cards.
        let phaseEdge = result.edges.first { $0.id == "phase:p1->p2" }
        #expect(phaseEdge?.from.y == result.bands[0].frame.maxY)
        #expect(phaseEdge?.to.y == result.bands[1].frame.minY)
    }

    @Test("WorkflowGraphLayout orders phases topologically from DAG edges even when timestamps or array order differ")
    func topologicalPhaseOrdering() {
        let wf = WorkflowRunSummary(
            wfID: "wf_topo",
            name: "topo",
            status: "completed",
            activePhase: "2. Review",
            cwd: "/tmp",
            counts: WorkflowCounts(total: 2, completed: 2),
            startedAt: 1,
            finishedAt: 2,
            elapsedMs: 1000,
            updatedAt: 2,
            error: nil
        )
        let nodes: [WorkflowNodeSummary] = [
            WorkflowNodeSummary(nodeID: "phase-0002", nodeType: "phase", kind: "phase", role: "2. Review", status: "completed", startedAt: 10),
            WorkflowNodeSummary(nodeID: "s2", parentID: "phase-0002", nodeType: "step", kind: "agent", role: "Review", status: "completed"),
            WorkflowNodeSummary(nodeID: "phase-0001", nodeType: "phase", kind: "phase", role: "1. Collect", status: "completed", startedAt: 50),
            WorkflowNodeSummary(nodeID: "s1", parentID: "phase-0001", nodeType: "step", kind: "shell", role: "Collect", status: "completed"),
        ]
        let edges = [WorkflowEdge(seq: 1, from: "phase-0001", to: "phase-0002", edgeKind: "sequence", createdAt: nil)]
        let snap = WorkflowGraphSnapshot(kind: "graph_snapshot", workflow: wf, nodes: nodes, edges: edges, nextCursor: 2)
        let result = WorkflowGraphLayout.compute(snapshot: snap)
        #expect(result.bands.map(\.id) == ["phase-0001", "phase-0002"])
    }

    @MainActor
    @Test("HostWorkflowCache saves and reloads per hostID")
    func cacheRoundTrip() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-wf-cache-\(UUID().uuidString)", isDirectory: true)
        let saved = HostWorkflowCache.directoryOverride
        HostWorkflowCache.directoryOverride = dir
        defer {
            HostWorkflowCache.directoryOverride = saved
            try? FileManager.default.removeItem(at: dir)
        }
        let run = WorkflowRunSummary(
            wfID: "wf_cache_1",
            name: "cached",
            status: "completed",
            activePhase: nil,
            cwd: "/tmp",
            counts: WorkflowCounts(total: 1, completed: 1),
            startedAt: 10,
            finishedAt: 12,
            elapsedMs: 2000,
            updatedAt: 12,
            error: nil
        )
        HostWorkflowCache.save(hostID: "host-abc", workflows: [run], graphsByID: [:])
        let loaded = HostWorkflowCache.load(hostID: "host-abc")
        #expect(loaded?.workflows.first?.wfID == "wf_cache_1")
    }
}
