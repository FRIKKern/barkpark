#!/usr/bin/env bash
# deploy-rebuild.test.sh — hermetic behavior matrix for scripts/deploy-rebuild.sh.
#
# NO real mix, systemd, network, or service is allowed to run: the engine is
# executed in a throwaway repo with every dangerous command faked on PATH, in
# the fetch-prebuilt.test.sh idiom. The arms this file exists to keep red-able
# (task-273d965359c14e7d — the dooodo 0.2.26 crashloop):
#
#   1. ecto.migrate RUNS, on the NEW code (MIX_BUILD_ROOT=_build_next), while
#      the OLD build is still in api/_build/prod (pre-swap) and BEFORE any
#      `systemctl restart barkpark` — deleting the migrate line must red here.
#   2. a FAILED migrate fails CLOSED: exit 13, the swap never happens (old
#      sentinel still serving), NO restart, and the status record says
#      phase=migrate outcome=failed.
#   3. a successful run's pre-restart record says phase=restart outcome=applied
#      (the flight-recorder contract: written BEFORE the restart line, because
#      the restart SIGTERMs the engine's own cgroup and nothing after it runs).
#   4. a failed BUILD keeps its historical semantics: exit 1, no migrate, no
#      swap, no restart — and now also records phase=build outcome=failed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
check() { if eval "$2"; then ok "$1"; else bad "$1 (cond: $2)"; fi; }

harness_tmpdir deploy-rebuild || exit 1

make_repo() {
  local root="$1"
  mkdir -p "$root/scripts" "$root/api/_build/prod"
  cp -f "$HERE/deploy-rebuild.sh" "$root/scripts/"
  printf 'old-build\n' > "$root/api/_build/prod/SENTINEL"
}

# Fakes. Every invocation is appended to CALL_LOG so ORDER is assertable.
# The fake mix:
#   * logs the build root AND what api/_build/prod is serving at call time,
#     so "migrate ran on the new code while the old build was still in place"
#     is a single grep, not an inference;
#   * `compile` materializes $MIX_BUILD_ROOT/prod with a new-build sentinel
#     (what the real compile does, minimally) so the engine's mv can succeed;
#   * `ecto.migrate` exits $FAKE_MIGRATE_RC (default 0);
#   * `compile` exits $FAKE_COMPILE_RC (default 0).
make_fakes() {
  local dir="$1"
  mkdir -p "$dir"

  cat > "$dir/mix" <<'EOF'
#!/usr/bin/env bash
serving="$(cat _build/prod/SENTINEL 2>/dev/null || echo none)"
echo "mix $* root=${MIX_BUILD_ROOT:-unset} serving=$serving" >> "$CALL_LOG"
[ -n "${ERLFLAGS_FILE:-}" ] && echo "${ERL_FLAGS:-}" >> "$ERLFLAGS_FILE"
case "${1:-}" in
  compile)
    rc="${FAKE_COMPILE_RC:-0}"
    if [ "$rc" = 0 ]; then
      mkdir -p "${MIX_BUILD_ROOT:-_build}/prod"
      printf 'new-build\n' > "${MIX_BUILD_ROOT:-_build}/prod/SENTINEL"
    fi
    exit "$rc" ;;
  ecto.migrate) exit "${FAKE_MIGRATE_RC:-0}" ;;
esac
exit 0
EOF

  cat > "$dir/git" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "rev-parse" ] && { echo deadbeefcafe; exit 0; }
echo "git $*" >> "$CALL_LOG"
exit 0
EOF

  # systemctl: log every call; report the barkpark unit ACTIVE so the engine
  # takes its restart arm (via the fake sudo, which re-dispatches to this fake).
  cat > "$dir/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALL_LOG"
exit 0
EOF

  cat > "$dir/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$CALL_LOG"
exec "$@"
EOF

  # curl: the POST-RESTART HEALTH PROBE (the engine's "restarted and answering"
  # claim descends from this, not from systemctl's acceptance). Answers 200 by
  # default so the happy path stays happy; FAKE_HTTP_CODE flips it for the
  # RESTART UNVERIFIED arm below. A `-w %{http_code}` curl prints the code on
  # stdout, which is what the engine reads.
  cat > "$dir/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$CALL_LOG"
code="${FAKE_HTTP_CODE:-200}"
[ "$code" = "dead" ] && exit 7
printf '%s' "$code"
exit 0
EOF

  # flock: macOS has no flock(1); the engine only needs it to succeed.
  # go/make/install: the non-fatal arms — log and succeed, build nothing.
  local name
  for name in flock go make install; do
    cat > "$dir/$name" <<'EOF'
#!/usr/bin/env bash
echo "$(basename "$0") $*" >> "$CALL_LOG"
exit 0
EOF
  done
  chmod +x "$dir"/*
}

# The engine prepends /root/.asdf/... and /usr/local/go/bin to PATH; the fake
# dir stays ahead of /usr/bin:/bin for everything we fake, and a host's real
# /usr/local/go/bin/go would only feed the engine's NON-FATAL go arms — but the
# assertions below never depend on the go/make lines, only on mix + systemctl.
run_engine() {
  local root="$1" out="$2"
  shift 2
  env PATH="$FAKE:/usr/bin:/bin" CALL_LOG="$CALL_LOG" "$@" \
    bash "$root/scripts/deploy-rebuild.sh" > "$out" 2>&1
}

line_no() { grep -n "$2" "$1" | head -1 | cut -d: -f1; }

FAKE="$TMP/fakebin"
make_fakes "$FAKE"
CALL_LOG="$TMP/calls.log"

echo "== happy path: migrate on new code, pre-swap, pre-restart; record says applied =="
HAPPY="$TMP/happy"
make_repo "$HAPPY"
: > "$CALL_LOG"
run_engine "$HAPPY" "$TMP/happy.out"
rc=$?
check "exit 0" "[ '$rc' = 0 ]"
check "ecto.migrate ran" "grep -q '^mix ecto.migrate ' '$CALL_LOG'"
check "migrate ran on the NEW code (root=_build_next)" \
  "grep -q '^mix ecto.migrate root=_build_next ' '$CALL_LOG'"
check "migrate ran BEFORE the swap (old build still serving at migrate time)" \
  "grep -q '^mix ecto.migrate .* serving=old-build$' '$CALL_LOG'"
mig="$(line_no "$CALL_LOG" '^mix ecto.migrate ')"
res="$(line_no "$CALL_LOG" '^sudo systemctl restart barkpark$')"
check "service restart happened" "[ -n '$res' ]"
check "migrate ran BEFORE the restart" "[ -n '$mig' ] && [ -n '$res' ] && [ '$mig' -lt '$res' ]"
check "swap happened (new build serving)" \
  "[ \"\$(cat '$HAPPY/api/_build/prod/SENTINEL')\" = new-build ]"
check "status record exists" "[ -f '$HAPPY/.deploy-status.json' ]"
check "record says phase=restart outcome=applied (written pre-restart)" \
  "grep -q '\"phase\":\"restart\",\"outcome\":\"applied\"' '$HAPPY/.deploy-status.json'"
check "record carries the sha" "grep -q '\"sha\":\"deadbeefcafe\"' '$HAPPY/.deploy-status.json'"
check "the post-restart health probe was actually TAKEN" \
  "grep -q '^curl .*status[.]json' '$CALL_LOG'"
check "the probe ran AFTER the restart" \
  "[ \"\$(line_no '$CALL_LOG' '^curl ')\" -gt \"\$(line_no '$CALL_LOG' '^sudo systemctl restart barkpark$')\" ]"
check "the receipt cites the measured 200, not systemd's acceptance" \
  "grep -qF 'Done. Service restarted and answering' '$TMP/happy.out'"

echo "== restart accepted, app never answers: typed exit 15, NO 'restarted' claim =="
UNVER="$TMP/unverified"
make_repo "$UNVER"
: > "$CALL_LOG"
run_engine "$UNVER" "$TMP/unverified.out" FAKE_HTTP_CODE=dead BP_HEALTH_ATTEMPTS=2 BP_HEALTH_SLEEP=0
rc=$?
check "exit is the typed restart-unverified 15" "[ '$rc' = 15 ]"
check "the restart WAS issued (fixture control — this is not a build failure)" \
  "grep -q '^sudo systemctl restart barkpark$' '$CALL_LOG'"
check "the swap still happened (the new build IS installed)" \
  "[ \"\$(cat '$UNVER/api/_build/prod/SENTINEL')\" = new-build ]"
check "it does NOT claim the service is up" \
  "! grep -qF 'Service restarted and answering' '$TMP/unverified.out'"
check "it names the unverified restart" \
  "grep -qF 'RESTART UNVERIFIED' '$TMP/unverified.out'"
check "the record says phase=restart outcome=unverified" \
  "grep -q '\"phase\":\"restart\",\"outcome\":\"unverified\"' '$UNVER/.deploy-status.json'"

echo "== failed migrate: exit 13, NO swap, NO restart, record says migrate failed =="
MIGFAIL="$TMP/migfail"
make_repo "$MIGFAIL"
: > "$CALL_LOG"
run_engine "$MIGFAIL" "$TMP/migfail.out" FAKE_MIGRATE_RC=7
rc=$?
check "exit is typed 13" "[ '$rc' = 13 ]"
check "old build still serving (swap aborted)" \
  "[ \"\$(cat '$MIGFAIL/api/_build/prod/SENTINEL')\" = old-build ]"
check "NO service restart" "! grep -q 'systemctl restart barkpark' '$CALL_LOG'"
check "failure message says old code keeps serving" \
  "grep -qF 'MIGRATE FAILED — swap aborted; api/_build/prod (old code) is untouched and keeps serving. NOT restarting.' '$TMP/migfail.out'"
check "record says phase=migrate outcome=failed" \
  "grep -q '\"phase\":\"migrate\",\"outcome\":\"failed\"' '$MIGFAIL/.deploy-status.json'"

echo "== failed build: exit 1, NO migrate, NO swap, NO restart, record says build failed =="
BUILDFAIL="$TMP/buildfail"
make_repo "$BUILDFAIL"
: > "$CALL_LOG"
run_engine "$BUILDFAIL" "$TMP/buildfail.out" FAKE_COMPILE_RC=1
rc=$?
check "exit is typed 1" "[ '$rc' = 1 ]"
check "NO migrate after a failed build" "! grep -q '^mix ecto.migrate ' '$CALL_LOG'"
check "old build still serving" \
  "[ \"\$(cat '$BUILDFAIL/api/_build/prod/SENTINEL')\" = old-build ]"
check "NO service restart" "! grep -q 'systemctl restart barkpark' '$CALL_LOG'"
check "record says phase=build outcome=failed" \
  "grep -q '\"phase\":\"build\",\"outcome\":\"failed\"' '$BUILDFAIL/.deploy-status.json'"

echo "== slot box: typed refusal before any side effect (unchanged contract) =="
SLOT="$TMP/slot"
make_repo "$SLOT"
mkdir -p "$SLOT/.slots"
: > "$CALL_LOG"
run_engine "$SLOT" "$TMP/slot.out"
rc=$?
check "exit is typed 3" "[ '$rc' = 3 ]"
check "no command ran" "[ ! -s '$CALL_LOG' ]"
check "no status record on a refused box" "[ ! -f '$SLOT/.deploy-status.json' ]"

# task-15e2eb3aa36b240b: the engine takes the CI-built artifact for its sha when
# fetch-prebuilt.sh can place one, and then still migrates on it before the
# swap. The fake fetch-prebuilt.sh logs its call and either places a build in
# the requested root (FAKE_PREBUILT=ok) or refuses like a 404 would.
add_fake_prebuilt() {
  cat > "$1/scripts/fetch-prebuilt.sh" <<'EOF'
#!/usr/bin/env bash
echo "fetch-prebuilt $*" >> "$CALL_LOG"
[ "${FAKE_PREBUILT:-missing}" = ok ] || { echo "[fetch-prebuilt] fallback to on-box compile: 404"; exit 1; }
[ "${1:-}" = --into ] || exit 1
mkdir -p "$(dirname "$0")/../$2/prod"
printf 'ci-build\n' > "$(dirname "$0")/../$2/prod/SENTINEL"
exit 0
EOF
}

echo "== CI artifact present: no on-box compile, migrate still runs before the swap =="
PRE="$TMP/prebuilt"
make_repo "$PRE"
add_fake_prebuilt "$PRE"
: > "$CALL_LOG"
run_engine "$PRE" "$TMP/prebuilt.out" FAKE_PREBUILT=ok
rc=$?
check "exit 0" "[ '$rc' = 0 ]"
check "asked for the artifact of the deployed sha, into the aside root" \
  "grep -q '^fetch-prebuilt --into api/_build_next deadbeefcafe$' '$CALL_LOG'"
check "NO mix compile ran" "! grep -q '^mix compile' '$CALL_LOG'"
check "NO deps.compile ran" "! grep -q '^mix deps.compile' '$CALL_LOG'"
check "migrate ran on the CI build while the old build served" \
  "grep -q '^mix ecto.migrate root=_build_next serving=old-build$' '$CALL_LOG'"
check "the CI build was swapped in" \
  "[ \"\$(cat '$PRE/api/_build/prod/SENTINEL')\" = ci-build ]"
check "the output says the CI artifact was used" \
  "grep -qF 'Using the CI-built artifact' '$TMP/prebuilt.out'"

echo "== CI artifact missing: falls back to the on-box compile =="
NOPRE="$TMP/noprebuilt"
make_repo "$NOPRE"
add_fake_prebuilt "$NOPRE"
: > "$CALL_LOG"
run_engine "$NOPRE" "$TMP/noprebuilt.out"
rc=$?
check "exit 0" "[ '$rc' = 0 ]"
check "the artifact was tried" "grep -q '^fetch-prebuilt --into ' '$CALL_LOG'"
check "then mix compile ran" "grep -q '^mix compile root=_build_next' '$CALL_LOG'"
check "the on-box build was swapped in" \
  "[ \"\$(cat '$NOPRE/api/_build/prod/SENTINEL')\" = new-build ]"

echo "== BP_PREBUILT=0 (apply-update already tried): the artifact is not fetched twice =="
SKIP="$TMP/skipprebuilt"
make_repo "$SKIP"
add_fake_prebuilt "$SKIP"
: > "$CALL_LOG"
run_engine "$SKIP" "$TMP/skip.out" BP_PREBUILT=0 FAKE_PREBUILT=ok
check "fetch-prebuilt was not called" "! grep -q '^fetch-prebuilt' '$CALL_LOG'"
check "mix compile ran" "grep -q '^mix compile' '$CALL_LOG'"

echo "== the flight record carries the runner's pid when the guard hands one down =="
PID="$TMP/recordpid"
make_repo "$PID"
: > "$CALL_LOG"
run_engine "$PID" "$TMP/recordpid.out" BP_DEPLOY_RECORD_PID=424242
check "record pid is BP_DEPLOY_RECORD_PID" "grep -q '\"pid\":424242}' '$PID/.deploy-status.json'"

echo "== with scripts/build-guard.sh present, the engine re-execs under it =="
GUARD="$TMP/guarded"
make_repo "$GUARD"
cp -f "$HERE/build-guard.sh" "$GUARD/scripts/"
: > "$CALL_LOG"
# No systemd here (BP_BUILD_SYSTEMD_DIR points nowhere), so the guard takes its
# nice/ionice/log fallback; build-guard.test.sh covers the scope arm.
run_engine "$GUARD" "$TMP/guarded.out" BP_BUILD_SYSTEMD_DIR="$TMP/no-systemd" BP_BUILD_LOG="$TMP/guarded.log" ERLFLAGS_FILE="$TMP/guarded.erlflags"
rc=$?
check "exit 0" "[ '$rc' = 0 ]"
check "the guard ran" "grep -qF '[build-guard]' '$TMP/guarded.out'"
check "the engine's output still reached stdout through the guard" \
  "grep -qF 'Done. Service restarted and answering' '$TMP/guarded.out'"
check "mix ran with one scheduler" "grep -q '^mix compile .*' '$CALL_LOG' && grep -qF '+S 1:1' '$TMP/guarded.erlflags'"

echo "== precompressed static siblings track the checkout (task-cca3c6d48e57097e) =="
# The single-box engine builds the same .gz/.br siblings the slot path does
# (deploy/instance-deploy.sh). Plug.Static serves a sibling WITHOUT checking it
# against its file, so a stale or orphaned one must never survive a deploy.
SIB="$TMP/siblings"
make_repo "$SIB"
ASSETS="$SIB/api/priv/static/assets"
mkdir -p "$ASSETS"
printf 'console.log("bundle %s");\n' "$RANDOM$RANDOM" > "$ASSETS/a.bundle.js"
printf '.x{color:red}\n' > "$ASSETS/b.css"
printf 'stale bytes' | gzip -c > "$ASSETS/a.bundle.js.gz"
touch -t 202001010000 "$ASSETS/a.bundle.js.gz"
printf 'orphan' | gzip -c > "$ASSETS/gone.js.gz"
printf 'wasm' > "$ASSETS/bp-pdrender.wasm.gz"
sibling_ok() { # $1=source $2=enc: the sibling decodes to the source and carries its mtime
  local s="$1.$2"
  [ -f "$s" ] || return 1
  if [ "$2" = gz ]; then gzip -dc "$s" | cmp -s - "$1" || return 1; else brotli -dc "$s" | cmp -s - "$1" || return 1; fi
  [ ! "$s" -nt "$1" ] && [ ! "$s" -ot "$1" ]
}
: > "$CALL_LOG"
run_engine "$SIB" "$TMP/siblings.out"
rc=$?
check "siblings: the deploy succeeds" "[ '$rc' = 0 ]"
check "siblings: a stale .gz is rebuilt to decode to its source" "sibling_ok '$ASSETS/a.bundle.js' gz"
check "siblings: a .css gets a .gz with its source's mtime" "sibling_ok '$ASSETS/b.css' gz"
check "siblings: .br matches its source where brotli exists, else none is written" \
  "if PATH=/usr/bin:/bin command -v brotli >/dev/null 2>&1; then sibling_ok '$ASSETS/a.bundle.js' br; else [ ! -e '$ASSETS/a.bundle.js.br' ]; fi"
check "siblings: an orphan (source gone) is removed" "[ ! -e '$ASSETS/gone.js.gz' ]"
check "siblings: make wasm's own .gz is left alone" "[ \"\$(cat '$ASSETS/bp-pdrender.wasm.gz')\" = 'wasm' ]"
check "siblings: the build runs before the restart" \
  "awk '!s && /static siblings:/{s=NR} /Done. Service restarted/{d=NR} END{exit !(s && d && s < d)}' '$TMP/siblings.out'"
make_repo "$SIB"
run_engine "$SIB" "$TMP/siblings2.out"
check "siblings: a second deploy rebuilds nothing it already has" \
  "grep -q 'static siblings: 0 rebuilt' '$TMP/siblings2.out'"

echo "== a chosen version (DEPLOY_VERSION), through the real self-update.sh on a box without slots =="
# The fake build carries the commit it was built from, the fake service serves
# the build that was in place when it last (re)started, and the fake server
# reports that commit. So "serving" is what ran, never what the checkout holds.
. "$HERE/lib/testdata/chosen-version-fixture.sh"
VFAKE="$TMP/vfake"
make_fakes "$VFAKE"
# Every command that changes something can be the last one a run gets to:
# KILL_BEFORE="<command and arguments, a glob>" stops the whole run (kill -9)
# right before it, KILL_AFTER right after it (sudo only), KILL_NTH at the n-th.
cat > "$VFAKE/.stop" <<'EOF'
if [ -n "${KILL_BEFORE:-}" ] && [[ "${0##*/} $*" == $KILL_BEFORE ]]; then
  echo x >> "$SERVING.n"
  [ "$(wc -l < "$SERVING.n")" -lt "${KILL_NTH:-1}" ] || kill -KILL 0
fi
EOF
fake() { { printf '#!/usr/bin/env bash\n. "%s/.stop"\n' "$VFAKE"; cat; } > "$VFAKE/$1"; }
fake mix <<'EOF'
echo "mix $*" >> "$CALL_LOG"
here="$(git rev-parse --short HEAD)"
# As the real ones: deps.get replaces api/deps, also when it then fails, and the
# build links into it.
[ "$1/${FAKE_FAIL:-}" != deps.get/offline ] || exit 1   # no network: fails before it touches anything
if [ "$1" = deps.get ]; then rm -rf deps; [ "${FAKE_FAIL:-}" = deps.get ] || { mkdir -p deps/x/priv && echo "$here" > deps/x/priv/COMMIT; }; fi
[ "${FAKE_FAIL:-}" != "$1" ] || exit 1
if [ "$1" = compile ]; then mkdir -p "$MIX_BUILD_ROOT/prod/lib/x" && echo "$here" > "$MIX_BUILD_ROOT/prod/COMMIT" && ln -s ../../../../deps/x/priv "$MIX_BUILD_ROOT/prod/lib/x/priv"; fi
exit 0
EOF
# SICK=<short commit>: that build does not start. LIES=<short commit>: it starts,
# and says it is another version. LIMPS=<short commit>: it names itself, with 503.
fake systemctl <<'EOF'
echo "systemctl $*" >> "$CALL_LOG"
case "$*" in
  "is-active barkpark") [ -f "$SERVING" ] ;;
  "restart barkpark")
    grep -o '"phase":"restart","outcome":"[a-z]*"' "$BOX/.deploy-status.json" >> "$CALL_LOG"
    [ -e "$BOX/api/priv/static/assets/a.js.gz" ] && echo "compressed file present at the restart" >> "$CALL_LOG"
    [ -z "${FAKE_RESTART_NOOP:-}" ] || exit 0
    rm -f "$SERVING"; [ "$(cat "$BOX/api/_build/prod/COMMIT")" = "${SICK:-}" ] || cp "$BOX/api/_build/prod/COMMIT" "$SERVING" ;;
esac
EOF
fake sudo <<'EOF'
"$@"; rc=$?
[ -n "${KILL_AFTER:-}" ] && [ "$KILL_AFTER" = "sudo $*" ] && kill -KILL 0
exit $rc
EOF
fake mv <<< 'exec /bin/mv "$@"'
fake sleep <<< 'exit 0'
fake git <<EOF
[ -n "\${FAIL_GIT:-}" ] && [[ "git \$*" == \$FAIL_GIT ]] && { echo "fatal: planted" >&2; exit 1; }
exec "$(command -v git)" "\$@"
EOF
fake df <<'EOF'
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/x 99999999 1 %s 1%% /\n' "${FREE_KB:-90000000}"
EOF
fake curl <<'EOF'
[ -f "$SERVING" ] || exit 7
s="$(cat "$SERVING")"; code="${FAKE_HTTP_CODE:-200}"
[ "$s" = "${LIMPS:-}" ] && code=503
[ "$s" = "${LIES:-}" ] && s=badc0de
case " $* " in *" -o "*) ;; *) [ -n "${SERVED_NONE:-}" ] || printf '{"status":"ok","commit":"%s"}' "$s" ;; esac
case "$*" in *'\n%{http_code}'*) printf '\n%s' "$code" ;; *'%{http_code}'*) printf '%s' "$code" ;; esac
EOF
# The commit compiled into a build, asked of the build itself. ERL_MUTE: it cannot tell.
fake erl <<'EOF'
while [ $# -gt 0 ]; do [ "$1" = -pa ] && { [ -n "${ERL_MUTE:-}" ] || cat "${2%/lib/barkpark/ebin}/COMMIT" 2>/dev/null; exit 0; }; shift; done
EOF
# The optional builds log which commit was serving when they ran.
printf '#!/usr/bin/env bash\necho "make $* serving=$(cat "$SERVING")" >> "$CALL_LOG"\nexit "${FAKE_MAKE_RC:-0}"\n' > "$VFAKE/make"
# FLOCK_FIRST=<script>: this run finds the lock taken, and the holder's whole
# update happens while it waits.
printf '#!/usr/bin/env bash\n[ -z "${FLOCK_FIRST:-}" ] || bash "$FLOCK_FIRST"\nexit 0\n' > "$VFAKE/flock"
printf '#!/usr/bin/env bash\n[ -n "${FAKE_V2_SEALS:-}" ] && echo "$FAKE_V2_SEALS"\n' > "$VFAKE/psql"
chmod +x "$VFAKE"/*

VN=0
place() { # the current scripts, as an operator would copy them in
  mkdir -p "$BOX/scripts/lib"; cp "$HERE/self-update.sh" "$HERE/deploy-rebuild.sh" "$BOX/scripts/"; cp "$HERE/lib/chosen-version.sh" "$BOX/scripts/lib/"
}
make_box() { # a box that serves M1, and an origin that has moved on
  VN=$((VN + 1)); local work="$TMP/v$VN"
  BOX="$work/box"; SERVING="$work/serving"; VOUT="$work/out"; VLOG="$work/calls"
  mkdir -p "$BOX/scripts/lib" "$BOX/api/_build/prod" "$BOX/api/priv/static/assets"
  if [ "${1:-}" = old-scripts ]; then for f in self-update deploy-rebuild; do cp "$HERE/lib/testdata/$f-7cb79b34.sh" "$BOX/scripts/$f.sh"; done; else place; fi
  if [ "${1:-}" = artifact ]; then
    printf '%s\n' 'echo "fetch-prebuilt $*" >> "$CALL_LOG"; h="$(git rev-parse --short HEAD)"; mkdir -p "$2/prod/lib/x"; echo "$h" > "$2/prod/COMMIT"' \
      'ln -s ../../../../deps/x/priv "$2/prod/lib/x/priv"; rm -rf api/deps; mkdir -p api/deps/x/priv; echo "$h" > api/deps/x/priv/COMMIT' > "$BOX/scripts/fetch-prebuilt.sh"
  fi
  echo 'js' > "$BOX/api/priv/static/assets/a.js"
  version_fixture "$BOX" "$work" || bad "chosen version: the git fixture could not be built"
  echo 'DATABASE_URL=postgres://localhost/none' > "$BOX/.env"
  serve "$M1"; : > "$VLOG"
  S2="$(git -C "$DEV" rev-parse --short "$M2")"; R1S="$(git -C "$DEV" rev-parse --short "$R1")"
}
serve() { # the box as an earlier update to $1 left it
  mkdir -p "$BOX/api/_build/prod/lib/x" "$BOX/api/deps/x/priv"; ln -s ../../../../deps/x/priv "$BOX/api/_build/prod/lib/x/priv"
  short "$1" | tee "$BOX/api/_build/prod/COMMIT" "$BOX/api/deps/x/priv/COMMIT" > "$SERVING"
}
short() { git -C "$BOX" rev-parse --short "$1"; }
# The whole box is on $1: checkout, server, build, the deps the build links to,
# nothing kept, and no source newer than the build (that would recompile at boot).
whole() {
  on "$1" && serves "$1" && [ "$(cat "$BOX/api/_build/prod/COMMIT")" = "$(short "$1")" ] && [ "$(cat "$BOX/api/_build/prod/lib/x/priv/COMMIT")" = "$(short "$1")" ] &&
    [ ! -e "$BOX/api/_build/kept" ] && [ -z "$(git -C "$BOX" status --porcelain)" ] && [ -z "$(find "$BOX/api/_build/prod" -type f ! -newer "$BOX/app.txt")" ]
}
update() { # VAR=value… for the run; prints the exit code
  env PATH="$VFAKE:/usr/bin:/bin" BP_DEPLOY_PATH_PREFIX="$VFAKE" CALL_LOG="$VLOG" SERVING="$SERVING" BOX="$BOX" \
    BP_HEALTH_ATTEMPTS=2 BP_HEALTH_SLEEP=0 "$@" perl -e 'setpgrp; exec @ARGV' bash "${ENTRY:-$BOX/scripts/self-update.sh}" > "$VOUT" 2>&1
  echo $?
}
on() { [ "$(git -C "$BOX" rev-parse HEAD)" = "$1" ]; }
serves() { [ "$(cat "$SERVING")" = "$(git -C "$BOX" rev-parse --short "$1")" ]; }
said() { grep -qF -- "$1" "$VOUT"; }
untouched() { on "$1" && serves "$1" && ! grep -qE '^(mix|make)|restart' "$VLOG"; }
installed() { # $1 = commit, $2 = what was asked for: the box, the record and the last lines agree
  whole "$1" && grep -qx "asked=$2" "$BOX/.git/barkpark-chosen-version" && grep -qx "commit=$1" "$BOX/.git/barkpark-chosen-version" &&
    tail -2 "$VOUT" | grep -qF "asked for: $2 ($1)" && tail -1 "$VOUT" | grep -qF "serving:   $(cat "$SERVING")"
}

make_box
rc="$(update DEPLOY_VERSION="$M2")"
check "commit on main, not its tip: installed, and the server serves exactly it" "[ '$rc' = 0 ] && installed '$M2' '$M2'"
check "the answer came before the optional builds, and again at the end" "[ \"\$(grep -cF 'serving:   ' '$VOUT')\" = 2 ] && awk '/serving:   /&&!s{s=NR} /Building Go TUI client/{o=NR} END{exit !(s && o && s < o)}' '$VOUT'"
check "it migrated before the swap, and nothing was rolled back" "grep -q '^mix ecto.migrate' '$VLOG' && ! grep -qiE 'rollback|down' '$VLOG'"
check "the optional builds ran after the restart, with the chosen version already serving" "[ \"\$(grep '^make' '$VLOG')\" = \"make wasm serving=\$(cat '$SERVING')\" ]"
: > "$VLOG"; rc="$(update)"
check "then an update without a choice: on to the tip of main, the optional builds before the restart, no choice claimed" \
  "[ '$rc' = 0 ] && on '$M3' && serves '$M3' && grep -q \"^make wasm serving=\$(git -C '$BOX' rev-parse --short '$M2')\" '$VLOG' && ! grep -qE 'asked for|chosen' '$VOUT' && [ ! -e '$BOX/.git/barkpark-chosen-version' ]"

make_box
printf 'old' > "$BOX/api/priv/static/assets/a.js.gz"; touch -t 202001010000 "$BOX/api/priv/static/assets/a.js.gz"
rc="$(update DEPLOY_VERSION=v1.0.2 FAKE_MAKE_RC=1)"
check "release tag, and an optional build fails: installed all the same" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
check "a compressed file from the old version is gone before the restart" "! grep -q 'present at the restart' '$VLOG' && [ \"\$(gzip -dc '$BOX/api/priv/static/assets/a.js.gz')\" = js ]"

make_box
while IFS='|' read -r asked why; do
  rc="$(update DEPLOY_VERSION="$asked")"
  check "refused with 16, nothing changed: '$asked' ($why)" "[ '$rc' = 16 ] && untouched '$M1' && said '$why' && said 'Nothing was changed.'"
done <<< "$(version_refusals)"
git -C "$DEV" tag v1.0.4 "$H1"; vpush
rc="$(update DEPLOY_VERSION=v1.0.4)"
check "refused with 16: a tag on origin that is on neither, and the checkout does not get the tag" "[ '$rc' = 16 ] && untouched '$M1' && said 'is neither on origin/main nor the tip' && ! git -C '$BOX' rev-parse -q --verify refs/tags/v1.0.4 > /dev/null"
git -C "$BOX" fetch -q origin hotfix/x
rc="$(update DEPLOY_VERSION="$H1")"
check "refused with 16: a commit this checkout knows, on neither main nor a release branch" "[ '$rc' = 16 ] && untouched '$M1' && said 'is neither on origin/main nor the tip'"
git -C "$BOX" remote set-url origin "$TMP/gone.git"
rc="$(update DEPLOY_VERSION="$M2")"
check "refused with 16: origin cannot be read" "[ '$rc' = 16 ] && untouched '$M1' && said 'origin could not be read'"

make_box
rc="$(update DEPLOY_VERSION="$R1")"
check "tip of release/v1.0.1: installed" "[ '$rc' = 0 ] && installed '$R1' '$R1' && said 'from release/v1.0.1'"
git -C "$DEV" checkout -q release/v1.0.1; R2="$(vcommit fix.txt R2)"; vpush
rc="$(update DEPLOY_VERSION="$R2")"
check "the branch's next tip: installed" "[ '$rc' = 0 ] && installed '$R2' '$R2'"
rc="$(update DEPLOY_VERSION="$R1")"
check "a commit that is no longer the tip: refused with 16" "[ '$rc' = 16 ] && on '$R2' && serves '$R2'"
echo edited >> "$BOX/app.txt"
rc="$(update)"
check "ordinary update from a branch version with a local edit: refused with 2, the edit is kept" "[ '$rc' = 2 ] && said 'REFUSED: cannot fast-forward' && grep -q edited '$BOX/app.txt'"
git -C "$BOX" commit -qam local
rc="$(update)"
check "ordinary update from a local commit on top of one: refused with 2" "[ '$rc' = 2 ] && said 'REFUSED: cannot fast-forward'"
git -C "$BOX" reset -q --hard "$R2"; git -C "$DEV" push -q origin --delete release/v1.0.1
rc="$(update)"
check "ordinary update from a branch version, the branch since deleted: on to the tip of main" "[ '$rc' = 0 ] && said 'moving it to origin/main' && on '$M3' && serves '$M3'"

make_box
update DEPLOY_VERSION="$R1" > /dev/null
rc="$(update DEPLOY_VERSION=v1.0.2)"
check "from a branch version to a later chosen commit on main: no extra yes needed" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
rc="$(update DEPLOY_VERSION="$R1")"
check "from main to a branch cut before it: refused with 17" "[ '$rc' = 17 ] && on '$M2' && serves '$M2'"
update DEPLOY_VERSION="$MIG" > /dev/null
rc="$(update DEPLOY_VERSION="$M3")"
check "from a branch version with a migration that main lacks: refused with 17" "[ '$rc' = 17 ] && on '$MIG' && serves '$MIG'"

make_box
update > /dev/null; : > "$VLOG"   # serves M3
rc="$(update DEPLOY_VERSION=v1.0.2)"
check "older than the running version: refused with 17, and the text says no migration is run backwards" "[ '$rc' = 17 ] && untouched '$M3' && said 'none is run backwards'"
rc="$(update DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=yes)"
check "older, with a yes that is not the literal 1: refused with 17" "[ '$rc' = 17 ] && untouched '$M3'"
rc="$(update DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=1 FAKE_V2_SEALS=3)"
check "older with the yes, but it cannot open this box's field seals: refused with 25" "[ '$rc' = 25 ] && untouched '$M3' && said v2_seals_unreadable"
rc="$(update DEPLOY_VERSION=v1.0.2 DEPLOY_VERSION_ALLOW_OLDER=1)"
check "older with the explicit yes: installed and serving, only 'migrate' was run, and the text says so" \
  "[ '$rc' = 0 ] && installed '$M2' v1.0.2 && said 'WARNING: it is older than the running version' && said 'No migration is run backwards.' && [ \"\$(grep '^mix ecto' '$VLOG')\" = 'mix ecto.migrate' ]"

make_box
for arm in "deps.get|1" "compile|1" "ecto.migrate|13"; do
  : > "$VLOG"; rc="$(update DEPLOY_VERSION="$M2" FAKE_FAIL="${arm%|*}")"
  check "'${arm%|*}' fails: exit ${arm#*|}, no restart, and checkout, build, deps and server stay on the running version" \
    "[ '$rc' = '${arm#*|}' ] && whole '$M1' && ! grep -q restart '$VLOG'"
done
rm -f "$SERVING"
rc="$(update DEPLOY_VERSION="$M2")"
check "the service is down: it is started on the chosen version" "[ '$rc' = 0 ] && installed '$M2' '$M2'"

# The way back: the previous version is kept until the chosen one has answered.
back() { said 'the chosen version failed; the previous one is serving again. Database migrations that were run stay applied.' && [ ! -e "$BOX/.git/barkpark-chosen-version" ] && whole "$M1"; }
make_box
rc="$(update DEPLOY_VERSION="$M2" SICK=none)"
check "control: with nothing wrong the same run installs it and keeps nothing" "[ '$rc' = 0 ] && installed '$M2' '$M2'"
make_box
rc="$(update DEPLOY_VERSION="$M2" SICK="$S2")"
check "the new version does not start: exit 19, and the previous one serves again, whole" "[ '$rc' = 19 ] && back"
check "its compressed files are made for it again" "[ \"\$(gzip -dc '$BOX/api/priv/static/assets/a.js.gz')\" = js ]"
rc="$(update DEPLOY_VERSION="$M2")"
check "and the same choice can be tried again" "[ '$rc' = 0 ] && installed '$M2' '$M2'"
make_box
rc="$(update DEPLOY_VERSION="$M2" LIES="$S2")"
check "the new version answers as another one: exit 19, the previous one serves again, and both answers are printed" "[ '$rc' = 19 ] && back && said 'serving:   badc0de' && said \"serving:   \$(short '$M1')\""
make_box
rc="$(update DEPLOY_VERSION="$M2" FAKE_RESTART_NOOP=1)"
check "the old version still answers after the restart: exit 19, checkout and build go back to it" "[ '$rc' = 19 ] && back"
make_box
rc="$(update DEPLOY_VERSION="$M2" FAKE_HTTP_CODE=503)"
check "neither version turns healthy: exit 15, the previous one is back in place, and the text says it does not serve" "[ '$rc' = 15 ] && on '$M1' && [ \"\$(cat '$BOX/api/_build/prod/COMMIT')\" = \"\$(short '$M1')\" ] && said 'does not serve as it should either'"
cp -Rp "$BOX" "$BOX.down"; : > "$VLOG"
rc="$(update DEPLOY_VERSION="$M2")"
check "and the next run does not try the previous one again: one restart, for its own version" "[ '$rc' = 0 ] && installed '$M2' '$M2' && said 'going on without trying it again' && [ \"\$(grep -c 'systemctl restart barkpark' '$VLOG')\" = 1 ]"
rm -rf "$BOX"; mv "$BOX.down" "$BOX"
rc="$(update)"; check "nor does an ordinary update" "[ '$rc' = 0 ] && whole '$M3' && said 'going on without trying it again'"
make_box; rm -rf "$BOX/api/_build/prod" "$SERVING"
rc="$(update DEPLOY_VERSION="$M2" SICK="$S2")"
check "no previous build on the box: a note before, exit 15 after, and no claim that something was put back" "[ '$rc' = 15 ] && said 'NOTE: there is no current build to keep' && said 'there is no previous build to put back' && ! said 'serving again'"

make_box
rc="$(update DEPLOY_VERSION="$M2" FREE_KB=500000)"
check "too little disk: refused with 20 before anything changed, and the text gives both sizes" "[ '$rc' = 20 ] && untouched '$M1' && whole '$M1' && said '488 MB of disk is free' && said 'Free some space' && said 'Nothing was changed.'"
rc="$(update DEPLOY_VERSION="$M2" FREE_KB=unknown)"
check "free disk cannot be read: refused with 20" "[ '$rc' = 20 ] && untouched '$M1'"
rc="$(update FREE_KB=500000)"
check "an update without a choice does not ask about disk" "[ '$rc' = 0 ] && on '$M3' && serves '$M3'"

# What a run may leave: the record a runner reads, and the exit code of a checkout git refuses.
make_box; : > "$VLOG"
update DEPLOY_VERSION="$M2" > /dev/null
check "the record says 'running' at the restart, and 'applied' only once the version has answered" "grep -q '^\"phase\":\"restart\",\"outcome\":\"running\"' '$VLOG' && ! grep -q '\"applied\"' '$VLOG' && grep -q '\"phase\":\"restart\",\"outcome\":\"applied\"' '$BOX/.deploy-status.json'"
make_box
update DEPLOY_VERSION="$M2" SICK="$S2" > /dev/null
check "after a failed version it says 'unverified'" "grep -q '\"phase\":\"restart\",\"outcome\":\"unverified\"' '$BOX/.deploy-status.json'"
make_box; : > "$VLOG"
rc="$(update DEPLOY_VERSION="$M2" FAIL_GIT="git * reset --hard $M2")"
check "git cannot move the checkout: exit 11 as on a slot box, and nothing is left behind" "[ '$rc' = 11 ] && untouched '$M1' && whole '$M1'"
rm "$BOX/scripts/lib/chosen-version.sh"
rc="$(update DEPLOY_VERSION="$M2")"
check "the rules file is missing: exit 16, and the text names it" "[ '$rc' = 16 ] && said 'has no scripts/lib/chosen-version.sh' && on '$M1' && serves '$M1'"

make_box artifact
rc="$(update DEPLOY_VERSION="$M2" SICK="$S2")"
check "a build that CI made, and it does not start: the previous build and deps come back" "[ '$rc' = 19 ] && back && grep -q '^fetch-prebuilt --into api/_build_next $M2' '$VLOG'"
rc="$(update DEPLOY_VERSION="$M2")"
check "a build that CI made: installed without a compile" "[ '$rc' = 0 ] && installed '$M2' '$M2' && ! grep -q '^mix compile' '$VLOG'"

# The build on disk is not the one that serves: an ordinary update was cut off
# between its swap and its restart.
make_box
git -C "$BOX" fetch -q origin; git -C "$BOX" reset -q --hard "$M2"; short "$M2" | tee "$BOX/api/_build/prod/COMMIT" > "$BOX/api/deps/x/priv/COMMIT"
rc="$(update DEPLOY_VERSION="$M3" FAKE_FAIL=compile)"
check "the build on disk is another than the one that serves: sources, deps and build stay together" "[ '$rc' = 1 ] && on '$M2' && [ \"\$(cat '$BOX/api/_build/prod/COMMIT')\" = \"\$(short '$M2')\" ] && [ \"\$(cat '$BOX/api/deps/x/priv/COMMIT')\" = \"\$(short '$M2')\" ]"
make_box; touch -t 202001010000 "$BOX/api/_build/prod/COMMIT"
rc="$(update DEPLOY_VERSION="$M2" FAKE_FAIL=compile ERL_MUTE=1)"
check "a build that cannot say what it was made from is not passed off as fresh" "[ '$rc' = 1 ] && on '$M1' && [ '$BOX/app.txt' -nt '$BOX/api/_build/prod/COMMIT' ]"
make_box
update DEPLOY_VERSION="$M2" SICK="$S2" > /dev/null
check "a build that matches is newer than its deps too" "[ ! '$BOX/api/deps/x/priv/COMMIT' -nt '$BOX/api/_build/prod/COMMIT' ]"

# EVERY POINT WHERE A RUN CAN BE CUT OFF (kill -9), and then each kind of next
# run: a choice that fails, an ordinary update, and an ordinary update that fails
# itself, followed by a choice that fails. M1 is the version that works.
save() { rm -rf "$BOX.cut"; cp -Rp "$BOX" "$BOX.cut"; rm -f "$SERVING.cut"; [ ! -f "$SERVING" ] || cp "$SERVING" "$SERVING.cut"; }
again() { rm -rf "$BOX"; cp -Rp "$BOX.cut" "$BOX"; rm -f "$SERVING"; [ ! -f "$SERVING.cut" ] || cp "$SERVING.cut" "$SERVING"; }
RESTART='sudo systemctl restart barkpark'
while IFS='|' read -r at how point; do
  make_box
  eval "how=\"$how\" at=\"$at\""
  case "$how" in LIMPS*) still="$how" ;; *) still=X=x ;; esac   # a version that limps goes on limping
  # shellcheck disable=SC2086
  rc="$(update DEPLOY_VERSION="$R1" $how KILL_BEFORE="$at" 2> /dev/null)"
  check "cut off $point: no result is claimed" "[ '$rc' = 137 ] && ! said 'serving again' && [ ! -e '$BOX/.git/barkpark-chosen-version' ]"
  save
  rc="$(update DEPLOY_VERSION="$R1" SICK="$R1S" "$still")"
  check "  then a choice that fails: 19, and M1 is whole and serves" "[ '$rc' = 19 ] && back"
  again; rc="$(update "$still")"
  check "  or an ordinary update: the newest main is whole and serves" "[ '$rc' = 0 ] && whole '$M3'"
  again; rc="$(update FAKE_FAIL=deps.get "$still")"
  check "  or an ordinary update that fails: M1 serves, and its build is on disk" "[ '$rc' = 1 ] && serves '$M1' && [ \"\$(cat '$BOX/api/_build/prod/COMMIT')\" = \"\$(short '$M1')\" ]"
  rc="$(update DEPLOY_VERSION="$R1" SICK="$R1S" "$still")"
  check "    and then a choice that fails: 19, and M1 is whole and serves" "[ '$rc' = 19 ] && back"
done <<'POINTS'
mv api/_build/kept.part api/_build/kept||before the previous version is kept
git * reset --hard $R1||before the checkout moves
git * fetch origin --tags*||after the checkout moved, before the status file
mix deps.get||before the new deps
mix compile||before the compile
mix ecto.migrate||before the migration
mv api/_build/prod api/_build/kept/prod||before the first move of the swap
mv api/_build_next/prod api/_build/prod||between the two moves of the swap
mv -f api/_build/kept/state.tmp api/_build/kept/state||after the swap
$RESTART||before the restart
sleep 0|LIMPS=$R1S|while the new version answers 503 and names itself
git * reset --hard $M1|SICK=$R1S|before the old checkout is put back
mv api/_build/kept/prod api/_build/prod|SICK=$R1S|before the old build is put back
mv api/_build/kept/deps api/deps|SICK=$R1S|before the old deps are put back
$RESTART|SICK=$R1S KILL_NTH=2|before the old version is started
POINTS

make_box
rc="$(update DEPLOY_VERSION="$R1" KILL_AFTER="$RESTART" 2> /dev/null)"; save; : > "$VLOG"
rc="$(update DEPLOY_VERSION="$R1")"
check "cut off by the restart itself, and the version serves: the same choice is confirmed, not built again" "[ '$rc' = 0 ] && installed '$R1' '$R1' && ! grep -qE '^mix|restart' '$VLOG' && said 'an earlier run was cut off after its version'"
again; rc="$(update)"
check "  or an ordinary update: on to the newest main" "[ '$rc' = 0 ] && whole '$M3'"
make_box
update DEPLOY_VERSION="$R1" SICK="$R1S" KILL_BEFORE="mv api/_build/kept/deps api/deps" > /dev/null 2>&1
rc="$(update FAKE_FAIL=offline)"
check "cut off before the old deps are put back, then an ordinary update without network: M1 serves, and its deps are back" "[ '$rc' = 1 ] && serves '$M1' && [ \"\$(cat '$BOX/api/_build/prod/lib/x/priv/COMMIT')\" = \"\$(short '$M1')\" ]"
make_box
update DEPLOY_VERSION="$R1" LIMPS="$R1S" KILL_BEFORE="$RESTART" KILL_NTH=2 > /dev/null 2>&1
rc="$(update DEPLOY_VERSION=v9.9.8)"
check "cut off while putting back, and the failed version answers after all: it is still put back, the files are the old ones" "[ '$rc' = 16 ] && whole '$M1'"
make_box
update DEPLOY_VERSION="$R1" KILL_BEFORE="mv api/_build_next/prod api/_build/prod" > /dev/null 2>&1
rc="$(update FAIL_GIT="git fetch origin --prune")"
check "cut off between the moves, then an ordinary update that cannot reach origin: the box is whole all the same" "[ '$rc' != 0 ] && whole '$M1'"
make_box
update DEPLOY_VERSION="$M3" KILL_BEFORE="mix compile" > /dev/null 2>&1
rc="$(update)"
check "the newest main chosen and cut off, then an ordinary update: the newest main is whole and serves" "[ '$rc' = 0 ] && whole '$M3'"
make_box
update DEPLOY_VERSION="$M1" KILL_BEFORE="mv api/_build_next/prod api/_build/prod" > /dev/null 2>&1
rc="$(update DEPLOY_VERSION="$R1" SICK="$R1S")"
check "the running version chosen again, cut off between the moves, then a choice that fails: M1 is whole and serves" "[ '$rc' = 19 ] && back"
make_box
update DEPLOY_VERSION="$M3" KILL_BEFORE="git * fetch origin --tags*" > /dev/null 2>&1; rm -f "$SERVING"
rc="$(update DEPLOY_VERSION=v1.0.2)"
check "cut off before the build, and the machine restarted: judged by the version that is installed, not by the checkout" "[ '$rc' = 0 ] && installed '$M2' v1.0.2"
make_box
update DEPLOY_VERSION="$R1" SICK="$R1S" KILL_BEFORE="mv api/_build/kept/deps api/deps" > /dev/null 2>&1
rc="$(update DEPLOY_VERSION=nope)"; check "cut off, then a choice that cannot be read: refused, nothing touched" "[ '$rc' = 16 ] && [ -d '$BOX/api/_build/kept/deps' ]"
rc="$(update DEPLOY_VERSION=v9.9.8)"; check "then a choice origin does not have: refused, but the box is first made whole" "[ '$rc' = 16 ] && whole '$M1'"
make_box
update DEPLOY_VERSION="$R1" KILL_BEFORE="$RESTART" > /dev/null 2>&1; git -C "$BOX" fetch -q origin; git -C "$BOX" reset -q --hard "$M3"
rc="$(ENTRY="$BOX/scripts/deploy-rebuild.sh" update)"
check "cut off, then someone moved the checkout and rebuilt by hand: that commit is built, from a whole box" "[ '$rc' = 0 ] && said 'putting back the version it started from' && whole '$M3'"

# A box from before all this, with the scripts copied in by hand.
make_box old-scripts; place
rc="$(update DEPLOY_VERSION="$M2")"
check "old box, scripts copied in: installed, with a note that its own scripts are back" "[ '$rc' = 0 ] && installed '$M2' '$M2' && said 'NOTE: that version' && ! grep -q DEPLOY_VERSION '$BOX/scripts/self-update.sh'"
rc="$(update)"; check "  and its own scripts then update it" "[ '$rc' = 0 ] && serves '$M3' && on '$M3'"
make_box old-scripts; place
rc="$(update DEPLOY_VERSION="$M2" SICK="$S2")"
check "old box, scripts copied in, the version does not start: 19, and M1 is whole and serves" "[ '$rc' = 19 ] && back && said 'NOTE: the previous version'"
make_box old-scripts; place
rc="$(update DEPLOY_VERSION="$H1")"
git -C "$BOX" checkout -q -- scripts; rm "$BOX/scripts/lib/chosen-version.sh"
check "old box, scripts copied in, the choice is refused: the documented clean-up leaves it as it was" "[ '$rc' = 16 ] && whole '$M1'"
rc="$(update)"; check "  and its own scripts then update it" "[ '$rc' = 0 ] && serves '$M3' && on '$M3'"
make_box old-scripts; place
update DEPLOY_VERSION="$M2" KILL_BEFORE="$RESTART" > /dev/null 2>&1
rc="$(update)"; check "old box, cut off, then updated by its own scripts, which do not know what was kept" "[ '$rc' = 0 ] && serves '$M3' && on '$M3' && [ -d '$BOX/api/_build/kept' ]"
place; rc="$(update DEPLOY_VERSION="$M3")"
check "  then a choice: what was kept is history, and is not put back" "[ '$rc' = 0 ] && said 'a later update has replaced it' && installed '$M3' '$M3'"

make_box
printf 'env -u FLOCK_FIRST DEPLOY_VERSION=%s bash "%s" > "%s" 2>&1\n' "$M2" "$BOX/scripts/self-update.sh" "$TMP/first.out" > "$TMP/first.sh"
rc="$(update DEPLOY_VERSION="$M3" FLOCK_FIRST="$TMP/first.sh")"
check "two at once, the second newer: each installs its own choice, in order" "[ '$rc' = 0 ] && grep -qF 'asked for: $M2' '$TMP/first.out' && tail -1 '$TMP/first.out' | grep -qF \"\$(git -C '$BOX' rev-parse --short '$M2')\" && installed '$M3' '$M3'"
make_box
printf 'env -u FLOCK_FIRST DEPLOY_VERSION=%s bash "%s" > "%s" 2>&1\n' "$M3" "$BOX/scripts/self-update.sh" "$TMP/first.out" > "$TMP/first.sh"
rc="$(update DEPLOY_VERSION=v1.0.2 FLOCK_FIRST="$TMP/first.sh")"
check "two at once, the second older than what the first installed: refused with 17, the first one stands" "[ '$rc' = 17 ] && on '$M3' && serves '$M3'"

# A version from before this feature, with the three scripts put in place by hand.
make_box
git -C "$DEV" checkout -q main; git -C "$DEV" rm -q scripts/lib/chosen-version.sh; PRE="$(vcommit scripts/self-update.sh 'before chosen versions')"; vpush
rc="$(update DEPLOY_VERSION="$PRE")"
check "a version whose scripts do not know the choice: installed, with a note" "[ '$rc' = 0 ] && on '$PRE' && serves '$PRE' && said 'NOTE: that version'"
PRE2="$(vcommit app.txt PRE2)"; vpush
mkdir -p "$BOX/scripts/lib"; cp "$HERE/self-update.sh" "$BOX/scripts/"; cp "$HERE/lib/chosen-version.sh" "$BOX/scripts/lib/"
rc="$(update DEPLOY_VERSION="$PRE2" SICK="$(git -C "$DEV" rev-parse --short "$PRE2")")"
check "from there, with the scripts put in place by hand, and it does not start: exit 19, the previous version whole, with a note" "[ '$rc' = 19 ] && whole '$PRE' && said 'NOTE: the previous version'"
mkdir -p "$BOX/scripts/lib"; cp "$HERE/self-update.sh" "$BOX/scripts/"; cp "$HERE/lib/chosen-version.sh" "$BOX/scripts/lib/"
rc="$(update DEPLOY_VERSION="$PRE2")"
check "from there, with the scripts put in place by hand: installed, and no file is left behind" "[ '$rc' = 0 ] && on '$PRE2' && serves '$PRE2' && [ -z \"\$(git -C '$BOX' status --porcelain)\" ]"

make_box
cp "$HERE/build-guard.sh" "$BOX/scripts/"
rc="$(update DEPLOY_VERSION="$M2" BP_BUILD_SYSTEMD_DIR="$TMP/no-systemd" BP_BUILD_LOG="$TMP/vguard.log")"
check "under build-guard.sh the choice and the result pass through" "[ '$rc' = 0 ] && said '[build-guard]' && on '$M2' && serves '$M2' && said 'asked for: $M2'"
rc="$(update DEPLOY_VERSION="$M1" BP_BUILD_SYSTEMD_DIR="$TMP/no-systemd" BP_BUILD_LOG="$TMP/vguard.log")"
check "under build-guard.sh a refusal keeps its exit code" "[ '$rc' = 17 ] && on '$M2' && serves '$M2'"

harness_finish "deploy-rebuild.test.sh"
