<!-- doc-tier: agent | canonical-for: webhook-realtime-wire-contract | budget: 800tok -->
# Webhook realtime — wire contract

Wire facts: `Webhooks.Dispatcher` → `@barkpark/nextjs` `createWebhookHandler`. Setup: `docs/ops/realtime-webhook-setup.md`.

## HMAC signing

Header: `t=<unix>,v1=<hex>` where `<hex> = HMAC_SHA256(secret, "<timestamp>.<rawBody>")`,
hex lowercase. Hash the body **as received**, never re-serialized.

## Headers — dispatcher ↔ handler

| Side | Headers |
|---|---|
| Dispatcher sends (`attempt/5`) | `x-barkpark-signature: t=<unix>,v1=<hex>` (combined) · `x-barkpark-delivery-id: <mutation_events.id>` · legacy `x-barkpark-timestamp` + `x-barkpark-event-id` also sent |
| SDK handler expects (`createWebhookHandler`) | `x-barkpark-signature: t=<unix>,v1=<hex>` (combined) · `x-barkpark-delivery-id: <id>` (optional; else `payload.deliveryId`) |

`verify_signature/4` also parses the legacy split form.

## Freshness

±300 s (handler `DEFAULT_TOLERANCE_S = 300`; override via `toleranceSeconds`).
Outside it → `401 {"error":"stale"}`.

## Secret rotation — `previousSecret`

`createWebhookHandler({secret, previousSecret?})` accepts either (constant-time); `verify_signature/4` checks primary + unexpired previous.

## Canonical tag scheme

Three tags per touched doc: `bp:ds:<dataset>:{_all|doc:<id>|type:<type>}` —
`_all` = any dataset read, `doc:<id>` = one published id, `type:<type>` = `_type` filter.
Same suffixes under scoped prefix `bp:ws:<ws>:p:<project>:ds:<dataset>`;
flat `bp:ds:*` kept for back-compat; unscoped mutations resolve
`<ws>`/`<project>` to `default` (`build_payload/6` via `Tenancy.resolve_scope_slugs/2`).
Dispatcher `sync_tags` + SSE `syncTags` carry only `doc:` + `type:` (scoped + flat) — **no `:_all`**;
handler rebuilds `_all` from payload and augments `doc:`/`type:` from
`dataset`/`doc_id`/`type` — additive, Set-deduped; when `sync_tags` absent,
field-derived tags alone. All six document events
(`create update publish unpublish discardDraft delete`) invalidate all three.

## Handler responses / retries

Handler: `200 {ok:true}` · `200 {deduped:true}` (delivery-id LRU, 512 ids) ·
`401 bad_signature|stale` · `400 bad_request` · `500 handler_failed` · GET → `405`.
Dispatcher: jittered backoff (base `[1s,5s,30s,60s,120s×4]`, cap 180s), 9
attempts, ≥ ~4.8 min per delivery; retries
5xx/transport + transient 4xx `429/408/425` (honors `Retry-After`), other 4xx
terminal; dedup `UNIQUE(endpoint_id,event_id)`. Media mirrors the classification.

## Media events

`media.{uploaded,processed,processing_failed,deleted,updated}` reach config
`:media_webhooks` endpoints and dataset webhooks naming them in `events` (empty
= documents only), scoped + signed like documents. `media.updated` (metadata
PATCH) adds `changed_keys`; forced `media.deleted` adds `forced: true` +
`referencedByCount`.

## Code anchors

- `api/lib/barkpark/webhooks/dispatcher.ex` — `sign_payload/3`, `verify_signature/4`, `build_payload/6`, `attempt/5`, `@default_retry_delays_ms`
- `js/packages/nextjs/src/webhook/index.ts` — `createWebhookHandler`, `parseSignatureHeader`, `DEFAULT_TOLERANCE_S`, `SIG_HEADER`, `DELIVERY_HEADER`
