---
'@barkpark/nextjs': minor
---

`<BarkparkLive />`, `<BarkparkLiveProvider />` and `startLiveSubscription` take optional `type`, `filter` and `listenOptions`, passed to `client.listen()`, so a page refreshes only when its own documents change instead of on every mutation in the dataset. A change to any of them reopens the stream; an equal inline `filter` or `listenOptions` on re-render does not.
