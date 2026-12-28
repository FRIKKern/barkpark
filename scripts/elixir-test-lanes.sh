#!/usr/bin/env bash
# elixir-test-lanes.sh — run one Test cell's files in several BEAMs at once, on
# the one runner the cell already has.
#
# WHY. 87% of the suite's time is `async: false` modules, and ExUnit runs those
# one at a time. The hosted runner has 4 cores; its 1-minute load was about 2
# through the sync part, with 13 of 16 GB free (runs 50994742915 and
# 50993843886, 2026-12-22). More cells would cost more CI places. A second BEAM
# does not.
#
# WHAT A LANE SHARES WITH ANOTHER LANE: the CPU, the network, $HOME and the
# process table. It has its own of everything `async: false` protects:
#   * the BEAM: application env, named processes, ETS tables;
#   * the database SERVER (PGPORT 5432, 5433, ...), not just the database:
#     pg_stat_activity, pg_locks and roles are per server, and tests read them;
#   * the working tree and /tmp: an overlay is mounted over the workspace at
#     the SAME path, in the lane's own mount namespace. What a test plants in
#     lib/, priv/ or test/ is seen by its own lane only.
# Inside a lane, sync modules still run one at a time.
#
# CLOCK FILES RUN ALONE. A file that reads a clock (CLOCK_RE) is in no lane. It
# runs after every lane has ended, in one BEAM, as the whole cell used to.
#
# FAIL-CLOSED. The lanes and the clock list must add up to exactly the input,
# each file once, or nothing runs (exit 2). Any red part makes the step red. A
# lane that cannot be set up is red; it never falls back to a smaller run.
#
# elixir-nightly.yml does not use this. Its `--slowest 100` runs one test at a
# time so the times it prints are clean, and one run without lanes is what tells
# a test the lanes disturb from a test that is flaky anyway.
#
# usage (cwd: api/):
#   elixir-test-lanes.sh --files LIST --lanes N --out DIR -- mix test
#   elixir-test-lanes.sh --plan  --files LIST --lanes N     print <part>\t<file>
#
# N = 1, or fewer than LANES_MIN_FILES files to share out: one BEAM runs every file with the
# command as given. Lanes need Linux and passwordless sudo.
# DIR must not be under /tmp: each lane covers /tmp with its own.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CLOCK_RE=':timer\.(tc|now_diff)|monotonic_time'
MIN_FILES="${LANES_MIN_FILES:-40}"
BASE_PORT="${LANES_BASE_PORT:-5432}"

die() { echo "elixir-test-lanes: $*" >&2; exit 2; }

# As root, inside the lane's own mount namespace: cover the workspace and /tmp,
# then become the calling user again with exactly the environment saved for the
# lane (sudo resets PATH and drops LD_*).
if [ "${1:-}" = "--enter" ]; then
  lane="$2" ws="$3" cwd="$4" uid="$5" gid="$6"
  shift 6
  mount -t overlay overlay -o "lowerdir=$ws,upperdir=$lane/upper,workdir=$lane/work" "$ws"
  mount --bind "$lane/tmp" /tmp
  cd "$cwd" # again: the old cwd is still the tree under the overlay
  # shellcheck disable=SC2016 # expanded by the inner bash
  exec setpriv --reuid "$uid" --regid "$gid" --init-groups env -i /bin/bash -c '
    . "$1/env.sh"; rm -f "$1/env.sh"; echo $$ >"$1/pid"; shift; exec "$@"' lane "$lane" "$@"
fi

plan_only="" list="" lanes="" out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --plan) plan_only=1; shift ;;
    --files) list="$2"; shift 2 ;;
    --lanes) lanes="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --) shift; break ;;
    *) die "unknown argument '$1'" ;;
  esac
done
[ -s "$list" ] || die "the file list '$list' is missing or empty"
case "$lanes" in '' | 0 | *[!0-9]*) die "--lanes '$lanes' is not a positive integer" ;; esac

work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/test-lanes.XXXXXX")"
LC_ALL=C sort -u "$list" | sed '/^$/d' >"$work/all"
total="$(wc -l <"$work/all" | tr -d ' ')"
[ "$total" -gt 0 ] || die "the file list '$list' holds no paths" # a bare \`mix test\` runs the WHOLE suite
[ "$total" -ge "$MIN_FILES" ] || lanes=1

: >"$work/clock"
if [ "$lanes" -gt 1 ]; then
  while IFS= read -r f; do
    [ -r "$f" ] || die "test file '$f' is not readable from $PWD"
    if grep -qE "$CLOCK_RE" "$f"; then echo "$f" >>"$work/clock"; fi
  done <"$work/all"
  LC_ALL=C comm -23 "$work/all" "$work/clock" >"$work/rest"
  # Too few files to share out once the clock files are gone: one BEAM for all.
  [ "$(wc -l <"$work/rest")" -ge "$MIN_FILES" ] || { lanes=1; : >"$work/clock"; }
fi
if [ "$lanes" -eq 1 ]; then
  cp "$work/all" "$work/lane1"
else
  for k in $(seq 1 "$lanes"); do
    ELIXIR_PARTITION_P1_EXTRA=0 bash "$HERE/elixir-test-partition.sh" --cell "$k" "$lanes" \
      <"$work/rest" >"$work/lane$k"
    # A bare `mix test` runs the WHOLE suite, so an empty lane must not start.
    [ -s "$work/lane$k" ] || die "lane $k of $lanes got no files — refusing"
  done
fi
cat "$work/clock" "$work"/lane[0-9]* | LC_ALL=C sort >"$work/union"
cmp -s "$work/union" "$work/all" || die "the lanes do not hold every file exactly once — refusing"

if [ -n "$plan_only" ]; then
  for k in $(seq 1 "$lanes"); do sed "s/^/lane$k	/" "$work/lane$k"; done
  sed 's/^/clock	/' "$work/clock"
  exit 0
fi

[ $# -gt 0 ] || die "no command after --"
[ -n "$out" ] || die "--out is required"
mkdir -p "$out"
dog="$HERE/ci-test-watchdog.sh"
timings="${BARKPARK_TEST_TIMINGS:-}"

read_list() { # read_list FILE -> files=()
  files=()
  while IFS= read -r f; do files+=("$f"); done <"$1"
}

if [ "$lanes" -eq 1 ]; then
  read_list "$work/lane1"
  echo "one lane: $total test files"
  exec bash "$dog" --out "$out" -- "$@" "${files[@]}"
fi

case "$work/" in /tmp/*) die "the work directory $work is under /tmp, which every lane covers. Set RUNNER_TEMP." ;; esac
ws="${LANES_WORKSPACE:-$(cd -- "$HERE/.." && pwd)}"
# Same number of async tests at once as one BEAM would run (2 per core).
cases=$((2 * $(nproc) / lanes))
[ "$cases" -ge 1 ] || cases=1

# shellcheck disable=SC2329 # called by the traps below
stop_lanes() {
  local p
  # A part that is already gone, or has no pid yet, must not stop the loop.
  for p in "$work"/l*/pid; do
    if [ -s "$p" ]; then kill -TERM "$(cat "$p")" 2>/dev/null || true; fi
  done
  if [ -n "$clock_pid" ]; then kill -TERM "$clock_pid" 2>/dev/null || true; fi
  exit "$1"
}
clock_pid=""
trap 'stop_lanes 143' TERM
trap 'stop_lanes 130' INT

start_lane() { # start_lane K CMD... — in the background; its output is lane K's log
  local k="$1" lane="$work/l$1" port=$((BASE_PORT + $1 - 1))
  shift
  mkdir -p "$lane/upper" "$lane/work" "$lane/tmp"
  chmod 1777 "$lane/tmp"
  (
    umask 077
    export PGPORT="$port" TMPDIR=/tmp # the lane's own /tmp, whatever the caller had
    unset TEMP TMP
    export DATABASE_URL="ecto://postgres:postgres@localhost:$port/${PGDATABASE:-barkpark_test}"
    if [ -n "$timings" ]; then export BARKPARK_TEST_TIMINGS="$work/timings.$k"; fi
    export -p >"$lane/env.sh"
  )
  read_list "$work/lane$k"
  echo "lane $k: ${#files[@]} test files, Postgres on $port, max_cases $cases"
  set -- sudo -n unshare --mount --propagation private -- /bin/bash "$HERE/elixir-test-lanes.sh" --enter \
    "$lane" "$ws" "$PWD" "$(id -u)" "$(id -g)" \
    bash "$dog" --out "$out/lane$k" -- "$@" --max-cases "$cases" "${files[@]}"
  # Lane 1 is what the log shows live. The others are printed when they end.
  if [ "$k" -eq 1 ]; then "$@" & else "$@" >"$lane/log" 2>&1 & fi
  pids="$pids $!"
}

pids="" red=0 k=0
for k in $(seq 1 "$lanes"); do start_lane "$k" "$@"; done
echo "clock files, alone after the lanes: $(wc -l <"$work/clock" | tr -d ' ')"

k=0 summary=""
for p in $pids; do
  k=$((k + 1)) rc=0
  wait "$p" || rc=$?
  rm -f "$work/l$k/pid" # the number may belong to another process from here on
  if [ "$k" -gt 1 ]; then
    printf '\n===== lane %s output =====\n' "$k"
    cat "$work/l$k/log"
  fi
  summary="$summary lane$k=$rc"
  if [ "$rc" -ne 0 ] && [ "$red" -eq 0 ]; then red="$rc"; fi
done

if [ -s "$work/clock" ]; then
  read_list "$work/clock"
  printf '\n===== clock files (%s), nothing beside them =====\n' "${#files[@]}"
  rc=0
  if [ -n "$timings" ]; then export BARKPARK_TEST_TIMINGS="$work/timings.clock"; fi
  bash "$dog" --out "$out/clock" -- "$@" "${files[@]}" & # so the traps can stop it
  clock_pid=$!
  wait "$clock_pid" || rc=$?
  clock_pid=""
  summary="$summary clock=$rc"
  if [ "$rc" -ne 0 ] && [ "$red" -eq 0 ]; then red="$rc"; fi
fi

if [ -n "$timings" ]; then
  mkdir -p "$(dirname -- "$timings")"
  cat "$work"/timings.* >"$timings" 2>/dev/null || true
fi
low="$(cat "$out"/*/mem_low 2>/dev/null | sort -n | sed -n 1p)" || true # no sample is not a red
echo "lowest free memory in this job's test step: ${low:-?} MB"
echo "exit codes:$summary"
if [ "$red" -ne 0 ]; then echo "::error::the Test cell is red (exit codes:$summary). The failures are printed above, per lane."; fi
exit "$red"
