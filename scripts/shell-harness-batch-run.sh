#!/usr/bin/env bash
# shell-harness-batch-run.sh — run several shell-harness LEGS one after another
# in one job, and report every failed leg by name.
#
# This is the body of shell-harnesses.yml's `harness-batch` job. Each leg runs
# through scripts/shell-harness-run.sh exactly as the per-leg `harness` job
# runs it, so a leg's arms, their order and their every-arm-runs semantics are
# the same in both shapes. What this adds:
#   · every leg runs even after an earlier leg failed; the exit is the OR, and
#     the end of the log names every failed leg (one red never hides another);
#   · each leg keeps its own `timeout` minutes from the legs file, enforced by
#     `timeout`, so one hung leg cannot eat the batch's other legs' time;
#   · before each leg the checkout is put back to the commit under test, clean
#     (`git checkout --force --detach <sha>` + `git clean -ffdx`), so a leg
#     never sees files or a moved HEAD left by the leg before it — the same
#     fresh tree the per-leg job gave it. ONLY ON A RUNNER (GITHUB_ACTIONS=true,
#     or SHELL_HARNESS_BATCH_RESTORE=1): on a developer's checkout `git clean
#     -ffdx` would delete their untracked work, so locally the legs share the
#     tree as it is.
#
# EXIT CODES
#   0  every leg passed
#   1  at least one leg failed or timed out — each is named
#   2  CANNOT MEASURE: no legs given, the legs file is missing, a leg is unknown,
#      or the checkout cannot be restored. No legs is a REFUSAL, never a pass.
#
# USAGE
#   bash scripts/shell-harness-batch-run.sh <slug> [<slug>...]
#   SHELL_HARNESS_LEGS=<path> bash scripts/shell-harness-batch-run.sh <slug>...

set -uo pipefail

LEGS="${SHELL_HARNESS_LEGS:-.github/shell-harness-legs.json}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_LEG="${SHELL_HARNESS_RUN_LEG:-$HERE/shell-harness-run.sh}"

unavailable() { echo "::error::shell-harness-batch-run: $*" >&2; exit 2; }

[ "$#" -gt 0 ] || unavailable "no legs given — a batch with no legs would report a green over nothing"
[ -f "$LEGS" ] || unavailable "legs file not found: $LEGS"
[ -f "$RUN_LEG" ] || unavailable "leg runner not found: $RUN_LEG"
command -v python3 >/dev/null 2>&1 || unavailable "python3 is required to read $LEGS"

# Each leg's timeout (minutes), and a refusal for an unknown or doubled slug.
LIMITS="$(python3 - "$LEGS" "$@" <<'PY'
import json, sys
legs = {l["slug"]: l for l in json.load(open(sys.argv[1]))}
want = sys.argv[2:]
bad = [s for s in want if s not in legs]
if bad:
    sys.stderr.write("unknown leg slug(s): %s\n" % " ".join(bad)); sys.exit(2)
if len(set(want)) != len(want):
    sys.stderr.write("a leg is given twice\n"); sys.exit(2)
for s in want:
    print("%s %d" % (s, int(legs[s]["timeout"])))
PY
)" || unavailable "could not read the legs from $LEGS"

# Timeout tool: GNU `timeout` on the runner, `gtimeout` on a Mac with
# coreutils, else perl's alarm (stock macOS), which ends the leg with 142.
TIMEOUT=""
for t in timeout gtimeout; do
  if command -v "$t" >/dev/null 2>&1; then TIMEOUT="$t"; break; fi
done
if [ -z "$TIMEOUT" ]; then
  command -v perl >/dev/null 2>&1 || unavailable "no timeout(1), gtimeout or perl on PATH"
fi
with_limit() { # <minutes> <cmd...>
  local m="$1"; shift
  if [ -n "$TIMEOUT" ]; then
    "$TIMEOUT" --kill-after=30s "${m}m" "$@"
  else
    perl -e 'alarm(shift @ARGV); exec @ARGV or die "exec: $!"' "$((m * 60))" "$@"
  fi
}

SHA=""
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  SHA="$(git rev-parse HEAD)" || unavailable "cannot read HEAD"
fi
restore() {
  [ -n "$SHA" ] || return 0
  git checkout -q --force --detach "$SHA" && git clean -q -ffdx
}

N=$#
echo "── shell-harness batch: $N leg(s): $* ──"
FAILED=""
i=0
while read -r slug limit; do
  i=$((i + 1))
  if [ "${GITHUB_ACTIONS:-}" = "true" ] || [ "${SHELL_HARNESS_BATCH_RESTORE:-}" = "1" ]; then
    restore || unavailable "could not restore the checkout to $SHA before leg '$slug'"
  fi
  echo "::group::leg $i/$N: $slug (limit ${limit} min)"
  start=$(date +%s)
  with_limit "$limit" bash "$RUN_LEG" "$slug" </dev/null
  rc=$?
  secs=$(( $(date +%s) - start ))
  echo "::endgroup::"
  if [ "$rc" -eq 0 ]; then
    echo "ok - leg $i/$N '$slug' (${secs} s)"
  else
    case "$rc" in
      124|137|142) why="timed out after ${limit} min" ;;
      *) why="exit $rc" ;;
    esac
    echo "::error::shell-harness leg failed ($why): $slug"
    FAILED="$FAILED
  - $slug ($why, ${secs} s)"
  fi
done <<<"$LIMITS"

[ "$i" -eq "$N" ] || unavailable "ran $i of $N legs"
if [ -n "$FAILED" ]; then
  echo "FAILED legs in this batch:$FAILED"
  exit 1
fi
echo "ok - all $N leg(s) of this batch passed"
