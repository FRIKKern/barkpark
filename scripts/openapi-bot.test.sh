#!/usr/bin/env bash
# Run the workflow's OpenAPI bot step against a local bare repository.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.."
workflow="${OPENAPI_BOT_WORKFLOW:-.github/workflows/elixir.yml}"
fixtures="$(mktemp -d)"
trap 'rm -rf -- "$fixtures"' EXIT

awk '
  /^      - name:/ { bot = /Push the regenerated docs\/openapi.json onto the PR branch \(bot\)$/; run = 0 }
  bot && /^        run: \|$/ { run = 1; next }
  run && /^          / { print substr($0, 11) }
' "$workflow" > "$fixtures/bot.sh"
test -s "$fixtures/bot.sh"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
export OPENAPI_BOT_TOKEN=fixture REPO=fixture/repo HEAD_REF=pr
export BOT_NAME=openapi-bot BOT_EMAIL=bot@example.invalid GITHUB_RUN_ID=1
export GITHUB_STEP_SUMMARY="$fixtures/summary" BARE="$fixtures/remote.git"
git init -q --bare "$BARE"
git init -q "$fixtures/checkout"
cd "$fixtures/checkout"
git config user.name contributor
git config user.email contributor@example.invalid
git config "url.file://$BARE.insteadOf" "https://x-access-token:fixture@github.com/${REPO}.git"
mkdir docs
printf '{"version":1}\n' > docs/openapi.json
git add docs/openapi.json
git commit -qm initial
OLD_SHA="$(git rev-parse HEAD)"
git commit -qm 'new PR head' --allow-empty
HEAD_SHA="$(git rev-parse HEAD)"
export OLD_SHA HEAD_SHA
git push -q "file://$BARE" HEAD:refs/heads/pr
printf '{"version":2}\n' > docs/openapi.json
export RUNNER_TEMP="$fixtures/skip"
mkdir "$RUNNER_TEMP"
HEAD_SHA="$OLD_SHA" bash -e "$fixtures/bot.sh" > "$fixtures/skip.log" 2>&1
grep -F "PR head moved from $OLD_SHA to $HEAD_SHA." "$fixtures/skip.log"
test ! -e "$RUNNER_TEMP/head"
test "$(git --git-dir="$BARE" rev-parse refs/heads/pr)" = "$HEAD_SHA"

# Move the ref back after the bot commits. A plain push could fast-forward it.
mkdir "$fixtures/hooks"
git config core.hooksPath "$fixtures/hooks"
cat > "$fixtures/hooks/post-commit" <<'HOOK'
#!/bin/sh
git --git-dir="$BARE" update-ref refs/heads/pr "$OLD_SHA" "$HEAD_SHA"
HOOK
chmod +x "$fixtures/hooks/post-commit"
export RUNNER_TEMP="$fixtures/lease"
mkdir "$RUNNER_TEMP"
if bash -e "$fixtures/bot.sh" > "$fixtures/lease.log" 2>&1; then
  echo "Expected the push lease to reject the moved ref" >&2
  exit 1
fi
grep -F '(stale info)' "$fixtures/lease.log"
test "$(git --git-dir="$BARE" rev-parse refs/heads/pr)" = "$OLD_SHA"
echo "OpenAPI bot: 2 scenarios passed"
