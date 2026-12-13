#!/usr/bin/env python3
"""Run an isolated Corral host that serves only fictional sample conversations.

Started by ``capture.py`` with a disposable ``HOME`` and state directories; it
never reads the developer's real assistant history, pairing state, tmux panes
or relay. It writes native-format history files for Claude Code, Codex and Pi,
uses the pure-Rust ``corral`` CLI to create a fresh host identity, mints a
pairing code, prints one JSON line with the pairing link and session keys, then
serves via ``corral serve`` until terminated.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

# Isolation is set by the caller before this interpreter starts, because runtimes
# resolve history paths from HOME. Refuse to run otherwise.
_REQUIRED_ENV = ("HOME", "CORRAL_CACHE_DIR", "CORRAL_STATE_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME")
_FORBIDDEN_ENV = ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "OPENCODE_DATA_DIR", "PI_CODING_AGENT_DIR")

HOST_NAME = "Studio Mac"
SOCKET_NAME = "corral-keepalive"


def _check_isolation() -> Path:
    home = Path(os.environ.get("HOME", "")).resolve()
    root = Path(os.environ.get("CORRAL_README_CAPTURE_ROOT", "")).resolve()
    if not os.environ.get("CORRAL_README_CAPTURE_ROOT") or root not in home.parents:
        sys.exit("demo_host: HOME must live inside CORRAL_README_CAPTURE_ROOT")
    for name in _REQUIRED_ENV:
        value = os.environ.get(name, "")
        if not value or root not in Path(value).resolve().parents and Path(value).resolve() != root:
            sys.exit(f"demo_host: {name} must point inside the capture root")
    for name in _FORBIDDEN_ENV:
        if os.environ.get(name):
            sys.exit(f"demo_host: unset {name} before capture")
    if os.environ.get("CORRAL_ISOLATE_MANAGED_HOSTS") != "1":
        sys.exit("demo_host: CORRAL_ISOLATE_MANAGED_HOSTS=1 is required")
    return home


def _iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _write_jsonl(path: Path, rows: list[dict], mtime: float) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows))
    os.utime(path, (mtime, mtime))


# Each turn is (role, text) or ("tool", name, input, output).
SESSIONS = [
    {
        "runtime": "claude", "project": "webapp", "age": 40, "title": "Fix the login race",
        "turns": [
            ("user", "Users get logged out when two tabs refresh at the same time. Find the cause."),
            ("assistant", "I'll trace how the session cookie is refreshed across concurrent requests."),
            ("tool", "Bash", {"command": "rg -n \"refreshSession\" src"}, "src/auth/session.ts:42:export async function refreshSession(req) {\nsrc/auth/middleware.ts:18:  await refreshSession(req)"),
            ("assistant", "## Cause\n\nBoth tabs call `refreshSession()` with the same refresh token. The second request arrives after rotation, so the server revokes the session.\n\n## Fix\n\n- Serialize refreshes per session with a short-lived lock.\n- Return the freshly rotated token to waiting requests.\n\n```ts\nexport async function refreshSession(session: Session) {\n  return refreshLock.run(session.id, () => rotate(session))\n}\n```"),
            ("user", "Handle cancellation and cache errors cleanly in finally."),
            ("assistant", "Updated `refreshLock.run` so waiter queues release in `finally` and failed rotations clear immediately instead of poisoning retries."),
            ("user", "Add a regression test for concurrent tab refreshes."),
            ("tool", "Bash", {"command": "npm test -- auth"}, "PASS  tests/auth/refresh.test.ts\n  ✓ concurrent refreshes keep the session (38 ms)\n\nTests: 24 passed, 24 total"),
            ("user", "Summarize what passed before handoff to Codex review."),
            ("assistant", "Added `concurrent refreshes keep the session` and verified all 24 auth tests pass. Ready for Codex review."),
        ],
    },
    {
        "runtime": "codex", "project": "webapp", "age": 6 * 60, "title": "Review the login changes",
        "turns": [
            ("user", "Review the refresh-lock change for cancellation and retry bugs."),
            ("tool", "shell", {"command": "git diff --stat main"}, " src/auth/refresh-lock.ts | 41 +++++\n src/auth/session.ts      | 12 +-\n 2 files changed, 47 insertions(+), 6 deletions(-)"),
            ("assistant", "**Findings**\n\n1. If the holder is cancelled, waiters stay blocked until the lock times out. Release the lock in `finally`.\n2. A failed rotation is cached for every waiter. Clear the entry on error so the next request retries.\n\nEverything else looks correct."),
        ],
    },
    {
        "runtime": "pi", "project": "api-server", "age": 22 * 60, "title": "Add rate limits to the public API",
        "turns": [
            ("user", "Add per-key rate limits to the public API: 100 requests per minute."),
            ("assistant", "I'll add a token-bucket limiter in the gateway middleware and return `429` with a `Retry-After` header."),
            ("tool", "bash", {"command": "go test ./internal/ratelimit/..."}, "ok  \tapi-server/internal/ratelimit\t0.412s"),
            ("assistant", "Rate limiting is in place. Requests over the limit get `429 Too Many Requests` and a `Retry-After` value in seconds."),
        ],
    },
    {
        "runtime": "claude", "project": "mobile-app", "age": 55 * 60, "title": "Dark mode for the settings screen",
        "turns": [
            ("user", "The settings screen ignores dark mode. Fix the colors."),
            ("assistant", "The screen hard-codes `#FFFFFF` backgrounds. I replaced them with semantic system colors, so both appearances follow the system setting."),
        ],
    },
    {
        "runtime": "codex", "project": "api-server", "age": 3 * 3600, "title": "Export reports to CSV",
        "turns": [
            ("user", "Add CSV export to the reports endpoint."),
            ("assistant", "`GET /reports/:id.csv` now streams the report with headers, quoting values that contain commas or quotes."),
        ],
    },
    {
        "runtime": "pi", "project": "webapp", "age": 7 * 3600, "title": "Speed up the dashboard query",
        "turns": [
            ("user", "The dashboard takes 4 seconds to load. Find the slow query."),
            ("assistant", "The activity query scanned the whole events table. A composite index on `(team_id, created_at)` brings it from 3.8 s to 45 ms."),
        ],
    },
    {
        "runtime": "claude", "project": "docs-site", "age": 26 * 3600, "title": "Write the getting-started guide",
        "turns": [
            ("user", "Draft a getting-started guide: install, first project, deploy."),
            ("assistant", "The guide is in `docs/getting-started.md` with three short sections and copyable commands."),
        ],
    },
    {
        "runtime": "codex", "project": "docs-site", "age": 32 * 3600, "title": "Add API examples to the reference",
        "turns": [
            ("user", "Add curl examples to each auth endpoint."),
            ("assistant", "Added request and response examples for `/login`, `/refresh`, and `/logout`."),
        ],
    },
]


def _claude_rows(sid: str, cwd: str, title: str, turns: list[tuple], start: float) -> list[dict]:
    rows: list[dict] = [{"type": "custom-title", "customTitle": title, "sessionId": sid}]
    parent: str | None = None
    for index, turn in enumerate(turns):
        ts = start + index * 20
        uid = str(uuid.uuid4())
        if turn[0] == "user":
            msg = {"role": "user", "content": turn[1]}
            row_type = "user"
        elif turn[0] == "assistant":
            msg = {"role": "assistant", "content": [{"type": "text", "text": turn[1]}]}
            row_type = "assistant"
        else:
            _, name, tool_input, output = turn
            call_id = f"toolu_{uuid.uuid4().hex[:12]}"
            rows.append({
                "type": "assistant", "uuid": uid, "parentUuid": parent,
                "sessionId": sid, "cwd": cwd, "timestamp": _iso(ts),
                "message": {"role": "assistant", "content": [
                    {"type": "tool_use", "id": call_id, "name": name, "input": tool_input},
                ]},
            })
            parent = uid
            uid = str(uuid.uuid4())
            ts += 2
            msg = {"role": "user", "content": [
                {"type": "tool_result", "tool_use_id": call_id, "content": output, "is_error": False},
            ]}
            row_type = "user"
        rows.append({
            "type": row_type, "uuid": uid, "parentUuid": parent,
            "sessionId": sid, "cwd": cwd, "timestamp": _iso(ts),
            "message": msg,
        })
        parent = uid
    return rows


def _codex_rows(sid: str, cwd: str, turns: list[tuple], start: float) -> list[dict]:
    rows: list[dict] = [{
        "timestamp": _iso(start), "type": "session_meta",
        "payload": {"id": sid, "timestamp": _iso(start), "cwd": cwd, "source": "cli"},
    }]
    for index, turn in enumerate(turns):
        ts = start + (index + 1) * 20
        if turn[0] == "user":
            rows.append({"timestamp": _iso(ts), "type": "response_item", "payload": {
                "type": "message", "role": "user", "content": [{"type": "input_text", "text": turn[1]}],
            }})
        elif turn[0] == "assistant":
            rows.append({"timestamp": _iso(ts), "type": "response_item", "payload": {
                "type": "message", "role": "assistant", "content": [{"type": "output_text", "text": turn[1]}],
            }})
        else:
            _, name, tool_input, output = turn
            call_id = f"call_{uuid.uuid4().hex[:12]}"
            rows.append({"timestamp": _iso(ts), "type": "response_item", "payload": {
                "type": "function_call", "name": name, "arguments": json.dumps(tool_input), "call_id": call_id,
            }})
            rows.append({"timestamp": _iso(ts + 2), "type": "response_item", "payload": {
                "type": "function_call_output", "call_id": call_id, "output": output,
            }})
    return rows


def _pi_rows(sid: str, cwd: str, title: str, turns: list[tuple], start: float) -> list[dict]:
    rows: list[dict] = [
        {"type": "session", "version": 3, "id": sid, "timestamp": _iso(start), "cwd": cwd},
        {"type": "session_info", "id": uuid.uuid4().hex[:8], "parentId": None, "timestamp": _iso(start), "name": title},
    ]
    parent: str | None = None
    for index, turn in enumerate(turns):
        ts = start + (index + 1) * 20
        entry_id = uuid.uuid4().hex[:8]
        if turn[0] == "user":
            message = {"role": "user", "content": [{"type": "text", "text": turn[1]}], "timestamp": int(ts * 1000)}
        elif turn[0] == "assistant":
            message = {"role": "assistant", "content": [{"type": "text", "text": turn[1]}], "provider": "anthropic",
                       "model": "claude-sonnet-4-5", "stopReason": "stop", "timestamp": int(ts * 1000)}
        else:
            _, name, tool_input, output = turn
            call_id = f"toolu_{uuid.uuid4().hex[:12]}"
            rows.append({"type": "message", "id": entry_id, "parentId": parent, "timestamp": _iso(ts), "message": {
                "role": "assistant", "content": [{"type": "toolCall", "id": call_id, "name": name, "arguments": tool_input}],
                "provider": "anthropic", "model": "claude-sonnet-4-5", "stopReason": "toolUse", "timestamp": int(ts * 1000)}})
            parent, entry_id = entry_id, uuid.uuid4().hex[:8]
            message = {"role": "toolResult", "toolCallId": call_id, "toolName": name,
                       "content": [{"type": "text", "text": output}], "isError": False, "timestamp": int(ts * 1000 + 2000)}
        rows.append({"type": "message", "id": entry_id, "parentId": parent, "timestamp": _iso(ts), "message": message})
        parent = entry_id
    return rows


def write_fixtures_with_paths(home: Path) -> tuple[list[str], dict[str, Path]]:
    """Write every sample session in its runtime's native layout; return session keys & paths."""
    now = time.time()
    keys: list[str] = []
    paths: dict[str, Path] = {}
    codex_index: list[dict] = []
    for spec in SESSIONS:
        cwd = home / "work" / spec["project"]
        cwd.mkdir(parents=True, exist_ok=True)
        end = now - spec["age"]
        start = end - 20 * (len(spec["turns"]) + 1)
        sid = str(uuid.uuid4())
        runtime = spec["runtime"]
        if runtime == "claude":
            slug = str(cwd).replace("/", "-").replace(".", "-")
            path = home / ".claude" / "projects" / slug / f"{sid}.jsonl"
            _write_jsonl(path, _claude_rows(sid, str(cwd), spec["title"], spec["turns"], start), end)
        elif runtime == "codex":
            day = datetime.fromtimestamp(start)
            stamp = day.strftime("%Y-%m-%dT%H-%M-%S")
            path = home / ".codex" / "sessions" / day.strftime("%Y/%m/%d") / f"rollout-{stamp}-{sid}.jsonl"
            _write_jsonl(path, _codex_rows(sid, str(cwd), spec["turns"], start), end)
            codex_index.append({"id": sid, "thread_name": spec["title"], "updated_at": _iso(end)})
        else:
            slug = "--" + str(cwd).strip("/").replace("/", "-") + "--"
            stamp = _iso(start).replace(":", "-").replace(".", "-")
            path = home / ".pi" / "agent" / "sessions" / slug / f"{stamp}_{sid}.jsonl"
            _write_jsonl(path, _pi_rows(sid, str(cwd), spec["title"], spec["turns"], start), end)
        key = f"{runtime}:{sid}"
        keys.append(key)
        paths[key] = path
    if codex_index:
        _write_jsonl(home / ".codex" / "session_index.jsonl", codex_index, now)
    return keys, paths


def write_fixtures(home: Path) -> list[str]:
    """Write every sample session in its runtime's native layout; return session keys."""
    return write_fixtures_with_paths(home)[0]


def _install_fake_subswap(home: Path) -> Path:
    """Provide a fictional read-only `subswap` binary for isolated quota captures."""
    bin_dir = home / ".local" / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    subswap = bin_dir / "subswap"
    script = """#!/usr/bin/env python3
import json, sys
from datetime import datetime, timedelta, timezone

if sys.argv[1:2] == ["--version"]:
    print("subswap 1.17.2")
    raise SystemExit(0)
if sys.argv[1:3] == ["status", "--help"]:
    print("Usage: subswap status [OPTIONS]")
    print("      --json        Emit JSON")
    print("      --no-metrics  Omit metrics")
    raise SystemExit(0)
if sys.argv[1:2] == ["status"]:
    now = datetime.now(timezone.utc)
    iso_now = now.isoformat(timespec="seconds").replace("+00:00", "Z")
    r5h = (now + timedelta(hours=3, minutes=18)).isoformat(timespec="seconds").replace("+00:00", "Z")
    r7d = (now + timedelta(days=4, hours=9)).isoformat(timespec="seconds").replace("+00:00", "Z")
    r1h = (now + timedelta(minutes=42)).isoformat(timespec="seconds").replace("+00:00", "Z")
    payload = {
        "schema_version": 1,
        "generated_at": iso_now,
        "daemon_running": True,
        "stale_after_ms": 120000,
        "auto_swap": {"enabled": False, "threshold": 0.9},
        "warn_pct": 0.8,
        "exhausted_pct": 1.0,
        "provider_order": ["claude", "codex", "antigravity", "opencode", "pi"],
        "accounts": [
            {
                "id": "demo-claude",
                "provider": "claude",
                "provider_display_name": "Claude",
                "display_label": "demo-claude@example.com",
                "active": True,
                "billing": "flat",
                "manual_only": False,
                "fetch_state": "ready",
                "cached_at": iso_now,
                "quotas": [
                    {"provider": "claude", "account_id": "demo-claude", "window": "five_hour", "used": 28, "limit": 100, "reset_at": r5h, "status": "ok", "note": ""},
                    {"provider": "claude", "account_id": "demo-claude", "window": "seven_day", "used": 41, "limit": 100, "reset_at": r7d, "status": "ok", "note": ""},
                ],
            },
            {
                "id": "demo-codex",
                "provider": "codex",
                "provider_display_name": "Codex",
                "display_label": "demo-codex@example.com",
                "active": True,
                "billing": "flat",
                "manual_only": False,
                "fetch_state": "ready",
                "cached_at": iso_now,
                "quotas": [
                    {"provider": "codex", "account_id": "demo-codex", "window": "five_hour", "used": 14, "limit": 100, "reset_at": r1h, "status": "ok", "note": ""},
                    {"provider": "codex", "account_id": "demo-codex", "window": "seven_day", "used": 32, "limit": 100, "reset_at": r7d, "status": "ok", "note": ""},
                ],
            },
            {
                "id": "demo-agy",
                "provider": "antigravity",
                "provider_display_name": "Antigravity",
                "display_label": "demo-workspace@example.com",
                "active": True,
                "billing": "flat",
                "manual_only": False,
                "fetch_state": "ready",
                "cached_at": iso_now,
                "quotas": [
                    {"provider": "antigravity", "account_id": "demo-agy", "window": "gemini_5h", "used": 19, "limit": 100, "reset_at": r5h, "status": "ok", "note": ""},
                    {"provider": "antigravity", "account_id": "demo-agy", "window": "claude_5h", "used": 64, "limit": 100, "reset_at": r5h, "status": "ok", "note": ""},
                ],
            },
        ],
    }
    print(json.dumps(payload))
    raise SystemExit(0)
raise SystemExit(2)
"""
    subswap.write_text(script)
    subswap.chmod(0o755)
    os.environ["CORRAL_DEPENDENCY_SUBSWAP"] = str(subswap)
    os.environ["PATH"] = f"{bin_dir}{os.pathsep}{os.environ.get('PATH', '')}"
    return subswap


def _resolve_corral_bin() -> str:
    here = Path(__file__).resolve()
    repo_root = here.parents[3]
    for candidate in (
        repo_root / "cli" / "corral-rs" / "target" / "release" / "corral-rs",
        repo_root / "cli" / "corral-rs" / "target" / "debug" / "corral-rs",
        Path.home() / ".local" / "bin" / "corral-rs",
        Path.home() / ".local" / "bin" / "corral",
    ):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    found = shutil.which("corral-rs") or shutil.which("corral")
    if not found:
        sys.exit("demo_host: could not find corral-rs or corral binary")
    return found


def _start_live_codex_tmux(home: Path, keys: list[str], paths: dict[str, Path], tmux_root: str) -> str | None:
    """Launch an isolated tmux pane displaying a synthetic live Codex TUI for capture."""
    if not shutil.which("tmux") or len(keys) < 2:
        return None
    codex_key = keys[1]
    codex_sid = codex_key.split(":", 1)[1]
    rollout_path = str(paths[codex_key])
    name = f"corral-codex-{codex_sid[:8]}"
    claim_dir = home / ".cache" / "corral" / "codex-claims"
    claim_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    claim_path = str(claim_dir / f"{codex_sid[:8]}.json")
    tui_lines = [
        "\033[2J\033[H",
        "\033[1;34m╭─ >_ OpenAI Codex · gpt-5.3-codex · webapp ────╮\033[0m\n",
        "\033[1;34m│\033[0m \033[2mpeer · [from claude:m8ay1sd7] refresh-lock\033[0m   \033[1;34m│\033[0m\n",
        "\033[1;34m╰───────────────────────────────────────────────╯\033[0m\n\n",
        "\033[34m•\033[0m \033[1mExplored\033[0m 2 files · src/auth/session.ts, refresh-lock.ts\n",
        "\033[34m•\033[0m \033[1mRan\033[0m git diff --stat main\n",
        "  \033[2msrc/auth/refresh-lock.ts | 41 +++++++++++++++++++++\033[0m\n",
        "  \033[2msrc/auth/session.ts      | 12 ++++++------\033[0m\n\n",
        "\033[32m✓\033[0m \033[1mTests:\033[0m 24 passed, 24 total (38 ms)\n",
        "  \033[32m+ Waiters release in finally block on cancellation\033[0m\n",
        "  \033[32m+ Failed rotation clears inflight cache immediately\033[0m\n\n",
        "\033[2m──────────────────────────────────────────────────\033[0m\n",
        "\033[1;34m›\033[0m Summarize findings back to Claude via corral\033[7m \033[0m\n",
        "\033[2m  gpt-5.3-codex high · /work/webapp · 96% left\033[0m\033[?25l",
    ]
    tui_script = claim_dir / f"{codex_sid[:8]}-tui.py"
    tui_script.write_text(
        "import json, os, signal, sys\n"
        f"open({claim_path!r}, 'w').write(json.dumps({{'thread_id': {codex_sid!r}, 'rollout_path': {rollout_path!r}, 'pid': os.getpid()}}))\n"
        f"_screen = {''.join(tui_lines)!r}\n"
        "def _draw(*_):\n"
        "    sys.stdout.write(_screen)\n"
        "    sys.stdout.flush()\n"
        "_draw()\n"
        "signal.signal(signal.SIGWINCH, _draw)\n"
        "while True:\n"
        "    signal.pause()\n"
    )
    tmux_env = {**os.environ, "TMUX_TMPDIR": tmux_root}
    subprocess.run(
        ["tmux", "-L", SOCKET_NAME, "new-session", "-d", "-s", name, "-x", "64", "-y", "28",
         sys.executable, str(tui_script)],
        env=tmux_env,
        check=True,
    )
    for _ in range(20):
        if Path(claim_path).is_file():
            break
        time.sleep(0.1)
    return name




def _seed_smartlist_demo(keys: list[str], corral_bin: str) -> None:
    """Register the local smartlist plugin and seed fictional semantic domain groups."""
    xdg_config = Path(os.environ["XDG_CONFIG_HOME"])
    corral_cfg = xdg_config / "corral"
    repo_root = Path(__file__).resolve().parents[3]
    plugin_src = repo_root / "cli" / "plugins" / "smartlist"
    entrypoint = plugin_src / ".venv" / "bin" / "corral-smartlist"
    if not entrypoint.is_file():
        return

    plugins_dir = corral_cfg / "plugins"
    plugins_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    index_path = plugins_dir / "index.json"
    index_data = {
        "schema_version": 1,
        "generated_at": str(int(time.time())),
        "commands": {"sl": "smartlist", "smartlist": "smartlist"},
        "session_hide_prefixes": ["[corral-smartlist:"],
        "remote_namespaces": {"smartlist.": "smartlist"},
        "plugins": {
            "smartlist": {
                "version": "0.1.0",
                "description": "LLM-powered active work-domain grouping and recent smart session list.",
                "core_api": ">=1.0,<2.0",
                "runtime": "python-venv",
                "commands": ["smartlist", "sl"],
                "entrypoint": str(entrypoint),
                "rpc_args": ["--rpc-stdio"],
                "describe_file": str(plugin_src / "describe.json"),
                "skills_dir": str(plugin_src / "skills"),
                "session_hide_prefixes": ["[corral-smartlist:"],
                "remote_namespaces": ["smartlist."],
                "external_dependencies": [],
                "plugin_dir": str(plugin_src),
                "enabled": True,
                "source": {"path": str(plugin_src), "type": "local"},
            }
        },
    }
    index_path.write_text(json.dumps(index_data, indent=2), encoding="utf-8")
    (plugins_dir / ".defaults-seeded.json").write_text(
        json.dumps({"seeded": ["smartlist"]}), encoding="utf-8"
    )

    now = time.time()
    group_specs = [
        ("grp_auth_lock", "Auth & Session Lock", "Concurrent cookie refresh lock, review & auth docs", [0, 1, 7]),
        ("grp_api_perf", "Public API & Performance", "Rate limiting, CSV export & dashboard query tuning", [2, 4, 5]),
        ("grp_mobile_docs", "Mobile UI & Onboarding", "Dark mode fixes & getting-started guide", [3, 6]),
    ]
    groups = {}
    assignments = {}
    for gid, name, desc, idxs in group_specs:
        valid_idxs = [i for i in idxs if i < len(keys)]
        if not valid_idxs:
            continue
        latest_active = max(now - SESSIONS[i]["age"] for i in valid_idxs)
        groups[gid] = {
            "name": name,
            "desc": desc,
            "status": "active",
            "parent_domain_id": None,
            "parent_domain_name": None,
            "locked_name": True,
            "created_at": now - 3600.0,
            "last_active_at": latest_active,
            "split_checked_count": 0,
            "split_cooldown_until": 0.0,
            "last_split_at": 0.0,
            "last_collapse_at": 0.0,
            "split_children": [],
        }
        for i in valid_idxs:
            assignments[keys[i]] = {
                "group_id": gid,
                "input_fp": f"demo-{i}",
                "title_state": "stable",
                "source": "llm",
                "pinned": False,
                "assigned_at": now - 60.0,
            }

    smart_dir = corral_cfg / "smartlist"
    smart_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    state = {
        "schema_version": 1,
        "revision": 3,
        "updated_at": now,
        "last_consolidation_at": now,
        "groups": groups,
        "group_redirects": {},
        "assignments": assignments,
        "unassigned_since": {},
        "unassigned_fp": {},
        "unassigned_flushed_fp": {},
        "split_streaks": {},
        "failure_state": {
            "reason": None,
            "failed_at": 0.0,
            "cooldown_until": 0.0,
            "consecutive_failures": 0,
        },
        "source_signature": "",
    }
    (smart_dir / "groups.json").write_text(json.dumps(state, indent=2), encoding="utf-8")


def _corral_json(corral_bin: str, args: list[str], env: dict[str, str]) -> dict:
    proc = subprocess.run(
        [corral_bin, *args],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    payload = json.loads(proc.stdout)
    return payload.get("data") if isinstance(payload, dict) and isinstance(payload.get("data"), dict) else payload


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, required=True, help="loopback/LAN port for the demo host")
    args = parser.parse_args()
    home = _check_isolation()
    tmux_sandbox = tempfile.TemporaryDirectory(prefix="cmux-", dir="/tmp")
    tmux_root = tmux_sandbox.name
    os.environ["TMUX_TMPDIR"] = tmux_root
    _install_fake_subswap(home)
    keys, paths = write_fixtures_with_paths(home)
    live_tmux = _start_live_codex_tmux(home, keys, paths, tmux_root)

    corral_bin = _resolve_corral_bin()
    _seed_smartlist_demo(keys, corral_bin)
    env = {**os.environ, "TMUX_TMPDIR": tmux_root, "CORRAL_BIN": corral_bin}
    _corral_json(corral_bin, ["remote", "rename", HOST_NAME, "--json"], env)
    _corral_json(corral_bin, ["remote", "on", "--no-relay", "--port", str(args.port), "--force", "--json"], env)
    pair_data = _corral_json(corral_bin, ["remote", "pair", "--json"], env)
    url = str(pair_data.get("url") or "")
    print(json.dumps({"pair_url": url, "session_keys": keys}), flush=True)

    stop = False

    def _on_signal(_signum, _frame):
        nonlocal stop
        stop = True

    signal.signal(signal.SIGTERM, _on_signal)
    signal.signal(signal.SIGINT, _on_signal)

    try:
        while not stop:
            time.sleep(0.25)
    finally:
        subprocess.run([corral_bin, "remote", "off", "--quiet"], env=env, check=False)
        if live_tmux:
            subprocess.run(
                ["tmux", "-L", SOCKET_NAME, "kill-session", "-t", live_tmux],
                env=env,
                check=False,
            )
        tmux_sandbox.cleanup()
    return 0


if __name__ == "__main__":
    sys.exit(main())
