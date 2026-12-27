# Mac 冷启动、设置、侧栏拖拽、搜索与终端性能机制

> 从 [PERFORMANCE_KNOWLEDGE_BASE.md](../PERFORMANCE_KNOWLEDGE_BASE.md) 拆出的 Mac 外壳启动、Settings、侧栏交互/Smart List、全局搜索、终端链路与 Profiling 机制卡。

## Mac 冷启动优化（2026-11-28）

- **已落地机制**：
  1. **二进制裁剪（`Configuration/Release.xcconfig`）**：开启 `DEAD_CODE_STRIPPING = YES` 与 `DEPLOYMENT_POSTPROCESSING = YES`（arm64 可执行体 `25 MB → 10 MB`，−60%）。
  2. **UI 前并行引导（`macOS/CorralMacApp.swift`, `Shared/Core/Network/RemoteHandshake.swift`, `Shared/Core/Store/HostKeychain.swift`, `Shared/Core/Store/HostStore.swift`, `Shared/Core/Store/SessionListCache.swift`）**：`CorralMacEntry.main()` 在 T=0 ms 后台启动 `LaunchHandshakePrewarmer` 预读 `paired-hosts.json`、用 `OSAllocatedUnfairLock` 缓存不可变 X25519 设备私钥（消 29 ms CPU + ~50 ms Keychain IPC）、预读 `SessionListCache`、并发赛跑控制面与数据面握手（8 s 过期并在失配/取消时拆 socket）；`RemoteClient.hello` 不再因数据面绑定阻塞控制 RPC；`HostStore.upsertHost` 在主机公钥未变时跳过 Keychain 写。
  3. **单遍 Frame 0 与 SWR 缓存（`macOS/MacRootView.swift`, `Shared/UI/AppModel.swift`, `macOS/Panes/MacWorkspace.swift`, `Shared/Core/Store/DesktopLayoutModels.swift`）**：`CorralMacApp.init()` 同步挂载真实侧栏、缓存行、工作区与工具栏（去一次性 `ProgressView()` 壳）；按主机缓存 `DesktopLayout`/`HostCapabilities`/`connectedRuntimes`；`MacTransientFeedbackOverlay` 与 `MacRootWorkspaceSync` 隔离横幅与命令状态。
  4. **冷启动 `unchanged` 快路径**：首连 `beginConnectionEpoch(preserveCachedVersion: true)` 保留确定性内容哈希 `version`，命中 `{unchanged: true}` 免全表重解码与重绘（重连保持默认 `false` 全量同步）。
  5. **子系统延后初始化（`macOS/Notifications/MacNotifications.swift`, `macOS/Updates/MacCLISync.swift`, `Shared/UI/Chat/ChatMarkdown.swift`）**：`MacSessionPresentationPreferences` 惰性创建单会话观察包装、`NativeSidebarSelection` 共享单 `TableSelectionHub`、Sparkle（2.0 s / 按需）、`MacCLISync`（2.5 s）、通知账本/分类/音效（1.2 s / 按需）、`ChatMarkdown.prewarm`（600 ms `.background`）。
- **Release+dSYM 实测 `[FACT]`（124 会话）**：`snapshot` `705 → 147 ms`（−79.1%）；`connect` `1,242 → 150 ms`（−87.9%）；`ready` `1,329 → 802 ms`（−39.6%）；主线程启动 CPU `816 → 369 ms`（−54.8%）；Keychain 主线程写 `29 ms → 0.0 ms`；`NSToolbar` `194 → 83 ms`（−57%）。
- **空闲重绘风暴治理（2026-11-25）**：`AppModel` 移除 200 ms `beginWatchingClientState` 轮询改事件回调 `RemoteClient.addStateChangeHandler` + 不等值守卫；`SessionListStore` 内部字典标 `@ObservationIgnored` 并缓存 `windowSessions`/`waitingCount`/`windowRevision`；`WireMessage.unpackPayload` + `WireFrameEnvelopeHeader` 实现单遍解码与 O(1) `wireByteSize`。空闲 CPU `~3.0% → 0.0–0.1%`，`diffMemgraphs` 空闲增引用 `+4,483 → +49`。

## Mac 设置窗口与控件交互（2026-11-29）

- **独立单实例窗口（`macOS/Settings/MacSettingsView.swift`, `macOS/CorralMacApp.swift`, `macOS/MacRootView.swift`）**：Settings 迁出主窗口共享 `NavigationSplitView`/`NSToolbar`，改用独立 `Window(id: "settings")`（`780 × 680 pt`，`.defaultLaunchBehavior(.suppressed)`，`.restorationBehavior(.disabled)`），彻底消除主窗 macOS 26 Liquid Glass `NSToolbar` 与 `.searchable` 重建（`71–81 ms → 0–3 ms`；3 轮开关主线程 CPU `1,261 → 612 ms` −51.5%，热开 `204 → 76–77 ms`，关闭 `237 → 36–57 ms`）。**已否决**：`ToolbarContent.hidden(_:)` 在 macOS 26 上触发多帧 Liquid Glass 动画令 `NSToolbar` 退化至 `90–142 ms`，已撤回。
- **去主线程 Hang 与隔离**：`Shared/UI/NotificationSoundPicker.swift` 的 `NotificationSoundPreview.play(_:)`（原 `1,901.8 ms` Hang）迁入专用串行 `DispatchQueue(qos: .userInitiated)` 并按队列缓存 `SystemSoundID`（`AudioServicesCreateSystemSoundID`/`AudioServicesPlaySystemSound`）；`MacWorkspace` 归属 `CorralMacApp.init()`，明暗/语言放 `MacSceneAppearanceAndLocale`（切外观零 `MacRootView.init`/读盘）；`Shared/UI/Chat/SessionDetailView.swift` 配合冻结隐藏工作区字号缩放；`macOS/Design/MacInterfaceZoom.swift`、`macOS/Notifications/MacNotifications.swift`、`macOS/Updates/MacCLISync.swift`（60 s TTL + 后台 `locateHomebrew()`）、`Shared/Core/Store/HostPluginCache.swift` 与 `Shared/UI/Plugins/HostPluginFeed.swift` 全转异步后台 I/O。结果：`md-tool hangs --min-ms 50` 从 `1 Hang + 2 Microhangs` 降至 **0 Hangs / 0 Microhangs**。

## Mac 侧栏分隔线拖拽、Smart List 与滚轮（2026-11-29 ~ 12-12）

- **拖拽 UX 不可退让红线（Owner 裁定 2026-11-22）**：分隔线与左右两栏必须直接跟手移动，**禁止**加过渡动画、空白占位符或松手后再跳宽；Agent TUI 拖拽期间须保持原 SwiftTerm 表面与实时输出可见，仅在尺寸稳定后应用字号适配与 grid 投票（禁替为空白占位）。
- **防根视图每像素失效**：`macOS/Panes/MacSplitArea.swift` 保留 `0 <-> >0` 折叠/展开立即生效，连续拖拽 `sidebarInset` 取整后去抖 **160 ms**；`WindowMinimumWidthKey` 隔离进 `MacWindowMinWidthContainer`（禁在 `MacRootView.init` 构造 `HostWorkflowFeed` 或做读盘）；`splitWidth`/`splitHeight` 改在 `MacRetainedPaneLayout.placeSubviews(in:)` 更新；`macOS/Panes/MacPaneView.swift` `paneFrames` 仅在 `!usesNativeMount` 挂载；`macOS/Panes/MacPromptsCard.swift` 4 pt 量化 + `LazyVStack`；`macOS/MacRootView.swift` `sidebarWidth` 8 pt 量化；`macOS/Sidebar/MacSidebarFilters.swift` 用 `.onScrollGeometryChange` / 固定高 `GeometryReader` 替代 per-pixel `@State viewportWidth`；`Shared/UI/Composer/MacComposerTextView.swift` `ComposerNSTextView.measuredContentHeight(forWidth:)` 空串短路；`Shared/UI/Design/SessionIdentityBackground.swift` 水印尺寸 8 pt 量化防重栅格化 Emoji。
- **拖拽实测与平台地板（`-CorralInspectSidebarResize -CorralInspectConversation`）**：Chat 模式主线程采样 `2,407 → 867`（−64.0%），`GraphHost.flushTransactions` `1,472 → 80`（−94.6%），`max` 步时 `49.26 → 25.01 ms`；TUI 模式采样 `2,356 → 722`（−69.4%），`max 39.13 → 23.25 ms`。macOS 27.3 `-O` 消融证实 SwiftUI `NavigationSplitView` + `List` 空右窗地板约 `17.5 ms setPosition / 21.3 ms total`（纯 AppKit 为 `3.82 ms`）。共享模式见 [macos-appkit-gotchas.md](../../../../_standards/workspace-docs/swift-docs/macos-appkit-gotchas.md#navigationsplitview-sidebar-divider-drag-redraw-storms-macos-26-2026-11-29)。
- **Smart List 投影缓存（2026-12-12）**：每侧栏保持单一投影（键含 host/store、window & metadata revisions 含别名/删除、runtime 可用性、snapshot、layout、filter scope），在下一乐观活跃会话暂存边界过期；复用默认展开与预览，但始终对实际显示 keys 与 Show More/Less 对齐；dock 仅在结构变化建行索引并在每次滚动读实时 header 矩形。复现：`-CorralInspectSidebarClickSwitch -CorralInspectSmartList`（可选 `-CorralInspectSmartRuntimes`）+ `python3 scripts/check_mac_smartlist_profile.py /tmp/corral-sidebar-click-switch.json`（折叠/展开投影构建 `34 → 0`、热切 `55 → 0`，折叠 `73 → 26 ms`、展开 `65 → 34 ms`、热切高亮 `84 → 19 ms`）。
- **侧栏滚轮与分钟时钟隔离**：保持原生 `List` 选区与两行行高，滚轮不得重投影元数据；相对时间共享单侧栏时钟且仅由时间标签观察（分钟边界 0 次重建列表/行体，验证 `python3 scripts/test_mac_sidebar_clock.py`）。遮挡/休眠屏会跳过合成，采样滚轮 CPU 不能跨屏态直接对比（见 [apple-performance-profiling.md](../../../../_standards/workspace-docs/swift-docs/apple-performance-profiling.md#active-display-attribution-and-three-phase-ui-switch-benchmarking-macos-2026-11-27)）。

## 全局搜索交互与 500 ms 延迟契约（2026-10-06/07）

- 非空输入立即显示原生进度指示（含 debounce 期），仅在当前查询完成后显示无结果；Return 打开高亮项（方向键只改选区），未在本地窗口的命中先经 `session.get` 解析摘要并 `rememberOpened` + `applySessionEvent`（**不替换落盘列表窗口**），重复点击/Return 合并，已缓存摘要零远端往返，渲染上限 40 条。
- **延迟契约**：索引就绪的本地主机须在 **500 ms** 内出结果，采用 **50 ms** 可取消输入去抖（`Task.sleep(for:tolerance:clock:)` 于 `.task(id:)`，替代原 280 ms）。实测：`搜索` 486 ms、`的` 385 ms、`timeout` 375 ms。验证：`-CorralInspectSearch` + `CORRAL_INSPECTION_SEARCH_DELAY`（排除启动耗时）。

## Mac 助手终端渲染、滚动与输入（2026-10-25 ~ 11-14）

- **依赖与渲染边界**：锁定维护版 **SwiftTerm 1.99.1**（`2f573f73...`，禁自研渲染器或改 DerivedData），走公开 API 替代直接可变 `getTerminal()`，在镜像终端 `TerminalDelegate.send` 丢弃解析器自动回包（tmux 已应答），保留 10,000 行历史、键盘/鼠标/粘贴与选区；Metal 渲染配 CoreGraphics 回退（Mac 0.3.165 修复 Metal 路径 IME 光标锚点）。
- **合并窗口与滚动卡顿根因（含已撤回实验）**：主机合并上限保持 **12 ms**（已撤回 50 ms 实验，造成可见刷新退化；已撤回 iTerm2 风格 32-report 滚轮放大实验；已撤回 30 fps 渲染上限/drawable 饥饿假设），首包空闲立即发，突发阈值 `TerminalStream._COALESCE_MAX_PENDING_BYTES = 2 KiB`（2026-11-14 修复，原 8 KiB 把两次 ~4–7 KB 全屏重绘并成一帧导致掉帧；详见 [CLI 性能知识库](../https://github.com/corral-dev/corral-tui/blob/main/docs/PERFORMANCE_KNOWLEDGE_BASE.md#the-8-kib-bypass-merged-redraws-measured-2026-11-14) 与 [2026-11-12-mac-agent-tui-scroll-cadence.md](../troubleshooting/2026-11-12-mac-agent-tui-scroll-cadence.md)）。修复后单格滚动事件到帧中位 `24.2/29.9 → 16.7/14.8 ms`、`p95 93.1/113.1 → 62.9/48.4 ms`，有效帧率 `~29–31 → ~47–50 fps`。
- **终端输入与探针纪律**：`-CorralInspectTerminalTyping` + `CORRAL_INSPECTION_SESSION_KEY` + `CORRAL_INSPECTION_TYPING_OUTPUT`（可选 `CORRAL_INSPECTION_TYPING_STREAMING=1`）仅限 cwd 含 `corral-phone-acceptance-typing-` 的一次性 Pi 会话；锁屏/遮挡时 SwiftTerm 暂停渲染不算通过，`CORRAL_INSPECTION_TYPING_BENCHMARK_VISIBILITY=1` 仅作基准开关不改 Release 行为且不替代真实可见窗；终止探针前须等 `phase=restored`。

## Mac Release+DEBUG Profiling 规范

- **必须保留 Developer ID 签名**（**严禁 `CODE_SIGNING_ALLOWED=NO`**，否则触发 `the maintainer team.com.caozc.corral` Keychain ACL 弹窗；见 [xcode-debugging-gotchas.md](../../../../_standards/workspace-docs/swift-docs/xcode-debugging-gotchas.md#local-macos-profileinspection-builds-touching-keychain-must-keep-developer-id-signing-2026-11-27)）：
  `xcodebuild -scheme CorralMac -configuration Release -derivedDataPath .derivedData-mac-profile -skipPackagePluginValidation ARCHS=arm64 ONLY_ACTIVE_ARCH=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEBUG CORRAL_DIRECT_DOWNLOAD' build`
- 归因使用 `xcrun xctrace record --template "Time Profiler" --attach <pid>` 或 `--all-processes`（多副本并存时 `--launch` 会歧义/挂起）；SwiftUI 模板仅导出 `swiftui-update-groups`（全量 `swiftui-updates` 超 5 GB）。用 `-CorralInspectConversation` + `CORRAL_INSPECTION_SESSION_KEY` 抓聊天窗时须选聊天模式会话（`corral.mac.paneModes` 按会话持久化）。计时前必须移除临时 `print`/堆栈打点（会放大停顿 >100%），计时与采样/截屏分离，单次只跑一个 Corral GUI 并在 `/tmp/corral-mac-acceptance.lock` 下串行执行。
