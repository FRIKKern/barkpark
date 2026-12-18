#!/usr/bin/env bash
# pr-preflight.test.sh — proves scripts/pr-preflight.sh goes red, goes green,
# never passes a gate it could not run, and routes each diff to the right gates.
#
# Every arm runs in a throwaway git repo under a temp dir (PR_PREFLIGHT_ROOT).
# The repo's own gate scripts are replaced there by stubs that exit 0, so what
# is under test is the preflight's routing, its inline checks and its exit
# contract, not the gates themselves. Nothing in the real tree is touched.
#
#   1  .github/README.md added            red (1) -> removed  green (0)
#   2  js/packages/** without a changeset red (1) -> with one green (0)
#   3  api/lib CastError + 500             red (1) -> reworded green (0)
#   4  pr-required.sh mirror drift         red (1) -> identical green (0)
#   5  Z8: a reached gate whose tool is missing is MISSING_DEP and exit 2,
#      never 0; a FAIL beside it still wins with exit 1
#   6  --plan routing: each diff shape selects exactly its gates
#   7  CLI edges: --help, bad argument, empty diff, unresolvable base,
#      a directory as --files-from
#   8  review P2s: a `#` or a git-quoted name keeps its violation; a gate that
#      exits 0 saying SKIPPED is reported as skipped, not passed
#
# PR_PREFLIGHT_SHELL picks the shell the preflight runs under (default: the
# shell running this file), so `/bin/bash scripts/pr-preflight.test.sh` proves
# both on macOS bash 3.2.
#
# Usage: scripts/pr-preflight.test.sh
set -uo pipefail

# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir pr-preflight-test

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PF="$HERE/pr-preflight.sh"
PF_SH="${PR_PREFLIGHT_SHELL:-$BASH}"
REAL_PY="$(command -v python3 || true)"

say "pr-preflight.test.sh under $PF_SH (bash $BASH_VERSION)"
[ -f "$PF" ] || die "missing $PF"

ALWAYS="doc-budgets file-size-ratchet frontpage-readme-guard lineref-sweep new-lineref-check"

g() {
  git -c user.name=fixture -c user.email=fixture@example.invalid \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null -c init.defaultBranch=main "$@"
}

stub_sh() { mkdir -p "$(dirname "$1")"; printf '#!/usr/bin/env bash\nexit 0\n' >"$1"; chmod +x "$1"; }

# new_repo DIR — a repo whose every gate script is a passing stub, committed
# and tagged `base`.
new_repo() {
  local d="$1" s
  mkdir -p "$d"
  ( cd "$d" || exit 1
    g init -q .
    mkdir -p scripts tooling/doc-truth .claude/skills/orchestrate-tasks/helpers docs
    printf 'import sys\nsys.exit(0)\n' >scripts/file-size-ratchet.py
    printf 'process.exit(0);\n' >tooling/doc-truth/lineref-sweep.mjs
    printf 'process.exit(0);\n' >scripts/check-vendor-freshness.mjs
    for s in new-lineref-check check-doc-budgets unreachable-assert-message-check \
             roster-drift-check selftest-wiring-census workflow-owner-check \
             toolchain-drift-check shell-harnesses-dispatch.test fold-coverage-proof \
             elixir-path-escape-check; do
      stub_sh "scripts/$s.sh"
    done
    printf '#!/usr/bin/env bash\necho mirror v1\n' >scripts/pr-required.sh
    cp scripts/pr-required.sh .claude/skills/orchestrate-tasks/helpers/pr-required.sh
    printf '# docs\n' >docs/README.md
    printf 'base\n' >docs/note.md
    g add -A && g commit -qm base && g tag base
  ) || die "could not build fixture repo $d"
}

# commit_all DIR MSG
commit_all() { ( cd "$1" && g add -A && g commit -qm "$2" ) >/dev/null 2>&1; }

# pf DIR ARGS... — run the preflight against DIR; sets RC, OUT (stdout+stderr).
pf() {
  local d="$1"; shift
  OUT="$(cd "$d" && PR_PREFLIGHT_ROOT="$d" "$PF_SH" "$PF" "$@" 2>&1)"
  RC=$?
}

expect_rc() {  # expect_rc LABEL WANT
  if [ "$RC" -eq "$2" ]; then ok "$1 (rc $RC)"
  else bad "$1: want rc $2, got $RC"; printf '%s\n' "$OUT" | sed 's/^/      /' >&2; fi
}

expect_out() {  # expect_out LABEL FIXED-STRING
  if grep -qF -- "$2" <<<"$OUT"; then ok "$1"
  else bad "$1: output lacks [$2]"; printf '%s\n' "$OUT" | sed 's/^/      /' >&2; fi
}

expect_no_out() {
  if grep -qF -- "$2" <<<"$OUT"; then
    bad "$1: output has [$2]"; printf '%s\n' "$OUT" | sed 's/^/      /' >&2
  else ok "$1"; fi
}

bump_docs() { printf '%s\n' "$2" >>"$1/docs/note.md"; }

# ─────────────────────────────────────────────────────────────────────────────
section "1. front-page README guard (#36906)"
R="$TMP/r1"; new_repo "$R"
mkdir -p "$R/.github"; printf 'shadow\n' >"$R/.github/README.md"; bump_docs "$R" 1
commit_all "$R" "add .github/README.md"
pf "$R" --base base
expect_rc  "1.1 .github/README.md added -> red" 1
expect_out "1.2 the failing gate is named" "FAIL frontpage-readme-guard"
expect_out "1.3 the path is named" "ADDED .github/README.md"
( cd "$R" && g rm -q .github/README.md && bump_docs "$R" 2 ) && commit_all "$R" "remove it"
pf "$R" --base base
expect_rc  "1.4 removed -> green" 0
expect_out "1.5 the guard ran and passed" "ok   frontpage-readme-guard"
printf 'edited\n' >>"$R/docs/README.md"; commit_all "$R" "edit existing docs/README.md"
pf "$R" --base base
expect_rc  "1.6 editing a docs/README.md that the base already had is not an add" 0
printf 'x\n' >"$R/docs/README-extra.md"; commit_all "$R" "add docs/README-extra.md"
pf "$R" --base base
expect_rc  "1.7 a new docs/README* is red too" 1

# ─────────────────────────────────────────────────────────────────────────────
section "2. js changeset rule (#36901)"
R="$TMP/r2"; new_repo "$R"
mkdir -p "$R/js/packages/foo" "$R/js/.changeset"
printf 'export const a = 1;\n' >"$R/js/packages/foo/index.ts"
printf '# changesets\n' >"$R/js/.changeset/README.md"
commit_all "$R" "foo without changeset"
pf "$R" --base base
expect_rc  "2.1 js/packages/foo/index.ts with no changeset -> red" 1
expect_out "2.2 the failing gate is named" "FAIL changeset-required"
printf -- '---\n"@barkpark/foo": patch\n---\n\nfoo\n' >"$R/js/.changeset/foo.md"
commit_all "$R" "add changeset"
pf "$R" --base base
expect_rc  "2.3 with js/.changeset/foo.md -> green" 0
expect_out "2.4 the changeset is named" "ok   changeset-required"

# ─────────────────────────────────────────────────────────────────────────────
section "3. CastError status contract (#37050)"
R="$TMP/r3"; new_repo "$R"
mkdir -p "$R/api/lib/barkpark"
cat >"$R/api/lib/barkpark/thing.ex" <<'EOF'
defmodule Barkpark.Thing do
  # A non-UUID id would raise Ecto.CastError -> 500 here.
  def get(id), do: id
end
EOF
commit_all "$R" "folklore comment"
pf "$R" --base base
expect_rc  "3.1 CastError + 500 with no justifier -> red" 1
expect_out "3.2 the offending line is cited" "api/lib/barkpark/thing.ex:2:"
sed 's/-> 500 here\./-> 400 here (phoenix_ecto)./' "$R/api/lib/barkpark/thing.ex" >"$TMP/t.ex"
mv "$TMP/t.ex" "$R/api/lib/barkpark/thing.ex"
printf '  # CastError is 400; the 500 is Plug fallback for FunctionClauseError.\n' >>"$R/api/lib/barkpark/thing.ex"
commit_all "$R" "reworded"
pf "$R" --base base
expect_rc  "3.3 reworded (and a justified 500 line) -> green" 0
expect_out "3.4 the contract gate ran" "ok   casterror-status-contract"

# ─────────────────────────────────────────────────────────────────────────────
section "4. pr-required.sh mirror parity"
R="$TMP/r4"; new_repo "$R"
printf 'echo v2\n' >>"$R/scripts/pr-required.sh"
commit_all "$R" "drift"
pf "$R" --base base
expect_rc  "4.1 scripts/pr-required.sh edited alone -> red" 1
expect_out "4.2 the failing gate is named" "FAIL pr-required-mirror"
cp "$R/scripts/pr-required.sh" "$R/.claude/skills/orchestrate-tasks/helpers/pr-required.sh"
commit_all "$R" "mirror"
pf "$R" --base base
expect_rc  "4.3 byte-identical -> green" 0
expect_out "4.4 the mirror gate ran" "ok   pr-required-mirror"

# ─────────────────────────────────────────────────────────────────────────────
section "5. Z8: a missing tool is MISSING_DEP and never exit 0"
[ -n "$REAL_PY" ] || die "python3 is needed to build the PyYAML stub"
STUB="$TMP/stubbin"; mkdir -p "$STUB"
# python3 that runs everything except `import yaml`.
cat >"$STUB/python3" <<EOF
#!/bin/sh
case "\$*" in *"import yaml"*) echo "ModuleNotFoundError: No module named 'yaml'" >&2; exit 1 ;; esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$STUB/python3"
R="$TMP/r5"; new_repo "$R"
mkdir -p "$R/.github/workflows"; printf 'name: shell harnesses\n' >"$R/.github/workflows/shell-harnesses.yml"
commit_all "$R" "touch shell-harnesses.yml"
OUT="$(cd "$R" && PATH="$STUB:$PATH" PR_PREFLIGHT_ROOT="$R" "$PF_SH" "$PF" --base base 2>&1)"; RC=$?
expect_rc  "5.1 PyYAML missing on a shell-harnesses.yml diff -> exit 2" 2
expect_out "5.2 named on the dispatch gate" "MISSING_DEP (PyYAML) shell-harnesses-dispatch"
expect_out "5.3 named on the fold proof" "MISSING_DEP (PyYAML) fold-coverage-proof"
expect_out "5.4 the summary counts them" "0 failed, 2 missing_dep"
expect_no_out "5.5 neither is printed as ok" "ok   shell-harnesses-dispatch"
# The same stub with PyYAML importable must go green: the 2 is about the dep.
cat >"$STUB/python3" <<EOF
#!/bin/sh
case "\$*" in *"import yaml"*) exit 0 ;; esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$STUB/python3"
OUT="$(cd "$R" && PATH="$STUB:$PATH" PR_PREFLIGHT_ROOT="$R" "$PF_SH" "$PF" --base base 2>&1)"; RC=$?
expect_rc  "5.6 control: with PyYAML importable the same diff is green" 0
# A FAIL next to a MISSING_DEP: FAIL wins, exit 1.
mkdir -p "$R/.github"; printf 'x\n' >"$R/.github/README.md"; commit_all "$R" "add README too"
cat >"$STUB/python3" <<EOF
#!/bin/sh
case "\$*" in *"import yaml"*) exit 1 ;; esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$STUB/python3"
OUT="$(cd "$R" && PATH="$STUB:$PATH" PR_PREFLIGHT_ROOT="$R" "$PF_SH" "$PF" --base base 2>&1)"; RC=$?
expect_rc  "5.7 a FAIL beside a MISSING_DEP exits 1" 1
expect_out "5.8 both are counted" "1 failed, 2 missing_dep"
# node missing: the always-on lineref sweep cannot run -> exit 2.
R="$TMP/r5b"; new_repo "$R"; bump_docs "$R" 1; commit_all "$R" "docs"
NONODE="$TMP/nonode"; mkdir -p "$NONODE"
for t in git bash sh python3 sed grep sort tr wc cat mktemp rm dirname tail cmp env uname; do
  p="$(command -v "$t" 2>/dev/null)" && [ -n "$p" ] && ln -s "$p" "$NONODE/$t"
done
OUT="$(cd "$R" && PATH="$NONODE" PR_PREFLIGHT_ROOT="$R" "$PF_SH" "$PF" --base base 2>&1)"; RC=$?
# Case labels stay off lines naming a tool: toolchain-drift-check reads a
# label like 5.9 next to a tool name as that tool's version.
expect_rc  "5.9 JS runtime missing on a docs-only diff -> exit 2" 2
want="MISSING_DEP (node) lineref-sweep"
expect_out "5.10 named on lineref-sweep" "$want"

# ─────────────────────────────────────────────────────────────────────────────
section "6. --plan routing"
R="$TMP/r6"; new_repo "$R"

# plan_is LABEL "path ..." "expected diff-reached gates (always-on are added)"
plan_is() {
  local label="$1" paths="$2" want="$3" got wantsorted p
  : >"$TMP/paths"
  for p in $paths; do printf '%s\n' "$p" >>"$TMP/paths"; done
  pf "$R" --plan --files-from "$TMP/paths"
  if [ "$RC" -ne 0 ]; then bad "$label: --plan exited $RC"; return; fi
  got="$(printf '%s\n' "$OUT" | awk '$1 == "run" { print $2 }' | LC_ALL=C sort | tr '\n' ' ')"
  wantsorted="$(printf '%s\n' $ALWAYS $want | LC_ALL=C sort | tr '\n' ' ')"
  if [ "$got" = "$wantsorted" ]; then ok "$label -> ${want:-always-on only}"
  else bad "$label: want [$wantsorted] got [$got]"; fi
}

plan_is "6.1 api/test" "api/test/barkpark/foo_test.exs" \
  "unreachable-assert-message elixir-path-escape"
plan_is "6.2 api/lib controllers" "api/lib/barkpark_web/controllers/foo_controller.ex" \
  "exclusion-anchors-fresh casterror-status-contract elixir-path-escape"
plan_is "6.3 api/priv/plugins" "api/priv/plugins/foo/manifest.json" \
  "roster-drift elixir-path-escape"
plan_is "6.4 api/CLAUDE.md" "api/CLAUDE.md" \
  "roster-drift elixir-path-escape"
plan_is "6.5 scripts/desk-rig-local" "scripts/desk-rig-local/seed.exs" \
  "elixir-path-escape selftest-wiring-census"
plan_is "6.6 js/packages (not vendored)" "js/packages/foo/index.ts" \
  "changeset-required"
plan_is "6.7 js/packages/core (vendored)" "js/packages/core/src/index.ts" \
  "changeset-required vendor-freshness"
plan_is "6.8 docs only" "docs/guide.md README.md" ""
plan_is "6.9 shell-harnesses.yml" ".github/workflows/shell-harnesses.yml" \
  "selftest-wiring-census workflow-owner toolchain-drift shell-harnesses-dispatch fold-coverage-proof"
plan_is "6.10 toolchain-owners.tsv" "scripts/toolchain-owners.tsv" \
  "selftest-wiring-census workflow-owner toolchain-drift"
plan_is "6.11 pr-required mirror" ".claude/skills/orchestrate-tasks/helpers/pr-required.sh" \
  "pr-required-mirror"
plan_is "6.12 templates + paper-surface" "templates/blog/app/page.tsx api/assets/paper-surface/paper-surface.css" \
  "vendor-freshness elixir-path-escape"
plan_is "6.13 scripts/ prefix glob (test-partition script)" \
  "scripts/elixir-test-partition.sh" \
  "elixir-path-escape selftest-wiring-census"
plan_is "6.14 non-.ex api/lib file" "api/lib/barkpark/thing.exs" \
  "elixir-path-escape"
pf "$R" --plan --files-from "$TMP/paths"
expect_out "6.15 --plan says it ran nothing" "plan only, exit 0"
expect_no_out "6.16 --plan prints no summary verdict" "missing_dep"

# ─────────────────────────────────────────────────────────────────────────────
section "7. CLI edges"
pf "$R" --help
expect_rc  "7.1 --help" 0
expect_out "7.2 --help shows usage" "--files-from FILE"
pf "$R" --bogus
expect_rc  "7.3 an unknown argument refuses" 2
pf "$R" --base base
expect_rc  "7.4 empty diff is green" 0
expect_out "7.5 and says so" "empty diff"
pf "$R" --base no-such-ref
expect_rc  "7.6 an unresolvable base refuses with 2, not 0" 2
printf 'dirty\n' >>"$R/docs/note.md"
pf "$R" --base base
expect_rc  "7.7 uncommitted work is not in the default diff" 0
pf "$R" --base base --include-dirty
expect_out "7.8 --include-dirty sees it" "1 changed path(s)"
printf 'x\n' >"$R/docs/untracked.md"
pf "$R" --base base --include-dirty --plan
expect_out "7.9 --include-dirty sees untracked paths" "2 changed path(s)"
mkdir -p "$TMP/a-dir"
pf "$R" --base base --files-from "$TMP/a-dir"
expect_rc  "7.10 a directory as --files-from refuses with 2, not an empty green" 2
expect_out "7.11 and says why" "is not a regular readable file"
pf "$R" --base base --files-from ""
expect_rc  "7.14 an empty --files-from value refuses with 2, not a fallback diff" 2
pf "$R" --base base --files-from=
expect_rc  "7.15 an empty --files-from= refuses with 2 too" 2
printf 'docs/guide.md\n' >"$TMP/stdin-paths"
OUT="$(cd "$R" && PR_PREFLIGHT_ROOT="$R" "$PF_SH" "$PF" --plan --files-from - <"$TMP/stdin-paths" 2>&1)"; RC=$?
expect_rc  "7.12 --files-from - reads stdin" 0
expect_out "7.13 and counts its path" "1 changed path(s)"

# ─────────────────────────────────────────────────────────────────────────────
section "8. filenames are data; SKIPPED is not a pass"
R="$TMP/r8"; new_repo "$R"
mkdir -p "$R/api/lib/barkpark"
printf 'defmodule A do\n  # Ecto.CastError -> 500 here.\nend\n' >"$R/api/lib/barkpark/a#b.ex"
commit_all "$R" "hash in a name"
pf "$R" --base base
expect_rc  "8.1 a # in an api/lib name still reds" 1
expect_out "8.2 its line is cited under its real name" "api/lib/barkpark/a#b.ex:2:"
R="$TMP/r8b"; new_repo "$R"
mkdir -p "$R/api/lib/barkpark"
printf 'defmodule Q do\n  # Ecto.CastError -> 500 here.\nend\n' >"$R/api/lib/barkpark/q\"x.ex"
commit_all "$R" "quote in a name"
pf "$R" --base base
expect_rc  "8.3 a name git would quote still routes and reds" 1
expect_out "8.4 cited unquoted" 'api/lib/barkpark/q"x.ex:2:'
R="$TMP/r8c"; new_repo "$R"
printf '#!/usr/bin/env bash\necho "new-lineref-check: SKIPPED — HEAD is the merge base"\nexit 0\n' \
  >"$R/scripts/new-lineref-check.sh"
commit_all "$R" "a gate that skips"
bump_docs "$R" 1; commit_all "$R" "docs"
pf "$R" --base base
expect_rc  "8.5 a SKIPPED gate does not change the exit code" 0
expect_out "8.6 it is reported as SKIPPED" "SKIPPED new-lineref-check"
expect_no_out "8.7 and never as ok" "ok   new-lineref-check"
expect_out "8.8 the summary counts it apart from passed" "0 missing_dep, 1 skipped"

harness_finish "pr-preflight.test.sh"
