#!/usr/bin/env python3
"""Mount production MacSidebarFilters across widths/scales and verify 6-runtime fit and 2-row project packing."""
from pathlib import Path
import argparse
import json
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

session_row_text = (ROOT / "macOS/Sidebar/MacSessionRow.swift").read_text()
filter_height = next(line.strip() for line in session_row_text.splitlines() if "static let filterHeight:" in line)
sidebar_filter_height = next(line.strip() for line in session_row_text.splitlines() if "static let sidebarFilterHeight:" in line)

catalog = json.loads((ROOT / "Shared/Resources/Localizable.xcstrings").read_text())["strings"]


def write_strings_file(dest: Path, lang: str) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    lines = []
    for key, entry in catalog.items():
        val = entry.get("localizations", {}).get(lang, {}).get("stringUnit", {}).get("value")
        if val is not None:
            escaped_key = key.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
            escaped_val = val.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
            lines.append(f'"{escaped_key}" = "{escaped_val}";')
    dest.write_text("\n".join(lines) + "\n", encoding="utf-8")


PROBE_SWIFT = f'''
import AppKit
import SwiftUI

enum WireProtocol {{
    static let mRuntimesList = "runtimes.list"
    static let mProjectsList = "projects.list"
}}

enum SessionListStore {{
    enum Section {{
        case waiting([SessionSummary])
        case pinned([SessionSummary])
        case today([SessionSummary])
        case yesterday([SessionSummary])
        case earlier([SessionSummary])
        case smartStagingNew([SessionSummary])
        case smartPinnedActive([SessionSummary])
        case smartGroup(id: String, name: String, desc: String?, sessions: [SessionSummary])
        case smartFallback([SessionSummary])
        var sessions: [SessionSummary] {{ [] }}
    }}
}}

enum MacSidebarMetrics {{
    {filter_height}
    {sidebar_filter_height}
}}

struct RuntimeBoundsMarker: NSViewRepresentable {{
    static var views: [String: NSView] = [:]
    let id: String
    func makeNSView(context: Context) -> NSView {{
        let v = NSView()
        Self.views[id] = v
        return v
    }}
    func updateNSView(_ v: NSView, context: Context) {{
        Self.views[id] = v
    }}
}}

private struct FilterHostView: View {{
    let sessions: [SessionSummary]
    var hostRuntimes = RuntimeEntry.activeIDs.sorted().map {{ RuntimeEntry(id: $0, name: nil, available: true) }}
    @State var quickFilter: SessionQuickFilter
    @State var runtimes: Set<SessionRuntimeFilter>
    @State var projects: Set<SessionProjectFilter>
    @State var smartEnabled: Bool
    var smartAvailable = false
    let sidebarWidth: CGFloat
    let scale: CGFloat
    let onMeasure: (CGFloat) -> Void

    init(
        sessions: [SessionSummary],
        hostRuntimes: [RuntimeEntry] = RuntimeEntry.activeIDs.sorted().map {{ RuntimeEntry(id: $0, name: nil, available: true) }},
        quickFilter: SessionQuickFilter,
        runtimes: Set<SessionRuntimeFilter>,
        projects: Set<SessionProjectFilter>,
        smartAvailable: Bool = false,
        smartEnabled: Bool = false,
        sidebarWidth: CGFloat,
        scale: CGFloat,
        onMeasure: @escaping (CGFloat) -> Void
    ) {{
        self.sessions = sessions
        self.hostRuntimes = hostRuntimes
        self._quickFilter = State(initialValue: quickFilter)
        self._runtimes = State(initialValue: runtimes)
        self._projects = State(initialValue: projects)
        self.smartAvailable = smartAvailable
        self._smartEnabled = State(initialValue: smartEnabled)
        self.sidebarWidth = sidebarWidth
        self.scale = scale
        self.onMeasure = onMeasure
    }}

    var body: some View {{
        MacSidebarFilters(
            sessions: sessions,
            quickFilter: $quickFilter,
            runtimes: $runtimes,
            projects: $projects,
            hostRuntimes: hostRuntimes,
            smartAvailable: smartAvailable,
            smartEnabled: $smartEnabled
        )
        .interfacePadding(.horizontal, Space.md)
        .interfacePadding(.vertical, 6)
        .frame(width: sidebarWidth, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {{ $0.size.height }} action: {{ totalH in
            onMeasure(totalH)
        }}
        .environment(\\.interfaceScale, scale)
        .environment(\\.controlActiveState, .key)
    }}
}}

@Observable
final class ResizeProbeModel {{
    var width: CGFloat = 260
    var scale: CGFloat = 1.0
    var sessions: [SessionSummary] = []
    var projects: Set<SessionProjectFilter> = []
}}

private struct ResizeHostView: View {{
    var model: ResizeProbeModel
    @State var quickFilter: SessionQuickFilter = .all
    @State var runtimes: Set<SessionRuntimeFilter> = []
    @State var smartEnabled = true

    var body: some View {{
        MacSidebarFilters(
            sessions: model.sessions,
            quickFilter: $quickFilter,
            runtimes: $runtimes,
            projects: Binding(get: {{ model.projects }}, set: {{ model.projects = $0 }}),
            hostRuntimes: RuntimeEntry.activeIDs.sorted().map {{ RuntimeEntry(id: $0, name: nil, available: true) }},
            smartAvailable: true,
            smartEnabled: $smartEnabled
        )
        .interfacePadding(.horizontal, Space.md)
        .interfacePadding(.vertical, 6)
        .frame(width: model.width, alignment: .leading)
        .environment(\\.interfaceScale, model.scale)
        .environment(\\.controlActiveState, .key)
    }}
}}

private func findScrollViews(in view: NSView) -> [NSScrollView] {{
    var result: [NSScrollView] = []
    if let sv = view as? NSScrollView {{ result.append(sv) }}
    for sub in view.subviews {{ result.append(contentsOf: findScrollViews(in: sub)) }}
    return result
}}

private func groupRows(_ frames: [CGRect?]) -> (rows: [[(index: Int, frame: CGRect)]], moreFrame: CGRect?, moreRowIdx: Int?) {{
    guard !frames.isEmpty else {{ return ([], nil, nil) }}
    let moreIndex = frames.count - 1
    let moreFrame = frames[moreIndex]
    var rowYs: [CGFloat] = []
    func rowBucket(for y: CGFloat) -> Int {{
        for (i, existingY) in rowYs.enumerated() where abs(existingY - y) <= 6.0 {{
            return i
        }}
        rowYs.append(y)
        return rowYs.count - 1
    }}
    var active: [(index: Int, frame: CGRect)] = []
    for (idx, maybeFrame) in frames.enumerated() {{
        guard let f = maybeFrame, f.width > 0.1 else {{ continue }}
        active.append((index: idx, frame: f))
    }}
    let sortedYs = Array(Set(active.map {{ Int(($0.frame.minY / 6.0).rounded()) }})).sorted()
    var rows: [[(index: Int, frame: CGRect)]] = Array(repeating: [], count: sortedYs.count)
    var moreRowIdx: Int?
    for item in active {{
        let key = Int((item.frame.minY / 6.0).rounded())
        guard let r = sortedYs.firstIndex(of: key) else {{ continue }}
        if item.index == moreIndex {{
            moreRowIdx = r
        }} else {{
            rows[r].append(item)
        }}
    }}
    _ = rowBucket
    return (rows, moreFrame, moreRowIdx)
}}

private func checkFlowInvariants(
    label: String,
    available: CGFloat,
    frames: [CGRect?],
    maxRows: Int = 2,
    failures: inout [String]
) {{
    let (rows, moreFrame, moreRowIdx) = groupRows(frames)
    if rows.count > maxRows {{
        failures.append("\\(label): rowCount=\\(rows.count) exceeds maxRows=\\(maxRows)")
    }}
    guard let mf = moreFrame, let mr = moreRowIdx else {{
        failures.append("\\(label): missing trailing More frame")
        return
    }}
    if mr > 0 && rows[mr].isEmpty {{
        failures.append("\\(label): More is orphaned alone on row \\(mr) (avail=\\(available), more=\\(mf))")
    }}
    if mf.maxX > available + 0.75 {{
        failures.append("\\(label): More overflows right edge \\(mf.maxX) > \\(available)")
    }}
    for (r, items) in rows.enumerated() {{
        let ordered = items.sorted {{ $0.frame.minX < $1.frame.minX }}
        for pair in zip(ordered, ordered.dropFirst()) {{
            if pair.0.frame.maxX > pair.1.frame.minX + 0.5 {{
                failures.append("\\(label): row \\(r) overlap \\(pair.0.frame) vs \\(pair.1.frame)")
            }}
        }}
        if r == mr, let last = ordered.last, last.frame.maxX > mf.minX + 0.5 {{
            failures.append("\\(label): row \\(r) last chip \\(last.frame) overlaps More \\(mf)")
        }}
        if let last = ordered.last, last.frame.maxX > available + 0.75 {{
            failures.append("\\(label): row \\(r) chip overflows right edge \\(last.frame.maxX) > \\(available)")
        }}
    }}
}}

@main
struct Probe {{
    static func main() throws {{
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        let sessions: [SessionSummary] = [
            SessionSummary(key: "claude:1", runtime: "claude", cwd: "/tmp/NeatMark", attention: .waiting, marker: "waiting", needsAttention: true),
            SessionSummary(key: "codex:1", runtime: "codex", cwd: "/tmp/Forenote", attention: .working, marker: "working", needsAttention: true),
            SessionSummary(key: "opencode:1", runtime: "opencode", cwd: "/tmp/LanVNC", attention: .unread, marker: "unread", needsAttention: true),
            SessionSummary(key: "cursor:1", runtime: "cursor", cwd: "/tmp/Codes", needsAttention: false),
            SessionSummary(key: "pi:1", runtime: "pi", cwd: "/tmp/Corral", needsAttention: true),
            SessionSummary(key: "antigravity:1", runtime: "antigravity", cwd: "/tmp/LanVNC", attention: .working, marker: "working", needsAttention: true),
        ] + (0..<18).map {{ i in
            SessionSummary(key: "claude:extra\\(i)", runtime: "claude", cwd: "/tmp/ProjectExtraLongName\\(i)", attention: .waiting, marker: "waiting", needsAttention: true)
        }}

        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 480, height: 180),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {{ window.close() }}

        func pump(_ host: NSView, _ count: Int = 15) {{
            for _ in 0..<count {{
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                host.layoutSubtreeIfNeeded()
            }}
        }}

        struct Case {{
            let name: String
            let width: CGFloat
            let scale: CGFloat
            let quick: SessionQuickFilter
            let runtimes: Set<SessionRuntimeFilter>
            let expectEdgeFill: Bool
            let expectFits: Bool
        }}

        let cases: [Case] = [
            Case(name: "min-260-unfiltered-100", width: 260, scale: 1.0, quick: .all, runtimes: [], expectEdgeFill: true, expectFits: true),
            Case(name: "min-260-active-all6-100", width: 260, scale: 1.0, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: true, expectFits: true),
            Case(name: "live-272-focus-antigravity-100", width: 272, scale: 1.0, quick: .attention, runtimes: [.antigravity], expectEdgeFill: true, expectFits: true),
            Case(name: "ideal-310-active-all6-100", width: 310, scale: 1.0, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: true, expectFits: true),
            Case(name: "wide-360-active-all6-100", width: 360, scale: 1.0, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: true, expectFits: true),
            Case(name: "max-440-active-all6-100", width: 440, scale: 1.0, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: false, expectFits: true),
            Case(name: "ideal-465-active-all6-150", width: 465, scale: 1.5, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: true, expectFits: true),
            Case(name: "ideal-248-active-all6-80", width: 248, scale: 0.8, quick: .active, runtimes: Set(SessionRuntimeFilter.ordered.filter {{ $0 != .all }}), expectEdgeFill: false, expectFits: false),
        ]

        var results: [[String: Any]] = []
        var failures: [String] = []
        var unselectedWidths: [String: CGFloat] = [:]
        var selectedWidths: [String: CGFloat] = [:]
        var runtimeGapsByCase: [String: CGFloat] = [:]

        for c in cases {{
            RuntimeBoundsMarker.views = [:]
            var measuredHeight: CGFloat = 0
            window.setContentSize(NSSize(width: c.width + 20, height: 180))
            let host = NSHostingView(rootView: FilterHostView(
                sessions: sessions,
                quickFilter: c.quick,
                runtimes: c.runtimes,
                projects: [],
                sidebarWidth: c.width,
                scale: c.scale
            ) {{ totalH in measuredHeight = totalH }})
            window.contentView = host
            window.orderBack(nil)
            pump(host)

            let scrollViews = findScrollViews(in: host)
            guard let row1 = scrollViews.first,
                  let doc = row1.documentView else {{
                failures.append("\\(c.name): missing row1 NSScrollView")
                continue
            }}
            let contentWidth = doc.frame.width
            let viewportWidth = row1.contentView.bounds.width
            let fits = contentWidth <= viewportWidth + 0.5
            if c.expectFits && !fits {{
                failures.append("\\(c.name): row1 overflows content=\\(contentWidth) > viewport=\\(viewportWidth)")
            }}
            if c.scale == 1.0 && measuredHeight > 108.0 {{
                failures.append("\\(c.name): height=\\(measuredHeight) exceeds 108pt")
            }}
            let mounted = RuntimeBoundsMarker.views.filter {{ $0.value.window === window }}
            if mounted.count != 6 {{
                failures.append("\\(c.name): expected 6 runtime bounds markers, got \\(mounted.count)")
            }}
            for (id, view) in mounted {{
                let w = view.bounds.width
                if c.name == "min-260-unfiltered-100" {{
                    unselectedWidths[id] = w
                }} else if c.name == "min-260-active-all6-100" {{
                    selectedWidths[id] = w
                }}
            }}
            let orderedFrames = mounted.values
                .map {{ $0.convert($0.bounds, to: row1.contentView) }}
                .sorted {{ $0.minX < $1.minX }}
            let gaps = zip(orderedFrames, orderedFrames.dropFirst()).map {{ $1.minX - $0.maxX }}
            let widths = orderedFrames.map(\\.width)
            let avgGap = gaps.isEmpty ? 0 : gaps.reduce(0, +) / CGFloat(gaps.count)
            let avgWidth = widths.isEmpty ? 0 : widths.reduce(0, +) / CGFloat(widths.count)
            let trailingGap = orderedFrames.last.map {{ viewportWidth - $0.maxX }} ?? viewportWidth
            if let maxG = gaps.max(), let minG = gaps.min(), maxG - minG > 1.5 {{
                failures.append("\\(c.name): unequal runtime gaps \\(gaps)")
            }}
            if let maxW = widths.max(), let minW = widths.min(), maxW - minW > 1.5 {{
                failures.append("\\(c.name): unequal runtime button widths \\(widths)")
            }}
            if avgWidth < 23.0 * c.scale - 0.5 || avgWidth > 42.0 * c.scale + 0.5 {{
                failures.append("\\(c.name): runtime button width \\(avgWidth) outside bounds [\\(23.0 * c.scale), \\(42.0 * c.scale)]")
            }}
            if c.expectEdgeFill && abs(trailingGap) > 2.5 {{
                failures.append("\\(c.name): trailing edge gap \\(trailingGap) exceeds 2.5pt (not edge-aligned)")
            }}
            runtimeGapsByCase[c.name] = avgWidth
            results.append([
                "name": c.name,
                "sidebarWidth": c.width,
                "scale": c.scale,
                "row1ContentWidth": contentWidth,
                "row1ViewportWidth": viewportWidth,
                "avgRuntimeGap": avgGap,
                "avgRuntimeWidth": avgWidth,
                "trailingGap": trailingGap,
                "fits": fits,
                "totalHeight": measuredHeight,
                "runtimeCount": mounted.count,
            ])
        }}

        if let minW = runtimeGapsByCase["live-272-focus-antigravity-100"],
           let idealW = runtimeGapsByCase["ideal-310-active-all6-100"],
           let wideW = runtimeGapsByCase["wide-360-active-all6-100"],
           let maxW = runtimeGapsByCase["max-440-active-all6-100"] {{
            if !(idealW > minW + 5.0 && wideW > idealW + 6.0 && maxW >= 41.5 && maxW <= 42.5) {{
                failures.append("Adaptive bounded width failed: live272=\\(minW) ideal310=\\(idealW) wide360=\\(wideW) max440=\\(maxW)")
            }}
        }}

        for (id, uw) in unselectedWidths {{
            if let sw = selectedWidths[id], abs(uw - sw) > 0.5 {{
                failures.append("Runtime \\(id) shifted width on selection: unselected=\\(uw) selected=\\(sw)")
            }}
        }}

        // Dynamic filtering: uninstalled runtime with 0 sessions hides; empty host shows 0 runtime buttons.
        RuntimeBoundsMarker.views = [:]
        let fiveSessions = sessions.filter {{ $0.runtime != "antigravity" }}
        let fiveHostRuntimes = [
            RuntimeEntry(id: "claude", name: "Claude", available: true),
            RuntimeEntry(id: "codex", name: "Codex", available: true),
            RuntimeEntry(id: "opencode", name: "OpenCode", available: true),
            RuntimeEntry(id: "cursor", name: "Cursor", available: true),
            RuntimeEntry(id: "pi", name: "Pi", available: true),
            RuntimeEntry(id: "antigravity", name: "Antigravity", available: false),
        ]
        window.setContentSize(NSSize(width: 330, height: 180))
        let fiveHost = NSHostingView(rootView: FilterHostView(
            sessions: fiveSessions,
            hostRuntimes: fiveHostRuntimes,
            quickFilter: .all,
            runtimes: [],
            projects: [],
            sidebarWidth: 310,
            scale: 1.0
        ) {{ _ in }})
        window.contentView = fiveHost
        pump(fiveHost, 10)
        let fiveMounted = RuntimeBoundsMarker.views.filter {{ $0.value.window === window }}
        if fiveMounted.count != 5 || fiveMounted["antigravity"] != nil {{
            failures.append("Expected 5 runtimes without antigravity, got \\(Array(fiveMounted.keys).sorted())")
        }}

        RuntimeBoundsMarker.views = [:]
        let zeroHost = NSHostingView(rootView: FilterHostView(
            sessions: [],
            hostRuntimes: [],
            quickFilter: .all,
            runtimes: [],
            projects: [],
            sidebarWidth: 310,
            scale: 1.0
        ) {{ _ in }})
        window.contentView = zeroHost
        pump(zeroHost, 10)
        let zeroMounted = RuntimeBoundsMarker.views.filter {{ $0.value.window === window }}
        if !zeroMounted.isEmpty {{
            failures.append("Expected 0 runtimes for empty host, got \\(Array(zeroMounted.keys))")
        }}

        // MARK: - Project Quick-Filter Packing Regressions
        var projectCaseCount = 0
        let sweepWidths: [CGFloat] = [260, 280, 300, 310, 320, 340, 360, 380, 390, 400, 420]
        let sweepScales: [CGFloat] = [0.8, 1.0, 1.5]

        let only3Sessions = [
            SessionSummary(key: "claude:o1", runtime: "claude", cwd: "/fixture/Bookshelf", mtime: 300, needsAttention: true),
            SessionSummary(key: "claude:o2", runtime: "claude", cwd: "/fixture/Corral", mtime: 200, needsAttention: true),
            SessionSummary(key: "claude:o3", runtime: "claude", cwd: "/tmp/coco-e2e-1wt-12345", mtime: 100, needsAttention: true),
        ]

        // 1) Exact screenshot repro (`only3`) across widths and scales
        for scale in sweepScales {{
            for w in sweepWidths {{
                let scaledW = w * scale
                var lastAvail: CGFloat = 0
                var lastFrames: [CGRect?] = []
                FlowProbeSpy.onLayout = {{ avail, frames in
                    lastAvail = avail
                    lastFrames = frames
                }}
                window.setContentSize(NSSize(width: scaledW + 20, height: 180))
                let host = NSHostingView(rootView: FilterHostView(
                    sessions: only3Sessions,
                    quickFilter: .all,
                    runtimes: [],
                    projects: [],
                    smartAvailable: true,
                    smartEnabled: true,
                    sidebarWidth: scaledW,
                    scale: scale
                ) {{ _ in }})
                window.contentView = host
                window.orderBack(nil)
                pump(host, 12)
                let tag = "only3-w\\(Int(w))-s\\(scale)"
                checkFlowInvariants(label: tag, available: lastAvail, frames: lastFrames, failures: &failures)
                if scale == 1.0 && w >= 340 && w <= 390 {{
                    let (rows, _, _) = groupRows(lastFrames)
                    if rows.count != 1 {{
                        failures.append("\\(tag): expected all 3 chips + More on 1 single row, got \\(rows.count) rows")
                    }}
                }}
                projectCaseCount += 1
            }}
        }}

        // 2) Short-chip fallback: `More` must never be orphaned alone on row 2
        let short5Sessions = ["Alpha", "Beta", "Gamma", "Delta", "Echo"].enumerated().map {{ i, name in
            SessionSummary(key: "claude:s\\(i)", runtime: "claude", cwd: "/tmp/\\(name)", mtime: Double(500 - i), needsAttention: true)
        }}
        for w in sweepWidths {{
            var lastAvail: CGFloat = 0
            var lastFrames: [CGRect?] = []
            FlowProbeSpy.onLayout = {{ avail, frames in
                lastAvail = avail
                lastFrames = frames
            }}
            window.setContentSize(NSSize(width: w + 20, height: 180))
            let host = NSHostingView(rootView: FilterHostView(
                sessions: short5Sessions,
                quickFilter: .all,
                runtimes: [],
                projects: [],
                smartAvailable: true,
                smartEnabled: true,
                sidebarWidth: w,
                scale: 1.0
            ) {{ _ in }})
            window.contentView = host
            window.orderBack(nil)
            pump(host, 12)
            checkFlowInvariants(label: "short5-w\\(Int(w))", available: lastAvail, frames: lastFrames, failures: &failures)
            projectCaseCount += 1
        }}

        // 3) Narrow sidebar + long selected project in summaryLabel
        let longSelected = SessionProjectFilter.project(path: sessions.last!.cwd)
        for w in [CGFloat(260), 272, 280] {{
            var lastAvail: CGFloat = 0
            var lastFrames: [CGRect?] = []
            FlowProbeSpy.onLayout = {{ avail, frames in
                lastAvail = avail
                lastFrames = frames
            }}
            window.setContentSize(NSSize(width: w + 20, height: 180))
            let host = NSHostingView(rootView: FilterHostView(
                sessions: sessions,
                quickFilter: .all,
                runtimes: [],
                projects: [longSelected],
                smartAvailable: true,
                smartEnabled: true,
                sidebarWidth: w,
                scale: 1.0
            ) {{ _ in }})
            window.contentView = host
            window.orderBack(nil)
            pump(host, 12)
            let tag = "narrow-long-summary-w\\(Int(w))"
            checkFlowInvariants(label: tag, available: lastAvail, frames: lastFrames, failures: &failures)
            let (rows, _, mr) = groupRows(lastFrames)
            if let mr, mr == 1, rows[mr].isEmpty {{
                failures.append("\\(tag): row 2 has 0 project chips beside long summary pill")
            }}
            projectCaseCount += 1
        }}

        // 4) Live resize sequence (260 -> 320 -> 390 -> 260) keeps <= 2 rows on EVERY pass
        do {{
            var everyPassFailures: [String] = []
            var lastAvail: CGFloat = 0
            var lastFrames: [CGRect?] = []
            var passCount = 0
            FlowProbeSpy.onLayout = {{ avail, frames in
                passCount += 1
                lastAvail = avail
                lastFrames = frames
                let (rows, _, moreRowIdx) = groupRows(frames)
                if rows.count > 2 {{
                    everyPassFailures.append("resize pass \\(passCount) avail=\\(avail): rowCount=\\(rows.count) > 2")
                }}
                if let mr = moreRowIdx, mr > 0 && rows[mr].isEmpty {{
                    everyPassFailures.append("resize pass \\(passCount) avail=\\(avail): More orphaned on row \\(mr)")
                }}
            }}
            let model = ResizeProbeModel()
            model.sessions = sessions
            model.width = 260
            window.setContentSize(NSSize(width: 440, height: 180))
            let host = NSHostingView(rootView: ResizeHostView(model: model))
            window.contentView = host
            window.orderBack(nil)
            pump(host, 12)
            for nextW in [CGFloat(320), 390, 260] {{
                model.width = nextW
                pump(host, 12)
                checkFlowInvariants(label: "resize-settled-\\(Int(nextW))", available: lastAvail, frames: lastFrames, failures: &failures)
                projectCaseCount += 1
            }}
            failures.append(contentsOf: everyPassFailures.prefix(5))
        }}

        // 5) Project chip selection width stability (<= 1.0 pt shift) across scales
        for scale in sweepScales {{
            var widthsBySelection: [[CGFloat]] = []
            for isSelected in [false, true] {{
                var lastFrames: [CGRect?] = []
                FlowProbeSpy.onLayout = {{ _, frames in lastFrames = frames }}
                let selected: Set<SessionProjectFilter> = isSelected ? [.project(path: only3Sessions[0].cwd), .project(path: only3Sessions[1].cwd)] : []
                let scaledW = 520 * scale
                window.setContentSize(NSSize(width: scaledW + 20, height: 180))
                let host = NSHostingView(rootView: FilterHostView(
                    sessions: only3Sessions,
                    quickFilter: .all,
                    runtimes: [],
                    projects: selected,
                    smartAvailable: true,
                    smartEnabled: true,
                    sidebarWidth: scaledW,
                    scale: scale
                ) {{ _ in }})
                window.contentView = host
                window.orderBack(nil)
                pump(host, 10)
                let widths = lastFrames.prefix(2).compactMap {{ $0?.width }}
                widthsBySelection.append(widths)
            }}
            if widthsBySelection.count == 2 && widthsBySelection[0].count == 2 && widthsBySelection[1].count == 2 {{
                for idx in 0..<2 {{
                    let delta = abs(widthsBySelection[0][idx] - widthsBySelection[1][idx])
                    if delta > 1.0 {{
                        failures.append("project-chip-\\(idx)-scale-\\(scale): selection shifted width by \\(delta)pt (unselected=\\(widthsBySelection[0][idx]), selected=\\(widthsBySelection[1][idx]))")
                    }}
                }}
            }} else {{
                failures.append("project-chip-scale-\\(scale): failed to measure chip widths \\(widthsBySelection)")
            }}
            projectCaseCount += 1
        }}

        // 6) Pure planner unit assertions (empty, single oversized chip, water-filling untouched short chip)
        do {{
            let emptyPlan = MacSidebarProjectPacking.plan(
                chipWidths: [], moreWidth: 68, availableWidth: 300, maxRows: 2, horizontalSpacing: 2, minCompressedChipWidth: 64
            )
            if emptyPlan.fittedCount != 0 || emptyPlan.rows.count != 1 {{
                failures.append("planner-empty: unexpected \\(emptyPlan)")
            }}
            let wfPlan = MacSidebarProjectPacking.plan(
                chipWidths: [120, 58.5, 120], moreWidth: 68, availableWidth: 316, maxRows: 2, horizontalSpacing: 2, minCompressedChipWidth: 64
            )
            if wfPlan.rows.count != 1 || wfPlan.fittedCount != 3 {{
                failures.append("planner-waterfill: expected 1 row with 3 chips, got \\(wfPlan)")
            }} else if abs(wfPlan.rows[0][1].width - 58.5) > 0.01 {{
                failures.append("planner-waterfill: short chip Corral should stay 58.5, got \\(wfPlan.rows[0][1].width)")
            }} else if abs(wfPlan.rows[0][0].width - wfPlan.rows[0][2].width) > 0.01 {{
                failures.append("planner-waterfill: equal long chips should trim equally, got \\(wfPlan.rows[0])")
            }}
            let shortFallback = MacSidebarProjectPacking.plan(
                chipWidths: [55, 55, 55, 55, 55], moreWidth: 68, availableWidth: 316, maxRows: 2, horizontalSpacing: 2, minCompressedChipWidth: 64
            )
            if shortFallback.rows.count != 2 || shortFallback.rows[1].isEmpty || shortFallback.fittedCount != 5 {{
                failures.append("planner-short-fallback: expected 2 rows with companion on row 2, got \\(shortFallback)")
            }}
        }}

        let report: [String: Any] = [
            "results": results,
            "projectCases": projectCaseCount,
            "failures": failures,
            "passed": failures.isEmpty && results.count == cases.count,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        if !failures.isEmpty || results.count != cases.count {{
            exit(1)
        }}
    }}
}}
'''


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="corral-sidebar-filters-") as directory:
        tmp = Path(directory)
        app_dir = tmp / "Probe.app/Contents"
        macos_dir = app_dir / "MacOS"
        res_dir = app_dir / "Resources"
        macos_dir.mkdir(parents=True)
        (app_dir / "Info.plist").write_text(r"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.x0c.corral.probe</string>
<key>CFBundleExecutable</key><string>probe</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
</dict></plist>
""")
        write_strings_file(res_dir / "en.lproj/Localizable.strings", "en")
        write_strings_file(res_dir / "zh-Hans.lproj/Localizable.strings", "zh-Hans")

        filters_copy = tmp / "MacSidebarFilters.swift"
        filters_src = (ROOT / "macOS/Sidebar/MacSidebarFilters.swift").read_text()
        target_line = '.accessibilityIdentifier("corral.filter.runtime." + runtime.rawValue)'
        assert target_line in filters_src
        filters_src = filters_src.replace(
            target_line,
            target_line + '\n                    .background(RuntimeBoundsMarker(id: runtime.rawValue))'
        )
        spy_decl = "enum FlowProbeSpy { nonisolated(unsafe) static var onLayout: ((CGFloat, [CGRect?]) -> Void)? }\n"
        flow_marker = "return (CGSize(width: available, height: totalHeight), frames)"
        assert flow_marker in filters_src
        filters_src = spy_decl + filters_src.replace(
            flow_marker,
            "FlowProbeSpy.onLayout?(available, frames)\n        " + flow_marker
        )
        filters_copy.write_text(filters_src)

        probe_file = tmp / "Probe.swift"
        probe_file.write_text(PROBE_SWIFT)
        sources = [
            ROOT / "Shared/Core/Models/RemoteDecoding.swift",
            ROOT / "Shared/Core/Models/SessionSummaryModels.swift",
            ROOT / "Shared/Core/Models/SmartListModels.swift",
            ROOT / "Shared/Core/Models/CorralID.swift",
            ROOT / "Shared/Core/Models/DesktopLayoutModels.swift",
            ROOT / "Shared/Core/Conversation/HostPasteAttachment.swift",
            ROOT / "Shared/Core/Conversation/ChatImageReference.swift",
            ROOT / "Shared/Core/Presentation/SessionPresentation.swift",
            ROOT / "Shared/Core/Presentation/SessionListFiltering.swift",
            ROOT / "Shared/Core/Presentation/SessionQuickFilter.swift",
            ROOT / "Shared/Core/Store/NewSessionOptions.swift",
            ROOT / "Shared/Core/Store/RuntimeCatalog.swift",
            ROOT / "Shared/UI/Design/InterfaceScale.swift",
            ROOT / "Shared/UI/Design/Space.swift",
            ROOT / "Shared/UI/Design/Palette.swift",
            ROOT / "Shared/UI/Platform/PlatformSupport.swift",
            ROOT / "Shared/UI/Platform/InspectionLaunchOptions.swift",
            ROOT / "Shared/UI/Sessions/AdaptiveFilterRowLayout.swift",
            ROOT / "Shared/UI/Sessions/ProjectFilterSummaryLabel.swift",
            ROOT / "Shared/UI/Sessions/NewSessionPickers.swift",
            filters_copy,
            probe_file,
        ]
        binary = macos_dir / "probe"
        subprocess.run([
            "swiftc", "-D", "DEBUG", "-swift-version", "6", "-default-isolation", "MainActor",
            "-parse-as-library", *map(str, sources), "-o", str(binary),
        ], check=True)
        subprocess.run([str(binary), "-AppleLanguages", "(en)"], check=True, timeout=60)
        subprocess.run([str(binary), "-AppleLanguages", "(zh-Hans)"], check=True, timeout=60)


if __name__ == "__main__":
    main()
