#!/usr/bin/env bash
# Publish the precompiled build of one commit as the GitHub release build-<sha>.
#
# A published release is never changed. A rerun that finds it complete uploads
# nothing and succeeds, so this also works when GitHub locks published releases
# ("immutable releases"), where an upload to one is refused. `gh release create`
# with files makes a draft, uploads, then publishes, so a published release has
# all its files. A draft is what a create that failed halfway can leave behind:
# it is thrown away and made again.
#
# Usage: bash scripts/release-prebuilt.sh <sha> <file>...
# Env:   GH_BIN (default "gh"; the selftest points it at a stub), GH_RETRY_*
set -euo pipefail

[ "$#" -ge 2 ] || { echo "usage: release-prebuilt.sh <sha> <file>..." >&2; exit 2; }
SHA="$1"; shift
TAG="build-$SHA"
GH="${GH_BIN:-gh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# First line true/false (is it a draft), then one line per finished file.
# Not wrapped in gh-retry.sh: "release not found" is the expected answer. Any
# other failure here also goes on to create, which refuses a tag that exists.
if found="$("$GH" release view "$TAG" --json isDraft,assets \
    --jq '(.isDraft | tostring), (.assets[] | select(.state == "uploaded") | .name)')"; then
  if [ "$(head -n 1 <<<"$found")" = "false" ]; then
    missing=()
    for file in "$@"; do
      grep -Fxq -- "$(basename "$file")" <<<"$(tail -n +2 <<<"$found")" || missing+=("$(basename "$file")")
    done
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "[release-prebuilt] $TAG is published without: ${missing[*]}. A published release is not changed; boxes compile this commit themselves." >&2
      exit 1
    fi
    echo "[release-prebuilt] $TAG is already published with all $# files; nothing uploaded"
    exit 0
  fi
  echo "[release-prebuilt] $TAG is an unfinished draft; making it again"
  bash "$HERE/gh-retry.sh" release delete "$TAG" --yes
fi

bash "$HERE/gh-retry.sh" release create "$TAG" \
  --latest=false \
  --title "build $SHA" \
  --notes "Precompiled api/_build/prod for $SHA (elixir/otp pinned via .tool-versions). Consumed ONLY by scripts/fetch-prebuilt.sh, reached from scripts/apply-update.sh on the bp-cloud freshen/rebuild path for SINGLE-CHECKOUT boxes. Blue/green SLOT boxes (guerrilla included) NEVER consume it: fetch-prebuilt.sh exits 3 when the checkout has a .slots dir, and deploy/instance-deploy.sh has zero prebuilt references — the slot deployer compiles on-box into the inactive slot." \
  "$@"
