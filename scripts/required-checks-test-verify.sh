# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-verify.sh — §11, §11b of scripts/required-checks.test.sh:
# the hermetic half of §11 and the 4/4 collision across the verify boundary.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-verify.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-verify.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-verify.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "11 (hermetic half). the section-11 mutation is DERIVED, not typed"

# hgw2-s7's own slice gate is the bare `scripts/required-checks-verify.sh`, so
# full mode has to be meaningful on both sides of the flip: green on whatever
# the spec commits, and RED on a spec that disagrees with the live world.
# Asserted by mutation, never by reading the code.
#
# THE MUTATION DIRECTION IS DERIVED, NOT TYPED (honest-gates D77). This section
# used to write `jq '.enforced = true'`. That was correct for exactly as long as
# the committed spec said `false`: the moment hgw2-s7 commits `enforced: true`,
# `= true` produces a file BYTE-IDENTICAL to $SPEC, and the section then asserts
# that one file both passes (first clause) and fails (second) — a permanent,
# self-contradictory red on the very PR that installs protection. `|= not`
# always yields a genuinely different spec.
#
# AND THE EXPECTATION IS ERA-AWARE, because inverting the flag is only a
# falsifiable mutation in one direction. `enforced: false` used to be treated as
# a COMMITTED, reviewable state that full mode deliberately did not diff against
# live config — so post-flip the inverted (false) spec was asserted GREEN. That
# was the blindness, not a design (cch-w51-s6): full mode now reads live
# protection on that path too, so post-flip the inverted spec REDS and names
# what it found. The CONTENT mutation below — a required context live protection
# does not carry — stays as the second, independent falsifier, reached through
# the field that moves in both eras.
FULLMUT="$TMP/enforced-inverted.json"
jq '.enforced |= not' "$SPEC" > "$FULLMUT"
if [ "$(jq -c . "$FULLMUT")" = "$(jq -c . "$SPEC")" ]; then
  bad "the section-11 mutation is byte-identical to the committed spec — it would assert pass AND fail on one file"
else
  ok "the section-11 mutation is DERIVED (\`.enforced |= not\`) and differs from the committed spec in both eras"
fi


section "11b. the 4/4 COLLISION across the verify boundary, exercised in both directions"

# THE HAZARD, STATED BEFORE IT IS TESTED. Two files, one call, one integer:
#
#   scripts/required-checks-verify.sh   4 = RE-RUN   (every required context
#                                                     rendered; one concluded
#                                                     `cancelled`)
#   scripts/required-checks.test.sh     4 = HOLD     (an input could not be read)
#
# Those are not the same claim and they are not even the same KIND of claim: one
# is a verdict about a specific head that a re-run fixes, the other is this suite
# saying it has no verdict at all. A mapping written without noticing converts one
# into the other, and BOTH directions read plausibly in the output — "held" over
# a cancelled run, or "re-run it" over an outage. That is why the verifier's
# no-read code is 5 and never 4: the two vocabularies must not be able to touch.
#
# This section proves the separation from the actual binary rather than from the
# header, and it proves it in both directions with the ARM named for each exit.

# (a) THE RE-RUN ARM. A required context whose latest run concluded `cancelled`,
#     asked through --deadlock (the mode bp-merge.sh's pre-flight uses). Must be
#     4, and must NOT be a hold: nothing here failed to be read.
RC11B_CANCEL="$TMP/rc11b-cancelled.json"
jq -c --arg keep "$KEPT_CTX" '(.check_runs[] | select(.name == $keep)) |= (.conclusion = "cancelled" | .status = "completed")' \
  "$TMP/runs.json" > "$RC11B_CANCEL"
RC11B_A_OUT="$(bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$RC11B_CANCEL" --sha probe --deadlock 2>&1)" && RC11B_A=0 || RC11B_A=$?
if [ "$RC11B_A" -eq 4 ] && ! grep -q '^BLOCKED:' <<<"$RC11B_A_OUT"; then
  ok "(a) the RE-RUN arm: a cancelled required context exits 4 from verify and prints NO \`BLOCKED:\` line — it is a verdict about a head, and this suite must never route it to blocked()"
else
  bad "(a) the cancelled-required-context arm did not produce a clean RE-RUN (exit $RC11B_A, wanted 4; blocked line present: $(grep -c '^BLOCKED:' <<<"$RC11B_A_OUT" || true))"
fi

# (b) THE BLOCKED ARM. The identical invocation with a feed that cannot be read
#     at all. Must be 5. Same mode, same spec, same read-back — the ONLY thing
#     that changed is whether the input could be read, so a matching number here
#     cannot be borrowed from anything else in the command line.
RC11B_B_OUT="$(bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$TMP/rc11b-does-not-exist.json" --sha probe --deadlock 2>&1)" && RC11B_B=0 || RC11B_B=$?
if [ "$RC11B_B" -eq 5 ] && grep -q '^BLOCKED:' <<<"$RC11B_B_OUT"; then
  ok "(b) the BLOCKED arm: the SAME --deadlock call with an unreadable feed exits 5 and says so in its own word"
else
  bad "(b) an unreadable feed through --deadlock did not hold (exit $RC11B_B, wanted 5): $(tail -1 <<<"$RC11B_B_OUT")"
fi

# (c) THE SEPARATION, asserted from (a) and (b)'s own numbers rather than from
#     the headers. If a future edit ever unifies them, this reds before any
#     caller silently starts converting one into the other.
if [ "$RC11B_A" -ne "$RC11B_B" ] && [ "$RC11B_B" -ne 4 ]; then
  ok "(c) RE-RUN ($RC11B_A) and BLOCKED ($RC11B_B) are DIFFERENT integers out of verify, and BLOCKED is not 4 — this suite's own HOLD code cannot be produced by a cancelled run"
else
  bad "(c) verify's RE-RUN and BLOCKED collided (re-run=$RC11B_A, blocked=$RC11B_B) — a caller mapping 4 to this suite's HOLD would now convert a cancelled run into an outage report"
fi

# (d) AND THE TRANSLATION THIS FILE PERFORMS, exercised on the tallies rather
#     than described. The §11 live half routes verify's 5 to blocked() and
#     everything else nonzero to bad(). Replay both arms through that exact
#     shape against a scratch pair of counters and check which tally moved.
RC11B_P0=$PASS; RC11B_F0=$FAIL; RC11B_B0=$BLOCKED
# The two emitted lines below are §11b(d)'s own instrument, not findings: the
# counters are restored immediately after and the verdict is (d)'s ok/bad.
rc11b_route() { local m="§11b(d) ROUTING PROBE — not a finding, the tallies are restored two lines down"
  case "$1" in 0) ok "$m" ;; 5) blocked "$m" ;; *) bad "$m" ;; esac; }
rc11b_route "$RC11B_A"
RC11B_A_F=$((FAIL - RC11B_F0)); RC11B_A_B=$((BLOCKED - RC11B_B0))
rc11b_route "$RC11B_B"
RC11B_B_F=$((FAIL - RC11B_F0 - RC11B_A_F)); RC11B_B_B=$((BLOCKED - RC11B_B0 - RC11B_A_B))
PASS=$RC11B_P0; FAIL=$RC11B_F0; BLOCKED=$RC11B_B0
if [ "$RC11B_A_F" -eq 1 ] && [ "$RC11B_A_B" -eq 0 ] && [ "$RC11B_B_F" -eq 0 ] && [ "$RC11B_B_B" -eq 1 ]; then
  ok "(d) the translation holds on the TALLIES: verify's RE-RUN(4) increments failed and not blocked, verify's BLOCKED(5) increments blocked and not failed — so \`0 failed\` can never hide an outage and a hold can never absorb a real verdict"
else
  bad "(d) the §11 routing shape mis-tallies (re-run -> failed+$RC11B_A_F blocked+$RC11B_A_B; blocked -> failed+$RC11B_B_F blocked+$RC11B_B_B)"
fi
