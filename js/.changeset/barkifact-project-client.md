---
"@barkpark/core": minor
---

Add `client.barkifacts` to publish, update, read, list, and delete Barkifacts in a workspace and project. The client also reads individual files, file metadata, and version history. When an update supplies a stale revision, `BarkifactConflictError.live` contains the current receipt.
