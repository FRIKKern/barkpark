---
'@barkpark/core': minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({path: patchText})` now send their ops instead of throwing "not implemented in Phase 1A", from `client.patch()` and inside a transaction's `patch()`. `insert` sends Sanity's `{before|after|replace: path, items}` (keyed paths such as `body[_key=="a"]` pass through as is; one insert per patch, as the server applies one), and `diffMatchPatch` sends `{path: patchText}`, merging repeated calls. A bad shape (an unknown position, an empty path, items that are not a list, a non-string patch text) throws `BarkparkValidationError` before any request.
