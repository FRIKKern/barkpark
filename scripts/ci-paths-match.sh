#!/usr/bin/env bash
# ci-paths-match.sh LIST — does any path on stdin match a glob in LIST?
#
# LIST is one of .github/ci-paths/*.txt: one glob per line, `#` lines and blank
# lines ignored, no `!` patterns (refused). Prints `true` or `false` and exits 0;
# exits 2 on a refusal (absent/empty list, a `!` pattern, an empty pattern).
#
# THE MATCHER IS go-tests' g2e awk, VERBATIM (it lived in go-tests.yml's
# dispatcher until the fold, PR F; Go gate's dispatcher in advisory-gates.yml
# still carries its own inline copy, and scripts/fold-coverage-proof.sh fails
# when the two function bodies differ by one byte). One matcher, not two.
#
# Known gap, inherited, stated: g2e escapes `[` and `]`, GitHub's filter reads
# them as a character class. A glob with brackets matches only itself here,
# which can only ADD a run when a literal path equals it, never drop one that
# GitHub's filter would have run on a literal path.
set -euo pipefail
list="${1:?usage: ci-paths-match.sh LIST < changed-paths}"
[ -s "$list" ] || { echo "ci-paths-match: list '$list' is absent or empty — refusing" >&2; exit 2; }
globs="$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$list" | grep -v -e '^#' -e '^$' || true)"
[ -n "$globs" ] || { echo "ci-paths-match: list '$list' holds no glob — refusing" >&2; exit 2; }
if grep -q '^!' <<<"$globs"; then
  echo "ci-paths-match: list '$list' holds a '!' pattern; this matcher has no negation — refusing" >&2
  exit 2
fi
changed="$(cat)"
          ere="$(printf '%s\n' "$globs" | awk '
            function g2e(p,   rx, i, c, n) {
              rx = ""; i = 1; n = length(p)
              while (i <= n) {
                c = substr(p, i, 1)
                if (c == "*") {
                  if (substr(p, i, 3) == "**/") { rx = rx "(.*/)?"; i = i + 3; continue }
                  if (substr(p, i, 2) == "**")  { rx = rx ".*";     i = i + 2; continue }
                  rx = rx "[^/]*"; i = i + 1; continue
                }
                if (c == "?") { rx = rx "[^/]" }
                else if (index(".+()[]{}^$|\\", c) > 0) { rx = rx "\\" c }
                else { rx = rx c }
                i = i + 1
              }
              return "^" rx "$"
            }
            NF { if (out != "") out = out "|"; out = out g2e($0) }
            END { print out }
          ')"
[ -n "$ere" ] || { echo "ci-paths-match: empty pattern — refusing (an empty ERE matches everything)" >&2; exit 2; }
if [ -n "$changed" ] && grep -Eq -- "$ere" <<<"$changed"; then echo true; else echo false; fi
