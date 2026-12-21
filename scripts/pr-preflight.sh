#!/usr/bin/env bash
# pr-preflight.sh — run, before you push, the fast PR gates your diff reaches.
#
# WHY. Each gate below has, at least once, gone red on a pushed PR when the
# same red was available locally for a few seconds of CPU: the file-size
# ratchet (#37034), doc budgets (#37041), the front-page README guard
# (#36906), unreachable assert messages (#37061), the exclusion-anchor arm of
# the PDS receipt census (#37052), the CastError status contract (#37050),
# the toolchain owner table (#37025), the Elixir path-escape ratchet (#37045)
# and the js changeset rule (#36901). A hosted run costs a queue slot and a
# round trip; this costs the gates themselves and nothing else.
#
# WHAT RUNS. Five gates run on every non-empty diff. The rest run only when
# the diff reaches the paths they guard (`--plan` prints the routing). Each
# gate is the repo's own script, invoked the way CI invokes it, except four
# small checks done inline here because their CI home is a slow job:
#   frontpage-readme-guard   the diff ADDS .github/README* or docs/README*
#   casterror-status-contract  the api/lib rule of CastErrorStatusContractTest,
#                            applied to the changed api/lib/**/*.ex files
#   changeset-required       js/packages/** or js/test-harnesses/** changed
#                            and no js/.changeset/<name>.md is in the diff
#                            (a proxy for `pnpm changeset status`, which
#                            needs `pnpm install`)
#   pr-required-mirror       the two pr-required.sh copies are byte-identical
#
# IT IS A PREFLIGHT, NOT A VERDICT. It runs no compile, no test suite, no
# install and no browser, so a green here says only that these gates are
# green. CI stays the judge.
#
# NO SILENT SKIP-PASS. A gate the diff reaches but whose tool is missing
# (python3, PyYAML, node, elixir) is counted as MISSING_DEP, named on stderr,
# and keeps the exit code off 0. A gate that cannot measure (any nonzero exit)
# is a FAIL, never a pass.
#
# THE DIFF. Paths changed between the merge-base of --base and HEAD
# (`--no-renames`, so a move reaches both its old and new path). With
# --include-dirty, staged, unstaged and untracked paths are added. With
# --files-from, the list is read from a file instead and git is used only for
# "was this path in the base?"; FILE must be a regular readable file, or `-`
# for stdin. Paths come from git NUL-delimited, so a name git would quote
# (a `"`, a `\`, a tab) still routes. Content checks read the working tree, like the
# gate scripts beside them. new-lineref-check reads commits only: commit
# before trusting its verdict on dirty work.
#
# Usage:
#   scripts/pr-preflight.sh [--base REF] [--files-from FILE] [--include-dirty] [--plan]
#   scripts/pr-preflight.sh --help
#
#   --base REF          compare against REF (default origin/main)
#   --files-from FILE   changed paths, one per line (# lines and blanks skipped)
#   --include-dirty     add staged, unstaged and untracked paths to the diff
#   --plan              print which gates the diff reaches, run none, exit 0
#
#   PR_PREFLIGHT_ROOT=<dir> runs against another tree (the test harness uses
#   it for fixture repos).
#
# EXIT CODES
#   0  every reached gate passed (or the diff is empty)
#   1  at least one gate failed
#   2  nothing failed, but at least one reached gate could not run (MISSING_DEP),
#      or the diff could not be read, or bad usage. Never a pass.
#
# SKIPPED. A gate that exits 0 but prints `<gate>: SKIPPED` (new-lineref-check
# does when HEAD is the merge base, e.g. a dirty-only run) looked at nothing.
# It is reported as SKIPPED and counted apart from passed; it does not change
# the exit code.
#
# bash 3.2 safe (macOS /bin/bash): no associative arrays, no mapfile.
set -uo pipefail

ROOT="${PR_PREFLIGHT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
BASE="origin/main"
FILES_FROM=""
DIRTY=0
PLAN=0

PASSED=0
FAILED=0
MISSING_DEP=0
SKIPPED=0

usage() {
  sed -n '/^# Usage:/,/^# bash 3.2/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'
}

refuse() {
  echo "pr-preflight: REFUSED: $*" >&2
  echo "pr-preflight: $PASSED passed, $FAILED failed, $MISSING_DEP missing_dep, $SKIPPED skipped" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --base)          [ $# -ge 2 ] || refuse "--base needs a ref"; BASE="$2"; shift 2 ;;
    --base=*)        BASE="${1#--base=}"; shift ;;
    --files-from)    [ $# -ge 2 ] && [ -n "$2" ] || refuse "--files-from needs a file"
                     FILES_FROM="$2"; shift 2 ;;
    --files-from=*)  FILES_FROM="${1#--files-from=}"
                     [ -n "$FILES_FROM" ] || refuse "--files-from needs a file"; shift ;;
    --include-dirty) DIRTY=1; shift ;;
    --plan)          PLAN=1; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               usage >&2; refuse "unknown argument: $1" ;;
  esac
done

# Resolve a relative --files-from against the caller's directory, before cd.
if [ -n "$FILES_FROM" ]; then
  case "$FILES_FROM" in -|/*) ;; *) FILES_FROM="$PWD/$FILES_FROM" ;; esac
fi

cd "$ROOT" 2>/dev/null || refuse "cannot enter $ROOT"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pr-preflight.XXXXXX")" || refuse "mktemp failed"
trap 'rm -rf "$WORK"' EXIT
CHANGED="$WORK/changed"

# ---------------------------------------------------------------- the diff ---
command -v git >/dev/null 2>&1 || refuse "git is not on PATH; cannot read the diff"
gitq() { git -c core.quotepath=off "$@"; }
# NUL-delimited names, one per line: git never quotes a -z name.
zlines() { tr '\0' '\n'; }

BASE_SHA="$(git rev-parse --verify -q "$BASE^{commit}" 2>/dev/null)" || BASE_SHA=""
MB=""
if [ -n "$BASE_SHA" ]; then
  MB="$(git merge-base "$BASE_SHA" HEAD 2>/dev/null)" || MB=""
fi

if [ -n "$FILES_FROM" ]; then
  # A directory or other non-file can be "readable" and still yield no lines;
  # an empty list would be a green. Demand a regular readable file.
  if [ "$FILES_FROM" = "-" ]; then
    cat >"$WORK/files-from" || refuse "--files-from -: cannot read stdin"
    FF_SRC="$WORK/files-from"
  else
    [ -f "$FILES_FROM" ] && [ -r "$FILES_FROM" ] \
      || refuse "--files-from $FILES_FROM is not a regular readable file"
    FF_SRC="$FILES_FROM"
  fi
  sed -e 's/\r$//' -e 's#^\./##' "$FF_SRC" >"$WORK/files-raw" \
    || refuse "--files-from $FILES_FROM could not be read"
  awk 'NF && !/^#/' "$WORK/files-raw" | LC_ALL=C sort -u >"$CHANGED" \
    || refuse "--files-from $FILES_FROM could not be parsed"
else
  [ -n "$BASE_SHA" ] || refuse "cannot resolve base ref '$BASE' (git fetch origin main?)"
  [ -n "$MB" ] || refuse "no merge-base between '$BASE' and HEAD"
  {
    if [ "$DIRTY" = 1 ]; then
      { gitq diff -z --name-only --no-renames "$MB" || echo "::diff-failed::"; } | zlines
      { gitq ls-files -z --others --exclude-standard || echo "::diff-failed::"; } | zlines
    else
      { gitq diff -z --name-only --no-renames "$MB" HEAD || echo "::diff-failed::"; } | zlines
    fi
  } | LC_ALL=C sort -u >"$CHANGED" || refuse "could not list the diff"
  if grep -q '^::diff-failed::$' "$CHANGED"; then refuse "git diff failed"; fi
fi

N_CHANGED="$(wc -l <"$CHANGED" | tr -d ' ')"
SRC="merge-base ${MB:-?} of $BASE"
[ -n "$FILES_FROM" ] && SRC="--files-from $FILES_FROM"
[ "$DIRTY" = 1 ] && SRC="$SRC + dirty"
echo "pr-preflight: $N_CHANGED changed path(s) ($SRC)"

if [ "$N_CHANGED" -eq 0 ]; then
  echo "pr-preflight: empty diff, no gate is reached"
  echo "pr-preflight: $PASSED passed, $FAILED failed, $MISSING_DEP missing_dep, $SKIPPED skipped"
  exit 0
fi

# ------------------------------------------------------------- helpers -------
reaches() { grep -Eq "$1" "$CHANGED"; }
changed_matching() { grep -E "$1" "$CHANGED" || true; }

# A path is ADDED when it exists now and did not exist at the merge-base
# (with no merge-base to ask, existing is enough).
is_added() {
  [ -e "$1" ] || return 1
  [ -n "$MB" ] || return 0
  ! git cat-file -e "$MB:$1" 2>/dev/null
}

# Prints the missing ones of a comma-separated dep list, comma-separated.
missing_deps() {
  local out="" d
  local IFS=,
  for d in $1; do
    case "$d" in
      PyYAML)
        if ! command -v python3 >/dev/null 2>&1; then out="$out${out:+, }python3"
        elif ! python3 -c 'import yaml' >/dev/null 2>&1; then out="$out${out:+, }PyYAML"
        fi ;;
      "") ;;
      *) command -v "$d" >/dev/null 2>&1 || out="$out${out:+, }$d" ;;
    esac
  done
  printf '%s' "$out"
}

# gate NAME REACHED(0|1) DEPS CMD...
gate() {
  local name="$1" reached="$2" deps="$3" missing rc t0 dt log
  shift 3
  if [ "$reached" != 1 ]; then
    printf '  skip %s\n' "$name"
    return 0
  fi
  missing="$(missing_deps "$deps")"
  if [ "$PLAN" = 1 ]; then
    if [ -n "$missing" ]; then printf '  run  %s  [MISSING_DEP (%s)]\n' "$name" "$missing"
    else printf '  run  %s\n' "$name"; fi
    return 0
  fi
  if [ -n "$missing" ]; then
    MISSING_DEP=$((MISSING_DEP + 1))
    printf '  MISSING_DEP (%s) %s: `%s` needs it; not judged, and not a pass\n' \
      "$missing" "$name" "$*" >&2
    return 0
  fi
  log="$WORK/$name.log"
  t0=$SECONDS
  ( "$@" ) >"$log" 2>&1
  rc=$?
  dt=$((SECONDS - t0))
  if [ "$rc" -eq 0 ] && grep -q "^$name: SKIPPED" "$log"; then
    # Exit 0 but it says it looked at nothing: not a pass.
    SKIPPED=$((SKIPPED + 1))
    printf '  SKIPPED %s (%ss): ' "$name" "$dt"
    grep -m1 "^$name: SKIPPED" "$log" | sed "s/^$name: SKIPPED *//"
  elif [ "$rc" -eq 0 ]; then
    PASSED=$((PASSED + 1))
    printf '  ok   %s (%ss)\n' "$name" "$dt"
  else
    FAILED=$((FAILED + 1))
    printf '  FAIL %s (rc %s, %ss): %s\n' "$name" "$rc" "$dt" "$*" >&2
    tail -n 25 "$log" | sed 's/^/       | /' >&2
  fi
}

# ------------------------------------------------------- inline checks -------
check_frontpage_readme() {
  local p bad=0
  while IFS= read -r p; do
    if is_added "$p"; then
      echo "ADDED $p: GitHub shows .github/README* (and docs/README* when the root"
      echo "  has none) on the repo front page in place of README.md (#36906)."
      bad=1
    fi
  done <<EOF
$(changed_matching '^(\.github|docs)/README[^/]*$')
EOF
  [ "$bad" -eq 0 ] && echo "no .github/README* or docs/README* added"
  return "$bad"
}

# The rule of api/test/barkpark/casterror_status_contract_test.exs, verbatim:
# an api/lib .ex line naming CastError and 500 must carry a justifier.
check_casterror_status() {
  local p line hits=0
  while IFS= read -r p; do
    [ -n "$p" ] && [ -f "$p" ] || continue
    # Prefix with printf, never by building a sed program from a filename.
    grep -n 'CastError' "$p" | grep '500' \
      | grep -vE 'FunctionClauseError|fallback|chunked|wrong' \
      | while IFS= read -r line; do printf '%s:%s\n' "$p" "$line"; done \
      >>"$WORK/casterror.hits"
  done <<EOF
$(changed_matching '^api/lib/.*\.ex$')
EOF
  [ -f "$WORK/casterror.hits" ] && hits="$(wc -l <"$WORK/casterror.hits" | tr -d ' ')"
  if [ "$hits" -gt 0 ]; then
    cat "$WORK/casterror.hits"
    echo "$hits line(s) assert a CastError -> 500 mapping. phoenix_ecto maps both"
    echo "CastError structs to 400; say 400, or name the real reason (FunctionClauseError,"
    echo "Plug's fallback, chunked). Barkpark.CastErrorStatusContractTest reds on these."
    return 1
  fi
  echo "no unjustified CastError + 500 line in the changed api/lib files"
}

check_changeset() {
  local p found=""
  while IFS= read -r p; do
    [ -n "$p" ] && [ -f "$p" ] && found="$p" && break
  done <<EOF
$(changed_matching '^js/\.changeset/[^/]+\.md$' | grep -v '^js/\.changeset/README\.md$')
EOF
  if [ -n "$found" ]; then echo "changeset: $found"; return 0; fi
  echo "js/packages or js/test-harnesses changed with no js/.changeset/<name>.md in the diff;"
  echo "\`pnpm changeset status\` (js-tests.yml) blocks it. Add one: cd js && pnpm changeset"
  echo "(an empty changeset is fine for a no-release change)."
  return 1
}

PR_REQ_A="scripts/pr-required.sh"
PR_REQ_B=".claude/skills/orchestrate-tasks/helpers/pr-required.sh"
check_mirror() {
  [ -f "$PR_REQ_A" ] || { echo "missing $PR_REQ_A"; return 1; }
  [ -f "$PR_REQ_B" ] || { echo "missing $PR_REQ_B"; return 1; }
  if cmp -s "$PR_REQ_A" "$PR_REQ_B"; then
    echo "$PR_REQ_A == $PR_REQ_B (byte-identical)"
    return 0
  fi
  echo "$PR_REQ_A and $PR_REQ_B differ; they are cmp-mirrored (elixir.yml + the"
  echo "pr-required selftest). Make the same edit in both."
  return 1
}

check_exclusion_anchors() {
  local out="$WORK/census.out" rc
  elixir scripts/pds-elixir-receipt-census.exs >"$out" 2>&1
  rc=$?
  cat "$out"
  [ "$rc" -eq 0 ] || return "$rc"
  # The census exits 0 on a run that never reached the arm; demand its line.
  grep -q 'PASS  EXCLUSION-ANCHORS-FRESH' "$out" || {
    echo "census exited 0 without printing PASS  EXCLUSION-ANCHORS-FRESH"
    return 1
  }
}

# --------------------------------------------------------------- routing -----
r() { if reaches "$1"; then echo 1; else echo 0; fi; }

R_API_TEST="$(r '^api/test/')"
R_CONTROLLERS="$(r '^api/lib/barkpark_web/controllers/')"
R_API_LIB_EX="$(r '^api/lib/.*\.ex$')"
R_ROSTER="$(r '^api/priv/plugins/|^api/CLAUDE\.md$')"
R_WIRING="$(r '^scripts/|^\.github/')"
R_OWNERS="$(r '^\.github/workflows/|^scripts/toolchain-owners\.tsv$')"
R_DISPATCH="$(r '^\.github/workflows/shell-harnesses\.yml$|^\.github/shell-harness-legs\.json$|^scripts/shell-harness-dispatch\.sh$')"
R_PATH_ESCAPE="$(r '^api/|^scripts/desk-rig-local/|^scripts/elixir-')"
R_JS_PACKAGES="$(r '^js/packages/|^js/test-harnesses/')"
R_MIRROR="$(r '^scripts/pr-required\.sh$|^\.claude/skills/orchestrate-tasks/helpers/pr-required\.sh$')"
R_VENDOR="$(r '^api/assets/paper-surface|^paper-editor/src/paper-surface|^templates/|^js/packages/(core|react)/')"

[ "$PLAN" = 1 ] && echo "pr-preflight: plan (nothing is run)"

# Always on. Without a resolvable base the ratchet runs absolute (it skips its
# new-file rule and says so), as CI does on a push.
if [ -n "$BASE_SHA" ]; then
  gate file-size-ratchet        1 python3 python3 scripts/file-size-ratchet.py --base "$BASE"
else
  gate file-size-ratchet        1 python3 python3 scripts/file-size-ratchet.py
fi
gate new-lineref-check          1 ""      bash scripts/new-lineref-check.sh "$BASE"
gate lineref-sweep              1 node    node tooling/doc-truth/lineref-sweep.mjs
gate doc-budgets                1 ""      bash scripts/check-doc-budgets.sh
gate frontpage-readme-guard     1 ""      check_frontpage_readme

# Reached by the diff.
gate unreachable-assert-message "$R_API_TEST"    elixir  bash scripts/unreachable-assert-message-check.sh
gate exclusion-anchors-fresh    "$R_CONTROLLERS" elixir  check_exclusion_anchors
gate casterror-status-contract  "$R_API_LIB_EX"  ""      check_casterror_status
gate roster-drift               "$R_ROSTER"      ""      bash scripts/roster-drift-check.sh
gate selftest-wiring-census     "$R_WIRING"      ""      bash scripts/selftest-wiring-census.sh
gate workflow-owner             "$R_OWNERS"      python3 bash scripts/workflow-owner-check.sh
gate toolchain-drift            "$R_OWNERS"      ""      bash scripts/toolchain-drift-check.sh
gate shell-harnesses-dispatch   "$R_DISPATCH"    PyYAML  bash scripts/shell-harnesses-dispatch.test.sh
gate fold-coverage-proof        "$R_DISPATCH"    PyYAML  bash scripts/fold-coverage-proof.sh
gate elixir-path-escape         "$R_PATH_ESCAPE" ""      bash scripts/elixir-path-escape-check.sh
gate changeset-required         "$R_JS_PACKAGES" ""      check_changeset
gate pr-required-mirror         "$R_MIRROR"      ""      check_mirror
gate vendor-freshness           "$R_VENDOR"      node    node scripts/check-vendor-freshness.mjs

if [ "$PLAN" = 1 ]; then
  echo "pr-preflight: plan only, exit 0"
  exit 0
fi

echo "pr-preflight: $PASSED passed, $FAILED failed, $MISSING_DEP missing_dep, $SKIPPED skipped"
[ "$FAILED" -gt 0 ] && exit 1
[ "$MISSING_DEP" -gt 0 ] && exit 2
exit 0
