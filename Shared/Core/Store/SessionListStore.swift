import Foundation
import Observation

/// 会话列表的分组、搜索与排序状态。
///
/// 分组规则：「等你回复」单独置顶，再是用户手动置顶，最后按今天 / 昨天 / 更早切时间档。
@MainActor
@Observable
final class SessionListStore {
    enum Section: Identifiable, Equatable {
        case waiting([SessionSummary])
        case pinned([SessionSummary])
        case today([SessionSummary])
        case yesterday([SessionSummary])
        case earlier([SessionSummary])
        case smartStagingNew([SessionSummary])
        case smartPinnedActive([SessionSummary])
        case smartGroup(id: String, name: String, desc: String, sessions: [SessionSummary])
        case smartFallback([SessionSummary])

        var id: String {
            switch self {
            case .waiting: "waiting"
            case .pinned: "pinned"
            case .today: "today"
            case .yesterday: "yesterday"
            case .earlier: "earlier"
            case .smartStagingNew: "smart-staging-new"
            case .smartPinnedActive: "smart-pinned-active"
            case let .smartGroup(id, _, _, _): "smart-group-\(id)"
            case .smartFallback: "smart-fallback"
            }
        }

        var sessions: [SessionSummary] {
            switch self {
            case let .waiting(items), let .pinned(items), let .today(items),
                 let .yesterday(items), let .earlier(items),
                 let .smartStagingNew(items), let .smartPinnedActive(items), let .smartFallback(items):
                items
            case let .smartGroup(_, _, _, items):
                items
            }
        }

        /// Only optimistically stage unseen live sessions that were active within this window,
        /// so stale pinned/out-of-window live sessions never get stuck in "Organizing".
        static let optimisticStagingRecencyWindow: TimeInterval = 300

        static func smartSections(
            snapshot: SmartListSnapshot?,
            sessions: [SessionSummary],
            now: TimeInterval = Date().timeIntervalSince1970,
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
            func resolve(
                _ members: [SmartListMember],
                seen: inout Set<String>,
                allowFallback: Bool
            ) -> [SessionSummary] {
                var items: [SessionSummary] = []
                for m in members {
                    let resolved = resolveKey(m.key)
                    if isDeleted(m.key) || isDeleted(resolved) || (!m.ref.isEmpty && isDeleted(m.ref)) {
                        continue
                    }
                    guard seen.insert(resolved).inserted else { continue }
                    if let live = byKey[resolved] ?? byKey[m.key] {
                        items.append(live)
                    } else if allowFallback {
                        let fallback = m.fallbackSessionSummary()
                        if ActiveRuntimeVisibility.isListVisible(fallback, installedIDs: installedRuntimeIDs) {
                            items.append(fallback)
                        }
                    }
                }
                return items
            }

            guard let snapshot else {
                let fallback = sessions.filter {
                    ActiveRuntimeVisibility.isListVisible($0) && !isDeleted($0.key) && !isDeleted(resolveKey($0.key))
                }
                return fallback.isEmpty ? [] : [.smartFallback(fallback)]
            }

            var seen = Set<String>()
            var result: [Section] = []
            var stagingItems = resolve(snapshot.stagingNew, seen: &seen, allowFallback: false)
            let pinnedItems = resolve(snapshot.pinnedActive, seen: &seen, allowFallback: allowEmbeddedFallback)
            var orderedSections: [(lastActiveAt: Double, section: Section)] = []
            for group in snapshot.groups {
                let items = resolve(group.sessions, seen: &seen, allowFallback: allowEmbeddedFallback)
                if !items.isEmpty {
                    let lastActive = items.map(\.mtime).max() ?? group.lastActiveAt
                    orderedSections.append((
                        lastActive,
                        .smartGroup(id: group.id, name: group.name, desc: group.desc, sessions: items)
                    ))
                }
            }
            let fallbackItems = resolve(snapshot.fallbackRecent, seen: &seen, allowFallback: allowEmbeddedFallback)
            if !fallbackItems.isEmpty {
                let fallbackLastActive = fallbackItems.map(\.mtime).max() ?? 0
                let fallbackEntry = (fallbackLastActive, Section.smartFallback(fallbackItems))
                if let insertIdx = orderedSections.firstIndex(where: { $0.lastActiveAt < fallbackLastActive }) {
                    orderedSections.insert(fallbackEntry, at: insertIdx)
                } else {
                    orderedSections.append(fallbackEntry)
                }
            }

            for s in sessions where ActiveRuntimeVisibility.isListVisible(s)
                && !isDeleted(s.key)
                && !isDeleted(resolveKey(s.key))
                && s.live
                && (now - s.mtime) <= optimisticStagingRecencyWindow
            {
                let resolved = resolveKey(s.key)
                if seen.insert(resolved).inserted {
                    stagingItems.insert(s, at: 0)
                }
            }

            if !stagingItems.isEmpty { result.append(.smartStagingNew(stagingItems)) }
            if !pinnedItems.isEmpty { result.append(.smartPinnedActive(pinnedItems)) }
            result.append(contentsOf: orderedSections.map(\.section))
            if result.isEmpty {
                let fallback = sessions.filter {
                    ActiveRuntimeVisibility.isListVisible($0) && !isDeleted($0.key) && !isDeleted(resolveKey($0.key))
                }
                if !fallback.isEmpty { result.append(.smartFallback(fallback)) }
            }
            return result
        }
    }

    private(set) var installedRuntimes: [RuntimeEntry]?
    private(set) var installedRuntimeIDs: Set<String>?
    private(set) var sections: [Section] = []
    private(set) var windowSessions: [SessionSummary] = []
    private(set) var waitingCount: Int = 0
    private(set) var unreadCount: Int = 0
    /// Red unread and yellow waiting are independent dots, even on the same row.
    var appIconBadgeCount: Int { unreadCount + waitingCount }
    private(set) var windowRevision: UInt64 = 0
    private(set) var version: String = ""
    var searchQuery: String = "" {
        didSet {
            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchKeys = nil
                lastServerQuery = ""
                pruneUnownedRecords()
            }
            rebuildSections()
        }
    }

    @ObservationIgnored private var hostID: String = ""
    /// One metadata record per host and canonical session identity. Window membership
    /// is kept separately so search and an opened detail never own competing copies.
    @ObservationIgnored private var recordsByKey: [String: SessionSummary] = [:]
    @ObservationIgnored private var listKeys: [String] = []
    @ObservationIgnored private var searchKeys: [String]?
    @ObservationIgnored private var lastServerQuery: String = ""
    @ObservationIgnored private var openedKeys: Set<String> = []
    /// Explicit visits outlive replacement host windows; search previews do not.
    @ObservationIgnored private var revealedKeys: [String] = []
    static let maxRevealedSessions = 100
    #if DEBUG
    /// Warm-switch diagnostics: how often a full rebuild produced an identical
    /// section list and skipped the publish.
    static var sectionRebuilds = 0
    static var sectionSkips = 0
    static func resetSectionCounters() {
        sectionRebuilds = 0
        sectionSkips = 0
    }
    #endif
    /// Provisional → canonical redirects so an open detail keeps resolving after migrate.
    @ObservationIgnored private var aliasByKey: [String: String] = [:]
    /// First-seen stable ordering for chronological list sections (matches desktop/TUI stability).
    @ObservationIgnored private var stableOrder = DesktopSidebarProjection.StableOrder()
    @ObservationIgnored private var revisionByKey: [String: UInt64] = [:]
    @ObservationIgnored private var acceptedRevision: UInt64 = 0
    /// Host-confirmed deletions outlive reconnects and delayed list/search events.
    @ObservationIgnored private var deletedKeys: Set<String> = []
    /// Sessions acknowledged on this client while red, with the activity time seen then.
    /// A host row still saying unread for that activity is a stale echo of the
    /// pre-read state; newer activity brings the dot back.
    @ObservationIgnored private var locallyReadMtime: [String: Double] = [:]
    /// Optimistic/queued user prompts sent from this client before the runtime
    /// flushes them to disk. Keeps list previews consistent with the open chat
    /// until host metadata confirms the same prompt or advances to a newer reply.
    private struct LocalSentPrompt {
        let text: String
        let normalizedKey: String
        let sentAt: Double
    }
    @ObservationIgnored private var locallySentPrompts: [String: LocalSentPrompt] = [:]
    @Observable
    fileprivate final class SessionSlot {
        var revision: UInt64 = 0
    }
    @ObservationIgnored private var sessionSlots: [String: SessionSlot] = [:]
    /// Bumped only when host switches or installed runtimes change so per-session
    /// detail observers stay idle during unrelated session metadata updates.
    private var installedRuntimeEpoch: UInt64 = 0
    /// Bumped on every metadata merge so SwiftUI detail headers invalidate reliably.
    private(set) var metadataEpoch: UInt64 = 0
    private(set) var presentationDate: Date
    private(set) var presentationCalendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let currentCalendar: () -> Calendar

    init(now: @escaping () -> Date = { Date() }, calendar: @escaping () -> Calendar = { .current }) {
        self.now = now
        currentCalendar = calendar
        presentationDate = now()
        presentationCalendar = calendar()
    }

    /// Date buckets are local presentation, independent of the host's data version.
    func refreshCalendar() {
        if updateCalendarContext() { rebuildSections() }
    }

    @discardableResult
    private func updateCalendarContext() -> Bool {
        let date = now()
        let calendar = currentCalendar()
        guard calendar != presentationCalendar
            || calendar.startOfDay(for: date) != calendar.startOfDay(for: presentationDate) else { return false }
        presentationDate = date
        presentationCalendar = calendar
        return true
    }

    func loadPersisted(hostID: String, runtimes: [RuntimeEntry]? = nil) {
        refreshCalendar()
        guard self.hostID != hostID else { return }
        if self.hostID != hostID {
            recordsByKey.removeAll()
            listKeys.removeAll()
            searchKeys = nil
            lastServerQuery = ""
            openedKeys.removeAll()
            revealedKeys.removeAll()
            aliasByKey.removeAll()
            stableOrder = DesktopSidebarProjection.StableOrder()
            revisionByKey.removeAll()
            acceptedRevision = 0
            deletedKeys.removeAll()
            locallyReadMtime.removeAll()
            locallySentPrompts.removeAll()
            version = ""
            searchQuery = ""
            metadataEpoch &+= 1
            installedRuntimeEpoch &+= 1
            sessionSlots.removeAll()
        }
        self.hostID = hostID
        updateInstalledRuntimes(runtimes)
        guard let cached = SessionListCache.load(hostID: hostID) else {
            rebuildSections()
            return
        }
        version = cached.version
        aliasByKey = cached.aliases ?? [:]
        listKeys = Self.uniqueKeys(cached.sessions.map(\.key))
        revealedKeys = Array(Self.uniqueKeys(cached.revealedKeys ?? []).suffix(Self.maxRevealedSessions))
        for session in cached.sessions where ActiveRuntimeVisibility.isListVisible(session) {
            recordsByKey[session.key] = session
        }
        rebuildSections()
    }

    /// Whether this store has already accepted a live host revision in this process.
    var hasAcceptedServerRevision: Bool { acceptedRevision > 0 }

    /// Explicitly rebases chronological section order to current recency (e.g. pull-to-refresh).
    func resetStableOrder() {
        stableOrder = DesktopSidebarProjection.StableOrder()
        rebuildSections()
    }

    /// Host revisions are process-local. A replacement connection starts a new
    /// ordering epoch without discarding offline rows or titles.
    /// On initial cold start (`preserveCachedVersion: true`), retain the cached
    /// content-hash `version` so the first `sessions.watch` can return `unchanged: true`
    /// and skip full list serialization/decoding/redraw when nothing changed.
    func beginConnectionEpoch(preserveCachedVersion: Bool = false) {
        acceptedRevision = 0
        revisionByKey.removeAll()
        if !preserveCachedVersion {
            version = ""
        }
    }

    func updateInstalledRuntimes(_ runtimes: [RuntimeEntry]?) {
        let installed = runtimes?.filter(\.isInstalled)
        guard installedRuntimes != installed else { return }
        installedRuntimes = installed
        installedRuntimeIDs = installed.map { Set($0.map { $0.id.lowercased() }) }
        metadataEpoch &+= 1
        installedRuntimeEpoch &+= 1
        rebuildSections()
    }

    func isRuntimeVisible(_ session: SessionSummary) -> Bool {
        ActiveRuntimeVisibility.isListVisible(session, installedIDs: installedRuntimeIDs)
    }

    @discardableResult
    func applyListResponse(_ response: SessionsListResponse, persist: Bool = true) -> Bool {
        let calendarChanged = updateCalendarContext()
        // Ordering covers the entire reply, including aliases and retirement.
        // A delayed unchanged reply must not mutate a newer metadata epoch.
        if let revision = response.revision, revision < acceptedRevision { return false }
        if let revision = response.revision { acceptedRevision = revision }
        if let runtimes = response.runtimes { updateInstalledRuntimes(runtimes) }
        // Install canonical evidence before migration, otherwise an old green
        // placeholder is copied to an out-of-window canonical identity.
        var mutated = false
        for session in response.retainedSessions ?? [] {
            if merge(session, revision: response.revision, bumpEpoch: false) { mutated = true }
        }
        let aliasesChanged = applyAliases(response.aliases)
        var missingRemoved = false
        for key in response.missingKeys ?? [] where revealedKeys.contains(key) {
            removeSession(key: key, confirmedDeletion: false)
            missingRemoved = true
        }
        if mutated { metadataEpoch &+= 1 }
        let anyPriorMutation = mutated || aliasesChanged || missingRemoved
        if response.unchanged {
            var versionChanged = false
            if let next = response.version, !next.isEmpty, next != version {
                version = next
                versionChanged = true
            }
            if persist && (anyPriorMutation || versionChanged) { persistIfNeeded() }
            if anyPriorMutation || calendarChanged { rebuildSections() }
            return true
        }
        replaceWindow(response.sessions, version: response.version, revision: response.revision, persist: persist, priorMutation: anyPriorMutation)
        return true
    }

    /// Follow host-authoritative provisional → canonical keys.
    @discardableResult
    func applyAliases(_ aliases: [String: String]?) -> Bool {
        guard let aliases, !aliases.isEmpty else { return false }
        var migrated = false
        for (old, new) in aliases.sorted(by: { $0.key < $1.key }) {
            guard !old.isEmpty, !new.isEmpty, old != new else { continue }
            // Cheap guard: hosts repeat every live pane alias, but only keys this
            // client actually holds can change a row or a detail route.
            let held = recordsByKey[old] != nil
                || listKeys.contains(old)
                || revealedKeys.contains(old)
                || openedKeys.contains(old)
                || deletedKeys.contains(old)
                || aliasByKey[old] != nil
            guard held, aliasByKey[old] != new else { continue }
            migrateSession(from: old, to: new)
            migrated = true
        }
        return migrated
    }

    func updateSessions(_ sessions: [SessionSummary]) {
        replaceWindow(sessions, version: version, revision: nil, persist: true)
    }

    func applySearchHits(_ sessions: [SessionSummary], query: String) {
        lastServerQuery = query
        var mutated = false
        for session in sessions {
            if merge(session, bumpEpoch: false) { mutated = true }
        }
        searchKeys = Self.uniqueKeys(sessions.map { resolvedKey($0.key) })
        if pruneUnownedRecords() || mutated {
            metadataEpoch &+= 1
            installedRuntimeEpoch &+= 1
            sessionSlots.removeAll()
        }
        rebuildSections()
    }

    /// Immediately reflects a locally staged/queued user prompt in the session list
    /// so sidebar and list row previews stay consistent with the open conversation
    /// before the runtime flushes the prompt to disk.
    func recordLocalUserPrompt(for key: String, text: String, timestamp: Double) {
        let trimmed = ConversationMessageMerge.normalizedText(text)
        guard !trimmed.isEmpty, !ConversationMessagePolicy.isInjectedUserPrompt(trimmed) else { return }
        let resolved = resolvedKey(key)
        let pending = LocalSentPrompt(
            text: trimmed,
            normalizedKey: ConversationMessageMerge.identityKey(role: "user", text: trimmed),
            sentAt: timestamp
        )
        locallySentPrompts[resolved] = pending
        guard let current = recordsByKey[resolved] else { return }
        let updated = current.withOptimisticUserPrompt(
            trimmed,
            mtime: max(current.mtime, timestamp)
        )
        guard updated != current else { return }
        recordsByKey[resolved] = updated
        bumpSessionSlot(for: resolved, also: key)
        metadataEpoch &+= 1
        persistIfNeeded()
        rebuildSections()
    }

    /// Reconciles authoritative live/attention/marker state received on a
    /// `session.watch` baseline or session watch event back into the shared
    /// session record. Keeps compact detail views accurate even while the
    /// sidebar feed is deactivated offscreen.
    func reconcileConversationState(
        for key: String,
        live: Bool?,
        attention: AttentionKind?,
        marker: String?
    ) {
        let resolved = resolvedKey(key)
        guard let current = recordsByKey[resolved] else { return }
        let nextLive = live ?? current.live
        let nextAttention = attention ?? current.attention
        let nextMarker: String?
        if let marker {
            nextMarker = marker
        } else if let attention {
            switch attention {
            case .working:
                nextMarker = "working"
            case .waiting:
                nextMarker = "waiting"
            case .unread:
                nextMarker = "unread"
            case .none:
                let currentRaw = current.marker?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if currentRaw == "working" || currentRaw == "waiting" || currentRaw == "unread" {
                    nextMarker = ""
                } else {
                    nextMarker = current.marker
                }
            }
        } else {
            nextMarker = current.marker
        }
        var updated = current.reconcilingConversationState(
            live: nextLive,
            attention: nextAttention,
            marker: nextMarker
        )
        if let readAt = locallyReadMtime[resolved], updated.isUnread, updated.mtime <= readAt {
            updated = updated.clearingUnread()
        }
        guard updated != current else { return }
        recordsByKey[resolved] = updated
        bumpSessionSlot(for: resolved, also: key)
        metadataEpoch &+= 1
        persistIfNeeded()
        rebuildSections()
    }

    func patchSession(_ session: SessionSummary, revision: UInt64? = nil) {
        let key = resolvedKey(session.key)
        let normalized = session.key == key ? session : session.replacingKey(key)
        if !listKeys.contains(key) { listKeys.append(key) }
        merge(normalized, revision: revision)
        persistIfNeeded()
        rebuildSections()
    }

    func applySessionEvent(_ session: SessionSummary, revision: UInt64? = nil) {
        guard revision.map({ $0 >= acceptedRevision }) ?? true else { return }
        if let revision { acceptedRevision = revision }
        let key = resolvedKey(session.key)
        let normalized = session.key == key ? session : session.replacingKey(key)
        if !listKeys.contains(key), openedKeys.contains(key) || openedKeys.contains(session.key) {
            // A watched detail may legitimately be outside the current list window.
            // Keep its record without changing list membership.
            merge(normalized, revision: revision)
            rebuildSections()
        } else {
            patchSession(normalized, revision: revision)
        }
    }

    func removeSession(key: String, confirmedDeletion: Bool = true) {
        let resolved = resolvedKey(key)
        if confirmedDeletion {
            deletedKeys.formUnion([key, resolved])
            for (alias, target) in aliasByKey where target == key || target == resolved {
                deletedKeys.insert(alias)
            }
        }
        listKeys.removeAll { $0 == key || $0 == resolved }
        searchKeys?.removeAll { $0 == key || $0 == resolved }
        openedKeys.remove(key)
        openedKeys.remove(resolved)
        revealedKeys.removeAll { $0 == key || $0 == resolved }
        recordsByKey[key] = nil
        recordsByKey[resolved] = nil
        bumpSessionSlot(for: resolved, also: key)
        revisionByKey[key] = nil
        revisionByKey[resolved] = nil
        locallyReadMtime[key] = nil
        locallyReadMtime[resolved] = nil
        locallySentPrompts[key] = nil
        locallySentPrompts[resolved] = nil
        aliasByKey[key] = nil
        for (alias, target) in aliasByKey where target == key || target == resolved {
            aliasByKey[alias] = nil
        }
        metadataEpoch &+= 1
        persistIfNeeded()
        rebuildSections()
    }

    /// Opening or manually scrolling a session clears red here before the host
    /// confirms. The result gates the scroll path's RPC, avoiding per-frame writes.
    @discardableResult
    func markReadLocally(key: String) -> Bool {
        let key = resolvedKey(key)
        guard let current = recordsByKey[key], current.isUnread else { return false }
        locallyReadMtime[key] = current.mtime
        recordsByKey[key] = current.clearingUnread()
        bumpSessionSlot(for: key)
        metadataEpoch &+= 1
        persistIfNeeded()
        rebuildSections()
        return true
    }

    func session(for key: String) -> SessionSummary? {
        _ = metadataEpoch
        guard let found = recordsByKey[resolvedKey(key)],
              isRuntimeVisible(found)
        else { return nil }
        return found
    }

    /// Key-scoped observation lookup for detail panes: invalidates only when
    /// this specific session (or host/installed runtimes) changes, rather than
    /// waking every dormant retained pane on unrelated list metadata updates.
    func observedSession(for key: String) -> SessionSummary? {
        _ = installedRuntimeEpoch
        let resolved = resolvedKey(key)
        _ = slot(for: key).revision
        if resolved != key {
            _ = slot(for: resolved).revision
        }
        guard let found = recordsByKey[resolved],
              isRuntimeVisible(found)
        else { return nil }
        return found
    }

    private func slot(for key: String) -> SessionSlot {
        if let existing = sessionSlots[key] { return existing }
        let created = SessionSlot()
        sessionSlots[key] = created
        return created
    }

    private func bumpSessionSlot(for primary: String, also secondary: String? = nil) {
        sessionSlots[primary]?.revision &+= 1
        if let secondary, secondary != primary {
            sessionSlots[secondary]?.revision &+= 1
        }
    }

    /// Deleted on this client; search results and smart-list snapshots must not resurrect it.
    func isDeleted(_ key: String) -> Bool {
        _ = metadataEpoch
        return deletedKeys.contains(key) || deletedKeys.contains(resolvedKey(key))
    }

    func rememberOpened(_ session: SessionSummary) {
        openedKeys.insert(session.key)
        openedKeys.insert(resolvedKey(session.key))
    }

    /// A deliberate open joins ordinary navigation without modifying activity.
    /// Keep preview retention separate: rendering a search row is not a visit.
    func revealSession(_ session: SessionSummary) {
        guard !isDeleted(session.key), isRuntimeVisible(session) else { return }
        let key = resolvedKey(session.key)
        revealedKeys.removeAll { $0 == key }
        revealedKeys.append(key)
        if revealedKeys.count > Self.maxRevealedSessions {
            revealedKeys.removeFirst(revealedKeys.count - Self.maxRevealedSessions)
        }
        merge(session.key == key ? session : session.replacingKey(key))
        rememberOpened(session)
        pruneUnownedRecords()
        persistIfNeeded()
        rebuildSections()
    }

    func forgetOpened(key: String) {
        openedKeys.remove(key)
        openedKeys.remove(resolvedKey(key))
        pruneUnownedRecords()
    }

    /// Decode a single-session host patch from either `summary` or `session` object shapes.
    static func sessionPatch(from eventData: [String: Any]) -> (SessionSummary, UInt64?)? {
        let patch: [String: Any]?
        if let summary = eventData["summary"] as? [String: Any] {
            patch = summary
        } else if let session = eventData["session"] as? [String: Any] {
            patch = session
        } else {
            patch = nil
        }
        guard let patch,
              let session = try? RemoteJSONDecoder.decode(SessionSummary.self, from: patch)
        else { return nil }
        return (session, revision(from: eventData))
    }

    static func revision(from eventData: [String: Any]) -> UInt64? {
        if let number = eventData["revision"] as? NSNumber {
            return UInt64(max(0, number.int64Value))
        }
        if let value = eventData["revision"] as? Int {
            return UInt64(max(0, value))
        }
        if let value = eventData["revision"] as? Double {
            return UInt64(max(0, value))
        }
        if let number = eventData["epoch"] as? NSNumber {
            return UInt64(max(0, number.int64Value))
        }
        return nil
    }

    /// The canonical key a provisional key was promoted to (itself otherwise).
    func resolvedKey(_ key: String) -> String {
        var current = key
        var seen = Set<String>()
        while let next = aliasByKey[current], !seen.contains(current) {
            seen.insert(current)
            current = next
        }
        return current
    }

    private var browsableKeys: [String] { Self.uniqueKeys(listKeys + revealedKeys) }

    /// Explicit visits need separate reconciliation; window absence is not deletion.
    var retainedSessionKeys: [String] { Self.uniqueKeys(revealedKeys.map { resolvedKey($0) }) }

    var filteredSessions: [SessionSummary] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return windowSessions }
        let sourceKeys: [String]
        if lastServerQuery == searchQuery, let hits = searchKeys { sourceKeys = hits }
        else { sourceKeys = browsableKeys }
        return sourceKeys.compactMap { recordsByKey[$0] }.filter { session in
            isRuntimeVisible(session)
                && session.matches(query: searchQuery)
        }
    }

    private func replaceWindow(
        _ sessions: [SessionSummary],
        version: String?,
        revision: UInt64?,
        persist: Bool,
        priorMutation: Bool = false
    ) {
        if let revision, revision < acceptedRevision { return }
        if let revision { acceptedRevision = revision }
        // If the host emits both an old key and its previously aliased target in the
        // same snapshot, they are two distinct live sessions — evict the stale alias
        // so the provisional session can never collide with or overwrite the canonical one.
        let rawIncomingKeys = Set(sessions.map(\.key))
        var staleAliasesEvicted = false
        for (oldKey, targetKey) in aliasByKey where rawIncomingKeys.contains(oldKey) && rawIncomingKeys.contains(targetKey) {
            aliasByKey[oldKey] = nil
            staleAliasesEvicted = true
        }
        let nextKeys = Self.uniqueKeys(sessions.map { resolvedKey($0.key) })
        let keysChanged = nextKeys != listKeys
        listKeys = nextKeys
        var anyMutated = false
        for session in sessions {
            if merge(session, revision: revision, bumpEpoch: false) { anyMutated = true }
        }
        var versionChanged = false
        if let next = version, !next.isEmpty, next != self.version {
            self.version = next
            versionChanged = true
        }
        let pruned = pruneUnownedRecords()
        if anyMutated || keysChanged || pruned {
            metadataEpoch &+= 1
            installedRuntimeEpoch &+= 1
            sessionSlots.removeAll()
        }
        if persist && (priorMutation || anyMutated || keysChanged || pruned || versionChanged || staleAliasesEvicted) {
            persistIfNeeded()
        }
        rebuildSections()
    }

    /// Current surfaces own metadata; historical searches are not a second archive.
    @discardableResult
    private func pruneUnownedRecords() -> Bool {
        let retained = Set(browsableKeys + (searchKeys ?? [])).union(openedKeys.map { resolvedKey($0) })
        var removed = false
        for key in recordsByKey.keys where !retained.contains(key) {
            recordsByKey[key] = nil
            revisionByKey[key] = nil
            locallyReadMtime[key] = nil
            locallySentPrompts[key] = nil
            removed = true
        }
        for (alias, target) in aliasByKey where !retained.contains(target) {
            aliasByKey[alias] = nil
            removed = true
        }
        return removed
    }

    private func persistIfNeeded() {
        guard !hostID.isEmpty else { return }
        SessionListCache.save(
            hostID: hostID,
            snapshot: SessionListSnapshot(
                version: version,
                sessions: browsableKeys.compactMap { recordsByKey[$0] },
                revealedKeys: revealedKeys,
                aliases: aliasByKey
            )
        )
    }

    /// Merge a host record without allowing a late response to erase a durable title.
    /// Dormant runtimes are never stored: this single choke point covers live
    /// lists, search hits, single patches, and watched events. Any pre-existing
    /// record under the key is purged so legacy snapshots cannot linger in memory;
    /// the next persist rewrites the snapshot without them (host files untouched).
    @discardableResult
    private func merge(_ incoming: SessionSummary, revision: UInt64? = nil, bumpEpoch: Bool = true) -> Bool {
        let key = resolvedKey(incoming.key)
        guard !deletedKeys.contains(incoming.key), !deletedKeys.contains(key) else { return false }
        guard ActiveRuntimeVisibility.isListVisible(incoming) else {
            let hadRecord = recordsByKey.removeValue(forKey: key) != nil
            revisionByKey[key] = nil
            if hadRecord {
                bumpSessionSlot(for: key, also: incoming.key)
                if bumpEpoch { metadataEpoch &+= 1 }
            }
            return hadRecord
        }
        if let revision, let previous = revisionByKey[key], revision < previous { return false }
        // Never allow an aliased provisional summary (no Corral ID, zero history) to
        // overwrite an already-known canonical session record.
        if incoming.key != key,
           let current = recordsByKey[key],
           incoming.resolvedCorralID.isEmpty,
           !current.resolvedCorralID.isEmpty {
            return false
        }
        var merged = incoming
        if merged.key != key {
            merged = incoming.replacingKey(key)
        }
        if let current = recordsByKey[key], merged.title.isEmpty, !current.title.isEmpty {
            merged.title = current.title
        }
        if let readAt = locallyReadMtime[key] {
            if merged.isUnread, merged.mtime <= readAt {
                merged = merged.clearingUnread()
            } else {
                locallyReadMtime[key] = nil
            }
        }
        if let pending = locallySentPrompts[key] {
            let incomingUserKey = ConversationMessageMerge.identityKey(role: "user", text: merged.lastUser)
            let hostConfirmedPrompt = incomingUserKey == pending.normalizedKey
            let hostAdvancedToNewerReply = merged.lastMessageRole == "assistant"
                && !merged.lastAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && merged.mtime > pending.sentAt
            if hostConfirmedPrompt || hostAdvancedToNewerReply {
                locallySentPrompts[key] = nil
            } else {
                merged = merged.withOptimisticUserPrompt(
                    pending.text,
                    mtime: max(merged.mtime, pending.sentAt)
                )
            }
        }
        if let revision { revisionByKey[key] = revision }
        guard recordsByKey[key] != merged else { return false }
        recordsByKey[key] = merged
        bumpSessionSlot(for: key, also: incoming.key)
        if bumpEpoch { metadataEpoch &+= 1 }
        return true
    }

    /// Keep provisional detail routes alive when the host promotes them to a canonical key.
    func migrateSession(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if deletedKeys.contains(oldKey) || deletedKeys.contains(resolvedKey(oldKey))
            || deletedKeys.contains(newKey) || deletedKeys.contains(resolvedKey(newKey)) {
            aliasByKey[oldKey] = newKey
        stableOrder.migrate(from: oldKey, to: newKey)
            removeSession(key: oldKey)
            return
        }
        aliasByKey[oldKey] = newKey
        stableOrder.migrate(from: oldKey, to: newKey)
        for (alias, target) in aliasByKey where target == oldKey {
            aliasByKey[alias] = newKey
        }
        if recordsByKey[newKey] == nil, let old = recordsByKey[oldKey] {
            // The host's canonical payload will replace this identity on the next event.
            recordsByKey[newKey] = old.replacingKey(newKey)
        }
        if let target = recordsByKey[newKey],
           !ActiveRuntimeVisibility.isListVisible(target) {
            // Canonical identity is dormant: keep the alias so the old key still
            // resolves, but hold no record, list, or search membership and persist
            // without it. Lookups stay unroutable (see `session(for:)`).
            recordsByKey[newKey] = nil
            revisionByKey[newKey] = nil
            listKeys.removeAll { $0 == oldKey || $0 == newKey }
            revealedKeys.removeAll { $0 == oldKey || $0 == newKey }
            searchKeys?.removeAll { $0 == oldKey || $0 == newKey }
            metadataEpoch &+= 1
            bumpSessionSlot(for: newKey, also: oldKey)
            persistIfNeeded()
            rebuildSections()
            return
        }
        recordsByKey[oldKey] = nil
        bumpSessionSlot(for: newKey, also: oldKey)
        if let readMtime = locallyReadMtime.removeValue(forKey: oldKey) {
            locallyReadMtime[newKey] = max(locallyReadMtime[newKey] ?? 0, readMtime)
        }
        if let sentPrompt = locallySentPrompts.removeValue(forKey: oldKey) {
            if let existing = locallySentPrompts[newKey], existing.sentAt > sentPrompt.sentAt {
                // Keep newer prompt already recorded under the canonical key.
            } else {
                locallySentPrompts[newKey] = sentPrompt
            }
        }
        ConversationTailCache.migrateLocalPending(hostID: hostID, from: oldKey, to: newKey)
        revisionByKey[newKey] = max(revisionByKey[newKey] ?? 0, revisionByKey[oldKey] ?? 0)
        revisionByKey[oldKey] = nil
        listKeys = Self.uniqueKeys(listKeys.map { $0 == oldKey ? newKey : $0 })
        revealedKeys = Self.uniqueKeys(revealedKeys.map { $0 == oldKey ? newKey : $0 })
        searchKeys = searchKeys.map { Self.uniqueKeys($0.map { $0 == oldKey ? newKey : $0 }) }
        if openedKeys.remove(oldKey) != nil { openedKeys.insert(newKey) }
        metadataEpoch &+= 1
        persistIfNeeded()
        rebuildSections()
    }

    /// A key may appear once: duplicate identities make native lists draw
    /// rows on top of one another.
    private static func uniqueKeys(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.filter { seen.insert($0).inserted }
    }

    private func rebuildSections() {
        updateCalendarContext()
        let nextWindow = browsableKeys.compactMap { recordsByKey[$0] }.filter { isRuntimeVisible($0) }
        if nextWindow != windowSessions {
            windowSessions = nextWindow
            windowRevision &+= 1
            var nextWaiting = 0
            var nextUnread = 0
            for session in nextWindow {
                if SessionPresentation.activityMarker(for: session) == .waiting { nextWaiting += 1 }
                if SessionPresentation.hasUnread(for: session) { nextUnread += 1 }
            }
            if nextWaiting != waitingCount { waitingCount = nextWaiting }
            if nextUnread != unreadCount { unreadCount = nextUnread }
        }
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = needle.isEmpty ? nextWindow : filteredSessions
        stableOrder.register(nextWindow.sorted(by: Self.byRecency))
        let stableSort: (SessionSummary, SessionSummary) -> Bool = { [stableOrder] lhs, rhs in
            let lp = stableOrder.position(of: lhs.key)
            let rp = stableOrder.position(of: rhs.key)
            if lp != rp { return lp < rp }
            return Self.byRecency(lhs, rhs)
        }
        // Waiting membership follows the activity dot only; an independent red
        // unread overlay never moves a session in or out of this section.
        let waiting = source
            .filter { SessionPresentation.activityMarker(for: $0) == .waiting }
            .sorted(by: stableSort)

        let pinned = source
            .filter { SessionPresentation.activityMarker(for: $0) != .waiting && ($0.pinned == true || $0.group?.pinned == true) }
            .sorted(by: stableSort)

        let remaining = source.filter { session in
            SessionPresentation.activityMarker(for: session) != .waiting
                && session.pinned != true
                && session.group?.pinned != true
        }

        var today: [SessionSummary] = []
        var yesterday: [SessionSummary] = []
        var earlier: [SessionSummary] = []
        let calendar = presentationCalendar
        let startOfToday = calendar.startOfDay(for: presentationDate)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday)

        for session in remaining.sorted(by: stableSort) {
            switch timeBucket(for: session.mtime, today: startOfToday, yesterday: startOfYesterday) {
            case .today: today.append(session)
            case .yesterday: yesterday.append(session)
            case .earlier: earlier.append(session)
            }
        }

        var built: [Section] = []
        if !waiting.isEmpty { built.append(.waiting(waiting)) }
        if !pinned.isEmpty { built.append(.pinned(pinned)) }
        if !today.isEmpty { built.append(.today(today)) }
        if !yesterday.isEmpty { built.append(.yesterday(yesterday)) }
        if !earlier.isEmpty { built.append(.earlier(earlier)) }
        // Observation notifies on equal writes: an unchanged rebuild must not
        // publish a new sections value and re-drive every list subscriber.
        let sectionsChanged = built != sections
        if sectionsChanged {
            sections = built
        }
        #if DEBUG
        if sectionsChanged {
            SessionListStore.sectionRebuilds &+= 1
        } else {
            SessionListStore.sectionSkips &+= 1
        }
        #endif
    }

    private enum TimeBucket {
        case today, yesterday, earlier
    }

    private func timeBucket(for mtime: Double, today: Date, yesterday: Date?) -> TimeBucket {
        guard mtime > 0 else { return .earlier }
        let date = Date(timeIntervalSince1970: mtime)
        if date >= today { return .today }
        if let yesterday, date >= yesterday { return .yesterday }
        return .earlier
    }

    private static func byRecency(_ lhs: SessionSummary, _ rhs: SessionSummary) -> Bool {
        if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
        return lhs.key > rhs.key
    }
}

private extension SessionSummary {
    var isUnread: Bool {
        SessionPresentation.hasUnread(for: self)
    }

    /// The same row with only the red unread state removed. A waiting/working
    /// activity behind the red overlay is preserved untouched.
    func clearingUnread() -> SessionSummary {
        let isUnreadMarker = marker?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "unread"
        return SessionSummary(
            key: key, runtime: runtime, sessionID: sessionID, shortID: shortID,
            corralID: corralID,
            title: title, cwd: cwd, cwdDisplay: cwdDisplay, mtime: mtime, time: time,
            sizeKB: sizeKB, status: status, live: live, hosted: hosted,
            attention: attention == .unread ? .none : attention,
            lastUser: lastUser, lastAgent: lastAgent, lastMessageRole: lastMessageRole,
            rich: rich, group: group,
            pinned: pinned, marker: isUnreadMarker ? "" : marker,
            needsAttention: needsAttention, completionID: completionID,
            loopCount: loopCount
        )
    }

    func withOptimisticUserPrompt(_ text: String, mtime: Double) -> SessionSummary {
        SessionSummary(
            key: key, runtime: runtime, sessionID: sessionID, shortID: shortID,
            corralID: corralID,
            title: title, cwd: cwd, cwdDisplay: cwdDisplay, mtime: mtime, time: time,
            sizeKB: sizeKB, status: status, live: live, hosted: hosted,
            attention: attention,
            lastUser: text, lastAgent: lastAgent, lastMessageRole: "user",
            rich: rich, group: group,
            pinned: pinned, marker: marker,
            needsAttention: needsAttention, completionID: completionID,
            loopCount: loopCount
        )
    }

    func reconcilingConversationState(
        live: Bool,
        attention: AttentionKind,
        marker: String?
    ) -> SessionSummary {
        SessionSummary(
            key: key, runtime: runtime, sessionID: sessionID, shortID: shortID,
            corralID: corralID,
            title: title, cwd: cwd, cwdDisplay: cwdDisplay, mtime: mtime, time: time,
            sizeKB: sizeKB, status: status, live: live, hosted: hosted,
            attention: attention,
            lastUser: lastUser, lastAgent: lastAgent, lastMessageRole: lastMessageRole,
            rich: rich, group: group,
            pinned: pinned, marker: marker,
            needsAttention: needsAttention, completionID: completionID,
            loopCount: loopCount
        )
    }
}
