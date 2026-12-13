import Foundation

/// The TUI's sidebar memory as the host shares it with desktop clients
/// (`layout.watch` and `layout` channel events). Phone clients never read it.
nonisolated struct DesktopLayout: Codable, Sendable, Equatable {
    var revision: Int
    var groups: [DesktopGroup] {
        didSet { groupIndexByMember = Self.index(groups: groups) }
    }
    /// Independently pinned session keys → pin time (seconds since 1970).
    var pinnedSessions: [String: Double]
    private var groupIndexByMember: [String: Int]

    static let empty = DesktopLayout(revision: 0, groups: [], pinnedSessions: [:])

    init(revision: Int, groups: [DesktopGroup], pinnedSessions: [String: Double]) {
        self.revision = revision
        self.groups = groups
        self.pinnedSessions = pinnedSessions
        self.groupIndexByMember = Self.index(groups: groups)
    }

    enum CodingKeys: String, CodingKey {
        case revision, groups
        case pinnedSessions = "pinned_sessions"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = container.decodeFlexibleInt(forKey: .revision, default: 0)
        let decodedGroups = (try? container.decodeIfPresent([FailableDecodable<DesktopGroup>].self, forKey: .groups))?
            .compactMap(\.value) ?? []
        groups = decodedGroups
        pinnedSessions = (try? container.decodeIfPresent([String: Double].self, forKey: .pinnedSessions)) ?? [:]
        groupIndexByMember = Self.index(groups: decodedGroups)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(revision, forKey: .revision)
        try container.encode(groups, forKey: .groups)
        try container.encode(pinnedSessions, forKey: .pinnedSessions)
    }

    static func == (lhs: DesktopLayout, rhs: DesktopLayout) -> Bool {
        lhs.revision == rhs.revision
            && lhs.groups == rhs.groups
            && lhs.pinnedSessions == rhs.pinnedSessions
    }

    private static func index(groups: [DesktopGroup]) -> [String: Int] {
        var map: [String: Int] = [:]
        for (idx, group) in groups.enumerated() {
            for member in group.members where map[member] == nil {
                map[member] = idx
            }
        }
        return map
    }

    func group(containing key: String) -> DesktopGroup? {
        groupIndexByMember[key].map { groups[$0] }
    }

    /// TUI pin semantics: a visible split member is pinned with the whole
    /// split. Reading only `pinnedSessions` would report a group-pinned member
    /// as unpinned because the host promotes the member pin to the group.
    func isPinned(_ key: String) -> Bool {
        if let group = group(containing: key) { return group.pinned }
        return pinnedSessions[key] != nil
    }

    /// Rewrites any provisional member, focus, or pinned session keys through
    /// `resolveKey` so split groups stay intact across provisional → canonical promotion.
    func canonicalized(using resolveKey: (String) -> String) -> DesktopLayout {
        var nextGroups: [DesktopGroup] = []
        nextGroups.reserveCapacity(groups.count)
        var mutated = false
        for var group in groups {
            var seen: Set<String> = []
            var mapped: [String] = []
            mapped.reserveCapacity(group.members.count)
            for member in group.members {
                let resolved = resolveKey(member)
                if resolved != member { mutated = true }
                if seen.insert(resolved).inserted {
                    mapped.append(resolved)
                } else {
                    mutated = true
                }
            }
            let resolvedFocus = group.focus.isEmpty ? "" : resolveKey(group.focus)
            if resolvedFocus != group.focus { mutated = true }
            if mapped.count >= 2 {
                group.members = mapped
                group.focus = resolvedFocus
                nextGroups.append(group)
            } else {
                mutated = true
            }
        }
        var nextPinned: [String: Double] = [:]
        nextPinned.reserveCapacity(pinnedSessions.count)
        for (key, ts) in pinnedSessions {
            let resolved = resolveKey(key)
            if resolved != key { mutated = true }
            if let existing = nextPinned[resolved] {
                nextPinned[resolved] = min(existing, ts)
                mutated = true
            } else {
                nextPinned[resolved] = ts
            }
        }
        guard mutated else { return self }
        return DesktopLayout(revision: revision, groups: nextGroups, pinnedSessions: nextPinned)
    }
}

nonisolated struct DesktopGroup: Codable, Sendable, Equatable, Identifiable {
    let id: String
    /// The host's hidden internal identity; splits are never named on screen.
    var name: String
    var project: String
    var members: [String]
    var focus: String
    var collapsed: Bool
    var pinned: Bool
    var pinnedAt: Double
    var updatedAt: Double

    enum CodingKeys: String, CodingKey {
        case id, name, project, members, focus, collapsed, pinned
        case pinnedAt = "pinned_at"
        case updatedAt = "updated_at"
    }

    init(
        id: String, name: String, project: String = "", members: [String],
        focus: String = "", collapsed: Bool = false, pinned: Bool = false,
        pinnedAt: Double = 0, updatedAt: Double = 0
    ) {
        self.id = id
        self.name = name
        self.project = project
        self.members = members
        self.focus = focus
        self.collapsed = collapsed
        self.pinned = pinned
        self.pinnedAt = pinnedAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeFlexibleString(forKey: .id)
        name = container.decodeFlexibleString(forKey: .name)
        project = container.decodeFlexibleString(forKey: .project)
        members = (try? container.decodeIfPresent([String].self, forKey: .members)) ?? []
        focus = container.decodeFlexibleString(forKey: .focus)
        collapsed = container.decodeFlexibleBool(forKey: .collapsed)
        pinned = container.decodeFlexibleBool(forKey: .pinned)
        pinnedAt = container.decodeFlexibleDouble(forKey: .pinnedAt, default: 0)
        updatedAt = container.decodeFlexibleDouble(forKey: .updatedAt, default: 0)
    }
}

/// One full-text hit, as the TUI's Ctrl+F shows it.
nonisolated struct FulltextSearchResponse: Decodable, Sendable {
    var total: Int
    var offset: Int?
    var hasMore: Bool?
    var matches: [FulltextMatch]

    enum CodingKeys: String, CodingKey {
        case total, offset, matches
        case hasMore = "has_more"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        total = container.decodeFlexibleInt(forKey: .total, default: 0)
        offset = try? container.decodeIfPresent(Int.self, forKey: .offset)
        hasMore = try? container.decodeIfPresent(Bool.self, forKey: .hasMore)
        matches = (try? container.decodeIfPresent([FailableDecodable<FulltextMatch>].self, forKey: .matches))?
            .compactMap(\.value) ?? []
    }
}

nonisolated struct FulltextMatch: Decodable, Sendable, Identifiable {
    let key: String
    let title: String
    let totalHits: Int
    let lines: [FulltextLine]
    /// The `sessions.list` summary (assistant, project, time); nil from older hosts.
    let session: SessionSummary?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, title, lines, session
        case totalHits = "total_hits"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = container.decodeFlexibleString(forKey: .key)
        title = container.decodeFlexibleString(forKey: .title)
        totalHits = container.decodeFlexibleInt(forKey: .totalHits, default: 0)
        lines = (try? container.decodeIfPresent([FailableDecodable<FulltextLine>].self, forKey: .lines))?
            .compactMap(\.value) ?? []
        session = try? container.decodeIfPresent(SessionSummary.self, forKey: .session)
    }
}

nonisolated struct FulltextLine: Decodable, Sendable, Hashable {
    let role: String
    let text: String
    /// Highlight ranges as character offsets into `text`.
    let spans: [[Int]]
    let ts: Double?
    let msgIndex: Int?

    enum CodingKeys: String, CodingKey {
        case role, text, spans, ts
        case msgIndex = "msg_index"
    }

    init(role: String, text: String, spans: [[Int]], ts: Double? = nil, msgIndex: Int? = nil) {
        self.role = role
        self.text = text
        self.spans = spans
        self.ts = ts
        self.msgIndex = msgIndex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = container.decodeFlexibleString(forKey: .role)
        text = container.decodeFlexibleString(forKey: .text)
        spans = (try? container.decodeIfPresent([[Int]].self, forKey: .spans)) ?? []
        ts = container.decodeFlexibleDouble(forKey: .ts)
        let rawIndex = try? container.decodeIfPresent(Int.self, forKey: .msgIndex)
        msgIndex = rawIndex
    }
}

/// Target metadata carried from a full-text search hit into the opened conversation
/// so the client can scroll directly to the matched message.
nonisolated struct FulltextJumpTarget: Hashable, Sendable {
    let line: FulltextLine?
    let query: String
}

nonisolated struct LocateMessageResponse: Decodable, Sendable {
    let seq: Int?
}
