#!/usr/bin/env bash
# Offline test for deploy/instance-deploy.sh (blue/green) — drives the whole
# script with fake git/mix/systemctl/install/curl/sleep/flock/sed in PATH
# against a temp dir. caddy is REAL (validation is genuine). Proves:
#   - slot selection: Caddy upstream :4000 -> deploy green, :4001 -> deploy blue
#   - only the idle slot's build root is (re)built; the active one is untouched
#   - the flip rewrites the Caddyfile upstream and the file stays caddy-valid
#   - an unhealthy new slot is stopped, NO flip, active slot never touched
#   - the maintenance-page arming is injected once, idempotently, and does not
#     confuse the ACTIVE_PORT grep or the port-flip sed
#   - the channel seam: a production box (no $APP/.staging) fast-forwards main
#     only and REFUSES a non-main DEPLOY_REF (exit 11); a staging box (.staging
#     present) fetch+hard-resets ANY ref (branch or PR pull/<n>/head) and flips
#   - the coalesce no-op stays a no-op; rm-ing the STATE file forces a rebuild
#   - rollback (W6): every deploy stamps .slots/<target>.sha; a happy
#     --rollback resets the checkout to the stamp sha, reboots + health-gates
#     the idle slot, flips Caddy back, rewrites STATE; --rollback-preflight is
#     read-only and typed (21 no_previous_slot / 22 not_supported / 23 lock
#     held); an unhealthy rollback fails CLOSED (exit 24, Caddy byte-identical,
#     slot re-disabled, checkout reset back)
#   - the /mcp route (viable-everywhere D19): injected once, idempotently,
#     BEFORE the bare slot reverse_proxy; its localhost:4010 line never
#     confuses the (slot-port-exact) ACTIVE_PORT grep and the port-flip sed
#     provably leaves it untouched, forward flip and rollback alike
#   - the barkpark-mcp install guard (D18/D19): the unit is enabled ONLY when
#     the built bp binary advertises `mcp serve --http` (fake go emits a fake
#     bp; GO_HTTP=1 flips the advertisement); the written mcp.env pins the
#     stable front and carries NO token line
#   - the /connectors route + barkpark-connectors install guard (connectors
#     D34/D46): the route is injected once, idempotently, BEFORE the bare slot
#     reverse_proxy, and its localhost:4020 survives the port-flip sed and the
#     rollback flip; the unit is installed ONLY when node resolves, `npm ci`
#     succeeds and the tsx runner exists, and is DISABLED again if it does not
#     stay active (no crash-loop); connectors.env is 0600, pins the stable
#     public front, and carries NO chat token (the multi-tenant hole)
#   - the name-encoding pin: the committed slot unit pins a UTF-8 locale BEFORE
#     its EnvironmentFile (so a per-slot env file still wins) and api/start.sh
#     defaults the same mode without clobbering an operator LANG — asserted by
#     replaying start.sh's own guard, because a fresh host image has no
#     /etc/default/locale and boots the VM in latin1
#   - advance vs stall (D292): the fake git keeps a STATEFUL HEAD, so a deploy
#     that reports SUCCESS without moving the box off its pre-deploy sha is
#     distinguishable from one that advances — the script's own claims (STATE,
#     slot stamp, HEALTHY line) are cross-checked against the box's actual HEAD
#   - the slot sha stamp (D291) is written only AFTER the health gate: a build
#     that fails (exit 12/13) never stamps, a slot that already held a good
#     stamp keeps it, and --rollback is therefore never offered a sha the slot
#     never successfully built
# The fake git records every invocation to $GITLOG so the channel asserts can
# see which git verb ran. Never touches a real server.
# Run: bash deploy/instance-deploy_test.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/instance-deploy.sh"
# An app-VALID KEK: base64 of 32 raw bytes (44 chars, one trailing '='), the
# shape api/config/runtime.exs decodes. Alphanumeric on purpose so it can be
# grepped for literally.
VALID_KEK="JZPvbTh4LQuig6PAB7REzJsG5kaHfwCaHNeXFz784Pg="
fails=0
# TESTS mirrors the counter the two site engines keep, so this harness publishes
# a total of its OWN (`[selftest] N/M checks passed`) instead of leaving callers
# to count `PASS:` lines. Counting an instrument's output SHAPE is a weaker
# thing than reading a number the instrument published, and it rots differently:
# rename the prefix and every such count silently changes answer while still
# looking like a measurement. The README count guard at the foot of this file
# asserts TESTS against deploy/README.md.
TESTS=0
# Raised by every block that skips itself for a missing tool. Such a run executed
# fewer checks than a complete one, so its TESTS is a LOWER BOUND and the README
# equality below must not be asserted against it.
SELFTEST_SKIPPED=0
pass() { TESTS=$((TESTS + 1)); echo "  PASS: $*"; }
fail() { TESTS=$((TESTS + 1)); echo "  FAIL: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1 (cond: $2)"; fi; }

# Replays api/start.sh's committed name-encoding guard in a clean shell, so the
# start.sh half of the pin is asserted BEHAVIOURALLY (what LANG ends up as) and
# not by grepping for a line. $1 is an operator-supplied LANG; '' means unset.
start_sh_locale_guard() {
  local guard body
  guard="$(awk '/name-encoding pin \(start\)/,/name-encoding pin \(end\)/' "$HERE/../api/start.sh")"
  body="$guard"$'\n''printf %s "${LANG:-}"'
  if [ -n "$1" ]; then
    LANG="$1" bash -c "unset LC_ALL
$body"
  else
    bash -c "unset LANG LC_ALL
$body"
  fi
}

# Same shape as the Node engine's outer skip: without caddy NOT ONE case below
# runs, and this used to exit 0 — which every caller reads as "the instance
# deploy harness passed", including the CI step that runs it bare. The blue/green
# proofs this file owns (the post-flip public gate, the fail-closed rollback, the
# slot-sha ordering) are exactly the ones nobody would notice going missing.
# CI installs caddy in a dedicated step and asserts a version floor, so this
# should never fire there — but "should never fire" is not a reason to exit 0
# when it does. CI=true makes the harness self-defending under any workflow,
# including one that does not set the REQUIRE flag.
if ! command -v caddy >/dev/null 2>&1; then
  if [ "${BARKPARK_SELFTEST_REQUIRE_E2E:-0}" = 1 ] || [ "${CI:-}" = "true" ]; then
    echo "1 FAILURE(S): this harness is REQUIRED here (BARKPARK_SELFTEST_REQUIRE_E2E=1 or CI=true) but the caddy binary is missing from PATH — every case below needs REAL caddy validation, so none of them ran; a harness that ran nothing must not exit 0"
    exit 1
  fi
  echo "SKIP: caddy binary required (real validation) — nothing was proven, so this run reports no verdict"
  exit 0
fi

make_fakes() {
  local dir="$1"; mkdir -p "$dir"
  # Fake psql: the rollback preflight's v2-seal count. FAKE_V2_SEALS=<n>
  # answers n; unset = psql fails (the "unknown" path, which only warns).
  cat > "$dir/psql" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_V2_SEALS:-}" ] || exit 2
echo "$FAKE_V2_SEALS"
EOF
  chmod +x "$dir/psql"
  cat > "$dir/git" <<'EOF'
#!/usr/bin/env bash
# Fake git: record the invocation, honor refs. Skip leading -c KV / -C PATH
# option pairs to find the subcommand (the script calls e.g.
# `git -c core.hooksPath=/dev/null fetch origin <ref>`).
#
# STATEFUL HEAD (D292). This used to answer every `rev-parse` with one per-run
# CONSTANT, which made an ADVANCING deploy and a STALLED one byte-identical:
# both exited 0, both logged HEALTHY, both wrote the state file — so a harness
# assert of the form `[ current != target ]` was false in BOTH and no case here
# could ever fail on advance. The box's HEAD now lives in $GITSTATE/head.sha and
# the remote's offer in $GITSTATE/fetch_head:
#   fetch <remote> <ref>      -> fetch_head := $REMOTE_SHA (defaults to FAKE_SHA)
#   reset --hard FETCH_HEAD   -> head.sha  := fetch_head   (the advance)
#   reset --hard <sha>        -> head.sha  := <sha>        (rollback / failure reset)
#   rev-parse [--short] HEAD  -> head.sha  (truncated for --short)
#   merge-base --is-ancestor  -> 0 (no divergence warning)
# With $GITSTATE unset the old constant behaviour is kept, so any other caller
# of make_fakes is unaffected.
[ -n "${GITLOG:-}" ] && echo "git $*" >> "$GITLOG"
args=("$@"); i=0; sub=""
while [ "$i" -lt "${#args[@]}" ]; do
  case "${args[$i]}" in
    -c|-C) i=$((i + 2)); continue ;;
    *) sub="${args[$i]}"; break ;;
  esac
done
if [ -z "${GITSTATE:-}" ]; then
  [ "$sub" = "rev-parse" ] && { echo "${FAKE_SHA:-deadbeef}"; exit 0; }
  exit 0
fi
mkdir -p "$GITSTATE"
case "$sub" in
  fetch)
    printf '%s' "${REMOTE_SHA:-${FAKE_SHA:-deadbeef}}" > "$GITSTATE/fetch_head"
    ;;
  reset)
    ref=""; k=0
    while [ "$k" -lt "${#args[@]}" ]; do
      [ "${args[$k]}" = "--hard" ] && { ref="${args[$((k + 1))]:-}"; break; }
      k=$((k + 1))
    done
    if [ "$ref" = "FETCH_HEAD" ]; then
      [ -f "$GITSTATE/fetch_head" ] && cp "$GITSTATE/fetch_head" "$GITSTATE/head.sha"
    elif [ -n "$ref" ]; then
      printf '%s' "$ref" > "$GITSTATE/head.sha"
    fi
    ;;
  rev-parse)
    head="$(cat "$GITSTATE/head.sha" 2>/dev/null || true)"
    [ -z "$head" ] && head="${FAKE_SHA:-deadbeef}"
    for a in "$@"; do
      [ "$a" = "--short" ] && head="$(printf '%s' "$head" | cut -c1-7)"
    done
    echo "$head"
    ;;
esac
exit 0
EOF
  cat > "$dir/mix" <<'EOF'
#!/usr/bin/env bash
echo "mix $* [MIX_BUILD_ROOT=${MIX_BUILD_ROOT:-}] [BARKPARK_DB_STATEMENT_TIMEOUT=${BARKPARK_DB_STATEMENT_TIMEOUT-unset}] [NI=$(ps -o ni= -p $$ | tr -d ' ')]" >> "$MIXLOG"
# MIX_FAIL=<subcommand> fails exactly that step (e.g. compile -> exit 12,
# ecto.migrate -> exit 13): the build-failure half of the slot-stamp ordering.
[ -n "${MIX_FAIL:-}" ] && [ "$1" = "${MIX_FAIL}" ] && exit 1
if [ "$1" = "compile" ]; then
  mkdir -p "${MIX_BUILD_ROOT:-_build}/prod"
  echo built > "${MIX_BUILD_ROOT:-_build}/prod/MARKER"
fi
exit 0
EOF
  cat > "$dir/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$SYSCTLLOG"
# `is-active <unit>` answers the connectors health gate; UNIT_ACTIVE=failed
# simulates a bridge that boots and immediately dies (crash-loop).
[ "${1:-}" = "is-active" ] && echo "${UNIT_ACTIVE:-active}"
exit 0
EOF
  cat > "$dir/install" <<'EOF'
#!/usr/bin/env bash
echo "install $*" >> "$SYSCTLLOG"; exit 0
EOF
  # URL-aware: the connectors health probe (:4020) answers with its OWN code, so
  # a healthy app slot and a silent bridge can be simulated in the same run.
  # The PUBLIC post-flip probe (--resolve HOST:443:..., https://HOST/...) also
  # answers with its OWN code (PUBLIC_HEALTH_CODE, defaulting to HEALTH_CODE) —
  # so a slot that boots healthy on its OWN port (pre-flip, plain
  # http://localhost:$PORT) can still be driven to fail the PUBLIC post-flip
  # gate (pds-bl-w49: that curl used to be captured, logged, and ignored).
  # PATH-AWARE, and the fake box's DEFAULT WORLD IS POST-SUNSET: `/api/schemas`
  # answers SCHEMAS_CODE, which defaults to 404 — what the real box serves after
  # the removal published in api/lib/barkpark_web/plugs/legacy_deprecation.ex
  # (`sunset: Wed, 31 Dec 2026 23:59:59 GMT`). Every case in this file therefore
  # runs against a box on which the legacy route is GONE, so a probe that still
  # gated on it would fail closed (exit 24/14) and red its case. Set
  # SCHEMAS_CODE=200 to simulate a box from before the removal.
  cat > "$dir/curl" <<'EOF'
#!/usr/bin/env bash
# Every invocation is recorded when $CURLLOG is set (one line per call, the
# whole argv). The prebuilt-artifact decision case below reads it to prove a
# NEGATIVE — that a slot deploy issues no artifact fetch — which is only worth
# something if the same log proves the recorder was live during that run.
[ -n "${CURLLOG:-}" ] && echo "curl $*" >> "$CURLLOG"
for a in "$@"; do
  case "$a" in *:4020*) printf '%s' "${CONNECTORS_HEALTH_CODE:-000}"; exit 0 ;; esac
done
for a in "$@"; do
  case "$a" in */api/schemas*) printf '%s' "${SCHEMAS_CODE:-404}"; exit 0 ;; esac
done
for a in "$@"; do
  case "$a" in --resolve) printf '%s' "${PUBLIC_HEALTH_CODE:-${HEALTH_CODE:-200}}"; exit 0 ;; esac
done
printf '%s' "${HEALTH_CODE:-200}"
EOF
  # Fake asdf: `asdf where nodejs` locates the node install below.
  # NODE_MISSING=1 makes it fail (box without an asdf nodejs).
  cat > "$dir/asdf" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "where" ]; then
  [ -n "${NODE_MISSING:-}" ] && exit 1
  echo "$HOME/.asdf/installs/nodejs/26.5.0"
  exit 0
fi
exit 0
EOF
  # A bare asdf SHIM on PATH: exits non-zero exactly like the real box's
  # `node -v` (=> "command not found"/no version set). resolve_node_bin MUST
  # reject it rather than point the unit at a binary that cannot run.
  printf '#!/usr/bin/env bash\nexit 126\n' > "$dir/node"
  # GNU-style `sed -i "expr" file` shim for macOS (the script targets Linux).
  cat > "$dir/sed" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-i" ]; then shift; expr="$1"; shift; exec perl -pi -e "$expr" "$@"; fi
exec /usr/bin/sed "$@"
EOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/sleep"
  # FLOCK_FAIL=1 simulates a held deploy lock (rollback modes must exit 23).
  # FLOCK_BLOCK_N=<n> simulates a QUEUE instead of a refusal: `-n` fails (someone
  # holds it) and the first n `-w` waits time out before the lock is granted, so
  # a deploy-mode run crosses more than two heartbeat intervals and then
  # proceeds. Nothing sleeps — the budget arithmetic is what is under test.
  cat > "$dir/flock" <<'FLOCKEOF'
#!/usr/bin/env bash
[ -n "${FLOCK_FAIL:-}" ] && exit 1
if [ -n "${FLOCK_BLOCK_N:-}" ]; then
  case "${1:-}" in
    -n) exit 1 ;;
    -w) n=$(cat "$FLOCK_TRIES" 2>/dev/null || echo 0); n=$((n + 1)); printf '%s' "$n" > "$FLOCK_TRIES"
        [ "$n" -le "$FLOCK_BLOCK_N" ] && exit 1
        exit 0 ;;
  esac
fi
exit 0
FLOCKEOF
  # Fake go: `go build -o OUT …` writes a fake bp binary whose
  # `mcp serve --help` advertises --http only under GO_HTTP=1 (drives the
  # barkpark-mcp install guard); GO_FAIL=1 fails the build outright.
  cat > "$dir/go" <<'EOF'
#!/usr/bin/env bash
[ -n "${GO_FAIL:-}" ] && exit 1
out=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift 2 ;; *) shift ;; esac
done
if [ -n "$out" ]; then
  if [ -n "${GO_HTTP:-}" ]; then
    printf '#!/usr/bin/env bash\necho "usage: bp mcp serve [--http addr] [--tools tasks|all]"\n' > "$out"
  else
    printf '#!/usr/bin/env bash\necho "usage: bp mcp serve [--tools tasks|all]"\n' > "$out"
  fi
  chmod +x "$out"
fi
exit 0
EOF
  # Fake make: the wasm step sees `command -v go` succeed (fake go above) and
  # calls `make wasm` — keep that hermetic too.
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/make"
  chmod +x "$dir"/*
}

setup_case() {
  TMP="$(mktemp -d)"
  FAKE="$TMP/fakebin"; make_fakes "$FAKE"
  # The script prepends $HOME/.asdf/shims:/usr/local/go/bin to PATH — a real
  # /usr/local/go/bin/go on the test host would shadow the fake. Plant the
  # fake go in the shims dir (HOME is $TMP/home), which the script puts FIRST.
  mkdir -p "$TMP/home/.asdf/shims"
  cp "$FAKE/go" "$TMP/home/.asdf/shims/go"
  # The asdf-managed node the box actually has (bare `node` is NOT on its PATH).
  # resolve_node_bin must find THIS one, via `asdf where nodejs`.
  NODEDIR="$TMP/home/.asdf/installs/nodejs/26.5.0/bin"; mkdir -p "$NODEDIR"
  printf '#!/usr/bin/env bash\n[ "${1:-}" = "-v" ] && { echo v26.5.0; exit 0; }\nexit 0\n' > "$NODEDIR/node"
  # Fake npm: records the call, and `npm ci` materializes the tsx runner the
  # install guard demands. NPM_FAIL=1 fails the install; NPM_NO_TSX=1 installs
  # deps WITHOUT tsx (a --omit=dev regression) — the guard must catch both.
  cat > "$NODEDIR/npm" <<'EOF'
#!/usr/bin/env bash
echo "npm $*" >> "$SYSCTLLOG"
[ -n "${NPM_FAIL:-}" ] && exit 1
if [ "${1:-}" = "ci" ] && [ -z "${NPM_NO_TSX:-}" ]; then
  mkdir -p node_modules/tsx/dist && : > node_modules/tsx/dist/cli.mjs
fi
exit 0
EOF
  chmod +x "$NODEDIR"/*
  APP="$TMP/app"; mkdir -p "$APP/api" "$APP/deploy/systemd" "$APP/connectors" "$APP/scripts/connectors" "$APP/scripts/lib"
  # instance-deploy.sh's health probes AND the /mcp smoke it copies below both
  # source scripts/lib/bp-curl.sh (429 backoff, task-90059c5c680f6665) out of
  # $APP. The sandbox must carry it or both silently take their degrade path and
  # this harness proves nothing about the real helper (the #17562
  # deploy-receipt-failure.test.sh trap).
  cp "$HERE/../scripts/lib/bp-curl.sh" "$APP/scripts/lib/bp-curl.sh"
  # The Cloud sandbox runner source the deploy installs onto PATH (D265). A
  # distinctive body so the Case-15 cmp is meaningful (a stale/wrong copy would
  # differ). The env-node shebang is deliberately present — the whole point of the
  # wrapper is that we never rely on it.
  printf '#!/usr/bin/env node\n// fake cloud-sandbox-runner (harness source, %s)\nprocess.exit(0)\n' "$RANDOM" > "$APP/scripts/connectors/cloud-sandbox-runner.mjs"
  chmod 0755 "$APP/scripts/connectors/cloud-sandbox-runner.mjs"
  # The KEK fixture must be a value the APP accepts: api/config/runtime.exs
  # demands Base.decode64(BARKPARK_KEK) yield exactly 32 raw bytes and RAISES
  # otherwise. The old fixture was `BARKPARK_KEK=x`, which every deploy now
  # (correctly) repairs — a sandbox whose baseline is a value prod refuses
  # cannot tell "left untouched" from "silently replaced".
  printf 'BARKPARK_KEK=%s\nBARKPARK_CLOAK_KEY=y\nPREVIEW_JWT_SECRET=z\nBARKPARK_RELEASE_CAPTURE_HMAC_SECRET=h\nDATABASE_URL=postgres://bp:pw@localhost/bp\n' "$VALID_KEK" > "$APP/.env"
  cp "$HERE/systemd/barkpark-slot@.service" "$APP/deploy/systemd/"
  cp "$HERE/systemd/barkpark-mcp.service" "$APP/deploy/systemd/"
  cp "$HERE/systemd/barkpark-connectors.service" "$APP/deploy/systemd/"
  # The post-deploy /mcp reachability smoke lives in the CHECKOUT (the workflow
  # scp's only instance-deploy.sh; everything else the deploy runs it reads from
  # $APP after the pull), so stage it exactly where the box would find it.
  cp "$HERE/mcp-reachability-smoke.sh" "$APP/deploy/"
  CADDY="$TMP/Caddyfile"
  printf 'guerrilla.barkpark.cloud {\n\treverse_proxy localhost:4000\n}\n' > "$CADDY"
  # The fake git's HEAD/FETCH_HEAD store — per case, so cases never bleed.
  GITSTATE="$TMP/gitstate"; mkdir -p "$GITSTATE"
  export MIXLOG="$TMP/mix.log" SYSCTLLOG="$TMP/sysctl.log" GITLOG="$TMP/git.log" GITSTATE
  export CURLLOG="$TMP/curl.log"
  : > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"; : > "$CURLLOG"
}

run_deploy() { # $1=health code  $2=fake sha  (DEPLOY_REF/DEPLOY_REMOTE/GO_*/NODE_*/NPM_*/UNIT_ACTIVE/PUBLIC_HEALTH_CODE from env)
  env PATH="$FAKE:$PATH" \
    BARKPARK_APP_DIR="$APP" BARKPARK_DEPLOY_LOCK="$TMP/lock" \
    BARKPARK_CADDYFILE="$CADDY" BARKPARK_HEALTH_HOST=test.example \
    BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
    BARKPARK_MCP_ENV_FILE="$TMP/mcp.env" \
    BARKPARK_CONNECTORS_ENV_FILE="$TMP/connectors.env" \
    BARKPARK_NODE_LINK="$TMP/barkpark-node" \
    BARKPARK_SANDBOX_RUNNER_BIN="$TMP/cloud-sandbox-runner" \
    BARKPARK_SANDBOX_RUNNER_MJS="$TMP/cloud-sandbox-runner.mjs" \
    HOME="$TMP/home" FAKE_SHA="$2" HEALTH_CODE="$1" \
    PUBLIC_HEALTH_CODE="${PUBLIC_HEALTH_CODE:-$1}" \
    REMOTE_SHA="${REMOTE_SHA:-$2}" MIX_FAIL="${MIX_FAIL:-}" \
    BARKPARK_CLOUD_EGRESS_IPS="${BARKPARK_CLOUD_EGRESS_IPS:-}" \
    BARKPARK_MEMINFO="${BARKPARK_MEMINFO:-/proc/meminfo}" \
    BARKPARK_BEAM_BASE_PATH="${BARKPARK_BEAM_BASE_PATH:-}" \
    DEPLOY_REF="${DEPLOY_REF:-}" DEPLOY_REMOTE="${DEPLOY_REMOTE:-}" \
    GO_HTTP="${GO_HTTP:-}" GO_FAIL="${GO_FAIL:-}" \
    NODE_MISSING="${NODE_MISSING:-}" NPM_FAIL="${NPM_FAIL:-}" NPM_NO_TSX="${NPM_NO_TSX:-}" \
    UNIT_ACTIVE="${UNIT_ACTIVE:-active}" CONNECTORS_HEALTH_CODE="${CONNECTORS_HEALTH_CODE:-000}" \
    bash "${RUN_ENTRY:-$SCRIPT}" > "$TMP/out.log" 2>&1
  echo $?
}
run_rollback() { # $1=health code  $2=fake sha (live HEAD)
  env PATH="$FAKE:$PATH" \
    BARKPARK_APP_DIR="$APP" BARKPARK_DEPLOY_LOCK="$TMP/lock" \
    BARKPARK_CADDYFILE="$CADDY" BARKPARK_HEALTH_HOST=test.example \
    PUBLIC_HEALTH_CODE="${PUBLIC_HEALTH_CODE:-$1}" \
    BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
    HOME="$TMP/home" FAKE_SHA="$2" HEALTH_CODE="$1" \
    bash "$SCRIPT" --rollback > "$TMP/rollback.log" 2>&1
  echo $?
}
run_preflight() { # $1=fake sha (live HEAD); stdout kept for TARGET_* asserts
  env PATH="$FAKE:$PATH" \
    BARKPARK_APP_DIR="$APP" BARKPARK_DEPLOY_LOCK="$TMP/lock" \
    BARKPARK_CADDYFILE="$CADDY" BARKPARK_HEALTH_HOST=test.example \
    BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
    FAKE_V2_SEALS="${FAKE_V2_SEALS:-}" \
    BARKPARK_ROLLBACK_ALLOW_V2_SEALS="${BARKPARK_ROLLBACK_ALLOW_V2_SEALS:-}" \
    HOME="$TMP/home" FAKE_SHA="$1" HEALTH_CODE=200 \
    bash "$SCRIPT" --rollback-preflight > "$TMP/preflight.log" 2>&1
  echo $?
}
# shellcheck disable=SC2329  # invoked indirectly via eval inside check()
# Slot ports only — the armed /mcp route's localhost:4010 sits ABOVE the site
# upstream, so a loose 40[0-9]{2} grep would report the wrong "active" port
# (exactly the bug the script's tightened ACTIVE_PORT grep prevents).
first_upstream() { grep -oE 'localhost:400[01]' "$CADDY" | head -1; }

echo "== Case 1: blue active (:4000) -> healthy deploy of green =="
setup_case
rc="$(run_deploy 200 newsha)"
check "exit 0"                            "[ '$rc' = '0' ]"
check "green root built"                  "[ -f '$APP/api/_build_green/prod/MARKER' ]"
check "blue root never created/touched"   "[ ! -e '$APP/api/_build_blue' ]"
check "build used MIX_BUILD_ROOT=_build_green" "grep -q 'MIX_BUILD_ROOT=_build_green' '$MIXLOG'"
check "exactly one clean build (2 compile lines)" "[ \"\$(grep -c compile '$MIXLOG')\" = '2' ]"
check "migrate runs with the statement timeout OFF" "grep -q 'ecto.migrate .*BARKPARK_DB_STATEMENT_TIMEOUT=0' '$MIXLOG'"
check "the build steps do NOT inherit that export"  "! grep -E 'mix (deps.get|deps.compile|compile) .*BARKPARK_DB_STATEMENT_TIMEOUT=0' '$MIXLOG' >/dev/null"
check "the compile steps run niced, so the live slot keeps the CPU (task-0fbe272a366541f4)" "[ \"\$(grep -cE '^mix (deps.get|deps.compile|compile) .*\\[NI=19\\]' '$MIXLOG')\" = '3' ]"
check "migrate is NOT niced (it holds locks)" "grep 'ecto.migrate' '$MIXLOG' | grep -vq 'NI=19'"
check "slot env files written"            "grep -q 'BARKPARK_PORT_OVERRIDE=4001' '$APP/.slots/green.env' && grep -q '_build_blue' '$APP/.slots/blue.env'"
check "indx state dir created outside the build roots (task-527b519e47669559)" "grep -q 'install -d -m 0750 -o root -g root /var/lib/barkpark/indx-state' '$SYSCTLLOG'"
check "green slot booted"                 "grep -q 'restart barkpark-slot@green' '$SYSCTLLOG'"
check "Caddy flipped to :4001"            "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
check "armed Caddyfile caddy-valid"       "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "maintenance handler armed once"    "[ \"\$(grep -c 'handle_errors 502 503 504 {' '$CADDY')\" = '1' ]"
check "mcp route armed once"              "[ \"\$(grep -c 'BARKPARK_MCP_ROUTE' '$CADDY')\" = '1' ]"
check "mcp route proxies :4010, exactly one line" "[ \"\$(grep -c 'localhost:4010' '$CADDY')\" = '1' ]"
# connectors-mcp-deploy-path-literal-guard: the harness pinned the PORT but never
# the PATH — a matcher armed as `/mcp-BROKEN` would have proxied :4010 and passed.
check "mcp matcher path literal is exactly '/mcp /mcp/*'" "[ \"\$(grep -cE '^[[:space:]]*@barkpark_mcp path /mcp /mcp/\\*[[:space:]]*$' '$CADDY')\" = '1' ]"
check "no other @barkpark_mcp matcher shape is armed" "[ \"\$(grep -c '@barkpark_mcp path' '$CADDY')\" = '1' ]"
check "mcp handle sits before the bare slot proxy" "[ \"\$(grep -n 'handle @barkpark_mcp' '$CADDY' | head -1 | cut -d: -f1)\" -lt \"\$(grep -nE 'reverse_proxy localhost:400[01]' '$CADDY' | head -1 | cut -d: -f1)\" ]"
check "flip sed left :4010 untouched"     "grep -q 'reverse_proxy localhost:4010' '$CADDY'"
check "mcp unit NOT enabled (bp lacks --http)" "! grep -q 'enable barkpark-mcp' '$SYSCTLLOG'"
check "guard skip logged honestly"        "grep -q 'skipping barkpark-mcp install' '$TMP/out.log'"
check "no mcp.env written on skip"        "[ ! -f '$TMP/mcp.env' ]"
check "connectors route armed once"       "[ \"\$(grep -c 'BARKPARK_CONNECTORS_ROUTE' '$CADDY')\" = '1' ]"
check "connectors route proxies :4020, exactly one line" "[ \"\$(grep -c 'localhost:4020' '$CADDY')\" = '1' ]"
check "connectors matcher covers /connectors and its subtree" "grep -q '@barkpark_connectors path /connectors /connectors/\*' '$CADDY'"
check "connectors handle sits before the bare slot proxy" "[ \"\$(grep -n 'handle @barkpark_connectors' '$CADDY' | head -1 | cut -d: -f1)\" -lt \"\$(grep -nE 'reverse_proxy localhost:400[01]' '$CADDY' | head -1 | cut -d: -f1)\" ]"
check "flip sed left :4020 untouched"     "grep -q 'reverse_proxy localhost:4020' '$CADDY'"
# COPY, not symlink (ProtectHome slots 203/EXEC on a /root symlink — the bug
# this test used to ENSHRINE): assert a regular file, byte-equal to the
# resolved node, and executable.
check "node resolved via asdf, COPIED (not a symlink)" "[ ! -L '$TMP/barkpark-node' ] && [ -f '$TMP/barkpark-node' ] && cmp -s '$TMP/barkpark-node' '$TMP/home/.asdf/installs/nodejs/26.5.0/bin/node' && [ -x '$TMP/barkpark-node' ]"
check "npm ci ran in the connectors dir"  "grep -q '^npm ci' '$SYSCTLLOG' && [ -f '$APP/connectors/node_modules/tsx/dist/cli.mjs' ]"
check "connectors unit installed"         "grep -q 'barkpark-connectors.service /etc/systemd/system/barkpark-connectors.service' '$SYSCTLLOG'"
check "connectors unit enabled + restarted" "grep -q 'systemctl enable barkpark-connectors' '$SYSCTLLOG' && grep -q 'systemctl restart barkpark-connectors' '$SYSCTLLOG'"
check "connectors unit health-gated on is-active" "grep -q 'systemctl is-active barkpark-connectors' '$SYSCTLLOG'"
check "active bridge stays enabled"       "! grep -q 'disable --now barkpark-connectors' '$SYSCTLLOG'"
# GNU stat FIRST, BSD second — never the reverse. On Linux `stat -f` is a
# *filesystem* stat: it SUCCEEDS on a file and prints something that is not a
# mode, so a `stat -f ... || stat -c ...` fallback never reaches the GNU form
# and silently compares garbage to '600'. `stat -c` fails cleanly on macOS
# (illegal option), so probing it first is the only ordering that works on both.
# Post-deploy /mcp reachability smoke (deploy/mcp-reachability-smoke.sh),
# ADVISORY. The fake curl answers every URL with HEALTH_CODE=200 and writes no
# body, so three of the four legs are legitimately RED in this run — which is
# precisely the case worth pinning: the deploy must PRINT all four verdicts with
# the code each leg saw and STILL exit 0. A smoke wired in fatally would turn a
# stopped barkpark-mcp (guerrilla's state whenever that unit is down) into a
# failed deploy of an app that is serving fine.
check "post-deploy /mcp smoke ran"        "grep -q 'post-deploy /mcp reachability smoke' '$TMP/out.log'"
check "smoke printed all four leg verdicts" "[ \"\$(grep -c 'mcp-smoke: LEG' '$TMP/out.log')\" = '4' ]"
check "every verdict carries the HTTP code it saw, never a bare pass/fail" "[ \"\$(grep -c 'mcp-smoke: LEG .*-> HTTP [0-9][0-9][0-9] ' '$TMP/out.log')\" = '4' ]"
check "red legs are ADVISORY (WARN logged, deploy still exit 0)" "grep -q 'WARN: /mcp reachability smoke has RED leg' '$TMP/out.log' && [ '$rc' = '0' ]"
check "connectors.env is 0600 (holds real secrets)" "[ \"\$(stat -c '%a' '$TMP/connectors.env' 2>/dev/null || stat -f '%Lp' '$TMP/connectors.env')\" = '600' ]"
check "connectors.env pins the STABLE public front" "grep -q '^BARKPARK_API_URL=https://test.example\$' '$TMP/connectors.env'"
check "connectors.env carries the loopback listen addr" "grep -q '^CONNECTORS_HTTP_ADDR=127.0.0.1:4020\$' '$TMP/connectors.env'"
check "connectors.env carries the path prefix" "grep -q '^CONNECTORS_PATH_PREFIX=/connectors\$' '$TMP/connectors.env'"
check "connectors.env sources DATABASE_URL from .env" "grep -q '^DATABASE_URL=postgres://bp:pw@localhost/bp\$' '$TMP/connectors.env'"
check "connectors.env carries a NON-EMPTY credential key" "grep -qE '^CONNECTORS_CREDENTIAL_KEY=.+\$' '$TMP/connectors.env'"
check "credential key persisted in .env (stable across deploys)" "grep -q '^CONNECTORS_CREDENTIAL_KEY=' '$APP/.env'"
check "connectors.env NEVER carries a chat token (the multi-tenant hole)" "! grep -qi 'chat_token\|BARKPARK_CHAT_TOKEN' '$TMP/connectors.env'"
check "connectors.env holds no bare operator token line" "! grep -qiE '^[A-Z_]*TOKEN=' '$TMP/connectors.env'"
check "committed unit holds NO token env line" "! grep -qiE '^(Environment|ExecStart).*TOKEN' '$HERE/systemd/barkpark-connectors.service'"
check "committed unit is PLAIN (never the slot@ template)" "! grep -q '%i' '$HERE/systemd/barkpark-connectors.service'"
check "committed unit ExecStart uses the deploy-resolved node link" "grep -q '^ExecStart=/usr/local/bin/barkpark-node ' '$HERE/systemd/barkpark-connectors.service'"
check "committed unit hardcodes NO node version" "! grep -qE 'ExecStart=.*(asdf|nodejs/[0-9])' '$HERE/systemd/barkpark-connectors.service'"
# NAME-ENCODING PIN. The live box runs utf8 only because /etc/default/locale
# leaks LANG through systemd's MANAGER environment — strip it and the same erl
# reports latin1 with the VM warning it may malfunction, so a fresh image boots
# latin1. Both reachable paths are asserted: the slot unit (the service) and
# api/start.sh (a manual `mix` invocation). The ordering row matters — an
# Environment= placed AFTER EnvironmentFile= would stop a per-slot env file from
# overriding it. start.sh is asserted behaviourally, by replaying its guard.
check "committed slot unit pins a UTF-8 name-encoding locale" "grep -qE '^Environment=(LANG|LC_ALL)=(C|[A-Za-z_]+)\.(UTF-8|utf8)\$' '$HERE/systemd/barkpark-slot@.service'"
check "committed slot unit pins it BEFORE EnvironmentFile (slot env can still override)" "[ \"\$(grep -n '^Environment=' '$HERE/systemd/barkpark-slot@.service' | head -1 | cut -d: -f1)\" -lt \"\$(grep -n '^EnvironmentFile=' '$HERE/systemd/barkpark-slot@.service' | head -1 | cut -d: -f1)\" ]"
check "committed slot unit records WHY (host-image accident, not a staging fix)" "grep -q 'host-image accident' '$HERE/systemd/barkpark-slot@.service' && grep -q 'NOT A STAGING FIX' '$HERE/systemd/barkpark-slot@.service'"
check "start.sh guard defaults the name mode to UTF-8 (fresh image, no locale)" "[ \"\$(start_sh_locale_guard '')\" = 'C.UTF-8' ]"
check "start.sh guard does NOT clobber an operator-supplied LANG" "[ \"\$(start_sh_locale_guard 'en_US.UTF-8')\" = 'en_US.UTF-8' ]"
check "start.sh records the measurement trap (Elixir readback measures the decoder)" "grep -q 'MEASUREMENT TRAP' '$HERE/../api/start.sh' && grep -q 'shell find/od' '$HERE/../api/start.sh'"
check "old slot + legacy unit retired"    "grep -q 'disable --now barkpark-slot@blue' '$SYSCTLLOG' && grep -q 'disable --now barkpark' '$SYSCTLLOG'"
check "green slot enabled (reboot-safe)"  "grep -q 'enable barkpark-slot@green' '$SYSCTLLOG'"
check "state file = newsha"               "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'newsha' ]"
check "per-slot sha stamp written (W6)"   "[ \"\$(cat '$APP/.slots/green.sha' 2>/dev/null)\" = 'newsha' ]"
check "idle slot has no stamp yet"        "[ ! -e '$APP/.slots/blue.sha' ]"
check "prod channel: fetch origin main"           "grep -q 'fetch origin main' '$GITLOG'"
check "prod channel: hard reset to FETCH_HEAD (divergence-proof)" "grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "prod channel: NO ff-only pull (jams on divergence)" "! grep -q 'pull --ff-only' '$GITLOG'"

echo "== Case 2: green active (:4001) -> healthy deploy flips back to blue =="
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_deploy 200 newsha2)"
check "exit 0"                            "[ '$rc' = '0' ]"
check "blue root built this time"         "[ -f '$APP/api/_build_blue/prod/MARKER' ]"
check "build used MIX_BUILD_ROOT=_build_blue" "grep -q 'MIX_BUILD_ROOT=_build_blue' '$MIXLOG'"
check "green root left in place (instant rollback)" "[ -f '$APP/api/_build_green/prod/MARKER' ]"
check "Caddy flipped back to :4000"       "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
check "no double arm (idempotent)"        "[ \"\$(grep -c 'handle_errors 502 503 504 {' '$CADDY')\" = '1' ]"
check "no double mcp arm (idempotent)"    "[ \"\$(grep -c 'BARKPARK_MCP_ROUTE' '$CADDY')\" = '1' ]"
check "no double connectors arm (idempotent)" "[ \"\$(grep -c 'BARKPARK_CONNECTORS_ROUTE' '$CADDY')\" = '1' ]"
check "second flip sed left :4010 untouched" "[ \"\$(grep -c 'localhost:4010' '$CADDY')\" = '1' ]"
check "second flip sed left :4020 untouched" "[ \"\$(grep -c 'localhost:4020' '$CADDY')\" = '1' ]"
check "credential key NOT regenerated on redeploy" "[ \"\$(grep -c '^CONNECTORS_CREDENTIAL_KEY=' '$APP/.env')\" = '1' ]"
check "flipped Caddyfile still caddy-valid" "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "green slot retired"                "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "blue stamp written, green stamp kept" "[ \"\$(cat '$APP/.slots/blue.sha' 2>/dev/null)\" = 'newsha2' ] && [ \"\$(cat '$APP/.slots/green.sha' 2>/dev/null)\" = 'newsha' ]"
rm -rf "$TMP"

echo "== Case 3: unhealthy new slot -> stopped, NO flip, active untouched =="
setup_case
rc="$(run_deploy 000 badsha)"
check "exit 14"                           "[ '$rc' = '14' ]"
check "Caddy upstream unchanged (:4000)"  "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
check "unhealthy green slot stopped"      "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "active blue slot never stopped"    "! grep -qE '(stop|disable --now) barkpark-slot@blue' '$SYSCTLLOG'"
check "legacy unit not touched on failure" "! grep -qE 'disable --now barkpark($| )' '$SYSCTLLOG'"
check "no enable of the failed slot"      "! grep -q 'enable barkpark-slot@green' '$SYSCTLLOG'"
check "state file NOT advanced"           "[ ! -f '$APP/.instance-deploy-last' ]"
check "no recompile after failure (2 compile lines)" "[ \"\$(grep -c compile '$MIXLOG')\" = '2' ]"
rm -rf "$TMP"

echo "== Case 3b: slot healthy on its OWN port but the PUBLIC post-flip probe fails -> flip REVERTED (pds-bl-w49) =="
# ROOT CAUSE this guards: the flip's public health curl used to be captured
# into \$code, logged, and never tested — a broken flip (bad Caddyfile sed,
# stale reload, SNI/TLS misroute on the public host) still exited 0 and the
# deploy reported success. The pre-flip own-port loop (localhost:$TARGET_PORT)
# passes here (HEALTH_CODE=200) — only the PUBLIC probe
# (https://test.example/api/schemas) is made to fail, so this proves the gate
# added AFTER the flip, not the pre-existing boot gate before it.
setup_case
rc="$(PUBLIC_HEALTH_CODE=500 run_deploy 200 postflipbadsha)"
check "exit 14 (not 0 — a broken flip must not report success)" "[ '$rc' = '14' ]"
check "post-flip failure logged by name" "grep -q 'post-flip public health check FAILED' '$TMP/out.log'"
check "Caddy flipped BACK to :4000 (not left on the unproven :4001)" "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
check "reverted Caddyfile still caddy-valid" "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "unproven green slot disabled"      "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "active blue slot never stopped/disabled" "! grep -qE '(stop|disable --now) barkpark-slot@blue' '$SYSCTLLOG'"
check "legacy unit not touched on this failure" "! grep -qE 'disable --now barkpark($| )' '$SYSCTLLOG'"
check "no enable of the unproven slot"    "! grep -q 'enable barkpark-slot@green' '$SYSCTLLOG'"
check "state file NOT advanced"           "[ ! -f '$APP/.instance-deploy-last' ]"
check "slot sha stamp NOT left claiming an unproven build" "[ ! -e '$APP/.slots/green.sha' ]"
check "checkout reset --hard ran on the failure path" "grep -q 'reset --hard' '$GITLOG'"
rm -rf "$TMP"

echo "== Case 3c: the flip sed matches NOTHING -> refused, the live slot is never retired =="
# ROOT CAUSE this guards: the post-flip PUBLIC gate above claims to catch "a sed
# that missed the live upstream line". It CANNOT. Both slots serve
# /api/schemas, so when the flip is a no-op the OLD slot answers the public
# probe 200 through the UNCHANGED Caddyfile and the gate passes -- and the very
# next thing the script does is disable that old slot, leaving Caddy proxying a
# dead port. A Caddyfile whose upstream is spelled 127.0.0.1:<port> (no literal
# 'localhost:<slot port>' token) is invisible to the ACTIVE_PORT grep, the
# FLIP_FROM re-read AND the flip sed, so the file comes out byte-identical and
# every downstream check still says healthy. Only the file itself can see this.
setup_case
printf 'guerrilla.barkpark.cloud {\n\treverse_proxy 127.0.0.1:4000\n}\n' > "$CADDY"
rc="$(run_deploy 200 noopflipsha)"
check "exit 14 (not 0 -- a flip that never landed must not report success)" "[ '$rc' = '14' ]"
check "the no-op flip is named in the log"   "grep -q 'FLIP DID NOT LAND' '$TMP/out.log'"
check "Caddyfile upstream untouched"         "grep -q 'reverse_proxy 127.0.0.1:4000' '$CADDY'"
check "the LIVE slot was NEVER disabled"     "! grep -qE 'disable --now barkpark-slot@blue' '$SYSCTLLOG'"
check "the unproven green slot disabled"     "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "no enable of the unproven slot"       "! grep -q 'enable barkpark-slot@green' '$SYSCTLLOG'"
check "state file NOT advanced"              "[ ! -f '$APP/.instance-deploy-last' ]"
check "slot sha stamp NOT left claiming an unproven build" "[ ! -e '$APP/.slots/green.sha' ]"
rm -rf "$TMP"

echo "== Case 3d: the SUNSET /api/schemas route is GONE (post-2026-12-31) -> the deploy still completes =="
# ROOT CAUSE this guards: every blue/green health gate used to probe
# /api/schemas -- the last surviving legacy route, which
# BarkparkWeb.Plugs.LegacyDeprecation stamps `sunset: Wed, 31 Dec 2026
# 23:59:59 GMT`. The failure mode on that date is FAIL-CLOSED, not quiet: the
# probes capture the status with `-o /dev/null -w '%{http_code}'` and gate on
# `= 200`, so a 404 from a route retired ON SCHEDULE disables the
# freshly-booted slot, resets the checkout to the live sha and exits 24/14 --
# a healthy build on a healthy box, stopped, with the slot blamed in the log.
# The fake box answers /api/schemas with SCHEMAS_CODE (404 by default), so this
# case IS a healthy box on which the legacy route has already been removed.
setup_case
rc="$(run_deploy 200 sunsetgonesha)"
check "exit 0 with the legacy route already removed" "[ '$rc' = '0' ]"
check "Caddy flipped to :4001"            "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
check "state file = sunsetgonesha (it really completed)" "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'sunsetgonesha' ]"
check "the public gate probed /status.json and saw 200" "grep -q 'test.example/status.json = 200' '$TMP/out.log'"
check "nothing in the deploy log probes the sunset route" "! grep -q '/api/schemas' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case 3d-control: the same post-sunset box, SICK on the new path -> still fails closed =="
# The other direction. Swapping one URL for another can quietly DISARM a probe:
# a gate that passes for a healthy box proves nothing until it also STOPS for a
# box that is not serving. Same box as 3d, but /status.json answers 500.
setup_case
rc="$(run_deploy 500 sunsetsicksha)"
check "exit 14 (a sick box on the new path stops the deploy)" "[ '$rc' = '14' ]"
check "the unhealthy slot is named in the log" "grep -q 'slot green UNHEALTHY' '$TMP/out.log'"
check "Caddy never flipped"                "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
check "state file NOT advanced"            "[ ! -f '$APP/.instance-deploy-last' ]"
rm -rf "$TMP"

echo "== Case 3e: no health probe in the script is bound to a sunset-bearing route =="
# A PREDICATE over the file, not a memory of four line numbers: any bp_curl_code
# whose URL names /api/schemas is a gate on a published removal schedule.
check "no probe in instance-deploy.sh targets /api/schemas" "! grep -qE 'bp_curl_code.*/api/schemas' '$SCRIPT'"
check "the health path is ONE variable, not N literals" "[ \"\$(grep -c 'HEALTH_PATH' '$SCRIPT')\" -ge '5' ]"
check "the sunset date is recorded where a deploy owner reads" "grep -q 'sunset: Wed, 31 Dec 2026 23:59:59 GMT' '$SCRIPT'"
check "and so is the consequence (fail-closed, not quiet)" "grep -qi 'FAIL-CLOSED, NOT QUIET' '$SCRIPT'"

echo "== Case 4: production box (no .staging) REFUSES a non-main DEPLOY_REF =="
setup_case   # no $APP/.staging marker
rc="$(DEPLOY_REF=feature-x run_deploy 200 refusesha)"
check "exit 11"                           "[ '$rc' = '11' ]"
check "no fetch of the branch"            "! grep -q 'fetch' '$GITLOG'"
check "no hard reset to FETCH_HEAD"       "! grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "no pull either (refused first)"    "! grep -q 'pull --ff-only' '$GITLOG'"
check "no build attempted"               "[ ! -e '$APP/api/_build_green' ] && [ ! -e '$APP/api/_build_blue' ]"
check "no slot booted"                    "! grep -q 'restart barkpark-slot' '$SYSCTLLOG'"
check "Caddy upstream unchanged (:4000)"  "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
check "state file NOT written"            "[ ! -f '$APP/.instance-deploy-last' ]"
: > "$GITLOG"
rc="$(DEPLOY_REMOTE=fork run_deploy 200 refusesha)"   # ref=main, remote=fork
check "non-origin remote: exit 11"        "[ '$rc' = '11' ]"
check "non-origin remote: no git mutation" "! grep -qE 'fetch|reset --hard FETCH_HEAD|pull --ff-only' '$GITLOG'"
rm -rf "$TMP"

echo "== Case 5: production box, default ref -> fetch origin main + hard reset (divergence-proof) =="
setup_case
rc="$(run_deploy 200 defaultsha)"   # DEPLOY_REF unset -> main
check "exit 0"                            "[ '$rc' = '0' ]"
check "fetch origin main"                 "grep -q 'fetch origin main' '$GITLOG'"
check "hard reset to FETCH_HEAD"          "grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "NO ff-only pull (would jam on a divergent box HEAD)" "! grep -q 'pull --ff-only' '$GITLOG'"
check "healthy full flip to :4001"        "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
rm -rf "$TMP"

echo "== Case 6: staging box (.staging) deploys a branch, then a PR ref, full flip each =="
setup_case
touch "$APP/.staging"
rc="$(DEPLOY_REF=feature-x run_deploy 200 branchsha)"
check "branch exit 0"                     "[ '$rc' = '0' ]"
check "fetched origin feature-x"          "grep -q 'fetch origin feature-x' '$GITLOG'"
check "hard reset to FETCH_HEAD"          "grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "staging skips ff-only pull"        "! grep -q 'pull --ff-only' '$GITLOG'"
check "staging skips artifact checkout"   "! grep -q 'checkout -- .' '$GITLOG'"
check "green root built (full flip)"      "[ -f '$APP/api/_build_green/prod/MARKER' ]"
check "Caddy flipped to :4001"            "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(DEPLOY_REF=pull/123/head run_deploy 200 prsha)"
check "PR-ref exit 0"                     "[ '$rc' = '0' ]"
check "fetched origin pull/123/head"      "grep -q 'fetch origin pull/123/head' '$GITLOG'"
check "PR hard reset to FETCH_HEAD"       "grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "blue root built this time"         "[ -f '$APP/api/_build_blue/prod/MARKER' ]"
check "Caddy flipped back to :4000"       "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(DEPLOY_REMOTE=fork DEPLOY_REF=feature-y run_deploy 200 forksha)"
check "non-origin remote honored on staging" "grep -q 'fetch fork feature-y' '$GITLOG'"
check "non-origin remote: hard reset ran"    "grep -q 'reset --hard FETCH_HEAD' '$GITLOG'"
check "non-origin remote: exit 0"            "[ '$rc' = '0' ]"
rm -rf "$TMP"

echo "== Case 7: coalesce no-op, then rm STATE forces a rebuild =="
setup_case
run_deploy 200 coalsha >/dev/null        # first healthy deploy writes STATE=coalsha
check "state file = coalsha"              "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'coalsha' ]"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_deploy 200 coalsha)"           # same HEAD, STATE matches -> no-op
check "coalesce exit 0"                   "[ '$rc' = '0' ]"
check "coalesce: no build"                "[ \"\$(grep -c compile '$MIXLOG')\" = '0' ]"
check "coalesce: no slot restart"         "! grep -q 'restart barkpark-slot' '$SYSCTLLOG'"
rm -f "$APP/.instance-deploy-last"        # the force-rebuild lever
: > "$MIXLOG"; : > "$SYSCTLLOG"
rc="$(run_deploy 200 coalsha)"
check "rebuild after rm STATE: exit 0"    "[ '$rc' = '0' ]"
check "rebuild recompiled (2 compile lines)" "[ \"\$(grep -c compile '$MIXLOG')\" = '2' ]"
check "state file re-written = coalsha"   "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'coalsha' ]"
rm -rf "$TMP"

echo "== Case 8: rollback refusals — not_supported, no_previous_slot, lock held =="
setup_case
rc="$(run_preflight freshsha)"            # no .slots dir at all (pre-stamp box)
check "preflight on pre-slot box: exit 22 not_supported" "[ '$rc' = '22' ]"
run_deploy 200 v1sha >/dev/null           # ONE deploy: green live, blue never built
cp "$CADDY" "$TMP/caddy.before"
: > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_preflight v1sha)"
check "preflight single-deploy box: exit 21 no_previous_slot" "[ '$rc' = '21' ]"
rc="$(run_rollback 200 v1sha)"
check "rollback single-deploy box: exit 21 no_previous_slot"  "[ '$rc' = '21' ]"
check "refusal leaves Caddyfile byte-identical" "cmp -s '$CADDY' '$TMP/caddy.before'"
check "refusal makes zero systemctl mutations"  "! grep -qE 'restart|enable|disable|reload' '$SYSCTLLOG'"
check "refusal never resets the checkout"       "! grep -q 'reset --hard' '$GITLOG'"
rc="$(FLOCK_FAIL=1 run_preflight v1sha)"
check "deploy lock held: exit 23 already_running" "[ '$rc' = '23' ]"
rm -rf "$TMP"

echo "== Case 9: happy rollback — two deploys populate both slots, --rollback flips back =="
setup_case
run_deploy 200 v1sha >/dev/null           # green live :4001, .slots/green.sha=v1sha
run_deploy 200 v2sha >/dev/null           # blue live :4000,  .slots/blue.sha=v2sha
check "both slot stamps recorded"         "[ \"\$(cat '$APP/.slots/green.sha')\" = 'v1sha' ] && [ \"\$(cat '$APP/.slots/blue.sha')\" = 'v2sha' ]"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_preflight v2sha)"
check "preflight exit 0"                  "[ '$rc' = '0' ]"
check "preflight prints TARGET_SLOT=green" "grep -q '^TARGET_SLOT=green$' '$TMP/preflight.log'"
check "preflight prints TARGET_SHA=v1sha"  "grep -q '^TARGET_SHA=v1sha$' '$TMP/preflight.log'"
check "preflight is read-only"            "! grep -qE 'restart|enable|disable|reload' '$SYSCTLLOG' && ! grep -q 'reset --hard' '$GITLOG'"
rc="$(run_rollback 200 v2sha)"
check "rollback exit 0"                   "[ '$rc' = '0' ]"
check "checkout reset to the stamp sha"   "grep -q 'reset --hard v1sha' '$GITLOG'"
check "old slot rebooted"                 "grep -q 'restart barkpark-slot@green' '$SYSCTLLOG'"
check "Caddy flipped back to :4001"       "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
check "rollback flip sed left :4010 untouched" "[ \"\$(grep -c 'localhost:4010' '$CADDY')\" = '1' ]"
check "rollback flip sed left :4020 untouched" "[ \"\$(grep -c 'localhost:4020' '$CADDY')\" = '1' ]"
check "rolled-back Caddyfile caddy-valid" "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "STATE rewritten to rolled-back sha" "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'v1sha' ]"
check "rolled-back slot enabled (reboot-safe)" "grep -q 'enable barkpark-slot@green' '$SYSCTLLOG'"
check "rolled-away slot retired"          "grep -q 'disable --now barkpark-slot@blue' '$SYSCTLLOG'"
check "no rebuild during rollback"        "[ \"\$(grep -c compile '$MIXLOG')\" = '0' ]"
rm -rf "$TMP"

echo "== Case 9c: rollback past bound field seals is refused while v2 seals exist =="
# Ruling #18 bind half: a target sha without FieldCipher's @bound_version (the
# fake git show prints nothing, i.e. "predates") cannot open "_bpenc": 2 seals.
setup_case
run_deploy 200 v1sha >/dev/null
run_deploy 200 v2sha >/dev/null
cp "$CADDY" "$TMP/caddy.before"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(FAKE_V2_SEALS=3 run_preflight v2sha)"
check "v2 seals present: exit 25 v2_seals_unreadable" "[ '$rc' = '25' ]"
check "the refusal is named in the log"   "grep -q 'v2_seals_unreadable' '$TMP/preflight.log'"
check "refusal prints no TARGET_SHA"      "! grep -q '^TARGET_SHA=' '$TMP/preflight.log'"
check "refusal leaves Caddyfile byte-identical" "cmp -s '$CADDY' '$TMP/caddy.before'"
check "refusal never resets the checkout" "! grep -q 'reset --hard' '$GITLOG'"
rc="$(FAKE_V2_SEALS=0 run_preflight v2sha)"
check "no v2 seals: exit 0"               "[ '$rc' = '0' ]"
rc="$(FAKE_V2_SEALS=3 BARKPARK_ROLLBACK_ALLOW_V2_SEALS=1 run_preflight v2sha)"
check "explicit accept: exit 0"           "[ '$rc' = '0' ]"
rc="$(run_preflight v2sha)"
check "count unknown: exit 0 with a WARN" "[ '$rc' = '0' ] && grep -q 'could not count v2 seals' '$TMP/preflight.log'"
rm -rf "$TMP"
echo "== Case 9b: a rollback flip that matches NOTHING is refused, live slot kept =="
# The rollback path's own post-flip curl is deliberately log-only (its pre-flip
# own-port loop is the gate), so a no-op rewrite here has NOTHING downstream to
# catch it: without the landed-check it logged ROLLED BACK, rewrote STATE,
# exited 0 -- and then disabled the slot Caddy was still pointing at.
setup_case
run_deploy 200 v1sha >/dev/null           # green live :4001
run_deploy 200 v2sha >/dev/null           # blue live  :4000
: > "$SYSCTLLOG"; : > "$GITLOG"
# Make the live upstream invisible to the grep AND to the sed, without touching
# the armed /mcp and /connectors routes.
sed -i.bak 's/reverse_proxy localhost:4000/reverse_proxy 127.0.0.1:4000/' "$CADDY" && rm -f "$CADDY.bak"
rc="$(run_rollback 200 v2sha)"
check "rollback exit 24 (not 0)"             "[ '$rc' = '24' ]"
check "the no-op flip is named in the log"   "grep -q 'FLIP DID NOT LAND' '$TMP/rollback.log'"
check "no ROLLED BACK claim"                 "! grep -q 'ROLLED BACK' '$TMP/rollback.log'"
check "Caddyfile upstream untouched"         "grep -q 'reverse_proxy 127.0.0.1:4000' '$CADDY'"
check "the LIVE blue slot was NEVER disabled" "! grep -qE 'disable --now barkpark-slot@blue' '$SYSCTLLOG'"
check "the rollback target slot re-disabled" "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "checkout reset back to the live sha"  "grep -q 'reset --hard v2sha' '$GITLOG'"
rm -rf "$TMP"

echo "== Case 10: unhealthy rollback fails CLOSED — Caddy untouched, slot re-disabled, checkout back =="
setup_case
run_deploy 200 v1sha >/dev/null
run_deploy 200 v2sha >/dev/null           # blue live :4000, green idle at v1sha
cp "$CADDY" "$TMP/caddy.before"
: > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_rollback 000 v2sha)"            # resurrected slot never turns healthy
check "exit 24 unhealthy_fail_closed"     "[ '$rc' = '24' ]"
check "Caddyfile byte-identical (no flip)" "cmp -s '$CADDY' '$TMP/caddy.before'"
check "resurrected slot re-disabled"      "grep -q 'disable --now barkpark-slot@green' '$SYSCTLLOG'"
check "live blue slot never touched"      "! grep -qE '(stop|disable --now) barkpark-slot@blue' '$SYSCTLLOG'"
check "checkout reset back to live sha"   "grep -q 'reset --hard v2sha' '$GITLOG'"
check "STATE untouched (still v2sha)"     "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'v2sha' ]"
check "no caddy reload attempted"         "! grep -q 'reload caddy' '$SYSCTLLOG'"
rm -rf "$TMP"

echo "== Case 11: barkpark-mcp install guard — enabled only when bp advertises --http =="
setup_case
rc="$(GO_HTTP=1 run_deploy 200 mcpsha)"
check "exit 0"                            "[ '$rc' = '0' ]"
check "mcp unit installed"                "grep -q 'barkpark-mcp.service /etc/systemd/system/barkpark-mcp.service' '$SYSCTLLOG'"
check "mcp unit enabled + restarted"      "grep -q 'systemctl enable barkpark-mcp' '$SYSCTLLOG' && grep -q 'systemctl restart barkpark-mcp' '$SYSCTLLOG'"
check "mcp binary installed under its own name" "grep -q 'install -m 0755 .* /usr/local/bin/barkpark-mcp' '$SYSCTLLOG'"
check "mcp.env pins the stable front"     "grep -q '^BARKPARK_API_URL=https://test.example$' '$TMP/mcp.env'"
check "mcp.env carries the listen addr"   "grep -q '^BARKPARK_MCP_HTTP_ADDR=127.0.0.1:4010$' '$TMP/mcp.env'"
check "mcp.env holds NO token (forward-through D18)" "! grep -qi 'token' '$TMP/mcp.env'"
check "committed unit holds NO token env line" "! grep -qiE '^(Environment|ExecStart).*TOKEN' '$HERE/systemd/barkpark-mcp.service'"
check "mcp route armed alongside"         "[ \"\$(grep -c 'BARKPARK_MCP_ROUTE' '$CADDY')\" = '1' ]"
# task-1a641b21d19595d3 — the deploy step must READ the unit after the restart,
# not trust `systemctl restart`'s exit (Type=simple: it returns on fork).
check "mcp step re-reads is-active after the restart" "grep -q 'systemctl is-active barkpark-mcp' '$SYSCTLLOG'"
check "mcp step reports the unit ACTIVE by its own state" "grep -q 'barkpark-mcp active after' '$TMP/out.log'"
check "mcp step never claims 'enabled' off restart alone" "! grep -q 'barkpark-mcp enabled (' '$TMP/out.log'"
# The committed unit carries a START LIMIT: a serve that fails on every start
# stops after the burst instead of restarting every 10 s forever.
check "committed unit declares StartLimitIntervalSec" "grep -qE '^StartLimitIntervalSec=[0-9]+' '$HERE/systemd/barkpark-mcp.service'"
check "committed unit declares StartLimitBurst"       "grep -qE '^StartLimitBurst=[0-9]+' '$HERE/systemd/barkpark-mcp.service'"
check "start limit sits in [Unit] (systemd ignores it in [Service])" "awk '/^\\[Unit\\]/{u=1} /^\\[Service\\]/{u=0} u && /^StartLimit(IntervalSec|Burst)=/{n++} END{exit n==2?0:1}' '$HERE/systemd/barkpark-mcp.service'"
: > "$SYSCTLLOG"
rm -f "$TMP/mcp.env" "$APP/.instance-deploy-last"   # force a re-run; the unit now DIES after the restart
rc="$(GO_HTTP=1 UNIT_ACTIVE=failed run_deploy 200 mcpsha3)"
check "crash-looping mcp unit: deploy still exit 0 (non-fatal)" "[ '$rc' = '0' ]"
check "crash-looping mcp unit: named in the deploy log as NOT active" "grep -q 'WARN: barkpark-mcp is NOT active after' '$TMP/out.log'"
check "crash-looping mcp unit: state word carried (failed)" "grep -q 'state=failed' '$TMP/out.log'"
: > "$SYSCTLLOG"
rm -f "$TMP/mcp.env" "$APP/.instance-deploy-last"   # force a re-run; build now FAILS
rc="$(GO_FAIL=1 run_deploy 200 mcpsha2)"
check "go build failure: deploy still exit 0 (non-fatal)" "[ '$rc' = '0' ]"
check "go build failure: unit NOT enabled" "! grep -q 'enable barkpark-mcp' '$SYSCTLLOG'"
check "go build failure: no mcp.env written" "[ ! -f '$TMP/mcp.env' ]"
rm -rf "$TMP"

echo "== Case 12: barkpark-connectors install guard — node / npm / tsx / crash-loop =="
setup_case
# (a) no usable node: asdf has no nodejs and the bare `node` on PATH is a shim
# that cannot run. The unit must NOT be installed and the deploy must still pass.
rm -rf "$TMP/home/.asdf/installs"
rc="$(NODE_MISSING=1 run_deploy 200 nonodesha)"
check "no node: deploy still exit 0 (non-fatal)"  "[ '$rc' = '0' ]"
check "no node: unit NOT enabled"                 "! grep -q 'enable barkpark-connectors' '$SYSCTLLOG'"
check "no node: no connectors.env written"        "[ ! -f '$TMP/connectors.env' ]"
check "no node: refused honestly in the log"      "grep -q 'no usable node' '$TMP/out.log'"
check "no node: route STILL armed (upstream just dead -> maintenance 503)" "[ \"\$(grep -c 'BARKPARK_CONNECTORS_ROUTE' '$CADDY')\" = '1' ]"
rm -rf "$TMP"

# (b) npm ci fails: no unit, no env file, deploy survives.
setup_case
rc="$(NPM_FAIL=1 run_deploy 200 npmfailsha)"
check "npm ci failure: deploy still exit 0"       "[ '$rc' = '0' ]"
check "npm ci failure: unit NOT enabled"          "! grep -q 'enable barkpark-connectors' '$SYSCTLLOG'"
check "npm ci failure: no connectors.env written" "[ ! -f '$TMP/connectors.env' ]"
check "npm ci failure logged honestly"            "grep -q 'npm ci failed' '$TMP/out.log'"
rm -rf "$TMP"

# (c) deps installed but no tsx runner (an --omit=dev regression): the unit's
# ExecStart would point at a missing file, so the guard must refuse.
setup_case
rc="$(NPM_NO_TSX=1 run_deploy 200 notsxsha)"
check "no tsx runner: deploy still exit 0"        "[ '$rc' = '0' ]"
check "no tsx runner: unit NOT enabled"           "! grep -q 'enable barkpark-connectors' '$SYSCTLLOG'"
check "no tsx runner: refused honestly"           "grep -q 'no tsx runner' '$TMP/out.log'"
rm -rf "$TMP"

# (d) the bridge boots and immediately dies (missing config): systemd would
# Restart=on-failure it forever, so the deploy DISABLES it again and says so.
setup_case
rc="$(UNIT_ACTIVE=failed run_deploy 200 crashsha)"
check "crash-looping bridge: deploy still exit 0" "[ '$rc' = '0' ]"
check "crash-looping bridge: unit disabled again" "grep -q 'disable --now barkpark-connectors' '$SYSCTLLOG'"
check "crash-looping bridge: named honestly"      "grep -q 'did not stay active' '$TMP/out.log'"
check "crash-looping bridge: app slot still flipped (:4001)" "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
rm -rf "$TMP"

# (e) healthy bridge WITH an HTTP surface: the health probe is log-only, and a
# 200 on the path prefix is what the post-merge live check asks for.
setup_case
rc="$(CONNECTORS_HEALTH_CODE=200 run_deploy 200 healthsha)"
check "healthy bridge: exit 0"                    "[ '$rc' = '0' ]"
check "healthy bridge: unit stays enabled"        "grep -q 'systemctl enable barkpark-connectors' '$SYSCTLLOG' && ! grep -q 'disable --now barkpark-connectors' '$SYSCTLLOG'"
check "healthy bridge: health probe logged 200"   "grep -q '/connectors/health = 200' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case 13: the shared Caddyfile lock (site-spawner D27) — a concurrent site-deploy cannot lose the port flip =="
# THE RACE, reproduced against the REAL scripts. $CADDYFILE has two writers:
# this script's blue/green port flip and site-deploy.sh's /sites/<slug>/ route
# arming. Both do read -> backup -> rewrite -> mv. If site-deploy READS before
# our flip lands and WRITES after it, its stale write silently discards the flip
# — and then reloads Caddy onto the slot we are about to `disable --now`: a hard
# 502 on the content API. `caddy validate` passes in BOTH processes, because a
# lost update is syntactically VALID config — which is why the backup/validate/
# revert discipline both scripts already had could never catch this.
#
# Determinism: a slow-awk shim makes site-deploy read the Caddyfile NOW, touch a
# sentinel, and write 6s LATER. The test waits for the sentinel, then runs the
# deploy — so the interleave is forced, not raced.
# FAIL-BEFORE vs FIXED is the SAME code both times; the only difference is
# whether flock is real (fixed) or a no-op stub (locking defeated = the old
# behaviour). Needs a real flock(1) — absent on macOS.
if ! command -v flock >/dev/null 2>&1; then
  SELFTEST_SKIPPED=1
  echo "  SKIP: flock(1) required (absent on macOS) — run this case on Linux/CI"
elif ! command -v python3 >/dev/null 2>&1; then
  SELFTEST_SKIPPED=1
  echo "  SKIP: python3 required (site-deploy's throwaway health server)"
else
  race_setup() {
    setup_case
    run_deploy 200 racebase >/dev/null     # arms maintenance/mcp/connectors, flips :4000 -> :4001
    rm -f "$APP/.instance-deploy-last"     # so the racing deploy is not coalesced away
    # A staged, healthy site release: site-deploy takes its SKIP_BUILD path (no
    # npm) and goes PLAN -> HEALTH -> arm -> SWITCH.
    SITES="$TMP/sites"; mkdir -p "$SITES/racesite/releases/r1"
    printf '<meta name="bp-build-id" content="r1"><meta name="bp-content-rev" content="rev1"><meta name="bp-doc-id" content="doc1">' \
      > "$SITES/racesite/releases/r1/index.html"
    SENT="$TMP/site-read-done"; rm -f "$SENT"
    SLOW="$TMP/slowbin"; mkdir -p "$SLOW" "$TMP/nolock" "$TMP/empty"
    REAL_AWK="$(command -v awk)"
    # Read the input NOW, signal, sleep, THEN write: the read-early/write-late
    # half of a lost update. /bin/sleep by absolute path — a fake `sleep` on PATH
    # would make the window vanish.
    # ONLY the Caddyfile read is slowed. site-deploy also awks the SERVED html in
    # its health gate (meta_value): slowing that fired the sentinel during HEALTH,
    # long before the Caddyfile was ever read — which let both halves of this case
    # pass for the wrong reason. A green that proves nothing is worse than a red.
    cat > "$SLOW/awk" <<EOF
#!/usr/bin/env bash
slow=0
for a in "\$@"; do [ "\$a" = "$CADDY" ] && slow=1; done
[ "\$slow" = 0 ] && exec "$REAL_AWK" "\$@"
out="\$("$REAL_AWK" "\$@")"
: > "$SENT"
/bin/sleep "\${RACE_AWK_DELAY:-6}"
printf '%s\n' "\$out"
EOF
    printf '#!/usr/bin/env bash\nexit 0\n' > "$SLOW/systemctl"   # never touch the host's caddy
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/nolock/flock" # locking DEFEATED
    chmod +x "$SLOW"/* "$TMP/nolock/flock"
  }
  # site-deploy in the background. $1 = a PATH dir prepended for lock behaviour
  # (nolock/ = stubbed flock; empty/ = the REAL flock). Everything else it needs
  # (curl, python3, perl, caddy) is real.
  run_site_arm() {
    env PATH="$1:$SLOW:$PATH" \
      SITE_SLUG=racesite BUILD_ID=r1 CONTENT_REV=rev1 \
      BARKPARK_SITES_DIR="$SITES" BARKPARK_CADDYFILE="$CADDY" \
      BARKPARK_SITE_DEPLOY_LOCK="$TMP/site.lock" \
      BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
      bash "$HERE/site-deploy.sh" > "$TMP/site.log" 2>&1 &
  }
  await_read() { local _i; for _i in $(seq 1 400); do [ -f "$SENT" ] && return 0; /bin/sleep 0.05; done; return 1; }

  # --- FAIL-BEFORE: locking defeated on both sides -> the flip is LOST.
  race_setup
  run_site_arm "$TMP/nolock"; sitepid=$!            # $FAKE/flock (no-op) is still on instance-deploy's PATH
  check "fail-before: site-deploy reached its Caddyfile read" "await_read"
  rc="$(run_deploy 200 raceflip)"                   # flips :4001 -> :4000 while site-deploy sleeps
  wait "$sitepid"
  check "fail-before: instance-deploy believes it flipped (exit 0)" "[ '$rc' = '0' ]"
  check "fail-before: the port flip is LOST (upstream still :4001)" "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
  check "fail-before: the lost update is still caddy-VALID (validate is blind to it)" \
    "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
  rm -rf "$TMP"

  # --- FIXED: both writers take the REAL shared lock -> both mutations survive.
  race_setup
  rm -f "$FAKE/flock"                               # instance-deploy takes the REAL lock
  run_site_arm "$TMP/empty"; sitepid=$!             # ... and so does site-deploy
  check "fixed: site-deploy reached its Caddyfile read" "await_read"
  rc="$(run_deploy 200 raceflip)"                   # must BLOCK on fd 8 until the arm completes
  wait "$sitepid"; site_rc=$?
  check "fixed: site-deploy exit 0"                 "[ '$site_rc' = '0' ]"
  check "fixed: instance-deploy exit 0"             "[ '$rc' = '0' ]"
  check "fixed: the port flip SURVIVED (upstream :4000)" "[ \"\$(first_upstream)\" = 'localhost:4000' ]"
  check "fixed: the site route SURVIVED too (neither writer lost)" "grep -q 'BARKPARK_SITE_ROUTE:racesite' '$CADDY'"
  check "fixed: the /mcp + /connectors routes survived" \
    "[ \"\$(grep -c 'localhost:4010' '$CADDY')\" = '1' ] && [ \"\$(grep -c 'localhost:4020' '$CADDY')\" = '1' ]"
  check "fixed: Caddyfile still caddy-valid"        "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
  check "fixed: site-deploy actually armed under the lock (it waited, nobody deadlocked)" \
    "grep -q 'armed caddy /sites/racesite route' '$TMP/site.log' || grep -q 'caddy reload failed (config valid)' '$TMP/site.log'"
  rm -rf "$TMP"
fi

echo "== Case 14: slot-env regen PRESERVES an operator-set BARKPARK_SITE_DEPLOY_APPLY (D38) =="
# The seam-enable flag lives in .slots/%i.env (read at BEAM boot via the unit's
# EnvironmentFile). The generator truncate-regenerates both env files EVERY
# deploy — before this fix the flag was silently dropped, reverting the
# site-deploy admin route to 503. Seed the flag BEFORE a deploy, prove it
# survives the regen, and prove the untouched slot does NOT get it hardcoded on.
setup_case
mkdir -p "$APP/.slots"
printf 'BARKPARK_SITE_DEPLOY_APPLY=1\n' > "$APP/.slots/green.env"   # operator opt-in, pre-deploy
rc="$(run_deploy 200 seedsha1)"                                    # blue active -> deploys green
check "exit 0"                                    "[ '$rc' = '0' ]"
check "seeded flag survives regen (green.env)"    "grep -q '^BARKPARK_SITE_DEPLOY_APPLY=1\$' '$APP/.slots/green.env'"
check "slot env files still written (regression anchor)" "grep -q 'BARKPARK_PORT_OVERRIDE=4001' '$APP/.slots/green.env' && grep -q '_build_blue' '$APP/.slots/blue.env'"
check "flag NOT hardcoded onto the unseeded slot (fail-closed)" "! grep -q 'BARKPARK_SITE_DEPLOY_APPLY' '$APP/.slots/blue.env'"
# Survives a SECOND deploy too — the one that TARGETS blue still rewrites
# green.env, the exact truncation that dropped the flag before.
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 seedsha2)"                                    # green active -> deploys blue, rewrites green.env
check "second deploy exit 0"                      "[ '$rc' = '0' ]"
check "flag still present after a full regen cycle" "grep -q '^BARKPARK_SITE_DEPLOY_APPLY=1\$' '$APP/.slots/green.env'"
check "unseeded blue slot still has no flag"      "! grep -q 'BARKPARK_SITE_DEPLOY_APPLY' '$APP/.slots/blue.env'"
rm -rf "$TMP"

echo "== Case 15: cloud-sandbox-runner install (connectors D265) — wrapper execs barkpark-node, NOT the env-node shebang =="
# NON-VACUITY (D266): file-presence alone would GREEN a shebang-only no-op (a bare
# copy of the runner, whose `#!/usr/bin/env node` line cannot resolve node on the
# live BEAM PATH). So the load-bearing check is on the wrapper CONTENT — it must
# exec /usr/local/bin/barkpark-node — plus a byte-cmp of the installed .mjs against
# the checkout source. Deleting the install lines flips EXACTLY these checks red;
# every earlier case stays green (mutation-proof captured in the wave paper).
setup_case
rc="$(run_deploy 200 runnersha)"
check "runner install: deploy exit 0 (non-fatal region)" "[ '$rc' = '0' ]"
check "runner install: wrapper present + executable"     "[ -x '$TMP/cloud-sandbox-runner' ]"
check "runner install: wrapper is a POSIX sh script"     "[ \"\$(head -1 '$TMP/cloud-sandbox-runner')\" = '#!/bin/sh' ]"
check "runner install: wrapper CONTENT execs barkpark-node (not the env-node shebang)" "grep -q '^exec /usr/local/bin/barkpark-node ' '$TMP/cloud-sandbox-runner'"
check "runner install: wrapper hands the .mjs to barkpark-node with argv passthrough" "grep -q '/usr/local/bin/cloud-sandbox-runner.mjs \"\$@\"' '$TMP/cloud-sandbox-runner'"
check "runner install: wrapper is exactly 2 lines"       "[ \"\$(wc -l < '$TMP/cloud-sandbox-runner')\" -eq 2 ]"
check "runner install: .mjs installed"                   "[ -f '$TMP/cloud-sandbox-runner.mjs' ]"
check "runner install: installed .mjs is cmp-identical to the checkout source" "cmp -s '$TMP/cloud-sandbox-runner.mjs' '$APP/scripts/connectors/cloud-sandbox-runner.mjs'"
check "runner install: success logged honestly"          "grep -q 'cloud-sandbox-runner installed' '$TMP/out.log'"
# Idempotent redeploy: a second deploy re-copies both and stays green + identical.
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 runnersha2)"
check "runner redeploy: exit 0"                          "[ '$rc' = '0' ]"
check "runner redeploy: wrapper still execs barkpark-node" "grep -q '^exec /usr/local/bin/barkpark-node ' '$TMP/cloud-sandbox-runner'"
check "runner redeploy: .mjs still cmp-identical to source" "cmp -s '$TMP/cloud-sandbox-runner.mjs' '$APP/scripts/connectors/cloud-sandbox-runner.mjs'"
check "runner redeploy: no leftover .new tmpfiles"       "[ ! -e '$TMP/cloud-sandbox-runner.new' ] && [ ! -e '$TMP/cloud-sandbox-runner.mjs.new' ]"
rm -rf "$TMP"

# Missing source: the deploy must stay green (non-fatal) and say so — never brick
# a good deploy because a checkout lacks the runner.
setup_case
rm -f "$APP/scripts/connectors/cloud-sandbox-runner.mjs"
rc="$(run_deploy 200 norunnersha)"
check "no runner source: deploy still exit 0 (non-fatal)" "[ '$rc' = '0' ]"
check "no runner source: nothing installed"               "[ ! -e '$TMP/cloud-sandbox-runner' ]"
check "no runner source: refused honestly (binary_not_found until next deploy)" "grep -q 'cloud-sandbox-runner NOT installed' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case 16: BARKPARK_TRUSTED_PROXIES backfill — the x-forwarded-for trust boundary =="
# The control plane's egress address must reach the box's .env or the caller
# address it relays is DISBELIEVED and every proxied request keys on ONE bucket per
# team (the pre-#6224 coarseness). Four states, all of them here: configured,
# already-set (never clobbered), malformed (refused — runtime.exs would raise at
# boot), absent (commented placeholder + a loud log, deploy still green).
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS=203.0.113.7 run_deploy 200 xffsha)"
check "configured: exit 0"                        "[ '$rc' = '0' ]"
check "configured: exact line written"            "grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env'"
check "configured: logged honestly"               "grep -q 'added BARKPARK_TRUSTED_PROXIES=203.0.113.7' '$TMP/out.log'"
check "configured: no placeholder comment"        "! grep -q '^# BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
# A second deploy must NOT duplicate or rewrite the line — provisioning may have
# written it, and an operator may trust a different front.
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rm -f "$APP/.instance-deploy-last"
rc="$(BARKPARK_CLOUD_EGRESS_IPS=198.51.100.9 run_deploy 200 xffsha2)"
check "existing line: exit 0"                     "[ '$rc' = '0' ]"
check "existing line: NEVER overwritten"          "grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env'"
check "existing line: exactly one, no duplicate"  "[ \"\$(grep -c '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env')\" = '1' ]"
check "existing line: left-untouched logged"      "grep -q 'BARKPARK_TRUSTED_PROXIES already set' '$TMP/out.log'"
rm -rf "$TMP"

# Malformed: a CIDR range (the tempting wrong answer — the Elixir side REFUSES it
# because trusting a range lets any host in it forge every bucket key) and a
# hostname. Neither may be written: runtime.exs raises on a non-IP entry, so the
# write would brick the app at the slot restart later in this very run.
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS=10.0.0.0/8 run_deploy 200 cidrsha)"
check "CIDR: deploy still exit 0 (non-fatal)"     "[ '$rc' = '0' ]"
check "CIDR: NOT written"                         "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "CIDR: refused loudly"                      "grep -q 'WARN: BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
check "CIDR: the refusal NAMES the entry it refused" "grep -q \"REFUSED by the validator: entry '10.0.0.0/8'\" '$TMP/out.log'"
check "CIDR: a refusal never reads as 'nothing supplied'" "! grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
check "CIDR: a refusal writes no placeholder"      "! grep -q '^# BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
rm -rf "$TMP"
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS=barkpark.cloud run_deploy 200 hostsha)"
check "hostname: NOT written (runtime.exs takes IPs only)" "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "hostname: refused loudly"                  "grep -q 'WARN: BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
check "hostname: the refusal NAMES the entry"     "grep -q \"REFUSED by the validator: entry 'barkpark.cloud'\" '$TMP/out.log'"
rm -rf "$TMP"
# A mixed list must be refused WHOLE — one good hop does not license a bad one.
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS='203.0.113.7,notanip' run_deploy 200 mixedsha)"
check "mixed list: refused whole (no partial write)" "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "mixed list: names the BAD entry, not the good one" "grep -q \"entry 'notanip'\" '$TMP/out.log' && ! grep -q \"entry '203.0.113.7'\" '$TMP/out.log'"
rm -rf "$TMP"
# A valid v4+v6 pair IS accepted (a CP that reaches instances over both).
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS='203.0.113.7, 2a01:4f9::1' run_deploy 200 v6sha)"
check "v4+v6 pair accepted verbatim"              "grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7, 2a01:4f9::1\$' '$APP/.env'"
rm -rf "$TMP"

# Absent: the honest gap. A commented placeholder lands in .env, the log names the
# cost, and the deploy stays green — a missing trust list is coarse bucketing, not
# an outage, so it must never fail a deploy.
setup_case
rc="$(run_deploy 200 noxffsha)"
check "absent: exit 0"                            "[ '$rc' = '0' ]"
check "absent: no live line written"              "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "absent: commented placeholder written"     "grep -q '^# BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env'"
check "absent: gap logged loudly"                 "grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
check "absent: never reads as a refusal"          "! grep -q 'REFUSED by the validator' '$TMP/out.log' && grep -q 'nothing was refused' '$TMP/out.log'"
# The placeholder must survive being SOURCED (the script does `set -a; . ./.env`)
# and must not become a live value on the next deploy either.
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 noxffsha2)"
check "absent redeploy: exit 0 (comment is sourceable)" "[ '$rc' = '0' ]"
check "absent redeploy: still no live line"       "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "absent redeploy: placeholder NOT re-appended (.env does not grow)" "[ \"\$(grep -c '^# BARKPARK_TRUSTED_PROXIES=' '$APP/.env')\" = '1' ]"
check "absent redeploy: gap still logged (visible every deploy)" "grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
rm -rf "$TMP"

# Blank: SET but holding only separators/whitespace. That is "nothing supplied",
# not "the validator refused an entry" — it takes the absent branch (placeholder +
# the no-IPs WARN) and says the variable was set, so the two stay apart in a log.
setup_case
rc="$(BARKPARK_CLOUD_EGRESS_IPS=' , ' run_deploy 200 blankxffsha)"
check "blank: exit 0"                             "[ '$rc' = '0' ]"
check "blank: no live line written"               "! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
check "blank: treated as EMPTY (placeholder + no-IPs WARN)" "grep -q '^# BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env' && grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS supplied' '$TMP/out.log'"
check "blank: says it was SET but empty, and never reads as a refusal" "grep -q 'is set but holds no entries' '$TMP/out.log' && ! grep -q 'REFUSED by the validator' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case 16a: the self-update hand-off carries BARKPARK_CLOUD_EGRESS_IPS into instance-deploy.sh =="
# task-b4b2bb60b63e28ea. A customer box is updated by POST /v1/admin/self-update:
# the control plane sends the egress list, SelfUpdateController.egress_env/1
# hands it to Barkpark.SelfUpdate.Runner as process env, and the Runner runs
# scripts/self-update.sh — which, on a .slots box, `exec`s instance-deploy.sh.
# Case 16 sets the variable on instance-deploy.sh DIRECTLY, so nothing proved the
# LAST hop: an `env -i`, a sudo, or a wrapper in self-update.sh would drop the
# list and every customer box would stay coarse-bucketed with a green update.
# This drives the REAL scripts/self-update.sh from a staged checkout root.
stage_self_update() { # $1 = staged self-update.sh body source
  SU="$TMP/su"; mkdir -p "$SU/scripts" "$SU/deploy" "$SU/.slots"
  cp "$1" "$SU/scripts/self-update.sh"
  cp "$SCRIPT" "$SU/deploy/instance-deploy.sh"
  RUN_ENTRY="$SU/scripts/self-update.sh"
}
SELF_UPDATE="$HERE/../scripts/self-update.sh"

setup_case
stage_self_update "$SELF_UPDATE"
rc="$(BARKPARK_CLOUD_EGRESS_IPS=203.0.113.7 RUN_ENTRY="$RUN_ENTRY" run_deploy 200 suxffsha)"
check "self-update: exit 0"                          "[ '$rc' = '0' ]"
check "self-update: delegated to instance-deploy.sh" "grep -q 'blue/green slot box — delegating to deploy/instance-deploy.sh' '$TMP/out.log'"
check "self-update: egress list reached the deploy (line written)" "grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env' && grep -q 'added BARKPARK_TRUSTED_PROXIES=203.0.113.7' '$TMP/out.log'"
check "self-update: no 'nothing supplied' WARN"      "! grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
rm -rf "$TMP"

# CONTROL: the same hand-off with the variable UNSET logs the gap — so the arm
# above is reading the variable, not a default.
setup_case
stage_self_update "$SELF_UPDATE"
rc="$(RUN_ENTRY="$RUN_ENTRY" run_deploy 200 sunoxffsha)"
check "self-update, unset: exit 0 and the gap is logged" "[ '$rc' = '0' ] && grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log' && ! grep -q '^BARKPARK_TRUSTED_PROXIES=' '$APP/.env'"
rm -rf "$TMP"

# MUTATION: a self-update.sh that scrubs its environment before the exec (the
# shape a future sudo/env -i wrapper takes) must be CAUGHT by the arm above:
# the list never arrives, and the deploy logs the gap instead.
setup_case
sed 's#^  exec bash deploy/instance-deploy.sh#  exec env -i PATH="$PATH" HOME="$HOME" BARKPARK_APP_DIR="$BARKPARK_APP_DIR" BARKPARK_DEPLOY_LOCK="$BARKPARK_DEPLOY_LOCK" BARKPARK_CADDYFILE="$BARKPARK_CADDYFILE" BARKPARK_CADDYFILE_LOCK="$BARKPARK_CADDYFILE_LOCK" BARKPARK_HEALTH_HOST="$BARKPARK_HEALTH_HOST" FAKE_SHA="$FAKE_SHA" HEALTH_CODE="$HEALTH_CODE" PUBLIC_HEALTH_CODE="$PUBLIC_HEALTH_CODE" REMOTE_SHA="$REMOTE_SHA" GITSTATE="$GITSTATE" GITLOG="$GITLOG" MIXLOG="$MIXLOG" SYSCTLLOG="$SYSCTLLOG" CURLLOG="$CURLLOG" UNIT_ACTIVE="$UNIT_ACTIVE" bash deploy/instance-deploy.sh#' \
  "$SELF_UPDATE" > "$TMP/self-update.mutant.sh"
if cmp -s "$SELF_UPDATE" "$TMP/self-update.mutant.sh"; then
  fail "self-update mutation: the exec anchor did not match — the mutant is the original, so this arm proves nothing"
else
  stage_self_update "$TMP/self-update.mutant.sh"
  BARKPARK_CLOUD_EGRESS_IPS=203.0.113.7 RUN_ENTRY="$RUN_ENTRY" run_deploy 200 sumutsha >/dev/null
  check "self-update mutation (env scrubbed before exec): the list is LOST and the arm would red" "! grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7\$' '$APP/.env' && grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS' '$TMP/out.log'"
fi
rm -rf "$TMP"
unset RUN_ENTRY SU

echo "== Case 16b: the egress validator gives ONE verdict whichever awk the host ships =="
# task-0d0f4563784fa12f. The validator used to be an awk regex, and its verdict
# was the HOST AWK's: its IPv4 arm needed the ERE interval {3}, and mawk 1.3.4
# 20200120 (Ubuntu 22.04 / Debian 12), mawk 1.3.4 20240123 (Ubuntu 24.04) and
# original-awk 20180827 all REFUSED 203.0.113.7 while accepting IPv6 (no interval
# in that arm) — the list was never written. gawk, BSD awk and mawk 20250131+
# accepted it, which is why a single-interpreter green (macOS, GitHub's gawk
# runner) never saw it. Two arms:
#   ARM 1 (behavioural, no awk at all): the validator functions are lifted out of
#   the REAL script and run with a POISON awk first on PATH — every verdict must
#   be right AND the poison must never be called.
#   ARM 2 (the whole artifact under every awk this host can reach): each awk is
#   planted as `awk` in the fake bin and the three outcomes are driven end to end
#   — valid -> written, invalid -> refused BY NAME, blank -> refused as EMPTY. The
#   per-awk verdicts print beside each awk's version string. Fixed check count
#   (aggregated over awks) so the README count guard stays host-independent.
EGV="$(mktemp -d)"
sed -n '/^egress_ip[a-z0-9_]*() {/,/^}/p' "$SCRIPT" > "$EGV/fns.sh"
check "egress arm1: all four validator functions lifted from the real script" \
  "grep -q '^egress_ip_ok() {' '$EGV/fns.sh' && grep -q '^egress_ip4_ok() {' '$EGV/fns.sh' && grep -q '^egress_ip6_ok() {' '$EGV/fns.sh' && grep -q '^egress_ips_check() {' '$EGV/fns.sh'"
mkdir -p "$EGV/poison"
printf '#!/bin/sh\necho called >> "%s/poison.hit"\nexit 97\n' "$EGV" > "$EGV/poison/awk"
chmod +x "$EGV/poison/awk"
# want|input ; <TAB> becomes a literal tab. REFUSE(x) = refused NAMING x.
cat > "$EGV/specimens" <<'SPEC'
ACCEPT|203.0.113.7
ACCEPT|198.51.100.9
ACCEPT|203.0.113.7, 2a01:4f9::1
ACCEPT|2a01:4f9::1
ACCEPT|::1
REFUSE(010.0.0.1)|010.0.0.1
ACCEPT|<TAB>203.0.113.7 ,<TAB>198.51.100.9,
REFUSE(not-an-ip)|not-an-ip
REFUSE(10.0.0.0/8)|10.0.0.0/8
REFUSE(barkpark.cloud)|barkpark.cloud
REFUSE(notanip)|203.0.113.7,notanip
REFUSE(256.1.1.1)|256.1.1.1
REFUSE(1.2.3)|1.2.3
REFUSE(1..2.3)|1..2.3
REFUSE(fe80:::1)|fe80:::1
REFUSE(99999999999999999999.1.1.1)|99999999999999999999.1.1.1
EMPTY|
EMPTY| , ,<TAB>
SPEC
egv_bad="$(PATH="$EGV/poison:$PATH" bash -c '
  . "$1"; tab=$(printf "\t"); bad=""
  while IFS="|" read -r want s; do
    s="${s//<TAB>/$tab}"
    out="$(egress_ips_check "$s")"; rc=$?
    case $rc in 0) v=ACCEPT ;; 1) v="REFUSE($out)" ;; 2) v=EMPTY ;; *) v="rc=$rc" ;; esac
    [ "$v" = "$want" ] || bad="$bad [$s: want $want got $v]"
  done < "$2"
  printf "%s" "$bad"' _ "$EGV/fns.sh" "$EGV/specimens")"
check "egress arm1: every specimen verdict right with NO working awk ($(grep -c . "$EGV/specimens") specimens)${egv_bad:+ -$egv_bad}" "[ -z \"\$egv_bad\" ]"
check "egress arm1: the POISON awk was never called (the verdict is bash's, not awk's)" "[ ! -e '$EGV/poison.hit' ]"

# ARM 2. Every awk reachable here, de-duplicated by resolved path.
egv_awks=""
for egv_c in awk mawk gawk nawk original-awk /usr/bin/awk /opt/homebrew/bin/mawk /opt/homebrew/bin/gawk; do
  egv_p="$(command -v "$egv_c" 2>/dev/null)" || continue
  egv_r="$(cd "$(dirname "$egv_p")" && pwd -P)/$(basename "$egv_p")"
  case " $egv_awks " in *" $egv_r "*) continue ;; esac
  egv_awks="$egv_awks $egv_r"
done
egv_bb="$(command -v busybox 2>/dev/null || true)"
egv_n=0; egv_valid_bad=""; egv_invalid_bad=""; egv_empty_bad=""
for egv_a in $egv_awks ${egv_bb:+busybox}; do
  if [ "$egv_a" = busybox ]; then
    egv_ver="$("$egv_bb" 2>&1 </dev/null | sed -n 1p)"
    egv_shim="exec '$egv_bb' awk \"\$@\""
  else
    egv_ver="$("$egv_a" -W version </dev/null 2>/dev/null | sed -n 1p)"
    [ -n "$egv_ver" ] || egv_ver="$("$egv_a" --version </dev/null 2>/dev/null | sed -n 1p)"
    egv_shim="exec '$egv_a' \"\$@\""
  fi
  egv_n=$((egv_n + 1))
  # valid -> accepted and written
  setup_case; printf '#!/bin/sh\n%s\n' "$egv_shim" > "$FAKE/awk"; chmod +x "$FAKE/awk"
  BARKPARK_CLOUD_EGRESS_IPS='203.0.113.7, 2a01:4f9::1' run_deploy 200 egvok >/dev/null
  if grep -q '^BARKPARK_TRUSTED_PROXIES=203.0.113.7, 2a01:4f9::1$' "$APP/.env"; then egv_v1=ACCEPT+WRITTEN; else egv_v1=NOT-WRITTEN; egv_valid_bad="$egv_valid_bad [$egv_ver]"; fi
  rm -rf "$TMP"
  # invalid -> refused BY NAME, nothing written
  setup_case; printf '#!/bin/sh\n%s\n' "$egv_shim" > "$FAKE/awk"; chmod +x "$FAKE/awk"
  BARKPARK_CLOUD_EGRESS_IPS='203.0.113.7,10.0.0.0/8' run_deploy 200 egvbad >/dev/null
  if ! grep -q '^BARKPARK_TRUSTED_PROXIES=' "$APP/.env" && grep -q "REFUSED by the validator: entry '10.0.0.0/8'" "$TMP/out.log"; then egv_v2="REFUSED(10.0.0.0/8)"; else egv_v2=WRONG; egv_invalid_bad="$egv_invalid_bad [$egv_ver]"; fi
  rm -rf "$TMP"
  # blank -> refused as EMPTY, not as invalid
  setup_case; printf '#!/bin/sh\n%s\n' "$egv_shim" > "$FAKE/awk"; chmod +x "$FAKE/awk"
  BARKPARK_CLOUD_EGRESS_IPS=' , ' run_deploy 200 egvempty >/dev/null
  if ! grep -q '^BARKPARK_TRUSTED_PROXIES=' "$APP/.env" && grep -q 'WARN: no BARKPARK_CLOUD_EGRESS_IPS supplied' "$TMP/out.log" && ! grep -q 'REFUSED by the validator' "$TMP/out.log"; then egv_v3=EMPTY; else egv_v3=WRONG; egv_empty_bad="$egv_empty_bad [$egv_ver]"; fi
  rm -rf "$TMP"
  echo "  awk: $egv_a [$egv_ver] -> valid=$egv_v1 invalid=$egv_v2 blank=$egv_v3"
done
check "egress arm2: at least one awk was reachable to drive the artifact under ($egv_n found)" "[ '$egv_n' -ge 1 ]"
check "egress arm2: valid list ACCEPTED and WRITTEN under every awk${egv_valid_bad:+ - failed under:$egv_valid_bad}" "[ -z \"\$egv_valid_bad\" ]"
check "egress arm2: invalid entry REFUSED BY NAME under every awk${egv_invalid_bad:+ - failed under:$egv_invalid_bad}" "[ -z \"\$egv_invalid_bad\" ]"
check "egress arm2: blank list refused as EMPTY (not as invalid) under every awk${egv_empty_bad:+ - failed under:$egv_empty_bad}" "[ -z \"\$egv_empty_bad\" ]"
rm -rf "$EGV"

echo "== Case 16c: the egress validator answers with the RUNTIME's grammar (:inet.parse_address) =="
# task-74d16d239fff7df7. runtime.exs raises at boot on any BARKPARK_TRUSTED_PROXIES
# entry :inet.parse_address/1 refuses, so a validator verdict of ACCEPT on such an
# entry writes a down instance. The IPv6 arm used to check SHAPE only and accepted
# 1:2, 1::2::3 and a nine-group address; the IPv4 arm stripped leading zeros and
# accepted 1.2.3.08 (octal to the runtime, refused).
# Each row: RUNTIME verdict | VALIDATOR verdict wanted | specimen.
#   RUNTIME is :inet.parse_address(String.to_charlist(s)) — recorded from real runs
#   (Elixir 1.19.5 / OTP 28); when elixir is on PATH this case re-derives it live.
#   AGREE rows must match exactly. STRICT rows are forms the runtime accepts but
#   re-reads as a DIFFERENT address (BSD inet_aton shorthand/octal/hex, IPv6 zone
#   ids): the validator refuses them on purpose, the safe direction.
# MUTATION PROOF: put the old shape-only IPv6 arm back (hex digits + colons, no
# ':::' -> accept) and the AGREE check reds naming 1:2, 1::2::3,
# 1:2:3:4:5:6:7:8:9 and the other malformed rows; the boot-failure check reds too.
AGR="$(mktemp -d)"
sed -n '/^egress_ip[a-z0-9_]*() {/,/^}/p' "$SCRIPT" > "$AGR/fns.sh"
cat > "$AGR/table" <<'SPEC'
A|A|203.0.113.7
A|A|2a01:4f9::1
A|A|::1
R|R|1:2
R|R|1::2::3
R|R|1:2:3:4:5:6:7:8:9
A|A|1:2:3:4:5:6:7:8
A|A|::ffff:203.0.113.7
R|R|10.0.0.0/8
R|R|256.1.1.1
R|R|not-an-ip
R|R|
A|A|::
A|A|0.0.0.0
A|A|1:2:3:4:5:6:7::
A|A|::1:2:3:4:5:6:7
A|A|1:2:3:4:5:6:1.2.3.4
A|A|FE80::ABCD
R|R|1::2:3:4:5:6:7:8
R|R|1:2:3:4:5:6:7::8
R|R|1:2:3:4:5:6:7:1.2.3.4
R|R|12345::1
R|R|1:::2
R|R|:1::2
R|R|1::2:
R|R|g::1
R|R|::ffff:1.2.3.04
R|R|::ffff:256.1.1.1
R|R|1.2.3.08
R|R|1.2.3.4.5
R|R|1.2.3.
STRICT|R|010.0.0.1
STRICT|R|203.0.113.07
STRICT|R|127.1
STRICT|R|1
STRICT|R|0x7f.1
STRICT|R|fe80::1%eth0
SPEC
agr_out="$(bash -c '
  . "$1"
  while IFS="|" read -r rt want s; do
    if egress_ip_ok "$s"; then v=A; else v=R; fi
    printf "%s|%s|%s|%s\n" "$rt" "$want" "$v" "$s"
  done < "$2"' _ "$AGR/fns.sh" "$AGR/table")"
echo "  runtime | validator | specimen"
while IFS="|" read -r rt _ v s; do
  printf '  %-7s | %-9s | %s\n' "$rt" "$v" "'$s'"
done <<<"$agr_out"
agr_n="$(grep -c '^[AR]|' "$AGR/table")"; agr_s="$(grep -c '^STRICT|' "$AGR/table")"
agr_bad=""; agr_strict_bad=""; agr_boot_bad=""
while IFS="|" read -r rt _ v s; do
  case "$rt" in
    A|R) [ "$v" = "$rt" ] || agr_bad="$agr_bad [$s: runtime $rt validator $v]" ;;
    STRICT) [ "$v" = R ] || agr_strict_bad="$agr_strict_bad [$s]" ;;
  esac
  [ "$rt" = R ] && [ "$v" = A ] && agr_boot_bad="$agr_boot_bad [$s]"
done <<<"$agr_out"
check "runtime-agreement: validator == :inet.parse_address on every AGREE specimen ($agr_n)${agr_bad:+ -$agr_bad}" "[ -z \"\$agr_bad\" ]"
check "runtime-agreement: no specimen the runtime REFUSES is accepted (a write that fails boot)${agr_boot_bad:+ - accepted:$agr_boot_bad}" "[ -z \"\$agr_boot_bad\" ]"
check "runtime-agreement: the $agr_s STRICT forms (runtime re-reads them as another address) are refused${agr_strict_bad:+ - accepted:$agr_strict_bad}" "[ -z \"\$agr_strict_bad\" ]"
# The table names ONE parser. If runtime.exs stops calling it, the recorded column
# no longer describes the consumer and this case must be re-derived.
check "runtime-agreement: runtime.exs still parses each entry with :inet.parse_address (the table's parser)" \
  "grep -q ':inet.parse_address(String.to_charlist(proxy))' '$HERE/../api/config/runtime.exs'"
# Live re-derivation of the RUNTIME column where elixir exists (developer hosts);
# the CI runner has no elixir, and the label says which column was checked.
agr_live_bad=""; agr_live="RECORDED column only (no elixir on PATH)"
if command -v elixir >/dev/null 2>&1; then
  agr_live_out="$(cut -d'|' -f3- "$AGR/table" | elixir -e '
    IO.stream(:stdio, :line) |> Enum.each(fn l ->
      s = String.trim_trailing(l, "\n")
      v = case :inet.parse_address(String.to_charlist(s)) do {:ok, _} -> "A"; _ -> "R" end
      IO.puts(v) end)' 2>&1)"
  agr_rec="$(cut -d'|' -f1 "$AGR/table" | sed 's/^STRICT$/A/')"
  agr_live="re-derived LIVE under OTP $(elixir -e 'IO.write(:erlang.system_info(:otp_release))' 2>/dev/null)"
  [ "$agr_live_out" = "$agr_rec" ] || agr_live_bad=" - live column differs from the recorded one: $(paste -d' ' <(printf '%s\n' "$agr_rec") <(printf '%s\n' "$agr_live_out") <(cut -d'|' -f3- "$AGR/table") | grep -v '^\(.\) \1 ' | tr '\n' ';')"
fi
check "runtime-agreement: the RUNTIME column is true ($agr_live)$agr_live_bad" "[ -z \"\$agr_live_bad\" ]"
rm -rf "$AGR"

echo "== Case 17: ADVANCE vs STALL — a deploy that reports SUCCESS without moving HEAD is now VISIBLE =="
# THE FAILURE CLASS (D292): "deploy said SUCCESS while the box stayed one commit
# behind". Until the fake git became stateful this harness could not even STATE
# the question: `rev-parse` answered one per-run CONSTANT, so an advancing run and
# a stalled run produced byte-identical evidence (exit 0, HEALTHY, state file) and
# an assert of the form `[ current != target ]` was false in BOTH.
# The discriminator is a CROSS-CHECK, never a self-report: box_head() reads the
# fake VCS state directly (what the box actually holds) and is compared against
# what the SCRIPT claims (its STATE file, its slot stamp, its HEALTHY line).
# MUTATION PROOF: put the old one-line constant handler back
# (`[ "$sub" = "rev-parse" ] && { echo "${FAKE_SHA:-deadbeef}"; exit 0; }`) and
# exactly three checks flip RED — "advance: the deploy's STATE claim matches the
# box's actual HEAD", "advance: the slot stamp records the sha that was built"
# and "stall: HEALTHY log line carries a SHORT sha" — i.e. the script's claim and
# the box's truth come apart, which is exactly the class this case exists for.
# Everything else, including the whole STALL block, stays green: the stall half
# was ALWAYS green, which is precisely why the old harness proved nothing.
box_head() { cat "$GITSTATE/head.sha" 2>/dev/null; }
setup_case
run_deploy 200 basesha >/dev/null                      # box lands at basesha, green live
check "pre-state: box HEAD is basesha"          "[ \"\$(box_head)\" = 'basesha' ]"
# --- ADVANCE: the remote offers a NEW sha; the box must end up on it.
pre="$(box_head)"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(REMOTE_SHA=advancesha run_deploy 200 basesha)"
check "advance: exit 0"                                  "[ '$rc' = '0' ]"
check "advance: HEAD moved off the pre-deploy sha"       "[ \"\$(box_head)\" != '$pre' ]"
check "advance: HEAD == the sha the remote offered"      "[ \"\$(box_head)\" = 'advancesha' ]"
check "advance: the deploy's STATE claim matches the box's actual HEAD" "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = \"\$(box_head)\" ]"
check "advance: the slot stamp records the sha that was built" "[ \"\$(cat '$APP/.slots/blue.sha' 2>/dev/null)\" = 'advancesha' ]"
# --- STALL: the remote offers what the box already has. The run still succeeds
# (nothing is broken — the deploy is just a re-deploy), but "success" must NOT be
# readable as "advanced". STATE is removed first so the coalesce no-op does not
# short-circuit the run: this is the full deploy path, landing on the same sha.
pre2="$(box_head)"
rm -f "$APP/.instance-deploy-last"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(REMOTE_SHA=advancesha run_deploy 200 advancesha)"
check "stall: the run still reports SUCCESS (exit 0)"    "[ '$rc' = '0' ]"
check "stall: the run still logs HEALTHY"                "grep -q 'HEALTHY — slot' '$TMP/out.log'"
check "stall: the run still writes the state file"       "[ \"\$(cat '$APP/.instance-deploy-last' 2>/dev/null)\" = 'advancesha' ]"
check "stall: but HEAD did NOT advance — and the harness can SEE it" "[ \"\$(box_head)\" = '$pre2' ]"
check "stall: HEALTHY log line carries a SHORT sha (7 chars)" "grep -qE 'HEALTHY — slot (blue|green) live at [0-9a-z]{7}\$' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case 18: a failed build never stamps the slot (the poisoned rollback target) =="
# .slots/<slot>.sha used to be written BEFORE deps.get/deps.compile/compile/
# ecto.migrate, and no exit-12/13 path reverted it — so a deploy that never built
# left the idle slot claiming a sha it does not hold, and --rollback (which reads
# exactly that file) would reset the checkout to it and reboot a stale build root.
# FAIL-BEFORE: with the pre-fix ordering these four checks are RED (blue.sha =
# brokensha; preflight exits 0 offering a build that does not exist).
setup_case
run_deploy 200 goodsha >/dev/null                       # green live + stamped at goodsha
rm -f "$APP/.instance-deploy-last"                      # defeat the coalesce
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(MIX_FAIL=compile REMOTE_SHA=brokensha run_deploy 200 goodsha)"
check "compile failure: exit 12"                        "[ '$rc' = '12' ]"
check "compile failure: target slot NOT stamped"        "[ ! -e '$APP/.slots/blue.sha' ]"
check "compile failure: live slot stamp untouched"      "[ \"\$(cat '$APP/.slots/green.sha' 2>/dev/null)\" = 'goodsha' ]"
check "compile failure: STATE not advanced"             "[ ! -f '$APP/.instance-deploy-last' ]"
rc="$(run_preflight goodsha)"
# blue has never held a build on this box, so the refusal is the SHA arm — it
# must stay 21, and it must name the missing stamp, not a missing build root.
check "compile failure: rollback refuses a never-built slot (21 no_previous_slot)" "[ '$rc' = '21' ]"
check "compile failure: the refusal is the missing-STAMP arm" "grep -q 'no recorded sha' '$TMP/preflight.log'"
# ecto.migrate failure (exit 13) is the same law one step later.
rm -f "$APP/.instance-deploy-last"
rc="$(MIX_FAIL=ecto.migrate REMOTE_SHA=brokensha2 run_deploy 200 goodsha)"
check "migrate failure: exit 13"                        "[ '$rc' = '13' ]"
check "migrate failure: target slot still NOT stamped"  "[ ! -e '$APP/.slots/blue.sha' ]"
rm -rf "$TMP"

# A slot that ALREADY holds a good stamp keeps it when the next deploy into it
# fails: the previous build is still what that build root contains, so it stays
# the honest rollback target.
setup_case
run_deploy 200 v1sha >/dev/null                          # green stamped v1sha
run_deploy 200 v2sha >/dev/null                          # blue  stamped v2sha, blue live
rm -f "$APP/.instance-deploy-last"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(MIX_FAIL=compile REMOTE_SHA=v3sha run_deploy 200 v2sha)"   # targets green, fails
check "failed redeploy: exit 12"                         "[ '$rc' = '12' ]"
check "failed redeploy: green keeps its PREVIOUS stamp (v1sha)" "[ \"\$(cat '$APP/.slots/green.sha' 2>/dev/null)\" = 'v1sha' ]"
check "failed redeploy: live blue stamp untouched (v2sha)" "[ \"\$(cat '$APP/.slots/blue.sha' 2>/dev/null)\" = 'v2sha' ]"
# ...and the ROLLBACK IS STILL THERE (pds-bl-failed-build-wipes-rollback-root).
# The clean build used to `rm -rf _build_green` before compiling, so a failed
# build left the idle slot with an honest stamp and no build root, and
# --rollback-preflight refused 21 no_previous_slot: fail-closed and truthful,
# but the owner lost the rollback at the exact moment the deploy broke. The
# build now runs in _build_green.new and only swaps once it is complete, so the
# v1sha root the stamp names is still on disk and the preflight can offer it.
# FAIL-BEFORE: with the bare `rm -rf` restored these three checks are RED
# (preflight exits 21 and logs "no complete build root").
rc="$(run_preflight v2sha)"
check "failed redeploy: preflight OFFERS the rollback (exit 0)" "[ '$rc' = '0' ]"
check "failed redeploy: it names the previous slot sha (v1sha)" "grep -q 'TARGET_SHA=v1sha' '$TMP/preflight.log'"
check "failed redeploy: green's previous build root survived the failed build" "[ -f '$APP/api/_build_green/prod/MARKER' ]"
check "failed redeploy: no aside root left behind" "[ ! -e '$APP/api/_build_green.new' ] && [ ! -e '$APP/api/_build_green.prev' ]"
# A migrate failure (exit 13) is the same law one step later: the build
# completed into .new but nothing was swapped, so the old root stands.
rm -f "$APP/.instance-deploy-last"
rc="$(MIX_FAIL=ecto.migrate REMOTE_SHA=v4sha run_deploy 200 v2sha)"
check "migrate failure: exit 13"                         "[ '$rc' = '13' ]"
check "migrate failure: green's previous build root survived" "[ -f '$APP/api/_build_green/prod/MARKER' ]"
check "migrate failure: the aside root was cleaned up"   "[ ! -e '$APP/api/_build_green.new' ]"
rc="$(run_preflight v2sha)"
check "migrate failure: rollback still OFFERED (exit 0)"  "[ '$rc' = '0' ]"
rm -rf "$TMP"

# A SUCCESSFUL deploy leaves no aside roots behind — the swap is a swap, not a
# copy, so neither .new nor .prev may outlive it (they would pin a build root of
# disk per slot forever, and .prev would look like a rollback target it is not).
setup_case
run_deploy 200 s1sha >/dev/null
check "success: no .new/.prev left in the tree" \
  "[ ! -e '$APP/api/_build_green.new' ] && [ ! -e '$APP/api/_build_green.prev' ] && [ -f '$APP/api/_build_green/prod/MARKER' ]"
rm -rf "$TMP"

echo "== Case 19: the four per-box site-deploy prerequisites are CHECKED, not prose (D593) =="
# CONSENT stays the box owner's and nothing may give it for them: Case 14 proves
# this script PRESERVES BARKPARK_SITE_DEPLOY_APPLY and never SETS it (D38), which
# is precisely why a SPAWNED box arrives with site deploys off and 503s on its
# first one. That is the design. What was only PROSE — the four things that must
# be true before a box can HONOUR a consent it has given — is what this case
# turns into a typed, read-only preflight. Each arm removes exactly one
# prerequisite and demands ITS code, so a check that silently stops discriminating
# reds here instead of greening a box that cannot build.
setup_case
PREBIN="$TMP/prebin"; mkdir -p "$PREBIN"
# A CURATED bin dir, not the runner's PATH: flock/python3/caddy must be present
# or absent because THIS fixture says so. A real /usr/bin/python3 (every macOS,
# every ubuntu-latest) would green the "no health server" arm on any host and the
# check would be measuring the runner, not the box. Everything the script itself
# needs before the preflight exits is symlinked in BY ABSOLUTE PATH — `command -v`
# inside this bash is the only honest resolver (in a login shell with a `grep`
# alias it answers the bare word and plants a DEAD symlink, which fakes a MISSING
# for every prerequisite at once).
for b in date grep sed awk bash tail; do
  src="$(command -v "$b" 2>/dev/null || true)"
  case "$src" in /*) ln -sf "$src" "$PREBIN/$b" ;; esac
done
check "prereq fixture: the curated bin dir resolves grep/sed/awk (a dead symlink would fake every MISSING)" \
  "[ -x '$PREBIN/grep' ] && [ -x '$PREBIN/sed' ] && [ -x '$PREBIN/awk' ]"
check "prereq fixture: caddy is deliberately NOT in it (the health-server arm must be able to lose)" \
  "[ ! -e '$PREBIN/caddy' ]"
BEAMBIN="$TMP/beambin"; mkdir -p "$BEAMBIN"
printf '#!/bin/sh\nexit 0\n' > "$BEAMBIN/npm";    chmod +x "$BEAMBIN/npm"
printf '#!/bin/sh\nexit 0\n' > "$PREBIN/flock";   chmod +x "$PREBIN/flock"
printf '#!/bin/sh\nexit 0\n' > "$PREBIN/python3"; chmod +x "$PREBIN/python3"
MEMINFO="$TMP/meminfo"
printf 'MemTotal:        4194304 kB\nMemAvailable:    3145728 kB\n' > "$MEMINFO"
# The REAL committed start.sh: beam_path REPLAYS its own `export PATH=` line
# instead of re-typing it, so planting the real file proves the replay as well.
cp "$HERE/../api/start.sh" "$APP/api/start.sh"
mkdir -p "$APP/.slots"

run_site_preflight() {
  env PATH="$PREBIN" \
    BARKPARK_APP_DIR="$APP" BARKPARK_DEPLOY_LOCK="$TMP/lock" \
    BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
    BARKPARK_MEMINFO="$MEMINFO" BARKPARK_BEAM_BASE_PATH="$BEAMBIN" \
    HOME="$TMP/home" \
    bash "$SCRIPT" --site-deploy-preflight > "$TMP/prereq.log" 2>&1
  echo $?
}

# --- ALL FOUR MET, consent not yet given: the two axes are INDEPENDENT. A box
# can be ready and still have declined; the preflight reports both and exits on
# the prerequisites only.
rm -f "$TMP/lock"
rc="$(run_site_preflight)"
check "all met: exit 0"                          "[ '$rc' = '0' ]"
check "all met: consent reported ABSENT (nothing provisioned it — D38)" "grep -q '^SITE_DEPLOY_CONSENT=absent' '$TMP/prereq.log'"
check "all met: all four lines say ok"           "[ \"\$(grep -c '^SITE_DEPLOY_PREREQ_[A-Z_]*=ok' '$TMP/prereq.log')\" = '4' ]"
check "all met: verdict line"                    "grep -q '^SITE_DEPLOY_PREREQ=ok\$' '$TMP/prereq.log'"
check "all met: the memory line REPORTS the number it judged (not a bare ok)" "grep -q '^SITE_DEPLOY_PREREQ_MEMORY=ok 3145728kB available' '$TMP/prereq.log'"
# LOCK-FREE, and provably so: `exec 9>\$LOCK` would CREATE the file. An operator
# deciding whether to consent must never be answered "already_running".
check "all met: the deploy lock was never even opened (read-only, unqueued)" "[ ! -e '$TMP/lock' ]"

# --- npm off the BEAM's PATH -> 31. The slot unit sets no PATH=, so this is the
# asdf-without-reshim shape, and the reported path proves the derivation came
# from start.sh's committed export rather than a re-typed guess.
mv "$BEAMBIN/npm" "$TMP/npm.parked"
rc="$(run_site_preflight)"
check "npm missing: typed exit 31"               "[ '$rc' = '31' ]"
check "npm missing: the npm line names it"       "grep -q '^SITE_DEPLOY_PREREQ_NPM=MISSING' '$TMP/prereq.log'"
check "npm missing: verdict flips to unmet"      "grep -q '^SITE_DEPLOY_PREREQ=unmet\$' '$TMP/prereq.log'"
check "npm missing: the OTHER three still report ok (one arm, one code)" "[ \"\$(grep -c '^SITE_DEPLOY_PREREQ_[A-Z_]*=ok' '$TMP/prereq.log')\" = '3' ]"
check "npm missing: the reported BEAM PATH is start.sh's OWN export, replayed" "grep -q 'SITE_DEPLOY_PREREQ_NPM=MISSING.*/root/.asdf/shims' '$TMP/prereq.log'"
check "npm missing: …and it ends at the unit's inherited base, not the caller's PATH" "grep -q \"SITE_DEPLOY_PREREQ_NPM=MISSING.*$BEAMBIN\" '$TMP/prereq.log'"
mv "$TMP/npm.parked" "$BEAMBIN/npm"

# --- no flock(1) -> 32. Without it the fleet build admission gate FAILS OPEN and
# says so only in a WARN inside a build log nobody reads.
mv "$PREBIN/flock" "$TMP/flock.parked"
rc="$(run_site_preflight)"
check "no flock: typed exit 32"                  "[ '$rc' = '32' ]"
check "no flock: names the gate that fails OPEN" "grep -q '^SITE_DEPLOY_PREREQ_FLOCK=MISSING.*FAILS OPEN' '$TMP/prereq.log'"
mv "$TMP/flock.parked" "$PREBIN/flock"

# --- neither python3 nor caddy -> 33. site-deploy.sh cannot start the throwaway
# HEALTH server, so the gate cannot run AT ALL and every site deploy dies there.
mv "$PREBIN/python3" "$TMP/py.parked"
rc="$(run_site_preflight)"
check "no health server: typed exit 33"          "[ '$rc' = '33' ]"
check "no health server: names the gate it disarms" "grep -q '^SITE_DEPLOY_PREREQ_HEALTH_SERVER=MISSING.*cannot gate AT ALL' '$TMP/prereq.log'"
# …and caddy ALONE is enough — the check is an OR, not a python3 requirement.
printf '#!/bin/sh\nexit 0\n' > "$PREBIN/caddy"; chmod +x "$PREBIN/caddy"
rc="$(run_site_preflight)"
check "caddy alone satisfies the health-server prerequisite (it is an OR)" "[ '$rc' = '0' ]"
rm -f "$PREBIN/caddy"
mv "$TMP/py.parked" "$PREBIN/python3"

# --- under 2G available -> 34. One build slot peaks at MemoryMax=1500M; a box
# with less headroom swap-thrashes, which is the DBConnection-500 shape.
printf 'MemTotal:        2097152 kB\nMemAvailable:    1048576 kB\n' > "$MEMINFO"
rc="$(run_site_preflight)"
check "low RAM: typed exit 34"                   "[ '$rc' = '34' ]"
check "low RAM: reports the measurement AND the floor" "grep -q '^SITE_DEPLOY_PREREQ_MEMORY=LOW 1048576kB available, want >= 2097152kB' '$TMP/prereq.log'"
# A prerequisite that cannot be MEASURED is not met. The one thing a preflight
# may never do is answer "fine" because its meter was unreadable.
rm -f "$MEMINFO"
rc="$(run_site_preflight)"
check "unreadable meter: still 34, never a silent pass" "[ '$rc' = '34' ]"
check "unreadable meter: says the box could not be measured" "grep -q '^SITE_DEPLOY_PREREQ_MEMORY=UNKNOWN' '$TMP/prereq.log'"
printf 'MemTotal:        4194304 kB\nMemAvailable:    3145728 kB\n' > "$MEMINFO"

# --- consent RECORDED: read from the same .slots/%i.env the BEAM's
# EnvironmentFile reads, so what the preflight reports is what the app will do.
printf 'BARKPARK_PORT_OVERRIDE=4001\nBARKPARK_SITE_DEPLOY_APPLY=1\n' > "$APP/.slots/green.env"
rc="$(run_site_preflight)"
check "consent seeded: reported GRANTED"         "grep -q '^SITE_DEPLOY_CONSENT=granted\$' '$TMP/prereq.log'"
check "consent seeded: prerequisites still judged on their own (exit 0)" "[ '$rc' = '0' ]"
# A near-miss must NOT read as consent: the flag is `=1`, and only `=1`.
printf 'BARKPARK_PORT_OVERRIDE=4001\nBARKPARK_SITE_DEPLOY_APPLY=0\n' > "$APP/.slots/green.env"
rc="$(run_site_preflight)"
check "=0 is NOT consent"                        "grep -q '^SITE_DEPLOY_CONSENT=absent' '$TMP/prereq.log'"
rm -rf "$TMP"

# --- The DEPLOY path carries the same check, advisory: a box that HAS consented
# is told, every deploy, whether it can still honour it — an image rebuilt
# without util-linux rots the prerequisite silently otherwise. A CONTENT deploy
# never dies for a SITE prerequisite.
setup_case
BEAMBIN="$TMP/beambin"; mkdir -p "$BEAMBIN"
printf '#!/bin/sh\nexit 0\n' > "$BEAMBIN/npm"; chmod +x "$BEAMBIN/npm"
MEMINFO="$TMP/meminfo"; printf 'MemAvailable:    3145728 kB\n' > "$MEMINFO"
cp "$HERE/../api/start.sh" "$APP/api/start.sh"
mkdir -p "$APP/.slots"
rc="$(BARKPARK_MEMINFO="$MEMINFO" BARKPARK_BEAM_BASE_PATH="$BEAMBIN" run_deploy 200 nocon1)"
check "no consent: deploy exit 0"                "[ '$rc' = '0' ]"
check "no consent: the deploy SAYS the door is fail-closed, and why" "grep -q 'consent ABSENT' '$TMP/out.log'"
check "no consent: it runs NO prerequisite checks (nothing to honour yet)" "! grep -q 'SITE_DEPLOY_PREREQ_' '$TMP/out.log'"
# Seed consent, redeploy: now the four checks run and all pass.
printf 'BARKPARK_SITE_DEPLOY_APPLY=1\n' > "$APP/.slots/green.env"
rm -f "$APP/.instance-deploy-last"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(BARKPARK_MEMINFO="$MEMINFO" BARKPARK_BEAM_BASE_PATH="$BEAMBIN" run_deploy 200 con1)"
check "consented: deploy exit 0"                 "[ '$rc' = '0' ]"
check "consented: the four prerequisite lines are IN the deploy log" "[ \"\$(grep -c 'site-deploy prereq: SITE_DEPLOY_PREREQ_' '$TMP/out.log')\" = '4' ]"
check "consented + healthy: no WARN"             "! grep -q 'CONSENTED to site deploys but a prerequisite is unmet' '$TMP/out.log'"
check "consented: the flag itself still survives the regen (D38 unbroken)" "grep -q '^BARKPARK_SITE_DEPLOY_APPLY=1\$' '$APP/.slots/green.env'"
# Break one prerequisite: the deploy STILL succeeds (advisory) and says so LOUDLY.
rm -f "$BEAMBIN/npm"
rm -f "$APP/.instance-deploy-last"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(BARKPARK_MEMINFO="$MEMINFO" BARKPARK_BEAM_BASE_PATH="$BEAMBIN" run_deploy 200 con2)"
check "consented + broken prereq: the CONTENT deploy still succeeds (advisory)" "[ '$rc' = '0' ]"
check "consented + broken prereq: WARNs with the typed exit"    "grep -q 'a prerequisite is unmet (typed exit 31)' '$TMP/out.log'"
check "consented + broken prereq: the npm line is in the log"   "grep -q 'site-deploy prereq: SITE_DEPLOY_PREREQ_NPM=MISSING' '$TMP/out.log'"
rm -rf "$TMP"

echo
echo "== Case: QUEUED behind the deploy lock — the wait is not SILENT (task-8811b4b25c529dbe) =="
# MEASURED on main 2026-09-05..06: ten of the last fourteen failed deploy.yml
# runs died ONLY in THIS job, with `client_loop: send disconnect: Broken pipe`
# and exit 255, every one of them after logging the "holds the lock" line. The
# deploy was never the problem — the ssh session carrying it sat idle for the
# length of the lock wait and the runner NAT dropped it. A heartbeat is what
# puts bytes on that session, and what lets a human reading the log tell a
# queue from a hang. Rollback modes are unaffected: they still REFUSE (23)
# rather than queue, which the FLOCK_FAIL case above pins.
setup_case
: > "$TMP/flock.tries"
rc="$(FLOCK_BLOCK_N=3 FLOCK_TRIES="$TMP/flock.tries" BARKPARK_LOCK_HEARTBEAT_SECS=1 run_deploy 200 queuedsha)"
check "queued: the deploy still completes once the lock frees" "[ '$rc' = '0' ]"
check "queued: the queueing line is still logged"   "grep -q 'another deploy holds the lock' '$TMP/out.log'"
check "queued: at least one HEARTBEAT while waiting (the ssh session carries bytes)" \
  "[ \"\$(grep -c 'still queued for the deploy lock' '$TMP/out.log')\" -ge 1 ]"
check "queued: one heartbeat PER interval, not one for the whole wait" \
  "[ \"\$(grep -c 'still queued for the deploy lock' '$TMP/out.log')\" = '3' ]"
check "queued: the heartbeat names seconds waited AND the unchanged 1800s budget" \
  "grep -qE 'still queued for the deploy lock — [0-9]+s waited of 1800s max' '$TMP/out.log'"
check "queued: the lock was actually taken, not bypassed (the deploy flipped Caddy)" \
  "[ \"\$(first_upstream)\" = 'localhost:4001' ]"
rm -rf "$TMP"

echo
echo "== Case: secret backfill repairs an EMPTY or app-invalid value, not only an absent line (task-facd9f8a6d4d45c9) =="
# The backfill used to be absence-only: `grep -q '^VAR='`. A line that is PRESENT
# but empty matches that grep, got no backfill, and after the boot refusals such a
# box fails EVERY deploy until a human edits .env. Four states, all here.

# (1) ABSENT line — the case the loop was always designed for.
setup_case
grep -v '^BARKPARK_KEK=' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
rc="$(run_deploy 200 kekabsentsha)"
check "absent KEK: exit 0"                       "[ '$rc' = '0' ]"
check "absent KEK: appended"                     "[ \"\$(grep -c '^BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "absent KEK: the minted value is app-valid (base64 of 32 bytes)" \
  "grep -qE '^BARKPARK_KEK=[A-Za-z0-9+/]{43}=\$' '$APP/.env'"
check "absent KEK: logged as an ADD, not a repair"  "grep -q 'added missing BARKPARK_KEK to .env' '$TMP/out.log'"
rm -rf "$TMP"

# (2) PRESENT but EMPTY — the whole point of this row. The mutation proof: revert
# the fix in instance-deploy.sh and THIS arm is the one that fails.
setup_case
sed 's/^BARKPARK_KEK=.*/BARKPARK_KEK=/' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
check "empty KEK: the fixture really is empty before the deploy" "grep -q '^BARKPARK_KEK=\$' '$APP/.env'"
rc="$(run_deploy 200 kekemptysha)"
check "empty KEK: exit 0"                        "[ '$rc' = '0' ]"
check "empty KEK: no longer empty"               "! grep -q '^BARKPARK_KEK=\$' '$APP/.env'"
check "empty KEK: REPLACED by an app-valid secret" \
  "grep -qE '^BARKPARK_KEK=[A-Za-z0-9+/]{43}=\$' '$APP/.env'"
check "empty KEK: exactly one line, no duplicate" "[ \"\$(grep -c '^BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "empty KEK: the log names the EMPTY case"   "grep -q 'repaired BARKPARK_KEK in .env — the line is PRESENT but EMPTY' '$TMP/out.log'"
# The same repair covers the other three variables the loop names — and nothing else.
sed 's/^PREVIEW_JWT_SECRET=.*/PREVIEW_JWT_SECRET=/' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"; rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 jwtemptysha)"
check "empty PREVIEW_JWT_SECRET: repaired too"   "! grep -q '^PREVIEW_JWT_SECRET=\$' '$APP/.env'"
check "empty PREVIEW_JWT_SECRET: named in the log" \
  "grep -q 'repaired PREVIEW_JWT_SECRET in .env — the line is PRESENT but EMPTY' '$TMP/out.log'"
check "repair does not widen: DATABASE_URL untouched" \
  "grep -q '^DATABASE_URL=postgres://bp:pw@localhost/bp\$' '$APP/.env'"
rm -rf "$TMP"

# (3) PRESENT with a value the APP refuses — wrong length / undecodable. This is
# the old fixture's own value (`x`), which runtime.exs raises on.
setup_case
sed 's/^BARKPARK_KEK=.*/BARKPARK_KEK=x/' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
rc="$(run_deploy 200 kekbadsha)"
check "invalid KEK: exit 0"                      "[ '$rc' = '0' ]"
check "invalid KEK: the refused value is gone"   "! grep -q '^BARKPARK_KEK=x\$' '$APP/.env'"
check "invalid KEK: REPLACED by an app-valid secret" \
  "grep -qE '^BARKPARK_KEK=[A-Za-z0-9+/]{43}=\$' '$APP/.env'"
check "invalid KEK: the log names the REFUSED-VALUE case" \
  "grep -q 'repaired BARKPARK_KEK in .env — the value is not base64 of 32 bytes' '$TMP/out.log'"
# A wrong-LENGTH but decodable value (base64 of 16 bytes) is refused the same way:
# it decodes fine and is still not 32 bytes, so a decode-only check would pass it.
sed 's|^BARKPARK_KEK=.*|BARKPARK_KEK=AAAAAAAAAAAAAAAAAAAAAA==|' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"; rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 kek16sha)"
check "16-byte KEK: decodable but WRONG LENGTH — still repaired" \
  "! grep -q '^BARKPARK_KEK=AAAAAAAAAAAAAAAAAAAAAA==\$' '$APP/.env'"
check "16-byte KEK: the replacement is 32 bytes' worth" \
  "grep -qE '^BARKPARK_KEK=[A-Za-z0-9+/]{43}=\$' '$APP/.env'"
rm -rf "$TMP"

# (4) A VALID value is LEFT ALONE — byte-identical, not rewritten, not logged.
setup_case
rc="$(run_deploy 200 kekgoodsha)"
check "valid KEK: exit 0"                        "[ '$rc' = '0' ]"
check "valid KEK: byte-identical after the deploy" \
  "grep -q '^BARKPARK_KEK=$VALID_KEK\$' '$APP/.env'"
check "valid KEK: exactly one line"              "[ \"\$(grep -c '^BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "valid KEK: NOT reported as repaired"      "! grep -q 'repaired BARKPARK_KEK' '$TMP/out.log'"
check "valid KEK: NOT reported as added"         "! grep -q 'added missing BARKPARK_KEK' '$TMP/out.log'"
rm -rf "$TMP"

echo
echo "== Case: the backfill reads .env the way the SHELL does, and never destroys a rejected KEK (task-0fdde2a930463e93) =="
# #17691 read the current value with an awk of the raw text after '='. The
# CONSUMERS are the shell (this script's own `set -a; . ./.env; set +a`, and
# api/start.sh's `source ../.env`), which accept quotes, an `export ` prefix and
# leading whitespace, and strip trailing blanks. Every one of those forms is a
# KEK a box BOOTS on and has sealed ciphertext under — and the awk read called
# them invalid, so the deploy MINTED A NEW ONE over the top. There is no
# BARKPARK_KEK_PREVIOUS handoff: that is irreversible loss of every encrypted
# field. These cases pin the shell reading.

# Rewrite .env so BARKPARK_KEK is carried by the EXACT raw line given.
set_kek_line() { # $1=raw line
  grep -v 'BARKPARK_KEK' "$APP/.env" > "$TMP/env.new"
  printf '%s\n' "$1" >> "$TMP/env.new"
  mv "$TMP/env.new" "$APP/.env"
}
# Byte-for-byte: every BARKPARK_KEK-bearing line, compared against a saved copy.
kek_lines_unchanged() { # $1=saved .env
  diff <(grep -a 'BARKPARK_KEK' "$1") <(grep -a 'BARKPARK_KEK' "$APP/.env") >/dev/null 2>&1
}

i=0
while IFS='|' read -r label line; do
  [ -n "$label" ] || continue
  i=$((i + 1))
  setup_case
  set_kek_line "$line"
  cp "$APP/.env" "$TMP/env.before"
  check "$label: the fixture really carries that exact raw line" \
    'grep -qxF -- "$line" "$APP/.env"'
  rc="$(run_deploy 200 "kekform${i}sha")"
  check "$label: exit 0"                          "[ '$rc' = '0' ]"
  check "$label: the .env line is BYTE-FOR-BYTE unchanged" "kek_lines_unchanged '$TMP/env.before'"
  check "$label: NOT reported as repaired"        "! grep -q 'repaired BARKPARK_KEK' '$TMP/out.log'"
  check "$label: NOT reported as added"           "! grep -q 'added missing BARKPARK_KEK' '$TMP/out.log'"
  check "$label: no SECOND assignment appended"   "[ \"\$(grep -c 'BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
  rm -rf "$TMP"
done <<FORMS
double-quoted KEK|BARKPARK_KEK="$VALID_KEK"
single-quoted KEK|BARKPARK_KEK='$VALID_KEK'
export-prefixed KEK|export BARKPARK_KEK=$VALID_KEK
indented KEK|  BARKPARK_KEK=$VALID_KEK
trailing-space KEK|BARKPARK_KEK=$VALID_KEK 
FORMS

# A trailing CR is the ONE form the row listed that the app does NOT boot on:
# the shell keeps the \r (it is not IFS whitespace) and Base.decode64 refuses
# it, so runtime.exs RAISES. Leaving it byte-for-byte untouched would leave a
# box that cannot boot; re-minting would destroy the key. So: keep the KEY,
# drop only the stray terminator, and say so in the log.
setup_case
crline="BARKPARK_KEK=$VALID_KEK"$'\r'
set_kek_line "$crline"
check "trailing-CR KEK: the fixture really carries the CR" 'grep -qxF -- "$crline" "$APP/.env"'
rc="$(run_deploy 200 kekcrsha)"
check "trailing-CR KEK: exit 0"                   "[ '$rc' = '0' ]"
check "trailing-CR KEK: the KEY ITSELF survives — no fresh mint" \
  "grep -q '^BARKPARK_KEK=$VALID_KEK\$' '$APP/.env'"
check "trailing-CR KEK: the CR is gone (runtime.exs can decode it now)" \
  '! grep -qxF -- "$crline" "$APP/.env"'
check "trailing-CR KEK: exactly one assignment"   "[ \"\$(grep -c '^BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "trailing-CR KEK: logged as a NORMALISE, not a replace" \
  "grep -q 'normalised BARKPARK_KEK in .env — the value carried trailing whitespace/CR' '$TMP/out.log'"
check "trailing-CR KEK: NOT reported as repaired" "! grep -q 'repaired BARKPARK_KEK' '$TMP/out.log'"
rm -rf "$TMP"

# A PRESENT, NON-EMPTY value that is still refused is REPLACED — but never
# DESTROYED: the bytes are parked under a name nothing reads, so ciphertext
# sealed under it stays recoverable.
setup_case
set_kek_line 'BARKPARK_KEK=x'
check "rejected KEK: the fixture really is the refused value" "grep -q '^BARKPARK_KEK=x\$' '$APP/.env'"
rc="$(run_deploy 200 kekparksha)"
check "rejected KEK: exit 0"                      "[ '$rc' = '0' ]"
check "rejected KEK: the old bytes are STILL in .env under a parked name" \
  "grep -qE \"^BARKPARK_KEK_REJECTED_[0-9]{8}T[0-9]{6}Z='x'\\\$\" '$APP/.env'"
check "rejected KEK: the log NAMES the preserved variable" \
  "grep -q 'PRESERVED the rejected BARKPARK_KEK in .env as BARKPARK_KEK_REJECTED_' '$TMP/out.log'"
check "rejected KEK: the ACTIVE key is a fresh app-valid mint" \
  "grep -qE '^BARKPARK_KEK=[A-Za-z0-9+/]{43}=\$' '$APP/.env'"
check "rejected KEK: exactly one ACTIVE assignment" "[ \"\$(grep -c '^BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "rejected KEK: the parked name is NOT one runtime.exs reads" \
  "! grep -q '^BARKPARK_KEK_PREVIOUS=' '$APP/.env'"
rm -rf "$TMP"

# The other hole in the ABSENT arm: `export VAR=<refused>` failed `grep '^VAR='`,
# so the loop APPENDED a second assignment instead of replacing — two keys in one
# file, last-wins deciding which one boots. The replace must drop the export line.
setup_case
set_kek_line 'export BARKPARK_KEK=x'
check "export-prefixed refused KEK: the fixture really is export-prefixed" \
  "grep -q '^export BARKPARK_KEK=x\$' '$APP/.env'"
rc="$(run_deploy 200 kekexportbadsha)"
check "export-prefixed refused KEK: exit 0"       "[ '$rc' = '0' ]"
check "export-prefixed refused KEK: the export line is GONE, not shadowed" \
  "! grep -q '^export BARKPARK_KEK=' '$APP/.env'"
check "export-prefixed refused KEK: exactly one assignment survives" \
  "[ \"\$(grep -cE '^(export )?BARKPARK_KEK=' '$APP/.env')\" = '1' ]"
check "export-prefixed refused KEK: the old bytes are parked, not destroyed" \
  "grep -qE \"^BARKPARK_KEK_REJECTED_[0-9]{8}T[0-9]{6}Z='x'\\\$\" '$APP/.env'"
rm -rf "$TMP"

echo
echo "== Case: CONNECTORS_CREDENTIAL_KEY_PREVIOUS propagates .env -> connectors.env (task-0459264e822b59d6) =="
# The bridge opens a sealed row under the CURRENT key OR any key in
# CONNECTORS_CREDENTIAL_KEY_PREVIOUS (connectors/src/config.ts splitKeys ->
# crypto/credential-cipher.ts), and the unit reads ONLY connectors.env
# (EnvironmentFile=). The writer emitted six keys and _PREVIOUS was not one of
# them, so setting it in /opt/barkpark/.env reached nothing: a flag day, not a
# rotation. Three states: unset (no line), set (carried), and cleared again
# (the line DISAPPEARS on the next deploy — the end of the rotation window).

# (1) UNSET — no line at all. An emitted-empty line would leave the file unable
# to say "no rotation is in flight"; splitKeys reads "" and absent alike.
setup_case
rc="$(run_deploy 200 prevunsetsha)"
check "no previous key: exit 0"                  "[ '$rc' = '0' ]"
check "no previous key: NO _PREVIOUS line emitted (absent, not empty)" \
  "! grep -q '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS' '$TMP/connectors.env'"
check "no previous key: the current key is still written" \
  "grep -qE '^CONNECTORS_CREDENTIAL_KEY=.+\$' '$TMP/connectors.env'"
check "no previous key: no rotation-window log line" \
  "! grep -q 'a rotation window is OPEN' '$TMP/out.log'"
rm -rf "$TMP"

# (2) SET in /opt/barkpark/.env — a ROTATION. The old key must reach the bridge
# on the NEXT DEPLOY, with no hand edit of /etc/barkpark/connectors.env.
setup_case
OLDKEY="MjSpkGTNeace3ZPhSld3fP3fqL5C0z55afNNlyDqWyU="
printf 'CONNECTORS_CREDENTIAL_KEY_PREVIOUS=%s\n' "$OLDKEY" >> "$APP/.env"
rc="$(run_deploy 200 prevsetsha)"
check "rotation: exit 0"                         "[ '$rc' = '0' ]"
check "rotation: the previous key lands in connectors.env VERBATIM" \
  "grep -q '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS=$OLDKEY\$' '$TMP/connectors.env'"
check "rotation: exactly one _PREVIOUS line" \
  "[ \"\$(grep -c '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS=' '$TMP/connectors.env')\" = '1' ]"
check "rotation: the CURRENT key is still there too (both keys, not a swap)" \
  "grep -qE '^CONNECTORS_CREDENTIAL_KEY=.+\$' '$TMP/connectors.env'"
check "rotation: current and previous are DIFFERENT values" \
  "[ \"\$(grep '^CONNECTORS_CREDENTIAL_KEY=' '$TMP/connectors.env')\" != \"CONNECTORS_CREDENTIAL_KEY=$OLDKEY\" ]"
check "rotation: the deploy says the window is open" \
  "grep -q 'a rotation window is OPEN' '$TMP/out.log'"
check "rotation: connectors.env still 0600" \
  "[ \"\$(stat -c '%a' '$TMP/connectors.env' 2>/dev/null || stat -f '%Lp' '$TMP/connectors.env')\" = '600' ]"
check "rotation: the unit was restarted by THIS deploy (no manual restart step)" \
  "grep -q 'restart barkpark-connectors' '$SYSCTLLOG'"
# (3) CLEARED — the operator deletes the line after `npm run rewrap`. The next
# deploy must DROP it from connectors.env; a lingering line keeps a retired key live.
grep -v '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS=' "$APP/.env" > "$TMP/env.new" && mv "$TMP/env.new" "$APP/.env"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"; rm -f "$APP/.instance-deploy-last"
rc="$(run_deploy 200 prevclearedsha)"
check "window closed: exit 0"                    "[ '$rc' = '0' ]"
check "window closed: the _PREVIOUS line is GONE from connectors.env" \
  "! grep -q '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS' '$TMP/connectors.env'"
check "window closed: the retired key appears NOWHERE in connectors.env" \
  "! grep -qF '$OLDKEY' '$TMP/connectors.env'"
rm -rf "$TMP"

# (4) WHITESPACE-ONLY is treated as unset — an all-blank value would otherwise
# emit a line that claims a rotation is in flight while carrying no key.
setup_case
printf 'CONNECTORS_CREDENTIAL_KEY_PREVIOUS=   \n' >> "$APP/.env"
rc="$(run_deploy 200 prevblanksha)"
check "blank previous key: treated as UNSET, no line emitted" \
  "! grep -q '^CONNECTORS_CREDENTIAL_KEY_PREVIOUS' '$TMP/connectors.env'"
rm -rf "$TMP"

echo "== Case: the slot deployer COMPILES ON-BOX and fetches no prebuilt artifact (task-f94dc334001ec8d0) =="
# THE RULING these arms hold (the full grounds are in instance-deploy.sh, above
# the clean-build block): a blue/green slot box does NOT consume the
# release-artifact.yml prebuilt api build. It compiles into the idle slot root.
# Two halves, both measured rather than grepped:
#   (A) a happy deploy issues curl calls (the CONTROL) and NONE of them is an
#       artifact fetch. Teach instance-deploy.sh to fetch one and the absence
#       asserts red; leave it alone and they stay quiet.
#   (B) the upstream refusal is real: scripts/fetch-prebuilt.sh — the ONLY
#       consumer of that artifact — exits 3 on a .slots checkout BEFORE it does
#       anything else, and the same script with the same args and no .slots dir
#       does NOT exit 3. That pair is what makes the 3 attributable to .slots.
setup_case
rc="$(run_deploy 200 noprebuiltsha)"
check "no-prebuilt: the happy deploy still exits 0"       "[ '$rc' = '0' ]"
# CONTROL for the two absence asserts below: a run that issued no curl at all
# would satisfy them vacuously. It must have probed.
check "no-prebuilt CONTROL: this run's curl calls WERE recorded" \
  "[ -s '$CURLLOG' ]"
check "no-prebuilt: no GitHub release artifact was fetched" \
  "! grep -q 'releases/download' '$CURLLOG'"
check "no-prebuilt: no api-build tarball or runtime stamp was fetched" \
  "! grep -Eq 'api-build[.]tar[.]zst|stamp[.]json' '$CURLLOG'"
# The positive half: the idle slot's build root was produced by an on-box mix
# compile, so the absence above is "compiles instead", not "did nothing".
check "no-prebuilt: the idle slot was compiled on-box (mix compile ran)" \
  "grep -q 'compile' '$MIXLOG'"
FP="$HERE/../scripts/fetch-prebuilt.sh"
# Not a skip: this case's whole subject is that the artifact consumer refuses
# slot boxes. With the consumer gone there is nothing to assert and the ruling
# needs re-deciding, so say so loudly rather than pass.
check "no-prebuilt: the artifact consumer scripts/fetch-prebuilt.sh exists (the guard has a subject)" \
  "[ -f '$FP' ]"
if [ -f "$FP" ]; then
  mkdir -p "$TMP/fp/scripts" "$TMP/fp/stub"
  cp "$FP" "$TMP/fp/scripts/fetch-prebuilt.sh"
  # Hermetic: present-but-failing curl (no network from a unit test), present
  # zstd (the script only tests for its presence). Both halves of the pair run
  # under this identical PATH, so the only difference between them is .slots.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/fp/stub/curl"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/fp/stub/zstd"
  chmod +x "$TMP/fp/stub"/*
  mkdir -p "$TMP/fp/.slots"
  env PATH="$TMP/fp/stub:/usr/bin:/bin" bash "$TMP/fp/scripts/fetch-prebuilt.sh" deadbeef \
    > "$TMP/fp/with.log" 2>&1
  fp_with=$?
  rmdir "$TMP/fp/.slots"
  env PATH="$TMP/fp/stub:/usr/bin:/bin" bash "$TMP/fp/scripts/fetch-prebuilt.sh" deadbeef \
    > "$TMP/fp/without.log" 2>&1
  fp_without=$?
  check "no-prebuilt: a .slots checkout is REFUSED by fetch-prebuilt.sh (exit 3)" \
    "[ '$fp_with' = '3' ]"
  check "no-prebuilt: the refusal names the slot deployer" \
    "grep -q 'instance-deploy.sh' '$TMP/fp/with.log'"
  check "no-prebuilt CONTROL: same script, same args, NO .slots -> not exit 3" \
    "[ '$fp_without' != '3' ]"
fi
rm -rf "$TMP"

echo "== Case: the maintenance 503 RENDERS as HTML, and a healthy upstream never sees it (task-65493b2183c3bf91) =="
# TWO DIFFERENT CLAIMS, asserted separately and labelled, because conflating
# them is how this defect survived:
#   STATUS-IS-HONEST — during a backend gap EVERY path, /assets/*.css included,
#     answers 503 + Retry-After. It always did; these arms exist so a future
#     change that "fixes" rendering by handing back a 200 reds here.
#   RENDERS-CORRECTLY — the body is delivered as text/html, not text/plain.
#     `respond` with a body and no Content-Type defaults to
#     `text/plain; charset=utf-8` (Caddy 2.11.4), so the browser painted the raw
#     `<!doctype html>…` source. THIS is what the change fixes.
# And the counter-arm: a maintenance handler that 503s HEALTHY traffic is a
# worse bug than the one being fixed, so a live backend is booted and proved to
# pass through untouched.
setup_case
rc="$(run_deploy 200 newsha)"
check "maint/shape: exit 0"                      "[ '$rc' = '0' ]"
check "maint/shape: Content-Type armed exactly once" \
  "[ \"\$(grep -c 'header Content-Type \"text/html; charset=utf-8\"' '$CADDY')\" = '1' ]"
check "maint/shape: it sits INSIDE the handle_errors block (after Retry-After)" \
  "[ \"\$(grep -n 'header Content-Type' '$CADDY' | head -1 | cut -d: -f1)\" -eq \"\$(( \$(grep -n 'header Retry-After \"15\"' '$CADDY' | head -1 | cut -d: -f1) + 1 ))\" ]"
check "maint/shape: the armed Caddyfile is still caddy-valid" \
  "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "maint/shape: still exactly ONE maintenance handler" \
  "[ \"\$(grep -c 'handle_errors 502 503 504 {' '$CADDY')\" = '1' ]"
check "maint/shape: the block carries no slot-port token (port-flip-safe)" \
  "! grep -qE 'localhost:(4000|4001)' <(sed -n '/handle_errors 502 503 504 {/,/^\t}$/p' '$CADDY')"

# ---- LIVE. A real Caddy on the deploy's OWN armed config. Only the site
# address is rewritten to a loopback port (no TLS, no public DNS); the armed
# block is byte-identical. UPSTREAM_PORT has nothing listening = the blue/green
# gap. If caddy cannot come up we FAIL rather than skip: a silent skip here is
# exactly the vacuous green this case exists to prevent.
# PORT PRECONDITION, learned the hard way: a stale listener left by an earlier
# run squatted UPORT, the stand-in silently failed to bind, and the front Caddy
# proxied that stranger's 500 — which is NOT an error Caddy raises, so
# handle_errors never fired and all seven live arms went red for a reason that
# had nothing to do with the handler. Pick a pair nothing answers on, and ASSERT
# we found one rather than trusting a hardcoded number.
MPORT=""; UPORT=""
_port_free() { ! curl -s -o /dev/null --max-time 1 "http://127.0.0.1:$1/" 2>/dev/null; }
for _b in $(seq 39270 4 39420); do
  if _port_free "$_b" && _port_free "$((_b + 1))"; then MPORT="$_b"; UPORT="$((_b + 1))"; break; fi
done
check "maint/LIVE PRECONDITION: found a free loopback port pair (nothing already listening)" \
  "[ -n '$MPORT' ] && [ -n '$UPORT' ]"
[ -n "$MPORT" ] || { MPORT=39270; UPORT=39271; }
mlive="$TMP/live.caddy"
sed -e "s|^guerrilla.barkpark.cloud {|http://127.0.0.1:$MPORT {|" \
    -e "s|reverse_proxy localhost:4001|reverse_proxy 127.0.0.1:$UPORT|" \
    -e "s|reverse_proxy localhost:4000|reverse_proxy 127.0.0.1:$UPORT|" "$CADDY" > "$mlive"
printf '{\n\tadmin off\n\tauto_https off\n}\n' | cat - "$mlive" > "$mlive.g" && mv "$mlive.g" "$mlive"
check "maint/LIVE: the rewritten config (armed block byte-identical) is caddy-valid" \
  "caddy validate --adapter caddyfile --config '$mlive' >/dev/null 2>&1"
check "maint/LIVE: the rewrite changed ONLY the address, not the handler" \
  "[ \"\$(grep -c 'header Content-Type \"text/html; charset=utf-8\"' '$mlive')\" = '1' ]"
caddy run --config "$mlive" --adapter caddyfile > "$TMP/caddy.live.log" 2>&1 &
mcpid=$!
mup=0
for _ in $(seq 1 100); do
  if curl -s -o /dev/null "http://127.0.0.1:$MPORT/" 2>/dev/null; then mup=1; break; fi
  sleep 0.1
done
check "maint/LIVE: the real Caddy came up on the armed config (no skip)" "[ '$mup' = '1' ]"
# hdrs <path> -> status + headers, one probe, never through a pipe into the check
mhdr() { curl -s -D - -o "$TMP/live.body" "http://127.0.0.1:$MPORT$1" > "$TMP/live.hdr" 2>/dev/null; }

mhdr /papers/cmux-bridge
check "maint/LIVE STATUS-IS-HONEST: a dynamic path during the gap is 503" \
  "grep -qi '^HTTP/1.1 503 ' '$TMP/live.hdr'"
check "maint/LIVE STATUS-IS-HONEST: it carries Retry-After" \
  "grep -qi '^Retry-After: 15' '$TMP/live.hdr'"
check "maint/LIVE RENDERS-CORRECTLY: the dynamic 503 body is text/html, NOT text/plain" \
  "grep -qi '^Content-Type: text/html' '$TMP/live.hdr'"
check "maint/LIVE RENDERS-CORRECTLY: it is the branded page" \
  "grep -q 'Back in a moment' '$TMP/live.body'"

mhdr /assets/bp-paper-editor.css
check "maint/LIVE STATUS-IS-HONEST: a CSS request during the gap is ALSO 503 (never a 200)" \
  "grep -qi '^HTTP/1.1 503 ' '$TMP/live.hdr'"
check "maint/LIVE STATUS-IS-HONEST: the CSS 503 is not dressed up as text/css" \
  "! grep -qi '^Content-Type: text/css' '$TMP/live.hdr'"
check "maint/LIVE RENDERS-CORRECTLY: the CSS-path 503 body is text/html too" \
  "grep -qi '^Content-Type: text/html' '$TMP/live.hdr'"

# ---- THE COUNTER-ARM. Boot a real upstream on UPORT and prove the maintenance
# handler is INERT for healthy traffic: 200, the upstream's own body and its own
# Content-Type, no Retry-After, no holding page. This is the arm that must stay
# QUIET; it reds if the handler ever starts swallowing live requests.
ucfg="$TMP/upstream.caddy"
# ARGUMENT ORDER IS `respond <body> <status>`, not `respond <status> <body>`.
# A `respond 200 "STANDIN-UPSTREAM-OK"` stand-in parses "200" as the BODY and
# then fails to Atoi the text as a status, so it answers 500 with an empty body
# while still accepting connections — a fixture that looks alive, proxies a 500
# the front Caddy does not treat as its own error, and therefore reds every arm
# below for a reason that has nothing to do with the maintenance handler. The
# FIXTURE CONTROL right after the boot loop is what catches that.
printf '{\n\tadmin off\n\tauto_https off\n}\nhttp://127.0.0.1:%s {\n\theader Content-Type "text/css"\n\trespond "STANDIN-UPSTREAM-OK" 200\n}\n' "$UPORT" > "$ucfg"
check "maint/HEALTHY: the stand-in upstream config is caddy-valid" \
  "caddy validate --adapter caddyfile --config '$ucfg' >/dev/null 2>&1"
caddy run --config "$ucfg" --adapter caddyfile > "$TMP/caddy.up.log" 2>&1 &
ucpid=$!
uup=0
for _ in $(seq 1 100); do
  if curl -sf -o "$TMP/up.probe" "http://127.0.0.1:$UPORT/" 2>/dev/null \
     && grep -q 'STANDIN-UPSTREAM-OK' "$TMP/up.probe"; then uup=1; break; fi
  sleep 0.1
done
# FIXTURE CONTROL, not a readiness poll: "the port answered" was not enough —
# a 500 answers too. This demands the exact 200 body, so a broken stand-in reds
# here (loudly, on its own line) instead of reddening the two arms below.
check "maint/HEALTHY FIXTURE CONTROL: the stand-in serves its own 200 body" "[ '$uup' = '1' ]"
mhdr /assets/bp-paper-editor.css
check "maint/HEALTHY: a healthy upstream answers 200, NOT the 503" \
  "grep -qi '^HTTP/1.1 200 ' '$TMP/live.hdr'"
check "maint/HEALTHY: the upstream's own Content-Type survives (no text/html rewrite)" \
  "grep -qi '^Content-Type: text/css' '$TMP/live.hdr'"
check "maint/HEALTHY: no Retry-After leaks onto a healthy response" \
  "! grep -qi '^Retry-After' '$TMP/live.hdr'"
check "maint/HEALTHY: the body is the upstream's, not the holding page" \
  "grep -q 'STANDIN-UPSTREAM-OK' '$TMP/live.body' && ! grep -q 'Back in a moment' '$TMP/live.body'"
kill "$ucpid" 2>/dev/null || true; kill "$mcpid" 2>/dev/null || true
wait "$ucpid" 2>/dev/null || true; wait "$mcpid" 2>/dev/null || true

# ---- The already-armed UPGRADE path. A box armed BEFORE this change has the
# handler but no Content-Type, and the marker guard forbids a re-arm, so it can
# only ever be fixed in place. Strip the header from the armed file and redeploy.
sed -i.bak '/header Content-Type "text\/html; charset=utf-8"/d' "$CADDY" && rm -f "$CADDY.bak"
check "maint/upgrade PRECONDITION: the header really is gone before the redeploy" \
  "! grep -q 'header Content-Type' '$CADDY'"
check "maint/upgrade PRECONDITION: the handler itself is still armed (marker present)" \
  "grep -q 'BARKPARK_MAINTENANCE' '$CADDY'"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_deploy 200 newsha_upgrade)"
check "maint/upgrade: the redeploy still exits 0"      "[ '$rc' = '0' ]"
check "maint/upgrade: the in-place upgrade restored the header exactly once" \
  "[ \"\$(grep -c 'header Content-Type \"text/html; charset=utf-8\"' '$CADDY')\" = '1' ]"
check "maint/upgrade: it did NOT re-arm a second handler" \
  "[ \"\$(grep -c 'handle_errors 502 503 504 {' '$CADDY')\" = '1' ]"
check "maint/upgrade: the upgrade is logged honestly" \
  "grep -q 'set Content-Type: text/html on the already-armed maintenance handler' '$TMP/out.log'"
check "maint/upgrade: the upgraded Caddyfile is caddy-valid"    \
  "caddy validate --adapter caddyfile --config '$CADDY' >/dev/null 2>&1"
check "maint/upgrade: no leftover .bak.maint-ctype backup on success" \
  "[ -z \"\$(ls '$TMP'/Caddyfile.bak.maint-ctype.* 2>/dev/null)\" ]"
: > "$MIXLOG"; : > "$SYSCTLLOG"; : > "$GITLOG"
rc="$(run_deploy 200 newsha_upgrade2)"
check "maint/upgrade: a THIRD deploy is a no-op (still exactly one header)" \
  "[ \"\$(grep -c 'header Content-Type \"text/html; charset=utf-8\"' '$CADDY')\" = '1' ]"
check "maint/upgrade: the no-op deploy logs 'already armed', not another upgrade" \
  "grep -q 'caddy maintenance page already armed' '$TMP/out.log'"
rm -rf "$TMP"

echo "== Case: precompressed static siblings track the checkout (task-c154d0d6f4be1cf6) =="
# Plug.Static serves <file>.gz/.br WITHOUT checking it against <file>, so the
# deploy must never leave a stale or orphaned sibling. The fake git moves no
# files, so staleness is planted: a .gz with other bytes and an older mtime.
plant_static_assets() {
  ASSETS="$APP/api/priv/static/assets"; mkdir -p "$ASSETS"
  printf 'console.log("bundle %s");\n' "$RANDOM$RANDOM" > "$ASSETS/a.bundle.js"
  printf '.x{color:red}\n' > "$ASSETS/b.css"
  printf 'stale bytes' | gzip -c > "$ASSETS/a.bundle.js.gz"; touch -t 202001010000 "$ASSETS/a.bundle.js.gz"
  printf 'orphan' | gzip -c > "$ASSETS/gone.js.gz"
  printf 'wasm' > "$ASSETS/bp-pdrender.wasm.gz"
}
sibling_ok() { # $1=source $2=enc — sibling decodes to the source and carries its mtime
  local s="$1.$2"
  [ -f "$s" ] || return 1
  if [ "$2" = gz ]; then gzip -dc "$s" | cmp -s - "$1" || return 1; else brotli -dc "$s" | cmp -s - "$1" || return 1; fi
  [ ! "$s" -nt "$1" ] && [ ! "$s" -ot "$1" ]
}
setup_case
plant_static_assets
rc="$(run_deploy 200 sibsha)"
check "siblings: the deploy succeeds"                              "[ '$rc' = '0' ]"
check "siblings: a stale .gz is rebuilt to decode to its source"   "sibling_ok '$ASSETS/a.bundle.js' gz"
check "siblings: a .css gets a .gz with its source's mtime"        "sibling_ok '$ASSETS/b.css' gz"
check "siblings: .br matches its source where brotli exists, else none is written" \
  "if command -v brotli >/dev/null 2>&1; then sibling_ok '$ASSETS/a.bundle.js' br; else [ ! -e '$ASSETS/a.bundle.js.br' ]; fi"
check "siblings: an orphan (source gone) is removed"               "[ ! -e '$ASSETS/gone.js.gz' ]"
check "siblings: make wasm's own .gz is left alone"                "[ \"\$(cat '$ASSETS/bp-pdrender.wasm.gz')\" = 'wasm' ]"
check "siblings: the build runs before the new slot boots" \
  "awk '!s && /static siblings:/{s=NR} /boot barkpark-slot@/{b=NR} END{exit !(s && b && s < b)}' '$TMP/out.log'"
rc="$(run_deploy 200 sibsha2)"
check "siblings: a second deploy rebuilds nothing it already has (etag stays put)" \
  "grep -q 'static siblings: 0 rebuilt' '$TMP/out.log'"
rm -rf "$TMP"
# A failure path resets the checkout to \$OLD and exits before the build step;
# the EXIT trap still leaves siblings that match what the checkout holds.
setup_case
plant_static_assets
rc="$(MIX_FAIL=compile run_deploy 200 sibfail)"
check "siblings: a failed compile still exits 12"                  "[ '$rc' = '12' ]"
check "siblings: ...and the exit trap leaves no stale .gz behind"  "sibling_ok '$ASSETS/a.bundle.js' gz"
rm -rf "$TMP"

echo "== Case: the deploy lock names its HOLDER, and the stale policy is proved in BOTH directions (task-e0e4fa0b709c093e) =="
# THE DEFECT THIS REPLAYS. On 2026-09-22 fifteen deploy.yml `instance` jobs
# exited 15 after ~30 min each behind one holder, and NOT ONE of them could say
# who held the lock. These cases hold the lock deliberately, with a process this
# harness started and whose pid it knows, and assert the log NAMES it.
#
# The stale-holder policy is the dangerous half: a policy that can break a LIVE
# deploy is worse than the stall it replaces. So it is proved in both
# directions here — a holder showing work is NEVER broken, a holder showing none
# always is — and the LIVE arm is asserted on a holder whose child process this
# harness also started, not on a mock.
#
# REAPING. Every holder below is (a) recorded in LOCKPIDS, (b) self-bounded
# (`exec sleep <n>` or a bounded spin, so an abandoned one dies on its own), and
# (c) killed by reap_holders at the end of each arm and again from an EXIT trap.
if ! command -v flock >/dev/null 2>&1; then
  SELFTEST_SKIPPED=1
  echo "  SKIP: flock(1) required (absent on macOS) — run this case on Linux/CI"
elif ! command -v fuser >/dev/null 2>&1 && ! command -v lsof >/dev/null 2>&1; then
  SELFTEST_SKIPPED=1
  echo "  SKIP: fuser(1) or lsof(1) required — the holder cannot be identified without one"
else
  LOCKPIDS=""
  reap_holders() {
    local _p
    for _p in $LOCKPIDS; do
      kill -KILL "$_p" 2>/dev/null || true
      pkill -KILL -P "$_p" 2>/dev/null || true
    done
    LOCKPIDS=""
  }
  trap 'reap_holders' EXIT
  # A holder of $TMP/lock. $1 = the shell body it runs AFTER taking the lock and
  # announcing itself. Returns once the lock is provably held, so no arm below
  # races the handshake. Bounded by `timeout` on the wait, never on the holder
  # (a `timeout` wrapper would itself be a child and make every holder look LIVE).
  start_holder() { # <body>
    local ready="$TMP/holder.ready" _i
    rm -f "$ready"
    bash -c "exec 9>\"$TMP/lock\"; flock -n 9 || exit 1; echo \$\$ > \"$ready\"; $1" &
    LOCKPIDS="$LOCKPIDS $!"
    # Off the job table: reaping a holder otherwise prints bash's own
    # "Killed: 9" notice into the harness output, right beside the lock checks,
    # where the next reader has every reason to misread it as a crash.
    disown %% 2>/dev/null || true
    for _i in $(seq 1 200); do [ -s "$ready" ] && return 0; /bin/sleep 0.05; done
    return 1
  }
  holder_pid() { cat "$TMP/holder.ready" 2>/dev/null; }
  # THE PRECONDITION, ASSERTED — this is the check whose absence let a Linux-only
  # inversion look like a policy bug. `bash -c '...; sleep 120'` does NOT build a
  # holder with a child on every platform: bash 5.2 (Ubuntu 24.04) EXEC-OPTIMISES
  # the last simple command of a -c string, replacing the shell with `sleep`, so
  # the "live" specimen was a CHILDLESS, zero-CPU process and the policy broke it
  # — correctly. bash 3.2 (macOS) forks, so the same fixture built a real parent
  # and the arm passed locally. MEASURED on both: Ubuntu 24.04 holder pid 385 is
  # `sleep 120` with ppid 1 and zero children; macOS holder 70957 is the bash
  # with child 70961.
  # A trailing `; :` or `& wait` defeats the optimisation. The arms below use the
  # `& wait` shape because that is what a real deploy blocked on mix/git looks
  # like — but the SHAPE is not the fix. This assertion is: no arm may conclude
  # anything about liveness from a specimen ps says has no child.
  holder_child_count() { ps -eo pid=,ppid= 2>/dev/null | awk -v r="$1" '$2==r' | wc -l | tr -d ' '; }
  # The lock arms never reach the deploy body, so they want REAL tools: the
  # harness's $FAKE/sleep is instant and would collapse the liveness window into
  # a measurement of nothing.
  run_locked() { # env assignments come from the caller
    env BARKPARK_APP_DIR="$APP" BARKPARK_DEPLOY_LOCK="$TMP/lock" \
      BARKPARK_CADDYFILE="$CADDY" BARKPARK_HEALTH_HOST=test.example \
      BARKPARK_CADDYFILE_LOCK="$TMP/caddyfile.lock" \
      HOME="$TMP/home" FAKE_SHA=locksha HEALTH_CODE=200 \
      BARKPARK_LOCK_HEARTBEAT_SECS=1 \
      BARKPARK_DEPLOY_LOCK_QUEUE_SECS="${QUEUE_SECS:-2}" \
      BARKPARK_DEPLOY_LOCK_STALE_SECS="${STALE_SECS:-2700}" \
      BARKPARK_DEPLOY_LOCK_LIVENESS_SECS="${LIVENESS_SECS:-1}" \
      BARKPARK_DEPLOY_LOCK_BREAK="${BREAK_LOCK:-0}" \
      bash "$SCRIPT" > "$TMP/lock.log" 2>&1
    echo $?
  }

  # --- ARM 1 (criterion 1): the holder is NAMED, by pid, elapsed and command.
  setup_case
  start_holder 'exec sleep 120'
  hp="$(holder_pid)"
  rc="$(run_locked)"
  check "holder: the run exits 15 when it cannot get the lock (unchanged)" "[ '$rc' = '15' ]"
  check "holder: the log names the holder's PID — the thing fifteen runs could not print" \
    "grep -qE 'lock holder: pid=$hp ' '$TMP/lock.log'"
  check "holder: ... and its ELAPSED time"  "grep -qE 'lock holder: pid=$hp elapsed=[0-9]+s' '$TMP/lock.log'"
  check "holder: ... and its COMMAND line"  "grep -qE 'lock holder: pid=$hp elapsed=[0-9]+s cmd=.*sleep' '$TMP/lock.log'"
  check "holder: the pid logged is the one this harness started, not some other process" \
    "[ -n '$hp' ] && kill -0 '$hp' 2>/dev/null"
  check "holder: the queue HEARTBEAT carries the holder too, not just the clock" \
    "grep -qE 'still queued for the deploy lock .*holder pid\\(s\\): .*$hp' '$TMP/lock.log'"
  check "holder: the holder RECORD the winner wrote is read back and printed" \
    "grep -q 'lock holder record: absent' '$TMP/lock.log'"
  reap_holders; rm -rf "$TMP"

  # --- ARM 2 (criterion 2, LIVE direction): a holder WITH a running child is
  # NEVER broken, even when its age is forced past the threshold. This is the
  # arm that protects a real deploy: mix/git/curl/npm/systemctl/sleep are all
  # children, so "has a child" is the signature of work in progress.
  setup_case
  # `& wait`: the shape of a deploy blocked on a child, and immune to bash's
  # last-command exec optimisation on every bash this runs under.
  start_holder 'sleep 120 & wait'
  hp="$(holder_pid)"
  check "stale/LIVE [PRECONDITION]: the specimen really HAS a child — without this the arm inverts silently" \
    "[ \"\$(holder_child_count '$hp')\" != '0' ]"
  rc="$(STALE_SECS=0 LIVENESS_SECS=1 run_locked)"
  check "stale/LIVE: the policy declines — a working holder is never broken" \
    "grep -q 'stale-holder policy: NOT APPLIED — the holder is over the age threshold but is STILL WORKING' '$TMP/lock.log'"
  check "stale/LIVE: it says WHY it judged it live (a named child process)" \
    "grep -qE 'lock liveness: holder pid=$hp has running child process' '$TMP/lock.log'"
  check "stale/LIVE: the holder is STILL ALIVE after the run — nothing was killed" \
    "kill -0 '$hp' 2>/dev/null"
  check "stale/LIVE: the run exits 15 rather than deploying unserialised" "[ '$rc' = '15' ]"
  check "stale/LIVE: no break was even attempted" "! grep -q 'lock break: ending holder' '$TMP/lock.log'"
  reap_holders; rm -rf "$TMP"

  # --- ARM 2b: the child may be a GRANDCHILD. A real deploy is bash -> mix ->
  # beam, so an enumerator that only looks one level down would call the middle
  # of a compile "childless". Proved transitively on Ubuntu 24.04/mawk while
  # diagnosing this arm: holder 468 -> 472 -> 473, both reported.
  setup_case
  start_holder 'bash -c "sleep 120; :" & wait'
  hp="$(holder_pid)"
  check "stale/GRANDCHILD [PRECONDITION]: the specimen has a child, which has a child of its own" \
    "[ \"\$(holder_child_count '$hp')\" != '0' ] && [ -n \"\$(ps -eo pid=,ppid= | awk -v r=\"\$(ps -eo pid=,ppid= | awk -v r='$hp' '\$2==r{print \$1; exit}')\" '\$2==r{print \$1}')\" ]"
  rc="$(STALE_SECS=0 LIVENESS_SECS=1 run_locked)"
  check "stale/GRANDCHILD: a holder whose work is two levels down is still LIVE" \
    "grep -q 'stale-holder policy: NOT APPLIED — the holder is over the age threshold but is STILL WORKING' '$TMP/lock.log'"
  check "stale/GRANDCHILD: the descendant set the sampler MEASURED is printed, so a CI log alone says which branch ran" \
    "grep -qE 'lock liveness: sample 1 pid=[0-9]+ descendants = \\[[0-9]' '$TMP/lock.log'"
  check "stale/GRANDCHILD: the holder survives"  "kill -0 '$hp' 2>/dev/null"
  reap_holders; rm -rf "$TMP"

  # --- ARM 3 (criterion 2, LIVE direction, the harder half): a CHILDLESS holder
  # that is burning CPU is still LIVE. A single instant with no children proves
  # nothing, which is why the test samples twice and watches CPU.
  setup_case
  start_holder 'end=$((SECONDS+20)); while [ $SECONDS -lt $end ]; do :; done'
  hp="$(holder_pid)"
  rc="$(STALE_SECS=0 LIVENESS_SECS=3 run_locked)"
  check "stale/CPU: a childless holder that is BURNING CPU is judged live" \
    "grep -q 'lock liveness: holder CPU advanced' '$TMP/lock.log'"
  check "stale/CPU: so the policy declines to break it" \
    "grep -q 'stale-holder policy: NOT APPLIED — the holder is over the age threshold but is STILL WORKING' '$TMP/lock.log'"
  check "stale/CPU: the holder survives"          "kill -0 '$hp' 2>/dev/null"
  check "stale/CPU: exit 15"                      "[ '$rc' = '15' ]"
  reap_holders; rm -rf "$TMP"

  # --- ARM 4 (criterion 2, the AGE gate on its own): a holder INSIDE the
  # threshold is left alone without the liveness test ever running. N is 2700 s
  # here (the shipped default); the holder is seconds old.
  setup_case
  start_holder 'exec sleep 120'
  hp="$(holder_pid)"
  rc="$(run_locked)"
  check "stale/AGE: a young holder is not even tested for liveness" \
    "grep -qE 'stale-holder policy: NOT APPLIED — the holder is [0-9]+s old .*under the 2700s threshold' '$TMP/lock.log'"
  check "stale/AGE: the liveness sampler never ran"  "! grep -q 'lock liveness:' '$TMP/lock.log'"
  check "stale/AGE: the holder survives"             "kill -0 '$hp' 2>/dev/null"
  check "stale/AGE: exit 15"                         "[ '$rc' = '15' ]"
  reap_holders; rm -rf "$TMP"

  # --- ARM 5 (criterion 2, DEAD direction): a holder past N with NO child and
  # NO CPU IS broken, and the run SAYS WHY. `exec sleep` leaves a process that
  # holds fd 9, has no descendant and burns nothing — the shape of a wedged
  # holder. It is also self-bounded, so an abandoned one dies on its own.
  setup_case
  start_holder 'exec sleep 120'
  hp="$(holder_pid)"
  check "stale/DEAD [PRECONDITION]: the specimen really has NO child — the opposite precondition, asserted for the same reason" \
    "[ \"\$(holder_child_count '$hp')\" = '0' ]"
  rc="$(STALE_SECS=0 LIVENESS_SECS=2 run_locked)"
  check "stale/DEAD: the policy FIRES on a holder showing no work" \
    "grep -q 'stale-holder policy: APPLIED — AUTOMATIC' '$TMP/lock.log'"
  check "stale/DEAD: it states WHY it judged the holder broken, not merely that it broke it" \
    "grep -qE 'stale-holder policy: APPLIED — AUTOMATIC. Judged broken because it held the lock for [0-9]+s .*AND showed no child process and no CPU advance over a 2s window' '$TMP/lock.log'"
  check "stale/DEAD: the liveness verdict is printed with its measurements" \
    "grep -qE 'lock liveness: NO SIGN OF WORK — over 2s .*zero child processes in both samples, and burned zero CPU' '$TMP/lock.log'"
  check "stale/DEAD: the holder this harness started is GONE" \
    "! kill -0 '$hp' 2>/dev/null"
  check "stale/DEAD: and the break is recorded as the AUTOMATIC path, distinguishable from a manual one" \
    "grep -q 'lock break: ending holder pid(s).*AUTOMATIC stale-holder policy' '$TMP/lock.log' && ! grep -q 'MANUAL break requested' '$TMP/lock.log'"
  check "stale/DEAD: the lock was actually obtained afterwards" \
    "grep -q 'lock break: SUCCEEDED' '$TMP/lock.log'"
  reap_holders; rm -rf "$TMP"

  # --- ARM 6 (criterion 3): the DELIBERATE break. Off by default (proved by
  # arms 1 and 4, which ran with BARKPARK_DEPLOY_LOCK_BREAK unset and never
  # broke anything), and when on it fires IMMEDIATELY — no 30-minute queue, no
  # age test, no liveness test — because a human asserted the holder is gone.
  setup_case
  start_holder 'sleep 120 & wait'   # a LIVE holder: the manual path does not care
  hp="$(holder_pid)"
  check "manual [PRECONDITION]: the specimen really HAS a child, so this proves the manual path ignores liveness" \
    "[ \"\$(holder_child_count '$hp')\" != '0' ]"
  rc="$(BREAK_LOCK=1 run_locked)"
  check "manual: the break fires and is labelled MANUAL" \
    "grep -q 'lock break: MANUAL — requested by the break_deploy_lock workflow_dispatch input' '$TMP/lock.log'"
  check "manual: an operator can tell it from the automatic path in the run output" \
    "grep -q 'MANUAL break requested by an operator' '$TMP/lock.log' && ! grep -q 'AUTOMATIC' '$TMP/lock.log'"
  check "manual: it does NOT consult the age or liveness tests" \
    "! grep -q 'stale-holder policy' '$TMP/lock.log' && ! grep -q 'lock liveness' '$TMP/lock.log'"
  check "manual: it does not queue for 30 minutes first" \
    "! grep -q 'still queued for the deploy lock' '$TMP/lock.log'"
  check "manual: the holder is gone and the lock was obtained" \
    "! kill -0 '$hp' 2>/dev/null && grep -q 'lock break: SUCCEEDED' '$TMP/lock.log'"
  check "manual: the holder is still NAMED before it is ended" \
    "grep -qE 'lock holder: pid=$hp elapsed=[0-9]+s cmd=' '$TMP/lock.log'"
  reap_holders; rm -rf "$TMP"

  # --- ARM 7: an UNIDENTIFIABLE holder is never broken. Refusing to break what
  # cannot be named is the fail-closed direction: a blind break would only race
  # the real holder. Fixtured by hiding fuser(1) and lsof(1) behind stubs that
  # answer nothing, which is exactly what a box missing both looks like.
  setup_case
  NOID="$TMP/noid"; mkdir -p "$NOID"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$NOID/fuser"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$NOID/lsof"
  chmod +x "$NOID/fuser" "$NOID/lsof"
  start_holder 'exec sleep 120'
  hp="$(holder_pid)"
  rc="$(PATH="$NOID:$PATH" STALE_SECS=0 LIVENESS_SECS=1 run_locked)"
  check "unnamed: the log SAYS it could not identify a holder, and what to install" \
    "grep -q 'lock holder: NO pid could be identified as holding' '$TMP/lock.log'"
  check "unnamed: the stale policy refuses for want of an age" \
    "grep -q 'stale-holder policy: NOT APPLIED — the holder could not be identified' '$TMP/lock.log'"
  check "unnamed: nothing was broken"   "kill -0 '$hp' 2>/dev/null"
  check "unnamed: exit 15"              "[ '$rc' = '15' ]"
  reap_holders; rm -rf "$TMP"

  # --- ARM 8 (criterion 5): NOT ONE line on the refused path may read as a
  # success. deploy.yml's `Production serves the newest deploy-relevant main
  # commit` check reported SUCCESS on all fifteen of 2026-09-22's exit-15 runs
  # because it answers about a different leg; this arm pins that this script
  # never adds a second way to read a stall as a ship.
  setup_case
  start_holder 'exec sleep 120'
  hp="$(holder_pid)"
  rc="$(run_locked)"
  check "no-vacuous-green: exit 15, the honest refusal"  "[ '$rc' = '15' ]"
  check "no-vacuous-green: the run never claims it deployed, flipped, or is healthy" \
    "! grep -qiE '(HEALTHY|deployed|flipped to|swap complete|deploy complete)' '$TMP/lock.log'"
  check "no-vacuous-green: the last word is that it GAVE UP, not that it finished" \
    "[ \"\$(grep -c 'gave up waiting for the deploy lock' '$TMP/lock.log')\" = '1' ]"
  check "no-vacuous-green: the box was never touched (no git, no systemctl)" \
    "[ ! -s '$TMP/git.log' ] && [ ! -s '$TMP/sysctl.log' ]"
  reap_holders; rm -rf "$TMP"

  # --- ARM 9: the WINNER writes a holder record, and takes it away on exit, so
  # the next contender is told who to blame without depending on fuser/lsof.
  # Written to a SIDECAR: `exec 9>"$LOCK"` truncates the lock file at open, so a
  # record kept inside it would be wiped by the very run that came to read it.
  setup_case
  rm -f "$FAKE/flock"                               # the REAL lock, uncontended
  rc="$(run_deploy 200 recordsha)"
  check "record: an uncontended deploy still succeeds with the record machinery in place" "[ '$rc' = '0' ]"
  check "record: the record is REMOVED when the holder exits" "[ ! -e '$TMP/lock.holder' ]"
  check "record: the sidecar is not the lock file itself" \
    "grep -q 'LOCK_HOLDER_RECORD=\"\${LOCK}.holder\"' '$SCRIPT'"
  rm -rf "$TMP"
  trap - EXIT
fi

echo "== Case: a run inside the slot it retires leaves that slot's cgroup, and records its outcome and release tags (task-212dfd3376d57aef) =="
# On guerrilla on 2026-10-30 the self-update runner in barkpark-slot@blue started
# this script. The deploy flipped Caddy to a healthy green, and then its own
# `systemctl disable --now barkpark-slot@blue` killed it. The runner in green
# found no flight record and resumed the run, the resume died the same way, and
# the run ended as deploy_stuck. This case has eleven fixed checks and skips none.
CGDIR="$(mktemp -d)"
printf '0::/system.slice/system-barkpark\\x2dslot.slice/barkpark-slot@blue.service\n' > "$CGDIR/slot"
printf '0::/user.slice/user-0.slice/session-7.scope\n' > "$CGDIR/ssh"
stage_build_guard() { mkdir -p "$APP/scripts" && cp "$HERE/../scripts/build-guard.sh" "$APP/scripts/build-guard.sh"; }
status_has() { grep -qF "$1" "$APP/.deploy-status.json" 2>/dev/null; }

# Inside a slot cgroup the run re-execs under build-guard. The scope needs a real
# systemd, so BP_BUILD_GUARD_SCOPE=0 runs only the guard's second stage. This arm
# proves the re-exec and the pid hand-off.
setup_case; stage_build_guard
rc="$(BP_DEPLOY_CGROUP_FILE="$CGDIR/slot" BP_BUILD_GUARD_SCOPE=0 BP_DEPLOY_RECORD_PID=4242 run_deploy 200 guardsha)"
check "slot cgroup: exit 0" "[ '$rc' = '0' ]"
check "slot cgroup: the run re-execs under build-guard" \
  "grep -q 'moving into a build-guard scope' '$TMP/out.log' && grep -q '\[build-guard\]' '$TMP/out.log'"
check "slot cgroup: the guarded deploy runs to HEALTHY" "grep -q 'HEALTHY — slot green live' '$APP/.bp-build.log'"
check "slot cgroup: flight record says restart applied for the deployed sha, under the runner's pid" \
  "status_has '\"engine\":\"instance-deploy\",\"phase\":\"restart\",\"outcome\":\"applied\",\"sha\":\"guardsha\"' && status_has '\"pid\":4242}'"
rm -rf "$TMP"

# A run from an SSH session, as deploy.yml starts it, runs in place.
setup_case; stage_build_guard
rc="$(BP_DEPLOY_CGROUP_FILE="$CGDIR/ssh" run_deploy 200 sshsha)"
check "ssh session: exit 0 and no build-guard re-exec" \
  "[ '$rc' = '0' ] && ! grep -q '\[build-guard\]' '$TMP/out.log' && [ ! -e '$APP/.bp-build.log' ]"
check "ssh session: the flight record is still written, with this run's pid" \
  "status_has '\"phase\":\"restart\",\"outcome\":\"applied\",\"sha\":\"sshsha\"' && grep -qE '\"pid\":[0-9]+}' '$APP/.deploy-status.json'"
check "ssh session: release tags are fetched, after the reset to origin/main" \
  "awk '/reset --hard FETCH_HEAD/ {r=NR} /fetch origin --tags --force/ {t=NR} END {exit !(r && t > r)}' '$GITLOG'"
rm -rf "$TMP"

# BP_BUILD_GUARD=0 opts out, even inside a slot cgroup.
setup_case; stage_build_guard
rc="$(BP_DEPLOY_CGROUP_FILE="$CGDIR/slot" BP_BUILD_GUARD=0 run_deploy 200 optoutsha)"
check "BP_BUILD_GUARD=0: runs in place inside a slot cgroup" \
  "[ '$rc' = '0' ] && ! grep -q '\[build-guard\]' '$TMP/out.log'"
rm -rf "$TMP"

# When the new slot never turns healthy, the record stays at build running. A
# runner that finds the pid gone then never reads the run as applied.
setup_case
rc="$(BP_DEPLOY_CGROUP_FILE="$CGDIR/ssh" run_deploy 503 sicksha)"
check "unhealthy slot: fails, and the record says build running, never applied" \
  "[ '$rc' != '0' ] && status_has '\"phase\":\"build\",\"outcome\":\"running\",\"sha\":\"sicksha\"' && ! status_has 'applied'"
rm -rf "$TMP"

# The read-only preflight runs in place inside a slot cgroup, because the runner
# reads its stdout synchronously. A rollback records restart applied for its target.
setup_case; stage_build_guard
BP_DEPLOY_CGROUP_FILE="$CGDIR/slot" BP_BUILD_GUARD_SCOPE=0 run_preflight livesha >/dev/null
check "rollback preflight: no build-guard re-exec inside a slot cgroup" "! grep -q '\[build-guard\]' '$TMP/preflight.log'"
BP_DEPLOY_CGROUP_FILE="$CGDIR/ssh" run_deploy 200 v1sha >/dev/null   # green live, .slots/green.sha=v1sha
BP_DEPLOY_CGROUP_FILE="$CGDIR/ssh" run_deploy 200 v2sha >/dev/null   # blue live,  .slots/blue.sha=v2sha
rc="$(BP_DEPLOY_CGROUP_FILE="$CGDIR/ssh" run_rollback 200 v2sha)"
check "rollback: exit 0 and the record says restart applied for the rolled-back sha" \
  "[ '$rc' = '0' ] && status_has '\"phase\":\"restart\",\"outcome\":\"applied\",\"sha\":\"v1sha\"'"
rm -rf "$TMP" "$CGDIR"

echo "== Case: a chosen version (DEPLOY_VERSION) is installed exactly, or refused before anything changes =="
# The rules and words are scripts/lib/chosen-version.sh, which a box without slots
# uses too (scripts/deploy-rebuild.test.sh). REAL git; everything else is faked.
# The fake build records the commit it was built from and the fake server reports
# it, so "serving" is read back, not assumed.
. "$HERE/../scripts/lib/testdata/chosen-version-fixture.sh"
setup_version_case() { # the box runs M1 in blue (:4000) and has never made a choice
  setup_case
  rm -f "$FAKE/git"
  cat > "$FAKE/mix" <<'EOF'
#!/usr/bin/env bash
echo "mix $*" >> "$MIXLOG"
[ -n "${MIX_FAIL:-}" ] && [ "$1" = "${MIX_FAIL}" ] && exit 1
if [ "$1" = compile ]; then mkdir -p "$MIX_BUILD_ROOT/prod"; git rev-parse --short HEAD > "$MIX_BUILD_ROOT/prod/COMMIT"; fi
exit 0
EOF
  cat > "$FAKE/curl" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--resolve*) code="${PUBLIC_HEALTH_CODE:-200}" ;; *) code="${HEALTH_CODE:-200}" ;; esac
case " $* " in *" -o "*) printf '%s' "$code"; exit 0 ;; esac
case "$*" in
  *localhost:4000*) slot=blue ;;
  *localhost:4001*) slot=green ;;
  *) grep -q 'localhost:4001' "$BARKPARK_CADDYFILE" && slot=green || slot=blue ;;
esac
[ "${SERVED_COMMIT:-}" = none ] || printf '{"status":"ok","commit":"%s"}' "${SERVED_COMMIT:-$(cat "$BARKPARK_APP_DIR/api/_build_$slot/prod/COMMIT" 2>/dev/null)}"
printf '\n%s' "$code"
EOF
  cat > "$FAKE/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$SYSCTLLOG"
[ "${1:-}" = is-active ] && echo active
# The flip is on disk and Caddy is told about it: the run dies here.
[ "$*" = "reload caddy" ] && [ -n "${KILL_AFTER_FLIP:-}" ] && grep -q localhost:4001 "$BARKPARK_CADDYFILE" && kill -KILL "$PPID"
exit 0
EOF
  # FLOCK_FIRST=<script>: this run finds the deploy lock taken, and the holder's
  # whole deploy happens while it waits. fd 8 (the Caddyfile lock) is always free.
  cat > "$FAKE/flock" <<'EOF'
#!/usr/bin/env bash
if [ -n "${FLOCK_FIRST:-}" ] && [ "${*: -1}" = 9 ]; then
  [ "$1" = -n ] && exit 1
  bash "$FLOCK_FIRST"
fi
exit 0
EOF
  printf '#!/usr/bin/env bash\necho "make $*" >> "$SYSCTLLOG"\n' > "$FAKE/make"
  chmod +x "$FAKE"/*
  cp "$SCRIPT" "$APP/deploy/"; cp "$SELF_UPDATE" "$APP/scripts/"; cp "$HERE/../scripts/lib/chosen-version.sh" "$APP/scripts/lib/"
  version_fixture "$APP" "$TMP" || fail "chosen version: the git fixture could not be built"
  mkdir -p "$APP/.slots" "$APP/api/_build_blue/prod"; echo "$M1" > "$APP/.slots/blue.sha"; echo "$M1" > "$APP/.instance-deploy-last"
  git -C "$APP" rev-parse --short HEAD > "$APP/api/_build_blue/prod/COMMIT"
}
vhead() { git -C "$APP" rev-parse HEAD; }
live() { if [ "$(first_upstream)" = localhost:4001 ]; then echo green; else echo blue; fi; }
# Nothing moved: checkout, live slot, its stamp and the last-healthy record.
untouched() { # $1 = the commit the box ran before
  [ "$(vhead)" = "$1" ] && [ "$(cat "$APP/.slots/$(live).sha")" = "$1" ] && [ "$(cat "$APP/.instance-deploy-last")" = "$1" ] &&
    [ ! -s "$MIXLOG" ] && ! grep -q 'barkpark-slot' "$SYSCTLLOG"
}
installed() { # $1 = commit, $2 = what was asked for: every place that names a version agrees
  [ "$(vhead)" = "$1" ] && [ "$(cat "$APP/.slots/$(live).sha")" = "$1" ] && [ "$(cat "$APP/.instance-deploy-last")" = "$1" ] &&
    grep -qx "asked=$2" "$APP/.slots/$(live).version" && grep -qx "commit=$1" "$APP/.slots/$(live).version" &&
    grep -qF "asked for: $2 ($1)" "$TMP/out.log" && grep -qF "serving:   ${1:0:7}" "$TMP/out.log"
}
refused() { # $1 = exit code wanted, $2 = got, $3 = text of the sentence
  [ "$2" = "$1" ] && untouched "$M1" && [ "$(grep -c 'refusing DEPLOY_VERSION' "$TMP/out.log")" = 1 ] && grep -qF "$3" "$TMP/out.log"
}

setup_version_case
rc="$(DEPLOY_VERSION="$M2" run_deploy 200 x)"
check "commit on main, not its tip: exit 0 and exactly that commit is installed" "[ '$rc' = 0 ] && installed '$M2' '$M2'"
check "the optional wasm build waited until the chosen version was live" "awk '/^make wasm/{m=NR} /disable --now barkpark-slot@blue/{d=NR} END{exit !(m && d && d < m)}' '$SYSCTLLOG'"
: > "$MIXLOG"; : > "$SYSCTLLOG"
rc="$(DEPLOY_VERSION=v1.0.2 run_deploy 200 x)"
check "asked again by its tag: coalesces on the chosen commit, no build, and records the new request" "[ '$rc' = 0 ] && [ ! -s '$MIXLOG' ] && grep -q 'already deployed healthy' '$TMP/out.log' && installed '$M2' v1.0.2"
perl -pi -e 's/localhost:4001/localhost:4000/g' "$CADDY"
rc="$(DEPLOY_VERSION="$M2" run_deploy 200 x)"
check "asked again after Caddy was pointed back by hand: not coalesced, built and installed" "[ '$rc' = 0 ] && [ -s '$MIXLOG' ] && installed '$M2' '$M2'"
rc="$(run_deploy 200 x)"
check "then an ordinary deploy: goes to the tip of main and claims no choice" "[ '$rc' = 0 ] && [ \"\$(vhead)\" = '$M3' ] && [ ! -e \"$APP/.slots/\$(live).version\" ] && ! grep -qE 'asked for|chosen' '$TMP/out.log'"
rm -rf "$TMP"

setup_version_case
rc="$(DEPLOY_VERSION=v1.0.2 run_deploy 200 x)"
check "release tag: exit 0 and the tagged commit is installed" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
rc="$(run_rollback 200 x)"
check "rollback after a chosen version: back on the previous commit" "[ '$rc' = 0 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ] && [ \"\$(cat '$APP/.instance-deploy-last')\" = '$M1' ] && [ ! -e '$APP/.slots/blue.version' ]"
rm -rf "$TMP"

setup_version_case
while IFS='|' read -r asked why; do
  : > "$MIXLOG"; : > "$SYSCTLLOG"
  rc="$(DEPLOY_VERSION="$asked" run_deploy 200 x)"
  check "refused, exit 16, nothing changed: '$asked' ($why)" "refused 16 '$rc' '$why'"
done <<< "$(version_refusals)"
git -C "$APP" fetch -q origin hotfix/x
rc="$(DEPLOY_VERSION="$H1" run_deploy 200 x)"
check "refused, exit 16: the same commit when the checkout knows it, on neither" "refused 16 '$rc' 'is neither on origin/main nor the tip'"
rc="$(DEPLOY_VERSION="$M2" DEPLOY_REMOTE=fork run_deploy 200 x)"
check "refused, exit 16: a chosen version together with a foreign remote" "refused 16 '$rc' 'always comes from origin'"
git -C "$APP" remote set-url origin "$TMP/gone.git"
rc="$(DEPLOY_VERSION="$M2" run_deploy 200 x)"
check "refused, exit 16: origin cannot be read" "refused 16 '$rc' 'origin could not be read'"
rm -rf "$TMP"

setup_version_case
rc="$(DEPLOY_VERSION="$R1" run_deploy 200 x)"
check "tip of release/v1.0.1: exit 0 and installed" "[ '$rc' = 0 ] && installed '$R1' '$R1' && grep -q 'from release/v1.0.1' '$TMP/out.log'"
git -C "$DEV" checkout -q release/v1.0.1; R2="$(vcommit fix.txt R2)"; vpush
rc="$(DEPLOY_VERSION="$R2" run_deploy 200 x)"
check "the branch's next tip: exit 0 and installed" "[ '$rc' = 0 ] && installed '$R2' '$R2'"
rc="$(DEPLOY_VERSION="$R1" run_deploy 200 x)"
check "a commit that is no longer the branch tip: exit 16" "[ '$rc' = 16 ] && grep -q 'is neither on' '$TMP/out.log' && [ \"\$(vhead)\" = '$R2' ]"
rc="$(DEPLOY_VERSION="$M1" run_deploy 200 x)"
check "from a branch version back to the commit it was cut from: exit 17" "[ '$rc' = 17 ] && [ \"\$(vhead)\" = '$R2' ]"
echo edited >> "$APP/app.txt"
rc="$(RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "self-update from a branch version with a local edit: still REFUSED, the edit is kept" "[ '$rc' = 2 ] && grep -q 'REFUSED: cannot fast-forward' '$TMP/out.log' && grep -q edited '$APP/app.txt'"
git -C "$APP" commit -qam local
rc="$(RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "self-update from a local commit on top of it: still REFUSED" "[ '$rc' = 2 ] && grep -q 'REFUSED: cannot fast-forward' '$TMP/out.log'"
git -C "$APP" reset -q --hard "$R2"; git -C "$DEV" push -q origin --delete release/v1.0.1
rc="$(RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "self-update from a branch version, branch since deleted: on to the tip of main" "[ '$rc' = 0 ] && grep -q 'moving it to origin/main' '$TMP/out.log' && [ \"\$(vhead)\" = '$M3' ] && [ \"\$(cat \"$APP/.slots/\$(live).sha\")\" = '$M3' ]"
rm -rf "$TMP"

setup_version_case
DEPLOY_VERSION="$R1" run_deploy 200 x >/dev/null
rc="$(DEPLOY_VERSION=v1.0.2 run_deploy 200 x)"
check "from a branch version to a later chosen commit on main: exit 0, no extra yes needed" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
DEPLOY_VERSION="$MIG" run_deploy 200 x >/dev/null
rc="$(DEPLOY_VERSION="$M3" run_deploy 200 x)"
check "from a branch version with a migration that main lacks, on to main: exit 17" "[ '$rc' = 17 ] && [ \"\$(vhead)\" = '$MIG' ]"
git -C "$APP" reset -q --hard "$M2"; echo "$M2" > "$APP/.slots/$(live).sha"
rc="$(DEPLOY_VERSION="$R1" run_deploy 200 x)"
check "from main to a branch cut before it: exit 17" "[ '$rc' = 17 ] && [ \"\$(vhead)\" = '$M2' ]"
rm -rf "$TMP"

setup_version_case
run_deploy 200 x >/dev/null   # green runs M3
: > "$MIXLOG"; : > "$SYSCTLLOG"
rc="$(DEPLOY_VERSION=v1.0.2 run_deploy 200 x)"
check "older than running: exit 17, nothing changed, and the text says migrations stay forward" "[ '$rc' = 17 ] && untouched '$M3' && grep -q 'none is run backwards' '$TMP/out.log'"
rc="$(DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=yes run_deploy 200 x)"
check "older, a yes that is not the literal 1: exit 17" "[ '$rc' = 17 ] && untouched '$M3'"
rc="$(DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=1 FAKE_V2_SEALS=3 run_deploy 200 x)"
check "older with the yes, but it cannot open this box's field seals: exit 25, nothing changed" "[ '$rc' = 25 ] && untouched '$M3'"
rc="$(DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=1 run_deploy 200 x)"
check "older with the explicit yes: exit 0, installed, with a warning" "[ '$rc' = 0 ] && installed '$M2' v1.0.2 && grep -q 'WARNING: it is older than the running version' '$TMP/out.log'"
rm -rf "$TMP"

setup_version_case
rc="$(DEPLOY_VERSION="$M2" MIX_FAIL=compile run_deploy 200 x)"
check "the build fails: exit 12, the running version and the checkout stay" "[ '$rc' = 12 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ] && [ ! -e '$APP/.slots/green.sha' ]"
rc="$(DEPLOY_VERSION="$M2" run_deploy 503 x)"
check "the new slot is unhealthy: exit 14, no flip" "[ '$rc' = 14 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ] && [ ! -e '$APP/.slots/green.sha' ]"
rc="$(DEPLOY_VERSION="$M2" PUBLIC_HEALTH_CODE=502 run_deploy 200 x)"
check "health fails after the flip: exit 14, flipped back" "[ '$rc' = 14 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ] && [ ! -e '$APP/.slots/green.sha' ] && [ ! -e '$APP/.slots/green.version' ]"
rc="$(DEPLOY_VERSION="$M2" SERVED_COMMIT="${M1:0:9}" run_deploy 200 x)"
check "the new slot answers as another commit: exit 18, no flip" "[ '$rc' = 18 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ] && grep -q 'does not answer as the chosen version $M2' '$TMP/out.log'"
rc="$(DEPLOY_VERSION="$M2" SERVED_COMMIT=none run_deploy 200 x)"
check "the new slot does not say its commit: exit 18, no flip" "[ '$rc' = 18 ] && [ \"\$(vhead)\" = '$M1' ] && [ \"\$(live)\" = blue ]"
rm -rf "$TMP"

# A run cut off during the build leaves the checkout ahead of what serves.
setup_version_case
git -C "$APP" fetch -q origin && git -C "$APP" reset -q --hard "$M3"
rc="$(DEPLOY_VERSION=v1.0.2 run_deploy 200 x)"
check "the checkout is ahead of the running version: judged against what is running, exit 0" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
rm -rf "$TMP"

# Asked and installed differ at the end: something flipped Caddy back mid-run.
setup_version_case
printf '#!/usr/bin/env bash\n[ "$1" = 5 ] && perl -pi -e "s/localhost:4001/localhost:4000/g" "$BARKPARK_CADDYFILE"\nexit 0\n' > "$FAKE/sleep"
rc="$(DEPLOY_VERSION="$M2" run_deploy 200 x)"
check "asked and installed differ at the end: exit 18, both are printed, not recorded as healthy" "[ '$rc' = 18 ] && grep -q 'asked for: $M2' '$TMP/out.log' && grep -q 'serving:   ${M1:0:7}' '$TMP/out.log' && grep -q 'FAILED: the version that is serving' '$TMP/out.log' && ! grep -q HEALTHY '$TMP/out.log' && [ \"\$(cat '$APP/.instance-deploy-last')\" = '$M1' ]"
rm -rf "$TMP"

setup_version_case
rc="$(DEPLOY_VERSION="$R1" KILL_AFTER_FLIP=1 run_deploy 200 x)"
check "cut off right after the flip: the chosen version serves, and no result is claimed" "[ '$rc' = 137 ] && [ \"\$(live)\" = green ] && [ \"\$(cat '$APP/.slots/green.sha')\" = '$R1' ] && [ \"\$(cat '$APP/.instance-deploy-last')\" = '$M1' ]"
rc="$(DEPLOY_VERSION="$R1" run_deploy 200 x)"
check "started again with the same choice: exit 0 and installed" "[ '$rc' = 0 ] && installed '$R1' '$R1'"
rm -rf "$TMP"
setup_version_case
DEPLOY_VERSION="$R1" KILL_AFTER_FLIP=1 run_deploy 200 x >/dev/null
rc="$(RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "cut off right after the flip, then an ordinary self-update: on to the tip of main" "[ '$rc' = 0 ] && [ \"\$(vhead)\" = '$M3' ] && [ \"\$(cat '$APP/.instance-deploy-last')\" = '$M3' ]"
rm -rf "$TMP"

# Two updates at once: the second waits, and judges what the first one left.
setup_version_case
printf 'env -u FLOCK_FIRST DEPLOY_VERSION=%s bash "%s" > "%s" 2>&1\n' "$M2" "$SCRIPT" "$TMP/first.log" > "$TMP/first.sh"
rc="$(DEPLOY_VERSION="$M3" FLOCK_FIRST="$TMP/first.sh" run_deploy 200 x)"
check "two at once, the second newer: both install their own choice, in order" "[ '$rc' = 0 ] && grep -q 'HEALTHY' '$TMP/first.log' && [ \"\$(cat '$APP/.slots/green.sha')\" = '$M2' ] && installed '$M3' '$M3'"
rm -rf "$TMP"
setup_version_case
printf 'env -u FLOCK_FIRST DEPLOY_VERSION=%s bash "%s" > "%s" 2>&1\n' "$M3" "$SCRIPT" "$TMP/first.log" > "$TMP/first.sh"
rc="$(DEPLOY_VERSION=v1.0.2 FLOCK_FIRST="$TMP/first.sh" run_deploy 200 x)"
check "two at once, the second older than what the first installed: exit 17, the first one stands" "[ '$rc' = 17 ] && grep -q 'HEALTHY' '$TMP/first.log' && [ \"\$(vhead)\" = '$M3' ] && [ \"\$(cat '$APP/.slots/green.sha')\" = '$M3' ] && [ \"\$(live)\" = green ]"
rm -rf "$TMP"

setup_version_case
rc="$(DEPLOY_VERSION=v1.0.2 RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "self-update passes the choice through: the tag is installed, not the tip of main" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
rc="$(DEPLOY_VERSION='' RUN_ENTRY="$APP/scripts/self-update.sh" run_deploy 200 x)"
check "self-update with a set but empty choice: exit 16, not the tip of main" "[ '$rc' = 16 ] && [ \"\$(vhead)\" = '$M2' ]"
rm -rf "$APP/.slots"
rc="$(DEPLOY_VERSION="$M3" run_deploy 200 x)"
check "this script on a box without slots: exit 16, the layout is not changed" "[ '$rc' = 16 ] && [ ! -d '$APP/.slots' ] && grep -q 'has no .slots' '$TMP/out.log' && [ \"\$(vhead)\" = '$M2' ]"
mkdir "$APP/.slots"; rm -f "$APP/scripts/lib/chosen-version.sh"
rc="$(DEPLOY_VERSION="$M3" run_deploy 200 x)"
check "a checkout without the rules file: exit 16, the choice is not ignored" "[ '$rc' = 16 ] && grep -q 'update the checkout first' '$TMP/out.log' && [ \"\$(vhead)\" = '$M2' ]"
rm -rf "$TMP"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

echo
echo "[selftest] $((TESTS - fails))/$TESTS checks passed"
# --- deploy/README.md count guard (ssw8-selftest-count-guard) ---------------
# deploy/README.md publishes this harness's check count in prose, and until now
# NOTHING read it back: the README said 169 while the harness ran 452.
# Direction matters. The README number is the ASSERTED value; $TESTS, which this
# run just measured, is the MEASUREMENT. The guard therefore only ever READS the
# README — a guard that learns its expected value from the thing it guards is
# inert, and would have agreed with every one of those drifted numbers.
# Skips cleanly when the README is absent, so a box that ships only the engines
# without the docs tree is unaffected.
readme_md="$HERE/README.md"
if [ ! -f "$readme_md" ]; then
  echo "[selftest] README count guard: SKIPPED - no $readme_md (engine shipped without the docs tree)"
elif [ "$SELFTEST_SKIPPED" = 1 ]; then
  # Asserted only on a COMPLETE run. A run that honestly skipped a block for a
  # missing tool ran fewer checks, so equality would red on the runner's
  # toolchain rather than on the drift the guard is looking for.
  echo "[selftest] README count guard: NOT ASSERTED - a block skipped itself for a missing tool, so $TESTS is a lower bound, not this harness's full count"
else
  # The anchor is this harness's own invocation followed by its count, which
  # occurs exactly once in the README. Zero matches, or more than one, is a
  # FAILURE and not a pass: a reworded sentence must red here rather than
  # quietly disarm the guard by matching nothing.
  readme_anchor='deploy/instance-deploy_test\.sh[^0-9]{1,12}[0-9]+ checks'
  readme_hits="$(grep -oE "$readme_anchor" "$readme_md" | wc -l | tr -d ' ')"
  if [ "$readme_hits" != 1 ]; then
    echo "[selftest] FAILED (1) - README count guard, deploy/instance-deploy_test.sh: expected exactly ONE 'deploy/instance-deploy_test.sh ... <N> checks' anchor in $readme_md, found $readme_hits. The guard reads that sentence to learn the published count; if you reworded it, restore the anchor (the script path, then the number, then the word 'checks', all on one line) in the SAME commit."
    exit 1
  fi
  readme_count="$(grep -oE "$readme_anchor" "$readme_md" | sed -E 's/.*[^0-9]([0-9]+) checks$/\1/')"
  if [ "$readme_count" != "$TESTS" ]; then
    echo "[selftest] FAILED (1) - README count drift in deploy/instance-deploy_test.sh: deploy/README.md publishes $readme_count checks, this run measured $TESTS. The run is the truth - update the number in deploy/README.md to $TESTS in the SAME commit that changed the case count, or the two drift apart again."
    exit 1
  fi
  echo "[selftest] README count guard: deploy/README.md publishes $readme_count checks for deploy/instance-deploy_test.sh, this run measured $TESTS - agreed"
fi
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$fails FAILURE(S)"; exit 1; fi
