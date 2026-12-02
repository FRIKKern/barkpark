---
'@barkpark/core': minor
---

`patch.insert` and `patch.diffMatchPatch` now reach the server instead of throwing "not implemented in Phase 1A". The server has applied Sanity's positional insert and diff-match-patch for a while; the SDK still refused both.

- `insert(at, path, items)` sends `{before|after|replace: path, items}`. The path is sent as written, so keyed paths such as `items[_key=="a"]` keep their key. One insert per patch; a second throws (use a transaction for more).
- `diffMatchPatch({path: patchText})` sends a `patch_toText` string per path. Repeated calls merge.

Both work in `client.patch()` and inside `client.transaction().patch()`. A bad shape (another position, an empty path, non-array items, a non-string patch, a system field) throws `BarkparkValidationError` before any request.
