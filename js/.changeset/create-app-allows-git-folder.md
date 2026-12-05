---
'create-barkpark-app': patch
---

create-barkpark-app now scaffolds into a folder that holds only harmless entries: `.git`, `.DS_Store`, `Thumbs.db`, `.idea`, `.vscode`, `.gitattributes` or `LICENSE`. So `git init my-site && npx create-barkpark-app my-site`, or a folder made in Finder, no longer stops with "not empty". Those entries are the user's: a template never writes over them, and the cleanup after a failed scaffold leaves them in place.
