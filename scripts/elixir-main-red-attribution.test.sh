#!/usr/bin/env bash
# elixir-main-red-attribution.test.sh — the mutation matrix for the main-red
# attribution reporter.
#
# THE CASE THAT MATTERS IS §2: a FORCED skipped-test failure. The reporter's
# whole purpose is to notice that main red on a test the pull request never ran,
# so a harness that only exercised the happy path would certify an instrument
# that can never fire. §2 constructs exactly that condition — a diff that
# narrows, and a failure in a file the narrowing does not contain — and demands
# exit 3.
#
# Every case runs against a REAL tree and the REAL selector, not a stub: the
# thing under test is the composition of the two, and a stubbed selector would
# prove only that this file can read its own fixture.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$HERE/.." && pwd)"
ATTR="$HERE/elixir-main-red-attribution.sh"

. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir

# run: <log file> <diff file> -> sets RC and OUT
run() {
  OUT="$(bash "$ATTR" --log "$1" --diff "$2" 2>&1)"
  RC=$?
}

expect() { # expect <desc> <want-rc> <want-verdict>
  local desc="$1" want_rc="$2" want_v="$3"
  if [ "$RC" -ne "$want_rc" ]; then
    bad "$desc" "expected rc=$want_rc, got rc=$RC — $(head -2 <<<"$OUT" | tr '\n' ' ')"
    return
  fi
  if ! grep -qxF "verdict=$want_v" <<<"$OUT"; then
    bad "$desc" "expected verdict=$want_v, got '$(grep -o 'verdict=[A-Z_]*' <<<"$OUT" | head -1)'"
    return
  fi
  ok "$desc"
}

# ── FIXTURE PICKING, from the live tree ───────────────────────────────────
# A lib file with a convention test (so the selection contains a known file),
# and a test file that the SAME change does NOT select (the miss fixture).
#
# THE FIXTURE MUST NARROW, AND THAT IS NOW A PROPERTY TO ASK ABOUT RATHER THAN
# ASSUME. Everything below §1 rests on the selection for this one file being a
# STRICT SUBSET of the suite: §1 needs a file inside it, §2 needs a file outside
# it. The selector's RULE 4 answers ALL for a fail-closed DOOR — a module that
# returns a policy refusal — and the first candidate this loop used to pick,
# lib/barkpark/access.ex, is one. It selected ALL, §1's COVERED became
# SELECTION_ALL and §2's outsider stopped being outside, so three assertions
# collapsed at once WITHOUT the reporter changing at all.
#
# The fix is not to accept ALL here — that would retire the skip detection this
# whole file exists to measure. It is to pick a fixture that still narrows, by
# ASKING (`--is-door`) instead of hard-coding a filename that may become a door
# next month. The non-empty assertion below is what reds if the class ever grows
# to swallow every candidate.
lib=""
lib_test=""
while IFS= read -r cand; do
  [ -n "$cand" ] || continue
  t="test/${cand#lib/}"
  t="${t%.ex}_test.exs"
  [ -f "$ROOT/api/$t" ] || continue
  bash "$HERE/elixir-impacted-tests.sh" --is-door "api/$cand" >/dev/null 2>&1 && continue
  lib="api/$cand"; lib_test="$t"; break
done <<<"$(cd "$ROOT/api" && ls lib/barkpark/*.ex 2>/dev/null | head -60)"

if [ -z "$lib" ]; then
  echo "  FAIL — harness setup: no NON-DOOR api/lib/barkpark/*.ex with a convention test"
  exit 1
fi
ok "harness setup: $lib / $lib_test"

printf '%s\n' "$lib" >"$TMP/diff.narrow"
printf 'api/mix.lock\n' >"$TMP/diff.all"

# The selection for the narrow diff, so §2 can pick a file that is NOT in it.
BP_IMPACTED_NO_XREF=1 bash "$HERE/elixir-impacted-tests.sh" --select <"$TMP/diff.narrow" >"$TMP/sel" 2>/dev/null
if grep -qxF 'ALL' "$TMP/sel"; then
  bad "harness setup: the narrow diff actually NARROWS" \
      "$lib selected ALL — §1 and §2 would report verdicts about a narrowed selection having measured an unnarrowed one"
else
  ok "harness setup: the narrow diff selects $(grep -c . "$TMP/sel") test files, not ALL"
fi
outsider=""
while IFS= read -r t; do
  [ -n "$t" ] || continue
  grep -qxF -- "$t" "$TMP/sel" || { outsider="$t"; break; }
done <<<"$(bash "$HERE/elixir-test-files.sh" | grep '^test/')"
[ -n "$outsider" ] && ok "harness setup: $outsider is OUTSIDE the selection (the miss fixture)" \
  || bad "harness setup: a test outside the selection exists" "the selection covers the entire suite — §2 cannot run"

mklog() { # mklog <file> <test path> — an ExUnit failure block
  cat >"$1" <<LOG

  1) test the thing does the thing (Barkpark.SomeTest)
     $2:41
     Assertion with == failed
     code:  assert foo() == :ok
     left:  :error
     right: :ok
     stacktrace:
       $2:41: (test)

Finished in 12.3 seconds
1 test, 1 failure
LOG
}

echo
echo "=== §1  COVERED — main red on a test the selection DID contain"
mklog "$TMP/log.covered" "$lib_test"
run "$TMP/log.covered" "$TMP/diff.narrow"
expect "a failure inside the selection reports COVERED (rc 0)" 0 COVERED

echo
echo "=== §2  THE MUTATION — a FORCED failure in a test the selection did NOT contain"
# This is the condition the reporter exists to detect. If this case ever passes
# with rc=0, the instrument is dead and every future selector miss is silent.
if [ -n "$outsider" ]; then
  mklog "$TMP/log.missed" "$outsider"
  run "$TMP/log.missed" "$TMP/diff.narrow"
  expect "a failure OUTSIDE the selection reports SKIPPED (rc 3)" 3 SKIPPED
  grep -qF "$outsider" <<<"$OUT" && ok "the report NAMES the skipped file" || bad "the report NAMES the skipped file"
  grep -qF "candidate, not a proof" <<<"$OUT" && ok "the report states its own limit (mapper-only reconstruction)" || bad "the report states its own limit"

  # …and the SAME log against a diff that selects ALL must NOT report a skip.
  # Without this arm the reporter could be keyed on the log alone and would
  # blame the selector for every red on main.
  run "$TMP/log.missed" "$TMP/diff.all"
  expect "the same failure on an ALL diff reports SELECTION_ALL, not a skip" 0 SELECTION_ALL
fi

# A plugin's test is a test: its locator must be read like a core one.
mklog "$TMP/log.plugin" "priv/plugins/barkifact/test/frame_test.exs"
run "$TMP/log.plugin" "$TMP/diff.narrow"
expect "a failing PLUGIN test outside the selection reports SKIPPED (rc 3)" 3 SKIPPED

echo
echo "=== §3  REDS THAT ARE NOT THE SELECTOR'S FAULT"
# THE FIXTURES ARE BUILT, NOT PASTED. A literal `<path>.ex:<digits>` anywhere in
# an added line of a .sh file reds scripts/new-lineref-check.sh — correctly, it
# cannot tell a fixture from a citation, and it caught this file on its first
# run. Composing the locator from variables keeps the fixture realistic (the
# scanner under test still sees the exact shape it must classify) without
# writing a line number this repo would then have to keep true.
libf="lib/barkpark/thing.ex"
enumf="lib/enum.ex"
{
  echo "== Compilation error in file ${libf} =="
  echo "** (CompileError) ${libf}:12: undefined function foo/0"
} >"$TMP/log.compile"
run "$TMP/log.compile" "$TMP/diff.narrow"
expect "a compile error is NOT_A_TEST_FAILURE (rc 0)" 0 NOT_A_TEST_FAILURE

cat >"$TMP/log.drift" <<'LOG'
docs/openapi.json is STALE.
::error file=docs/openapi.json,title=OpenAPI descriptor is stale::Run it.
LOG
run "$TMP/log.drift" "$TMP/diff.narrow"
expect "a drift-gate red is NOT_A_TEST_FAILURE (rc 0)" 0 NOT_A_TEST_FAILURE

# A stack frame into lib/ must not be mistaken for a failing TEST file.
{
  echo "     stacktrace:"
  echo "       ${libf}:41: Barkpark.Thing.go/1"
  echo "       (elixir 1.18.4) ${enumf}:1: Enum.map/2"
} >"$TMP/log.libframe"
run "$TMP/log.libframe" "$TMP/diff.narrow"
expect "a lib/ stack frame is not read as a failing test file" 0 NOT_A_TEST_FAILURE

echo
echo "=== §4  UNUSABLE INPUT IS LOUD, NEVER A QUIET PASS"
: >"$TMP/log.empty"
run "$TMP/log.empty" "$TMP/diff.narrow"
expect "an EMPTY log is UNUSABLE (rc 1), not a clean pass" 1 UNUSABLE

run "$TMP/nope.log" "$TMP/diff.narrow"
expect "a MISSING log is UNUSABLE (rc 1)" 1 UNUSABLE

run "$TMP/log.covered" "$TMP/nope.diff"
expect "a MISSING diff is UNUSABLE (rc 1)" 1 UNUSABLE

OUT="$(bash "$ATTR" --nope 2>&1)"; RC=$?
[ "$RC" -eq 2 ] && ok "an unknown flag is refused with exit 2" || bad "an unknown flag is refused with exit 2" "got rc=$RC"

echo
echo "=== §5  THE LOG AS GITHUB WRITES IT"
# Every log above is bare ExUnit output. The workflow never reads one: it reads
# `gh run view --log-failed`, which puts the job, the step and a clock time in
# front of every line, and setup-beam's problem matcher adds `##[error]` to the
# very line that names the file. Seven reds in a row were answered "not a test
# failure" while every case above was green. The shapes below are cut down from
# the failed log of elixir run 52004808750, attempt 1; names and texts are
# replaced, the prefixes and the markers are kept.
tjob="Test (Elixir and OTP from .tool-versions) (1)"
bom="$(printf '\357\273\277')"

gh_step() { # gh_step <job> <step> — stdin becomes that step's lines in a gh log
  # The first line of a step carries a byte-order mark before the clock time.
  awk -v p="$1	$2	" -v bom="$bom" \
    '{ printf "%s%s2026-12-26T20:48:04.%07dZ %s\n", p, (NR == 1 ? bom : ""), NR, $0 }'
}

suite_start() {
  cat <<LOG
##[group]Run mix test
mix test
##[endgroup]
Running ExUnit with seed: 101109, max_cases: 8

warning: variable "x" is unused
     └─ ${1}:52:8: Barkpark.NoiseTest (module)

...20:46:42.950 [error] GenServer terminating
LOG
}

failure() { # failure <number> <test path>
  cat <<LOG

  $1) test the thing does the thing, slowly: a/b (Barkpark.SomeTest)
##[error]     $2:492
     ** (ExUnit.TimeoutError) test timed out after 60000ms. You can change the timeout:

       1. per test by setting "@tag timeout: x" (accepts :infinity)

     stacktrace:
       ${libf}:380: Barkpark.Thing.go/1
       $2:386: Barkpark.SomeTest.helper/2
       $2:496: (test)

....
LOG
}

suite_end() { # suite_end <summary>
  printf 'Finished in 1662.2 seconds (264.0s async, 1398.2s sync)\n%s\n##[error]Process completed with exit code 2.\n' "$1"
}

gate() { # gate <what the gate says about mix-test, as it prints it> [other red job]
  {
    echo '##[group]Run set -euo pipefail'
    echo '  FAIL    mix-test: this line is script source, not a result'
    echo '##[endgroup]'
    echo "$1"
    echo '  ok      mix-prod-compile: success'
    echo '##[error]Elixir gate: at least one upstream job is not in the allow-set (see above). This is the required context; it is RED on purpose.'
    echo '##[error]Process completed with exit code 1.'
  } | gh_step "Elixir gate" "Decide (fail-closed over every upstream result)"
}
gate_red="  FAIL    mix-test: failure"
gate_ok="  ok      mix-test: success"
gate_cancelled="  FAIL    mix-test: CANCELLED — this job did not fail, it never finished."

# One failing test the selection does not hold. `$lib_test` stands in a compiler
# warning, which is not a failure and must not be read as one.
{
  { suite_start "$lib_test"; failure 1 "$outsider"; suite_end "11 doctests, 15969 tests, 1 failure, 44 excluded, 13 skipped"; } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.missed"
run "$TMP/gh.missed" "$TMP/diff.narrow"
expect "a real log: a failure outside the selection is SKIPPED (rc 3)" 3 SKIPPED
grep -qxF "  $outsider" <<<"$OUT" && ok "a real log: the failing file is named" || bad "a real log: the failing file is named"
grep -qF "$lib_test" <<<"$OUT" && bad "a real log: a compiler warning is not a failure" || ok "a real log: a compiler warning is not a failure"

run "$TMP/gh.missed" "$TMP/diff.all"
expect "a real log on an ALL diff is SELECTION_ALL" 0 SELECTION_ALL

{
  { suite_start "$outsider"; failure 1 "$lib_test"; suite_end "4 doctests, 12308 tests, 1 failure, 4 excluded"; } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.covered"
run "$TMP/gh.covered" "$TMP/diff.narrow"
expect "a real log: a failure inside the selection is COVERED" 0 COVERED

# gh calls the step UNKNOWN STEP when it cannot split a job's log.
{
  { suite_start "$outsider"; failure 1 "$lib_test"; suite_end "12308 tests, 1 failure"; } | gh_step "$tjob" "UNKNOWN STEP"
} >"$TMP/gh.unknownstep"
run "$TMP/gh.unknownstep" "$TMP/diff.narrow"
expect "a real log with UNKNOWN STEP is read the same way" 0 COVERED

# Several failures: every file counts, not only the first.
{
  { suite_start "$lib_test"; failure 1 "$lib_test"; failure 2 "$outsider"; suite_end "4 doctests, 12307 tests, 2 failures, 4 excluded"; } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.two"
run "$TMP/gh.two" "$TMP/diff.narrow"
expect "two failures, the second outside the selection: SKIPPED" 3 SKIPPED
grep -qxF "  $lib_test" <<<"$OUT" && grep -qxF "  $outsider" <<<"$OUT" \
  && ok "two failures: both files are named" || bad "two failures: both files are named"

# A failed setup_all has no locator line. The file is in its stack trace.
{
  {
    suite_start "$lib_test"
    printf '\n  1) Barkpark.SomeTest: failure on setup_all callback, all tests have been invalidated\n     ** (RuntimeError) oops\n     stacktrace:\n       %s:9: Barkpark.SomeTest.__ex_unit_setup_all_0/1\n\n' "$outsider"
    suite_end "10 tests, 1 failure, 4 invalid"
  } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.setupall"
run "$TMP/gh.setupall" "$TMP/diff.narrow"
expect "a setup_all failure outside the selection is SKIPPED" 3 SKIPPED

echo
echo "=== §6  A REAL LOG THAT IS NOT A TEST FAILURE"
{
  {
    suite_start "$outsider"
    echo "== Compilation error in file ${outsider} =="
    echo "##[error]** (CompileError) ${outsider}:12: undefined function foo/0"
    echo '##[error]Process completed with exit code 1.'
  } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.compile"
run "$TMP/gh.compile" "$TMP/diff.narrow"
expect "a test file that does not compile is NOT_A_TEST_FAILURE" 0 NOT_A_TEST_FAILURE

{
  printf '%s\n' 'docs/openapi.json is STALE.' '##[error]Run mix barkpark.openapi and commit the file.' '##[error]Process completed with exit code 1.' \
    | gh_step "$tjob" "OpenAPI drift check"
  gate "$gate_red"
} >"$TMP/gh.drift"
run "$TMP/gh.drift" "$TMP/diff.narrow"
expect "a drift step in the test job is NOT_A_TEST_FAILURE" 0 NOT_A_TEST_FAILURE

{
  printf '%s\n' '  FAIL 11a unregistered' '##[error]Process completed with exit code 1.' | gh_step "Elixir path-escape ratchet" "Harness"
  gate "$gate_ok"
} >"$TMP/gh.otherjob"
run "$TMP/gh.otherjob" "$TMP/diff.narrow"
expect "another job is red and the gate says the tests passed: NOT_A_TEST_FAILURE" 0 NOT_A_TEST_FAILURE

echo
echo "=== §7  A LOG IT CANNOT READ IS UNUSABLE, NEVER 'NOT A TEST FAILURE'"
unusable() { # unusable <desc> — the log is on stdin
  cat >"$TMP/gh.unusable"
  run "$TMP/gh.unusable" "$TMP/diff.narrow"
  expect "$1" 1 UNUSABLE
}

# `--log-failed` leaves a CANCELLED job out, so only the gate is left.
unusable "a cancelled test job leaves only the gate" <<<"$(gate "$gate_cancelled")"

unusable "tests cancelled beside a red format job" <<<"$(
  printf '%s\n' '##[error]api/lib is not formatted.' '##[error]Process completed with exit code 1.' | gh_step "Format" "mix format"
  gate "$gate_cancelled")"

unusable "the test job was cut off in the middle" <<<"$(
  { suite_start "$lib_test"; echo '##[error]The operation was canceled.'; } | gh_step "$tjob" Test
  gate "$gate_red")"

unusable "the suite stopped without a summary" <<<"$(
  { suite_start "$lib_test"; echo '##[error]test watchdog: silent for 600 s.'; echo '##[error]Process completed with exit code 124.'; } | gh_step "$tjob" Test
  gate "$gate_red")"

unusable "a numbered failure with no file under it" <<<"$(
  { suite_start "$lib_test"; printf '\n  1) test a thing (Barkpark.SomeTest)\n     a new layout\n\n....\n'; suite_end "10 tests, 1 failure"; } | gh_step "$tjob" Test
  gate "$gate_red")"

unusable "the summary counts a failure the log does not show" <<<"$(
  { suite_start "$lib_test"; suite_end "10 tests, 1 failure"; } | gh_step "$tjob" Test
  gate "$gate_red")"

unusable "one of two failures can be read, and it is inside the selection" <<<"$(
  { suite_start "$lib_test"; failure 1 "$lib_test"; suite_end "10 tests, 2 failures"; } | gh_step "$tjob" Test
  gate "$gate_red")"

unusable "a red step that gives no reason" <<<"$(
  printf '%s\n' 'something nobody has seen before' '##[error]Process completed with exit code 1.' | gh_step "$tjob" "DB setup"
  gate "$gate_red")"

unusable "text that is not a log" <<<"hello"
unusable "a log with only blank lines" <<<"

"

# A miss that CAN be read is still a miss, whatever else the log hides.
{
  { suite_start "$lib_test"; failure 1 "$outsider"; echo '##[error]The operation was canceled.'; } | gh_step "$tjob" Test
  gate "$gate_red"
} >"$TMP/gh.cutmiss"
run "$TMP/gh.cutmiss" "$TMP/diff.narrow"
expect "a cut-off log that shows a miss is still SKIPPED" 3 SKIPPED

echo
harness_finish "elixir-main-red-attribution.test.sh"
