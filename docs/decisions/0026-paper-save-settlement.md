<!-- doc-tier: agent | canonical-for: paper-save-settlement | budget: 5000tok -->
# 0026 — Settle uncertain paper saves by request

**Status** — E07. Ship Core before the host.

```text
Under one document lock
Write first  → committed r2 → settle reports r2 even after discard
Settle first → retired      → late write cannot touch r1
```

**Check save sends no edits.** Offer the server version only after
Core confirms the write or permanently rules it out.

## Why a read cannot decide

At r1 (“Meet”), send “Meet today”, lose the reply and undo.
The [HTTP recipe](../../api/assets/paper-editor/EMBED-CONTRACT.md)
at [6ed95a51](https://github.com/FRIKKern/barkpark/tree/6ed95a519def6dedcbc2dd0c02dd2adcc9eeaef1)
can release the batch on Retry save. The undo looks empty at r1.

- A commit at r2 needs an undo based on r2.
- A late write can restore “today” after acceptance.
- If it never arrives, waiting for a new revision can block saving forever.

Peers can match the text. No-ops keep their revision. Discard can expose r1.
Keep [#37303’s draft reads](https://github.com/FRIKKern/barkpark/pull/37303)
and [settle each request separately](https://github.com/FRIKKern/barkpark/pull/37298#issuecomment-7886276559).

## What the host sends

For `D = <scope>/v1/data/doc/:dataset/:type/:id`, [both routes](../../api/lib/barkpark_web/controllers/document_ops_controller.ex)
use this protocol. Set `P = D/ops` or `P = D/fields/:field/ops`.
See [paper writes](#paper-writes-and-proof).

| POST | Body | Result |
| --- | --- | --- |
| `P/open` | `{}` just before the first save | 200 with `result.next`. Reads and mounts cost no row. |
| `P` | `{requestId, save: {ifRev, ops}}` | Decide this frozen batch once. |
| `P/settle` | `{requestId}` | Return the decision or retire the attempt now. |
| `P/close` | `{requestId}` with the last unused `next` | 204 even if stale or gone. Remove only a match. |

Core issues unique lowercase UUIDv4s per attempt. Open per canvas.
Never share IDs or reuse one for changed input.

Bind each ID to the **caller** from [CallerContext](../../api/lib/barkpark/content/caller_context.ex).

- A member or user-owned token uses `(member, user_id)` across logins.
- Without a user, bind to `(token, token_id)`. Service and
  [share-edit tokens](../../api/lib/barkpark/auth.ex) have no owner.
  One token is one caller however many people use it. A replacement
  token cannot settle its predecessor’s writes.

Require a caller (403 if absent). Recheck read/write access and any
live share grant on each call. Bind resolved workspace, project, dataset,
type, published ID (strip `drafts.`) and destination (document or exact
field). Flat and scoped aliases share the record.

Add `{requestId, outcome, next}` to `result` or, on refusal, to
`error.details`. Replays keep `next`.

- **`committed`** means full success. Return the original `rev` and
  `no_op` even after later edits. No-ops keep their revision.
- **`retired`** means it never committed and never can. No changes
  to content, revisions, history, events or local input.

## How Core decides

In Postgres, `document_save_requests` holds one row per open canvas,
independent of drafts and history. Keep the next ID and last decided ID
with its receipt. Enforce uniqueness across both. Only open creates rows.
Never reuse or accept client-issued IDs.

Take the [document lock](../../api/lib/barkpark/content/papers/block_ops.ex)
first in the outer transaction on both routes for all four calls.
The helper skips locking inside a transaction. Check the request before
choosing draft or published content or comparing revisions. Keep admission,
quota, schema, field and write checks. Settlement returns no content or proof.

Extra keys like `digest` or malformed IDs get 422 `malformed_op` without
spending an ID. **Only Core computes the digest** of `save` with a fixed version.
[`RequestDigest.bound_scope/2`](../../api/lib/barkpark/content/request_digest.ex) also serves Idempotency.
Ignore object key order. Op order and
`ifRev` count. Store it when the write decides. Retirement before
delivery has no digest and refuses every body.

| ID under the lock | Write | Settle |
| --- | --- | --- |
| Unused | No digest to match. Compute it and run the batch (200, 412 or 422). | Store retired, 200, even if never delivered. |
| Blocked by discard | Store retired, 409 `request_retired`. | Store retired, 200. |
| Decided | Stored digest differs → 409 `request_mismatch` without receipt. Else replay only (200 committed or 409 `request_retired`). | 200 with stored decision. |
| Superseded | 410 `request_gone` | 410 `request_gone` |
| Expired | 410 `request_gone` | 410 `request_gone` |
| Missing, including after cleanup | 410 `request_gone` | 410 `request_gone` |

Wrong scope gets 404 without a receipt. Never fall back to legacy ops.
Read published only if no draft exists. Commit receipt and content
in the **same transaction**. For stale `ifRev` or invalid ops, roll back
to a savepoint and store retired. Keep 412 for stale writes. Vetoes, read-only
fields, field conflicts and validation share 422 `invalid_op` with the receipt.
Reply after commit.

Failure to store the receipt rolls back the write. Run broadcasts and hooks once
per real change, never on rollback. A crash before commit leaves the ID
unused. A lost reply cannot undo a commit.

### Discard and retention

[Discard](../../api/lib/barkpark/content/lifecycle.ex) preserves decisions.
In the same transaction block all unused IDs across fields and callers.
Cover `discardDraft`, `deleteExactDraft` and `delete` of a draft ID. For
[batches](../../api/lib/barkpark/content/mutations.ex), take all document
locks first in stable order. Rollback blocks nothing. A new ID can write
at published r1. Publishing never erases a decision.

Only the decision reveals the new `next`. Deciding it replaces the
receipt. Old IDs stay unusable.

Unmount is clean only with no pending edits, writes or recovery.
Flush on `pagehide` for reload and tab close. Without an ID, edits stay unsaved. If clean,
send `P/close` (best effort with `keepalive` on exit) and forget the ID
even on restore. Under the lock remove the row only if `next` still matches.
Late writes after removal get 410.

Expire 24 hours after open or the last decision, whichever is later.
Replays never extend expiry. Use database time under the lock. An hourly
sweep rechecks under that lock even on abandoned documents. Missed closes cost slots until expiry.

### Capacity per document

Limit storage to 1,024 rows of 1 KiB (1 MiB before overhead). No content.
Allow 64 per member and 512 per ownerless token (128 people editing four
fields each). Cap ownerless tokens together at 768 to reserve 256 for members.

Reclaim expired rows under the lock. At a limit, among this caller’s
rows on this document **without a decision**, replace the oldest. Issue a fresh ID.
Write and settle on the old ID get 410. Even after 512 opens the next
holder can open. If no row qualifies, refuse only open (429 with
`Retry-After` based on earliest relevant expiry). Never evict a receipt.

Repeated opens can displace a first write in transit. One holder can
renew 512 of the shared 768 slots indefinitely. Revoke edit access
to stop renewal. Slots expire within 24 hours of revocation.

## How the editor recovers

Follow [0025](0025-paper-canvas-pending-input.md) and
[#37290](https://github.com/FRIKKern/barkpark/pull/37290). The canvas owns
one draft per block ID. Each sent block has a version (generation).
New typing, undo, composition and uploads wait behind one batch.

Enable `acknowledgedSaves`. Freeze before open. Bind the ID with
`identifyOpsRequest`. After each await, including parsing, recheck
connection, caller, destination, seed, sequence, ID and recovery step.
Ignore stale replies. Double clicks share one attempt.

### Check save and Retry read

On timeout, disconnect, 5xx or missing receipt show “Save unconfirmed.
Your edits are here.” Keep the batch in flight. **Check save** calls
only `P/settle`. Offer it again on transient failure with the same ID.
Accept the first matching decision once, in either order.

Before mounting and after a decision, use authenticated, uncached
`GET D?perspective=drafts` with bare ID. Take `_rev` and `blocks` or
the field array or its `.blocks` together. Never use raw, HTML or POST
content. Ignore superseded reads. Missing, hidden, invalid or unavailable
content pauses saving. **Retry read** repeats only that GET. Offer export.

**Committed.** Set the read’s revision and receipt’s `next` before
callbacks can emit. Pass the read’s blocks to `applyServerBlocks` with
`{mode: "own", requestId}`, then `acknowledgeOps(seq, true)` once.
Only sent generations settle. Honor later edits and discards. Check
queued edits against this read even without `conflictBlocks`.

**Retired after uncertainty.** `acknowledgeOps(seq, false)` keeps the
batch on its saved base. Offer **Retry save** for current edits.
Before `discardInflightOps(seq)`, require a fresh ID, read and rebase
check for the next batch. If release emits nothing, `resendPendingOps()`
recomputes current changes. On false with held input, wait for release.
Clear a refusal only on verified revert. Reconcile even after an empty undo.

### When to retry

| Response | Host action |
| --- | --- |
| 403 on open | No write sent. Keep edits queued. Show denial. Once access returns, offer Retry save to open, read and check edits. |
| 429 on open | Queue edits. Offer export and show the wait. Retry only on click after `Retry-After`. |
| 401, 403 or 404 on write or settle | Keep edits. Restore the same caller’s access for Check save. If impossible, export and reload to compare. No resend. |
| 410 on a direct write | Refused. Call `acknowledgeOps(seq, false)`. The author must click Retry save. Reopen and save under a fresh ID only if `rebaseSafe` passes on a fresh read. Else show conflict. |
| 410 on settle or after uncertainty | Possible commit. No retry, acceptance or acknowledgement. Keep the draft for comparison and export. After export, reload and reapply wanted edits. |
| 409 `request_mismatch` | Different input. Preserve for comparison and export. Never adopt that receipt or retry automatically. |
| Direct 412 `precondition_failed` or 409 `request_retired` with retirement | Retry as below. Peer discard can cause this 409. The old ID cannot write. |
| 422 invalid ops with retirement | Correct the draft, then click Retry save. |

A direct reply answers the sole write with that ID within 24 hours of
sending, before any uncertainty. A commit would still have its receipt,
so a direct 410 proves refusal. A bare 412 needs settlement. A retired
409 arriving during Check save follows **Retired after uncertainty**.

Follow [#37276](https://github.com/FRIKKern/barkpark/pull/37276).
Each write needs `ifRev` and a `rebaseSafe` check on any `conflictBlocks`.
After direct 412 or retired 409 read again. Only
`rebaseSafe(seq, blocks) === true` allows the same ops at that read’s
`_rev`. Never rely on `details.actual` alone. Rebind with
`identifyOpsRequest(seq, newId, oldId)`. Share three automatic retries
per batch. On overlap or exhaustion pause and show the unsaved draft.

### Use server version

Require a decision or proven refusal per send and a valid read. Mark
refused or unsent conflicting batches with `acknowledgeOps(seq, false)`.
A split or failed read never authorizes discard.

Show reviewed IDs including local split children. At click capture
input and a fresh `pendingInputScope()` token. Recheck destination,
source and revision on a fresh read. If changed, renew review.
Apply `resolveConflictWithServerBlocksV2(blocks, {discardIds, token})`
only to reviewed IDs through the click. Include a refused batch target
if pending. On held input, stale choice or false return keep edits and
renew review. After success flush unselected edits at the reviewed
revision with new IDs. Never fall back to replacing the whole run.

Keep uncertain batches through blur and navigation. Drain or transfer
the snapshot, identity and recovery step under the old destination.
Show Saved only after acknowledgement and a clean probe with no open work.

### Paper writes and proof

Both routes reject `paper` and `session` on all four calls.
[PaperOpsController](../../api/lib/barkpark_web/controllers/paper_ops_controller.ex)
keeps its UUID replay rules, integer revision and
[BPML write wall](../../api/lib/barkpark/portable_doc/bpml/write_wall.ex)
from [#37256](https://github.com/FRIKKern/barkpark/pull/37256).
Pair `ifRev` with `bpmlView` from the author’s read or verified receipt.
Replacing or removing stored blocks requires current proof. Missing or
stale proof gives 412 even at the same revision. Review fresh content
and proof together, including after a null saved view. Unshown content
stays protected (422 `bpml_unshown`). Settlement issues no proof.

## Invariants

| Rule | Observable result |
| --- | --- |
| S1 | At most one decision and one change per scoped ID. |
| S2 | Commit and receipt land together. No revision or event on no-op, retirement or replay. |
| S3 | Discard, close and removal never reopen IDs. Fresh IDs can use the same published revision. |
| S4 | Uncertainty blocks write, acknowledgement, release and acceptance. Failed recovery needs explicit retry. |
| S5 | Echo and revision precede acknowledgement. New edits survive. Stale callbacks cannot affect another seed. |
| S6 | Discard only reviewed edits. Check revision and overlap on every retry. |
| S7 | IDs cannot cross callers or destinations, grant access or replace proof. |

## Regression matrix

Keep legacy controls. Check content after late delivery.

**API** extends [both scoped routes](../../api/test/barkpark_web/controllers/document_field_ops_controller_test.exs)
with two connections paused at lock and commit. **Host** runs the
[mounted recipe](../../api/assets/paper-editor/src/__canvas_http_host.test.mjs)
with controlled delivery and timers, distinct draft and published rows,
no-ops and wrapped fields. Check storage, text, pending edits, request
order and acknowledgements.

| Test | Arrange | Expect |
| --- | --- | --- |
| Both · commit first | Lose 200 for “Meet today”, undo. | Settle committed r2. Echo, acknowledge, one undo saves “Meet” at r3. S1, S5 |
| Host · late reply | Insert, delete behind it. Race 200 and settle both ways. | One acknowledgement for the insert. One deletion. S1, S5 |
| Both · retire first | 504, undo, settle, deliver late. | Retired, no undo write, late 409. Published r1 only. S2–S4 |
| Host · never delivered | Drop POST, type more, lose settle reply. | Same retirement on repeat. Retry saves current text once. S1, S4 |
| Host · read failure | Fail settle, then GET (503, bad JSON, deletion). | Retry failed step only. Double click shares one GET. Can export. S4 |
| Host · split then accept | Split, accept before and after retirement. | First blocked. Review both IDs. Late delivery and timers restore nothing. Unselected sibling saves. S3–S6 |
| API · discard | Delay A at r1. B drafts r2. Discard, deliver A. Repeat after retirement and commit. | No restored draft. C at r1 succeeds. Try each deletion path, aliases and restart. Rollback keeps A eligible. S1–S3 |
| API · crash | Fail before and after commit. Race duplicate. | Rollback allows retirement. Commit survives with one event. No-op keeps r1. S1–S2 |
| Both · two tabs | Same member and field, both `http-1`. Settle A. | Distinct IDs. B can commit. A cannot change B’s decision. S1, S7 |
| API · login | Log in again. Vary member, project, dataset, document or field. | Same member settles. Wrong scope gets 404, no receipt or write. S7 |
| Both · tokens | Save with service and share-edit tokens. Swap token, revoke access. | Same token settles. Other authorized token gets 404. Lost grant denies. Open 403 waits for access and Retry save. S4, S7 |
| Both · capacity | Reload four fields 256 times. Fill one member’s 64 slots with decisions. | Reads cost nothing. 429 pauses only that member’s opens. Sweep reclaims abandoned rows. S3–S4 |
| Both · shared token | 65 holders of one service token save one field in turn and stay mounted. | Save 65 succeeds. Distinct IDs. A never sees B’s ID and settles only its own. S1, S7 |
| API · open loop | One share-edit holder opens 512 times. Another opens and writes. | Oldest ID gets 410. Write succeeds. Race a commit with replacement. Never lose a receipt. At 512 decisions only opens get 429. S1–S3, S7 |
| API · reserve | Two tokens hold 512 and 256 decisions. | New token gets 429. Four members still get 64 slots each. S7 |
| Both · unmount | One member saves and unmounts 65 times. Repeat on reload and tab close. | Clean closes free slots. Save 65 succeeds. Late write gets 410. Stale close preserves newer receipt. No close while uncertain. S1–S4 |
| Both · missed close | Drop 64 closes after confirmed saves on reload. | That member’s 65th open gets 429 until expiry. Earlier receipts survive. S3–S4 |
| Host · idle | Save, wait over 24 h, type, get write 410. | Only Retry save opens, reads and saves with a fresh ID. Overlap pauses. S3, S6 |
| Both · lost history | Lose reply, expire at lock, settle before and after sweep. | Both 410. No close, acknowledgement or resend. Can export. S3–S4 |
| Both · mismatch | Supply digest on unused ID. Write, then vary ops or revision. | 422 leaves ID usable. Then 409 `request_mismatch`, no retry or acknowledgement. S1, S7 |
| Host · peer discard | Tab saves, peer discards, tab edits, gets 409 then 412. | Fresh read per attempt. Stop on overlap or shared limit. Late 409 during Check save waits for author. S4, S6 |
| Host · stale reply | Switch seed while parsing settlement. | No echo, acknowledgement or write on new seed. S5 |
| Both · rollout | Nested and mixed bodies on old and new servers. | Old rejects nested (422) but can apply mixed. New rejects mixed (422). Host sends only nested. No fallback. S7 |
| API · cache | Prime cache, send `Idempotency-Key` with new protocol. | 422 before lookup. No replay, write or ID consumption. S1, S7 |

Keep [plain Node](../../api/assets/paper-editor-host-tests/__save_contract.test.mjs),
first-draft, wrapped field, corrected 422, failed echo, bounded 412 and
[paper wall](../../api/test/barkpark_web/controllers/bulldocs_bpml_write_wall_test.exs)
guards green, including visibility changes at unchanged revision.

## Alternatives considered

Reads miss late writes. Resends risk duplicate inserts. The cache cannot
retire unseen requests. #37298’s `fence` creates history for unchanged
text, fails if a split blocks replacement and loses protection on discard.

## Rollout and compatibility

Ship storage and routes before the recipe, `__canvas_http_host.test.mjs`
and `__save_contract.test.mjs`. Support service and scoped share-edit
tokens with read/write access. After rotation the old token can settle
during grace while access and receipt last.

Reject `Idempotency-Key` on new calls (422) before [cache replay](../../api/lib/barkpark_web/plugs/idempotency.ex).
Reject mixed bodies and `save` with `fence` (422). Old servers can apply
top-level ops alongside `save`. Never send both. On open failure keep
the draft. Shape or header errors issue no decision. Fix the host.
Never downgrade. On recipe rollback keep settlement until IDs expire.

Legacy single and batch ops, field fences, LiveView and the canvas API
stay unchanged. Barkdown keeps whole-run review and its paper transport.
Barkever keeps local replica acknowledgements and echoes.

## Open questions

- **Offline recovery?** Start at 24 hours. Measure expiries and refused opens.
- **Dedicated paper ops?** Wait until replay and proof pass these races.
- **Hosts using `fence`?** Keep [field fences](0022-field-conflict-422.md)
  on legacy routes. Opt in only when the host can require exact `ifRev`.
