# Blank "No sessions" after a notification tap (2026-09-30; corrected 20:20)

## Symptoms / triggers

Notifications arrive, but tapping one lands on a blank "No sessions" screen;
tapping a new session's notification shows an empty page; tapping a notification
for a deleted session gets stuck on blank.

## Decision (read this first)

- A tap has two legs: the host leg (`CorralApp` swaps the root `NavigationStack`
  to the tapped paired host) and the session leg (that host's `SessionListView`
  opens the `session_key` detail).
- The session leg must **never** push a route for a key missing from the snapshot:
  the old logic consumed the ticket and pushed anyway, the detail found nothing,
  and the consumed ticket blocked all later recovery. That was the blank screen.
- **Correction: `sessions.list/watch` is a window (`has_more`), never an
  authoritative catalog.** No list response — bounded, `unchanged`, or stale — may
  declare the target gone. An unknown key is resolved with a direct `session.get`
  lookup once the host is connected: found → merge into the store (keep the tapped
  key as an alias when the server returns a canonical key) → open the exact session.
  Only the server's explicit `not_found` consumes the ticket, and then with a
  visible dismissible "session is no longer in the list" recovery. Transport
  failures keep the ticket retryable. One lookup per ticket; superseded or
  wrong-host results are dropped without consuming or opening stale targets.
- **Cold launch:** the delegate is assigned before finish-launching, so a tap can
  arrive before the model attaches. The request is stored unconditionally; paired-host
  validation and the connection kick are deferred until `configure()` replays them,
  and the root calls the routing on appear — a pre-appearance tap cannot be lost.
  Unpaired hosts stay stored-but-harmless: no navigation, no synthesized input.
- **Pending display:** while a tap waits with an empty list, the list shows loading
  when the host is connected (lookup in flight), and connection/retry recovery when
  offline or after a transient failure. A pending-tap error on a non-empty list gets
  a Retry action that preserves the exact pending host/session/ticket and rechecks
  client ownership. The silent empty screen never renders for a pending tap.
- Search filters cannot cause a miss (`session(for:)` reads unfiltered records), and
  neither can collapsed sections. Key-identity questions are answered server-side
  (`require_session` alias resolution), never guessed on the phone.

## Implementation

- `SessionListView.openPendingNotificationSession` + `lookupNotificationSessionIfNeeded`
  (client/host/ticket rechecked after every await), `SessionListPlaceholder` policy
  (exact rendering logic, portable-tested), `SessionListStore` read/merge/alias only.
- `PushRegistrar`: store-before-model, `kickPendingHostConnection()` replay on
  `configure()`; `CorralApp.init` delegate assignment + explicit routing on appear.
- Pure portable policy in `NotificationReply` (`resolveTap`, `shouldStartLookup`,
  `classifyLookupError`, `routablePendingHost`) — the exact logic the view/registrar use.
- Regression: portable `NotificationTapRoutingTests` (window misses, `unchanged`,
  canonical alias, explicit `not_found`, error-then-recovery, supersede, wrong host,
  pre-model retention, replay dedupe, unpaired host, placeholder matrix).

## Dormant sessions are unroutable (2026-10-01)

A tap naming a dormant runtime (no phone entrypoint per the root runtime policy)
never pushes a detail, even when the key sits in an old snapshot or the server
still returns it from a direct `session.get`:

- `SessionListStore` never stores dormant records (`merge` covers live list,
  cache load, search hits, single patches, watched events; `session(for:)`
  rechecks through aliases), so `resolveTap(found:)` answers `.wait` for them.
- When the direct lookup returns a dormant summary, `SessionListView` consumes
  the ticket into the existing dismissible "no longer in the list" recovery
  (`sessions.notification_missing.title`) instead of merging or pushing.
  No new copy was added; transport-error retry semantics are unchanged.
- Regression: `SessionListStoreTests` dormant list/cache/search/event/patch/
  alias/waiting-count cases + `NewSessionOptionsTests` dormant-catalog and
  visibility-matrix cases (five actives, case-insensitivity, unknown/nil
  fallback stay visible).

## Split-container ownership & instant navigation (2026-11-29)

Root-cause audit of delayed and "only navigates after returning to session list"
notification taps identified three structural defects in the 2026-09-30 design:
1. Gating session-leg routing on `SessionListView.isActiveList`: on iPhone's
   collapsed `NavigationSplitView`, opening any conversation triggers
   `SessionListView.onDisappear`, setting `isActiveList = false`. Tapping a
   notification while inside another conversation (or behind a sheet) was
   ignored until the user manually tapped Back to return to the list; tapping a
   notification for the already-open session stayed unconsumed and yanked the
   user back in when they pressed Back.
2. Async cache hydration and list-first boot: `SessionSplitView` initialized
   `selection = nil` and deferred `loadCacheIfNeeded()` to `SessionListView`'s
   async `bootstrap()`, causing every cold-launch or cross-host tap to flash the
   session list first.
3. Uncached sessions blocked on `sessions.list`: `SessionListView` did not
   observe `connectedHostID` directly and refused to navigate until the full
   `sessions.list` RPC finished.

Correction: move the session leg from `SessionListView` into the always-mounted
`SessionSplitView`, bind `NavigationSplitView(columnVisibility:preferredCompactColumn:)`
and drive `preferredCompactColumn = .detail` alongside `selection` (on iPhone,
programmatic `selection` without `preferredCompactColumn` leaves the collapsed
split view stuck on `.sidebar`, reproduced on the paired iPhone immediately after the
first refactor). Keep `SessionSplitView.init()` 100% pure (peek read-only,
never call `consumePendingOpen` in `init()`, because SwiftUI re-runs `init()` on
parent body re-renders while discarding `@State(initialValue:)` on already-mounted
views — confirmed via on-device `notification-tap-trace.log` where Tap 2 and Tap 3
had their tickets eaten inside `split.init`). Make `PushRegistrar` `@Observable`
and register its delegate in `willFinishLaunchingWithOptions`, hydrate disk
snapshots synchronously on resolve, dismiss sheets on tap, open cached sessions
immediately, and open uncached sessions into an in-place conversation placeholder
backed by an immediate `session.get` on connect (with in-place `not_found`/dormant/retry
recovery and clean cancellation on Back / `.detail -> .sidebar` outside the
programmatic-navigation bounce guard). See `IOS_OPTIMIZATION_PROGRAM.md`
"Notification-tap navigation" and the shared Apple recipe in
`~/Codes/_standards/workspace-docs/swift-docs/client-backend-integration.md`
("APNs 客户端集成全套").

## Verification

- 2026-09-30: Portable suite green; localization check green; Release generic
  build green (no on-device tap proof in that session).
- 2026-11-29 (`ea00bfb`): Portable `swift test` green (including
  `NotificationTapRoutingTests` metadata/dedupe coverage); `check_localizations.py`
  green (887 usages); signed `Corral` iOS Release (`1.0.228 (249)`) installed to
  the paired iPhone and `CorralMac` Release (`1.0.5 (199)`) installed to
  `/Applications/Corral.app`; on-device `notification-tap-trace.log` diagnosed
  the `SessionSplitView.init()` ticket-consumption bug and owner verified
  notification-tap navigation working on the paired iPhone.

<!-- 该文档整理/压缩于 2026-10-20 -->
