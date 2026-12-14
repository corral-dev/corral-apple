import Foundation
import IrohLib
import os

/// Early cold-launch bootstrap prewarmer: starts racing the default paired host,
/// completes the encrypted control `hello`, and begins attaching the data plane
/// immediately at process entry (before AppKit/SwiftUI finish building windows)
/// so network I/O overlaps 100% with UI construction.
/// Strict zombie-channel guard: any unclaimed, mismatched or expired sockets are
/// closed immediately.
nonisolated enum LaunchHandshakePrewarmer {
    struct AuthenticatedDataPlane: @unchecked Sendable {
        let win: HandshakeRace.Win
        let plane: PlaneIO
        let attachDurationMs: Double

        func close() {
            plane.stop()
            win.close()
        }
    }

    struct AuthenticatedBootstrap: @unchecked Sendable {
        let controlWin: HandshakeRace.Win
        let controlPlane: PlaneIO
        let hello: HelloResponse
        let helloPayload: [String: Any]
        let deviceName: String
        let raceDurationMs: Double
        let dataBind: String?
        let dataPlaneTask: Task<AuthenticatedDataPlane, Error>?

        func close() {
            controlPlane.stop()
            controlWin.close()
            if let dataPlaneTask {
                dataPlaneTask.cancel()
                Task.detached(priority: .utility) {
                    if let data = try? await dataPlaneTask.value {
                        data.close()
                    }
                }
            }
        }
    }

    private struct Entry {
        let hostID: String
        let publicKeyHex: String
        let includeLocal: Bool
        let startedAt: ContinuousClock.Instant
        let task: Task<AuthenticatedBootstrap, Error>
    }

    private static let state = OSAllocatedUnfairLock<Entry?>(initialState: nil)
    /// Discard a prewarmed session if not claimed promptly after process entry.
    private static let maxAgeSeconds: Double = 8.0

    static func prewarm(
        host: HostInfo,
        devicePrivateKey: Data,
        deviceMLDSA65Seed: Data? = nil,
        includeLocal: Bool,
        deviceName: String,
        terminalTheme: TerminalTheme? = nil
    ) {
        guard let publicKey = host.publicKeyData else { return }
        let candidates = host.connectCandidates(
            includeLocal: includeLocal,
            defaultRelay: RemoteClient.defaultRelayURL,
            bonjourHints: [],
            round: 0
        )
        guard !candidates.isEmpty || includeLocal else { return }
        if host.p2pEndpointID?.isEmpty == false {
            Task.detached(priority: .utility) {
                await IrohEndpointManager.shared.prewarmIfNeeded()
            }
        }
        let task = Task.detached(priority: .userInitiated) { () throws -> AuthenticatedBootstrap in
            let raceStart = ContinuousClock.now
            let hostPQPK = host.pqPublicKeyData
            let controlWin = try await RemoteClient.raceHandshakes(
                candidates: candidates,
                devicePrivateKey: devicePrivateKey,
                hostPublicKey: publicKey,
                deviceMLDSA65Seed: deviceMLDSA65Seed,
                hostPQPublicKey: hostPQPK,
                overallTimeout: PathRaceBudget.overallTimeout,
                discoveryHost: includeLocal ? host : nil
            )
            let raceDurationMs = raceStart.duration(to: .now).seconds * 1000.0
            let controlPlane = PlaneIO(win: controlWin)
            do {
                try Task.checkCancellation()
                let devPQBase64: String? = {
                    if #available(iOS 26.0, macOS 26.0, *), let seed = deviceMLDSA65Seed,
                       let id = try? RemoteMLDSA65Identity(seedRepresentation: seed)
                    {
                        return id.publicKeyBytes.base64EncodedString()
                    }
                    return nil
                }()
                let baseParams = WireProtocol.controlHelloParams(name: deviceName, pqPublicKeyBase64: devPQBase64)
                let params = WireProtocol.applyingTerminalTheme(
                    terminalTheme,
                    to: baseParams,
                    method: WireProtocol.mHello
                )
                let raw = try await sendPrewarmRequest(
                    on: controlPlane,
                    id: -101,
                    method: WireProtocol.mHello,
                    params: params,
                    timeout: PathRaceBudget.overallTimeout
                )
                if let ok = raw["ok"] as? Bool, !ok {
                    if let error = RemoteCallError(from: raw) { throw error }
                    throw RemoteClient.ConnectionError.invalidResponse
                }
                let payload = raw["d"] as? [String: Any] ?? [:]
                let hello = try RemoteJSONDecoder.decode(HelloResponse.self, from: payload)
                guard hello.paired else { throw RemoteClient.ConnectionError.pairingRequired }
                if let id = hello.hostID, host.hostID != "direct", id != host.hostID {
                    throw RemoteClient.ConnectionError.invalidResponse
                }
                let bind = WireProtocol.dataBind(fromHelloPayload: payload)
                let dataTask: Task<AuthenticatedDataPlane, Error>?
                if WireProtocol.shouldAttachDataPlane(dataBind: bind), let bind {
                    let dataCandidates = host.connectCandidates(
                        includeLocal: includeLocal,
                        defaultRelay: RemoteClient.defaultRelayURL,
                        bonjourHints: [],
                        round: 0
                    )
                    let sharedIrohConn = controlWin.irohConnection
                    dataTask = Task.detached(priority: .userInitiated) {
                        let attachT0 = ContinuousClock.now
                        let dataWin: HandshakeRace.Win
                        if let sharedIrohConn, controlWin.transport == .p2p {
                            dataWin = try await HandshakeRace.openMultiplexedIrohStream(
                                on: sharedIrohConn,
                                devicePrivateKey: devicePrivateKey,
                                hostPublicKey: publicKey,
                                deviceMLDSA65Seed: deviceMLDSA65Seed,
                                hostPQPublicKey: hostPQPK,
                                timeout: PathRaceBudget.overallTimeout
                            )
                        } else {
                            dataWin = try await RemoteClient.raceHandshakes(
                                candidates: dataCandidates,
                                devicePrivateKey: devicePrivateKey,
                                hostPublicKey: publicKey,
                                deviceMLDSA65Seed: deviceMLDSA65Seed,
                                hostPQPublicKey: hostPQPK,
                                overallTimeout: PathRaceBudget.overallTimeout,
                                discoveryHost: includeLocal ? host : nil
                            )
                        }
                        let dataPlane = PlaneIO(win: dataWin)
                        do {
                            try Task.checkCancellation()
                            let dataRaw = try await sendPrewarmRequest(
                                on: dataPlane,
                                id: -102,
                                method: WireProtocol.mHello,
                                params: WireProtocol.dataHelloParams(bind: bind, name: deviceName),
                                timeout: PathRaceBudget.overallTimeout
                            )
                            if let ok = dataRaw["ok"] as? Bool, !ok {
                                if let error = RemoteCallError(from: dataRaw) { throw error }
                                throw RemoteClient.ConnectionError.invalidResponse
                            }
                            let attachMs = attachT0.duration(to: .now).seconds * 1000.0
                            return AuthenticatedDataPlane(
                                win: dataWin,
                                plane: dataPlane,
                                attachDurationMs: attachMs
                            )
                        } catch {
                            dataPlane.stop()
                            dataWin.close()
                            throw error
                        }
                    }
                } else {
                    dataTask = nil
                }
                return AuthenticatedBootstrap(
                    controlWin: controlWin,
                    controlPlane: controlPlane,
                    hello: hello,
                    helloPayload: payload,
                    deviceName: deviceName,
                    raceDurationMs: raceDurationMs,
                    dataBind: bind,
                    dataPlaneTask: dataTask
                )
            } catch {
                controlPlane.stop()
                controlWin.close()
                throw error
            }
        }
        let previous = state.withLock { current -> Entry? in
            let old = current
            current = Entry(
                hostID: host.hostID,
                publicKeyHex: host.publicKeyHex,
                includeLocal: includeLocal,
                startedAt: .now,
                task: task
            )
            return old
        }
        if let previous {
            cancelAndClose(previous)
        }
        // Safety sweep: if never claimed (e.g. user unpaired or inspection skipped connect),
        // cancel and close the winning sockets so the host never keeps a zombie channel.
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(maxAgeSeconds))
            let stale = state.withLock { current -> Entry? in
                guard let entry = current, entry.task == task else { return nil }
                current = nil
                return entry
            }
            if let stale {
                cancelAndClose(stale)
            }
        }
    }

    static func claimAuthenticated(
        hostID: String,
        publicKeyHex: String,
        includeLocal: Bool
    ) -> Task<AuthenticatedBootstrap, Error>? {
        let entry = state.withLock { current -> Entry? in
            defer { current = nil }
            return current
        }
        guard let entry else { return nil }
        let age = entry.startedAt.duration(to: .now).seconds
        guard entry.hostID == hostID,
              entry.publicKeyHex == publicKeyHex,
              entry.includeLocal == includeLocal,
              age < maxAgeSeconds else {
            cancelAndClose(entry)
            return nil
        }
        return entry.task
    }

    static func discard() {
        let entry = state.withLock { current -> Entry? in
            defer { current = nil }
            return current
        }
        if let entry {
            cancelAndClose(entry)
        }
    }

    private static func cancelAndClose(_ entry: Entry) {
        entry.task.cancel()
        Task.detached(priority: .utility) {
            if let boot = try? await entry.task.value {
                boot.close()
            }
        }
    }

    private static func sendPrewarmRequest(
        on plane: PlaneIO,
        id: Int,
        method: String,
        params: [String: Any],
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        let timer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { plane.transport.close() }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            var request = WireMessage.request(id: id, method: method, params: params)
            request[WireProtocol.clientInstanceKey] = RemoteClient.clientInstanceID
            try plane.enqueue(request, compress: false)
            while !Task.isCancelled {
                guard let box = try await plane.pump() else { continue }
                let message = box.message
                guard message["t"] as? String == "res", message["id"] as? Int == id else { continue }
                return message
            }
            throw CancellationError()
        } onCancel: {
            plane.transport.close()
        }
    }
}

private nonisolated extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

@MainActor extension RemoteClient {
    /// 多路并发握手；第一路成功即取消其余。
    ///
    /// 必须非隔离：在主隔离域里 `await receive()` 会占住主线程，超时与其它候选都跑不了。
    /// 不用 TaskGroup：group 退出要等所有子任务结束，而一条连不通地址的 `receive`
    /// 可能挂几十秒，会把已经握手成功的赢家一起卡住。`HandshakeArena` 只等第一个
    /// 赢家，输家立刻被取消并关掉 socket，迟到的赢家也会被关掉——开发机侧不会再
    /// 留下永不确认的僵尸通道。
    nonisolated static func raceHandshakes(
        candidates: [ConnectCandidate],
        devicePrivateKey: Data,
        hostPublicKey: Data,
        deviceMLDSA65Seed: Data? = nil,
        hostPQPublicKey: Data? = nil,
        overallTimeout: TimeInterval,
        discoveryHost: HostInfo? = nil,
        discover: @escaping @Sendable (String) async -> [String] = { await LanDiscovery().browse(hostID: $0) }
    ) async throws -> HandshakeRace.Win {
        // 没人要的赢家（迟到 / 已取消）直接关 socket。
        let arena = HandshakeArbiter<HandshakeRace.Win> { win in win.close() }
        let raceStart = Date()
        for candidate in candidates {
            arena.launch {
                let race = HandshakeRace(
                    candidate: candidate,
                    devicePrivateKey: devicePrivateKey,
                    hostPublicKey: hostPublicKey,
                    deviceMLDSA65Seed: deviceMLDSA65Seed,
                    hostPQPublicKey: hostPQPublicKey
                )
                return try await race.run()
            }
        }
        if let discoveryHost {
            arena.launch {
                let hints = await discover(discoveryHost.hostID)
                try Task.checkCancellation()
                let known = Set(candidates.compactMap { $0.url?.absoluteString })
                var discoveredHost = discoveryHost
                discoveredHost.lastLocalHint = nil
                discoveredHost.localHints = hints
                let snapshot = discoveredHost
                let fresh = await MainActor.run {
                    snapshot.connectCandidates(includeLocal: true)
                        .filter { $0.transport == .local && !known.contains($0.url?.absoluteString ?? "") }
                }
                guard !fresh.isEmpty else { throw CancellationError() }
                // Nested race must not extend the outer budget: pass the remainder.
                let remaining = overallTimeout - Date().timeIntervalSince(raceStart)
                guard remaining > 1 else { throw CancellationError() }
                return try await raceHandshakes(
                    candidates: fresh,
                    devicePrivateKey: devicePrivateKey,
                    hostPublicKey: hostPublicKey,
                    deviceMLDSA65Seed: deviceMLDSA65Seed,
                    hostPQPublicKey: hostPQPublicKey,
                    overallTimeout: remaining
                )
            }
        }
        return try await arena.awaitWinner(overallTimeout: overallTimeout)
    }
}

// MARK: - 单路握手（可并发、可取消）

/// 独立于 `RemoteClient` 的一路握手尝试；失败、超时或取消时自行拆掉会话。
///
/// 关键约束：`URLSessionWebSocketTask.receive` 不响应 Swift Task 取消，只会在 socket
/// 被 `cancel(with:)` 后才返回。所以取消 / 超时必须**立刻关 socket**（见
/// `HandshakeSocketLifecycle`），而不是等 receive 自己醒来；否则连不通的地址会
/// 挂几十秒，开发机侧也会留下已握手、永不确认的僵尸通道占满名额。
nonisolated final class HandshakeRace: @unchecked Sendable {
    struct Win: @unchecked Sendable {
        let frameTransport: any RemoteFrameTransport
        let irohConnection: Connection?
        let channelID: Data
        let secureChannel: SecureChannel
        let transport: ConnectionTransport
        /// `ip:port` when `transport == .local`, for sticky last-good.
        let localHint: String?

        /// 赢家没人要（迟到 / 调用方已拆）时必须关掉，不能靠 ARC。
        func close() {
            frameTransport.close()
        }
    }

    private let candidate: ConnectCandidate
    private let devicePrivateKey: Data
    private let hostPublicKey: Data
    private let deviceMLDSA65Seed: Data?
    private let hostPQPublicKey: Data?

    init(
        candidate: ConnectCandidate,
        devicePrivateKey: Data,
        hostPublicKey: Data,
        deviceMLDSA65Seed: Data? = nil,
        hostPQPublicKey: Data? = nil
    ) {
        self.candidate = candidate
        self.devicePrivateKey = devicePrivateKey
        self.hostPublicKey = hostPublicKey
        self.deviceMLDSA65Seed = deviceMLDSA65Seed
        self.hostPQPublicKey = hostPQPublicKey
    }

    func run() async throws -> Win {
        switch candidate.kind {
        case .direct, .relay:
            return try await runWebSocket()
        case let .p2p(endpointID, relayHint):
            return try await runIroh(endpointID: endpointID, relayHint: relayHint)
        }
    }

    /// Opens a multiplexed data-plane bidirectional QUIC stream on an already
    /// hole-punched `iroh` control connection (zero extra hole-punch).
    static func openMultiplexedIrohStream(
        on connection: Connection,
        devicePrivateKey: Data,
        hostPublicKey: Data,
        deviceMLDSA65Seed: Data? = nil,
        hostPQPublicKey: Data? = nil,
        timeout: TimeInterval
    ) async throws -> Win {
        try Task.checkCancellation()
        let streamTransport = try await IrohEndpointManager.openFramedStream(
            on: connection,
            ownsConnection: false
        )
        let lifecycle = HandshakeSocketLifecycle {
            streamTransport.close()
        }
        let timer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            lifecycle.expire()
        }
        defer { timer.cancel() }

        do {
            let (channel, channelKeys) = try await withTaskCancellationHandler {
                try await Self.performHandshake(
                    transport: streamTransport,
                    startTransport: {},
                    devicePrivateKey: devicePrivateKey,
                    hostPublicKey: hostPublicKey,
                    deviceMLDSA65Seed: deviceMLDSA65Seed,
                    hostPQPublicKey: hostPQPublicKey
                )
            } onCancel: {
                lifecycle.close()
            }
            guard lifecycle.adopt() else {
                throw lifecycle.didTimeOut ? RemoteClient.ConnectionError.timeout : CancellationError()
            }
            return Win(
                frameTransport: streamTransport,
                irohConnection: connection,
                channelID: channel,
                secureChannel: channelKeys,
                transport: .p2p,
                localHint: nil
            )
        } catch {
            lifecycle.close()
            if lifecycle.didTimeOut { throw RemoteClient.ConnectionError.timeout }
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func runIroh(endpointID: String, relayHint: String?) async throws -> Win {
        try Task.checkCancellation()
        let activeLock = OSAllocatedUnfairLock<(any RemoteFrameTransport)?>(initialState: nil)
        let activeConnLock = OSAllocatedUnfairLock<Connection?>(initialState: nil)
        let lifecycle = HandshakeSocketLifecycle {
            let transport = activeLock.withLock { current -> (any RemoteFrameTransport)? in
                defer { current = nil }
                return current
            }
            transport?.close()
            let conn = activeConnLock.withLock { current -> Connection? in
                defer { current = nil }
                return current
            }
            if transport == nil, let conn {
                Task.detached(priority: .utility) {
                    try? conn.close(errorCode: 0, reason: Data())
                }
            }
        }
        let timeout = candidate.timeout
        let timer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            lifecycle.expire()
        }
        defer { timer.cancel() }

        do {
            let (transport, conn, channel, channelKeys) = try await withTaskCancellationHandler {
                let conn = try await IrohEndpointManager.shared.connect(
                    endpointID: endpointID,
                    relayHint: relayHint
                )
                activeConnLock.withLock { $0 = conn }
                try Task.checkCancellation()
                let streamTransport = try await IrohEndpointManager.openFramedStream(
                    on: conn,
                    ownsConnection: true
                )
                activeLock.withLock { $0 = streamTransport }
                let (channel, keys) = try await Self.performHandshake(
                    transport: streamTransport,
                    startTransport: {},
                    devicePrivateKey: devicePrivateKey,
                    hostPublicKey: hostPublicKey,
                    deviceMLDSA65Seed: deviceMLDSA65Seed,
                    hostPQPublicKey: hostPQPublicKey
                )
                return (streamTransport, conn, channel, keys)
            } onCancel: {
                lifecycle.close()
            }
            guard lifecycle.adopt() else {
                throw lifecycle.didTimeOut ? RemoteClient.ConnectionError.timeout : CancellationError()
            }
            return Win(
                frameTransport: transport,
                irohConnection: conn,
                channelID: channel,
                secureChannel: channelKeys,
                transport: .p2p,
                localHint: nil
            )
        } catch {
            lifecycle.close()
            if lifecycle.didTimeOut { throw RemoteClient.ConnectionError.timeout }
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func runWebSocket() async throws -> Win {
        guard let url = candidate.url else {
            throw RemoteClient.ConnectionError.handshakeFailed("连接地址无效")
        }
        try Task.checkCancellation()

        let config = RemoteWebSocketSession.makeConfiguration()
        let session = URLSession(configuration: config)
        var request = URLRequest(url: url)
        request.setValue(WireProtocol.subprotocol, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        // Default URLSessionWebSocketTask limit is 1 MiB, which triggers
        // POSIX EMSGSIZE (40) on multi-megabyte media.image / media.file frames.
        task.maximumMessageSize = 16 * 1024 * 1024
        let wsTransport = WebSocketFrameTransport(webSocket: task, urlSession: session)
        let lifecycle = HandshakeSocketLifecycle {
            wsTransport.close()
        }

        let localHint: String? = {
            guard candidate.transport == .local, let host = url.host else { return nil }
            let port = url.port ?? (url.scheme == "wss" ? 443 : 80)
            return "\(host):\(port)"
        }()

        // 单路超时：到点直接关 socket，让挂着的 receive 立刻报错。
        let timeout = candidate.timeout
        let timer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            lifecycle.expire()
        }
        defer { timer.cancel() }

        do {
            let (channel, channelKeys) = try await withTaskCancellationHandler {
                try await Self.performHandshake(
                    transport: wsTransport,
                    startTransport: { task.resume() },
                    devicePrivateKey: devicePrivateKey,
                    hostPublicKey: hostPublicKey,
                    deviceMLDSA65Seed: deviceMLDSA65Seed,
                    hostPQPublicKey: hostPQPublicKey
                )
            } onCancel: {
                lifecycle.close()
            }
            // 握手成功，但期间已被取消 / 超时关掉：不能把关掉的 socket 当赢家。
            guard lifecycle.adopt() else {
                throw lifecycle.didTimeOut ? RemoteClient.ConnectionError.timeout : CancellationError()
            }
            return Win(
                frameTransport: wsTransport,
                irohConnection: nil,
                channelID: channel,
                secureChannel: channelKeys,
                transport: candidate.transport,
                localHint: localHint
            )
        } catch {
            lifecycle.close()
            if lifecycle.didTimeOut { throw RemoteClient.ConnectionError.timeout }
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private static func performHandshake(
        transport: any RemoteFrameTransport,
        startTransport: @Sendable () -> Void,
        devicePrivateKey: Data,
        hostPublicKey: Data,
        deviceMLDSA65Seed: Data? = nil,
        hostPQPublicKey: Data? = nil
    ) async throws -> (channel: Data, keys: SecureChannel) {
        try Task.checkCancellation()
        // 先挂接收再 resume，避免开发机立刻发来的通道分配被丢掉后一直等。
        async let opened = transport.receiveFrame()
        startTransport()
        let openRaw = try await opened
        let (openType, channel, _) = try WireFrame.decode(openRaw)
        guard openType == WireProtocol.frameDeviceOpen else {
            throw RemoteClient.ConnectionError.handshakeFailed(
                "期待通道分配，收到 0x\(String(openType, radix: 16))"
            )
        }

        if #available(iOS 26.0, macOS 26.0, *),
           let pqSeed = deviceMLDSA65Seed,
           let hostPQPK = hostPQPublicKey,
           pqSeed.count == RemotePQCryptoConstants.mldsa65SeedLength,
           hostPQPK.count == RemotePQCryptoConstants.mldsa65PublicKeyLength
        {
            let deviceStaticPub = try RemoteCryptoKeys.publicKey(from: devicePrivateKey)
            let deviceIdentity = try RemoteMLDSA65Identity(seedRepresentation: pqSeed)
            let deviceNonce = RemotePQCrypto.generateNonce()

            // Msg 1: Device -> Host v3 init
            let initPayload = try RemotePQCrypto.encodeV3DeviceInit(
                deviceStaticID: deviceStaticPub,
                deviceNonce: deviceNonce
            )
            let initFrame = try WireFrame.encode(
                type: WireProtocol.frameHello,
                channelID: channel,
                payload: initPayload
            )
            try await transport.sendFrame(initFrame, timeout: PlaneIO.sendTimeout)

            // Msg 2: Host -> Device v3 host hello (X-Wing pk + ML-DSA-65 sig)
            let hostHelloRaw: Data
            do {
                hostHelloRaw = try await transport.receiveFrame()
            } catch {
                if !(error is CancellationError) {
                    throw RemoteClient.ConnectionError.handshakeRejectedByPeer
                }
                throw error
            }
            let (helloType, _, hostHelloPayload) = try WireFrame.decode(hostHelloRaw)
            guard helloType == WireProtocol.frameHello else {
                throw RemoteClient.ConnectionError.handshakeFailed(
                    "期待 v3 握手回应，收到 0x\(String(helloType, radix: 16))"
                )
            }
            let hostHello = try RemotePQCrypto.decodeV3HostHello(hostHelloPayload)

            // Msg 3: Device verifies host, encapsulates X-Wing, signs, sends finish
            let resp = try RemotePQCrypto.deviceRespond(
                deviceIdentity: deviceIdentity,
                hostMLDSA65PublicKey: hostPQPK,
                hostXWingPublicKey: hostHello.hostXWingPublicKey,
                hostSignature: hostHello.hostSignature,
                deviceNonce: deviceNonce
            )
            let finishPayload = try RemotePQCrypto.encodeV3DeviceFinish(
                deviceMLDSA65PublicKey: deviceIdentity.publicKeyBytes,
                xwingCiphertext: resp.xwingCiphertext,
                deviceSignature: resp.deviceSignature
            )
            let finishFrame = try WireFrame.encode(
                type: WireProtocol.frameHello,
                channelID: channel,
                payload: finishPayload
            )
            try await transport.sendFrame(finishFrame, timeout: PlaneIO.sendTimeout)

            // Msg 4: Host -> Device v3 ACK
            let ackRaw: Data
            do {
                ackRaw = try await transport.receiveFrame()
            } catch {
                if !(error is CancellationError) {
                    throw RemoteClient.ConnectionError.handshakeRejectedByPeer
                }
                throw error
            }
            let (ackType, _, ackPayload) = try WireFrame.decode(ackRaw)
            guard ackType == WireProtocol.frameHello, RemotePQCrypto.isV3HostAck(ackPayload) else {
                throw RemoteClient.ConnectionError.handshakeFailed("v3 后量子握手确认失败")
            }
            return (channel, resp.channel)
        }

        let handshake = try DeviceHandshake(staticPrivate: devicePrivateKey)
        let helloOut = try WireFrame.encode(
            type: WireProtocol.frameHello,
            channelID: channel,
            payload: handshake.helloPayload
        )
        try await transport.sendFrame(helloOut, timeout: PlaneIO.sendTimeout)

        let helloRaw: Data
        do {
            helloRaw = try await transport.receiveFrame()
        } catch {
            if !(error is CancellationError) {
                throw RemoteClient.ConnectionError.handshakeRejectedByPeer
            }
            throw error
        }
        let (helloType, _, helloPayload) = try WireFrame.decode(helloRaw)
        guard helloType == WireProtocol.frameHello else {
            throw RemoteClient.ConnectionError.handshakeFailed(
                "期待握手回应，收到 0x\(String(helloType, radix: 16))"
            )
        }
        try RemoteCryptoKeys.validatePublic(helloPayload, label: "开发机临时公钥")
        let channelKeys = try handshake.complete(
            hostStatic: hostPublicKey,
            hostEphemeral: helloPayload
        )
        return (channel, channelKeys)
    }
}
