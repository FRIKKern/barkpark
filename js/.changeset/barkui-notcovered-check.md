---
'@barkpark/barkui': patch
---

Every `notCovered` row in a BarkUI part now names something the part's element has in UI SDK (an element, attribute, attribute value, property, event, or `data-*` hook) or sets `"case": true`. Discovery refuses any row that names neither, the showroom prints case rows as plain text marked `(case)` instead of code, and `docs/PARTS.md` states in one line that case rows cannot be checked by machine.
