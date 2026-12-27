import XCTest
@testable import Corral

@MainActor
final class DesktopSidebarProjectionTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// Sunday 2026-10-04 15:00 +08:00.
    private var now: Date { Date(timeIntervalSince1970: 1_791_097_200) }

    private func session(_ key: String, hoursAgo: Double, live: Bool = false, title: String = "", cwd: String = "/p") -> SessionSummary {
        SessionSummary(
            key: key, runtime: "claude", title: title.isEmpty ? key : title, cwd: cwd,
            mtime: now.timeIntervalSince1970 - hoursAgo * 3600, live: live
        )
    }

    func testCachedProjectionReusesRowsAndDisclosureMembership() {
        let cache = DesktopSidebarProjection.Cache()
        var order = DesktopSidebarProjection.StableOrder()
        let sessions = [session("a", hoursAgo: 1), session("b", hoursAgo: 2)]
        for _ in 0..<100 {
            let sections = cache.sections(hostID: "host", sessions: sessions, layout: .empty,
                filter: "", order: &order, now: now, calendar: calendar)
            XCTAssertEqual(cache.visibleKeys(expanding: Set(sections.map(\.id))), ["a", "b"])
        }
        XCTAssertEqual(cache.buildCount, 1)
        XCTAssertEqual(cache.visibilityBuildCount, 1)
        XCTAssertEqual(cache.visibleKeys(expanding: []), [])
        XCTAssertEqual(cache.visibilityBuildCount, 2)
        XCTAssertEqual(cache.buildCount, 1, "Disclosure must not sort/group the list again")
    }

    func testCachedProjectionInvalidatesEveryPresentationInput() {
        let cache = DesktopSidebarProjection.Cache()
        var order = DesktopSidebarProjection.StableOrder()
        var sessions = [session("a", hoursAgo: 1), session("b", hoursAgo: 2)]
        func project(host: String = "host", layout: DesktopLayout = .empty,
                     filter: String = "", date: Date? = nil, calendar nextCalendar: Calendar? = nil)
                     -> [DesktopSidebarProjection.Section] {
            cache.sections(hostID: host, sessions: sessions, layout: layout, filter: filter,
                order: &order, now: date ?? now, calendar: nextCalendar ?? calendar)
        }
        _ = project()
        sessions[0].title = "Changed title"
        XCTAssertEqual(project().first?.items.first?.session.title, "Changed title")
        XCTAssertEqual(cache.buildCount, 2)
        let pinned = DesktopLayout(revision: 1, groups: [], pinnedSessions: ["b": 1])
        XCTAssertEqual(project(layout: pinned).first?.id, "pinned")
        XCTAssertEqual(project(filter: "Changed").flatMap(\.items).map { $0.session.key }, ["a"])
        _ = project(date: now.addingTimeInterval(86_400))
        var utc = calendar
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        _ = project(calendar: utc)
        XCTAssertEqual(cache.buildCount, 6)
        sessions.removeFirst()
        XCTAssertEqual(project().flatMap(\.items).map { $0.session.key }, ["b"])
        XCTAssertEqual(cache.visibleKeys(expanding: ["today"]), ["b"], "Removed rows cannot be repaired")
        _ = project(host: "other-host")
        XCTAssertEqual(cache.buildCount, 8)
        XCTAssertEqual(order.rank.count, 1, "First-seen order belongs to the current host")
    }

    func testSplitMembersRemainFlatAndRetainMembershipWhenFiltered() {
        let group = DesktopGroup(id: "g", name: "Group Apple", members: ["a", "b"])
        let layout = DesktopLayout(revision: 1, groups: [group], pinnedSessions: [:])
        let sessions = [session("a", hoursAgo: 1, title: "alpha"), session("b", hoursAgo: 2, title: "beta")]
        var order = DesktopSidebarProjection.StableOrder()
        let both = DesktopSidebarProjection.sections(
            sessions: sessions, layout: layout, filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(both.flatMap(\.items).map(\.id), ["session:a", "session:b"])

        var filteredOrder = DesktopSidebarProjection.StableOrder()
        let filtered = DesktopSidebarProjection.sections(
            sessions: sessions, layout: layout, filter: "alpha", order: &filteredOrder, now: now, calendar: calendar
        )
        XCTAssertEqual(filtered.flatMap(\.items).map(\.id), ["session:a"])
        XCTAssertEqual(filtered.first?.items.first?.split?.id, "g")
    }

    func testEachSessionAppearsOnceWithRepeatedInputAndOverlappingGroups() {
        // A layout briefly listing a session in two groups, or a repeated
        // session record, must never yield two rows with one identity.
        let layout = DesktopLayout(revision: 1, groups: [
            DesktopGroup(id: "g1", name: "Group Apple", members: ["a", "b"]),
            DesktopGroup(id: "g2", name: "Group Pear", members: ["b", "c", "d"]),
            DesktopGroup(id: "g3", name: "Group Fig", members: ["e", "e"]),
        ], pinnedSessions: [:])
        let sessions = ["a", "b", "c", "d", "e", "f", "f"].map { session($0, hoursAgo: 1) }
        var order = DesktopSidebarProjection.StableOrder()
        let result = DesktopSidebarProjection.sections(
            sessions: sessions, layout: layout, filter: "", order: &order, now: now, calendar: calendar
        )
        let keys = result.flatMap(\.items).map { $0.session.key }
        XCTAssertEqual(keys.sorted(), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(result.flatMap(\.items).count, 6)
        XCTAssertEqual(result.flatMap(\.items).first { $0.session.key == "b" }?.split?.id, "g1")
    }

    func testFilterNeverMatchesSplitIdentity() {
        // Splits are never named: the hidden internal fruit identity never matches.
        let sessions = [session("a", hoursAgo: 1), session("b", hoursAgo: 1), session("c", hoursAgo: 1)]
        let layout = DesktopLayout(revision: 1, groups: [DesktopGroup(id: "g", name: "Group Cherry", members: ["a", "b"])], pinnedSessions: [:])
        var order = DesktopSidebarProjection.StableOrder()
        let hidden = DesktopSidebarProjection.sections(
            sessions: sessions, layout: layout, filter: "cherry", order: &order, now: now, calendar: calendar
        )
        XCTAssertTrue(hidden.flatMap(\.items).isEmpty)
    }

    func testPinnedBlockFirstNewestPinFirst() {
        let layout = DesktopLayout(revision: 1, groups: [], pinnedSessions: ["old": 10, "new": 20])
        var order = DesktopSidebarProjection.StableOrder()
        let result = DesktopSidebarProjection.sections(
            sessions: [session("old", hoursAgo: 1), session("new", hoursAgo: 50), session("plain", hoursAgo: 1)],
            layout: layout, filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(result.first?.kind, .pinned)
        XCTAssertEqual(result.first?.items.map(\.id), ["session:new", "session:old"])
        XCTAssertEqual(result.last?.items.map(\.id), ["session:plain"])
    }

    func testLocalCalendarBuckets() {
        var order = DesktopSidebarProjection.StableOrder()
        let result = DesktopSidebarProjection.sections(
            sessions: [
                session("today", hoursAgo: 2),
                session("yesterday", hoursAgo: 20),
                session("friday", hoursAgo: 50),
                session("old", hoursAgo: 24 * 30),
                session("live-old", hoursAgo: 24 * 30, live: true),
            ],
            layout: .empty, filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(result.map(\.id), ["today", "yesterday", "weekday-6", "older"])
        XCTAssertEqual(Set(result[0].items.map(\.id)), ["session:today"])
        XCTAssertEqual(Set(result.last!.items.map(\.id)), ["session:old", "session:live-old"])
    }

    func testBucketThresholdsUseLocalCalendarDaysAcrossDSTAndTimezone() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 0, minute: 30))!
        let startToday = calendar.startOfDay(for: now)
        func start(daysAgo: Int) -> Date {
            calendar.date(byAdding: .day, value: -daysAgo, to: startToday)!
        }
        let thresholds = DesktopSidebarProjection.BucketThresholds(now: now, calendar: calendar)
        XCTAssertEqual(thresholds.bucket(forMtime: startToday.timeIntervalSince1970), .today)
        XCTAssertEqual(thresholds.bucket(forMtime: startToday.addingTimeInterval(-1).timeIntervalSince1970), .yesterday)
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 1).timeIntervalSince1970), .yesterday)
        // 2026-03-08 is a 23-hour spring-forward day; its end still belongs to Sunday.
        XCTAssertEqual(start(daysAgo: 1).timeIntervalSince(start(daysAgo: 2)), 23 * 3600)
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 1).addingTimeInterval(-1).timeIntervalSince1970), .weekday(1))
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 2).timeIntervalSince1970), .weekday(1))
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 3).timeIntervalSince1970), .weekday(7))
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 6).timeIntervalSince1970), .weekday(4))
        XCTAssertEqual(thresholds.bucket(forMtime: start(daysAgo: 6).addingTimeInterval(-1).timeIntervalSince1970), .older)
        XCTAssertEqual(thresholds.bucket(forMtime: 0), .older)
        XCTAssertEqual(
            DesktopSidebarProjection.orderedBuckets(now: now, calendar: calendar),
            [.today, .yesterday, .weekday(1), .weekday(7), .weekday(6), .weekday(5), .weekday(4), .older]
        )
        var utcCalendar = calendar
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        let instant = utcCalendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 3, minute: 30))!
        let mtime = utcCalendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 20, minute: 0))!
        let item = DesktopSidebarProjection.Item(
            session: SessionSummary(key: "tz", runtime: "claude", mtime: mtime.timeIntervalSince1970),
            split: nil
        )
        XCTAssertEqual(DesktopSidebarProjection.bucket(for: item, now: instant, calendar: utcCalendar), .yesterday)
        XCTAssertEqual(DesktopSidebarProjection.bucket(for: item, now: instant, calendar: calendar), .today)
    }

    func testLiveGroupUsesActivityAndMovesAcrossMidnightWithoutMetadataChanges() {
        let group = DesktopGroup(id: "g", name: "", members: ["a", "b"])
        let layout = DesktopLayout(revision: 0, groups: [group], pinnedSessions: [:])
        let sessions = [session("a", hoursAgo: 1, live: true), session("b", hoursAgo: 2, live: true)]
        var order = DesktopSidebarProjection.StableOrder()
        let before = DesktopSidebarProjection.sections(sessions: sessions, layout: layout, filter: "", order: &order, now: now, calendar: calendar)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: now)!
        let after = DesktopSidebarProjection.sections(sessions: sessions, layout: layout, filter: "", order: &order, now: nextDay, calendar: calendar)
        XCTAssertEqual(before.map(\.id), ["today"])
        XCTAssertEqual(after.map(\.id), ["yesterday"])
        XCTAssertEqual(before.first?.items.map(\.id), after.first?.items.map(\.id))
    }

    func testStableOrderKeepsShownRowsAndInsertsOldNewcomersByTime() {
        var order = DesktopSidebarProjection.StableOrder()
        var sessions = [session("a", hoursAgo: 1), session("b", hoursAgo: 2)]
        _ = DesktopSidebarProjection.sections(sessions: sessions, layout: .empty, filter: "", order: &order, now: now, calendar: calendar)
        // b becomes newest by mtime; a new session c appears.
        sessions = [session("a", hoursAgo: 1), session("b", hoursAgo: 0.1), session("c", hoursAgo: 3)]
        let result = DesktopSidebarProjection.sections(sessions: sessions, layout: .empty, filter: "", order: &order, now: now, calendar: calendar)
        XCTAssertEqual(result.first?.items.map(\.id), ["session:a", "session:b", "session:c"])
    }

    func testNewSessionStillPrecedesExistingRows() {
        var order = DesktopSidebarProjection.StableOrder()
        let existing = [session("a", hoursAgo: 1), session("b", hoursAgo: 2)]
        _ = DesktopSidebarProjection.sections(sessions: existing, layout: .empty, filter: "", order: &order, now: now, calendar: calendar)
        let result = DesktopSidebarProjection.sections(sessions: existing + [session("new", hoursAgo: 0), session("empty", hoursAgo: 12, live: true)], layout: .empty, filter: "", order: &order, now: now, calendar: calendar)
        XCTAssertEqual(result.first?.items.map(\.id), ["session:new", "session:a", "session:b", "session:empty"])
    }

    func testGroupArrivingAfterFirstRenderKeepsItsMembersPlace() {
        var order = DesktopSidebarProjection.StableOrder()
        let sessions = [session("live", hoursAgo: 0.1), session("a", hoursAgo: 4), session("b", hoursAgo: 5)]
        _ = DesktopSidebarProjection.sections(sessions: sessions, layout: .empty, filter: "", order: &order, now: now, calendar: calendar)
        let layout = DesktopLayout(revision: 2, groups: [DesktopGroup(id: "g", name: "Group Pear", members: ["a", "b"])], pinnedSessions: [:])
        let result = DesktopSidebarProjection.sections(sessions: sessions, layout: layout, filter: "", order: &order, now: now, calendar: calendar)
        XCTAssertEqual(result.first?.items.map(\.id), ["session:live", "session:a", "session:b"])
    }

    func testCollapsedSplitKeepsEveryMemberInItsOwnDateBucket() {
        let group = DesktopGroup(id: "g", name: "", members: ["a", "b"], collapsed: true)
        var order = DesktopSidebarProjection.StableOrder()
        let result = DesktopSidebarProjection.sections(
            sessions: [session("a", hoursAgo: 1), session("b", hoursAgo: 20)],
            layout: DesktopLayout(revision: 1, groups: [group], pinnedSessions: [:]),
            filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(result.map(\.id), ["today", "yesterday"])
        XCTAssertEqual(result.flatMap(\.items).map(\.id), ["session:a", "session:b"])
        XCTAssertTrue(result.flatMap(\.items).allSatisfy { $0.split?.collapsed == true })
    }

    func testPinnedSplitExposesFlatMembersAndPreservesIndividualPinTimes() {
        let group = DesktopGroup(id: "g", name: "", members: ["a", "b"], pinned: true, pinnedAt: 20)
        var order = DesktopSidebarProjection.StableOrder()
        let result = DesktopSidebarProjection.sections(
            sessions: [session("a", hoursAgo: 1), session("b", hoursAgo: 2), session("c", hoursAgo: 3)],
            layout: DesktopLayout(revision: 1, groups: [group], pinnedSessions: ["b": 30, "c": 10]),
            filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(result.map(\.id), ["pinned"])
        XCTAssertEqual(result.first?.items.map(\.id), ["session:b", "session:a", "session:c"])
    }

    /// TUI pin semantics: a split member's effective pin is the split's pin,
    /// not a stale independent entry. This drives the menu labels and batch
    /// desired state, so testing `pinnedSessions` alone would report a pinned
    /// member as unpinned and turn Pin into an unpin action.
    func testSplitPinIsTheEffectivePinForEveryMember() {
        let pinned = DesktopLayout(
            revision: 1,
            groups: [DesktopGroup(id: "g", name: "", members: ["a", "b"], pinned: true, pinnedAt: 20)],
            pinnedSessions: ["c": 10]
        )
        XCTAssertTrue(pinned.isPinned("a"))
        XCTAssertTrue(pinned.isPinned("b"))
        XCTAssertTrue(pinned.isPinned("c"))
        XCTAssertFalse(pinned.isPinned("d"))

        let unpinned = DesktopLayout(
            revision: 2,
            groups: [DesktopGroup(id: "g", name: "", members: ["a", "b"])],
            pinnedSessions: ["a": 10, "c": 10]
        )
        XCTAssertFalse(unpinned.isPinned("a"), "a visible split has no independent member pin")
        XCTAssertFalse(unpinned.isPinned("b"))
        XCTAssertTrue(unpinned.isPinned("c"))
    }

    func testJoiningLeavingAndCollapsingSplitNeverMovesRows() {
        let sessions = [session("a", hoursAgo: 1), session("c", hoursAgo: 2), session("b", hoursAgo: 3)]
        var order = DesktopSidebarProjection.StableOrder()
        let baseline = DesktopSidebarProjection.sections(
            sessions: sessions, layout: .empty, filter: "", order: &order, now: now, calendar: calendar
        ).flatMap(\.items).map(\.id)
        for collapsed in [false, true] {
            let group = DesktopGroup(id: "g", name: "", members: ["b", "a"], collapsed: collapsed)
            let result = DesktopSidebarProjection.sections(
                sessions: sessions, layout: DesktopLayout(revision: 2, groups: [group], pinnedSessions: [:]),
                filter: "", order: &order, now: now, calendar: calendar
            )
            XCTAssertEqual(result.flatMap(\.items).map(\.id), baseline)
        }
        let dissolved = DesktopSidebarProjection.sections(
            sessions: sessions, layout: .empty, filter: "", order: &order, now: now, calendar: calendar
        )
        XCTAssertEqual(dissolved.flatMap(\.items).map(\.id), baseline)
        XCTAssertTrue(dissolved.flatMap(\.items).allSatisfy { $0.split == nil })
    }

    /// Full-text matches carry the sessions.list summary; older hosts omit it.
    func testFulltextMatchDecodesOptionalSessionSummary() throws {
        let json = """
        {"total": 2, "matches": [
          {"key": "codex:a", "title": "Store review", "total_hits": 3,
           "session": {"key": "codex:a", "runtime": "codex", "title": "Store review",
                       "cwd": "/work/Corral", "cwd_display": "/work/Corral", "mtime": 1791097200.5},
           "lines": [{"role": "assistant", "text": "isolated VM", "spans": [[9, 11]], "ts": 1.0}]},
          {"key": "claude:b", "title": "Old host", "total_hits": 1, "lines": []}
        ]}
        """
        let response = try JSONDecoder().decode(FulltextSearchResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.matches.count, 2)
        let session = try XCTUnwrap(response.matches[0].session)
        XCTAssertEqual(session.runtime, "codex")
        XCTAssertEqual(session.mtime, 1_791_097_200.5)
        XCTAssertEqual(SessionPresentation.projectName(from: session), "Corral")
        XCTAssertEqual(response.matches[0].lines.first?.spans, [[9, 11]])
        XCTAssertNil(response.matches[1].session)
    }

    /// Hit lines keep host scalar offsets; a late first hit is moved into view.
    func testFulltextSnippetWindowsLateHitsInScalarOffsets() {
        let early = FulltextLine(role: "user", text: "find 虚拟 here", spans: [[5, 7]])
        let kept = FulltextSnippet.window(early, maxLeadScalars: 90, lead: 20)
        XCTAssertEqual(kept.text, "find 虚拟 here")
        XCTAssertEqual(kept.ranges, [5..<7])

        // Emoji with a variation selector counts as two scalars, as in Python.
        let prefix = String(repeating: "字", count: 100) + "👍🏻"
        let late = FulltextLine(role: "assistant", text: prefix + "关键词尾巴", spans: [[102, 105], [0, 1]])
        let window = FulltextSnippet.window(late, maxLeadScalars: 90, lead: 20)
        let scalars = Array(window.text.unicodeScalars)
        XCTAssertEqual(String(scalars[0]), "…")
        XCTAssertEqual(window.ranges.first, 21..<24)
        XCTAssertEqual(String(String.UnicodeScalarView(scalars[21..<24])), "关键词")
        XCTAssertEqual(window.ranges.count, 1, "spans before the window are dropped")

        let malformed = FulltextLine(role: "user", text: "short", spans: [[3], [4, 2], [2, 99]])
        XCTAssertEqual(FulltextSnippet.window(malformed, maxLeadScalars: 90, lead: 20).ranges, [2..<5])
    }

    func testSectionHeaderStatusDotCoversSmartAndDateSections() {
        let unread = SessionSummary(key: "codex:r", attention: .unread, marker: "unread")
        let waiting = SessionSummary(key: "codex:y", attention: .waiting, marker: "waiting")
        let working = SessionSummary(key: "codex:g", attention: .working, marker: "working")

        // Date-grouped & pinned sections share the exact same inline + stacked-dock rollup model.
        let pinnedSection = DesktopSidebarProjection.Section(
            kind: .pinned,
            items: [.init(session: working, split: nil), .init(session: unread, split: nil)]
        )
        let todaySection = DesktopSidebarProjection.Section(
            kind: .bucket(.today),
            items: [.init(session: working, split: nil), .init(session: waiting, split: nil)]
        )
        XCTAssertEqual(pinnedSection.dominantStatusMarker, .unread)
        XCTAssertEqual(pinnedSection.headerStatusDot(surface: .inline(isExpanded: false)), .unread)
        XCTAssertNil(pinnedSection.headerStatusDot(surface: .inline(isExpanded: true)))
        XCTAssertEqual(pinnedSection.headerStatusDot(surface: .stackedDock), .unread)

        XCTAssertEqual(todaySection.dominantStatusMarker, .waiting)
        XCTAssertEqual(todaySection.headerStatusDot(surface: .inline(isExpanded: false)), .waiting)
        XCTAssertNil(todaySection.headerStatusDot(surface: .inline(isExpanded: true)))
        XCTAssertEqual(todaySection.headerStatusDot(surface: .stackedDock), .waiting)

        let smartGroup = DesktopSidebarProjection.Section(
            kind: .smartGroup(id: "grp_1", name: "Corral", desc: ""),
            items: [
                .init(session: working, split: nil),
                .init(session: waiting, split: nil),
            ]
        )
        XCTAssertEqual(smartGroup.dominantStatusMarker, .waiting)
        XCTAssertEqual(smartGroup.headerStatusDot(surface: .inline(isExpanded: false)), .waiting)
        XCTAssertNil(
            smartGroup.headerStatusDot(surface: .inline(isExpanded: true)),
            "Expanded inline section header must hide the rolled-up dot"
        )
        XCTAssertEqual(
            smartGroup.headerStatusDot(surface: .stackedDock),
            .waiting,
            "Stacked sticky dock header must always display the rolled-up dot"
        )
    }

    func testSmartSectionsRollupUsesFullMembersFallbackAndLiveUnreadClear() throws {
        let json = """
        {
          "revision": 7,
          "updated_at": 1764820000.0,
          "groups": [
            {
              "id": "grp_corral",
              "name": "Corral",
              "desc": "Core work",
              "last_active_at": 1764820000.0,
              "session_count": 5,
              "sessions": [
                {"key": "codex:1", "title": "s1", "runtime": "codex", "mtime": 1764820000.0, "attention_kind": "none"},
                {"key": "codex:2", "title": "s2", "runtime": "codex", "mtime": 1764819900.0, "attention_kind": "none"},
                {"key": "codex:3", "title": "s3", "runtime": "codex", "mtime": 1764819800.0, "attention_kind": "working"},
                {"key": "codex:fallback_wait", "title": "s4", "runtime": "codex", "mtime": 1764819700.0, "attention_kind": "waiting"},
                {"key": "codex:deleted_red", "title": "s5", "runtime": "codex", "mtime": 1764819600.0, "attention_kind": "unread"}
              ]
            }
          ],
          "fallback_recent": [],
          "pinned_active": [],
          "staging_new": []
        }
        """
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data(json.utf8))
        let liveWithRed: [SessionSummary] = [
            SessionSummary(key: "codex:1", runtime: "codex", title: "s1", mtime: 1764820000, attention: .unread, marker: "unread"),
            SessionSummary(key: "codex:2", runtime: "codex", title: "s2", mtime: 1764819900, attention: .none, marker: ""),
            SessionSummary(key: "codex:3", runtime: "codex", title: "s3", mtime: 1764819800, attention: .working, marker: "working"),
        ]
        let withRedSections = DesktopSidebarProjection.smartSections(
            snapshot: snapshot,
            sessions: liveWithRed,
            layout: .empty,
            isDeleted: { $0 == "codex:deleted_red" }
        )
        let grpWithRed = try XCTUnwrap(withRedSections.first)
        XCTAssertEqual(grpWithRed.items.count, 4)
        XCTAssertEqual(grpWithRed.headerStatusDot(surface: .inline(isExpanded: false)), .unread)
        XCTAssertNil(grpWithRed.headerStatusDot(surface: .inline(isExpanded: true)))
        XCTAssertEqual(grpWithRed.headerStatusDot(surface: .stackedDock), .unread)

        // After local unread clear on codex:1, rollup immediately drops from red to yellow (from fallback_wait at index 3).
        let liveAfterClear: [SessionSummary] = [
            SessionSummary(key: "codex:1", runtime: "codex", title: "s1", mtime: 1764820000, attention: .none, marker: ""),
            SessionSummary(key: "codex:2", runtime: "codex", title: "s2", mtime: 1764819900, attention: .none, marker: ""),
            SessionSummary(key: "codex:3", runtime: "codex", title: "s3", mtime: 1764819800, attention: .working, marker: "working"),
        ]
        let afterClearSections = DesktopSidebarProjection.smartSections(
            snapshot: snapshot,
            sessions: liveAfterClear,
            layout: .empty,
            isDeleted: { $0 == "codex:deleted_red" }
        )
        let grpAfterClear = try XCTUnwrap(afterClearSections.first)
        XCTAssertEqual(grpAfterClear.headerStatusDot(surface: .inline(isExpanded: false)), .waiting)
        XCTAssertEqual(grpAfterClear.headerStatusDot(surface: .stackedDock), .waiting)
    }

    func testSmartSectionsDeduplicateRowKeysAndMergeDuplicateSectionIDs() throws {
        let json = """
        {
          "revision": 9,
          "updated_at": 1764820000.0,
          "sections": [
            {
              "id": "grp_corral",
              "kind": "topic",
              "name": "Corral",
              "desc": "Core work",
              "sessions": [
                {"key": "antigravity:provisional", "title": "Row 1", "runtime": "antigravity", "mtime": 1764820000.0},
                {"key": "antigravity:canonical", "title": "Row 1 dup", "runtime": "antigravity", "mtime": 1764819990.0}
              ]
            },
            {
              "id": "grp_corral",
              "kind": "topic",
              "name": "Corral",
              "desc": "Duplicate topic payload",
              "sessions": [
                {"key": "antigravity:second", "title": "Row 2", "runtime": "antigravity", "mtime": 1764819900.0}
              ]
            },
            {
              "id": "__other__",
              "kind": "other",
              "name": "Other",
              "desc": "",
              "sessions": [
                {"key": "antigravity:canonical", "title": "Cross-section dup", "runtime": "antigravity", "mtime": 1764819800.0},
                {"key": "antigravity:third", "title": "Row 3", "runtime": "antigravity", "mtime": 1764819700.0}
              ]
            }
          ]
        }
        """
        let snapshot = try JSONDecoder().decode(SmartListSnapshot.self, from: Data(json.utf8))
        let live: [SessionSummary] = [
            SessionSummary(key: "antigravity:canonical", runtime: "antigravity", title: "Row 1 live", mtime: 1764820000),
            SessionSummary(key: "antigravity:second", runtime: "antigravity", title: "Row 2 live", mtime: 1764819900),
            SessionSummary(key: "antigravity:third", runtime: "antigravity", title: "Row 3 live", mtime: 1764819700),
        ]
        let sections = DesktopSidebarProjection.smartSections(
            snapshot: snapshot,
            sessions: live,
            layout: .empty,
            resolveKey: { $0 == "antigravity:provisional" ? "antigravity:canonical" : $0 }
        )
        XCTAssertEqual(sections.map(\.id), ["smart-group-grp_corral", "smart-fallback"])
        XCTAssertEqual(sections[0].items.map(\.session.key), ["antigravity:canonical", "antigravity:second"])
        XCTAssertEqual(sections[1].items.map(\.session.key), ["antigravity:third"])

        // Cold-start fallback with duplicate session keys must also emit each row identity once.
        let coldStart = DesktopSidebarProjection.smartSections(
            snapshot: nil,
            sessions: [live[0], live[0], live[1]],
            layout: .empty
        )
        XCTAssertEqual(coldStart.count, 1)
        XCTAssertEqual(coldStart[0].items.map(\.session.key), ["antigravity:canonical", "antigravity:second"])
    }
}

