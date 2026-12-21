#if DEBUG && CORRAL_DIRECT_DOWNLOAD
import AppKit
import MacKitUpdater
import Observation
import SwiftUI

/// Offscreen native validation of the actual modifier; this path is entered
/// before regular app startup and never orders a window, opens Sparkle, or uses real preferences.
@MainActor
enum MacInWindowUpdateProbe {
    @Observable final class Fixture {
        var shown = false
        var rect: CGRect?
    }

    struct Content: View {
        let fixture: Fixture
        let reminder: MacInWindowUpdateReminder
        var body: some View {
            Color(nsColor: .windowBackgroundColor)
                .modifier(MacInWindowUpdateOverlay(reminder: reminder, fixtureEligibility: fixture.shown,
                    measureCard: { fixture.rect = $0 }))
        }
    }

    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let domain = "corral-in-window-probe-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: domain) else { fatalError("isolated defaults") }
        defer { defaults.removePersistentDomain(forName: domain) }
        let fixture = Fixture()
        let reminder = MacInWindowUpdateReminder(snooze: .init(defaults: defaults), currentVersion: "1.1.1")
        var installDialogRequests = 0
        reminder.onOpenSparkle = { installDialogRequests += 1 }
        let content = NSHostingView(rootView: Content(fixture: fixture, reminder: reminder))
        let window = NSWindow(contentRect: CGRect(x: -1200, y: -900, width: 710, height: 501),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = content
        let initialInventory = Set(app.windows.map(ObjectIdentifier.init))

        func settle() {
            for _ in 0..<10 {
                content.layoutSubtreeIfNeeded()
                content.displayIfNeeded()
                RunLoop.main.run(until: .now.addingTimeInterval(0.01))
            }
        }

        func assertWithin(windowWidth: CGFloat, windowHeight: CGFloat) {
            settle()
            guard let card = fixture.rect else { fatalError("No native card layout") }
            precondition(card.width > 320 && card.height > 50, "card is not a screenshot pixel marker")
            precondition(abs(content.bounds.width - windowWidth) < 1 && abs(content.bounds.height - windowHeight) < 1)
            precondition(card.minX >= -1 && card.minY >= -1)
            precondition(abs(card.maxX - content.bounds.maxX) < 1 && abs(card.maxY - content.bounds.maxY) < 1,
                         "card must be in window's trailing bottom corner: \(card), \(content.bounds)")
            precondition(Set(app.windows.map(ObjectIdentifier.init)) == initialInventory, "created independent window")
        }

        func detect(_ version: String, build: String, downloaded: Bool = false, manual: Bool = false) {
            reminder.receive(handleShowingUpdate: manual, userInitiated: manual, displayVersion: version,
                             buildVersion: build, summary: "Synthetic release note.", downloaded: downloaded)
        }
        detect("1.1.2", build: "241")
        settle()
        precondition(fixture.rect == nil && reminder.prompt != nil && installDialogRequests == 0)
        fixture.shown = true
        assertWithin(windowWidth: 710, windowHeight: 501)
        for (width, height) in [(520, 375), (1110, 722), (550, 393), (1280, 820), (710, 501)] {
            window.setContentSize(.init(width: width, height: height))
            window.setFrameOrigin(.init(x: -1100 - width, y: -1000 - height))
            assertWithin(windowWidth: CGFloat(width), windowHeight: CGFloat(height))
        }
        let firstID = reminder.prompt!.id
        fixture.rect = nil
        window.setContentSize(.init(width: 330, height: 150))
        settle()
        precondition(fixture.rect == nil && reminder.prompt?.id == firstID, "insufficient room must keep update pending")
        window.setContentSize(.init(width: 710, height: 501))
        assertWithin(windowWidth: 710, windowHeight: 501)
        fixture.shown = false
        fixture.rect = nil
        settle()
        precondition(fixture.rect == nil && reminder.prompt?.id == firstID)
        fixture.shown = true
        assertWithin(windowWidth: 710, windowHeight: 501)
        reminder.later(promptID: firstID)
        precondition(reminder.prompt == nil && reminder.availability.availableVersion == "1.1.2")
        detect("1.1.2", build: "241")
        precondition(reminder.prompt == nil)
        detect("1.1.2", build: "242", downloaded: true)
        let nextID = reminder.prompt!.id
        precondition(nextID != firstID && reminder.prompt?.info.isDownloadedReadyToInstall == true)
        reminder.later(promptID: firstID)
        reminder.openSparkle(promptID: firstID)
        precondition(reminder.prompt?.id == nextID && installDialogRequests == 0)
        reminder.openSparkle(promptID: nextID)
        reminder.openSparkle(promptID: nextID)
        precondition(reminder.prompt == nil && installDialogRequests == 1)
        detect("1.1.2", build: "242", manual: true)
        precondition(reminder.prompt == nil && reminder.availability.availableVersion == nil)
        detect("1.1.3", build: "243")
        reminder.standardUserDriverWillFinishUpdateSession()
        precondition(reminder.prompt == nil && !reminder.awaitingAttention)
        precondition(MacInWindowUpdateOverlay.checkWindowEligibilityForFixture(), "AppKit foreground gate is incorrect")
        print("PASS: native host bounds on move/resize, single window, pending while hidden, per-build Later/close, stale actions, explicit Sparkle handoff, manual/session clearing.")
    }

}
#endif
