# Mac 聊天渲染、重排与缩放性能机制

> 从 [PERFORMANCE_KNOWLEDGE_BASE.md](../PERFORMANCE_KNOWLEDGE_BASE.md) 拆出的 Mac 聊天渲染、TextKit 1 布局、滚动条稳定、热/冷切换与窗口缩放机制卡。

## 单权威 TextKit 1 栈与纯 AppKit 消息行复用

- **架构演进**：2026-11-17 Option A 退役了独立 `MacTextMeasurement` 与共享多容器 `.containerBreak` / `0.1 pt` 网络，改为**每条消息独占一套 TextKit 1 栈**（`MacSingleTextEngine`，`widthTracksTextView = false`）作为测量与绘制唯一权威（`Shared/UI/Chat/MacPathLinks.swift` 独立拆出供独立探针链接）。2026-11-28 落地纯 AppKit 复用行 `MacConversationTable.MacMessageRowCell`（绕过 `NSHostingView<AnyView>` + `.id(id)` 销毁重建与 `NSHostingController.sizeThatFits`），仅附件卡片/发送失败/工具/提示/活动/错误等稀有行留在 `RowCell`。`corral-apple` 保持 100% GPL-3.0 开源自构建，不链接闭源 `markdown-kit-swift`。
- **单遍布局与直接算术行高**：`MacConversationTable` 用 `MacConversationTextDocument.size(for:proposalWidth:font:hugWidth:)` 加确定性 padding/分隔线直接算行高；助手消息传 `hugWidth: false`（占满可读列宽）跳过第二次 `ensureLayout`，用户气泡保留 `hugWidth: true` 紧贴宽度。`MacMessageTextRenderer.convert` 仅用 `addAttribute` 写自有 2 个属性（禁整字典 `setAttributes`）。对 `NSTextView` 的 `isSelectable`、`drawsBackground`、`linkTextAttributes`、`selectedTextAttributes` 写入前必须做等值守卫（重复赋值会触发昂贵的 TextKit 重排）。
- **宽色域显示与同步绘制红线**：`MacDirectMessageTextView.configureBackingFormat()` 在 `viewDidMoveToWindow()`/`viewDidChangeBackingProperties()` 设 `layer.contentsFormat = .RGBA8Uint`（消除 10-bit 广色域屏热切换 `CABackingStoreUpdate_` → `CGDisplayListDrawInContextDelegate` → `vCGCompositeConstMask_ARGB16F_vec` 32% CPU 飙升）。**严禁开启 `drawsAsynchronously = true` 或 `.onSetNeedsDisplay`**（2026-12-02 实测会丢首帧并在后台 `CGDisplayList` 栅格化中丢失 `NSAppearance.currentDrawing()` 导致暗色模式文字/代码背景错色）；保持主线程同步绘制 + `viewDidChangeEffectiveAppearance()` 重绘 + `draw(_:)` 容器宽度自愈 + 保护已挂载 `MacSingleTextEngine` 容器宽度不被 SwiftUI 200 pt 探测覆盖。
- **已验证实测 `[FACT]`（`scripts/test_mac_chat_stream.py`，120 消息）**：`scroll 60pt/step` 中位 `0.6 → 0.1 ms`、`p95 4.8 → 2.3 ms`、`max 13.3 → 4.4 ms`（3.1×）；`open` 首挂 `202.9 → 95.4 ms`（SwiftUI `row makes 4 → 0`）；`window resize 4pt/step` 120 行 `8.0 → 2.6 ms`、300 行 `5.4 → 1.9 ms`；`text-scale` 测量突发 `196.9 → 77.2 ms`（2.55×）；`settleParity` 0 裁切 / 0 冗余 / `0.0 pt` 误差。共享经验见 [macos-appkit-gotchas.md](../../../../_standards/workspace-docs/swift-docs/macos-appkit-gotchas.md#textkit-1-markdown-rendering--native-table-row-reuse-macos-272-2026-11-29)。

## 宽度重排、字号缩放与 TUI→Chat 滚动条稳定

- **视口优先延迟重排（Owner 裁定 2026-11-16）**：窗口/分隔线拖拽与纯字号缩放期间，允许屏外行高短暂近似；`MacConversationTable` 仅精确重排视口 + 6 行，宽度稳定 **140 ms** 后自底向上每次 6 行回填（防改阅读位置）。首帧与 `≤ 24` 行会话始终全量精确测量；回填过期判定须比对完整 `HeightKey`（含字号，禁仅比宽度，否则改字号后屏外行永久停在旧字号）。
- **已证伪/故意未落地的避坑路线（勿重踩）**：
  - `ChatMarkdown.attributed` 热命中已为 `0.0 ms`、`allowsNonContiguousLayout = true` 对首开无收益（`232–243 → 234–240 ms`）、空白 SwiftUI `NSHostingController` 仅 `0.005 ms/行`（换 VStack 无收益）。
  - **禁止对含附件/表格的块跳过第二次紧贴宽布局**：纯正文虽 0/1968 高度差，但附件与文本表格在窄容器下会重折行，易复发尾行裁切（[2026-11-01-mac-final-line-clipped.md](../troubleshooting/2026-11-01-mac-final-line-clipped.md)）。
  - **禁止在 `sizeThatFits` 中修改活跃绘制容器**：会引发 2026-10-01 AttributeGraph 重入崩溃。
  - **首滚 ~200 ms 非进程全局冷启动**：对 `NSLayoutManager` 预热 `CTLineDraw` 无改善甚至变慢，真正耗时在每行首次 `NSTextView` `attach`。
- **TUI→Chat 返回与上滚防回退（2026-12-01）**：
  - Frame 0 保持瞬开（`macFastOpenItemCount = 5` / `2,400 B`），后台预解析 `store.timelineItems`（至多 400 条），由 `MacConversationPrepScheduler` 在 `followsLatest == true` 时跨 pane 串行、可取消分批展开全部内存消息；`macLoadEarlier()` 按整页远端规模（`macLoadPageItemCount = 80` / `256 KiB`）拉取；`ConversationTimePolicy.separators` 锚定完整 `store.timelineItems`（禁按切片重算导致 5 分钟分隔线翻转）。
  - **结构 diff 红线（2026-12-13 修正）**：`applyIncrementalStructuralDiff` 仅限尾部追加/移除（`suffix == 0`）；**前插/中部变更必须走 `O(N)` 缓存命中 `table.reloadData()`**，因为 macOS 13–27 `NSTableView.insertRows(at:)` 在已实现行上方插入时会按滚动均高估算屏外行，把已实现 `NSTableRowView` 遗弃在数千 pt 外导致空白与底部被输入框裁切（见 [2026-12-13-mac-chat-blank-message-row.md](../troubleshooting/2026-12-13-mac-chat-blank-message-row.md)）。
  - **短尾自动填充**：短首屏在有更多本地/远端历史时自动填满至可滚动，顶边静止滚轮事件也须触发加载，加载完成后复查剩余空间且行未变时不死循环。
- **纯上滚 CPU 优化**：只读消息 `NSTextView` 关全部 10 项自动文本检查（消 39.4% 后台 `NSTextCheckingOperation`）；`ChatMarkdown.cache` 提至 `512` 条 / `12 MiB`；`ChatMarkdownLayoutManager` 合并块装饰与代码头遍历并缓存 `CTLine`/字体；`MacMessageRowCell` 缓存复制按钮 `NSImage`/本地化串/静态属性字典/`NativeMessageGeometry`；`retireTextView` 与空选区 `syncSelectionToViews` 做 O(1) 短路。实测 `UpwardScrollProbe`（160 内存消息）回跳 `19 → 0`、height miss `588 → 0`；`PureScrollProbe`（320 消息）`p95 6.87 → 4.38 ms`、`max 57.90 → 26.85 ms`、主线程卡顿 `287 ms (1 stall) → 97 ms (0 stalls)`。

## 热/冷会话切换与 TUI↔Chat 模式切换（2026-10-11 ~ 11-27）

- **五层隔离（`macOS/Panes/MacPaneSurface.swift`, `macOS/Panes/MacPaneView.swift`, `macOS/Panes/MacSplitArea.swift`, `macOS/MacSessionSwitchInspection.swift`）**：(1) `MacWorkspace.PaneSignal` + 粗粒度 `visiblePaneCount`/`hasDrawnPanes` + 叶子 `MacRootWorkspaceSync`（去抖 `@SceneStorage`、合并 `MacCommandCenter`、非观测 `sidebarSelection`）让同窗数切换不惊动 `NavigationSplitView` 与他窗；(2) `MacRetainedPanes` 用非观测 `RosterBox` + `MacRetainedPaneSlot.equatable()` 保持休眠槽位 `showsDivider`（消 1 pt 抖动重排）与原尺寸/位置，推迟 `releaseDetachedViews()` 离切换帧；(3) `MacPaneLifetime.isPresented` 标 `@ObservationIgnored`（回调驱动 `MacPaneConnection`），`ConversationStore.stop()` 守卫等值写与无变化 `persistTail()`；(4) 冷开在 Frame 0 水合 `entry.store`/`ChatImageLoader`，经非观测 `MacConversationInsetBridge` 推 `safeAreaInsets`，非围栏消息跳过 `ChatMarkdown.diagrams(in:)` 解析；(5) `HostWorkflowFeed` 守卫等值推送、O(1) 索引并在后台编解码。
- **保留窗体 AppKit/SwiftUI 避坑红线（勿重踩）**：
  - **禁对保留 pane 切 SwiftUI `allowsHitTesting`/`accessibilityHidden` 或二次 SwiftUI `opacity`**：会触发 `NSHostingView` 重插入与 `AppKitPlatformViewHost.viewDidMoveToSuperview` → `_setDefaultKeyViewLoop` 同步子树布局；休眠隔离一律走原生 `isHidden` + `Mount.hitTest` 返回 nil + `MacPaneHostingView` 隐藏时延迟布局。
  - **忽略退化尺寸 `220 × 0`**：`MacRetainedPaneLayout` 仅记忆非退化布局帧，防止休眠 pane 折叠后返回时整话重排。
  - **提示投影缓存失效红线**：单凭消息 `seq` 无法保证文本/角色/来源未变，`userPrompts` 缓存须在加载/fork/主机提示变更时失效，且记账不得触发 Observation 通知（回归测试 `testPromptCacheUpdatesWhenTextOrRoleChangesAtSameSequence`）。
- **守卫 SwiftUI 弹窗/错误绑定等值写**：`alert`/`confirmationDialog` 在根重绘时会回写 `false`，对 `MacWorkspace.actionError`/`pendingTerminalClose`/`MacNotifications.failure` 须判不等再写（SwiftUI 视图失效通道对等值写敏感，区别于 `withObservationTracking`）。
  - **TUI↔Chat 切换（`macOS/Terminal/MacTerminalReturnInspection.swift`）**：行高归属 `MacConversationTextDocument`（不放随聊天视图销毁的 coordinator，否则每次切回重测全量历史 380 ms~3+ s）；`MacPaneView` 的 mode getter 首次读取须立即建立每会话 Observation 信号（单 `modes` 字典会引发 4 路 SwiftUI 事务，且旧实现导致持久化 Terminal 模式首次点 Chat 不隐藏终端；见 [macos-appkit-gotchas.md](../../../../_standards/workspace-docs/swift-docs/macos-appkit-gotchas.md#observation-signals-for-keyed-presentation-state)）。探针：`-CorralInspectTerminalReturn`（可选 `-CorralInspectTerminalReturnProfile` 30 轮 / `-CorralInspectTerminalReturnModeOnly` / `-CorralInspectTerminalReturnSplit` 4 窗 / `-CorralInspectTerminalReturnLong` 60 轮，结果 `/tmp/corral-terminal-return.json`，轮间静置 400 ms）。
- **已验证实测（10-bit 广色域屏，`-CorralInspectSessionSwitch -CorralInspectSessionSwitchNoForce` 写 `/tmp/corral-mac-session-switch.json`，读 `cycle > 0` `maxMainStallMs` 中位数）**：1 窗热切 `91.5–97.5 → 35.5–38.0 ms`（`postDisplayMaxStallMs = 0`）；2 窗 `116.5–122.0 → 38.5–45.0 ms`；4 窗 `113.5–114.0 → 34.0–45.0 ms`；4 窗冷切 post-display 卡顿 `405 → 22–24 ms`（−94%）；`main_ARGB16F` `3,809 → 0`、`main_CGDisplayList` `4,356 → 151`（−96.5%）。

## Mac 窗口缩放与纯 GPU 渲染优化（2026-12-20）

- **纯 GPU 聚焦标题波浪**（`macOS/Design/MacActiveTitleWave.swift`, `macOS/Panes/MacPaneView.swift`, `macOS/Terminal/MacShellPane.swift`）：移除 30 Hz `TimelineView` + `TextRenderer`（并否决引发 idle 周期翻倍 `827.2M → 1,532.5M` 的嵌套 `NSHostingView`），改为单 `NSTextField`（用 `sizeThatFits` 防 CJK+Emoji 提前截断）+ 21-stop `CAGradientLayer` alpha 遮罩 `CAKeyframeAnimation(position.x)`，在 live-resize / 遮挡 / 失焦 / Reduce Motion 时暂停；保留 `MacActiveTitleWaveMath` 与 `#if DEBUG` `CORRAL_INSPECTION_TITLE_WAVE_PHASE`。
- **Chat 表与 TextKit 单遍几何**（`Shared/UI/Chat/MacConversationTextDocument.swift`, `Shared/UI/Chat/MacConversationTable+NativeViews.swift`, `Shared/UI/Chat/MacConversationTable+Coordinator.swift`, `Shared/UI/Chat/MacConversationTable+CoordinatorLayout.swift`, `Shared/UI/Chat/MacConversationTable+CoordinatorNavigation.swift`, `Shared/UI/Chat/MacConversationTable+RowCells.swift`）：`commitContainerWidth` 消 3× 测→回退→同步循环；`MacSingleTextEngine` metrics LRU `12 → 64` 并缓存 `hasAnimatedAttachments`；`NativeGeometryKey` 按钳位 `effectiveRowWidth` 键控，超宽时纯 `dx` 平移零重测；宽不变单行跳过重测；`inLiveResize` 期间推迟 `reflowTask`/`syncHoveredRow`；`ConversationScrollView` 的 `.inVisibleRect` tracking area 仅装一次；`MacMessageTextMount`/`MacMessageRowCell` 设 `layerContentsRedrawPolicy = .never`。
- **GPU 气泡与侧栏/提示隔离**（`macOS/Sidebar/MacSidebar.swift`, `macOS/Sidebar/MacSidebarSectionDock.swift`, `macOS/Sidebar/MacSidebarFilters.swift`, `macOS/Panes/MacPromptsCard.swift`, `Shared/Core/Store/NewSessionOptions.swift`）：`BubbleBackdropView` 改 `CAShapeLayer`、`CopyActionButton` 改 `CALayer` 圆角（离 CPU `draw(_:)`）；`MacSidebarListWidthBox`（1 pt 量化）+ 独立分隔线；Smart 模式跳过 `quickFilter.count`；`CocoSessionIsolation.isCocoCwd(_:)` 改零分配 UTF-8 字节扫描；`MacPromptsResizeBoundBox` + 8 pt 量化 `maxListHeight` + `PromptTextMemo`。
- **Release `-O` 实测（`ax_resize` 81 步）**：Quiet Chat 空闲主线程周期 `827.2M → 330.2M`（−60.1%，`MacPaneHostingView` −98.8%）；Prose Chat 空闲 `827.2M → 168.8M`（−79.6%）；对角缩放自有 CPU `Table/Measure` −88%~−92%，`TitleWave`/`draw(_:)`/`isCocoCwd` −99%~−100%（剩余 ~2.0 Gcyc/s 地板在 Apple 框架层）。详见 [macos-appkit-gotchas.md](../../../../_standards/workspace-docs/swift-docs/macos-appkit-gotchas.md#gpu-masked-nstextfield-wave-animations-single-line-label-sizing-and-invisiblerect-tracking-areas-macos-273-2026-12-20)。

## 回归探针与测量纪律

- **交错 A/B 纪律**：性能数据**只认同负载窗口下的交错 A/B**（`scripts/mac_chat_table_ab.py`、`scripts/mac_chat_jump_ab.py`），报中位数与样本数；计时跑与采样/截屏分离（`sample` 增 ~13% CPU、Instruments SwiftUI 增 2–4× 卡顿）；GUI/布局探针串行执行，禁止因并发编译失败就弱化断言；独立探针（`scripts/mac-chat-stream/Probe.swift` 等）依赖 `scripts/mac-chat-reflow/Support.swift` 同步 `RichMessage`/`ChatMarkdown` 新接口。
- **探针命令**：
  - `python3 scripts/test_mac_chat_stream.py`（含 `settleParity`，先于滚动查总高 ≤ 1 pt）
  - `python3 scripts/test_mac_chat_boundaries.py` · `python3 scripts/test_mac_chat_lists.py` · `python3 scripts/test_mac_chat_reflow.py` · `python3 scripts/test_mac_chat_open.py`
  - `python3 scripts/test_mac_text_selection.py` · `python3 scripts/test_mac_markdown_rendering.py` · `python3 scripts/test_mac_session_switch.py`
  - `python3 scripts/test_mac_sidebar_header_insets.py` · `python3 scripts/test_mac_prompts_scroll.py`
