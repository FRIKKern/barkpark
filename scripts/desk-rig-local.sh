#!/usr/bin/env bash
# desk-rig-local.sh: run barkpark-studio's e2e specs against THIS checkout's Phoenix desk,
# all on this machine. One command, no remote host anywhere.
#
#   heavy scripts/desk-rig-local.sh journeys/forms.spec.ts:11 journeys/groups.spec.ts:6  # lineref-ok, Playwright line filters
#   RIG_NAME=wp1 RIG_PORT=4270 RIG_DESK_PORT=3270 RIG_DATASET=e2e-wp1-desk \
#     heavy scripts/desk-rig-local.sh journeys/refs-used-in.spec.ts
#   EVIDENCE=1 heavy scripts/desk-rig-local.sh journeys/conditional.spec.ts:18  # an @evidence spec; lineref-ok, a line filter
#   RIG_BULK=1 heavy scripts/desk-rig-local.sh journeys/big-list.spec.ts        # + 5,000 bulk docs
#   scripts/desk-rig-local.sh --keep <specs>   # leave Phoenix and its database up afterwards
#   scripts/desk-rig-local.sh --stop           # stop a kept run (same RIG_NAME) and drop its DB
#
# One run, start to end:
#   1. Refuses when the port or the desk port is taken, or the run's database has open sessions.
#   2. Phoenix from this checkout's api/ (MIX_ENV=test, the test build), on RIG_PORT, with the
#      database barkpark_test_deskrig_<RIG_NAME> (MIX_TEST_PARTITION=_deskrig_<RIG_NAME>), created
#      fresh and marked with a COMMENT. Never the checkout's own test database, so nothing leaks
#      into `mix test`; a database without the mark is never dropped.
#   3. The scope (scripts/desk-rig-local/seed.exs): default workspace and project, RIG_DATASET,
#      an admin token. The token stays in the run's dir (mode 600) and is never printed.
#   4. A barkpark-studio worktree for the run (origin/main, no .env, no lane tokens), so nothing
#      in barkpark-studio/.env (it names a remote host) reaches the run: run.mjs loads ../.env
#      for every key not already set, and this worktree has none.
#   5. `node run.mjs reset` (fixture schemas and data), RIG_BULK=1 adds scripts/seed-bulk.mjs,
#      then `node run.mjs desk <specs>`: list output, a JSON report, PASS/FAIL per test.
#   6. Stops Phoenix and drops barkpark_test_deskrig_<RIG_NAME> by that exact name (unless --keep).
#   Exit: Playwright's, or 3 when fewer tests ran (not skipped) than spec files/lines were named.
#
# A spec tagged @evidence or @baseline is skipped unless EVIDENCE=1 (or BASELINE=1) is set
# (playwright.config.ts grepInvert); a spec:line that no longer starts a test runs nothing.
# Both show as fewer tests than specs named: the script says so and exits 3.
#
# Env (all optional; one RIG_NAME per concurrent run):
#   RIG_NAME=local          names the database, the run dir and the barkpark-studio worktree
#   RIG_PORT=4637           Phoenix         RIG_DESK_PORT=3237   the desk proxy (/structure)
#   RIG_CODELISTS=1         the boot codelist seeders (ONIX, Thema), off in config/test.exs; 0 skips
#                           them (a few seconds faster; codelist specs then fail).
#   RIG_POOL_SIZE=5         Phoenix's Repo pool, a plain one (scripts/desk-rig-local/serve.exs), not
#                           the test Sandbox. Small on purpose: several rigs at once ran the Mini's
#                           Postgres out of clients.
#   RIG_DATASET=e2e-local-desk              an e2e-* dataset (seed-bulk wants e2e-local or e2e-local-*)
#   RIG_DIR=<api>/_build/desk-rig-<RIG_NAME>               logs, token, report.json
#   STUDIO_REPO=<checkout>/../barkpark-studio              the clone the worktree is made from
#   STUDIO_WT=<STUDIO_REPO>-wt-deskrig-<RIG_NAME>          the worktree the specs run from
#   RIG_STUDIO_REF=origin/main                             what that worktree is set to each run
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
API="$ROOT/api"
NAME=${RIG_NAME:-local}
[[ $NAME =~ ^[a-z0-9_]{1,30}$ ]] || { echo "desk-rig: RIG_NAME is lowercase letters, digits and _ (got '$NAME')" >&2; exit 1; }
PORT=${RIG_PORT:-4637}
DESK_PORT=${RIG_DESK_PORT:-3237}
DATASET=${RIG_DATASET:-e2e-local-desk}
DB="barkpark_test_deskrig_$NAME"
MARK="desk-rig-local $NAME"
RIG_DIR=${RIG_DIR:-$API/_build/desk-rig-$NAME}
STUDIO_REPO=${STUDIO_REPO:-$(cd "$ROOT/.." && pwd)/barkpark-studio}
STUDIO_WT=${STUDIO_WT:-$STUDIO_REPO-wt-deskrig-$NAME}
STUDIO_REF=${RIG_STUDIO_REF:-origin/main}
URL="http://localhost:$PORT"
PSQL=(psql -h localhost -U postgres -d postgres -qtAX)
export PGPASSWORD=${PGPASSWORD:-postgres}

say() { printf 'desk-rig: %s\n' "$*" >&2; }
die() { say "$*"; exit 1; }
# The first pid listening on a port, or nothing. No pipe: a `| head` here could kill lsof
# with SIGPIPE under pipefail (scripts/pipefail-sigpipe-scan.sh).
listener() {
  local pids
  pids=$(lsof -nP -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null) || true
  printf '%s' "${pids%%$'\n'*}"
}
sessions() { "${PSQL[@]}" -c "select count(*) from pg_stat_activity where datname = '$DB'"; }
# "absent", "ours" (it carries this run's COMMENT) or "foreign".
db_state() {
  local c
  c=$("${PSQL[@]}" -c "select coalesce(shobj_description(oid, 'pg_database'), '') from pg_database where datname = '$DB'")
  [[ -z $("${PSQL[@]}" -c "select 1 from pg_database where datname = '$DB'") ]] && { echo absent; return; }
  [[ $c == "$MARK" ]] && echo ours || echo foreign
}

[[ $DATASET =~ ^e2e-[a-z0-9][a-z0-9-]*$ ]] || die "RIG_DATASET must be an e2e-* dataset, not '$DATASET'"
mkdir -p "$RIG_DIR"
PIDFILE="$RIG_DIR/phoenix.pid"

stop_rig() {
  local pid
  pid=$(listener "$PORT")
  if [[ -n $pid && -f $PIDFILE && $pid == "$(cat "$PIDFILE")" ]]; then
    kill "$pid"
    for _ in $(seq 1 30); do [[ -z $(listener "$PORT") ]] && break; sleep 1; done
    say "stopped Phoenix ($pid) on :$PORT"
  fi
  rm -f "$PIDFILE"
  case $(db_state) in
    ours) "${PSQL[@]}" -c "drop database \"$DB\"" && say "dropped database $DB" ;;
    foreign) say "database $DB has no desk-rig mark: left alone" ;;
  esac
}

if [[ ${1:-} == --stop ]]; then stop_rig; exit 0; fi
KEEP=0
if [[ ${1:-} == --keep ]]; then KEEP=1; shift; fi
[[ $# -gt 0 ]] || die "name the specs, e.g. journeys/<name>.spec.ts or journeys/<name>.spec.ts:<line> (see the header of $0)"
# The specs drive a browser: refuse on a no-browser machine before Phoenix starts.
node -e 'import(process.argv[1]).then((m) => m.assertBrowserAllowed()).catch((e) => { console.error(e.message); process.exit(1); })' \
  "$ROOT/tooling/chrome/no-browser.mjs" || exit 1

# ── 1. Refuse what another run holds ────────────────────────────────────────
for p in "$PORT" "$DESK_PORT"; do
  pid=$(listener "$p")
  [[ -z $pid ]] || die "port $p is taken (pid $pid). Pick another RIG_PORT / RIG_DESK_PORT, or RIG_NAME=$NAME $0 --stop if it is a kept run of yours."
done
[[ $(sessions) == 0 ]] || die "database $DB has open sessions: another run named '$NAME'? Set RIG_NAME."
[[ $(db_state) != foreign ]] || die "database $DB exists without the desk-rig mark: not ours, so not dropped. Set another RIG_NAME."

# ── 2. Phoenix on a fresh database ──────────────────────────────────────────
export MIX_ENV=test MIX_TEST_PARTITION="_deskrig_$NAME" CC=${CC:-/usr/bin/clang}
export RIG_POOL_SIZE=${RIG_POOL_SIZE:-5}
export BARKPARK_TEST_POOL_SIZE=$RIG_POOL_SIZE
(umask 077; printf 'bpdeskrig_%s' "$(openssl rand -hex 24)" > "$RIG_DIR/token")
RIG_TOKEN=$(cat "$RIG_DIR/token")
export RIG_TOKEN RIG_DATASET=$DATASET

[[ $KEEP == 1 ]] || trap 'stop_rig' EXIT
# A kept or crashed run of this name left its (marked) database: start fresh. Foreign ones refused above.
[[ $(db_state) != ours ]] || "${PSQL[@]}" -c "drop database \"$DB\"" >/dev/null
(cd "$API" && mix compile >"$RIG_DIR/compile.log" 2>&1) || { tail -30 "$RIG_DIR/compile.log" >&2; die "mix compile failed (log: $RIG_DIR/compile.log)"; }
(cd "$API" && mix ecto.create --quiet >"$RIG_DIR/migrate.log" 2>&1) || { tail -30 "$RIG_DIR/migrate.log" >&2; die "create of $DB failed"; }
"${PSQL[@]}" -c "comment on database \"$DB\" is '$MARK'"
(cd "$API" && mix ecto.migrate --quiet >>"$RIG_DIR/migrate.log" 2>&1) || { tail -30 "$RIG_DIR/migrate.log" >&2; die "migrate of $DB failed"; }
# Twice: once on the Mini the app's boot came back `killed` and the next try was fine.
for _ in 1 2; do
  scope=$(cd "$API" && mix run ../scripts/desk-rig-local/seed.exs 2>"$RIG_DIR/seed.log" | grep '^RIG_SCOPE ' || true)
  [[ -z $scope ]] || break
done
[[ -n $scope ]] || { tail -30 "$RIG_DIR/seed.log" >&2; die "the scope seed failed (log: $RIG_DIR/seed.log)"; }
read -r _ WORKSPACE PROJECT <<<"$scope"

say "starting Phoenix on :$PORT, database $DB, pool $RIG_POOL_SIZE (log: $RIG_DIR/phoenix.log)"
(cd "$API" && PORT=$PORT PHX_SERVER=true nohup mix run --no-start --no-halt ../scripts/desk-rig-local/serve.exs >"$RIG_DIR/phoenix.log" 2>&1 &)
for _ in $(seq 1 120); do [[ -n $(listener "$PORT") ]] && break; sleep 1; done
pid=$(listener "$PORT")
[[ -n $pid ]] || { tail -30 "$RIG_DIR/phoenix.log" >&2; die "Phoenix did not listen on :$PORT within 120 s"; }
echo "$pid" >"$PIDFILE"
curl -sf -o /dev/null "$URL/login" || die "Phoenix on :$PORT does not answer /login"

# ── 3. barkpark-studio worktree, without .env ───────────────────────────────
[[ -e $STUDIO_REPO/.git ]] || die "no barkpark-studio clone at $STUDIO_REPO (set STUDIO_REPO)"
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

# ── 4. Seed, then the specs ─────────────────────────────────────────────────
export BARKPARK_URL=$URL BARKPARK_WORKSPACE=$WORKSPACE BARKPARK_PROJECT=$PROJECT BARKPARK_DATASET=$DATASET
export BARKPARK_TOKEN=$RIG_TOKEN DESK_PORT STUDIO_DEV_TOKENS_FILE="$RIG_DIR/dev-tokens.json"
unset SANITY_TOKEN SANITY_AUTH_TOKEN SANITY_STUDIO_DATASET BARKPARK_ADMIN_TOKEN BARKPARK_APP_TOKEN BARKPARK_SERVICE_TOKEN CI
[[ $BARKPARK_URL == http://localhost:* ]] || die "refusing a non-local BARKPARK_URL"
say "BARKPARK_URL=$BARKPARK_URL  scope /w/$WORKSPACE/p/$PROJECT/d/$DATASET  desk http://localhost:$DESK_PORT/structure"
say "barkpark-studio $(git -C "$STUDIO_WT" rev-parse --short=10 HEAD) at $STUDIO_WT; barkpark $(git -C "$ROOT" rev-parse --short=10 HEAD)"

cd "$STUDIO_WT/e2e"
say "seeding $DATASET (log: $RIG_DIR/reset.log)"
node run.mjs reset >"$RIG_DIR/reset.log" 2>&1 || { tail -30 "$RIG_DIR/reset.log" >&2; die "node run.mjs reset failed"; }
if [[ ${RIG_BULK:-} == 1 ]]; then
  say "seeding the bulk docs (log: $RIG_DIR/bulk.log)"
  node ../scripts/seed-bulk.mjs >"$RIG_DIR/bulk.log" 2>&1 || { tail -30 "$RIG_DIR/bulk.log" >&2; die "seed-bulk failed"; }
fi
REPORT="$RIG_DIR/report.json"
say "running: $* (JSON report: $REPORT)"
set +e
PLAYWRIGHT_JSON_OUTPUT_NAME="$REPORT" node run.mjs desk "$@" --reporter=list,json
rc=$?
set -e
if [[ -s $REPORT ]]; then
  set +e
  node -e '
    const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const walk = (s, out) => { for (const sp of s.specs || []) for (const t of sp.tests) out.push([t.status, `${sp.file}:${sp.line} ${sp.title}`]); for (const c of s.suites || []) walk(c, out); return out; };
    const all = r.suites.flatMap((s) => walk(s, []));
    for (const [st, name] of all) console.error(`desk-rig: ${st === "expected" ? "PASS" : st.toUpperCase()} ${name}`);
    const ran = all.filter(([st]) => st !== "skipped").length;
    const named = process.argv.slice(2).filter((a) => /\.spec\.ts/.test(a)).length;
    if (ran < named) {
      console.error(`desk-rig: FAIL ${named} specs named, ${ran} tests ran (skipped ones not counted): a line moved, a test is skipped, or a spec is @evidence/@baseline (set EVIDENCE=1)`);
      process.exit(3);
    }
  ' "$REPORT" "$@"
  short=$?
  set -e
  [[ $short == 0 || $rc != 0 ]] || rc=$short
elif [[ $rc == 0 ]]; then
  say "FAIL no report at $REPORT"; rc=3
fi
[[ $KEEP == 0 ]] || say "kept: Phoenix on :$PORT, database $DB. End it with RIG_NAME=$NAME $0 --stop"
exit $rc
