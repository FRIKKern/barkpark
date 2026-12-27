---
"@barkpark/core": patch
---

`fetchRaw` now sends a `Blob`, buffer, `URLSearchParams` or stream as given. Before, they were sent as `{}`. Fetch chooses the content type unless you supply one. Strings are still sent as `application/json` by default. A stream is sent once, because a retry could send an incomplete body.
