import Foundation

/// Identifies the active Coco host and session scope for draft persistence and
/// async send callback fencing.
nonisolated struct CocoComposerScope: Equatable, Hashable, Sendable {
    let hostID: String
    let sessionKey: String

    static let empty = CocoComposerScope(hostID: "", sessionKey: "")

    var isEmpty: Bool { hostID.isEmpty && sessionKey.isEmpty }
}

/// Keeps an unsent draft across reconnects and host switches without carrying
/// one host's text into another host's conversation.
nonisolated enum CocoDraftPolicy {
    static func draftForScopeChange(
        currentDraft: String,
        savedDraft: String?,
        previousScope: CocoComposerScope?,
        newScope: CocoComposerScope
    ) -> String {
        guard !newScope.isEmpty else { return currentDraft }
        guard let previousScope else {
            let hasText = !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasText ? currentDraft : (savedDraft ?? "")
        }
        guard previousScope != newScope else { return currentDraft }
        if previousScope.hostID == newScope.hostID {
            if newScope.sessionKey.isEmpty {
                return currentDraft
            }
            let hasText = !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if previousScope.sessionKey.isEmpty {
                return hasText ? currentDraft : (savedDraft ?? "")
            }
            if previousScope.sessionKey == newScope.sessionKey {
                return currentDraft
            }
        }
        return savedDraft ?? ""
    }

    static func shouldApplyCallback(
        scope: CocoComposerScope,
        currentScope: CocoComposerScope
    ) -> Bool {
        !scope.isEmpty && scope == currentScope
    }
}

/// Cross-device session selection and preview helpers for Coco.
nonisolated enum CocoSessionPolicy {
    static let canonicalMainKey = "coco:main"
    static let runtimePreferenceOrder = ["pi", "claude", "codex", "opencode", "cursor", "antigravity"]

    static func isCanonicalMainKey(_ key: String?) -> Bool {
        guard let key else { return false }
        return key.caseInsensitiveCompare(canonicalMainKey) == .orderedSame
    }

    static func isCocoSession(_ session: SessionSummary) -> Bool {
        isCanonicalMainKey(session.key)
            || session.scope?.caseInsensitiveCompare("coco") == .orderedSame
            || CocoSessionIsolation.isCocoCwd(session.cwd)
    }

    /// Selects the canonical existing Coco session from a `sessions.list` result.
    /// Always filters client-side with `isCocoSession` so older daemons that
    /// ignore `scope: "coco"` can never attach a coding session into Coco.
    static func selectPreferredExistingSession(from sessions: [SessionSummary]) -> SessionSummary? {
        sessions
            .filter(isCocoSession)
            .sorted { lhs, rhs in
                let lhsMain = isCanonicalMainKey(lhs.key)
                let rhsMain = isCanonicalMainKey(rhs.key)
                if lhsMain != rhsMain {
                    return lhsMain
                }
                if lhs.live != rhs.live {
                    return lhs.live && !rhs.live
                }
                if lhs.mtime != rhs.mtime {
                    return lhs.mtime > rhs.mtime
                }
                return lhs.key < rhs.key
            }
            .first
    }

    /// Returns a clean single-line preview snippet for the iPhone pinned Coco row.
    static func previewSnippet(for session: SessionSummary?) -> String? {
        guard let session else { return nil }
        let orderedCandidates: [String]
        if session.lastMessageRole?.lowercased() == "user" {
            orderedCandidates = [session.lastUser, session.lastAgent]
        } else {
            orderedCandidates = [session.lastAgent, session.lastUser]
        }
        for raw in orderedCandidates {
            let collapsed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !collapsed.isEmpty {
                return collapsed
            }
        }
        return nil
    }
}

// MARK: - Daemon-owned Coco Memory Models (`coco.memory.*`)

nonisolated enum CocoMemoryKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case profile
    case preference
    case fact
    case decision
    case person
    case note

    var id: String { rawValue }

    var displayOrder: Int {
        switch self {
        case .profile: 0
        case .preference: 1
        case .decision: 2
        case .person: 3
        case .fact: 4
        case .note: 5
        }
    }

    var localizationKey: String {
        switch self {
        case .profile: "coco.memory.kind.profile"
        case .preference: "coco.memory.kind.preference"
        case .fact: "coco.memory.kind.fact"
        case .decision: "coco.memory.kind.decision"
        case .person: "coco.memory.kind.person"
        case .note: "coco.memory.kind.note"
        }
    }
}

nonisolated struct CocoMemoryRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: CocoMemoryKind
    let pinned: Bool
    let content: String
    let tags: [String]
    let source: String
    let revision: Int64
    let createdAt: Int64
    let updatedAt: Int64
    let expiresAt: Int64?
    let deletedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case id, kind, pinned, content, tags, source, revision
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case expiresAt = "expires_at"
        case deletedAt = "deleted_at"
    }
}

nonisolated struct CocoMemoryListResponse: Codable, Sendable {
    let count: Int
    let memories: [CocoMemoryRecord]
}

nonisolated struct CocoMemorySearchResponse: Codable, Sendable {
    let query: String
    let count: Int
    let memories: [CocoMemoryRecord]
}

nonisolated struct CocoMemoryUpsertResponse: Codable, Sendable {
    let memory: CocoMemoryRecord
}

nonisolated struct CocoMemoryDeleteResponse: Codable, Sendable {
    let id: String
    let deleted: Bool
}

nonisolated struct CocoMemoryAuditEntry: Codable, Equatable, Identifiable, Sendable {
    let seq: Int64
    let memoryID: String
    let action: String
    let actor: String
    let oldContent: String?
    let newContent: String?
    let timestampMs: Int64

    var id: Int64 { seq }

    enum CodingKeys: String, CodingKey {
        case seq, action, actor
        case memoryID = "memory_id"
        case oldContent = "old_content"
        case newContent = "new_content"
        case timestampMs = "timestamp_ms"
    }
}

nonisolated struct CocoMemoryAuditResponse: Codable, Sendable {
    let count: Int
    let entries: [CocoMemoryAuditEntry]
}

nonisolated enum CocoMemoryTier: String, CaseIterable, Identifiable, Sendable {
    case core
    case recall

    var id: String { rawValue }

    var localizationKey: String {
        switch self {
        case .core: "coco.memory.tier.core"
        case .recall: "coco.memory.tier.recall"
        }
    }
}

nonisolated struct CocoMemorySection: Identifiable, Equatable, Sendable {
    let tier: CocoMemoryTier
    let items: [CocoMemoryRecord]

    var id: CocoMemoryTier { tier }
}

nonisolated enum CocoMemoryRemainingTTL: Equatable, Sendable {
    case days(Int64)
    case hours(Int64)
}

nonisolated enum CocoMemoryPolicy {
    static func tieredSections(from memories: [CocoMemoryRecord]) -> [CocoMemorySection] {
        let sortRecords: (CocoMemoryRecord, CocoMemoryRecord) -> Bool = { lhs, rhs in
            if lhs.kind.displayOrder != rhs.kind.displayOrder {
                return lhs.kind.displayOrder < rhs.kind.displayOrder
            }
            return lhs.updatedAt > rhs.updatedAt
        }
        let core = memories.filter(\.pinned).sorted(by: sortRecords)
        let recall = memories.filter { !$0.pinned }.sorted(by: sortRecords)
        var sections: [CocoMemorySection] = []
        if !core.isEmpty {
            sections.append(CocoMemorySection(tier: .core, items: core))
        }
        if !recall.isEmpty {
            sections.append(CocoMemorySection(tier: .recall, items: recall))
        }
        return sections
    }

    static func remainingTTL(
        for expiresAtMs: Int64?,
        now: Date = Date()
    ) -> CocoMemoryRemainingTTL? {
        guard let expiresAtMs else { return nil }
        let remSeconds = TimeInterval(expiresAtMs) / 1000 - now.timeIntervalSince1970
        guard remSeconds > 0 else { return nil }
        let days = Int64(remSeconds / 86_400)
        if days >= 1 {
            return .days(days)
        }
        let hours = max(1, Int64(ceil(remSeconds / 3600)))
        return .hours(hours)
    }
}

// MARK: - Background Sub-Loop Jobs (`coco.jobs.*`)

nonisolated enum CocoJobStatus: String, Codable, Equatable, Sendable {
    case queued
    case running
    case completed
    case failed
    case canceled

    var isActive: Bool {
        self == .queued || self == .running
    }
}

nonisolated struct CocoJobRecord: Codable, Equatable, Identifiable, Sendable {
    let jobID: String
    let threadID: String
    let title: String
    let prompt: String
    let runtime: String?
    let cwd: String
    let status: CocoJobStatus
    let workerPID: Int64?
    let progressText: String?
    let resultSummary: String?
    let announceState: String
    let createdAtMs: Int64
    let startedAtMs: Int64?
    let finishedAtMs: Int64?

    var id: String { jobID }
    var isActive: Bool { status.isActive }

    enum CodingKeys: String, CodingKey {
        case title, prompt, runtime, cwd, status
        case jobID = "job_id"
        case threadID = "thread_id"
        case workerPID = "worker_pid"
        case progressText = "progress_text"
        case resultSummary = "result_summary"
        case announceState = "announce_state"
        case createdAtMs = "created_at_ms"
        case startedAtMs = "started_at_ms"
        case finishedAtMs = "finished_at_ms"
    }
}

nonisolated struct CocoJobsListResponse: Codable, Sendable {
    let count: Int
    let activeCount: Int
    let jobs: [CocoJobRecord]

    enum CodingKeys: String, CodingKey {
        case count, jobs
        case activeCount = "active_count"
    }
}

nonisolated struct CocoJobResponse: Codable, Sendable {
    let job: CocoJobRecord
}

// MARK: - Canonical Timeline Events & Loop Status (`coco.thread.*`)

nonisolated struct CocoTimelineEvent: Codable, Equatable, Identifiable, Sendable {
    let seq: Int64
    let threadID: String
    let eventID: String
    let commandID: String?
    let kind: String
    let visibility: String
    let role: String
    let text: String
    let payloadJSON: String?
    let sourceLoopID: String?
    let sourceJobID: String?
    let sourceTurnID: String?
    let createdAtMs: Int64

    var id: Int64 { seq }

    var deepLinkSessionKey: String? {
        guard let payloadJSON,
              let data = payloadJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = dict["session_key"] as? String else {
            return nil
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    enum CodingKeys: String, CodingKey {
        case seq, kind, visibility, role, text
        case threadID = "thread_id"
        case eventID = "event_id"
        case commandID = "command_id"
        case payloadJSON = "payload_json"
        case sourceLoopID = "source_loop_id"
        case sourceJobID = "source_job_id"
        case sourceTurnID = "source_turn_id"
        case createdAtMs = "created_at_ms"
    }
}

nonisolated struct CocoThreadEventsResponse: Codable, Sendable {
    let count: Int
    let events: [CocoTimelineEvent]
}

nonisolated struct CocoLoopRecord: Codable, Equatable, Sendable {
    let loopID: String
    let threadID: String
    let role: String
    let runtime: String
    let model: String?
    let sessionKey: String?
    let cwd: String
    let state: String
    let turnCount: Int64
    let lastInjectedMemorySeq: Int64
    let rotatedFromLoopID: String?

    enum CodingKeys: String, CodingKey {
        case role, runtime, model, cwd, state
        case loopID = "loop_id"
        case threadID = "thread_id"
        case sessionKey = "session_key"
        case turnCount = "turn_count"
        case lastInjectedMemorySeq = "last_injected_memory_seq"
        case rotatedFromLoopID = "rotated_from_loop_id"
    }
}

nonisolated struct CocoThreadRecord: Codable, Equatable, Sendable {
    let threadID: String
    let activeLoopID: String?
    let preferredRuntime: String?
    let preferredModel: String?
    let latestSeq: Int64

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case activeLoopID = "active_loop_id"
        case preferredRuntime = "preferred_runtime"
        case preferredModel = "preferred_model"
        case latestSeq = "latest_seq"
    }
}

nonisolated struct CocoThreadStatusResponse: Codable, Sendable {
    let thread: CocoThreadRecord
    let activeLoop: CocoLoopRecord?
    let activeJobs: [CocoJobRecord]

    enum CodingKeys: String, CodingKey {
        case thread
        case activeLoop = "active_loop"
        case activeJobs = "active_jobs"
    }
}
