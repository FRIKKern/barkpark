---
"@barkpark/nextjs": minor
---

`<BarkparkLive />`, `<BarkparkLiveProvider />` and `startLiveSubscription` take optional `type`, `filter` and `listenOptions`, passed to `client.listen(type, filter, listenOptions)`. A page can now refresh only for its own documents, for example `<BarkparkLive type="post" />` or a GROQ `query` in `listenOptions`, instead of on every mutation in the dataset. The three are compared by value, so an inline array or object does not reopen the stream on each render; a changed value does.
