import Foundation

/// Pure recovery policy for a Mac client reconnecting to its own local host daemon.
///
/// Decoupled from AppKit/Process so `swift test` covers every healthz and daemon
/// state transition deterministically.
public nonisolated enum LocalHostRecoveryPolicy {
    public struct GatewayHealth: Sendable, Equatable {
        public let ok: Bool
        public let workerReady: Bool
        public let version: String?
        public let localPort: Int?

        public init(ok: Bool, workerReady: Bool, version: String? = nil, localPort: Int? = nil) {
            self.ok = ok
            self.workerReady = workerReady
            self.version = version
            self.localPort = localPort
        }
    }

    public enum RecoveryAction: Sendable, Equatable {
        case none
        case reconnectOnly
        case waitForWorkerAndReconnect
        case startDaemon
        case forceRestartWedgedDaemon
    }

    public static let defaultLocalPort = 8737
    public static let reconnectGraceSeconds: TimeInterval = 6
    public static let restartCooldownSeconds: TimeInterval = 30

    public static func parseHealthz(_ data: Data) -> GatewayHealth? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = obj["ok"] as? Bool else {
            return nil
        }
        let workerReady = (obj["worker_ready"] as? Bool) ?? true
        let version = obj["version"] as? String
        let localPort = obj["local_port"] as? Int
        return GatewayHealth(ok: ok, workerReady: workerReady, version: version, localPort: localPort)
    }

    public static func extractPort(from hints: [String], defaultPort: Int = defaultLocalPort) -> Int {
        for raw in hints {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let urlString = trimmed.contains("://") ? trimmed : "ws://\(trimmed)"
            if let port = URL(string: urlString)?.port, port > 0 {
                return port
            }
        }
        return defaultPort
    }

    /// Decide how the Mac client should recover when stuck reconnecting to its own local host.
    public static func decide(
        healthz: GatewayHealth?,
        daemonRunning: Bool?,
        daemonWanted: Bool?,
        canAttemptRestart: Bool
    ) -> RecoveryAction {
        if let healthz, healthz.ok {
            return healthz.workerReady ? .reconnectOnly : .waitForWorkerAndReconnect
        }
        guard canAttemptRestart else { return .none }
        if daemonRunning == false {
            // Respect explicit `corral remote off` (wanted == false) only if clearly false;
            // if wanted is true or unknown (e.g. legacy/corrupt), revive the local daemon.
            return daemonWanted == false ? .none : .startDaemon
        }
        if daemonRunning == true {
            // Process exists by PID, yet local /healthz is unreachable -> wedged/hung daemon.
            return .forceRestartWedgedDaemon
        }
        return .none
    }
}
