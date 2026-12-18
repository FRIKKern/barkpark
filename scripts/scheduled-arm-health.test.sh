#!/usr/bin/env bash
# scheduled-arm-health.test.sh — proves scripts/scheduled-arm-health.sh can LOSE.
#
# A never-succeeded reader that cannot be shown going red is itself a report-mode
# job that gates nothing, which is the exact disease its subject exists to
# detect. So every case here is a PAIR: a tree/fixture the check must red on and
# a neighbouring one it must stay green on. A case that only ever asserts the
# green half is not in this file.
#
# HERMETIC: every case builds a scratch tree with its own .github/workflows and
# its own --runs-dir fixture payloads. Nothing here touches the network, `gh`, or
# the real repository — the LIVE both-directions proof against named real
# workflows is recorded in the commit message and in task-2c762aa7dfca5bd8, and
# is deliberately not re-run here, because a harness whose green depends on
# GitHub's run history rots the moment that history moves.
#
# --now is PINNED in every case. A staleness check whose expected verdict is read
# off the wall clock passes today and fails in three weeks for no reason anybody
# changed.
#
# EXIT: 0 every case behaved · 1 at least one did not.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/harness.sh"
SUBJECT="$HERE/scheduled-arm-health.sh"
[ -f "$SUBJECT" ] || { echo "REFUSING — subject not found at $SUBJECT" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "REFUSING — jq is not on PATH" >&2; exit 2; }

harness_tmpdir sah-test || exit 1

# Every fixture step is checked: a lay_* helper returns 1 on its first failed
# step and each call site stops the run (`|| exit 1`), so a half-laid tree can
# never reach run_case and match an expected refusal for the wrong reason.
CASES=0
NOW="2026-09-15T00:00:00Z"

# runs_json <total_count> <success-count> <failure-count> <newest-success-iso|"">
#           [event] [first-id] [head_branch, default main]
# Builds a payload of the shape `actions/workflows/<file>/runs` returns.
runs_json() {
  local tc="$1" n_ok="$2" n_bad="$3" last="$4" i=0 rows="" ev="${5:-schedule}" rid="${6:-900000}" br="${7:-main}"
  for ((i = 0; i < n_ok; i++)); do
    rows="$rows{\"id\":$((rid + i)),\"event\":\"$ev\",\"head_branch\":\"$br\",\"conclusion\":\"success\",\"run_started_at\":\"${last:-2026-09-01T00:00:00Z}\"},"
  done
  for ((i = 0; i < n_bad; i++)); do
    rows="$rows{\"conclusion\":\"failure\",\"run_started_at\":\"2026-09-01T00:00:00Z\"},"
  done
  rows="${rows%,}"
  printf '{"total_count":%s,"workflow_runs":[%s]}' "$tc" "$rows"
}

# jobs_json <name:conclusion> ... — the shape `actions/runs/<id>/jobs` returns.
jobs_json() {
  local rows="" a
  for a in "$@"; do
    rows="$rows{\"name\":\"${a%%:*}\",\"conclusion\":\"${a##*:}\"},"
  done
  printf '{"total_count":%s,"jobs":[%s]}' "$#" "${rows%,}"
}

# run_case <label> <fixture> <expected-rc> <expected-substring|""> <extra-args...>
# <fixture> names the scratch tree laid down by lay_tree, and is DELIBERATELY a
# separate argument from <label>: two cases read the SAME fixture at different
# thresholds (5 and 6), which is how "--min-runs is what separates them" is
# demonstrated rather than asserted.
run_case() {
  local label="$1" fixture="$2" want_rc="$3" want_text="$4"; shift 4
  local out rc
  CASES=$((CASES + 1))
  [ -d "$TMP/$fixture/tree" ] || { bad "$(printf '%-42s no fixture tree at %s' "$label" "$TMP/$fixture/tree")"; return; }
  out="$(SAH_ROOT="$TMP/$fixture/tree" bash "$SUBJECT" --runs-dir "$TMP/$fixture/runs" --now "$NOW" "$@" 2>&1)"
  rc=$?
  local good=1
  [ "$rc" = "$want_rc" ] || good=0
  if [ -n "$want_text" ]; then
    case "$out" in *"$want_text"*) : ;; *) good=0 ;; esac
  fi
  if [ "$good" = 1 ]; then
    ok "$(printf '%-42s rc=%s' "$label" "$rc")"
  else
    bad "$(printf '%-42s rc=%s (wanted %s%s)' "$label" "$rc" "$want_rc" "${want_text:+, containing \"$want_text\"}")"
    printf '%s\n' "$out" | sed 's/^/       | /' >&2
  fi
}

# lay_tree <label> <workflow-basename> <cron|nocron> [cron-exprs, '|'-separated]
lay_tree() {
  local label="$1" base="$2" cron="$3" exprs="${4:-40 6 * * *}" e
  mkdir -p "$TMP/$label/tree/.github/workflows" "$TMP/$label/runs" || return 1
  {
    echo "name: ${base%.yml}"
    echo "on:"
    if [ "$cron" = cron ]; then
      echo "  schedule:"
      while IFS= read -r e; do echo "    - cron: \"$e\""; done <<EOF
$(printf '%s' "$exprs" | tr '|' '\n')
EOF
    else
      echo "  push:"
      echo "    branches: [main]"
    fi
    echo "jobs: {}"
  } > "$TMP/$label/tree/.github/workflows/$base" || return 1
}

# THE OTHER ARM IS `push` IN EVERY ALL-EVENTS FIXTURE THAT MEANS "ANOTHER ARM".
# Since task-1662605eac0c70ee the subject UNIONS the scheduled rows of the
# unfiltered listing into the filtered one (the filtered index can lag), so an
# all-events fixture whose rows are tagged `schedule` would now be read as more
# scheduled history — which is what a real payload with those rows would mean.

echo "scheduled-arm-health.test.sh — every case is a pair; --now pinned to $NOW"
echo

# ── 1. THE SUBJECT'S OWN SHAPE ───────────────────────────────────────────────
# Zero scheduled successes over a population above the floor, while the
# all-events read is mostly green. This is studio-journey-smoke exactly: 47
# scheduled failures, 0 successes, and a healthy-looking all-events number that
# belongs to a different job on a different event.
lay_tree never-succeeded subject.yml cron || exit 1
runs_json 47 0 47 ""                      > "$TMP/never-succeeded/runs/subject.yml.schedule.json" || exit 1
runs_json 100 51 7 "2026-09-14T00:00:00Z" push 800 > "$TMP/never-succeeded/runs/subject.yml.all.json" || exit 1
run_case never-succeeded never-succeeded 1 "NEVER SUCCEEDED"

# THE LAUNDERING LINE ITSELF, not just the red. This is the sentence that says
# WHY a naive reader called it healthy; without it the red is correct and
# unexplained, and the next person re-derives the split by event from scratch.
run_case names-laundering never-succeeded 1 "LAUNDERED"

# ── 2. THE GREEN HALF OF THE SAME PAIR ───────────────────────────────────────
# Same tree, same cron, same all-events payload — the ONLY thing that moves is
# the scheduled arm's own success count. If this case ever goes red too, the
# check is stuck on one answer and case 1 proved nothing.
lay_tree healthy subject.yml cron || exit 1
runs_json 50 50 0 "2026-09-14T00:00:00Z"  > "$TMP/healthy/runs/subject.yml.schedule.json" || exit 1
runs_json 100 94 1 "2026-09-14T00:00:00Z" push 800 > "$TMP/healthy/runs/subject.yml.all.json" || exit 1
# The job read is the LAST gate before the word `ok`, so every green case has to
# carry a job graph now: a scheduled winner that executes something the push arm
# does not. Ids follow runs_json's numbering (base+n-1 for the newest).
jobs_json "live-demo:success" > "$TMP/healthy/runs/jobs.900049.json" || exit 1
jobs_json "self-test:success" > "$TMP/healthy/runs/jobs.893.json" || exit 1
run_case healthy healthy 0 "ok              subject.yml"

# ── 3. EVENT SCOPING IS LOAD-BEARING ─────────────────────────────────────────
# The fixture a reader that ignored `event` would see: an all-events payload that
# is overwhelmingly green sitting on top of a scheduled arm that is entirely red.
# The verdict must follow the SCHEDULE file, never the ALL file. Distinguishing
# this case from case 2 is the only thing that proves the split is real: the two
# differ ONLY in the .schedule.json payload.
lay_tree event-scoped subject.yml cron || exit 1
runs_json 40 0 40 ""                      > "$TMP/event-scoped/runs/subject.yml.schedule.json" || exit 1
runs_json 100 99 1 "2026-09-14T00:00:00Z" push 800 > "$TMP/event-scoped/runs/subject.yml.all.json" || exit 1
run_case event-scoped event-scoped 1 "NOT ONE of the 40 completed scheduled runs"

# ── 4. STALE, AND ITS FRESH TWIN ─────────────────────────────────────────────
# It HAS succeeded — so the never-succeeded rule cannot fire — and the only
# question is age. Both cases carry successes; only the timestamp moves.
lay_tree stale subject.yml cron || exit 1
runs_json 30 5 25 "2026-07-01T00:00:00Z"  > "$TMP/stale/runs/subject.yml.schedule.json" || exit 1
runs_json 60 30 30 "2026-09-14T00:00:00Z" push 800 > "$TMP/stale/runs/subject.yml.all.json" || exit 1
run_case stale stale 1 "STALE"

lay_tree fresh subject.yml cron || exit 1
runs_json 30 5 25 "2026-09-10T00:00:00Z"  > "$TMP/fresh/runs/subject.yml.schedule.json" || exit 1
runs_json 60 30 30 "2026-09-14T00:00:00Z" push 800 > "$TMP/fresh/runs/subject.yml.all.json" || exit 1
jobs_json "live-demo:success" > "$TMP/fresh/runs/jobs.900004.json" || exit 1
jobs_json "self-test:success" > "$TMP/fresh/runs/jobs.829.json" || exit 1
run_case fresh fresh 0 "ok "

# ── 5. A SMALL POPULATION IS NOT A VERDICT ───────────────────────────────────
# Four failures and no successes is the same SHAPE as case 1 and must NOT red:
# a cron that has fired four times has not yet earned "it has never worked".
# --min-runs is what separates them, so the pair here is the same fixture read
# at two thresholds.
lay_tree young subject.yml cron || exit 1
runs_json 4 0 4 ""                        > "$TMP/young/runs/subject.yml.schedule.json" || exit 1
runs_json 20 18 2 "2026-09-14T00:00:00Z" push 800 > "$TMP/young/runs/subject.yml.all.json" || exit 1
run_case young-under-floor young 0 "no verdict yet"
run_case young-over-floor  young 1 "NEVER SUCCEEDED" --min-runs 3

# ── 6. NEVER RAN ─────────────────────────────────────────────────────────────
# A declared cron the API knows nothing about. Reported, never omitted — and NOT
# red by default, because a cron added yesterday is indistinguishable from one
# GitHub disabled. --strict-never-ran is the other half of the pair, and its
# existence is why the default silence is a policy rather than a blind spot.
lay_tree never-ran subject.yml cron || exit 1
runs_json 0 0 0 ""                        > "$TMP/never-ran/runs/subject.yml.schedule.json" || exit 1
runs_json 100 94 1 "2026-09-14T00:00:00Z" push 800 > "$TMP/never-ran/runs/subject.yml.all.json" || exit 1
run_case never-ran-reported never-ran 0 "NEVER RAN"
run_case never-ran-strict never-ran 1 "NEVER RAN" --strict-never-ran

# ── 7. THE ROSTER IS THE CRON, NOT THE TREE ──────────────────────────────────
# A workflow with no cron is not this instrument's business and must not be
# fetched or judged. With NO cron'd file at all the script REFUSES (exit 2)
# rather than printing a clean empty report — "0 red over 0 rows" is the verdict
# shape this whole file exists to distrust.
lay_tree no-cron subject.yml nocron || exit 1
runs_json 47 0 47 ""                      > "$TMP/no-cron/runs/subject.yml.schedule.json" || exit 1
runs_json 100 51 7 "2026-09-14T00:00:00Z" push 800 > "$TMP/no-cron/runs/subject.yml.all.json" || exit 1
run_case roster-is-cron-only no-cron 2 "REFUSING"

# ── 8. AN UNREADABLE ROW IS NEVER GREEN ──────────────────────────────────────
# The fixture for a cron'd workflow is simply absent — the offline stand-in for
# the `gh api` timeout that really happened during bring-up (main-gate-watch.yml,
# 2026-09-15). The run must exit 2 CANNOT MEASURE, not skip the row and print a
# clean summary it did not earn. Paired with case 2, which differs only in that
# the fixture exists.
lay_tree unreadable subject.yml cron || exit 1
run_case unreadable-is-not-green unreadable 2 "CANNOT MEASURE"

# ── 9. THE SUBJECT REFUSES AN ARGUMENT IT DOES NOT KNOW ──────────────────────
# A typo'd flag that silently parsed as a no-op would make every case above run
# with default settings, and cases 5 and 6 would then "pass" for the wrong
# reason. So an unknown argument is an exit 2 refusal.
lay_tree bad-arg subject.yml cron || exit 1
runs_json 50 50 0 "2026-09-14T00:00:00Z"  > "$TMP/bad-arg/runs/subject.yml.schedule.json" || exit 1
runs_json 100 94 1 "2026-09-14T00:00:00Z" push 800 > "$TMP/bad-arg/runs/subject.yml.all.json" || exit 1
run_case unknown-argument-refused bad-arg 2 "REFUSING" --not-a-real-flag

# ── 10. A RUN-LEVEL SUCCESS IS NOT COVERAGE ──────────────────────────────────
# THE PAIR THAT MATTERS MOST IN THIS FILE, because the reader's FIRST version
# passed every case above while failing this one. Both fixtures are run-level
# IDENTICAL: one scheduled success, one push success, nothing to tell them apart
# until a job is read. The ONLY thing that differs is the job graph of the
# scheduled run — modelled on the two real runs named in the subject's header
# (studio-journey-smoke 34910849865 and search-starter-smoke 34845674798).
#
#   launder: the cron SKIPS the substantive job and executes only what push runs
#   discriminates: the cron EXECUTES a job push does not
#
# Without the green half this is a guard that reds on everything.
lay_tree vacuous-cron subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/vacuous-cron/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/vacuous-cron/runs/subject.yml.all.json" || exit 1
jobs_json "self-test:success" "deployed:skipped" > "$TMP/vacuous-cron/runs/jobs.705.json" || exit 1
jobs_json "self-test:success" "deployed:skipped" > "$TMP/vacuous-cron/runs/jobs.805.json" || exit 1
run_case vacuous-cron-is-red vacuous-cron 1 "VACUOUS CRON"
run_case vacuous-cron-names-the-skip vacuous-cron 1 "SKIPPED on the cron: deployed"

lay_tree cron-buys-coverage subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/cron-buys-coverage/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/cron-buys-coverage/runs/subject.yml.all.json" || exit 1
jobs_json "live-demo:success" "self-test:skipped" > "$TMP/cron-buys-coverage/runs/jobs.705.json" || exit 1
jobs_json "self-test:success" "live-demo:skipped" > "$TMP/cron-buys-coverage/runs/jobs.805.json" || exit 1
run_case cron-buys-coverage-is-ok cron-buys-coverage 0 "ok              subject.yml"

# ── 11. A RERUN IS NOT A LAUNDER ─────────────────────────────────────────────
# Same job set on both arms and NOTHING skipped: a nightly repeat of a full run.
# Noted, never red — the pair-mate of case 10's red, differing only in whether a
# job was skipped. Subset alone reds 10 of the real tree's 29 cron'd workflows.
lay_tree rerun-cron subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/rerun-cron/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/rerun-cron/runs/subject.yml.all.json" || exit 1
jobs_json "full-suite:success" > "$TMP/rerun-cron/runs/jobs.705.json" || exit 1
jobs_json "full-suite:success" > "$TMP/rerun-cron/runs/jobs.805.json" || exit 1
run_case rerun-cron-is-noted-not-red rerun-cron 0 "ok (rerun)"

# ── 12. EVERY JOB SKIPPED STILL CONCLUDES SUCCESS ────────────────────────────
# The loudest shape: the run asserted literally nothing and GitHub called it
# success. Paired with case 10's green half, which differs only in that one job
# actually ran.
lay_tree asserted-nothing subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/asserted-nothing/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/asserted-nothing/runs/subject.yml.all.json" || exit 1
jobs_json "a:skipped" "b:skipped" > "$TMP/asserted-nothing/runs/jobs.705.json" || exit 1
jobs_json "a:success" "b:success" > "$TMP/asserted-nothing/runs/jobs.805.json" || exit 1
run_case asserted-nothing-is-red asserted-nothing 1 "ASSERTED NOTHING"

# ── 13. AN UNREADABLE JOBS PAYLOAD IS NEVER GREEN ────────────────────────────
# The jobs fixture for the scheduled winner is simply absent — the offline
# stand-in for a `gh api .../jobs` failure. It must exit 2, not fall back onto
# the ok path it was about to print. Paired with case 11, which differs only in
# that the fixture exists.
lay_tree jobs-unreadable subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/jobs-unreadable/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/jobs-unreadable/runs/subject.yml.all.json" || exit 1
run_case jobs-unreadable-is-not-green jobs-unreadable 2 "CANNOT MEASURE"

# ── 14. A CRON THAT IS THE ONLY ARM CANNOT BE REDUNDANT ──────────────────────
# No non-schedule success exists at all, so there is nothing for the cron to be a
# subset OF. Stated exemption, printed, not silent.
lay_tree only-arm subject.yml cron || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/only-arm/runs/subject.yml.schedule.json" || exit 1
runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/only-arm/runs/subject.yml.all.json" || exit 1
jobs_json "nightly:success" > "$TMP/only-arm/runs/jobs.705.json" || exit 1
run_case cron-is-only-arm-is-ok only-arm 0 "cannot be redundant"

# ── 15. THE READER DOES NOT READ ITSELF (task-c3b8d7a5e1745a17) ──────────────
# The tree carries a healthy subject AND the reader's own workflow, whose
# scheduled history is all red — the latch measured on run 36001198282. By
# default the self row is skipped and PRINTED; the pair-mate names a different
# file as self, so the same red history is read and the run reds on it. Only
# SAH_SELF differs between the two.
lay_tree self-latch subject.yml cron || exit 1
lay_tree self-latch scheduled-arm-health.yml cron || exit 1
runs_json 50 50 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/self-latch/runs/subject.yml.schedule.json" || exit 1
runs_json 50 50 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/self-latch/runs/subject.yml.all.json" || exit 1
jobs_json "nightly:success" > "$TMP/self-latch/runs/jobs.749.json" || exit 1
runs_json 8 0 8 "" > "$TMP/self-latch/runs/scheduled-arm-health.yml.schedule.json" || exit 1
runs_json 8 0 8 "" > "$TMP/self-latch/runs/scheduled-arm-health.yml.all.json" || exit 1
run_case self-row-is-not-read self-latch 0 "scheduled-arm-health.yml — NOT READ"
export SAH_SELF=not-this-tree.yml
run_case self-row-read-would-latch self-latch 1 "NEVER SUCCEEDED scheduled-arm-health.yml"
unset SAH_SELF

# ── 16. A SKIP THE CRON NEVER DECLARED IS NOT A LAUNDER ──────────────────────
# The real watcher shape (main-gate-watch, cron-overdue-probe, crown-reconcile,
# twoslash): the cron re-runs the watcher and skips a pull_request-only harness
# and a failure() reporter. Both arms execute the same job. That is a rerun.
# The pair-mate differs ONLY in the harness's `if:` — gated to
# workflow_dispatch, which a scheduled arm could have run — and stays VACUOUS,
# which is the studio-journey-smoke shape the verdict exists for.
lay_gated() {
  local label="$1" harness_if="$2"
  mkdir -p "$TMP/$label/tree/.github/workflows" "$TMP/$label/runs" || return 1
  cat > "$TMP/$label/tree/.github/workflows/subject.yml" <<YML || return 1
name: subject
on:
  schedule:
    - cron: "40 6 * * *"
  push:
    branches: [main]
  pull_request:
jobs:
  watch:
    name: watch
    if: github.event_name != 'pull_request'
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  harness:
    name: harness
    if: $harness_if
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  report:
    name: report to a human
    needs: [watch]
    if: failure() && github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/$label/runs/subject.yml.schedule.json" || return 1
  runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800     > "$TMP/$label/runs/subject.yml.all.json" || return 1
  jobs_json "watch:success" "harness:skipped" "report to a human:skipped" > "$TMP/$label/runs/jobs.705.json" || return 1
  jobs_json "watch:success" "harness:skipped" "report to a human:skipped" > "$TMP/$label/runs/jobs.805.json" || return 1
}
lay_gated excused-skip "github.event_name == 'pull_request'" || exit 1
run_case pr-only-and-reporter-skips-are-rerun excused-skip 0 "excused skips (reporter or pull_request-only, never the cron's job): harness|report to a human"
lay_gated counted-skip "github.event_name == 'workflow_dispatch'" || exit 1
run_case dispatch-gated-skip-still-vacuous counted-skip 1 "SKIPPED on the cron: harness"
lay_gated or-skip "github.event_name == 'pull_request' || github.event_name == 'schedule'" || exit 1
run_case or-gated-skip-is-not-excused or-skip 1 "SKIPPED on the cron: harness"

# ── 17. THE FILTERED LISTING LAGS; A PUSH-HEAVY FIRST PAGE HIDES THE CRON ───
# (task-1662605eac0c70ee) breakglass-watch.yml, 2026-09-24: `event=schedule`
# answered total_count=207, newest success 2026-08-23 — weeks behind the runs.
# The workflow also runs on push, so the newest 100 runs of the UNFILTERED
# listing are all push events and hold no scheduled run either. The scheduled
# success is on page 2. The base script reads only the filtered listing and
# reds STALE; this one walks the unfiltered listing and finds it.
#   green: page 2 carries a fresh scheduled success          -> ok, rescue counted
#   red:   page 2 carries only push runs, listing ends there  -> STALE, walk named
#   exit2: page 2 is needed (total_count says so) and absent  -> CANNOT MEASURE
lay_lagging() {
  local label="$1" page2="$2" total="$3"
  lay_tree "$label" subject.yml cron "*/30 * * * *" || return 1
  runs_json 207 96 0 "2026-08-23T14:29:57Z" schedule 700  > "$TMP/$label/runs/subject.yml.schedule.json" || return 1
  runs_json "$total" 100 0 "2026-09-14T20:00:00Z" push 800 > "$TMP/$label/runs/subject.yml.all.json" || return 1
  case "$page2" in
    fresh-schedule) runs_json "$total" 1 0 "2026-09-14T10:06:34Z" schedule 950 > "$TMP/$label/runs/subject.yml.all.page2.json" || return 1 ;;
    push-only)      runs_json "$total" 100 0 "2026-09-13T00:00:00Z" push 1000 > "$TMP/$label/runs/subject.yml.all.page2.json" || return 1 ;;
    absent)         : ;;
  esac
  jobs_json "watch:success" "harness:skipped" > "$TMP/$label/runs/jobs.950.json" || return 1
  jobs_json "harness:success" > "$TMP/$label/runs/jobs.899.json" || return 1
}
lay_lagging lagging-rescued fresh-schedule 300 || exit 1
run_case push-and-schedule-lagging-listing-is-ok lagging-rescued 0 "ok              subject.yml"
run_case lagging-listing-rescue-is-counted lagging-rescued 0 "+1 scheduled row(s) the filtered listing did NOT return, found in 2 page(s)"
lay_lagging lagging-confirmed push-only 200 || exit 1
run_case push-and-schedule-truly-stale-is-red lagging-confirmed 1 "confirmed against 2 page(s) of the unfiltered listing"
lay_lagging lagging-unreadable absent 300 || exit 1
run_case lagging-walk-unreadable-is-not-green lagging-unreadable 2 "CANNOT MEASURE  subject.yml — page 2"

# ── 18. THE ALLOWED SILENCE IS THE CRON'S, NOT A FLAT 21 DAYS ────────────────
# renew-mail-cert.yml, 2026-09-25: cron "17 4 1 * *", last scheduled success
# 2026-09-01T09:22:59Z, next fire 10-01. 24 days of silence is its SCHEDULE. The
# base script reds it STALE (> 21). Allowed = longest gap 31d + 48h slack = 33d.
#   green: monthly, 24d old                                -> ok
#   red:   monthly, 33d14h old (it missed 10-01)           -> STALE
#   red:   DAILY cron, same 24d-old success                -> STALE (21d floor)
#   red:   monthly AND weekly crons, same 24d-old success  -> STALE: the union is
#          the tightest schedule, gap 7d, so the floor rules
lay_monthly() {
  local label="$1" crons="$2"
  lay_tree "$label" subject.yml cron "$crons" || return 1
  runs_json 2 2 0 "2026-09-01T09:22:59Z" schedule 700 > "$TMP/$label/runs/subject.yml.schedule.json" || return 1
  runs_json 2 2 0 "2026-09-01T09:22:59Z" schedule 700 > "$TMP/$label/runs/subject.yml.all.json" || return 1
  jobs_json "renew:success" > "$TMP/$label/runs/jobs.701.json" || return 1
}
lay_monthly monthly "17 4 1 * *" || exit 1
run_case monthly-cron-24d-silence-is-ok monthly 0 "allowed 33d: cron \"17 4 1 * *\" max gap 31d + 48h slack" --now 2026-09-25T13:00:00Z
run_case monthly-cron-missed-fire-is-stale monthly 1 "STALE           subject.yml" --now 2026-10-05T00:00:00Z
lay_monthly daily-twin "17 4 * * *" || exit 1
run_case daily-cron-24d-silence-is-stale daily-twin 1 "raised to the --stale-days floor 21d" --now 2026-09-25T13:00:00Z
lay_monthly monthly-and-weekly "17 4 1 * *|0 6 * * 1" || exit 1
run_case two-crons-take-the-tightest-gap monthly-and-weekly 1 "max gap 7d + 48h slack, raised to the --stale-days floor 21d" --now 2026-09-25T13:00:00Z

# ── PER PART (PR F, the advisory fold) ───────────────────────────────────────
# A per-file gap is a per-part gap only while each cron'd file holds one part.
# A cron in the multi-part host, or a second cron in a part's own cron file,
# must REFUSE (exit 2), never score the union. Paired with the healthy one-cron
# part file, which is read and named.
fold_tree() { # fold_tree <label> <file> <'|'-crons>
  [ -n "$1" ] && [ -d "$TMP/healthy/runs" ] || return 1
  rm -rf "$TMP/$1" && cp -R "$TMP/healthy" "$TMP/$1" || return 1
  lay_tree "$1-x" "$2" cron "$3" || return 1
  cp "$TMP/$1-x/tree/.github/workflows/$2" "$TMP/$1/tree/.github/workflows/$2" || return 1
  cp "$TMP/healthy/runs/subject.yml.schedule.json" "$TMP/$1/runs/$2.schedule.json" || return 1
  cp "$TMP/healthy/runs/subject.yml.all.json" "$TMP/$1/runs/$2.all.json" || return 1
  for j in "$TMP/healthy/runs"/jobs.*.json; do
    [ -f "$j" ] || continue
    cp "$j" "$TMP/$1/runs/" || return 1
  done
}
fold_tree fold-host-cron lane-gates.yml "20 3 * * *" || exit 1
run_case per-part-host-cron-refuses fold-host-cron 2 "CANNOT MEASURE PER PART  lane-gates.yml"
fold_tree fold-two-crons deploy-harnesses.yml "20 3 * * *|41 5 * * 1" || exit 1
run_case per-part-two-crons-refuse fold-two-crons 2 "CANNOT MEASURE PER PART  deploy-harnesses.yml"
fold_tree fold-one-cron deploy-harnesses.yml "20 3 * * *" || exit 1
run_case per-part-one-cron-is-read fold-one-cron 0 "per part        deploy-harnesses.yml: one part, 1 cron"

# ── 19. A JOB THE TREE NO LONGER HAS IS JUDGED BY THE FILE THAT RAN IT ──────
# stale-verdict-watch.yml, 2026-12-12 (#36526): the newest scheduled success
# skipped "Stale verdict harness", gated pull_request-only in the file that ran,
# and the job was deleted the next day. Today's tree has no `if:` for it.
#   green: the file at the run's head_sha gates it pull_request-only -> excused, rerun
#   red:   the file at head_sha gates it workflow_dispatch-only      -> VACUOUS
#          (the studio-journey-smoke shape survives a rename or a removal)
#   red:   the file at head_sha cannot be read                       -> VACUOUS, counted, said
lay_retired() {
  local label="$1" then_if="$2" sha="abc123def4567890abc123def4567890abc12345"
  mkdir -p "$TMP/$label/tree/.github/workflows" "$TMP/$label/runs" || return 1
  cat > "$TMP/$label/tree/.github/workflows/subject.yml" <<'YML' || return 1
name: subject
on:
  schedule:
    - cron: "40 6 * * *"
  push:
    branches: [main]
jobs:
  watch:
    name: watch
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  report:
    name: report to a human
    needs: [watch]
    if: failure() && github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  if [ "$then_if" != absent ]; then
    cat > "$TMP/$label/runs/workflow.$sha.subject.yml" <<YML || return 1
name: subject
on:
  schedule:
    - cron: "40 6 * * *"
  push:
    branches: [main]
  pull_request:
jobs:
  watch:
    name: watch
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  harness:
    name: harness
    if: $then_if
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  fi
  runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 \
    | jq -c --arg sha "$sha" '.workflow_runs |= map(. + {head_sha: $sha})' > "$TMP/$label/runs/subject.yml.schedule.json" || return 1
  runs_json 6 6 0 "2026-09-14T00:00:00Z" push 800 > "$TMP/$label/runs/subject.yml.all.json" || return 1
  jobs_json "watch:success" "harness:skipped" "report to a human:skipped" > "$TMP/$label/runs/jobs.705.json" || return 1
  jobs_json "watch:success" "report to a human:skipped" > "$TMP/$label/runs/jobs.805.json" || return 1
}
lay_retired retired-pr-only "github.event_name == 'pull_request'" || exit 1
run_case retired-pr-only-job-is-rerun retired-pr-only 0 "harness [not in the tree; gate read at abc123def]"
lay_retired retired-dispatch "github.event_name == 'workflow_dispatch'" || exit 1
run_case retired-dispatch-job-still-vacuous retired-dispatch 1 "SKIPPED on the cron: harness [not in the tree; gate read at abc123def]"
lay_retired retired-unread absent || exit 1
run_case retired-job-unread-file-is-counted retired-unread 1 "could not be read — counted]"

# ── 20. A MANUAL RUN IS NOT AN ARM (2026-12-14) ─────────────────────────────
# codebase-intel.yml, run 49352586779: the cron executed "drift guard" and
# skipped "calibrate" (release + manual only, never on schedule). The newest
# non-schedule success was 49299466736, a workflow_dispatch with job=both on a
# feature branch, which executed both jobs, so the row read VACUOUS CRON. The
# cron is drift guard's only regular arm.
#   green: the only other success is a dispatch on a branch    -> ok, only arm
#   green: a push on a NON-default branch ran the same job     -> ok, only arm
#   red:   a push on main ran drift guard (the dispatch newer) -> VACUOUS, against the push
#   red:   the mutant that counts dispatch again, first fixture -> VACUOUS
lay_manual() {
  local label="$1" others="$2"
  mkdir -p "$TMP/$label/tree/.github/workflows" "$TMP/$label/runs" || return 1
  cat > "$TMP/$label/tree/.github/workflows/subject.yml" <<'YML' || return 1
name: subject
on:
  release:
    types: [published]
  schedule:
    - cron: "0 6 * * 1"
  workflow_dispatch:
jobs:
  calibrate:
    name: calibrate
    if: github.event_name == 'release' || github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
  drift:
    name: drift guard
    if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YML
  runs_json 6 6 0 "2026-09-14T00:00:00Z" schedule 700 > "$TMP/$label/runs/subject.yml.schedule.json" || return 1
  jobs_json "drift guard:success" "calibrate:skipped" > "$TMP/$label/runs/jobs.705.json" || return 1
  # The manual run is always there, newest, on a feature branch, running both.
  runs_json 1 1 0 "2026-09-14T12:00:00Z" workflow_dispatch 800 rydding/ryddetog-18 > "$TMP/$label/runs/dispatch.json" || return 1
  jobs_json "drift guard:success" "calibrate:success" > "$TMP/$label/runs/jobs.800.json" || return 1
  case "$others" in
    none)        cp "$TMP/$label/runs/dispatch.json" "$TMP/$label/runs/other.json" || return 1 ;;
    push-branch) runs_json 1 1 0 "2026-09-13T00:00:00Z" push 850 rydding/ryddetog-18 > "$TMP/$label/runs/other.json" || return 1
                 jobs_json "drift guard:success" > "$TMP/$label/runs/jobs.850.json" || return 1 ;;
    push-main)   runs_json 1 1 0 "2026-09-13T00:00:00Z" push 850 main > "$TMP/$label/runs/other.json" || return 1
                 jobs_json "drift guard:success" > "$TMP/$label/runs/jobs.850.json" || return 1 ;;
    *)           return 1 ;;
  esac
  jq -c -s '{total_count: ([.[] | (.workflow_runs // [])[]] | unique_by(.id) | length),
             workflow_runs: ([.[] | (.workflow_runs // [])[]] | unique_by(.id))}' \
    "$TMP/$label/runs/dispatch.json" "$TMP/$label/runs/other.json" > "$TMP/$label/runs/subject.yml.all.json" || return 1
  rm -f "$TMP/$label/runs/dispatch.json" "$TMP/$label/runs/other.json" || return 1
}
lay_manual manual-dispatch none || exit 1
run_case dispatch-on-branch-is-not-an-arm manual-dispatch 0 "a manual dispatch is not an arm"
lay_manual manual-push-branch push-branch || exit 1
run_case push-on-other-branch-is-not-an-arm manual-push-branch 0 "cannot be redundant"
lay_manual manual-push-main push-main || exit 1
run_case push-on-main-still-vacuous manual-push-main 1 "non-schedule run 850 executed: drift guard"

# The mutation arm: the subject with workflow_dispatch counted as an arm again
# must red the first fixture. If the edit does not land, this case fails rather
# than passing on an unmutated copy.
MUTANT="$TMP/mutant-scheduled-arm-health.sh"
sed 's/^REGULAR_EVENTS="push pull_request release"$/REGULAR_EVENTS="push pull_request release workflow_dispatch"/' "$SUBJECT" > "$MUTANT" || exit 1
# cmp: 0 = identical (the mutation did not apply), 1 = differs, >1 = cmp
# itself failed — never read as "differs".
cmp_rc=0
cmp -s "$SUBJECT" "$MUTANT" || cmp_rc=$?
if [ "$cmp_rc" -ne 1 ]; then
  CASES=$((CASES + 1))
  if [ "$cmp_rc" -eq 0 ]; then
    bad "$(printf '%-42s the mutation did not change the subject' mutant-counting-dispatch-reds)"
  else
    bad "$(printf '%-42s cmp could not compare subject and mutant (rc=%s)' mutant-counting-dispatch-reds "$cmp_rc")"
  fi
else
  REAL_SUBJECT="$SUBJECT"; SUBJECT="$MUTANT"
  run_case mutant-counting-dispatch-reds manual-dispatch 1 "non-schedule run 800 executed: calibrate|drift guard"
  SUBJECT="$REAL_SUBJECT"
fi

echo
echo "scheduled-arm-health.test.sh — $CASES cases"
harness_finish "scheduled-arm-health.test.sh"
