import Foundation
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
@Observable
final class HostSmartListFeed {
    static let defaultRecheckInterval: Duration = .seconds(60)
    static let defaultLifecycleDebounceInterval: TimeInterval = 2.0

    let host: HostInfo
    private(set) var snapshot: SmartListSnapshot?
    private(set) var isRefreshing = false
    private(set) var isActive = false

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var readyHandlerID: UUID?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var initialWatchTask: Task<Void, Never>?
    @ObservationIgnored private let watchDriver: DurableWatchDriver
    @ObservationIgnored private var recheckTask: Task<Void, Never>?
    @ObservationIgnored private var unwatchTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var requestRevision = 0
    @ObservationIgnored private var lastLifecycleRewatchAt: Date?
    @ObservationIgnored private let watchRetryDelays: [Duration]
    @ObservationIgnored private let recheckInterval: Duration
    @ObservationIgnored private let lifecycleDebounceInterval: TimeInterval
    @ObservationIgnored private let cacheDirectoryOverride: URL?
    @ObservationIgnored private let watchRPC: (RemoteClient) async throws -> SmartListSnapshot
    @ObservationIgnored private let unwatchRPC: (RemoteClient) async throws -> Void

    init(
        host: HostInfo,
        watchRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)],
        recheckInterval: Duration = HostSmartListFeed.defaultRecheckInterval,
        lifecycleDebounceInterval: TimeInterval = HostSmartListFeed.defaultLifecycleDebounceInterval,
        cacheDirectoryOverride: URL? = nil,
        watchRPC: @escaping (RemoteClient) async throws -> SmartListSnapshot = { try await $0.smartlistWatch() },
        unwatchRPC: @escaping (RemoteClient) async throws -> Void = { try await $0.smartlistUnwatch() }
    ) {
        self.host = host
        self.watchRetryDelays = watchRetryDelays
        self.watchDriver = DurableWatchDriver(
            maxRetries: watchRetryDelays.count,
            delayForAttempt: { attempt in
                guard !watchRetryDelays.isEmpty else { return .zero }
                return watchRetryDelays[min(attempt, watchRetryDelays.count - 1)]
            }
        )
        self.recheckInterval = recheckInterval
        self.lifecycleDebounceInterval = lifecycleDebounceInterval
        self.cacheDirectoryOverride = cacheDirectoryOverride
        self.watchRPC = watchRPC
        self.unwatchRPC = unwatchRPC
        self.snapshot = Self.loadCachedSnapshot(hostID: host.hostID, baseDirectory: cacheDirectoryOverride)
    }

    private static func cacheURL(hostID: String, baseDirectory: URL? = nil) -> URL {
        let safeID = hostID.map { ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")) ? $0 : "_" }
        let root = baseDirectory ?? AppStorageLocation.cachesDirectory
        return root
            .appendingPathComponent("smartlist", isDirectory: true)
            .appendingPathComponent("snapshot-\(String(safeID)).json", isDirectory: false)
    }

    private static func loadCachedSnapshot(hostID: String, baseDirectory: URL? = nil) -> SmartListSnapshot? {
        let url = cacheURL(hostID: hostID, baseDirectory: baseDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SmartListSnapshot.self, from: data)
    }

    private func applySnapshot(_ snap: SmartListSnapshot) {
        snapshot = snap
        let url = Self.cacheURL(hostID: host.hostID, baseDirectory: cacheDirectoryOverride)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private var smartlistClient: RemoteClient? {
        guard let appModel, appModel.connectedHostID == host.hostID,
              let client = appModel.client, client.hostCapabilities.hasSmartlistPlugin else {
            return nil
        }
        return client
    }

    func activate(appModel: AppModel) async {
        self.appModel = appModel
        guard let client = smartlistClient else {
            deactivate()
            return
        }
        guard !isActive || watchClient !== client else { return }
        isActive = true

        await unwatchTask?.value
        unwatchTask = nil
        guard !Task.isCancelled, isActive, self.appModel?.client === client else { return }

        startWatching(client: client, appModel: appModel)
        startLifecycleObservers()
        startRecheckLoop(client: client, appModel: appModel)
        await runInitialWatch(client: client, appModel: appModel)
    }

    private func runInitialWatch(client: RemoteClient, appModel: AppModel) async {
        let initTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.initialWatch(client: client, appModel: appModel)
        }
        initialWatchTask?.cancel()
        initialWatchTask = initTask
        await initTask.value
    }

    private func triggerRewatch(client: RemoteClient, appModel: AppModel) {
        guard isActive,
              watchClient === client,
              self.appModel?.client === client,
              self.appModel?.connectedHostID == host.hostID else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInitialWatch(client: client, appModel: appModel)
        }
    }

    private func setRefreshing(_ active: Bool) {
        isRefreshing = active
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = nil
        guard active else { return }
        // Bounded safety timer so a lost push frame never leaves the refresh state stuck.
        refreshTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, !Task.isCancelled else { return }
            self.isRefreshing = false
            self.refreshTimeoutTask = nil
        }
    }

    func deactivate() {
        isActive = false
        setRefreshing(false)
        requestRevision &+= 1
        watchDriver.cancel()
        initialWatchTask?.cancel()
        initialWatchTask = nil
        recheckTask?.cancel()
        recheckTask = nil
        watchTask?.cancel()
        watchTask = nil
        for (center, token) in lifecycleObservers { center.removeObserver(token) }
        lifecycleObservers.removeAll()

        let client = watchClient
        watchClient = nil
        if let readyHandlerID, let client {
            client.removeReadyHandler(readyHandlerID)
        }
        readyHandlerID = nil

        guard let client, let appModel else {
            return
        }
        let unwatch = unwatchRPC
        unwatchTask = Task { [weak client, weak appModel] in
            guard let client, let appModel, appModel.client === client else { return }
            try? await unwatch(client)
        }
    }

    func manualRefresh(force: Bool = true, silent: Bool = false) async {
        guard let appModel, let client = smartlistClient else { return }
        if watchClient !== client {
            startWatching(client: client, appModel: appModel)
            startLifecycleObservers()
            startRecheckLoop(client: client, appModel: appModel)
        }
        guard !isRefreshing else { return }
        if !silent {
            setRefreshing(true)
        }

        do {
            let response = try await client.smartlistRefresh(force: force, async: true)
            guard !Task.isCancelled,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else {
                if !silent { setRefreshing(false) }
                return
            }
            if snapshot == nil
                || response.snapshot.generatedAt >= (snapshot?.generatedAt ?? 0)
                || response.snapshot.revision >= (snapshot?.revision ?? 0) {
                applySnapshot(response.snapshot)
            }
            let stillRunning = (response.running ?? false) || response.snapshot.refreshing
            if !silent {
                setRefreshing(stillRunning)
            }
        } catch {
            // Silent self-healing: keep the last valid snapshot visible without surfacing a failure banner.
            if !silent {
                setRefreshing(false)
            }
        }
    }

    nonisolated static func needsInitialCatchUp(for snap: SmartListSnapshot) -> Bool {
        snap.needsInitialCatchUp
    }

    private func initialWatch(client: RemoteClient, appModel: AppModel) async {
        requestRevision &+= 1
        let revision = requestRevision
        let hostID = host.hostID

        await watchDriver.run(
            isStillActive: { [weak self] in
                guard let self else { return false }
                return self.isActive && revision == self.requestRevision
                    && self.appModel?.client === client
                    && self.appModel?.connectedHostID == hostID
            },
            attempt: { [weak self] _ in
                guard let self else { return }
                let snap = try await self.watchRPC(client)
                guard !Task.isCancelled, self.isActive, revision == self.requestRevision,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { return }
                self.applySnapshot(snap)
                if snap.refreshing {
                    self.setRefreshing(true)
                } else if self.isRefreshing {
                    self.setRefreshing(false)
                }
                let isReadonly = SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
                if !isReadonly && Self.needsInitialCatchUp(for: snap) {
                    Task { [weak self] in
                        await self?.manualRefresh(force: false, silent: false)
                    }
                }
            }
        )
    }

    private func startLifecycleObservers() {
        guard lifecycleObservers.isEmpty else { return }
        var sources: [(NotificationCenter, Notification.Name)] = []
        #if os(macOS)
        sources += [
            (.default, NSApplication.didBecomeActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        #else
        sources += [
            (.default, UIApplication.willEnterForegroundNotification),
            (.default, UIApplication.didBecomeActiveNotification),
        ]
        #endif
        for (center, name) in sources {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleLifecycleRewatch()
                }
            }
            lifecycleObservers.append((center, token))
        }
    }

    func handleLifecycleRewatch(now: Date = Date()) {
        guard isActive, let appModel, let client = smartlistClient, watchClient === client else { return }
        if let last = lastLifecycleRewatchAt, now.timeIntervalSince(last) < lifecycleDebounceInterval {
            return
        }
        lastLifecycleRewatchAt = now
        triggerRewatch(client: client, appModel: appModel)
    }

    private func startRecheckLoop(client: RemoteClient, appModel: AppModel) {
        recheckTask?.cancel()
        let interval = recheckInterval
        let hostID = host.hostID
        recheckTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled, self.isActive,
                      self.watchClient === client,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { return }
                // Re-issuing `smartlist.watch` is idempotent on the host and heals any silent
                // subscription loss (plugin restart, missed push, or exhausted initial retry).
                await self.runInitialWatch(client: client, appModel: appModel)
            }
        }
    }

    private nonisolated struct SmartListEventEnvelope: Decodable {
        let d: SmartListSnapshot
    }

    private func startWatching(client: RemoteClient, appModel: AppModel) {
        watchTask?.cancel()
        if let readyHandlerID, let prevClient = watchClient {
            prevClient.removeReadyHandler(readyHandlerID)
        }
        readyHandlerID = nil
        watchClient = client
        let events = client.subscribe(channel: WireProtocol.chSmartlist)
        let hostID = host.hostID

        watchTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { break }
                if event.data["resync"] as? Bool == true {
                    self.triggerRewatch(client: client, appModel: appModel)
                    continue
                }
                if let raw = event.rawEnvelopeData,
                   let envelope = try? JSONDecoder().decode(SmartListEventEnvelope.self, from: raw) {
                    self.applySnapshot(envelope.d)
                    self.setRefreshing(envelope.d.refreshing)
                } else if let data = try? JSONSerialization.data(withJSONObject: event.data),
                          let snap = try? JSONDecoder().decode(SmartListSnapshot.self, from: data) {
                    self.applySnapshot(snap)
                    self.setRefreshing(snap.refreshing)
                }
            }
        }

        // Re-subscribe on every in-place transport reconnect or event gap (matching HostSessionFeed).
        let handlerClient = client
        readyHandlerID = client.addReadyHandler(onEventGap: true) { [weak self] in
            guard let self, self.isActive, self.watchClient === handlerClient,
                  let appModel = self.appModel,
                  appModel.client === handlerClient,
                  appModel.connectedHostID == hostID else { return }
            self.triggerRewatch(client: handlerClient, appModel: appModel)
        }
    }
}
