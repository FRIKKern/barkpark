---
'@barkpark/react': patch
---

Connect tabs immediately while diagrams and recordings load. A broken diagram no longer blocks later diagrams or theme changes. Calling `stopMermaidThemeWatch` during hydration now removes the watch before rendering finishes.
