# Corral Apple 实时链路与性能知识库

> 覆盖 iOS/Mac 会话列表首屏、对话缓存、连接恢复、流式投影、内存预算、字体缓存与编译器诊断。误修风险：把高频事件放大成重复远程请求或整屏空白，或把列表慢误修成滚动分页。

## §0 目录与拆分机制卡

- [离线能力、首屏与尾部缓存](#离线能力首屏与尾部缓存) · [身份安全、并发与连接恢复](#身份安全并发与连接恢复) · [新鲜度、流式投影与历史加载](#新鲜度流式投影与历史加载)
- [内存预算、压力治理与字体缓存](#内存预算压力治理与字体缓存) · [编译器诊断与保留项](#compiler-diagnostics-2026-10-07)
- **拆分机制卡（按域细则、已否决路线、探针标志与实测基线）**：
  - [Mac 聊天渲染、重排与缩放性能](mechanisms/mac-chat-rendering-performance.md)（TextKit 1 单权威栈、`MacMessageRowCell` 复用、`.RGBA8Uint` 同步绘制、TUI→Chat 防回退、热/冷切换、窗口缩放纯 GPU 化与探针命令）
  - [Mac 冷启动、设置、侧栏拖拽、搜索与终端性能](mechanisms/mac-launch-settings-sidebar-performance.md)（`LaunchHandshakePrewarmer`、独立 Settings 窗口、侧栏拖拽/Smart List、50 ms 全局搜索、终端滚动/输入与 Release+DEBUG Profiling 规范）
  - [iOS/iPadOS 富媒体滚动与流式投影性能](mechanisms/ios-chat-scroll-and-stream-performance.md)（`ScrollRuntime`、`ChatImageLoader`/`scaledCache`、`BlockDecorationIndex`、`SessionSplitView` 与分钟时钟隔离）
  - 早期采样归档：[MAC_PERF_SAMPLING_20261031.md](MAC_PERF_SAMPLING_20261031.md) · 跨项目共享预算：[MEMORY_OPTIMIZATION_DESIGN.md](https://github.com/corral-dev/corral-tui/blob/main/docs/design/MEMORY_OPTIMIZATION_DESIGN.md)

## 离线能力、首屏与尾部缓存

### 会话列表首屏与工作集

- **缓存优先**：以该开发机上次成功窗口为数据源先画再订阅/刷新；无快照才转圈，刷新失败且本地有行时保留画面。带上次 `version` 请求；回包声明 `unchanged` 禁止覆盖为空表。（覆盖安装后启动常停在上次打开的对话，中间转圈是详情路径，**不可误判为列表快照失败**，须退回列表再进复核。）
- **搜索边界**：搜索走开发机关键词查询（可命中窗口外闲置会话），禁止首屏拉全库或无证据加滚动分页；搜索命中只更新当前筛选画面，**禁止写回该开发机落盘列表窗口**。切开发机必须清空旧机记录、重定向、搜索成员、版本与 revision 后再加载新机快照。
- **工作集回收与异步持久化**：列表元数据仅归属当前窗口、当前搜索结果与当前打开详情，关闭未归属详情须释放记录。列表缓存序列化/原子写走串行 utility 队列并按主机合并突发；取消配对须取消在途写并在旧写结束后删文件，防止晚到写复活缓存。

### 对话尾部缓存与离线能力表（Offline-First / iOS 基线 B9）

本产品是「遥控开发机上的实时助手」，不是本地笔记。**禁止**做离线命令队列假装主机执行成功；也**不能**整条豁免 B9。

| 能力 | 离线状态 | 约束与边界 |
|---|---|---|
| 会话列表快照 | 离线可读 | 按开发机身份落盘的上次成功窗口；残缺时标不可用，禁空表伪装「无会话」 |
| 对话尾部缓存 | 离线可读 | 键为「主机公钥 + 规范会话 key」；预算约 **50 会话 / 100 MiB**（LRU 淘汰），先画再合并，禁先清空 |
| 输入框草稿 | 本地落盘 | 按主机+会话落盘，发送成功清除；附图仅内存暂存 |
| 发送 / 新建 / 停止 / 删除 / 置顶 | 必须在线 | 删除仅远端确认后移本地行（fail-closed）；失败须可见。支持 `command_receipts` 时用稳定 `command_id` 先落 pending 气泡，重连用 `command.status` 核对；回执 `unknown` 标需人工确认，**禁止自动重发** |
| 远端搜索 / Load earlier | 已缓存可读；未缓存须在线 | 落盘保留单会话最多约 **400 条**正式消息（超出裁最旧并重算游标），同代次无缝复用。**400 条上限仅约束落盘快照，禁止裁打开中的内存对话**（否则刚拉到的更早页立即被丢并无限重拉） |

- 取消配对必须同步清除该机列表快照、对话尾部、未决发送身份与草稿。
- 跨规范备注：助手配色与关注状态色属客户端固定集合（与 CLI 契约对齐，改色须发版），刻意不走服务端下发（权威见 `docs/UI_DESIGN_KNOWLEDGE_BASE.md`）；不适用基线条款须在 `apple/AGENTS.md` 显式登记（iPad 多尺寸见 [MULTIPLATFORM_CLIENT_DESIGN.md](design/MULTIPLATFORM_CLIENT_DESIGN.md#ipad-layout-and-interaction-owner-request-2026-11-01)）。协议契约见 [MOBILE_REMOTE_DATA_PLANE_DESIGN.md](https://github.com/corral-dev/corral-tui/blob/main/docs/design/MOBILE_REMOTE_DATA_PLANE_DESIGN.md)。

## 身份安全、并发与连接恢复

### 身份与异步结果安全

- **连接归属**：连接永远绑定创建时捕获的 host；切主机不得改写活跃连接标签，过期 connect/pairing/probe/upgrade 返回不得修改当前状态。
- **工具详情与历史代次**：工具详情请求绑定 `(seq, historyGeneration, toolSummary)`，异步返回后重新定位消息（前插/淘汰会失效数组下标），过期代次或重复工具 ID 不得崩溃。已知新历史代次（即使尾部为空或误标 replay）必须使旧正式消息与游标失效，仅保留未决 `.pending`/`.failed` 本地发送并丢弃属于旧序号空间的 `.sent` 本地回显（`ConversationTimeline.swift`）。
- **发送与通知边界**：不同 `command_id` 即使文本相同仍为两条消息；已停止的会话视图拒绝晚到事件/提问刷新；通知跳转由 `PushRegistrar.PendingNotificationOpen`（`Shared/Core/Network/NotificationReply.swift`）唯一持有，不合成假消息。

### Native Mac lifecycle requirements (2026-10-05)

- 切主机必须重置 Mac 工作区布局 revision、panes、focus、board、展开提示与 runtime 目录；持久化 pane/视图模式归属主机而非仅 session key。
- 终端 pane 重连后丢弃旧流序号等新快照；stop 立即使在途 attach/resize/resync 失效，晚到 attach 成功必须释放订阅与 sizing 投票且不得拆掉新附着。终端 sizing 投票仅在主机成功响应后确认。
- 全文搜索将结果/失败/loading 清理绑定到当前请求与客户端；改词/清空/切机/关闭立即失效旧请求（重输同词亦然）。

### 共享主线程预算与并发规则（120 Hz ≈ 8.3 ms/帧）

- **`SWIFT_APPROACHABLE_CONCURRENCY`（SE-0461 `NonisolatedNonsendingByDefault`）陷阱**：开启后普通 `nonisolated async` 默认跑在调用者 actor 上。所有随载荷增长的工作（`PlaneIO.pump` 收包/解密/解压/解析、`RemoteJSONDecoder.decodeOffMain`、`HostSessionFeed` 全表解码）必须显式标 `@concurrent`，且线协议模型标 `nonisolated`（SPM 未开此特性，**必须构建 Xcode target 验回归**）。
- 弹性解码 helper 遇缺失/null 须直接短路返回默认值，禁串行 4 次失败 `try?`；尾部缓存走串行后台队列合并写；列表与 prompts 复用缓存 `DateFormatter`；`ChatMarkdown.prewarm()` 放后台延迟执行；禁止在 `body` 中无上限同步 `AttributedString(markdown:)`（超长改纯文本，防 `0x8BADF00D` watchdog）。
- **持续高 CPU 归因**：无休止 SwiftUI 动画（`TimelineView` 缓动圆点 ~31% CPU、`symbolEffect(.variableColor)` ~29%）改 Core Animation keyframes（~2.7%）；主线程全为 `NSHostingView.layout`/`CA::Transaction::commit()` 且无业务帧属于布局死循环（见 [2026-10-05-mac-layout-loop.md](troubleshooting/2026-10-05-mac-layout-loop.md)）。

### 连接恢复与连接层审查清单

- **就绪判据**：传输握手 ≠ 应用就绪，须认证 `hello` 确认配对后才发 `Connected`；撤销配对停止自动重试并保留配对记录与缓存。验收必须同时满足状态条已连接且 `corral remote status` 当前在线 ≥ 1（禁靠加超时/闸门掩盖 Connecting）。
- **并发抢答与长连接超时分离**：LAN（2 s）与 Relay（8 s）并发抢答、先胜者出线，每次重连/换网重新选路（数据面亦然，禁复用上次地址、禁按蜂窝/Wi-Fi 关 LAN）；先登记响应接收者再发包，发送失败立即撤销登记；`sendPing` 桥 `CheckedContinuation` 须一次性门闩防 double-resume。**严禁**把 `ConnectCandidate.timeout`（2 s / 8 s）设到已建立 `URLSession` 的 `timeoutIntervalForResource` / `timeoutIntervalForRequest`（否则空闲断死；长连接配置：资源超时无限、请求超时 7 天、约 15 s ping、约 45 s 无收包判死）。
- **恢复与防闪空**：网络变更（`NWPathMonitor`）与回前台/唤醒（`ScenePhase.active` / `NSWorkspace.didWakeNotification`）先校验现有控制面，健康连接保持打开并恢复订阅游标，失败再重赛；**回前台若已超空闲阈值，禁止因状态仍是 `ready` 直接 `return`**。控制面 `hello` 带绑定令牌才开第二条数据面 WebSocket，**旧客户端/旧开发机无令牌时必须仍能单连接工作**；数据面断开时控制面保持并封顶重试（失败可观测，禁 `try?` 吞掉）。重连保留现有画面直到新快照有效；对话带最后序号+代次，空缺口回包≠清空。`HandshakeArbiter.launch` 返回可丢弃任务句柄供单测确定性排序。验证：`scripts/test_connection_model.py`、`-CorralInspectConnectionRecovery`。

## 新鲜度、流式投影与历史加载

- <a id="list-to-conversation-freshness"></a>**列表到对话新鲜度**：主机列表出现 5 分钟内新未读助手预览时，在已确认数据面串行只读预热最多 12 条/页、每连接最多保留 2 页；仅同代次向前合并（不回退游标、不用截断预览充当消息），随后正常开 watch 对齐。
- <a id="load-earlier-start-race"></a>**早期历史加载生命周期契约**：`ConversationStore.loadEarlier()` 独占 `historyLoadRevision`（仅由 `loadEarlier()` 和 `stop()` 递增，不受 `start()`/`retry()` 影响），防止短缓存尾部开屏 16 ms 自动 `loadEarlier()` 被 45 ms 后的 `ConversationStore.start()` 中止并泄漏 `isLoadingHistory == true`。若休眠 pane 返回时仍在 stopped 状态，记录单次 deferred fill 待 `start()` 完成后执行。`MacConversationTable` 与 `NativeChatScrollView` 在错误清除或行变化时复位 `autoLoadHeld`，避免错误死循环。
- **通知超前与无感补拉**：APNs 到达早于 WebSocket 尾部时不代表解析丢包；前台收到当前配对主机通知、回前台校验健康连接、或可见会话退出 Working 时均触发按会话合并的尾部补拉（不切主机、不把通知正文塞进历史）。
- **出站发送与排队恢复**：`TextSendPlan` 与图片发送在点击前即分配 `command_id`（不依赖协商竞态），无回执能力的旧主机 RPC 成功后立即落已送达；出站队列恢复仅等待更早的 `command_id`（排除当前正在发送/重试项自身，防等到超时）。
- **高频事件与流式零污染**：消息按序号去重统一排序（后到覆盖先到，禁唯一键建表闪退），本地负序号气泡按 `localAfterSeq` 锚定；`RemoteEventDelivery` 在队尾原地合并同 `(session, stream_id)` 的 `stream` 帧（不计 `capacity = 16`、不越过 `messages`/`history_reset`）；`ConversationStore` 将流式草稿隔离在 `streamingDrafts`（`syntheticSeq <= -1_000_000`，`RichMessage.isStreaming` 排除出 `CodingKeys`、不触发 `persistTail()`/`schedulePromptRefresh()`）；`ChatMarkdown.attributed(_:cache: false, streaming: true)` 临时闭合未完代码块且绕过 `NSCache`；`Shared/UI/Chat/MessageBubbleView.swift` 在 `isStreaming` 时跳过图片/图表预热；`Shared/UI/Sessions/HostSessionFeed.swift` 收到带摘要的 `.notification` 立即 `applySessionEvent` 同帧亮红点，`macOS/Notifications/MacNotifications.swift` 已授权后跳过冗余 `notificationSettings()` XPC。

## 内存预算、压力治理与字体缓存

### 核心预算与压力契约

- **终端独立于暖窗**：`MacTerminalSessions`（16/窗，10,000 行回滚）永不因暖窗淘汰或内存压力销毁。
- **暖窗（`MacPaneSurfaceCache`）**：单窗可保留上限 **4 MiB / 400 条消息**；最多保留 **8 个休眠暖窗 / 合计 24 MiB**，休眠态挂起订阅与布局；可见窗永不被压力驱逐。
- **字节有界缓存**：全应用解码图 **48 MiB / 96 条**（iOS 缩放位图 `ChatImageAttachment.scaledCache` **24 MiB**）、图表 `ChatDiagramDrawing` **32 MiB / 48 条**（落盘后释放原始 `png: Data?`，接入 `ChatDiagramRenderer.shared.purgeMemory()`）、Markdown **12 MiB / 512 条**、图片引用 **1 MiB**、列表预览 **256 KiB**；`RemoteWebSocketSession` 禁 `urlCache`/cookie/本地缓存；`ChatFileLoader.fetchAndCache` 流式写临时文件 + 增量 `SHA256`。

### Round 2: Terminal GPU surfaces, shared media caches and detached views (2026-11-19)

- **Mac 终端 GPU 回收**：`StreamTerminalView` 设 `wantsUpdateLayer = isUsingMetalRenderer || isHiddenOrHasHiddenAncestor || window == nil` 并在 `updateLayer()`/`releaseBackingStoreIfIdle()` 清 `layer?.contents = nil`（消冗余 Retina `IOSurface`）；隐藏终端 10 s 后释放 `MetalTerminalRenderer`（压力时立即通过 `MacTerminalSessions.releaseHiddenRenderers()` 交错 `Task.yield()` 释放，`.warning` 保留最近 1 个隐藏终端）；删会话须显式关终端并驱逐暖窗。
- **防压力卡顿与终端突发合并**：`ClientMemoryPressure` 对 OS `DispatchSourceMemoryPressure` 回调做冷却节流（`.warning` 10 s / `.critical` 2 s，显式 `purge()` 不节流），仅清可重建缓存与休眠暖窗；`RemoteEventDelivery` 合并连续 `term:<key>` `output` 帧（单包 ≤ 256 KiB、队列 ≤ 8 MiB），`RemoteTerminalStream` 用 `addReadyHandler(onEventGap: false)` 隔离他通道溢出。`MacPaneSurfaceCache` 在挂起/压力时调 `releaseDetachedViews()`（不动活跃选区与 hover 槽）；`Coordinator.detach()` 清空 `measurer.rootView`/`rows`/`indexByID`/`rowContent`。

### macOS 字体字形缓存膨胀与 MacSidebar 筛选记忆化（2026-12-27）

- **Wave 1 (`7e9eff4d` / `20e40284`)**：`Shared/UI/Chat/ChatMarkdown.swift` 加进程级 `derivedFontCache`（`NSCache`, `256`）；`Shared/UI/Chat/SelectableAttributedText.swift` 改进程级值语义 `(NSFontDescriptor, sizeBits)` `scaledFontCache`（`256`）+ 等字号短路，iOS 同步 `resizedFontCache`、`Shared/UI/Chat/MobileMarkdownTable.swift` 加 `boldFontCache`；`macOS/Sidebar/MacSidebar.swift` 在 `OrderBox` 上按 `FilterInput: Equatable` 记忆化空搜索态 `filteredSessions`。
- **Wave 2 (`8b9560b5`) — AppKit `fixAttributes(in:)` CJK 回退字体复制**：`AttributedString.MarkdownParsingOptions.appliesSourcePositionAttributes = true` 桥接后残留的每 token `NSMarkdownSourcePosition` 会切碎 run，导致 `fixAttributes(in:)`（在 `ChatMarkdownDecorator.applyInPlaceStyles` 与 `NSTextStorage.setAttributedString` 内均会触发）反复分配非复用 `.PingFangUITextSC-*` `NSCTFont`（每个 ~368 KB `_glyphAdvancementCache`）。修复：`Shared/UI/Chat/ChatMarkdown.swift` 在 `ChatDiagramBlock.candidates` 消费未样式化 `parsed` 副本后剥离 `text.markdownSourcePosition = nil`，`Shared/UI/Chat/ChatMarkdownVisuals.swift` 在 `fixAttributes(in:)` 前移除 `NSMarkdownSourcePosition`；`Shared/UI/Chat/SelectableAttributedText.swift` 增加进程级 `MacMessageTextRenderer.internFonts(in:range:)`（上限 `512`）；`Shared/UI/Chat/MacConversationTextDocument.swift` 用 `nonisolated private final class FontInterningTextStorage: NSTextStorage` 覆写 `fixAttributes(in:)` 直接 intern backing storage。
- **Release 实测（`/Applications/Corral.app`，`macos-mem-gate --process Corral`）**：`phys_footprint` `298–361 MB` → **`80.0 MB`**（−73%~−78%）；`NSCTFont` `1,565–1,594` → **`102`**（−93.5%）；`_glyphAdvancementCache` `406.8–437.6 MB (1,096–1,235 objs)` → **`0.0 MB` (`1` obj，−99.9%+)**，`[PASS]`。
- **防回归门禁**：`Tests/ClientPerformanceTests.swift`（`swift test --filter "ClientPerformanceTests|ChatDiagramBlockTests"`）· `python3 scripts/check_localizations.py` · `~/.config/agentsync/scripts/swift-gate.py check ~/Codes/Corral/apple`（`uncached_font_derivation_risk` 0 命中）· `~/.config/agentsync/scripts/macos-mem-gate.py --process Corral`。跨项目规则已沉淀至 `~/.config/agentsync/docs/MACOS_APP_MEMORY_OPTIMIZATION_GUIDE.md` (§5.9) 与 [macos-appkit-gotchas.md](../../../_standards/workspace-docs/swift-docs/macos-appkit-gotchas.md)。

## Compiler diagnostics (2026-10-07)

<a id="new-session-delivery-diagnostic-review"></a>**规则**：禁止为了消警告引入 `@unchecked Sendable`、`@preconcurrency`、无用框架或弱化断言；便携单测的 MainActor store 须走异步 `@MainActor` `setUp`/`tearDown`；C 地址缓冲区禁 deprecated `String(cString:)` 数组重载；`MainThreadStallProbe`（仅 Debug）标 `nonisolated` 并加锁；独立 `AppModel` 探针须包含真实 `Shared/UI/Design/AppPreferences.swift`（禁 stub）。便携传输单测依赖 DEBUG 注入点 `installPlaneForTesting`，跑优化版单测须用 `swift test -c release -Xswiftc -DDEBUG`（直接 `swift test -c release` 会编译失败，且不替代正式 Release 验收）。`scripts/check_localizations.py` 按前缀顺序匹配，Xcode 抽出的空 `%@` 键会遮蔽已翻 `%lld` 键（如 `search.hits`/`search.more`/`sessions.filter.project.selected`），须核对精确后缀且禁删他人词条。

| 保留诊断 | 归属与评估 | 后续方向 |
|---|---|---|
| `Shared/UI/Chat/ChatMarkdown.swift` `NSFont`/`NSParagraphStyle` Sendable 告警 | 样式对象创建后只读，暂无跨线程并发写 | 冻结样式对象并显式收口原生样式边界 |
| `PairingScannerView.swift` `CaptureSessionRunner.start/stop` `AVCaptureSession` | start/stop 均在单一私有串行队列，`viewDidLoad` 先完成配置 | 迁入单队列/actor 独占相机组件，禁加 `@preconcurrency` |
| `ShellTerminalView.traitCollectionDidChange` 废弃提示 | iOS 17+ 仍受支持且调 `super` 更新主题/键盘外观 | 迁至 trait registration 并真机验明暗切换 |
| `No AppIntents.framework` / `CorralNSE` `dsymutil` 无符号 / `xcodebuild` 多 macOS 目标 | 未接入 App Intents；本地 Release 扩展 dSYM 需公开发布前复核；Universal 刻意构双架构 | 保留不屏蔽，发版前核验通用产物与符号 |
| `SwiftTerm` 未知 OSC 7501 / DECSET 2031 提示 | Pi TUI 查询，SwiftTerm 忽略不影响选区/复制 | 升级 SwiftTerm 时重评 |
| `stapler` CloudKit TLS `-1200`（`SSL_ERROR_SYSCALL`） | 本地代理 fake-IP 传输故障，非签名失败；可 `--publish-prepared` 续传 | 走可用代理或脚本退避重试 |

<a id="mac-window-resize--screen-rendering-optimization-measured-2026-12-20"></a>Mac 窗口缩放与纯 GPU 标题波浪优化详见 [mac-chat-rendering-performance.md](mechanisms/mac-chat-rendering-performance.md#mac-窗口缩放与纯-gpu-渲染优化2026-12-20)。

<!-- 该文档整理/压缩于 2026-12-27 -->
