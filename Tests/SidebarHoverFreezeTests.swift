import XCTest
@testable import Corral

@MainActor
final class SidebarHoverFreezeTests: XCTestCase {
    private var now: Date { Date(timeIntervalSince1970: 1_791_097_200) }

    private func session(
        _ key: String,
        title: String? = nil,
        live: Bool = false,
        needsAttention: Bool = false,
        hoursAgo: Double = 1
    ) -> SessionSummary {
        SessionSummary(
            key: key,
            runtime: "claude",
            title: title ?? key,
            cwd: "/p",
            mtime: now.timeIntervalSince1970 - hoursAgo * 3600,
            live: live,
            needsAttention: needsAttention
        )
    }

    private func item(_ session: SessionSummary, split: DesktopGroup? = nil) -> DesktopSidebarProjection.Item {
        DesktopSidebarProjection.Item(session: session, split: split)
    }

    private func section(
        _ kind: DesktopSidebarProjection.Section.Kind,
        _ items: [DesktopSidebarProjection.Item]
    ) -> DesktopSidebarProjection.Section {
        DesktopSidebarProjection.Section(kind: kind, items: items)
    }

    func testHoverFreezesReorderingInsertionsRemovalsAndSectionMoves() {
        let buffer = SidebarHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)
        let c = session("c", title: "Gamma", hoursAgo: 3)

        let initial = [
            section(.pinned, [item(a)]),
            section(.bucket(.today), [item(b), item(c)]),
        ]
        let initialMap = ["a": a, "b": b, "c": c]

        let anchored = buffer.resolve(
            liveSections: initial,
            liveSessionsByKey: initialMap,
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertTrue(buffer.isFrozen)
        XCTAssertFalse(buffer.hasDeferredStructuralUpdate)
        XCTAssertEqual(anchored.map(\.id), ["pinned", "today"])
        XCTAssertEqual(anchored.flatMap(\.items).map { $0.session.key }, ["a", "b", "c"])
        let genBeforeMut = buffer.structureGeneration

        // Background update: reorders c before b, moves a out of pinned, removes b, inserts d
        let d = session("d", title: "Delta", hoursAgo: 0.1)
        let mutated = [
            section(.bucket(.today), [item(d), item(c), item(a)]),
        ]
        let mutatedMap = ["a": a, "c": c, "d": d]

        let whileHovered = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: mutatedMap,
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertTrue(buffer.hasDeferredStructuralUpdate)
        XCTAssertEqual(buffer.structureGeneration, genBeforeMut)
        XCTAssertEqual(whileHovered.map(\.id), ["pinned", "today"])
        XCTAssertEqual(whileHovered[0].items.map { $0.session.key }, ["a"])
        XCTAssertEqual(whileHovered[1].items.map { $0.session.key }, ["b", "c"])

        // Pointer exits: deferred structural changes flush immediately and bump structureGeneration
        let afterExit = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: mutatedMap,
            resolveKey: { $0 },
            isHovered: false,
            rebaseGeneration: 0
        )
        XCTAssertFalse(buffer.isFrozen)
        XCTAssertFalse(buffer.hasDeferredStructuralUpdate)
        XCTAssertNotEqual(buffer.structureGeneration, genBeforeMut)
        XCTAssertEqual(afterExit.map(\.id), ["today"])
        XCTAssertEqual(afterExit[0].items.map { $0.session.key }, ["d", "c", "a"])
    }

    func testInPlaceContentAndAliasUpdatesStayLiveWhileFrozen() {
        let buffer = SidebarHoverFreezeBuffer()
        let pending = session("pending:1", title: "Starting…", live: true, hoursAgo: 0.2)
        let b = session("b", title: "Old Title", live: false, needsAttention: false, hoursAgo: 1)

        let initial = [section(.bucket(.today), [item(pending), item(b)])]
        _ = buffer.resolve(
            liveSections: initial,
            liveSessionsByKey: ["pending:1": pending, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )

        let canonical = session("claude:real", title: "Ready Session", live: true, hoursAgo: 0.1)
        let bUpdated = session("b", title: "New Title", live: true, needsAttention: true, hoursAgo: 0.05)
        let splitGroup = DesktopGroup(id: "g1", name: "Split", members: ["b", "claude:real"])
        let liveMutated = [section(.bucket(.today), [item(bUpdated, split: splitGroup), item(canonical, split: splitGroup)])]

        let whileHovered = buffer.resolve(
            liveSections: liveMutated,
            liveSessionsByKey: ["claude:real": canonical, "b": bUpdated],
            resolveKey: { $0 == "pending:1" ? "claude:real" : $0 },
            isHovered: true,
            rebaseGeneration: 0
        )

        XCTAssertEqual(whileHovered[0].items.map { $0.session.key }, ["claude:real", "b"])
        XCTAssertEqual(whileHovered[0].items[0].session.title, "Ready Session")
        XCTAssertEqual(whileHovered[0].items[0].split?.id, "g1")
        XCTAssertEqual(whileHovered[0].items[1].session.title, "New Title")
        XCTAssertTrue(whileHovered[0].items[1].session.live)
        XCTAssertEqual(whileHovered[0].items[1].session.needsAttention, true)
        XCTAssertEqual(whileHovered[0].items[1].split?.id, "g1")
    }

    func testExplicitUserActionRebasesImmediatelyWhileStillHovered() {
        let buffer = SidebarHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)
        let initial = [section(.bucket(.today), [item(a), item(b)])]

        _ = buffer.resolve(
            liveSections: initial,
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 1
        )

        // User toggles a filter -> rebaseGeneration increments to 2 while pointer stays hovered
        let filtered = [section(.bucket(.today), [item(b)])]
        let rebased = buffer.resolve(
            liveSections: filtered,
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 2
        )
        XCTAssertTrue(buffer.isFrozen)
        XCTAssertEqual(rebased[0].items.map { $0.session.key }, ["b"])

        // Subsequent background insertion stays frozen at the new rebased snapshot
        let c = session("c", title: "Gamma", hoursAgo: 0.1)
        let afterBg = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(c), item(b)])],
            liveSessionsByKey: ["b": b, "c": c],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 2
        )
        XCTAssertEqual(afterBg[0].items.map { $0.session.key }, ["b"])
    }

    func testEmptyBaselineIsNeverFrozenWhenRealSessionsArrive() {
        let buffer = SidebarHoverFreezeBuffer()
        // Pointer hovers over loading/empty list first
        let empty = buffer.resolve(
            liveSections: [],
            liveSessionsByKey: [:],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(buffer.isFrozen, "empty list must never lock a frozen baseline")

        // First real snapshot arrives while pointer is still hovering -> renders immediately and locks
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)
        let populated = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(a), item(b)])],
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertTrue(buffer.isFrozen)
        XCTAssertEqual(populated[0].items.map { $0.session.key }, ["a", "b"])

        // Subsequent background reorder stays frozen
        let reordered = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(b), item(a)])],
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(reordered[0].items.map { $0.session.key }, ["a", "b"])
    }

    func testSynchronousAnchorOnHoverEnterProtectsBeforeNextRender() {
        let buffer = SidebarHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)

        // Initial unhovered render populates lastRenderedSections
        _ = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(a), item(b)])],
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: false,
            rebaseGeneration: 0
        )
        XCTAssertFalse(buffer.isFrozen)

        // Pointer enters -> anchors synchronously without needing a SwiftUI render pass
        buffer.anchorCurrentSnapshot()
        XCTAssertTrue(buffer.isFrozen)

        // Background reorder arrives before any hovered render ran -> still returns [a, b]
        let c = session("c", title: "Gamma", hoursAgo: 0.1)
        let duringHover = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(c), item(b), item(a)])],
            liveSessionsByKey: ["a": a, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(duringHover[0].items.map { $0.session.key }, ["a", "b"])
        XCTAssertTrue(buffer.hasDeferredStructuralUpdate)
    }

    func testConfirmedDeletedRowsAreRemovedWhileFrozenAndEmptySectionsDrop() {
        let buffer = SidebarHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)
        let c = session("c", title: "Gamma", hoursAgo: 3)

        _ = buffer.resolve(
            liveSections: [
                section(.pinned, [item(a)]),
                section(.bucket(.today), [item(b), item(c)]),
            ],
            liveSessionsByKey: ["a": a, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )

        // User deletes 'a' (only item in pinned) and 'b' while still hovering; background tries to insert 'd'
        let d = session("d", title: "Delta", hoursAgo: 0.1)
        let deleted: Set<String> = ["a", "b"]
        let resolved = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(d), item(c)])],
            liveSessionsByKey: ["c": c, "d": d],
            resolveKey: { $0 },
            isDeleted: { deleted.contains($0) },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(resolved.map(\.id), ["today"], "emptied pinned section must drop")
        XCTAssertEqual(resolved[0].items.map { $0.session.key }, ["c"], "deleted rows disappear while new background insert stays deferred")
    }

    func testAliasPromotionDeduplicatesAlreadyPresentCanonicalKey() {
        let buffer = SidebarHoverFreezeBuffer()
        let pending = session("pending:1", title: "Pending", hoursAgo: 0.5)
        let canonical = session("claude:real", title: "Real", hoursAgo: 1)

        _ = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(pending), item(canonical)])],
            liveSessionsByKey: ["pending:1": pending, "claude:real": canonical],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )

        let resolved = buffer.resolve(
            liveSections: [section(.bucket(.today), [item(canonical)])],
            liveSessionsByKey: ["claude:real": canonical],
            resolveKey: { $0 == "pending:1" ? "claude:real" : $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(resolved[0].items.map { $0.session.key }, ["claude:real"], "must never emit duplicate ForEach IDs")
    }

    func testMobileSessionListStoreHoverFreezeSupportsSmartAndDateSections() {
        let buffer = SessionListStoreHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 1)
        let b = session("b", title: "Beta", hoursAgo: 2)
        let c = session("c", title: "Gamma", hoursAgo: 0.1)

        let initial: [SessionListStore.Section] = [
            .smartPinnedActive([a]),
            .smartGroup(id: "g1", name: "Backend", desc: "API", sessions: [b]),
        ]
        _ = buffer.resolve(
            liveSections: initial,
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: false,
            rebaseGeneration: 0
        )
        buffer.anchorCurrentSnapshot()

        let aUpdated = session("a", title: "Alpha Renamed", live: true, hoursAgo: 0.2)
        let mutated: [SessionListStore.Section] = [
            .smartGroup(id: "g2", name: "Frontend", desc: "UI", sessions: [c, b, aUpdated]),
        ]
        let whileHovered = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: ["a": aUpdated, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(whileHovered.map(\.id), ["smart-pinned-active", "smart-group-g1"])
        XCTAssertEqual(whileHovered[0].sessions.map(\.title), ["Alpha Renamed"])
        XCTAssertEqual(whileHovered[1].sessions.map(\.key), ["b"])
        XCTAssertTrue(buffer.hasDeferredStructuralUpdate)

        let afterExit = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: ["a": aUpdated, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: false,
            rebaseGeneration: 0
        )
        XCTAssertEqual(afterExit.map(\.id), ["smart-group-g2"])
        XCTAssertEqual(afterExit[0].sessions.map(\.key), ["c", "b", "a"])
    }

    func testMobileSessionListStoreHoverFreezeSupportsDateWeekdaySections() {
        let buffer = SessionListStoreHoverFreezeBuffer()
        let a = session("a", title: "Alpha", hoursAgo: 50)
        let b = session("b", title: "Beta", hoursAgo: 1)
        let c = session("c", title: "Gamma", hoursAgo: 0.1)

        let initial: [SessionListStore.Section] = [
            .weekday(6, [a]),
            .today([b]),
        ]
        _ = buffer.resolve(
            liveSections: initial,
            liveSessionsByKey: ["a": a, "b": b],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )

        let aUpdated = session("a", title: "Alpha Renamed", hoursAgo: 50)
        let mutated: [SessionListStore.Section] = [
            .today([c, b]),
        ]
        let whileHovered = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: ["a": aUpdated, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: true,
            rebaseGeneration: 0
        )
        XCTAssertEqual(whileHovered.map(\.id), ["weekday-6", "today"])
        XCTAssertEqual(whileHovered[0].sessions.map(\.title), ["Alpha Renamed"])
        XCTAssertEqual(whileHovered[1].sessions.map(\.key), ["b"])
        XCTAssertTrue(buffer.hasDeferredStructuralUpdate)

        let afterExit = buffer.resolve(
            liveSections: mutated,
            liveSessionsByKey: ["a": aUpdated, "b": b, "c": c],
            resolveKey: { $0 },
            isHovered: false,
            rebaseGeneration: 0
        )
        XCTAssertEqual(afterExit.map(\.id), ["today"])
        XCTAssertEqual(afterExit[0].sessions.map(\.key), ["c", "b"])
    }
}
