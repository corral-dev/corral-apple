**Languages:** English | [简体中文](README.zh-CN.md)

<p align="center"><img src="docs/images/corral-icon.png" alt="Corral" width="112" height="112"></p>
<h1 align="center">Corral for iPhone and Mac</h1>
<p align="center"><strong>Keep your coding agents moving, wherever you are.</strong></p>
<p align="center">
  Native Apple clients for <a href="https://github.com/corral-dev/corral-tui">Corral</a>.<br>
  Organize active work across repos and runtimes with Smart Session Lists, switch between rich Markdown chat and live Metal agent terminals, jump straight to any turn via Your Prompts, inspect multi-step workflow graphs, monitor account quotas, and answer prompts from your phone.
</p>

<p align="center">
  <a href="https://github.com/corral-dev/corral-apple/releases/latest"><img src="https://img.shields.io/github/v/release/corral-dev/corral-apple?color=256B4C&label=Mac%20release" alt="Latest Mac release"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2017.5%2B-256B4C" alt="Platforms: macOS 26+ and iOS 17.5+">
  <a href="https://github.com/x0c/homebrew-tap"><img src="https://img.shields.io/badge/homebrew--cask-x0c%2Ftap%2Fcorral--mac-256B4C" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 license"></a>
</p>

<h4 align="center"><a href="https://github.com/corral-dev/corral-apple/releases/latest">Download Mac DMG</a> &nbsp;·&nbsp; <a href="#mac">Homebrew Cask</a> &nbsp;·&nbsp; <a href="#iphone">iPhone Source Guide</a></h4>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral for Mac showing split-pane conversations, syntax-highlighted rounded code cards, and expanded Your prompts outline" width="100%">
  </picture>
</p>

## Features

<table>
<tr>
<td width="46%" valign="middle">

### Smart Session Lists & Dynamic Work Domains

Stop hunting through flat chronological histories when juggling parallel sprints. Enable **Smart** in the sidebar to group active sessions semantically by work domain across repositories and all six assistants—powered by the host's `smartlist` plugin. **Dynamic Domain Area** automatically splits busy workstreams (`>= 9` sessions) into focused sub-topics and collapses quiet ones back together, while a 36-hour live focus window with 14-day dormant memory keeps stale noise out of sight and offline SWR caching switches instantly on Mac and iPhone.

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-smartlist-dark.png">
    <img src="docs/screenshots/mac-smartlist-light.png" alt="Corral for Mac Smart Session List grouping related Claude Code, Codex, and Pi sessions across repositories into semantic work domains" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Side-by-Side Chat UI & Live Metal Agent Terminals

Open up to four panes on Mac and toggle any pane cleanly between rendered Pine Slate Markdown chat and your host's live interactive Agent TUI—rendered natively via Metal without dropping scroll state, queued drafts, or active `tmux` processes.

[Mac installation →](#mac)

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-terminal-dark.png">
    <img src="docs/screenshots/mac-terminal-light.png" alt="Corral for Mac with rendered Claude Code chat on the left beside a live Metal-rendered Codex terminal on the right" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Your Prompts Outline, Code Cards & Follow-Up Queue

Jump across long conversations cleanly: expand the floating **Your prompts** card (`4`) to leap to any prior prompt in **both** Chat view and live Terminal scrollback (`Back to latest` restores live tail). Select text freely inside syntax-highlighted code cards, click `:line` links to reveal files in Finder, and queue follow-ups (`⌥↩`) while agents are running.

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral for Mac showing two conversations side by side with expanded Your prompts outline cards and copyable rounded code blocks" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Live Workflow Graph & Quota Fallback

Monitor multi-phase `corral workflow` runs right inside a workspace pane. Track completed, running, waiting, and failed steps across assistants, inspect structured JSON step outputs, see automatic quota fallback routing (`claude` → `codex`), and resume from a specific step.

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-workflows-dark.png">
    <img src="docs/screenshots/mac-workflows-light.png" alt="Corral for Mac live 24-module workflow DAG graph alongside JSON output inspector and Resume from This Step" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Real-Time Multi-Assistant Quotas

Inspect read-only 5-hour and 7-day remaining quotas and countdowns across Claude Code, Codex, Antigravity, OpenCode, and Pi in real time via the host's [subswap](https://github.com/x0c/subswap) plugin—on both Mac (`⌘⇧Q` / toolbar gauge) and iPhone.

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-quotas-dark.png">
    <img src="docs/screenshots/mac-quotas-light.png" alt="Corral Account Quotas sheet displaying live ring gauges and reset timers across Claude, Codex, and Antigravity" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Smart Mobile Triage & Offline Cache

Keep moving from your iPhone: surface waiting (`?`) and unread (`●`) sessions first across all six assistants, filter by assistant or project over frame-0 offline cache, search history across sessions, and connect automatically over Wi-Fi, built-in zero-config P2P NAT traversal (`iroh`), or optional self-hosted [corral-relay](https://github.com/corral-dev/corral-relay).

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-sessions-dark.png">
    <img src="docs/screenshots/iphone-sessions-light.png" alt="Corral for iPhone session list with status cues and project/assistant filters" width="70%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Mobile Chat, Questions & Attachments

Read clean syntax-highlighted code blocks on the go, answer interactive multi-select or custom agent questions, dictate voice instructions, attach photos or files straight to the host, and jump directly to waiting sessions from APNs push alerts.

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-chat-dark.png">
    <img src="docs/screenshots/iphone-chat-light.png" alt="Corral for iPhone conversation view with code blocks and tool execution details" width="70%">
  </picture>
</td>
</tr>
</table>

**Also in the box:**

- **Full-text search across every assistant:** Query conversation history on your host cleanly without opening panes or interrupting live agents.
- **Inline Mermaid, Graphviz & PlantUML diagrams:** View architecture sketches right inline with dark/light rendering.
- **Zero-spinner offline-first launch:** Cached conversations render on frame 0 while live state syncs seamlessly in the background.
- **Synchronized CLI & Sparkle auto-updates:** Launching or updating Corral for Mac automatically installs/updates the matching `corral` CLI on your host without touching developer editable checkouts.

---

## Supported Assistants via Corral Host

<p align="center">
  <kbd>Claude Code</kbd> &nbsp;
  <kbd>Codex</kbd> &nbsp;
  <kbd>OpenCode</kbd> &nbsp;
  <kbd>Cursor</kbd> &nbsp;
  <kbd>Pi</kbd> &nbsp;
  <kbd>Antigravity</kbd>
</p>

All assistants run natively on your macOS or Linux [Corral host](https://github.com/corral-dev/corral-tui).

---

## Install

The **Mac app** is available via Homebrew Cask or as a signed, notarized DMG download. The **iPhone app** is built from source with Xcode; public App Store and TestFlight builds are not available yet.

| Client | Requirements |
| --- | --- |
| Mac | macOS 26+ (source builds also need Xcode with macOS 26 SDK) |
| iPhone | iOS 17.5+, Xcode, your own signing team, and a physical iPhone |
| Host | [Corral CLI](https://github.com/corral-dev/corral-tui#install) on macOS or Linux with at least one installed coding assistant |

### Mac

Install via Homebrew Cask (automatically installs the matching `corral` CLI):

```bash
brew install --cask x0c/tap/corral-mac
```

Or download the [signed Mac DMG](https://github.com/corral-dev/corral-apple/releases/latest) and drag Corral to Applications.

<details>
<summary>Already installed via DMG, or updating via Homebrew</summary>

```bash
brew install --cask --adopt x0c/tap/corral-mac
brew update && brew upgrade --cask x0c/tap/corral-mac
```

Sparkle updates check hourly in the background and install cleanly on quit. Because in-app updates can move ahead of Homebrew's cask receipt, occasional version differences in `brew list` are expected; see [Homebrew's self-updating apps FAQ](https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves).

</details>

<details>
<summary>Build from source (macOS)</summary>

```bash
curl -fsSL https://raw.githubusercontent.com/corral-dev/corral-apple/main/install.sh | bash
```

Installs to `~/Applications` (override via `CORRAL_APP_DIR`).

</details>

### iPhone

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), clone, and generate `Corral.xcodeproj`:

```bash
git clone https://github.com/corral-dev/corral-apple.git
cd corral-apple
xcodegen generate
```

Open `Corral.xcodeproj`, choose your signing team and unique bundle identifiers, and deploy to your iPhone. See the [build and signing guide](docs/PUBLIC_BUILD_GUIDE.md) for the shared Keychain group and notification service extension.

---

## Pair with Your Host

```bash
brew install x0c/tap/corral
corral remote pair
```

Scan or paste the pairing code inside the app (`--readonly` for view-only access). On the same Wi-Fi network, Corral connects directly over LAN; when you switch to cellular or another network, built-in `iroh` P2P NAT traversal punches through automatically with stateless relay fallback—no server or VPN setup required. Keep the host awake so hosted agents remain reachable.

### Custom Relay & Push Alerts

To use your own stateless `iroh-relay` for P2P, pass `corral remote on --p2p-relay-url https://...` (or disable P2P with `--no-p2p`). For strict TCP-443-only networks or encrypted iPhone APNs background push notifications, you can also deploy your own [Corral relay](https://github.com/corral-dev/corral-relay#quick-start) and configure matching APNs credentials. Open-source builds never embed a maintainer-operated shared relay.

---

## Privacy & Help

- Every LAN, P2P (`iroh`), and relay session is end-to-end encrypted (`X25519 + ChaCha20-Poly1305`, plus post-quantum hybrid `X-Wing ML-KEM-768 + ML-DSA-65` on supported Apple OS versions); relays see only routing IDs, timestamps, and byte counts.
- Keys live in Apple Keychain; conversation caches stay strictly local on-device. See [PRIVACY.md](PRIVACY.md).
- **Links:** [Build & signing guide](docs/PUBLIC_BUILD_GUIDE.md) · [Issues](https://github.com/corral-dev/corral-apple/issues/new/choose) · [Contributing](CONTRIBUTING.md) · [CLA](CLA.md) · [Security](https://github.com/corral-dev/corral-apple/security/advisories/new)

## Related Tools

| Repository | Description |
| :--- | :--- |
| **[corral-tui](https://github.com/corral-dev/corral-tui)** | Local-first terminal cockpit, live TUI host, A2A messaging, workflows, and CLI. |
| **[corral-relay](https://github.com/corral-dev/corral-relay)** | Self-hosted, end-to-end encrypted relay and APNs bridge for connecting Corral across networks. |
| **[subswap](https://github.com/x0c/subswap)** | Check remaining quota and switch Claude Code, Codex, Cursor, Kimi Code, OpenCode, Command Code, and Antigravity accounts without logging out. |
| **[agentsync](https://github.com/x0c/agentsync)** | Sync `AGENTS.md`, `CLAUDE.md`, skills, and MCP configs across coding agents from one local source of truth. |
| **[agent-doc-skills](https://github.com/x0c/agent-doc-skills)** | Navigable project knowledge base skills (`doc-init`, `doc-update`, `doc-compact`) so coding agents do not rediscover your repo every session. |
| **[seshkit](https://github.com/x0c/seshkit)** | Parse and export local session transcripts from Claude Code, Codex, OpenCode, Cursor, Pi, and Antigravity. |

## License

[GPL-3.0-only](LICENSE). Corral's name and floral-hat artwork follow [BRAND_POLICY.md](BRAND_POLICY.md). Third-party notices: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
