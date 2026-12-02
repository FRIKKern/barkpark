<!-- doc-tier: agent | canonical-for: sanity-mutate-api | budget: 500tok -->
# Sanity-shaped writes

`POST /w/:ws/p/:project/v{apiVersion}/data/mutate/:dataset` takes `@sanity/client` writes, transactions and `dryRun` through the `/v1/data/mutate` pipeline, but writes **exactly the id it names**, as Sanity does: bare `x` is the published document, `drafts.x` the draft (`/v1` stays draft-first). Server-side only: no CORS here (owner decision pending, task-5e59bca0170d8eda).

| Mutation on bare `x` | Result | If `drafts.x` exists |
|---|---|---|
| `createOrReplace` | publishes `x` (publish gates run) | 409, the draft stays |
| `create` | publishes `x`; 409 if `x` exists | 409 |
| `createIfNotExists` | publishes `x`; noop if `x` exists | 409 |
| `patch` | patches published `x`; 404 if missing | 409 |
| `delete` | deletes `x`; a missing id is a noop, no result row | unpublishes `x`, the draft stays |

On `/v1` that noop needs `ifExists: true`. Where Sanity would write past a draft twin: 409 naming it, so no write discards an unnamed draft. `patch` and `delete` may omit `type`. `patch` takes `diffMatchPatch` (`{path: patch_toText}` on a string; UTF-8 offset hints, fuzzy match as @sanity/diff-match-patch, stale hunks skipped), so concurrent typing merges (`Barkpark.Content.DiffMatchPatch`). Per patch: 32 KiB of text, 100 hunks, 20,000 UTF-16 units; past them, or unparsable, 422. Under `fence: "fields"` its paths merge. Answer: `{transactionId, results: [{id, operation, document}]}`; the client's `transactionId` is ignored.

`…/data/actions/:dataset` (`client.action()`) runs `sanity.action.document.` `publish` (stale `ifDraftRevisionId`/`ifPublishedRevisionId`: 412), `unpublish`, `discard`, `edit` (the draft, forked if missing), `create` (the draft; exists: `ifExists` `fail` 409, `ignore` skips) and `delete` (published + `includeDrafts`; an unnamed draft: 409) in one all-or-nothing mutate batch, answering `{transactionId}`. Other types (versions, releases): 400.
