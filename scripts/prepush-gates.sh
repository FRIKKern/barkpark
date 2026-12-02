#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Barkpark contributors
#
# prepush-gates.sh — the repo-wide gates a feature PR trips without knowing
# they exist. Run it before every push:  make prepush
#
# Why: pilot builders' PRs were released 5-10 times each on 2026-12-02 for
# reds their own tests could never show — a doc over its `budget:` header, a
# docs/*.md edit with a stale .demo-content/repo-papers snapshot, router.ex
# growing past its file-size row, a js/packages/core change without a vendor
# re-cut. Each of those CI steps takes 3-8 minutes to red; together they take
# well under a minute here, with no mix, no pnpm install, no database.
#
# Each gate prints only its failing lines, then ONE line saying the fix, then
# the CI check it mirrors. Exit 0 = all green, 1 = a gate red, 2 = cannot run.
#
# bash 3.2 compatible (stock macOS).
#
#   bash scripts/prepush-gates.sh            # every gate, against origin/main
#   PREPUSH_BASE=upstream/main bash scripts/prepush-gates.sh
set -u

root=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "prepush-gates: not inside a git checkout" >&2; exit 2; }
cd "$root" || exit 2

base_ref=${PREPUSH_BASE:-origin/main}
base=$(git merge-base "$base_ref" HEAD 2>/dev/null) || {
  echo "prepush-gates: no merge-base with $base_ref. Fix: git fetch origin main" >&2
  exit 2; }

for tool in node python3; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "prepush-gates: '$tool' is not on PATH; the gates need it" >&2; exit 2; }
done

red=0
red_names=""

# gate NAME CI_CHECK FIX -- command...
gate() {
  name=$1; ci=$2; fix=$3; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    printf 'ok    %s\n' "$name"
    return 0
  fi
  red=$((red + 1)); red_names="$red_names $name"
  printf '\nFAIL  %s  (exit %s)\n' "$name" "$rc"
  # The gates print every passing row too; show what failed, not 300 "ok:" lines.
  printf '%s\n' "$out" \
    | grep -v -E '^[[:space:]]*(ok|ok:|note:|PASS|✓)[[:space:]]' \
    | grep -v -E '^[[:space:]]*$' \
    | tail -n 40 | sed 's/^/      /'
  printf '  FIX: %s\n' "$fix"
  printf '  CI:  %s\n\n' "$ci"
}

gate doc-budgets \
  "Doc budgets + anchors (step: Doc byte budgets)" \
  "the doc named above is over the budget its own header declares. Move the new text to the owning contract or runbook, or cut it. Never raise the cap or the header." \
  -- bash scripts/check-doc-budgets.sh

gate doc-anchors \
  "Doc budgets + anchors (step: Doc anchors + headers)" \
  "fix the link, anchor or doc-tier header named above. If you renamed a heading, update every link to it; a new docs/*.md needs a doc-tier header on line 1." \
  -- bash scripts/docs-anchors-check.sh

gate repo-papers \
  "Doc budgets + anchors (step: repo-papers snapshot freshness)" \
  "you edited a docs/*.md that has a hand-kept snapshot. Edit .demo-content/repo-papers/<paper>.json (the paper id is named above) so its headings and code spans match the doc. There is no regenerate flag." \
  -- node scripts/repo-papers-freshness.mjs

gate file-size \
  "Elixir path-escape ratchet (step: file-size-ratchet), which reds Elixir gate" \
  "put the new code in a new file. If it must live in a giant file (a route line in router.ex), raise that file's row in scripts/.file-size-baseline by exactly the growth and say why in the PR body." \
  -- python3 scripts/file-size-ratchet.py --base "$base"

gate vendor-freshness \
  "Vendored SDK freshness, and Elixir path-escape ratchet, which reds Elixir gate" \
  "js/packages/core or react changed, so the starter templates' vendored tarball is stale. Run: bash scripts/recut-vendor-tarballs.sh  and commit what it changes." \
  -- node scripts/check-vendor-freshness.mjs

if [ "$red" -eq 0 ]; then
  echo "prepush-gates: all green (base $(git rev-parse --short "$base"))"
  exit 0
fi
echo "prepush-gates: $red gate(s) red:$red_names. Fix them before you push; CI reds on the same lines."
exit 1
