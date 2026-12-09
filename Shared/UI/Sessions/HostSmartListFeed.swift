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
    private(set) var errorMessage: String?

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var unwatchTask: Task<Void, Never>?
    @ObservationIgnored private var requestRevision = 0

    init(host: HostInfo) {
        self.host = host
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
        errorMessage = nil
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
        errorMessage = nil

        await unwatchTask?.value
        unwatchTask = nil
        guard !Task.isCancelled, isActive, self.appModel?.client === client else { return }

        startWatching(client: client, appModel: appModel)
        await initialWatch(client: client, appModel: appModel)
    }

    func deactivate() {
        isActive = false
        requestRevision &+= 1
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
            isRefreshing = true
        }
        errorMessage = nil
        defer {
            if !silent {
                isRefreshing = false
            }
        }

        do {
            let response = try await client.smartlistRefresh(force: force, async: true)
            guard !Task.isCancelled,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            if snapshot == nil || response.snapshot.revision >= (snapshot?.revision ?? 0) {
                applySnapshot(response.snapshot)
            }
        } catch {
            guard !Task.isCancelled,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            if !silent {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func initialWatch(client: RemoteClient, appModel: AppModel) async {
        requestRevision &+= 1
        let revision = requestRevision
        isLoading = snapshot == nil
        defer { isLoading = false }

        do {
            let snap = try await client.smartlistWatch()
            guard !Task.isCancelled, revision == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            applySnapshot(snap)
            let isReadonly = SessionActionsMenu.isReadonly(access: appModel.connectedAccess)
            let needsCatchUp = snap.groups.isEmpty || !snap.stagingNew.isEmpty
            if !isReadonly && needsCatchUp {
                Task { [weak self] in
                    await self?.manualRefresh(force: false, silent: true)
                }
            }
        } catch {
            guard !Task.isCancelled, revision == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            errorMessage = error.localizedDescription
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
                } else if let data = try? JSONSerialization.data(withJSONObject: event.data),
                          let snap = try? JSONDecoder().decode(SmartListSnapshot.self, from: data) {
                    self.applySnapshot(snap)
                }
            }
        }
    }
}
