import Foundation

/// Single-source-of-truth lifecycle and retry driver for every live `*.watch`
/// subscription in the Apple clients (`session.watch`, `sessions.watch`,
/// `layout.watch`, `screen.watch`, `quotas.watch`, `plugin.watch`,
/// `smartlist.watch`).
///
/// Architectural invariant:
/// - **UI error suppression and background self-healing are strictly decoupled.**
///   A cache-backed view may stay silent (no spinner, no error banner) when a
///   watch attempt fails transiently, yet `DurableWatchDriver` ALWAYS retries
///   every `.retryable` failure with bounded backoff until the watch succeeds,
///   is superseded by a newer `run(...)`/`trigger(...)`, explicitly cancelled,
///   or rejected permanently (`unauthorized`, `usage_error`, `not_found`).
/// - Every error is classified via `RemoteRecoveryPolicy.classify(_:)` unless
///   overridden for unit testing.
@MainActor
final class DurableWatchDriver {
    typealias DelayProvider = @MainActor (Int) -> Duration
    typealias ErrorClassifier = @MainActor (any Error) -> RemoteRecoveryPolicy.Disposition

    enum FailureKind: Equatable, Sendable {
        /// Transient error: `willRetry` indicates whether another backoff attempt
        /// has been scheduled (`false` only when `maxRetries` is exhausted).
        case retryable(attempt: Int, willRetry: Bool)
        /// Non-recoverable error (`unauthorized`, `usage_error`, or `not_found`).
        case terminal(RemoteRecoveryPolicy.Disposition)
    }

    private let delayForAttempt: DelayProvider
    private let maxRetries: Int?
    private let classify: ErrorClassifier
    private var revision: UInt64 = 0
    private var retryTask: Task<Void, Never>?
    private var inFlightTask: Task<Void, Never>?

    /// - Parameters:
    ///   - maxRetries: Maximum retry count after the initial attempt; `nil` retries
    ///     indefinitely with capped `RemoteRecoveryPolicy` backoff until succeeded,
    ///     superseded, cancelled, or permanently rejected.
    ///   - delayForAttempt: 0-indexed retry delay schedule (defaults to `RemoteRecoveryPolicy.backoffDuration`).
    ///   - classify: Error disposition classifier (defaults to `RemoteRecoveryPolicy.classify`).
    init(
        maxRetries: Int? = nil,
        delayForAttempt: @escaping DelayProvider = { RemoteRecoveryPolicy.backoffDuration(attempt: $0) },
        classify: @escaping ErrorClassifier = { RemoteRecoveryPolicy.classify($0) }
    ) {
        self.maxRetries = maxRetries
        self.delayForAttempt = delayForAttempt
        self.classify = classify
    }

    /// True while a background backoff retry timer is armed.
    var hasScheduledRetry: Bool { retryTask != nil }

    /// Cancels any in-flight watch attempt and any pending backoff retry.
    func cancel() {
        revision &+= 1
        retryTask?.cancel()
        retryTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil
    }

    /// Runs the initial watch attempt immediately, awaiting its first completion
    /// while scheduling bounded background retries on any `.retryable` failure.
    ///
    /// Starting a newer `run` supersedes and cancels any previous attempt or
    /// pending retry timer. Stale completions or errors never invoke callbacks.
    func run(
        isStillActive: @escaping @MainActor () -> Bool = { true },
        attempt operation: @escaping @MainActor (_ attempt: Int) async throws -> Void,
        onFailure: (@MainActor (_ error: any Error, _ kind: FailureKind) -> Void)? = nil
    ) async {
        revision &+= 1
        let runRevision = revision
        retryTask?.cancel()
        retryTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil

        await executeAttempt(
            attemptIndex: 0,
            runRevision: runRevision,
            isStillActive: isStillActive,
            operation: operation,
            onFailure: onFailure
        )
    }

    /// Fire-and-forget entry point for reconnect handlers or background triggers.
    /// Supersedes any previous in-flight run or scheduled retry.
    func trigger(
        isStillActive: @escaping @MainActor () -> Bool = { true },
        attempt operation: @escaping @MainActor (_ attempt: Int) async throws -> Void,
        onFailure: (@MainActor (_ error: any Error, _ kind: FailureKind) -> Void)? = nil
    ) {
        revision &+= 1
        let runRevision = revision
        retryTask?.cancel()
        retryTask = nil
        inFlightTask?.cancel()
        inFlightTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeAttempt(
                attemptIndex: 0,
                runRevision: runRevision,
                isStillActive: isStillActive,
                operation: operation,
                onFailure: onFailure
            )
            if self.revision == runRevision {
                self.inFlightTask = nil
            }
        }
    }

    private func executeAttempt(
        attemptIndex: Int,
        runRevision: UInt64,
        isStillActive: @escaping @MainActor () -> Bool,
        operation: @escaping @MainActor (_ attempt: Int) async throws -> Void,
        onFailure: (@MainActor (_ error: any Error, _ kind: FailureKind) -> Void)?
    ) async {
        guard !Task.isCancelled, revision == runRevision, isStillActive() else { return }
        do {
            try await operation(attemptIndex)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, revision == runRevision, isStillActive() else { return }
            let disposition = classify(error)
            switch disposition {
            case .retryable:
                let canRetry = maxRetries.map { attemptIndex < $0 } ?? true
                onFailure?(error, .retryable(attempt: attemptIndex, willRetry: canRetry))
                guard canRetry else { return }
                let delay = delayForAttempt(attemptIndex)
                retryTask?.cancel()
                retryTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                    guard let self, !Task.isCancelled, self.revision == runRevision, isStillActive() else {
                        return
                    }
                    self.retryTask = nil
                    await self.executeAttempt(
                        attemptIndex: attemptIndex + 1,
                        runRevision: runRevision,
                        isStillActive: isStillActive,
                        operation: operation,
                        onFailure: onFailure
                    )
                }
            case .notFound, .permanent:
                onFailure?(error, .terminal(disposition))
            }
        }
    }
}
