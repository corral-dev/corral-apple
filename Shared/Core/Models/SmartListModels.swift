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

/// Server-ordered Smart List section. New hosts supply the complete display order
/// (including the unified Other section) so clients do not re-sort or merge buckets.
nonisolated struct SmartListSection: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case topic
        case other
        case pinnedActive = "pinned_active"
    }

    let id: String
    let name: String
    let desc: String
    let sessions: [SmartListMember]
    let lastActiveAt: Double
    let kind: Kind

    var effectiveName: String { name.isEmpty ? id : name }

    enum CodingKeys: String, CodingKey {
        case id, name, desc, sessions, kind
        case lastActiveAt = "last_active_at"
    }

    init(
        id: String,
        name: String,
        desc: String = "",
        sessions: [SmartListMember],
        lastActiveAt: Double = 0,
        kind: Kind
    ) {
        self.id = id
        self.name = name
        self.desc = desc
        self.sessions = sessions
        self.lastActiveAt = lastActiveAt
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        desc = try c.decodeIfPresent(String.self, forKey: .desc) ?? ""
        sessions = try c.decodeIfPresent([SmartListMember].self, forKey: .sessions) ?? []
        lastActiveAt = try c.decodeIfPresent(Double.self, forKey: .lastActiveAt) ?? 0
        let rawKind = (try c.decodeIfPresent(String.self, forKey: .kind) ?? "topic")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch rawKind {
        case "other": kind = .other
        case "pinned_active", "pinnedactive": kind = .pinnedActive
        default: kind = .topic
        }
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
    /// Optional server-ordered sections (`topic` / `other` / `pinned_active`).
    /// Present only on new hosts; nil keeps the legacy bucket projection.
    let sections: [SmartListSection]?

    var totalSessionCount: Int {
        if let sections {
            return sections.reduce(0) { $0 + $1.sessions.count }
        }
        return stagingNew.count + pinnedActive.count + groups.reduce(0) { $0 + $1.sessions.count } + fallbackRecent.count
    }

    var needsInitialCatchUp: Bool {
        if let sections {
            let sectionSessions = sections.reduce(0) { $0 + $1.sessions.count }
            let hasTopics = sections.contains { $0.kind == .topic && !$0.sessions.isEmpty }
            return !hasTopics && sectionSessions > 0
        }
        let hasAnySessions = !groups.isEmpty
            || !stagingNew.isEmpty
            || !fallbackRecent.isEmpty
            || !pinnedActive.isEmpty
        return (groups.isEmpty && hasAnySessions) || !stagingNew.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case revision, groups, refreshing, sections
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
        sections = try c.decodeIfPresent([SmartListSection].self, forKey: .sections)
    }
}

nonisolated struct SmartListRefreshResponse: Decodable, Equatable, Sendable {
    let revision: Int
    let snapshot: SmartListSnapshot
    let accepted: Bool?
    let running: Bool?
}

/// One projected smart-list row shared by Mac and iPhone.
nonisolated struct SmartListResolvedItem: Equatable, Sendable {
    let session: SessionSummary
    /// Candidate keys used only for metadata such as split membership.
    let lookupKeys: [String]
}

/// One projected smart-list section shared by Mac and iPhone.
nonisolated struct SmartListResolvedSection: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case pinnedActive
        case topic(id: String, name: String, desc: String)
        case other
    }

    let kind: Kind
    let items: [SmartListResolvedItem]

    var id: String {
        switch kind {
        case .pinnedActive: "smart-pinned-active"
        case .topic(let id, _, _): "smart-group-\(id)"
        case .other: "smart-fallback"
        }
    }
}

/// Single Smart List section adapter shared by both Apple clients.
///
/// New hosts send the complete ordered `sections` array; it is consumed verbatim
/// (given section order and given member order, including the unified Other
/// section) with only local optimistic rows added until acknowledged. Legacy
/// snapshots without `sections` still merge eligible staging, fallback and local
/// optimistic rows into one Other section, newest activity first, and interleave
/// it by latest activity on initial order.
nonisolated enum SmartListSectionAdapter {
    static let optimisticStagingRecencyWindow: TimeInterval = 300

    static func sections(
        snapshot: SmartListSnapshot?,
        sessions: [SessionSummary],
        now: TimeInterval = Date().timeIntervalSince1970,
        allowEmbeddedFallback: Bool = true,
        installedRuntimeIDs: Set<String>? = nil,
        isDeleted: (String) -> Bool = { _ in false },
        resolveKey: (String) -> String = { $0 }
    ) -> [SmartListResolvedSection] {
        var byKey: [String: SessionSummary] = [:]
        byKey.reserveCapacity(sessions.count)
        for s in sessions where ActiveRuntimeVisibility.isListVisible(s) && !isDeleted(s.key) {
            let resolved = resolveKey(s.key)
            guard !isDeleted(resolved) else { continue }
            byKey[resolved] = s
            if resolved != s.key {
                byKey[s.key] = s
            }
        }

        func item(_ session: SessionSummary, resolved: String, raw: String) -> SmartListResolvedItem {
            var keys: [String] = []
            for key in [session.key, resolved, raw] where !key.isEmpty && !keys.contains(key) {
                keys.append(key)
            }
            return SmartListResolvedItem(session: session, lookupKeys: keys)
        }

        func resolveMember(
            _ member: SmartListMember,
            seenResolved: inout Set<String>,
            seenRowKeys: inout Set<String>,
            allowFallback: Bool
        ) -> SmartListResolvedItem? {
            let resolved = resolveKey(member.key)
            if isDeleted(member.key) || isDeleted(resolved) || (!member.ref.isEmpty && isDeleted(member.ref)) {
                return nil
            }
            guard !seenResolved.contains(resolved) else { return nil }
            if let live = byKey[resolved] ?? byKey[member.key] {
                guard seenRowKeys.insert(live.key).inserted else { return nil }
                seenResolved.insert(resolved)
                return item(live, resolved: resolved, raw: member.key)
            }
            if allowFallback {
                let fallback = member.fallbackSessionSummary()
                if ActiveRuntimeVisibility.isListVisible(fallback, installedIDs: installedRuntimeIDs) {
                    guard seenRowKeys.insert(fallback.key).inserted else { return nil }
                    seenResolved.insert(resolved)
                    return item(fallback, resolved: resolved, raw: member.key)
                }
            }
            return nil
        }

        func resolveMembers(
            _ members: [SmartListMember],
            seenResolved: inout Set<String>,
            seenRowKeys: inout Set<String>,
            allowFallback: Bool
        ) -> [SmartListResolvedItem] {
            var items: [SmartListResolvedItem] = []
            items.reserveCapacity(members.count)
            for member in members {
                if let resolved = resolveMember(
                    member,
                    seenResolved: &seenResolved,
                    seenRowKeys: &seenRowKeys,
                    allowFallback: allowFallback
                ) {
                    items.append(resolved)
                }
            }
            return items
        }

        func legacyOptimisticItems(
            seenResolved: inout Set<String>,
            seenRowKeys: inout Set<String>
        ) -> [SmartListResolvedItem] {
            var items: [SmartListResolvedItem] = []
            for s in sessions where ActiveRuntimeVisibility.isListVisible(s)
                && !isDeleted(s.key)
                && !isDeleted(resolveKey(s.key))
                && s.live
                && (now - s.mtime) <= optimisticStagingRecencyWindow
            {
                let resolved = resolveKey(s.key)
                guard !seenResolved.contains(resolved), seenRowKeys.insert(s.key).inserted else { continue }
                seenResolved.insert(resolved)
                items.append(item(s, resolved: resolved, raw: s.key))
            }
            return items
        }

        // With authoritative server sections, an omitted live row is only a pending
        // local creation when it is newer than a positive snapshot generation time;
        // mere recent activity within the legacy staging window must not resurrect it.
        func serverPendingOptimisticItems(
            seenResolved: inout Set<String>,
            seenRowKeys: inout Set<String>,
            snapshot: SmartListSnapshot
        ) -> [SmartListResolvedItem] {
            guard snapshot.generatedAt > 0 else { return [] }
            var items: [SmartListResolvedItem] = []
            for s in sessions where ActiveRuntimeVisibility.isListVisible(s)
                && !isDeleted(s.key)
                && !isDeleted(resolveKey(s.key))
                && s.live
                && s.mtime > snapshot.generatedAt
            {
                let resolved = resolveKey(s.key)
                guard !seenResolved.contains(resolved), seenRowKeys.insert(s.key).inserted else { continue }
                seenResolved.insert(resolved)
                items.append(item(s, resolved: resolved, raw: s.key))
            }
            return items
        }

        func deduplicatedFallbackItems() -> [SmartListResolvedItem] {
            var seenResolved = Set<String>()
            var seenRowKeys = Set<String>()
            var items: [SmartListResolvedItem] = []
            for s in sessions where ActiveRuntimeVisibility.isListVisible(s)
                && !isDeleted(s.key)
                && !isDeleted(resolveKey(s.key))
            {
                let resolved = resolveKey(s.key)
                guard !seenResolved.contains(resolved), seenRowKeys.insert(s.key).inserted else { continue }
                seenResolved.insert(resolved)
                items.append(item(s, resolved: resolved, raw: s.key))
            }
            return sortedByActivity(items)
        }

        func sortedByActivity(_ items: [SmartListResolvedItem]) -> [SmartListResolvedItem] {
            items.enumerated().sorted { lhs, rhs in
                if lhs.element.session.mtime != rhs.element.session.mtime {
                    return lhs.element.session.mtime > rhs.element.session.mtime
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        // Cold start without any snapshot: flat live window under Other.
        guard let snapshot else {
            let fallback = deduplicatedFallbackItems()
            return fallback.isEmpty ? [] : [SmartListResolvedSection(kind: .other, items: fallback)]
        }

        // New server: authoritative ordered sections and member order.
        if let serverSections = snapshot.sections {
            var seenResolved = Set<String>()
            var seenRowKeys = Set<String>()
            var result: [SmartListResolvedSection] = []
            var sectionIndexByID: [String: Int] = [:]
            result.reserveCapacity(serverSections.count)

            func appendOrMerge(_ candidate: SmartListResolvedSection) {
                guard !candidate.items.isEmpty else { return }
                if let existingIdx = sectionIndexByID[candidate.id] {
                    let existing = result[existingIdx]
                    result[existingIdx] = SmartListResolvedSection(
                        kind: existing.kind,
                        items: existing.items + candidate.items
                    )
                } else {
                    sectionIndexByID[candidate.id] = result.count
                    result.append(candidate)
                }
            }

            for section in serverSections {
                switch section.kind {
                case .pinnedActive:
                    let items = resolveMembers(
                        section.sessions,
                        seenResolved: &seenResolved,
                        seenRowKeys: &seenRowKeys,
                        allowFallback: allowEmbeddedFallback
                    )
                    appendOrMerge(SmartListResolvedSection(kind: .pinnedActive, items: items))
                case .topic:
                    let items = resolveMembers(
                        section.sessions,
                        seenResolved: &seenResolved,
                        seenRowKeys: &seenRowKeys,
                        allowFallback: allowEmbeddedFallback
                    )
                    appendOrMerge(SmartListResolvedSection(
                        kind: .topic(id: section.id, name: section.effectiveName, desc: section.desc),
                        items: items
                    ))
                case .other:
                    // Trust Other exactly like topics: embedded fallback eligibility is
                    // the same, with no dependency on the legacy staging_new bucket.
                    let items = resolveMembers(
                        section.sessions,
                        seenResolved: &seenResolved,
                        seenRowKeys: &seenRowKeys,
                        allowFallback: allowEmbeddedFallback
                    )
                    appendOrMerge(SmartListResolvedSection(kind: .other, items: items))
                }
            }

            let optimistic = sortedByActivity(
                serverPendingOptimisticItems(
                    seenResolved: &seenResolved,
                    seenRowKeys: &seenRowKeys,
                    snapshot: snapshot
                )
            )
            if !optimistic.isEmpty {
                if let idx = result.firstIndex(where: { $0.kind == .other }) {
                    let merged = optimistic + result[idx].items
                    result[idx] = SmartListResolvedSection(kind: .other, items: merged)
                } else {
                    // Server order stays authoritative; a locally created row adds Other at the end.
                    result.append(SmartListResolvedSection(kind: .other, items: optimistic))
                }
            }
            return result
        }

        // Legacy snapshot buckets: merge staging, optimistic and fallback rows into
        // one Other section while preserving pinned active and topic sections.
        var seenResolved = Set<String>()
        var seenRowKeys = Set<String>()
        let stagingItems = resolveMembers(
            snapshot.stagingNew,
            seenResolved: &seenResolved,
            seenRowKeys: &seenRowKeys,
            allowFallback: false
        )
        let pinnedItems = resolveMembers(
            snapshot.pinnedActive,
            seenResolved: &seenResolved,
            seenRowKeys: &seenRowKeys,
            allowFallback: allowEmbeddedFallback
        )

        var topicSections: [(lastActiveAt: Double, section: SmartListResolvedSection)] = []
        var topicIndexByID: [String: Int] = [:]
        for group in snapshot.groups {
            let items = resolveMembers(
                group.sessions,
                seenResolved: &seenResolved,
                seenRowKeys: &seenRowKeys,
                allowFallback: allowEmbeddedFallback
            )
            if !items.isEmpty {
                let lastActive = items.map(\.session.mtime).max() ?? group.lastActiveAt
                let candidate = SmartListResolvedSection(
                    kind: .topic(id: group.id, name: group.name.isEmpty ? group.id : group.name, desc: group.desc),
                    items: items
                )
                if let existingIdx = topicIndexByID[candidate.id] {
                    let existing = topicSections[existingIdx]
                    topicSections[existingIdx] = (
                        max(existing.lastActiveAt, lastActive),
                        SmartListResolvedSection(kind: existing.section.kind, items: existing.section.items + items)
                    )
                } else {
                    topicIndexByID[candidate.id] = topicSections.count
                    topicSections.append((lastActive, candidate))
                }
            }
        }

        let fallbackItems = resolveMembers(
            snapshot.fallbackRecent,
            seenResolved: &seenResolved,
            seenRowKeys: &seenRowKeys,
            allowFallback: allowEmbeddedFallback
        )
        let optimistic = legacyOptimisticItems(seenResolved: &seenResolved, seenRowKeys: &seenRowKeys)
        let otherItems = sortedByActivity(stagingItems + fallbackItems + optimistic)

        var result: [SmartListResolvedSection] = []
        if !pinnedItems.isEmpty {
            result.append(SmartListResolvedSection(kind: .pinnedActive, items: pinnedItems))
        }
        var combined = topicSections
        if !otherItems.isEmpty {
            let otherLastActive = otherItems.map(\.session.mtime).max() ?? 0
            let other = (otherLastActive, SmartListResolvedSection(kind: .other, items: otherItems))
            if let insertIndex = combined.firstIndex(where: { $0.lastActiveAt < otherLastActive }) {
                combined.insert(other, at: insertIndex)
            } else {
                combined.append(other)
            }
        }
        result.append(contentsOf: combined.map(\.section))

        if result.isEmpty {
            let fallback = deduplicatedFallbackItems()
            if !fallback.isEmpty {
                result.append(SmartListResolvedSection(kind: .other, items: fallback))
            }
        }
        return result
    }
}
