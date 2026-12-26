#!/usr/bin/env bash
#
# deploy-rebuild.sh — THE legacy single-box rebuild engine (build-aside-and-swap).
#
# Called by all three deploy writers so they can never race each other:
#   .githooks/post-merge      (git-pull deploy)
#   make rebuild              (manual)
#   scripts/self-update.sh    (admin endpoint POST /v1/admin/self-update)
# Blue/green slot boxes never get here — deploy/instance-deploy.sh owns those
# (each caller guards on .slots; the guard below is defense in depth).
#
# Sequence: repo-local flock (ONE builder; all callers share api/_build_next)
# → full from-scratch build ASIDE (Golden Rules 1-2 hold: fresh HEEx, forced
# deps.compile — we nuke and rebuild the entire aside root, just not the live
# one) → ecto.migrate on the NEW code (old build still serving; a failure
# ABORTS the swap — fail closed, exit 13, mirroring instance-deploy.sh's
# migrate arm) → swap into api/_build/prod → non-fatal Go TUI build →
# non-fatal barkpark-agent rebuild+restart → restart LAST.
#
# Restart-last is deliberate: in the endpoint flow this script is a child of
# barkpark.service, and systemd SIGTERMs the whole cgroup on stop — including
# this script. The queued restart still completes under PID 1 and the box
# comes back on the new code, but NOTHING meaningful may run after the
# restart line (this is why the TUI build moved BEFORE it; it is if-guarded,
# so a Go failure cannot abort the restart — the past half-deploy incident
# stays fixed).
#
# THE ONE THING THAT DOES FOLLOW THE RESTART is the health probe, and it is
# allowed to because it makes no claim it has not measured. `systemctl restart`
# returning 0 means systemd ACCEPTED the unit — never that the app serves; the
# old "Done. Service restarted." descended from nothing but that acceptance.
# The probe is the shape already proven in deploy/instance-deploy.sh (a bounded
# `curl -w %{http_code}` == 200 loop with a typed refusal). In the endpoint flow
# the cgroup SIGTERM may kill the probe mid-loop — that prints NO receipt at
# all, which is silence, not a false claim, and is the correct failure mode.
#
# Since task-15e2eb3aa36b240b the engine runs under scripts/build-guard.sh, in
# its own systemd scope outside barkpark.service's cgroup. Where that scope
# exists the restart below no longer kills this script, and the health probe
# runs to its end. Where it does not (no systemd-run), the old cgroup rule
# above still holds. The engine also takes the CI-built artifact for this sha
# when one matches the box's runtime, and compiles only when none does.
#
# Exit codes: 0 deployed (or service simply not running) · 1 build failed
# (api/_build/prod untouched, still restartable, NO restart) · 13 migrate
# failed (same guarantee: swap aborted, old code keeps serving, NO restart —
# instance-deploy.sh's exit-13 convention) · 15 RESTART UNVERIFIED (the swap
# and the migrate SUCCEEDED and the new build IS installed; systemd accepted
# the restart and the app never answered 200 — do not report this as a build
# failure) · 3 slot box · 16-20 and 25 only with a chosen version.
#
# DEPLOY_VERSION=<full commit sha | vX.Y.Z> installs that version instead of what
# the checkout holds (scripts/lib/chosen-version.sh has the rules and the exit
# codes). It is looked up, judged and checked out under the lock below, so two
# runs with different choices cannot build each other's commit. Three things
# differ from a run without a choice, and nothing else:
#   * the running version is kept until the chosen one has answered healthy as
#     itself. If a build, a migrate or the start fails, the previous version is
#     put back; after a failed start that is exit 19. Migrations stay applied;
#   * the restart and its health check come BEFORE the optional builds (client,
#     wasm, static siblings, agent), so a slow one cannot delay the new version.
#     A time limit on each would still add up in front of the restart;
#   * the run ends by asking the server which commit it serves, and fails unless
#     that is the chosen one. The service is started if it was down.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO="$PWD"

if [ -d "$REPO/.slots" ]; then
  echo "[deploy-rebuild] blue/green slot layout detected — use deploy/instance-deploy.sh"
  exit 3
fi

load_version_rules() {
  version_log() { echo "[deploy-rebuild] $*"; }
  if [ ! -r scripts/lib/chosen-version.sh ]; then
    version_log "refusing: this checkout has no scripts/lib/chosen-version.sh, which holds the rules for a chosen version (DEPLOY_VERSION) and for finishing one that was cut off. Put it in place first. Nothing was changed."
    exit 16
  fi
  . scripts/lib/chosen-version.sh
}
if [ -n "${DEPLOY_VERSION+set}" ]; then load_version_rules; version_check_request; fi

# Run the whole engine under scripts/build-guard.sh (task-15e2eb3aa36b240b):
# its own systemd scope OUTSIDE barkpark.service's cgroup, a memory cap, low CPU
# and IO priority, one BEAM scheduler per mix process, and output through a log
# file. Before this, the endpoint flow ran the compile inside the service's
# cgroup with no cap: on the 2-core box gyl each restart of the service killed
# the build, and the deploy never landed. Under the guard a service restart no
# longer reaches the build, and the build's memory cannot push the serving BEAM
# out. The guard execs in place, so the pid the runner recorded stays ours.
# Here, not in self-update.sh, so a box whose OLD self-update.sh execs the NEW
# copy of this file is guarded on its first fixed deploy. BP_BUILD_GUARD=0
# opts out; a checkout without the guard (the hermetic harnesses) runs as before.
if [ "${BP_BUILD_GUARDED:-0}" != 1 ] && [ "${BP_BUILD_GUARD:-1}" != 0 ] && [ -f scripts/build-guard.sh ]; then
  exec bash scripts/build-guard.sh bash scripts/deploy-rebuild.sh "$@"
fi

# Source ASDF (Hetzner needs the shims) + .env, exactly like the hook did.
# The prefix is overridable ONLY so the hermetic harness
# (scripts/deploy-receipt-failure.test.sh) can keep a real Go/Elixir toolchain
# from reaching around its stub PATH. Prod never sets it — the default is the
# byte-identical prod prefix.
export PATH="${BP_DEPLOY_PATH_PREFIX:-/root/.asdf/bin:/root/.asdf/shims:/usr/local/go/bin}:$PATH"
if [ -f /root/.asdf/asdf.sh ]; then . /root/.asdf/asdf.sh; fi
if [ -f .env ]; then set -a; source .env; set +a; fi
export MIX_ENV=prod

# ONE builder at a time (blocking). Repo-local lock file — NOT /tmp, where
# any local user could pre-create and squat the predictable path forever.
exec 8>"$REPO/.deploy-build.lock"
flock 8

BP_HEALTH_URL="${BP_HEALTH_URL:-http://localhost:4000/status.json}"
VERSION_RECORD="$REPO/.git/barkpark-chosen-version"   # what was asked for and what served, for the last chosen install
version_back="$(git rev-parse HEAD 2>/dev/null || true)"
if [ -f api/_build/kept/state ]; then   # a run with a choice was cut off: finish or undo it before anything else
  load_version_rules
  version_new="$(version_field new)"
  version_finish_interrupted
  # Called to build another commit (a git pull, say): that one, not the old one.
  if [ -z "${DEPLOY_VERSION+set}" ] && [ "${1:-}" != --finish ] && [ "$version_back" != "$version_new" ]; then
    git -c core.hooksPath=/dev/null reset --hard "$version_back"
  fi
  version_back="$(git rev-parse HEAD)"
fi
if [ "${1:-}" = --finish ]; then exit 0; fi   # self-update.sh asks for this before it moves the checkout
version_abandon() { # nothing new is in place: checkout and deps back in step with the build that serves
  if [ -z "${DEPLOY_VERSION+set}" ]; then return 0; fi
  if [ ! -d api/_build/kept ]; then git -c core.hooksPath=/dev/null reset --hard "$version_back" || true
  elif version_put_back; then rm -rf "$VERSION_KEPT"
  else version_log "WARN: the previous version could not be put back (the error is above); the next run goes on from there"; fi
}
if [ -n "${DEPLOY_VERSION+set}" ]; then
  version_resolve
  version_said="$(version_served "$BP_HEALTH_URL")"
  version_running="${version_said:-$(version_of_build api/_build/prod)}"
  version_check_older "${version_running:-$version_back}"   # no server and no build that can tell: judged by the checkout
  if [ "$VERSION_DONE" != "$VERSION_SHA" ]; then
    version_keep_previous "$version_said"
    version_checkout || { version_log "git could not move the checkout to $VERSION_SHA (its error is above)"; version_abandon; exit 11; }
  fi
fi

# ── Machine-readable apply record (flight recorder) ──────────────────────────
# The final `systemctl restart` SIGTERMs this script's own cgroup (see header),
# so the process can never report an apply that dies AT or AFTER the restart
# line — the dooodo 0.2.26 crashloop (171+ boot loops, 42703 at boot) was
# invisible everywhere for exactly this reason. This file is rewritten at every
# phase TRANSITION, so whatever survives on disk names the last phase entered
# and its outcome. `phase=restart outcome=applied` — written immediately before
# the restart line — means "new code swapped + migrated, restart queued": a box
# later found down or crashlooping with that record died post-restart. Wiring a
# consumer (agent beat / check endpoint) is follow-up work; the record is the
# contract. Never fatal: telemetry must not be able to abort a deploy.
# Under the flock on purpose — one builder, one writer.
STATUS_FILE="$REPO/.deploy-status.json"
DEPLOY_SHA="$(git rev-parse HEAD 2>/dev/null || echo unknown)"
# The pid the runner matches this record on: its spawned child's pid. Under
# build-guard.sh this script is a grandchild with a new pid, so the guard hands
# down its own (the runner's child) as BP_DEPLOY_RECORD_PID.
RECORD_PID="${BP_DEPLOY_RECORD_PID:-$$}"
case "$RECORD_PID" in '' | *[!0-9]*) RECORD_PID=$$ ;; esac
write_status() { # $1 = phase (build|migrate|restart), $2 = outcome (running|failed|applied)
  printf '{"engine":"deploy-rebuild","phase":"%s","outcome":"%s","sha":"%s","ts":"%s","pid":%d}\n' \
    "$1" "$2" "$DEPLOY_SHA" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$RECORD_PID" \
    > "$STATUS_FILE.tmp" 2>/dev/null && mv -f "$STATUS_FILE.tmp" "$STATUS_FILE" 2>/dev/null || true
}

if [ -z "${VERSION_DONE:-}" ] || [ "$VERSION_DONE" != "$VERSION_SHA" ]; then   # else a run that was cut off has installed it already
write_status build running
rm -rf api/_build_next

# Prefer the build CI already compiled for this exact sha (release-artifact.yml
# publishes build-<sha> for every api-touching push to main). It lands in
# api/_build_next, so the migrate, swap and restart below run unchanged. Any
# reason it is not usable (404, runtime stamp mismatch, checksum) falls through
# to the on-box compile. BP_PREBUILT=0 skips it (apply-update.sh sets that after
# its own attempt failed, so the same 404 is not fetched twice).
PREBUILT=0
if [ "${BP_PREBUILT:-1}" != 0 ] && [ -f scripts/fetch-prebuilt.sh ] && [ "$DEPLOY_SHA" != unknown ]; then
  echo "[deploy-rebuild] Trying the CI-built artifact for $DEPLOY_SHA..."
  if bash scripts/fetch-prebuilt.sh --into api/_build_next "$DEPLOY_SHA"; then
    PREBUILT=1
  else
    rm -rf api/_build_next
  fi
fi

if [ "$PREBUILT" = 1 ]; then
  echo "[deploy-rebuild] Using the CI-built artifact (api/_build_next — old build keeps serving)."
elif ! {
  echo "[deploy-rebuild] Building Phoenix aside (api/_build_next — old build keeps serving)..."
  (
    cd api &&
      MIX_ENV=prod MIX_BUILD_ROOT=_build_next mix deps.get &&
      MIX_ENV=prod MIX_BUILD_ROOT=_build_next mix deps.compile --force &&
      MIX_ENV=prod MIX_BUILD_ROOT=_build_next mix compile
  )
}; then
  echo "[deploy-rebuild] BUILD FAILED — api/_build/prod is untouched and still restartable. NOT restarting."
  write_status build failed
  version_abandon
  exit 1
fi

# Migrate BEFORE the swap, on the NEW code: MIX_BUILD_ROOT=_build_next runs the
# freshly compiled migrations while api/_build/prod (the old build) is untouched
# and the old BEAM keeps serving. Every other deploy lane migrates
# (instance-deploy.sh:722 with hard revert + exit 13, bake-server-image.sh:155,
# setup deploy.sh:279); this engine skipping it is what bricked dooodo on
# 0.2.25→0.2.26 (schema_definitions.singleton shipped, migrate never ran, the
# box crashlooped on 42703 at boot). FAIL CLOSED: a failed migrate aborts the
# swap — no new build, no restart, the old code keeps serving — the closest this
# build-aside engine can get to instance-deploy's revert semantics without a
# slot to fall back to.
echo "[deploy-rebuild] Migrating (new code, old build still serving)..."
write_status migrate running
if ! (cd api && MIX_ENV=prod MIX_BUILD_ROOT=_build_next mix ecto.migrate); then
  echo "[deploy-rebuild] MIGRATE FAILED — swap aborted; api/_build/prod (old code) is untouched and keeps serving. NOT restarting."
  write_status migrate failed
  version_abandon
  exit 13
fi

# Residual risk (documented): a crash between this rm and mv loses the old
# build too — a seconds-wide window the slot path doesn't have. The running
# BEAM keeps serving from memory either way.
echo "[deploy-rebuild] Build + migrate OK — swapping into api/_build/prod..."
if [ -n "${DEPLOY_VERSION+set}" ] && [ -d api/_build/kept ]; then mv api/_build/prod "$VERSION_KEPT/prod"; fi
rm -rf api/_build/prod
mkdir -p api/_build
mv api/_build_next/prod api/_build/prod
rm -rf api/_build_next
rm -f "$VERSION_RECORD"
if [ -z "${DEPLOY_VERSION+set}" ]; then rm -rf api/_build/kept; fi   # at most the note that the old version was down
fi

# The optional builds, in functions so that a chosen version can run them after
# its restart. Without a choice they run in this order before it, as always.
build_clients() {
# Go TUI client — NON-FATAL by design (the server runs the API, not the TUI).
# Before the restart on purpose: after it we may not exist (cgroup kill).
echo "[deploy-rebuild] Building Go TUI client (non-fatal)..."
if command -v go > /dev/null 2>&1; then
  # NO `go mod tidy` here (removed 2026-10-03): it rewrote the TRACKED go.mod /
  # go.sum under the box's Go, and that churn made the NEXT self-update's
  # --ff-only merge abort on every box. The committed go.sum is complete — CI
  # builds from it — so a plain (read-only module mode) build is enough.
  if go build -o bin/barkpark-tui ./cmd/barkpark; then
    echo "[deploy-rebuild] Go TUI client built."
  else
    echo "[deploy-rebuild] WARN: Go TUI client build failed — API deploy unaffected."
  fi
else
  echo "[deploy-rebuild] go not found — skipping TUI client build."
fi

# pdrender→TUI wasm the paper reader lazy-loads (/assets/bp-pdrender.wasm.gz).
# NON-FATAL, same discipline as the TUI build above, and BEFORE the restart for
# the same cgroup-kill reason. Build-at-deploy is what lets us drop the committed
# blob from git without ever leaving the live reader without it: every deploy
# regenerates it into api/priv/static/assets/ (served by Plug.Static at /assets/).
# `make wasm` pins its own Go toolchain via GOTOOLCHAIN, independent of the
# system go used for the TUI build.
echo "[deploy-rebuild] Building pdrender wasm (non-fatal)..."
if command -v go > /dev/null 2>&1; then
  if make wasm; then
    echo "[deploy-rebuild] pdrender wasm built."
  else
    echo "[deploy-rebuild] WARN: pdrender wasm build failed — API deploy unaffected (reader TUI view degrades to its fallback)."
  fi
else
  echo "[deploy-rebuild] go not found — skipping pdrender wasm build."
fi

}
compress_assets() {
# Precompressed .gz / .br siblings for the committed static assets — NON-FATAL,
# and BEFORE the restart for the same cgroup-kill reason as the builds above.
# Plug.Static and BarkparkWeb.Plugs.StaticAssets answer Content-Encoding only
# when a sibling sits next to the file with the file's own mtime, and nothing
# else on these boxes compresses (Caddy is a bare reverse_proxy). The slot path
# has built them since task-c154d0d6f4be1cf6 (sync_static_siblings in
# deploy/instance-deploy.sh, same rules as here); this engine never did, so
# every Studio page on a single box (gyl) shipped its JS and CSS uncompressed:
# bp-paper-editor.bundle.js 991 KB where a slot box sends 295 KB
# (task-cca3c6d48e57097e). Rules, kept equal to the slot path: a sibling counts
# as current only while its mtime equals its source's (touch -r), a stale one is
# rebuilt, an orphan is removed, and one that fails to build is deleted so its
# file is served uncompressed (larger, never wrong). .br only where a brotli
# binary exists. Only *.js / *.css: bp-pdrender.wasm.gz is `make wasm`'s own.
STATIC_ASSETS_DIR="${BP_STATIC_ASSETS_DIR:-$REPO/api/priv/static/assets}"
sync_static_siblings() {
  local f s enc rebuilt=0 current=0 failed=0
  [ -d "$STATIC_ASSETS_DIR" ] || return 0
  for s in "$STATIC_ASSETS_DIR"/*.js.gz "$STATIC_ASSETS_DIR"/*.css.gz "$STATIC_ASSETS_DIR"/*.js.br "$STATIC_ASSETS_DIR"/*.css.br; do
    [ -e "$s" ] || continue
    [ -f "${s%.*}" ] || rm -f "$s"
  done
  for f in "$STATIC_ASSETS_DIR"/*.js "$STATIC_ASSETS_DIR"/*.css; do
    [ -f "$f" ] || continue
    for enc in gz br; do
      s="$f.$enc"
      if [ -f "$s" ] && [ ! "$s" -nt "$f" ] && [ ! "$s" -ot "$f" ]; then current=$((current + 1)); continue; fi
      rm -f "$s" "$s.tmp"
      if [ "$enc" = br ]; then
        command -v brotli > /dev/null 2>&1 || continue
        nice -n 19 brotli -q 11 -c "$f" > "$s.tmp"
      else
        nice -n 19 gzip -9 -n -c "$f" > "$s.tmp"
      fi
      if [ $? -eq 0 ] && touch -r "$f" "$s.tmp" && mv -f "$s.tmp" "$s"; then
        rebuilt=$((rebuilt + 1))
      else
        rm -f "$s.tmp"; failed=$((failed + 1))
      fi
    done
  done
  echo "[deploy-rebuild] static siblings: $rebuilt rebuilt, $current current, $failed failed (served uncompressed)$(command -v brotli > /dev/null 2>&1 || echo ', no brotli: .gz only')"
  return 0
}
echo "[deploy-rebuild] Building precompressed static siblings (non-fatal)..."
sync_static_siblings || echo "[deploy-rebuild] WARN: static sibling build failed — assets are served uncompressed."

}
refresh_agent() {
# On-box monitoring agent — rebuilt from the just-deployed code, NON-FATAL, and
# BEFORE the restart for the same cgroup-kill reason as the two builds above.
# Lifted from deploy/instance-deploy.sh:806-830, which is the ONLY lane that has
# ever built barkpark-agent — so on every box that self-updates instead of being
# re-provisioned, the agent binary is frozen at warm-pool arm time and any new
# vital it learns to report stays dark forever (measured: `cpu_cores` present in
# 1 of 6 fleet binaries, with `load1` present in 6 of 6 as the non-vacuous
# control). Blessing a fresher release tag cannot fix that: no self-update path
# builds the agent at all.
#
# Only touches boxes the provisioner ARMED with the agent (its token file
# exists); a plain/legacy box is left alone. The control/health URLs live in
# /etc/barkpark/agent.env from provision time, so this needs no knowledge of
# them. The whole sequence is an `if` condition, so under `set -e` a monitoring
# hiccup still cannot fail the deploy.
if [ -f /etc/barkpark/agent.token ]; then
  echo "[deploy-rebuild] Refreshing barkpark-agent (monitoring beat, non-fatal)..."
  # RESTART, never `enable --now`: `--now` is `start`, a NO-OP on an already-
  # active unit, so systemd never re-execs and the running agent keeps serving
  # the DELETED inode of the binary we just replaced (measured 29h stale on
  # guerrilla — the bug #9823 fixed for the slot path).
  # Build to a tmpdir and `install` (not `go build -o` straight onto the live
  # path): install(1) unlinks first, so a RUNNING barkpark-agent never
  # ETXTBSY-blocks its own refresh — the idiom instance-deploy.sh's barkpark-mcp
  # block established (dr-w4-bl-agent-build-in-place-can-etxtbsy).
  AGENT_TMPD="$(mktemp -d)"
  if command -v go > /dev/null 2>&1 &&
    go build -o "$AGENT_TMPD/barkpark-agent" ./cmd/barkpark-agent &&
    install -m 0755 "$AGENT_TMPD/barkpark-agent" /usr/local/bin/barkpark-agent &&
    rm -rf "$AGENT_TMPD" &&
    install -m 0644 deploy/systemd/barkpark-agent.service /etc/systemd/system/barkpark-agent.service &&
    systemctl daemon-reload &&
    systemctl enable barkpark-agent > /dev/null 2>&1 &&
    systemctl restart barkpark-agent; then
    echo "[deploy-rebuild] barkpark-agent rebuilt, enabled + restarted."
  else
    echo "[deploy-rebuild] WARN: barkpark-agent refresh failed — the old agent keeps beating until the next deploy."
  fi
fi

}

if [ -n "${DEPLOY_VERSION+set}" ]; then
  version_drop_stale_siblings "${BP_STATIC_ASSETS_DIR:-$REPO/api/priv/static/assets}"
  if [ "$VERSION_DONE" = "$VERSION_SHA" ]; then
    version_confirm "$(version_served "$BP_HEALTH_URL")" "$VERSION_RECORD" || exit 18
    write_status restart applied
  else
    echo "[deploy-rebuild] Restarting service..."
    version_start "$VERSION_RECORD"
  fi
  version_log "the optional builds run now, with the chosen version already serving"
  { build_clients; compress_assets; refresh_agent; } || true
  version_confirm "$(version_served "$BP_HEALTH_URL")" "$VERSION_RECORD" || exit 18
  exit 0
fi
build_clients
compress_assets
refresh_agent

# Restart LAST — see the header comment. Nothing may follow this block.
# The record goes down BEFORE the restart because nothing after it may run:
# outcome=applied here means "swapped + migrated, restart queued", not "boot
# verified" — post-restart death is exactly what a consumer of this file
# detects (applied record + box not serving the recorded sha).
write_status restart applied

# The probe target ($BP_HEALTH_URL, set above) and its bound. Defaults are the prod values; the harness
# shrinks the loop so the refusal arm is provable in ~0s.
# /status.json, NOT /api/schemas: the legacy route carries a published
# `sunset: Wed, 31 Dec 2026 23:59:59 GMT` (BarkparkWeb.Plugs.LegacyDeprecation),
# and this loop GATES on `= 200`, so on removal day a healthy box would exit 15
# on every deploy. /status.json is `pipe_through(:api)` only and is strictly
# stronger: Status.health/0 runs bare Repo.all/1, so a dead DB is a 500, not a 200.
BP_HEALTH_ATTEMPTS="${BP_HEALTH_ATTEMPTS:-40}"
BP_HEALTH_SLEEP="${BP_HEALTH_SLEEP:-3}"

if systemctl is-active barkpark > /dev/null 2>&1; then
  echo "[deploy-rebuild] Restarting service..."
  sudo systemctl restart barkpark
  # Ported from deploy/instance-deploy.sh's post-flip probe: bounded
  # http_code==200 loop, ok flag, typed refusal. Until this loop answers 200
  # NOTHING here may say the service is up.
  echo "[deploy-rebuild] Restarted — probing $BP_HEALTH_URL for HTTP 200 (up to $BP_HEALTH_ATTEMPTS attempts)..."
  probe_code=000
  probe_i=0
  while [ "$probe_i" -lt "$BP_HEALTH_ATTEMPTS" ]; do
    probe_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BP_HEALTH_URL" 2>/dev/null || echo 000)"
    if [ "$probe_code" = "200" ]; then break; fi
    probe_i=$((probe_i + 1))
    sleep "$BP_HEALTH_SLEEP"
  done
  if [ "$probe_code" = "200" ]; then
    echo "[deploy-rebuild] Done. Service restarted and answering ($BP_HEALTH_URL -> HTTP 200)."
  else
    write_status restart unverified
    echo "[deploy-rebuild] RESTART UNVERIFIED — systemd accepted the restart but $BP_HEALTH_URL never answered 200 in $BP_HEALTH_ATTEMPTS attempts (last: '$probe_code'). The new build IS installed; the app is NOT known to be serving. Check: make logs"
    exit 15
  fi
else
  echo "[deploy-rebuild] Service not running. Start with: systemctl start barkpark"
fi
