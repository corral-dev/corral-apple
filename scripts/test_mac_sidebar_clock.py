#!/usr/bin/env python3
"""Exercise the production timestamp's observation boundary in a native SwiftUI list."""

from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

FIXTURE = r'''
private struct SessionSummary: Equatable {
    let id: Int
}

private enum Palette {
    static let inkSecondary = Color.secondary
}

private extension View {
    func interfaceFont(_ font: Font) -> some View { self.font(font) }
}

@MainActor private enum Counts {
    static var lists = 0
    static var rows = 0
    static var timestamps: [Int: String] = [:]
}

private enum MacSidebarMetrics {
    @MainActor static func compactTime(for session: SessionSummary, now: Date) -> String {
        let minute = String(Int(now.timeIntervalSince1970 / 60))
        Counts.timestamps[session.id] = minute
        return minute
    }
}

private struct Row: View, Equatable {
    let session: SessionSummary
    let legacyMinute: Int?
    let clock: SessionClock

    var body: some View {
        let _ = Counts.rows += 1
        HStack {
            Text("Session \(session.id)")
            Spacer()
            if let legacyMinute {
                Text(MacSidebarMetrics.compactTime(for: session,
                    now: Date(timeIntervalSince1970: Double(legacyMinute) * 60)))
            } else {
                MacSidebarTimestamp(session: session, clock: clock)
            }
        }
        .frame(height: 60)
    }
}

private struct Fixture: View {
    let legacy: Bool
    let clock: SessionClock

    var body: some View {
        let _ = Counts.lists += 1
        let legacyMinute = legacy ? clock.minute : nil
        List {
            Section("Today") {
                ForEach(0..<80) { index in
                    Row(session: SessionSummary(id: index), legacyMinute: legacyMinute, clock: clock)
                        .equatable()
                }
            }
        }
        .listStyle(.sidebar)
    }
}

@main struct Probe {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let start = Date(timeIntervalSince1970: 120)
        for legacy in [true, false] {
            let clock = SessionClock(now: start)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 580),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Fixture(legacy: legacy, clock: clock))
            window.contentView = host
            func settle() {
                for _ in 0..<5 {
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                }
            }
            Counts.timestamps = [:]
            settle()
            let mounted = Set(Counts.timestamps.keys)
            precondition(!mounted.isEmpty && Set(Counts.timestamps.values) == ["2"])
            Counts.lists = 0
            Counts.rows = 0
            Counts.timestamps = [:]
            clock.refresh(at: start.addingTimeInterval(59))
            settle()
            precondition(Counts.lists == 0 && Counts.rows == 0 && Counts.timestamps.isEmpty)
            clock.refresh(at: start.addingTimeInterval(60))
            settle()
            precondition(Set(Counts.timestamps.keys) == mounted && Set(Counts.timestamps.values) == ["3"],
                         "Every mounted timestamp must refresh in place")
            if legacy {
                precondition(Counts.lists > 0 && Counts.rows >= mounted.count)
            } else {
                precondition(Counts.lists == 0 && Counts.rows == 0)
            }
            print("\(legacy ? "before" : "after"): lists=\(Counts.lists), rows=\(Counts.rows), timestamps=\(mounted.count)")

            func findOutline(_ view: NSView) -> NSOutlineView? {
                (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(findOutline).first
            }
            guard let outline = findOutline(host), let clip = outline.enclosingScrollView?.contentView else {
                preconditionFailure("Fixture did not mount a native outline")
            }
            let startOffset = clip.bounds.origin
            outline.scrollRowToVisible(35)
            settle()
            let scrolledOffset = clip.bounds.origin
            precondition(scrolledOffset != startOffset, "Fixture did not scroll")
            Counts.lists = 0
            Counts.rows = 0
            Counts.timestamps = [:]
            clock.refresh(at: start.addingTimeInterval(120))
            settle()
            precondition(clip.bounds.origin == scrolledOffset, "The minute tick moved the scroll position")
            precondition(Set(Counts.timestamps.values) == ["4"])
            if !legacy { precondition(Counts.lists == 0 && Counts.rows == 0) }
            print("\(legacy ? "before" : "after"): off-top refresh preserved scroll position")
            window.close()
        }
    }
}
'''


def main():
    # The clock is shared with the phone list; the timestamp leaf is the Mac row's.
    shared = (ROOT / "Shared/UI/Sessions/SessionRowView.swift").read_text()
    clock = shared.index("@MainActor @Observable\nfinal class SessionClock")
    clock_end = shared.index("/// Session row:", clock)
    row_source = (ROOT / "macOS/Sidebar/MacSessionRow.swift").read_text()
    leaf = row_source.index("private struct MacSidebarTimestamp: View {")
    leaf_end = row_source.index("/// Official assistant artwork", leaf)
    with tempfile.TemporaryDirectory(prefix="corral-sidebar-clock-") as directory:
        root = Path(directory)
        source = root / "Probe.swift"
        binary = root / "probe"
        source.write_text(
            "import AppKit\nimport SwiftUI\n"
            + shared[clock:clock_end] + row_source[leaf:leaf_end] + FIXTURE)
        subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", str(source), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    main()
