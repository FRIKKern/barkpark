#!/usr/bin/env bash
# elixir-nightly-watch.sh — did last night's full Elixir suite run, and was it green?
#
# elixir-nightly.yml reports its own red. It cannot report a night that never
# ran, and it cannot report a run that died before its report job. This script
# asks from outside, and files one issue per bad night for the owner of the api
# tests (lane `api` in .github/workflow-owners.json).
#
# WHERE IT RUNS. cron-overdue-probe.yml calls it every hour and on every push
# to main. Two triggers, because a watch for a missing cron run must not depend
# on cron alone.
#
# WHEN. The suite is due at 03:17 UTC. GitHub delivers cron late, so a night is
# judged from 06:17 UTC. A run that is still going then is waited for until
# 08:17 UTC. Both are the same morning in Europe.
#
# WHAT COUNTS AS A NIGHT. A `schedule` run on main created in the 24 hours from
# 03:17, with every full-suite cell green. A manual run does not count: it can
# leave the suite out. The other jobs in that workflow file their own issues.
#
# ONE ISSUE PER NIGHT. The title carries the date ("CI failure: elixir-nightly
# 2026-12-31"), and elixir-nightly.yml uses the same title for a scheduled red.
# If an issue with that title exists, open or closed, nothing is filed. A date
# in the title also means a second bad night is never hidden behind an old
# issue that has stopped taking comments.
#
# usage: elixir-nightly-watch.sh            read GitHub, file an issue if needed
#        elixir-nightly-watch.sh --judge <now> <runs.json> <jobs.json> <issues.json>
#                                           print the verdict only; no network
#        elixir-nightly-watch.sh --selftest
#
# exit:  0 the night was green, is not due yet, or its issue exists
#        2 usage
#        3 GitHub could not be read, or the issue could not be filed. Never a pass.
#
# env:   GITHUB_REPOSITORY, GH_TOKEN (reads), GITHUB_TOKEN (files the issue)
#        NIGHTLY_WATCH_GH, NIGHTLY_WATCH_NOTIFY, NIGHTLY_WATCH_NOW: test stubs

if [ -z "${BASH_VERSION:-}" ]; then echo "elixir-nightly-watch.sh: needs bash" >&2; exit 2; fi
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKFLOW="elixir-nightly.yml"
KEY="elixir-nightly"
CELL_PREFIX="Full suite ("

# Prints one line: <verdict> TAB <night date> TAB <run id or -> TAB <reason>.
# Verdicts: GREEN, WAIT, REPORTED (nothing to do) and MISSING, UNFINISHED, RED.
judge() { # judge <now ISO-Z> <runs.json> <jobs.json> <issues.json>
  jq -rn --arg now "$1" --arg cell "$CELL_PREFIX" --arg key "$KEY" \
    --slurpfile runs "$2" --slurpfile jobs "$3" --slurpfile issues "$4" '
    def day: 86400;
    ($now | fromdateiso8601) as $t
    # The newest 03:17 UTC that is at least three hours old.
    | ((($t - 10800 - 11820) / day | floor) * day + 11820) as $night
    | ($night | todateiso8601 | .[0:10]) as $date
    | ("CI failure: " + $key + " " + $date) as $title
    | [ $runs[] | .workflow_runs[]
        | select(.event == "schedule" and .head_branch == "main")
        | (.created_at | fromdateiso8601) as $c
        | select($c >= $night and $c < $night + day) ] as $mine
    | [ $mine[] | . as $r
        | [ $jobs[] | .jobs[] | select(.run_id == $r.id and (.name | startswith($cell))) ] as $cells
        | {id, status, cells: ($cells | length),
           bad: [ $cells[] | select(.conclusion != "success") ] | length} ] as $seen
    | ([ $seen[] | select(.status == "completed" and .cells > 0 and .bad == 0) ] | first) as $green
    | ([ $seen[] | select(.status != "completed") ] | first) as $live
    | ([ $seen[] | select(.status == "completed") ] | first) as $done
    | ([ $issues[] | .[] | select(.title == $title or (.title | startswith($title + " [ESCALATED"))) ]
       | length > 0) as $filed
    | if $green then ["GREEN", $date, $green.id, "every full-suite cell is green"]
      elif $live and $t < $night + 18000 then ["WAIT", $date, $live.id, "the run is still going"]
      elif $filed then ["REPORTED", $date, "-", "an issue for this night exists"]
      elif $live then ["UNFINISHED", $date, $live.id, "the run had not finished five hours after it was due"]
      elif $done and $done.cells == 0 then ["RED", $date, $done.id, "the run ended without a single full-suite cell"]
      elif $done then ["RED", $date, $done.id, "\($done.bad) of \($done.cells) full-suite cells are not green"]
      else ["MISSING", $date, "-", "no scheduled run started"] end
    | @tsv'
}

selftest() {
  local dir pass=0 fail=0 out calls
  dir="$(mktemp -d)" || exit 3
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT

  check() { # check <name> <expected prefix> <actual>
    case "$3" in
      "$2"*) pass=$((pass + 1)); echo "PASS  $1" ;;
      *) fail=$((fail + 1)); echo "FAIL  $1: expected '$2', got '$3'" ;;
    esac
  }
  run() { # run <event> <created> <status> -> runs.json
    printf '{"workflow_runs":[{"id":7,"event":"%s","head_branch":"main","created_at":"%s","status":"%s"}]}' \
      "$1" "$2" "$3" >"$dir/runs.json"
  }
  cells() { # cells <conclusion of cell 2> -> jobs.json; the parity job is always red
    printf '{"jobs":[{"run_id":7,"name":"%s1)","conclusion":"success"},{"run_id":7,"name":"%s2)","conclusion":"%s"},{"run_id":7,"name":"View/Edit parity","conclusion":"failure"}]}' \
      "$CELL_PREFIX" "$CELL_PREFIX" "$1" >"$dir/jobs.json"
  }
  verdict() { judge "$1" "$dir/runs.json" "$dir/jobs.json" "$dir/issues.json" | tr '\t' ' '; }

  echo '[]' >"$dir/issues.json"
  cells success
  run schedule 2026-12-31T04:02:00Z completed
  check "a green night is green, whatever the parity job says" "GREEN 2026-12-31 7" "$(verdict 2026-12-31T06:20:00Z)"
  check "the night is not judged before 06:17" "MISSING 2026-12-30" "$(verdict 2026-12-31T06:16:59Z)"

  echo '{"workflow_runs":[]}' >"$dir/runs.json"
  check "a night that never ran is MISSING" "MISSING 2026-12-31" "$(verdict 2026-12-31T06:17:00Z)"
  run schedule 2026-12-30T03:40:00Z completed
  check "yesterday's green does not cover tonight" "MISSING 2026-12-31" "$(verdict 2026-12-31T06:20:00Z)"
  run workflow_dispatch 2026-12-31T04:02:00Z completed
  check "a manual run is not the night" "MISSING 2026-12-31" "$(verdict 2026-12-31T06:20:00Z)"

  run schedule 2026-12-31T04:02:00Z completed
  cells failure
  check "a red cell is RED" "RED 2026-12-31 7" "$(verdict 2026-12-31T06:20:00Z)"
  cells cancelled
  check "a cancelled cell is RED" "RED 2026-12-31 7" "$(verdict 2026-12-31T06:20:00Z)"
  echo '{"jobs":[]}' >"$dir/jobs.json"
  check "a run without cells is RED, never green" "RED 2026-12-31 7" "$(verdict 2026-12-31T06:20:00Z)"

  run schedule 2026-12-31T05:50:00Z in_progress
  check "a late run is waited for" "WAIT 2026-12-31 7" "$(verdict 2026-12-31T06:20:00Z)"
  check "but not past 08:17" "UNFINISHED 2026-12-31 7" "$(verdict 2026-12-31T08:17:00Z)"

  echo '{"workflow_runs":[]}' >"$dir/runs.json"
  echo '[{"title":"CI failure: elixir-nightly 2026-12-31","state":"closed"}]' >"$dir/issues.json"
  check "a night with an issue is not filed twice" "REPORTED 2026-12-31" "$(verdict 2026-12-31T09:07:00Z)"
  echo '[{"title":"CI failure: elixir-nightly 2026-12-30"},{"title":"CI failure: elixir-nightly"}]' >"$dir/issues.json"
  check "an older issue does not hide tonight" "MISSING 2026-12-31" "$(verdict 2026-12-31T09:07:00Z)"

  # The live path, with GitHub and the notifier stubbed. The stub answers from
  # the same files, so this proves the wiring: what is asked, and what is filed.
  cat >"$dir/gh" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_DIR/down" ] && exit 1
case "$*" in
  *"/workflows/elixir-nightly.yml/runs?event=schedule&branch=main"*) cat "$STUB_DIR/runs.json" ;;
  *"/runs/7/jobs"*) cat "$STUB_DIR/jobs.json" ;;
  *"/issues?state=all&labels=ci-failure&since="*) cat "$STUB_DIR/issues.json" ;;
  *) exit 1 ;;
esac
STUB
  cat >"$dir/notify" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_DIR/refuse" ] && exit 1
printf '%s|%s\n' "$CI_FAILURE_KEY" "$CI_FAILURE_DETAIL" >>"$STUB_DIR/filed"
STUB
  chmod +x "$dir/gh" "$dir/notify"
  live() {
    : >"$dir/filed"
    STUB_DIR="$dir" NIGHTLY_WATCH_GH="$dir/gh" NIGHTLY_WATCH_NOTIFY="$dir/notify" \
      NIGHTLY_WATCH_NOW="$1" GITHUB_REPOSITORY=o/r bash "$HERE/elixir-nightly-watch.sh" >"$dir/out" 2>&1
    echo "rc=$? filed=$(grep -c '^elixir-nightly 2026-12-31|' "$dir/filed")"
  }
  echo '[]' >"$dir/issues.json"
  check "live: a missing night files one issue" "rc=0 filed=1" "$(live 2026-12-31T06:20:00Z)"
  out="$(cat "$dir/filed")"
  case "$out" in *"api tests"*"did not run"*) calls=yes ;; *) calls=no ;; esac
  check "live: the issue names the owner and what is missing" "yes" "$calls"
  run schedule 2026-12-31T04:02:00Z completed
  cells failure
  check "live: a red night files one issue" "rc=0 filed=1" "$(live 2026-12-31T06:20:00Z)"
  cells success
  check "live: a green night files nothing" "rc=0 filed=0" "$(live 2026-12-31T06:20:00Z)"
  : >"$dir/down"
  check "live: GitHub down is exit 3, not green" "rc=3 filed=0" "$(live 2026-12-31T06:20:00Z)"
  rm -f "$dir/down"
  echo '{"message":"oops"}' >"$dir/runs.json"
  check "live: an answer without a run list is exit 3" "rc=3 filed=0" "$(live 2026-12-31T06:20:00Z)"
  echo '{"workflow_runs":[]}' >"$dir/runs.json"
  : >"$dir/refuse"
  check "live: an issue that cannot be filed is exit 3" "rc=3 filed=0" "$(live 2026-12-31T06:20:00Z)"

  # The names this script depends on, read from the workflow itself.
  local wf="$HERE/../.github/workflows/$WORKFLOW"
  check "the workflow still has the 03:17 schedule" 1 "$(grep -c 'cron: "17 3 \* \* \*"' "$wf")"
  check "the full-suite cells still have the name read here" 1 "$(grep -cF "    name: $CELL_PREFIX" "$wf")"
  check "a scheduled red uses the dated title" 1 \
    "$(grep -cF 'CI_FAILURE_KEY="elixir-nightly $(date -u +%F)"' "$wf")"

  echo "elixir-nightly-watch selftest: $pass passed, $fail failed"
  [ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
}

read_gh() { # read_gh <out file> <api path>
  "${NIGHTLY_WATCH_GH:-gh}" api --paginate "$2" >"$1" 2>/dev/null \
    || { echo "::error::could not read $2, so nobody knows whether the night ran"; exit 3; }
}

watch() {
  local repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is empty}" now since dir ids id line
  local verdict date run reason what
  now="${NIGHTLY_WATCH_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
  dir="$(mktemp -d)" || exit 3
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT
  since="$(jq -rn --arg n "$now" '$n | fromdateiso8601 - 172800 | todateiso8601')" || exit 3

  read_gh "$dir/runs.json" "repos/$repo/actions/workflows/$WORKFLOW/runs?event=schedule&branch=main&created=%3E%3D$since&per_page=100"
  ids="$(jq -r --arg s "$since" '.workflow_runs[] | select(.created_at >= $s) | .id' "$dir/runs.json" 2>/dev/null)" \
    || { echo "::error::the run list came back in a shape this script cannot read"; exit 3; }
  : >"$dir/jobs.json"
  for id in $ids; do
    read_gh "$dir/one.json" "repos/$repo/actions/runs/$id/jobs?per_page=100"
    cat "$dir/one.json" >>"$dir/jobs.json"
  done
  read_gh "$dir/issues.json" "repos/$repo/issues?state=all&labels=ci-failure&since=$since&per_page=100"

  line="$(judge "$now" "$dir/runs.json" "$dir/jobs.json" "$dir/issues.json")" && [ -n "$line" ] \
    || { echo "::error::the night could not be judged from what GitHub answered"; exit 3; }
  IFS=$'\t' read -r verdict date run reason <<<"$line"
  echo "elixir-nightly $date: $verdict — $reason"

  case "$verdict" in
    GREEN | WAIT | REPORTED) return 0 ;;
    MISSING) what="did not run" ;;
    UNFINISHED) what="did not finish" ;;
    RED) what="was not green" ;;
    *) echo "::error::unknown verdict '$verdict'"; exit 3 ;;
  esac
  [ "$run" = "-" ] || reason="$reason: ${GITHUB_SERVER_URL:-https://github.com}/$repo/actions/runs/$run"
  CI_FAILURE_KEY="$KEY $date" CI_FAILURE_DETAIL="For the owner of the api tests: the full Elixir suite $what on the night of $date ($reason).

The night is the only run on main that is sure to take every test, among them all six parts of api/test/barkpark/pds_elixir_census_test.exs. Start it by hand with the workflow_dispatch trigger on $WORKFLOW, and close this issue when that run is green." \
    bash "${NIGHTLY_WATCH_NOTIFY:-$HERE/file-ci-failure-issue.sh}" \
    || { echo "::error::the issue for the night of $date could not be filed"; exit 3; }
}

case "$#:${1-}" in
  0:) watch ;;
  1:--selftest) selftest ;;
  5:--judge) shift; judge "$@" ;;
  *) echo "usage: elixir-nightly-watch.sh [--selftest | --judge <now> <runs> <jobs> <issues>]" >&2; exit 2 ;;
esac
