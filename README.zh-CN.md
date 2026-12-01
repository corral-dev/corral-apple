**语言：** [English](README.md) | 简体中文

<p align="center"><img src="docs/images/corral-icon.png" alt="Corral" width="112" height="112"></p>
<h1 align="center">Corral iPhone 与 Mac 客户端</h1>
<p align="center"><strong>无论身在何处，让你的 AI 编程助手持续推进。</strong></p>
<p align="center">
  配套 <a href="https://github.com/corral-dev/corral-tui">Corral</a> 的原生 Apple 客户端。<br>
  在 Mac 与 iPhone 上流畅阅读排版对话、框选高亮代码块、切换原生 Metal 实时终端、可视化监控工作流拓扑，随时响应提问并追加任务。
</p>

<p align="center">
  <a href="https://github.com/corral-dev/corral-apple/releases/latest"><img src="https://img.shields.io/github/v/release/corral-dev/corral-apple?color=256B4C&label=Mac%20release" alt="Mac 最新版本"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2017%2B-256B4C" alt="支持平台：macOS 26+ 与 iOS 17+">
  <a href="https://github.com/x0c/homebrew-tap"><img src="https://img.shields.io/badge/homebrew--cask-x0c%2Ftap%2Fcorral--mac-256B4C" alt="Homebrew Cask"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 许可"></a>
</p>

<h4 align="center"><a href="https://github.com/corral-dev/corral-apple/releases/latest">下载 Mac 公证 DMG</a> &nbsp;·&nbsp; <a href="#mac">Homebrew 安装</a> &nbsp;·&nbsp; <a href="#iphone">iPhone 编译指南</a></h4>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral Mac 客户端多栏分屏：左侧与右侧并排展示不同助手对话、语法高亮代码块与会话列表" width="100%">
  </picture>
</p>

## 核心能力

<table>
<tr>
<td width="46%" valign="middle">

### Mac 多栏分屏与原生终端切换

在 macOS 上同时并排打开最多四个活跃会话窗格。任意窗格都可在精排 Pine Slate 对话视图与原生 Metal 加速实时终端之间即时切换，完整保留滚动位置与草稿内容。

[Mac 安装说明 →](#mac)

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-split-dark.png">
    <img src="docs/screenshots/mac-split-light.png" alt="Corral Mac 客户端分屏视图：展示语法高亮圆角代码卡片与实时侧栏" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 并行工作流拓扑与配额降级视图

直接在工作区窗格内实时查看 `corral workflow` 多阶段编排图。掌握已完成、运行中、等待确认及失败节点，审查结构化 JSON 输出、跨助手配额自动切换原因（如 `claude` → `codex`），并支持从指定步骤断点续跑。

</td>
<td width="54%">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-workflows-dark.png">
    <img src="docs/screenshots/mac-workflows-light.png" alt="Corral Mac 工作流拓扑视图：展示 24 个并行审查节点、配额降级与单步输出详情" width="100%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 移动端重点分拣与离线缓存

外出时通过局域网或自建 [corral-relay](https://github.com/corral-dev/corral-relay) 在 iPhone 上掌控六大助手状态：未读与等待处理徽标一目了然，按助手或项目快速筛选，本地缓存秒开回看历史记录。

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-sessions-dark.png">
    <img src="docs/screenshots/iphone-sessions-light.png" alt="Corral iPhone 会话列表：展示多个编程助手的未读和等待提示与快速筛选条" width="70%">
  </picture>
</td>
</tr>
<tr>
<td width="46%" valign="middle">

### 精细代码阅读、后续排队与随手回复

采用 TextKit 原生渲染圆角代码卡片（支持鼠标拖选高亮与一键 Copy）、Mac 上可点击 `:line` 文件路径在 Finder 中定位、展开结构化工具执行记录；助手繁忙时可先用后续队列排队（Mac 上按 `⌥↩`），当前轮次完成后自动顺接发出。

</td>
<td width="54%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/iphone-chat-dark.png">
    <img src="docs/screenshots/iphone-chat-light.png" alt="Corral iPhone 对话详情：展示清晰代码块、工具输出与输入栏" width="70%">
  </picture>
</td>
</tr>
</table>

**更多内建能力：**

- **APNs 实时提醒直达：** 在自建中继上配置 APNs 凭据，即可在助手等待确认或完成任务时推送到 iPhone，点击通知直达对应会话。
- **图片、文件与语音输入：** 支持发送本地图片、文件或语音转文字指令给远程开发机。
- **只读配额查看：** 宿主启用 [subswap](https://github.com/x0c/subswap) 后，可在客户端直接查看各助手剩余限额与重置时间。
- **Mac 与 CLI 版本同步：** 安装或通过 Sparkle 自动更新 Mac 客户端时，会自动同步更新宿主 `corral` CLI（不覆盖本地源码可编辑安装）。
- **零阻塞冷启动体验：** 本地已读对话首帧即渲染，无全屏转圈等待。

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

**Mac 客户端**提供 Homebrew Cask 与签名公证 DMG 直接下载。**iPhone 客户端**当前以 Xcode 源码测试版形式提供，暂未上架 App Store 或 TestFlight。

| 端别 | 系统与环境要求 |
| --- | --- |
| Mac | macOS 26+（源码编译需配置 macOS 26 SDK 的 Xcode） |
| iPhone | iOS 17+、Xcode、个人 Apple 开发者签名团队及真机 |
| 开发机 | macOS 或 Linux 上的 [Corral CLI](https://github.com/corral-dev/corral-tui#安装)，并已安装至少一个助手 |

### Mac

通过 Homebrew Cask 安装已签名公证的 Mac 应用（会一并安装同版本 `corral` 命令行）：

```bash
brew install --cask x0c/tap/corral-mac
```

或前往 [最新发布页](https://github.com/corral-dev/corral-apple/releases/latest) 下载 DMG 后拖入「应用程序」。

Mac 客户端与 `corral` CLI 保持版本号同步，命令行执行 `corral update` 时也会连带更新应用，应用内亦可通过 Sparkle 自动检查升级。

<details>
<summary>曾用 DMG 安装、后续改用 Homebrew 管理</summary>

将现有的 `/Applications/Corral.app` 纳管到 Homebrew：

```bash
brew install --cask --adopt x0c/tap/corral-mac
```

后续更新：

```bash
brew update && brew upgrade --cask x0c/tap/corral-mac
```

因内建 Sparkle 更新可能先于 Homebrew cask 更新，若 `brew` 显示版本号略滞后属正常现象，无需频繁用 `--force` 覆盖。详情见 [Homebrew 官方说明](https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves)。

</details>

<details>
<summary>macOS 从源码一键构建安装</summary>

确认已安装 Xcode 与 Command Line Tools 后执行：

```bash
curl -fsSL https://raw.githubusercontent.com/corral-dev/corral-apple/main/install.sh | bash
```

默认安装到 `~/Applications`，可通过设置 `CORRAL_APP_DIR` 指定目录。

</details>

### iPhone

安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 后克隆仓库并生成 Xcode 工程：

```bash
git clone https://github.com/corral-dev/corral-apple.git
cd corral-apple
xcodegen generate
```

打开 `Corral.xcodeproj`，将 Signing Team 与 Bundle Identifier 改为你的个人标识即可编译至 iPhone 真机。共享钥匙串组与通知扩展配置见 [构建与签名指南](docs/PUBLIC_BUILD_GUIDE.md)。

---

## 与开发机配对

在运行编程助手的开发机上运行：

```bash
brew install x0c/tap/corral
corral remote pair
```

在同一局域网下用 Mac 或 iPhone 客户端扫码或粘贴配对码即可使用（若仅需旁观查看，可加 `--readonly`）。请保持开发机唤醒，以保证后台助手与远程服务持续在线。

### 跨网络访问

如在外出网段访问，请自行部署 [Corral 中继](https://github.com/corral-dev/corral-relay#quick-start) 并在开发机配置你的 `wss://` 地址（开源构建不内置公共共享中继）。若需后台推送，在中继端填写与你应用签名相匹配的 APNs 凭据即可。

---

## 隐私与支持

- 所有远程会话数据与推送内容全程端到端加密，中继仅可见路由标识、连接时间与流量大小。
- 设备密钥存放在系统钥匙串，本地缓存仅留存在当前设备上。详见 [PRIVACY.md](PRIVACY.md)。
- **文档与反馈：** [构建与签名指南](docs/PUBLIC_BUILD_GUIDE.md) · [报告问题或建议](https://github.com/corral-dev/corral-apple/issues/new/choose) · [参与贡献](CONTRIBUTING.md) · [贡献者协议](CLA.md) · [安全漏洞私密报告](https://github.com/corral-dev/corral-apple/security/advisories/new)

## 相关工具

| 仓库 | 说明 |
| :--- | :--- |
| **[corral-tui](https://github.com/corral-dev/corral-tui)** | 终端工作台与开发机守护 CLI，支持 Claude Code、Codex、OpenCode、Cursor、Pi 与 Antigravity。 |
| **[corral-relay](https://github.com/corral-dev/corral-relay)** | 可自建的端到端加密 WebSocket 中继及 APNs 推送桥接服务。 |
| **[subswap](https://github.com/x0c/subswap)** | 无需退出登录，一站式查看剩余额度并切换 Claude Code、Codex、Cursor、Kimi Code、OpenCode、Command Code 与 Antigravity 账号。 |
| **[agentsync](https://github.com/x0c/agentsync)** | 从单一真实来源向各编程助手统一同步 `AGENTS.md`、`CLAUDE.md`、Skills 与 MCP 配置。 |
| **[agent-doc-skills](https://github.com/x0c/agent-doc-skills)** | 为仓库构建可导航文档体系的技能集（`doc-init`、`doc-update`、`doc-compact`），减少助手每次重新摸索仓库。 |
| **[sesskit](https://github.com/x0c/sesskit)** | 解析并导出 Claude Code、Codex、OpenCode、Cursor、Pi 与 Antigravity 的本地历史记录。 |

## 许可

[GPL-3.0-only](LICENSE)。`Corral` 名称与草帽花朵图标素材受 [品牌政策](BRAND_POLICY.md) 约束。第三方依赖声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
