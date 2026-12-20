<!-- doc-tier: agent | canonical-for: paper-canvas-pending-input | budget: 6500tok -->
# 0025 — Keep pending paper input by block ID

**Status** — Proposed for one Core implementation PR.

Store edits by block ID as soon as the author types. Views can come and go without taking drafts with them.

Edit B, accept the server's A and run every timer. Only B's edit may leave the canvas. A and any inserted block must keep their server values.

## What happens on main

[barkpark main at dc5a02a379](https://github.com/FRIKKern/barkpark/tree/dc5a02a379fd7d1866e40f0664a199c351186c8f). File names are relative to [the canvas](../../api/assets/paper-editor/src/canvas/). `hooks` means [the LiveView Studio bridge](../../api/priv/static/assets/bp-paper-editor-hooks.js) and `contract` means [EMBED-CONTRACT.md](../../api/assets/paper-editor/EMBED-CONTRACT.md).

### Where the words wait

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

- **Probe and flush.** `hasPendingChanges()` forces PM observation and checks source, note, timers, IME and outstanding saves. It misses most private drafts, as do recovery and rebase (`canvas-methods-host-api.js:345–405`, `canvas-ops.js:361–376`). `flushPendingChanges()` and `pagehide` broadcast `bp-flush-node`, drain DOM typing and try to emit (`canvas-mount.js:77–80`, `canvas-ops.js:64–90`, contract lines 302, 375–393).
- **Replacement.** Idle apply flushes nodes before probing. Ordinary apply reads PM typing, matches echoes and applies, queues or merges. Blur and IME end retry next task. No-op debounce, ack and source exit also retry. Guards and live merge miss blurred timers. Stable order still permits view reuse. Reorder may rebuild PM (`canvas-server.js:42–64,68–180,290–362,376–442,589–635`). Assigning `blocks` resets the run. Disconnect destroys PM and timers after a microtask for reparenting (`canvas-lifecycle.js:181–198,242–248,279–306,324–355`).
- **LiveView Studio.** Input pins a dirty source and revision. Exit checks source versions and probes. Drain sends `bp-flush-pending` and awaits replies. Runs retain ops, promises and retry IDs until settlement or teardown. The coordinator serializes mutations, quarantines echoes and selects a conflict source. Recovery reads the canvas snapshot (hooks lines 1005–1022, 1305–1382, 1465–1500, 1572–1643, 2265–2298, 2813–2834, 3214–3216, 3830–3837, 4199–4236, 4311–4327, 4610–4624). Fallback forms, native fields and inner forms debounce independently (2930–2948, 4757–4779, 5372–5392).
- **Use latest.** The click removes mutations for the chosen source, but calls `echo.apply("external-resync")` **before** comparing the source in the loop over runs. Each canvas then clears the debounce, baseline, in-flight batch, receipts and queued authority and installs the entire snapshot. Its private timers may still fire (hooks lines 2381, 2512–2544, 2583–2603, 4352–4379, `index.js:233–235`, `canvas-methods-host-api.js:408–426`). The same method handles terminal reload, a lifecycle halt and a retained overlap. The discarded-result callback also clears the entire run queue (hooks lines 3451–3463, 4061–4089, 4112–4122).
- **HTTP embed.** The recipe retries identical ops on 412 up to three times with the returned revision, releases other failures and reads back before ack (contract lines 590–614, 630–657). Its test covers disjoint paragraphs only (`../__canvas_http_host.test.mjs:111–145`).

### Why the fixes kept moving the loss

[#37280](https://github.com/FRIKKern/barkpark/pull/37280) addressed queued removal before code committed. Flushing on probe parsed untouched TOCs and saved stale focused labels. A field paint guard let Local overwrite accepted Remote. Blanket cancellation lost another canvas’s draft. Narrow cancellation left a timer targeting a reused `new-field` control. The [R5 split into #37286](https://github.com/FRIKKern/barkpark/pull/37286) kept replacement protection and withdrew conflict changes.

[#37287](https://github.com/FRIKKern/barkpark/pull/37287) now cancels only reviewed code IDs. Its earlier reuse fix lost typing when PM assigned the first ID (`canvas-document.js:111–141`, `canvas-server.js:230–274`). Three defects remain on main.

1. In `[B,A] → [new,B,A′]`, editing B's language arms the shared timer. Paint keeps B's body but replaces the language. The timer writes B's stale text to `new`. Even targeting B requires fresh text because the codec always includes `value` (`run-ops.js:526–558`, `run-scalar-codecs.js:309–330`).
2. In `[A,C,B] → [A′,B′]`, B survives but its view is destroyed. Cancellation loses B without a reuse callback.
3. At 301 ms B's text has reached PM. Another run's resync cancels the canvas timer and replaces PM before dispatch.

## Decision

### One owner from input through settlement

Give each canvas session one `pending-input.js` map keyed by **block ID**, scoped to document and field/container. On repartition transfer entries once by verified document and ID before detach, or retain the old session for recovery. Never infer identity from a run ordinal.

Entries hold kind, authored base and revision, raw and normalized dirty paths, generation and held remote values. Record rich edits as immutable PM node references and insert, move or remove intent. Track child ID/path and enclosing wire ID. Pin unkeyed array members to the parent version. Never replay them by index after reorder. A run index orders entries and tracks the generations in flight.

- **Capture.** Views read the map and write changed paths synchronously using ID and binding generation. Compare raw text to the original display before lossy parsing. Record local PM transactions, never paint or ID stamps. One trailing 300 ms scheduler batches edits. Earlier projection for caret or history leaves ownership and deadline intact.
- **Identity.** Normalize copies first. Give each new block a unique provisional ID in transaction-mapped state at insertion. Atomically transfer its entry, order and generation on the matching wire ID stamp. Never key by null or transfer between real IDs. Hold ambiguous mappings.
- **Projection.** Overlay entries on the baseline, applying all changed paths together. Reuse converters and `runToOps`, excluding dirty IDs from the unchanged-node cache. Flush, recovery, rebase, paint and replacement share this projection. Frozen requests remain immutable.
- **Merge.** Compare base, local and remote per path. Combine B's language with the incoming B body before encoding. For divergent paths, deletion or type change, preserve local intent on its authored base. Emit with `conflictBlocks` for host review before posting. Detect missing targets explicitly (`run-diff-utils.js:7–23` skips them). Never reinsert automatically.

### Invariants

**Pending** means a net, committed, serializable edit due to the host. Invalid input, IME candidates, unresolved IDs and uploads are **held**. **Sent** covers emitted generations. Released refusals are **retained**. New edits compare against the sent after-state when present, otherwise the authored base.

| Rule | Observable assertion |
| --- | --- |
| I1 · Delivery | For every pending edit at flush, `bp-canvas-ops` contains ≥1 operation covering its ID and latest value. With a batch outstanding, record the obligation and dispatch on release without another keystroke. Coalescing, explicit discard or a proven net revert can supersede it. A host handoff does not guarantee network delivery. |
| I2 · Identity | Every operation targets its originating ID, the mapped first ID or the verified enclosing block and child path. Check `op.id` or inserted `op.block.id`. A move or insert anchor is never the edit target. |
| I3 · Scope | Only an explicit author choice can discard input, exactly for the reviewed IDs in that document and source through the choice generation. Every other entry survives. Ack, revert and transfer to recovery require evidence of settlement, equality or successful capture respectively. |
| I4 · Pure probe | Repeating `hasPendingChanges()` leaves DOM, PM, history, focus, observer records, timers, queues and event counts unchanged. It reports pending, held, unread and sent work. A queued remote alone is clean. |
| I5 · Accepted value | After acceptance, no older timer, blur, observer, queued diff, retry, acknowledgement or echo can write or repaint over the chosen value. Only a new author action may edit it. |
| I6 · Fidelity | Clean, focus-only and reverted paths generate no change. Folding emitted ops onto their declared base reconstructs the intended edits without changing untouched data. Repeated flush emits nothing new. |
| I7 · Settlement | At most one batch awaits acknowledgement per canvas. Only its matching receipt settles its covered generations. Newer edits and held input stay recoverable and block unsafe replacement or exit. |

### Transitions and ordering

**Capture** ingests unread DOM changes and snapshots entries without dispatch. **Flush** also projects, diffs, checks coverage and dispatches.

| Event | Transition, in order |
| --- | --- |
| Input, change, undo or redo | Capture by bound ID, increment generation, coalesce paths and arm the scheduler. A true revert removes only that path. Settle the matching dirty token via `bp-noop` only when no work remains. |
| Rich DOM input, blur, Enter or node flush | Mark unread on native input. At blur capture PM typing outside composition, including same-task DOM mutations without an input event. Project dirty paths together before any queued release. Keep `bp-flush-node` as a projection-only compatibility event. Never parse a clean control. |
| Probe | Read entries and unread flags. Before observer delivery, compare rich DOM with the last rendered projection without draining the observer. Exclude atom controls and decorations. |
| Composition or source | Hold the candidate, flush separable committed edits, then capture once after composition settles. Flush before source entry. Keep unparsed Markdown as a held run input in the session, block replacement and realign to IDs on commit. Respect `flushKeepsSource`, locked content and sentinel refusal. |
| `update()`, same ID | Overlay dirty paths on fresh clean attributes. Preserve caret. A kind mismatch requires revalidation before projection. |
| First ID / different ID / destroy | Transfer only on a proven stamp. Otherwise detach the old binding, invalidate its callbacks and paint the new ID from its own entry. Destroy detaches only. Neither lifecycle callback dispatches or drops edits. |
| Timer, host flush or `pagehide` | Capture, project and diff against the pinned base. Validate target coverage before consuming work. Freeze generations and sequence **before** synchronous dispatch. Return true only for a nonempty batch. Queue newer work behind the sent batch. Without acknowledgements, dispatch settles only the emitted generations. Pagehide does not wait. View/navigation waits for all replies and probes again. |
| Ordinary server apply, queued release or mounted `blocks` assignment | Reject stale authority, capture again, then reconcile. Flush threatened pending edits on their authored base before destructive replacement. Keep overlapping local entries visible and hold the remote. Merge safe siblings under `liveRemote`, otherwise defer while busy. Retry on release, rechecking current entries. Seed directly only at initialization. |
| `applyServerBlocksIfIdle` | Capture without sending. Return false without queuing or advancing revision if blocked. Otherwise install synchronously and return true. |
| All-run resync | Validate document and revision. Route by source **before** applying. Give other runs ordinary apply with no discard rights. Preserve each authored revision until a safe rebase or save. |
| Use latest, including retained overlap and terminal reload | Freeze dispatch, capture, validate the decision, invalidate selected generations, discard only those, install the selected server values and reproject survivors. Repaint even if PM attributes already match. Advance the confirmed base, resume and flush survivors. Hold reload while any sibling still needs a decision. |
| Echo, ack, retry or halt | Correlate by request and sequence. An exact stale echo can close a receipt only. Advance the host base before `acknowledgeOps` releases newer edits. Failed ack retains the same request. `discardInflightOps` releases transport only. Keep refused content for fresh diff on retry or edit. A halt grants no discard rights. |
| Actual unmount | Drain before removing listeners or hand off the exact snapshot to recovery. Block voluntary exit if neither succeeds. Reparenting keeps the session. An abrupt browser kill has no delivery guarantee. |

### What a choice authorizes

At review opening, record document, source, revision and the affected IDs from the rejected ops or, before a batch exists, from a read-only `pendingInputScope()` snapshot of IDs and generations. Show which blocks will be replaced, including edits to those same IDs through the click. At click, capture a generation token for those IDs. Never expand the set to later siblings. Revalidate after every asynchronous read. An unknown write outcome, changed authority, ambiguous structural dependency or newer selected generation stops replacement for renewed review.

Pass `resolveConflictWithServerBlocks(blocks, { discardIds, token })` only to the chosen canvas. Missing or empty IDs and stale tokens authorize no discard. Ordinary resync uses `applyServerBlocks`. Return whether the scoped install succeeded. Prepare the entire projection before invalidating any state. If installation fails, restore the captured state and keep review open. Fence stale callbacks by session, binding and generation, including queued server releases. Retire only definitively refused or unsent requests. For a mixed refused batch, rebuild surviving intent from the map under a fresh request ID. Never edit an outstanding request or clear the entire FIFO. Keep the exit guard dirty until survivors settle.

Retained refusals alone leave the probe false (`__reject_ack_mounted.test.mjs:68–108`). They still appear in recovery and the replacement guard. The host owns the refusal warning and retry. A failed projection keeps raw input and reports a recovery error, never a false no-op.

## Regression matrix

Use mounted PM, real hooks, fake transport and a controlled clock. Prove reuse or detach. Check probes, ops, controls, PM, recovery, folded server state and exit guard. Test timer-first and flush-first, drain late callbacks and flush twice.

**RED** marks failures on the pinned main. D1–D3 come from #37287. Replaying [#37286's fixtures](https://github.com/FRIKKern/barkpark/blob/50d68efdfeccb4a317f97001bc8d0519bc7dbd5f/api/assets/paper-editor/src/canvas/__node_input_replacement_mounted.test.mjs) and #37287's Core and hook fixtures on main with Node 22.23.5 gave 12/13 and 3/5 failures respectively. Some fail at the probe. Specific review regressions are attributed to their commits below. **Guard** covers controls and new cases.

| Main | Sequence | Node | Canvases | Expected result and rule |
| --- | --- | --- | ---: | --- |
| RED D1 | Edit B.lang only, accept A, `[B,A] → [new,B,A′]` | Code | 1 | B gets language and current B body. Zero writes to new. I1–2,6 |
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
| Guard | HTTP 412, disjoint vs overlapping peer edit, accept during read | Two paragraphs | 1 | Only disjoint retry allowed. Stale read cannot retry or ack a successor. I5,7 |
| Guard #1822 | 412, deferred live update, type during final read, Load or Put back, discard later offer | Prose + code | 1 per tab | New words retained, earlier offer survives. I3,5,7 |

Expand “every control” from [#37280's 44-type fixture](https://github.com/FRIKKern/barkpark/blob/00714768f42f1b7b79af4dd5f018360cf2a814a4/api/assets/paper-editor/src/canvas/__node_input_replacement_mounted.test.mjs#L220-L289). Exercise each editable path and paired controls, including changed remote companion fields. Run the same IDs in two documents to catch scope leakage.

## One implementation PR

1. Port the red fixtures and controls first. Add pure transition tests, including generation races, and compare folded ops with recovery. Keep the mounted reuse and destruction witnesses.
2. Add the map and identity transfer in `canvas-document.js`, `canvas-editor-schema.js` and `canvas-lifecycle.js`. Migrate the listed controls together. Remove private write timers and DOM scans as ownership mechanisms. Keep existing codecs, paste rules, locks, caret mapping and native undo. Test history across projection and reparenting.
3. Route `canvas-ops.js`, `canvas-server.js`, `source-mode.js`, media completion and `canvas-methods-host-api.js` through the shared projection. Forward scope in `index.js`. Update the Studio coordinator and all four resolution paths together. Test real FIFO, retry, terminal, no-op and exit behavior.
4. Version the changed contract, types and host profiles together. Update the HTTP recipe and `../__canvas_http_host.test.mjs`. On 412 read fresh blocks, retry only a proven disjoint batch with the matching revision, otherwise retain for review. Check the generation after each await. Never retry a superseded request. Preserve the wire format and single-flight protocol.
5. Run mounted editor and host suites on Node 20/22, boundary and surface checks, test census and bundle freshness. Regenerate tracked outputs in that PR. Highest risks are ID stamping, coupled patch fields, synchronous ack reentry and partial queue cleanup. Reject the change if any matrix row loses input or writes outside its target.

### React Studio compatibility

[Studio #1822](https://github.com/FRIKKern/barkpark-studio/pull/1822) keeps its recovery state machine. In [PortableDocEditor.tsx at e66fb0fa](https://github.com/FRIKKern/barkpark-studio/blob/e66fb0fa68018b3a6d2139dfa7f7b8c409937a98/app/src/components/PortableDocEditor.tsx#L299-L379), preserve capture before replacement and teardown, independent offer keys, wake deferral, idle-only live apply, exact `own-stale` handling and `base.current` before ack (lines 519–535). Paper 412 still pauses automatic writes.

Line 374 assumes whole-run discard. Before adopting the new contract, update that host's Canvas type, profile and `replaceCanvas` adapter. For explicit Load or Discard, enumerate the reviewed local IDs, including local-only inserts, retain newer words and check the scoped result before advancing revision or finishing an offer. For Restore or Undo, preserve typing during the read and defer unsafe installation. Never infer consent from a fresh read. Pin the old bundle until the adapter is ready. No storage, fingerprint, transport or recovery policy change is required.

## Open questions for the lead

- Should Use latest include subsequent edits to the same listed ID through the click, as #37287 expects, or require renewed review when its text changes?
- Can all hosts that use the one-argument method, including Barkdown, upgrade together, or does the new scoped contract need a separate versioned entry point?
- When the server deleted an edited block, should review offer restoration as a new block or only copy and discard? Until decided, keep the draft and never recreate it automatically.
