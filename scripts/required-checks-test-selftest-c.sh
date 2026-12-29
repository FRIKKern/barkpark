# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-selftest-c.sh — §9 (first half) (verify --selftest under LC_ALL=C)
if [ -z "${BASH_VERSION:-}" ] || [ -z "${RC_SUITE:-}" ]; then echo "required-checks-test-selftest-c.sh: module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2; fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-selftest-c.sh: POSIX mode unsupported; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac

section "9. verify --selftest is itself green — in C AND in a real UTF-8 locale"

# WHY THE LOCALE IS A PARAMETER OF THIS SECTION AND NOT INHERITED (2026-09-11).
# This section used to run the selftest exactly once, in whatever locale the
# caller happened to have. Two gates workers then measured the same clean
# origin/main tree reading GREEN under LC_ALL=C and RED under en_US.UTF-8: the
# tracked corpus carries a byte that is not valid UTF-8, BWK awk aborts the
# whole advisory-prose scan on it with "towc: multibyte conversion failure",
# and the `sed` that reads the clause count below then died on that error text
# with "RE error: illegal byte sequence" — so the run did not even reach a
# `bad`, it died mid-section. required-checks-verify.sh now pins LC_ALL=C for
# its own text tools (see the locale-pin block at the top of that file, which
# the merge-truth awk at `env LC_ALL=C awk` has modelled since cch-w34). An
# INHERITED locale cannot hold that pin honest: CI and this file's own gate run
# in C, so a regression would surface only in an operator's interactive shell,
# where it reads as a red on a tree they did not touch. One arm is therefore
# deliberately hostile, and it is hostile no matter how the suite was invoked.

rc9_arm "LC_ALL=C" "C"

# The UTF-8 arm of this section is required-checks-test-selftest-utf8.sh, the
# next arm in suite order: the two full selftests are the slowest clauses in the
# suite and run in different lanes. rc9_arm and RC9_UTF8 are in the lib.
