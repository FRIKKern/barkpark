#!/usr/bin/env bash
# Publish the precompiled build of one commit as the GitHub release build-<sha>.
#
# A published release is never changed and never deleted, so this also works when
# GitHub locks published releases ("immutable releases"). A rerun that finds the
# release complete uploads nothing. Otherwise the files go into a draft, and the
# draft is published by its id once it holds every file. A failed attempt can
# leave an unfinished draft behind; it is left alone, since nobody but the
# repository's own people can see it.
#
# `gh release create` without --draft is not used: it deletes the release when
# the answer to its publish call is lost, even if the release was published.
#
# Usage: GITHUB_REPOSITORY=owner/repo bash scripts/release-prebuilt.sh <sha> <file>...
# Env:   GH_BIN (default "gh"; the selftest points it at a stub), GH_RETRY_*
set -euo pipefail

[ "$#" -ge 2 ] || { echo "usage: release-prebuilt.sh <sha> <file>..." >&2; exit 2; }
SHA="$1"; shift
REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
TAG="build-$SHA"
GH="${GH_BIN:-gh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

NAMES=()
for file in "$@"; do NAMES+=("$(basename "$file")"); done

# Prints the answer of one GET. 0 = answered, 4 = GitHub says 404, 1 = no answer
# after five tries. A failure is never read as "there is no release".
read_api() {
  local try out
  for try in 1 2 3 4 5; do
    if out="$("$GH" api "$@" 2>"$ERR")"; then printf '%s\n' "$out"; return 0; fi
    if grep -q 'HTTP 404' "$ERR"; then return 4; fi
    echo "[release-prebuilt] read $try/5 failed: $(tail -n 1 "$ERR")" >&2
    sleep $((${GH_RETRY_BASE_SLEEP:-5} * try))
  done
  return 1
}

# 0 = published with every file, 4 = not published, 1 = GitHub did not answer,
# 3 = published without every file. The tags endpoint only answers for a
# published release; its first line must still say so.
published() {
  local found name rc=0
  found="$(read_api "repos/$REPO/releases/tags/$TAG" \
    --jq '"draft=\(.draft)", (.assets[] | select(.state == "uploaded") | .name)')" || rc=$?
  [ "$rc" -eq 0 ] || return "$rc"
  if [ "$(head -n 1 <<<"$found")" != "draft=false" ]; then
    echo "[release-prebuilt] unexpected answer for $TAG: $(head -n 1 <<<"$found")" >&2
    return 1
  fi
  for name in "${NAMES[@]}"; do
    if ! grep -Fxq -- "$name" <<<"$found"; then
      echo "[release-prebuilt] $TAG is published without $name. A published release is not changed; boxes compile this commit themselves." >&2
      return 3
    fi
  done
}

# The id of a draft for this tag that holds every file, or nothing.
complete_draft() {
  local lines id files name
  lines="$(read_api --paginate "repos/$REPO/releases?per_page=100" \
    --jq ".[] | select(.draft and .tag_name == \"$TAG\") | \"\(.id) \([.assets[] | select(.state == \"uploaded\") | .name] | join(\" \")) \"")" || return 1
  while read -r id files; do
    [ -n "$id" ] || continue
    for name in "${NAMES[@]}"; do
      case " $files " in *" $name "*) ;; *) continue 2 ;; esac
    done
    echo "$id"
    return 0
  done <<<"$lines"
}

rc=0; published || rc=$?
case "$rc" in
  0) echo "[release-prebuilt] $TAG is already published with all $# files; nothing uploaded"; exit 0 ;;
  4) ;;
  *) exit 1 ;;
esac

draft="$(complete_draft)"
if [ -z "$draft" ]; then
  bash "$HERE/gh-retry.sh" release create "$TAG" --draft \
    --title "build $SHA" \
    --notes "Precompiled api/_build/prod for $SHA (elixir/otp pinned via .tool-versions). Consumed ONLY by scripts/fetch-prebuilt.sh, reached from scripts/apply-update.sh on the bp-cloud freshen/rebuild path for SINGLE-CHECKOUT boxes. Blue/green SLOT boxes (guerrilla included) NEVER consume it: fetch-prebuilt.sh exits 3 when the checkout has a .slots dir, and deploy/instance-deploy.sh has zero prebuilt references — the slot deployer compiles on-box into the inactive slot." \
    "$@"
  for try in 1 2 3; do
    draft="$(complete_draft)"
    [ -z "$draft" ] || break
    sleep $((${GH_RETRY_BASE_SLEEP:-5} * try))
  done
  [ -n "$draft" ] || { echo "[release-prebuilt] no complete draft for $TAG after the upload" >&2; exit 1; }
fi

# The publish call may succeed and its answer be lost, so its exit code does not
# decide. Whether the release is published and complete does.
bash "$HERE/gh-retry.sh" api -X PATCH "repos/$REPO/releases/$draft" \
  -F draft=false -f make_latest=false --jq '"published \(.tag_name)"' || true
for try in 1 2 3 4 5; do
  rc=0; published || rc=$?
  [ "$rc" -eq 4 ] || break
  sleep $((${GH_RETRY_BASE_SLEEP:-5} * try))
done
[ "$rc" -eq 0 ] || { echo "[release-prebuilt] $TAG is not published with all its files" >&2; exit 1; }
echo "[release-prebuilt] $TAG is published with all $# files"
