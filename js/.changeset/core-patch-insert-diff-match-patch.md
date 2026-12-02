---
"@barkpark/core": minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({path: patchText})` now send Sanity's positional insert and string patch to the server, on `client.patch()` and inside a transaction. Before, both threw "not implemented in Phase 1A". A bad shape (another position, non-array items, a path that does not start with a field name, a system field, a second insert in one patch, a non-string patch) throws `BarkparkValidationError` before any request.
