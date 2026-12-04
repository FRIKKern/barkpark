<!-- doc-tier: agent | canonical-for: sanity-history-transactions | budget: 650tok -->
# Sanity's history calls

`GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/transactions/:ids` lists the revisions of the named documents as Sanity's transactions API does, for audit scripts and Sanity's history tooling. It rides the scoped history read: a member API token or a seated login bearer, the same dataset, grant and owner checks, and the same field redaction as `GET …/v1/data/revision`. A dated version is required; `/v1/data/history/:dataset/transactions/:id` is the by-type history of a document typed `transactions`.

The answer is `application/x-ndjson`, one line per revision, oldest first:

| Key | Value |
|---|---|
| `id` | the revision's `_rev` |
| `timestamp` | when it was written, ISO 8601 UTC |
| `author` | the actor id (user, API token or share), `null` when unrecorded |
| `documentIDs` | the id it belongs to |
| `mutations` | `[{createOrReplace: <document>}]`, the snapshot as the GROQ API renders it, without `_createdAt`; `[{delete: {id}}]` for a delete or a discarded draft |

`ids` is comma-separated, at most 100. A `drafts.` id reads the revisions its draft wrote (stored status other than `published`); a bare id reads the published ones.

| Parameter | Effect |
|---|---|
| `reverse=true` | newest first |
| `limit` | 1 to 1,000, default 100 |
| `fromTime`, `toTime` | ISO 8601 with an offset, inclusive |
| `fromTransaction`, `toTransaction` | a revision `_rev` of these documents; its time is the bound, inclusive |
| `excludeContent=true` | leaves out `mutations` |
| `authors` | comma-separated actor ids, at most 100: only revisions one of them wrote; `limit` counts those |

A bad value, more than 100 ids or authors, an empty `authors`, or a transaction id that names none of these documents answers 400 `malformed`, naming the parameter in `details.field`. An id the caller cannot read, or whose document is no longer stored, lists nothing.

It adds no read of its own: each id's type comes from the scoped id read (`Content.get_documents_by_ids/3`), its revisions, and the revision a `fromTransaction` / `toTransaction` names, from `Content.list_revisions/4` (the `/v1/data/history` read). Revisions are read 200 at a time. Newest first writes them as they are read; oldest first reads back to `fromTime` (or the first revision) and keeps the oldest `limit`. Code: `BarkparkWeb.TransactionsController`.

## Documents at a time

`…/data/history/:dataset/documents/:ids` with `?revision=<_rev>` or `?time=<ISO 8601>`: `{documents}` as they were, redacted as above; ≤100 ids, `drafts.` reads the draft, an id with no revision there is left out; a bad `time`, neither or both: 400.
