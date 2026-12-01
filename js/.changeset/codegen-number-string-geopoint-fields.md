---
'@barkpark/codegen': patch
---

Generated types now emit `number` for `integer` and `float` fields, `string` for `date`, `time`, `url`, `email` and `markdown` fields, and a new self-declared `BarkparkGeopoint` (`lat`, `lng`, optional `alt`) for `geopoint` fields, instead of `unknown`. Widening `unknown` to these types is non-breaking: existing narrowing and casts still compile.
