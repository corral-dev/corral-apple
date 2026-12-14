import Foundation
import Observation

@MainActor
@Observable
final class HostSmartListFeed {
    let host: HostInfo
    private(set) var snapshot: SmartListSnapshot?
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var isActive = false
    var isOrganizing: Bool { isLoading || isRefreshing }

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var initialWatchTask: Task<Void, Never>?
    @ObservationIgnored private var unwatchTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var requestRevision = 0
    @ObservationIgnored private let watchRetryDelays: [Duration]

    init(
        host: HostInfo,
        watchRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(10), .seconds(20)]
    ) {
        self.host = host
        self.watchRetryDelays = watchRetryDelays
        self.snapshot = Self.loadCachedSnapshot(hostID: host.hostID)
    }

    private static func cacheURL(hostID: String) -> URL {
        let safeID = hostID.map { ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")) ? $0 : "_" }
        return AppStorageLocation.cachesDirectory
            .appendingPathComponent("smartlist", isDirectory: true)
            .appendingPathComponent("snapshot-\(String(safeID)).json", isDirectory: false)
    }

    private static func loadCachedSnapshot(hostID: String) -> SmartListSnapshot? {
        let url = cacheURL(hostID: hostID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SmartListSnapshot.self, from: data)
    }

    private func applySnapshot(_ snap: SmartListSnapshot) {
        snapshot = snap
        let url = Self.cacheURL(hostID: host.hostID)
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
        let initTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.initialWatch(client: client, appModel: appModel)
        }
        initialWatchTask?.cancel()
        initialWatchTask = initTask
        await initTask.value
    }

    private func setRefreshing(_ active: Bool) {
        isRefreshing = active
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = nil
        guard active else { return }
        // Bounded safety timer so a lost push frame never leaves the organizing indicator stuck.
        refreshTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, !Task.isCancelled else { return }
            self.isRefreshing = false
            self.refreshTimeoutTask = nil
        }
    }

    func deactivate() {
        isActive = false
        isLoading = false
        setRefreshing(false)
        requestRevision &+= 1
        initialWatchTask?.cancel()
        initialWatchTask = nil
        watchTask?.cancel()
        watchTask = nil
        guard let client = watchClient, let appModel else {
            watchClient = nil
            return
        }
        watchClient = nil
        unwatchTask = Task { [weak client, weak appModel] in
            guard let client, let appModel, appModel.client === client else { return }
            try? await client.smartlistUnwatch()
        }
    }

    func manualRefresh(force: Bool = true, silent: Bool = false) async {
        guard let appModel, let client = smartlistClient else { return }
        if watchClient !== client {
            startWatching(client: client, appModel: appModel)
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
            if snapshot == nil || response.snapshot.revision >= (snapshot?.revision ?? 0) {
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
        isLoading = snapshot == nil
        defer { isLoading = false }

        for attempt in 0...watchRetryDelays.count {
            guard !Task.isCancelled, isActive, revision == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            do {
                let snap = try await client.smartlistWatch()
                guard !Task.isCancelled, isActive, revision == requestRevision,
                      appModel.client === client,
                      appModel.connectedHostID == host.hostID else { return }
                applySnapshot(snap)
                if snap.refreshing {
                    setRefreshing(true)
                }
                let isReadonly = SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
                if !isReadonly && Self.needsInitialCatchUp(for: snap) {
                    Task { [weak self] in
                        await self?.manualRefresh(force: false, silent: false)
                    }
                }
                return
            } catch {
                // Transient watch failures self-heal in the background without rendering an error banner.
                isLoading = false
                guard attempt < watchRetryDelays.count else { return }
                do {
                    try await Task.sleep(for: watchRetryDelays[attempt])
                } catch {
                    return
                }
            }
        }
    }

    private nonisolated struct SmartListEventEnvelope: Decodable {
        let d: SmartListSnapshot
    }

    private func startWatching(client: RemoteClient, appModel: AppModel) {
        watchTask?.cancel()
        watchClient = client
        let events = client.subscribe(channel: WireProtocol.chSmartlist)
        let hostID = host.hostID

        watchTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { break }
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
    }
}
