---
'@barkpark/core': minor
---

`patch.insert(at, path, items)` and `patch.diffMatchPatch({path: patchText})` now reach the server, in `client.patch()` and inside a transaction, instead of throwing. Insert takes `before`, `after` or `replace` and any path the server reads, keyed ones such as `items[_key=="a"]` included; a bad shape throws `BarkparkValidationError` before any request.
