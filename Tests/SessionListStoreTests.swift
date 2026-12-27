import Foundation
import Observation
@testable import Corral
import XCTest

@MainActor
final class SessionListStoreTests: XCTestCase {
    private var scratch: URL!

    func testInstalledCatalogHidesCachedVisitsWithoutRetiringThem() throws {
        let store = SessionListStore()
        let claude = RuntimeEntry(id: "claude", name: "Claude", available: true)
        let pi = RuntimeEntry(id: "pi", name: "Pi", available: true)
        let installed = SessionSummary(key: "claude:1", runtime: "claude", title: "Example")
        let old = SessionSummary(key: "pi:1", title: "Example visit")
        store.loadPersisted(hostID: "runtime-visibility", runtimes: [claude, pi])
        store.updateSessions([installed, old])
        store.revealSession(old)
        store.applyListResponse(SessionsListResponse(sessions: [installed], revision: 1, runtimes: [claude]))
        XCTAssertEqual(store.windowSessions.map(\.key), [installed.key])
        XCTAssertNil(store.session(for: old.key))
        XCTAssertEqual(store.retainedSessionKeys, [old.key])
        store.searchQuery = "Example"
        XCTAssertEqual(store.filteredSessions.map(\.key), [installed.key])

        let empty = try JSONDecoder().decode(SessionsListResponse.self, from: Data(#"{"unchanged":true,"revision":2,"runtimes":[]}"#.utf8))
        store.applyListResponse(empty)
        XCTAssertEqual(store.installedRuntimes, [])
        XCTAssertTrue(store.windowSessions.isEmpty)
        XCTAssertFalse(store.applyListResponse(SessionsListResponse(sessions: [installed], revision: 1, runtimes: [claude])))
        XCTAssertTrue(store.windowSessions.isEmpty)
        store.applyListResponse(SessionsListResponse(sessions: [], unchanged: true, revision: 3, runtimes: [pi]))
        XCTAssertEqual(store.windowSessions.map(\.key), [old.key])
    }

    func testLegacyOrphanVisitsRetireOnUnchangedReplyAndStayRetiredAfterReload() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "orphan-host")
        let keys = ["opencode:72e038c8", "opencode:3ffbe30a", "opencode:b0b148e2"]
        let rows = keys.map { SessionSummary(key: $0, runtime: "opencode", title: "OpenCode · New session", live: true, hosted: true, attention: .working, marker: "working") }
        store.updateSessions(rows)
        for row in rows { store.revealSession(row) }
        XCTAssertEqual(Set(store.retainedSessionKeys), Set(keys))
        // A replacement host has no panes or migration map. It confirms these
        // exact keys missing independently of its unchanged bounded window.
        store.applyListResponse(SessionsListResponse(sessions: [], version: "v1", unchanged: true, missingKeys: keys))
        XCTAssertTrue(store.windowSessions.isEmpty)
        XCTAssertTrue(store.retainedSessionKeys.isEmpty)
        SessionListCache.flushPendingWrites()
        let reopened = SessionListStore()
        reopened.loadPersisted(hostID: "orphan-host")
        XCTAssertTrue(reopened.windowSessions.isEmpty)
        // Retirement is not a user deletion: a genuinely re-discovered row may return.
        reopened.applyListResponse(SessionsListResponse(sessions: [rows[0]], version: "v2"))
        XCTAssertEqual(reopened.windowSessions.map(\.key), [keys[0]])
    }

    func testRetainedCanonicalMetadataWinsBeforeAliasAndSurvivesRestart() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "retained-alias-host")
        let old = SessionSummary(key: "opencode:creation", title: "New session", live: true, attention: .working, marker: "working")
        let canonical = SessionSummary(key: "opencode:ses_finished", title: "Finished result", live: false, marker: "")
        store.updateSessions([old])
        store.revealSession(old)
        store.applyListResponse(SessionsListResponse(
            sessions: [], version: "v1", unchanged: true,
            aliases: [old.key: canonical.key], retainedSessions: [canonical]
        ))
        XCTAssertEqual(store.windowSessions, [canonical])
        XCTAssertEqual(store.session(for: old.key), canonical)
        SessionListCache.flushPendingWrites()
        let reopened = SessionListStore()
        reopened.loadPersisted(hostID: "retained-alias-host")
        XCTAssertEqual(reopened.resolvedKey(old.key), canonical.key)
        XCTAssertEqual(reopened.session(for: old.key), canonical)
        XCTAssertEqual(reopened.retainedSessionKeys, [canonical.key])
        reopened.loadPersisted(hostID: "different-host")
        XCTAssertEqual(reopened.resolvedKey(old.key), old.key)
    }

    func testStaleReconciliationCannotRetireOrRedirectNewerState() {
        let store = SessionListStore()
        let current = SessionSummary(key: "pi:current", title: "Current", live: true, marker: "working")
        store.applyListResponse(SessionsListResponse(sessions: [current], revision: 20))
        store.revealSession(current)
        store.applyListResponse(SessionsListResponse(
            sessions: [], unchanged: true, revision: 19,
            aliases: [current.key: "pi:wrong"], missingKeys: [current.key]
        ))
        XCTAssertEqual(store.windowSessions, [current])
        XCTAssertEqual(store.resolvedKey(current.key), current.key)
    }

    func testWindowMissAndOldHostDoNotRetireVisitedHistory() {
        let store = SessionListStore()
        let history = SessionSummary(key: "claude:older", title: "Older", marker: "")
        store.revealSession(history)
        store.applyListResponse(SessionsListResponse(sessions: [], version: "window", hasMore: true))
        XCTAssertEqual(store.windowSessions, [history])
        store.applyListResponse(SessionsListResponse(sessions: [], unchanged: true))
        XCTAssertEqual(store.windowSessions, [history])
    }

    func testUnchangedWireResponseKeepsRetainedReconciliationFields() throws {
        let response = try RemoteJSONDecoder.decode(SessionsListResponse.self, from: [
            "unchanged": true, "version": "v1",
            "retained_sessions": [["key": "opencode:ses_real", "marker": ""]],
            "missing_keys": ["opencode:orphan"],
        ])
        XCTAssertEqual(response.retainedSessions?.map(\.key), ["opencode:ses_real"])
        XCTAssertEqual(response.missingKeys, ["opencode:orphan"])
        let roundTrip = try JSONDecoder().decode(SessionsListResponse.self, from: JSONEncoder().encode(response))
        XCTAssertEqual(roundTrip.retainedSessions, response.retainedSessions)
        XCTAssertEqual(roundTrip.missingKeys, response.missingKeys)
    }

    func testExplicitHistoryVisitSurvivesRefreshReloadAndCanonicalMigration() throws {
        let old = try session(key: "claude:old", title: "Old history")
        let fresh = try session(key: "claude:fresh", title: "Today")
        let store = SessionListStore()
        store.loadPersisted(hostID: "navigation-host")
        store.updateSessions([fresh])
        store.rememberOpened(old)
        store.applySessionEvent(old)
        XCTAssertEqual(store.windowSessions.map(\.key), [fresh.key])
        store.revealSession(old)
        store.updateSessions([fresh])
        XCTAssertEqual(Set(store.windowSessions.map(\.key)), [fresh.key, old.key])
        XCTAssertEqual(store.session(for: old.key)?.mtime, old.mtime)
        SessionListCache.flushPendingWrites()
        let reopened = SessionListStore()
        reopened.loadPersisted(hostID: "navigation-host")
        reopened.updateSessions([fresh])
        XCTAssertEqual(Set(reopened.windowSessions.map(\.key)), [fresh.key, old.key])
        reopened.migrateSession(from: old.key, to: "claude:canonical")
        reopened.updateSessions([fresh])
        XCTAssertEqual(Set(reopened.windowSessions.map(\.key)), [fresh.key, "claude:canonical"])
        reopened.removeSession(key: "claude:canonical")
        reopened.revealSession(old)
        XCTAssertEqual(reopened.windowSessions.map(\.key), [fresh.key])
        reopened.loadPersisted(hostID: "another-host")
        XCTAssertTrue(reopened.windowSessions.isEmpty)
    }

    override func setUp() async throws {
        try await super.setUp()
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-list-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        SessionListCache.directoryOverride = scratch
    }

    override func tearDown() async throws {
        SessionListCache.flushPendingWrites()
        SessionListCache.directoryOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        try await super.tearDown()
    }

    func testCalendarRefreshesUnchangedOfflineAndReopenedSnapshots() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 23, minute: 59))!
        let activity = now.timeIntervalSince1970
        let store = SessionListStore(now: { now }, calendar: { calendar })
        store.loadPersisted(hostID: "calendar-host")
        let row = SessionSummary(key: "codex:last-night", runtime: "codex", title: "Last night", cwd: "/p", mtime: activity, live: true)
        store.updateSessions([row])
        XCTAssertEqual(store.sections.map(\.id), ["today"])
        now = now.addingTimeInterval(120)
        store.applyListResponse(SessionsListResponse(sessions: [], version: store.version, unchanged: true))
        XCTAssertEqual(store.sections.map(\.id), ["yesterday"])
        XCTAssertEqual(store.windowSessions, [row])
        store.searchQuery = "Last"
        now = now.addingTimeInterval(86400)
        store.refreshCalendar()
        XCTAssertEqual(store.sections.map(\.id), ["weekday-4"])
        XCTAssertEqual(store.searchQuery, "Last")
        // Reopening the same host must not keep yesterday's projection.
        now = now.addingTimeInterval(-86400)
        store.loadPersisted(hostID: "calendar-host")
        XCTAssertEqual(store.sections.map(\.id), ["yesterday"])
        // More than six local days behind is Earlier.
        now = now.addingTimeInterval(6 * 86400)
        store.refreshCalendar()
        XCTAssertEqual(store.sections.map(\.id), ["earlier"])
    }

    func testCalendarUsesNewTimeZoneAndDSTDayLength() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0, minute: 1))!
        let row = SessionSummary(key: "claude:dst", runtime: "claude", title: "DST", cwd: "/p", mtime: now.timeIntervalSince1970, live: false)
        let store = SessionListStore(now: { now }, calendar: { calendar })
        store.updateSessions([row])
        XCTAssertEqual(store.sections.map(\.id), ["today"])
        now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 1))!
        store.refreshCalendar()
        XCTAssertEqual(store.sections.map(\.id), ["yesterday"])
        now = Date(timeIntervalSince1970: row.mtime + 3600)
        calendar.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        store.refreshCalendar()
        XCTAssertEqual(store.presentationCalendar.timeZone.identifier, "Pacific/Honolulu")
        XCTAssertEqual(store.sections.map(\.id), ["today"])
    }

    func testStandardSectionsFollowCalendarWeekdaysSkipEmptyAndHaveNoWaitingSection() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 12))!
        func time(daysAgo: Int, seconds: Double = 0) -> Double {
            calendar.date(byAdding: .day, value: -daysAgo, to: now)!.timeIntervalSince1970 + seconds
        }
        let store = SessionListStore(now: { now }, calendar: { calendar })
        store.updateSessions([
            SessionSummary(key: "claude:pinned-waiting", runtime: "claude", title: "Pinned waiting",
                           cwd: "/p", mtime: time(daysAgo: 0, seconds: -30), attention: .waiting,
                           pinned: true, marker: "waiting"),
            SessionSummary(key: "claude:pinned-old", runtime: "claude", title: "Pinned old",
                           cwd: "/p", mtime: time(daysAgo: 4), pinned: true),
            SessionSummary(key: "claude:today-waiting", runtime: "claude", title: "Waiting today",
                           cwd: "/p", mtime: time(daysAgo: 0, seconds: -60), attention: .waiting,
                           marker: "waiting"),
            SessionSummary(key: "codex:yesterday", runtime: "codex", title: "Yesterday",
                           cwd: "/p", mtime: time(daysAgo: 1)),
            SessionSummary(key: "claude:day2", runtime: "claude", title: "Day 2",
                           cwd: "/p", mtime: time(daysAgo: 2, seconds: -60)),
            SessionSummary(key: "claude:day4", runtime: "claude", title: "Day 4",
                           cwd: "/p", mtime: time(daysAgo: 4, seconds: 60)),
            SessionSummary(key: "claude:day6", runtime: "claude", title: "Day 6",
                           cwd: "/p", mtime: time(daysAgo: 6)),
            SessionSummary(key: "pi:earlier", runtime: "pi", title: "Earlier",
                           cwd: "/p", mtime: time(daysAgo: 7)),
        ])

        // Oct 14 2026 is Wednesday. Offsets 2...6 are Mon, Sun, Sat, Fri, Thu;
        // missing offsets (3 and 5) are skipped rather than rendered empty.
        XCTAssertEqual(
            store.sections.map(\.id),
            ["pinned", "today", "yesterday", "weekday-2", "weekday-7", "weekday-5", "earlier"]
        )
        XCTAssertEqual(store.sections[0].sessions.map(\.key),
                       ["claude:pinned-waiting", "claude:pinned-old"])
        XCTAssertEqual(store.sections[1].sessions.map(\.key), ["claude:today-waiting"])
        XCTAssertEqual(store.sections[2].sessions.map(\.key), ["codex:yesterday"])
        XCTAssertEqual(store.sections[3].sessions.map(\.key), ["claude:day2"])
        XCTAssertEqual(store.sections[4].sessions.map(\.key), ["claude:day4"])
        XCTAssertEqual(store.sections[5].sessions.map(\.key), ["claude:day6"])
        XCTAssertEqual(store.sections[6].sessions.map(\.key), ["pi:earlier"])
        XCTAssertFalse(store.sections.contains { $0.id == "waiting" })
        XCTAssertEqual(store.waitingCount, 2)
        XCTAssertEqual(store.appIconBadgeCount, 2)
    }

    func testWaitingIsMarkerOnlyAcrossPinAndActivityTransitions() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 12))!
        func time(daysAgo: Int, seconds: Double = 0) -> Double {
            calendar.date(byAdding: .day, value: -daysAgo, to: now)!.timeIntervalSince1970 + seconds
        }
        func row(
            _ key: String,
            _ title: String,
            mtime: Double,
            attention: AttentionKind = .none,
            marker: String? = nil,
            pinned: Bool = false
        ) -> SessionSummary {
            SessionSummary(key: key, runtime: "claude", title: title, cwd: "/p",
                           mtime: mtime, attention: attention, pinned: pinned, marker: marker)
        }
        let store = SessionListStore(now: { now }, calendar: { calendar })
        let pinnedWaiting = row("claude:pinned-waiting", "Pinned waiting",
                                mtime: time(daysAgo: 0, seconds: -30), attention: .waiting,
                                marker: "waiting", pinned: true)
        let pinnedWorking = row("codex:pinned-working", "Pinned working",
                                mtime: time(daysAgo: 1), marker: "working", pinned: true)
        let todayWorking = row("codex:today-working", "Today working",
                               mtime: time(daysAgo: 0, seconds: -100), marker: "working")
        let todayWaiting = row("claude:today-waiting", "Today waiting",
                               mtime: time(daysAgo: 0, seconds: -200), attention: .waiting,
                               marker: "waiting")
        let yesterdayWaiting = row("pi:yesterday-waiting", "Yesterday waiting",
                                   mtime: time(daysAgo: 1, seconds: -60), attention: .waiting,
                                   marker: "waiting")
        store.updateSessions([pinnedWaiting, pinnedWorking, todayWorking, todayWaiting, yesterdayWaiting])

        // Waiting never creates a section or promotes a row above recency.
        XCTAssertEqual(store.sections.map(\.id), ["pinned", "today", "yesterday"])
        XCTAssertEqual(store.sections[0].sessions.map(\.key),
                       ["claude:pinned-waiting", "codex:pinned-working"])
        XCTAssertEqual(store.sections[1].sessions.map(\.key),
                       ["codex:today-working", "claude:today-waiting"])
        XCTAssertEqual(store.sections[2].sessions.map(\.key), ["pi:yesterday-waiting"])
        XCTAssertEqual(store.waitingCount, 3)

        // Unpinning a waiting session keeps its yellow marker and moves it to Today.
        let unpinnedWaiting = row("claude:pinned-waiting", "Pinned waiting",
                                  mtime: pinnedWaiting.mtime, attention: .waiting,
                                  marker: "waiting")
        store.updateSessions([unpinnedWaiting, pinnedWorking, todayWorking, todayWaiting, yesterdayWaiting])
        XCTAssertEqual(store.sections.map(\.id), ["pinned", "today", "yesterday"])
        XCTAssertEqual(store.sections[0].sessions.map(\.key), ["codex:pinned-working"])
        XCTAssertEqual(Set(store.sections[1].sessions.map(\.key)),
                       ["codex:today-working", "claude:today-waiting", "claude:pinned-waiting"])
        XCTAssertEqual(SessionPresentation.activityMarker(for: store.session(for: "claude:pinned-waiting")!), .waiting)

        // A pinned session that becomes waiting stays pinned and keeps its slot.
        let pinnedWorkingWaiting = row("codex:pinned-working", "Pinned working",
                                       mtime: pinnedWorking.mtime, attention: .waiting,
                                       marker: "waiting", pinned: true)
        store.updateSessions([unpinnedWaiting, pinnedWorkingWaiting, todayWorking, todayWaiting, yesterdayWaiting])
        XCTAssertEqual(store.sections[0].sessions.map(\.key), ["codex:pinned-working"])
        XCTAssertEqual(SessionPresentation.activityMarker(for: store.session(for: "codex:pinned-working")!), .waiting)
        XCTAssertEqual(store.waitingCount, 4)

        // Ending a wait keeps section membership and only clears the yellow dot/count.
        let pinnedWaitingWorking = row("claude:pinned-waiting", "Pinned waiting",
                                       mtime: pinnedWaiting.mtime, attention: .none, marker: "working")
        store.updateSessions([pinnedWaitingWorking, pinnedWorkingWaiting, todayWorking, todayWaiting, yesterdayWaiting])
        XCTAssertEqual(Set(store.sections[1].sessions.map(\.key)),
                       ["codex:today-working", "claude:today-waiting", "claude:pinned-waiting"])
        XCTAssertEqual(SessionPresentation.activityMarker(for: store.session(for: "claude:pinned-waiting")!), .working)
        XCTAssertEqual(store.waitingCount, 3)

        // Pinning the only Yesterday waiting row moves it into Pinned and drops empty Yesterday.
        let yesterdayPinned = row("pi:yesterday-waiting", "Yesterday waiting",
                                  mtime: yesterdayWaiting.mtime, attention: .waiting,
                                  marker: "waiting", pinned: true)
        store.updateSessions([pinnedWaitingWorking, pinnedWorkingWaiting, todayWorking, todayWaiting, yesterdayPinned])
        XCTAssertEqual(store.sections.map(\.id), ["pinned", "today"])
        XCTAssertEqual(Set(store.sections[0].sessions.map(\.key)),
                       ["codex:pinned-working", "pi:yesterday-waiting"])
        XCTAssertEqual(Set(store.sections[1].sessions.map(\.key)),
                       ["codex:today-working", "claude:today-waiting", "claude:pinned-waiting"])
        XCTAssertEqual(store.waitingCount, 3)
        XCTAssertEqual(store.appIconBadgeCount, 3)
    }

    func testWeekdayBucketsUseLocalCalendarDaysAcrossDSTBoundaries() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 0, minute: 30))!
        let startToday = calendar.startOfDay(for: now)
        func start(daysAgo: Int) -> Date {
            calendar.date(byAdding: .day, value: -daysAgo, to: startToday)!
        }
        func row(_ key: String, _ date: Date) -> SessionSummary {
            SessionSummary(key: key, runtime: "claude", title: key, cwd: "/p", mtime: date.timeIntervalSince1970)
        }
        // 2026-03-08 is a 23-hour spring-forward day in this zone.
        XCTAssertEqual(start(daysAgo: 1).timeIntervalSince(start(daysAgo: 2)), 23 * 3600)
        let store = SessionListStore(now: { now }, calendar: { calendar })
        store.updateSessions([
            row("claude:today-start", startToday),
            row("claude:yesterday-end", startToday.addingTimeInterval(-1)),
            row("claude:yesterday-start", start(daysAgo: 1)),
            row("claude:dst-day-end", start(daysAgo: 1).addingTimeInterval(-1)),
            row("claude:dst-day-start", start(daysAgo: 2)),
            row("claude:mar7", start(daysAgo: 3).addingTimeInterval(12 * 3600)),
            row("claude:week-start", start(daysAgo: 6)),
            row("claude:older", start(daysAgo: 6).addingTimeInterval(-1)),
        ])
        XCTAssertEqual(
            store.sections.map(\.id),
            ["today", "yesterday", "weekday-1", "weekday-7", "weekday-4", "earlier"]
        )
        XCTAssertEqual(store.sections[0].sessions.map(\.key), ["claude:today-start"])
        XCTAssertEqual(Set(store.sections[1].sessions.map(\.key)),
                       ["claude:yesterday-end", "claude:yesterday-start"])
        XCTAssertEqual(Set(store.sections[2].sessions.map(\.key)),
                       ["claude:dst-day-end", "claude:dst-day-start"])
        XCTAssertEqual(store.sections[3].sessions.map(\.key), ["claude:mar7"])
        XCTAssertEqual(store.sections[4].sessions.map(\.key), ["claude:week-start"])
        XCTAssertEqual(store.sections[5].sessions.map(\.key), ["claude:older"])
    }

    func testConfirmedDeleteRejectsDelayedListSearchAndDetailAcrossReconnect() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "delete-host")
        let deleted = try session(key: "claude:deleted", title: "Deleted")
        let kept = try session(key: "claude:kept", title: "Kept")
        store.updateSessions([deleted, kept])
        store.rememberOpened(deleted)
        store.removeSession(key: deleted.key)
        store.beginConnectionEpoch()
        store.applyListResponse(SessionsListResponse(sessions: [deleted, kept], version: "stale", revision: 99))
        store.applySessionEvent(deleted, revision: 100)
        store.searchQuery = "Deleted"
        store.applySearchHits([deleted], query: "Deleted")
        XCTAssertNil(store.session(for: deleted.key))
        XCTAssertTrue(store.filteredSessions.isEmpty)
        store.searchQuery = ""
        XCTAssertEqual(store.windowSessions.map(\.key), [kept.key])
        SessionListCache.flushPendingWrites()
        XCTAssertEqual(SessionListCache.load(hostID: "delete-host")?.sessions.map(\.key), [kept.key])
    }

    /// Full-text results outside the list window stay openable without joining
    /// the list; deletion is reported so results cannot resurrect a row.
    func testRetainedSearchResultOpensWithoutListMembership() throws {
        let store = SessionListStore()
        let listed = try session(key: "claude:listed", title: "Listed")
        let old = try session(key: "codex:old-history", title: "Old history")
        store.updateSessions([listed])
        store.rememberOpened(old)
        store.applySessionEvent(old)
        XCTAssertEqual(store.session(for: old.key)?.title, "Old history")
        XCTAssertEqual(store.windowSessions.map(\.key), [listed.key])
        XCTAssertFalse(store.isDeleted(old.key))
        store.removeSession(key: old.key)
        XCTAssertTrue(store.isDeleted(old.key))
        XCTAssertNil(store.session(for: old.key))
    }

    func testConfirmedDeleteFollowsLateIdentityMigrationAndExistingAliases() throws {
        let store = SessionListStore()
        let provisional = try session(key: "claude:provisional", title: "Provisional")
        let canonical = try session(key: "claude:canonical", title: "Canonical")
        store.updateSessions([provisional])
        store.removeSession(key: provisional.key)
        store.migrateSession(from: provisional.key, to: canonical.key)
        store.updateSessions([provisional, canonical])
        XCTAssertTrue(store.windowSessions.isEmpty)
        XCTAssertNil(store.session(for: canonical.key))

        let second = SessionListStore()
        second.updateSessions([provisional])
        second.migrateSession(from: provisional.key, to: canonical.key)
        second.removeSession(key: provisional.key)
        second.patchSession(canonical)
        second.patchSession(provisional)
        XCTAssertTrue(second.windowSessions.isEmpty)
    }

    func testDeletedIdentityIsScopedToItsHost() throws {
        let store = SessionListStore()
        let row = try session(key: "claude:same-key", title: "Session")
        store.loadPersisted(hostID: "host-a")
        store.updateSessions([row])
        store.removeSession(key: row.key)
        store.loadPersisted(hostID: "host-b")
        store.updateSessions([row])
        XCTAssertEqual(store.session(for: row.key)?.title, row.title)
    }

    func testRemoteMetadataHitOutsideWindowJoinsTextSearch() throws {
        let store = SessionListStore()
        let window = try session(key: "pi:current", title: "Current work")
        let historical = try session(key: "pi:ba4e6d77", title: "调研Agent消息风暴问题")
        store.updateSessions([window])
        store.searchQuery = "消息"
        XCTAssertTrue(store.filteredSessions.isEmpty)

        store.applySearchHits([historical], query: "消息")

        XCTAssertEqual(store.filteredSessions.map(\.key), [historical.key])
        XCTAssertFalse(store.windowSessions.contains { $0.key == historical.key })
        store.searchQuery = ""
        XCTAssertEqual(store.windowSessions.map(\.key), [window.key])
        XCTAssertNil(store.session(for: historical.key))
    }

    func testReplacedSearchAndWindowReleaseUnownedMetadata() throws {
        let store = SessionListStore()
        let opened = try session(key: "claude:opened", title: "Opened")
        store.updateSessions([opened])
        store.rememberOpened(opened)
        store.updateSessions([try session(key: "claude:window", title: "Window")])
        for index in 0..<200 {
            let row = try session(key: "claude:hit-\(index)", title: "Hit")
            store.searchQuery = "Hit"
            store.applySearchHits([row], query: "Hit")
            if index > 0 { XCTAssertNil(store.session(for: "claude:hit-\(index - 1)")) }
        }
        XCTAssertNotNil(store.session(for: opened.key))
        XCTAssertNotNil(store.session(for: "claude:window"))
        store.searchQuery = ""
        XCTAssertNil(store.session(for: "claude:hit-199"))
        store.forgetOpened(key: opened.key)
        XCTAssertNil(store.session(for: opened.key))
        XCTAssertNotNil(store.session(for: "claude:window"))
    }

    func testCacheCoalescesLatestSnapshotAndUnpairCancelsQueuedWrite() throws {
        let first = SessionListSnapshot(version: "1", sessions: [try session(key: "claude:a", title: "Old")])
        let latest = SessionListSnapshot(version: "2", sessions: [try session(key: "claude:a", title: "New")])
        SessionListCache.save(hostID: "host-a", snapshot: first)
        SessionListCache.save(hostID: "host-a", snapshot: latest)
        XCTAssertEqual(SessionListCache.load(hostID: "host-a"), latest)
        SessionListCache.flushPendingWrites()
        let url = try XCTUnwrap(SessionListCache.fileURL(hostID: "host-a"))
        XCTAssertEqual(try JSONDecoder().decode(SessionListSnapshot.self, from: Data(contentsOf: url)), latest)
        SessionListCache.save(hostID: "host-a", snapshot: first)
        SessionListCache.removeAll(hostID: "host-a")
        SessionListCache.flushPendingWrites()
        XCTAssertNil(SessionListCache.load(hostID: "host-a"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testNewConnectionAcceptsResetHostRevisionWithoutBlankingRows() throws {
        let store = SessionListStore()
        store.applyListResponse(SessionsListResponse(
            sessions: [try session(key: "claude:a", title: "Before restart")],
            version: "old", revision: 100), persist: false)
        store.beginConnectionEpoch()
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Before restart")
        XCTAssertEqual(store.version, "")
        store.applyListResponse(SessionsListResponse(
            sessions: [try session(key: "claude:a", title: "After restart")],
            version: "new", revision: 1), persist: false)
        XCTAssertEqual(store.session(for: "claude:a")?.title, "After restart")
        store.applySessionEvent(try session(key: "claude:a", title: "Late old snapshot"), revision: 0)
        XCTAssertEqual(store.session(for: "claude:a")?.title, "After restart")
    }

    func testInitialColdStartEpochPreservesCachedVersionForUnchangedFastPath() throws {
        let store = SessionListStore()
        let saved = SessionListSnapshot(
            version: "hash-abc123",
            sessions: [try session(key: "claude:cached", title: "Cached")]
        )
        SessionListCache.save(hostID: "cold-start-host", snapshot: saved)
        SessionListCache.flushPendingWrites()

        store.loadPersisted(hostID: "cold-start-host")
        XCTAssertFalse(store.hasAcceptedServerRevision)
        XCTAssertEqual(store.version, "hash-abc123")

        store.beginConnectionEpoch(preserveCachedVersion: true)
        XCTAssertEqual(store.version, "hash-abc123")

        store.applyListResponse(
            SessionsListResponse(sessions: [], version: "hash-abc123", unchanged: true, revision: 42),
            persist: false
        )
        XCTAssertTrue(store.hasAcceptedServerRevision)
        XCTAssertEqual(store.session(for: "claude:cached")?.title, "Cached")
    }

    func testReturnToSameHostDoesNotReloadOlderDiskSnapshot() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "host-a")
        store.applyListResponse(SessionsListResponse(
            sessions: [try session(key: "claude:a", title: "Disk")], version: "old"))
        store.applyListResponse(SessionsListResponse(
            sessions: [try session(key: "claude:a", title: "Live")], version: "new"), persist: false)
        store.loadPersisted(hostID: "host-a")
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Live")
        XCTAssertEqual(store.version, "new")
    }

    func testUnchangedResponseDoesNotWipeExistingRows() throws {
        let store = SessionListStore()
        store.updateSessions([try session(key: "claude:keep", title: "还在")])
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.key), ["claude:keep"])

        store.applyListResponse(
            SessionsListResponse(sessions: [], version: "abc", unchanged: true),
            persist: false
        )
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.key), ["claude:keep"])
        XCTAssertEqual(store.version, "abc")
    }

    func testPersistedSnapshotPaintsBeforeNetwork() throws {
        let first = SessionListStore()
        first.loadPersisted(hostID: "host-a")
        first.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "codex:one", title: "上次的会话")],
                version: "v1"
            )
        )

        let second = SessionListStore()
        second.loadPersisted(hostID: "host-a")
        XCTAssertEqual(second.version, "v1")
        XCTAssertEqual(second.sections.flatMap(\.sessions).map(\.title), ["上次的会话"])
    }

    func testDifferentHostDoesNotReuseSnapshot() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "host-a")
        store.applyListResponse(
            SessionsListResponse(sessions: [try session(key: "claude:a", title: "A机")], version: "a")
        )

        let other = SessionListStore()
        other.loadPersisted(hostID: "host-b")
        XCTAssertTrue(other.sections.isEmpty)
    }

    func testRemoveAllClearsPersistedSnapshot() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "host-a")
        store.applyListResponse(
            SessionsListResponse(sessions: [try session(key: "claude:a", title: "旧列表")], version: "v1")
        )
        XCTAssertNotNil(SessionListCache.load(hostID: "host-a"))

        SessionListCache.removeAll(hostID: "host-a")
        XCTAssertNil(SessionListCache.load(hostID: "host-a"))

        let again = SessionListStore()
        again.loadPersisted(hostID: "host-a")
        XCTAssertTrue(again.sections.isEmpty)
    }

    func testDecodeUnchangedOmitsSessionArray() throws {
        let response = try RemoteJSONDecoder.decode(
            SessionsListResponse.self,
            from: ["version": "v9", "unchanged": true, "has_more": true, "total": 500]
        )
        XCTAssertTrue(response.unchanged)
        XCTAssertEqual(response.version, "v9")
        XCTAssertEqual(response.sessions, [])
        XCTAssertEqual(response.hasMore, true)
        XCTAssertEqual(response.total, 500)
    }

    func testTitleOnlyMergeUpdatesSharedRecord() throws {
        let store = SessionListStore()
        store.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "claude:a", title: "fallback")],
                version: "v1",
                revision: 1
            ),
            persist: false
        )

        store.applySessionEvent(
            try session(key: "claude:a", title: "Generated title"),
            revision: 2
        )

        XCTAssertEqual(store.session(for: "claude:a")?.title, "Generated title")
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.title), ["Generated title"])
    }

    func testEmptyTitleDoesNotWipePrior() throws {
        let store = SessionListStore()
        store.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "claude:a", title: "Keep me")],
                version: "v1"
            ),
            persist: false
        )

        store.applySessionEvent(try session(key: "claude:a", title: ""), revision: 2)
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Keep me")
    }

    func testStaleRevisionIsRejected() throws {
        let store = SessionListStore()
        store.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "claude:a", title: "Fresh")],
                version: "v2",
                revision: 10
            ),
            persist: false
        )

        store.applySessionEvent(try session(key: "claude:a", title: "Stale"), revision: 9)
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Fresh")

        store.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "claude:a", title: "Older window")],
                version: "v1",
                revision: 8
            ),
            persist: false
        )
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Fresh")
    }

    func testMigrateSessionKeepsProvisionalLookup() throws {
        let store = SessionListStore()
        let provisional = try session(key: "pi:tmp", title: "Draft")
        store.applyListResponse(
            SessionsListResponse(sessions: [provisional], version: "v1"),
            persist: false
        )
        store.rememberOpened(provisional)

        store.migrateSession(from: "pi:tmp", to: "pi:canonical")
        XCTAssertEqual(store.session(for: "pi:tmp")?.key, "pi:canonical")
        XCTAssertEqual(store.session(for: "pi:canonical")?.title, "Draft")
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.key), ["pi:canonical"])

        store.applySessionEvent(
            try session(key: "pi:canonical", title: "Named"),
            revision: 3
        )
        XCTAssertEqual(store.session(for: "pi:tmp")?.title, "Named")
        XCTAssertEqual(store.session(for: "pi:canonical")?.title, "Named")
    }

    func testApplySessionEventUpdatesOpenedOutsideWindow() throws {
        let store = SessionListStore()
        store.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "claude:visible", title: "Visible")],
                version: "v1",
                revision: 1
            ),
            persist: false
        )

        let hidden = try session(key: "claude:hidden", title: "Old title")
        store.rememberOpened(hidden)
        store.applySessionEvent(hidden, revision: 2)

        XCTAssertEqual(store.session(for: "claude:hidden")?.title, "Old title")
        XCTAssertFalse(store.sections.flatMap(\.sessions).map(\.key).contains("claude:hidden"))

        store.applySessionEvent(
            try session(key: "claude:hidden", title: "Host title"),
            revision: 3
        )
        XCTAssertEqual(store.session(for: "claude:hidden")?.title, "Host title")
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.key), ["claude:visible"])
    }

    func testSessionPatchAcceptsSummaryOrSessionShapes() throws {
        let summaryShape: [String: Any] = [
            "kind": "metadata",
            "session": "claude:a",
            "revision": 4,
            "summary": sessionDict(key: "claude:a", title: "From summary"),
        ]
        let summaryPatch = try XCTUnwrap(SessionListStore.sessionPatch(from: summaryShape))
        XCTAssertEqual(summaryPatch.0.title, "From summary")
        XCTAssertEqual(summaryPatch.1, 4)

        let sessionShape: [String: Any] = [
            "revision": 5,
            "session": sessionDict(key: "claude:a", title: "From session object"),
        ]
        let sessionPatch = try XCTUnwrap(SessionListStore.sessionPatch(from: sessionShape))
        XCTAssertEqual(sessionPatch.0.title, "From session object")
        XCTAssertEqual(sessionPatch.1, 5)

        // String session key without summary/object must not crash or decode.
        let stringOnly: [String: Any] = [
            "kind": "metadata",
            "session": "claude:a",
            "revision": 6,
        ]
        XCTAssertNil(SessionListStore.sessionPatch(from: stringOnly))
    }

    func testMetadataEventForwardsIntoSharedStore() async throws {
        let store = SessionListStore()
        let seed = try session(key: "claude:a", title: "Before")
        store.applyListResponse(
            SessionsListResponse(sessions: [seed], version: "v1", revision: 1),
            persist: false
        )
        store.rememberOpened(seed)

        let conversation = ConversationStore(
            sessionKey: "claude:a",
            client: nil,
            live: false,
            attention: .none,
            hostID: "host-a"
        )
        conversation.onSessionMetadata = { summary, revision in
            store.applySessionEvent(summary, revision: revision)
        }

        await conversation.handle(
            RemoteEvent(
                channel: "session:claude:a",
                data: [
                    "kind": "metadata",
                    "session": "claude:a",
                    "revision": 7,
                    "summary": sessionDict(key: "claude:a", title: "Live title"),
                ]
            )
        )

        XCTAssertEqual(store.session(for: "claude:a")?.title, "Live title")
        XCTAssertGreaterThan(store.metadataEpoch, 0)
    }

    func testLocalUserPromptProjectsImmediatelyAndSurvivesStaleHostListUntilReconciled() throws {
        let store = SessionListStore()
        var seedDict = sessionDict(key: "antigravity:a", title: "Voice bug")
        seedDict["mtime"] = 100.0
        seedDict["last_user"] = "第一条提示词"
        seedDict["last_msg_role"] = "user"
        let seed = try RemoteJSONDecoder.decode(SessionSummary.self, from: seedDict)
        store.applyListResponse(
            SessionsListResponse(sessions: [seed], version: "v1", revision: 1),
            persist: false
        )

        // User sends a second prompt while turn #1 is still running tools.
        store.recordLocalUserPrompt(for: "antigravity:a", text: "第二条提示词", timestamp: 120)
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastUser, "第二条提示词")
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastMessageRole, "user")
        XCTAssertEqual(store.session(for: "antigravity:a")?.mtime, 120)

        // Intermediate host push (tool-only progress, mtime advanced, last_user still turn #1)
        // must NOT revert the list row preview back to the first prompt.
        var staleHostDict = sessionDict(key: "antigravity:a", title: "Voice bug")
        staleHostDict["mtime"] = 115.0
        staleHostDict["last_user"] = "第一条提示词"
        staleHostDict["last_msg_role"] = "user"
        let staleHost = try RemoteJSONDecoder.decode(SessionSummary.self, from: staleHostDict)
        store.applyListResponse(
            SessionsListResponse(sessions: [staleHost], version: "v2", revision: 2),
            persist: false
        )
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastUser, "第二条提示词")
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastMessageRole, "user")

        // Once the runtime flushes turn #2 and replies, the host record cleanly takes over.
        var convergedDict = sessionDict(key: "antigravity:a", title: "Voice bug")
        convergedDict["mtime"] = 140.0
        convergedDict["last_user"] = "第二条提示词"
        convergedDict["last_agent"] = "已经修好了"
        convergedDict["last_msg_role"] = "assistant"
        let converged = try RemoteJSONDecoder.decode(SessionSummary.self, from: convergedDict)
        store.applyListResponse(
            SessionsListResponse(sessions: [converged], version: "v3", revision: 3),
            persist: false
        )
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastUser, "第二条提示词")
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastAgent, "已经修好了")
        XCTAssertEqual(store.session(for: "antigravity:a")?.lastMessageRole, "assistant")
    }

    func testBindMetadataStorePersistsLocalPromptToTailCacheAndUpdatesList() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-local-prompt-\(UUID().uuidString)", isDirectory: true)
        let previousOverride = ConversationTailCache.directoryOverride
        ConversationTailCache.directoryOverride = tmp
        defer {
            ConversationTailCache.directoryOverride = previousOverride
            try? FileManager.default.removeItem(at: tmp)
        }

        let store = SessionListStore()
        var seedDict = sessionDict(key: "antigravity:live-1", title: "Live")
        seedDict["mtime"] = 100.0
        seedDict["last_user"] = "第一条"
        seedDict["last_msg_role"] = "user"
        let seed = try RemoteJSONDecoder.decode(SessionSummary.self, from: seedDict)
        store.applyListResponse(
            SessionsListResponse(sessions: [seed], version: "v1", revision: 1),
            persist: false
        )

        let conversation = ConversationStore(
            sessionKey: "antigravity:live-1",
            client: nil,
            live: true,
            attention: .working,
            hostID: "host-local-test"
        )
        conversation.bindMetadataStore(store)
        _ = conversation.enqueueLocalUser("第二条离线优先提示词", commandID: "cmd-2")

        XCTAssertEqual(store.session(for: "antigravity:live-1")?.lastUser, "第二条离线优先提示词")
        XCTAssertEqual(store.session(for: "antigravity:live-1")?.lastMessageRole, "user")

        let cached = ConversationTailCache.load(hostID: "host-local-test", sessionKey: "antigravity:live-1")
        XCTAssertNotNil(cached)
        XCTAssertTrue(
            cached?.messages.contains(where: { $0.seq < 0 && $0.text == "第二条离线优先提示词" }) == true,
            "enqueueLocalUser must persist local prompts immediately into ConversationTailCache for hover preview"
        )
    }

    func testDormantRuntimeHiddenFromLiveListAndLookup() throws {
        let store = SessionListStore()
        store.updateSessions([
            try session(key: "kimi:kept-history", title: "旧 Kimi", runtime: "kimi"),
            try session(key: "claude:a", title: "A", runtime: "claude"),
            try session(key: "codex:b", title: "B", runtime: "codex"),
            try session(key: "opencode:c", title: "C", runtime: "opencode"),
            try session(key: "cursor:d", title: "D", runtime: "cursor"),
            try session(key: "pi:e", title: "E", runtime: "pi"),
            try session(key: "antigravity:h", title: "H", runtime: "antigravity"),
            try session(key: "next:f", title: "F", runtime: "next-agent"),
            try session(key: "noruntime:g", title: "G"),
        ])
        let visible = store.sections.flatMap(\.sessions).map(\.key)
        XCTAssertFalse(visible.contains("kimi:kept-history"))
        for key in ["claude:a", "codex:b", "opencode:c", "cursor:d", "pi:e", "antigravity:h", "next:f", "noruntime:g"] {
            XCTAssertTrue(visible.contains(key), key)
            XCTAssertNotNil(store.session(for: key), key)
        }
        XCTAssertNil(store.session(for: "kimi:kept-history"))
    }

    func testLegacySnapshotSelfHealsOnLoad() throws {
        let first = SessionListStore()
        first.loadPersisted(hostID: "host-legacy")
        first.updateSessions([
            try session(key: "kimi:kept-history", title: "旧 Kimi", runtime: "kimi"),
            try session(key: "claude:active", title: "现行", runtime: "claude"),
        ])
        // Legacy snapshot on disk still carries the dormant row (host files untouched).
        SessionListCache.save(
            hostID: "host-legacy",
            snapshot: SessionListSnapshot(
                version: "legacy",
                sessions: [
                    try session(key: "kimi:kept-history", title: "旧 Kimi", runtime: "kimi"),
                    try session(key: "claude:active", title: "现行", runtime: "claude"),
                ]
            )
        )

        let second = SessionListStore()
        second.loadPersisted(hostID: "host-legacy")
        XCTAssertEqual(second.sections.flatMap(\.sessions).map(\.key), ["claude:active"])
        XCTAssertNil(second.session(for: "kimi:kept-history"))
        // Next persist rewrites the snapshot without the dormant row.
        second.removeSession(key: "claude:active")
        second.updateSessions([try session(key: "claude:active", title: "现行", runtime: "claude")])
        let rewritten = try XCTUnwrap(SessionListCache.load(hostID: "host-legacy"))
        XCTAssertFalse(rewritten.sessions.map(\.key).contains("kimi:kept-history"))
    }

    func testDormantSearchHitsEventsAndDirectPatchStayHidden() throws {
        let store = SessionListStore()
        store.updateSessions([try session(key: "claude:a", title: "A", runtime: "claude")])

        store.applySearchHits(
            [try session(key: "kimi:hit", title: "命中", runtime: "kimi")],
            query: "命中"
        )
        XCTAssertNil(store.session(for: "kimi:hit"))

        // Direct `session.get` merge path used by the notification-tap lookup.
        store.patchSession(try session(key: "kimi:tap", title: "推送", runtime: "kimi"))
        XCTAssertNil(store.session(for: "kimi:tap"))

        let watched = try session(key: "kimi:watch", title: "监视", runtime: "kimi")
        store.rememberOpened(watched)
        store.applySessionEvent(watched, revision: 2)
        XCTAssertNil(store.session(for: "kimi:watch"))
        XCTAssertFalse(store.sections.flatMap(\.sessions).map(\.key).contains("kimi:watch"))

        // Active sessions still merge through every path.
        store.applySessionEvent(try session(key: "claude:a", title: "Live", runtime: "claude"), revision: 3)
        XCTAssertEqual(store.session(for: "claude:a")?.title, "Live")
    }

    func testMigrationAfterCanonicalPatchKeepsOneRow() throws {
        // The host can announce the canonical key before the client migrates
        // the provisional one; the list must not then hold the session twice.
        let store = SessionListStore()
        store.applyListResponse(
            SessionsListResponse(sessions: [try session(key: "claude:tmp", title: "Draft")], version: "v1"),
            persist: false
        )
        store.applySessionEvent(try session(key: "claude:real", title: "Named"), revision: 2)
        store.migrateSession(from: "claude:tmp", to: "claude:real")
        XCTAssertEqual(store.windowSessions.map(\.key), ["claude:real"])
        XCTAssertEqual(store.sections.flatMap(\.sessions).map(\.key), ["claude:real"])
    }

    func testListWindowWithAliasedAndRepeatedKeysKeepsOneRowEach() throws {
        let store = SessionListStore()
        store.migrateSession(from: "claude:tmp", to: "claude:real")
        store.applyListResponse(
            SessionsListResponse(sessions: [
                try session(key: "claude:tmp", title: "Old"),
                try session(key: "claude:real", title: "Named"),
                try session(key: "claude:other", title: "Other"),
                try session(key: "claude:other", title: "Other"),
            ], version: "v2"),
            persist: false
        )
        XCTAssertEqual(store.windowSessions.map(\.key), ["claude:real", "claude:other"])
    }

    func testDormantAliasAndWaitingCountStayHidden() throws {
        let store = SessionListStore()
        store.updateSessions([
            try session(key: "claude:a", title: "A", runtime: "claude", attention: "waiting"),
            try session(key: "kimi:old", title: "旧", runtime: "kimi", attention: "waiting"),
        ])
        XCTAssertEqual(store.waitingCount, 1)

        // A tapped dormant key aliased to a dormant canonical identity resolves nowhere.
        store.migrateSession(from: "kimi:tap", to: "kimi:kept-history")
        XCTAssertNil(store.session(for: "kimi:tap"))
        XCTAssertNil(store.session(for: "kimi:kept-history"))
        XCTAssertFalse(store.sections.flatMap(\.sessions).contains { $0.runtime == "kimi" })
    }

    func testDormantIdentityKeyHidesWithoutRuntime() throws {
        // Runtime is optional in wire/history shapes: the kimi key prefix alone
        // must hide the row from every path and keep it unroutable.
        let store = SessionListStore()
        store.updateSessions([
            try session(key: "kimi:missing-runtime", title: "旧"),
            try session(key: "claude:active", title: "现行", runtime: "claude"),
        ])
        XCTAssertFalse(store.sections.flatMap(\.sessions).map(\.key).contains("kimi:missing-runtime"))
        XCTAssertNil(store.session(for: "kimi:missing-runtime"))
        XCTAssertNotNil(store.session(for: "claude:active"))

        // Legacy cache snapshot carrying the key-only dormant row.
        SessionListCache.save(
            hostID: "host-key-only",
            snapshot: SessionListSnapshot(
                version: "legacy",
                sessions: [
                    try session(key: "kimi:missing-runtime", title: "旧"),
                    try session(key: "claude:active", title: "现行", runtime: "claude"),
                ]
            )
        )
        let cached = SessionListStore()
        cached.loadPersisted(hostID: "host-key-only")
        XCTAssertNil(cached.session(for: "kimi:missing-runtime"))
        XCTAssertNotNil(cached.session(for: "claude:active"))

        // Search, direct patch (tap lookup path), events, and aliases.
        store.applySearchHits([try session(key: "kimi:missing-runtime", title: "旧")], query: "旧")
        XCTAssertNil(store.session(for: "kimi:missing-runtime"))
        store.patchSession(try session(key: "kimi:missing-runtime", title: "旧"))
        XCTAssertNil(store.session(for: "kimi:missing-runtime"))
        let watched = try session(key: "kimi:missing-runtime", title: "旧")
        store.rememberOpened(watched)
        store.applySessionEvent(watched, revision: 2)
        XCTAssertNil(store.session(for: "kimi:missing-runtime"))
        store.migrateSession(from: "kimi:tap", to: "kimi:missing-runtime")
        XCTAssertNil(store.session(for: "kimi:tap"))
    }

    func testOpeningClearsRedDotBeforeHostConfirms() {
        let store = SessionListStore()
        let red = SessionSummary(key: "claude:r", mtime: 100, attention: .unread, marker: "unread")
        store.updateSessions([red])
        store.markReadLocally(key: "claude:r")
        XCTAssertEqual(store.session(for: "claude:r")?.attention, AttentionKind.none)
        XCTAssertEqual(store.session(for: "claude:r")?.marker, "")
        XCTAssertNil(SessionPresentation.statusMarker(for: store.windowSessions[0]))

        // A host push sent before it processed markRead must not repaint the dot.
        store.applySessionEvent(red)
        XCTAssertNil(SessionPresentation.statusMarker(for: store.session(for: "claude:r")!))

        // Newer activity is a new result: the dot comes back.
        store.applySessionEvent(SessionSummary(key: "claude:r", mtime: 200, attention: .unread, marker: "unread"))
        XCTAssertEqual(SessionPresentation.statusMarker(for: store.session(for: "claude:r")!), .unread)
    }

    func testScrollingAcknowledgesEachNewResultOnceWithoutTouchingOtherSessions() throws {
        let store = SessionListStore()
        let key = "claude:reading"
        let first = SessionSummary(key: key, mtime: 100, attention: .unread, marker: "unread")
        let other = SessionSummary(key: "codex:other", mtime: 100, attention: .unread, marker: "unread")
        store.updateSessions([first, other])
        store.rememberOpened(first)
        XCTAssertTrue(store.markReadLocally(key: key))
        let epoch = store.metadataEpoch
        for _ in 0..<120 { XCTAssertFalse(store.markReadLocally(key: key)) }
        XCTAssertEqual(store.metadataEpoch, epoch, "Scrolling frames must not rebuild or persist read state")
        store.applySessionEvent(first)
        XCTAssertFalse(store.markReadLocally(key: key), "Stale echoes must not send another read request")
        let untouched = try XCTUnwrap(store.session(for: other.key))
        XCTAssertEqual(SessionPresentation.statusMarker(for: untouched), .unread)

        // New output while the detail remains open can be read by the next scroll.
        store.applySessionEvent(SessionSummary(key: key, mtime: 200, attention: .unread, marker: "unread"))
        XCTAssertTrue(store.markReadLocally(key: key))
        XCTAssertFalse(store.markReadLocally(key: key))
        let detail = try XCTUnwrap(store.session(for: key))
        let row = try XCTUnwrap(store.windowSessions.first { $0.key == key })
        XCTAssertNil(SessionPresentation.statusMarker(for: detail))
        XCTAssertNil(SessionPresentation.statusMarker(for: row))
        XCTAssertFalse(store.markReadLocally(key: "claude:missing"))
    }

    /// A retained creation key must follow the host's alias even when the window
    /// itself is unchanged (the detail feed was inactive during promotion).
    func testHostAliasesRetireRetainedCreationKey() throws {
        let provisional = try session(key: "opencode:72e038c8", title: "OpenCode · 新会话", runtime: "opencode")
        let canonical = try session(key: "opencode:ses_new", title: "真正的会话", runtime: "opencode")
        let store = SessionListStore()
        store.loadPersisted(hostID: "alias-host")
        store.updateSessions([provisional])
        store.revealSession(provisional)
        XCTAssertTrue(store.windowSessions.contains { $0.key == provisional.key })

        // Host promotes while this client was not watching the list.
        store.applyListResponse(SessionsListResponse(
            sessions: [canonical],
            version: "v2",
            unchanged: false,
            aliases: ["opencode:72e038c8": "opencode:ses_new"]
        ))
        XCTAssertEqual(store.windowSessions.map(\.key), [canonical.key])
        XCTAssertEqual(store.session(for: provisional.key)?.key, canonical.key)

        // A relaunch restores the stale visit; an unchanged reply still repairs it.
        let reopened = SessionListStore()
        reopened.loadPersisted(hostID: "alias-host")
        reopened.updateSessions([provisional])
        reopened.revealSession(provisional)
        reopened.applyListResponse(SessionsListResponse(
            sessions: [],
            version: "v3",
            unchanged: true,
            aliases: ["opencode:72e038c8": "opencode:ses_new"]
        ))
        XCTAssertFalse(reopened.windowSessions.contains { $0.key == provisional.key })
        XCTAssertEqual(reopened.session(for: provisional.key)?.key, canonical.key)
    }

    /// The host repeats aliases on `unchanged`; the wire decoder must keep them.
    func testUnchangedListResponseDecodesAliases() throws {
        let response = try RemoteJSONDecoder.decode(
            SessionsListResponse.self,
            from: [
                "unchanged": true,
                "version": "v9",
                "aliases": ["opencode:72e038c8": "opencode:ses_new"],
            ]
        )
        XCTAssertTrue(response.unchanged)
        XCTAssertEqual(response.aliases?["opencode:72e038c8"], "opencode:ses_new")
        XCTAssertTrue(response.sessions.isEmpty)
    }

    func testOpeningLeavesWaitingAndWorkingDots() {
        let store = SessionListStore()
        store.updateSessions([
            SessionSummary(key: "claude:w", mtime: 1, attention: .waiting, marker: "waiting"),
            SessionSummary(key: "claude:g", mtime: 1, attention: .working, marker: "working"),
        ])
        XCTAssertFalse(store.markReadLocally(key: "claude:w"))
        XCTAssertFalse(store.markReadLocally(key: "claude:g"))
        XCTAssertEqual(SessionPresentation.statusMarker(for: store.session(for: "claude:w")!), .waiting)
        XCTAssertEqual(SessionPresentation.statusMarker(for: store.session(for: "claude:g")!), .working)
    }

    func testClearingRedKeepsTheHostFocusDecision() {
        let store = SessionListStore()
        store.updateSessions([
            SessionSummary(key: "claude:u", mtime: 100, attention: .unread, marker: "unread", needsAttention: true),
        ])
        XCTAssertTrue(store.markReadLocally(key: "claude:u"))
        let read = store.session(for: "claude:u")!
        XCTAssertFalse(SessionPresentation.hasUnread(for: read))
        // Opening restarts the host's half-hour window; the row stays in Focus.
        XCTAssertEqual(read.needsAttention, true)
        XCTAssertTrue(SessionListFiltering.needsAttention(read))
    }

    func testClearingRedPreservesActivityBehindIt() {
        let store = SessionListStore()
        store.updateSessions([
            SessionSummary(key: "claude:d", mtime: 100, attention: .working, marker: "unread"),
            SessionSummary(key: "claude:w", mtime: 100, attention: .waiting, marker: "unread"),
        ])
        XCTAssertTrue(store.markReadLocally(key: "claude:d"))
        let dual = store.session(for: "claude:d")!
        XCTAssertEqual(dual.attention, AttentionKind.working)
        XCTAssertEqual(dual.marker, "")
        XCTAssertEqual(SessionPresentation.activityMarker(for: dual), .working)
        XCTAssertFalse(SessionPresentation.hasUnread(for: dual))
        XCTAssertTrue(SessionListFiltering.needsAttention(dual))
        // The same host echo (same activity time) must not repaint red…
        store.applySessionEvent(SessionSummary(key: "claude:d", mtime: 100, attention: .working, marker: "unread"))
        XCTAssertFalse(SessionPresentation.hasUnread(for: store.session(for: "claude:d")!))
        XCTAssertEqual(SessionPresentation.activityMarker(for: store.session(for: "claude:d")!), .working)
        // …while newer activity brings red back on top of green.
        store.applySessionEvent(SessionSummary(key: "claude:d", mtime: 200, attention: .working, marker: "unread"))
        XCTAssertTrue(SessionPresentation.hasUnread(for: store.session(for: "claude:d")!))
        XCTAssertEqual(SessionPresentation.activityMarker(for: store.session(for: "claude:d")!), .working)

        // Yellow behind red stays a yellow activity marker after the read.
        XCTAssertTrue(store.markReadLocally(key: "claude:w"))
        let waited = store.session(for: "claude:w")!
        XCTAssertEqual(SessionPresentation.activityMarker(for: waited), .waiting)
        let waitedSection = store.sections.first { section in
            section.sessions.contains { $0.key == "claude:w" }
        }
        XCTAssertEqual(waitedSection?.id, "earlier")
        XCTAssertFalse(store.sections.contains { $0.id == "waiting" })
        XCTAssertEqual(store.waitingCount, 1)
    }

    func testIconBadgeCountsRedAndYellowIndependently() {
        let store = SessionListStore()
        let unread = SessionSummary(key: "pi:unread", title: "Unseen result", mtime: 100, attention: .unread)
        let dual = SessionSummary(key: "claude:dual", title: "Waiting with a result", mtime: 100,
                                  attention: .waiting, marker: " UnRead ")
        store.updateSessions([
            unread, unread, dual,
            SessionSummary(key: "claude:waiting", title: "Yellow", attention: .waiting),
            SessionSummary(key: "codex:working", title: "Green", attention: .working),
            SessionSummary(key: "kimi:hidden", runtime: "kimi", attention: .unread),
        ])
        XCTAssertEqual(store.appIconBadgeCount, 4)
        store.searchQuery = "Yellow"
        store.applySearchHits([SessionSummary(key: "pi:search-only", attention: .unread)], query: "Yellow")
        XCTAssertEqual(store.appIconBadgeCount, 4, "Search must not change the app-wide badge")
        XCTAssertTrue(store.markReadLocally(key: dual.key))
        XCTAssertEqual(store.appIconBadgeCount, 3)
        XCTAssertEqual(store.waitingCount, 2, "Clearing red must preserve yellow")
        store.applySessionEvent(dual)
        XCTAssertEqual(store.appIconBadgeCount, 3, "The pre-read server echo must not restore the badge")
        XCTAssertTrue(store.markReadLocally(key: unread.key))
        XCTAssertEqual(store.appIconBadgeCount, 2, "Yellow still counts after all red dots clear")
        XCTAssertFalse(store.markReadLocally(key: unread.key))
        store.applySessionEvent(SessionSummary(key: unread.key, mtime: 101, marker: "unread"))
        XCTAssertEqual(store.appIconBadgeCount, 3)
        store.removeSession(key: unread.key)
        XCTAssertEqual(store.appIconBadgeCount, 2)
    }

    func testIconBadgeObservesTheEndOfWaitingAfterTheRedDotClears() {
        let store = SessionListStore()
        let key = "claude:both"
        store.updateSessions([SessionSummary(key: key, mtime: 100, attention: .waiting, marker: "unread")])
        XCTAssertEqual(store.appIconBadgeCount, 2)
        XCTAssertTrue(store.markReadLocally(key: key))
        XCTAssertEqual(store.appIconBadgeCount, 1)
        let changes = Counter()
        withObservationTracking { _ = store.appIconBadgeCount } onChange: { changes.increment() }
        store.applySessionEvent(SessionSummary(key: key, mtime: 101, attention: .working))
        XCTAssertEqual(store.appIconBadgeCount, 0)
        XCTAssertEqual(changes.value, 1, "Ending a wait must invalidate the system badge even without a red dot")
    }

    func testIconBadgeRestoresFromTheSelectedHostCache() {
        let store = SessionListStore()
        store.loadPersisted(hostID: "badge-host")
        let dual = SessionSummary(key: "pi:both", attention: .waiting, marker: "unread")
        store.updateSessions([dual])
        SessionListCache.flushPendingWrites()

        let reopened = SessionListStore()
        reopened.loadPersisted(hostID: "badge-host")
        XCTAssertEqual(reopened.appIconBadgeCount, 2)
        reopened.loadPersisted(hostID: "badge-other-host")
        XCTAssertEqual(reopened.appIconBadgeCount, 0)
        reopened.loadPersisted(hostID: "badge-host")
        XCTAssertEqual(reopened.appIconBadgeCount, 2)
        XCTAssertTrue(reopened.markReadLocally(key: dual.key))
        SessionListCache.flushPendingWrites()
        let acknowledged = SessionListStore()
        acknowledged.loadPersisted(hostID: "badge-host")
        XCTAssertEqual(acknowledged.appIconBadgeCount, 1)
    }

    func testHostConfirmationEndsLocalReadHold() {
        let store = SessionListStore()
        store.updateSessions([SessionSummary(key: "claude:r", mtime: 100, attention: .unread, marker: "unread")])
        store.markReadLocally(key: "claude:r")
        store.applySessionEvent(SessionSummary(key: "claude:r", mtime: 100, attention: .none, marker: ""))
        // Hold released: a later unread at the same activity time is the host's truth.
        store.applySessionEvent(SessionSummary(key: "claude:r", mtime: 100, attention: .unread, marker: "unread"))
        XCTAssertEqual(SessionPresentation.statusMarker(for: store.session(for: "claude:r")!), .unread)
    }

    /// Redundant rebuilds must leave the published list value untouched; a real
    /// change still publishes exactly once (proves the tracking was live).
    /// Micro-verified on this toolchain: `withObservationTracking` does not
    /// fire on equal writes, so this asserts value stability rather than
    /// delivery. The guard in `rebuildSections` additionally protects the
    /// SwiftUI view-invalidation channel, which historically re-rendered on
    /// equal writes (see PERFORMANCE_KNOWLEDGE_BASE §Mac sidebar switching).
    func testRedundantRebuildKeepsSectionsStable() throws {
        let store = SessionListStore()
        store.loadPersisted(hostID: "guard-host")
        store.updateSessions([try session(key: "codex:g", title: "G")])
        let notifications = Counter()
        withObservationTracking {
            _ = store.sections
        } onChange: {
            notifications.increment()
        }
        // Same content through the unchanged path must not republish sections.
        store.applyListResponse(SessionsListResponse(sessions: [], version: "v1", unchanged: true))
        XCTAssertEqual(notifications.value, 0)
        // A real change still publishes exactly once: proves tracking was live.
        store.patchSession(try session(key: "codex:g", title: "G2"))
        XCTAssertEqual(notifications.value, 1)
    }

    func testPendingSnapshotReadableWithoutFlush() throws {
        let first = SessionListStore()
        first.loadPersisted(hostID: "pending-host")
        first.applyListResponse(
            SessionsListResponse(
                sessions: [try session(key: "codex:p", title: "P")],
                version: "v9"
            )
        )
        // No flush: the pending map (not disk) serves the reopened store.
        let second = SessionListStore()
        second.loadPersisted(hostID: "pending-host")
        XCTAssertEqual(second.version, "v9")
        XCTAssertEqual(second.sections.flatMap(\.sessions).map(\.key), ["codex:p"])
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var value = 0
        func increment() {
            lock.lock()
            defer { lock.unlock() }
            value += 1
        }
    }

    private func session(
        key: String,
        title: String,
        runtime: String? = nil,
        attention: String = "none"
    ) throws -> SessionSummary {
        try RemoteJSONDecoder.decode(
            SessionSummary.self,
            from: sessionDict(key: key, title: title, runtime: runtime, attention: attention)
        )
    }

    private func sessionDict(
        key: String,
        title: String,
        runtime: String? = nil,
        attention: String = "none"
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "key": key,
            "title": title,
            "cwd": "/tmp/p",
            "cwd_display": "/tmp/p",
            "mtime": 1_700_000_000,
            "time": "12:00",
            "size_kb": 1,
            "status": "ended",
            "live": false,
            "hosted": false,
            "attention": attention,
            "last_user": "问",
            "last_agent": "答",
            "rich": false,
            "pinned": false,
        ]
        if let runtime { dict["runtime"] = runtime }
        return dict
    }

    func test_session_summary_decodes_loop_count_and_presentation_tiers() throws {
        var dict = sessionDict(key: "codex:loops", title: "Looped", runtime: "codex")
        dict["loop_count"] = 42
        let data = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(SessionSummary.self, from: data)
        XCTAssertEqual(decoded.loopCount, 42)
        XCTAssertEqual(decoded.replacingKey("codex:new").loopCount, 42)
        XCTAssertEqual(SessionPresentation.positiveLoopCount(for: decoded), 42)
        XCTAssertEqual(SessionPresentation.compactLoopCount(42), "42")
        XCTAssertEqual(SessionPresentation.compactLoopCount(1_250), "1.2k")
        XCTAssertEqual(SessionPresentation.loopTier(for: 2), .light)
        XCTAssertEqual(SessionPresentation.loopTier(for: 15), .medium)
        XCTAssertEqual(SessionPresentation.loopTier(for: 42), .heavy)

        for invalid in [0, -3, true, "bad", NSNull()] as [Any] {
            var badDict = sessionDict(key: "codex:bad", title: "Bad", runtime: "codex")
            badDict["loop_count"] = invalid
            let badData = try JSONSerialization.data(withJSONObject: badDict)
            let badDecoded = try JSONDecoder().decode(SessionSummary.self, from: badData)
            if let number = invalid as? Int, number == 0 {
                XCTAssertEqual(badDecoded.loopCount, 0)
                XCTAssertNil(SessionPresentation.positiveLoopCount(for: badDecoded))
            } else {
                XCTAssertNil(badDecoded.loopCount)
            }
        }
    }

    func testMarkReadPreservesCorralIDAndSurvivesProvisionalToCanonicalMigration() {
        let store = SessionListStore()
        let provisional = SessionSummary(
            key: "pi:prov1234",
            runtime: "pi",
            sessionID: "prov1234",
            shortID: "prov1234",
            corralID: "pi:prov1234",
            title: "Pi Session",
            cwd: "/tmp/proj",
            cwdDisplay: "/tmp/proj",
            mtime: 1_796_500_100.0,
            time: "just now",
            sizeKB: 1.0,
            status: "✅已完成",
            live: true,
            hosted: true,
            attention: .unread,
            marker: "unread"
        )
        store.updateSessions([provisional])
        store.markReadLocally(key: provisional.key)
        let afterRead = store.session(for: provisional.key)
        XCTAssertEqual(afterRead?.corralID, "pi:prov1234", "clearingUnread must preserve corralID")
        XCTAssertEqual(afterRead?.attention, AttentionKind.none)
        XCTAssertFalse(SessionPresentation.hasUnread(for: afterRead!))

        // Migrate provisional -> canonical, then receive a stale list snapshot at the SAME mtime
        // still marked unread; migrated locallyReadMtime must suppress red-dot resurrection!
        store.migrateSession(from: "pi:prov1234", to: "pi:canon-uuid-5678")
        let staleCanonical = SessionSummary(
            key: "pi:canon-uuid-5678",
            runtime: "pi",
            sessionID: "canon-uuid-5678",
            shortID: "canon-uu",
            corralID: "pi:canon-uu",
            title: "Pi Session",
            cwd: "/tmp/proj",
            cwdDisplay: "/tmp/proj",
            mtime: 1_796_500_100.0,
            time: "just now",
            sizeKB: 1.0,
            status: "✅已完成",
            live: true,
            hosted: true,
            attention: .unread,
            marker: "unread"
        )
        store.applyListResponse(SessionsListResponse(sessions: [staleCanonical], version: "v2"))
        let canonicalAfter = store.session(for: "pi:canon-uuid-5678")
        XCTAssertEqual(canonicalAfter?.corralID, "pi:canon-uu")
        XCTAssertFalse(
            SessionPresentation.hasUnread(for: canonicalAfter!),
            "migrated locallyReadMtime must prevent stale unread snapshot from resurrecting red dot"
        )
    }

    func testSmartSectionsExcludeDeletedAndAbsentStagingSessions() throws {
        let store = SessionListStore()
        let stagingAlive = try session(key: "claude:staging-alive", title: "Alive Staging")
        let stagingDeleted = try session(key: "claude:staging-deleted", title: "Deleted Staging")
        let groupedDeleted = try session(key: "codex:grouped-deleted", title: "Deleted Grouped")
        let groupedAlive = try session(key: "codex:grouped-alive", title: "Alive Grouped")

        store.updateSessions([stagingAlive, stagingDeleted, groupedDeleted, groupedAlive])
        store.removeSession(key: stagingDeleted.key)
        store.removeSession(key: groupedDeleted.key)

        let snapshotJSON = """
        {
          "schema_version": 1,
          "revision": 10,
          "generated_at": 1796700000,
          "session_ttl_seconds": 129600,
          "staging_new": [
            {"key": "claude:staging-alive", "ref": "claude:staging-alive", "title": "Alive Staging", "runtime": "claude", "mtime": 1796700000, "live": true, "attention_kind": "none", "project": "Corral"},
            {"key": "claude:staging-deleted", "ref": "claude:staging-deleted", "title": "Deleted Staging", "runtime": "claude", "mtime": 1796699990, "live": true, "attention_kind": "none", "project": "Corral"},
            {"key": "claude:staging-gone-elsewhere", "ref": "claude:staging-gone-elsewhere", "title": "Gone Elsewhere", "runtime": "claude", "mtime": 1796699980, "live": true, "attention_kind": "none", "project": "Corral"}
          ],
          "pinned_active": [],
          "groups": [
            {
              "id": "grp_1",
              "name": "Corral",
              "desc": "Work",
              "last_active_at": 1796700000,
              "session_count": 3,
              "sessions": [
                {"key": "codex:grouped-deleted", "ref": "codex:grouped-deleted", "title": "Deleted Grouped", "runtime": "codex", "mtime": 1796699900, "live": false, "attention_kind": "none", "project": "Corral"},
                {"key": "codex:grouped-alive", "ref": "codex:grouped-alive", "title": "Alive Grouped", "runtime": "codex", "mtime": 1796699800, "live": false, "attention_kind": "none", "project": "Corral"},
                {"key": "codex:outside-window", "ref": "codex:outside-window", "title": "Outside Window", "runtime": "codex", "mtime": 1796699700, "live": false, "attention_kind": "none", "project": "Corral"}
              ]
            }
          ],
          "fallback_recent": []
        }
        """
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data(snapshotJSON.utf8))

        // iOS projection
        let iosSections = SessionListStore.Section.smartSections(
            snapshot: snapshot,
            sessions: store.windowSessions,
            now: 1_796_700_010,
            allowEmbeddedFallback: true,
            isDeleted: { store.isDeleted($0) },
            resolveKey: { store.resolvedKey($0) }
        )
        let iosStagingKeys = iosSections.compactMap { section -> [String]? in
            if case let .smartFallback(items) = section { return items.map(\.key) }
            return nil
        }.flatMap { $0 }
        let iosGroupKeys = iosSections.compactMap { section -> [String]? in
            if case let .smartGroup(_, _, _, items) = section { return items.map(\.key) }
            return nil
        }.flatMap { $0 }

        XCTAssertEqual(iosSections.map(\.id), ["smart-group-grp_1", "smart-fallback"])
        XCTAssertEqual(iosStagingKeys, ["claude:staging-alive"], "Deleted and absent staging_new rows must never resurrect")
        XCTAssertEqual(iosGroupKeys, ["codex:grouped-alive", "codex:outside-window"], "Deleted grouped row must stay hidden while non-deleted outside-window fallback remains")

        // macOS projection
        let macSections = DesktopSidebarProjection.smartSections(
            snapshot: snapshot,
            sessions: store.windowSessions,
            layout: .empty,
            allowEmbeddedFallback: true,
            isDeleted: { store.isDeleted($0) },
            resolveKey: { store.resolvedKey($0) }
        )
        let macStagingKeys = macSections.compactMap { section -> [String]? in
            if case .smartFallback = section.kind { return section.items.map(\.session.key) }
            return nil
        }.flatMap { $0 }
        let macGroupKeys = macSections.compactMap { section -> [String]? in
            if case .smartGroup = section.kind { return section.items.map(\.session.key) }
            return nil
        }.flatMap { $0 }

        XCTAssertEqual(macSections.map(\.id), ["smart-group-grp_1", "smart-fallback"])
        XCTAssertEqual(macStagingKeys, ["claude:staging-alive"])
        XCTAssertEqual(macGroupKeys, ["codex:grouped-alive", "codex:outside-window"])
    }

    func testSmartFallbackInterleavesByRecencyOnIOSAndMac() throws {
        let now: Double = 1_796_700_000
        let newestGroupSession = SessionSummary(
            key: "codex:g-new", runtime: "codex", corralID: "codex:g-new",
            title: "Newest Group", cwd: "/work/A", cwdDisplay: "A",
            mtime: now - 10, live: true, attention: .none
        )
        let recentFallbackSession = SessionSummary(
            key: "codex:fb-mid", runtime: "codex", corralID: "codex:fb-mid",
            title: "Fresh Uncategorized", cwd: "/work/Codes", cwdDisplay: "Codes",
            mtime: now - 60, live: true, attention: .none
        )
        let olderGroupSession = SessionSummary(
            key: "codex:g-old", runtime: "codex", corralID: "codex:g-old",
            title: "Older Group", cwd: "/work/B", cwdDisplay: "B",
            mtime: now - 300, live: false, attention: .none
        )
        let sessions = [newestGroupSession, recentFallbackSession, olderGroupSession]

        let snapshotJSON = """
        {
          "schema_version": 1,
          "revision": 10,
          "generated_at": \(now),
          "session_ttl_seconds": 129600,
          "staging_new": [],
          "pinned_active": [],
          "groups": [
            {
              "id": "grp_new",
              "name": "Group New",
              "desc": "New",
              "last_active_at": \(now - 10),
              "session_count": 1,
              "sessions": [
                {"key": "codex:g-new", "ref": "codex:g-new", "title": "Newest Group", "runtime": "codex", "mtime": \(now - 10), "live": true, "attention_kind": "none", "project": "A"}
              ]
            },
            {
              "id": "grp_old",
              "name": "Group Old",
              "desc": "Old",
              "last_active_at": \(now - 300),
              "session_count": 1,
              "sessions": [
                {"key": "codex:g-old", "ref": "codex:g-old", "title": "Older Group", "runtime": "codex", "mtime": \(now - 300), "live": false, "attention_kind": "none", "project": "B"}
              ]
            }
          ],
          "fallback_recent": [
            {"key": "codex:fb-mid", "ref": "codex:fb-mid", "title": "Fresh Uncategorized", "runtime": "codex", "mtime": \(now - 60), "live": true, "attention_kind": "none", "project": "Codes"}
          ]
        }
        """
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data(snapshotJSON.utf8))

        let iosSections = SessionListStore.Section.smartSections(
            snapshot: snapshot,
            sessions: sessions,
            now: now,
            allowEmbeddedFallback: true,
            isDeleted: { _ in false },
            resolveKey: { $0 }
        )
        XCTAssertEqual(
            iosSections.map(\.id),
            ["smart-group-grp_new", "smart-fallback", "smart-group-grp_old"],
            "iOS unified Other should interleave by recency instead of sinking to the bottom"
        )

        let macSections = DesktopSidebarProjection.smartSections(
            snapshot: snapshot,
            sessions: sessions,
            layout: .empty,
            allowEmbeddedFallback: true,
            isDeleted: { _ in false },
            resolveKey: { $0 }
        )
        XCTAssertEqual(
            macSections.map(\.id),
            ["smart-group-grp_new", "smart-fallback", "smart-group-grp_old"],
            "macOS unified Other should interleave by recency instead of sinking to the bottom"
        )
    }

    func testSmartListFreshUserEmptyToFirstSessionJourneyAndCatchUpPolicy() throws {
        let now = Date().timeIntervalSince1970
        let emptySnap = try JSONDecoder().decode(
            SmartListSnapshot.self,
            from: Data("""
            {"schema_version": 1, "revision": 0, "generated_at": \(now), "groups": [], "staging_new": [], "fallback_recent": [], "pinned_active": []}
            """.utf8)
        )
        // 1. Zero sessions: no catch-up refresh, empty sections on both iOS and Mac.
        XCTAssertFalse(emptySnap.needsInitialCatchUp)
        XCTAssertTrue(SessionListStore.Section.smartSections(snapshot: emptySnap, sessions: [], now: now).isEmpty)
        XCTAssertTrue(DesktopSidebarProjection.smartSections(snapshot: emptySnap, sessions: [], layout: .empty).isEmpty)

        // 2. First newly created live session surfaces immediately in unified Other.
        let first = SessionSummary(
            key: "claude:first-1",
            runtime: "claude",
            title: "Build expense tracker",
            cwd: "/tmp/expense-app",
            mtime: now - 5,
            live: true
        )
        let iosAfterCreate = SessionListStore.Section.smartSections(snapshot: emptySnap, sessions: [first], now: now)
        let macAfterCreate = DesktopSidebarProjection.smartSections(snapshot: emptySnap, sessions: [first], layout: .empty)
        XCTAssertEqual(iosAfterCreate.map(\.id), ["smart-fallback"])
        XCTAssertEqual(macAfterCreate.map(\.id), ["smart-fallback"])
        XCTAssertEqual(iosAfterCreate.first?.sessions.map(\.key), ["claude:first-1"])
        XCTAssertEqual(macAfterCreate.first?.items.map(\.session.key), ["claude:first-1"])

        // 3. Ungrouped fallback_recent triggers catch-up refresh and merges into unified Other.
        let fallbackSnap = try JSONDecoder().decode(
            SmartListSnapshot.self,
            from: Data("""
            {
              "schema_version": 1,
              "revision": 1,
              "generated_at": \(now),
              "groups": [],
              "staging_new": [],
              "fallback_recent": [
                {"key": "claude:first-1", "ref": "claude:first-1", "title": "Build expense tracker", "runtime": "claude", "mtime": \(now - 5), "live": true, "attention_kind": "none", "project": "expense-app"}
              ],
              "pinned_active": []
            }
            """.utf8)
        )
        XCTAssertTrue(fallbackSnap.needsInitialCatchUp)
        XCTAssertEqual(
            SessionListStore.Section.smartSections(snapshot: fallbackSnap, sessions: [first], now: now).map(\.id),
            ["smart-fallback"]
        )
        XCTAssertEqual(
            DesktopSidebarProjection.smartSections(snapshot: fallbackSnap, sessions: [first], layout: .empty).map(\.id),
            ["smart-fallback"]
        )

        // 4. Once grouped, initial catch-up is not needed.
        let groupedSnap = try JSONDecoder().decode(
            SmartListSnapshot.self,
            from: Data("""
            {
              "schema_version": 1,
              "revision": 2,
              "generated_at": \(now),
              "groups": [
                {
                  "id": "grp_exp",
                  "name": "Expense Tracker",
                  "desc": "Personal finance web app",
                  "last_active_at": \(now - 5),
                  "session_count": 1,
                  "sessions": [
                    {"key": "claude:first-1", "ref": "claude:first-1", "title": "Build expense tracker", "runtime": "claude", "mtime": \(now - 5), "live": true, "attention_kind": "none", "project": "expense-app"}
                  ]
                }
              ],
              "staging_new": [],
              "fallback_recent": [],
              "pinned_active": []
            }
            """.utf8)
        )
        XCTAssertFalse(groupedSnap.needsInitialCatchUp)
        XCTAssertEqual(
            SessionListStore.Section.smartSections(snapshot: groupedSnap, sessions: [first], now: now).map(\.id),
            ["smart-group-grp_exp"]
        )
        XCTAssertEqual(
            DesktopSidebarProjection.smartSections(snapshot: groupedSnap, sessions: [first], layout: .empty).map(\.id),
            ["smart-group-grp_exp"]
        )
    }

    func testSmartUnifiedOtherMergesStagingOptimisticFallbackByRecencyOnIOSAndMac() throws {
        let now: Double = 1_796_700_000
        func live(_ key: String, mtime: Double) -> SessionSummary {
            SessionSummary(key: key, runtime: String(key.split(separator: ":").first ?? "codex"), title: key, mtime: mtime, live: true)
        }
        let sessions = [
            live("codex:new-live", mtime: now - 5),
            live("claude:staging-live", mtime: now - 20),
            live("codex:fb-old", mtime: now - 400),
            live("codex:pin-live", mtime: now - 40),
            live("codex:grp-live", mtime: now - 100),
        ]
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 12,
          "generated_at": \(now),
          "staging_new": [
            {"key": "claude:staging-live", "ref": "claude:staging-live", "title": "Staging live", "runtime": "claude", "mtime": \(now - 20), "live": true, "attention_kind": "none", "project": "Work"},
            {"key": "claude:staging-absent", "ref": "claude:staging-absent", "title": "Staging absent", "runtime": "claude", "mtime": \(now - 10), "live": true, "attention_kind": "none", "project": "Work"}
          ],
          "pinned_active": [
            {"key": "codex:pin-live", "ref": "codex:pin-live", "title": "Pinned", "runtime": "codex", "mtime": \(now - 40), "live": true, "attention_kind": "none", "project": "Work"}
          ],
          "groups": [
            {
              "id": "grp_mid", "name": "Work", "desc": "", "last_active_at": \(now - 100), "session_count": 1,
              "sessions": [
                {"key": "codex:grp-live", "ref": "codex:grp-live", "title": "Group", "runtime": "codex", "mtime": \(now - 100), "live": true, "attention_kind": "none", "project": "Work"}
              ]
            }
          ],
          "fallback_recent": [
            {"key": "claude:staging-live", "ref": "claude:staging-live", "title": "Duplicate bucket", "runtime": "claude", "mtime": \(now - 20), "live": true, "attention_kind": "none", "project": "Work"},
            {"key": "codex:fb-old", "ref": "codex:fb-old", "title": "Fallback old", "runtime": "codex", "mtime": \(now - 400), "live": true, "attention_kind": "none", "project": "Work"}
          ]
        }
        """.utf8))

        let ios = SessionListStore.Section.smartSections(
            snapshot: snapshot, sessions: sessions, now: now,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
        )
        XCTAssertEqual(ios.map(\.id), ["smart-pinned-active", "smart-fallback", "smart-group-grp_mid"])
        XCTAssertEqual(ios[1].sessions.map(\.key), ["codex:new-live", "claude:staging-live", "codex:fb-old"])

        let mac = DesktopSidebarProjection.smartSections(
            snapshot: snapshot, sessions: sessions, layout: .empty,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }, now: now
        )
        XCTAssertEqual(mac.map(\.id), ["smart-pinned-active", "smart-fallback", "smart-group-grp_mid"])
        XCTAssertEqual(mac[1].items.map(\.session.key), ["codex:new-live", "claude:staging-live", "codex:fb-old"])
    }

    func testSmartServerSectionsAreAuthoritativeAndReuseTopicIDs() throws {
        let now: Double = 1_796_700_000
        func live(_ key: String, mtime: Double) -> SessionSummary {
            SessionSummary(key: key, runtime: String(key.split(separator: ":").first ?? "codex"), title: key, mtime: mtime, live: true)
        }
        let sessions = [
            live("codex:g-old", mtime: now - 500),
            live("codex:g-new", mtime: now - 1),
            live("codex:other-new", mtime: now - 2),
            live("codex:g2", mtime: now - 50),
            live("codex:pin", mtime: now - 400),
        ]
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 20,
          "generated_at": \(now),
          "staging_new": [
            {"key": "claude:ghost", "ref": "claude:ghost", "title": "Ghost staging", "runtime": "claude", "mtime": \(now - 3), "live": true, "attention_kind": "none", "project": "Work"}
          ],
          "pinned_active": [],
          "groups": [
            {"id": "grp_legacy", "name": "Legacy", "desc": "", "sessions": [{"key": "codex:g2", "title": "Legacy", "runtime": "codex", "mtime": \(now - 50), "live": true}]}
          ],
          "fallback_recent": [],
          "sections": [
            {
              "id": "grp_old", "name": "Old Topic", "desc": "Legacy topic", "last_active_at": \(now - 500), "kind": "topic",
              "sessions": [
                {"key": "codex:g-old", "ref": "codex:g-old", "title": "Old row first", "runtime": "codex", "mtime": \(now - 500), "live": true, "attention_kind": "none", "project": "Work"},
                {"key": "codex:g-new", "ref": "codex:g-new", "title": "New row second", "runtime": "codex", "mtime": \(now - 1), "live": true, "attention_kind": "none", "project": "Work"}
              ]
            },
            {
              "id": "server-other-id", "name": "Unused other name", "last_active_at": \(now - 2), "kind": "other",
              "sessions": [
                {"key": "claude:ghost", "ref": "claude:ghost", "title": "Ghost staging", "runtime": "claude", "mtime": \(now - 3), "live": true, "attention_kind": "none", "project": "Work"},
                {"key": "codex:fb-out", "ref": "codex:fb-out", "title": "Fallback embedded", "runtime": "codex", "mtime": \(now - 4), "live": false, "attention_kind": "none", "project": "Work"},
                {"key": "codex:other-new", "ref": "codex:other-new", "title": "Other live", "runtime": "codex", "mtime": \(now - 2), "live": true, "attention_kind": "none", "project": "Work"}
              ]
            },
            {
              "id": "grp_new", "name": "New Topic", "desc": "", "last_active_at": \(now - 50), "kind": "topic",
              "sessions": [
                {"key": "codex:g2", "ref": "codex:g2", "title": "New topic", "runtime": "codex", "mtime": \(now - 50), "live": true, "attention_kind": "none", "project": "Work"}
              ]
            },
            {
              "id": "smart.pinned_active", "name": "Active", "kind": "pinned_active",
              "sessions": [
                {"key": "codex:pin", "ref": "codex:pin", "title": "Pinned", "runtime": "codex", "mtime": \(now - 400), "live": true, "attention_kind": "none", "project": "Work"}
              ]
            }
          ]
        }
        """.utf8))

        let ios = SessionListStore.Section.smartSections(
            snapshot: snapshot, sessions: sessions, now: now,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
        )
        XCTAssertEqual(
            ios.map(\.id),
            ["smart-group-grp_old", "smart-fallback", "smart-group-grp_new", "smart-pinned-active"],
            "Server section order and existing topic IDs must be preserved verbatim"
        )
        XCTAssertEqual(ios[0].sessions.map(\.key), ["codex:g-old", "codex:g-new"])
        XCTAssertEqual(
            ios[1].sessions.map(\.key),
            ["claude:ghost", "codex:fb-out", "codex:other-new"],
            "Other must be trusted like topics with identical embedded-fallback eligibility"
        )

        let mac = DesktopSidebarProjection.smartSections(
            snapshot: snapshot, sessions: sessions, layout: .empty,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }, now: now
        )
        XCTAssertEqual(mac.map(\.id), ["smart-group-grp_old", "smart-fallback", "smart-group-grp_new", "smart-pinned-active"])
        XCTAssertEqual(mac[0].items.map(\.session.key), ["codex:g-old", "codex:g-new"])
        XCTAssertEqual(mac[1].items.map(\.session.key), ["claude:ghost", "codex:fb-out", "codex:other-new"])

        // Omit an empty server Other section.
        let omitOther = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 21, "generated_at": \(now), "staging_new": [], "pinned_active": [], "groups": [], "fallback_recent": [],
          "sections": [
            {"id": "grp_only", "name": "Only", "kind": "topic", "sessions": [{"key": "codex:g2", "title": "Only", "runtime": "codex", "mtime": \(now - 50), "live": true}]},
            {"id": "other", "name": "Other", "kind": "other", "sessions": []}
          ]
        }
        """.utf8))
        XCTAssertEqual(
            SessionListStore.Section.smartSections(snapshot: omitOther, sessions: sessions, now: now).map(\.id),
            ["smart-group-grp_only"]
        )
        XCTAssertEqual(
            DesktopSidebarProjection.smartSections(snapshot: omitOther, sessions: sessions, layout: .empty).map(\.id),
            ["smart-group-grp_only"]
        )
    }

    func testSmartServerSectionsKeepOptimisticRowsAndPreserveServerOrderOnAck() throws {
        let now: Double = 1_796_700_000
        let optimistic = SessionSummary(key: "codex:new-live", runtime: "codex", title: "New", mtime: now - 1, live: true)
        let existing = SessionSummary(key: "codex:old-live", runtime: "codex", title: "Old", mtime: now - 200, live: true)
        let base = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 30, "generated_at": \(now - 10), "staging_new": [], "pinned_active": [], "groups": [], "fallback_recent": [],
          "sections": [
            {"id": "grp_work", "name": "Work", "kind": "topic", "sessions": [
              {"key": "codex:old-live", "title": "Old", "runtime": "codex", "mtime": \(now - 200), "live": true}
            ]},
            {"id": "other", "name": "Other", "kind": "other", "sessions": []}
          ]
        }
        """.utf8))
        let beforeAck = SessionListStore.Section.smartSections(
            snapshot: base, sessions: [optimistic, existing], now: now,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
        )
        XCTAssertEqual(beforeAck.map(\.id), ["smart-group-grp_work", "smart-fallback"])
        XCTAssertEqual(beforeAck[1].sessions.map(\.key), ["codex:new-live"])

        // After acknowledgement the server owns member order even if the acked row is oldest/newest.
        let acked = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 31, "generated_at": \(now), "staging_new": [], "pinned_active": [], "groups": [], "fallback_recent": [],
          "sections": [
            {"id": "grp_work", "name": "Work", "kind": "topic", "sessions": [
              {"key": "codex:old-live", "title": "Old", "runtime": "codex", "mtime": \(now - 200), "live": true},
              {"key": "codex:new-live", "title": "New", "runtime": "codex", "mtime": \(now - 1), "live": true}
            ]}
          ]
        }
        """.utf8))
        let afterAck = SessionListStore.Section.smartSections(
            snapshot: acked, sessions: [optimistic, existing], now: now,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
        )
        XCTAssertEqual(afterAck.map(\.id), ["smart-group-grp_work"])
        XCTAssertEqual(afterAck[0].sessions.map(\.key), ["codex:old-live", "codex:new-live"])
    }

    func testSmartServerEmptySectionsDoNotResurrectOmittedRowsButShowPendingNewerThanGeneratedAt() throws {
        let now: Double = 1_796_700_000
        let omittedRecent = SessionSummary(
            key: "codex:recent-omitted", runtime: "codex", title: "Recent omitted",
            mtime: now - 5, live: true
        )
        let pendingLocal = SessionSummary(
            key: "codex:pending-new", runtime: "codex", title: "Pending new",
            mtime: now + 1, live: true
        )
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 40, "generated_at": \(now), "staging_new": [], "pinned_active": [],
          "groups": [], "fallback_recent": [], "sections": []
        }
        """.utf8))

        XCTAssertTrue(
            SessionListStore.Section.smartSections(
                snapshot: snapshot, sessions: [omittedRecent], now: now,
                allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
            ).isEmpty,
            "sections: [] must not resurrect an omitted live row merely because it is active within 5 minutes"
        )
        XCTAssertTrue(
            DesktopSidebarProjection.smartSections(
                snapshot: snapshot, sessions: [omittedRecent], layout: .empty,
                allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }, now: now
            ).isEmpty
        )

        let ios = SessionListStore.Section.smartSections(
            snapshot: snapshot, sessions: [omittedRecent, pendingLocal], now: now,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
        )
        XCTAssertEqual(ios.map(\.id), ["smart-fallback"])
        XCTAssertEqual(ios.first?.sessions.map(\.key), ["codex:pending-new"])
        let mac = DesktopSidebarProjection.smartSections(
            snapshot: snapshot, sessions: [omittedRecent, pendingLocal], layout: .empty,
            allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }, now: now
        )
        XCTAssertEqual(mac.map(\.id), ["smart-fallback"])
        XCTAssertEqual(mac.first?.items.map(\.session.key), ["codex:pending-new"])

        // Without a positive generation timestamp, authoritative sections do not guess pending rows.
        let noTimestamp = try JSONDecoder().decode(SmartListSnapshot.self, from: Data("""
        {
          "revision": 41, "staging_new": [], "pinned_active": [],
          "groups": [], "fallback_recent": [], "sections": []
        }
        """.utf8))
        XCTAssertTrue(
            SessionListStore.Section.smartSections(
                snapshot: noTimestamp, sessions: [omittedRecent], now: now,
                allowEmbeddedFallback: true, isDeleted: { _ in false }, resolveKey: { $0 }
            ).isEmpty
        )
    }

    func testApplyAliasesOverwritesStalePersistedAliasWithAuthoritativeTarget() {
        let store = SessionListStore()
        let wrong = SessionSummary(
            key: "antigravity:933fa3f6",
            runtime: "antigravity",
            title: "PocketDesktop",
            cwd: "/tmp/Codes/PocketDesktop",
            mtime: 100
        )
        let right = SessionSummary(
            key: "antigravity:e55cc566",
            runtime: "antigravity",
            title: "Corral Handoff",
            cwd: "/tmp/Codes/Corral",
            mtime: 200
        )
        let provisional = SessionSummary(
            key: "antigravity:b84a0c20",
            runtime: "antigravity",
            title: "Antigravity · 新会话",
            cwd: "/tmp/Codes/Corral",
            mtime: 190
        )
        store.updateSessions([wrong, provisional])

        // Simulate stale/wrong provisional promotion persisted earlier.
        XCTAssertTrue(store.applyAliases(["antigravity:b84a0c20": "antigravity:933fa3f6"]))
        XCTAssertEqual(store.resolvedKey("antigravity:b84a0c20"), "antigravity:933fa3f6")

        // Host later publishes the real canonical target for the same provisional key.
        store.updateSessions([wrong, right])
        XCTAssertTrue(
            store.applyAliases(["antigravity:b84a0c20": "antigravity:e55cc566"]),
            "Authoritative host alias must overwrite a previously persisted wrong alias"
        )
        XCTAssertEqual(store.resolvedKey("antigravity:b84a0c20"), "antigravity:e55cc566")
        XCTAssertEqual(store.session(for: "antigravity:b84a0c20")?.key, "antigravity:e55cc566")
        XCTAssertEqual(store.session(for: "antigravity:933fa3f6")?.title, "PocketDesktop")
    }

    func testDesktopLayoutCanonicalizedPromotesSplitMembersFocusAndPins() {
        let store = SessionListStore()
        let prov = SessionSummary(key: "antigravity:b84a0c20", runtime: "antigravity", title: "New", cwd: "/tmp/corral", mtime: 10)
        let canon = SessionSummary(key: "antigravity:e55cc566", runtime: "antigravity", title: "Real", cwd: "/tmp/corral", mtime: 20)
        let peer = SessionSummary(key: "pi:802a3c0f", runtime: "pi", title: "Peer", cwd: "/tmp/corral", mtime: 15)
        store.updateSessions([prov, canon, peer])
        XCTAssertTrue(store.applyAliases(["antigravity:b84a0c20": "antigravity:e55cc566"]))

        let rawLayout = DesktopLayout(
            revision: 7,
            groups: [
                DesktopGroup(
                    id: "grp-1",
                    name: "split",
                    project: "/tmp/corral",
                    members: ["pi:802a3c0f", "antigravity:b84a0c20"],
                    focus: "antigravity:b84a0c20"
                )
            ],
            pinnedSessions: ["antigravity:b84a0c20": 123.0]
        )
        let canonical = rawLayout.canonicalized { store.resolvedKey($0) }
        XCTAssertEqual(canonical.group(containing: "antigravity:e55cc566")?.id, "grp-1")
        XCTAssertEqual(canonical.groups.first?.members, ["pi:802a3c0f", "antigravity:e55cc566"])
        XCTAssertEqual(canonical.groups.first?.focus, "antigravity:e55cc566")
        XCTAssertEqual(canonical.pinnedSessions["antigravity:e55cc566"], 123.0)
        XCTAssertNil(canonical.pinnedSessions["antigravity:b84a0c20"])
    }

    func testConversationStorePromoteSessionKeyMigratesIdentityAndPersistedTail() {
        let hostID = "promote-key-test-\(UUID().uuidString)"
        let store = ConversationStore(
            sessionKey: "antigravity:prov1",
            client: nil,
            live: true,
            hostID: hostID
        )
        _ = store.enqueueLocalUser("draft before promotion")
        store.promoteSessionKey(to: "antigravity:canon1")
        XCTAssertEqual(store.sessionKey, "antigravity:canon1")

        let reloaded = ConversationTailCache.load(hostID: hostID, sessionKey: "antigravity:canon1")
        XCTAssertNotNil(reloaded)
        XCTAssertTrue(reloaded?.messages.contains(where: { $0.text == "draft before promotion" }) == true)
    }

    func testChronologicalSectionsPreserveFirstSeenOrderAcrossLiveUpdatesAndAliasMigration() {
        let now = Date()
        let store = SessionListStore(now: { now }, calendar: { .current })
        store.loadPersisted(hostID: "stable-order-host-\(UUID().uuidString)")

        let t0 = now.timeIntervalSince1970
        let s1 = SessionSummary(key: "codex:first", runtime: "codex", title: "First", cwd: "/p", mtime: t0 - 10, live: true)
        let s2 = SessionSummary(key: "codex:prov2", runtime: "codex", title: "Second", cwd: "/p", mtime: t0 - 20, live: true)
        let s3 = SessionSummary(key: "codex:third", runtime: "codex", title: "Third", cwd: "/p", mtime: t0 - 30, live: true)
        store.updateSessions([s1, s2, s3])
        XCTAssertEqual(store.sections.first?.sessions.map(\.key), ["codex:first", "codex:prov2", "codex:third"])

        // Live mtime tick: third becomes newest -> order MUST NOT reshuffle.
        let s3Hot = SessionSummary(key: "codex:third", runtime: "codex", title: "Third", cwd: "/p", mtime: t0 + 50, live: true)
        store.updateSessions([s3Hot, s1, s2])
        XCTAssertEqual(store.sections.first?.sessions.map(\.key), ["codex:first", "codex:prov2", "codex:third"])

        // Provisional -> canonical alias migration keeps slot 1 in place.
        store.migrateSession(from: "codex:prov2", to: "codex:canon2")
        XCTAssertEqual(store.sections.first?.sessions.map(\.key), ["codex:first", "codex:canon2", "codex:third"])

        // Brand-new session inserts at the top without reshuffling existing rows.
        let brandNew = SessionSummary(key: "codex:fresh", runtime: "codex", title: "Fresh", cwd: "/p", mtime: t0 + 60, live: true)
        store.updateSessions([brandNew, s3Hot, s1, SessionSummary(key: "codex:canon2", runtime: "codex", title: "Second", cwd: "/p", mtime: t0 - 20, live: true)])
        XCTAssertEqual(store.sections.first?.sessions.map(\.key), ["codex:fresh", "codex:first", "codex:canon2", "codex:third"])

        // Explicit reset (pull-to-refresh) rebases to current recency.
        store.resetStableOrder()
        XCTAssertEqual(store.sections.first?.sessions.map(\.key), ["codex:fresh", "codex:third", "codex:first", "codex:canon2"])
    }
}
