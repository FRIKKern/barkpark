---
"@barkpark/core": minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({ path: patchText })` now send Sanity's `insert` and `diffMatchPatch` ops to the server, in `client.patch()` and inside a transaction, instead of throwing. `insert` takes `'before'`, `'after'` or `'replace'` and a path such as `tags[-1]` or `body[_key=="b1"]`, one per patch; `diffMatchPatch` takes a patch string per path. A bad shape throws `BarkparkValidationError` before any request.
