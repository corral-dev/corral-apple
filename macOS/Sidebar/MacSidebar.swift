import AppKit
import SwiftUI

/// Flat sessions with quick filters, independent pins and calendar sections.
/// Split membership is a row marker; the host still owns split restoration.
struct MacSidebar: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(AppModel.self) var appModel
    @Environment(MacWorkspace.self) var workspace
    @Environment(MacCommandCenter.self) private var commands
    let feed: HostSessionFeed
    var isCocoSelected: Bool = false
    var onSelectCoco: () -> Void = {}
    var onSelectCodingSession: () -> Void = {}
    var onNewSession: () -> Void
    var onPair: () -> Void

    @State var filter = ""
    @State var sectionExpansion = SessionSectionExpansion()
    @State var quickFilter: SessionQuickFilter = .all
    @AppStorage("sessions.smartlist.enabled") private var smartEnabled: Bool = true
    @State var smartListFeed: HostSmartListFeed?
    @State private var expandedSmartGroupFullIDs: Set<String> = []
    private static let smartGroupPreviewLimit = 3
    private static let smartDefaultExpandedGroupCount = 4
    @State var runtimeFilter: Set<SessionRuntimeFilter> = []
    @State var projectFilter: Set<SessionProjectFilter> = []
    @State var orderBox = OrderBox()
    @State private var clock = SessionClock()
    @State var selectedKeys: Set<String> = []
    @State var sectionDock = MacSidebarSectionDockState()
    @State private var listWidthBox = MacSidebarListWidthBox()
    @State private var revealedPulseKey: String?
    @State private var revealedPulseSerial = 0
    @State private var hoverPreview = MacSessionHoverPreviewController()
    @State private var pendingRevealSerial: Int?
    @State private var acknowledgedRevealSerial = 0
    @State private var revealGuardUntil: Date?
    #if DEBUG
    @State private var didInspectDeleteConfirmation = false
    @State private var inspectionTick = 0
    @FocusState var inspectionFocused: Bool
    #endif

    /// The selection and disclosure state never affect smart membership or ordering.
    struct SmartInput: Equatable {
        let hostID: String
        let store: ObjectIdentifier
        let windowRevision: UInt64
        let metadataEpoch: UInt64
        let installed: Set<String>?
        let snapshot: SmartListSnapshot?
        let layout: DesktopLayout
        let runtimes: Set<SessionRuntimeFilter>
        let projects: Set<SessionProjectFilter>
        let hasScope: Bool
    }

    final class OrderBox {
        var order = DesktopSidebarProjection.StableOrder()
        let smartOrder = SessionPresentation.SmartListStableOrder()
        let smartReveal = SessionPresentation.SmartListRevealTracker()
        let projection = DesktopSidebarProjection.Cache()
        var cachedStructureBuild: StructureBuild?
        var cachedStructureExpanded: Set<String> = []
        var cachedStructure: [StructureEntry] = []
        var cachedVisibleBuild: StructureBuild?
        var cachedVisibleFullGroups: Set<String> = []
        var cachedVisibleExpanded: Set<String> = []
        var cachedVisibleKeys: Set<String> = []
        var cachedDescriptorsBuild: StructureBuild?
        var cachedDescriptorsFullGroups: Set<String> = []
        var cachedDescriptorsExpanded: Set<String> = []
        var cachedDescriptors: [MacSidebarSectionDockBridge.SectionDescriptor] = []
        var liveVisibleKeys: Set<String> = []
        var liveSelectedKeys: Set<String> = []
        var pendingOpenSerial = 0
        var smartBuilds = 0
        var smartInput: SmartInput?
        var smartSections: [DesktopSidebarProjection.Section] = []
        var smartDefaults: Set<String> = []
        var smartPreviews: [String: [DesktopSidebarProjection.Item]] = [:]
        var smartValidFrom: TimeInterval = 0
        var smartValidThrough: TimeInterval = 0
        var cachedFullGroups: Set<String> = []
    }

    private static let tracksSelectionDebugKeys: Bool = {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-CorralInspectSearchNavigation")
            || args.contains("-CorralInspectPaneSelection")
    }()

    var sessions: [SessionSummary] { feed.listStore.windowSessions }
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
    var filteredSessions: [SessionSummary] {
        quickFilter.apply(sessions: searchScopedSessions, runtimes: runtimeFilter, projects: projectFilter)
    }
    func updateFilter(_ query: String) {
        filter = query
        feed.listStore.searchQuery = query
        feed.scheduleRemoteSearch(query)
    }
    private var smartAvailable: Bool {
        appModel.isConnected(to: feed.host) && appModel.hostCapabilities.hasSmartlistPlugin
    }
    var isSmartModeActive: Bool {
        smartAvailable && smartEnabled && filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var smartActivationKey: String {
        let clientToken = appModel.client.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        return "\(feed.host.hostID)|\(appModel.connectedHostID ?? "")|\(clientToken)|\(smartAvailable)|\(smartEnabled)"
    }
    private var showsCocoPinnedRow: Bool {
        let q = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty || "coco".contains(q)
    }

    var hasActiveScope: Bool {
        !filter.isEmpty || quickFilter != .all || !runtimeFilter.isEmpty || !projectFilter.isEmpty
    }

    var body: some View {
        content
            .modifier(MacZoomContent())
            .task { await clock.run() }
            .task(id: smartActivationKey) {
                guard smartAvailable && smartEnabled else {
                    smartListFeed?.deactivate()
                    orderBox.smartInput = nil
                    orderBox.smartSections = []
                    orderBox.smartPreviews = [:]
                    orderBox.smartDefaults = []
                    orderBox.smartOrder.reset()
                    orderBox.smartReveal.reset()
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
            .onChange(of: smartEnabled) { _, enabled in
                if !enabled {
                    orderBox.smartOrder.reset()
                    orderBox.smartReveal.reset()
                }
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
                orderBox.smartOrder.reset()
                orderBox.smartReveal.reset()
            }
            .background {
                MacSidebarFocusBridge(
                    selectedKeys: $selectedKeys,
                    visibleKeys: { visibleKeys }
                )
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

    private var detailOwnsConnectionRecovery: Bool {
        !workspace.hasDrawnPanes && !appModel.isConnected(to: feed.host)
    }

    @ViewBuilder
    private var content: some View {
        if feed.isLoading && sessions.isEmpty {
            VStack(spacing: 0) {
                MacSidebarHeaderContainer { Color.clear.frame(height: 0) }
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider().opacity(0.45)
                sidebarFooter
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = feed.loadError, sessions.isEmpty {
            VStack(spacing: 0) {
                MacSidebarHeaderContainer { Color.clear.frame(height: 0) }
                if detailOwnsConnectionRecovery {
                    Text("mac.sidebar.no_cached_sessions")
                        .interfaceFont(.subheadline)
                        .foregroundStyle(Palette.inkTertiary)
                        .multilineTextAlignment(.center)
                        .interfacePadding(.horizontal, Space.lg)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("sessions.load_failed.title", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: error)
                    } actions: {
                        Button("action.retry") { Task { await feed.reconnect() } }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Divider().opacity(0.45)
                sidebarFooter
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !appModel.isConnected(to: feed.host) && sessions.isEmpty && detailOwnsConnectionRecovery {
            VStack(spacing: 0) {
                MacSidebarHeaderContainer { Color.clear.frame(height: 0) }
                Text("mac.sidebar.no_cached_sessions")
                    .interfaceFont(.subheadline)
                    .foregroundStyle(Palette.inkTertiary)
                    .multilineTextAlignment(.center)
                    .interfacePadding(.horizontal, Space.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider().opacity(0.45)
                sidebarFooter
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                if !MacHostCommand.isSandboxed {
                    Button {
                        commands.pairDeviceRequest += 1
                    } label: {
                        Image(systemName: "qrcode")
                            .interfaceFont(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.secondary)
                            .frame(width: 28 * interfaceScale, height: 28 * interfaceScale)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    .help(Text("mac.pair_device.menu"))
                    .accessibilityLabel(Text("mac.pair_device.menu"))
                }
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

    var sidebarLayout: DesktopLayout {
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
        let sections = sidebarSections
        let expanded = expandedIDs(in: sections)
        let visible = visibleKeys(in: sections, expanded: expanded)
        let descriptors = dockDescriptors(for: sections, expanded: expanded)
        let structure = structureSignature(for: sections, expanded: expanded)
        let batchSelectedKeys = selectedKeys.count > 1 ? selectedKeys : []
        let _ = {
            orderBox.liveVisibleKeys = visible
            orderBox.liveSelectedKeys = selectedKeys
            hoverPreview.hostIDProvider = { feed.host.hostID }
            hoverPreview.clientProvider = { appModel.client }
        }()
        return ScrollViewReader { proxy in
        VStack(spacing: 0) {
        MacSidebarHeaderBar(
            hostID: feed.host.id,
            windowRevision: feed.listStore.windowRevision,
            metadataEpoch: feed.listStore.metadataEpoch,
            sessions: sessions,
            filter: filter,
            quickFilter: quickFilter,
            runtimeFilter: runtimeFilter,
            projectFilter: projectFilter,
            hostRuntimes: effectiveHostRuntimes,
            smartAvailable: smartAvailable,
            smartEnabled: smartEnabled,
            smartCount: smartListFeed?.snapshot?.groups.count ?? 0,
            interfaceScale: interfaceScale,
            filterBinding: Binding(get: { filter }, set: updateFilter),
            quickFilterBinding: $quickFilter,
            runtimeFilterBinding: $runtimeFilter,
            projectFilterBinding: $projectFilter,
            smartEnabledBinding: $smartEnabled,
            onSubmit: {
                let liveVisible = orderBox.liveVisibleKeys
                let liveSelected = orderBox.liveSelectedKeys
                let candidate = liveSelected.first(where: { liveVisible.contains($0) }) ?? liveVisible.first
                guard let key = candidate else { return }
                onSelectCodingSession()
                selectedKeys = [key]
                workspace.open(key, sessions: feed.listStore.windowSessions, takeKeys: true)
            }
        )
        .equatable()
        Divider()
            .opacity(0.55)
        if showsCocoPinnedRow {
            MacCocoPinnedRow(
                hostID: feed.host.hostID,
                isSelected: isCocoSelected
            ) {
                selectedKeys.removeAll()
                onSelectCoco()
            }
            Divider()
                .opacity(0.45)
        }
        List(selection: selectionBinding(for: sections, expanded: expanded)) {
            if isFlatSoleOther(sections), let only = sections.first {
                ForEach(only.items, id: \.session.key) { item in
                    itemView(item)
                }
            } else {
            ForEach(sections) { section in
                let displayItems = visibleItems(for: section)
                let hiddenCount = section.items.count - displayItems.count
                let isShowingAll = expandedSmartGroupFullIDs.contains(section.id)
                    || orderBox.smartReveal.isAutoFull(section.id)
                Section(isExpanded: expansion(for: section)) {
                    ForEach(displayItems, id: \.session.key) { item in
                        itemView(item)
                    }
                    if hasPreviewControl(section, displayed: displayItems.count) {
                        let hiddenMarker = isShowingAll
                            ? nil
                            : SessionPresentation.smartGroupHiddenStatusMarker(
                                section.items,
                                previewLimit: Self.smartGroupPreviewLimit,
                                session: \.session
                            )
                        Button {
                            if isShowingAll {
                                expandedSmartGroupFullIDs.remove(section.id)
                                orderBox.smartReveal.clearAutoFull(for: section.id)
                            } else {
                                expandedSmartGroupFullIDs.insert(section.id)
                            }
                        } label: {
                            HStack(spacing: 4 * interfaceScale) {
                                Image(systemName: isShowingAll ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                                if isShowingAll {
                                    Text("sessions.smart.show_less")
                                } else {
                                    Text(String(format: String(localized: "sessions.smart.show_more"), hiddenCount))
                                    if let hiddenMarker {
                                        Circle()
                                            .fill(Palette.statusDotColor(for: hiddenMarker))
                                            .frame(width: 6 * interfaceScale, height: 6 * interfaceScale)
                                            .accessibilityLabel(Text(Palette.statusDotLabel(for: hiddenMarker)))
                                    }
                                }
                            }
                            .font(.system(size: 11 * interfaceScale, weight: .medium))
                            .foregroundStyle(Palette.inkSecondary)
                            .padding(.vertical, 4 * interfaceScale)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.interaction, Rectangle())
                        }
                        .buttonStyle(SidebarBoundsTrackingButtonStyle())
                        .allowsWindowActivationEvents(true)
                        .selectionDisabled(true)
                        .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 2, trailing: 10))
                    }
                } header: {
                    MacSidebarInlineSectionHeader(
                        title: title(for: section),
                        count: section.items.count,
                        interfaceScale: interfaceScale,
                        style: headerStyle(for: section),
                        statusMarker: section.headerStatusDot(
                            surface: .inline(isExpanded: expanded.contains(section.id))
                        ),
                        listWidth: 0,
                        listWidthBox: listWidthBox,
                        showsTopSeparator: isSmartModeActive && section.id != sections.first?.id,
                        action: { toggleSection(section) }
                    )
                    .help(sectionHelp(for: section))
                    .accessibilityIdentifier("corral.date-section.\(section.id)")
                }
            }
            }
        }
        .listStyle(.sidebar)
        .sessionListStructureAnimation(
            signature: structure,
            context: structureAnimationContext
        )
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width.rounded() }) { width in
            if abs(listWidthBox.width - width) >= 1 {
                listWidthBox.width = width
            }
        }
        .onDisappear {
            hoverPreview.tearDown()
            smartListFeed?.deactivate()
        }
        .onChange(of: visible) { _, _ in
            let next = keepingCurrentSession(selectedKeys)
            if selectedKeys != next { selectedKeys = next }
        }
        .background(
            MacSidebarDockBridgeObserver(
                feed: feed,
                state: sectionDock,
                descriptors: descriptors,
                rowHeight: MacSidebarSectionDockStack.baseRowHeight * interfaceScale
            )
        )
        .overlay(alignment: .top) {
            MacSidebarTopDockOverlay(
                feed: feed,
                sectionDock: sectionDock,
                sections: sections,
                interfaceScale: interfaceScale,
                title: title(for:),
                onJump: jumpToSection(_:),
                onLocate: locateCurrentSession
            )
        }
        .overlay(alignment: .bottom) {
            MacSidebarBottomDockOverlay(
                feed: feed,
                sectionDock: sectionDock,
                sections: sections,
                interfaceScale: interfaceScale,
                title: title(for:),
                onJump: jumpToSection(_:),
                onLocate: locateCurrentSession
            )
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            MacSidebarFooterBar(
                batchSelectedKeys: batchSelectedKeys,
                metadataEpoch: batchSelectedKeys.count > 1 ? feed.listStore.metadataEpoch : 0,
                isBatchRunning: workspace.batch.isRunning,
                batchCompleted: workspace.batch.completed,
                batchTotal: workspace.batch.total,
                interfaceScale: interfaceScale,
                batchMenu: { AnyView(sessionMenu(orderedSessions(for: batchSelectedKeys))) },
                onClearBatch: clearBatchSelection,
                onPair: onPair
            )
            .equatable()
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
            if !expansion(for: section).wrappedValue {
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


    /// Titles, previews, timestamps and attention update in place. Selection
    /// and disclosure state are owned outside the native list lifetime.
    enum StructureBuild: Equatable {
        case date(Int)
        case smart(Int)
    }

    enum StructureEntry: Hashable {
        case section(String)
        case session(String)
        case previewControl(String)
    }

    private func listStructure(_ sections: [DesktopSidebarProjection.Section],
                               expanded: Set<String>? = nil) -> [StructureEntry] {
        let expandedIDs = expanded ?? self.expandedIDs(in: sections)
        let build: StructureBuild = isSmartModeActive ? .smart(orderBox.smartBuilds) : .date(orderBox.projection.buildCount)
        if orderBox.cachedStructureBuild == build,
           orderBox.cachedFullGroups == expandedSmartGroupFullIDs,
           orderBox.cachedStructureExpanded == expandedIDs {
            return orderBox.cachedStructure
        }
        var entries: [StructureEntry] = []
        entries.reserveCapacity(sections.count + orderBox.liveVisibleKeys.count)
        for section in sections {
            entries.append(.section(section.id))
            if expandedIDs.contains(section.id) {
                let displayed = visibleItems(for: section)
                for item in displayed { entries.append(.session(item.session.key)) }
                if hasPreviewControl(section, displayed: displayed.count) {
                    entries.append(.previewControl(section.id))
                }
            }
        }
        orderBox.cachedStructureBuild = build
        orderBox.cachedFullGroups = expandedSmartGroupFullIDs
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
        let hoverItem = MacSessionHoverItem(
            session: session,
            interfaceScale: interfaceScale
        )
        return MacSessionRow(
            session: session,
            splitHelp: split.map(splitHelp),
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
    func sessionMenu(_ targets: [SessionSummary]) -> some View {
        if targets.count == 1, let session = targets.first {
            MacSessionMenuItems(session: session, allowPin: !isSmartModeActive)
        } else if targets.count > 1 {
            MacBatchSessionMenuItems(targets: targets, canMutate: canCreate, allowPin: !isSmartModeActive) { action, items in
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

    var sidebarSections: [DesktopSidebarProjection.Section] {
        if isSmartModeActive {
            let store = feed.listStore
            let input = SmartInput(
                hostID: feed.host.hostID, store: ObjectIdentifier(store),
                windowRevision: store.windowRevision, metadataEpoch: store.metadataEpoch,
                installed: store.installedRuntimeIDs, snapshot: smartListFeed?.snapshot,
                layout: sidebarLayout, runtimes: runtimeFilter, projects: projectFilter,
                hasScope: hasActiveScope
            )
            let now = Date().timeIntervalSince1970
            if orderBox.smartInput == input,
               now >= orderBox.smartValidFrom, now <= orderBox.smartValidThrough {
                trackSmartSectionMoves(sections: orderBox.smartSections, hasActiveScope: input.hasScope)
                return orderBox.smartSections
            }
            let scoped = SessionListFiltering.apply(
                sessions: sessions, runtimes: input.runtimes, projects: input.projects
            )
            orderBox.smartBuilds += 1
            let raw = DesktopSidebarProjection.smartSections(
                snapshot: input.snapshot,
                sessions: scoped,
                layout: input.layout,
                allowEmbeddedFallback: !input.hasScope,
                installedRuntimeIDs: input.installed,
                isDeleted: store.isDeleted,
                resolveKey: store.resolvedKey,
                now: now
            )
            // When the server supplies ordered `sections`, consume them verbatim;
            // client-side stabilization is only for the legacy bucket fallback.
            let sections: [DesktopSidebarProjection.Section]
            if input.snapshot?.sections != nil {
                sections = raw
            } else {
                sections = orderBox.smartOrder.stabilize(
                    hostID: feed.host.hostID,
                    sections: raw,
                    hasSnapshot: input.snapshot != nil,
                    resolveKey: store.resolvedKey,
                    sectionID: \.id,
                    isMovableGroup: { section in
                        switch section.kind {
                        case .smartGroup, .smartFallback: true
                        default: false
                        }
                    },
                    sectionLastActive: { $0.items.map(\.session.mtime).max() ?? 0 },
                    items: \.items,
                    itemKey: \.session.key,
                    itemTime: \.session.mtime,
                    rebuildSection: { section, items in
                        DesktopSidebarProjection.Section(kind: section.kind, items: items)
                    }
                )
            }
            // The optimistic live-session staging rule also changes with time,
            // even without a new snapshot, window revision or alias event.
            let window = SessionListStore.Section.optimisticStagingRecencyWindow
            orderBox.smartValidFrom = now
            orderBox.smartValidThrough = scoped.lazy.filter(\.live).map { $0.mtime + window }
                .filter { $0 >= now }.min() ?? .infinity
            orderBox.smartInput = input
            orderBox.smartSections = sections
            orderBox.smartDefaults.removeAll(keepingCapacity: true)
            orderBox.smartPreviews.removeAll(keepingCapacity: true)
            let ids = sections.compactMap { section -> String? in
                switch section.kind {
                case .smartGroup, .smartFallback: section.id
                default: nil
                }
            }
            for section in sections {
                switch section.kind {
                case .smartGroup, .smartFallback:
                    if SessionPresentation.defaultSmartSectionExpanded(
                        sectionID: section.id, sessions: section.items.lazy.map(\.session),
                        orderedSmartSectionIDs: ids, defaultExpandedCount: Self.smartDefaultExpandedGroupCount
                    ) { orderBox.smartDefaults.insert(section.id) }
                default: break
                }
                if case .smartGroup = section.kind, !input.hasScope,
                   section.items.count > Self.smartGroupPreviewLimit {
                    orderBox.smartPreviews[section.id] = SessionPresentation.smartGroupPreviewItems(
                        section.items, previewLimit: Self.smartGroupPreviewLimit, session: \.session
                    )
                }
            }
            trackSmartSectionMoves(sections: sections, hasActiveScope: input.hasScope)
            return sections
        }
        orderBox.order.reconcileAliases(resolveKey: feed.listStore.resolvedKey)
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

    private func isFlatSoleOther(_ sections: [DesktopSidebarProjection.Section]) -> Bool {
        guard sections.count == 1, case .smartFallback = sections[0].kind else { return false }
        return true
    }

    private func trackSmartSectionMoves(
        sections: [DesktopSidebarProjection.Section],
        hasActiveScope: Bool
    ) {
        var active = selectedKeys
        if let focused = workspace.focusedKey { active.insert(focused) }
        orderBox.smartReveal.record(
            activeKeys: active,
            membership: sections.map { section in
                (id: section.id, keys: section.items.map(\.session.key))
            }
        ) { key, newSectionID in
            guard !isFlatSoleOther(sections),
                  let destination = sections.first(where: { $0.id == newSectionID }) else { return }
            let baseDefault: Bool
            switch destination.kind {
            case .smartGroup, .smartFallback:
                baseDefault = orderBox.smartDefaults.contains(destination.id)
            default:
                baseDefault = true
            }
            let baseExpanded = sectionExpansion.isExpanded(
                destination.id,
                hasActiveScope: hasActiveScope,
                defaultExpanded: baseDefault
            )
            if !baseExpanded {
                orderBox.smartReveal.markAutoExpanded(sectionID: destination.id)
            }
            if case .smartGroup = destination.kind,
               !hasActiveScope,
               destination.items.count > Self.smartGroupPreviewLimit,
               let idx = destination.items.firstIndex(where: { $0.session.key == key }),
               idx >= Self.smartGroupPreviewLimit,
               !expandedSmartGroupFullIDs.contains(destination.id) {
                orderBox.smartReveal.markAutoExpanded(sectionID: destination.id, full: true)
            }
        }
    }

    private func expandedIDs(in sections: [DesktopSidebarProjection.Section]) -> Set<String> {
        Set(sections.compactMap { expansion(for: $0).wrappedValue ? $0.id : nil })
    }

    var visibleKeys: Set<String> {
        let sections = sidebarSections
        return visibleKeys(in: sections, expanded: expandedIDs(in: sections))
    }

    private func visibleKeys(in sections: [DesktopSidebarProjection.Section], expanded: Set<String>) -> Set<String> {
        let build: StructureBuild = isSmartModeActive ? .smart(orderBox.smartBuilds) : .date(orderBox.projection.buildCount)
        if orderBox.cachedVisibleBuild == build,
           orderBox.cachedVisibleFullGroups == expandedSmartGroupFullIDs,
           orderBox.cachedVisibleExpanded == expanded {
            return orderBox.cachedVisibleKeys
        }
        let keys: Set<String>
        if isSmartModeActive {
            var set = Set<String>()
            for section in sections where expanded.contains(section.id) {
                set.formUnion(visibleItems(for: section).lazy.map(\.session.key))
            }
            keys = set
        } else {
            keys = orderBox.projection.visibleKeys(expanding: expanded)
        }
        orderBox.cachedVisibleBuild = build
        orderBox.cachedVisibleFullGroups = expandedSmartGroupFullIDs
        orderBox.cachedVisibleExpanded = expanded
        orderBox.cachedVisibleKeys = keys
        return keys
    }

    private func dockDescriptors(
        for sections: [DesktopSidebarProjection.Section],
        expanded: Set<String>
    ) -> [MacSidebarSectionDockBridge.SectionDescriptor] {
        let build: StructureBuild = isSmartModeActive ? .smart(orderBox.smartBuilds) : .date(orderBox.projection.buildCount)
        if orderBox.cachedDescriptorsBuild == build,
           orderBox.cachedDescriptorsFullGroups == expandedSmartGroupFullIDs,
           orderBox.cachedDescriptorsExpanded == expanded {
            return orderBox.cachedDescriptors
        }
        let built: [MacSidebarSectionDockBridge.SectionDescriptor] = isFlatSoleOther(sections) ? [] : sections.map {
            let displayed = visibleItems(for: $0)
            return .init(
                id: $0.id,
                isPinned: $0.kind == .pinned,
                isToday: $0.kind == .bucket(.today),
                isExpanded: expanded.contains($0.id),
                hasPreviewControl: hasPreviewControl($0, displayed: displayed.count),
                displayItemKeys: displayed.map(\.session.key)
            )
        }
        orderBox.cachedDescriptorsBuild = build
        orderBox.cachedDescriptorsFullGroups = expandedSmartGroupFullIDs
        orderBox.cachedDescriptorsExpanded = expanded
        orderBox.cachedDescriptors = built
        return built
    }

    private var selectedSessions: [SessionSummary] { orderedSessions(for: selectedKeys) }

    func orderedSessions(for keys: Set<String>) -> [SessionSummary] {
        sidebarSections.flatMap(\.items).map(\.session).filter { keys.contains($0.key) }
    }

    private func keepingCurrentSession(_ keys: Set<String>) -> Set<String> {
        let visible = visibleKeys
        let surviving = keys.intersection(visible)
        guard surviving.isEmpty, let key = workspace.focusedKey, visible.contains(key) else { return surviving }
        return [key]
    }

    func clearBatchSelection() {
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
                // Only pointer gestures inside the sidebar list or keyboard navigation
                // while the sidebar list holds first responder may change selection or
                // switch the active pane; AppKit structural diff callbacks while typing
                // in the composer or receiving background snapshots must reconcile back.
                guard NativeSidebarSelection.isUserInitiatedSidebarInteraction() else {
                    let reconciled = keepingCurrentSession([])
                    if selectedKeys != reconciled {
                        selectedKeys = reconciled
                        orderBox.liveSelectedKeys = reconciled
                    }
                    NativeSidebarSelection.reconcileAllSelections(singleSelection: reconciled.count <= 1)
                    return
                }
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
                onSelectCodingSession()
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

    func toggleSection(_ section: DesktopSidebarProjection.Section) {
        orderBox.smartReveal.clearAutoExpansion(for: section.id)
        expansion(for: section).wrappedValue.toggle()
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

    func visibleItems(for section: DesktopSidebarProjection.Section) -> [DesktopSidebarProjection.Item] {
        guard case .smartGroup = section.kind,
              !hasActiveScope,
              !expandedSmartGroupFullIDs.contains(section.id),
              !orderBox.smartReveal.isAutoFull(section.id),
              section.items.count > Self.smartGroupPreviewLimit else {
            return section.items
        }
        return orderBox.smartPreviews[section.id] ?? section.items
    }

    private func hasPreviewControl(_ section: DesktopSidebarProjection.Section, displayed: Int) -> Bool {
        guard case .smartGroup = section.kind, !hasActiveScope,
              section.items.count > Self.smartGroupPreviewLimit else { return false }
        return displayed < section.items.count
            || expandedSmartGroupFullIDs.contains(section.id)
            || orderBox.smartReveal.isAutoFull(section.id)
    }

    private var structureAnimationContext: String {
        let mode = isSmartModeActive ? "smart" : "date"
        let snapshot = isSmartModeActive && smartListFeed?.snapshot != nil ? "ready" : "pending"
        return "\(feed.host.hostID)|\(mode)|\(snapshot)"
    }

    /// Stable ordered identities of visible sections and rows. Content-only
    /// updates (title, preview, time, status, count) leave this unchanged.
    private func structureSignature(
        for sections: [DesktopSidebarProjection.Section],
        expanded: Set<String>
    ) -> SessionListStructureSignature {
        SessionListStructureSignature(sections: sections.map { section in
            guard expanded.contains(section.id) else {
                return SessionListStructureSignature.Section(id: section.id, rowIDs: [])
            }
            let displayed = visibleItems(for: section)
            var rowIDs = displayed.map(\.session.key)
            if hasPreviewControl(section, displayed: displayed.count) {
                rowIDs.append("control:\(section.id)")
            }
            return SessionListStructureSignature.Section(id: section.id, rowIDs: rowIDs)
        })
    }

    private func headerStyle(for section: DesktopSidebarProjection.Section) -> MacSidebarSectionHeaderContent.HeaderStyle {
        MacSidebarSectionDockStack.headerStyle(for: section.kind)
    }

    func expansion(for section: DesktopSidebarProjection.Section) -> Binding<Bool> {
        let defaultExpanded: Bool
        switch section.kind {
        case .pinned, .bucket(.today), .smartPinnedActive:
            defaultExpanded = true
        case .smartGroup, .smartFallback:
            defaultExpanded = orderBox.smartDefaults.contains(section.id)
        case .bucket:
            defaultExpanded = false
        }
        return Binding(
            get: {
                if orderBox.smartReveal.isAutoExpanded(section.id) { return true }
                return sectionExpansion.isExpanded(
                    section.id,
                    hasActiveScope: hasActiveScope,
                    defaultExpanded: defaultExpanded
                )
            },
            set: { expanded in
                orderBox.smartReveal.clearAutoExpansion(for: section.id)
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
        case .smartPinnedActive: String(localized: "sessions.smart.pinned_active")
        case .smartGroup(_, let name, _): name
        case .smartFallback: String(localized: "sessions.smart.fallback")
        }
    }

    private func sectionHelp(for section: DesktopSidebarProjection.Section) -> String {
        if case .smartGroup(_, _, let desc) = section.kind { return desc }
        return ""
    }

    private var canCreate: Bool {
        appModel.isConnected(to: feed.host) && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }

}

/// Isolates `workspace.focusedKey` observation for `MacSidebarSectionDockBridge`
/// so pane switches never force a second full `MacSidebar.body` pass.
private struct MacSidebarDockBridgeObserver: View {
    @Environment(MacWorkspace.self) private var workspace
    let feed: HostSessionFeed
    let state: MacSidebarSectionDockState
    let descriptors: [MacSidebarSectionDockBridge.SectionDescriptor]
    let rowHeight: CGFloat

    private var focusedSession: SessionSummary? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return feed.listStore.session(for: key)
    }

    var body: some View {
        let focused = focusedSession
        MacSidebarSectionDockBridge(
            state: state,
            descriptors: descriptors,
            rowHeight: rowHeight,
            focusedSessionKey: focused?.key,
            hasFocusedSession: focused != nil
        )
    }
}

/// Isolates top sticky-dock and locate-pill observation from `MacSidebar.list`
/// so crossing section boundaries during scroll never invalidates the sidebar list.
private struct MacSidebarTopDockOverlay: View {
    @Environment(MacWorkspace.self) private var workspace
    let feed: HostSessionFeed
    let sectionDock: MacSidebarSectionDockState
    let sections: [DesktopSidebarProjection.Section]
    let interfaceScale: CGFloat
    let title: (DesktopSidebarProjection.Section) -> String
    let onJump: (DesktopSidebarProjection.Section) -> Void
    let onLocate: () -> Void

    private var focusedSession: SessionSummary? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return feed.listStore.session(for: key)
    }

    private func dockedSections(for ids: [String]) -> [DesktopSidebarProjection.Section] {
        guard !ids.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    var body: some View {
        let visibility = sectionDock.focusedVisibility
        VStack(spacing: 0) {
            MacSidebarSectionDockStack(
                edge: .top,
                sections: dockedSections(for: sectionDock.topIDs),
                title: title,
                interfaceScale: interfaceScale,
                onJump: onJump
            )
            if let active = focusedSession, visibility == .above {
                MacSidebarLocatePill(
                    session: active,
                    visibility: .above,
                    interfaceScale: interfaceScale,
                    action: onLocate
                )
                .padding(.top, 8 * interfaceScale)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(MacMotion.state, value: visibility)
    }
}

/// Isolates bottom sticky-dock and locate-pill observation from `MacSidebar.list`.
private struct MacSidebarBottomDockOverlay: View {
    @Environment(MacWorkspace.self) private var workspace
    let feed: HostSessionFeed
    let sectionDock: MacSidebarSectionDockState
    let sections: [DesktopSidebarProjection.Section]
    let interfaceScale: CGFloat
    let title: (DesktopSidebarProjection.Section) -> String
    let onJump: (DesktopSidebarProjection.Section) -> Void
    let onLocate: () -> Void

    private var focusedSession: SessionSummary? {
        guard let key = workspace.focusedKey, !ProjectShell.isShellKey(key) else { return nil }
        return feed.listStore.session(for: key)
    }

    private func dockedSections(for ids: [String]) -> [DesktopSidebarProjection.Section] {
        guard !ids.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    var body: some View {
        let visibility = sectionDock.focusedVisibility
        VStack(spacing: 0) {
            if let active = focusedSession, visibility == .below || visibility == .hidden {
                MacSidebarLocatePill(
                    session: active,
                    visibility: visibility,
                    interfaceScale: interfaceScale,
                    action: onLocate
                )
                .padding(.bottom, 10 * interfaceScale)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            MacSidebarSectionDockStack(
                edge: .bottom,
                sections: dockedSections(for: sectionDock.bottomIDs),
                title: title,
                interfaceScale: interfaceScale,
                onJump: onJump
            )
        }
        .animation(MacMotion.state, value: visibility)
    }
}

/// Equatable barrier around the sidebar search field and quick filter strip so
/// session clicks and section expand/collapse skip rebuilding filter controls.
private struct MacSidebarHeaderBar: View, Equatable {
    let hostID: String
    let windowRevision: UInt64
    let metadataEpoch: UInt64
    let sessions: [SessionSummary]
    let filter: String
    let quickFilter: SessionQuickFilter
    let runtimeFilter: Set<SessionRuntimeFilter>
    let projectFilter: Set<SessionProjectFilter>
    let hostRuntimes: [RuntimeEntry]
    let smartAvailable: Bool
    let smartEnabled: Bool
    let smartCount: Int
    let interfaceScale: CGFloat
    let filterBinding: Binding<String>
    let quickFilterBinding: Binding<SessionQuickFilter>
    let runtimeFilterBinding: Binding<Set<SessionRuntimeFilter>>
    let projectFilterBinding: Binding<Set<SessionProjectFilter>>
    let smartEnabledBinding: Binding<Bool>
    let onSubmit: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hostID == rhs.hostID
            && lhs.windowRevision == rhs.windowRevision
            && lhs.metadataEpoch == rhs.metadataEpoch
            && lhs.filter == rhs.filter
            && lhs.quickFilter == rhs.quickFilter
            && lhs.runtimeFilter == rhs.runtimeFilter
            && lhs.projectFilter == rhs.projectFilter
            && lhs.hostRuntimes == rhs.hostRuntimes
            && lhs.smartAvailable == rhs.smartAvailable
            && lhs.smartEnabled == rhs.smartEnabled
            && lhs.smartCount == rhs.smartCount
            && lhs.interfaceScale == rhs.interfaceScale
    }

    var body: some View {
        MacSidebarHeaderContainer {
            VStack(spacing: Space.sm * interfaceScale) {
                MacSidebarSearchField(
                    text: filterBinding,
                    prompt: String(localized: "mac.sidebar.filter"),
                    onSubmit: onSubmit
                )
                .frame(height: 28 * interfaceScale)
                MacSidebarFilters(
                    sessions: sessions,
                    quickFilter: quickFilterBinding,
                    runtimes: runtimeFilterBinding,
                    projects: projectFilterBinding,
                    hostRuntimes: hostRuntimes,
                    smartAvailable: smartAvailable,
                    smartEnabled: smartEnabledBinding,
                    smartCount: smartCount
                )
                .id(hostID)
            }
            .interfacePadding(.horizontal, Space.md)
            .interfacePadding(.top, 4)
            .interfacePadding(.bottom, 8)
        }
    }
}

/// Equatable barrier around the bottom machine-switcher / batch-actions bar so
/// single-session switches never re-evaluate the footer or machine menu.
private struct MacSidebarFooterBar: View, Equatable {
    @Environment(MacCommandCenter.self) private var commands
    let batchSelectedKeys: Set<String>
    let metadataEpoch: UInt64
    let isBatchRunning: Bool
    let batchCompleted: Int
    let batchTotal: Int
    let interfaceScale: CGFloat
    let batchMenu: () -> AnyView
    let onClearBatch: () -> Void
    let onPair: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.batchSelectedKeys == rhs.batchSelectedKeys
            && lhs.metadataEpoch == rhs.metadataEpoch
            && lhs.isBatchRunning == rhs.isBatchRunning
            && lhs.batchCompleted == rhs.batchCompleted
            && lhs.batchTotal == rhs.batchTotal
            && lhs.interfaceScale == rhs.interfaceScale
    }

    var body: some View {
        VStack(spacing: Space.sm * interfaceScale) {
            if batchSelectedKeys.count > 1 || isBatchRunning {
                HStack(spacing: Space.sm * interfaceScale) {
                    if isBatchRunning {
                        ProgressView().controlSize(.small)
                        Text("mac.sessions.progress \(batchCompleted) \(batchTotal)")
                    } else {
                        Text("mac.sessions.selected \(batchSelectedKeys.count)")
                    }
                    Spacer(minLength: 0)
                    Menu {
                        batchMenu()
                    } label: {
                        Label("mac.sessions.actions", systemImage: "ellipsis.circle")
                    }
                    .fixedSize()
                    .accessibilityIdentifier("corral.session.selection-actions")
                    .disabled(isBatchRunning)
                    Button(action: onClearBatch) {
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
            if !MacHostCommand.isSandboxed {
                Button("mac.pair_device.menu") { commands.pairDeviceRequest += 1 }
            }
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
                    ConnectionBanner(
                        state: appModel.connectionState,
                        transport: appModel.activeTransport,
                        compact: true,
                        isLocalHost: appModel.selectedHost.map { MacLocalHostRecovery.shared.isSameMachine(host: $0) } ?? false
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(Text("mac.machine_switcher"))
        .accessibilityLabel(Text("mac.machine_switcher"))
    }
}

private struct SidebarBoundsTrackingButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SidebarBoundsTrackingButtonBody(configuration: configuration)
    }
}

private struct SidebarBoundsTrackingButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @State private var controlSize: CGSize = .zero

    var body: some View {
        configuration.label
            .contentShape(.interaction, Rectangle())
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                controlSize = newSize
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onEnded { value in
                        let bounds = CGRect(origin: .zero, size: controlSize)
                        guard bounds.width > 0, bounds.height > 0, bounds.contains(value.location) else {
                            return
                        }
                        configuration.trigger()
                    }
            )
            .accessibilityAction {
                configuration.trigger()
            }
    }
}
