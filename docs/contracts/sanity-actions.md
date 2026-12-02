<!-- doc-tier: agent | canonical-for: sanity-actions-api | budget: 400tok -->
# Sanity's Actions API

`POST /w/:ws/p/:project/v{apiVersion}/data/actions/:dataset` takes `{actions: [...], dryRun?}` from `client.action()` and Studio's document actions. It runs in the `/v1/data/mutate` pipeline: each action becomes one mutation of a single batch, so the request commits whole or writes nothing. The answer is `{transactionId}`; `dryRun: true` runs every check and writes nothing.

| `sanity.action.document.` | Runs as |
|---|---|
| `create` (`publishedId`, `attributes._type`) | `create` of the draft; `ifExists: "ignore"` runs `createIfNotExists` |
| `edit` (`publishedId`, `patch`) | `patch` of the draft, started from the published document when there is none |
| `publish` | `publish`; `ifDraftRevisionId` and `ifPublishedRevisionId` must match, else 412 |
| `unpublish` | `unpublish`; the draft stays, or is made from the published document |
| `discard` (`draftId`) | `discardDraft` |
| `delete` (`publishedId`, `includeDrafts`) | `delete` of both rows; an existing draft not listed is a 409 |

The revision fences are read just before the batch; the mutate door's batch caps and workspace quota count the actions. A `draftId` is always `drafts.<publishedId>`: version and release actions are not supported, and an unknown `actionType` is a 400 carrying Sanity's `statusCode` and `message`. Code: `BarkparkWeb.ActionsController`.
