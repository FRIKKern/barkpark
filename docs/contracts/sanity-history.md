<!-- doc-tier: agent | canonical-for: sanity-transactions-api | budget: 300tok -->
# Sanity transactions API

`GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/transactions/:ids` [token]: the same gates as `/v1/data/history` ([document-graph-and-history.md](document-graph-and-history.md)). Code: `BarkparkWeb.TransactionsController`, `Content.Revisions.transactions_page/3`.

`application/x-ndjson`, one revision a line: `{id, timestamp, author, documentIDs, mutations}`. `id` is the revision's `_rev`, `author` its actor id, `documentIDs` the id it touched (`drafts.<id>` for a draft). `mutations`: one `createOrReplace` of the document as GROQ renders it, redacted for the caller, with no `_createdAt`; a `delete` for a delete or discarded draft.

`:ids` comma-separated, at most 100; a `drafts.` id reads the draft's revisions. Oldest first; `reverse=true` newest first. `limit` 1 to 1,000 (default 100). `fromTime`/`toTime` ISO 8601, inclusive. `excludeContent=true` drops `mutations`. A bad value, or `fromTransaction`/`toTransaction`, is a 400 `malformed`. Read in pages of 200, written as they come. `v1` is not a dated version: `/v1/data/history/…` is Barkpark's own list.
