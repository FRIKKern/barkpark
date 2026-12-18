#!/usr/bin/env bash
# Run the workflow's OpenAPI bot step against a local bare repository.
# Fixture steps run under set -e, so a failed one stops the run. Each scenario
# is one ok/bad; a failed one prints its bot log on stderr.
set -euo pipefail
export LC_ALL=C
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
cd "$(dirname "$0")/.."
workflow="${OPENAPI_BOT_WORKFLOW:-.github/workflows/elixir.yml}"
harness_tmpdir openapi-bot || exit 1
fixtures="$TMP"

awk '
  /^      - name:/ { bot = /Push the regenerated docs\/openapi.json onto the PR branch \(bot\)$/; run = 0 }
  bot && /^        run: \|$/ { run = 1; next }
  run && /^          / { print substr($0, 11) }
' "$workflow" > "$fixtures/bot.sh"
test -s "$fixtures/bot.sh" || { echo "openapi-bot.test.sh: no bot step found in $workflow" >&2; exit 1; }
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
skip_rc=0
HEAD_SHA="$OLD_SHA" bash -e "$fixtures/bot.sh" > "$fixtures/skip.log" 2>&1 || skip_rc=$?
if [ "$skip_rc" -eq 0 ] &&
  grep -F "PR head moved from $OLD_SHA to $HEAD_SHA." "$fixtures/skip.log" &&
  test ! -e "$RUNNER_TEMP/head" &&
  test "$(git --git-dir="$BARE" rev-parse refs/heads/pr)" = "$HEAD_SHA"; then
  ok "skip: a moved PR head is left alone (exit 0, no push)"
else
  cat "$fixtures/skip.log" >&2
  bad "skip: the bot did not skip a moved PR head cleanly (exit $skip_rc; log above)"
fi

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
lease_rc=0
bash -e "$fixtures/bot.sh" > "$fixtures/lease.log" 2>&1 || lease_rc=$?
if [ "$lease_rc" -ne 0 ] &&
  grep -F '(stale info)' "$fixtures/lease.log" &&
  test "$(git --git-dir="$BARE" rev-parse refs/heads/pr)" = "$OLD_SHA"; then
  ok "lease: the push lease rejects a ref moved after the bot commits"
else
  cat "$fixtures/lease.log" >&2
  bad "lease: expected the push lease to reject the moved ref (exit $lease_rc; log above)"
fi

harness_finish "openapi-bot.test.sh"
