**Languages:** English | [简体中文](README.zh-CN.md)

<p align="center"><img src="docs/images/corral-icon.png" alt="Corral" width="112" height="112"></p>
<h1 align="center">Corral for iPhone and Mac</h1>
<p align="center"><strong>Keep your coding agents moving, wherever you are.</strong></p>

<p align="center">
  <a href="https://github.com/corral-dev/corral-apple/releases/latest"><img src="https://img.shields.io/github/v/release/corral-dev/corral-apple?color=256B4C&label=Mac%20release" alt="Latest Mac release"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2017%2B-256B4C" alt="Platforms">
  <a href="https://github.com/x0c/homebrew-tap"><img src="https://img.shields.io/badge/homebrew--cask-x0c%2Ftap%2Fcorral--mac-256B4C" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 license"></a>
</p>

Read live replies, answer agent questions, and send the next instruction to Claude Code, Codex, OpenCode, Cursor, Pi, or Antigravity from a native Apple client. Your agents run on a [Corral host](https://github.com/corral-dev/corral-tui) on macOS or Linux.

- **See who needs you.** Track all six assistants in one session list with matching waiting, working, and unread indicators.
- **Work side by side.** Open up to four panes on Mac and switch any pane between rich Markdown chat and the agent's live terminal.
- **Read code cleanly.** Syntax-highlighted rounded code cards with drag-selection and one-click Copy, inline Mermaid/PlantUML diagrams, and clickable file paths (`:line` opens in Finder).
- **Queue follow-ups & check quotas.** Press `⌥↩` on Mac (or use the Send menu) to queue follow-ups while an agent is busy, and view read-only usage limits when supported on your host.
- **Find work fast.** Filter by assistant or project with offline-first warm history, or search full conversation text across sessions.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral for Mac showing a Claude Code session and a Codex review side by side, with syntax-highlighted code cards and session sidebar" width="100%">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-sessions-dark.png">
    <img src="docs/screenshots/iphone-sessions-light.png" alt="Corral for iPhone showing the session list with fictional development sessions across all six assistants" width="45%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-chat-dark.png">
    <img src="docs/screenshots/iphone-chat-light.png" alt="Corral for iPhone showing a code review conversation with syntax-highlighted code and tool activity" width="45%">
  </picture>
</p>

## Install

The **Mac app** is available via Homebrew Cask or as a signed, notarized DMG download. The **iPhone app** is a source beta built with Xcode; public App Store and TestFlight downloads are not available yet.

| Client | Requirements |
| --- | --- |
| Mac | macOS 26+ (building from source also needs Xcode with the macOS 26 SDK) |
| iPhone | iOS 17+, Xcode, your own signing team, and a physical iPhone |
| Host | [Corral CLI](https://github.com/corral-dev/corral-tui#install) on macOS or Linux, with at least one installed coding assistant |

### Mac

Install the signed Mac app with Homebrew (this also installs the matching `corral` CLI):

```bash
brew install --cask x0c/tap/corral-mac
```

Or download the [signed Mac DMG](https://github.com/corral-dev/corral-apple/releases/latest) and drag Corral to Applications.

The Mac app and CLI share synchronized version numbers: on launch and after in-app updates, Corral keeps the matching CLI installed and up to date (developer source checkouts are never overwritten), and `corral update` keeps `/Applications/Corral.app` synchronized. The built-in updater checks hourly, downloads in the background, and installs when you quit.

<details>
<summary>Already installed via DMG, or updating with Homebrew</summary>

Register an existing `/Applications/Corral.app` with Homebrew:

```bash
brew install --cask --adopt x0c/tap/corral-mac
```

Update registered installs with:

```bash
brew update && brew upgrade --cask x0c/tap/corral-mac
```

The built-in updater remains active alongside Homebrew. If Homebrew shows an older recorded version after an in-app update, that is expected; avoid `--force` as a routine fix so it does not downgrade a newer app. Pairing and settings are preserved. See [how Homebrew handles self-updating apps](https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves).

</details>

<details>
<summary>Build from source</summary>

With Xcode and its command-line tools installed:

```bash
curl -fsSL https://raw.githubusercontent.com/corral-dev/corral-apple/main/install.sh | bash
```

Open Corral from `~/Applications`. Set `CORRAL_APP_DIR` to install into another directory.

</details>

### iPhone

Install [XcodeGen](https://github.com/yonaskolb/XcodeGen), clone the source, and generate the Xcode project:

```bash
git clone https://github.com/corral-dev/corral-apple.git
cd corral-apple
xcodegen generate
```

Open `Corral.xcodeproj`, select your signing team and unique bundle identifiers, and build for your iPhone. Follow the [build and signing guide](docs/PUBLIC_BUILD_GUIDE.md) for the shared Keychain group and notification extension. Push notifications require an Apple Developer membership.

## Pair with your host

On the machine running your agents:

```bash
brew install x0c/tap/corral
corral remote pair
```

If Corral is already installed, just run `corral remote pair`. [Other CLI installation options](https://github.com/corral-dev/corral-tui#install) are available.

On the same local network, open the Apple client and scan or paste the pairing code. Pairing lets the client read and act on your host's sessions; use `corral remote pair --readonly` for viewing only. Keep the code private. The host must stay awake for agents and remote access to keep running.

## Access from another network

Run your own [Corral relay](https://github.com/corral-dev/corral-relay#quick-start) and configure its `wss://` address on the host. Same-network access works directly without a relay. Open-source clients use your configured relay; a shared hosted relay is not included.

For iPhone push notifications, configure APNs on that relay with credentials matching your app identity. Without APNs, conversations still update live while the client is open.

## Privacy

Session traffic and notification text are end-to-end encrypted. The relay sees only routing identities, connection timing, and byte counts. Device keys are stored in Keychain; conversations can be cached locally for reopening history. See [PRIVACY.md](PRIVACY.md).

## Help and contribute

- [Build and signing guide](docs/PUBLIC_BUILD_GUIDE.md)
- [Report a bug or request a feature](https://github.com/corral-dev/corral-apple/issues/new/choose)
- [Contributing](CONTRIBUTING.md) and the [contributor agreement](CLA.md)

Remove private conversations, machine addresses, and pairing credentials from public reports. For vulnerabilities, use [private security reporting](https://github.com/corral-dev/corral-apple/security/advisories/new).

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

[GPL-3.0-only](LICENSE). Corral's name and floral-hat artwork have a separate [brand policy](BRAND_POLICY.md). Dependencies and assistant-provider marks retain their own licenses and ownership; see [third-party notices](THIRD_PARTY_NOTICES.md).
