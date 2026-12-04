---
'@barkpark/react': patch
---

PortableText: a deeper list item of another type now nests inside its parent item, as `@portabletext/toolkit` does. A numbered level-2 item under a bullet renders `ul > li > ol`; before, it closed the bullet list and opened a separate top-level `<ol>`. A level-1 item of another type still starts a sibling list. A list type other than `bullet`/`number` (for example `checklist`) with no `components.list` entry now renders as `<ul>` and is reported to `onMissingComponent`, instead of a silent `<ol>`. `components.list` and `components.listItem` accept any list type as key.

The PortableText size caps (root import, subpath, PortableDoc client, RSC server) each rise by 0.1 kB for the extra grouping code.
