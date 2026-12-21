# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-loss.sh — §14, §14b of scripts/required-checks.test.sh:
# S1 and EXCLUSION LOSS, and the synthetic aggregator §14b/§15/§17 share.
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
