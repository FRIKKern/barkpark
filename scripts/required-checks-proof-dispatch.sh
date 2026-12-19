#!/usr/bin/env bash
# required-checks-proof-dispatch.sh EVENT BEFORE [AFTER]  — prints RCD_PROOF=true|false
# required-checks-proof-dispatch.sh --selftest
#
# Does a push to main owe the two long required-check proofs — "Prove the
# toolchain by mutation (hermetic)" in `Required-check spec gate` and "Prove
# the toolchain against the live API (§10, §11)" in the advisory job, about 30
# runner-minutes each? .github/workflows/required-checks-drift.yml appends the
# line this prints to $GITHUB_ENV and gates both steps on `RCD_PROOF != 'false'`.
#
# WHY (lever 3, task-3cb0fea620fb6d48). The mutation suite proves the TOOLCHAIN
# can still catch drift; the 0.2-min `Three-way drift check` catches the DRIFT.
# MEASURED 2026-12-07..14 with this script over every push run: 56 of 81 owed
# neither long proof (3,230 runner-min on the two steps), and 2026-12-06..12 in
# all 31 red advisory runs the three-way step was red too — no drift was
# caught by the long proof alone.
# The PR copy of the suite (pr-meta.yml, `RCD_TOUCHED`) still runs on every PR
# that edits any workflow, the spec or a required-checks script; the nightly
# run and every workflow_dispatch run prove everything.
#
# TRUE (run the proof) on:
#   - any event but `push` (schedule, workflow_dispatch, …);
#   - an empty, all-zero, unresolvable or unfetchable BEFORE, an unresolvable
#     AFTER, an empty diff, or any git error;
#   - a PROOF INPUT: a file the mutation suite reads or that runs it (below);
#   - a workflow file added, removed, renamed or retyped;
#   - a modified workflow whose SHAPE changed: its `name:`, a trigger or a
#     trigger's key (`paths:`, `branches:`, `types:` …), a job id, or a job's
#     name / needs / if / uses / with / strategy (matrix legs and values) /
#     continue-on-error block. Those decide which check-run names render and
#     how they conclude — what the census reads.
# FALSE only on a readable, non-empty diff with none of the above: step bodies,
# step names, comments, job env/permissions/outputs, `runs-on:` (the runner
# label; MEASURED 2026-12-07..14, 28 push runs changed only that, and nothing
# in the suite, verify or generate reads it off the real tree), a strategy's
# max-parallel/fail-fast, the globs inside a `paths:` list or the details of a
# workflow_dispatch input, or files outside the set.
#
# POLARITY: anything unreadable is TRUE, and the step reads `!= 'false'`, so a
# dispatcher that dies or prints nothing also runs the proof. Never a silent
# skip: the reason goes to stderr, and the workflow's NOT RUN step says so.
#
# THE SHAPE IS PROJECTED BY INDENTATION, NOT PARSED (no PyYAML on a dev Mac,
# and the plan's -U0 hunk regex missed matrix values and multi-line job `if:`
# blocks). Full-line comments and blank lines drop; top-level `name`/`on`
# survive (`on:` to two levels: trigger, then its keys); under `jobs:` every job id line survives, and of each job's
# keys only the shape keys above survive, each with its whole nested block.
# The indents are measured per file, not assumed. Before and after
# projections are compared as text, so any byte change in a kept block is TRUE.
#
# HERE-STRINGS, never `printf … | grep -q` (pipefail + SIGPIPE turns a true
# match into a miss; required-checks.test.sh §28 has the measured case).
set -uo pipefail

PROOF_INPUTS='^(\.github/required-checks[^/]*|scripts/required-checks[^/]*|scripts/lib/check-runs\.sh|scripts/lib/harness\.sh|scripts/main-red-breaker\.sh|scripts/breaker-capture\.sh|scripts/mutant\.sh|scripts/registration-deadlock-sweep\.sh|scripts/fixtures/registration-flip/.*|\.github/workflows/required-checks-drift\.ya?ml)$'

# shellcheck disable=SC2016 # awk program, not shell
SHAPE_AWK='
function lead(s) { match(s, /^ */); return RLENGTH }
function keyof(s) { sub(/^ */, "", s); sub(/:.*/, "", s); gsub(/["\047]/, "", s); return s }
/^[[:space:]]*(#.*)?$/ { next }
{
  i = lead($0)
  if (i == 0) {
    top = keyof($0); jind = -1; kind = -1; keep = 0; oind = -1; okind = -1
    if (top == "name" || top == "on" || top == "true" || top == "jobs") print
    next
  }
  if (top == "on" || top == "true") {
    if (oind < 0) oind = i
    if (i <= oind) { print; okind = -1; next }
    if (okind < 0) okind = i
    if (i <= okind) print
    next
  }
  if (top != "jobs") next
  if (jind < 0) jind = i
  if (i <= jind) { print; kind = -1; keep = 0; next }
  if (kind < 0) kind = i
  if (i <= kind) {
    keep = (keyof($0) ~ /^(name|needs|if|uses|with|strategy|continue-on-error)$/)
    if (keep) print
    next
  }
  if (keep && keyof($0) !~ /^(max-parallel|fail-fast)$/) print
}'

ZERO=0000000000000000000000000000000000000000

decide() { # EVENT BEFORE AFTER — prints RCD_PROOF=…, reason on stderr, exit 0
  local event="$1" before="$2" after="$3" files status f a b
  emit() { echo "RCD_PROOF=$1"; echo "required-checks proof dispatch: $1 — $2" >&2; exit 0; }
  [ "$event" = push ] || emit true "event '${event:-<none>}' always runs the proof"
  case "$before" in '' | "$ZERO") emit true "no previous head (before='${before}')" ;; esac
  git rev-parse --git-dir >/dev/null 2>&1 || emit true "not inside a git checkout"
  after="$(git rev-parse --verify --quiet "${after}^{commit}")" || emit true "head '${3}' does not resolve"
  if ! git cat-file -e "${before}^{commit}" 2>/dev/null; then
    git fetch --quiet --no-tags --depth=1 origin "$before" 2>/dev/null \
      || emit true "previous head ${before} is not fetchable"
    git cat-file -e "${before}^{commit}" 2>/dev/null || emit true "previous head ${before} is still unreadable after the fetch"
  fi
  files="$(git diff --name-only --no-renames "$before" "$after")" || emit true "the diff ${before:0:12}..${after:0:12} is unreadable"
  [ -n "$files" ] || emit true "empty diff ${before:0:12}..${after:0:12}"
  if grep -qE "$PROOF_INPUTS" <<<"$files"; then
    emit true "a proof input changed: $(grep -E "$PROOF_INPUTS" <<<"$files" | head -3 | tr '\n' ' ')"
  fi
  status="$(git diff --name-status --no-renames "$before" "$after" -- .github/workflows)" || emit true "the workflow status is unreadable"
  if grep -qvE '^M[[:space:]]' <<<"$status"; then
    [ -z "$status" ] || emit true "a workflow file was added, removed or retyped: $(grep -vE '^M[[:space:]]' <<<"$status" | head -3 | tr '\n' ' ')"
  fi
  while IFS=$'\t' read -r st f; do
    [ "$st" = M ] || continue
    case "$f" in *.yml | *.yaml) ;; *) continue ;; esac
    b="$(git show "${before}:${f}" | awk "$SHAPE_AWK")" || emit true "cannot read ${f} at the previous head"
    a="$(git show "${after}:${f}" | awk "$SHAPE_AWK")" || emit true "cannot read ${f} at this head"
    [ -n "$a" ] && [ -n "$b" ] || emit true "${f} projects to nothing — no shape to compare"
    [ "$a" = "$b" ] || emit true "a trigger, job id, job name or job shape changed in ${f}"
  done <<<"$status"
  emit false "only step bodies or non-proof files changed; the floor, the three-way check, the shape lints and the nightly run still run"
}

# ── --selftest: planted fixture repos, every arm both ways ───────────────────
selftest() {
  local self tmp pass=0 fail=0 n_floor=30
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/rcd-proof-selftest.XXXXXX")" || { echo "CANNOT MEASURE: mktemp failed" >&2; exit 2; }
  trap 'rm -rf "$tmp"' EXIT
  export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid \
    GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
  export GIT_CEILING_DIRECTORIES="$tmp"
  mkdir -p "$HOME"
  git config --global init.defaultBranch main; git config --global commit.gpgsign false
  git config --global core.hooksPath /dev/null; git config --global uploadpack.allowAnySHA1InWant true

  ok() { pass=$((pass + 1)); echo "ok   $*"; }
  no() { fail=$((fail + 1)); echo "FAIL $*"; }
  # expect LABEL WANT [SCRIPT] -- cmd…: run the dispatcher, compare the ONE RCD_PROOF line.
  expect() {
    local label="$1" want="$2" script="$self" out got n
    shift 2
    if [ "${1:-}" != -- ]; then script="$1"; shift; fi
    shift
    out="$(bash "$script" "$@" 2>"$tmp/err")"
    n="$(grep -c '^RCD_PROOF=' <<<"$out")"
    got="${out#RCD_PROOF=}"
    if [ "$n" = 1 ] && [ "$got" = "$want" ] && [ -s "$tmp/err" ]; then
      ok "$label → $want ($(grep -m1 '^required-checks proof dispatch: ' "$tmp/err" | sed 's/^required-checks proof dispatch: //' | cut -c1-90))"
    else
      no "$label: want RCD_PROOF=$want, got '${out}' (${n} line(s)); stderr: $(head -2 "$tmp/err")"
    fi
  }

  # The base fixture: a two-job workflow with a matrix, a multi-line job `if:`,
  # a step body, and a proof input, plus one file outside every set.
  local r="$tmp/repo"
  mkdir -p "$r/.github/workflows" "$r/scripts/lib"
  git -C "$r" init -q
  cat >"$r/.github/workflows/ci.yml" <<'YML'
name: ci
on:
  push:
    branches: [main]
    paths:
      - "src/**"
jobs:
  # a comment line
  build:
    name: Build (${{ matrix.os }})
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [ubuntu-latest, macos-latest]
    env:
      FOO: bar
    steps:
      - name: Compile
        run: |
          echo compile
          make all
  test:
    name: Test
    needs: build
    if: >-
      github.event_name == 'push' &&
      github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - name: Run tests
        run: echo test
YML
  echo 'echo suite' >"$r/scripts/required-checks.test.sh"
  echo 'lib' >"$r/scripts/lib/check-runs.sh"
  echo 'readme' >"$r/README.md"
  git -C "$r" add -A && git -C "$r" commit -qm base
  local base; base="$(git -C "$r" rev-parse HEAD)"

  # commit_from BASE LABEL CMD… — branch off BASE, apply CMD in the repo, commit, print the sha.
  commit_from() {
    local from="$1" label="$2"; shift 2
    git -C "$r" checkout -q --detach "$from"
    (cd "$r" && "$@") || { echo "CANNOT BUILD fixture '$label'" >&2; return 1; }
    git -C "$r" add -A && git -C "$r" commit -qm "$label" --allow-empty && git -C "$r" rev-parse HEAD
  }
  edit() { # FILE PERL-EXPR — in place, and the file MUST change (a plant that never lands proves nothing)
    local before; before="$(cksum <"$1")"
    perl -0pi -e "$2" "$1" && [ "$(cksum <"$1")" != "$before" ]
  }
  ci=.github/workflows/ci.yml

  # NOT a subshell: expect() counts into pass/fail, and a ( … ) would drop the count.
  run_in() { local dir="$1" here="$PWD"; shift; cd "$dir" || { no "cannot enter $dir"; return; }; "$@"; cd "$here" || exit 2; }
  X() { local label="$1" want="$2" sha="$3"; shift 3; run_in "$r" expect "$label" "$want" -- push "${1:-$base}" "$sha"; }

  echo "== the FALSE arm: only step bodies or non-proof files changed =="
  local s
  s="$(commit_from "$base" step-body edit "$ci" 's/make all/make all -j4/')" || no "fixture step-body"
  X "a step-body-only edit" false "$s"
  s="$(commit_from "$base" step-name edit "$ci" 's/- name: Compile/- name: Compile it/')" || no "fixture step-name"
  X "a step NAME edit (no check-run name moves)" false "$s"
  s="$(commit_from "$base" step-add edit "$ci" 's/(        run: echo test\n)/$1      - name: Lint\n        run: echo lint\n/')" || no "fixture step-add"
  X "a whole step added to an existing job" false "$s"
  s="$(commit_from "$base" comment edit "$ci" 's/# a comment line/# a reworded comment/')" || no "fixture comment"
  X "a comment-only edit" false "$s"
  s="$(commit_from "$base" job-env edit "$ci" 's/FOO: bar/FOO: baz/')" || no "fixture job-env"
  X "a job-level env edit" false "$s"
  s="$(commit_from "$base" readme edit README.md 's/readme/read me/')" || no "fixture readme"
  X "a file outside every set" false "$s"
  s="$(commit_from "$base" runs-on edit "$ci" 's/runs-on: ubuntu-latest/runs-on: [self-hosted, linux]/')" || no "fixture runs-on"
  X "a job's runs-on (runner label only)" false "$s"
  s="$(commit_from "$base" glob edit "$ci" 's/"src\/\*\*"/"lib\/**"/')" || no "fixture glob"
  X "a glob inside a trigger's paths: list" false "$s"
  s="$(commit_from "$base" maxpar edit "$ci" 's/(    strategy:\n)/$1      max-parallel: 2\n/')" || no "fixture maxpar"
  X "a strategy's max-parallel" false "$s"

  echo "== TRUE: a proof input changed =="
  s="$(commit_from "$base" suite edit scripts/required-checks.test.sh 's/suite/suite2/')" || no "fixture suite"
  X "scripts/required-checks.test.sh" true "$s"
  s="$(commit_from "$base" lib edit scripts/lib/check-runs.sh 's/lib/lib2/')" || no "fixture lib"
  X "scripts/lib/check-runs.sh" true "$s"
  s="$(commit_from "$base" arm sh -c 'echo arm >scripts/required-checks-test-loss.sh')" || no "fixture arm"
  X "a suite arm module (scripts/required-checks-test-loss.sh)" true "$s"
  s="$(commit_from "$base" harness sh -c 'echo harness >scripts/lib/harness.sh')" || no "fixture harness"
  X "scripts/lib/harness.sh (the suite's ok/bad/section and counters)" true "$s"
  s="$(commit_from "$base" allow sh -c 'echo x >.github/required-checks-growth.allow')" || no "fixture allow"
  X "a new .github/required-checks-growth.allow" true "$s"
  s="$(commit_from "$base" self sh -c 'cp .github/workflows/ci.yml .github/workflows/required-checks-drift.yml')" || no "fixture self0"
  local s2; s2="$(commit_from "$s" self-body edit .github/workflows/required-checks-drift.yml 's/make all/make some/')" || no "fixture self"
  X "a step-body edit of required-checks-drift.yml itself" true "$s2" "$s"

  echo "== TRUE: a workflow file was added or removed =="
  s="$(commit_from "$base" add sh -c 'printf "name: n\non: push\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: echo\n" >.github/workflows/new.yml')" || no "fixture add"
  X "a workflow added" true "$s"
  s="$(commit_from "$base" del git rm -q "$ci")" || no "fixture del"
  X "a workflow removed" true "$s"
  s="$(commit_from "$base" mv git mv "$ci" .github/workflows/ci2.yml)" || no "fixture mv"
  X "a workflow renamed (no rename detection: add + remove)" true "$s"

  echo "== TRUE: a job's id, name or shape changed =="
  s="$(commit_from "$base" job-name edit "$ci" 's/name: Test$/name: Tests/m')" || no "fixture job-name"
  X "a job name" true "$s"
  s="$(commit_from "$base" job-id edit "$ci" 's/^  test:$/  tests:/m')" || no "fixture job-id"
  X "a job id" true "$s"
  s="$(commit_from "$base" job-add sh -c 'printf "  lint:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n" >>.github/workflows/ci.yml')" || no "fixture job-add"
  X "a job added" true "$s"
  s="$(commit_from "$base" matrix edit "$ci" 's/macos-latest\]/macos-latest, windows-latest]/')" || no "fixture matrix"
  X "a matrix value (it renders into a name)" true "$s"
  s="$(commit_from "$base" if-cont edit "$ci" "s/refs\/heads\/main'/refs\/heads\/next'/")" || no "fixture if-cont"
  X "a continuation line of a multi-line job if:" true "$s"
  s="$(commit_from "$base" needs edit "$ci" 's/needs: build/needs: [build]/')" || no "fixture needs"
  X "a job's needs" true "$s"
  s="$(commit_from "$base" coe edit "$ci" 's/(  test:\n)/$1    continue-on-error: true\n/')" || no "fixture coe"
  X "a job's continue-on-error" true "$s"
  s="$(commit_from "$base" paths edit "$ci" 's/    paths:\n      - "src\/\*\*"\n//')" || no "fixture paths"
  X "a trigger's paths: key removed" true "$s"
  s="$(commit_from "$base" trigger edit "$ci" 's/(\non:\n)/$1  pull_request:\n/')" || no "fixture trigger"
  X "a trigger added (pull_request)" true "$s"
  s="$(commit_from "$base" branches edit "$ci" 's/branches: \[main\]/branches: [main, next]/')" || no "fixture branches"
  X "a trigger's branches: value" true "$s"
  s="$(commit_from "$base" wf-name edit "$ci" 's/^name: ci$/name: CI/m')" || no "fixture wf-name"
  X "the workflow's name" true "$s"

  echo "== TRUE: anything unreadable =="
  run_in "$r" expect "schedule" true -- schedule "$base" HEAD
  run_in "$r" expect "workflow_dispatch" true -- workflow_dispatch "$base" HEAD
  run_in "$r" expect "no event at all" true --
  run_in "$r" expect "an empty before" true -- push "" HEAD
  run_in "$r" expect "an all-zero before (a new branch)" true -- push "$ZERO" HEAD
  run_in "$r" expect "a before nobody has (git fetch fails)" true -- push 1234567890abcdef1234567890abcdef12345678 HEAD
  run_in "$r" expect "an after that does not resolve" true -- push "$base" no-such-ref
  run_in "$r" expect "an empty diff (before = after)" true -- push "$base" "$base"
  run_in "$tmp/home" expect "outside any git checkout" true -- push "$base" HEAD
  s="$(commit_from "$base" step-body2 edit "$ci" 's/echo compile/echo compiled/')" || no "fixture step-body2"
  # a corrupt object store: the diff itself fails, which must read TRUE
  cp -R "$r" "$tmp/broken"
  local obj; obj="$(git -C "$tmp/broken" rev-parse "$s:$ci")"
  rm -f "$tmp/broken/.git/objects/${obj:0:2}/${obj:2}"
  run_in "$tmp/broken" expect "a git error mid-way (a blob is missing)" true -- push "$base" "$s"
  # the fetch path: a depth-1 clone holds only the head, and BEFORE comes from origin
  git clone -q --depth=1 --no-local "file://$r" "$tmp/shallow" 2>/dev/null && git -C "$tmp/shallow" fetch -q --depth=1 origin "$s" 2>/dev/null \
    && git -C "$tmp/shallow" checkout -q --detach "$s" \
    && ! git -C "$tmp/shallow" cat-file -e "${base}^{commit}" 2>/dev/null \
    && ok "the shallow clone lacks BEFORE (precondition)" || no "could not build the shallow-clone fixture"
  run_in "$tmp/shallow" expect "BEFORE fetched from origin, then a step-body diff" false -- push "$base" HEAD

  echo "== MUTATION: each TRUE arm is what makes its fixture TRUE =="
  # Disarm one arm in a copy and watch its fixture flip to false. A TRUE that
  # survives its own arm being cut came from somewhere else, and the arm is dead.
  local m="$tmp/mutant.sh"
  mutant() { # PERL-EXPR — copy this script with one arm cut; the cut MUST land
    cp "$self" "$m" && perl -0pi -e "$1" "$m" && ! cmp -s "$self" "$m"
  }
  mutant 's/\[ "\$a" = "\$b" \] \|\| emit true/true || emit true/' || no "could not plant the shape mutant"
  s="$(commit_from "$base" job-name2 edit "$ci" 's/name: Test$/name: Testing/m')"
  run_in "$r" expect "shape compare cut: a job rename now reads" false "$m" -- push "$base" "$s"
  run_in "$r" expect "same job rename, real script" true -- push "$base" "$s"
  mutant 's/if grep -qE "\$PROOF_INPUTS" <<<"\$files"; then/if false; then/' || no "could not plant the proof-input mutant"
  s="$(commit_from "$base" suite2 edit scripts/required-checks.test.sh 's/suite/suite3/')"
  run_in "$r" expect "proof-input arm cut: a suite edit now reads" false "$m" -- push "$base" "$s"
  mutant 's/\[ -z "\$status" \] \|\| emit true "a workflow file was added/true || emit true "a workflow file was added/' || no "could not plant the add/remove mutant"
  s="$(commit_from "$base" del2 git rm -q "$ci")"
  run_in "$r" expect "add/remove arm cut: a removed workflow now reads" false "$m" -- push "$base" "$s"

  echo "== THE REAL TREE: the projection on the workflows this repo ships =="
  local root; root="$(cd "$(dirname "$self")/.." && pwd)"
  if [ -d "$root/.github/workflows" ] && [ -f "$root/.github/workflows/pr-meta.yml" ]; then
    local t="$tmp/real"
    mkdir -p "$t/.github" && cp -R "$root/.github/workflows" "$t/.github/workflows"
    git -C "$t" init -q && git -C "$t" add -A && git -C "$t" commit -qm real
    local rb; rb="$(git -C "$t" rev-parse HEAD)"
    local n_proj=0 wf
    for wf in "$t"/.github/workflows/*.y*ml; do
      grep -q '^jobs:' "$wf" || continue
      [ "$(awk "$SHAPE_AWK" "$wf" | grep -cE '^  [A-Za-z0-9_-]+:')" -gt 0 ] && n_proj=$((n_proj + 1))
    done
    [ "$n_proj" -ge 20 ] && ok "every real workflow projects its job ids ($n_proj files)" || no "only $n_proj real workflow(s) project a job id — the projection reads nothing"
    # The plants anchor on shapes every workflow has (`jobs:`, a `run: |`
    # block, a job's `name:`), not on pr-meta.yml's own text, so an edit to
    # pr-meta.yml cannot strand them. Each plant must LAND (edit() checks).
    local real_wf="$t/.github/workflows/pr-meta.yml"
    git -C "$t" checkout -q --detach "$rb"
    edit "$real_wf" 's/\njobs:\n/\njobs:\n  zz-planted:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo planted\n/' && git -C "$t" commit -qam plant-job \
      || no "could not plant a job into the real pr-meta.yml"
    run_in "$t" expect "REAL pr-meta.yml with a job planted (the census lesson, #17079/#17081)" true -- push "$rb" HEAD
    git -C "$t" checkout -q --detach "$rb"
    edit "$real_wf" 's/(\n( +)run: \|\n)/$1$2  true # planted\n/' && git -C "$t" commit -qam body \
      || no "could not plant the real step-body edit"
    run_in "$t" expect "REAL pr-meta.yml, one step body edited" false -- push "$rb" HEAD
    git -C "$t" checkout -q --detach "$rb"
    edit "$real_wf" 's/(\njobs:\n(?:.*\n)*?    name: )([^\n]+)/$1$2 (renamed)/' && git -C "$t" commit -qam rename \
      || no "could not plant the real job rename"
    run_in "$t" expect "REAL pr-meta.yml, its job renamed" true -- push "$rb" HEAD
  else
    no "the real workflow tree is not beside this script — the real-tree arms cannot run (never a skip)"
  fi

  echo
  if [ "$pass" -lt "$n_floor" ]; then
    echo "required-checks-proof-dispatch selftest: FAILED — only $pass arm(s) passed, floor $n_floor (a selftest that checks nothing fails)"
    exit 1
  fi
  if [ "$fail" -ne 0 ]; then
    echo "required-checks-proof-dispatch selftest: FAILED — $fail of $((pass + fail)) arm(s)"
    exit 1
  fi
  echo "required-checks-proof-dispatch selftest: OK — $pass arm(s) passed, 0 failed"
  exit 0
}

case "${1:-}" in
  --selftest) selftest ;;
  -h | --help) sed -n '2,3p' "$0"; exit 0 ;;
  *) decide "${1:-}" "${2:-}" "${3:-HEAD}" ;;
esac
