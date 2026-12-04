---
"@barkpark/core": minor
---

`client.listen()` takes an `in` filter (`{ field, op: 'in', value: ['a', 'b'] }`), sent as `filter[field]=a,b`, which the stream reads as "any of"; a listed value holding a comma is refused. New `ListenOptions` `query` and `params` send a GROQ `*[<filter>]` with its `$name` parameters, and events then carry `transition` (`appear`, `update` or `disappear`). `includeResult: false` asks for events without `result`. Ops other than `eq` and `in` still throw.
