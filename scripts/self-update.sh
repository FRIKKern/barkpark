#!/usr/bin/env bash
#
# self-update.sh — apply an instance self-update, triggered by the admin
# endpoint POST /v1/admin/self-update (Barkpark.SelfUpdate.Runner).
#
#   fetch → fast-forward to origin/$BARKPARK_UPSTREAM_BRANCH (default main)
#   → scripts/deploy-rebuild.sh (simple boxes: build-aside, swap, restart)
#     OR deploy/instance-deploy.sh (blue/green slot boxes with a .slots marker)
#
# The merge is deliberately --ff-only: a diverged local checkout REFUSES the
# update (exit 2) rather than rewriting anything — resolve by hand.
#
# The post-merge hook is SUPPRESSED and the rebuild invoked EXPLICITLY:
# relying on the merge to fire the hook wedges the endpoint after a failed
# build (HEAD already advanced → the retry merge is "Already up to date" →
# no hook → no rebuild, ever). Calling deploy-rebuild.sh directly makes a
# re-trigger always rebuild, and its exit code (0 ok / 1 build failed /
# 13 migrate failed, old code still serving / 3 slot box) flows back to the
# Runner, so the endpoint reports the TRUE outcome instead of "merge
# succeeded".
#
# DEPLOY_VERSION=<full commit sha | vX.Y.Z> installs that version instead of the
# newest one. The rules are in scripts/lib/chosen-version.sh.
#
# NOTE: this applies from the LOCAL `origin` remote. Keep origin pointed at
# the same repo the Checker polls (BARKPARK_UPSTREAM_REPO) or the banner and
# the applied update can disagree.
#
# Single-flight: the Runner GenServer serializes endpoint triggers; the
# repo-local flock inside deploy-rebuild.sh serializes against manual
# `git pull` / `make rebuild` builders. (No /tmp lock — a predictable /tmp
# path could be squatted by any local user to block updates forever.)
set -euo pipefail

cd "$(dirname "$0")/.."

# A chosen version: nothing is merged here. The deployer looks it up, judges it
# and moves the checkout itself, under the build lock, so that a second update
# cannot move the checkout away from under the first one's build.
if [ -n "${DEPLOY_VERSION+set}" ]; then
  export DEPLOY_VERSION
  echo "[self-update] chosen version '$DEPLOY_VERSION' instead of the newest main"
  if [ -d .slots ]; then exec bash deploy/instance-deploy.sh; fi
  exec bash scripts/deploy-rebuild.sh
fi

# A run with a choice that was cut off is finished or undone before the checkout
# moves. Without one there is nothing here to do.
if [ -f api/_build/kept/state ]; then
  echo "[self-update] an earlier run with a chosen version was cut off — finishing that first"
  bash scripts/deploy-rebuild.sh --finish
fi

echo "[self-update] fetching..."
# Branch refs are the update itself — a fetch failure here is fatal. Tags are
# fetched SEPARATELY, forced and non-fatal: a stale local tag that diverged
# from the remote (seen live 2026-07-06: the box's old v0.0.83 differed and
# `--tags` refused to clobber it, aborting the whole update under set -e)
# must never block applying code. --force adopts the remote's tags as truth —
# release tags are immutable by rule, and BuildInfo's describe needs them
# current for the rebuilt version stamp.
git fetch origin --prune
git fetch origin --tags --force ||
  echo "[self-update] WARN: tag fetch failed — continuing (version stamp may lag)"

BRANCH="${BARKPARK_UPSTREAM_BRANCH:-main}"

# Box-side churn in TRACKED files. Until 2026-10-03 scripts/deploy-rebuild.sh ran
# `go mod tidy` before building the TUI, which rewrote go.mod/go.sum under the
# box's own Go. The next update whose range touched go.mod then aborted the
# --ff-only merge below ("Your local changes to the following files would be
# overwritten by merge: go.mod go.sum") — measured on dnd during the 0.2.27
# rollout, with every 1c6c3f21f box reporting dirty_tree. These two files are
# GENERATED on a box, never authored there, so they go back to HEAD before the
# merge. Nothing else is touched: any OTHER local edit still refuses below.
for f in go.mod go.sum; do
  if ! git diff --quiet -- "$f" 2>/dev/null; then
    echo "[self-update] discarding box-side churn in $f (written by an older rebuild's go mod tidy)"
    git checkout -- "$f"
  fi
done

# A chosen version from a release branch is not an ancestor of main, so the merge
# below would refuse it. scripts/lib/chosen-version.sh marks such a commit. HEAD
# exactly on a marked commit, with no local edits, holds no local work, so the
# checkout moves to the branch instead. Anything else still refuses below.
if ! git merge-base --is-ancestor HEAD "origin/$BRANCH" &&
  [ -n "$(git for-each-ref --points-at HEAD refs/barkpark/chosen/)" ] && git diff --quiet HEAD --; then
  echo "[self-update] this checkout is on a chosen version ($(git rev-parse --short HEAD)) — moving it to origin/$BRANCH"
  git -c core.hooksPath=/dev/null reset --hard "origin/$BRANCH"
fi

echo "[self-update] fast-forwarding to origin/$BRANCH..."
git -c core.hooksPath=/dev/null merge --ff-only "origin/$BRANCH" || {
  echo "[self-update] REFUSED: cannot fast-forward to origin/$BRANCH — local history diverged or local edits block the merge (git's error is above); resolve manually"
  exit 2
}

echo "[self-update] merge done — rebuilding..."
# Blue/green slot boxes (an api-root `.slots` marker — guerrilla-style) are
# owned by deploy/instance-deploy.sh; deploy-rebuild.sh REFUSES them (exit 3,
# "each caller guards on .slots"). self-update.sh is that caller: route slot
# boxes to their zero-downtime deployer so the admin Update button actually
# applies instead of dead-ending. instance-deploy.sh does its own locked pull
# + idle-slot build + health-gated Caddy flip; the ff-merge and forced tag
# fetch above already advanced HEAD and refreshed BuildInfo's tags, so its
# pull coalesces to a no-op and the rebuilt slot carries the right version.
if [ -d .slots ]; then
  echo "[self-update] blue/green slot box — delegating to deploy/instance-deploy.sh"
  exec bash deploy/instance-deploy.sh
fi

exec bash scripts/deploy-rebuild.sh
