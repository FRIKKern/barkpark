---
'@barkpark/codegen': patch
---

Generated types keep required fields inside objects and list rows, and still compile when a schema is named like a built-in type such as `array`. A schema that takes a name the generated file declares itself, such as `barkparkSlug`, now stops with an error asking for a rename.
