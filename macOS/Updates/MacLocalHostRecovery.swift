import Foundation

/// Automatically detects and recovers a dead, restarting, wedged, or newly-migrated
/// local `corral remote` daemon when the Mac client is connecting to its own machine.
@MainActor
final class MacLocalHostRecovery {
    static let shared = MacLocalHostRecovery()

    private var recoveryTask: Task<Void, Never>?
    private var versionCheckTask: Task<Void, Never>?
    private var lastRestartAttemptAt: Date?
    private var lastVersionCheckAt: Date?

    private init() {}

    /// Synchronous heuristic check for whether `host` represents This Mac.
    func isSameMachine(host: HostInfo) -> Bool {
        guard !MacHostCommand.isSandboxed else { return false }
        let allHints = host.localHints + [host.lastLocalHint].compactMap { $0 }
        return (HostStore.storedLocalHostID == host.hostID)
            || (SameMachineHost.loopbackHint(for: allHints) != nil)
    }

    /// Resolves the local `corral` CLI executable if `host` is confirmed to be This Mac.
    func resolveLocalCorralIfSameMachine(host: HostInfo) async -> URL? {
        guard !MacHostCommand.isSandboxed else { return nil }
        guard let corralURL = await MacHostCommand.locateCorral() else { return nil }
        if let localID = await MacHostCommand.localHostID(corral: corralURL) {
            HostStore.setStoredLocalHostID(localID)
            guard localID == host.hostID else { return nil }
            return corralURL
        }
        guard isSameMachine(host: host) else { return nil }
        if HostStore.storedLocalHostID != host.hostID {
            HostStore.setStoredLocalHostID(host.hostID)
        }
        return corralURL
    }

    /// Returns true if the local `corral remote` HTTP gateway responds healthy on loopback.
    func isLocalGatewayHealthy(for host: HostInfo) async -> Bool {
        let allHints = host.localHints + [host.lastLocalHint].compactMap { $0 }
        let port = LocalHostRecoveryPolicy.extractPort(from: allHints)
        return await probeHealthz(port: port) != nil
    }

    /// Re-mints a local pairing link via `corral remote pair --json` (which also starts
    /// the background service if stopped) and pairs This Mac in-process, preserving
    /// `hostID`, `customName`, cached sessions, and saved workspace panes.
    func repairLocalConnection(
        host: HostInfo,
        appModel: AppModel
    ) async throws {
        guard let corralURL = await MacHostCommand.locateCorral() else {
            throw MacHostCommand.Failure.message(String(localized: "mac.pairing.corral_missing_after_install"))
        }
        // Do not open a pairing window if the shared identity cannot be read.
        _ = try HostStore.shared.loadOrCreateDevicePrivateKey()
        let link = try await MacHostCommand.pairingLink(corral: corralURL)
        let payload = try PairingPayload.parse(string: link)
        guard payload.hostID == host.hostID else { throw PairingParseError.hostIDMismatch }
        _ = try await appModel.completePairing(payload, deviceName: UIDeviceName.current)
        HostStore.setStoredLocalHostID(payload.hostID)
    }

    /// Starts (or restarts) the local `corral remote` background service and reconnects,
    /// falling back to local in-process re-pairing if the local daemon rejects the current
    /// device identity.
    func startLocalServiceAndReconnect(host: HostInfo, appModel: AppModel) async throws {
        guard let corralURL = await MacHostCommand.locateCorral() else {
            throw MacHostCommand.Failure.message(String(localized: "mac.pairing.corral_missing_after_install"))
        }
        await MacHostCommand.ensureLocalRemoteStarted(corral: corralURL, force: true)
        await appModel.connect(to: host)
        if !appModel.isConnected(to: host) {
            try await repairLocalConnection(host: host, appModel: appModel)
        }
    }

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
