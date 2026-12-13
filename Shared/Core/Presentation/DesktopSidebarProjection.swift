import Foundation

/// Flat Mac session rows, with shared host split membership used only for
/// metadata and inherited pins. Group collapse never hides a conversation.
/// Dates and first-seen order belong to each session independently.
enum DesktopSidebarProjection {
    enum Bucket: Hashable, Sendable {
        case today
        case yesterday
        /// 1 = Sunday … 7 = Saturday (Calendar weekday).
        case weekday(Int)
        case older
    }

    struct Item: Identifiable, Equatable {
        let session: SessionSummary
        let split: DesktopGroup?
        var id: String { "session:\(session.key)" }
    }

    struct Section: Identifiable, Equatable {
        enum Kind: Hashable {
            case pinned
            case bucket(Bucket)
            case smartStagingNew
            case smartPinnedActive
            case smartGroup(id: String, name: String, desc: String)
            case smartFallback

            var isSmartSection: Bool {
                switch self {
                case .smartGroup, .smartStagingNew, .smartPinnedActive, .smartFallback: true
                case .pinned, .bucket: false
                }
            }
        }
        let kind: Kind
        let items: [Item]

        /// Highest-priority status dot across all members of this section (red > yellow > green).
        var dominantStatusMarker: SessionPresentation.StatusMarker? {
            SessionPresentation.dominantStatusMarker(in: items.lazy.map(\.session))
        }

        /// Single entry point for section header status-dot display across inline and stacked dock surfaces
        /// for both Smart List and date-grouped sections.
        func headerStatusDot(
            surface: SessionPresentation.SmartHeaderSurface
        ) -> SessionPresentation.StatusMarker? {
            SessionPresentation.sectionHeaderStatusDot(
                in: items.lazy.map(\.session),
                surface: surface
            )
        }
        var id: String {
            switch kind {
            case .pinned: "pinned"
            case .bucket(.today): "today"
            case .bucket(.yesterday): "yesterday"
            case .bucket(.weekday(let day)): "weekday-\(day)"
            case .bucket(.older): "older"
            case .smartStagingNew: "smart-staging-new"
            case .smartPinnedActive: "smart-pinned-active"
            case .smartGroup(let id, _, _): "smart-group-\(id)"
            case .smartFallback: "smart-fallback"
            }
        }
    }

    /// One exact-input projection per sidebar, shared by native row callbacks.
    /// Only the current result is retained; selection itself stays live in the view.
    final class Cache {
        private struct Input: Equatable {
            let hostID: String
            let sessionsRevision: UInt64?
            let sessions: [SessionSummary]
            let layout: DesktopLayout
            let filter: String
            let dayStart: Date
            let calendar: Calendar
        }

        private var input: Input?
        private var result: [Section] = []
        private var expandedIDs: Set<String>?
        private var visible: Set<String> = []
        private(set) var buildCount = 0
        private(set) var visibilityBuildCount = 0

        func sections(
            hostID: String, sessions: [SessionSummary], sessionsRevision: UInt64? = nil,
            layout: DesktopLayout, filter: String, order: inout StableOrder, now: Date, calendar: Calendar
        ) -> [Section] {
            let dayStart = calendar.startOfDay(for: now)
            let next = Input(
                hostID: hostID,
                sessionsRevision: sessionsRevision,
                sessions: sessionsRevision == nil ? sessions : [],
                layout: layout,
                filter: filter,
                dayStart: dayStart,
                calendar: calendar
            )
            guard next != input else { return result }
            if let input, input.hostID != hostID { order = StableOrder() }
            result = DesktopSidebarProjection.sections(sessions: sessions, layout: layout,
                filter: filter, order: &order, now: now, calendar: calendar)
            input = next
            expandedIDs = nil
            buildCount += 1
            return result
        }

        /// Call after sections(), including when disclosure changes alone.
        func visibleKeys(expanding ids: Set<String>) -> Set<String> {
            guard expandedIDs != ids else { return visible }
            visible = Set(result.filter { ids.contains($0.id) }.flatMap(\.items).map { $0.session.key })
            expandedIDs = ids
            visibilityBuildCount += 1
            return visible
        }
    }

    /// Remembers first-seen positions so live updates never reshuffle rows.
    struct StableOrder: Equatable {
        private(set) var rank: [String: Int] = [:]
        private var ids: [String] = []
        private var firstSeenTime: [String: Double] = [:]

        /// Discovery can bring back an old session. Keep existing rows stable
        /// and insert each unseen identity using its original effective time.
        mutating func register(_ sessions: [SessionSummary]) {
            var changed = false
            for session in sessions where firstSeenTime[session.key] == nil {
                let index = ids.firstIndex {
                    firstSeenTime[$0, default: 0] < session.mtime
                } ?? ids.endIndex
                ids.insert(session.key, at: index)
                firstSeenTime[session.key] = session.mtime
                changed = true
            }
            if changed {
                rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            }
        }

        mutating func reconcileAliases(resolveKey: (String) -> String) {
            let existing = ids
            for oldKey in existing {
                let nextKey = resolveKey(oldKey)
                if !nextKey.isEmpty, nextKey != oldKey {
                    migrate(from: oldKey, to: nextKey)
                }
            }
        }

        mutating func migrate(from oldKey: String, to newKey: String) {
            guard !oldKey.isEmpty, !newKey.isEmpty, oldKey != newKey else { return }
            guard let oldIdx = ids.firstIndex(of: oldKey) else { return }
            if firstSeenTime[newKey] != nil {
                ids.remove(at: oldIdx)
                firstSeenTime.removeValue(forKey: oldKey)
            } else {
                ids[oldIdx] = newKey
                let t = firstSeenTime.removeValue(forKey: oldKey) ?? 0
                firstSeenTime[newKey] = t
            }
            rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        }

        func position(of id: String) -> Int { rank[id] ?? Int.max }

        func position(of item: Item) -> Int { position(of: item.session.key) }
    }

    static func sections(
        sessions: [SessionSummary],
        layout: DesktopLayout,
        filter: String,
        order: inout StableOrder,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Section] {
        // Every session yields exactly one row: a native list misplaces rows
        // whose identities repeat.
        var seenKeys: Set<String> = []
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visible: [SessionSummary]
        if needle.isEmpty {
            visible = sessions.filter { seenKeys.insert($0.key).inserted }
        } else {
            visible = sessions.filter { matches($0, lowercasedNeedle: needle) && seenKeys.insert($0.key).inserted }
        }
        let items = visible.map { Item(session: $0, split: layout.group(containing: $0.key)) }

        // Layout arrival and split membership cannot reorder session rows.
        order.register(visible.sorted { $0.mtime > $1.mtime })

        let thresholds = BucketThresholds(now: now, calendar: calendar)
        var pinned: [(Double, Item)] = []
        var buckets: [Bucket: [Item]] = [:]
        for item in items {
            if let pinTime = pinTime(of: item, layout: layout) {
                pinned.append((pinTime, item))
            } else {
                buckets[thresholds.bucket(for: item), default: []].append(item)
            }
        }

        var result: [Section] = []
        if !pinned.isEmpty {
            result.append(Section(kind: .pinned, items: pinned.sorted {
                $0.0 == $1.0 ? order.position(of: $0.1) < order.position(of: $1.1) : $0.0 > $1.0
            }.map(\.1)))
        }
        for bucket in orderedBuckets(now: now, calendar: calendar) {
            guard let bucketItems = buckets[bucket], !bucketItems.isEmpty else { continue }
            let ordered = bucketItems.sorted { order.position(of: $0) < order.position(of: $1) }
            result.append(Section(kind: .bucket(bucket), items: ordered))
        }
        return result
    }


    /// Flat 1-level smart-list projection (Option A): pinned active at top,
    /// active work domains in host recency order, and recent uncategorized fallback at bottom.
    /// Every item reuses the host's live `SessionSummary` so session row rendering is untouched.
    static func smartSections(
        snapshot: SmartListSnapshot?,
        sessions: [SessionSummary],
        layout: DesktopLayout,
        allowEmbeddedFallback: Bool = true,
        installedRuntimeIDs: Set<String>? = nil,
        isDeleted: (String) -> Bool = { _ in false },
        resolveKey: (String) -> String = { $0 }
    ) -> [Section] {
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
        var splitByKey: [String: DesktopGroup] = [:]
        for group in layout.groups {
            for member in group.members where splitByKey[member] == nil {
                splitByKey[member] = group
            }
        }
        func resolve(
            _ members: [SmartListMember],
            seen: inout Set<String>,
            allowFallback: Bool
        ) -> [Item] {
            var items: [Item] = []
            for m in members {
                let resolved = resolveKey(m.key)
                if isDeleted(m.key) || isDeleted(resolved) || (!m.ref.isEmpty && isDeleted(m.ref)) {
                    continue
                }
                guard seen.insert(resolved).inserted else { continue }
                if let live = byKey[resolved] ?? byKey[m.key] {
                    items.append(Item(session: live, split: splitByKey[live.key] ?? splitByKey[resolved] ?? splitByKey[m.key]))
                } else if allowFallback {
                    let fallback = m.fallbackSessionSummary()
                    if ActiveRuntimeVisibility.isListVisible(fallback, installedIDs: installedRuntimeIDs) {
                        items.append(Item(session: fallback, split: splitByKey[resolved] ?? splitByKey[m.key]))
                    }
                }
            }
            return items
        }

        guard let snapshot else {
            let fallback = sessions
                .filter { ActiveRuntimeVisibility.isListVisible($0) && !isDeleted($0.key) && !isDeleted(resolveKey($0.key)) }
                .map { Item(session: $0, split: splitByKey[$0.key]) }
            return fallback.isEmpty ? [] : [Section(kind: .smartFallback, items: fallback)]
        }

        var seen = Set<String>()
        var result: [Section] = []

        var stagingItems = resolve(snapshot.stagingNew, seen: &seen, allowFallback: false)
        let pinnedItems = resolve(snapshot.pinnedActive, seen: &seen, allowFallback: allowEmbeddedFallback)
        var orderedSections: [(lastActiveAt: Double, section: Section)] = []
        for group in snapshot.groups {
            let groupItems = resolve(group.sessions, seen: &seen, allowFallback: allowEmbeddedFallback)
            if !groupItems.isEmpty {
                let lastActive = groupItems.map(\.session.mtime).max() ?? group.lastActiveAt
                orderedSections.append((
                    lastActive,
                    Section(
                        kind: .smartGroup(id: group.id, name: group.name, desc: group.desc),
                        items: groupItems
                    )
                ))
            }
        }
        let fallbackItems = resolve(snapshot.fallbackRecent, seen: &seen, allowFallback: allowEmbeddedFallback)
        if !fallbackItems.isEmpty {
            let fallbackLastActive = fallbackItems.map(\.session.mtime).max() ?? 0
            let fallbackEntry = (fallbackLastActive, Section(kind: .smartFallback, items: fallbackItems))
            if let insertIdx = orderedSections.firstIndex(where: { $0.lastActiveAt < fallbackLastActive }) {
                orderedSections.insert(fallbackEntry, at: insertIdx)
            } else {
                orderedSections.append(fallbackEntry)
            }
        }

        // Surface any newly created live session immediately (0ms) even before the next smartlist poll,
        // while excluding stale live sessions outside the smartlist window.
        let nowTs = Date().timeIntervalSince1970
        for s in sessions where ActiveRuntimeVisibility.isListVisible(s)
            && !isDeleted(s.key)
            && !isDeleted(resolveKey(s.key))
            && s.live
            && (nowTs - s.mtime) <= SessionListStore.Section.optimisticStagingRecencyWindow
        {
            let resolved = resolveKey(s.key)
            if seen.insert(resolved).inserted {
                stagingItems.insert(Item(session: s, split: splitByKey[s.key] ?? splitByKey[resolved]), at: 0)
            }
        }

        if !stagingItems.isEmpty {
            result.append(Section(kind: .smartStagingNew, items: stagingItems))
        }
        if !pinnedItems.isEmpty {
            result.append(Section(kind: .smartPinnedActive, items: pinnedItems))
        }
        result.append(contentsOf: orderedSections.map(\.section))

        if result.isEmpty {
            let fallback = sessions
                .filter { ActiveRuntimeVisibility.isListVisible($0) && !isDeleted($0.key) && !isDeleted(resolveKey($0.key)) }
                .map { Item(session: $0, split: splitByKey[$0.key]) }
            if !fallback.isEmpty {
                result.append(Section(kind: .smartFallback, items: fallback))
            }
        }
        return result
    }

    /// Local filter (the TUI's project filter box): title or project path.
    /// Splits are never named, so a split matches only through its members.
    /// Conversation bodies are searched separately (full-text search).
    static func matches(_ session: SessionSummary, filter: String) -> Bool {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return matches(session, lowercasedNeedle: needle)
    }

    private static func matches(_ session: SessionSummary, lowercasedNeedle needle: String) -> Bool {
        guard !needle.isEmpty else { return true }
        if SessionPresentation.displayTitle(for: session).lowercased().contains(needle) { return true }
        return session.cwd.lowercased().contains(needle) || session.cwdDisplay.lowercased().contains(needle)
    }

    static func pinTime(of item: Item, layout: DesktopLayout) -> Double? {
        let ownPin = layout.pinnedSessions[item.session.key].map { max($0, 1) }
        let splitPin = item.split.flatMap { $0.pinned ? max($0.pinnedAt, 1) : nil }
        return [ownPin, splitPin].compactMap { $0 }.max()
    }

    private struct BucketThresholds {
        let calendar: Calendar
        let today: Date
        let yesterday: Date?
        let weekAgo: Date?

        init(now: Date, calendar: Calendar) {
            self.calendar = calendar
            let today = calendar.startOfDay(for: now)
            self.today = today
            self.yesterday = calendar.date(byAdding: .day, value: -1, to: today)
            self.weekAgo = calendar.date(byAdding: .day, value: -6, to: today)
        }

        func bucket(for item: Item) -> Bucket {
            let mtime = item.session.mtime
            guard mtime > 0 else { return .older }
            let date = Date(timeIntervalSince1970: mtime)
            if date >= today { return .today }
            guard let yesterday else { return .older }
            if date >= yesterday { return .yesterday }
            guard let weekAgo else { return .older }
            if date >= weekAgo { return .weekday(calendar.component(.weekday, from: date)) }
            return .older
        }
    }

    static func bucket(for item: Item, now: Date, calendar: Calendar) -> Bucket {
        BucketThresholds(now: now, calendar: calendar).bucket(for: item)
    }

    /// Today, yesterday, then the five preceding days newest first, then older.
    static func orderedBuckets(now: Date, calendar: Calendar) -> [Bucket] {
        var buckets: [Bucket] = [.today, .yesterday]
        let today = calendar.startOfDay(for: now)
        for offset in 2...6 {
            if let day = calendar.date(byAdding: .day, value: -offset, to: today) {
                buckets.append(.weekday(calendar.component(.weekday, from: day)))
            }
        }
        buckets.append(.older)
        return buckets
    }
}
