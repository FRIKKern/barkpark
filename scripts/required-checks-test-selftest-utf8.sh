# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-selftest-utf8.sh — §9 (second half) of scripts/required-checks.test.sh:
# verify --selftest in a real UTF-8 locale, LANG unset.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-selftest-utf8.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-selftest-utf8.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-selftest-utf8.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# The second arm of §9; its header, the reason the locale is a parameter, and
# rc9_arm / RC9_UTF8 (in scripts/required-checks-test-lib.sh) come first.
if [ -n "$RC9_UTF8" ]; then
  rc9_arm "LC_ALL=$RC9_UTF8 (LANG unset)" "$RC9_UTF8"
else
  bad "no UTF-8 locale on this host (tried en_US.UTF-8, C.UTF-8, en_US.utf8, C.utf8 against \`locale charmap\`), so the hostile arm never ran — 'the selftest survives a UTF-8 caller' would be asserted having been measured in C twice"
fi
