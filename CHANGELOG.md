# Changelog

Release notes are bilingual: English first, then complete Simplified Chinese.
Development adds entries under `## Unreleased`; at release time they become the
next version's section. A `Release: minor` or `Release: major` line requests a
larger version step; `Release: hold <reason>` keeps the changes unreleased until
the named acceptance is done.

## Mac 1.2.0 (247) / iPhone 1.2.0 (294)

### English

- Open shared Corral session links directly on Mac and iPhone.
- Create a custom runtime from New Session. Review plan results with diagrams and pause at checkpoints for decisions.
- Smart List refreshes after reconnecting, and unread dots clear as you view a session. Coco shows which memories are kept on hand and which are recalled as needed.
- Mac adds optional session previews on hover, reorganized settings and more consistent appearance switching. On iPhone, chat scrolls more smoothly and session taps are more reliable. Both platforms have new notification sounds and improved Markdown layout.

### 简体中文

- 在 Mac 和 iPhone 上可以直接打开分享的 Corral 会话链接。
- 新建会话时可以添加自定义运行时。查看计划结果时可以看图表，在需要决定的步骤停下来确认。
- 智能列表在重连后自动刷新，查看会话时会清除未读圆点。Coco 会标明哪些记忆常驻、哪些按需读取。
- Mac 可选开启悬停预览，设置重新分组，切换外观时窗口配色更一致。iPhone 聊天滚动更流畅，点选会话更可靠。两端均新增通知音，并改进了 Markdown 排版。

## Mac 1.1.5 (245) / iPhone 1.1.5 (291)

### English

- Added a host-authoritative Coco Settings toggle (off by default) across Mac and iPhone, and removed the legacy "Earlier in Coco" banner while handling the disabled state cleanly.
- Smart Session List sections now expand by default on Mac and iPhone, with the three-row preview truncation removed.
- Unified the Mac updater onto MacKitUpdater v0.9.7 for auto-downloaded update prompts.

### 简体中文

- Mac 与 iPhone 新增由宿主机统一下发的 Coco 设置开关（默认关闭），移除旧的「Earlier in Coco」横幅并妥善处理关闭状态。
- Mac 与 iPhone 智能会话列表分组全部默认展开，并移除三行预览截断。
- Mac 更新器统一迁移至 MacKitUpdater v0.9.7，支持自动下载更新提示。

## Mac 1.1.4 (244) / iPhone 1.1.4 (290)

### English

- Added auto-collapsed completed turn steps with a duration-only fold and dual toggle on Mac and iPhone, polished the turn-fold divider, and added an iPhone full-screen message reader.
- Pinned Coco as the first row in the Mac sidebar with `coco:main` preference, isolated Coco workspace sessions from Smart Session List, and removed the proactive warning banner above the composer.
- Adopted host-ordered Smart Session List sections with a single Other bucket and selection preservation across regrouping on Mac and iPhone, and added planner session-slot display, HITL gate actions, and Open Session wiring.
- Added skill completion ranking that prioritizes skill name and segment matches above descriptions with initial matching, normalized CR line endings and reconciled clipped or late broadcast user echoes, enforced monotonic session identity for same-key shells with scoped stale-alias eviction, and added lower-tier media cache fallback with same-instance rebinding.
- Fixed Mac overlay scrollers to use the shared scroller modifier when MacKitLifecycle is linked, reconciled the local CLI LaunchAgent without forced restarts while upgrading MacKit to 0.9.6, and added full Swift test gating to the pre-push hook.

### 简体中文

- Mac 与 iPhone 新增已完成回合自动折叠：仅显示耗时的折叠条与双向展开收起按钮，并优化折叠分隔线。iPhone 新增消息全屏阅读模式。
- Mac 侧边栏将 Coco 固定为会话列表第一行并优先进入 `coco:main`，同时从智能会话列表排除 Coco 工作区会话，并移除输入框上方的主动提醒警告横幅。
- Mac 与 iPhone 采用宿主下发的智能会话列表分组顺序，将唯一剩余分组统一为「其他」并在分组重组时保持选中项。规划器新增会话槽位展示、人工确认门禁操作与「打开会话」联动。
- 技能补全优先匹配技能名与分段并支持首字符匹配。规范化 CR 换行并处理被截断或延迟广播的用户回显对账。强化同键 Shell 会话身份的单调性与过期别名清理范围。新增低层级媒体缓存兜底与同实例重新绑定。
- 修复 Mac 在链接 MacKitLifecycle 时覆盖滚动条未复用共享修饰符的问题。本地 CLI LaunchAgent 协调不再强制重启，同时升级 MacKit 至 0.9.6。pre-push 钩子新增完整 Swift 测试门禁。

## Mac 1.1.3 (243) / iPhone 1.1.3 (289)

### English

- Unified the Coco personal assistant experience across Mac and iPhone with shared timeline, background jobs, and memory views, retiring the legacy standalone personal host.
- Animated regular and Smart Session List updates on Mac and iPhone, and refined the iPhone model picker sheet height cap for native presentation.
- Raised the inline chat Markdown rendering budget from 16 KB to 256 KB, reduced Mac conversation window resize jank, and fixed orphaned sidebar project filter pills and blank rows.
- Added catalog-aware model formatting with live model push updates and stale-alias protection, adopted native thin overlay scrollers via `MacKitLifecycle`, and enabled macOS Planner sheet and polling improvements.

### 简体中文

- 在 Mac 与 iPhone 端统一 Coco 个人助手体验，集成共享时间线、后台任务与记忆视图，并下线旧版独立个人助手宿主。
- 为 Mac 与 iPhone 的普通会话列表和智能会话列表补充平滑变动动画，并优化 iPhone 模型选择器弹窗高度上限。
- 将聊天内联 Markdown 渲染预算从 16 KB 提升至 256 KB，缓解 Mac 对话窗口缩放卡顿，并修复侧边栏项目快筛孤立 More 按钮与空白行问题。
- 支持基于目录的模型名格式化、实时模型推送与过期别名防护，通过 `MacKitLifecycle` 接入原生细覆盖滚动条，并补齐 macOS Planner 面板与轮询体验。

## Mac 1.1.2 (241) / iPhone 1.1.2 (287)

### English

- Synchronized version 1.1.2 with Corral CLI (previously 1.1.1), with no standalone code changes.

### 简体中文

- 与 Corral CLI 同步发布 1.1.2 版本（上一版本为 1.1.1），本端无独立代码改动。

## Mac 1.1.1 (240) / iPhone 1.1.1 (286)

### English

- Synchronized version 1.1.1 with Corral CLI (previously 1.1.0), with no standalone code changes.

### 简体中文

- 与 Corral CLI 同步发布 1.1.1 版本（上一版本为 1.1.0），本端无独立代码改动。

## Mac 1.1.0 (239) / iPhone 1.1.0 (285)

### English

- Unified the Corral CLI, Mac, and iPhone version line at 1.1.0 for synchronized releases.
- Adopted `MacKitUpdater` v0.8.1 with a Liquid Glass floating update prompt and widened composer trailing voice-to-send spacing.
- Redesigned Mac Plugins settings row alignment (removing PATH extensions), mapped unclaimed Command keys to Control in Agent TUI, and handled `Cmd+V` paste directly.
- Removed voice input surfaces from the iPhone Agent TUI and cleaned up retired workflow UI, models, RPCs, and localizations across Mac and iPhone.

### 简体中文

- 将 Corral CLI、Mac 与 iPhone 统一对齐至 1.1.0 版本线，实现三端同步发布。
- 升级接入 `MacKitUpdater` v0.8.1 Liquid Glass 悬浮更新提示，并优化输入栏语音与发送按钮间距。
- 重构 Mac 插件设置页行对齐并移除 PATH 扩展项，在 Agent TUI 中将未占用的 Command 快捷键映射为 Control 并直接处理 `Cmd+V` 粘贴。
- 移除 iPhone 端 Agent TUI 语音输入入口，并同步清理 Mac 与 iPhone 端已下线的 workflow 界面、模型、RPC 与多语言文案。

## Mac 1.0.34 (238) / iPhone 1.0.247 (284)

### English

- Fixed the Mac sidebar regression where long-pressing or dragging across an unselected session row flashed a dark Pine-green background, keeping native neutral gray selection across all mounted rows.
- Restricted green activity dots and working indicators strictly to active agent turns on Mac and iPhone, ignoring legacy idle `recent` markers and reconciling authoritative status directly from `session.watch`.
- Improved Mac Smart Session List interaction by tolerating slight pointer movement when clicking the group expand row.
- Refined iPhone session list and composer layout with centered sticky section headers, count badges aligned beside disclosure chevrons, upward-opening model pickers, and Smart Session List organizing progress.
- Brought built-in zero-config iroh P2P NAT traversal over QUIC and stateless HTTP push grant delivery to iPhone.

### 简体中文

- 修复 Mac 侧边栏长按或拖选未选中会话行时闪现深松绿背景的回归问题，确保所有已挂载行始终保持原生中性灰选中态。
- Mac 与 iPhone 端统一收紧绿点与运行中指示器仅在 Agent 实际执行回合时展示，忽略旧版空闲 `recent` 标记，并从 `session.watch` 直接对齐权威状态。
- 优化 Mac 智能会话列表的分组展开行点击体验，容忍按下至抬起期间的轻微指针位移。
- 优化 iPhone 会话列表与输入栏布局：吸顶分组标题居中、计数紧贴折叠箭头、模型选择器向上弹出，并补齐智能会话列表整理进度显示。
- 为 iPhone 端补齐内置免配置 iroh P2P（QUIC）NAT 穿透与无状态 HTTP 推送授权投递能力。

## Mac 1.0.33 (237)

### English

- Fixed Smart Session List first-section header trailing inset and displayed organizing progress cleanly on Mac and iPhone.
- Synchronized with Corral CLI 1.0.33 (`tmux` upgrade self-healing and enhanced `host.diagnose` reporting).

### 简体中文

- 修复智能会话列表首个分组标题的右侧边距，并在 Mac 与 iPhone 端清晰展示整理进度。
- 与 Corral CLI 1.0.33 版本同步（`tmux` 依赖升级自愈与增强版 `host.diagnose` 诊断上报）。

## Mac 1.0.32 (236)

### English

- Added built-in zero-config iroh P2P NAT traversal over QUIC, Pro iroh-relay prewarm, and the stateless HTTP push grant client.
- Fixed unread status dots staying lit when clicking or focusing an already-open or split session pane on Mac by clearing unread locally and sending `session.markRead` to the host.
- Recorded the actual host RPC error code string in `ClientDiagnostics` and added Help → Copy Diagnostics on Mac to copy a sanitized local + remote host diagnostic bundle in one click.

### 简体中文

- 新增内置免配置 iroh P2P（QUIC）NAT 穿透、Pro iroh-relay 预热与无状态 HTTP 推送授权客户端。
- 修复 Mac 端点击或聚焦已打开/分屏中的会话时红点不消的问题，现在会立即本地清红点并向宿主机发送 `session.markRead`。
- 在 `ClientDiagnostics` 中记录宿主机返回的真实 RPC 错误码，并在 Mac 端「帮助 → 复制诊断信息」中新增一键复制本机与远程宿主机脱敏诊断包。

## Mac 1.0.31 (235)

### English

- Migrated bundle and Keychain identity to `com.caozc.corral` with automatic local defaults migration and added the sandboxed `CorralMacStore` target for Mac App Store readiness.
- Added Bonjour nearby host discovery for local pairing and automatic Relay-to-LAN upgrades when local connectivity recovers.
- Added animated GIF playback, an in-app image lightbox preview, and right-click copy actions in the Your prompts card on Mac.
- Fixed blank message rows in Mac conversation rendering and improved voice dictation meter feedback and immediate draft submission.
- Added offline-first desired-state model switching, faster full-text search and conversation loading, and collapsed/sticky section header status-dot rollups.

### 简体中文

- 完成应用标识与钥匙串前缀迁移至 `com.caozc.corral`（自动迁移本地偏好设置），并新增面向 Mac App Store 沙盒上架的 `CorralMacStore` 构建目标。
- 新增局域网 Bonjour 附近主机自动发现与免配置配对，并在网络恢复时自动从 Relay 升级回局域网直连。
- 新增聊天动图（GIF）播放与图片灯箱预览，并为 Mac 端「你的提示词」卡片补齐右键复制菜单。
- 修复 Mac 端对话偶发整行空白的渲染问题，并优化语音听写的音量反馈与草稿即时提交体验。
- 新增离线优先的期望状态模型切换，提升全文检索与对话加载速度，并补齐折叠/吸顶分组标题的状态圆点汇总。

## iPhone 1.0.246 (281)

### English

- Migrated bundle and Keychain identity to `com.caozc.corral` with automatic local defaults migration and added the sandboxed `CorralMacStore` target for Mac App Store readiness.
- Added Bonjour nearby host discovery for local pairing and automatic Relay-to-LAN upgrades when local connectivity recovers.
- Added animated GIF playback, an in-app image lightbox preview, and right-click copy actions in the Your prompts card on Mac.
- Fixed blank message rows in Mac conversation rendering and improved voice dictation meter feedback and immediate draft submission on Mac and iPhone.
- Added offline-first desired-state model switching, faster full-text search and conversation loading, and collapsed/sticky section header status-dot rollups.

### 简体中文

- 完成应用标识与钥匙串前缀迁移至 `com.caozc.corral`（自动迁移本地偏好设置），并新增面向 Mac App Store 沙盒上架的 `CorralMacStore` 构建目标。
- 新增局域网 Bonjour 附近主机自动发现与免配置配对，并在网络恢复时自动从 Relay 升级回局域网直连。
- 新增聊天动图（GIF）播放与图片灯箱预览，并为 Mac 端「你的提示词」卡片补齐右键复制菜单。
- 修复 Mac 端对话偶发整行空白的渲染问题，并优化 Mac 与 iPhone 端语音听写的音量反馈与草稿即时提交体验。
- 新增离线优先的期望状态模型切换，提升全文检索与对话加载速度，并补齐折叠/吸顶分组标题的状态圆点汇总。

## Mac 1.0.30 (225) / iPhone 1.0.245 (272)

### English

- On Mac and iPhone, connected hosts show only the coding agents installed on that host. Corral automatically tries the local network when connecting, without a separate setting.
- Smart Session List opens groups for sessions that need attention and keeps sessions with status dots visible in collapsed groups.
- On Mac, sidebar previews show conversation text even when sessions contain many tool calls, and close when the pointer leaves the session list. Group dividers stay in place on hover, and the Your prompts card adjusts its height to fit while you resize its width.
- Voice capture starts immediately and shows the mic level in the existing controls when the Pro voice plugin is available. On Mac, terminal dictation inserts text for review without submitting it.
- iPhone chat now renders math formulas and handles emphasis around Chinese and other East Asian punctuation more consistently. Smart Session List also loads its saved view offline and orders other recent sessions by recency.

### 简体中文

- Mac 和 iPhone 连接主机后，只显示该主机已安装的编程助手。连接时会自动尝试局域网，无需额外设置。
- 智能会话列表会为需要关注的会话展开分组；分组收起时，带状态圆点的会话依然可见。
- Mac 侧边栏预览在会话含有大量工具调用时也会显示对话正文，鼠标移出会话列表后自动关闭。悬停时分组分隔线保持稳定；「你的提示词」卡片可调宽度，高度随内容自动适配。
- 支持 Pro 语音插件时，录音立即开始，麦克风音量直接显示在现有控件上。Mac 终端听写会先插入文字供检查，不会自动提交。
- iPhone 对话新增数学公式渲染，并改善中文等东亚文字标点附近的加粗和斜体显示。智能会话列表也能离线载入已保存的视图，并按活跃时间排列其他近期会话。

## Mac 1.0.29 (224)

### English

- Added top-right-anchored edge and corner dragging on the macOS Your prompts card to adjust and persist its default width and height (double-click an edge or corner to reset).
- Added offline SWR snapshot caching and automatic fallback section expansion for Smart Session List, and interleaved Recent Other sessions by recency on Mac and iPhone.
- Upgraded Markdown rendering with math formula support, CJK emphasis normalization, and expanded CommonMark/GFM conformance coverage.
- Added Open-Core voice input plugin integration (with `⌘⇧M` dictation in chat and terminal on macOS when the Pro voice plugin is installed).

### 简体中文

- 为 Mac 端 Your prompts 悬浮小窗新增以右上角为锚点的左边缘、下边缘与左下角拖拽调大小功能，并持久化默认长宽（双击边缘或角点恢复默认）。
- 为 Mac 与 iPhone 端智能会话列表新增离线 SWR 快照缓存与兜底分组自动展开，并按最近活跃时间穿插排序其他近期会话。
- 升级 Markdown 渲染能力，新增数学公式渲染支持、中文标点加粗/斜体规范化与 CommonMark/GFM 回归测试覆盖。
- 接入 Open-Core 语音输入插件协议与界面入口（安装 Pro 语音插件后，Mac 端支持在对话与终端按 `⌘⇧M` 听写输入）。

## Mac 1.0.28 (223) / iPhone 1.0.244 (271)

### English

- Refined Smart Session List group headers across Mac and iPhone: larger bold titles with uniform vertical-bar styling, clearer inter-group spacing, and compact dynamic sizing when stacked in the macOS sticky section dock (fixing capped bottom-dock duplication and iOS sticky divider overlap).
- Fixed deleted sessions resurrecting in Smart Session List across Mac and iPhone.
- Included macOS sidebar hover preview teardown fixes and latest `ChatView` stability improvements.

### 简体中文

- 优化 Mac 与 iPhone 端智能分组标题排版：保留统一松绿竖条并加大加粗组名、拉开组间间距，macOS 顶部/底部粘性停靠栏堆叠时自动缩小字号与行高（同时修复底部停靠栏边界重复与 iOS 吸顶双分隔线问题）。
- 修复 Mac 与 iPhone 端智能会话列表中已删除会话重新出现的问题。
- 纳入 macOS 侧边栏悬停预览清理修复与最新的 `ChatView` 稳定性改进。

## iPhone 1.0.243 (270)

### English

- Included the latest `ChatView` timeline rendering fixes on iPhone.

### 简体中文

- 为 iPhone 同步纳入最新的 `ChatView` 对话时间线渲染修复。

## Mac 1.0.27 (222) / iPhone 1.0.242 (269)

### English

- Improved Smart Session List across Mac and iPhone with async refresh, reconnect watch recovery, fallback group members, stricter recency checks for live staging, and cleaner UI states.
- Surfaced plugin health issues inline and displayed any remaining issues after repair across Mac and iPhone.
- Added macOS sidebar session hover preview, a locate pill, and local CLI sync recovery.
- Fixed iPhone `ShellTerminalHost` grid divergence and repaint after terminal reset.

### 简体中文

- 优化 Mac 与 iPhone 端智能会话列表：支持异步刷新、断线重连自动恢复监听、分组回退成员展示、更严格的新会话暂存时间判断以及更干净的界面状态。
- 在 Mac 与 iPhone 端内联展示插件健康问题，并在修复后保留展示尚未解决的异常项。
- 为 macOS 客户端新增侧栏会话悬停预览、定位胶囊与本地 CLI 同步恢复能力。
- 修复 iPhone 端 `ShellTerminalHost` 在终端重置后的网格不一致与重绘问题。

## Mac 1.0.26 (221) / iPhone 1.0.241 (268)

### English

- Added the Smart Session List view across Mac and iPhone: when the host enables the `smartlist` plugin, the quick-filter pill becomes an on-demand `Smart` toggle with a `sparkles` icon, unified 1-level domain headers, Top-3 per-group progressive disclosure (`Show more` / `Show less`), live new-session staging, and a lightweight non-blocking organizing banner.
- Displayed the Corral brand name in the macOS empty workspace state.

### 简体中文

- 为 Mac 与 iPhone 新增智能会话列表：当主机启用 `smartlist` 插件时，原快捷筛选胶囊切换为按需唤醒的带图标「智能」开关（关闭零后台开销），采用统一视觉的一级领域分组头、每组前 3 条渐进展开（单点即展开/收起）、顶部新会话暂存区与非阻塞整理进度条。
- 在 macOS 空工作区状态中展示 Corral 品牌名称。

## Mac 1.0.25 (220) / iPhone 1.0.240 (267)

### English

- Fixed a macOS main-thread crash (`_postWindowNeedsUpdateConstraints`) when `NSTextView` resized during `NSDisplayCycle` drawing in the composer and capped message views.
- Fixed right-click in mouse-tracking Mac agent terminals so the session context menu opens reliably instead of being swallowed by the terminal view.
- Replaced dead-end search truncation with infinite-scroll pagination across Mac and iPhone.

### 简体中文

- 修复 macOS 输入框与封顶消息气泡中 `NSTextView` 在绘制阶段触发尺寸调整导致的主线程 `_postWindowNeedsUpdateConstraints` 闪退。
- 修复 Mac 助手终端开启鼠标追踪时右键被吞的问题，右键可稳定唤起会话上下文菜单。
- 将 Mac 与 iPhone 的搜索结果截断升级为无限滚动分页加载。

## Mac 1.0.24 (219)

### English

- Synchronized version 1.0.24 with Corral CLI (previously 1.0.23); no standalone code changes.

### 简体中文

- 与 Corral CLI 同步发布 1.0.24 版本（上一版本为 1.0.23），本端无独立代码改动。

## Mac 1.0.23 (218) / iPhone 1.0.239 (266)

### English

- Added a Settings toggle on Mac and iPhone to show or hide agent tool/activity steps in chat conversations.
- Automatically exchanged and pinned ML-DSA-65 identity keys on connect for zero-touch post-quantum E2EE v3 upgrades alongside full-platform `corral-tui` 1.0.23.

### 简体中文

- 在 Mac 与 iPhone 设置中新增「助手操作」显示开关，可按需在聊天界面展开或隐藏工具调用与执行过程。
- 连接时自动交换并绑定 ML-DSA-65 身份公钥，配合全平台版 `corral-tui` 1.0.23 实现后量子端到端加密 v3 无感升级。

## Mac 1.0.22 (217) / iPhone 1.0.238 (265)

### English

- Added post-quantum E2EE v3 (**XWing (ML-KEM-768)** hybrid key exchange + **ML-DSA-65** identity signatures) across `RemotePQCrypto`, `RemoteHandshake`, and `HostInfo`.
- Ordered project filter options most-recently-used first on both Mac and iPhone, and packed Mac sidebar project chips into a 2-row adaptive flow layout.

### 简体中文

- 在 `RemotePQCrypto`、`RemoteHandshake` 与 `HostInfo` 中新增后量子端到端加密 v3（**XWing (ML-KEM-768)** 混合密钥交换 + **ML-DSA-65** 身份签名）。
- 在 Mac 与 iPhone 上按最近使用时间优先排序项目筛选选项，并将 Mac 侧边栏项目筛选标签优化为两行自适应流式布局。

## Mac 1.0.21 (216) / iPhone 1.0.237 (264)

### English

- Added a subtle grayscale veil over inactive Mac split panes (`MacInactivePaneVeil`) matching the TUI's contrast-preserving dimming so the active pane stands out at a glance.
- Cleared stuck terminal prompt locating states immediately when streams are unavailable, superseded by Jump to latest, or when switching modes/closing the sheet.

### 简体中文

- 为 Mac 非活跃分屏新增轻柔灰度遮罩（`MacInactivePaneVeil`），与 TUI 保持一致的对比度弱化效果，一眼区分当前活跃分屏。
- 当终端流不可用、被「跳到最新」覆盖、切换视图模式或关闭弹窗时，立即清理卡住的提示词定位状态。

## Mac 1.0.20 (215)

### English

- Added bidirectional stacked sticky sidebar section headers rendered as fixed-frame overlays, a fixed Corral app icon in the sidebar footer switcher, and the simplified calligraphic cowboy hat brand icon.
- Packed New Session quick-project chips on Mac using exact measured button widths to keep both rows full, and rendered the empty workspace fallback instead of a blank white split when no panes are drawn.
- Synced live flags on attention events, preserved `corralID` and read state across migration, hardened terminal prompt locating lifecycle cleanup, and added the `.script` CLI channel for pure-Rust CLI synchronization.

### 简体中文

- 新增固定框架叠层渲染的双向堆叠吸顶侧边栏分组头、侧边栏底部固定 Corral 应用图标，以及全新简化手写牛仔帽品牌图标。
- 优化 Mac 新建会话弹窗的快捷项目按钮排版，按实测宽度紧密填充两行；无绘制分屏时展示空工作区占位视图，避免白屏。
- 同步关注事件中的存活标记、在迁移时保留 `corralID` 与已读状态、加固终端提示词定位状态清理，并新增 `.script` 通道以适配纯 Rust CLI 同步。

## Mac 1.0.19 (214) / iPhone 1.0.236 (263)

Mac 1.0.19 was not published; its changes ship in Mac 1.0.20 (215). iPhone 1.0.236 (263) shipped.

## Mac 1.0.18 (213)

### English

- Persist the Mac's explicit local host identity so same-machine loopback connections (`127.0.0.1`) remain available across Wi-Fi, VPN, and sleep changes.
- Increase loopback handshake and foreground probe tolerance to survive memory-pressure jitters without triggering reconnect storms, and automatically probe `/healthz` and revive a stopped or unresponsive local host daemon when stuck reconnecting.

### 简体中文

- 持久化 Mac 本机宿主身份，切换 Wi-Fi、VPN 或休眠唤醒后仍始终直连本机回环地址（`127.0.0.1`）。
- 放宽本机握手与前台探活容忍度以扛住内存紧张时的短暂抖动；卡在「正在重连」时自动探测 `/healthz` 并自愈拉起已退出或无响应的本地服务。

## Mac 1.0.17 (212)

Not published. Its changes ship in Mac 1.0.18 (213).

## Mac 1.0.16 (211) / iPhone 1.0.235 (262)

Mac 1.0.16 was not published; its changes ship in Mac 1.0.17 (212). iPhone 1.0.235 (262) shipped.

## Mac 1.0.15 (210) / iPhone 1.0.234 (261)

### English

- Fix an issue where checking for updates could restart the local host service and cause active sessions to disconnect and reconnect.
- Synchronize confirmed composer model and effort selections with the running session.
- Keep terminal content visible in narrow split panes by letting text shrink enough to fit the minimum grid.
- Improve quota rings with consistent sizing and separate indicators for each usage pool, so partial quota availability is visible.

### 简体中文

- 修复检查更新时误重启本地宿主服务、导致会话断联并显示「正在重连」的问题。
- 输入框的模型与推理档位切换在确认生效后同步显示。
- 窄分屏中的终端文字会缩小到足以容纳最小网格，尽量保留完整内容。
- 用量圆环尺寸统一，各额度池分别显示，部分额度暂不可用时也能看清其余额度。

## Mac 1.0.14 (209)

Not published. Its changes ship in Mac 1.0.15 (210).

## Mac 1.0.13 (208)

### English

- Mac: align the embedded agent TUI font size with Corral's 14 pt interface typography, follow both Interface Zoom and Session Text Size, scale the narrow-pane and wide-grid shrink floor proportionally so terminal text always zooms cleanly, and claim host sizing when adjusting zoom from Settings.

### 简体中文

- Mac：将内嵌助手 TUI 基准字号对齐至 14 pt（与 Corral Mac 正文字号一致），同时跟随「界面缩放」与「会话字体大小」缩放；窄分屏与外部宽网格下的字号下限改为随缩放比例自适应，不再卡死在 9 pt；在设置窗口调整缩放时也会主动同步终端尺寸。

## Mac 1.0.12 (207) / iPhone 1.0.233 (260)

### English

- Show the newest prompt, improve conversation recovery, preserve paused follow-ups, and fit the model label on iPhone. 显示最新提示词，改善对话恢复，保留暂停的后续消息，并优化手机模型名称。

### 简体中文

- Mac 与 iPhone：打开 Your prompts 或收到新提示词时，在列表底部显示最新一条；仍可向上滚动查看历史提示词。
- 改善重新连接后的对话恢复，并在会话迁移时保留暂停的后续消息。优化 iPhone 输入框中模型名称的紧凑显示与对齐。

## Mac 1.0.11 (206) / iPhone 1.0.232 (259)

### English

- Mac and iPhone: pin chat conversations reliably to the true bottom when opening a session or when content shrinks.
- iPhone: drive compact session opens atomically to eliminate empty detail bounce when switching sessions, alongside the interactive model and reasoning effort picker from Mac 1.0.10.

### 简体中文

- Mac 与 iPhone：修复打开会话或消息内容收缩时聊天列表未贴紧底部的问题。
- iPhone：以原子方式驱动紧凑模式下的会话切换以消除空白详情页回弹，并同步包含 Mac 1.0.10 的输入框模型与思维链强度选择器。

## Mac 1.0.10 (204)

### English

- Mac: add a restrained per-glyph rolling fade wave to the active pane's bottom title bar so the focused pane stands out immediately in multi-pane splits (pauses automatically when unfocused, inactive, or when Reduce Motion is enabled).
- Mac and iPhone: add an interactive model and reasoning effort picker to the composer backed by live `session.watch` catalogs, and polish composer typography, alignment, and native materials.
- Mac and iPhone: prevent expanding filtered sidebar/list sections from locking unfiltered section collapse; fix iPhone compact split view from stranding on an empty detail screen when switching sessions.

### 简体中文

- Mac：为激活面板的底栏标题新增克制的逐字滚动变浅波浪动效，多分屏下可一眼识别当前焦点面板（失焦、窗口非活跃或开启「减弱动态效果」时自动暂停）。
- Mac 与 iPhone：输入框新增可交互的模型与思维链强度选择器（由实时 `session.watch` 目录驱动），并优化输入框排版、对齐与原生材质。
- Mac 与 iPhone：修复筛选状态下展开分组后锁定非筛选折叠状态的问题；修复 iPhone 紧凑分栏在反复切换会话时偶发停留在空白详情页的问题。

## Mac 1.0.9 (203) / iPhone 1.0.231 (257)

### English

- Upgrade the chat composer across Mac and iPhone: `/` opens a clean Skill picker (`/name`) with portable cross-runtime invocation, `@` fuzzy-searches workspace files, the bottom bar displays the active model and reasoning effort identically on both Mac and iPhone, and oversized text pastes automatically collapse into removable `.txt` attachments (with an option to expand inline).
- Show agent activity as a compact list by default with tap-to-detail inspection.
- Improve session list and Mac sidebar scrolling responsiveness by scoping minute-tick timestamp updates and reducing layout overhead, and fix dark-mode text rendering and narrow wrapping in Mac chat.

### 简体中文

- 升级 Mac 与 iPhone 聊天输入框：输入 `/` 调出极简 Skill 选择列表（直接以 `/name` 展示并自动按运行时转译），输入 `@` 模糊引用工作区文件，底栏在 Mac 与 iPhone 端完整展示当前模型及思维链强度，超长文本粘贴自动折叠为可预览/可展开的 `.txt` 文件附件。
- 「助手操作」默认以紧凑列表展示，点击单项切换查看详情。
- 优化 Mac 侧栏与 iPhone 会话列表滚动与刷新性能（将分钟级时间刷新收窄到时间戳标签），并修复 Mac 聊天暗色文本渲染与窄宽换行问题。

## Mac 1.0.8 (202) / iPhone 1.0.230 (256)

### English

- Refine dark mode with clean cool-charcoal surfaces, crisp emerald accents, and restored pure-white light bubbles, unifying canvas backgrounds across the composer, Mac pane footers, and Agent TUI.
- iPhone and iPad: replace QuickLook with a floating gesture image viewer supporting pinch-to-zoom, drag-to-dismiss, and horizontal swiping across multiple images.
- iPhone and iPad: keep status-bar jumps to the top anchored in conversation history without snapping back on live updates, and reduce launch and streaming overhead.
- Mac: preserve native inset selection pills in the sidebar, unify Corral session IDs onto `<runtime>:<8-char>`, and refresh README capability showcases.

### 简体中文

- 优化暗色模式为干净无偏绿的微冷深炭灰底面与清透翠绿点缀，恢复浅色模式纯白消息气泡，并统一输入框、Mac 分屏底栏与 Agent TUI 的画布底色。
- iPhone 和 iPad：以悬浮手势看图器替代系统 QuickLook，支持双指缩放、下拉关闭及多图左右滑动切换。
- iPhone 和 iPad：点击状态栏回到顶部浏览历史时保持位置稳定、不被新消息拉回底部，并降低启动与实时流式渲染开销。
- Mac：恢复侧栏原生内缩选中胶囊边距，将会话引用 ID 统一为 `<runtime>:<8位短码>`，并更新 README 能力演示截图。

## Mac 1.0.7 (201) / iPhone 1.0.229 (250)

### English

- Adopt the Pine Slate palette, softer canvases, agent logos, and calmer reading rhythm across Mac and iPhone.
- Restore visible drag-selection highlights and trailing spacer hit-testing inside chat code blocks on Mac and iPhone, and isolate/coalesce high-throughput terminal bursts alongside throttled, staggered GPU teardown so agent terminals stay responsive under high memory load.
- Update CLI links to `corral-dev/corral-tui` and refresh Light/Dark Mac and iPhone README screenshots.

### 简体中文

- 在 Mac 与 iPhone 端统一切换为 Pine Slate 柔和配色、温暖画布质感、助手图标与更舒展的阅读节奏。
- 修复气泡代码块内鼠标拖选高亮被底色卡片遮挡及末尾留白误吞点击的问题，并隔离/合并高吞吐终端输出与对系统内存告警的节流错峰 GPU 释放，消除高内存负载下 Agent 终端冻住数秒的卡顿。
- 同步更新 CLI 仓库链接为 `corral-dev/corral-tui`，并重拍最新浅/深色 Mac 与 iPhone README 截图。

## Mac 1.0.6 (200)

### English

- Start faster, open recent unread conversations more quickly, and keep the app responsive when switching sessions, opening Settings, or resizing the sidebar.
- Open a session with one click when the Corral window is inactive, jump directly to the session from a notification, and count unread and waiting sessions on the app icon.
- Open workflows from their sessions and resume paused or interrupted runs. Reflect host plugin changes without reconnecting; show usage limits when the host's Subswap plugin is available.
- Improve Markdown rendering for code, tables, and mixed-language text. Keep prompt history in chronological order and avoid duplicate entries after sending images.

### 简体中文

- 加快启动和最近未读对话的打开速度，减少切换会话、打开设置或拖动侧栏时的卡顿。
- Corral 窗口在后台时，点一次会话就能打开；点击通知可直达对应会话；应用图标同时统计未读和等待处理的会话。
- 从对应会话打开工作流，可继续暂停或中断的运行。主机插件状态变化无需重连即可生效；主机启用 Subswap 插件后可查看用量限额。
- 改善 Markdown 代码、表格和中英文混排的显示。输入历史按发送时间排列，发送图片后不再重复记录同一条输入。

## Mac 1.0.5 (199)

### English

- Mac: fix clicking explicit Markdown file links in agent messages (absolute, relative, `~/`, `file://`, and `:line`/`#L...` targets) so local files reveal in Finder instead of failing with macOS error `-50`.
- Mac: open a read-only view of agent usage limits where your host supports it, show linked Markdown images inline below surrounding paragraphs, lists, or tables, and resume stopped sessions cleanly after host relocation without terminal reconnect freezes.

### 简体中文

- Mac：修复点击助手消息中显式 Markdown 文件链接（绝对路径、相对路径、`~/`、`file://` 及带 `:line`/`#L...` 后缀）时报 macOS `-50` 错误的问题，现在会直接在 Finder 中定位打开。
- Mac：连接支持此功能的主机时可查看助手用量与限额，在段落、列表或表格下方直接内联展示 Markdown 图片链接，并修复主机迁移后恢复已停止会话及重连终端卡住的问题。

## Mac 1.0.4 (198) / iPhone 1.0.228 (249)

Mac 1.0.4 was not published publicly; its Mac changes ship in Mac 1.0.5. iPhone 1.0.228 (249) shipped on AppShelf.

### English

- iPhone and iPad: paste copied images and files directly into the chat composer. Review or remove them before sending, without losing the text already in your draft.
- Mac, iPhone, and iPad: open a read-only view of agent usage limits where your host supports it.
- Mac, iPhone, and iPad: show linked Markdown images inline below their surrounding paragraphs, lists, or tables.
- Mac, iPhone, and iPad: resume stopped sessions after host relocation and avoid terminal freezes during reconnect.
- iPhone and iPad: choose whether agent sessions open in Chat or Terminal by default.

### 简体中文

- iPhone 和 iPad：将复制的图片和文件直接粘贴到聊天输入框。发送前可以预览或移除附件，已有草稿文字会保留。
- Mac、iPhone 和 iPad：连接支持此功能的主机时，可以查看助手用量和限额。
- Mac、iPhone 和 iPad：Markdown 中的图片链接会在对应段落、列表或表格下方直接显示图片。
- Mac、iPhone 和 iPad：修复主机迁移后无法恢复已停止会话的问题，并避免重连时终端卡住。
- iPhone 和 iPad：可选择进入助手会话时默认打开聊天或终端。

## Mac 1.0.3 (197) / iPhone 1.0.227 (248)

### English

- Mac & iPhone: press `Option+Return` (or choose Queue Follow-up from the send menu) to queue follow-up messages while an agent is busy, view queued items directly above the input bar, edit or remove them, and let them send automatically once the turn finishes.
- Mac & iPhone: stream live assistant replies progressively in chat view with automatic fallback when streaming is unavailable.
- Mac & iPhone: display and copy compact runtime-prefixed Corral IDs for sessions across lists, menus, and details.
- Mac & iPhone: reduce idle CPU and battery use by eliminating background redraw storms and redundant JSON decoding; copy the exported session JSON file path directly to the clipboard; show the latest message on the session preview line regardless of speaker.
- iPhone: refine the terminal shortcut row and function keypad to span the full keyboard width with unified key styling, aligned edges, and single-line compact labels, and center session-list empty states above the bottom search bar and keyboard.

### 简体中文

- Mac 与 iPhone：助手运行时按 `Option+Return`（或通过发送菜单选择排队追问）可将追问消息加入等待队列，在输入框上方直接查看、编辑或撤回排队消息，待当前轮次结束后自动发出。
- Mac 与 iPhone：对话视图支持实时流式展示助手回复内容，并在不可流式推送时自动回退。
- Mac 与 iPhone：在会话列表、菜单与详情中展示并支持复制简短的运行时前缀 Corral ID。
- Mac 与 iPhone：消除空闲重绘风暴与重复 JSON 解码以降低 CPU 与能耗；导出会话改为直接复制保存后的 JSON 文件路径到剪贴板；会话列表预览行统一展示最新一条消息，不再区分发言方。
- iPhone：优化终端快捷键栏与功能键盘布局，铺满键盘宽度、统一按键样式并对齐左右边缘，同时将单行紧凑按键标题与底部搜索栏/键盘上方的空状态居中对齐。

## Mac 1.0.2 (195) / iPhone 1.0.226 (240)

### English

- Mac: moved background CLI status, installation, upgrade, and remote restart subprocess execution and non-blocking pipe reads off `@MainActor`, resolving the app launch hang introduced in 1.0.1.
- Mac: resolved the user's login-shell `PATH` and common Node/runtime tool directories (`~/.local/share/nodejs/current*/bin`, `nvm`, `fnm`, `volta`, `mise`, `bun`, Homebrew, etc.) before running `corral` commands so CLI assistants such as `pi` and `claude` remain discoverable after UI upgrades and restarts.
- Mac & iPhone: session-list runtime filter controls now show only runtimes that are installed on the connected host, present in its unfiltered session list, or currently selected, hiding the trailing divider when no runtimes are shown.

### 简体中文

- Mac：将启动时检查、安装、升级与重启后台服务的 CLI 子进程调度及非阻塞管道读取全部移出 `@MainActor`，修复 1.0.1 启动即卡顿转圈无响应的问题。
- Mac：执行 `corral` 命令前主动解析用户登录交互 shell 的 `PATH` 并补充常见节点与工具目录（含 `~/.local/share/nodejs/current*/bin`、`nvm`、`fnm`、`volta`、`mise`、`bun`、Homebrew 等），避免经 UI 升级或重启后台后丢失 `pi`、`claude` 等运行时识别。
- Mac 与 iPhone：会话列表的运行时筛选栏仅展示已在本机安装、当前主机存在会话记录或正在被选中的运行时；无任何可筛选运行时时隐藏分隔线。

## Mac 1.0.1 (194)

### English

- Keep the Mac and CLI update versions in sync and surface session-stop feedback.
- Make split-view divider dragging smoother and reduce memory use by releasing hidden terminal surfaces and bounding media caches.
- Refresh the pairing screen and session filters. Runtime filters stay readable as the sidebar narrows.
- Improve composer wrapping, zoom and input-method behavior; support arbitrary file attachments and more consistent terminal colors.
- Update the app icon with a bold light contour.

### 简体中文

- Mac 与 CLI 版本同步更新，停止会话时提供反馈。
- 分屏分隔条拖动更顺滑；释放隐藏的终端渲染表面并限制媒体缓存大小，降低内存占用。
- 更新配对界面和会话筛选；侧栏缩窄时，运行时筛选仍保持可读。
- 改善输入区的换行、缩放和输入法体验，支持粘贴任意文件附件，并让终端配色更一致。
- 更新应用图标，加入醒目的浅色轮廓。

## Mac 1.0.0 (193)

### English

- Mac 1.0.0 opens the desktop client's stable 1.x line. Behavior is unchanged from Mac 0.3.179 (192): this release carries only the version bump. The iPhone client stays at 1.0.221.

### 简体中文

- Mac 1.0.0 开启桌面客户端的 1.x 稳定版本线。行为与 Mac 0.3.179 (192) 完全一致，本次发布只包含版本号跃升；iPhone 客户端保持 1.0.221。

## Mac 0.3.179 (192) / iPhone 1.0.221 (235)

### English

- Mac & iPhone: session list rows now show a compact agent loop count (`repeat` icon + number, scaled down as `1.2k` at 1,000+) with neutral 3-tier contrast (`1-3`, `4-30`, `>30`) and omit it when unavailable or zero.
- iPhone & iPad: unified the session list context menu and the conversation `…` menu around `Chat View` / `Agent Terminal` toggle wording, plain `Continue with` runtime labels, and `Export Session` (copying session JSON with toast feedback), added file-link preview (`media.file`), and switched chat bubbles to single-authority TextKit 1 layout.
- Mac: kept attached text hugging tight inside chat bubbles, restored cached container widths across layout updates, and aligned titlebar/menu-bar session actions (`MacWorkspace`, `MacSessionMenu`) with sidebar context menus.

### 简体中文

- Mac 与 iPhone：会话列表行新增紧凑的 agent loop 轮次指示器（`repeat` 图标加数字，1,000 起简写为 `1.2k`），采用三档中性对比度（`1-3`、`4-30`、`>30`），无数据或为 0 时隐藏。
- iPhone 与 iPad：统一会话列表长按/右键菜单与对话右上角 `…` 菜单的文案与单项操作（动态单行切换「对话视图」/「助手终端」、纯文本「用其他助手继续」、一键复制 JSON「导出会话」并带轻提示），新增消息内文件链接预览（`media.file`），并将聊天气泡切换为单源 TextKit 1 排版。
- Mac：修复附件文本在气泡内的紧凑贴合与缓存容器宽度恢复，并让标题栏与菜单栏会话操作（`MacWorkspace`、`MacSessionMenu`）与侧栏右键菜单保持一致。

## Mac 0.3.178 (191) / iPhone 1.0.220 (234)

### English

- Mac: replaced the conversation-wide shared TextKit buffer with independent per-message TextKit 1 layout and single-authority height measurement, preventing half-line horizontal clipping at the bottom of replies above agent activity pills while preserving cross-message selection, Copy and live zoom/width reflow.
- iPhone & iPad: recoverable agent/project terminal states now keep waiting and automatically retry with capped backoff instead of showing a Retry failure screen, and the session watermark emoji uses higher contrast (0.30 alpha light, 0.22 dark).

### 简体中文

- Mac：用每条消息独立的 TextKit 1 排版与单源测高取代整段对话拼接的共享文本容器，消除回复末尾在助手活动胶囊上方被横向削掉半行的问题，同时保留跨消息划选、复制与字号/宽度实时重排。
- iPhone 与 iPad：助手终端与项目终端遇到可自愈异常时保留等待状态并按封顶退避自动重试，不再弹出带「重试」按钮的失败页；会话背景 emoji 水印提高辨识度（浅色 0.30、深色 0.22 不透明度）。

## Mac 0.3.176 (189)

Not published. Its changes ship in Mac 0.3.177.

## Mac 0.3.177 (190)

### English

- Dragging a window edge or a pane divider no longer stalls the Mac chat: only the visible rows rewrap immediately (136 ms → 3.8 ms median per 4 pt width step at 120 messages, 479 ms → 4.0 ms at 300), the rest settle 140 ms after the drag stops, and opening a conversation still measures every row exactly.
- A chat text-size step settles the visible transcript first: 372.9 ms → 221.4 ms median at 120 messages, with the remaining rows filled in batches afterwards, and a 120-message draw pass now takes 27 ms instead of 33 ms.
- Agent and project terminals no longer show a failure page with a Retry button: recoverable states — a development machine still starting up, a timeout, a missing snapshot — keep the waiting indicator and retry on a capped backoff while the pane is visible and connected; an ended session or an authorization/pairing denial still stops.
- The emoji watermark behind each session pane is easier to recognize: 0.30 alpha on a light pane and 0.22 on a dark one. Size, inset, anchoring, clipping, hit testing and accessibility hiding are unchanged.

### 简体中文

- 拖动窗口边缘或分屏分隔条不再让 Mac 聊天卡住：只有可见的行立即重排（120 条消息时每个 4 pt 宽度步进从 136 ms 降到 3.8 ms 中位数，300 条从 479 ms 降到 4.0 ms），其余行在停止拖动 140 ms 后补齐，打开会话仍然逐行精确测量。
- 聊天字号变化先结算可见区域：120 条消息时从 372.9 ms 降到 221.4 ms 中位数，剩余行随后分批补齐；120 条消息的绘制一遍现在只要 27 ms，不再是 33 ms。
- 助手终端与项目终端不再显示带「重试」按钮的失败页：开发机仍在启动、超时、快照缺失这类可自愈状态会保留等待指示，并在面板可见且连接正常时按封顶退避重试；会话结束或授权、配对被拒仍然停止。
- 每个会话面板背后的 emoji 水印更容易辨认：浅色面板 0.30、深色面板 0.22 不透明度。尺寸、内缩、锚定、裁剪、点击区域与无障碍隐藏都不变。

## Mac 0.3.175 (182) / iPhone 1.0.219 (232)

### English

- One photo send is one chat bubble: the typed text and its images share a single bubble instead of leaving the text, an `[image]` placeholder and the confirmed turn as three bubbles. The host's pasted temp path (`.corral-pastes/…`) now renders as the image and never as body text, and pending sends preview their own images.
- The Mac window's top-right search action now uses the plain magnifying glass instead of the text-with-lines search symbol.
- On the Mac, "New Sessions Open In" now also decides how a session created elsewhere (the TUI, the phone or the agent's own terminal) opens the first time: a session without a remembered view takes the preference, so Terminal shows the agent's native interface there too. A header switch afterwards still wins, sidebar arrow-key browsing never adopts the preference, and a session running in another terminal window keeps its chat preview.
- Your prompts no longer lists the same request twice. A prompt typed on the phone or Mac existed as both the pending echo bubble and the confirmed history message; the list now shows one row, and its whitespace tolerance also removes the duplicate bubble the echo left in the conversation.
- On the Mac, every session keeps its own Your prompts card state: closing one pane's card no longer closes another session's card, and a click outside a floating card no longer dismisses it.
- Jumping to the latest message keeps the Your prompts card open; it is navigation, not a dismissal.

### 简体中文

- 一条带图消息只显示一条气泡：正文与图片共用同一个气泡，不再出现正文、`[image]` 占位、正式消息三条。宿主粘贴的临时路径（`.corral-pastes/…`）改为显示图片、不再出现在正文里，发送中的气泡直接预览本次的图片。
- Mac 窗口右上角的搜索按钮改用纯放大镜图标，不再用镜片里带两条横线的搜索图标。
- Mac 的“新会话打开方式”现在同时决定外部创建的会话（终端界面、手机或助手自己的终端里开的）第一次打开用什么方式：还没有记住选择的会话按这个偏好打开，选终端就直接进入助手原生界面；之后在标签栏切换仍然优先记住，只用方向键浏览侧栏不会改变打开方式，仍在别的终端窗口里运行的会话保持聊天预览。
- 本会话提示词不再把同一条提问列两次：在手机或 Mac 上发出的一句，之前同时以“发送中气泡”和“历史正式消息”各算一条；现在只留一条，而且不再因为制表符被粘贴成空格就认不出是同一条，对话里那条重复气泡也一起消失。
- Mac 上每个会话各自记住本会话提示词卡片的开合：关掉一格的卡片不再连带关掉别的会话，点卡片外面也不再收起浮动卡片。
- 跳到最新消息不再顺带关掉本会话提示词卡片，那只是导航，不是收起。

## Mac 0.3.174 (180) / iPhone 1.0.218 (231)

### English

- Added Google Antigravity (`agy`) support across Mac and iPhone: official monochrome light/dark assistant marks, sidebar runtime filters, New Session and handoff pickers, conversation rendering, and terminal recovery.

### 简体中文

- Mac 与 iPhone 新增 Google Antigravity（`agy`）支持：内置官方单色浅/深色图标，全面接入侧栏助手筛选、新建会话与接力选择器、对话消息展示及终端恢复。

## Mac 0.3.173 (179)

### English

- Mac: the sidebar search now queries the host's complete session catalog, so matching sessions outside the current display window can be found and opened instead of disappearing from results.

### 简体中文

- Mac：侧栏搜索现在查询开发机的完整会话目录，超出当前显示窗口的匹配会话也能找到并打开，不再从搜索结果里消失。

## Mac 0.3.172 (178) / iPhone 1.0.217 (230)

### English

- Mac: message hover copy follows the pane-title hover buttons — a borderless icon beside the message (left of user bubbles, right of assistant text, bottom-aligned) that fades in, never covers text, shows a checkmark after copying, and copies the original Markdown; iPhone full-message Copy pastes the Markdown source.
- Path mentions open in Finder: folders open, files are revealed selected; absolute, `~/`, project-relative, bare file names and `:line` / `#Lline` suffixes are supported, while prose and explicit Markdown links stay untouched.
- Mac: the focused pane keeps its title accent in single-pane view.

### 简体中文

- Mac：消息悬停复制与分屏标题悬停按钮一致——消息旁常驻占位的无框图标（用户气泡左侧、助手正文右侧、底部对齐），悬停淡入、不遮文字，复制后打钩，复制原文 Markdown；iPhone 整条复制粘贴 Markdown 原文。
- 路径提及可在 Finder 中打开：文件夹直接打开，文件选中揭示；支持绝对路径、`~/`、项目相对路径、裸文件名与 `:line` / `#Lline` 后缀，普通措辞与显式 Markdown 链接不受影响。
- Mac：单分屏下聚焦格保留标题高亮。

## Mac 0.3.171 (177)

### English

- Mac: the hover-only session menu and close buttons in the bottom title strip now sit inside the same centered readable column as the title, conversation and composer; their right edge tracks the content column instead of the pane edge, still without reflowing the title.
- Mac: adding a split pane shows the pane immediately. The slot, its title strip and focus appear at once with "Creating… <assistant>" while the host creates the session; when creation finishes the same slot switches to the live session, and a failed creation withdraws the placeholder with the usual error.

### 简体中文

- Mac：底部标题条里悬停才出现的会话菜单与关闭按钮收进与标题、对话、输入框同一居中阅读列，右缘跟内容列走、不再贴分屏边缘，依然不挤动标题。
- Mac：加分屏立刻出格子。格子、底部标题条与焦点当场就位并显示「正在创建… <助手>」，会话在后台创建；创建完成后同一个格子直接切换成真实会话，失败则收起占位并照旧报错。

## Mac 0.3.169 (175)

### English

- Mac: the bottom per-pane session title now sits in the same centered readable column as the conversation and composer, tracking the narrowed column while the Your prompts card is open beside it; the hover-only session menu and close buttons float over the pane edge without reflowing the title.

### 简体中文

- Mac：分屏底部会话标题与对话、输入框共用同一居中阅读列；Your prompts 卡片在旁展开压窄阅读列时标题跟随对齐。悬停才出现的会话菜单与关闭按钮浮于分屏边缘，不再挤动标题。

## Mac 0.3.168 (174)

### English

- Mac: move per-pane session titles to the bottom, below content and input, keeping the same plain strip without extra redesign.

### 简体中文

- Mac：各分屏会话标题移到分屏底部、内容与输入框下方，保持原有样式，仅做位置下移。

## Mac 0.3.167 (173) / iPhone 1.0.216 (229)

### English

- Keep agent-terminal glyphs aligned to physical pixels under Metal, preventing intermittent fuzzy text as pane and window geometry changes. SwiftTerm is updated to 1.99.3 on Mac and iPhone.
- Mac: clicking any region of a split pane activates it, and typing in Chat goes directly to that pane's composer.
- Session-title emoji backgrounds are slightly easier to recognize while remaining behind messages and terminal content.

### 简体中文

- Agent 终端字形在 Metal 渲染下始终对齐物理像素，避免分屏和窗口几何尺寸变化时偶发字体发虚；Mac 与 iPhone 的 SwiftTerm 均升级至 1.99.3。
- Mac：点击分屏任意区域都会激活该分屏，在聊天中打字直接进入对应分屏的输入框。
- 会话标题 emoji 背景图标略微加深，更容易辨认，同时仍位于消息和终端内容底层。

## Mac 0.3.166 (172) / iPhone 1.0.215 (228)

### English

- Handoff no longer remains on a loading placeholder after catalog failures: show the cause and Retry, reload replaced connections, and share one catalog across Mac panes.
- Fork Session now uses a branch symbol. Handoff uses a distinct onward arrow on iPhone and Mac.
- Session panes now show a large, faint copy of the session title's emoji at the bottom-right of Chat and the agent terminal, on Mac and iPhone, to help recognize sessions without rereading titles. It stays behind text and never covers messages, terminal output, selections, or input.
- Mac pane clicks focus the shown pane even when its frame sits under a migrated alias; message hover Copy pastes the original markdown, and existing local paths link to their folders. On iPhone, Copy pastes the message markdown source.

### 简体中文

- 接力目录加载失败后不再一直显示加载中：展示原因并提供重试，连接替换后重新加载，Mac 各分屏共用同一份目录。
- 分叉会话改用分支图标，接力改用独立的向右交接箭头，iPhone 与 Mac 保持一致。
- 会话面板右下角现在显示标题 emoji 的淡化大图标，Mac 与 iPhone 的聊天和原生终端都生效，不读标题也能认出会话。图标始终在文字底层，不遮挡消息、终端输出、选区与输入区。
- Mac 点击分屏可正确聚焦可见面板；消息悬停复制粘贴原文，已存在的本地路径链接到其文件夹。iPhone 上复制粘贴消息的 markdown 原文。

## Mac 0.3.165 (170) / iPhone 1.0.214 (226)

### English

- Fix CJK candidate-window and inline composition placement while the Metal terminal renderer is active: anchor to the live cursor instead of the frozen caret.

### 简体中文

- 修复 Metal 终端渲染下中文候选窗与行内组字位置：改为按实时光标定位，不再跟随冻结的旧光标。

## Mac 0.3.164 (169)

### English

- Terminal panes now try the Metal GPU renderer first (falling back to CoreGraphics when unavailable), targeting choppy Pi TUI scrolling and streaming output. This is experimental pending frame-pacing acceptance; if rendering regresses, report the session and window state.
- New Session can open any local folder from the More menu, not just registered projects.

### 简体中文

- 终端面板现在优先尝试 Metal GPU 渲染（不可用时回落 CoreGraphics），目标是 Pi TUI 滚动与流式输出卡顿。该改动为实验性，待帧率验收；如遇到渲染回退请上报会话与窗口状态。
- 新建会话可从 More 菜单打开任意本地文件夹，不限于已登记项目。

## iPhone 1.0.213 (225)

### English

- Sending photos without text now submits the turn on iPhone too: images send first, then an empty-text submit flushes them in order, so single-image messages arrive instead of sitting in the composer.
- Long-pressing a word now offers Copy: the stale pre-selection menu is dismissed in the same gesture, so the menu is rebuilt with the selection active (iOS-only; Mac and TUI untouched).

### 简体中文

- iPhone 上纯图片消息现在也会正常发出：图片先发送，再用空文本提交按序刷出，单图不再卡在输入框。
- 长按单词现在能正常选 Copy：同一手势内先收掉旧的预选菜单，选中后再建的菜单带有有效选区（仅 iPhone；Mac 与 TUI 不受影响）。

## Mac 0.3.163 (168)

### English

- Handoff menu shows loading until the assistant catalog arrives (even if empty), with single-flight retry, so a transient fetch failure never reads as no assistants installed.
- Mac prompts card pins the back-to-latest row as a fixed footer below the scroll list.
- Sending photos without text now submits the turn: images send first, then an empty-text submit flushes them in order, so single-image messages arrive instead of sitting in the composer. Retries restore only unsent images to avoid duplicates.

### 简体中文

- 接力菜单在助手目录返回前显示加载态（含空目录情况），失败单次重试，短暂拉取失败不再被误读为“没有安装助手”。
- Mac 提问卡片将“回到最新”行固定为滚动列表下方的底栏。
- 纯图片消息现在会正常发出：图片先发送，再用空文本提交按序刷出，单图不再卡在输入框；重试只恢复未发出的图片，避免重复。

## Mac 0.3.162 (167) / iPhone 1.0.212 (224)

### English

- Restore Markdown images inside Mac, iPhone and iPad chat messages when the conversation is owned by a pane or the selected session. Restore saved drafts on the same path without restarting the conversation.
- Prevent Mac images from appearing twice when Markdown paragraph separators inherited an image reference. Keep intentionally repeated images intact.
- Add native detail-view regressions for image attachments, draft restoration and session replacement.

### 简体中文

- 修复 Mac、iPhone 和 iPad 聊天中图片只剩替代文字的问题：分屏或选中会话持有对话数据时也会正常初始化图片加载，并恢复已保存的草稿，不重启对话。
- 修复 Mac 排版换行继承图片引用、导致同一张图重复显示的问题，保留正文中有意重复引用的图片。
- 新增真实详情页回归测试，覆盖图片附件、草稿恢复和会话切换。

## Mac 0.3.161 (166) / iPhone 1.0.211 (223)

### English

- Replace the notification sounds on Mac and iPhone with Wooden Duet, Water Drop and Electronic Chime. Keep instant previews and migrate previous sound choices automatically.
- Cycle the session filter through All, Focus and Active on both Apple clients.
- Mac: clicking inside the conversation area no longer moves focus to a previously viewed session kept in the background, so the sidebar always highlights the session on the right and a single conversation's title is never dimmed.

### 简体中文

- Mac 和 iPhone 的通知提示音改为「木质双音」「清透水滴」「电子钟琴」，保留选择即试听，并自动对应旧版铃声选择。
- 两端会话筛选均可在「全部」「关注」「活跃」之间循环切换。
- Mac：点击右侧对话区时，焦点不再跑到后台保留的上一个会话；侧栏高亮始终对应右侧显示的会话，只有一个会话时标题不再置灰。

## iPhone 1.0.210 (222)

### English

- Keep the selected iPhone/iPad conversation's history load and assistant subscription independent of temporary detail-view transitions. Finish the previous unwatch before a replacement watch, and rebind the conversation when its client changes.
- Preserve independent New Session actions instead of merging separate create requests.
- Complete English and Chinese translations for string-formatted search counts and selected-project counts.
- Verification limit: the reported Claude/Pi transitions still require physical-device screen acceptance; both paired devices were passcode-locked during this repair.

### 简体中文

- 让 iPhone/iPad 当前选中会话的历史加载和助手消息订阅独立于临时的详情页切换；旧订阅退出后才启动新订阅，连接客户端更换时重新绑定会话。
- 不再合并相互独立的新建会话操作。
- 补齐字符串格式的搜索命中数和已选项目数的中英文翻译。
- 验证限制：用户报告的 Claude/Pi 切换场景仍待真机画面验收；本轮修复时两台已配对设备均需密码解锁。

## Mac 0.3.160 (165) / iPhone 1.0.206 (218)

### English

- Mac and iPhone terminals now recover missing live screens automatically. Late control-request timeouts no longer replace an already recovered terminal with a load error, failed size updates retain live output and retry, and data-connection replacement restores terminal subscriptions without restarting the assistant or replaying input.
- Mac: a session started from the Mac (for example Continue with another assistant) no longer turns its pane blank after the host gives it a permanent identity. The pane follows the new identity in place, and reopening it from the sidebar shows the conversation instead of an empty split slot.

### 简体中文

- Mac 与 iPhone 终端现在会自动恢复缺失的实时画面。迟到的控制请求超时不再把已经恢复的终端替换成加载错误；尺寸更新失败时保留实时输出并重试；数据连接重建后自动恢复终端订阅，不重启助手，也不重放输入。
- Mac：在 Mac 上新建的会话（例如用另一个助手继续）在开发机给出正式编号后，所在分屏不再变成空白。分屏原地跟随新编号，从侧栏再次打开时正常显示对话，不再出现空的分屏格。

## Mac 0.3.159 (164) / iPhone 1.0.205 (217)

### English

- Stabilized scrolling inside long iPhone and iPad messages: unchanged content no longer resets the native text layout, the scroll range stays consistent, and image-size changes preserve the reading position. Native text selection and the half-screen bubble cap remain intact.
- Cited images appear at their Markdown position inside the message, retain their aspect ratio and open in the full-quality viewer. Mermaid and PlantUML still render locally; leaving a message mid-render no longer prevents the same drawing from loading on return.
- Wide iPhone and iPad tables become row lists with labeled cells, avoiding horizontal scrolling. Mac keeps native tables and correctly retains list markers at the beginning of a message.

### 简体中文

- 优化 iPhone 和 iPad 长消息内部滚动：内容不变时不再重置原生文本排版，滚动范围保持稳定，图片尺寸变化时保留阅读位置。原生文本选择和半屏气泡高度上限保持不变。
- 引用图片显示在消息正文的 Markdown 引用位置，保持比例并可打开原图。Mermaid 和 PlantUML 仍在本地绘制；绘制途中离开消息，返回后同一图表仍可正常加载。
- iPhone 和 iPad 的宽表格改为带字段标签的逐行列表，无需左右滚动。Mac 保留原生表格，并正确显示消息开头的列表标记。

## Mac 0.3.158 (162) / iPhone 1.0.204 (215)

### English

- Cited Markdown images render inside the message at the position they are referenced, not in a fixed strip below the text. The image keeps its aspect ratio, loads asynchronously with a neutral placeholder, opens the full-quality preview on tap, and the following prose stays after it; bare path mentions keep the existing tile row.
- iPhone and iPad fall back from Markdown tables to a row list: each row is a bullet item titled by its first cell, and the remaining cells become labeled `Header: value` lines. Empty cells are omitted, so a wide table needs no horizontal scrolling.
- Leaving a conversation while a Mermaid or PlantUML drawing is still rendering no longer marks that source invalid; returning to the same message renders it normally. Copying a message with a drawing or table still yields the original text.
- Mac keeps its native table rendering through the shared Markdown table projection. Image, Mermaid and PlantUML rendering in the Mac conversation is unchanged.

### 简体中文

- 引用图片现在显示在消息正文中 Markdown 引用它的位置，不再固定在文字底部。图片保持比例，加载时显示中性占位，点击可看原图；后面的文字仍在图片之后。单纯提到路径的图片仍保留原来的底部缩略图。
- iPhone 和 iPad 的 Markdown 表格改为按行铺开的列表：每行一条，第一列做标题，其余列显示成「表头: 内容」，空单元格省略；宽表也不需要左右滑动。
- 图表还在绘制时离开会话，不会再把该源码记成无效；回到同一条消息会正常绘制。复制带图表或表格的消息仍能得到原始文字。
- Mac 通过共用表格投影继续使用原生表格渲染；Mac 对话中的图片、Mermaid 与 PlantUML 渲染保持不变。

## Mac 0.3.156 (160) / iPhone 1.0.200 (211)

### English

- Chat now displays cited images and locally rendered Mermaid/PlantUML diagrams. Open a drawing in the native viewer or inspect its original source; invalid or unsafe diagrams remain readable source.
- Mac keeps one live terminal stream when a newly created session receives its permanent identity, preventing the terminal grid from repeatedly disappearing and returning.
- Refined Mac pane reordering and aligned sidebar date counts with session content.

### 简体中文

- 聊天支持引用图片，以及在本地绘制 Mermaid/PlantUML 图表。可用原生查看器打开图表或查看原始源码；无效或不安全的图表保留为可读源码。
- Mac 新建会话获得正式身份时保留同一条实时终端流，避免终端格子反复消失、重现。
- 优化 Mac 分屏拖动排序，并将侧栏日期计数与会话内容对齐。

## 0.3.154 — 2026-10-26

### macOS

- Keep agent and shell headers compact while their full leading strips remain draggable; the drag region no longer expands the header into the conversation.
- Fix split-pane drag interruption and landing: immediate release no longer leaves neighbours overlapped, roster changes cannot write or restart an interrupted drag, and an older landing cannot finish a newer drag. Regression checks now execute the production motion/reset path.
- The Your prompts card's last row now returns the terminal pane's agent-owned viewport to live output through the host's guarded `terminal.latest` action, instead of scrolling only SwiftTerm's local buffer. Drafts, running work and the Chat/Terminal mode are preserved; older hosts keep the local-buffer fallback, and Chat mode is unchanged.
- Reorder split panes by dragging the header itself: the pane lifts with a shadow and follows the pointer, neighbours slide aside once it covers half of them, and releasing inserts it at that slot (`[1, 2, 3, 4]` → drag 4 over 2 → `[1, 4, 2, 3]`). The title, project label, status area and blank header space are all handles; the trailing menu and Close stay buttons, a click without travel keeps the title's prompts toggle and focus, single panes do not move, a cancelled drag restores its starting order, and a roster change abandons the drag without writing a group. The order syncs once on release and the focused session, drafts and native terminals stay intact.

### 简体中文

- 会话和项目终端的顶栏保持紧凑，左侧整条区域仍可拖动；拖动区域不会再把顶栏撑高并挤占对话。
- 修复分屏拖动的中断和落位：快速松手不再让相邻面板残留重叠，面板数量变化后不会错误同步或重新启动旧拖动，旧动画也不会提前结束新拖动。回归检查现已执行生产代码中的位移和收尾流程。
- 提问卡片的最后一行现在通过宿主侧受控的 `terminal.latest` 动作，把终端分屏里助手自己的滚动位置带回最新输出，而不只是滚 SwiftTerm 的本地缓冲。草稿、进行中的工作和聊天/终端模式都保留；旧宿主继续使用本地缓冲回退，聊天模式不变。
- 分屏改为直接拖动顶栏排序：被拖的格子浮起并带阴影跟随鼠标，盖住相邻格一半时相邻格实时让位，松手后插入该位置（`[1, 2, 3, 4]` 把 4 拖过 2 得到 `[1, 4, 2, 3]`）。标题、项目名、状态区和顶栏空白处都可拖；右侧菜单和关闭仍是按钮，只点不拖时标题的提问卡开关和聚焦照常，只有一个分屏时不能拖，拖动被取消时恢复原顺序，格子数量变化时放弃本次拖动，两者都不写分组。顺序只在松手后同步一次，焦点会话、草稿和原生终端都保持不变。

## 0.3.152

### macOS

- Reorder split panes by dragging a pane header onto another pane's header: the dragged pane takes that slot, intervening panes shift, and the focused session, drafts, prompts card and native terminal views stay intact. A compact grip marks the draggable header area; a single pane has no reorder affordance.

### macOS and iPhone

- The terminal view no longer jumps to the start of a Pi conversation. When Pi redraws its whole screen (after a session switch, split or resize), a reader who had scrolled back now returns to the latest output instead of being left on the first line.

### 简体中文

- Mac 分屏支持拖动顶部调整顺序：把一格拖到另一格顶部松手，它插入该位置，中间的分屏依次后移，焦点会话、草稿、提问卡片和原生终端视图都保持不变。顶部有紧凑拖动柄；只有一个分屏时不显示。
- 终端视图不再跳回 Pi 会话最开头：Pi 整屏重画时（切换会话、分屏或改变尺寸之后），之前往上翻过的视图会回到最新输出，而不是停在第一行。

