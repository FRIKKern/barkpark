# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-index.sh — §27, §29, §30, §28 of scripts/required-checks.test.sh:
# the generator index: parser forms, S4 absolute, S8, the dispatcher.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-index.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-index.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-index.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 27. the four generator PARSER forms this suite never planted ══════════

section "27. the generator index reads the forms GitHub accepts — quoted \`\"on\":\`, four continue-on-error spellings, step-level laundering, .yaml — and refuses one context on both lists"

# WHY EVERY FIXTURE HERE IS SYNTHETIC (cgsiw-s4, clause group B). Measured on
# origin/main before this section existed: the quoted-scalar `continue-on-error`
# spellings appear ZERO times in this file, `${{ }}` as a continue-on-error value
# ZERO times, a top-level `"on":` key ZERO times, and all four of the sections
# that copy the real tree do it with `cp "$REPO_ROOT"/.github/workflows/*.yml` —
# so a `.yaml` workflow is invisible to the SUITE for the same reason it was
# invisible to the GENERATOR. A clause built on the real-tree copy idiom would
# inherit the exact blindness it exists to catch, and would go quiet again the
# day somebody deletes the specimen from .github/workflows. Every fixture below
# is written into a fresh mktemp directory instead.
#
# Each mutation is a COPY of the generator with ONE anchor reverted, and each is
# asserted to have applied EXACTLY ONCE before its arm is believed — a sed that
# matched nothing produces a "mutant" identical to the original, and the disarm
# arm then passes for the wrong reason.

RC27="$TMP/rc27"
mkdir -p "$RC27"
rc27_feed() { # <dir> <sha>… — a green rendered row per name in RC27_NAMES
  local d="$1"; shift
  local s
  for s in "$@"; do
    jq -cn --args '{ check_runs: [ $ARGS.positional[]
      | { name: ., conclusion: "success", started_at: "2026-07-28T01:00:00Z", app: { id: 15368 } } ] }' \
      -- ${RC27_NAMES[@]+"${RC27_NAMES[@]}"} > "$d/checkruns-$s.json"
  done
}
rc27_gen() { # <generator> <workflow-dir> <fixture-dir> <shaA> <shaB> [extra args…]
  local g="$1" w="$2" f="$3" a="$4" b="$5"; shift 5
  RC27_OUT="$(bash "$g" --workflows "$w" --fixture-dir "$f" --no-merge --sha "$a" --sha "$b" --explain "$@" 2>&1)" \
    && RC27_RC=0 || RC27_RC=$?
}

# ── (a) THE QUOTED TRIGGER KEY ──────────────────────────────────────────────
# YAML 1.1 resolves a BARE `on` to the boolean true, which is why yamllint's
# `truthy` rule pushes authors to write `"on":` — and GitHub accepts it. Under a
# byte anchor of `/^on:/` the quoted twin reads as a workflow with NO triggers:
# `pf` never gets set, `/^jobs:/` still matches, and a paths-filtered job is
# emitted REQUIRED at exit 0. The two fixtures below are the SAME workflow
# differing in that one key, so nothing but the key can explain a divergence.
RC27_ON="$RC27/on"; RC27_ONF="$RC27/on-fix"
mkdir -p "$RC27_ON" "$RC27_ONF"
cat > "$RC27_ON/plain.yml" <<'YML'
name: Plain
on:
  pull_request:
    paths:
      - 'api/**'
jobs:
  a:
    name: Plain filtered gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
sed 's/^on:/"on":/; s/Plain filtered gate/Quoted filtered gate/' "$RC27_ON/plain.yml" > "$RC27_ON/quoted.yml"
RC27_NAMES=("Plain filtered gate" "Quoted filtered gate")
rc27_feed "$RC27_ONF" onA onB mainA
printf 'mainA\n' > "$RC27_ONF/main-shas.txt"
if [ "$(grep -c '^"on":$' "$RC27_ON/quoted.yml" || true)" -eq 1 ]; then
  ok "the quoted-trigger fixture really carries a top-level \`\"on\":\` key (0 occurrences of it existed anywhere in this suite before §27)"
else
  bad "the quoted-trigger fixture does not carry \`\"on\":\` — every clause below is vacuous"
fi
rc27_gen "$GEN" "$RC27_ON" "$RC27_ONF" onA onB
if excluded_by "$RC27_OUT" "Plain filtered gate" "S4 PATHS-FILTERED" \
   && excluded_by "$RC27_OUT" "Quoted filtered gate" "S4 PATHS-FILTERED"; then
  ok "the SAME paths-filtered workflow written \`on:\` and \`\"on\":\` both yield S4 PATHS-FILTERED — the trigger key is read by all three legal spellings"
else
  bad "the quoted twin did not reach S4 (exit $RC27_RC): $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
fi
RC27_MUT_ON="$TMP/gen-bytes-on.sh"
sed 's%^      /\^("on"|\\047on\\047|on)\[ \\t\]\*:/ { inon = 1; next }$%      /^on:/ { inon = 1; next } # TRIGGER ANCHOR REVERTED TO BYTES%' \
  "$GEN" > "$RC27_MUT_ON"
RC27_N="$(grep -c 'TRIGGER ANCHOR REVERTED TO BYTES' "$RC27_MUT_ON" || true)"
if [ "$RC27_N" -ne 1 ]; then
  bad "the trigger-anchor mutation applied $RC27_N times, not exactly 1 — the anchor moved, so the proof below is vacuous (note the index's copy is indented 6, workflow_has_head_trigger's 4)"
elif diff -q "$GEN" "$RC27_MUT_ON" >/dev/null 2>&1; then
  bad "the trigger-anchor mutant is byte-identical to the generator — nothing was reverted"
else
  ok "the trigger-anchor mutation applies exactly once, with a non-empty diff: a copy of the generator anchors on the bytes \`/^on:/\` again"
  rc27_gen "$RC27_MUT_ON" "$RC27_ON" "$RC27_ONF" onA onB
  if [ "$RC27_RC" -eq 0 ] && kept_in "$RC27_OUT" "Quoted filtered gate" \
     && excluded_by "$RC27_OUT" "Plain filtered gate" "S4 PATHS-FILTERED"; then
    ok "…and WITHOUT it the quoted twin is emitted REQUIRED at exit 0 while its identical unquoted sibling is still S4 — the D18/D20 deadlock, manufactured by the script written to prevent it (mutation-proven able to fail)"
  else
    bad "the byte-anchored copy did not require the quoted twin (exit $RC27_RC) — the clause above is vacuous: $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
  fi
fi

# ── (b) THE FOUR CONTINUE-ON-ERROR VALUE FORMS ──────────────────────────────
# `'true'`, `"true"`, `yes` and a `${{ … }}` expression are all continue-on-error
# to GitHub and all escaped a `: *true` literal match. `false` (literal) must
# stay BLOCKING — normalising the false spellings is the protective direction,
# since classifying a blocking job as advisory LOSES a gate.
RC27_COE="$RC27/coe"; RC27_COEF="$RC27/coe-fix"
mkdir -p "$RC27_COE" "$RC27_COEF"
{
  printf 'name: Coe\non: [pull_request]\njobs:\n'
  printf "  sq:\n    name: Single quoted gate\n    continue-on-error: 'true'\n    runs-on: ubuntu-latest\n    steps:\n      - run: 'true'\n"
  printf '  dq:\n    name: Double quoted gate\n    continue-on-error: "true"\n    runs-on: ubuntu-latest\n    steps:\n'
  printf "      - run: 'true'\n"
  printf '  ex:\n    name: Expression gate\n    continue-on-error: ${{ github.event_name == %s }}\n    runs-on: ubuntu-latest\n    steps:\n' "'push'"
  printf "      - run: 'true'\n"
  printf "  ys:\n    name: Yes gate\n    continue-on-error: yes\n    runs-on: ubuntu-latest\n    steps:\n      - run: 'true'\n"
  printf "  fl:\n    name: False gate\n    continue-on-error: false\n    runs-on: ubuntu-latest\n    steps:\n      - run: 'true'\n"
} > "$RC27_COE/coe.yml"
RC27_NAMES=("Single quoted gate" "Double quoted gate" "Expression gate" "Yes gate" "False gate")
rc27_feed "$RC27_COEF" coeA coeB mainA
printf 'mainA\n' > "$RC27_COEF/main-shas.txt"
rc27_gen "$GEN" "$RC27_COE" "$RC27_COEF" coeA coeB
RC27_MISS=""
for rc27_n in "Single quoted gate" "Double quoted gate" "Expression gate" "Yes gate"; do
  excluded_by "$RC27_OUT" "$rc27_n" "S2 ADVISORY" || RC27_MISS="$RC27_MISS [$rc27_n]"
done
if [ -z "$RC27_MISS" ] && kept_in "$RC27_OUT" "False gate"; then
  ok "all four continue-on-error spellings exclude S2 ADVISORY at job level — \`'true'\`, \`\"true\"\`, \`\${{ … }}\` and \`yes\` — while a literal \`false\` stays BLOCKING (losing a gate is never the safe direction)"
else
  bad "a continue-on-error spelling escaped S2 (exit $RC27_RC), missed:${RC27_MISS:- none}, false-gate kept: $(kept_in "$RC27_OUT" "False gate" && echo yes || echo NO)"
fi
RC27_MUT_COE="$TMP/gen-byte-coe.sh"
sed 's%^          coe = (vn == "false" || v == "(empty)") ? "" : v$%          coe = (v == "true") ? v : "" # BYTE LITERAL RESTORED%' "$GEN" > "$RC27_MUT_COE"
RC27_N="$(grep -c 'BYTE LITERAL RESTORED' "$RC27_MUT_COE" || true)"
if [ "$RC27_N" -ne 1 ]; then
  bad "the continue-on-error mutation applied $RC27_N times, not exactly 1 — the normalisation moved, so the proof below is vacuous"
else
  ok "the continue-on-error mutation applies exactly once: a copy of the generator matches the BYTES \`true\` again"
  rc27_gen "$RC27_MUT_COE" "$RC27_COE" "$RC27_COEF" coeA coeB
  RC27_LAUNDERED=""
  for rc27_n in "Single quoted gate" "Double quoted gate" "Expression gate" "Yes gate"; do
    kept_in "$RC27_OUT" "$rc27_n" && RC27_LAUNDERED="$RC27_LAUNDERED [$rc27_n]"
  done
  if [ "$RC27_RC" -eq 0 ] && [ "$(grep -c . <<<"$RC27_LAUNDERED")" -ge 1 ] \
     && [ "$RC27_LAUNDERED" = " [Single quoted gate] [Double quoted gate] [Expression gate] [Yes gate]" ]; then
    ok "…and WITHOUT it ALL FOUR are emitted REQUIRED at exit 0 — four checks that cannot report a failure, pinned as merge gates (mutation-proven able to fail)"
  else
    bad "the byte-literal copy did not launder all four (exit $RC27_RC, kept:${RC27_LAUNDERED:- none}) — the clause above is vacuous"
  fi
fi

# ── (c) STEP-LEVEL LAUNDERING, AND THE MIXED TWIN THAT MUST SURVIVE ─────────
# A job with no job-level key whose EVERY decision-bearing step is advisory
# publishes a check that cannot report a failure. It must produce the LOUD
# REFUSAL rather than a silent classification, because a job that MIXES advisory
# steps among blocking ones (the js-tests.yml `test` shape) is legitimate and
# demoting one to catch the other would EXCLUDE a real gate. Both arms, because
# a refusal with no mirror is one edit away from being a false red.
RC27_LDY="$RC27/laundry"; RC27_LDYF="$RC27/laundry-fix"
RC27_MIX="$RC27/mixed"; RC27_MIXF="$RC27/mixed-fix"
mkdir -p "$RC27_LDY" "$RC27_LDYF" "$RC27_MIX" "$RC27_MIXF"
cat > "$RC27_LDY/l.yml" <<'YML'
name: Laundry
on: [pull_request]
jobs:
  wash:
    name: Laundered gate
    runs-on: ubuntu-latest
    steps:
      - name: one
        run: 'true'
        continue-on-error: true
      - name: two
        uses: actions/checkout@v4
        continue-on-error: 'true'
YML
cat > "$RC27_MIX/m.yml" <<'YML'
name: Mixed
on: [pull_request]
jobs:
  test:
    name: Mixed gate
    runs-on: ubuntu-latest
    steps:
      - name: advisory
        run: 'true'
        continue-on-error: true
      - name: blocking
        run: 'true'
YML
RC27_NAMES=("Laundered gate"); rc27_feed "$RC27_LDYF" ldA ldB mainA; printf 'mainA\n' > "$RC27_LDYF/main-shas.txt"
RC27_NAMES=("Mixed gate");     rc27_feed "$RC27_MIXF" mxA mxB mainA; printf 'mainA\n' > "$RC27_MIXF/main-shas.txt"
rc27_gen "$GEN" "$RC27_LDY" "$RC27_LDYF" ldA ldB
if [ "$RC27_RC" -ne 0 ] && grep -q "EVERY DECISION-BEARING STEP IS ADVISORY" <<<"$RC27_OUT" \
   && grep -qF "job 'wash'" <<<"$RC27_OUT"; then
  ok "a job whose every decision-bearing step carries continue-on-error draws the LOUD REFUSAL BY NAME (exit $RC27_RC), never a silent classification"
else
  bad "step-level laundering was not refused by name (exit $RC27_RC): $(head -2 <<<"$RC27_OUT" | tr '\n' '⏎')"
fi
rc27_gen "$GEN" "$RC27_MIX" "$RC27_MIXF" mxA mxB
if [ "$RC27_RC" -eq 0 ] && kept_in "$RC27_OUT" "Mixed gate"; then
  ok "…and the js-tests shape — advisory steps MIXED among blocking ones — is NOT demoted and NOT refused: demoting it to catch the other would EXCLUDE a real gate"
else
  bad "the mixed-steps job was demoted or refused (exit $RC27_RC) — the refusal above has become a false red: $(head -2 <<<"$RC27_OUT" | tr '\n' '⏎')"
fi

# ── (d) THE .yaml GLOB ──────────────────────────────────────────────────────
# GitHub runs a `*.yaml` workflow exactly like a `*.yml` one. A `*.yml`-only
# index leaves the `.yaml` job UNMAPPED and states the factually FALSE reason
# "no job in <dir> publishes this name" — an operator sent to look for a
# deletion that never happened.
RC27_YM="$RC27/yamlmix"; RC27_YMF="$RC27/yamlmix-fix"
mkdir -p "$RC27_YM" "$RC27_YMF"
cat > "$RC27_YM/one.yml" <<'YML'
name: One
on: [pull_request]
jobs:
  a:
    name: Yml gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC27_YM/two.yaml" <<'YML'
name: Two
on: [pull_request]
jobs:
  b:
    name: Yaml gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
RC27_NAMES=("Yml gate" "Yaml gate"); rc27_feed "$RC27_YMF" ymA ymB mainA; printf 'mainA\n' > "$RC27_YMF/main-shas.txt"
rc27_gen "$GEN" "$RC27_YM" "$RC27_YMF" ymA ymB
if [ "$RC27_RC" -eq 0 ] && kept_in "$RC27_OUT" "Yaml gate" && kept_in "$RC27_OUT" "Yml gate"; then
  ok "a mixed .yml + .yaml fixture tree indexes BOTH spellings — the .yaml job is traced to two.yaml, not reported UNMAPPED"
else
  bad "the .yaml job was not indexed (exit $RC27_RC): $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
fi
RC27_MUT_YML="$TMP/gen-noyaml.sh"
sed 's%^  for f in "\$WORKFLOW_DIR"/\*\.yml "\$WORKFLOW_DIR"/\*\.yaml; do$%  for f in "$WORKFLOW_DIR"/*.yml; do # YAML GLOB REMOVED%' "$GEN" > "$RC27_MUT_YML"
RC27_N="$(grep -c 'YAML GLOB REMOVED' "$RC27_MUT_YML" || true)"
if [ "$RC27_N" -ne 1 ]; then
  bad "the glob mutation applied $RC27_N times, not exactly 1 — build_workflow_index's loop moved, so the proof below is vacuous"
else
  ok "the glob mutation applies exactly once: a copy of the generator indexes \`*.yml\` only"
  rc27_gen "$RC27_MUT_YML" "$RC27_YM" "$RC27_YMF" ymA ymB
  if excluded_by "$RC27_OUT" "Yaml gate" "S0 UNMAPPED" && kept_in "$RC27_OUT" "Yml gate"; then
    ok "…and WITHOUT it the .yaml job draws the factually FALSE \`S0 UNMAPPED: no job … publishes this name\` while its .yml sibling is untouched (mutation-proven able to fail)"
  else
    bad "the yml-only copy did not report the .yaml job UNMAPPED (exit $RC27_RC) — the clause above is vacuous: $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
  fi
fi

# ── (e) ONE CONTEXT ON BOTH LISTS ───────────────────────────────────────────
# The mirror of §14b's STALE refusal: a name the COMMITTED spec REQUIRES that
# this run derives as EXCLUDED. The check list is a base-first union, so the
# committed row rode through while the derived exclusion was appended beside it,
# and the emit put ONE CONTEXT ON BOTH LISTS at exit 0 — reproduced by adding
# `continue-on-error: true` to an already-required job. Nothing downstream can
# notice — not because the verifier ignores the array (it reads it twice, in
# census_check, on the live path) but because every read is a UNION: census_check
# accounts `required ∪ exclusions`, so a name on both lists is accounted twice
# and passes, and no clause anywhere compares the two arrays for overlap. The
# sentence that stood here said "zero reads of `.exclusions`" and was false;
# required-checks-generate.sh carries the same correction beside --expect-demoted.
# The second job exists so selection is non-empty; without it the run refuses
# with "selection produced ZERO contexts" and the clause proves nothing.
RC27_BOTH="$RC27/both"; RC27_BOTHF="$RC27/both-fix"
mkdir -p "$RC27_BOTH" "$RC27_BOTHF"
cat > "$RC27_BOTH/b.yml" <<'YML'
name: Both
on: [pull_request]
jobs:
  g:
    name: Both gate
    continue-on-error: true
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
  k:
    name: Keeper gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
RC27_NAMES=("Both gate" "Keeper gate"); rc27_feed "$RC27_BOTHF" btA btB mainA
printf 'mainA\n' > "$RC27_BOTHF/main-shas.txt"
RC27_BASE="$TMP/rc27-base.json"
jq '.protection.required_status_checks.checks = [{"context":"Both gate","app_id":15368},
                                                 {"context":"Keeper gate","app_id":15368}]
    | .exclusions = []' "$SPEC" > "$RC27_BASE"
RC27_B_OUT="$(bash "$GEN" --workflows "$RC27_BOTH" --fixture-dir "$RC27_BOTHF" \
  --merge-base "$RC27_BASE" --sha btA --sha btB --out "$TMP/rc27-both.json" 2>&1)" \
  && RC27_B_RC=0 || RC27_B_RC=$?
if [ "$RC27_B_RC" -ne 0 ] && grep -q "REQUIRED × EXCLUDED" <<<"$RC27_B_OUT" \
   && grep -q "CONTRADICTION  Both gate" <<<"$RC27_B_OUT"; then
  ok "adding \`continue-on-error: true\` to an already-required job REFUSES by name (exit $RC27_B_RC, \`REQUIRED × EXCLUDED\`) instead of emitting one context on both lists"
else
  bad "the both-lists contradiction was not refused (exit $RC27_B_RC): $(head -2 <<<"$RC27_B_OUT" | tr '\n' '⏎')"
fi
emit_spec "$TMP/rc27-demoted.json" \
  bash "$GEN" --workflows "$RC27_BOTH" --fixture-dir "$RC27_BOTHF" \
  --merge-base "$RC27_BASE" --sha btA --sha btB --expect-demoted "Both gate" \
  --out "$TMP/rc27-demoted.json" || true
if jq -e '([.protection.required_status_checks.checks[].context] | index("Both gate") | not)
          and ([.exclusions[].context] | index("Both gate"))
          and ([.protection.required_status_checks.checks[].context] | index("Keeper gate"))' \
     "$TMP/rc27-demoted.json" >/dev/null 2>&1; then
  ok "…and --expect-demoted DROPS the REQUIRED row rather than carrying both — the operator is saying the derivation is right and the check must stop gating (a protection change, so it is typed, never computed)"
else
  fail_emit "$(why_emit "the demotion acknowledgement left the spec self-contradictory: $(jq -c '{req:[.protection.required_status_checks.checks[].context],exc:[.exclusions[].context]}' "$TMP/rc27-demoted.json" 2>&1)")"
fi
RC27_MUT_CON="$TMP/gen-nocontra.sh"
sed 's%^    if \[ -n "\$contra" \]; then$%    if false; then # DEMOTION REFUSAL REMOVED%' "$GEN" > "$RC27_MUT_CON"
RC27_N="$(grep -c 'DEMOTION REFUSAL REMOVED' "$RC27_MUT_CON" || true)"
if [ "$RC27_N" -ne 1 ]; then
  bad "the contradiction-refusal mutation applied $RC27_N times, not exactly 1 — its condition moved, so the proof below is vacuous"
else
  ok "the contradiction-refusal mutation applies exactly once: a copy of the generator no longer refuses"
  # EXIT-LAUNDERING (task-20fe68463c87e136). This site was the LAST survivor of
  # the #14371 shape in this file: `>/dev/null 2>&1 || true` on the generator,
  # then jq on the file it was supposed to write, three lines down. Section 25's
  # ratchet could not see it — that ratchet counts `bad "$(why_emit` sites, and
  # this one never went through why_emit at all, so it was invisible to the
  # guard written for exactly this defect. If the mutant copy refuses (a bad
  # `sed`, an unreadable fixture dir, a generator that will not start), the
  # headline is `jq: error: Could not open file …/rc27-nocontra.json` and the
  # verdict is "the refusal clause above is vacuous" — the wrong diagnosis, in
  # the file whose seven-day blackout named the class.
  emit_spec "$TMP/rc27-nocontra.json" \
    bash "$RC27_MUT_CON" --workflows "$RC27_BOTH" --fixture-dir "$RC27_BOTHF" \
    --merge-base "$RC27_BASE" --sha btA --sha btB --out "$TMP/rc27-nocontra.json" || true
  RC27_BOTHLIST="$(jq -c '[.protection.required_status_checks.checks[].context] as $r
                          | [.exclusions[].context] as $e
                          | { both: ($r - ($r - $e)) }' "$TMP/rc27-nocontra.json" 2>&1)"
  if [ "$RC27_BOTHLIST" = '{"both":["Both gate"]}' ]; then
    ok "…and WITHOUT it the IDENTICAL run writes $RC27_BOTHLIST at exit 0, silently — the shape cgsiw-s2 measured, reproduced on demand (mutation-proven able to fail)"
  else
    fail_emit "$(why_emit "the unguarded run did not emit one context on both lists (got $RC27_BOTHLIST) — the refusal clause above is vacuous")"
  fi
fi

section "29. S4's ABSOLUTE arm: a workflow with NO pull_request trigger is ABSENT on every PR, and the stage derives that from the \`on:\` block"

# The committed spec has carried five "S4 STRUCTURALLY ABSENT ON EVERY PR HEAD"
# rows with NO stage able to derive them, so each arrived by hand — and the
# sixth was missed: landed-mark.yml is `on: push: branches: [main]` only, its
# name `Mark the task rows this push landed` rendered on every main head, and
# the census clause called it unaccounted (task-2e28697e29983544). Both arms,
# because a stage that excludes on the wrong evidence is worse than the hole:
# the SAME job, the SAME name, differing only in the trigger block.
RC29="$TMP/rc29"; RC29_PUSH="$RC29/push"; RC29_PR="$RC29/pr"
RC29_PUSHF="$RC29/push-fix"; RC29_PRF="$RC29/pr-fix"
mkdir -p "$RC29_PUSH" "$RC29_PR" "$RC29_PUSHF" "$RC29_PRF"
cat > "$RC29_PUSH/w.yml" <<'YML'
name: Push only
on:
  push:
    branches: [main]
jobs:
  mark:
    name: Push-only gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
sed 's/^on:$/on:/; s/^  push:$/  pull_request:/; s/^    branches: \[main\]$//' "$RC29_PUSH/w.yml" > "$RC29_PR/w.yml"
# A SECOND, KEPT name in BOTH dirs. Without it the push-only arm leaves the
# selection EMPTY and the generator's older zero-context refusal ("selection
# produced ZERO contexts — refusing to emit a spec that protects nothing") exits
# 1 before any S4 verdict can be read — which is exactly how this section
# shipped red in #17111 (PR run 34392441135) and stayed red on main: 29a asked
# for exit 0 from a fixture that can only ever refuse. The kept name is also
# the control that makes 29a non-vacuous — S4 must exclude ONE name, not all.
cat > "$RC29_PUSH/kept.yml" <<'YML'
name: Kept
on:
  pull_request:
jobs:
  keep:
    name: Kept gate
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cp "$RC29_PUSH/kept.yml" "$RC29_PR/kept.yml"
RC29_NAMES_SAVE=("${RC27_NAMES[@]}")
RC27_NAMES=("Push-only gate" "Kept gate")
rc27_feed "$RC29_PUSHF" p1 p2 mainA; printf 'mainA\n' > "$RC29_PUSHF/main-shas.txt"
rc27_feed "$RC29_PRF"   r1 r2 mainA; printf 'mainA\n' > "$RC29_PRF/main-shas.txt"

rc27_gen "$GEN" "$RC29_PUSH" "$RC29_PUSHF" p1 p2
if [ "$RC27_RC" -eq 0 ] && excluded_by "$RC27_OUT" "Push-only gate" "S4 STRUCTURALLY ABSENT ON EVERY PR HEAD" && kept_in "$RC27_OUT" "Kept gate"; then
  ok "a name published by a workflow with no pull_request trigger is EXCLUDED as structurally absent — an absent required context reports 'expected' forever (D18), and it is derived from the workflow's own \`on:\` block, not from a list"
else
  bad "29a the push-only workflow's name was not excluded as structurally absent (exit $RC27_RC): $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
fi

# THE MIRROR — the identical job under `pull_request:` must be KEPT. Without
# this arm the stage above could be excluding on the job's name, on its file,
# or on nothing at all.
rc27_gen "$GEN" "$RC29_PR" "$RC29_PRF" r1 r2
if [ "$RC27_RC" -eq 0 ] && kept_in "$RC27_OUT" "Push-only gate"; then
  ok "…and the IDENTICAL job under \`pull_request:\` is KEPT — the stage keys on the trigger block, not on the job, the file or the name"
else
  bad "29b the same job under pull_request was not kept (exit $RC27_RC) — the stage above excludes on the wrong evidence: $(grep -E '^  (keep|exclude) ' <<<"$RC27_OUT" | head -2 | tr '\n' '⏎')"
fi

# THE MUTATION — disarm the stage in a COPY and watch the push-only name walk
# into the required set, which is the state this repo was in until today.
RC29_MUT="$TMP/gen-nopushonly.sh"
sed 's%^    if \[ -z "\$reason" \] && \[ -n "\$file" \] && ! workflow_has_pr_trigger "\$file"; then$%    if false; then # ABSOLUTE S4 ARM REMOVED%' "$GEN" > "$RC29_MUT"
RC29_N="$(grep -c 'ABSOLUTE S4 ARM REMOVED' "$RC29_MUT" || true)"
if [ "$RC29_N" -ne 1 ]; then
  bad "29c the absolute-S4 mutation applied $RC29_N times, not exactly 1 — its condition moved, so the arms above are vacuous"
else
  ok "the absolute-S4 mutation applies exactly once: a copy of the generator no longer asks the trigger question"
  rc27_gen "$RC29_MUT" "$RC29_PUSH" "$RC29_PUSHF" p1 p2
  if [ "$RC27_RC" -eq 0 ] && kept_in "$RC27_OUT" "Push-only gate"; then
    ok "…and WITHOUT it the SAME push-only name is emitted REQUIRED — a context that can never render on a PR, pinned to the merge button (mutation-proven able to fail)"
  else
    bad "29d the unguarded run did not keep the push-only name (exit $RC27_RC) — the arms above are vacuous"
  fi
fi
RC27_NAMES=("${RC29_NAMES_SAVE[@]}")

section "30. S8 PULL-REQUEST-ONLY: the census samples BRANCH HEADS, so a pull_request-only name never reached the selection at all"

# WHY THIS SECTION EXISTS (cgsi-bl-pr-task-gate-selftest-unclassified). Stage 2
# iterates the S1 intersection — names that RENDERED on the sampled shas — and
# every sha this generator samples is a branch head. A workflow triggered only
# by `pull_request` publishes against a PR's merge ref and NEVER against a
# commit on main, so no window, however wide, can put its names in front of the
# selection. The census was structurally blind to an entire class of check name,
# and the committed spec is the evidence: `PR task gate self-test` and both
# dependabot rows arrived BY HAND and had to be re-typed as `--expect-unrendered`
# on every regeneration. S8 derives those candidates from the workflow source.
#
# EVERY MECHANISM ARM BELOW IS SYNTHETIC, for the reason §27 states: a clause
# built on the real tree goes vacuous the day somebody edits the specimen's
# trigger block. The ONE real-tree arm is the positive control that the class
# actually sees pr-task-gate.yml, and it asserts about that workflow BY NAME so
# a trigger edit there reds it loudly instead of quietly.

RC30="$TMP/rc30"; RC30_PR="$RC30/pr"; RC30_PUSH="$RC30/push"; RC30_BARE="$RC30/bare"
RC30_REQ="$RC30/req"; RC30_FIX="$RC30/fix"
mkdir -p "$RC30_PR" "$RC30_PUSH" "$RC30_BARE" "$RC30_REQ" "$RC30_FIX"
RC30_NAME="Seeded PR-only advisory harness"
RC30_KEPT="Seeded rendering gate"

# The specimen: pull_request-only, NO paths filter, and a STATIC ground for
# holding it out (a job-level continue-on-error). Its sibling is an ordinary
# workflow whose name the fixture feed DOES render, so the selection is never
# empty — without it the generator's zero-context refusal exits before any S8
# verdict can be read (the trap §29 shipped red on).
cat > "$RC30_PR/pronly.yml" <<YML
name: PR only
on:
  pull_request:
jobs:
  harness:
    name: $RC30_NAME
    continue-on-error: true
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC30_PR/kept.yml" <<YML
name: Kept
on:
  pull_request:
  push:
    branches: [main]
jobs:
  keep:
    name: $RC30_KEPT
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
# THE NEGATIVE CONTROL — the IDENTICAL specimen with a push arm added, and
# nothing else changed. If S8 fires here it is keying on something other than
# the trigger block.
sed 's/^  pull_request:$/  pull_request:\
  push:\
    branches: [main]/' "$RC30_PR/pronly.yml" > "$RC30_PUSH/pronly.yml"
cp "$RC30_PR/kept.yml" "$RC30_PUSH/kept.yml"
# THE NEVER-PROMOTES CONTROL — the identical PR-only specimen with NO static
# ground (the continue-on-error line removed).
grep -v '^    continue-on-error: true$' "$RC30_PR/pronly.yml" > "$RC30_BARE/pronly.yml"
cp "$RC30_PR/kept.yml" "$RC30_BARE/kept.yml"
cp "$RC30_PR/pronly.yml" "$RC30_REQ/pronly.yml"
cp "$RC30_PR/kept.yml" "$RC30_REQ/kept.yml"

RC30_NAMES_SAVE=("${RC27_NAMES[@]}")
# THE NON-VACUITY PREMISE, and it is the whole point: the specimen's name is NOT
# in the feed. Every arm below is about a name no sha rendered.
RC27_NAMES=("$RC30_KEPT")
rc27_feed "$RC30_FIX" s30a s30b mainA; printf 'mainA\n' > "$RC30_FIX/main-shas.txt"
if ! grep -qF "$RC30_NAME" "$RC30_FIX/checkruns-s30a.json"; then
  ok "the fixture premise holds: '$RC30_NAME' appears in NO sampled feed — every clause below is about a name the census cannot see"
else
  bad "30-premise the specimen name IS in the fixture feed — S8 would be indistinguishable from stage 2 and every arm below is vacuous"
fi

rc27_gen "$GEN" "$RC30_PR" "$RC30_FIX" s30a s30b
if [ "$RC27_RC" -eq 0 ] && excluded_by "$RC27_OUT" "$RC30_NAME" "S8 PULL-REQUEST-ONLY" && kept_in "$RC27_OUT" "$RC30_KEPT"; then
  ok "a name published ONLY by a pull_request-only, unfiltered workflow is CLASSIFIED S8 without ever having rendered — derived from the workflow's own \`on:\` block, and the rendering sibling is still kept"
else
  bad "30a the pull_request-only name was not classified S8 (exit $RC27_RC): $(grep -E '^  (keep|exclude|s8) ' <<<"$RC27_OUT" | head -3 | tr '\n' '⏎')"
fi

rc27_gen "$GEN" "$RC30_PUSH" "$RC30_FIX" s30a s30b
if [ "$RC27_RC" -eq 0 ] && ! grep -qF "  exclude  $RC30_NAME  " <<<"$RC27_OUT"; then
  ok "…and the IDENTICAL job under a workflow that ALSO carries \`push:\` is NOT claimed by S8 — the stage keys on the trigger block, not on the job, the file or the name"
else
  bad "30b S8 claimed a name whose workflow has a branch-head trigger (exit $RC27_RC) — it is excluding on the wrong evidence: $(grep -E '^  (keep|exclude|s8) ' <<<"$RC27_OUT" | head -3 | tr '\n' '⏎')"
fi

# NEVER PROMOTES. A required context must be a byte-for-byte copy of a name
# GitHub was OBSERVED to publish (D21); an S8 candidate's string came out of a
# `name:` TEMPLATE and was observed by nobody. So a candidate with no static
# ground is left UNACCOUNTED — never written into the required set.
rc27_gen "$GEN" "$RC30_BARE" "$RC30_FIX" s30a s30b
if [ "$RC27_RC" -eq 0 ] && ! kept_in "$RC27_OUT" "$RC30_NAME" \
   && ! grep -qF "  exclude  $RC30_NAME  " <<<"$RC27_OUT" \
   && grep -qF "s8 unaccounted  $RC30_NAME" <<<"$RC27_OUT"; then
  ok "…and a PR-only candidate with NO static ground is left UNACCOUNTED rather than promoted — a template-derived string never becomes branch protection"
else
  bad "30c the groundless PR-only candidate was not left unaccounted (exit $RC27_RC): $(grep -E '^  (keep|exclude|s8) ' <<<"$RC27_OUT" | head -3 | tr '\n' '⏎')"
fi

# …AND IT NEVER CONTRADICTS LIVE PROTECTION. A base that REQUIRES the specimen's
# name must come back with no S8 exclusion row at all: emitting one would put a
# single context on both lists, off a string this run never observed.
RC30_BASE="$TMP/rc30-base.json"
jq -n --arg c "$RC30_NAME" \
  '{protection:{required_status_checks:{checks:[{context:$c, app_id:15368}]}}, exclusions:[]}' \
  > "$RC30_BASE"
RC30_OUT="$(bash "$GEN" --workflows "$RC30_REQ" --fixture-dir "$RC30_FIX" \
             --merge-base "$RC30_BASE" --sha s30a --sha s30b --explain \
             --expect-unrendered "$RC30_NAME" 2>&1)" && RC30_RC=0 || RC30_RC=$?
if [ "$RC30_RC" -eq 0 ] && grep -qF "s8 skip  $RC30_NAME" <<<"$RC30_OUT" \
   && ! grep -qF "  exclude  $RC30_NAME  " <<<"$RC30_OUT"; then
  ok "…and a candidate the COMMITTED spec REQUIRES is SKIPPED outright — a static derivation never demotes an observed, live required context into a self-contradicting spec"
else
  bad "30d S8 did not skip the committed-required candidate (exit $RC30_RC): $(grep -E '^  (keep|exclude|s8) ' <<<"$RC30_OUT" | head -3 | tr '\n' '⏎')"
fi

# THE MERGE PRECEDENCE. Every other stage's reason overwrites a stale committed
# one; an S8 reason must NOT, because a hand row for the same context carries a
# dated ground and a retirement trigger the derivation cannot restate.
RC30_HAND="HAND ROW SEEDED BY THE TEST SUITE: the ground and the retirement trigger no derivation can restate"
RC30_BASE2="$TMP/rc30-base2.json"
jq -n --arg c "$RC30_NAME" --arg r "$RC30_HAND" \
  '{protection:{required_status_checks:{checks:[]}}, exclusions:[{context:$c, reason:$r}]}' \
  > "$RC30_BASE2"
emit_spec "$TMP/rc30-spec.json" \
  bash "$GEN" --workflows "$RC30_REQ" --fixture-dir "$RC30_FIX" \
    --merge-base "$RC30_BASE2" --sha s30a --sha s30b --out "$TMP/rc30-spec.json" || true
if jq -e --arg c "$RC30_NAME" --arg r "$RC30_HAND" \
     '[.exclusions[] | select(.context == $c) | .reason] == [$r]' "$TMP/rc30-spec.json" >/dev/null 2>&1; then
  ok "…and where a committed HAND row already covers an S8 name the base reason survives BYTE-STABLE — S8 states the census gap, it does not overwrite a decision ledger"
else
  fail_emit "$(why_emit "the S8 row overwrote the committed hand reason: $(jq -c --arg c "$RC30_NAME" '[.exclusions[] | select(.context == $c) | .reason[0:60]]' "$TMP/rc30-spec.json" 2>&1)")"
fi
if jq -e 'any(.exclusions[]; has("derived_class"))' "$TMP/rc30-spec.json" >/dev/null 2>&1; then
  bad "30e-marker the \`derived_class\` marker LEAKED into the emitted spec — it is internal bookkeeping and must never reach the file"
else
  ok "…and the S8 marker never reaches the emitted file (no \`derived_class\` key anywhere in .exclusions)"
fi

# THE MUTATION — take the head-trigger question out of a COPY of the generator
# and watch the S8 row vanish, which is the state this repo was in until today:
# the name unclassified, and answerable only by a human re-typing
# --expect-unrendered on every regeneration.
RC30_MUT="$TMP/gen-nos8.sh"
sed 's%^    workflow_has_head_trigger "\$WORKFLOW_DIR/\$s8f" && continue$%    true \&\& continue # S8 CANDIDATE SET EMPTIED%' "$GEN" > "$RC30_MUT"
RC30_N="$(grep -c 'S8 CANDIDATE SET EMPTIED' "$RC30_MUT" || true)"
if [ "$RC30_N" -ne 1 ]; then
  bad "30f the S8 mutation applied $RC30_N times, not exactly 1 — its condition moved, so the arms above are vacuous"
elif diff -q "$GEN" "$RC30_MUT" >/dev/null 2>&1; then
  bad "30f the S8 mutant is byte-identical to the generator — nothing was reverted"
else
  ok "the S8 mutation applies exactly once, with a non-empty diff: a copy of the generator no longer builds a pull_request-only candidate set"
  rc27_gen "$RC30_MUT" "$RC30_PR" "$RC30_FIX" s30a s30b
  if [ "$RC27_RC" -eq 0 ] && ! grep -qF "  exclude  $RC30_NAME  " <<<"$RC27_OUT"; then
    ok "…and WITHOUT it the SAME name is classified by NOTHING — unaccounted, invisible to the census, and carried only by a human retyping --expect-unrendered (mutation-proven able to fail)"
  else
    bad "30g the unguarded copy still classified the PR-only name (exit $RC27_RC) — the arms above are vacuous: $(grep -E '^  (keep|exclude|s8) ' <<<"$RC27_OUT" | head -3 | tr '\n' '⏎')"
  fi
fi
RC27_NAMES=("${RC30_NAMES_SAVE[@]}")

# THE REAL-TREE POSITIVE CONTROL. The synthetic arms prove the mechanism; this
# one proves it is pointed at the workflow the task names. pr-task-gate.yml
# publishes TWO names and they must land on OPPOSITE sides: the harness is
# classified (it is advisory by intent, and the generator has said so in a
# constant since long before this stage existed), while the required gate itself
# is SKIPPED because the committed spec requires it.
RC30_REAL="$(bash "$GEN" "${FIXARGS[@]}" "${ACK[@]}" --explain 2>&1)" && RC30_RRC=0 || RC30_RRC=$?
# 2026-12-06 (task-71872f03e2739f61): the self-test job left pr-task-gate.yml
# for a step of pr-meta.yml's `PR meta gates` job, so pr-task-gate.yml now
# publishes exactly ONE name — the required one — and S8 must not invent the
# other. Its committed row is carried by an ACK_EX line instead (§14 above).
if grep -qF "exclude  PR task gate self-test  — S8 PULL-REQUEST-ONLY" <<<"$RC30_REAL"; then
  bad "30h 'PR task gate self-test' is still classified S8 off the real tree (exit $RC30_RRC) — S8 is claiming a name no pull_request-only workflow publishes: $(grep -E 's8 |exclude  PR task gate' <<<"$RC30_REAL" | head -3 | tr '\n' '⏎')"
else
  ok "the self-test name is no longer S8-classified: pr-task-gate.yml publishes only its required context, and the moved step's old name is carried by ACK_EX"
fi
if grep -qF "s8 skip  PR references an active task" <<<"$RC30_REAL"; then
  ok "…and its SIBLING, the required context 'PR references an active task', is skipped by the same stage — the two names of one pull_request-only workflow land on opposite sides, so S8 is not a blanket verdict on a file"
else
  bad "30i the required sibling was not skipped by S8 (exit $RC30_RRC): $(grep -E 's8 ' <<<"$RC30_REAL" | head -3 | tr '\n' '⏎')"
fi
if grep -qF "LOST  PR task gate self-test" <<<"$RC30_REAL"; then
  bad "30j 'PR task gate self-test' is STILL reported as an unreproduced exclusion — S8 classified it but the loss check did not see the row"
else
  ok "…and the row is no longer an EXCLUSION LOSS: the name that had to be re-acknowledged on every regeneration is now derived, which is the gap this section closes"
fi

section "28. the spec gate's DISPATCHER lists the workflow tree — the input the census clause actually reads"

# WHY THIS CLAUSE EXISTS (task-2e28697e29983544). The required `Required-check
# spec gate` sits behind `Dispatch (required-checks inputs)` in
# .github/workflows/required-checks-drift.yml, and that dispatcher's path
# predicate used to name exactly three things: the spec file, scripts/
# required-checks[.-]*, and the drift workflow ITSELF. But the census clause in
# required-checks-verify.sh reads .github/workflows/ ENTIRE — a rendered
# check-run name is a job's `name:`, wherever that job lives. So a PR adding a
# job to any OTHER workflow never fired the gate, and the name landed on main
# unaccounted: #17079 and #17081 put three in on 2026-09-09 (`Filebase
# aesthetics critic (advisory, main + nightly)`, `pipefail scan — did the
# scanner's inputs move?`, `pipefail SIGPIPE scan`) and neither PR was ever
# asked the question. A gate whose dispatcher omits one of its own inputs
# cannot see that input change, and nothing in this suite said so.
#
# The predicate is LIFTED from the YAML here, never restated: a clause that
# carries its own copy of the regex passes forever after the workflow's copy
# moves.
# MOVED 2026-12-06 (task-71872f03e2739f61): the dispatcher is now the
# `Dispatch (required-checks inputs):` step pair of pr-meta.yml's `PR meta
# gates` job; required-checks-drift.yml has no pull_request arm any more.
RC28_WF="$REPO_ROOT/.github/workflows/pr-meta.yml"
RC28_LINE="$(grep -nE "grep -qE '\^\(.*\)\\\$' <<<\"\\\$files\"" "$RC28_WF" | head -1 || true)"
if [ -z "$RC28_LINE" ]; then
  bad "28a no dispatcher predicate of the form \`grep -qE '^(…)$' <<<\"\$files\"\` in $RC28_WF — it moved, was renamed, or went back to a pipeline; every clause below would be vacuous"
else
  ok "28a the dispatcher predicate is a HERE-STRING (line ${RC28_LINE%%:*}), not \`printf … | grep -q\`: under set -o pipefail that pipeline returns 141 when grep -q closes the pipe on a match, and a TRUE match reported false here means touched=false — the gate skips and publishes a quiet green"
  RC28_PRED="$(sed "s/^[^:]*://" <<<"$RC28_LINE" | grep -oE "'\^\([^']*\)\\\$'" | sed "s/^'//; s/'\$//")"

  # ARM ONE — a job added to ANY workflow, in either spelling GitHub reads.
  RC28_HITS=0
  for probe in ".github/workflows/zz-new-gate.yml" ".github/workflows/zz-new-gate.yaml" ".github/required-checks.json" "scripts/required-checks-verify.sh"; do
    grep -qE "$RC28_PRED" <<<"$probe" && RC28_HITS=$((RC28_HITS + 1))
  done
  if [ "$RC28_HITS" -eq 4 ]; then
    ok "28b all four inputs dispatch TRUE — a new job in a .yml OR a .yaml workflow, the spec file, and the verifier (both workflow spellings: GitHub reads either out of that directory, and §3c indexes both)"
  else
    bad "28b only $RC28_HITS of 4 inputs match the dispatcher predicate — an input of this gate cannot fire it"
  fi

  # ARM TWO — and it still DISCRIMINATES. A predicate that matched everything
  # would pass arm one and be worthless: the dispatcher exists to skip.
  RC28_MISS=0
  for probe in "docs/ops/merge-gates.md" "api/lib/barkpark/plugin.ex" "web/app/page.tsx"; do
    grep -qE "$RC28_PRED" <<<"$probe" || RC28_MISS=$((RC28_MISS + 1))
  done
  if [ "$RC28_MISS" -eq 3 ]; then
    ok "…and a docs-only, an Elixir-only and a web-only path all dispatch FALSE — the widening did not turn the dispatcher into a match-everything"
  else
    bad "28c $((3 - RC28_MISS)) of 3 unrelated paths dispatch TRUE — this predicate no longer skips anything, which costs a job on every PR"
  fi

  # THE MUTATION — narrow the alternation back to the drift workflow alone and
  # watch the same new-gate path go FALSE. This is the hole as it stood on
  # 2026-09-09, reproduced on demand rather than described.
  RC28_OLD='^(\.github/required-checks\.json|scripts/required-checks[.-].*|\.github/workflows/required-checks-drift\.yml)$'
  if grep -qE "$RC28_OLD" <<<".github/workflows/zz-new-gate.yml"; then
    bad "28d the pre-widening predicate ALSO matches a new workflow — the mutation control is vacuous, so arm one proves nothing"
  else
    ok "…and WITHOUT the widening the IDENTICAL path dispatches FALSE — the gate never runs, the name lands on main unaccounted, and main's advisory job reds after the fact (mutation-proven able to fail)"
  fi
fi
