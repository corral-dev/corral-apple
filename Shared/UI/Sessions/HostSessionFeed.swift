import Foundation
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One host's live session list: cache-first bootstrap, `sessions.watch`
/// subscription, reconnect rewatch, periodic reconciliation, host search and the
/// row actions (pin / stop / delete). Shared by the iPhone session list page and
/// the Mac sidebar so both platforms keep the same ordering, ownership and
/// stale-response rules.
///
/// Ownership rules (unchanged from the original iOS page):
/// - never install another host's snapshot or subscribe on another host's client;
/// - a newer refresh revision invalidates stale responses and failures;
/// - the local multicast subscription is installed before `sessions.watch`;
/// - leaving finishes the previous unwatch before a new watch is registered.
@MainActor
@Observable
final class HostSessionFeed {
    static let listRecheckInterval: Duration = .seconds(20)

    let host: HostInfo
    let listStore: SessionListStore
    private(set) var isLoading = true
    var loadError: String?
    /// True while the owning surface is visible; work is consumed only then.
    private(set) var isActive = false

    /// Called after every applied snapshot, migration or patch (the iOS page
    /// resolves pending notification taps here).
    @ObservationIgnored var onNotification: ((SessionSummary, String) async -> Void)?

    @ObservationIgnored var onListChanged: (() async -> Void)?
    /// A provisional key was promoted to its canonical key (old, new).
    @ObservationIgnored var onSessionMigrated: ((String, String) -> Void)?

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var didWatch = false
    @ObservationIgnored private var refreshRevision = 0
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var readyHandlerID: UUID?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private let watchDriver = DurableWatchDriver()
    @ObservationIgnored private var unwatchTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var calendarTask: Task<Void, Never>?
    @ObservationIgnored private var calendarObservers: [(NotificationCenter, NSObjectProtocol)] = []

    init(host: HostInfo, listStore: SessionListStore = SessionListStore()) {
        self.host = host
        self.listStore = listStore
    }

    // MARK: - Lifecycle

    /// Cache first, then connect, watch and refresh. Call from the surface's task;
    /// `beforeConnect` runs after the cached snapshot loads (iOS opens cached taps).
    func loadCacheIfNeeded() {
        listStore.loadPersisted(hostID: host.hostID, runtimes: AppModel.loadCachedRuntimes(for: host.hostID) ?? [])
        if !listStore.sections.isEmpty {
            isLoading = false
        }
    }

    func activate(appModel: AppModel, beforeConnect: (() async -> Void)? = nil) async {
        self.appModel = appModel
        isActive = true
        startCalendarUpdates()
        let localT0 = ContinuousClock.now
        // Shared origin when the app entry marked launch; tests fall back
        // to this activation so stage records stay non-negative either way.
        func elapsed() -> Double {
            LaunchClock.millisSinceLaunch() ?? localT0.duration(to: .now).milliseconds
        }
        loadCacheIfNeeded()
        let snapshotMs = elapsed()
        await beforeConnect?()
        guard !Task.isCancelled, isActive else { return }
        if appModel.isConnected(to: host) {
            appModel.selectHost(host)
        } else {
            await appModel.connect(to: host)
        }
        let connectMs = elapsed()
        // The surface may have disappeared while connect awaited.
        guard !Task.isCancelled, isActive else { return }
        await unwatchTask?.value
        unwatchTask = nil
        guard !Task.isCancelled, isActive else { return }
        startWatching()
        await refresh(showLoading: listStore.sections.isEmpty)
        let listMs = elapsed()
        // Fixed stage names plus monotonic durations only; the client may have
        // been replaced mid-flight, so read it fresh rather than caching.
        if let client = appModel.client {
            client.diagnose(.launchStage, durationMs: snapshotMs, stage: "snapshot")
            client.diagnose(.launchStage, durationMs: connectMs, stage: "connect")
            client.diagnose(.launchStage, durationMs: listMs, stage: "list")
        }
        await onListChanged?()
    }

    /// Reconcile missed events while the surface remains visible.
    func runRecheckLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.listRecheckInterval)
            listStore.refreshCalendar()
            guard !Task.isCancelled, isActive,
                  let appModel, appModel.isConnected(to: host) else { continue }
            await refresh(showLoading: false)
        }
    }

    /// Re-establish this host's connection and resubscribe (retry actions).
    func reconnect() async {
        guard isActive, let appModel else { return }
        if !appModel.isConnected(to: host) {
            await appModel.connect(to: host)
        }
        guard !Task.isCancelled, isActive else { return }
        startWatching()
        await refresh(showLoading: listStore.sections.isEmpty)
    }

    func deactivate() {
        isActive = false
        calendarTask?.cancel()
        calendarTask = nil
        for (center, token) in calendarObservers { center.removeObserver(token) }
        calendarObservers.removeAll()
        watchTask?.cancel()
        watchTask = nil
        watchDriver.cancel()
        searchTask?.cancel()
        searchTask = nil
        // Invalidate outstanding unstructured refreshes.
        refreshRevision &+= 1
        // Unregister and un-watch on the exact client this feed attached to, even
        // after an async host switch moved appModel.client elsewhere.
        let client = watchClient
        watchClient = nil
        client?.conversationTailWarmup.reset()
        if let readyHandlerID, let client {
            client.removeReadyHandler(readyHandlerID)
        }
        readyHandlerID = nil
        let shouldUnwatch = didWatch
        didWatch = false
        if shouldUnwatch {
            unwatchTask = Task { @MainActor [client] in
                _ = try? await client?.call(WireProtocol.mSessionsUnwatch)
            }
        }
    }

    /// App-owned Mac feeds await the old subscription teardown before replacing it.
    func waitUntilUnwatched() async {
        await unwatchTask?.value
    }

    // MARK: - Refresh and watch

    /// Use local midnight rather than 24-hour intervals (DST days can differ).
    private func scheduleCalendarBoundary() {
        calendarTask?.cancel()
        calendarTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isActive else { return }
                self.listStore.refreshCalendar()
                let now = Date()
                guard let end = Calendar.current.dateInterval(of: .day, for: now)?.end else { return }
                do { try await Task.sleep(for: .seconds(max(0.01, end.timeIntervalSince(now)))) }
                catch { return }
            }
        }
    }

    private func startCalendarUpdates() {
        listStore.refreshCalendar()
        scheduleCalendarBoundary()
        guard calendarObservers.isEmpty else { return }
        var sources: [(NotificationCenter, Notification.Name)] = [
            (.default, .NSCalendarDayChanged),
            (.default, .NSSystemTimeZoneDidChange),
            (.default, .NSSystemClockDidChange),
        ]
        #if os(macOS)
        sources += [(.default, NSApplication.didBecomeActiveNotification),
                    (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)]
        #else
        sources += [(.default, UIApplication.significantTimeChangeNotification),
                    (.default, UIApplication.willEnterForegroundNotification),
                    (.default, UIApplication.didBecomeActiveNotification)]
        #endif
        for (center, name) in sources {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    self.listStore.refreshCalendar()
                    self.scheduleCalendarBoundary()
                    if self.appModel?.isConnected(to: self.host) == true {
                        await self.refresh(showLoading: false)
                    }
                }
            }
            calendarObservers.append((center, token))
        }
    }

    func refresh(showLoading: Bool) async {
        listStore.refreshCalendar()
        guard let appModel, let client = appModel.client else {
            loadError = String(localized: String.LocalizationValue("error.not_connected"))
            isLoading = false
            return
        }
        // Same-root ownership: never install another host's snapshot.
        guard appModel.connectedHostID == host.hostID else {
            loadError = String(localized: String.LocalizationValue("error.not_connected"))
            isLoading = false
            return
        }
        refreshRevision &+= 1
        let revision = refreshRevision
        if showLoading { isLoading = true }
        let hostID = host.hostID

        if !didWatch {
            await watchDriver.run(
                isStillActive: { [weak self] in
                    guard let self else { return false }
                    return self.isActive && self.refreshRevision == revision
                        && self.appModel?.client === client
                        && self.appModel?.connectedHostID == hostID
                },
                attempt: { [weak self] _ in
                    guard let self else { return }
                    var params: [String: Any] = ["retained_keys": self.listStore.retainedSessionKeys]
                    if !self.listStore.version.isEmpty {
                        params["since_version"] = self.listStore.version
                    }
                    let response = try await client.call(
                        WireProtocol.mSessionsWatch,
                        params: params,
                        as: SessionsListResponse.self
                    )
                    guard !Task.isCancelled, self.isActive, revision == self.refreshRevision,
                          self.appModel?.client === client,
                          self.appModel?.connectedHostID == hostID else { return }
                    self.didWatch = true
                    self.applyListResponse(response, client: client)
                    self.loadError = nil
                    self.isLoading = false
                    // Older hosts send availability only through runtimes.list.
                    if client.hostRuntimeCatalog == nil,
                       let catalog = try? await client.call(WireProtocol.mRuntimesList, as: SessionsListResponse.self),
                       !Task.isCancelled, revision == self.refreshRevision, self.appModel?.client === client,
                       self.appModel?.connectedHostID == hostID, client.hostRuntimeCatalog == nil,
                       let runtimes = catalog.runtimes {
                        self.listStore.updateInstalledRuntimes(runtimes)
                        self.applyRuntimeCatalog(runtimes, client: client)
                    }
                    await self.publishListChange(client)
                },
                onFailure: { [weak self] error, kind in
                    guard let self, self.isActive, revision == self.refreshRevision,
                          self.appModel?.client === client,
                          self.appModel?.connectedHostID == hostID else { return }
                    switch kind {
                    case .retryable(_, willRetry: true):
                        // Keep cached sessions visible while DurableWatchDriver retries
                        // `sessions.watch` in the background.
                        if self.listStore.sections.isEmpty {
                            self.loadError = nil
                            self.isLoading = true
                        }
                    case .retryable(_, willRetry: false), .terminal:
                        self.isLoading = false
                        if self.listStore.sections.isEmpty {
                            self.loadError = error.localizedDescription
                        }
                    }
                }
            )
            return
        }

        do {
            var params: [String: Any] = ["retained_keys": listStore.retainedSessionKeys]
            if !listStore.version.isEmpty {
                params["since_version"] = listStore.version
            }
            let response = try await client.call(WireProtocol.mSessionsList, params: params, as: SessionsListResponse.self)
            guard !Task.isCancelled, revision == refreshRevision,
                  appModel.client === client,
                  appModel.connectedHostID == hostID else { return }
            applyListResponse(response, client: client)
            loadError = nil
            // Older hosts send availability only through runtimes.list.
            if client.hostRuntimeCatalog == nil,
               let catalog = try? await client.call(WireProtocol.mRuntimesList, as: SessionsListResponse.self),
               !Task.isCancelled, revision == refreshRevision, appModel.client === client,
               appModel.connectedHostID == hostID, client.hostRuntimeCatalog == nil,
               let runtimes = catalog.runtimes {
                listStore.updateInstalledRuntimes(runtimes)
                applyRuntimeCatalog(runtimes, client: client)
            }
        } catch {
            // A stale failure must not clear a newer loading state or assign errors.
            guard !Task.isCancelled, revision == refreshRevision,
                  appModel.client === client,
                  appModel.connectedHostID == hostID else { return }
            if listStore.sections.isEmpty {
                loadError = error.localizedDescription
            }
        }
        guard revision == refreshRevision, appModel.client === client,
              appModel.connectedHostID == hostID else { return }
        isLoading = false
        await publishListChange(client)
    }

    private func publishListChange(_ client: RemoteClient) async {
        client.warmRecentConversationTail(listStore.windowSessions)
        await onListChanged?()
    }

    private func startWatching() {
        watchTask?.cancel()
        // Same-root ownership: never subscribe or register callbacks on another host's client.
        guard isActive, !Task.isCancelled, let appModel,
              let client = appModel.client,
              client.reconnectHost?.hostID == host.hostID else { return }
        watchClient = client
        if let runtimes = client.hostRuntimeCatalog { listStore.updateInstalledRuntimes(runtimes) }
        listStore.beginConnectionEpoch(preserveCachedVersion: !didWatch && !listStore.hasAcceptedServerRevision)
        let events = client.subscribe(channel: WireProtocol.chSessions)
        let hostID = host.hostID

        // 先挂本地多播订阅，再（在 refresh 里）向服务端登记 watch。
        watchTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled, self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { break }
                if let raw = event.rawEnvelopeData {
                    let decoded = await Self.decodeSessionsEvent(from: raw)
                    guard !Task.isCancelled, self.appModel?.client === client,
                          self.appModel?.connectedHostID == hostID else { break }
                    switch decoded {
                    case let .notification(summary, kind):
                        if kind == SessionNotificationKind.quotaRecovered.rawValue || summary.key.hasPrefix("quotas:") {
                            await self.onNotification?(summary, kind)
                        } else {
                            guard self.listStore.isRuntimeVisible(summary) else { continue }
                            // Apply the notification's authoritative SessionSummary immediately so the
                            // sidebar/list red dot updates in the same frame without waiting for a full list push.
                            self.listStore.applySessionEvent(summary)
                            client.warmRecentConversationTail([summary])
                            await self.onNotification?(summary, kind)
                            await self.onListChanged?()
                        }
                    case let .list(response):
                        self.applyListResponse(response, client: client)
                        self.loadError = nil
                        await self.publishListChange(client)
                    case let .migrated(oldKey, newKey):
                        self.listStore.migrateSession(from: oldKey, to: newKey)
                        self.onSessionMigrated?(oldKey, newKey)
                        await self.onListChanged?()
                    case let .patch(summary, revision):
                        self.listStore.applySessionEvent(summary, revision: revision)
                        await self.publishListChange(client)
                    case .ignored:
                        break
                    }
                    continue
                }
                if event.data["kind"] as? String == "notification" {
                    if let payload = event.data["notification"] as? [String: Any],
                       let kind = event.data["notification_kind"] as? String,
                       let summary = try? RemoteJSONDecoder.decode(SessionSummary.self, from: payload) {
                        if kind == SessionNotificationKind.quotaRecovered.rawValue || summary.key.hasPrefix("quotas:") {
                            await self.onNotification?(summary, kind)
                        } else if self.listStore.isRuntimeVisible(summary) {
                            self.listStore.applySessionEvent(summary)
                            client.warmRecentConversationTail([summary])
                            await self.onNotification?(summary, kind)
                            await self.onListChanged?()
                        }
                    }
                } else if event.data["unchanged"] as? Bool == true || event.data["sessions"] != nil {
                    // A full list costs milliseconds to decode; do it off the main actor,
                    // then re-check ownership because the host or client may change meanwhile.
                    if let response = try? await RemoteJSONDecoder.decodeOffMain(
                        SessionsListResponse.self,
                        from: JSONValueBox(value: event.data)
                    ), !Task.isCancelled, self.appModel?.client === client,
                       self.appModel?.connectedHostID == hostID {
                        self.applyListResponse(response, client: client)
                        self.loadError = nil
                        await self.publishListChange(client)
                    }
                } else if let oldKey = event.data["old_key"] as? String,
                          let newKey = event.data["new_key"] as? String {
                    self.listStore.migrateSession(from: oldKey, to: newKey)
                    self.onSessionMigrated?(oldKey, newKey)
                    await self.onListChanged?()
                } else if let patch = SessionListStore.sessionPatch(from: event.data) {
                    self.listStore.applySessionEvent(patch.0, revision: patch.1)
                    await self.publishListChange(client)
                }
            }
        }

        if let readyHandlerID {
            client.removeReadyHandler(readyHandlerID)
        }
        let handlerClient = client
        readyHandlerID = client.addReadyHandler { [weak self] in
            // A callback queued before removal must not rewatch offscreen.
            guard let self, self.isActive, self.watchClient === handlerClient else { return }
            Task { [weak self] in
                // 重连后服务端订阅丢失，需要重新 watch。
                guard let self, !Task.isCancelled, self.isActive,
                      self.watchClient === handlerClient,
                      self.appModel?.client === handlerClient,
                      self.appModel?.connectedHostID == hostID else { return }
                self.listStore.beginConnectionEpoch()
                if let runtimes = handlerClient.hostRuntimeCatalog {
                    self.listStore.updateInstalledRuntimes(runtimes)
                    AppModel.saveCachedRuntimes(runtimes, for: hostID)
                }
                self.didWatch = false
                await self.refresh(showLoading: false)
            }
        }
    }

    private func applyListResponse(_ response: SessionsListResponse, client: RemoteClient) {
        guard listStore.applyListResponse(response), let runtimes = response.runtimes else { return }
        applyRuntimeCatalog(runtimes, client: client)
    }

    private func applyRuntimeCatalog(_ runtimes: [RuntimeEntry], client: RemoteClient) {
        guard client.hostRuntimeCatalog != runtimes else { return }
        client.hostRuntimeCatalog = runtimes
        AppModel.saveCachedRuntimes(runtimes, for: host.hostID)
    }

    // MARK: - Search

    func scheduleRemoteSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            await self?.searchOnHost(trimmed)
        }
    }

    private func searchOnHost(_ query: String) async {
        guard let client = appModel?.client else { return }
        let current = listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current == query else { return }
        do {
            let response = try await client.call(
                WireProtocol.mSessionsList,
                params: ["q": query, "limit": 100],
                as: SessionsListResponse.self
            )
            guard listStore.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else {
                return
            }
            listStore.applyAliases(response.aliases)
            listStore.applySearchHits(response.sessions, query: query)
        } catch {
            // 本地窗口过滤已经在画，开发机搜索失败时保留它。
        }
    }

    // MARK: - Row actions

    /// Returns whether the pinned state actually changed on the host.
    @discardableResult
    func togglePin(_ session: SessionSummary) async throws -> Bool {
        let client = try requireClient()
        do {
            _ = try await client.call(WireProtocol.mSessionPin, params: ["key": session.key])
            loadError = nil
            await refresh(showLoading: false)
            guard let updated = listStore.session(for: session.key) else { return false }
            return (updated.pinned ?? false) != (session.pinned ?? false)
        } catch {
            loadError = Self.remoteErrorMessage(error)
            throw error
        }
    }

    /// Returns whether the host reports the session stopped.
    @discardableResult
    func stop(_ session: SessionSummary) async throws -> Bool {
        let client = try requireClient()
        do {
            // confirm=true：开发机侧要求破坏性操作必须带确认，与系统确认框对应
            _ = try await client.call(
                WireProtocol.mSessionStop,
                params: ["key": session.key, "confirm": true]
            )
            loadError = nil
            await refresh(showLoading: false)
            return listStore.session(for: session.key)?.live == false
        } catch {
            loadError = Self.remoteErrorMessage(error)
            throw error
        }
    }

    func delete(_ session: SessionSummary) async throws {
        let client = try requireClient()
        do {
            _ = try await client.call(
                WireProtocol.mSessionDelete,
                params: ["key": session.key, "confirm": true]
            )
            #if os(iOS)
            let canonicalKey = listStore.resolvedKey(session.key)
            SessionDetailModeStore.shared.remove(sessionKey: session.key, hostID: host.hostID)
            if canonicalKey != session.key {
                SessionDetailModeStore.shared.remove(sessionKey: canonicalKey, hostID: host.hostID)
            }
            #endif
            listStore.removeSession(key: session.key)
            loadError = nil
        } catch {
            // Fail closed: keep the row until the host confirms deletion.
            loadError = Self.remoteErrorMessage(error)
            throw error
        }
    }

    private func requireClient() throws -> RemoteClient {
        guard let client = appModel?.client else {
            let message = String(localized: String.LocalizationValue("error.not_connected"))
            loadError = message
            throw RemoteCallError(code: WireProtocol.eInternal, message: message, hint: "")
        }
        return client
    }

    static func remoteErrorMessage(_ error: Error) -> String {
        if let remote = error as? RemoteCallError {
            return remote.message
        }
        return error.localizedDescription
    }
}

private nonisolated enum DecodedSessionsEvent: Sendable {
    case notification(SessionSummary, String)
    case list(SessionsListResponse)
    case migrated(oldKey: String, newKey: String)
    case patch(SessionSummary, UInt64?)
    case ignored
}

private nonisolated struct SessionsChannelHeader: Decodable, Sendable {
    let kind: String?
    let notificationKind: String?
    let notification: SessionSummary?
    let unchanged: Bool?
    let hasSessionsKey: Bool
    let oldKey: String?
    let newKey: String?
    let summary: SessionSummary?
    let session: SessionSummary?
    let revision: UInt64?

    enum CodingKeys: String, CodingKey {
        case kind
        case notificationKind = "notification_kind"
        case notification, unchanged, sessions
        case oldKey = "old_key"
        case newKey = "new_key"
        case summary, session, revision, epoch
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.decodeFlexibleOptionalString(forKey: .kind)
        notificationKind = container.decodeFlexibleOptionalString(forKey: .notificationKind)
        notification = try? container.decodeIfPresent(SessionSummary.self, forKey: .notification)
        unchanged = container.contains(.unchanged) ? container.decodeFlexibleBool(forKey: .unchanged) : nil
        hasSessionsKey = container.contains(.sessions)
        oldKey = container.decodeFlexibleOptionalString(forKey: .oldKey)
        newKey = container.decodeFlexibleOptionalString(forKey: .newKey)
        summary = try? container.decodeIfPresent(SessionSummary.self, forKey: .summary)
        session = try? container.decodeIfPresent(SessionSummary.self, forKey: .session)
        if container.contains(.revision) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .revision)))
        } else if container.contains(.epoch) {
            revision = UInt64(max(0, container.decodeFlexibleDouble(forKey: .epoch)))
        } else {
            revision = nil
        }
    }
}

private extension HostSessionFeed {
    @concurrent
    static func decodeSessionsEvent(from rawEnvelope: Data) async -> DecodedSessionsEvent {
        guard let header = try? RemoteJSONDecoder.decodeEnvelopeData(SessionsChannelHeader.self, from: rawEnvelope) else {
            return .ignored
        }
        if header.kind == "notification" {
            if let summary = header.notification, let kind = header.notificationKind {
                return .notification(summary, kind)
            }
            return .ignored
        }
        if header.unchanged == true || header.hasSessionsKey {
            if let response = try? RemoteJSONDecoder.decodeEnvelopeData(SessionsListResponse.self, from: rawEnvelope) {
                return .list(response)
            }
            return .ignored
        }
        if let oldKey = header.oldKey, let newKey = header.newKey {
            return .migrated(oldKey: oldKey, newKey: newKey)
        }
        if let summary = header.summary ?? header.session {
            return .patch(summary, header.revision)
        }
        return .ignored
    }
}
