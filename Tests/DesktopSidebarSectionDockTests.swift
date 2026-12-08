import XCTest
@testable import Corral

final class DesktopSidebarSectionDockTests: XCTestCase {
    private func sampleExpandedSections() -> [DesktopSidebarSectionDock.SectionMetrics] {
        [
            .init(id: "pinned", isPinned: true, isToday: false, minY: 0, maxY: 24),
            .init(id: "today", isPinned: false, isToday: true, minY: 204, maxY: 228),
            .init(id: "yesterday", isPinned: false, isToday: false, minY: 620, maxY: 644),
            .init(id: "weekday-5", isPinned: false, isToday: false, minY: 960, maxY: 984),
            .init(id: "weekday-4", isPinned: false, isToday: false, minY: 1220, maxY: 1244),
            .init(id: "older", isPinned: false, isToday: false, minY: 1500, maxY: 1524),
        ]
    }

    private func sampleCollapsedPinnedSections() -> [DesktopSidebarSectionDock.SectionMetrics] {
        [
            .init(id: "pinned", isPinned: true, isToday: false, minY: 0, maxY: 24),
            .init(id: "today", isPinned: false, isToday: true, minY: 24, maxY: 48),
            .init(id: "yesterday", isPinned: false, isToday: false, minY: 648, maxY: 672),
            .init(id: "weekday-5", isPinned: false, isToday: false, minY: 672, maxY: 696),
            .init(id: "older", isPinned: false, isToday: false, minY: 696, maxY: 720),
        ]
    }

    func testAtTopOnlyOffscreenBottomSectionsDock() {
        let p = DesktopSidebarSectionDock.compute(
            sections: sampleExpandedSections(),
            visibleMinY: 0,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(p.topIDs, [])
        XCTAssertEqual(p.bottomIDs, ["yesterday", "weekday-5", "weekday-4"])
    }

    func testCollapsedPinnedHandsOffCleanlyAtEveryScrollPixelWithoutDuplication() {
        let sections = sampleCollapsedPinnedSections()
        // At rest (scrollY = 0): inline Pinned (0..24) and Today (24..48) sit in-place; top dock empty.
        let atZero = DesktopSidebarSectionDock.compute(
            sections: sections,
            visibleMinY: 0,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(atZero.topIDs, [])
        XCTAssertEqual(atZero.bottomIDs, ["yesterday", "weekday-5", "older"])

        // As soon as scroll moves down by 1pt, BOTH collapsed Pinned (slot 0: 0..24)
        // and adjacent Today (slot 1: 24..48) dock seamlessly over their inline headers.
        let atOne = DesktopSidebarSectionDock.compute(
            sections: sections,
            visibleMinY: 1,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(atOne.topIDs, ["pinned", "today"])
        XCTAssertEqual(atOne.bottomIDs, ["yesterday", "weekday-5", "older"])

        // Monotonicity sweep across every 1pt increment: topIDs never flickers or shrinks when scrolling down.
        var prevTopCount = 0
        for y in stride(from: 0.0, through: 300.0, by: 1.0) {
            let p = DesktopSidebarSectionDock.compute(
                sections: sections,
                visibleMinY: y,
                viewportHeight: 500,
                rowHeight: 24
            )
            XCTAssertGreaterThanOrEqual(
                p.topIDs.count,
                prevTopCount,
                "top stack must be monotonic while scrolling down (at y=\(y))"
            )
            XCTAssertTrue(Set(p.topIDs).isDisjoint(with: Set(p.bottomIDs)))
            prevTopCount = p.topIDs.count
        }

        // At very bottom (visibleMaxY >= 720): bottom dock empties so all inline headers are visible.
        let atBottom = DesktopSidebarSectionDock.compute(
            sections: sections,
            visibleMinY: 220,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(atBottom.topIDs, ["pinned", "today"])
        XCTAssertEqual(atBottom.bottomIDs, [])
    }

    func testMidScrollStacksBothTopAndBottomAndCapsAtThree() {
        let p = DesktopSidebarSectionDock.compute(
            sections: sampleExpandedSections(),
            visibleMinY: 700,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(p.topIDs, ["pinned", "today", "yesterday"])
        XCTAssertEqual(p.bottomIDs, ["weekday-4", "older"])
    }

    func testDeepScrollRetainsPinnedAndTodayPlusNearestSection() {
        let p = DesktopSidebarSectionDock.compute(
            sections: sampleExpandedSections(),
            visibleMinY: 1300,
            viewportHeight: 500,
            rowHeight: 24
        )
        XCTAssertEqual(p.topIDs, ["pinned", "today", "weekday-4"])
        XCTAssertEqual(p.bottomIDs, [])
    }

    func testTightViewportDisablesDockingToProtectListBody() {
        let p = DesktopSidebarSectionDock.compute(
            sections: sampleExpandedSections(),
            visibleMinY: 700,
            viewportHeight: 150,
            rowHeight: 24
        )
        XCTAssertEqual(p, .empty)
    }

    func testLeadingTopSlotsMatchesStackedPositionForJumpTargets() {
        let sections = sampleExpandedSections()
        XCTAssertEqual(DesktopSidebarSectionDock.leadingTopSlots(before: "pinned", in: sections), 0)
        XCTAssertEqual(DesktopSidebarSectionDock.leadingTopSlots(before: "today", in: sections), 1)
        XCTAssertEqual(DesktopSidebarSectionDock.leadingTopSlots(before: "yesterday", in: sections), 2)
        XCTAssertEqual(DesktopSidebarSectionDock.leadingTopSlots(before: "older", in: sections), 3)
    }

    func testCappedBottomDockDoesNotDuplicateInlineHeaderAboveDockEdge() {
        let sections: [DesktopSidebarSectionDock.SectionMetrics] = [
            .init(id: "g1", isPinned: false, isToday: false, minY: 0, maxY: 30),
            .init(id: "g2", isPinned: false, isToday: false, minY: 220, maxY: 250),
            // Inline header sitting right above the 3-row bottom dock (510..600),
            // overlapping the dock's top edge by 2pt while 28pt remains visible above it.
            .init(id: "g3", isPinned: false, isToday: false, minY: 482, maxY: 512),
            .init(id: "g4", isPinned: false, isToday: false, minY: 540, maxY: 570),
            .init(id: "g5", isPinned: false, isToday: false, minY: 620, maxY: 650),
            .init(id: "g6", isPinned: false, isToday: false, minY: 700, maxY: 730),
        ]
        let p = DesktopSidebarSectionDock.compute(
            sections: sections,
            visibleMinY: 0,
            viewportHeight: 600,
            rowHeight: 30
        )
        XCTAssertEqual(p.bottomIDs, ["g4", "g5", "g6"])
    }
}
