import Foundation

/// Automatically detects and recovers a dead, restarting, or wedged local `corral remote`
/// daemon when the Mac client is stuck reconnecting to its own machine.
@MainActor
final class MacLocalHostRecovery {
    static let shared = MacLocalHostRecovery()

    private var recoveryTask: Task<Void, Never>?
    private var versionCheckTask: Task<Void, Never>?
    private var lastRestartAttemptAt: Date?
    private var lastVersionCheckAt: Date?

    private init() {}

    func noteConnected(hostID: String, host: HostInfo? = nil) {
        recoveryTask?.cancel()
        recoveryTask = nil
        guard !MacHostCommand.isSandboxed else { return }
        if let last = lastVersionCheckAt, Date().timeIntervalSince(last) < 60 {
            return
        }
        let allHints = (host?.localHints ?? []) + [host?.lastLocalHint].compactMap { $0 }
        let isLocal = (HostStore.storedLocalHostID == hostID)
            || (SameMachineHost.loopbackHint(for: allHints) != nil)
        guard isLocal else { return }
        lastVersionCheckAt = Date()
        let port = LocalHostRecoveryPolicy.extractPort(from: allHints)
        versionCheckTask?.cancel()
        versionCheckTask = Task { [weak self] in
            guard let self else { return }
            defer { self.versionCheckTask = nil }
            guard let healthz = await self.probeHealthz(port: port),
                  !Task.isCancelled else { return }
            let target = MacHostCommand.appMarketingVersion
            if CLIVersionSyncPolicy.shouldRestartLocalRemote(
                hostVersion: healthz.version,
                targetVersion: target,
                forceWhenVersionUnknown: false
            ) {
                MacCLISync.shared.syncNow()
            }
        }
    }

    func noteReconnecting(hostID: String, host: HostInfo?, client: RemoteClient) {
        guard !MacHostCommand.isSandboxed else { return }
        // Only run one recovery probe per reconnect episode.
        guard recoveryTask == nil else { return }
        recoveryTask = Task { [weak self, weak client] in
            try? await Task.sleep(for: .seconds(LocalHostRecoveryPolicy.reconnectGraceSeconds))
            guard !Task.isCancelled, let self, let client else { return }
            defer { self.recoveryTask = nil }
            guard !client.isUsable else { return }
            await self.attemptRecovery(hostID: hostID, host: host, client: client)
        }
    }

    private func attemptRecovery(hostID: String, host: HostInfo?, client: RemoteClient) async {
        let allHints = (host?.localHints ?? []) + [host?.lastLocalHint].compactMap { $0 }
        var isLocal = (HostStore.storedLocalHostID == hostID)
            || (SameMachineHost.loopbackHint(for: allHints) != nil)

        let corralURL = await MacHostCommand.locateCorral()
        if !isLocal, let corralURL, let localID = await MacHostCommand.localHostID(corral: corralURL) {
            HostStore.setStoredLocalHostID(localID)
            isLocal = (localID == hostID)
        }
        guard isLocal else { return }
        if HostStore.storedLocalHostID != hostID {
            HostStore.setStoredLocalHostID(hostID)
        }

        let port = LocalHostRecoveryPolicy.extractPort(from: allHints)
        let healthz = await probeHealthz(port: port)

        var daemonRunning: Bool?
        var daemonWanted: Bool?
        if healthz == nil, let corralURL {
            if let status = await MacHostCommand.localRemoteStatus(corral: corralURL) {
                daemonRunning = status.running
                daemonWanted = status.wanted
            }
        }

        let canRestart: Bool = {
            guard let last = lastRestartAttemptAt else { return true }
            return Date().timeIntervalSince(last) >= LocalHostRecoveryPolicy.restartCooldownSeconds
        }()

        let action = LocalHostRecoveryPolicy.decide(
            healthz: healthz,
            daemonRunning: daemonRunning,
            daemonWanted: daemonWanted,
            canAttemptRestart: canRestart
        )

        switch action {
        case .none:
            return
        case .reconnectOnly:
            client.reconnectNow(force: true)
        case .waitForWorkerAndReconnect:
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, !client.isUsable else { return }
            client.reconnectNow(force: true)
        case .startDaemon:
            guard let corralURL else { return }
            lastRestartAttemptAt = Date()
            await MacHostCommand.ensureLocalRemoteStarted(corral: corralURL, force: false)
            guard !Task.isCancelled, !client.isUsable else { return }
            client.reconnectNow(force: true)
        case .forceRestartWedgedDaemon:
            guard let corralURL else { return }
            lastRestartAttemptAt = Date()
            await MacHostCommand.ensureLocalRemoteStarted(corral: corralURL, force: true)
            guard !Task.isCancelled, !client.isUsable else { return }
            client.reconnectNow(force: true)
        }
    }

    private func probeHealthz(port: Int) async -> LocalHostRecoveryPolicy.GatewayHealth? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/healthz") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 2
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return LocalHostRecoveryPolicy.parseHealthz(data)
        } catch {
            return nil
        }
    }
}
