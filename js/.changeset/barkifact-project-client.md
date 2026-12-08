---
"@barkpark/core": minor
---

Add `client.barkifacts` to publish, update, read, list, and delete Barkifacts in the configured workspace, project, and dataset. The client also reads individual files, file metadata, and version history. When an update supplies a stale revision, `BarkifactConflictError.live` contains the current receipt.
