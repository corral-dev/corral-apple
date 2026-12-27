#!/usr/bin/env python3
"""Static architecture gate enforcing the Durable Watch Subscription Contract.

Verifies every production Apple `*.watch` RPC consumer:
1. Never swallows watch errors with bare `try? await ...Watch(...)`.
2. Routes subscription establishment & backoff retries through `DurableWatchDriver`.
3. Registers reconnect re-watch (`addReadyHandler`) within the owning type.
4. Never gates watch retry scheduling behind empty-cache UI predicates.
"""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCAN_ROOTS = ("Shared", "iOS", "macOS")

# Low-level protocol definitions, RPC client wrappers, and debug-only one-shot probes.
EXEMPT_REL_PATHS = {
    "Shared/Core/Protocol/WireProtocol.swift",
    "Shared/Core/Network/RemoteClientRPC.swift",
    "Shared/Core/Network/RemoteClient+SmartList.swift",
    "Shared/Core/Diagnostics/ClientDiagnostics.swift",
    "Shared/Core/Conversation/ConversationTimeline.swift",
    "Shared/Core/Models/DesktopLayoutModels.swift",
    "macOS/MacConnectionInspection.swift",
}

WATCH_CALL_PATTERNS = (
    re.compile(r"\bWireProtocol\.m[A-Za-z0-9]*Watch\b"),
    re.compile(r"\.\b(?:quotasWatch|pluginsWatch|smartlistWatch)\s*\("),
)
BARE_TRY_WATCH_PATTERN = re.compile(
    r"try\?\s+await\b[^\n]*(?:WireProtocol\.m[A-Za-z0-9]*Watch\b|(?:quotasWatch|pluginsWatch|smartlistWatch)\s*\()"
)
CACHE_GATED_RETRY_PATTERN = re.compile(
    r"if\s+visibleMessages\.isEmpty\s*\|\|\s*closedStreamEpoch"
)


def strip_comments(line: str) -> str:
    idx = line.find("//")
    return line if idx < 0 else line[:idx]


def peer_type_files(path: pathlib.Path) -> list[pathlib.Path]:
    """Returns sibling extension files sharing the same base type prefix (e.g. ConversationStore*.swift)."""
    stem = path.stem.split("+", 1)[0]
    return sorted(path.parent.glob(f"{stem}*.swift"))


def main() -> int:
    violations: list[str] = []
    verified_consumers: list[str] = []

    for scan_root in SCAN_ROOTS:
        base = ROOT / scan_root
        if not base.exists():
            continue
        for swift_file in sorted(base.rglob("*.swift")):
            rel = swift_file.relative_to(ROOT).as_posix()
            if rel in EXEMPT_REL_PATHS:
                continue
            text = swift_file.read_text(encoding="utf-8")
            lines = text.splitlines()

            watch_lines: list[int] = []
            for idx, raw_line in enumerate(lines, start=1):
                code = strip_comments(raw_line)
                if BARE_TRY_WATCH_PATTERN.search(code):
                    violations.append(
                        f"{rel}:{idx}: bare `try? await` on a `*.watch` RPC swallows transient errors; route through DurableWatchDriver"
                    )
                if any(pat.search(code) for pat in WATCH_CALL_PATTERNS):
                    watch_lines.append(idx)

            if CACHE_GATED_RETRY_PATTERN.search(text):
                violations.append(
                    f"{rel}: cache-gated watch retry (`if visibleMessages.isEmpty || closedStreamEpoch`) is prohibited; decouple UI error hiding from background retry"
                )

            if not watch_lines:
                continue

            verified_consumers.append(rel)
            family_text = "\n".join(
                p.read_text(encoding="utf-8") for p in peer_type_files(swift_file)
            )
            if "DurableWatchDriver" not in family_text:
                violations.append(
                    f"{rel}:{watch_lines[0]}: invokes a `*.watch` RPC without using `DurableWatchDriver`"
                )
            if "addReadyHandler" not in family_text:
                violations.append(
                    f"{rel}:{watch_lines[0]}: invokes a `*.watch` RPC without registering reconnect re-watch (`addReadyHandler`)"
                )

    if not verified_consumers:
        violations.append("No production `*.watch` consumers discovered; gate regex may be stale.")

    if violations:
        print("FAIL: Durable Watch Subscription Contract violations detected:", file=sys.stderr)
        for item in violations:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print(
        f"OK: Durable Watch Subscription Contract verified across {len(verified_consumers)} consumers:"
    )
    for rel in verified_consumers:
        print(f"  - {rel}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
