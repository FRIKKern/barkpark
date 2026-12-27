#!/usr/bin/env bash
# Run the sweep's workflow step against a stub GitHub API. No network or token is needed.
# Fail-fast: the first failed check stops the run. fail prints the last sweep
# run's stderr and the FAIL line on stderr, then exits 1 with the summary.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
cd "$(dirname "$0")/.."

fail() {
  if [ -n "${TMP:-}" ] && [ -s "$TMP/sweep.err" ]; then cat "$TMP/sweep.err" >&2; fi
  bad "$*"
  harness_finish "supersede-sweep.test.sh"
}
group="\${{ github.ref == 'refs/heads/main' && github.sha || github.event_name == 'pull_request' && github.run_attempt == '1' && github.ref || format('{0}-{1}-{2}', github.ref, github.event.pull_request.head.sha, github.run_attempt) }}"
cancel="\${{ github.ref != 'refs/heads/main' }}"
for workflow in elixir cloud console-harness; do
  full=$(bash scripts/draft-round-check.sh --without ".github/workflows/$workflow.yml")
  concurrency=$(awk '/^concurrency:/{in_group=1; next} /^[^ ]/{in_group=0} in_group' <<< "$full")
  grep -Fxq "  group: $workflow-$group" <<< "$concurrency" || fail "$workflow concurrency group"
  grep -Fxq "  cancel-in-progress: $cancel" <<< "$concurrency" || fail "$workflow cancel-in-progress"
  ok "$workflow supersedes first-attempt PR runs by ref, isolates reruns and preserves main concurrency"
done

wf=.github/workflows/supersede-sweep.yml
# The sweep may run on a self-hosted label, so it must never check out or run PR code.
! grep -Eq '^[[:space:]]*(-[[:space:]]+)?uses:' "$wf" || fail "the sweep must not use any action (no checkout)"
grep -Fxq "    runs-on: \${{ fromJSON(vars.SWEEP_RUNNER || '\"ubuntu-latest\"') }}" "$wf" \
  || fail "runs-on must read vars.SWEEP_RUNNER and fall back to hosted"
grep -Fxq '    if: github.event.pull_request.head.repo.full_name == github.repository' "$wf" || fail "fork guard"
perms=$(awk '/^permissions:/{p=1; next} /^[^ ]/{p=0} p' "$wf")
[[ "$perms" == $'  actions: write\n  contents: read' ]] || fail "permissions must be exactly actions: write, contents: read"
! grep -E 'secrets\.' "$wf" || fail "only GITHUB_TOKEN"
ok 'sweep job: no checkout, runner from vars.SWEEP_RUNNER with a hosted default, fork guard, minimal permissions'

sweep=$(awk '/^        run: \|$/{in_run=1; next} in_run && /^          /{print substr($0,11); next} in_run && NF{exit}' "$wf")
[[ -n "$sweep" ]] || fail "could not extract the sweep step"

export REPO=owner/repo PR_NUMBER=42 HEAD_BRANCH=feature/pr GITHUB_RUN_ID=26
export OLD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export LIVE_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
harness_tmpdir supersede-sweep || exit 1
CANCEL_LOG="$TMP/cancel.log"
: > "$CANCEL_LOG" || exit 1
export CANCEL_LOG

# Each status listing N returns runs N1..N7 (any workflow):
#   N1 old head, this repo, pull_request, this branch  -> cancel
#   N2 live head                                       -> keep
#   N3 old head from a fork                            -> keep
#   N4 old head, push event                            -> keep
#   N5 old head, another branch                        -> keep
#   N6 the sweep's own run (only 26 is)                -> keep; 16, 36, 46, 56 are cancelled
#   N7 merge-queue run                                 -> keep
gh() {
  [[ "$1" == api ]] || return 2
  shift
  case "$1" in
    --paginate)
      local status_id
      [[ "$4" == "repos/$REPO/actions/runs" ]] || return 2
      case "${10}" in
        status=queued) status_id=1 ;;
        status=in_progress) status_id=2 ;;
        status=waiting) status_id=3 ;;
        status=requested) status_id=4 ;;
        status=pending) status_id=5 ;;
        *) return 2 ;;
      esac
      [[ "$2 $3 $5 $6 $7 $8 $9 ${11} ${12} ${13}" == \
        "--method GET -f branch=$HEAD_BRANCH -f event=pull_request -f -F per_page=100 --jq" ]] || return 2
      printf 'list %s\n' "$status_id" >> "$CANCEL_LOG"
      jq -nr --arg old "$OLD_SHA" --arg live "$LIVE_SHA" --arg repo "$REPO" --arg b "$HEAD_BRANCH" \
        --argjson s "$status_id" \
        'def run($n; $sha; $r; $e; $br): {id: ($s * 10 + $n), head_sha: $sha,
           head_repository: {full_name: $r}, event: $e, head_branch: $br};
         {workflow_runs: [
           run(1; $old; $repo; "pull_request"; $b),
           run(2; $live; $repo; "pull_request"; $b),
           run(3; $old; "fork/repo"; "pull_request"; $b),
           run(4; $old; $repo; "push"; $b),
           run(5; $old; $repo; "pull_request"; "other/branch"),
           run(6; $old; $repo; "pull_request"; $b),
           run(7; $old; $repo; "merge_group"; "gh-readonly-queue/main/pr-42-" + $old)
         ]} | '"${14}"
      ;;
    "repos/$REPO/git/ref/heads/$HEAD_BRANCH")
      [[ "$2 $3" == '--jq .object.sha' ]] || return 2
      [[ "${LIVE_HEAD_BAD:-0}" == 1 ]] && { echo "null"; return 0; }
      # The push is visible by the time the Actions API lists its new run.
      if [[ -s "$CANCEL_LOG" ]]; then echo "$LIVE_SHA"; else echo "$OLD_SHA"; fi
      ;;
    --method)
      [[ "$2" == POST && "$3" == "repos/$REPO/actions/runs/"*/cancel ]] || return 2
      local run_id=${3%/cancel}
      run_id=${run_id##*/}
      local attempts
      attempts=$(grep -Fxc "cancel $run_id" "$CANCEL_LOG" || true)
      printf 'cancel %s\n' "$run_id" >> "$CANCEL_LOG"
      if [[ "$run_id" == 11 && "${FAIL_FIRST_CANCEL:-0}" == 1 ]]; then
        return 1
      fi
      # Simulate a transient failure and a separate run that already finished.
      [[ "$run_id $attempts" != '11 0' && "$run_id" != 21 ]]
      ;;
    "repos/$REPO/actions/runs/11")
      [[ "$2 $3" == '--jq .status' ]] || return 2
      echo in_progress
      ;;
    "repos/$REPO/actions/runs/21")
      [[ "$2 $3" == '--jq .status' ]] || return 2
      echo completed
      ;;
    *) return 2 ;;
  esac
}
sleep() { :; }
export -f gh sleep
# run_sweep [VAR=value ...]: run the sweep step. Its stderr (one note per cancel
# request) goes to $TMP/sweep.err: a pass prints it on stdout, fail on stderr.
run_sweep() { env "$@" bash -c "$sweep" 2>"$TMP/sweep.err"; }
# The sweep must see the stub gh, never the real one on PATH.
[ "$(env bash -c 'type -t gh')" = function ] || { echo "supersede-sweep.test.sh: the gh stub is not visible to the sweep" >&2; exit 1; }

rc=0
run_sweep || rc=$?
[[ "$rc" -eq 0 ]] || fail "expected the sweep to exit 0, got $rc"
cat "$TMP/sweep.err"

[[ "$(sed -n 's/^list //p' "$CANCEL_LOG")" == $'1\n2\n3\n4\n5' ]] || fail "expected queued, in_progress, waiting, requested and pending"
ok 'lists queued, in-progress, waiting, requested and pending PR runs of every workflow'
stale_runs=$'11\n16\n21\n31\n36\n41\n46\n51\n56'
[[ "$(sed -n 's/^cancel //p' "$CANCEL_LOG" | sort -u)" == "$stale_runs" ]] \
  || fail "expected only old-head pull_request runs of this branch and repository, never the sweep's own run"
ok 'spares the live head, forks, push and merge-queue runs, other branches and its own run'
[[ "$(grep -Fxc 'cancel 11' "$CANCEL_LOG")" == 2 ]] || fail "expected a retry after a transient cancellation failure"
[[ "$(grep -Fxc 'cancel 21' "$CANCEL_LOG")" == 1 ]] || fail "expected an already completed run to settle without a retry"
ok 'retries transient failures and accepts a run that already completed'

: > "$CANCEL_LOG"
rc=0
run_sweep FAIL_FIRST_CANCEL=1 || rc=$?
cat "$TMP/sweep.err"
[[ "$rc" -ne 0 ]] || fail "expected a permanent cancellation failure to make the sweep fail"
[[ "$(grep -Fxc 'cancel 11' "$CANCEL_LOG")" == 4 ]] || fail "expected all retries on the first run"
[[ "$(sed -n 's/^cancel //p' "$CANCEL_LOG" | sort -u)" == "$stale_runs" ]] || fail "expected later stale runs to be cancelled despite the first failure"
ok 'sweeps later runs and exits non-zero when the first cancellation keeps failing'

: > "$CANCEL_LOG"
rc=0
run_sweep LIVE_HEAD_BAD=1 || rc=$?
[[ "$rc" -ne 0 ]] || fail "expected an unreadable live head to fail the sweep"
! grep -q '^cancel ' "$CANCEL_LOG" || fail "nothing may be cancelled without a live head"
ok 'cancels nothing and fails when the live head cannot be read'
harness_finish "supersede-sweep.test.sh"
