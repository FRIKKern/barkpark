#!/usr/bin/env bash
# Run the workflow's dispatch step against one-file PR diffs.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
workflow="$root/.github/workflows/barkdown-parity.yml"
fixture="$(mktemp -d)"
trap 'python3 -c "import shutil, sys; shutil.rmtree(sys.argv[1])" "$fixture"' EXIT

awk '
  /^        name: Compute the changed-path set$/ { step = 1 }
  step && /^        run: \|$/ { body = 1; next }
  body && /^          / { print substr($0, 11); next }
  body && NF { exit }
' "$workflow" > "$fixture/dispatch.sh"
if [ ! -s "$fixture/dispatch.sh" ]; then
  echo "Could not extract the Barkdown parity dispatch step" >&2
  exit 1
fi

mkdir "$fixture/repo"
cd "$fixture/repo"
git init -q
git config user.name "Dispatch fixture"
git config user.email "dispatch@example.invalid"
git -c core.hooksPath=/dev/null commit -qm 'Fixture base' --allow-empty

check() {
  local path="$1" expected="$2" base actual
  base="$(git rev-parse HEAD)"
  mkdir -p "$(dirname "$path")"
  printf 'fixture\n' > "$path"
  git add -- "$path"
  git -c core.hooksPath=/dev/null commit -qm "Change $path"
  : > "$fixture/output"
  GITHUB_EVENT_NAME=pull_request BASE_SHA="$base" GITHUB_OUTPUT="$fixture/output" bash "$fixture/dispatch.sh"
  actual="$(cat "$fixture/output")"
  if [ "$actual" != "parity=$expected" ]; then
    printf 'FAIL %s only: expected parity=%s, got %s\n' "$path" "$expected" "$actual" >&2
    return 1
  fi
  printf 'ok %s only: %s\n' "$path" "$actual"
}

check api/assets/paper-surface/paper-surface.css true
check api/assets/paper-surface/code-tokens.css true
check api/assets/paper-surface/nested/fixture.css true
check api/assets/paper-editor/host-profile/surface.json true
check api/lib/barkpark/portable_doc/render/fixture.ex true
check api/priv/static/assets/bp-paper-editor.bundle.js true
check api/priv/static/assets/bp-paper-code.js true
check api/priv/static/assets/bp-paper-surface.css true
check api/priv/static/assets/bp-paper-mermaid.js true
check web/public/bp-paper-editor.bundle.js true
check web/public/assets/bp-paper-editor.css true
check docs/fixture.md false
check api/priv/static/assets/bp-paper-editor-archive/fixture.js false
