import Foundation
import Network
import Observation

/// 全局应用状态：开发机列表、当前连接与远程客户端。
@MainActor
@Observable
final class AppModel {
    enum ConnectionState: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case reconnecting
        case failed(String)
    }

    private(set) var hosts: [HostInfo] = []
    #if DEBUG
    func setHostsForInspection(_ hosts: [HostInfo]) {
        self.hosts = hosts
    }
    #endif
    var selectedHostID: String?
    /// 当前这条连接真正对应的开发机。和「界面刚点中的那一台」分开记，切机时不能先改选中再拿它判断要不要换连接。
    private(set) var connectedHostID: String?

    /// 当前连接 hello 带回的配对权限（"readonly" 则隐藏复制/接力菜单；nil 按旧开发机 full 处理）。
    private(set) var connectedAccess: String?
    /// Active runtimes reported by the connected host's latest `hello`.
    private(set) var connectedRuntimes: [RuntimeEntry] = []
    /// Live host capability flags synced from `RemoteClient` (including dynamic `CH_CAPABILITIES` updates).
    private(set) var hostCapabilities: HostCapabilities = .empty
    /// Live media availability and handshake generation mirrored from `RemoteClient`
    /// so SwiftUI views observe in-place reconnects cleanly.
    private(set) var supportsMediaImage = false
    private(set) var mediaConnectionGeneration = 0
    /// 当前连接 hello 带回的配对权限（"readonly" 隐藏复制/接力菜单；nil 按旧开发机 full 处理）。
    private(set) var connectionState: ConnectionState = .disconnected
    /// 当前连接通路（局域网 / 中继），未连上时为 nil。
    private(set) var activeTransport: ConnectionTransport?
    private(set) var client: RemoteClient?
    @ObservationIgnored private var autoRepairedLocalHostIDs: Set<String> = []
    /// Restart feedback shared by the iPhone and Mac session surfaces.
    let restarts = SessionRestartTracker()
    /// Follow-up prompt queue shared across active and background sessions.
    let followUpQueue = FollowUpQueueStore()
    /// 会话对话内容字号档位（写入 UserDefaults）。
    var sessionTextSize: SessionTextSize {
        didSet {
            guard sessionTextSize != oldValue else { return }
            UserDefaults.standard.set(sessionTextSize.rawValue, forKey: SessionTextSize.storageKey)
            #if os(iOS)
            mobileChatZoomScale = Double(sessionTextSize.scale)
            #endif
        }
    }
    #if os(iOS)
    /// Cross-session mobile Chat View zoom scale (persisted independently of TUI zoom).
    var mobileChatZoomScale: Double {
        didSet {
            let clamped = MobileZoomPreferences.clampChatScale(mobileChatZoomScale)
            if mobileChatZoomScale != clamped {
                mobileChatZoomScale = clamped
                return
            }
            MobileZoomPreferences.saveChatScale(clamped)
        }
    }
    /// Cross-session mobile TUI font size in points (persisted independently of Chat zoom).
    var mobileTerminalFontSize: Double {
        didSet {
            let clamped = MobileZoomPreferences.clampTerminalFontSize(mobileTerminalFontSize)
            if mobileTerminalFontSize != clamped {
                mobileTerminalFontSize = clamped
                return
            }
            MobileZoomPreferences.saveTerminalFontSize(clamped)
        }
    }
    #endif
    /// 应用内语言（写入 UserDefaults；同时同步 AppleLanguages 供下次启动的
    /// Foundation 文案使用，SwiftUI 文案经 locale 环境即时切换）。
    var appLanguage: AppLanguage {
        didSet {
            guard appLanguage != oldValue else { return }
            UserDefaults.standard.set(appLanguage.rawValue, forKey: AppLanguage.storageKey)
            AppLanguageSynchronizer.apply(appLanguage)
        }
    }
    /// 浅色 / 深色 / 跟随系统（写入 UserDefaults）。
    var appAppearance: AppAppearance {
        didSet {
            guard appAppearance != oldValue else { return }
            UserDefaults.standard.set(appAppearance.rawValue, forKey: AppAppearance.storageKey)
        }
    }
    /// Whether agent activity rows (tool call summaries) appear in chat timelines.
    var showAgentActivity: Bool {
        didSet {
            guard showAgentActivity != oldValue else { return }
            ChatDisplayPreferences.saveShowAgentActivity(showAgentActivity)
        }
    }
    /// Whether non-final assistant messages and activities auto-collapse once a turn's final message appears.
    var autoCollapseCompletedTurns: Bool {
        didSet {
            guard autoCollapseCompletedTurns != oldValue else { return }
            ChatDisplayPreferences.saveAutoCollapseCompletedTurns(autoCollapseCompletedTurns)
        }
    }

    @ObservationIgnored private let hostStore: HostStore
    @ObservationIgnored private var stateWatchTask: Task<Void, Never>?
    @ObservationIgnored private var stateChangeHandlerID: UUID?
    @ObservationIgnored private weak var stateChangeClient: RemoteClient?
    @ObservationIgnored private var readyWatchHandlerID: UUID?
    @ObservationIgnored private var transientDropAt: Date?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastPathSignature: String?
    @ObservationIgnored private var deferredPathCheck = false
    /// 冷启动抢答期间忽略 path 回调，避免刚开跑就被强制重连掐死。
    @ObservationIgnored private var suppressPathReconnectUntil: Date?
    /// 同一台开发机正在连时，后来的调用等这一轮结束，不要再开一条。
    @ObservationIgnored private var inFlightHostID: String?

    init(hostStore: HostStore = .shared) {
        self.hostStore = hostStore
        hosts = hostStore.hosts
        let resolvedTextSize = SessionTextSize.resolve(
            stored: UserDefaults.standard.string(forKey: SessionTextSize.storageKey)
        )
        sessionTextSize = resolvedTextSize
        #if os(iOS)
        mobileChatZoomScale = MobileZoomPreferences.loadChatScale(
            fallbackScale: Double(resolvedTextSize.scale)
        )
        mobileTerminalFontSize = MobileZoomPreferences.loadTerminalFontSize()
        #endif
        appLanguage = AppLanguage.resolve(
            stored: UserDefaults.standard.string(forKey: AppLanguage.storageKey)
        )
        appAppearance = AppAppearance.resolve(
            stored: UserDefaults.standard.string(forKey: AppAppearance.storageKey)
        )
        showAgentActivity = ChatDisplayPreferences.loadShowAgentActivity()
        autoCollapseCompletedTurns = ChatDisplayPreferences.loadAutoCollapseCompletedTurns()
        if let initialHostID = hosts.first?.hostID {
            if let cached = Self.loadCachedCapabilities(for: initialHostID) {
                hostCapabilities = cached
            }
            if let cachedRuntimes = Self.loadCachedRuntimes(for: initialHostID) {
                connectedRuntimes = cachedRuntimes
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.startPathMonitor()
        }
        configureFollowUpQueue()
        ChatMarkdown.prewarm()
    }

    private static func capabilitiesCacheKey(for hostID: String) -> String {
        "corral.cachedCapabilities.\(hostID)"
    }

    private static func runtimesCacheKey(for hostID: String) -> String {
        "corral.cachedRuntimes.\(hostID)"
    }

    static func loadCachedCapabilities(for hostID: String) -> HostCapabilities? {
        guard let data = UserDefaults.standard.data(forKey: capabilitiesCacheKey(for: hostID)) else { return nil }
        return try? JSONDecoder().decode(HostCapabilities.self, from: data)
    }

    static func loadCachedRuntimes(for hostID: String) -> [RuntimeEntry]? {
        guard let data = UserDefaults.standard.data(forKey: runtimesCacheKey(for: hostID)) else { return nil }
        return (try? JSONDecoder().decode([RuntimeEntry].self, from: data))?.filter(\.isInstalled)
    }

    private static func saveCachedCapabilities(_ caps: HostCapabilities, for hostID: String) {
        guard !hostID.isEmpty else { return }
        let key = capabilitiesCacheKey(for: hostID)
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(caps) else { return }
            if UserDefaults.standard.data(forKey: key) != data {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    static func saveCachedRuntimes(_ runtimes: [RuntimeEntry], for hostID: String) {
        guard !hostID.isEmpty, let data = try? JSONEncoder().encode(runtimes) else { return }
        let key = runtimesCacheKey(for: hostID)
        if UserDefaults.standard.data(forKey: key) != data {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func removeCachedHostMetadata(for hostID: String) {
        UserDefaults.standard.removeObject(forKey: capabilitiesCacheKey(for: hostID))
        UserDefaults.standard.removeObject(forKey: runtimesCacheKey(for: hostID))
    }

    var selectedHost: HostInfo? {
        guard let selectedHostID else { return hosts.first }
        return hosts.first { $0.hostID == selectedHostID } ?? hosts.first
    }

    func refreshHosts() {
        let latest = hostStore.hosts
        if hosts != latest {
            hosts = latest
        }
    }

    func selectHost(_ host: HostInfo) {
        let changed = selectedHostID != host.hostID
        selectedHostID = host.hostID
        if changed, connectedHostID != host.hostID {
            let cached = Self.loadCachedCapabilities(for: host.hostID) ?? .empty
            if hostCapabilities != cached { hostCapabilities = cached }
            let runtimes = Self.loadCachedRuntimes(for: host.hostID) ?? []
            if connectedRuntimes != runtimes { connectedRuntimes = runtimes }
        }
    }

    /// 是否已经连着这台开发机。切到另一台时必须重连，不能只改选中项后继续拉上一台的会话。
    func isConnected(to host: HostInfo) -> Bool {
        !HostConnectionDecision.needsReconnect(
            connectedHostID: connectedHostID,
            targetHostID: host.hostID,
            isReady: connectionState == .connected && client != nil
        )
    }

    /// Resolves an actionable connection fault for the given host once initial
    /// connection / transient reconnect grace has failed.
    func currentConnectionIssue(
        for host: HostInfo,
        isLocalHost: Bool = false,
        feedLoadError: String? = nil,
        feedIsLoading: Bool = false
    ) -> (kind: ConnectionIssueKind, detailMessage: String)? {
        if isConnected(to: host) { return nil }
        let keychainCopy = String(localized: "connection.keychain_failed")
        let pairingCopy = String(localized: "error.pairing_required")
        if case let .failed(message) = connectionState {
            let kind = ConnectionFailureText.classify(
                errorMessage: message,
                isLocalHost: isLocalHost,
                keychainFailedCopy: keychainCopy,
                pairingRequiredCopy: pairingCopy
            )
            return (kind, message)
        }
        if connectionState == .connecting || feedIsLoading {
            return nil
        }
        if let feedLoadError, !feedLoadError.isEmpty {
            let kind = ConnectionFailureText.classify(
                errorMessage: feedLoadError,
                isLocalHost: isLocalHost,
                keychainFailedCopy: keychainCopy,
                pairingRequiredCopy: pairingCopy
            )
            return (kind, feedLoadError)
        }
        return nil
    }

    /// 连接当前选中的开发机。
    func connectSelectedHost() async {
        guard let host = selectedHost else {
            connectionState = .failed(String(localized: String.LocalizationValue("error.no_host")))
            return
        }
        await connect(to: host)
    }

    func connect(to host: HostInfo) async {
        if isConnected(to: host), client?.isUsable == true { return }
        if client?.reconnectHost?.hostID == host.hostID, connectionState == .reconnecting {
            client?.reconnectNow()
            return
        }
        if inFlightHostID == host.hostID {
            while inFlightHostID == host.hostID {
                do {
                    try await Task.sleep(for: .milliseconds(50))
                } catch {
                    return
                }
            }
            return
        }
        inFlightHostID = host.hostID
        defer {
            if inFlightHostID == host.hostID {
                inFlightHostID = nil
            }
        }
        // Owned by the model, not the caller: a view's `.task` is cancelled when the
        // user opens a machine, and that cancellation used to abort the data-plane
        // attach halfway. Awaiting an unstructured task does not propagate it.
        #if os(macOS)
        let work = Task.immediate(priority: .userInitiated) { await self.performConnect(to: host) }
        #else
        let work = Task { await self.performConnect(to: host) }
        #endif
        await work.value
    }

    private func performConnect(to host: HostInfo) async {
        #if DEBUG
        // Debug acceptance: render connection recovery states without mutating Keychain or daemon.
        if let simulated = ProcessInfo.processInfo.environment["CORRAL_INSPECTION_CONNECTION_ERROR"] {
            disconnect(clearSelection: false)
            selectedHostID = host.hostID
            switch simulated {
            case "keychain":
                connectionState = .failed(
                    ConnectionFailureMessage.text(for: HostKeychainError.keychainReadFailed(-25293))
                )
            case "pairing":
                connectionState = .failed(
                    RemoteClient.ConnectionError.pairingRequired.localizedDescription
                )
            default:
                connectionState = .failed(
                    RemoteClient.ConnectionError.timeout.localizedDescription
                )
            }
            return
        }
        #endif
        disconnect(clearSelection: false)
        if connectionState != .connecting { connectionState = .connecting }
        if activeTransport != nil { activeTransport = nil }
        if selectedHostID != host.hostID { selectedHostID = host.hostID }
        suppressPathReconnectUntil = Date().addingTimeInterval(PathReconnectGate.suppressSeconds)

        let remote: RemoteClient
        do {
            remote = try RemoteClient(hostStore: hostStore)
        } catch {
            let message = ConnectionFailureMessage.text(for: error)
            if connectionState != .failed(message) { connectionState = .failed(message) }
            return
        }
        #if os(macOS)
        if HostStore.DevicePairingMigration.requiresPairing(host.hostID),
           !MacLocalHostRecovery.shared.isSameMachine(host: host) {
            connectionState = .failed(RemoteClient.ConnectionError.pairingRequired.localizedDescription)
            return
        }
        #endif
        configureClientTheme(remote)
        client = remote
        remote.lastHelloName = UIDeviceName.current
        // Application readiness requires authenticated hello; push registration is independent.
        beginWatchingClientState(remote, hostID: host.hostID)

        do {
            let hello: HelloResponse
            if let prewarmed = LaunchHandshakePrewarmer.claimAuthenticated(
                hostID: host.hostID,
                publicKeyHex: host.publicKeyHex,
                includeLocal: true
            ) {
                do {
                    let boot = try await prewarmed.value
                    guard client === remote else {
                        boot.close()
                        return
                    }
                    hello = try remote.adoptPrewarmedBootstrap(
                        boot,
                        host: host,
                        includeLocal: true
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard client === remote else { return }
                    try await remote.connect(host: host)
                    guard client === remote else { return }
                    hello = try await remote.hello(name: UIDeviceName.current)
                }
            } else {
                try await remote.connect(host: host)
                guard client === remote else { return }
                hello = try await remote.hello(name: UIDeviceName.current)
            }
            guard client === remote else { return }
            Self.saveCachedCapabilities(remote.hostCapabilities, for: host.hostID)
            if let runtimes = remote.hostRuntimeCatalog {
                Self.saveCachedRuntimes(runtimes, for: host.hostID)
            }
            applyHelloRelayIfNeeded(hello, hostID: host.hostID)
            applyHelloP2PIfNeeded(hello, hostID: host.hostID)
            applyHelloLocalHintsIfNeeded(hello, hostID: host.hostID)
            applyHelloHostNameIfNeeded(hello, hostID: host.hostID)
            applyConnectionPresentation(
                state: .connected,
                transport: remote.activeTransport,
                hostID: host.hostID,
                access: hello.access,
                runtimes: remote.hostRuntimes,
                capabilities: remote.hostCapabilities
            )
            suppressPathReconnectUntil = nil
            if deferredPathCheck { deferredPathCheck = false; handleSceneBecameActive() }
            if remote.activeTransport == .relay || remote.activeTransport == .p2p {
                Task { [weak remote, weak self] in
                    await remote?.tryUpgradeToLocalIfNeeded()
                    guard let self, let remote, self.client === remote else { return }
                    if self.activeTransport != remote.activeTransport {
                        self.activeTransport = remote.activeTransport
                    }
                }
            }
            Task { @MainActor [weak self, weak remote] in
                guard let self, let remote, self.client === remote else { return }
                await self.requestPushAuthorizationIfNeeded()
                guard self.client === remote, !Task.isCancelled else { return }
                await self.registerPushIfNeeded(client: remote)
            }
        } catch is CancellationError {
            guard client === remote else { return }
            if remote.isUsable {
                applyConnectionPresentation(
                    state: .connected,
                    transport: remote.activeTransport,
                    hostID: host.hostID,
                    access: remote.confirmedAccess,
                    runtimes: remote.hostRuntimes
                )
                return
            }
            if remote.state == .reconnecting || remote.state == .connecting {
                if connectionState != .reconnecting { connectionState = .reconnecting }
                return
            }
            failConnection(from: remote, message: String(localized: String.LocalizationValue("connection.failed")))
        } catch {
            guard client === remote else { return }
            if remote.isUsable {
                applyConnectionPresentation(
                    state: .connected,
                    transport: remote.activeTransport,
                    hostID: host.hostID,
                    access: remote.confirmedAccess,
                    runtimes: remote.hostRuntimes
                )
                return
            }
            #if os(macOS)
            // When connecting to This Mac fails (e.g. a newly minted `com.caozc.corral`
            // device key is closed during WebSocket handshake with POSIX 57 / HTTP -1011,
            // or the local `corral remote` daemon is stopped), self-heal once per launch
            // via `corral remote pair --json` + in-process pairing.
            if !MacHostCommand.isSandboxed,
               !autoRepairedLocalHostIDs.contains(host.hostID),
               await MacLocalHostRecovery.shared.resolveLocalCorralIfSameMachine(host: host) != nil {
                autoRepairedLocalHostIDs.insert(host.hostID)
                do {
                    try await MacLocalHostRecovery.shared.repairLocalConnection(
                        host: host,
                        appModel: self
                    )
                    return
                } catch {
                    // Fall through to normal recovery presentation so the user gets guided recovery.
                }
            }
            #endif
            remote.recoverConnection(after: error)
            syncConnectionPresentation()
        }
    }

    private func failConnection(from remote: RemoteClient, message: String) {
        guard client === remote else { return }
        stopWatchingClientState()
        remote.disconnect()
        client = nil
        applyConnectionPresentation(
            state: .failed(message),
            transport: nil,
            hostID: nil,
            access: nil,
            runtimes: []
        )
    }

    func disconnect(clearSelection: Bool = true) {
        stopWatchingClientState()
        client?.disconnect()
        client = nil
        applyConnectionPresentation(
            state: .disconnected,
            transport: nil,
            hostID: nil,
            access: nil,
            runtimes: []
        )
        if clearSelection {
            selectedHostID = nil
        }
    }

    /// 应用回到前台：已空闲则强制重选路，禁止因为状态仍是 ready 就跳过。
    /// 换网虚惊不闪断：先轻量探测，路还通就保持 connected，只有真断才重连。
    func handleSceneBecameActive() {
        // 首轮抢答进行中：不要再开一条 connect / force 重连，否则互相取消。
        if connectionState == .connecting {
            return
        }
        if let client {
            if client.state == .ready {
                Task { [weak self] in
                    _ = await client.probeAndMigrateIfNeeded()
                    guard let self, self.client === client, !Task.isCancelled else { return }
                    self.syncConnectionPresentation()
                }
                return
            }
            client.reconnectNow()
        }
        syncConnectionPresentation()
        if client == nil, let host = selectedHost {
            Task { await connect(to: host) }
        }
    }

    /// 完成配对：连接 → pair → 持久化开发机。
    func completePairing(_ payload: PairingPayload, deviceName: String) async throws -> HostInfo {
        disconnect(clearSelection: false)
        connectionState = .connecting
        activeTransport = nil

        let remote = try RemoteClient(hostStore: hostStore)
        configureClientTheme(remote)
        client = remote

        // 与日常连接同一套抢答：局域网候选与中继并发，禁止串行死等。
        // 本地别名由 HostStore 持有：抢答用的 HostInfo 只需路由身份，显示走 displayName。
        let host = HostInfo(from: payload)
        do {
            try await remote.connect(host: host, forPairing: true)
            try Task.checkCancellation()
            guard client === remote else { throw CancellationError() }
            _ = try await remote.pair(code: payload.pairingCode, name: deviceName, platform: UIDeviceName.pairingPlatform)
            try Task.checkCancellation()
            guard client === remote else { throw CancellationError() }
        } catch {
            failConnection(from: remote, message: ConnectionFailureMessage.text(for: error))
            throw error
        }
        hostStore.addFromPairing(payload)
        // If the QR omitted r=, hello may still carry the host's configured relay.
        let hello: HelloResponse
        do {
            hello = try await remote.hello(name: deviceName)
            try Task.checkCancellation()
            guard client === remote else { throw CancellationError() }
            Self.saveCachedCapabilities(remote.hostCapabilities, for: payload.hostID)
            if let runtimes = remote.hostRuntimeCatalog {
                Self.saveCachedRuntimes(runtimes, for: payload.hostID)
            }
            applyHelloRelayIfNeeded(hello, hostID: payload.hostID)
            applyHelloLocalHintsIfNeeded(hello, hostID: payload.hostID)
            applyHelloHostNameIfNeeded(hello, hostID: payload.hostID)
        } catch {
            refreshHosts()
            guard client === remote else { throw CancellationError() }
            remote.recoverConnection(after: error)
            syncConnectionPresentation()
            beginWatchingClientState(remote, hostID: payload.hostID)
            throw error
        }
        try Task.checkCancellation()
        guard client === remote else { throw CancellationError() }
        selectedHostID = payload.hostID
        applyConnectionPresentation(
            state: .connected,
            transport: remote.activeTransport,
            hostID: payload.hostID,
            access: hello.access,
            runtimes: remote.hostRuntimes,
            capabilities: remote.hostCapabilities
        )
        refreshHosts()
        beginWatchingClientState(remote, hostID: payload.hostID)
        Task { @MainActor [weak self, weak remote] in
            guard let self, let remote, self.client === remote else { return }
            await self.requestPushAuthorizationIfNeeded()
            guard self.client === remote, !Task.isCancelled else { return }
            await self.registerPushIfNeeded(client: remote)
        }
        // 持久化异常时仍返回配对结果，避免强制解包崩溃。
        return hostStore.host(for: payload.hostID) ?? HostInfo(from: payload)
    }

#if DEBUG
    /// Observe a socket-free client through the same watcher used by real connections.
    func observeConnectionForTesting(_ remote: RemoteClient, hostID: String) {
        client = remote
        beginWatchingClientState(remote, hostID: hostID)
    }
#endif

    /// 把底层连接状态同步到界面，避免重连中仍显示「已连接」。
    private func beginWatchingClientState(_ remote: RemoteClient, hostID: String) {
        stopWatchingClientState()
        stateChangeClient = remote
        readyWatchHandlerID = remote.addReadyHandler { [weak self, weak remote] in
            guard let self, let remote, self.client === remote, remote.isUsable else { return }
            self.applyConnectionPresentation(
                state: .connected,
                transport: remote.activeTransport,
                hostID: hostID,
                access: remote.confirmedAccess,
                runtimes: remote.hostRuntimes
            )
            if self.deferredPathCheck { self.deferredPathCheck = false; self.handleSceneBecameActive() }
        }
        stateChangeHandlerID = remote.addStateChangeHandler { [weak self, weak remote] in
            guard let self, let remote else { return }
            self.syncWatchedClient(remote, hostID: hostID)
        }
        syncWatchedClient(remote, hostID: hostID)
    }

    private func stopWatchingClientState() {
        stateWatchTask?.cancel()
        stateWatchTask = nil
        transientDropAt = nil
        if let stateChangeHandlerID {
            stateChangeClient?.removeStateChangeHandler(stateChangeHandlerID)
        }
        if let readyWatchHandlerID {
            stateChangeClient?.removeReadyHandler(readyWatchHandlerID)
        }
        stateChangeHandlerID = nil
        readyWatchHandlerID = nil
        stateChangeClient = nil
    }

    private func syncWatchedClient(_ remote: RemoteClient, hostID: String) {
        guard client === remote else {
            stopWatchingClientState()
            return
        }
        if supportsMediaImage != remote.supportsMediaImage {
            supportsMediaImage = remote.supportsMediaImage
        }
        if mediaConnectionGeneration != remote.connectionGeneration {
            mediaConnectionGeneration = remote.connectionGeneration
        }
        if hostCapabilities != remote.hostCapabilities {
            // Do not overwrite hydrated SWR capabilities with `.empty` before `hello`
            // confirms live host capabilities.
            if remote.controlConfirmed || remote.hostCapabilities != .empty {
                hostCapabilities = remote.hostCapabilities
                if remote.controlConfirmed {
                    Self.saveCachedCapabilities(remote.hostCapabilities, for: hostID)
                }
            }
        }
        let current = remote.state
        let transport = remote.activeTransport
        switch current {
        case .ready:
            guard remote.controlConfirmed else {
                handleTransientDrop(remote: remote, hostID: hostID, targetTransport: nil)
                return
            }
            transientDropAt = nil
            stateWatchTask?.cancel()
            stateWatchTask = nil
            applyConnectionPresentation(
                state: .connected,
                transport: transport,
                hostID: hostID,
                access: remote.confirmedAccess,
                runtimes: remote.hostRuntimes
            )
            #if os(macOS)
            MacLocalHostRecovery.shared.noteConnected(hostID: hostID, host: hostStore.host(for: hostID))
            #endif
        case .connecting, .handshaking, .reconnecting:
            guard connectionState == .connected else {
                transientDropAt = nil
                stateWatchTask?.cancel()
                stateWatchTask = nil
                if activeTransport != transport { activeTransport = transport }
                return
            }
            handleTransientDrop(remote: remote, hostID: hostID, targetTransport: transport)
        case .disconnected:
            transientDropAt = nil
            stateWatchTask?.cancel()
            stateWatchTask = nil
            applyConnectionPresentation(
                state: remote.terminalConnectionError.map { .failed($0) } ?? .disconnected,
                transport: nil,
                hostID: nil,
                access: nil,
                runtimes: []
            )
        }
    }

    private func handleTransientDrop(
        remote: RemoteClient,
        hostID: String,
        targetTransport: ConnectionTransport?
    ) {
        // Immediate reconnects usually settle within milliseconds; keep the
        // connected bar during grace and schedule one wake-up at expiry.
        let since = transientDropAt ?? Date()
        transientDropAt = since
        if TransientDropPolicy.shouldShowReconnecting(droppedAt: since) {
            transientDropAt = nil
            stateWatchTask?.cancel()
            stateWatchTask = nil
            if activeTransport != targetTransport { activeTransport = targetTransport }
            if connectionState != .reconnecting { connectionState = .reconnecting }
            #if os(macOS)
            MacLocalHostRecovery.shared.noteReconnecting(
                hostID: hostID,
                host: hostStore.host(for: hostID),
                client: remote
            )
            #endif
            return
        }
        guard stateWatchTask == nil else { return }
        let remaining = max(0.05, TransientDropPolicy.presentationGrace - Date().timeIntervalSince(since) + 0.02)
        stateWatchTask = Task { [weak self, weak remote] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, let self, let remote else { return }
            self.stateWatchTask = nil
            self.syncWatchedClient(remote, hostID: hostID)
        }
    }

    private func applyConnectionPresentation(
        state: ConnectionState,
        transport: ConnectionTransport?,
        hostID: String?,
        access: String?,
        runtimes: [RuntimeEntry],
        capabilities: HostCapabilities? = nil
    ) {
        if let capabilities, hostCapabilities != capabilities { hostCapabilities = capabilities }
        if let client {
            if supportsMediaImage != client.supportsMediaImage {
                supportsMediaImage = client.supportsMediaImage
            }
            if mediaConnectionGeneration != client.connectionGeneration {
                mediaConnectionGeneration = client.connectionGeneration
            }
        } else if supportsMediaImage {
            supportsMediaImage = false
        }
        if connectedAccess != access { connectedAccess = access }
        if connectedRuntimes != runtimes { connectedRuntimes = runtimes }
        if activeTransport != transport { activeTransport = transport }
        if connectionState != state { connectionState = state }
        if connectedHostID != hostID { connectedHostID = hostID }
    }

    private func syncConnectionPresentation() {
        guard let client else { return }
        if activeTransport != client.activeTransport { activeTransport = client.activeTransport }
        switch client.state {
        case .ready:
            if client.controlConfirmed {
                applyConnectionPresentation(
                    state: .connected,
                    transport: client.activeTransport,
                    hostID: client.reconnectHost?.hostID,
                    access: client.confirmedAccess,
                    runtimes: client.hostRuntimes
                )
            } else {
                if connectionState != .connecting { connectionState = .connecting }
            }
        case .connecting, .handshaking, .reconnecting:
            // A connected bar is left to the state watcher, which applies the
            // transient-drop grace; flipping here would flash Reconnecting on
            // every return to the foreground even when the reconnect is instant.
            if !TransientDropPolicy.syncKeepsConnectedBar(isConnectedBar: connectionState == .connected),
               connectionState != .reconnecting {
                connectionState = .reconnecting
            }
        case .disconnected:
            applyConnectionPresentation(
                state: client.terminalConnectionError.map { .failed($0) } ?? .disconnected,
                transport: nil,
                hostID: nil,
                access: nil,
                runtimes: []
            )
        }
    }

    func removeHost(_ host: HostInfo) {
        followUpQueue.clearHost(hostID: host.hostID)
        ChatDiagramRenderer.shared.forget(host: host.hostID)
        Self.removeCachedHostMetadata(for: host.hostID)
        hostStore.removeHost(hostID: host.hostID)
        refreshHosts()
        if connectedHostID == host.hostID || inFlightHostID == host.hostID {
            disconnect(clearSelection: false)
        }
        if selectedHostID == host.hostID {
            selectedHostID = hosts.first?.hostID
        }
    }

    /// hello 带回非空中继地址时写回 Host；当前会话可仍走局域网，下次重连会优先尝试中继兜底。
    private func applyHelloRelayIfNeeded(_ hello: HelloResponse, hostID: String) {
        guard let relay = hello.relayURL, !relay.isEmpty else { return }
        guard var stored = hostStore.host(for: hostID) else { return }
        guard stored.relayURL != relay else { return }
        stored.relayURL = relay
        hostStore.upsertHost(stored)
        refreshHosts()
    }

    /// hello 带回 `iroh` P2P 端点与中继提示时写回 Host，已配对旧设备无需重扫即可跨网 P2P 直连。
    private func applyHelloP2PIfNeeded(_ hello: HelloResponse, hostID: String) {
        guard var stored = hostStore.host(for: hostID) else { return }
        var changed = false
        if hello.p2pEnabled == false {
            if stored.p2pEndpointID != nil || stored.p2pRelayURL != nil {
                stored.p2pEndpointID = nil
                stored.p2pRelayURL = nil
                changed = true
            }
        } else if let ep = hello.p2pEndpointID, !ep.isEmpty {
            if stored.p2pEndpointID != ep {
                stored.p2pEndpointID = ep
                changed = true
            }
            if let pr = hello.p2pRelayURL, !pr.isEmpty, stored.p2pRelayURL != pr {
                stored.p2pRelayURL = pr
                changed = true
            }
        }
        guard changed else { return }
        hostStore.upsertHost(stored)
        refreshHosts()
        client?.refreshReconnectHostFromStore()
    }

    /// hello 带回 `local_hints` 时合并写回 Host（有变化才写盘 + 刷新）。
    /// DHCP 换 IP 后下次重连/换网直接用新地址，不必重新配对或等 Bonjour。
    /// 同时把同一份快照同步进 `RemoteClient`，避免抢答仍拿连接时的旧 IP。
    private func applyHelloLocalHintsIfNeeded(_ hello: HelloResponse, hostID: String) {
        guard let hints = hello.localHints, !hints.isEmpty else { return }
        guard let stored = hostStore.host(for: hostID) else { return }
        let merged = stored.mergingLocalHints(hints)
        guard merged.localHints != stored.localHints else { return }
        hostStore.updateLocalHints(hostID: hostID, hints: hints)
        if let refreshed = hostStore.host(for: hostID) {
            client?.syncReconnectHost(refreshed)
        }
        refreshHosts()
    }

    /// hello 带回开发机默认名：只更新 `name`，本地别名照旧优先显示。
    /// 服务端 rename 后手机下次连上自动跟随；已设别名的机器显示不变。
    private func applyHelloHostNameIfNeeded(_ hello: HelloResponse, hostID: String) {
        guard let stored = hostStore.host(for: hostID) else { return }
        let before = stored.displayName
        hostStore.applyHelloHostName(hostID: hostID, name: hello.hostName)
        if hostStore.host(for: hostID)?.displayName != before {
            refreshHosts()
        }
    }

    // MARK: - iOS APNs registration (Mac local notifications live in the Mac shell)

    private func requestPushAuthorizationIfNeeded() async {
        #if os(iOS)
        await PushRegistrar.shared.requestAuthorizationIfNeeded()
        #endif
    }

    private func registerPushIfNeeded(client remote: RemoteClient) async {
        #if os(iOS)
        await PushRegistrar.shared.registerIfNeeded(client: remote)
        #endif
    }

    // MARK: - 网络路径变化

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.handlePathUpdate(path)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.caozc.corral.path"))
    }

    private func handlePathUpdate(_ path: NWPath) {
        let signature = pathSignature(path)
        let previous = lastPathSignature
        lastPathSignature = signature
        // 首次回调是基线，不触发重连。
        guard previous != nil, previous != signature else { return }
        guard path.status == .satisfied else { return }
        guard PathReconnectGate.shouldHandlePathChange(
            connectionStateIsConnecting: connectionState == .connecting,
            suppressUntil: suppressPathReconnectUntil
        ) else { deferredPathCheck = true; return }

        // The monitor observes interfaces, not whether this host is reachable.
        // A real encrypted hello decides whether the existing path needs replacement.
        handleSceneBecameActive()
    }

    private func pathSignature(_ path: NWPath) -> String {
        var parts: [String] = [String(describing: path.status)]
        if path.usesInterfaceType(.wifi) { parts.append("wifi") }
        if path.usesInterfaceType(.cellular) { parts.append("cellular") }
        if path.usesInterfaceType(.wiredEthernet) { parts.append("eth") }
        if path.isExpensive { parts.append("expensive") }
        if path.isConstrained { parts.append("constrained") }
        return parts.joined(separator: "|")
    }
}

#if os(macOS)
#if canImport(AppKit)
import AppKit
#endif
#endif
#if os(iOS)
#if canImport(UIKit)
import UIKit
#endif
#endif

extension AppModel {
    private func configureClientTheme(_ remote: RemoteClient) {
        #if os(macOS) && canImport(AppKit)
        remote.terminalThemeProvider = {
            let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)
            let dark = appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return (dark ? TerminalColorScheme.dark : .light).theme
        }
        #elseif os(iOS) && canImport(UIKit)
        remote.terminalThemeProvider = {
            let style = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .traitCollection.userInterfaceStyle
                ?? UITraitCollection.current.userInterfaceStyle
            return (style == .dark ? TerminalColorScheme.dark : .light).theme
        }
        #endif
    }
}

/// 跨平台设备名。
enum UIDeviceName {
    #if !os(iOS)
    private nonisolated static let cachedMacName: String = Host.current().localizedName ?? "Corral"
    #endif

    static var current: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        cachedMacName
        #endif
    }

    /// Platform label shown in the host's paired-device list.
    static var pairingPlatform: String {
        #if os(macOS)
        "macos"
        #else
        "ios"
        #endif
    }
}

/// 切开发机时是否要重新建连。
///
/// 已连上时若先改「当前选中」再拿选中项判断「是不是这台」，切到另一台会永远跳过重连，
/// 列表就会继续显示上一台的会话。
nonisolated enum HostConnectionDecision: Sendable {
    static func needsReconnect(
        connectedHostID: String?,
        targetHostID: String,
        isReady: Bool
    ) -> Bool {
        !isReady || connectedHostID != targetHostID
    }
}

extension AppModel {
    /// Identity of the live client, so views restart host subscriptions when it is replaced.
    var clientIdentity: ObjectIdentifier? { client.map(ObjectIdentifier.init) }

    func syncFollowUpQueueFromSessionList(_ sessions: [SessionSummary], hostID: String) {
        let isReady = connectedHostID == hostID && connectionState == .connected && client?.state == .ready
        followUpQueue.syncUnmountedSessions(sessions, hostID: hostID, isHostReady: isReady)
    }

    private func configureFollowUpQueue() {
        followUpQueue.backgroundDispatcher = { [weak self] target, item in
            guard let self else { return .deferred }
            return await self.dispatchFollowUpInBackground(target: target, item: item)
        }
    }

    private func dispatchFollowUpInBackground(
        target: FollowUpTarget,
        item: FollowUpItem
    ) async -> FollowUpDispatchResult {
        #if DEBUG
        guard !ProcessInfo.processInfo.arguments.contains("-CorralInspectFollowUpQueue") else {
            return .deferred
        }
        #endif
        guard connectedHostID == target.hostID,
              connectionState == .connected,
              let client,
              client.state == .ready else {
            return .deferred
        }
        if !item.files.isEmpty && !client.supportsInputFile {
            return .failed(String(localized: "composer.file_host_unsupported"))
        }
        do {
            for image in item.images {
                let commandID = image.commandID ?? UUID().uuidString
                let payload = try await client.call(
                    WireProtocol.mInputImage,
                    params: [
                        "key": target.sessionKey,
                        "data": image.base64,
                        "command_id": commandID,
                    ]
                )
                try await confirmFollowUpReceipt(payload, commandID: commandID, target: target.sessionKey, client: client)
            }
            for file in item.files {
                try await sendQueuedFile(file, sessionKey: target.sessionKey, client: client)
            }
            let textCommandID = UUID().uuidString
            let payload = try await client.call(
                WireProtocol.mInputText,
                params: [
                    "key": target.sessionKey,
                    "text": item.text,
                    "submit": true,
                    "command_id": textCommandID,
                    "lease_sec": 90,
                ]
            )
            try await confirmFollowUpReceipt(payload, commandID: textCommandID, target: target.sessionKey, client: client)
            return .sent
        } catch {
            let message = (error as? RemoteCallError)?.message ?? error.localizedDescription
            return .failed(message)
        }
    }

    private func sendQueuedFile(
        _ file: StagedSendFile,
        sessionKey: String,
        client: RemoteClient
    ) async throws {
        guard !file.data.isEmpty, file.data.count <= ComposerSendPolicy.maxFileAttachmentBytes else {
            throw CommandDeliveryError.rejected(String(localized: "composer.file_too_large"))
        }
        let commandID = file.commandID ?? UUID().uuidString
        let chunkSize = ComposerSendPolicy.fileChunkRawBytes
        let chunkCount = max(1, (file.data.count + chunkSize - 1) / chunkSize)
        if chunkCount == 1 {
            let payload = try await client.call(
                WireProtocol.mInputFile,
                params: [
                    "key": sessionKey,
                    "filename": file.name,
                    "data": file.data.base64EncodedString(),
                    "command_id": commandID,
                ]
            )
            try await confirmFollowUpReceipt(payload, commandID: commandID, target: sessionKey, client: client)
            return
        }
        let uploadID = UUID().uuidString
        var lastPayload: Any = [:]
        for index in 0..<chunkCount {
            let start = index * chunkSize
            let end = min(file.data.count, start + chunkSize)
            let chunk = file.data[start..<end]
            var params: [String: Any] = [
                "key": sessionKey,
                "filename": file.name,
                "data": chunk.base64EncodedString(),
                "upload_id": uploadID,
                "chunk_index": index,
                "chunk_count": chunkCount,
            ]
            if index == chunkCount - 1 {
                params["command_id"] = commandID
            }
            lastPayload = try await client.call(WireProtocol.mInputFile, params: params)
        }
        try await confirmFollowUpReceipt(lastPayload, commandID: commandID, target: sessionKey, client: client)
    }

    private func confirmFollowUpReceipt(
        _ payload: Any, commandID: String, target: String, client: RemoteClient
    ) async throws {
        guard client.supportsCommandReceipts else { return }
        try await FollowUpDeliveryReceipt.confirm(payload) {
            try await client.call(WireProtocol.mCommandStatus, params: ["command_id": commandID, "key": target])
        }
    }
}
