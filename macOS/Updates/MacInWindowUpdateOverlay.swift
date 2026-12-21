#if CORRAL_DIRECT_DOWNLOAD
import AppKit
import MacKitUpdater
import SwiftUI

/// Installed on the sole main scene, never on Settings or on an NSPanel.
struct MacInWindowUpdateOverlay: ViewModifier {
    let reminder: MacInWindowUpdateReminder
    var isActive = true
    @State private var windowEligible = false
    #if DEBUG
    var fixtureEligibility: Bool?
    var measureCard: ((CGRect) -> Void)?
    #endif

    func body(content: Content) -> some View {
        content
            .background {
                UpdateWindowProbe { windowEligible = $0 }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                if isActive, eligible, let prompt = reminder.prompt {
                    GeometryReader { host in
                        if host.size.width >= UpdatePromptCardView.cardWidth + 2 * UpdatePromptCardView.shadowMargin + 16,
                           host.size.height >= 180 {
                            UpdatePromptCardView(info: prompt.info,
                                onUpdate: { reminder.openSparkle(promptID: prompt.id) },
                                onLater: { reminder.later(promptID: prompt.id) },
                                onClose: { reminder.later(promptID: prompt.id) })
                                .id(prompt.id)
                                .padding(8)
                                .modifier(CardGeometryProbe(onFrame: geometryObserver))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        }
                    }
                    .coordinateSpace(name: cardCoordinateSpace)
                    .clipped()
                }
            }
    }

    #if DEBUG
    static func checkWindowEligibilityForFixture() -> Bool {
        (0..<32).allSatisfy { bits in
            UpdateWindowProbe.Probe.canShow(applicationActive: bits & 1 != 0, key: bits & 2 != 0,
                visible: bits & 4 != 0, minimized: bits & 8 != 0, hasSheet: bits & 16 != 0) == (bits == 7)
        }
    }
    #endif

    private var eligible: Bool {
        #if DEBUG
        fixtureEligibility ?? windowEligible
        #else
        windowEligible
        #endif
    }

    private var geometryObserver: ((CGRect) -> Void)? {
        #if DEBUG
        measureCard
        #else
        nil
        #endif
    }
}

private nonisolated let cardCoordinateSpace = "CorralUpdateHostPlacement"

private struct CardGeometryProbe: ViewModifier {
    let onFrame: ((CGRect) -> Void)?
    func body(content: Content) -> some View {
        if let onFrame {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(cardCoordinateSpace)) } action: { onFrame($0) }
        } else {
            content
        }
    }
}

/// Observe actual main-window attachment, not global “app active” alone. No
/// focus is moved, and a pending update survives a hidden/minimized window.
private struct UpdateWindowProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onChange = onChange
        view.refreshLater()
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var last: Bool?
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            let windowEvents = [
                NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification
            ]
            if let window {
                for name in windowEvents {
                    NotificationCenter.default.addObserver(self, selector: #selector(windowChanged),
                                                           name: name, object: window)
                }
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                         NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: NSApp)
            }
            refreshLater()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @objc private func windowChanged(_ note: Notification) {
            if note.name == NSWindow.willCloseNotification {
                last = false
                onChange?(false)
                return
            }
            refreshLater()
        }

        func refreshLater() {
            guard !scheduled else { return }
            scheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                scheduled = false
                let next = Self.canShow(
                    applicationActive: NSApp?.isActive == true,
                    key: window?.isKeyWindow == true,
                    visible: window?.isVisible == true && window?.occlusionState.contains(.visible) == true,
                    minimized: window?.isMiniaturized != false,
                    hasSheet: window?.attachedSheet != nil
                )
                guard next != last else { return }
                last = next
                onChange?(next)
            }
        }

        static func canShow(applicationActive: Bool, key: Bool, visible: Bool, minimized: Bool, hasSheet: Bool) -> Bool {
            applicationActive && key && visible && !minimized && !hasSheet
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            onChange = nil
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
#endif
