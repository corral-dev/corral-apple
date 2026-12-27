import Foundation
import XCTest
@testable import Corral

@MainActor
final class SessionPresentationTests: XCTestCase {
    func testTitleIconKeepsCompleteEmojiGraphemes() {
        for icon in ["🔍", "⚙️", "👩🏽‍💻", "🇨🇳", "1️⃣", "❤️"] {
            XCTAssertEqual(SessionPresentation.titleIcon(in: "Project \(icon) investigation 🛠️"), icon)
        }
    }

    func testTitleIconDoesNotInventIdentityFromTextOrDigits() {
        for title in ["", "  ", "Fix Corral 123", "#1 * task", "普通会话", "e\u{301}"] {
            XCTAssertNil(SessionPresentation.titleIcon(in: title))
        }
    }

    func testTitleIconReflectsRenameAndRemoval() {
        XCTAssertEqual(SessionPresentation.titleIcon(in: "🔍 Inspect"), "🔍")
        XCTAssertEqual(SessionPresentation.titleIcon(in: "🛠️ Repair"), "🛠️")
        XCTAssertNil(SessionPresentation.titleIcon(in: "Repair"))
    }

    func testRelativeTimeJustNowWithinThreeMinutes() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let label = SessionPresentation.relativeTimeLabel(
            mtime: now.timeIntervalSince1970 - 120,
            now: now
        )
        XCTAssertEqual(label, String(localized: "sessions.time.just_now"))
    }

    func testRelativeTimeMinutesAndHours() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let minutes = SessionPresentation.relativeTimeLabel(
            mtime: now.timeIntervalSince1970 - (12 * 60),
            now: now
        )
        XCTAssertEqual(minutes, String(localized: "sessions.time.minutes_ago \(12)"))

        let hours = SessionPresentation.relativeTimeLabel(
            mtime: now.timeIntervalSince1970 - (5 * 3600),
            now: now
        )
        XCTAssertEqual(hours, String(localized: "sessions.time.hours_ago \(5)"))
    }

    func testRelativeTimeFallsBackToAbsoluteAfterOneDay() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mtime = now.timeIntervalSince1970 - (2 * 86_400)
        let label = SessionPresentation.relativeTimeLabel(mtime: mtime, now: now)
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "MM-dd HH:mm"
        XCTAssertEqual(label, formatter.string(from: Date(timeIntervalSince1970: mtime)))
    }

    func testFutureClockSkewCountsAsJustNow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let label = SessionPresentation.relativeTimeLabel(
            mtime: now.timeIntervalSince1970 + 30,
            now: now
        )
        XCTAssertEqual(label, String(localized: "sessions.time.just_now"))
    }

    func testProjectNamePrefersLastSegment() {
        XCTAssertEqual(SessionPresentation.projectName(cwd: "~/Codes/Corral"), "Corral")
        XCTAssertEqual(SessionPresentation.projectName(cwd: "/tmp/p"), "p")
    }

    func testProjectNameKeepsParentForAmbiguousLeaf() {
        XCTAssertEqual(
            SessionPresentation.projectName(cwd: "~/Codes/Corral/ios"),
            "Corral / ios"
        )
        XCTAssertEqual(
            SessionPresentation.projectName(cwd: "~/Codes/Corral/cli"),
            "Corral / cli"
        )
    }

    func testProjectNameHomeAndEmpty() {
        XCTAssertEqual(SessionPresentation.projectName(cwd: "~"), "~")
        XCTAssertEqual(SessionPresentation.projectName(cwd: ""), "")
    }

    func testDisambiguationExpandsOnlyDuplicates() {
        let labels = SessionPresentation.disambiguationSuffixes(pathsByKey: [
            "a": "~/Codes/Corral/ios",
            "b": "~/Codes/Other/ios",
            "c": "~/Codes/Corral",
        ])
        XCTAssertEqual(labels["a"], "Corral / ios")
        XCTAssertEqual(labels["b"], "Other / ios")
        XCTAssertEqual(labels["c"], "Corral")
    }

    func testStatusMarkerFollowsHostMarkerNotLiveness() throws {
        let idleLive = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:a", "live": true, "hosted": true, "attention": "none", "marker": "",
        ])
        XCTAssertNil(SessionPresentation.statusMarker(for: idleLive), "a live but idle process gets no dot")
        let recent = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:b", "live": true, "attention": "none", "marker": "recent",
        ])
        XCTAssertNil(SessionPresentation.statusMarker(for: recent), "legacy recent marker must never render a green dot")
        XCTAssertNil(SessionPresentation.activityMarker(for: recent), "legacy recent marker must never render a green activity dot")
        let working = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:c", "attention": "working", "marker": "working",
        ])
        XCTAssertEqual(SessionPresentation.statusMarker(for: working), .working)
        XCTAssertEqual(SessionPresentation.activityMarker(for: working), .working)
    }

    func testStatusMarkerFallsBackToAttentionForOlderHosts() throws {
        let old = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:d", "live": true, "attention": "none",
        ])
        XCTAssertNil(old.marker)
        XCTAssertNil(SessionPresentation.statusMarker(for: old))
        let waiting = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:e", "attention": "waiting",
        ])
        XCTAssertEqual(SessionPresentation.statusMarker(for: waiting), .waiting)
    }

    func testUnreadIsIndependentOverlayOverActivity() {
        // Red over green behind it: both stay visible, activity preserved.
        let dual = SessionSummary(key: "codex:d", attention: .working, marker: "unread")
        XCTAssertTrue(SessionPresentation.hasUnread(for: dual))
        XCTAssertEqual(SessionPresentation.activityMarker(for: dual), .working)
        // Pure red: no activity (red alone is not active).
        let red = SessionSummary(key: "codex:r", attention: .unread, marker: "unread")
        XCTAssertTrue(SessionPresentation.hasUnread(for: red))
        XCTAssertNil(SessionPresentation.activityMarker(for: red))
        // Locally cleared red (marker "") keeps the green behind it.
        let cleared = SessionSummary(key: "codex:c", attention: .working, marker: "")
        XCTAssertFalse(SessionPresentation.hasUnread(for: cleared))
        XCTAssertEqual(SessionPresentation.activityMarker(for: cleared), .working)
        // Yellow behind red, and pure yellow.
        let waitDual = SessionSummary(key: "codex:w", attention: .waiting, marker: "unread")
        XCTAssertTrue(SessionPresentation.hasUnread(for: waitDual))
        XCTAssertEqual(SessionPresentation.activityMarker(for: waitDual), .waiting)
        let wait = SessionSummary(key: "codex:y", attention: .waiting, marker: "waiting")
        XCTAssertFalse(SessionPresentation.hasUnread(for: wait))
        XCTAssertEqual(SessionPresentation.activityMarker(for: wait), .waiting)
    }

    func testPreviewFollowsLatestSpeakerAndPreservesFallback() throws {
        let userNewer = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "antigravity:a",
            "last_user": "最新的用户追问",
            "last_agent": "更早的助手回复",
            "last_msg_role": "user",
        ])
        XCTAssertEqual(SessionPresentation.preview(for: userNewer), "最新的用户追问")

        let agentNewer = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "antigravity:b",
            "last_user": "用户问题",
            "last_agent": "最新的助手回复",
            "last_msg_role": "assistant",
        ])
        XCTAssertEqual(SessionPresentation.preview(for: agentNewer), "最新的助手回复")

        let userRoleWithEmptyUser = SessionSummary(
            key: "antigravity:c", lastUser: "", lastAgent: "回退助手", lastMessageRole: "user"
        )
        XCTAssertEqual(SessionPresentation.preview(for: userRoleWithEmptyUser), "回退助手")

        let agentRoleWithEmptyAgent = SessionSummary(
            key: "antigravity:d", lastUser: "回退用户", lastAgent: "", lastMessageRole: "assistant"
        )
        XCTAssertEqual(SessionPresentation.preview(for: agentRoleWithEmptyAgent), "回退用户")

        let legacyHost = try RemoteJSONDecoder.decode(SessionSummary.self, from: [
            "key": "claude:e",
            "last_user": "旧宿主用户",
            "last_agent": "旧宿主助手",
        ])
        XCTAssertNil(legacyHost.lastMessageRole)
        XCTAssertEqual(SessionPresentation.preview(for: legacyHost), "旧宿主助手")

        let migrated = userNewer.replacingKey("antigravity:a-canonical")
        XCTAssertEqual(migrated.lastMessageRole, "user")

        let store = SessionListStore()
        let unreadUser = SessionSummary(
            key: "pi:u", attention: .unread, lastUser: "新提问", lastAgent: "旧回答",
            lastMessageRole: "user", marker: "unread"
        )
        store.updateSessions([unreadUser])
        store.markReadLocally(key: "pi:u")
        XCTAssertEqual(store.session(for: "pi:u")?.lastMessageRole, "user")
        XCTAssertEqual(SessionPresentation.preview(for: store.session(for: "pi:u")!), "新提问")
    }

    func testSmartGroupStatusDotDetection() {
        let plain1 = SessionSummary(key: "codex:1", attention: .none, marker: "")
        let unreadDot = SessionSummary(key: "codex:4", attention: .unread, marker: "unread")
        let workingDot = SessionSummary(key: "codex:6", attention: .working, marker: "working")
        let waitingDot = SessionSummary(key: "codex:7", attention: .waiting, marker: "waiting")
        let recentDot = SessionSummary(key: "codex:8", attention: .none, marker: "recent")

        XCTAssertFalse(SessionPresentation.hasStatusDot(for: plain1))
        XCTAssertTrue(SessionPresentation.hasStatusDot(for: unreadDot))
        XCTAssertTrue(SessionPresentation.hasStatusDot(for: workingDot))
        XCTAssertTrue(SessionPresentation.hasStatusDot(for: waitingDot))
        XCTAssertFalse(SessionPresentation.hasStatusDot(for: recentDot))
    }

    func testDominantStatusMarkerPrecedenceAndNormalization() {
        let plain = SessionSummary(key: "codex:1", attention: .none, marker: "")
        let recent = SessionSummary(key: "codex:2", attention: .none, marker: "recent")
        let working = SessionSummary(key: "codex:3", attention: .working, marker: "working")
        let waiting = SessionSummary(key: "codex:4", attention: .waiting, marker: "waiting")
        let unread = SessionSummary(key: "codex:5", attention: .unread, marker: "unread")
        let workingWithUnread = SessionSummary(key: "codex:6", attention: .working, marker: "unread")
        let fallbackWaiting = SessionSummary(key: "codex:7", attention: .waiting, marker: nil)

        XCTAssertNil(SessionPresentation.dominantStatusMarker(in: []))
        XCTAssertNil(SessionPresentation.dominantStatusMarker(in: [plain]))
        XCTAssertNil(SessionPresentation.dominantStatusMarker(in: [plain, recent]))
        XCTAssertEqual(SessionPresentation.dominantStatusMarker(in: [plain, working]), .working)
        XCTAssertEqual(SessionPresentation.dominantStatusMarker(in: [working, waiting, recent]), .waiting)
        XCTAssertEqual(SessionPresentation.dominantStatusMarker(in: [plain, fallbackWaiting, working]), .waiting)
        XCTAssertEqual(SessionPresentation.dominantStatusMarker(in: [working, waiting, unread]), .unread)
        XCTAssertEqual(SessionPresentation.dominantStatusMarker(in: [waiting, workingWithUnread]), .unread)
    }

    func testDefaultSmartSectionExpandedRule() {
        let plain = SessionSummary(key: "codex:1", attention: .none, marker: "")
        let working = SessionSummary(key: "codex:2", attention: .working, marker: "working")
        let ids = ["g0", "g1", "g2", "g3", "g4", "g5"]

        // All active smart sections default expanded regardless of index or dot state.
        for id in ids {
            XCTAssertTrue(SessionPresentation.defaultSmartSectionExpanded(
                sectionID: id, sessions: [plain], orderedSmartSectionIDs: ids, defaultExpandedCount: 4
            ))
        }
        XCTAssertTrue(SessionPresentation.defaultSmartSectionExpanded(
            sectionID: "g4", sessions: [plain, working], orderedSmartSectionIDs: ids, defaultExpandedCount: 0
        ))
        XCTAssertTrue(SessionPresentation.defaultSmartSectionExpanded(
            sectionID: "only", sessions: [plain], orderedSmartSectionIDs: ["only"], defaultExpandedCount: 0
        ))
    }

    func testSmartListStableOrderPreventsLiveJumpAndInsertsNewGroupsAtTop() {
        let stable = SessionPresentation.SmartListStableOrder()

        func run(_ sections: [DesktopSidebarProjection.Section], host: String = "h1") -> [DesktopSidebarProjection.Section] {
            stable.stabilize(
                hostID: host,
                sections: sections,
                sectionID: \.id,
                isMovableGroup: { s in
                    switch s.kind {
                    case .smartGroup, .smartFallback: true
                    default: false
                    }
                },
                sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
                items: \.items,
                itemKey: \.session.key,
                itemTime: \.session.mtime,
                rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
            )
        }

        // Initial render: g1 (t=200) above g2 (t=100); inside g1: s1 (t=200) above s2 (t=150).
        let initial = run([
            .init(kind: .smartGroup(id: "g1", name: "G1", desc: ""), items: [
                .init(session: SessionSummary(key: "s1", mtime: 200), split: nil),
                .init(session: SessionSummary(key: "s2", mtime: 150), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g2", name: "G2", desc: ""), items: [
                .init(session: SessionSummary(key: "s3", mtime: 100), split: nil),
            ]),
        ])
        XCTAssertEqual(initial.map(\.id), ["smart-group-g1", "smart-group-g2"])
        XCTAssertEqual(initial[0].items.map(\.session.key), ["s1", "s2"])

        // Live mtime tick: g2's s3 jumps to t=500 and g1's s2 jumps to t=400 ->
        // already-visible groups and members MUST NOT reshuffle.
        let afterLiveTick = run([
            .init(kind: .smartGroup(id: "g2", name: "G2", desc: ""), items: [
                .init(session: SessionSummary(key: "s3", mtime: 500), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g1", name: "G1", desc: ""), items: [
                .init(session: SessionSummary(key: "s2", mtime: 400), split: nil),
                .init(session: SessionSummary(key: "s1", mtime: 200), split: nil),
            ]),
        ])
        XCTAssertEqual(afterLiveTick.map(\.id), ["smart-group-g1", "smart-group-g2"])
        XCTAssertEqual(afterLiveTick[0].items.map(\.session.key), ["s1", "s2"])

        // Brand-new group g3 (t=600) inserts at top without reshuffling g1/g2.
        let withNewGroup = run([
            .init(kind: .smartGroup(id: "g3", name: "G3", desc: ""), items: [
                .init(session: SessionSummary(key: "s4", mtime: 600), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g2", name: "G2", desc: ""), items: [
                .init(session: SessionSummary(key: "s3", mtime: 500), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g1", name: "G1", desc: ""), items: [
                .init(session: SessionSummary(key: "s2", mtime: 400), split: nil),
                .init(session: SessionSummary(key: "s1", mtime: 200), split: nil),
            ]),
        ])
        XCTAssertEqual(withNewGroup.map(\.id), ["smart-group-g3", "smart-group-g1", "smart-group-g2"])

        // Resetting restores host snapshot order (and respects persisted host ordering on seed).
        stable.reset()
        let afterReset = run([
            .init(kind: .smartGroup(id: "g3", name: "G3", desc: ""), items: [
                .init(session: SessionSummary(key: "s4", mtime: 600), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g2", name: "G2", desc: ""), items: [
                .init(session: SessionSummary(key: "s3", mtime: 500), split: nil),
            ]),
            .init(kind: .smartGroup(id: "g1", name: "G1", desc: ""), items: [
                .init(session: SessionSummary(key: "s2", mtime: 400), split: nil),
                .init(session: SessionSummary(key: "s1", mtime: 200), split: nil),
            ]),
        ])
        XCTAssertEqual(afterReset.map(\.id), ["smart-group-g3", "smart-group-g2", "smart-group-g1"])
    }

    func testSmartListStableOrderPreservesHostOrderMigratesAliasAndSkipsColdFallbackSeed() {
        let stable = SessionPresentation.SmartListStableOrder()

        // Cold-start fallback before first snapshot arrives must NOT poison rank table.
        let coldFallback: [DesktopSidebarProjection.Section] = [
            .init(kind: .smartFallback, items: [
                .init(session: SessionSummary(key: "s_old", mtime: 50), split: nil),
            ]),
        ]
        _ = stable.stabilize(
            hostID: "h1",
            sections: coldFallback,
            hasSnapshot: false,
            sectionID: \.id,
            isMovableGroup: { _ in true },
            sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
            items: \.items,
            itemKey: \.session.key,
            itemTime: \.session.mtime,
            rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
        )

        // First real snapshot arrives with host-persisted order [g_older_first, g_newer_second]:
        // even though g_newer_second has a higher mtime, host-persisted order MUST win on seed!
        let aliases = ["codex:prov-1": "codex:canon-1"]
        let seeded = stable.stabilize(
            hostID: "h1",
            sections: [
                .init(kind: .smartGroup(id: "g_first", name: "First", desc: ""), items: [
                    .init(session: SessionSummary(key: "codex:prov-1", mtime: 100), split: nil),
                    .init(session: SessionSummary(key: "codex:2", mtime: 300), split: nil),
                ]),
                .init(kind: .smartGroup(id: "g_second", name: "Second", desc: ""), items: [
                    .init(session: SessionSummary(key: "codex:3", mtime: 900), split: nil),
                ]),
            ],
            hasSnapshot: true,
            sectionID: \.id,
            isMovableGroup: { _ in true },
            sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
            items: \.items,
            itemKey: \.session.key,
            itemTime: \.session.mtime,
            rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
        )
        XCTAssertEqual(seeded.map(\.id), ["smart-group-g_first", "smart-group-g_second"])
        XCTAssertEqual(seeded[0].items.map(\.session.key), ["codex:prov-1", "codex:2"])

        // Provisional -> canonical alias migration inherits rank 0 in place even if codex:2 ticked newer.
        let promoted = stable.stabilize(
            hostID: "h1",
            sections: [
                .init(kind: .smartGroup(id: "g_first", name: "First", desc: ""), items: [
                    .init(session: SessionSummary(key: "codex:2", mtime: 999), split: nil),
                    .init(session: SessionSummary(key: "codex:canon-1", mtime: 100), split: nil),
                ]),
            ],
            hasSnapshot: true,
            resolveKey: { aliases[$0] ?? $0 },
            sectionID: \.id,
            isMovableGroup: { _ in true },
            sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
            items: \.items,
            itemKey: \.session.key,
            itemTime: \.session.mtime,
            rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
        )
        XCTAssertEqual(promoted[0].items.map(\.session.key), ["codex:canon-1", "codex:2"])
    }

    func testSmartListStableOrderKeepsUnifiedOtherStableAcrossUpdatesAndMovement() {
        let stable = SessionPresentation.SmartListStableOrder()

        func run(
            _ sections: [DesktopSidebarProjection.Section],
            resolveKey: @escaping (String) -> String = { $0 },
            hasSnapshot: Bool = true
        ) -> [DesktopSidebarProjection.Section] {
            stable.stabilize(
                hostID: "h1",
                sections: sections,
                hasSnapshot: hasSnapshot,
                resolveKey: resolveKey,
                sectionID: \.id,
                isMovableGroup: { s in
                    switch s.kind {
                    case .smartGroup, .smartFallback: true
                    default: false
                    }
                },
                sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
                items: \.items,
                itemKey: \.session.key,
                itemTime: \.session.mtime,
                rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
            )
        }
        func other(_ items: [(String, Double)]) -> DesktopSidebarProjection.Section {
            .init(kind: .smartFallback, items: items.map {
                .init(session: SessionSummary(key: $0.0, mtime: $0.1), split: nil)
            })
        }
        func group(_ id: String, _ items: [(String, Double)]) -> DesktopSidebarProjection.Section {
            .init(kind: .smartGroup(id: id, name: id, desc: ""), items: items.map {
                .init(session: SessionSummary(key: $0.0, mtime: $0.1), split: nil)
            })
        }
        func keys(_ sections: [DesktopSidebarProjection.Section]) -> [String] {
            sections.first?.items.map(\.session.key) ?? []
        }

        // Initial unified Other order seeds member and section ranks.
        XCTAssertEqual(keys(run([other([("A", 300), ("B", 200), ("C", 100)])])), ["A", "B", "C"])
        // Background mtime rotations preserve visible Other row order.
        XCTAssertEqual(keys(run([other([("C", 600), ("A", 500), ("B", 400)])])), ["A", "B", "C"])
        XCTAssertEqual(keys(run([other([("B", 900), ("C", 800), ("A", 50)])])), ["A", "B", "C"])
        // Provisional -> canonical alias migration keeps the Other slot.
        let aliases = ["A": "A_canon"]
        XCTAssertEqual(keys(run([other([("A_canon", 2), ("B", 900), ("C", 800)])], resolveKey: { aliases[$0] ?? $0 })), ["A_canon", "B", "C"])
        // Existing section positions stay stable when a background update changes recency.
        let sectionOrder = SessionPresentation.SmartListStableOrder()
        _ = sectionOrder.stabilize(
            hostID: "h2",
            sections: [group("g1", [("g", 300)]), other([("o", 200)])],
            hasSnapshot: true,
            sectionID: \.id,
            isMovableGroup: { _ in true },
            sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
            items: \.items,
            itemKey: \.session.key,
            itemTime: \.session.mtime,
            rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
        )
        let reordered = sectionOrder.stabilize(
            hostID: "h2",
            sections: [other([("o", 900)]), group("g1", [("g", 50)])],
            hasSnapshot: true,
            sectionID: \.id,
            isMovableGroup: { _ in true },
            sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
            items: \.items,
            itemKey: \.session.key,
            itemTime: \.session.mtime,
            rebuildSection: { s, items in DesktopSidebarProjection.Section(kind: s.kind, items: items) }
        )
        XCTAssertEqual(reordered.map(\.id), ["smart-group-g1", "smart-fallback"])
        // A row promoted from Other into a topic keeps its member rank there.
        let promoted = run([
            other([("B", 900), ("C", 800)]),
            group("g1", [("gOld", 500), ("A", 100)]),
        ])
        XCTAssertEqual(promoted.map(\.id), ["smart-group-g1", "smart-fallback"])
        XCTAssertEqual(Set(promoted[0].items.map(\.session.key)), ["A", "gOld"])
        XCTAssertEqual(promoted[1].items.map(\.session.key), ["B", "C"])
    }

    func testSmartListRevealTrackerAutoExpandsFoldedDestination() {
        let tracker = SessionPresentation.SmartListRevealTracker()
        var moved: [(String, String)] = []
        tracker.record(
            activeKeys: ["k1", "k2"],
            membership: [(id: "smart-fallback", keys: ["k1", "k2"])],
            onMoved: { moved.append(($0, $1)) }
        )
        XCTAssertTrue(moved.isEmpty, "Seeding the first snapshot must not look like a row movement")

        tracker.record(
            activeKeys: ["k1"],
            membership: [(id: "smart-group-g1", keys: ["k1", "other"]), (id: "smart-fallback", keys: ["k2"])],
            onMoved: { key, sectionID in
                moved.append((key, sectionID))
                if sectionID == "smart-group-g1" {
                    tracker.markAutoExpanded(sectionID: sectionID)
                }
            }
        )
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(moved[0].0, "k1")
        XCTAssertEqual(moved[0].1, "smart-group-g1")
        XCTAssertTrue(tracker.isAutoExpanded("smart-group-g1"))

        // Re-rendering the same membership does not replay movement.
        tracker.record(
            activeKeys: ["k1"],
            membership: [(id: "smart-group-g1", keys: ["k1", "other"]), (id: "smart-fallback", keys: ["k2"])],
            onMoved: { moved.append(($0, $1)) }
        )
        XCTAssertEqual(moved.count, 1)

        tracker.clearAutoExpansion(for: "smart-group-g1")
        XCTAssertFalse(tracker.isAutoExpanded("smart-group-g1"))
    }

    func testVisibleReadPolicyCoversIPadIPhoneAndMacVisibilityMatrix() {
        // iPad regular split: visible whenever selected, active, and uncovered.
        XCTAssertTrue(SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: true,
            isRegularWidth: true,
            isCompactDetailColumn: false,
            isSceneActive: true,
            isCoveredByModal: false
        ))
        // iPad backgrounded or covered by Coco / Settings / Quotas: not visible.
        XCTAssertFalse(SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: true,
            isRegularWidth: true,
            isCompactDetailColumn: false,
            isSceneActive: false,
            isCoveredByModal: false
        ))
        XCTAssertFalse(SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: true,
            isRegularWidth: true,
            isCompactDetailColumn: false,
            isSceneActive: true,
            isCoveredByModal: true
        ))
        // iPhone compact width: only visible when detail column is active.
        XCTAssertFalse(SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: true,
            isRegularWidth: false,
            isCompactDetailColumn: false,
            isSceneActive: true,
            isCoveredByModal: false
        ))
        XCTAssertTrue(SessionPresentation.VisibleReadPolicy.isMobileDetailVisible(
            hasSelection: true,
            isRegularWidth: false,
            isCompactDetailColumn: true,
            isSceneActive: true,
            isCoveredByModal: false
        ))
        // macOS: visible only when pane is presented (not warm-cached/hidden) and window is key.
        XCTAssertTrue(SessionPresentation.VisibleReadPolicy.isMacPaneVisible(
            isPanePresented: true,
            isWindowKey: true
        ))
        XCTAssertFalse(SessionPresentation.VisibleReadPolicy.isMacPaneVisible(
            isPanePresented: true,
            isWindowKey: false
        ))
        XCTAssertFalse(SessionPresentation.VisibleReadPolicy.isMacPaneVisible(
            isPanePresented: false,
            isWindowKey: true
        ))
    }
}
