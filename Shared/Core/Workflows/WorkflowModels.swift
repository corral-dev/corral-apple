import Foundation

nonisolated struct WorkflowErrorSummary: Codable, Sendable, Equatable {
    let code: String
    let message: String
}

nonisolated struct WorkflowCounts: Codable, Sendable, Equatable {
    var total: Int = 0
    var queued: Int = 0
    var running: Int = 0
    var waitingInput: Int = 0
    var blocked: Int = 0
    var completed: Int = 0
    var failed: Int = 0
    var cancelled: Int = 0

    enum CodingKeys: String, CodingKey {
        case total
        case queued
        case running
        case waitingInput = "waiting_input"
        case blocked
        case completed
        case failed
        case cancelled
    }

    init(
        total: Int = 0,
        queued: Int = 0,
        running: Int = 0,
        waitingInput: Int = 0,
        blocked: Int = 0,
        completed: Int = 0,
        failed: Int = 0,
        cancelled: Int = 0
    ) {
        self.total = total
        self.queued = queued
        self.running = running
        self.waitingInput = waitingInput
        self.blocked = blocked
        self.completed = completed
        self.failed = failed
        self.cancelled = cancelled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = (try? container.decode(Int.self, forKey: .total)) ?? 0
        queued = (try? container.decode(Int.self, forKey: .queued)) ?? 0
        running = (try? container.decode(Int.self, forKey: .running)) ?? 0
        waitingInput = (try? container.decode(Int.self, forKey: .waitingInput)) ?? 0
        blocked = (try? container.decode(Int.self, forKey: .blocked)) ?? 0
        completed = (try? container.decode(Int.self, forKey: .completed)) ?? 0
        failed = (try? container.decode(Int.self, forKey: .failed)) ?? 0
        cancelled = (try? container.decode(Int.self, forKey: .cancelled)) ?? 0
    }
}

nonisolated struct WorkflowRunSummary: Codable, Sendable, Equatable, Identifiable {
    let wfID: String
    let name: String
    let status: String
    let activePhase: String?
    let cwd: String?
    let initiatorSessionRef: String?
    let counts: WorkflowCounts
    let startedAt: Double?
    let finishedAt: Double?
    let elapsedMs: Int?
    let updatedAt: Double?
    let error: WorkflowErrorSummary?

    var id: String { wfID }

    var isActive: Bool {
        status == "running" || status == "cancelling" || status == "waiting" || status == "waiting_input"
    }

    var isProblem: Bool {
        status == "failed" || status == "blocked" || status == "interrupted"
            || counts.failed > 0 || counts.blocked > 0 || counts.waitingInput > 0
    }

    enum CodingKeys: String, CodingKey {
        case wfID = "wf_id"
        case name
        case status
        case activePhase = "active_phase"
        case cwd
        case initiatorSessionRef = "initiator_session_ref"
        case counts
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case elapsedMs = "elapsed_ms"
        case updatedAt = "updated_at"
        case error
    }

    init(
        wfID: String,
        name: String,
        status: String,
        activePhase: String?,
        cwd: String?,
        initiatorSessionRef: String? = nil,
        counts: WorkflowCounts,
        startedAt: Double?,
        finishedAt: Double?,
        elapsedMs: Int?,
        updatedAt: Double?,
        error: WorkflowErrorSummary?
    ) {
        self.wfID = wfID
        self.name = name
        self.status = status
        self.activePhase = activePhase
        self.cwd = cwd
        self.initiatorSessionRef = initiatorSessionRef
        self.counts = counts
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.elapsedMs = elapsedMs
        self.updatedAt = updatedAt
        self.error = error
    }
}

nonisolated struct WorkflowRequestedTarget: Codable, Sendable, Equatable {
    let capability: String?
    let targetID: String?
    let runtime: String?
    let model: String?

    enum CodingKeys: String, CodingKey {
        case capability
        case targetID = "target_id"
        case runtime
        case model
    }
}

nonisolated struct WorkflowResolvedTarget: Codable, Sendable, Equatable {
    let targetID: String?
    let runtime: String?
    let model: String?
    let attemptCount: Int?
    let degraded: Bool?
    let degradedReason: String?

    enum CodingKeys: String, CodingKey {
        case targetID = "target_id"
        case runtime
        case model
        case attemptCount = "attempt_count"
        case degraded
        case degradedReason = "degraded_reason"
    }
}

nonisolated struct WorkflowObservedTarget: Codable, Sendable, Equatable {
    let runtime: String?
    let modelObserved: String?
    let evidenceSource: String?

    enum CodingKeys: String, CodingKey {
        case runtime
        case modelObserved = "model_observed"
        case evidenceSource = "evidence_source"
    }
}

nonisolated struct WorkflowNodeSummary: Codable, Sendable, Equatable, Identifiable {
    let nodeID: String
    let stepKey: String?
    let parentID: String?
    let nodeType: String
    let kind: String
    let role: String
    let status: String
    let requested: WorkflowRequestedTarget?
    let resolved: WorkflowResolvedTarget?
    let observed: WorkflowObservedTarget?
    let degraded: Bool
    let degradedReason: String?
    let outputCommitted: Bool
    let hasOutput: Bool
    let sessionRef: String?
    let keepaliveName: String?
    let attempt: Int
    let progressNote: String?
    let error: WorkflowErrorSummary?
    let startedAt: Double?
    let finishedAt: Double?
    let durationMs: Int?
    let worktreePath: String?

    var id: String { nodeID }

    var effectiveRuntime: String? {
        observed?.runtime ?? resolved?.runtime ?? requested?.runtime
    }

    var effectiveModel: String? {
        observed?.modelObserved ?? resolved?.model ?? requested?.model
    }

    var effectiveTargetLabel: String {
        if let target = resolved?.targetID, !target.isEmpty {
            return target
        }
        if let cap = requested?.capability, !cap.isEmpty {
            return cap
        }
        if let rt = effectiveRuntime, !rt.isEmpty {
            return rt
        }
        return kind
    }

    enum CodingKeys: String, CodingKey {
        case nodeID = "node_id"
        case stepKey = "step_key"
        case parentID = "parent_id"
        case nodeType = "node_type"
        case kind
        case role
        case status
        case requested
        case resolved
        case observed
        case degraded
        case degradedReason = "degraded_reason"
        case outputCommitted = "output_committed"
        case hasOutput = "has_output"
        case sessionRef = "session_ref"
        case keepaliveName = "keepalive_name"
        case attempt
        case progressNote = "progress_note"
        case error
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case durationMs = "duration_ms"
        case worktreePath = "worktree_path"
    }

    init(
        nodeID: String,
        stepKey: String? = nil,
        parentID: String? = nil,
        nodeType: String,
        kind: String,
        role: String,
        status: String,
        requested: WorkflowRequestedTarget? = nil,
        resolved: WorkflowResolvedTarget? = nil,
        observed: WorkflowObservedTarget? = nil,
        degraded: Bool = false,
        degradedReason: String? = nil,
        outputCommitted: Bool = false,
        hasOutput: Bool = false,
        sessionRef: String? = nil,
        keepaliveName: String? = nil,
        attempt: Int = 0,
        progressNote: String? = nil,
        error: WorkflowErrorSummary? = nil,
        startedAt: Double? = nil,
        finishedAt: Double? = nil,
        durationMs: Int? = nil,
        worktreePath: String? = nil
    ) {
        self.nodeID = nodeID
        self.stepKey = stepKey
        self.parentID = parentID
        self.nodeType = nodeType
        self.kind = kind
        self.role = role
        self.status = status
        self.requested = requested
        self.resolved = resolved
        self.observed = observed
        self.degraded = degraded
        self.degradedReason = degradedReason
        self.outputCommitted = outputCommitted
        self.hasOutput = hasOutput
        self.sessionRef = sessionRef
        self.keepaliveName = keepaliveName
        self.attempt = attempt
        self.progressNote = progressNote
        self.error = error
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.durationMs = durationMs
        self.worktreePath = worktreePath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodeID = try container.decode(String.self, forKey: .nodeID)
        stepKey = try? container.decodeIfPresent(String.self, forKey: .stepKey)
        parentID = try? container.decodeIfPresent(String.self, forKey: .parentID)
        nodeType = (try? container.decode(String.self, forKey: .nodeType)) ?? "step"
        kind = (try? container.decode(String.self, forKey: .kind)) ?? "agent"
        role = (try? container.decode(String.self, forKey: .role)) ?? nodeID
        status = (try? container.decode(String.self, forKey: .status)) ?? "queued"
        requested = try? container.decodeIfPresent(WorkflowRequestedTarget.self, forKey: .requested)
        resolved = try? container.decodeIfPresent(WorkflowResolvedTarget.self, forKey: .resolved)
        observed = try? container.decodeIfPresent(WorkflowObservedTarget.self, forKey: .observed)
        degraded = (try? container.decode(Bool.self, forKey: .degraded)) ?? false
        degradedReason = try? container.decodeIfPresent(String.self, forKey: .degradedReason)
        outputCommitted = (try? container.decode(Bool.self, forKey: .outputCommitted)) ?? false
        hasOutput = (try? container.decode(Bool.self, forKey: .hasOutput)) ?? false
        sessionRef = try? container.decodeIfPresent(String.self, forKey: .sessionRef)
        keepaliveName = try? container.decodeIfPresent(String.self, forKey: .keepaliveName)
        attempt = (try? container.decode(Int.self, forKey: .attempt)) ?? 0
        progressNote = try? container.decodeIfPresent(String.self, forKey: .progressNote)
        error = try? container.decodeIfPresent(WorkflowErrorSummary.self, forKey: .error)
        startedAt = try? container.decodeIfPresent(Double.self, forKey: .startedAt)
        finishedAt = try? container.decodeIfPresent(Double.self, forKey: .finishedAt)
        durationMs = try? container.decodeIfPresent(Int.self, forKey: .durationMs)
        worktreePath = try? container.decodeIfPresent(String.self, forKey: .worktreePath)
    }
}

nonisolated struct WorkflowEdge: Codable, Sendable, Equatable, Identifiable {
    let seq: Int
    let from: String
    let to: String
    let edgeKind: String
    let createdAt: Double?

    var id: String { "\(seq):\(from)->\(to)" }

    enum CodingKeys: String, CodingKey {
        case seq
        case from
        case to
        case edgeKind = "edge_kind"
        case createdAt = "created_at"
    }
}

nonisolated struct WorkflowListResponse: Codable, Sendable, Equatable {
    let workflows: [WorkflowRunSummary]
}

nonisolated struct WorkflowGraphSnapshot: Codable, Sendable, Equatable {
    let kind: String?
    let workflow: WorkflowRunSummary
    let nodes: [WorkflowNodeSummary]
    let edges: [WorkflowEdge]
    let nextCursor: Int?

    enum CodingKeys: String, CodingKey {
        case kind
        case workflow
        case nodes
        case edges
        case nextCursor = "next_cursor"
    }
}

nonisolated struct WorkflowStepDetail: Codable, Sendable, Equatable {
    let node: WorkflowNodeSummary
    let outputPreview: String?
    let outputTruncated: Bool

    enum CodingKeys: String, CodingKey {
        case node
        case outputPreview = "output_preview"
        case outputTruncated = "output_truncated"
    }
}

nonisolated struct WorkflowControlResponse: Codable, Sendable, Equatable {
    let wfID: String
    let action: String
    let cancelConfirmed: Bool?
    let alreadyTerminal: Bool?
    let status: String?
    let pid: Int?
    let workflow: WorkflowRunSummary?

    enum CodingKeys: String, CodingKey {
        case wfID = "wf_id"
        case action
        case cancelConfirmed = "cancel_confirmed"
        case alreadyTerminal = "already_terminal"
        case status
        case pid
        case workflow
    }
}

nonisolated struct CachedHostWorkflows: Codable, Sendable, Equatable {
    let hostID: String
    var workflows: [WorkflowRunSummary]
    var graphsByID: [String: WorkflowGraphSnapshot]
    var savedAt: Date
}

enum HostWorkflowCache {
    static var directoryOverride: URL?
    private static let io = DispatchQueue(label: "com.caozc.corral.host-workflows", qos: .utility)

    static func load(hostID: String) -> CachedHostWorkflows? {
        guard let url = fileURL(hostID: hostID),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(CachedHostWorkflows.self, from: data)
    }

    static func save(
        hostID: String,
        workflows: [WorkflowRunSummary],
        graphsByID: [String: WorkflowGraphSnapshot]
    ) {
        guard let url = fileURL(hostID: hostID) else { return }
        // Bound cached graphs to the 6 most recent workflows so cache stays tiny.
        let keepIDs = Set(workflows.prefix(6).map(\.wfID))
        let trimmedGraphs = graphsByID.filter { keepIDs.contains($0.key) }
        let record = CachedHostWorkflows(
            hostID: hostID,
            workflows: Array(workflows.prefix(50)),
            graphsByID: trimmedGraphs,
            savedAt: .now
        )
        if directoryOverride != nil {
            guard let data = try? JSONEncoder().encode(record) else { return }
            writeData(data, to: url)
        } else {
            io.async {
                guard let data = try? JSONEncoder().encode(record) else { return }
                writeData(data, to: url)
            }
        }
    }

    static func removeAll(hostID: String) {
        guard let url = fileURL(hostID: hostID) else { return }
        if directoryOverride != nil {
            try? FileManager.default.removeItem(at: url)
        } else {
            io.async {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    static func flushPendingWrites() {
        io.sync {}
    }

    static func fileURL(hostID: String) -> URL? {
        let safe = String(hostID.map { character in
            character.isLetter || character.isNumber || character == "-" ? character : "_"
        })
        guard !safe.isEmpty else { return nil }
        let folder = directoryOverride ?? AppStorageLocation.appDirectoryIfAvailable?
            .appendingPathComponent("host-workflows", isDirectory: true)
        return folder?.appendingPathComponent("\(safe).json")
    }

    private nonisolated static func writeData(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
