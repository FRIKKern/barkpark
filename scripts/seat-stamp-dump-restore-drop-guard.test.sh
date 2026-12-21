#!/usr/bin/env bash
#
# seat-stamp-dump-restore-drop-guard.test.sh — scripts/seat-stamp-dump-restore.test.sh
# drops only the databases it created in the same run (task-018e79d8734a1b08).
#
# Runs that script with stand-ins for psql, pg_dump, pg_restore, createdb and
# dropdb first on PATH. No database is touched. Two cases:
#
#   1. createdb refuses the first name (a database already holds it): the run
#      stops (exit 2) and dropdb is never called.
#   2. createdb makes the first name and refuses the second: the run stops
#      (exit 2) and dropdb is called for the first name only.
#
# Wired: an arm of the orphan-harnesses leg in .github/shell-harness-legs.json
# (stand-ins only, so it runs in CI). By hand:
#   scripts/seat-stamp-dump-restore-drop-guard.test.sh
#
# EXIT: 0 both cases hold · 1 a case failed.

set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="$HERE/seat-stamp-dump-restore.test.sh"
harness_tmpdir seatstamp-guard || exit 1
WORK="$TMP"

check() { # name, expected, actual
  if [ "$2" = "$3" ]; then
    ok "$1"
  else
    bad "$1: expected [$2], got [$3]"
  fi
}

# Stand-ins. createdb succeeds for the first $CREATEDB_OK calls, then refuses
# as if the name were taken; every call is logged. Each stand-in must be the
# one PATH finds first, or the run would reach a real database tool.
make_bin() {
  local bin="$1" tool
  mkdir -p "$bin" || return 1
  cat >"$bin/psql" <<'SH' || return 1
#!/usr/bin/env bash
case "$*" in *"FROM pg_trigger WHERE tgname"*) echo 1 ;; esac
[ -t 0 ] || cat >/dev/null
exit 0
SH
  cat >"$bin/pg_dump" <<'SH' || return 1
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] && echo "pg_dump (stand-in)"
exit 0
SH
  printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/pg_restore" || return 1
  cat >"$bin/createdb" <<'SH' || return 1
#!/usr/bin/env bash
n=$(wc -l <"$GUARD_LOG_DIR/createdb.log" 2>/dev/null || echo 0)
echo "$1" >>"$GUARD_LOG_DIR/createdb.log"
if [ "$n" -lt "$CREATEDB_OK" ]; then exit 0; fi
echo "createdb: error: database \"$1\" already exists" >&2
exit 1
SH
  cat >"$bin/dropdb" <<'SH' || return 1
#!/usr/bin/env bash
for a in "$@"; do case "$a" in -*) ;; *) echo "$a" >>"$GUARD_LOG_DIR/dropdb.log" ;; esac; done
exit 0
SH
  chmod +x "$bin"/* || return 1
  for tool in psql pg_dump pg_restore createdb dropdb; do
    [ -x "$bin/$tool" ] && [ "$(PATH="$bin:$PATH" command -v "$tool")" = "$bin/$tool" ] || return 1
  done
}

# setup_case runs in this shell, not in the command substitution below, so a
# fixture that cannot be built stops the run before the target ever starts.
setup_case() { # dir
  local dir="$1"
  mkdir -p "$dir/tmp" && make_bin "$dir/bin" && : >"$dir/createdb.log" && : >"$dir/dropdb.log" \
    || { echo "seat-stamp-dump-restore-drop-guard.test.sh: could not build the stand-ins in $dir" >&2; exit 1; }
}

run_case() { # dir, createdb_ok
  local dir="$1"
  PATH="$dir/bin:$PATH" GUARD_LOG_DIR="$dir" CREATEDB_OK="$2" TMPDIR="$dir/tmp/" \
    SEAT_STAMP_SCHEMA_DB=stand_in_schema bash "$TARGET" </dev/null >"$dir/out.log" 2>&1
  echo $?
}

c1="$WORK/c1"
setup_case "$c1"
rc="$(run_case "$c1" 0)"
check "1: a taken first name stops the run" 2 "$rc"
check "1: createdb was asked once" 1 "$(wc -l <"$c1/createdb.log" | tr -d ' ')"
check "1: nothing is dropped" "" "$(cat "$c1/dropdb.log")"

c2="$WORK/c2"
setup_case "$c2"
rc="$(run_case "$c2" 1)"
first="$(sed -n 1p "$c2/createdb.log")"
second="$(sed -n 2p "$c2/createdb.log")"
check "2: a taken second name stops the run" 2 "$rc"
check "2: createdb was asked twice" 2 "$(wc -l <"$c2/createdb.log" | tr -d ' ')"
check "2: only the database this run made is dropped" "$first" "$(cat "$c2/dropdb.log")"
check "2: the taken name is not dropped" no "$(grep -qx "$second" "$c2/dropdb.log" && echo yes || echo no)"

harness_finish "seat-stamp-dump-restore-drop-guard.test.sh"
