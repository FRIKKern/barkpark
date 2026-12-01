#!/usr/bin/env bash
# desk-rig-local.sh: run barkpark-studio's e2e specs against THIS checkout's Phoenix desk,
# all on this machine. One command, no remote host anywhere.
#
#   heavy scripts/desk-rig-local.sh journeys/forms.spec.ts:11 journeys/groups.spec.ts:6
#   scripts/desk-rig-local.sh --no-reset journeys/forms.spec.ts:11   # keep the seeded data
#   scripts/desk-rig-local.sh --stop                                  # stop the rig's Phoenix
#   EVIDENCE=1 scripts/desk-rig-local.sh journeys/conditional.spec.ts:18  # an @evidence spec
#
# A spec tagged @evidence or @baseline is skipped unless EVIDENCE=1 (or BASELINE=1) is set
# (playwright.config.ts grepInvert); a spec:line that no longer starts a test runs nothing.
# Both show as fewer tests than specs named, and the script says so.
#
# What it does:
#   1. Phoenix from this checkout's api/ (MIX_ENV=test, so the test build runs), on its own
#      port and its own database barkpark_test_deskrig (MIX_TEST_PARTITION=_deskrig): never the
#      checkout's test database, so the seed cannot leak into `mix test`.
#   2. The scope: the default workspace and project, the dataset e2e-local-desk, and an admin
#      token (scripts/desk-rig-local/seed.exs). The token is kept in the rig dir (mode 600) and
#      never printed.
#   3. A barkpark-studio worktree of its own (origin/main, no .env, no lane tokens), so nothing
#      in barkpark-studio/.env (it names a remote host) can reach the run. run.mjs loads ../.env
#      for every key not already set; this worktree has none.
#   4. `node run.mjs reset` (the fixture schemas and data), then `node run.mjs desk <specs>` with
#      a list reporter and a JSON report in the rig dir.
#
# Leaves Phoenix running for the next run (it is reused when it answers); --stop ends it.
#
# Env (all optional):
#   RIG_PORT=4637  RIG_DESK_PORT=3237      Phoenix and the desk proxy
#   RIG_DIR=<api>/_build/desk-rig          logs, token, report
#   STUDIO_REPO=<checkout>/../barkpark-studio    the barkpark-studio clone to make the worktree from
#   STUDIO_WT=<STUDIO_REPO>-wt-deskrig     the worktree the specs run from
#   RIG_STUDIO_REF=origin/main             what that worktree is reset to on each run
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
API="$ROOT/api"
PORT=${RIG_PORT:-4637}
DESK_PORT=${RIG_DESK_PORT:-3237}
RIG_DIR=${RIG_DIR:-$API/_build/desk-rig}
STUDIO_REPO=${STUDIO_REPO:-$(cd "$ROOT/.." && pwd)/barkpark-studio}
STUDIO_WT=${STUDIO_WT:-$STUDIO_REPO-wt-deskrig}
STUDIO_REF=${RIG_STUDIO_REF:-origin/main}
DATASET=e2e-local-desk
URL="http://localhost:$PORT"

say() { printf 'desk-rig: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }

mkdir -p "$RIG_DIR"
PIDFILE="$RIG_DIR/phoenix.pid"

listener() { lsof -nP -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | head -1 || true; }

if [[ ${1:-} == --stop ]]; then
  pid=$(listener "$PORT")
  if [[ -n $pid && -f $PIDFILE && $pid == "$(cat "$PIDFILE")" ]]; then kill "$pid"; say "stopped Phoenix ($pid) on :$PORT"
  elif [[ -n $pid ]]; then die "something else ($pid) listens on :$PORT, not the rig's Phoenix: left alone"
  else say "nothing listens on :$PORT"; fi
  exit 0
fi

RESET=1
if [[ ${1:-} == --no-reset ]]; then RESET=0; shift; fi
[[ $# -gt 0 ]] || die "name the specs, e.g. journeys/forms.spec.ts:11 (see the header of $0)"

# ── 1. Phoenix ─────────────────────────────────────────────────────────────
export MIX_ENV=test MIX_TEST_PARTITION=_deskrig CC=${CC:-/usr/bin/clang}
TOKEN_FILE="$RIG_DIR/token"
if [[ ! -s $TOKEN_FILE ]]; then
  (umask 077; printf 'bpdeskrig_%s' "$(openssl rand -hex 24)" > "$TOKEN_FILE")
fi
RIG_TOKEN=$(cat "$TOKEN_FILE")
export RIG_TOKEN RIG_DATASET=$DATASET

pid=$(listener "$PORT")
if [[ -n $pid && ! ( -f $PIDFILE && $pid == "$(cat "$PIDFILE")" ) ]]; then
  die "port $PORT is taken by another process ($pid). Set RIG_PORT to a free port."
fi

# The scope is written by the same build Phoenix runs, so build first (quiet), then seed.
(cd "$API" && mix compile >"$RIG_DIR/compile.log" 2>&1) || { tail -30 "$RIG_DIR/compile.log" >&2; die "mix compile failed (log: $RIG_DIR/compile.log)"; }
(cd "$API" && mix ecto.create --quiet >/dev/null 2>&1 || true)
(cd "$API" && mix ecto.migrate --quiet >"$RIG_DIR/migrate.log" 2>&1) || { tail -30 "$RIG_DIR/migrate.log" >&2; die "migrate failed"; }
scope=$(cd "$API" && mix run ../scripts/desk-rig-local/seed.exs 2>"$RIG_DIR/seed.log" | grep '^RIG_SCOPE ' || true)
[[ -n $scope ]] || { tail -30 "$RIG_DIR/seed.log" >&2; die "the scope seed failed (log: $RIG_DIR/seed.log)"; }
read -r _ WORKSPACE PROJECT <<<"$scope"

if [[ -z $(listener "$PORT") ]]; then
  say "starting Phoenix on :$PORT (log: $RIG_DIR/phoenix.log)"
  (cd "$API" && PORT=$PORT PHX_SERVER=true nohup mix phx.server >"$RIG_DIR/phoenix.log" 2>&1 &)
  for _ in $(seq 1 120); do
    [[ -n $(listener "$PORT") ]] && break
    sleep 1
  done
  pid=$(listener "$PORT")
  [[ -n $pid ]] || { tail -30 "$RIG_DIR/phoenix.log" >&2; die "Phoenix did not listen on :$PORT within 120 s"; }
  echo "$pid" >"$PIDFILE"
fi
curl -sf -o /dev/null "$URL/login" || die "Phoenix on :$PORT does not answer /login"
say "Phoenix $URL, scope /w/$WORKSPACE/p/$PROJECT/d/$DATASET"

# ── 2. barkpark-studio worktree, without .env ───────────────────────────────
[[ -d $STUDIO_REPO/.git || -f $STUDIO_REPO/.git ]] || die "no barkpark-studio clone at $STUDIO_REPO (set STUDIO_REPO)"
git -C "$STUDIO_REPO" fetch -q origin
if [[ ! -e $STUDIO_WT ]]; then
  git -C "$STUDIO_REPO" worktree add -q --detach "$STUDIO_WT" "$STUDIO_REF"
else
  [[ -z $(git -C "$STUDIO_WT" status --porcelain --untracked-files=no) ]] || die "$STUDIO_WT has local changes: commit or drop them first"
  git -C "$STUDIO_WT" checkout -q --detach "$STUDIO_REF"
fi
for f in .env .e2e-lane-tokens.json; do
  [[ ! -e $STUDIO_WT/$f ]] || die "$STUDIO_WT/$f exists. It can point the run at a remote host: remove it."
done
if [[ ! -e $STUDIO_WT/e2e/node_modules ]]; then
  if [[ -d $STUDIO_REPO/e2e/node_modules ]]; then ln -s "$STUDIO_REPO/e2e/node_modules" "$STUDIO_WT/e2e/node_modules"
  else (cd "$STUDIO_WT/e2e" && pnpm install --frozen-lockfile >/dev/null) || die "pnpm install in $STUDIO_WT/e2e failed"; fi
fi
say "barkpark-studio $(git -C "$STUDIO_WT" rev-parse --short=10 HEAD) at $STUDIO_WT"

# ── 3. Seed, then the specs ─────────────────────────────────────────────────
export BARKPARK_URL=$URL BARKPARK_WORKSPACE=$WORKSPACE BARKPARK_PROJECT=$PROJECT BARKPARK_DATASET=$DATASET
export BARKPARK_TOKEN=$RIG_TOKEN DESK_PORT STUDIO_DEV_TOKENS_FILE="$RIG_DIR/dev-tokens.json"
unset SANITY_TOKEN SANITY_AUTH_TOKEN BARKPARK_ADMIN_TOKEN BARKPARK_APP_TOKEN BARKPARK_SERVICE_TOKEN CI
[[ $BARKPARK_URL == http://localhost:* ]] || die "refusing a non-local BARKPARK_URL"

cd "$STUDIO_WT/e2e"
if [[ $RESET == 1 ]]; then
  say "seeding $DATASET (log: $RIG_DIR/reset.log)"
  node run.mjs reset >"$RIG_DIR/reset.log" 2>&1 || { tail -30 "$RIG_DIR/reset.log" >&2; die "node run.mjs reset failed"; }
fi
REPORT="$RIG_DIR/report.json"
say "running: $* (JSON report: $REPORT)"
set +e
PLAYWRIGHT_JSON_OUTPUT_NAME="$REPORT" node run.mjs desk "$@" --reporter=list,json
rc=$?
set -e
if [[ -s $REPORT ]]; then
  node -e '
    const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const walk = (s, out) => { for (const sp of s.specs || []) for (const t of sp.tests) out.push([t.status, `${sp.file}:${sp.line} ${sp.title}`]); for (const c of s.suites || []) walk(c, out); return out; };
    const ran = r.suites.flatMap((s) => walk(s, []));
    for (const [st, name] of ran) console.error(`desk-rig: ${st === "expected" ? "PASS" : st.toUpperCase()} ${name}`);
    const named = process.argv.slice(2).filter((a) => /\.spec\.ts/.test(a)).length;
    if (ran.length < named) console.error(`desk-rig: ${named} specs named, ${ran.length} tests ran: a line moved, or a spec is @evidence/@baseline (set EVIDENCE=1)`);
  ' "$REPORT" "$@"
fi
exit $rc
