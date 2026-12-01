import Dispatch
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Releases rebuildable caches when the system reports memory pressure.
///
/// Native clients keep image, markdown, preview and dormant-pane data warm for
/// instant switching. Under pressure those resources can be rebuilt from the
/// host, while conversation history, drafts, reading position, native selection
/// and terminal state must survive untouched.
@MainActor
enum ClientMemoryPressure {
    private static var installed = false
    /// Extra per-owner cleanup (the Mac workspace evicts dormant panes here).
    private static var handlers: [UUID: @MainActor () -> Void] = [:]
    private static let warningCooldown: Duration = .seconds(10)
    private static let criticalCooldown: Duration = .seconds(2)
    private static let clock = ContinuousClock()
    private static var lastSystemPurgeAt: ContinuousClock.Instant?
    private(set) static var isHandlingSystemPressure = false
    private(set) static var systemPressureIsCritical = false
    #if canImport(UIKit)
    private static var token: NSObjectProtocol?
    #elseif os(macOS)
    private static var source: DispatchSourceMemoryPressure?
    #endif

    static func install() {
        guard !installed else { return }
        installed = true
        #if canImport(UIKit)
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { _ = handleSystemPressure(isCritical: true) }
        }
        #elseif os(macOS)
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main
        )
        source.setEventHandler { [weak source] in
            let isCritical = source?.data.contains(.critical) == true
            MainActor.assumeIsolated { _ = handleSystemPressure(isCritical: isCritical) }
        }
        source.resume()
        self.source = source
        #endif
    }

    @discardableResult
    static func addHandler(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    static func removeHandler(_ id: UUID) {
        handlers[id] = nil
    }

    /// Coalesces automatic OS memory-pressure bursts so repeated `.warning`
    /// signals do not stall active UI/terminal interaction on the main actor.
    @discardableResult
    static func handleSystemPressure(
        isCritical: Bool,
        now: ContinuousClock.Instant = clock.now
    ) -> Bool {
        let cooldown = isCritical ? criticalCooldown : warningCooldown
        if let last = lastSystemPurgeAt, last.duration(to: now) < cooldown {
            return false
        }
        lastSystemPurgeAt = now
        isHandlingSystemPressure = true
        systemPressureIsCritical = isCritical
        defer {
            isHandlingSystemPressure = false
            systemPressureIsCritical = false
        }
        purge()
        return true
    }

    static func resetSystemPressureCooldownForTests() {
        lastSystemPurgeAt = nil
    }

    /// Drop only rebuildable caches; never user-visible history or state.
    static func purge() {
        ChatImageLoader.purgeMemory()
        ChatDiagramRenderer.shared.purgeMemory()
        ChatMarkdown.purgeCache()
        ChatImageReferenceCache.purge()
        SessionPresentation.purgePreviewCache()
        for handler in handlers.values { handler() }
    }
}
