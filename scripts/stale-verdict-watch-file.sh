#!/usr/bin/env bash
# stale-verdict-watch-file.sh — file each stale or aged OPEN pull request to a
# human under ITS OWN issue, and close the issue of every one that has cleared.
#
# WHY THIS EXISTS (task-5d9df81856003c08)
#
# rc 1 (NOVEL STALE GREEN) and rc 10 (AGED CONFLICT) are facts about open pull
# requests. They used to fail `Stale verdict watch`, whose check run lands on
# main's head commit, so an unrebased PR turned main red (run 50664646797,
# #37316). They no longer fail it, and this file is the page that replaces the
# red. It must actually WRITE, and one key for every PR did not:
#
#   scripts/file-ci-failure-issue.sh stops writing once an issue has escalated
#   after 3 repeats, and nothing closed the shared key on a clean read. #37291
#   `CI failure: stale-verdict-watch-main [ESCALATED after 3 repeats]` was open
#   from 08:40Z on 2026-12-20, and the reporter on run 50664646797 logged "no
#   comment appended" for #37316. One escalated issue swallowed every later PR.
#
# So the key is PER PULL REQUEST (`stale-verdict-watch-pr-<n>`). A PR that
# goes stale opens its own assigned issue; one that STAYS stale escalates its
# own issue and nobody else's. And the key is RESOLVED on the first main read
# where that PR no longer reports, so a PR that goes stale again later opens a
# fresh issue instead of hitting an old escalated latch.
#
# THE FILER READS EVERY PAGE. The FILING goes through
# scripts/file-ci-failure-issue.sh, which finds a per-PR issue past the newest
# 100 open ci-failure issues (task-58e95d67f56b86fb), up to its 2000-issue
# cap. One exception, kept on purpose: a report does not reuse an ESCALATED
# issue behind the newest 100, it files a fresh one, so an old escalation
# cannot silence the key. --resolve closes either kind.
#
# RESOLVE ONLY WHAT THE READ SAW. A PR whose mergeability stayed UNKNOWN is
# never resolved: a row the run could not classify did not clear. A PR that
# is not open at all (closed or merged) is resolved: it cannot be stale.
#
# CONTRACT
#   stale-verdict-watch-file.sh <report> <novel> <aged> <unknown>
#     report   `ok` when the watch wrote its report (scripts/stale-verdict-
#              watch.sh SVW_REPORT_FILE). Anything else refuses, loudly, with
#              ZERO writes: an empty novel list from a missing report would
#              otherwise close every open per-PR issue.
#     novel, aged, unknown   space-separated PR numbers (each may be empty)
#   Env: GITHUB_TOKEN GITHUB_REPOSITORY [GITHUB_API_URL GITHUB_SERVER_URL]
#        SVW_FILER (default: scripts/file-ci-failure-issue.sh next to this file)
#   Exit 0 = every filing and every resolve was delivered; 1 = at least one
#   was not (each failure is its own ::error::), or the input was unusable.
#
# bash 3.2 compatible.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
filer="${SVW_FILER:-$here/file-ci-failure-issue.sh}"
prefix="stale-verdict-watch-pr-"

die() { printf '::error title=stale-verdict-watch per-PR filing not delivered::%s\n' "$1" >&2; exit 1; }

[ "$#" -eq 4 ] || die "usage: $0 <report> <novel> <aged> <unknown> — got $# argument(s)"
report="$1" novel="$2" aged="$3" unknown="$4"
[ "$report" = ok ] || die "the watch's report did not reach this job (report='$report'). Filing nothing and resolving nothing: an empty list from a missing report would close every open per-PR issue."
for list in "$novel" "$aged" "$unknown"; do
  case " $list " in *[!0-9\ ]*) die "a PR list is not space-separated numbers: '$list'" ;; esac
done
[ -n "${GITHUB_TOKEN:-}" ] || die "GITHUB_TOKEN is empty — this step needs \`issues: write\` and GITHUB_TOKEN (not GH_TOKEN) in its env"
[ -n "${GITHUB_REPOSITORY:-}" ] || die "GITHUB_REPOSITORY is empty"
[ -f "$filer" ] || die "the filer $filer does not exist"
command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"

api_url="${GITHUB_API_URL:-https://api.github.com}"
server_url="${GITHUB_SERVER_URL:-https://github.com}"
repo="$GITHUB_REPOSITORY"
fail=0

in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }

flagged=""
for n in $novel $aged; do in_list "$n" "$flagged" || flagged="$flagged $n"; done

# ── 1. FILE every flagged PR under its own key ──────────────────────────────
for n in $flagged; do
  why=""
  in_list "$n" "$novel" && why="it is CONFLICTING and still shows a green required verdict that main has moved past. A conflicted pull request re-dispatches nothing, so that green describes a tree that no longer exists."
  if in_list "$n" "$aged"; then
    [ -n "$why" ] && why="$why Also: "
    why="${why}it has been CONFLICTING, unrebased, for longer than the 6 h bound (or its age could not be read, which fails closed)."
  fi
  detail="$(printf '**Pull request #%s needs a human:** %s\n\n%s/%s/pull/%s\n\nRemedy: rebase it, or close it — or pin it in `scripts/stale-verdict-watch.baseline` with a written reason. The summary of the `Stale verdict watch read fault` job names how far behind main its verdict is.\n\nThis is a fact about an OPEN pull request, so it does not red main. This issue is keyed to #%s alone and closes itself on the first main read where #%s no longer reports.' \
    "$n" "$why" "$server_url" "$repo" "$n" "$n" "$n")"
  if CI_FAILURE_KEY="$prefix$n" CI_FAILURE_DETAIL="$detail" bash "$filer"; then
    echo "filed: #$n under $prefix$n"
  else
    echo "::error::filing #$n under $prefix$n was NOT delivered (the filer's error is above)" >&2
    fail=1
  fi
done

# ── 2. RESOLVE every open per-PR issue whose PR has cleared ─────────────────
# Two issues can exist per PR: `CI failure: <key>` (label ci-failure), and,
# once the filer has escalated it after 3 repeats, `CI escalation: <key>`
# (label ci-escalation). Both close when the PR clears. Every page is read:
# the repository carries more than 100 open ci-failure issues.
body="$(mktemp)"; trap 'rm -f "$body"' EXIT
gh_api() { # <method> <path> [json] -> HTTP status; response in $body
  local args=(-sS -o "$body" -w '%{http_code}' --connect-timeout 10 --max-time 30
    -X "$1" -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json"
    -H "X-GitHub-Api-Version: 2022-11-28")
  [ -n "${3:-}" ] && args+=(-H "Content-Type: application/json" -d "$3")
  curl "${args[@]}" "$api_url$2" 2>/dev/null || printf '000'
}
list_open() { # <label> <title prefix> <title suffix regex> -> "<pr> <issue>" lines
  local page=1 status rows
  while [ "$page" -le 20 ]; do
    status="$(gh_api GET "/repos/$repo/issues?state=open&labels=$1&per_page=100&page=$page")"
    [ "$status" = 200 ] || die "listing open $1 issues returned HTTP $status (page $page), so no cleared PR could be resolved: $(head -c 300 "$body")"
    rows="$(jq -r --arg p "$2" --arg sfx "$3" '
      if type == "array" then .[] | select(has("pull_request") | not) | . as $i | (.title // "")
        | select(startswith($p)) | ltrimstr($p) | capture("^(?<n>[0-9]+)" + $sfx + "$")?
        | "\(.n) \($i.number)"
      else error("expected an issue list") end' "$body" 2>/dev/null)" \
      || die "could not parse the open $1 issue list (page $page)"
    [ -n "$rows" ] && printf '%s\n' "$rows"
    [ "$(jq 'length' "$body")" -lt 100 ] && return 0
    page=$((page + 1))
  done
  die "more than 20 pages of open $1 issues — refusing to resolve from a partial list"
}
cleared() { # <pr> -> true when this read says the PR has cleared
  in_list "$1" "$flagged" && return 1
  if in_list "$1" "$unknown"; then
    echo "kept: #$1 — its mergeability stayed UNKNOWN this run, so it did not clear"
    return 1
  fi
  return 0
}
failure_rows="$(list_open ci-failure "CI failure: $prefix" "( \\[ESCALATED.*)?")" || exit 1
escalation_rows="$(list_open ci-escalation "CI escalation: $prefix" "")" || exit 1

seen=""
while read -r n _issue; do
  [ -n "${n:-}" ] || continue
  in_list "$n" "$seen" && continue
  seen="$seen $n"
  cleared "$n" || continue
  detail="$(printf 'Cleared: the main read in workflow run %s no longer reports #%s as a stale green or an aged conflict (rebased, refreshed, closed or pinned). Closing; if #%s goes stale again, a fresh issue opens.' \
    "${GITHUB_RUN_ID:-?}" "$n" "$n")"
  if CI_FAILURE_KEY="$prefix$n" CI_FAILURE_DETAIL="$detail" bash "$filer" --resolve; then
    echo "resolved: $prefix$n"
  else
    echo "::error::resolving $prefix$n was NOT delivered (the filer's error is above)" >&2
    fail=1
  fi
done <<<"$failure_rows"

while read -r n issue; do
  [ -n "${n:-}" ] || continue
  cleared "$n" >/dev/null || continue
  msg="$(jq -n --arg b "Cleared: #$n no longer reports as a stale green or an aged conflict (workflow run ${GITHUB_RUN_ID:-?}). Closing this escalation with its \`CI failure: $prefix$n\` issue." '{body: $b}')"
  status="$(gh_api POST "/repos/$repo/issues/$issue/comments" "$msg")"
  if [ "$status" = 201 ] && [ "$(gh_api PATCH "/repos/$repo/issues/$issue" '{"state":"closed","state_reason":"completed"}')" = 200 ]; then
    echo "closed escalation issue #$issue ($prefix$n)"
  else
    echo "::error::closing escalation issue #$issue for $prefix$n was NOT delivered: $(head -c 300 "$body")" >&2
    fail=1
  fi
done <<<"$escalation_rows"

exit "$fail"
