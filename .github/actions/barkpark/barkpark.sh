#!/usr/bin/env bash
# The two steps of the "Barkpark in CI" action (action.yml, README.md).
#   find   which commit, which Elixir, and whether main published a build of it
#   start  fetch or build it, start Postgres and Barkpark, add keys and pages
# For tests in a GitHub job only: it listens on 127.0.0.1, its database is not
# safe against a crash, and everything is gone when the job ends.
set -euo pipefail

REPO=FRIKKern/barkpark
SRC="$RUNNER_TEMP/barkpark-src"
RUN="$RUNNER_TEMP/barkpark-run"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() { echo "::error title=Barkpark in CI::$*"; exit 1; }
out() { echo "$1=$2" >> "$GITHUB_OUTPUT"; }

# What must hold before anything starts. barkpark.test.sh tries each of these.
check_runner() { # KIND, from the runner itself (action.yml), and SYSTEM
  [ "$1" = github-hosted ] || die "This action only runs on GitHub's own runners, and this one is '$1'."
  [ "$2" = "Linux x86_64" ] || die "This action only runs on Linux x86_64 (runs-on: ubuntu-latest), not $2."
}
check_port() { # digits only: the keys are sent to http://localhost:<port>
  [[ "$1" =~ ^[1-9][0-9]{3,4}$ ]] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ] && [ "$1" != 55432 ] ||
    die "port must be a number from 1024 to 65535, and not 55432."
}
check_commit() { [[ "$1" =~ ^[0-9a-f]{40}$ ]] || die "commit must be a full commit SHA, 40 characters."; }
check_local_only() { # a Barkpark that does not know the setting listens on every address
  grep -q BARKPARK_HTTP_IP "$1" ||
    die "This commit is too old: it cannot be told to listen on 127.0.0.1 only. Use one from 6 October 2026 or later."
}
check_sum() { # FILE SHA256
  [ "$(sha256sum < "$1")" = "$2  -" ] || die "The ready-made build does not match its checksum."
}

find_commit() {
  check_runner "${RUNNER_KIND:-unknown}" "$(uname -sm)"
  check_port "$BARKPARK_PORT"
  out started "$(date +%s)"
  out image "${ImageOS:-unknown}"

  local sha="$COMMIT" found
  if [ -z "$sha" ]; then
    sha="$(gh api "repos/$REPO/releases?per_page=100" --jq \
      '[.[] | select(.draft | not) | select(.tag_name | startswith("build-"))] | max_by(.created_at) | .tag_name // "" | ltrimstr("build-")')"
    [ -n "$sha" ] || die "$REPO has no ready-made build right now. Name a commit."
  fi
  check_commit "$sha"
  sha="$(gh api "repos/$REPO/commits/$sha" --jq .sha)" || die "$REPO has no commit $COMMIT."
  out sha "$sha"

  mkdir -p "$RUN"
  curl -fsSL --retry 3 "https://raw.githubusercontent.com/$REPO/$sha/.tool-versions" -o "$RUN/.tool-versions"
  curl -fsSL --retry 3 "https://raw.githubusercontent.com/$REPO/$sha/api/config/runtime.exs" -o "$RUN/runtime.exs"
  check_local_only "$RUN/runtime.exs"

  # 404 is the only answer that means "no build".
  found="$(curl -sL --retry 3 -o /dev/null -w '%{http_code}' "https://github.com/$REPO/releases/download/build-$sha/stamp.json")"
  case "$found" in
    200) out ready-made yes ;;
    404) out ready-made no ;;
    *) die "GitHub answered $found when asked for the build of $sha." ;;
  esac
  echo "Barkpark $sha, ready-made build: $found"
}

fetch_source() {
  git init -q "$SRC"
  git -C "$SRC" remote add origin "https://github.com/$REPO"
  git -C "$SRC" sparse-checkout set api/assets api/config api/lib api/priv design tooling/pds cloud/priv
  git -C "$SRC" fetch -q --depth 1 --filter=blob:none origin "$SHA"
  git -C "$SRC" checkout -q FETCH_HEAD
  rm -rf "$SRC/.git"
}

get_build() {
  if [ -f "$SRC/.complete" ]; then echo "Using this repository's cached build of $SHA"; return; fi
  rm -rf "$SRC"
  fetch_source
  if [ "$READY_MADE" = yes ]; then
    local base="https://github.com/$REPO/releases/download/build-$SHA"
    curl -fsSL --retry 3 "$base/api-build.tar.zst" -o "$RUN/build.tar.zst"
    check_sum "$RUN/build.tar.zst" "$(curl -fsSL --retry 3 "$base/api-build.tar.zst.sha256")"
    zstd -dc "$RUN/build.tar.zst" | tar -C "$SRC/api" -xf -
  else
    echo "::notice title=Barkpark in CI::$SHA has no ready-made build (main keeps the newest 15, and only for commits that change api/). Building it here takes a few minutes; the next run uses the cache."
    (cd "$SRC/api" && export BARKPARK_BUILD_COMMIT="$SHA" && mix deps.get --only prod && mix deps.compile && mix compile) \
      > "$RUN/build.log" 2>&1 || { tail -n 60 "$RUN/build.log"; die "Building $SHA failed."; }
  fi
  touch "$SRC/.complete"
}

start_postgres() { # Postgres is already on the runner. Its own folder and port, so it never meets the caller's.
  local bin
  bin="$(printf "%s\n" /usr/lib/postgresql/*/bin | sort -V | tail -n 1)"
  "$bin/initdb" -D "$RUN/pg" -U postgres --auth=trust --encoding=UTF8 --locale=C.UTF-8 > "$RUN/postgres.log"
  "$bin/pg_ctl" -D "$RUN/pg" -l "$RUN/postgres.log" -w \
    -o "-p 55432 -k $RUN -c listen_addresses=127.0.0.1 -c fsync=off -c max_connections=200" start > /dev/null
  "$bin/createdb" -h 127.0.0.1 -p 55432 -U postgres barkpark
}

# Every made-up value is masked before anything can print it.
masked() { echo "::add-mask::$1" >&2; echo "$1"; }
secret() { masked "$(openssl rand -base64 "$1" | tr -d '\n')"; }
new_key() { masked "bp_ci_$(openssl rand -hex 24)"; }
make_keys() {
  EDITOR_KEY="$(new_key)"; PUBLISHER_KEY="$(new_key)"; BARKPARK_SEED_ADMIN_TOKEN="$(new_key)"
  export EDITOR_KEY PUBLISHER_KEY BARKPARK_SEED_ADMIN_TOKEN
  SECRET_KEY_BASE="$(secret 64)"; BARKPARK_CLOAK_KEY="$(secret 32)"; BARKPARK_KEK="$(secret 32)"
  PREVIEW_JWT_SECRET="$(secret 32)"; BARKPARK_RELEASE_CAPTURE_HMAC_SECRET="$(secret 32)"
  export SECRET_KEY_BASE BARKPARK_CLOAK_KEY BARKPARK_KEK PREVIEW_JWT_SECRET BARKPARK_RELEASE_CAPTURE_HMAC_SECRET
}

add_page() { # one document as JSON: create and publish it in one request
  local code
  code="$(jq -c '{mutations: [{create: .}, {publish: {id: ._id, type: ._type}}]}' <<<"$1" |
    curl -sS -o "$RUN/answer.json" -w '%{http_code}' -H "authorization: Bearer $PUBLISHER_KEY" \
      -H 'content-type: application/json' --data-binary @- "$API/data/mutate/production")"
  [ "$code" = 200 ] || { cat "$RUN/answer.json"; die "Adding a page answered $code."; }
}

start() {
  check_runner "${RUNNER_KIND:-unknown}" "$(uname -sm)"
  check_port "$BARKPARK_PORT"
  mkdir -p "$RUN"
  export MIX_ENV=prod LANG=C.UTF-8
  get_build
  check_local_only "$SRC/api/config/runtime.exs"
  start_postgres

  make_keys
  export DATABASE_URL=ecto://postgres:postgres@127.0.0.1:55432/barkpark
  export PHX_HOST=localhost PORT="$BARKPARK_PORT" BARKPARK_HTTP_IP=127.0.0.1 BARKPARK_SELF_UPDATE_CHECK=off
  # The defaults are folders in $SRC, which action.yml caches.
  export BARKPARK_MEDIA_DIR="$RUN/media" BARKPARK_BUNDLE_SPILL_DIR="$RUN/exports" BARKPARK_INDX_STATE_DIR="$RUN/indx"

  cd "$SRC/api"
  mix run --no-compile --no-deps-check --no-start "$HERE/seed.exs" > "$RUN/seed.log" 2>&1 ||
    { tail -n 60 "$RUN/seed.log"; die "Preparing the database failed."; }
  PHX_SERVER=true nohup setsid mix run --no-compile --no-deps-check --no-halt > "$RUN/barkpark.log" 2>&1 < /dev/null &
  local pid=$! url="http://localhost:$PORT" i
  for i in $(seq 1 120); do
    curl -fsS -o /dev/null "$url/status.json" 2> /dev/null && break
    if ! kill -0 "$pid" 2> /dev/null || [ "$i" = 120 ]; then
      tail -n 60 "$RUN/barkpark.log"; die "Barkpark did not start."
    fi
    sleep 1
  done

  API="$url/w/ci/p/site/v1"
  local page
  while read -r page; do add_page "$page"; done < <(jq -c '.[]' "$HERE/pages.json")
  curl -fsS -o /dev/null -H "authorization: Bearer $EDITOR_KEY" "$API/data/doc/production/page/home"

  local seconds=$(($(date +%s) - STARTED))
  out url "$url"; out api-url "$API"; out seconds "$seconds"
  out editor-key "$EDITOR_KEY"; out publisher-key "$PUBLISHER_KEY"
  echo "::notice title=Barkpark in CI::$SHA answers on $url after $seconds s"
}

[ "${BASH_SOURCE[0]}" = "$0" ] || return 0 # sourced by barkpark.test.sh
case "${1:-}" in
  find) find_commit ;;
  start) start ;;
  *) die "usage: barkpark.sh find|start" ;;
esac
