#!/usr/bin/env bash
# The git history both chosen-version test matrices run against (scripts/
# deploy-rebuild.test.sh and deploy/instance-deploy_test.sh). REAL git and a
# local bare origin: what is under test is what git answers — which commit a
# name is, what contains what, what a fetch can see. No network.
#
#   M1 ── M2 ── M3    main             v1.0.2 = M2, M2 adds a migration, M3 other deps
#    ├── R1           release/v1.0.1
#    ├── OLDSU        release/v1.0.9   its self-update.sh predates chosen versions
#    ├── H1           hotfix/x and release/next: neither name matches the pattern
#   M2 ── MIG         release/v1.0.3   carries a migration main does not have
#
# The checkout ($1) already holds the box's files; it becomes M1.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

vcommit() { # $1 = file, $2 = text; commits in the dev clone, prints the sha
  mkdir -p "$DEV/$(dirname "$1")" && printf '%s\n' "$2" > "$DEV/$1" &&
    git -C "$DEV" add -A && git -C "$DEV" commit -qm "$2" && git -C "$DEV" rev-parse HEAD
}
vpush() { git -C "$DEV" push -q origin --all && git -C "$DEV" push -q origin --tags; }

version_fixture() { # $1 = the checkout, $2 = a scratch dir; sets DEV and the commits above
  local app="$1"
  DEV="$2/dev"
  mkdir -p "$app/api/priv/repo/migrations"; echo one > "$app/api/priv/repo/migrations/1.exs"; echo M1 > "$app/app.txt"; echo M1 > "$app/api/mix.lock"
  printf '%s\n' .env .slots/ .instance-deploy-last .deploy-status.json .deploy-build.lock .bp-build.log 'api/_build*' api/deps node_modules '*.gz' '*.br' > "$app/.gitignore"
  { git init -q "$app" && git -C "$app" symbolic-ref HEAD refs/heads/main && git -C "$app" add -A && git -C "$app" commit -qm M1 &&
    git clone -q --bare "$app" "$2/origin.git" && git clone -q "$2/origin.git" "$DEV" && git -C "$app" remote add origin "$2/origin.git"; } || return 1
  M1="$(git -C "$app" rev-parse HEAD)"
  git -C "$DEV" checkout -q -b release/v1.0.1 "$M1" && R1="$(vcommit fix.txt R1)"
  git -C "$DEV" checkout -q -b release/v1.0.9 "$M1" && OLDSU="$(vcommit scripts/self-update.sh 'exec bash scripts/deploy-rebuild.sh')"
  git -C "$DEV" checkout -q -b hotfix/x "$M1" && H1="$(vcommit hot.txt H1)" && git -C "$DEV" branch release/next
  git -C "$DEV" checkout -q main && M2="$(vcommit api/priv/repo/migrations/2.exs M2)" && git -C "$DEV" tag v1.0.2 && echo M3 > "$DEV/api/mix.lock" && M3="$(vcommit app.txt M3)"
  git -C "$DEV" checkout -q -b release/v1.0.3 "$M2" && MIG="$(vcommit api/priv/repo/migrations/9.exs MIG)"
  git -C "$app" tag v9.9.9 "$M1"   # a tag only this checkout has
  vpush
}

# "<what is asked for>|<a piece of the sentence that refuses it>", one per line.
version_refusals() {
  cat <<EOF
${M2:0:12}|full 40-character
${M2:0:4}|full 40-character
HEAD|full 40-character
main|full 40-character
release/v1.0.1|full 40-character
|full 40-character
0123456789012345678901234567890123456789|no such commit was found
v9.9.8|origin has no such release tag
v9.9.9|origin has no such release tag
$(git -C "$DEV" rev-parse "$M2^{tree}")|no such commit was found
$H1|no such commit was found
$OLDSU|cannot move on to main later
EOF
}
