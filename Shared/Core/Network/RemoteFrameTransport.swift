import Foundation
import IrohLib

// MARK: - Transport Abstraction

/// Minimal frame-oriented transport underneath `PlaneIO` and `HandshakeRace`.
///
/// Implementations own physical framing and cancellation; `PlaneIO` layers
/// `corral/remote/v2` / `v3` E2EE, strict counter ordering, raw-DEFLATE
/// compression, and bounded outbox backpressure uniformly across LAN WebSocket,
/// `corral-relay`, and `iroh` P2P QUIC streams.
nonisolated protocol RemoteFrameTransport: AnyObject, Sendable {
    func sendFrame(_ data: Data, timeout: TimeInterval) async throws
    func receiveFrame() async throws -> Data
    func sendKeepalivePing(channelID: Data) async throws
    func close()
}

// MARK: - WebSocket Transport (LAN + corral-relay)

nonisolated final class WebSocketFrameTransport: RemoteFrameTransport, @unchecked Sendable {
    let webSocket: URLSessionWebSocketTask
    let urlSession: URLSession

    init(webSocket: URLSessionWebSocketTask, urlSession: URLSession) {
        self.webSocket = webSocket
        self.urlSession = urlSession
    }

    func sendFrame(_ data: Data, timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OneShotThrowingContinuation(continuation)
            let watchdog = Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                gate.resume(throwing: RemoteClient.ConnectionError.timeout)
            }
            webSocket.send(.data(data)) { error in
                watchdog.cancel()
                if let error {
                    gate.resume(throwing: error)
                } else {
                    gate.resume()
                }
            }
        }
    }

    /// Completion-handler receive: async `receive()` can tie up cooperative threads
    /// during handshake racing.
    func receiveFrame() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let gate = OneShotThrowingContinuation(continuation)
            webSocket.receive { result in
                switch result {
                case let .success(.data(data)):
                    gate.resume(returning: data)
                case let .success(.string(text)):
                    gate.resume(returning: Data(text.utf8))
                case .success:
                    gate.resume(throwing: RemoteClient.ConnectionError.invalidResponse)
                case let .failure(error):
                    gate.resume(throwing: error)
                }
            }
        }
    }

    func sendKeepalivePing(channelID _: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = OneShotThrowingContinuation(continuation)
            webSocket.sendPing { error in
                if let error {
                    gate.resume(throwing: error)
                } else {
                    gate.resume()
                }
            }
        }
    }

    func close() {
        webSocket.cancel(with: .goingAway, reason: nil)
        urlSession.invalidateAndCancel()
    }
}

// MARK: - Iroh P2P QUIC Transport

nonisolated enum IrohProtocolConstants: Sendable {
    static let alpn = Data("corral/v2".utf8)
    /// 4-byte stream preamble sent immediately after `openBi()` so the host's
    /// `accept_bi()` wakes up (QUIC streams are lazy until the opener writes).
    static let streamPreamble = Data("CRQ2".utf8)
    static let minFrameBytes = 2 + WireProtocol.channelIDLength
    static let maxFrameBytes = 8 * 1024 * 1024
}

/// Process-wide singleton `iroh` endpoint so cold `online()` probing runs once
/// per app session rather than adding ~3–4 s to every reconnect.
actor IrohEndpointManager {
    static let shared = IrohEndpointManager()

    private var endpoint: Endpoint?
    private var bindTask: Task<Endpoint, Error>?
    private var onlineTask: Task<Void, Never>?
    private var registeredRelays: Set<String> = []

    /// Prewarms the shared `iroh` endpoint asynchronously without blocking launch.
    func prewarmIfNeeded() {
        guard endpoint == nil, bindTask == nil else { return }
        Task.detached(priority: .utility) {
            _ = try? await self.ensureEndpoint()
        }
    }

    private static func configuredPreferredRelayURL() -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "CorralP2PRelayURL") as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$("),
              trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") else {
            return nil
        }
        return trimmed
    }

    private func ensureEndpoint() async throws -> Endpoint {
        if let ep = endpoint, !ep.isClosed() {
            return ep
        }
        if let task = bindTask {
            return try await task.value
        }
        let preferredRelay = Self.configuredPreferredRelayURL()
        let task = Task<Endpoint, Error> {
            let options = EndpointOptions(preset: presetN0())
            let ep = try await Endpoint.bind(options: options)
            if let preferredRelay {
                let cfg = RelayConfig(url: preferredRelay, quicPort: nil, authToken: nil)
                try? await ep.insertRelay(config: cfg)
            }
            return ep
        }
        bindTask = task
        do {
            let ep = try await task.value
            endpoint = ep
            if let preferredRelay {
                registeredRelays.insert(preferredRelay)
            }
            bindTask = nil
            onlineTask?.cancel()
            onlineTask = Task.detached(priority: .utility) {
                await ep.online()
            }
            return ep
        } catch {
            bindTask = nil
            throw error
        }
    }

    /// Connects to a Corral host by its `EndpointId` (and optional home relay hint).
    /// Registers custom self-hosted `iroh-relay` URLs dynamically when provided.
    func connect(endpointID: String, relayHint: String?) async throws -> Connection {
        let ep = try await ensureEndpoint()
        let trimmedRelay = relayHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRelay: String? = (trimmedRelay?.isEmpty == false) ? trimmedRelay : nil

        if let relay = normalizedRelay,
           relay.hasPrefix("https://") || relay.hasPrefix("http://"),
           !registeredRelays.contains(relay)
        {
            let cfg = RelayConfig(url: relay, quicPort: nil, authToken: nil)
            try? await ep.insertRelay(config: cfg)
            registeredRelays.insert(relay)
        }

        let peerID = try EndpointId.fromString(s: endpointID)
        let addr = EndpointAddr(id: peerID, relayUrl: normalizedRelay, addresses: [])
        return try await ep.connect(addr: addr, alpn: IrohProtocolConstants.alpn)
    }

    /// Opens a fresh Corral framed bidirectional QUIC stream on an existing `iroh` connection.
    static func openFramedStream(
        on connection: Connection,
        ownsConnection: Bool
    ) async throws -> IrohFrameTransport {
        let bi = try await connection.openBi()
        let send = bi.send()
        let recv = bi.recv()
        try await send.writeAll(buf: IrohProtocolConstants.streamPreamble)
        return IrohFrameTransport(
            connection: connection,
            sendStream: send,
            recvStream: recv,
            ownsConnection: ownsConnection
        )
    }
}

/// Length-prefixed `[u32 BE len][raw corral.v2 frame]` framing over one `iroh`
/// bidirectional QUIC stream.
nonisolated final class IrohFrameTransport: RemoteFrameTransport, @unchecked Sendable {
    let connection: Connection
    private let sendStream: SendStream
    private let recvStream: RecvStream
    private let ownsConnection: Bool
    private let closeLock = NSLock()
    private var closed = false

    init(
        connection: Connection,
        sendStream: SendStream,
        recvStream: RecvStream,
        ownsConnection: Bool
    ) {
        self.connection = connection
        self.sendStream = sendStream
        self.recvStream = recvStream
        self.ownsConnection = ownsConnection
    }

    func sendFrame(_ data: Data, timeout: TimeInterval) async throws {
        guard data.count >= IrohProtocolConstants.minFrameBytes,
              data.count <= IrohProtocolConstants.maxFrameBytes
        else {
            throw RemoteClient.ConnectionError.sendFailed("P2P 帧长度非法")
        }
        var lengthBE = UInt32(data.count).bigEndian
        var framed = Data(capacity: 4 + data.count)
        withUnsafeBytes(of: &lengthBE) { framed.append(contentsOf: $0) }
        framed.append(data)

        let payload = framed
        let owner = self
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await owner.sendStream.writeAll(buf: payload)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                owner.close()
                throw RemoteClient.ConnectionError.timeout
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    func receiveFrame() async throws -> Data {
        let header = try await recvStream.readExact(size: 4)
        guard header.count == 4 else {
            throw RemoteClient.ConnectionError.invalidResponse
        }
        let frameLen = header.withUnsafeBytes { raw -> UInt32 in
            UInt32(bigEndian: raw.loadUnaligned(as: UInt32.self))
        }
        let len = Int(frameLen)
        guard len >= IrohProtocolConstants.minFrameBytes,
              len <= IrohProtocolConstants.maxFrameBytes
        else {
            throw RemoteClient.ConnectionError.invalidResponse
        }
        return try await recvStream.readExact(size: frameLen)
    }

    func sendKeepalivePing(channelID: Data) async throws {
        let ping = try WireFrame.encode(type: WireProtocol.framePing, channelID: channelID)
        try await sendFrame(ping, timeout: PlaneIO.sendTimeout)
    }

    func close() {
        let shouldClose: Bool = closeLock.withLock {
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        let send = sendStream
        let recv = recvStream
        let conn = connection
        let tearDownConn = ownsConnection
        Task.detached(priority: .utility) {
            try? await send.reset(errorCode: 0)
            try? await recv.stop(errorCode: 0)
            if tearDownConn {
                try? conn.close(errorCode: 0, reason: Data())
            }
        }
    }
}
