<!-- doc-tier: agent | canonical-for: groq-query-api | budget: 1500tok -->
# GROQ query API

Barkpark answers GROQ on Sanity's query API URLs, so a `@sanity/client` or `next-sanity` site keeps its queries. Code: `api/lib/barkpark/groq/`, `BarkparkWeb.GroqController`.

## Endpoint

`GET|POST /w/:workspace_slug/p/:project_slug/v{apiVersion}/data/query/:dataset` [token]

| Input | Form |
|---|---|
| `query` | GROQ text; GET query string or POST body `{"query", "params"}` |
| `$name` | GET only: a JSON-encoded parameter (`$slug="intro"`) |
| `params` | POST only: parameter values, as an object |
| `perspective` | `published` (default; Sanity pre-2025-02-19: `raw`), `drafts` (`previewDrafts` alias), `raw`; a stack (`rX,drafts`) reads as its base; `raw` stacked or a lone other value → 400 |
| `returnQuery` | `false` drops `query` |
| `resultSourceMap` | `true`/`withKeyArraySelector`: Sanity's map, pass-through functions too |
| `explain` | `true` adds `explain`, a [plan](groq-explain.md) per top-level `*[...]` |

Any `apiVersion`. Auth, tenancy, shares: as scoped document reads ([API §2](../api-v1.md)). Share or `public-read` caller: `published`. No token, unshared dataset: 403 (Sanity: 200, empty). POST bills the read bucket. GET > 32,753 bytes: 414.

Response: `{"query", "result", "ms", "syncTags"}`. Documents: system fields, `title` when set, top-level content, field-redacted. `drafts` lays a draft over its published twin (`_id` published, plus `_originalId`); `raw` returns `drafts.<id>` too.

[Writes](sanity-mutate.md). `GET …/v{apiVersion}/data/doc/:dataset/:id[,id…]` (`getDocument(s)`) is `*[_id in ids]` as `raw`: `{"documents", "omitted"}`, a missing id omitted (`existence`).

Errors: Barkpark's envelope plus Sanity's `description`, `statusCode`, `message` and `type`: `queryParseError` (400 `malformed`, plus `query`, `start`, `end`), `queryLimitError` or `queryEvaluationError` (422 `bad_request`), `queryBusyError` (503, `Retry-After`).

## Client configuration

```ts
import {createClient} from '@sanity/client'

const client = createClient({
  projectId: 'barkpark', // any value
  dataset: 'production',
  apiHost: 'https://<host>/w/<workspace>/p/<project>',
  useProjectHostname: false,
  apiVersion: '2025-02-19',
  useCdn: false,
  token: process.env.BARKPARK_READ_TOKEN,
})
```

## Sync tags

`bp:ds:<dataset>:type:<type>` for each type a `*[...]` scanned, `bp:ds:<dataset>:doc:<id>` for each ID lookup (`_id ==`, `_id in`, `->`) whose type was not scanned separately. ID lookups include missing documents and stay narrow when combined with a type filter. Use `bp:ds:<dataset>:_all` for a scan with no `_type` or `_id` filter. [Webhooks](webhook-realtime.md) send them too. Each has an opaque `s1:` twin: `GET …/v{apiVersion}/data/live/events/:dataset` (`live.events()`; token or member, capped as listen, then `goaway`) sends changed docs' twins in `{"tags"}` messages per second; `restart` if `Last-Event-ID` can't resume. Draft mode only: the client sends no token without `includeDrafts`, and anonymous streams await the owner. At most 128 tags: past 64 readable ones, fall back to type tags or `_all` if the types are unknown or exceed the budget.

## Evaluation and limits

Top-level `*[...]` conditions become SQL, `^` included: `_type`, `_id`, a field `==`, `!=`, `<`, `<=`, `>`, `>=` a scalar, `$x in field[].value`, `references()`, `count(field)` vs an integer, `defined()`, `count(field[cond]) > 0` for element `==` and `in`, `!` of `defined()`, `==`, `in` and that count, `match` by word, and an `||` of them. Then the whole filter runs. `count(*[...])` is SQL when its filter has only these, not `match`, `references()` or `title`, and the caller sees every tested field; one with `^` only in `references()` reads the rest once (≤ 1000), else in chunks. A slice (`[n]`, `[a...b]`, bounds ≥ 0) of `*[...]` without `^`, ordered or not, reads only its result, in SQL when `count()` is, else in chunks. `->` and subqueries read in rounds.

| Limit | Default | Config key (`config :barkpark, Barkpark.Groq`) |
|---|---|---|
| Query text | 256 KiB | `:max_query_bytes` |
| Wall time | 10 s | `:timeout_ms` |
| Evaluator heap | 512 MiB | `:max_heap_bytes` |
| Documents one `*[...]` loads | 10 000 | `:max_documents_per_fetch` |
| Stored content one `*[...]` loads | 32 MiB | `:max_bytes_per_fetch` |
| Documents one query loads | 25 000 | `:max_documents_loaded` |
| Encoded result | 10 MiB | `:max_result_bytes` |
| Queries at once | ½ RAM ÷ heap, ≤ 2 per CPU | `:max_concurrent` |
| Slot wait, then 503 | 5 s | `:queue_ms` |

## Moving from Sanity

Supported: GROQ-1 grammar (filters, projections, `...`, `->`, `^`, `@`, slices, `| order()`, `| score()`, `select()`, ranges, `match`, `in`, arithmetic) and functions `coalesce`, `count`, `dateTime`, `defined`, `identity`, `length`, `lower`, `upper`, `now`, `path`, `references`, `round`, `string`, `string::split`, `string::startsWith`, `array::join`, `array::compact`, `array::unique`, `array::intersects`, `math::min|max|sum|avg`, `dateTime::now`, `pt::text`, `text::query`, `sanity::projectId|dataset|versionOf|partOfRelease`, `releases::all`, `documents::get` (own dataset), `geo::latLng|distance|contains|intersects` (caps: 1000 positions/shape; 5M pairs a pass, 1M a listen event), `fn` (400 on a cycle or over 1000 calls expanded), `diff::changedAny|changedOnly` (≤ 100 selector steps), `user::attributes` (null). Sanity's GROQ suite: 7731/7731 (`groq/conformance_test.exs`).

Not yet: other `documents::`, query `delta::`; releases.

`score()` weighs as groq-js; multi-term ranks may vary.

Read compat (declared fields): a bare-id reference answers `->`, `_ref`, `_type`, `_weak`, `references()`; a slug string `.current`; an object-array item `_type` (stored, else `kind`, else member name); a richText body `pt::text()`, and its wikilinks `references()`. `order()` is exact where every type in scope declares the field, else a bare value sorts as missing. An `asset-<id>` or Sanity asset id with no document derefs to a virtual `sanity.imageAsset`/`fileAsset`, listed by a typed filter; a `mediaAsset` gains its keys; full-read.
