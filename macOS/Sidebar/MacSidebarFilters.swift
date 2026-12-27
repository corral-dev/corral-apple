import AppKit
import SwiftUI

/// Native controls over the unfiltered host window; selections only narrow presentation.
struct MacSidebarFilters: View {
    let sessions: [SessionSummary]
    @Binding var quickFilter: SessionQuickFilter
    @Binding var runtimes: Set<SessionRuntimeFilter>
    @Binding var projects: Set<SessionProjectFilter>
    var hostRuntimes: [RuntimeEntry] = []
    var smartAvailable: Bool = false
    @Binding var smartEnabled: Bool
    var smartCount: Int = 0
    private static let projectCandidateLimit = 24
    private static let projectMaxRows = 1

    @State private var showProjects = false
    @State private var choices: [SessionProjectOption] = []
    @State private var extraChoices: [SessionProjectOption] = []
    @State private var fittedProjectCount: Int?
    #if DEBUG
    @State private var didInspectQuickFilter = false
    #endif

    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.controlActiveState) private var activeState

    /// Lightweight memo so repeated `MacSidebarFilters.init` evaluations during
    /// body updates never re-scan all sessions and recompute path labels.
    private final class InitialChoicesMemo {
        static let shared = InitialChoicesMemo()
        var lastCount = -1
        var lastFirstKey: String?
        var lastLastKey: String?
        var lastChoices: [SessionProjectOption] = []

        func initialChoices(for sessions: [SessionSummary]) -> [SessionProjectOption] {
            let count = sessions.count
            let firstKey = sessions.first?.key
            let lastKey = sessions.last?.key
            if count == lastCount && firstKey == lastFirstKey && lastKey == lastLastKey {
                return lastChoices
            }
            let computed = SessionListFiltering.reconcileChoices(
                current: [],
                sessions: sessions,
                limit: MacSidebarFilters.projectCandidateLimit
            )
            lastCount = count
            lastFirstKey = firstKey
            lastLastKey = lastKey
            lastChoices = computed
            return computed
        }
    }

    init(
        sessions: [SessionSummary],
        quickFilter: Binding<SessionQuickFilter>,
        runtimes: Binding<Set<SessionRuntimeFilter>>,
        projects: Binding<Set<SessionProjectFilter>>,
        hostRuntimes: [RuntimeEntry] = [],
        smartAvailable: Bool = false,
        smartEnabled: Binding<Bool> = .constant(false),
        smartCount: Int = 0
    ) {
        self.sessions = sessions
        self._quickFilter = quickFilter
        self._runtimes = runtimes
        self._projects = projects
        self.hostRuntimes = hostRuntimes
        self.smartAvailable = smartAvailable
        self._smartEnabled = smartEnabled
        self.smartCount = smartCount
        self._choices = State(initialValue: InitialChoicesMemo.shared.initialChoices(for: sessions))
    }

    var body: some View {
        let activeRuntimes = SessionListFiltering.visibleRuntimes(hostRuntimes: hostRuntimes)
        let trayShape = Capsule(style: .continuous)
        VStack(alignment: .leading, spacing: 7 * interfaceScale) {
            MacAdaptiveFilterScrollView(
                dividerIndex: 1,
                dividerGap: 2.5 * interfaceScale,
                itemGap: 2.5 * interfaceScale,
                minItemWidth: 23 * interfaceScale,
                maxItemWidth: 42 * interfaceScale
            ) {
                if smartAvailable {
                    MacQuickFilterButton(selected: smartEnabled, sidebar: true) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("sessions.filter.smart")
                    } action: {
                        smartEnabled.toggle()
                        if smartEnabled { quickFilter = .all }
                    }
                    .fixedSize()
                    .accessibilityLabel(Text("sessions.filter.smart"))
                    .accessibilityIdentifier("corral.filter.smart")
                } else {
                    let quickCountText = quickFilter.count(sessions: sessions).formatted()
                    MacQuickFilterButton(selected: quickFilter != .all, sidebar: true) {
                        Text(LocalizedStringKey(quickFilter.titleKey))
                        Text(verbatim: quickCountText).monospacedDigit().opacity(0.75)
                    } action: { advanceQuickFilter() }
                    .fixedSize()
                    .help(Text("mac.filter.quick.help"))
                    .accessibilityLabel(Text(LocalizedStringKey(quickFilter.titleKey)))
                    .accessibilityValue(Text(verbatim: quickCountText))
                    .accessibilityIdentifier("corral.filter.attention")
                }
                if !activeRuntimes.isEmpty {
                    // HStack gives SwiftUI Divider its vertical-hairline orientation inside a custom Layout.
                    HStack(spacing: 0) { Divider().opacity(0.45) }.interfaceFrame(width: 1, height: 14)
                }
                ForEach(activeRuntimes, id: \.self) { runtime in
                    let isSelected = runtimes.contains(runtime)
                    MacQuickFilterButton(selected: isSelected, sidebar: true, flexibleWidth: true, labelWidth: 18) {
                        if let logo = Palette.runtimeLogoName(runtime.rawValue) {
                            Image(logo)
                                .resizable()
                                .renderingMode(.original)
                                .scaledToFit()
                                .interfaceFrame(width: 15.5, height: 15.5)
                                .opacity(isSelected ? 1 : 0.72)
                                // All assistant logos ship as monochrome light/dark
                                // pairs; the flipped scheme picks the contrasting
                                // variant on the accent fill. No per-assistant cases.
                                .environment(\.colorScheme, logoScheme(selected: isSelected))
                        }
                    } action: {
                        SessionListFiltering.toggle(runtime, all: .all, in: &runtimes)
                    }
                    .accessibilityLabel(Text(verbatim: Palette.runtimeDisplayName(runtime.rawValue)))
                    .help(Text(verbatim: Palette.runtimeDisplayName(runtime.rawValue)))
                    .accessibilityIdentifier("corral.filter.runtime." + runtime.rawValue)
                }
            }
            .padding(3 * interfaceScale)
            .background(
                Palette.inkPrimary.opacity(colorScheme == .dark ? 0.065 : 0.04),
                in: trayShape
            )
            .overlay {
                trayShape
                    .strokeBorder(
                        Palette.inkPrimary.opacity(colorScheme == .dark ? 0.09 : 0.055),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(Text("sessions.filter.runtime"))

            MacSidebarProjectFlowLayout(
                maxRows: Self.projectMaxRows,
                horizontalSpacing: 2 * interfaceScale,
                verticalSpacing: 4 * interfaceScale,
                minCompressedChipWidth: 64 * interfaceScale
            ) {
                ForEach(visibleProjectOptions, id: \.path) { option in
                    projectButton(option)
                }
                MacQuickFilterButton(selected: !projects.isEmpty, sidebar: true) {
                    summaryLabel
                } action: {
                    showProjects = true
                }
                .accessibilityLabel(Text("sessions.filter.project"))
                .accessibilityValue(summaryLabel.title)
                .help(summaryLabel.title)
                .popover(isPresented: $showProjects) {
                    MacProjectFilterPopover(
                        options: SessionListFiltering.allOptions(sessions: sessions),
                        hasNoProject: SessionListFiltering.hasNoProject(sessions: sessions),
                        selected: $projects
                    )
                }
            }
            .clipped()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                MacSidebarProjectFitLayout(
                    maxRows: Self.projectMaxRows,
                    horizontalSpacing: 2 * interfaceScale,
                    minCompressedChipWidth: 64 * interfaceScale
                ) {
                    ForEach(projectRowOptions, id: \.path) { option in
                        projectButton(option)
                    }
                    MacQuickFilterButton(selected: !projects.isEmpty, sidebar: true) {
                        summaryLabel
                    } action: {}
                    Color.clear
                        .onGeometryChange(for: Int.self) { Int($0.size.width.rounded()) } action: { count in
                            if fittedProjectCount != count { fittedProjectCount = count }
                        }
                }
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .accessibilityLabel(Text("sessions.filter.project"))
        }
        .onChange(of: activeRuntimes, initial: true) { _, available in
            runtimes.formIntersection(available)
        }
        .onChange(of: sessions) { _, next in
            let reconciled = SessionListFiltering.reconcileChoices(
                current: choices,
                sessions: next,
                limit: Self.projectCandidateLimit
            )
            if choices != reconciled { choices = reconciled }
        }
        .onChange(of: projects) { _, _ in rememberSelectedProjects() }
        .focusEffectDisabled()
        #if DEBUG
        .task(id: choices) {
            guard !choices.isEmpty else { return }
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-CorralInspectSelectedFilters") {
                quickFilter = .attention
                runtimes = [.codex]
                projects = [.project(path: choices[0].path)]
            } else if arguments.contains("-CorralInspectMultiFilters") {
                runtimes = [.claude, .codex]
                projects = Set(choices.prefix(2).map { .project(path: $0.path) })
            }
            if arguments.contains("-CorralInspectLastProjectFilter"), let last = choices.last {
                projects = [.project(path: last.path)]
            }
            if arguments.contains("-CorralInspectAllFilters") {
                quickFilter = .attention
                runtimes = Set(SessionRuntimeFilter.ordered.filter { $0 != .all })
                projects = Set(choices.prefix(2).map { .project(path: $0.path) })
            }
            if arguments.contains("-CorralInspectDarkFilters") { NSApp.appearance = NSAppearance(named: .darkAqua) }
            if arguments.contains("-CorralInspectProjectPicker") { showProjects = true }
        }
        .task(id: sessions.isEmpty) {
            guard !sessions.isEmpty else { return }
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-CorralInspectQuickFilterCycle"), !didInspectQuickFilter {
                didInspectQuickFilter = true
                for step in 0...3 {
                    if step > 0 { advanceQuickFilter() }
                    let evidence: [String: Any] = [
                        "step": step, "mode": quickFilter.rawValue,
                        "titleKey": quickFilter.titleKey,
                        "selected": quickFilter != .all,
                        "count": quickFilter.count(sessions: sessions),
                        "visibleKeys": quickFilter.apply(sessions: sessions, runtimes: runtimes, projects: projects).map(\.key),
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]) {
                        try? data.write(to: URL(fileURLWithPath: "/tmp/corral-quick-filter-\(step).json"), options: .atomic)
                    }
                    try? await Task.sleep(for: .seconds(8))
                    guard !Task.isCancelled else { return }
                }
            }
        }
        #endif
    }

    private func advanceQuickFilter() {
        quickFilter.advance()
    }

    private func logoScheme(selected: Bool) -> ColorScheme {
        guard selected else { return colorScheme }
        #if DEBUG
        if InspectionLaunchOptions.forcesKeyWindowControls { return colorScheme == .dark ? .light : .dark }
        #endif
        return activeState == .inactive ? colorScheme : (colorScheme == .dark ? .light : .dark)
    }

    private func projectButton(_ option: SessionProjectOption) -> some View {
        let selected = option.path.isEmpty ? projects.contains(.noProject) : projects.contains(.project(path: option.path))
        return MacQuickFilterButton(selected: selected, sidebar: true, compressible: true) {
            Group {
                if option.path.isEmpty { Text("sessions.filter.project.none") }
                else if option.label == "~" { Text("sessions.project.home") }
                else { Text(verbatim: option.label) }
            }
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: 100 * interfaceScale, alignment: .leading)
        } action: {
            let choice: SessionProjectFilter = option.path.isEmpty ? .noProject : .project(path: option.path)
            SessionListFiltering.toggle(choice, all: .all, in: &projects)
        }
        .help(Text(verbatim: option.path))
        .accessibilityLabel(option.path.isEmpty ? Text("sessions.filter.project.none") : Text(verbatim: option.label))
    }

    /// Selection changes colors only; new More choices append and stay after deselection.
    private var projectRowOptions: [SessionProjectOption] {
        let visible = Set(choices.map(\.path))
        return choices + extraChoices.filter { !visible.contains($0.path) }
    }

    /// Exact prefix of recent project choices that pack into `projectMaxRows`
    /// rows alongside the trailing More/summary button.
    private var visibleProjectOptions: [SessionProjectOption] {
        let candidates = projectRowOptions
        guard let fittedProjectCount else {
            return Array(candidates.prefix(8))
        }
        return Array(candidates.prefix(min(fittedProjectCount, candidates.count)))
    }

    private var summaryLabel: ProjectFilterSummaryLabel {
        ProjectFilterSummaryLabel(selected: projects, options: projectRowOptions, maximumNameWidth: 108 * interfaceScale)
    }

    private func rememberSelectedProjects() {
        let visible = Set(choices.map(\.path))
        let rankByPath = Dictionary(
            uniqueKeysWithValues: SessionListFiltering.allOptions(sessions: sessions)
                .enumerated()
                .map { ($0.element.path, $0.offset) }
        )
        let candidates = projects.compactMap { project -> SessionProjectOption? in
            switch project {
            case .project(let path):
                guard !visible.contains(path) else { return nil }
                return SessionListFiltering.option(for: path, sessions: sessions)
            case .noProject: return SessionProjectOption(path: "", label: "")
            case .all: return nil
            }
        }.sorted { lhs, rhs in
            let l = rankByPath[lhs.path] ?? Int.max
            let r = rankByPath[rhs.path] ?? Int.max
            if l != r { return l < r }
            return lhs.path < rhs.path
        }
        extraChoices = SessionListFiltering.appendingChoices(current: extraChoices, candidates: candidates)
    }

}

/// Native buttons; macOS `.bordered` ignores tint, so a selected choice is
/// the accent-filled `.borderedProminent` capsule. When macOS mutes an
/// inactive window's fill, the label contrast keeps the selection readable.
/// Shared with the New Session dialog.
struct MacQuickFilterButton<Content: View>: View {
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var usesCapsuleShape = true
    let selected: Bool
    var sidebar = false
    var flexibleWidth = false
    var compressible = false
    var labelWidth: CGFloat? = nil
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    var body: some View {
        let isFlexible = flexibleWidth
        let capsuleThreshold = 26.8 * interfaceScale
        Group {
            if selected {
                button.buttonStyle(.borderedProminent)
            } else if sidebar {
                button.buttonStyle(.borderless)
            } else {
                button.buttonStyle(.bordered)
            }
        }
        // Native AppKit `.borderedProminent .capsule` enforces a 27-pt floor; switch
        // smoothly to `.circle` below 27 pt so narrow sidebars stay unclipped.
        .buttonBorderShape(flexibleWidth && !usesCapsuleShape ? .circle : .capsule)
        .controlSize(.small)
        .tint(Palette.accent)
        .frame(maxWidth: flexibleWidth ? .infinity : nil)
        .background {
            if isFlexible {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onGeometryChange(for: Bool.self) { proxy in
                        guard proxy.size.width > 0 else { return true }
                        return proxy.size.width >= capsuleThreshold
                    } action: { next in
                        if usesCapsuleShape != next { usesCapsuleShape = next }
                    }
            }
        }
        .frame(minHeight: (sidebar ? MacSidebarMetrics.sidebarFilterHeight : MacSidebarMetrics.filterHeight) * interfaceScale)
        .accessibilityAddTraits(selected ? .isSelected : [])
        #if DEBUG
        .environment(\.controlActiveState, InspectionLaunchOptions.forcesKeyWindowControls ? .key : activeState)
        #endif
    }

    /// On the accent fill the on-accent colour; on the muted inactive fill primary.
    private var labelColor: Color {
        guard selected else { return .secondary }
        #if DEBUG
        if InspectionLaunchOptions.forcesKeyWindowControls { return Palette.onAccent }
        #endif
        return activeState == .inactive ? .primary : Palette.onAccent
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: flexibleWidth ? 0 : (sidebar ? 3 : Space.xs)) { content() }
                .frame(
                    minWidth: flexibleWidth ? nil : labelWidth.map { $0 * interfaceScale },
                    maxWidth: flexibleWidth ? .infinity : nil
                )
                .interfaceFont(sidebar
                    ? .system(size: 13, weight: selected ? .semibold : .medium)
                    : .callout.weight(selected ? .semibold : .medium))
                .foregroundStyle(labelColor)
                .lineLimit(1)
                // `.controlSize(.small)` capsule bezel adds ~20 pt (10 pt/side) independent of
                // interfaceScale; mirror it synchronously on `.borderless` buttons so pass 1
                // matches selected width with zero 2-frame jump.
                .padding(.horizontal, sidebar && !flexibleWidth && !selected ? 10 : 0)
                .fixedSize(horizontal: !flexibleWidth && !compressible, vertical: false)
                .contentShape(Rectangle())
        }
    }
}

private nonisolated struct MacFilterEdgeOverflow: Equatable, Sendable {
    let leading: Bool
    let trailing: Bool
}

/// Edge-faded horizontal scroller for `AdaptiveFilterRowLayout`. Stores built
/// `content` instead of a closure so live `viewportWidth` updates re-run only
/// `AdaptiveFilterRowLayout` rather than rebuilding every filter button.
private struct MacAdaptiveFilterScrollView<Content: View>: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @State private var edgeOverflow = MacFilterEdgeOverflow(leading: false, trailing: false)
    let dividerIndex: Int
    let dividerGap: CGFloat
    let itemGap: CGFloat
    let minItemWidth: CGFloat
    let maxItemWidth: CGFloat
    let content: Content

    init(
        dividerIndex: Int,
        dividerGap: CGFloat,
        itemGap: CGFloat,
        minItemWidth: CGFloat,
        maxItemWidth: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.dividerIndex = dividerIndex
        self.dividerGap = dividerGap
        self.itemGap = itemGap
        self.minItemWidth = minItemWidth
        self.maxItemWidth = maxItemWidth
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveFilterRowLayout(
                    viewportWidth: proxy.size.width.rounded(),
                    dividerIndex: dividerIndex,
                    dividerGap: dividerGap,
                    itemGap: itemGap,
                    minItemWidth: minItemWidth,
                    maxItemWidth: maxItemWidth
                ) {
                    content
                }
            }
            .onScrollGeometryChange(for: MacFilterEdgeOverflow.self) { geo in
                MacFilterEdgeOverflow(
                    leading: geo.contentOffset.x > 0.5,
                    trailing: geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width - 0.5
                )
            } action: { _, overflow in
                if edgeOverflow != overflow { edgeOverflow = overflow }
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [edgeOverflow.leading ? .clear : .white, .white], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                    Rectangle().fill(.white)
                    LinearGradient(colors: [.white, edgeOverflow.trailing ? .clear : .white], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                }
            }
        }
        .frame(height: MacSidebarMetrics.sidebarFilterHeight * interfaceScale)
    }
}

/// Edge-faded horizontal scroller for fixed-width filter rows (`MacFilterChoices`),
/// free of per-pixel `@State` viewport-width invalidation.
private struct MacFilterScrollView<Content: View>: View {
    @State private var edgeOverflow = MacFilterEdgeOverflow(leading: false, trailing: false)
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content
        }
        .onScrollGeometryChange(for: MacFilterEdgeOverflow.self) { geo in
            MacFilterEdgeOverflow(
                leading: geo.contentOffset.x > 0.5,
                trailing: geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width - 0.5
            )
        } action: { _, overflow in
            if edgeOverflow != overflow { edgeOverflow = overflow }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [edgeOverflow.leading ? .clear : .white, .white], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
                Rectangle().fill(.white)
                LinearGradient(colors: [.white, edgeOverflow.trailing ? .clear : .white], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keep choices on one line and reveal overflow without a second picker step.
struct MacFilterChoices<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 6, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        MacFilterScrollView {
            HStack(spacing: spacing) { content() }
        }
    }
}

/// Adapted from the iPhone's searchable project picker with Mac controls. It
/// stays open for repeated toggles and closes on a click outside or Esc.
struct MacProjectFilterPopover: View {
    @Environment(\.interfaceScale) private var interfaceScale
    let options: [SessionProjectOption]
    let hasNoProject: Bool
    @Binding var selected: Set<SessionProjectFilter>
    @State private var query = ""

    private var visibleOptions: [SessionProjectOption] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return options }
        return options.filter {
            $0.label.localizedCaseInsensitiveContains(needle) || $0.path.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            MacPopoverSearchField(text: $query, prompt: String(localized: "sessions.filter.project.search"))
                .padding(Space.md)
            Divider()
            List {
                pickerRow(title: Text("sessions.filter.all"), selected: selected.isEmpty) {
                    selected.removeAll()
                }
                ForEach(visibleOptions, id: \.path) { option in
                    pickerRow(
                        title: option.label == "~" ? Text("sessions.project.home") : Text(verbatim: option.label),
                        path: option.path,
                        selected: selected.contains(.project(path: option.path))
                    ) {
                        toggle(.project(path: option.path))
                    }
                }
                if hasNoProject {
                    pickerRow(
                        title: Text("sessions.filter.project.none"),
                        selected: selected.contains(.noProject)
                    ) {
                        toggle(.noProject)
                    }
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 360, height: 420)
        .tint(.primary)
        .focusEffectDisabled()
    }

    private var rowInsets: EdgeInsets {
        EdgeInsets(
            top: 1,
            leading: Space.md * interfaceScale,
            bottom: 1,
            trailing: Space.md * interfaceScale
        )
    }

    private func pickerRow(
        title: Text,
        path: String = "",
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MacProjectPickerRow(title: title, path: path, selected: selected)
                .interfacePadding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .listRowInsets(rowInsets)
        .listRowSeparator(.hidden)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toggle(_ project: SessionProjectFilter) {
        if selected.contains(project) { selected.remove(project) } else { selected.insert(project) }
    }
}

/// Pure packing planner shared by `MacSidebarProjectFlowLayout` and
/// `MacSidebarProjectFitLayout` so row wrapping, gentle long-chip compression,
/// and anti-orphan guarantees stay strictly identical across measurement and placement.
nonisolated struct MacSidebarProjectPacking: Sendable {
    struct Item: Equatable, Sendable {
        let index: Int
        let width: CGFloat
    }

    struct Plan: Equatable, Sendable {
        let rows: [[Item]]
        let fittedCount: Int
        let moreWidth: CGFloat
    }

    static func plan(
        chipWidths: [CGFloat],
        moreWidth: CGFloat,
        availableWidth: CGFloat,
        maxRows: Int,
        horizontalSpacing: CGFloat,
        minCompressedChipWidth: CGFloat
    ) -> Plan {
        let available = max(0, availableWidth)
        let clampedMore = min(max(0, moreWidth), available)
        let spacing = max(0, horizontalSpacing)
        let maxR = max(1, maxRows)
        let minChip = max(0, minCompressedChipWidth)
        let lastRowLimit = max(0, available - clampedMore - spacing)

        guard !chipWidths.isEmpty else {
            return Plan(rows: [[]], fittedCount: 0, moreWidth: clampedMore)
        }

        // Pass 1: greedy strict-prefix packing across up to `maxR` rows.
        var rows: [[Item]] = [[]]
        var used: [CGFloat] = [0]

        for (index, rawWidth) in chipWidths.enumerated() {
            let width = min(max(0, rawWidth), available)
            let rowIndex = rows.count - 1
            let rowLimit = rowIndex == maxR - 1 ? lastRowLimit : available
            let nextUsed = rows[rowIndex].isEmpty ? width : used[rowIndex] + spacing + width
            if nextUsed <= rowLimit + 0.5 {
                rows[rowIndex].append(Item(index: index, width: width))
                used[rowIndex] = nextUsed
            } else if rowIndex + 1 < maxR {
                let nextRowIsLast = rowIndex + 1 == maxR - 1
                let nextLimit = nextRowIsLast ? lastRowLimit : available
                if width <= nextLimit + 0.5 {
                    rows.append([Item(index: index, width: width)])
                    used.append(width)
                } else if nextRowIsLast && nextLimit >= minChip {
                    rows.append([Item(index: index, width: nextLimit)])
                    used.append(nextLimit)
                    break
                } else {
                    break
                }
            } else {
                break
            }
        }

        if rows[0].isEmpty, lastRowLimit >= minChip {
            let clamped = min(max(0, chipWidths[0]), lastRowLimit)
            rows[0].append(Item(index: 0, width: clamped))
            used[0] = clamped
        }

        // Pass 2: anti-orphan guarantee when fewer than `maxR` rows were filled
        // and the trailing `More`/summary button would otherwise wrap alone.
        let lastIdx = rows.count - 1
        if rows.count < maxR, !rows[lastIdx].isEmpty, used[lastIdx] + spacing + clampedMore > available + 0.5 {
            let overflow = (used[lastIdx] + spacing + clampedMore) - available
            let totalSlack = rows[lastIdx].reduce(CGFloat(0)) { $0 + max(0, $1.width - minChip) }

            if totalSlack + 0.5 >= overflow {
                // Sub-step 2a: water-filling compression trims only the widest chips
                // so short chips stay untouched and everything sits on one clean row.
                var remaining = overflow
                var rowItems = rows[lastIdx]
                while remaining > 0.01 {
                    let eligible = rowItems.indices.filter { rowItems[$0].width > minChip + 0.01 }
                    guard !eligible.isEmpty else { break }
                    let maxW = eligible.map { rowItems[$0].width }.max() ?? minChip
                    let tied = eligible.filter { abs(rowItems[$0].width - maxW) <= 0.01 }
                    let secondW = eligible
                        .map { rowItems[$0].width }
                        .filter { $0 < maxW - 0.01 }
                        .max() ?? minChip
                    let targetFloor = max(secondW, minChip)
                    let step = min(maxW - targetFloor, remaining / CGFloat(tied.count))
                    guard step > 0.0001 else { break }
                    for i in tied {
                        rowItems[i] = Item(index: rowItems[i].index, width: max(minChip, rowItems[i].width - step))
                    }
                    remaining -= step * CGFloat(tied.count)
                }
                rows[lastIdx] = rowItems
            } else if rows[lastIdx].count >= 2 {
                // Sub-step 2b: insufficient slack among short chips; pull the last chip
                // onto the next row so `More` always has a companion.
                let moved = rows[lastIdx].removeLast()
                let clampedWidth = lastRowLimit >= minChip ? min(moved.width, lastRowLimit) : moved.width
                rows.append([Item(index: moved.index, width: clampedWidth)])
            } else if rows[lastIdx].count == 1, lastRowLimit >= 40 {
                let only = rows[lastIdx][0]
                rows[lastIdx][0] = Item(index: only.index, width: min(only.width, lastRowLimit))
            }
        }

        let fittedCount = rows.reduce(0) { $0 + $1.count }
        return Plan(rows: rows, fittedCount: fittedCount, moreWidth: clampedMore)
    }
}

/// Wrapping flow layout for the Mac sidebar 2-row project quick-filter pills
/// and trailing More/summary button.
private struct MacSidebarProjectFlowLayout: Layout {
    var maxRows: Int
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat
    var minCompressedChipWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        let offBounds = CGPoint(x: bounds.maxX + 1000, y: bounds.maxY + 1000)
        for (index, subview) in subviews.enumerated() {
            if let frame = layout.frames[index] {
                subview.place(
                    at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(frame.size)
                )
            } else {
                subview.place(at: offBounds, anchor: .topLeading, proposal: .zero)
            }
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect?]) {
        guard !subviews.isEmpty else { return (.zero, []) }
        let moreIndex = subviews.count - 1
        let chipCount = moreIndex
        let chipIdealWidths = (0..<chipCount).map { subviews[$0].sizeThatFits(.unspecified).width }
        let moreIdealSize = subviews[moreIndex].sizeThatFits(.unspecified)

        guard let rawWidth = width, rawWidth.isFinite else {
            let naturalWidth = chipIdealWidths.reduce(0, +)
                + moreIdealSize.width
                + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing
            var frames: [CGRect?] = Array(repeating: nil, count: subviews.count)
            var x: CGFloat = 0
            var maxH: CGFloat = moreIdealSize.height
            for i in 0..<chipCount {
                let sz = subviews[i].sizeThatFits(ProposedViewSize(width: chipIdealWidths[i], height: nil))
                frames[i] = CGRect(x: x, y: 0, width: sz.width, height: sz.height)
                x += sz.width + horizontalSpacing
                maxH = max(maxH, sz.height)
            }
            frames[moreIndex] = CGRect(x: x, y: 0, width: moreIdealSize.width, height: moreIdealSize.height)
            return (CGSize(width: naturalWidth, height: maxH), frames)
        }

        let available = max(0, rawWidth)
        let plan = MacSidebarProjectPacking.plan(
            chipWidths: chipIdealWidths,
            moreWidth: moreIdealSize.width,
            availableWidth: available,
            maxRows: maxRows,
            horizontalSpacing: horizontalSpacing,
            minCompressedChipWidth: minCompressedChipWidth
        )

        var frames: [CGRect?] = Array(repeating: nil, count: subviews.count)
        var y: CGFloat = 0
        var lastRowUsed: CGFloat = 0
        var totalHeight: CGFloat = 0

        for (rowIdx, row) in plan.rows.enumerated() {
            var x: CGFloat = 0
            var rowHeight: CGFloat = 0
            let isLastRow = rowIdx == plan.rows.count - 1
            for item in row {
                let size = subviews[item.index].sizeThatFits(ProposedViewSize(width: item.width, height: nil))
                frames[item.index] = CGRect(x: x, y: y, width: item.width, height: size.height)
                x += item.width + horizontalSpacing
                rowHeight = max(rowHeight, size.height)
            }
            if isLastRow {
                lastRowUsed = row.isEmpty ? 0 : x - horizontalSpacing
                let moreW = plan.moreWidth
                let moreX = max(lastRowUsed > 0 ? lastRowUsed + horizontalSpacing : 0, available - moreW)
                frames[moreIndex] = CGRect(x: moreX, y: y, width: moreW, height: moreIdealSize.height)
                rowHeight = max(rowHeight, moreIdealSize.height)
            }
            totalHeight = y + rowHeight
            y += rowHeight + verticalSpacing
        }

        return (CGSize(width: available, height: totalHeight), frames)
    }
}

/// Hidden measurement layout that counts how many candidate project pills fit
/// across `maxRows` rows alongside the trailing More pill using the exact same
/// `MacSidebarProjectPacking` planner as `MacSidebarProjectFlowLayout`.
private struct MacSidebarProjectFitLayout: Layout {
    var maxRows: Int
    var horizontalSpacing: CGFloat
    var minCompressedChipWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let candidateCount = subviews.count - 2
        let chipWidths = (0..<candidateCount).map { subviews[$0].sizeThatFits(.unspecified).width }
        let moreWidth = subviews[candidateCount].sizeThatFits(.unspecified).width
        let plan = MacSidebarProjectPacking.plan(
            chipWidths: chipWidths,
            moreWidth: moreWidth,
            availableWidth: bounds.width,
            maxRows: maxRows,
            horizontalSpacing: horizontalSpacing,
            minCompressedChipWidth: minCompressedChipWidth
        )

        for index in 0...candidateCount {
            subviews[index].place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
        }
        subviews[candidateCount + 1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: CGFloat(plan.fittedCount), height: 1)
        )
    }
}
