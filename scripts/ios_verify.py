#!/usr/bin/env python3
"""Unified non-interfering UI verification gate for Corral iOS builds.

Mirrors `scripts/mac_verify.py`:
- Runs localization completeness check (`scripts/check_localizations.py`).
- Resolves a single booted iOS Simulator (never boots a second simulator) and
  ensures `ConnectHardwareKeyboard = false` for that device.
- Executes hermetic offline `CorralUITests` geometry suites via `xcodebuild test`
  (automatically serialized by the shared Mac Xcode build slot).
- Verifies that the actual executed test count meets the scenario minimum
  (rejecting silent 0-test filter passes).
- Writes a commit-bound JSON verification receipt to
  `~/.config/corral/development/ios-verify-receipt.json` that `--check-receipt`
  validates before `ios-deliver`.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_RECEIPT = Path.home() / ".config/corral/development/ios-verify-receipt.json"
DEFAULT_DERIVED_DATA = ROOT / ".derivedData"

SCENARIOS: dict[str, dict[str, Any]] = {
    "layout": {
        "description": "Offline section headers (trailing count + sticky centering), upward model popover, completion popup, terminal shortcut strip, and settings text-size geometry",
        "only_testing": ["CorralUITests/IOSLayoutContractUITests"],
        "min_tests": 5,
    },
    "deletion": {
        "description": "Offline session swipe-to-delete confirmation stability across live updates (light + dark scrolled)",
        "only_testing": ["CorralUITests/SessionDeletionUITests"],
        "min_tests": 2,
    },
    "search": {
        "description": "Offline session search empty-state and filter scope behavior",
        "only_testing": ["CorralUITests/SessionSearchEmptyStateUITests"],
        "min_tests": 1,
    },
    "image-preview": {
        "description": "Offline floating image preview presentation and dismissal",
        "only_testing": ["CorralUITests/FloatingImagePreviewUITests"],
        "min_tests": 1,
    },
}

DEFAULT_ALL_SCENARIOS = ["layout", "deletion", "search", "image-preview"]


def git_head_sha(repo: Path = ROOT) -> str:
    res = subprocess.run(
        ["git", "-C", str(repo), "rev-parse", "HEAD"],
        capture_output=True,
        text=True,
        check=True,
    )
    return res.stdout.strip()


def git_changed_files(repo: Path = ROOT, base_ref: str | None = None) -> list[str]:
    files: set[str] = set()
    if base_ref:
        res = subprocess.run(
            ["git", "-C", str(repo), "diff", "--name-only", f"{base_ref}...HEAD"],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode == 0:
            files.update(line.strip() for line in res.stdout.splitlines() if line.strip())
    res = subprocess.run(
        ["git", "-C", str(repo), "status", "--porcelain"],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode == 0:
        for line in res.stdout.splitlines():
            if len(line) >= 4:
                path = line[3:].strip()
                if " -> " in path:
                    path = path.split(" -> ", 1)[1].strip()
                if path:
                    files.add(path)
    return sorted(files)


def select_scenarios_for_files(changed_files: list[str]) -> tuple[list[str], bool]:
    """Return (scenarios_to_run, requires_mac_verify) based on touched paths."""
    scenarios: list[str] = []
    requires_mac_verify = False

    def add(name: str) -> None:
        if name not in scenarios:
            scenarios.append(name)

    for path in changed_files:
        norm = path.lstrip("./")
        if norm.startswith("Shared/UI/"):
            requires_mac_verify = True
        if any(
            token in norm
            for token in (
                "iOS/Views/Sessions/SessionListView.swift",
                "iOS/Inspection/IOSLayoutInspection.swift",
                "iOS/Views/Terminal/TerminalShortcutStrip.swift",
                "iOS/Views/Hosts/HostSettingsView.swift",
                "Shared/UI/Composer/ComposerBar.swift",
                "Shared/UI/Composer/ComposerModelPickerPopover.swift",
                "Shared/UI/Composer/ComposerCompletionPopup.swift",
                "UITests/IOSLayoutContractUITests.swift",
            )
        ):
            add("layout")
        elif "SessionDeletion" in norm:
            add("deletion")
        elif "Search" in norm or "Fulltext" in norm:
            add("search")
        elif "FloatingImagePreview" in norm:
            add("image-preview")
        elif norm.startswith("iOS/") or norm.startswith("Shared/UI/"):
            add("layout")

    return scenarios, requires_mac_verify


def parse_executed_tests(output: str) -> tuple[int, int, list[str]]:
    """Parse xcodebuild test output -> (executed_count, failed_count, test_names)."""
    executed: list[str] = []
    failed = 0
    # Matches both Objective-C style and Swift Testing / XCTest case lines:
    # Test Case '-[CorralUITests.IOSLayoutContractUITests testFoo]' passed (12.345 seconds).
    pattern = re.compile(r"Test Case '([^']+)' (passed|failed) \(")
    for match in pattern.finditer(output):
        name, status = match.group(1), match.group(2)
        executed.append(name)
        if status == "failed":
            failed += 1
    return len(executed), failed, executed


def resolve_simulator(preferred_name: str | None = None, preferred_udid: str | None = None) -> tuple[str, str]:
    """Resolve simulator (udid, name). Uses currently booted simulator if present;
    never boots a second simulator."""
    res = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "--json"],
        capture_output=True,
        text=True,
        check=True,
    )
    payload = json.loads(res.stdout)
    all_ios: list[dict[str, Any]] = []
    booted: list[dict[str, Any]] = []
    for runtime, devices in (payload.get("devices") or {}).items():
        if "iOS" not in runtime:
            continue
        for dev in devices:
            if not dev.get("isAvailable", True):
                continue
            all_ios.append(dev)
            if dev.get("state") == "Booted":
                booted.append(dev)

    if preferred_udid:
        for dev in all_ios:
            if dev.get("udid") == preferred_udid:
                return dev["udid"], dev["name"]
        raise RuntimeError(f"Simulator UDID not found: {preferred_udid}")

    if preferred_name:
        for dev in booted:
            if dev.get("name") == preferred_name:
                return dev["udid"], dev["name"]
        if booted:
            raise RuntimeError(
                f"Another simulator is already booted ({booted[0]['name']} {booted[0]['udid']}); "
                "pass its --udid or shut it down first to keep only one booted simulator."
            )
        for dev in all_ios:
            if dev.get("name") == preferred_name:
                return dev["udid"], dev["name"]
        raise RuntimeError(f"Simulator not found: {preferred_name}")

    if booted:
        return booted[0]["udid"], booted[0]["name"]

    for candidate in ("iPhone 17", "iPhone 16 Pro", "iPhone 16", "iPhone 15 Pro", "iPhone Duo"):
        for dev in all_ios:
            if dev.get("name") == candidate:
                return dev["udid"], dev["name"]

    if all_ios:
        return all_ios[0]["udid"], all_ios[0]["name"]
    raise RuntimeError("No available iOS Simulator found.")


def ensure_software_keyboard_pref(udid: str) -> None:
    """Disable ConnectHardwareKeyboard for the target simulator UDID."""
    plist = Path.home() / "Library/Preferences/com.apple.iphonesimulator.plist"
    subprocess.run(
        ["defaults", "write", "com.apple.iphonesimulator", "ConnectHardwareKeyboard", "-bool", "false"],
        capture_output=True,
        check=False,
    )
    if plist.exists():
        # Set per-device preference safely via PlistBuddy if DevicePreferences exists.
        key = f":DevicePreferences:{udid}:ConnectHardwareKeyboard"
        check = subprocess.run(
            ["/usr/libexec/PlistBuddy", "-c", f"Print {key}", str(plist)],
            capture_output=True,
            check=False,
        )
        if check.returncode == 0:
            subprocess.run(
                ["/usr/libexec/PlistBuddy", "-c", f"Set {key} false", str(plist)],
                capture_output=True,
                check=False,
            )


def run_localization_check() -> None:
    res = subprocess.run(
        [sys.executable, str(ROOT / "scripts/check_localizations.py")],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f"check_localizations.py failed:\n{res.stdout}\n{res.stderr}")


def validate_receipt(receipt_path: Path, expected_sha: str, required_scenarios: list[str] | None = None) -> tuple[bool, str]:
    if not receipt_path.is_file():
        return False, f"Missing iOS verification receipt: {receipt_path}"
    try:
        data = json.loads(receipt_path.read_text(encoding="utf-8"))
    except Exception as exc:
        return False, f"Corrupt receipt JSON: {exc}"
    if not data.get("passed"):
        return False, "Latest iOS verification receipt did not pass."
    if data.get("commit") != expected_sha:
        return False, f"Receipt commit {data.get('commit')} does not match HEAD {expected_sha}."
    if data.get("dirty"):
        return False, "Receipt was recorded on a dirty working tree; re-run ios_verify.py after committing."
    if (data.get("executed_tests") or 0) < 1:
        return False, "Receipt recorded 0 executed tests."
    recorded = set(data.get("scenarios") or [])
    for sc in required_scenarios or []:
        if sc not in recorded:
            return False, f"Receipt missing required scenario '{sc}' (recorded: {sorted(recorded)})."
    return True, f"Valid receipt for {expected_sha[:8]} ({data.get('executed_tests')} tests, scenarios={sorted(recorded)})"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Run hermetic iOS UI geometry verification gate.")
    parser.add_argument(
        "--scenario",
        action="append",
        help="Scenario to run (layout, deletion, search, image-preview, or all). May be repeated.",
    )
    parser.add_argument("--changed", action="store_true", help="Infer required scenarios from git changes.")
    parser.add_argument("--base-ref", default=None, help="Optional git base ref for --changed diff.")
    parser.add_argument("--check-receipt", action="store_true", help="Validate latest receipt against HEAD without running tests.")
    parser.add_argument("--list", action="store_true", help="List available scenarios and exit.")
    parser.add_argument("--sim-name", default=None, help="Explicit simulator name.")
    parser.add_argument("--udid", default=None, help="Explicit simulator UDID.")
    parser.add_argument("--derived-data", default=str(DEFAULT_DERIVED_DATA), help="DerivedData path.")
    parser.add_argument("--receipt", default=str(DEFAULT_RECEIPT), help="Receipt JSON path.")
    parser.add_argument("--skip-generate", action="store_true", help="Skip xcodegen generate.")
    parser.add_argument("--json", action="store_true", help="Emit structured JSON summary.")
    args = parser.parse_args(argv)

    if args.list:
        for name, cfg in SCENARIOS.items():
            print(f"{name:15s} (min_tests={cfg['min_tests']}): {cfg['description']}")
        return 0

    receipt_path = Path(args.receipt)
    head_sha = git_head_sha()

    if args.check_receipt:
        req = None
        if args.scenario:
            req = DEFAULT_ALL_SCENARIOS if "all" in args.scenario else args.scenario
        ok, msg = validate_receipt(receipt_path, head_sha, req)
        if args.json:
            print(json.dumps({"ok": ok, "message": msg, "commit": head_sha, "receipt": str(receipt_path)}))
        else:
            print(msg)
        return 0 if ok else 1

    requires_mac_verify = False
    chosen: list[str] = []
    if args.changed:
        changed = git_changed_files(base_ref=args.base_ref)
        chosen, requires_mac_verify = select_scenarios_for_files(changed)
        if not chosen:
            payload = {
                "ok": True,
                "skipped": True,
                "reason": "No iOS/Shared UI files changed.",
                "requires_mac_verify": requires_mac_verify,
                "changed_files": changed,
            }
            print(json.dumps(payload, indent=2) if args.json else "No iOS UI scenarios required for current diff.")
            return 0
    if args.scenario:
        for item in args.scenario:
            if item == "all":
                for sc in DEFAULT_ALL_SCENARIOS:
                    if sc not in chosen:
                        chosen.append(sc)
            elif item in SCENARIOS:
                if item not in chosen:
                    chosen.append(item)
            else:
                parser.error(f"Unknown scenario: {item} (available: {', '.join(SCENARIOS)}, all)")
    if not chosen:
        chosen = ["layout"]

    try:
        run_localization_check()
        udid, sim_name = resolve_simulator(preferred_name=args.sim_name, preferred_udid=args.udid)
        ensure_software_keyboard_pref(udid)
    except Exception as exc:
        if args.json:
            print(json.dumps({"ok": False, "error": str(exc)}))
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 1

    if not args.skip_generate:
        gen = subprocess.run(
            ["bash", str(ROOT / "scripts/ios_sim.sh"), "generate"],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        if gen.returncode != 0:
            print(gen.stdout, file=sys.stderr)
            print(gen.stderr, file=sys.stderr)
            return gen.returncode

    only_testing_flags: list[str] = []
    min_expected = 0
    for sc in chosen:
        cfg = SCENARIOS[sc]
        min_expected += int(cfg["min_tests"])
        for target in cfg["only_testing"]:
            only_testing_flags.append(f"-only-testing:{target}")

    cmd = [
        "xcodebuild",
        "-project", "Corral.xcodeproj",
        "-scheme", "Corral",
        "-destination", f"platform=iOS Simulator,id={udid}",
        "-derivedDataPath", str(args.derived_data),
        "-configuration", "Debug",
        "-skipPackagePluginValidation",
        *only_testing_flags,
        "test",
    ]
    started = time.time()
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, check=False)
    elapsed = round(time.time() - started, 2)
    combined = proc.stdout + "\n" + proc.stderr
    executed, failed, test_names = parse_executed_tests(combined)

    passed = proc.returncode == 0 and failed == 0 and executed >= min_expected
    dirty_files = git_changed_files()
    receipt = {
        "commit": head_sha,
        "dirty": len(dirty_files) > 0,
        "scenarios": chosen,
        "simulator": {"udid": udid, "name": sim_name},
        "executed_tests": executed,
        "min_expected_tests": min_expected,
        "failed_tests": failed,
        "tests": test_names,
        "passed": passed,
        "requires_mac_verify": requires_mac_verify,
        "duration_seconds": elapsed,
        "timestamp": int(time.time()),
    }
    receipt_path.parent.mkdir(parents=True, exist_ok=True)
    receipt_path.write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")

    if args.json:
        out = dict(receipt)
        if not passed:
            out["error_tail"] = "\n".join(combined.splitlines()[-30:])
        print(json.dumps(out, indent=2))
    else:
        status_word = "PASS" if passed else "FAIL"
        print(
            f"ios_verify {status_word}: scenarios={chosen} simulator={sim_name} "
            f"executed={executed}/{min_expected} failed={failed} duration={elapsed}s"
        )
        if requires_mac_verify:
            print("NOTE: Shared/UI/ changed — run `python3 scripts/mac_verify.py` as well.")
        if not passed:
            tail = "\n".join(combined.splitlines()[-40:])
            print(tail, file=sys.stderr)

    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
