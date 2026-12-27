#!/usr/bin/env bash
# elixir-test-files.sh — the one definition of "every Elixir test file".
#
# WHY. api/mix.exs has always run two kinds of tests: api/test and each
# plugin's own api/priv/plugins/<plugin>/test. CI picked its files with a glob
# over api/test alone, written out in several places, so the 14 Barkifact test
# files ran in no pull request and on no push to main. Six of them had been
# failing since #36954 and nothing said so.
#
# elixir.yml, elixir-nightly.yml, elixir-impacted-tests.sh and
# elixir-test-partition.test.sh all ask this script. Nothing else may spell the
# glob: a new kind of test directory is added here and in mix.exs `test_paths`,
# and `--check` fails until the two agree.
#
# usage (paths are relative to api/, one per line, sorted):
#   elixir-test-files.sh            every test file
#   elixir-test-files.sh --count    how many there are
#   elixir-test-files.sh --dirs     the test directories that exist
#   elixir-test-files.sh --is-test PATH
#       exit 0 when PATH (repo-root or api-relative) names a test file, 1 when
#       not. The file need not exist: a deleted test is still a test path.
#   elixir-test-files.sh --plugin-tests PATH
#       PATH is a file of one plugin: print that plugin's test files.
#   elixir-test-files.sh --check
#       exit 1 when a tracked *_test.exs under api/ is not in the list, or when
#       mix.exs `test_paths` no longer names the same directories.
#
# exit 2 = the question could not be answered (no api/, no tests, bad usage).
# BP_ELIXIR_API_DIR points it at another api/ tree (the harnesses use it).
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
API_DIR="${BP_ELIXIR_API_DIR:-$ROOT/api}"
MIX_TEST_PATHS='test_paths: ["test" | Path.wildcard("priv/plugins/*/test")],'

die() {
  echo "elixir-test-files: $*" >&2
  exit 2
}

dirs() {
  local d
  cd -- "$API_DIR" 2>/dev/null || die "there is no api directory at $API_DIR"
  for d in test priv/plugins/*/test; do
    if [ -d "$d" ]; then printf '%s\n' "$d"; fi
  done
}

# Like mix's own discovery: every *_test.exs below a test directory, dot-paths
# left out.
files() {
  local ds d
  ds="$(dirs)"
  cd -- "$API_DIR"
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    find "$d" -type f -name '*_test.exs' -not -path '*/.*'
  done <<<"$ds" | LC_ALL=C sort
}

is_test() {
  local p="${1#api/}" rest
  case "$p" in
    test/*_test.exs) return 0 ;;
    priv/plugins/*/*)
      rest="${p#priv/plugins/}"
      case "${rest#*/}" in test/*_test.exs) return 0 ;; esac
      ;;
  esac
  return 1
}

check() {
  local listed tracked f rc=0
  grep -qF -- "$MIX_TEST_PATHS" "$API_DIR/mix.exs" || {
    echo "elixir-test-files: api/mix.exs no longer says \`$MIX_TEST_PATHS\`. Make dirs() and is_test() in this script name the same directories, then update MIX_TEST_PATHS." >&2
    rc=1
  }
  listed="$(files)"
  tracked="$(git -C "$API_DIR" ls-files -- '*_test.exs')" || die "git could not list the tracked files under $API_DIR"
  [ -n "$tracked" ] || die "git tracks no *_test.exs under $API_DIR"
  while IFS= read -r f; do
    if [ ! -f "$API_DIR/$f" ]; then continue; fi
    if ! grep -qxF -- "$f" <<<"$listed"; then
      echo "elixir-test-files: api/$f is a test file that CI would never run: it is outside every directory this script lists." >&2
      rc=1
    fi
  done <<<"$tracked"
  while IFS= read -r f; do
    is_test "$f" || {
      echo "elixir-test-files: $f is listed, but --is-test says it is not a test." >&2
      rc=1
    }
  done <<<"$listed"
  [ "$rc" -ne 0 ] || echo "elixir-test-files: $(grep -c . <<<"$listed") test files, $(grep -c '^priv/plugins/' <<<"$listed" || true) of them in plugins; every tracked one is listed."
  return "$rc"
}

case "${1:-}" in
  '' | --count)
    out="$(files)"
    [ -n "$out" ] || die "found no test files under $API_DIR"
    if [ "${1:-}" = --count ]; then grep -c . <<<"$out"; else printf '%s\n' "$out"; fi
    ;;
  --dirs) dirs ;;
  --is-test)
    [ "$#" -eq 2 ] || die "--is-test needs one path"
    is_test "$2"
    ;;
  --plugin-tests)
    [ "$#" -eq 2 ] || die "--plugin-tests needs one path"
    p="${2#api/}"
    case "$p" in priv/plugins/*/*) ;; *) die "'$2' is not a file of a plugin" ;; esac
    p="${p#priv/plugins/}"
    out="$(files)"
    awk -v pre="priv/plugins/${p%%/*}/test/" 'index($0, pre) == 1' <<<"$out"
    ;;
  --check) check ;;
  *) die "unknown argument '$1' (see the usage lines at the top of this file)" ;;
esac
