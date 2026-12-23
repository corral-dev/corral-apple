#if os(iOS)
import SwiftUI

/// 会话路由：列表详情跳转与详情页内复制/接力成功后的新会话跳转共用。
/// 从 SessionListView 私有提升到共享，保证详情页 push 新会话时与现有
/// value/item/inspected 三条 navigationDestination 行为一致。
struct SessionRoute: Hashable, Identifiable {
    let key: String
    var id: String { key }
}

/// Adaptive split container hooks (owner decisions 2026-11-01): the list is
/// the sidebar on a regular width and the stack root on a compact one.
struct SessionSplitContext {
    /// Detail-column selection bound to the rows' `NavigationLink(value:)`.
    var selection: Binding<SessionRoute?>
    /// Selects a conversation; `focusComposer` opens it ready for typing.
    var open: (_ route: SessionRoute, _ focusComposer: Bool) -> Void
    /// Opens a newly created session (New Session / Fork / Continue with…),
    /// applying the configured default display mode.
    var openCreated: (_ route: SessionRoute) -> Void = { _ in }
    /// Opens a conversation directly in the requested mode (e.g. Agent Terminal).
    var openMode: (_ route: SessionRoute, _ mode: SessionDetailMode) -> Void = { _, _ in }
    /// Opens a full-text search hit and scrolls the conversation to the matched message.
    var openSearchResult: (_ route: SessionRoute, _ target: FulltextJumpTarget?) -> Void = { _, _ in }
    var showSettings: () -> Void
    var showPairing: () -> Void
    var showQuotas: () -> Void
    var showCoco: () -> Void = {}
    /// Bumped by the empty detail column's New Session action.
    var newSessionRequest: Int
    /// Bumped when a notification tap arrives so list-owned sheets and search dismiss.
    var notificationDismissNonce: Int = 0
    /// The split is collapsed to one stack (compact window width). Read
    /// outside the split: a sidebar column always reports a compact width.
    var isCollapsed: Bool
}

struct SessionListView: View {
    static let listRecheckInterval = HostSessionFeed.listRecheckInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppModel.self) private var appModel
    @Environment(MobileTerminalSessions.self) private var terminals

    let host: HostInfo
    /// Shared live list plumbing (also drives the Mac sidebar).
    @State private var feed: HostSessionFeed
    private var listStore: SessionListStore { feed.listStore }
    /// Unified plain-list canvas: pure white in light mode and deep obsidian
    /// `PageCanvas` in dark mode across filters, rows, headers, and empty tail.
    private var listBackground: Color {
        colorScheme == .dark ? Palette.pageCanvas : Palette.elevatedCanvas
    }
    private var isLoading: Bool { feed.isLoading }
    private var loadError: String? { feed.loadError }

    private let split: SessionSplitContext

    init(host: HostInfo, feed: HostSessionFeed, split: SessionSplitContext) {
        self.host = host
        self.split = split
        _feed = State(initialValue: feed)
    }
    @State private var showNewSession = false
    @State private var pendingCreatedSessionKey: String?
    @State private var hapticScope = HapticScope()
    /// Shared minute clock; only the relative-time leaves observe it.
    @State private var clock = SessionClock()
    /// True while this list is visible; drives live watch bootstrap and teardown.
    @State private var isActiveList = false
    #if DEBUG
    @State private var navigationInspectionStarted = false
    #endif
    /// Date disclosures survive navigation and updates for this host page.
    @State private var sectionExpansion = SessionSectionExpansion()
    /// Quick-filter selections. They live in this view (one instance per host
    /// in the navigation stack, so state is host-scoped) and survive pushing
    /// a conversation and returning. Live updates, refreshes, and reconnects
    /// never reset them; only leaving this host's page discards them.
    @State private var quickFilter: SessionQuickFilter = .all
    @AppStorage("sessions.smartlist.enabled") private var smartEnabled: Bool = true
    @State private var smartListFeed: HostSmartListFeed?
    @State private var smartOrder = SessionPresentation.SmartListStableOrder()
    @State private var smartReveal = SessionPresentation.SmartListRevealTracker()
    @State private var expandedSmartGroupFullIDs: Set<String> = []
    private static let smartGroupPreviewLimit = 3
    private static let smartDefaultExpandedGroupCount = 4
    @State private var runtimeFilter: Set<SessionRuntimeFilter> = []
    @State private var projectFilter: Set<SessionProjectFilter> = []
    @State private var showProjectPicker = false
    /// Stable per-host quick-choice snapshot. Reconciled (never re-sorted)
    /// from the unfiltered host window, so live updates keep positions.
    @State private var projectChoices: [SessionProjectOption] = []
    @State private var isSearchPresented = false
    /// Full-text results for the bottom search field (owner request 2026-10-19).
    @State private var fulltext = FulltextSearchStore()
    @State private var fulltextRetry = 0
    @State private var runtimeCatalog = RuntimeCatalog()
    @State private var isContextActionBusy = false
    @State private var contextActionError: String?
    @State private var transientNotice: ListTransientNotice?
    @State private var transientNoticeTask: Task<Void, Never>?

    private enum ListTransientNotice: Equatable {
        case exporting
        case exported
        case stopping
        case stopped
        case copiedCorralID
        case copiedPath

        var isBusy: Bool {
            switch self {
            case .exporting, .stopping: true
            case .exported, .stopped, .copiedCorralID, .copiedPath: false
            }
        }

        var titleKey: LocalizedStringKey {
            switch self {
            case .exporting: "mac.session.exporting"
            case .exported: "mac.session.exported"
            case .stopping: "sessions.status.stopping"
            case .stopped: "sessions.status.stopped"
            case .copiedCorralID: "session.actions.copied_corral_id"
            case .copiedPath: "session.workspace.copied"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SessionRuntimeFilterRow(
                quickFilter: $quickFilter,
                sessions: windowSessions,
                selected: $runtimeFilter,
                hostRuntimes: effectiveHostRuntimes,
                smartAvailable: smartAvailable,
                smartEnabled: $smartEnabled,
                smartCount: smartListFeed?.snapshot?.groups.count ?? 0
            )
                .padding(.top, Space.xs)
            SessionProjectFilterRow(
                selected: $projectFilter,
                choices: projectChoices,
                selectedOutside: selectedOutsideRecents,
                onMore: { showProjectPicker = true }
            )
            .padding(.bottom, Space.xs)
            .task(id: smartActivationKey) {
                guard smartAvailable && smartEnabled else {
                    smartListFeed?.deactivate()
                    smartOrder.reset()
                    smartReveal.reset()
                    if !smartAvailable { smartListFeed = nil }
                    return
                }
                let activeFeed: HostSmartListFeed
                if let existing = smartListFeed, existing.host.hostID == host.hostID {
                    activeFeed = existing
                } else {
                    smartListFeed?.deactivate()
                    let created = HostSmartListFeed(host: host)
                    smartListFeed = created
                    activeFeed = created
                }
                await activeFeed.activate(appModel: appModel)
            }
            .onChange(of: smartEnabled) { _, enabled in
                if !enabled {
                    smartOrder.reset()
                    smartReveal.reset()
                }
            }
            .onDisappear {
                smartListFeed?.deactivate()
            }
            Divider()
            if showsFulltext {
                fulltextResults
            } else {
            let sections = visibleSections
            let structure = structureSignature(for: sections)
            Group {
                switch SessionListPlaceholderPolicy.resolve(
                sectionsEmpty: sections.isEmpty,
                isLoading: isLoading,
                connected: appModel.isConnected(to: host),
                pendingTapWaiting: false,
                tapMissing: false,
                tapError: false,
                loadFailed: loadError != nil
            ) {
            case .content:
                List(selection: listSelectionBinding) {
                    if let loadError, shouldShowLoadErrorBanner(loadError) {
                        Section {
                            Label(loadError, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                                .font(.footnote)
                                .listRowBackground(listBackground)
                        }
                    }
                    Section {
                        CocoPinnedRow(hostID: host.hostID) {
                            split.showCoco()
                        }
                        .listRowBackground(listBackground)
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                    SessionListSectionContent.render(
                        sections: sections,
                        isExpanded: { isSectionExpanded($0, in: sections) },
                        displaySessions: { visibleSessions(for: $0) },
                        isShowingAll: { section in
                            expandedSmartGroupFullIDs.contains(section.id)
                                || smartReveal.isAutoFull(section.id)
                        },
                        row: { session in
                            sessionRow(session)
                        },
                        header: { section in
                            sectionHeader(section)
                        },
                        accessory: { section, hiddenCount, isShowingAll in
                            if case .smartGroup = section, section.sessions.count > Self.smartGroupPreviewLimit, !hasActiveScope, (hiddenCount > 0 || isShowingAll) {
                                let hiddenMarker = isShowingAll
                                    ? nil
                                    : SessionPresentation.smartGroupHiddenStatusMarker(
                                        section.sessions,
                                        previewLimit: Self.smartGroupPreviewLimit,
                                        session: { $0 }
                                    )
                                Button {
                                    if isShowingAll {
                                        expandedSmartGroupFullIDs.remove(section.id)
                                        smartReveal.clearAutoFull(for: section.id)
                                    } else {
                                        expandedSmartGroupFullIDs.insert(section.id)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: isShowingAll ? "chevron.up" : "chevron.down")
                                            .font(.caption2.weight(.semibold))
                                        if isShowingAll {
                                            Text("sessions.smart.show_less")
                                        } else {
                                            Text(String(format: String(localized: "sessions.smart.show_more"), hiddenCount))
                                            if let hiddenMarker {
                                                Circle()
                                                    .fill(Palette.statusDotColor(for: hiddenMarker))
                                                    .frame(width: 7, height: 7)
                                                    .accessibilityLabel(Text(Palette.statusDotLabel(for: hiddenMarker)))
                                            }
                                        }
                                    }
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(Palette.inkSecondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .selectionDisabled(true)
                                .listRowBackground(listBackground)
                            }
                        }
                    )
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, Space.sm, for: .scrollContent)
                .contentMargins(.bottom, searchBarClearance, for: .scrollContent)
                .listSectionSpacing(isSmartModeActive ? Space.md : Space.sm)
                .environment(\.defaultMinListHeaderHeight, SessionListLayout.sectionHeaderHeight)
                .scrollDismissesKeyboard(.interactively)
                .sessionListStructureAnimation(
                    signature: structure,
                    context: structureAnimationContext
                )
                .refreshable {
                    await refreshSessions(showLoading: false)
                }
            case .loading:
                SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                    ProgressView()
                }
            case .loadFailed:
                let issueKind = ConnectionFailureText.classify(
                    errorMessage: loadError,
                    isLocalHost: false,
                    keychainFailedCopy: String(localized: "connection.keychain_failed"),
                    pairingRequiredCopy: String(localized: "error.pairing_required")
                )
                SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                    ContentUnavailableView {
                        Label(
                            issueKind == .pairingRequired
                                ? String(format: String(localized: "connection.recovery.pairing.title"), host.displayName)
                                : (issueKind == .keychainBlocked
                                    ? String(localized: "connection.recovery.keychain.title")
                                    : String(format: String(localized: "connection.recovery.unreachable.title"), host.displayName)),
                            systemImage: issueKind == .pairingRequired
                                ? "link.badge.plus"
                                : (issueKind == .keychainBlocked ? "key.horizontal" : "wifi.exclamationmark")
                        )
                    } description: {
                        Text(
                            issueKind == .pairingRequired
                                ? "connection.recovery.pairing.remote_desc"
                                : (issueKind == .keychainBlocked
                                    ? "connection.recovery.keychain.remote_desc"
                                    : "connection.recovery.unreachable.desc")
                        )
                    } actions: {
                        if issueKind == .pairingRequired {
                            Button("connection.recovery.action.pair_again") {
                                split.showPairing()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                        } else {
                            Button("connection.recovery.action.try_again") {
                                Task { await refreshSessions(showLoading: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                        }
                    }
                }
            case .tapError, .tapMissing, .empty:
                SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                    if hasActiveScope {
                        ContentUnavailableView {
                            Label("sessions.filter.empty.title", systemImage: "magnifyingglass")
                        } description: {
                            Text(filterScopeDescription)
                        } actions: {
                            Button("sessions.filter.clear") {
                                clearFilters()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                        }
                    } else {
                        ContentUnavailableView(
                            "sessions.empty.title",
                            systemImage: "bubble.left.and.bubble.right"
                        )
                    }
                }
            }
            }
            .environment(\.sessionClock, clock)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { await clock.run() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(listBackground)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: Bindable(listStore).searchQuery,
            isPresented: $isSearchPresented,
            // Side by side, the field sits fixed under the sidebar's title
            // bar: `.sidebar` let iOS 27.1 float it across both columns.
            placement: isCompact ? .automatic : .navigationBarDrawer(displayMode: .always),
            prompt: Text("sessions.search")
        )
        .onSubmit(of: .search) {
            openHighlightedOrFirstSearchResult()
        }
        .modifier(SessionListSystemSearchPlacement(enabled: isCompact))
        .focusedSceneValue(\.corralSearchSessions, CorralCommandAction(id: host.hostID) {
            isSearchPresented = true
        })
        .focusedSceneValue(\.corralNewSession, canCreateSession ? CorralCommandAction(id: host.hostID) {
            showNewSession = true
        } : nil)
        .onChange(of: split.newSessionRequest) { _, _ in showNewSession = true }
        .onChange(of: hasActiveScope) { _, active in
            if !active { sectionExpansion.clearFiltered() }
        }
        .onChange(of: listStore.searchQuery) { _, query in
            scheduleRemoteSearch(query)
        }
        .task(id: fulltextQueryKey) {
            await runFulltextSearch()
        }
        .onChange(of: appModel.clientIdentity) { _, _ in fulltext.invalidate() }
        .onChange(of: listStore.windowSessions, initial: true) { _, window in
            // Reconcile, never re-sort: existing choices keep their positions
            // while labels refresh and genuinely new identities append.
            projectChoices = SessionListFiltering.reconcileChoices(
                current: projectChoices,
                sessions: window
            )
        }
        .toolbar {
            if appModel.isConnected(to: host), appModel.hostCapabilities.hasSubswapPlugin {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: split.showQuotas) {
                        Label("quotas.title", systemImage: "gauge.with.dots.needle.67percent")
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                SessionMachineSwitcher(host: host, onPair: split.showPairing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                // A sheet survives folding; the sidebar never pushes into the detail column.
                Button(action: split.showSettings) {
                    Label("nav.settings", systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNewSession = true
                } label: {
                    Label("sessions.new", systemImage: "plus")
                }
            }
            if #available(iOS 26.0, *), isCompact {
                ToolbarSpacer(.flexible, placement: .bottomBar)
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
            }
        }
        .sheet(isPresented: $showProjectPicker) {
            SessionProjectPickerSheet(
                options: SessionListFiltering.allOptions(sessions: windowSessions),
                hasNoProject: SessionListFiltering.hasNoProject(sessions: windowSessions),
                selected: $projectFilter
            )
        }
        .sheet(isPresented: $showNewSession, onDismiss: {
            openPendingCreatedSessionIfNeeded()
        }) {
            NewSessionSheet(host: host) { session in
                listStore.patchSession(session)
                listStore.rememberOpened(session)
                pendingCreatedSessionKey = session.key
            }
        }
        .task(id: isActiveList) {
            guard isActiveList else { return }
            await bootstrap()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectSearchNavigation"), !navigationInspectionStarted {
                navigationInspectionStarted = true
                Task { await inspectSearchNavigation() }
            }
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectBottomBarSearch") {
                isSearchPresented = true
                if let query = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SEARCH"] {
                    listStore.searchQuery = query
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectNewSession") {
                showNewSession = true
            }
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectProjectPicker") {
                showProjectPicker = true
            }
            if ProcessInfo.processInfo.arguments.contains("-CorralInspectConversation") {
                let requestedKey = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SESSION_KEY"]
                let sessions = listStore.sections.flatMap(\.sessions)
                if let session = sessions.first(where: { requestedKey == nil || $0.key == requestedKey }) {
                    split.open(
                        SessionRoute(key: session.key),
                        ProcessInfo.processInfo.arguments.contains("-CorralInspectKeyboard")
                    )
                }
            }
            #endif
            // Reconcile missed events while this page remains visible.
            await feed.runRecheckLoop()
        }
        .onChange(of: split.notificationDismissNonce) { _, _ in
            showNewSession = false
            showProjectPicker = false
            isSearchPresented = false
        }
        .hapticScope(hapticScope)
        .onAppear {
            isActiveList = true
        }
        .onDisappear {
            isActiveList = false
            transientNoticeTask?.cancel()
            transientNoticeTask = nil
            teardownWatch()
        }
        .task(id: readyClientID) {
            runtimeCatalog.reset()
            await loadRuntimes()
        }
        .overlay(alignment: .bottom) {
            if let transientNotice {
                HStack(spacing: 6) {
                    if transientNotice.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    Text(transientNotice.titleKey)
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 2)
                .padding(.bottom, max(searchBarClearance, Space.md))
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: transientNotice)
        .alert("mac.sessions.action_failed", isPresented: Binding(
            get: { contextActionError != nil },
            set: { if !$0 { contextActionError = nil } }
        )) {
            Button("action.ok", role: .cancel) { contextActionError = nil }
        } message: {
            Text(verbatim: contextActionError ?? "")
        }
    }

    #if DEBUG
    /// Drive the actual detail route without injecting input or editing history.
    @MainActor private func inspectSearchNavigation() async {
        guard let client = appModel.client else { return }
        let search = FulltextSearchStore()
        await search.search("透明", client: client) { appModel.client === $0 }
        let previous = Set(listStore.windowSessions.map(\.key))
        guard let match = search.result?.matches.first(where: { !previous.contains($0.key) }),
              let session = match.session else { return }
        retainSearchResult(session)
        split.open(SessionRoute(key: session.key), false)
        try? await Task.sleep(for: .seconds(3))
        let retained = listStore.windowSessions.contains { $0.key == session.key }
        let report: [String: Any] = ["outsideWindow": true, "detailOpened": split.selection.wrappedValue?.key == session.key,
            "retainedAfterOpen": retained, "key": session.key]
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted])
            .write(to: folder.appendingPathComponent("navigation-inspection.json"), options: .atomic)
        try? await Task.sleep(for: .seconds(12))
        split.selection.wrappedValue = nil
        listStore.searchQuery = ""
        for section in listStore.sections where section.sessions.contains(where: { $0.key == session.key }) {
            sectionExpansion.setExpanded(true, for: section.id, hasActiveScope: false)
        }
    }
    #endif

    // MARK: - Full-text search

    private var activeRuntimeFilterIDs: [String] {
        let installed = Set(effectiveHostRuntimes.map { $0.id.lowercased() })
        let selected = installed.intersection(runtimeFilter.map(\.rawValue))
        return (selected.isEmpty ? installed : selected).sorted()
    }

    private var fulltextQueryKey: FulltextQueryKey {
        FulltextQueryKey(
            query: listStore.searchQuery,
            runtimes: activeRuntimeFilterIDs,
            client: appModel.clientIdentity,
            ready: appModel.isConnected(to: host),
            retry: fulltextRetry
        )
    }

    private func runFulltextSearch() async {
        let query = listStore.searchQuery
        let runtimes = activeRuntimeFilterIDs
        let client = appModel.isConnected(to: host) ? appModel.client : nil
        fulltext.prepare(query, runtimes: runtimes, client: client)
        // Typing (and IME composition) settles before the host is asked.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, client != nil else { return }
        await fulltext.search(query, runtimes: runtimes, client: client) { [appModel] in appModel.client === $0 }
    }

    /// Connected hosts that support `search.fulltext` answer the bottom search;
    /// offline or older hosts keep the local title/project filter.
    private var showsFulltext: Bool {
        isSearching && !fulltext.isUnsupported && appModel.isConnected(to: host)
    }

    /// Hits with a visible summary (the cached record wins over the result's
    /// copy), intersected with the quick filters; host order (newest first).
    private var fulltextRows: [FulltextRow] {
        guard let result = fulltext.result else { return [] }
        let rows = result.matches.compactMap { match -> FulltextRow? in
            guard !listStore.isDeleted(match.key) else { return nil }
            let summary = listStore.session(for: match.key)
                ?? match.session.flatMap { listStore.isRuntimeVisible($0) ? $0 : nil }
            return summary.map { FulltextRow(session: $0, match: match) }
        }
        let kept = Set(quickFilter.apply(
            sessions: rows.map(\.session),
            runtimes: runtimeFilter,
            projects: projectFilter
        ).map(\.key))
        return rows.filter { kept.contains($0.session.key) }
    }

    @ViewBuilder
    private var fulltextResults: some View {
        let rows = fulltextRows
        if let error = fulltext.errorMessage {
            SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                ContentUnavailableView {
                    Label("search.failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: error)
                } actions: {
                    Button("action.retry") { fulltextRetry += 1 }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.accent)
                }
            }
        } else if fulltext.result == nil {
            SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                ProgressView()
            }
        } else if rows.isEmpty,
                  fulltext.hasMore,
                  fulltext.loadMoreError == nil,
                  (fulltext.result?.matches.count ?? 0) < 400 {
            SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                ProgressView()
                    .task(id: fulltext.result?.matches.count ?? 0) {
                        let client = appModel.isConnected(to: host) ? appModel.client : nil
                        await fulltext.loadMore(client: client) { [appModel] in appModel.client === $0 }
                    }
            }
        } else if rows.isEmpty {
            SessionListCenteredState(bottomClearance: placeholderBottomClearance) {
                if quickFilter != .all || !runtimeFilter.isEmpty || !projectFilter.isEmpty {
                    ContentUnavailableView {
                        Label("sessions.filter.empty.title", systemImage: "magnifyingglass")
                    } description: {
                        Text(filterScopeDescription)
                    } actions: {
                        Button("sessions.filter.clear") { clearFilters() }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.accent)
                    }
                } else {
                    ContentUnavailableView.search(text: listStore.searchQuery)
                }
            }
        } else {
            List(selection: listSelectionBinding) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let jumpTarget = FulltextJumpTarget(
                        line: row.match.lines.first,
                        query: listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    SessionListItem(
                        session: row.session,
                        onPin: { Task { await togglePin(row.session) } },
                        onStop: { Task { await stopSession(row.session) } },
                        onDelete: { target in Task { await deleteSession(target) } },
                        onOpen: isCompact ? {
                            retainSearchResult(row.session)
                            split.openSearchResult(SessionRoute(key: row.session.key), jumpTarget)
                        } : nil,
                        contextActions: contextActions(for: row.session)
                    ) {
                        FulltextResultRow(session: row.session, match: row.match)
                    }
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded {
                            retainSearchResult(row.session)
                            split.openSearchResult(SessionRoute(key: row.session.key), jumpTarget)
                        }
                    )
                    .listRowBackground(listBackground)
                    .onAppear {
                        retainSearchResult(row.session)
                        if index >= max(0, rows.count - 6), fulltext.hasMore, !fulltext.isLoadingMore, fulltext.loadMoreError == nil {
                            Task {
                                let client = appModel.isConnected(to: host) ? appModel.client : nil
                                await fulltext.loadMore(client: client) { [appModel] in appModel.client === $0 }
                            }
                        }
                    }
                }
                fulltextLoadMoreFooter
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, Space.sm, for: .scrollContent)
            .contentMargins(.bottom, searchBarClearance, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .onKeyPress(.return) {
                openHighlightedOrFirstSearchResult()
                return .handled
            }
        }
    }

    @ViewBuilder
    private var fulltextLoadMoreFooter: some View {
        if fulltext.isLoadingMore {
            HStack(spacing: Space.sm) {
                ProgressView()
                Text("search.loading_more")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .listRowInsets(SessionListLayout.rowInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(listBackground)
        } else if let loadError = fulltext.loadMoreError {
            HStack(spacing: Space.sm) {
                Text(verbatim: loadError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("action.retry") {
                    Task {
                        let client = appModel.isConnected(to: host) ? appModel.client : nil
                        await fulltext.loadMore(client: client) { [appModel] in appModel.client === $0 }
                    }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
                .tint(Palette.accent)
            }
            .listRowInsets(SessionListLayout.rowInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(listBackground)
        } else if fulltext.hasMore {
            Button {
                Task {
                    let client = appModel.isConnected(to: host) ? appModel.client : nil
                    await fulltext.loadMore(client: client) { [appModel] in appModel.client === $0 }
                }
            } label: {
                Text("search.load_more \(fulltext.remainingCount)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.plain)
            .listRowInsets(SessionListLayout.rowInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(listBackground)
            .onAppear {
                guard fulltext.hasMore, !fulltext.isLoadingMore, fulltext.loadMoreError == nil else { return }
                Task {
                    let client = appModel.isConnected(to: host) ? appModel.client : nil
                    await fulltext.loadMore(client: client) { [appModel] in appModel.client === $0 }
                }
            }
        } else if fulltext.paginationUnsupported, let result = fulltext.result, result.total > result.matches.count {
            Text("search.more \(result.total - result.matches.count)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowInsets(SessionListLayout.rowInsets)
                .listRowSeparator(.hidden)
                .listRowBackground(listBackground)
        }
    }

    private func openHighlightedOrFirstSearchResult() {
        let query = listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if showsFulltext {
            let rows = fulltextRows
            guard !rows.isEmpty else { return }
            let selectedKey = split.selection.wrappedValue?.key
            let targetRow = rows.first { $0.session.key == selectedKey } ?? rows[0]
            retainSearchResult(targetRow.session)
            let jumpTarget = FulltextJumpTarget(line: targetRow.match.lines.first, query: query)
            split.openSearchResult(SessionRoute(key: targetRow.session.key), jumpTarget)
        } else {
            let visible = visibleSections.flatMap(\.sessions)
            guard !visible.isEmpty else { return }
            let selectedKey = split.selection.wrappedValue?.key
            let session = visible.first { $0.key == selectedKey } ?? visible[0]
            retainSearchResult(session)
            split.open(SessionRoute(key: session.key), false)
        }
    }

    /// Results can come from history outside the loaded list window; keep the
    /// record (without list membership) so the row's link can open it.
    private func retainSearchResult(_ session: SessionSummary) {
        let isNew = listStore.session(for: session.key) == nil
        listStore.rememberOpened(session)
        if isNew { listStore.applySessionEvent(session) }
    }

    private func openPendingCreatedSessionIfNeeded() {
        guard let key = pendingCreatedSessionKey else { return }
        pendingCreatedSessionKey = nil
        // Sheet dismiss animation first, then push chat so focus sticks.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            split.openCreated(SessionRoute(key: key))
        }
    }

    /// The floating bottom search field must never rest on top of the last row.
    /// A side-by-side sidebar keeps its search field at the top, so it needs none.
    private var searchBarClearance: CGFloat {
        if #available(iOS 26.0, *), isCompact { Space.xl } else { 0 }
    }

    /// Empty/error states shrink inside the keyboard-safe area, which on compact
    /// iOS 26+ omits the floating bottom `.searchable` bar height when open.
    private var placeholderBottomClearance: CGFloat {
        if #available(iOS 26.0, *), isCompact {
            isSearchPresented ? 88 : searchBarClearance
        } else {
            0
        }
    }

    /// A collapsed split (iPhone, folded Duo, narrow windows) keeps the bottom
    /// minimized search; a side-by-side sidebar searches from its top.
    private var isCompact: Bool { split.isCollapsed }

    /// Regular width binds List selection for side-by-side highlight; compact
    /// width drives navigation explicitly via row Button to avoid UIKit/SwiftUI
    /// NavigationSplitView selection desync when rapidly entering and returning.
    private var listSelectionBinding: Binding<SessionRoute?> {
        Binding(
            get: { isCompact ? nil : split.selection.wrappedValue },
            set: { next in
                guard !isCompact else { return }
                split.selection.wrappedValue = next
            }
        )
    }

    /// Store sections intersected with the runtime/project quick filters.
    /// Search is already applied inside the store; counts and headers below
    /// always describe exactly these rows.
    private var smartAvailable: Bool {
        appModel.isConnected(to: host) && appModel.hostCapabilities.hasSmartlistPlugin
    }

    private var isSmartModeActive: Bool {
        smartAvailable && smartEnabled && !isSearching
    }

    private var smartActivationKey: String {
        let clientToken = appModel.client.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        return "\(host.hostID)|\(appModel.connectedHostID ?? "")|\(clientToken)|\(smartAvailable)|\(smartEnabled)"
    }

    private var visibleSections: [SessionListStore.Section] {
        if isSmartModeActive {
            let scoped = SessionListFiltering.apply(
                sessions: windowSessions,
                runtimes: runtimeFilter,
                projects: projectFilter
            )
            let raw = SessionListStore.Section.smartSections(
                snapshot: smartListFeed?.snapshot,
                sessions: scoped,
                allowEmbeddedFallback: !hasActiveScope,
                installedRuntimeIDs: listStore.installedRuntimeIDs,
                isDeleted: { listStore.isDeleted($0) },
                resolveKey: { listStore.resolvedKey($0) }
            )
            // When the server supplies ordered `sections`, consume them verbatim;
            // client-side stabilization is only for the legacy bucket fallback.
            let sections: [SessionListStore.Section]
            if smartListFeed?.snapshot?.sections != nil {
                sections = raw
            } else {
                sections = smartOrder.stabilize(
                    hostID: host.hostID,
                    sections: raw,
                    hasSnapshot: smartListFeed?.snapshot != nil,
                    resolveKey: { listStore.resolvedKey($0) },
                    sectionID: \.id,
                    isMovableGroup: { section in
                        switch section {
                        case .smartGroup, .smartFallback: true
                        default: false
                        }
                    },
                    sectionLastActive: { $0.sessions.map(\.mtime).max() ?? 0 },
                    items: \.sessions,
                    itemKey: \.key,
                    itemTime: \.mtime,
                    rebuildSection: { section, sessions in
                        switch section {
                        case let .smartGroup(id, name, desc, _):
                            .smartGroup(id: id, name: name, desc: desc, sessions: sessions)
                        case .smartFallback:
                            .smartFallback(sessions)
                        default:
                            section
                        }
                    }
                )
            }
            trackSmartSectionMoves(sections: sections)
            return sections
        }
        return quickFilter.apply(
            to: listStore.sections,
            runtimes: runtimeFilter,
            projects: projectFilter
        )
    }

    private var structureAnimationContext: String {
        let mode = isSmartModeActive ? "smart" : "date"
        let snapshot = isSmartModeActive && smartListFeed?.snapshot != nil ? "ready" : "pending"
        return "\(host.hostID)|\(mode)|\(snapshot)"
    }

    /// Stable ordered identities of visible sections and rows. Content-only
    /// updates (title, preview, time, status, count) leave this unchanged.
    private func structureSignature(for sections: [SessionListStore.Section]) -> SessionListStructureSignature {
        SessionListStructureSignature(sections: sections.map { section in
            let expanded = isSectionExpanded(section, in: sections)
            guard expanded else {
                return SessionListStructureSignature.Section(id: section.id, rowIDs: [])
            }
            let displaySessions = visibleSessions(for: section)
            let hiddenCount = section.sessions.count - displaySessions.count
            let isShowingAll = expandedSmartGroupFullIDs.contains(section.id)
                || smartReveal.isAutoFull(section.id)
            var rowIDs = displaySessions.map(\.key)
            if case .smartGroup = section,
               section.sessions.count > Self.smartGroupPreviewLimit,
               !hasActiveScope,
               (hiddenCount > 0 || isShowingAll) {
                rowIDs.append("control:\(section.id)")
            }
            return SessionListStructureSignature.Section(id: section.id, rowIDs: rowIDs)
        })
    }

    /// Unfiltered host window backing the project choices, so text search
    /// narrows only the displayed rows while choices stay available.
    private var windowSessions: [SessionSummary] {
        listStore.windowSessions
    }

    /// Every selected project outside the quick set remains directly reachable,
    /// ordered most-recently-used first.
    private var selectedOutsideRecents: [SessionProjectOption] {
        let rankByPath = Dictionary(
            uniqueKeysWithValues: SessionListFiltering.allOptions(sessions: windowSessions)
                .enumerated()
                .map { ($0.element.path, $0.offset) }
        )
        return projectFilter.compactMap { selection -> String? in
            guard case .project(let path) = selection,
                  !projectChoices.contains(where: { $0.path == path }) else { return nil }
            return path
        }.sorted { lhs, rhs in
            let l = rankByPath[lhs] ?? Int.max
            let r = rankByPath[rhs] ?? Int.max
            if l != r { return l < r }
            return lhs < rhs
        }.map {
            SessionListFiltering.option(for: $0, sessions: windowSessions)
        }
    }

    /// Any narrowing: a filter dimension or text search.
    private var hasActiveScope: Bool {
        quickFilter != .all || !runtimeFilter.isEmpty || !projectFilter.isEmpty || isSearching
    }

    /// Human-readable filtered scope for the empty-results description:
    /// runtime and project names plus the quoted search text when searching.
    /// Brand and project names need no localization; All/home do.
    private var filterScopeDescription: String {
        let all = String(localized: String.LocalizationValue("sessions.filter.all"))
        let runtimeNames = SessionRuntimeFilter.ordered.filter {
            runtimeFilter.contains($0)
        }.map { Palette.runtimeDisplayName($0.rawValue) }
        let runtimeName = runtimeNames.isEmpty ? all : runtimeNames.joined(separator: ", ")
        let projectNames = projectFilter.map { selection -> String in
            switch selection {
            case .all: all
            case .noProject: String(
                    localized: String.LocalizationValue("sessions.filter.project.none")
                )
            case .project(let path):
                path == "~"
                    ? String(localized: String.LocalizationValue("sessions.project.home"))
                    : SessionListFiltering.option(for: path, sessions: windowSessions).label
            }
        }.sorted()
        let projectName = projectNames.isEmpty ? all : projectNames.joined(separator: ", ")
        var scope = "\(runtimeName) · \(projectName)"
        if quickFilter != .all {
            scope = String(localized: String.LocalizationValue(quickFilter.titleKey)) + " · " + scope
        }
        let query = listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            scope += " · “\(query)”"
        }
        return scope
    }

    private func clearFilters() {
        quickFilter = .all
        runtimeFilter.removeAll()
        projectFilter.removeAll()
        listStore.searchQuery = ""
    }

    private func sectionTitle(_ section: SessionListStore.Section) -> String {
        // 移动端没有分组概念：置顶区标题就是纯标题，不再按桌面分屏组拼 emoji。
        switch section {
        case .waiting: String(localized: "sessions.section.waiting")
        case .pinned: String(localized: "sessions.section.pinned")
        case .today: String(localized: "sessions.section.today")
        case .yesterday: String(localized: "sessions.section.yesterday")
        case .earlier: String(localized: "sessions.section.earlier")
        case .smartPinnedActive: String(localized: "sessions.smart.pinned_active")
        case let .smartGroup(_, name, _, _): name
        case .smartFallback: String(localized: "sessions.smart.fallback")
        }
    }

    private var isSearching: Bool {
        !listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func trackSmartSectionMoves(sections: [SessionListStore.Section]) {
        var active = Set<String>()
        if let selected = split.selection.wrappedValue?.key { active.insert(selected) }
        if let created = pendingCreatedSessionKey { active.insert(created) }
        smartReveal.record(
            activeKeys: active,
            membership: sections.map { section in
                (id: section.id, keys: section.sessions.map(\.key))
            }
        ) { key, newSectionID in
            guard !SessionListSectionContent.isFlatSoleOther(sections),
                  let destination = sections.first(where: { $0.id == newSectionID }) else { return }
            let baseExpanded = sectionExpansion.isExpanded(
                destination.id,
                hasActiveScope: hasActiveScope,
                defaultExpanded: baseDefaultExpanded(destination, in: sections)
            )
            if !baseExpanded {
                smartReveal.markAutoExpanded(sectionID: destination.id)
            }
            if case .smartGroup = destination,
               !hasActiveScope,
               destination.sessions.count > Self.smartGroupPreviewLimit,
               let idx = destination.sessions.firstIndex(where: { $0.key == key }),
               idx >= Self.smartGroupPreviewLimit,
               !expandedSmartGroupFullIDs.contains(destination.id) {
                smartReveal.markAutoExpanded(sectionID: destination.id, full: true)
            }
        }
    }

    private func baseDefaultExpanded(
        _ section: SessionListStore.Section,
        in allSections: [SessionListStore.Section]? = nil
    ) -> Bool {
        switch section {
        case .waiting, .pinned, .today, .smartPinnedActive:
            return true
        case .smartGroup, .smartFallback:
            let pool = allSections ?? visibleSections
            let smartIDs = pool.compactMap { s -> String? in
                switch s {
                case .smartGroup, .smartFallback: return s.id
                default: return nil
                }
            }
            return SessionPresentation.defaultSmartSectionExpanded(
                sectionID: section.id,
                sessions: section.sessions,
                orderedSmartSectionIDs: smartIDs,
                defaultExpandedCount: Self.smartDefaultExpandedGroupCount
            )
        case .yesterday, .earlier:
            return false
        }
    }

    private func visibleSessions(for section: SessionListStore.Section) -> [SessionSummary] {
        guard case .smartGroup = section,
              !hasActiveScope,
              !expandedSmartGroupFullIDs.contains(section.id),
              !smartReveal.isAutoFull(section.id),
              section.sessions.count > Self.smartGroupPreviewLimit else {
            return section.sessions
        }
        return SessionPresentation.smartGroupPreviewItems(
            section.sessions,
            previewLimit: Self.smartGroupPreviewLimit,
            session: { $0 }
        )
    }

    private func isSectionExpanded(
        _ section: SessionListStore.Section,
        in allSections: [SessionListStore.Section]? = nil
    ) -> Bool {
        if smartReveal.isAutoExpanded(section.id) { return true }
        return sectionExpansion.isExpanded(
            section.id,
            hasActiveScope: hasActiveScope,
            defaultExpanded: baseDefaultExpanded(section, in: allSections)
        )
    }

    @ViewBuilder
    private func sessionRow(_ session: SessionSummary) -> some View {
        SessionListItem(
            session: session,
            onPin: isSmartModeActive ? nil : { Task { await togglePin(session) } },
            onStop: { Task { await stopSession(session) } },
            onDelete: { target in Task { await deleteSession(target) } },
            onOpen: isCompact ? {
                listStore.rememberOpened(session)
                split.open(SessionRoute(key: session.key), false)
            } : nil,
            contextActions: contextActions(for: session)
        )
        .listRowBackground(listBackground)
        .onAppear { listStore.rememberOpened(session) }
    }

    @ViewBuilder
    private func sectionHeader(_ section: SessionListStore.Section) -> some View {
        let title = sectionTitle(section)
        let count = section.sessions.count.formatted()
        let isSmartSection: Bool = {
            switch section {
            case .smartGroup, .smartPinnedActive, .smartFallback: return true
            case .waiting, .pinned, .today, .yesterday, .earlier: return false
            }
        }()
        let statusMarker = section.id == "waiting"
            ? nil
            : SessionPresentation.sectionHeaderStatusDot(
                in: section.sessions,
                surface: .inline(isExpanded: isSectionExpanded(section))
            )
        let expansion: Binding<Bool>? = section.id == "waiting" ? nil : Binding(
            get: { isSectionExpanded(section) },
            set: { expanded in
                smartReveal.clearAutoExpansion(for: section.id)
                sectionExpansion.setExpanded(
                    expanded,
                    for: section.id,
                    hasActiveScope: hasActiveScope
                )
            }
        )
        SessionListSectionHeader(
            sectionID: section.id,
            title: title,
            count: count,
            isSmartSection: isSmartSection,
            statusMarker: statusMarker,
            isExpanded: expansion
        )
    }

    private func bootstrap() async {
        feed.onSessionMigrated = { [hostID = host.hostID, terminals, appModel] oldKey, newKey in
            SessionDetailModeStore.shared.promote(oldKey: oldKey, to: newKey, hostID: hostID)
            terminals.migrate(from: oldKey, to: newKey)
            appModel.followUpQueue.migrate(hostID: hostID, from: oldKey, to: newKey)
        }
        feed.onListChanged = {
            SessionDetailModeStore.shared.reconcileAliases(hostID: host.hostID) {
                listStore.resolvedKey($0)
            }
            terminals.reconcileAliases { listStore.resolvedKey($0) }
            appModel.syncFollowUpQueueFromSessionList(listStore.windowSessions, hostID: host.hostID)
        }
        await feed.activate(appModel: appModel) {
            SessionDetailModeStore.shared.reconcileAliases(hostID: host.hostID) {
                listStore.resolvedKey($0)
            }
            terminals.reconcileAliases { listStore.resolvedKey($0) }
            appModel.syncFollowUpQueueFromSessionList(listStore.windowSessions, hostID: host.hostID)
        }
    }

    /// Same gate as the Mac's New Session command: a connected, writable machine.
    private var canCreateSession: Bool {
        appModel.isConnected(to: host) && !SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
    }

    private func refreshSessions(showLoading: Bool) async {
        listStore.resetStableOrder()
        if isSmartModeActive {
            smartOrder.reset()
            await smartListFeed?.manualRefresh(force: true)
        }
        await feed.refresh(showLoading: showLoading)
    }

    private func teardownWatch() {
        feed.deactivate()
    }

    private func scheduleRemoteSearch(_ query: String) {
        feed.scheduleRemoteSearch(query)
    }

    private func togglePin(_ session: SessionSummary) async {
        let operationID = hapticScope.beginOperation()
        do {
            if try await feed.togglePin(session) {
                HapticFeedback.shared.emit(.selection, operationID: operationID, scope: hapticScope)
            }
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
        }
    }

    private func stopSession(_ session: SessionSummary) async {
        guard !isContextActionBusy else { return }
        let operationID = hapticScope.beginOperation()
        transientNoticeTask?.cancel()
        transientNotice = .stopping
        isContextActionBusy = true
        defer { isContextActionBusy = false }
        do {
            _ = try await feed.stop(session)
            HapticFeedback.shared.emit(.committed, operationID: operationID, scope: hapticScope)
            showTransientNotice(.stopped)
        } catch {
            if transientNotice == .stopping { transientNotice = nil }
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            contextActionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    private func deleteSession(_ session: SessionSummary) async {
        let operationID = hapticScope.beginOperation()
        let canonicalKey = listStore.resolvedKey(session.key)
        do {
            try await feed.delete(session)
            appModel.followUpQueue.clearSession(hostID: host.hostID, sessionKey: session.key)
            terminals.close(session.key)
            if canonicalKey != session.key {
                appModel.followUpQueue.clearSession(hostID: host.hostID, sessionKey: canonicalKey)
                terminals.close(canonicalKey)
            }
            if split.selection.wrappedValue?.key == session.key {
                split.selection.wrappedValue = nil
            }
            HapticFeedback.shared.emit(.committed, operationID: operationID, scope: hapticScope)
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
        }
    }

    private var isHostReady: Bool {
        appModel.isConnected(to: host) && appModel.client?.state == .ready
    }

    private var readyClientID: ObjectIdentifier? {
        guard isHostReady, let client = appModel.client else { return nil }
        return ObjectIdentifier(client)
    }

    private var effectiveHostRuntimes: [RuntimeEntry] {
        listStore.installedRuntimes ?? runtimeCatalog.runtimes
    }

    private func loadRuntimes(retry: Bool = false) async {
        guard isHostReady, let client = appModel.client else { return }
        await runtimeCatalog.load(for: client, retry: retry) {
            try await client.call(WireProtocol.mRuntimesList)
        }
    }

    private func contextActions(for session: SessionSummary) -> SessionListContextActions {
        let caps = appModel.client?.hostCapabilities
        let supportsTerminal = ProductFeatures.terminalPaneEnabled && caps?.terminalStream == true
        let canonicalKey = listStore.resolvedKey(session.key)
        let rememberedMode = SessionDetailModeStore.shared.effectiveOpenMode(
            for: canonicalKey,
            hostID: host.hostID,
            runsElsewhere: session.live && !session.hosted
        )
        return SessionListContextActions(
            runtimes: effectiveHostRuntimes,
            runtimesLoaded: runtimeCatalog.isLoaded || appModel.client?.hostRuntimeCatalog != nil,
            runtimesLoading: runtimeCatalog.isLoading,
            runtimesError: runtimeCatalog.errorMessage,
            onRetryRuntimes: { Task { await loadRuntimes(retry: true) } },
            access: appModel.connectedAccess,
            clientReady: isHostReady,
            isBusy: isContextActionBusy,
            supportsTerminal: supportsTerminal,
            supportsExport: caps?.sessionExport == true,
            supportsRestart: caps?.sessionRestart == true,
            rememberedMode: rememberedMode,
            onSelectMode: { mode in split.openMode(SessionRoute(key: session.key), mode) },
            onFork: { Task { await forkSession(session) } },
            onHandoff: { target in Task { await handoffSession(session, to: target) } },
            onExport: { Task { await exportSession(session) } },
            onRestart: { Task { await restartSession(session) } },
            onCopyCorralID: {
                HapticFeedback.shared.emit(.selection, scope: hapticScope)
                showTransientNotice(.copiedCorralID)
            },
            onCopyPath: {
                HapticFeedback.shared.emit(.selection, scope: hapticScope)
                showTransientNotice(.copiedPath)
            }
        )
    }

    private func forkSession(_ session: SessionSummary) async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            contextActionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        isContextActionBusy = true
        defer { isContextActionBusy = false }
        do {
            let payload = try await client.call(
                WireProtocol.mSessionCopy,
                params: SessionActionsMenu.copyParams(sourceKey: session.key)
            )
            let created = try SessionActionsMenu.decodeNewSession(from: payload)
            listStore.patchSession(created)
            listStore.rememberOpened(created)
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            split.openCreated(SessionRoute(key: created.key))
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            contextActionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    private func handoffSession(_ session: SessionSummary, to target: RuntimeEntry) async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            contextActionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        isContextActionBusy = true
        defer { isContextActionBusy = false }
        do {
            let payload = try await client.call(
                WireProtocol.mSessionHandoff,
                params: SessionActionsMenu.handoffParams(sourceKey: session.key, targetRuntimeID: target.id)
            )
            let created = try SessionActionsMenu.decodeNewSession(from: payload)
            listStore.patchSession(created)
            listStore.rememberOpened(created)
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            split.openCreated(SessionRoute(key: created.key))
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            contextActionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    private func exportSession(_ session: SessionSummary) async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            contextActionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        transientNoticeTask?.cancel()
        transientNotice = .exporting
        isContextActionBusy = true
        defer { isContextActionBusy = false }
        do {
            let content = try await SessionActionsMenu.exportClipboard(sourceKey: session.key, client: client)
            PlatformPasteboard.copy(content)
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
            showTransientNotice(.exported)
        } catch {
            if transientNotice == .exporting { transientNotice = nil }
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            contextActionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    private func restartSession(_ session: SessionSummary) async {
        let operationID = hapticScope.beginOperation()
        guard let client = appModel.client else {
            contextActionError = String(localized: String.LocalizationValue("error.not_connected"))
            return
        }
        isContextActionBusy = true
        defer { isContextActionBusy = false }
        do {
            let payload = try await client.call(WireProtocol.mSessionRestart, params: ["key": session.key])
            if let restarted = try? SessionActionsMenu.decodeNewSession(from: payload) {
                listStore.patchSession(restarted)
            }
            HapticFeedback.shared.emit(.success, operationID: operationID, scope: hapticScope)
        } catch {
            HapticFeedback.shared.failure(error, operationID: operationID, scope: hapticScope)
            contextActionError = SessionActionsMenu.failureMessage(for: error)
        }
    }

    private func showTransientNotice(_ notice: ListTransientNotice) {
        transientNoticeTask?.cancel()
        transientNotice = notice
        transientNoticeTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            transientNotice = nil
        }
    }

    private func remoteErrorMessage(_ error: Error) -> String {
        HostSessionFeed.remoteErrorMessage(error)
    }

    /// Hide the duplicate "not connected" card when the connection row already says the same thing.
    private func shouldShowLoadErrorBanner(_ message: String) -> Bool {
        let notConnected = String(localized: String.LocalizationValue("error.not_connected"))
        guard message == notConnected else { return true }
        switch appModel.connectionState {
        case .failed, .disconnected, .connecting, .reconnecting:
            return false
        case .connected:
            return true
        }
    }
}

#if DEBUG
/// Lightweight sub-element frame probe used only by `#if DEBUG` layout verification fixtures.
struct SessionSectionHeaderGeometryProbe {
    let onFrame: @MainActor (_ part: String, _ globalFrame: CGRect) -> Void
}

private struct SectionHeaderFrameReporter: ViewModifier {
    let part: String
    let probe: SessionSectionHeaderGeometryProbe?

    func body(content: Content) -> some View {
        if let probe {
            content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                probe.onFrame(part, rect)
            }
        } else {
            content
        }
    }
}

/// Reads the enclosing `UICollectionReusableView` frame in window coordinates so
/// sticky-header vertical centering tests measure the true UIKit header container
/// (including `listRowInsets` and system minimum height), not only the inner button.
private struct EnclosingHeaderCellFrameProbe: UIViewRepresentable {
    let onFrame: @MainActor (CGRect) -> Void

    final class ProbeView: UIView {
        var onFrame: (@MainActor (CGRect) -> Void)?
        private var lastRect: CGRect = .null

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard window != nil else { return }
            var cursor: UIView? = superview
            var cell: UIView?
            while let view = cursor {
                if view is UICollectionReusableView || view is UITableViewHeaderFooterView {
                    cell = view
                    break
                }
                cursor = view.superview
            }
            let target = cell ?? self
            let rect = target.convert(target.bounds, to: nil)
            guard !rect.isNull, rect.width > 0, rect.height > 0 else { return }
            if abs(rect.minY - lastRect.minY) > 0.25 || abs(rect.height - lastRect.height) > 0.25 || abs(rect.width - lastRect.width) > 0.25 {
                lastRect = rect
                onFrame?(rect)
            }
        }
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onFrame = onFrame
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onFrame = onFrame
        uiView.report()
    }
}
#endif

/// Production session-list flat-vs-sectioned decision and rendering shared by
/// `SessionListView` and the offline sole-Other layout regression fixture.
enum SessionListSectionContent {
    @MainActor
    static func isFlatSoleOther(_ sections: [SessionListStore.Section]) -> Bool {
        guard sections.count == 1, case .smartFallback = sections[0] else { return false }
        return true
    }

    @MainActor
    @ViewBuilder
    static func render<Row: View, Header: View, Accessory: View>(
        sections: [SessionListStore.Section],
        isExpanded: @escaping (SessionListStore.Section) -> Bool,
        displaySessions: @escaping (SessionListStore.Section) -> [SessionSummary],
        isShowingAll: @escaping (SessionListStore.Section) -> Bool,
        @ViewBuilder row: @escaping (SessionSummary) -> Row,
        @ViewBuilder header: @escaping (SessionListStore.Section) -> Header,
        @ViewBuilder accessory: @escaping (SessionListStore.Section, Int, Bool) -> Accessory
    ) -> some View {
        if isFlatSoleOther(sections), let only = sections.first {
            ForEach(only.sessions) { session in
                row(session)
            }
        } else {
            ForEach(sections) { section in
                let expanded = isExpanded(section)
                let visible = displaySessions(section)
                let hiddenCount = section.sessions.count - visible.count
                let showingAll = isShowingAll(section)
                Section {
                    if expanded {
                        ForEach(visible) { session in
                            row(session)
                        }
                        accessory(section, hiddenCount, showingAll)
                    }
                } header: {
                    header(section)
                        .textCase(nil)
                }
                .listSectionSeparator(.hidden, edges: .bottom)
            }
        }
    }
}

/// Production iOS session-list section header shared by `SessionListView` and
/// offline `#if DEBUG` layout regression fixtures so tests exercise the exact view.
struct SessionListSectionHeader: View {
    let sectionID: String
    let title: String
    let count: String
    let isSmartSection: Bool
    let statusMarker: SessionPresentation.StatusMarker?
    let isExpanded: Binding<Bool>?
    #if DEBUG
    var geometryProbe: SessionSectionHeaderGeometryProbe? = nil
    #endif

    var body: some View {
        let trailingMeta = HStack(alignment: .center, spacing: 5) {
            if let statusMarker {
                Circle()
                    .fill(Palette.statusDotColor(for: statusMarker))
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(Text(Palette.statusDotLabel(for: statusMarker)))
            }
            Text(count)
                .font(Typography.sessionMeta)
                .foregroundStyle(Palette.inkTertiary)
                .monospacedDigit()
                .fixedSize()
                #if DEBUG
                .modifier(SectionHeaderFrameReporter(part: "count", probe: geometryProbe))
                #endif
        }
        .fixedSize()

        let label = HStack(alignment: .center, spacing: Space.xs) {
            if isSmartSection {
                HStack(alignment: .center, spacing: 7) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.accent)
                        .frame(width: 3, height: 15)
                        #if DEBUG
                        .modifier(SectionHeaderFrameReporter(part: "bar", probe: geometryProbe))
                        #endif
                    Text(verbatim: title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.inkHeading)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        #if DEBUG
                        .modifier(SectionHeaderFrameReporter(part: "title", probe: geometryProbe))
                        #endif
                }
            } else {
                Text(title)
                    .font(Typography.sectionHeader)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    #if DEBUG
                    .modifier(SectionHeaderFrameReporter(part: "title", probe: geometryProbe))
                    #endif
            }
            Spacer(minLength: Space.xs)
            trailingMeta
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        let disclosureStyle: SessionDateDisclosureStyle = {
            #if DEBUG
            return SessionDateDisclosureStyle(geometryProbe: geometryProbe)
            #else
            return SessionDateDisclosureStyle()
            #endif
        }()
        Group {
            if let isExpanded {
                DisclosureGroup(isExpanded: isExpanded) {
                    EmptyView()
                } label: {
                    label
                }
                .disclosureGroupStyle(disclosureStyle)
                .accessibilityIdentifier("session.section.header.\(sectionID)")
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(count))
            } else {
                label
                    .frame(maxWidth: .infinity, minHeight: SessionListLayout.sectionHeaderHeight, alignment: .leading)
                    .accessibilityIdentifier("session.section.header.\(sectionID)")
            }
        }
        #if DEBUG
        .background {
            if let geometryProbe {
                EnclosingHeaderCellFrameProbe { rect in
                    geometryProbe.onFrame("cell", rect)
                }
            }
        }
        #endif
        .listRowInsets(SessionListLayout.sectionHeaderInsets)
    }
}

/// Date sections are quiet dividers. The list's default disclosure style draws a
/// full row with a primary-weight chevron; this public `DisclosureGroupStyle`
/// keeps the native expansion binding while the whole compact header row toggles
/// and the chevron stays small and tertiary.
private struct SessionDateDisclosureStyle: DisclosureGroupStyle {
    #if DEBUG
    var geometryProbe: SessionSectionHeaderGeometryProbe? = nil
    #endif

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkTertiary)
                    .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    .fixedSize()
                    #if DEBUG
                    .modifier(SectionHeaderFrameReporter(part: "chevron", probe: geometryProbe))
                    #endif
            }
            .frame(maxWidth: .infinity, minHeight: SessionListLayout.sectionHeaderHeight, alignment: .leading)
            .contentShape(Rectangle())
            #if DEBUG
            .modifier(SectionHeaderFrameReporter(part: "content", probe: geometryProbe))
            #endif
        }
        .buttonStyle(PressableButtonStyle(pressedScale: 1))
    }
}

private struct SessionListCenteredState<Content: View>: View {
    let bottomClearance: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content()
                    .frame(
                        maxWidth: .infinity,
                        minHeight: max(0, proxy.size.height - bottomClearance)
                    )
                    .padding(.bottom, bottomClearance)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct FulltextRow: Identifiable {
    let session: SessionSummary
    let match: FulltextMatch
    var id: String { match.key }
}

private struct FulltextQueryKey: Hashable {
    let query: String
    let runtimes: [String]
    let client: ObjectIdentifier?
    let ready: Bool
    let retry: Int
}

/// 列表页边距：行文字左缘=分组标题左缘=分隔线左端；图标不吃这层边距。
/// nonisolated：纯布局常量，被 Sendable 的 alignmentGuide 闭包引用。
nonisolated enum SessionListLayout {
    /// 行左右边距：与对话页 Space.base 对齐。
    static let rowHorizontal: CGFloat = 16
    /// 分隔线左端与标题左缘对齐，跳过助手图标列。
    /// 44 = 图标 32 + 图文间距 12；与 SessionRowLayout.badgeSize + Space.md 同值，
    /// 这里用字面量避免从 nonisolated 上下文引用 MainActor 隔离的 token。
    static let separatorLeading: CGFloat = 44
    /// Vertical padding belongs to SessionRowView; this layer adds only side margins.
    static var rowInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: rowHorizontal, bottom: 0, trailing: rowHorizontal)
    }
    /// Date and smart headers stay vertically centered both inline and when pinned as sticky headers.
    static let sectionHeaderHeight: CGFloat = 36
    static var sectionHeaderInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: rowHorizontal, bottom: 0, trailing: rowHorizontal)
    }
}

#endif
