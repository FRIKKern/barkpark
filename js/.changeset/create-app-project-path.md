---
'create-barkpark-app': patch
---

`create-barkpark-app apps/my-site` now creates the project in `apps/my-site` and uses `my-site` as its name. The CLI also respects absolute paths and paths entered at the prompt.

The CLI keeps the space in `apps/ _site` and names the package `site`. It also checks for reserved package names after shortening long names.

The project title in `barkpark.config.ts` is now a valid string when the directory name contains a single quote, a backslash or a line break.
