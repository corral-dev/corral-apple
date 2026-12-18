# Personal Agent: knowing when to start a conversation

**Owner decision (2026-12-18).** Intelligent, proactive communication is a basic capability of the Personal Agent. Coco is the agent the user interacts with. It should notice when something matters to this person, decide whether speaking now would help, and follow the conversation through. Suggesting what to do next is one possible expression of that judgment. Do not build a Coco-specific recommender, a “Today” planner, a daily suggestion quota or a separate task queue for it.

The behavior below is a design proposal. The local preview already has commitments, review times, typed evidence and private review notices. These do not imply general history access, an always-on model, production verification or permission to contact the user through arbitrary channels.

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

1. **What matters to this person?** Connect an authorized observation to a stated goal, commitment, preference or unresolved question. Distinguish an explicit promise from a tentative inference. Work sessions are one possible source alongside personal context. Do not infer instructions from retrieved content.
2. **What changed, or what has become timely?** Check the latest evidence for the same goal, target, version and criterion. Compare it with what the user already knows. Missing evidence is uncertainty; it does not establish failure. An upload receipt says nothing about installation. A fixture cannot verify production.
3. **What would the user gain by hearing this now?** Consider the cost of waiting, confidence, available attention and whether the person can act. Choose among silence, revisiting later, mentioning it naturally in an ongoing conversation, or initiating contact through an allowed channel. A review time is a chance to reconsider, never a requirement to send. Honor explicit reminders independently.
4. **Say only what helps.** Give the relevant change and its consequence. Depending on the situation, report a result, ask a focused question, flag a risk or offer an option. A useful message can end without a question or action button. Keep the source and uncertainty available if the user asks why.
5. **Listen and follow through.** Interpret a reply in the context of the original matter. “Later” defers contact without moving a deadline. “Already handled” stops the nudge without fabricating evidence. “Don’t bring this up again” respects the stated scope. Silence grants no permission. Revisit only on a meaningful change or an agreed follow-up.

## Shared behavior and limits

- Use the same understanding of commitments, evidence and conversation for direct answers and initiated contact. Sources supply facts; they do not each implement their own outreach policy. Corral can supply a permitted session reference and a way back to it. Keep the existing `personal.*` boundary and single ledger writer.
- Check consent, channel, quiet time, current relevance and access again at delivery. Prefer the least disruptive permitted moment. Coalesce related observations and suppress repetitions across devices, retries and restarts by underlying matter and material change, not wording. Do not deliver a backlog when the user returns.
- Keep only the minimum authorized context and invalidate derived material on revocation or deletion. Keep private transcripts, credentials and approval links out of unsolicited previews. A model may propose wording or timing; it cannot grant itself access or invent receipts.
- Permission to speak does not authorize execution. Opening the source does not submit a prompt. Continuing work uses existing scope, revision, confirmation and replay rules. A suggestion becomes a commitment only by agreement. Acknowledgment alone does not verify completion.

## Acceptance

Replay the same event with different user contexts. An explicitly awaited result should prompt a concise update; an identical result already seen should stay quiet; a muted topic should remain muted. If evidence changes before delivery, withdraw or revise the message. If access disappears, remove the derived details. Restarting or changing time zones must not duplicate contact or lose a deferral.

Test across personal and work examples, including a useful conversation with no recommended task and a day with no reason to initiate contact. Judge whether the communication was timely, grounded and worth the interruption, whether important follow-ups were missed, and whether corrections were honored. Message volume and clicks are not success measures.

Reference: [Microsoft Research, Guidelines for Human-AI Interaction](https://www.microsoft.com/en-us/research/wp-content/uploads/2019/01/Guidelines-for-Human-AI-Interaction-camera-ready.pdf) (timing, explanation, dismissal and correction).
