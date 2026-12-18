#!/usr/bin/env bash
#
# harness.sh — the shared helpers of the scripts/*.test.sh harnesses.
#
# Before this file existed, each harness pasted its own copy of the same
# eight lines: two counters, ok/bad/section, a scratch dir and an EXIT trap.
# This is that copy, once. Source it right after `set -uo pipefail`:
#
#   . "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
#   harness_tmpdir                      # or: harness_tmpdir my-test
#   section "1. the happy path"
#   ok "1.1 it prints the row"          # or: bad "1.1 expected …, got …"
#   harness_finish "my-thing.test.sh"   # "my-thing.test.sh: N passed, M failed"
#
# OUTPUT IS A CONTRACT. api tests and breaker tests grep these strings, so
# keep them byte-for-byte: "  ok   <msg>" on stdout, "  FAIL <msg>" on
# stderr, and "\n<rule> <title> <rule>" for a section. A harness that used
# "--" instead of "──" as its section rule sets HARNESS_RULE=-- after the
# source line.
#
# What it gives you:
#   PASS, FAIL          counters, both start at 0
#   ok MSG / bad MSG    count one pass / one failure and print it
#   section TITLE       blank line, then the section header
#   say MSG             printf '%s\n' MSG
#   die MSG             "<SELF>: MSG" on stderr, exit $HARNESS_DIE_RC (default 3);
#                       SELF defaults to the script's file name
#   harness_tmpdir [P]  TMP = a new scratch dir (named P.XXXXXX under $TMPDIR
#                       when P is given), removed on EXIT even if a fixture
#                       made it read-only
#   harness_finish L    print "L: $PASS passed, $FAIL failed"; exit 1 on any FAIL
#
# bash 3.2 safe (macOS /bin/bash). No RETURN traps, no associative arrays.

PASS=0
FAIL=0
HARNESS_RULE="${HARNESS_RULE:-──}"

ok()      { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad()     { FAIL=$((FAIL + 1)); echo "  FAIL $*" >&2; }
section() { echo; echo "$HARNESS_RULE $* $HARNESS_RULE"; }
say()     { printf '%s\n' "$*"; }
die()     { printf '%s: %s\n' "${SELF:-${0##*/}}" "$*" >&2; exit "${HARNESS_DIE_RC:-3}"; }

harness_cleanup() {
  [ -n "${TMP:-}" ] || return 0
  chmod -R u+w "$TMP" 2>/dev/null
  rm -rf "$TMP"
}

harness_tmpdir() {
  local t
  if [ -n "${1:-}" ]; then
    t="$(mktemp -d "${TMPDIR:-/tmp}/$1.XXXXXX")"
  else
    t="$(mktemp -d)"
  fi || { echo "harness_tmpdir: mktemp -d failed" >&2; return 1; }
  if [ -z "$t" ] || [ ! -d "$t" ]; then
    echo "harness_tmpdir: mktemp -d gave no directory ('$t')" >&2; return 1
  fi
  TMP="$t"
  trap harness_cleanup EXIT
}

harness_finish() {
  echo "$1: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ] || exit 1
}
