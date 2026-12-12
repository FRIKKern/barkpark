#!/usr/bin/env bash
# self-host-guide-link.test.sh: the README's "Self-host guide" link opens a
# generic guide, not one customer's Azure setup (plan v2 step 1.6a).
#
# It follows the link the README gives the text "Self-host guide", and checks:
#   1. the target file exists;
#   2. it contains neither "Pensum" nor "Entra" (any case, whole word);
#   3. it links to the Azure guide, docs/setup/SELF-HOST.md, which keeps the
#      Azure and Microsoft sign-in steps;
#   4. negative control: the same word check fails on the Azure guide, so a
#      check that can never fail does not pass for one that works.
#
# Run by scripts/compose-smoke.sh blessing-grep, so it runs wherever the
# self-host surface's word checks run. Exit 0 pass, 1 fail.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
fails=0
ok()   { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; fails=$((fails + 1)); }

banned_words() { grep -niwE 'pensum|entra' "$1"; }

# The README link: [Self-host guide](<path>), first occurrence.
link="$(grep -oE '\[Self-host guide\]\([^)#]+' README.md | head -n 1 | sed 's/^\[Self-host guide\](//')"
if [ -z "$link" ]; then
  fail "README.md has no [Self-host guide](...) link"
  exit 1
fi
ok "README's Self-host guide link: $link"

if [ ! -f "$link" ]; then
  fail "the link target $link does not exist"
  exit 1
fi
ok "$link exists"

if hits="$(banned_words "$link")"; then
  fail "$link names a customer or an identity provider (Pensum/Entra):"
  printf '%s\n' "$hits" >&2
else
  ok "$link contains neither Pensum nor Entra"
fi

azure="docs/setup/SELF-HOST.md"
if grep -qE '\]\((\./)?SELF-HOST\.md(#[^)]*)?\)' "$link"; then
  ok "$link links to the Azure guide ($azure)"
else
  fail "$link does not link to the Azure guide ($azure)"
fi

if [ "$link" = "$azure" ]; then
  fail "the README links the Azure guide itself"
elif banned_words "$azure" >/dev/null; then
  ok "negative control: the word check catches $azure"
else
  fail "negative control: the word check found nothing in $azure, so it cannot be trusted"
fi

if [ "$fails" -ne 0 ]; then
  echo "self-host-guide-link: $fails failure(s)" >&2
  exit 1
fi
echo "self-host-guide-link: PASS"
