---
"@barkpark/core": minor
---

Barkifact files can now be binary. Send `base64` instead of `text` (up to 15 MB); text files may be up to 16 MB. `readFile` returns `BarkifactFileContent`, which carries `text` for UTF-8 text and `base64` for other bytes. New types: `BarkifactBinaryFile`, `BarkifactFileInput` and `BarkifactFileContent`. `read` no longer returns `assetRef`: files stored as assets list their metadata only, and an `entry` over 64 KB is stored as an asset and still returned as text.
