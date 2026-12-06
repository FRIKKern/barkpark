---
'@barkpark/nextjs': patch
---

`<BarkparkLive />`, `<BarkparkLiveProvider />` and `startLiveSubscription` take optional `type`, `filter` and `listenOptions`, passed on to `client.listen(type, filter, opts)`. A page can now refresh only for its own documents (`<BarkparkLive type="post" />`, or a GROQ `listenOptions={{ query }}`) instead of on every mutation in the dataset. The stream reopens when one of them changes; an equal inline array or object does not reopen it.
