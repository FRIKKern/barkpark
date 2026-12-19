# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-demotion.sh — §15–§17 of scripts/required-checks.test.sh:
# S6 leaf demotion, the deadlock sweep, S7 holds.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-demotion.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-demotion.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-demotion.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "15. S6 LEAF DEMOTION — an excluded aggregator takes its \`needs\` upstreams DOWN with it, never up"

# THE FIXTURE IS THE SYNTHETIC AGGREGATOR BUILT IN §14b, not `Security gate` and
# its three real leaves. The property under test is a RELATION between stages —
# a name excluded by S5 must take its `needs:` upstreams DOWN through S6 rather
# than leave them to sail into the spec — and nothing in it is about security
# scanning. Keyed to a live workflow, this section made .github/workflows/
# security.yml's `on:` block a load-bearing input to a stage-relation proof:
# removing its `pull_request` trigger reclassifies the aggregator to S4, the
# `exclude … S5 RED ON MAIN` line never appears, and all four clauses below red
# with a message naming neither the workflow nor the edit. See the header over
# SYNAGG in §14b for the full ground.
SYNARGS_RED=(--workflows "$SEEDWF" --fixture-dir "$SYNFIX_RED"
             --merge-base "$SPEC" --sha e34031104 --sha f69cfb1f6)
S6_OUT="$(bash "$GEN" "${SYNARGS_RED[@]}" "${ACK[@]}" --explain 2>&1 || true)"
if grep -qF "exclude  $SYNAGG  — S5 RED ON MAIN" <<<"$S6_OUT"; then
  ok "the aggregator itself is excluded S5 RED ON MAIN (the precondition the demotion hangs off)"
else
  bad "'$SYNAGG' was not excluded as S5 RED ON MAIN — section 15's premise is gone: $(grep -m1 -F "$SYNAGG" <<<"$S6_OUT")"
fi
for leaf in "$SYNL1" "$SYNL2"; do
  if grep -qF "exclude  $leaf  — S6 LEAF OF AN EXCLUDED AGGREGATOR ($SYNAGG)" <<<"$S6_OUT"; then
    ok "S6 demotes '$leaf', naming the aggregator that took it down"
  else
    bad "S6 did not demote '$leaf': $(grep -m1 -F "$leaf" <<<"$S6_OUT")"
  fi
done

# MUTATION: remove the demotion pass and the SAME fixture must promote all three
# — S3 subsumption is computed against survivors, so with the aggregator gone its
# leaves are subsumed by nothing and sail straight into the spec.
NOS6="$TMP/gen-nos6.sh"
sed 's/^  if \[ -n "\$demoted" \]; then$/  if false; then # S6 REMOVED/' "$GEN" > "$NOS6"
if grep -q 'S6 REMOVED' "$NOS6" && ! grep -q '^  if \[ -n "\$demoted" \]; then$' "$NOS6"; then
  ok "the S6 mutation applies: a copy of the generator skips the demotion pass, and the original guard line is GONE from the copy"
else
  bad "the S6 mutation did not apply — the pass's guard moved, so the proof below is vacuous"
fi
# `--expect-promoted` on the three leaves: without S6 this mutant SELECTS names
# the committed spec holds out, which the exclusion arm (§14b) correctly refuses
# as a contradiction. Acknowledging it is what lets the assertion below read the
# emit — and it is also the shape of the accident: the flags name exactly the
# three contexts a missing demotion pass would have registered.
# THE ACKNOWLEDGEMENTS ARE DERIVED, NEVER LISTED (and this is the same lesson
# the fixture itself is here for). The mutant necessarily promotes every leaf of
# every aggregator the shipped run demotes — today that includes the three real
# `Security gate` leaves the committed spec holds out, which §14b correctly
# refuses as a required/excluded CONTRADICTION. Typing those three names here
# would put the live workflow straight back into this section by the back door:
# a venue edit changes which real leaves the mutant promotes, and a hard-coded
# list reds with a message naming neither the workflow nor the edit. So the
# mutant is run ONCE as a probe and its own `STALE` lines become the flags —
# whatever they turn out to be, including none at all.
NOS6_PROBE="$(bash "$NOS6" "${SYNARGS_RED[@]}" "${ACK[@]}" --out "$TMP/nos6-probe.json" 2>&1 || true)"
NOS6_ACK=()
while IFS= read -r _nos6n; do
  [ -n "$_nos6n" ] || continue
  NOS6_ACK+=(--expect-promoted "$_nos6n")
done <<EOF
$(sed -n 's/^  STALE \(.*\)  \[this run SELECTED it as REQUIRED.*$/\1/p' <<<"$NOS6_PROBE")
EOF
# …and the derivation is CHECKED, not narrated. Every name it produced must be
# one the COMMITTED spec actually holds out — that is what `STALE` means — and
# the flag count must be twice the name count, because a `--expect-promoted`
# that lost its value would silently acknowledge the WRONG name.
NOS6_STALE_N="$(sed -n 's/^  STALE \(.*\)  \[this run SELECTED it as REQUIRED.*$/\1/p' <<<"$NOS6_PROBE" | grep -c . || true)"
NOS6_ACK_BAD=""
# The array is 0-indexed and alternates flag/value, so the VALUES are the odd
# slots — reading the even ones would compare "--expect-promoted" to the ledger.
_nos6i=1
while [ "$_nos6i" -lt "${#NOS6_ACK[@]}" ]; do
  _nos6n="${NOS6_ACK[$_nos6i]}"
  jq -e --arg c "$_nos6n" '[.exclusions[].context] | index($c)' "$SPEC" >/dev/null 2>&1 \
    || NOS6_ACK_BAD="$NOS6_ACK_BAD [$_nos6n]"
  _nos6i=$((_nos6i + 2))
done
if [ "${#NOS6_ACK[@]}" -eq "$((NOS6_STALE_N * 2))" ] && [ -z "$NOS6_ACK_BAD" ]; then
  ok "the mutant's own refusal supplies its acknowledgements: $NOS6_STALE_N name(s) read off its \`STALE\` lines, every one of them a context the committed spec holds out, none typed here — a venue edit changes this number instead of reddening the section"
else
  bad "the derived acknowledgements do not add up (${#NOS6_ACK[@]} flags for $NOS6_STALE_N name(s); not committed exclusions:${NOS6_ACK_BAD:- none}) — the emit below would acknowledge the wrong names"
fi
emit_spec "$TMP/nos6-spec.json" \
  bash "$NOS6" "${SYNARGS_RED[@]}" "${ACK[@]}" ${NOS6_ACK[@]+"${NOS6_ACK[@]}"} \
  --out "$TMP/nos6-spec.json" || true
if jq -e --arg l1 "$SYNL1" --arg l2 "$SYNL2" \
     '[.protection.required_status_checks.checks[].context] as $c
      | ($c | index($l1)) and ($c | index($l2))' \
     "$TMP/nos6-spec.json" >/dev/null 2>&1; then
  ok "…and without S6 the identical fixture PROMOTES both synthetic leaves into the spec (mutation-proven able to fail)"
else
  fail_emit "$(why_emit "the un-demoted spec did not promote the leaves: $(jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/nos6-spec.json" 2>&1)")"
fi
# …and the aggregator itself stays OUT of that mutant spec. Without this the
# clause above is satisfied by a run that simply required everything, which is
# the opposite of the inversion S6 exists to prevent.
if jq -e --arg a "$SYNAGG" '[.protection.required_status_checks.checks[].context] | index($a) | not' \
     "$TMP/nos6-spec.json" >/dev/null 2>&1; then
  ok "…while the EXCLUDED aggregator is still absent from it — the mutant re-implements the aggregator at leaf granularity, which is precisely the inversion S6 prevents"
else
  fail_emit "$(why_emit "the un-demoted spec required the aggregator too, so the promotion above is not the S6 inversion")"
fi

section "16. the deadlock sweep's predicate is TWO-SIDED — a PR that is already stuck is not a casualty of the flip"

SWEEP="$REPO_ROOT/scripts/registration-deadlock-sweep.sh"
SWF="$TMP/sweep-fixtures"
mkdir -p "$SWF"
# HERMETIC BASELINE, for the reason §12 already wrote down two hundred lines
# above and this section originally ignored: CI checks out at depth 1 and the
# remote-tracking ref `origin/main` OFTEN DOES NOT EXIST on a runner at all —
# actions/checkout fetches the PR ref. The first draft of this section did
# `git show origin/main:…` and died with `fatal: invalid object name
# 'origin/main'` on every PR, reding a job that is green on main. So the
# baseline is a literal fixture and reaches the sweep through --ref-file, the
# same harness seam the floor exposes as --reference.
#
# The candidate adds ONE SYNTHETIC name over that baseline. Synthetic on
# purpose: no real registration can ever make this name stop being new, so the
# section cannot rot the way a real name would. Built from the BASELINE, not
# the worktree spec — the sweep's "newly proposed" set is candidate minus
# baseline, so a candidate derived from the worktree would also carry whatever
# contexts THIS PR is adding and the section would assert about those instead
# of about its own probe.
cat > "$TMP/sweep-ref.json" <<'JSON'
{ "protection": { "required_status_checks": { "strict": false, "checks": [
  { "context": "Elixir gate", "app_id": 15368 },
  { "context": "PR references an active task", "app_id": 15368 }
] } } }
JSON
jq '.protection.required_status_checks.checks += [{context: "Probe gate", app_id: 15368}]' \
  "$TMP/sweep-ref.json" > "$TMP/sweep-candidate.json"
# …and the DEFAULT reference — the one that matters in anger — is asserted by
# reading the script, so --ref-file cannot quietly become the norm. Mirrors the
# floor's own default assertion in §12.
if grep -q 'REF_REV="origin/main"' "$SWEEP" \
   && grep -q 'git -C "$REPO_ROOT" show "$REF_REV:$SPEC_PATH"' "$SWEEP"; then
  ok "the sweep's DEFAULT baseline is still \`git show origin/main:\`, never the worktree copy the PR rewrites"
else
  bad "the sweep's default baseline moved — --ref-file must stay a harness seam, not the norm"
fi
cat > "$SWF/checkruns-sweepRENDERS.json" <<'JSON'
{ "check_runs": [ { "name": "Probe gate", "conclusion": "success", "status": "completed", "started_at": "2026-07-30T01:00:00Z" } ] }
JSON
for s in sweepCLEANMISS sweepDIRTY sweepBLOCKED; do
  cat > "$SWF/checkruns-$s.json" <<'JSON'
{ "check_runs": [ { "name": "Some other check", "conclusion": "success", "status": "completed", "started_at": "2026-07-30T01:00:00Z" } ] }
JSON
done
# #3 and #4 are the FALSE ALARMS a one-sided test produces: this repo carries
# three of them today (#6086, #6057, #2907 — CONFLICTING/DIRTY, stale merge refs,
# already deadlocked on the `Elixir gate` that has been required since 2026-07-28).
cat > "$TMP/sweep-prs-safe.json" <<'JSON'
[
 {"number":1,"headRefOid":"sweepRENDERS","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","isDraft":false,"title":"renders it"},
 {"number":3,"headRefOid":"sweepDIRTY","mergeable":"CONFLICTING","mergeStateStatus":"DIRTY","isDraft":false,"title":"already conflicting"},
 {"number":4,"headRefOid":"sweepBLOCKED","mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED","isDraft":false,"title":"already blocked"}
]
JSON
cat > "$TMP/sweep-prs-casualty.json" <<'JSON'
[
 {"number":1,"headRefOid":"sweepRENDERS","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","isDraft":false,"title":"renders it"},
 {"number":2,"headRefOid":"sweepCLEANMISS","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","isDraft":false,"title":"mergeable and does NOT render it"},
 {"number":3,"headRefOid":"sweepDIRTY","mergeable":"CONFLICTING","mergeStateStatus":"DIRTY","isDraft":false,"title":"already conflicting"}
]
JSON

sweep() { bash "$SWEEP" --spec "$TMP/sweep-candidate.json" --ref-file "$TMP/sweep-ref.json" \
            --fixture-dir "$SWF" --prs "$1" 2>&1; }

# An unreadable baseline must FAIL, never sweep against an empty set: with a
# zero-context baseline EVERY proposed context looks new and the sweep would
# refuse the world — an exit-1 that means "I could not see", the same shape the
# builder already fixed for mergeable=UNKNOWN.
echo '{ "protection": { "required_status_checks": { "checks": [] } } }' > "$TMP/sweep-ref-empty.json"
EMPTY_OUT="$(bash "$SWEEP" --spec "$TMP/sweep-candidate.json" --ref-file "$TMP/sweep-ref-empty.json" \
  --fixture-dir "$SWF" --prs "$TMP/sweep-prs-safe.json" 2>&1)" && EMPTY_RC=0 || EMPTY_RC=$?
if [ "$EMPTY_RC" -eq 2 ] && grep -q "baseline requires ZERO contexts" <<<"$EMPTY_OUT"; then
  ok "a baseline requiring ZERO contexts is an INFRA FAULT (exit 2), never an empty diff"
else
  bad "the sweep accepted an empty baseline (exit $EMPTY_RC): $(head -2 <<<"$EMPTY_OUT")"
fi

SW_SAFE="$(sweep "$TMP/sweep-prs-safe.json")" && SW_SAFE_RC=0 || SW_SAFE_RC=$?
if [ "$SW_SAFE_RC" -eq 0 ] && grep -q "NO CASUALTY" <<<"$SW_SAFE"; then
  ok "a CONFLICTING PR and an already-BLOCKED PR that do not render the new context are NOT casualties (exit 0)"
else
  bad "the sweep refused on PRs that are already stuck (exit $SW_SAFE_RC): $(grep REFUSE <<<"$SW_SAFE" | head -2)"
fi
if grep -q "^#3 .*skip" <<<"$SW_SAFE" && grep -q "^#4 .*skip" <<<"$SW_SAFE"; then
  ok "…and it says so per PR, rather than omitting them from the table"
else
  bad "the classification table did not carry #3/#4 as skips"
fi

SW_CAS="$(sweep "$TMP/sweep-prs-casualty.json")" && SW_CAS_RC=0 || SW_CAS_RC=$?
if [ "$SW_CAS_RC" -eq 1 ] && grep -q "^#2 .*REFUSE" <<<"$SW_CAS" && ! grep -q "^#3 .*REFUSE" <<<"$SW_CAS"; then
  ok "a MERGEABLE+CLEAN PR that does NOT render the new context IS a casualty (exit 1), and only it"
else
  bad "the casualty was not caught cleanly (exit $SW_CAS_RC): $(grep -E '^#' <<<"$SW_CAS" | head -4)"
fi

# UNKNOWN IS NOT A SKIP. Measured, not imagined: the first live run of this
# script came back `mergeable: UNKNOWN` on nine of nine open PRs — GitHub had
# just invalidated every answer because a PR landed — and an earlier draft
# classified all nine as `skip` and exited 0 having evaluated nothing.
cat > "$TMP/sweep-prs-unknown.json" <<'JSON'
[
 {"number":1,"headRefOid":"sweepRENDERS","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","isDraft":false,"title":"renders it"},
 {"number":9,"headRefOid":"sweepCLEANMISS","mergeable":"UNKNOWN","mergeStateStatus":"UNKNOWN","isDraft":false,"title":"not computed yet"}
]
JSON
SW_UNK="$(sweep "$TMP/sweep-prs-unknown.json")" && SW_UNK_RC=0 || SW_UNK_RC=$?
if [ "$SW_UNK_RC" -eq 2 ] && grep -q "mergeability is UNKNOWN for PR(s) 9" <<<"$SW_UNK"; then
  ok "a PR whose mergeability GitHub has not computed yet exits 2 and names it — never a silent skip that greens the sweep"
else
  bad "the UNKNOWN specimen did not fail closed (exit $SW_UNK_RC): $(tail -2 <<<"$SW_UNK")"
fi

# ═══ AN ALL-SKIPPED SWEEP IS EVIDENCE OF NOTHING (wave 37, D422) ═════════════
#
# NOT HYPOTHETICAL, AND NOT THE UNKNOWN CASE ABOVE. Measured against this repo
# on 2026-08-06 — twice, six minutes apart, byte-identical — with a candidate
# adding `Required-check spec gate`: thirteen open PRs, THIRTEEN `skip` rows,
# `casualties: 0`, `NO CASUALTY`, exit 0. Every mergeability was COMPUTED (so the
# UNKNOWN refusal never fires) and side (B) was still never asked about a single
# head: eight were MERGEABLE/BLOCKED, four CONFLICTING/DIRTY, one a DRAFT. That
# green would have authorized registering a fifth required context on `main`
# under `enforce_admins: true`, on zero evaluated PRs.
#
# THE FIXTURE IS ALL-SKIP BY THREE DIFFERENT ROUTES on purpose, because the
# refusal must not be reachable only through the one state a lazy fixture picks.
cat > "$SWF/checkruns-sweepDRAFT.json" <<'JSON'
{ "check_runs": [ { "name": "Some other check", "conclusion": "success", "status": "completed", "started_at": "2026-07-30T01:00:00Z" } ] }
JSON
cat > "$TMP/sweep-prs-allskip.json" <<'JSON'
[
 {"number":11,"headRefOid":"sweepDRAFT","mergeable":"MERGEABLE","mergeStateStatus":"UNSTABLE","isDraft":true,"title":"a draft — a STABLE exclusion"},
 {"number":12,"headRefOid":"sweepBLOCKED","mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED","isDraft":false,"title":"a required check still in flight — TRANSIENT"},
 {"number":13,"headRefOid":"sweepDIRTY","mergeable":"CONFLICTING","mergeStateStatus":"DIRTY","isDraft":false,"title":"already conflicting"}
]
JSON
SW_ALL="$(sweep "$TMP/sweep-prs-allskip.json")" && SW_ALL_RC=0 || SW_ALL_RC=$?
if [ "$SW_ALL_RC" -eq 2 ] && grep -q "evaluated 0 of 3 open PR(s)" <<<"$SW_ALL"; then
  ok "a sweep that skipped EVERY open PR exits 2 and names the empty evaluated set — 'casualties: 0' on zero evidence is not a finding"
else
  bad "the all-skip sweep did not fail closed (exit $SW_ALL_RC): $(tail -2 <<<"$SW_ALL")"
fi
# COVERAGE IS REPORTED ON EVERY RUN, not only on the refusal — that line is what
# stops a PARTIAL sweep (exit 0, and it must stay exit 0 or the guard becomes
# unpassable and gets bypassed) from being quoted as a full one.
if grep -q "evaluated 1, skipped 2" <<<"$SW_SAFE" && grep -q "PARTIAL COVERAGE: 2 PR(s) were skipped" <<<"$SW_SAFE"; then
  ok "…and a sweep that evaluated 1 of 3 says PARTIAL COVERAGE out loud rather than reporting a bare NO CASUALTY"
else
  bad "the partial-coverage sweep did not report its coverage: $(tail -3 <<<"$SW_SAFE")"
fi
# THE TWO SKIP REASONS ARE NOT ONE REASON. A DRAFT is a stable exclusion; a PR
# BLOCKED by a run still in flight is a measurement taken early. Before wave 37
# both printed the identical "not currently mergeable-and-unblocked", which is
# how thirteen rows of nothing read as thirteen rows of clearance.
if grep -q "^#11 .*skip:draft" <<<"$SW_ALL" && grep -q "^#12 .*skip:blocked" <<<"$SW_ALL" \
   && grep -q "^#13 .*skip:conflicting" <<<"$SW_ALL" \
   && grep -q "TRANSIENT" <<<"$SW_ALL" && grep -q "STABLE exclusion" <<<"$SW_ALL"; then
  ok "a DRAFT, a transiently-BLOCKED PR and a CONFLICTING PR are three DIFFERENT skip rows, not one sentence three times"
else
  bad "the skip reasons are still reported identically: $(grep -E '^#1[123]' <<<"$SW_ALL")"
fi
# MUTATION: remove the coverage refusal and the same fixture goes GREEN on zero
# evidence — the exact byte-identical failure measured on main. This is the guard
# shown able to lose.
NOCOV="$TMP/sweep-nocoverage.sh"
sed 's/^  if \[ "\$evaluated" -eq 0 \]; then$/  if false; then # COVERAGE REFUSAL REMOVED/' "$SWEEP" > "$NOCOV"
if grep -q 'COVERAGE REFUSAL REMOVED' "$NOCOV"; then
  ok "the coverage mutation applies: a copy of the sweep no longer refuses an empty evaluated set"
else
  bad "the coverage mutation did not apply — the refusal moved, so the proof below is vacuous"
fi
NC_OUT="$(RC_REPO_ROOT="$REPO_ROOT" bash "$NOCOV" --spec "$TMP/sweep-candidate.json" \
           --ref-file "$TMP/sweep-ref.json" \
           --fixture-dir "$SWF" --prs "$TMP/sweep-prs-allskip.json" 2>&1)" && NC_RC=0 || NC_RC=$?
if [ "$NC_RC" -eq 0 ] && grep -q "NO CASUALTY" <<<"$NC_OUT"; then
  ok "…and without it the all-skip fixture exits 0 with NO CASUALTY on zero evaluated PRs (fail-before proven, not asserted)"
else
  bad "the unguarded copy did not reproduce the vacuous green (exit $NC_RC): $(tail -2 <<<"$NC_OUT")"
fi

# MUTATION: drop side (A) and the sweep becomes the one-sided test — it must now
# refuse on the specimens it correctly ignored, which is what would veto the flip
# forever.
ONESIDED="$TMP/sweep-onesided.sh"
sed 's/^    if \[ "\$unblocked" -eq 0 \]; then$/    if false; then # SIDE A REMOVED/' "$SWEEP" > "$ONESIDED"
if grep -q 'SIDE A REMOVED' "$ONESIDED"; then
  ok "the two-sidedness mutation applies: a copy of the sweep no longer asks whether the PR is mergeable"
else
  bad "the two-sidedness mutation did not apply — the guard moved, so the proof below is vacuous"
fi
OS_OUT="$(RC_REPO_ROOT="$REPO_ROOT" bash "$ONESIDED" --spec "$TMP/sweep-candidate.json" \
           --ref-file "$TMP/sweep-ref.json" \
           --fixture-dir "$SWF" --prs "$TMP/sweep-prs-safe.json" 2>&1)" && OS_RC=0 || OS_RC=$?
if [ "$OS_RC" -eq 1 ] && grep -q "^#3 .*REFUSE" <<<"$OS_OUT" && grep -q "^#4 .*REFUSE" <<<"$OS_OUT"; then
  ok "…and the one-sided version REFUSES on both already-stuck PRs — the second side is load-bearing (mutation-proven able to fail)"
else
  bad "the one-sided version did not produce the false alarms (exit $OS_RC): $(grep -E '^#' <<<"$OS_OUT" | head -4)"
fi

# ═══ AND A CANDIDATE THAT PROPOSES NOTHING NEW EXAMINES NOTHING (wave 39) ════
#
# THE SIBLING OF THE ALL-SKIP CASE ABOVE, and until this block nothing in this
# file pinned it. Measured on 2026-08-07 against merge base 9e39c60c: running
# the sweep with a candidate equal to `main`'s COMMITTED spec exits 0 after TWO
# lines, having made zero `gh` calls — `grep -c 'PARTIAL COVERAGE\|evaluated'`
# on that output was 0, because the identity short-circuit fires BEFORE the
# counters exist. That is the run a human produces by executing the flip
# packet's steps out of order: sweeping AFTER the spec PR merged, when candidate
# and baseline are the same file. The exit code cannot tell it apart from a full
# sweep that found no casualty.
#
# THE FIXTURE IS THE BASELINE ITSELF, passed as the candidate — the identity
# case in its purest form, and it needs no PR feed precisely because the script
# never reaches one.
ID_OUT="$(bash "$SWEEP" --spec "$TMP/sweep-ref.json" --ref-file "$TMP/sweep-ref.json" \
           --fixture-dir "$SWF" --prs "$TMP/sweep-prs-safe.json" 2>&1)" && ID_RC=0 || ID_RC=$?
if [ "$ID_RC" -eq 0 ] && grep -q "^NO COVERAGE: this run listed no pull request" <<<"$ID_OUT"; then
  ok "a candidate that proposes no new context still exits 0 — a bare sweep on a spec-untouching branch stays passable — but now NAMES what it did not examine"
else
  bad "the identity candidate printed no NO COVERAGE line (exit $ID_RC): $(tail -2 <<<"$ID_OUT")"
fi
# THE COPY FENCE (D386/D438): the line STATES the absence and stops. Advice
# bolted onto a diagnosis nobody asked for is what gets skimmed past, so the
# assertion is that no imperative follows.
ID_LINE="$(grep '^NO COVERAGE:' <<<"$ID_OUT")"
if ! grep -Eqi '(re-?run|re-?order|pass +--|sweep the|you should|make sure|instead,)' <<<"$ID_LINE"; then
  ok "…and that line carries no instruction about what to do next — it reports the absence, it does not coach"
else
  bad "the NO COVERAGE line appended advice (D386/D438): $ID_LINE"
fi
# AND THE FLAG THE FLIP-AUTHORIZING CALLER PASSES TURNS IT INTO A REFUSAL,
# through the same fail() the UNKNOWN and all-skip cases already use.
IDF_OUT="$(bash "$SWEEP" --spec "$TMP/sweep-ref.json" --ref-file "$TMP/sweep-ref.json" \
            --require-new-context --fixture-dir "$SWF" --prs "$TMP/sweep-prs-safe.json" 2>&1)" && IDF_RC=0 || IDF_RC=$?
if [ "$IDF_RC" -eq 2 ] && grep -q "Under --require-new-context that is exit 2" <<<"$IDF_OUT"; then
  ok "…and under --require-new-context the same candidate REFUSES (exit 2) — sweeping a spec that already merged is not evidence for the flip it was meant to authorize"
else
  bad "--require-new-context did not refuse the identity candidate (exit $IDF_RC): $(tail -2 <<<"$IDF_OUT")"
fi
# MUTATION: remove the identity refusal and the flagged run goes green on the
# same fixture — the assertion above is shown able to lose, not merely asserted.
NOID="$TMP/sweep-noidentity.sh"
sed 's/^    if \[ "\$REQUIRE_NEW_CONTEXT" -eq 1 \]; then$/    if false; then # IDENTITY REFUSAL REMOVED/' "$SWEEP" > "$NOID"
NI_OUT="$(RC_REPO_ROOT="$REPO_ROOT" bash "$NOID" --spec "$TMP/sweep-ref.json" \
           --ref-file "$TMP/sweep-ref.json" --require-new-context \
           --fixture-dir "$SWF" --prs "$TMP/sweep-prs-safe.json" 2>&1)" && NI_RC=0 || NI_RC=$?
if grep -q 'IDENTITY REFUSAL REMOVED' "$NOID" && [ "$NI_RC" -eq 0 ]; then
  ok "…and a copy with that refusal removed exits 0 on the identical fixture (fail-before proven, not asserted)"
else
  bad "the identity mutation did not reproduce the vacuous green (applied=$(grep -c 'IDENTITY REFUSAL REMOVED' "$NOID"), exit $NI_RC): $(tail -2 <<<"$NI_OUT")"
fi

section "17. S7 HOLDS AN AGGREGATOR OUT ONCE IT GOES GREEN — the stage that held it is gone, the hold is not"

# WHY THIS SECTION EXISTS, and it is not hypothetical (wave 11 REVIEW).
# `Security gate` was held out of the flip by S5 RED ON MAIN. Between the build
# and the review, 95ace3150 landed a req bump from OUTSIDE this epic and the
# name went green on main — so the mechanical ground evaporated and re-running
# the generator against the post-bump window KEPT it, i.e. the next person to
# follow the file's own instruction ("regenerate immediately before any flip")
# would have silently registered it. The stage that answers that is S7: a
# hand-maintained hold that outlives the mechanical ground which produced it.
#
# THE SPECIMEN IS SYNTHETIC (task-53b3a3691f4d608d). This section used to prove
# the property ON `Security gate` and its three real leaves, which made
# security.yml's `on:` block a load-bearing input: drop its `pull_request`
# trigger and every context reclassifies to S4, S7 is never reached, and six
# clauses here red with a message about neither. The specimen is now the
# synthetic aggregator built in §14b, on the GREEN half of its derived fixture
# pair — one field different from §15's, which is the whole difference between
# the S5 premise and this one.
#
# A SYNTHETIC NAME CANNOT BE IN A HAND-MAINTAINED LIST, so the subject is a copy
# of the generator with the synthetic aggregator APPENDED to both S7 arrays.
# That is an AUGMENTATION, not a weakening: the stage, the ordering and the
# reason plumbing under test are the shipped ones, and the mutation below is the
# UN-augmented generator — the real file, unchanged — which promotes the name.
# The integrity of the REAL entries is not this section's job and never was:
# §24 holds each shipped S7 constant byte-identical to the committed row a
# regeneration would overwrite, and the committed spec carries `Security gate`'s
# hold itself. Insertion is at the array HEAD, on the `=(` line, so it is keyed
# to the array's SHAPE rather than to whichever name happens to be last — and
# both arrays get exactly one line, because an off-by-one there pairs every
# later name with the wrong reason (§24's ARITY clause).
S7GEN="$TMP/gen-s7-synthetic.sh"
S7REASON="S7 EXCLUDED BY DECISION: SEEDED BY THE TEST SUITE — a synthetic hold on a synthetic aggregator, so this stage is proven without pinning any real workflow's venue."
awk -v agg="$SYNAGG" -v rsn="$S7REASON" '
  { print }
  /^EXCLUDED_BY_DECISION_NAMES=\($/   { printf "  \"%s\"\n", agg }
  /^EXCLUDED_BY_DECISION_REASONS=\($/ { printf "  \"%s\"\n", rsn }
' "$GEN" > "$S7GEN"
S7GEN_N="$(grep -cxF "  \"$SYNAGG\"" "$S7GEN" || true)"
S7GEN_R="$(grep -cxF "  \"$S7REASON\"" "$S7GEN" || true)"
if [ "$S7GEN_N" = "1" ] && [ "$S7GEN_R" = "1" ] && bash -n "$S7GEN" 2>/dev/null; then
  ok "the S7 augmentation applies: a copy of the generator carries the synthetic aggregator in BOTH decision arrays, one line each, and still parses"
else
  bad "the S7 augmentation did not apply (name lines=$S7GEN_N, reason lines=$S7GEN_R) — every clause below would be reading the shipped generator"
fi

S7ARGS=(--workflows "$SEEDWF" --fixture-dir "$SYNFIX_GREEN"
        --merge-base "$SPEC" --sha e34031104 --sha f69cfb1f6)

S7_OUT="$(bash "$S7GEN" "${S7ARGS[@]}" "${ACK[@]}" --explain 2>&1 || true)"
if ! grep -qF "exclude  $SYNAGG  — S5 RED ON MAIN" <<<"$S7_OUT"; then
  ok "the green half of the fixture pair really is green: S5 no longer fires on the aggregator"
else
  bad "the green fixture still reads RED on main — the variants did not differ, so this section is vacuous"
fi
if grep -qF "exclude  $SYNAGG  — S7 EXCLUDED BY DECISION" <<<"$S7_OUT"; then
  ok "…and S7 holds it out anyway, on a stated ground, with no mechanical stage left to do it"
else
  bad "the aggregator was not held by S7 on a green fixture: $(grep -m1 -F "$SYNAGG  —" <<<"$S7_OUT")"
fi
# S6 must key on the EXCLUSION, not on the stage that produced it: with the hold
# moved from S5 to S7 the leaves must still go down, not up.
for leaf in "$SYNL1" "$SYNL2"; do
  if grep -qF "exclude  $leaf  — S6 LEAF OF AN EXCLUDED AGGREGATOR ($SYNAGG)" <<<"$S7_OUT"; then
    ok "S6 still demotes '$leaf' under an S7 hold — the demotion keys on the exclusion, not on S5"
  else
    bad "S6 did not demote '$leaf' under S7: $(grep -m1 -F "$leaf" <<<"$S7_OUT")"
  fi
done

# MUTATION: run the SHIPPED generator — the one with no entry for this name — on
# the identical green fixture, and it must PROMOTE the aggregator into required
# protection. That is precisely what a live regeneration did to `Security gate`
# before its hold existed, and it is the whole reason S7 is a stage rather than
# a comment. The mutant here is the unmodified file, so the clause cannot go
# vacuous by a sed that failed to match.
emit_spec "$TMP/nos7-spec.json" \
  bash "$GEN" "${S7ARGS[@]}" "${ACK[@]}" \
  --out "$TMP/nos7-spec.json" || true
if jq -e --arg a "$SYNAGG" '[.protection.required_status_checks.checks[].context] | index($a)' \
     "$TMP/nos7-spec.json" >/dev/null 2>&1; then
  ok "…and without the hold the identical green fixture REGISTERS the aggregator (mutation-proven able to fail)"
else
  fail_emit "$(why_emit "the un-held spec did not promote it: $(jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/nos7-spec.json" 2>&1)")"
fi

# THE REAL HOLD, read where it now lives: the committed file. These two clauses
# are the whole of this section's remaining claim about `Security gate`, and
# neither one runs the generator or reads a workflow, so no venue edit can move
# them. §24 supplies the other half — that the generator's constant for it is
# byte-identical to this row.
if jq -e '[.exclusions[] | select(.context == "Security gate") | .reason]
          | any(startswith("S7 EXCLUDED BY DECISION"))' "$SPEC" >/dev/null 2>&1; then
  ok "the committed spec still holds 'Security gate' out BY DECISION — the hold survives this section going synthetic"
else
  bad "the committed spec no longer carries an S7 hold for 'Security gate': $(jq -c '[.exclusions[] | select(.context == "Security gate") | .reason[0:40]]' "$SPEC")"
fi
# The committed file must not still be teaching the evaporated ground.
if ! jq -e '[.exclusions[] | select(.context == "Security gate") | .reason]
            | any(startswith("S5 RED ON MAIN"))' "$SPEC" >/dev/null 2>&1; then
  ok "the committed spec no longer grounds the 'Security gate' hold in S5 RED ON MAIN"
else
  bad "the committed spec still says 'Security gate' is red on main — it is green on main head 6e53d2782"
fi
