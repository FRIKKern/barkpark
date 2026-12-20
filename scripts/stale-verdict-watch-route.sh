#!/usr/bin/env bash
# stale-verdict-watch-route.sh — turn scripts/stale-verdict-watch.sh's rc into A
# JOB'S verdict, so that "a conflicted PR is asserting a stale green" and "this
# watch could not look" red under DIFFERENT check-run names.
#
# WHY THIS FILE EXISTS (task-bc902e08cdfd2ee7)
#
# stale-verdict-watch.sh defines ten outcomes. Until this split, .github/
# workflows/stale-verdict-watch.yml mapped EIGHT of them — 1, 3, 4, 5, 6, 7, 9
# and the undefined catch-all — to `exit 1` inside ONE step of ONE job named
# `Stale verdict watch`. So these two rendered identically:
#
#   rc 1  a CONFLICTING pull request is asserting a green required verdict main
#         has moved past. The watch LOOKED and found a real stale green. Remedy:
#         rebase or close a NAMED pull request, now.
#   rc 6  UNREACHABLE — the pull-request list could not be read at all. The watch
#         could not look. Remedy: nothing; the next scheduled run clears it, and
#         only a 6 that PERSISTS is anybody's work.
#
# MEASURED, not assumed: run 34589487018 (2026-09-11T10:29:43Z, main) emitted
# "UNREACHABLE — the pull-request list could not be read after 3 attempt(s), so
# this run classified nothing", exited 6, and appears in `gh run list --workflow
# stale-verdict-watch.yml --branch main` as the name `Stale verdict watch` with
# conclusion `failure` — character for character what an rc-1 CONFLICTING
# verdict produces. An operator reading the run list could not tell "go fix a
# pull request" from "wait 30 minutes" without opening the log.
#
# The split is a JOB split, never a `|| true`: a watch that could not look must
# never report success. On a read fault the WORKFLOW RUN still fails — the fault
# job carries the red — and the `Stale verdict watch` job is SKIPPED rather than
# green, because "this run has no population" must not render as "no pull
# request is asserting a stale green".
#
# WHY A SCRIPT AND NOT A `case` INLINE IN THE YAML
#
# A routing table living in a `run:` block cannot be driven by a harness: you
# cannot force rc=6 and rc=1 on a YAML expression without GitHub. Here both jobs
# shell THIS file, and scripts/stale-verdict-watch.test.sh §(m) runs it once per
# (role, rc) pair and asserts exactly which role reds — the forced-both-ways
# proof, offline, with no GitHub in the loop.
#
# CONTRACT
#   stale-verdict-watch-route.sh fault   <rc>   # the read-fault job's classifier
#   stale-verdict-watch-route.sh verdict <rc>   # the staleness job's classifier
#
#   THE READ-FAULT SET is 3 4 5 6 7 — and 9. Every one of them is a run that
#   holds NO verdict about the pull requests: 3 could not read the spec or the
#   list, 4 read the payload and could not compute from it, 5 read the
#   population and classified not one row, 6 never read the list at all, 7 read
#   the list and not main's history, 9 refused before issuing a rollup budget it
#   could not afford. None of them names a pull request a human must go touch.
#
#   THE VERDICT SET is 0 1 2 8 10 — every run that DID look. 0 clean, 1 a
#   novel stale green on an open PR (WARNING, filed to a human), 2 partial coverage (warning, not a green claim
#   about the unread rows), 8 BASELINE DRIFT (the pin outlived the debt; the
#   remedy is to delete a line from scripts/stale-verdict-watch.baseline, which
#   is the opposite of 1's remedy and so gets its own sentence rather than the
#   old "not a verdict it defines" catch-all), 10 AGED CONFLICT (a CONFLICTING
#   pull request no pin covers has sat unrebased past the age bound, or its
#   age could not be read — task-87f845f92d7884c8).
#
# AN OPEN PULL REQUEST'S STALE VERDICT DOES NOT RED MAIN (task-5d9df81856003c08).
# This job runs on a schedule, so its check run lands on MAIN'S HEAD COMMIT.
# Until this change rc 1 and rc 10 exited 1 there, and main's head read red
# because a CONFLICTING pull request had not been rebased yet (run
# 50664646797: #37316, 21 minutes old). Nothing on main was broken, and a red
# main that does not mean "main is broken" teaches the fleet to ignore red
# main. rc 1 and rc 10 are facts about OPEN PULL REQUESTS, so they now exit 0
# with a WARNING annotation that names the rc, and the workflow's
# `Report stale-verdict-watch scream to a human` job files each such PR under
# its own CI_FAILURE_KEY stale-verdict-watch-pr-<n> (scripts/stale-verdict-
# watch-file.sh) on every main read, rather than on this job's failure. The detection is unchanged; only where it is reported moved.
# rc 8 STILL reds: BASELINE DRIFT is a wrong line in a file committed to main,
# which is main's own fault. The read faults still red on the sibling job.
#
# A GREEN CHECK RUN IS rc 0, 1, 2 OR 10, AND IT SAYS WHICH (task-87f845f92d7884c8).
# Until this, rc 2 exited 0 with an untitled `::warning::` and rc 0 printed a
# plain line, so a reader holding only the check run's conclusion was holding
# "0 or 2" — the scheduled run's rc had to be read out of the LOG. Now EVERY
# verdict-role rc emits exactly ONE annotation whose title carries the rc
# (`title=stale-verdict-watch rc=N …`) at a level that differs between the
# greens: rc 0 is a `notice`, rc 1/2/10 a `warning`, rc 8 an `error`. Annotations
# are part of the check run itself — the run page lists them and
# `gh api repos/<o>/<r>/check-runs/<id>/annotations` returns them — so rc 2 is
# distinguishable from rc 0 without opening a log. The same rc heads the job
# summary when GITHUB_STEP_SUMMARY is set. Why not a distinct CONCLUSION: an
# Actions job can only conclude success/failure/cancelled/skipped, and making
# rc 2 a failure would red main every time GitHub is slow to compute
# mergeability — the transient the rc-2 arm exists to NOT scream about. Why not
# a dynamic job name: `Stale verdict watch` keeps the name it has always
# published (the workflow's own rule), and a name carrying the rc would be a
# new check-run name per outcome.
#
#   role=fault:   a read-fault rc -> exit 1 with that class's sentence.
#                 A verdict rc -> exit 0: the read had a population, and whether
#                 a stale green is in it is the sibling job's subject.
#                 Any other rc -> exit 1: an rc stale-verdict-watch.sh does not
#                 define is a fault OF THE INSTRUMENT, which is this job's.
#   role=verdict: 0 -> exit 0 (notice) · 1 -> exit 0 (warning: NOVEL STALE
#                 GREEN on an open PR) · 2 -> exit 0 (warning) ·
#                 8 -> exit 1 (BASELINE DRIFT) · 10 -> exit 0 (warning: AGED
#                 CONFLICT on an open PR).
#                 A read-fault rc -> exit 1 as a ROUTING ERROR: the workflow's
#                 job-level `if:` is supposed to SKIP this job on one, so
#                 reaching here means the wiring drifted. It reds rather than
#                 guessing.
#                 Empty/undefined rc -> exit 1 CANNOT READ, never a silent 0.
#
# bash 3.2 compatible (macOS system bash): no `${var@Q}`, no associative arrays.
set -uo pipefail

usage() {
  echo "usage: stale-verdict-watch-route.sh <fault|verdict> <rc> [healed]" >&2
  echo "  rc is scripts/stale-verdict-watch.sh's exit code; see its EXIT CODES header" >&2
}

if [ "$#" -ne 2 ] && [ "$#" -ne 3 ]; then
  echo "CANNOT READ: stale-verdict-watch-route.sh needs two or three arguments, got $#" >&2
  usage
  exit 1
fi

role="$1"
rc="$2"
# THE HEALED COUNT (task-5d9df81856003c08). Optional, and the workflow always
# passes it to the verdict role: scripts/stale-verdict-watch.sh lets rc 1 and
# rc 10 win the exit code over a HEALED pin (rc 8), and rc 1/10 no longer red.
# So the verdict role reds on healed > 0 WHATEVER the rc — BASELINE DRIFT is a
# stale line in a file committed to main, and an open PR must not hide it.
# Present but empty or not a number is CANNOT READ, never zero.
healed_given=no healed=""
if [ "$#" -eq 3 ]; then healed_given=yes healed="$3"; fi

# The job-summary headline. Best effort: a summary that cannot be written
# changes no exit code — the annotation is the channel the harness asserts.
headline() { # <text>
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
  { echo "## Stale verdict watch: $1"; echo; } >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true
}

# An rc that is not a plain non-negative integer is never a verdict. `''` is the
# shape a missing `needs.<job>.outputs.rc` takes when the upstream job died
# before its step wrote GITHUB_OUTPUT — the one case where a blank must not read
# as a zero.
case "$rc" in
  ''|*[!0-9]*)
    echo "::error::CANNOT READ — stale-verdict-watch.sh's exit code did not reach this job (rc='$rc'). The upstream job died before it published one; this is not a verdict about the pull requests and is not a pass."
    exit 1
    ;;
esac

case "$role" in
  fault)
    case "$rc" in
      3)
        echo "::error::CONFIGURATION FAULT — this run's credential cannot read the pull-request list, or the required-check spec is unreadable. A watch that cannot read what it watches must not report success. THIS IS NOT A STATEMENT ABOUT ANY PULL REQUEST: the sibling check run 'Stale verdict watch' is SKIPPED for this run precisely because no population was adjudicated."
        exit 1
        ;;
      4)
        echo "::error::COMPUTE FAULT — the pull-request list WAS read and the verdict could not be computed from it (malformed payload, or jq could not run). This is not a credential fault: the read succeeded. See the byte count in the log above. No pull request is named by this red."
        exit 1
        ;;
      5)
        echo "::error::BLIND RUN — the pull-request list WAS read and NOT ONE row could be classified: every open row's mergeability was still UNKNOWN after re-polling, so this verdict covers zero pull requests. It is not a green, and this run fails rather than reporting one. GitHub computes mergeability lazily and invalidates it behind a merge, so this is usually TRANSIENT: the next scheduled run re-reads the population and clears this by itself, with nobody touching anything. A 5 that PERSISTS across runs means the read itself is broken — look at the poll budget and the token, not at the pull requests."
        exit 1
        ;;
      6)
        echo "::error::UNREACHABLE — the pull-request list could not be read after every attempt, so this run classified ZERO rows and does not know how many pull requests exist. This is not a green: no population was ever read. It is usually TRANSIENT (rate limit, or Actions transport) and the next scheduled run clears it by itself. A 6 that PERSISTS is the token or the poll budget, not the pull requests."
        exit 1
        ;;
      7)
        echo "::error::DISTANCE UNREADABLE — the pull requests WERE read and main's commit history was NOT, so no staleness distance exists this run and no row can be called stale or clean. This is not a credential fault on the pull-request read: that read worked. Look at the commits API, not at the PR list."
        exit 1
        ;;
      9)
        echo "::error::ROLLUP BUDGET EXCEEDED — more CONFLICTING pull requests need a status rollup than --rollup-max allows, so this run refused BEFORE issuing them rather than re-creating the timeout that made this watch blind. This is not a green and not a pass: the population was read, the conflicted set is too large to adjudicate within budget, and the log above names the count and the cap. REMEDY: drain the conflicted population, or raise --rollup-max deliberately with a measurement behind it."
        exit 1
        ;;
      0|1|2|8|10)
        echo "the watch looked (stale-verdict-watch.sh rc=$rc). Whether a conflicted pull request is asserting a stale green is the 'Stale verdict watch' check run's subject, not this one's."
        exit 0
        ;;
      *)
        echo "::error::INSTRUMENT FAULT — stale-verdict-watch.sh exited $rc, which is not one of the outcomes its EXIT CODES header defines. An undefined rc is a fault of the instrument, so it reds HERE and not on the sibling."
        exit 1
        ;;
    esac
    ;;
  verdict)
    if [ "$healed_given" = yes ]; then
      case "$healed" in
        ''|*[!0-9]*)
          echo "::error title=stale-verdict-watch healed count unreadable::CANNOT READ — the healed count did not reach this job (healed='$healed'). Without it a BASELINE DRIFT could hide behind an open PR's rc, so this is not a pass."
          exit 1
          ;;
      esac
      case "$rc" in
        0|1|2|10)
          if [ "$healed" -gt 0 ]; then
            # The rc's own arm below still prints its one rc-titled annotation,
            # so the open-PR finding is not lost under this red.
            bash "$0" verdict "$rc" || true
            headline "BASELINE DRIFT under rc=$rc (healed $healed)"
            echo "::error title=stale-verdict-watch BASELINE DRIFT under rc=$rc::BASELINE DRIFT — $healed pinned entr$( [ "$healed" = 1 ] && echo y || echo ies ) in scripts/stale-verdict-watch.baseline no longer reported, and rc=$rc won the exit code. This is a stale line in a file committed to MAIN, so it reds main whatever an open pull request is doing. REMEDY: delete the healed line the log names."
            exit 1
          fi
          ;;
      esac
    fi
    case "$rc" in
      0)
        headline "rc=0 CLEAN"
        echo "::notice title=stale-verdict-watch rc=0 CLEAN::no conflicted pull request is asserting a green required verdict the pinned baseline does not already cover, and none is past the age bound. Every row was classified."
        exit 0
        ;;
      1)
        headline "rc=1 NOVEL STALE GREEN (an open pull request, not main)"
        echo "::warning title=stale-verdict-watch rc=1 NOVEL STALE GREEN - an open PR, main is not red::A CONFLICTING pull request is asserting a green required verdict main has moved past. It re-dispatches nothing, so this cannot clear itself: rebase or close the PRs named in the 'Stale verdict watch read fault' job's summary and log. This is a fact about an OPEN PULL REQUEST, not about main, so this check run does not red main's commit; 'Report stale-verdict-watch scream to a human' files each such PR under its own issue, CI_FAILURE_KEY stale-verdict-watch-pr-<n>, and closes it when that PR clears."
        exit 0
        ;;
      2)
        headline "rc=2 PARTIAL (green, and NOT rc 0)"
        echo "::warning title=stale-verdict-watch rc=2 PARTIAL - this green is NOT rc 0::rows were still mergeable=UNKNOWN after re-polling. That is a SILENCE, not a green — those rows are named in the log above and will be re-read on the next run."
        exit 0
        ;;
      8)
        headline "rc=8 BASELINE DRIFT"
        echo "::error title=stale-verdict-watch rc=8 BASELINE DRIFT::BASELINE DRIFT — no novel row, and at least one PINNED entry in scripts/stale-verdict-watch.baseline is no longer reported. The debt shrank and the committed file did not. REMEDY: delete the healed line from the baseline. This is the OPPOSITE of the rc-1 remedy: nobody needs to touch a pull request."
        exit 1
        ;;
      10)
        headline "rc=10 AGED CONFLICT (an open pull request, not main)"
        echo "::warning title=stale-verdict-watch rc=10 AGED CONFLICT - an open PR, main is not red::AGED CONFLICT — a CONFLICTING pull request that no pin covers has sat unrebased past the age bound, or its age could not be read (which fails closed). The age is measured from the head's own timestamp, so it is an UPPER bound on how long it has conflicted. REMEDY: rebase or close the PR named in the log, or pin it with a written reason. It cannot clear itself: a conflicted PR only gets older. This is a fact about an OPEN PULL REQUEST, not about main, so this check run does not red main's commit; 'Report stale-verdict-watch scream to a human' files each such PR under its own issue, CI_FAILURE_KEY stale-verdict-watch-pr-<n>, and closes it when that PR clears."
        exit 0
        ;;
      3|4|5|6|7|9)
        echo "::error title=stale-verdict-watch ROUTING ERROR::ROUTING ERROR — rc=$rc is a READ FAULT and this job's \`if:\` is supposed to SKIP it on one, leaving the scream to the 'Stale verdict watch read fault' check run. Reaching here means .github/workflows/stale-verdict-watch.yml's job wiring drifted from scripts/stale-verdict-watch.test.sh section (m). Reds rather than reporting a verdict it does not have."
        exit 1
        ;;
      *)
        echo "::error::stale-verdict-watch.sh exited $rc, which is not a verdict it defines"
        exit 1
        ;;
    esac
    ;;
  *)
    echo "CANNOT READ: unknown role '$role' — expected 'fault' or 'verdict'" >&2
    usage
    exit 1
    ;;
esac
