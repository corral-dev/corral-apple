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
    var smartRefreshing: Bool = false
    var onSmartRefresh: (() -> Void)? = nil
    private static let projectCandidateLimit = 24
    private static let projectMaxRows = 2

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
        smartCount: Int = 0,
        smartRefreshing: Bool = false,
        onSmartRefresh: (() -> Void)? = nil
    ) {
        self.sessions = sessions
        self._quickFilter = quickFilter
        self._runtimes = runtimes
        self._projects = projects
        self.hostRuntimes = hostRuntimes
        self.smartAvailable = smartAvailable
        self._smartEnabled = smartEnabled
        self.smartCount = smartCount
        self.smartRefreshing = smartRefreshing
        self.onSmartRefresh = onSmartRefresh
        self._choices = State(initialValue: InitialChoicesMemo.shared.initialChoices(for: sessions))
    }

    var body: some View {
        let activeRuntimes = SessionListFiltering.visibleRuntimes(hostRuntimes: hostRuntimes)
        let quickCountText = quickFilter.count(sessions: sessions).formatted()
        VStack(alignment: .leading, spacing: 6 * interfaceScale) {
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
                        if smartRefreshing {
                            ProgressView().controlSize(.mini).scaleEffect(0.65)
                        }
                    } action: {
                        smartEnabled.toggle()
                        if smartEnabled { quickFilter = .all }
                    }
                    .fixedSize()
                    .contextMenu {
                        if let onSmartRefresh {
                            Button("sessions.smart.refresh", action: onSmartRefresh)
                        }
                    }
                    .accessibilityLabel(Text("sessions.filter.smart"))
                    .accessibilityIdentifier("corral.filter.smart")
                } else {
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
                    HStack(spacing: 0) { Divider() }.interfaceFrame(width: 1, height: 16)
                }
                ForEach(activeRuntimes, id: \.self) { runtime in
                    MacQuickFilterButton(selected: runtimes.contains(runtime), sidebar: true, flexibleWidth: true, labelWidth: 18) {
                        if let logo = Palette.runtimeLogoName(runtime.rawValue) {
                            Image(logo)
                                .resizable()
                                .renderingMode(.original)
                                .scaledToFit()
                                .interfaceFrame(width: 17, height: 17)
                                // All assistant logos ship as monochrome light/dark
                                // pairs; the flipped scheme picks the contrasting
                                // variant on the accent fill. No per-assistant cases.
                                .environment(\.colorScheme, logoScheme(selected: runtimes.contains(runtime)))
                        }
                    } action: {
                        SessionListFiltering.toggle(runtime, all: .all, in: &runtimes)
                    }
                    .accessibilityLabel(Text(verbatim: Palette.runtimeDisplayName(runtime.rawValue)))
                    .help(Text(verbatim: Palette.runtimeDisplayName(runtime.rawValue)))
                    .accessibilityIdentifier("corral.filter.runtime." + runtime.rawValue)
                }
            }
            .accessibilityLabel(Text("sessions.filter.runtime"))

            MacSidebarProjectFlowLayout(
                horizontalSpacing: 2 * interfaceScale,
                verticalSpacing: 4 * interfaceScale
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                MacSidebarProjectFitLayout(
                    maxRows: Self.projectMaxRows,
                    horizontalSpacing: 2 * interfaceScale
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
        return MacQuickFilterButton(selected: selected, sidebar: true) {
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
    @State private var labelContentWidth: CGFloat = 0
    @State private var usesCapsuleShape = true
    let selected: Bool
    var sidebar = false
    var flexibleWidth = false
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
        // A borderless native button has less intrinsic padding. Reserve the
        // bordered button's footprint so a selection never shifts its peers.
        .frame(width: flexibleWidth ? nil : reservedSidebarWidth)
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

    private var reservedSidebarWidth: CGFloat? {
        guard sidebar else { return nil }
        let contentWidth = labelWidth.map { $0 * interfaceScale } ?? labelContentWidth
        guard contentWidth > 0 else { return nil }
        // `.controlSize(.small)` capsule bezel adds ~20 pt independent of interfaceScale.
        return contentWidth + 20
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
        let needsLabelWidth = sidebar && labelWidth == nil && !flexibleWidth
        return Button(action: action) {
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
                .fixedSize(horizontal: !flexibleWidth, vertical: false)
                .contentShape(Rectangle())
                .background {
                    if needsLabelWidth {
                        Color.clear
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                                if width > 0, abs(labelContentWidth - width) > 0.5 {
                                    labelContentWidth = width
                                }
                            }
                    }
                }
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

/// Wrapping flow layout for the Mac sidebar 2-row project quick-filter pills
/// and trailing More/summary button.
private struct MacSidebarProjectFlowLayout: Layout {
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrangement(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let naturalWidth = idealSizes.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing
        let available = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        let lastIndex = subviews.count - 1
        for (index, (subview, ideal)) in zip(subviews, idealSizes).enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: min(ideal.width, available), height: nil))
            if x > 0 && x + size.width > available + 0.5 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            let placedX = index == lastIndex ? max(x, available - size.width) : x
            frames.append(CGRect(x: placedX, y: y, width: size.width, height: size.height))
            x = placedX + size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: available, height: y + rowHeight), frames)
    }
}

/// Hidden measurement layout that counts how many candidate project pills fit
/// across `maxRows` rows alongside the trailing More pill using real SwiftUI sizes.
private struct MacSidebarProjectFitLayout: Layout {
    var maxRows: Int
    var horizontalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: 1)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let candidateCount = subviews.count - 2
        let moreWidth = subviews[candidateCount].sizeThatFits(.unspecified).width
        let available = max(0, bounds.width)
        var fitted = 0
        var row = 0
        var x: CGFloat = 0
        let lastRowLimit = max(0, available - moreWidth - horizontalSpacing)

        for index in 0..<candidateCount {
            let chipWidth = min(subviews[index].sizeThatFits(.unspecified).width, available)
            let rowLimit = row == maxRows - 1 ? lastRowLimit : available
            let nextX = x == 0 ? chipWidth : x + horizontalSpacing + chipWidth
            if nextX <= rowLimit + 0.5 {
                fitted += 1
                x = nextX
            } else if row + 1 < maxRows {
                row += 1
                let nextRowLimit = row == maxRows - 1 ? lastRowLimit : available
                if chipWidth <= nextRowLimit + 0.5 {
                    fitted += 1
                    x = chipWidth
                } else {
                    break
                }
            } else {
                break
            }
        }

        for index in 0...candidateCount {
            subviews[index].place(at: bounds.origin, anchor: .topLeading, proposal: .zero)
        }
        subviews[candidateCount + 1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: CGFloat(fitted), height: 1)
        )
    }
}
