---
'@barkpark/core': patch
---

Repeated `inc` or `dec` calls on the same field now add up within a patch, including inside transactions. The client sends increments and decrements separately and throws `BarkparkValidationError` if either total is non-finite. A builder keeps its operations after `commit()`, so start a new patch for each commit.
