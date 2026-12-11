#!/usr/bin/env bash
# Run the sweep's workflow step against a stub GitHub API. No network or token is needed.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $*" >&2; exit 1; }
group="\${{ github.ref == 'refs/heads/main' && github.sha || format('{0}-{1}', github.ref, github.event.pull_request.head.sha) }}"
cancel="\${{ github.ref != 'refs/heads/main' }}"
for workflow in elixir cloud console-harness go-tests ci compose-smoke; do
  concurrency=$(awk '/^concurrency:/{in_group=1; next} /^[^ ]/{in_group=0} in_group' ".github/workflows/$workflow.yml")
  grep -Fxq "  group: $workflow-$group" <<< "$concurrency" || fail "$workflow concurrency group"
  grep -Fxq "  cancel-in-progress: $cancel" <<< "$concurrency" || fail "$workflow cancel-in-progress"
  echo "ok - $workflow groups PRs by head SHA and preserves main concurrency"
done

sweep=$(awk '/^        run: \|$/{in_run=1; next} in_run && /^          /{print substr($0,11); next} in_run && NF{exit}' \
  .github/workflows/supersede-sweep.yml)
[[ -n "$sweep" ]] || fail "could not extract the sweep step"

export REPO=owner/repo PR_NUMBER=42 HEAD_BRANCH=feature/pr
export OLD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export LIVE_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export GITHUB_SHA="$OLD_SHA"
CANCEL_LOG=$(mktemp)
export CANCEL_LOG
trap 'rm -f "$CANCEL_LOG"' EXIT

gh() {
  [[ "$1" == api ]] || return 2
  shift
  case "$1" in
    --paginate)
      local workflow_id status_id
      case "$4" in
        "repos/$REPO/actions/workflows/elixir.yml/runs") workflow_id=1 ;;
        "repos/$REPO/actions/workflows/cloud.yml/runs") workflow_id=2 ;;
        "repos/$REPO/actions/workflows/console-harness.yml/runs") workflow_id=3 ;;
        "repos/$REPO/actions/workflows/go-tests.yml/runs") workflow_id=4 ;;
        "repos/$REPO/actions/workflows/ci.yml/runs") workflow_id=5 ;;
        "repos/$REPO/actions/workflows/compose-smoke.yml/runs") workflow_id=6 ;;
        *) return 2 ;;
      esac
      case "${10}" in
        status=queued) status_id=1 ;;
        status=in_progress) status_id=2 ;;
        status=pending) status_id=3 ;;
        *) return 2 ;;
      esac
      [[ "$2 $3 $5 $6 $7 $8 $9 ${11} ${12} ${13}" == \
        "--method GET -f branch=$HEAD_BRANCH -f event=pull_request -f -F per_page=100 --jq" ]] || return 2
      printf 'list %s%s\n' "$workflow_id" "$status_id" >> "$CANCEL_LOG"
      local prefix="$workflow_id$status_id"
      jq -nr --arg old "$OLD_SHA" --arg live "$LIVE_SHA" --arg repo "$REPO" --arg prefix "$prefix" \
        '{workflow_runs: [
          {id: ($prefix + "1" | tonumber), head_sha: $old, head_repository: {full_name: $repo}},
          {id: ($prefix + "2" | tonumber), head_sha: $live, head_repository: {full_name: $repo}},
          {id: ($prefix + "3" | tonumber), head_sha: $old, head_repository: {full_name: "fork/repo"}}
        ]} | '"${14}"
      ;;
    "repos/$REPO/pulls/$PR_NUMBER")
      [[ "$2 $3" == '--jq .head.sha' ]] || return 2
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
      if [[ "$run_id" == 111 && "${FAIL_FIRST_CANCEL:-0}" == 1 ]]; then
        return 1
      fi
      # Simulate a transient failure and a separate run that already finished.
      [[ "$run_id $attempts" != '111 0' && "$run_id" != 121 ]]
      ;;
    "repos/$REPO/actions/runs/111")
      [[ "$2 $3" == '--jq .status' ]] || return 2
      echo in_progress
      ;;
    "repos/$REPO/actions/runs/121")
      [[ "$2 $3" == '--jq .status' ]] || return 2
      echo completed
      ;;
    *) return 2 ;;
  esac
}
sleep() { :; }
export -f gh sleep
bash -c "$sweep"

want_lists=""; want_stale=""
for w in 1 2 3 4 5 6; do
  for st in 1 2 3; do
    want_lists+="$w$st"$'\n'
    want_stale+="$w${st}1"$'\n'
  done
done
[[ "$(sed -n 's/^list //p' "$CANCEL_LOG")" == "${want_lists%$'\n'}" ]] || fail "expected all three statuses for each workflow"
echo 'ok - lists queued, in-progress, and pending PR runs in all six workflows'
stale_runs=$(printf '%s' "$want_stale" | sort)
[[ "$(sed -n 's/^cancel //p' "$CANCEL_LOG" | sort -u)" == "$stale_runs" ]] || fail "expected only stale runs from the PR head repository to be cancelled"
echo 'ok - cancels only superseded runs using the live PR head and head repository'
[[ "$(grep -Fxc 'cancel 111' "$CANCEL_LOG")" == 2 ]] || fail "expected a retry after a transient cancellation failure"
[[ "$(grep -Fxc 'cancel 121' "$CANCEL_LOG")" == 1 ]] || fail "expected an already completed run to settle without a retry"
echo 'ok - retries transient failures and accepts a run that already completed'

: > "$CANCEL_LOG"
rc=0
FAIL_FIRST_CANCEL=1 bash -c "$sweep" || rc=$?
[[ "$rc" -ne 0 ]] || fail "expected a permanent cancellation failure to make the sweep fail"
[[ "$(grep -Fxc 'cancel 111' "$CANCEL_LOG")" == 4 ]] || fail "expected all retries on the first run"
[[ "$(sed -n 's/^cancel //p' "$CANCEL_LOG" | sort -u)" == "$stale_runs" ]] || fail "expected later stale runs to be cancelled despite the first failure"
echo 'ok - sweeps later workflows and exits non-zero when the first cancellation keeps failing'
echo '7 scenarios passed'
