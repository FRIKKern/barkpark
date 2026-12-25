#!/usr/bin/env bash
# dependabot-task-trailer.test.sh — hermetic harness for the bot path through
# the task gate (task-361f1ad90eb1b46e). No network, no ledger, no gh.
#
# SIX SECTIONS, and §3 is the one the task row calls non-negotiable:
#   §1  the injector's own arms: append / already-stamped / human / bad ref /
#       missing env, plus end-to-end idempotence (run it on its own output).
#   §2  MUTATION PROOF of the author clause: a copy of the script with the
#       actor check gutted hands a HUMAN PR the standing trailer, and §2 reds
#       on that mutant. A guard nobody proved can fail is not a guard.
#   §3  THE POSITIVE CONTROL. The required gate `PR references an active task`
#       STILL REFUSES a human-authored PR body with no `Task:` trailer. This
#       runs the REAL scripts/pr-task-gate.sh, unmodified, through the same two
#       calls the workflow makes (--extract-task-id, then the decision), and
#       asserts a definitive FAIL. A fix that exempts everyone is worse than the
#       cost it removes; without this the change is not acceptable.
#   §4  grammar agreement: what the injector WRITES is what the gate READS.
#   §5  the sweep that finds the PRs and makes the edit, with `gh` stubbed.
#   §6  the workflow: triggers, permissions and token, each with a mutant.
#
# EXIT: 0 all passed · 1 at least one failed (each named) · 2 CANNOT MEASURE.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INJECTOR="$HERE/dependabot-task-trailer.sh"
GATE="$HERE/pr-task-gate.sh"

for f in "$INJECTOR" "$GATE"; do
  if [ ! -f "$f" ]; then
    echo "dependabot-task-trailer.test: CANNOT MEASURE — $f is absent, so nothing was tested (rc 2)" >&2
    exit 2
  fi
done

# The standing id is read from its ONE home (the injector's DEFAULT_TASK_ID),
# never restated here, so repointing the row is a one-line change (§6 holds
# the workflow to the same rule).
STANDING="$(sed -n 's/^DEFAULT_TASK_ID="\(task-[a-z0-9-]*\)"$/\1/p' "$INJECTOR")"
if [ -z "$STANDING" ]; then
  echo "dependabot-task-trailer.test: CANNOT MEASURE — no DEFAULT_TASK_ID=\"task-…\" line in $INJECTOR (rc 2)" >&2
  exit 2
fi

# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir

# run <script> <actor> <head_ref> <body> -> sets RC and OUT
run() {
  local script="$1" actor="$2" ref="$3" body="$4"
  OUT="$(ACTOR="$actor" HEAD_REF="$ref" PR_BODY="$body" bash "$script" 2>"$TMP/err")"
  RC=$?
  ERR="$(cat "$TMP/err")"
}

DEPBODY='Bumps [foo](https://example.invalid) from 1.0.0 to 1.0.1.
<details><summary>Release notes</summary></details>

Dependabot will resolve any conflicts.'

echo "── §1 the injector's arms ──────────────────────────────────────────────"

run "$INJECTOR" "dependabot[bot]" "dependabot/npm_and_yarn/foo-1.0.1" "$DEPBODY"
if [ "$RC" = 0 ] && grep -qxF "Task: ${STANDING}" <<<"$OUT"; then
  ok "dependabot actor + dependabot/ ref -> rc 0 and the standing trailer at column 0"
else
  bad "dependabot PR should be stamped" "rc=$RC out=<<$OUT>>"
fi

# THE PRESERVATION ARM: stamping must not eat the bot's own body. A trailer
# appended by deleting the release notes would pass the arm above.
if [ "$RC" = 0 ] && grep -qF 'Bumps [foo]' <<<"$OUT"; then
  ok "the original body survives the append (nothing is replaced)"
else
  bad "the append destroyed the original body" "out=<<$OUT>>"
fi

# The workflow's step summary reports `tail -n 1 new-body.txt` instead of
# restating the id, so the trailer must be the body's LAST line.
if [ "$(printf '%s\n' "$OUT" | tail -n 1)" = "Task: ${STANDING}" ]; then
  ok "the trailer is the last line of the new body (what the step summary reports)"
else
  bad "the trailer is not the body's last line" "last=<<$(printf '%s\n' "$OUT" | tail -n 1)>>"
fi

# IDEMPOTENCE, end to end: feed the stamped body back in.
STAMPED="$OUT"
run "$INJECTOR" "dependabot[bot]" "dependabot/npm_and_yarn/foo-1.0.1" "$STAMPED"
if [ "$RC" = 4 ] && [ -z "$OUT" ]; then
  ok "a second run on its own output -> rc 4, nothing emitted (idempotent)"
else
  bad "second run was not a no-op" "rc=$RC out=<<$OUT>>"
fi

# A DIFFERENT id already present must also stop the append: the gate REFUSES a
# body carrying two DISTINCT ids (pr-task-gate.sh --extract-task-id exit 4), so
# a second trailer would turn a green PR red.
run "$INJECTOR" "dependabot[bot]" "dependabot/hex/bar-2" "some text
Task: task-someone-elses-row"
if [ "$RC" = 4 ]; then
  ok "a body already naming a DIFFERENT task -> rc 4 (never two distinct ids)"
else
  bad "a foreign trailer did not stop the append" "rc=$RC out=<<$OUT>>"
fi

# A LONG BODY with its line at the top. GitHub allows 65536 characters, and #36975 has 53 KB. A pipe into
# `grep -q` broke here, and the PR got a second id.
LONG="Task: task-someone-elses-row
$(head -c 70000 /dev/zero | tr '\0' x)"
run "$INJECTOR" "dependabot[bot]" "dependabot/hex/bar-2" "$LONG"
if [ "$RC" = 4 ] && [ -z "$OUT" ]; then
  ok "a 70 KB body with its line at the top -> rc 4, no second id"
else
  bad "a long body lost its own line and got a second one" "rc=$RC, ${#OUT} characters out"
fi

# THE HUMAN ARM — the subject of §2's mutation and of §3's control.
run "$INJECTOR" "some-human" "feature/whatever" "a human PR with no trailer"
if [ "$RC" = 3 ] && [ -z "$OUT" ]; then
  ok "human actor -> rc 3, body untouched"
else
  bad "a human PR was touched" "rc=$RC out=<<$OUT>>"
fi

# BOTH halves of the author clause are load-bearing, so each is tested alone.
run "$INJECTOR" "some-human" "dependabot/npm_and_yarn/foo-1.0.1" "x"
if [ "$RC" = 3 ]; then
  ok "human actor on a dependabot/-NAMED branch -> rc 3 (branch name is not authority)"
else
  bad "a human could self-serve the trailer by naming their branch dependabot/" "rc=$RC"
fi

run "$INJECTOR" "dependabot[bot]" "feature/not-a-bump" "x"
if [ "$RC" = 3 ]; then
  ok "dependabot actor on a non-dependabot/ ref -> rc 3"
else
  bad "the head-ref half of the author clause did not hold" "rc=$RC"
fi

# CANNOT MEASURE beats a quiet no-op: an empty ACTOR must not read as "a human".
OUT="$(ACTOR="" HEAD_REF="dependabot/x" PR_BODY="x" bash "$INJECTOR" 2>"$TMP/err")"; RC=$?
if [ "$RC" = 2 ] && grep -qF 'CANNOT MEASURE' "$TMP/err"; then
  ok "empty ACTOR -> rc 2 CANNOT MEASURE (never a silent no-op)"
else
  bad "an unreadable actor did not fail loudly" "rc=$RC err=$(cat "$TMP/err")"
fi

OUT="$(ACTOR="dependabot[bot]" HEAD_REF="" PR_BODY="x" bash "$INJECTOR" 2>"$TMP/err")"; RC=$?
if [ "$RC" = 2 ] && grep -qF 'CANNOT MEASURE' "$TMP/err"; then
  ok "empty HEAD_REF -> rc 2 CANNOT MEASURE"
else
  bad "an unreadable head ref did not fail loudly" "rc=$RC err=$(cat "$TMP/err")"
fi

echo "── §2 MUTATION: gut the author clause, the human arm must red ──────────"

MUT="$TMP/mutant.sh"
# shellcheck disable=SC2016  # \$ACTOR is a literal in the sed PATTERN, not an expansion
sed 's/^if \[ "\$ACTOR" != "dependabot\[bot\]" \]; then$/if false; then/' "$INJECTOR" > "$MUT"
if ! grep -qF 'if false; then' "$MUT"; then
  bad "MUTATION DID NOT APPLY" "the actor clause was not found in $INJECTOR — this section measured NOTHING"
else
  # ASSERT THE MUTANT REACHED THE STATE THE MUTATION IS SUPPOSED TO BREAK: it
  # must still stamp a genuine dependabot PR. A mutant that is broken outright
  # would "pass" the detector below for the wrong reason (a vacuous green).
  run "$MUT" "dependabot[bot]" "dependabot/hex/x-1" "$DEPBODY"
  if [ "$RC" = 0 ]; then
    ok "the mutant is alive (it still stamps a real dependabot PR)"
  else
    bad "the mutant is broken, so §2 measured nothing" "rc=$RC err=$ERR"
  fi
  # THE DETECTOR. Same human fixture as §1: on the mutant it MUST be stamped.
  run "$MUT" "some-human" "dependabot/hex/x-1" "a human PR with no trailer"
  if [ "$RC" = 0 ] && grep -qxF "Task: ${STANDING}" <<<"$OUT"; then
    ok "DETECTOR FIRES: without the actor clause a human PR is handed the trailer"
  else
    bad "the actor clause is UNPROVEN — removing it changed nothing" "rc=$RC out=<<$OUT>>"
  fi
  # And the restore: the real script leaves that same fixture alone.
  run "$INJECTOR" "some-human" "dependabot/hex/x-1" "a human PR with no trailer"
  if [ "$RC" = 3 ]; then
    ok "RESTORE: the shipped script refuses the same fixture (rc 3)"
  else
    bad "restore arm did not hold" "rc=$RC"
  fi
fi

echo "── §3 POSITIVE CONTROL: the gate still REFUSES a human PR with no trailer ──"

# Call 1, exactly as .github/workflows/pr-task-gate.yml does it: extract the id.
HUMAN_BODY='Refactors the widget cache. See the discussion for context.
Nothing here is a Task: trailer because it is not at column 0 — see Task: nope.'
ID="$(PR_BODY="$HUMAN_BODY" bash "$GATE" --extract-task-id 2>"$TMP/err")"; RC=$?
if [ "$RC" = 0 ] && [ -z "$ID" ]; then
  ok "control step 1: a human body with no column-0 trailer yields NO task id"
else
  bad "control step 1: the extractor found an id where there is none" "rc=$RC id='$ID'"
fi

# Call 2: the decision the workflow then makes with that empty id. A DEFINITIVE
# FAIL (exit 1) is required — not exit 2 (ledger unreachable), which would mean
# the refusal came from an outage rather than from the rule.
OUT="$(TASK_ID="$ID" PR_OPENED_AT="2026-09-09T00:00:00Z" LEDGER_BASE="http://127.0.0.1:9" bash "$GATE" 2>&1)"; RC=$?
if [ "$RC" = 1 ] && grep -qF 'no task reference found on the PR' <<<"$OUT"; then
  ok "control step 2: the gate REFUSES it, definitively (exit 1, 'no task reference found')"
else
  bad "THE GATE NO LONGER REFUSES A HUMAN PR WITH NO TRAILER" "rc=$RC out=<<$OUT>>"
fi

# THE OTHER HALF OF THE CONTROL, so the arm above cannot pass vacuously: the
# same gate, same offline ledger, WITH a trailer must NOT return that verdict.
# It cannot reach the ledger here, so it exits 2 (UNCHECKED) — which is still
# not a pass, and is a DIFFERENT refusal from the one above. If both arms
# produced the same verdict, neither would be discriminating.
OUT="$(TASK_ID="$STANDING" PR_OPENED_AT="2026-09-09T00:00:00Z" PR_TASK_GATE_RETRIES=1 PR_TASK_GATE_RETRY_DELAY=0 LEDGER_BASE="http://127.0.0.1:9" bash "$GATE" 2>&1)"; RC=$?
if [ "$RC" != 1 ] && ! grep -qF 'no task reference found on the PR' <<<"$OUT"; then
  ok "control is discriminating: a body WITH a trailer does not produce the no-reference refusal (rc $RC)"
else
  bad "the no-reference refusal fires regardless of the body — it discriminates nothing" "rc=$RC out=<<$OUT>>"
fi

echo "── §4 the injector writes what the gate reads ──────────────────────────"

ID="$(PR_BODY="$STAMPED" bash "$GATE" --extract-task-id 2>"$TMP/err")"; RC=$?
if [ "$RC" = 0 ] && [ "$ID" = "$STANDING" ]; then
  ok "the gate's own extractor reads the injected trailer as '$STANDING'"
else
  bad "GRAMMAR DISAGREEMENT: the gate cannot read what the injector writes" "rc=$RC id='$ID'"
fi

echo "── §5 the sweep: which PRs, which token, and what it says ─────────────"
# Drives the real scripts/dependabot-task-trailer-sweep.sh. `gh` is an exported function:
# reads come from files, and each edit is recorded with the token that made it.
SWEEP="$HERE/dependabot-task-trailer-sweep.sh"
[ -f "$SWEEP" ] || { echo "dependabot-task-trailer.test: CANNOT MEASURE — $SWEEP is absent (rc 2)" >&2; exit 2; }
S="$TMP/sweep"; mkdir "$S"; export S

# shellcheck disable=SC2317,SC2329  # called by the sweep
gh() {
  case "$*" in
    "api --paginate repos/o/r/pulls?state=open&per_page=100") [ ! -e "$S/list-fails" ] && jq -s '.' "$S"/pr-*.json ;;
    "api repos/o/r/pulls/"*) cat "$S/live-${2##*/}.json" 2>/dev/null || cat "$S/pr-${2##*/}.json" ;;
    "api -X PATCH repos/o/r/pulls/"*" --input -")
      [ ! -e "$S/edit-fails" ] || return 1
      printf '%s %s\n' "${4##*/}" "$GH_TOKEN" >> "$S/edits"; jq -j '.body' > "$S/body-${4##*/}" ;;
    *) echo "unexpected gh $*" >&2; return 1 ;;
  esac
}
export -f gh
pr() { # FILE NUMBER LOGIN TYPE REPO REF BODY
  jq -n --argjson n "$2" --arg l "$3" --arg t "$4" --arg r "$5" --arg ref "$6" --arg b "$7" \
    '{number: $n, state: "open", user: {login: $l, type: $t}, head: {ref: $ref, repo: {full_name: $r}}, body: $b}' > "$S/$1-$2.json"
}
bot() { pr pr "$1" 'dependabot[bot]' Bot o/r "${3:-dependabot/hex/x-1}" "$2"; }
sweep() { # TOKEN [SCRIPT] -> RC, OUT, and $S/edits, $S/summary
  rm -f "$S/edits" "$S"/body-* "$S/summary"; touch "$S/edits"; RC=0
  OUT="$(REPO=o/r GH_TOKEN=read-token TRAILER_TOKEN="$1" GITHUB_STEP_SUMMARY="$S/summary" bash "${2:-$SWEEP}" 2>&1)" || RC=$?
}
fresh() { rm -f "$S"/pr-* "$S"/live-* "$S"/*-fails; }

fresh; bot 11 "$DEPBODY"; bot 12 "$STAMPED"
pr pr 13 some-human User o/r dependabot/hex/x-1 "human, on a branch named like the bot's"
pr pr 14 'dependabot[bot]' Bot fork/r dependabot/hex/x-1 "from a fork"
pr pr 15 'dependabot[bot]' Bot o/r feature/x "another branch"
pr pr 16 'dependabot[bot]' User o/r dependabot/hex/x-1 "a person's account with the bot's name"
sweep write-token
if [ "$RC" = 0 ] && [ "$(cat "$S/edits")" = "11 write-token" ]; then
  ok "only Dependabot's own PR without a line is edited, with the trailer token"
else
  bad "the wrong PRs or the wrong token" "rc=$RC edits=<<$(cat "$S/edits")>> $OUT"
fi
if [ "$(tail -n 1 "$S/body-11")" = "Task: $STANDING" ] && grep -qF 'Bumps [foo]' "$S/body-11"; then
  ok "the edited body keeps its text and ends with the standing line"
else
  bad "the edited body is wrong" "$(cat "$S/body-11")"
fi

# The list can be older than the PR. The live PR decides.
fresh; bot 11 "$DEPBODY"; pr live 11 'dependabot[bot]' Bot o/r dependabot/hex/x-1 "$STAMPED"
sweep write-token
if [ "$RC" = 0 ] && [ ! -s "$S/edits" ]; then ok "the live body decides, not the list's copy"; else bad "a stale body was used" "$OUT"; fi

# PR TEXT IS DATA. A body and a branch name that are shell code, and a fake workflow command.
fresh
# shellcheck disable=SC2016
bot 11 'x $(touch "$S/pwned") `touch "$S/pwned"` "; touch "$S/pwned"
::error title=fake::from the body' 'dependabot/x;$(touch${IFS}$S/pwned)'
sweep write-token
# shellcheck disable=SC2016
if [ "$RC" = 0 ] && [ ! -e "$S/pwned" ] && ! grep -qF 'fake' <<<"$OUT" && grep -qF 'touch "$S/pwned"' "$S/body-11"; then
  ok "code in the body and the branch name is neither run nor printed, and is kept as text"
else
  bad "PR text was run, printed or changed" "rc=$RC $OUT"
fi

# WITHOUT THE TOKEN it must not look green while a PR waits.
fresh; bot 11 "$DEPBODY"; sweep ""
if [ "$RC" = 1 ] && [ ! -s "$S/edits" ] && grep -qE '^::error .*#11.*DEPENDABOT_TRAILER_TOKEN is not set' <<<"$OUT" \
   && grep -qF 'DEPENDABOT_TRAILER_TOKEN is not set' "$S/summary"; then
  ok "no token and a PR that needs a line: red, names the PR and the secret, edits nothing"
else
  bad "a missing token is not said, or an edit was made without it" "rc=$RC $OUT"
fi
fresh; bot 12 "$STAMPED"; sweep ""
if [ "$RC" = 0 ] && grep -qE '^::notice .*DEPENDABOT_TRAILER_TOKEN is not set' <<<"$OUT"; then
  ok "no token and nothing to do: green, and still says the token is missing"
else
  bad "the missing token is not mentioned" "rc=$RC $OUT"
fi
fresh; bot 11 "$DEPBODY"; touch "$S/edit-fails"; sweep write-token
if [ "$RC" = 1 ] && grep -qE '^::error .*#11.*refused' <<<"$OUT"; then ok "a refused edit is red and names the PR"; else bad "a refused edit is not red" "rc=$RC $OUT"; fi
fresh; bot 11 "$DEPBODY"; touch "$S/list-fails"; sweep write-token
if [ "$RC" = 2 ] && [ ! -s "$S/edits" ]; then ok "an unreadable list is red (rc 2), never 'nothing to do'"; else bad "an unreadable list passed" "rc=$RC $OUT"; fi
if ! grep -qF -e write-token -e read-token <<<"$OUT"; then ok "no token is printed"; else bad "a token was printed" "$OUT"; fi

# MUTANTS. Each drops one condition; the sweep must then edit a PR it must not touch.
mkdir "$TMP/mut"; cp "$INJECTOR" "$TMP/mut/"
mutant() { # LABEL SED-EXPRESSION FORBIDDEN-PR
  sed "$2" "$SWEEP" > "$TMP/mut/sweep.sh"
  if cmp -s "$SWEEP" "$TMP/mut/sweep.sh"; then bad "MUTATION DID NOT APPLY: $1" "nothing was measured"; return; fi
  sweep write-token "$TMP/mut/sweep.sh"
  if grep -q "^$3 " "$S/edits"; then ok "DETECTOR FIRES: without the $1, PR #$3 is edited"; else bad "the $1 is UNPROVEN" "rc=$RC $OUT"; fi
}
fresh; bot 11 "$DEPBODY"
pr pr 14 'dependabot[bot]' Bot fork/r dependabot/hex/x-1 "from a fork"
pr pr 16 'dependabot[bot]' User o/r dependabot/hex/x-1 "a person's account"
# shellcheck disable=SC2016
mutant "same-repository condition" 's/ and \.head\.repo\.full_name == \$repo//; s/^  and \.head\.repo\.full_name == \$repo and/  and/' 14
mutant "bot-account condition" 's/ and \.user\.type == "Bot"//' 16
unset -f gh

echo "── §6 the workflow: triggers, permissions, token ───────────────────────"
WF="$HERE/../.github/workflows/dependabot-task-trailer.yml"
# Each property is a function over the file without its comments, so it can be seen to red on a mutant.
# shellcheck disable=SC2317,SC2329
{
wf_no_target() { ! grep -qF 'pull_request_target' "$1"; }
wf_main_only() { grep -qF "if: github.event_name != 'pull_request' && github.ref == 'refs/heads/main'" "$1"; }
wf_no_pr_code() { ! grep -qE '^[[:space:]]*ref:|github\.event\.pull_request' "$1"; }
wf_least_rights() { grep -qxF 'permissions: {}' "$1" && ! grep -qE '(contents|pull-requests|actions|checks): write' "$1"; }
# shellcheck disable=SC2016
wf_own_token() { grep -qF 'TRAILER_TOKEN: ${{ secrets.DEPENDABOT_TRAILER_TOKEN }}' "$1" && [ "$(grep -cF 'secrets.DEPENDABOT_TRAILER_TOKEN' "$1")" = 1 ]; }
wf_no_restated_id() { ! grep -qE 'task-[0-9a-f]{16}' "$1"; }
}
if [ -f "$WF" ]; then
  C="$TMP/wf-code.yml"; M="$TMP/wf-mutant.yml"
  grep -vE '^[[:space:]]*#' "$WF" > "$C"
  while IFS='|' read -r check edit; do
    if "$check" "$C"; then ok "$check holds on the shipped workflow"; else bad "$check does NOT hold on the shipped workflow" "$WF"; fi
    sed "$edit" "$C" > "$M"
    if cmp -s "$C" "$M"; then bad "MUTATION DID NOT APPLY for $check" "nothing was measured"
    elif "$check" "$M"; then bad "$check is UNPROVEN: it still holds on its mutant" "$edit"
    else ok "DETECTOR FIRES: $check reds on its mutant"; fi
  done <<'EDITS'
wf_no_target|s/^  schedule:$/  pull_request_target:/
wf_main_only|s/ && github.ref == 'refs\/heads\/main'$//
wf_no_pr_code|s/^          persist-credentials: false$/          ref: main/
wf_least_rights|s/pull-requests: read/pull-requests: write/
wf_own_token|s/secrets.DEPENDABOT_TRAILER_TOKEN }}/secrets.DEPENDABOT_TRAILER_TOKEN || github.token }}/
wf_no_restated_id|s/^          CI_FAILURE_KEY: .*$/          CI_FAILURE_KEY: task-0123456789abcdef/
EDITS
else
  bad "the workflow is absent" "$WF"
fi

# The injector itself names the id exactly once outside comments.
n="$(grep -vE '^[[:space:]]*#' "$INJECTOR" | grep -cE 'task-[0-9a-f]{16}')"
if [ "$n" = 1 ]; then
  ok "the injector names the standing id once (DEFAULT_TASK_ID)"
else
  bad "the injector names a task id $n times outside comments, expected 1" "$INJECTOR"
fi

echo
harness_finish "dependabot-task-trailer.test"
[ "$PASS" -gt 0 ] || { echo "CANNOT MEASURE: zero assertions ran (rc 2)" >&2; exit 2; }
exit 0
