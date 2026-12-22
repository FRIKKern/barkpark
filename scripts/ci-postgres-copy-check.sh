#!/usr/bin/env bash
# ci-postgres-copy-check.sh — can every CI job still fetch its Postgres?
#
# CI's service containers pull our own copy of postgres:15 from GHCR, without a
# login, by checksum. The checksum stands in .github/ci-postgres.digest and in
# every workflow that starts Postgres. Two things can break that for everybody:
#   1. one place names another copy than the file, so part of CI stays on an old
#      Postgres and nothing says so;
#   2. the copy cannot be fetched without a login: the package went private, or
#      nobody made this copy. Then every job and every fork stops at once.
#
# usage:
#   ci-postgres-copy-check.sh                 both checks (PR meta gates)
#   ci-postgres-copy-check.sh --pull DIGEST   only the second (ci-postgres-image.yml)
#   ci-postgres-copy-check.sh --set DIGEST    write DIGEST in the file and every place
#
# exit 1 = one of the two is broken, with what to do. exit 2 = it could not look
# (no file, no places). If GitHub itself does not answer after three tries it
# warns and passes: that says nothing about the copy, and a job that needs
# Postgres then fails by itself.
set -euo pipefail

ROOT="${CI_POSTGRES_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
FILE=.github/ci-postgres.digest
PACKAGE=frikkern/ci-postgres
SHA='^sha256:[0-9a-f]{64}$'
# shellcheck disable=SC2016 # the backticks are for the reader
HOW='To change CI'\''s Postgres: 1) run the workflow ci-postgres-image.yml on main with the new digest, 2) in one pull request, run `bash scripts/ci-postgres-copy-check.sh --set <digest>` and commit what it changes.'
cd -- "$ROOT"

red() { echo "::error::$*"; exit 1; }
cannot() { echo "::error::ci-postgres-copy-check could not look: $*"; exit 2; }

# <file>:<line>:<image> for every place that names the copy. Comments name it
# too; ci-postgres-image.yml makes the copy, so it is not one of its users.
places() {
  grep -rnE --include='*.yml' --include='*.yaml' "ghcr\.io/$PACKAGE" .github |
    grep -v '^\.github/workflows/ci-postgres-image\.yml:' |
    grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' |
    sed -E "s#^([^:]+:[0-9]+:).*(ghcr\.io/${PACKAGE}[^'\" ]*).*#\1\2#"
}

# The registry's answer to a job without a login: ok, or the HTTP code.
fetch() { # fetch DIGEST
  local body token code accept='application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json'
  body="$(curl -sS -m 20 -w '\n%{http_code}' "https://ghcr.io/token?service=ghcr.io&scope=repository:$PACKAGE:pull" 2>/dev/null)" || { echo 000; return; }
  code="${body##*$'\n'}"
  [ "$code" = 200 ] || { echo "$code"; return; }
  token="$(sed -nE 's/.*"token" *: *"([^"]+)".*/\1/p' <<<"$body")"
  code="$(curl -sS -m 20 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $token" -H "Accept: $accept" "https://ghcr.io/v2/$PACKAGE/manifests/$1" 2>/dev/null)" || code=000
  if [ "$code" = 200 ]; then echo ok; else echo "$code"; fi
}

pull() { # pull DIGEST
  local answer try
  for try in 1 2 3; do
    answer="$(fetch "$1")"
    [ "$answer" != ok ] || { echo "The copy can be fetched without a login: $1"; return 0; }
    [ "$try" -eq 3 ] || sleep "${CI_POSTGRES_PAUSE:-5}"
  done
  case "$answer" in
    401 | 403) red "CI's Postgres copy cannot be fetched without a login (GHCR answered $answer). Every CI job that starts Postgres, and every fork, stops until this is put right. The package ghcr.io/$PACKAGE is private or gone. An owner makes it public again: github.com/users/FRIKKern/packages/container/ci-postgres/settings, Change visibility. If it is gone, run ci-postgres-image.yml on main first." ;;
    404) red "CI's Postgres copy does not exist: ghcr.io/$PACKAGE@$1. Every CI job that starts Postgres would stop. Run the workflow ci-postgres-image.yml on main with this digest, then run this check again." ;;
    *) echo "::warning::GHCR did not answer after three tries (last: $answer), so nobody knows whether CI's Postgres copy can be fetched. Nothing in this change is wrong." ;;
  esac
}

case "${1:-}" in
  --pull | --set) [[ "${2:-}" =~ $SHA ]] || cannot "'${2:-}' is not a digest (sha256: and 64 hex digits)." ;;
  '') ;;
  *) cannot "unknown argument '$1'." ;;
esac
if [ "${1:-}" = --pull ]; then pull "$2"; exit; fi

all="$(places)" || cannot "no workflow names ghcr.io/$PACKAGE. If CI has stopped using the copy, remove this check with it."
if [ "${1:-}" = --set ]; then
  printf '%s\n' "$2" >"$FILE"
  cut -d: -f1 <<<"$all" | sort -u | while IFS= read -r f; do
    sed -E "s#(ghcr\.io/$PACKAGE)[@:][^'\" ]*#\1@$2#" "$f" >"$f.new" && cat "$f.new" >"$f" && rm "$f.new"
  done
  echo "$FILE and $(grep -c . <<<"$all") places now name $2"
  exit
fi

[ -r "$FILE" ] || cannot "$FILE is missing."
digest="$(cat "$FILE")"
[[ "$digest" =~ $SHA ]] || cannot "$FILE must hold one digest (sha256: and 64 hex digits) and nothing else."
wrong="$(grep -vE ":ghcr\.io/$PACKAGE@$digest\$" <<<"$all" || true)"
if [ -n "$wrong" ]; then
  echo "$FILE says $digest. These places name something else:"
  while IFS= read -r w; do echo "  $w"; done <<<"$wrong"
  red "$(grep -c . <<<"$wrong") of $(grep -c . <<<"$all") places name another Postgres copy than $FILE (listed above). $HOW"
fi
echo "All $(grep -c . <<<"$all") places name the copy in $FILE."
pull "$digest"
