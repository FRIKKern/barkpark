<!-- doc-tier: human | canonical-for: hundesteder-app | budget: 700tok -->
# apps/hundesteder

Hundesteder.no: an editorial directory of dog-friendly places in Norway, with
Norwegian UI copy. A Next.js App Router app, deployed to Vercel with this folder
as the project root. [`templates/DEPLOYING.md`](../../templates/DEPLOYING.md)
covers creating the workspace, its read token and the Vercel project.

Pages: `/` (hero, map of all places, place cards), `/steder` (all places,
filter by city and category) and `/sted/[slug]` (one place with a small map).

## Run

The app is its own pnpm workspace with its own lockfile, so install and run it
from this folder. Use Node 22 or newer and pnpm 9, as CI does; pnpm 12 ignores
the `pnpm.overrides` in `package.json` that the lockfile was made with.

```
cp .env.example .env.local   # then fill in BARKPARK_TOKEN
pnpm install
pnpm dev     # local server
pnpm test    # node --test over __tests__/*.test.ts
pnpm build   # next build
```

## Content

Places are `place` documents in the Barkpark `hundesteder` workspace; the
schema and seed data are in `templates/place-directory/`. `lib/places.ts` is
the only file that reads them. It runs on the server only and caches responses
for 300 seconds. It never throws: if the API fails, the lists show the places
read so far, or an empty state, and a place that was not read gives a 404.
`lib/normalize.ts` turns raw documents into the `Place` shape and drops places
without a usable coordinate (`geo` arrives as strings).

| Env var | Default | Notes |
|---|---|---|
| `BARKPARK_API_URL` | `https://api.barkpark.cloud/w/hundesteder/p/default` | old name `BARKPARK_API_BASE` still works |
| `BARKPARK_DATASET` | `production` | |
| `BARKPARK_TOKEN` | none | read token, server only, never `NEXT_PUBLIC_`; old name `BARKPARK_API_TOKEN` still works |
| `NEXT_PUBLIC_MAP_TILES` | on | `off` draws the map without OpenStreetMap tiles |

## Design

Plain CSS, no Tailwind. The "Pawtrails" design tokens live in
`styles/pawtrails-tokens.css` and the icons in `public/icons/`;
`lib/categories.ts` maps each category to an icon and a Norwegian label. The map in
`components/places-map.tsx` is Canvas2D with no map library, adapted from
`web/components/listings-map.tsx`.

## CI gate

`.github/workflows/hundesteder.yml` runs when this folder or the workflow itself
changes: install, `npm test` with a minimum test count, `tsc --noEmit`, then
`next build` against a closed API port so the result never depends on
production. It is not a required check.
