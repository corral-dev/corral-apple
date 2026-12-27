import AppKit
import Observation
import UserNotifications

/// App-owned feed survives closing the main window. Local notifications never register APNs.
@MainActor @Observable
final class MacNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MacNotifications()
    private(set) var enabled = false
    var waiting = true { didSet { savePreferences() } }
    var completed = true { didSet { savePreferences() } }
    var aborted = true { didSet { savePreferences() } }
    /// Retryable failures: off by default, matching the phone's opt-in.
    var transient = false { didSet { savePreferences() } }
    var quotaRecovered = true { didSet { savePreferences() } }
    var openQuotasRequest = 0
    var openCocoRequest = 0
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    var failure: String?
    private(set) var pendingOpen = PendingNotificationOpen()
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var feed: HostSessionFeed?
    @ObservationIgnored private var feedClientIdentity: ObjectIdentifier?
    @ObservationIgnored private var feedTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var inFlight = Set<String>()
    @ObservationIgnored private var ledger = NotificationLedger()
    @ObservationIgnored private var ledgerLoaded = false
    @ObservationIgnored private var ledgerLoadTask: Task<NotificationLedger?, Never>?
    @ObservationIgnored private let ledgerWriter = DispatchQueue(label: "com.caozc.corral.notification-ledger", qos: .utility)
    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private lazy var ledgerURL: URL = AppStorageLocation.appDirectory.appendingPathComponent("notification-ledger.json", isDirectory: false)
    @ObservationIgnored private lazy var preferencesURL: URL = AppStorageLocation.appDirectory.appendingPathComponent("notifications.json", isDirectory: false)

    private override init() {
        super.init()
        if let data = try? Data(contentsOf: preferencesURL),
           let values = try? JSONDecoder().decode([String: Bool].self, from: data) {
            enabled = values["enabled"] ?? false
            waiting = values["waiting"] ?? true
            completed = values["completed"] ?? true
            aborted = values["aborted"] ?? true
            transient = values["transient"] ?? false
            quotaRecovered = values["quota_recovered"] ?? true
        }
    }

    private func startLedgerPreloadIfNeeded() {
        guard !ledgerLoaded, ledgerLoadTask == nil else { return }
        let url = ledgerURL
        ledgerLoadTask = Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(NotificationLedger.self, from: data)
        }
    }

    private func ensureLedgerLoaded() async {
        guard !ledgerLoaded else { return }
        startLedgerPreloadIfNeeded()
        if let saved = await ledgerLoadTask?.value {
            ledger.merge(saved)
        }
        ledgerLoaded = true
        ledgerLoadTask = nil
    }

    /// Returns the already-bootstrapped feed for `hostID`, allowing Frame 0 to
    /// mount `MacSidebar` synchronously without a transient `ProgressView`.
    func existingFeed(for hostID: String) -> HostSessionFeed? {
        guard let feed, feed.host.hostID == hostID else { return nil }
        return feed
    }

    func configure(model: AppModel) {
        let alreadyConfigured = self.model === model
        self.model = model
        center.delegate = self
        guard !alreadyConfigured else { return }
        applyAppIconBadge(feed?.listStore.appIconBadgeCount ?? 0)
        if let request = pendingOpen.request {
            Task { await open(hostID: request.hostID, key: request.sessionKey) }
        }
        // Defer non-critical sound verification, category registration, authorization
        // query, and 340KB ledger decode past initial launch rendering.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            let reply = UNTextInputNotificationAction(
                identifier: "REPLY", title: String(localized: "composer.send"), options: [.foreground],
                textInputButtonTitle: String(localized: "composer.send"),
                textInputPlaceholder: String(localized: "composer.placeholder")
            )
            self.center.setNotificationCategories([UNNotificationCategory(
                identifier: "CORRAL_WAITING", actions: [reply], intentIdentifiers: [], options: []
            )])
            self.startLedgerPreloadIfNeeded()
            Task.detached(priority: .background) { Self.installSounds() }
            await self.refreshAuthorization()
        }
    }

    func refreshAuthorization() async {
        let next = await center.notificationSettings().authorizationStatus
        if authorization != next {
            authorization = next
        }
    }

    func setEnabled(_ value: Bool) async {
        enabled = value
        savePreferences()
        guard value else { return }
        await refreshAuthorization()
        if authorization == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound, .badge]) }
            catch { failure = String(localized: "settings.notifications.registration_failed") }
            await refreshAuthorization()
        }
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Non-blocking cache-first feed bootstrap: loads cached sessions synchronously
    /// while network activation proceeds in the background `ready` task.
    func startSessionFeed(host: HostInfo, model: AppModel) -> (feed: HostSessionFeed, ready: Task<Void, Never>) {
        if let feed, feed.host.hostID == host.hostID {
            // Reuse an already-bootstrapped launch feed while its initial connect/watch
            // task is in flight, or when still bound to the same active client.
            if let startTask, feedClientIdentity == nil || feedClientIdentity == model.clientIdentity {
                let sameOrUnboundClient = model.client == nil
                    || model.client?.reconnectHost?.hostID == host.hostID
                if sameOrUnboundClient {
                    return (feed, startTask)
                }
            }
        }
        let previous = feed
        deactivateFeed()
        // Never block a machine switch on the old feed's unwatch RPC: bound
        // the wait and let the new feed activate immediately. Different hosts
        // subscribe on independent channels, so teardown and activation may overlap.
        if let previous {
            Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await previous.waitUntilUnwatched() }
                    group.addTask { try? await Task.sleep(for: .seconds(1.5)) }
                    await group.next()
                    group.cancelAll()
                }
            }
        }
        let current = HostSessionFeed(host: host)
        feed = current
        current.onNotification = { [weak self, weak current] session, kind in
            guard let self, let current, self.feed === current else { return }
            await self.deliver(session, kind: kind, hostID: host.hostID)
        }
        current.loadCacheIfNeeded()
        observeAppIconBadge(for: current)
        let task = Task(priority: .userInitiated) { [weak self] in
            await current.activate(appModel: model)
            guard let self, self.feed === current else { return }
            self.feedClientIdentity = model.clientIdentity
            self.feedTask = Task { await current.runRecheckLoop() }
        }
        startTask = task
        return (current, task)
    }

    /// One owner for watch/unwatch: SwiftUI tasks can cancel without tearing down the app's feed.
    func sessionFeed(host: HostInfo, model: AppModel) async -> HostSessionFeed {
        let (current, ready) = startSessionFeed(host: host, model: model)
        await ready.value
        return current
    }

    private func observeAppIconBadge(for current: HostSessionFeed) {
        guard feed === current else { return }
        let count = withObservationTracking {
            current.listStore.appIconBadgeCount
        } onChange: { [weak self, weak current] in
            // Observation fires before the write. Re-arm on the main actor and
            // read the latest count, ignoring callbacks from a replaced feed.
            Task { @MainActor in
                guard let current else { return }
                self?.observeAppIconBadge(for: current)
            }
        }
        applyAppIconBadge(count)
    }

    private func applyAppIconBadge(_ count: Int) {
        // The feed can bootstrap before SwiftUI has finished launching AppKit.
        NSApp?.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
    }

    func stopFeed() {
        deactivateFeed()
        applyAppIconBadge(0)
    }

    private func deactivateFeed() {
        startTask?.cancel()
        feedTask?.cancel()
        feed?.deactivate()
        feed = nil
        feedClientIdentity = nil
        startTask = nil
        feedTask = nil
    }

    func deliver(_ session: SessionSummary, kind rawKind: String, hostID: String) async {
        guard enabled, let kind = SessionNotificationKind(rawValue: rawKind),
              (kind != .waiting || waiting), (kind != .completed || completed),
              (kind != .aborted || aborted), (kind != .transient || transient),
              (kind != .quotaRecovered || quotaRecovered),
              model?.hosts.contains(where: { $0.hostID == hostID }) == true,
              let id = kind.identity(hostID: hostID, session: session) else { return }
        await ensureLedgerLoaded()
        guard !ledger.contains(id), inFlight.insert(id).inserted else { return }
        defer { inFlight.remove(id) }
        if authorization != .authorized && authorization != .provisional {
            await refreshAuthorization()
        }
        guard enabled, authorization == .authorized || authorization == .provisional else { return }
        let content = UNMutableNotificationContent()
        guard let title = SessionNotificationText.title(forKind: kind.rawValue) else { return }
        if kind == .cocoProactive {
            content.title = session.title.isEmpty ? title : session.title
            content.body = NotificationPreview.body(session.lastAgent, fallback: content.title)
        } else {
            content.title = title
            content.subtitle = session.title.isEmpty ? "Corral" : session.title
            content.body = NotificationPreview.body(session.lastAgent, fallback: content.title)
        }
        var soundName = NotificationSound.selected.fileName
        #if DEBUG
        // Acceptance probes a throwaway name: Notification Center caches a missed name's fallback.
        soundName = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_NOTIFICATION_SOUND"] ?? soundName
        #endif
        content.sound = UNNotificationSound(named: UNNotificationSoundName(soundName))
        content.categoryIdentifier = kind == .waiting ? "CORRAL_WAITING" : "CORRAL_COMPLETION"
        content.userInfo = ["host_id": hostID, "session_key": session.key]
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            ledger.record(id)
            let snapshot = ledger
            let url = ledgerURL
            ledgerWriter.async {
                guard let data = try? JSONEncoder().encode(snapshot) else { return }
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        } catch {
            await refreshAuthorization()
            failure = String(localized: "settings.notifications.registration_failed")
        }
    }

    /// Notification Center does not resolve sounds that exist only inside a
    /// non-sandboxed app bundle; the app container's Library/Sounds (the user's
    /// ~/Library/Sounds here) is the documented lookup location.
    private nonisolated static func installSounds() {
        let manager = FileManager.default
        guard let library = manager.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let directory = library.appendingPathComponent("Sounds", isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let activeNames = Set(NotificationSound.allCases.map(\.fileName))
        if let existing = try? manager.contentsOfDirectory(atPath: directory.path) {
            for name in existing where name.hasPrefix("corral-") && name.hasSuffix(".caf") && !activeNames.contains(name) {
                try? manager.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        for sound in NotificationSound.allCases {
            guard let source = Bundle.main.url(forResource: sound.fileName, withExtension: nil) else { continue }
            let target = directory.appendingPathComponent(sound.fileName)
            let sourceSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let targetSize = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            if sourceSize > 0 && sourceSize == targetSize { continue }
            guard let data = try? Data(contentsOf: source) else { continue }
            if (try? Data(contentsOf: target)) != data { try? data.write(to: target, options: .atomic) }
        }
    }

    private func savePreferences() {
        do {
            let values = [
                "enabled": enabled, "waiting": waiting, "completed": completed,
                "aborted": aborted, "transient": transient, "quota_recovered": quotaRecovered,
            ]
            let data = try JSONEncoder().encode(values)
            let url = preferencesURL
            Task.detached(priority: .utility) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        } catch { failure = String(localized: "settings.notifications.registration_failed") }
    }

    func open(
        hostID: String,
        key: String,
        preferredView: CorralDeepLink.ViewMode? = nil,
        openInSplit: Bool = false
    ) async {
        pendingOpen.store(
            hostID: hostID,
            sessionKey: key,
            preferredView: preferredView,
            openInSplit: openInSplit
        )
        guard let model else { return }
        guard let host = model.hosts.first(where: { $0.hostID == hostID }) else {
            failure = String(localized: "notification.unavailable")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.canBecomeMain && $0.title == "Corral" })?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .corralPendingNotificationOpen, object: nil)
        if !model.isConnected(to: host) { await model.connect(to: host) }
        else { model.selectHost(host) }
    }

    private func openResolvedSession(
        _ session: SessionSummary,
        request: NotificationOpenRequest,
        feed: HostSessionFeed,
        workspace: MacWorkspace
    ) {
        feed.listStore.rememberOpened(session)
        if request.openInSplit && !workspace.paneKeys.isEmpty && !workspace.paneKeys.contains(session.key) {
            workspace.addPane(session.key, project: session.cwd)
            if !workspace.paneKeys.contains(session.key) {
                workspace.actionError = nil
                workspace.open(session.key, sessions: feed.listStore.windowSessions, takeKeys: true)
            }
        } else {
            workspace.open(session.key, sessions: feed.listStore.windowSessions, takeKeys: true)
        }
        if let preferredView = request.preferredView {
            switch preferredView {
            case .chat:
                workspace.setMode(.chat, for: session.key)
            case .terminal:
                workspace.setMode(.terminal, for: session.key)
            }
        }
    }

    func resolvePending(feed: HostSessionFeed, workspace: MacWorkspace) async {
        guard let request = pendingOpen.request, request.hostID == feed.host.hostID,
              workspace.hostID == request.hostID else { return }
        if request.sessionKey.hasPrefix("quotas:") {
            pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
            openQuotasRequest &+= 1
            return
        }
        if CocoSessionIsolation.isIsolated(key: request.sessionKey) || request.sessionKey.hasPrefix("coco:") {
            pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
            openCocoRequest &+= 1
            return
        }
        let ticket = pendingOpen.ticket
        feed.loadCacheIfNeeded()
        // Open cached sessions immediately without waiting for network reconnect.
        if let cached = feed.listStore.session(matchingRef: request.sessionKey) {
            guard ActiveRuntimeVisibility.isListVisible(cached) else {
                pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
                failure = String(localized: "notification.unavailable")
                return
            }
            openResolvedSession(cached, request: request, feed: feed, workspace: workspace)
            pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
            return
        }
        guard let model, model.isConnected(to: feed.host), let client = model.client else { return }
        do {
            let session = try await client.call(WireProtocol.mSessionGet,
                params: ["key": request.sessionKey], as: SessionSummary.self)
            guard ticket == pendingOpen.ticket, model.client === client,
                  model.isConnected(to: feed.host), workspace.hostID == request.hostID else { return }
            guard ActiveRuntimeVisibility.isListVisible(session) else {
                pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
                failure = String(localized: "notification.unavailable")
                return
            }
            if session.key != request.sessionKey && !CorralID.matches(session, query: request.sessionKey) {
                feed.listStore.migrateSession(from: request.sessionKey, to: session.key)
            }
            feed.listStore.patchSession(session)
            openResolvedSession(session, request: request, feed: feed, workspace: workspace)
            pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
        } catch {
            guard ticket == pendingOpen.ticket, model.client === client else { return }
            if NotificationReply.classifyLookupError(error) == .unavailable {
                pendingOpen.consume(hostID: request.hostID, sessionKey: request.sessionKey)
                failure = String(localized: "notification.unavailable")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let host = info["host_id"] as? String
        let key = info["session_key"] as? String
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        let completion = MacNotificationCompletion(completionHandler)
        Task { @MainActor in
            defer { completion.call() }
            switch NotificationReply.route(actionIdentifier: action, hostID: host, sessionKey: key, text: text) {
            case let .open(hostID, key): await self.open(hostID: hostID, key: key)
            case let .reply(hostID, key, text):
                await self.open(hostID: hostID, key: key)
                guard let model = self.model, let host = model.hosts.first(where: { $0.hostID == hostID }),
                      model.isConnected(to: host), let client = model.client else {
                    self.failure = String(localized: "notification.reply_failed")
                    return
                }
                do {
                    var params: [String: Any] = ["key": key, "text": text, "submit": true]
                    if client.supportsCommandReceipts { params["command_id"] = UUID().uuidString }
                    _ = try await client.call(WireProtocol.mInputText, params: params)
                } catch { self.failure = String(localized: "notification.reply_failed") }
            case .ignore: break
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let hostID = notification.request.content.userInfo["host_id"] as? String
        let sessionKey = notification.request.content.userInfo["session_key"] as? String
        Task { @MainActor [weak self] in
            self?.model?.client?.refreshAfterNotification(hostID: hostID, sessionKey: sessionKey)
        }
        completionHandler([.banner, .sound, .list])
    }
}

private nonisolated struct MacNotificationCompletion: @unchecked Sendable {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    func call() { handler() }
}
