#!/usr/bin/env bash
# scripts/lib/harness.test.sh — the shared test harness's own harness.
#
# WHY THIS FILE EXISTS. scripts/lib/harness.sh is sourced by the scripts/*.test.sh
# harnesses, and its header calls its output a CONTRACT: api tests and breaker
# tests grep "  ok   <msg>" on stdout, "  FAIL <msg>" on stderr and the
# "<label>: N passed, M failed" summary. Until now nothing held it to that, and a
# one-character slip in ok/bad would have changed the output of every harness
# at once.
#
# HOW. Every case writes a tiny script that sources the library, runs it in a
# fresh bash, and reads its stdout, stderr, exit code and a side channel (fd 3)
# separately, so "ok prints to stdout and NOTHING to stderr" is a real check.
# This file does NOT source the library for its own verdicts: a broken ok/bad
# would then be grading itself. Its two counters below are its own on purpose.
#
# EXIT: 0 every case passed · 1 at least one FAIL · 2 cannot measure.
# bash 3.2 safe (macOS /bin/bash). Hermetic: scratch dirs only, no network.
# shellcheck disable=SC2016 # probe lines are code for the child bash; $ expands there
set -uo pipefail

unset CDPATH
HERE="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/harness.sh"
[ -r "$LIB" ] || { echo "harness.test.sh: cannot read $LIB — refusing to report a pass over nothing" >&2; exit 2; }

NPASS=0; NFAIL=0
pass() { NPASS=$((NPASS + 1)); echo "  ok   $*"; }
fail() { NFAIL=$((NFAIL + 1)); echo "  FAIL $*" >&2; }

WORK="$(mktemp -d)" || { echo "harness.test.sh: mktemp failed" >&2; exit 2; }
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/tmpdir"

# probe NAME LINE...: write $WORK/NAME.sh (source the library, then LINE...),
# run it with a clean harness environment, and leave its stdout, stderr and
# fd-3 output in NAME.out / NAME.err / NAME.fd3 and its exit code in RC.
# PROBE_BASH picks the interpreter (default: bash on PATH).
probe() {
  local name="$1"; shift
  { echo '. "$H_LIB" || exit 99'; printf '%s\n' "$@"; } >"$WORK/$name.sh"
  env -u HARNESS_RULE -u HARNESS_DIE_RC -u SELF -u TMP \
    H_LIB="$LIB" TMPDIR="$WORK/tmpdir" PASS=7 FAIL=7 \
    "${PROBE_BASH:-bash}" "$WORK/$name.sh" \
    >"$WORK/$name.out" 2>"$WORK/$name.err" 3>"$WORK/$name.fd3"
  RC=$?
}

# same DESC FILE EXPECTED: FILE holds exactly EXPECTED (printf %b), byte for byte.
same() {
  printf '%b' "$3" >"$WORK/want"
  if cmp -s "$WORK/want" "$2"; then pass "$1"
  else fail "$1 — want $(od -c <"$WORK/want" | head -3 | tr -s ' \n' ' '), got $(od -c <"$2" | head -3 | tr -s ' \n' ' ')"; fi
}

# rc_is DESC WANT: the last probe exited WANT.
rc_is() { if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 — want rc $2, got rc $RC"; fi; }

echo "── 1. ok: stdout, exact format, counts PASS ──"
probe ok 'ok "1.1 the row"' 'ok two words' 'echo "$PASS $FAIL" >&3'
same "1.1 ok prints '  ok   <msg>' on stdout, joining its arguments" "$WORK/ok.out" '  ok   1.1 the row\n  ok   two words\n'
same "1.2 ok writes nothing to stderr" "$WORK/ok.err" ''
same "1.3 ok counts PASS from 0 (an inherited PASS=7 FAIL=7 is reset)" "$WORK/ok.fd3" '2 0\n'
rc_is "1.4 ok does not end the script" 0

echo "── 2. bad: stderr, exact format, counts FAIL, keeps going ──"
probe bad 'bad "2.1 expected 1, got 2"' 'echo "$PASS $FAIL" >&3'
same "2.1 bad prints '  FAIL <msg>' on stderr" "$WORK/bad.err" '  FAIL 2.1 expected 1, got 2\n'
same "2.2 bad writes nothing to stdout" "$WORK/bad.out" ''
same "2.3 bad counts FAIL, not PASS" "$WORK/bad.fd3" '0 1\n'
rc_is "2.4 bad does not end the script" 0

echo "── 3. section: blank line, then the rule-framed title ──"
probe section 'section "3. the happy path"'
same "3.1 section prints a blank line, then '── <title> ──' by default" "$WORK/section.out" '\n── 3. the happy path ──\n'
probe section_rule 'HARNESS_RULE=--' 'section "legacy rule"'
same "3.2 HARNESS_RULE=-- set after the source line swaps the rule" "$WORK/section_rule.out" '\n-- legacy rule --\n'

echo "── 4. say: verbatim to stdout ──"
probe say "say '-n'" "say '  50%s done \\t'"
same "4.1 say prints its text verbatim (no echo flags, no printf format)" "$WORK/say.out" '-n\n  50%s done \\t\n'
same "4.2 say writes nothing to stderr" "$WORK/say.err" ''

echo "── 5. die: '<SELF>: <msg>' on stderr, then exit ──"
probe die 'die "no input"' 'echo "after die"'
same "5.1 die prints '<script name>: <msg>' on stderr" "$WORK/die.err" 'die.sh: no input\n'
same "5.2 nothing after die runs" "$WORK/die.out" ''
rc_is "5.3 die exits 3 by default" 3
probe die_custom 'SELF=my-tool' 'HARNESS_DIE_RC=2' 'die "bad flag"'
same "5.4 die names SELF when it is set" "$WORK/die_custom.err" 'my-tool: bad flag\n'
rc_is "5.5 die exits HARNESS_DIE_RC when it is set" 2

echo "── 6. harness_tmpdir: a scratch dir that is always removed ──"
probe tmp_plain 'harness_tmpdir' '[ -d "$TMP" ] && echo "$TMP" >&3'
TP="$(cat "$WORK/tmp_plain.fd3")"
if [ -n "$TP" ]; then pass "6.1 harness_tmpdir sets TMP to a directory that exists"
else fail "6.1 TMP was not a directory inside the script (rc $RC)"; fi
if [ -n "$TP" ] && [ ! -e "$TP" ]; then pass "6.2 TMP is removed on EXIT"
else fail "6.2 TMP '$TP' survived the script"; fi

probe tmp_prefix 'harness_tmpdir my-test' '[ -d "$TMP" ] && echo "$TMP" >&3'
TP="$(cat "$WORK/tmp_prefix.fd3")"
case "$TP" in
  "$WORK/tmpdir/my-test."??????) pass "6.3 harness_tmpdir P makes \$TMPDIR/P.XXXXXX" ;;
  *) fail "6.3 harness_tmpdir my-test gave '$TP', want $WORK/tmpdir/my-test.XXXXXX" ;;
esac
if [ -n "$TP" ] && [ ! -e "$TP" ]; then pass "6.4 the prefixed TMP is removed on EXIT"
else fail "6.4 TMP '$TP' survived the script"; fi

# The read-only fixture: a 444 file in a 555 dir in a 555 dir. A plain
# `rm -rf` cannot remove it, which the control (6.5) proves on a twin before
# 6.6 trusts the cleanup. Root ignores modes, so there the control is skipped.
RO_FIXTURE='[ -n "${TMP:-}" ] && [ -d "$TMP" ] || { echo "FAIL: tmpdir creation failed" >&2; exit 1; } && mkdir -p "$TMP/locked/deep" && echo x >"$TMP/locked/deep/f" && chmod 444 "$TMP/locked/deep/f" && chmod 555 "$TMP/locked/deep" "$TMP/locked"'
if [ "$(id -u)" = 0 ]; then
  echo "  skip 6.5 running as root: file modes do not bind, the control cannot fail"
else
  TMP="$WORK/twin"; mkdir -p "$TMP"; eval "$RO_FIXTURE"
  rm -rf "$WORK/twin" 2>/dev/null
  if [ -e "$WORK/twin/locked/deep/f" ]; then pass "6.5 control: plain rm -rf cannot remove the read-only fixture"
  else fail "6.5 control: plain rm -rf removed the fixture, so 6.6 would prove nothing"; fi
  chmod -R u+w "$WORK/twin"; rm -rf "$WORK/twin"; unset TMP
fi
probe tmp_ro 'harness_tmpdir ro || exit 1' "$RO_FIXTURE" '[ -f "$TMP/locked/deep/f" ] && echo "$TMP" >&3'
TP="$(cat "$WORK/tmp_ro.fd3")"
if [ -n "$TP" ] && [ ! -e "$TP" ]; then pass "6.6 TMP is removed on EXIT even with a chmod 444 file in chmod 555 dirs"
else fail "6.6 read-only TMP '${TP:-<fixture not built>}' survived the script (rc $RC)"; fi
same "6.7 that cleanup is silent" "$WORK/tmp_ro.err" ''

probe tmp_die 'harness_tmpdir' 'echo "$TMP" >&3' 'die "early abort"'
TP="$(cat "$WORK/tmp_die.fd3")"
if [ "$RC" -eq 3 ] && [ -n "$TP" ] && [ ! -e "$TP" ]; then pass "6.8 an early die still removes TMP and keeps its own exit code"
else fail "6.8 after die: rc $RC (want 3), TMP '$TP' exists=$([ -e "$TP" ] && echo yes || echo no)"; fi

probe tmp_own_trap 'harness_tmpdir' 'echo "$TMP" >&3' \
  'mine() { echo "own cleanup ran" >&2; harness_cleanup; }' 'trap mine EXIT'
TP="$(cat "$WORK/tmp_own_trap.fd3")"
if [ -n "$TP" ] && [ ! -e "$TP" ] && grep -qx "own cleanup ran" "$WORK/tmp_own_trap.err"; then
  pass "6.9 a caller's own EXIT trap can call harness_cleanup and TMP is still removed"
else fail "6.9 own-trap cleanup: TMP '$TP' exists=$([ -e "$TP" ] && echo yes || echo no)"; fi

probe tmp_fail 'TMPDIR="$TMPDIR/no/such/dir" harness_tmpdir p; echo "rc=$? tmp=${TMP+set} trap=$(trap -p EXIT)" >&3'
same "6.11 harness_tmpdir returns 1 when mktemp fails: TMP stays unset, no EXIT trap" "$WORK/tmp_fail.fd3" 'rc=1 tmp= trap=\n'
if grep -q "harness_tmpdir: mktemp -d failed" "$WORK/tmp_fail.err"; then pass "6.12 that failure is loud on stderr"
else fail "6.12 no stderr from failed harness_tmpdir: $(cat "$WORK/tmp_fail.err")"; fi

probe cleanup_noop 'harness_cleanup' 'echo "rc=$?" >&3'
same "6.10 harness_cleanup with no TMP is a no-op that returns 0" "$WORK/cleanup_noop.fd3" 'rc=0\n'

echo "── 7. harness_finish: the summary line and the exit code ──"
probe finish_red 'ok a' 'ok b' 'bad c' 'harness_finish "my-thing.test.sh"' 'echo "after finish"'
same "7.1 the summary is '<label>: N passed, M failed' on stdout" "$WORK/finish_red.out" '  ok   a\n  ok   b\nmy-thing.test.sh: 2 passed, 1 failed\n'
rc_is "7.2 any FAIL exits 1, and nothing after harness_finish runs" 1
probe finish_green 'ok a' 'harness_finish "my-thing.test.sh"' 'echo "after finish"'
same "7.3 with no FAIL harness_finish returns and the script goes on" "$WORK/finish_green.out" '  ok   a\nmy-thing.test.sh: 1 passed, 0 failed\nafter finish\n'
rc_is "7.4 with no FAIL the script exits 0" 0
probe finish_empty 'harness_finish "empty"'
same "7.5 zero cases is '0 passed, 0 failed' (a zero-case guard is the caller's job)" "$WORK/finish_empty.out" 'empty: 0 passed, 0 failed\n'
rc_is "7.6 zero cases exits 0" 0

echo "── 8. bash 3.2 (macOS /bin/bash) ──"
if [ -x /bin/bash ] && /bin/bash -c '[ "${BASH_VERSINFO[0]}" -eq 3 ]' 2>/dev/null; then
  PROBE_BASH=/bin/bash probe b32 'section s' 'ok a' 'bad b' 'harness_tmpdir p || exit 1' \
    "$RO_FIXTURE" 'echo "$TMP" >&3' 'harness_finish "b32"'
  TP="$(cat "$WORK/b32.fd3")"
  if [ "$RC" -eq 1 ] && [ -n "$TP" ] && [ ! -e "$TP" ] &&
    [ "$(cat "$WORK/b32.out")" = "$(printf '\n── s ──\n  ok   a\nb32: 1 passed, 1 failed')" ] &&
    [ "$(cat "$WORK/b32.err")" = "  FAIL b" ]; then
    pass "8.1 under /bin/bash $(/bin/bash -c 'echo $BASH_VERSION'): same output, same rc, read-only TMP removed"
  else fail "8.1 under /bin/bash: rc $RC, TMP '$TP', out=$(tr '\n' '|' <"$WORK/b32.out"), err=$(tr '\n' '|' <"$WORK/b32.err")"; fi
else
  echo "  skip 8.1 no bash 3 at /bin/bash on this machine"
fi

echo
echo "harness.test.sh: $NPASS passed, $NFAIL failed"
[ "$NFAIL" -eq 0 ] || exit 1
[ "$NPASS" -gt 0 ] || { echo "harness.test.sh: zero cases ran — refusing to call that a pass" >&2; exit 2; }
exit 0
