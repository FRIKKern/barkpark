---
'create-barkpark-app': minor
---

`create-barkpark-app` takes `--use-npm`, `--use-pnpm`, `--use-yarn` or `--use-bun` to choose the package manager.

The package manager used to be guessed only from the tool that ran the CLI, so `npx create-barkpark-app` in a pnpm project installed with npm, wrote a `package-lock.json` and printed npm next steps. The chosen flag now wins over the guess for the install and the next steps. Giving two of them exits 1 with one line.
