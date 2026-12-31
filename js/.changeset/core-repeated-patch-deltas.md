---
'@barkpark/core': patch
---

Repeated `inc` or `dec` calls on the same field now add up within a patch, including inside transactions. The client sends increments and decrements separately and throws `BarkparkValidationError` if either total is non-finite.

A builder keeps its operations after `commit()`, so start a new patch for each commit. If you call `inc({ n: 1 })` and then `commit()`, and do both again on the same builder, the first commit adds 1 and the second adds 2. Before, both added 1.

In a transaction, use the builder you get in `tx.patch(id, type, (p) => …)` only inside that function. If you keep it and call it after the function has returned, the call is not sent, and there is no error. Before, such a late call was sometimes sent.

Two error messages for `inc` and `dec` in a transaction now have the same words as outside one.
