---
'@barkpark/nextjs': patch
---

Cache invalidation speaks Next 16 without breaking Next 15. `revalidateBarkpark` now calls `revalidateTag(tag, { expire: 0 })`: Next 16 deprecates the one-argument form, and `{ expire: 0 }` keeps its meaning (the tag expires at once). Next 15 ignores the second argument.

`defineActions` expires its doc and type tags with Next 16's `updateTag` when `next/cache` has it, so a Server Action reads its own write on the next render. Called outside a Server Action, where `updateTag` throws, it falls back to `revalidateTag(tag, { expire: 0 })`. On Next 15, which has no `updateTag`, it calls `revalidateTag(tag, { expire: 0 })` as well.
