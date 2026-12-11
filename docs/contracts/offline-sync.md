<!-- doc-tier: agent | canonical-for: offline-sync-reads | budget: 900tok -->
# Offline sync reads

An offline client (barkdown#7) catches up with the server in two steps. It asks which documents changed after its last cursor, then pulls what it needs through the existing reads. It replays local edits with `ifRev` and rebases on a 412, as every write already allows.

## Changed-since cursor [token]

`GET /v1/data/changes/:dataset`, flat and under `/w/:ws/p/:proj`. Query parameters:

- `?since=` is a cursor from an earlier response for the same dataset at the same URL. It defaults to `0`, the start.
- `?limit=` caps the events scanned for one page. It defaults to 100 and is capped at 200.

A `since` this server did not issue for this dataset at this URL is a 400 `malformed`, never a silent skip: garbage, edited, cut short, or from another dataset, workspace, sibling project, or the flat route versus a project URL. So is a non-integer `limit`. Keep one cursor per profile, dataset and URL.

The response is `{changes, count, limit, since, cursor, has_more}`. Each entry in `changes` is `{doc_id, type, project_id, mutation, rev, previous_rev, deleted, cursor, event_id, timestamp}` and describes a document's last event in the page. Entries are in feed order.

- **The cursor** is opaque: `c1.` and a signed position (`0` is the start). Positions are stored in Postgres, so a cursor survives a restart. The top-level `cursor` is the last event the page scanned, so a page with no visible changes still advances. Send it back as `since`. `has_more` means another page is already waiting. `event_id` is the event's id, the same id as listen's `Last-Event-ID`. A bare event id (the old cursor) still reads; it re-lists what came after, and skips nothing.
- **`deleted`** is true when the document's row is gone, from a delete, a discarded draft, or a draft folded into its published twin.
- **Identity.** A document is `(doc_id, type)` within its project. A flat feed spans every project in the workspace, so read `project_id` along with the id.
- **Missing access** is not deletion. A document the caller cannot read is left out of the page, and so is its tombstone. On an `owner_scoped` type, an owned row's tombstone reaches only its owner and callers who see every owner. An unowned row's tombstone reaches every member, as the live row does. Events written before `mutation_events.owner_recorded` existed reach only callers who see every owner. A grant-scoped caller never sees a tombstone, because a document outside the grant and a deleted one look the same.
- **No gaps, no repeats.** The feed is ordered by the writing transaction's id, then the event id. It returns only events whose transaction has finished, so a write that commits late can never land behind a cursor already handed out. Resume from the latest cursor; no re-read window is needed.
- **Delays, never drops.** A write transaction still running anywhere on the server holds back every newer change until it ends; then they arrive in order. Imports and dataset remaps run as one transaction, so the feed pauses while one runs.

**Scoping.** The routes ride listen's pipelines and add no gate of their own. A dataset-bound token on another dataset still gets 403 `dataset_not_bound`. A token with no seat in the workspace, including a workspace admin seat token from another workspace, still gets 403 `not_a_member`. Within the caller's scope, the page uses listen's replay filter (workspace, project URL, plugin-managed types) and listen's per-document check, `ListenController.redacted_result/4`.
