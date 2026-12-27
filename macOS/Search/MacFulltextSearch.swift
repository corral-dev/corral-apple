import AppKit
import SwiftUI

/// ⌘F: search every session's conversation text on the host (the TUI's Ctrl+F
/// index) and open a hit. The sidebar filter only narrows by title/project/group.
struct MacFulltextSearch: View {
    @Environment(\.interfaceScale) private var interfaceScale
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    var onOpen: (String, FulltextJumpTarget?, SessionSummary?) async throws -> Bool
    var state: MacSearchState

    private var query: String {
        get { state.query }
        nonmutating set { state.query = newValue }
    }
    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var searchStore: FulltextSearchStore { state.store }
    private var installedRuntimeIDs: [String] {
        appModel.connectedRuntimes.map { $0.id.lowercased() }.sorted()
    }
    private var isConnectionReady: Bool {
        appModel.connectionState == .connected && appModel.client != nil
    }
    private var searchSyncKey: SearchConnectionKey {
        SearchConnectionKey(
            query: trimmedQuery,
            client: appModel.clientIdentity,
            ready: isConnectionReady,
            runtimes: installedRuntimeIDs
        )
    }
    private var visibleResult: FulltextSearchResponse? {
        guard var result = searchStore.result else { return nil }
        let installed = Set(installedRuntimeIDs)
        result.matches.removeAll { match in
            !ActiveRuntimeVisibility.isListVisible(runtime: match.session?.runtime, key: match.key, installedIDs: installed)
        }
        return result
    }
    /// Highlighted hit: first by default, moved by ↑/↓ in the field, opened
    /// by Return or double-click.
    private var selection: String? {
        get { state.selection }
        nonmutating set { state.selection = newValue }
    }
    @State private var openingKey: String?
    @State private var openingGeneration = UUID()
    @State private var openingTask: Task<Void, Never>?
    @State private var openingError: String?
    @State private var clockNow = Date()
    @FocusState private var fieldFocused: Bool
    #if DEBUG
    @Environment(MacWorkspace.self) private var workspace
    @State private var inspectionStarted = Date()
    @State private var inspectionClaimed = false
    #endif

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.sm * interfaceScale) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("mac.search.placeholder", text: Binding(get: { query }, set: editQuery))
                    .textFieldStyle(.plain)
                    .interfaceFont(.title3)
                    .focused($fieldFocused)
                    .onSubmit { openSelection() }
                    .onKeyPress(.downArrow) { moveHighlight(by: 1) }
                    .onKeyPress(.upArrow) { moveHighlight(by: -1) }
                if searchStore.isSearching || openingKey != nil {
                    ProgressView().interfaceControlSize(.small)
                } else if let result = visibleResult,
                          !trimmedQuery.isEmpty,
                          result.total > 0 {
                    Text("search.count \(result.total)")
                        .interfaceFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Button {
                    if !query.isEmpty {
                        editQuery("")
                        fieldFocused = true
                    } else {
                        dismissSearch()
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .interfaceFont(.title3)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                // Escape stays with onExitCommand, after any input method.
                .help(query.isEmpty ? Text("action.dismiss") : Text("action.clear"))
                .accessibilityLabel(query.isEmpty ? Text("action.dismiss") : Text("action.clear"))
            }
            .interfacePadding(Space.md)
            Divider()
            // States crossfade; rows inside the results do not animate while typing.
            ZStack { results }
                .animation(MacMotion.crossfade, value: resultsState)
            if let openingError {
                Text(verbatim: openingError)
                    .foregroundStyle(.red)
                    .interfacePadding(Space.md)
            }
        }
        .interfaceFrame(width: SearchMetrics.panelWidth, height: SearchMetrics.panelHeight)
        .onAppear {
            fieldFocused = true
            clockNow = Date()
            #if DEBUG
            if let preset = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SEARCH"] {
                query = preset
            }
            #endif
            syncSearch()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                clockNow = Date()
            }
        }
        .onChange(of: searchSyncKey) { _, _ in
            syncSearch()
        }
        .onChange(of: appModel.clientIdentity) { _, _ in
            cancelOpening()
            searchStore.invalidate()
            syncSearch()
        }
        .onDisappear {
            state.detachScroll()
            cancelOpening()
            searchStore.cancelPending()
        }
        .onExitCommand { dismissSearch() }
        #if DEBUG
        .onChange(of: visibleResult?.matches.map(\.key)) { _, keys in
            guard !inspectionClaimed, let keys, !keys.isEmpty,
                  ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SEARCH_ACTION"] == "open" else { return }
            inspectionClaimed = true
            let target = keys.first { workspace.feed?.listStore.session(for: $0) == nil } ?? keys[0]
            writeInspection(["search_ms": Date().timeIntervalSince(inspectionStarted) * 1000,
                "matches": keys.count, "uncached": workspace.feed?.listStore.session(for: target) == nil])
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, visibleResult?.matches.contains(where: { $0.key == target }) == true else { return }
                selection = target
                openSelection()
            }
        }
        #endif
    }

    @ViewBuilder
    private var results: some View {
        if let errorMessage = searchStore.errorMessage {
            ContentUnavailableView {
                Label("search.failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("action.retry") { retrySearch() }
            }
            .interfaceFrame(maxHeight: .infinity)
            .transition(.opacity)
        } else if let result = visibleResult, !trimmedQuery.isEmpty {
            if result.matches.isEmpty {
                ContentUnavailableView.search(text: query)
                    .interfaceFrame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: Binding(get: { selection }, set: { selection = $0 })) {
                        ForEach(Array(result.matches.enumerated()), id: \.element.key) { index, match in
                            MacSearchMatchRow(
                                match: match,
                                isSelected: selection == match.key,
                                interfaceScale: interfaceScale,
                                now: clockNow,
                                onSnippetTap: { line in
                                    state.lastTappedSnippet = (match.key, line)
                                }
                            )
                            .equatable()
                            .contentShape(Rectangle())
                            .disabled(openingKey != nil)
                            .tag(match.key)
                            .id(match.key)
                            .background(MacSearchScrollBookmark(state: state))
                            .onAppear {
                                if index >= max(0, result.matches.count - 6) {
                                    triggerLoadMore(force: false)
                                }
                            }
                        }
                        loadMoreFooter(result: result)
                    }
                    .listStyle(.inset)
                    .contextMenu(forSelectionType: String.self) { _ in
                    } primaryAction: { keys in
                        if let key = keys.first ?? selection {
                            let line = (state.lastTappedSnippet?.key == key) ? state.lastTappedSnippet?.line : nil
                            openMatch(key, line: line)
                        }
                    }
                    .onKeyPress(.return) { openSelection(); return .handled }
                    .focusEffectDisabled()
                    .onChange(of: selection) { _, key in
                        if let key { proxy.scrollTo(key) }
                    }
                    .onAppear {
                        highlightFirst(of: result)
                        restoreScroll(proxy, matches: result.matches)
                    }
                }
                .onChange(of: result.matches.map(\.key)) { _, _ in highlightFirst(of: result) }
                .transition(.opacity)
            }
        } else if searchStore.isSearching {
            ProgressView()
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        } else {
            Text("mac.search.hint")
                .foregroundStyle(.secondary)
                .interfaceFrame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        }
    }

    private enum ResultsState: Equatable { case hint, searching, failed, empty, matches }

    /// Mirrors `results` branch order 1-to-1 so crossfade state never diverges.
    private var resultsState: ResultsState {
        if searchStore.errorMessage != nil { return .failed }
        if let result = visibleResult, !trimmedQuery.isEmpty {
            return result.matches.isEmpty ? .empty : .matches
        }
        if searchStore.isSearching { return .searching }
        return .hint
    }

    @ViewBuilder
    private func loadMoreFooter(result: FulltextSearchResponse) -> some View {
        if searchStore.isLoadingMore {
            HStack(spacing: Space.sm * interfaceScale) {
                ProgressView().interfaceControlSize(.small)
                Text("search.loading_more")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .interfacePadding(.vertical, Space.sm)
        } else if let loadError = searchStore.loadMoreError {
            HStack(spacing: Space.sm * interfaceScale) {
                Text(verbatim: loadError)
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("action.retry") { triggerLoadMore(force: true) }
                    .buttonStyle(.bordered)
                    .interfaceControlSize(.small)
            }
            .interfacePadding(.vertical, Space.xs)
        } else if searchStore.hasMore {
            HStack {
                Spacer()
                Button {
                    triggerLoadMore(force: true)
                } label: {
                    Text("search.load_more \(searchStore.remainingCount)")
                        .interfaceFont(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                Spacer()
            }
            .interfacePadding(.vertical, Space.sm)
            .onAppear { triggerLoadMore(force: false) }
        } else if searchStore.paginationUnsupported, result.total > result.matches.count {
            Text("search.more \(result.total - result.matches.count)")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
                .interfacePadding(.vertical, Space.xs)
        }
    }

    private func syncSearch() {
        #if DEBUG
        inspectionStarted = Date()
        let debounce: Duration = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_SEARCH_ACTION"] == "loading"
            ? .seconds(6)
            : .milliseconds(50)
        #else
        let debounce: Duration = .milliseconds(50)
        #endif
        searchStore.sync(
            query: query,
            runtimes: installedRuntimeIDs,
            client: appModel.client,
            ready: isConnectionReady,
            debounce: debounce
        ) { [appModel] client in
            appModel.client === client
        }
    }

    private func triggerLoadMore(force: Bool) {
        searchStore.requestLoadMore(client: appModel.client, force: force) { [appModel] client in
            appModel.client === client
        }
    }

    /// Ignore no-op binding writes (for example AppKit NSTextField flushing
    /// IME composition or ending editing when the user clicks a result row).
    private func editQuery(_ newText: String) {
        guard newText != query else { return }
        cancelOpening()
        query = newText
        selection = nil
        state.lastTappedSnippet = nil
        state.resetScroll()
        openingError = nil
    }

    private func dismissSearch() {
        cancelOpening()
        searchStore.cancelPending()
        dismiss()
    }

    private func retrySearch() {
        cancelOpening()
        openingError = nil
        searchStore.retry(
            query: query,
            runtimes: installedRuntimeIDs,
            client: appModel.client,
            ready: isConnectionReady
        ) { [appModel] client in
            appModel.client === client
        }
    }

    private func openSelection() {
        if searchStore.errorMessage != nil { retrySearch(); return }
        guard let matches = visibleResult?.matches, !matches.isEmpty else { return }
        let match = matches.first { $0.key == selection } ?? matches[0]
        openMatch(match.key, line: match.lines.first)
    }

    private func openMatch(_ key: String, line: FulltextLine? = nil) {
        guard openingKey == nil,
              let match = visibleResult?.matches.first(where: { $0.key == key }) else { return }
        let resolvedLine = line ?? match.lines.first
        let target: FulltextJumpTarget? = (resolvedLine != nil || !trimmedQuery.isEmpty)
            ? FulltextJumpTarget(line: resolvedLine, query: trimmedQuery)
            : nil
        // Opening wins over any in-flight search or pagination request.
        searchStore.cancelPending()
        openingKey = key
        openingError = nil
        let mine = UUID()
        openingGeneration = mine
        let prefetchedSession = match.session
        openingTask = Task {
            defer {
                if openingGeneration == mine { openingKey = nil; openingTask = nil }
            }
            do {
                #if DEBUG
                let started = Date()
                #endif
                if try await onOpen(key, target, prefetchedSession), !Task.isCancelled {
                    #if DEBUG
                    if inspectionClaimed {
                        writeInspection(["open_ms": Date().timeIntervalSince(started) * 1000,
                            "opened": workspace.focusedKey == key,
                            "summary_resolved": workspace.feed?.listStore.session(for: key) != nil])
                    }
                    #endif
                    dismiss()
                }
            } catch {
                guard !Task.isCancelled, openingGeneration == mine else { return }
                openingError = SessionActionsMenu.failureMessage(for: error)
            }
        }
    }

    #if DEBUG
    private func writeInspection(_ values: [String: Any]) {
        let url = URL(fileURLWithPath: "/tmp/corral-search-acceptance.json")
        var record = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        record.merge(values) { _, new in new }
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
    #endif

    private func cancelOpening() {
        openingGeneration = UUID()
        openingTask?.cancel()
        openingTask = nil
        openingKey = nil
    }

    private func highlightFirst(of result: FulltextSearchResponse) {
        if let selection, result.matches.contains(where: { $0.key == selection }) { return }
        guard let first = result.matches.first?.key, selection != first else { return }
        selection = first
    }

    /// Restore the user's results position without moving the highlighted hit.
    /// The native list owns layout; ScrollViewReader is its public scroll API.
    private func restoreScroll(_ proxy: ScrollViewProxy, matches: [FulltextMatch]) {
        guard let row = state.scrollRow, matches.indices.contains(row) else { return }
        let key = matches[row].key
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(key, anchor: .top)
        }
    }

    /// ↑/↓ while typing. An input method composing text keeps the arrow keys
    /// (candidate selection), so they pass through untouched.
    private func moveHighlight(by step: Int) -> KeyPress.Result {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return .ignored
        }
        guard let matches = visibleResult?.matches, !matches.isEmpty else { return .ignored }
        let index = matches.firstIndex { $0.key == selection } ?? -1
        let next = min(max(index + step, 0), matches.count - 1)
        if next >= max(0, matches.count - 6) {
            triggerLoadMore(force: false)
        }
        guard matches[next].key != selection else { return .handled }
        selection = matches[next].key
        return .handled
    }
}

private struct SearchConnectionKey: Hashable {
    let query: String
    let client: ObjectIdentifier?
    let ready: Bool
    let runtimes: [String]
}

/// Equatable search result row so ↑/↓ selection changes only redraw the two
/// affected rows instead of recomputing all visible snippets and highlights.
private struct MacSearchMatchRow: View, Equatable {
    let match: FulltextMatch
    let isSelected: Bool
    let interfaceScale: CGFloat
    let now: Date
    let onSnippetTap: (FulltextLine) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.match.key == rhs.match.key
            && lhs.match.title == rhs.match.title
            && lhs.match.totalHits == rhs.match.totalHits
            && lhs.match.lines == rhs.match.lines
            && lhs.match.session?.runtime == rhs.match.session?.runtime
            && lhs.match.session?.mtime == rhs.match.session?.mtime
            && lhs.match.session?.cwd == rhs.match.session?.cwd
            && lhs.isSelected == rhs.isSelected
            && lhs.interfaceScale == rhs.interfaceScale
            && Int(lhs.now.timeIntervalSince1970 / 60) == Int(rhs.now.timeIntervalSince1970 / 60)
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.sm * interfaceScale) {
            RuntimeGlyph(runtimeID: match.session?.runtime, size: SearchMetrics.glyph)
                .interfaceFrame(height: SearchMetrics.titleLineHeight, alignment: .center)
                .help(Text(verbatim: Palette.runtimeDisplayName(match.session?.runtime)))
            VStack(alignment: .leading, spacing: SearchMetrics.snippetSpacing * interfaceScale) {
                VStack(alignment: .leading, spacing: SearchMetrics.metaSpacing * interfaceScale) {
                    titleLine
                    metaLine
                }
                ForEach(Array(match.lines.enumerated()), id: \.offset) { _, line in
                    snippet(line, runtime: match.session?.runtime)
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            TapGesture(count: 1).onEnded {
                                onSnippetTap(line)
                            }
                        )
                }
            }
        }
        .interfacePadding(.vertical, Space.sm)
        .accessibilityElement(children: .combine)
    }

    private var titleLine: some View {
        HStack(spacing: Space.sm * interfaceScale) {
            Text(verbatim: match.title.isEmpty ? match.key : match.title)
                .interfaceFont(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Space.sm * interfaceScale)
            if let session = match.session, session.mtime > 0 {
                Text(verbatim: MacSidebarMetrics.compactTime(for: session, now: now))
                    .interfaceFont(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .interfaceFrame(height: SearchMetrics.titleLineHeight)
    }

    @ViewBuilder
    private var metaLine: some View {
        let project = match.session.map(SessionPresentation.projectName(from:)) ?? ""
        HStack(spacing: Space.xs * interfaceScale) {
            if !project.isEmpty {
                Text(verbatim: project == "~" ? String(localized: "sessions.project.home") : project)
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.sessionProject(selected: isSelected))
                    .lineLimit(1)
                if match.totalHits > 0 {
                    Text(verbatim: "·")
                }
            }
            if match.totalHits > 0 {
                Text("search.hits \(match.totalHits)")
                    .fixedSize()
            }
        }
        .interfaceFont(.system(size: 13))
        .foregroundStyle(.secondary)
    }

    private func snippet(_ line: FulltextLine, runtime: String?) -> some View {
        HStack(alignment: .top, spacing: Space.sm * interfaceScale) {
            Group {
                if line.role == "user" {
                    Image(systemName: "person.fill")
                        .interfaceFont(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("chat.role.user"))
                } else {
                    RuntimeGlyph(runtimeID: runtime, size: SearchMetrics.roleGlyph)
                        .accessibilityLabel(Text("chat.role.assistant"))
                }
            }
            .interfaceFrame(width: SearchMetrics.roleGlyph, height: SearchMetrics.snippetLineHeight)
            FulltextHighlight.text(line, maxLeadScalars: SearchMetrics.maxLeadScalars, lead: SearchMetrics.windowLead)
                .interfaceFont(.system(size: 14))
                .foregroundStyle(line.role == "user" ? Color.primary : Color.secondary)
                .lineSpacing(SearchMetrics.lineSpacing * interfaceScale)
                .lineLimit(3)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Result geometry (owner request 2026-10-18); sizes follow interface zoom.
private enum SearchMetrics {
    static let panelWidth: CGFloat = 760
    static let panelHeight: CGFloat = 560
    static let glyph: CGFloat = 16
    static let roleGlyph: CGFloat = 13
    static let titleLineHeight: CGFloat = 20
    static let snippetLineHeight: CGFloat = 18
    static let metaSpacing: CGFloat = 2
    static let snippetSpacing: CGFloat = 6
    static let lineSpacing: CGFloat = 3
    /// A first hit later than this many scalars (about two CJK lines) is moved into view…
    static let maxLeadScalars = 90
    /// …keeping this much context before it.
    static let windowLead = 20
}
