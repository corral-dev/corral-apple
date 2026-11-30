#if CORRAL_DIRECT_DOWNLOAD
import Foundation
import Observation
import Sparkle

/// Direct-download builds only. Sparkle owns preferences and its native update UI.
/// Deferred past launch so `SPUStandardUpdaterController` never runs on the cold-start
/// critical path; interactive Settings/Menu calls start it immediately on demand.
@MainActor
@Observable
final class MacUpdater {
    static let shared = MacUpdater()

    private(set) var canCheckForUpdates = true
    private(set) var automaticallyChecksForUpdates = true
    private(set) var automaticallyDownloadsUpdates = true
    private(set) var allowsAutomaticUpdates = true

    @ObservationIgnored private let delegateBridge = MacUpdaterDelegateBridge()
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var deferredStartTask: Task<Void, Never>?

    private init() {}

    func scheduleDeferredStart() {
        guard controller == nil, deferredStartTask == nil else { return }
        deferredStartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.ensureStarted()
        }
    }

    func ensureStarted() {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        guard controller == nil else { return }
        // Same standard controller used by the existing MacKit/JotBox integration.
        let created = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: delegateBridge, userDriverDelegate: nil
        )
        controller = created
        for keyPath in [\SPUUpdater.canCheckForUpdates,
                        \SPUUpdater.automaticallyChecksForUpdates,
                        \SPUUpdater.automaticallyDownloadsUpdates,
                        \SPUUpdater.allowsAutomaticUpdates] {
            observations.append(created.updater.observe(keyPath, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.refresh() }
            })
        }
        refresh()
    }

    func checkForUpdates() {
        ensureStarted()
        guard let controller, canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        ensureStarted()
        guard let controller else { return }
        controller.updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        ensureStarted()
        guard let controller else { return }
        controller.updater.automaticallyDownloadsUpdates = enabled
        refresh()
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        if canCheckForUpdates != updater.canCheckForUpdates {
            canCheckForUpdates = updater.canCheckForUpdates
        }
        if automaticallyChecksForUpdates != updater.automaticallyChecksForUpdates {
            automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        }
        if automaticallyDownloadsUpdates != updater.automaticallyDownloadsUpdates {
            automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        }
        if allowsAutomaticUpdates != updater.allowsAutomaticUpdates {
            allowsAutomaticUpdates = updater.allowsAutomaticUpdates
        }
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
