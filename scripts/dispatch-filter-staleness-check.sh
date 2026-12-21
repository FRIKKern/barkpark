#!/usr/bin/env bash
#
# dispatch-filter-staleness-check.sh — a PR whose head PREDATES a widening of a
# workflow's `pull_request: paths:` filter was dispatched under the OLD filter.
# The widened job never ran on that head, nothing red, and the ABSENCE of a run
# is byte-identical to a pass.
#
# ── THE DEFECT, MEASURED (task-9419f71d6aafe299, filed by deploy-w1 2026-09-13)
#
# PR #17939 merged at 2026-09-12T10:54:49Z (commit 019f60a8b) and added two
# entries to shell-harnesses.yml's `on.pull_request.paths`:
#   .claude/workflows/bp-pds-charter.md
#   tooling/pds/d-number-reservations.tsv
# PR #17933's head b1b11381a was committed at 2026-09-12T10:43:28Z — ELEVEN
# MINUTES EARLIER — and was never re-pushed. Its diff touched
# `.claude/workflows/bp-pds-charter.md` (it minted PDS-D719). The pull_request
# event had already fired against the OLD filter, so `Shell harnesses` never ran
# on that head: `gh api actions/runs?head_sha=b1b11381ad85c…` lists 23 runs and
# NONE of them is Shell harnesses (measured 2026-09-13, that is the control —
# an empty list would have meant a wrong sha, not an absent run). The PR merged
# at 12:26:55Z. The same job then ran on the push to main 24 minutes later and
# FAILED, and main carried that red.
#
# GitHub re-evaluates `paths:` only when an event FIRES. Moving main does not
# fire one. So every open PR is permanently dispatched under whatever filters
# existed at its last push — and the widening it missed is invisible from the
# PR page, because a filtered workflow that does not match emits NO check run at
# all. There is nothing to see and nothing to fix.
#
# ── WHAT THIS SCRIPT DOES, AND WHAT IT DELIBERATELY DOES NOT
#
# It re-evaluates the path filters ON THE MERGE. For each workflow under
# .github/workflows it reads TWO versions:
#   OLD  the file as it exists at the PR HEAD commit — what GitHub's dispatcher
#        actually had in hand when it evaluated that head's event.
#   NEW  the file as it exists at main's tip — what the merge will be governed by.
# A finding is a workflow that matches at least one PR path under NEW and
# none under OLD. One matching path is enough to dispatch the whole workflow.
#
# ONLY A WORKFLOW MAIN CHANGED CAN BE STALE. When a workflow's blob at the tip
# equals its blob at the merge base, main never touched it after the PR forked,
# so the tip's copy does not govern the merge: the head's own version does — or
# the head's deletion of it. Such a workflow is skipped. Without this, a PR that
# itself removes or narrows a `pull_request` trigger (or deletes the workflow)
# read as "absent at head" against main's untouched copy and was refused for a
# change it made on purpose (PR #36849: deploy-harnesses.yml and
# pipefail-sigpipe-scan.yml moved into lane-gates.yml, doc-gates.yml deleted).
# A workflow main ADDED or CHANGED after the merge base is still compared, and
# still refused when it is absent at the head.
#
# It does NOT make any filtered workflow required. It cannot: a workflow-level
# `paths:` filter emits no check run on a non-matching head, so a name pinned
# from one reports `is expected.` forever (honest-gates D18, and see
# scripts/shim-trigger-filter-check.sh). The remedy for a finding is a REBASE,
# not a new required context. This check therefore rides an ADVISORY lane that
# already runs on EVERY pull request (pr-meta.yml, unfiltered `on: pull_request`)
# and blocks nothing on its own. The required set is defined in
# .github/required-checks.json.
#
# ── HOW THIS GATE COULD GO BLIND, AND WHAT STOPS EACH
#
#   1. IT SCANS NOTHING. PyYAML resolves the bare key `on:` in a workflow to the
#      BOOLEAN True (YAML 1.1), so a parser that asks for doc["on"] finds no
#      trigger anywhere and reports a beautifully clean zero. The parser below
#      reads `doc.get("on", doc.get(True))`, and — the part that survives a
#      future edit — ZERO workflows carrying a pull_request paths filter is
#      exit 2 CANNOT READ, never exit 0. A repo with 60 workflows always has some.
#   2. AN EMPTY SUBJECT. No changed paths, an unreadable head, a missing tip ref,
#      no python3: each is its own `CANNOT READ:` line and exit 2. A zero finding
#      prints `OK: <n> changed paths x <m> filtered workflows` with both counts,
#      so "clean" is never inferred from silence.
#
# This file uses NO process substitution, so it is not a member of
# scripts/posix-vacuous-green-census.sh's population and needs no interpreter
# guard. Keep it that way.
#
# Exit codes: 0 no stale dispatch · 1 stale dispatch found (named) · 2 CANNOT
# READ — measured nothing · 3 usage.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HEAD_REF=""
TIP_REF="origin/main"
PATHS_FILE=""
WORKFLOW_DIR=""
MODE=check
CENSUS_DAYS=30

usage() {
  cat <<'USAGE'
usage: bash scripts/dispatch-filter-staleness-check.sh [options]

  --head <ref>        the PR head commit (default: HEAD)
  --tip <ref>         the merge target (default: origin/main)
  --paths-from <file> newline-separated changed paths (default: git diff
                      --name-only $(git merge-base <tip> <head>)..<head>)
  --workflow-dir <d>  directory of workflow YAML (default: <tip>:.github/workflows
                      for NEW, <head>:.github/workflows for OLD). Fixture layout:
                      <d>/old, <d>/new and optional <d>/base (the merge base; a
                      new/ file byte-identical to base/ is unchanged on main)
  --census [--days N] measure the population: every PR merged in the last N days
                      (default 30) whose head predated a filter widening that
                      matched its diff. Needs `gh` and network.
  --selftest          hermetic fixture matrix, both directions. No git, no network.
  --help

exit: 0 clean · 1 stale dispatch found · 2 CANNOT READ (measured nothing) · 3 usage
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --head) HEAD_REF="${2:-}"; shift 2 ;;
    --tip) TIP_REF="${2:-}"; shift 2 ;;
    --paths-from) PATHS_FILE="${2:-}"; shift 2 ;;
    --workflow-dir) WORKFLOW_DIR="${2:-}"; shift 2 ;;
    --census) MODE=census; shift ;;
    --days) CENSUS_DAYS="${2:-}"; shift 2 ;;
    --selftest) MODE=selftest; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "CANNOT READ: unknown argument '$1'" >&2; usage >&2; exit 3 ;;
  esac
done

have_python() {
  command -v python3 >/dev/null 2>&1
}

# ── The matcher. GitHub's paths globs, in one place, used by every mode. ──────
# `**` spans separators, `*` and `?` do not, a leading `!` NEGATES and the LAST
# matching pattern wins (GitHub's documented rule). Written as a python module so
# the selftest can exercise it directly with no git and no YAML.
PY_MATCHER='
import fnmatch, re, sys

def _rx(pat):
    out, i = [], 0
    while i < len(pat):
        c = pat[i]
        if c == "*":
            if pat[i:i+2] == "**":
                out.append(".*"); i += 2
                continue
            out.append("[^/]*"); i += 1
            continue
        if c == "?":
            out.append("[^/]"); i += 1
            continue
        out.append(re.escape(c)); i += 1
    return re.compile("^" + "".join(out) + "$")

def matches(path, patterns):
    """True if PATH is selected by this paths list. Last match wins; a bare
    negation-only list selects everything not excluded."""
    verdict = None
    for p in patterns:
        neg = p.startswith("!")
        body = p[1:] if neg else p
        if _rx(body).match(path):
            verdict = not neg
    if verdict is None:
        # no pattern spoke. An all-negation list defaults to selected.
        return any(p.startswith("!") for p in patterns)
    return verdict
'

PY_TRIGGERS='
import yaml

def pr_paths(text):
    """The on.pull_request.paths list of a workflow, or None when the workflow
    has no pull_request trigger at all, or [] when it is unfiltered."""
    doc = yaml.safe_load(text)
    if not isinstance(doc, dict):
        return None
    # PyYAML resolves the bare key `on:` to the BOOLEAN True under YAML 1.1.
    on = doc.get("on", doc.get(True))
    if on is None:
        return None
    if isinstance(on, str):
        return [] if on == "pull_request" else None
    if isinstance(on, list):
        return [] if "pull_request" in on else None
    if not isinstance(on, dict):
        return None
    if "pull_request" not in on:
        return None
    pr = on.get("pull_request")
    if not isinstance(pr, dict):
        return []
    paths = pr.get("paths")
    if paths is None:
        return []
    return [str(p) for p in paths]
'

run_check() {
  have_python || { echo "CANNOT READ: python3 is not on PATH; the YAML parser is python3" >&2; exit 2; }
  python3 -c 'import yaml' 2>/dev/null || { echo "CANNOT READ: python3 cannot import yaml (PyYAML); nothing was parsed" >&2; exit 2; }

  cd "$REPO_ROOT" || { echo "CANNOT READ: cannot cd to $REPO_ROOT" >&2; exit 2; }

  local head tip
  head="${HEAD_REF:-HEAD}"
  head="$(git rev-parse --verify "$head^{commit}" 2>/dev/null)" || {
    echo "CANNOT READ: head ref '${HEAD_REF:-HEAD}' does not resolve to a commit" >&2; exit 2; }
  tip="$(git rev-parse --verify "$TIP_REF^{commit}" 2>/dev/null)" || {
    echo "CANNOT READ: tip ref '$TIP_REF' does not resolve to a commit (fetch it first)" >&2; exit 2; }

  # The merge base is needed for the diff AND for the "main never touched this
  # workflow" skip. With --paths-from it is optional: no merge base means no
  # skip, so every workflow is compared (the conservative direction).
  local mb=""
  mb="$(git merge-base "$tip" "$head" 2>/dev/null)" || mb=""

  local paths_tmp
  paths_tmp="$(mktemp)" || { echo "CANNOT READ: mktemp failed" >&2; exit 2; }
  if [ -n "$PATHS_FILE" ]; then
    [ -r "$PATHS_FILE" ] || { echo "CANNOT READ: --paths-from '$PATHS_FILE' is not readable" >&2; rm -f "$paths_tmp"; exit 2; }
    grep -v '^[[:space:]]*$' "$PATHS_FILE" > "$paths_tmp"
  else
    [ -n "$mb" ] || { echo "CANNOT READ: no merge-base between $TIP_REF and the head; the histories are unrelated" >&2; rm -f "$paths_tmp"; exit 2; }
    git diff --name-only "$mb".."$head" > "$paths_tmp" 2>/dev/null || {
      echo "CANNOT READ: git diff $mb..$head failed" >&2; rm -f "$paths_tmp"; exit 2; }
  fi
  local npaths
  npaths="$(grep -c . "$paths_tmp")"
  if [ "$npaths" -eq 0 ]; then
    echo "CANNOT READ: the changed-path set is EMPTY — this run measured nothing" >&2
    rm -f "$paths_tmp"; exit 2
  fi

  # unchanged_tmp: names of workflows whose tip copy equals the merge base's.
  local old_tmp new_tmp unchanged_tmp
  old_tmp="$(mktemp -d)"; new_tmp="$(mktemp -d)"; unchanged_tmp="$(mktemp)"
  if [ -n "$WORKFLOW_DIR" ]; then
    # fixture mode: <dir>/old, <dir>/new and optional <dir>/base
    [ -d "$WORKFLOW_DIR/old" ] && [ -d "$WORKFLOW_DIR/new" ] || {
      echo "CANNOT READ: --workflow-dir '$WORKFLOW_DIR' must contain old/ and new/" >&2
      rm -rf "$old_tmp" "$new_tmp"; rm -f "$paths_tmp" "$unchanged_tmp"; exit 2; }
    cp "$WORKFLOW_DIR"/old/*.yml "$old_tmp"/ 2>/dev/null
    cp "$WORKFLOW_DIR"/new/*.yml "$new_tmp"/ 2>/dev/null
    if [ -d "$WORKFLOW_DIR/base" ]; then
      local bf
      for bf in "$WORKFLOW_DIR"/new/*.yml; do
        [ -f "$bf" ] || continue
        cmp -s "$bf" "$WORKFLOW_DIR/base/$(basename "$bf")" && basename "$bf" >> "$unchanged_tmp"
      done
    fi
  else
    local f name tblob bblob
    for f in $(git ls-tree -r --name-only "$tip" -- .github/workflows); do
      case "$f" in *.yml|*.yaml) ;; *) continue ;; esac
      name="$(basename "$f")"
      git show "$tip:$f" > "$new_tmp/$name" 2>/dev/null || :
      git show "$head:$f" > "$old_tmp/$name" 2>/dev/null || :
      [ -s "$old_tmp/$name" ] || rm -f "$old_tmp/$name"
      if [ -n "$mb" ]; then
        tblob="$(git rev-parse -q --verify "$tip:$f" 2>/dev/null)" || tblob=""
        bblob="$(git rev-parse -q --verify "$mb:$f" 2>/dev/null)" || bblob=""
        [ -n "$tblob" ] && [ "$tblob" = "$bblob" ] && echo "$name" >> "$unchanged_tmp"
      fi
    done
  fi

  local nnew
  nnew="$(ls -1 "$new_tmp" 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$nnew" -eq 0 ]; then
    echo "CANNOT READ: zero workflow files read at the tip — the subject is EMPTY" >&2
    rm -rf "$old_tmp" "$new_tmp"; rm -f "$paths_tmp" "$unchanged_tmp"; exit 2
  fi

  local rc
  OLD_DIR="$old_tmp" NEW_DIR="$new_tmp" PATHS_TMP="$paths_tmp" UNCHANGED_TMP="$unchanged_tmp" \
  HEAD_SHA="$head" TIP_SHA="$tip" \
  python3 -c "
$PY_MATCHER
$PY_TRIGGERS
import os, sys

old_dir, new_dir = os.environ['OLD_DIR'], os.environ['NEW_DIR']
changed = [l.strip() for l in open(os.environ['PATHS_TMP']) if l.strip()]
unchanged = set(l.strip() for l in open(os.environ['UNCHANGED_TMP']) if l.strip())

filtered = 0
skipped = 0
findings = []
for name in sorted(os.listdir(new_dir)):
    if not name.endswith(('.yml', '.yaml')):
        continue
    try:
        new_paths = pr_paths(open(os.path.join(new_dir, name)).read())
    except Exception as e:
        print('CANNOT READ: %s failed to parse at the tip: %s' % (name, e), file=sys.stderr)
        sys.exit(2)
    if new_paths is None or new_paths == []:
        continue          # no pull_request trigger, or unfiltered: never stale
    filtered += 1
    if name in unchanged:
        skipped += 1
        continue          # main never touched it: the head's own version lands
    old_file = os.path.join(old_dir, name)
    if os.path.exists(old_file):
        try:
            old_paths = pr_paths(open(old_file).read())
        except Exception:
            old_paths = None
    else:
        old_paths = None
    newly = [p for p in changed if matches(p, new_paths)]
    dispatched = old_paths is not None and (
        not old_paths or any(matches(p, old_paths) for p in changed))
    if newly and not dispatched:
        findings.append((name, newly, 'absent at head' if old_paths is None else 'filter widened'))

if filtered == 0:
    print('CANNOT READ: zero workflows carry an on.pull_request.paths filter. '
          'The parser saw nothing — check the PyYAML bare-\`on:\`-is-True trap.', file=sys.stderr)
    sys.exit(2)

print('subject: %d changed paths x %d path-filtered workflows (head %s, tip %s)'
      % (len(changed), filtered, os.environ['HEAD_SHA'][:9], os.environ['TIP_SHA'][:9]))
print('skipped: %d of %d unchanged on main since the merge base (the head\'s own version, or its deletion, lands)'
      % (skipped, filtered))
if not findings:
    print('OK: no workflow filter widened onto this head after it was pushed.')
    sys.exit(0)
for name, newly, why in findings:
    print('STALE DISPATCH: %s (%s) now matches %s' % (name, why, ', '.join(newly)))
    print('  the pull_request event on this head was evaluated against the OLD filter,')
    print('  so that workflow emitted NO check run — an absence indistinguishable from a pass.')
print('REFUSED: %d workflow(s) will govern this merge that never ran on this head. Rebase and re-push.'
      % len(findings))
sys.exit(1)
"
  rc=$?
  rm -rf "$old_tmp" "$new_tmp"; rm -f "$paths_tmp" "$unchanged_tmp"
  exit "$rc"
}

# ── CENSUS: the measured population (criterion 0) ────────────────────────
# The per-PR verdict above is the PREDICATE; this is the SNAPSHOT it was derived
# from. It reads scripts/lib/dispatch-filter-census.py, which rebuilds main's
# own filter timeline from git and asks the same question of every merged PR in
# the window. Needs `gh` + network, so it is deliberately NOT wired into CI.
run_census() {
  command -v gh >/dev/null 2>&1 || { echo "CANNOT READ: gh is not on PATH; the census reads merged PRs from the API" >&2; exit 2; }
  have_python || { echo "CANNOT READ: python3 is not on PATH" >&2; exit 2; }
  python3 -c 'import yaml' 2>/dev/null || { echo "CANNOT READ: python3 cannot import yaml (PyYAML)" >&2; exit 2; }
  local reader="$REPO_ROOT/scripts/lib/dispatch-filter-census.py"
  [ -r "$reader" ] || { echo "CANNOT READ: $reader is missing" >&2; exit 2; }
  CENSUS_DAYS="$CENSUS_DAYS" CENSUS_TIP="$TIP_REF" CENSUS_ROOT="$REPO_ROOT" \
    python3 "$reader"
  exit $?
}

# ── SELFTEST: hermetic, both directions, no git and no network ───────────────
run_selftest() {
  have_python || { echo "CANNOT READ: python3 is not on PATH" >&2; exit 2; }
  python3 -c 'import yaml' 2>/dev/null || { echo "CANNOT READ: PyYAML is absent" >&2; exit 2; }
  local pass=0 fail=0
  t() { # t <name> <expected-rc> <actual-rc>
    if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1 (rc=$3)";
    else fail=$((fail+1)); echo "  FAIL $1 (expected rc=$2, got rc=$3)"; fi
  }

  local fx; fx="$(mktemp -d)"
  mkdir -p "$fx/wf/old" "$fx/wf/new"
  # The REAL shape: shell-harnesses gained .claude/workflows/bp-pds-charter.md.
  cat > "$fx/wf/old/shell-harnesses.yml" <<'YEOF'
name: Shell harnesses
on:
  pull_request:
    paths:
      - "scripts/doctor.sh"
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  cat > "$fx/wf/new/shell-harnesses.yml" <<'YEOF'
name: Shell harnesses
on:
  pull_request:
    paths:
      - "scripts/doctor.sh"
      - ".claude/workflows/bp-pds-charter.md"
      - "tooling/pds/d-number-reservations.tsv"
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  # A control workflow that never filters — must never produce a finding.
  cat > "$fx/wf/old/pr-meta.yml" <<'YEOF'
name: pr-meta
on:
  pull_request:
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  cp "$fx/wf/old/pr-meta.yml" "$fx/wf/new/pr-meta.yml"

  # ARM 1 — the #17933 shape: the head's diff touches the newly-filtered path.
  printf '%s\n' '.claude/workflows/bp-pds-charter.md' 'api/lib/barkpark/application.ex' > "$fx/p17933"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wf" >"$fx/o1" 2>&1
  t "ARM1 #17933's path set is REFUSED" 1 $?
  grep -q 'STALE DISPATCH: shell-harnesses.yml' "$fx/o1" || { fail=$((fail+1)); echo "  FAIL ARM1 names the workflow"; }
  grep -q 'bp-pds-charter.md' "$fx/o1" || { fail=$((fail+1)); echo "  FAIL ARM1 names the path"; }

  # ARM 2 — THE OTHER DIRECTION. Same widening, a diff that does not touch it.
  printf '%s\n' 'api/lib/barkpark/application.ex' 'docs/openapi.json' > "$fx/pclean"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/pclean" --workflow-dir "$fx/wf" >"$fx/o2" 2>&1
  t "ARM2 a correctly-dispatched PR is NOT flagged" 0 $?
  grep -q '^OK: no workflow filter widened' "$fx/o2" || { fail=$((fail+1)); echo "  FAIL ARM2 prints the OK line"; }
  grep -q 'subject: 2 changed paths x 1 path-filtered workflows' "$fx/o2" || { fail=$((fail+1)); echo "  FAIL ARM2 prints both counts (a zero must show what it measured)"; }

  # ARM 3 — an existing match already dispatched a PR that also gained a match.
  printf '%s\n' 'scripts/doctor.sh' '.claude/workflows/bp-pds-charter.md' > "$fx/pold"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/pold" --workflow-dir "$fx/wf" >/dev/null 2>&1
  t "ARM3 a workflow already dispatched by another changed path is clean" 0 $?

  # ARM 4 — a workflow that did not exist at the head at all, because main ADDED
  # it after the merge base: base/ has no copy, so it is not "unchanged on main"
  # and the head was never dispatched against it.
  mkdir -p "$fx/wf2/old" "$fx/wf2/new" "$fx/wf2/base"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wf2/base/pr-meta.yml"
  cp "$fx/wf/new/shell-harnesses.yml" "$fx/wf2/new/brand-new.yml"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wf2/old/pr-meta.yml"; cp "$fx/wf/old/pr-meta.yml" "$fx/wf2/new/pr-meta.yml"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wf2" >"$fx/o4" 2>&1
  t "ARM4 a workflow main ADDED after the merge base, ABSENT at the head, is refused" 1 $?
  grep -q 'absent at head' "$fx/o4" || { fail=$((fail+1)); echo "  FAIL ARM4 says why"; }

  # ARM 5..8 — THE LOUD REFUSALS. None may be byte-identical to a zero finding.
  : > "$fx/pempty"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/pempty" --workflow-dir "$fx/wf" >"$fx/o5" 2>&1
  t "ARM5 an EMPTY changed-path set is CANNOT READ, not clean" 2 $?
  grep -q '^CANNOT READ: the changed-path set is EMPTY' "$fx/o5" || { fail=$((fail+1)); echo "  FAIL ARM5 distinct line"; }
  grep -q '^OK:' "$fx/o5" && { fail=$((fail+1)); echo "  FAIL ARM5 must not also print OK"; }

  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/nope-not-here" --workflow-dir "$fx/wf" >"$fx/o6" 2>&1
  t "ARM6 an unreadable --paths-from is CANNOT READ" 2 $?
  grep -q '^CANNOT READ: --paths-from' "$fx/o6" || { fail=$((fail+1)); echo "  FAIL ARM6 distinct line"; }

  mkdir -p "$fx/wfempty/old" "$fx/wfempty/new"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wfempty" >"$fx/o7" 2>&1
  t "ARM7 ZERO workflows read is CANNOT READ, not clean" 2 $?
  grep -q '^CANNOT READ: zero workflow files' "$fx/o7" || { fail=$((fail+1)); echo "  FAIL ARM7 distinct line"; }

  mkdir -p "$fx/wfnofilter/old" "$fx/wfnofilter/new"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfnofilter/old/pr-meta.yml"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfnofilter/new/pr-meta.yml"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wfnofilter" >"$fx/o8" 2>&1
  t "ARM8 ZERO path-FILTERED workflows is CANNOT READ (the PyYAML True trap)" 2 $?
  grep -q "bare-\`on:\`-is-True" "$fx/o8" || { fail=$((fail+1)); echo "  FAIL ARM8 names the trap"; }

  bash "$0" --frobnicate >"$fx/o9" 2>&1
  t "ARM9 an unknown argument is usage (3), never a clean 0" 3 $?

  # ARM 10..13 — the matcher itself, the part a YAML change cannot reach.
  python3 -c "
$PY_MATCHER
import sys
c=[('a/b.md',['a/*.md'],True),
   ('a/b/c.md',['a/*.md'],False),
   ('a/b/c.md',['a/**'],True),
   ('x.md',['**','!x.md'],False),
   ('y.md',['**','!x.md'],True),
   ('tooling/pds/d-number-reservations.tsv',['tooling/pds/d-number-reservations.tsv'],True)]
bad=[t for t in c if matches(t[0],t[1])!=t[2]]
print('  ok   ARM10 glob matcher: %d/%d' % (len(c)-len(bad), len(c)))
sys.exit(1 if bad else 0)
" || { fail=$((fail+1)); echo "  FAIL ARM10 glob matcher"; }
  pass=$((pass+1))

  # ARM 11 — the bare-`on:`-is-True parse, asserted DIRECTLY.
  python3 -c "
$PY_TRIGGERS
import sys
txt='''name: x
on:
  pull_request:
    paths: ['a/*.md']
'''
p = pr_paths(txt)
assert p == ['a/*.md'], p
import yaml
d = yaml.safe_load(txt)
assert 'on' not in d and True in d, 'PyYAML no longer folds bare on: to True — revisit the parser'
print('  ok   ARM11 bare \`on:\` reads as boolean True and the parser still finds the filter')
" || { fail=$((fail+1)); echo "  FAIL ARM11 PyYAML True fold"; }
  pass=$((pass+1))

  # ARM 15..18 — THE PR'S OWN CHANGE TO A WORKFLOW. When main never touched a
  # workflow after the merge base (tip blob == base blob), the head's version —
  # or its deletion — is what lands, so the tip's copy cannot be stale.
  # The #36849 shape: the PR deletes one filtered workflow and strips the
  # pull_request trigger from another; main touched neither.
  cat > "$fx/wf/old/schedule-only.yml" <<'YEOF'
name: deploy harnesses
on:
  schedule: [{cron: "0 3 * * *"}]
  workflow_dispatch:
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  cat > "$fx/wf/new/doc-gates-filtered.yml" <<'YEOF'
name: doc gates
on:
  pull_request:
    paths:
      - "api/**"
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  cat > "$fx/wf/new/deploy-filtered.yml" <<'YEOF'
name: deploy harnesses
on:
  pull_request:
    paths:
      - "docs/**"
  schedule: [{cron: "0 3 * * *"}]
  workflow_dispatch:
jobs:
  a:
    runs-on: ubuntu-latest
    steps: [{run: "true"}]
YEOF
  printf '%s\n' 'api/lib/barkpark/application.ex' > "$fx/papi"
  printf '%s\n' 'docs/openapi.json' > "$fx/pdocs"

  mkdir -p "$fx/wfdel/old" "$fx/wfdel/new" "$fx/wfdel/base"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfdel/old/pr-meta.yml"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfdel/new/pr-meta.yml"
  cp "$fx/wf/new/doc-gates-filtered.yml" "$fx/wfdel/new/doc-gates.yml"
  cp "$fx/wf/new/doc-gates-filtered.yml" "$fx/wfdel/base/doc-gates.yml"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/papi" --workflow-dir "$fx/wfdel" >"$fx/o15" 2>&1
  t "ARM15 the PR DELETES a filtered workflow main did not touch: clean" 0 $?
  grep -q '^skipped: 1 of 1 unchanged on main' "$fx/o15" || { fail=$((fail+1)); echo "  FAIL ARM15 prints the skip count"; }

  mkdir -p "$fx/wftrig/old" "$fx/wftrig/new" "$fx/wftrig/base"
  cp "$fx/wf/old/schedule-only.yml" "$fx/wftrig/old/deploy-harnesses.yml"
  cp "$fx/wf/new/deploy-filtered.yml" "$fx/wftrig/new/deploy-harnesses.yml"
  cp "$fx/wf/new/deploy-filtered.yml" "$fx/wftrig/base/deploy-harnesses.yml"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/pdocs" --workflow-dir "$fx/wftrig" >"$fx/o16" 2>&1
  t "ARM16 the PR REMOVES the pull_request trigger of a workflow main did not touch: clean" 0 $?

  # ARM 17 — main WIDENED the filter after the merge base AND the PR also edited
  # the same workflow. The tip's widening governs the merge; the head never ran
  # under it. Still refused.
  mkdir -p "$fx/wfboth/old" "$fx/wfboth/new" "$fx/wfboth/base"
  sed 's/^name: Shell harnesses$/name: Shell harnesses (edited by the PR)/' \
    "$fx/wf/old/shell-harnesses.yml" > "$fx/wfboth/old/shell-harnesses.yml"
  cp "$fx/wf/old/shell-harnesses.yml" "$fx/wfboth/base/shell-harnesses.yml"
  cp "$fx/wf/new/shell-harnesses.yml" "$fx/wfboth/new/shell-harnesses.yml"
  cmp -s "$fx/wfboth/old/shell-harnesses.yml" "$fx/wfboth/base/shell-harnesses.yml" && {
    fail=$((fail+1)); echo "  FAIL ARM17 fixture: the PR's edit changed nothing"; }
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wfboth" >"$fx/o17" 2>&1
  t "ARM17 main widened a workflow the PR ALSO edited: still refused" 1 $?
  grep -q 'STALE DISPATCH: shell-harnesses.yml (filter widened)' "$fx/o17" || { fail=$((fail+1)); echo "  FAIL ARM17 names the workflow"; }

  # ARM 18 — the PR deleted a workflow, but main CHANGED (widened) it after the
  # merge base. The tip's copy is not the base's, so ARM4's refusal holds.
  mkdir -p "$fx/wfdelchg/old" "$fx/wfdelchg/new" "$fx/wfdelchg/base"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfdelchg/old/pr-meta.yml"
  cp "$fx/wf/old/pr-meta.yml" "$fx/wfdelchg/new/pr-meta.yml"
  cp "$fx/wf/old/shell-harnesses.yml" "$fx/wfdelchg/base/shell-harnesses.yml"
  cp "$fx/wf/new/shell-harnesses.yml" "$fx/wfdelchg/new/shell-harnesses.yml"
  bash "$0" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wfdelchg" >"$fx/o18" 2>&1
  t "ARM18 the PR deleted a workflow main CHANGED after the merge base: refused" 1 $?
  grep -q 'STALE DISPATCH: shell-harnesses.yml (absent at head)' "$fx/o18" || { fail=$((fail+1)); echo "  FAIL ARM18 says why"; }

  # ── ARM 12..14 and 19 — MUTATION. Every green above must be load-bearing: gut the
  # comparison in a COPY of this file and the arms that proved the finding must
  # RED, while the refusals stay refusals. A suite that survives its own
  # mutation was measuring nothing.
  local SUT MUT
  SUT="${BASH_SOURCE[0]}"
  # The mutant lives BESIDE the SUT, not in the fixture dir: this script derives
  # REPO_ROOT from its own dirname, and a copy under /tmp resolves a REPO_ROOT
  # that is not a git repository — every mutant then exits 2 for the wrong
  # reason and the whole mutation matrix "fails" while proving nothing.
  MUT="$(dirname "$SUT")/.dispatch-filter-staleness-mutant.tmp.sh"
  trap 'rm -f "$MUT"' RETURN

  # M1: the widening comparison is neutered — every new match counts as old.
  sed 's/^    if newly and not dispatched:$/    if False:/' "$SUT" > "$MUT"
  cmp -s "$SUT" "$MUT" && { fail=$((fail+1)); echo "  FAIL ARM12 mutation M1 changed nothing (the anchor line moved)"; }
  bash "$MUT" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wf" >/dev/null 2>&1
  t "ARM12 M1 (widening comparison gutted) makes ARM1 go GREEN — ARM1 is load-bearing" 0 $?

  # M2: the vacuity guard is removed — zero filtered workflows must stop being
  # a refusal. If ARM8 still passes without the guard, ARM8 proved nothing.
  sed "s/^if filtered == 0:$/if False:/" "$SUT" > "$MUT"
  cmp -s "$SUT" "$MUT" && { fail=$((fail+1)); echo "  FAIL ARM13 mutation M2 changed nothing (the anchor line moved)"; }
  bash "$MUT" --head HEAD --tip HEAD --paths-from "$fx/p17933" --workflow-dir "$fx/wfnofilter" >/dev/null 2>&1
  t "ARM13 M2 (vacuity guard removed) turns ARM8's refusal into a silent 0" 0 $?

  # M3: the empty-subject guard is removed. An empty changed-path set must stop
  # being a refusal — that is the exact shape of a detector failing silently.
  sed 's/^  if \[ "\$npaths" -eq 0 \]; then$/  if false; then/' "$SUT" > "$MUT"
  cmp -s "$SUT" "$MUT" && { fail=$((fail+1)); echo "  FAIL ARM14 mutation M3 changed nothing (the anchor line moved)"; }
  bash "$MUT" --head HEAD --tip HEAD --paths-from "$fx/pempty" --workflow-dir "$fx/wf" >/dev/null 2>&1
  t "ARM14 M3 (empty-subject guard removed) turns ARM5's refusal into a silent 0" 0 $?

  # M4: the "main never touched it" skip is removed. ARM15's deleted workflow
  # must go back to the false "absent at head" refusal — so ARM15 is load-bearing.
  sed 's/^    if name in unchanged:$/    if False:/' "$SUT" > "$MUT"
  cmp -s "$SUT" "$MUT" && { fail=$((fail+1)); echo "  FAIL ARM19 mutation M4 changed nothing (the anchor line moved)"; }
  bash "$MUT" --head HEAD --tip HEAD --paths-from "$fx/papi" --workflow-dir "$fx/wfdel" >/dev/null 2>&1
  t "ARM19 M4 (merge-base skip removed) turns ARM15's clean into a refusal" 1 $?

  rm -rf "$fx"; rm -f "$MUT"
  echo "selftest: $pass passed, $fail failed"
  [ "$fail" -eq 0 ] || return 1
  return 0
}

case "$MODE" in
  check) run_check ;;
  census) run_census ;;
  selftest) run_selftest; exit $? ;;
  *) usage >&2; exit 3 ;;
esac
