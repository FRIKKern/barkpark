#!/usr/bin/env bash
#
# landed-open-report.test.sh — the MUTATION harness for scripts/landed-open-report.sh.
#
# `--selftest` proves the reader passes its own assertions. This proves those
# assertions are LOAD-BEARING: each mutation below breaks exactly one arm in a
# scratch copy and REQUIRES the selftest to go RED. A guard whose selftest
# stays green when the guard is deleted is theatre, and this repo has shipped
# that twice.
#
# Every mutation is asserted to have APPLIED — the anchor must appear EXACTLY
# ONCE and the resulting diff must be non-empty — because a mutation that did
# not build is not a catch: the selftest would go red for the wrong reason, or
# stay green while the mutation silently no-op'd.
#
#   bash scripts/landed-open-report.test.sh

set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SH="$ROOT/scripts/landed-open-report.sh"
PY="$ROOT/scripts/lib/landed_open_report.py"

harness_tmpdir landed-open-report-test || exit 1
WORK="$TMP"

# $1 label · $2 file-under-scratch (sh|py) · $3 anchor · $4 replacement
mutate_must_red() {
  local label="$1" which="$2" anchor="$3" repl="$4"
  local dir orig="$SH"
  # A scratch copy that cannot be built is a harness defect, never a catch.
  dir="$(mktemp -d "$WORK/m.XXXXXX")" && [ -d "$dir" ] &&
    mkdir -p "$dir/scripts/lib" &&
    cp "$SH" "$dir/scripts/landed-open-report.sh" &&
    cp "$PY" "$dir/scripts/lib/landed_open_report.py" \
    || { bad "HARNESS [$label]: could not build the scratch copy"; return; }
  local target="$dir/scripts/landed-open-report.sh"
  if [ "$which" = "py" ]; then target="$dir/scripts/lib/landed_open_report.py"; orig="$PY"; fi

  # THE MUTATION MUST HAVE APPLIED. Count the anchor and diff the result;
  # a zero-hit or multi-hit anchor is a harness defect, not a caught bug.
  local hits
  hits="$(python3 -c 'import sys;print(open(sys.argv[1]).read().count(sys.argv[2]))' "$target" "$anchor")"
  if [ "$hits" != "1" ]; then
    bad "HARNESS [$label]: anchor matched $hits times, want exactly 1"
    return
  fi
  if ! python3 -c '
import sys
p,a,r=sys.argv[1],sys.argv[2],sys.argv[3]
s=open(p).read()
open(p,"w").write(s.replace(a,r,1))
' "$target" "$anchor" "$repl"; then
    bad "HARNESS [$label]: could not write the mutation"
    return
  fi
  # cmp: 0 = identical (the mutation did nothing), 1 = differs, >1 = cmp failed.
  local cmp_rc=0
  cmp -s "$target" "$orig" || cmp_rc=$?
  if [ "$cmp_rc" -eq 0 ]; then
    bad "HARNESS [$label]: mutation left the file byte-identical"
    return
  elif [ "$cmp_rc" -gt 1 ]; then
    bad "HARNESS [$label]: cmp could not compare the mutation (rc $cmp_rc)"
    return
  fi

  local out rc
  out="$(bash "$dir/scripts/landed-open-report.sh" --selftest 2>&1)"; rc=$?
  if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -qF "landed-open-report --selftest: FAILED"; then
    ok "[$label] selftest went red (exit $rc)"
  else
    printf '%s\n' "$out" | sed 's/^/      /' >&2
    bad "[$label]: expected selftest exit 1 with 'landed-open-report --selftest: FAILED', got exit $rc"
  fi
}

# 0. The unmutated pair must be GREEN, or every red below is meaningless.
if ! bash "$SH" --selftest >/dev/null 2>&1; then
  bad "HARNESS: the UNMUTATED selftest is already red. Nothing below proves anything."
  harness_finish "landed-open-report.test.sh"
fi
ok "[baseline] unmutated selftest is green"

# 1. THE LIVE FILTER. If every landed row counts as live, done rows leak into
#    the debt list and the report becomes a changelog.
mutate_must_red "live-filter" py \
  '"live": lifecycle in LIVE,' \
  '"live": True,'

# 2. THE LABEL FILTER. If the class label stops gating, the report lists the
#    whole ledger — the loudest possible false positive.
mutate_must_red "label-filter" py \
  'if LANDED_CLASS not in labels:' \
  'if False:'

# 3. THE PAGE-ACCOUNTING ASSERTION. This is the arm that catches a walk which
#    silently drops rows while printing a tidy count.
mutate_must_red "page-accounting" sh \
  'if [ "$returned" -ge 0 ] && [ "$docs_len" -ne "$returned" ]; then' \
  'if false; then'

# 4. THE `docs` ARRAY-NAME CHECK. Keyed on `.tasks` this returns a confident
#    zero at exit 0 — the original defect.
mutate_must_red "docs-array-check" py \
  'if not isinstance(docs, list):' \
  'if False:
        pass
    elif False:'

# 5. THE MIN-POPULATION FLOOR — the positive control. Disarm it and a reader
#    that has gone blind reports a clean ledger.
mutate_must_red "min-population-floor" sh \
  'if [ "$LABELLED" -lt "$MIN_POPULATION" ]; then' \
  'if false; then'

# 6. THE MIXED-SHAPE LABEL NORMALISER. Objects carrying {tag,...} must not be
#    stringified into never-matching junk.
mutate_must_red "label-normaliser" py \
  '            tag = item.get("tag")' \
  '            tag = item.get("nope")'

# 7. THE FALSE-POSITIVE FLAGS. A report that stops flagging PARENT/GATE? rows
#    invites a lead to close an epic a single PR merely contributed to.
mutate_must_red "false-positive-flags" py \
  '    flags = []' \
  '    return []
    flags = []'

# 8. THE BOOLEAN READ. `met` must be tested for `is True`; a truthy read would
#    count a met:"false" string as met and inflate the discharge tally.
mutate_must_red "met-boolean" py \
  '        if c.get("met") is True:' \
  '        if c.get("met") is not None:'

# 9. THE NO-OVERLAP FLAG (task-c3c9922e7d8e3815). Disarm it and the #15403
#    shape — a Dockerfile-only unblocker that named a Studio row — goes back to
#    reading exactly like a row whose work shipped.
mutate_must_red "no-overlap-flag" py \
  '        if overlap == "none":' \
  '        if False:'

# 10. THE MARKER STRING ITSELF. It is a CONSTANT shared with
#     scripts/landed-mark.sh; a reworded marker silently stops flagging, which
#     is indistinguishable from a ledger with no such landings in it.
mutate_must_red "no-overlap-marker" py \
  'NO_OVERLAP_MARK = "[no overlap with the paths this row names]"' \
  'NO_OVERLAP_MARK = "[a phrase landed-mark never writes]"'

# 11. THE ABSENT-VERDICT ARM. `?` must not collapse into "yes": every row
#     marked before paths were recorded would then read as a verified overlap.
mutate_must_red "no-overlap-absent-verdict" py \
  '    if not mine:
        return "?"' \
  '    if not mine:
        return "none"'

echo
harness_finish "landed-open-report.test.sh"
