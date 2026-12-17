<!-- doc-tier: agent | canonical-for: http-api-v1-contract | budget: 3500tok -->
# Barkpark HTTP API — v1 Reference

## 1. Overview

Frozen `/v1`: breaking changes need `/v2`; additive stay in v1.

**JS/TS:** `@barkpark/core`, `@barkpark/nextjs`; [SDK guide](cards/js-sdk.md).

## 1a. Workspace → Project → Dataset hierarchy

A **Workspace** is the token-bound tenant of **Projects**, **Datasets**, **Documents** (§3). Canonical paths start `/w/:workspace_slug/p/:project_slug/v1/data/...`.

**Flat alias.** Unprefixed `/v1/*` resolves to `Default`/`Default`. A scoped twin answers `Deprecation: true` + `rel="successor-version"` `Link`; no `Sunset`.

## 2. Base URL & Authentication

Base URL: `http://<host>:4000`. Private: `Authorization: Bearer <token>`. Dev: `barkpark-dev-token` (all perms, `Default`). CORS: schema `cors_origins` + defaults + Cloud origins.

**Tenancy.** Path workspace/project are authoritative and must match the token: unknown → `404`, non-member → `403`. Binding/write gates: `docs/auth.md`.

Markers: **[public]** = no token (schema visibility) · **[token]** = any · **[admin]** = admin.

**Discovery.** OpenAPI 3.1: `GET /v1/openapi.json` (public).

## 3. Document Envelope

Document reads and writes echo `X-BP-Contract` (default `0.1`, also for empty). `0.2` adds `_fieldRevs` mapping visible top-level fields to their last change revision. Unset removes the key. Public reads and exports omit the map.

Reads return `result`, `schemaHash`, `etag` (doc `_rev` for `ifMatch`), `ms` (int) and `syncTags` (ISR, e.g. `bp:ds:production:type:post`). HTTP `ETag` includes `schemaHash`. Anonymous reads without `fields`/`expand`/`resolve`/`count` support 304.

Single reads tag the published document ID. Lists also tag the type so changes to membership refresh the page. Expanded reads tag the referenced IDs, including unresolved targets. Read `syncTags` are metadata-only here, unlike webhook `sync_tags` (`js/packages/core/tests/synctags-read-envelope-pin.test.ts`).

Query `result` is `{count,offset,limit,perspective,hasMore,documents:[...]}` plus `nextOffset` when more.

Document `result` or each `documents[]` has `_id` (`drafts.` prefix for drafts), `_type` (schema), `_rev` (32 hex, new per write), `_draft` (bool), `_publishedId` (unprefixed id), `_createdAt`/`_updatedAt` (ISO 8601 UTC `Z`), content and `title`. Writes drop reserved content keys.

## 4. `GET /w/:ws/p/:proj/v1/data/query/:dataset/:type` [public]

Private schemas return 404 (§2).

| Param | Default | Notes |
|---|---|---|
| `perspective` | `published` | `published\|drafts\|raw`; unsupported → 400; tokenless pinned `published` |
| `limit` | `100` | Int 1–1000, clamped; non-integer → 400 |
| `offset` | `0` | Int, clamped; non-integer → 400 |
| `fields` | — | CSV content-field projection (`title,slug`); system fields kept |
| `order` | `_updatedAt:desc` | `<field>:asc\|desc`, comma-join secondaries |
| `count` | `false` | `true` adds `result.total` |
| `filter[<field>]` | — | Exact match: `filter[title]=Alpha` |
| `filter[<field>][<op>]` | — | `eq` `neq` `in` `nin` `nbetween` (`A,B`) `has` `nhas` `hasStrong` (`tag:min`) `contains` `notContains` `startsWith` `endsWith` `gt` `gte` `lt` `lte` `is` (`null`/`notnull`) `count{Eq,Neq,Gt,Gte,Lt,Lte}` `neqOrMissing`. `neq`/`nin`/`nbetween` drop NULL; `neqOrMissing` keeps it (`!=`). `filter[_references]=<id>`: refs `id` |
| `filter[]` (repeated) | — | `filter[]=status=published&filter[]=price>10`. Clauses AND. For OR use `filter[$or][i][f][op]` (≤16 branches). Duplicate field+op or invalid clause → 400 (use `in` for multiple values). |
| `expand` | — | `true` (all refs) \| `field1,field2` (named refs, §5a) |

`count` is the page size; `hasMore` tells if more rows exist.

Use REST `filter[status]=published` for lifecycle. All REST `status` operators, including `neqOrMissing`, read that column. For authored status use GROQ (§4a), for example `*[_type == "order" && status == "in_stock"]`.

## 4a. `GET|POST /w/:ws/p/:proj/v{apiVersion}/data/query/:dataset` [token]

GROQ as Sanity's query API (client `apiHost`: `/w/…/p/…`): [contract](contracts/groq-query.md). `…/data/export/:dataset`: Sanity NDJSON export, raw, redacted; `?types=a,b` (≤50).

## 5. `GET /w/:ws/p/:proj/v1/data/doc/:dataset/:type/:doc_id` [public]

404 if missing or private. Supports `fields`, `expand` (§5a), `perspective` (§4). `drafts` prefers the draft, `raw` the exact ID. Both fall back to the twin. `published` and `bp task get` read the exact ID.

Reads reflect writes immediately (`cache-control: max-age=0, private, must-revalidate`, ETags include `_id:_rev`).

### 5a. Reference Expansion

`?expand=true` (or `?expand=author,category`) inlines reference fields with the referenced doc — single refs and `arrayOf`-of-reference lists, values plain ids or `{_ref: id}`. **Depth 1** only; nested and missing refs stay raw (expanded = map, raw = string). A non-reference field → 400.

### 5b/5c. Graph reads + history [token]

`/v1/data/{backlinks,related,tags,counts,history,revision}`: [doc](contracts/document-graph-and-history.md). [Sanity history](contracts/sanity-history.md).

## 6. `POST /w/:ws/p/:proj/v1/data/mutate/:dataset` [token]

`{"mutations":[…]}` is atomic. `dryRun:true` returns results and rolls back. `restore:true` skips defaults and derived titles. Non-booleans → 400. `visibility:async|deferred` responds at commit, before edges. Unknown keys warn (`mutate.unknown_key`).

**Write gate.** Tenancy (§2), then `write` (403). Flat workspace-less tokens infer their sole workspace (`resolvedScope`) or get 422 `workspace_scope_required`.

`Idempotency-Key` (also chat) replays identical requests, including contract, for 24h per token (§9).

### Mutation kinds

**`deleteExactDraft`** takes `id`, `type` and `ifRevisionID`. Deletes only `drafts.<id>`, keeps history. Missing → 404, stale → 412. Reconcile lost replies. Never retry.

**`create`** writes a draft (`conflict` if present). `{"create":{"_type":"post","_id":"my-post","title":"New Post"}}`

**`createOrReplace`** upserts a draft. **`createIfNotExists`** returns `operation: "noop"` if either row exists (`drafts.<id>` checks only the draft). Both take `create` attributes.

**Direct publish** (`{"createOrReplace":{…},"publish":true}`) writes `<id>` once (revision, event, audit row) and deletes the draft. `ifRevisionID` checks `<id>`. Task, paper and system types get 422.

**`replace`** overwrites a draft (`not_found` if absent). Takes `create` attributes (`doc_id` aliases `_id`) and honors `ifRevisionID`.

On published tasks, `create`/`createOrReplace` fork a draft (`create.forked_published`). Live claims block forks (422 `validation_failed`). `patch` writes the published row.

**`patch`** merges `set` (`{"patch":{"id":"drafts.my-post","type":"post",…}}`) and composes `setIfMissing/unset/inc/dec/append/prepend/insert`. Stale `ifRevisionID` (`ifMatch` alias) gives 412. Single mutations inherit `If-Match`. It protects system keys, keeps declared `status` as content and promotes `title`. Paths include `seo.metaTitle`, `body[_key=="b1"].text`, `tags[-1]` (unmatched → `patch.path_unmatched` noop, malformed → 422). `insert` takes `{"after"|"before"|"replace":path,"items":[…]}`. Patches serialize per doc.

These take `id` and `type` (missing → 422). `delete` and `patch` can infer `type`.

- **`publish`** moves `drafts.<id>` to `<id>`.
- **`unpublish`** deletes `<id>` and keeps or creates `drafts.<id>`.
- **`discardDraft`** deletes only `drafts.<id>`.
- **`delete`** removes both rows for `<id>` (either rev) or just the draft for `drafts.<id>` (its rev).

**Publish validation.** Mutate (flat/scoped) and [Sanity data/mutate](contracts/sanity-mutate.md) check error-level rules and fields on explicit publishes. The alias also checks bare-ID `create`, `createOrReplace` and new `createIfNotExists`. Sanity data/actions checks each publish.

URL fields reject /about, #top, www.example.com, `mailto:` and `tel:`. Legacy flat numbers reject strings like `"42"`. Both allow `""` and `null` when optional. 422 `validation_failed` lists paths in `error.details`.

Patch republishes use dataset validation (advisory warns, enforcing rejects). Empty list rows can block publish.

**Success** `{"transactionId":"<hex>","results":[{"id":"drafts.my-post","operation":"create","document":{…}}]}`. Optional `warnings:[{code,severity,message}]`.

Searchable text over **1 048 575 bytes** → 422 `searchable_text_too_large` (`details.limit_bytes`/`.field`/`.field_bytes`). JSON over `BARKPARK_MAX_DOCUMENT_BYTES` (default 10 MB) → 413 `document_too_large` (`details.limit_bytes`/`.size_bytes`). `/v1/data` caps bodies at 3× that. `content.dedup_bypass:true` skips duplicate scans.

### 6a. `POST /w/:ws/p/:proj/v1/data/doc/:dataset/:type/:doc_id/ops` [token]

PortableDoc prefers `drafts.<id>`. `{"op":{…},"ifRev":"<_rev>"}` → `{result}` or atomic `ops` with `ifRev` (`result.results[]`). Stale → 412, papers/sessions → 422 `invalid_op`, unknown type → 404.

`…/fields/:field/ops`: `{"ops":[…],"ifRev"}` on one `editor: blocks` field, atomic; `result.rev` = new rev.

### 6b. [`/w/:ws/p/:proj/v1/data/proposals/:dataset/:type`](../api/lib/barkpark_web/controllers/proposal_controller.ex)

## 7. `GET /w/:ws/p/:proj/v{1|apiVersion}/data/listen/:dataset` [token]

SSE: `/w/…/p/…` streams a project, flat a workspace.

**Narrowing:** `?types=a,b`; `?ids=a,b`; `?perspective=published` drops drafts; `filter[f]=v1,v2`: any-of equality on redacted doc; else 400.

**Order** ([frames](contracts/listen-stream.md)): `welcome` (`eventLogId`: the log), replay after `Last-Event-ID: <int>`/`?lastEventId=`, one `replay-finished` (`lastEventId`: resume here), live.

`?query=*[…]`: docs matching before/after, with `transition`; `includeResult=false` no result.

**Mutation frame:** `id: <n>`, `event: mutation`, `data`: `eventId` (int, `Last-Event-ID`), `mutation` (kind), `type`, `documentId` (`drafts.` if draft), `rev`/`resultRev` (new), `previousRev` (`null` on create; a published doc's first draft: `update`, its rev), `result` (envelope), `syncTags`, `timestamp`, `visibility`, `mutations` (Sanity's write; `includeMutations=false`: none). Opt-ins (`null` >1 MB): `includePreviousRevision=true`: `previous` (redacted); `effectFormat=mendoza` (else 400): `effects` `{apply,revert}`. Keepalive, closes: [frames](contracts/listen-stream.md).

**Chat stream** (`GET /v1/chat/sessions/:id/events` [admin]) never sheds; adds `event: workflow` (live summary, unreplayable, no `id:`).

## 8. Schema endpoints [admin]

Flat: global `admin`. Scoped reads: member API token or seated login bearer; no grant/share-only sessions. Writes: `owner`/`admin`. `P=/w/:ws/p/:proj`; schema: `{name,title,icon,visibility,fields:[...]}`.

- `GET P/v1/schemas/:dataset` → `{"_schemaVersion":1,"schemas":[<schema>,...]}`
- `GET P/v1/schemas/:dataset/:name` → `{"_schemaVersion":1,"schema":<schema>}`
- `POST P/v1/schemas/:dataset` — upsert → 201 + schema.
- `DELETE P/v1/schemas/:dataset/:name` → `{"deleted":"post"}`

## 8a. Plugin HTTP — Tickets `/v1/tickets`, Sheets, Bulldocs papers

[Contract](contracts/plugin-http-api.md): ticket keys and limits, Sheets and paper ops, create-only `/papers/:slug/create`.

## 8c. CycleFleet — `/w/:ws/p/:proj/v1/cycles/:epic_id/:wave_id` [token]

Immutable Epic/Legendary ledger; scoped routes canonical, flat = projectless legacy aliases. [Contract](contracts/cycle-fleet.md).

## 8d. Media — assets, `/v1/media/*` lists, image transforms

[Envelope](contracts/media-http-envelope.md). `/media/files/<path>?w=…`: [transforms](media/IMAGE-TRANSFORMS.md). `GET /v1/i18n/paper_canvas`: [contract](contracts/paper-canvas-i18n.md).

## 8f. Prefs `/w/…/p/…/v1/prefs/:dataset/:key` [token]

[Per-account JSON, atomic set and list ops](contracts/user-prefs.md).

## 9. Error Codes

All errors: `{"error":{"code","message","request_id"}}`; `request_id` = `x-request-id`; `details` on `validation_failed`; optional `hint`. Enforcing draft writes may return `findings:[{path,message,code,params}]`.

Core: `not_found` 404 · `unauthorized` 401 · `forbidden` 403 · `precondition_failed` 412 (`details.expected`/`.actual`; mutate: `.index`, row `.id`) · `invalid_contract` 400 (unsupported or repeated `X-BP-Contract`) · `invalid_filter` 400 · `conflict` 409 · `not_acceptable` 406 · `malformed` 400 · `validation_failed` 422 · `field_conflict` 422 (`details.fields`) · `bad_request` 400/422 · `internal_error` 500 · `rate_limited` 429 (`Retry-After`).

`halted` 409 · `forbidden_field` 422 · `cors_forbidden`/`csrf_required` 403 · `webhook_not_found`/`event_not_found` 404 · `rev_mismatch`/`paper_exists`/`paper_not_in_scope`/`slug_taken`/`duplicate_task`/`duplicate_of`/`schema_has_documents` 409 · `idempotency_key_in_use` 409 (in flight) · `idempotency_key_reused` 422 (request changed) · `unsupported_if_match_for_batch` 400 · `workspace_scope_required`/`private_field_bound`/`searchable_text_too_large` 422/`document_too_large` 413 (§6) · `storage_unavailable` 503/`unsupported_media_type` 422/`payload_too_large` 413. Publish: `workspace_suspended`/`playground_expired` 403 · `quota_exceeded` 402 · `unknown_tag`/`label_spine`/`invalid_paper_structure`/`invalid_epic_paper_quality` 422. BPML create-on-push: `create_wall` 422 (`details` violations) · `slug_mismatch` 422 (body slug ≠ URL) · `paper_rev_unreadable` 422 (non-integer `content["rev"]`; default 0) · `auth_method_not_allowed` 403 (org `allowed_auth_methods`; NULL = any; `social` ≠ `sso`).

Per endpoint: [api/error-codes.md](api/error-codes.md); source `Errors.known_codes/0`.

## 10. Legacy `/api/*` Routes

Deprecated (404 after the 2026-12-31 sunset; use `/v1`): `GET/POST/DELETE /api/documents/:type[/:id]` (token), `GET /api/schemas` (public). Responses carry `Deprecation`/`Sunset`/`Link`.

## 11. Rate Limiting

Per token or IP, per dataset: **300r/60w**/min, media GETs **3000** apart (`:rate_limits`, `BARKPARK_RATE_LIMIT_READ`/`_WRITE`/`_DELIVERY`). Over → `429`+`Retry-After` (§9); ticket keys per-key (§8a).
