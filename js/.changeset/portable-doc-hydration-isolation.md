---
'@barkpark/react': patch
---

Tabs work at once while diagrams and recordings load, and a diagram in a closed tab is drawn with its text. A broken diagram no longer stops tabs or later theme changes. Calling `stopMermaidThemeWatch` during hydration now removes the watch before rendering finishes. If a diagram fails, the promise now rejects after the recordings have settled, and a failed repaint after a theme change is no longer an unhandled rejection.
