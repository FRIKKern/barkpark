---
"@barkpark/react": patch
---

Inline marks are drawn from a mark table generated from the block spec (`definitions.marks`) instead of a hand-kept list. Nothing draws differently: every mark and alias renders exactly as before, and an unknown mark still passes through unwrapped.
