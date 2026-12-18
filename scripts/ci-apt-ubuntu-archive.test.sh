#!/usr/bin/env bash
# Tests for scripts/ci-apt-ubuntu-archive.sh. No network, no sudo, no apt:
# the sources dir, os-release and keyring are temp files, and apt-cache and
# apt-get update are stand-ins that only record what they were asked.
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
here="$(cd "$(dirname "$0")" && pwd)"
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want [$3] got [$2]"; fi; }

harness_tmpdir ci-apt-ubuntu-archive || exit 1
tmp="$TMP"
# The stand-ins are called by path, never looked up on PATH, so apt itself is
# never reached; each must still be written and executable.
{ mkdir -p "$tmp/sources" &&
  printf 'NAME="Ubuntu"\nVERSION_CODENAME=resolute\n' >"$tmp/os-release" &&
  : >"$tmp/keyring.gpg" &&
  printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/known" &&
  printf '#!/usr/bin/env bash\nexit 100\n' >"$tmp/unknown" &&
  printf '#!/usr/bin/env bash\necho ran >>"%s/updates"\n' "$tmp" >"$tmp/update" &&
  chmod +x "$tmp/known" "$tmp/unknown" "$tmp/update" &&
  [ -x "$tmp/known" ] && [ -x "$tmp/unknown" ] && [ -x "$tmp/update" ]; } \
  || { echo "ci-apt-ubuntu-archive.test.sh: could not build the fixture in $tmp" >&2; exit 1; }
target="$tmp/sources/ci-ubuntu-archive.sources"

run() {
  APT_ARCHIVE_SUDO= APT_ARCHIVE_SOURCES_DIR="$tmp/sources" APT_ARCHIVE_OS_RELEASE="$tmp/os-release" \
    APT_ARCHIVE_KEYRINGS="$tmp/missing.pgp $tmp/keyring.gpg" APT_ARCHIVE_UPDATE_CMD="$tmp/update" \
    APT_ARCHIVE_CACHE_CMD="$1" bash "$here/ci-apt-ubuntu-archive.sh" libxml2-utils >/dev/null 2>&1
}
updates() { [ -f "$tmp/updates" ] && wc -l <"$tmp/updates" | tr -d ' ' || echo 0; }

run "$tmp/known"; check "exits 0 when apt knows the package" "$?" "0"
check "a known package writes no source" "$([ -e "$target" ] && echo yes || echo no)" "no"
check "a known package runs no update" "$(updates)" "0"

run "$tmp/unknown"; check "exits 0 when apt does not know the package" "$?" "0"
check "an unknown package writes the source" "$([ -e "$target" ] && echo yes || echo no)" "yes"
check "the source names the archive" "$(grep -c '^URIs: http://archive.ubuntu.com/ubuntu$' "$target")" "1"
check "the suites are the VM's codename" "$(grep '^Suites:' "$target")" "Suites: resolute resolute-updates resolute-security"
check "the component holding libxml2-utils is listed" "$(grep -c '^Components: main' "$target")" "1"
check "the first keyring that exists signs it" "$(grep '^Signed-By:' "$target")" "Signed-By: $tmp/keyring.gpg"
check "the index is refreshed once after the add" "$(updates)" "1"

before="$(cat "$target")"
run "$tmp/unknown"; check "a second call exits 0" "$?" "0"
check "a second call rewrites nothing" "$(cat "$target")" "$before"
check "a second call refreshes nothing more" "$(updates)" "1"

rm -f "$target" "$tmp/updates" && printf 'NAME="Ubuntu"\n' >"$tmp/os-release" || exit 1
run "$tmp/unknown"; check "exits 0 without a codename" "$?" "0"
check "no codename writes no source" "$([ -e "$target" ] && echo yes || echo no)" "no"

printf 'VERSION_CODENAME="resolute"\n' >"$tmp/os-release" || exit 1
APT_ARCHIVE_SUDO= APT_ARCHIVE_SOURCES_DIR="$tmp/nonexistent" APT_ARCHIVE_OS_RELEASE="$tmp/os-release" \
  APT_ARCHIVE_KEYRINGS="$tmp/missing.pgp" APT_ARCHIVE_UPDATE_CMD="$tmp/update" \
  APT_ARCHIVE_CACHE_CMD="$tmp/unknown" bash "$here/ci-apt-ubuntu-archive.sh" >/dev/null 2>&1
check "exits 0 when the source cannot be written" "$?" "0"
check "an unwritten source runs no update" "$(updates)" "0"

harness_finish "ci-apt-ubuntu-archive.test.sh"
