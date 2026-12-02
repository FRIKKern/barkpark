---
'@barkpark/core': minor
---

`patch.insert()` and `patch.diffMatchPatch()` now reach the server instead of throwing.

`insert(at, path, items)` sends Sanity's `{before|after|replace: path, items}` and keeps the path as written, so keyed paths such as `items[_key=="a"]` work. `diffMatchPatch({path: patchText})` sends the patch text, which the server merges into the current string. Both work in `client.patch()` and in a transaction's patch. A bad shape (a position other than before, after or replace, non-array `items`, a non-string patch, an empty path, a system field, or a second insert on one patch) throws `BarkparkValidationError` before any request.
