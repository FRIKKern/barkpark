---
'create-barkpark-app': patch
---

Cancelling a prompt now exits with code 130. The CLI rejects an empty `--template` value before creating any files. The printed `cd` command uses `./` for paths starting with `-` or `+`, and the full path when the project is outside the current directory.
