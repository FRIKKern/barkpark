#!/usr/bin/env bash
# Shows that scripts/release-prebuilt.sh never changes or deletes a published
# release, and never reads a failed lookup as "there is no release".
#
# The stub gh keeps releases in a folder, one file per release: "draft <files>"
# or "published <files>", named by id. It logs every write. $FAIL names faults
# to play: get<N>=<message> for the first N reads, create, publish (refused),
# lost (published, but the answer is lost). A jq filter is not run here; the
# stub answers in the filter's output form, and that form is checked.
#
# Run: bash scripts/release-prebuilt-selftest.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
pass=0
fail=0

cat > "$WORK/gh" <<'STUB'
#!/usr/bin/env bash
set -u
R="$STUB/releases"
say() { echo "$*" >> "$STUB/writes"; }
case "$1 $2" in
  "release create")
    [ "$FAIL" != create ] || { echo "HTTP 422: Validation Failed" >&2; exit 1; }
    case " $* " in *" --draft "*) state=draft ;; *) state=published ;; esac
    names=""; for a in "$@"; do case "$a" in out/*) names="$names ${a#out/}" ;; esac; done
    say "create-$state"; echo "$state$names" > "$R/$((100 + $(ls "$R" | wc -l)))" ;;
  "api repos/o/r/releases/tags/build-deadbeef")
    if [ -n "$GETS" ]; then
      n=$(( $(cat "$STUB/gets" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/gets"
      [ "$n" -gt "$GETS" ] || { echo "HTTP 503: Service Unavailable" >&2; exit 1; }
    fi
    f="$(grep -l '^published' "$R"/* 2>/dev/null | head -1)"
    [ -n "$f" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    echo "draft=false"; tr ' ' '\n' < "$f" | tail -n +2 ;;
  "api --paginate")
    for f in "$R"/*; do [ -f "$f" ] || continue
      if grep -q '^draft' "$f"; then echo "${f##*/} $(cut -d' ' -f2- "$f") "; fi; done ;;
  "api -X")
    id="${4##*/}"; say "$3-$id"
    [ "$FAIL" != publish ] || { echo "HTTP 422: Validation Failed" >&2; exit 1; }
    sed -i.bak 's/^draft/published/' "$R/$id"; rm -f "$R/$id.bak"
    [ "$FAIL" != lost ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; } ;;
  *) say "UNEXPECTED $*"; exit 1 ;;
esac
STUB
chmod +x "$WORK/gh"

ALL="a.tar.zst a.tar.zst.sha256 stamp.json"

# arm <label> <exit> <writes> <published releases afterwards> [release ...]
arm() {
  local label="$1" want_rc="$2" want_writes="$3" want_pub="$4" out rc writes pub i=1 r
  shift 4
  export STUB="$WORK/state"; rm -rf "$STUB"; mkdir -p "$STUB/releases"; : > "$STUB/writes"
  for r in "$@"; do echo "$r" > "$STUB/releases/$i"; i=$((i + 1)); done
  out="$(GITHUB_REPOSITORY=o/r GH_BIN="$WORK/gh" GH_RETRY_BASE_SLEEP=0 GH_RETRY_MAX_ATTEMPTS=2 \
    bash "$ROOT/scripts/release-prebuilt.sh" deadbeef out/a.tar.zst out/a.tar.zst.sha256 out/stamp.json 2>&1)"
  rc=$?
  writes="$(paste -s -d' ' "$STUB/writes")"
  pub="$(cat "$STUB"/releases/* 2>/dev/null | grep '^published' | cut -d' ' -f2- | paste -s -d'|' -)"
  if [ "$rc" = "$want_rc" ] && [ "$writes" = "$want_writes" ] && [ "$pub" = "$want_pub" ]; then
    echo "PASS $label"; pass=$((pass + 1))
  else
    echo "FAIL $label: exit $rc (want $want_rc), writes '$writes' (want '$want_writes'), published '$pub' (want '$want_pub')"
    printf '%s\n' "$out"; fail=$((fail + 1))
  fi
}

export FAIL="" GETS=""
arm "no release: draft made, then published" 0 "create-draft PATCH-100" "$ALL"
arm "rerun, published and complete: nothing written" 0 "" "$ALL" "published $ALL"
arm "published beside an old draft: nothing written" 0 "" "$ALL" "draft a.tar.zst" "published $ALL"
arm "published without the checksum: refused, nothing written" 1 "" "a.tar.zst stamp.json" "published a.tar.zst stamp.json"
arm "complete draft left behind: published, nothing uploaded" 0 "PATCH-1" "$ALL" "draft $ALL"
arm "unfinished draft left behind: left alone, new one published" 0 "create-draft PATCH-101" "$ALL" "draft a.tar.zst"
GETS=2 arm "lookup fails twice on a published release: nothing written" 0 "" "$ALL" "published $ALL"
GETS=9 arm "lookup keeps failing: stops, nothing written" 1 "" "$ALL" "published $ALL"
FAIL=lost arm "publish worked but its answer was lost: succeeds" 0 "create-draft PATCH-100 PATCH-100" "$ALL"
FAIL=publish arm "publish refused: fails, nothing published" 1 "create-draft PATCH-100" ""
FAIL=create arm "create refused: fails, nothing published" 1 "" ""

echo "release-prebuilt selftest: $pass passed, $fail failed"
[ "$fail" -eq 0 ] && [ "$pass" -eq 11 ]
