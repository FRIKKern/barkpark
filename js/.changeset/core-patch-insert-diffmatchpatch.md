---
'@barkpark/core': minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({path: patchText})` now send Sanity's `insert` and `diffMatchPatch` ops to `/v1/data/mutate`, in `client.patch()` and inside a transaction, instead of throwing "not implemented in Phase 1A". Paths go as given, so keyed paths such as `items[_key=="a"]` work. A bad shape (another position, an empty path, non-list items, a non-string patch text, a system field, or a second insert in one patch) throws `BarkparkValidationError` before any request.
