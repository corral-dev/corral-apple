#!/usr/bin/env python3
"""Verify macOS appearance switching (Light <-> System <-> Dark) updates AppKit
windows and SwiftUI colorScheme atomically without split half-dark/half-light states."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
app_src = (ROOT / "macOS/CorralMacApp.swift").read_text()

# Guard against re-introducing .preferredColorScheme on macOS scenes.
modifier_start = app_src.index("private struct MacSceneAppearanceAndLocale:")
modifier_end = app_src.index("final class MacCommandCenter", modifier_start)
modifier_src = app_src[modifier_start:modifier_end]
if ".preferredColorScheme(" in modifier_src:
    raise SystemExit("FAIL: MacSceneAppearanceAndLocale must not call .preferredColorScheme(_:) on macOS")

applier_start = app_src.index("enum MacAppearanceApplier {")
applier_end = app_src.index("/// Applies appearance and locale", applier_start)
applier_src = app_src[applier_start:applier_end]

probe = """import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system, light, dark
}

#if DEBUG
enum InspectionLaunchOptions {
    static var forcedColorScheme: ColorScheme? { nil }
}
#endif

@MainActor
""" + applier_src + """
@MainActor
final class AppearanceHarnessState: ObservableObject {
    @Published var appearance: AppAppearance = .system
    var mainSidebar: ColorScheme?
    var mainDetail: ColorScheme?
    var settings: ColorScheme?
}

struct SchemeSpy: View {
    @Environment(\\.colorScheme) private var colorScheme
    let onUpdate: (ColorScheme) -> Void
    var body: some View {
        let _ = onUpdate(colorScheme)
        Text(colorScheme == .dark ? "dark" : "light")
            .onChange(of: colorScheme, initial: true) { _, next in onUpdate(next) }
    }
}

struct HarnessMainView: View {
    @ObservedObject var state: AppearanceHarnessState
    var body: some View {
        NavigationSplitView {
            List {
                SchemeSpy { state.mainSidebar = $0 }
            }
            .listStyle(.sidebar)
        } detail: {
            SchemeSpy { state.mainDetail = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: state.appearance, initial: true) { _, next in
            MacAppearanceApplier.apply(next)
        }
    }
}

struct HarnessSettingsView: View {
    @ObservedObject var state: AppearanceHarnessState
    var body: some View {
        SchemeSpy { state.settings = $0 }
            .frame(width: 240, height: 180)
            .onChange(of: state.appearance, initial: true) { _, next in
                MacAppearanceApplier.apply(next)
            }
    }
}

@main
struct ProbeMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let systemDark = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let state = AppearanceHarnessState()

        let mainWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        mainWin.contentView = NSHostingView(rootView: HarnessMainView(state: state))

        let settingsWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        settingsWin.contentView = NSHostingView(rootView: HarnessSettingsView(state: state))

        mainWin.displayIfNeeded()
        settingsWin.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let sequence: [AppAppearance] = [.system, .light, .system, .dark, .system, .light, .dark, .system]
        var failures: [String] = []
        for step in sequence {
            state.appearance = step
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            mainWin.displayIfNeeded()
            settingsWin.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))

            let expectDark: Bool = switch step {
            case .system: systemDark
            case .light: false
            case .dark: true
            }
            let expectScheme: ColorScheme = expectDark ? .dark : .light
            let mainWinDark = mainWin.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let setWinDark = settingsWin.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

            if mainWinDark != expectDark || setWinDark != expectDark
                || state.mainSidebar != expectScheme
                || state.mainDetail != expectScheme
                || state.settings != expectScheme {
                failures.append(
                    "step=\\(step.rawValue) expected=\\(expectScheme) "
                    + "mainWinDark=\\(mainWinDark) setWinDark=\\(setWinDark) "
                    + "sidebar=\\(String(describing: state.mainSidebar)) "
                    + "detail=\\(String(describing: state.mainDetail)) "
                    + "settings=\\(String(describing: state.settings))"
                )
            } else {
                print("PASS step=\\(step.rawValue) scheme=\\(expectScheme) mainWinDark=\\(mainWinDark) setWinDark=\\(setWinDark)")
            }
        }
        NSApp.appearance = nil
        if !failures.isEmpty {
            for f in failures { fputs("FAIL: \\(f)\\n", stderr) }
            exit(1)
        }
    }
}
"""

with tempfile.TemporaryDirectory(prefix="corral-appearance-test-") as directory:
    src = Path(directory) / "Probe.swift"
    binary = Path(directory) / "probe"
    src.write_text(probe)
    subprocess.run(
        ["swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
         "-parse-as-library", str(src), "-o", str(binary)],
        check=True,
    )
    subprocess.run([str(binary)], check=True, timeout=30)
