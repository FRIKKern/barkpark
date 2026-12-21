#!/usr/bin/env bash
# self-host-guide-timed.sh: run the generic self-host guide on this machine,
# time it, and fail when it takes longer than the limit (plan v2 step 1.6a).
#
#   scripts/self-host-guide-timed.sh --ci [--limit-minutes N] [--keep-stack]
#
# It runs the marked steps of docs/setup/SELF-HOST-VPS.md with
# scripts/run-setup-guide.sh and scripts/setup-guide/vps/vars: clone (from this
# checkout, see vps/hooks/clone.sh), write .env, docker compose up --build,
# wait, print the admin token. Then it checks:
#   * every step passed;
#   * the last line the last step printed is the admin token (masked in the
#     log as bp_<masked>), so a reader gets the token as the last line;
#   * the elapsed time is within the limit.
# It prints the elapsed seconds and the seconds per step either way.
#
# The limit. Without --limit-minutes it is read from the `timeout-minutes:` of
# the step named "$STEP_NAME" in .github/workflows/compose-smoke.yml, so the
# number the workflow kills at and the number this script judges by are one
# number. The workflow kill is the backstop; this script names the overrun.
#
# --ci is required: the run uses ~/barkpark and the compose project
# "barkpark", and tears both down at the end. Run it only on a throwaway
# runner, never on a machine with a ~/barkpark or a Barkpark stack you keep.
#
# --keep-stack leaves ~/barkpark and its stack up when every check passed, so
# the next compose-smoke step (scripts/studio-guide-screenshot.mjs) can open
# /studio on the box the guide started; that step takes the stack down. A run
# that failed still tears down.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/docs/setup/SELF-HOST-VPS.md"
VARS="$ROOT/scripts/setup-guide/vps/vars"
WORKFLOW="$ROOT/.github/workflows/lane-gates.yml"  # Compose smoke's host since the fold (PR F)
STEP_NAME="Self-host guide, timed (README to admin token)"
LIMIT_MIN=""
CI_OK=0
KEEP_STACK=0

die() { printf 'self-host-guide-timed: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --ci) CI_OK=1; shift ;;
    --limit-minutes) LIMIT_MIN="${2:-}"; shift 2 ;;
    --keep-stack) KEEP_STACK=1; shift ;;
    -h|--help) sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1" ;;
  esac
done
[ "$CI_OK" = 1 ] || die "refusing to run without --ci (it creates and removes ~/barkpark and a compose stack)"

# The step's timeout-minutes: the first `timeout-minutes:` after the line that
# names the step, before the next step starts.
if [ -z "$LIMIT_MIN" ]; then
  LIMIT_MIN="$(awk -v name="$STEP_NAME" '
    index($0, "- name: " name) { inside = 1; next }
    inside && /^[[:space:]]*- name:/ { exit }
    inside && /^[[:space:]]*timeout-minutes:/ { sub(/.*timeout-minutes:[[:space:]]*/, ""); sub(/[[:space:]#].*/, ""); print; exit }
  ' "$WORKFLOW")"
  [ -n "$LIMIT_MIN" ] || die "no timeout-minutes on the step \"$STEP_NAME\" in $WORKFLOW"
fi
case "$LIMIT_MIN" in ''|*[!0-9]*) die "limit \"$LIMIT_MIN\" is not a whole number of minutes" ;; esac
LIMIT_S=$((LIMIT_MIN * 60))

DEST="$HOME/barkpark"
[ ! -e "$DEST" ] || die "$DEST already exists; this run needs a fresh machine"

cleanup() {
  if [ -d "$DEST" ]; then
    (cd "$DEST" && docker compose down -v --remove-orphans >/dev/null 2>&1) || true
    rm -rf "$DEST"
  fi
}
trap cleanup EXIT

RUN_DIR="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/guide-vps.XXXXXX")"
echo "self-host-guide-timed: limit ${LIMIT_MIN} min, from the step's timeout-minutes"
start=$(date +%s)
bash "$ROOT/scripts/run-setup-guide.sh" --doc "$DOC" --vars "$VARS" --run-dir "$RUN_DIR"
rc=$?
elapsed=$(( $(date +%s) - start ))

echo
echo "Seconds per step ($RUN_DIR/steps.tsv):"
column -t -s $'\t' "$RUN_DIR/steps.tsv" 2>/dev/null || cat "$RUN_DIR/steps.tsv"
echo "elapsed: ${elapsed}s for README to admin token (limit ${LIMIT_S}s = ${LIMIT_MIN} min)"

bad=0
if [ "$rc" -ne 0 ]; then
  echo "FAIL  a guide step failed (run-setup-guide exit $rc); see above" >&2
  bad=1
else
  last_log="$(ls "$RUN_DIR"/logs/step*.log | sort | tail -n 1)"
  last_line="$(tail -n 1 "$last_log")"
  if [ "$last_line" = "bp_<masked>" ]; then
    echo "PASS  the last line of output is the admin token (masked here)"
  else
    echo "FAIL  the last line of output is \"$last_line\", not the admin token" >&2
    bad=1
  fi
fi
if [ "$elapsed" -gt "$LIMIT_S" ]; then
  echo "FAIL  ${elapsed}s is over the ${LIMIT_MIN}-minute limit" >&2
  bad=1
else
  echo "PASS  ${elapsed}s is within the ${LIMIT_MIN}-minute limit"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '### Self-host guide, timed\n\nREADME to admin token: **%ss** (limit %s min). Steps: %s.\n' \
    "$elapsed" "$LIMIT_MIN" "$([ "$bad" = 0 ] && echo pass || echo FAIL)" >> "$GITHUB_STEP_SUMMARY"
fi
if [ "$bad" = 0 ] && [ "$KEEP_STACK" = 1 ]; then
  trap - EXIT
  echo "kept $DEST and its stack up for the next step (--keep-stack)"
fi
exit "$bad"
