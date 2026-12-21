#!/usr/bin/env bash
# workflow-trigger-coverage.test.sh — prove the coverage gate can lose.
#
#   bash scripts/workflow-trigger-coverage.test.sh    (exit 0 = all green)
#
# The subject reds when a workflow declares a path alternative that matches
# nothing in the tree. Three things have to be true for that to be worth having:
#   1. it FIRES on a dead alternative
#   2. it does NOT fire when every alternative is live (or it is just noise)
#   3. it REFUSES rather than passes when it cannot see the corpus
#
# (3) is the one that matters most here. This gate answers a question of the
# form "does anything match?", and an empty or truncated tree makes EVERY glob
# look dead -- while an unparsed workflow list makes every glob look fine. Both
# are ways to be confidently wrong, in opposite directions.
#
# The glob translation is hand-written (GitHub ** spans separators, * does not,
# and fnmatch cannot tell them apart), so it gets its own cases: a wrong
# translation would silently UNDER-report, which is the failure nobody notices.
#
# HERMETIC. Synthetic trees under mktemp. No network, no real repo.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

HERE="$(cd "$(dirname "$0")" && pwd)"
SUBJECT="${WTC_SH:-$HERE/workflow-trigger-coverage.sh}"
check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$(printf '%-58s (%s)' "$1" "$3")"
  else bad "$(printf '%-58s want %s got %s' "$1" "$2" "$3")"; fi
}
[ -r "$SUBJECT" ] || { echo "FAIL: cannot read $SUBJECT" >&2; exit 2; }

harness_tmpdir wtc || exit 1

# A synthetic tree big enough to clear the subject own coverage floors, so the
# floors are not what is being measured in cases 1-4.
# A fixture step that fails stops the run: a half-built tree would make the
# subject's verdict say nothing about the subject.
mk_tree() { # mk_tree <dir>
  local d="$1"
  { rm -rf "$d" && mkdir -p "$d/.github/workflows" "$d/js/docs" "$d/scripts" "$d/filler" &&
    printf 'x\n' > "$d/js/docs/index.md" &&
    printf 'x\n' > "$d/scripts/thing.sh"; } || fixture_failed "$d"
  local i=0
  while [ "$i" -lt 1200 ]; do printf 'x\n' > "$d/filler/f$i.txt" || fixture_failed "$d"; i=$((i+1)); done
}
fixture_failed() { echo "workflow-trigger-coverage.test.sh: could not build the fixture at $1" >&2; exit 1; }

wf() { # wf <dir> <name> <paths...>
  local d="$1" name="$2"; shift 2
  { echo "name: $name"; echo "on:"; echo "  pull_request:"; echo "    paths:"
    for p in "$@"; do echo "      - \"$p\""; done
    echo "jobs:"; echo "  a:"; echo "    runs-on: ubuntu-latest"
    echo "    steps:"; echo "      - run: echo hi"
  } > "$d/.github/workflows/$name.yml" || fixture_failed "$d"
}

# Fixtures are necessarily small, so the coverage floors are lowered FOR THE
# FIXTURE ONLY. Case 3 deliberately does NOT lower them, so the shipped
# defaults are what gets asserted there.
run() { # run <dir> -> rc  (fixture-scaled floors)
  WORKFLOW_TRIGGER_DIR="$1/.github/workflows" WORKFLOW_TRIGGER_ROOT="$1" \
  WORKFLOW_TRIGGER_MIN_WF=2 WORKFLOW_TRIGGER_MIN_GLOBS=2 WORKFLOW_TRIGGER_MIN_TREE=10 \
    bash "$SUBJECT" >"$TMP/out.txt" 2>&1
  echo $?
}

run_default_floors() { # run <dir> -> rc  (SHIPPED floors, nothing lowered)
  WORKFLOW_TRIGGER_DIR="$1/.github/workflows" WORKFLOW_TRIGGER_ROOT="$1" \
    bash "$SUBJECT" >"$TMP/out.txt" 2>&1
  echo $?
}

echo "== 1. a dead alternative REDS =="
D="$TMP/t1"; mk_tree "$D"
i=0; while [ "$i" -lt 25 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
wf "$D" "dead" "apps/docs/**" "js/docs/**"
check "dead alternative -> exit 1"            1 "$(run "$D")"
check "  ...names the workflow"               1 "$(grep -c 'dead.yml' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"
check "  ...names the dead glob"              1 "$(grep -c 'apps/docs/\*\*' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"
check "  ...does NOT flag the live sibling"   0 "$(grep -c '\"js/docs/\*\*\", which matches NO' "$TMP/out.txt" | tr -d ' ')"

echo ""
echo "== 2. NON-VACUITY — all-live corpus stays green =="
# Without this, a gate hard-wired to exit 1 would pass case 1.
D="$TMP/t2"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**" "scripts/thing.sh"; i=$((i+1)); done
check "every alternative live -> exit 0"      0 "$(run "$D")"
check "  ...and it reports what it checked"   1 "$(grep -cE 'arm B\): OK -- [0-9]+ path glob' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

echo ""
echo "== 3. it REFUSES rather than passing when it cannot see the corpus =="
# An empty tree makes every glob look dead; an empty workflow dir makes every
# glob look fine. Both must be exit 2 (cannot measure), never 0 and never 1.
# These use the SHIPPED floors — no override — so the defaults are what is tested.
D="$TMP/t3"; mk_tree "$D"; rm -f "$D"/.github/workflows/*.yml || fixture_failed "$D"
check "no workflows -> REFUSES (2, not 0)"    2 "$(run_default_floors "$D")"
check "  ...and says it found nothing"        1 "$(grep -c 'found essentially nothing' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

# Enough workflows and globs to clear those two floors, but a truncated tree —
# so the TREE floor is the one that must fire, and it must blame the tree.
D="$TMP/t4"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**" "scripts/thing.sh"; i=$((i+1)); done
rm -rf "$D/filler" || fixture_failed "$D"
check "truncated tree -> REFUSES (2, not 1)"  2 "$(run_default_floors "$D")"
check "  ...and blames the tree, not the globs" 1 "$(grep -c 'truncated tree makes every glob look dead' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

# NON-VACUITY on the override itself: the same truncated tree, with the floor
# lowered, must reach a real verdict — proving case 3 measured the floor and
# not some unrelated breakage.
check "  ...and the SAME tree verdicts once the floor is lowered" 0 "$(run "$D")"

echo "== 4. the glob translation — ** spans separators, * does not =="
# Hand-written, because fnmatch cannot tell them apart. A wrong translation
# UNDER-reports, which is the failure nobody notices.
D="$TMP/t5"; mk_tree "$D"
i=0; while [ "$i" -lt 25 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
# `js/*` must NOT match js/docs/index.md (one segment deep only) -> dead -> red.
wf "$D" "single" "js/*"
check "single * does NOT span a separator"    1 "$(run "$D")"
check "  ...and names js/* as dead"           1 "$(grep -c '"js/\*"' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

D="$TMP/t6"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/**"; i=$((i+1)); done
check "double ** DOES span separators"        0 "$(run "$D")"

D="$TMP/t7"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "**/thing.sh"; i=$((i+1)); done
check "leading **/ matches a nested file"     0 "$(run "$D")"

echo ""
echo "== 5. ARM C — a mirrored push/pull_request paths pair that DRIFTS =="
# The subject of arm C. A workflow filtering BOTH arms by paths is a mirrored
# pair; an entry present on one arm and absent from the other means that arm
# silently stops firing for it while the workflow still reads as gated on both
# sides. Proven in both directions, plus the two ways it must NOT fire.

# <n-pr> says how many of the trailing args belong to the pull_request arm; the
# rest go to push. Positional, never a delimited string: a first draft passed
# both lists as comma-separated words and relied on word-splitting to break them
# up, which emitted ONE path alternative reading "js/docs/** scripts/thing.sh"
# and made three cases below fail for a reason that had nothing to do with the
# subject. A fixture that lies is worse than no fixture.
wf_pair() { # wf_pair <dir> <name> <n-pr> <path>...
  local d="$1" name="$2" npr="$3"; shift 3
  local i p
  { echo "name: $name"; echo "on:"
    echo "  pull_request:"; echo "    paths:"
    i=0; for p in "$@"; do if [ "$i" -lt "$npr" ]; then echo "      - \"$p\""; fi; i=$((i+1)); done
    echo "  push:"; echo "    branches: [main]"; echo "    paths:"
    i=0; for p in "$@"; do if [ "$i" -ge "$npr" ]; then echo "      - \"$p\""; fi; i=$((i+1)); done
    echo "jobs:"; echo "  a:"; echo "    runs-on: ubuntu-latest"
    echo "    steps:"; echo "      - run: echo hi"
  } > "$d/.github/workflows/$name.yml" || fixture_failed "$d"
}

# ARM: push lost an entry the PR arm still declares. Every glob is LIVE, so
# arm B has nothing to say — this is arm C failing alone, which also proves the
# two arms are independent rather than one masking the other.
D="$TMP/t8"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
wf_pair "$D" "drifted" 2 "js/docs/**" "scripts/thing.sh" "js/docs/**"
check "drifted mirrored pair -> exit 1"        1 "$(run "$D")"
check "  ...names the workflow"                1 "$(grep -c 'drifted.yml' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"
check "  ...names the arm that LOST the entry" 1 "$(grep -c 'on.push.paths is MISSING' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"
check "  ...names the missing entry"           1 "$(grep -c 'scripts/thing.sh' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"
check "  ...and arm B still reports OK"        1 "$(grep -c 'arm B): OK' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

# CONTROL 1 — the same pair, mirrored. Must stay quiet. Without this, a check
# hard-wired to red on any two-armed workflow would pass the arm above.
D="$TMP/t9"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
wf_pair "$D" "mirrored" 2 "js/docs/**" "scripts/thing.sh" "scripts/thing.sh" "js/docs/**"
check "mirrored pair (order differs) -> exit 0" 0 "$(run "$D")"
check "  ...and arm C says what it checked"     1 "$(grep -cE 'arm C\): OK -- [0-9]+ mirrored' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

# CONTROL 2 — SETS, not lists: a duplicate entry is a no-op to GitHub. The real
# corpus carries three of these in shell-harnesses.yml (253 pull_request entries
# vs 252 push, identical sets). Comparing lists would call that drift.
D="$TMP/t10"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
wf_pair "$D" "duped" 3 "js/docs/**" "scripts/thing.sh" "scripts/thing.sh" "js/docs/**" "scripts/thing.sh"
check "duplicate entry is NOT drift -> exit 0"  0 "$(run "$D")"

# CONTROL 3 — a deliberately asymmetric workflow (paths on one arm, the other
# unfiltered) is not a pair and must not be a finding. 11 workflows in the real
# corpus are shaped this way on purpose.
D="$TMP/t11"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
{ echo "name: asym"; echo "on:"; echo "  pull_request:"; echo "    paths:"
  echo "      - \"js/docs/**\""; echo "  push:"; echo "    branches: [main]"
  echo "jobs:"; echo "  a:"; echo "    runs-on: ubuntu-latest"
  echo "    steps:"; echo "      - run: echo hi"
} > "$D/.github/workflows/asym.yml" || fixture_failed "$D"
check "unfiltered sibling arm is NOT drift -> 0" 0 "$(run "$D")"

# NON-VACUITY on the subject count: a corpus with no two-armed workflow at all
# must say NO SUBJECT, not OK — a gate over nothing is not a certification.
D="$TMP/t12"; mk_tree "$D"
i=0; while [ "$i" -lt 26 ]; do wf "$D" "live$i" "js/docs/**"; i=$((i+1)); done
check "no mirrored pair at all -> exit 0"       0 "$(run "$D")"
check "  ...and arm C says NO SUBJECT, not OK"  1 "$(grep -c 'arm C): NO SUBJECT' "$TMP/out.txt" | awk '{print ($1>0)?1:0}')"

echo ""
echo "---"
harness_finish "workflow-trigger-coverage"
