# Personal Agent (Coco): architecture and proactive communication

**Owner decisions (2026-12-18 / 2026-12-20).**
- **Proactive communication (2026-12-18):** Intelligent, proactive communication is a basic capability of the Personal Agent. Coco is the agent the user interacts with. It should notice when something matters to this person, decide whether speaking now would help, and follow the conversation through. Suggesting what to do next is one possible expression of that judgment. Do not build a Coco-specific recommender, a “Today” planner, a daily suggestion quota or a separate task queue for it.
- **Default full autonomy (2026-12-20):** Coco runs with full local permissions by default — no approval walls or stripped no-shell/no-network execution hoops. This supersedes the legacy `CorralPersonalCore` / `corral-personal-host` / `personal.*` stdio plugin / local ledger architecture.
- **One surface conversation, multiple backend loops (2026-12-20):** Users interact with one continuous per-host conversation timeline across Mac and iPhone, while the host daemon manages ephemeral, rotating foreground loops (context budget, runtime failure, model switch) and concurrent background sub-loops reporting back into the same thread.
- **Capability-first delivery priority (2026-12-20):** Prioritize functional completeness (canonical timeline + multi-loop orchestration, shared Mac/iPhone/MAS chat UX, shared memory & rollover handoff, daemon-backed proactive outreach + push) rather than blocking delivery on defensive permission layers.

## Ordinary Corral delivery requirement

Coco must be visible and usable in the ordinary installed Corral client (Mac Direct Download, Mac App Store, and iPhone), without a separate Preview app, launch arguments, environment variables or manual plug-in enablement. Preserve user data and the regular Corral coding workspace outside Coco.

## One continuous conversation

Opening Coco restores one canonical conversation for the connected host. Only the conversation, text/multimodal entry and send/interrupt/steering belong in the window, with a discreet way back to Corral and an unobtrusive memory inspection entry. Keep the coding sidebar, project toolbar, model and runtime selection, new chat, raw tool traces, task counts, reminder cards, settings and other management surfaces out of Coco, including while reconnecting. Never replace the conversation on a transient failure. Keep host histories separate.

The user speaks to Coco directly. Surface useful results, questions and necessary decisions in the conversation, without making the user operate a dashboard or exposing implementation details. Hiding controls does not delete stored history or background jobs.

## Architecture & verified gaps

Current codebase findings (`[FACT]` verified 2026-12-20):

- **Canonical timeline & multi-loop decoupling:** `[FACT]` `apple/macOS/Personal/CocoAgentSessionStore.swift:44,82-162` binds one raw runtime session key in per-Mac `UserDefaults`, never discovers existing `scope: "coco"` sessions via `sessions.list`, and resets chat history on loop rotation/runtime switch (`startNewSession`, `:164`). Target: daemon-owned canonical `coco-timeline.sqlite3` + loop epoch registry + async background worker dispatcher reusing `corral-remote` `AcpChatManager`, `SubscriptionHub`, `command_receipts`, and `corral-planner` git worktrees.
- **Legacy retirement & Mac App Store / iPhone unblocking:** `[FACT]` `apple/macOS/Personal/PersonalWorkspace.swift:25-31,100-106` renders `CocoChatView` in ordinary builds while `apple/macOS/MacRootView.swift:104-117` still polls legacy `PersonalWorkspaceStore` every 10s, and `CORRAL_DIRECT_DOWNLOAD && !isSandboxed` hides Coco in `CorralMacStore` solely because of embedded `CorralPersonalHost` (`apple/project.yml:349-368`). Live Coco uses zero subprocesses or outside-sandbox paths; retiring `CorralPersonalCore` (~63 files / ~9.7k lines) while porting its UTC instant scheduling, bounded catch-up window (`PersonalScheduleEngine.swift`), and OS alert reconciliation (`CocoSystemAlerts`) semantics to `corral-daemon` unblocks `CorralMacStore` with zero sandbox/entitlement blockers.
- **Shared Mac + iPhone chat UX:** `[FACT]` Forked `apple/macOS/Personal/CocoChatView.swift` currently swallows image/file paste and attachments (`:344-345,532-533,626-628`), voice input (`apple/macOS/CorralMacApp.swift:339,355` and `apple/macOS/MacRootView.swift:382,611`), working/activity indicator (`:308-311`), follow-up queue/steering (`:341-349`), inline questions (`showQuestionPending()` calls `showSendError()`, `:630-633`), and offline frame-0 tail cache (`CocoAgentSessionStore.swift:83`), with zero `apple/iOS/` entry. Target: move Coco to `apple/Shared/` reusing `ChatView` (`showAgentActivity: false`) and `ComposerBar` (`modelParts: nil`) across Mac and iPhone, plus Coco notification tap routing and unpaired-host guidance.
- **Shared memory & scope registry:** `[FACT]` `cli/corral-rs/crates/corral-core/src/coco_memory.rs` owns `~/.local/state/corral/coco/memory.sqlite3` + atomic `AGENTS.md`, currently lacking pinned-core caps (`:20,537-546` renders all pinned records uncapped and fills remaining slots up to 25 with recent unpinned notes), optimistic revision CAS (`upsert_at`, `:188-274`), hybrid FTS5+vector recall (reusable from `corral-core::recall`), turn-boundary hot-delta injection, loop-rollover handoffs (explicit `completed_effects` to prevent duplicate side effects), and Apple UI callers for `coco.memory.*` RPCs (`cli/corral-rs/crates/corral-remote/src/rpc/coco_memory.rs:1-20`). `[FACT]` `is_coco_workspace_cwd` is currently only checked in `cli/corral-rs/crates/corral-remote/src/rpc/session_list.rs:202,305` (absent from `corral-tui`, `corral-daemon/{push,titlegen,reclaim}`, `search_index`, `recall`, `corral-cli`, `smartlist`, and `projects.list`); under full autonomy, durable daemon session-scope registration is required rather than CWD-only checks—critically preventing Coco proactive turns from self-triggering coding `PushEngine` completion loops.
- **Daemon-hosted proactive engine & cross-device push:** Run event observation (`corral-daemon` `FSEventStream` tick loop), 3-tier cost triage (Tier 0 deterministic gate → Tier 1 `budget-chat`/Flash triage via `titlegen.rs` gateway path → Tier 2 full Coco turn with replan-before-send verification), and cross-device push (`PushEngine::emit_custom_event` with `KIND_COCO_PROACTIVE` over existing HTTP/Relay APNs + live `sessions` channel) inside `corral-daemon`, replacing the Mac-only `SMAppService` helper approach.

## The same judgment across situations

| What the agent knows | What would help the user? |
| --- | --- |
| The user asked to hear when a result was available. A matching receipt arrives after the original session stopped. | Close the loop: “The upload finished. You don’t need to retry.” No new task. |
| A decision depends on two quotes. One expires soon and the prices cover different periods. | Surface the consequence while there is time to act: “The lower price covers six months. Would you like a comparison over a year?” Do not purchase. |
| An agreed investigation is blocked by expired access. | Explain what remains unknown and ask only for the missing decision, when the user can act. Never replay an approval link. |
| The user mentioned having a short gap later. A previously blocked task now fits that gap. | If still relevant, offer a concrete next step and why it fits. An unanswered offer creates no obligation. |
| A transient error recovered, a peer is already handling it, or the user already knows. | Stay silent unless the user explicitly requested a result. |

Answering “What should I do now?” is ordinary conversation. The proactive capability is visible when the agent recognizes a useful moment without that prompt. A free slot, an unread item or a dirty checkout alone is insufficient reason to speak.

## How to decide

1. **What matters to this person?** Connect an observation to a stated goal, commitment, preference or unresolved question. Distinguish an explicit promise from a tentative inference. Work sessions are one possible source alongside personal context.
2. **What changed, or what has become timely?** Check the latest evidence for the same goal, target, version and criterion. Compare it with what the user already knows. Missing evidence is uncertainty; it does not establish failure.
3. **What would the user gain by hearing this now?** Consider the cost of waiting, confidence, available attention and whether the person can act. Choose among silence, revisiting later, mentioning it naturally in an ongoing conversation, or initiating contact through an allowed channel. A review time is a chance to reconsider, never a requirement to send. Honor explicit reminders independently.
4. **Say only what helps.** Give the relevant change and its consequence. Depending on the situation, report a result, ask a focused question, flag a risk or offer an option. A useful message can end without a question or action button. Keep the source and uncertainty available if the user asks why.
5. **Listen and follow through.** Interpret a reply in the context of the original matter. “Later” defers contact without moving a deadline. “Already handled” stops the nudge without fabricating evidence. “Don’t bring this up again” respects the stated scope. Silence grants no permission. Revisit only on a meaningful change or an agreed follow-up.

## Shared behavior and limits

- Use the same understanding of commitments, evidence and conversation for direct answers and initiated contact. Sources supply facts; they do not each implement their own outreach policy. Corral can supply a session reference and a way back to it. Keep the daemon-owned Coco timeline, memory, and proactive state under Corral's single-writer boundary (`cli/docs/LOCAL_STATE_OWNERSHIP.md`).
- Check channel, quiet time, current relevance and active Coco viewers again at delivery. Prefer the least disruptive permitted moment. Coalesce related observations and suppress repetitions across devices, retries and restarts by underlying matter and material change, not wording. Do not deliver a backlog when the user returns.
- Opening a source session link does not submit a prompt. A suggestion becomes a commitment only by agreement. Acknowledgment alone does not verify completion.

## Acceptance

Open Coco in the installed Mac (Direct Download and Mac App Store) and iPhone apps from a populated coding workspace. Check both empty and populated conversations: no coding or management controls should remain, even when the window is narrow. Return to the workspace, reopen Coco and reconnect to the same host (including from a second device): the same canonical conversation resumes without exposing another host’s transcript or starting a new thread.

Replay the same event with different user contexts. An explicitly awaited result should prompt a concise update; an identical result already seen should stay quiet; a muted topic should remain muted. If evidence changes before delivery, withdraw or revise the message. Restarting or changing time zones must not duplicate contact or lose a deferral.

Test across personal and work examples, including a useful conversation with no recommended task and a day with no reason to initiate contact. Judge whether the communication was timely, grounded and worth the interruption, whether important follow-ups were missed, and whether corrections were honored. Message volume and clicks are not success measures.

Reference: [Microsoft Research, Guidelines for Human-AI Interaction](https://www.microsoft.com/en-us/research/wp-content/uploads/2019/01/Guidelines-for-Human-AI-Interaction-camera-ready.pdf) (timing, explanation, dismissal and correction).
