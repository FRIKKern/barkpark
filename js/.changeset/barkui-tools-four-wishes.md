---
"@barkpark/barkui": patch
---

In `barkui-tools.css`, a link drawn as a button has no line under its words, `data-variant="outline"` is a quiet button with an edge, `data-size="touch"` is a button 44px high, and `data-barkui="off"` is a place the look does not reach. A link, `span` or `div` with `data-slot="button"` now also keeps the button's own margin and width, as a `<button>` already did.
