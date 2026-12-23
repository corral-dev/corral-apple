# Message images show only their alt text

## Status and ownership

Confirmed source-level initialization defect, investigated 2026-11-03; the owner then requested a root fix with regression protection and a Mac release. The initialization repair and native regression tests pass; delivery and physical screen acceptance are recorded separately below. Corral's Apple detail initialization owns this defect, not SeshKit, image creation or Markdown syntax. The owner capture shows a Claude assistant reply with image labels (comparison, A1, A2, A3) but no images or loading placeholders.

## Initial investigation evidence

- The matching native Claude assistant record contains five ordinary Markdown image declarations with absolute local PNG paths. Its body is 1,453 UTF-8 bytes, below the Markdown parser's 16 KiB bound, and all five files exist.
- The installed CLI source's `SessionHub.message_page` preserves that exact body at seq 49. An isolated hub with the real native history and a temporary derived-cache directory returns all five images through `SessionHub.image_preview` at 640 px / quality 60: 14,363, 12,562, 18,109, 12,129 and 78,128 bytes (first four JPEG, last PNG). Local host-function verification, not a probe of the running daemon or relay.
- The installed Foundation parser extracts all five `imageURL` runs from that body; each URL's `absoluteString` retains the original path and the run text is its alt label, excluding malformed Markdown and URL encoding for these references.
- `SessionDetailView.init` seeds `conversationStore` from `injectedStore` but leaves `imageLoader` nil; `prepareConversationIfNeeded` returns immediately when `conversationStore` already exists, before its injected-store branch can create `ChatImageLoader` or restore the draft.
- The iOS `SessionSplitView` supplies an injected store from its selected `ConversationPresentation`; the Mac's `MacPaneView` also injects its pane store. Both take the early-return path. The iOS selection-owned lifecycle repair made this existing shared-detail defect reachable through ordinary mobile navigation; that is not evidence the previous missing-history incident had the same root cause.
- `conversationContent` passes the nil loader to `ChatView`, so `MessageBubbleView` falls back to `ChatMarkdown.attributed` and its image-preparation call is a nil optional call: no inline attachments, no preview requests, alt labels remain.

Apple documents [`imageURL`](https://developer.apple.com/documentation/foundation/nsattributedstring/key/imageurl) as the URL attribute for a Markdown image; that attribute is not the `NSTextAttachment` Corral's loader inserts. Apple documentation and installed Foundation behavior were checked separately.

## Scope of the initial investigation

- iPhone/iPad: the production selected-conversation path has the confirmed defect and matches the owner capture. the paired iPhone was unavailable to CoreDevice; no fresh phone-rendering check.
- Mac: normal chat panes use the same injected-store detail path, so the same source-level defect applies. No GUI process was restarted or inspected; direct `ChatView` media inspection bypasses `SessionDetailView`, so its earlier successful screenshots do not test this path.
- TUI: does not use the Apple detail, image loader or attachment renderer; this defect does not apply, and native terminal image support is a separate runtime capability.
- The production daemon/relay was not queried (the saved diagnostic key is no longer paired; no new pairing created, existing pairings unchanged). Do not claim live image transport passed.

## Root-fix contract and inspected reference

Reuse the existing `SessionDetailView` draft restoration, `ChatImageLoader` and `ChatImageAttachment`, with the native hosting-test pattern from `Tests/MessageBubbleLayoutTests.swift`. Keep public SwiftUI `@State` and native text attachments; introduce no replacement renderer, controls or navigation. Internal initialization-order repair, not a change to framework semantics: initialize the detail's local collaborators independently of whether its conversation store was injected or created locally. Preserve the container's ownership of loading, watch/unwatch and store lifetime; do not create a second store or restart history subscriptions to obtain a loader. Retain host/session/client isolation, draft restoration and cache behavior.

A regression must mount the real `SessionDetailView` with an injected store — not only parse Markdown or mount `ChatView` with a manually supplied loader — verify inline attachments and host preview loading, then inspect the same message in installed iPhone/iPad and Mac clients. Also cover draft restoration and client replacement, which the early return skips. Do not patch SeshKit, rewrite the assistant's references, or weaken the host's message-reference containment check.

## Implemented repair and verification

The detail prepares its image loader and draft before the existing-store return, and the unreachable duplicate injected-store setup is removed. Existing stores remain container-owned; repeated preparation neither reloads the draft over current input nor replaces the loader/store. No parser, host or navigation behavior changes.

`MessageBubbleLayoutTests` mounts the production `SessionDetailView` with an injected store and no image-loader environment: five cached previews must become five non-placeholder native attachments, the saved draft must appear, and an edited draft must survive repeated preparation. A second mounted test replaces the detail identity and verifies old attachments and drafts do not leak. The fixture isolates hosts/drafts on disk and restores its in-memory host list without altering user pairings. The full 22-case native Markdown/bubble/detail suite passes on the Duo simulator; the 483-case portable Core suite also passes, including selection/client-replacement and watch-ownership regressions. Neither establishes physical-device screen acceptance or live production image transport.

The replacement fixture originally kept a `NavigationStack` as the unchanged hosting root, which retained its previous root content despite replacing the nested detail. It now mounts and replaces the detail itself through its production store-identity boundary and waits for new native content instead of a fixed animation delay; old-content and wrong-draft assertions remain. That fixture result is not attributed to a product navigation regression.

Complete logs remain under the agent-workflow checkout receipts. Existing native Markdown, serial camera-queue and no-AppIntents tool diagnostics keep their individual assessments in the [performance guide](../PERFORMANCE_KNOWLEDGE_BASE.md#new-session-delivery-diagnostic-review). Changed sources emit no new compiler warning. The iPad's fresh pre-delivery capture shows the lock screen and the paired iPhone fails its CoreDevice usage assertion, so neither provides changed-screen evidence.

## Structural-newline duplicate images

The first fresh Mac main-window capture after restoring the loader showed the real Finder preview twice. Compiling production `ChatMarkdown` against the reported body confirms ten `imageURL` runs for five declarations: each label is followed by a synthetic newline that inherited the same image attribute — a second rendering defect previously hidden by the nil loader.

The reusable mutation/attribute boundary and regression requirements are in the [Swift standard](~/Codes/_standards/swift.md#structural-separators-must-not-become-media-references). Corral inserts explicit unstyled separators instead of inheriting image attributes. The native Mac text-network probe verifies five declarations produce five image runs, two intentional references to the same URL stay two images, a whitespace alt label is retained, and its existing 560 paragraph/list width/font transitions pass. The nine-case iOS Markdown suite adds the same count and separator assertions. Re-running the exact reported body against corrected production Markdown source returns five image runs, not ten.

## Delivery

Repair `f29be8d` shipped from release commit `47b177c`, durable release receipt `20261103-171823`.

- **Mac 0.3.162 (167):** universal Developer ID Release, notarized app and DMG, published [download](https://github.com/corral-dev/corral-apple/releases/tag/mac-v0.3.162) and signed Sparkle feed. The installed executable matches the preparation receipt and its active client reports ready local control/data. Independent downloads of the 16,851,767-byte DMG and appcast match GitHub's SHA-256 digests; the newest feed item is 0.3.162 with the signed update ZIP.
- **iPhone/iPad 1.0.212 (224):** signature/profile validation and AppShelf upload succeeded (release 427, delivery job `33ba111706fe82fac50df64a`). The actual signed app was installed on the paired iPad and CoreDevice reads back 1.0.212/224. Direct iPhone installation failed because the device is unavailable; [Safari installation](the private install shelf) remains available after passkey sign-in. No iPhone installation is claimed.
- Full release Debug/static-analysis, universal Mac Release and generic iOS Release logs were inspected; only the individually assessed native Markdown, serial camera and no-AppIntents/build-tool diagnostics remain, none introduced by these fixes.

## Remaining visual acceptance and diagnostic improvement

The fresh installed Mac capture shows a connected session list with no selected conversation, not the affected image message. The earlier Debug main-window capture demonstrated the initialization repair and exposed the second duplicate-image defect; the exact-body run-count regression verifies that mechanism, not a fresh installed-message visual pass.

A later same-source Debug media probe connected to the real host and loaded nine referenced previews but selected seq 352, a newer bare-path message, reporting zero inline attachments: its `last referenced message` heuristic is not a valid selector for the original report. That failed assertion is not a product pass. Improvement item: select an explicitly named message containing explicit image declarations and mount `SessionDetailView`, rather than a bare-mention `ChatView` fixture. The installed Release was restored and is the sole running Corral GUI process after the probe.

Fresh iPad captures show its lock screen and iPhone capture fails with CoreDevice 4016, so physical iPhone/iPad image appearance and the installed Mac message remain unverified. No pointer, unlock, virtual display or user-history mutation was used; the task-booted simulator is shut down. These limits do not negate publication or installation evidence, but must not be described as completed screen acceptance.

The current presentation requirement is [Inline cited images](../UI_DESIGN_KNOWLEDGE_BASE.md#inline-cited-images-owner-correction-2026-10-27); the separate history-lifecycle investigation is [iPhone detail loses history](2026-11-02-claude-detail-empty.md).

## 2026-12-13 follow-up: EMSGSIZE frame drops, stale `failedRefs`/client binding, and Antigravity user uploads

Reusable WebSocket frame-cap (`maximumMessageSize`), `sips` PNG bloat, and transient media-cache rules are promoted to [client-backend-integration.md](~/Codes/_standards/workspace-docs/swift-docs/client-backend-integration.md#nine-urlsessionwebsockettask-1-mib-default-frame-cap--transient-media-loader-caching-2026-12-13).

A second alt-text-only incident (plus missing user-uploaded screenshots in Antigravity turns) traced to five concrete defects across SeshKit, `corral-remote`, and the Apple client:

1. **WebSocket 1 MiB default frame cap (`EMSGSIZE`, `errorCode: 40`):** `RemoteHandshake.swift` never configured `URLSessionWebSocketTask.maximumMessageSize` (defaults to 1 MiB), whereas `corral-remote` allows up to 2.4 MiB raw media frames (~3.2 MiB base64). `encode_with_sips` in `corral-remote/src/media.rs` also expanded a 323 KB quantized PNG (`2228×1266`) into an 890 KB 32-bit RGBA PNG (`1600×909`, ~1.18 MiB base64), triggering `planeFailed` (`EMSGSIZE`) on the data plane.
   - **Fix:** Set `task.maximumMessageSize = 16 * 1024 * 1024` in `RemoteHandshake.swift`; guard `encode_with_sips` in `media.rs` so resized PNG output never bloats past an original PNG that already fits within `budget` (unit test `png_preview_does_not_bloat_past_original_when_original_fits_budget`).
2. **Permanent `failedRefs` poisoning on transient errors:** `ChatImageLoader.requestImageData` inserted `"\(seq)|\(ref)"` into `failedRefs` on *any* thrown error (including `EMSGSIZE` / disconnect / cancellation), never removed it on later success, and checked `failedRefs` before `cachedImage` in `inlineImages`.
   - **Fix:** Only record definitive `not_found` (`WireProtocol.eNotFound`) or invalid image bytes in `failedRefs`; never poison `failedRefs` on transient transport errors; clear `failedRefs` on cache hit / decode success; check `cachedImage` before `failedRefs` in `inlineImages`.
3. **Cold-launch / reconnect loader binding & prepare cache key:** `MacPaneView.retainedImageLoader` and `SessionDetailView.prepareConversationIfNeeded` cached `ChatImageLoader` (and iOS `ChatFileLoader`) with `client == nil` on cold launch and never rebound when `appModel.client` connected/reconnected; `MacMessageRowCell.lastPreparedKey` omitted `mediaAvailable`/`mediaGeneration`, `MessageImageTile.LoadKey` omitted `clientGeneration`, and `MessageBubbleView`'s `.task(id:)` omitted availability/generation.
   - **Fix:** Added `bind(client:hostID:)` + observable `clientGeneration` on `ChatImageLoader` (and `bind(client:hostID:)` on `ChatFileLoader`), called from `MacPaneView.retainedImageLoader` and `SessionDetailView` (`prepareConversationIfNeeded` + `.onChange`), and wired `mediaAvailable`/`mediaGeneration` into `MacConversationTable`, `ChatView`, `MessageImagesView`, and `MessageBubbleView` (regression `checkMediaPrepareRetriesWhenMediaBecomesAvailable` in `scripts/mac-chat-boundaries/Probe.swift`).
4. **Antigravity user-uploaded screenshots dropped in `read_activity`:** `SeshKit`'s `activity/runtimes.rs::read_antigravity` called `ag::unwrap_user_request(raw)` instead of `ag::unwrap_user_request_with_media(raw)`, omitting `.user_uploaded/uploaded_media_*` paths that `HostPasteAttachment` relies on for user image tiles.
   - **Fix:** Switched `read_antigravity` to `ag::unwrap_user_request_with_media(raw)` upstream in SeshKit (`8520ad8`, test `antigravity_activity_preserves_uploaded_media_paths`) and advanced `corral-rs`'s `seshkit-core` pin.
5. **User screenshot bubble overlapping subsequent rows + double-scaled tile size + raw upload paths in `Your prompts`:** When a user bubble with `.user_uploaded/...` images loaded its preview, `ChatView.mediaRevision` only tracked `imageLoader.mentionRevision` (never bumped by `MessageImageTile -> loader.load`), `MacConversationTable`'s off-screen `measurer` lacked row/media `.id` and `MessageImageTile` kept stale `@State phase` instead of reading `cachedImage` in `body`, `MacConversationTable.row(_:content:reportedHeight:width:)` dropped valid live-height corrections whenever `renderKey` refreshed after cell mount, and `MessageImageTile`/`LocalEchoImagesView` scaled by `interfaceScale` twice (`displaySize` + `.interfaceFrame`).
   - **Fix:** Included `imageLoader.revision` in `ChatView.mediaRevision` for user-attachment and resolved-mention rows; derived `effectivePhase` from `loader.cachedImage` in `MessageImageTile.body` and removed double `interfaceScale` + off-screen `displayScale` drift; keyed `MacConversationTable`'s `measurer` by `row.id|mediaRevision` and accepted live height corrections matching `rows[index].value` (regression `checkFallbackRowGrowthUpdatesTableHeightWithoutOverlap` in `Probe.swift`); switched `MacPromptsCard`, `UserPromptsView`, and composer history to `chatBodyText` with localized fallback `chat.image.attachment_label`.

<!-- 该文档整理/压缩于 2026-12-13 -->

## 2026-12-21 follow-up: Ephemeral `/tmp` image wipes, client tier fallback, same-instance `RemoteClient` rebind & pre-push gate

Confirmed incident on `pi:b6cd8f6f` (`🥥 设计 Coco 椰果造型`): all 10 images were written to `/tmp/coco.dFxR9g/` on 2026-12-17 and remained intact in the Mac disk cache (`~/.config/corral-mac/cache/chat-images/`, mtimes 21:47–22:12), proving rendering originally worked. After a Mac reboot wiped `/tmp/coco.dFxR9g/` (62/96 local Markdown images in recent 7-day Pi sessions targeted `/tmp/` or `/var/folders/.../T/`, and 49 were already deleted), `corral-remote/src/media.rs` had only a volatile 48-entry in-memory LRU and returned `not_found`, causing the iPhone client to drop the attachments and show only alt labels (`Coco 新版`, `Coco 材质对比`).

Root fixes across host, Apple client, and gates:

1. **Durable host-side media archive (`corral-core::media_archive` + `corral-remote` + `corral-daemon::media_archiver`):** Content-addressed archive under `~/.cache/corral/media-archive/` (`blobs/<sha256>` + `refs/<key>.json`, bounded LRU default 512 MiB, `0o600`, atomic rename, respects `CORRAL_CACHE_DIR` / `CORRAL_CACHE=0`). `corral-remote` writes through on live `media.image` hits and falls back to the archive on `not_found` for both `media.image` and unchained `media.file` strictly **after** message containment verification. `corral-daemon::media_archiver` proactively archives local images cited in changed/recent sessions across all 6 active runtimes on a low-priority background thread.
2. **Client lower-tier disk cache fallback (`ChatImageLoader` + `MessageImagesView`):** Keep `cachedImage(seq:ref:tier:)` strictly `>= tier` so Wi-Fi LAN still upgrades low/medium caches, and add `bestCachedImage(seq:ref:preferredTier:)` / `bestCachedAnimatedData(seq:ref:preferredTier:)` to fall back to lower-tier cached copies on frame 0 and when higher-tier fetches fail or return `not_found`.
3. **Same-instance `RemoteClient` rebind & `mediaRevision` invalidation:** Track `RemoteClient.connectionGeneration` (bumped on every successful hello handshake), include `supportsMediaImage` and `connectionGeneration` in `SessionDetailView.mediaClientBindingKey`, clear `missing` and `failedRefs` when `ChatImageLoader.bind` detects a client/host/availability/generation change, and include loader presence, availability, and `clientGeneration` in `ChatView.mediaRevision`.
4. **Regression tests & pre-push gate:** Add host archive/containment/daemon-archiver tests in `cli/corral-rs` (gated by `cli/.githooks/pre-push`), add space-padded Coco Markdown reference, lower-tier cache fallback, and same-instance reconnect tests in `apple/Tests/`, and extend `apple/.githooks/pre-push` to run portable chat/media/Markdown tests and localization checks whenever `Shared/Core/`, `Shared/UI/Chat/`, or related tests change.

<!-- 该文档整理/压缩于 2026-12-21 -->
