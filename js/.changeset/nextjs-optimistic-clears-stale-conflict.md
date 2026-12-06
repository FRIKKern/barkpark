---
'@barkpark/nextjs': patch
---

`useOptimisticDocument` clears `conflict` once a later mutation commits, so a resolved conflict no longer sits over saved data.
