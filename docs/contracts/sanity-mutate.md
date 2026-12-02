<!-- doc-tier: agent | canonical-for: sanity-mutate-api | budget: 500tok -->
# Sanity-shaped writes

`POST /w/:ws/p/:project/v{apiVersion}/data/mutate/:dataset` takes `@sanity/client` writes (`create`, `createOrReplace`, `createIfNotExists`, `patch`, `delete`, transactions, `dryRun`) through the `/v1/data/mutate` pipeline, but writes **exactly the id it names**: bare `x` is the published document, `drafts.x` the draft. `/v1` stays draft-first. No CORS (task-5e59bca0170d8eda).

| On bare `x` | Result | If `drafts.x` exists |
|---|---|---|
| `createOrReplace` | publishes `x` (publish gates run) | 409, the draft stays |
| `create` | publishes `x`; 409 if `x` exists | 409 |
| `createIfNotExists` | publishes `x`; noop if `x` exists | 409 |
| `patch` | patches published `x`; 404 if missing | 409 |
| `delete` | deletes `x`; a missing id is a noop, no result row | unpublishes `x`, the draft stays |

On `/v1`, `delete` with `ifExists: true` is the same noop; without it the 404 rolls the batch back. No write discards a draft the client did not name. `patch` and `delete` may omit `type`. `patch` takes `diffMatchPatch` (UTF-8 offsets as hints, fuzzy match as @sanity/diff-match-patch, a stale hunk skipped, so concurrent typing merges; `Content.DiffMatchPatch`); past 32 KiB, 100 hunks or 20,000 UTF-16 units, or unparsable: 422. Under `fence: "fields"` its paths merge. Answer: `{transactionId, results: [{id, operation, document}]}`; the client's `transactionId` is ignored.

**Actions** (`client.action()`): `POST …/v{apiVersion}/data/actions/:dataset` maps each `sanity.action.document.*` onto the mutations above in one transaction: `create` (`drafts.<publishedId>`; `ifExists` `fail` or `ignore`), `publish` (`ifDraftRevisionId`, `ifPublishedRevisionId`: 412, read before the batch), `unpublish`, `discard`, `delete` (`includeDrafts`), `edit` (`patch` on `draftId`). Answer `{transactionId}`; any other type (versions, releases) is 400 `validationError`.
