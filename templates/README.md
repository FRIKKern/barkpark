<!-- doc-tier: human -->
# templates/

Starter sites that a new Barkpark project can be spun up from. Some folders
hold a full app; others hold only the Barkpark side (manifest, schemas, seed)
and the app lives elsewhere. The manifest format is in
[`MANIFEST.md`](MANIFEST.md); deploying is in [`DEPLOYING.md`](DEPLOYING.md).

## The 7 templates

| Template | What it is | App code | Who uses it | Main CI gates |
|---|---|---|---|---|
| `search-starter/` | The flagship search finder (Next.js) | here | site provisioner (`api/lib/barkpark/sites/provisioner.ex`) | `search-starter-smoke.yml`, `search-template-gates.yml`, `web-fork-drift.yml` |
| `astro-search-starter/` | The same finder as static Astro files | here | site provisioner | `astro-search-finder-test.yml`, `astro-finder-drift.yml`, `astro-finder-render-smoke.yml` |
| `astro-starter/` | Minimal Astro site | here | site provisioner | `search-template-gates.yml` |
| `next-starter/` | Minimal Next.js site with server rendering | here | site provisioner; `create-barkpark-app` webhook-parity test | (held; see below) |
| `blog-starter/` | Blog: manifest, schemas and seed only | `js/packages/create-barkpark-app/templates/blog-starter` | `create-barkpark-app`, the provisioner catalog, `scripts/export-template-repo.mjs` | Cloud gate (standalone export test) |
| `website-starter/` | Marketing site: manifest, schemas and seed only | `js/packages/create-barkpark-app/templates/website-starter` | same as `blog-starter/` | Cloud gate (standalone export test) |
| `place-directory/` | Places map: a `place` type, seed and `install.sh` | the `web/` app with `NEXT_PUBLIC_FINDER_LANDING=map` | the provisioner catalog (`internal/provisioner/catalog`) | `shell-harnesses.yml` (`install.sh`) |

The provisioner catalog embeds a copy of `blog-starter`, `website-starter`,
`place-directory`, `search-starter` and `astro-search-starter` under
`internal/provisioner/catalog/templates/`. How the blog and website starters
become their own public repositories is in
[`STANDALONE-REPOS.md`](STANDALONE-REPOS.md).

## Root files

| File | What it is |
|---|---|
| `MANIFEST.md`, `barkpark.template.schema.json` | The `barkpark.template.json` format and its JSON schema |
| `DEPLOYING.md` | How to deploy a template |
| `STANDALONE-REPOS.md` | How `template-blog` and `template-website` are exported |
| `VENDOR-STAMP.json` | Which SDK build the starters' `vendor/*.tgz` files came from |

## Notes

- `search-starter/lib` is a fork of `web/lib`; `scripts/check-web-fork-drift.sh`
  guards the differences. `astro-search-starter/src/finder/` is a verbatim copy
  of the search-starter finder; `scripts/check-astro-finder-drift.sh` keeps it identical.
- `next-starter/` is on hold: do not edit it without the repo lead.
