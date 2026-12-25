#!/usr/bin/env bash
# What the "Barkpark in CI" action refuses, and that its keys are masked.
# Starts nothing and needs no network. Run: bash .github/actions/barkpark/barkpark.test.sh
# shellcheck disable=SC1090,SC2016,SC2329
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/barkpark.sh"
ACTION="$(dirname "$SCRIPT")/action.yml"
RUNNER_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/barkpark-test.XXXXXX")"
export RUNNER_TEMP GITHUB_OUTPUT="$RUNNER_TEMP/output"
trap 'rm -r "$RUNNER_TEMP"' EXIT
ran=0 bad=0

result() { # OK? NAME
  ran=$((ran + 1))
  if [ "$1" = yes ]; then echo "ok   $2"; else echo "FAIL $2"; bad=$((bad + 1)); fi
}
call() { ( source "$SCRIPT"; "$@" ) 2>&1; }
refuses() { # NAME WORDS COMMAND...: it must stop, and for this reason
  local name="$1" words="$2" said ok=no; shift 2
  if ! said="$("$@")" && [[ "$said" == *"$words"* ]]; then ok=yes; fi
  result "$ok" "refuses $name"
}
allows() { local name="$1" ok=no; shift; if "$@" > /dev/null; then ok=yes; fi; result "$ok" "allows $name"; }
step() { env RUNNER_KIND="$1" BARKPARK_PORT="$2" COMMIT="$3" bash "$SCRIPT" "$4" 2>&1; }

# The two steps themselves. Their own machine check comes first, so on a machine
# that is not GitHub's nothing after it runs.
for name in find start; do
  refuses "a self-hosted runner in '$name'" "this one is 'self-hosted'" step self-hosted 4000 "" "$name"
  refuses "an unnamed runner in '$name'" "this one is 'unknown'" step "" 4000 "" "$name"
  if [ "$(uname -sm)" = "Linux x86_64" ]; then
    refuses "a bad port in '$name'" "port must be" step github-hosted 4000@example.com "" "$name"
  else
    refuses "this machine in '$name'" "only runs on Linux x86_64" step github-hosted 4000 "" "$name"
  fi
done
# The kind is what the runner says, never a variable the caller can set.
kinds="$(grep -c 'RUNNER_KIND: \${{ runner.environment }}' "$ACTION")"
result "$([ "$kinds" = 2 ] && echo yes)" "both steps are told the runner's own kind"

# On other machines the steps stop at the first check, so the later ones are counted.
calls() { result "$([ "$(grep -cF "  $2" "$SCRIPT")" = "$1" ] && echo yes)" "'$2' is called $1 time(s)"; }
calls 2 'check_port "$BARKPARK_PORT"'
calls 1 'check_commit "$sha"'
calls 1 'check_local_only "$RUN/runtime.exs"'
calls 1 'check_local_only "$SRC/api/config/runtime.exs"'
calls 1 'make_keys'
calls 1 'check_sum "$RUN/build.tar.zst" "$(curl '

allows "GitHub's own Linux" call check_runner github-hosted "Linux x86_64"
refuses "ARM" "only runs on Linux x86_64" call check_runner github-hosted "Linux aarch64"

for port in 1024 4000 65535; do allows "port $port" call check_port "$port"; done
for port in "" 80 0400 65536 55432 4000@example.com "4000 " $'4000\nurl=http://example.com'; do
  refuses "port '${port//$'\n'/ }'" "port must be" call check_port "$port"
done

full=10531811b22cd729c7219d40126fc5f132bd9efa
allows "a full SHA" call check_commit "$full"
for commit in main 10531811 "${full}0" "../$full" "$full"$'\nx'; do
  refuses "commit '${commit//$'\n'/ }'" "full commit SHA" call check_commit "$commit"
done

echo 'case System.get_env("BARKPARK_HTTP_IP") do' > "$RUNNER_TEMP/new.exs"
echo 'ip: {0, 0, 0, 0, 0, 0, 0, 0}' > "$RUNNER_TEMP/old.exs"
allows "a commit that can listen on 127.0.0.1 only" call check_local_only "$RUNNER_TEMP/new.exs"
refuses "a commit that listens on every address" "too old" call check_local_only "$RUNNER_TEMP/old.exs"
refuses "a commit without the file" "too old" call check_local_only "$RUNNER_TEMP/none.exs"

for make in "new_key" "secret 32" "secret 64"; do
  # shellcheck disable=SC2086
  value="$( ( source "$SCRIPT"; $make ) 2> "$RUNNER_TEMP/log")"
  ok=no
  if [ "${#value}" -ge 40 ] && [ "$(cat "$RUNNER_TEMP/log")" = "::add-mask::$value" ]; then ok=yes; fi
  result "$ok" "'$make' is masked before it is used"
done

# The values the server and the caller get, not only the helpers above.
made="$( ( source "$SCRIPT"; make_keys; env ) 2> "$RUNNER_TEMP/log")"
for name in EDITOR_KEY PUBLISHER_KEY BARKPARK_SEED_ADMIN_TOKEN SECRET_KEY_BASE BARKPARK_CLOAK_KEY \
  BARKPARK_KEK PREVIEW_JWT_SECRET BARKPARK_RELEASE_CAPTURE_HMAC_SECRET; do
  value="$(sed -n "s/^$name=//p" <<<"$made")"
  ok=no
  if [ "${#value}" -ge 40 ] && grep -qxF "::add-mask::$value" "$RUNNER_TEMP/log"; then ok=yes; fi
  result "$ok" "$name is masked"
done

echo build > "$RUNNER_TEMP/build"
sum="$(sha256sum < "$RUNNER_TEMP/build")"; sum="${sum%% *}"
allows "a build that matches its checksum" call check_sum "$RUNNER_TEMP/build" "$sum"
refuses "a changed build" "does not match" call check_sum "$RUNNER_TEMP/build" "${full}${full:0:24}"
refuses "a build without a checksum" "does not match" call check_sum "$RUNNER_TEMP/build" ""

# action.yml caches barkpark-src when the job passes, so what Barkpark writes
# during the job must not land there: uploads, exports and Indx search state.
# 'start' runs here with stand-ins for the build, Postgres and the network. The
# stand-in for Barkpark picks its folders the way Barkpark does: the setting,
# or else a folder under api.
mkdir "$RUNNER_TEMP/bin"
cat > "$RUNNER_TEMP/bin/mix" <<'END'
#!/bin/sh
put() { mkdir -p "$2" && echo made-up > "$2/$1.$$"; }
put upload "${BARKPARK_MEDIA_DIR:-$PWD/uploads}"
put export "${BARKPARK_BUNDLE_SPILL_DIR:-$PWD/tmp/bundle-spill}"
put search "${BARKPARK_INDX_STATE_DIR:-$PWD/priv/indx_state}"
END
printf '#!/bin/sh\nexec "$@"\n' > "$RUNNER_TEMP/bin/setsid"
printf '#!/bin/sh\necho 200\n' > "$RUNNER_TEMP/bin/curl"
chmod +x "$RUNNER_TEMP"/bin/*
start_with_stand_ins() {
  check_runner() { :; }
  get_build() { mkdir -p "$SRC/api/config"; echo BARKPARK_HTTP_IP > "$SRC/api/config/runtime.exs"; }
  start_postgres() { :; }
  start && wait
}
export SHA="$full" READY_MADE=yes STARTED=0 BARKPARK_PORT=4000 RUNNER_KIND=github-hosted
PATH="$RUNNER_TEMP/bin:$PATH" allows "a start with stand-ins" call start_with_stand_ins
written() { find "$RUNNER_TEMP/$1" -name "$2.*" | grep -c .; }
for kind in upload export search; do # once from the seed, once from the server
  result "$([ "$(written barkpark-src "$kind")" = 0 ] && echo yes)" "$kind files stay out of the cached folder"
  result "$([ "$(written barkpark-run "$kind")" = 2 ] && echo yes)" "$kind files land in the job's own folder"
done

# Everything from another repository is locked to a full SHA.
uses="$(grep -E '^ *(- )?uses:' "$ACTION")"
loose="$(grep -vE '@[0-9a-f]{40}( |$)' <<<"$uses")"
result "$([ -n "$uses" ] && [ -z "$loose" ] && echo yes)" "every action used is locked to a full SHA"

echo "$ran checks, $bad failed"
[ "$bad" = 0 ] && [ "$ran" -ge 30 ]
