#!/usr/bin/env bash
# Name the Ubuntu archive as an apt source when the runner booted without one.
# Called by the libxml2-utils installs in .github/workflows/elixir.yml (job
# mix-test), elixir-nightly.yml and core-without-owned-tables.yml, after the
# first `apt-get update` and before the install.
#
# 2026-12-09 to 2026-12-10: five main tips went red on `libxml2-utils could
# not be installed after 3 attempts` (281da217b, dd2dccf66, 65d3d49df,
# dd8e0093b, df7f939f5; issue #36553). Every one ran on hosted image
# ubuntu-26.04 20261207.23, and on every one `apt-get update` fetched
# packages.microsoft.com and nothing else: no archive.ubuntu.com, no
# apt-mirrors.txt. Jobs on the same image that passed read the mirror list
# and the azure archive. The VM had no Ubuntu source, so each install said
# "Unable to locate package". Retries and the DNS fallback cannot fix a source
# that is not there.
#
# This adds a source only when apt's index does not know the package. It
# never exits non-zero, so it cannot red a job by itself: the install is still
# retried and still the decision, and the step still reds when xmllint is absent.
#
#   scripts/ci-apt-ubuntu-archive.sh libxml2-utils
set -u
pkg="${1:-libxml2-utils}"
sources_dir="${APT_ARCHIVE_SOURCES_DIR:-/etc/apt/sources.list.d}"
os_release="${APT_ARCHIVE_OS_RELEASE:-/etc/os-release}"
keyrings="${APT_ARCHIVE_KEYRINGS:-/usr/share/keyrings/ubuntu-archive-keyring.gpg /usr/share/keyrings/ubuntu-archive-keyring.pgp}"
cache_cmd="${APT_ARCHIVE_CACHE_CMD:-apt-cache}"
update_cmd="${APT_ARCHIVE_UPDATE_CMD:-sudo apt-get update}"
sudo_cmd="${APT_ARCHIVE_SUDO-sudo}"
target="$sources_dir/ci-ubuntu-archive.sources"

if $cache_cmd show "$pkg" >/dev/null 2>&1; then
  echo "ci-apt-ubuntu-archive: apt's index knows $pkg; the sources are left as they are"
  exit 0
fi
if [ -e "$target" ]; then
  echo "ci-apt-ubuntu-archive: $target is already in place"
  exit 0
fi
codename="$(sed -n 's/^VERSION_CODENAME=//p' "$os_release" 2>/dev/null | tr -d '"' | head -1)"
if [ -z "$codename" ]; then
  echo "ci-apt-ubuntu-archive: no VERSION_CODENAME in $os_release; the sources are left as they are"
  exit 0
fi

echo "::warning::apt's index does not know $pkg, so this VM has no Ubuntu archive source; adding http://archive.ubuntu.com/ubuntu for $codename"
echo "ci-apt-ubuntu-archive: the sources this VM booted with:"
ls -la "$sources_dir" 2>&1 | sed 's/^/  /'

keyring=""
for k in $keyrings; do
  if [ -f "$k" ]; then keyring="$k"; break; fi
done
{
  printf 'Types: deb\nURIs: http://archive.ubuntu.com/ubuntu\n'
  printf 'Suites: %s %s-updates %s-security\nComponents: main universe\n' "$codename" "$codename" "$codename"
  if [ -n "$keyring" ]; then printf 'Signed-By: %s\n' "$keyring"; fi
} | $sudo_cmd tee "$target" >/dev/null || {
  echo "ci-apt-ubuntu-archive: could not write $target; the install runs on the sources it has"
  exit 0
}
$update_cmd || echo "ci-apt-ubuntu-archive: apt-get update failed after the source was added; the install decides"
exit 0
