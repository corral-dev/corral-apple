# iOS/iPadOS 富媒体滚动、流式投影与启动性能机制

> 从 [PERFORMANCE_KNOWLEDGE_BASE.md](../PERFORMANCE_KNOWLEDGE_BASE.md) 拆出的 iOS/iPadOS 客户端性能机制卡。

## 启动、分钟时钟与流式后缀投影

- **单次根 `AppModel` 初始化**：iOS 在注册通知代理后于 `CorralApp.init` 创建唯一根 `AppModel`；**禁止同时在 `@State` 声明处给默认构造**（Swift 会先求值默认构造再被 `init` 覆盖，平白重复读盘与调度）。
- **流式草稿 O(1) 后缀投影（`ConversationStore.timelineItems`）**：纯草稿事件只更新末尾合成后缀，前缀（正式历史、本地发送、工具组 ID、提示投影、运行中工具标记）完全不重算；空白或纯元数据变更不发布。`ConversationStreamingTests.testLongHistoryStreamBurst`（300 条历史 + 240 delta，iOS 27.1 模拟器 Debug）：`8.74–9.26 s` → **`1.09–1.88 ms`**。
- **iPhone 会话列表分钟刷新**：保留原生 `List`、导航、三行等高与相对时间格式，单列表时钟仅驱动时间标签刷新（保留精确初始墙钟不向下取整，退出搜索或回前台须恢复）。验证：`scripts/test_ios_session_clock.py`（80 合成行分钟边界 0 次重建列表/行体，滚动偏移不跳动）。

## 50% 封顶气泡 TextKit 1 强制契约（2026-10-27）

- **必须显式启用 TextKit 1（`UITextView(usingTextLayoutManager: false)`）**：UIKit 默认 TextKit 2 使用视口估算，与 Corral 的 TextKit 1 离屏测量器不一致，会导致同源内容滚动范围跳变（实测 `2,294 → 2,329 pt`）。禁止把 `EdgeFadeTextView`/`SelectableTextView` 切回 TextKit 2。
- **防刷新重置滚动位置**：展示等值判定须忽略重建的附件包装对象身份（但保留位图、几何、源文本、字体、颜色与链接比较），内容未变时不得替换 `NSTextStorage` 或重置气泡内滚动偏移；图片真实加载改变高度时须锚定首可见字形及其偏移。

## iPad/iOS 富媒体聊天滚动优化（2026-12-26）

针对长图文会话（18 条消息、13 KB 表格正文、6 张高分截图、4 个 50% 封顶内滚气泡）在 `iPad Pro 13-inch` 模拟器 `xctrace` Time Profiler（16 s `axe swipe` 全程上滚）下的四大瓶颈：

1. **消除逐帧 `@State` 滚动几何重绘风暴（`Shared/UI/Chat/ChatScrollView.swift`, `iOS/Views/Chat/ChatPinchZoomModifier.swift`）**：将非渲染态运行期状态迁入非 `@Observable` `ScrollRuntime`（与 `ChatPullToLoadEarlier` 的 `PullRuntime`）；用离散阈值（`nearTop`/`nearBottom`/`pastTop`/`overflows`）+ 仅静止态 `PinnedLayout` 替代连续 `distanceFromTop`；`isAutoLoading && !isUserScrolling` 期间保住前插前 `topVisibleID` 锚点；守卫 `ChatPinchAnchorView.attachIfNeeded()` 防重复装代理。
2. **异步图像解码、内联图去重与显示尺寸缓存（`Shared/UI/Chat/ChatImageLoader.swift`, `Shared/UI/Chat/ChatImageAttachment.swift`）**：对同消息中已出现显式 Markdown 图片语法的规范路径，跳过重复嵌入 `file://` 链接附件（保留链接可点击）；按 loader/revision 缓存 `rendered(text:dark:seq:)`；`ImageIO` 解码（`preparingForDisplay()`）与写盘离 `@MainActor`；iOS 覆写 `ChatImageAttachment.image(forBounds:textContainer:characterIndex:)`，用 **24 MiB** 有界 `scaledCache` 缓存与显示尺寸一致、无透明通道时标记不透明的 sRGB 位图（接入 `ClientMemoryPressure` 清理）。
3. **去离屏 `CALayer.mask` 与共享 TextKit 块装饰索引（`Shared/UI/Chat/SelectableAttributedText.swift`, `MessageBubbleView.swift`, `ChatMarkdownVisuals.swift`）**：封顶气泡移除 `EdgeFadeTextView.layer.mask = CAGradientLayer()`，改为轻量 SwiftUI 顶/底纯色 `LinearGradient` 叠层（`hasMoreAbove`/`hasMoreBelow`）；缓存 `hasAnimatedAttachments`；`SelectableTextView.naturalSize` 复用共享单 TextKit 1 sizer `UITextView`，全宽助手行（`!hugWidth`）跳过第 2/3 遍收紧布局，流式封顶气泡在用户未拖拽时自动跟底（共享模式见 [ios-uikit-gotchas.md](../../../../_standards/workspace-docs/swift-docs/ios-uikit-gotchas.md#capped-rich-text-scrolling-with-media)）；`nsAttributedString` 字体/配色改定向 `addAttribute`；`ChatMarkdownLayoutManager` 增加按 storage 缓存的 `BlockDecorationIndex`（每次编辑仅单键 `enumerateAttribute` 扫一次，消滚屏时逐瓦片字典桥接）。
4. **iPad Split View 详情隔离（`iOS/Views/Sessions/SessionSplitView.swift`）**：将 `appIconBadgeCount` 与通知 `metadataEpoch` 观测迁入零布局 `SessionSplitListObservers`，`SessionSplitView.detail` 改按 key 订阅 `observedSession(for:)`，使无关侧栏更新不刷新 `SessionDetailView`/`ChatView`。

### 实测前后对比 `[FACT]`（iPad Pro 13-inch 模拟器，16 s 同负载，主线程不含 AX）

| 指标 | 优化前 | 优化后 | 降幅 |
|---|---:|---:|---:|
| `CGImageResample`（CPU Lanczos） | `62 ms` | **`4 ms`** | **−93.5%** |
| `CGImage/ImageIO` 总计 | `100 ms` | **`15 ms`** | **−85.0%** |
| `ChatMarkdownLayoutManager.drawBackground` | `8–24 ms` | **`1 ms`** | **−87.5%~−95.8%** |
| `SwiftUIGraph`（`flushTransactions`/`Subgraph`） | `640 ms` | **`286 ms`** | **−55.3%** |
| `CA::Transaction::commit` / `ChatViews` | `437` / `34 ms` | **`282` / `18 ms`** | **−35.5%** / **−47.1%** |
| 主线程卡顿突发 `≥ 33 ms` / `≥ 16 ms` / `max` | `11` / `15` / `69.0 ms` | **`1` / `5` / `42.0 ms`** | **−90.9%** / **−66.7%** / **−39.1%** |

- 跨端收益：`Shared/UI/Chat/` 改动（`ChatImageLoader` 去重/缓存/异步解码、`ChatMarkdownLayoutManager` `BlockDecorationIndex`）同时惠及 macOS；`EdgeFadeTextView`、`scaledCache`、`ChatPinchZoomModifier` 与 `SessionSplitView` 仅属 iOS/iPadOS。
