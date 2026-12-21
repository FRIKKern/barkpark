#!/usr/bin/env bash
# Paper-excellence render gate — hermetic: no server, no database, no network.
#
#   bash tooling/paper-excellence/rig/gate.sh [fixture.json] [out-dir]
#   bash tooling/paper-excellence/rig/gate.sh --panel [out-dir]
#   bash tooling/paper-excellence/rig/gate.sh --check [fixture.json] [out-dir]
#   bash tooling/paper-excellence/rig/gate.sh --panel --check
#   bash tooling/paper-excellence/rig/gate.sh --panel --stop-on-first-failure
#
# Renders a COMMITTED fixture through the real PortableDoc renderer + the real
# bulldocs layout, photographs it at 8 (2 schemes x 4 widths) cells, and exits
# NONZERO when a content assertion fails — at once for a single fixture, at the
# END of a --panel census. Every assertion is on DOM content, not an HTTP status.
#
#   --panel   run EVERY committed fixture (fixtures/*.json) in one command
#   --check   also diff this run's MEASUREMENTS against the committed
#             baselines/<slug>.report.json — see §Report check below
#   --stop-on-first-failure
#             panel only: abandon the census at the first failing fixture
#             (fail-fast; see §Census below)
#
# EVERY run first runs `fixture-list-check.sh` (no network, no browser): it
# reds if `fetch-fixtures.sh`'s no-argument slug list has stopped covering
# every published `fixtures/*.json`, or if a fixture landed without the
# `source_rev` / `_source` provenance key that derivation reads. That is how
# the advisory paper-rig workflow now answers the question on every pull
# request touching rig/**.
#
# §Census — a panel run is a CENSUS, not a build gate. --panel keeps going
# past a failing fixture, prints one verdict line per fixture, closes with
# "N committed, N attempted, M passed, K failed" (naming anything NOT REACHED),
# and exits 1 at the END if any fixture failed. A fail-fast loop hides every
# fixture behind the first red, and a run cut short must not read as complete,
# so the census line is printed from an EXIT trap: even a hard abort states
# its own coverage.
#
# Paths are resolved to ABSOLUTE before the `cd api` below, because render.exs
# `File.read!`s the fixture path verbatim from api/.
#
# The PASS line counts THIS RUN's shots, read from the report.json this run
# wrote. The out-dir is shared and cumulative, so counting files in it would
# over-count.
#
# §Report check — `--check` re-captures under the baseline env
# (SHOT_FORMAT=jpeg SHOT_QUALITY=72 SHOT_WIDTHS=1280,1920) and diffs the fresh
# report against the committed one, IGNORING image byte counts only: JPEG byte
# counts differ across hosts while every measurement matches. A changed
# measurement (e.g. shots[0].columnWidth 660 → 661) exits 1; a changed byte
# count does not.
set -euo pipefail

RIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$RIG_DIR/../../.." && pwd)"

die() {
  echo "rig/gate: $*" >&2
  exit 2
}

# Absolute, without requiring realpath/GNU coreutils.
abspath() {
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")" ;;
  esac
}

PANEL=0
CHECK=0
KEEP_GOING=1
FIXTURE_ARG=""
OUT_DIR_ARG=""
POSITIONAL=0

while [ $# -gt 0 ]; do
  case "$1" in
    --panel | --all) PANEL=1 ;;
    --check) CHECK=1 ;;
    --stop-on-first-failure) KEEP_GOING=0 ;;
    -h | --help)
      sed -n '2,27p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "unknown flag $1 (see --help)" ;;
    *)
      POSITIONAL=$((POSITIONAL + 1))
      case $POSITIONAL in
        1) FIXTURE_ARG="$1" ;;
        2) OUT_DIR_ARG="$1" ;;
        *) die "too many arguments (fixture, out-dir)" ;;
      esac
      ;;
  esac
  shift
done

if [ "$PANEL" = 1 ] && [ -n "$FIXTURE_ARG" ]; then
  # --panel IS the fixture list, so its FIRST positional is the out-dir.
  # A `.json` there is a caller who meant one fixture and would otherwise have
  # their argument silently ignored.
  case "$FIXTURE_ARG" in
    *.json) die "--panel runs every committed fixture — drop --panel to shoot just $FIXTURE_ARG" ;;
  esac
  [ -z "$OUT_DIR_ARG" ] || die "--panel takes one argument (the out-dir)"
  OUT_DIR_ARG="$FIXTURE_ARG"
  FIXTURE_ARG=""
fi

OUT_DIR="${OUT_DIR_ARG:-${TMPDIR:-/tmp}/bp-paper-rig}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
SHOTS_DIR="$OUT_DIR/shots"

# The panel is a set of FILES; the refresh tool has to be able to name the same
# set. `fixture-list-check.sh` asserts that it does — cheap, hermetic, and
# before the first render so a red is the first thing the log says. See its
# header for the two assertions and their mutation proofs.
bash "$RIG_DIR/fixture-list-check.sh" || die "fixture-list-check.sh failed (see above)"

FIXTURES=()
if [ "$PANEL" = 1 ]; then
  for f in "$RIG_DIR"/fixtures/*.json; do
    [ -f "$f" ] || die "no fixtures in $RIG_DIR/fixtures"
    FIXTURES+=("$f")
  done
  echo "rig/gate: panel — ${#FIXTURES[@]} committed fixtures"
else
  FIXTURES+=("$(abspath "${FIXTURE_ARG:-$RIG_DIR/fixtures/heggemsnes-act.json}")")
fi

for FIXTURE in "${FIXTURES[@]}"; do
  [ -f "$FIXTURE" ] || die "no fixture at $FIXTURE"
done

TOTAL_SHOTS=0
ATTEMPTED=0
PASSED=0
VERDICTS=()
CENSUS_PRINTED=0

# One fixture, end to end. Returns nonzero instead of exiting so the panel can
# keep going; every step is checked explicitly because `if run_fixture …`
# switches errexit OFF inside the function body.
run_fixture() {
  FIXTURE="$1"
  LABEL="$(basename "$FIXTURE" .json)"
  RENDERED="$OUT_DIR/$LABEL.html"
  REPORT="$SHOTS_DIR/$LABEL.report.json"

  echo "rig/gate: fixture $FIXTURE"

  # 1. Hermetic render. MIX_ENV=test + --no-start: the Repo never starts and the
  #    Endpoint never opens a socket (config/test.exs sets server: false).
  #    CC=clang because a `cc` shell alias can shadow the C compiler here.
  if ! ( cd "$REPO_ROOT/api" && CC=clang MIX_ENV=test mix run --no-start \
      "$RIG_DIR/render.exs" "$FIXTURE" "$RENDERED" ); then
    echo "rig/gate: FAIL — $LABEL: render.exs exited nonzero" >&2
    return 1
  fi

  # 2. Screenshot + DOM-content assertions. --check pins the capture to the
  #    baseline env so the fresh report is comparable to the committed one.
  if [ "$CHECK" = 1 ]; then
    if ! SHOT_FORMAT=jpeg SHOT_QUALITY=72 SHOT_WIDTHS=1280,1920 \
      node "$RIG_DIR/shoot.mjs" "$RENDERED" "$SHOTS_DIR" "$LABEL"; then
      echo "rig/gate: FAIL — $LABEL: shoot.mjs exited nonzero" >&2
      return 1
    fi
  else
    if ! node "$RIG_DIR/shoot.mjs" "$RENDERED" "$SHOTS_DIR" "$LABEL"; then
      echo "rig/gate: FAIL — $LABEL: shoot.mjs exited nonzero" >&2
      return 1
    fi
  fi

  # 3. This run's shot count, from the report this run wrote.
  if ! RUN_SHOTS="$(node -e 'const fs=require("fs");process.stdout.write(String(JSON.parse(fs.readFileSync(process.argv[1],"utf8")).shots.length))' "$REPORT")"; then
    echo "rig/gate: FAIL — $LABEL: could not read shot count from $REPORT" >&2
    return 1
  fi
  TOTAL_SHOTS=$((TOTAL_SHOTS + RUN_SHOTS))

  # 4. Optional: the committed measurements are the oracle.
  if [ "$CHECK" = 1 ]; then
    BASELINE="$RIG_DIR/baselines/$LABEL.report.json"
    if [ ! -f "$BASELINE" ]; then
      echo "rig/gate: FAIL — $LABEL has no committed baseline report at $BASELINE" >&2
      echo "rig/gate:        run \`bash tooling/paper-excellence/rig/baseline.sh $LABEL\` first" >&2
      return 1
    fi
    if ! node "$RIG_DIR/shoot.mjs" --report-diff "$BASELINE" "$REPORT"; then
      echo "rig/gate: FAIL — $LABEL: measurements drifted from $BASELINE" >&2
      return 1
    fi
  fi

  echo "rig/gate: PASS — $RENDERED + $RUN_SHOTS shots in $SHOTS_DIR"
  return 0
}

# The run states its own coverage — from an EXIT trap, so a truncated or
# aborted panel can never read as a complete one.
panel_census() {
  [ "$CENSUS_PRINTED" = 0 ] || return 0
  CENSUS_PRINTED=1
  echo "rig/gate: --- panel census ---"
  if [ "${#VERDICTS[@]}" -gt 0 ]; then
    for V in "${VERDICTS[@]}"; do
      echo "rig/gate:   $V"
    done
  fi
  NOT_REACHED=""
  I=0
  for F in "${FIXTURES[@]}"; do
    I=$((I + 1))
    if [ "$I" -gt "$ATTEMPTED" ]; then
      NOT_REACHED="$NOT_REACHED $(basename "$F" .json)"
    fi
  done
  echo "rig/gate: panel: ${#FIXTURES[@]} fixtures committed, $ATTEMPTED attempted, $PASSED passed, $((ATTEMPTED - PASSED)) failed, $TOTAL_SHOTS shots in $SHOTS_DIR"
  if [ -n "$NOT_REACHED" ]; then
    echo "rig/gate: panel: $((${#FIXTURES[@]} - ATTEMPTED)) fixture(s) NOT REACHED —$NOT_REACHED" >&2
  fi
}

if [ "$PANEL" = 1 ]; then
  trap panel_census EXIT
fi

for FIXTURE in "${FIXTURES[@]}"; do
  LABEL="$(basename "$FIXTURE" .json)"
  ATTEMPTED=$((ATTEMPTED + 1))
  if run_fixture "$FIXTURE"; then
    PASSED=$((PASSED + 1))
    VERDICTS+=("PASS  $LABEL")
  else
    VERDICTS+=("FAIL  $LABEL")
    if [ "$KEEP_GOING" = 0 ]; then
      echo "rig/gate: --stop-on-first-failure — abandoning the census at $LABEL" >&2
      break
    fi
  fi
done

if [ "$PANEL" = 1 ]; then
  panel_census
  trap - EXIT
fi

[ "$PASSED" = "$ATTEMPTED" ] || exit 1
[ "$ATTEMPTED" = "${#FIXTURES[@]}" ] || exit 1
