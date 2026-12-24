#if CORRAL_DIRECT_DOWNLOAD
import Foundation
import MacKitUpdater
import Observation
import Sparkle

/// Direct-download builds only. Uses `MacKitUpdater` for proactive async checks
/// and the bottom-right in-window update card (including silently auto-downloaded
/// updates ready to install on quit), handing off to Sparkle's standard UI when
/// the user chooses to update.
/// Deferred past launch so updater initialization never runs on the cold-start critical path.
@MainActor
@Observable
final class MacUpdater {
    static let shared = MacUpdater()

    @ObservationIgnored private let delegateBridge = MacUpdaterDelegateBridge()
    private var checker: SparkleUpdateChecker?
    @ObservationIgnored private var deferredStartTask: Task<Void, Never>?

    var canCheckForUpdates: Bool {
        (checker?.gentleReminder?.isAwaitingUserAttention == true) || (checker?.canCheckForUpdates ?? true)
    }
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
        checker = SparkleUpdateChecker(
            startingUpdater: true,
            updaterDelegate: delegateBridge,
            reminderPolicy: .floatingToast()
        )
    }

    func checkForUpdates() {
        ensureStarted()
        guard let checker, canCheckForUpdates else { return }
        checker.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        ensureStarted()
        checker?.setAutomaticChecks(enabled)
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
