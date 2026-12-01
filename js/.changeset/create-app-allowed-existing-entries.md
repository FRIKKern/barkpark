---
'create-barkpark-app': patch
---

Scaffold into a folder that holds only harmless entries (`.git`, `.DS_Store`, `Thumbs.db`, `.idea`, `.vscode`, `.gitattributes`, `LICENSE`), so `git init my-site && npx create-barkpark-app my-site` works. A failed scaffold's cleanup leaves those entries in place, and no template writes over them.
