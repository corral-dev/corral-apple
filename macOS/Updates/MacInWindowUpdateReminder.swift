#if CORRAL_DIRECT_DOWNLOAD
import AppKit
import MacKitUpdater
import Observation
import Sparkle

/// A pending update lives here rather than in a desktop window. Sparkle owns entitlements,
/// the manual update dialog, and installation; this delegate only shows a gentle reminder.
@MainActor
@Observable
final class MacInWindowUpdateReminder: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
    struct Prompt: Identifiable {
        let id = UUID()
        let info: UpdatePromptInfo
    }

    let availability = UpdateAvailabilityState()
    private(set) var prompt: Prompt?
    private(set) var awaitingAttention = false
    @ObservationIgnored var onOpenSparkle: (@MainActor () -> Void)?
    private let snooze: UpdateSnoozeStore
    private let currentVersion: String?
    private let now: @MainActor () -> Date

    init(snooze: UpdateSnoozeStore = .init(),
         currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         now: @escaping @MainActor () -> Date = Date.init) {
        self.snooze = snooze
        self.currentVersion = currentVersion
        self.now = now
        super.init()
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        receive(handleShowingUpdate: handleShowingUpdate, userInitiated: state.userInitiated,
                displayVersion: update.displayVersionString, buildVersion: update.versionString,
                summary: UpdatePromptSummaryExtractor.extract(from: update.itemDescription),
                downloaded: state.stage == .downloaded || state.stage == .installing)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { finish() }
    func standardUserDriverWillFinishUpdateSession() { finish() }

    func receive(handleShowingUpdate: Bool, userInitiated: Bool, displayVersion: String,
                 buildVersion: String, summary: String?, downloaded: Bool) {
        guard !handleShowingUpdate, !userInitiated else {
            finish()
            return
        }
        let suppliedBuild = buildVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = suppliedBuild.isEmpty ? displayVersion : suppliedBuild
        awaitingAttention = true
        availability.setAvailableVersion(displayVersion)
        if snooze.shouldSuppressPrompt(forBuildVersion: build, now: now()) {
            prompt = nil
        } else {
            let info = UpdatePromptInfo(appDisplayName: "Corral", currentVersion: currentVersion,
                                        targetDisplayVersion: displayVersion, targetBuildVersion: build,
                                        summary: summary, isDownloadedReadyToInstall: downloaded)
            if prompt?.info != info { prompt = Prompt(info: info) }
        }
    }

    func later(promptID: UUID) {
        guard let prompt, prompt.id == promptID else { return }
        snooze.recordSnooze(forBuildVersion: prompt.info.targetBuildVersion, duration: 24 * 3600, now: now())
        self.prompt = nil
    }

    func openSparkle(promptID: UUID? = nil) {
        guard awaitingAttention, promptID == nil || prompt?.id == promptID, let onOpenSparkle else { return }
        snooze.clear()
        prompt = nil
        awaitingAttention = false
        onOpenSparkle()
    }

    private func finish() {
        awaitingAttention = false
        prompt = nil
        availability.setAvailableVersion(nil)
    }
}
#endif
