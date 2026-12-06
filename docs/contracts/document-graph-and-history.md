<!-- doc-tier: agent | canonical-for: document-graph-and-history | budget: 650tok -->
# Document graph + history read surfaces

`/v1/data` reads; envelope/auth/errors: [api-v1.md](../api-v1.md) §3/2/9. Flat routes need a token (anonymous: `404`).

Under `/w/:ws/p/:proj`, history, revision, schedules and doc-actions GETs also accept a seated personal bearer (not cookie-, grant- or share-only callers); write gates are unchanged. Personal schedule rows need a readable draft, not just a readable published twin.

## Backlinks — `GET /v1/data/backlinks/:dataset/:id` [token]

Schema refs (draft + published) + plugin edges → `{result:{backlinks:[<docs>],count:N}}`, one card per source; bare ids or `{_ref:id}`. Access rules apply to both; `via_field` is a readable matching field. Public graph: published-only. Many: `/backlinks/:dataset?ids=a,b` (≤100) → `result.byId.<id>`. Counts: `/backlink-counts/:dataset?ids=` (≤100, `?type=`) → `byId.<id>:N`, `source:"schema"`: declared refs, nested, no plugin edges.

Related — `GET /v1/data/related/:dataset/:id` (`?limit=`, ≤50): weighted-tag overlap + backlinks → `{result:{related:[{doc_id,type,title,score,sources,shared_tags}],count:N}}`.

Tags — `GET /v1/data/tags/:dataset` (`?type=`, default `paper,task`): published counts → `{result:{tags:[{tag,counts,total}],count}}`; `/tags/:dataset/:tag` (`?limit` 100, ≤1000; `?offset`) → `result.documents:[{doc_id,type,title,strength,rationale,main_tag_match}]` + `hasMore`, `nextOffset`.

Counts — `GET /v1/data/counts/:dataset` [token]: published-only aggregate → `{ok,dataset,perspective:"published",counts:{<type>:N}}` (not `result`-wrapped). Other `?perspective` → 400 ([api-v1.md](../api-v1.md) §4).

## History [token]

`GET /v1/data/history/:dataset/:type/:doc_id` (`?limit=` default 50, ≤200; `?offset=` floor 0, uncapped; noninteger → 400 `malformed`) → `{revisions:[{id,action,rev,timestamp}],count,limit,offset,has_more,next_offset}`. Order `{inserted_at,id}`; `next_offset` or nil.

`GET revision/:dataset/:id` → `{revision:{rev,…content}}`; id is a revision UUID or a `_rev` hash (null rev: UUID only). `POST revision/:dataset/:id/restore` restores a draft.

Revisions are kept. Deleted payloads in `mutation_events.document` and `webhook_deliveries.payload_snapshot` redact after 90 days (rows kept) with `BARKPARK_DELETED_PAYLOAD_RETENTION=on`. Census: `mix barkpark.deleted_payload_retention`. Cancelled schedules go after 30 days with `BARKPARK_CANCELLED_SCHEDULE_RETENTION=on`; census: `mix barkpark.cancelled_schedules`.

Schema changes: [migration-safety](migration-safety.md).
