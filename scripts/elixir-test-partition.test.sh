#!/usr/bin/env bash
# Hermetic harness for scripts/elixir-test-partition.sh (task-bc3ef53758b916a8)
# and for scripts/elixir-test-files.sh, the list of files it is handed.
#
# The Elixir Test cells pick their files with that script, so a defect in it is
# a silently SMALLER required suite. Every arm below is a way that could happen
# (a file in no cell, a file in two, cells that disagree because input order
# differed, a new file the weights never saw) or a refusal that must stay loud.
set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/elixir-test-partition.sh"
FILES="$HERE/elixir-test-files.sh"
REAL_ROOT="$(cd -- "$HERE/.." && pwd)"
. "$HERE/lib/harness.sh"
harness_tmpdir elixir-test-partition || exit 1

# Fixture: 12 files, two heavy, plus one the weights never saw.
cat >"$TMP/w.tsv" <<'EOF'
test/a_test.exs	120.00
test/b_test.exs	45.50
test/c_test.exs	30.00
test/d_test.exs	10.00
test/e_test.exs	9.00
test/f_test.exs	8.00
test/g_test.exs	1.00
test/h_test.exs	1.00
test/i_test.exs	0.50
test/j_test.exs	0.20
test/gone_test.exs	99.00
EOF
printf '%s\n' test/a_test.exs test/b_test.exs test/c_test.exs test/d_test.exs test/e_test.exs \
  test/f_test.exs test/g_test.exs test/h_test.exs test/i_test.exs test/j_test.exs test/new_test.exs \
  >"$TMP/cands.txt"

cells_of() { # $1 = n, $2 = candidates file, $3 = weights -> cell files in $TMP/cell.<k>
  local k
  for k in $(seq 1 "$1"); do
    bash "$SCRIPT" --cell "$k" "$1" "$3" <"$2" >"$TMP/cell.$k"
  done
}

echo "case 1: every candidate lands in exactly one cell, for 1..4 cells"
for n in 1 2 3 4; do
  cells_of "$n" "$TMP/cands.txt" "$TMP/w.tsv"
  got="$(cat "$TMP"/cell.[1-$n] | LC_ALL=C sort)"
  want="$(LC_ALL=C sort "$TMP/cands.txt")"
  dups="$(cat "$TMP"/cell.[1-$n] | LC_ALL=C sort | uniq -d)"
  if [ "$got" = "$want" ] && [ -z "$dups" ]; then
    ok "n=$n: union == candidates, no file twice"
  else
    bad "n=$n: union/disjointness broken (dups: ${dups:-none})"
  fi
  rm -f "$TMP"/cell.*
done

echo "case 2: the assignment is a function of the SET, not of input order"
cells_of 3 "$TMP/cands.txt" "$TMP/w.tsv"
awk '{ a[NR] = $0 } END { for (i = NR; i >= 1; i--) print a[i] }' "$TMP/cands.txt" >"$TMP/rev.txt"
printf 'test/c_test.exs\n' >>"$TMP/rev.txt" # a duplicate line changes nothing either
same=1
for k in 1 2 3; do
  bash "$SCRIPT" --cell "$k" 3 "$TMP/w.tsv" <"$TMP/rev.txt" | diff -q - "$TMP/cell.$k" >/dev/null || same=0
done
if [ "$same" = 1 ]; then ok "reversed + duplicated input -> identical cells"; else bad "input order changed a cell"; fi

echo "case 3: weights steer — the two heaviest files never share a cell"
a_cell="$(grep -lx 'test/a_test.exs' "$TMP"/cell.*)" || a_cell=""
b_cell="$(grep -lx 'test/b_test.exs' "$TMP"/cell.*)" || b_cell=""
if [ -n "$a_cell" ] && [ "$a_cell" != "$b_cell" ]; then ok "a (120 s) and b (45.5 s) are in different cells"; else bad "a and b share $a_cell"; fi

echo "case 4: a file the weights never saw is placed, and a gone file costs nothing"
if grep -qx 'test/new_test.exs' "$TMP"/cell.*; then ok "new_test.exs is in a cell"; else bad "new_test.exs was dropped"; fi
if grep -qx 'test/gone_test.exs' "$TMP"/cell.*; then bad "a weights-only path was run"; else ok "gone_test.exs (weights only) is not run"; fi
plan="$(ELIXIR_PARTITION_P1_EXTRA=0 bash "$SCRIPT" --plan 3 "$TMP/w.tsv" <"$TMP/cands.txt")"
total="$(printf '%s\n' "$plan" | awk -F'\t' '{ s += $2 } END { printf "%.1f", s }')"
# known 225.2 s + new file at the median known weight (8.00 or 9.00 → 9.00 for 10 values: the 5th of sorted)
if [ "$total" = "233.2" ] || [ "$total" = "234.2" ]; then ok "plan total $total = known weights + one median"; else bad "plan total $total"; fi

echo "case 5: refusals are loud (exit 2), never an empty or partial answer"
refuse() { # $1 label, rest = args; stdin from $IN
  local rc=0
  bash "$SCRIPT" "${@:2}" <"$IN" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 2 ]; then ok "$1 -> exit 2"; else bad "$1 -> exit $rc"; fi
}
IN="$TMP/cands.txt" refuse "cell 4 of 3" --cell 4 3 "$TMP/w.tsv"
IN="$TMP/cands.txt" refuse "cell 0 of 3" --cell 0 3 "$TMP/w.tsv"
IN="$TMP/cands.txt" refuse "n not a number" --cell 1 x "$TMP/w.tsv"
IN="$TMP/cands.txt" refuse "unreadable weights" --cell 1 3 "$TMP/nope.tsv"
IN=/dev/null refuse "no candidates" --cell 1 3 "$TMP/w.tsv"
IN=/dev/null refuse "unknown mode" --bogus

echo "case 6: an EMPTY cell is refused (exit 2), never a green cell that ran nothing"
printf 'test/a_test.exs\n' >"$TMP/one.txt"
answers=""
for k in 1 2 3 4; do
  rc=0
  out="$(ELIXIR_PARTITION_P1_EXTRA=0 bash "$SCRIPT" --cell "$k" 4 "$TMP/w.tsv" <"$TMP/one.txt" 2>/dev/null)" || rc=$?
  answers="$answers $rc:$out"
done
if [ "$answers" = " 0:test/a_test.exs 2: 2: 2:" ]; then ok "one file, four cells: cell 1 runs it, the other three are refused"; else bad "answers:$answers"; fi

echo "case 7: --weights-from-logs reads module gaps out of a --trace log"
cat >"$TMP/p1.log" <<'EOF'
2026-10-01T22:00:00.0000000Z Barkpark.ATest [test/a_test.exs]
2026-10-01T22:00:00.5000000Z   * test x (1.0ms) [L#3]
2026-10-01T22:00:02.0000000Z Barkpark.BTest [test/b_test.exs]
2026-10-01T22:00:05.2500000Z Finished in 5.3 seconds (1.0s async, 4.3s sync)
EOF
cat >"$TMP/p2.log" <<'EOF'
2026-09-30T23:59:59.0000000Z Barkpark.CTest [test/c_test.exs]
2026-10-01T00:00:01.0000000Z Finished in 2.0 seconds (0.0s async, 2.0s sync)
EOF
wl="$(bash "$SCRIPT" --weights-from-logs "$TMP/p1.log" "$TMP/p2.log")"
want="$(printf 'test/a_test.exs\t2.00\ntest/b_test.exs\t3.25\ntest/c_test.exs\t2.00')"
if [ "$wl" = "$want" ]; then ok "a=2.00 b=3.25 c=2.00 (across a month-end midnight)"; else bad "got: $(printf '%s' "$wl" | tr '\n' ' ')"; fi

echo "case 7b: several runs' logs average per file (a file counts once per log)"
cat >"$TMP/r2.log" <<'EOF'
2026-10-02T01:00:00.0000000Z Barkpark.ATest [test/a_test.exs]
2026-10-02T01:00:04.0000000Z Barkpark.ATest [test/a_test.exs]
2026-10-02T01:00:06.0000000Z Finished in 6.0 seconds (0.0s async, 6.0s sync)
EOF
wl="$(bash "$SCRIPT" --weights-from-logs "$TMP/p1.log" "$TMP/p2.log" "$TMP/r2.log")"
# a: 2.00 (run 1) and 4.00+2.00 = 6.00 (run 2, two headers, ONE log) -> mean 4.00
# b, c: one run each, unchanged
want="$(printf 'test/a_test.exs\t4.00\ntest/b_test.exs\t3.25\ntest/c_test.exs\t2.00')"
if [ "$wl" = "$want" ]; then ok "a = mean(2.00, 6.00) = 4.00; single-run files unchanged"; else bad "got: $(printf '%s' "$wl" | tr '\n' ' ')"; fi

echo "case 7c: a byte-order mark mid-log (GitHub log chunks) does not corrupt a weight"
{
  printf '2026-12-10T16:22:20.0000000Z Barkpark.ATest [test/a_test.exs]\n'
  printf '\357\273\2772026-12-10T16:22:28.0000000Z Barkpark.BTest [test/b_test.exs]\n'
  printf '2026-12-10T16:22:29.5000000Z   * test y (1.0ms) [L#3]\n'
  printf '\357\273\277not a stamped line\n'
  printf '2026-12-10T16:22:31.0000000Z Finished in 11.0 seconds (0.0s async, 11.0s sync)\n'
} >"$TMP/bom.log"
wl="$(bash "$SCRIPT" --weights-from-logs "$TMP/bom.log")"
want="$(printf 'test/a_test.exs\t8.00\ntest/b_test.exs\t3.00')"
if [ "$wl" = "$want" ]; then ok "a=8.00 b=3.00 with a BOM glued to b's stamp"; else bad "got: $(printf '%s' "$wl" | tr '\n' ' ')"; fi

echo "case 7d: --weights-from-timings reads the formatter TSV (sum per file in one TSV, mean across TSVs)"
# cell 1 of run 1: two modules in a.exs (they add), a header-ish line and a
# line with no number (both skipped), a BOM on the first line (stripped)
{
  printf '\357\273\277test/a_test.exs\t1.500\t9.000\n'
  printf 'test/a_test.exs\t0.500\t0.700\n'
  printf 'file\tshare_s\twall_s\n'
  printf 'test/b_test.exs\t\t1.000\n'
  printf 'test/c_test.exs\t3.000\t3.000\r\n'
} >"$TMP/t1.tsv"
# run 2: a again (mean with run 1), d only here
printf 'test/a_test.exs\t4.000\t4.000\ntest/d_test.exs\t0.250\t2.000\n' >"$TMP/t2.tsv"
wl="$(bash "$SCRIPT" --weights-from-timings "$TMP/t1.tsv" "$TMP/t2.tsv")"
# a: (1.5 + 0.5) in t1 and 4.0 in t2 -> mean 3.00; b skipped; column 2 (share) is the weight, not column 3 (wall)
want="$(printf 'test/a_test.exs\t3.00\ntest/c_test.exs\t3.00\ntest/d_test.exs\t0.25')"
if [ "$wl" = "$want" ]; then ok "a = mean(2.00, 4.00) = 3.00, c = 3.00, d = 0.25 (share, not wall); junk lines skipped"; else bad "got: $(printf '%s' "$wl" | tr '\n' ' ')"; fi
IN=/dev/null refuse "--weights-from-timings with no TSV" --weights-from-timings
IN=/dev/null refuse "--weights-from-timings with a missing TSV" --weights-from-timings "$TMP/nope.tsv"
# the weights it writes are read by --cell like any other weights file
bash "$SCRIPT" --weights-from-timings "$TMP/t1.tsv" "$TMP/t2.tsv" >"$TMP/tw.tsv"
printf 'test/a_test.exs\ntest/c_test.exs\ntest/d_test.exs\n' >"$TMP/tc.txt"
ELIXIR_PARTITION_P1_EXTRA=0 cells_of 2 "$TMP/tc.txt" "$TMP/tw.tsv" # three light files: 40 s on cell 1 would leave it empty
if [ "$(cat "$TMP"/cell.[12] | LC_ALL=C sort)" = "$(cat "$TMP/tc.txt")" ]; then ok "timings-derived weights partition the files exactly once"; else bad "timings-derived weights broke the cover"; fi
rm -f "$TMP"/cell.*

echo "case 7e: --weights-from-logs reads a plugin's module header too"
cat >"$TMP/plug.log" <<'EOF'
2026-10-01T22:00:00.0000000Z Barkpark.ATest [test/a_test.exs]
2026-10-01T22:00:02.0000000Z Barkpark.Plugins.P.ApiTest [priv/plugins/p/test/api_test.exs]
2026-10-01T22:00:05.0000000Z Finished in 5.0 seconds (0.0s async, 5.0s sync)
EOF
wl="$(bash "$SCRIPT" --weights-from-logs "$TMP/plug.log")"
want="$(printf 'priv/plugins/p/test/api_test.exs\t3.00\ntest/a_test.exs\t2.00')"
if [ "$wl" = "$want" ]; then ok "a=2.00, the plugin's api_test=3.00"; else bad "got: $(printf '%s' "$wl" | tr '\n' ' ')"; fi

echo "case 8: the REAL tree and the CHECKED-IN weights — full cover, and balanced"
if [ -d "$REAL_ROOT/api/test" ] && [ -r "$HERE/elixir-test-weights.tsv" ]; then
  bash "$FILES" >"$TMP/real.txt"
  for n in 3 4; do # 3: elixir-nightly.yml, 4: elixir.yml
    for k in $(seq 1 "$n"); do
      bash "$SCRIPT" --cell "$k" "$n" <"$TMP/real.txt" >"$TMP/real.$k"
    done
    if [ "$(cat "$TMP"/real.[1-$n] | LC_ALL=C sort)" = "$(cat "$TMP/real.txt")" ]; then
      ok "$(wc -l <"$TMP/real.txt" | tr -d ' ') real test files, each in exactly one of $n cells"
    else
      bad "the real tree is not covered exactly once by $n cells"
    fi
    spread="$(bash "$SCRIPT" --plan "$n" <"$TMP/real.txt" | awk -F'\t' 'NR == 1 { mn = mx = $2 } { if ($2 < mn) mn = $2; if ($2 > mx) mx = $2 } END { printf "%d", (mx - mn) * 100 / mx }')"
    if [ "$spread" -le 5 ]; then ok "$n planned cells within ${spread}% of each other"; else bad "$n planned cells ${spread}% apart"; fi
  done
else
  bad "no api/test tree or no scripts/elixir-test-weights.tsv to check"
fi

echo "case 9: elixir-test-files.sh lists every test file, the plugins' own included"
# The real tree first: every tracked *_test.exs under api/ is in the list the
# Test step runs, and the list names the directories mix.exs names.
if out="$(bash "$FILES" --check 2>&1)"; then ok "real tree: $out"; else bad "real tree: $out"; fi
# Then the same check on a tree it must refuse. api/ is a small git repo with a
# core test, a plugin test and things that only look like tests.
A="$TMP/tree/api"
mkdir -p "$A/test/x" "$A/test/.hidden" "$A/priv/plugins/p/test/deep" "$A/priv/plugins/p/lib" "$A/priv/plugins/q/lib"
printf '      test_paths: ["test" | Path.wildcard("priv/plugins/*/test")],\n' >"$A/mix.exs"
: >"$A/test/x/core_test.exs"; : >"$A/test/test_helper.exs"; : >"$A/test/.hidden/no_test.exs"
: >"$A/priv/plugins/p/test/api_test.exs"; : >"$A/priv/plugins/p/test/deep/more_test.exs"
: >"$A/priv/plugins/p/test/test_helper.exs"; : >"$A/priv/plugins/p/lib/p.ex"; : >"$A/priv/plugins/q/lib/q.ex"
git -C "$TMP/tree" init -q && git -C "$TMP/tree" add api/mix.exs api/test/x api/priv
tf() { BP_ELIXIR_API_DIR="$A" bash "$FILES" "$@"; }
want="$(printf 'priv/plugins/p/test/api_test.exs\npriv/plugins/p/test/deep/more_test.exs\ntest/x/core_test.exs')"
if [ "$(tf)" = "$want" ] && [ "$(tf --count)" = 3 ]; then ok "the list holds core and plugin tests, no helper, no dot-path"; else bad "listed: $(tf | tr '\n' ' ')"; fi
if [ "$(tf --plugin-tests api/priv/plugins/p/lib/p.ex | grep -c .)" = 2 ] && [ -z "$(tf --plugin-tests api/priv/plugins/q/lib/q.ex)" ]; then
  ok "a plugin's lib file names that plugin's tests, and only those"
else
  bad "--plugin-tests: $(tf --plugin-tests api/priv/plugins/p/lib/p.ex | tr '\n' ' ')"
fi
for p in api/test/x/core_test.exs test/x/core_test.exs api/priv/plugins/p/test/api_test.exs api/priv/plugins/p/test/gone_test.exs; do
  if tf --is-test "$p"; then ok "--is-test yes: $p"; else bad "--is-test should say yes: $p"; fi
done
for p in api/test/test_helper.exs api/priv/plugins/p/lib/p.ex api/priv/plugins/p/lib/test/a_test.exs api/priv/plugins/p/a_test.exs cloud/test/a_test.exs; do
  rc=0; tf --is-test "$p" || rc=$?
  if [ "$rc" = 1 ]; then ok "--is-test no: $p"; else bad "--is-test should say no (1), said $rc: $p"; fi
done
if tf --check >/dev/null 2>&1; then ok "--check passes on the complete tree"; else bad "--check refused a complete tree"; fi
# A test file outside every listed directory: CI would never run it.
: >"$A/priv/plugins/p/lib/left_out_test.exs"; git -C "$TMP/tree" add api/priv
rc=0; out="$(tf --check 2>&1)" || rc=$?
case "$rc:$out" in
  1:*priv/plugins/p/lib/left_out_test.exs*) ok "--check fails and names a test file no CI run would hold" ;;
  *) bad "--check on a left-out test file: rc=$rc $out" ;;
esac
git -C "$TMP/tree" rm -q --cached api/priv/plugins/p/lib/left_out_test.exs; rm "$A/priv/plugins/p/lib/left_out_test.exs"
# The old definition, api/test alone: this is what let 14 files go unrun.
sed 's|for d in test priv/plugins/\*/test; do|for d in test; do|' "$FILES" >"$TMP/old-files.sh"
rc=0; out="$(BP_ELIXIR_API_DIR="$A" bash "$TMP/old-files.sh" --check 2>&1)" || rc=$?
case "$rc:$out" in
  1:*priv/plugins/p/test/api_test.exs*) ok "--check fails when the list leaves the plugins out" ;;
  *) bad "--check passed a list without the plugins: rc=$rc $out" ;;
esac
printf '      test_paths: ["test", "elsewhere"],\n' >"$A/mix.exs"
rc=0; tf --check >/dev/null 2>&1 || rc=$?
if [ "$rc" = 1 ]; then ok "--check fails when mix.exs names other directories"; else bad "--check with a changed mix.exs: rc=$rc"; fi
IN=/dev/null
rc=0; BP_ELIXIR_API_DIR="$TMP/nowhere" bash "$FILES" >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then ok "no api/ -> exit 2, never an empty list"; else bad "no api/ -> exit $rc"; fi

echo
echo "----"
harness_finish "elixir-test-partition.test.sh"
