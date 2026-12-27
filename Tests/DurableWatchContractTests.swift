import Foundation
import Network
import XCTest
@testable import Corral

@MainActor
final class DurableWatchContractTests: XCTestCase {
    func testDriverRetriesRetryableFailuresSilentlyUntilSuccess() async throws {
        var attempts = 0
        var failureKinds: [DurableWatchDriver.FailureKind] = []
        let driver = DurableWatchDriver(delayForAttempt: { _ in .milliseconds(15) })

        await driver.run(
            attempt: { attempt in
                attempts += 1
                if attempt < 2 {
                    throw RemoteCallError(code: WireProtocol.eRateLimited, message: "History is busy; please retry shortly.", hint: "")
                }
            },
            onFailure: { _, kind in
                failureKinds.append(kind)
            }
        )

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while attempts < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(failureKinds, [
            .retryable(attempt: 0, willRetry: true),
            .retryable(attempt: 1, willRetry: true),
        ])
        XCTAssertFalse(driver.hasScheduledRetry)
    }

    func testDriverStopsImmediatelyOnPermanentOrNotFoundFailure() async throws {
        for code in ["unauthorized", "usage_error", "not_found"] {
            var attempts = 0
            var failureKinds: [DurableWatchDriver.FailureKind] = []
            let driver = DurableWatchDriver(delayForAttempt: { _ in .milliseconds(10) })

            await driver.run(
                attempt: { _ in
                    attempts += 1
                    throw RemoteCallError(code: code, message: "terminal", hint: "")
                },
                onFailure: { _, kind in
                    failureKinds.append(kind)
                }
            )

            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(attempts, 1, "Terminal code \(code) must never retry")
            XCTAssertFalse(driver.hasScheduledRetry)
            XCTAssertEqual(failureKinds.count, 1)
            if case .terminal = failureKinds[0] {
                // expected
            } else {
                XCTFail("Expected terminal failure for \(code), got \(failureKinds[0])")
            }
        }
    }

    func testDriverCancelsPendingRetryOnCancelAndSupersedingRun() async throws {
        var attempts = 0
        let driver = DurableWatchDriver(delayForAttempt: { _ in .milliseconds(80) })

        await driver.run(attempt: { _ in
            attempts += 1
            throw RemoteCallError(code: WireProtocol.eRateLimited, message: "busy", hint: "")
        })
        XCTAssertTrue(driver.hasScheduledRetry)
        driver.cancel()
        XCTAssertFalse(driver.hasScheduledRetry)

        try await Task.sleep(for: .milliseconds(130))
        XCTAssertEqual(attempts, 1, "Cancelled driver must not fire pending retry")

        var secondRunAttempts = 0
        await driver.run(attempt: { _ in
            attempts += 1
            throw RemoteCallError(code: WireProtocol.eRateLimited, message: "busy", hint: "")
        })
        XCTAssertTrue(driver.hasScheduledRetry)
        await driver.run(attempt: { _ in
            secondRunAttempts += 1
        })
        XCTAssertFalse(driver.hasScheduledRetry)
        try await Task.sleep(for: .milliseconds(130))
        XCTAssertEqual(attempts, 2, "Superseding run must cancel the older retry timer")
        XCTAssertEqual(secondRunAttempts, 1)
    }

    /// End-to-end regression for the 2026-12-27 incident:
    /// A cached conversation (`visibleMessages` non-empty) whose `session.watch`
    /// is rejected with `rate_limited` MUST keep its cached messages visible
    /// without flashing an error, retry `session.watch` in the background, and
    /// deliver every missed intermediate assistant reply once admitted.
    func testCachedConversationRetriesRateLimitedSessionWatchAndRecoversMissedReply() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-durable-watch-\(UUID().uuidString)", isDirectory: true)
        ConversationTailCache.directoryOverride = directory
        PendingCommandStore.directoryOverride = directory
        defer {
            ConversationTailCache.directoryOverride = nil
            PendingCommandStore.directoryOverride = nil
            try? FileManager.default.removeItem(at: directory)
        }

        let server = try DurableWatchFixtureHost(failFirstSessionWatches: 2)
        let host = try await server.start()
        defer { server.stop() }

        let sessionKey = "antigravity:cached-watch-fixture"
        // Seed disk tail cache so `visibleMessages` is non-empty on cold open.
        ConversationTailCache.save(ConversationTailSnapshot(
            hostID: host.hostID,
            sessionKey: sessionKey,
            messages: [
                RichMessage(seq: 32, role: "assistant", text: "previous reply", timestamp: 100),
                RichMessage(seq: 33, role: "user", text: "generate three options", timestamp: 110),
            ],
            oldestSequence: 32,
            newestSequence: 33,
            hasMoreHistory: false,
            generation: 1,
            savedAt: Date()
        ))

        let client = RemoteClient(devicePrivateKey: RemoteCryptoKeys.generatePrivateKey())
        defer { client.disconnect() }
        try await client.connect(host: host)
        _ = try await client.hello(name: "durable-watch-test")

        let store = ConversationStore(sessionKey: sessionKey, client: client, live: true, hostID: host.hostID)
        store.watchDriver = DurableWatchDriver(delayForAttempt: { _ in .milliseconds(25) })
        XCTAssertEqual(store.visibleMessages.map(\.seq), [32, 33], "Cached tail must hydrate immediately")

        await store.start()
        // Attempt 0 failed with rate_limited: cached UI stays clean while background retry is armed.
        XCTAssertNil(store.loadError, "Transient watch failure on a cached session must not show an error banner")
        XCTAssertFalse(store.isLoading, "Cached messages stay visible without a loading spinner")
        XCTAssertTrue(store.watchDriver.hasScheduledRetry, "Retryable session.watch failure must arm background retry even when cache is non-empty")

        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !store.messages.contains(where: { $0.seq == 35 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }

        XCTAssertEqual(store.messages.map(\.seq), [32, 33, 35, 37])
        XCTAssertTrue(store.messages.contains { $0.seq == 35 && $0.text == "intermediate assistant reply" })
        let attempts = await server.sessionWatchAttempts()
        XCTAssertGreaterThanOrEqual(attempts, 3, "Expected 2 rate-limited rejections followed by a successful retry")
        XCTAssertNil(store.loadError)
        await store.stop()
    }

    /// Reconnect `screen.watch` failing with `rate_limited` while an older frame is
    /// already on screen (`hasFrame == true`) must retry and deliver the fresh frame.
    func testHydratedTerminalStoreRetriesRateLimitedScreenWatchAfterReconnect() async throws {
        let server = try DurableWatchFixtureHost(failFirstSessionWatches: 0, failFirstScreenWatches: 0)
        let host = try await server.start()
        defer { server.stop() }

        let client = RemoteClient(devicePrivateKey: RemoteCryptoKeys.generatePrivateKey())
        defer { client.disconnect() }
        try await client.connect(host: host)
        _ = try await client.hello(name: "terminal-watch-test")

        let store = TerminalStore(sessionKey: "codex:screen-fixture", client: client)
        store.watchDriver = DurableWatchDriver(delayForAttempt: { _ in .milliseconds(25) })
        await store.start()
        XCTAssertTrue(store.hasFrame)
        XCTAssertEqual(store.status, "frame-1")

        // Simulate reconnect where the first screen.watch is transiently rate-limited.
        await server.setNextScreenWatchFailures(1, nextStatus: "frame-2")
        client.notifyReadyHandlers()

        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while store.status != "frame-2", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }

        XCTAssertEqual(store.status, "frame-2", "Hydrated TerminalStore must retry failed screen.watch on reconnect")
        XCTAssertNil(store.loadError)
        await store.stop()
    }
}

/// Real encrypted WebSocket fixture capable of injecting transient `rate_limited`
/// responses on `session.watch` and `screen.watch`.
nonisolated private final class DurableWatchFixtureHost: @unchecked Sendable {
    private let queue = DispatchQueue(label: "corral.durable.watch.fixture")
    private let listener: NWListener
    private let key = RemoteCryptoKeys.generatePrivateKey()
    private var remainingSessionWatchFailures: Int
    private var remainingScreenWatchFailures: Int
    private var screenStatus = "frame-1"
    private var sessionWatchCount = 0
    private var connections: [NWConnection] = []

    init(failFirstSessionWatches: Int, failFirstScreenWatches: Int = 0) throws {
        self.remainingSessionWatchFailures = failFirstSessionWatches
        self.remainingScreenWatchFailures = failFirstScreenWatches
        let parameters = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async throws -> HostInfo {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = OneShotThrowingContinuation(continuation)
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: gate.resume(returning: listener.port?.rawValue ?? 0)
                case let .failed(error): gate.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [self] connection in
                connections.append(connection)
                connection.start(queue: queue)
                let channel = Data(repeating: 7, count: 16)
                send(try! WireFrame.encode(type: WireProtocol.frameDeviceOpen, channelID: channel), on: connection)
                receive(on: connection, channel: channel, secure: nil)
            }
            listener.start(queue: queue)
        }
        let publicKey = try RemoteCryptoKeys.publicKey(from: key)
        return HostInfo(
            hostID: "durable-watch-host",
            name: "durable-watch-host",
            publicKeyHex: publicKey.map { String(format: "%02x", $0) }.joined(),
            localHints: ["127.0.0.1:\(port)"]
        )
    }

    func sessionWatchAttempts() async -> Int {
        await withCheckedContinuation { c in queue.async { c.resume(returning: self.sessionWatchCount) } }
    }

    func setNextScreenWatchFailures(_ count: Int, nextStatus: String) async {
        await withCheckedContinuation { c in
            queue.async {
                self.remainingScreenWatchFailures = count
                self.screenStatus = nextStatus
                c.resume()
            }
        }
    }

    func stop() {
        queue.async {
            self.connections.forEach { $0.cancel() }
            self.listener.cancel()
        }
    }

    private func send(_ data: Data, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func receive(on connection: NWConnection, channel: Data, secure: SecureChannel?) {
        connection.receiveMessage { [self] data, _, _, error in
            guard let data, error == nil else { return }
            do {
                let frame = try WireFrame.decode(data)
                var nextSecure = secure
                if frame.type == WireProtocol.frameHello {
                    let eph = RemoteCryptoKeys.generatePrivateKey()
                    let ep = try RemoteCryptoKeys.publicKey(from: eph)
                    let ds = Data(frame.payload.prefix(32)), de = Data(frame.payload.suffix(32))
                    let ikm = try RemoteCryptoKeys.diffieHellman(privateKey: eph, peerPublic: de)
                        + RemoteCryptoKeys.diffieHellman(privateKey: key, peerPublic: ds)
                        + RemoteCryptoKeys.diffieHellman(privateKey: key, peerPublic: de)
                        + RemoteCryptoKeys.diffieHellman(privateKey: eph, peerPublic: ds)
                    let salt = de + ep
                    nextSecure = SecureChannel(
                        sendKey: RemoteHKDF.derive(ikm: ikm, salt: salt, info: RemoteCryptoConstants.infoH2D),
                        recvKey: RemoteHKDF.derive(ikm: ikm, salt: salt, info: RemoteCryptoConstants.infoD2H),
                        peerStaticPublic: ds
                    )
                    send(try WireFrame.encode(type: WireProtocol.frameHello, channelID: channel, payload: ep), on: connection)
                } else if frame.type == WireProtocol.frameData, let secure {
                    let message = try WireMessage.unpack(secure.decrypt(frame.payload))
                    let method = message["m"] as? String
                    let reqID = message["id"] ?? 0
                    let reply: [String: Any]
                    if method == WireProtocol.mHello {
                        reply = ["t": "res", "id": reqID, "ok": true, "d": ["paired": true, "host_id": "durable-watch-host", "access": "rw"]]
                    } else if method == WireProtocol.mSessionWatch {
                        sessionWatchCount += 1
                        if remainingSessionWatchFailures > 0 {
                            remainingSessionWatchFailures -= 1
                            reply = [
                                "t": "res", "id": reqID, "ok": false,
                                "e": ["code": WireProtocol.eRateLimited, "message": "History is busy; please retry shortly."],
                            ]
                        } else {
                            let messages: [[String: Any]] = [
                                ["seq": 32, "role": "assistant", "text": "previous reply", "ts": 100],
                                ["seq": 33, "role": "user", "text": "generate three options", "ts": 110],
                                ["seq": 35, "role": "assistant", "text": "intermediate assistant reply", "ts": 120],
                                ["seq": 37, "role": "user", "text": "follow up", "ts": 130],
                            ]
                            reply = [
                                "t": "res", "id": reqID, "ok": true,
                                "d": [
                                    "messages": messages,
                                    "generation": 1,
                                    "oldest_seq": 32,
                                    "newest_seq": 37,
                                    "has_more": false,
                                    "resume": "tail",
                                    "attention": "working",
                                    "live": true,
                                ],
                            ]
                        }
                    } else if method == WireProtocol.mScreenWatch {
                        if remainingScreenWatchFailures > 0 {
                            remainingScreenWatchFailures -= 1
                            reply = [
                                "t": "res", "id": reqID, "ok": false,
                                "e": ["code": WireProtocol.eRateLimited, "message": "Busy"],
                            ]
                        } else {
                            reply = [
                                "t": "res", "id": reqID, "ok": true,
                                "d": [
                                    "frame": [
                                        "cols": 80,
                                        "rows": 24,
                                        "full": true,
                                        "lines": [],
                                        "cursor_x": 0,
                                        "cursor_y": 0,
                                        "cursor_visible": true,
                                        "status": screenStatus,
                                    ],
                                ],
                            ]
                        }
                    } else if method == WireProtocol.mSessionPrompts {
                        reply = ["t": "res", "id": reqID, "ok": true, "d": ["prompts": []]]
                    } else if method == WireProtocol.mSessionUserPrompts {
                        reply = ["t": "res", "id": reqID, "ok": true, "d": ["prompts": [], "generation": 1]]
                    } else {
                        reply = ["t": "res", "id": reqID, "ok": true, "d": [:]]
                    }
                    send(try WireFrame.encode(type: WireProtocol.frameData, channelID: channel,
                                              payload: secure.encrypt(WireMessage.pack(reply))), on: connection)
                }
                receive(on: connection, channel: channel, secure: nextSecure)
            } catch {
                connection.cancel()
            }
        }
    }
}
