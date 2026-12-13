#!/usr/bin/env bash
# compose-smoke-dispatch.test.sh — the dispatcher must be able to FIRE on
# everything the gate actually measures.
#
#   bash scripts/compose-smoke-dispatch.test.sh      (exit 0 = all green)
#
# THE DEFECT THIS PINS. compose-smoke.yml's `changes` job decides smoke=true|false
# from a hand-written `grep -qE` over the changed-file set. That predicate was
# anchored to the repo root plus `^api/`. But the job it gates runs
# scripts/compose-smoke.sh, which runs env-census over BOTH runtime roots —
# `--root api` AND `--root cloud` — and env-census's ROOTS["cloud"] covers
# cloud/config/runtime.exs, cloud/lib and cloud/docker-compose.yml.
#
# So the gate censused cloud/ and NO cloud/ change could trigger it. The RED it
# produces by hand was a red CI could never produce: a gate counted as present
# while blind to its own subject.
#
# WHY THE PREDICATE IS EXTRACTED, NOT COPIED. A copy here would keep passing
# after someone re-narrows the filter in the workflow — the exact regression
# this file exists to stop. The `grep -qE '…'` pattern is lifted out of
# compose-smoke.yml at run time and executed against synthetic path sets. If the
# extraction fails, that is a FAILURE, never a skip.
#
# WHAT IT DOES NOT CLAIM. It says nothing about whether the census is CORRECT —
# env-census has its own proof. It says only that a change to a file the census
# reads can reach the census.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
WF="${COMPOSE_SMOKE_WF:-$ROOT/.github/workflows/lane-gates.yml}"  # Compose smoke's host since PR F
CENSUS="${COMPOSE_SMOKE_CENSUS:-$ROOT/scripts/env-census.py}"

pass=0; fail=0
check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %-58s (%s)\n' "$1" "$3"
  else fail=$((fail+1)); printf 'FAIL %-58s want %s got %s\n' "$1" "$2" "$3"; fi
}

[ -r "$WF" ] || { echo "FAIL: cannot read $WF" >&2; exit 2; }

# ── extract the dispatcher predicate ────────────────────────────────────────
# The line is:  if printf '%s\n' "$changed" | grep -qE '<PATTERN>'; then
PATTERN="$(sed -n "s/.*grep -qE '\(.*\)'; then/\1/p" "$WF" | head -1)"
if [ -z "$PATTERN" ]; then
  echo "FAIL: could not extract the dispatcher predicate from $WF." >&2
  echo "      The gate's shape changed. Update this harness in the same commit —" >&2
  echo "      do NOT let it degrade to a skip, which would green a gate nothing measured." >&2
  exit 2
fi
echo "extracted predicate: $PATTERN"
echo ""

# NON-VACUITY on the extraction itself: the pattern must be a real alternation,
# not an empty string that matches everything (or nothing).
check "predicate is non-empty"            1 "$([ -n "$PATTERN" ] && echo 1 || echo 0)"
check "predicate anchors at least once"   1 "$(printf '%s' "$PATTERN" | grep -c '\^' | awk '{print ($1>0)?1:0}')"

dispatch() { # dispatch <path> -> true|false, exactly as the workflow decides
  if printf '%s\n' "$1" | grep -qE "$PATTERN"; then echo true; else echo false; fi
}

echo "== 1. the api root — the half that always worked =="
check "api/config/runtime.exs triggers"        true  "$(dispatch 'api/config/runtime.exs')"
check "api/lib/barkpark/accounts.ex triggers"  true  "$(dispatch 'api/lib/barkpark/accounts.ex')"
check "docker-compose.yml triggers"            true  "$(dispatch 'docker-compose.yml')"
check "scripts/env-census.py triggers"         true  "$(dispatch 'scripts/env-census.py')"
# VERSION is a BUILD INPUT (api/Dockerfile COPYs it; Barkpark.BuildInfo reads it
# at compile time), so a PR that edits only it must still run this gate.
check "VERSION triggers"                       true  "$(dispatch 'VERSION')"
# The scripts s5 and s7 run (CA06): a PR that edits only one of them must
# still reach this gate. The near-miss names prove the match is exact.
check "scripts/self-host-guide-timed.sh triggers"        true  "$(dispatch 'scripts/self-host-guide-timed.sh')"
check "scripts/studio-guide-screenshot.mjs triggers"     true  "$(dispatch 'scripts/studio-guide-screenshot.mjs')"
check "scripts/studio-guide-screenshot.test.mjs triggers" true "$(dispatch 'scripts/studio-guide-screenshot.test.mjs')"
check "scripts/studio-guide-screenshot-old.mjs does NOT" false "$(dispatch 'scripts/studio-guide-screenshot-old.mjs')"
check "x/scripts/self-host-guide-timed.sh does NOT (anchored)" false "$(dispatch 'x/scripts/self-host-guide-timed.sh')"
# s8 runs clean-profile-schemas.sh, which calls the .py (plan v2 step 2.5).
# Its test harness is a shell-harness leg, not this gate's subject.
check "scripts/clean-profile-schemas.sh triggers"        true  "$(dispatch 'scripts/clean-profile-schemas.sh')"
check "scripts/clean-profile-schemas.py triggers"        true  "$(dispatch 'scripts/clean-profile-schemas.py')"
check "scripts/clean-profile-schemas.test.sh does NOT"   false "$(dispatch 'scripts/clean-profile-schemas.test.sh')"
check "scripts/clean-profile-schemas.shx does NOT"       false "$(dispatch 'scripts/clean-profile-schemas.shx')"
check "x/scripts/clean-profile-schemas.sh does NOT (anchored)" false "$(dispatch 'x/scripts/clean-profile-schemas.sh')"

echo ""
echo "== 2. the cloud root — THE DEFECT. Every one of these is a file the =="
echo "==    census reads, via ROOTS[\"cloud\"] in scripts/env-census.py.    =="
# These four paths are not a guess: they are ROOTS["cloud"]'s sources + compose.
check "cloud/config/runtime.exs triggers"      true  "$(dispatch 'cloud/config/runtime.exs')"
check "cloud/lib/barkpark_cloud/github.ex triggers" true "$(dispatch 'cloud/lib/barkpark_cloud/github.ex')"
check "cloud/docker-compose.yml triggers"      true  "$(dispatch 'cloud/docker-compose.yml')"

echo ""
echo "== 3. NON-VACUITY — the predicate must still say NO to something =="
# Without these, a predicate widened to `.` would pass every case above.
check "docs/ops/PROD_OPS.md does NOT trigger"  false "$(dispatch 'docs/ops/PROD_OPS.md')"
check "js/packages/core/src/x.ts does NOT"     false "$(dispatch 'js/packages/core/src/x.ts')"
check "internal/cli/root.go does NOT"          false "$(dispatch 'internal/cli/root.go')"
# A path that merely CONTAINS an alternative must not match — anchoring proof.
check "vendor/api/x.ex does NOT (anchored)"    false "$(dispatch 'vendor/api/x.ex')"
check "x/docker-compose.yml does NOT (anchored)" false "$(dispatch 'x/docker-compose.yml')"

echo ""
echo "== 4. the trigger set covers the census's OWN declared roots =="
# Re-derive the subject from env-census.py rather than remembering it, so this
# check follows the script if someone adds a third root.
if [ -r "$CENSUS" ]; then
  roots="$(sed -n 's/^    ap.add_argument("--root", choices=\[\(.*\)\], default.*/\1/p' "$CENSUS" | tr -d '"' | tr ',' ' ')"
  check "env-census declares its roots"        1 "$([ -n "$roots" ] && echo 1 || echo 0)"
  for r in $roots; do
    [ "$r" = "both" ] && continue
    # every root name must appear as a triggerable prefix
    got="$(dispatch "$r/config/runtime.exs")"
    check "root '$r' is reachable by the dispatcher" true "$got"
  done
else
  check "env-census.py is readable"            1 0
fi

echo ""
echo "== 5. the PR scope: the image build runs on a PR only for the image/stack surface =="
# The predicate above is the gate's SUBJECT (main runs it whole). A pull request
# narrows it with IMAGE_SURFACE_ERE; extracted the same way, never copied.
SURFACE="$(sed -n "s/^ *IMAGE_SURFACE_ERE='\(.*\)'$/\1/p" "$WF" | head -1)"
check "the PR image-surface predicate is extractable" 1 "$([ -n "$SURFACE" ] && echo 1 || echo 0)"
pr_dispatch() { # pr_dispatch <path> -> true|false, as the dispatcher decides on a pull_request
  if [ "$(dispatch "$1")" = true ] && [ -n "$SURFACE" ] && grep -Eq -- "$SURFACE" <<<"$1"; then echo true; else echo false; fi
}
check "PR: api/Dockerfile builds the image"          true  "$(pr_dispatch 'api/Dockerfile')"
check "PR: api/config/runtime.exs builds the image"  true  "$(pr_dispatch 'api/config/runtime.exs')"
check "PR: api/mix.lock builds the image"            true  "$(pr_dispatch 'api/mix.lock')"
check "PR: docker-compose.yml builds the image"      true  "$(pr_dispatch 'docker-compose.yml')"
check "PR: VERSION builds the image"                 true  "$(pr_dispatch 'VERSION')"
check "PR: cloud/config/runtime.exs builds the image" true "$(pr_dispatch 'cloud/config/runtime.exs')"
check "PR: the workflow itself builds the image"     true  "$(pr_dispatch '.github/workflows/lane-gates.yml')"
# s5 and s7 run these; they are the gate's own scripts, so a PR that edits
# only them builds the stack and runs both steps (CA06).
check "PR: scripts/self-host-guide-timed.sh builds the image"        true "$(pr_dispatch 'scripts/self-host-guide-timed.sh')"
check "PR: scripts/studio-guide-screenshot.mjs builds the image"     true "$(pr_dispatch 'scripts/studio-guide-screenshot.mjs')"
check "PR: scripts/studio-guide-screenshot.test.mjs builds the image" true "$(pr_dispatch 'scripts/studio-guide-screenshot.test.mjs')"
# s8 runs these (plan v2 step 2.5): a PR that edits only them boots the clean box.
check "PR: scripts/clean-profile-schemas.sh builds the image"      true "$(pr_dispatch 'scripts/clean-profile-schemas.sh')"
check "PR: scripts/clean-profile-schemas.py builds the image"      true "$(pr_dispatch 'scripts/clean-profile-schemas.py')"
check "PR: scripts/clean-profile-schemas.test.sh does NOT"         false "$(pr_dispatch 'scripts/clean-profile-schemas.test.sh')"
check "PR: api/lib/barkpark/accounts.ex does NOT"    false "$(pr_dispatch 'api/lib/barkpark/accounts.ex')"
check "PR: cloud/lib/barkpark_cloud/github.ex does NOT" false "$(pr_dispatch 'cloud/lib/barkpark_cloud/github.ex')"
check "PR: x/api/Dockerfile does NOT (anchored)"     false "$(pr_dispatch 'x/api/Dockerfile')"
check "PR: docs/ops/PROD_OPS.md does NOT"            false "$(pr_dispatch 'docs/ops/PROD_OPS.md')"
echo ""
echo "== 6. every COPY source of the image is dispatched, derived from api/Dockerfile =="
# Not a typed list: each `COPY <src>... <dst>` (no --from) in the Dockerfile
# named by docker-compose.yml. The SUBJECT must dispatch every source on main.
# The PR scope must dispatch every source too, except the ONE exemption below,
# which is the point of the PR scope: an api/lib edit is booted on main.
COMPOSE_FILE="${COMPOSE_SMOKE_COMPOSE:-$ROOT/docker-compose.yml}"
named="$(sed -n 's/^[[:space:]]*dockerfile:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "$COMPOSE_FILE" 2>/dev/null | head -1)"
check "docker-compose.yml names its Dockerfile" 1 "$([ -n "$named" ] && echo 1 || echo 0)"
DOCKERFILE="${COMPOSE_SMOKE_DOCKERFILE:-$ROOT/${named:-api/Dockerfile}}"
PR_EXEMPT_SOURCES="api/lib"
if [ -r "$DOCKERFILE" ]; then
  # Refuse forms this parser cannot read rather than skip them: ADD, a JSON-array
  # COPY, a COPY continued onto the next line, a heredoc COPY.
  odd="$(grep -nE '^[[:space:]]*ADD[[:space:]]|^[[:space:]]*COPY[[:space:]]+(--[^[:space:]]+[[:space:]]+)*\[|^[[:space:]]*COPY[[:space:]].*(\\|<<)[[:space:]]*$|^[[:space:]]*COPY[[:space:]].*<<' "$DOCKERFILE" || true)"
  check "api/Dockerfile holds only COPY forms this parser reads" "" "$odd"
  sources="$(awk '/^[[:space:]]*COPY[[:space:]]/ && $0 !~ /--from=/ { for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }' "$DOCKERFILE" | sed 's#/*$##' | sort -u)"
  check "api/Dockerfile names COPY sources" 1 "$([ "$(printf '%s\n' "$sources" | grep -c .)" -ge 5 ] && echo 1 || echo 0)"
  for src in $sources; do
    if [ -d "$ROOT/$src" ]; then probe="$src/x"; else probe="$src"; fi
    check "subject dispatches COPY source $src" true "$(dispatch "$probe")"
    case " $PR_EXEMPT_SOURCES " in
      *" $src "*) check "PR scope exempts COPY source $src (booted on main)" false "$(pr_dispatch "$probe")" ;;
      *) check "PR scope builds the image for COPY source $src" true "$(pr_dispatch "$probe")" ;;
    esac
  done
else
  check "api/Dockerfile is readable" 1 0
fi
echo ""
echo "---"
echo "compose-smoke dispatcher: $pass passed, $fail failed"
[ "$fail" = 0 ]
