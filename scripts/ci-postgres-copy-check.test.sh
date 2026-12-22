#!/usr/bin/env bash
# Harness for scripts/ci-postgres-copy-check.sh. No network: curl is a stand-in
# that gives the answers GHCR gave on 2026-12-22 (a private or missing package:
# 403 for the token; an unknown digest: 404 for the manifest).
set -uo pipefail

SCRIPT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/ci-postgres-copy-check.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir ci-postgres-copy-check || exit 1

A="sha256:$(printf 'a%.0s' $(seq 64))"
B="sha256:$(printf 'b%.0s' $(seq 64))"
W="$TMP/.github/workflows"
export CI_POSTGRES_ROOT="$TMP" CI_POSTGRES_PAUSE=0 TOKEN=200 BODY='{"token":"t"}' MANIFEST=200 CALLS="$TMP/calls"

# shellcheck disable=SC2329 # called by the script under test
curl() {
  echo "$*" >>"$CALLS"
  case "$*" in
    *netrc* | *"-u "* | *--user*) return 1 ;;
    */token*) [ "$TOKEN" != 000 ] || return 7; printf '%s\n%s' "$BODY" "$TOKEN" ;;
    *) printf '%s' "$MANIFEST" ;;
  esac
}
export -f curl

tree() { # tree DIGEST — the file and three places, in the shapes the workflows use
  mkdir -p "$W"
  echo "$1" >"$TMP/.github/ci-postgres.digest"
  printf '      postgres:\n        image: ghcr.io/frikkern/ci-postgres@%s\n        # see ghcr.io/frikkern/ci-postgres:15\n' "$1" >"$W/a.yml"
  printf "        image: \${{ vars.X != 'colima' && 'ghcr.io/frikkern/ci-postgres@%s' || '' }}\n        image: ghcr.io/frikkern/ci-postgres@%s\n" "$1" "$1" >"$W/b.yml"
  printf 'env:\n  TARGET: ghcr.io/frikkern/ci-postgres:15\n' >"$W/ci-postgres-image.yml"
}
check() { # check NAME WANT_RC WANT_TEXT [ARGS...]
  local name="$1" want="$2" text="$3" rc=0 out
  shift 3
  : >"$CALLS"
  out="$(bash "$SCRIPT" "$@" 2>&1)" || rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$text" <<<"$out"; then ok "$name"; else bad "$name: rc=$rc (want $want), said: $out"; fi
}

section "1. the places and the file"
tree "$A"
check "all alike is green" 0 "All 3 places name the copy"
sed "s/$A/$B/" "$W/a.yml" >"$W/a.new" && mv "$W/a.new" "$W/a.yml"
check "one plain place on another copy is red, and named" 1 ".github/workflows/a.yml:2:ghcr.io/frikkern/ci-postgres@$B"
tree "$A"
sed "1s/$A/$B/" "$W/b.yml" >"$W/b.new" && mv "$W/b.new" "$W/b.yml"
check "one place inside an expression is red" 1 "1 of 3 places name another Postgres copy"
tree "$A"; echo "$B" >"$TMP/.github/ci-postgres.digest"
check "only the file changed (what the weekly note used to say) is red" 1 "3 of 3 places"
tree "$A"; echo '        image: ghcr.io/frikkern/ci-postgres:15' >>"$W/a.yml"
check "a place by tag, not by checksum, is red" 1 "1 of 4 places"

tree "$A"; echo "      - run: docker run ghcr.io/frikkern/ci-postgres@$B ghcr.io/frikkern/ci-postgres@$A" >>"$W/a.yml"
check "an old copy first on a line with a right one after it is red" 1 "a.yml:4:ghcr.io/frikkern/ci-postgres@$B"
tree "$A"; echo "        image: ghcr.io/frikkern/ci-postgres@$A # was ghcr.io/frikkern/ci-postgres@$B" >>"$W/a.yml"
check "a comment at the end of a line is not a place" 0 "All 4 places"
tree "$A"; echo "        image: ghcr.io/frikkern/ci-postgres-tools:1" >>"$W/a.yml"
check "another package whose name starts the same is not a place" 0 "All 3 places"
tree "$A"; echo "        image: ghcr.io/frikkern/ci-postgres" >>"$W/a.yml"
check "a bare name, with no checksum, is red" 1 "1 of 4 places"

section "2. the copy, without a login"
tree "$A"
TOKEN=403 check "a private or missing package is red, with what to do" 1 "makes it public again"
MANIFEST=404 check "a copy nobody made is red, with what to do" 1 "Run the workflow ci-postgres-image.yml on main"
TOKEN=503 check "GHCR down is a warning, not a red" 0 "::warning::GHCR did not answer"
TOKEN=000 check "no network is a warning, not a red" 0 "::warning::GHCR did not answer"
BODY='{}' check "an answer 200 without a token is a warning, not a red" 0 "last: 200 without a token"
check "--pull asks for the digest it is given" 0 "without a login: $B" --pull "$B"
if grep -q "manifests/$B" "$CALLS"; then ok "and asks GHCR for exactly that one"; else bad "asked: $(cat "$CALLS")"; fi

if grep -q 'application/vnd.docker.distribution.manifest.v2+json' "$CALLS"; then ok "a copy for one machine type is accepted too"; else bad "Accept: $(cat "$CALLS")"; fi
mkdir "$TMP/bin"
for t in bash dirname grep sed awk cat find sort cut sleep; do ln -s "$(command -v "$t")" "$TMP/bin/$t"; done
rc=0; out="$(unset -f curl; PATH="$TMP/bin" bash "$SCRIPT" --pull "$A" 2>&1)" || rc=$?
if [ "$rc" -eq 2 ] && grep -q 'no curl' <<<"$out"; then ok "no curl is 'could not look', not a broken copy"; else bad "no curl: rc=$rc $out"; fi

section "3. --set"
tree "$A"
echo "      - run: docker run ghcr.io/frikkern/ci-postgres@$A ghcr.io/frikkern/ci-postgres:15 # not ghcr.io/frikkern/ci-postgres@$A" >>"$W/a.yml"
check "--set writes the file and every place" 0 "5 places now name $B" --set "$B"
check "after which the check is green" 0 "All 5 places"
if grep -qxF "      - run: docker run ghcr.io/frikkern/ci-postgres@$B ghcr.io/frikkern/ci-postgres@$B # not ghcr.io/frikkern/ci-postgres@$A" "$W/a.yml"; then ok "two on one line are both written, the comment after them is not"; else bad "the line became: $(tail -1 "$W/a.yml")"; fi
if grep -qxF '        # see ghcr.io/frikkern/ci-postgres:15' "$W/a.yml"; then ok "a comment line stands whole"; else bad "the comment became: $(grep '# see' "$W/a.yml")"; fi
if [ "$(cat "$W/ci-postgres-image.yml")" = "$(printf 'env:\n  TARGET: ghcr.io/frikkern/ci-postgres:15')" ]; then ok "the workflow that makes the copy is left alone"; else bad "--set changed too much"; fi

tree "$A"; echo "        image: ghcr.io/frikkern/ci-postgres" >>"$W/a.yml"
check "a bare name is not reported as written" 1 "1 of 4 places name another" --set "$B"

section "4. it never passes without looking"
check "a digest that is no digest" 2 "is not a digest" --set latest
echo "" >"$TMP/.github/ci-postgres.digest"
check "an empty file" 2 "must hold one digest"
rm "$TMP/.github/ci-postgres.digest"
check "no file" 2 "is missing"
tree "$A"; rm "$W/a.yml" "$W/b.yml"
check "no place at all" 2 "no workflow names"

harness_finish "ci-postgres-copy-check.test.sh"
