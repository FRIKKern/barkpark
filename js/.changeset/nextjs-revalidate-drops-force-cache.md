---
'@barkpark/nextjs': patch
---

`barkparkFetch` with `revalidate` set no longer also sends `cache: 'force-cache'`. Next accepts only one of the two, warned on every such call and dropped one; a published read now sends `next.revalidate` alone when the caller sets it, and keeps `force-cache` when it does not. Draft reads still send `no-store`.
