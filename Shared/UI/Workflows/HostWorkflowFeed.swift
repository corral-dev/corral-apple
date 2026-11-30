import Foundation
import Observation

/// One host's live Workflows workspace state: cache-first hydration on frame 0,
/// `workflow.watch` + per-selected `workflow.subscribe` live deltas, and lazy
/// `workflow.step.detail` inspection.
@MainActor
@Observable
final class HostWorkflowFeed {
    let host: HostInfo
    private(set) var workflows: [WorkflowRunSummary] = [] {
        didSet { rebuildSessionIndex() }
    }
    private(set) var graphsByID: [String: WorkflowGraphSnapshot] = [:]
    private(set) var isLoading = false
    private(set) var isActive = false
    private(set) var loadError: String?
    private(set) var graphErrors: [String: String] = [:]

    @ObservationIgnored private var workflowsBySessionRef: [String: [WorkflowRunSummary]] = [:]
    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var listWatchTask: Task<Void, Never>?
    @ObservationIgnored private var graphWatches: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var graphOwners: [String: Set<UUID>] = [:]
    @ObservationIgnored private var requestRevision = 0

    init(host: HostInfo) {
        self.host = host
        loadCacheIfNeeded()
    }

    private func rebuildSessionIndex() {
        var grouped: [String: [WorkflowRunSummary]] = [:]
        for item in workflows {
            guard let ref = item.initiatorSessionRef, !ref.isEmpty else { continue }
            grouped[ref, default: []].append(item)
        }
        for key in grouped.keys {
            grouped[key]?.sort { lhs, rhs in
                if lhs.isActive != rhs.isActive { return lhs.isActive }
                if lhs.isProblem != rhs.isProblem { return lhs.isProblem }
                return (lhs.updatedAt ?? 0) > (rhs.updatedAt ?? 0)
            }
        }
        workflowsBySessionRef = grouped
    }

    /// Workflows initiated by a specific session, sorted with active/problem runs first, then newest.
    func workflows(forSessionRef sessionRef: String) -> [WorkflowRunSummary] {
        _ = workflows.count
        return workflowsBySessionRef[sessionRef] ?? []
    }

    func primaryWorkflow(forSessionRef sessionRef: String) -> WorkflowRunSummary? {
        workflows(forSessionRef: sessionRef).first
    }

    private func loadCacheIfNeeded() {
        guard let cached = HostWorkflowCache.load(hostID: host.hostID) else { return }
        workflows = cached.workflows
        graphsByID = cached.graphsByID
    }

    private var workflowClient: RemoteClient? {
        guard let appModel, appModel.connectedHostID == host.hostID,
              let client = appModel.client, client.hostCapabilities.hasWorkflowPlugin else { return nil }
        return client
    }

    func activate(appModel: AppModel) async {
        self.appModel = appModel
        guard let client = workflowClient else { return }
        guard !isActive || watchClient !== client else { return }
        isActive = true
        loadError = nil
        for watch in graphWatches.values { watch.cancel() }
        graphWatches.removeAll()
        startListWatching(client: client)
        for wfID in graphOwners.keys { startGraphWatching(client: client, wfID: wfID) }
        await refreshList(client: client, appModel: appModel)
    }

    func deactivate() {
        isActive = false
        requestRevision &+= 1
        listWatchTask?.cancel()
        listWatchTask = nil
        let oldWorkflows = Array(graphWatches.keys)
        for watch in graphWatches.values { watch.cancel() }
        graphWatches.removeAll()
        let oldClient = watchClient
        watchClient = nil
        guard let oldClient, appModel?.client === oldClient else { return }
        Task { [weak self, weak oldClient] in
            guard let oldClient else { return }
            for wfID in oldWorkflows {
                guard self?.watchClient !== oldClient else { return }
                try? await oldClient.workflowUnsubscribe(wfID: wfID)
            }
            guard self?.watchClient !== oldClient else { return }
            try? await oldClient.workflowUnwatch()
        }
    }

    func retainGraph(wfID: String, owner: UUID) {
        graphOwners[wfID, default: []].insert(owner)
        if graphWatches[wfID] == nil, let client = watchClient {
            startGraphWatching(client: client, wfID: wfID)
        }
    }

    func releaseGraph(wfID: String, owner: UUID) {
        guard graphOwners[wfID]?.remove(owner) != nil, graphOwners[wfID]?.isEmpty == true else { return }
        graphOwners[wfID] = nil
        graphWatches.removeValue(forKey: wfID)?.cancel()
        guard let client = watchClient else { return }
        Task { [weak self, weak client] in
            guard let self, let client, self.watchClient === client,
                  self.graphOwners[wfID] == nil else { return }
            try? await client.workflowUnsubscribe(wfID: wfID)
        }
    }

    func refreshGraph(wfID: String) async {
        guard let client = workflowClient else {
            graphErrors[wfID] = String(localized: "workflows.error.host_disconnected")
            return
        }
        await refreshGraph(wfID: wfID, client: client)
    }

    func loadStep(wfID: String, nodeID: String) async throws -> WorkflowStepDetail {
        #if DEBUG
        if inspectionWorkflowID == wfID, let demo = inspectionStepDetails[nodeID] { return demo }
        #endif
        guard let client = workflowClient else {
            throw RemoteCallError(
                code: WireProtocol.eInternal,
                message: String(localized: "workflows.error.host_disconnected"),
                hint: ""
            )
        }
        return try await client.workflowStepDetail(wfID: wfID, nodeID: nodeID)
    }

    func control(wfID: String, action: String, stepKey: String?) async throws {
        guard let client = workflowClient else {
            throw RemoteCallError(
                code: WireProtocol.eInternal,
                message: String(localized: "workflows.error.host_disconnected"),
                hint: ""
            )
        }
        _ = try await client.workflowControl(wfID: wfID, action: action, stepKey: stepKey)
        await refreshGraph(wfID: wfID, client: client)
    }

    private func refreshList(client: RemoteClient, appModel: AppModel) async {
        requestRevision &+= 1
        let rev = requestRevision
        isLoading = workflows.isEmpty
        defer { if rev == requestRevision { isLoading = false } }
        do {
            let response = try await client.workflowWatch(limit: 50)
            guard !Task.isCancelled, rev == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            applyWorkflowList(response.workflows)
        } catch {
            guard !Task.isCancelled, rev == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            if workflows.isEmpty {
                loadError = error.localizedDescription
            }
        }
    }

    private func applyWorkflowList(_ list: [WorkflowRunSummary]) {
        guard workflows != list else { return }
        workflows = list
        persistCache()
    }

    private struct WorkflowsEventEnvelope: Decodable {
        let d: WorkflowListResponse
    }

    private struct WorkflowGraphEventEnvelope: Decodable {
        let d: WorkflowGraphSnapshot
    }

    private func startListWatching(client: RemoteClient) {
        listWatchTask?.cancel()
        watchClient = client
        let stream = client.subscribe(channel: WireProtocol.chWorkflows)
        let hostID = host.hostID
        listWatchTask = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { break }
                if let raw = event.rawEnvelopeData,
                   let env = try? JSONDecoder().decode(WorkflowsEventEnvelope.self, from: raw) {
                    self.applyWorkflowList(env.d.workflows)
                } else if let decoded = try? RemoteJSONDecoder.decode(WorkflowListResponse.self, from: event.data) {
                    self.applyWorkflowList(decoded.workflows)
                }
            }
        }
    }

    private func refreshGraph(wfID: String, client: RemoteClient) async {
        guard watchClient === client, graphOwners[wfID] != nil else { return }
        do {
            let snapshot = try await client.workflowSubscribe(wfID: wfID)
            guard !Task.isCancelled, watchClient === client,
                  graphOwners[wfID] != nil, snapshot.workflow.wfID == wfID else { return }
            if graphErrors[wfID] != nil { graphErrors[wfID] = nil }
            guard graphsByID[wfID] != snapshot else { return }
            graphsByID[wfID] = snapshot
            persistCache()
        } catch {
            guard !Task.isCancelled, watchClient === client, graphOwners[wfID] != nil else { return }
            if graphsByID[wfID] == nil { graphErrors[wfID] = error.localizedDescription }
        }
    }

    private func startGraphWatching(client: RemoteClient, wfID: String) {
        let stream = client.subscribe(channel: WireProtocol.workflowChannel(wfID: wfID))
        graphWatches[wfID] = Task { [weak self] in
            await self?.refreshGraph(wfID: wfID, client: client)
            for await event in stream {
                guard let self, !Task.isCancelled, self.watchClient === client,
                      self.graphOwners[wfID] != nil else { break }
                let snapshot: WorkflowGraphSnapshot?
                if let raw = event.rawEnvelopeData,
                   let env = try? JSONDecoder().decode(WorkflowGraphEventEnvelope.self, from: raw) {
                    snapshot = env.d
                } else {
                    snapshot = try? RemoteJSONDecoder.decode(WorkflowGraphSnapshot.self, from: event.data)
                }
                if let snapshot, snapshot.workflow.wfID == wfID {
                    if self.graphErrors[wfID] != nil { self.graphErrors[wfID] = nil }
                    if self.graphsByID[wfID] != snapshot {
                        self.graphsByID[wfID] = snapshot
                        self.persistCache()
                    }
                } else if event.data["resync"] as? Bool == true {
                    await self.refreshGraph(wfID: wfID, client: client)
                }
            }
        }
    }

    private func persistCache() {
        #if DEBUG
        if !inspectionStepDetails.isEmpty { return }
        #endif
        HostWorkflowCache.save(hostID: host.hostID, workflows: workflows, graphsByID: graphsByID)
    }

    #if DEBUG
    @ObservationIgnored private var inspectionStepDetails: [String: WorkflowStepDetail] = [:]
    private(set) var inspectionWorkflowID: String?
    private(set) var inspectionNodeID: String?

    func loadInspectionDemoGraph(attachedSessionRef: String? = nil) {
        loadError = nil
        let wfID = "wf_demo_cluster"
        var nodes: [WorkflowNodeSummary] = [
            WorkflowNodeSummary(
                nodeID: "phase-1",
                nodeType: "phase",
                kind: "phase",
                role: "1. Plan",
                status: "completed"
            ),
            WorkflowNodeSummary(
                nodeID: "step-plan",
                stepKey: "plan",
                parentID: "phase-1",
                nodeType: "step",
                kind: "llm",
                role: "Plan Audit Targets",
                status: "completed",
                requested: WorkflowRequestedTarget(capability: "fast-router", targetID: nil, runtime: nil, model: nil),
                resolved: WorkflowResolvedTarget(targetID: "gw-budget-chat", runtime: nil, model: "budget-chat", attemptCount: 1, degraded: false, degradedReason: nil),
                observed: WorkflowObservedTarget(runtime: "gateway", modelObserved: "budget-chat", evidenceSource: "gateway"),
                outputCommitted: true,
                hasOutput: true,
                durationMs: 640
            ),
            WorkflowNodeSummary(
                nodeID: "phase-2",
                nodeType: "phase",
                kind: "phase",
                role: "2. Parallel Security & Bug Audit",
                status: "running"
            ),
            WorkflowNodeSummary(
                nodeID: "group-audit",
                parentID: "phase-2",
                nodeType: "group",
                kind: "parallel",
                role: "Audit Modules (24)",
                status: "running"
            ),
        ]

        let childDefs: [(String, String, String, Bool, String?)] = [
            ("auth.py", "waiting_input", "claude", false, "Awaiting confirmation on token scope"),
            ("payments.py", "failed", "codex", false, "Schema mismatch on line 42"),
            ("relay.go", "running", "codex", true, "Scanning websocket replay guard (↪ codex)"),
            ("crypto.swift", "running", "pi", false, "Inspecting ChaChaPoly nonce reuse"),
            ("store.py", "running", "opencode", false, "Checking WAL isolation"),
        ]
        for idx in 1...24 {
            let def = idx <= childDefs.count
                ? childDefs[idx - 1]
                : ("mod_\(idx).py", idx <= 19 ? "completed" : "queued", ["claude", "codex", "pi", "opencode"][idx % 4], idx == 8, nil)
            let nid = "step-audit-\(idx)"
            let resolvedTarget = def.2 == "codex" ? "codex-gpt-6.2-sol" : "\(def.2)-default"
            nodes.append(
                WorkflowNodeSummary(
                    nodeID: nid,
                    stepKey: "audit:\(def.0)",
                    parentID: "group-audit",
                    nodeType: "step",
                    kind: "agent",
                    role: "Audit \(def.0)",
                    status: def.1,
                    requested: WorkflowRequestedTarget(capability: "code-review", targetID: nil, runtime: def.3 ? "claude" : nil, model: nil),
                    resolved: WorkflowResolvedTarget(targetID: resolvedTarget, runtime: def.2, model: def.2 == "codex" ? "gpt-6.2-sol" : nil, attemptCount: def.3 ? 2 : 1, degraded: def.3, degradedReason: def.3 ? "fallback from claude (429 quota)" : nil),
                    observed: WorkflowObservedTarget(runtime: def.2, modelObserved: def.2 == "codex" ? "gpt-6.2-sol" : nil, evidenceSource: "native"),
                    degraded: def.3,
                    degradedReason: def.3 ? "fallback from claude (429 quota)" : nil,
                    outputCommitted: def.1 == "completed",
                    hasOutput: def.1 == "completed" || def.1 == "failed",
                    sessionRef: "\(def.2):demo-\(idx)",
                    attempt: def.3 ? 2 : 1,
                    progressNote: def.4,
                    error: def.1 == "failed" ? WorkflowErrorSummary(code: "schema_validation_failed", message: "Missing required field 'severity'") : nil,
                    durationMs: def.1 == "completed" ? (12_000 + idx * 410) : nil
                )
            )
        }

        nodes.append(WorkflowNodeSummary(
            nodeID: "phase-3",
            nodeType: "phase",
            kind: "phase",
            role: "3. Synthesis Report",
            status: "queued"
        ))
        nodes.append(WorkflowNodeSummary(
            nodeID: "step-report",
            stepKey: "report",
            parentID: "phase-3",
            nodeType: "step",
            kind: "agent",
            role: "Synthesize Findings",
            status: "queued",
            requested: WorkflowRequestedTarget(capability: "report-writing", targetID: nil, runtime: nil, model: nil)
        ))

        let runSummary = WorkflowRunSummary(
            wfID: wfID,
            name: "cross-repo-security-audit",
            status: "running",
            activePhase: "2. Parallel Security & Bug Audit",
            cwd: "/private/tmp/example-workspace",
            initiatorSessionRef: attachedSessionRef,
            counts: WorkflowCounts(total: 26, queued: 6, running: 3, waitingInput: 1, blocked: 0, completed: 15, failed: 1, cancelled: 0),
            startedAt: Date().timeIntervalSince1970 - 68,
            finishedAt: nil,
            elapsedMs: 68_400,
            updatedAt: Date().timeIntervalSince1970,
            error: nil
        )
        let secondaryRun = WorkflowRunSummary(
            wfID: "wf_94a6dcb289a3",
            name: "dual-runtime-accept",
            status: "completed",
            activePhase: "2. Cross-Runtime Review",
            cwd: "/private/tmp/corral-wf-e2e",
            initiatorSessionRef: nil,
            counts: WorkflowCounts(total: 3, completed: 3),
            startedAt: Date().timeIntervalSince1970 - 600,
            finishedAt: Date().timeIntervalSince1970 - 550,
            elapsedMs: 50_508,
            updatedAt: Date().timeIntervalSince1970 - 550,
            error: nil
        )

        let snap = WorkflowGraphSnapshot(
            kind: "graph_snapshot",
            workflow: runSummary,
            nodes: nodes,
            edges: [],
            nextCursor: 42
        )
        let inspectorNode = nodes[1]
        inspectionStepDetails = [
            inspectorNode.nodeID: WorkflowStepDetail(
                node: inspectorNode,
                outputPreview: """
                {
                  "modules_queued": 24,
                  "routing_profile": "fast-router",
                  "strategy": "cross-model-review"
                }
                """,
                outputTruncated: false
            ),
        ]
        workflows = [runSummary, secondaryRun]
        graphsByID = [wfID: snap]
        inspectionWorkflowID = wfID
        inspectionNodeID = inspectorNode.nodeID
    }
    #endif
}

/// A canvas and inspector own an immutable target, even while another pane
/// selects a different run or a confirmation is awaiting a response.
@MainActor
@Observable
final class HostWorkflowDetail {
    let wfID: String
    let owner = UUID()
    private(set) var selectedNodeID: String?
    private(set) var expandedGroupIDs: Set<String> = []
    private(set) var collapsedGroupIDs: Set<String> = []
    private(set) var stepDetail: WorkflowStepDetail?
    private(set) var isLoadingDetail = false
    private(set) var detailError: String?
    private(set) var controlError: String?
    @ObservationIgnored private let hostFeed: HostWorkflowFeed
    @ObservationIgnored private var detailRevision = 0

    init(wfID: String, hostFeed: HostWorkflowFeed) {
        self.wfID = wfID
        self.hostFeed = hostFeed
    }

    func toggleCluster(groupID: String, isCurrentlyCollapsed: Bool) {
        if isCurrentlyCollapsed {
            collapsedGroupIDs.remove(groupID)
            expandedGroupIDs.insert(groupID)
        } else {
            expandedGroupIDs.remove(groupID)
            collapsedGroupIDs.insert(groupID)
        }
    }

    func selectNode(_ nodeID: String?) async {
        detailRevision &+= 1
        let revision = detailRevision
        selectedNodeID = nodeID
        stepDetail = nil
        detailError = nil
        isLoadingDetail = nodeID != nil
        guard let nodeID else { return }
        defer { if revision == detailRevision { isLoadingDetail = false } }
        do {
            let detail = try await hostFeed.loadStep(wfID: wfID, nodeID: nodeID)
            guard !Task.isCancelled, revision == detailRevision else { return }
            stepDetail = detail
        } catch {
            guard !Task.isCancelled, revision == detailRevision else { return }
            detailError = error.localizedDescription
        }
    }

    func controlWorkflow(action: String, stepKey: String? = nil) async {
        controlError = nil
        do {
            try await hostFeed.control(wfID: wfID, action: action, stepKey: stepKey)
        } catch {
            controlError = error.localizedDescription
        }
    }
}
