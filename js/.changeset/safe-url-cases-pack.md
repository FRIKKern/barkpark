---
"@barkpark/react": patch
---

`safeUrl` removes every C0 control, DEL and C1 control (U+0000–U+001F, U+007F–U+009F) before it checks a link, not only tab, LF and CR, so it writes the same href as Barkpark's server renderer for every row of the shared safe-url cases. A link that hid `//evil.example` behind a NUL, vertical tab or C1 control is now refused as `#`, and a kept link loses those characters.
