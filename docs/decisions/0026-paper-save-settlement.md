<!-- doc-tier: agent | canonical-for: paper-save-settlement | budget: 5000tok -->
# 0026 — Settle uncertain paper saves by request

**Status** — Proposed for Core, E07. Design only.

```text
                         One document lock
Write commits first   →  committed at r2  →  settle reports r2 even after discard
Settle arrives first  →  retired          →  the late write cannot touch r1
```

**Ask Core to settle one request.** Core either confirms the write or
permanently rules it out. Only then can the editor offer to use the server
version. Checking a save sends no edits.

## Why a read cannot decide

Published r1 says “Meet”. Send “Meet today”, lose the response, undo.
On [main at 6ed95a51](https://github.com/FRIKKern/barkpark/tree/6ed95a519def6dedcbc2dd0c02dd2adcc9eeaef1)
the [HTTP recipe](../../api/assets/paper-editor/EMBED-CONTRACT.md) can
release the batch on Retry save. Against r1 the undo looks empty.

- If the write landed at r2, the undo needs a second save based on r2.
- If it is still travelling, it can restore “today” after the author accepts “Meet”.
- If it never arrives, waiting for a revision change can block saving forever.

A peer can write the same words. A no-op keeps its revision. Discard
can expose r1 again. Keep [#37303’s draft reads](https://github.com/FRIKKern/barkpark/pull/37303)
and settle the request separately, as the [#37298 verdict](https://github.com/FRIKKern/barkpark/pull/37298#issuecomment-7886276559)
recommends.

## What the host sends

For `D = <scope>/v1/data/doc/:dataset/:type/:id`, use either
`P = D/ops` or `P = D/fields/:field/ops`. These are the canvas batch
routes in [DocumentOpsController](../../api/lib/barkpark_web/controllers/document_ops_controller.ex).
The `paper` type keeps [its own rules](#paper-writes-and-proof).

| POST | Body | Result |
| --- | --- | --- |
| `P/open` | `{}` just before the first save | 200 with a fresh request ID in `result.next`. Opening a tab or reading costs no row. |
| `P` | `{requestId, save: {ifRev, ops}}` | Decide this frozen batch once. |
| `P/settle` | `{requestId}` | Return the decision or retire the attempt now. |
| `P/close` | `{requestId}` on clean unmount before any write | 204. Release only a matching unused opening ID with no prior decision. Otherwise keep the row. |

Two tabs can both start at `http-1`, so Core issues a unique lowercase
UUIDv4 per attempt. Each canvas opens separately. Never share IDs, reuse
one for changed input or send a client digest.

Bind each ID to the authenticated **member** ([CallerContext.user_id](../../api/lib/barkpark/content/caller_context.ex)
with current membership), workspace, project, dataset, type, published
document ID and destination (document or exact field). Use resolved IDs.
Strip `drafts.` for lookup. Flat and scoped aliases share the record.
The same member can settle after a new login. Never key by credential ID.
Check membership, read and write access on every call. Refuse opt-in
without a member identity (403). Another member cannot use this ID.

Return `{requestId, outcome, next}` in `result` on 200 or
alongside existing `error.details` fields on refusal. Only a new decision
issues a fresh `next` ID. Repeating settlement returns the same one.

- **`committed`** means the whole batch succeeded. Include `rev` and
  `no_op`. An unchanged batch keeps its revision. The receipt describes
  the commit even if another writer has since changed the document.
- **`retired`** means this request never committed and never can. It
  changes no document, revision, history, broadcasts or local input.

## How Core decides

Use one Postgres row per session in `document_save_requests`,
independent of drafts and history. Store the next ID and the last ID
with its decision. Enforce uniqueness across both. Only open creates a
row. Never reissue or create an ID supplied by a client.

Take the existing [document ops lock](../../api/lib/barkpark/content/papers/block_ops.ex)
first in the outer transaction for all four calls on both routes. The
helper skips locking inside an existing transaction. Check the record
before selecting a row or comparing revisions. Keep admission, quota,
schema, field and write checks. Settlement returns no content or proof.

**Only Core computes the digest.** Use [`Idempotency.bound_scope/2`](../../api/lib/barkpark/idempotency.ex)
with a fixed version and the received `save` object. Object key order does
not matter. Op order and `ifRev` count. Store the digest when the
write decides the outcome. Retirement before delivery has no digest and refuses every body.

| ID under the lock | Write | Settle |
| --- | --- | --- |
| Unused | No prior digest exists. A client digest gets 422 `malformed_op` without consuming the ID. Otherwise Core computes the digest and runs the batch (200, 412 or 422). | Store retired, 200, even if never delivered. |
| Closed by discard | Store retired, 409 `request_retired`. | Store retired, 200. |
| Decided | A mismatch with a stored digest gives 409 `request_mismatch` without a receipt. Otherwise return the decision only, 200 committed or 409 `request_retired`. | 200 with the stored decision. |
| Superseded by the next decision | 410 `request_gone` | 410 `request_gone` |
| Expired | 410 `request_gone` | 410 `request_gone` |
| Missing, including after cleanup | 410 `request_gone` | 410 `request_gone` |

Wrong scope returns 404 without a receipt. Never fall back to a legacy write.
Read the draft first, falling back to published only on absence. Store
the committed receipt and content in the **same transaction**. For stale
`ifRev` or invalid ops, roll back the batch to a savepoint, store retired
and preserve the original 412 or 422. Reply only after commit.

Failure to store the decision rolls back the write. Drop queued broadcasts
and after-save hooks on rollback. Run them once after a real change.
A crash before commit leaves the ID unused. After commit the decision
survives a lost reply.

### Discard and retention

[Discard](../../api/lib/barkpark/content/lifecycle.ex) preserves decisions.
In the same transaction close all unused IDs across fields and members.
Cover `discardDraft`, `deleteExactDraft` and `delete` of a draft ID. For
[batches](../../api/lib/barkpark/content/mutations.ex), take all document
locks first in stable order. Rollback closes nothing. A new ID can write
at published r1. Publishing never erases a decision.

Only a host that received the decision knows the next ID. Deciding
that ID replaces the prior receipt. Older IDs stay unusable. Expire a row
24 hours after opening or its last decision, whichever is later. Replays
never extend it. Check database time after acquiring the lock. An hourly
worker scans by expiry across all documents, even abandoned ones, and
rechecks under the same lock before removing expired rows.

Limit each row to 1 KiB of IDs, digests, flags, times and revision. Store
no content. Under the lock reclaim expired rows, then allow 64 per member
per document and 1,024 total per document (1 MiB before database overhead).
At either limit refuse only new opens with 429 and `Retry-After` based on
the earliest relevant expiry. Never evict a live decision. Existing
sessions can still write and settle.

## How the editor recovers

Keep [0025](0025-paper-canvas-pending-input.md) and
[#37290](https://github.com/FRIKKern/barkpark/pull/37290). The canvas
owns one draft per block ID. A generation is the version of that block’s
input sent in a batch. Later typing, undo, composition and uploads remain
recoverable behind the one batch awaiting acknowledgement.

Enable `acknowledgedSaves`. Freeze the batch before open. Bind its ID
with `identifyOpsRequest`. After each await, including parsing, check
connection, member, destination, canvas seed, sequence, ID and recovery
step. Ignore old callbacks. Double clicks share one attempt.

### Check save and Retry read

If the write times out, disconnects, returns 5xx or lacks an expected
receipt, show “Save unconfirmed. Your edits are here.” Keep the batch
in flight. **Check save** calls only `P/settle`. After a transient failure
offer the same action with the same ID. Resume as the same member
after login. Accept the first matching decision once, in either reply
order. A late reply cannot restart recovery.

Read the seed before mounting, and read again after a decision. Use
authenticated, uncached `GET D?perspective=drafts` with the bare ID.
Take `_rev` and `blocks` or the field’s array or `.blocks` together.
Never substitute raw, HTML or POST content. Ignore a read if a later
read started or the active request changed. Missing, hidden, malformed
or unavailable content pauses saving. **Retry read** repeats only that
GET. Offer export even when a deleted document or lost access prevents
further reads.

**Committed.** Set the read’s revision and next ID before callbacks
can emit. Pass its blocks to `applyServerBlocks` with
`{mode: "own", requestId}`, then `acknowledgeOps(seq, true)` once for
that receipt. Only the sent generations settle. If the revision changed
after commit, use the current read. Never restore discarded content.
Check queued edits against this read even without `conflictBlocks`.

**Retired after uncertainty.** Call `acknowledgeOps(seq, false)`.
The batch stays in flight on its saved base. Offer **Retry save** for
the current edits. Before `discardInflightOps(seq)`, require the next
batch to use a fresh ID and pass a fresh read and rebase check. Release
can emit synchronously. If it did not, call `resendPendingOps()` to
compute the current changes. Its `false` can mean input is held.
Clear a retained refusal only on a verified revert. Reconcile the read
even when the undo needs no write.

### When to retry

| Response | Host action |
| --- | --- |
| 429 on open | Keep edits queued. Show when saving can resume. Offer Retry save after `Retry-After`. Retry open first, then read and check the batch. No background attempts. |
| 410 on a direct write | Expired unused ID. Mark refused with `acknowledgeOps(seq, false)`. Retry save opens a new session and checks current edits with `rebaseSafe` against a fresh read. Save only if safe, otherwise show the conflict. |
| 410 on settle or after an uncertain delivery | History is gone. The old ID cannot write but may have committed. Preserve the draft for comparison and export. No automatic retry, acceptance or acknowledgement. |
| 409 `request_mismatch` | The ID names different input. Stop, preserve the draft and offer comparison and export. Never adopt that ID’s receipt or retry automatically. |
| 412 `precondition_failed` or 409 `request_retired` on a direct write with a retired decision | Reread and retry only as below. An idle tab can get this 409 when a peer discarded its draft. The closed ID cannot land later. |
| 422 invalid ops with a retired decision | Let the author correct the draft, then use explicit Retry save. |

A direct reply answers the sole write with that ID within 24 hours of
sending, before any uncertainty. A commit would still have its receipt,
so a direct 410 proves refusal. A lost or ambiguous reply needs Check
save. Even a late retired 409 that beats the settle reply then follows
**Retired after uncertainty**. A bare 412 without a decision needs
settlement first.

Keep [#37276](https://github.com/FRIKKern/barkpark/pull/37276). Before
each POST of edits require `ifRev` and check any `conflictBlocks` with
`rebaseSafe`. On each direct 412 or retired 409 read again. Only
`rebaseSafe(seq, blocks) === true` allows the same ops at that read’s
`_rev`. Never use `details.actual` alone. Rebind with
`identifyOpsRequest(seq, newId, oldId)`. Both statuses share three
automatic retries per batch. On overlap or exhaustion, pause and show
the author the unsaved draft for review.

### Use server version

Require a decision for any sent request and a valid read. Mark a
refused or never-sent conflicting batch with `acknowledgeOps(seq, false)`.
No split or failed read authorizes discard.
Show the reviewed IDs, including local split children. At click capture
input, take a fresh `pendingInputScope()` token and recheck destination,
source and revision against a fresh read. Apply
`resolveConflictWithServerBlocksV2(blocks, {discardIds, token})` only
to those IDs through the click. A pending batch must be refused and
the choice must include a target of that batch. On changed authority,
held input, stale choice or false return, preserve input and renew
review. Hold outgoing edits until replacement succeeds, then flush
unselected edits at the reviewed revision with new IDs. Never fall
back to replacing the whole run.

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
| S2 | Commit and receipt survive together. No-op, retirement and replay create no revisions or events. |
| S3 | Discard, expiry and cleanup never reopen an ID. Fresh IDs can use the same published revision. |
| S4 | Unknown outcome blocks write, acknowledgement, release and acceptance. Failed recovery waits for explicit retry. |
| S5 | Echo and host revision precede acknowledgement. Newer edits survive. Stale callbacks cannot affect another seed. |
| S6 | Only reviewed edits can be discarded. Each retry passes fresh revision and overlap checks. |
| S7 | IDs cannot cross members or destinations, grant access or replace proof. |

## Regression matrix

Planned tests. Record red on `6ed95a51` and green after implementation.
Use legacy writes as controls. Verify actual content after late delivery.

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
| Both · capacity | Reload four fields 256 times, then fill one member’s limit. | Reads allocate nothing. Close frees an unused opening. 429 pauses one member’s opens. Others save. Hourly sweep reclaims abandoned rows. S3–S4 |
| Host · idle | Save, wait over 24 h, type, get write 410. | Retry opens, reads and safely saves with fresh ID. Overlap pauses. S3, S6 |
| Both · lost history | Lose reply, expire while waiting for lock, settle before and after sweep. | 410 both times. No acknowledgement or resend. Export remains. S3–S4 |
| Both · mismatch | Supply digest on unused ID. Then write normally, replay with changed ops or revision. | 422 leaves ID usable. Then 409 `request_mismatch`, no retry or acknowledgement. S1, S7 |
| Host · peer discard | Tab saves, peer discards, tab edits, gets 409 then 412. | Fresh read per attempt. Stop on overlap or shared limit. Late 409 during Check save waits for author. S4, S6 |
| Host · stale reply | Switch seed while parsing settlement. | No echo, acknowledgement or write on new seed. S5 |
| Both · rollout | Nested and mixed bodies on old and new servers. | Old rejects nested (422) but can apply mixed. New rejects mixed (422). Host sends only nested and never falls back. S7 |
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

Ship storage and both routes before the recipe and its two tests. Reject
`Idempotency-Key` on all new calls with 422 **before** the
[idempotency plug](../../api/lib/barkpark_web/plugs/idempotency.ex) can
replay. Reject mixed bodies and `save` with `fence` before use (422).
Old servers can apply top-level ops alongside `save`, so never send both.
If open fails, pause with the draft. If the request shape or header is
refused, fix the host before trying again. No decision was issued.
Never downgrade an attempt. Keep settlement through rollback until expiry.

Legacy single and batch ops, field fences, LiveView and the canvas API
stay unchanged. Barkdown keeps whole-run review and its paper transport.
Barkever keeps local replica acknowledgements and echoes.

## Open questions

- **Offline recovery?** Start at 24 hours. Measure expiries and refused opens.
- **Dedicated paper ops?** Wait until their replay and proof checks pass these races.
- **Hosts using `fence`?** Keep [field fences](0022-field-conflict-422.md)
  on legacy routes. Opt in only when the host can require exact `ifRev`.
