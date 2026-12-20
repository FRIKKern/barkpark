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

Start with published “Meet” at r1. Send “Meet today”, lose the response and
undo to “Meet”. The [HTTP recipe](../../api/assets/paper-editor/EMBED-CONTRACT.md)
on [main at 6ed95a51](https://github.com/FRIKKern/barkpark/tree/6ed95a519def6dedcbc2dd0c02dd2adcc9eeaef1)
can release the batch on **Retry save**. Against r1 the undo looks empty.

- If the write landed at r2, the undo needs a second save based on r2.
- If the write is still travelling, it can put “today” back after the author accepts “Meet”.
- If it never arrives, waiting for a revision change can block saving forever.

A peer can write the same words. A no-op keeps its revision. Discarding
a draft exposes the old published revision again. None proves the outcome.

The [round-five verdict on #37298](https://github.com/FRIKKern/barkpark/pull/37298#issuecomment-7886276559)
split out recovery. [#37303](https://github.com/FRIKKern/barkpark/pull/37303)
fixed which row and field the host reads. Keep those fixes.

## What the host sends

This covers both batch routes used by the paper canvas in
[DocumentOpsController](../../api/lib/barkpark_web/controllers/document_ops_controller.ex).
For `D = <scope>/v1/data/doc/:dataset/:type/:id`, use the same protocol
at `P = D/ops` and `P = D/fields/:field/ops`. The separate `paper` type
keeps its own [write rules](#paper-writes-and-proof).

| POST | Body | Result |
| --- | --- | --- |
| `P/open` | `{}` once per canvas session, before seeding | Core issues a fresh prefix in `result.next`. No document write. |
| `P` | `{requestId, save: {ifRev, ops}}` | Apply this frozen batch once. Return its decision. |
| `P/settle` | `{requestId}` | Return the decision. If the write has not committed, retire it now. |

Core issues a lowercase UUIDv4 as the prefix. The host appends a dot
and 64 lowercase hex digits, the SHA-256 of `save` in canonical JSON
(RFC 8785, UTF-8). This 101-character `requestId` binds one attempt to
its exact inputs. Core verifies the digest before applying ops. Changed
ops, order or `ifRev` require a fresh prefix. The recipe’s local `http-1` can repeat across tabs.

Bind each prefix to the authenticated principal, workspace, project,
dataset, type, published document ID and destination (document or exact
field). Use resolved scope IDs. Normalize the draft prefix. Scoped and
flat aliases for the same destination share this key. A different field,
route kind or principal cannot use it.

A decision carries `{requestId, outcome, next}` plus `{rev, no_op}` on
commit. Return it in `result` on 200 or alongside existing `error.details`
fields on refusal. Each new decision issues a fresh `next` prefix. Use
it only for the next attempt. Repeating settlement for the current ID
returns the same decision and prefix.

- **`committed`** means the entire batch succeeded, including a valid
  `no_op: true` at the same revision. The receipt describes that instant.
  Later edits, publish or discard can change what a GET returns.
- **`retired`** means this attempt never committed and never can.
  Retirement changes no blocks, revision, history, draft or broadcasts.
  It does not discard local input.

## How Core decides

Keep one Postgres row per open session in `document_save_requests`,
independent of drafts and revision history. Store the unused prefix and
the last decided ID and result. Enforce uniqueness across both prefixes.
Only open creates a row. Never issue a prefix again or create a row from
an incoming ID.

Use the existing [document ops lock](../../api/lib/barkpark/content/papers/block_ops.ex)
for open, both writes and settlement. Take it first inside the transaction.
The current helper skips locking inside a caller’s transaction, so the
outer owner must take it explicitly. Check the record **before** choosing
draft or published content or comparing revisions. Recheck current access
on every call, including replays. Keep admission, quota, schema, field and
write checks. Settlement returns no content or proof.

| Under the lock | Action |
| --- | --- |
| Last ID, exact match | Return only the stored decision. Duplicate committed write gets 200, retired write gets 409 `request_retired`. Settlement gets 200 for either. |
| Decided prefix, different digest | 409 `request_mismatch`. Never apply or confirm the changed batch. |
| Unused prefix, settle first | Store retired even if the write never reached Core. |
| Unused prefix, write first | Read draft first, falling back to published only on absence. Run existing checks and writer. Store committed and its revision in the **same transaction**. |
| Missing, expired or superseded prefix, or wrong scope | Refuse without mutation or disclosure. No fallback to a keyless write. |

On a definite refusal such as stale `ifRev` or an invalid op, roll back
the batch to a savepoint, store retired and preserve the original 412 or
422. Rotate the prefix with the decision. Reply only after commit. A
failed record write rolls back content too. Clear deferred effects on
rollback and run them once after a real change. A crash before commit
leaves the prefix unused. After commit the decision remains readable.
An error outside this transaction carries no decision.

### Discard and retention

[Discard](../../api/lib/barkpark/content/lifecycle.ex) must leave decided
IDs intact. A peer may discard **before** settlement. Close all unused
prefixes across fields and writers in the transaction that removes the
draft. Cover `discardDraft`, `deleteExactDraft` and `delete` of a draft ID.
Take the document lock first. For [batches](../../api/lib/barkpark/content/mutations.ex),
acquire all affected document locks up front in stable order. Rollback closes
nothing. A closed prefix can only produce retired on first use (409 on
write, 200 on settle). A new prefix can write at published r1. Publishing
never erases a decision.

The next decision replaces the last receipt. Only a host that received
that receipt knows the next prefix. Older prefixes stay closed.
Retain the row for 24 hours after opening or
the last decision, whichever is later. Replays do not extend it. Check
expiry under the lock using database time, including after a lock wait.
Sweep expired rows under the same lock. Missing or expired IDs return
410 `request_gone` even after cleanup. They cannot prove a historical
outcome. Keep the draft for manual comparison and export.
Never acknowledge, resend or accept on 410.

Limit each row to 1 KiB of application data using fixed-size scope digests,
IDs, state, timestamps and a bounded revision. Store no ops, text or full
response bodies. At 1,024 rows per logical document (1 MiB before database
overhead), reclaim expired rows or refuse **open** with 429. Never evict
a live decision. Existing sessions can still save and settle at capacity.

## How the editor recovers

Keep the rules of [0025](0025-paper-canvas-pending-input.md) and
[#37290](https://github.com/FRIKKern/barkpark/pull/37290). The canvas owns
one draft per block ID. The host tracks the destination, seed, sequence,
request ID and recovery step.
Enable `acknowledgedSaves`, freeze the batch and bind its ID with
`identifyOpsRequest`. Check the connection, destination, seed, sequence,
ID and step after each await, including parsing. Ignore stale callbacks.
Allow one recovery action at a time, including on double click.

1. **Uncertain write.** On timeout, 5xx, disconnect or missing or mismatched
   receipt, show “Save unconfirmed. Your edits are here.” Keep the batch
   in flight. **Check save** calls only `P/settle`. If that fails, keep
   the same ID and offer the same action. A late valid write response
   and a settlement response may race. Accept the first matching decision
   once. On 410 or `request_mismatch`, stop for manual recovery.
2. **Read current content.** After a decision, use the same authenticated,
   uncached bare-ID `GET D?perspective=drafts` as the pre-mount seed.
   Read `_rev` and `blocks` or the selected field’s array or `.blocks`
   together. Never substitute raw, HTML, another field or POST content.
   Pause on missing, hidden, malformed or unavailable data. **Retry read**
   repeats just that GET. Discard a read overtaken by a newer notification.
3. **Committed.** Set the read’s revision and next prefix before any
   synchronous callback can emit. Pass that read to `applyServerBlocks`
   with `{mode: "own", requestId}`, then `acknowledgeOps(seq, true)`
   exactly once for the still-current receipt. Only sent generations
   settle. If the read differs from the receipt revision, a peer may have
   edited or discarded the draft. Use the read as current authority,
   never replay the committed content. Check queued edits against the
   read even without `conflictBlocks`. Hold overlaps for review.
4. **Retired.** Mark the matching batch refused with
   `acknowledgeOps(seq, false)`. It stays in flight and the saved baseline
   stays put. **Retry save** releases only this refused transport with
   `discardInflightOps(seq)` and re-diffs current edits with
   `resendPendingOps()` if release did not already emit. Require a fresh
   read and safe rebase for the new batch. Set this guard and the next
   prefix **before** release, which can emit synchronously. A true undo
   against the saved base sends nothing. Only a verified empty diff
   clears reverted input and its retained refusal. Reconcile the read
   even then. A false return alone proves nothing.
5. **Use server version.** Offer this only after a decision and a valid
   read. For an unsent conflict, mark the blocked batch refused locally.
   No split or read failure authorizes a discard. Show exactly which
   IDs, including local split children, will go. At click
   capture input, take a fresh `pendingInputScope()` token and recheck
   the reviewed destination, source and revision against a fresh read.
   Use `resolveConflictWithServerBlocksV2(blocks, {discardIds, token})`
   for those IDs through the click. A pending batch must first be
   definitively refused and the choice must include a target of that batch.
   On changed authority, held input, a stale choice or false return,
   preserve the draft and renew review. Hold synchronous emissions
   until install succeeds. Flush survivors at the reviewed revision with
   fresh IDs. Never call the whole-run resolver as a fallback.

While uncertain, blur, idle apply and navigation cannot release the batch.
Drain before switching or transfer the recovery snapshot **and** the
unresolved identity and step under the old destination. Keep later typing,
undo, composition and uploads recoverable. Show Saved only after the
matching acknowledgement and a clean probe with no unresolved work.

### Revision conflicts

Keep [#37276](https://github.com/FRIKKern/barkpark/pull/37276). Require
`ifRev` on every write. If `conflictBlocks` is present, require
`rebaseSafe(seq, conflictBlocks) === true` before each send.
A 412 with the matching retired decision still means
`precondition_failed`. Read again. Only `rebaseSafe(seq, blocks) === true`
allows the same ops at **that read’s** `_rev`, at most three retries.
Rebind with `identifyOpsRequest(seq, newId, oldId)`. A bare 412 without
a decision needs settlement first. Never use `details.actual` alone.
A failed read waits for Retry read. Overlap or exhaustion pauses. A
corrected 422 goes through explicit Retry save. Each new attempt can
itself become uncertain.

### Paper writes and proof

Both generic routes reject `paper` and `session`, even on open and
settle. [PaperOpsController](../../api/lib/barkpark_web/controllers/paper_ops_controller.ex)
has its own UUID replay contract, integer revision and
[BPML write wall](../../api/lib/barkpark/portable_doc/bpml/write_wall.ex)
from [#37256](https://github.com/FRIKKern/barkpark/pull/37256).

Keep `ifRev` and the `bpmlView` from the author’s read or a verified
receipt together. A revision alone cannot prove what the author saw.
Replacing or removing stored blocks needs current proof. Missing required
or stale proof gives 412 even at the same revision. Pull the content and
proof together and review again. Never fetch proof alone to retry.
Unshown content stays protected (422 `bpml_unshown`). A null saved view
requires another pull before replacement. Settlement issues no proof.

## Invariants

| Rule | What must hold |
| --- | --- |
| S1 | One scoped ID has at most one decision. Only a matching committed write can change content, at most once. |
| S2 | Commit and receipt survive together or both roll back. No-op, retirement and replay create zero content revisions or events. |
| S3 | Discard, expiry, cleanup and route changes never reopen an old ID. Fresh IDs can use the same published revision. |
| S4 | While unknown, no second write, acknowledgement, release or acceptance. A failed recovery step waits for one explicit retry of that step. |
| S5 | Echo and host revision precede success ack. Only matching generations settle. No stale callback touches a new seed or a reviewed choice. |
| S6 | Only reviewed edits can be discarded. Unreviewed siblings survive and every new send passes its own revision and overlap checks. |
| S7 | No lookup grants access, crosses destinations, supplies proof or relaxes a write check. |

## Regression matrix

These tests are planned. Record red on `6ed95a51` and green after
implementation. For API cases, assert actual state after late delivery
using the legacy write as a control. A missing endpoint alone is weak
evidence. Keep existing guards green on both.

**API** extends the [scoped controller tests](../../api/test/barkpark_web/controllers/document_field_ops_controller_test.exs)
on both routes. Use two database connections and pause at the lock and
before commit. **Host** runs the [mounted recipe](../../api/assets/paper-editor/src/__canvas_http_host.test.mjs)
with controlled delivery, response and timers. Model published and draft
rows separately, real no-ops and wrapped fields. Assert stored and visible
text, pending state, requests in order and exact acknowledgements.

| New test | Failure to expose on main | Required result |
| --- | --- | --- |
| Host + API · commit first | Save “Meet today”, lose 200, undo, Retry sees empty diff. | Settle returns committed r2. Echo then ack releases one undo at r2. “Meet” at r3. S1, S5 |
| Host · late response | Hold 200 past timeout. Race it with settlement in both reply orders. | One echo, one success ack, no duplicate insert. Delete behind the insert still saves once. S1, S5 |
| API + Host · retire first | Return 504 before delivery. Undo at r1, check, then deliver the old POST. | Retired, zero undo writes, late 409. Same published “Meet”, no draft. S2–S4 |
| Host · never delivered | Drop the POST, type “at noon”. Also lose the first settle reply. Main has no way to close that attempt. | Repeat settle, same retired decision. Explicit retry saves “Meet today at noon” once at r1. S1, S4 |
| Host · failed reads | Fail settle, then fail the GET with 503, bad JSON or missing field. Main can release before checking. | No background traffic. Retry the failed step only. Two clicks share one GET. Test both outcomes. S4–S5 |
| Host · split then accept | Split while uncertain. Try accepting before delivery, then after retirement. | First choice blocked. Review both IDs, accept, deliver late and drain timers. No restored split or text. Unselected sibling saves. S3–S6 |
| API · discard then deliver | At r1 delay A. Create draft r2 with B, discard, deliver A. Repeat with A retired before discard and with a committed duplicate. | No draft recreated on either route. A fresh C at r1 succeeds. Repeat across discard paths, aliases and restart. Rollback keeps A eligible. S1–S3 |
| API · failure boundaries | Inject failure after content write, then separately after commit. Race an identical duplicate. | Rollback permits retirement. Post-commit failure yields committed with one event. No-op keeps r1. S1–S2 |
| API · scope and retention | Change payload, principal, project, dataset, document or field. Fill the cap, expire and sweep. | No foreign receipt or mutation. Existing rows settle at capacity. Old ID never runs, even after a lock wait across expiry. S3, S7 |
| Host · revision race | 412, disjoint change, retry, overlapping change, 412. Separately switch seed while parsing settlement. | Same ops, different IDs, checked revisions only. No third write or stale callback. S4–S6 |

Keep the first-draft GET, wrapped field, ordinary no-op, corrected 422,
bounded 412, failed echo and [plain Node contract](../../api/assets/paper-editor-host-tests/__save_contract.test.mjs)
as guards. Run the [paper wall suite](../../api/test/barkpark_web/controllers/bulldocs_bpml_write_wall_test.exs)
including a visibility change at unchanged revision. Assert both generic
routes still refuse paper and session destinations. S2, S5–S7.

## Alternatives considered

- **Read until the text matches, or resend.** A peer can write
  the same text. Replaying an insert risks duplication. An unchanged
  read cannot rule out late delivery.
- **Force a revision with #37298’s boolean `fence`.** An identical save
  normally keeps r1. Forcing r2 creates a draft and history for no edit.
  Discard deletes the only protection. A split can prevent the replacement
  ever being sent.
- **Use the HTTP [idempotency cache](../../api/lib/barkpark/idempotency.ex).**
  It can replay a response. It cannot retire a write it never saw. Cache
  expiry cannot make a delayed write safe.

## Rollout and compatibility

1. Ship storage and both server paths together. Keep legacy `{ops, ifRev}`,
   single-op calls and field `fence: "blocks"` and `"fields"` unchanged.
   The new envelope requires exact revision matching. Reject mixed
   envelopes. Keep `Idempotency-Key` off this protocol so a cached reply
   cannot bypass the decision. Omit top-level ops. Old servers reject
   the nested shape even if a deployment changes between open and save.
2. Then update the executable recipe and both host tests together. Opt
   in only after open succeeds. Test old servers and mixed shapes.
   If unavailable, pause with the draft.
   Never downgrade an attempted save. Keep settlement available during
   rollback until live sessions expire. Old clients retain their existing
   behaviour and cannot claim this guarantee.
3. No canvas API change. Barkdown keeps whole-run review and its paper
   transport. Barkever keeps local replica acknowledgements and echoes.
   Neither needs a coordinated release. Dedicated paper clients keep the
   write wall. No change to LiveView or the editor sync boundary.

## Open questions

- **How long should offline recovery work?** Start with 24 hours. Measure
  expired recoveries and refused opens before changing either limit.
- **Should dedicated paper ops adopt this too?** Keep them separate until
  their existing replay receipts and proof checks pass the same races.
- **What if the decision is gone?** Offer export and side-by-side review
  in a fresh session. Never infer success from matching text.
