import AppKit
import Observation
import SwiftUI

enum ChatMarkdown {
    static func applyLinkFont(to _: NSMutableAttributedString, in _: NSRange) {}
}

// Chat-document compile dependencies outside the pane cache/lifetime fixture.
nonisolated final class ChatImageAttachment: NSTextAttachment {
    let ref = ""
    let animatedData: Data? = nil
}
final class PassthroughAnimatedNSImageView: NSImageView {
    func setAnimatedData(_ data: Data?, fallback: NSImage? = nil) {}
}

// The fixture substitutes only transport/product inputs, not the native cache.
@MainActor final class ConversationStore {
    var clientIdentity: ObjectIdentifier? { nil }
    var messages: [Message] = []
    var retainedByteEstimate: Int { messages.reduce(0) { $0 + ($1.text?.utf8.count ?? 0) } }
    var stops = 0
    var stopContinuation: CheckedContinuation<Void, Never>?
    var pause = false
    var promotedTo: String?
    func promoteSessionKey(to newKey: String) { promotedTo = newKey }
    func stop() async {
        stops += 1
        if pause { await withCheckedContinuation { stopContinuation = $0 } }
    }
}
struct Message { var text: String? }
enum ConversationHistoryBudget { static let maxOfficialMessagesPerSession = 400 }
struct SessionSummary: Equatable {
    let key: String
    var runtime: String = "claude"
    var cwd: String = "/tmp"
}
// Mirrors the shared visibility policy consulted by MacVisiblePaneReadTrigger.
enum SessionPresentation {
    enum VisibleReadPolicy {
        static func isMacPaneVisible(isPanePresented: Bool, isWindowKey: Bool) -> Bool {
            isPanePresented && isWindowKey
        }
    }
}
@MainActor final class SessionListStore {
    func session(for _: String) -> SessionSummary? { nil }
}
@MainActor @Observable final class HostWorkflowFeed {}
@MainActor @Observable final class HostSessionFeed {}
@MainActor @Observable final class AppModel {
    var clientIdentity: ObjectIdentifier? { nil }
}
@MainActor @Observable final class MacWorkspace {
    @ObservationIgnored var splitWidth: CGFloat = 0
    @ObservationIgnored var splitHeight: CGFloat = 0
    let paneSurfaces = MacPaneSurfaceCache()
    var paneFrames: [String: CGRect] = [:]
    var focusedKey: String?
    enum PaneMode { case chat, terminal }
    var runtimes: [RuntimeEntry] = []
    func mode(for key: String) -> PaneMode { .chat }
    func setMode(_ mode: PaneMode, for key: String) {}
    func focus(_ key: String) { focusedKey = key }
    func requestKeyFocus(_ key: String) {}
    func requestClose(_ key: String) {}
}
struct RuntimeEntry {}
// Menu content is outside this cache/lifetime fixture; hosting uses the production protocol.
struct MacSessionMenuItems: View {
    let session: SessionSummary
    var body: some View { EmptyView() }
}
struct MacPaneView: View {
    let session: SessionSummary
    let metadataStore: SessionListStore?
    var allowsClose = true
    var autoFocusComposer = false
    var retainedStore: ConversationStore? = nil
    var retainedPaneWidth: CGFloat = 0
    var body: some View { Text(session.key) }
}
extension EnvironmentValues {
    @Entry var macVisiblePaneKeys: [String] = []
}

private final class ObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var count = 0
    nonisolated func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    nonisolated var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@main
struct Probe {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let cache = MacPaneSurfaceCache()
        let a = cache.entry(for: "a")
        let store = ConversationStore()
        a.lifetime.bind(store)
        cache.present(a)
        let oldLease = a.lease
        cache.suspend(a, key: "a", lease: oldLease, keepingMounted: true)
        await a.lifetime.waitForSuspension()
        precondition(store.stops == 1)
        precondition(cache.entry(for: "a") === a)
        cache.present(a)
        cache.suspend(a, key: "a", lease: oldLease, keepingMounted: true)
        precondition(a.lifetime.isPresented, "old representable must not suspend a new mount")

        store.pause = true
        cache.suspend(a, key: "a", lease: a.lease, keepingMounted: true)
        for _ in 0..<100 where store.stopContinuation == nil { await Task.yield() }
        precondition(store.stopContinuation != nil)
        cache.present(a)
        var finished = false
        let resume = Task { await a.lifetime.waitForSuspension(); finished = true }
        await Task.yield()
        precondition(!finished, "watch must wait for outstanding unwatch")
        store.stopContinuation?.resume()
        await resume.value
        precondition(finished)
        store.pause = false

        var recent = ["a"]
        for index in 0..<12 {
            let key = "dormant-\(index)"
            let entry = cache.entry(for: key)
            cache.present(entry)
            cache.suspend(entry, key: key, lease: entry.lease, keepingMounted: true)
            let roster = cache.retainedKeys(visible: ["a"], previous: [key] + recent) { _ in true }
            for retired in recent where !roster.contains(retired) {
                let retiring = cache.entry(for: retired)
                cache.suspend(retiring, key: retired, lease: retiring.lease)
            }
            recent = roster
        }
        precondition(cache.dormantCount == MacPaneSurfaceCache.maxDormant)
        precondition(cache.entry(for: "a") === a, "visible entries cannot be evicted")

        let terminal = cache.entry(for: "terminal")
        // Terminal streams now belong to MacTerminalSessions (lifecycle probe),
        // not pane leases. A store-less terminal surface still retains its identity.
        cache.present(terminal)
        let terminalLease = terminal.lease
        cache.suspend(terminal, key: "terminal", lease: terminalLease, keepingMounted: true)
        precondition(!terminal.lifetime.isPresented)
        cache.present(terminal)
        precondition(cache.entry(for: "terminal") === terminal)
        cache.suspend(terminal, key: "terminal", lease: terminalLease, keepingMounted: true)
        precondition(terminal.lifetime.isPresented, "stale terminal surface lease must not hide a new mount")
        cache.suspend(terminal, key: "terminal", lease: terminal.lease)
        precondition(cache.entry(for: "terminal") !== terminal)
        let big = cache.entry(for: "big")
        let bigStore = ConversationStore()
        bigStore.messages = [Message(text: String(repeating: "x", count: MacPaneLifetime.maxRetainedBytes + 1))]
        big.lifetime.bind(bigStore)
        cache.present(big)
        precondition(!cache.retainedKeys(visible: [], previous: ["big"]) { _ in true }.contains("big"))
        cache.suspend(big, key: "big", lease: big.lease)
        precondition(cache.entry(for: "big") !== big)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Corral"
        window.orderFront(nil)
        let responder = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView?.addSubview(responder)
        window.makeFirstResponder(responder)
        MacPaneSurfaceCache.retireResponder(in: CGRect(x: 0, y: 0, width: 500, height: 300))
        precondition(window.firstResponder !== responder)
        window.orderOut(nil)
        cache.reset()
        await a.lifetime.waitForSuspension()
        precondition(!a.lifetime.isPresented)
        precondition(cache.entry(for: "a") !== a, "host switch must release every surface")
        await exerciseRetainedLayout()

        // Cached re-presentation: same key window, store and mtime, only the
        // pane presentation changes from hidden to visible with unread set.
        let observedLifetime = MacPaneLifetime()
        let presentationCount = ObservationCounter()
        withObservationTracking {
            _ = observedLifetime.isPresented
        } onChange: {
            presentationCount.increment()
        }
        let presentedLease = observedLifetime.present()
        precondition(presentationCount.value == 1, "present() must notify observation of isPresented")
        withObservationTracking {
            _ = observedLifetime.isPresented
        } onChange: {
            presentationCount.increment()
        }
        observedLifetime.suspend(lease: presentedLease)
        precondition(presentationCount.value == 2, "suspend() must notify observation of isPresented")

        let readStore = ConversationStore()
        let readStoreID = ObjectIdentifier(readStore)
        let hiddenUnread = MacVisiblePaneReadTrigger(
            isPresented: false, isKeyWindow: true, isUnread: true,
            mtime: 100, storeID: readStoreID, isConnected: true)
        let visibleUnread = MacVisiblePaneReadTrigger(
            isPresented: true, isKeyWindow: true, isUnread: true,
            mtime: 100, storeID: readStoreID, isConnected: true)
        precondition(hiddenUnread != visibleUnread,
                     "cached re-presentation must change the read trigger even when key/store/mtime are unchanged")
        precondition(!hiddenUnread.isVisiblyActive)
        precondition(visibleUnread.isVisiblyActive)
        var acknowledgement = MacPaneReadAcknowledgementState()
        precondition(!acknowledgement.needsAcknowledgement(hiddenUnread),
                     "a hidden pane must not acknowledge unread")
        precondition(acknowledgement.needsAcknowledgement(visibleUnread),
                     "hidden→visible same unread must reevaluate and acknowledge")
        acknowledgement.markAcknowledged(visibleUnread)
        precondition(!acknowledgement.needsAcknowledgement(visibleUnread),
                     "the same unread activity must not acknowledge twice")
        let visibleNotKey = MacVisiblePaneReadTrigger(
            isPresented: true, isKeyWindow: false, isUnread: true,
            mtime: 100, storeID: readStoreID, isConnected: true)
        precondition(!visibleNotKey.isVisiblyActive)
        precondition(!acknowledgement.needsAcknowledgement(visibleNotKey),
                     "a non-key window must not acknowledge the same unread activity")
        let newerUnread = MacVisiblePaneReadTrigger(
            isPresented: true, isKeyWindow: true, isUnread: true,
            mtime: 200, storeID: readStoreID, isConnected: true)
        precondition(acknowledgement.needsAcknowledgement(newerUnread),
                     "newer unread activity must acknowledge again")
        acknowledgement.reset()
        precondition(acknowledgement.needsAcknowledgement(visibleUnread),
                     "a fresh unread cycle must acknowledge again")
        print("PASS native surfaces: reuse, stale lease, unwatch ordering, dormant bound, terminal/large release, responder retirement, host reset, cached re-presentation unread trigger")
    }
}
