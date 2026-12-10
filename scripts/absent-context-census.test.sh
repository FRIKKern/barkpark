#!/usr/bin/env bash
# absent-context-census.test.sh — the mutation proofs for the absence census.
#
# FULLY HERMETIC. Every probe drives scripts/absent-context-census.sh over
# CAPTURED-SHAPE fixture payloads with --fixtures and a pinned --now, so no
# probe touches the network and no age depends on the wall clock. `gh` is
# additionally removed from PATH for the fixture probes, which makes "made no
# API call" an assertion about behaviour rather than a claim about control flow.
#
# NOTHING HERE ASSERTS "THE SCRIPT RAN". Each classification is proven by
# MUTATING one field of a base fixture and watching the verdict move, and each
# assertion the harness itself makes is then disarmed and watched failing —
# including the queue-comparison assertion, which is the one most likely to be
# written so it can only pass.
#
# THE BASE FIXTURE IS DERIVED, NEVER TYPED. The required context names and
# their producing workflow files are read out of the committed spec and the real
# .github/workflows tree at build time. A context that is renamed or a job that
# moves file therefore changes these fixtures too — the harness cannot drift
# into testing a required set this repository stopped having.
#
#   bash scripts/absent-context-census.test.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CENSUS="$REPO_ROOT/scripts/absent-context-census.sh"
WF="$REPO_ROOT/.github/workflows/absent-context-census.yml"
SPEC="$REPO_ROOT/.github/required-checks.json"
WORKFLOWS="$REPO_ROOT/.github/workflows"

PASS=0
FAIL=0
TMP="$(mktemp -d)"
cleanup() { chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT

ok()      { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad()     { FAIL=$((FAIL + 1)); echo "  FAIL $*" >&2; }
section() { echo; echo "── $* ──"; }

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }
[ -f "$CENSUS" ] || { echo "missing $CENSUS" >&2; exit 2; }
[ -f "$WF" ]     || { echo "missing $WF" >&2; exit 2; }

# A pinned present. Every created_at below is expressed relative to it, so the
# age column is a fact about the fixture rather than about when CI ran.
NOW="2026-08-07T00:00:00Z"
SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# `gh` is off PATH for every fixture probe. If a code path ever falls back to
# the live API, the probe fails loudly instead of quietly reporting live truth.
NOGH="$TMP/nogh"; mkdir -p "$NOGH"
run_census() { # <fixture dir> [extra args…]
  local dir="$1"; shift
  env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$CENSUS" --fixtures "$dir" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" \
      --repo FRIKKern/barkpark "$@" 2>&1
}

# ═══ 0. the base fixture — a head on which the census must find nothing ══════
section "0. the base fixture: every required context rendered, nothing stale"

# Plain array + `while read`, never `mapfile`: this harness must run on stock
# macOS bash 3.2 as well as on CI's bash 5, and a builder who cannot run the
# gate locally does not run it.
CONTEXTS=()
while IFS= read -r line; do
  [ -n "$line" ] && CONTEXTS+=("$line")
done <<EOF
$(jq -r '.protection.required_status_checks.checks[].context' "$SPEC")
EOF
[ "${#CONTEXTS[@]}" -ge 2 ] \
  || { echo "the committed spec lists ${#CONTEXTS[@]} required context(s); these probes need at least 2" >&2; exit 2; }

# Map each context to the workflow file whose job carries that name — the same
# question the script asks, answered independently here so a mapping bug shows
# up as a disagreement rather than as two copies of one mistake.
ctx_path() { # <context>
  local hits
  hits="$(grep -rlE "^[[:space:]]+name:[[:space:]]+$(sed 's/[][\.*^$/]/\\&/g' <<<"$1")[[:space:]]*$" "$WORKFLOWS" 2>/dev/null | sort)"
  [ "$(grep -c . <<<"$hits")" = "1" ] || return 1
  echo ".github/workflows/$(basename "$hits")"
}

for c in "${CONTEXTS[@]}"; do
  ctx_path "$c" >/dev/null || { echo "cannot map required context \"$c\" to a single workflow job name" >&2; exit 2; }
done
ok "0.1 all ${#CONTEXTS[@]} required contexts map to exactly one workflow file each"

# The context every mutation below acts on: prefer Console gate (the live
# specimen) but fall back to the first, so a rename cannot orphan the harness.
VICTIM="${CONTEXTS[0]}"
for c in "${CONTEXTS[@]}"; do [ "$c" = "Console gate" ] && VICTIM="$c"; done
VICTIM_PATH="$(ctx_path "$VICTIM")"
VICTIM_RUN=900001

BASE="$TMP/base"; mkdir -p "$BASE"

jq -n --arg sha "$SHA" '[{number: 9887, headRefOid: $sha, updatedAt: "2026-08-06T12:00:00Z"}]' > "$BASE/prs.json"

# Every required context rendered and concluded success.
: > "$TMP/checkruns.ndjson"
for c in "${CONTEXTS[@]}"; do
  jq -nc --arg n "$c" '{name: $n, status: "completed", conclusion: "success"}' >> "$TMP/checkruns.ndjson"
done
jq -sc '{check_runs: .}' "$TMP/checkruns.ndjson" > "$BASE/checkruns-$SHA.json"

# One completed run per producing workflow. The victim's run id is pinned so the
# mutations below can address it without re-deriving.
: > "$TMP/runs.ndjson"
i=900000
for c in "${CONTEXTS[@]}"; do
  if [ "$c" = "$VICTIM" ]; then id=$VICTIM_RUN; else i=$((i + 2)); id=$i; fi
  jq -nc --arg p "$(ctx_path "$c")" --argjson id "$id" \
    '{id: $id, path: $p, status: "completed", run_attempt: 1, created_at: "2026-08-06T22:00:00Z", head_sha: "'"$SHA"'"}' \
    >> "$TMP/runs.ndjson"
done
jq -sc '{workflow_runs: .}' "$TMP/runs.ndjson" > "$BASE/runs-$SHA.json"

# THE QUEUE. Seven runs are genuinely queued; the default page — the 30 newest
# runs, which on a busy repo are all recent and mostly completed — happens to
# contain two of them. That gap is the whole point of the paginated form, and it
# is reproduced here at fixture scale rather than asserted in prose.
queued_run() { # <id> <path> <created_at> <attempt>
  jq -nc --argjson id "$1" --arg p "$2" --arg t "$3" --argjson a "$4" \
    '{id: $id, path: $p, status: "queued", run_attempt: $a, created_at: $t, head_sha: "beefbeefbeefbeefbeefbeefbeefbeefbeefbeef"}'
}
{
  queued_run 910001 ".github/workflows/doc-gates.yml"       "2026-08-06T23:40:00Z" 1
  queued_run 910002 ".github/workflows/aesthetics-guard.yml" "2026-08-06T23:30:00Z" 1
  queued_run 910003 ".github/workflows/reland-check.yml"     "2026-08-06T23:20:00Z" 1
  queued_run 910004 ".github/workflows/go-tests.yml"         "2026-08-06T22:10:00Z" 1
  queued_run 910005 ".github/workflows/security.yml"         "2026-08-06T21:10:00Z" 1
  queued_run 910006 ".github/workflows/cloud.yml"            "2026-08-06T20:10:00Z" 1
  queued_run 910007 ".github/workflows/elixir.yml"           "2026-08-06T19:10:00Z" 1
} | jq -sc '{workflow_runs: .}' > "$BASE/queued-paginated.json"

# The default page: the two newest queued runs, plus completed noise that the
# client-side `select(.status=="queued")` correctly drops. Nothing older is on
# it, which is exactly why it cannot see the rest.
{
  queued_run 910001 ".github/workflows/doc-gates.yml"       "2026-08-06T23:40:00Z" 1
  queued_run 910002 ".github/workflows/aesthetics-guard.yml" "2026-08-06T23:30:00Z" 1
  jq -nc '{id: 910099, path: ".github/workflows/ci.yml", status: "completed", run_attempt: 1, created_at: "2026-08-06T23:50:00Z"}'
} | jq -sc '{workflow_runs: .}' > "$BASE/queued-unpaginated.json"

OUT="$(run_census "$BASE")"; RC=$?
if [ "$RC" = "0" ] && grep -q 'SUMMARY  absent=0  stale-queued=0  unknown=0' <<<"$OUT"; then
  ok "0.2 the base head is CLEAN — exit 0, $(grep -o 'SUMMARY.*' <<<"$OUT")"
else
  bad "0.2 the base fixture should be clean; exit $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
grep -q 'heads examined: 1' <<<"$OUT" \
  && ok "0.3 the open-PR list drove the walk — one head examined, read from prs.json" \
  || bad "0.3 expected 'heads examined: 1'"

# ═══ 1. MUTATION, DIRECTION ONE — an absent context must make this FAIL ══════
section "1. DIRECTION ONE: delete one rendered context and the census screams"

# Each specimen is the base with ONE field changed. Re-typing a whole fixture
# would prove the new fixture, not the mutation.
derive() { # <name> — copy of base, echoes its dir
  local d="$TMP/$1"; rm -rf "$d"; cp -R "$BASE" "$d"; echo "$d"
}
drop_victim_checkrun() { # <dir>
  jq --arg n "$VICTIM" '{check_runs: [.check_runs[] | select(.name != $n)]}' \
    "$1/checkruns-$SHA.json" > "$1/.tmp" && mv "$1/.tmp" "$1/checkruns-$SHA.json"
}

D1="$(derive zombied)"
drop_victim_checkrun "$D1"
# The producing run exists, is queued, is on its FIRST attempt, dispatched
# nothing (jobs.total_count 0), AND IS OLDER THAN THE THRESHOLD. All four are
# ZOMBIED. The age is not decoration: 2026-08-05T11:00:00Z against the pinned
# NOW is 37h, past the 24h default, and §1.6 below removes only the age and
# watches this same tuple stop being a zombie.
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "queued" | .created_at = "2026-08-05T11:00:00Z" else . end]}' \
  "$D1/runs-$SHA.json" > "$D1/.tmp" && mv "$D1/.tmp" "$D1/runs-$SHA.json"
jq -n '{total_count: 0, jobs: []}' > "$D1/jobs-$VICTIM_RUN.json"

OUT="$(run_census "$D1")"; RC=$?
if [ "$RC" = "1" ]; then
  ok "1.1 a head missing a required context FAILS the census (exit 1)"
else
  bad "1.1 expected exit 1 on an absent required context; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
if grep -q "ABSENT" <<<"$OUT" && grep -qF "context \"$VICTIM\" renders nowhere" <<<"$OUT"; then
  ok "1.2 …and it names the context: $(grep -F "renders nowhere" <<<"$OUT" | sed 's/^ *//')"
else
  bad "1.2 the failing output does not name \"$VICTIM\""; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
if grep -qE '^ +class +ZOMBIED$' <<<"$OUT"; then
  ok "1.3 …classified ZOMBIED (queued, attempt 1, jobs.total_count 0)"
else
  bad "1.3 expected class ZOMBIED"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
AGE="$(grep -oE 'age +[0-9.]+h' <<<"$OUT" | head -1 | grep -oE '[0-9.]+')"
if [ -n "$AGE" ] && awk -v a="$AGE" 'BEGIN { exit !(a > 0) }'; then
  ok "1.4 …and DATED: age ${AGE}h, anchored on the oldest queued run for that head"
else
  bad "1.4 the absence carries no positive age (got '${AGE:-none}')"
fi

# THE MUTATION THAT PROVES 1.1 CAN LOSE: put the check run back, change nothing
# else, and the same fixture must go green. Without this, 1.1 is satisfied by a
# script that fails on everything.
D1B="$(derive zombied-restored)"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "queued" else . end]}' \
  "$D1B/runs-$SHA.json" > "$D1B/.tmp" && mv "$D1B/.tmp" "$D1B/runs-$SHA.json"
jq -n '{total_count: 0, jobs: []}' > "$D1B/jobs-$VICTIM_RUN.json"
OUT="$(run_census "$D1B")"; RC=$?
if [ "$RC" = "0" ] && ! grep -q 'ABSENT' <<<"$OUT"; then
  ok "1.5 …and with the SAME zombied run but the context RENDERED, it is exit 0 — the verdict tracks absence, not queue state"
else
  bad "1.5 a rendered context beside a queued run should be exit 0; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# THE AGE GUARD, MUTATION-PROVEN. The live census scored a run created SIXTY
# SECONDS earlier as ZOMBIED — the class the header defines off a FIFTEEN-DAY
# specimen — because the implementation kept the tuple and dropped the age that
# made the tuple mean anything. Here the ONLY field that moves is created_at.
D1C="$(derive zombied-young)"
drop_victim_checkrun "$D1C"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "queued" | .created_at = "2026-08-06T23:59:00Z" else . end]}' \
  "$D1C/runs-$SHA.json" > "$D1C/.tmp" && mv "$D1C/.tmp" "$D1C/runs-$SHA.json"
jq -n '{total_count: 0, jobs: []}' > "$D1C/jobs-$VICTIM_RUN.json"
OUT="$(run_census "$D1C")"; RC=$?
if [ "$RC" = "0" ] && grep -qE '^ +class +UNDISPATCHED_YOUNG$' <<<"$OUT" && ! grep -q 'ABSENT' <<<"$OUT"; then
  ok "1.6 …and the SAME tuple one minute old is UNDISPATCHED_YOUNG at exit 0 — age is the discriminator, not the tuple"
else
  bad "1.6 a one-minute-old undispatched run must not be ZOMBIED; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# …and the threshold is what does it, not the date literal: drop the bar under
# its age and the identical fixture becomes a zombie again.
OUT="$(run_census "$D1C" --stale-queue-hours 0)"; RC=$?
if [ "$RC" = "1" ] && grep -q 'ABSENT' <<<"$OUT" && grep -qE '^ +class +ZOMBIED$' <<<"$OUT"; then
  ok "1.7 …and lowering --stale-queue-hours to 0 turns that identical fixture back into a screaming ZOMBIED — the guard is the threshold"
else
  bad "1.7 the young fixture should be ZOMBIED under a zero threshold; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 2. the other two classes ════════════════════════════════════════════════
section "2. RERUN_DELETED and NO_RUN are discriminated from ZOMBIED"

D2="$(derive rerun-deleted)"
drop_victim_checkrun "$D2"
# Same absence, ONE field different from the ZOMBIED specimen: run_attempt.
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .run_attempt = 3 else . end]}' \
  "$D2/runs-$SHA.json" > "$D2/.tmp" && mv "$D2/.tmp" "$D2/runs-$SHA.json"
OUT="$(run_census "$D2")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +RERUN_DELETED$' <<<"$OUT"; then
  ok "2.1 run_attempt=3 with no rendered check run ⇒ RERUN_DELETED (exit 1)"
else
  bad "2.1 expected class RERUN_DELETED at exit 1; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

D3="$(derive no-run)"
drop_victim_checkrun "$D3"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | select(.path != $p)]}' \
  "$D3/runs-$SHA.json" > "$D3/.tmp" && mv "$D3/.tmp" "$D3/runs-$SHA.json"
OUT="$(run_census "$D3")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +NO_RUN$' <<<"$OUT"; then
  ok "2.2 no run at all for the producing workflow ⇒ NO_RUN (exit 1)"
else
  bad "2.2 expected class NO_RUN at exit 1; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# Review fix. THE DOMINANT LIVE CLASS, and it used to have no name. The first
# real run of this census found ten absent contexts and three of them were a
# producing run that RAN TO COMPLETION on the head and still rendered no check
# run under that name — heads from July that predate a required context. They
# came out `UNCLASSIFIED(status=completed)`, i.e. the census reporting that it
# did not know, about the thing it knew most about. Different remedy from
# ZOMBIED (rebase or edit the spec, never re-dispatch), so a different name.
D2C="$(derive name-not-in-run)"
drop_victim_checkrun "$D2C"
OUT="$(run_census "$D2C")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT"; then
  ok "2.4 a COMPLETED producing run that rendered no check run of that name ⇒ NAME_NOT_IN_RUN (exit 1)"
else
  bad "2.4 expected class NAME_NOT_IN_RUN at exit 1; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# ═══ 2s. STARTUP_FAILURE — the class a `completed` run can hide inside ═══════
#
# THE SPECIMEN. PR #18045, head b1990da86: 22 workflow runs, 18 of them
# conclusion `startup_failure`, FOUR check runs on the entire head, three
# required contexts pending for two hours and never concluding. A startup
# failure is refused at creation, publishes zero jobs and zero check runs, and
# is TERMINAL — only a new head clears it. Before this class, every one of those
# rows came out NAME_NOT_IN_RUN, whose printed remedy is "rebase, or edit the
# spec", sending a reader to hunt a renamed job that does not exist.
#
# THE ARMS RUN OVER ONE CORPUS and both must hold: the startup_failure head is
# reported, and a head that differs ONLY in its conclusion is NOT.
STARTUP_ARMS=0

# ARM ONE — a startup_failure run MUST be reported, under its own class.
D2S="$(derive startup-failure)"
drop_victim_checkrun "$D2S"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "startup_failure" else . end]}' \
  "$D2S/runs-$SHA.json" > "$D2S/.tmp" && mv "$D2S/.tmp" "$D2S/runs-$SHA.json"
OUT="$(run_census "$D2S")"; RC=$?
STARTUP_ARMS=$((STARTUP_ARMS + 1))
if [ "$RC" = "1" ] && grep -qE '^ +class +STARTUP_FAILURE$' <<<"$OUT"; then
  ok "2s.1 ARM ONE — a COMPLETED run with conclusion startup_failure ⇒ STARTUP_FAILURE (exit 1), not NAME_NOT_IN_RUN"
else
  bad "2s.1 expected class STARTUP_FAILURE at exit 1; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
if grep -qE '^ +remedy +.*update-branch' <<<"$OUT"; then
  ok "2s.2 …and the REPORT names the remedy — $(grep -E '^ +remedy ' <<<"$OUT" | head -1 | sed 's/^ *//' | cut -c1-96)"
else
  bad "2s.2 the startup_failure row does not name update-branch as its remedy"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# The report must NOT reproduce gh's canned guess, which was measured FALSE on
# the specimen head: all 72 workflow files at that ref parsed.
if ! grep -qiE 'likely (failed )?because of a workflow file' <<<"$OUT"; then
  ok "2s.3 …and it guesses NO cause — gh's canned 'likely a workflow file issue' string is absent, because GitHub exposes no reason field"
else
  bad "2s.3 the output reproduces gh's guessed cause"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ARM TWO — THE CONTROL, and the mutation that proves ARM ONE can lose. The same
# fixture with conclusion `failure`: a run that EXECUTED and simply carried no
# job of this name. That is a genuine NAME_NOT_IN_RUN, and it is precisely the
# row a substring test for `failure` would steal into STARTUP_FAILURE. Only the
# whole-token match keeps these two apart.
D2T="$(derive startup-failure-control)"
drop_victim_checkrun "$D2T"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "failure" else . end]}' \
  "$D2T/runs-$SHA.json" > "$D2T/.tmp" && mv "$D2T/.tmp" "$D2T/runs-$SHA.json"
OUT="$(run_census "$D2T")"; RC=$?
STARTUP_ARMS=$((STARTUP_ARMS + 1))
if [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT" && ! grep -q 'STARTUP_FAILURE' <<<"$OUT"; then
  ok "2s.4 ARM TWO (control) — conclusion \`failure\` stays NAME_NOT_IN_RUN; the new class did not become a catch-all, and a substring test for 'failure' would have lost this row"
else
  bad "2s.4 conclusion 'failure' must stay NAME_NOT_IN_RUN; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# …and the control's remedy is the OTHER remedy: the two classes are told apart
# by the report text, not only by the label.
if grep -qE '^ +remedy +.*rebase, or edit the spec' <<<"$OUT" && ! grep -q 'update-branch' <<<"$OUT"; then
  ok "2s.5 …and its remedy line is the OPPOSITE one (rebase/spec, never update-branch) — the two diagnoses are legible without opening a log"
else
  bad "2s.5 the control row does not carry the NAME_NOT_IN_RUN remedy"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ARM THREE — the class must not fire on a HEALTHY head. Same required-context
# set, same runs, the check run RESTORED and the conclusion still
# startup_failure: nothing renders absent, so nothing is reported. Without this
# arm, 2s.1 is satisfied by a census that reports every head.
D2U="$(derive startup-failure-healthy)"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "startup_failure" else . end]}' \
  "$D2U/runs-$SHA.json" > "$D2U/.tmp" && mv "$D2U/.tmp" "$D2U/runs-$SHA.json"
OUT="$(run_census "$D2U")"; RC=$?
STARTUP_ARMS=$((STARTUP_ARMS + 1))
if [ "$RC" = "0" ] && ! grep -q 'ABSENT' <<<"$OUT" && ! grep -q 'STARTUP_FAILURE' <<<"$OUT"; then
  ok "2s.6 ARM THREE (control) — a head whose required contexts all RENDER is silent even beside a startup_failure run; the class tracks absence, not conclusion"
else
  bad "2s.6 a healthy head must stay exit 0 and silent; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ZERO ARMS RUN IS "CANNOT READ", NEVER A CLEAN VERDICT. A `derive` that fails,
# a jq that writes nothing, a renamed victim — any of those would skip the block
# above and leave the section reporting nothing at all, which reads identically
# to a pass. The count is asserted so it cannot.
if [ "$STARTUP_ARMS" = "3" ]; then
  ok "2s.7 arms run: $STARTUP_ARMS of 3 — a silent section cannot masquerade as a clean one"
else
  bad "2s.7 CANNOT READ — $STARTUP_ARMS of 3 startup_failure arms actually ran"
fi

# …and it must not be reachable from a status the census has NOT ruled on: the
# named class is the `completed` arm alone, never a catch-all wearing a name.
D2D="$(derive unnamed-status)"
drop_victim_checkrun "$D2D"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "some_future_status" else . end]}' \
  "$D2D/runs-$SHA.json" > "$D2D/.tmp" && mv "$D2D/.tmp" "$D2D/runs-$SHA.json"
OUT="$(run_census "$D2D")"; RC=$?
if grep -qE '^ +class +UNCLASSIFIED\(status=some_future_status\)$' <<<"$OUT"; then
  ok "2.5 …and a status the census has never ruled on stays UNCLASSIFIED — the new name did not become a catch-all"
else
  bad "2.5 an unruled status was absorbed by a named class"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# A run whose job count cannot be read must NOT land in the calm class. Same
# ZOMBIED tuple as 1.3, one thing removed: the jobs feed.
D2E="$(derive jobs-unreadable)"
drop_victim_checkrun "$D2E"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "queued" else . end]}' \
  "$D2E/runs-$SHA.json" > "$D2E/.tmp" && mv "$D2E/.tmp" "$D2E/runs-$SHA.json"
rm -f "$D2E/jobs-$VICTIM_RUN.json"
OUT="$(run_census "$D2E")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +UNCLASSIFIED\(jobs-unreadable\)$' <<<"$OUT"; then
  ok "2.6 a queued run whose jobs feed cannot be read is UNCLASSIFIED(jobs-unreadable), never DISPATCHED_PENDING"
else
  bad "2.6 an unreadable jobs feed did not fail closed; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# The classes must be genuinely different verdicts on inputs that differ by ONE
# field, or the classifier is a label generator.
Z="$(run_census "$D1" | grep -E '^ +class ' | head -1)"
R="$(run_census "$D2" | grep -E '^ +class ' | head -1)"
N="$(run_census "$D3" | grep -E '^ +class ' | head -1)"
C="$(run_census "$D2C" | grep -E '^ +class ' | head -1)"
if [ "$(printf '%s\n%s\n%s\n%s\n' "$Z" "$R" "$N" "$C" | sort -u | grep -c .)" = "4" ]; then
  ok "2.3 the four classes are pairwise DISTINCT on inputs differing by one field:$(printf ' [%s]' "${Z//class/}" "${R//class/}" "${N//class/}" "${C//class/}" | tr -s ' ')"
else
  bad "2.3 two classes collapsed: [$Z] [$R] [$N] [$C]"
fi

# ═══ 2c. CANCELLED_CURRENT — the other class a `completed` run can hide inside ═
#
# THE SPECIMEN (task-faadd040f770153f). PR #16709, head ebc4fb514. Its ONLY
# pr-task-gate run, 35890853900 (pull_request, created 2026-09-23T16:44:38Z),
# concluded `cancelled` with ZERO jobs: a same-second run for the OLD head
# evicted it as the pending run of its concurrency group. GitHub's
# `status: completed` covers success, failure AND cancelled, so the census run
# 35892264098 filed it NAME_NOT_IN_RUN, remedy "NEVER re-dispatch". A
# re-dispatch — update-branch — is exactly what fixed it: the context rendered
# on the new head (check run 107438093928, success).
#
# FOUR ARMS OVER ONE CORPUS: the cancelled-and-current head is reported under
# its own class with a re-dispatch remedy; the same fixture with conclusion
# `success` is still NAME_NOT_IN_RUN with its original remedy; a cancelled OLDER
# run beside a newer current one stays invisible, and a disarm of the
# `sort_by(.created_at, .id) | last` selection proves that selection is what
# hides it; and a head whose context renders stays silent beside a cancelled run.
CANCEL_ARMS=0

# ARM ONE — completed + cancelled, newest, no rendered check run.
D2K="$(derive cancelled-current)"
drop_victim_checkrun "$D2K"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "cancelled" else . end]}' \
  "$D2K/runs-$SHA.json" > "$D2K/.tmp" && mv "$D2K/.tmp" "$D2K/runs-$SHA.json"
OUT="$(run_census "$D2K")"; RC=$?
CANCEL_ARMS=$((CANCEL_ARMS + 1))
if [ "$RC" = "1" ] && grep -qE '^ +class +CANCELLED_CURRENT$' <<<"$OUT" \
   && grep -qF "context \"$VICTIM\" renders nowhere" <<<"$OUT" && ! grep -q 'NAME_NOT_IN_RUN' <<<"$OUT"; then
  ok "2c.1 ARM ONE — a COMPLETED run with conclusion cancelled ⇒ CANCELLED_CURRENT (exit 1, \"$VICTIM\" named), not NAME_NOT_IN_RUN"
else
  bad "2c.1 expected class CANCELLED_CURRENT at exit 1 naming \"$VICTIM\"; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
if grep -qE '^ +remedy +re-dispatch .*update-branch' <<<"$OUT" && ! grep -q 'NEVER re-dispatch' <<<"$OUT"; then
  ok "2c.2 …and its remedy says RE-DISPATCH (update-branch) and not 'NEVER re-dispatch' — $(grep -E '^ +remedy ' <<<"$OUT" | head -1 | sed 's/^ *//' | cut -c1-96)"
else
  bad "2c.2 the cancelled row does not carry a re-dispatch remedy"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ARM TWO — THE CONTROL. Same fixture, conclusion `success`: the run executed
# and carried no job of this name. A genuine NAME_NOT_IN_RUN, original remedy.
D2L="$(derive cancelled-control-success)"
drop_victim_checkrun "$D2L"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "success" else . end]}' \
  "$D2L/runs-$SHA.json" > "$D2L/.tmp" && mv "$D2L/.tmp" "$D2L/runs-$SHA.json"
OUT="$(run_census "$D2L")"; RC=$?
CANCEL_ARMS=$((CANCEL_ARMS + 1))
if [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT" && ! grep -q 'CANCELLED_CURRENT' <<<"$OUT" \
   && grep -qE '^ +remedy +rebase, or edit the spec.*NEVER re-dispatch' <<<"$OUT"; then
  ok "2c.3 ARM TWO (control) — conclusion \`success\` stays NAME_NOT_IN_RUN with its original 'rebase, or edit the spec … NEVER re-dispatch' remedy"
else
  bad "2c.3 conclusion 'success' must stay NAME_NOT_IN_RUN with its original remedy; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ARM THREE — CANCELLED-BUT-SUPERSEDED IS INVISIBLE. The victim's producer has
# TWO runs on the head: the current one (completed success, created 22:00Z) and
# an OLDER evicted one (completed cancelled, created 21:00Z, a LOWER id). The
# older one is appended LAST in the array on purpose, so a selector that trusts
# array order would pick it; only `sort_by(.created_at, .id) | last` does not.
D2M="$(derive cancelled-superseded)"
drop_victim_checkrun "$D2M"
jq --arg p "$VICTIM_PATH" '
  {workflow_runs: ([.workflow_runs[] | if .path == $p then .conclusion = "success" else . end]
    + [.workflow_runs[] | select(.path == $p) | .id = (.id - 1) | .created_at = "2026-08-06T21:00:00Z" | .conclusion = "cancelled"])}' \
  "$D2M/runs-$SHA.json" > "$D2M/.tmp" && mv "$D2M/.tmp" "$D2M/runs-$SHA.json"
OUT="$(run_census "$D2M")"; RC=$?
CANCEL_ARMS=$((CANCEL_ARMS + 1))
if [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT" && ! grep -q 'CANCELLED_CURRENT' <<<"$OUT" \
   && grep -qE "^ +run +$VICTIM_RUN " <<<"$OUT"; then
  ok "2c.4 ARM THREE — a cancelled OLDER run beside a newer current one is never examined: NAME_NOT_IN_RUN off run $VICTIM_RUN, no CANCELLED_CURRENT"
else
  bad "2c.4 a superseded cancelled run reached the classifier; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# DISARM: drop the sort, keep `last`. The array-last row is the superseded
# cancelled one, so the census must now report it — proving it is the SELECTION,
# not the classifier, that keeps the superseded population out.
MUT2C="$TMP/mut2c"; mkdir -p "$MUT2C/scripts"
sed "s/jq -sc 'sort_by(.created_at, .id) | last \/\/ empty'/jq -sc 'last \/\/ empty'/" "$CENSUS" > "$MUT2C/scripts/absent-context-census.sh"
if cmp -s "$CENSUS" "$MUT2C/scripts/absent-context-census.sh"; then
  bad "2c.5 the selection disarm did not change the census (the sort_by line moved?)"
else
  OUT="$(env BARKPARK_CHECK_RUNS_LIB="$REPO_ROOT/scripts/lib/check-runs.sh" PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$MUT2C/scripts/absent-context-census.sh" --fixtures "$D2M" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" \
    --repo FRIKKern/barkpark 2>&1)"
  grep -qE '^ +class +CANCELLED_CURRENT$' <<<"$OUT" \
    && ok "2c.5 …and with sort_by removed the SAME fixture reads CANCELLED_CURRENT off the superseded run — 2c.4 is a check the selection can lose" \
    || { bad "2c.5 the disarmed selection still hid the superseded run — 2c.4 does not prove the sort is what excludes it"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2; }
fi

# ARM FOUR — the class tracks ABSENCE: the same cancelled run with the context
# RENDERED (e.g. from a sibling run) reports nothing.
D2N="$(derive cancelled-healthy)"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .conclusion = "cancelled" else . end]}' \
  "$D2N/runs-$SHA.json" > "$D2N/.tmp" && mv "$D2N/.tmp" "$D2N/runs-$SHA.json"
OUT="$(run_census "$D2N")"; RC=$?
CANCEL_ARMS=$((CANCEL_ARMS + 1))
if [ "$RC" = "0" ] && ! grep -q 'ABSENT' <<<"$OUT" && ! grep -q 'CANCELLED_CURRENT' <<<"$OUT"; then
  ok "2c.6 ARM FOUR (control) — a head whose contexts all RENDER is silent beside a cancelled run"
else
  bad "2c.6 a healthy head must stay exit 0 and silent; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# THE CONCLUSION IS READ BEFORE THE ATTEMPT, as for STARTUP_FAILURE: a cancelled
# RE-RUN rendered nothing because it was cancelled, not because a check run was
# deleted, and its remedy is the same re-dispatch.
D2O="$(derive cancelled-rerun)"
drop_victim_checkrun "$D2O"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then (.conclusion = "cancelled" | .run_attempt = 2) else . end]}' \
  "$D2O/runs-$SHA.json" > "$D2O/.tmp" && mv "$D2O/.tmp" "$D2O/runs-$SHA.json"
OUT="$(run_census "$D2O")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +CANCELLED_CURRENT$' <<<"$OUT" && ! grep -q 'RERUN_DELETED' <<<"$OUT"; then
  ok "2c.7 a cancelled attempt 2 is CANCELLED_CURRENT, not RERUN_DELETED — the conclusion is read before the attempt"
else
  bad "2c.7 a cancelled re-run should be CANCELLED_CURRENT; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

if [ "$CANCEL_ARMS" = "4" ]; then
  ok "2c.8 arms run: $CANCEL_ARMS of 4 — a silent section cannot masquerade as a clean one"
else
  bad "2c.8 CANNOT READ — $CANCEL_ARMS of 4 cancelled arms actually ran"
fi

# ═══ 3. MUTATION, DIRECTION TWO — a rendered PENDING check is NOT absent ═════
section "3. DIRECTION TWO: a rendered-but-unconcluded check run reports NOTHING"

# honest-gates D76 rules that a PENDING required check stays exit 0 in the merge
# path. This census is not that path and does not reverse it: its population is
# names that RENDER NOWHERE. Here the name renders — queued, conclusion null —
# and it must therefore be invisible to this instrument. If this probe ever goes
# red, the census has grown into the PENDING half and that is a different
# slice's territory.
D4="$(derive pending-rendered)"
jq --arg n "$VICTIM" '{check_runs: [.check_runs[] | if .name == $n then .status = "queued" | .conclusion = null else . end]}' \
  "$D4/checkruns-$SHA.json" > "$D4/.tmp" && mv "$D4/.tmp" "$D4/checkruns-$SHA.json"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "in_progress" else . end]}' \
  "$D4/runs-$SHA.json" > "$D4/.tmp" && mv "$D4/.tmp" "$D4/runs-$SHA.json"
OUT="$(run_census "$D4")"; RC=$?
if [ "$RC" = "0" ] && ! grep -q 'ABSENT' <<<"$OUT" && grep -q 'absent=0' <<<"$OUT"; then
  ok "3.1 a rendered check run with status=queued, conclusion=null is NOT reported ABSENT (exit 0, absent=0)"
else
  bad "3.1 a rendered pending check must not be reported absent; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# And the probe is not vacuous: remove that same check run, leave the producing
# run COMPLETED, and the identical fixture screams. Completed is load-bearing
# here — while the producing run is still working, a missing name is population
# 3 below, not an absence, and §3.4 pins that separately.
D4B="$(derive pending-deleted)"
drop_victim_checkrun "$D4B"
OUT="$(run_census "$D4B")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'ABSENT' <<<"$OUT"; then
  ok "3.2 …and REMOVING that check run beside a COMPLETED producing run flips the identical fixture to ABSENT — the probe can lose"
else
  bad "3.2 the pending probe is vacuous: removing the check run did not flip it (exit $RC)"
fi

# ═══ 3b. POPULATION THREE — the job GitHub has not created yet ═══════════════
section "3b. a needs:-gated job that does not exist YET is not an absence"

# THE FIXTURE THIS HARNESS NEVER HAD, and its absence is why the census ran red
# 71 times out of 71 between 2026-08-07 and 2026-08-24 while this suite passed
# on every one of those runs. §3.1 above pins a check run that IS RENDERED and
# unconcluded. It says nothing about a job that DOES NOT EXIST — and GitHub does
# not create a `needs:`-gated job, or any check run for it, until every one of
# its `needs:` has concluded. Every gate in this repo is a terminal aggregator,
# so this population is non-empty on every pull request for the whole first
# phase of its CI.
#
# The shape, captured from run 32766664303 (cloud.yml, PR #14040) at 19:11Z on
# 2026-08-24: the run is queued, jobs.total_count is 2, and the two jobs are the
# UPSTREAM ones — the gate itself is not in the list. Twenty minutes later the
# same run id reported total_count 5 with `Cloud gate` present. Nothing was
# fixed in between.
D4C="$(derive job-not-created-yet)"
drop_victim_checkrun "$D4C"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "queued" else . end]}' \
  "$D4C/runs-$SHA.json" > "$D4C/.tmp" && mv "$D4C/.tmp" "$D4C/runs-$SHA.json"
# Jobs DISPATCHED — and the victim's own job deliberately not among them.
jq -n --arg v "$VICTIM" '{total_count: 2, jobs: [
    {name: "Dispatch (changed-path sets)", status: "completed", conclusion: "success"},
    {name: "path-escape ratchet",          status: "queued",    conclusion: null}
  ]}' > "$D4C/jobs-$VICTIM_RUN.json"
OUT="$(run_census "$D4C")"; RC=$?
if [ "$RC" = "0" ] && grep -qE '^ +class +DISPATCHED_PENDING$' <<<"$OUT" && grep -q 'absent=0' <<<"$OUT"; then
  ok "3.3 a producing run still working, with the gate job NOT in its job list, is DISPATCHED_PENDING at exit 0 — not an absence"
else
  bad "3.3 a not-yet-created needs:-gated job must not be reported absent; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
if grep -qF "context \"$VICTIM\" has not been created yet" <<<"$OUT"; then
  ok "3.4 …and it is REPORTED, in the in-flight column, naming the context — routed, never suppressed"
else
  bad "3.4 the in-flight row does not name \"$VICTIM\""; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# THE MUTATION THAT PROVES 3.3 CAN LOSE. One field moves — the producing run
# finishes — and the very same missing name becomes a standing absence. Without
# this, 3.3 is satisfied by a census that stopped looking at heads entirely.
D4D="$(derive job-never-created)"
cp -R "$D4C/." "$D4D/"
jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "completed" else . end]}' \
  "$D4D/runs-$SHA.json" > "$D4D/.tmp" && mv "$D4D/.tmp" "$D4D/runs-$SHA.json"
OUT="$(run_census "$D4D")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT" && grep -qF "context \"$VICTIM\" renders nowhere" <<<"$OUT"; then
  ok "3.5 …and the SAME fixture with the producing run COMPLETED screams NAME_NOT_IN_RUN, naming it — 'still working' is the discriminator, not 'we stopped looking'"
else
  bad "3.5 completing the producing run did not flip 3.3 to a scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 3c. the conflicted head ═════════════════════════════════════════════════
section "3c. a CONFLICTING pull request is a merge conflict, not a missing context"

# GitHub cannot compute a merge commit for a conflicted pull request, so it runs
# no `pull_request` workflow at all and every required context goes missing at
# once. That is already reported — by the pull request's own UI and by
# `mergeable` — and this census exists for what NOTHING ELSE reports.
D4E="$(derive pr-conflicted)"
jq '[.[] | .mergeable = "CONFLICTING"]' "$D4E/prs.json" > "$D4E/.tmp" && mv "$D4E/.tmp" "$D4E/prs.json"
jq '{check_runs: []}' "$D4E/checkruns-$SHA.json" > "$D4E/.tmp" && mv "$D4E/.tmp" "$D4E/checkruns-$SHA.json"
jq '{workflow_runs: []}' "$D4E/runs-$SHA.json" > "$D4E/.tmp" && mv "$D4E/.tmp" "$D4E/runs-$SHA.json"
OUT="$(run_census "$D4E")"; RC=$?
if [ "$RC" = "0" ] && grep -qE '^ +class +PR_CONFLICTED$' <<<"$OUT" && grep -q 'absent=0' <<<"$OUT"; then
  ok "3.6 a CONFLICTING head with no runs and nothing rendered is PR_CONFLICTED at exit 0"
else
  bad "3.6 expected PR_CONFLICTED at exit 0; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# …and `mergeable` is doing the work, not the empty run list: flip that ONE
# field back and the identical fixture screams NO_RUN for every context.
D4F="$(derive pr-mergeable)"
cp -R "$D4E/." "$D4F/"
jq '[.[] | .mergeable = "MERGEABLE"]' "$D4F/prs.json" > "$D4F/.tmp" && mv "$D4F/.tmp" "$D4F/prs.json"
OUT="$(run_census "$D4F")"; RC=$?
if [ "$RC" = "1" ] && grep -qE '^ +class +NO_RUN$' <<<"$OUT"; then
  ok "3.7 …and flipping mergeable to MERGEABLE turns the identical fixture into a screaming NO_RUN — one field, whole verdict"
else
  bad "3.7 mergeable is not the discriminator: the MERGEABLE twin did not scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 4. the queue query, and the assertion that can lose ═════════════════════
section "4. the paginated queue query beats the default-page form — STRICTLY"

queue_pair() { # <fixture dir> -> "<paginated> <default>"
  local o p d
  o="$(run_census "$1")"
  # `--` before the pattern, and never a pattern that STARTS with a dash: the
  # first attempt here anchored on `--paginate)` and grep read it as an option,
  # which made both counts unreadable and printed `x` — the harness would have
  # reported its own parse failure as a queue with no gap.
  p="$(grep -oE -- 'paginate\): +[0-9]+' <<<"$o" | grep -oE '[0-9]+$')"
  d="$(grep -oE -- 'form that loses\): +[0-9]+' <<<"$o" | grep -oE '[0-9]+$')"
  echo "${p:-x} ${d:-x}"
}

# THE ACCEPTANCE IS A STRICT INEQUALITY, NEVER A PINNED PAIR. Four live samples
# in one night gave 0-vs-6, 0-vs-6, 1-vs-7 and 0-vs-7 — the pair is a property
# of the hour, the relation is the property of the query.
read -r QP QD <<<"$(queue_pair "$BASE")"
if [ "$QP" != "x" ] && [ "$QD" != "x" ] && [ "$QP" -gt "$QD" ]; then
  ok "4.1 paginated ($QP) > default page ($QD) — the strict inequality holds, and no pair is pinned"
else
  bad "4.1 expected paginated > default page; read paginated=$QP default=$QD"
fi

# THE ASSERTION ABOVE MUST BE ABLE TO LOSE. Hand the script a world where the
# default page happens to carry the whole queue and 4.1's comparison must fail —
# otherwise it is a `>` that has never been asked a hard question.
D5="$(derive queue-no-gap)"
cp "$BASE/queued-paginated.json" "$D5/queued-unpaginated.json"
read -r QP2 QD2 <<<"$(queue_pair "$D5")"
if [ "$QP2" = "$QD2" ]; then
  ok "4.2 …and on a fixture where the default page carries the whole queue the counts are EQUAL ($QP2 = $QD2), so 4.1's \`>\` is a question the harness can fail"
else
  bad "4.2 the no-gap fixture did not produce equal counts: paginated=$QP2 default=$QD2"
fi

# The undercount is reported in words, not left for a reader to subtract.
# Here-string, never `run_census … | grep -q`: under `set -o pipefail` a matching
# `grep -q` exits at once, the census upstream takes SIGPIPE, and the pipeline
# reports 141 — so a PRESENT line reads as absent. This probe failed exactly that
# way before the rewrite, which is the same trap required-checks-verify.sh
# documents at its own set-difference loop.
grep -q 'UNDERCOUNTING by 5 run(s)' <<<"$(run_census "$BASE")" \
  && ok "4.3 the gap is named in the report: 'the default-page form is UNDERCOUNTING by 5 run(s) right now'" \
  || bad "4.3 the undercount line is missing or wrong"

section "5. a queued run older than the threshold screams on its own"

# The fifteen-day pr-task-gate zombie sits on a branch that will never push
# again: no PR head carries it, so the ABSENT walk above can never see it. Only
# the repo-wide queue census can, which is why this exits non-zero WITHOUT any
# absent context.
D6="$(derive stale-queue)"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" | .run_attempt = 9 else . end]}' \
  "$D6/queued-paginated.json" > "$D6/.tmp" && mv "$D6/.tmp" "$D6/queued-paginated.json"
OUT="$(run_census "$D6")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'STALE (> 24h)' <<<"$OUT" && grep -q 'absent=0  stale-queued=1' <<<"$OUT"; then
  ok "5.1 a 15-day queued run FAILS the census with zero absent contexts: $(grep -o 'attempt 9 .*STALE.*' <<<"$OUT")"
else
  bad "5.1 expected exit 1 from the stale queue alone; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
OUT="$(run_census "$D6" --stale-queue-hours 100000)"; RC=$?
if [ "$RC" = "0" ]; then
  ok "5.2 …and raising --stale-queue-hours past its age clears it — the threshold is doing the work, not a hardcoded id"
else
  bad "5.2 the same fixture should pass under an enormous threshold; got $RC"
fi

# ═══ 5b. the two limbs are reported APART ════════════════════════════════════
section "5b. the queue limb states its own verdict, whatever the absence limb does"

# WHY THIS PROBE EXISTS. The two limbs used to share one sentence and one exit
# code, and the consequence was measured: seven undispatched runs on a real main
# commit sat unactioned for seventeen days while the absence limb over-reported
# on every one of the 71 runs this census had. The queue finding was correct the
# whole time and nobody could see it. A reader grepping for the queue verdict
# must get an answer the absence limb cannot dilute or suppress.
QUEUE_LINE='VERDICT  queue limb'
ABSENCE_LINE='VERDICT  absence limb'

# Both limbs firing at once — the hard case, and the one the fused report lost.
D10="$(derive both-limbs)"
drop_victim_checkrun "$D10"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" | .run_attempt = 9 else . end]}' \
  "$D10/queued-paginated.json" > "$D10/.tmp" && mv "$D10/.tmp" "$D10/queued-paginated.json"
OUT="$(run_census "$D10")"; RC=$?
if [ "$RC" = "1" ] \
   && grep -qF "$QUEUE_LINE   : SCREAM" <<<"$OUT" \
   && grep -qF "$ABSENCE_LINE : SCREAM" <<<"$OUT"; then
  ok "5.3 with BOTH limbs firing, each states its own SCREAM on its own line — neither is folded into the other"
else
  bad "5.3 both limbs firing did not produce two separate verdict lines; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# THE ONE THAT MATTERS: a screaming absence limb must not make the queue limb
# report anything but the truth about the queue.
D11="$(derive absence-only)"
drop_victim_checkrun "$D11"
OUT="$(run_census "$D11")"; RC=$?
if [ "$RC" = "1" ] \
   && grep -qF "$ABSENCE_LINE : SCREAM" <<<"$OUT" \
   && grep -qF "$QUEUE_LINE   : clean" <<<"$OUT"; then
  ok "5.4 …and a screaming ABSENCE limb still lets the queue limb report CLEAN — the limbs cannot contaminate each other"
else
  bad "5.4 the queue limb did not report clean beside a screaming absence limb; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# And the mirror, which is the seventeen-day case exactly: a clean absence limb
# beside a screaming queue.
OUT="$(run_census "$D6")"; RC=$?
if [ "$RC" = "1" ] \
   && grep -qF "$QUEUE_LINE   : SCREAM" <<<"$OUT" \
   && grep -qF "$ABSENCE_LINE : clean" <<<"$OUT"; then
  ok "5.5 …and a queue-only finding is stated as a queue-only finding, with the absence limb explicitly CLEAN"
else
  bad "5.5 the queue-only fixture did not separate the limbs; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# The verdict lines must be able to say `clean` — otherwise 5.4 and 5.5 are
# satisfied by a report that prints SCREAM unconditionally.
OUT="$(run_census "$BASE")"; RC=$?
if [ "$RC" = "0" ] \
   && grep -qF "$QUEUE_LINE   : clean" <<<"$OUT" \
   && grep -qF "$ABSENCE_LINE : clean" <<<"$OUT"; then
  ok "5.6 …and on the clean base fixture BOTH lines read clean — the word SCREAM is earned, not printed"
else
  bad "5.6 the base fixture did not report both limbs clean; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 5c. ORPHANED is a notice, and only when it is PROVED — 4 directions ═════
section "5c. an undispatchable orphan is a NOTICE; every unreadable answer keeps the SCREAM"

# THE POPULATION THIS EXISTS FOR, measured 2026-09-01: eight queued run records
# untouched for 24 days, jobs.total_count 0, heads long superseded. `gh run
# cancel` answers "completed"; the REST cancel answers "has NOT BEEN QUEUED
# YET" while status reads queued. No state transition exists, so a verdict that
# screams about them is a verdict about the weather — and this census was 93
# runs red without one green on exactly that. The downgrade must be EARNED:
# liveness readable, job count readable, head provably dead. Anything less
# keeps today's scream.

# (a) the full orphan proof -> NOTICE, exit 0, counted apart.
D5C="$(derive orphan-proved)"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" | .updated_at = "2026-07-23T07:38:15Z" else . end]}' \
  "$D5C/queued-paginated.json" > "$D5C/.tmp" && mv "$D5C/.tmp" "$D5C/queued-paginated.json"
jq -n '{total_count: 0, jobs: []}' > "$D5C/jobs-910007.json"
jq -n '{sha: "1234512345123451234512345123451234512345"}' > "$D5C/main-head.json"
OUT="$(run_census "$D5C")"; RC=$?
if [ "$RC" = "0" ] \
   && grep -q 'ORPHANED (never dispatched' <<<"$OUT" \
   && grep -q 'orphaned=1' <<<"$OUT" \
   && grep -q 'stale-queued=0' <<<"$OUT" \
   && grep -qF 'NOTICE   queue limb' <<<"$OUT"; then
  ok "5c.1 a PROVED orphan (dead head + jobs 0 + liveness readable) is a NOTICE at exit 0, counted apart from stale-queued"
else
  bad "5c.1 expected exit 0 with orphaned=1/stale-queued=0; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (b) the SAME run on a LIVE head keeps screaming, with the re-run remedy named.
D5D="$(derive orphan-live-head)"
jq --arg sha "$SHA" '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" | .head_sha = $sha else . end]}' \
  "$D5D/queued-paginated.json" > "$D5D/.tmp" && mv "$D5D/.tmp" "$D5D/queued-paginated.json"
jq -n '{total_count: 0, jobs: []}' > "$D5D/jobs-910007.json"
jq -n '{sha: "1234512345123451234512345123451234512345"}' > "$D5D/main-head.json"
OUT="$(run_census "$D5D")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'LIVE HEAD' <<<"$OUT" && grep -q 'stale-queued=1' <<<"$OUT"; then
  ok "5c.2 the identical tuple on a LIVE PR head stays a SCREAM naming the re-run remedy — head liveness is the verdict key"
else
  bad "5c.2 a live-head stale run must keep screaming; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (c) dead head but DISPATCHED (jobs > 0): cancellable, so still a SCREAM.
D5E="$(derive orphan-dispatched)"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" else . end]}' \
  "$D5E/queued-paginated.json" > "$D5E/.tmp" && mv "$D5E/.tmp" "$D5E/queued-paginated.json"
jq -n '{total_count: 2, jobs: [{}, {}]}' > "$D5E/jobs-910007.json"
jq -n '{sha: "1234512345123451234512345123451234512345"}' > "$D5E/main-head.json"
OUT="$(run_census "$D5E")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'DISPATCHED — remedy: gh run cancel' <<<"$OUT" && grep -q 'stale-queued=1' <<<"$OUT"; then
  ok "5c.3 dead head but jobs DISPATCHED stays a SCREAM naming the cancel remedy — cancellable is actionable on ANY head"
else
  bad "5c.3 a dispatched stale run must keep screaming; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (d) FAIL CLOSED: the orphan tuple WITHOUT main-head.json (liveness unreadable)
# keeps today's scream — the downgrade never fires on missing data. This is
# also the arm that proves 5.1/5.5 above were not weakened: the pre-existing
# stale fixtures have no main-head.json and must behave exactly as before.
D5F="$(derive orphan-blind)"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" else . end]}' \
  "$D5F/queued-paginated.json" > "$D5F/.tmp" && mv "$D5F/.tmp" "$D5F/queued-paginated.json"
jq -n '{total_count: 0, jobs: []}' > "$D5F/jobs-910007.json"
OUT="$(run_census "$D5F")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'stale-queued=1' <<<"$OUT" && ! grep -q 'ORPHANED' <<<"$OUT"; then
  ok "5c.4 the SAME orphan tuple with liveness UNREADABLE keeps the SCREAM — the downgrade is earned, never defaulted"
else
  bad "5c.4 unreadable liveness must fail closed to the scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (e) the boundary case, decided: a stale run on the CURRENT head of a DORMANT
# open PR (no activity in --dormant-pr-days) is a NOTICE — the re-run remedy
# exists in principle and nobody is coming to apply it (#11766 is the live
# specimen: owner-held since Aug 17, 300+ commits behind). Same tuple as 5c.2
# except the PR's OWN updated_at; that one field is the whole verdict flip,
# which is the point — dormancy is read off the PR, never off the run.
D5G="$(derive orphan-dormant-pr)"
jq --arg sha "$SHA" '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" | .head_sha = $sha else . end]}' \
  "$D5G/queued-paginated.json" > "$D5G/.tmp" && mv "$D5G/.tmp" "$D5G/queued-paginated.json"
jq --arg sha "$SHA" -n '[{number: 9887, headRefOid: $sha, updatedAt: "2026-07-01T00:00:00Z"}]' > "$D5G/prs.json"
jq -n '{total_count: 0, jobs: []}' > "$D5G/jobs-910007.json"
jq -n '{sha: "1234512345123451234512345123451234512345"}' > "$D5G/main-head.json"
OUT="$(run_census "$D5G")"; RC=$?
if [ "$RC" = "0" ] && grep -q 'DORMANT PR HEAD' <<<"$OUT" && grep -q 'orphaned=1' <<<"$OUT"; then
  ok "5c.5 the 5c.2 tuple on a DORMANT open PR flips to a NOTICE — dormancy is read off the PR's own updated_at"
else
  bad "5c.5 a dormant-PR stale run must be a NOTICE; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi
# …and the flip is the THRESHOLD's doing, not the fixture's: widen the window
# past the PR's age and the identical fixture screams again.
OUT="$(run_census "$D5G" --dormant-pr-days 100000)"; RC=$?
if [ "$RC" = "1" ] && grep -q 'LIVE HEAD' <<<"$OUT"; then
  ok "5c.6 …and raising --dormant-pr-days past the PR's age restores the SCREAM — the knob does the work"
else
  bad "5c.6 an enormous dormancy window must restore the live-head scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 5d. THE PHANTOM SLICE — the depth number, not a verdict ═════════════════
section "5d. a queued run GitHub will not dequeue is sliced out of the DEPTH, and moves no verdict"

# THE POPULATION, measured 2026-09-03 08:03Z (task-82059e31bcccdbd7): eight
# queued run records, seven created 2026-08-07T09:08:43Z and one 2026-08-19T05:23:37Z,
# the seven answering 409 "has not been queued yet" to both cancel paths (this
# report classifies those ORPHANED; the eighth, compose-smoke run 32219250070,
# read DISPATCHED and kept its SCREAM until 2026-09-03, when the cancel that
# verdict named was tried and refused — it is the never-started shape §5e
# covers). At
# 08:03Z the queue feed returned 8 rows and all 8 were phantoms; the same report
# run at 16:11Z read 31 rows of which 8 were. The constant is +8; the share it
# corrupts is whatever the hour makes it. These probes prove the slice is real,
# that the THRESHOLD produces it rather than a date literal, and that it changes
# no classification.

phantom_pair() { # <output> -> "<phantom> <depth>"
  local ph de
  ph="$(grep -oE -- 'ago\): +[0-9]+' <<<"$1" | grep -oE '[0-9]+$')"
  de="$(grep -oE -- 'depth to quote: +[0-9]+' <<<"$1" | grep -oE '[0-9]+$')"
  echo "${ph:-x} ${de:-x}"
}

# The base fixture's seven queued rows are all hours old against the pinned NOW,
# so the slice must be EMPTY there — a counter that is never zero is a constant.
read -r PH0 DE0 <<<"$(phantom_pair "$(run_census "$BASE")")"
if [ "$PH0" = "0" ] && [ "$DE0" = "7" ]; then
  ok "5d.1 on the base fixture the phantom slice is 0 and the depth is the full 7 — the slice is earned, not printed"
else
  bad "5d.1 expected phantom=0 depth=7; read phantom=$PH0 depth=$DE0"
fi

# ONE synthetic 30-day-old queued row — the live specimen's shape (created
# 2026-07-08, i.e. 30 days before the pinned NOW of 2026-08-07T00:00:00Z).
D5H="$(derive phantom-30d)"
jq '{workflow_runs: (.workflow_runs + [{id: 910030, path: ".github/workflows/compose-smoke.yml", status: "queued", run_attempt: 1, created_at: "2026-07-08T00:00:00Z", updated_at: "2026-07-08T00:00:00Z", head_sha: "beefbeefbeefbeefbeefbeefbeefbeefbeefbeef"}])}'   "$D5H/queued-paginated.json" > "$D5H/.tmp" && mv "$D5H/.tmp" "$D5H/queued-paginated.json"
OUT="$(run_census "$D5H")"; RC=$?
read -r PH1 DE1 <<<"$(phantom_pair "$OUT")"
if [ "$PH1" = "1" ] && [ "$DE1" = "7" ] && grep -q 'phantom-queued=1' <<<"$OUT"; then
  ok "5d.2 a 30-day-old queued row is sliced out: the feed reports 8, the phantom slice 1, the DEPTH still 7"
else
  bad "5d.2 expected phantom=1 depth=7 and phantom-queued=1 in SUMMARY; read phantom=$PH1 depth=$DE1"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# THE THRESHOLD DOES THE WORK, not the row's id and not a date literal. The
# identical fixture under a threshold wider than the row's age must put it back
# in the depth — the same shape as 5.2 for --stale-queue-hours.
read -r PH2 DE2 <<<"$(phantom_pair "$(run_census "$D5H" --phantom-queue-hours 100000)")"
if [ "$PH2" = "0" ] && [ "$DE2" = "8" ]; then
  ok "5d.3 …and raising --phantom-queue-hours past its age returns it to the depth (phantom 0, depth 8) — the knob does the work"
else
  bad "5d.3 the identical fixture under a 100000h threshold should read phantom=0 depth=8; read phantom=$PH2 depth=$DE2"
fi

# DIRECTION: AN UNREADABLE created_at IS NOT A PHANTOM. `age_exceeds` answers
# TRUE on a date it cannot parse, which is right for the ZOMBIED guard and
# exactly wrong here — it would quietly REMOVE the row from the depth. A row
# whose date nobody can read stays counted.
D5I="$(derive phantom-unparseable)"
jq '{workflow_runs: (.workflow_runs + [{id: 910031, path: ".github/workflows/compose-smoke.yml", status: "queued", run_attempt: 1, created_at: "not-a-timestamp", head_sha: "beefbeefbeefbeefbeefbeefbeefbeefbeefbeef"}])}' \
  "$D5I/queued-paginated.json" > "$D5I/.tmp" && mv "$D5I/.tmp" "$D5I/queued-paginated.json"
read -r PH3 DE3 <<<"$(phantom_pair "$(run_census "$D5I")")"
if [ "$PH3" = "0" ] && [ "$DE3" = "8" ]; then
  ok "5d.4 a queued row with an UNPARSEABLE created_at stays in the depth (phantom 0, depth 8) — the slice never guesses a row away"
else
  bad "5d.4 an unparseable created_at was counted as a phantom (phantom=$PH3 depth=$DE3) — the depth can now be made quieter by a broken date"
fi

# AND IT MOVES NO VERDICT. The 5c.1 orphan tuple is a proved ORPHAN at exit 0
# both before and after this change; the slice is arithmetic on the depth line
# and nothing else. Run the same fixture and read the classification, not the
# count.
OUT="$(run_census "$D5C")"; RC=$?
if [ "$RC" = "0" ] && grep -q 'ORPHANED (never dispatched' <<<"$OUT" && grep -q 'stale-queued=0' <<<"$OUT"; then
  ok "5d.5 …and the 5c.1 orphan tuple keeps its ORPHANED classification and exit 0 — the slice changes the DEPTH, never a verdict"
else
  bad "5d.5 the phantom slice moved a verdict: the 5c.1 orphan tuple now exits $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 5e. THE THIRD PHANTOM SHAPE — job rows that never started ══════════════
section "5e. a queued run with job rows that NEVER started is a phantom, not a cancel remedy"

# THE SPECIMEN, measured 2026-09-03 by lead-gates-3 on run 33786896365 of
# absent-context-census.yml (main), which exited 1 printing `SUMMARY absent=3
# stale-queued=1 unknown=0 in-flight=18 orphaned=7 phantom-queued=8`: the single
# stale-queued row was compose-smoke 32219250070, created 2026-08-19T05:23:37Z
# (370 h old), status queued, jobs feed total_count 1 — one job "Dispatch
# (compose-smoke paths)", status queued, conclusion null, completed_at null.
# total_count > 0 bought it the DISPATCHED verdict and `gh run cancel` as the
# named remedy; the cancel answered "Cannot cancel a workflow run that is
# completed" on a run still listing as queued. Non-empty job list, nothing ever
# started, no remedy — the phantom shape, wearing a job row.

# (a) the shape itself: 30 days old, dead head, ONE job that never left the
# queue -> PHANTOM notice, exit 0, and NOT counted as stale-queued.
D5J="$(derive phantom-never-started)"
jq '{workflow_runs: [.workflow_runs[] | if .id == 910007 then .created_at = "2026-07-23T07:38:15Z" else . end]}' \
  "$D5J/queued-paginated.json" > "$D5J/.tmp" && mv "$D5J/.tmp" "$D5J/queued-paginated.json"
jq -n '{total_count: 1, jobs: [{name: "Dispatch (compose-smoke paths)", status: "queued", conclusion: null, completed_at: null}]}' > "$D5J/jobs-910007.json"
jq -n '{sha: "1234512345123451234512345123451234512345"}' > "$D5J/main-head.json"
OUT="$(run_census "$D5J")"; RC=$?
if [ "$RC" = "0" ] \
   && grep -q 'NONE ever started' <<<"$OUT" \
   && grep -q 'stale-queued=0' <<<"$OUT" \
   && ! grep -q 'remedy: gh run cancel' <<<"$OUT" \
   && grep -qF 'NOTICE   queue limb' <<<"$OUT"; then
  ok "5e.1 a stale queued run whose only job never started is a PHANTOM notice at exit 0 — the cancel remedy it used to name does not exist"
else
  bad "5e.1 expected exit 0, no cancel remedy, stale-queued=0; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (b) ONE FIELD is the whole flip: the identical fixture with that job
# in_progress is a genuinely dispatched run holding a runner slot, and it keeps
# the SCREAM and the cancel remedy. This is the arm that stops the slice from
# swallowing the class it was carved out of.
D5K="$(derive phantom-started-job)"
cp "$D5J/queued-paginated.json" "$D5K/queued-paginated.json"
cp "$D5J/main-head.json" "$D5K/main-head.json"
jq -n '{total_count: 1, jobs: [{name: "Dispatch (compose-smoke paths)", status: "in_progress", conclusion: null, completed_at: null}]}' > "$D5K/jobs-910007.json"
OUT="$(run_census "$D5K")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'DISPATCHED — remedy: gh run cancel' <<<"$OUT" && grep -q 'stale-queued=1' <<<"$OUT"; then
  ok "5e.2 …and with that ONE job in_progress instead of queued the same run keeps its SCREAM and its cancel remedy"
else
  bad "5e.2 a run with a started job must keep the DISPATCHED scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (c) THE AGE THRESHOLD DISCRIMINATES, not the job list alone. The 5e.1 fixture
# under a phantom window wider than the row's age is no longer a phantom, so the
# DISPATCHED verdict comes back — the same knob probe as 5d.3, aimed at a
# verdict instead of at the depth number.
OUT="$(run_census "$D5J" --phantom-queue-hours 100000)"; RC=$?
if [ "$RC" = "1" ] && grep -q 'DISPATCHED — remedy: gh run cancel' <<<"$OUT" && grep -q 'stale-queued=1' <<<"$OUT"; then
  ok "5e.3 …and raising --phantom-queue-hours past its age restores the DISPATCHED scream — the age bound is load-bearing, not decoration"
else
  bad "5e.3 a 100000h phantom window must restore the scream on the 5e.1 fixture; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# (d) FAIL CLOSED on an unreadable job list. 5c.3's fixture is `[{}, {}]` — job
# objects with no `status` at all. "No started job" must not be inferred from
# fields nobody read, so that shape keeps the DISPATCHED scream, which is also
# why 5c.3 is still green above. Same direction as 5c.4.
D5L="$(derive phantom-status-unreadable)"
cp "$D5J/queued-paginated.json" "$D5L/queued-paginated.json"
cp "$D5J/main-head.json" "$D5L/main-head.json"
jq -n '{total_count: 2, jobs: [{}, {}]}' > "$D5L/jobs-910007.json"
OUT="$(run_census "$D5L")"; RC=$?
if [ "$RC" = "1" ] && grep -q 'DISPATCHED — remedy: gh run cancel' <<<"$OUT" && ! grep -q 'NONE ever started' <<<"$OUT"; then
  ok "5e.4 a job list with no readable statuses keeps the SCREAM — never-started is PROVED off statuses, never assumed from silence"
else
  bad "5e.4 an unreadable job-status list must fail closed to the scream; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 6. it fails CLOSED — an unreadable feed is never a clean bill of health ══
section "6. an unreadable feed is UNKNOWN (exit 2), never a silent pass"

D7="$(derive unreadable-checkruns)"
rm -f "$D7/checkruns-$SHA.json"
OUT="$(run_census "$D7")"; RC=$?
if [ "$RC" = "2" ] && grep -q 'UNKNOWN' <<<"$OUT"; then
  ok "6.1 a missing check-run feed exits 2 and says UNKNOWN — the head is NOT certified clean"
else
  bad "6.1 expected exit 2 + UNKNOWN on an unreadable check-run feed; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

D8="$(derive empty-spec)"
jq '.protection.required_status_checks.checks = []' "$SPEC" > "$D8/spec.json"
OUT="$(env PATH="$NOGH:/usr/bin:/bin" bash "$CENSUS" --fixtures "$D8" --now "$NOW" \
        --spec "$D8/spec.json" --workflows "$WORKFLOWS" --repo FRIKKern/barkpark 2>&1)"; RC=$?
if [ "$RC" = "2" ]; then
  ok "6.2 a spec with ZERO required contexts exits 2 — 'nothing absent' out of an empty required set is a broken input, not health"
else
  bad "6.2 an empty required set should exit 2; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

D9="$(derive unmapped-context)"
drop_victim_checkrun "$D9"
OUT="$(env PATH="$NOGH:/usr/bin:/bin" bash "$CENSUS" --fixtures "$D9" --now "$NOW" \
        --spec "$SPEC" --workflows "$TMP/nogh" --repo FRIKKern/barkpark 2>&1)"; RC=$?
if [ "$RC" = "2" ] && grep -q 'maps to no single workflow job name' <<<"$OUT"; then
  ok "6.3 an absent context that maps to no workflow is UNKNOWN, not a guessed class"
else
  bad "6.3 expected exit 2 on an unmappable absent context; got $RC"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# ═══ 6b. THE LIVE CHECK-RUN READ IS PAGED, AND PROVES ITS OWN COMPLETENESS ═══
#
# Every probe above runs in --fixtures mode with `gh` off PATH, so the LIVE arm
# — the one that runs in production every 30 minutes — had no test at all. It
# used to read `?per_page=100` through gh_api's `--paginate`, which walks pages
# but has NO notion of "did I get everything": a page that fails mid-walk and a
# feed that genuinely ended are the same short answer.
#
# WHY THAT MATTERS HERE AND NOT SOMEWHERE ELSE. This census's whole population
# is "required contexts that render NOWHERE on this head". A name it cannot see
# is a name that renders nowhere as far as it can tell, so truncation does not
# make it quieter — it makes it CONFIDENTLY WRONG in the loud direction, and a
# false ABSENT is the shape that routes a genuinely-rendered required context to
# "expected" forever.
#
# BOTH DIRECTIONS, one variable. The two fixtures below differ in exactly one
# byte-range: `total_count`. Same rows, same names, same everything else.
section "6b. the LIVE check-run read refuses a set it cannot vouch for"

LIVEBIN="$TMP/livebin"; mkdir -p "$LIVEBIN"
LIVEFX="$TMP/livefx"; mkdir -p "$LIVEFX"

# A fake `gh` that is PAGE-AWARE — the point of the exercise. Page 1 comes from
# check-runs.json; page N from check-runs-pN.json, and an ABSENT page file is an
# EMPTY page, which is precisely what the API hands back past the end of a feed
# whose total_count was a lie (or whose rows moved mid-walk).
cat >"$LIVEBIN/gh" <<'FAKEGH'
#!/usr/bin/env bash
set -uo pipefail
[ "${1:-}" = "api" ] || { echo "fake gh: only \`gh api\` is emulated: $*" >&2; exit 1; }
path="$2"; shift 2
filter=""
while [ $# -gt 0 ]; do
  case "$1" in --jq) filter="${2:-}"; shift 2 ;; *) shift ;; esac
done
tmpf="$(mktemp)"
case "$path" in
  */check-runs*)
    # `per_page=100` CONTAINS `page=`, so the page number must be taken off a
    # `?`/`&` boundary. A `*page=` glob here reads the PER-PAGE value as the
    # page number, serves an empty page for every request, and every clause
    # below then passes or fails for a reason that has nothing to do with the
    # reader under test.
    page=1
    case "$path" in *[?\&]page=*) page="${path##*[?&]page=}"; page="${page%%&*}" ;; esac
    case "$page" in *[!0-9]*|'') page=1 ;; esac
    if [ "$page" = "1" ]; then
      cat "$LIVE_FIXTURE_DIR/check-runs.json" > "$tmpf"
    elif [ -f "$LIVE_FIXTURE_DIR/check-runs-p$page.json" ]; then
      cat "$LIVE_FIXTURE_DIR/check-runs-p$page.json" > "$tmpf"
    else
      printf '{"total_count":0,"check_runs":[]}' > "$tmpf"
    fi ;;
  *actions/runs\?head_sha=*|*actions/runs\?status=queued*|*/actions/runs)
    printf '{"total_count":0,"workflow_runs":[]}' > "$tmpf" ;;
  *) echo "fake gh: unrouted path: $path" >&2; rm -f "$tmpf"; exit 1 ;;
esac
# COMPACT + raw, because that is what `gh api --jq` emits. A pretty-printer
# here would be a fake that differs from the real client in a way the reader
# under test can see.
if [ -n "$filter" ]; then jq -rc "$filter" <"$tmpf"; else cat "$tmpf"; fi
rm -f "$tmpf"
FAKEGH
chmod +x "$LIVEBIN/gh"

# The rows are the REAL required contexts out of the committed spec, so a clean
# verdict here means the same thing it means in production.
jq -n --slurpfile spec "$SPEC" '
  [$spec[0].protection.required_status_checks.checks[].context]
  | {total_count: length,
     check_runs: (to_entries | map({name: .value, status: "completed", conclusion: "success",
                                    started_at: "2026-08-06T00:00:00Z", app: {id: 15368}}))}' \
  > "$LIVEFX/check-runs.json"
# The truncated twin: identical rows, a total_count the page cannot account for.
jq '.total_count = 122' "$LIVEFX/check-runs.json" > "$LIVEFX/check-runs-truncated.json"

run_live() { # <check-runs.json to serve>
  local dir="$TMP/livefx-run"
  rm -rf "$dir"; mkdir -p "$dir"
  cp "$1" "$dir/check-runs.json"
  env PATH="$LIVEBIN:/usr/bin:/bin:/usr/sbin:/sbin" LIVE_FIXTURE_DIR="$dir" \
    bash "$CENSUS" --sha "$SHA" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" \
      --repo FRIKKern/barkpark
}

# 6b.0 THE FIXTURE ASSERTS ITSELF. A fake gh nobody reached would let every
# clause below pass over a census that never made a live call.
LIVE_N="$(jq -r '.check_runs | length' "$LIVEFX/check-runs.json")"
if [ "$LIVE_N" -ge 1 ] && [ "$LIVE_N" = "$(jq -r '.total_count' "$LIVEFX/check-runs.json")" ]; then
  ok "6b.0 the live fixture is real: $LIVE_N required contexts, total_count agrees"
else
  bad "6b.0 the live fixture is not usable (rows=$LIVE_N)"
fi

# 6b.1 DIRECTION ONE — the complete feed. total_count == rows, so the read is
# vouched for and the census renders its ordinary verdict.
OUT_OK="$(run_live "$LIVEFX/check-runs.json" 2>"$TMP/live-ok.err")"; RC_OK=$?
if [ "$RC_OK" = "0" ] && grep -q 'heads examined: 1' <<<"$OUT_OK" \
   && ! grep -q 'NOT certified clean' "$TMP/live-ok.err"; then
  ok "6b.1 a COMPLETE live feed (total_count == rows) censuses normally — exit 0, one head examined"
else
  bad "6b.1 expected exit 0 on a complete live feed; got $RC_OK"
  sed 's/^/       /' "$TMP/live-ok.err" >&2
fi

# 6b.2 DIRECTION TWO — one byte-range different. The feed says 122 runs exist
# and page two adds none, so the set cannot be vouched for. It must REFUSE.
OUT_TR="$(run_live "$LIVEFX/check-runs-truncated.json" 2>"$TMP/live-tr.err")"; RC_TR=$?
if [ "$RC_TR" = "2" ] && grep -q 'NOT certified clean' "$TMP/live-tr.err"; then
  ok "6b.2 …and the SAME rows with an unaccountable total_count exit 2 with a distinct refusal, never a short list"
else
  bad "6b.2 expected exit 2 + a refusal on a truncated live feed; got $RC_TR"
  sed 's/^/       /' "$TMP/live-tr.err" >&2
fi

# 6b.3 THE REFUSAL NAMES THE MECHANISM. "could not read" is not enough — a
# reader that says the feed was unreachable when it was merely INCOMPLETE sends
# the fleet to look at credentials.
if grep -qE '[0-9]+ of 122' "$TMP/live-tr.err" && grep -qi 'refus' "$TMP/live-tr.err"; then
  ok "6b.3 …and the refusal states BOTH what it read and what the feed claimed (N of 122), so the reader is not blamed for a network fault"
else
  bad "6b.3 the truncation refusal does not name total_count"
  sed 's/^/       /' "$TMP/live-tr.err" >&2
fi

# 6b.4 A TRUNCATED READ EMITS NO VERDICT ON STDOUT. This is the clause that
# makes the other three mean something: the failure mode being abolished is a
# short list that READS like a census, so the refusal must leave nothing on
# stdout a consumer could mistake for one.
if ! grep -qE 'renders nowhere on this head|ABSENT' <<<"$OUT_TR"; then
  ok "6b.4 …and stdout carries NO absence verdict for the head it refused (the refusal is on stderr, where it cannot be parsed as a result)"
else
  bad "6b.4 the refused head still produced an absence verdict on stdout"
  printf '%s\n' "$OUT_TR" | sed 's/^/       /' >&2
fi

# ═══ 7. the workflow shape ═══════════════════════════════════════════════════
section "7. the workflow keeps its schedule, never triggers on a pull request, and has a static job name"

# THE SHAPE IS LOAD-BEARING, TWICE OVER. A `pull_request` trigger would put this
# workflow's names into the required-check generator's sample; a templated job
# name is refused outright by the blocking spec gate. And a schedule is the only
# trigger that can observe a queue on a branch that will never push again.
shape_report() { # <yml file> -> lines of findings, empty when the shape is right
  local f="$1"
  # Workflow-level trigger block only: everything from the trigger key to the
  # next top-level key. A `pull_request` mentioned in a comment or in an `if:`
  # is not a trigger and must not be matched.
  #
  # THE KEY IS `on:`, `"on":` OR `'on':` — all three the same key to GitHub.
  # YAML 1.1 resolves a bare `on` to the BOOLEAN true, so yamllint's `truthy`
  # rule pushes authors to quote it, and a `/^on:/` byte anchor reads a quoted
  # workflow as having NO trigger block at all: this shape check would then
  # print ok over an empty string — a green earned over nothing, which is the
  # exact defect this harness exists to catch. Same anchor, same three
  # spellings, as scripts/required-checks-generate.sh build_workflow_index.
  local trig
  trig="$(awk '/^("on"|\047on\047|on)[ \t]*:/ {inon=1; next} /^[A-Za-z"\047]/ {inon=0} inon {print}' "$f" | sed 's/#.*//')"
  grep -qE '^[[:space:]]+schedule:' <<<"$trig" || echo "NO SCHEDULE TRIGGER"
  grep -qE '^[[:space:]]+pull_request(_target)?:' <<<"$trig" && echo "PULL_REQUEST TRIGGER"
  # Job names, comments stripped.
  local names
  names="$(sed 's/#.*//' "$f" | grep -E '^[[:space:]]+name:[[:space:]]*\S' || true)"
  [ -n "$names" ] || echo "NO JOB NAME"
  grep -qF '${{' <<<"$names" && echo "TEMPLATED JOB NAME"
  true
}

SHAPE="$(shape_report "$WF")"
if [ -z "$SHAPE" ]; then
  ok "7.1 $(basename "$WF"): schedule trigger present, no pull_request trigger, job name is a static literal"
else
  bad "7.1 workflow shape is wrong: $(tr '\n' ';' <<<"$SHAPE")"
fi
# The census job's own name, read inside its job block — the file also carries
# a cadence job (§7b), declared first, so "the first name:" is not this one.
JOBNAME="$(awk '/^  absent-context-census:/ {inj=1; next} /^  [A-Za-z0-9_-]+:[ \t]*$/ {inj=0} inj' "$WF" | sed 's/#.*//' | grep -E '^    name:[[:space:]]*\S' | head -1 | sed 's/^[[:space:]]*name:[[:space:]]*//')"
ok "7.2 the literal job name is: $JOBNAME"

# The shape checker must be able to fail, in each direction independently.
CANARY="$TMP/canary-pr.yml"
awk '/^("on"|\047on\047|on)[ \t]*:/ { print; print "  pull_request:"; next } { print }' "$WF" > "$CANARY"
grep -q 'PULL_REQUEST TRIGGER' <<<"$(shape_report "$CANARY")" \
  && ok "7.3 …and a planted \`pull_request:\` trigger FIRES the check (mutation-proven able to fail)" \
  || bad "7.3 the shape checker did not fire on a planted pull_request trigger"

CANARY2="$TMP/canary-name.yml"
sed 's/^\([[:space:]]*\)name:\([[:space:]]*\).*$/\1name:\2Census ${{ matrix.thing }}/' "$WF" \
  | awk 'NR==1 && /name:/ { print "name: absent-context-census"; next } { print }' > "$CANARY2"
grep -q 'TEMPLATED JOB NAME' <<<"$(shape_report "$CANARY2")" \
  && ok "7.4 …and a templated job name FIRES it too — the shape the spec gate refuses as CATCH-ALL cannot land here" \
  || bad "7.4 the shape checker did not fire on a templated job name"

# The scheduled run must actually execute this harness, or the census ships
# without its own tripwire.
grep -q 'absent-context-census.test.sh' "$WF" \
  && ok "7.5 the scheduled run executes this harness — the instrument proves it can fail before it reports" \
  || bad "7.5 $(basename "$WF") never runs absent-context-census.test.sh"

# ═══ 7b. THE CADENCE — the event leg, the re-arm, and the derived bound ══════
section "7b. the cadence: event leg derived from the spec, re-arm wired, latency recomputed (task-a0abaae6f64c0a9c)"

# WHAT THIS SECTION PINS. The census answers "re-arm now" only if it RUNS
# within the blackout it is judged against — PR #18045's two hours. The
# schedule cannot promise that (the workflow header carries the measurement),
# so three static properties of the workflow file carry the bound, and each is
# a YAML property: asserted here statically, then disarmed on a canary copy and
# watched firing. Which one each assertion is, is stated beside it.
#
#   (a) `on: workflow_run: types: [completed]` names EXACTLY the workflows
#       that produce the committed required set — derived from the spec
#       through ctx_path (§0), never typed. PR #16709's absence
#       (CANCELLED_CURRENT on "PR references an active task" — first filed
#       NAME_NOT_IN_RUN, see §9) ends in a
#       pr-task-gate COMPLETION, and that completion is what fires the census.
#       The trigger excludes main and the job accepts PR and manual producer
#       runs, alongside the census's own schedule and dispatch.
#   (b) the re-arm is wired end to end: census step id + opt-in env ->
#       job output -> cadence job reads it -> dispatches this file.
#   (c) the worst-case latency, recomputed from HOLD_MINUTES (P) and the census
#       job's timeout-minutes (T): one cycle T+P+T (the hold is a wait timer
#       that starts when the census ENDS), the re-arm chain 2*(T+P+T). Both
#       must be under 120 min, and the numbers the header prints must be the
#       ones this arithmetic produces.
#   (d) the hold costs no runner and cannot silently vanish: the cadence job
#       names the `census-cadence` environment (its wait timer is the hold),
#       and still carries the fallback sleep for the rest of P.

# The `name:` of each workflow producing a required context, spec-derived.
producer_names() {
  local c f
  for c in "${CONTEXTS[@]}"; do
    f="$REPO_ROOT/$(ctx_path "$c")" || continue
    sed -n 's/^name:[[:space:]]*//p' "$f" | head -1 | tr -d "\"'"
  done | sort -u
}

# The workflow-level `workflow_run` trigger. Same `on:` spellings as shape_report.
wr_trigger() { # <yml>
  awk '/^("on"|\047on\047|on)[ \t]*:/ {inon=1; next} /^[A-Za-z"\047]/ {inon=0}
       inon && /^  workflow_run:/ {inwr=1; next}
       inon && /^  [A-Za-z_]/ {inwr=0}
       inon && inwr {print}' "$1" | sed 's/#.*//'
}
wr_workflows() { # <yml>
  wr_trigger "$1" \
    | sed -n 's/^[[:space:]]*workflows:[[:space:]]*\[\(.*\)\].*/\1/p' \
    | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | tr -d "\"'" | grep . | sort -u
}
wr_types() { # <yml>
  wr_trigger "$1" \
    | sed -n 's/^[[:space:]]*types:[[:space:]]*\[\(.*\)\].*/\1/p' | tr -d ' "'"'"
}
# A key inside one job block: <yml> <job id> <key regex>
job_key() {
  awk -v j="$2" '/^jobs:/ {injobs=1; next}
       injobs && /^  [A-Za-z0-9_-]+:[ \t]*$/ {cur=$1; sub(":","",cur); next}
       injobs && cur == j {print}' "$1" | sed 's/#.*//' | grep -E "$3" || true
}

cadence_report() { # <yml> -> findings, empty when the cadence is intact
  local f="$1" want got p t cyc chain
  want="$(producer_names)"
  got="$(wr_workflows "$f")"
  [ -n "$got" ] || echo "NO WORKFLOW_RUN LEG"
  [ "$want" = "$got" ] || echo "EVENT LEG != SPEC PRODUCERS (want: $(tr '\n' ' ' <<<"$want")got: $(tr '\n' ' ' <<<"$got"))"
  [ "$(wr_types "$f")" = "completed" ] || echo "WORKFLOW_RUN TYPES ARE NOT [completed]"
  grep -qxF '    branches-ignore: [main]' <<<"$(wr_trigger "$f")" || echo "WORKFLOW_RUN DOES NOT EXCLUDE JUST MAIN"
  grep -qxF "    if: github.event_name != 'workflow_run' || github.event.workflow_run.event == 'pull_request' || github.event.workflow_run.event == 'workflow_dispatch'" \
    <<<"$(job_key "$f" absent-context-census '^    if:')" || echo "CENSUS JOB HAS NO PRODUCER EVENT FILTER"
  # (b) the re-arm wiring, link by link.
  grep -q . <<<"$(job_key "$f" absent-context-census 'id:[[:space:]]*census$')" || echo "CENSUS STEP HAS NO id: census"
  grep -q . <<<"$(job_key "$f" absent-context-census 'ABSENT_CENSUS_EMIT_OUTPUT:[[:space:]]*"1"')" || echo "CENSUS STEP DOES NOT OPT IN TO THE OUTPUT"
  grep -q . <<<"$(job_key "$f" absent-context-census 'undispatched_young:[[:space:]]*\$\{\{ steps\.census\.outputs\.undispatched_young \}\}')" || echo "CENSUS JOB DOES NOT EXPORT undispatched_young"
  grep -q . <<<"$(job_key "$f" cadence 'needs\.absent-context-census\.outputs\.undispatched_young')" || echo "CADENCE JOB DOES NOT READ undispatched_young"
  grep -q . <<<"$(job_key "$f" cadence 'gh workflow run absent-context-census\.yml --ref main')" || echo "CADENCE JOB DOES NOT RE-ARM"
  grep -qxF "    if: always() && needs.absent-context-census.result != 'skipped'" \
    <<<"$(job_key "$f" cadence '^    if:')" || echo "CADENCE JOB MUST HOLD ON RED AND SKIP WHEN THE CENSUS IS SKIPPED"
  # (d) the hold: a wait timer first, the sleep only as its fallback.
  grep -q . <<<"$(job_key "$f" cadence '^    environment:[[:space:]]*census-cadence[[:space:]]*$')" || echo "CADENCE JOB NAMES NO census-cadence ENVIRONMENT — the hold is back on a sleeping runner"
  grep -q . <<<"$(job_key "$f" cadence 'rem=\$\(\( started \+ HOLD_MINUTES \* 60 - now \)\)')" || echo "CADENCE JOB DOES NOT COMPUTE THE REST OF P FROM HOLD_MINUTES"
  grep -q . <<<"$(job_key "$f" cadence 'sleep "\$rem"')" || echo "CADENCE JOB HAS NO FALLBACK SLEEP — a deleted wait timer would uncap census starts"
  # (c) the arithmetic, off the file's own numbers.
  p="$(job_key "$f" cadence 'HOLD_MINUTES:' | sed -n 's/.*HOLD_MINUTES:[[:space:]]*"\{0,1\}\([0-9][0-9]*\).*/\1/p' | head -1)"
  t="$(job_key "$f" absent-context-census '^    timeout-minutes:' | sed -n 's/.*timeout-minutes:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -1)"
  if [ -z "$p" ] || [ -z "$t" ]; then
    echo "LATENCY NOT DERIVABLE (P='$p' T='$t')"
  else
    cyc=$(( t + p + t )); chain=$(( 2 * cyc ))
    [ "$cyc" -lt 120 ] || echo "EVENT CYCLE ${cyc} min IS NOT UNDER THE 120-min BLACKOUT"
    [ "$chain" -lt 120 ] || echo "RE-ARM CHAIN ${chain} min IS NOT UNDER THE 120-min BLACKOUT"
    grep -qF "With P = $p and T = $t:" "$f" || echo "HEADER DOES NOT STATE P = $p, T = $t"
    grep -qF "the event -> <= $cyc min" "$f" || echo "HEADER CYCLE IS NOT $cyc min"
    grep -qF "run time + $chain min" "$f" || echo "HEADER RE-ARM CHAIN IS NOT $chain min"
  fi
  true
}

CAD="$(cadence_report "$WF")"
if [ -z "$CAD" ]; then
  ok "7.6 [static] workflow_run leg = spec producers ($(producer_names | tr '\n' ' ')), types [completed]; re-arm wired census->output->cadence->dispatch; latency derivable"
else
  bad "7.6 the cadence is broken: $(tr '\n' ';' <<<"$CAD")"
fi
P_NOW="$(job_key "$WF" cadence 'HOLD_MINUTES:' | sed -n 's/.*HOLD_MINUTES:[[:space:]]*"\{0,1\}\([0-9][0-9]*\).*/\1/p' | head -1)"
T_NOW="$(job_key "$WF" absent-context-census '^    timeout-minutes:' | sed -n 's/.*timeout-minutes:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -1)"
if [ -n "$P_NOW" ] && [ -n "$T_NOW" ]; then
  CYC_NOW=$(( T_NOW + P_NOW + T_NOW ))
  ok "7.7 [derived] P=${P_NOW} T=${T_NOW}: event leg <= ${CYC_NOW} min, re-arm chain <= $((2 * CYC_NOW)) min, both < 120 (PR #18045's blackout) — plus GitHub dispatch/queue time, which no trigger bounds"
else
  bad "7.7 P or T could not be read from $(basename "$WF")"
fi
# PR #16709's producer is ON the event leg — the specimen's own completion fires it.
PTG_NAME="$(sed -n 's/^name:[[:space:]]*//p' "$WORKFLOWS/pr-task-gate.yml" 2>/dev/null | head -1)"
if [ -n "$PTG_NAME" ] && grep -qxF "$PTG_NAME" <<<"$(wr_workflows "$WF")"; then
  ok "7.8 [static] '$PTG_NAME' (producer of #16709's missing context) is on the workflow_run leg — its completion is the event that censuses that head"
else
  bad "7.8 the #16709 specimen's producer '$PTG_NAME' is not on the workflow_run leg"
fi

# Each property disarmed on a canary, and the report must fire on each.
cad_fires() { # <label> <canary> <expected finding substring>
  if grep -qF "$3" <<<"$(cadence_report "$2")"; then
    ok "$1 …and FIRES on the canary ($3)"
  else
    bad "$1 did not fire on its canary (wanted: $3)"; cadence_report "$2" | sed 's/^/       /' >&2
  fi
}
C7A="$TMP/canary-drop-producer.yml"
sed '/^[[:space:]]*workflows: /s/, pr-task-gate\]/]/' "$WF" > "$C7A"
cad_fires "7.9 [mutation] a producer dropped from the event leg (pr-task-gate — the #16709 case)" "$C7A" "EVENT LEG != SPEC PRODUCERS"
C7B="$TMP/canary-no-wr.yml"
awk '/^  workflow_run:/ {skip=1; next} skip && /^  [a-z_]+:/ {skip=0} skip && /^    / {next} {skip=0; print}' "$WF" > "$C7B"
cad_fires "7.10 [mutation] the workflow_run leg removed" "$C7B" "NO WORKFLOW_RUN LEG"
C7C="$TMP/canary-no-rearm.yml"
grep -v 'gh workflow run absent-context-census.yml --ref main' "$WF" > "$C7C"
cad_fires "7.11 [mutation] the re-arm dispatch removed" "$C7C" "CADENCE JOB DOES NOT RE-ARM"
C7D="$TMP/canary-slow-hold.yml"
sed 's/HOLD_MINUTES: "[0-9]*"/HOLD_MINUTES: "60"/' "$WF" > "$C7D"
cad_fires "7.12 [mutation] P raised to 60" "$C7D" "RE-ARM CHAIN 160 min IS NOT UNDER"
C7E="$TMP/canary-no-timeout.yml"
awk '/^  absent-context-census:/ {inj=1} /^  cadence:/ {inj=0} inj && /^    timeout-minutes:/ {next} {print}' "$WF" > "$C7E"
cad_fires "7.13 [mutation] the census job's timeout-minutes removed (T unbounded)" "$C7E" "LATENCY NOT DERIVABLE"
C7F="$TMP/canary-no-output.yml"
grep -v 'ABSENT_CENSUS_EMIT_OUTPUT' "$WF" > "$C7F"
cad_fires "7.14 [mutation] the census step's output opt-in removed" "$C7F" "CENSUS STEP DOES NOT OPT IN TO THE OUTPUT"
C7G="$TMP/canary-no-environment.yml"
grep -v '^    environment: census-cadence' "$WF" > "$C7G"
cad_fires "7.14b [mutation] the cadence job's environment removed (the hold sleeps on a runner again)" "$C7G" "CADENCE JOB NAMES NO census-cadence ENVIRONMENT"
C7H="$TMP/canary-no-fallback.yml"
grep -v 'sleep "\$rem"' "$WF" > "$C7H"
cad_fires "7.14c [mutation] the fallback sleep removed (a deleted wait timer would uncap census starts)" "$C7H" "CADENCE JOB HAS NO FALLBACK SLEEP"
C7I="$TMP/canary-main-completions.yml"
sed '/^    branches-ignore: /d' "$WF" > "$C7I"
cad_fires "7.14d [mutation] the main branch exclusion removed" "$C7I" "WORKFLOW_RUN DOES NOT EXCLUDE JUST MAIN"
C7J="$TMP/canary-unfiltered-job.yml"
sed '/^    if: github.event_name != /d' "$WF" > "$C7J"
cad_fires "7.14e [mutation] the census job's producer event filter removed" "$C7J" "CENSUS JOB HAS NO PRODUCER EVENT FILTER"
C7K="$TMP/canary-hold-when-skipped.yml"
sed "s/^    if: always() && needs.absent-context-census.result != 'skipped'$/    if: always()/" "$WF" > "$C7K"
cad_fires "7.14f [mutation] the cadence job holds after a skipped census" "$C7K" "CADENCE JOB MUST HOLD ON RED AND SKIP WHEN THE CENSUS IS SKIPPED"
# Reason 2 still holds with the new legs: the §7.3 planted-pull_request canary
# is re-run over the CURRENT file (which now carries workflow_run).
grep -q 'PULL_REQUEST TRIGGER' <<<"$(shape_report "$CANARY")" \
  && [ -z "$(shape_report "$WF")" ] \
  && ok "7.15 with the workflow_run leg in place the file still has NO pull_request trigger, and a planted one still FIRES 7.1" \
  || bad "7.15 the event leg broke the pull_request shape check"

# ═══ 8. the fence ════════════════════════════════════════════════════════════
section "8. the three new files stay inside the fence"

# THE SCANNED SET EXCLUDES THIS FILE, and the exclusion is the same one
# required-checks.test.sh makes for its own §13 and §18 ratchets: a harness that
# plants a specimen in order to watch a scan fire necessarily contains the
# specimen, so scanning itself pins the guard to its own canaries and reds on
# every edit. The two files that SHIP the behaviour are both scanned; the canary
# below then proves the scan is live.
MINE=("$CENSUS" "$WF")

if grep -lE 'gh pr merge[^`]*--admin' "${MINE[@]}" >/dev/null 2>&1; then
  bad "8.1 one of the new files teaches the abolished merge verb"
else
  ok "8.1 none of the three new files teaches \`gh pr merge … --admin\` (required-checks.test.sh §13)"
fi
# Disarmed: plant it and watch the same grep fire.
printf 'poll checks + gh pr merge --squash --admin\n' > "$TMP/admin-canary.txt"
grep -lE 'gh pr merge[^`]*--admin' "$TMP/admin-canary.txt" >/dev/null 2>&1 \
  && ok "8.2 …and the scan FIRES on a planted line (it is not a grep that can only pass)" \
  || bad "8.2 the admin-verb scan did not fire on its canary"

CLAIM_RE='(no|No|NO|zero|Zero) branch protection|main is NOT PROTECTED|no CI check in this repo can block a merge'
if grep -lE "$CLAIM_RE" "${MINE[@]}" >/dev/null 2>&1; then
  bad "8.3 one of the new files claims this repo's main is unprotected"
else
  ok "8.3 none of the three new files makes a protection claim §18 censuses"
fi
# THE CANARY IS MATERIALISED FROM THE REGEX, NEVER TYPED. required-checks.test.sh
# §18 is a BYTE census over scripts/ — writing the phrase literally here would
# plant a fresh UNPINNED row in that census and red the blocking spec gate with
# this harness's own canary. Deriving it keeps the specimen out of the file
# while still handing the scan a genuine hit at runtime.
CLAIM_CANARY="$(sed 's/^([^)]*)/no/; s/|.*//' <<<"$CLAIM_RE")"
printf 'this repo has %s at all\n' "$CLAIM_CANARY" > "$TMP/claim-canary.txt"
grep -lE "$CLAIM_RE" "$TMP/claim-canary.txt" >/dev/null 2>&1 \
  && ok "8.4 …and that scan FIRES on a planted claim too" \
  || bad "8.4 the protection-claim scan did not fire on its canary"

# The census must never be able to write. It reads three GitHub endpoints and
# nothing else, and a mutating verb in this file would be a merge-path actor
# wearing a reporter's name.
if grep -nE 'gh (api[^|]*-X (PUT|POST|PATCH|DELETE)|pr merge|api -X)' "$CENSUS" >/dev/null 2>&1; then
  bad "8.5 the census contains a mutating GitHub call"
else
  ok "8.5 the census makes no mutating GitHub call — it is a reader, never an actor"
fi

for f in "${MINE[@]}"; do
  case "$f" in
    *.yml) : ;;
    *) bash -n "$f" || bad "8.6 $(basename "$f") does not parse" ;;
  esac
done
ok "8.6 both shell files pass \`bash -n\`"

# ═══ 9. NON-VACUITY — the trigger path on the two specimens and a healthy head ═
section "9. the re-arm signal fires on PR #18045's shape and PR #16709's, and NOT on a healthy head"

# THE SPECIMENS, as measured (task-a0abaae6f64c0a9c):
#   #18045, head b1990da86, 2026-09-13. All four producers created 09:02:52Z.
#     pr-task-gate  completed success 09:04:01Z  (rendered its context)
#     console-harness completed STARTUP_FAILURE 09:05:28Z
#     elixir          completed STARTUP_FAILURE 09:05:45Z
#     cloud           queued, never dispatched, for the whole blackout
#   pr-task-gate's completion is the ONLY event that head ever emitted, and it
#   landed BEFORE either startup failure concluded — a startup_failure fires no
#   workflow_run. So the census that event starts sees three runs created and
#   dispatching nothing (UNDISPATCHED_YOUNG, exit 0, no finding), and the ONLY
#   thing that makes the next look happen is the re-arm this section pins:
#   9.1 at the event's moment, 9.2 one cycle later.
#   #16709: pr-task-gate COMPLETED and rendered no "PR references an active
#     task". Its own completion is the event (§7.8). CORRECTED 2026-09-24
#     (task-faadd040f770153f): the live run 35890853900 COMPLETED as
#     `cancelled` (evicted from its concurrency group, zero jobs), so the
#     measured specimen is CANCELLED_CURRENT (9.4b), not the NAME_NOT_IN_RUN
#     it was first filed as. 9.4 keeps the conclusion-less shape, which is
#     still the renamed-job / predating-head NAME_NOT_IN_RUN.
#
# Fixtures are the §0 base with fields moved; the three non-surviving producers
# are the ones NOT made by pr-task-gate.yml, derived from the spec.
cadence_line() { grep -o 'CADENCE  undispatched-young=[0-9]*' <<<"$1" | sed 's/.*=//'; }
SURVIVOR_PATH=".github/workflows/pr-task-gate.yml"
LOST=()
for c in "${CONTEXTS[@]}"; do
  [ "$(ctx_path "$c")" = "$SURVIVOR_PATH" ] || LOST+=("$c")
done
LOST_N="${#LOST[@]}"
[ "$LOST_N" -ge 2 ] || bad "9.0 the spec needs >= 2 contexts not made by pr-task-gate.yml for the #18045 shape; has $LOST_N"
lost_paths_json() {
  local c; for c in "${LOST[@]}"; do ctx_path "$c"; done | jq -R . | jq -sc .
}
LP="$(lost_paths_json)"

# 9.1 — #18045 at pr-task-gate's completion: three producers created, nothing
# dispatched, all 2h old (< the 24h ZOMBIED threshold).
D9A="$(derive rearm-18045-at-event)"
jq --argjson lost "$(printf '%s\n' "${LOST[@]}" | jq -R . | jq -sc .)" \
  '{check_runs: [.check_runs[] | select(.name as $n | $lost | index($n) | not)]}' \
  "$D9A/checkruns-$SHA.json" > "$D9A/.tmp" && mv "$D9A/.tmp" "$D9A/checkruns-$SHA.json"
jq --argjson lp "$LP" '{workflow_runs: [.workflow_runs[] | if (.path as $p | $lp | index($p)) then .status = "queued" else . end]}' \
  "$D9A/runs-$SHA.json" > "$D9A/.tmp" && mv "$D9A/.tmp" "$D9A/runs-$SHA.json"
for id in $(jq -r --argjson lp "$LP" '.workflow_runs[] | select(.path as $p | $lp | index($p)) | .id' "$D9A/runs-$SHA.json"); do
  jq -n '{total_count: 0, jobs: []}' > "$D9A/jobs-$id.json"
done
OUT="$(run_census "$D9A")"; RC=$?
Y="$(cadence_line "$OUT")"
if [ "$RC" = "0" ] && [ "$Y" = "$LOST_N" ] && grep -q 'absent=0' <<<"$OUT"; then
  ok "9.1 #18045 at the event: exit 0, absent=0 (not yet a finding) — and CADENCE undispatched-young=$Y, so the re-arm FIRES"
else
  bad "9.1 #18045-at-event should be exit 0 with undispatched-young=$LOST_N; got exit $RC, young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.2 — the re-armed look, one cycle later: two of them concluded
# startup_failure, the last is still queued. The scream arrives here, and the
# re-arm stays armed for the one still silent.
D9B="$(derive rearm-18045-next-cycle)"
cp -R "$D9A/." "$D9B/"
SF_PATHS="$(jq -c '.[0:-1]' <<<"$LP")"
jq --argjson sf "$SF_PATHS" '{workflow_runs: [.workflow_runs[] | if (.path as $p | $sf | index($p)) then (.status = "completed" | .conclusion = "startup_failure") else . end]}' \
  "$D9B/runs-$SHA.json" > "$D9B/.tmp" && mv "$D9B/.tmp" "$D9B/runs-$SHA.json"
OUT="$(run_census "$D9B")"; RC=$?
Y="$(cadence_line "$OUT")"
SF_N="$(grep -cE '^ +class +STARTUP_FAILURE$' <<<"$OUT")"
if [ "$RC" = "1" ] && [ "$SF_N" = "$((LOST_N - 1))" ] && [ "$Y" = "1" ]; then
  ok "9.2 #18045 one cycle later: exit 1 with $SF_N STARTUP_FAILURE row(s) — the scream — and undispatched-young=1, so the re-arm stays armed for the queued one"
else
  bad "9.2 expected exit 1, $((LOST_N - 1)) STARTUP_FAILURE, young=1; got exit $RC, $SF_N, young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.3 — the healthy head: nothing to re-arm for.
OUT="$(run_census "$BASE")"; RC=$?
Y="$(cadence_line "$OUT")"
if [ "$RC" = "0" ] && [ "$Y" = "0" ]; then
  ok "9.3 healthy head: exit 0 and undispatched-young=0 — the re-arm does NOT fire"
else
  bad "9.3 the healthy base should give exit 0, young=0; got exit $RC, young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.4 — #16709: pr-task-gate completed, its context rendered nowhere. The
# finding comes from the event itself; there is nothing silent left to re-arm for.
D9D="$(derive rearm-16709)"
PTG_CTX=""
for c in "${CONTEXTS[@]}"; do [ "$(ctx_path "$c")" = "$SURVIVOR_PATH" ] && PTG_CTX="$c"; done
jq --arg n "$PTG_CTX" '{check_runs: [.check_runs[] | select(.name != $n)]}' \
  "$D9D/checkruns-$SHA.json" > "$D9D/.tmp" && mv "$D9D/.tmp" "$D9D/checkruns-$SHA.json"
OUT="$(run_census "$D9D")"; RC=$?
Y="$(cadence_line "$OUT")"
if [ -n "$PTG_CTX" ] && [ "$RC" = "1" ] && grep -qE '^ +class +NAME_NOT_IN_RUN$' <<<"$OUT" \
   && grep -qF "context \"$PTG_CTX\" renders nowhere" <<<"$OUT" && [ "$Y" = "0" ]; then
  ok "9.4 #16709: \"$PTG_CTX\" NAME_NOT_IN_RUN at exit 1 on the census its own completion starts; undispatched-young=0 (no re-arm needed)"
else
  bad "9.4 #16709 shape: expected NAME_NOT_IN_RUN exit 1, young=0; got exit $RC, young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.4b — #16709 AS MEASURED: the pr-task-gate run concluded `cancelled`. The
# census must name the context, exit 1, point at re-dispatch, and need no re-arm.
D9G="$(derive rearm-16709-cancelled)"
cp -R "$D9D/." "$D9G/"
jq --arg p "$SURVIVOR_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then (.id = 35890853900 | .conclusion = "cancelled") else . end]}' \
  "$D9G/runs-$SHA.json" > "$D9G/.tmp" && mv "$D9G/.tmp" "$D9G/runs-$SHA.json"
OUT="$(run_census "$D9G")"; RC=$?
Y="$(cadence_line "$OUT")"
if [ -n "$PTG_CTX" ] && [ "$RC" = "1" ] && grep -qE '^ +class +CANCELLED_CURRENT$' <<<"$OUT" \
   && grep -qF "context \"$PTG_CTX\" renders nowhere" <<<"$OUT" && grep -qE '^ +run +35890853900 ' <<<"$OUT" \
   && grep -qE '^ +remedy +re-dispatch' <<<"$OUT" && [ "$Y" = "0" ]; then
  ok "9.4b #16709 as measured (run 35890853900, cancelled): \"$PTG_CTX\" CANCELLED_CURRENT at exit 1, remedy re-dispatch; undispatched-young=0"
else
  bad "9.4b #16709 measured shape: expected CANCELLED_CURRENT exit 1 on run 35890853900, remedy re-dispatch, young=0; got exit $RC, young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.5 — only the SILENT population re-arms. The same #18045 fixture with one
# producer's jobs dispatched is DISPATCHED_PENDING, whose completion is an event.
D9E="$(derive rearm-dispatched)"
cp -R "$D9A/." "$D9E/"
FIRST_ID="$(jq -r --argjson lp "$LP" '[.workflow_runs[] | select(.path as $p | $lp | index($p)) | .id][0]' "$D9E/runs-$SHA.json")"
jq -n '{total_count: 2, jobs: [{name: "changes", status: "in_progress", conclusion: null}]}' > "$D9E/jobs-$FIRST_ID.json"
OUT="$(run_census "$D9E")"; Y="$(cadence_line "$OUT")"
if [ "$Y" = "$((LOST_N - 1))" ] && grep -qE '^ +class +DISPATCHED_PENDING$' <<<"$OUT"; then
  ok "9.5 a producer that HAS dispatched jobs is DISPATCHED_PENDING and is not counted (young=$Y): its completion is an event, only the silent ones re-arm"
else
  bad "9.5 expected young=$((LOST_N - 1)) with one DISPATCHED_PENDING; got young='$Y'"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# 9.6 — the step output the workflow reads: written only when opted in.
GO="$TMP/gh-output"; : > "$GO"
env GITHUB_OUTPUT="$GO" ABSENT_CENSUS_EMIT_OUTPUT=1 PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "$CENSUS" --fixtures "$D9A" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" --repo FRIKKern/barkpark >/dev/null 2>&1
GO2="$TMP/gh-output-off"; : > "$GO2"
env GITHUB_OUTPUT="$GO2" PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "$CENSUS" --fixtures "$D9A" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" --repo FRIKKern/barkpark >/dev/null 2>&1
if grep -qx "undispatched_young=$LOST_N" "$GO" && [ ! -s "$GO2" ]; then
  ok "9.6 opted in, the census writes 'undispatched_young=$LOST_N' to GITHUB_OUTPUT; not opted in, it writes nothing (a harness run inside a CI step cannot leak into that step's outputs)"
else
  bad "9.6 GITHUB_OUTPUT: opted-in='$(cat "$GO")' not-opted-in='$(cat "$GO2")'"
fi

# 9.7 — DISARM: a census that stopped counting the silent population reads the
# #18045 event moment as nothing-to-do. 9.1 must be able to see that.
MUT9="$TMP/mut9"; mkdir -p "$MUT9/scripts"
grep -v 'UNDISPATCHED_YOUNG_ROWS=$((UNDISPATCHED_YOUNG_ROWS + 1))' "$CENSUS" > "$MUT9/scripts/absent-context-census.sh"
if cmp -s "$CENSUS" "$MUT9/scripts/absent-context-census.sh"; then
  bad "9.7 the disarm did not change the census (the counter line moved?)"
else
  OUT="$(env BARKPARK_CHECK_RUNS_LIB="$REPO_ROOT/scripts/lib/check-runs.sh" PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$MUT9/scripts/absent-context-census.sh" --fixtures "$D9A" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" \
    --repo FRIKKern/barkpark 2>&1)"
  Y="$(cadence_line "$OUT")"
  [ "$Y" = "0" ] \
    && ok "9.7 …and with the counter disarmed the #18045 event moment reads undispatched-young=0 — the re-arm would NOT fire, so 9.1 is a check that can lose" \
    || bad "9.7 the disarmed census still reported young='$Y' — 9.1 cannot tell a working re-arm from a dead one"
fi

# ═══ 9b. THE NOTIFY KEY NAMES THE FINDING, NOT THE WORKFLOW ═══════════════════
section "9b. the notify key is a function of the absent-head SET: new set, new issue; same set, same issue; no set, no filing"

# WHY (task-a0abaae6f64c0a9c). scripts/file-ci-failure-issue.sh keeps one open
# issue per key and goes SILENT on it after escalate_after=3 appends. Under the
# old fixed key `absent-context-census`, at up to 3 census runs an hour, one
# stuck head (PR #16709) silenced the key within an hour — and any NEW absence
# on another head then appended to nothing a human would see. The census now
# emits the key; these arms pin its shape and, by a fixed-key disarm, that the
# arms can lose.
key_of() { grep -o 'NOTIFY   absence-key=[^ ]*' <<<"$1" | sed 's/.*absence-key=//'; }
qkey_of() { grep -o 'queue-key=[^ ]*' <<<"$1" | sed 's/.*queue-key=//'; }
# A fixture whose open-PR list is the given numbers, every one on the §1-shaped
# head (victim context dropped) — so each listed PR is an ABSENT head.
absent_set_fixture() { # <name> <pr numbers…>
  local name="$1"; shift
  local d; d="$(derive "$name")"
  drop_victim_checkrun "$d"
  jq --arg p "$VICTIM_PATH" '{workflow_runs: [.workflow_runs[] | if .path == $p then .status = "completed" else . end]}' \
    "$d/runs-$SHA.json" > "$d/.tmp" && mv "$d/.tmp" "$d/runs-$SHA.json"
  printf '%s\n' "$@" | jq -R 'tonumber' | jq -sc --arg sha "$SHA" \
    '[.[] | {number: ., headRefOid: $sha, updatedAt: "2026-08-06T12:00:00Z"}]' > "$d/prs.json"
  echo "$d"
}
KA="$(key_of "$(run_census "$(absent_set_fixture key-a 16709)")")"
KA2="$(key_of "$(run_census "$(absent_set_fixture key-a-again 16709)")")"
KB="$(key_of "$(run_census "$(absent_set_fixture key-b 16709 20050)")")"
KB_REV="$(key_of "$(run_census "$(absent_set_fixture key-b-rev 20050 16709)")")"
OUT="$(run_census "$BASE")"; K0="$(key_of "$OUT")"; Q0="$(qkey_of "$OUT")"

[ "$KA" = "absent-context-census-absent-pr16709" ] \
  && ok "9b.1 one absent head (#16709) keys as: $KA" \
  || bad "9b.1 expected absent-context-census-absent-pr16709, got '$KA'"
[ -n "$KA" ] && [ -n "$KB" ] && [ "$KA" != "$KB" ] \
  && ok "9b.2 two DIFFERENT absent sets give two DIFFERENT keys: $KA vs $KB — a new head opens a fresh issue" \
  || bad "9b.2 different sets collided: '$KA' vs '$KB'"
[ "$KA" = "$KA2" ] && [ "$KB" = "$KB_REV" ] \
  && ok "9b.3 the SAME set gives the SAME key, whatever order the PR list arrives in ($KB) — a standing set escalates once and goes quiet" \
  || bad "9b.3 the same set keyed differently: '$KA'/'$KA2', '$KB'/'$KB_REV'"
[ "$K0" = "none" ] && [ "$Q0" = "none" ] \
  && ok "9b.4 an EMPTY set emits no key (absence-key=none, queue-key=none) — the notifier files nothing for a finding that does not exist" \
  || bad "9b.4 the healthy base emitted keys: absence='$K0' queue='$Q0'"

# Past 8 heads the list becomes a count + digest, still a pure function of the set.
BIG="$(key_of "$(run_census "$(absent_set_fixture key-big 101 102 103 104 105 106 107 108 109 110)")")"
BIG2="$(key_of "$(run_census "$(absent_set_fixture key-big-rev 110 109 108 107 106 105 104 103 102 101)")")"
if grep -qE '^absent-context-census-absent-10heads-[0-9a-f]{12}$' <<<"$BIG" && [ "$BIG" = "$BIG2" ] && [ "${#BIG}" -lt 100 ]; then
  ok "9b.5 ten absent heads key as $BIG (${#BIG} chars, order-independent) — the issue title stays far under GitHub's 256"
else
  bad "9b.5 the >8 shape is wrong or unstable: '$BIG' vs '$BIG2'"
fi

# The queue limb keeps ONE stable key of its own, apart from the absence limb.
OUT="$(run_census "$BASE" --stale-queue-hours 1)"
if grep -qE 'stale-queued=[1-9]' <<<"$OUT"; then
  [ "$(qkey_of "$OUT")" = "absent-context-census-queue" ] && [ "$(key_of "$OUT")" = "none" ] \
    && ok "9b.6 a queue-only SCREAM keys as absent-context-census-queue, with absence-key=none — the two limbs never share an issue" \
    || bad "9b.6 queue-only keys wrong: absence='$(key_of "$OUT")' queue='$(qkey_of "$OUT")'"
else
  bad "9b.6 precondition: --stale-queue-hours 1 did not make the base queue stale"; printf '%s\n' "$OUT" | sed 's/^/       /' >&2
fi

# The step outputs the notifier reads — all three written, empty included.
GO3="$TMP/gh-output-keys"; : > "$GO3"
env GITHUB_OUTPUT="$GO3" ABSENT_CENSUS_EMIT_OUTPUT=1 PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "$CENSUS" --fixtures "$(absent_set_fixture key-out 16709)" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" --repo FRIKKern/barkpark >/dev/null 2>&1
grep -qx 'absent_key=absent-context-census-absent-pr16709' "$GO3" && grep -qx 'queue_key=' "$GO3" \
  && ok "9b.7 GITHUB_OUTPUT carries absent_key=absent-context-census-absent-pr16709 and an EMPTY queue_key= (so a retried census overwrites, never inherits)" \
  || bad "9b.7 GITHUB_OUTPUT keys: $(tr '\n' ' ' < "$GO3")"

# The notifier step files per finding key, and falls back only when there is none.
NOTIFY_RUN="$(awk '/- name: File the census red to a human/ {f=1} f' "$WF")"
if grep -qF 'ABSENT_KEY: ${{ steps.census.outputs.absent_key }}' <<<"$NOTIFY_RUN" \
   && grep -qF 'QUEUE_KEY: ${{ steps.census.outputs.queue_key }}' <<<"$NOTIFY_RUN" \
   && grep -qF 'CI_FAILURE_KEY="$k" bash scripts/file-ci-failure-issue.sh' <<<"$NOTIFY_RUN" \
   && grep -qF 'if [ "$filed" = 0 ]; then' <<<"$NOTIFY_RUN"; then
  ok "9b.8 [static] the notifier files once per non-empty finding key and uses the fixed key only when the census named no finding"
else
  bad "9b.8 the notifier step is not wired to the census keys"
fi

# DISARM: a census that keys by the workflow again — every set collapses to one.
MUT9B="$TMP/mut9b"; mkdir -p "$MUT9B/scripts"
sed 's|ABSENT_KEY="absent-context-census-absent-$(printf|ABSENT_KEY="absent-context-census" #|' "$CENSUS" > "$MUT9B/scripts/absent-context-census.sh"
run_mut9b() {
  env BARKPARK_CHECK_RUNS_LIB="$REPO_ROOT/scripts/lib/check-runs.sh" PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$MUT9B/scripts/absent-context-census.sh" --fixtures "$1" --now "$NOW" --spec "$SPEC" --workflows "$WORKFLOWS" \
    --repo FRIKKern/barkpark 2>&1
}
if cmp -s "$CENSUS" "$MUT9B/scripts/absent-context-census.sh"; then
  bad "9b.9 the fixed-key disarm did not change the census (the key line moved?)"
else
  MA="$(key_of "$(run_mut9b "$TMP/key-a")")"; MB="$(key_of "$(run_mut9b "$TMP/key-b")")"
  [ "$MA" = "$MB" ] \
    && ok "9b.9 …and with the key fixed back to the workflow name the two sets COLLIDE ($MA = $MB) — the silence 9b.2 exists to catch, reproduced on demand" \
    || bad "9b.9 the fixed-key disarm still separated the sets ('$MA' vs '$MB') — 9b.2 cannot tell"
fi

echo
echo "─────────────────────────────────────────────"
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
