#!/usr/bin/env bash
# Harness for scripts/elixir-test-lanes.sh, which runs one Elixir Test cell's
# files in several BEAMs. A defect there is a smaller suite, a red that prints
# green, or two lanes that disturb each other. `mix test` is a stub here.
#
# Case 5 mounts real lanes, so it runs on GitHub's own runners only, and there
# it must run. The other cases run anywhere; 6 and 7 stand in for sudo.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/elixir-test-lanes.sh"
. "$HERE/lib/harness.sh"
harness_tmpdir elixir-test-lanes || exit 1
export RUNNER_TEMP="$TMP/rt"
unset BARKPARK_TEST_TIMINGS
mkdir -p "$TMP/ws/api/test" "$TMP/ws/api/priv/plugins/p/test" "$RUNNER_TEMP"
cd "$TMP/ws/api" || exit 1

for i in $(seq 1 60); do echo "# plain" >"test/f${i}_test.exs"; done
echo '{us, _} = :timer.tc(fn -> :ok end)' >test/f7_test.exs
echo 'started = System.monotonic_time(:millisecond)' >test/f8_test.exs
# A plugin's own tests (scripts/elixir-test-files.sh lists them) are files like any other.
echo "# plain" >priv/plugins/p/test/plain_test.exs
echo ':timer.tc(fn -> :ok end)' >priv/plugins/p/test/tick_test.exs
ls test/*_test.exs priv/plugins/p/test/*_test.exs | LC_ALL=C sort >"$TMP/list"

# The stub `mix test`: one line per file it was given, plus what the lane sees.
cat >"$TMP/stub.sh" <<'EOF'
me="${BARKPARK_TEST_TIMINGS##*.}"
echo "stub $me port=${PGPORT:-none} uid=$(id -u) odd=[$ODD] args=$*"
echo "start $me $(date +%s)" >>"$SEEN/when"
for a in "$@"; do case "$a" in *_test.exs) echo "$a" >>"$SEEN/$me"; printf '%s\t1.0\t1.0\n' "$a" >>"$BARKPARK_TEST_TIMINGS" ;; esac; done
echo "$me" >"planted-$me"; echo "$me" >"/tmp/lanes-probe-$me"
sleep "${NAP:-0}"
ls planted-* >"$SEEN/tree-$me"; ls /tmp/lanes-probe-* >"$SEEN/tmp-$me"
echo "end $me $(date +%s)" >>"$SEEN/when"
case " $RED " in *" $me "*) echo "boom in $me"; exit 2 ;; esac
EOF

section "1. the plan holds every file exactly once"
for n in 2 3; do
  bash "$SCRIPT" --plan --files "$TMP/list" --lanes "$n" >"$TMP/plan"
  if [ "$(cut -f2 "$TMP/plan" | LC_ALL=C sort)" = "$(cat "$TMP/list")" ]; then ok "n=$n: the parts add up to the list, no file twice"
  else bad "n=$n: a file is lost or doubled"; fi
  parts="$(cut -f1 "$TMP/plan" | sort -u | tr '\n' ' ')"
  want="clock $(for k in $(seq 1 "$n"); do printf 'lane%s ' "$k"; done)"
  if [ "$parts" = "$want" ]; then ok "n=$n: parts are $parts"; else bad "n=$n: parts are '$parts', want '$want'"; fi
done

section "2. files that read a clock are in no lane"
if [ "$(awk '$1 == "clock" { print $2 }' "$TMP/plan" | tr '\n' ' ')" = "priv/plugins/p/test/tick_test.exs test/f7_test.exs test/f8_test.exs " ]; then ok "exactly the three clock files, the plugin's too"
else bad "clock part: $(awk '$1 == "clock"' "$TMP/plan")"; fi
if grep -q '^lane[0-9]	priv/plugins/p/test/plain_test.exs$' "$TMP/plan"; then ok "a plugin's test gets a lane"; else bad "the plugin's test is in no lane"; fi

section "3. one lane is the old command"
one() { # one LIST LANES -> output in $TMP/one
  rm -rf "$TMP/seen"; mkdir -p "$TMP/seen"
  SEEN="$TMP/seen" ODD=x RED="" BARKPARK_TEST_TIMINGS="$TMP/seen/t.single" \
    bash "$SCRIPT" --files "$1" --lanes "$2" --out "$TMP/o" -- bash "$TMP/stub.sh" >"$TMP/one" 2>&1
}
head -10 "$TMP/list" >"$TMP/short"
one "$TMP/short" 2
if [ "$(cat "$TMP/seen/single")" = "$(cat "$TMP/short")" ] && ! grep -q -- --max-cases "$TMP/one"; then ok "10 files: one BEAM, every file, no extra flag"
else bad "10 files: $(cat "$TMP/one")"; fi
one "$TMP/list" 1
if [ "$(LC_ALL=C sort "$TMP/seen/single")" = "$(cat "$TMP/list")" ]; then ok "--lanes 1: one BEAM, every file"
else bad "--lanes 1: $(cat "$TMP/one")"; fi
rm -f planted-* /tmp/lanes-probe-single

section "4. it refuses instead of running less"
refuses() { # refuses NAME ARGS...
  local name="$1" rc=0
  shift
  bash "$SCRIPT" "$@" >"$TMP/ref" 2>&1 || rc=$?
  if [ "$rc" -eq 2 ]; then ok "$name (exit 2)"; else bad "$name: rc=$rc $(cat "$TMP/ref")"; fi
}
: >"$TMP/empty"
{ cat "$TMP/list"; echo test/gone_test.exs; } >"$TMP/gone"
refuses "an empty list" --plan --files "$TMP/empty" --lanes 2
printf '\n\n\n' >"$TMP/blank"
refuses "a list of only blank lines" --files "$TMP/blank" --lanes 2 --out "$TMP/o" -- echo RAN
refuses "a file that is not there" --plan --files "$TMP/gone" --lanes 2
refuses "--lanes 0" --plan --files "$TMP/list" --lanes 0
refuses "no command" --files "$TMP/list" --lanes 2 --out "$TMP/o"

section "5. real lanes"
if [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then echo "  skip — case 5 (GitHub's own runners only)"
elif ! sudo -n true 2>/dev/null; then bad "case 5 needs passwordless sudo, and a GitHub runner has it"
else
  lanes() { # lanes RED -> rc; output in $TMP/out
    local rc=0
    rm -rf "$TMP/seen" "$TMP/timings"; mkdir -p "$TMP/seen"
    SEEN="$TMP/seen" RED="$1" NAP=3 ODD=$'two words\nand "a line"' PGPORT=5432 LANES_WORKSPACE="$TMP/ws" \
      BARKPARK_TEST_TIMINGS="$TMP/timings/p1.tsv" \
      bash "$SCRIPT" --files "$TMP/list" --lanes 2 --out "$TMP/o" -- bash "$TMP/stub.sh" >"$TMP/out" 2>&1 || rc=$?
    return "$rc"
  }
  if lanes ""; then ok "green lanes are green"; else bad "green lanes: $(cat "$TMP/out")"; fi
  s="$TMP/seen"
  if [ "$(cat "$s/1" "$s/2" "$s/clock" | LC_ALL=C sort)" = "$(cat "$TMP/list")" ]; then ok "every file ran exactly once"; else bad "files lost or doubled: $(wc -l "$s"/*)"; fi
  if [ "$(cat "$s/tree-1" "$s/tree-2" "$s/tree-clock" | tr '\n' ' ')" = "planted-1 planted-2 planted-clock " ]; then ok "a file planted in the tree is seen by its own lane only"
  else bad "trees: $(head "$s"/tree-*)"; fi
  if [ "$(cat "$s/tmp-1")" = /tmp/lanes-probe-1 ] && [ "$(cat "$s/tmp-2")" = /tmp/lanes-probe-2 ]; then ok "each lane has its own /tmp"; else bad "tmp: $(head "$s"/tmp-*)"; fi
  if [ ! -e planted-1 ] && [ ! -e planted-2 ] && [ ! -e /tmp/lanes-probe-1 ]; then ok "the lanes leave the real tree and /tmp alone"; else bad "a lane wrote through its overlay"; fi
  if grep -q "^stub 1 port=5432 uid=$(id -u) " "$TMP/out" && grep -q "^stub 2 port=5433 uid=$(id -u) " "$TMP/out"; then ok "own Postgres port, same user"; else bad "env: $(grep '^stub' "$TMP/out")"; fi
  if [ "$(grep -c '^and "a line"\] args=' "$TMP/out")" -eq 3 ]; then ok "the environment arrives unchanged"; else bad "odd env: $(grep -A1 '^stub' "$TMP/out")"; fi
  if awk '$1 == "start" { b[$2] = $3 } $1 == "end" { e[$2] = $3 }
      END { exit !(b[1] < e[2] && b[2] < e[1] && b["clock"] >= e[1] && b["clock"] >= e[2]) }' "$s/when"; then ok "the lanes overlap, the clock files start after both"
  else bad "order: $(cat "$s/when")"; fi
  if [ "$(cut -f1 "$TMP/timings/p1.tsv" | LC_ALL=C sort)" = "$(cat "$TMP/list")" ]; then ok "one timings file holds every part"; else bad "timings: $(wc -l "$TMP/timings"/*)"; fi
  for who in 1 2 clock; do
    lanes "$who"; rc=$?
    if [ "$rc" -eq 2 ] && grep -q "boom in $who" "$TMP/out" && [ -s "$TMP/seen/clock" ]; then ok "a red $who: exit 2, its output printed, the rest still ran"
    else bad "a red $who: rc=$rc $(tail -5 "$TMP/out")"; fi
  done
  rm -f planted-* /tmp/lanes-probe-*
fi
[ -z "${LANES_TEST_NESTED:-}" ] || harness_finish "elixir-test-lanes.test.sh (nested)"
[ -z "${LANES_TEST_NESTED:-}" ] || exit 0

section "6. where case 5 runs"
nested() { # nested RUNNER_ENVIRONMENT -> rc; output in $TMP/nested. sudo refuses.
  local rc=0
  (
    # shellcheck disable=SC2329 # called by the nested run
    sudo() { return 1; }
    export -f sudo
    CI=true LANES_TEST_NESTED=1 RUNNER_ENVIRONMENT="$1" bash "$HERE/elixir-test-lanes.test.sh"
  ) >"$TMP/nested" 2>&1 || rc=$?
  return "$rc"
}
if nested self-hosted && grep -q "skip — case 5" "$TMP/nested"; then ok "a self-hosted runner skips it"; else bad "self-hosted: $(grep -E 'FAIL|skip' "$TMP/nested")"; fi
if nested github-hosted; then bad "a GitHub runner without sudo came out green"; else ok "a GitHub runner cannot skip it"; fi

section "7. a cancelled job stops every part"
# sudo stands in for the namespace: it drops the mounts, keeps env and pid file.
sudo() {
  while [ "$1" != --enter ]; do shift; done
  local lane="$2"
  shift 6
  # shellcheck disable=SC2016 # expanded by the inner bash
  env -i "$BASH" -c '. "$1/env.sh"; echo $$ >"$1/pid"; echo "$TMPDIR ${TEMP:-}${TMP:-}" >"$SEEN/tmpdir-${1##*/}"; shift; exec "$@"' lane "$lane" "$@"
}
nproc() { echo 4; }
export -f sudo nproc
cat >"$TMP/nap.sh" <<'EOF'
me="${BARKPARK_TEST_TIMINGS##*.}"
echo $$ >"$SEEN/up-$me"
case " $LONG " in *" $me "*) sleep 60 ;; *) sleep "${NAP:-0}" ;; esac
EOF
seen7="$TMP/seen7"
begin() { # begin LONG — the parts named in LONG hang; sets $job
  rm -rf "$seen7" "$TMP/rt7"; mkdir -p "$seen7" "$TMP/rt7"
  SEEN="$seen7" LONG="$1" RUNNER_TEMP="$TMP/rt7" TMPDIR="$TMP" TEMP="$TMP" WATCHDOG_MEMINFO="${MEMINFO:-$TMP/meminfo}" \
    BARKPARK_TEST_TIMINGS="$TMP/t7/p1.tsv" LANES_WORKSPACE="$TMP/ws" \
    bash "$SCRIPT" --files "$TMP/list" --lanes 2 --out "$TMP/o7" -- bash "$TMP/nap.sh" >"$TMP/out7" 2>&1 &
  job=$!
}
until_file() { for _ in $(seq 1 100); do [ -s "$1" ] && return 0; sleep 0.2; done; return 1; }
gone() { # gone PART — the stub of PART is no longer running
  local p; p="$(cat "$seen7/up-$1" 2>/dev/null)"
  [ -n "$p" ] || return 1
  for _ in $(seq 1 60); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.2; done
  kill -9 "$p" 2>/dev/null
  return 1
}
cancelled() { # cancelled NAME PART — TERM the script, then PART must go
  local rc=0
  sleep 1 # the watchdog sets its trap just after it starts its command
  kill -TERM "$job"; wait "$job" || rc=$?
  if [ "$rc" -eq 143 ] && gone "$2"; then ok "$1"; else bad "$1: rc=$rc, or part $2 lived on"; gone "$2"; fi
}
printf 'MemAvailable:    5120000 kB\n' >"$TMP/meminfo"

begin "1 2"; until_file "$seen7/up-1"; until_file "$seen7/up-2"
dead=99999; while kill -0 "$dead" 2>/dev/null; do dead=$((dead - 1)); done
first="$(cat "$TMP"/rt7/test-lanes.*/l1/pid)"
echo "$dead" >"$(echo "$TMP"/rt7/test-lanes.*/l1/pid)" # lane 1 is gone, its pid file is not
cancelled "lane 2 is stopped though lane 1 is already gone" 2
kill -TERM "$first" 2>/dev/null; gone 1

begin "clock"; until_file "$seen7/up-clock"
cancelled "the clock files are stopped too" clock

section "8. what a lane gets, and what the log keeps"
# No sample at all, made certain by a file that is not there. How long a part must
# run to be sampled is a race: a 0 s part was sampled on Linux and not on a Mac.
export MEMINFO="$TMP/no-such-file"; begin ""; wait "$job"; rc=$?; unset MEMINFO
if [ "$rc" -eq 0 ] && grep -q "test step: ? MB" "$TMP/out7"; then ok "no memory sample is not a red"; else bad "no memory sample: rc=$rc $(tail -2 "$TMP/out7")"; fi
export NAP=3; begin ""; wait "$job"; rc=$?; unset NAP
if [ "$rc" -eq 0 ] && [ "$(cat "$seen7"/tmpdir-*)" = $'/tmp \n/tmp ' ]; then ok "TMPDIR is /tmp in every lane, whatever the caller had"
else bad "rc=$rc tmpdir: $(cat "$seen7"/tmpdir-*)"; fi
if grep -qx "lowest free memory in this job's test step: 5000 MB" "$TMP/out7"; then ok "the lowest free memory is in the log"
else bad "memory line: $(grep -i lowest "$TMP/out7")"; fi

section "9. few files left beside the clock files"
for i in $(seq 1 60); do [ "$i" -eq 5 ] || echo 'System.monotonic_time()' >"test/f${i}_test.exs"; done
cp test/f1_test.exs priv/plugins/p/test/plain_test.exs
bash "$SCRIPT" --plan --files "$TMP/list" --lanes 2 >"$TMP/plan9" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cut -f1 "$TMP/plan9" | sort -u)" = lane1 ] && [ "$(cut -f2 "$TMP/plan9" | LC_ALL=C sort)" = "$(cat "$TMP/list")" ]; then ok "61 clock files and 1 other: one lane with all 62"
else bad "rc=$rc $(head -2 "$TMP/plan9")"; fi

harness_finish "elixir-test-lanes.test.sh"
