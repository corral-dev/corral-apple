import Foundation

/// Identifies a single image reference inside a confirmed message.
nonisolated struct ChatImageRefKey: Hashable, Sendable {
    let seq: Int
    let ref: String
}

/// Lifecycle phase for a single `(seq, ref)` image citation inside `ChatImageLoader`.
nonisolated enum ChatImageLoadPhase: Equatable, Sendable {
    case idle
    case loading
    case ready(highestTier: ChatImageTier)
    /// Transient transport/host/cancellation error; eligible for bounded auto-retry.
    case transientFailed(attempts: Int, nextRetryAt: Date)
    /// Host confirmed `not_found` or returned invalid image bytes; do not auto-retry
    /// until client reconnects or host/session changes.
    case definitiveMissing
}

/// Action returned by `ChatImageStateMachine` when a placeholder is rendered or
/// a caller asks whether a load should be scheduled.
nonisolated enum ChatImageScheduleDecision: Equatable, Sendable {
    case loadNow
    case retryAfter(TimeInterval)
    case skip
}

/// Pure, deterministic state machine governing inline and full-tier image fetches.
///
/// Lives in `Shared/Core` so `swift test` and both Apple targets share one
/// authoritative retry/invalidation contract without AppKit/UIKit dependencies.
nonisolated struct ChatImageStateMachine: Sendable {
    /// Exponential backoff steps for transient fetch failures (max 3 auto-retries).
    static let defaultRetryDelays: [TimeInterval] = [0.5, 2.0, 5.0]

    let retryDelays: [TimeInterval]
    private var phases: [ChatImageRefKey: ChatImageLoadPhase] = [:]

    init(retryDelays: [TimeInterval] = Self.defaultRetryDelays) {
        self.retryDelays = retryDelays
    }

    var maxAutoRetries: Int { retryDelays.count }

    func phase(for key: ChatImageRefKey) -> ChatImageLoadPhase {
        phases[key] ?? .idle
    }

    func isDefinitiveMissing(_ key: ChatImageRefKey) -> Bool {
        phases[key] == .definitiveMissing
    }

    func isTransientRetryExhausted(_ key: ChatImageRefKey) -> Bool {
        guard case let .transientFailed(attempts, _) = phases[key] else { return false }
        return attempts >= maxAutoRetries
    }

    /// True while the inline attachment should reserve a neutral placeholder block.
    /// Never hides an existing cached bitmap even if a higher-tier upgrade failed.
    func shouldShowPlaceholder(for key: ChatImageRefKey, hasCachedImage: Bool) -> Bool {
        guard !hasCachedImage else { return false }
        return phases[key] != .definitiveMissing
    }

    /// Decides whether rendering a placeholder for `key` should trigger an immediate
    /// fetch, wait for a scheduled retry, or skip (already ready/in-flight/missing/exhausted).
    func scheduleDecision(
        for key: ChatImageRefKey,
        hasCachedImage: Bool,
        now: Date = Date()
    ) -> ChatImageScheduleDecision {
        guard key.seq > 0, !hasCachedImage else { return .skip }
        switch phase(for: key) {
        case .idle:
            return .loadNow
        case .loading, .ready, .definitiveMissing:
            return .skip
        case let .transientFailed(attempts, nextRetryAt):
            guard attempts < maxAutoRetries else { return .skip }
            let remaining = nextRetryAt.timeIntervalSince(now)
            return remaining <= 0 ? .loadNow : .retryAfter(remaining)
        }
    }

    mutating func markLoading(_ key: ChatImageRefKey) {
        // Never downgrade a `.ready` ref while upgrading to a higher tier.
        if case .ready = phases[key] { return }
        phases[key] = .loading
    }

    /// Records a successful load from ANY fetch path (inline preview OR lightbox/raw full fetch).
    /// Returns `true` when the phase changed or tier upgraded (caller should bump revision).
    @discardableResult
    mutating func recordSuccess(_ key: ChatImageRefKey, tier: ChatImageTier) -> Bool {
        switch phases[key] {
        case let .ready(existing) where existing >= tier:
            return false
        default:
            phases[key] = .ready(highestTier: tier)
            return true
        }
    }

    /// Records a failed load attempt.
    /// - Returns: backoff delay in seconds when an automatic retry should be scheduled,
    ///   or `nil` when definitive missing, lower-tier cached, or auto-retries are exhausted.
    @discardableResult
    mutating func recordFailure(
        _ key: ChatImageRefKey,
        isDefinitiveMissing: Bool,
        hasLowerTierCache: Bool,
        now: Date = Date()
    ) -> TimeInterval? {
        if hasLowerTierCache {
            // Preserve valid lower-tier image; never poison or hide it.
            if case .ready = phases[key] { return nil }
            phases[key] = .ready(highestTier: .low)
            return nil
        }
        if isDefinitiveMissing {
            phases[key] = .definitiveMissing
            return nil
        }
        let priorAttempts: Int
        switch phases[key] {
        case let .transientFailed(attempts, _):
            priorAttempts = attempts
        case .ready:
            return nil
        default:
            priorAttempts = 0
        }
        let nextAttempts = priorAttempts + 1
        if nextAttempts <= maxAutoRetries {
            let delay = retryDelays[nextAttempts - 1]
            phases[key] = .transientFailed(
                attempts: nextAttempts,
                nextRetryAt: now.addingTimeInterval(delay)
            )
            return delay
        }
        // Exhausted auto-retries; keep placeholder retryable on explicit revisit/reconnect.
        phases[key] = .transientFailed(attempts: nextAttempts, nextRetryAt: .distantFuture)
        return nil
    }

    /// Resets transient failure entries back to `.idle` (e.g., on pane revisit or app foreground)
    /// and returns the keys eligible to retry immediately.
    @discardableResult
    mutating func resetTransientFailures() -> [ChatImageRefKey] {
        var reset: [ChatImageRefKey] = []
        for (key, value) in phases {
            if case .transientFailed = value {
                phases[key] = .idle
                reset.append(key)
            }
        }
        return reset.sorted { ($0.seq, $0.ref) < ($1.seq, $1.ref) }
    }

    /// Clears all negative states (transient + definitive missing) on client/host/connection change.
    mutating func resetAllNegativeState() {
        phases = phases.filter { _, value in
            if case .ready = value { return true }
            return false
        }
    }
}
