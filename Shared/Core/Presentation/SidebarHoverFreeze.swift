import Foundation

/// Generic pointer-hover structural freeze buffer shared across macOS
/// (`DesktopSidebarProjection.Section`) and iPadOS (`SessionListStore.Section`).
///
/// While a pointer hovers over a live-updating list, background structural
/// mutations (reordering, insertions, removals, section moves/splits/expirations)
/// are deferred while non-shifting in-place content updates (titles, previews,
/// status dots, relative timestamps, unread clears, split badges, provisional →
/// canonical alias migrations) stay live at their anchored slot.
///
/// Key invariants:
/// - Never freezes an empty list (`[]` or all-empty sections): the first real
///   snapshot populates immediately even if the pointer is already over the list.
/// - Anchors synchronously from `lastRenderedSections` on pointer enter so a
///   background arrival immediately after `mouseEntered` cannot shift rows before
///   the next render pass.
/// - Removes confirmed-deleted rows (`isDeleted`) even while frozen and drops
///   sections emptied by deletion so no ghost rows remain.
/// - Deduplicates keys after provisional → canonical alias migration so SwiftUI
///   `ForEach` never sees duplicate row IDs.
/// - Exposes a monotonic `structureGeneration` and `hasDeferredStructuralUpdate`
///   so view caches (`StructureBuild`, `visibleKeys`, dock descriptors) never go
///   stale on unfreeze and hover exit skips redraws when nothing was deferred.
final class SessionListHoverFreezeBuffer<Section> {
    struct StructureSignature: Equatable {
        struct Entry: Equatable {
            let id: String
            let keys: [String]
        }

        let entries: [Entry]
    }

    private(set) var frozenSections: [Section]?
    private(set) var lastRenderedSections: [Section] = []
    private(set) var structureGeneration: UInt64 = 0
    private(set) var hasDeferredStructuralUpdate = false
    private var lastRebaseGeneration: UInt64 = 0
    private var lastResolvedSignature: StructureSignature?

    var isFrozen: Bool { frozenSections != nil }

    func reset() {
        frozenSections = nil
        lastRenderedSections = []
        hasDeferredStructuralUpdate = false
        if lastResolvedSignature != nil {
            lastResolvedSignature = nil
            structureGeneration &+= 1
        }
    }

    /// Synchronously locks the last non-empty rendered snapshot on pointer enter
    /// so any background update arriving before the next SwiftUI body evaluation
    /// is deferred immediately without forcing an extra render on hover enter.
    func anchorCurrentSnapshot<Item>(items: (Section) -> [Item]) {
        guard frozenSections == nil else { return }
        if lastRenderedSections.contains(where: { !items($0).isEmpty }) {
            frozenSections = lastRenderedSections
        }
    }

    /// Clears the frozen snapshot on pointer exit when no structural diff was
    /// deferred, avoiding an unnecessary view invalidation.
    func clearFrozenWithoutFlush() {
        frozenSections = nil
        hasDeferredStructuralUpdate = false
    }

    func resolve<Item>(
        liveSections: [Section],
        isHovered: Bool,
        rebaseGeneration: UInt64,
        sectionID: (Section) -> String,
        items: (Section) -> [Item],
        itemKey: (Item) -> String,
        isDeleted: (String) -> Bool,
        resolveKey: (String) -> String,
        refreshItem: (Item, String) -> Item,
        rebuildSection: (Section, [Item]) -> Section
    ) -> [Section] {
        func hasAnyItem(_ sections: [Section]) -> Bool {
            sections.contains { !items($0).isEmpty }
        }

        func signature(of sections: [Section]) -> StructureSignature {
            StructureSignature(entries: sections.map { section in
                StructureSignature.Entry(
                    id: sectionID(section),
                    keys: items(section).map(itemKey)
                )
            })
        }

        func commit(_ result: [Section]) -> [Section] {
            lastRenderedSections = result
            let resultSig = signature(of: result)
            if resultSig != lastResolvedSignature {
                lastResolvedSignature = resultSig
                structureGeneration &+= 1
            }
            if frozenSections != nil {
                hasDeferredStructuralUpdate = (resultSig != signature(of: liveSections))
            } else {
                hasDeferredStructuralUpdate = false
            }
            return result
        }

        guard isHovered else {
            frozenSections = nil
            lastRebaseGeneration = rebaseGeneration
            return commit(liveSections)
        }

        if rebaseGeneration != lastRebaseGeneration {
            lastRebaseGeneration = rebaseGeneration
            frozenSections = hasAnyItem(liveSections) ? liveSections : nil
            return commit(liveSections)
        }

        guard let frozen = frozenSections, hasAnyItem(frozen) else {
            // Never lock an empty baseline while loading or filtered empty.
            frozenSections = hasAnyItem(liveSections) ? liveSections : nil
            return commit(liveSections)
        }

        var seenKeys = Set<String>()
        var refreshed: [Section] = []
        refreshed.reserveCapacity(frozen.count)

        for section in frozen {
            let originalItems = items(section)
            var updatedItems: [Item] = []
            updatedItems.reserveCapacity(originalItems.count)
            for item in originalItems {
                let rawKey = itemKey(item)
                let canonicalKey = resolveKey(rawKey)
                if isDeleted(rawKey) || isDeleted(canonicalKey) {
                    continue
                }
                let latest = refreshItem(item, canonicalKey)
                let finalKey = itemKey(latest)
                if isDeleted(finalKey) {
                    continue
                }
                guard seenKeys.insert(finalKey).inserted else {
                    continue
                }
                updatedItems.append(latest)
            }
            if !updatedItems.isEmpty {
                refreshed.append(rebuildSection(section, updatedItems))
            }
        }

        frozenSections = refreshed.isEmpty ? nil : refreshed
        return commit(refreshed)
    }
}

/// macOS sidebar specialization over `DesktopSidebarProjection.Section`.
final class SidebarHoverFreezeBuffer {
    private let core = SessionListHoverFreezeBuffer<DesktopSidebarProjection.Section>()

    var frozenSections: [DesktopSidebarProjection.Section]? { core.frozenSections }
    var isFrozen: Bool { core.isFrozen }
    var structureGeneration: UInt64 { core.structureGeneration }
    var hasDeferredStructuralUpdate: Bool { core.hasDeferredStructuralUpdate }

    func reset() {
        core.reset()
    }

    func anchorCurrentSnapshot() {
        core.anchorCurrentSnapshot(items: \.items)
    }

    func clearFrozenWithoutFlush() {
        core.clearFrozenWithoutFlush()
    }

    func resolve(
        liveSections: [DesktopSidebarProjection.Section],
        liveSessionsByKey: [String: SessionSummary],
        resolveKey: (String) -> String,
        isDeleted: (String) -> Bool = { _ in false },
        isHovered: Bool,
        rebaseGeneration: UInt64
    ) -> [DesktopSidebarProjection.Section] {
        // Index live split metadata lazily only when actively refreshing a frozen snapshot.
        var liveSplitsByKey: [String: DesktopGroup]?
        return core.resolve(
            liveSections: liveSections,
            isHovered: isHovered,
            rebaseGeneration: rebaseGeneration,
            sectionID: \.id,
            items: \.items,
            itemKey: \.session.key,
            isDeleted: isDeleted,
            resolveKey: resolveKey,
            refreshItem: { item, canonicalKey in
                if liveSplitsByKey == nil {
                    var map: [String: DesktopGroup] = [:]
                    for section in liveSections {
                        for liveItem in section.items {
                            if let split = liveItem.split {
                                map[liveItem.session.key] = split
                            }
                        }
                    }
                    liveSplitsByKey = map
                }
                let latestSession = liveSessionsByKey[canonicalKey]
                    ?? liveSessionsByKey[item.session.key]
                    ?? item.session
                let latestSplit = liveSplitsByKey?[latestSession.key]
                    ?? liveSplitsByKey?[item.session.key]
                    ?? item.split
                return DesktopSidebarProjection.Item(session: latestSession, split: latestSplit)
            },
            rebuildSection: { section, items in
                DesktopSidebarProjection.Section(kind: section.kind, items: items)
            }
        )
    }
}

/// iOS / iPadOS specialization over `SessionListStore.Section`.
final class SessionListStoreHoverFreezeBuffer {
    private let core = SessionListHoverFreezeBuffer<SessionListStore.Section>()

    var frozenSections: [SessionListStore.Section]? { core.frozenSections }
    var isFrozen: Bool { core.isFrozen }
    var structureGeneration: UInt64 { core.structureGeneration }
    var hasDeferredStructuralUpdate: Bool { core.hasDeferredStructuralUpdate }

    func reset() {
        core.reset()
    }

    func anchorCurrentSnapshot() {
        core.anchorCurrentSnapshot(items: \.sessions)
    }

    func clearFrozenWithoutFlush() {
        core.clearFrozenWithoutFlush()
    }

    func resolve(
        liveSections: [SessionListStore.Section],
        liveSessionsByKey: [String: SessionSummary],
        resolveKey: (String) -> String,
        isDeleted: (String) -> Bool = { _ in false },
        isHovered: Bool,
        rebaseGeneration: UInt64
    ) -> [SessionListStore.Section] {
        core.resolve(
            liveSections: liveSections,
            isHovered: isHovered,
            rebaseGeneration: rebaseGeneration,
            sectionID: \.id,
            items: \.sessions,
            itemKey: \.key,
            isDeleted: isDeleted,
            resolveKey: resolveKey,
            refreshItem: { (session: SessionSummary, canonicalKey: String) -> SessionSummary in
                liveSessionsByKey[canonicalKey]
                    ?? liveSessionsByKey[session.key]
                    ?? session
            },
            rebuildSection: { (section: SessionListStore.Section, sessions: [SessionSummary]) -> SessionListStore.Section in
                switch section {
                case .pinned:
                    return .pinned(sessions)
                case .today:
                    return .today(sessions)
                case .yesterday:
                    return .yesterday(sessions)
                case let .weekday(day, _):
                    return .weekday(day, sessions)
                case .earlier:
                    return .earlier(sessions)
                case .smartPinnedActive:
                    return .smartPinnedActive(sessions)
                case let .smartGroup(id, name, desc, _):
                    return .smartGroup(id: id, name: name, desc: desc, sessions: sessions)
                case .smartFallback:
                    return .smartFallback(sessions)
                }
            }
        )
    }
}
