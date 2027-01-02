---
'@barkpark/codegen': patch
---

Run `barkpark generate` again to get `number` for integer and float fields and `string` for date, time, URL, email and Markdown fields. Geopoint fields now use `BarkparkGeopoint`, with numeric latitude (`lat`), longitude (`lng`) and optional altitude (`alt`).

These fields were typed as `unknown` before. After you generate again, TypeScript may report errors in code that treated them as something else.
