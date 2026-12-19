# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-loss.sh — §14–§14g of scripts/required-checks.test.sh:
# S1 and EXCLUSION LOSS, the argv shape, and the ACK_EX ratchet.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-loss.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-loss.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-loss.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "14. S1 LOSS — a committed name the sample did not render is refused BY NAME, before the merge can hide it"

if jq -e '[.protection.required_status_checks.checks[].context]
          | index("Barkdown parity gate") and index("Boundary gate") and index("Compose smoke") and index("Elixir gate")
            and index("Go gate") and index("PR references an active task") and index("Web gate")' "$SPEC" >/dev/null; then
  ok "the fixture premise holds: the committed spec requires the names the fixture pair fails to render"
else
  bad "the committed spec no longer requires all the fixture names"
fi

L14_OUT="$(bash "$GEN" "${FIXARGS[@]}" 2>&1)" && L14_RC=0 || L14_RC=$?
if [ "$L14_RC" -eq 1 ] \
   && grep -q "^S1 LOSS" <<<"$L14_OUT" \
   && grep -q "LOST  Barkdown parity gate" <<<"$L14_OUT" \
   && grep -q "LOST  Boundary gate" <<<"$L14_OUT" \
   && grep -q "LOST  Compose smoke" <<<"$L14_OUT" \
   && grep -q "LOST  Elixir gate" <<<"$L14_OUT" \
   && grep -q "LOST  Go gate" <<<"$L14_OUT" \
   && grep -q "LOST  PR references an active task" <<<"$L14_OUT" \
   && grep -q "LOST  Web gate" <<<"$L14_OUT"; then
  ok "the unacknowledged run REFUSES (exit 1) and names all seven lost contexts"
else
  bad "the loss was not refused (exit $L14_RC): $(grep -E 'LOST|S1 LOSS' <<<"$L14_OUT" | head -3)"
fi
# The two losses are not the same KIND of loss, and the refusal must say so —
# otherwise the operator's only move is to acknowledge both and hope.
if grep -q "PULL_REQUEST-ONLY" <<<"$L14_OUT" && grep -q "this window is the anomaly" <<<"$L14_OUT"; then
  ok "…and it distinguishes 'no window can ever render this' from 'THIS window is the anomaly, re-sample'"
else
  bad "the refusal did not distinguish the two causes of absence"
fi

emit_spec "$TMP/ack-spec.json" bash "$GEN" "${FIXARGS[@]}" "${ACK[@]}" --out "$TMP/ack-spec.json" || true
if jq -e '[.protection.required_status_checks.checks[].context]
          == ["Barkdown parity gate","Boundary gate","Cloud gate","Compose smoke","Console gate","Elixir gate","Go gate","PR references an active task","Web gate"]' \
     "$TMP/ack-spec.json" >/dev/null 2>&1; then
  ok "…and per-NAME acknowledgement lets it through, emitting exactly the nine contexts"
else
  fail_emit "$(why_emit "the acknowledged emit is $(jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/ack-spec.json" 2>&1)")"
fi

# MUTATION (i): the REFUSAL is load-bearing. Neuter its condition — one line —
# and the identical unacknowledged run must go through silently.
NOLOSS="$TMP/gen-noloss.sh"
sed 's/^    if \[ -n "\$lost_names" \]; then$/    if false; then # LOSS REFUSAL REMOVED/' "$GEN" > "$NOLOSS"
if grep -q 'LOSS REFUSAL REMOVED' "$NOLOSS"; then
  ok "the loss-refusal mutation applies: a copy of the generator no longer refuses"
else
  bad "the loss-refusal mutation did not apply — its condition moved, so the proof below is vacuous"
fi
# "${ACK_EX[@]}" and NOT "${ACK[@]}": the exclusion arm is acknowledged so this
# mutation stays SINGLE-VARIABLE — the required names are left unacknowledged on
# purpose, because they are the whole subject of the proof.
NL_OUT="$(bash "$NOLOSS" "${FIXARGS[@]}" "${ACK_EX[@]}" 2>&1)" && NL_RC=0 || NL_RC=$?
if [ "$NL_RC" -eq 0 ] && ! grep -q "^S1 LOSS" <<<"$NL_OUT"; then
  ok "…and without it the SAME sample is accepted in silence (mutation-proven able to fail)"
else
  bad "the unguarded run still refused (exit $NL_RC): $(grep -E '^(S1 LOSS|EXCLUSION LOSS)|^ *(LOST|STALE) ' <<<"$NL_OUT" | head -3 | tr '\n' '⏎')"
fi

# MUTATION (ii): the MERGE is the other half, and it is separately load-bearing.
# `--no-merge` IS the pre-wave-11 emit path — `jq -n` into a pure overwrite — and
# on this very fixture pair it emits a spec that has DROPPED the acknowledged
# names. That is the de-registration this slice exists to make impossible.
emit_spec "$TMP/overwrite-spec.json" \
  bash "$GEN" --workflows "$REPO_ROOT/.github/workflows" --fixture-dir "$FIXP" --no-merge \
  --sha e34031104 --sha f69cfb1f6 --out "$TMP/overwrite-spec.json" || true
if jq -e '[.protection.required_status_checks.checks[].context]
          | (index("Barkdown parity gate") | not) and (index("Boundary gate") | not) and (index("Elixir gate") | not)
            and (index("PR references an active task") | not) and (index("Go gate") | not)
            and (index("Web gate") | not) and (index("Compose smoke") | not)' \
     "$TMP/overwrite-spec.json" >/dev/null 2>&1; then
  ok "the OVERWRITE path drops the seven committed names that the merge carries"
else
  fail_emit "$(why_emit "the overwrite specimen did not drop the committed names: $(jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/overwrite-spec.json" 2>&1)")"
fi

section "14b. EXCLUSION LOSS — the DECISION LEDGER gets the same pair: the merge CARRIES the row, the refusal NOTICES it"

# WHY THIS SECTION EXISTS (wave 57), and it is not hypothetical. Until this wave
# the emit read `exclusions: $exclusions` with no base at all — eleven lines
# below the check list's base-first union — so this very fixture pair took 25
# exclusion rows IN and wrote 18 OUT, EXIT 0, ZERO BYTES ON STDERR. The rows that
# vanished included `gofmt drift ceiling (blocking)`, whose reason carries the
# longest load-bearing prose in the file, and the loss is IRRECOVERABLE by
# re-running: stage 2 iterates the INTERSECTION, so a name that did not render
# can never re-enter the derived array.
#
# AND THE SUITE COULD NOT SEE ANY OF IT. On origin/main this file reported
# `166 passed, 0 failed` on the broken tree AND on a tree carrying the fix — a
# byte-identical verdict — which means the repair would have landed as
# revertible as the loss it repairs. That is what this section deletes.
#
# THE SEED IS SYNTHETIC ON PURPOSE. §14 keys on the committed spec because it is
# a statement ABOUT it; this one seeds its own base row, so the proof survives
# any future edit to `.exclusions` and cannot go vacuous when a real row's
# renderability changes. The row names a job no workflow publishes, which is the
# strongest form of "cannot render": no sampling window anywhere can restore it.
# ── THE SYNTHETIC AGGREGATOR — §14b/§15/§17's shared specimen ────────────────
#
# WHY IT EXISTS (task-53b3a3691f4d608d). §15 and §17 proved the S5→S6 leaf
# demotion and the S7 hold on `Security gate` and its three REAL `needs:`
# leaves, and one clause of §14b read the same name. That made
# .github/workflows/security.yml's `on:` block load-bearing for properties that
# have nothing to do with security scanning: dropping its `pull_request`
# trigger — a correct, separately-tracked cost reduction, since sobelow's
# subject is the whole application AST and mix_audit's is an advisory database
# fetched at run time, neither of them the diff — reclassifies every one of its
# contexts to "S4 STRUCTURALLY ABSENT ON EVERY PR HEAD" and DELETES those
# sections' premise. Measured before this block existed: clean tree 375
# passed / 1 failed; with only that trigger removed, ELEVEN further assertions
# named `Security gate` or its leaves.
#
# RE-POINTING AT ANOTHER LIVE WORKFLOW IS NOT THE FIX — it reproduces the defect
# one workflow over, because a fixture anchored on a real workflow is a fixture
# any future venue edit breaks. So the aggregator is SYNTHETIC, for the same
# reason §14b's two seed rows and §16's `Probe gate` already are: a three-job
# workflow that exists only in the copied tree below, whose check runs are
# written into a DERIVED fixture pair. No `on:` edit anywhere under
# .github/workflows can move it, in either direction.
#
# WHAT THIS DOES NOT CLAIM, and the claim it deliberately hands off. That the
# REAL `Security gate` is held OUT is still asserted — by the committed spec's
# own exclusion row, and by §24, which holds the generator's hand-maintained S7
# constants byte-identical to the rows a regeneration would overwrite. What
# moved here is the STAGE MECHANISM (S5→S6, and S7 outliving a green fixture),
# which is the only thing §15 and §17 ever measured. A section that proves a
# mechanism must not be the section that pins a workflow's venue.
SYNAGG="Synthetic aggregator gate (blocking)"
SYNL1="Synthetic aggregator leaf one (blocking)"
SYNL2="Synthetic aggregator leaf two (blocking)"

SEEDX="$TMP/seeded-base.json"
SEEDNAME="Ghost ceiling (blocking) — no workflow publishes this name"
# THE SECOND SEED IS SYNTHETIC FOR THE SAME REASON (hg: §14b was half-synthetic).
# The PULL_REQUEST-ONLY half of the distinction used to be keyed to a REAL
# workflow trigger shape (go-format.yml was the repo's only pull_request-only
# specimen carrying an excluded context), so the CORRECT act of adding a push
# arm to that workflow would red this section with a message naming neither the
# workflow nor the reason. The seed row below pairs with a synthetic
# pull_request-only WORKFLOW in a copied workflows dir, so the proof survives
# any trigger edit to any real workflow — exactly the principle already stated
# for the ghost seed.
PRSEEDNAME="Seeded PR-only ceiling (blocking) — published against merge refs only"
# THE THIRD SEED carries an S7-SHAPED reason for the synthetic aggregator, so
# the "both sides carry a row, the DERIVED reason wins" clause below has a
# specimen of its own. It used to read `Security gate` — committed S7, derived
# S5 off the frozen pair — which is exactly the live-workflow anchor this wave
# is deleting: an S4 reclassification changes the derived half and reds a clause
# whose subject is the UNION, not security.yml.
jq --arg c "$SEEDNAME" --arg pr "$PRSEEDNAME" --arg ag "$SYNAGG" \
   '.exclusions += [
      {context: $c,  reason: "SEEDED BY THE TEST SUITE: a hand-added decision row whose name no workflow publishes, so no sample can ever re-derive it"},
      {context: $pr, reason: "SEEDED BY THE TEST SUITE: a decision row whose job exists only in a synthetic pull_request-only workflow, so it can never render on a branch head"},
      {context: $ag, reason: "S7 EXCLUDED BY DECISION: SEEDED BY THE TEST SUITE — a committed hold on the synthetic aggregator, so the union below has one context whose BASE reason and DERIVED reason disagree"}
    ]' \
   "$SPEC" > "$SEEDX"
# The synthetic workflows dir: every real workflow, plus ONE pull_request-only
# workflow publishing the PR-only seed name. Used by §14b alone.
#
# REPO-SHAPED, NOT A FLAT BAG OF YML. A workflow may DECLARE a committed file
# its job names are enumerated from (`# required-checks: matrix-name-legs <file>
# <jq-filter>`, shell-harnesses.yml's `harness`), and the generator resolves
# that declaration against the WORKFLOW TREE'S OWN ROOT -- `<root>/.github/
# workflows/../..` -- falling back to its own $REPO_ROOT. A flat `$TMP/
# workflows-14b` put that root at `/tmp` AND every mutation COPY of the
# generator lives in $TMP, so its $REPO_ROOT was `/tmp` too: both anchors
# missed, and the copies below died with `MATRIX LEG SOURCE IS MISSING` --
# a refusal about legs, poisoning arms whose subject is exclusions. Shaping the
# tree like a repo makes the first anchor land, and it is the honest fix: the
# generator is SUPPOSED to read the tree under review, and a tree that cannot
# answer for its own declarations is not a copy of this repo.
SEEDWF="$TMP/tree-14b/.github/workflows"
mkdir -p "$SEEDWF"
cp "$REPO_ROOT/.github/workflows"/*.yml "$SEEDWF/" 2>/dev/null || true
# DERIVED FROM THE TEXT, never listed here. Every file the copied workflows
# declare is carried across, so a NEW declaration in any workflow arrives with
# its own file instead of reddening this section months later.
grep -rhoE '#[[:space:]]*required-checks:[[:space:]]*matrix-name-legs[[:space:]]+[^[:space:]]+' "$SEEDWF" \
  | sed -E 's/^.*matrix-name-legs[[:space:]]+//' | sort -u \
  | while IFS= read -r _declared; do
      [ -n "$_declared" ] || continue
      case "$_declared" in /*|*..*) continue ;; esac
      mkdir -p "$TMP/tree-14b/$(dirname "$_declared")"
      cp "$REPO_ROOT/$_declared" "$TMP/tree-14b/$_declared" 2>/dev/null || true
    done
cat >"$SEEDWF/zz-seeded-pr-only.yml" <<EOF
name: zz-seeded-pr-only
on:
  pull_request:
    paths:
      - "zz-seeded-nonexistent-path/**"
jobs:
  seeded:
    name: "$PRSEEDNAME"
    runs-on: ubuntu-latest
    steps:
      - run: "true"
EOF
# THE SYNTHETIC AGGREGATOR ITSELF, into the SAME copied tree. Three jobs: two
# leaves and an aggregator that `needs:` both. It carries a `push:` arm as well
# as an unfiltered `pull_request:` one so that NO exclusion stage ahead of S5
# claims it first — S4's paths arm, S4's absolute arm and S8 all key on the
# `on:` block, and any of them firing would hide the stage under test.
cat >"$SEEDWF/zz-synthetic-aggregator.yml" <<EOF
name: zz-synthetic-aggregator
on:
  pull_request:
  push:
    branches: [main]
jobs:
  synthetic-leaf-one:
    name: "$SYNL1"
    runs-on: ubuntu-latest
    steps:
      - run: "true"
  synthetic-leaf-two:
    name: "$SYNL2"
    runs-on: ubuntu-latest
    steps:
      - run: "true"
  synthetic-aggregator:
    name: "$SYNAGG"
    needs: [synthetic-leaf-one, synthetic-leaf-two]
    runs-on: ubuntu-latest
    steps:
      - run: "true"
EOF
# …and the FIXTURE PAIR it renders on, DERIVED from the frozen pair rather than
# committed, for the reason §17 already wrote down: a derived fixture cannot
# drift out of agreement with the pair every other section asserts over. Two
# variants, differing in ONE field — the aggregator's conclusion — because that
# one field is the whole difference between the S5 premise (§15) and the S7
# premise (§17). The leaves are green in both: a red leaf would be excluded on
# its own account and the demotion would prove nothing.
#
# The name must appear on BOTH heads or it never reaches the selection at all:
# stage 2 iterates the INTERSECTION of the sampled windows.
SYNFIX_RED="$TMP/synth-fixtures-red"
SYNFIX_GREEN="$TMP/synth-fixtures-green"
for _syn in "$SYNFIX_RED|failure" "$SYNFIX_GREEN|success"; do
  _syndir="${_syn%%|*}"; _synconc="${_syn##*|}"
  mkdir -p "$_syndir"
  cp "$FIXP/main-shas.txt" "$_syndir/"
  for _synf in "$FIXP"/checkruns-*.json; do
    jq --arg a "$SYNAGG" --arg l1 "$SYNL1" --arg l2 "$SYNL2" --arg c "$_synconc" \
      '.check_runs += [
         {app:{id:15368}, conclusion:$c,        name:$a,  status:"completed", started_at:"2026-07-31T01:00:00Z"},
         {app:{id:15368}, conclusion:"success", name:$l1, status:"completed", started_at:"2026-07-31T01:00:00Z"},
         {app:{id:15368}, conclusion:"success", name:$l2, status:"completed", started_at:"2026-07-31T01:00:00Z"}
       ]' "$_synf" > "$_syndir/$(basename "$_synf")"
  done
done
# NON-VACUITY OF THE FIXTURE BUILD ITSELF, asserted before any section reads it:
# a `jq` that errored, a `cp` that did not land or a name that reached only one
# of the two heads all produce a fixture pair that silently proves nothing.
SYNFIX_OK=1
for _syndir in "$SYNFIX_RED" "$SYNFIX_GREEN"; do
  for _synf in "$_syndir"/checkruns-*.json; do
    jq -e --arg a "$SYNAGG" --arg l1 "$SYNL1" --arg l2 "$SYNL2" \
      '[.check_runs[].name] as $n
       | ($n | index($a)) and ($n | index($l1)) and ($n | index($l2))' "$_synf" >/dev/null 2>&1 \
      || SYNFIX_OK=0
  done
done
SYNFIX_RED_CONC="$(jq -r --arg a "$SYNAGG" 'first(.check_runs[] | select(.name == $a) | .conclusion)' "$SYNFIX_RED/checkruns-e34031104.json" 2>/dev/null)"
SYNFIX_GREEN_CONC="$(jq -r --arg a "$SYNAGG" 'first(.check_runs[] | select(.name == $a) | .conclusion)' "$SYNFIX_GREEN/checkruns-e34031104.json" 2>/dev/null)"
if [ "$SYNFIX_OK" = "1" ] && [ "$SYNFIX_RED_CONC" = "failure" ] && [ "$SYNFIX_GREEN_CONC" = "success" ] \
   && grep -qF "$SYNAGG" "$SEEDWF/zz-synthetic-aggregator.yml"; then
  ok "the synthetic aggregator is PLANTED and rendered on BOTH frozen heads in both variants (red conclusion '$SYNFIX_RED_CONC', green '$SYNFIX_GREEN_CONC') — §15 and §17 below are not reading an empty fixture"
else
  bad "the synthetic aggregator fixture did not build (all-names-on-both-heads=$SYNFIX_OK, red='$SYNFIX_RED_CONC', green='$SYNFIX_GREEN_CONC') — every clause keyed on it below would be vacuous"
fi

SEEDARGS=(--workflows "$SEEDWF" --fixture-dir "$SYNFIX_RED"
          --merge-base "$SEEDX" --sha e34031104 --sha f69cfb1f6)

X14_OUT="$(bash "$GEN" "${SEEDARGS[@]}" "${ACK_REQUIRED[@]}" 2>&1)" && X14_RC=0 || X14_RC=$?
if [ "$X14_RC" -eq 1 ] \
   && grep -q "^EXCLUSION LOSS" <<<"$X14_OUT" \
   && grep -qF "LOST  $SEEDNAME" <<<"$X14_OUT" \
   && grep -qF "LOST  gofmt drift ceiling (blocking)" <<<"$X14_OUT"; then
  ok "an unreproduced exclusion row is REFUSED (exit 1) and named — the seeded one and the real gofmt one alike"
else
  bad "the exclusion loss was not refused (exit $X14_RC): $(grep -E 'EXCLUSION LOSS|LOST' <<<"$X14_OUT" | head -3)"
fi
# The DISTINCTION, each half keyed to ITS OWN synthetic seed row's line — never
# to a real workflow's trigger shape, which a correct edit is allowed to change.
if grep -qF "no job in" <<<"$(grep -F "LOST  $SEEDNAME" <<<"$X14_OUT" || true)"; then
  ok "…the deleted-job absence is named ON the ghost row itself (no job in …)"
else
  bad "the ghost row did not carry the deleted-job hint: $(grep -F "LOST  $SEEDNAME" <<<"$X14_OUT")"
fi
if grep -qF "PULL_REQUEST-ONLY" <<<"$(grep -F "LOST  $PRSEEDNAME" <<<"$X14_OUT" || true)"; then
  ok "…and the pull_request-only absence is named ON the seeded PR-only row — keyed to the synthetic workflow, so adding a push arm to any REAL workflow cannot red this"
else
  bad "the seeded PR-only row did not carry the PULL_REQUEST-ONLY hint: $(grep -F "LOST  $PRSEEDNAME" <<<"$X14_OUT")"
fi

emit_spec "$TMP/seeded-spec.json" \
  bash "$GEN" "${SEEDARGS[@]}" "${ACK[@]}" --expect-unrendered "$SEEDNAME" \
  --expect-unrendered "$PRSEEDNAME" \
  --out "$TMP/seeded-spec.json" || true
if jq -e --arg c "$SEEDNAME" '[.exclusions[].context] | index($c)' "$TMP/seeded-spec.json" >/dev/null 2>&1; then
  ok "…and once acknowledged the seeded row SURVIVES the regeneration (the merge carries what the sample cannot see)"
else
  fail_emit "$(why_emit "the seeded exclusion did not survive: $(jq -c '[.exclusions[].context]' "$TMP/seeded-spec.json" 2>&1)")"
fi
# Set inclusion, never a count: a count is satisfied by any N rows at all.
# The narration below is DERIVED for the same reason the assertion is a set
# predicate — a typed 26 inside a green line is a number nobody re-earns, and
# the committed spec has since moved off it.
if jq -e --slurpfile base "$SEEDX" \
     '[.exclusions[].context] as $out
      | ($base[0].exclusions | map(.context) | map(. as $c | $out | index($c) != null) | all)' \
     "$TMP/seeded-spec.json" >/dev/null 2>&1; then
  ok "…and EVERY committed exclusion context survives, 'gofmt drift ceiling (blocking)' included (set inclusion over the whole seeded base)"
else
  fail_emit "$(why_emit "rows were dropped: $(jq -c --slurpfile b "$SEEDX" '[$b[0].exclusions[].context] - [.exclusions[].context]' "$TMP/seeded-spec.json" 2>&1)")"
fi
# The union must not FREEZE a row's grounds: where this run restated a reason,
# the DERIVED one wins. The specimen is the SYNTHETIC aggregator — seeded above
# with an S7-shaped base reason, and read RED on main by the derived fixture
# pair, so the emitted reason must be the S5 one. It read `Security gate` until
# task-53b3a3691f4d608d: a live workflow whose venue another wave is entitled to
# change, and whose S4 reclassification would have reddened a clause whose
# subject is the union.
if jq -e --arg a "$SYNAGG" '[.exclusions[] | select(.context == $a) | .reason]
          | any(startswith("S5 RED ON MAIN"))' "$TMP/seeded-spec.json" >/dev/null 2>&1 \
   && jq -e --arg a "$SYNAGG" '[.exclusions[] | select(.context == $a) | .reason]
             | any(startswith("S7 EXCLUDED BY DECISION"))' "$SEEDX" >/dev/null 2>&1; then
  ok "…and where BOTH sides carry a row the DERIVED reason wins ('$SYNAGG': S7 committed → S5 emitted)"
else
  fail_emit "$(why_emit "the base reason survived the derivation: $(jq -c --arg a "$SYNAGG" '[.exclusions[] | select(.context == $a) | .reason[0:40]]' "$TMP/seeded-spec.json" 2>&1)")"
fi

# MUTATION (i): the UNION is load-bearing. Drop the base out of it — the exact
# `exclusions: $exclusions` origin/main shipped — and the acknowledged run must
# silently write a spec that has LOST the seeded row.
NOUNION="$TMP/gen-nounion.sh"
sed 's|\$b\.exclusions // \[\]|[]|' "$GEN" > "$NOUNION"
if ! grep -q '\$b\.exclusions' "$NOUNION"; then
  ok "the exclusion-union mutation applies: a copy of the generator merges no base into .exclusions"
else
  bad "the exclusion-union mutation did not apply — the expression moved, so the proof below is vacuous"
fi
emit_spec "$TMP/nounion-spec.json" \
  bash "$NOUNION" "${SEEDARGS[@]}" "${ACK[@]}" --expect-unrendered "$SEEDNAME" \
  --expect-unrendered "$PRSEEDNAME" \
  --out "$TMP/nounion-spec.json" || true
# THE SECOND CONJUNCT IS A RELATION, NEVER A TYPED FLOOR. It stood as
# `length < 20` — the derived count of the day — and S8 (§30) legitimately grew
# the DERIVED set past it by classifying pull_request-only names the census
# could not see, reddening a mutation arm that had nothing to say about S8. The
# claim being made is "the un-merged run emits FEWER rows than the seeded base
# carries", so it is written against the base rather than against a number
# somebody has to re-earn every time the derivation gets better.
if jq -e --arg c "$SEEDNAME" --slurpfile base "$SEEDX" \
     '([.exclusions[].context] | index($c) | not)
      and (.exclusions | length) < ($base[0].exclusions | length)' \
     "$TMP/nounion-spec.json" >/dev/null 2>&1; then
  ok "…and without it the IDENTICAL run drops the seeded row and emits $(jq '.exclusions | length' "$TMP/nounion-spec.json") of $(jq '.exclusions | length' "$SEEDX") (mutation-proven able to fail)"
else
  fail_emit "$(why_emit "the un-merged spec did not lose the row: $(jq -c '.exclusions | length' "$TMP/nounion-spec.json" 2>&1)")"
fi

# MUTATION (ii): the REFUSAL is separately load-bearing. The union alone buys
# IMMORTALITY as well as survival — a row for a job nobody publishes any more
# rides through forever — so neuter the refusal and watch the unacknowledged run
# carry the ghost in silence.
NOXREF="$TMP/gen-noxref.sh"
sed 's/^    if \[ -n "\$lost_ex" \]; then$/    if false; then # EXCLUSION REFUSAL REMOVED/' "$GEN" > "$NOXREF"
if grep -q 'EXCLUSION REFUSAL REMOVED' "$NOXREF"; then
  ok "the exclusion-refusal mutation applies: a copy of the generator no longer refuses"
else
  bad "the exclusion-refusal mutation did not apply — its condition moved, so the proof below is vacuous"
fi
NX_OUT="$(bash "$NOXREF" "${SEEDARGS[@]}" "${ACK_REQUIRED[@]}" \
            --out "$TMP/noxref-spec.json" 2>&1)" && NX_RC=0 || NX_RC=$?
if [ "$NX_RC" -eq 0 ] && ! grep -q "^EXCLUSION LOSS" <<<"$NX_OUT" \
   && jq -e --arg c "$SEEDNAME" '[.exclusions[].context] | index($c)' "$TMP/noxref-spec.json" >/dev/null 2>&1; then
  ok "…and without it the ghost row is carried in SILENCE, unacknowledged and unmentioned (mutation-proven able to fail)"
else
  bad "the unguarded run did not go silent (exit $NX_RC): $(grep -E 'EXCLUSION LOSS|LOST' <<<"$NX_OUT" | head -2)"
fi

# THE CONTRADICTION IS NOT ACKNOWLEDGEABLE. A committed exclusion whose context
# this run SELECTED as required is not an absence — the emit would carry one name
# on both lists — so `--expect-unrendered` must not silence it.
STALEX="$TMP/stale-base.json"
jq '.exclusions += [{context: "Cloud gate", reason: "SEEDED BY THE TEST SUITE: a row this sample selects as REQUIRED"}]' \
  "$SPEC" > "$STALEX"
SX_OUT="$(bash "$GEN" --workflows "$REPO_ROOT/.github/workflows" --fixture-dir "$FIXP" \
            --merge-base "$STALEX" --sha e34031104 --sha f69cfb1f6 \
            "${ACK[@]}" --expect-unrendered "Cloud gate" 2>&1)" && SX_RC=0 || SX_RC=$?
if [ "$SX_RC" -eq 1 ] && grep -q "STALE Cloud gate" <<<"$SX_OUT"; then
  ok "a committed exclusion this run REQUIRES is refused as STALE, and the acknowledgement flag does not silence it"
else
  bad "the required/excluded contradiction was not refused (exit $SX_RC): $(grep -E 'STALE|EXCLUSION LOSS' <<<"$SX_OUT" | head -2)"
fi
# Its own acknowledgement DROPS the row rather than carrying it — an operator
# saying "the derivation is right, the held-out decision is spent". A carry here
# would be the incoherence the refusal exists to prevent, just typed by hand.
emit_spec "$TMP/promoted-spec.json" \
  bash "$GEN" --workflows "$REPO_ROOT/.github/workflows" --fixture-dir "$FIXP" \
  --merge-base "$STALEX" --sha e34031104 --sha f69cfb1f6 \
  "${ACK[@]}" --expect-promoted "Cloud gate" --out "$TMP/promoted-spec.json" || true
if jq -e '([.exclusions[].context] | index("Cloud gate") | not)
          and ([.protection.required_status_checks.checks[].context] | index("Cloud gate"))' \
     "$TMP/promoted-spec.json" >/dev/null 2>&1; then
  ok "…and --expect-promoted DROPS that row instead of carrying it, so no context is emitted as both required and excluded"
else
  fail_emit "$(why_emit "the promoted acknowledgement left the spec self-contradictory: $(jq -c '[.exclusions[].context] | index("Cloud gate")' "$TMP/promoted-spec.json" 2>&1)")"
fi

# ── THE INTERSECTION, IN BOTH DIRECTIONS (cgsiw-s4 c6) ──────────────────────
#
# The clause above proves ONE direction, and only for ONE name: a committed
# EXCLUSION (`Cloud gate`) that this run derives as REQUIRED is refused, and its
# acknowledgement drops the row. That leaves the mirror unasserted. A spec can
# also go incoherent the other way round — a context the COMMITTED spec requires
# arriving in the emitted `.exclusions` — and nothing here would have noticed,
# because every predicate above is keyed on `Cloud gate` by name.
#
# So state the invariant as a SET operation over the whole emitted document,
# spelled out in both directions rather than once (a jq `index` on one list is
# not a symmetric read of two: it asks whether THIS name is on THAT list, and
# the answer depends on which list you iterate). Applied to every spec this
# section had the generator write.
rc_intersect_empty() { # <spec.json> -> prints the offending contexts, if any
  jq -r '([.protection.required_status_checks.checks[]?.context] // []) as $req
         | ([.exclusions[]?.context] // []) as $exc
         | (($req | map(. as $c | $exc | index($c) != null) | indices(true) | map($req[.])) +
            ($exc | map(. as $c | $req | index($c) != null) | indices(true) | map($exc[.])))
         | unique | .[]' "$1" 2>/dev/null
}
RC_INT_BAD=""
for rc_int_f in "$TMP/seeded-spec.json" "$TMP/promoted-spec.json"; do
  [ -s "$rc_int_f" ] || { RC_INT_BAD="$RC_INT_BAD $(basename "$rc_int_f"):unwritten"; continue; }
  rc_int_hits="$(rc_intersect_empty "$rc_int_f" | tr '\n' ',')"
  [ -z "$rc_int_hits" ] || RC_INT_BAD="$RC_INT_BAD $(basename "$rc_int_f"):$rc_int_hits"
done
# Non-vacuity FIRST: a predicate that reads zero names from both lists reports an
# empty intersection for the same reason an empty file does.
RC_INT_REQ_N="$(jq '[.protection.required_status_checks.checks[]?.context] | length' "$TMP/promoted-spec.json" 2>/dev/null || echo 0)"
RC_INT_EXC_N="$(jq '[.exclusions[]?.context] | length' "$TMP/promoted-spec.json" 2>/dev/null || echo 0)"
if [ "$RC_INT_REQ_N" -ge 1 ] && [ "$RC_INT_EXC_N" -ge 1 ] && [ -z "$RC_INT_BAD" ]; then
  ok "the emitted spec's required×excluded intersection is EMPTY in BOTH directions ($RC_INT_REQ_N required × $RC_INT_EXC_N excluded, read as a set operation over the whole document rather than an \`index\` on one name)"
elif [ "$RC_INT_REQ_N" -lt 1 ] || [ "$RC_INT_EXC_N" -lt 1 ]; then
  bad "the intersection clause read $RC_INT_REQ_N required and $RC_INT_EXC_N excluded context(s) — one empty list makes the predicate vacuous"
else
  bad "a context is emitted as BOTH required and excluded:$RC_INT_BAD"
fi
# …and the committed side of the mirror: no context the COMMITTED spec REQUIRES
# may arrive in an emitted `.exclusions`. This is the direction the clause above
# does not cover at all.
RC_INT_CROSS="$(jq -r --slurpfile b "$SPEC" \
  '[.exclusions[]?.context] as $exc
   | [$b[0].protection.required_status_checks.checks[]?.context]
   | map(. as $c | select($exc | index($c) != null)) | .[]' \
  "$TMP/promoted-spec.json" 2>/dev/null | tr '\n' ',')"
if [ -z "$RC_INT_CROSS" ]; then
  ok "…and no context the COMMITTED spec REQUIRES appears in the emitted exclusions (committed-REQUIRED × derived-EXCLUDED — the direction the \`Cloud gate\` clause above never reads)"
else
  bad "a committed REQUIRED context was emitted as an exclusion: $RC_INT_CROSS"
fi
# MUTATION PROOF of the predicate itself. Both clauses above are ASSERTIONS over
# a document, not a guard with a call site to remove — so what has to be shown is
# that the predicate can SEE the state it forbids. Plant the contradiction in a
# scratch copy and it must name the planted context, in both directions.
RC_INT_MUT="$TMP/int-contradiction.json"
RC_INT_PLANT="$(jq -r '.protection.required_status_checks.checks[0].context' "$TMP/promoted-spec.json" 2>/dev/null)"
jq --arg c "$RC_INT_PLANT" '.exclusions += [{context: $c, reason: "PLANTED BY THE TEST SUITE"}]' \
  "$TMP/promoted-spec.json" > "$RC_INT_MUT" 2>/dev/null || : > "$RC_INT_MUT"
RC_INT_MUT_HITS="$(rc_intersect_empty "$RC_INT_MUT" | tr '\n' ',')"
if [ -n "$RC_INT_PLANT" ] && [ "$RC_INT_MUT_HITS" = "$RC_INT_PLANT," ]; then
  ok "…and the predicate is mutation-proven able to fail: planting \`$RC_INT_PLANT\` on the exclusion list of an otherwise-coherent spec makes it name exactly that context (mutation-proven able to fail)"
else
  bad "the planted both-lists contradiction was not reported (planted '$RC_INT_PLANT', predicate said '${RC_INT_MUT_HITS:-nothing}') — the intersection clauses above are vacuous"
fi

section "14e. THE EMIT'S ARGV SHAPE — no single jq argument may cross Linux's 128 KiB per-argument cap"

# WHAT BROKE, AND WHY NO ASSERTION IN THIS FILE SAW IT. Until 2026-09-13 the emit
# passed the whole committed spec to jq as `--argjson base "$base_json"` — one
# execve argument holding the entire file. Linux caps a SINGLE argument at
# MAX_ARG_STRLEN (32 pages = 131072 bytes) independently of ARG_MAX, so the cap
# is a per-string one that total-size headroom never relieves. #17989 grew
# .github/required-checks.json from 98,463 to 133,127 bytes (661e87d9f) to give
# the 22 unaccounted rendered names a written status — and from that commit EVERY
# generator call on a Linux runner died with
#   scripts/required-checks-generate.sh: line 1493: /usr/bin/jq: Argument list too long
# exit 126. §14/§14b/§24 and the promoted-spec clauses all route that through
# `fail_emit` into BLOCKED, which is correct — it IS a producer refusal — and the
# workflow then reds as a HOLD. Measured: required-checks-drift concluded failure
# on every main head from 661e87d9f (run 34745232714) through a9f727cbc (run
# 34752269932) with the census clause GREEN underneath it, i.e. the drift detector
# had stopped being able to say anything about drift.
#
# MACOS CANNOT REPRODUCE IT: Darwin enforces a total ARG_MAX (~1 MiB) and no
# per-argument cap, so the same call succeeds on a developer laptop and dies in
# CI. A test that waited for the limit would therefore be a test that only ever
# runs in the place it cannot help. So this section asserts the SHAPE instead —
# it measures the longest single argument every jq call in a full emit receives,
# on any platform, and refuses one over the cap.
RC_ARGV_DIR="$TMP/argv-shim"
RC_ARGV_LOG="$TMP/argv-maxlen.txt"
mkdir -p "$RC_ARGV_DIR"
: > "$RC_ARGV_LOG"
RC_REAL_JQ="$(command -v jq)"
# LC_ALL=C makes bash's ${#a} count BYTES, which is the quantity execve measures;
# under a UTF-8 locale it counts characters and would under-report every reason
# string carrying an em dash — the exact strings that make this file large.
cat > "$RC_ARGV_DIR/jq" <<RC_SHIM
#!/usr/bin/env bash
LC_ALL=C
rc_max=0
for rc_a in "\$@"; do
  rc_n=\${#rc_a}
  [ "\$rc_n" -gt "\$rc_max" ] && rc_max=\$rc_n
done
printf '%s\n' "\$rc_max" >> "$RC_ARGV_LOG"
exec "$RC_REAL_JQ" "\$@"
RC_SHIM
chmod +x "$RC_ARGV_DIR/jq"

# MAX_ARG_STRLEN on Linux: 32 pages x 4096. Not a preference — the kernel's own
# constant (fs/exec.c), unchanged across every runner image this repo uses.
RC_ARGV_CAP=131072

# THE SHIM CANNOT MEASURE WHAT THE KERNEL REFUSES TO START. On Linux the plant
# below dies in execve BEFORE the shim's first line runs, so the over-cap
# argument is never logged and the maximum reads like an ordinary small one —
# measured in CI 2026-09-13: `FAIL the planted argv argument measured 2012
# byte(s)`, on a runner where the fault the plant reproduces is precisely what
# killed it. The probe therefore keeps the producer's EXIT STATUS and OUTPUT
# beside the measurement: over-cap-by-measurement (Darwin, which has no
# per-argument cap) and refused-by-name (Linux) are two readings of one fault,
# and the clause below accepts either as the detection.
rc_argv_probe() {  # $1 = the emit's --out path, rest = the command; sets RC_PROBE_*
  local out="$1"; shift
  : > "$RC_ARGV_LOG"
  rm -f "$out"
  RC_PROBE_OUT="$(PATH="$RC_ARGV_DIR:$PATH" "$@" 2>&1)" && RC_PROBE_RC=0 || RC_PROBE_RC=$?
  RC_PROBE_CALLS="$(grep -c . "$RC_ARGV_LOG" || true)"
  RC_PROBE_MAX="$(awk 'BEGIN{m=0} {if ($1+0 > m) m=$1+0} END{print m}' "$RC_ARGV_LOG")"
  RC_PROBE_SPEC=0; [ -s "$out" ] && RC_PROBE_SPEC=1
  return 0
}

rc_argv_probe "$TMP/argv-spec.json" \
  bash "$GEN" "${FIXARGS[@]}" "${ACK[@]}" --out "$TMP/argv-spec.json"
RC_ARGV_MAX="$RC_PROBE_MAX"
RC_ARGV_CALLS="$RC_PROBE_CALLS"
RC_ARGV_SPEC="$RC_PROBE_SPEC"

# THE PRECONDITION, FIRST: a shim that was never reached measures nothing, and an
# empty log would otherwise read byte-identically to "every argument is small".
if [ "${RC_ARGV_CALLS:-0}" -gt 0 ] && [ "$RC_ARGV_SPEC" -eq 1 ]; then
  ok "the shim is on the path the emit actually walks: $RC_ARGV_CALLS jq call(s) observed in one full emit, and the emit still wrote its spec (generator exit $RC_PROBE_RC)"
else
  bad "the argv shim recorded ${RC_ARGV_CALLS:-0} jq call(s) and the emit wrote $( [ "$RC_ARGV_SPEC" -eq 1 ] && echo "a spec" || echo "nothing") (generator exit $RC_PROBE_RC) — this section would be vacuous, fix the shim before reading the clause below"
fi

if [ -n "$RC_ARGV_MAX" ] && [ "$RC_ARGV_MAX" -le "$RC_ARGV_CAP" ]; then
  ok "no single jq argument in the emit exceeds MAX_ARG_STRLEN: longest is $RC_ARGV_MAX byte(s) of $RC_ARGV_CAP (committed spec is $(wc -c < "$SPEC" | tr -d ' ') bytes, and it travels by --slurpfile, not argv)"
else
  bad "a single jq argument is ${RC_ARGV_MAX:-unmeasured} byte(s), over the $RC_ARGV_CAP-byte per-argument cap — this emit dies \`Argument list too long\` (exit 126) on every Linux runner while passing on macOS"
fi

# MUTATION: the clause is only worth its line if it can SEE the shape it forbids.
# Plant the committed spec back into argv as one `--arg`, which is byte-for-byte
# the shape 661e87d9f hit, and leave the --slurpfile inputs alone so the emit
# still succeeds — the single variable under test is the argv shape, not the
# output.
RC_ARGV_MUT="$TMP/gen-argv-plant.sh"
sed 's|--slurpfile base_in "$argdir/base.json" \\|--slurpfile base_in "$argdir/base.json" --arg argv_plant "$base_json" \\|' \
  "$GEN" > "$RC_ARGV_MUT"
if grep -q 'argv_plant' "$RC_ARGV_MUT"; then
  ok "the argv-plant mutation applies: a copy of the generator passes the committed spec as one execve argument again"
else
  bad "the argv-plant mutation did not apply — the emit's --slurpfile line moved, so the proof below is vacuous"
fi
rc_argv_probe "$TMP/argv-plant-spec.json" \
  bash "$RC_ARGV_MUT" "${FIXARGS[@]}" "${ACK[@]}" --out "$TMP/argv-plant-spec.json"
RC_ARGV_MUT_MAX="$RC_PROBE_MAX"
RC_ARGV_MUT_E2BIG=0
case "$RC_PROBE_OUT" in *"Argument list too long"*) RC_ARGV_MUT_E2BIG=1 ;; esac
if [ "${RC_ARGV_MUT_MAX:-0}" -gt "$RC_ARGV_CAP" ]; then
  ok "…and with the spec back in argv the SAME measurement reads $RC_ARGV_MUT_MAX byte(s) — over the cap, so this clause reds on exactly the regression it was written for (mutation-proven able to fail, by measurement: this kernel has no per-argument cap)"
elif [ "$RC_ARGV_MUT_E2BIG" -eq 1 ] && [ "$RC_PROBE_RC" -ne 0 ] && [ "$RC_PROBE_SPEC" -eq 0 ]; then
  ok "…and with the spec back in argv this kernel REFUSES the emit by name — the producer exits $RC_PROBE_RC writing no spec and says \`Argument list too long\` (mutation-proven able to fail, by the kernel: execve dies before the shim's first line, which is why the measurement above reads only $RC_ARGV_MUT_MAX byte(s))"
else
  bad "the planted argv argument measured ${RC_ARGV_MUT_MAX:-nothing} byte(s), not over $RC_ARGV_CAP, AND the producer did not refuse by name (exit $RC_PROBE_RC, spec written=$RC_PROBE_SPEC) — the clause above cannot be shown able to fail"
fi

section "14f. THE CONSUMERS' ARGV SHAPE — the floor and the verifier read the SAME growing file, and neither may put it in argv"

# §14e closed the PRODUCER. This closes the two CONSUMERS, because the fault is a
# property of the FILE, not of the script that happened to hit it first: every
# tool in this family reads .github/required-checks.json, and that file grew from
# 98,463 to 133,127 bytes in a single PR (661e87d9f / #17989) and stood at
# 136,352 bytes at e029337793eb (measured 2026-09-13; the clauses below print
# the live number, this one dates itself deliberately). Whatever crosses MAX_ARG_STRLEN
# next will cross it the same way: a value that was comfortably small on the day
# it was written.
#
# LEFT STANDING DELIBERATELY, THEN CLOSED HERE. The #18123 fix converted the
# generator only, so its hunk stayed readable, and filed the survivor rather than
# forgetting it: scripts/required-checks-floor.sh passed the spec's whole
# `_readme` array as one execve argument (`--argjson g "$got_readme"`). Measured
# on origin/main at e029337793eb, 2026-09-13: `_readme` serialises to 8,005 bytes
# against the 131,072-byte cap — LATENT at roughly 16x margin, not live, and
# closing, because `_readme` is where essentially all of this file's growth goes
# (136,352 bytes of spec, of which `.protection` is 509). The floor now passes
# every spec-derived value by --slurpfile; scripts/required-checks-verify.sh
# still passes `.protection`-derived values in argv and is recorded SAFE for a
# reason this section MEASURES rather than asserts: those values are the
# protection subtree, which never carries `_readme` at all.
#
# MACOS CANNOT REPRODUCE ANY OF IT. Darwin enforces a total ARG_MAX and no
# per-argument cap, so every call here succeeds on a developer laptop at any
# size, and a local green proves nothing whatever about whether a Linux runner
# can start the process. That is the whole reason this clause measures a SHAPE
# on every platform instead of waiting for a size.
RC_CONS_CAP=131072

# One probe, no --out contract: the floor and the verifier write verdicts to
# stdout/stderr, so the PRECONDITION is that the shim saw calls at all. An empty
# log reads byte-identically to "every argument is small", which is why the
# call count is asserted separately below before any maximum is believed.
rc_cons_probe() {  # $@ = the command; sets RC_CONS_*
  : > "$RC_ARGV_LOG"
  RC_CONS_OUT="$(PATH="$RC_ARGV_DIR:$PATH" "$@" 2>&1)" && RC_CONS_RC=0 || RC_CONS_RC=$?
  RC_CONS_CALLS="$(grep -c . "$RC_ARGV_LOG" || true)"
  RC_CONS_MAX="$(awk 'BEGIN{m=0} {if ($1+0 > m) m=$1+0} END{print m}' "$RC_ARGV_LOG")"
  RC_CONS_E2BIG=0
  case "$RC_CONS_OUT" in *"Argument list too long"*) RC_CONS_E2BIG=1 ;; esac
  return 0
}

# A full floor run against the COMMITTED spec as both reference and candidate —
# the shape that walks every jq call in the script, including the _readme clause.
rc_cons_probe bash "$FLOOR" --reference "$SPEC" "$SPEC"
RC_FLOOR_MAX="$RC_CONS_MAX"; RC_FLOOR_CALLS="$RC_CONS_CALLS"; RC_FLOOR_RC="$RC_CONS_RC"
RC_FLOOR_VERDICT=0
case "$RC_CONS_OUT" in *"FLOOR OK"*) RC_FLOOR_VERDICT=1 ;; esac

if [ "${RC_FLOOR_CALLS:-0}" -gt 0 ] && [ "$RC_FLOOR_VERDICT" -eq 1 ]; then
  ok "the shim is on the path the floor actually walks: $RC_FLOOR_CALLS jq call(s) in one full floor run, and the run still reached its verdict (exit $RC_FLOOR_RC, FLOOR OK printed)"
else
  bad "the argv shim recorded ${RC_FLOOR_CALLS:-0} jq call(s) and the floor $( [ "$RC_FLOOR_VERDICT" -eq 1 ] && echo "printed" || echo "did NOT print") a verdict (exit $RC_FLOOR_RC) — this section would be vacuous, fix the probe before reading the clauses below"
fi

if [ -n "$RC_FLOOR_MAX" ] && [ "$RC_FLOOR_MAX" -le "$RC_CONS_CAP" ]; then
  ok "no single jq argument in a full floor run exceeds MAX_ARG_STRLEN: longest is $RC_FLOOR_MAX byte(s) of $RC_CONS_CAP (the spec is $(wc -c < "$SPEC" | tr -d ' ') bytes and its _readme $(jq -c '._readme // []' "$SPEC" | tr -d '\n' | wc -c | tr -d ' '); both travel by --slurpfile, not argv)"
else
  bad "a single jq argument in the floor run is ${RC_FLOOR_MAX:-unmeasured} byte(s), over the $RC_CONS_CAP-byte per-argument cap — this floor dies \`Argument list too long\` on every Linux runner while passing on macOS, and a floor that cannot start is a floor that cannot refuse"
fi

# THE SIBLING, MEASURED RATHER THAN TRUSTED. required-checks-verify.sh keeps
# `--argjson w "$(jq -c '.protection.required_status_checks.checks' "$SPEC")"`
# and `--argjson spec "$(jq -c '.protection' "$SPEC")"` in argv. Recording a site
# as safe is only worth its line if something re-measures it, so the same probe
# walks a full verify run: the day `.protection` starts carrying the growth,
# this clause reds here instead of the runner refusing the process there.
if [ -f "$TMP/enforced.json" ] && [ -f "$TMP/rb.json" ] && [ -f "$TMP/runs.json" ]; then
  rc_cons_probe bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe
  RC_VERIFY_MAX="$RC_CONS_MAX"; RC_VERIFY_CALLS="$RC_CONS_CALLS"
  if [ "${RC_VERIFY_CALLS:-0}" -gt 0 ] && [ "${RC_VERIFY_MAX:-0}" -le "$RC_CONS_CAP" ]; then
    ok "…and no single jq argument in a full verify run exceeds the cap either: longest is $RC_VERIFY_MAX byte(s) of $RC_CONS_CAP over $RC_VERIFY_CALLS call(s) — the argv values there are the .protection subtree ($(jq -c '.protection' "$SPEC" | tr -d '\n' | wc -c | tr -d ' ') bytes), which never carries _readme"
  else
    bad "the verify run recorded ${RC_VERIFY_CALLS:-0} jq call(s) with a longest argument of ${RC_VERIFY_MAX:-unmeasured} byte(s) against the $RC_CONS_CAP-byte cap — either the probe missed the run or .protection has grown into the same fault the floor just left"
  fi
else
  bad "the §6 verify fixtures are missing, so the verifier's argv shape went unmeasured — this is a gap, not a pass"
fi

# MUTATION: the floor clause is only worth its line if it can SEE the shape it
# forbids. Plant the whole reference spec back into argv on the same jq call the
# conversion touched — byte-for-byte the shape 661e87d9f hit in the generator,
# and the shape `_readme` reaches on its own after roughly one more #17989.
RC_CONS_MUT="$TMP/floor-argv-plant.sh"
sed 's|--slurpfile g_in "$argdir/got.json"|--slurpfile g_in "$argdir/got.json" --arg argv_plant "$ref"|' \
  "$FLOOR" > "$RC_CONS_MUT"
if grep -q 'argv_plant' "$RC_CONS_MUT"; then
  ok "the argv-plant mutation applies: a copy of the floor passes the whole reference spec as one execve argument again"
else
  bad "the argv-plant mutation did not apply — the floor's --slurpfile line moved, so the proof below is vacuous"
fi
rc_cons_probe bash "$RC_CONS_MUT" --reference "$SPEC" "$SPEC"
RC_MUT_MAX="$RC_CONS_MAX"; RC_MUT_RC="$RC_CONS_RC"; RC_MUT_E2BIG="$RC_CONS_E2BIG"
RC_MUT_VERDICT=0
case "$RC_CONS_OUT" in *"FLOOR OK"*) RC_MUT_VERDICT=1 ;; esac
if [ "${RC_MUT_MAX:-0}" -gt "$RC_CONS_CAP" ]; then
  ok "…and with the spec back in argv the SAME measurement reads $RC_MUT_MAX byte(s) — over the $RC_CONS_CAP-byte cap, so this clause reds on exactly the regression it was written for (mutation-proven able to fail, BY MEASUREMENT: this kernel has no per-argument cap)"
elif [ "$RC_MUT_E2BIG" -eq 1 ] && [ "$RC_MUT_RC" -ne 0 ] && [ "$RC_MUT_VERDICT" -eq 0 ]; then
  ok "…and with the spec back in argv this kernel REFUSES the floor BY NAME — it exits $RC_MUT_RC printing no verdict and says \`Argument list too long\` (mutation-proven able to fail, BY THE KERNEL: execve dies before the shim's first line, which is why the measurement above reads only $RC_MUT_MAX byte(s) — the trap §14e hit in CI on 2026-09-13)"
else
  bad "the planted argv argument measured ${RC_MUT_MAX:-nothing} byte(s), not over $RC_CONS_CAP, AND the floor did not refuse by name (exit $RC_MUT_RC, verdict printed=$RC_MUT_VERDICT) — the floor clause above cannot be shown able to fail"
fi

section "14g. ACK_EX IS A RATCHET IN BOTH DIRECTIONS — a needed name deleted reds, and so does a name no row needs"

# WHY (cch-w57-fu-exclusion-acks-are-typed-by-hand-every-regeneration). The
# header above ACK_EX says a row that STOPS being unrenderable reds this file.
# From a33e5ae39 (2026-09-10) that held in one direction only:
# scripts/required-checks-ack-derive.sh redded a MISSING acknowledgement and
# printed an EXTRA one as "note: ... (harmless ...)", exit 0. #19991 deleted two
# such names by hand after they sat unread. The deriver now reds on both; this
# section proves each direction by mutating a scratch copy of THIS file and
# re-running the deriver against the set it derived from the real tree.
#
# ONE derive (two generator passes over the frozen pair), then three cheap
# compares via --derived: the mutation arms test the ACK side only, which is
# the whole subject — the derivation is the deriver's own selftest's job
# (elixir.yml, `required-checks-ack-derive-selftest`).
ACKD="$REPO_ROOT/scripts/required-checks-ack-derive.sh"
ACKD_HARNESS="$REPO_ROOT/scripts/required-checks.test.sh"
ACKD_DER="$TMP/ackd-derived.txt"
ACKD_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --dump-derived "$ACKD_DER" 2>&1)" && ACKD_RC=0 || ACKD_RC=$?
if [ "$ACKD_RC" -eq 0 ] && grep -q "OK  ACK_EX == the derived set" <<<"$ACKD_OUT" \
   && ! grep -qE "^ +(MISSING|EXTRA) ACK_EX " <<<"$ACKD_OUT"; then
  ok "the real tree: ACK_EX equals the derived set exactly — 0 MISSING, 0 EXTRA ($(grep -o 'all [0-9]* derived rows' <<<"$ACKD_OUT"))"
else
  bad "the real tree's ACK_EX is not the derived set (exit $ACKD_RC): $(grep -m5 -E '^ +(MISSING|EXTRA) ACK_EX |CANNOT READ' <<<"$ACKD_OUT" | tr '\n' '⏎')"
fi
if [ -s "$ACKD_DER" ]; then
  ok "the precondition holds: the derived set was dumped ($(wc -l < "$ACKD_DER" | tr -d ' ') names) for the arms below"
else
  bad "the deriver dumped no derived set — every arm below would be vacuous"
fi

# CONTROL: the untouched harness through the --derived path is GREEN, so a red
# below is the mutation's and not the path's.
ACKD_C_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_HARNESS" --derived "$ACKD_DER" 2>&1)" && ACKD_C_RC=0 || ACKD_C_RC=$?
if [ "$ACKD_C_RC" -eq 0 ]; then
  ok "control: the untouched harness through --derived is GREEN"
else
  bad "control: the untouched harness through --derived is not green (exit $ACKD_C_RC): $(head -3 <<<"$ACKD_C_OUT" | tr '\n' '⏎')"
fi

# ARM 1 — PLANT an EXTRA. One name no .exclusions row carries, right after the
# `ACK_EX=(` line of a scratch copy.
ACKD_PLANT="Planted by §14g — no .exclusions row carries this name"
ACKD_PSRC="$TMP/ackd-harness-planted.sh"
ACKD_PLANT="$ACKD_PLANT" awk '{ print }
  !d && /^ACK_EX=\(/ { printf "        --expect-unrendered \"%s\"\n", ENVIRON["ACKD_PLANT"]; d = 1 }' \
  "$ACKD_HARNESS" > "$ACKD_PSRC"
if [ "$(wc -l < "$ACKD_PSRC" | tr -d ' ')" -eq $(( $(wc -l < "$ACKD_HARNESS" | tr -d ' ') + 1 )) ] \
   && grep -qF -e "--expect-unrendered \"$ACKD_PLANT\"" "$ACKD_PSRC"; then
  ok "the plant applies: the scratch copy is one ACK_EX line longer and carries the planted name"
else
  bad "the plant did not apply — ACK_EX=( moved, so the proof below is vacuous"
fi
ACKD_P_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_PSRC" --derived "$ACKD_DER" 2>&1)" && ACKD_P_RC=0 || ACKD_P_RC=$?
if [ "$ACKD_P_RC" -eq 1 ] && grep -qF "EXTRA ACK_EX  $ACKD_PLANT" <<<"$ACKD_P_OUT" \
   && grep -qE "^  $ACKD_PSRC:[0-9]+: +--expect-unrendered \"$ACKD_PLANT\"$" <<<"$ACKD_P_OUT" \
   && ! grep -q "MISSING ACK_EX " <<<"$ACKD_P_OUT"; then
  ok "an EXTRA ACK_EX name REDS (exit 1), NAMES it, and prints the exact FILE:LINE to delete — and nothing else moved"
else
  bad "the planted EXTRA did not red by name with its delete line (exit $ACKD_P_RC): $(grep -m5 -E 'ACK_EX|CANNOT READ|note:' <<<"$ACKD_P_OUT" | tr '\n' '⏎')"
fi

# ARM 2 — DELETE a needed one. The victim is the first standalone ACK_EX line
# (not the one carrying `ACK_EX=(`, not the one carrying the closing paren),
# and it must be in the derived set, or the deletion proves nothing.
ACKD_VICTIM="$(awk '/^ACK_EX=\(/{f=1; next}
  f && /^[[:space:]]+--expect-unrendered "[^"$]*"[[:space:]]*$/ {
    sub(/^[[:space:]]+--expect-unrendered "/, ""); sub(/"[[:space:]]*$/, ""); print; exit }' "$ACKD_HARNESS")"
if [ -n "$ACKD_VICTIM" ] && grep -qxF "$ACKD_VICTIM" "$ACKD_DER"; then
  ok "the deletion victim is a derived, acknowledged name: $ACKD_VICTIM"
else
  bad "no standalone ACK_EX line names a derived row (victim='$ACKD_VICTIM') — the deletion arm would be vacuous"
fi
ACKD_DSRC="$TMP/ackd-harness-deleted.sh"
ACKD_VICTIM="$ACKD_VICTIM" awk '!d && /--expect-unrendered/ && index($0, "\"" ENVIRON["ACKD_VICTIM"] "\"") { d = 1; next } { print }' \
  "$ACKD_HARNESS" > "$ACKD_DSRC"
ACKD_D_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_DSRC" --derived "$ACKD_DER" 2>&1)" && ACKD_D_RC=0 || ACKD_D_RC=$?
if [ "$ACKD_D_RC" -eq 1 ] && grep -qF "MISSING ACK_EX  $ACKD_VICTIM" <<<"$ACKD_D_OUT" \
   && ! grep -q "EXTRA ACK_EX " <<<"$ACKD_D_OUT"; then
  ok "a needed ACK_EX name DELETED reds (exit 1) and NAMES it — and nothing else moved"
else
  bad "deleting $ACKD_VICTIM did not red by name (exit $ACKD_D_RC): $(grep -m5 -E 'ACK_EX|CANNOT READ' <<<"$ACKD_D_OUT" | tr '\n' '⏎')"
fi
