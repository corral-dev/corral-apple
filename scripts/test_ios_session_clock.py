#!/usr/bin/env python3
"""Exercise the phone session timestamp's observation boundary in a real iOS list.

Mounts the production `SessionClock` and `SessionTimeLabel` sources inside a
SwiftUI `List` on the iPhone simulator and compares two arms: a row that takes
the minute from its parent (the previous shape) and a row whose timestamp leaf
observes the shared clock.
"""

from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]

FIXTURE = r'''
struct SessionSummary: Equatable {
    let id: Int
}

private enum Palette {
    static let inkSecondary = Color.secondary
    static let inkTertiary = Color.secondary
}

private enum Typography {
    static let sessionMeta = Font.caption
}

private struct InterfaceScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var interfaceScale: CGFloat {
        get { self[InterfaceScaleKey.self] }
        set { self[InterfaceScaleKey.self] = newValue }
    }
}

extension View {
    func interfaceFont(_ font: Font) -> some View { self.font(font) }
}

@MainActor private enum Counts {
    static var lists = 0
    static var rows = 0
    static var timestamps: [Int: String] = [:]
}

private enum SessionPresentation {
    @MainActor static func timeLabel(for session: SessionSummary, now: Date) -> String {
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
                Text(SessionPresentation.timeLabel(for: session,
                    now: Date(timeIntervalSince1970: Double(legacyMinute) * 60)))
            } else {
                SessionTimeLabel(session: session)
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
                }
            }
        }
        .listStyle(.plain)
        .environment(\.sessionClock, clock)
    }
}

@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup {
            Runner()
        }
    }
}

private struct Runner: View {
    @State private var legacy = true
    @State private var clock = SessionClock(now: Date(timeIntervalSince1970: 120))

    var body: some View {
        Fixture(legacy: legacy, clock: clock)
            .task { await run() }
    }

    private func settle() async {
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    private func scrollableView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView,
           scroll.bounds.height > 0, scroll.contentSize.height > scroll.bounds.height * 1.5 {
            return scroll
        }
        return view.subviews.lazy.compactMap { scrollableView(in: $0) }.first
    }

    private func listScrollView() -> UIScrollView? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .lazy.compactMap { scrollableView(in: $0) }.first
    }

    private func run() async {
        var failures: [String] = []
        for arm in [true, false] {
            if let scroll = listScrollView() {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top),
                                        animated: false)
                await settle()
            }
            legacy = arm
            clock = SessionClock(now: Date(timeIntervalSince1970: 125))
            Counts.timestamps = [:]
            await settle()
            let mounted = Set(Counts.timestamps.keys)
            if mounted.isEmpty || Set(Counts.timestamps.values) != ["2"] || clock.date.timeIntervalSince1970 != 125 {
                failures.append("\(arm ? "before" : "after"): missing initial timestamps or wall-clock precision")
            }
            Counts.lists = 0
            Counts.rows = 0
            Counts.timestamps = [:]
            clock.refresh(at: Date(timeIntervalSince1970: 179))
            await settle()
            if !Counts.timestamps.isEmpty || Counts.rows != 0 || Counts.lists != 0 {
                failures.append("\(arm ? "before" : "after"): same-minute refresh caused updates")
            }
            clock.refresh(at: Date(timeIntervalSince1970: 180))
            await settle()
            print("\(arm ? "before" : "after"): lists=\(Counts.lists), rows=\(Counts.rows), timestamps=\(Counts.timestamps.count)")
            if Set(Counts.timestamps.keys) != mounted || Set(Counts.timestamps.values) != ["3"] {
                failures.append("\(arm ? "before" : "after"): not every mounted timestamp refreshed")
            }
            if arm {
                if Counts.rows == 0 || Counts.lists == 0 {
                    failures.append("before: the list and rows did not follow the minute")
                }
            } else if Counts.rows != 0 || Counts.lists != 0 {
                failures.append("after: rows=\(Counts.rows) lists=\(Counts.lists) rebuilt on a minute boundary")
            }
            guard let scroll = listScrollView() else {
                failures.append("\(arm ? "before" : "after"): native list did not mount a scroll view")
                continue
            }
            let previousOffset = scroll.contentOffset.y
            let target = min(previousOffset + scroll.bounds.height * 2, scroll.contentSize.height - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            await settle()
            let scrolledOffset = scroll.contentOffset.y
            if abs(scrolledOffset - previousOffset) < 1 {
                failures.append("\(arm ? "before" : "after"): list did not scroll")
            }
            Counts.lists = 0
            Counts.rows = 0
            Counts.timestamps = [:]
            clock.refresh(at: Date(timeIntervalSince1970: 240))
            await settle()
            if abs(scroll.contentOffset.y - scrolledOffset) > 0.5 || Set(Counts.timestamps.values) != ["4"] {
                failures.append("\(arm ? "before" : "after"): scrolled refresh moved position or left timestamps stale")
            }
            if !arm && (Counts.lists != 0 || Counts.rows != 0) {
                failures.append("after: scrolled refresh rebuilt list or rows")
            }
            print("\(arm ? "before" : "after"): off-top refresh preserved scroll position")
        }
        print(failures.isEmpty ? "RESULT PASS" : "RESULT FAIL \(failures)")
        exit(failures.isEmpty ? 0 : 1)
    }
}
'''


def run(command, **kwargs):
    result = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if result.returncode:
        raise RuntimeError(f"{command[0]} failed ({result.returncode}):\n{result.stdout}{result.stderr}")
    if result.stderr:
        print(result.stderr, end="", file=sys.stderr)
    return result


def create_device():
    runtimes = json.loads(run(["xcrun", "simctl", "list", "runtimes", "--json"]).stdout)["runtimes"]
    for runtime in runtimes:
        if not runtime.get("isAvailable") or ".iOS-" not in runtime["identifier"]:
            continue
        phones = [d for d in runtime.get("supportedDeviceTypes", []) if d.get("productFamily") == "iPhone"]
        if phones:
            return run(["xcrun", "simctl", "create", "Corral session clock check",
                        phones[0]["identifier"], runtime["identifier"]]).stdout.strip()
    raise SystemExit("No iPhone simulator runtime is installed")


def main():
    shared = (ROOT / "Shared/UI/Sessions/SessionRowView.swift").read_text()
    clock = shared.index("extension EnvironmentValues {")
    clock_end = shared.index("/// Session row:", clock)
    label = shared.index("/// Relative time of a session row.")
    label_end = shared.index("/// Project name in project ink", label)
    fixture = FIXTURE
    if "--mutate-observation" in sys.argv[1:]:
        target = "        let legacyMinute = legacy ? clock.minute : nil"
        assert fixture.count(target) == 1
        fixture = fixture.replace(target, "        let _ = clock.date\n" + target)
    with tempfile.TemporaryDirectory(prefix="corral-ios-clock-") as directory:
        bundle = Path(directory) / "Probe.app"
        bundle.mkdir()
        source = Path(directory) / "Probe.swift"
        source.write_text("import UIKit\nimport SwiftUI\n" + shared[clock:clock_end] + shared[label:label_end] + fixture)
        (bundle / "Info.plist").write_text("""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundleIdentifier</key><string>com.caozc.corral.probe.sessionclock</string>
<key>CFBundleName</key><string>Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>UILaunchScreen</key><dict/>
</dict></plist>
""")
        sdk = run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"]).stdout.strip()
        run([
            "xcrun", "--sdk", "iphonesimulator", "swiftc", "-sdk", sdk,
            "-target", "arm64-apple-ios17.0-simulator", "-O", "-parse-as-library",
            str(source), "-o", str(bundle / "Probe"),
        ], env={**os.environ, "SDKROOT": sdk})
        run(["codesign", "--force", "-s", "-", str(bundle)])
        udid = create_device()
        try:
            run(["xcrun", "simctl", "boot", udid], timeout=120)
            run(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout=600)
            run(["xcrun", "simctl", "install", udid, str(bundle)])
            # Console output carries the assertions' verdict back to this process.
            launched = subprocess.run(
                ["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process",
                 udid, "com.caozc.corral.probe.sessionclock"],
                capture_output=True, text=True, timeout=240,
            )
            output = launched.stdout + launched.stderr
            for line in output.splitlines():
                if re.search(r"RESULT|before:|after:", line):
                    print(line.strip())
            if "RESULT PASS" not in output:
                raise SystemExit(f"iOS clock fixture failed:\n{output[-2000:]}")
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", udid], capture_output=True, timeout=60)
            subprocess.run(["xcrun", "simctl", "delete", udid], capture_output=True, timeout=60)


if __name__ == "__main__":
    main()
