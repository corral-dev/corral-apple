import AppKit
import SwiftUI

/// Flat sessions with quick filters, independent pins and calendar sections.
/// Split membership is a row marker; the host still owns split restoration.
struct MacSidebar: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(AppModel.self) private var appModel
    @Environment(MacWorkspace.self) private var workspace
    @Environment(MacCommandCenter.self) private var commands
    let feed: HostSessionFeed
    var workflowFeed: HostWorkflowFeed? = nil
    var onNewSession: () -> Void
    var onPair: () -> Void

    @State private var filter = ""
    @State private var sectionExpansion = SessionSectionExpansion()
    @State private var quickFilter: SessionQuickFilter = .all
    @AppStorage("sessions.smartlist.enabled") private var smartEnabled: Bool = false
    @State private var smartListFeed: HostSmartListFeed?
    @State private var expandedSmartGroupFullIDs: Set<String> = []
    private static let smartGroupPreviewLimit = 3
    private static let smartDefaultExpandedGroupCount = 4
    @State private var runtimeFilter: Set<SessionRuntimeFilter> = []
    @State private var projectFilter: Set<SessionProjectFilter> = []
    @State private var orderBox = OrderBox()
    @State private var clock = SessionClock()
    @State private var selectedKeys: Set<String> = []
    @State private var sectionDock = MacSidebarSectionDockState()
    @State private var sessionListWidth: CGFloat = 0
    @State private var revealedPulseKey: String?
    @State private var revealedPulseSerial = 0
    @State private var hoverPreview = MacSessionHoverPreviewController()
    @State private var pendingRevealSerial: Int?
    @State private var acknowledgedRevealSerial = 0
    @State private var revealGuardUntil: Date?
    #if DEBUG
    @State private var didInspectDeleteConfirmation = false
    @State private var inspectionTick = 0
    @FocusState private var inspectionFocused: Bool
    #endif

    /// Non-observed holder: first-seen order, cached structure, and pending
    /// cold-open serial must update during rendering/selection without
    /// triggering another render pass.
    private final class OrderBox {
        var order = DesktopSidebarProjection.StableOrder()
        let projection = DesktopSidebarProjection.Cache()
        var cachedStructureBuild = -1
        var cachedStructureExpanded: Set<String> = []
        var cachedStructure: [StructureEntry] = []
        var cachedVisibleBuild = -1
        var cachedVisibleExpanded: Set<String> = []
        var cachedVisibleKeys: Set<String> = []
        var liveVisibleKeys: Set<String> = []
        var liveSelectedKeys: Set<String> = []
        var pendingOpenSerial = 0
    }

    private static let tracksSelectionDebugKeys: Bool = {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-CorralInspectSearchNavigation")
            || args.contains("-CorralInspectPaneSelection")
    }()

    private var sessions: [SessionSummary] { feed.listStore.windowSessions }
    private var focusedSession: SessionSummary? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return feed.listStore.session(for: key)
    }
    private var effectiveHostRuntimes: [RuntimeEntry] {
        feed.listStore.installedRuntimes ?? workspace.runtimes
    }
    /// Text search uses the same host-catalog hits as the iPhone. The ordinary
    /// 80-row display window is only the immediate/local fallback, not the
    /// boundary of what the user can find.
    private var searchScopedSessions: [SessionSummary] {
        if filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return sessions }
        return feed.listStore.filteredSessions
    }
    private var filteredSessions: [SessionSummary] {
        quickFilter.apply(sessions: searchScopedSessions, runtimes: runtimeFilter, projects: projectFilter)
    }
    private func updateFilter(_ query: String) {
        filter = query
        feed.listStore.searchQuery = query
        feed.scheduleRemoteSearch(query)
    }
    private var smartAvailable: Bool {
        appModel.isConnected(to: feed.host) && appModel.hostCapabilities.hasSmartlistPlugin
    }
    private var isSmartModeActive: Bool {
        smartAvailable && smartEnabled && filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var smartActivationKey: String {
        let clientToken = appModel.client.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        return "\(feed.host.hostID)|\(appModel.connectedHostID ?? "")|\(clientToken)|\(smartAvailable)|\(smartEnabled)"
    }
    private var hasActiveScope: Bool {
        !filter.isEmpty || quickFilter != .all || !runtimeFilter.isEmpty || !projectFilter.isEmpty
    }

    var body: some View {
        content
            .modifier(MacZoomContent())
            .task { await clock.run() }
            .task(id: smartActivationKey) {
                guard smartAvailable && smartEnabled else {
                    smartListFeed?.deactivate()
                    if !smartAvailable { smartListFeed = nil }
                    return
                }
                let activeFeed: HostSmartListFeed
                if let existing = smartListFeed, existing.host.hostID == feed.host.hostID {
                    activeFeed = existing
                } else {
                    smartListFeed?.deactivate()
                    let created = HostSmartListFeed(host: feed.host)
                    smartListFeed = created
                    activeFeed = created
                }
                await activeFeed.activate(appModel: appModel)
            }
            .task {
                  feed.listStore.refreshCalendar()
                #if DEBUG
                  if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebarSearch") {
                      await inspectSidebarSearch()
                      return
                  }
                  if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                      filter = "__corral_navigation_conflicting_filter__"
                      quickFilter = .attention
                  }
                  if ProcessInfo.processInfo.arguments.contains("-CorralInspectPaneSelection") {
                      await inspectPaneSelection()
                      return
                  }
                  if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebarClickSwitch") {
                      await inspectSidebarClickSwitch()
                      return
                  }
                await MacScrollbarInspection.runIfRequested()
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectDateDisclosures") {
                    await inspectDateDisclosures()
                }
                  if ProcessInfo.processInfo.arguments.contains("-CorralInspectSessionMultiSelection") {
                      await inspectSessionMultiSelection()
                      return
                  }
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebarGeometry") {
                    for _ in 0..<10 {
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        recordSidebarGeometry()
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectCollapsedDates") {
                    try? await Task.sleep(for: .seconds(3))
                    let sections = DesktopSidebarProjection.sections(
                        sessions: filteredSessions, layout: sidebarLayout, filter: filter, order: &orderBox.order
                    )
                    for section in sections { expansion(for: section).wrappedValue = false }
                }
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebarSelection") {
                    for tick in 0..<12 {
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        inspectionFocused = tick.isMultiple(of: 2)
                        try? await Task.sleep(for: .milliseconds(300))
                        let window = NSApp.windows.first { $0.title == "Corral" }
                        let evidence: [String: Any] = [
                            "tick": tick,
                            "focusRequested": inspectionFocused,
                            "tableFirstResponder": window?.firstResponder is NSTableView,
                            "keyWindow": window?.isKeyWindow == true,
                            "selected": Array(selectedKeys).sorted(),
                        ]
                        if let data = try? JSONSerialization.data(withJSONObject: evidence) {
                            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-sidebar-selection.json"), options: .atomic)
                        }
                    }
                    return
                }
                guard ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebar") else { return }
                // Local projection only; host groups and user input stay intact.
                for tick in 1...24 {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    inspectionTick = tick
                }
                #endif
            }
            .onChange(of: hasActiveScope) { _, active in
                if !active { sectionExpansion.clearFiltered() }
            }
            .onChange(of: feed.host.id) { _, _ in
                updateFilter("")
                quickFilter = .all
                runtimeFilter.removeAll()
                projectFilter.removeAll()
                sectionExpansion.resetAll()
                selectedKeys.removeAll()
            }
            .background {
                MacSidebarFocusBridge(
                    selectedKeys: $selectedKeys,
                    visibleKeys: { orderBox.liveVisibleKeys.isEmpty ? visibleKeys : orderBox.liveVisibleKeys }
                )
            }
            .onChange(of: visibleKeys) { _, _ in
                let next = keepingCurrentSession(selectedKeys)
                if selectedKeys != next { selectedKeys = next }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if feed.isLoading && sessions.isEmpty || (feed.loadError != nil && sessions.isEmpty) {
                    sidebarFooter
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: onNewSession) {
                        Label("sessions.new", systemImage: "square.and.pencil")
                    }
                    .help(Text("sessions.new"))
                    .disabled(!canCreate)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if feed.isLoading && sessions.isEmpty {
            ProgressView().interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = feed.loadError, sessions.isEmpty {
            ContentUnavailableView {
                Label("sessions.load_failed.title", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: error)
            } actions: {
                Button("action.retry") { Task { await feed.reconnect() } }
            }
        } else {
            list
        }
    }

    private var sidebarFooter: some View {
        VStack(spacing: Space.sm * interfaceScale) {
            if selectedKeys.count > 1 || workspace.batch.isRunning {
                HStack(spacing: Space.sm * interfaceScale) {
                    if workspace.batch.isRunning {
                        ProgressView().controlSize(.small)
                        Text("mac.sessions.progress \(workspace.batch.completed) \(workspace.batch.total)")
                    } else {
                        Text("mac.sessions.selected \(selectedKeys.count)")
                    }
                    Spacer(minLength: 0)
                    Menu {
                        sessionMenu(selectedSessions)
                    } label: {
                        Label("mac.sessions.actions", systemImage: "ellipsis.circle")
                    }
                    .fixedSize()
                    .accessibilityIdentifier("corral.session.selection-actions")
                    .disabled(workspace.batch.isRunning)
                    Button { clearBatchSelection() } label: {
                        Label("mac.sessions.clear_selection", systemImage: "xmark")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(Text("mac.sessions.clear_selection"))
                }
                .interfaceFont(.system(size: 12))
                Divider()
            }
            HStack(spacing: Space.sm * interfaceScale) {
                MachineSwitcher(onPair: onPair)
                Spacer(minLength: 0)
                Button {
                    commands.openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .interfaceFont(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 28 * interfaceScale, height: 28 * interfaceScale)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(Text("mac.settings.open"))
                .accessibilityLabel(Text("mac.settings.open"))
            }
        }
        .modifier(MacZoomContent())
        .interfacePadding(.horizontal, Space.md)
        .interfacePadding(.vertical, 12)
    }

    private var sidebarLayout: DesktopLayout {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebar") {
            let keys = Array(sessions.prefix(4).map(\.key))
            guard keys.count == 4 else { return .empty }
            switch inspectionTick % 4 {
            case 1:
                return DesktopLayout(revision: 0, groups: [
                    DesktopGroup(id: "sidebar-inspection", name: "Sidebar inspection", members: Array(keys.prefix(2)))
                ], pinnedSessions: [:])
            case 2:
                return DesktopLayout(revision: 0, groups: [
                    DesktopGroup(id: "sidebar-inspection", name: "Sidebar inspection", members: Array(keys.suffix(3)))
                ], pinnedSessions: [:])
            case 3:
                return DesktopLayout(revision: 0, groups: [
                    DesktopGroup(id: "sidebar-inspection", name: "Sidebar inspection", members: keys, collapsed: true)
                ], pinnedSessions: [:])
            default: return .empty
            }
        }
        #endif
        return workspace.layout
    }

    private var list: some View {
        let listWidth = sessionListWidth
        let sections = sidebarSections
        let expanded = Set(sections.filter { expansion(for: $0).wrappedValue }.map(\.id))
        let visible = orderBox.projection.visibleKeys(expanding: expanded)
        let _ = {
            orderBox.liveVisibleKeys = visible
            orderBox.liveSelectedKeys = selectedKeys
        }()
        return ScrollViewReader { proxy in
        VStack(spacing: 0) {
        MacSidebarHeaderContainer {
            VStack(spacing: Space.sm * interfaceScale) {
                MacSidebarSearchField(
                    text: Binding(get: { filter }, set: updateFilter),
                    prompt: String(localized: "mac.sidebar.filter"),
                    onSubmit: {
                        let candidate = selectedKeys.first(where: { visible.contains($0) }) ?? visible.first
                        guard let key = candidate else { return }
                        selectedKeys = [key]
                        workspace.open(key, sessions: sessions, takeKeys: true)
                    }
                )
                .frame(height: 28 * interfaceScale)
                MacSidebarFilters(
                    sessions: sessions,
                    quickFilter: $quickFilter,
                    runtimes: $runtimeFilter,
                    projects: $projectFilter,
                    hostRuntimes: effectiveHostRuntimes,
                    smartAvailable: smartAvailable,
                    smartEnabled: $smartEnabled,
                    smartCount: smartListFeed?.snapshot?.groups.count ?? 0,
                    smartRefreshing: smartListFeed?.isRefreshing ?? false,
                    onSmartRefresh: {
                        Task { await smartListFeed?.manualRefresh(force: true) }
                    }
                )
                .id(feed.host.id)
            }
            .interfacePadding(.horizontal, Space.md)
            .interfacePadding(.top, 4)
            .interfacePadding(.bottom, 8)
        }
        Divider()
            .opacity(0.55)
        if isSmartModeActive, let smartFeed = smartListFeed, smartFeed.errorMessage != nil {
            smartStatusBanner(feed: smartFeed)
        }
        List(selection: selectionBinding(for: sections, expanded: expanded)) {
            ForEach(sections) { section in
                let displayItems = visibleItems(for: section)
                let hiddenCount = section.items.count - displayItems.count
                let isShowingAll = expandedSmartGroupFullIDs.contains(section.id)
                Section(isExpanded: expansion(for: section, in: sections)) {
                    ForEach(displayItems, id: \.session.key) { item in
                        itemView(item)
                    }
                    if case .smartGroup = section.kind, section.items.count > Self.smartGroupPreviewLimit, !hasActiveScope, (hiddenCount > 0 || isShowingAll) {
                        HStack(spacing: 4 * interfaceScale) {
                            Image(systemName: isShowingAll ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9 * interfaceScale, weight: .semibold))
                            if isShowingAll {
                                Text("sessions.smart.show_less")
                            } else {
                                Text(String(format: String(localized: "sessions.smart.show_more"), hiddenCount))
                            }
                        }
                        .font(.system(size: 11 * interfaceScale, weight: .medium))
                        .foregroundStyle(Palette.inkSecondary)
                        .padding(.vertical, 4 * interfaceScale)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isShowingAll {
                                expandedSmartGroupFullIDs.remove(section.id)
                            } else {
                                expandedSmartGroupFullIDs.insert(section.id)
                            }
                        }
                        .selectionDisabled(true)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 2, trailing: 10))
                    }
                } header: {
                    MacSidebarInlineSectionHeader(
                        title: title(for: section),
                        count: section.items.count,
                        interfaceScale: interfaceScale,
                        style: headerStyle(for: section),
                        separatorListWidth: isSmartModeActive && section.id != sections.first?.id ? listWidth : nil,
                        action: { toggleSection(section) }
                    )
                    .help(sectionHelp(for: section))
                    .contextMenu {
                        if isSmartModeActive {
                            Button("sessions.smart.refresh") {
                                Task { await smartListFeed?.manualRefresh(force: true) }
                            }
                        }
                    }
                    .accessibilityIdentifier("corral.date-section.\(section.id)")
                }
            }
        }
        .listStyle(.sidebar)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            sessionListWidth = width
        }
        .onDisappear {
            hoverPreview.tearDown()
            smartListFeed?.deactivate()
        }
        .background(
            MacSidebarSectionDockBridge(
                state: sectionDock,
                descriptors: sections.map {
                    let displayed = visibleItems(for: $0)
                    return .init(
                        id: $0.id,
                        isPinned: $0.kind == .pinned,
                        isToday: $0.kind == .bucket(.today),
                        isExpanded: expanded.contains($0.id),
                        itemCount: $0.items.count,
                        displayItemKeys: displayed.map(\.session.key)
                    )
                },
                rowHeight: MacSidebarSectionDockStack.baseRowHeight * interfaceScale,
                focusedSessionKey: focusedSession?.key,
                hasFocusedSession: focusedSession != nil
            )
        )
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                MacSidebarSectionDockStack(
                    edge: .top,
                    sections: dockedSections(for: sectionDock.topIDs, from: sections),
                    title: title(for:),
                    interfaceScale: interfaceScale,
                    onJump: jumpToSection(_:)
                )
                if let active = focusedSession, sectionDock.focusedVisibility == .above {
                    MacSidebarLocatePill(
                        session: active,
                        visibility: .above,
                        interfaceScale: interfaceScale,
                        action: locateCurrentSession
                    )
                    .padding(.top, 8 * interfaceScale)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(MacMotion.state, value: sectionDock.focusedVisibility)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                if let active = focusedSession,
                   sectionDock.focusedVisibility == .below || sectionDock.focusedVisibility == .hidden {
                    MacSidebarLocatePill(
                        session: active,
                        visibility: sectionDock.focusedVisibility,
                        interfaceScale: interfaceScale,
                        action: locateCurrentSession
                    )
                    .padding(.bottom, 10 * interfaceScale)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                MacSidebarSectionDockStack(
                    edge: .bottom,
                    sections: dockedSections(for: sectionDock.bottomIDs, from: sections),
                    title: title(for:),
                    interfaceScale: interfaceScale,
                    onJump: jumpToSection(_:)
                )
            }
            .animation(MacMotion.state, value: sectionDock.focusedVisibility)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
        .overlay {
            if sections.isEmpty && hasActiveScope {
                ContentUnavailableView {
                    Label("mac.sidebar.empty_filtered.title", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    VStack(spacing: Space.xs * interfaceScale) {
                        Button("mac.sidebar.empty_filtered.clear") {
                            updateFilter("")
                            quickFilter = .all
                            runtimeFilter.removeAll()
                            projectFilter.removeAll()
                        }
                        .buttonStyle(.bordered)
                        .tint(.primary)
                        if !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("mac.sidebar.empty_filtered.search_all") {
                                commands.searchRequest += 1
                            }
                            .buttonStyle(.borderless)
                            .interfaceFont(.caption)
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .contextMenu(forSelectionType: String.self) { keys in
            sessionMenu(orderedSessions(for: keys))
        }
        .onDeleteCommand(perform: canCreate && !workspace.batch.isRunning && !selectedKeys.isEmpty ? {
            workspace.requestDelete(selectedSessions)
        } : nil)
        // Session ▸ Open in Split (⌘D) acts on this selection.
        .onChange(of: selectedKeys, initial: true) { _, keys in
            orderBox.liveSelectedKeys = keys
            let next = keys.count == 1 ? keys.first : nil
            if commands.sidebarSelection != next {
                DispatchQueue.main.async {
                    if commands.sidebarSelection != next { commands.sidebarSelection = next }
                }
            }
        }
        .environment(\.defaultMinListRowHeight, MacSidebarMetrics.compactRowHeight * interfaceScale)
        .environment(\.defaultMinListHeaderHeight, (isSmartModeActive ? MacSidebarMetrics.smartSectionHeight : MacSidebarMetrics.sectionHeight) * interfaceScale)
        // Keep scrolling rows legible beneath the native search and machine bars.
        .scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
        #if DEBUG
        .focused($inspectionFocused)
        #endif
        .focusEffectDisabled()
        .task(id: pendingRevealSerial) {
            let serial = workspace.navigation.host.revealSerial
            guard pendingRevealSerial == serial,
                  let key = workspace.navigation.host.revealKey, visibleKeys.contains(key) else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            selectedKeys = [key]
            proxy.scrollTo(key, anchor: .center)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard pendingRevealSerial == serial,
                      workspace.navigation.host.revealSerial == serial else { return }
                // A destination that never mounts must not keep swallowing
                // native selection callbacks.
                pendingRevealSerial = nil
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                Task { @MainActor in
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard workspace.navigation.host.revealKey == key else { break }
                    recordNavigationReveal(key)
                }
                }
            }
            #endif
        }
        }
        .onChange(of: workspace.navigation.host.revealSerial, initial: true) { _, _ in
            let serial = workspace.navigation.host.revealSerial
            acknowledgedRevealSerial = serial
            revealGuardUntil = Date().addingTimeInterval(0.6)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                workspace.navigation.host.inspectionEvents.append("reveal observer: \(workspace.navigation.host.revealKey ?? "nil")")
            }
            #endif
            guard workspace.navigation.host.revealKey != nil else { return }
            pendingRevealSerial = serial
            guard let key = revealNavigationTarget() else { pendingRevealSerial = nil; return }
            selectedKeys = [key]
        }
        }
    }

    private func revealNavigationTarget() -> String? {
        guard let key = workspace.navigation.host.revealKey,
              let session = feed.listStore.session(for: key) else { return nil }
        if !DesktopSidebarProjection.matches(session, filter: filter) { updateFilter("") }
        if SessionListFiltering.apply(sessions: [session], runtimes: runtimeFilter,
                                      projects: [], attentionOnly: false).isEmpty { runtimeFilter = [] }
        if SessionListFiltering.apply(sessions: [session], runtimes: [],
                                      projects: projectFilter, attentionOnly: false).isEmpty { projectFilter = [] }
        if quickFilter.apply(sessions: [session]).isEmpty { quickFilter = .all }
        guard let section = sidebarSections.first(where: { $0.items.contains { $0.session.key == key } }) else { return nil }
        sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: hasActiveScope)
        if case .smartGroup = section.kind,
           !visibleItems(for: section).contains(where: { $0.session.key == key }) {
            expandedSmartGroupFullIDs.insert(section.id)
        }
        return key
    }

    private func locateCurrentSession() {
        guard let session = focusedSession else { return }
        let key = session.key
        var needsLayoutTick = false

        if !DesktopSidebarProjection.matches(session, filter: filter) {
            updateFilter("")
            needsLayoutTick = true
        }
        if SessionListFiltering.apply(sessions: [session], runtimes: runtimeFilter,
                                      projects: [], attentionOnly: false).isEmpty {
            runtimeFilter = []
            needsLayoutTick = true
        }
        if SessionListFiltering.apply(sessions: [session], runtimes: [],
                                      projects: projectFilter, attentionOnly: false).isEmpty {
            projectFilter = []
            needsLayoutTick = true
        }
        if quickFilter.apply(sessions: [session]).isEmpty {
            quickFilter = .all
            needsLayoutTick = true
        }

        let targetSections = sidebarSections
        if let section = targetSections.first(where: { $0.items.contains { $0.session.key == key } }) {
            if !expansion(for: section, in: targetSections).wrappedValue {
                sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: hasActiveScope)
                needsLayoutTick = true
            }
            if case .smartGroup = section.kind,
               !visibleItems(for: section).contains(where: { $0.session.key == key }) {
                expandedSmartGroupFullIDs.insert(section.id)
                needsLayoutTick = true
            }
        }

        selectedKeys = [key]
        revealedPulseKey = key
        revealedPulseSerial &+= 1

        if needsLayoutTick {
            sectionDock.pendingSessionScrollKey = key
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                sectionDock.scrollToSession(key)
            }
        } else {
            sectionDock.scrollToSession(key)
        }
    }

    #if DEBUG
    /// Drives the real sidebar binding and host metadata search without pointer
    /// input. The expected session must start outside the ordinary host window
    /// to reproduce the owner-reported miss; the report keeps that distinction.
    private func inspectSidebarSearch() async {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["CORRAL_INSPECTION_SIDEBAR_SEARCH_OUTPUT"],
              let query = environment["CORRAL_INSPECTION_SEARCH"],
              let expected = environment["CORRAL_INSPECTION_SESSION_KEY"] else { return }
        for _ in 0..<100 where sessions.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let original = filter
        let originalExpansion = sectionExpansion
        let outsideInitialWindow = !sessions.contains { $0.key == expected }
        updateFilter(query)
        var found = false
        for _ in 0..<100 {
            if filteredSessions.contains(where: { $0.key == expected }) {
                found = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Search deliberately does not auto-expand date groups in production.
        // Expand only this inspection's target section so the capture proves
        // the mounted row as well as the model hit.
        let targetSection = sidebarSections.first { $0.items.contains { $0.session.key == expected } }
        if let targetSection { sectionExpansion.setExpanded(true, for: targetSection.id, hasActiveScope: true) }
        let rowVisible = visibleKeys.contains(expected)
        let report: [String: Any] = [
            "query": query,
            "expected": expected,
            "outsideInitialWindow": outsideInitialWindow,
            "found": found,
            "rowVisible": rowVisible,
            "section": targetSection?.id ?? "",
            "matchingKeys": filteredSessions.map(\.key),
            "passed": outsideInitialWindow && found && rowVisible,
        ]
        let url = URL(fileURLWithPath: output)
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: url, options: .atomic)
        // Leave the result mounted for a fresh window capture. The harness
        // creates this sentinel after capture; filter state is then restored.
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: output + ".capture-done") { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        updateFilter(original)
        sectionExpansion = originalExpansion
    }

    private func recordNavigationReveal(_ key: String) {
        func marker(_ view: NSView) -> NativeSidebarSelection.SelectionAppearanceView? {
            if let found = view as? NativeSidebarSelection.SelectionAppearanceView, found.debugKey == key {
                return found
            }
            return view.subviews.lazy.compactMap(marker).first
        }
        let root = NSApp.windows.first(where: { $0.title == "Corral" })?.contentView
        let state = root.flatMap(marker)?.debugRowState()
        workspace.navigation.host.inspectionSidebarKey = key
        workspace.navigation.host.inspectionSidebar = [
            "membership": sessions.contains { $0.key == key },
            "expanded": visibleKeys.contains(key),
            "selected": selectedKeys == [key],
            "nativeSelected": state?.selected == true,
            "rowVisible": state?.visible == true,
            "conflictingFiltersCleared": filter.isEmpty && quickFilter == .all,
        ]
    }
    #endif

    /// Titles, previews, timestamps and attention update in place. Selection
    /// and disclosure state are owned outside the native list lifetime.
    private enum StructureEntry: Hashable {
        case section(String)
        case session(String)
    }

    private func listStructure(_ sections: [DesktopSidebarProjection.Section],
                               expanded: Set<String>? = nil) -> [StructureEntry] {
        let expandedIDs = expanded ?? Set(sections.filter { expansion(for: $0).wrappedValue }.map(\.id))
        if orderBox.cachedStructureBuild == orderBox.projection.buildCount,
           orderBox.cachedStructureExpanded == expandedIDs {
            return orderBox.cachedStructure
        }
        var entries: [StructureEntry] = []
        entries.reserveCapacity(sections.count + orderBox.liveVisibleKeys.count)
        for section in sections {
            entries.append(.section(section.id))
            if expandedIDs.contains(section.id) {
                for item in section.items {
                    entries.append(.session(item.session.key))
                }
            }
        }
        orderBox.cachedStructureBuild = orderBox.projection.buildCount
        orderBox.cachedStructureExpanded = expandedIDs
        orderBox.cachedStructure = entries
        return entries
    }

    // MARK: - Rows

    private func itemView(_ item: DesktopSidebarProjection.Item) -> some View {
        sessionRow(item.session, split: item.split)
    }

    private func sessionRow(_ session: SessionSummary, split: DesktopGroup?) -> some View {
        let isRowSelected = selectedKeys.contains(session.key)
        let box = orderBox
        let attachedWorkflow = workflowFeed?.primaryWorkflow(forSessionRef: session.key)
        hoverPreview.hostIDProvider = { feed.host.hostID }
        hoverPreview.clientProvider = { appModel.client }
        let hoverItem = MacSessionHoverItem(
            session: session,
            attachedWorkflow: attachedWorkflow,
            interfaceScale: interfaceScale
        )
        return MacSessionRow(
            session: session,
            splitHelp: split.map(splitHelp),
            attachedWorkflow: attachedWorkflow,
            isSelected: isRowSelected,
            interfaceScale: interfaceScale,
            rowSize: rowSize,
            clock: clock
        )
            .equatable()
            .modifier(MacSessionRevealPulse(
                isPulsing: revealedPulseKey == session.key,
                pulseSerial: revealedPulseSerial,
                interfaceScale: interfaceScale
            ))
            .contentShape(.interaction, Rectangle())
            .background(MacSessionRowHoverAnchor(item: hoverItem, controller: hoverPreview))
            // Opt in on the mounted cell, including the empty space within its content.
            .allowsWindowActivationEvents(true)
            .listRowInsets(.vertical, 0)
            .listRowSeparator(.visible, edges: .bottom)
            .listRowSeparatorTint(Color(nsColor: .separatorColor).opacity(0.5), edges: .bottom)
            .background(NativeSidebarSelection(
                revealSerial: workspace.navigation.host.revealKey == session.key ? pendingRevealSerial : nil,
                isSelected: isRowSelected,
                onReveal: {
                    guard workspace.navigation.host.revealKey == session.key else { return }
                    selectedKeys = [session.key]
                    pendingRevealSerial = nil
                },
                selectedState: {
                    guard box.liveVisibleKeys.contains(session.key) else { return nil }
                    return box.liveSelectedKeys.contains(session.key)
                },
                debugKey: Self.tracksSelectionDebugKeys ? session.key : nil))
            .tag(session.key)
            .onAppear { feed.listStore.rememberOpened(session) }
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-CorralInspectDeleteConfirmation"),
                      ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"] == session.key,
                      !didInspectDeleteConfirmation else { return }
                didInspectDeleteConfirmation = true
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                workspace.requestDelete([session])
            }
            #endif
    }

    /// Per split row: look members up by key. Filtering the whole window list
    /// here cost every sidebar update rows × sessions (2026-10-25 profile).
    private func splitHelp(_ split: DesktopGroup) -> String {
        let members = split.members.compactMap { feed.listStore.session(for: $0) }
            .filter(ActiveRuntimeVisibility.isListVisible)
        let path = split.project.isEmpty ? (members.first?.cwd ?? "") : split.project
        return ([String(localized: "mac.group.split"), path]
            + members.map { SessionPresentation.displayTitle(for: $0) })
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }


    // MARK: - Menus

    @ViewBuilder
    private func sessionMenu(_ targets: [SessionSummary]) -> some View {
        if targets.count == 1, let session = targets.first {
            MacSessionMenuItems(session: session)
        } else if targets.count > 1 {
            MacBatchSessionMenuItems(targets: targets, canMutate: canCreate) { action, items in
                perform(action, on: items)
            }
        }
    }

    private func perform(_ action: MacSessionBatch.Action, on targets: [SessionSummary]) {
        guard canCreate else { return }
        workspace.performBatchAction(action, on: targets) { key in
            targets.first(where: { $0.key == key }).map { SessionPresentation.displayTitle(for: $0) } ?? key
        }
    }

    // MARK: - Selection and expansion

    private var sidebarSections: [DesktopSidebarProjection.Section] {
        if isSmartModeActive {
            let scoped = SessionListFiltering.apply(
                sessions: sessions,
                runtimes: runtimeFilter,
                projects: projectFilter
            )
            return DesktopSidebarProjection.smartSections(
                snapshot: smartListFeed?.snapshot,
                sessions: scoped,
                layout: sidebarLayout,
                allowEmbeddedFallback: !hasActiveScope,
                installedRuntimeIDs: feed.listStore.installedRuntimeIDs,
                isDeleted: { feed.listStore.isDeleted($0) },
                resolveKey: { feed.listStore.resolvedKey($0) }
            )
        }
        return orderBox.projection.sections(
            hostID: feed.host.hostID,
            sessions: filteredSessions,
            sessionsRevision: !hasActiveScope ? feed.listStore.windowRevision : nil,
            layout: sidebarLayout,
            filter: filter,
            order: &orderBox.order,
            now: feed.listStore.presentationDate,
            calendar: feed.listStore.presentationCalendar
        )
    }

    private var visibleKeys: Set<String> {
        let sections = sidebarSections
        let expanded = Set(sections.filter { expansion(for: $0).wrappedValue }.map(\.id))
        if isSmartModeActive {
            return Set(sections.filter { expanded.contains($0.id) }.flatMap(\.items).map(\.session.key))
        }
        if orderBox.cachedVisibleBuild == orderBox.projection.buildCount,
           orderBox.cachedVisibleExpanded == expanded {
            return orderBox.cachedVisibleKeys
        }
        let keys = orderBox.projection.visibleKeys(expanding: expanded)
        orderBox.cachedVisibleBuild = orderBox.projection.buildCount
        orderBox.cachedVisibleExpanded = expanded
        orderBox.cachedVisibleKeys = keys
        return keys
    }

    private var selectedSessions: [SessionSummary] { orderedSessions(for: selectedKeys) }

    private func orderedSessions(for keys: Set<String>) -> [SessionSummary] {
        sidebarSections.flatMap(\.items).map(\.session).filter { keys.contains($0.key) }
    }

    private func keepingCurrentSession(_ keys: Set<String>) -> Set<String> {
        let visible = visibleKeys
        let surviving = keys.intersection(visible)
        guard surviving.isEmpty, let key = workspace.focusedKey, visible.contains(key) else { return surviving }
        return [key]
    }

    private func clearBatchSelection() {
        selectedKeys = keepingCurrentSession([])
    }

    private func selectionBinding(for sections: [DesktopSidebarProjection.Section],
                                  expanded: Set<String>) -> Binding<Set<String>> {
        let structure = listStructure(sections, expanded: expanded)
        return Binding(
            get: { selectedKeys },
            set: { keys in
                #if DEBUG
                guard !ProcessInfo.processInfo.arguments.contains("-CorralInspectSidebar") else { return }
                if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation") {
                    workspace.navigation.host.inspectionEvents.append("native selection: \(keys.sorted()) focus=\(workspace.focusedKey ?? "nil")")
                }
                #endif
                // A retired native outline can report its previous row index
                // after a structural update. That is reconciliation, not input.
                guard !NativeSidebarSelection.isReconcilingSelection,
                      structure == listStructure(sidebarSections) else { return }
                if pendingRevealSerial != nil, keys != Set(workspace.navigation.host.revealKey.map { [$0] } ?? []) { return }
                let requested = keys.intersection(visibleKeys)
                guard !requested.isEmpty else {
                    clearBatchSelection()
                    return
                }
                guard requested != selectedKeys else { return }
                selectedKeys = requested
                orderBox.liveSelectedKeys = requested
                // Native selection owns Command/Shift/range gestures. Extending
                // or reducing a batch never navigates away from the open pane.
                guard selectedKeys.count == 1, let key = selectedKeys.first,
                      NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
                let deliberate = MacWorkspace.selectionCameFromPointer
                orderBox.pendingOpenSerial &+= 1
                let serial = orderBox.pendingOpenSerial
                if workspace.isWarmOpen(key, sessions: sessions) {
                    workspace.open(key, sessions: sessions, takeKeys: deliberate)
                } else {
                    // Cold session: commit the sidebar highlight immediately on
                    // this frame, then mount the new pane on the next runloop
                    // turn; rapid clicks supersede obsolete cold mounts.
                    let box = orderBox
                    let currentSessions = sessions
                    DispatchQueue.main.async {
                        guard box.pendingOpenSerial == serial else { return }
                        workspace.open(key, sessions: currentSessions, takeKeys: deliberate)
                    }
                }
            }
        )
    }

    private func toggleSection(_ section: DesktopSidebarProjection.Section) {
        expansion(for: section).wrappedValue.toggle()
    }

    private func dockedSections(
        for ids: [String],
        from sections: [DesktopSidebarProjection.Section]
    ) -> [DesktopSidebarProjection.Section] {
        guard !ids.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    private func jumpToSection(_ section: DesktopSidebarProjection.Section) {
        let wasExpanded = expansion(for: section).wrappedValue
        if !wasExpanded {
            sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: hasActiveScope)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                sectionDock.scrollToSection(section.id)
            }
        } else {
            sectionDock.scrollToSection(section.id)
        }
    }

    private func visibleItems(for section: DesktopSidebarProjection.Section) -> [DesktopSidebarProjection.Item] {
        guard case .smartGroup = section.kind,
              !hasActiveScope,
              !expandedSmartGroupFullIDs.contains(section.id),
              section.items.count > Self.smartGroupPreviewLimit else {
            return section.items
        }
        return SessionPresentation.smartGroupPreviewItems(
            section.items,
            previewLimit: Self.smartGroupPreviewLimit,
            session: \.session
        )
    }

    private func headerStyle(for section: DesktopSidebarProjection.Section) -> MacSidebarSectionHeaderContent.HeaderStyle {
        MacSidebarSectionDockStack.headerStyle(for: section.kind)
    }

    private func expansion(
        for section: DesktopSidebarProjection.Section,
        in allSections: [DesktopSidebarProjection.Section]? = nil
    ) -> Binding<Bool> {
        let defaultExpanded: Bool
        switch section.kind {
        case .pinned, .bucket(.today), .smartStagingNew, .smartPinnedActive:
            defaultExpanded = true
        case .smartGroup, .smartFallback:
            if section.items.contains(where: { SessionPresentation.hasStatusDot(for: $0.session) }) {
                defaultExpanded = true
            } else {
                let pool = allSections ?? sidebarSections
                let smartGroupIDs = pool.compactMap { s -> String? in
                    switch s.kind {
                    case .smartGroup, .smartFallback: return s.id
                    default: return nil
                    }
                }
                if smartGroupIDs.count <= 1 {
                    defaultExpanded = true
                } else if let idx = smartGroupIDs.firstIndex(of: section.id) {
                    defaultExpanded = idx < Self.smartDefaultExpandedGroupCount
                } else {
                    defaultExpanded = true
                }
            }
        case .bucket:
            defaultExpanded = false
        }
        return Binding(
            get: {
                sectionExpansion.isExpanded(
                    section.id,
                    hasActiveScope: hasActiveScope,
                    defaultExpanded: defaultExpanded
                )
            },
            set: { expanded in
                sectionExpansion.setExpanded(
                    expanded,
                    for: section.id,
                    hasActiveScope: hasActiveScope
                )
            }
        )
    }

    private func title(for section: DesktopSidebarProjection.Section) -> String {
        switch section.kind {
        case .pinned: String(localized: "sessions.section.pinned")
        case .bucket(.today): String(localized: "sessions.section.today")
        case .bucket(.yesterday): String(localized: "sessions.section.yesterday")
        case .bucket(.weekday(let day)): Calendar.current.weekdaySymbols[(day - 1 + 7) % 7]
        case .bucket(.older): String(localized: "sessions.section.earlier")
        case .smartStagingNew: String(localized: "sessions.smart.staging_new")
        case .smartPinnedActive: String(localized: "sessions.smart.pinned_active")
        case .smartGroup(_, let name, _): name
        case .smartFallback: String(localized: "sessions.smart.fallback")
        }
    }

    @ViewBuilder
    private func smartStatusBanner(feed smartFeed: HostSmartListFeed) -> some View {
        HStack(spacing: 6 * interfaceScale) {
            if smartFeed.isLoading || smartFeed.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                let snap = smartFeed.snapshot
                if snap == nil || snap?.groups.isEmpty == true {
                    Text("sessions.smart.organizing_initial")
                } else if let pendingCount = snap?.stagingNew.count, pendingCount > 0 {
                    Text(String(format: String(localized: "sessions.smart.organizing_new"), pendingCount))
                } else {
                    Text("sessions.smart.refreshing")
                }
                Spacer(minLength: 4)
            } else if smartFeed.errorMessage != nil {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                    .foregroundStyle(Palette.inkSecondary)
                Text("sessions.smart.update_failed")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("action.retry") {
                    Task { await smartFeed.manualRefresh(force: true) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
            }
        }
        .font(.system(size: 11 * interfaceScale, weight: .medium))
        .foregroundStyle(Palette.inkSecondary)
        .padding(.horizontal, Space.md * interfaceScale)
        .padding(.vertical, 5 * interfaceScale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.accent.opacity(0.06))
        Divider().opacity(0.35)
    }

    private func sectionHelp(for section: DesktopSidebarProjection.Section) -> String {
        if case .smartGroup(_, _, let desc) = section.kind { return desc }
        return ""
    }

    private var canCreate: Bool {
        appModel.isConnected(to: feed.host) && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }

    #if DEBUG
    /// Exercise the mounted native List without posting pointer/key events.
    /// Reuses the restored pane and changes no session/group membership.
    private func inspectPaneSelection() async {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func mountedOutline() -> NSOutlineView? {
            NSApp.windows.compactMap(\.contentView).flatMap(descendants)
                .compactMap { $0 as? NSOutlineView }.first { $0.window != nil }
        }
        func markers(in outline: NSOutlineView) -> [NativeSidebarSelection.SelectionAppearanceView] {
            descendants(outline).compactMap { $0 as? NativeSidebarSelection.SelectionAppearanceView }
        }
        func mountedRows() -> [(key: String, row: Int, selected: Bool)] {
            guard let table = mountedOutline() else { return [] }
            let visible = visibleKeys
            return markers(in: table).compactMap { marker in
                guard let key = marker.debugKey, visible.contains(key),
                      let state = marker.debugRowState(), state.visible else { return nil }
                return (key, state.row, state.selected)
            }
        }
        for _ in 0..<100 {
            if mountedRows().count >= 2 { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let mountedKeys = mountedRows().map(\.key)
        guard let outline = mountedOutline(), mountedKeys.count >= 2,
              let key = workspace.focusedKey.flatMap({ mountedKeys.contains($0) ? $0 : nil })
                ?? mountedKeys.first else { return }
        let original = selectedKeys
        let originalPanes = workspace.paneKeys, originalFocus = workspace.focusedKey
        defer {
            workspace.inspectionRestoreWorkspace(keys: originalPanes, focus: originalFocus)
            selectedKeys = original.intersection(visibleKeys)
        }
        // Local restoration avoids any layout write or new assistant launch.
        workspace.restorePanes([key])
        try? await Task.sleep(for: .milliseconds(350))
        func nativeKeys() -> Set<String> {
            Set(mountedRows().filter(\.selected).map(\.key))
        }
        func settleSelection() async {
            for _ in 0..<50 {
                if selectedKeys == [key], nativeKeys() == [key] { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let availableRows = mountedRows()
        let pair = Set([key, availableRows.first(where: { $0.key != key })?.key].compactMap { $0 })
        let rowIndexes = IndexSet(availableRows.filter { pair.contains($0.key) }.map(\.row))
        mountedOutline()?.selectRowIndexes(rowIndexes, byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        var checks = ["nativeBatchPreservesPane": selectedKeys.count >= 2 && workspace.focusedKey == key]
        let activationTargets = mountedOutline().map { table in
            markers(in: table).compactMap { $0.debugAcceptsActivationClick(in: table) }
        } ?? []
        checks["mountedSessionCellsAcceptActivationClick"] = activationTargets.count >= 2
            && activationTargets.allSatisfy { $0 }
        workspace.focus(key)
        await settleSelection()
        checks["reactivationClearsBatch"] = selectedKeys == [key] && nativeKeys() == [key]
        let batchResult: [String: Any] = ["selected": selectedKeys.sorted(), "native": nativeKeys().sorted(),
                                          "outlineReplaced": mountedOutline() !== outline,
                                          "focused": workspace.focusedKey ?? "", "serial": workspace.paneFocusSerial]
        mountedOutline()?.deselectAll(nil)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeClearKeepsCurrent"] = selectedKeys == [key] && nativeKeys() == [key]
        mountedOutline()?.selectRowIndexes(rowIndexes, byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        clearBatchSelection()
        await settleSelection()
        checks["clearBatchKeepsCurrent"] = selectedKeys == [key] && nativeKeys() == [key]
        workspace.focus(key)
        await settleSelection()
        checks["reactivationRestoresClearedRow"] = selectedKeys == [key] && nativeKeys() == [key]
        var selectAllAvailable = false
        if let table = mountedOutline() {
            table.window?.makeFirstResponder(table)
            let dispatched = NSApp.sendAction(NSSelectorFromString("selectAll:"), to: nil, from: nil)
            try? await Task.sleep(for: .milliseconds(350))
            selectAllAvailable = dispatched && selectedKeys.count >= 2
            if selectAllAvailable {
                workspace.focus(key)
                await settleSelection()
                checks["reactivationAfterSelectAllAction"] = selectedKeys == [key] && nativeKeys() == [key]
            }
        }
        let output = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PANE_SELECTION_OUTPUT"]
            ?? "/tmp/corral-pane-selection.json"
        let evidence: [String: Any] = ["checks": checks, "selected": selectedKeys.sorted(),
                                      "focused": workspace.focusedKey ?? "", "expected": key,
                                      "visible": visibleKeys.sorted(),
                                      "mounted": mountedRows().map { ["key": $0.key, "row": $0.row, "selected": $0.selected] as [String: Any] },
                                      "selectAllActionAvailable": selectAllAvailable,
                                      "activationTargets": activationTargets.count,
                                      "batchResult": batchResult,
                                      "nativeSelected": nativeKeys().sorted(),
                                      "physicalInput": "not exercised; native List selection and production workspace focus"]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectPaneSelectionHold") {
            try? await Task.sleep(for: .seconds(8))
        }
    }

    /// Drive real native `NSOutlineView` selection on read-only ended chat
    /// sessions without moving the pointer, separately timing native sidebar
    /// highlight, realized pane content, post-display stalls, and rapid-click
    /// cold-mount coalescing.
    private func inspectSidebarClickSwitch() async {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func mountedOutline() -> NSOutlineView? {
            NSApp.windows.compactMap(\.contentView).flatMap(descendants)
                .compactMap { $0 as? NSOutlineView }.first { $0.window != nil }
        }
        var outline: NSOutlineView?
        for _ in 0..<100 {
            outline = mountedOutline()
            if outline != nil, workspace.layout.revision > 0, !sidebarSections.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard let outline else { return }
        let originalExpansion = sectionExpansion
        let originalSelected = selectedKeys
        let originalPanes = workspace.paneKeys
        let originalFocus = workspace.focusedKey

        func collectCandidates() -> [(key: String, row: Int)] {
            var rows: [(key: String, row: Int)] = []
            var index = 0
            for section in sidebarSections {
                index += 1
                if expansion(for: section).wrappedValue {
                    for item in section.items {
                        rows.append((item.session.key, index))
                        index += 1
                    }
                }
            }
            return rows.filter { row in
                guard let summary = feed.listStore.session(for: row.key) else { return false }
                return !summary.live && !summary.hosted && summary.attention == .none
                    && workspace.layout.group(containing: row.key) == nil
                    && workspace.mode(for: row.key) == .chat
                    && !workspace.paneKeys.contains(row.key)
                    && workspace.paneSurfaces.existingEntry(for: row.key) == nil
            }
        }
        var candidates = collectCandidates()
        if candidates.count < 4 {
            for section in sidebarSections where !expansion(for: section).wrappedValue {
                sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: hasActiveScope)
            }
            try? await Task.sleep(for: .milliseconds(250))
            candidates = collectCandidates()
        }
        guard candidates.count >= 4 else {
            sectionExpansion = originalExpansion
            return
        }

        var samples: [[String: Any]] = []
        let targets = Array(candidates.prefix(2))
        // Cycle 0: cold native sidebar clicks; Cycles 1-2: warm native sidebar clicks.
        for cycle in 0..<3 {
            for target in targets {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                MacSwitchPhaseTimers.reset()
                let clock = ContinuousClock()
                let started = clock.now
                let stall = MainThreadStallProbe()
                stall.begin()
                outline.selectRowIndexes(IndexSet(integer: target.row), byExtendingSelection: false)
                let sidebarSelectMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                var highlightMs = -1.0
                var realizedMs = -1.0
                for _ in 0..<1000 {
                    if highlightMs < 0, selectedKeys == [target.key], outline.selectedRow == target.row {
                        highlightMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                    }
                    if workspace.focusedKey == target.key,
                       MacSessionSwitchInspection.hasRealizedContent(
                           workspace.paneSurfaces.existingEntry(for: target.key)?.view,
                           store: workspace.paneSurfaces.store(for: target.key)
                       ) {
                        realizedMs = MacSessionSwitchInspection.milliseconds(started.duration(to: clock.now))
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                try? await Task.sleep(for: .milliseconds(350))
                var record = stall.end(splitAtMs: realizedMs >= 0 ? realizedMs : nil)
                record["phase"] = cycle == 0 ? "cold" : "warm"
                record["cycle"] = cycle
                record["sidebarSelectMs"] = sidebarSelectMs
                record["sidebarHighlightMs"] = highlightMs
                record["realizedContentMs"] = realizedMs
                record["hideMs"] = MacSwitchPhaseTimers.totalHideMs
                record["revealMs"] = MacSwitchPhaseTimers.totalRevealMs
                samples.append(record)
            }
        }

        // Rapid cold burst: click two cold sessions back-to-back in the same turn
        // and confirm the intermediate cold session is skipped (not mounted).
        let burst = Array(candidates.dropFirst(2).prefix(2))
        let burstClock = ContinuousClock()
        let burstStart = burstClock.now
        let burstStall = MainThreadStallProbe()
        burstStall.begin()
        outline.selectRowIndexes(IndexSet(integer: burst[0].row), byExtendingSelection: false)
        outline.selectRowIndexes(IndexSet(integer: burst[1].row), byExtendingSelection: false)
        let burstSelectMs = MacSessionSwitchInspection.milliseconds(burstStart.duration(to: burstClock.now))
        var burstRealizedMs = -1.0
        for _ in 0..<1000 {
            if workspace.focusedKey == burst[1].key,
               MacSessionSwitchInspection.hasRealizedContent(
                   workspace.paneSurfaces.existingEntry(for: burst[1].key)?.view,
                   store: workspace.paneSurfaces.store(for: burst[1].key)
               ) {
                burstRealizedMs = MacSessionSwitchInspection.milliseconds(burstStart.duration(to: burstClock.now))
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        try? await Task.sleep(for: .milliseconds(350))
        var burstRecord = burstStall.end(splitAtMs: burstRealizedMs >= 0 ? burstRealizedMs : nil)
        burstRecord["phase"] = "rapid-cold-burst"
        burstRecord["sidebarSelectMs"] = burstSelectMs
        burstRecord["realizedContentMs"] = burstRealizedMs
        burstRecord["skippedIntermediateColdMount"] = workspace.paneSurfaces.existingEntry(for: burst[0].key) == nil
        samples.append(burstRecord)

        let report: [String: Any] = ["samples": samples]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-sidebar-click-switch.json"), options: .atomic)
        }
        sectionExpansion = originalExpansion
        selectedKeys = originalSelected.intersection(visibleKeys)
        if !originalPanes.isEmpty {
            workspace.inspectionRestoreWorkspace(keys: originalPanes, focus: originalFocus)
        }
    }

    /// Public native selection, a non-posted context-menu query and native
    /// menu actions only. No input event is posted; host data is untouched.
    private func inspectSessionMultiSelection() async {
        for _ in 0..<80 where visibleKeys.count < 3 { try? await Task.sleep(for: .milliseconds(250)) }
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        func hasOutline(_ window: NSWindow) -> Bool {
            window.contentView.map { descendants($0).contains { $0 is NSOutlineView } } == true
        }
        for _ in 0..<80 {
            if NSApp.windows.contains(where: hasOutline) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let window = NSApp.windows.first(where: hasOutline), let root = window.contentView,
        let outline = descendants(root).compactMap({ $0 as? NSOutlineView }).first else { return }
        var rows: [(key: String, row: Int)] = []
        var index = 0
        for section in sidebarSections {
            index += 1
            if expansion(for: section).wrappedValue {
                for item in section.items { rows.append((item.session.key, index)); index += 1 }
            }
        }
        for _ in 0..<80 where outline.numberOfRows != index { try? await Task.sleep(for: .milliseconds(250)) }
        guard rows.count >= 3, outline.numberOfRows == index else {
            NSLog("Multi-selection inspection row mismatch: native=%d projected=%d", outline.numberOfRows, index)
            return
        }
        let original = selectedKeys
        let panes = workspace.paneKeys, focus = workspace.focusedKey
        var checks: [String: Bool] = [:]
        outline.selectRowIndexes(IndexSet(rows.prefix(2).map(\.row)), byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeMultipleSelection"] = selectedKeys == Set(rows.prefix(2).map(\.key))
        outline.selectRowIndexes(IndexSet(integer: rows[2].row), byExtendingSelection: true)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeAdditiveSelection"] = selectedKeys == Set(rows.prefix(3).map(\.key))
        outline.selectAll(nil)
        try? await Task.sleep(for: .milliseconds(350))
        checks["nativeSelectAllVisible"] = selectedKeys == visibleKeys
        checks["conversationAndPanesPreserved"] = workspace.paneKeys == panes && workspace.focusedKey == focus
        let oldFilter = filter
        filter = "corral-no-matching-session-multiselection-probe"
        for _ in 0..<40 {
            if sidebarSections.isEmpty && selectedKeys.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        checks["filterActuallyChanged"] = sidebarSections.isEmpty
        checks["filterPrunesHiddenTargets"] = selectedKeys.isEmpty
        filter = oldFilter
        try? await Task.sleep(for: .milliseconds(400))
        var menuRows = Array(rows.prefix(2))
        if let unpinned = rows.first(where: { !workspace.layout.isPinned($0.key) }) {
            menuRows.append(unpinned)
        } else {
            menuRows.append(rows[2])
        }
        switch ProcessInfo.processInfo.environment["CORRAL_INSPECTION_PIN_MENU"] {
        case "split", "split-pinned":
            if let split = rows.first(where: {
                workspace.layout.group(containing: $0.key) != nil && workspace.layout.isPinned($0.key)
            }) ?? rows.first(where: { workspace.layout.group(containing: $0.key) != nil }) {
                menuRows = [split]
            }
        case "split-unpinned":
            if let split = rows.first(where: {
                workspace.layout.group(containing: $0.key) != nil && !workspace.layout.isPinned($0.key)
            }) {
                menuRows = [split]
            }
        case "session":
            if let standalone = rows.first(where: { workspace.layout.group(containing: $0.key) == nil }) {
                menuRows = [standalone]
            }
        default:
            break
        }
        selectedKeys = Set(menuRows.map(\.key))
        for _ in 0..<40 {
            let current = descendants(root).compactMap { $0 as? NSOutlineView }.first
            if current?.selectedRowIndexes.count == menuRows.count { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(1))
        let currentOutline = descendants(root).compactMap { $0 as? NSOutlineView }.first ?? outline
        let output = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_MULTISELECT_OUTPUT"]
            ?? "/tmp/corral-multiselect.json"
        let buttons = descendants(root).compactMap { $0 as? NSButton }
        let button = buttons.first { $0.accessibilityIdentifier() == "corral.session.selection-actions" }
            ?? buttons.first { $0.title == String(localized: "mac.sessions.actions") }
            ?? buttons.first { $0.accessibilityLabel() == String(localized: "mac.sessions.actions") }
            ?? buttons.first {
                $0 is NSPopUpButton && $0.convert($0.bounds, to: nil).maxY < 100
            }
        let targetRow = menuRows.count > 1 ? menuRows[1] : menuRows[0]
        let point = currentOutline.convert(NSPoint(x: 80, y: currentOutline.rect(ofRow: targetRow.row).midY), to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 0)
        let contextMenu = event.flatMap { currentOutline.menu(for: $0) }
        let evidence: [String: Any] = ["checks": checks, "selectedCount": selectedKeys.count,
                                      "selectedKeys": selectedKeys.sorted(),
                                      "nativeSelectedCount": currentOutline.selectedRowIndexes.count,
                                      "nativeTables": descendants(root).compactMap { $0 as? NSTableView }.map { $0.numberOfRows },
                                      "filter": filter, "visibleCount": visibleKeys.count,
                                      "menuButtonFound": button != nil,
                                      "contextMenuAvailable": contextMenu != nil,
                                      "buttons": buttons.map {
                                          ["title": $0.title, "id": $0.accessibilityIdentifier(),
                                           "label": $0.accessibilityLabel() ?? "",
                                           "class": String(describing: type(of: $0)),
                                           "frame": NSStringFromRect($0.convert($0.bounds, to: nil))]
                                      },
                                      "physicalInput": "not exercised; public selection APIs, non-posted menu query and native menu actions"]
        let recorder = MacSessionMenuInspection(output: URL(fileURLWithPath: output)) { evidence }
        defer { recorder.stop() }
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output + ".selection"), options: .atomic)
        }
        if let contextMenu {
            contextMenu.popUp(positioning: nil, at: NSPoint(x: 120, y: currentOutline.rect(ofRow: targetRow.row).midY),
                              in: currentOutline)
        } else if let button, let action = button.action {
            NSApp.sendAction(action, to: button.target, from: button)
        } else if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        try? await Task.sleep(for: .seconds(15))
        selectedKeys = original.intersection(visibleKeys)
    }

    /// Exercise production header actions with a project scope; never drive input.
    private func inspectDateDisclosures() async {
        for _ in 0..<40 where sessions.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
        let paths = Dictionary(grouping: sessions, by: SessionListFiltering.directoryIdentity)
        guard let path = paths.filter({ !$0.key.isEmpty }).max(by: { $0.value.count < $1.value.count })?.key else { return }
        let previous = projectFilter
        defer { projectFilter = previous }
        projectFilter = [.project(path: path)]
        try? await Task.sleep(for: .milliseconds(500))
        let sections = DesktopSidebarProjection.sections(
            sessions: filteredSessions, layout: sidebarLayout, filter: filter, order: &orderBox.order
        )
        func inventory() -> [NSObject] {
            guard let root = NSApp.windows.first(where: { $0.title == "Corral" })?.contentView else { return [] }
            var seen = Set<ObjectIdentifier>()
            func walk(_ object: NSObject) -> [NSObject] {
                guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
                let children = ((object as? any NSAccessibilityProtocol)?.accessibilityChildren() ?? []).compactMap { $0 as? NSObject }
                return [object] + children.flatMap(walk) + ((object as? NSView)?.subviews.flatMap(walk) ?? [])
            }
            return walk(root)
        }
        func rowCount() -> Int { inventory().compactMap { $0 as? NSOutlineView }.first?.numberOfRows ?? -1 }
        var outcomes: [[String: Any]] = []
        for section in sections {
            let before = expansion(for: section).wrappedValue
            let beforeRows = rowCount()
            toggleSection(section)
            try? await Task.sleep(for: .milliseconds(300))
            let collapsed = !expansion(for: section).wrappedValue
            let afterRows = rowCount()
            toggleSection(section)
            try? await Task.sleep(for: .milliseconds(300))
            outcomes.append(["section": section.id, "initialExpanded": before,
                             "collapsed": collapsed,
                             "expanded": expansion(for: section).wrappedValue,
                             "rowsBefore": beforeRows, "rowsCollapsed": afterRows, "rowsExpanded": rowCount()])
        }
        let evidence: [String: Any] = ["projectScoped": hasActiveScope, "matchedSessions": filteredSessions.count,
                                      "ordinaryOverridesUnchanged": sectionExpansion.unfiltered.isEmpty, "outcomes": outcomes,
                                      "actionRoute": "same production title-button callback; physical/AX click not exercised"]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-date-disclosures.json"), options: .atomic)
        }
    }

    /// Read mounted native row geometry; no pointer, key or host-data actions.
    private func recordSidebarGeometry() {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        guard let window = NSApp.windows.first(where: { $0.title == "Corral" }),
              let root = window.contentView,
              let outline = descendants(root).compactMap({ $0 as? NSOutlineView }).first else { return }
        if ProcessInfo.processInfo.arguments.contains("-CorralInspectAllSpaces") {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.orderBack(nil)
        }
        let rows: [[String: Any]] = (0..<min(outline.numberOfRows, 30)).map { row in
            ["row": row, "height": outline.rect(ofRow: row).height,
             "y": outline.rect(ofRow: row).minY,
             "level": outline.level(forRow: row)]
        }
        let projected = DesktopSidebarProjection.sections(
            sessions: filteredSessions, layout: sidebarLayout, filter: filter, order: &orderBox.order,
            now: feed.listStore.presentationDate, calendar: feed.listStore.presentationCalendar
        ).flatMap(\.items)
        let evidence: [String: Any] = ["rows": rows, "runtimeCount": runtimeFilter.count,
                                       "projectCount": projectFilter.count,
                                       "matchedSessions": filteredSessions.count,
                                       "projectedRows": projected.count,
                                       "splitMemberRows": projected.filter { $0.split != nil }.count,
                                       "uniqueSessionRows": Set(projected.map(\.id)).count,
                                       "layoutRevision": workspace.layout.revision]
        if let data = try? JSONSerialization.data(withJSONObject: evidence, options: .prettyPrinted) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/corral-sidebar-geometry.json"), options: .atomic)
        }
        // Export the app's own content for spacing review when desktop capture
        // is unavailable. This does not include WindowServer compositing.
        if !sessions.isEmpty,
           let path = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SIDEBAR_OUTPUT"],
           !FileManager.default.fileExists(atPath: path),
           let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.layoutSubtreeIfNeeded()
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.cacheDisplay(in: root.bounds, to: bitmap)
            }
            if let data = bitmap.representation(using: .png, properties: [:]) {
                do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
                catch { NSLog("Sidebar inspection export failed: %@", error.localizedDescription) }
            }
        }
    }
    #endif
}

/// Isolates `workspace.focusedKey` / `paneFocusSerial` observation from
/// `MacSidebar.body` so clicking a sidebar row (where `selectedKeys` already
/// matches the newly focused key) never triggers a second full sidebar pass.
private struct MacSidebarFocusBridge: View {
    @Environment(MacWorkspace.self) private var workspace
    @Binding var selectedKeys: Set<String>
    let visibleKeys: () -> Set<String>

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: workspace.focusedKey, initial: true) { _, key in
                let visible = visibleKeys()
                let next: Set<String> = key.map { visible.contains($0) ? [$0] : [] } ?? []
                if selectedKeys != next { selectedKeys = next }
            }
            .onChange(of: workspace.paneFocusSerial) { _, _ in
                let visible = visibleKeys()
                let next: Set<String> = workspace.focusedKey.map { visible.contains($0) ? [$0] : [] } ?? []
                if selectedKeys != next { selectedKeys = next }
            }
    }
}


/// Ensures the sidebar header (search field + quick filters) always begins
/// below `window.contentLayoutRect.maxY` (the bottom of the traffic lights and
/// unified toolbar), even on macOS 27 where full-height sidebars start at y = 0.
private struct MacSidebarHeaderContainer<Content: View>: View {
    @State private var titlebarClearance: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.top, titlebarClearance)
            .background {
                TitlebarClearanceProbe { clearance in
                    if abs(titlebarClearance - clearance) >= 0.5 {
                        titlebarClearance = clearance
                    }
                }
            }
    }
}

private struct TitlebarClearanceProbe: NSViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onChange = onChange
        nsView.measure()
    }

    final class ProbeView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var lastReported: CGFloat = -1
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                for token in observers { NotificationCenter.default.removeObserver(token) }
                observers.removeAll()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for token in observers { NotificationCenter.default.removeObserver(token) }
            observers.removeAll()
            guard let window else { return }
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didChangeScreenNotification,
            ]
            for name in names {
                observers.append(
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.measure() }
                    }
                )
            }
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        override func layout() {
            super.layout()
            measure()
        }

        func measure() {
            guard let window, bounds.height > 0 else { return }
            let topInWindow = convert(bounds, to: nil).maxY
            let layoutTop = window.contentLayoutRect.maxY
            let clearance = max(0, (topInWindow - layoutTop).rounded())
            guard abs(clearance - lastReported) >= 0.5 else { return }
            lastReported = clearance
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(clearance)
            }
        }

        deinit {
            for token in observers { NotificationCenter.default.removeObserver(token) }
        }
    }
}

/// Native AppKit sidebar search field placed inside the sidebar header bar.
/// Avoids macOS 27's `.searchable(placement: .sidebar)` collision with the
/// unified titlebar traffic lights and sidebar toolbar buttons.
private struct MacSidebarSearchField: NSViewRepresentable {
    @Environment(\.interfaceScale) private var interfaceScale
    @Binding var text: String
    let prompt: String
    var onSubmit: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.controlSize = .regular
        field.font = .systemFont(ofSize: 13 * interfaceScale)
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.placeholderString != prompt { field.placeholderString = prompt }
        let targetFont = NSFont.systemFont(ofSize: 13 * interfaceScale)
        if field.font != targetFont { field.font = targetFont }
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: MacSidebarSearchField

        init(parent: MacSidebarSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if !parent.text.isEmpty {
                    parent.text = ""
                }
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

/// Paired-machine switcher at the bottom of the sidebar: current machine over
/// its live connection route, every other paired machine and pairing.
struct MachineSwitcher: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(AppModel.self) private var appModel
    @Environment(MacCommandCenter.self) private var commands
    var onPair: () -> Void

    var body: some View {
        Menu {
            ForEach(appModel.hosts) { host in
                Button {
                    Task { await appModel.connect(to: host) }
                } label: {
                    if host.hostID == appModel.selectedHost?.hostID {
                        Label(host.displayName, systemImage: "checkmark")
                    } else {
                        Text(verbatim: host.displayName)
                    }
                }
            }
            Divider()
            Button("mac.pair_machine", action: onPair)
            Button("mac.machine_settings") { commands.openSettings(pane: .machines) }
        } label: {
            HStack(spacing: 6 * interfaceScale) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .interfaceFrame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1 * interfaceScale) {
                    HStack(spacing: 4 * interfaceScale) {
                        Text(verbatim: appModel.selectedHost?.displayName ?? "")
                            .interfaceFont(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .interfaceFont(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    ConnectionBanner(state: appModel.connectionState, transport: appModel.activeTransport)
                }
            }
            .contentShape(Rectangle())
        }
        .fixedSize(horizontal: true, vertical: false)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(Text("mac.machine_switcher"))
        .accessibilityLabel(Text("mac.machine_switcher"))
    }
}
