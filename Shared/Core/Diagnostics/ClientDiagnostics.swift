import Foundation
import os

/// Deliberately closed vocabulary: callers cannot accidentally log a payload or URL.
nonisolated enum ClientDiagnosticEvent: String, Codable, Sendable {
    case created, stateChanged, raceStarted, raceWon, raceFailed, raceCancelled, staleWinner
    case disconnected, socketTeardown, planeFailed, reconnectScheduled
    case dataAttached, dataAttachFailed, dataRetryScheduled, dataRetryExhausted
    case responseReceived, responseRejected, orphanResponse, malformedResponse, slowRequest
    /// Inline image exhausted automatic transient-failure retries while placeholder stayed visible.
    case mediaRetryExhausted
    /// Cold-start/warm-open stage durations (`snapshot`/`connect`/`list`); still
    /// fixed names plus monotonic durations, never content.
    case launchStage
    /// One plane's bounded outgoing queue rejected a frame; the plane resets.
    case planeOverload
    /// A slow event subscriber lost events and receives a coalesced resync marker.
    case eventGap
    /// Correlated control/snapshot metadata only, never terminal bytes or session keys.
    case terminal
}

nonisolated enum ClientDiagnosticFailure: String, Codable, Sendable {
    case receive, ping, idleTimeout
}

nonisolated struct ClientDiagnosticRecord: Codable, Sendable {
    let sequence: Int
    let timestamp: TimeInterval
    let event: ClientDiagnosticEvent
    let plane: String?
    /// Fixed RPC vocabulary only (`session.watch`, `history.page`, …); never
    /// params, payloads or keys. Absent on records written before this field.
    let method: String?
    /// Fixed launch-stage name (`snapshot`/`connect`/`list`); absent otherwise.
    /// Same additive-optional rule as `method`: old reports decode without it.
    let stage: String?
    let durationMs: Double?
    let errorCode: Int?
    /// Fixed RPC error code string from `RemoteCallError` (e.g. `unavailable`, `not_found`).
    let remoteErrorCode: String?
    let reason: ClientDiagnosticFailure?
    let terminal: TerminalDiagnosticContext?
}

nonisolated struct ClientDiagnosticState: Codable, Sendable {
    let connection: String
    let transport: String?
    let dataAttached: Bool
    let pendingRequests: Int
    let subscriptions: Int
    let reconnectAttempt: Int
    let dataRebindAttempt: Int
    let lastReceiveAge: Double?
}

nonisolated struct ClientDiagnosticReport: Codable, Sendable {
    let schemaVersion: Int
    let clientRun: String
    let platform: String
    let processID: Int32
    let version: String
    let build: String
    let updatedAt: TimeInterval
    let state: ClientDiagnosticState
    let totalEvents: Int
    let counters: [String: Int]
    let completedWaits: Int
    let maxWaitMs: Double
    let slowWaits: Int
    let events: [ClientDiagnosticRecord]
}

/// Main-actor bookkeeping only; encoding, atomic writes and retention run on a serial queue.
nonisolated enum LaunchClock {
    /// Process-start anchor, set once from the app entry point. Reads without
    /// a mark return nil so tests and non-app hosts fall back to local origins.
    nonisolated(unsafe) private static var _t0: ContinuousClock.Instant?
    private static let lock = NSLock()

    static func markLaunch() {
        lock.lock()
        defer { lock.unlock() }
        if _t0 == nil { _t0 = .now }
    }

    static func millisSinceLaunch() -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let t0 = _t0 else { return nil }
        return t0.duration(to: .now).milliseconds
    }
}

@MainActor final class ClientDiagnostics {
    let clientRun = UUID().uuidString
    private(set) var events: [ClientDiagnosticRecord] = []
    private(set) var counters: [String: Int] = [:]
    private var sequence = 0
    private var pendingStarts: [Int: ContinuousClock.Instant] = [:]
    /// Fixed RPC names captured at registration; read when a wait completes.
    private var pendingMethods: [Int: String] = [:]
    private var completedWaits = 0
    private var maxWaitMs = 0.0
    private var slowWaits = 0
    private var lastWrite = ContinuousClock.now
    nonisolated private final class WriterState: @unchecked Sendable {
        let encoder = JSONEncoder()
        var didEnsureAndPrune = false
    }

    private let directory: URL?
    private let writer = DispatchQueue(label: "com.caozc.corral.diagnostics", qos: .utility)
    private let writerState = WriterState()
    private let logger = Logger(subsystem: "com.caozc.corral", category: "client")
    private let clock = ContinuousClock()

    init(directory: URL? = nil) {
        // XCTest/SPM never writes to real user storage. Explicit temp destinations are testable.
        self.directory = directory ?? (Bundle.main.bundleIdentifier == "com.caozc.corral"
            && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
            ? AppStorageLocation.appDirectory.appendingPathComponent("diagnostics", isDirectory: true) : nil)
    }

    func record(_ event: ClientDiagnosticEvent, plane: String? = nil, method: String? = nil, stage: String? = nil,
                durationMs: Double? = nil, errorCode: Int? = nil, remoteErrorCode: String? = nil,
                reason: ClientDiagnosticFailure? = nil, terminal: TerminalDiagnosticContext? = nil) {
        sequence += 1
        counters[event.rawValue, default: 0] += 1
        // Successful responses are counters, not an unbounded per-frame trace.
        if event != .responseReceived {
            events.append(ClientDiagnosticRecord(sequence: sequence, timestamp: Date().timeIntervalSince1970,
                event: event, plane: plane, method: method, stage: stage, durationMs: durationMs,
                errorCode: errorCode, remoteErrorCode: remoteErrorCode, reason: reason, terminal: terminal))
            if events.count > 128 { events.removeFirst(events.count - 128) }
            let label = event.rawValue
            let code = errorCode ?? 0
            let duration = durationMs ?? 0
            if event == .planeFailed || event == .raceFailed || event == .dataAttachFailed {
                logger.error("run=\(self.clientRun, privacy: .public) event=\(label, privacy: .public) code=\(code) ms=\(duration)")
            } else {
                logger.info("run=\(self.clientRun, privacy: .public) event=\(label, privacy: .public) ms=\(duration)")
            }
        }
    }

    func trackPending(_ methods: [Int: String], slowAfterMs: Double = 1_000) {
        let now = ContinuousClock.now
        for (id, method) in methods {
            if pendingStarts[id] == nil { pendingStarts[id] = now }
            pendingMethods[id] = method
        }
        for id in Array(pendingStarts.keys) where methods[id] == nil {
            guard let start = pendingStarts.removeValue(forKey: id) else { continue }
            let method = pendingMethods.removeValue(forKey: id)
            let ms = start.duration(to: now).milliseconds
            completedWaits += 1
            maxWaitMs = max(maxWaitMs, ms)
            if ms >= slowAfterMs {
                slowWaits += 1
                record(.slowRequest, method: method, durationMs: ms)
            }
        }
    }

    private static var platform: String {
        #if os(macOS)
        "macOS"
        #else
        "iOS"
        #endif
    }

    func report(state: ClientDiagnosticState) -> ClientDiagnosticReport {
        ClientDiagnosticReport(schemaVersion: 1, clientRun: clientRun,
            platform: Self.platform,
            processID: ProcessInfo.processInfo.processIdentifier,
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development",
            updatedAt: Date().timeIntervalSince1970, state: state, totalEvents: sequence,
            counters: counters, completedWaits: completedWaits, maxWaitMs: maxWaitMs, slowWaits: slowWaits, events: events)
    }

    func persist(state: ClientDiagnosticState, force: Bool = false) {
        guard let directory else { return }
        let now = clock.now
        guard force || lastWrite.duration(to: now) >= .seconds(1) else { return }
        lastWrite = now
        let snapshot = report(state: state)
        let writerState = self.writerState
        writer.async {
            do {
                let fm = FileManager.default
                let needsPrune = !writerState.didEnsureAndPrune
                if needsPrune {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
                }
                let destination = directory.appendingPathComponent("client-\(snapshot.processID)-\(snapshot.clientRun).json")
                try writerState.encoder.encode(snapshot).write(to: destination, options: .atomic)
                if needsPrune {
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                    let reports = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
                        .filter { $0.lastPathComponent.hasPrefix("client-") && $0.pathExtension == "json" }
                        .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                            > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                    for old in reports.dropFirst(16) { try? fm.removeItem(at: old) }
                    writerState.didEnsureAndPrune = true
                }
            } catch {
                // Telemetry must never change user operations or retry behavior.
                Logger(subsystem: "com.caozc.corral", category: "client").error("Diagnostic persistence failed")
            }
        }
    }
}

@MainActor extension RemoteClient {
    var diagnosticState: ClientDiagnosticState {
        ClientDiagnosticState(connection: state == .ready && !controlConfirmed ? "handshaking" : String(describing: state),
            transport: activeTransport.map { String(describing: $0) }, dataAttached: hasDataPlane && dataPlaneConfirmed,
            pendingRequests: pendingRequests.count,
            subscriptions: wildcardSubscribers.count + channelSubscribers.values.reduce(0) { $0 + $1.count },
            reconnectAttempt: reconnectAttempt, dataRebindAttempt: dataPlaneRebindAttempt,
            lastReceiveAge: lastReceiveAge)
    }

    func traceTerminal(_ context: TerminalDiagnosticContext, durationMs: Double?, error: (any Error)?,
                       stage: String? = nil) {
        diagnostics.record(.terminal, stage: stage, durationMs: durationMs,
                           errorCode: error.map { ($0 as NSError).code },
                           remoteErrorCode: (error as? RemoteCallError)?.code,
                           terminal: context)
        diagnostics.persist(state: diagnosticState)
    }

    func persistDiagnostics() {
        diagnostics.persist(state: diagnosticState)
    }

    func diagnose(_ event: ClientDiagnosticEvent, isControl: Bool? = nil,
                  method: String? = nil,
                  durationMs: Double? = nil, error: (any Error)? = nil,
                  remoteErrorCode: String? = nil, reason: ClientDiagnosticFailure? = nil,
                  stage: String? = nil) {
        diagnostics.record(event, plane: isControl.map { $0 ? "control" : "data" },
                           method: method, stage: stage,
                           durationMs: durationMs, errorCode: error.map { ($0 as NSError).code },
                           remoteErrorCode: remoteErrorCode ?? (error as? RemoteCallError)?.code, reason: reason)
        diagnostics.persist(state: diagnosticState, force: event == .created || event == .disconnected)
    }

    /// Collects a sanitized diagnostic bundle combining local client state/events
    /// with a read-only `host.diagnose` snapshot from the connected host.
    func collectDiagnosticsJSON() async -> String {
        let clientReport = diagnostics.report(state: diagnosticState)
        let clientObject: Any
        if let data = try? JSONEncoder().encode(clientReport),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            clientObject = obj
        } else {
            clientObject = [:]
        }
        let hostObject: Any
        if state == .ready {
            do {
                let raw = try await callRaw(WireProtocol.mHostDiagnose, params: [:], timeout: 3)
                if let ok = raw["ok"] as? Bool, ok, let payload = raw["d"] {
                    hostObject = payload
                } else if let err = RemoteCallError(from: raw) {
                    hostObject = ["available": false, "error_code": err.code, "message": err.message]
                } else {
                    hostObject = ["available": false, "error_code": "invalid_response"]
                }
            } catch let err as RemoteCallError {
                hostObject = ["available": false, "error_code": err.code, "message": err.message]
            } catch {
                hostObject = ["available": false, "error_code": String(describing: error)]
            }
        } else {
            hostObject = ["available": false, "error_code": "not_connected"]
        }
        let bundle: [String: Any] = [
            "schema_version": 1,
            "collected_at": Date().timeIntervalSince1970,
            "client": clientObject,
            "host": hostObject,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: bundle, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "{}"
    }
}

nonisolated extension Duration {
    var milliseconds: Double {
        let parts = components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
