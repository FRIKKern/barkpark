<!-- doc-tier: human | canonical-for: website-starter-template | budget: 500tok -->
# {{projectName}}

A Next.js 15 marketing site powered by [Barkpark](https://github.com/barkpark/barkpark) — a headless CMS with a Phoenix API, PostgreSQL backend, and Studio UI.

## What's inside

- Next.js 15 App Router, React 19, TypeScript
- `@barkpark/nextjs` for server fetching + Server Actions
- `@barkpark/react` `PortableDoc` — the canonical, Phoenix-faithful PortableDocument renderer, plus `@barkpark/react/client` media hydration (mermaid diagrams + asciicasts) and `@barkpark/react/paper-surface.css` for the skin
- Tailwind CSS
- `docker-compose.yml` running the published API image + PostgreSQL (optional; see Quick start)
- Sample schemas (`page`, `post`, `author`, `contact`) + seed script
- SEO out of the box: per-page metadata + OpenGraph, `sitemap.ts`, `robots.ts`, `metadataBase`
- Graceful states: a branded `not-found.tsx` served with a real 404 status, and an `error.tsx` boundary

## Quick start

```sh
# 1. A Barkpark API on :4000 — skip if you already run one
curl -fsSL https://raw.githubusercontent.com/FRIKKern/barkpark/main/scripts/install-cli.sh | sh
bp setup --target local --yes # clones Barkpark and runs it on :4000; names any missing prerequisite

# 2. This app
cp .env.example .env.local
npm install                   # or: pnpm install · yarn · bun install
{{pmCommand}} codegen         # generate TypeScript types (runs barkpark generate; requires @barkpark/codegen in devDependencies)
{{pmCommand}} seed            # 2 authors, 3 pages, 3 posts — all published
{{pmCommand}} dev             # Next.js on :3000
```

Open http://localhost:3000 · Studio: http://localhost:4000/studio

> **Docker instead of `bp setup`:** `docker-compose.yml` runs the published image `ghcr.io/frikkern/barkpark:latest` beside Postgres. Create a `.env` beside it with `BARKPARK_CLOAK_KEY` and `BARKPARK_KEK` (each `openssl rand -base64 32`), `PREVIEW_JWT_SECRET` and `BARKPARK_RELEASE_CAPTURE_HMAC_SECRET` (each `openssl rand -base64 48`), then `docker compose up -d`. If the image cannot be pulled, build it from a Barkpark checkout: copy `docker-compose.override.yml.example` → `docker-compose.override.yml` and run `docker compose up -d --build`. Full setup guide: [QUICKSTART](https://github.com/FRIKKern/barkpark/blob/main/docs/setup/QUICKSTART.md).

## Auth

Default dev token: `barkpark-dev-token` (read + write + admin). **Must not be used in production — rotate before deploying.** See [docs/auth.md](https://github.com/barkpark/barkpark/blob/main/docs/auth.md) for the rotation rule.

> **Note:** `.env.example` ships with the placeholder value `changeme-barkpark-dev-token`. After `cp .env.example .env.local`, replace that placeholder with `barkpark-dev-token` — the value the API seeds on first boot. Auth calls will fail until you do.

```sh
BARKPARK_TOKEN=barkpark-dev-token
BARKPARK_SERVER_TOKEN=barkpark-dev-token
```

## Contact form

By default, `/contact` explains that the site is not accepting messages and links
to the About page. Sites created by Barkpark Cloud have a read-only token.

To accept messages on your own site, create the private `contact` document type
from `schemas/contact.ts` in Studio. Verify that `BARKPARK_SERVER_TOKEN` can
create documents in this project, then set `BARKPARK_CONTACT_FORM=1` on the
server. The page checks `GET /v1/tokens/current` for `write` or `admin` before
showing the form. If the check fails, the form stays hidden.

The server saves messages with the visitor’s name and email address. Keep the
schema private. If a submission fails, visitors see an error. With JavaScript
enabled, the form keeps their text in the browser for another try.

## Realtime revalidation

Webhook handler at `app/api/barkpark/webhook/route.ts`. HMAC signing is the combined `t=<unix>,v1=<hex>` header, HMAC-SHA256 over `<timestamp>.<rawBody>`. Tags follow `bp:ds:<dataset>:{_all|doc:<id>|type:<type>}`. See [webhook-realtime.md](https://github.com/barkpark/barkpark/blob/main/docs/contracts/webhook-realtime.md) for the full wire contract.

Register the webhook with the `bp` CLI (Studio has no webhook screen), then mint its signing secret:

```sh
bp webhook create https://<your-app>/api/barkpark/webhook my-site   # prints: id: <webhook-id>
bp webhook rotate <webhook-id> -o json                             # {"secret":"whsec_…", …} — shown once
```

Set that secret in the app's environment:

```sh
BARKPARK_WEBHOOK_SECRET=whsec_…
```

A webhook with no secret sends unsigned deliveries, and this route answers every one of them 401.

## Deploy

Set `NEXT_PUBLIC_SITE_URL` to your public origin in the deploy environment — it drives canonical/OpenGraph URLs, `sitemap.xml`, and `robots.txt` (without it they emit `localhost`). Then see the [Barkpark deployment guide](https://github.com/barkpark/barkpark#deploy-to-server).

## License

Apache-2.0
