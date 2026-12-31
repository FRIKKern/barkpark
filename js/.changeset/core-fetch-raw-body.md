---
"@barkpark/core": patch
---

`fetchRaw` now sends a `Blob`, buffer, `URLSearchParams` or stream (a web stream or a Node stream) as given. Previously the client tried to encode these bodies as JSON. Fetch chooses the content type unless you supply one and adds the boundary for multipart forms. Strings are still sent as `application/json` by default. A stream is sent once, because a retry could send an incomplete body.
