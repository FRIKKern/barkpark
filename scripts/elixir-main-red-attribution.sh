#!/usr/bin/env bash
# elixir-main-red-attribution.sh — when main reds on an ExUnit failure, did the
# PR that landed it actually RUN that test?
#
# ── WHY THIS EXISTS ───────────────────────────────────────────────────────
#
# scripts/elixir-impacted-tests.sh narrows the ExUnit set a pull request runs.
# Every argument for that narrowing rests on one claim: anything the selection
# misses is caught on main, at its own sha, before it can compound. That claim
# is only worth something if somebody MEASURES the misses. Otherwise the first
# time anyone learns the selector has a blind spot is a week of confusing reds.
#
# So: on a red `elixir` run on main, this reconstructs the pull request's file
# set from the merge commit, re-runs the selector over it, and asks whether the
# tests that actually failed were in the answer. A `no` is a measured selector
# miss, and it gets filed with the merge sha attached.
#
# ── WHAT IT CAN AND CANNOT SAY, STATED UP FRONT ───────────────────────────
#
# The recomputation happens with BP_IMPACTED_NO_XREF=1: this runs on a watcher
# with no compiled build, so the compile closure is unavailable and the selector
# falls back to the convention + by-name mappers alone. It also maps over the
# main of this moment, and a narrow pull request run may execute fewer tests than
# the selector names. The answer is therefore an ESTIMATE of what CI ran:
#
#   * a test reported COVERED here was LIKELY selected on the PR, not certainly.
#     COVERED files nothing; the red `elixir` run itself still shows.
#   * a test reported SKIPPED here MAY still have been selected, by an xref edge
#     this reconstruction could not see. So SKIPPED is "worth a human look",
#     not "proven miss", and the filed row says exactly that.
#
# Over-reporting is the correct bias for an instrument whose whole job is to
# stop a narrowing going quietly blind.
#
# ── USAGE ─────────────────────────────────────────────────────────────────
#
#   elixir-main-red-attribution.sh --log <exunit log> --diff <changed paths>
#   elixir-main-red-attribution.sh --selftest
#
# Exit: 0 covered / the selection was ALL / the red was not a test failure
#       3 SKIPPED — at least one failing test file is outside the selection
#       1 UNUSABLE — "don't know": a missing file, an empty log, or a log that
#         does not show which tests failed or why the run is red
#
# It prints `verdict=<TOKEN>` on its own line; the workflow reads that.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SELECTOR="${BP_ATTRIBUTION_SELECTOR:-$HERE/elixir-impacted-tests.sh}"

LOG=""
DIFF=""
while [ $# -gt 0 ]; do
  case "$1" in
    --log) LOG="${2:?--log needs a file}"; shift 2 ;;
    --diff) DIFF="${2:?--diff needs a file}"; shift 2 ;;
    --selftest) exec bash "$HERE/elixir-main-red-attribution.test.sh" ;;
    *)
      echo "elixir-main-red-attribution: unknown argument '$1'" >&2
      echo "usage: $0 --log <exunit log> --diff <changed paths file> | --selftest" >&2
      exit 2
      ;;
  esac
done

verdict() { echo "verdict=$1"; }

[ -n "$LOG" ] && [ -f "$LOG" ] || { echo "::error::attribution: --log is missing or not a file" >&2; verdict UNUSABLE; exit 1; }
[ -n "$DIFF" ] && [ -f "$DIFF" ] || { echo "::error::attribution: --diff is missing or not a file" >&2; verdict UNUSABLE; exit 1; }
[ -s "$LOG" ] || { echo "::error::attribution: the log is EMPTY — nothing to attribute, and a silent pass here would look identical to a clean run" >&2; verdict UNUSABLE; exit 1; }

# ── the failing test files ────────────────────────────────────────────────
# ExUnit prints each failure as a numbered header, then an indented
# `test/<path>_test.exs:<line>` locator. The header carries the test name and
# the module, not the path. A failed setup_all has no locator; its file is in
# the stack trace. A path counts only under such a header: compiler warnings and
# stack traces from passing tests name test files too.
#
# GitHub puts `<job> TAB <step> TAB <time> ` in front of every line, and
# setup-beam's problem matcher puts `##[error]` in front of the locator. Both
# are taken off first. A bare ExUnit log has neither and reads the same.
#
# read_log prints `file <path>` for each failure it can place, and one `state`:
#   read       every failure the log counts was placed
#   lost       a failure could not be placed, or a suite never finished
#   not-tests  no failure, and the log says what else went red
#   unknown    no failure, and nothing here that explains the red
read_log() {
  LC_ALL=C awk '
    function finish_step() {
      if (want) lost = 1
      if (open && (placed || !broke)) lost = 1
      if (cut && (open || placed)) lost = 1
      if (seen && !placed) {
        if (cut) mute = 1
        else if (clean || broke) reason = 1
        else if (stray) lost = 1
        else if (said) reason = 1
        else mute = 1
      }
      seen = want = open = placed = broke = cut = clean = stray = said = last = group = 0
    }
    BEGIN {
      stamp = "(\357\273\277)?[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z"
      path = "(priv/plugins/[A-Za-z0-9_-]+/)?test/[A-Za-z0-9_./-]*_test[.]exs"
      locator = "^ *" path ":[0-9]+$"
      frame = "^ *" path ":[0-9]+: "
      stopped = "operation was canceled|received a shutdown signal|exceeded the maximum execution time|has timed out after|lost communication with the server"
    }
    {
      c = $0
      sub(/\r$/, "", c)
      if (match(c, "^[^\t]*\t[^\t]*\t" stamp)) {
        split(c, col, "\t")
        now = col[1] "\t" col[2] "\t"
        c = substr(c, RLENGTH + 1)
        sub(/^ /, "", c)
        if (now != at) { finish_step(); at = now; job = col[1] }
      } else if (at != "" && index(c, at) == 1) {
        c = substr(c, length(at) + 1)
      } else if (match(c, "^" stamp " ")) {
        c = substr(c, RLENGTH + 1)
      }
      gsub(/\033\[[0-9;]*m/, "", c)

      # The script a step runs is printed first. It is source, not output.
      if (c ~ /^##\[group\]Run /) { group = 1; next }
      if (c ~ /^##\[endgroup\]/) { group = 0; next }
      if (group) next

      # The gate reds because another job did. It is never a reason of its own,
      # but it knows how the test job ended, also when that job left no log.
      if (job == "Elixir gate") {
        if (c ~ /^  FAIL +mix-test/) tests_red = 1
        else if (c ~ /^  ok +mix-test: /) tests_ok = 1
        next
      }
      if (c ~ /^[ \t]*$/) next
      seen = 1
      if (job ~ /^Test \(/) test_job = 1

      err = (c ~ /^##\[error\]/ || c ~ /^::error/)
      sub(/^##\[(error|warning)\]/, "", c)

      if (c ~ /^ *[0-9]+\) .*\([A-Z][A-Za-z0-9_.]*\)$/ || c ~ /^ *[0-9]+\) .*: failure on setup_all callback/) {
        if (want) lost = 1
        want = (c ~ /: failure on setup_all callback/) ? "frame" : "locator"
        last = c + 0
        next
      }
      if (want) {
        if (c ~ (want == "frame" ? frame : locator)) {
          match(c, path)
          print "file " substr(c, RSTART, RLENGTH)
          placed = any = 1
          want = 0
          next
        }
        if (c ~ /^ /) next
        lost = 1
        want = 0
      }

      if (c ~ /^Running ExUnit with seed/) {
        if (open) lost = 1
        open = 1
        last = 0
        next
      }
      # The last header number is the number of failures the summary must give.
      if (c ~ /^([0-9]+ [a-z_ ]+, )*[0-9]+ failures?(, .*)?$/) {
        n = c
        sub(/ failures?(, .*)?$/, "", n)
        sub(/^.*, /, "", n)
        if (n + 0 != last) lost = 1
        else if (last == 0) clean = 1
        open = last = 0
        next
      }

      if (c ~ /borting test suite/ || (err && c ~ stopped)) { cut = 1; next }
      if (c ~ /^== Compilation error in file /) broke = 1
      if (c ~ locator || c ~ frame) { stray = 1; next }
      # What a step says about its own red. `Process completed` only repeats it.
      if (err && c !~ /^Process completed with exit code/) said = 1
      if (c ~ /^\*\* \([A-Z]/ || c ~ /^Compilation failed due to warnings/) said = 1
      if (c ~ /^ *(\([^)]*\) )?lib\/[^ ]+[.]ex:[0-9]+: /) said = 1
    }
    END {
      finish_step()
      if (tests_red && !test_job) lost = 1
      if (lost) print "state lost"
      else if (any) print "state read"
      else if (tests_ok && !tests_red) print "state not-tests"
      else if (reason && !mute) print "state not-tests"
      else print "state unknown"
    }
  ' "$1"
}

if ! facts="$(read_log "$LOG")"; then
  echo "::error::attribution: the log could not be parsed" >&2
  verdict UNUSABLE
  exit 1
fi
failing="$(sed -n 's/^file //p' <<<"$facts" | LC_ALL=C sort -u)"
state="$(sed -n 's/^state //p' <<<"$facts")"

if [ -z "$failing" ]; then
  if [ "$state" = "not-tests" ]; then
    # A compile error, a drift gate, another job. Not a selection question.
    echo "the log shows a red that is not a test failure, so the selector cannot be responsible for it."
    verdict NOT_A_TEST_FAILURE
    exit 0
  fi
  if [ "$state" = "lost" ]; then
    echo "::error::attribution: tests failed or never finished, and the log does not show which. Unknown, NOT 'not a test failure'." >&2
  else
    echo "::error::attribution: nothing in the log explains this red. Unknown, NOT 'not a test failure'." >&2
  fi
  verdict UNUSABLE
  exit 1
fi

echo "failing test files:"
printf '  %s\n' $failing
[ "$state" = "read" ] || echo "the log is incomplete: there may be more failures than these."

# ── what would the PR have selected? ──────────────────────────────────────
export BP_IMPACTED_NO_XREF=1
sel=""
rc=0
sel="$(bash "$SELECTOR" --select <"$DIFF" 2>/dev/null)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "::error::attribution: the selector exited rc=${rc} on this diff — the reconstruction failed, not the selection." >&2
  verdict UNUSABLE
  exit 1
fi

if grep -qxF 'ALL' <<<"$sel"; then
  echo "the reconstructed selection is ALL — this pull request ran the whole suite, so the red is not attributable to narrowing."
  verdict SELECTION_ALL
  exit 0
fi

echo "reconstructed selection: $(grep -c . <<<"$sel") test files (mapper-only — a SUBSET of what CI computed)"

missed=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  # D37: a here-string, never `printf … | grep -q`.
  grep -qxF -- "$f" <<<"$sel" || missed="${missed}${f}
"
done <<EOF
$failing
EOF

missed="$(sed '/^$/d' <<<"$missed")"
if [ -z "$missed" ] && [ "$state" != "read" ]; then
  echo "::error::attribution: the failures above are inside the selection, but the log hides others. Unknown, NOT covered." >&2
  verdict UNUSABLE
  exit 1
fi
if [ -z "$missed" ]; then
  echo "every failing test file is inside the reconstructed selection — the pull request ran them and they passed there, or the failure is order/environment dependent."
  verdict COVERED
  exit 0
fi

echo
echo "SELECTOR MISS CANDIDATES — failing on main, absent from the reconstructed selection:"
printf '  %s\n' $missed
echo
echo "This is a candidate, not a proof: the reconstruction runs without a compiled build, so it omits the compile-closure half and under-reports what the pull request actually ran. What it does establish is that neither the convention map, the by-name net, nor the ALWAYS set reached these files — so if the closure did not either, the narrowing was blind here."
verdict SKIPPED
exit 3
