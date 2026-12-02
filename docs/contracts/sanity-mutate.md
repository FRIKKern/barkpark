<!-- doc-tier: agent | canonical-for: sanity-mutate-api | budget: 500tok -->
# Sanity-shaped writes

`POST /w/:ws/p/:project/v{apiVersion}/data/mutate/:dataset` takes `@sanity/client` writes (create family, `patch`, `delete`, `dryRun`) through the `/v1/data/mutate` pipeline, but writes **exactly the id it names**, as Sanity does: bare `x` is the published document, `drafts.x` the draft. `/v1` stays draft-first. No CORS on this path (task-5e59bca0170d8eda).

| Mutation on bare `x` | Result | If `drafts.x` exists |
|---|---|---|
| `createOrReplace` | publishes `x` (direct publish: publish gates run) | 409, the draft stays |
| `create` | publishes `x`; 409 if `x` exists | 409 |
| `createIfNotExists` | publishes `x`; noop if `x` exists | 409 |
| `patch` | patches published `x`; 404 if missing | 409 |
| `delete` | deletes `x`; a missing id (bare or `drafts.`) is a noop, no result row | unpublishes `x`, the draft stays |

On `/v1` a `delete` with `ifExists: true` gets the same noop; without it the 404 rolls the batch back. Where Sanity would write past a draft twin, a 409 names it: no write discards a draft the client did not name. `patch` and `delete` may omit `type`. A `patch` takes Sanity's `diffMatchPatch` (`{path: patch_toText}` on a string), fuzzy-matched, so concurrent edits merge; past the limits of `Barkpark.Content.DiffMatchPatch`, or unparsable, 422. Under `fence: "fields"` its paths merge. The answer is `{transactionId, results: [{id, operation, document}]}`; the client's `transactionId` is ignored.

**Actions.** `POST …/v{apiVersion}/data/actions/:dataset` (`client.action()`) runs each `sanity.action.document.*` action as `/v1` mutations, one batch: all commit or none. `publish` (`ifDraftRevisionId`, `ifPublishedRevisionId`), `unpublish`, `discard`, `delete` (a draft not in `includeDrafts`: 409), `create` (`ifExists` `fail`/`ignore`), `edit` (draft-first patch). Answers `{transactionId}`; `dryRun` writes nothing; other types (versions, releases) 400.
