---
'@barkpark/react': patch
---

`field-image` shows "No image" for a value that holds words but names no picture (`{"_type":"image","caption":"…"}`). It drew `<img src="#">`.
