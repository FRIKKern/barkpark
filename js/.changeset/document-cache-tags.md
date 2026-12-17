---
"@barkpark/nextjs": patch
---

Cache individual document fetches by published ID so publishing another document of the same type leaves them cached. GROQ and expanded reads can use known sync tags in place of dataset invalidation.
