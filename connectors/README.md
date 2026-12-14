<!-- doc-tier: human -->

# Barkpark Connectors

The provider-agnostic bridge: **write bot logic once, deploy everywhere.**

A standalone Node/TypeScript service built on [Vercel's Chat SDK](https://chat-sdk.dev)
(`chat` + `@chat-adapter/*`). It is a **client** of Barkpark's `/v1/chat` HTTP+SSE
API — the BEAM stays the engine; the bridge speaks the channels. Adding a channel
(Slack, Discord, Teams, WhatsApp, iMessage) is a registry entry, not a core change.

> **Status: deployed; the live provider round-trips are HUMAN GATES that have NOT
> been run.** The bridge registers eight connectors (Telegram, Slack, Discord,
> Teams, WhatsApp, GitHub, Linear, and iMessage on self-hosted only) and runs on
> the content instance (see "Deploy shape"). The tests prove it against a real
> ephemeral Postgres and a byte-exact `/v1/chat` mock. No gate in
> `docs/live-gates-packet.md` (the record) has passed with a real bot or account;
> `docs/telegram-smoke.md` still opens with "Status: NOT PASSED", and that is the
> honest state.

## The core loop

    inbound event
      -> connector.resolveTenant   which workspace? (fail closed)
      -> map.resolveOrMint         which Session? (mint once, resume after)
      -> runTurn                   send the turn, consume the SSE stream
      -> thread.post(finalText)    reply EXACTLY once per turn

`src/core/dispatch.ts` is that loop, and it **never names a channel**. Each
connector in `src/connectors/` is one `registry.register(...)` entry in
`src/index.ts` plus its `@chat-adapter/*` dependency — no core edit. A structural tripwire in
`test/tenant.test.ts` fails the build if a provider name ever appears in the core's
executable code.

## Why it is not in `js/`

`js/` is a changesets-published SDK **library** workspace (every package ships to
npm as `@barkpark/*`). This is a private, **deployable service**. It therefore lives
at the repo root with its own `package-lock.json`, deliberately **outside** the root
`pnpm-workspace.yaml`. Do not add a nested `pnpm-workspace.yaml` here — it shadows
the root one and breaks `pnpm install` for the whole repo. (Charter D27.)

## Deploy shape

A **persistent, always-on Node process** — not Vercel serverless functions
(charter D32). Telegram's `getUpdates` polling wants a long-lived loop, P3's
Discord needs a persistent Gateway websocket, and the streaming glue is itself a
long-lived SSE client. There is deliberately **no `vercel.json`**.

It runs on the content instance. `.github/workflows/deploy.yml` redeploys that
instance when `connectors/**` changes; `deploy/instance-deploy.sh` runs `npm ci`,
writes `/etc/barkpark/connectors.env`, and starts
`deploy/systemd/barkpark-connectors.service` on `127.0.0.1:4020`, behind the
Caddy `/connectors` path route. Runbook: `docs/ops/connectors-deploy.md`.

## The one piece of state

The bridge holds exactly **one** piece of per-conversation state:

    (workspace_id, thread_id)  ->  Barkpark Session UUID   (chat_sessions.id)

Minted on a thread's first message, resumed on every message after — so a
conversation stays continuous. `POST /v1/chat/sessions` always mints a *fresh*
UUID (there is no find-or-create server-side), so this map is what makes resume
work at all.

Continuity is **per-channel** this wave; true cross-channel identity linking is
deferred to P4 (charter D31).

### Schema isolation is load-bearing

Everything the bridge writes lives in its own `chat_bridge` Postgres schema,
never in Barkpark's Ecto-owned `public` schema. This is not cosmetic:

- `@chat-adapter/state-pg` auto-creates **five** tables (`chat_state_cache`,
  `chat_state_lists`, `chat_state_locks`, `chat_state_queues`,
  `chat_state_subscriptions`) with **unqualified** `CREATE TABLE IF NOT EXISTS`,
  and exposes **no** schema/searchPath/table-prefix option.
- So the **only** thing deciding where those tables land is the `search_path` of
  the pool it is handed. `db/pool.ts` pins it via the Postgres startup parameter
  `options=-c search_path=chat_bridge`, applied before any query runs.
- `keyPrefix` namespaces the SDK's **row keys**, not its table names. It cannot
  do this job. Handing state-pg a bare `url` would create those five tables right
  next to `chat_sessions`.

There is **no Ecto migration** for any of this — the bridge creates its own schema
and tables idempotently at boot (`ensureBridgeSchema`). (Charter D28.)

### Why not `thread.setState`

The Chat SDK's thread state hardcodes `THREAD_STATE_TTL_MS = 30 days`. A Session
binding stored there would silently vanish for any conversation that goes quiet
for a month, and the next message would start a brand-new Session with no memory.
The binding is a plain indexed row instead. A test enforces this (`D28 invariant`).

## Tables

| Table | Key | Purpose |
|---|---|---|
| `thread_session_map` | `(workspace_id, thread_id)` | The Session binding above. |
| `connector_installs` | `(provider, install_key)` | Tenant routing: which workspace an inbound provider event belongs to, and where that tenant's credential lives. The seam P3/OAuth writes into (D29). |

## Development

    npm install
    npm run typecheck        # tsc --noEmit (src, test AND scripts)
    npm test                 # vitest run
    npm run format:check     # prettier
    npm start                # the persistent bridge process
    npm run smoke:telegram   # the human gate (prints what it needs, never fakes it)

### The tests need a real Postgres

The state-layer proofs run against a **real, ephemeral** Postgres database that the
test creates and drops (`connectors_bridge_test_*`). They never touch Barkpark's
own database.

They deliberately do **not** use `pg-mem`: it treats `SET search_path` as a no-op
and reports every table in `public`, so it is structurally incapable of proving
schema isolation — the one thing that matters here. It also diverges from Postgres
on `ON CONFLICT DO NOTHING ... RETURNING`, the exact branch `resolveOrMint` relies
on for concurrent first messages. A green from it would be a fabricated green.

- Default admin connection: `postgres://localhost:5432/postgres`.
- Override with `CONNECTORS_TEST_DATABASE_URL`.
- **If no Postgres is reachable, these tests SKIP with a loud warning.** Set
  `CONNECTORS_REQUIRE_DB=1` to turn that skip into a hard failure (use this in CI,
  which should run a Postgres service).

## Configuration

Read in `src/config.ts` and `src/index.ts`. On the content instance,
`deploy/instance-deploy.sh` writes the first seven rows into
`/etc/barkpark/connectors.env` (`CONNECTORS_CREDENTIAL_KEY_PREVIOUS` only during a
rotation).

| Variable | Default | Purpose |
|---|---|---|
| `DATABASE_URL` | **required** | Postgres for the bridge's `chat_bridge` schema. |
| `BARKPARK_API_URL` | **required** | Base URL of the Barkpark API serving `/v1/chat`. |
| `CONNECTORS_CREDENTIAL_KEY` | **required** | Base64 32-byte AES-256-GCM key sealing every install's secrets. `openssl rand -base64 32`. Missing ⇒ the bridge refuses to boot; there is no plaintext fallback. |
| `CONNECTORS_CREDENTIAL_KEY_PREVIOUS` | none | Comma-separated. Tried only *after* the current key fails to open a blob — the rotation window. Never used to seal. |
| `CONNECTORS_CONNECT_SECRET` | none | HMAC secret shared with the BEAM for connect tickets. Unset or blank ⇒ the connect routes are not mounted and Studio's catalog is read-only. |
| `CONNECTORS_HTTP_ADDR` | `127.0.0.1:4020` | Listen address (`host:port` or a bare port). A malformed value is an error. |
| `CONNECTORS_PATH_PREFIX` | `/connectors` | Route prefix; must match the Caddy path route. |
| `CONNECTORS_WEBHOOK_HOST` | `127.0.0.1` | Listen host, used only when `CONNECTORS_HTTP_ADDR` is unset. |
| `CONNECTORS_WEBHOOK_PORT` | `4020` | Listen port, used only when `CONNECTORS_HTTP_ADDR` is unset. |
| `CONNECTORS_WEBHOOK_ENABLED` | `true` | Poll/socket-only deployments (Telegram, Discord) can turn the HTTP listener off. |
| `CONNECTORS_PUBLIC_BASE_URL` | from `x-forwarded-*` | Public https base URL handed to adapters that check it (Teams' JWT audience). |
| `CONNECTORS_MAX_BODY_BYTES` | `1048576` | Larger request bodies get a 413. |
| `CONNECTORS_MOUNT_RECONCILE_INTERVAL_MS` | `30000` | How often a replica picks up installs written elsewhere; `0` disables it. |
| `CONNECTORS_INSTALL_LEASE_INTERVAL_MS` | `15000` | Lease renew interval for socket/poll installs; `0` disables it (single replica). |
| `CONNECTORS_INSTALL_LEASE_TTL_MS` | larger of `45000` and 3× the interval | How long a lease lives before another replica may take it. |
| `CONNECTORS_DISCORD_MODAL_WINDOW_MS` | `250` | How long a Discord command may hold its ack to open a modal (cap `2500`). |
| `CONNECTORS_PROFILE` | cloud | `self-hosted` is the only value that registers iMessage. |
| `SLACK_SIGNING_SECRET`, `SLACK_CLIENT_ID`, `SLACK_CLIENT_SECRET` | none | Slack app credentials. All three are needed, or Slack is not registered. |
| `LINEAR_CLIENT_ID`, `LINEAR_CLIENT_SECRET` | none | Linear OAuth app. Both are needed, or the Connect-to-Linear callback is not mounted. |
| `BRIDGE_USER_NAME` | `barkpark` | The agent's display name in a channel. |

The vendor adapters' own `DISCORD_*` and `IMESSAGE_*` fallbacks are never read:
each install's credential comes from its sealed row.

`BARKPARK_CHAT_TOKEN` is **retired** (D35). There is no process-wide chat token any
more: each install carries its own, sealed in its row. If it is still exported,
`loadConfig()` warns that it is ignored rather than letting a stale `.env` look
like it is doing something.

## Per-workspace credentials (D35)

A `chat_bridge.connector_installs` row is the whole of a tenant's isolation:

```
(provider, install_key) ─PK─▶ workspace_id
                              credential_ref   ← SEALED provider secret (bot token)
                              chat_token_ref   ← SEALED Barkpark `chat` ApiToken, workspace-bound
```

The turn loop resolves the tenant from that row and then takes the token **from
the same row**. Routing key and credential are two columns of one record, so
"workspace A's traffic on workspace B's token" is not a bug you can introduce —
it is a state you cannot construct.

**Sealing.** `src/crypto/credential-cipher.ts`, AES-256-GCM over `node:crypto`
(zero new deps). Wire format `Base64(iv‖tag‖ciphertext)` — byte-identical to
`api/lib/barkpark/crypto/local_kek.ex`. The associated data is the **row identity**:

```
AAD = "bpc1|" + JSON.stringify([provider, install_key, workspace_id])
```

`workspace_id` is in the AAD even though it is not in the primary key, and that is
the point: an attacker who repoints a row at their own workspace leaves the PK
intact. With `workspace_id` bound in, the blobs stop opening — the row is dropped,
not served. (This is exactly why `@chat-adapter/shared`'s `encryptToken` is **not**
used: it never calls `setAAD`, so a ciphertext minted for tenant A decrypts cleanly
in tenant B's row.)

**Fail-closed, always.** A blob that does not open ⇒ the install is dropped and the
failure is logged loudly. An install with no `chat_token_ref` ⇒ `dropped_no_chat_token`
with **zero** HTTP calls. There is no operator-token fallback anywhere in the
request path. `test/cross-tenant-token.test.ts` proves this on the wire (msw records
every `Authorization` header), and reverting to the single-token closure turns it red.

**Rotation.** Set the new key as `CONNECTORS_CREDENTIAL_KEY`, move the old one to
`CONNECTORS_CREDENTIAL_KEY_PREVIOUS`, then re-`upsertInstall` each row — new seals
take the current key, so the window drains instead of living forever. Lose the
current key with no previous set and the rows can never be opened again.

## Known gaps — read before trusting the isolation story

Real, filed, and deliberately not papered over:

Self-serve connect is no longer a gap: Studio mints the workspace-bound `chat`
token and the bridge's connect loop (`src/http/connect.ts`, D50/D51) validates,
seals and mounts the install.

- **`CONNECTORS_CREDENTIAL_KEY` is instance-global.** One key seals every tenant's
  rows (the AAD, not the key, is what separates tenants). A per-workspace KEK would
  need D9's workspace-scoped secrets.
