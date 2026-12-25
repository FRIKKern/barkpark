# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-selftest-utf8.sh — §9 (second half) (verify --selftest in a real UTF-8 locale, LANG unset)
if [ -z "${BASH_VERSION:-}" ] || [ -z "${RC_SUITE:-}" ]; then echo "required-checks-test-selftest-utf8.sh: module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2; fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-selftest-utf8.sh: POSIX mode unsupported; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac

# The second arm of §9; its header, the reason the locale is a parameter, and
# rc9_arm / RC9_UTF8 (in scripts/required-checks-test-lib.sh) come first.
if [ -n "$RC9_UTF8" ]; then
  rc9_arm "LC_ALL=$RC9_UTF8 (LANG unset)" "$RC9_UTF8"
else
  bad "no UTF-8 locale on this host (tried en_US.UTF-8, C.UTF-8, en_US.utf8, C.utf8 against \`locale charmap\`), so the hostile arm never ran — 'the selftest survives a UTF-8 caller' would be asserted having been measured in C twice"
fi
