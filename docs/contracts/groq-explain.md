<!-- doc-tier: agent | canonical-for: groq-explain-plan | budget: 400tok -->
# GROQ query plan — `explain=true`

`explain=true` (query string, or `"explain": true` in a POST body) on the [GROQ query API](groq-query.md) adds `explain` to the response, beside `result`: a list with one plan per top-level `*[...]`, in query order. A read inside another read's filter or projection is not listed. Without the flag, or with `explain=false`, the key is absent.

```json
{"filter": "_type == \"book\" && title match \"x\"", "read": "narrowed",
 "sql": ["_type == \"book\""], "memory": ["title match \"x\""]}
```

| Key | Value |
|---|---|
| `filter` | the filter, as GROQ text |
| `read` | `exact`: SQL alone keeps exactly the matches · `narrowed`: SQL narrows, then the whole filter runs in memory · `memory`: SQL narrows nothing |
| `sql` | the `&&` conditions SQL applies (all of them when `exact`) |
| `memory` | the conditions only the in-memory check applies |
| `count` | `count(*[...])` only: `sql` or `scan` (documents read and tested) |
| `slice` | `*[...][a...b]` or `[n]` with bounds ≥ 0, ordered or not, only: `sql` (one read with LIMIT) or `scan`; a negative bound gives a plan without `slice` |

It reads the query, not the data: a closed subquery's value (`_id in *[...]._id`) is taken as strings, and a read planned `exact` may still load documents (a hidden field).

Code: `api/lib/barkpark/groq/explain.ex`, `BarkparkWeb.GroqController`.
