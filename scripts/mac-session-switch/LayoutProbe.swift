import AppKit
import Observation
import SwiftUI

@MainActor @Observable final class LayoutProbeModel {
    let workspace = MacWorkspace()
    var visible = ["a", "b"]
    var roster = ["a", "b"]
    @ObservationIgnored var views: [String: NSView] = [:]
    @ObservationIgnored var creations: [String: Int] = [:]
}
struct NativeSlotProbe: NSViewRepresentable {
    let key: String
    let model: LayoutProbeModel
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.views[key] = view
        model.creations[key, default: 0] += 1
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}
struct RetainedLayoutProbeView: View {
    let model: LayoutProbeModel
    var body: some View {
        MacRetainedPaneLayout(visibleKeys: model.visible, workspace: model.workspace) {
            ForEach(model.roster, id: \.self) { key in
                NativeSlotProbe(key: key, model: model)
                    .opacity(model.visible.contains(key) ? 1 : 0)
                    .layoutValue(key: MacRetainedPaneKey.self, value: key)
            }
        }
    }
}
@MainActor enum MacSplitArea { nonisolated static let paneMinimum: CGFloat = 220 }
@MainActor func exerciseRetainedLayout() async {
    let model = LayoutProbeModel()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = NSHostingView(rootView: RetainedLayoutProbeView(model: model))
    window.contentView = view
    window.orderFront(nil)
    for _ in 0..<4 { await Task.yield(); window.contentView?.layoutSubtreeIfNeeded() }
    try? await Task.sleep(for: .milliseconds(60))
    let a = model.views["a"]!
    let b = model.views["b"]!
    precondition(a.frame.width > 0 && b.frame.width > 0)
    // Baseline: the geometry a and b keep once they first go dormant. The
    // pre-switch frames are not a baseline: measuring passes may have placed
    // the visible slots at a degenerate size (seen: 220 x 0).
    var sizes: [CGSize] = []
    var frames: [CGRect] = []
    for index in 0..<12 {
        model.visible = index.isMultiple(of: 2) ? ["c", "d"] : ["a", "b"]
        model.roster = model.visible + (index.isMultiple(of: 2) ? ["a", "b"] : ["c", "d"])
        await Task.yield()
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(20))
        guard index.isMultiple(of: 2) else { continue }
        if sizes.isEmpty {
            sizes = [a.frame.size, b.frame.size]
            frames = [a.convert(a.bounds, to: view), b.convert(b.bounds, to: view)]
            precondition(sizes.allSatisfy { $0.width >= MacSplitArea.paneMinimum && $0.height > 0 },
                         "dormant native slots must keep a real measured size, not a measuring pass (\(sizes))")
        }
        precondition(a.frame.size == sizes[0] && b.frame.size == sizes[1],
                     "roster changes must not reflow hidden native slots")
        precondition(a.convert(a.bounds, to: view) == frames[0]
                     && b.convert(b.bounds, to: view) == frames[1],
                     "dormant native slots must stay at their previous position")
    }
    precondition(model.creations.values.allSatisfy { $0 == 1 },
                 "native slots must retain identity while dormant")
    model.visible = ["b", "a"]
    model.roster = ["a", "b", "c", "d"]
    await Task.yield()
    view.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(20))
    precondition(b.convert(b.bounds, to: view).minX < a.convert(a.bounds, to: view).minX,
                 "visible workspace order must be independent of retained roster order")
    window.setContentSize(NSSize(width: 1200, height: 400))
    model.visible = ["a", "b", "c", "d"]
    await Task.yield()
    view.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(60))
    let identities = model.views
    model.visible = ["a", "d", "b", "c"]
    await Task.yield()
    view.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(60))
    let positions = model.visible.compactMap { key in
        model.views[key].map { $0.convert($0.bounds, to: view).minX }
    }
    precondition(positions.count == 4 && zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 },
                 "fourth pane must insert into second slot, shifting intervening native views")
    precondition(model.visible.allSatisfy { model.views[$0] === identities[$0] && model.creations[$0] == 1 },
                 "reordering cannot recreate a native pane")
    window.orderOut(nil)
    print("PASS mounted layout: switching and 4→2 insertion preserve native identity and geometry")
}
