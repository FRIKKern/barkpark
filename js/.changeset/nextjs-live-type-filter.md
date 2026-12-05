---
'@barkpark/nextjs': minor
---

`BarkparkLive`, `BarkparkLiveProvider` and `startLiveSubscription` take `type`, `filter` and `listenOptions`, passed to `client.listen(type, filter, listenOptions)`, so a page refreshes only for its own documents, as `SanityLive` does. Before, the stream listened to the whole dataset and every mutation refreshed every page. `listenOptions` takes a GROQ `query`, `ids` and the other listen options. A change to any of them reopens the stream; an inline `filter` or `listenOptions` that is equal by value does not.
