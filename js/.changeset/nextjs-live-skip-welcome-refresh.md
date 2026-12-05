---
"@barkpark/nextjs": patch
---

`<BarkparkLive />` no longer calls `router.refresh()` on the welcome frame the listen stream sends on each connect. Only a mutation event refreshes the page, so a page load or a reconnect on an idle dataset costs no extra server render. The welcome frame still counts as a sign of life for the dev-only "no SSE event" warning.
