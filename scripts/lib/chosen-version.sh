#!/usr/bin/env bash
#
# chosen-version.sh — install a chosen version instead of the newest main.
#
#   DEPLOY_VERSION=<full 40-character commit sha | vX.Y.Z>
#       Installs exactly that version. It must be on origin/main, or be the tip
#       of a branch named release/vX.Y.Z on origin. Nothing else is accepted.
#   DEPLOY_VERSION_ALLOW_OLDER=1
#       Also accepts a version that is older than the running one. Database
#       migrations only go forward: none is run backwards.
#
# One set of rules and words for both ways a box is updated. Sourced by
# scripts/deploy-rebuild.sh (one checkout, one service) and by
# deploy/instance-deploy.sh (blue/green slots), each from the checkout and under
# its own build lock, so what is judged here is what the run then installs.
#
# Exit codes. The refusals all come before anything has changed:
#   16  refused: not a version this box may install
#   17  refused: older than the running version
#   25  refused: that older version cannot open field seals this box holds
#   20  refused: too little disk to keep the running version while installing
#   18  failed: the version that is serving is not the one that was asked for
#   19  failed: the chosen version did not work; the previous one serves again
#       (box without slots; a slot box never leaves its old slot before that)
#
# It is one install, not a hold: the next update without a choice goes to main.
# The caller defines version_log and stands in the checkout. Safe under set -e.

VERSION_SHA=""    # the commit DEPLOY_VERSION resolved to
VERSION_FROM=""   # "main", or the release branch it is the tip of

version_refuse() { # $1 = why, one sentence; $2 = exit code (default 16)
  version_log "refusing DEPLOY_VERSION '$DEPLOY_VERSION': $1 Nothing was changed."
  exit "${2:-16}"
}

# Before any lock or fetch. Set but empty is refused, not read as "no choice":
# the caller's own variable was empty, and the newest main is not what it asked for.
version_check_request() {
  [[ "$DEPLOY_VERSION" =~ ^([0-9a-f]{40}|v[0-9]+\.[0-9]+\.[0-9]+)$ ]] ||
    version_refuse "it must be a full 40-character lowercase commit sha or a release tag vX.Y.Z."
}

version_fetch() { GIT_TERMINAL_PROMPT=0 git -c core.hooksPath=/dev/null fetch --no-tags --quiet origin "$@"; }

# Sets VERSION_SHA and VERSION_FROM. Only origin is asked, so a tag or branch
# that exists in this checkout alone counts for nothing.
version_resolve() {
  local ref="$DEPLOY_VERSION" sha from="" tip name   # ref: the sha, or FETCH_HEAD so that a refused tag leaves no local tag
  version_log "chosen version: looking up '$DEPLOY_VERSION' on origin"
  version_fetch --prune '+refs/heads/main:refs/remotes/origin/main' '+refs/heads/release/v*:refs/remotes/origin/release/v*' ||
    version_refuse "origin could not be read (git's error is above)."
  if [ "${DEPLOY_VERSION#v}" != "$DEPLOY_VERSION" ]; then
    ref=FETCH_HEAD
    version_fetch "refs/tags/$DEPLOY_VERSION" || version_refuse "origin has no such release tag (git's error is above)."
  fi
  sha="$(git rev-parse --verify --quiet "$ref^{commit}")" ||
    version_refuse "no such commit was found on origin/main or on a release/vX.Y.Z branch."
  if git merge-base --is-ancestor "$sha" refs/remotes/origin/main; then
    from=main
  else
    while read -r tip name; do
      if [ "$tip" = "$sha" ] && [[ "$name" =~ ^release/v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then from="$name"; fi
    done <<< "$(git for-each-ref --format='%(objectname) %(refname:lstrip=3)' refs/remotes/origin/release/)"
  fi
  [ -n "$from" ] ||
    version_refuse "commit $sha is neither on origin/main nor the tip of a release/vX.Y.Z branch on origin."
  # main cannot be reached from a branch by a fast-forward, so the version must
  # bring the self-update.sh that knows how to move on (it reads the mark below).
  if [ "$from" != main ] && [[ "$(git show "$sha:scripts/self-update.sh" 2>/dev/null)" != *refs/barkpark/chosen/* ]]; then
    version_refuse "$from has a scripts/self-update.sh that cannot move on to main later; bring the update scripts up to date on that branch first."
  fi
  if [[ "$(git show "$sha:scripts/self-update.sh" 2>/dev/null)" != *DEPLOY_VERSION* ]]; then
    version_log "NOTE: that version's own update scripts do not know DEPLOY_VERSION. They would ignore a later choice and install the newest main, so put the current ones in place before choosing again"
  fi
  VERSION_SHA="$sha" VERSION_FROM="$from"
}

# Older = it lacks something the running version has. $1 = running, $2 = chosen.
version_is_older() {
  local main=refs/remotes/origin/main base missing
  if git merge-base --is-ancestor "$1" "$2"; then return 1; fi    # contains all of it
  if git merge-base --is-ancestor "$2" "$1"; then return 0; fi
  if git merge-base --is-ancestor "$1" "$main"; then return 0; fi # a branch cut before it
  # The running version came from a release branch. Moving on along main is not a
  # step back, unless a migration that branch carried is missing there.
  base="$(git merge-base "$1" "$main")" || return 0
  git merge-base --is-ancestor "$base" "$2" || return 0
  missing="$(git diff --name-only --no-renames --diff-filter=D "$1" "$2" -- api/priv/repo/migrations)" || return 0
  [ -n "$missing" ]
}

# $1 = the commit that is RUNNING. Not the checkout's: a run that was cut off can
# leave the checkout ahead of what serves.
version_check_older() {
  local running why
  if ! running="$(git rev-parse --verify --quiet "${1:-none}^{commit}")"; then
    why="it cannot be compared with the running version '${1:-unknown}', which this checkout does not know."
  elif version_is_older "$running" "$VERSION_SHA"; then
    why="it is older than the running version $running, or lacks changes that version has."
  else
    return 0
  fi
  [ "${DEPLOY_VERSION_ALLOW_OLDER:-}" = 1 ] ||
    version_refuse "$why Database migrations only go forward: none is run backwards, so older code can meet a newer database. Set DEPLOY_VERSION_ALLOW_OLDER=1 to install it anyway." 17
  version_log "WARNING: $why Going on because DEPLOY_VERSION_ALLOW_OLDER=1. No migration is run backwards."
  version_check_seals
}

# The rule --rollback in deploy/instance-deploy.sh has: code without bound field
# seals cannot open a "_bpenc": 2 value. A count that cannot be made only warns.
version_check_seals() {
  local cipher url seals=""
  cipher="$(git show "$VERSION_SHA:api/lib/barkpark/crypto/field_cipher.ex" 2>/dev/null || true)"
  if [[ "$cipher" == *"@bound_version"* ]]; then return 0; fi
  url="$(set +eu; set -a; . ./.env > /dev/null 2>&1; printf '%s' "${DATABASE_URL:-}")"
  if [ -n "$url" ]; then
    seals="$(PGCONNECT_TIMEOUT=5 psql "$url" -tAc "SELECT count(*) FROM documents WHERE content::text LIKE '%\"_bpenc\": 2%'" 2>/dev/null || true)"
  fi
  case "$seals" in
    0) ;;
    '' | *[!0-9]*) version_log "WARN: that version predates bound field seals, and the sealed values on this box could not be counted; any that exist cannot be read until a newer version is installed" ;;
    *) [ "${BARKPARK_ROLLBACK_ALLOW_V2_SEALS:-}" = 1 ] ||
         version_refuse "it predates bound field seals and $seals document(s) here hold one, which it could not read (v2_seals_unreadable). Set BARKPARK_ROLLBACK_ALLOW_V2_SEALS=1 to accept that." 25 ;;
  esac
}

# Moves the checkout. The mark tells self-update.sh that HEAD came from origin by
# choice and holds no local work, so it may move the checkout on to main later.
version_checkout() {
  version_log "installing chosen version $DEPLOY_VERSION = $VERSION_SHA, from $VERSION_FROM (post-merge hook suppressed)"
  if [ "$VERSION_FROM" != main ]; then
    git update-ref "refs/barkpark/chosen/$VERSION_SHA" "$VERSION_SHA" || return 1
  fi
  git -c core.hooksPath=/dev/null reset --hard "$VERSION_SHA" || return 1
  GIT_TERMINAL_PROMPT=0 git -c core.hooksPath=/dev/null fetch origin --tags --force --quiet ||
    version_log "WARN: tag fetch failed; continuing, and the release name in the build may be an older tag"
  # This file may have been put here by hand. Left behind untracked, it would
  # stop the later merge that brings it.
  git ls-files --error-unmatch scripts/lib/chosen-version.sh > /dev/null 2>&1 || rm -f scripts/lib/chosen-version.sh
}

# A compressed sibling (x.js.gz) is served without a check against its file, so
# one from the previous version must be gone before the chosen one starts. The
# file is served uncompressed until the deployer has built a new one. $1 = dir.
version_drop_stale_siblings() {
  local f
  for f in "$1"/*.js.gz "$1"/*.css.gz "$1"/*.js.br "$1"/*.css.br; do
    if [ -f "$f" ] && { [ "$f" -nt "${f%.*}" ] || [ "$f" -ot "${f%.*}" ]; }; then rm -f "$f"; fi
  done
}

# The commit a server says it runs, "" when it does not say or does not answer
# with HTTP 200. $1 = its status.json address, then any extra curl arguments.
version_served() {
  local answer
  answer="$(curl -sk --max-time 10 -w '\n%{http_code}' "${@:2}" "$1" 2>/dev/null || true)"
  if [ "${answer##*$'\n'}" = 200 ]; then { grep -oE '"commit" *: *"[0-9a-f]{7,40}"' <<< "$answer" | head -1 | grep -oE '[0-9a-f]{7,40}'; } || true; fi
}
version_is() { [ -n "$2" ] && [ "${1#"$2"}" != "$1" ]; } # $1 = a full commit, $2 = a short one, or ""
version_is_served() { version_is "$VERSION_SHA" "$1"; } # $1 = version_served's answer

# The answer: what was asked for and what serves. $1 = version_served's answer,
# $2 = where to record it. Fails when they differ or the server does not say.
version_confirm() {
  version_log "asked for: $DEPLOY_VERSION ($VERSION_SHA)"
  version_log "serving:   ${1:-unknown}"
  if ! version_is_served "$1"; then
    version_log "FAILED: the version that is serving is not confirmed to be the one that was asked for"
    return 1
  fi
  printf 'asked=%s\ncommit=%s\nserving=%s\n' "$DEPLOY_VERSION" "$VERSION_SHA" "$1" > "$2" ||
    version_log "WARN: could not write $2"
}

# ---- A box without slots: a way back ----------------------------------------
# Its one build is replaced by the new one. So the previous build, and api/deps
# that it links into, are kept in api/_build/kept (ignored by git in every
# version) until the new one has proved itself. kept/state says what is under
# way, and is replaced in one move before each step that changes the disk:
#
#   old=, new=   the commits
#   says=        the commit the server reported before, "" when it did not say
#   deps=        ok, or stale: api/deps was not what old needs when this began
#   step=        installing   checkout, deps, build and swap may have begun
#                restarting   the new build is in place and is being started
#                putting-back old is on its way back
#                old-down     old is back in place, but does not serve
#
# Two rules. kept is deleted only when old is back, or when api/_build/prod is
# there and answers HTTP 200 as itself and is not old. And whoever runs next,
# with a choice or without, calls version_finish_interrupted before anything else.
# The caller defines write_status and compress_assets.
VERSION_KEPT=api/_build/kept
VERSION_DONE=""   # the version an interrupted run turned out to have installed

version_state() { # $1 = step, $2 = the directory while it is being made
  local dir="${2:-$VERSION_KEPT}"
  printf 'old=%s\nnew=%s\nsays=%s\ndeps=%s\nstep=%s\n' "$KEPT_OLD" "$KEPT_NEW" "$KEPT_SAYS" "$KEPT_DEPS" "$1" > "$dir/state.tmp" &&
    mv -f "$dir/state.tmp" "$dir/state"
}
version_field() { sed -n "s/^$1=//p" "$VERSION_KEPT/state"; }

# The commit a build was made from, as compiled into it. "" when it cannot tell.
version_of_build() {
  ERL_CRASH_DUMP_SECONDS=0 erl -noshell -pa "$1/lib/barkpark/ebin" \
    -eval "try io:put_chars('Elixir.Barkpark.BuildInfo':commit()) catch _:_ -> ok end, halt()." 2>/dev/null |
    grep -xE '[0-9a-f]{7,40}' || true
}
version_commit() { [ -n "$1" ] && git rev-parse --verify --quiet "$1^{commit}"; }

# Needs room for a build as large as this one, new deps and a copy of the old
# ones. $1 = version_served's answer now. Until the last line nothing has changed.
version_keep_previous() {
  local prod deps free need part="$VERSION_KEPT.part"
  prod="$(du -sk api/_build/prod 2>/dev/null | cut -f1 || true)"
  deps="$(du -sk api/deps 2>/dev/null | cut -f1 || true)"
  free="$(df -Pk api | awk 'NR == 2 { print $4 }' || true)"
  need=$((${prod:-0} + 2 * ${deps:-0} + 524288))
  case "$free" in '' | *[!0-9]*) version_refuse "the free disk space could not be read, so it is not certain that the running version can be kept." 20 ;; esac
  [ "$free" -ge "$need" ] ||
    version_refuse "$((free / 1024)) MB of disk is free, and keeping the running version while the new one is installed takes $((need / 1024)) MB. Free some space and run it again." 20
  if [ ! -d api/_build/prod ]; then
    version_log "NOTE: there is no current build to keep, so none can be put back if the chosen version fails"
    rm -rf "$VERSION_KEPT"
    return 0
  fi
  # The build on disk decides what old is: sources, deps and build must match.
  KEPT_OLD="$(version_commit "$(version_of_build api/_build/prod)" || version_commit "$1" || git rev-parse HEAD)"
  KEPT_NEW="$VERSION_SHA" KEPT_SAYS="$1" KEPT_DEPS=stale
  if git diff --quiet "$KEPT_OLD" HEAD -- api/mix.lock; then KEPT_DEPS=ok; fi
  rm -rf "$part" && mkdir -p "$part"
  if { [ -d api/deps ] && ! cp -a api/deps "$part/deps"; } || ! version_state installing "$part"; then
    rm -rf "$part"
    version_refuse "the running version could not be copied aside (the error is above)." 20
  fi
  rm -rf "$VERSION_KEPT"   # at most the note of an earlier old-down: the rest is back in place
  mv "$part" "$VERSION_KEPT"
}

# Checkout, build and deps back to old. Can be cut off anywhere and done again: a
# part is gone from kept only once it is in place.
version_put_back() {
  KEPT_OLD="$(version_field old)" KEPT_NEW="$(version_field new)" KEPT_SAYS="$(version_field says)" KEPT_DEPS="$(version_field deps)"
  version_state putting-back || return 1
  git -c core.hooksPath=/dev/null reset --hard "$KEPT_OLD" || return 1
  if [ -d "$VERSION_KEPT/prod" ]; then rm -rf api/_build/prod && mv "$VERSION_KEPT/prod" api/_build/prod || return 1; fi
  if [ -d "$VERSION_KEPT/deps" ]; then rm -rf api/deps && mv "$VERSION_KEPT/deps" api/deps || return 1; fi
  # git gave the changed sources a new time, and the service would recompile them
  # at boot. Only a build that says it is made from them is given a newer one, the
  # same for every file. A build that does not match must be recompiled.
  if version_is "$KEPT_OLD" "$(version_of_build api/_build/prod)"; then
    : > "$VERSION_KEPT/now"
    find api/_build/prod \( -type f -o -type d \) -exec touch -r "$VERSION_KEPT/now" {} + || true
  fi
  if [ "$KEPT_DEPS" = stale ]; then
    (cd api && MIX_ENV=prod mix deps.get) || version_log "WARN: the previous version's dependencies could not be fetched"
  fi
  version_drop_stale_siblings "${BP_STATIC_ASSETS_DIR:-api/priv/static/assets}"
  if ! grep -q DEPLOY_VERSION scripts/self-update.sh 2>/dev/null; then
    version_log "NOTE: the previous version's own update scripts do not know DEPLOY_VERSION, so put the current ones in place before choosing again"
  fi
}

version_wait() { # until the server answers 200
  local code="" i=0
  while [ "$i" -lt "${BP_HEALTH_ATTEMPTS:-40}" ]; do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$BP_HEALTH_URL" 2>/dev/null || true)"
    if [ "$code" = 200 ]; then return 0; fi
    i=$((i + 1))
    sleep "${BP_HEALTH_SLEEP:-3}"
  done
  version_log "$BP_HEALTH_URL did not answer 200 in $i attempts (last: '${code:-none}')"
  return 1
}
version_restart() { # also a service that is down or gave up
  sudo systemctl reset-failed barkpark > /dev/null 2>&1 || true
  sudo systemctl restart barkpark || true
  version_wait
}

# Everything back to old, and old serving. 1 = in place, but it does not serve.
version_undo() {
  local served
  version_put_back || { version_log "FAILED: the previous version could not be put back (the error is above). It is still in $VERSION_KEPT, and the next run goes on from there"; exit 15; }
  if ! version_is "$KEPT_OLD" "$(version_served "$BP_HEALTH_URL")"; then
    version_restart || { version_state old-down; return 1; }
    served="$(version_served "$BP_HEALTH_URL")"
    version_log "serving:   ${served:-unknown}"
    # A version that did not say its commit before is not held to it now.
    version_is "$KEPT_OLD" "$served" || [ -z "$served$KEPT_SAYS" ] || { version_state old-down; return 1; }
  fi
  rm -rf "$VERSION_KEPT"
}

version_finish_interrupted() {
  local old new step disk served
  rm -rf "$VERSION_KEPT.part"
  if [ ! -f "$VERSION_KEPT/state" ]; then return 0; fi
  old="$(version_field old)" new="$(version_field new)" step="$(version_field step)"
  if [ "$step" = old-down ]; then
    version_log "an earlier run put $old back, and it did not serve; going on without trying it again"
    return 0
  fi
  if [ "$step" = restarting ]; then version_wait || true; fi   # it may be on its way up
  served="$(version_served "$BP_HEALTH_URL")" disk="$(version_of_build api/_build/prod)"
  if [ "$step" = restarting ] && [ -d api/_build/prod ] && version_is "$new" "$served"; then
    version_log "an earlier run was cut off after its version $new was serving"
    VERSION_DONE="$new"
    rm -rf "$VERSION_KEPT"
  elif [ -n "$disk" ] && [ "$disk" = "$served" ] && ! version_is "$old" "$disk" && ! version_is "$new" "$disk"; then
    version_log "an earlier run was cut off, and a later update has replaced it with $disk"   # by scripts that do not know kept
    rm -rf "$VERSION_KEPT"
  else
    version_log "an earlier run was cut off (step: $step); putting back the version it started from, $old"
    version_undo || version_log "WARN: it is in place but does not serve; going on"
  fi
}

# Starts the installed version. Returns only when it is the one that serves.
# $1 = where to record it.
version_start() {
  local rc=15
  if [ -d "$VERSION_KEPT" ]; then version_state restarting; fi
  write_status restart running
  if version_restart; then
    rc=18
    if version_confirm "$(version_served "$BP_HEALTH_URL")" "$1" && [ -d api/_build/prod ]; then
      write_status restart applied
      rm -rf "$VERSION_KEPT"
      return 0
    fi
  fi
  write_status restart unverified
  if [ ! -d "$VERSION_KEPT" ]; then
    version_log "FAILED: the chosen version $DEPLOY_VERSION ($VERSION_SHA) is installed but does not serve as it should, and there is no previous build to put back"
    exit "$rc"
  fi
  version_log "the chosen version $DEPLOY_VERSION ($VERSION_SHA) failed; putting back $(version_field old)"
  if version_undo; then
    compress_assets || true
    version_log "FAILED: the chosen version failed; the previous one is serving again. Database migrations that were run stay applied."
    exit 19
  fi
  version_log "FAILED: the chosen version failed, and the previous one is back in place but does not serve as it should either. Database migrations that were run stay applied. Check: make logs"
  exit 15
}
