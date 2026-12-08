import Foundation

/// Pure layout calculator for bidirectional vertical stacked sticky section
/// headers on desktop sidebars (Mac).
///
/// Designed for a **fixed-frame scrollable list** with top and bottom **overlay**
/// docks so scrolling never resizes the list or mutates `contentInsets`:
/// - Top dock uses exact slot-by-slot handoff (`sec.minY < visibleMinY + slotOffset`)
///   so an inline header transitions seamlessly into its overlay slot at the
///   exact same screen Y with zero pixel jump and zero duplication (whether
///   the section is expanded or collapsed).
/// - Bottom dock finds the smallest stack size `m` (`0...botLimit`) covering all
///   sections extending below `visibleMaxY - m * rowHeight`, detaching cleanly
///   as sections rise above the bottom dock zone.
/// - Reserves at least `max(140, 0.50 * viewportHeight)` for scrollable rows.
nonisolated enum DesktopSidebarSectionDock {
    struct SectionMetrics: Equatable, Sendable {
        let id: String
        let isPinned: Bool
        let isToday: Bool
        let minY: Double
        let maxY: Double
    }

    struct Placement: Equatable, Sendable {
        let topIDs: [String]
        let bottomIDs: [String]

        static let empty = Placement(topIDs: [], bottomIDs: [])
    }

    static func compute(
        sections: [SectionMetrics],
        visibleMinY: Double,
        viewportHeight: Double,
        rowHeight: Double,
        maxTop: Int = 3,
        maxBottom: Int = 3
    ) -> Placement {
        guard sections.count >= 2, rowHeight > 0, viewportHeight > 0 else {
            return .empty
        }
        let minBodyHeight = max(140.0, viewportHeight * 0.50)
        let totalBudget = Int(floor(max(0.0, viewportHeight - minBodyHeight) / rowHeight))
        guard totalBudget > 0 else { return .empty }

        let topLimit = min(maxTop, totalBudget)
        let visibleMaxY = visibleMinY + viewportHeight

        // 1. Top stack: greedy slot-by-slot handoff.
        // A section docks at slot `k` (`k = min(above.count, topLimit)`) the moment
        // its header top rises above `visibleMinY + k * rowHeight`.
        var above: [SectionMetrics] = []
        for sec in sections {
            let slotOffset = Double(min(above.count, topLimit)) * rowHeight
            if sec.minY < visibleMinY + slotOffset - 0.5 {
                above.append(sec)
            }
        }
        let topSelected = selectTop(from: above, limit: topLimit)
        let topIDs = topSelected.map(\.id)
        let aboveIDs = Set(above.map(\.id))

        // 2. Bottom stack: smallest `m` in `0...botLimit` where every non-top
        // section extending into/below the bottom `m`-row zone fits inside `m`.
        let botLimit = min(maxBottom, max(0, totalBudget - topIDs.count))
        let candidates = sections.filter { !aboveIDs.contains($0.id) }
        var botIDs: [String] = []
        if botLimit > 0 && !candidates.isEmpty {
            var m = 0
            while true {
                let threshold = visibleMaxY - Double(m) * rowHeight + 0.5
                let below = candidates.filter { $0.maxY > threshold }
                if below.count <= m {
                    botIDs = below.map(\.id)
                    break
                }
                if m >= botLimit {
                    let coveredTop = visibleMaxY - Double(botLimit) * rowHeight - 0.5
                    let covered = candidates.filter { $0.minY >= coveredTop }
                    botIDs = Array(covered.prefix(botLimit)).map(\.id)
                    break
                }
                m += 1
            }
        }

        return Placement(topIDs: topIDs, bottomIDs: botIDs)
    }

    /// Number of top-docked headers that will remain stacked ABOVE `sectionID`
    /// when `sectionID` is scrolled into view at the top of the visible body.
    static func leadingTopSlots(
        before sectionID: String,
        in sections: [SectionMetrics],
        maxTop: Int = 3
    ) -> Int {
        guard let idx = sections.firstIndex(where: { $0.id == sectionID }) else { return 0 }
        return min(idx, maxTop)
    }

    /// Retains up to `limit` sections above the viewport while keeping `Pinned`
    /// and `Today` reachable alongside the nearest recently passed sections.
    private static func selectTop(from above: [SectionMetrics], limit: Int) -> [SectionMetrics] {
        guard above.count > limit, limit > 0 else { return above }
        var keepIndices = Set<Int>()
        for (i, sec) in above.enumerated() where sec.isPinned || sec.isToday {
            if keepIndices.count < limit {
                keepIndices.insert(i)
            }
        }
        var cursor = above.count - 1
        while keepIndices.count < limit && cursor >= 0 {
            keepIndices.insert(cursor)
            cursor -= 1
        }
        return keepIndices.sorted().map { above[$0] }
    }
}
