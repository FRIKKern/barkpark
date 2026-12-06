---
'@barkpark/nextjs': minor
---

`BarkparkLive`, `BarkparkLiveProvider` and `startLiveSubscription` take optional `type`, `filter` and `listenOptions` and pass them to `client.listen(type, filter, listenOptions)`, so a page refreshes only for its own content, as `SanityLive` does. Before, `listen()` got no arguments and every mutation in the dataset refreshed every page. The stream is keyed on the JSON of those values, so a re-render with an equal inline filter array or options object keeps the open stream; a changed value reopens it once.
