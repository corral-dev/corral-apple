import AppKit
import SwiftUI

/// Reports the host window's content width. `NavigationSplitView` does not
/// expose the window's own width through its content geometry, and the
/// sidebar fit rule needs the space the window actually has.
struct MacWindowWidthReader: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? ObserverView else { return }
        view.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: ((CGFloat) -> Void)?
        private var lastWidth: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            applyWindowBackground(to: window)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidResize),
                name: NSWindow.didResizeNotification,
                object: window
            )
            report()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            if let window {
                applyWindowBackground(to: window)
            }
        }

        private func applyWindowBackground(to window: NSWindow) {
            // Align the detail titlebar & canvas backing to `PageCanvas` at the
            // NSWindow layer so the left sidebar keeps native translucent glass,
            // the right top bar stays seamless, and native titlebar double-click
            // zoom is never intercepted by SwiftUI views.
            window.backgroundColor = NSColor(named: "PageCanvas") ?? NSColor(Palette.pageCanvas)
            window.viewsNeedDisplay = true
        }

        @objc private func windowDidResize() {
            report()
        }

        func report() {
            guard let width = window?.contentView?.bounds.width, width > 0, width != lastWidth else { return }
            lastWidth = width
            onChange?(width)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
