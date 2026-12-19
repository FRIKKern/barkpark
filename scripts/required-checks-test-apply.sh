# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-apply.sh — §5–§8b of scripts/required-checks.test.sh:
# apply, convergence, the deadlock detector and the guard's no-read paths.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-apply.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-apply.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-apply.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 5. the apply payload ════════════════════════════════════════════════════

section "5. the apply payload — every field, no contexts, app_id always pinned"

PAYLOAD="$(bash "$APPLY" --payload --spec "$SPEC")"
if printf '%s' "$PAYLOAD" | jq -e 'has("required_status_checks") and (.required_status_checks | has("contexts") | not)' >/dev/null; then
  ok "the payload never sends 'contexts' (contexts alongside checks is a hard 422 — D41)"
else
  bad "the payload sends a contexts key"
fi
if printf '%s' "$PAYLOAD" | jq -e '.required_status_checks.strict == false' >/dev/null; then
  ok "strict:false (strict:true would serialise this fleet's parallel merges)"
else bad "strict is not false"; fi
if printf '%s' "$PAYLOAD" | jq -e '[.required_status_checks.checks[].app_id] | all(. == 15368)' >/dev/null; then
  ok "every check pins app_id 15368 (an omitted app_id reads back null on a new name = spoofable)"
else bad "a check is missing its app_id pin"; fi
if printf '%s' "$PAYLOAD" | jq -e '.enforce_admins == true' >/dev/null; then
  ok "enforce_admins:true — an admin bypass would skip the required set entirely, so false is a gate that cannot block (the fleet merges with scripts/bp-merge.sh)"
else bad "enforce_admins is not true"; fi
if printf '%s' "$PAYLOAD" | jq -e '.required_pull_request_reviews == null and .restrictions == null' >/dev/null; then
  ok "required_pull_request_reviews and restrictions are explicit nulls (restrictions is org-only; this repo is user-owned)"
else bad "the null blocks are wrong"; fi
MISSING_FALSES=""
for k in required_linear_history allow_force_pushes allow_deletions block_creations required_conversation_resolution lock_branch allow_fork_syncing; do
  printf '%s' "$PAYLOAD" | jq -e --arg k "$k" 'has($k)' >/dev/null || MISSING_FALSES="$MISSING_FALSES $k"
done
if [ -z "$MISSING_FALSES" ]; then
  ok "all seven optional booleans are enumerated INCLUDING the falses (the PUT does not converge omissions — D41)"
else
  bad "the payload omits:$MISSING_FALSES — omitted fields do not converge"
fi

section "5b. apply refuses to protect anything from an enforced:false spec"

# THE SPECIMEN IS DISARMED EXPLICITLY, never borrowed from $SPEC (same class as
# the D77 defect in section 11). While the committed spec said `enforced:false`,
# passing $SPEC here was a safe refusal probe. The moment hgw2-s7 commits
# `enforced: true` the identical line becomes `apply --confirm` against the REAL
# spec — a live branch-protection PUT on main, executed by the test harness, on
# every CI run, and then reported as a FAILURE because it succeeded. A guard
# whose disarmed specimen is whatever the repo currently commits is not a
# specimen at all.
DISARMED="$TMP/enforced-false.json"
jq '.enforced = false' "$SPEC" > "$DISARMED"
if bash "$APPLY" --confirm --spec "$DISARMED" >/dev/null 2>&1; then
  bad "apply wrote protection from an enforced:false spec"
else
  ok "apply refuses a spec that says enforced=false, even with --confirm"
fi
# $TMP/enforced.json (the committed spec with enforced=true) is written by
# scripts/required-checks-test-lib.sh: §8b, §11b, §14f, §26 and §31 read it too.
if bash "$APPLY" --spec "$TMP/enforced.json" >/dev/null 2>&1; then
  bad "apply wrote protection without --confirm"
else
  ok "apply refuses without --confirm"
fi

section "5c. apply runs the FLOOR before the PUT — a shrink never reaches the API"

# The floor script has existed since #6926 and, until this wave, was called by
# NOTHING: `grep -rn required-checks-floor .github/` returned no workflow hit and
# apply.sh never mentioned it. So the only brake on a spec that silently drops a
# required name was the `enforced=false` refusal — which a human regenerating and
# flipping the flag in one PR satisfies while the loss rides along.
#
# HERMETIC: driven through `--floor-reference`, exactly as §12 drives the floor
# itself through `--reference`, so this needs no remote ref in a depth-1 checkout.
# The DEFAULT (git) reference is asserted by reading the source, below.
APPLY_REF="$TMP/apply-floor-ref.json"
jq '{protection: {required_status_checks: {strict: false, checks: [
      {context: "Elixir gate", app_id: 15368},
      {context: "PR references an active task", app_id: 15368}]}}}' -n > "$APPLY_REF"

# (a) LOSS. `Elixir gate` dropped, protection enforced, --confirm given: every
#     pre-existing refusal is satisfied and only the floor stands in the way.
jq '.enforced = true
    | .protection.required_status_checks.checks = [{context: "PR references an active task", app_id: 15368}]' \
  "$SPEC" > "$TMP/apply-shrunk.json"
AOUT="$(bash "$APPLY" --confirm --spec "$TMP/apply-shrunk.json" --floor-reference "$APPLY_REF" 2>&1)" && ARC=0 || ARC=$?
if [ "$ARC" -ne 0 ] && grep -q "FLOOR BREACH" <<<"$AOUT" && grep -q "LOST  Elixir gate" <<<"$AOUT"; then
  ok "apply REFUSES a candidate that drops \`Elixir gate\` and names the lost context (FLOOR BREACH, exit $ARC) — with enforced=true and --confirm both satisfied"
else
  bad "apply did not refuse the shrink (exit $ARC): $(head -3 <<<"$AOUT")"
fi
# …and it refused BEFORE the PUT, not after it: the applying/verifying lines are
# the only two things printed on the write path, and neither appears.
if ! grep -qE "^(applying|verifying)" <<<"$AOUT"; then
  ok "…and it refused BEFORE the protection PUT (no 'applying …' line was reached)"
else
  bad "apply reached the PUT before the floor: $(grep -E '^(applying|verifying)' <<<"$AOUT" | head -1)"
fi

# (b) GROWTH is not a loss, but it is a decision: exit 2 must refuse UNLESS
#     acknowledged, and the acknowledgement must be the only way past it.
jq '.enforced = true
    | .protection.required_status_checks.checks += [{context: "Doc budgets + anchors", app_id: 15368}]' \
  "$SPEC" > "$TMP/apply-grown.json"
AOUT="$(bash "$APPLY" --confirm --spec "$TMP/apply-grown.json" --floor-reference "$APPLY_REF" 2>&1)" && ARC=0 || ARC=$?
if [ "$ARC" -ne 0 ] && grep -q "FLOOR GROWTH" <<<"$AOUT"; then
  ok "apply REFUSES unacknowledged GROWTH (a promoted name is a decision every future PR pays for)"
else
  bad "apply accepted unacknowledged growth (exit $ARC): $(head -3 <<<"$AOUT")"
fi

# MUTATION PROOF: remove the floor's CALL from a copy and the shrink must sail
# through to the PUT. Without this, (a) passes on any refusal at all.
NOFLOOR="$TMP/apply-nofloor.sh"
sed -E 's|^( *)floor_out="\$\(bash "\$REPO_ROOT/scripts/required-checks-floor.sh".*|\1floor_out=""; floor_rc=0 # FLOOR REMOVED|' "$APPLY" > "$NOFLOOR"
if ! grep -q "FLOOR REMOVED" "$NOFLOOR"; then
  bad "the floor mutation did not apply — the call is no longer on its own line, so the proof below is vacuous"
else
  ok "the mutation applies: the floor's call site is removed from a copy of apply"
fi
# `gh` is never reached in the guarded run; in the UNGUARDED one it is, so the
# PUT is aimed at a branch name that cannot exist. The assertion is that the run
# got PAST the floor, which the "applying …" line is the marker for.
NF_OUT="$(bash "$NOFLOOR" --confirm --spec "$TMP/apply-shrunk.json" --floor-reference "$APPLY_REF" \
          --branch "rc-floor-mutation-probe-does-not-exist" 2>&1)" || true
if grep -q "^applying 1 required context" <<<"$NF_OUT" && ! grep -q "FLOOR BREACH" <<<"$NF_OUT"; then
  ok "…and without the floor the SAME shrunk spec reaches the PUT — the wiring is load-bearing (mutation-proven able to fail)"
else
  bad "the unguarded apply did not reach the PUT: $(head -3 <<<"$NF_OUT")"
fi

# The floor's DEFAULT reference, in apply's own invocation: no `--reference` is
# passed unless the caller overrode it, so the floor falls back to
# `git show origin/main:.github/required-checks.json` — never the worktree copy
# the PR rewrites.
if grep -q 'required-checks-floor.sh" \${floor_args\[@\]+"\${floor_args\[@\]}"}' "$APPLY"; then
  ok "apply passes NO --reference by default, so the floor reads its reference out of git (the PR cannot be its own floor)"
else
  bad "apply hard-codes a floor reference — the candidate would be compared against the file the PR just rewrote"
fi

# ═══ 6. non-convergence, caught ═════════════════════════════════════════════

section "6. convergence — an out-of-band boolean the spec never asked for must red"

# THE FIXTURES ARE DERIVED FROM THE COMMITTED SPEC, NEVER TYPED (wave 10).
#
# Both this section and §7 used to hand-write `Elixir gate` and `PR references
# an active task` into their read-back and check-run heredocs. That was correct
# for exactly as long as the spec required those two names and no others. The
# moment a third context is registered, the typed read-back stops matching the
# spec, and this suite reports THREE failures — `a converged read-back did not
# verify`, `an extra rendered name was treated as drift`, `duplicate check-run
# rows broke the detector` — none of which is about the code under test, all of
# which land on the PR that registers the name. Measured: a 4-context spec sends
# the OFFLINE suite to 67 passed / 3 FAILED, unfixable by re-ordering anything.
#
# So the read-back mirrors $SPEC's own protection block and the rendered feed is
# built from $SPEC's own context list. The fixtures now widen with the spec.
# SPEC_CONTEXTS lives in scripts/required-checks-test-lib.sh: §7, §8b, §23 and
# §31 read it too, from other lanes.

# The read-back ($TMP/rb.json, mirroring $SPEC's protection block) and the
# rendered feed ($TMP/runs.json, one green row per required context, from
# runs_from_spec) are written by scripts/required-checks-test-lib.sh: §8b, §11b,
# §14f, §22, §26 and §31 read them too, from other lanes.

# The derivation is only meaningful if the spec actually carries contexts, and a
# silent zero here would make every clause below vacuous.
if [ "$(SPEC_CONTEXTS | grep -c . || true)" -ge 1 ] \
   && [ "$(jq '.check_runs | length' "$TMP/runs.json")" = "$(jq '.protection.required_status_checks.checks | length' "$SPEC")" ]; then
  ok "the §6/§7 fixtures are DERIVED from the committed spec ($(jq '.protection.required_status_checks.checks | length' "$SPEC") context(s)) — registering a name widens them instead of reding them"
else
  bad "the derived fixtures do not match the committed spec's context list"
fi

if bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe >/dev/null 2>&1; then
  ok "the converged read-back verifies green"
else
  bad "a converged read-back did not verify"
fi
jq '.required_conversation_resolution.enabled = true' "$TMP/rb.json" > "$TMP/rb-oob.json"
if bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb-oob.json" --runs "$TMP/runs.json" --sha probe >/dev/null 2>&1; then
  bad "out-of-band required_conversation_resolution=true passed verify"
else
  ok "out-of-band required_conversation_resolution=true reds — the field the PUT does NOT reset by omission"
fi

# ═══ 7. the deadlock detector, at N=2 ═══════════════════════════════════════

section "7. the deadlock detector — a SET DIFFERENCE, at N=2 where the refusal message names nothing"

# N=2 exactly, and the KEPT name is the spec's first context rather than a typed
# one — so the "the rendered context is not reported" assertion below still has a
# rendered name to point at whatever the spec grows to.
KEPT_CTX="$(SPEC_CONTEXTS | head -1 || true)"
jq --arg keep "$KEPT_CTX" '.protection.required_status_checks.checks = [
      {"context":$keep,"app_id":15368},
      {"context":"A name no workflow emits","app_id":15368}]' "$TMP/enforced.json" > "$TMP/dead2.json"
set +e
OUT="$(bash "$VERIFY" --spec "$TMP/dead2.json" --runs "$TMP/runs.json" --sha probe --deadlock 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 3 ]; then
  ok "DEADLOCK is a THIRD state (exit 3), distinct from pass and fail"
else
  bad "the deadlock detector exited $RC, not 3"
fi
if grep -q "A name no workflow emits" <<<"$OUT"; then
  ok "at N=2 it NAMES the missing context — GitHub's own refusal says only '2 of 2 … are expected.' (D38)"
else
  bad "the detector did not name the missing context at N=2"
fi
if grep -qF "$KEPT_CTX" <<<"$OUT"; then
  bad "the detector reported a context that IS rendered ($KEPT_CTX)"
else
  ok "the rendered context is not reported — the difference is a set operation, not a message grep"
fi

# hgw5-bl-deadlock-pending-informational: a required context that RENDERED but
# has not SETTLED (conclusion null) used to return exit 0 with output
# byte-shaped like green. It must now print an INFORMATIONAL PENDING line —
# naming the context, its status and its started_at — and STILL exit 0
# (charter D76: never a fifth failing state; bp-merge pre-flights this once,
# so a failing PENDING would refuse every freshly pushed PR).
# (a) in_progress with a null conclusion key
jq -c --arg keep "$KEPT_CTX" '(.check_runs[] | select(.name == $keep)) |= (.conclusion = null | .status = "in_progress")' \
  "$TMP/runs.json" > "$TMP/runs-pending-ip.json"
set +e
OUT="$(bash "$VERIFY" --spec "$TMP/enforced.json" --runs "$TMP/runs-pending-ip.json" --sha probe --deadlock 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  ok "an in_progress required context still exits 0 (informational, not a fifth failing state)"
else
  bad "an in_progress required context exited $RC, not 0 — PENDING must never refuse (D76)"
fi
if grep -q "PENDING: $KEPT_CTX has not settled (status=in_progress, started_at=2026-07-28T01:00:00Z)" <<<"$OUT"; then
  ok "the PENDING line names the context, its status and its started_at (in_progress)"
else
  bad "no PENDING line for an in_progress required context — rendered-but-unsettled reads as green"
fi

# (b) queued with NO conclusion key at all (the API omits it before a run starts)
jq -c --arg keep "$KEPT_CTX" '(.check_runs[] | select(.name == $keep)) |= (del(.conclusion) | .status = "queued")' \
  "$TMP/runs.json" > "$TMP/runs-pending-q.json"
set +e
OUT="$(bash "$VERIFY" --spec "$TMP/enforced.json" --runs "$TMP/runs-pending-q.json" --sha probe --deadlock 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ] && grep -q "PENDING: $KEPT_CTX has not settled (status=queued" <<<"$OUT"; then
  ok "queued-with-no-conclusion also prints the PENDING line and exits 0"
else
  bad "queued-with-no-conclusion did not print PENDING/exit 0 (exit $RC)"
fi

# (c) pending + MISSING still exits 3 — the failing states keep winning
jq -c --arg keep "$KEPT_CTX" '(.check_runs[] | select(.name == $keep)) |= (.conclusion = null | .status = "in_progress")' \
  "$TMP/runs.json" > "$TMP/runs-pending-dead.json"
set +e
bash "$VERIFY" --spec "$TMP/dead2.json" --runs "$TMP/runs-pending-dead.json" --sha probe --deadlock >/dev/null 2>&1
RC=$?
set -e
if [ "$RC" -eq 3 ]; then
  ok "pending + missing still exits 3 — PENDING never outranks DEADLOCK"
else
  bad "pending + missing exited $RC, not 3"
fi

# (d) pending + CANCELLED still exits 4
OTHER_CTX="$(SPEC_CONTEXTS | sed -n 2p)"
if [ -n "$OTHER_CTX" ]; then
  jq -c --arg keep "$KEPT_CTX" --arg oth "$OTHER_CTX" \
    '(.check_runs[] | select(.name == $keep)) |= (.conclusion = null | .status = "in_progress")
     | (.check_runs[] | select(.name == $oth)  | .conclusion) = "cancelled"' \
    "$TMP/runs.json" > "$TMP/runs-pending-cancel.json"
  set +e
  bash "$VERIFY" --spec "$TMP/enforced.json" --runs "$TMP/runs-pending-cancel.json" --sha probe --deadlock >/dev/null 2>&1
  RC=$?
  set -e
  if [ "$RC" -eq 4 ]; then
    ok "pending + cancelled still exits 4 — PENDING never outranks RE-RUN"
  else
    bad "pending + cancelled exited $RC, not 4"
  fi
else
  bad "spec has fewer than 2 contexts — the pending+cancelled probe has nothing to drive"
fi

# Every required context rendered, PLUS one name the spec never asked for.
jq -c '.check_runs += [
  { "name": "Some brand new advisory gate", "conclusion": "failure", "started_at": "2026-07-28T01:00:00Z" } ]' \
  "$TMP/runs.json" > "$TMP/runs-extra.json"
if bash "$VERIFY" --spec "$TMP/enforced.json" --runs "$TMP/runs-extra.json" --sha probe --deadlock >/dev/null 2>&1; then
  ok "EXTRA rendered names are tolerated (new advisory checks land constantly)"
else
  bad "an extra rendered name was treated as drift"
fi

# The first required context twice: an older FAILURE and a newer success, which
# is what a re-run leaves behind. Only the newest row is the truth.
jq -c --arg dupe "$KEPT_CTX" '.check_runs += [
  { "name": $dupe, "conclusion": "failure", "started_at": "2026-07-27T01:00:00Z" } ]' \
  "$TMP/runs.json" > "$TMP/runs-dupe.json"
if bash "$VERIFY" --spec "$TMP/enforced.json" --runs "$TMP/runs-dupe.json" --sha probe --deadlock >/dev/null 2>&1; then
  ok "duplicate rows reduce to the latest per name (a re-run leaves both)"
else
  bad "duplicate check-run rows broke the detector"
fi

# ═══ 8. the guard's own no-read paths ═══════════════════════════════════════

section "8. the guard FAILS — never skips — when it cannot see one of the three sides"

# NONZERO IS NO LONGER ENOUGH TO ASSERT HERE. These three clauses used to read
# `if bash "$VERIFY" …; then bad; else ok; fi` — satisfied by ANY refusal,
# including drift's 1. The whole point of verify's exit 5 is that a no-read has
# its own word, so the assertion has to name the code or it certifies nothing
# about the distinction it exists to protect.
rc8_noread() { # label <verify args…>
  local label="$1"; shift
  local rc=0
  bash "$VERIFY" "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 5 ]; then
    ok "$label is BLOCKED (exit 5) — a hold, not drift"
  elif [ "$rc" -eq 1 ]; then
    bad "$label exited 1 — drift's code for a no-read, the collapse this section exists to refuse"
  else
    bad "$label exited $rc, neither the hold (5) nor a recognised verdict"
  fi
}
rc8_noread "a missing committed spec" \
  --spec "$TMP/no-such-spec.json" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe
rc8_noread "an unreadable live config" \
  --spec "$TMP/enforced.json" --readback "$TMP/nope.json" --runs "$TMP/runs.json" --sha probe
rc8_noread "an unreadable check-run feed (no PR to render names against)" \
  --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$TMP/nope.json" --sha probe

# ── AN EMPTY FEED IS NOT A DEADLOCK, AND THE REFUSAL THAT SAYS SO IS THIS
#    CALLER'S ────────────────────────────────────────────────────────────────
#
# `rendered_names` now reads through scripts/lib/check-runs.sh, which returns an
# empty feed as zero rows and exit 0 on purpose (the sampler needs that; see §4).
# Drop the call-site refusal and the guard does not go quietly green — it goes
# LOUDLY WRONG: zero rendered names makes every required context read as missing,
# so an unusable feed is reported as exit 3 DEADLOCK, a formal accusation that
# the committed spec names contexts the workflows never emit. scripts/bp-merge.sh
# routes on that 3. Wrong state, right-looking red.
RC8_EMPTY_RUNS="$TMP/runs-empty.json"
echo '{ "check_runs": [] }' > "$RC8_EMPTY_RUNS"
RC8_E_OUT="$(bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$RC8_EMPTY_RUNS" --sha probe 2>&1)" && RC8_E_RC=0 || RC8_E_RC=$?
if [ "$RC8_E_RC" -eq 5 ] && grep -q "refusing to declare agreement against an empty feed" <<<"$RC8_E_OUT"; then
  ok "an EMPTY check-run feed is BLOCKED BY NAME (exit 5) — never a green, never a deadlock verdict against the spec, and never drift's 1"
else
  bad "an empty check-run feed did not hold with the guard's own refusal (exit $RC8_E_RC, wanted 5): $(grep -m2 -e BLOCKED -e FAIL -e DEADLOCK <<<"$RC8_E_OUT")"
fi
RC8_NOEMPTY="$TMP/verify-no-empty-refusal.sh"
sed 's%^.*refusing to declare agreement against an empty feed.*$%    || : # EMPTY REFUSAL REMOVED%' "$VERIFY" > "$RC8_NOEMPTY"
RC8_MUTN="$(grep -c 'EMPTY REFUSAL REMOVED' "$RC8_NOEMPTY" || true)"
if [ "$RC8_MUTN" -ne 1 ]; then
  bad "the empty-refusal mutation applied $RC8_MUTN times, not 1 — the fail moved, so the proof below is vacuous"
else
  ok "the mutation applies: the verifier's empty-feed fail is removed from a copy"
  # --workflows/--prose for the reason §8b(d) writes down: the mutant lives in
  # $TMP, so its own REPO_ROOT is the temp directory.
  RC8_NEUTRAL="$TMP/rc8-prose-neutral"
  mkdir -p "$RC8_NEUTRAL"
  printf '%s\n' "Neutral corpus, naming no required context." > "$RC8_NEUTRAL/neutral.md"
  RC8_M_OUT="$(bash "$RC8_NOEMPTY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$RC8_EMPTY_RUNS" --sha probe --workflows "$REPO_ROOT/.github/workflows" --prose "$RC8_NEUTRAL" 2>&1)" && RC8_M_RC=0 || RC8_M_RC=$?
  if [ "$RC8_M_RC" -eq 3 ] && grep -q "DEADLOCK: the committed spec requires context(s) that head" <<<"$RC8_M_OUT"; then
    ok "…and WITHOUT it the identical empty feed becomes a FALSE DEADLOCK (exit 3) blaming the spec — the fail-open the shared reader would have handed us"
  else
    bad "the unguarded verify did not reproduce the false deadlock (exit $RC8_M_RC) — the clause above may be reding for an unrelated reason: $(grep -m2 -e FAIL -e DEADLOCK <<<"$RC8_M_OUT")"
  fi
fi
jq '.protection.required_status_checks.checks = []' "$TMP/enforced.json" > "$TMP/empty-spec.json"
if bash "$VERIFY" --spec "$TMP/empty-spec.json" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe >/dev/null 2>&1; then
  bad "a spec requiring nothing passed"
else
  ok "a spec that requires ZERO contexts FAILS — it could never fail, which is the disease"
fi

section "8b. enforced=false is CHECKED against the live branch, not taken on the spec's word"

# THE DEFECT THIS SECTION PINS (cch-w51-s6). `run_full`'s `enforced != true`
# branch used to `return 0` before `live_protection` was ever called — the first
# live read sat on the line AFTER that return. So the guard could not see one of
# the two drift directions at all: SPEC SAYS THE GATE IS OFF WHILE THE GATE IS
# ON. Measured on the primary checkout, 652 commits behind, against a live
# branch carrying four required contexts under `enforce_admins: true`: exit 0,
# "protection is not applied yet". Not a stale-checkout chore — a code property,
# reachable from `scripts/bp-merge.sh:77`, which resolves the verifier out of
# whatever checkout the merger happens to be sitting in.
#
# HERMETIC, and the "unprotected" fixture is GitHub's OWN 404 body rather than a
# sentinel invented here: `{"message":"Branch not protected"}` is what the API
# returns, is what the live code path greps for, and is already quoted as
# expected output in five other files in this repo. A fixture that agreed with
# the code only because both were made up would prove nothing.

RCS6_UNAPPLIED="$TMP/s6-unapplied.json"          # the committed spec, flag flipped off
jq '.enforced = false' "$SPEC" > "$RCS6_UNAPPLIED"
RCS6_UNPROTECTED="$TMP/s6-rb-unprotected.json"
printf '%s\n' '{"message":"Branch not protected","documentation_url":"https://docs.github.com/rest/branches/branch-protection"}' > "$RCS6_UNPROTECTED"

# (a) THE DRIFT DIRECTION. enforced=false spec, live branch PROTECTED -> red,
#     and red NAMING what it found: a bare non-zero would be satisfied by an
#     outage, a bad fixture path, or any other refusal in the file.
RCS6_OUT="$(bash "$VERIFY" --spec "$RCS6_UNAPPLIED" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe 2>&1)" && RCS6_RC=0 || RCS6_RC=$?
RCS6_MISSING=""
while IFS= read -r c; do
  grep -qF "$c" <<<"$RCS6_OUT" || RCS6_MISSING="$RCS6_MISSING $c"
done < <(SPEC_CONTEXTS)
if [ "$RCS6_RC" -ne 0 ] && grep -q "IS PROTECTED right now" <<<"$RCS6_OUT" && [ -z "$RCS6_MISSING" ]; then
  ok "an enforced=false spec against a PROTECTED branch REDS (exit $RCS6_RC) and names all $(SPEC_CONTEXTS | grep -c .) live context(s)"
else
  bad "the enforced=false/protected drift was not caught as a named red (exit $RCS6_RC, unnamed:${RCS6_MISSING:- none}): $(grep -m2 FAIL <<<"$RCS6_OUT")"
fi
# …and it must not ALSO claim agreement in the same breath.
if grep -q "protection is not applied yet" <<<"$RCS6_OUT"; then
  bad "the drift red still printed the all-agree line — a red that also says OK is read as OK"
else
  ok "…and the run does NOT print the \`protection is not applied yet\` line it used to exit 0 on"
fi

# (b) THE LEGITIMATE CASE, unchanged. Same spec, genuinely unprotected branch.
#     Without this the fix would be indistinguishable from "always red here",
#     which is how a guard gets disabled two waves later.
RCS6_OK_OUT="$(bash "$VERIFY" --spec "$RCS6_UNAPPLIED" --readback "$RCS6_UNPROTECTED" --runs "$TMP/runs.json" --sha probe 2>&1)" && RCS6_OK_RC=0 || RCS6_OK_RC=$?
if [ "$RCS6_OK_RC" -eq 0 ] && grep -q "genuinely unprotected" <<<"$RCS6_OK_OUT"; then
  ok "…while a genuinely unapplied spec against a genuinely unprotected branch still exits 0"
else
  bad "the pre-flip case broke (exit $RCS6_OK_RC): $(tail -2 <<<"$RCS6_OK_OUT")"
fi

# (c) COULD-NOT-LOOK IS NOT AGREEMENT. An unreadable read-back on this branch
#     must red, and must say so in those terms — the whole finding is a guard
#     that greened because it declined to look.
RCS6_BLIND_OUT="$(bash "$VERIFY" --spec "$RCS6_UNAPPLIED" --readback "$TMP/nope.json" --runs "$TMP/runs.json" --sha probe 2>&1)" && RCS6_BLIND_RC=0 || RCS6_BLIND_RC=$?
if [ "$RCS6_BLIND_RC" -ne 0 ] && grep -q "could not look at live protection" <<<"$RCS6_BLIND_OUT" \
   && ! grep -q "protection is not applied yet" <<<"$RCS6_BLIND_OUT"; then
  ok "…and an unreadable live protection on the enforced=false path REDS as \"could not look\", never as agreement"
else
  bad "the no-read path did not degrade honestly (exit $RCS6_BLIND_RC): $(tail -2 <<<"$RCS6_BLIND_OUT")"
fi

# (d) MUTATION PROOF. Remove the new clause's CALL from a copy of verify and
#     (a)'s exact fixture must sail through green again. Without this, (a)
#     passes on any refusal the file happens to raise for another reason —
#     and the BEFORE half of this slice's claim is unproven.
RCS6_NOCHECK="$TMP/verify-no-s6-clause.sh"
sed -E 's%^( *)unapplied_spec_matches_reality \|\| return 1%\1: # S6 CLAUSE REMOVED%' "$VERIFY" > "$RCS6_NOCHECK"
if ! grep -q "S6 CLAUSE REMOVED" "$RCS6_NOCHECK"; then
  bad "the s6 mutation did not apply — the clause's call is no longer on its own line, so the proof below is vacuous"
else
  ok "the mutation applies: the enforced=false live-probe call is removed from a copy of verify"
  # `--workflows` explicitly: the mutant lives in $TMP, so its own REPO_ROOT
  # points at the temp dir and the advisory-prose clause would red for a reason
  # that has nothing to do with what is being proven here. `--prose` for the
  # same reason and the same directory: the merge-truth clause (cch-w34) scans
  # `git ls-files` in REPO_ROOT, which in $TMP is not a checkout at all, so the
  # mutant would refuse before ever reaching the clause this proof is about.
  RCS6_NEUTRAL="$TMP/s6-prose-neutral"
  mkdir -p "$RCS6_NEUTRAL"
  printf '%s\n' "Neutral corpus, naming no required context." > "$RCS6_NEUTRAL/neutral.md"
  RCS6_MUT_OUT="$(bash "$RCS6_NOCHECK" --spec "$RCS6_UNAPPLIED" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe --workflows "$REPO_ROOT/.github/workflows" --prose "$RCS6_NEUTRAL" 2>&1)" && RCS6_MUT_RC=0 || RCS6_MUT_RC=$?
  if [ "$RCS6_MUT_RC" -eq 0 ] && grep -q "protection is not applied yet" <<<"$RCS6_MUT_OUT"; then
    ok "…and WITHOUT it the SAME protected read-back exits 0 saying \`protection is not applied yet\` — the old blindness, reproduced on demand"
  else
    bad "the unguarded verify did not reproduce the blindness (exit $RCS6_MUT_RC) — clause (a) may be reding for an unrelated reason: $(tail -2 <<<"$RCS6_MUT_OUT")"
  fi
fi
