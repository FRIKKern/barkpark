---
'@barkpark/core': patch
---

`imageUrl` no longer passes a stored path that a browser reads as another host. A value such as `/\evil.example/x.jpg`, or one with a tab or newline after the first `/`, used to come back as a relative path. Browsers read a backslash as `/` and drop tabs and newlines, so the image loaded from `evil.example`. Such a value, as `url` or `asset.url`, now gives `null`, like `//evil.example`. Real paths on your own origin still pass through.
