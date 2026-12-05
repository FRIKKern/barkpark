---
'@barkpark/nextjs': minor
---

`BarkparkLive`, `BarkparkLiveProvider` and `startLiveSubscription` take `type`, `filter` and `listenOptions` and pass them to `client.listen()`, as `SanityLive` refreshes only for a page's own content. `<BarkparkLive type="post" />` now refreshes only when a post changes; before, every mutation in the dataset refreshed every page. `listenOptions` carries the rest of core's listen options, such as a GROQ `query` with `params`, or `ids`. Changing the scope reopens the stream; an inline `filter` or `listenOptions` with the same contents does not.
