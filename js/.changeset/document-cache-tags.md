---
"@barkpark/nextjs": patch
---

Cache individual document fetches by published ID so publishing another document of the same type leaves them cached. GROQ and expanded reads keep dataset invalidation; supplied sync tags are added on top.
