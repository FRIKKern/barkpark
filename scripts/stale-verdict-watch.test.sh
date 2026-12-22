#!/usr/bin/env bash
# stale-verdict-watch.test.sh — the mutation proofs for the stale-verdict watch.
#
# FULLY HERMETIC. Every probe drives scripts/stale-verdict-watch.sh over
# fixtures this harness WRITES ITSELF, with `--fixture` and `--commits`, and
# with `gh` removed from PATH — so "made no API call" is an assertion about
# behaviour, not a claim about control flow.
#
# NOTHING HERE ASSERTS "THE SCRIPT RAN". Each classification is proven by
# MUTATING one field of a base fixture and watching the verdict MOVE, in both
# directions. The four obligations:
#
#   (a) a CONFLICTING PR with a stale green IS reported          → exit 1
#   (b) a MERGEABLE PR merely BEHIND main is NOT reported        → exit 0
#       (main is strict:false; being behind is policy, not a defect)
#   (c) a DUPLICATE-ENTRY PR proves the counting: occurrences-of-SUCCESS
#       reaches the full set and launders a FAILURE out; newest-per-name does not
#   (d) an UNKNOWN row beside a classified one is WARNED, never
#       dropped, and the sentence carries its coverage            → exit 2
#  (d2) a run in which NOTHING could be classified is BLIND, and
#       the clean sentence never appears on it                    → exit 5
#   (l) the two TRANSPORT silences are not the warning and not each
#       other: the pull-request list unread                       → exit 6
#       main's commit history unread                              → exit 7
#   (t) THE AGING BOUND: a CONFLICTING row past 6h reds with its age, a
#       younger one is printed and does not red, an unreadable age
#       fails closed                                              → exit 10
#   (u) a green check run names its rc: 0 and 2 carry DIFFERENT
#       annotations, and the pin's healed arm is reachable and quiet
#       exactly where it should be (task-87f845f92d7884c8)
#
# THE REQUIRED SET IS DERIVED, NEVER TYPED. Context names come out of
# .github/required-checks.json at build time, so a renamed context rebuilds
# these fixtures rather than leaving them testing a set this repo stopped having.
#
#   bash scripts/stale-verdict-watch.test.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WATCH="$REPO_ROOT/scripts/stale-verdict-watch.sh"
WF="$REPO_ROOT/.github/workflows/stale-verdict-watch.yml"
ROUTE="$REPO_ROOT/scripts/stale-verdict-watch-route.sh"
CONTENDED="$REPO_ROOT/.github/workflows/main-gate-watch.yml"
SPEC="$REPO_ROOT/.github/required-checks.json"
DOC="$REPO_ROOT/docs/ops/merge-gates.md"

. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir
# The rc->outcome arms live in scripts/stale-verdict-watch-route.sh since the
# read faults were split onto their own check-run name (task-bc902e08cdfd2ee7).
# These two helpers let the probes below assert the SAME facts they asserted
# when the arms were a `case` inside the yml, by DRIVING the router rather than
# grepping a `run:` block.
route_exit() {  # role rc -> prints the exit code, never dies
  local r=0
  bash "$ROUTE" "$1" "$2" >/dev/null 2>&1 || r=$?
  echo "$r"
}
route_say() {   # role rc -> prints what the router says
  bash "$ROUTE" "$1" "$2" 2>&1 || true
}

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }
[ -f "$WATCH" ] || { echo "missing $WATCH" >&2; exit 2; }
[ -f "$WF" ]    || { echo "missing $WF" >&2; exit 2; }
[ -f "$ROUTE" ] || { echo "missing $ROUTE" >&2; exit 2; }

# Plain array + `while read`, never `mapfile`: this harness must run on stock
# macOS bash 3.2 as well as on CI's bash 5.
CTX=()
while IFS= read -r line; do
  [ -n "$line" ] && CTX+=("$line")
done <<EOF
$(jq -r '.protection.required_status_checks.checks[].context' "$SPEC")
EOF
N="${#CTX[@]}"
[ "$N" -ge 2 ] || { echo "the committed spec lists $N required context(s); these probes need at least 2" >&2; exit 2; }

# A pinned history: ten main commits, all landed AFTER the fixture verdicts
# below. Nothing here depends on the wall clock.
COMMITS="$TMP/commits.txt"
: > "$COMMITS"
# Two commits that predate every fixture verdict. They exist so the window is
# STRICTLY larger than any distance measured below — otherwise every probe would
# saturate the window and the `N+` cap would hide an off-by-one.
echo "2026-06-01T00:00:00Z" >> "$COMMITS"
echo "2026-06-02T00:00:00Z" >> "$COMMITS"
for i in 1 2 3 4 5 6 7 8 9; do
  echo "2026-08-0${i}T00:00:00Z" >> "$COMMITS"
done
echo "2026-08-10T00:00:00Z" >> "$COMMITS"

OLD="2026-07-01T00:00:00Z"    # predates every commit above  → stale
FRESH="2026-08-11T00:00:00Z"  # postdates every commit above → not stale
# THE CLOCK IS PINNED TOO. The aging bound reads "now"; a harness that read the
# wall clock would move its verdicts with the calendar. One hour after FRESH:
# a row whose only timestamp is FRESH is YOUNG (1h), one at OLD is AGED (41d).
# Exported so every child — fixture runs, stubbed live runs, --selftest — reads
# the same instant. Section (t) sets it per probe where the age is the subject.
export SVW_NOW="2026-08-11T01:00:00Z"

NOGH="$TMP/nogh"; mkdir -p "$NOGH"
run_watch() { # <fixture> [extra args…]
  local fx="$1"; shift
  env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
    bash "$WATCH" --fixture "$fx" --commits "$COMMITS" --spec "$SPEC" \
      --repo FRIKKern/barkpark --baseline '' "$@" 2>&1
}

# One PR row. `entries` is a JSON array of {name, conclusion, completedAt}.
pr_row() { # <number> <mergeable> <mergeStateStatus> <entries json>
  jq -c -n --argjson n "$1" --arg m "$2" --arg s "$3" --argjson e "$4" \
    '{number: $n, mergeable: $m, mergeStateStatus: $s,
      headRefOid: "0123456789abcdef0123456789abcdef01234567",
      updatedAt: "2026-08-01T00:00:00Z",
      statusCheckRollup: [ $e[] | {__typename: "CheckRun", name: .name,
                                   status: "COMPLETED", conclusion: .conclusion,
                                   completedAt: .completedAt,
                                   databaseId: .databaseId, checkSuite: .checkSuite} ]}'
}

# Every required context, all SUCCESS, all completed at <when>.
full_set() { # <when>
  local when="$1" out="[]" c
  for c in "${CTX[@]}"; do
    out="$(jq -c --arg n "$c" --arg t "$when" '. + [{name: $n, conclusion: "SUCCESS", completedAt: $t}]' <<<"$out")"
  done
  printf '%s' "$out"
}

fixture() { # <path> <row json…>  — assembles a PR-list payload
  local path="$1"; shift
  printf '%s\n' "$@" | jq -s -c '.' > "$path"
}

# ═══ (a) a conflicted PR with a stale green IS reported ══════════════════════
section "(a) CONFLICTING + stale green → reported, exit 1"

fixture "$TMP/a.json" "$(pr_row 9001 CONFLICTING DIRTY "$(full_set "$OLD")")"
out="$(run_watch "$TMP/a.json")"; rc=$?
[ "$rc" = "1" ] && ok "exit 1 (red)" || bad "expected exit 1, got $rc"
grep -q "#9001" <<<"$out" && ok "#9001 is named in the verdict" || bad "#9001 missing from the verdict"
grep -q "STALE: ${CTX[0]} passed at $OLD, 10 commit(s)" <<<"$out" \
  && ok "the staleness distance is counted from main's history (10 commits)" \
  || bad "no staleness distance for ${CTX[0]}"

# THE MUTATION: move the same green AFTER every main commit. Nothing else
# changes — same PR, same CONFLICTING state, same required set.
fixture "$TMP/a-fresh.json" "$(pr_row 9001 CONFLICTING DIRTY "$(full_set "$FRESH")")"
out="$(run_watch "$TMP/a-fresh.json")"; rc=$?
[ "$rc" = "0" ] && ok "mutation: a green newer than every main commit is NOT stale (exit 0)" \
  || bad "mutation: expected exit 0 for a fresh green, got $rc — the completedAt comparison does nothing"
grep -q "^ok — no CONFLICTING" <<<"$out" && ok "mutation: the clean verdict says so plainly" || bad "mutation: no clean verdict line"

# ═══ (b) merely BEHIND main is not a defect ══════════════════════════════════
section "(b) MERGEABLE but behind main (strict:false) → NOT reported, exit 0"

fixture "$TMP/b.json" "$(pr_row 9002 MERGEABLE BEHIND "$(full_set "$OLD")")"
out="$(run_watch "$TMP/b.json")"; rc=$?
[ "$rc" = "0" ] && ok "exit 0 — being behind main is what strict:false permits" || bad "expected exit 0, got $rc"
grep -q "RED" <<<"$out" && bad "a merely-behind PR was reported RED" || ok "#9002 is not reported"
grep -q "1 MERGEABLE" <<<"$out" && ok "it is still COUNTED in the population" || bad "the population dropped the mergeable row"

# THE MUTATION, AND IT IS THE ONE THAT MATTERS: the ONLY field that changes is
# mergeable. A verdict that ignores mergeability would pass probe (b) by
# accident — this proves it does not.
fixture "$TMP/b-conflict.json" "$(pr_row 9002 CONFLICTING DIRTY "$(full_set "$OLD")")"
out="$(run_watch "$TMP/b-conflict.json")"; rc=$?
[ "$rc" = "1" ] && ok "mutation: the SAME row flipped to CONFLICTING IS reported (exit 1)" \
  || bad "mutation: expected exit 1 when mergeable flips to CONFLICTING, got $rc — probe (b) proves nothing"

# ═══ (c) newest-per-name, never occurrences-of-SUCCESS ════════════════════════
section "(c) duplicate entries: the occurrence count launders a FAILURE, newest-per-name does not"

# #10722's real shape, reduced: every required context green ONCE, plus a second
# entry for the LAST context that FAILED. Occurrences of SUCCESS = N, which
# reaches the full set. All-of-present = N-1, because that context has an entry
# that is not SUCCESS.
dup="$(jq -c --arg n "${CTX[$((N - 1))]}" --arg t "$OLD" \
        '. + [{name: $n, conclusion: "FAILURE", completedAt: $t}]' <<<"$(full_set "$OLD")")"
fixture "$TMP/c.json" "$(pr_row 9003 CONFLICTING DIRTY "$dup")"
out="$(run_watch "$TMP/c.json")"; rc=$?
grep -q "newest per name (this verdict): 0 " <<<"$out" \
  && ok "newest-per-name says 0 assert a full $N-of-$N" \
  || bad "newest-per-name did not say 0: $(grep 'newest per name' <<<"$out")"
grep -q "occurrences-of-SUCCESS (WRONG): 1 — over-reports by 1 (#9003)" <<<"$out" \
  && ok "the occurrence count is shown reporting 1, and named as the over-report" \
  || bad "the side-by-side counting is missing: $(grep 'occurrences' <<<"$out")"
if grep -qE "(FAILURE\+SUCCESS|SUCCESS\+FAILURE)" <<<"$out"; then
  ok "the laundered FAILURE is printed on the context line, not swallowed"
else
  bad "the duplicate entry's FAILURE never appears in the report"
fi
[ "$rc" = "1" ] && ok "the row is still red on its OTHER stale greens (exit 1)" || bad "expected exit 1, got $rc"

# THE MUTATION: drop the duplicate FAILURE. The two countings must now AGREE.
fixture "$TMP/c-nodup.json" "$(pr_row 9003 CONFLICTING DIRTY "$(full_set "$OLD")")"
out="$(run_watch "$TMP/c-nodup.json")"
grep -q "newest per name (this verdict): 1 " <<<"$out" \
  && grep -q "occurrences-of-SUCCESS (WRONG): 1 — no duplicate-entry rows" <<<"$out" \
  && ok "mutation: without the duplicate, both countings agree at 1 — the gap is the duplicate, not a constant" \
  || bad "mutation: the two countings did not converge when the duplicate was removed"

# ═══ (c2) a PR that was a draft: the draft's red, then the full round's green ═══
section "(c2) the newest result per name decides, not every result on the head"

# Rows in GitHub's order are not in time order: the check suite, then the id, is.
two_rounds() { # <draft's suite> <full round's suite>
  jq -c --argjson d "$1" --argjson f "$2" 'map(. + {databaseId: 1, checkSuite: {databaseId: $f}}) + map(. + {conclusion: "FAILURE", databaseId: 9, checkSuite: {databaseId: $d}})' <<<"$(full_set "$OLD")"
}
fixture "$TMP/c2.json" "$(pr_row 9005 CONFLICTING DIRTY "$(two_rounds 1 2)")"
grep -q "newest per name (this verdict): 1 " <<<"$(run_watch "$TMP/c2.json")" \
  && ok "a draft's old red does not hide the full round's green" || bad "the draft's old red still counts"
fixture "$TMP/c2-red.json" "$(pr_row 9005 CONFLICTING DIRTY "$(two_rounds 2 1)")"
grep -q "newest per name (this verdict): 0 " <<<"$(run_watch "$TMP/c2-red.json")" \
  && ok "a newer red still beats an older green" || bad "an older green hid a newer red"
# Two rounds are more than 100 rows. The reader's own jq joins the two ends of the list, each row once.
jq -n '[{name: "Go gate", databaseId: 1, checkSuite: {databaseId: 1}}, {name: "Go gate", databaseId: 2, checkSuite: {databaseId: 2}}] as $rows
  | {data: {repository: {pullRequest: {commits: {nodes: [{commit: {statusCheckRollup: {contexts: {nodes: $rows[:1]}, tail: {nodes: $rows}}}}]}}}}}' > "$TMP/c2-two-ends.json"
sed -n "/^ROLLUP_NORMALISE_JQ='/,/'$/p" "$WATCH" | sed "1d; s/'$//" > "$TMP/c2.jq"
got="$(jq -c -f "$TMP/c2.jq" "$TMP/c2-two-ends.json" | jq -c 'map(.databaseId)')"
[ "$got" = '[1,2]' ] && ok "rows past the first 100 are read, each once" || bad "rows past the first 100: got $got"

# ═══ (d) PARTIAL coverage: UNKNOWN is a warning row, never an omission ═══════
section "(d) PARTIAL — an UNKNOWN row beside a classified one → warned, never dropped, exit 2"

# This fixture used to be a SINGLE all-UNKNOWN row, which is not the warning
# case at all — it is the BLIND case, and it was asserting exit 2 (a code the
# workflow maps to success). It is split in two: PARTIAL here, where something
# WAS classified and the run can legitimately speak about what it read, and
# TOTAL in (d2), where nothing was.
fixture "$TMP/d.json" \
  "$(pr_row 9004 UNKNOWN UNKNOWN "$(full_set "$OLD")")" \
  "$(pr_row 9010 MERGEABLE CLEAN "$(full_set "$FRESH")")"
out="$(run_watch "$TMP/d.json")"; rc=$?
[ "$rc" = "2" ] && ok "exit 2 — not green, not red: partially classified" || bad "expected exit 2, got $rc"
grep -q "WARNING ROWS" <<<"$out" && ok "a WARNING ROWS block is printed" || bad "no WARNING ROWS block"
grep -q "? #9004" <<<"$out" && ok "#9004 is named — the naive CONFLICTING filter would have dropped it silently" \
  || bad "#9004 was dropped from the report"
grep -q "1 UNKNOWN after re-polling" <<<"$out" && ok "the population counts it as UNKNOWN" || bad "the population hid the UNKNOWN row"
grep -q "^INCONCLUSIVE — classified 1 of 2 open" <<<"$out" \
  && ok "the sentence carries its coverage (classified 1 of 2 open), so the conclusion cannot be read without it" \
  || bad "the partial run's sentence does not carry its coverage: $(grep -E '^(ok|RED|BLIND|INCONCLUSIVE)' <<<"$out")"
grep -q "^ok — no CONFLICTING" <<<"$out" \
  && bad "the clean sentence was printed by a run that left a row unread" \
  || ok "…and the clean sentence is absent while any row went unread"

# THE MUTATION: a red alongside an unknown must still read RED — the warning
# lane must not be able to downgrade a real finding.
fixture "$TMP/d-mixed.json" \
  "$(pr_row 9004 UNKNOWN UNKNOWN "$(full_set "$OLD")")" \
  "$(pr_row 9005 CONFLICTING DIRTY "$(full_set "$OLD")")"
out="$(run_watch "$TMP/d-mixed.json")"; rc=$?
[ "$rc" = "1" ] && ok "mutation: red wins over unknown (exit 1)" || bad "mutation: expected exit 1, got $rc"
grep -q "? #9004" <<<"$out" && ok "mutation: the unknown row is STILL printed next to the red" || bad "mutation: the unknown row vanished once a red existed"

# ═══ (d2) a run that classified NOTHING is BLIND, never green ════════════════
section "(d2) TOTAL — every row UNKNOWN → BLIND, exit 5, and no clean sentence"

# THE DEFECT THIS OWNS. Of the 19 runs this workflow has ever had, exactly one
# push run concluded success: 31311358759, which classified 0 of 39 rows, printed
# `ok — no CONFLICTING pull request is asserting…` and exited 0 via the rc=2 arm
# — 68 seconds before a 23-row RED run on the same tree. The population line and
# all 39 row names DID print; what lied was the SENTENCE and the CONCLUSION,
# which are the only two things a human skimming a green check reads.
fixture "$TMP/d-blind.json" \
  "$(pr_row 9004 UNKNOWN UNKNOWN "$(full_set "$OLD")")" \
  "$(pr_row 9011 UNKNOWN UNKNOWN "$(full_set "$OLD")")"
out="$(run_watch "$TMP/d-blind.json")"; rc=$?
[ "$rc" = "5" ] && ok "exit 5 — 0 of 2 rows classified is BLIND, a code of its own" \
  || bad "expected exit 5 for an all-UNKNOWN population, got $rc — a run that classified nothing still exits through an arm the workflow maps to success"
grep -q "^BLIND — classified 0 of 2 open" <<<"$out" \
  && ok 'the sentence says BLIND and carries "classified 0 of 2 open"' \
  || bad "no BLIND sentence with its coverage: $(grep -E '^(ok|RED|BLIND|INCONCLUSIVE)' <<<"$out")"
grep -q "^ok — no CONFLICTING" <<<"$out" \
  && bad "the clean sentence was printed by a run that classified NOTHING — that is run 31311358759's exact false green, reproduced" \
  || ok "the clean sentence never appears on a blind run"
grep -q "2 open · 0 CONFLICTING · 0 MERGEABLE · 2 UNKNOWN" <<<"$out" \
  && ok "the population line still prints in full (it always did — the fix is the sentence and the conclusion, not the denominator)" \
  || bad "the population line changed shape: $(grep 'open ·' <<<"$out")"
grep -q "? #9004" <<<"$out" && grep -q "? #9011" <<<"$out" \
  && ok "both unread rows are still named individually" || bad "a blind run dropped its rows from the report"

# THE MUTATION: classify ONE of the two rows and nothing else. The blind verdict
# must collapse to the partial one — proving 5 tracks coverage, not row count.
fixture "$TMP/d-blind-one.json" \
  "$(pr_row 9004 UNKNOWN UNKNOWN "$(full_set "$OLD")")" \
  "$(pr_row 9011 MERGEABLE CLEAN "$(full_set "$OLD")")"
out="$(run_watch "$TMP/d-blind-one.json")"; rc=$?
[ "$rc" = "2" ] && ok "mutation: one classified row demotes BLIND to the exit-2 warning" \
  || bad "mutation: expected exit 2 once a row was classified, got $rc — 5 is not tracking coverage"

# The ROUTER must ANSWER a 5, and it must fail the run. Without this arm the
# `*)` fallthrough would call it "not a verdict it defines". The arms moved out
# of the yml and into scripts/stale-verdict-watch-route.sh when the read faults
# were split onto their own check-run name (task-bc902e08cdfd2ee7); the sentences
# are the SAME sentences, and this probe followed them rather than being deleted.
grep -q '::error::BLIND RUN' "$ROUTE" \
  && ok "the router has its own 5) arm and sentence for BLIND" \
  || bad "the router has no BLIND arm — a blind run would fall through to the undefined-verdict branch"
blind_rc=0
bash "$ROUTE" fault 5 >/dev/null 2>&1 || blind_rc=$?
[ "$blind_rc" != 0 ] \
  && ok "…and the router exits $blind_rc on rc=5, so a blind run can no longer conclude success" \
  || bad "the router passes on rc=5 — the blind run still reports green"
grep -q "^#             5 = BLIND" "$WATCH" \
  && ok "the script's own EXIT CODES header documents 5 where the arms are defined" \
  || bad "EXIT CODES header does not document 5"

# Arm 5's copy is NOT arm 1's. An exit-1 stale green cannot clear itself and
# says so; a blind read is transient and the next run re-reads it. Copying arm
# 1's sentence here would teach the reader to ignore a self-clearing alarm.
arm5="$(grep -E '::error::BLIND RUN' "$ROUTE")"
grep -q "keep failing every 30 minutes" <<<"$arm5" \
  && bad "arm 5 repeats arm 1's 'it will keep failing every 30 minutes' — a blind read self-clears on the next poll" \
  || ok "arm 5 does not repeat arm 1's 'keep failing every 30 minutes'"
grep -qi "clears this by itself" <<<"$arm5" && grep -qi "PERSISTS" <<<"$arm5" \
  && ok "…it says the next run re-reads and clears this by itself, and that a PERSISTENT 5 means the read is broken" \
  || bad "arm 5 does not distinguish a transient blind read from a persistently broken one: $arm5"

# ═══ (e) the population is re-derived, never baked ═══════════════════════════
section "(e) the population is derived from the payload at run time"

fixture "$TMP/e.json" \
  "$(pr_row 9006 CONFLICTING DIRTY "$(full_set "$FRESH")")" \
  "$(pr_row 9007 MERGEABLE CLEAN "$(full_set "$FRESH")")" \
  "$(pr_row 9008 MERGEABLE CLEAN "$(full_set "$FRESH")")"
out="$(run_watch "$TMP/e.json")"
grep -q "3 open · 1 CONFLICTING · 2 MERGEABLE · 0 UNKNOWN" <<<"$out" \
  && ok "the counts follow the payload (3/1/2/0)" \
  || bad "the population line did not follow the payload: $(grep 'open ·' <<<"$out")"
grep -qE "(^|[^0-9])(40|22) open" <<<"$out" && bad "a baked live number leaked into a fixture run" \
  || ok "no live number is baked into the verdict"

# ═══ (f) the partial class the N-of-N framing hides ══════════════════════════
section "(f) a PR where required contexts NEVER RENDERED is not laundered into 'clean'"

one="$(jq -c --arg n "${CTX[0]}" --arg t "$OLD" -n '[{name: $n, conclusion: "SUCCESS", completedAt: $t}]')"
fixture "$TMP/f.json" "$(pr_row 9009 CONFLICTING DIRTY "$one")"
out="$(run_watch "$TMP/f.json")"
grep -q "PARTIAL CLASS (the $N-of-$N framing hides these): #9009 1-of-1 rendered" <<<"$out" \
  && ok "the 1-of-1 class (#6057/#6086's shape) is called out separately" \
  || bad "the partial class was not reported: $(grep 'PARTIAL' <<<"$out")"
grep -q "NEVER RENDERED" <<<"$out" && ok "the absent contexts are printed as NEVER RENDERED" || bad "absent contexts were not disclosed"

# ═══ (g) the workflow's own discipline ═══════════════════════════════════════
section "(g) the workflow file cannot launder its own scream"

grep -qE '^[[:space:]]*continue-on-error' "$WF" && bad "continue-on-error appears in $WF — a scream nobody is paged for is not a scream" \
  || ok "no continue-on-error anywhere in the workflow"
grep -qE '^\s*- cron: "\*/30 \* \* \* \*"' "$WF" && ok "level-triggered: */30 cron" || bad "no */30 cron — this would be an edge trigger"
grep -q "workflow_dispatch:" "$WF" && ok "workflow_dispatch is available for an on-demand read" || bad "no workflow_dispatch"
grep -q "if: github.event_name != 'pull_request'" "$WF" \
  && ok "the watch job never renders on a PR head, so its name can never enter the required set" \
  || bad "the watch job lacks the pull_request guard"
grep -q "pull-requests: read" "$WF" && ok "permissions carry pull-requests: read (the read this verdict needs)" || bad "no pull-requests: read in permissions"
grep -q "checks: read" "$WF" && ok "permissions carry checks: read" || bad "no checks: read in permissions"
grep -q "contents: read" "$WF" && ok "permissions carry contents: read" || bad "no contents: read in permissions"

# The contended file. cchi-w60-main-gate-watch-push-arm-cannot-win has a live
# builder inside main-gate-watch.yml; this slice must not have touched it.
# `command -v git` and the file existing are NOT enough: inside a `git archive`
# extraction both hold and there is still no repository, so `git diff` exits 128
# and the else-branch accused this slice of touching a file it cannot even see
# the history of (measured: 52 passed / 1 failed from an archive, 53 / 0 from a
# checkout). The absence of a worktree is now STATED rather than assumed.
if command -v git >/dev/null 2>&1 && [ -f "$CONTENDED" ] \
   && git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  if git -C "$REPO_ROOT" diff --quiet HEAD -- ".github/workflows/main-gate-watch.yml" 2>/dev/null; then
    ok "the contended .github/workflows/main-gate-watch.yml is untouched by this slice"
  else
    bad "this slice modified the CONTENDED main-gate-watch.yml — that is the co-scoped-fixes trap"
  fi
else
  ok "contended-file probe SKIPPED: $REPO_ROOT carries no git worktree (an archive extraction has no history to diff against) — this is a skip, not a pass of the check"
fi

# ═══ (h) the doc records the present-but-stale-pass case ═════════════════════
section "(h) docs/ops/merge-gates.md carries the present-but-stale-pass case"

if grep -qi "stale" "$DOC" && grep -q "stale-verdict-watch" "$DOC"; then
  ok "merge-gates.md names the stale-pass case and points at this watch"
else
  bad "merge-gates.md does not carry the present-but-stale-pass case"
fi

# ═══ (j) the compute fault does not wear the credential fault's name ═════════
section "(j) rc=3 is credential/spec ONLY; the compute fault has its own code"

# For one release EVERY fault returned 3, and the workflow answered all of them
# with "this run's credential cannot read the pull-request list". The 380 KB
# E2BIG death was reported that way while the credential had just read 40 PRs
# perfectly. Not one of the probes above ever exercised exit 3 — the arm that
# mis-fired was the single arm with no mutation proof. These two probes are that
# proof, and they are what makes the split observable rather than merely typed.

# j: an unreadable SPEC is a spec fault → 3, and it says so.
out="$(run_watch "$TMP/a.json" --spec "$TMP/no-such-spec.json")"; rc=$?
[ "$rc" = "3" ] && ok "an unreadable spec exits 3 (configuration)" || bad "expected exit 3 for an unreadable spec, got $rc"
grep -q "cannot read the required-check spec" <<<"$out" \
  && ok "…and names the spec, not the payload" || bad "the spec fault did not name the spec: $out"

# j: a payload that was READ but cannot be parsed is a COMPUTE fault → 4.
printf 'this is not json, and it is 100%% readable\n' > "$TMP/j-broken.json"
out="$(run_watch "$TMP/j-broken.json")"; rc=$?
[ "$rc" = "4" ] && ok "an unparseable payload exits 4 (compute), NOT 3" \
  || bad "expected exit 4 for an unparseable payload, got $rc — the compute fault is still wearing the credential fault's code"
grep -q "COMPUTE FAULT" <<<"$out" && ok "…and the sentence says COMPUTE FAULT" || bad "no COMPUTE FAULT sentence: $out"
grep -qiE "credential (can|could) ?not|cannot (read|list) (the )?pull.request" <<<"$out" \
  && bad "the compute fault still claims the credential could not read — that is the exact false sentence this slice removes" \
  || ok "…and never claims the credential could not read (it had just read the payload)"
grep -qE "was READ \([0-9]+ bytes\)" <<<"$out" \
  && ok "…and reports the bytes it successfully read, so 'it could not read' is refutable from the log" \
  || bad "the compute fault does not report the payload size: $out"

# The two codes must be documented where they are defined, or the doc drifts
# off the arms exactly as it did before.
grep -q "^#             4 = COMPUTE fault" "$WATCH" && ok "the script's own EXIT CODES header documents 4" \
  || bad "EXIT CODES header does not document 4"
grep -q "^#             3 = CONFIGURATION fault" "$WATCH" && ok "…and still documents 3 as configuration" \
  || bad "EXIT CODES header lost its 3"
case "$(route_say fault 4)" in
  *"::error::COMPUTE FAULT"*) ok "the router has its own arm and sentence for 4" ;;
  *) bad "the router has no 4 arm — an undefined-verdict fallthrough would call it 'not a verdict it defines'" ;;
esac
case "$(route_say fault 3)" in
  *"::error::CONFIGURATION FAULT"*credential*) ok "…and the 3 arm still speaks about the credential" ;;
  *) bad "the router lost its 3 arm, or it stopped naming the credential: $(route_say fault 3)" ;;
esac

# ═══ (k) the payload is too big for argv, on BOTH kernels, and still computes ═
section "(k) a payload above Linux MAX_ARG_STRLEN *and* macOS's total argv still computes"

# THE BUG THIS OWNS. scripts/stale-verdict-watch.sh:286 used to hand the whole
# PR list to jq as ONE argv word. Linux caps a single argv string at
# MAX_ARG_STRLEN = 32 * PAGE_SIZE = 131072 bytes — independent of ARG_MAX
# (2097152 on the same box), which is why the number an author checks says
# there is room. The live 380699-byte payload was 2.9x over, execve failed
# E2BIG, and every Linux run of this watch died before it classified anything.
#
# A 200 KB fixture would pass vacuously on a developer's Mac, which has no
# per-argument cap — that blind spot is exactly how this shipped. So the bound
# here is 1.1 MiB: above Linux's per-arg cap AND above macOS's ~1 MiB TOTAL
# argv, so the probe is able to fail on both kernels. It is GENERATED, never
# committed, and it asserts its own size so quietly shrinking it is a failure.
MAX_ARG_STRLEN=131072
SCALE_MIN=1153434   # 1.1 MiB
BIG="$TMP/k-big.json"
BIG_COMMITS="$TMP/k-commits.txt"

# Realistic bulk: the required set (some rows stale, some fresh) plus the long
# tail of non-required check runs a real PR carries.
rows=140
while :; do
  jq -c -n --argjson req "$(printf '%s\n' "${CTX[@]}" | jq -R . | jq -s -c .)" \
     --arg old "$OLD" --arg fresh "$FRESH" --argjson rows "$rows" '
    [ range(0; $rows) as $i
      | { number: (20000 + $i),
          mergeable: (if $i % 4 == 0 then "CONFLICTING" else "MERGEABLE" end),
          mergeStateStatus: (if $i % 4 == 0 then "DIRTY" else "CLEAN" end),
          headRefOid: ("0123456789abcdef0123456789abcdef" + (1000000 + $i | tostring)),
          updatedAt: "2026-08-01T00:00:00Z",
          statusCheckRollup:
            ( [ $req[] | { __typename: "CheckRun", name: ., status: "COMPLETED",
                           conclusion: "SUCCESS",
                           completedAt: (if $i % 4 == 0 then $old else $fresh end),
                           detailsUrl: "https://github.com/FRIKKern/barkpark/actions/runs/00000000000/job/00000000000" } ]
              + [ range(0; 44) as $k
                  | { __typename: "CheckRun",
                      name: ("advisory-context-\($k)-a-realistically-long-workflow-job-name"),
                      status: "COMPLETED", conclusion: "SUCCESS",
                      completedAt: $fresh,
                      detailsUrl: "https://github.com/FRIKKern/barkpark/actions/runs/00000000000/job/00000000000" } ] ) } ]' \
    > "$BIG"
  [ "$(wc -c < "$BIG" | tr -d ' ')" -ge "$SCALE_MIN" ] && break
  rows=$((rows * 2))
  [ "$rows" -gt 20000 ] && break
done

# The commits payload was the SECOND argv word (`--argjson commits`): 6901 bytes
# at COMMIT_PAGES=3 today, breaching the same ceiling at roughly
# COMMIT_PAGES >= 54. It is moved off argv too, so it is sized past the cap here.
: > "$BIG_COMMITS"
i=0
while [ "$i" -lt 9000 ]; do
  printf '2026-07-%02dT%02d:%02d:00Z\n' $(( (i % 28) + 1 )) $(( (i / 60) % 24 )) $(( i % 60 )) >> "$BIG_COMMITS"
  i=$((i + 1))
done

big_bytes="$(wc -c < "$BIG" | tr -d ' ')"
commit_bytes="$(wc -c < "$BIG_COMMITS" | tr -d ' ')"
[ "${big_bytes:-0}" -ge "$SCALE_MIN" ] \
  && ok "the generated PR payload is ${big_bytes}B ≥ ${SCALE_MIN}B — over Linux's ${MAX_ARG_STRLEN}B per-arg cap AND over macOS's ~1 MiB total argv" \
  || bad "the scale fixture is only ${big_bytes}B — below the ${SCALE_MIN}B bound this probe exists to cross"
[ "${commit_bytes:-0}" -gt "$MAX_ARG_STRLEN" ] \
  && ok "the generated commits payload is ${commit_bytes}B — over the ${MAX_ARG_STRLEN}B per-arg cap too (the second argv word)" \
  || bad "the commits fixture is only ${commit_bytes}B — it does not cross the cap"

out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
        bash "$WATCH" --fixture "$BIG" --commits "$BIG_COMMITS" --spec "$SPEC" \
          --repo FRIKKern/barkpark 2>&1)"; rc=$?
grep -qi "Argument list too long" <<<"$out" \
  && bad "execve E2BIG: a payload still travels by argv (this is the original defect, reproduced)" \
  || ok "no 'Argument list too long' — nothing large travels by argv any more"
[ "$rc" = "1" ] \
  && ok "the verdict COMPUTES over the oversized payload and reds on its stale greens (exit 1)" \
  || bad "expected exit 1 over the scale fixture, got $rc — on Linux the pre-fix script died here with a false credential message"
conf=$(( (rows + 3) / 4 ))
grep -q "$rows open · $conf CONFLICTING" <<<"$out" \
  && ok "…over the WHOLE population ($rows open · $conf CONFLICTING), not a truncated prefix" \
  || bad "the population line does not match the generated fixture: $(grep 'open ·' <<<"$out")"
grep -q "STALE: ${CTX[0]} passed at $OLD" <<<"$out" \
  && ok "…and the staleness distance is measured against the oversized commit history" \
  || bad "no staleness line over the scale fixture"

# THE TRANSPORT ITSELF, asserted structurally: a future edit that puts either
# payload back on the command line reds here even where the kernel would allow
# it (a Mac, a small population), which is the case this watch could not see.
grep -qE -- '^[^#]*--argjson (prs|commits) ' "$WATCH" \
  && bad "a payload is back on argv (--argjson prs/commits) — that is the E2BIG defect returning" \
  || ok "no payload travels by --argjson; only small scalars do"
grep -q -- '--slurpfile prs_in' "$WATCH" && grep -q -- '--slurpfile commits_in' "$WATCH" \
  && ok "both payloads travel by --slurpfile from a file (honest-gates D44's ratified idiom)" \
  || bad "the payloads are not on --slurpfile"

# ═══ (l) rc=2's overload is split into 6 = UNREACHABLE and 7 = DISTANCE ══════
section "(l) transport silence gets its own codes — (e) exit 6, (f) exit 7, (g) the workflow answers both"

# THE DEFECT THIS OWNS (charter D513). rc=2 returned from THREE conditions of
# two different kinds, and the workflow mapped all three to exit 0: the PR list
# never being read at all (zero coverage), main's commit history never being
# read (population known, distance unknown), and the genuine "some rows are
# still UNKNOWN" warning — the only one the rc=2 sentence ever described.
# Both silences reproduce with nothing but a PATH that has no `gh` on it, which
# is what run_watch already builds. The letters (e)/(f)/(g) here are the ones
# the slice brief names; the earlier sections in this file use them for their
# own probes, so they are qualified as (l-e)/(l-f)/(l-g) rather than colliding.

# (l-e) NO --fixture: every poll must reach `gh`, which is not on PATH.
out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" SVW_RETRY_SLEEP="0 0 0" \
        bash "$WATCH" --spec "$SPEC" --repo FRIKKern/barkpark --attempts 1 2>&1)"; rc=$?
[ "$rc" = "6" ] && ok "(l-e) the pull-request list being unreadable exits 6 (UNREACHABLE), not the rc=2 warning the workflow maps to success" \
  || bad "(l-e) expected exit 6 when the PR list was never read, got $rc — a run with ZERO coverage still leaves through the partial-coverage warning"
grep -q "UNREACHABLE" <<<"$out" && ok "(l-e) …and says UNREACHABLE, naming the zero coverage" \
  || bad "(l-e) no UNREACHABLE sentence: $out"
grep -qi "classified nothing" <<<"$out" \
  && ok "(l-e) …and states it classified nothing, so the log cannot be read as a clean population" \
  || bad "(l-e) the unreachable sentence does not say it classified nothing: $out"

# (l-f) --fixture PRESENT, --commits omitted: the population is read from the
# fixture and only the commits call reaches the absent `gh`.
out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
        bash "$WATCH" --fixture "$TMP/a.json" --spec "$SPEC" --repo FRIKKern/barkpark 2>&1)"; rc=$?
[ "$rc" = "7" ] && ok "(l-f) an unreadable commit history exits 7 (DISTANCE UNREADABLE), a different code from the unreadable population" \
  || bad "(l-f) expected exit 7 when only main's commit history was unreadable, got $rc"
grep -q "DISTANCE UNREADABLE" <<<"$out" && ok "(l-f) …and says DISTANCE UNREADABLE" \
  || bad "(l-f) no DISTANCE UNREADABLE sentence: $out"
grep -q "^ok — no CONFLICTING" <<<"$out" \
  && bad "(l-f) a run that could not measure any distance printed the clean sentence — that is the manufactured clean verdict this early return exists to prevent" \
  || ok "(l-f) …and never prints the clean sentence: the early return did not fall through into an empty commit window"

# The fall-through this must never become: with an empty commit history every
# `since` is 0 and MIN_COMMITS=1 drops every stale green. Proven by handing the
# script an EMPTY commits fixture — the same state a fall-through would produce
# — over the fixture that reds at exit 1 with a real history.
: > "$TMP/l-empty-commits.txt"
# The AGE arm is held out of this one probe (a 100-year bound): the row is 41
# days old and would red rc 10 on its own, which says nothing about the stale
# arm's fall-through — the thing this probe measures.
out="$(run_watch "$TMP/a.json" --commits "$TMP/l-empty-commits.txt" --max-conflict-age-hours 876000)"; rc=$?
[ "$rc" = "0" ] \
  && ok "(l-f) an EMPTY commit window turns the same red fixture green (exit 0) — which is exactly why 7 returns early instead of continuing" \
  || bad "(l-f) expected exit 0 over an empty commit window (got $rc); if that is no longer the fall-through outcome, re-derive why 7 must return early"

# (l-g) an argument fault must not wear transport silence's name either.
out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
        bash "$WATCH" --spec "$SPEC" --repo FRIKKern/barkpark --attempts 0 2>&1)"; rc=$?
[ "$rc" = "3" ] && ok "(l-g) --attempts 0 exits 3 at the argv parse (configuration), not silently through the transport code" \
  || bad "(l-g) expected exit 3 for --attempts 0, got $rc — a run that never polled reported itself as a run that was not answered"
grep -q -- "--attempts must be at least 1" <<<"$out" \
  && ok "(l-g) …and the error line names the ARGUMENT; it used to print the transport sentence ('could not list pull requests after 0 attempts'), blaming a read that never happened" \
  || bad "(l-g) --attempts 0 did not name the argument: '$out'"
out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" \
        bash "$WATCH" --spec "$SPEC" --repo FRIKKern/barkpark --attempts three 2>&1)"; rc=$?
[ "$rc" = "3" ] && grep -q -- "--attempts must be a positive integer" <<<"$out" \
  && ok "(l-g) a non-numeric --attempts exits 3 and names the argument" \
  || bad "(l-g) a non-numeric --attempts did not exit 3 with a message: rc=$rc '$out'"

# (l-g) the workflow must ANSWER both codes, and both must FAIL the run. This
# is the half of the defect the script alone cannot fix: rc=2 was mapped to
# exit 0 under a sentence that itself reads "That is a SILENCE, not a green."
arm6="$(route_say fault 6)"
arm7="$(route_say fault 7)"
case "$arm6" in
  *"::error::UNREACHABLE"*) ok "(l-g) the router has its own 6 arm for UNREACHABLE" ;;
  *) bad "(l-g) the router has no 6 arm — an unreachable run would fall through to the undefined-verdict branch" ;;
esac
[ "$(route_exit fault 6)" = 1 ] && ok "(l-g) …and arm 6 exits 1" \
  || bad "(l-g) arm 6 does not exit 1 — a run that read nothing still reports green"
case "$arm7" in
  *"::error::DISTANCE UNREADABLE"*) ok "(l-g) the router has its own 7 arm for DISTANCE UNREADABLE" ;;
  *) bad "(l-g) the router has no 7 arm" ;;
esac
[ "$(route_exit fault 7)" = 1 ] && ok "(l-g) …and arm 7 exits 1" \
  || bad "(l-g) arm 7 does not exit 1"
grep -qi "poll budget" <<<"$arm6" && grep -qi "commits api" <<<"$arm7" \
  && ok "(l-g) the two arms name DIFFERENT remedies (the poll budget vs the commits API) — which is why they are two codes" \
  || bad "(l-g) the 6 and 7 arms do not name distinct remedies: 6='$arm6' 7='$arm7'"
grep -qi "credential" <<<"$arm7" && grep -qi "that read worked" <<<"$arm7" \
  && ok "(l-g) …and arm 7 refuses the credential explanation, because the PR read succeeded" \
  || bad "(l-g) arm 7 does not rule out a credential fault on the PR read: $arm7"

# Arm 2 keeps its exit 0 — it is the genuine partial-coverage warning — but it
# must no longer claim to cover the read that never happened.
arm2="$(route_say verdict 2)"
grep -q "could not be read" <<<"$arm2" \
  && bad "arm 2 still says the pull-request list could not be read — that condition is exit 6 now, and arm 2 concludes SUCCESS" \
  || ok "arm 2 no longer claims to cover an unread pull-request list"
[ "$(route_exit verdict 2)" = 0 ] && ok "…and arm 2 keeps exit 0: partial coverage really is a warning" \
  || bad "arm 2 no longer exits 0: $arm2"

# The codes must be documented where they are defined, or the header drifts off
# the arms exactly as the 3/4 split did before it.
grep -q "^#             6 = UNREACHABLE" "$WATCH" && ok "the script's EXIT CODES header documents 6" \
  || bad "EXIT CODES header does not document 6"
grep -q "^#             7 = DISTANCE UNREADABLE" "$WATCH" && ok "…and documents 7" \
  || bad "EXIT CODES header does not document 7"
grep -q "^#             2 = no red, but SOME rows stayed UNKNOWN after re-polling while" "$WATCH" \
  && ok "…and 2's wording is TIGHTENED to partial coverage, which is all it still means" \
  || bad "the EXIT CODES header still describes 2 loosely enough to re-absorb the silences"

# ═══ (m) the TREND: the red carries its movement, and an unread run is UNREAD ═
section "(m) trend — the count's movement since the last READ run (dr-w29)"

# THE DEFECT THIS OWNS. The watch's red printed the same sentence at 3 reported
# rows and at 30, with no way to tell a growing backlog from a stuck one — and
# any notion of "unchanged since last run" would silently have compared against
# runs that never read (cancelled mid-poll, or BLIND). The trend's baseline is
# the last READ line of a state file; a run that did not read leaves a dangling
# START, which is COUNTED and SAID as UNREAD, never treated as a baseline.
# Everything below runs under run_watch's gh-stripped PATH: the trend makes no
# network call, ever.

# (m1) no state file: the trend states its own absence, and no baseline is invented.
out="$(run_watch "$TMP/a.json")"; rc=$?
grep -q "TREND: no state file configured" <<<"$out" \
  && ok "(m1) with no state file the trend says so — movement is UNKNOWN, not zero" \
  || bad "(m1) no absence sentence without a state file: $out"

# (m2) a red run carries count + movement against the last READ baseline.
ST="$TMP/m-state-baseline.txt"
printf 'READ 2026-08-10T00:00:00Z reported=3 classified=5 open=5\n' > "$ST"
out="$(run_watch "$TMP/a.json" --state-file "$ST")"; rc=$?
[ "$rc" = "1" ] && ok "(m2) the trend does not change the verdict (still exit 1)" \
  || bad "(m2) expected exit 1, got $rc"
grep -q "TREND: reported 1 — was 3 at 2026-08-10T00:00:00Z (moved -2 since the last READ run)" <<<"$out" \
  && ok "(m2) the red carries the count AND its movement — a shrinking backlog reads as -2" \
  || bad "(m2) no movement line against the READ baseline: $out"
grep -q "^READ .* reported=1 " <<<"$(cat "$ST")" \
  && ok "(m2) …and this run, which READ, appended its own READ line for the next baseline" \
  || bad "(m2) the reading run left no READ line: $(cat "$ST")"

# (m3) a CANCELLED predecessor is a dangling START: counted UNREAD, never a baseline.
ST="$TMP/m-state-cancelled.txt"
printf 'READ 2026-08-10T00:00:00Z reported=1 classified=5 open=5\nSTART 2026-08-10T06:00:00Z\n' > "$ST"
out="$(run_watch "$TMP/a.json" --state-file "$ST")"; rc=$?
grep -q "1 intervening run(s) went UNREAD (cancelled, blind, or unreachable) and are counted UNREAD, never as unchanged" <<<"$out" \
  && ok "(m3) the cancelled run's dangling START is counted UNREAD, in those words" \
  || bad "(m3) the dangling START was not counted UNREAD: $out"
grep -q "was 1 at 2026-08-10T00:00:00Z (moved +0" <<<"$out" \
  && ok "(m3) …and the baseline is the READ run behind it, so +0 is measured against a real read" \
  || bad "(m3) the baseline is not the last READ run: $out"

# (m4) a BLIND run (exit 5) writes START and NO READ — end to end, not seeded:
# the next run counts it UNREAD instead of comparing against it.
ST="$TMP/m-state-blind.txt"
printf 'READ 2026-08-10T00:00:00Z reported=1 classified=5 open=5\n' > "$ST"
out="$(run_watch "$TMP/d-blind.json" --state-file "$ST")"; rc=$?
[ "$rc" = "5" ] && ok "(m4) the blind run still exits 5 with the state file in play" \
  || bad "(m4) expected exit 5, got $rc"
grep -q '^START ' "$ST" && ! grep -q 'reported=0' "$ST" \
  && ok "(m4) the blind run left a START and no READ — zero coverage never becomes a baseline" \
  || bad "(m4) the blind run's state write is wrong: $(cat "$ST")"
out="$(run_watch "$TMP/a.json" --state-file "$ST")"; rc=$?
grep -q "1 intervening run(s) went UNREAD" <<<"$out" \
  && ok "(m4) …and the next run counts the blind run UNREAD, baselined on the READ before it" \
  || bad "(m4) the blind run was not counted UNREAD by its successor: $out"

# (m5) no READ line at all: the trend refuses to compare rather than inventing 0.
ST="$TMP/m-state-noread.txt"
printf 'START 2026-08-10T06:00:00Z\n' > "$ST"
out="$(run_watch "$TMP/a.json" --state-file "$ST")"; rc=$?
grep -q "TREND: no READ baseline yet — 1 earlier run(s) left a START with no READ" <<<"$out" \
  && ok "(m5) with only dangling STARTs the trend refuses a baseline and counts them UNREAD" \
  || bad "(m5) no honest no-baseline arm: $out"

# ═══ (n) THE RATCHET: the pin, and the two arms that can still fail ══════════
#
# This watch was RED on every scheduled run from 2026-08-08 to 2026-09-01,
# mostly about ONE pull request. A check that fails identically for three weeks
# cannot warn about the next one. The probes below are the ones that decide
# whether the ratchet ADDED a mechanism or just added silence: the pin must
# fail on a NOVEL row, and it must fail when a pinned row HEALS — otherwise it
# is an allowlist that can only grow.
section "(n) the pinned baseline: NOVEL fails, KNOWN warns, HEALED fails"

NB="$TMP/n-baseline"
HEAD_PIN="0123456789abcdef0123456789abcdef01234567"   # pr_row's fixed head
: > "$NB.empty"
printf '9001 %s 2026-08-01 pinned by the harness to prove KNOWN does not fail the run\n' \
  "${HEAD_PIN:0:9}" > "$NB.pinned"

# (n1) the pre-ratchet behaviour, unchanged: nothing pinned → the row is NOVEL.
out="$(run_watch "$TMP/a.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "1" ] && ok "(n1) with an EMPTY pin a stale conflicted row is NOVEL and exits 1" \
  || bad "(n1) expected exit 1 with an empty pin, got $rc"
grep -q "NOVEL  1 — #9001" <<<"$out" && ok "(n1) …and it is named NOVEL" \
  || bad "(n1) the row was not classified NOVEL: $out"

# (n2) the same row, pinned: exit 0 — and STILL PRINTED. A pin that hid the
# row would trade a red that cannot warn for a green that cannot inform.
out="$(run_watch "$TMP/a.json" --baseline "$NB.pinned")"; rc=$?
[ "$rc" = "0" ] && ok "(n2) a pinned row is KNOWN and the run exits 0" \
  || bad "(n2) expected exit 0 for a pinned row, got $rc"
grep -q "KNOWN  1 — #9001" <<<"$out" && ok "(n2) …counted KNOWN" || bad "(n2) not counted KNOWN: $out"
grep -q "^  #9001 " <<<"$out" \
  && ok "(n2) …and the row is still printed in full: the debt stays visible in a green run" \
  || bad "(n2) the pinned row was hidden from the report: $out"
grep -q "STALE: ${CTX[0]} passed at $OLD" <<<"$out" \
  && ok "(n2) …with its staleness distance intact" \
  || bad "(n2) the pinned row lost its staleness detail: $out"

# (n3) THE ADD ARM. A pin must not cover a pull request it does not name.
fixture "$TMP/n-two.json" \
  "$(pr_row 9001 CONFLICTING DIRTY "$(full_set "$OLD")")" \
  "$(jq -c '.headRefOid = "feedfacefeedfacefeedfacefeedfacefeedface"' \
       <<<"$(pr_row 9002 CONFLICTING DIRTY "$(full_set "$OLD")")")"
out="$(run_watch "$TMP/n-two.json" --baseline "$NB.pinned")"; rc=$?
[ "$rc" = "1" ] && ok "(n3) a NEW conflicted row beside a pinned one still exits 1" \
  || bad "(n3) expected exit 1 with one pinned and one novel row, got $rc"
grep -q "NOVEL  1 — #9002" <<<"$out" && ok "(n3) …and only the unpinned #9002 is novel" \
  || bad "(n3) the novel row was not isolated from the pinned one: $out"

# (n4) THE SHRINK ARM — and the reason this is a ratchet and not an allowlist.
# The pinned PR is gone from the population: the run FAILS until the line goes.
echo "[]" > "$TMP/n-empty.json"
out="$(run_watch "$TMP/n-empty.json" --baseline "$NB.pinned")"; rc=$?
[ "$rc" = "8" ] && ok "(n4) a pinned entry that stopped reporting exits 8 — the baseline must shrink" \
  || bad "(n4) expected exit 8 when a pin healed, got $rc"
grep -q "HEALED 1 — #9001" <<<"$out" && ok "(n4) …#9001 is named HEALED" || bad "(n4) #9001 not named HEALED: $out"
grep -q "DELETE its line from the baseline" <<<"$out" \
  && ok "(n4) …with the exact remedy printed" || bad "(n4) no shrink instruction: $out"

# (n5) …and the SAME empty population with an EMPTY pin is a clean 0. Without
# this, (n4)'s red could be "any empty population reds" rather than "a pin
# healed", which is a different claim.
out="$(run_watch "$TMP/n-empty.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "0" ] && ok "(n5) the same empty population with an EMPTY pin exits 0 — (n4) reds on the PIN, not on emptiness" \
  || bad "(n5) an empty population with an empty pin exited $rc"

# (n6) AN UNCLASSIFIED PINNED ROW IS NOT A HEALED ONE. GitHub answers UNKNOWN
# for rows it has not recomputed; if that emptied the baseline, a flaky read
# would delete the debt and the next run would re-report it as novel forever.
fixture "$TMP/n-unknown.json" "$(pr_row 9001 UNKNOWN null "$(full_set "$OLD")")"
out="$(run_watch "$TMP/n-unknown.json" --baseline "$NB.pinned")"; rc=$?
[ "$rc" = "5" ] && ok "(n6) an all-UNKNOWN population is BLIND (5), never a baseline-drift verdict" \
  || bad "(n6) expected exit 5 when the only row went UNKNOWN, got $rc"
grep -q "UNREAD 1 — #9001" <<<"$out" && ok "(n6) …the pinned row is counted UNREAD" \
  || bad "(n6) an unclassified pinned row was not held out of the healed set: $out"
grep -q "HEALED 0" <<<"$out" && ok "(n6) …and HEALED stays empty on a read that did not happen" \
  || bad "(n6) healed was non-empty on an unread row: $out"

# (n7) THE PIN IS KEYED ON THE HEAD, NOT THE NUMBER. A push gives the PR a new
# head and a freshly-dispatched verdict; the old line covers a tree that no
# longer exists and must not launder the new one.
fixture "$TMP/n-moved.json" \
  "$(jq -c '.headRefOid = "99999999abcdef0123456789abcdef0123456789"' \
       <<<"$(pr_row 9001 CONFLICTING DIRTY "$(full_set "$OLD")")")"
out="$(run_watch "$TMP/n-moved.json" --baseline "$NB.pinned")"; rc=$?
[ "$rc" = "1" ] && ok "(n7) a pinned NUMBER at a new HEAD is novel and exits 1" \
  || bad "(n7) expected exit 1 when the pinned head moved, got $rc"
grep -q "is PINNED at head ${HEAD_PIN:0:9} and is reported at head" <<<"$out" \
  && ok "(n7) …and the message says the pin describes a different tree" \
  || bad "(n7) no head-moved explanation: $out"

# (n8) GROWING THE FILE COSTS A SENTENCE. A pin with no written reason is a
# configuration fault, not a warning — the reason IS the cost of the pin.
printf '9001 %s 2026-08-01\n' "${HEAD_PIN:0:9}" > "$NB.noreason"
out="$(run_watch "$TMP/a.json" --baseline "$NB.noreason")"; rc=$?
[ "$rc" = "3" ] && ok "(n8) a reasonless pin is refused (3), never silently honoured" \
  || bad "(n8) expected exit 3 for a reasonless pin, got $rc"

# (n9) A --baseline THAT CANNOT BE OPENED IS A TYPO, NOT AN EMPTY PIN. The
# permissive reading would disarm the shrink arm on a misspelling.
out="$(run_watch "$TMP/a.json" --baseline "$TMP/n-does-not-exist")"; rc=$?
[ "$rc" = "3" ] && ok "(n9) an unopenable --baseline is refused (3), never treated as empty" \
  || bad "(n9) expected exit 3 for a missing --baseline, got $rc"

# (n10) THE COMMITTED FILE PARSES, and every line in it carries a reason. A
# baseline that only the harness's own fixtures can parse governs nothing.
BASE_REAL="$REPO_ROOT/scripts/stale-verdict-watch.baseline"
if [ -f "$BASE_REAL" ]; then
  ok "(n10) the committed baseline exists at scripts/stale-verdict-watch.baseline"
  out="$(run_watch "$TMP/n-empty.json" --baseline "$BASE_REAL" 2>&1)"; rc=$?
  [ "$rc" != "3" ] \
    && ok "(n10) …and the shipped file parses (exit $rc, not a 3 configuration fault)" \
    || bad "(n10) the committed baseline does not parse: $out"
else
  bad "(n10) the committed baseline is missing — the default pin path is unreadable"
fi

# ═══ (o) the script's own --selftest, and proof it can lose ══════════════════
section "(o) --selftest is a prover, not a decoration"

out="$(bash "$WATCH" --selftest 2>&1)"; rc=$?
[ "$rc" = "0" ] && ok "(o) --selftest passes on the shipped ratchet" || bad "(o) --selftest failed: $out"
grep -qE "^── stale-verdict-watch --selftest: [0-9]+ passed, 0 failed ──$" <<<"$out" \
  && ok "(o) …and prints a real pass/fail count" || bad "(o) no pass/fail count from --selftest: $out"
sel_n="$(sed -n 's/^── stale-verdict-watch --selftest: \([0-9][0-9]*\) passed.*/\1/p' <<<"$out" | tail -1)"
[ "${sel_n:-0}" -ge 12 ] \
  && ok "(o) …over ${sel_n} assertions, so the count is not a vacuous zero" \
  || bad "(o) --selftest reported only ${sel_n:-0} passing assertions"

# THE ONE THAT MATTERS: break one arm of the partition and --selftest must go
# RED. A selftest that cannot lose proves nothing about the ratchet it guards,
# and each mutation is refused outright if its sed matched nothing — so a
# reflow of the jq turns a silently-vacuous mutant into a loud one.
for mut in pin-any never-healed head-blind; do
  out="$(SVW_MUTATE="$mut" bash "$WATCH" --selftest 2>&1)"; rc=$?
  [ "$rc" != "0" ] \
    && ok "(o) --selftest LOSES under SVW_MUTATE=$mut (exit $rc)" \
    || bad "(o) --selftest passed with the ratchet mutated ($mut) — it cannot lose: $out"
  grep -q "matched nothing in RATCHET_JQ" <<<"$out" \
    && bad "(o) the $mut mutation matched nothing — the mutant is the original, so that probe is vacuous" \
    || ok "(o) …and the $mut mutation actually applied to the program"
done

# AND THE MUTATION SWITCH IS UNREACHABLE FROM A REAL RUN. An env var that can
# disarm a gate in production is a worse defect than the one it tests for.
out="$(SVW_MUTATE=pin-any run_watch "$TMP/a.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "1" ] \
  && ok "(o) an ambient SVW_MUTATE is IGNORED by a normal run (still exit 1)" \
  || bad "(o) SVW_MUTATE reached a production run and changed its verdict to $rc"
out="$(SVW_SELFTEST_CHILD=1 SVW_MUTATE=pin-any run_watch "$TMP/a.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "0" ] \
  && ok "(o) …and the switch IS real inside a selftest child, so the line above tested the guard, not a no-op" \
  || bad "(o) the mutation had no effect even inside a selftest child (exit $rc) — the guard probe above is vacuous"

# ═══ (p) the PAGED read: it walks a cursor, and it still refuses ════════════
section "(p) the paged pull-request read — pages, retries a page, and still exits 6 when it cannot read"

# THE DEFECT THIS OWNS. The read was `gh pr list --limit 100 --json
# …statusCheckRollup`: one request for a hundred pull requests AND a hundred
# check rollups. Measured on 2026-09-02 at 72 open pull requests it answered
# HTTP 504 on 3 of 3 attempts while limit=25 answered in ~4s, so EVERY
# scheduled run of this workflow exited 6 UNREACHABLE. These probes drive a
# STUB `gh` on PATH, so what they assert is the script's behaviour against a
# transport, not a claim about which command it happens to type.

STUB="$TMP/stub"; mkdir -p "$STUB"
STUB_LOG="$TMP/stub-calls.log"

# A stub that answers page 1 of 2 and then page 2, so a passing probe PROVES a
# cursor was carried. Each page holds one CONFLICTING row with a stale green,
# so a run that reads BOTH pages classifies 2 and reds at 1 — and a run that
# silently read only the first classifies 1, which the count assertion catches.
mk_stub() { # <mode>
  cat > "$STUB/gh" <<STUBEOF
#!/usr/bin/env bash
echo "\$@" >> "$STUB_LOG"
mode="$1"
# The commits read is "gh api repos/<r>/commits?..."; the PAGE read is
# "gh api graphql". Match on the SUBCOMMAND, never on the word "commits" --
# the GraphQL query text itself contains a commits selection, and matching
# that made every page request answer with commit dates instead of a page.
case "\$1 \${2:-}" in
  "api repos/"*) cat "$COMMITS"; exit 0 ;;
esac
if [ "\$mode" = "always504" ]; then
  echo "HTTP 504: We couldn't respond to your request in time. Sorry about that. (https://api.github.com/graphql)" >&2
  exit 1
fi
# How many page requests have been made so far (this call included)?
n=\$(grep -c 'graphql' "$STUB_LOG")
if [ "\$mode" = "flaky-page-2" ] && grep -q 'after=' <<<"\$*" && [ ! -f "$TMP/page2-failed-once" ]; then
  touch "$TMP/page2-failed-once"
  echo "HTTP 504: We couldn't respond to your request in time. (https://api.github.com/graphql)" >&2
  exit 1
fi
# THE SPLIT READ (2026-09-08): the population query no longer carries the status
# rollup — it is fetched per CONFLICTING row by a SECOND graphql query selecting
# `pullRequest(number:)`. The stub must tell the two apart, or it answers a
# rollup request with a population page and the script correctly refuses it
# ("did not come back as a pull request payload").
if grep -q 'pullRequest(number:' <<<"\$*"; then cat "$TMP/gql-rollup.json"; exit 0; fi
# `repoll-loses-page-2`: page 1 answers an UNKNOWN row (so the script re-polls),
# page 2 answers ONCE and 502s on every later request. That is the live shape
# measured on main 2026-09-16: poll 1 reads the whole population, the re-poll
# cannot finish it.
if [ "\$mode" = "repoll-loses-page-2" ]; then
  if grep -q 'after=' <<<"\$*"; then
    if [ -f "$TMP/page2-served-once" ]; then
      echo "HTTP 502: Bad gateway (https://api.github.com/graphql)" >&2
      exit 1
    fi
    touch "$TMP/page2-served-once"
    cat "$TMP/gql-page2.json"; exit 0
  fi
  cat "$TMP/gql-page1-unknown.json"; exit 0
fi
# `repoll-goes-blind`: BOTH polls complete, and the LATER one sees LESS. Poll 1
# answers page 1 UNKNOWN and page 2 CONFLICTING-with-a-stale-green (1 of 2
# classified, so the re-poll fires); poll 2 answers BOTH pages UNKNOWN. That is
# the live shape measured on main run 35121820618 (2026-09-16T16:25:41Z), where
# poll 1 logged 28 UNKNOWN of 50 and poll 2 logged 50 of 50.
if [ "\$mode" = "repoll-goes-blind" ]; then
  if grep -q 'after=' <<<"\$*"; then
    if [ -f "$TMP/page2-served-once" ]; then cat "$TMP/gql-page2-unknown.json"; exit 0; fi
    touch "$TMP/page2-served-once"
    cat "$TMP/gql-page2.json"; exit 0
  fi
  cat "$TMP/gql-page1-unknown.json"; exit 0
fi
# `always-unknown`: EVERY page of EVERY poll answers UNKNOWN. No pass ever
# classified a row, so BLIND is the only honest verdict and must survive.
if [ "\$mode" = "always-unknown" ]; then
  if grep -q 'after=' <<<"\$*"; then cat "$TMP/gql-page2-unknown.json"; else cat "$TMP/gql-page1-unknown.json"; fi
  exit 0
fi
if grep -q 'after=' <<<"\$*"; then cat "$TMP/gql-page2.json"; else cat "$TMP/gql-page1.json"; fi
STUBEOF
  chmod +x "$STUB/gh"
}

# A raw GraphQL page in GitHub's own shape — NOT the normalised shape — so the
# normaliser is exercised rather than bypassed.
# The per-PR rollup, in GitHub's own shape so the rollup normaliser is exercised
# rather than bypassed — the same discipline gql_page follows for the population.
gql_rollup() { # <path>
  local roll="[]" c
  for c in "${CTX[@]}"; do
    roll="$(jq -c --arg n "$c" --arg t "$OLD" \
      '. + [{__typename:"CheckRun", name:$n, conclusion:"SUCCESS", completedAt:$t, status:"COMPLETED"}]' <<<"$roll")"
  done
  jq -n --argjson roll "$roll" \
    '{data:{repository:{pullRequest:{number:9101,
        commits:{nodes:[{commit:{statusCheckRollup:{contexts:{nodes:$roll}}}}]}}}}}' > "$1"
}

gql_page() { # <path> <number> <hasNext> <cursor>
  local roll="[]" c
  for c in "${CTX[@]}"; do
    roll="$(jq -c --arg n "$c" --arg t "$OLD" \
      '. + [{__typename:"CheckRun", name:$n, conclusion:"SUCCESS", completedAt:$t, status:"COMPLETED"}]' <<<"$roll")"
  done
  jq -n --argjson num "$2" --argjson next "$3" --arg cur "$4" --argjson roll "$roll" \
    '{data:{repository:{pullRequests:{
        pageInfo:{hasNextPage:$next, endCursor:$cur},
        nodes:[{number:$num, mergeable:"CONFLICTING", mergeStateStatus:"DIRTY",
                headRefOid:"0123456789abcdef0123456789abcdef01234567",
                updatedAt:"2026-08-01T00:00:00Z",
                commits:{nodes:[{commit:{statusCheckRollup:{contexts:{nodes:$roll}}}}]}}]}}}}' > "$1"
}
gql_page "$TMP/gql-page1.json" 9101 true  "CURSOR_ONE"
gql_page "$TMP/gql-page2.json" 9102 false null
gql_rollup "$TMP/gql-rollup.json"
# Page 1 with its row's mergeability still uncomputed — the trigger for the
# re-poll loop, and GitHub's answer for every row for a while after main moves.
jq '.data.repository.pullRequests.nodes[0].mergeable = "UNKNOWN"
    | .data.repository.pullRequests.nodes[0].mergeStateStatus = "UNKNOWN"' \
  "$TMP/gql-page1.json" > "$TMP/gql-page1-unknown.json"
jq '.data.repository.pullRequests.nodes[0].mergeable = "UNKNOWN"
    | .data.repository.pullRequests.nodes[0].mergeStateStatus = "UNKNOWN"' \
  "$TMP/gql-page2.json" > "$TMP/gql-page2-unknown.json"

STUB_PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin"
run_stubbed() { # <mode> [extra args…]
  local mode="$1"; shift
  : > "$STUB_LOG"; rm -f "$TMP/page2-failed-once" "$TMP/page2-served-once"
  mk_stub "$mode"
  env PATH="$STUB_PATH" SVW_RETRY_SLEEP="0 0 0" SVW_PAGE_SLEEP="0 0 0 0" \
    bash "$WATCH" --spec "$SPEC" --repo FRIKKern/barkpark --commits "$COMMITS" \
      --baseline '' --page-size 1 "$@" 2>&1
}

# (p-1) TWO pages are read and BOTH rows are classified.
out="$(run_stubbed pages)"; rc=$?
[ "$rc" = "1" ] && ok "(p-1) a two-page population still reds at exit 1" \
  || bad "(p-1) expected exit 1 over two paged rows, got $rc: $out"
grep -q "#9101" <<<"$out" && grep -q "#9102" <<<"$out" \
  && ok "(p-1) …and BOTH pages' rows are reported — the cursor was carried past page 1" \
  || bad "(p-1) a row from one of the two pages is missing, so the second page was never fetched: $out"
grep -q "after=CURSOR_ONE" "$STUB_LOG" \
  && ok "(p-1) …and page 2 was asked for with the cursor page 1 named" \
  || bad "(p-1) no request carried the endCursor from page 1: $(cat "$STUB_LOG")"
# COUNT THE POPULATION PAGES, NOT EVERY GRAPHQL CALL. Since the split read a run
# also issues one `pullRequest(number:)` rollup request per CONFLICTING row, so a
# bare `grep -c graphql` conflates two different reads and would grow with the
# conflicted set. What this arm is about is that PAGING does not re-read the
# population per row, so it counts population queries specifically.
[ "$(grep -c 'pullRequests(states:' "$STUB_LOG")" = "2" ] \
  && ok "(p-1) …in exactly 2 population page requests, so paging is not re-reading the whole population per row" \
  || bad "(p-1) expected 2 population page requests, saw $(grep -c 'pullRequests(states:' "$STUB_LOG")"

# (p-2) A page that 504s ONCE is retried AS A PAGE — page 1 is not re-fetched.
out="$(run_stubbed flaky-page-2)"; rc=$?
[ "$rc" = "1" ] && ok "(p-2) a single-page 504 is survived: the run still reaches its verdict (exit 1)" \
  || bad "(p-2) a transient 504 on page 2 lost the whole read, got $rc: $out"
grep -q "#9101" <<<"$out" && grep -q "#9102" <<<"$out" \
  && ok "(p-2) …with both rows still present, so the pages read before the failure were not discarded" \
  || bad "(p-2) a row went missing after the retried page: $out"
[ "$(grep -c 'after=' "$STUB_LOG")" = "2" ] \
  && ok "(p-2) …and it was the PAGE that was retried (2 cursor requests), not the whole query" \
  || bad "(p-2) expected the failed page to be re-requested once; cursor requests: $(grep -c 'after=' "$STUB_LOG")"

# (p-3) THE REFUSAL, MUTATION-PROVEN. This is the probe that matters: if the
# paging above had been bought by making a failed read look like an empty
# population, THIS is where it would show. Every page 504s, forever.
out="$(run_stubbed always504 --attempts 2 --page-attempts 2)"; rc=$?
[ "$rc" = "6" ] \
  && ok "(p-3) a read that 504s on every attempt STILL exits 6 UNREACHABLE — the fix did not buy paging with the refusal" \
  || bad "(p-3) expected exit 6 when every page 504s, got $rc — a failed read is being reported as something other than unreachable: $out"
grep -q "UNREACHABLE" <<<"$out" \
  && ok "(p-3) …and says UNREACHABLE" || bad "(p-3) no UNREACHABLE sentence: $out"
grep -q "^ok — no CONFLICTING" <<<"$out" \
  && bad "(p-3) a run that read ZERO pull requests printed the clean sentence" \
  || ok "(p-3) …and never prints the clean sentence over a population it never read"
grep -qi "classified nothing" <<<"$out" \
  && ok "(p-3) …and states it classified nothing" || bad "(p-3) the refusal does not say it classified nothing: $out"

# (p-4) The page size is an ARGUMENT, and a wrong one is a configuration fault
# rather than a silently degraded read.
for bad_size in 0 -1 abc 101; do
  out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" bash "$WATCH" --spec "$SPEC" \
          --repo FRIKKern/barkpark --page-size "$bad_size" 2>&1)"; rc=$?
  [ "$rc" = "3" ] && ok "(p-4) --page-size '$bad_size' is a configuration fault (exit 3), not a read" \
    || bad "(p-4) --page-size '$bad_size' exited $rc instead of 3"
done
out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" bash "$WATCH" --spec "$SPEC" \
        --repo FRIKKern/barkpark --page-attempts 0 2>&1)"; rc=$?
[ "$rc" = "3" ] && ok "(p-4) --page-attempts 0 is a configuration fault (exit 3)" \
  || bad "(p-4) --page-attempts 0 exited $rc instead of 3"

# (p-5) DISARM. The probes above would all pass against a script that reds
# unconditionally. A stub whose pages hold a MERGEABLE row with a FRESH verdict
# must come out clean — proving (p-1)/(p-2)'s exit 1 was earned by the rows.
clean_roll="[]"
for c in "${CTX[@]}"; do
  clean_roll="$(jq -c --arg n "$c" --arg t "$FRESH" \
    '. + [{__typename:"CheckRun", name:$n, conclusion:"SUCCESS", completedAt:$t, status:"COMPLETED"}]' <<<"$clean_roll")"
done
jq -n --argjson roll "$clean_roll" \
  '{data:{repository:{pullRequests:{pageInfo:{hasNextPage:false, endCursor:null},
     nodes:[{number:9103, mergeable:"MERGEABLE", mergeStateStatus:"CLEAN",
             headRefOid:"0123456789abcdef0123456789abcdef01234567",
             updatedAt:"2026-08-11T00:00:00Z",
             commits:{nodes:[{commit:{statusCheckRollup:{contexts:{nodes:$roll}}}}]}}]}}}}' \
  > "$TMP/gql-page1.json"
out="$(run_stubbed pages)"; rc=$?
[ "$rc" = "0" ] \
  && ok "(p-5) disarm: a MERGEABLE, fresh row read through the SAME paged transport exits 0" \
  || bad "(p-5) the paged read reds no matter what it reads (exit $rc): $out"

# (p-6) A COMPLETED POLL IS NOT THROWN AWAY BY A FAILED RE-POLL.
#
# THE DEFECT THIS OWNS, measured on main 2026-09-16: 46 of 54 completed runs
# that day exited 6 UNREACHABLE saying "this run classified nothing and does not
# know how many pull requests exist" AFTER logging `poll 1/3: 55 row(s) answered
# mergeable=UNKNOWN` — i.e. after reading all 55 rows. fetch_prs kept only the
# LAST pass, so a transport failure on a re-poll erased a population the run had
# already read, and with it any rc-1 scream that population carried.
#
# Here page 1 answers UNKNOWN (forcing the re-poll) and page 2 answers ONCE and
# then 502s. Poll 1 reads both pages; poll 2 cannot. The run must still report
# the stale green page 2 carried.
out="$(run_stubbed repoll-loses-page-2 --attempts 2 --page-attempts 2)"; rc=$?
[ "$rc" = "1" ] \
  && ok "(p-6) a completed poll survives a failed re-poll — the run still reaches its rc-1 verdict" \
  || bad "(p-6) expected exit 1 from the population poll 1 read, got $rc: $out"
grep -q "#9102" <<<"$out" \
  && ok "(p-6) …and the CONFLICTING row with the stale green is still named" \
  || bad "(p-6) the stale green poll 1 had already read was swallowed by the failed re-poll: $out"
grep -qE "^  2 open . 1 CONFLICTING" <<<"$out" \
  && ok "(p-6) …over the REAL population size (2 open), so nothing was truncated into the denominator" \
  || bad "(p-6) the reported open count is not the 2 rows poll 1 read: $out"
grep -q "UNREACHABLE" <<<"$out" \
  && bad "(p-6) a run that read its whole population still called itself UNREACHABLE: $out" \
  || ok "(p-6) …and never claims it does not know how many pull requests exist"
grep -q "read the WHOLE population" <<<"$out" \
  && ok "(p-6) …and SAYS which poll the reported read came from, so the staleness of the rows is on the record" \
  || bad "(p-6) the fallback is silent about being a fallback: $out"

# (p-6m) THE SAME ARM, MUTATION-PROVEN. Neuter the fallback on a copy and this
# population must go back to UNREACHABLE — otherwise (p-6) is passing for some
# other reason and proves nothing about the fallback.
sed 's/if \[ -n "$last_full" \]; then/if false; then/' "$WATCH" > "$TMP/mut-lastfull.sh"
if diff -q "$WATCH" "$TMP/mut-lastfull.sh" >/dev/null 2>&1; then
  bad "(p-6m) MUTATION did not apply — the fallback moved, so (p-6) proves nothing"
else
  : > "$STUB_LOG"; rm -f "$TMP/page2-failed-once" "$TMP/page2-served-once"
  mk_stub repoll-loses-page-2
  mout="$(env PATH="$STUB_PATH" SVW_RETRY_SLEEP="0 0 0" SVW_PAGE_SLEEP="0 0 0 0" \
    bash "$TMP/mut-lastfull.sh" --spec "$SPEC" --repo FRIKKern/barkpark --commits "$COMMITS" \
      --baseline '' --page-size 1 --attempts 2 --page-attempts 2 2>&1)"; mrc=$?
  [ "$mrc" = "6" ] \
    && ok "(p-6m) with the fallback removed the same population exits 6 UNREACHABLE again — the fix is live, not decorative" \
    || bad "(p-6m) MUTATION SURVIVED: expected 6 without the fallback, got $mrc: $mout"
fi

# (p-7) A LATER POLL THAT SEES LESS DOES NOT ERASE AN EARLIER ONE THAT SAW MORE.
#
# THE DEFECT THIS OWNS, measured on main run 35121820618 (2026-09-16T16:25:41Z)
# — the first failing run that ALREADY carried #18600's keep-the-last-complete-
# pass fix. It logged `poll 1/3: 28 row(s) answered mergeable=UNKNOWN` (so 22 of
# 50 rows WERE classified), then `poll 2/3: 50 row(s) answered UNKNOWN`, kept
# poll 2 because it was later, and concluded `BLIND — classified 0 of 50 open
# pull request(s)`. It had classified 22. GitHub invalidates mergeability behind
# every merge, so under a merge burst re-polling routinely makes the run see
# LESS, and keeping the most RECENT complete pass threw the sight away.
#
# Here poll 1 reads page 1 UNKNOWN + page 2 CONFLICTING-with-a-stale-green, and
# poll 2 reads both pages UNKNOWN. The run must report poll 1's verdict — the
# scream, exit 1 — not a BLIND that names no pull request at all.
out="$(run_stubbed repoll-goes-blind --attempts 2 --page-attempts 2)"; rc=$?
[ "$rc" = "1" ] \
  && ok "(p-7) a blinder re-poll does not erase the pass that saw the stale green — still exit 1" \
  || bad "(p-7) expected exit 1 from the pass that classified rows, got $rc: $out"
grep -q "#9102" <<<"$out" \
  && ok "(p-7) …and the CONFLICTING row poll 1 classified is named" \
  || bad "(p-7) the stale green poll 1 had read was erased by the blinder re-poll: $out"
grep -q "BLIND" <<<"$out" \
  && bad "(p-7) a run holding a pass that classified a row still called itself BLIND: $out" \
  || ok "(p-7) …and never calls itself BLIND while holding a pass that classified a row"
grep -q "is not a fresher verdict, it is a blinder one" <<<"$out" \
  && ok "(p-7) …and SAYS which poll it reported from and why, so the staleness is on the record" \
  || bad "(p-7) the selection is silent about preferring an earlier poll: $out"

# (p-7d) DISARM — THE RED THIS MUST NOT REMOVE. If NO pass ever classified a
# row, BLIND is the truth and the selection above must not launder it. Every
# page of every poll answers UNKNOWN.
out="$(run_stubbed always-unknown --attempts 2 --page-attempts 2)"; rc=$?
[ "$rc" = "5" ] \
  && ok "(p-7d) a run where NO poll classified anything STILL exits 5 BLIND — the selection bought no green" \
  || bad "(p-7d) expected 5 when every poll is all-UNKNOWN, got $rc — BLIND was laundered: $out"
grep -q "BLIND" <<<"$out" \
  && ok "(p-7d) …and still says BLIND" || bad "(p-7d) no BLIND sentence: $out"

# (p-7m) THE SAME ARM, MUTATION-PROVEN. Put the keep-the-LAST-pass rule back on
# a copy and (p-7)'s population must go back to BLIND — otherwise (p-7) passes
# for some other reason and proves nothing about the selection.
sed 's/if \[ "$last_full_unknown" -lt 0 \] || \[ "$unknown" -lt "$last_full_unknown" \]; then/if true; then/' \
  "$WATCH" > "$TMP/mut-bestpass.sh"
if diff -q "$WATCH" "$TMP/mut-bestpass.sh" >/dev/null 2>&1; then
  bad "(p-7m) MUTATION did not apply — the selection moved, so (p-7) proves nothing"
else
  : > "$STUB_LOG"; rm -f "$TMP/page2-failed-once" "$TMP/page2-served-once"
  mk_stub repoll-goes-blind
  mout="$(env PATH="$STUB_PATH" SVW_RETRY_SLEEP="0 0 0" SVW_PAGE_SLEEP="0 0 0 0" \
    bash "$TMP/mut-bestpass.sh" --spec "$SPEC" --repo FRIKKern/barkpark --commits "$COMMITS" \
      --baseline '' --page-size 1 --attempts 2 --page-attempts 2 2>&1)"; mrc=$?
  [ "$mrc" = "5" ] \
    && ok "(p-7m) with keep-the-LAST-pass restored the same population exits 5 BLIND again — the fix is live, not decorative" \
    || bad "(p-7m) MUTATION SURVIVED: expected 5 with last-pass-wins, got $mrc: $mout"
fi

# ═══ (p-8) mergeStateStatus IS THE WALL, AND THE PER-ROW RESOLVE IS THE WAY ══
section "(p-8) the population page cannot carry mergeStateStatus; UNKNOWN rows resolve one at a time"

# THE DEFECT THIS OWNS, measured in CI 2026-09-16 (runs 35131226693 and
# 35131624861, the probe pushed on a branch so it ran under the workflow's own
# GITHUB_TOKEN). Asking `mergeStateStatus` across a page of 25 open pull
# requests returned HTTP 502 with an HTML body at ~10.5s on 3 of 3 attempts,
# while the SAME page without that one field answered in 0.45s; dropping
# `mergeable` instead and keeping `mergeStateStatus` still 502'd. No page size
# escapes it — a full walk walled at page 3 of size 10 and page 6 of size 5 —
# because the cost is per COLD row: that field forces GitHub to compute the
# merge commit inside the request. Asked cold WITHOUT it, 24 of 25 rows came
# back mergeable=UNKNOWN, which is this watch's original blindness. A
# single-row query carrying BOTH fields answered 8 of 8 in 0.54-0.91s.
#
# The stub below encodes exactly that transport: a population page carrying
# `mergeStateStatus` 502s, one without it answers UNKNOWN, and a per-PR query
# answers a computed verdict. So these probes fail if the shipped query starts
# asking for that field again, and fail if the per-row resolve stops running.
MSTUB="$TMP/m-stub"; mkdir -p "$MSTUB"
MLOG="$TMP/m-stub.log"

# Built here rather than derived from an earlier section's fixture, so a later
# edit to those cannot silently change which row these probes are about.
M_ROLL="[]"
for c in "${CTX[@]}"; do
  M_ROLL="$(jq -c --arg n "$c" --arg t "$OLD" \
    '. + [{__typename:"CheckRun", name:$n, conclusion:"SUCCESS", completedAt:$t, status:"COMPLETED"}]' <<<"$M_ROLL")"
done
jq -n --argjson roll "$M_ROLL" \
  '{data:{repository:{pullRequests:{
      pageInfo:{hasNextPage:false, endCursor:null},
      nodes:[{number:9201, mergeable:"UNKNOWN",
              headRefOid:"0123456789abcdef0123456789abcdef01234567",
              updatedAt:"2026-08-01T00:00:00Z",
              commits:{nodes:[{commit:{statusCheckRollup:{contexts:{nodes:$roll}}}}]}}]}}}}' \
  > "$TMP/m-page-unknown.json"
jq -n --argjson roll "$M_ROLL" \
  '{data:{repository:{pullRequest:{number:9201, mergeStateStatus:"DIRTY",
      commits:{nodes:[{commit:{statusCheckRollup:{contexts:{nodes:$roll}}}}]}}}}}' \
  > "$TMP/m-rollup.json"
jq -n '{data:{repository:{pullRequest:{number:9201, mergeable:"CONFLICTING", mergeStateStatus:"DIRTY"}}}}' \
  > "$TMP/m-one-conflicting.json"
jq -n '{data:{repository:{pullRequest:{number:9201, mergeable:"UNKNOWN", mergeStateStatus:null}}}}' \
  > "$TMP/m-one-unknown.json"

mk_mstub() { # <mode: resolve|hard-unknown>
  cat > "$MSTUB/gh" <<MSTUBEOF
#!/usr/bin/env bash
echo "\$@" >> "$MLOG"
mode="$1"
case "\$1 \${2:-}" in
  "api repos/"*) cat "$COMMITS"; exit 0 ;;
esac
# The per-PR ROLLUP query is the one that also selects statusCheckRollup; the
# per-PR MERGEABILITY query is the one that does not. Telling them apart here
# is what makes a passing probe mean the script issued the right one.
if grep -q 'pullRequest(number:' <<<"\$*"; then
  if grep -q 'statusCheckRollup' <<<"\$*"; then cat "$TMP/m-rollup.json"; exit 0; fi
  if [ "\$mode" = "hard-unknown" ]; then cat "$TMP/m-one-unknown.json"; else cat "$TMP/m-one-conflicting.json"; fi
  exit 0
fi
# THE MEASURED WALL: a population page that asks for mergeStateStatus times out.
if grep -q 'mergeStateStatus' <<<"\$*"; then
  echo "HTTP 502: Bad gateway (https://api.github.com/graphql)" >&2
  exit 1
fi
cat "$TMP/m-page-unknown.json"; exit 0
MSTUBEOF
  chmod +x "$MSTUB/gh"
}
run_mstub() { # <mode> [script] [extra…]
  local mode="$1"; shift
  local script="${1:-$WATCH}"; shift || true
  : > "$MLOG"; mk_mstub "$mode"
  env PATH="$MSTUB:/usr/bin:/bin:/usr/sbin:/sbin" SVW_RETRY_SLEEP="0 0 0" SVW_PAGE_SLEEP="0 0 0 0" \
    bash "$script" --spec "$SPEC" --repo FRIKKern/barkpark --commits "$COMMITS" \
      --baseline '' --page-size 1 "$@" 2>&1
}

out="$(run_mstub resolve)"; rc=$?
[ "$rc" = "1" ] && ok "(p-8) against a transport that 502s any page asking mergeStateStatus, the run still READS and reds at exit 1" \
  || bad "(p-8) expected exit 1, got $rc — the population was not read: $out"
grep -q '#9201' <<<"$out" \
  && ok "(p-8) …and the row the bulk page could only call UNKNOWN is named in the verdict" \
  || bad "(p-8) #9201 never reached the verdict: $out"
grep -qi 'BLIND' <<<"$out" \
  && bad "(p-8) the run called itself BLIND while a per-row read had classified the row: $out" \
  || ok "(p-8) …and never calls itself BLIND, because a row it could resolve is a row it read"
grep -q 'pullRequest(number:' "$MLOG" \
  && ok "(p-8) …and a per-PR query was actually issued, so the resolve is the live path and not an accident of the fixture" \
  || bad "(p-8) no per-PR query was ever issued: $(cat "$MLOG")"

# (p-8m1) MUTATION — PUT mergeStateStatus BACK ON THE POPULATION PAGE. If that
# field returns to the bulk query the stub's 502 fires on every page and the
# run goes UNREACHABLE, which is precisely the red this fix exists to clear.
M1="$TMP/mut-p8-field.sh"
sed 's/nodes{ number mergeable updatedAt headRefOid isDraft }/nodes{ number mergeable mergeStateStatus updatedAt headRefOid isDraft }/' \
  "$WATCH" > "$M1"
if ! grep -q 'nodes{ number mergeable mergeStateStatus updatedAt headRefOid isDraft }' "$M1"; then
  bad "(p-8m1) MUTATION did not apply — the light query moved, so (p-8) proves nothing"
else
  mout="$(run_mstub resolve "$M1")"; mrc=$?
  [ "$mrc" = "6" ] \
    && ok "(p-8m1) MUTATION CAUGHT: with mergeStateStatus back on the page the same transport goes UNREACHABLE (exit 6) — the field is the wall, not the page size" \
    || bad "(p-8m1) MUTATION SURVIVED: expected 6 with mergeStateStatus on the page, got $mrc: $mout"
fi

# (p-8m2) MUTATION — REMOVE THE PER-ROW RESOLVE. The cheap page answers UNKNOWN
# for every row, so without the resolve the run is BLIND at rc 5. That is the
# original symptom of this row, reproduced on demand.
M2="$TMP/mut-p8-resolve.sh"
sed 's/^      out="\$(resolve_unknown "\$repo" "\$out")"$/      : no resolve/' "$WATCH" > "$M2"
if grep -q 'out="$(resolve_unknown "$repo" "$out")"' "$M2"; then
  bad "(p-8m2) MUTATION did not apply — the resolve call moved, so (p-8) proves nothing"
else
  mout="$(run_mstub resolve "$M2")"; mrc=$?
  [ "$mrc" = "5" ] \
    && ok "(p-8m2) MUTATION CAUGHT: without the per-row resolve the same population is BLIND (exit 5) — the resolve is what classifies it" \
    || bad "(p-8m2) MUTATION SURVIVED: expected 5 without the resolve, got $mrc: $mout"
fi

# (p-8d) DISARM — THE GREEN THIS MUST NOT BUY. When the per-PR read ALSO
# answers UNKNOWN there is nothing to resolve, and the resolve must not invent
# a classification to look useful: the run stays BLIND and still names the row.
out="$(run_mstub hard-unknown)"; rc=$?
[ "$rc" = "5" ] \
  && ok "(p-8d) a row the per-row read ALSO cannot compute stays UNKNOWN and the run is still BLIND (exit 5)" \
  || bad "(p-8d) expected 5 when nothing resolves, got $rc — the resolve manufactured a classification: $out"
grep -q '? #9201' <<<"$out" \
  && ok "(p-8d) …and the unresolved row is still printed as a row this run did not read" \
  || bad "(p-8d) the unresolved row vanished from the report: $out"

# ═══ (i) the harness's own assertions can fail ═══════════════════════════════
section "(i) disarm: prove these probes are able to fail"

# A verdict that ALWAYS reds would pass (a), (c) and (d)'s mixed probe. Feed it
# an empty population: anything other than exit 0 means the red is unconditional.
echo "[]" > "$TMP/i-empty.json"
out="$(run_watch "$TMP/i-empty.json")"; rc=$?
[ "$rc" = "0" ] && ok "an empty population exits 0 — the red is conditional, not unconditional" \
  || bad "an empty population exited $rc — this verdict reds no matter what it reads"

# And the inverse: assert a string the verdict never prints, to show grep-based
# probes here are not vacuously satisfied by any output at all.
grep -q "this string is not in any verdict" <<<"$out" \
  && bad "a nonsense assertion passed — these greps match anything" \
  || ok "a nonsense assertion fails, so the greps above are load-bearing"

echo
section "(m) the LIVE page loop: a GraphQL page above macOS total argv still appends to the population"

# THE BUG THIS OWNS. Section (k) proves the --fixture path carries nothing by
# argv. The LIVE path did not go through it: scripts/stale-verdict-watch.sh
# accumulated pages with `jq -n --argjson a "$rows" --argjson b "$got"`, so the
# whole population travelled as one argv word per page. Every run from
# 2026-09-03 06:08Z died "jq: Argument list too long" and was read as
# UNREACHABLE — the harness stayed green because (k) never paged. A stub `gh`
# serves ONE oversized page here; the append must survive and classify it.
LSTUB="$TMP/l-stub"; mkdir -p "$LSTUB/bin"
LPAGE="$LSTUB/page.json"
python3 - "$LPAGE" <<'PY'
import json,sys
nodes=[{"number":30000+i,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","headRefOid":"%040d"%i,"updatedAt":"2026-08-01T00:00:00Z",
        "commits":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"nodes":[
          {"__typename":"CheckRun","name":"advisory-context-%d-a-realistically-long-workflow-job-name"%k,"status":"COMPLETED","conclusion":"SUCCESS",
           "completedAt":"2026-09-01T00:00:00Z","detailsUrl":"https://github.com/FRIKKern/barkpark/actions/runs/1/job/1"} for k in range(60)]}}}}]}} for i in range(100)]
page={"data":{"repository":{"pullRequests":{"pageInfo":{"hasNextPage":False,"endCursor":None},"nodes":nodes}}}}
open(sys.argv[1],"w").write(json.dumps(page))
PY
q_rollup "$LSTUB/rollup.json" 15631
printf '#!/usr/bin/env bash\ncase "$*" in *"pullRequest(number:"*) cat "%s" ;; *graphql*) cat "%s" ;; *) echo "{}" ;; esac\n' \
  "$LSTUB/rollup.json" "$LPAGE" > "$LSTUB/bin/gh"; chmod +x "$LSTUB/bin/gh"
lpage_bytes="$(wc -c < "$LPAGE" | tr -d ' ')"
[ "${lpage_bytes:-0}" -ge "$SCALE_MIN" ] \
  && ok "the generated live page is ${lpage_bytes}B ≥ ${SCALE_MIN}B" \
  || bad "the live-page fixture is only ${lpage_bytes}B — below the ${SCALE_MIN}B bound"
out="$(env PATH="$LSTUB/bin:/usr/bin:/bin:/usr/sbin:/sbin" GH_TOKEN=stub \
        bash "$WATCH" --spec "$SPEC" --repo FRIKKern/barkpark --baseline '' 2>&1)"; rc=$?
grep -qi "Argument list too long" <<<"$out" \
  && bad "(m) execve E2BIG on the live page loop — the population still travels by argv" \
  || ok "(m) no 'Argument list too long' on the live page loop"
grep -qE "classified 100" <<<"$out" \
  && ok "(m) the oversized page was appended and all 100 rows classified" \
  || bad "(m) the page was not classified (rc=$rc): $(printf '%s' "$out" | grep -iE 'population|UNREACHABLE|classified' | head -2 | tr '\n' ' ')"

echo
section "(q) a DRAFT conflicted PR is not NOVEL — it is printed, not counted"

# THE BUG THIS OWNS. A CONFLICTING PR asserting a stale green reds main. A
# DRAFT one cannot be merged by anyone — GitHub refuses and the merge sweep
# skips it — so it asserts no verdict a human can act on, and the LEAD-BRIEF's
# own remedy for a stale conflicted PR is "draft it instead". main drafted
# #15631 at 2026-09-04T02:31Z and run 33837151186 at 04:31Z still printed
# "NOVEL 1 — #15631" and failed, because the watch never read isDraft.
#
# THESE PROBES DRIVE THE LIVE PATH, NOT --fixture. Section (m)'s lesson: a
# property proven only on the --fixture path leaves the live path unproven, and
# isDraft is exactly such a field — it enters through the GraphQL selection and
# PR_NORMALISE_JQ, neither of which --fixture touches. So a stub `gh` serves a
# real GraphQL page shape here and the flag travels the transport production
# takes. The commit history still comes from --commits, so nothing is timing-
# dependent.
QSTUB="$TMP/q-stub"; mkdir -p "$QSTUB/bin"

q_page() { # <path> <isDraft: true|false>  — one CONFLICTING PR with a full stale green
  local path="$1" draft="$2" ctxjson="[]" c
  for c in "${CTX[@]}"; do
    ctxjson="$(jq -c --arg n "$c" --arg t "$OLD" \
      '. + [{__typename:"CheckRun", name:$n, status:"COMPLETED", conclusion:"SUCCESS", completedAt:$t}]' <<<"$ctxjson")"
  done
  jq -n --argjson draft "$draft" --argjson ctx "$ctxjson" '
    { data: { repository: { pullRequests: {
        pageInfo: { hasNextPage: false, endCursor: null },
        nodes: [ { number: 15631, mergeable: "CONFLICTING", mergeStateStatus: "DIRTY",
                   updatedAt: "2026-08-01T00:00:00Z",
                   headRefOid: "cbbe4a6390000000000000000000000000000000",
                   isDraft: $draft,
                   commits: { nodes: [ { commit: { statusCheckRollup: { contexts: { nodes: $ctx } } } } ] } } ] } } } }' \
    > "$path"
}

q_rollup() { # <path> <number> — the per-PR rollup the split read fetches separately
  local path="$1" num="$2" ctxjson="[]" c
  for c in "${CTX[@]}"; do
    ctxjson="$(jq -c --arg n "$c" --arg t "$OLD" \
      '. + [{__typename:"CheckRun", name:$n, status:"COMPLETED", conclusion:"SUCCESS", completedAt:$t}]' <<<"$ctxjson")"
  done
  jq -n --argjson num "$num" --argjson ctx "$ctxjson" '
    { data: { repository: { pullRequest: { number: $num,
        commits: { nodes: [ { commit: { statusCheckRollup: { contexts: { nodes: $ctx } } } } ] } } } } }' > "$path"
}

q_run() { # <page json path> — the live read, with only `gh` stubbed
  local page="$1"
  # SPLIT READ: a rollup request selects `pullRequest(number:` and must NOT be
  # answered with a population page — the script refuses that, correctly.
  q_rollup "$QSTUB/rollup.json" 15631
  printf '#!/usr/bin/env bash\ncase "$*" in *"pullRequest(number:"*) cat "%s" ;; *graphql*) cat "%s" ;; *) echo "[]" ;; esac\n' \
    "$QSTUB/rollup.json" "$page" > "$QSTUB/bin/gh"
  chmod +x "$QSTUB/bin/gh"
  env PATH="$QSTUB/bin:/usr/bin:/bin:/usr/sbin:/sbin" GH_TOKEN=stub \
    bash "$WATCH" --commits "$COMMITS" --spec "$SPEC" --repo FRIKKern/barkpark --baseline '' 2>&1
}

# (q1) DRAFT — the identical row, marked draft, must NOT be novel and must exit 0.
q_page "$TMP/q-draft.json" true
out="$(q_run "$TMP/q-draft.json")"; rc=$?
[ "$rc" -eq 0 ] \
  && ok "(q1) a DRAFT conflicted PR asserting a stale green exits 0" \
  || bad "(q1) exit $rc, expected 0 — a draft that cannot be merged still fails the run"
grep -qE "NOVEL +0" <<<"$out" \
  && ok "(q1) …and the NOVEL count is 0" \
  || bad "(q1) NOVEL is not 0: $(grep -E 'NOVEL' <<<"$out" | head -1)"
grep -q "DRAFT, not counted: #15631" <<<"$out" \
  && ok "(q1) …and #15631 is PRINTED on its own labelled draft line, not silenced" \
  || bad "(q1) the draft row was not printed on a draft line — a silent exclusion is worse than the red"
grep -qE "(RED|STALE) — " <<<"$out" \
  && bad "(q1) the run printed a RED/STALE verdict on a population of one draft" \
  || ok "(q1) …and no RED sentence was printed"

# (q2) THE SAME ROW, NOT A DRAFT — still NOVEL, still exit 1. Without this the
# probe above is satisfied by a script that reports nothing at all.
q_page "$TMP/q-ready.json" false
out="$(q_run "$TMP/q-ready.json")"; rc=$?
[ "$rc" -eq 1 ] \
  && ok "(q2) the SAME row not marked draft exits 1" \
  || bad "(q2) exit $rc, expected 1 — the draft exclusion swallowed a real stale green"
grep -qE "NOVEL +1 — #15631" <<<"$out" \
  && ok "(q2) …and #15631 is named NOVEL" \
  || bad "(q2) #15631 is not named NOVEL: $(grep -E 'NOVEL' <<<"$out" | head -1)"
grep -q "DRAFT, not counted: #15631" <<<"$out" \
  && bad "(q2) a non-draft row was printed on the draft line" \
  || ok "(q2) …and it is NOT on the draft line"

# ═══ (r) the HTTP STATUS is the diagnostic, not the first line of the body ═══
section "(r) a non-JSON error page is reported with its STATUS, not as \`<html>\`"

# THE DEFECT THIS OWNS (task-e47f86df96d7d3ce). All three transport diagnostics
# in stale-verdict-watch.sh read `head -1` of a capture that is `gh` output with
# `2>&1`. `gh api` copies the RESPONSE BODY to stdout and writes its own summary
# to stderr, so under a GitHub resolver timeout — an HTML error page — the first
# line is the literal `<html>` and the status, the single fact that separates
# the token from the rate limit from a server-side timeout, is thrown away.
#
# THESE PROBES DRIVE THE LIVE PAGE LOOP. No --fixture: `gh` is stubbed on PATH
# and the script takes exactly the path a scheduled run takes, because a proof
# on the --fixture path would say nothing about the code that actually failed.
ERRSTUB="$TMP/errstub"; mkdir -p "$ERRSTUB"

mk_err_stub() { # <http code> <gh summary message> <reason phrase>
  cat > "$ERRSTUB/gh" <<STUBEOF
#!/usr/bin/env bash
# The commits read must still work: these probes are about the PR read.
case "\$1 \${2:-}" in
  "api repos/"*) cat "$COMMITS"; exit 0 ;;
esac
# gh api's real interleaving: BODY to stdout, its own one-line summary to stderr.
cat <<'BODY'
<html>
<head><title>$1 $3</title></head>
<body bgcolor="white">
<center><h1>$1 $3</h1></center>
<hr><center>GitHub.com</center>
</body>
</html>
BODY
echo "gh: HTTP $1: $2 (https://api.github.com/graphql)" >&2
exit 1
STUBEOF
  chmod +x "$ERRSTUB/gh"
}

run_err() { # <code> <message> <reason phrase> [script]
  local code="$1" msg="$2" phrase="$3" script="${4:-$WATCH}"
  mk_err_stub "$code" "$msg" "$phrase"
  env PATH="$ERRSTUB:/usr/bin:/bin:/usr/sbin:/sbin" \
    SVW_RETRY_SLEEP="0 0 0" SVW_PAGE_SLEEP="0 0 0 0" \
    bash "$script" --spec "$SPEC" --repo FRIKKern/barkpark --commits "$COMMITS" \
      --baseline '' --page-size 1 --attempts 2 --page-attempts 2 2>&1
}

# (r1) A SERVER-SIDE TIMEOUT. The 2026-09-07 case: 30 dependabot PRs created in
# 13 minutes forced that many uncached mergeability computations into one
# resolver and it 504'd.
out="$(run_err 504 "We couldn't respond to your request in time." "Gateway Time-out")"; rc=$?
grep -q "HTTP 504" <<<"$out" \
  && ok "(r1) a 504 HTML error page is reported WITH its status" \
  || bad "(r1) no HTTP 504 anywhere in the output: $out"
# The exact pre-fix line, anchored: the diagnostic IS the body's first line and
# nothing else. `: <html>$` alone would also match the digest's own trailing
# "first line of the body: <html>", which is the part that must SURVIVE.
grep -qE 'retrying the PAGE in [0-9]+s: <html>$' <<<"$out" \
  && bad "(r1) \`<html>\` is still the WHOLE diagnostic: $(grep -E 'retrying the PAGE in' <<<"$out" | head -1)" \
  || ok "(r1) …and \`<html>\` is never the whole diagnostic on its own"
grep -q "first line of the body: <html>" <<<"$out" \
  && ok "(r1) …with the old first-line-of-body still printed, so this ADDED and removed nothing" \
  || bad "(r1) the body's first line was dropped — the digest is quieter than head -1 was: $out"

# (r2) CRITERION 2 — THE REFUSAL IS UNCHANGED. An unreadable population still
# fails; nothing here bought a better diagnostic with a quieter watch.
[ "$rc" = "6" ] \
  && ok "(r2) …and the run STILL exits 6 UNREACHABLE (rc=$rc) — the refusal is unchanged" \
  || bad "(r2) expected exit 6 on an unreadable population, got $rc: $out"
grep -q "UNREACHABLE" <<<"$out" \
  && ok "(r2) …and still says UNREACHABLE" || bad "(r2) no UNREACHABLE sentence: $out"
grep -q "^ok — no CONFLICTING" <<<"$out" \
  && bad "(r2) a run that could not read the population printed the clean sentence" \
  || ok "(r2) …and never prints the clean sentence over a population it never read"
grep -q "last transport error: HTTP 504" <<<"$out" \
  && ok "(r2) …and the UNREACHABLE line itself carries the status the workflow's rc=6 text sends the operator to find" \
  || bad "(r2) the UNREACHABLE sentence carries no status: $(grep UNREACHABLE <<<"$out" | head -1)"

# (r3) THE SECOND EXPLANATION — a secondary rate limit. Same HTML shape, a
# different status, and the log alone tells them apart.
out2="$(run_err 403 "You have exceeded a secondary rate limit and have been temporarily blocked." "Forbidden")"; rc2=$?
grep -q "HTTP 403" <<<"$out2" \
  && ok "(r3) a 403 rate-limited page is reported as HTTP 403, not as \`<html>\`" \
  || bad "(r3) no HTTP 403 in the output: $out2"
[ "$rc2" = "6" ] \
  && ok "(r3) …and a rate limit is a transport silence (exit 6), not a credential fault" \
  || bad "(r3) expected exit 6 on a rate-limited read, got $rc2: $out2"
grep -q "secondary rate limit" <<<"$out2" \
  && ok "(r3) …and carries gh's own reason, so 'the budget' is readable off the log" \
  || bad "(r3) gh's summary line was dropped: $out2"
grep -q "HTTP 504" <<<"$out2" \
  && bad "(r3) the 504 run's status leaked into the 403 run — the digest is not reading this run's output" \
  || ok "(r3) …and 504 and 403 are DISTINGUISHABLE from the log alone, with no wall-clock reconstruction"

# (r4) THE THIRD EXPLANATION — the token. Classified as a credential fault (rc
# 3) rather than a transport silence, and it says which status made it one.
out3="$(run_err 401 "Bad credentials" "Unauthorized")"; rc3=$?
[ "$rc3" = "3" ] \
  && ok "(r4) a 401 page is a CONFIGURATION FAULT (exit 3), not a transport silence" \
  || bad "(r4) expected exit 3 on a 401, got $rc3: $out3"
grep -q "HTTP 401" <<<"$out3" \
  && ok "(r4) …and the status that made it one is printed" || bad "(r4) no HTTP 401 in the output: $out3"

# (r5) THE HAPPY PATH IS UNCHANGED. The same live page loop, a page GitHub
# answers normally: the verdict is reached and no digest text appears at all.
gql_page "$TMP/gql-page1.json" 9101 true  "CURSOR_ONE"
gql_page "$TMP/gql-page2.json" 9102 false null
gql_rollup "$TMP/gql-rollup.json"
out4="$(run_stubbed pages)"; rc4=$?
[ "$rc4" = "1" ] && grep -q "#9101" <<<"$out4" && grep -q "#9102" <<<"$out4" \
  && ok "(r5) the unchanged happy path still reads both pages and reds at exit 1" \
  || bad "(r5) the happy path moved: rc=$rc4: $out4"
grep -qE "no HTTP status in the response|first line of the body" <<<"$out4" \
  && bad "(r5) a successful read printed a transport digest: $out4" \
  || ok "(r5) …and prints no transport diagnostic at all, because there was no error to digest"

# (r6) DISARM, MUTATION-PROVEN. Every probe above would pass against a script
# that printed the status somewhere by accident. This restores the ORIGINAL
# defect at the two retry diagnostics — `head -1` of the combined capture — and
# requires (r1)'s assertion to FAIL against it.
MUTANT="$TMP/mutant-head1.sh"
sed 's#gh_error_digest "$out"#printf "%s" "$out" | head -1#g' "$WATCH" > "$MUTANT"
mut_before="$(command grep -c 'gh_error_digest "\$out"' "$WATCH")"
mut_after="$(command grep -c 'gh_error_digest "\$out"' "$MUTANT")"
if [ "$mut_before" -ge 2 ] && [ "$mut_after" = "0" ]; then
  ok "(r6) the mutation APPLIED: $mut_before call site(s) became head -1, 0 remain"
else
  bad "(r6) the mutation did not apply ($mut_before → $mut_after) — every disarm below would be vacuous"
fi
out5="$(run_err 504 "We couldn't respond to your request in time." "Gateway Time-out" "$MUTANT")"
grep -qE 'retrying the PAGE in [0-9]+s: <html>$' <<<"$out5" \
  && ok "(r6) …and against the mutant the retry line reads \`: <html>\` again, so (r1) is a probe and not a decoration" \
  || bad "(r6) the head -1 mutant did NOT reproduce the defect, so (r1) proves nothing: $out5"
grep -qE 'retrying the PAGE in [0-9]+s: <html>$' <<<"$out" \
  && bad "(r6) the real script also prints the bare \`<html>\` retry line" \
  || ok "(r6) …while the real script never does — both directions"

# ── (r7) A JSON ERROR BODY'S MESSAGE, NOT ITS OPENING BRACE ──────────────────
# MEASURED ON MAIN 2026-09-08: five consecutive UNREACHABLE runs, and the
# digest printed `first line of the body: {` for every 403. A JSON body has `{`
# on line 1 and the message on line 2, so a SECONDARY RATE LIMIT and a
# PERMISSIONS failure were indistinguishable in the log — which is exactly the
# discrimination needed to tell whether the retry ladder EARNS the 403 (run
# 34199179651: one 502 then three 403s in a single ladder) or whether it is
# upstream and unrelated (run 34199900331: 502 throughout, no 403 at all).
# Same family as task-e47f86df96d7d3ce: a digest that truncates before the
# discriminating field cannot settle the question it exists to record.
#
# The function is lifted out and probed directly — no stub gh, no network — so
# these arms test the digest itself rather than a path that happens to reach it.
( eval "$(awk '/^gh_error_digest\(\) \{/,/^\}$/' "$WATCH")"

  d_rate="$(gh_error_digest 'gh: HTTP 403
{
  "message": "You have exceeded a secondary rate limit. Please wait a few minutes before you try again.",
  "documentation_url": "https://docs.github.com/rest/overview/rate-limits"
}')"
  d_perm="$(gh_error_digest 'gh: HTTP 403
{
  "message": "Resource not accessible by integration",
  "documentation_url": "https://docs.github.com/rest"
}')"
  d_html="$(gh_error_digest 'HTTP 502
<html>
<head><title>502 Bad Gateway</title></head>
</html>')"
  d_oneline="$(gh_error_digest 'gh: HTTP 403
{"message":"You have exceeded a secondary rate limit.","documentation_url":"x"}')"
  d_nomsg="$(gh_error_digest 'HTTP 500
{
  "error": "boom"
}')"

  case "$d_rate" in
    *"secondary rate limit"*) echo "  ok   (r7) a JSON 403 names the secondary rate limit instead of printing \`{\`" ;;
    *) echo "  FAIL (r7) the rate-limit message was not surfaced: $d_rate"; exit 1 ;;
  esac
  case "$d_rate" in
    *"first line of the body: {"*) echo "  FAIL (r7) still printing the opening brace: $d_rate"; exit 1 ;;
    *) echo "  ok   (r7) …and no longer prints the opening brace as the whole diagnostic" ;;
  esac
  # THE DISCRIMINATION ITSELF: the two 403s must not read alike, or the fix
  # bought a longer sentence and no information.
  if [ "$d_rate" = "$d_perm" ]; then
    echo "  FAIL (r7) a rate-limit 403 and a permissions 403 still read identically: $d_rate"; exit 1
  else
    echo "  ok   (r7) …and a permissions 403 reads DIFFERENTLY, which is the whole point"
  fi
  case "$d_perm" in
    *"Resource not accessible by integration"*) echo "  ok   (r7) …the permissions 403 names its own cause" ;;
    *) echo "  FAIL (r7) the permissions message was not surfaced: $d_perm"; exit 1 ;;
  esac
  case "$d_oneline" in
    *"secondary rate limit"*) echo "  ok   (r7) a one-line JSON body works too — gh prints both shapes" ;;
    *) echo "  FAIL (r7) a one-line JSON body lost its message: $d_oneline"; exit 1 ;;
  esac
  # NON-REGRESSION, BOTH DIRECTIONS: HTML still reports its status and first
  # line, and a JSON body with no message field still falls back.
  case "$d_html" in
    *"HTTP 502"*) echo "  ok   (r7) an HTML 502 still reports its status — the fallback is intact" ;;
    *) echo "  FAIL (r7) the HTML path regressed: $d_html"; exit 1 ;;
  esac
  case "$d_nomsg" in
    *"first line of the body"*) echo "  ok   (r7) a JSON body with NO message field still falls back to the first line" ;;
    *) echo "  FAIL (r7) the no-message fallback was lost: $d_nomsg"; exit 1 ;;
  esac ) && PASS=$((PASS+7)) || FAIL=$((FAIL+1))

# (r7b) DISARM. Remove the message extraction and the rate-limit arm must fail —
# otherwise (r7) is passing on something other than the new code.
MUT_MSG="$TMP/mutant-nomsg.sh"
sed 's/if (msg == "" &&/if (0 \&\&/' "$WATCH" > "$MUT_MSG"
if command grep -q 'if (0 &&' "$MUT_MSG" && ! diff -q "$WATCH" "$MUT_MSG" >/dev/null 2>&1; then
  ok "(r7b) the mutation APPLIED — the message extraction is disabled in the mutant"
  ( eval "$(awk '/^gh_error_digest\(\) \{/,/^\}$/' "$MUT_MSG")"
    d="$(gh_error_digest 'gh: HTTP 403
{
  "message": "You have exceeded a secondary rate limit.",
  "documentation_url": "x"
}')"
    case "$d" in
      *"secondary rate limit"*) echo "  FAIL (r7b) MUTATION SURVIVED: the message appeared without the extraction: $d"; exit 1 ;;
      *) echo "  ok   (r7b) without the extraction the 403 is back to \`{\` — (r7) measures the new code" ;;
    esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
else
  bad "(r7b) the mutation did not apply — (r7) would prove nothing"
fi



# ═══ (m) a READ FAULT and a STALE GREEN red under DIFFERENT check-run names ══
# task-bc902e08cdfd2ee7. The defect: ONE step of ONE job named `Stale verdict
# watch` mapped rc 1 ("a conflicted PR is asserting a stale green — go rebase or
# close #N") and rc 3/4/5/6/7/9 ("this run could not look, and names no pull
# request") all to `exit 1`. MEASURED on run 34589487018 (2026-09-11T10:29:43Z,
# main): rc 6 UNREACHABLE rendered as name `Stale verdict watch`, conclusion
# `failure` — character for character what an rc-1 verdict renders.
#
# The proof has to FORCE BOTH, which is why the rc->outcome table lives in
# scripts/stale-verdict-watch-route.sh instead of in a `run:` block nobody can
# drive offline. Two halves, and BOTH are needed:
#   (a) the router: for every rc, exactly the right role reds.
#   (b) the wiring: the workflow actually gives the two roles two different job
#       NAMES, and actually skips the verdict job on every read-fault rc. A
#       perfect router wired into one job proves nothing.
section "(m) a read fault and a stale green scream under different names"

route_rc() {  # role rc -> prints exit code, never dies
  local r=0
  bash "$ROUTE" "$1" "$2" >/dev/null 2>&1 || r=$?
  echo "$r"
}
# The fence, modelled from the verdict job's `if:` in the workflow. The wiring
# half below proves the workflow really carries exactly this set, so this
# function cannot quietly disagree with the YAML.
FAULT_RCS="3 4 5 6 7 9"
verdict_job() {
  case " $FAULT_RCS " in
    *" $1 "*) echo skipped; return ;;
  esac
  [ -z "$1" ] && { echo skipped; return; }
  if [ "$(route_rc verdict "$1")" = 0 ]; then echo green; else echo RED; fi
}
fault_job() {
  if [ "$(route_rc fault "$1")" = 0 ]; then echo green; else echo RED; fi
}

while read -r rc want_fault want_verdict note; do
  got_fault="$(fault_job "$rc")"
  got_verdict="$(verdict_job "$rc")"
  if [ "$got_fault" = "$want_fault" ] && [ "$got_verdict" = "$want_verdict" ]; then
    ok "rc=$rc: 'Stale verdict watch read fault' $got_fault, 'Stale verdict watch' $got_verdict ($note)"
  else
    bad "rc=$rc: fault job $got_fault (want $want_fault), verdict job $got_verdict (want $want_verdict) — $note"
  fi
done <<'TABLE'
0 green green clean:-neither-check-run-screams,-and-the-VERDICT-name-publishes-the-green
1 green green stale-green-on-an-OPEN-PR:-no-check-run-reds-main;-the-scream-reporter-files-it-(task-5d9df81856003c08)
2 green green PARTIAL-warning:-neither-check-run-screams
3 RED skipped CONFIGURATION-FAULT:-ONLY-the-fault-name-screams
4 RED skipped COMPUTE-FAULT:-ONLY-the-fault-name-screams
5 RED skipped BLIND-RUN:-ONLY-the-fault-name-screams
6 RED skipped UNREACHABLE-(run-34589487018):-ONLY-the-fault-name-screams,-verdict-name-SKIPPED-not-green
7 RED skipped DISTANCE-UNREADABLE:-ONLY-the-fault-name-screams
8 green RED BASELINE-DRIFT:-ONLY-'Stale-verdict-watch'-screams
9 RED skipped ROLLUP-BUDGET:-ONLY-the-fault-name-screams
10 green green AGED-CONFLICT-on-an-OPEN-PR:-no-check-run-reds-main;-the-scream-reporter-files-it-(task-5d9df81856003c08)
TABLE

# THE ROWS THAT CARRY THE WHOLE DEFECT, asserted AGAINST EACH OTHER rather
# than only against constants: the PAIR of check-run conclusions must DIFFER
# between a verdict-name red (rc 8 BASELINE DRIFT) and the measured transport
# silence (rc 6), and the name that screams must not be the same name. If a
# future edit fused the classes again, every row above could still be
# re-baselined one-by-one while this one could not be satisfied at all without
# a real split. rc 1 must stay off the fault name too: a stale green on an
# open PR is the verdict role's subject (since task-5d9df81856003c08 a green
# with a warning there, filed by the scream reporter), never a read fault.
pair1="$(fault_job 1)/$(verdict_job 1)"
pair8="$(fault_job 8)/$(verdict_job 8)"
pair6="$(fault_job 6)/$(verdict_job 6)"
if [ "$pair8" != "$pair6" ] && [ "$pair1" != "$pair6" ] && [ "$(verdict_job 8)" = RED ] && [ "$(fault_job 6)" = RED ] \
   && [ "$(fault_job 1)" != RED ] && [ "$(fault_job 8)" != RED ] && [ "$(verdict_job 6)" != RED ]; then
  ok "a baseline drift ($pair8), a stale green on an open PR ($pair1) and an UNREACHABLE transport silence ($pair6) are separated by name"
else
  bad "a baseline drift ($pair8), a stale green ($pair1) and an UNREACHABLE transport silence ($pair6) are not separated by name — the classes are fused"
fi

# On a read fault the verdict name must be SKIPPED, never green: "this run read
# no population" must not render as "nothing is asserting a stale green". A
# `|| true` softening would show up here as `green`.
for f in $FAULT_RCS; do
  if [ "$(verdict_job "$f")" = skipped ]; then
    ok "on rc=$f 'Stale verdict watch' is SKIPPED, not green — no population, no verdict"
  else
    bad "on rc=$f 'Stale verdict watch' renders $(verdict_job "$f") — a run that read nothing must never report success"
  fi
done

# The defensive arm: if the fence ever drifts and a read-fault rc DOES reach the
# verdict role, it must red as a ROUTING ERROR rather than answer a question it
# cannot.
for f in $FAULT_RCS; do
  if [ "$(route_rc verdict "$f")" != 0 ]; then
    ok "if the fence drifts and rc=$f reaches the verdict role anyway, the router reds instead of guessing"
  else
    bad "the verdict role passes on rc=$f — a drifted fence would render a green verdict with no population behind it"
  fi
done

# An rc the script does not define, and a MISSING rc (the shape an empty
# `needs.<job>.outputs.rc` takes when the upstream job died before writing
# GITHUB_OUTPUT), must never read as a pass in either role.
for bogus in 11 "" "x"; do
  bf="$(route_rc fault "$bogus")"; bv="$(route_rc verdict "$bogus")"
  if [ "$bf" != 0 ] && [ "$bv" != 0 ]; then
    ok "an undefined rc ('${bogus}') reds in both roles (fault=$bf verdict=$bv) — never a silent pass"
  else
    bad "an undefined rc ('${bogus}') passed a role (fault=$bf verdict=$bv)"
  fi
done

# ── MUTANT 1: the router SOFTENED. Every `exit 1` becomes `exit 0`; the rc=6
# fault arm must then pass, and the table above asserts it must not.
sed 's|^        exit 1$|        exit 0|' "$ROUTE" > "$TMP/route-softened.sh"
if cmp -s "$ROUTE" "$TMP/route-softened.sh"; then
  bad "(m) the softened-router mutant was never BUILT (no exit-1 arm matched) — the next assertion would prove nothing"
else
  mr=0
  bash "$TMP/route-softened.sh" fault 6 >/dev/null 2>&1 || mr=$?
  if [ "$mr" = 0 ]; then
    ok "(m) MUTANT 1: a softened router passes on rc=6, and the table above asserts it must RED"
  else
    bad "(m) MUTANT 1 did not reach the arm (softened copy still exits $mr on rc=6) — the table is unproven"
  fi
fi

# ── MUTANT 2: the router emits the FAULT name UNCONDITIONALLY (criterion 1's
# named mutation). Its fault role reds on rc=1 too, so the pair assertion above
# — which requires `fault_job 1 != RED` — must fail. Modelled by re-running the
# pair test against the mutant rather than by re-asserting a constant.
sed 's@^      0.1.2.8.10)$@      99)@' "$ROUTE" > "$TMP/route-always-fault.sh"
if grep -q '^      99)$' "$TMP/route-always-fault.sh" 2>/dev/null; then
  m_fault1=0
  bash "$TMP/route-always-fault.sh" fault 1 >/dev/null 2>&1 || m_fault1=$?
  if [ "$m_fault1" != 0 ]; then
    ok "(m) MUTANT 2: a router that emits the fault name unconditionally reds the fault role on rc=1 (exit $m_fault1), which the pair assertion above forbids"
  else
    bad "(m) MUTANT 2 did not take: the always-fault copy still passes the fault role on rc=1"
  fi
else
  bad "(m) MUTANT 2 was never BUILT — the pass-through arm did not match, so criterion 1's named mutation is unproven"
fi

# ── MUTANT 3: the two jobs RE-FUSED. Drop rc 6 from the fence and the verdict
# job would red on a transport silence exactly as it reds on a stale green —
# which is the original defect. Re-run the pair test with the fused fence.
fused_verdict_6="$( if [ "$(route_rc verdict 6)" = 0 ]; then echo green; else echo RED; fi )"
if [ "$fused_verdict_6/$(fault_job 6)" = "RED/RED" ] && [ "$fused_verdict_6" = "$(verdict_job 8)" ]; then
  ok "(m) MUTANT 3: with rc 6 dropped from the fence the verdict name reds on a transport silence (RED), identical to rc=8 — the fence is what separates them"
else
  bad "(m) MUTANT 3 proves nothing: an unfenced rc=6 renders '$fused_verdict_6' on the verdict role, so the fence is not what carries the split"
fi

# ── (b) THE WIRING. Two distinct job NAMES, each shelling its own role, and the
# verdict job fenced off EVERY read-fault rc. Parsed as YAML, not grepped: a
# `name:` is a structural fact, and a grep over prose that ARGUES about these
# names would match its own explanation.
wiring_read() {  # <yaml-file> <expected fault rcs>
  python3 - "$1" "$2" <<'PYWIRE'
import sys, re, yaml
d = yaml.safe_load(open(sys.argv[1]))
expected = set(sys.argv[2].split())
jobs = d.get("jobs") or {}
def job_with(role):
    hits = []
    for jid, j in jobs.items():
        for st in (j.get("steps") or []):
            if ("stale-verdict-watch-route.sh %s" % role) in (st.get("run") or ""):
                hits.append((jid, j.get("name") or jid, str(j.get("if") or "")))
    return hits
f, v = job_with("fault"), job_with("verdict")
problems = []
if len(f) != 1: problems.append("expected exactly 1 job shelling the router as `fault`, found %d" % len(f))
if len(v) != 1: problems.append("expected exactly 1 job shelling the router as `verdict`, found %d" % len(v))
if not problems:
    (fid, fname, fif), (vid, vname, vif) = f[0], v[0]
    if fid == vid:
        problems.append("both roles run in the SAME job `%s` — the failure classes still share one check-run name" % fid)
    if fname == vname:
        problems.append("both jobs render the SAME check-run name %r" % fname)
    if fname != "Stale verdict watch read fault":
        problems.append("the fault job's check-run name is %r" % fname)
    if vname != "Stale verdict watch":
        problems.append("the verdict job RENAMED the pre-existing check run to %r — the old name must keep publishing" % vname)
    vifq = vif.replace('"', "'")
    fenced = set(re.findall(r"!=\s*'(\d+)'", vifq))
    if fenced != expected:
        problems.append("the verdict job `%s` fences off %s, expected %s — an unfenced read fault would red it as a stale green"
                        % (vid, sorted(fenced) or "nothing", sorted(expected)))
    if "!= ''" not in vifq:
        problems.append("the verdict job `%s` does not fence off an EMPTY rc — a dead upstream would read as a verdict" % vid)
    if "needs" not in (jobs[vid] or {}):
        problems.append("the verdict job `%s` does not `needs:` the job that produces the rc" % vid)
    if not problems:
        print("OK %s|%s|fenced=%s" % (fname, vname, ",".join(sorted(fenced))))
if problems:
    print("BAD " + "; ".join(problems))
PYWIRE
}

if command -v python3 >/dev/null 2>&1 && python3 -c "import yaml" >/dev/null 2>&1; then
  wiring="$(wiring_read "$WF" "$FAULT_RCS")" || wiring="BAD the wiring reader itself failed"
  case "$wiring" in
    OK\ *) ok "the workflow wires the roles to two different check-run names: ${wiring#OK }" ;;
    *)     bad "workflow wiring: ${wiring#BAD }" ;;
  esac

  # ── MUTANT 4: the FENCE DROPPED from the YAML. Delete the rc-6 exclusion and
  # the wiring reader must say so — otherwise the reader is decoration.
  grep -v "outputs.rc != '6'" "$WF" > "$TMP/wf-unfenced.yml"
  if cmp -s "$WF" "$TMP/wf-unfenced.yml"; then
    bad "(m) MUTANT 4 was never BUILT — no rc-6 exclusion line matched in $WF"
  else
    mw="$(wiring_read "$TMP/wf-unfenced.yml" "$FAULT_RCS")" || mw="BAD reader failed"
    case "$mw" in
      BAD*) ok "(m) MUTANT 4: dropping rc 6 from the verdict job's fence is CAUGHT by the wiring reader — ${mw#BAD }" ;;
      *)    bad "(m) MUTANT 4 SURVIVED: the wiring reader accepted a workflow with no rc-6 fence ($mw)" ;;
    esac
  fi

  # ── MUTANT 5: the two jobs RENAMED to one name. The reader must refuse.
  sed "s|^    name: Stale verdict watch read fault$|    name: Stale verdict watch|" "$WF" > "$TMP/wf-onename.yml"
  if cmp -s "$WF" "$TMP/wf-onename.yml"; then
    bad "(m) MUTANT 5 was never BUILT — the fault job's name line did not match"
  else
    mw2="$(wiring_read "$TMP/wf-onename.yml" "$FAULT_RCS")" || mw2="BAD reader failed"
    case "$mw2" in
      BAD*) ok "(m) MUTANT 5: giving both jobs ONE check-run name is CAUGHT — ${mw2#BAD }" ;;
      *)    bad "(m) MUTANT 5 SURVIVED: the reader accepted two jobs under one name ($mw2)" ;;
    esac
  fi
else
  bad "python3+pyyaml unavailable — the wiring half of section (m) CANNOT READ, and an unread wiring is not a proven one"
fi

# ═══ (t) THE AGING BOUND (task-87f845f92d7884c8) ═════════════════════════════
#
# The row this replaces asked for "no CONFLICTING open PR right now", an EMPTY
# MOMENT no repository can hold. The bound is a rule instead: past 6h a
# CONFLICTING non-draft row no pin covers reds (rc 10) with its age; under it,
# the row is printed and does not red. Every probe below moves ONE timestamp
# and watches the verdict move, and the rows carry NO green at all — so the
# stale arm (rc 1) cannot be what reds them.
section "(t) the aging bound: past 6h reds with its age, younger is reported, unreadable fails closed"

T_NOW="2026-09-24T12:00:00Z"
t_row() { # <number> <committedDate|null> [isDraft] [head]
  jq -c -n --argjson n "$1" --arg c "$2" --argjson d "${3:-false}" \
    --arg h "${4:-7777777777abcdef0123456789abcdef01234567}" \
    '{number:$n, mergeable:"CONFLICTING", mergeStateStatus:"DIRTY", headRefOid:$h,
      updatedAt:"2026-09-24T11:59:00Z", isDraft:$d, statusCheckRollup:[]}
     + (if $c == "null" then {} else {headCommittedDate:$c} end)'
}
t_run() { # <fixture> [extra…] — the default bound, the pinned T_NOW clock
  local fx="$1"; shift
  SVW_NOW="$T_NOW" run_watch "$fx" --baseline "$NB.empty" "$@"
}

# (t1) PAST THE BOUND: committed 7h before now, no green anywhere → rc 10.
fixture "$TMP/t-aged.json" "$(t_row 9201 2026-09-24T05:00:00Z)"
out="$(t_run "$TMP/t-aged.json")"; rc=$?
[ "$rc" = "10" ] && ok "(t1) a CONFLICTING row 7h old exits 10 (AGED CONFLICT) with no stale green anywhere" \
  || bad "(t1) expected exit 10 for a 7h-old conflicting row, got $rc: $out"
grep -q "AGED   1 — #9201" <<<"$out" && ok "(t1) …#9201 is named AGED" || bad "(t1) #9201 not named AGED: $out"
grep -q "~ #9201  head 777777777  age 7h0m since 2026-09-24T05:00:00Z  \[AGED — FILED\]" <<<"$out" \
  && ok "(t1) …and the red carries its AGE and the timestamp it was measured from" \
  || bad "(t1) the aged row does not print its age and anchor: $out"
grep -q "^AGED — 1 CONFLICTING" <<<"$out" && ok "(t1) …and the verdict line says AGED" || bad "(t1) no AGED verdict line: $out"
grep -qE "NOVEL +0" <<<"$out" && ok "(t1) …while NOVEL stays 0: this red is the age arm, not the stale arm" \
  || bad "(t1) the stale arm reported this row — the probe is not isolating the age arm: $out"

# (t2) THE SAME ROW, 5h OLD → reported, NOT red. The one-field mutation.
fixture "$TMP/t-young.json" "$(t_row 9201 2026-09-24T07:00:00Z)"
out="$(t_run "$TMP/t-young.json")"; rc=$?
[ "$rc" = "0" ] && ok "(t2) the SAME row 5h old exits 0 — under the bound it does not red" \
  || bad "(t2) expected exit 0 for a 5h-old conflicting row, got $rc: $out"
grep -q "YOUNG  1 — #9201" <<<"$out" && ok "(t2) …and it is still REPORTED as YOUNG, not silenced" \
  || bad "(t2) the young conflicting row was not reported: $out"
grep -q "~ #9201  head 777777777  age 5h0m since 2026-09-24T07:00:00Z  \[YOUNG — under the bound\]" <<<"$out" \
  && ok "(t2) …with its age" || bad "(t2) the young row does not print its age: $out"

# (t3) THE EDGE: exactly 6h is inside the bound, 6h + 1 minute is past it.
fixture "$TMP/t-edge.json" "$(t_row 9201 2026-09-24T06:00:00Z)"
out="$(t_run "$TMP/t-edge.json")"; rc=$?
[ "$rc" = "0" ] && ok "(t3) exactly 6h0m is inside the bound (exit 0)" || bad "(t3) 6h0m exited $rc"
fixture "$TMP/t-edge2.json" "$(t_row 9201 2026-09-24T05:59:00Z)"
out="$(t_run "$TMP/t-edge2.json")"; rc=$?
[ "$rc" = "10" ] && ok "(t3) 6h1m is past it (exit 10)" || bad "(t3) 6h1m exited $rc, expected 10"

# (t4) AN UNREADABLE AGE FAILS CLOSED — never age 0. Three shapes: no anchor at
# all, an anchor that does not parse, and one in the future.
for shape in "null" "yesterday" "2026-09-24T14:00:00Z"; do
  fixture "$TMP/t-unread.json" "$(t_row 9201 "$shape")"
  out="$(t_run "$TMP/t-unread.json")"; rc=$?
  if [ "$rc" = "10" ] && grep -q "age UNREADABLE" <<<"$out"; then
    ok "(t4) committedDate='$shape' → age UNREADABLE, exit 10: it fails closed"
  else
    bad "(t4) committedDate='$shape' exited $rc — an unreadable age must red, never read as 0: $out"
  fi
done

# (t5) THE SERVER TIME CAPS A FUTURE COMMITTER CLOCK. committedDate says 1h
# from now; a check on that head COMPLETED 7h ago (server time), so the head
# existed 7h ago. The anchor is the EARLIER one → aged, not "young" or unread.
fixture "$TMP/t-skew.json" "$(jq -c '.headCommittedDate = "2026-09-24T13:00:00Z"
  | .statusCheckRollup = [{__typename:"CheckRun", name:"not-required", status:"COMPLETED",
                           conclusion:"FAILURE", completedAt:"2026-09-24T05:00:00Z"}]' <<<"$(t_row 9201 null)")"
out="$(t_run "$TMP/t-skew.json")"; rc=$?
[ "$rc" = "10" ] && grep -q "age 7h0m since 2026-09-24T05:00:00Z" <<<"$out" \
  && ok "(t5) a future committedDate is capped by the head's first completed check (age 7h, exit 10)" \
  || bad "(t5) expected exit 10 at age 7h from the check time, got $rc: $out"

# (t6) A DRAFT past the bound is PRINTED with its age and NOT failed on.
fixture "$TMP/t-draft.json" "$(t_row 9201 2026-09-24T05:00:00Z true)"
out="$(t_run "$TMP/t-draft.json")"; rc=$?
[ "$rc" = "0" ] && grep -q "~ #9201 .*age 7h0m.*\[DRAFT — printed, NOT failed on\]" <<<"$out" \
  && ok "(t6) a 7h-old DRAFT is printed with its age and exits 0" \
  || bad "(t6) expected exit 0 and a printed draft age row, got $rc: $out"

# (t7) THE PIN COVERS THE AGE ARM, on the same (number, head) key.
printf '9201 7777777777 2026-09-24 pinned by the harness to prove the age arm honours a pin\n' > "$NB.t-pin"
out="$(SVW_NOW="$T_NOW" run_watch "$TMP/t-aged.json" --baseline "$NB.t-pin")"; rc=$?
[ "$rc" = "0" ] && grep -q "PINNED 1 — #9201" <<<"$out" \
  && ok "(t7) a pinned aged row is KNOWN (PINNED 1) and exits 0" \
  || bad "(t7) expected exit 0 and PINNED 1 for a pinned aged row, got $rc: $out"

# (t8) THE BOUND IS AN ARGUMENT, and a bad one is a configuration fault.
out="$(t_run "$TMP/t-aged.json" --max-conflict-age-hours 8)"; rc=$?
[ "$rc" = "0" ] && ok "(t8) the same 7h row under --max-conflict-age-hours 8 exits 0 — the flag is live" \
  || bad "(t8) --max-conflict-age-hours 8 did not move the verdict (exit $rc)"
for badv in 0 abc ""; do
  out="$(t_run "$TMP/t-aged.json" --max-conflict-age-hours "$badv")"; rc=$?
  [ "$rc" = "3" ] && ok "(t8) --max-conflict-age-hours '$badv' is a configuration fault (3)" \
    || bad "(t8) --max-conflict-age-hours '$badv' exited $rc, expected 3"
done
out="$(SVW_NOW="not-a-time" run_watch "$TMP/t-aged.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "3" ] && ok "(t8) an unparseable clock is a configuration fault (3), never 'nothing is old'" \
  || bad "(t8) an unparseable clock exited $rc, expected 3"

# (t9) THE WORKFLOW STATES THE BOUND, and runs it on a SCHEDULE. A PR ages while
# nothing happens, so the clock-driven leg is the one that enforces this.
grep -q -- '--max-conflict-age-hours 6' "$WF" \
  && ok "(t9) the workflow passes --max-conflict-age-hours 6 explicitly" \
  || bad "(t9) the workflow does not state the 6h bound"
grep -qE '^\s*- cron: "\*/30 \* \* \* \*"' "$WF" \
  && ok "(t9) …and the */30 schedule leg is what enforces it" || bad "(t9) no */30 schedule leg"

# THERE MUST BE NO push: TRIGGER. Standing stale verdicts already reach the
# alert issue from scheduled and dispatched reads.
if grep -qE '^  push[[:space:]]*:' "$WF"; then
  bad "(t9) a push trigger would report standing stale verdicts on main pushes"
else
  ok "(t9) the watch has no push trigger"
fi
grep -qE '^  workflow_dispatch:' "$WF" \
  && ok "(t9) the cron overdue probe can dispatch the watch" \
  || bad "(t9) no workflow_dispatch trigger for the fallback"

# (t10) THE LIVE PATH carries committedDate. --fixture never touches
# ROLLUP_QUERY, so a stubbed gh serves a real page + a real per-PR rollup whose
# ONLY timestamp is commit.committedDate.
TSTUB="$TMP/t-stub"; mkdir -p "$TSTUB/bin"
t_live() { # <committedDate> -> output; rc is the script's
  jq -n '{data:{repository:{pullRequests:{pageInfo:{hasNextPage:false,endCursor:null},
          nodes:[{number:9202, mergeable:"CONFLICTING", updatedAt:"2026-09-24T11:59:00Z",
                  headRefOid:"5555555555abcdef0123456789abcdef01234567", isDraft:false}]}}}}' > "$TSTUB/page.json"
  jq -n --arg c "$1" '{data:{repository:{pullRequest:{number:9202, mergeStateStatus:"DIRTY",
          commits:{nodes:[{commit:{committedDate:$c, statusCheckRollup:{contexts:{nodes:[]}}}}]}}}}}' > "$TSTUB/rollup.json"
  printf '#!/usr/bin/env bash\ncase "$*" in *"pullRequest(number:"*) cat "%s" ;; *graphql*) cat "%s" ;; *) echo "[]" ;; esac\n' \
    "$TSTUB/rollup.json" "$TSTUB/page.json" > "$TSTUB/bin/gh"
  chmod +x "$TSTUB/bin/gh"
  env PATH="$TSTUB/bin:/usr/bin:/bin:/usr/sbin:/sbin" GH_TOKEN=stub SVW_NOW="$T_NOW" \
    bash "$WATCH" --commits "$COMMITS" --spec "$SPEC" --repo FRIKKern/barkpark --baseline "$NB.empty" 2>&1
}
out="$(t_live 2026-09-24T05:00:00Z)"; rc=$?
[ "$rc" = "10" ] && grep -q "age 7h0m since 2026-09-24T05:00:00Z" <<<"$out" \
  && ok "(t10) LIVE path: committedDate travels ROLLUP_QUERY → the age arm (7h, exit 10)" \
  || bad "(t10) LIVE path did not age the row from committedDate (exit $rc): $out"
out="$(t_live 2026-09-24T11:00:00Z)"; rc=$?
[ "$rc" = "0" ] && ok "(t10) …and the same live row committed 1h ago exits 0" \
  || bad "(t10) the 1h live row exited $rc: $out"
# MUTATION: drop committedDate from the live query. The row then has no anchor
# and must FAIL CLOSED (10, UNREADABLE) — not quietly read as young.
sed 's/commit{ committedDate statusCheckRollup{/commit{ statusCheckRollup{/' "$WATCH" > "$TMP/mut-nocd.sh"
if cmp -s "$WATCH" "$TMP/mut-nocd.sh"; then
  bad "(t10) the no-committedDate mutant was never BUILT — ROLLUP_QUERY moved"
else
  jq '.data.repository.pullRequest.commits.nodes[0].commit |= del(.committedDate)' "$TSTUB/rollup.json" > "$TSTUB/r2" && mv "$TSTUB/r2" "$TSTUB/rollup.json"
  out="$(env PATH="$TSTUB/bin:/usr/bin:/bin:/usr/sbin:/sbin" GH_TOKEN=stub SVW_NOW="$T_NOW" \
    bash "$TMP/mut-nocd.sh" --commits "$COMMITS" --spec "$SPEC" --repo FRIKKern/barkpark --baseline "$NB.empty" 2>&1)"; rc=$?
  [ "$rc" = "10" ] && grep -q "age UNREADABLE" <<<"$out" \
    && ok "(t10) MUTANT: with committedDate gone the live row FAILS CLOSED (10, UNREADABLE), never young" \
    || bad "(t10) MUTANT: a live row with no anchor exited $rc: $out"
fi

# ═══ (u) c0 + c1: the healed arm is REACHABLE and QUIET where it should be, and
# a green check run says WHICH green it is (task-87f845f92d7884c8) ══════════
section "(u) the healed arm across both arms, and rc 0 vs rc 2 without a log"

# (u1) FIRES. A pinned PR that recovers: rebased (new head) and now MERGEABLE.
# Neither arm reports the pinned (number, head) → rc 8, and it says why.
fixture "$TMP/u-rebased.json" "$(jq -c '.mergeable = "MERGEABLE" | .mergeStateStatus = "CLEAN"
  | .headRefOid = "8888888888abcdef0123456789abcdef01234567"' <<<"$(t_row 9201 2026-09-24T11:30:00Z)")"
out="$(SVW_NOW="$T_NOW" run_watch "$TMP/u-rebased.json" --baseline "$NB.t-pin")"; rc=$?
[ "$rc" = "8" ] && grep -q "HEALED 1 — #9201" <<<"$out" \
  && ok "(u1) FIRES: a pinned PR that was rebased and is now MERGEABLE exits 8, HEALED 1 — #9201" \
  || bad "(u1) a recovered pinned PR did not fire the healed arm (exit $rc): $out"
grep -q "still open, and no longer asserting a stale green, nor CONFLICTING past the age bound" <<<"$out" \
  && ok "(u1) …and names BOTH arms in why it healed" || bad "(u1) healed reason does not name both arms: $out"

# (u2) QUIET. The pinned PR did NOT recover: same head, still CONFLICTING and
# 7h old, with no stale green (its greens are gone). The stale arm alone would
# call it healed and tell a human to delete a line that re-reds as AGED on the
# next run. It is still reported by the AGE arm, so it is not healed.
out="$(SVW_NOW="$T_NOW" run_watch "$TMP/t-aged.json" --baseline "$NB.t-pin")"; rc=$?
[ "$rc" = "0" ] && grep -q "HEALED 0" <<<"$out" && grep -q "PINNED 1 — #9201" <<<"$out" \
  && ok "(u2) QUIET: a pinned PR still CONFLICTING past the bound is NOT healed (exit 0, HEALED 0, PINNED 1)" \
  || bad "(u2) a pinned, still-aged PR was treated as healed (exit $rc): $out"
# (u2m) MUTATION: healed consults the stale arm only. (u2) must flip to 8.
sed 's/| (\$R + \$A) as \$RALL/| $R as $RALL/' "$WATCH" > "$TMP/mut-rall.sh"
if cmp -s "$WATCH" "$TMP/mut-rall.sh"; then
  bad "(u2m) the stale-only-healed mutant was never BUILT — the RALL line moved"
else
  out="$(env PATH="$NOGH:/usr/bin:/bin:/usr/sbin:/sbin" SVW_NOW="$T_NOW" bash "$TMP/mut-rall.sh" --fixture "$TMP/t-aged.json" \
    --commits "$COMMITS" --spec "$SPEC" --repo FRIKKern/barkpark --baseline "$NB.t-pin" 2>&1)"; rc=$?
  [ "$rc" = "8" ] \
    && ok "(u2m) MUTANT: with healed reading the stale arm only, the same still-aged pin wrongly exits 8 — (u2) is load-bearing" \
    || bad "(u2m) MUTANT survived: stale-only healed still exited $rc on a still-aged pin"
fi

# (u3) A HEALED PIN UNDER A LOUDER RED is still on the page a human opens
# first. rc 1 wins the exit code, so without the summary headline the healed
# fact lived only in the log.
fixture "$TMP/u-mixed.json" "$(pr_row 9001 CONFLICTING DIRTY "$(full_set "$OLD")")"
: > "$TMP/u-summary.md"
out="$(GITHUB_STEP_SUMMARY="$TMP/u-summary.md" SVW_NOW="$T_NOW" run_watch "$TMP/u-mixed.json" --baseline "$NB.t-pin")"; rc=$?
[ "$rc" = "1" ] && grep -q "^## stale-verdict-watch rc=1 — NOVEL STALE GREEN" "$TMP/u-summary.md" \
  && grep -q "healed 1" "$TMP/u-summary.md" \
  && ok "(u3) rc 1 masks rc 8 in the exit code, and the summary headline still says rc=1 AND healed 1" \
  || bad "(u3) the healed pin under a novel red is not in the summary headline (exit $rc): $(cat "$TMP/u-summary.md")"

# (u4) c1 — EVERY verdict rc emits exactly ONE annotation titled with its rc.
ann() { bash "$ROUTE" verdict "$1" 2>&1 | grep -E '^::(notice|warning|error) title=stale-verdict-watch rc='"$1"' ' ; }
for r in 0 1 2 8 10; do
  n="$(ann "$r" | grep -c . || true)"
  [ "$n" = "1" ] && ok "(u4) rc=$r emits exactly one annotation titled 'stale-verdict-watch rc=$r'" \
    || bad "(u4) rc=$r emits $n rc-titled annotation(s), expected 1: $(route_say verdict "$r")"
done
lvl0="$(ann 0 | sed 's/^::\([a-z]*\) .*/\1/')"; lvl2="$(ann 2 | sed 's/^::\([a-z]*\) .*/\1/')"
if [ "$(route_exit verdict 0)" = 0 ] && [ "$(route_exit verdict 2)" = 0 ] \
   && [ "$lvl0" = notice ] && [ "$lvl2" = warning ] && [ "$(ann 0)" != "$(ann 2)" ]; then
  ok "(u4) BOTH greens conclude success, and rc 0 is a NOTICE while rc 2 is a WARNING — distinguishable from the check run's annotations alone"
else
  bad "(u4) rc 0 and rc 2 are not distinguishable without the log: 0='$lvl0' 2='$lvl2'"
fi
: > "$TMP/u-route-summary.md"
GITHUB_STEP_SUMMARY="$TMP/u-route-summary.md" bash "$ROUTE" verdict 2 >/dev/null 2>&1
grep -q "^## Stale verdict watch: rc=2 PARTIAL (green, and NOT rc 0)" "$TMP/u-route-summary.md" \
  && ok "(u4) …and rc 2 heads the verdict job's summary" \
  || bad "(u4) rc 2 did not head the job summary: $(cat "$TMP/u-route-summary.md")"
# (u4m) MUTATION: make rc 2 annotate exactly like rc 0. The distinguisher above
# must then fail — otherwise it was never measuring anything.
sed 's/::warning title=stale-verdict-watch rc=2 PARTIAL - this green is NOT rc 0::rows/::notice title=stale-verdict-watch rc=0 CLEAN::rows/' \
  "$ROUTE" > "$TMP/route-fused-green.sh"
if cmp -s "$ROUTE" "$TMP/route-fused-green.sh"; then
  bad "(u4m) the fused-green mutant was never BUILT — the rc 2 annotation moved"
else
  m2="$(bash "$TMP/route-fused-green.sh" verdict 2 2>&1 | grep -cE '^::warning title=stale-verdict-watch rc=2 ' || true)"
  [ "$m2" = "0" ] \
    && ok "(u4m) MUTANT: an rc 2 annotated as rc 0 loses its rc-2 annotation, which (u4) requires — the check can fail" \
    || bad "(u4m) MUTANT survived: the fused router still emits an rc-2 annotation"
fi

# (u5) END TO END: the WATCH's own step summary headline names rc 2 on a
# partial-coverage run — one MERGEABLE row read, one UNKNOWN.
fixture "$TMP/u-partial.json" \
  "$(pr_row 9401 MERGEABLE CLEAN "$(full_set "$OLD")")" \
  "$(pr_row 9402 UNKNOWN null "$(full_set "$OLD")")"
: > "$TMP/u-partial.md"
out="$(GITHUB_STEP_SUMMARY="$TMP/u-partial.md" run_watch "$TMP/u-partial.json" --baseline "$NB.empty")"; rc=$?
[ "$rc" = "2" ] && grep -q "^## stale-verdict-watch rc=2 — PARTIAL" "$TMP/u-partial.md" \
  && ok "(u5) a partial run exits 2 and its summary headline says rc=2 PARTIAL, not a bare green" \
  || bad "(u5) expected exit 2 and an rc=2 headline, got $rc: $(cat "$TMP/u-partial.md")"

# ═══ (w) a stale verdict on an OPEN PR does not red main, and still reaches a human ═══
# task-5d9df81856003c08. Every run of this workflow is scheduled or dispatched
# on main, so its check runs land on MAIN'S HEAD COMMIT. Until this change rc 1
# and rc 10 failed `Stale verdict watch` there: run 50664646797 red main
# 4c224c500 because #37316 had been conflicting for 21 minutes. Nothing on main
# was broken. The halves, and all are needed:
#   (w1) the router: rc 1 and rc 10 conclude success WITH a warning that names
#        the rc; rc 8 (a stale line committed to main) still reds.
#   (w2) the reporter's `if:`s, EVALUATED: the job runs on every main read the
#        fault job finished, the main-key step only when the verdict job did
#        not succeed, the per-PR step whenever the run was not cancelled.
#   (w3) the wiring: the report travels watch → outputs → verdict + reporter.
#   (w4/w5) mutants: each of (w2) and (w3) can fail.
# Section (x) then proves the per-PR step WRITES, against a fake GitHub API.
section "(w) a stale verdict on an open PR does not red main, and still reaches a human"

for r in 1 10; do
  lvl="$(ann "$r" | sed 's/^::\([a-z]*\) .*/\1/')"
  if [ "$(route_exit verdict "$r")" = 0 ] && [ "$lvl" = warning ] && ann "$r" | grep -q 'main is not red'; then
    ok "(w1) rc=$r concludes success with a WARNING annotation that says main is not red"
  else
    bad "(w1) rc=$r: exit $(route_exit verdict "$r"), annotation level '$lvl' — an open PR's stale verdict must not red main, and must not pass silently"
  fi
done
[ "$(route_exit verdict 8)" != 0 ] \
  && ok "(w1) rc=8 BASELINE DRIFT still reds: it is a wrong line committed to main, which is main's own fault" \
  || bad "(w1) rc=8 BASELINE DRIFT passes — a stale baseline on main must still red"

# Every GitHub expression token the reporter uses is mapped onto a Python
# value for one modelled run, then the expression is evaluated. A token the
# model does not know refuses rather than guessing.
wiring_eval() {  # <yaml-file> -> "OK <facts>" | "BAD <why>"
  python3 - "$1" <<'PYW'
import sys, re, yaml
d = yaml.safe_load(open(sys.argv[1]))
jobs = d.get("jobs") or {}
rep = jobs.get("report-stale-verdict-watch-scream") or {}
fault = jobs.get("stale-verdict-watch-fault") or {}
verd = jobs.get("stale-verdict-watch") or {}
def ev(expr, env):
    e = str(expr).strip()
    if e.startswith("${{") and e.endswith("}}"):
        e = e[3:-2]
    for k in sorted(env, key=len, reverse=True):
        e = e.replace(k, repr(env[k]))
    e = e.replace("&&", " and ").replace("||", " or ").replace("!=", "\x00").replace("!", " not ").replace("\x00", " != ")
    if re.search(r"[A-Za-z_][A-Za-z0-9_.-]*\(", e) or "needs." in e or "github." in e:
        raise ValueError("unmodelled token: " + e)
    return bool(eval(e, {"__builtins__": {}}, {}))
def job_env(ref, fault_res, verd_res):
    return {"always()": True, "success()": fault_res == "success" and verd_res == "success",
            "failure()": "failure" in (fault_res, verd_res), "cancelled()": verd_res == "cancelled",
            "github.ref": ref, "needs.stale-verdict-watch-fault.result": fault_res,
            "needs.stale-verdict-watch.result": verd_res}
problems, facts = [], []
try:
    jif = rep.get("if", "")
    cases = [("main, verdict green", "refs/heads/main", "success", "success", True),
             ("main, verdict red", "refs/heads/main", "success", "failure", True),
             ("main, verdict cancelled", "refs/heads/main", "success", "cancelled", True),
             ("topic branch", "refs/heads/topic", "success", "success", False),
             ("read fault", "refs/heads/main", "failure", "skipped", False)]
    for label, ref, fr, vr, want in cases:
        got = ev(jif, job_env(ref, fr, vr))
        if got != want:
            problems.append("job if: %s -> %s, want %s" % (label, got, want))
    steps = rep.get("steps") or []
    main_steps = [s for s in steps if "file-ci-failure-issue.sh" in (s.get("run") or "")]
    pr_steps = [s for s in steps if "stale-verdict-watch-file.sh" in (s.get("run") or "")]
    if len(main_steps) != 1 or len(pr_steps) != 1:
        problems.append("expected one main-key step and one per-PR step, found %d and %d" % (len(main_steps), len(pr_steps)))
    else:
        ms, ps = main_steps[0], pr_steps[0]
        if (ms.get("env") or {}).get("CI_FAILURE_KEY") != "stale-verdict-watch-main":
            problems.append("the main-key step does not file CI_FAILURE_KEY stale-verdict-watch-main")
        for vr, want in (("success", False), ("failure", True), ("cancelled", True)):
            env = job_env("refs/heads/main", "success", vr); env["cancelled()"] = False
            if ev(ms.get("if", "success()"), env) != want:
                problems.append("main-key step with verdict %s fires=%s, want %s" % (vr, not want, want))
        for canc, want in ((False, True), (True, False)):
            env = job_env("refs/heads/main", "success", "success"); env["cancelled()"] = canc
            if ev(ps.get("if", "success()"), env) != want:
                problems.append("per-PR step with cancelled()=%s fires=%s, want %s" % (canc, not want, want))
        args = re.findall(r"needs\.stale-verdict-watch-fault\.outputs\.(\w+)", ps.get("run") or "")
        if args != ["report", "novel", "aged", "unknown"]:
            problems.append("the per-PR step passes %s, want report novel aged unknown in that order" % args)
        if "GITHUB_TOKEN" not in (ps.get("env") or {}):
            problems.append("the per-PR step carries no GITHUB_TOKEN")
    if "issues" not in (rep.get("permissions") or {}):
        problems.append("the reporter lost issues: write")
    outs = fault.get("outputs") or {}
    for k in ("rc", "report", "healed", "novel", "aged", "unknown"):
        if ("steps.watch.outputs.%s" % k) not in str(outs.get(k, "")):
            problems.append("the fault job does not publish %s from the watch step" % k)
    wstep = [s for s in (fault.get("steps") or []) if s.get("id") == "watch"]
    if not wstep or "SVW_REPORT_FILE" not in (wstep[0].get("env") or {}) \
       or not re.search(r'cat "\$SVW_REPORT_FILE" >> "\$GITHUB_OUTPUT"', wstep[0].get("run") or ""):
        problems.append("the watch step does not write SVW_REPORT_FILE into GITHUB_OUTPUT")
    vrun = " ".join((s.get("run") or "") for s in (verd.get("steps") or []))
    if not re.search(r'route\.sh verdict "\$\{\{ needs\.stale-verdict-watch-fault\.outputs\.rc \}\}" "\$\{\{ needs\.stale-verdict-watch-fault\.outputs\.healed \}\}"', vrun):
        problems.append("the verdict job does not hand the healed count to the router as its third argument")
except Exception as ex:
    problems.append("cannot evaluate: %s" % ex)
print(("BAD " + "; ".join(problems)) if problems else "OK reporter runs on every main read; main key only on a red/cancelled verdict; per-PR step unless cancelled; report wired")
PYW
}
if command -v python3 >/dev/null 2>&1 && python3 -c "import yaml" >/dev/null 2>&1; then
  wv="$(wiring_eval "$WF")" || wv="BAD the reader itself failed"
  case "$wv" in
    OK\ *) ok "(w2/w3) ${wv#OK }" ;;
    *)     bad "(w2/w3) ${wv#BAD }" ;;
  esac
  # (w4) MUTANT: the healed count dropped from the verdict step.
  sed 's| "\${{ needs.stale-verdict-watch-fault.outputs.healed }}"$||' "$WF" > "$TMP/wf-no-healed.yml"
  if cmp -s "$WF" "$TMP/wf-no-healed.yml"; then
    bad "(w4) the no-healed mutant was never BUILT"
  else
    case "$(wiring_eval "$TMP/wf-no-healed.yml")" in
      BAD*healed*) ok "(w4) MUTANT: a verdict step without the healed count is CAUGHT" ;;
      *)           bad "(w4) MUTANT survived: the reader accepted a verdict step without the healed count" ;;
    esac
  fi
  # (w5) MUTANT: the reporter back on `failure() || cancelled()` alone — the
  # shape that stops filing open PRs once they no longer fail anything.
  sed "s/^    if: always() && github.ref == 'refs\/heads\/main' && needs.stale-verdict-watch-fault.result == 'success'$/    if: (failure() || cancelled()) \&\& github.ref == 'refs\/heads\/main' \&\& needs.stale-verdict-watch-fault.result == 'success'/" \
    "$WF" > "$TMP/wf-failure-only.yml"
  if cmp -s "$WF" "$TMP/wf-failure-only.yml"; then
    bad "(w5) the failure-only mutant was never BUILT"
  else
    case "$(wiring_eval "$TMP/wf-failure-only.yml")" in
      BAD*"verdict green"*) ok "(w5) MUTANT: a reporter that only runs on failure() is CAUGHT — it would skip every green read" ;;
      *)                    bad "(w5) MUTANT survived: a failure()-only reporter passed the evaluation" ;;
    esac
  fi
else
  bad "python3+pyyaml unavailable — (w2/w3) CANNOT READ the reporter's wiring, and an unread wiring is not a proven one"
fi

# ═══ (x) the per-PR filing WRITES, even with an escalated issue open ═══════════
# Fable's block on #37321: file-ci-failure-issue.sh writes NOTHING once its key
# has escalated, and #37291 `stale-verdict-watch-main [ESCALATED after 3
# repeats]` was open, so a reporter that only RUNS proved nothing. These rows
# drive scripts/stale-verdict-watch-file.sh and the REAL filer against a fake,
# stateful GitHub API on 127.0.0.1 (an ephemeral port) and count the WRITES it
# received. Two mutants: one shared key, and no resolve.
section "(x) the per-PR filing writes, even with an escalated issue open"

FILE_SH="$REPO_ROOT/scripts/stale-verdict-watch-file.sh"
FILER_SH="$REPO_ROOT/scripts/file-ci-failure-issue.sh"
X="$TMP/x"; mkdir -p "$X"
cat > "$X/fake.py" <<'PYF'
import json, sys, time, re
from http.server import BaseHTTPRequestHandler, HTTPServer
STORE, LOG, PORT = sys.argv[1], sys.argv[2], sys.argv[3]
def load():
    with open(STORE) as f: return json.load(f)
def save(st):
    with open(STORE, "w") as f: json.dump(st, f)
def log(line):
    with open(LOG, "a") as f: f.write(line + "\n")
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, payload):
        raw = json.dumps(payload).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw))); self.end_headers(); self.wfile.write(raw)
    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")
    def do_GET(self):
        # Honest paging: newest first (number descending), per_page per page,
        # filtered on the `labels` parameter, as GitHub answers it.
        path, _, q = self.path.partition("?")
        arg = lambda k, d: (re.search(r"(?:^|&)" + k + r"=([^&]+)", q) or [0, d])[1]
        page, per, label = int(arg("page", "1")), int(arg("per_page", "30")), arg("labels", "")
        st = load()
        rows = sorted([i for i in st["issues"] if i["state"] == "open"
                       and (not label or label in [l["name"] for l in i["labels"]])],
                      key=lambda i: -i["number"])
        out = [dict(i, assignees=[{"login": "acme"}]) for i in rows[(page - 1) * per: page * per]]
        self.send(200, out)
    def do_POST(self):
        b = self.body(); st = load(); path = self.path.split("?")[0]
        m = re.match(r".*/issues/(\d+)/comments$", path)
        if m:
            for i in st["issues"]:
                if i["number"] == int(m.group(1)): i["comments"] += 1
            save(st); log("COMMENT %s" % m.group(1)); return self.send(201, {})
        n = st["next"]; st["next"] += 1
        st["issues"].append({"number": n, "title": b.get("title", ""), "state": "open", "comments": 0,
                             "created_at": "2026-12-20T00:00:00Z",
                             "labels": [{"name": l} for l in b.get("labels", [])], "body": b.get("body", "")})
        save(st); log("CREATE %s %s" % (n, b.get("title", ""))); self.send(201, {"number": n, "assignees": [{"login": "acme"}]})
    def do_PATCH(self):
        b = self.body(); st = load(); n = int(self.path.split("?")[0].rsplit("/", 1)[1])
        for i in st["issues"]:
            if i["number"] == n:
                if "state" in b: i["state"] = b["state"]
                if "title" in b: i["title"] = b["title"]
                if "labels" in b: i["labels"] = [{"name": l} for l in b["labels"]]
        save(st); log("PATCH %s %s" % (n, b.get("state", ""))); self.send(200, {})
srv = HTTPServer(("127.0.0.1", 0), H)
with open(PORT, "w") as f: f.write(str(srv.server_address[1]))
srv.timeout = 1
deadline = time.time() + 180
while time.time() < deadline:
    srv.handle_request()
PYF
x_seed() {  # the live shape on 2026-12-20: the shared key and an old PR key, both ESCALATED
  cat > "$X/store.json" <<'SEED'
{"next": 900, "issues": [
 {"number": 37291, "title": "CI failure: stale-verdict-watch-main [ESCALATED after 3 repeats]", "state": "open", "comments": 4,
  "created_at": "2026-12-20T08:40:00Z", "labels": [{"name": "ci-failure"}, {"name": "ci-failure-escalated"}]},
 {"number": 500, "title": "CI failure: stale-verdict-watch-pr-100 [ESCALATED after 3 repeats]", "state": "open", "comments": 4,
  "created_at": "2026-12-19T08:40:00Z", "labels": [{"name": "ci-failure"}, {"name": "ci-failure-escalated"}]}]}
SEED
  : > "$X/log"
}
x_seed
python3 "$X/fake.py" "$X/store.json" "$X/log" "$X/port" >/dev/null 2>&1 &
X_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$X/port" ] && break; sleep 0.2; done
if [ ! -s "$X/port" ]; then
  bad "(x) the fake GitHub API did not start — the per-PR filing is UNPROVEN"
else
  X_API="http://127.0.0.1:$(cat "$X/port")"
  x_file() {  # <script> <report> <novel> <aged> <unknown> -> exit code; output in $X/out
    local r=0
    env GITHUB_API_URL="$X_API" GITHUB_TOKEN=fake-token-for-the-harness GITHUB_REPOSITORY=acme/repo \
      GITHUB_RUN_ID=1 GITHUB_WORKFLOW=stale-verdict-watch SVW_FILER="$FILER_SH" \
      bash "$@" > "$X/out" 2>&1 || r=$?
    echo "$r"
  }
  x_open() { jq -r --arg t "$1" '[.issues[] | select(.state == "open" and ((.title == $t) or (.title | startswith($t + " [ESCALATED"))))] | length' "$X/store.json"; }

  # (x1) a NEW stale PR while the shared key AND an old PR key are escalated.
  r="$(x_file "$FILE_SH" ok "200" "" "")"
  if [ "$r" = 0 ] && grep -q "^CREATE [0-9]* CI failure: stale-verdict-watch-pr-200$" "$X/log"; then
    ok "(x1) a new stale PR (#200) OPENS its own issue while #37291 and pr-100 sit escalated — a write, not a silent notice"
  else
    bad "(x1) no issue was opened for #200 (exit $r): $(cat "$X/log") $(tail -3 "$X/out")"
  fi
  [ "$(x_open 'CI failure: stale-verdict-watch-pr-100')" = 0 ] && grep -q "^PATCH 500 closed$" "$X/log" \
    && ok "(x1) …and pr-100, no longer reported and not unknown, is CLOSED, escalated or not" \
    || bad "(x1) the cleared pr-100 issue was not closed: $(cat "$X/log")"
  grep -q "PATCH 37291\|COMMENT 37291" "$X/log" \
    && bad "(x1) the per-PR step touched the shared stale-verdict-watch-main issue" \
    || ok "(x1) …and the shared main-key issue is not touched by the per-PR step"

  # (x2) the same PR still stale on the next read: a comment on ITS issue.
  : > "$X/log"
  r="$(x_file "$FILE_SH" ok "200" "" "")"
  [ "$r" = 0 ] && grep -q "^COMMENT 900$" "$X/log" && ! grep -q "^CREATE" "$X/log" \
    && ok "(x2) the next read appends to #200's own issue and opens no duplicate" \
    || bad "(x2) expected one comment on issue 900 and no create (exit $r): $(cat "$X/log")"

  # (x3) #100 goes stale AGAIN after its issue was closed, and #200 clears.
  : > "$X/log"
  r="$(x_file "$FILE_SH" ok "" "100" "")"
  if [ "$r" = 0 ] && grep -q "^CREATE [0-9]* CI failure: stale-verdict-watch-pr-100$" "$X/log" \
     && grep -q "^PATCH 900 closed$" "$X/log"; then
    ok "(x3) an AGED #100 opens a FRESH issue (its escalated one was closed when it cleared) and the cleared #200 is closed"
  else
    bad "(x3) expected a fresh pr-100 issue and pr-200 closed (exit $r): $(cat "$X/log")"
  fi
  jq -e '[.issues[] | select(.title == "CI failure: stale-verdict-watch-pr-100" and .state == "open") | .body] | first | test("6 h bound")' "$X/store.json" >/dev/null 2>&1 \
    && ok "(x3) …and the aged issue says it is the age bound, not a stale green" \
    || bad "(x3) the aged issue body does not name the age bound"

  # (x4) an UNKNOWN row is never resolved.
  : > "$X/log"
  r="$(x_file "$FILE_SH" ok "" "" "100")"
  [ "$r" = 0 ] && [ "$(x_open 'CI failure: stale-verdict-watch-pr-100')" = 1 ] && ! grep -q "^PATCH" "$X/log" \
    && ok "(x4) a PR whose mergeability stayed UNKNOWN keeps its issue open — a row the read could not classify did not clear" \
    || bad "(x4) the unknown PR's issue was touched (exit $r): $(cat "$X/log")"

  # (x5) no report → refuse with zero writes.
  : > "$X/log"
  r="$(x_file "$FILE_SH" "" "" "" "")"
  [ "$r" != 0 ] && [ ! -s "$X/log" ] && grep -q "report did not reach" "$X/out" \
    && ok "(x5) a missing report refuses loudly (exit $r) and writes NOTHING — it never reads as 'every PR cleared'" \
    || bad "(x5) a missing report exited $r and wrote: $(cat "$X/log")"

  # (x6) MUTANT: one shared key again. Against the live shape it must go silent.
  sed 's|CI_FAILURE_KEY="\$prefix\$n" CI_FAILURE_DETAIL="\$detail" bash "\$filer";|CI_FAILURE_KEY="stale-verdict-watch-main" CI_FAILURE_DETAIL="$detail" bash "$filer";|' \
    "$FILE_SH" > "$X/file-shared-key.sh"
  if cmp -s "$FILE_SH" "$X/file-shared-key.sh"; then
    bad "(x6) the shared-key mutant was never BUILT"
  else
    x_seed
    r="$(x_file "$X/file-shared-key.sh" ok "200" "" "")"
    # Only the FILING of #200 is on trial: the resolve of pr-100 writes too.
    grep -q "^CREATE\|^COMMENT 37291$" "$X/log" \
      && bad "(x6) MUTANT survived: the shared escalated key still wrote ($(cat "$X/log"))" \
      || ok "(x6) MUTANT: with one shared key the new PR reaches NOBODY (escalated #37291, no write) — the shape (x1) forbids"
  fi

  # (x7) MUTANT: no resolve. #100's old escalated issue stays open, and when
  # #100 goes stale again nothing is written — Fable's exact failure.
  sed 's|bash "\$filer" --resolve; then|true; then|' "$FILE_SH" > "$X/file-no-resolve.sh"
  if cmp -s "$FILE_SH" "$X/file-no-resolve.sh"; then
    bad "(x7) the no-resolve mutant was never BUILT"
  else
    x_seed
    x_file "$X/file-no-resolve.sh" ok "" "" "" >/dev/null
    : > "$X/log"
    x_file "$X/file-no-resolve.sh" ok "100" "" "" >/dev/null
    grep -q "^CREATE\|^COMMENT" "$X/log" \
      && bad "(x7) MUTANT survived: without resolve #100 still got a write ($(cat "$X/log"))" \
      || ok "(x7) MUTANT: without resolve, #100 going stale again hits its old escalated issue and writes NOTHING — the shape (x3) forbids"
  fi
  # (x9) THE ESCALATION ISSUE CLOSES WITH ITS PR. After 3 repeats the filer
  # opens `CI escalation: <key>` (label ci-escalation); it must not outlive the
  # PR's cleared state, and an UNKNOWN row keeps it.
  x_seed
  jq '.issues += [{number: 501, title: "CI escalation: stale-verdict-watch-pr-100", state: "open", comments: 0,
                   created_at: "2026-12-19T09:00:00Z", labels: [{name: "ci-escalation"}]}]' "$X/store.json" > "$X/s2" && mv "$X/s2" "$X/store.json"
  r="$(x_file "$FILE_SH" ok "" "" "100")"
  [ "$r" = 0 ] && ! grep -q "^PATCH 50[01]" "$X/log" \
    && ok "(x9) with #100 UNKNOWN, neither its failure issue nor its escalation issue is closed" \
    || bad "(x9) an UNKNOWN row's issues were touched (exit $r): $(cat "$X/log")"
  : > "$X/log"
  r="$(x_file "$FILE_SH" ok "" "" "")"
  [ "$r" = 0 ] && grep -q "^PATCH 500 closed$" "$X/log" && grep -q "^COMMENT 501$" "$X/log" && grep -q "^PATCH 501 closed$" "$X/log" \
    && ok "(x9) when #100 clears, its failure issue (500) AND its escalation issue (501) are both closed, with a comment" \
    || bad "(x9) expected 500 and 501 closed (exit $r): $(cat "$X/log")"
  kill "$X_PID" 2>/dev/null; wait "$X_PID" 2>/dev/null
fi

# ═══ (y) BASELINE DRIFT reds main even when rc 1 or rc 10 wins the exit code ═══
# Fable's second block on #37321: the watch exits 1 or 10 over a HEALED pin
# (see (u3)), and rc 1/10 no longer red. So the watch writes the healed count
# into its report and the router reds on it whatever the rc.
section "(y) BASELINE DRIFT reds main even when rc 1 or rc 10 wins the exit code"

rep_get() { sed -n "s/^$1=//p" "$2"; }
out="$(SVW_REPORT_FILE="$TMP/y1.txt" SVW_NOW="$T_NOW" run_watch "$TMP/u-mixed.json" --baseline "$NB.t-pin")"; rc=$?
if [ "$rc" = 1 ] && [ "$(rep_get report "$TMP/y1.txt")" = ok ] && [ "$(rep_get healed "$TMP/y1.txt")" = 1 ] \
   && [ "$(rep_get novel "$TMP/y1.txt")" = 9001 ]; then
  ok "(y1) healed + novel: the watch exits 1 and its report says healed=1 novel=9001"
else
  bad "(y1) healed + novel: exit $rc, report: $(tr '\n' ' ' < "$TMP/y1.txt" 2>/dev/null)"
fi
y1v=0; y1o="$(bash "$ROUTE" verdict 1 "$(rep_get healed "$TMP/y1.txt")" 2>&1)" || y1v=$?
[ "$y1v" != 0 ] && grep -q "BASELINE DRIFT under rc=1" <<<"$y1o" && grep -q "title=stale-verdict-watch rc=1 " <<<"$y1o" \
  && ok "(y1) …and the verdict role REDS on it (exit $y1v), still printing the rc=1 warning next to the drift" \
  || bad "(y1) rc 1 with healed 1 did not red the verdict role (exit $y1v): $y1o"

printf '9301 0123456789 2026-09-24 pinned by the harness; #9301 is not in the population, so this line has healed\n' > "$NB.y-heal"
out="$(SVW_REPORT_FILE="$TMP/y2.txt" SVW_NOW="$T_NOW" run_watch "$TMP/t-aged.json" --baseline "$NB.y-heal")"; rc=$?
if [ "$rc" = 10 ] && [ "$(rep_get healed "$TMP/y2.txt")" = 1 ] && [ "$(rep_get aged "$TMP/y2.txt")" = 9201 ]; then
  ok "(y2) healed + aged: the watch exits 10 and its report says healed=1 aged=9201"
else
  bad "(y2) healed + aged: exit $rc, report: $(tr '\n' ' ' < "$TMP/y2.txt" 2>/dev/null)"
fi
y2v=0
bash "$ROUTE" verdict 10 "$(rep_get healed "$TMP/y2.txt")" >/dev/null 2>&1 || y2v=$?
[ "$y2v" != 0 ] && ok "(y2) …and the verdict role REDS on rc 10 with healed 1 (exit $y2v)" \
  || bad "(y2) rc 10 with healed 1 concluded green — BASELINE DRIFT hid behind an aged PR"

out="$(SVW_REPORT_FILE="$TMP/y3.txt" SVW_NOW="$T_NOW" run_watch "$TMP/u-mixed.json" --baseline "$NB.empty")"; rc=$?
y3v=0; bash "$ROUTE" verdict "$rc" "$(rep_get healed "$TMP/y3.txt")" >/dev/null 2>&1 || y3v=$?
[ "$rc" = 1 ] && [ "$(rep_get healed "$TMP/y3.txt")" = 0 ] && [ "$y3v" = 0 ] \
  && ok "(y3) novel with nothing healed stays green on the verdict role (healed=0) — the control for (y1)" \
  || bad "(y3) expected rc 1, healed 0 and a green verdict role, got rc $rc, healed '$(rep_get healed "$TMP/y3.txt")', exit $y3v"

for hv in "" x; do
  y4v=0; bash "$ROUTE" verdict 1 "$hv" >/dev/null 2>&1 || y4v=$?
  [ "$y4v" != 0 ] && ok "(y4) a healed count of '$hv' is CANNOT READ (exit $y4v), never zero" \
    || bad "(y4) a healed count of '$hv' passed the verdict role"
done

printf 'not json' > "$TMP/y5.json"
rm -f "$TMP/y5.txt"
out="$(SVW_REPORT_FILE="$TMP/y5.txt" run_watch "$TMP/y5.json" --baseline "$NB.empty")"; rc=$?
case "$rc" in 0|1|2|8|10) bad "(y5) an unreadable payload exited verdict rc $rc" ;;
  *) [ ! -e "$TMP/y5.txt" ] && ok "(y5) a read fault (rc $rc) writes NO report, so report=ok never rides a run that judged nothing" \
       || bad "(y5) a read fault (rc $rc) still wrote a report: $(cat "$TMP/y5.txt")" ;;
esac

# ═══ (v) a rollup map over Linux's one-argument cap still reaches a verdict ══
section "(v) a rollup map over 131072 bytes is merged, not UNREACHABLE"

# THE DEFECT THIS OWNS (task-d5ebbb1e3cce40ea). enrich_conflicting handed the
# whole rollup map to jq as ONE argv word. Linux caps one argv string at 131072
# bytes (MAX_ARG_STRLEN), so with enough CONFLICTING rows execve failed E2BIG,
# the error went to /dev/null, and every run ended UNREACHABLE naming no pull
# request. macOS has no per-word cap, so this probe fails on the old script on
# LINUX ONLY. Three rows of ~60 KB each: every single rollup is UNDER the cap
# and the map of three is OVER it, so it is the merge that is on trial.
v_pad="$(jq -c -n --arg t "$OLD" '[ range(0; 400) | {__typename:"CheckRun",
  name: ("padding-check-run-with-a-long-name-" + (. | tostring)), status:"COMPLETED",
  conclusion:"SUCCESS", completedAt:$t} ]')"
v_req="$(jq -c --arg t "$OLD" '[ .protection.required_status_checks.checks[].context
  | {__typename:"CheckRun", name: ., status:"COMPLETED", conclusion:"SUCCESS", completedAt:$t} ]' "$SPEC")"
printf '%s' "$v_pad" > "$TMP/v-pad.json"; printf '%s' "$v_req" > "$TMP/v-req.json"
jq -c -n --slurpfile p "$TMP/v-pad.json" --slurpfile r "$TMP/v-req.json" \
  '($r[0] + $p[0]) as $roll | {"9501": $roll, "9502": $roll, "9503": $roll}' > "$TMP/v-rollup.json"
jq -c -n '[ 9501, 9502, 9503 | {number: ., mergeable:"CONFLICTING", mergeStateStatus:"DIRTY",
  headRefOid:"0123456789abcdef0123456789abcdef01234567",
  updatedAt:"2026-08-01T00:00:00Z", statusCheckRollup:[]} ]' > "$TMP/v-light.json"
v_one="$(jq -c '."9501"' "$TMP/v-rollup.json" | wc -c | tr -d ' ')"
v_all="$(wc -c < "$TMP/v-rollup.json" | tr -d ' ')"
[ "$v_one" -lt 131072 ] && [ "$v_all" -gt 131072 ] \
  && ok "(v) the fixture is on target: one rollup is $v_one bytes (under the cap), the map is $v_all (over it)" \
  || bad "(v) the fixture missed: one rollup $v_one bytes, the map $v_all — it must straddle 131072"
out="$(run_watch "$TMP/v-light.json" --rollup-fixture "$TMP/v-rollup.json")"; rc=$?
[ "$rc" = "1" ] && ok "(v) three CONFLICTING rows with a $v_all-byte rollup map reach the verdict (exit 1)" \
  || bad "(v) expected exit 1, got $rc: $(tail -3 <<<"$out")"
grep -qE "NOVEL +3 — #9501, #9502, #9503" <<<"$out" \
  && ok "(v) …and all three are named NOVEL" \
  || bad "(v) the three rows are not named NOVEL: $(grep -E 'NOVEL|could not' <<<"$out" | head -2)"

bash -n "$ROUTE" && ok "stale-verdict-watch-route.sh passes bash -n" || bad "stale-verdict-watch-route.sh has a syntax error"

echo "── stale-verdict-watch: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ] || exit 1
