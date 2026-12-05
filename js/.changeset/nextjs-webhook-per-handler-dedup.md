---
'@barkpark/nextjs': patch
---

`createWebhookHandler`: each handler now keeps its own delivery-id dedup memory. Barkpark sends the event id as the delivery id, so two webhook routes in one Next.js app receive the same id for one event; the memory was shared across the module, so the second route answered `{ deduped: true }` and its `onMutation` never ran. A repeat delivery to the same route is still deduped. An empty `x-barkpark-delivery-id` header now counts as no id (it falls back to the body's `deliveryId`, like an absent header) instead of deduping every empty-header delivery after the first. The test-only `__resetDedupForTests` export is gone; a fresh handler starts with empty memory.
