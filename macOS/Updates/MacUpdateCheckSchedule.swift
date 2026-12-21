import Foundation

/// A single clock for startup, timer, foreground and wake checks in this process.
struct MacUpdateCheckSchedule {
    static let interval: TimeInterval = 30 * 60

    private let launchedAt: Date
    private var startupPending = true
    private var lastRequest: Date?

    init(launchedAt: Date) {
        self.launchedAt = launchedAt
    }

    /// Advances the schedule before issuing the check so simultaneous lifecycle
    /// events cannot start duplicate Sparkle sessions.
    mutating func takeCheck(
        now: Date,
        lastSparkleCheck: Date?,
        enabled: Bool,
        canCheck: Bool
    ) -> Bool {
        guard enabled else { return false }
        let recent = lastSparkleCheck.flatMap { $0 <= now ? $0 : nil }
        if let recent, recent >= launchedAt { startupPending = false }
        guard canCheck else { return false }

        if !startupPending && wait(now: now, recent: recent) > 0 { return false }
        startupPending = false
        lastRequest = now
        return true
    }

    func delayAfterProbe(now: Date, lastSparkleCheck: Date?) -> TimeInterval {
        let recent = lastSparkleCheck.flatMap { $0 <= now ? $0 : nil }
        // If Sparkle is busy or checks are disabled when due, observe again
        // without making network requests until the explicit gate allows one.
        let remaining = wait(now: now, recent: recent)
        return startupPending || remaining <= 0 ? 60 : max(1, remaining)
    }

    private func wait(now: Date, recent: Date?) -> TimeInterval {
        let requested = lastRequest.flatMap { $0 <= now ? $0 : nil }
        let anchor = [recent, requested].compactMap { $0 }.max()
        return anchor.map { Self.interval - now.timeIntervalSince($0) } ?? 0
    }
}
