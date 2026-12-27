#if os(iOS)
import SwiftUI

/// Compact device/connection subtitle for the native inline navigation
/// principal area: device name with the connection dot/state/route beneath.
/// Same state vocabulary as `ConnectionBanner` (which owns the in-list row
/// presentation); this centered variant carries no spacer so it sits centered
/// in the principal slot. Native back, settings and create actions are
/// untouched.
struct SessionPrincipalHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let deviceName: String
    let state: AppModel.ConnectionState
    var transport: ConnectionTransport?

    var body: some View {
        VStack(spacing: 1) {
            Text(deviceName)
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: Space.sm) {
                Circle()
                    .fill(dotColor)
                    .frame(width: TouchTarget.attentionDot, height: TouchTarget.attentionDot)
                    .accessibilityHidden(true)
                Text(statusLabel)
                    .font(.caption)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if showsProgress {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var showsProgress: Bool {
        switch state {
        case .connecting, .reconnecting: true
        default: false
        }
    }

    private var dotColor: Color {
        switch state {
        case .connected: Palette.attentionWorking
        case .connecting, .reconnecting: Palette.attentionWaiting
        case .failed: Palette.attentionUnread
        case .disconnected: Color.secondary
        }
    }

    private var statusLabel: LocalizedStringKey {
        switch state {
        case .connected:
            switch transport {
            case .local: "connection.connected_local"
            case .p2p: "connection.connected_p2p"
            case .relay: "connection.connected_relay"
            case nil: "connection.connected"
            }
        case .connecting: "connection.connecting"
        case .reconnecting: "connection.reconnecting"
        case .failed: "connection.failed"
        case .disconnected: "connection.disconnected"
        }
    }
}

/// Intrinsic-width runtime chips keep each official logo and name on one line.
/// Horizontal scrolling handles narrow screens and larger text without tiles.
struct SessionRuntimeFilterRow: View {
    @Binding var quickFilter: SessionQuickFilter
    let sessions: [SessionSummary]
    #if DEBUG
    @State private var didInspectQuickFilter = false
    #endif
    @Binding var selected: Set<SessionRuntimeFilter>
    var hostRuntimes: [RuntimeEntry] = []
    var smartAvailable: Bool = false
    @Binding var smartEnabled: Bool
    var smartCount: Int = 0

    var body: some View {
        let activeRuntimes = SessionListFiltering.visibleRuntimes(hostRuntimes: hostRuntimes)
        let quickCountText = quickFilter.count(sessions: sessions).formatted()
        SessionFilterScrollView { viewportWidth in
            AdaptiveFilterRowLayout(
                viewportWidth: viewportWidth,
                dividerIndex: 1,
                dividerGap: 5,
                itemGap: 4,
                minItemWidth: 38,
                maxItemWidth: 50
            ) {
                // Its own dimension, intersected with the assistant choices.
                if smartAvailable {
                    SessionFilterChip(selected: smartEnabled) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("sessions.filter.smart")
                    } action: {
                        smartEnabled.toggle()
                        if smartEnabled { quickFilter = .all }
                    }
                    .accessibilityLabel(Text("sessions.filter.smart"))
                    .accessibilityIdentifier("corral.filter.smart")
                } else {
                    SessionFilterChip(selected: quickFilter != .all) {
                        Text(LocalizedStringKey(quickFilter.titleKey))
                        Text(verbatim: quickCountText)
                            .monospacedDigit()
                            .opacity(0.75)
                    } action: {
                        advanceQuickFilter()
                    }
                    .accessibilityLabel(Text(LocalizedStringKey(quickFilter.titleKey)))
                    .accessibilityValue(Text(verbatim: quickCountText))
                    .accessibilityIdentifier("corral.filter.attention")
                }
                if !activeRuntimes.isEmpty {
                    // HStack gives SwiftUI Divider its vertical-hairline orientation inside a custom Layout.
                    HStack(spacing: 0) { Divider() }
                        .frame(height: 20)
                }
                // No All chip: an empty selection already means every assistant.
                ForEach(activeRuntimes, id: \.self) { option in
                    // Icon only, large enough to tell apart; the name stays for VoiceOver.
                    SessionFilterChip(
                        selected: selected.contains(option),
                        flexibleWidth: true,
                        borderlessWhenUnselected: true
                    ) {
                        if let logo = Palette.runtimeLogoName(option.rawValue) {
                            Image(logo)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: SessionFilterStyle.runtimeIcon, height: SessionFilterStyle.runtimeIcon)
                                .frame(height: SessionFilterStyle.runtimeSlot)
                                .accessibilityHidden(true)
                        } else {
                            Text(verbatim: Palette.runtimeDisplayName(option.rawValue))
                        }
                    } action: {
                        select(option)
                    }
                    .accessibilityLabel(Text(verbatim: Palette.runtimeDisplayName(option.rawValue)))
                }
            }
        }
        .padding(.horizontal, SessionListLayout.rowHorizontal)
        .onChange(of: activeRuntimes, initial: true) { _, available in
            selected.formIntersection(available)
        }
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectSelectedFilters") {
                quickFilter = .attention
                selected = [.codex]
            } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectMultiFilters") {
                selected = [.claude, .codex]
            }
        }
        .task(id: sessions.isEmpty) {
            guard !sessions.isEmpty, !didInspectQuickFilter,
                  ProcessInfo.processInfo.arguments.contains("-CorralInspectQuickFilterCycle") else { return }
            didInspectQuickFilter = true
            for step in 0...3 {
                if step > 0 { advanceQuickFilter() }
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
            }
        }
        #endif
    }

    private func advanceQuickFilter() {
        quickFilter.advance()
        HapticFeedback.shared.emit(.selection)
    }

    private func select(_ value: SessionRuntimeFilter) {
        let previous = selected
        SessionListFiltering.toggle(value, all: .all, in: &selected)
        guard selected != previous else { return }
        HapticFeedback.shared.emit(.selection)
    }

}

/// Project quick-filter row: the stable snapshot choices scroll horizontally
/// while More stays fixed outside the scroller as a 44-point trailing
/// control opening the searchable complete list. A selected no-project
/// choice and all selected out-of-snapshot projects keep visible toggle chips.
struct SessionProjectFilterRow: View {
    @Binding var selected: Set<SessionProjectFilter>
    /// Stable per-host snapshot order from `SessionListFiltering`.
    let choices: [SessionProjectOption]
    /// Selected projects outside the snapshot, in stable path order.
    let selectedOutside: [SessionProjectOption]
    @State private var extraChoices: [SessionProjectOption] = []
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: SessionFilterStyle.moreGap) {
            SessionFilterScrollView {
                HStack(spacing: SessionFilterStyle.chipSpacing) {
                    SessionFilterChip(selected: selected.isEmpty, borderlessWhenUnselected: true) {
                        Text("sessions.filter.all")
                    } action: {
                        select(.all)
                    }
                    .accessibilityLabel(Text("sessions.filter.all"))
                    ForEach(rowOptions, id: \.path) { option in
                        let isSelected = selected.contains(option.path.isEmpty ? .noProject : .project(path: option.path))
                        SessionFilterChip(selected: isSelected, borderlessWhenUnselected: true) {
                            projectChipText(for: option)
                        } action: {
                            select(option.path.isEmpty ? .noProject : .project(path: option.path))
                        }
                        .accessibilityLabel(option.path.isEmpty ? Text("sessions.filter.project.none") : Text(option.label))
                    }
                }
            }
            SessionFilterChip(selected: !selected.isEmpty) {
                summaryLabel
            } action: {
                onMore()
            }
            .layoutPriority(1)
            .accessibilityLabel(Text("sessions.filter.project"))
            .accessibilityValue(summaryLabel.title)
        }
        .padding(.horizontal, SessionListLayout.rowHorizontal)
        .onChange(of: selected, initial: true) { _, _ in rememberSelectedProjects() }
        .onChange(of: selectedOutside) { _, _ in rememberSelectedProjects() }
        #if DEBUG
        .task(id: choices) {
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectLastProjectFilter"),
               let last = choices.last {
                selected = [.project(path: last.path)]
            } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectSelectedFilters"),
                 selected.isEmpty, let first = choices.first {
                selected = [.project(path: first.path)]
            } else if ProcessInfo.processInfo.arguments.contains("-CorralInspectMultiFilters"),
                      selected.isEmpty, choices.count >= 2 {
                selected = Set(choices.prefix(2).map { .project(path: $0.path) })
            }
        }
        #endif
    }

    private var rowOptions: [SessionProjectOption] {
        let visible = Set(choices.map(\.path))
        return choices + extraChoices.filter { !visible.contains($0.path) }
    }

    private var summaryLabel: ProjectFilterSummaryLabel {
        ProjectFilterSummaryLabel(selected: selected, options: rowOptions, maximumNameWidth: 132)
    }

    private func rememberSelectedProjects() {
        var candidates = selectedOutside
        if selected.contains(.noProject) { candidates.append(SessionProjectOption(path: "", label: "")) }
        extraChoices = SessionListFiltering.appendingChoices(current: extraChoices, candidates: candidates)
    }

    @ViewBuilder
    private func projectChipText(for option: SessionProjectOption) -> some View {
        if option.path.isEmpty {
            Text("sessions.filter.project.none")
        } else if option.label == "~" {
            Text("sessions.project.home")
        } else {
            Text(option.label)
        }
    }
    private func select(_ value: SessionProjectFilter) {
        let previous = selected
        SessionListFiltering.toggle(value, all: .all, in: &selected)
        guard selected != previous else { return }
        HapticFeedback.shared.emit(.selection)
    }

}

/// Searchable complete project list behind the More entry: All, every project
/// with sessions on this host (short name plus full path for duplicates),
/// and the no-project bucket when such sessions exist.
struct SessionProjectPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let options: [SessionProjectOption]
    let hasNoProject: Bool
    @Binding var selected: Set<SessionProjectFilter>

    private var visibleOptions: [SessionProjectOption] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return options }
        return options.filter {
            $0.label.lowercased().contains(needle) || $0.path.lowercased().contains(needle)
        }
    }

    private var showNoProject: Bool {
        guard hasNoProject else { return false }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let label = String(localized: String.LocalizationValue("sessions.filter.project.none"))
        return label.lowercased().contains(needle)
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    select(.all)
                } label: {
                    pickerRow(
                        title: Text("sessions.filter.all"),
                        detail: nil,
                        isSelected: selected.isEmpty
                    )
                }
                .listRowBackground(Palette.elevatedCanvas)
                ForEach(visibleOptions, id: \.path) { option in
                    Button {
                        select(.project(path: option.path))
                    } label: {
                        pickerRow(
                            title: option.label == "~"
                                ? Text("sessions.project.home")
                                : Text(option.label),
                            detail: option.path,
                            isSelected: selected.contains(.project(path: option.path))
                        )
                    }
                    .listRowBackground(Palette.elevatedCanvas)
                }
                if showNoProject {
                    Button {
                        select(.noProject)
                    } label: {
                        pickerRow(
                            title: Text("sessions.filter.project.none"),
                            detail: nil,
                            isSelected: selected.contains(.noProject)
                        )
                    }
                    .listRowBackground(Palette.elevatedCanvas)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Palette.pageCanvas)
            .searchable(text: $query, prompt: Text("sessions.filter.project.search"))
            .navigationTitle("sessions.filter.project.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .corralTrailing) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) { dismiss() }
                            .tint(.primary)
                    } else {
                        Button("action.done") { dismiss() }
                            .tint(.primary)
                    }
                }
            }
        }
        .tint(Palette.accent)
    }

    private func select(_ value: SessionProjectFilter) {
        let previous = selected
        SessionListFiltering.toggle(value, all: .all, in: &selected)
        guard selected != previous else { return }
        HapticFeedback.shared.emit(.selection)
    }

    private func pickerRow(
        title: Text,
        detail: String?,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: Space.sm) {
            VStack(alignment: .leading, spacing: Space.xs) {
                title
                    .font(.body)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(Typography.sessionPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: Space.sm)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: TouchTarget.minimum)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private nonisolated struct SessionFilterEdgeOverflow: Equatable, Sendable {
    let leading: Bool
    let trailing: Bool
}

/// Fade only edges with offscreen content. The alpha mask also confines chips
/// to the viewport, so page padding belongs outside this view in both rows.
private struct SessionFilterScrollView<Content: View>: View {
    @Namespace private var coordinateSpace
    @State private var edgeOverflow = SessionFilterEdgeOverflow(leading: false, trailing: false)
    @State private var viewportWidth: CGFloat = 0
    @ViewBuilder let content: (CGFloat) -> Content

    init(@ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.content = content
    }

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = { _ in content() }
    }

    var body: some View {
        let space = coordinateSpace
        let currentWidth = viewportWidth
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                content(viewportWidth)
                    .onGeometryChange(for: SessionFilterEdgeOverflow.self) { geometry in
                        let frame = geometry.frame(in: .named(space))
                        return SessionFilterEdgeOverflow(
                            leading: frame.minX < -0.5,
                            trailing: frame.maxX > currentWidth + 0.5
                        )
                    } action: { overflow in
                        edgeOverflow = overflow
                    }
                    .id("filter-content")
            }
            .coordinateSpace(name: space)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                viewportWidth = width
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [edgeOverflow.leading ? .clear : .white, .white],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: SessionFilterStyle.edgeFadeWidth)
                    Rectangle().fill(.white)
                    LinearGradient(
                        colors: [.white, edgeOverflow.trailing ? .clear : .white],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: SessionFilterStyle.edgeFadeWidth)
                }
            }
            #if DEBUG
            .task {
                // Inspect the same installed app at scroll boundaries without a
                // second test app. These launch options do not exist in Release.
                let arguments = ProcessInfo.processInfo.arguments
                let anchor: UnitPoint
                if arguments.contains("-CorralInspectFilterEnd") {
                    anchor = .trailing
                } else if arguments.contains("-CorralInspectFilterMiddle") {
                    anchor = .center
                } else {
                    return
                }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                proxy.scrollTo("filter-content", anchor: anchor)
            }
            #endif
        }
        .fixedSize(horizontal: false, vertical: true)
    }

}

/// Native capsule buttons distinguish selection with a quiet accent tint.
/// Secondary rows (e.g. project quick filters) can opt into borderless unselected
/// labels so stacked filter bars remain visually light while keeping 44pt targets.
private struct SessionFilterChip<Content: View>: View {
    let selected: Bool
    var flexibleWidth = false
    var borderlessWhenUnselected = false
    @ViewBuilder let content: () -> Content
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if borderlessWhenUnselected && !selected {
            Button(action: action) {
                HStack(spacing: SessionFilterStyle.chipContentSpacing) {
                    content()
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: !flexibleWidth, vertical: false)
                .padding(.horizontal, 8)
                .frame(minWidth: flexibleWidth ? nil : 20, maxWidth: flexibleWidth ? .infinity : nil, minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .frame(maxWidth: flexibleWidth ? .infinity : nil)
            .frame(minHeight: TouchTarget.minimum)
        } else {
            button
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(selected ? Palette.accent : Color.secondary)
                .frame(maxWidth: flexibleWidth ? .infinity : nil)
                .frame(minHeight: TouchTarget.minimum)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: SessionFilterStyle.chipContentSpacing) {
                content()
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(selected ? Palette.accent : Palette.inkSecondary)
            .lineLimit(1)
            .fixedSize(horizontal: !flexibleWidth, vertical: false)
            .frame(minWidth: flexibleWidth ? nil : 20, maxWidth: flexibleWidth ? .infinity : nil, minHeight: 24)
            .contentShape(Rectangle())
        }
    }
}

/// Both filter rows share the same compact chip geometry and typography.
private enum SessionFilterStyle {
    static let chipSpacing: CGFloat = 5
    static let chipContentSpacing: CGFloat = 4
    static let moreGap: CGFloat = 4
    static let edgeFadeWidth: CGFloat = 24
    /// Assistant chips are icon-only (owner request 2026-10-11; 6-runtime compact fit 2026-11-22).
    static let runtimeIcon: CGFloat = 19
    static let runtimeSlot: CGFloat = 22
}

#endif
