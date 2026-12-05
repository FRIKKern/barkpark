---
'@barkpark/codegen': patch
---

Array rows that are objects now carry `_key?: string`, so `post.sections.map((s) => <S key={s._key} />)` type-checks. An `array`/`arrayOf` of a `composite` gets `_key` sorted in with its members; an array of `reference`, `image` or `object` becomes `BarkparkReference & { _key?: string }`, `BarkparkImage & { _key?: string }` or `{ _key?: string; [k: string]: unknown }`. It is optional because the server keeps a list stored without keys by position. A lone composite field and arrays of scalars are unchanged.
