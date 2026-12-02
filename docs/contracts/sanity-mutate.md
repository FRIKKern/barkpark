<!-- doc-tier: agent | canonical-for: sanity-mutate-api | budget: 500tok -->
# Sanity-shaped writes

`POST /w/:ws/p/:project/v{apiVersion}/data/mutate/:dataset` takes `@sanity/client` writes (transactions, `dryRun`). It runs the `/v1/data/mutate` pipeline but writes **exactly the id it names**, as Sanity does: a bare `x` is the published document, `drafts.x` the draft. `/v1` stays draft-first. Server-side only: no CORS here (owner decision pending).

| Mutation on bare `x` | Result | If `drafts.x` exists |
|---|---|---|
| `createOrReplace` | publishes `x` (publish gates run) | 409, draft stays |
| `create` | publishes `x`; 409 if `x` exists | 409 |
| `createIfNotExists` | publishes `x`; noop if `x` exists | 409 |
| `patch` | patches published `x`; 404 if missing | 409 |
| `delete` | deletes `x`; a missing id (bare or `drafts.`): noop, no result row | unpublishes `x`, draft stays |

On `/v1`, `delete` with `ifExists: true` is the same noop; without it the 404 rolls the batch back. Where Sanity writes past a draft twin, a 409 names it, so no write discards an unnamed draft. `patch` and `delete` may omit `type`. A `patch` takes `diffMatchPatch` (`{path: patch_toText}`; UTF-8 offsets are hints, fuzzy match as @sanity/diff-match-patch, a stale hunk skipped), so concurrent typing in one span merges (`Barkpark.Content.DiffMatchPatch`). Per patch: 32 KiB patch text, 100 hunks, 20,000 UTF-16 units; past them, or unparsable, 422. Under `fence: "fields"` its paths merge, unfenced. It answers `{transactionId, results: [{id, operation, document}]}`; a client `transactionId` is ignored.

`…/data/actions/:dataset` (`client.action()`): same pipeline, all-or-none, `dryRun`, answers `{transactionId}`. `sanity.action.document.*`: `publish` (stale `ifDraftRevisionId`/`ifPublishedRevisionId`: 412), `unpublish`, `discard`, `delete` (a draft `includeDrafts` omits stays), `create` (a draft; `ifExists` `fail` 409 / `ignore`), `edit` (patches the draft, from `x` if none); others: 400.
