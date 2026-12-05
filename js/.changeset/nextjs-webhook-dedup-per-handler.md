---
'@barkpark/nextjs': patch
---

Webhooks: each `createWebhookHandler` now keeps its own delivery-id dedup memory. Before, the memory was shared by every handler in the app, and the server sends the event id as the delivery id, so when two routes received the same event the second answered `{ deduped: true }` and its `onMutation` never ran. A repeat delivery to the same route is still deduped. An empty `x-barkpark-delivery-id` header now counts as no id (falling back to the body's `deliveryId`), so two deliveries with an empty header both run.
