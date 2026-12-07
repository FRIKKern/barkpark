---
'@barkpark/nextjs': patch
---

`<BarkparkLive />` keeps refreshing after the browser brings a page back from its back-forward cache. It closed the listen stream on `beforeunload`, which also fires before a page enters that cache, and React does not re-run the effect for a restored page, so after Back the page stayed stale until a full reload. The stream now closes on `pagehide` and opens again on `pageshow` when `persisted` is true.
