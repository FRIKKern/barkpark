#!/usr/bin/env bash
# Shows that scripts/release-prebuilt.sh never uploads to a published release.
# Each arm runs it against a stub gh that logs every call, and compares the exit
# code and the writes (create, delete, upload) with what is expected.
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
echo "$*" >> "$STUB_LOG"
case "$2" in
  view) [ -n "$STUB_VIEW" ] || { echo "${STUB_VIEW_ERROR:-release not found}" >&2; exit 1; }; printf '%b\n' "$STUB_VIEW" ;;
  create) [ -z "${STUB_CREATE_ERROR:-}" ] || { echo "$STUB_CREATE_ERROR" >&2; exit 1; } ;;
esac
STUB
chmod +x "$WORK/gh"

# arm <label> <expected exit> <expected writes, in order>   (reads STUB_VIEW etc.)
arm() {
  local out rc writes
  : > "$WORK/log"
  out="$(STUB_LOG="$WORK/log" GH_BIN="$WORK/gh" GH_RETRY_BASE_SLEEP=0 \
    bash "$ROOT/scripts/release-prebuilt.sh" deadbeef out/a.tar.zst out/a.tar.zst.sha256 out/stamp.json 2>&1)"
  rc=$?
  writes="$(awk '$2 != "view" { printf "%s%s", sep, $2; sep = " " }' "$WORK/log")"
  if [ "$rc" = "$2" ] && [ "$writes" = "$3" ]; then
    echo "PASS $1"; pass=$((pass + 1))
  else
    echo "FAIL $1: exit $rc (expected $2), writes '$writes' (expected '$3')"
    printf '%s\n' "$out"; fail=$((fail + 1))
  fi
}

ALL='a.tar.zst\na.tar.zst.sha256\nstamp.json'
export STUB_VIEW STUB_VIEW_ERROR STUB_CREATE_ERROR

STUB_VIEW=''
arm "no release: created" 0 "create"
create="$(grep ' create ' "$WORK/log")"
if [[ "$create" == *"out/a.tar.zst out/a.tar.zst.sha256 out/stamp.json" && "$create" == *"--latest=false"* ]]; then
  echo "PASS create carries all three files and is not the latest release"; pass=$((pass + 1))
else
  echo "FAIL create call: $create"; fail=$((fail + 1))
fi

STUB_VIEW="false\n$ALL"
arm "rerun, published and complete: nothing written" 0 ""
STUB_VIEW='false\na.tar.zst\nstamp.json'
arm "published without the checksum: refused, nothing written" 1 ""
STUB_VIEW='false'
arm "published without files: refused, nothing written" 1 ""
STUB_VIEW="true\n$ALL"
arm "draft left behind: deleted and made again" 0 "delete create"

STUB_VIEW='' STUB_VIEW_ERROR='HTTP 500 (https://api.github.com/)'
arm "lookup failed: create is tried" 0 "create"
STUB_VIEW_ERROR='' STUB_CREATE_ERROR='HTTP 422: Validation Failed (already_exists)'
arm "create refused: the step fails" 1 "create"

echo "release-prebuilt selftest: $pass passed, $fail failed"
[ "$fail" -eq 0 ] && [ "$pass" -eq 8 ]
