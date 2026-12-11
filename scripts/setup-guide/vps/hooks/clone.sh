# Hook for step 1 of docs/setup/SELF-HOST-VPS.md ("Get the code").
# The guide clones GitHub main. A run must test the tree it runs from (a PR's
# merge ref in CI), so this clones GUIDE_REPO, the checkout the runner was
# started from, to the same place, and checks it landed on the same commit.
set -euo pipefail
dest="$HOME/barkpark"
if [ -e "$dest" ]; then
  echo "clone hook: $dest already exists; refusing to reuse or overwrite it" >&2
  exit 1
fi
git -c advice.detachedHead=false clone --quiet "$GUIDE_REPO" "$dest"
want="$(git -C "$GUIDE_REPO" rev-parse HEAD)"
got="$(git -C "$dest" rev-parse HEAD)"
if [ "$want" != "$got" ]; then
  echo "clone hook: cloned $got, want $want" >&2
  exit 1
fi
echo "cloned $GUIDE_REPO at $got into $dest"
