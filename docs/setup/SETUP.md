<!-- doc-tier: human | canonical-for: standalone-setup | budget: 1700tok -->
# Barkpark — Standalone Setup

> **Installing Barkpark to *use* it?** Start at [`QUICKSTART.md`](QUICKSTART.md) — `curl | sh` + `bp setup`. This guide is for running the Phoenix API **from a clone** (contributors, plugin authors).

> Tested 2026-05-28 on Elixir 1.19.5 / Postgres 17.9 / macOS.

Barkpark is a Phoenix API backed by a PostgreSQL document substrate. This guide takes you from a clean clone to a running server on `localhost:4000`, with a seeded database you can verify. Every command below was run and returned exit 0 in test.

## Tested versions

| Component | Tested version | Floor |
|---|---|---|
| Elixir | 1.19.5 (Erlang/OTP 28) | `~> 1.15` |
| PostgreSQL | 17.9 | 14+ |
| libvips | 8.18.2 | — (required) |

## Prerequisites

| Prerequisite | Why | Check |
|---|---|---|
| Homebrew Elixir/Erlang | The toolchain (`/opt/homebrew/bin`) | `which mix` |
| PostgreSQL on `localhost:5432` | The document store | `brew services start postgresql@17` or Postgres.app |
| libvips | The `image` dep needs it or media probing fails | `brew install vips` |
| `postgres` role w/ password `postgres` | `config/dev.exs` hardcodes this | see below |

### The Postgres role gotcha (verified, real)

`config/dev.exs` connects as the `postgres` role with password `postgres`. A bare `psql` on macOS uses your **login** role, not `postgres` — so "psql works" does not mean barkpark will connect. Verify the role barkpark actually uses:

```bash
PGPASSWORD=postgres psql -h localhost -U postgres -d postgres -tAc "SELECT current_user;"
# → postgres
```

If your Mac Postgres lacks that role, create it (with a `postgres`-password login) or override the credentials in `config/dev.exs`.

## Setup sequence

Each step exited 0 in test:

```bash
git clone https://github.com/FRIKKern/barkpark.git && cd barkpark
brew install vips                  # if not already present
# ensure Postgres is up (brew services start postgresql@17, or Postgres.app)
cd api
mix deps.get                       # → "All dependencies have been fetched"
mix ecto.setup                     # create + migrate + seed (see below)
mix phx.server                     # serves on :4000
```

`mix ecto.setup` is the `mix.exs` alias:

```elixir
["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"]
```

So one command creates the database, runs every migration, and runs the seed script.

## CRITICAL — the *service* `make` targets are prod-only

The database and systemd targets are **prod/Linux wrappers** for the Hetzner box, not local dev commands.

| Target | What it actually does | Use locally instead |
|---|---|---|
| `make seed` / `make migrate` / `make reset-db` | Wrap `start.sh`, which hardcodes `/root/.asdf` paths and `MIX_ENV=prod` | `mix ecto.setup` / `mix ecto.migrate` / `mix ecto.reset` (in `api/`) |
| `make restart` / `make stop` / `make status` / `make logs` | `systemctl` / `journalctl` against the prod unit | nothing — useless on macOS |

For database work, always run bare `mix` commands inside `api/`.

**The rest of the Makefile is local-first by design** — a whole `Local development` section (`make dev`, `api`, `run`, `tui`, `web`, `build`) plus every target whose `make help` line starts `LOCAL:` (`update`, `doctor`, `test`, `reap-test-dbs`, `cli-install`). Run `make help` for the live list. Two worth knowing now: `make update` — `git pull`, then a diff-driven refresh (rebuild + reinstall `bp` if Go changed, `mix deps.get` if the lockfile changed, `mix ecto.migrate` if migrations landed, `pnpm install` in `web/`/`js/` if their manifests changed), ending with a digest of what came in and what to re-read. Run it instead of a bare `git pull` to stay current; `SINCE=<old-head> make update` does the refresh + digest without pulling. And `make test` — see below.

## Test database partitioning (multi-agent / multi-lane hosts)

Agents sharing one Postgres need separate test databases or they red each other. `api/` and `cloud/` give each checkout its own by default (`barkpark[_cloud]_test_wt_<dir>_<hash>`, created+migrated on first `mix test`, named on the `BARKPARK[-CLOUD]-TEST-DB:` line); CI (`CI=true`) keeps `barkpark[_cloud]_test`. A set `MIX_TEST_PARTITION=<lane>` wins (empty = shared):

```bash
cd api && MIX_TEST_PARTITION=mylane mix test
```

`BARKPARK_TEST_POOL_SIZE` (default 20) caps that lane's Ecto pool; lower it (e.g. to 6) on a host running many concurrent lanes to leave headroom under Postgres's `max_connections`.

**A WHOLE file red on a pristine tree is residue, not your change** — and a partition is no cure: a sandbox owner killed or timed out (`owner … timed out because it owned the connection for longer than 120000ms`) leaves what it already COMMITTED in `barkpark_test<lane>` forever, and later runs read it as ordinary data — 25 orphaned `oban_jobs` rows red `edge_projector/projector_worker_enqueue_test.exs` (`task-c8d297deb4f36140`, 2026-09-10). Reset the lane, not the file: `make test` drops the lane DB after the run, `psql -d barkpark_test<lane> -c 'TRUNCATE oban_jobs;'` clears one table.

**The leak this creates, and the fix.** Nothing drops a partitioned database on its own — every lane's DB accumulates forever (314 on 2026-08-24, `task-1a7e52b811dabc3c`). `MIX_TEST_PARTITION=<lane> make test` runs the suite exactly as `mix test` would (`ARGS="test/some_test.exs" …` for a subset), then drops that lane's DB in a **detached background process** that never blocks or fails the run; a bare `mix test` keeps its checkout's DB for reuse. `make reap-test-dbs` (dry run; `APPLY=1` to drop, `HOURS=N` to retune age) is the backstop for lanes killed before any teardown, dropping only a DB with **zero active connections AND** an age past the threshold, never either alone; `doctor.sh` shows the orphan count at session start. Neither raises `max_connections` — that masks the leak (`scripts/reap-test-databases.sh`'s header has the history).

## What seeding produces

`priv/repo/seeds.exs` dispatches on `BARKPARK_SEED_PROFILE` (`Barkpark.Seeds.run/0`). Raw `mix` defaults to `demo` (everything below); `bp setup` defaults to `clean`:

| | `demo` (mix default) | `clean` (bp setup default) |
|---|---|---|
| Schemas | 8 legacy types + plugin schemas | plugin schemas only (paper, media) |
| Documents | 27 demo docs | 1 welcome paper (`/papers/welcome`) |
| Token | `barkpark-dev-token` | one admin token, printed ONCE (or minted from `BARKPARK_SEED_ADMIN_TOKEN`) |
| Codelists | EDItEUR + Thema | none |

Both profiles bootstrap tenancy and are idempotent on re-run. Demo counts, verified from a clean database:

| Object | Count | Notes |
|---|---|---|
| `schema_definitions` | varies | 8 legacy content types (seeded directly) + plugin-contributed schemas registered on boot via `Plugins.Bootstrap.register_all_schemas/0` (`paper`, the single `task` schema, plus any other enabled plugins' schemas, e.g. media/onixedit/frt). Run `SELECT count(*), count(distinct name) FROM schema_definitions;` against a freshly-seeded DB for the exact tally — it tracks the enabled plugin set. |
| `documents` | 27 | post 9, page 5, project 4, author 3, category 3, colors/navigation/siteSettings 1 each |
| Workspaces | 1 | Default Workspace |
| Projects | 1 | Default Project (slug `default`) |
| Datasets | 1 | `production` |
| API tokens | 1 | `barkpark-dev-token` |

Details worth knowing:

- **`paper` registered 2×** — one NULL-scoped (`dataset=paperflow`, from migration `20260524131000_papers_as_documents`) plus one tenant-scoped (`dataset=production`, from `Plugins.Bootstrap` stamped with the Default workspace/project). On a fresh install both are present after `mix ecto.setup`. This is expected and not a bug. (On databases migrated from pre-papers state with papers in multiple datasets, additional rows may appear.)
- **Zero task documents** — seeds populate only legacy content. The single `task` schema exists; no rows are seeded into it.
- **Tenancy is bootstrapped at MIGRATE time** (migration `20260527110200_backfill_default_tenancy`), not lazily. The Default Workspace/Project/datasets exist after `mix ecto.migrate`, before any write.
- **`barkpark-dev-token`** has label `dev-studio` and perms read/write/admin. It is stored **sha256-hashed** — the plaintext above is what you send on the wire.

## Verify it's running

There is **no `/health` endpoint**. The token-free liveness probe is `/api/schemas` — deliberately not token-gated, and the same probe the blue/green deploy health gate and the uptime monitor use. It carries legacy headers (`Deprecation: true` / `Sunset: Wed, 31 Dec 2026 23:59:59 GMT`) and 404s after that sunset; it lists **public** schemas only:

```bash
curl -fsS localhost:4000/api/schemas | head -c 200
# → [{"name":"author",...}]
```

**Keep the `-f`.** Without it `curl` exits `0` on any error status and `head`
prints a truncated error body — so after the sunset above, this probe would go
quiet rather than red. `-f` makes a dead route exit `22`.

**`/v1/schemas/production` is not a liveness probe.** It is the canonical *schema-management* route, on the `:flat_admin_api` pipeline — it needs an **admin** token, so an unauthenticated `curl` returns `401`, not the list (and `curl -s` still exits 0, so the failure looks like a dead server):

```bash
curl -s localhost:4000/v1/schemas/production -H 'Authorization: Bearer barkpark-dev-token' | head -c 200
```

The Studio UI is served at the scoped URL (e.g. `http://localhost:4000/w/default/p/default/d/production/studio`). Both root `/` and `/studio` 302-redirect there automatically — the exact target depends on your session token and the Default Workspace/Project/Dataset resolution rule. Writes require auth:

```
Authorization: Bearer barkpark-dev-token
```

## Keep-alive on macOS

There is **no canonical service mechanism** for local dev — the systemd `make` targets are prod-only. To survive logout/reboot, use a LaunchAgent. The local foreground options (`make api`, tmux `make dev`, `./scripts/dev/run.sh`) do **not** survive a session end.

Let bp write and load the LaunchAgent:

```bash
bp setup agent install --dry-run   # print the plist and its path; write nothing
bp setup agent install             # run inside the checkout, or pass --api-dir <checkout>/api
```

It writes `~/Library/LaunchAgents/dev.barkpark.server.plist` with `RunAtLoad` and `KeepAlive` set. launchd runs `bp setup agent run`, which starts `mix phx.server` in `api/` and writes its output to `~/.barkpark/barkpark-server.log`, rotated at 20 MB with 5 old files kept: at most 120 MB on disk (`--max-mb`, `--keep` change it).

Do not point `StandardOutPath` at the server log in a hand-written plist: launchd keeps that file open and never rotates it, so it only grows (one reached 462 MB). In bp's plist `StandardOutPath` is `~/.barkpark/barkpark-server.launchd.log`, which only catches bp's own startup errors and is moved aside at each start once it passes 2 MB. When the server log cannot be written (a full disk, a read-only folder), bp drops the output, notes it once in that file, and keeps the server running; logging resumes by itself once the disk recovers.

Replacing a hand-made LaunchAgent (as on the Mini): bp's plist sets only `MIX_ENV` and `PATH`, so first list the environment keys the old job sets, without printing their values:

```bash
plutil -extract EnvironmentVariables json -o - ~/Library/LaunchAgents/<old>.plist | python3 -c 'import json,sys; print(*json.load(sys.stdin))'
bp setup agent install --env PGPORT=55486 --env DATABASE_URL=<url>   # one --env per key the server needs
```

`--env KEY=VALUE` is repeatable. Values go into the plist (mode 600), never into the command line; `print`, `--dry-run` and `install` show secret-looking values as `(hidden)`. Without `--env PATH=…`, `PATH` is copied from the shell that runs `install`, so run it from a normal login shell, not from a mise or agent session with temporary folders on its PATH. A plist with the same file name that bp did not write is kept as `<label>.plist.bak`. A job under another label must be stopped first: `launchctl bootout gui/$(id -u)/<old label>`. `install` needs this user logged in at the Mac's screen (launchd's `gui/<uid>` domain); an ssh session alone has none.

`KeepAlive=true` means launchd respawns the server if it dies. This is the only approach that survives logout/reboot.

## Gotchas

- **libvips required.** The `image` dependency needs it; without it media probing fails. `brew install vips`.
- **NULL `dataset_id` docs are invisible to scoped reads.** Documents written with no tenancy scope (e.g. the NULL-scoped `paper` registration for dataset `paperflow`) drop out of strict dataset-scoped reads. Stamp the Default dataset on docs you want visible.
- **The `drafts.` prefix model.** Create writes to `drafts.{id}`; publish copies it to `{id}`. A freshly created doc lives under the `drafts.` prefix until published.
- **`web/` is a separate Next.js demo**, not part of the API setup. It's a self-contained Vercel app (`pnpm install && pnpm dev` inside `web/`) that reads the Phoenix API read-only — skip it for backend setup.
- **`:4000` port conflicts.** If the server won't bind, something else owns the port.

## Troubleshooting

- **Server won't connect to Postgres / `ecto.setup` fails on auth.** You don't have the `postgres` role with password `postgres`. Run the verify command in [Prerequisites](#the-postgres-role-gotcha-verified-real); create the role or override `config/dev.exs`.
- **`localhost:4000` not responding.** Confirm the server is up with `curl -s localhost:4000/api/schemas` (the token-free probe). There is no `/health` endpoint. Do **not** probe with `/v1/schemas/production` — it is admin-gated, so its `401` tells you nothing about liveness. Check for a port conflict on `:4000`.
- **`mix deps.get` or media operations fail mentioning `vips`/`image`.** libvips isn't installed: `brew install vips`, then `mix deps.get` again.
