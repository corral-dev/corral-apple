import Foundation

/// 会话列表展示用的派生字段（项目位置、相对时间等）。
///
/// 工作目录就是展示用位置：`cwdDisplay` 优先（开发机已把 `~` 展开成可读
/// 前缀），否则用 `cwd`。不做「项目根猜测」——子目录会话仍按真实目录展示。
enum SessionPresentation {
    /// Reuse one complete title emoji, never a runtime logo or an ASCII digit.
    static func titleIcon(in title: String) -> String? {
        title.first { character in
            character.unicodeScalars.contains { scalar in
                (scalar.properties.isEmoji && scalar.value > 0x7F)
                    || scalar.value == 0x20E3 // Keycap sequence, not its bare digit.
            }
        }.map(String.init)
    }

    /// 缩写目录里需要补父级才能认出的末级名（如 ios / cli / app-macos）。
    /// 命中即带父级；其余只取末级。过滤器引擎复用同一集合做无副作用的
    /// 路径标注；行展示仍走下方的共享窗口消歧表。
    static let ambiguousLeafNames: Set<String> = [
        "ios", "android", "cli", "app", "app-macos", "macos", "server",
        "client", "web", "frontend", "backend", "src", "source", "demo",
    ]

    /// 按当前列表窗口做同名消歧：同名末级补最少上级路径（VS Code 标签页风格）。
    /// 只在需要区分时补，不全局加长。
    private static var disambiguationSuffixByKey: [String: String] = [:]
    private static let previewCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 256
        cache.totalCostLimit = 256 * 1024
        return cache
    }()

    /// Drop derived row text under system memory pressure.
    static func purgePreviewCache() {
        previewCache.removeAllObjects()
    }
    /// 与电脑端侧栏一致：「刚刚」上界（秒）。
    static let justNowSeconds: TimeInterval = 180
    /// 超过一天退回绝对日期时间。
    static let todaySeconds: TimeInterval = 86_400

    /// 列表第二行：可读位置。规则：
    /// - 空目录 → ""（由调用方按本地化显示「工作区未知」，不伪造项目名）；
    /// - `~` 本体 → 原样返回，由行视图本地化为「主目录 / Home」；
    /// - 歧义末级（ios/cli/…）→ `父级 / 末级`；
    /// - 同名末级（按当前窗口消歧）→ 补最少上级；
    /// - 其余 → 末级名。
    static func projectName(from session: SessionSummary) -> String {
        projectName(cwd: session.cwdDisplay.isEmpty ? session.cwd : session.cwdDisplay, key: session.key)
    }

    /// 可单测的纯路径版本（不依赖 SessionSummary）。
    static func projectName(cwd raw: String, key: String? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // 主目录本体：调用方本地化，不在这里写死中文。
        if trimmed == "~" || trimmed == "~/" { return "~" }
        let withoutTilde: String
        if trimmed == "~" {
            withoutTilde = ""
        } else if trimmed.hasPrefix("~/") {
            withoutTilde = String(trimmed.dropFirst(2))
        } else {
            withoutTilde = trimmed
        }
        let segments = withoutTilde.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let leaf = segments.last else { return trimmed }
        // 歧义末级（ios/cli/…）永远带父级，不依赖窗口消歧。
        let lowered = leaf.lowercased()
        if ambiguousLeafNames.contains(lowered), segments.count >= 2 {
            return segments[segments.count - 2] + " / " + leaf
        }
        // 同名消歧：窗口内已有结论且与末级不同（即确实需要补上级）时才用。
        if let key, let suffix = disambiguationSuffixByKey[key], !suffix.isEmpty,
           suffix != leaf {
            return suffix
        }
        return leaf
    }

    /// 进入列表/搜索前按当前窗口重算同名消歧。key 取 SessionSummary.key。
    static func updateDisambiguation(for sessions: [SessionSummary]) {
        var pathsByKey: [String: String] = [:]
        for session in sessions {
            let raw = session.cwdDisplay.isEmpty ? session.cwd : session.cwdDisplay
            pathsByKey[session.key] = raw
        }
        disambiguationSuffixByKey = disambiguationSuffixes(pathsByKey: pathsByKey)
    }

    /// 可单测的消歧核心：同名末级补最少上级路径，直到唯一。
    static func disambiguationSuffixes(pathsByKey: [String: String]) -> [String: String] {
        var segmentsByKey: [String: [String]] = [:]
        for (key, raw) in pathsByKey {
            var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("~/") { path = String(path.dropFirst(2)) }
            let segments = path.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            segmentsByKey[key] = segments
        }
        var depthByKey: [String: Int] = [:]
        for key in pathsByKey.keys { depthByKey[key] = 1 }
        while true {
            var labels: [String: String] = [:]
            for (key, segments) in segmentsByKey {
                guard !segments.isEmpty else { labels[key] = pathsByKey[key] ?? ""; continue }
                let depth = min(depthByKey[key] ?? 1, segments.count)
                labels[key] = segments.suffix(depth).joined(separator: " / ")
            }
            var groups: [String: [String]] = [:]
            for (key, label) in labels { groups[label, default: []].append(key) }
            var changed = false
            for members in groups.values where members.count > 1 {
                for key in members {
                    let count = segmentsByKey[key]?.count ?? 0
                    if (depthByKey[key] ?? 1) < count {
                        depthByKey[key] = (depthByKey[key] ?? 1) + 1
                        changed = true
                    }
                }
            }
            if !changed { return labels }
        }
    }

    /// 工作区详情：完整目录（展示用原文，不猜项目根）。
    static func fullWorkspacePath(from session: SessionSummary) -> String {
        let raw = session.cwdDisplay.isEmpty ? session.cwd : session.cwdDisplay
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum StatusMarker: String, Equatable {
        case waiting, working, unread, recent
    }

    /// Red unread state. Independent from the activity dot below: unread is
    /// only an explanation that there are unseen messages, never an activity
    /// signal. It can coexist with a waiting/working activity behind it, and
    /// clearing it must leave that activity untouched.
    static func hasUnread(for session: SessionSummary) -> Bool {
        if session.attention == .unread { return true }
        return session.marker?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unread"
    }

    /// The activity dot (yellow waiting / green working). Ignores the red unread
    /// overlay and legacy `recent` marker from older hosts: green dots appear ONLY
    /// while an agent is actively executing a turn (owner ruling 2026-12-14). When
    /// `marker` says unread or recent (or is locally emptied), the activity behind
    /// it falls back to `attention` (working/waiting). Pure red yields nil.
    static func activityMarker(for session: SessionSummary) -> StatusMarker? {
        if let raw = session.marker?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty, raw != "unread", raw != "recent", let marker = StatusMarker(rawValue: raw) {
            return marker
        }
        switch session.attention {
        case .waiting: return .waiting
        case .working: return .working
        case .unread, .none: return nil
        }
    }

    /// Legacy single-dot projection (marker first, then attention). Kept for
    /// compat and existing tests; UI renders `activityMarker(for:)` plus the
    /// independent `hasUnread(for:)` red dot instead of this. Never maps legacy
    /// `recent` to a dot.
    static func statusMarker(for session: SessionSummary) -> StatusMarker? {
        if let raw = session.marker?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty, raw != "recent", let marker = StatusMarker(rawValue: raw) {
            return marker
        }
        switch session.attention {
        case .waiting: return .waiting
        case .working: return .working
        case .unread: return .unread
        case .none: return nil
        }
    }

    /// True when a session row renders any status dot (red unread, yellow waiting, or green working).
    static func hasStatusDot(for session: SessionSummary) -> Bool {
        activityMarker(for: session) != nil || hasUnread(for: session)
    }

    /// Presentation surface for a Smart List section header.
    enum SmartHeaderSurface: Equatable, Sendable {
        /// Inline section header inside the scrollable list.
        case inline(isExpanded: Bool)
        /// Stacked sticky header pinned to the top or bottom dock edge.
        /// Always displays the rolled-up dot because member rows can be
        /// partially or fully scrolled out of view.
        case stackedDock
    }

    /// Single source of truth for whether a section header (Smart List or date-grouped)
    /// renders a rolled-up status dot.
    /// - Expanded inline headers hide the dot (member rows sit directly below).
    /// - Collapsed inline headers and ALL stacked sticky-docked headers render
    ///   at most one dot with precedence: red (`unread`) > yellow (`waiting`) > green (`working`/`recent`).
    static func sectionHeaderStatusDot<S: Sequence>(
        in sessions: S,
        surface: SmartHeaderSurface
    ) -> StatusMarker? where S.Element == SessionSummary {
        switch surface {
        case .inline(isExpanded: true):
            return nil
        case .inline(isExpanded: false), .stackedDock:
            return dominantStatusMarker(in: sessions)
        }
    }

    /// Single rolled-up status dot for a collection of sessions (e.g. Smart List group header).
    /// Precedence: red (`unread`) > yellow (`waiting`) > green (`working`) > `nil`.
    static func dominantStatusMarker<S: Sequence>(
        in sessions: S
    ) -> StatusMarker? where S.Element == SessionSummary {
        var best: StatusMarker?
        for session in sessions {
            if hasUnread(for: session) {
                return .unread
            }
            switch activityMarker(for: session) {
            case .waiting:
                best = .waiting
            case .working:
                if best == nil {
                    best = .working
                }
            case .recent, .unread, nil:
                break
            }
        }
        return best
    }

    /// Preview slice for a collapsed smart group: strictly keeps the first `previewLimit` items
    /// so background status-dot changes never pop hidden rows in or out and shift sections below.
    /// Hidden activity is rolled up onto the "Show N more" row via `smartGroupHiddenStatusMarker`.
    static func smartGroupPreviewItems<T>(
        _ items: [T],
        previewLimit: Int,
        session: (T) -> SessionSummary
    ) -> [T] {
        _ = session
        guard items.count > previewLimit else { return items }
        return Array(items.prefix(previewLimit))
    }

    /// Rolled-up status dot (`Red > Yellow > Green`) for members currently hidden behind "Show N more".
    static func smartGroupHiddenStatusMarker<T>(
        _ items: [T],
        previewLimit: Int,
        session: (T) -> SessionSummary
    ) -> StatusMarker? {
        guard items.count > previewLimit else { return nil }
        return dominantStatusMarker(in: items.dropFirst(previewLimit).lazy.map(session))
    }

    /// Default expansion rule shared by Mac and iOS for Smart List groups and fallback:
    /// expands up to `defaultExpandedCount` leading groups (or the sole group if only one exists).
    /// Collapsed groups beyond the default limit stay calmly collapsed even when status dots appear
    /// because their inline and sticky headers already surface the rolled-up status dot.
    static func defaultSmartSectionExpanded<S: Sequence>(
        sectionID: String,
        sessions: S,
        orderedSmartSectionIDs: [String],
        defaultExpandedCount: Int
    ) -> Bool where S.Element == SessionSummary {
        _ = sessions
        if orderedSmartSectionIDs.count <= 1 {
            return true
        }
        if let idx = orderedSmartSectionIDs.firstIndex(of: sectionID) {
            return idx < defaultExpandedCount
        }
        return true
    }

    /// Remembers first-seen Smart List group and member order per host while honoring the host's
    /// persisted initial order so live `mtime` ticks, reconnects, and periodic `smartlist.snapshot`
    /// polls never reshuffle already-visible groups or sessions under the user's pointer.
    final class SmartListStableOrder {
        private var hostID: String?
        private var groupOrder = FirstSeenOrder()
        private var memberOrder = FirstSeenOrder()

        func reset(for hostID: String? = nil) {
            self.hostID = hostID
            groupOrder = FirstSeenOrder()
            memberOrder = FirstSeenOrder()
        }

        func migrate(from oldKey: String, to newKey: String) {
            memberOrder.migrate(from: oldKey, to: newKey)
        }

        func stabilize<Section, Item>(
            hostID: String,
            sections: [Section],
            hasSnapshot: Bool = true,
            resolveKey: (String) -> String = { $0 },
            sectionID: (Section) -> String,
            isMovableGroup: (Section) -> Bool,
            sectionLastActive: (Section) -> Double,
            items: (Section) -> [Item],
            itemKey: (Item) -> String,
            itemTime: (Item) -> Double,
            rebuildSection: (Section, [Item]) -> Section
        ) -> [Section] {
            if self.hostID != hostID {
                reset(for: hostID)
            }
            // Do not seed fallback-only cold-start rows before the first real snapshot arrives.
            guard hasSnapshot else { return sections }

            // Reconcile any provisional keys already stored in memberOrder whose alias
            // now points to a canonical key, even when incoming items only carry the canonical key.
            memberOrder.reconcileAliases(resolveKey: resolveKey)

            let seedGroups = groupOrder.isEmpty
            let seedMembers = memberOrder.isEmpty
            var leading: [Section] = []
            var movable: [(id: String, originalIndex: Int, section: Section)] = []

            for (idx, section) in sections.enumerated() {
                let rawItems = items(section)
                let stabilizedItems: [Item]
                if isMovableGroup(section) {
                    for item in rawItems {
                        let rawKey = itemKey(item)
                        let canonical = resolveKey(rawKey)
                        if canonical != rawKey {
                            memberOrder.migrate(from: rawKey, to: canonical)
                        }
                        memberOrder.register(id: canonical, time: itemTime(item), preserveInputOrder: seedMembers)
                    }
                    stabilizedItems = rawItems.enumerated().sorted { lhs, rhs in
                        let lk = resolveKey(itemKey(lhs.element))
                        let rk = resolveKey(itemKey(rhs.element))
                        let lr = memberOrder.rank[lk] ?? Int.max
                        let rr = memberOrder.rank[rk] ?? Int.max
                        if lr != rr { return lr < rr }
                        return lhs.offset < rhs.offset
                    }.map(\.element)
                } else {
                    stabilizedItems = rawItems
                }

                let rebuilt = rebuildSection(section, stabilizedItems)
                if isMovableGroup(section) {
                    let id = sectionID(section)
                    groupOrder.register(id: id, time: sectionLastActive(section), preserveInputOrder: seedGroups)
                    movable.append((id, idx, rebuilt))
                } else {
                    leading.append(rebuilt)
                }
            }

            movable.sort { lhs, rhs in
                let lr = groupOrder.rank[lhs.id] ?? Int.max
                let rr = groupOrder.rank[rhs.id] ?? Int.max
                if lr != rr { return lr < rr }
                return lhs.originalIndex < rhs.originalIndex
            }

            return leading + movable.map(\.section)
        }

        private struct FirstSeenOrder {
            private(set) var rank: [String: Int] = [:]
            private var ids: [String] = []
            private var firstSeenTime: [String: Double] = [:]

            var isEmpty: Bool { ids.isEmpty }

            mutating func reconcileAliases(resolveKey: (String) -> String) {
                var snapshot = ids
                var changed = false
                for idx in snapshot.indices {
                    let oldKey = snapshot[idx]
                    let nextKey = resolveKey(oldKey)
                    if !nextKey.isEmpty, nextKey != oldKey {
                        migrate(from: oldKey, to: nextKey)
                        changed = true
                    }
                }
                _ = changed
                snapshot.removeAll(keepingCapacity: false)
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

            mutating func retain(_ liveKeys: Set<String>) {
                guard !liveKeys.isEmpty || ids.isEmpty else {
                    ids.removeAll(keepingCapacity: false)
                    firstSeenTime.removeAll(keepingCapacity: false)
                    rank = [:]
                    return
                }
                let nextIDs = ids.filter { liveKeys.contains($0) }
                guard nextIDs.count != ids.count else { return }
                let kept = Set(nextIDs)
                firstSeenTime = firstSeenTime.filter { kept.contains($0.key) }
                ids = nextIDs
                rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            }

            mutating func registerNewcomersAtFront(_ entries: [(id: String, time: Double)]) {
                var fresh: [String] = []
                for (id, time) in entries where !id.isEmpty && firstSeenTime[id] == nil {
                    firstSeenTime[id] = time
                    fresh.append(id)
                }
                guard !fresh.isEmpty else { return }
                ids.insert(contentsOf: fresh, at: 0)
                rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            }

            mutating func register(id: String, time: Double, preserveInputOrder: Bool = false) {
                guard firstSeenTime[id] == nil else { return }
                let index: Int
                if preserveInputOrder {
                    index = ids.endIndex
                } else {
                    index = ids.firstIndex {
                        firstSeenTime[$0, default: 0] < time
                    } ?? ids.endIndex
                }
                ids.insert(id, at: index)
                firstSeenTime[id] = time
                rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            }
        }
    }

    /// Tracks focused/selected rows across section rebuilds so a row that moves into a
    /// folded destination section (or beyond its preview limit) is revealed without
    /// discarding selection or focus. Shared by Mac and iPhone.
    final class SmartListRevealTracker {
        private(set) var autoExpandedSectionIDs: Set<String> = []
        private(set) var autoExpandedFullSectionIDs: Set<String> = []
        private var previousSectionByKey: [String: String] = [:]

        func reset() {
            autoExpandedSectionIDs.removeAll()
            autoExpandedFullSectionIDs.removeAll()
            previousSectionByKey.removeAll()
        }

        func isAutoExpanded(_ sectionID: String) -> Bool {
            autoExpandedSectionIDs.contains(sectionID)
        }

        func isAutoFull(_ sectionID: String) -> Bool {
            autoExpandedFullSectionIDs.contains(sectionID)
        }

        func clearAutoExpansion(for sectionID: String) {
            autoExpandedSectionIDs.remove(sectionID)
            autoExpandedFullSectionIDs.remove(sectionID)
        }

        func clearAutoFull(for sectionID: String) {
            autoExpandedFullSectionIDs.remove(sectionID)
        }

        func markAutoExpanded(sectionID: String, full: Bool = false) {
            autoExpandedSectionIDs.insert(sectionID)
            if full {
                autoExpandedFullSectionIDs.insert(sectionID)
            }
        }

        /// Registers current section membership and reports keys whose section changed
        /// since the previous rebuild. The callback decides whether the destination
        /// needs auto-expansion/full reveal.
        func record(
            activeKeys: Set<String>,
            membership: [(id: String, keys: [String])],
            onMoved: (String, String) -> Void
        ) {
            var current: [String: String] = [:]
            for section in membership {
                for key in section.keys where current[key] == nil {
                    current[key] = section.id
                }
            }
            for key in activeKeys {
                guard let newSection = current[key] else { continue }
                if let oldSection = previousSectionByKey[key], oldSection != newSection {
                    onMoved(key, newSection)
                }
            }
            previousSectionByKey = current
        }
    }

    /// 列表时间：按 `mtime` 现算相对文案（刚刚 / N分钟前 / N小时前），超过一天用 `MM-dd HH:mm`。
    /// 与电脑端 `_format_relative_time` 同档；不直接用服务端绝对 `time` 字符串。
    static func timeLabel(for session: SessionSummary, now: Date = Date()) -> String {
        guard session.mtime > 0 else { return session.time }
        return relativeTimeLabel(mtime: session.mtime, now: now)
    }

    /// 可单测的相对时间格式化。
    static func relativeTimeLabel(mtime: Double, now: Date) -> String {
        let delta = now.timeIntervalSince1970 - mtime
        if delta < justNowSeconds {
            return String(localized: "sessions.time.just_now")
        }
        if delta < 3600 {
            let minutes = max(1, Int(delta / 60))
            return String(localized: "sessions.time.minutes_ago \(minutes)")
        }
        if delta < todaySeconds {
            let hours = max(1, Int(delta / 3600))
            return String(localized: "sessions.time.hours_ago \(hours)")
        }
        return olderDateFormatter.string(from: Date(timeIntervalSince1970: mtime))
    }

    /// Creating a DateFormatter costs ~50 µs; every list row re-render used to build one.
    /// Autoupdating locale and time zone keep a shared instance correct after a settings change.
    private static let olderDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let boldEmphasisRegex: NSRegularExpression = {
        do {
            return try NSRegularExpression(pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#)
        } catch {
            preconditionFailure("Invalid boldEmphasisRegex: \(error)")
        }
    }()

    /// 列表预览：按最新发言方展示最近一条消息（user 或 assistant），缺省或旧宿主回退优先助手再用户。
    static func preview(for session: SessionSummary) -> String {
        let rawSource: String
        switch session.lastMessageRole {
        case "user":
            rawSource = session.lastUser.isEmpty ? session.lastAgent : session.lastUser
        case "assistant":
            rawSource = session.lastAgent.isEmpty ? session.lastUser : session.lastAgent
        default:
            rawSource = session.lastAgent.isEmpty ? session.lastUser : session.lastAgent
        }
        let cleanedBody = HostPasteAttachment.body(rawSource)
        let source = cleanedBody.isEmpty ? rawSource : cleanedBody
        // A list excerpt is bounded; full source remains available in the conversation.
        let excerpt = String(source.prefix(1_024))
        let key = excerpt as NSString
        if let cached = previewCache.object(forKey: key) { return cached as String }
        // CJK punctuation beside emphasis delimiters can remain literal in CommonMark.
        let normalized: String
        if excerpt.contains("**") {
            let range = NSRange(excerpt.startIndex..<excerpt.endIndex, in: excerpt)
            normalized = boldEmphasisRegex.stringByReplacingMatches(in: excerpt, range: range, withTemplate: "$1")
        } else {
            normalized = excerpt
        }
        let parsed = try? AttributedString(
            markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
        let plain = parsed.map { String($0.characters) } ?? normalized
        let result = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        previewCache.setObject(result as NSString, forKey: key, cost: max(32, result.utf8.count * 2))
        return result
    }

    static func displayTitle(for session: SessionSummary) -> String {
        session.title.isEmpty ? session.key : session.title
    }

    enum LoopTier: Equatable {
        case light
        case medium
        case heavy
    }

    static func positiveLoopCount(for session: SessionSummary) -> Int? {
        guard let count = session.loopCount, count > 0 else { return nil }
        return count
    }

    static func compactLoopCount(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    static func loopTier(for count: Int) -> LoopTier {
        if count <= 3 { return .light }
        if count <= 30 { return .medium }
        return .heavy
    }
}
