<!-- doc-tier: human | canonical-for: template-manifest | budget: 2400tok -->
# `barkpark.template.json` — template manifest spec

A declarative deploy descriptor. A **deploy-button UI** enumerates templates by
reading these files; a **server-side bootstrap job** consumes one to stand up a
Barkpark-backed site with no ad-hoc `install.sh`. It captures, as data, the six
steps `bp vercel quick-setup` performs imperatively today (workspace → schema →
seed → publish → read-token → env/deploy — `internal/cli/vercel_cmd.go`).

- **JSON Schema:** [`barkpark.template.schema.json`](./barkpark.template.schema.json) (draft-07)
- **Go loader/validator:** `internal/template` — `Load([]byte) → *Template`, then `(*Template).Validate()`. This is the executable spec the provisioner (dwb-4) imports.
- **Drift gate:** `internal/template.TestRealManifests` loads + validates every checked-in manifest and asserts its referenced schema/seed paths exist. CI fails on drift.

## Shape

```jsonc
{
  "manifestVersion": "1",            // format version, currently "1"
  "name": "place-directory",         // lowercase kebab slug — the deploy-UI key
  "title": "Place Directory",        // human title
  "description": "A map-backed …",   // one line
  "framework": "nextjs",             // enum: nextjs | astro | phoenix
  "repo": "https://github.com/…",    // optional git URL of the deployable app
  "dataset": "production",           // optional, default "production"
  "demoContent": true,               // optional — ships sample content vs bare scaffold
  "schemas": ["schemas/place.json"], // ≥1 relative paths, applied in order
  "seed": {                          // optional
    "path": "seed-places.json",
    "format": "mutations",           // mutations | ndjson | script  (default mutations)
    "publish": true,                 // publish after seeding
    "publishType": "place"           // REQUIRED when publish+mutations
  },
  "env": [                           // optional — what the provisioner materializes
    { "key": "BARKPARK_TOKEN", "role": "server", "source": "read_token",
      "description": "…" }
  ]
}
```

All relative paths (`schemas[]`, `seed.path`) resolve against the directory the
manifest lives in.

## Fields that carry a contract

**`seed.format`** decides how the seed lands:
- `mutations` — a `{"mutations":[…]}` body POSTed to `/v1/data/mutate`.
  `createOrReplace` writes **DRAFTS**, so publishing is a *separate* mutation
  that needs `{id, type}` — hence `publishType` is **required** when
  `publish:true` on this format. (The place-directory shape.)
- `ndjson` — newline-delimited documents (dataset export/import shape).
- `script` — an executable seed script (e.g. `seeds/seed.ts`) that does its OWN
  create + publish. No `publishType`; the script owns per-document typing. (The
  create-barkpark-app starters, which seed multiple types.)

**`env[].role`** is browser-exposure, not secrecy alone: `server` = server-only
(tokens, API base — never shipped to the browser); `public` = safe to expose (a
Next.js `NEXT_PUBLIC_` value).

**`env[].source`** is the wiring contract with the provisioner — where each
value comes from at bootstrap:

| source | value the provisioner supplies |
|---|---|
| `api_url` | resolved Barkpark API base |
| `read_token` | the minted read-only, workspace-bound token |
| `dataset` / `workspace` / `project` | the chosen slugs |
| `webhook_secret` | a generated HMAC/preview secret |
| `literal` | the baked `value` field (required for this source) |

Env keys follow the **starter convention** (`BARKPARK_API_URL`,
`BARKPARK_TOKEN`, `BARKPARK_SERVER_TOKEN`, `BARKPARK_WORKSPACE`,
`BARKPARK_PROJECT`, `BARKPARK_DATASET`) — the naming dwb-3 unifies across
surfaces.

An optional **`theme`** field (search-template W2) pins a palette for the
deploy: `charple | ember | evergreen | fjord`, the `theme` enum in
`barkpark.template.schema.json` — surfaced at runtime as the `data-bp-theme`
default (a visitor's own picker choice still wins). The iris and neutral
palettes ship too, but are not pinnable from a template: the schema refuses
them.

## Retrofitted manifests

- `templates/place-directory/barkpark.template.json` — JSON schema + mutations seed, publishes `place`.
- `templates/website-starter/` + `templates/blog-starter/` — JSON schema + mutations
  seed variants of the starters, server-bootstrappable (dwb-4): the provisioner's
  embedded catalog (`internal/provisioner/catalog`) applies them post-provision.
- `templates/search-starter/` — the FLAGSHIP (search-template W1/W2): the finder +
  corpus graph + canonical PortableDoc pages as a standalone Next.js node-slot
  app; seeds the reference-rich `entry` corpus so the graph is alive from the
  first deploy. Selectable in the dashboard's create-site dialog and via
  `bp cloud site create --template search-starter`.
- `templates/astro-search-starter/` — the flagship, Astro edition (W3): every
  document statically pre-rendered by the canonical PortableDoc at build, the
  graph corpus baked to `graph.json`, live search browser-direct; deploys on
  the static symlink-swap engine.

Phoenix carries the flagship natively: the public `/finder` LiveView (pure
LiveView per-keystroke search + the shared Canvas2D graph) and the `/papers`
PortableDoc reader ship with every Barkpark instance — no template needed.
- `js/packages/create-barkpark-app/templates/website-starter/barkpark.template.json` — `.ts` schemas + script seed (CLI-scaffold only; a script seed can't run server-side).
- `js/packages/create-barkpark-app/templates/blog-starter/barkpark.template.json` — same, plus a `webhook_secret` env.

## Validation

`Load` rejects unknown fields and trailing data (strict decode). `Validate`
enforces required fields, enum membership, the slug shape, and the
publish-needs-type rule, returning the first violation. Run the gate:

```sh
go test ./internal/template/...
```

`Validate` reads Go's own struct over the manifests EMBEDDED in the provisioner
catalog, so a manifest that never reaches Go — a `create-barkpark-app`
starter's — was unvalidated by anything. The JSON Schema that every manifest
declares with `$schema` gets its reader here:

```sh
node design/template-manifest-contract.test.mjs
```

It finds manifests by a PREDICATE (any file named `barkpark.template.json`,
build output pruned), so a new template or a new mirror root enrols itself, and
it carries the arm that reds when a `create-barkpark-app` starter tree exists
that `AVAILABLE_TEMPLATES` does not name or `cloud/priv/templates` does not
mirror.

## Which choices deserve a preview image

A create-site picker wants a thumbnail per choice, and not every directory under
`templates/` has earned one. `design/preview-inventory.json` is the inventory
that rules on it, and it is the data contract a picker renders against.

- A template is **previewable** exactly when it carries a
  `barkpark.template.json` (so the deploy UI enumerates it at all) *and* that
  manifest sets `demoContent: true` (so there is representative output to
  photograph rather than a bare scaffold).
- Everything else is a **framework scaffold** and stays text-only. Today that is
  `templates/next-starter/` and `templates/astro-starter/`: bare framework
  wiring, no manifest, no seeded content. A thumbnail of an empty page would
  advertise a designed option that does not exist.
- A palette is **pinnable** exactly when it appears in the `theme` enum of
  `barkpark.template.schema.json`. A palette file can ship in `design/themes/`
  without joining that enum, in which case no manifest can select it and a
  picker must not offer it as a preview axis.

Every boolean in the inventory is derived from the tree by
`design/template-theme-contract.test.mjs`; the file carries the **reason**,
which is the half a test cannot write. Coverage is compared as a set, so an
eighth template or a sixth palette reds the gate the day it lands.

The inventory holds no image paths on purpose. Preview bytes must not ride
inside a published starter payload, so where they live is the picker surface's
problem, not the descriptor's.
