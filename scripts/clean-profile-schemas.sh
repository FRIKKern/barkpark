#!/usr/bin/env bash
# clean-profile-schemas.sh: boot a fresh `clean` compose box and fail when it
# registers a schema that docs/setup/SETUP.md does not list for `clean`
# (plan v2 step 2.5, "the clean profile stays clean").
#
#   scripts/clean-profile-schemas.sh --ci                 boot, collect, judge, tear down
#   scripts/clean-profile-schemas.sh --evidence DIR       judge evidence already collected
#
# SETUP.md's "What seeding produces" table says `clean` registers "plugin
# schemas only (paper, media and tasks)". scripts/clean-profile-schemas.py
# reads that row, resolves each name to its plugin (paper -> bulldocs, media,
# tasks), and judges every schema on the box. The failure names each stray
# schema and the plugin that registered it.
#
# --ci boots the repo's docker-compose.yml as compose project bp-smoke-clean
# the way a new clean install runs: BARKPARK_SEED_PROFILE=clean and the
# BARKPARK_PLUGINS list a clean first install writes (deploy.sh's
# CLEAN_PLUGINS, which bp setup and .env.example carry too; the test keeps
# them in step), with freshly minted secrets. It waits until the app serves
# /status.json in-container, then collects, read-only:
#   profile.txt   Barkpark.Seeds.profile/0, the profile the app resolved
#   census.json   Barkpark.Plugins.Census.report_json/0 over `bin/barkpark rpc`
#                 (rpc, never eval: the census reads the RUNNING node's state)
#   schemas.json  GET /v1/schemas/production, in-container, with the seeded
#                 admin token
# The token is minted here and handed to the container through compose's env
# passthrough; the request expands it INSIDE the container, so it is in no
# host argv and never printed. The stack and its volumes are removed on exit.
# --ci is for a throwaway runner: it builds the image and binds a host port.
#
# Exit: 0 clean · 1 stray schemas (or the box failed to boot) · 2 cannot judge.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$ROOT/scripts/clean-profile-schemas.py"
PROJECT=bp-smoke-clean
DATASET="${CLEAN_SCHEMAS_DATASET:-production}"
TIMEOUT="${CLEAN_SCHEMAS_BOOT_TIMEOUT:-600}"

die() { printf 'clean-profile-schemas: %s\n' "$*" >&2; exit "${2:-2}"; }
note() { printf '»» %s\n' "$*"; }

MODE="" EVIDENCE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ci) MODE=ci; shift ;;
    --evidence) MODE=evidence; EVIDENCE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1" ;;
  esac
done
[ -n "$MODE" ] || die "say --ci or --evidence DIR (see --help)"

if [ "$MODE" = evidence ]; then
  [ -d "$EVIDENCE" ] || die "no evidence dir: $EVIDENCE"
  exec python3 "$CHECK" --evidence "$EVIDENCE"
fi

# ── --ci ─────────────────────────────────────────────────────────────────────
command -v docker >/dev/null || die "docker is not on PATH"
cd "$ROOT" || die "cannot cd to $ROOT"
compose() { docker compose -p "$PROJECT" "$@"; }
cleanup() {
  note "cleanup: docker compose -p $PROJECT down -v"
  docker compose -p "$PROJECT" down -v --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The secrets docker-compose.yml requires, minted the way .env.example teaches.
SECRET_KEY_BASE="$(openssl rand -base64 64)"
BARKPARK_CLOAK_KEY="$(openssl rand -base64 32)"
BARKPARK_KEK="$(openssl rand -base64 32)"
PREVIEW_JWT_SECRET="$(openssl rand -base64 32)"
BARKPARK_RELEASE_CAPTURE_HMAC_SECRET="$(openssl rand -base64 32)"
BARKPARK_SEED_ADMIN_TOKEN="bp_admin_$(openssl rand -hex 24)"
PHX_HOST=localhost
BARKPARK_SEED_PROFILE=clean
# What a clean first install writes to its .env (deploy.sh, plan v2 step 2.5).
BARKPARK_PLUGINS="$(sed -n 's/^CLEAN_PLUGINS="\([^"]*\)"$/\1/p' "$ROOT/deploy.sh" | head -n1)"
[ -n "$BARKPARK_PLUGINS" ] || die "no CLEAN_PLUGINS=\"...\" line in deploy.sh; cannot boot the box a clean install gets"
# A host port of its own, so a stack another step left behind cannot answer.
PORT="${CLEAN_SCHEMAS_PORT:-4017}"
export SECRET_KEY_BASE BARKPARK_CLOAK_KEY BARKPARK_KEK PREVIEW_JWT_SECRET \
  BARKPARK_RELEASE_CAPTURE_HMAC_SECRET BARKPARK_SEED_ADMIN_TOKEN PHX_HOST \
  BARKPARK_SEED_PROFILE BARKPARK_PLUGINS PORT

EV="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/clean-profile-schemas.XXXXXX")"
note "evidence dir: $EV"

note "building the image (a cache hit after the arms above)"
compose build api || die "compose build failed" 1
note "docker compose up -d (BARKPARK_SEED_PROFILE=clean BARKPARK_PLUGINS=$BARKPARK_PLUGINS)"
compose up -d || die "compose up failed" 1

cid="$(compose ps -q api)"
[ -n "$cid" ] || die "no api container after up -d" 1

# entrypoint.sh is migrate -> seed -> serve, so the first in-container 200 on
# /status.json means the clean seed has run.
waited=0
until compose exec -T api wget -q -O /dev/null http://localhost:4000/status.json 2>/dev/null; do
  running="$(docker inspect -f '{{.State.Running}}' "$cid" 2>/dev/null || echo unknown)"
  restarts="$(docker inspect -f '{{.RestartCount}}' "$cid" 2>/dev/null || echo unknown)"
  if [ "$running" != true ] || [ "$restarts" != 0 ]; then
    docker logs --tail 80 "$cid" 2>&1 || true
    die "the api container is not cleanly running (running=$running restarts=$restarts)" 1
  fi
  [ "$waited" -lt "$TIMEOUT" ] || { docker logs --tail 80 "$cid" 2>&1 || true; die "no /status.json after ${TIMEOUT}s" 1; }
  sleep 5; waited=$((waited + 5))
done
note "app serving after ~${waited}s"

rpc_line() { # rpc_line <elixir> <out-file> <line-regex>: the first matching line of an rpc
  local raw
  raw="$(compose exec -T api bin/barkpark rpc "$1" 2>&1)" || { tail -20 <<<"$raw" >&2; return 1; }
  # A herestring, never `printf | grep -m1`: under pipefail an early-exiting
  # grep SIGPIPEs the writer and the match would read as a failure.
  grep -m1 -E "$3" <<<"$raw" >"$2"
}

rpc_line 'IO.puts(Barkpark.Seeds.profile())' "$EV/profile.txt" '^[a-z]+$' \
  || die "could not read the seed profile over rpc"

# Plugin schemas register in a post-boot task as well as in the seed. Read the
# census until no plugin is still `not_registered` (at most ~60 s).
for _ in $(seq 1 12); do
  rpc_line 'IO.puts(Barkpark.Plugins.Census.report_json())' "$EV/census.json" '^\{' \
    || die "could not read the plugin census over rpc"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(any(p.get("status")=="not_registered" for p in d.get("plugins",[])))' \
    "$EV/census.json" && break
  sleep 5
done

# The admin token is expanded inside the container ($ is single-quoted here).
# shellcheck disable=SC2016
compose exec -T -e DATASET="$DATASET" api sh -c \
  'wget -q -O - --header="Authorization: Bearer $BARKPARK_SEED_ADMIN_TOKEN" "http://localhost:4000/v1/schemas/$DATASET"' \
  >"$EV/schemas.json" || die "GET /v1/schemas/$DATASET failed in-container"

python3 "$CHECK" --evidence "$EV"
