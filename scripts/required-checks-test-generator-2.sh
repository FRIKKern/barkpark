# shellcheck shell=bash
# shellcheck disable=SC2153,SC2154  # SPEC, TMP and the first half's names are set before this is sourced
# required-checks-test-generator-2.sh — §3d, §3e, §4 of scripts/required-checks.test.sh:
# the generator: catch-all jobs, the newest head, fail-closed feeds.
#
# A MODULE, the SECOND HALF of arm `generator`: sourced right after
# required-checks-test-generator.sh in one shell or lane (one RC_CHAINS chain), it reads
# what that half left behind. Read the suite's header and that file first.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-generator-2.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-generator-2.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac
[ -n "${RC_SUITE:-}" ] || { echo "required-checks-test-generator-2.sh: a module of scripts/required-checks.test.sh, sourced by it; run: bash scripts/required-checks.test.sh" >&2; exit 2; }
rc_after_arm generator

section "3d. a job named after an INPUT is a catch-all — the generator refuses it instead of letting it claim every name"

# THE SPECIMEN, and it was live in this repo: .github/workflows/cp-ops.yml
# declared `jobs.run.name: ${{ inputs.operation }}`. tmpl_to_regex turns that
# into `^.+$`, job_for_name returns the FIRST match in sort order, and cp-ops
# sorts ahead of doc-gates / elixir / pr-task-gate / reland-check — so every one
# of their names was attributed to cp-ops's job and handed ITS provenance
# (coe=0, pf=0, needs=""). That erases the three fields S2/S3/S4 exclude on, and
# the run emitted SIX contexts at exit 0 including a PATHS-FILTERED name, which
# would have deadlocked main with a permanent "is expected."
#
# The harness could not see it: this fixture dir is hermetic and never reads
# .github/workflows/. So the specimen is planted HERE, and the real tree is
# asserted separately below.
cat > "$WF/poison.yml" <<'YAML'
name: poison
on:
  pull_request:
  workflow_dispatch:
    inputs:
      operation:
        type: choice
        options:
          - alpha
jobs:
  run:
    name: ${{ inputs.operation }}
    runs-on: ubuntu-latest
YAML
# `poison.yml` sorts ahead of probe.yml and red.yml, exactly as cp-ops.yml sorted
# ahead of the workflows it hijacked — so a first-match implementation loses.
POISON_OUT="$(bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA --sha shaB 2>&1)" && POISON_RC=0 || POISON_RC=$?
if [ "$POISON_RC" -ne 0 ] && grep -q "CATCH-ALL JOB NAME: poison.yml job 'run'" <<<"$POISON_OUT"; then
  ok "the generator REFUSES a catch-all job name and names the file and the job (exit $POISON_RC)"
else
  bad "the catch-all was not refused (exit $POISON_RC): $(head -2 <<<"$POISON_OUT")"
fi

# MUTATION PROOF. Remove the guard's CALL — one line, and the refusal is the
# only thing that goes — and the poison must come back: the run goes green and
# the advisory specimen S2 exists to catch is silently PROMOTED, because its
# continue-on-error provenance now belongs to poison.yml's job.
NOGUARD="$TMP/gen-noguard.sh"
sed -E 's/^( *)assert_no_catchall_job_names "\$idx"/\1: # GUARD REMOVED/' "$GEN" > "$NOGUARD"
if ! grep -q 'GUARD REMOVED' "$NOGUARD"; then
  bad "the mutation did not apply — the guard call is no longer on its own line, so the proof below is vacuous"
else
  ok "the mutation applies: the guard's call site is removed from a copy of the generator"
fi
NG_OUT="$(bash "$NOGUARD" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA --sha shaB --explain --out "$TMP/poison-spec.json" 2>&1)" && NG_RC=0 || NG_RC=$?
if [ "$NG_RC" -eq 0 ] && grep -q "keep     Advisory gate  (poison.yml job 'run')" <<<"$NG_OUT"; then
  ok "…and without the guard the run goes GREEN and misattributes 'Advisory gate' to poison.yml — S2 is erased, the promotion is live (mutation-proven able to fail)"
else
  bad "the unguarded run did not reproduce the poison (exit $NG_RC): $(grep -E '  (keep|exclude) ' <<<"$NG_OUT" | head -3)"
fi
if [ -f "$TMP/poison-spec.json" ] && jq -e '[.protection.required_status_checks.checks[].context] | index("Advisory gate")' "$TMP/poison-spec.json" >/dev/null 2>&1; then
  ok "…and the unguarded SPEC really pins the advisory name (the promotion reaches the file that would be PUT, not just the ledger)"
else
  bad "the unguarded spec did not carry 'Advisory gate' (generator exit $NG_RC): $(if [ "$NG_RC" -ne 0 ]; then printf 'it REFUSED and wrote no poison-spec.json — its own output: %s' "$(printf '%s\n' "$NG_OUT" | grep -v '^[[:space:]]*$' | head -3 | tr '\n' '⏎')"; else jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/poison-spec.json" 2>&1; fi)"
fi
rm -f "$WF/poison.yml" "$TMP/poison-spec.json"

# The guard must not be a blanket ban on interpolation: a PARTIAL template is
# how every matrixed job in this repo is named, and refusing those would make
# the generator unusable rather than trustworthy.
cat > "$WF/partial.yml" <<'YAML'
name: partial
on:
  pull_request:
jobs:
  part:
    name: Partial ${{ matrix.otp }} gate
    runs-on: ubuntu-latest
YAML
PART_OUT="$(bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA --sha shaB 2>&1)" && PART_RC=0 || PART_RC=$?
if [ "$PART_RC" -eq 0 ] && ! grep -q "CATCH-ALL" <<<"$PART_OUT"; then
  ok "a PARTIAL interpolation (\`Partial \${{ matrix.otp }} gate\`) is NOT refused — the guard bans catch-alls, not templates"
else
  bad "the guard refused a partial template (exit $PART_RC): $(grep CATCH-ALL <<<"$PART_OUT" | head -1)"
fi
rm -f "$WF/partial.yml"

# THE REAL TREE. The hermetic specimen proves the guard fires; this proves the
# repo it protects is actually clean — the assertion that would have caught
# cp-ops.yml on the day it landed.
REAL_OUT="$(bash "$GEN" --workflows "$REPO_ROOT/.github/workflows" --fixture-dir "$FIX" --no-merge \
  --sha shaA --sha shaA --allow-single-sha 2>&1)" || true
if ! grep -q "CATCH-ALL JOB NAME" <<<"$REAL_OUT"; then
  ok "no job in .github/workflows/ carries a catch-all name — the real tree the generator reads in anger is clean"
else
  bad "a real workflow carries a catch-all job name: $(grep -o "CATCH-ALL JOB NAME: [^,]*" <<<"$REAL_OUT" | head -1)"
fi

# …AND THAT SILENCE HAS TO MEAN SOMETHING. The assertion above passes on the
# ABSENCE of a string, so it also passes when the generator dies before the scan
# ever reaches the real tree — an unrelated early `die`, a renamed flag, a broken
# fixture dir. That is the vacuous-green shape this epic exists to remove, so the
# same invocation over a COPY of the real tree, with one catch-all planted in it,
# must REFUSE. Clean + able-to-fail together are the claim; neither alone is.
REALCOPY="$TMP/real-workflows"
mkdir -p "$REALCOPY"
cp "$REPO_ROOT"/.github/workflows/*.yml "$REALCOPY/"
cat > "$REALCOPY/aaa-planted-poison.yml" <<'YAML'
name: planted
on:
  pull_request:
  workflow_dispatch:
    inputs:
      operation:
        type: string
jobs:
  run:
    name: ${{ inputs.operation }}
    runs-on: ubuntu-latest
YAML
PLANT_OUT="$(bash "$GEN" --workflows "$REALCOPY" --fixture-dir "$FIX" --no-merge \
  --sha shaA --sha shaA --allow-single-sha 2>&1)" && PLANT_RC=0 || PLANT_RC=$?
if [ "$PLANT_RC" -ne 0 ] && grep -q "CATCH-ALL JOB NAME: aaa-planted-poison.yml job 'run'" <<<"$PLANT_OUT"; then
  ok "…and the identical invocation over a COPY of the real tree with one catch-all planted REFUSES — the clean verdict above is a read, not a silence"
else
  bad "the real-tree scan could not be made to fail (exit $PLANT_RC): $(head -2 <<<"$PLANT_OUT")"
fi
rm -rf "$REALCOPY"

section "3e. S5 reads the NEWEST head in the main window, not the oldest"

# THE SPECIMEN: a name that was RED on main ten commits ago and has been GREEN
# ever since — which is what every freshly-fixed aggregator looks like on the day
# somebody wants to require it. `main_conclusions()` appends one row per (sha,
# name) in the order the shas arrive and `GET /commits` returns them NEWEST
# FIRST, so the FIRST row is the latest head. S5 took `tail -1` — the OLDEST head
# in the window — while its own comment said "latest COMPLETED conclusion" and
# the string it printed said the same. The two orderings disagree on exactly this
# fixture, and the disagreement excludes the name.
#
# Every other fixture in this file supplies ONE main sha, where head and tail are
# the same row; that is why the defect survived a suite this adversarial.
S5W="$TMP/s5-workflows"
S5F="$TMP/s5-fixtures"
mkdir -p "$S5W" "$S5F"
cat > "$S5W/cloud.yml" <<'YAML'
name: cloud
on:
  pull_request:
jobs:
  gate:
    name: Cloud gate
    runs-on: ubuntu-latest
YAML
# Two PR heads (the intersection needs two path shapes), both rendering it green.
for s in s5A s5B; do
  cat > "$S5F/checkruns-$s.json" <<'JSON'
{ "check_runs": [
  { "name": "Cloud gate", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } }
] }
JSON
done
# main window, NEWEST FIRST: the tip is green, the tail of the window is the old
# failure. head -1 -> success (keep); tail -1 -> failure (S5 RED ON MAIN).
printf 's5MAINnew\ns5MAINold\n' > "$S5F/main-shas.txt"
cat > "$S5F/checkruns-s5MAINnew.json" <<'JSON'
{ "check_runs": [
  { "name": "Cloud gate", "conclusion": "success", "started_at": "2026-07-29T00:00:00Z", "app": { "id": 15368 } }
] }
JSON
cat > "$S5F/checkruns-s5MAINold.json" <<'JSON'
{ "check_runs": [
  { "name": "Cloud gate", "conclusion": "failure", "started_at": "2026-07-20T00:00:00Z", "app": { "id": 15368 } }
] }
JSON

S5_OUT="$(bash "$GEN" --workflows "$S5W" --fixture-dir "$S5F" --no-merge --sha s5A --sha s5B --explain 2>&1 || true)"
if kept_in "$S5_OUT" "Cloud gate"; then
  ok "S5 keeps a name whose NEWEST main head is green (the old failure is out of date, not disqualifying)"
else
  bad "S5 excluded a name that is green on the newest main head: $(grep -E '  (keep|exclude) ' <<<"$S5_OUT" | head -2)"
fi

# MUTATION PROOF, and it is the whole point: put the ordering back the way it
# was, on a COPY, and the identical fixtures must exclude the name. Without this
# the assertion above passes on any implementation that happens to be green.
S5REG="$TMP/gen-s5-oldest.sh"
# `{ print $2; exit }` (first match wins) -> `{ v = $2 } END { print v }` (last
# match wins). Same awk program, same fields, opposite end of the window.
sed 's/{ print \$2; exit }/{ v = $2 } END { print v }/' "$GEN" > "$S5REG"
if ! grep -q 'END { print v }' "$S5REG"; then
  bad "the S5 ordering mutation did not apply — the awk clause moved, so the proof below is vacuous"
else
  ok "the S5 ordering mutation applies: a copy of the generator reads the OLDEST row again"
fi
S5_REG_OUT="$(bash "$S5REG" --workflows "$S5W" --fixture-dir "$S5F" --no-merge --sha s5A --sha s5B --explain 2>&1 || true)"
if excluded_by "$S5_REG_OUT" "Cloud gate" "S5 RED ON MAIN"; then
  ok "…and the OLDEST-row reading excludes it as 'S5 RED ON MAIN' — the ordering is load-bearing, and it is exactly the name wave 10 wants to register"
else
  bad "the regressed ordering did not exclude 'Cloud gate' — the fixture no longer discriminates: $(grep -E '  (keep|exclude) ' <<<"$S5_REG_OUT" | head -2)"
fi

# ═══ 4. fail-closed feeds ════════════════════════════════════════════════════

section "4. the generator fails closed — an unreadable or empty feed is never an empty spec"

echo '{ "check_runs": [] }' > "$FIX/checkruns-shaEMPTY.json"
if bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaEMPTY --sha shaA >/dev/null 2>&1; then
  bad "an EMPTY check-run feed generated a spec"
else
  ok "an EMPTY check-run feed is a hard failure"
fi
if bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaMISSING --sha shaA >/dev/null 2>&1; then
  bad "an unreadable feed generated a spec"
else
  ok "an unreadable feed is a hard failure"
fi

# ── THE EMPTY-FEED REFUSAL BELONGS TO THIS CALLER, AND A REFUSAL NOBODY CAN
#    DELETE IS A REFUSAL NOBODY HAS PROVEN ──────────────────────────────────
#
# `fetch_check_runs` no longer owns the read: it calls check_runs_rows_ext from
# scripts/lib/check-runs.sh, which returns an EMPTY feed as zero rows and exit 0
# ON PURPOSE (for the registration sampler a head with no runs is the cadence
# datum, so a primitive that died there could not be shared). The refusal above
# therefore has to live at the CALL SITE — and an adoption that silently
# inherited the lib's permissiveness would turn this fail-closed guard into a
# fail-open one with no test noticing. So: name the message, then delete it from
# a copy and watch the same fixture stop naming it.
RC4_EMPTY_OUT="$(bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaEMPTY --sha shaA 2>&1)" && RC4_EMPTY_RC=0 || RC4_EMPTY_RC=$?
if [ "$RC4_EMPTY_RC" -ne 0 ] && grep -q "refusing to generate a spec from nothing" <<<"$RC4_EMPTY_OUT"; then
  ok "…and it reds BY NAME — the generator's own refusal, not something the shared reader happened to raise"
else
  bad "the empty feed did not red with the generator's own refusal (exit $RC4_EMPTY_RC): $(head -2 <<<"$RC4_EMPTY_OUT")"
fi
RC4_NOEMPTY="$TMP/gen-no-empty-refusal.sh"
sed 's%^.*refusing to generate a spec from nothing.*$%    || : # EMPTY REFUSAL REMOVED%' "$GEN" > "$RC4_NOEMPTY"
RC4_MUTN="$(grep -c 'EMPTY REFUSAL REMOVED' "$RC4_NOEMPTY" || true)"
if [ "$RC4_MUTN" -ne 1 ]; then
  bad "the empty-refusal mutation applied $RC4_MUTN times, not 1 — the die moved, so the proof below is vacuous"
else
  ok "the mutation applies: the generator's empty-feed die is removed from a copy"
  RC4_MUT_OUT="$(bash "$RC4_NOEMPTY" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaEMPTY --sha shaA 2>&1)" || true
  # The mutant still reds — `selection produced ZERO contexts` is a downstream
  # backstop — but it reds for the WRONG REASON, naming the selection rather
  # than the empty feed that caused it. That difference is the whole point: the
  # call-site die is what turns "the sample was unusable" into a diagnosis.
  if grep -q "refusing to generate a spec from nothing" <<<"$RC4_MUT_OUT"; then
    bad "the mutant STILL refuses by name — the mutation did not reach the clause under test, so the proof above is vacuous"
  elif grep -q "selection produced ZERO contexts" <<<"$RC4_MUT_OUT"; then
    ok "…and WITHOUT it the identical empty feed falls through to the downstream backstop, which blames the SELECTION instead of the feed"
  else
    bad "the mutant neither refused by name nor hit the backstop — the fixture no longer discriminates: $(head -2 <<<"$RC4_MUT_OUT")"
  fi
fi
# NON-VACUITY OF THE EXPORT ABOVE. Every clause in this file runs with
# BARKPARK_CHECK_RUNS_LIB set, so the DEFAULT resolution — the one every real
# invocation and every other harness uses — would rot behind it unnoticed. Run
# the healthy sample once with the handle unset.
if env -u BARKPARK_CHECK_RUNS_LIB bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA --sha shaB >/dev/null 2>&1; then
  ok "the generator finds the shared reader on its own with BARKPARK_CHECK_RUNS_LIB UNSET — the handle is a mutant accommodation, not the production path"
else
  bad "the generator cannot resolve scripts/lib/check-runs.sh without the harness's handle — every other caller (bp-merge, the drift workflow, CI) would be broken"
fi
if bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA >/dev/null 2>&1; then
  bad "a single-sha sample was accepted without --allow-single-sha"
else
  ok "a single-sha sample is refused: one path shape cannot tell a universal check from a filtered one"
fi
