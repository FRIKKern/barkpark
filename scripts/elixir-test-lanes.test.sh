#!/usr/bin/env bash
# Harness for scripts/elixir-test-lanes.sh, which runs one Elixir Test cell's
# files in several BEAMs. A defect there is a smaller suite, a red that prints
# green, or two lanes that disturb each other. `mix test` is a stub here.
#
# Cases 1-4 run anywhere. Case 5 mounts real lanes: Linux with passwordless
# sudo, and it must run in CI.
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/elixir-test-lanes.sh"
. "$HERE/lib/harness.sh"
harness_tmpdir elixir-test-lanes || exit 1
export RUNNER_TEMP="$TMP/rt"
unset BARKPARK_TEST_TIMINGS
mkdir -p "$TMP/ws/api/test" "$RUNNER_TEMP"
cd "$TMP/ws/api" || exit 1

for i in $(seq 1 60); do echo "# plain" >"test/f${i}_test.exs"; done
echo '{us, _} = :timer.tc(fn -> :ok end)' >test/f7_test.exs
echo 'started = System.monotonic_time(:millisecond)' >test/f8_test.exs
ls test/*_test.exs | LC_ALL=C sort >"$TMP/list"

# The stub `mix test`: one line per file it was given, plus what the lane sees.
cat >"$TMP/stub.sh" <<'EOF'
me="${BARKPARK_TEST_TIMINGS##*.}"
echo "stub $me port=${PGPORT:-none} uid=$(id -u) odd=[$ODD] args=$*"
echo "start $me $(date +%s)" >>"$SEEN/when"
for a in "$@"; do case "$a" in test/*) echo "$a" >>"$SEEN/$me"; printf '%s\t1.0\t1.0\n' "$a" >>"$BARKPARK_TEST_TIMINGS" ;; esac; done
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
if [ "$(awk '$1 == "clock" { print $2 }' "$TMP/plan" | tr '\n' ' ')" = "test/f7_test.exs test/f8_test.exs " ]; then ok "exactly the two clock files"
else bad "clock part: $(awk '$1 == "clock"' "$TMP/plan")"; fi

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
refuses "a file that is not there" --plan --files "$TMP/gone" --lanes 2
refuses "--lanes 0" --plan --files "$TMP/list" --lanes 0
refuses "no command" --files "$TMP/list" --lanes 2 --out "$TMP/o"

section "5. real lanes"
if [ "$(uname -s)" = Linux ] && sudo -n true 2>/dev/null; then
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
elif [ -n "${CI:-}" ]; then bad "case 5 needs Linux with passwordless sudo, and CI must run it"
else echo "  skip — case 5 (needs Linux with passwordless sudo)"; fi

harness_finish "elixir-test-lanes.test.sh"
