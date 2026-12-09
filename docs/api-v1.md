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

`result` plus `schemaHash`, `etag` (doc `_rev`, usable as `ifMatch`), `ms` (int), `syncTags` (ISR tags, e.g. `bp:ds:production:type:post`). The HTTP `ETag` folds in `schemaHash` and allows 304 on anonymous reads without `fields`/`expand`/`resolve`/`count`.

**Read-envelope `syncTags` are metadata-only here** (webhook `sync_tags` are not; pin: `js/packages/core/tests/synctags-read-envelope-pin.test.ts`).

`result` for queries (§4): `{count, offset, limit, perspective, hasMore, documents:[...]}` (+`nextOffset` when more); a doc (§5): the envelope.

**Document envelope keys** (`result`, or each `result.documents[]`): `_id` full id, `drafts.` prefix when draft · `_type` schema name · `_rev` 32-char hex, new per write · `_draft` bool · `_publishedId` `_id` minus `drafts.` · `_createdAt`/`_updatedAt` ISO 8601 UTC `Z` (all strings but `_draft`).

Other keys = stored content + `title`; user fields shadowing reserved keys drop on write.

## 4. `GET /w/:ws/p/:proj/v1/data/query/:dataset/:type` [public]

List documents. Private schemas return 404. See §2 for tenancy.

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

`count` is the page size. Use `hasMore` to tell whether more rows exist.

Use REST `filter[status]=published` for lifecycle. All accepted REST `status` operators, including `neqOrMissing`, read that column. For authored status use GROQ (§4a), for example `*[_type == "order" && status == "in_stock"]`.

## 4a. `GET|POST /w/:ws/p/:proj/v{apiVersion}/data/query/:dataset` [token]

GROQ as Sanity's query API (client `apiHost`: `/w/…/p/…`): [contract](contracts/groq-query.md). `…/data/export/:dataset`: Sanity NDJSON export, raw, redacted; `?types=a,b` (≤50).

## 5. `GET /w/:ws/p/:proj/v1/data/doc/:dataset/:type/:doc_id` [public]

One document; 404 if missing or schema `"private"`. Takes `?fields=`/`?expand=` (§5a) and `?perspective=` (§4); `drafts` prefers the `drafts.` twin, else published, and `raw` prefers the exact id, else the twin; a bare `_publishedId` reaches an unpublished doc under both.

**Read-after-write is immediate** (`cache-control: max-age=0, private, must-revalidate`; ETags include `_id:_rev`). Writes to `drafts.<id>` appear under `?perspective=drafts`, or `raw` without a published row; `published` and `bp task get` read the exact ID.

### 5a. Reference Expansion

`?expand=true` (or `?expand=author,category`) inlines reference fields with the referenced doc — single refs and `arrayOf`-of-reference lists, values plain ids or `{_ref: id}`. **Depth 1** only; nested and missing refs stay raw (expanded = map, raw = string). A non-reference field → 400.

### 5b/5c. Graph reads + history [token]

`/v1/data/{backlinks,related,tags,counts,history,revision}`: [doc](contracts/document-graph-and-history.md). [Sanity history](contracts/sanity-history.md).

## 6. `POST /w/:ws/p/:proj/v1/data/mutate/:dataset` [token]

`{"mutations":[…]}` is atomic. `"dryRun":true` returns `results` and rolls back. `"restore":true` skips initial values and derived titles. Both flags require booleans (400). `visibility` of `async`/`deferred` answers at commit, edges follow. Unknown keys warn (`mutate.unknown_key`).

**Write gate.** Tenancy first (§2), then `write` (read-only → 403). A flat request with a workspace-less token infers its sole workspace into `resolvedScope`, else 422 `workspace_scope_required`.

**`Idempotency-Key`** (optional; chat send too): exact repeat replays, else `422 idempotency_key_reused`; concurrent `409 idempotency_key_in_use`. Per token, 24h.

### Mutation kinds

**`deleteExactDraft`** — `{"id":"drafts.<id>","type","ifRevisionID"}`. Deletes only that draft and keeps history. Missing → 404, stale → 412. Reconcile lost replies. Never retry.

**`create`** — new draft (`conflict` if one exists): `{"create":{"_type":"post","_id":"my-post","title":"New Post"}}`.

**`createOrReplace`** upserts the draft. **`createIfNotExists`** returns `operation: "noop"` if either row exists (`drafts.<id>` checks only the draft). Both take the `create` shape.

**Direct publish** — `{"createOrReplace":{…},"publish":true}` runs publish gates, writes `<id>` once (one revision, event, audit row) and deletes drafts. `ifRevisionID` checks `<id>`. Task, paper and system types → 422.

**`replace`** overwrites a draft (`not_found` if absent). Honors `ifRevisionID`. Same shape (`doc_id` aliases `_id`).

On a published task, `create`/`createOrReplace` fork a draft and warn (`create.forked_published`). A live claim blocks the fork (422 `validation_failed`). `patch` updates the published row.

**`patch`** — `{"patch":{"id":"drafts.my-post","type":"post","set":{…},"ifRevisionID":"<rev>"}}` merges `set`. `ifRevisionID`: mismatch → `412` (`ifMatch` alias; a 1-mutation batch inherits `If-Match`). Composes `setIfMissing`/`unset`/`inc`/`dec`/`append`/`prepend`/`insert`; system keys protected. Declared `status` is content. `title` promoted. Keys with `.`/`[` are paths: `seo.metaTitle`, `body[_key=="b1"].text`, `tags[-1]` (unmatched → no-op + `patch.path_unmatched` warning; bad path → 422). `insert: {"after"|"before"|"replace": path, "items": […]}`; one doc's patches serialize.

The next four take `{"<kind>":{"id":"my-post","type":"post"}}`. Missing id/type → 422. `delete`/`patch` can infer type.

- **`publish`** — moves `drafts.<id>` to `<id>`. All explicit publishes check error-level schema rules, URL values, and text in legacy flat number fields. API refusals return 422 `validation_failed` with nested paths in `error.details`.
- **`unpublish`** — deletes `<id>`; keeps `drafts.<id>`, else copies `<id>` there.
- **`discardDraft`** — deletes `drafts.<id>` only.
- **`delete`** — `<id>`: both rows, at either row's rev; `drafts.<id>`: only the draft, at its rev.

Implicit republishes from task patches or dated-route patches follow dataset write validation. Advisory datasets warn. Enforcing datasets reject schema errors. Empty list rows can still block publish.

**Success** — `{"transactionId":"<hex>","results":[{"id":"drafts.my-post","operation":"create","document":{…envelope}}]}`. Optional `warnings:[{code,severity,message}]` include `label_norm` and `schema_validation`.

Searchable text over **1 048 575 bytes** → 422 `searchable_text_too_large` (`details.limit_bytes`/`.field`/`.field_bytes`). JSON over `BARKPARK_MAX_DOCUMENT_BYTES` (default 10 MB) → 413 `document_too_large` (`details.limit_bytes`/`.size_bytes`). `/v1/data` bodies cap at 3× that. `content.dedup_bypass: true` skips duplicate scans.

### 6a. `POST /w/:ws/p/:proj/v1/data/doc/:dataset/:type/:doc_id/ops` [token]

PortableDoc block ops on any document type. Body `{"op":{…},"ifRev":"<_rev>"}` or `"ops":[…]` (atomic, `result.results[]`); `ifRev` required; edits `drafts.<id>` if any. Stale rev → `412`; papers/sessions → `422 invalid_op`; unknown type → `404`. Success: `{result}`.

`…/fields/:field/ops`: `{"ops":[…],"ifRev"}` on one `editor: blocks` field, atomic; `result.rev` = new rev.

## 7. `GET /w/:ws/p/:proj/v{1|apiVersion}/data/listen/:dataset` [token]

SSE: `/w/…/p/…` streams a project, flat a workspace.

**Narrowing:** `?types=a,b`; `?ids=a,b`; `?perspective=published` drops drafts; `filter[f]=v1,v2`: any-of equality on redacted doc; else 400.

**Resuming:** `Last-Event-ID: <int>` (or `?lastEventId=`) replays later events, then live.

First frame: `event: welcome`. `?query=*[…]`: docs matching before/after, with `transition`; `includeResult=false` no result.

**Mutation frame:** `id: <n>`, `event: mutation`, `data`: `eventId` (int, `Last-Event-ID`), `mutation` (kind), `type`, `documentId` (`drafts.` if draft), `rev`/`resultRev` (new), `previousRev` (`null` on create; a published doc's first draft: `update`, its rev), `result` (envelope), `syncTags`, `timestamp`, `visibility`. Opt-ins (`null` >1 MB): `includePreviousRevision=true`: `previous` (redacted); `effectFormat=mendoza` (else 400): `effects` `{apply,revert}`. `: keepalive` at 30 s idle.

**Closes:** slow reader: `event: overloaded`; past 20 streams a credential+address, 100 in all: `event: disconnect`.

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

All errors: `{"error":{"code","message","request_id"}}`; `request_id` = `x-request-id`; `details` on `validation_failed`; optional `hint`. Enforcing draft writes can also return `findings:[{path,message,code,params}]`.

Core: `not_found` 404 · `unauthorized` 401 · `forbidden` 403 · `precondition_failed` 412 (`details.expected`/`.actual`; mutate: `.index`, row `.id`) · `invalid_filter` 400 · `conflict` 409 · `malformed` 400 · `validation_failed` 422 · `bad_request` 400/422 · `internal_error` 500 · `rate_limited` 429 (`Retry-After`).

`halted` 409 · `forbidden_field` 422 · `cors_forbidden`/`csrf_required` 403 · `webhook_not_found`/`event_not_found` 404 · `rev_mismatch`/`paper_exists`/`paper_not_in_scope`/`slug_taken`/`duplicate_task`/`duplicate_of`/`schema_has_documents`/`idempotency_key_in_use` 409 · `unsupported_if_match_for_batch` 400 · `workspace_scope_required`/`private_field_bound`/`searchable_text_too_large` 422/`document_too_large` 413 (§6) · `storage_unavailable` 503/`unsupported_media_type` 422/`payload_too_large` 413. Publish: `workspace_suspended`/`playground_expired` 403 · `quota_exceeded` 402 · `unknown_tag`/`label_spine`/`invalid_paper_structure`/`invalid_epic_paper_quality` 422. BPML create-on-push: `create_wall` 422 (`details` violations) · `slug_mismatch` 422 (body slug ≠ URL) · `paper_rev_unreadable` 422 (`content["rev"]` not an int; absent = 0) · `auth_method_not_allowed` 403 (org `allowed_auth_methods`; NULL = any; `social` ≠ `sso`).

Per endpoint: [api/error-codes.md](api/error-codes.md); source `Errors.known_codes/0`.

## 10. Legacy `/api/*` Routes

Deprecated (404 after the 2026-12-31 sunset; use `/v1`): `GET/POST/DELETE /api/documents/:type[/:id]` (token), `GET /api/schemas` (public). Responses carry `Deprecation`/`Sunset`/`Link`.

## 11. Rate Limiting

Per token or IP, per dataset: **300r/60w**/min, media GETs **3000** apart (`:rate_limits`, `BARKPARK_RATE_LIMIT_READ`/`_WRITE`/`_DELIVERY`). Over → `429`+`Retry-After` (§9); ticket keys per-key (§8a).
