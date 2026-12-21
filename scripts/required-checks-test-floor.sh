# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-floor.sh — §12, §13 of scripts/required-checks.test.sh:
# the superset floor, and the `gh pr merge --admin` prose ratchet.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-floor.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-floor.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-floor.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 12. the superset floor ══════════════════════════════════════════════════

section "12. the cardinality floor refuses a SWAP that a count floor waves through"

# FLOOR (the path of scripts/required-checks-floor.sh) is set by the suite:
# §14f drives the same floor from another lane.

# HERMETIC ON PURPOSE: the harness drives the floor through `--reference`
# fixtures. CI checks out at depth 1 and `git show origin/main:…` is not
# guaranteed to resolve there, and a harness that needs a remote ref is a
# harness CI eventually skips. The DEFAULT reference — the one that matters in
# anger — is asserted separately, below, by reading the script.
cat > "$TMP/floor-ref.json" <<'JSON'
{ "protection": { "required_status_checks": { "strict": false, "checks": [
  { "context": "Elixir gate", "app_id": 15368 },
  { "context": "PR references an active task", "app_id": 15368 }
] } } }
JSON

floor() { # candidate [extra args…] -> prints output, returns the floor's rc
  local cand="$1"; shift
  bash "$FLOOR" --reference "$TMP/floor-ref.json" "$@" "$cand" 2>&1
}

# (a) THE PASS CASE. Identical set, identical app_ids.
cp "$TMP/floor-ref.json" "$TMP/floor-same.json"
FOUT="$(floor "$TMP/floor-same.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ] && grep -q "FLOOR OK" <<<"$FOUT"; then
  ok "the floor PASSES a candidate identical to the reference (exit 0)"
else
  bad "the floor did not pass an identical candidate (exit $FRC): $(head -2 <<<"$FOUT")"
fi

# (b) THE REFUSE CASE, and it is the specimen a count floor cannot see: two
#     contexts in, two out, and the only blocking gate has been replaced by a
#     continue-on-error one.
cat > "$TMP/floor-swap.json" <<'JSON'
{ "protection": { "required_status_checks": { "strict": false, "checks": [
  { "context": "PR references an active task", "app_id": 15368 },
  { "context": "Boundary gate (advisory)", "app_id": 15368 }
] } } }
JSON
FOUT="$(floor "$TMP/floor-swap.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && grep -q "LOST  Elixir gate" <<<"$FOUT"; then
  ok "the floor REFUSES a same-COUNT swap and names the lost gate (exit 1) — a \`>= 2\` floor passes this specimen"
else
  bad "the floor did not refuse the swap specimen (exit $FRC): $(head -3 <<<"$FOUT")"
fi
# The count really is equal, so the assertion above is about the SET and not
# secretly about the length. Stated as an assertion so it cannot rot.
if [ "$(jq '.protection.required_status_checks.checks | length' "$TMP/floor-swap.json")" \
   = "$(jq '.protection.required_status_checks.checks | length' "$TMP/floor-ref.json")" ]; then
  ok "…and the swap specimen has the SAME cardinality as the reference (so a count floor is proven insufficient, not merely asserted)"
else
  bad "the swap specimen changed the count — it no longer proves what it claims"
fi

# (c) app_id weakening is a loss too: `null` means "any app with checks:write".
jq '.protection.required_status_checks.checks[0].app_id = null' "$TMP/floor-ref.json" > "$TMP/floor-nullapp.json"
FOUT="$(floor "$TMP/floor-nullapp.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ]; then
  ok "the floor REFUSES an app_id weakened to null (the name survives; the pin does not)"
else
  bad "the floor accepted app_id:null (exit $FRC)"
fi

# (d) growth is LOUD and non-zero-unless-acknowledged (D69).
jq '.protection.required_status_checks.checks += [{"context":"Doc budgets + anchors","app_id":15368}]' \
  "$TMP/floor-ref.json" > "$TMP/floor-grow.json"
FOUT="$(floor "$TMP/floor-grow.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 2 ] && grep -q "ADDED  Doc budgets + anchors" <<<"$FOUT"; then
  ok "the floor exits 2 on GROWTH and names the added context (a promoted check is a decision, not a detail)"
else
  bad "growth did not exit 2 with the added name (exit $FRC): $(head -3 <<<"$FOUT")"
fi
FOUT="$(floor "$TMP/floor-grow.json" --acknowledge-growth)" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ]; then
  ok "…and --acknowledge-growth clears it (the only OTHER way is a per-PR, per-name allow row — proven by the --selftest below)"
else
  bad "--acknowledge-growth did not clear the growth exit (exit $FRC)"
fi

# (d2) the allow rows (.github/required-checks-growth.allow) are NARROW: one PR,
#      one name per row, and an unlisted name still reds. The floor carries the
#      arms itself, mutation proof included; this runs them on every spec-gate run.
FOUT="$(env -u GITHUB_REF bash "$FLOOR" --selftest 2>&1)" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ] && grep -q "selftest: all arms passed" <<<"$FOUT"; then
  ok "the floor's --selftest passes: $(grep -c '^ok ' <<<"$FOUT") arm(s) — a growth row clears only its own PR's named contexts, and a fourth unlisted name still exits 2"
else
  bad "the floor's --selftest failed (exit $FRC): $(grep -m3 '^FAIL' <<<"$FOUT")"
fi

# (e) an unreadable reference FAILS. This is the clause that keeps the floor
#     from degrading into "nothing to compare against, so pass".
FOUT="$(floor "$TMP/floor-same.json" --reference "$TMP/no-such-reference.json")" && FRC=0 || FRC=$?
if [ "$FRC" -ne 0 ]; then
  ok "an unreadable reference FAILS (never a vacuous pass)"
else
  bad "an unreadable reference passed"
fi

# (f) the DEFAULT reference is git, not the worktree — the whole reason the
#     floor is not vacuous on the PR that rewrites the spec.
if grep -q 'git -C "\$REPO_ROOT" show "\$REF_REV:\$SPEC_PATH"' "$FLOOR" \
   && grep -q 'REF_REV="origin/main"' "$FLOOR"; then
  ok "the floor's DEFAULT reference is \`git show origin/main:.github/required-checks.json\`, never the worktree copy the PR rewrites"
else
  bad "the floor no longer defaults to reading its reference out of git — it would compare the candidate to itself"
fi

# (g) and the floor lives OUTSIDE the generator and OUTSIDE verify, deliberately.
#     Inside the generator it would run against the harness fixture shape that
#     section 3 builds and refuse it; inside verify it has no second reference,
#     because verify treats the committed spec AS truth.
#     CODE ONLY, not prose: both files legitimately DISCUSS the floor in their
#     headers (the generator's emit path points at it as the brake on a silent
#     shrink), and a grep that counts a comment as a call site makes writing down
#     why something is not wired indistinguishable from wiring it.
floor_call_sites() { # [extra file…]
  { printf '%s\n' "$GEN" "$VERIFY" "$@"; } \
    | while IFS= read -r f; do sed 's/#.*//' "$f" | grep -Hn --label="$f" "required-checks-floor" || true; done
}
if [ -z "$(floor_call_sites)" ]; then
  ok "the floor is CALLED by neither the generator nor verify (it needs a second reference; those two have none)"
else
  bad "the floor has been wired into the generator or verify — see the header for why that cannot work: $(floor_call_sites | head -1)"
fi
# …and the scan can see a call. Same function, one extra file — never a second
# copy of the grep, which would prove nothing about the first.
FLOOR_CANARY="$TMP/floor-canary.sh"
printf 'bash "$REPO_ROOT/scripts/required-checks-floor.sh" "$SPEC"\n' > "$FLOOR_CANARY"
if grep -q 'floor-canary' <<<"$(floor_call_sites "$FLOOR_CANARY")"; then
  ok "…and that scan FIRES on a planted floor call (mutation-proven able to fail, not a grep that only passes)"
else
  bad "the floor call-site scan did not fire on the planted canary"
fi

# ── 12b. the floor holds `_readme` and `enforced` too ────────────────────────
#
# THE BLINDNESS THIS DELETES, measured before it was written:
# `grep -c '_readme\|enforced' scripts/required-checks-floor.sh` returned 0, and
# a candidate identical to the committed spec except `_readme: ["gone"]` and
# `enforced: false` printed `FLOOR OK … identical on context AND app_id`, exit 0.
#
# Every specimen below keeps the CONTEXT SET EXACTLY EQUAL to the reference, so
# none of them can be caught by the superset comparison §12 already asserts —
# that equality is itself an assertion, not a comment, so it cannot rot into a
# test that secretly re-proves the old clause.
#
# HERMETIC, and driven through `--reference` for the same reason §12 is: a
# harness that needs `origin/main` to resolve is a harness a depth-1 CI checkout
# eventually skips.
cat > "$TMP/floor-ref-doc.json" <<'JSON'
{ "enforced": true,
  "_readme": [
    "GENERATED by a fixture — never hand-edit a context string.",
    "THE FLOOR IS A SEPARATE ARTIFACT, and regenerating this file without it is how the required set silently shrinks.",
    "EXCLUSIONS ARE WHAT THE SAMPLE SAW, never a complete census.",
    "MERGE PROTOCOL: scripts/bp-merge.sh, argument-free, from the PR branch's own worktree."
  ],
  "protection": { "required_status_checks": { "strict": false, "checks": [
    { "context": "Elixir gate", "app_id": 15368 },
    { "context": "PR references an active task", "app_id": 15368 }
  ] } } }
JSON

floor_doc() { # candidate [extra args…] -> prints output, returns the floor's rc
  local cand="$1"; shift
  bash "$FLOOR" --reference "$TMP/floor-ref-doc.json" "$@" "$cand" 2>&1
}

# (h) THE PASS CASE, and the PASS LINE MUST NAME WHAT IT CHECKED. A summary that
#     says "identical on context AND app_id" while not looking at `_readme` is
#     how this script read as more thorough than it was for its whole life.
cp "$TMP/floor-ref-doc.json" "$TMP/floor-same-doc.json"
FOUT="$(floor_doc "$TMP/floor-same-doc.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ] && grep -q "FLOOR OK" <<<"$FOUT" \
   && grep -q "4 committed _readme" <<<"$FOUT" && grep -q "enforced still true" <<<"$FOUT"; then
  ok "the floor PASSES an identical candidate and its PASS line NAMES the _readme and enforced axes it checked"
else
  bad "the pass line did not account for _readme/enforced (exit $FRC): $(head -2 <<<"$FOUT")"
fi

# (i) THE CLOBBER. `_readme` replaced wholesale, contexts untouched, enforced
#     untouched. This is the specimen that was FLOOR OK before this clause.
jq '._readme = ["regenerated: one stub paragraph"]' "$TMP/floor-ref-doc.json" > "$TMP/floor-readme-clobber.json"
if [ "$(jq -cS '.protection' "$TMP/floor-readme-clobber.json")" = "$(jq -cS '.protection' "$TMP/floor-ref-doc.json")" ]; then
  ok "…and the clobber specimen's protection block is BYTE-IDENTICAL to the reference (so the superset comparison provably cannot catch it)"
else
  bad "the clobber specimen changed the contexts — it no longer proves the _readme clause is what caught it"
fi
FOUT="$(floor_doc "$TMP/floor-readme-clobber.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && grep -q "README LOST" <<<"$FOUT" && grep -q "LOST README  THE FLOOR IS A SEPARATE ARTIFACT" <<<"$FOUT"; then
  ok "the floor REFUSES a candidate that drops committed _readme entries (exit 1) and NAMES the dropped paragraph"
else
  bad "the floor did not refuse the _readme clobber (exit $FRC): $(head -3 <<<"$FOUT")"
fi

# …and a single dropped paragraph is caught too, not only a wholesale replace:
# the generator's realistic shape is a MERGE that loses one entry, not four.
jq '._readme = [._readme[0], ._readme[2], ._readme[3]]' "$TMP/floor-ref-doc.json" > "$TMP/floor-readme-one.json"
FOUT="$(floor_doc "$TMP/floor-readme-one.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && grep -q "LOST README  THE FLOOR IS A SEPARATE ARTIFACT" <<<"$FOUT"; then
  ok "…and ONE dropped paragraph out of four is enough (the realistic merge-shape loss, not just the wholesale replace)"
else
  bad "the floor waved through a single dropped _readme entry (exit $FRC): $(head -3 <<<"$FOUT")"
fi

# MUTATION PROOF for the _readme refusal: blank the clause on a COPY and the
# SAME clobber specimen must sail through to FLOOR OK. Without this, the two
# assertions above pass on any refusal at all.
FLOOR_NOREADME="$TMP/floor-noreadme.sh"
sed -E 's|^.*# README-LOSS CLAUSE$|  readme_lost="" # README-LOSS CLAUSE REMOVED|' "$FLOOR" > "$FLOOR_NOREADME"
if [ "$(grep -c 'README-LOSS CLAUSE REMOVED' "$FLOOR_NOREADME")" -eq 1 ]; then
  ok "the _readme mutation applies EXACTLY ONCE (an anchor that matched zero or many lines proves nothing)"
else
  bad "the _readme mutation applied $(grep -c 'README-LOSS CLAUSE REMOVED' "$FLOOR_NOREADME") time(s) — the proof below would be vacuous"
fi
MOUT="$(bash "$FLOOR_NOREADME" --reference "$TMP/floor-ref-doc.json" "$TMP/floor-readme-clobber.json" 2>&1)" && MRC=0 || MRC=$?
if [ "$MRC" -eq 0 ] && grep -q "FLOOR OK" <<<"$MOUT"; then
  ok "…and WITHOUT it the same clobber is FLOOR OK again (mutation-proven able to fail — this is the pre-fix behaviour, reproduced)"
else
  bad "the un-clauses floor still refused the clobber (exit $MRC) — something else is catching it: $(head -2 <<<"$MOUT")"
fi

# (j) `enforced` true → false. Contexts and `_readme` both untouched.
jq '.enforced = false' "$TMP/floor-ref-doc.json" > "$TMP/floor-unenforced.json"
FOUT="$(floor_doc "$TMP/floor-unenforced.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && grep -q "ENFORCED REGRESSED" <<<"$FOUT"; then
  ok "the floor REFUSES enforced true→false (exit 1) — the flip that makes verify's live-protection diff skip itself"
else
  bad "the floor accepted an enforced downgrade (exit $FRC): $(head -3 <<<"$FOUT")"
fi
# DELETING the field is the same downgrade wearing a different hat, and a guard
# that only compares `false` lets the deletion through.
jq 'del(.enforced)' "$TMP/floor-ref-doc.json" > "$TMP/floor-noenforced.json"
FOUT="$(floor_doc "$TMP/floor-noenforced.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && grep -q "the candidate says absent" <<<"$FOUT"; then
  ok "…and DELETING enforced is refused too, and named as absent rather than reported as false"
else
  bad "a candidate with no enforced field passed the enforcement floor (exit $FRC): $(head -3 <<<"$FOUT")"
fi

# MUTATION PROOF for the enforcement refusal.
FLOOR_NOENF="$TMP/floor-noenf.sh"
sed -E 's|^.*# ENFORCED-REGRESSION CLAUSE$|  enforced_regressed=0 # ENFORCED-REGRESSION CLAUSE REMOVED|' "$FLOOR" > "$FLOOR_NOENF"
if [ "$(grep -c 'ENFORCED-REGRESSION CLAUSE REMOVED' "$FLOOR_NOENF")" -eq 1 ]; then
  ok "the enforced mutation applies EXACTLY ONCE"
else
  bad "the enforced mutation applied $(grep -c 'ENFORCED-REGRESSION CLAUSE REMOVED' "$FLOOR_NOENF") time(s) — the proof below would be vacuous"
fi
MOUT="$(bash "$FLOOR_NOENF" --reference "$TMP/floor-ref-doc.json" "$TMP/floor-unenforced.json" 2>&1)" && MRC=0 || MRC=$?
if [ "$MRC" -eq 0 ] && grep -q "FLOOR OK" <<<"$MOUT"; then
  ok "…and WITHOUT it the enforced:false candidate is FLOOR OK again (mutation-proven able to fail)"
else
  bad "the un-clauses floor still refused enforced:false (exit $MRC): $(head -2 <<<"$MOUT")"
fi

# (k) NEITHER CLAUSE MAY RED THE IMPROVING DIRECTION. A guard that refuses every
#     edit is a guard nobody keeps: ADDING a paragraph and turning enforcement ON
#     are the two shapes that must stay silent, and a floor that reddened them
#     would be quietly reverted the first time someone documented something.
jq '._readme += ["a NEW paragraph a human wrote this wave"]' "$TMP/floor-ref-doc.json" > "$TMP/floor-readme-grown.json"
FOUT="$(floor_doc "$TMP/floor-readme-grown.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ] && grep -q "FLOOR OK" <<<"$FOUT"; then
  ok "ADDING an _readme paragraph is not growth and not a breach — more explanation is never a downgrade (exit 0)"
else
  bad "the floor reddened an ADDED _readme paragraph (exit $FRC): $(head -3 <<<"$FOUT")"
fi
jq '.enforced = false' "$TMP/floor-ref-doc.json" > "$TMP/floor-ref-off.json"
FOUT="$(bash "$FLOOR" --reference "$TMP/floor-ref-off.json" "$TMP/floor-ref-doc.json" 2>&1)" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ]; then
  ok "…and enforced false→true PASSES: the floor holds the direction that is a loss, not every change"
else
  bad "the floor refused an enforcement UPGRADE (exit $FRC): $(head -3 <<<"$FOUT")"
fi

# (l) A reference that carries neither field floors neither — and SAYS so. This
#     is what keeps §12's own fixtures (which have no `_readme` and no
#     `enforced`) from turning into a vacuous pass that reads like a real one.
FOUT="$(floor "$TMP/floor-same.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 0 ] && grep -q "the reference carries no _readme, so none is floored" <<<"$FOUT" \
   && grep -q "the reference does not say enforced=true" <<<"$FOUT"; then
  ok "a reference with no _readme and no enforced floors neither, and the PASS line SAYS which axes it did not check"
else
  bad "the floor implied it checked _readme/enforced against a reference that carries neither: $(head -2 <<<"$FOUT")"
fi

# (m) A USAGE ERROR IS NOT A VERDICT. Typed with no candidate, the floor used to
#     answer `FAIL: no candidate spec given` at exit 1 — the same word and the
#     same code as a LOST required context, i.e. a did-not-run rendered as the
#     most alarming finding this repo can produce. Both halves are pinned: the
#     code must not be 1 (or 2, which apply.sh reads as acknowledgeable growth),
#     and the message must not open with the word this suite's gates use for a
#     measured breach.
UOUT="$(bash "$FLOOR" 2>&1)" && URC=0 || URC=$?
if [ "$URC" -ne 0 ] && [ "$URC" -ne 1 ] && [ "$URC" -ne 2 ]; then
  ok "the floor with NO candidate exits $URC — not 0, not 1 (LOSS), not 2 (GROWTH): a usage error is its own outcome"
else
  bad "the floor's usage error exits $URC, which collides with a measured verdict: $(head -1 <<<"$UOUT")"
fi
if ! grep -qE '^FAIL' <<<"$UOUT"; then
  ok "…and it does not open with FAIL, the word this repo's gates use for a measured breach"
else
  bad "the floor still answers a usage error with the word FAIL: $(head -1 <<<"$UOUT")"
fi
# An unknown flag and a value-taking flag with no value are the same class. The
# latter used to die on `set -u` unbound-variable at exit 1 with no usable message.
for BADARGS in "--bogus-flag" "--reference"; do
  # shellcheck disable=SC2086
  UOUT="$(bash "$FLOOR" $BADARGS 2>&1)" && URC=0 || URC=$?
  if [ "$URC" -eq 64 ]; then
    ok "\`$BADARGS\` is a usage error too (exit 64), not an unbound-variable death at 1"
  else
    bad "\`$BADARGS\` exited $URC: $(head -1 <<<"$UOUT")"
  fi
done
# NON-VACUITY, and it is the arm that matters: the split must not have silenced
# a real breach. §12(b) already proved the swap reds — re-assert here that the
# LOSS code is still 1 and distinguishable from the usage code above.
FOUT="$(floor "$TMP/floor-swap.json")" && FRC=0 || FRC=$?
if [ "$FRC" -eq 1 ] && [ "$FRC" -ne "$URC" ]; then
  ok "…and a GENUINE breach still exits 1, distinct from the usage code (the fix did not silence the gate)"
else
  bad "the breach exit is now $FRC — the usage split moved a real verdict"
fi
# The same split, on the four siblings it was derived onto. Each must answer an
# unknown flag with 64 rather than the code its own verdicts use.
for SIB in required-checks-apply.sh required-checks-verify.sh \
           required-checks-generate.sh registration-deadlock-sweep.sh; do
  UOUT="$(bash "$REPO_ROOT/scripts/$SIB" --bogus-flag 2>&1)" && URC=0 || URC=$?
  if [ "$URC" -eq 64 ] && ! grep -qE '^FAIL' <<<"$UOUT"; then
    ok "$SIB answers an unknown flag with a usage error (exit 64), not its verdict code"
  else
    bad "$SIB exited $URC on an unknown flag: $(head -1 <<<"$UOUT")"
  fi
done

# ═══ 13. the prose ratchet ═══════════════════════════════════════════════════

section "13. no in-repo prose teaches \`gh pr merge --admin\` any more"

# THE POINT: `--admin` is not forbidden, and this is not a spelling rule. Under
# `enforce_admins: true` the flag simply does nothing — the server decides — so
# prose that TEACHES it as the merge protocol sends every agent in the fleet at
# a verb that now refuses. The replacement is an artifact, and the ratchet's job
# is to keep the pointer pointing: scripts/bp-merge.sh.
#
# SCOPE, and every exemption is a measured one rather than a convenience:
#   *.md only                      — prose is the thing that teaches
#   .github/workflows/elixir.yml   — DESCRIPTIVE of the deadlock refusal
#                                    ("even `gh pr merge --admin` is refused"),
#                                    which the flip makes MORE true. Not prose,
#                                    and not scanned: this rule is `*.md`.
#   scripts/bp-merge.test.sh:114+  — the existing ratchet's own implementation.
#                                    Same reason, same non-.md scope.
#   scripts/bp-vercel-quick-setup.sh — `--admin-token`, an unrelated flag.
#   tooling/grip/ledger/**         — DATED RECORDS of what was measured on a
#                                    given day. Rewriting a record to match
#                                    today's policy is falsifying it.
#   .claude/workflows/*charter.md  — the D-entries are the measurements this
#                                    epic is made of; D17 and D40 exist
#                                    precisely to say what `--admin` did.
#
# ONE scan, driven twice. The canary run below appends an extra path to the
# SAME function rather than re-typing the grep — a mutation proof against a
# second copy of the pattern proves nothing about the first.
prose_admin_hits() { # [extra path…]
  {
    ( cd "$REPO_ROOT" && git ls-files -- '*.md' )
    printf '%s\n' "$@"
  } \
    | grep -v '^$' \
    | grep -v '^tooling/grip/ledger/' \
    | grep -v '^\.claude/workflows/.*charter\.md$' \
    | ( cd "$REPO_ROOT" && tr '\n' '\0' | xargs -0 grep -nHE 'gh pr merge[^`]*--admin' 2>/dev/null ) || true
}

PROSE_HITS="$(prose_admin_hits)"
if [ -z "$PROSE_HITS" ]; then
  ok "no non-exempt *.md teaches \`gh pr merge … --admin\` — the pointer is scripts/bp-merge.sh"
else
  bad "prose still teaches the abolished verb:"
  printf '%s\n' "$PROSE_HITS" | sed 's/^/       /' >&2
fi

# MUTATION PROOF: the ratchet above is a grep, and a grep that matches nothing
# is indistinguishable from a grep that is broken. So plant the folklore in a
# file the scan actually covers and watch it fire.
#
# The scan above carries `-H` for THIS assertion's sake, matching §18's `-nHE`.
# grep omits the filename prefix when it is handed exactly ONE file, so without
# `-H` the canary line comes back as `1:poll checks + …` with no path and the
# `grep -q 'ratchet-canary'` below MISSES — the match was found, the assertion
# reported it broken. That made this mutation proof silently dependent on the
# tracked corpus being >= 2 files: it defeats itself on a one-file corpus and
# on any tree where git tracks nothing (see the object-database refusal above).
RATCHET_CANARY="$TMP/ratchet-canary.md"
printf 'poll checks + `gh pr merge --squash --admin` once the gate passes\n' > "$RATCHET_CANARY"
CANARY_HITS="$(prose_admin_hits "$RATCHET_CANARY")"
if grep -q 'ratchet-canary' <<<"$CANARY_HITS"; then
  ok "…and the ratchet FIRES on a planted \`gh pr merge --squash --admin\` (mutation-proven able to fail)"
else
  bad "the ratchet did not fire on the planted canary — it is a grep that can only pass"
fi
