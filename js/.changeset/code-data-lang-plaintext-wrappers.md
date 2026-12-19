---
"@barkpark/react": patch
---

A `code` block with a `lang` now renders `data-lang="<lang>"` on its `<pre>`, as the server renderer has since the reader's code highlighting landed. A block without `lang`, or with the retired `language` key, renders byte-identical to before.

`toPlainText` now reads the words inside a block wrapper in an inline run (`{ type: 'paragraph', content: [...] }` among a paragraph's, heading's or list item's inline nodes), as the renderer already did. Before, a wrapped run's words were missing from the plain text, for example an eyebrow `Dispatches` + wrapped ` weekly` read back as `Dispatches`.
