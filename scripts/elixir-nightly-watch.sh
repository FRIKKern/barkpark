#!/usr/bin/env bash
# elixir-nightly-watch.sh — was last night's full Elixir suite green, and did it run?
#
# elixir-nightly.yml reports its own red. It cannot report a night that never
# ran, and it cannot report a run that died before its report job. This script
# asks from outside, and files one issue per bad night for the owner of the api
# tests (lane `api` in .github/workflow-owners.json).
#
# WHERE IT RUNS. cron-overdue-probe.yml calls it every hour and on every push
# to main. Two triggers, because a watch for a missing cron run must not depend
# on cron alone. elixir-nightly.yml calls it with --report for its own red.
#
# WHAT A NIGHT IS. The 24 hours from 03:17 UTC, when the suite is due. A run
# belongs to the night it was created in, so one created at 23:01 and finished
# after midnight keeps its date. `night` below is the only place this is worked
# out. A run counts if it is a `schedule` run on main. A manual run does not: it
# can leave the suite out. Other jobs in that workflow file their own issues.
#
# WHEN A NIGHT IS TOLD. Each look judges the last two nights, the older first,
# so a run that is still going is followed until it is decided.
#   every full-suite cell green     nothing is filed
#   finished in any other way       told at the first look after it finished:
#                                   failed, cancelled, skipped, or no cells
#   still going                     waited for. Twelve hours after it started it
#                                   will never finish (a cell is stopped after
#                                   60 minutes), and that is told as red.
#   no run                          told from 12:00 UTC
#
# WHY 12:00 UTC. GitHub starts this cron hours late: the nights of 22-30
# December 2026 were all green and started between 09:55 and 11:26 UTC. An
# earlier limit reports green nights as missing. 12:00 UTC is 13:00 in Norway in
# winter and 14:00 in summer, and the owner wants a missing night told by 15:00
# there. This watch starts late too. On 16 whole days in December it ran
# between 12:00 and 14:00 UTC every day, and before 13:00 on 14 of them. So
# 15:00 held on all 16 days in winter time, and in summer time it would have
# held on 14. That is a measurement, not a promise.
#
# ONE ISSUE PER NIGHT. The title carries the date ("CI failure: elixir-nightly
# 2026-12-31") and is the key. If an issue with that title exists, open or
# closed, nothing more is filed or commented, here or by --report. So a night
# told as missing that comes late and red gets no second issue, and the text for
# a missing night says where to look.
#
# usage: elixir-nightly-watch.sh            read GitHub, file what is needed
#        elixir-nightly-watch.sh --report <run id>
#                                           this scheduled run was not green: file
#                                           it under its night. CI_FAILURE_DETAIL
#                                           is the text.
#        elixir-nightly-watch.sh --judge <now> <runs.json> <jobs.json> <issues.json>
#                                           print the two verdicts only; no network
#        elixir-nightly-watch.sh --selftest
#
# exit:  0 every bad night has its issue, and the rest are green or not decided
#        2 usage
#        3 GitHub could not be read, or an issue could not be filed. Never a pass.
#
# env:   GITHUB_REPOSITORY, GH_TOKEN (reads), GITHUB_TOKEN (files the issue)
#        NIGHTLY_WATCH_GH, NIGHTLY_WATCH_NOTIFY, NIGHTLY_WATCH_NOW: test stubs
#        NIGHTLY_WATCH_READ_TRIES, NIGHTLY_WATCH_READ_SLEEP: attempts and seconds between them (3, 10)

# The guard from scripts/required-checks.test.sh. It must stay POSIX-parseable and
# above the first process substitution: a POSIX-mode shell has run all before it.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "elixir-nightly-watch.sh: needs bash (this script uses process substitution); run: bash scripts/elixir-nightly-watch.sh${1:+ $1}" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*)
    echo "elixir-nightly-watch.sh: bash is in POSIX mode (invoked as \`sh\`?), which cannot parse this script's process substitution; run: bash scripts/elixir-nightly-watch.sh${1:+ $1}" >&2
    exit 2
    ;;
esac

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKFLOW="elixir-nightly.yml"
KEY="elixir-nightly"
CELL_PREFIX="Full suite ("

# Shared by every read below. 11820 s is 03:17.
# shellcheck disable=SC2016
JQ_NIGHT='
  def night: (fromdateiso8601 - 11820) / 86400 | floor * 86400 + 11820;
  def night_date: todateiso8601 | .[0:10];
  def told($date): ("CI failure: " + $key + " " + $date) as $title
    | any($issues[][]; .title == $title or (.title | startswith($title + " [ESCALATED")));'

# Prints one line per night, the older first: <verdict> TAB <date> TAB <run id
# or -> TAB <reason>. GREEN, WAIT and TOLD need nothing. MISSING and RED do.
judge() { # judge <now ISO-Z> <runs.json> <jobs.json> <issues.json>
  jq -rn --arg now "$1" --arg cell "$CELL_PREFIX" --arg key "$KEY" \
    --slurpfile runs "$2" --slurpfile jobs "$3" --slurpfile issues "$4" "$JQ_NIGHT"'
    ($now | fromdateiso8601) as $t
    | ($now | night) as $tonight
    | ($tonight - 86400, $tonight) as $night
    | ($night | night_date) as $date
    | [ $runs[] | .workflow_runs[]
        | select(.event == "schedule" and .head_branch == "main")
        | select((.created_at | night) == $night)
        | . as $r
        | [ $jobs[] | .jobs[] | select(.run_id == $r.id and (.name | startswith($cell))) ] as $cells
        | {id, cells: ($cells | length),
           bad: [ $cells[] | select(.conclusion != "success") ] | length,
           done: (.status == "completed"),
           # A re-run in the evening keeps created_at, so its twelve hours count
           # from its own start.
           age: ($t - ((.run_started_at // .created_at) | fromdateiso8601))} ] as $seen
    | ([ $seen[] | select(.done and .cells > 0 and .bad == 0) ] | first) as $green
    | ([ $seen[] | select(.done) ] | first) as $red
    | ([ $seen[] | select(.done | not) ] | first) as $live
    | if $green then ["GREEN", $date, $green.id, "every full-suite cell is green"]
      elif $red and $red.cells == 0 then ["RED", $date, $red.id, "the run ended without a single full-suite cell"]
      elif $red then ["RED", $date, $red.id, "\($red.bad) of \($red.cells) full-suite cells are not green"]
      elif $live and $live.age > 43200 then ["RED", $date, $live.id, "the run never finished: it started more than twelve hours ago"]
      elif $live then ["WAIT", $date, $live.id, "the run is still going"]
      elif $t < $night - 11820 + 43200 then ["WAIT", $date, "-", "no scheduled run yet, and it is not 12:00 UTC"]
      else ["MISSING", $date, "-", "no scheduled run had started by \($now)"] end
    | if (.[0] == "RED" or .[0] == "MISSING") and told($date)
      then ["TOLD", $date, .[2], "an issue for this night exists"] else . end
    | @tsv'
}

fetch() { # fetch <out file> <api path> <jq condition for each page>
  local attempt=1 tries="${NIGHTLY_WATCH_READ_TRIES:-3}" error
  # Match cron-overdue-probe. Keep stderr separate from the pages, and
  # start with an empty file if a later page failed on the previous try.
  while :; do
    if error="$("${NIGHTLY_WATCH_GH:-gh}" api --paginate "$2" 2>&1 >"$1")"; then
      jq -es "length > 0 and all(.[]; $3)" "$1" >/dev/null 2>&1
      return
    fi
    [ "$attempt" -lt "$tries" ] && [[ "$error" =~ HTTP\ 50[0234] ]] || return 1
    echo "Reading $2 got ${BASH_REMATCH[0]} (try $attempt of $tries). Asking again." >&2
    attempt=$((attempt + 1))
    sleep "${NIGHTLY_WATCH_READ_SLEEP:-10}"
  done
}

read_gh() {
  fetch "$@" || { echo "::error::elixir-nightly UNKNOWN — could not read $2"; exit 3; }
}

file_issue() { # file_issue <date> <text>
  CI_FAILURE_KEY="$KEY $1" CI_FAILURE_DETAIL="$2" \
    bash "${NIGHTLY_WATCH_NOTIFY:-$HERE/file-ci-failure-issue.sh}" \
    || { echo "::error::the issue for the night of $1 could not be filed"; return 3; }
}

utc_now() { echo "${NIGHTLY_WATCH_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"; }

watch() {
  local repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is empty}" now since dir ids id lines
  local verdict date run reason text actions rc=0
  actions="${GITHUB_SERVER_URL:-https://github.com}/$repo/actions"
  now="$(utc_now)"
  dir="$(mktemp -d)" || exit 3
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT
  # The start of the older night. Nothing before it can belong to either.
  since="$(jq -rn --arg n "$now" --arg key "$KEY" --argjson issues '[]' \
    "$JQ_NIGHT"'$n | night - 86400 | todateiso8601')" || exit 3

  read_gh "$dir/runs.json" "repos/$repo/actions/workflows/$WORKFLOW/runs?event=schedule&branch=main&created=%3E%3D$since&per_page=100" \
    '.workflow_runs | type == "array"'
  ids="$(jq -r '.workflow_runs[] | .id' "$dir/runs.json" 2>/dev/null)" \
    || { echo "::error::the run list came back in a shape this script cannot read"; exit 3; }
  : >"$dir/jobs.json"
  for id in $ids; do
    read_gh "$dir/one.json" "repos/$repo/actions/runs/$id/jobs?per_page=100" '.jobs | type == "array"'
    cat "$dir/one.json" >>"$dir/jobs.json"
  done
  read_gh "$dir/issues.json" "repos/$repo/issues?state=all&labels=ci-failure&since=$since&per_page=100" 'type == "array"'

  lines="$(judge "$now" "$dir/runs.json" "$dir/jobs.json" "$dir/issues.json")" && [ -n "$lines" ] \
    || { echo "::error::the night could not be judged from what GitHub answered"; exit 3; }

  while IFS=$'\t' read -r verdict date run reason; do
    echo "elixir-nightly $date: $verdict — $reason"
    case "$verdict" in
      GREEN | WAIT | TOLD) continue ;;
      MISSING)
        text="the full Elixir suite did not run on the night of $date ($reason).

GitHub sometimes starts it later than that, so a run may have come since this was written. Look for it here: $actions/workflows/$WORKFLOW?query=event%3Aschedule+branch%3Amain
If it is there, its result is what counts. No second issue is filed for this night, also when that run is red." ;;
      RED) text="the full Elixir suite was not green on the night of $date ($reason): $actions/runs/$run" ;;
      *) echo "::error::unknown verdict '$verdict'"; exit 3 ;;
    esac
    file_issue "$date" "For the owner of the api tests: $text

The night is the only run on main that is sure to take every test, among them all six parts of api/test/barkpark/pds_elixir_census_test.exs. Start it by hand with the workflow_dispatch trigger on $WORKFLOW, and close this issue when that run is green." \
      </dev/null || rc=3
  done <<<"$lines"
  return "$rc"
}

# The nightly run files its own red through here, so both ends use one date and
# one check for an issue that already exists. When GitHub cannot be read it files
# anyway: a second notice is better than none.
report() { # report <run id>
  local repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is empty}" dir created date since found
  local text="${CI_FAILURE_DETAIL:-The full Elixir suite was not green.}"
  dir="$(mktemp -d)" || exit 3
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT
  dates() { # dates <created_at> -> <night date> <start of the night>
    jq -ern --arg c "$1" --arg key "$KEY" --argjson issues '[]' \
      "$JQ_NIGHT"'$c | night | "\(night_date) \(todateiso8601)"' 2>/dev/null
  }
  if fetch "$dir/run.json" "repos/$repo/actions/runs/$1" '.created_at | type == "string"' \
    && created="$(jq -er '.created_at' "$dir/run.json" 2>/dev/null)" \
    && read -r date since <<<"$(dates "$created")" && [ -n "$since" ]; then
    if fetch "$dir/issues.json" "repos/$repo/issues?state=all&labels=ci-failure&since=$since&per_page=100" 'type == "array"' \
      && found="$(jq -rn --arg d "$date" --arg key "$KEY" --slurpfile issues "$dir/issues.json" \
        "$JQ_NIGHT"'told($d)' 2>/dev/null)"; then
      [ "$found" = true ] && { echo "elixir-nightly $date: an issue for this night exists"; return 0; }
    else
      echo "::warning::could not read the issues, so this night is filed without knowing whether it was told before"
    fi
  else
    read -r date since <<<"$(dates "$(utc_now)")"
    [ -n "$date" ] || { echo "::error::no date could be worked out for this night"; exit 3; }
    echo "::warning::could not read when run $1 was created, so the issue carries today's date"
    text="$text

The date in the title is today's: when this run was created could not be read from GitHub, so the night may be the one before."
  fi
  file_issue "$date" "$text"
}

selftest() {
  local dir pass=0 fail=0 wf="$HERE/../.github/workflows" looks now
  dir="$(mktemp -d)" || exit 3
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT

  check() { # check <name> <expected> <actual>
    if [ "$3" = "$2" ]; then pass=$((pass + 1)); echo "PASS  $1"
    else fail=$((fail + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
  }

  # A small GitHub. nights.txt holds one run per line:
  #   <id> <created> <ended or -> <cell conclusions or none> [event] [re-run started]
  # The stub shows what GitHub would show at NIGHTLY_WATCH_NOW, and obeys the
  # limits in the question, so a look that asks for too little finds too little.
  cat >"$dir/gh" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_DIR/down" ] && exit 1
[ -e "$STUB_DIR/odd" ] && { echo '{"message":"oops"}'; exit 0; }
url="${*: -1}"
if [[ -n "${STUB_PATH:-}" && "$url" == *"$STUB_PATH"* ]]; then
  echo "$url" >>"$STUB_DIR/reads"
  if [ "$(wc -l <"$STUB_DIR/reads")" -le "${STUB_FAILURES:-1}" ]; then
    [ "${STUB_HTTP:-}" = empty ] && exit 0
    echo 'partial page'
    echo "gh: failed (HTTP ${STUB_HTTP:-502})" >&2
    exit 1
  fi
fi
runs() {
  jq -Rn --arg now "$NIGHTLY_WATCH_NOW" --arg since "$1" --arg id "$2" '
    [ inputs | split(" ") | select(length > 3 and .[1] <= $now and .[1] >= $since and ($id == "" or .[0] == $id))
      | {id: (.[0] | tonumber), created_at: .[1], run_started_at: (.[5] // .[1]), head_branch: "main",
         event: (.[4] // "schedule"), cells: (if .[3] == "none" then [] else .[3] | split(",") end),
         status: (if .[2] == "-" or .[2] > $now then "in_progress" else "completed" end)} ]' "$STUB_DIR/nights.txt"
}
case "$url" in
  *"/workflows/elixir-nightly.yml/runs?event=schedule&branch=main&created=%3E%3D"*)
    since="${url#*%3E%3D}"
    runs "${since%%&*}" "" | jq '{workflow_runs: .}' ;;
  */actions/runs/*/jobs*)
    id="${url#*/actions/runs/}"
    runs "" "${id%%/*}" | jq '.[0] as $r | {jobs: ([ $r.cells | to_entries[]
      | {run_id: $r.id, name: "Full suite (--include flaky --include requires_node --slowest 100) (\(.key + 1))",
         conclusion: (if $r.status == "completed" then .value else null end)} ]
      + [{run_id: $r.id, name: "View/Edit parity", conclusion: "failure"}])}' ;;
  */actions/runs/*) runs "" "${url##*/}" | jq '.[0]' ;;
  *"/issues?state=all&labels=ci-failure&since="*)
    [ -e "$STUB_DIR/no-issues" ] && exit 1
    since="${url#*&since=}"
    jq --arg s "${since%%&*}" '[ .[] | select(.updated_at >= $s) ]' "$STUB_DIR/issues.json" ;;
  *) exit 1 ;;
esac
STUB
  cat >"$dir/notify" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_DIR/refuse" ] && exit 1
printf '%s %s\n' "$NIGHTLY_WATCH_NOW" "$CI_FAILURE_KEY" >>"$STUB_DIR/filed"
printf '%s\n' "$CI_FAILURE_DETAIL" >"$STUB_DIR/text"
jq --arg k "$CI_FAILURE_KEY" --arg n "$NIGHTLY_WATCH_NOW" \
  '. + [{title: ("CI failure: " + $k), updated_at: $n}]' "$STUB_DIR/issues.json" >"$STUB_DIR/issues.new"
mv "$STUB_DIR/issues.new" "$STUB_DIR/issues.json"
STUB
  chmod +x "$dir/gh" "$dir/notify"

  world() { # world <date of a night told before> [run line]... — a new, empty GitHub
    printf '[{"title":"CI failure: elixir-nightly %s","updated_at":"2099-01-01T00:00:00Z"}]' "$1" >"$dir/issues.json"
    shift
    printf '%s\n' "$@" >"$dir/nights.txt"
    : >"$dir/filed"
    : >"$dir/reads"
  }
  at() { # at <now> [argument]... — one call of this script at that time
    local now="$1"
    shift
    STUB_DIR="$dir" NIGHTLY_WATCH_GH="$dir/gh" NIGHTLY_WATCH_NOTIFY="$dir/notify" \
      NIGHTLY_WATCH_NOW="$now" NIGHTLY_WATCH_READ_SLEEP=0 GITHUB_REPOSITORY=o/r CI_FAILURE_DETAIL="the cells" \
      bash "$HERE/elixir-nightly-watch.sh" "$@" </dev/null >"$dir/out" 2>&1 || echo "$now rc=$?" >>"$dir/filed"
  }
  filed() { tr '\n' ';' <"$dir/filed"; } # every issue so far, with the time it came
  says() { grep -qF -- "$1" "$dir/$2" && echo yes || echo no; } # says <words> <file>

  # THE REAL NIGHTS of 19-30 December 2026, read from GitHub: when GitHub started
  # each, when it ended, and how its cells ended. One cell a night until the 21st.
  local ok=success,success,success nights
  nights=(
    "50469145615 2026-12-19T09:10:16Z 2026-12-19T10:11:57Z cancelled"
    "50606797249 2026-12-20T09:19:41Z 2026-12-20T10:20:07Z cancelled"
    "50780804849 2026-12-21T10:30:20Z 2026-12-21T11:30:48Z cancelled"
    "51030451244 2026-12-22T10:09:40Z 2026-12-22T10:36:59Z $ok"
    "51303289446 2026-12-23T09:56:01Z 2026-12-23T10:26:11Z $ok"
    "51564085999 2026-12-24T10:18:33Z 2026-12-24T10:55:12Z $ok"
    "51770495663 2026-12-25T10:27:55Z 2026-12-25T10:57:10Z $ok"
    "51931095719 2026-12-26T09:55:04Z 2026-12-26T10:26:43Z $ok"
    "52093347683 2026-12-27T10:14:17Z 2026-12-27T10:51:53Z $ok"
    "52285128382 2026-12-28T11:26:03Z 2026-12-28T12:00:12Z $ok"
    "52505448667 2026-12-29T10:55:19Z 2026-12-29T11:26:09Z $ok"
    "52733140086 2026-12-30T10:42:10Z 2026-12-30T11:13:38Z $ok"
  )
  # Six looks at each night, in the order they happen: before it is there, while
  # it is going, the moment it ends, and at 12:00, 13:00 and 14:00 UTC.
  world 2026-12-18 "${nights[@]}"
  looks=0
  while read -r now; do
    looks=$((looks + 1))
    at "$now"
  done < <(printf '%s\n' "${nights[@]}" | jq -Rr 'split(" ") | .[1][0:10] as $d
    | $d + "T07:00:00Z", (.[1] | fromdateiso8601 + 600 | todateiso8601), .[2],
      $d + "T12:00:00Z", $d + "T13:00:00Z", $d + "T14:00:00Z"' | sort)
  check "real nights: 12 nights were looked at 6 times each" 72 "$looks"
  check "real nights: 19, 20 and 21 December are told when they end, 22-30 never" \
    "2026-12-19T10:11:57Z elixir-nightly 2026-12-19;2026-12-20T10:20:07Z elixir-nightly 2026-12-20;2026-12-21T11:30:48Z elixir-nightly 2026-12-21;" "$(filed)"

  # 15 December 2026, also real: GitHub started it at 23:01 UTC.
  local late="49669370170 2026-12-15T23:01:19Z 2026-12-16T00:01:43Z cancelled"
  world 2026-12-14 "$late"
  at 2026-12-15T11:59:59Z
  check "15 December: a missing night is not told before 12:00 UTC" "" "$(filed)"
  at 2026-12-15T12:00:00Z
  at 2026-12-15T13:00:00Z
  check "15 December: told once at 12:00 UTC" "2026-12-15T12:00:00Z elixir-nightly 2026-12-15;" "$(filed)"
  check "15 December: the issue names the owner" yes "$(says "For the owner of the api tests: the full Elixir suite did not run" text)"
  check "15 December: the issue says a run may have come since" yes "$(says "a run may have come since" text)"
  check "15 December: the issue links to the scheduled runs" yes \
    "$(says "/actions/workflows/elixir-nightly.yml?query=event%3Aschedule+branch%3Amain" text)"
  at 2026-12-15T23:30:00Z
  at 2026-12-16T00:01:43Z --report 49669370170
  at 2026-12-16T00:02:00Z
  at 2026-12-16T07:00:00Z
  check "15 December: silence when it comes late and red, also from its own report" \
    "2026-12-15T12:00:00Z elixir-nightly 2026-12-15;" "$(filed)"
  world 2026-12-14 "$late"
  at 2026-12-16T00:01:43Z --report 49669370170
  check "report: a run that ends after midnight keeps the date of its night" \
    "2026-12-16T00:01:43Z elixir-nightly 2026-12-15;" "$(filed)"
  world 2026-12-15 "7 2026-12-17T02:50:00Z 2026-12-17T03:50:00Z failure"
  at 2026-12-17T03:49:00Z --report 7
  check "report: and so does one that ends after the next night has begun" \
    "2026-12-17T03:49:00Z elixir-nightly 2026-12-16;" "$(filed)"

  # Oslo skips or repeats an hour at 01:00 UTC. Only 03:17 UTC starts a new night.
  verdicts() { awk '/^elixir-nightly / {printf "%s%s%s", sep, $2, $3; sep=" "}' "$dir/out"; }
  clock_change() {
    local older="$1" previous="$2" day="$3" next="$4" TZ=Europe/Oslo
    export TZ
    world "$older" "7 ${day}T00:59:59Z ${day}T01:00:00Z $ok"
    at "${day}T00:59:59Z"
    check "$day before the clock change" "$older:TOLD $previous:WAIT" "$(verdicts)"
    at "${day}T01:00:00Z"
    check "$day after the clock change" "$older:TOLD $previous:GREEN" "$(verdicts)$(filed)"

    world "$older" "8 ${day}T03:16:59Z ${day}T03:18:00Z failure" \
      "9 ${day}T03:17:00Z ${day}T03:18:00Z failure"
    at "${day}T03:16:59Z"
    check "$day before the UTC boundary" "$older:TOLD $previous:WAIT" "$(verdicts)"
    at "${day}T03:17:00Z"
    check "$day at the UTC boundary" "$previous:WAIT $day:WAIT" "$(verdicts)"
    at "${day}T03:18:00Z" --report 8
    at "${day}T03:19:00Z"
    check "$day watch recognizes the older report" "$previous:TOLD $day:RED" "$(verdicts)"
    at "${day}T03:20:00Z" --report 9
    at "${next}T03:17:00Z"
    check "$day and the following night" "$day:TOLD $next:WAIT" "$(verdicts)"
    check "$day watch and report file each night exactly once" \
      "${day}T03:18:00Z elixir-nightly $previous;${day}T03:19:00Z elixir-nightly $day;" "$(filed)"
  }
  clock_change 2027-03-26 2027-03-27 2027-03-28 2027-03-29
  clock_change 2027-10-29 2027-10-30 2027-10-31 2027-11-01

  local cells
  for cells in cancelled success,failure,success; do
    world 2026-12-30 "7 2026-12-31T13:30:00Z 2026-12-31T14:31:00Z $cells"
    at 2026-12-31T14:00:00Z
    check "a night still going at 14:00 UTC is not told ($cells)" "" "$(filed)"
    at 2026-12-31T14:31:00Z
    at 2026-12-31T15:00:00Z
    check "and is told once when it ends ($cells)" "2026-12-31T14:31:00Z elixir-nightly 2026-12-31;" "$(filed)"
  done
  check "the issue for a red night links to its run" yes "$(says "(1 of 3 full-suite cells are not green): https://github.com/o/r/actions/runs/7" text)"
  world 2026-12-30 "7 2026-12-31T13:30:00Z 2026-12-31T14:31:00Z $ok"
  at 2026-12-31T14:00:00Z
  at 2026-12-31T14:31:00Z
  check "a night still going at 14:00 UTC that ends green is never told" "" "$(filed)"

  world 2026-12-30 "7 2026-12-31T23:01:00Z - $ok"
  at 2027-01-01T11:01:00Z
  check "a run is waited for in twelve hours, also into the next night" "" "$(filed)"
  at 2027-01-01T11:01:01Z
  at 2027-01-01T11:30:00Z
  check "a run that never ends is told once" "2027-01-01T11:01:01Z elixir-nightly 2026-12-31;" "$(filed)"
  check "and the issue says it never finished" yes "$(says "the run never finished" text)"
  world 2026-12-30 "7 2026-12-31T10:42:00Z - $ok schedule 2026-12-31T23:30:00Z"
  at 2026-12-31T23:45:00Z
  check "an evening re-run gets its own twelve hours" "" "$(filed)"

  for cells in skipped success,cancelled,success success,skipped,success none; do
    world 2026-12-30 "7 2026-12-31T10:42:00Z 2026-12-31T10:50:00Z $cells"
    at 2026-12-31T10:50:00Z
    check "cells that ended '$cells' are red, before noon too" "2026-12-31T10:50:00Z elixir-nightly 2026-12-31;" "$(filed)"
  done

  world 2026-12-29 "6 2026-12-30T10:42:00Z 2026-12-30T11:13:00Z failure"
  at 2026-12-31T12:00:00Z
  at 2026-12-31T12:00:00Z
  check "two bad nights in one look are two issues, the older first, and one each" \
    "2026-12-31T12:00:00Z elixir-nightly 2026-12-30;2026-12-31T12:00:00Z elixir-nightly 2026-12-31;" "$(filed)"
  world 2026-12-30 "7 2026-12-31T10:42:00Z 2026-12-31T11:13:00Z $ok workflow_dispatch"
  at 2026-12-31T12:00:00Z
  check "a manual run is not the night" "2026-12-31T12:00:00Z elixir-nightly 2026-12-31;" "$(filed)"
  world "2026-12-31 [ESCALATED after 3 repeats]" "6 2026-12-30T10:42:00Z 2026-12-30T11:13:00Z $ok"
  at 2026-12-31T12:00:00Z
  check "a renamed issue still counts as told" "" "$(filed)"

  local path
  for path in 'runs?' 'jobs?' 'issues?'; do
    world 2026-12-30 "7 2026-12-31T10:42:00Z 2026-12-31T11:13:00Z $ok"
    STUB_PATH="$path" at 2026-12-31T12:00:00Z
    check "$path recovers from one 502 and discards the partial page" "2 yes" \
      "$(grep -c . "$dir/reads") $(says '2026-12-31: GREEN' out)$(filed)"
    : >"$dir/reads"
    STUB_PATH="$path" STUB_HTTP=empty at 2026-12-31T12:00:00Z
    check "$path without a body gives no verdict and files nothing" "yes no 2026-12-31T12:00:00Z rc=3;" \
      "$(says UNKNOWN out) $(says GREEN out) $(filed)"
  done
  world 2026-12-30
  STUB_PATH='runs?' STUB_HTTP=503 STUB_FAILURES=4 at 2026-12-31T12:00:00Z
  check "three 503s leave the night unknown" "3 yes 2026-12-31T12:00:00Z rc=3;" \
    "$(grep -c . "$dir/reads") $(says UNKNOWN out) $(filed)"
  world 2026-12-30
  STUB_PATH='runs?' STUB_HTTP=403 at 2026-12-31T12:00:00Z
  check "a 403 is asked once" "1 2026-12-31T12:00:00Z rc=3;" "$(grep -c . "$dir/reads") $(filed)"
  for path in '/7' 'issues?'; do
    world 2026-12-30 "7 2026-12-30T23:01:00Z 2026-12-31T00:01:00Z failure"
    STUB_PATH="$path" at 2026-12-31T07:00:00Z --report 7
    check "report recovers $path and finds the original night's issue" "2 yes" \
      "$(grep -c . "$dir/reads") $(says '2026-12-30: an issue' out)$(filed)"
  done

  world 2026-12-30
  : >"$dir/down"
  at 2026-12-31T12:00:00Z
  check "GitHub down is exit 3, not green" "2026-12-31T12:00:00Z rc=3;" "$(filed)"
  : >"$dir/filed"
  at 2026-12-31T11:13:38Z --report 7
  check "report: files with today's date when the run cannot be read" "2026-12-31T11:13:38Z elixir-nightly 2026-12-31;" "$(filed)"
  check "report: and the issue says so" "yes yes" "$(says "the cells" text) $(says "The date in the title is today's" text)"
  rm -f "$dir/down"
  world 2026-12-30
  : >"$dir/odd"
  at 2026-12-31T12:00:00Z
  check "an answer without a run list is exit 3" "2026-12-31T12:00:00Z rc=3;" "$(filed)"
  rm -f "$dir/odd"
  world 2026-12-30
  : >"$dir/refuse"
  at 2026-12-31T12:00:00Z
  check "an issue that cannot be filed is exit 3" "2026-12-31T12:00:00Z rc=3;" "$(filed)"
  rm -f "$dir/refuse"
  world 2026-12-30 "7 2026-12-31T10:42:00Z 2026-12-31T11:13:00Z failure"
  : >"$dir/no-issues"
  at 2026-12-31T11:12:00Z --report 7
  check "report: files when the issues cannot be read" "2026-12-31T11:12:00Z elixir-nightly 2026-12-31;" "$(filed)"
  rm -f "$dir/no-issues"

  # What this script needs from the two workflows, read from the files.
  check "the workflow still has the 03:17 schedule" 1 "$(grep -c 'cron: "17 3 \* \* \*"' "$wf/$WORKFLOW")"
  check "the full-suite cells still have the name read here" 1 "$(grep -cF "    name: $CELL_PREFIX" "$wf/$WORKFLOW")"
  # shellcheck disable=SC2016
  check "a scheduled red is filed through --report" 1 \
    "$(grep -cF 'bash scripts/elixir-nightly-watch.sh --report "$GITHUB_RUN_ID"' "$wf/$WORKFLOW")"
  check "two watches never run at once, and none is dropped" 1 "$(grep -c '^      queue: max$' "$wf/cron-overdue-probe.yml")"

  echo "elixir-nightly-watch selftest: $pass passed, $fail failed"
  [ "$fail" -eq 0 ] && [ "$pass" -gt 0 ]
}

case "$#:${1-}" in
  0:) watch ;;
  1:--selftest) selftest ;;
  2:--report) report "$2" ;;
  5:--judge) shift; judge "$@" ;;
  *) echo "usage: elixir-nightly-watch.sh [--report <run id> | --judge <now> <runs> <jobs> <issues> | --selftest]" >&2; exit 2 ;;
esac
