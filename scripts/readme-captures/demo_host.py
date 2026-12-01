#!/usr/bin/env python3
"""Run an isolated Corral host that serves only fictional sample conversations.

Started by ``capture.py`` with a disposable ``HOME`` and state directories; it
never reads the developer's real assistant history, pairing state, tmux panes
or relay. It writes native-format history files for Claude Code, Codex and Pi,
creates a fresh host identity, mints a pairing code, prints one JSON line with
the pairing link and session keys, then serves until terminated.

Run with the CLI's Python environment and ``cli/src`` on ``PYTHONPATH``.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

# Isolation is set by the caller before this interpreter starts, because SessKit
# resolves runtime history paths from HOME at import time. Refuse to run otherwise.
_REQUIRED_ENV = ("HOME", "CORRAL_CACHE_DIR", "CORRAL_STATE_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME")
_FORBIDDEN_ENV = ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "OPENCODE_DATA_DIR", "PI_CODING_AGENT_DIR")

HOST_NAME = "Studio Mac"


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
]


def _claude_rows(sid: str, cwd: str, title: str, turns: list, start: float) -> list[dict]:
    rows: list[dict] = []
    parent = None
    ts = start
    base = {"isSidechain": False, "userType": "external", "cwd": cwd, "sessionId": sid,
            "version": "2.1.0", "gitBranch": "main"}
    for turn in turns:
        ts += 20
        if turn[0] == "user":
            row = {**base, "parentUuid": parent, "type": "user", "uuid": str(uuid.uuid4()),
                   "timestamp": _iso(ts), "message": {"role": "user", "content": turn[1]}}
            rows.append(row)
            parent = row["uuid"]
        elif turn[0] == "assistant":
            row = {**base, "parentUuid": parent, "type": "assistant", "uuid": str(uuid.uuid4()),
                   "timestamp": _iso(ts), "message": {
                       "id": f"msg_{uuid.uuid4().hex[:20]}", "type": "message", "role": "assistant",
                       "model": "claude-opus-4-1", "content": [{"type": "text", "text": turn[1]}],
                       "stop_reason": "end_turn"}}
            rows.append(row)
            parent = row["uuid"]
        else:
            _, name, tool_input, output = turn
            call_id = f"toolu_{uuid.uuid4().hex[:20]}"
            use = {**base, "parentUuid": parent, "type": "assistant", "uuid": str(uuid.uuid4()),
                   "timestamp": _iso(ts), "message": {
                       "id": f"msg_{uuid.uuid4().hex[:20]}", "type": "message", "role": "assistant",
                       "model": "claude-opus-4-1",
                       "content": [{"type": "tool_use", "id": call_id, "name": name, "input": tool_input}],
                       "stop_reason": "tool_use"}}
            result = {**base, "parentUuid": use["uuid"], "type": "user", "uuid": str(uuid.uuid4()),
                      "timestamp": _iso(ts + 2), "message": {"role": "user", "content": [
                          {"tool_use_id": call_id, "type": "tool_result", "content": output, "is_error": False}]},
                      "toolUseResult": {"stdout": output, "stderr": "", "interrupted": False}}
            rows += [use, result]
            parent = result["uuid"]
    rows.append({"type": "ai-title", "aiTitle": title, "sessionId": sid})
    return rows


def _codex_rows(sid: str, cwd: str, turns: list, start: float) -> list[dict]:
    rows: list[dict] = [{"timestamp": _iso(start), "type": "session_meta", "payload": {
        "id": sid, "timestamp": _iso(start), "cwd": cwd, "originator": "codex_cli_rs",
        "cli_version": "0.50.0", "source": "cli", "thread_source": "user", "model_provider": "openai"}}]
    ts = start
    for turn in turns:
        ts += 20
        if turn[0] in ("user", "assistant"):
            kind = "input_text" if turn[0] == "user" else "output_text"
            rows.append({"timestamp": _iso(ts), "type": "response_item", "payload": {
                "type": "message", "role": turn[0], "content": [{"type": kind, "text": turn[1]}]}})
        else:
            _, name, tool_input, output = turn
            call_id = f"call_{uuid.uuid4().hex[:16]}"
            rows.append({"timestamp": _iso(ts), "type": "response_item", "payload": {
                "type": "function_call", "name": name, "call_id": call_id,
                "arguments": json.dumps({"command": ["bash", "-lc", tool_input["command"]]})}})
            rows.append({"timestamp": _iso(ts + 2), "type": "response_item", "payload": {
                "type": "function_call_output", "call_id": call_id,
                "output": json.dumps({"output": output, "metadata": {"exit_code": 0}})}})
    rows.append({"timestamp": _iso(ts + 1), "type": "event_msg", "payload": {"type": "task_complete"}})
    return rows


def _pi_rows(sid: str, cwd: str, title: str, turns: list, start: float) -> list[dict]:
    rows: list[dict] = [{"type": "session", "version": 3, "id": sid, "timestamp": _iso(start), "cwd": cwd},
                        {"type": "session_info", "id": uuid.uuid4().hex[:8], "name": title, "timestamp": _iso(start)}]
    parent = rows[-1]["id"]
    ts = start
    for turn in turns:
        ts += 20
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


def _isolate_tmux_sandbox() -> tempfile.TemporaryDirectory[str]:
    """Point keepalive/liveness tmux sockets exclusively at a short isolated /tmp dir (parent + scan_worker)."""
    sandbox = tempfile.TemporaryDirectory(prefix="cmux-", dir="/tmp")
    tmux_root = sandbox.name
    sitecustomize = Path(tmux_root) / "sitecustomize.py"
    sitecustomize.write_text(
        "import os\n"
        "from pathlib import Path\n"
        "_tdir = os.environ.get('CORRAL_DEMO_TMUX_DIR')\n"
        "if _tdir:\n"
        "    from corral import keepalive, liveness\n"
        "    from corral.legacy_names import SOCKET_NAME\n"
        "    _orig = keepalive.tmux_env\n"
        "    def _iso_env(base=None):\n"
        "        e = _orig(base)\n"
        "        e['TMUX_TMPDIR'] = _tdir\n"
        "        return e\n"
        "    def _iso_exists(sock):\n"
        "        return sock == SOCKET_NAME and (Path(_tdir) / f'tmux-{os.getuid()}' / sock).exists()\n"
        "    keepalive.tmux_env = _iso_env\n"
        "    liveness._socket_may_exist = _iso_exists\n"
    )
    os.environ["CORRAL_DEMO_TMUX_DIR"] = tmux_root
    cur_pp = os.environ.get("PYTHONPATH", "")
    os.environ["PYTHONPATH"] = f"{tmux_root}{os.pathsep}{cur_pp}" if cur_pp else tmux_root
    from corral import keepalive, liveness
    from corral.legacy_names import SOCKET_NAME

    orig_tmux_env = keepalive.tmux_env

    def _isolated_tmux_env(base=None):
        env = orig_tmux_env(base)
        env["TMUX_TMPDIR"] = tmux_root
        return env

    def _isolated_socket_exists(socket: str) -> bool:
        return socket == SOCKET_NAME and (Path(tmux_root) / f"tmux-{os.getuid()}" / socket).exists()

    keepalive.tmux_env = _isolated_tmux_env
    liveness._socket_may_exist = _isolated_socket_exists
    return sandbox


def _start_live_codex_tmux(home: Path, keys: list[str], paths: dict[str, Path]) -> str | None:
    """Launch an isolated tmux pane displaying a synthetic live Codex TUI for capture."""
    import shutil
    import subprocess

    if not shutil.which("tmux") or len(keys) < 2:
        return None
    codex_key = keys[1]
    codex_sid = codex_key.split(":", 1)[1]
    rollout_path = str(paths[codex_key])
    from corral import keepalive

    keepalive._ensure_config_file()
    name = keepalive.session_name("codex", codex_sid)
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
    subprocess.run(
        [*keepalive.tmux_argv(), "new-session", "-d", "-s", name, "-x", "64", "-y", "28",
         sys.executable, str(tui_script)],
        env=keepalive.tmux_env(),
        check=True,
    )
    for _ in range(20):
        if Path(claim_path).is_file():
            break
        time.sleep(0.1)
    return name


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--port", type=int, required=True, help="loopback/LAN port for the demo host")
    args = parser.parse_args()
    home = _check_isolation()
    tmux_sandbox = _isolate_tmux_sandbox()
    _install_fake_subswap(home)
    keys, paths = write_fixtures_with_paths(home)
    live_tmux = _start_live_codex_tmux(home, keys, paths)

    from corral import plugins
    from corral.remote import config as remote_config
    from corral.remote import crypto, pairing

    plugins.ensure_default_official_plugins(sync_skills=False, ensure_dependencies=False)
    state = remote_config.load_state()
    state.host_name = HOST_NAME
    state.relay_enabled = False
    state.relay_url = ""
    state.local_enabled = True
    state.local_port = args.port
    state.wanted = True
    remote_config.save_state(state)
    public_key = crypto.public_key_bytes(remote_config.load_or_create_identity())
    code = crypto.new_pairing_code()
    remote_config.write_pairing(code, 600)
    url = pairing.build_payload(state, code, public_key, args.port)
    print(json.dumps({"pair_url": url, "session_keys": keys}), flush=True)

    import asyncio

    from corral.remote.daemon import RemoteDaemon

    try:
        asyncio.run(RemoteDaemon(remote_config.load_state()).run())
    except KeyboardInterrupt:
        pass
    finally:
        if live_tmux:
            import subprocess
            from corral import keepalive

            subprocess.run([*keepalive.tmux_argv(live_tmux), "kill-session", "-t", live_tmux],
                           env=keepalive.tmux_env(), check=False)
        tmux_sandbox.cleanup()
    return 0


if __name__ == "__main__":
    sys.exit(main())
