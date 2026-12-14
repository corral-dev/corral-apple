**语言：** [English](README.md) | 简体中文

<p align="center"><img src="docs/images/corral-icon.png" alt="Corral" width="112" height="112"></p>
<h1 align="center">Corral iPhone 与 Mac 客户端</h1>
<p align="center"><strong>无论身在何处，让你的 AI 编程助手持续推进。</strong></p>
<p align="center">
  配套 <a href="https://github.com/corral-dev/corral-tui">Corral</a> 的原生 Apple 客户端。<br>
  通过智能会话列表跨仓库、跨助手自动按工作领域归类，在精排 Pine Slate 对话视图与原生 Metal 实时 Agent 终端间自由切换，通过 Your Prompts 秒级跳转任意历史轮次，可视化跟踪工作流拓扑，随时查看配额余量并在手机端推进任务。
</p>

<p align="center">
  <a href="https://github.com/corral-dev/corral-apple/releases/latest"><img src="https://img.shields.io/github/v/release/corral-dev/corral-apple?color=256B4C&label=Mac%20release" alt="Mac 最新版本"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2017.5%2B-256B4C" alt="支持平台：macOS 26+ 与 iOS 17.5+">
  <a href="https://github.com/x0c/homebrew-tap"><img src="https://img.shields.io/badge/homebrew--cask-x0c%2Ftap%2Fcorral--mac-256B4C" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 许可"></a>
</p>

<h4 align="center"><a href="https://github.com/corral-dev/corral-apple/releases/latest">下载 Mac 公证 DMG</a> &nbsp;·&nbsp; <a href="#mac">Homebrew 安装</a> &nbsp;·&nbsp; <a href="#iphone">iPhone 编译指南</a></h4>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral Mac 客户端多栏分屏：并排展示对话流、圆角高亮代码卡片与展开的 Your prompts 跳转大纲" width="100%">
  </picture>
</p>

## 核心能力

<table>
<tr>
<td width="46%" valign="middle">

### 智能会话列表与动态工作领域归类

多线并行开发时，不再需要在按时间平铺的历史记录里反复翻找。在侧栏一键开启 **Smart（智能列表）**，即可借助宿主 `smartlist` 插件将横跨多个仓库与六大编程助手的相关会话按真实工作主题自动聚合。独创的**动态领域面积（Dynamic Domain Area）**机制会在某个主题冲刺期（`>= 9` 个活跃会话）自动细分为子领域，冷却后无感合并回父领域；配合 **36 小时活跃聚焦窗口 + 14 天休眠记忆**与本地离线 SWR 缓存，Mac 与 iPhone 均能零延迟切换并始终只呈现当下最需要关注的工作流。

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-smartlist-dark.png">
    <img src="docs/screenshots/mac-smartlist-light.png" alt="Corral Mac 客户端智能会话列表：将跨仓库、跨助手的 Claude Code、Codex 与 Pi 会话按语义工作领域自动分组" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 对话排版与原生 Metal 实时 Agent 终端同屏切换

在 macOS 上同时并排最多四个窗格，任意窗格均可一键切换于 Pine Slate 富文本对话与宿主 `tmux` 托管的**原生 Metal 实时 Agent 终端**之间——保留滚动位置、后续排队指令与运行态现场。

[Mac 安装说明 →](#mac)

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-terminal-dark.png">
    <img src="docs/screenshots/mac-terminal-light.png" alt="Corral Mac 端左栏查看 Claude Code 富文本排版对话，右栏直接操作 Metal 实时渲染的 Codex Agent TUI" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 「Your prompts」大纲跳转、代码框选与后续排队

长会话中展开悬浮 **Your prompts** 列表，无论当前是 Chat 模式还是实时终端模式都能一点精准跳转到该轮提问（「Back to latest message」一键回到底部）。代码块支持鼠标拖选高亮与一键 Copy，`:line` 路径直达 Finder，忙时按 `⌥↩` 自动排队下一条指令。

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral Mac 多栏分屏：左右并排展开 Your prompts 列表、圆角语法高亮代码块与侧栏会话过滤" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 实时工作流 DAG 拓扑与配额降级视图

在工作区窗格内直接查看 `corral workflow` 多阶段编排图：掌握已完成、运行中、等待确认及失败节点，审查结构化 JSON 输出与自动配额降级路线（如 `claude` → `codex`），并支持从指定节点断点续跑。

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-workflows-dark.png">
    <img src="docs/screenshots/mac-workflows-light.png" alt="Corral Mac 工作流视图：展示 24 节点并行审计图、单步 JSON 详情与断点续跑按钮" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 多助手账户配额余量实时监控

借助宿主 `subswap` 插件，随时在 Mac 与 iPhone 上一屏查看 Claude Code、Codex、Antigravity、OpenCode 等账号的 5 小时/7 天剩余配额百分比与刷新倒计时（只读安全访问，不改动本机凭证）。

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-quotas-dark.png">
    <img src="docs/screenshots/mac-quotas-light.png" alt="Corral 配额余量仪表盘：实时环形展示 Claude、Codex 与 Antigravity 多账户剩余额度" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 移动端重点分拣与离线缓存

外出时无需配置服务器即可在 iPhone 上掌控全部六大助手：同 Wi-Fi 自动局域网直连，出门切蜂窝网络自动走内置零配置 P2P NAT 打洞（`iroh`），也支持接入自建 [corral-relay](https://github.com/corral-dev/corral-relay)。未读（`●`）与等待回答（`?`）状态一目了然，首帧即展示本地缓存历史并支持跨会话全文检索。

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-sessions-dark.png">
    <img src="docs/screenshots/iphone-sessions-light.png" alt="Corral iPhone 会话列表：清晰展示各助手等待与未读状态" width="70%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 随手审代码、回提问与语音输入

采用 TextKit 流畅排版代码块与工具调用明细，直接点选或自定义回复助手的多项选择提问、发图片/文件或语音听写输入，并在自建中继开启 APNs 后通过通知直达对应会话。

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-chat-dark.png">
    <img src="docs/screenshots/iphone-chat-light.png" alt="Corral iPhone 对话界面：支持圆角代码卡片、工具进度与快捷发送" width="70%">
  </picture>
</td>
</tr>
</table>

**更多内建能力：**

- **跨助手全文搜索：** 一键搜索开发机上全部历史会话正文并直达现场。
- **内联 Mermaid / Graphviz / PlantUML 图表渲染：** 架构图与流程图直接按浅/深色样式呈现。
- **Mac 与 CLI 版本严格联动：** 启动或通过 Sparkle 自动更新 Mac 客户端时同步校准本机 `corral` CLI（保留开发者本地源码可编辑安装）。

---

## 支持配合以下六大助手

<p align="center">
  <kbd>Claude Code</kbd> &nbsp;
  <kbd>Codex</kbd> &nbsp;
  <kbd>OpenCode</kbd> &nbsp;
  <kbd>Cursor</kbd> &nbsp;
  <kbd>Pi</kbd> &nbsp;
  <kbd>Antigravity</kbd>
</p>

所有编程助手均实际运行于你的 macOS 或 Linux [Corral 开发机](https://github.com/corral-dev/corral-tui) 上。

---

## 安装

**Mac 客户端**通过 Homebrew Cask 或已签名公证 DMG 分发；**iPhone 客户端**目前提供 Xcode 源码测试版，暂未上架 App Store / TestFlight。

| 端别 | 环境要求 |
| --- | --- |
| Mac | macOS 26+（源码编译需配 macOS 26 SDK 的 Xcode） |
| iPhone | iOS 17.5+、Xcode、个人 Apple 开发者签名团队及真机 |
| 开发机 | macOS 或 Linux 上的 [Corral CLI](https://github.com/corral-dev/corral-tui#安装)，并至少装有一款助手 |

### Mac

通过 Homebrew Cask 安装（同时安装同版本 `corral` CLI）：

```bash
brew install --cask x0c/tap/corral-mac
```

或前往 [最新发布页](https://github.com/corral-dev/corral-apple/releases/latest) 下载 DMG 拖入「应用程序」。

<details>
<summary>已有 DMG 安装或使用 Homebrew 升级</summary>

```bash
brew install --cask --adopt x0c/tap/corral-mac
brew update && brew upgrade --cask x0c/tap/corral-mac
```

应用内每小时后台检查 Sparkle 更新并在退出后无感安装；若 `brew list` 版本号偶有滞后属正常现象，见 [Homebrew 官方说明](https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves)。

</details>

<details>
<summary>macOS 从源码构建安装</summary>

```bash
curl -fsSL https://raw.githubusercontent.com/corral-dev/corral-apple/main/install.sh | bash
```

默认安装到 `~/Applications`（可用 `CORRAL_APP_DIR` 指定路径）。

</details>

### iPhone

安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 后生成 `Corral.xcodeproj`：

```bash
git clone https://github.com/corral-dev/corral-apple.git
cd corral-apple
xcodegen generate
```

打开 `Corral.xcodeproj`，配置签名团队与 Bundle ID 后部署至真机。详情见 [构建与签名指南](docs/PUBLIC_BUILD_GUIDE.md)。

---

## 与开发机配对

```bash
brew install x0c/tap/corral
corral remote pair
```

打开客户端扫码或粘贴配对码即可连通（只读查看可加 `--readonly`）。同 Wi-Fi 下自动走局域网毫秒直连，切换蜂窝或外网后内置 `iroh` P2P NAT 打洞自动穿透并带无状态中继兜底，免自建服务器、免 VPN。请保持开发机唤醒。

### 自建中继与后台推送通知

如需将 P2P 打洞协调切至自建 `iroh-relay`，执行 `corral remote on --p2p-relay-url https://...`（或用 `--no-p2p` 关闭 P2P）。在仅放行 443 TCP 的严格网络或需要 iPhone 离线 APNs 推送时，也可自建 [Corral 中继](https://github.com/corral-dev/corral-relay#quick-start) 并配置与你签名匹配的 APNs 凭据。开源构建永不内置维护者私人共享中继。

---

## 隐私与支持

- 局域网、P2P（`iroh`）与中继链路均全程端到端加密（`X25519 + ChaCha20-Poly1305`，在支持的系统上自动升级后量子混合加密 `X-Wing ML-KEM-768 + ML-DSA-65`），任何中继节点仅可见路由 ID、连接时间与流量字节数。
- 密钥存放在 Apple 钥匙串，本地缓存仅留存本机。详见 [PRIVACY.md](PRIVACY.md)。
- **更多资源：** [构建与签名指南](docs/PUBLIC_BUILD_GUIDE.md) · [问题反馈](https://github.com/corral-dev/corral-apple/issues/new/choose) · [参与贡献](CONTRIBUTING.md) · [贡献者协议](CLA.md) · [漏洞私密报告](https://github.com/corral-dev/corral-apple/security/advisories/new)

## 相关工具

| 仓库 | 说明 |
| :--- | :--- |
| **[corral-tui](https://github.com/corral-dev/corral-tui)** | 终端工作台、实时 TUI 托管、A2A 协同、工作流与宿主 CLI。 |
| **[corral-relay](https://github.com/corral-dev/corral-relay)** | 可自建的端到端加密 WebSocket 中继及 APNs 推送桥接服务。 |
| **[subswap](https://github.com/x0c/subswap)** | 无需退出登录，一站式查看剩余额度并切换 Claude Code、Codex、Cursor、Kimi Code、OpenCode、Command Code 与 Antigravity 账号。 |
| **[agentsync](https://github.com/x0c/agentsync)** | 从单一真实来源向各编程助手统一同步 `AGENTS.md`、`CLAUDE.md`、Skills 与 MCP 配置。 |
| **[agent-doc-skills](https://github.com/x0c/agent-doc-skills)** | 为仓库构建可导航文档体系的技能集（`doc-init`、`doc-update`、`doc-compact`），减少助手每次重新摸索仓库。 |
| **[seshkit](https://github.com/x0c/seshkit)** | 解析并导出 Claude Code、Codex、OpenCode、Cursor、Pi 与 Antigravity 的本地历史记录。 |

## 许可

[GPL-3.0-only](LICENSE)。`Corral` 名称与草帽花朵图标受 [BRAND_POLICY.md](BRAND_POLICY.md) 约束。第三方声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
