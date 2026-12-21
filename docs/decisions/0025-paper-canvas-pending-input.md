<!-- doc-tier: agent | canonical-for: paper-canvas-pending-input | budget: 6500tok -->
# 0025 — Keep pending paper input by block ID

**Status** — Proposed for one Core implementation PR.

Keep one draft per block across view changes. Edit B, accept server A and run all timers. Only B may emit.

## What happens on main

[barkpark main at dc5a02a379](https://github.com/FRIKKern/barkpark/tree/dc5a02a379fd7d1866e40f0664a199c351186c8f). File names are relative to [the canvas](../../api/assets/paper-editor/src/canvas/). `hooks` means [the LiveView Studio bridge](../../api/priv/static/assets/bp-paper-editor-hooks.js) and `contract` means [EMBED-CONTRACT.md](../../api/assets/paper-editor/EMBED-CONTRACT.md).

### Where input waits

| Owner today | What it holds and how it commits | Main file and lines |
| --- | --- | --- |
| Code | One 300 ms timer for text and language. Blur changes visibility only. Keyboard exit, flush and timer read both at the current position. Same-type update across IDs protects timed text but repaints language. Destroy cancels. | `../contract.js:13`, `code-node.js:310–318,343–354,367–411,464–503` |
| Fields | String/slug/text debounce, others commit on change. Labels including picker labels debounce and commit on blur/Enter. Focus blocks label paint. Label-first flush can repaint a pending value. Same subtype allows reuse. Invalid settings stay in controls. | `field-view.js:375–400,443–530,574–618`, `field-picker-view.js:260–293`, `field-settings.js:123–150,162–219` |
| Action | Label and URL share a timer but have separate dirty flags. Priority commits immediately. Clean label blur clears the timer without committing a dirty URL. Flush then skips it. | `action-node.js:275–291,316–371,397–436` |
| Equation, footnote, TOC, video | One timer per view. Enter, focus exit, checkbox change and flush read all controls even when clean. Outline parsing can treat literal pipes as anchors. | `island-node.js:47–75,341–352,367–414,425–460,476–479` |
| Other timed controls | Diagram source/caption, image URL/alt, figure caption, section title, stage and technical fields. Task list snapshots query and title before flushing separate timers. | `diagram-node.js:406–471`, `image-node.js:336–389`, `figure-node.js:307–345`, `section-node.js:478–512`, `stage-node.js:260–300`, `technical-node.js:364–412`, `task-list-node.js:334–417` |
| Fleet and painted text | The grid holds a timed cell edit. JSON/query text has a second timer. Embed flushes both and painted text, which tracks dirty targets during composition. | `fleet-editor.js:74–155,341–387`, `embed-node.js:131–143,208–212`, `painted-text-inline.js:52–54,110–120,177–196` |
| Untimed controls | Expandable summaries and step/tab titles wait for blur or commit. Callout title, card title/action and note label/lead track dirty or composing state. Notes mark pending DOM. Terminal title/footer write immediately. | `expandable-node.js:151–198`, `rows-node.js:173–227,258–264`, `callout-node.js:339–387`, `card-node.js:503–633`, `note-node.js:37–93,233–357`, `terminal-node.js:214–217,274–277` |
| Rich text and source | DOM can lead ProseMirror (PM) by 20 ms on blur. IME has a mapped range and 50 ms settle timer. Source entry flushes rich input. Exit/flush compares textarea with original Markdown and realigns to entry and last commit blocks. | `canvas-methods-host-api.js:115–128`, `canvas-mount.js:63–80`, `canvas-ops.js:43–45,219–260`, `source-mode.js:49–68,97–107,173–212,232–272` |
| Canvas and transport | PM updates pin a baseline and restart a second 300 ms timer. Projection stamps IDs and holds uploads. One in-flight batch pins sequence, request ID, base and after-state. Later edits wait. Failed ack retains the batch. | `canvas-editor-schema.js:687–690`, `canvas-ops.js:92–123,144–216,298–345,379–472`, `canvas-methods-paste-media.js:117–133` |

Dialog input joins autosave only on Save (`inline-object-dialog.js:245–250,283–300`).

### How the boundaries disagree

- **Probe and flush.** `hasPendingChanges()` forces PM observation. It checks source, note, canvas timers, IME and saves but misses most private drafts, as do recovery and rebase (`canvas-methods-host-api.js:345–405`, `canvas-ops.js:361–376`). Host flush and `pagehide` broadcast `bp-flush-node`, drain DOM typing and try to emit (`canvas-mount.js:77–80`, `canvas-ops.js:64–90`, contract 302, 375–393).
- **Replacement.** Idle apply flushes nodes first. Ordinary apply reads PM, then matches echoes, applies, queues or merges. Blur, IME end, no-op, ack and source exit retry. Guards miss blurred timers. Reorder can rebuild PM (`canvas-server.js:42–64,68–180,290–362,376–442,589–635`). Disconnect tears down after a microtask (`canvas-lifecycle.js:181–198,242–248,279–306`).
- **LiveView Studio.** Input pins source and revision. Exit checks versions and probes, sends `bp-flush-pending` and awaits replies. Runs retain ops, promises and retry IDs. The coordinator serializes writes, quarantines echoes and selects a conflict source. Recovery reads canvas snapshots (hooks 1005–1022,1305–1382,1465–1500,1572–1643,2265–2298,2813–2834,3214–3216,3830–3837,4199–4236,4311–4327,4610–4624). Fallback forms, native fields and inner forms debounce separately (2930–2948,4757–4779,5372–5392).
- **Conflict.** Keep mine rekeys the queue head at `currentRev`. Use latest removes chosen-source mutations but calls `echo.apply("external-resync")` before checking source. Every canvas resets debounce, baseline, batch, receipts and queued authority. Private timers survive (hooks 2381,2490–2544,2583–2603,4352–4379, `index.js:233–235`, `canvas-methods-host-api.js:408–426`). Terminal reload, halt and retained overlap share this resolver. Discard clears the run FIFO (hooks 3451–3463,4061–4089,4112–4122).
- **HTTP.** Up to three identical resends on 412, readback before ack, release on refusal (contract 590–614,630–657). Only disjoint paragraphs tested (`../__canvas_http_host.test.mjs:111–145`).
- **Read-only.** `editable="false"` calls `setEditable` without draining. Host flush returns false and scheduling stops, yet an armed debounce or ack can still emit (`canvas-lifecycle.js:174–178`, `canvas-ops.js:64–65,92–122,138–140,427–431`, contract 163).

### Failure history

[#37280](https://github.com/FRIKKern/barkpark/pull/37280) tackled removal before commit. Probing by flushing parsed untouched TOCs and saved stale labels. Guarding field paint replayed Local over accepted Remote. Blanket cancellation lost another canvas’s draft. Narrow cancellation let a timer write to `new-field`. [#37286](https://github.com/FRIKKern/barkpark/pull/37286) split off replacement protection.

[#37287](https://github.com/FRIKKern/barkpark/pull/37287) narrowed cancellation to reviewed code IDs after reuse handling lost first-ID typing (`canvas-document.js:111–141`, `canvas-server.js:230–274`). Three defects remain on main.

1. `[B,A] → [new,B,A′]` reuses B for new. Paint preserves timed text but replaces language. A language-only edit sends stale B text to new. Even targeting B needs fresh text because the codec includes `value` (`run-ops.js:526–558`, `run-scalar-codecs.js:309–330`).
2. `[A,C,B] → [A′,B′]` destroys B’s view and timer although B survives.
3. At 301 ms another run’s resync replaces PM and cancels B’s canvas timer before dispatch.

## Decision

### Scope and reset

One `pending-input.js` map per canvas session, keyed by **block ID**. Core creates an opaque seed generation even without host identity. Bind each generation to one host destination. Only the host knows that key (contract 584–598,834–839).

| Host | Destination for saves and recovery |
| --- | --- |
| LiveView Studio and Reader edit | Root `data-paper-doc-key` plus container and field, with source per run (hooks 1021,3202–3214,3735–3745). |
| HTTP | Scope, dataset, type, ID and optional field from the ops route. |
| Barkdown | Connection identity, mounted source and path (`paper.js` at `91fbcd64`, 40–41,56,363–371). |
| Barkever | Replica and `note.id`, body (`BodyCanvas.tsx` at `3b86195a`, 40,77–86). |
| React Studio | Existing `keptKey` with scope, editor, type, ID and field (see below, 254–257). |
| Anonymous embed | Fresh generation per seed, no transfer. Web uses only the single-block editor. |

`blocks =` stashes before mount. After mount it **resets**, even for equal IDs (contract 174, `canvas-lifecycle.js:324–355`). Drain or capture recovery under the old destination **before** switching listeners or assigning. Fence old callbacks, detach old entries, drop active transport and seed an empty map and fresh baseline outside history. If undrained, park old entries on the element, list their seed handles via `pendingInputScope()` and expose only by explicit `recoverySnapshot({ seed })`. Never paint or flush them into the new destination. Require recovery handoff before teardown. Keep sequences unique across resets. Use `applyServerBlocks` for same-session updates. Transfer entries on repartition only by verified destination and ID, never run order.

### One owner

Entries hold kind, authored base/revision, raw and normalized dirty paths, generation and held remote values. Track immutable PM nodes, structural intent, child path and wire parent. Bind unkeyed members to parent version. Never replay by index after reorder.

- **Capture.** Views read and synchronously write changed paths by ID and binding generation. Check raw equality before lossy parsing. Record author transactions only. One trailing 300 ms scheduler survives early projection for history or caret.
- **Identity.** Normalize copies. Assign unique provisional IDs at insertion in transaction-mapped state. Transfer entry, order and generation only on matching first stamp. Hold ambiguous mappings. Never key by null.
- **Projection.** Overlay dirty paths together. Share converters and `runToOps` across flush, recovery, paint, rebase and replacement. Bypass unchanged-node cache for dirty IDs. Freeze requests.
- **Merge.** Compare base/local/remote per path. Combine edited language with fresh body. On divergence, deletion or type change emit on authored base with `conflictBlocks` for conflict-aware hosts. HTTP retains its retry policy. Detect missing targets (`run-diff-utils.js:7–23` skips them). Never auto-insert.

### Invariants

**Pending** means committed, serializable net input. **Held** covers invalid input, IME candidates, unresolved IDs and uploads. **Sent** generations await settlement. Released refusals are **retained**. Compare new edits against sent after-state or authored base.

| Rule | Observable assertion |
| --- | --- |
| I1 · Delivery | Flush gives ≥1 `bp-canvas-ops` op per pending ID covering its latest edits. While read-only or behind a batch, keep the obligation and dispatch automatically when both gates open. Only coalescing, true revert or explicit discard supersedes it. Delivery ends at host handoff. |
| I2 · Identity | Within the same seed, `op.id` or `op.block.id` targets only the authored ID, verified first stamp or enclosing block with correct child path. Never target an anchor. |
| I3 · Scope | Discard only on explicit author choice for exactly the reviewed IDs, source and session through the choice generation. Ack, revert and recovery transfer require matching receipt, equality or confirmed capture. |
| I4 · Pure probe | `hasPendingChanges()` reports pending, held, unread and sent work. Repetition leaves DOM, PM, history, focus, observers, timers, queues and events unchanged. Queued remote alone is clean. |
| I5 · Accepted value | No older callback, retry, ack or echo can overwrite or repaint the chosen server value. Conversely a superseded remote cannot replace chosen Local. New author edits remain valid. |
| I6 · Fidelity | Clean, focus-only and reverted paths emit nothing. Folding ops on their base reconstructs edits, preserving untouched data. Repeat flush adds nothing. |
| I7 · Settlement | One batch at most awaits ack per canvas. Only its receipt settles covered generations. Newer edits and held input stay recoverable and block unsafe exit or replacement. |

### Transitions and ordering

**Capture** reads outstanding input without sending. **Flush** adds projection, diff, coverage checks and dispatch.

| Event | Transition, in order |
| --- | --- |
| Input, change, undo or redo | Capture by bound ID. Increment generation, coalesce paths and schedule. A revert removes only that path. Send matching `bp-noop` only when clean. Keep paint and acceptance outside undo. |
| DOM input, blur, Enter or node flush | Mark unread on input. Capture even same-task PM mutations on blur outside composition. Project before queued release. `bp-flush-node` projects only, never parses clean controls. |
| Probe | Read entries and flags. Compare rich DOM to last paint without draining observers. Exclude atom controls and decorations. |
| Composition or source | Hold candidates, flush separable edits, capture once settled. Flush before source entry. Hold raw Markdown per run until commit, blocking replacement. Realign IDs. Respect `flushKeepsSource`, locks and sentinels. |
| Same-ID `update()` | Revalidate kind, overlay dirty paths on fresh attributes, preserve caret. |
| First ID / different ID / destroy | Transfer on proven stamp only. Otherwise detach, invalidate callbacks and paint from the new ID’s entry. Destroy only detaches. Never send or discard. |
| Timer, host flush or `pagehide` | Capture and diff on pinned base. Freeze generations and sequence before synchronous dispatch. Return true only for emission. Without ack mode, dispatch settles emitted generations. Pagehide cannot wait. Navigation awaits replies and probes again. |
| `editable` → false → true | For planned locks, flush and await first. On revocation close dispatch immediately, capture, cancel timers, preserve pending and accept existing receipts only. Flush returns false, probe stays true for pending. On re-enable revalidate session and flush automatically (I1). |
| `blocks =` | Reset generation as above. Reject old callbacks including late acks. |
| Ordinary apply or queued release | Reject stale authority, recapture, reconcile. Flush threatened edits before replacement. Keep overlaps visible and hold remote. Merge safe siblings under `liveRemote`, else defer while busy. Recheck on release. |
| `applyServerBlocksIfIdle` | Capture without sending. If blocked return false without queue or revision change. Else install synchronously and return true. |
| All-run resync | Validate destination and revision, route by source first. Ordinary apply elsewhere, preserving authored revision until safe rebase or save. |
| Use latest, retained overlap or terminal reload | Freeze, capture, validate choice, invalidate selected generations, discard those only, install and repaint even equal PM attrs. Advance base, reproject and flush survivors. Delay reload for unresolved siblings. |
| Keep mine | Validate reviewed head and revision. Retire held Remote for chosen paths from paint but keep it for rebase. Promote retained Local to pending or rekey the refused head in place, never both. Retry reviewed intent once at `currentRev` with fresh request ID. Preserve newer edits behind it. Matching success settles only that generation. Renew review on another conflict. |
| Echo, ack, retry or halt | Match request and sequence. Exact stale echo closes receipt only. Advance host base before ack. Failed ack keeps request. `discardInflightOps` releases transport only. Retain for retry or next edit. Halt grants no discard. |
| Unmount | Drain before detaching listeners or transfer snapshot to recovery. Otherwise block voluntary exit. Reparenting preserves session. Abrupt kill has no delivery guarantee. |

### What a choice authorizes

Record destination, source, revision and reviewed IDs from refused ops or read-only `pendingInputScope()` before emission. Show the scope including edits to listed IDs through click. At click capture and take `pendingInputScope()`’s seed-bound token for those IDs and generations. Never add later siblings. Recheck after awaits. Unknown outcomes, changed authority, ambiguous dependencies or newer selected edits require renewed review.

Add `resolveConflictWithServerBlocksV2(blocks, { discardIds, token })` for the chosen canvas only. Return false without mutation for empty/missing IDs, missing or stale tokens or failed preparation. Roll back failed installs. Return true on success. Fence callbacks by seed, binding and generation. Retire only unsent or definitively refused requests. Rebuild mixed survivors under a new request ID. Never mutate outstanding requests or clear the FIFO. Guard exit until survivors settle.

Retained refusals alone probe false (`__reject_ack_mounted.test.mjs:68–108`) but guard replacement and remain recoverable. Host owns warning and retry. Projection failure preserves raw input and reports error.

## Regression matrix

Mount PM with real hooks, fake transport and clock. Prove reuse or detach. Check probes, controls, PM, recovery, folded ops and exit. Run timer-first and flush-first, drain callbacks, flush twice.

**RED** on pinned main includes D1–D3 from #37287. Node 22.23.5 replay failed 12/13 [#37286 cases](https://github.com/FRIKKern/barkpark/blob/50d68efdfeccb4a317f97001bc8d0519bc7dbd5f/api/assets/paper-editor/src/canvas/__node_input_replacement_mounted.test.mjs) and 3/5 #37287 Core/hook cases, some at probe. Mounted probes confirmed D1 body and read-only timer writes. **Guard** includes earlier branch regressions and new coverage.

| Main | Sequence | Node | Canvases | Expected result and rule |
| --- | --- | --- | ---: | --- |
| RED D1 | Edit B.lang only, accept A, `[B,A] → [new,B,A′]` | Code | 1 | B gets language and current B body. Zero writes to new. I1–2,6 |
| RED D1 body (#37287 R1) | Edit B body only, same reuse | Code | 1 | B gets draft and fresh language, new untouched. Main writes new. `cb635954` lost B. I1–2,6 |
| RED D2 | Type B, accept A, `[A,C,B] → [A′,B′]`, destroy old B | Code | 1 | B draft reappears and emits for B. Review divergent B′. I1–3 |
| RED D3 | Type B, tick 301 ms, A accepts, resync all | Code | 2 | B still emits once, even after projection. Repeat at 299, 300 and 600 ms. I1,3,7 |
| RED #37280 | Focus, queue removal, type, blur in same task, release, flush | Code | 1 | Pending before 300 ms. One patch to removed ID for review. I1–4 |
| RED #37280 | Type then immediate removal, live remote off/on | Code | 1 | Keep draft and correct target in both modes. I1–3 |
| RED #37280 | Focus, probe twice, blur, flush. Separately toggle numbering or edit then revert | TOC | 1 | Literal “Research &#124; Development” survives. Only numbering may change. I4,6 |
| RED #37280 | Focus clean label, remote rename, probe, flush, blur | Field | 1 | Remote label stays, zero ops. I4–6 |
| RED #37280 | Edit label and value, replace, flush | String field | 1 | One patch containing both edits. I1,6 |
| RED #37280 | Edit URL, focus and blur clean label | Action | 1 | Pending true, URL lands once. I1,6 |
| RED #37280 | Type Local, blur, probe, choose Remote, expire timers | String field | 1 | Pending before click, then Remote only. Local replay occurred on `31349b8f`. I4–5 |
| RED #37280 | Reject A at rev 8, type B before click, accept A, optionally reorder | Code + field + prose | 1, 2 | B remains pending, exit blocked, only siblings save. Other run retains rev 7 until safe retry at 8. I1,3,7 |
| RED #37280 | Probe buffered field, accept code, insert new-field before relabelled field | String field | 1 | Preserve field, no patch to new-field. Wrong-ID write was on `00714768`. I1–4 |
| RED #37287 | Type A then accept different or already-painted A, tick twice | Code | 1 | Repaint accepted text, no local echo. I5 |
| RED #37287 | Type A and B, choose only A | Code | 1 | Exactly B emits. Main emits A too. I1,3,5 |
| Guard #37287 | Repeat across runs before 300 ms | Code | 2 | B survives. Cancellation on `cb635954` lost it. I3 |
| Guard #37287 | Insert, type at 80 ms, stamp first ID | Code | 1 | One ID with the latest text after settlement. Failed on `b250dd2e`. I1–2 |
| Guard | Revert before queued removal. Repeat resync with no choice | Code, field | 1, 2 | Revert releases queue with zero ops. No choice preserves dirty IDs. I3,6 |
| Guard | Conflict before first batch, then later sibling edit and terminal reload | Code + field | 1, 2 | Separate choice for sibling, no premature reload. I3,7 |
| Guard | Type, probe twice, same-ID repaint, pagehide or host flush, repeat. Discard, then re-edit | Every control above | 1, 2 | Pure probe, one correct save per net edit, no stale callback. I1–7 |
| Guard | Same-task DOM blur, IME, invalid JSON, source exit or upload during apply | Prose, note, fleet, source, image | 1 | Hold unsafe input, save committed paths, recover raw draft. I4,6–7 |
| Guard | Type behind save, reject, retry, accept subset, late ack and stale echo | Mixed + nested | 1, 2 | No duplicate insert, stale write or cleared successor. I2–3,5–7 |
| Guard | Disjoint or overlapping 412, seed switch during retry/read | HTTP prose | 1 | Retry same ops ≤3 times at freshly read `_rev` only if `rebaseSafe` is true. Overlap raises conflict. Stale generations cannot resend, echo or ack. I2,5,7 |
| Guard | Dirty X, assign Y with same `synth-body-p-3`, late blur/timer/ack | Every host | 1 reused, 2 parallel | X saved or recoverable only under X. Y clean. Repeat across fields. I2–3,7 |
| Guard | Refuse Local, hold Remote, Keep mine, type again, late Remote, ack | Field + code | 1, 2 | Local retries once. New edit survives. No remote repaint. I5,7 |
| RED | Disable before prose timer, flush, wait, enable. Repeat behind save | Code + prose | 1 | No read-only dispatch. Pending true until automatic delivery and ack. I1,4,7 |
| Guard | Type, undo before timer, flush, redo, flush twice | Every control and PM | 1, 2 | Undo emits nothing. Redo saves once to original ID. I1–2,6 |
| Guard | Legacy whole-run choice vs V2 missing token, node flush twice | Code + field | 1 | Legacy resets run. V2 refuses. Compatibility flush projects once without sending. I3,6 |
| Guard #1822 | 412, deferred live update, type during final read, Load or Put back, discard later offer | Prose + code | 1 per tab | New words retained, earlier offer survives. I3,5,7 |

Cross [all 44 fixture types](https://github.com/FRIKKern/barkpark/blob/00714768f42f1b7b79af4dd5f018360cf2a814a4/api/assets/paper-editor/src/canvas/__node_input_replacement_mounted.test.mjs#L220-L289) and every editable control above with **both D1 variants, D2, insert-before and choose-only-A**, each with **1 and 2 canvases**. In two, put A’s choice in run one and use a clean stand-in for A in B’s run to reproduce reuse or destruction. Vary dirty paths singly and together against fresh companions. Assert B alone emits, never A or new. Force compatible reuse and separate destruction. Action and islands repaint across IDs (`action-node.js:425–429`, `island-node.js:451–455`), as do diagrams and rows (`diagram-node.js:480–484`, `rows-node.js:271–275`). Match field subtype, card level and callout shape. Include fleet refresh and nested children.

## One implementation PR

1. Port RED and guard cases. Test generation races and compare folded ops with recovery.
2. Add map and ID transfer in `canvas-document.js`, `canvas-editor-schema.js`, `canvas-lifecycle.js`. Migrate controls together. Remove private write timers and DOM ownership. Keep codecs, paste rules, locks, caret and native undo.
3. Share projection across `canvas-ops.js`, `canvas-server.js`, `source-mode.js`, media and `canvas-methods-host-api.js`. Expose V2 via `index.js`. Migrate all four LiveView paths. Test FIFO, retry, terminal, no-op and exit.
4. Add contract, types and profiles. HTTP recipe and `../__canvas_http_host.test.mjs` follow E07 (#37276). Check `conflictBlocks` before each POST. After 412 require a fresh read and `rebaseSafe` at that revision. Overlap pauses saving. Retry save uses current edits. Check seed and request after awaits. Require echo before ack. No UI or wire change.
5. Run mounted and host suites on Node 20/22, boundary, surface, census and bundle checks. Regenerate tracked outputs. Risks include first stamps, coupled patches, synchronous ack reentry and partial FIFO cleanup.

### Additive rollout

Bump the contract minor. Ship Core and LiveView together. Keep `resolveConflictWithServerBlocks(blocks)` as explicit acceptance of the entire current run, including local-only IDs (contract 375) for Barkdown and React Studio. Preserve Barkdown’s `bp-flush-node` recovery projection (contract 854). Barkever uses ordinary apply and flush only for this flow. Existing bundles and callers need no coordinated upgrade.

[React Studio #1822](https://github.com/FRIKKern/barkpark-studio/pull/1822) keeps [PortableDocEditor.tsx](https://github.com/FRIKKern/barkpark-studio/blob/e66fb0fa68018b3a6d2139dfa7f7b8c409937a98/app/src/components/PortableDocEditor.tsx#L299-L379) unchanged, including line 374. Preserve capture before replace/teardown, independent offers, wake deferral, idle-only live apply, exact `own-stale`, base before ack (519–535) and paper 412 pause. Later V2 adoption can update types, profile and adapter independently.

## Open questions for the lead

- Should Use latest include subsequent edits to the same listed ID through the click, as #37287 expects, or require renewed review when its text changes?
- When the server deleted an edited block, should review offer restoration as a new block or only copy and discard? Until decided, keep the draft and never recreate it automatically.
