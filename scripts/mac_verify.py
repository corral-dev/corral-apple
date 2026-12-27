#!/usr/bin/env python3
"""Unified non-interfering real-path UI verification runner for CorralMac Debug builds.

Launches Debug Corral.app in the background (`open -n -g`, never steals focus),
triggers a deterministic `#if DEBUG` inspection scenario, validates the written
JSON geometry/behavioral assertions, reports fresh PNG capture paths, and cleanly
terminates only the Debug PID spawned by this run.
"""

import argparse
import glob
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def find_newest_debug_app() -> Path:
    candidates = sorted(
        ROOT.glob(".derivedData*/Build/Products/Debug/Corral.app"),
        key=lambda p: (p / "Contents/MacOS/Corral").stat().st_mtime if (p / "Contents/MacOS/Corral").is_file() else 0,
        reverse=True,
    )
    if candidates:
        return candidates[0]
    return ROOT / ".derivedData-mac/Build/Products/Debug/Corral.app"


def _check_geometry_dict(geom, label, errors):
    if not isinstance(geom, dict):
        errors.append(f"{label}: missing geometry dict")
        return
    if geom.get("missingPane"):
        errors.append(f"{label}: missingPane=true")
    if geom.get("blank") is True:
        errors.append(f"{label}: blank viewport detected")
    for key in ("overflowRows", "emptyGlyphRows", "wrongMessageRanges", "overlappingRows"):
        val = geom.get(key)
        if isinstance(val, int) and val > 0:
            errors.append(f"{label}: {key}={val}")


def validate_cold_chat(data, _ctx):
    errors = []
    if not isinstance(data, list) or not data:
        return ["cold-chat report is empty or not a list"], []
    for i, item in enumerate(data):
        tag = f"case[{i}](w={item.get('width')},s={item.get('scale')},n={item.get('retainedItems')})"
        _check_geometry_dict(item, f"{tag}.initial", errors)
        if not item.get("earlierRowsRevealed"):
            errors.append(f"{tag}: earlierRowsRevealed is false")
        if "earlierGeometry" in item:
            _check_geometry_dict(item["earlierGeometry"], f"{tag}.earlier", errors)
        if "finalHistoryGeometry" in item:
            _check_geometry_dict(item["finalHistoryGeometry"], f"{tag}.finalHistory", errors)
        if "consecutiveEarlierLoads" in item and (item.get("consecutiveEarlierLoads") or 0) < 1:
            errors.append(f"{tag}: consecutiveEarlierLoads={item.get('consecutiveEarlierLoads')}")
    pngs = sorted(glob.glob("/tmp/corral-history-*.png"))
    return errors, pngs


def validate_rendering(data, _ctx):
    errors = []
    if not isinstance(data, list) or not data:
        return ["session-switch report is empty or not a list"], []
    for i, rec in enumerate(data):
        tag = f"rec[{i}](p={rec.get('panes')},c={rec.get('cycle')},k={rec.get('switchKind')})"
        if not rec.get("visible"):
            errors.append(f"{tag}: visible=false")
        for key in ("rendering", "settledRendering"):
            for j, geom in enumerate(rec.get(key) or []):
                _check_geometry_dict(geom, f"{tag}.{key}[{j}]", errors)
        for j, sweep in enumerate(rec.get("fastScroll") or []):
            bad = sweep.get("bad") or []
            if bad:
                errors.append(f"{tag}.fastScroll[{j}]: {len(bad)} bad frames")
    pngs = sorted(glob.glob("/tmp/corral-render-hold-*.png") + glob.glob("/tmp/corral-fastscroll-*.png"))
    return errors, pngs


def validate_chat_media(data, _ctx):
    errors = []
    if not isinstance(data, dict):
        return ["chat-media report is not an object"], []
    if (data.get("attachments") or 0) < 1:
        errors.append(f"attachments={data.get('attachments')}")
    if not data.get("sourceCopy"):
        errors.append("sourceCopy=false")
    if not data.get("adjacentText"):
        errors.append("adjacentText=false")
    return errors, []


def validate_generic_dict(data, _ctx):
    errors = []
    if not isinstance(data, (dict, list)) or not data:
        return ["report is empty"], []
    if isinstance(data, dict):
        if data.get("error"):
            errors.append(f"error={data.get('error')}")
        if data.get("passed") is False:
            errors.append("passed=false")
    return errors, []


def validate_media_cancel(data, _ctx):
    errors = []
    if not isinstance(data, dict):
        return ["media-cancel report is not an object"], []
    for key in ("cancelledBeforeReady", "activeBeforeCancellation", "revisitedSameSource", "unpairedCacheRemoved"):
        if not data.get(key):
            errors.append(f"{key}={data.get(key)}")
    return errors, []


SCENARIOS = {
    "cold-chat": {
        "description": "Long chat rendering + 3x upward loadEarlier history prepends across widths/scales (requires an open pane; catches blank/clipping/overlap)",
        "args": ["-CorralInspectColdChat", "-CorralInspectShortChat"],
        "report": "/tmp/corral-cold-chat.json",
        "stale_globs": ["/tmp/corral-history-*.png"],
        "timeout": 45,
        "validator": validate_cold_chat,
    },
    "rendering": {
        "description": "Live 1/2/4-pane session switching + zoom/resize + fast-scroll geometry & snapshot audit (requires connected host)",
        "args": [
            "-CorralInspectSessionSwitch",
            "-CorralInspectRendering",
            "-CorralInspectFastScroll",
            "-CorralInspectRenderingSnapshots",
        ],
        "report": "/tmp/corral-mac-session-switch.json",
        "stale_globs": ["/tmp/corral-render-hold-*.png", "/tmp/corral-fastscroll-*.png"],
        "timeout": 90,
        "validator": validate_rendering,
    },
    "chat-media": {
        "description": "Mermaid/PlantUML/table/native-text rendering + source-copy verification in a real ChatView window (self-contained, no host needed)",
        "args": ["-CorralInspectChatMedia"],
        "env_report": "CORRAL_MEDIA_REPORT",
        "report": "/tmp/corral-chat-media-report.json",
        "stale_globs": [],
        "timeout": 30,
        "validator": validate_chat_media,
    },
    "media-cancel": {
        "description": "Diagram render cancellation on leave + re-render on revisit (self-contained, no host needed)",
        "args": ["-CorralInspectChatMedia", "-CorralInspectMediaCancellation"],
        "env_report": "CORRAL_MEDIA_REPORT",
        "report": "/tmp/corral-media-cancel-report.json",
        "stale_globs": [],
        "timeout": 30,
        "validator": validate_media_cancel,
    },
    "sidebar-selection": {
        "description": "Headless SwiftUI List + NativeSidebarSelection regression gate (unselected-row emphasis suppression, batch selection, activation clicks; self-contained)",
        "script": ROOT / "scripts/test_mac_sidebar_selection.py",
        "timeout": 45,
    },
    "sidebar-switches": {
        "description": "Real sidebar section/session switching without pointer or focus interference (requires connected host)",
        "args": ["-CorralInspectSidebarSwitches"],
        "report": "/tmp/corral-sidebar-switches.json",
        "stale_globs": [],
        "timeout": 45,
        "validator": validate_generic_dict,
    },
    "overlay-scrollers": {
        "description": "Verify macOS thin overlay scrollers across sidebar and conversation panes (requires connected host)",
        "args": ["-CorralInspectOverlayScrollers"],
        "report": "/tmp/corral-overlay-inspection.json",
        "stale_globs": [],
        "timeout": 30,
        "validator": validate_generic_dict,
    },
    "pane-header": {
        "description": "Verify split-pane header geometry and controls (requires open pane)",
        "args": ["-CorralInspectPaneHeader"],
        "report": "/tmp/corral-pane-header.json",
        "stale_globs": [],
        "timeout": 30,
        "validator": validate_generic_dict,
    },
}


def find_pids_for_binary(binary_path: str) -> set[int]:
    proc = subprocess.run(["pgrep", "-f", binary_path], capture_output=True, text=True)
    if proc.returncode != 0:
        return set()
    pids = set()
    for line in proc.stdout.splitlines():
        line = line.strip()
        if line.isdigit():
            pids.add(int(line))
    return pids


def terminate_pids(pids: set[int]) -> None:
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 3.0
    while time.monotonic() < deadline:
        alive = []
        for pid in pids:
            try:
                os.kill(pid, 0)
                alive.append(pid)
            except ProcessLookupError:
                pass
        if not alive:
            return
        time.sleep(0.1)
    for pid in pids:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def run_script_scenario(name: str, spec: dict, timeout: float | None) -> dict:
    script_path = Path(spec["script"])
    if not script_path.is_file():
        return {
            "ok": False,
            "scenario": name,
            "elapsed_s": 0.0,
            "report_path": "",
            "errors": [f"Verification script not found: {script_path}"],
            "snapshots": [],
            "cases": 0,
        }
    started = time.monotonic()
    budget = float(timeout if timeout is not None else spec["timeout"])
    try:
        proc = subprocess.run(
            [sys.executable, str(script_path)],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=budget,
        )
    except subprocess.TimeoutExpired:
        return {
            "ok": False,
            "scenario": name,
            "elapsed_s": round(time.monotonic() - started, 2),
            "report_path": "",
            "errors": [f"Timed out after {budget:.0f}s running {script_path.name}"],
            "snapshots": [],
            "cases": 0,
        }
    elapsed = round(time.monotonic() - started, 2)
    lines = [line for line in proc.stdout.splitlines() if line.strip()]
    pass_lines = [line for line in lines if line.startswith("PASS ")]
    errors: list[str] = []
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip().splitlines()[-5:]
        errors.append(f"{script_path.name} exited {proc.returncode}: {' | '.join(detail)}")
    return {
        "ok": proc.returncode == 0,
        "scenario": name,
        "script": str(script_path),
        "elapsed_s": elapsed,
        "report_path": "",
        "errors": errors,
        "snapshots": [],
        "cases": len(pass_lines) if pass_lines else (1 if proc.returncode == 0 else 0),
    }



def _check_runtime_log_exceptions(pids: set[int], start_wall: str, errors: list[str]) -> None:
    """Fail verification if the spawned Corral process threw AppKit exceptions or SwiftUI frame-storm faults."""
    if not pids:
        return
    pid_clause = " OR ".join(f"processID == {pid}" for pid in sorted(pids))
    predicate = f'({pid_clause}) AND (messageType >= 16)'
    try:
        proc = subprocess.run(
            ["/usr/bin/log", "show", "--predicate", predicate, "--start", start_wall, "--style", "compact"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except Exception:
        return
    if proc.returncode != 0:
        return
    counts = {
        "NSInternalInconsistencyException": 0,
        "NSEvent.m:": 0,
        "SOME_OTHER_THREAD_SWALLOWED_AT_LEAST_ONE_EXCEPTION": 0,
        "action tried to update multiple times per frame": 0,
    }
    for line in proc.stdout.splitlines():
        for key in counts:
            if key in line:
                counts[key] += 1
    for key, cnt in counts.items():
        if cnt > 0:
            errors.append(f"runtime-log: {key} occurred {cnt} time(s) during scenario")


def run_scenario(name: str, app_path: Path, timeout: float | None, keep_running: bool, dark: bool) -> dict:
    spec = SCENARIOS[name]
    if "script" in spec:
        return run_script_scenario(name, spec, timeout)
    binary = app_path / "Contents/MacOS/Corral"
    if not binary.is_file():
        return {
            "ok": False,
            "scenario": name,
            "error": f"Debug Corral.app binary not found at {binary}. Build first with: dev-run plan --intent build",
        }

    report_path = Path(spec["report"])
    if report_path.exists():
        report_path.unlink()
    for pat in spec.get("stale_globs", []):
        for stale in glob.glob(pat):
            try:
                Path(stale).unlink()
            except OSError:
                pass

    launch_args = list(spec["args"])
    if dark and name == "chat-media":
        launch_args.append("-CorralInspectMediaDark")

    env = dict(os.environ)
    if spec.get("env_report"):
        env[spec["env_report"]] = str(report_path)

    before_pids = find_pids_for_binary(str(binary))
    start_wall = time.strftime("%Y-%m-%d %H:%M:%S")
    started = time.monotonic()

    # Launch in background without stealing foreground focus (`open -n -g`).
    cmd = ["open", "-n", "-g", str(app_path), "--args", *launch_args]
    if spec.get("env_report"):
        cmd = ["open", "-n", "-g", "--env", f"{spec['env_report']}={report_path}", str(app_path), "--args", *launch_args]

    launch = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if launch.returncode != 0:
        return {
            "ok": False,
            "scenario": name,
            "error": f"open -n -g failed: {launch.stderr.strip()}",
        }

    spawned_pids: set[int] = set()
    budget = float(timeout if timeout is not None else spec["timeout"])
    deadline = started + budget
    report_data = None
    last_size = -1
    stable_ticks = 0

    try:
        while time.monotonic() < deadline:
            if not spawned_pids:
                spawned_pids = find_pids_for_binary(str(binary)) - before_pids
            if report_path.is_file():
                size = report_path.stat().st_size
                if size > 0:
                    try:
                        parsed = json.loads(report_path.read_text(encoding="utf-8"))
                        if size == last_size:
                            stable_ticks += 1
                        else:
                            last_size = size
                            stable_ticks = 0
                        # Wait ~0.6s after report stops changing (some scenarios write incrementally)
                        if stable_ticks >= 3 or name in ("chat-media", "chat-echo", "cold-chat"):
                            report_data = parsed
                            break
                    except json.JSONDecodeError:
                        pass
            time.sleep(0.2)
    finally:
        if not spawned_pids:
            spawned_pids = find_pids_for_binary(str(binary)) - before_pids
        if not keep_running and spawned_pids:
            terminate_pids(spawned_pids)

    elapsed = round(time.monotonic() - started, 2)
    if report_data is None:
        return {
            "ok": False,
            "scenario": name,
            "elapsed_s": elapsed,
            "report_path": str(report_path),
            "error": f"Timed out after {budget:.0f}s waiting for {report_path}",
        }

    app_mtime = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(binary.stat().st_mtime))
    errors, pngs = spec["validator"](report_data, {"report_path": report_path})
    _check_runtime_log_exceptions(spawned_pids, start_wall, errors)
    return {
        "ok": len(errors) == 0,
        "scenario": name,
        "app_path": str(app_path),
        "app_mtime": app_mtime,
        "elapsed_s": elapsed,
        "report_path": str(report_path),
        "errors": errors,
        "snapshots": pngs,
        "cases": len(report_data) if isinstance(report_data, list) else 1,
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Non-interfering real-path UI verification runner for CorralMac.")
    parser.add_argument("--list", action="store_true", help="List available deterministic verification scenarios.")
    parser.add_argument("--scenario", choices=sorted(SCENARIOS.keys()), help="Scenario to execute.")
    parser.add_argument("--app", type=Path, default=None, help="Path to Debug Corral.app (default: newest .derivedData*/Build/Products/Debug/Corral.app).")
    parser.add_argument("--timeout", type=float, default=None, help="Override scenario timeout in seconds.")
    parser.add_argument("--dark", action="store_true", help="Run in dark appearance where supported.")
    parser.add_argument("--keep-running", action="store_true", help="Keep the spawned Debug process running after report capture.")
    parser.add_argument("--json", action="store_true", help="Emit JSON result envelope.")
    args = parser.parse_args(argv)

    if args.list or not args.scenario:
        if args.json:
            print(json.dumps({
                k: {"description": v["description"], "report": v.get("report", ""), "script": str(v["script"]) if "script" in v else ""}
                for k, v in SCENARIOS.items()
            }, indent=2))
        else:
            print("Available CorralMac verification scenarios:")
            for k, v in SCENARIOS.items():
                print(f"  {k:18s} {v['description']}")
        return 0 if args.list else 2

    app_path = (args.app if args.app is not None else find_newest_debug_app()).resolve()
    result = run_scenario(args.scenario, app_path, args.timeout, args.keep_running, args.dark)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        status = "PASS" if result["ok"] else "FAIL"
        print(f"[{status}] scenario={result['scenario']} elapsed={result.get('elapsed_s', 0)}s report={result.get('report_path', '')}")
        if result.get("error"):
            print(f"  error: {result['error']}")
        for err in result.get("errors", []):
            print(f"  fail: {err}")
        for snap in result.get("snapshots", []):
            print(f"  snapshot: {snap}")
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
