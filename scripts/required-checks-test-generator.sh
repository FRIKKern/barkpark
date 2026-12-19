# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-generator.sh — §1–§4 of scripts/required-checks.test.sh:
# the generator: poison filter, selection, the real workflow tree, fail-closed feeds.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-generator.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-generator.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-generator.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 1. the poison filter: five rejections, each fired ALONE ═════════════════

section "1. the poison filter — five rejections, each disarmed and watched failing to fire"

LEDGER="$(gen --sha shaA --allow-single-sha)"

expect_verdict() { # label name want
  local got; got="$(verdict_for x "$LEDGER" "$2")"
  if [ "$got" = "$3" ]; then ok "$1 ($2 -> $3)"; else bad "$1: $2 got '$got', want '$3'"; fi
}

expect_verdict "R1 rejects the uninterpolated template a never-started job publishes" \
  'Prod compile gate (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})' R1
expect_verdict "R2 rejects a skipped sample" "Skipped specimen" R2
expect_verdict "R3 rejects the legacy commit-status namespace by normalized bytes" "Vercel – barkpark" R3
expect_verdict "R4 rejects a foreign app (Vercel 8329 publishes into the same feed)" "Vercel Preview Comments" R4
expect_verdict "a clean name is ACCEPTed (the filter is not a blanket deny)" "Good gate" ACCEPT

# R0: a LEGITIMATE name arriving from /status.
LEDGER_R0="$(gen --sha shaA --allow-single-sha --status-source)"
if [ "$(verdict_for x "$LEDGER_R0" "Good gate")" = "R0" ]; then
  ok "R0 rejects a legitimate name arriving from the /status feed"
else
  bad "R0 did not reject 'Good gate' from /status"
fi

section "1b. isolation — disarm the rule, watch the specimen become ACCEPTED"

isolate() { # label rule name co_disarm
  local only_disarmed all_disarmed
  # (i) everything EXCEPT this rule disabled: the specimen must STILL be rejected
  #     by this rule, so the rule is not decorative.
  local others; others="$(printf 'R0,R1,R2,R3,R4' | tr ',' '\n' | grep -vx "$2" | paste -sd, -)"
  only_disarmed="$(RC_DISABLE_RULES="$others" gen --sha shaA --allow-single-sha ${5:-})"
  if [ "$(verdict_for x "$only_disarmed" "$3")" = "$2" ]; then
    ok "$1: fires with every OTHER rule disarmed"
  else
    bad "$1: with only $2 armed the specimen was not rejected by $2 (got '$(verdict_for x "$only_disarmed" "$3")')"
  fi
  # (ii) this rule disabled too: the specimen must become ACCEPTED.
  all_disarmed="$(RC_DISABLE_RULES="R0,R1,R2,R3,R4" gen --sha shaA --allow-single-sha ${5:-})"
  if [ "$(verdict_for x "$all_disarmed" "$3")" = "ACCEPT" ]; then
    ok "$1: disarming it lets the specimen through — the rule is load-bearing"
  else
    bad "$1: with all rules disarmed the specimen was still '$(verdict_for x "$all_disarmed" "$3")'"
  fi
}

isolate "R0 SOURCE"   R0 "Good gate" "" --status-source
isolate "R1 TEMPLATE" R1 'Prod compile gate (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})' ""
isolate "R2 SAMPLE"   R2 "Skipped specimen" ""
isolate "R3 LEGACY"   R3 "Vercel – barkpark" ""
isolate "R4 APP"      R4 "Vercel Preview Comments" ""

# The `${{` specimen is ALSO skipped, exactly as it is in production. Prove R1
# and R2 each carry it on their own rather than leaning on the other.
L_NO_R2="$(RC_DISABLE_RULES=R2 gen --sha shaA --allow-single-sha)"
if [ "$(verdict_for x "$L_NO_R2" 'Prod compile gate (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})')" = "R1" ]; then
  ok "the double-caught specimen is isolated: with R2 off, R1 still rejects it"
else
  bad "with R2 disarmed the template specimen escaped R1"
fi
L_NO_R1="$(RC_DISABLE_RULES=R1 gen --sha shaA --allow-single-sha)"
if [ "$(verdict_for x "$L_NO_R1" 'Prod compile gate (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})')" = "R2" ]; then
  ok "…and with R1 off, R2 still rejects it (neither rule is decorative)"
else
  bad "with R1 disarmed the template specimen escaped R2"
fi

section "2. D20c — the denylist is ASCII, the real name is EN DASH, normalization is what closes the gap"

L_NONORM="$(RC_NORMALIZE=0 gen --sha shaA --allow-single-sha)"
if [ "$(verdict_for x "$L_NONORM" "Vercel – barkpark")" = "ACCEPT" ]; then
  ok "with normalization disarmed the EN DASH name is silently ACCEPTED (the transcription bug, live)"
else
  bad "disarming normalization did not change the R3 verdict — normalization is not what catches it"
fi
if grep -q "U+2013 EN DASH" <<<"$LEDGER"; then
  ok "the R3 hit prints the offending codepoint (U+2013), so a hyphen/en-dash mis-key is visible"
else
  bad "the R3 ledger row did not print the codepoint"
fi

# ═══ 3. the selection stage ══════════════════════════════════════════════════

section "3. selection — the filter accepts 6 names; selection keeps ONE"

SEL="$(gen --sha shaA --sha shaB)"
[ -n "${RC_TEST_DEBUG:-}" ] && printf '%s\n' "$SEL" | sed 's/^/    debug| /'
# excluded_by / kept_in live in scripts/required-checks-test-lib.sh: §3e, §27,
# §29 and §30 read them too, from other lanes.

if excluded_by "$SEL" "Advisory gate" "S2 ADVISORY"; then ok "S2 drops a continue-on-error job (its needs.result reads success even when it failed)"; else bad "S2 did not drop Advisory gate"; fi
if excluded_by "$SEL" "Filtered gate" "S4 PATHS-FILTERED"; then ok "S4 drops a paths-filtered job (ABSENT on other PRs = permanent 'expected')"; else bad "S4 did not drop Filtered gate"; fi
if excluded_by "$SEL" "Red on main gate" "S5 RED ON MAIN"; then ok "S5 drops a job whose latest completed conclusion on main is a failure"; else bad "S5 did not drop Red on main gate"; fi
if excluded_by "$SEL" "Good gate" "S3 SUBSUMED"; then ok "S3 drops an upstream \`needs\` of the kept aggregator"; else bad "S3 did not drop Good gate"; fi
if excluded_by "$SEL" "Matrixed gate (27.0, 1.18.1)" "S3 SUBSUMED"; then ok "S3 resolves a MATRIX-SUFFIXED rendered name back to its source job"; else bad "S3 did not map the matrix-suffixed name to its job"; fi
if kept_in "$SEL" "Aggregate gate"; then ok "the aggregator survives — selection keeps exactly one context"; else bad "the aggregator was not kept"; fi
# Asserted against the EMITTED SPEC, not the ledger: the ledger legitimately
# records "Only on B" as ACCEPTed on shaB — the intersection is what drops it.
emit_spec "$TMP/sel-spec.json" bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --sha shaA --sha shaB --out "$TMP/sel-spec.json" || true
if jq -e '[.protection.required_status_checks.checks[].context] == ["Aggregate gate"]' "$TMP/sel-spec.json" >/dev/null 2>&1; then
  ok "the emitted spec is EXACTLY the aggregator — 'Only on B' (present on one sha only) and every stage's specimen are gone"
else
  fail_emit "$(why_emit "the emitted spec is $(jq -c '[.protection.required_status_checks.checks[].context]' "$TMP/sel-spec.json" 2>&1), not [Aggregate gate]")"
fi

section "3b. the matrix suffix is read from the SOURCE, never by stripping a parenthetical"

# `Good gate` is NOT matrixed, so a trailing parenthetical on it maps to no job
# at all. If the code stripped trailing parens instead of reading the workflow,
# this would resolve to `good` and sail through.
cat > "$FIX/checkruns-shaP.json" <<'JSON'
{ "check_runs": [
  { "name": "Good gate (27.0, 1.18.1)", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Advisory gate",  "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Aggregate gate", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } }
] }
JSON
P="$(gen --sha shaP --sha shaP)"
if excluded_by "$P" "Good gate (27.0, 1.18.1)" "S0 UNMAPPED"; then
  ok "a suffix on a NON-matrixed job is UNMAPPED — a paren-stripping implementation would have accepted it"
else
  bad "the paren trap: 'Good gate (27.0, 1.18.1)' was not reported as unmapped"
fi
# and a literal-paren name is never mangled: `Advisory gate` has none, but the
# real repo's `Boundary gate (advisory)` maps exactly — asserted on the real
# workflow tree below.

section "3c. against the REAL workflow tree — every required context still resolves to a job that publishes it"

# WHAT THIS SECTION USED TO BE, AND WHY IT COULD NOT LOSE (wave 29).
#
# The real-tree read below was already here. Its answer went into `REAL_UNMAPPED`
# — a variable that occurred EXACTLY ONCE in this file, as an assignment. The
# only assertion in the section jq'd `$SPEC`, i.e. the committed, static
# `.github/required-checks.json`: a file that no edit to `.github/workflows/`
# can move. So the one signal in the section that responds to the real tree was
# computed and dropped, and the assertion that ran was green by construction.
# Measured on origin/main, by isolated reproduction:
#
#   tree given to the generator            REAL_UNMAPPED   generator rc   3c said
#   clean                                  0               0              ok
#   `Console gate`'s job `name:` renamed   2               0              ok
#   a catch-all planted in the real tree   0               1              ok
#
# READING THE OLD VARIABLE WOULD NOT HAVE BEEN ENOUGH EITHER, which is why this
# is a rebuild and not a one-line fix. The old read fed the generator the
# HERMETIC fixture feed, whose names are all synthetic, so EVERY name in the
# intersection is unmapped against the real tree and the count is noise that
# happens to be 0 only because the intersection is small. A real-tree read needs
# a feed carrying the names the real tree is supposed to publish — and those are
# DERIVED from the committed spec's required contexts rather than typed here,
# because a hand-written probe can always be written so as not to contain the
# defect it is supposed to find.
#
# TWO ARMS, BECAUSE ONE OF THEM CANNOT SEE HALF THE FAILURES. `REAL_UNMAPPED`
# alone is blind to a generator that DIES before it ever classifies a name: a
# real-tree catch-all exits 1 with the count still at 0 (row three above), and
# an `|| true` would swallow it exactly the way the emit sites did before
# `emit_spec` existed. So the exit status is CAPTURED and asserted on its own,
# and both arms get their own mutation twin below.
#
# THE VERDICT COMES FROM THE GENERATOR; THE DIAGNOSIS COMES FROM A LOCAL READ.
# `rc3c_inventory` is a small awk pass over `jobs:` → `name:` used ONLY to say
# which job most likely used to publish a name that no longer maps. It never
# decides anything: if it ever drifts from the generator's own parser the
# failure text gets vaguer and no verdict moves. A rename that keeps the old
# name as a substring (a suffix, a qualifier — the common shape) is named
# exactly; a rename beyond recognition degrades to "the string still appears
# in <file>".
#
# WHERE THIS RUNS AND WHAT ITS RED DOES: `.github/workflows/required-checks-drift.yml`
# job `spec-gate`, rendered as `Required-check spec gate`. That name is held out
# of the required set under S7 and the job is in no required aggregator's
# `needs:`, so it cannot stop a merge — its red is a signal a human must read.
# Registering it is a branch-protection change and a lead call; see that
# workflow's own header, which states the same thing.

RC3C_FIX="$TMP/rc3c-fixtures"
mkdir -p "$RC3C_FIX"

# The probe feed: one green Actions check run per COMMITTED REQUIRED CONTEXT,
# read out of $SPEC. Nothing here is typed.
rc3c_feed() {
  jq -r '.protection.required_status_checks.checks[].context' "$SPEC" \
    | jq -R . \
    | jq -s '{check_runs: map({name: ., conclusion: "success", started_at: "2026-07-28T01:00:00Z", app: {id: 15368}})}'
}
rc3c_feed > "$RC3C_FIX/checkruns-rc3cA.json"
cp "$RC3C_FIX/checkruns-rc3cA.json" "$RC3C_FIX/checkruns-rc3cB.json"
# main is all-green so S5 can never fire on a probe name: this section's subject
# is S0 and the exit code, and nothing else may decide its verdict.
cp "$RC3C_FIX/checkruns-rc3cA.json" "$RC3C_FIX/checkruns-rc3cMAIN.json"
echo "rc3cMAIN" > "$RC3C_FIX/main-shas.txt"

RC3C_REQUIRED_N="$(jq -r '.protection.required_status_checks.checks[].context' "$SPEC" | awk 'NF {n++} END {print n+0}')"
RC3C_SPEC_SORTED="$(jq -c '[.protection.required_status_checks.checks[].context] | sort' "$SPEC")"
RC3C_FEED_SORTED="$(jq -c '[.check_runs[].name] | sort' "$RC3C_FIX/checkruns-rc3cA.json")"
if [ "$RC3C_REQUIRED_N" -ge 1 ] && [ "$RC3C_FEED_SORTED" = "$RC3C_SPEC_SORTED" ]; then
  ok "the probe feed IS the committed required set — $RC3C_REQUIRED_N name(s) read out of .github/required-checks.json, never typed here, so the fixture cannot be written so as to miss the defect"
else
  bad "the probe feed is not derived from the spec: feed $RC3C_FEED_SORTED vs spec $RC3C_SPEC_SORTED ($RC3C_REQUIRED_N required)"
fi

# ONE invocation, driven three times (the real tree, a COPY with a required
# aggregator's job renamed, a COPY with a catch-all planted). The exit status is
# captured into RC3C_RC — never `|| true`d, never piped into anything whose own
# status would replace it.
RC3C_OUT=""
RC3C_RC=0
rc3c_run() { # <workflows dir>
  RC3C_RC=0
  RC3C_OUT="$(bash "$GEN" --workflows "$1" --fixture-dir "$RC3C_FIX" --no-merge \
    --sha rc3cA --sha rc3cB --explain 2>&1)" || RC3C_RC=$?
}
# The ledger lines are `  exclude  <name>  — <reason>` and
# `  keep     <name>  (<file> job '<job>')`; both prefixes are 11 characters and
# the name is terminated by the next DOUBLE space. awk rather than
# `grep | sed`, because `grep -c` prints a count AND exits non-zero on zero
# matches, and a `grep -q` that closes the pipe early takes its upstream out
# with SIGPIPE under `set -o pipefail` — either one turns "clean" into a suite
# abort or a false number.
rc3c_unmapped() { # <ledger text> -> one required context per line that NO job publishes
  printf '%s\n' "$1" | awk '
    /^  exclude  / && index($0, "S0 UNMAPPED") {
      s = substr($0, 12); i = index(s, "  "); if (i) s = substr(s, 1, i - 1)
      print s
    }'
}
rc3c_count() { # <ledger text> -> the integer REAL_UNMAPPED
  rc3c_unmapped "$1" | awk 'NF {n++} END {print n+0}'
}
rc3c_mapped() { # <ledger text> -> "<context> <- <file> job '<job>'; …"
  printf '%s\n' "$1" | awk '
    /^  keep     / {
      s = substr($0, 12); i = index(s, "  ("); if (!i) next
      ctx = substr(s, 1, i - 1); prov = substr(s, i + 3); sub(/\)$/, "", prov)
      printf "%s <- %s; ", ctx, prov
    }'
}
rc3c_inventory() { # <workflows dir> -> file<TAB>job key<TAB>job name template
  local f
  for f in "$1"/*.yml; do
    [ -f "$f" ] || continue
    awk -v file="$(basename "$f")" '
      /^jobs:[[:space:]]*$/                 { injobs = 1; next }
      injobs && /^[^[:space:]#]/            { injobs = 0 }
      injobs && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { job = $1; sub(/:$/, "", job); next }
      injobs && job != "" && /^    name:[[:space:]]/ {
        nm = $0; sub(/^    name:[[:space:]]*/, "", nm)
        gsub(/^["\047]|["\047]$/, "", nm)
        printf "%s\t%s\t%s\n", file, job, nm
      }
    ' "$f"
  done
}
rc3c_diagnose() { # <workflows dir> <context>
  local near files
  near="$(rc3c_inventory "$1" | awk -F'\t' -v c="$2" '
    $3 != "" && (index($3, c) || index(c, $3)) { printf "%s job \047%s\047 now publishes \047%s\047; ", $1, $2, $3 }')"
  if [ -n "$near" ]; then
    printf 'the job that used to feed it is %s' "$near"
    return 0
  fi
  files="$( { ( cd "$1" && grep -lF -- "$2" ./*.yml 2>/dev/null ) || true; } | sed 's|^\./||' | tr '\n' ' ' )"
  if [ -n "$files" ]; then
    printf 'no job publishes it and no job name resembles it; the string still appears in: %s(renamed beyond recognition, or deleted?)' "$files"
  else
    printf 'no job publishes it and no workflow file mentions it at all (deleted?)'
  fi
}
rc3c_report() { # <workflows dir> <ledger text> <generator rc>
  local ctx
  printf 'the REAL workflow tree does not publish every required context (generator exit %s). ' "$3"
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    printf 'UNMAPPED required context "%s" — %s. ' "$ctx" "$(rc3c_diagnose "$1" "$ctx")"
  done <<EOF
$(rc3c_unmapped "$2")
EOF
  printf 'still resolving: %s' "$(rc3c_mapped "$2")"
}

# ── the clean read, on the tree this repo actually ships ─────────────────────
rc3c_run "$REPO_ROOT/.github/workflows"
RC3C_CLEAN_OUT="$RC3C_OUT"
RC3C_CLEAN_RC="$RC3C_RC"
REAL_UNMAPPED="$(rc3c_count "$RC3C_CLEAN_OUT")"
RC3C_MAPPED_N="$(rc3c_mapped "$RC3C_CLEAN_OUT" | tr ';' '\n' | awk 'NF {n++} END {print n+0}')"

if [ "$RC3C_CLEAN_RC" -eq 0 ]; then
  ok "the real-tree run EXITS 0, and that status is asserted separately from the count — a refusal leaves REAL_UNMAPPED at 0, so a count-only clause reads clean on a generator that died"
else
  bad "the generator REFUSED over .github/workflows/ (exit $RC3C_CLEAN_RC): $(printf '%s\n' "$RC3C_CLEAN_OUT" | grep -v '^[[:space:]]*$' | head -2 | tr '\n' '⏎')"
fi

# ZERO UNMAPPED IS NOT THE CLAIM — "$RC3C_REQUIRED_N of $RC3C_REQUIRED_N RESOLVED" is.
# A generator that refuses at index-build time classifies NOTHING, so it returns
# zero unmapped names as well: measured with a catch-all planted in the real
# tree, a bare `REAL_UNMAPPED -eq 0` printed "all 4 resolve" over an empty
# ledger. The mapped side is counted too, and both must agree with the spec.
if [ "$RC3C_CLEAN_RC" -eq 0 ] && [ "$REAL_UNMAPPED" -eq 0 ] && [ "$RC3C_MAPPED_N" -eq "$RC3C_REQUIRED_N" ]; then
  ok "REAL_UNMAPPED is 0 and it is READ: all $RC3C_REQUIRED_N committed required context(s) resolve to a NAMED job in .github/workflows/ — $(rc3c_mapped "$RC3C_CLEAN_OUT")"
else
  bad "$(rc3c_report "$REPO_ROOT/.github/workflows" "$RC3C_CLEAN_OUT" "$RC3C_CLEAN_RC") [$RC3C_MAPPED_N of $RC3C_REQUIRED_N required context(s) resolved to a job]"
fi

# ── MUTATION TWIN 1: the count arm. Rename a required aggregator's job. ──────
#
# Both assertions above pass on a NUMBER BEING ZERO and a STATUS BEING ZERO, so
# both also pass when the read never happened. The victim is DERIVED from the
# clean run's own keep ledger — the first required context the real tree
# resolves — so this twin cannot be aimed at a name chosen to make it work.
RC3C_COPY="$TMP/rc3c-renamed"
mkdir -p "$RC3C_COPY"
cp "$REPO_ROOT"/.github/workflows/*.yml "$RC3C_COPY/"
# FIRST MATCH WINS WITHOUT `exit`, AND THAT IS NOT A STYLE CHOICE. This line
# used to end `{ print substr($0, 12); exit }`. Under `set -o pipefail` an awk
# that exits early closes the pipe while `printf` is still writing the
# generator's multi-kilobyte log, printf takes SIGPIPE and returns 141, pipefail
# hands 141 to the command substitution and `set -e` kills the whole suite —
# MEASURED here twice in a row on this file's own §3c, `line 746: printf: write
# error: Broken pipe`, with the run dying mid-section and no tally line. It is
# payload-size- and load-dependent, which is why CI has not shown it. Draining
# the input costs nothing and the flag preserves first-match-wins exactly.
RC3C_KEEP1="$(printf '%s\n' "$RC3C_CLEAN_OUT" | awk '/^  keep     / && !seen { print substr($0, 12); seen = 1 }')"
RC3C_CTX="${RC3C_KEEP1%%  (*}"
RC3C_PROV="${RC3C_KEEP1#*  (}"; RC3C_PROV="${RC3C_PROV%)}"
RC3C_FILE="${RC3C_PROV%% job *}"
RC3C_JOB="${RC3C_PROV#* job }"; RC3C_JOB="${RC3C_JOB//\'/}"

RC3C_RENAME_RC=0
awk -v ctx="$RC3C_CTX" '
  {
    line = $0; t = line; ind = ""
    if (match(line, /^[[:space:]]+/)) ind = substr(line, 1, RLENGTH)
    sub(/^[[:space:]]+/, "", t)
    if (t == "name: " ctx) { line = ind "name: " ctx " RENAMED BY THE 3C MUTATION"; n++ }
    print line
  }
  END { exit (n == 1 ? 0 : 1) }
' "$RC3C_COPY/$RC3C_FILE" > "$TMP/rc3c-rename.tmp" || RC3C_RENAME_RC=$?
if [ "$RC3C_RENAME_RC" -eq 0 ] && [ -s "$TMP/rc3c-rename.tmp" ]; then
  mv "$TMP/rc3c-rename.tmp" "$RC3C_COPY/$RC3C_FILE"
  ok "the mutation APPLIES: EXACTLY ONE \`name: $RC3C_CTX\` line — $RC3C_FILE job '$RC3C_JOB' — is rewritten in a COPY of the real tree, so the twin below is not asserting over an unchanged file"
else
  bad "the rename did not rewrite exactly one \`name:\` line (awk exit $RC3C_RENAME_RC) for the victim derived from the clean ledger — file '$RC3C_FILE', job '$RC3C_JOB', context '$RC3C_CTX' (an EMPTY triple means the clean run classified nothing, i.e. the generator refused) — everything below it would be vacuous"
fi

rc3c_run "$RC3C_COPY"
RC3C_R_UNMAPPED="$(rc3c_count "$RC3C_OUT")"
RC3C_R_REPORT="$(rc3c_report "$RC3C_COPY" "$RC3C_OUT" "$RC3C_RC")"
# `grep -qF ""` matches ANYTHING, so every clause below is guarded on the
# derived victim being non-empty first: a twin aimed at nothing must red, never
# pass by matching the empty string.
if [ -n "$RC3C_CTX" ] && [ "$RC3C_R_UNMAPPED" -gt "$REAL_UNMAPPED" ] && grep -qxF "$RC3C_CTX" <<<"$(rc3c_unmapped "$RC3C_OUT")"; then
  ok "…and renaming that one job in the COPY takes REAL_UNMAPPED from $REAL_UNMAPPED to $RC3C_R_UNMAPPED and names '$RC3C_CTX' — the clean verdict above is a READ of the workflow tree, not a silence (main's clause could not move at all: it asserted on the static spec file)"
else
  bad "the real-tree read could not be made to move: renamed $RC3C_FILE job '$RC3C_JOB' out from under required context '$RC3C_CTX' and REAL_UNMAPPED is still $RC3C_R_UNMAPPED"
fi
if [ -n "$RC3C_FILE" ] && [ -n "$RC3C_JOB" ] && [ -n "$RC3C_CTX" ] \
   && grep -qF "$RC3C_FILE" <<<"$RC3C_R_REPORT" && grep -qF "$RC3C_JOB" <<<"$RC3C_R_REPORT" \
   && grep -qF "$RC3C_CTX" <<<"$RC3C_R_REPORT"; then
  ok "…and the text it reds WITH names the workflow ($RC3C_FILE), the job ('$RC3C_JOB') and the required context it feeds ('$RC3C_CTX') — the operator is told what to fix, not merely that something is wrong"
else
  bad "the red names less than workflow+job+context: $RC3C_R_REPORT"
fi
rm -rf "$RC3C_COPY"

# ── MUTATION TWIN 2: the exit-code arm, which the count arm cannot see. ──────
#
# A catch-all job name in the real tree makes the generator `die` at INDEX-BUILD
# time — before a single name is classified — so it exits 1 with REAL_UNMAPPED
# still 0. This is the row-three case from the table at the top of the section,
# and it is the whole reason the status is asserted on its own line.
RC3C_CA="$TMP/rc3c-catchall"
mkdir -p "$RC3C_CA"
cp "$REPO_ROOT"/.github/workflows/*.yml "$RC3C_CA/"
cat > "$RC3C_CA/aaa-rc3c-catchall.yml" <<'YAML'
name: rc3c catch-all specimen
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
rc3c_run "$RC3C_CA"
RC3C_CA_UNMAPPED="$(rc3c_count "$RC3C_OUT")"
if [ "$RC3C_RC" -ne 0 ] && [ "$RC3C_CA_UNMAPPED" -eq 0 ]; then
  ok "…and a catch-all planted in a COPY of the real tree REFUSES (exit $RC3C_RC) while REAL_UNMAPPED stays 0 — the exit-code arm is load-bearing, and a clause that asserted only the count would have called this clean"
else
  bad "the catch-all case did not reproduce (exit $RC3C_RC, REAL_UNMAPPED $RC3C_CA_UNMAPPED) — the exit-code assertion above may be idle"
fi
rm -rf "$RC3C_CA"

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
