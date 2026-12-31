---
"@barkpark/core": patch
---

`fetchRaw` now sends a `Blob`, buffer, `URLSearchParams` or stream (a web stream or a Node stream) as given. Previously the client tried to encode these bodies as JSON. Fetch chooses the content type unless you supply one and adds the boundary for multipart forms. Strings are still sent as `application/json` by default. A stream is sent once, because a retry could send an incomplete body.

A content type you write yourself is now always kept, also for `FormData`. Only `multipart/form-data` is replaced, because fetch must add the boundary. If you send a form with `Content-Type: application/json`, that header now reaches the server, so remove it. Before, the client removed it when it was spelled exactly `Content-Type`.

For `fetchRaw`, an `onBeforeRequest` hook no longer sees the default `Content-Type`, because it is chosen after the hook has run. A type the hook sets is kept. Deleting `Content-Type` in the hook does not remove the `application/json` default for a string or an empty body.
