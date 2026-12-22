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
harness_finish "elixir-main-red-attribution.test.sh"
