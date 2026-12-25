#!/usr/bin/env bash
# dependabot-task-trailer-sweep.sh — give every open Dependabot PR its `Task:` line.
#
# Run by .github/workflows/dependabot-task-trailer.yml on main, on a schedule and by hand.
# GitHub blocks the `pull_request_target` trigger on public repositories by default, so
# nothing can do this at the moment a PR opens (last normal start: 2026-12-02).
#
# WHICH PRS: open, written by Dependabot's own bot account, from a `dependabot/` branch in
# this repository. dependabot-task-trailer.sh then decides from the live body.
#
# TWO TOKENS. GH_TOKEN reads. TRAILER_TOKEN writes, and nothing else does: GitHub starts no
# workflow for an edit made with GITHUB_TOKEN, so the task gate would stay red on a PR that
# looks repaired, and the next sweep would find nothing to do.
#
# PR TEXT IS DATA. It stays in files and quoted variables. Only PR numbers are printed.
#
# Env   REPO, GH_TOKEN, TRAILER_TOKEN (may be empty)
# Exit  0 every such PR has its line · 1 at least one still lacks it · 2 could not read
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

say() { # LEVEL TITLE TEXT: one annotation, and the same words in the run's summary
  printf '::%s title=%s::%s\n' "$1" "$2" "$3"
  printf '%s\n' "$3" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
}
cannot_read() { say error "Dependabot task line: could not read" "$1 Nothing was changed."; exit 2; }

[ -n "${REPO:-}" ] || cannot_read "REPO is not set."
TMP="$(mktemp -d "${TMPDIR:-/tmp}/trailer-sweep.XXXXXX")" || cannot_read "No temporary folder."
trap 'rm -rf "$TMP"' EXIT

# The one definition of "Dependabot's own PR". Used on the list and again on the live PR.
# shellcheck disable=SC2016  # $repo is jq's
OWN='def own: .state == "open" and .user.login == "dependabot[bot]" and .user.type == "Bot"
  and .head.repo.full_name == $repo and (.head.ref | startswith("dependabot/"));'

gh api --paginate "repos/$REPO/pulls?state=open&per_page=100" > "$TMP/list.json" \
  || cannot_read "GitHub did not give the list of open PRs."
numbers="$(jq -r --arg repo "$REPO" "$OWN"' .[] | select(own) | .number' "$TMP/list.json")" \
  || cannot_read "The list of open PRs was not in the expected form."

seen=0 added=0 missing=""
for n in $numbers; do
  gh api "repos/$REPO/pulls/$n" > "$TMP/pr.json" || cannot_read "GitHub did not give PR #$n."
  verdict="$(jq -r --arg repo "$REPO" "$OWN"' own' "$TMP/pr.json")" || cannot_read "PR #$n was not in the expected form."
  [ "$verdict" = true ] || continue
  seen=$((seen + 1))
  rc=0
  ACTOR="$(jq -r '.user.login' "$TMP/pr.json")" HEAD_REF="$(jq -r '.head.ref' "$TMP/pr.json")" \
    PR_BODY="$(jq -r '.body // ""' "$TMP/pr.json")" \
    bash "$HERE/dependabot-task-trailer.sh" > "$TMP/body.txt" 2> "$TMP/why.txt" || rc=$?
  case "$rc" in
    0) ;;
    4) continue ;;
    *) cannot_read "The decision for PR #$n ended with code $rc." ;;
  esac
  if [ -z "${TRAILER_TOKEN:-}" ]; then
    missing="$missing #$n"
  elif jq -Rs '{body: .}' "$TMP/body.txt" | GH_TOKEN="$TRAILER_TOKEN" gh api -X PATCH "repos/$REPO/pulls/$n" --input - > "$TMP/answer.json"; then
    added=$((added + 1))
    echo "PR #$n got its Task: line. The edit starts the task check."
  else
    missing="$missing #$n"
  fi
done

if [ -n "$missing" ]; then
  if [ -z "${TRAILER_TOKEN:-}" ]; then
    say error "Dependabot task line: the token is missing" "These Dependabot PRs have no Task: line and cannot merge:$missing. Nothing was changed, because the repository secret DEPENDABOT_TRAILER_TOKEN is not set. It is a token that may write pull requests in this repository. Until it is set, add the line to each PR by hand."
  else
    say error "Dependabot task line: the edit was refused" "These Dependabot PRs still have no Task: line and cannot merge:$missing. GitHub refused the edit. Check that the secret DEPENDABOT_TRAILER_TOKEN has not expired and may write pull requests."
  fi
  exit 1
fi
text="$seen open Dependabot PR(s); $added got a Task: line now, the rest already had one."
[ -n "${TRAILER_TOKEN:-}" ] || text="$text The secret DEPENDABOT_TRAILER_TOKEN is not set, so the next PR that needs a line will not get one."
say notice "Dependabot task line" "$text"
