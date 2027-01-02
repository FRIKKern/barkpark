---
'@barkpark/codegen': patch
---

Schemas that share a generated helper name now get a separate document type. For example, `barkparkSlug` becomes `BarkparkSlugDocument` or, if that name is taken, `BarkparkSlugDocument2` and so on. Existing document types keep their names.

When two fields in the same object have the same name, codegen reports the object path and both positions in the original field list.
