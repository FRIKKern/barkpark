#!/usr/bin/env bash
# doc-latest-check.sh SHA [--github-output]
#
# "Doc: newer doc commit on main?" in advisory-gates.yml, push to main only.
# Every main push has its own host run (per-sha, never replaced), so Doc no
# longer collapses to the newest push. Without this job up to 9 Doc runs were
# alive at once (measured over 14 days, PLAN-v2). This job lets an OLDER push
# skip Doc when a NEWER first-parent commit on main will run Doc itself.
#
# Walks `git rev-list --first-parent SHA..origin/main` (first parent only:
# commits on merged PR branches never had a run of their own, REVIEW-v2 #7).
# A newer commit C supersedes SHA when C's OWN first-parent diff (C^1..C)
# touches C's .github/ci-paths/doc.txt (read from C's tree, matched with
# scripts/ci-paths-match.sh) and C's message carries no skip-ci marker.
# Prints superseded=true|false and by=<sha>.
#
# FAIL-OPEN TO RUNNING DOC: any git error, SHA not on main's first-parent
# line, an unreadable list — superseded=false, Doc runs. The host reads
# `superseded != 'true'`, so this job failing outright also runs Doc.
set -uo pipefail
sha="${1:-}"; ghout="${2:-}"
match="${CI_PATHS_MATCH:-$(dirname "$0")/ci-paths-match.sh}"
tip="${DOC_LATEST_TIP:-origin/main}"
emit() {
  echo "superseded=$1"; echo "by=$2"
  if [ "$ghout" = "--github-output" ] && [ -n "${GITHUB_OUTPUT:-}" ]; then
    { echo "superseded=$1"; echo "by=$2"; } >>"$GITHUB_OUTPUT"
  fi
}
run_doc() { echo "Doc runs on ${sha:-?}: $1"; emit false ""; exit 0; }

[ -n "$sha" ] || run_doc "no sha"
if [ -z "${DOC_LATEST_NO_FETCH:-}" ]; then
  git fetch --no-tags --quiet origin "+refs/heads/main:refs/remotes/origin/main" 2>/dev/null || run_doc "git fetch of main failed"
fi
git merge-base --is-ancestor "$sha" "$tip" 2>/dev/null || run_doc "${sha} is not an ancestor of ${tip}"
newer="$(git rev-list --first-parent --reverse "${sha}..${tip}" 2>/dev/null)" || run_doc "git rev-list failed"
[ -n "$newer" ] || run_doc "no newer commit on main"
# sha itself must sit on the first-parent line of the tip, or the walk above
# lists commits whose runs never judged this one's successor chain.
fp="$(git rev-list --first-parent "${sha}^..${tip}" 2>/dev/null)" || run_doc "git rev-list --first-parent failed"
full="$(git rev-parse "$sha" 2>/dev/null)" || run_doc "cannot resolve ${sha}"
grep -qx -- "$full" <<<"$fp" || run_doc "${sha} is not on ${tip}'s first-parent line"

tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
for c in $newer; do
  msg="$(git log -1 --format=%B "$c" 2>/dev/null)" || run_doc "cannot read ${c}"
  if grep -qiE '\[(skip ci|ci skip|no ci|skip actions|actions skip)\]|^skip-checks: *true' <<<"$msg"; then
    continue
  fi
  git show "${c}:.github/ci-paths/doc.txt" >"$tmp" 2>/dev/null || continue
  files="$(git -c core.quotepath=false diff -z --name-only --no-renames "${c}^1" "$c" 2>/dev/null | tr '\0' '\n')" || continue
  [ -n "$files" ] || continue
  if [ "$(printf '%s\n' "$files" | bash "$match" "$tmp" 2>/dev/null)" = true ]; then
    echo "::notice title=Doc superseded::Doc skipped on ${sha}: superseded by ${c}, a newer first-parent main commit that touches the Doc list; its own run (per-sha, never replaced) runs Doc."
    emit true "$c"
    exit 0
  fi
done
run_doc "no newer first-parent commit touches the Doc list"
