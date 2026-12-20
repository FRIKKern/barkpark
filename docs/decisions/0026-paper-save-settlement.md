<!-- doc-tier: agent | canonical-for: paper-save-settlement | budget: 5000tok -->
# 0026 — Settle uncertain paper saves by request

**Status** — Proposed for Core, E07. Design only.

```text
                         One document lock
Write commits first   →  committed at r2  →  settle reports r2 even after discard
Settle arrives first  →  retired          →  the late write cannot touch r1
```

**Check save sends no edits.** Offer the server version only after
Core confirms the write or permanently rules it out.

## Why a read cannot decide

Published r1 says “Meet”. Send “Meet today”, lose the response, undo.
On [main at 6ed95a51](https://github.com/FRIKKern/barkpark/tree/6ed95a519def6dedcbc2dd0c02dd2adcc9eeaef1)
the [HTTP recipe](../../api/assets/paper-editor/EMBED-CONTRACT.md) can
release the batch on Retry save. Against r1 the undo looks empty.

- A commit at r2 needs an undo based on r2.
- A late write can restore “today” after the author accepts “Meet”.
- A missing write can leave the host waiting forever for a new revision.

A peer can write the same words. No-ops keep their revision. Discard
can expose r1 again. Keep [#37303’s draft reads](https://github.com/FRIKKern/barkpark/pull/37303)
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
| `P/close` | `{requestId}` using the latest `next` on clean unmount | 204. Release the matching row, even after saves. |

Core issues a unique lowercase UUIDv4 per attempt. Each canvas opens
separately. Two tabs can both start at `http-1`. Never share IDs or reuse
one for changed input.

Bind each ID to the **caller** from [CallerContext](../../api/lib/barkpark/content/caller_context.ex).

- For a member or a token with an owner, use `(member, user_id)`.
  The same member can settle after signing in again.
- Without a user, use `(token, token_id)`. This includes service tokens
  and [share-edit tokens](../../api/lib/barkpark/auth.ex), issued without an owner.
  A replacement token cannot settle the old token’s writes.

Require a caller (403 if neither ID exists) and recheck read and write access
on every call, including the live edit grant for a share. Bind the
resolved workspace, project, dataset, type, published document ID
(strip `drafts.`) and destination (document or exact field). Flat and
scoped aliases share the record.

Send decisions as `{requestId, outcome, next}` in `result` on 200 or
alongside existing `error.details` fields on refusal. Replays keep `next`.

- **`committed`** means the whole batch succeeded. Include its `rev` and
  `no_op` even after later edits. Unchanged batches keep their revision.
- **`retired`** means it never committed and never can. No document,
  revision, history, broadcast or local input changes.

## How Core decides

Keep one Postgres row per open canvas in `document_save_requests`,
independent of drafts and history. Store the next ID and the last ID
with its decision. Enforce uniqueness across both. Only open creates a
row. Never reissue IDs or create one supplied by a client.

Take the [document lock](../../api/lib/barkpark/content/papers/block_ops.ex)
first in the outer transaction for all four calls on both routes.
The helper skips locking inside a transaction. Check the request before
choosing draft or published content or comparing revisions. Keep admission,
quota, schema, field and write checks. Settlement returns no content or proof.

Reject extra request keys (including `digest`) or malformed IDs with 422
`malformed_op` without spending an ID. **Only Core computes the digest**
using [`Idempotency.bound_scope/2`](../../api/lib/barkpark/idempotency.ex)
with a fixed version and `save`. Object key order does not matter.
Op order and `ifRev` count. Store the digest when the write decides. Retirement
before delivery has no digest and refuses every body.

| ID under the lock | Write | Settle |
| --- | --- | --- |
| Unused | No digest to match. Compute it and run the batch (200, 412 or 422). | Store retired, 200, even if never delivered. |
| Blocked by discard | Store retired, 409 `request_retired`. | Store retired, 200. |
| Decided | Stored digest differs → 409 `request_mismatch` without receipt. Else replay only (200 committed or 409 `request_retired`). | 200 with stored decision. |
| Superseded by the next decision | 410 `request_gone` | 410 `request_gone` |
| Expired | 410 `request_gone` | 410 `request_gone` |
| Missing, including after cleanup | 410 `request_gone` | 410 `request_gone` |

Wrong scope gets 404 without a receipt. Never fall back to legacy ops.
Read the draft first, falling back to published only on absence. Store
the committed receipt and content in the **same transaction**. For stale
`ifRev` or invalid ops, roll back the batch to a savepoint, store retired
and preserve the original 412 or 422. Reply only after commit.

Failure to store a receipt rolls back the write. Drop broadcasts and
hooks on rollback. Run them once per real change. A crash before
commit leaves the ID unused. A lost reply cannot undo a commit.

### Discard and retention

[Discard](../../api/lib/barkpark/content/lifecycle.ex) preserves decisions.
In the same transaction block all unused IDs across fields and callers.
Cover `discardDraft`, `deleteExactDraft` and `delete` of a draft ID. For
[batches](../../api/lib/barkpark/content/mutations.ex), take all document
locks first in stable order. Rollback blocks nothing. A new ID can write
at published r1. Publishing never erases a decision.

Only a host that received the decision knows the new `next`. Deciding
that ID replaces the receipt. Older IDs stay unusable.

On clean unmount, send `P/close` only when no edits, writes or
recovery are pending. Use the unused `next` from the last decision
received (or from open before any write). Under the lock remove the row
only if `next` still matches. A stale close preserves newer decisions.
Late writes after release get 410.

Otherwise expire the row 24 hours after open or the most recent
decision, whichever is later.
Replays never extend it. Use database time under the lock. An hourly
worker scans all documents by expiry and rechecks under the lock before
removal, even after a lost open reply or missed close.

Limit rows to 1 KiB each, no content. Under the lock reclaim expired
rows, then allow 64 per caller per document and 1,024 per document
(1 MiB before database overhead). At either limit deny only new opens
with 429 and `Retry-After` based on the earliest relevant expiry.
Never evict a live decision. Existing rows can still write and settle.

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

On timeout, disconnect, 5xx or missing receipt, show “Save unconfirmed.
Your edits are here.” Keep the batch in flight. **Check save** calls
only `P/settle`. On transient failure offer it again with the same ID.
Accept the first matching decision once, in either reply order.

Before mounting and after a decision, read authenticated, uncached
`GET D?perspective=drafts` with the bare ID. Take `_rev` and `blocks`
or the field’s array or `.blocks` together. Never use raw, HTML or POST
content. Ignore superseded reads. Missing, hidden, malformed or
unavailable content pauses saving. **Retry read** repeats only that GET.
Offer export even after deletion or lost access.

**Committed.** Set the read’s revision and the receipt’s `next` before
callbacks can emit. Pass the read’s blocks to `applyServerBlocks` with
`{mode: "own", requestId}`, then `acknowledgeOps(seq, true)` once for
that receipt. Only the sent generations settle. Use the current read
even after a later change. Never restore discarded content.
Check queued edits against this read even without `conflictBlocks`.

**Retired after uncertainty.** `acknowledgeOps(seq, false)` keeps the
batch on its saved base. Offer **Retry save** for current edits.
Before `discardInflightOps(seq)`, require fresh ID, read and rebase
checks for the next batch. Release can emit synchronously. If it did
not, call `resendPendingOps()` to compute current changes. On false
with held input, wait until the canvas releases it. Clear a refusal only on verified
revert. Reconcile the read even if undo needs no write.

### When to retry

| Response | Host action |
| --- | --- |
| 403 on open | No save sent. Keep edits queued. Show access denied. After access returns, offer Retry save to open, read and check current edits. |
| 429 on open | Keep edits queued. Show the wait. Offer the same retry after `Retry-After`. No background attempts. |
| 401, 403 or 404 on write or settle | Pause. Keep the batch. Offer sign-in and export. After restoring the same caller and scope, offer Check save. |
| 410 on a direct write | Refused. Call `acknowledgeOps(seq, false)`. The author must click Retry save. Open again and save current edits under a fresh ID only if `rebaseSafe` passes on a fresh read. Otherwise show conflict. |
| 410 on settle or after uncertainty | The write may have committed. No retry, acceptance or acknowledgement. Keep the draft for comparison and export. After export, reload and reapply wanted edits. |
| 409 `request_mismatch` | Different input. Preserve the draft for comparison and export. Never adopt that receipt or retry automatically. |
| Direct 412 `precondition_failed` or 409 `request_retired` with retirement | Reread and retry as below. A peer discard can cause this 409. The blocked ID cannot land later. |
| 422 invalid ops with retirement | Correct the draft, then click Retry save. |

A direct reply answers the sole write with that ID within 24 hours of
sending, before any uncertainty. A commit would still have its receipt,
so a direct 410 proves refusal. A bare 412 needs settlement. A retired
409 arriving during Check save follows **Retired after uncertainty**.

Keep [#37276](https://github.com/FRIKKern/barkpark/pull/37276). Before
each POST of edits require `ifRev` and check any `conflictBlocks` with
`rebaseSafe`. On each direct 412 or retired 409 read again. Only
`rebaseSafe(seq, blocks) === true` allows the same ops at that read’s
`_rev`. Never use `details.actual` alone. Rebind with
`identifyOpsRequest(seq, newId, oldId)`. Both statuses share three
automatic retries per batch. On overlap or exhaustion, pause and show
the author the unsaved draft for review.

### Use server version

Require a decision or proven refusal for every send and a valid read. Mark a
refused or never-sent conflicting batch with `acknowledgeOps(seq, false)`.
A split or failed read never authorizes discard.

Show the reviewed IDs including local split children. At click capture
input, take a fresh `pendingInputScope()` token and recheck destination,
source and revision against a fresh read. If any changed, renew review.
Apply `resolveConflictWithServerBlocksV2(blocks, {discardIds, token})`
only to those IDs through the click. Include a target of any refused
pending batch. On held input, stale choice or false return, preserve
edits and renew review. Only after success flush unselected edits at
the reviewed revision with new IDs. Never replace the whole run as fallback.

Blur and navigation cannot release an uncertain batch. Drain before
switching or transfer the recovery snapshot, identity and step under
the old destination. Show Saved only after a matching acknowledgement
and a clean probe with no unresolved work.

### Paper writes and proof

Both routes reject `paper` and `session` on all four calls.
[PaperOpsController](../../api/lib/barkpark_web/controllers/paper_ops_controller.ex)
keeps its UUID replay rules, integer revision and
[BPML write wall](../../api/lib/barkpark/portable_doc/bpml/write_wall.ex)
from [#37256](https://github.com/FRIKKern/barkpark/pull/37256).
Keep `ifRev` with the `bpmlView` from the author’s read or verified
receipt. Replacing or removing stored blocks requires current proof.
Missing required or stale proof gives 412 even at the same revision.
Pull content and proof together and review again, including on a null
saved view. Unshown content stays protected (422 `bpml_unshown`).
Settlement issues no proof.

## Invariants

| Rule | Observable result |
| --- | --- |
| S1 | One decision per scoped ID. At most one content change. |
| S2 | Save content and receipt together. No-op, retirement and replay create no revisions or events. |
| S3 | Discard, close and expiry never reopen an ID. Fresh IDs can use the same published revision. |
| S4 | Unknown outcome blocks write, acknowledgement, release and acceptance. Failed recovery waits for explicit retry. |
| S5 | Echo and host revision precede acknowledgement. Newer edits survive. Stale callbacks cannot affect another seed. |
| S6 | Only reviewed edits can be discarded. Each retry passes fresh revision and overlap checks. |
| S7 | IDs cannot cross callers or destinations, grant access or replace proof. |

## Regression matrix

Planned tests, red on `6ed95a51` and green after implementation.
Use legacy controls. Check content after late delivery.

**API** extends [both scoped routes](../../api/test/barkpark_web/controllers/document_field_ops_controller_test.exs)
with two connections paused at lock and commit. **Host** runs the
[mounted recipe](../../api/assets/paper-editor/src/__canvas_http_host.test.mjs)
with controlled delivery, timers, separate published and draft rows,
no-ops and wrapped fields. Assert storage, visible text, pending input,
request order and acknowledgements.

| Test | Arrange | Expect |
| --- | --- | --- |
| Both · commit first | Lose 200 for “Meet today”, undo. | Settle committed r2. Echo, acknowledge, one undo saves “Meet” at r3. S1, S5 |
| Host · late reply | Insert, delete behind it. Race 200 and settle both ways. | One acknowledgement for the insert. One deletion. S1, S5 |
| Both · retire first | 504, undo, settle, deliver late. | Retired, no undo write, late 409. Published r1 only. S2–S4 |
| Host · never delivered | Drop POST, type more, lose settle reply. | Same retirement on repeat. Retry saves current text once. S1, S4 |
| Host · read failure | Fail settle, then GET with 503, bad JSON or deletion. | Retry only failed step. Double click shares one GET. Export available. S4 |
| Host · split then accept | Split while uncertain, accept before and after retirement. | First blocked. Review both IDs. Late delivery and timers restore nothing. Unselected sibling saves. S3–S6 |
| API · discard | Delay A at r1. B creates draft r2. Discard, deliver A. Repeat after retirement and commit. | No recreated draft. Fresh C at r1 succeeds. Test each deletion path, aliases and restart. Rollback keeps A eligible. S1–S3 |
| API · crash | Fail before and after commit. Race duplicate. | Rollback allows retirement. Commit survives with one event. No-op keeps r1. S1–S2 |
| Both · two tabs | Same member and field, both `http-1`. Settle A. | Distinct IDs. B can commit. A cannot change B’s decision. S1, S7 |
| API · login | Renew login, then vary member, project, dataset, document or field. | Same member settles. Changed scope gets 404 without a receipt or write. S7 |
| Both · tokens | Open, save and settle with service and share-edit tokens. Swap token, then revoke access. | Same token settles. Another authorized token gets 404. Lost grant denies access. On open 403, edits wait for access and Retry save. S4, S7 |
| Both · capacity | Reload four fields 256 times, fill one member’s limit. | Reads cost nothing. 429 pauses only that member’s opens. Hourly sweep reclaims abandoned rows. S3–S4 |
| Both · unmount | One member mounts, saves, confirms and unmounts 65 times on one document in a day. | Each clean close frees a slot. Save 65 succeeds. Late write gets 410. Stale close preserves the newer receipt. S1–S4 |
| Host · idle | Save, wait over 24 h, type, get write 410. | Only Retry save opens, reads and saves with a fresh ID. Overlap pauses. S3, S6 |
| Both · lost history | Lose reply, expire while waiting for lock, settle before and after sweep. | 410 both times. No close, acknowledgement or resend. Export remains. S3–S4 |
| Both · mismatch | Supply digest on unused ID. Then write normally, replay with changed ops or revision. | 422 leaves ID usable. Then 409 `request_mismatch`, no retry or acknowledgement. S1, S7 |
| Host · peer discard | Tab saves, peer discards, tab edits, gets 409 then 412. | Fresh read per attempt. Stop on overlap or shared limit. Late 409 during Check save waits for author. S4, S6 |
| Host · stale reply | Switch seed while parsing settlement. | No echo, acknowledgement or write on new seed. S5 |
| Both · rollout | Nested and mixed bodies on old and new servers. | Old rejects nested (422) but can apply mixed. New rejects mixed (422). Host sends only nested. No fallback. S7 |
| API · cache | Prime cache, send `Idempotency-Key` with new protocol. | 422 before lookup. No replay, write or ID consumption. S1, S7 |

Keep [plain Node](../../api/assets/paper-editor-host-tests/__save_contract.test.mjs),
first-draft, wrapped field, corrected 422, failed echo, bounded 412 and
[paper wall](../../api/test/barkpark_web/controllers/bulldocs_bpml_write_wall_test.exs)
guards green, including visibility changes at unchanged revision.

## Alternatives considered

Reading cannot rule out late delivery. Resending risks duplicate inserts.
The HTTP cache cannot retire an unseen request. #37298’s boolean `fence`
creates history for unchanged text, fails if a split prevents replacement
and loses protection when the draft disappears.

## Rollout and compatibility

Ship storage and both routes before the recipe, `__canvas_http_host.test.mjs`
and `__save_contract.test.mjs`. Support service and scoped share-edit
tokens with read/write access. Settle before rotating an ownerless token.

Reject `Idempotency-Key` on new calls (422) before [cache replay](../../api/lib/barkpark_web/plugs/idempotency.ex).
Reject mixed bodies and `save` with `fence` (422). Old servers can apply
top-level ops alongside `save`. Never send both. If open fails, pause
with the draft. Shape or header errors issue no decision. Fix the host
before retrying. Never downgrade. If the recipe rolls back, Core keeps
settlement until outstanding IDs expire.

Legacy single and batch ops, field fences, LiveView and the canvas API
stay unchanged. Barkdown keeps whole-run review and its paper transport.
Barkever keeps local replica acknowledgements and echoes.

## Open questions

- **Offline recovery?** Start at 24 hours. Measure expiries and refused opens.
- **Dedicated paper ops?** Wait for their replay and proof checks to pass these races.
- **Hosts using `fence`?** Keep [field fences](0022-field-conflict-422.md)
  on legacy routes. Opt in only when the host can require exact `ifRev`.
