#!/usr/bin/env bash
# ci-paths-dispatch.sh EVENT BASE HEAD [--github-output]
#
# The Dispatch job of .github/workflows/advisory-gates.yml. For each part list
# in .github/ci-paths/ (go, doc, deploy, pipefail) it prints `<part>=true|false`:
# does the changed-file set of this event touch the part's globs?
#
#   pull_request  BASE = pull_request.base.sha, HEAD = the PR head:
#                 three-dot BASE...HEAD — the files THIS PR changes, which is
#                 what GitHub's `on.pull_request.paths` filter read.
#   push (main)   BASE = github.event.before, HEAD = github.sha: two-dot
#                 BASE..HEAD — exactly GitHub's own `on.push.paths` semantics.
#                 Every main push has its own host run that is never replaced
#                 (per-sha concurrency), so no "last run" lookup is needed.
#
# FAIL-CLOSED, every way: a zero/empty/unresolvable BASE, a BASE that is not an
# ancestor of HEAD (force push), no merge base, an EMPTY diff, a git error, an
# absent or refused list — each prints `<part>=true` for every part and says
# why. The host's jobs read the flags as `!= 'false'`, so a Dispatch job that
# fails outright (empty outputs) also runs every part.
set -uo pipefail
event="${1:-}"; base="${2:-}"; head="${3:-}"; ghout="${4:-}"
dir="${CI_PATHS_DIR:-.github/ci-paths}"
match="${CI_PATHS_MATCH:-$(dirname "$0")/ci-paths-match.sh}"
parts="go doc deploy pipefail fold"

emit() { # part value
  echo "$1=$2"
  if [ "$ghout" = "--github-output" ] && [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1=$2" >>"$GITHUB_OUTPUT"; fi
}
all_true() {
  echo "::warning title=advisory-gates dispatch ran every part::$1 — every part runs (fail-closed)."
  for p in $parts; do emit "$p" true; done
  exit 0
}

zero=0000000000000000000000000000000000000000
[ -n "$head" ] || all_true "no HEAD sha"
git cat-file -e "${head}^{commit}" 2>/dev/null || all_true "HEAD ${head} is not in this checkout"
[ -n "$base" ] && [ "$base" != "$zero" ] || all_true "no base (event=${event:-?}, base='${base}')"
if ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
  git fetch --no-tags --quiet origin "$base" 2>/dev/null || true
fi
git cat-file -e "${base}^{commit}" 2>/dev/null || all_true "base ${base} is not resolvable"

case "$event" in
  pull_request)
    git merge-base "$base" "$head" >/dev/null 2>&1 || all_true "base ${base} and head share no ancestor"
    range="${base}...${head}" ;;
  push)
    git merge-base --is-ancestor "$base" "$head" 2>/dev/null || all_true "before ${base} is not an ancestor of ${head} (force push)"
    range="${base}..${head}" ;;
  *) all_true "event '${event}' is not push or pull_request" ;;
esac

changed="$(git -c core.quotepath=false diff -z --name-only --no-renames "$range" 2>/dev/null | tr '\0' '\n')" \
  || all_true "git diff ${range} failed"
[ -n "$changed" ] || all_true "the changed-file set of ${range} is EMPTY"
echo "range: ${range} ($(printf '%s\n' "$changed" | wc -l | tr -d ' ') file(s))"

for p in $parts; do
  v="$(printf '%s\n' "$changed" | bash "$match" "$dir/$p.txt")" || v=refused
  case "$v" in
    true|false) emit "$p" "$v" ;;
    *) echo "::warning::list ${dir}/${p}.txt refused by the matcher — ${p} runs (fail-closed)"; emit "$p" true ;;
  esac
done
