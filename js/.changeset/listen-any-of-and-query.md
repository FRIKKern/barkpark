---
"@barkpark/core": minor
---

`listen()` takes an `in` filter (`{ field, op: 'in', value: [...] }`, sent as `filter[field]=a,b`; an empty list or a value holding a comma is refused before the request) and the options `query`, `params` and `includeResult: false`, which the listen route already reads. Under a `query`, each mutation event carries `transition`: `appear`, `update` or `disappear`. Ops other than `eq` and `in` still throw.
