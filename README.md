**Languages:** English | [简体中文](README.zh-CN.md)

<p align="center"><img src="docs/images/corral-icon.png" alt="Corral" width="112" height="112"></p>
<h1 align="center">Corral for iPhone and Mac</h1>
<p align="center"><strong>Keep your coding agents moving, wherever you are.</strong></p>
<p align="center">
  Native Apple clients for <a href="https://github.com/corral-dev/corral-tui">Corral</a>.<br>
  Review rich Markdown replies, drag-select inside syntax-highlighted code cards, switch to live Metal terminals, inspect workflow graphs, and answer agent prompts on the go.
</p>

<p align="center">
  <a href="https://github.com/corral-dev/corral-apple/releases/latest"><img src="https://img.shields.io/github/v/release/corral-dev/corral-apple?color=256B4C&label=Mac%20release" alt="Latest Mac release"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2017%2B-256B4C" alt="Platforms: macOS 26+ and iOS 17+">
  <a href="https://github.com/x0c/homebrew-tap"><img src="https://img.shields.io/badge/homebrew--cask-x0c%2Ftap%2Fcorral--mac-256B4C" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 license"></a>
</p>

<h4 align="center"><a href="https://github.com/corral-dev/corral-apple/releases/latest">Download Mac DMG</a> &nbsp;·&nbsp; <a href="#mac">Homebrew Cask</a> &nbsp;·&nbsp; <a href="#iphone">iPhone Source Guide</a></h4>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral for Mac showing a Claude Code session and a Codex review side by side, with syntax-highlighted code cards and session sidebar" width="100%">
  </picture>
</p>

## Features

<table>
<tr>
<td width="46%" valign="middle">

### Multi-Pane Mac Split View & Chat / Terminal Toggle

Open up to four live agent panes side by side across your host sessions. Switch any pane cleanly between rendered Pine Slate conversation cards and a Metal-backed live interactive terminal without losing scroll position or queued drafts.

[Mac installation →](#mac)

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral for Mac displaying side-by-side Claude Code and Codex panes with rounded syntax-highlighted code cards" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Live Workflow Graph & Fallback Routing

Inspect multi-step `corral workflow` runs right inside a workspace pane. Track completed, running, waiting, and failed steps across assistants, inspect structured JSON outputs, view automatic quota fallbacks (`claude` → `codex`), and resume from a specific step.

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-workflows-dark.png">
    <img src="docs/screenshots/mac-workflows-light.png" alt="Corral for Mac live 24-module workflow DAG graph alongside step details, JSON output, and Resume from This Step action" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Smart Mobile Triage & Filters

Monitor Claude Code, Codex, OpenCode, Cursor, Pi, and Antigravity sessions away from your desk. Surface waiting (`?`) and unread (`●`) sessions first, filter by assistant or project over offline-first cached history, and connect over LAN or your own [corral-relay](https://github.com/corral-dev/corral-relay).

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-sessions-dark.png">
    <img src="docs/screenshots/iphone-sessions-light.png" alt="Corral for iPhone showing multi-assistant session triage, status cues, and project filters" width="70%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### Rich Code Cards, Follow-Up Queue & Replies

Read native TextKit Markdown with syntax-highlighted rounded code cards, mouse drag-selection, one-click Copy, clickable `:line` file links that open in Finder on Mac, structured tool activity, and follow-up prompt queuing (`⌥↩` on Mac) while an agent is busy.

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-chat-dark.png">
    <img src="docs/screenshots/iphone-chat-light.png" alt="Corral for iPhone conversation view with code cards, tool calls, and composer" width="70%">
  </picture>
</td>
</tr>
</table>

**Also in the box:**

- **Direct push notifications:** Configure APNs on your self-hosted relay to receive alerts when an agent waits for confirmation or finishes a run—tapping the notification opens that session straight away.
- **Attachments & voice:** Send photos, files, or voice-to-text prompts directly into active sessions.
- **Usage limits:** View read-only assistant quota remaining and reset windows in the app when your host runs [subswap](https://github.com/x0c/subswap).
- **Synchronized CLI & auto-updates:** Launching or updating Corral for Mac automatically installs or updates the matching `corral` CLI on your host without overwriting editable developer checkouts, and checks updates silently via Sparkle.
- **Offline-first speed:** Cached conversation history hydrates on frame 0 so switching sessions feels instant even before live updates finish syncing.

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

Your agents continue running on a [Corral host](https://github.com/corral-dev/corral-tui) on macOS or Linux.

---

## Install

The **Mac app** is distributed via Homebrew Cask or as a signed, notarized DMG. The **iPhone app** is a source beta built with Xcode; public App Store and TestFlight builds are not available yet.

| Client | Requirements |
| --- | --- |
| Mac | macOS 26+ (building from source also requires Xcode with the macOS 26 SDK) |
| iPhone | iOS 17+, Xcode, your own Apple signing team, and a physical iPhone |
| Host | [Corral CLI](https://github.com/corral-dev/corral-tui#install) on macOS or Linux with at least one installed coding assistant |

### Mac

Install the signed Mac app via Homebrew Cask (also installs the matching `corral` CLI):

```bash
brew install --cask x0c/tap/corral-mac
```

Or download the [signed Mac DMG](https://github.com/corral-dev/corral-apple/releases/latest) and drag Corral to Applications.

Corral for Mac and the CLI share synchronized version numbers: `corral update` keeps `/Applications/Corral.app` aligned, and the Mac app self-updates via Sparkle.

<details>
<summary>Already installed via DMG, or updating with Homebrew</summary>

Register an existing `/Applications/Corral.app` with Homebrew:

```bash
brew install --cask --adopt x0c/tap/corral-mac
```

Update registered installs:

```bash
brew update && brew upgrade --cask x0c/tap/corral-mac
```

Because Sparkle also updates the app in place, Homebrew's recorded version can occasionally trail an in-app update—this is expected; avoid routine `--force` reinstalls. See [Homebrew's self-updating apps FAQ](https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves).

</details>

<details>
<summary>Build from source (macOS)</summary>

With Xcode and its command-line tools installed:

```bash
curl -fsSL https://raw.githubusercontent.com/corral-dev/corral-apple/main/install.sh | bash
```

Open Corral from `~/Applications` (override with `CORRAL_APP_DIR`).

</details>

### iPhone

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), clone the source, and generate the Xcode project:

```bash
git clone https://github.com/corral-dev/corral-apple.git
cd corral-apple
xcodegen generate
```

Open `Corral.xcodeproj`, choose your signing team and unique bundle identifiers, and build onto your iPhone. See the [build and signing guide](docs/PUBLIC_BUILD_GUIDE.md) for configuring the shared Keychain group and notification service extension.

---

## Pair with Your Host

On the machine running your agents:

```bash
brew install x0c/tap/corral
corral remote pair
```

Scan or paste the pairing code inside the app on the same Wi-Fi network (add `--readonly` for view-only access). Keep the host awake for agents and remote access to remain active.

### Access Outside Your Local Network

Run your own [Corral relay](https://github.com/corral-dev/corral-relay#quick-start) and point your host at its `wss://` endpoint. Open-source builds do not bundle a shared hosted relay. Configure matching APNs credentials on your relay to enable iPhone push alerts.

---

## Privacy & Help

- Remote session payloads and notifications are end-to-end encrypted; relays see only routing IDs, timestamps, and byte counts.
- Device keys live in Keychain; conversation caches remain strictly local on device. See [PRIVACY.md](PRIVACY.md).
- **Resources:** [Build and signing guide](docs/PUBLIC_BUILD_GUIDE.md) · [Report a bug or request a feature](https://github.com/corral-dev/corral-apple/issues/new/choose) · [Contributing](CONTRIBUTING.md) · [CLA](CLA.md) · [Security reporting](https://github.com/corral-dev/corral-apple/security/advisories/new)

## Related Tools

| Repository | Description |
| :--- | :--- |
| **[corral-tui](https://github.com/corral-dev/corral-tui)** | Local-first terminal workspace and host CLI for Claude Code, Codex, OpenCode, Cursor, Pi, and Antigravity. |
| **[corral-relay](https://github.com/corral-dev/corral-relay)** | Self-hosted, end-to-end encrypted relay and APNs bridge for connecting Corral across networks. |
| **[subswap](https://github.com/x0c/subswap)** | Check remaining quota and switch Claude Code, Codex, Cursor, Kimi Code, OpenCode, Command Code, and Antigravity accounts without logging out. |
| **[agentsync](https://github.com/x0c/agentsync)** | Sync `AGENTS.md`, `CLAUDE.md`, skills, and MCP configs across coding agents from one local source of truth. |
| **[agent-doc-skills](https://github.com/x0c/agent-doc-skills)** | Navigable project knowledge base skills (`doc-init`, `doc-update`, `doc-compact`) so coding agents do not rediscover your repo every session. |
| **[sesskit](https://github.com/x0c/sesskit)** | Parse and export local session transcripts from Claude Code, Codex, OpenCode, Cursor, Pi, and Antigravity. |

## License

[GPL-3.0-only](LICENSE). Corral's name and floral-hat artwork follow a separate [brand policy](BRAND_POLICY.md). Third-party notices: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
