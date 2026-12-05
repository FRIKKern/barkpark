---
'@barkpark/nextjs': minor
---

`<BarkparkLive />`, `<BarkparkLiveProvider />` and `startLiveSubscription()` take optional `type`, `filter` and `listenOptions`, passed to `client.listen()`, so a page refreshes only when its own documents change (for example `<BarkparkLive type="post" />`, or a GROQ `query` in `listenOptions`). Before, every mutation in the dataset refreshed every page. A change to these props reopens the stream; an inline filter or options object with the same contents does not.
