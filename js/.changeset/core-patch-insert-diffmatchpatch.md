---
'@barkpark/core': minor
---

`patch().insert(at, selector, items)` and `patch().diffMatchPatch({path: patchText})` now reach the server instead of throwing "not implemented". `insert` sends Sanity's positional insert (`{before|after|replace: path, items}`, one per patch; keyed paths such as `body[_key=="a"]` are sent as written) and `diffMatchPatch` sends `patch_toText` strings per path. Both work in `client.patch()` and inside a transaction's patch, and a bad shape (an `at` other than before/after/replace, non-array items, a non-string patch, an empty path or a system field) throws `BarkparkValidationError` before any request. The bundle caps grow by about 0.25 kB for this.
