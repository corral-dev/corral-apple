import Foundation

nonisolated struct SmartListMember: Codable, Equatable, Sendable, Identifiable {
    let key: String
    let ref: String
    let title: String
    let runtime: String
    let mtime: Double
    let effectiveActiveAt: Double
    let live: Bool
    let attentionKind: String
    let project: String

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, ref, title, runtime, mtime, live, project
        case effectiveActiveAt = "effective_active_at"
        case attentionKind = "attention_kind"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        ref = try c.decodeIfPresent(String.self, forKey: .ref) ?? key
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        runtime = try c.decodeIfPresent(String.self, forKey: .runtime) ?? ""
        mtime = try c.decodeIfPresent(Double.self, forKey: .mtime) ?? 0
        effectiveActiveAt = try c.decodeIfPresent(Double.self, forKey: .effectiveActiveAt) ?? mtime
        live = try c.decodeIfPresent(Bool.self, forKey: .live) ?? false
        attentionKind = try c.decodeIfPresent(String.self, forKey: .attentionKind) ?? "none"
        project = try c.decodeIfPresent(String.self, forKey: .project) ?? ""
    }

    func fallbackSessionSummary() -> SessionSummary {
        let resolvedAttention = AttentionKind(rawValue: attentionKind) ?? .none
        let runtimeValue = runtime.isEmpty ? nil : runtime
        return SessionSummary(
            key: key,
            runtime: runtimeValue,
            corralID: ref.isEmpty ? nil : ref,
            title: title,
            cwd: project,
            cwdDisplay: project,
            mtime: effectiveActiveAt > 0 ? effectiveActiveAt : mtime,
            live: live,
            attention: resolvedAttention
        )
    }
}

nonisolated struct SmartListGroup: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let desc: String
    let parentDomainID: String?
    let parentDomainName: String?
    let lockedName: Bool
    let lastActiveAt: Double
    let sessionCount: Int
    let sessions: [SmartListMember]

    enum CodingKeys: String, CodingKey {
        case id, name, desc, sessions
        case parentDomainID = "parent_domain_id"
        case parentDomainName = "parent_domain_name"
        case lockedName = "locked_name"
        case lastActiveAt = "last_active_at"
        case sessionCount = "session_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        desc = try c.decodeIfPresent(String.self, forKey: .desc) ?? ""
        parentDomainID = try c.decodeIfPresent(String.self, forKey: .parentDomainID)
        parentDomainName = try c.decodeIfPresent(String.self, forKey: .parentDomainName)
        lockedName = try c.decodeIfPresent(Bool.self, forKey: .lockedName) ?? false
        lastActiveAt = try c.decodeIfPresent(Double.self, forKey: .lastActiveAt) ?? 0
        sessions = try c.decodeIfPresent([SmartListMember].self, forKey: .sessions) ?? []
        sessionCount = try c.decodeIfPresent(Int.self, forKey: .sessionCount) ?? sessions.count
    }
}

nonisolated struct SmartListFailureState: Codable, Equatable, Sendable {
    let reason: String?
    let failedAt: Double
    let cooldownUntil: Double
    let consecutiveFailures: Int

    enum CodingKeys: String, CodingKey {
        case reason
        case failedAt = "failed_at"
        case cooldownUntil = "cooldown_until"
        case consecutiveFailures = "consecutive_failures"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        failedAt = try c.decodeIfPresent(Double.self, forKey: .failedAt) ?? 0
        cooldownUntil = try c.decodeIfPresent(Double.self, forKey: .cooldownUntil) ?? 0
        consecutiveFailures = try c.decodeIfPresent(Int.self, forKey: .consecutiveFailures) ?? 0
    }
}

nonisolated struct SmartListSnapshot: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let revision: Int
    let generatedAt: Double
    let sessionTTLSeconds: Double
    let stagingNew: [SmartListMember]
    let groups: [SmartListGroup]
    let fallbackRecent: [SmartListMember]
    let pinnedActive: [SmartListMember]
    let failureState: SmartListFailureState?
    let refreshing: Bool

    var totalSessionCount: Int {
        stagingNew.count + pinnedActive.count + groups.reduce(0) { $0 + $1.sessions.count } + fallbackRecent.count
    }

    var needsInitialCatchUp: Bool {
        let hasAnySessions = !groups.isEmpty
            || !stagingNew.isEmpty
            || !fallbackRecent.isEmpty
            || !pinnedActive.isEmpty
        return (groups.isEmpty && hasAnySessions) || !stagingNew.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case revision, groups, refreshing
        case schemaVersion = "schema_version"
        case generatedAt = "generated_at"
        case sessionTTLSeconds = "session_ttl_seconds"
        case stagingNew = "staging_new"
        case fallbackRecent = "fallback_recent"
        case pinnedActive = "pinned_active"
        case failureState = "failure_state"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        generatedAt = try c.decodeIfPresent(Double.self, forKey: .generatedAt) ?? 0
        sessionTTLSeconds = try c.decodeIfPresent(Double.self, forKey: .sessionTTLSeconds) ?? 129600
        stagingNew = try c.decodeIfPresent([SmartListMember].self, forKey: .stagingNew) ?? []
        groups = try c.decodeIfPresent([SmartListGroup].self, forKey: .groups) ?? []
        fallbackRecent = try c.decodeIfPresent([SmartListMember].self, forKey: .fallbackRecent) ?? []
        pinnedActive = try c.decodeIfPresent([SmartListMember].self, forKey: .pinnedActive) ?? []
        failureState = try c.decodeIfPresent(SmartListFailureState.self, forKey: .failureState)
        refreshing = try c.decodeIfPresent(Bool.self, forKey: .refreshing) ?? false
    }
}

nonisolated struct SmartListRefreshResponse: Decodable, Equatable, Sendable {
    let revision: Int
    let snapshot: SmartListSnapshot
    let accepted: Bool?
    let running: Bool?
}
