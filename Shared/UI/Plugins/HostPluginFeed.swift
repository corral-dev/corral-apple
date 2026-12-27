import Foundation
import Observation

@MainActor
@Observable
final class HostPluginFeed {
    let host: HostInfo
    private(set) var state: HostPluginsPresentationState = .loading
    private(set) var isRefreshing = false
    private(set) var isBusy = false
    private(set) var pendingPlugins: Set<String> = []
    var actionError: String?

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var watchClient: RemoteClient?
    @ObservationIgnored private var readyHandlerID: UUID?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private let watchDriver = DurableWatchDriver()
    @ObservationIgnored private var unwatchTask: Task<Void, Never>?
    @ObservationIgnored private var requestRevision = 0

    init(host: HostInfo) {
        self.host = host
        loadCacheIfNeeded()
    }

    var isReadonlyPairing: Bool {
        guard let access = appModel?.connectedAccess else { return false }
        return access.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "readonly"
    }

    var currentSnapshot: HostPluginsSnapshot? {
        if case .ready(let snapshot) = state { return snapshot }
        return nil
    }

    func loadCacheIfNeeded() {
        if let cached = HostPluginCache.load(hostID: host.hostID) {
            state = .ready(cached.snapshot)
        } else {
            state = .loading
        }
    }

    func activate(appModel: AppModel) async {
        self.appModel = appModel
        isActive = true
        if currentSnapshot == nil {
            loadCacheIfNeeded()
        }

        if !appModel.isConnected(to: host) {
            await appModel.connect(to: host)
        }
        guard !Task.isCancelled, isActive else { return }

        await unwatchTask?.value
        unwatchTask = nil
        guard !Task.isCancelled, isActive else { return }

        guard let client = appModel.client,
              appModel.connectedHostID == host.hostID else {
            if currentSnapshot == nil {
                state = .failed(String(localized: "plugins.error.host_disconnected"))
            }
            return
        }

        guard client.hostCapabilities.pluginManagement else {
            state = .hostUnsupported
            return
        }

        startWatching(client: client, appModel: appModel)
        await initialWatch(client: client, appModel: appModel)
    }

    func deactivate() {
        isActive = false
        requestRevision &+= 1
        watchDriver.cancel()
        watchTask?.cancel()
        watchTask = nil
        let client = watchClient
        watchClient = nil
        if let readyHandlerID, let client {
            client.removeReadyHandler(readyHandlerID)
        }
        readyHandlerID = nil
        guard let client, let appModel else {
            return
        }
        unwatchTask = Task { [weak client, weak appModel] in
            guard let client, let appModel, appModel.client === client else { return }
            try? await client.pluginsUnwatch()
        }
    }

    func refresh() async {
        guard let appModel else { return }
        if !appModel.isConnected(to: host) {
            await appModel.connect(to: host)
        }
        guard let client = appModel.client,
              appModel.connectedHostID == host.hostID else {
            if currentSnapshot == nil {
                state = .failed(String(localized: "plugins.error.host_disconnected"))
            }
            return
        }
        guard client.hostCapabilities.pluginManagement else {
            state = .hostUnsupported
            return
        }
        if watchClient !== client {
            startWatching(client: client, appModel: appModel)
        }

        requestRevision &+= 1
        let revision = requestRevision
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let snapshot = try await client.pluginsList()
            guard !Task.isCancelled, revision == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            applySnapshot(snapshot)
            actionError = nil
        } catch {
            guard !Task.isCancelled, revision == requestRevision,
                  appModel.client === client,
                  appModel.connectedHostID == host.hostID else { return }
            if currentSnapshot == nil {
                state = .failed(error.localizedDescription)
            } else {
                actionError = error.localizedDescription
            }
        }
    }

    func setEnabled(name: String, enabled: Bool) async {
        guard let client = appModel?.client, appModel?.connectedHostID == host.hostID else { return }
        let previousSnapshot = currentSnapshot
        if var optimistic = previousSnapshot,
           let idx = optimistic.plugins.firstIndex(where: { $0.name == name }) {
            optimistic.plugins[idx].enabled = enabled
            state = .ready(optimistic)
        }
        pendingPlugins.insert(name)
        defer { pendingPlugins.remove(name) }

        do {
            if let fresh = try await client.pluginSetEnabled(name: name, enabled: enabled) {
                applySnapshot(fresh)
            }
            actionError = nil
        } catch {
            if let previousSnapshot {
                state = .ready(previousSnapshot)
            }
            actionError = error.localizedDescription
        }
    }

    func install(spec: String, version: String? = nil) async {
        guard let client = appModel?.client, appModel?.connectedHostID == host.hostID else { return }
        pendingPlugins.insert(spec)
        do {
            _ = try await client.pluginInstall(spec: spec, version: version)
            actionError = nil
        } catch {
            pendingPlugins.remove(spec)
            actionError = error.localizedDescription
        }
    }

    func upgrade(name: String? = nil, all: Bool = false) async {
        guard let client = appModel?.client, appModel?.connectedHostID == host.hostID else { return }
        if let name { pendingPlugins.insert(name) }
        do {
            _ = try await client.pluginUpgrade(name: name, all: all)
            actionError = nil
        } catch {
            if let name { pendingPlugins.remove(name) }
            actionError = error.localizedDescription
        }
    }

    func remove(name: String, purgeState: Bool = false) async {
        guard let client = appModel?.client, appModel?.connectedHostID == host.hostID else { return }
        pendingPlugins.insert(name)
        defer { pendingPlugins.remove(name) }
        do {
            if let fresh = try await client.pluginRemove(name: name, purgeState: purgeState) {
                applySnapshot(fresh)
            } else {
                await refresh()
            }
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    func repair() async {
        guard let client = appModel?.client, appModel?.connectedHostID == host.hostID else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await client.pluginDoctor(fix: true)
            await refresh()
            if result.healthy {
                actionError = nil
            } else if !result.issues.isEmpty {
                actionError = result.issues.joined(separator: "\n")
            } else if let firstIssue = currentSnapshot?.plugins.first(where: { $0.enabled && !$0.isHealthy }) {
                let detail = firstIssue.issue ?? firstIssue.status
                actionError = "\(firstIssue.name): \(detail)"
            } else {
                actionError = String(localized: "plugins.error.still_unhealthy")
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func initialWatch(client: RemoteClient, appModel: AppModel) async {
        requestRevision &+= 1
        let revision = requestRevision
        let hostID = host.hostID
        await watchDriver.run(
            isStillActive: { [weak self] in
                guard let self else { return false }
                return self.isActive && self.requestRevision == revision
                    && self.appModel?.client === client
                    && self.appModel?.connectedHostID == hostID
            },
            attempt: { [weak self] _ in
                let snapshot = try await client.pluginsWatch()
                guard let self, !Task.isCancelled, self.isActive, revision == self.requestRevision,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { return }
                self.applySnapshot(snapshot)
                self.actionError = nil
            },
            onFailure: { [weak self] error, kind in
                guard let self, self.isActive, revision == self.requestRevision,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { return }
                switch kind {
                case .retryable(_, willRetry: true):
                    break
                case .retryable(_, willRetry: false), .terminal:
                    if self.currentSnapshot == nil {
                        self.state = .failed(error.localizedDescription)
                    }
                }
            }
        )
    }

    private struct PluginsEventEnvelope: Decodable {
        let d: HostPluginsSnapshot
    }

    private func startWatching(client: RemoteClient, appModel: AppModel) {
        watchTask?.cancel()
        if let readyHandlerID, let prevClient = watchClient {
            prevClient.removeReadyHandler(readyHandlerID)
        }
        readyHandlerID = nil
        watchClient = client
        let events = client.subscribe(channel: WireProtocol.chPlugins)
        let hostID = host.hostID

        watchTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled,
                      self.appModel?.client === client,
                      self.appModel?.connectedHostID == hostID else { break }
                if event.data["resync"] as? Bool == true {
                    Task { @MainActor [weak self] in
                        await self?.initialWatch(client: client, appModel: appModel)
                    }
                    continue
                }
                if let raw = event.rawEnvelopeData,
                   let envelope = try? JSONDecoder().decode(PluginsEventEnvelope.self, from: raw) {
                    self.applySnapshot(envelope.d)
                } else if let snapshot = try? HostPluginsSnapshot.decode(from: event.data) {
                    self.applySnapshot(snapshot)
                }
            }
        }

        readyHandlerID = client.addReadyHandler { [weak self] in
            guard let self, self.isActive, self.watchClient === client,
                  self.appModel?.client === client,
                  self.appModel?.connectedHostID == hostID else { return }
            Task { @MainActor [weak self] in
                await self?.initialWatch(client: client, appModel: appModel)
            }
        }
    }

    private func applySnapshot(_ snapshot: HostPluginsSnapshot) {
        var latestOpFailure: String?
        for item in snapshot.plugins {
            if let op = item.operation {
                if !op.isRunning {
                    pendingPlugins.remove(item.name)
                    if let msg = op.error?.message, !msg.isEmpty {
                        latestOpFailure = msg
                    }
                }
            } else {
                pendingPlugins.remove(item.name)
            }
        }
        for item in snapshot.catalog {
            if let op = item.operation {
                if !op.isRunning {
                    pendingPlugins.remove(item.name)
                    if let msg = op.error?.message, !msg.isEmpty {
                        latestOpFailure = msg
                    }
                }
            } else {
                pendingPlugins.remove(item.name)
            }
        }
        if let latestOpFailure {
            actionError = latestOpFailure
        }
        guard currentSnapshot != snapshot else { return }
        HostPluginCache.save(hostID: host.hostID, snapshot: snapshot)
        state = .ready(snapshot)
    }
}
