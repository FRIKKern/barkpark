---
"@barkpark/core": minor
"@barkpark/react": patch
---

Build on-demand image URLs with `imageUrl` using `width`, `height`, `fit`, `format`, and `quality`. The builder uses a stored Sanity crop and hotspot to keep the same framing across responsive widths. Named presets still take precedence when supplied.

Reduce repeated code in the image component and document renderers to offset the cost of re-exporting the full image URL builder from React.
