---
'@barkpark/core': minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({path: patchText})` now reach the server instead of throwing "not implemented". `insert` sends Sanity's `{before|after|replace: path, items}` with the path as written (keyed paths such as `items[_key=="a"]` included), one per patch; `diffMatchPatch` sends `{path: patch_toText}` and merges across calls. Both work in `createPatch`, `client.patch()` and a transaction's patch. A bad shape (an unknown position, an empty path, non-array items, a second insert, a non-object or a non-string patch) throws `BarkparkValidationError` before any request.
