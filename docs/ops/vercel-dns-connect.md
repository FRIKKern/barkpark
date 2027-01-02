<!-- doc-tier: agent | canonical-for: vercel-dns-cutover | budget: 2900tok -->
# Vercel settings for `web/`

> **Do not point `barkpark.cloud` at Vercel.** The domain is in use for Barkpark Cloud. Do not add it to a Vercel project, and do not change its DNS records to Vercel's.

**Status:** Runbook. The steps for pointing `barkpark.cloud` at Vercel are removed. What is left is how to set up `web/` at its own `*.vercel.app` address.
**Owner:** Boss. Platform worker supports.

Out of scope: domains and TLS (see `docs/ops/adding-a-domain.md`), Phoenix-side CORS, deployment pipeline changes.

---

## Configure production environment variables

- Vercel dashboard → the project that builds from `web/` → **Settings** → **Environment Variables**.
- Set for **Production** scope only:

  | Key | Value | Why |
  |---|---|---|
  | `NEXT_PUBLIC_BARKPARK_API_URL` | `https://api.barkpark.cloud` | SSR + client fetches target the TLS-terminated Phoenix (see `adding-a-domain.md`). Must be `https://`; Vercel-origin mixed-content protection rejects `http://`. (Legacy alias `NEXT_PUBLIC_API_URL` still read as a fallback.) |
  | `BARKPARK_TOKEN` | dev/prod read token (server-only — do **NOT** prefix with `NEXT_PUBLIC_`) | SSR fetches authenticate against scoped `/w/:workspace/p/:project/...` routes and the SSE listen proxy. Without it, those routes return 403/401 (anonymous). Do not check into git. (Legacy alias `BARKPARK_READ_TOKEN` still read as a fallback.) |
  | `BARKPARK_WEBHOOK_SECRET` | current HMAC secret (see slice 8.6 security audit) | Inbound webhook HMAC verifier in `app/api/barkpark/webhook/route.ts` uses this to sign `<timestamp>.<body>` via `node:crypto` SHA-256. Without it the route returns 500 (webhook_not_configured). |
  | `BARKPARK_WEBHOOK_PREVIOUS_SECRET` | prior HMAC secret during rotation window | `previousSecret` dual-verify path (slice 8.6, R-S5b). Leave empty when not rotating. |
  | `BARKPARK_DATASET` | `docs` | Dataset the web app queries and cache-busts against. Must match the dataset name in the live Barkpark instance — the webhook emits `dataset:"docs"` so this value and the webhook must stay in sync. |

- Optional feature flags (if referenced by the `web/` app):
  - `BARKPARK_FETCH_TIMEOUT_MS` — per-request timeout for the server-side
    Barkpark fetches. (An earlier revision listed `BARKPARK_PREVIEW_TTL_SECONDS`
    here; nothing in `web/` has ever read it — setting it is a no-op.)
  - `NEXT_TELEMETRY_DISABLED=1` — cosmetic, opt out of Next.js anonymized telemetry on build.

- Save, then click **Redeploy** on the latest Production deployment to pick up the new values.

## Rollback

### Cosmetic / misconfig (site loads but broken)

Unset the bad env var, redeploy. Reversible in <5 min.

- Dashboard → project → Settings → Environment Variables → edit bad var → Save.
- Deployments → latest prod → **Redeploy** (without build cache if config-only).

### Whole-project burn-it-down

Only if the Vercel project itself is corrupted (bad deployment loop, state poisoned). Keep a known-good deployment as a rollback target in Vercel's deployment history — every merge to main creates a new immutable deployment; promote any older one to Production via the **Promote to Production** action.

## Known pitfalls

- **`NEXT_PUBLIC_` prefix leaks to browser.** Never put secrets (API tokens, HMAC secrets) behind `NEXT_PUBLIC_*`. Double-check env var list before marking done.
- **Preview deployments use a different domain and env scope.** Preview deployments at `<hash>-<project>.vercel.app` use the `Preview` env scope — set `NEXT_PUBLIC_BARKPARK_API_URL` there too, or preview builds will point at a placeholder and fail.
