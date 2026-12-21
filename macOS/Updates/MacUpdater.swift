#if CORRAL_DIRECT_DOWNLOAD
import AppKit
import Foundation
import MacKitUpdater
import Observation
import OSLog
import Sparkle

/// Direct-download builds only. Uses `MacKitUpdater` for proactive async checks
/// and a card inside the active Corral main window, handing off to
/// Sparkle's standard UI when the user chooses to update.
/// Deferred past launch so updater initialization never runs on the cold-start critical path.
@MainActor
@Observable
final class MacUpdater {
    static let shared = MacUpdater()

    @ObservationIgnored private let delegateBridge = MacUpdaterDelegateBridge()
    let inWindowPrompt = MacInWindowUpdateReminder()
    private var checker: SparkleUpdateChecker?
    @ObservationIgnored private var deferredStartTask: Task<Void, Never>?
    @ObservationIgnored private var schedule = MacUpdateCheckSchedule(launchedAt: Date())
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    var canCheckForUpdates: Bool { inWindowPrompt.awaitingAttention || (checker?.canCheckForUpdates ?? true) }
    var automaticallyChecksForUpdates: Bool { checker?.automaticallyChecksForUpdates ?? true }
    var automaticallyDownloadsUpdates: Bool { checker?.automaticallyDownloadsUpdates ?? false }
    var allowsAutomaticUpdates: Bool { checker?.allowsAutomaticUpdates ?? true }
    var availableVersion: String? { checker?.availableVersion }

    private init() {}

    func scheduleDeferredStart() {
        guard checker == nil, deferredStartTask == nil else { return }
        deferredStartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.ensureStarted()
        }
    }

    func ensureStarted() {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        guard checker == nil else { return }
        // Corral still owns its proactive scheduler in this checkout.
        let createdChecker = SparkleUpdateChecker(
            startingUpdater: false,
            updaterDelegate: delegateBridge,
            userDriverDelegate: inWindowPrompt,
            reminderPolicy: nil,
            availability: inWindowPrompt.availability
        )
        do {
            try createdChecker.updater.start()
        } catch {
            Logger(subsystem: "com.caozc.corral", category: "updates")
                .error("Unable to start Sparkle: \(error.localizedDescription, privacy: .public)")
            return
        }
        checker = createdChecker
        inWindowPrompt.onOpenSparkle = { [weak self] in self?.checker?.updater.checkForUpdates() }
        startChecking()
    }

    private func startChecking() {
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didBecomeActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
        ]
        lifecycleObservers = notifications.map { center, name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkIfDue() }
            }
        }
        checkTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.probeAndDelay() else { return }
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
            }
        }
    }

    private func probeAndDelay() -> TimeInterval? {
        checkIfDue()
        guard let checker else { return nil }
        return schedule.delayAfterProbe(now: Date(), lastSparkleCheck: checker.updater.lastUpdateCheckDate)
    }

    private func checkIfDue() {
        guard let checker else { return }
        let updater = checker.updater
        if schedule.takeCheck(
            now: Date(),
            lastSparkleCheck: updater.lastUpdateCheckDate,
            enabled: updater.automaticallyChecksForUpdates,
            canCheck: updater.canCheckForUpdates && !updater.sessionInProgress
        ) {
            checker.checkForUpdatesInBackground()
        }
    }

    func checkForUpdates() {
        ensureStarted()
        guard let checker, canCheckForUpdates else { return }
        if inWindowPrompt.awaitingAttention {
            inWindowPrompt.openSparkle()
        } else {
            checker.checkForUpdates(nil)
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        ensureStarted()
        checker?.setAutomaticChecks(enabled)
        if enabled { checkIfDue() }
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        ensureStarted()
        checker?.setAutomaticDownloads(enabled)
    }
}

@MainActor
private final class MacUpdaterDelegateBridge: NSObject, SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard error == nil, updateCheck == .updates else { return }
        MacCLISync.shared.syncAfterSparkleCycle()
    }
}
#endif
