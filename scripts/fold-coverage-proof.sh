#!/usr/bin/env bash
# fold-coverage-proof.sh [--selftest] — PR F's coverage proof.
#
# compose-smoke.yml, go-tests.yml, doc-gates.yml, deploy-harnesses.yml and
# pipefail-sigpipe-scan.yml folded into .github/workflows/lane-gates.yml
# (two lanes). This proves nothing was lost on the way:
#   * every surviving (workflow, job, step) of the five pre-fold files is in the host, in
#     order, with run/uses/with/if/env/shell/working-directory/
#     continue-on-error/timeout-minutes unchanged; the only differences are the
#     printed allowances (lane needs, `!cancelled() && <part flag> && (old if)`,
#     the two reporter rewrites, four new timeouts, self-path literals,
#     Go's dispatcher rewrite pinned by sha256 both ends, and the pinned
#     Scaffy retirement in Doc, including the breaker map);
#   * each .github/ci-paths/<part>.txt is set-equal to the old on.push.paths
#     (self-paths renamed, retired Scaffy paths removed), and the old PR list equalled the push list;
#   * the host has no schedule/dispatch; the two cron-only files keep exactly
#     their crons and workflow_dispatch, and their step bodies equal the host's;
#   * pipefail's cron file carries one reporter job with no host copy (its
#     old push arm was its scheduled red's reader), pinned by CRON_REPORTERS;
#   * the matcher in scripts/ci-paths-match.sh is byte-identical to the g2e awk
#     inside Go gate's dispatcher (one matcher, not two);
#   * PR S: elixir.yml's Test shards wait for the path-escape ratchet unless
#     ELIXIR_WAITS_FOR_RATCHET is the literal `false`. fold-coverage-proof-switch.py
#     runs the switch for every value, evaluates every `if:`, and executes the
#     Elixir gate's Decide step: each ratchet step runs once, the shards are
#     never skipped by a red ratchet, and the gate is never skipped or pending.
#
# The pre-fold files are read from git by BLOB sha (content-addressed: they
# stay readable from any history that holds the pre-fold tree, whatever the
# merge strategy). FOLD_OLD_DIR=<dir> reads them from a directory instead.
#
# --selftest (Z8): the proof must pass on the live tree AND go red on each
# mutation below; a mutation it does not catch is a FAIL of the selftest.
#
# Exit: 0 green, 1 a difference the proof does not allow, 2 inputs unreadable.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="$ROOT/scripts/fold-coverage-proof.py"
BLOBS="compose-smoke.yml fb672e5c202b0108955d203d44e43309b85f0013
go-tests.yml 7442832f0d05614cb299374593f5deeead743932
doc-gates.yml 447a2de883e05d9c7c741a150b200917353a4179
deploy-harnesses.yml aec2f33c0c69c3a8954c6d111e31f126772baa6d
pipefail-sigpipe-scan.yml ebc75916ccc5f910bf7486953e43707388fe53e4"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/fold-proof.XXXXXX")" || { echo "HARNESS-UNAVAILABLE: mktemp" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT
command -v python3 >/dev/null || { echo "HARNESS-UNAVAILABLE: python3" >&2; exit 2; }

old_dir() {
  if [ -n "${FOLD_OLD_DIR:-}" ]; then echo "$FOLD_OLD_DIR"; return 0; fi
  mkdir -p "$TMP/old"
  while read -r f b; do
    if ! git -C "$ROOT" cat-file blob "$b" >"$TMP/old/$f" 2>/dev/null; then
      git -C "$ROOT" fetch --quiet --no-tags origin "$b" 2>/dev/null || true
      git -C "$ROOT" cat-file blob "$b" >"$TMP/old/$f" 2>/dev/null || {
        echo "HARNESS-UNAVAILABLE: pre-fold $f (blob $b) is not in this clone; fetch full history (fetch-depth: 0)" >&2
        return 2
      }
    fi
  done <<<"$BLOBS"
  echo "$TMP/old"
}

# the g2e awk program, from its first line to its closing quote
awk_block() { awk '/ere="\$\(printf .%s\\n. "\$globs" \| awk ./ { on = 1 } on { print } on && /^          .\)"$/ { exit }' "$1"; }

matcher_same() { # <host.yml> <match.sh>
  local a b
  a="$(awk_block "$1")"; b="$(awk_block "$2")"
  if [ -z "$a" ] || [ -z "$b" ]; then echo "FAIL matcher: could not find the g2e block in $1 or $2"; return 1; fi
  if [ "$a" != "$b" ]; then echo "FAIL matcher: scripts/ci-paths-match.sh's g2e differs from Go gate's dispatcher"; return 1; fi
  echo "matcher: ci-paths-match.sh == Go dispatcher g2e ($(printf '%s\n' "$a" | wc -l | tr -d ' ') lines, byte-identical)"
}

# ── THE READERS GUARD (REVIEW-v2 #3) ─────────────────────────────────────────
# After the fold, no executable line in scripts/ or .github/ may name one of the
# three deleted files by path (.github/workflows/<file>) or hand one to the
# breaker (WORKFLOW_FILE=<file>): such a line is a reader that now reads
# nothing. Comment lines are skipped. The allowlist is files that name them ON
# PURPOSE, each with its reason; a new hit anywhere else is a FAIL.
READER_ALLOW="scripts/absent-context-census.test.sh	fixture: synthetic queued-run feeds in the pre-fold shape
scripts/main-red-breaker.test.sh	fixture: synthetic API payloads and logs (breaker arms are file-agnostic)
scripts/main-verdict-presence.test.sh	fixture: synthetic manifests and run lists
scripts/breaker-measure-precondition.sh	fixture: a planted breaker env (WORKFLOW_FILE='doc-gates.yml')
scripts/ci-measure.sh	fixture: synthetic run rows in its selftest
scripts/doc-gates-paths-parity-check.sh	on purpose: DEFAULT_TARGET's ABSENCE is how it knows Doc is folded
scripts/fold-coverage-proof.sh	the proof names the pre-fold files
scripts/fold-coverage-proof.py	the proof names the pre-fold files"
readers_guard() { # <root>
  local hits allow f n=0
  allow="$(cut -f1 <<<"$READER_ALLOW")"
  hits="$(cd "$1" && git ls-files -- scripts .github 2>/dev/null | grep -vE '\.md$' \
    | xargs grep -nHE '(\.github/workflows/(compose-smoke|go-tests|doc-gates)\.yml|WORKFLOW_FILE[=:][[:space:]]*["'"'"']?(compose-smoke|go-tests|doc-gates)\.yml)' 2>/dev/null \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*(#|//|\*)' || true)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    f="${line%%:*}"
    # A line that reads the LIVE tree ($ROOT/$REPO_ROOT/$GITHUB_WORKSPACE +
    # a folded path) is a reader even inside an allowlisted fixture file.
    # The one sanctioned live read is an ABSENCE probe, marked on its own line.
    grep -qF 'fold-proof: absence-probe' <<<"$line" && continue
    if ! grep -qE '\$\{?(ROOT|REPO_ROOT|GITHUB_WORKSPACE)\}?/\.github/workflows/(compose-smoke|go-tests|doc-gates)\.yml' <<<"$line"; then
      grep -qxF -- "$f" <<<"$allow" && continue
    fi
    echo "FAIL readers: $line"
    n=$((n + 1))
  done <<<"$hits"
  if [ "$n" -gt 0 ]; then echo "FAIL readers: $n line(s) still read a folded file; retarget them or allowlist with a reason"; return 1; fi
  echo "readers: no executable line names compose-smoke.yml, go-tests.yml or doc-gates.yml outside the $(grep -c . <<<"$allow")-file allowlist"
}

prove() { # <root>
  local od rc=0
  od="$(old_dir)" || return 2
  python3 "$PY" "$od" "$1" || rc=$?
  matcher_same "$1/.github/workflows/lane-gates.yml" "$1/scripts/ci-paths-match.sh" || { [ "$rc" -eq 0 ] && rc=1; }
  local src=0
  python3 "$ROOT/scripts/fold-coverage-proof-switch.py" "$1/.github/workflows/elixir.yml" >"$TMP/switch.out" 2>&1 || src=$?
  grep -E '^(FAIL|HARNESS)' "$TMP/switch.out"; tail -2 "$TMP/switch.out" | head -1
  if [ "$src" -ne 0 ] && { [ "$rc" -eq 0 ] || [ "$src" -eq 2 ]; }; then rc="$src"; fi
  [ "${FOLD_SKIP_READERS:-}" = 1 ] || readers_guard "$ROOT" || { [ "$rc" -eq 0 ] && rc=1; }
  return "$rc"
}

copy_tree() { # fresh mutable copy of the files the proof reads
  rm -rf "$TMP/t"; mkdir -p "$TMP/t/.github/workflows" "$TMP/t/scripts"
  cp -R "$ROOT/.github/ci-paths" "$TMP/t/.github/"
  for f in deploy-harnesses.yml pipefail-sigpipe-scan.yml; do cp "$ROOT/.github/workflows/$f" "$TMP/t/.github/workflows/"; done
  # The full round is what must not lose a step; draft-round-check.sh judges the draft rule.
  for f in lane-gates.yml elixir.yml; do bash "$ROOT/scripts/draft-round-check.sh" --without "$ROOT/.github/workflows/$f" >"$TMP/t/.github/workflows/$f" || return 2; done
  cp "$ROOT/scripts/ci-paths-match.sh" "$TMP/t/scripts/"
}

if [ "${1:-}" != "--selftest" ]; then
  copy_tree && prove "$TMP/t"; rc=$?
  [ "$rc" -eq 0 ] && echo "fold-coverage-proof: GREEN" || echo "fold-coverage-proof: RED (rc=$rc)"
  exit "$rc"
fi

# ── --selftest ───────────────────────────────────────────────────────────────
pass=0; fail=0
mutant() { # <label> <python statements over s (file text); file in sys.argv[1]> <file rel>
  copy_tree
  python3 - "$TMP/t/$3" <<PYM || { echo "FAIL [$1]: the mutation did not apply"; fail=$((fail+1)); return; }
import sys
p = sys.argv[1]; s = open(p).read(); o = s
$2
if s == o: sys.exit("identical")
open(p, "w").write(s)
PYM
  if FOLD_SKIP_READERS=1 prove "$TMP/t" >"$TMP/out" 2>&1; then
    echo "FAIL [$1]: the proof stayed GREEN on the mutant"; fail=$((fail+1))
  else
    echo "ok   [$1]: red — $(grep -m1 '^FAIL' "$TMP/out" | cut -c1-150)"; pass=$((pass+1))
  fi
}

copy_tree
if prove "$TMP/t" >"$TMP/out" 2>&1; then echo "ok   [control] the unmutated copy is green"; pass=$((pass+1))
else echo "FAIL [control] the unmutated copy is red:"; sed 's/^/   | /' "$TMP/out"; fail=$((fail+1)); fi

H=.github/workflows/lane-gates.yml
mutant "drop a step" 's = s.replace("      - name: go vet\n", "      - name: go vet-dropped\n", 1)
import re
i = s.index("      - name: go vet-dropped\n"); j = s.index("      - name:", i + 10); s = s[:i] + s[j:]' "$H"
mutant "change a step if:" 's = s.replace("\n        if: always()\n", "\n        if: success()\n", 1)' "$H"
mutant "change a step env" 's = s.replace("          WORKFLOW_FILE: lane-gates.yml\n", "          WORKFLOW_FILE: lane-gates.yml\n          EXTRA: x\n", 1)' "$H"
mutant "change a timeout" 's = s.replace("    timeout-minutes: 40\n", "    timeout-minutes: 41\n", 1)' "$H"
mutant "narrow a path" 's = s.replace("\n**/*.md\n", "\n", 1)' .github/ci-paths/doc.txt
# ADR 0023 only retires the three Doc steps between s27 and s30.
mutant "restore Doc Go setup" 'i = s.index("      - name: Dependabot root drift gate self-test"); s = s[:i] + "      - name: Set up Go\n        uses: actions/setup-go@v5\n" + s[i:]' "$H"
mutant "rename the next Doc tripwire" 's = s.replace("id: s30\n", "id: s29\n", 1)' "$H"
mutant "restore retired breaker names" 's = s.replace("\\\"s30\\\":", "\\\"s28\\\": \\\"Scaffy anchor-drift gate (fails this job)\\\", \\\"s29\\\": \\\"Scaffy anchor-drift gate self-test (tripwire)\\\", \\\"s30\\\":", 1)' "$H"
mutant "restore Doc catalog path" 's += "scaffy/commands/**\n"' .github/ci-paths/doc.txt
mutant "restore Go fixture path" 's += "internal/scaffy/testdata/**\n"' .github/ci-paths/go.txt
mutant "drop Cloud path beside retired catalog" 's = s.replace("\ncloud/priv/static/app.js\n", "\n")' .github/ci-paths/doc.txt
mutant "delete a cron" 's = s.replace("    - cron: \"20 3 * * *\"\n", "    - cron: \"20 4 * * *\"\n", 1)' .github/workflows/deploy-harnesses.yml
mutant "drop workflow_dispatch" 's = s.replace("\n  workflow_dispatch:\n", "\n", 1)' .github/workflows/pipefail-sigpipe-scan.yml
mutant "restore bare failure()" 's = s.replace("${{ !cancelled() && (github.ref == '"'"'refs/heads/main'"'"'", "${{ failure() && (github.ref == '"'"'refs/heads/main'"'"'", 1)' "$H"
mutant "a reporter names another part" 's = s.replace("needs.go-gate.result == '"'"'failure'"'"' }}", "needs.compose-gate.result == '"'"'failure'"'"' }}", 1)' "$H"
mutant "a part flag read as == true (failed Dispatch skips)" 's = s.replace("needs.dispatch.outputs.deploy != '"'"'false'"'"'", "needs.dispatch.outputs.deploy == '"'"'true'"'"'", 1)' "$H"
mutant "a required job gains needs" 's = s.replace("  compose-gate:\n", "  compose-gate:\n    needs: [dispatch]\n", 1)' "$H"
mutant "a schedule trigger in the host" 's = s.replace("\n  pull_request:\n", "\n  pull_request:\n  schedule:\n    - cron: \"20 3 * * *\"\n", 1)' "$H"
mutant "a Go sentinel dropped" 's = s.replace("if ! grep -qxF -- \"go.mod\" <<<\"$globs\"; then", "if false; then", 1)' "$H"
mutant "the matcher drifts" 's = s.replace("rx = rx \"[^/]*\"; i = i + 1; continue", "rx = rx \".*\"; i = i + 1; continue", 1)' scripts/ci-paths-match.sh
mutant "a cron copy's step drifts" 's = s.replace("      - name: ", "      - name: X", 1)' .github/workflows/deploy-harnesses.yml
P=.github/workflows/pipefail-sigpipe-scan.yml
mutant "the pipefail cron reporter is dropped" 'i = s.index("\n  # THE SCHEDULED RED'"'"'S READER."); s = s[:i] + "\n"' "$P"
mutant "the cron reporter names another part" 's = s.replace("needs.scan.result == '"'"'failure'"'"') }}", "needs.offline-deploy-harnesses.result == '"'"'failure'"'"') }}", 1)' "$P"
mutant "the cron reporter reads bare failure()" 's = s.replace("if: ${{ !cancelled() && github.ref == '"'"'refs/heads/main'"'"' && (needs.changes", "if: ${{ failure() && github.ref == '"'"'refs/heads/main'"'"' && (needs.changes", 1)' "$P"
mutant "a CA06 post-fold step renamed" 's = s.replace("      - name: Upload the Studio screenshot\n", "      - name: Upload the Studio screenshots\n", 1)' "$H"
mutant "a CA06 literal drifts (s5 gains another flag)" 's = s.replace("self-host-guide-timed.sh --ci --keep-stack\n", "self-host-guide-timed.sh --ci --keep-stack --no-timer\n", 1)' "$H"
# plan v2 2.5 (#36733): the s8 group, its STEP_NAMES entry and its subject literal.
mutant "a 2.5 post-fold step renamed" 's = s.replace("      - name: Clean profile registers only the schemas SETUP.md lists\n", "      - name: Clean profile registers only the schemas SETUP.md list\n", 1)' "$H"
mutant "a 2.5 step added after s8" 's = s.replace("          bash scripts/clean-profile-schemas.sh --ci\n", "          bash scripts/clean-profile-schemas.sh --ci\n      - name: Extra after the clean profile\n        run: echo x\n", 1)' "$H"
mutant "STEP_NAMES drops s8" 's = s.replace(", \\\"s8\\\": \\\"Clean profile registers only the schemas SETUP.md lists\\\"}", "}", 1)' "$H"
mutant "the 2.5 subject literal widens" 's = s.replace("scripts/clean-profile-schemas\\.(sh|py)|", "scripts/clean-profile-schemas\\.(sh|py|rb)|", 1)' "$H"
mutant "an empty host" 's = "name: lane-gates\non:\n  push:\njobs: {}\n"' "$H"

E=.github/workflows/elixir.yml
mutant "switch: flip the twin's if:" 's = s.replace("needs.path-escape.outputs.deferred == '"'"'true'"'"' }}", "needs.path-escape.outputs.deferred == '"'"'false'"'"' }}", 1)' "$E"
mutant "switch: a ratchet step loses its guard" 's = s.replace(" && steps.switch.outputs.deferred != '"'"'true'"'"' }}", " }}", 1)' "$E"
mutant "switch: defers on any value but true" 's = s.replace("\"${WAITS_FOR_RATCHET-}\" = \"false\"", "\"${WAITS_FOR_RATCHET-}\" != \"true\"", 1)' "$E"
mutant "switch: a red ratchet skips the shards" 's = s.replace("    if: ${{ !cancelled() && needs.changes.outputs.test == '"'"'true'"'"' }}\n", "    if: needs.changes.outputs.test == '"'"'true'"'"'\n", 1)' "$E"
mutant "switch: the gate accepts a skipped twin when deferred" 's = s.replace("G_TWIN=\"NEVER\" ;;", "G_TWIN=\"false\" ;;", 1)' "$E"
mutant "switch: the gate accepts a twin that ran undeferred" 's = s.replace("if [ \"${O_DEFERRED:-}\" != \"true\" ] && [ \"${R_ESCAPE_TWIN:-}\" != \"skipped\" ]; then", "if false; then", 1)' "$E"
mutant "switch: the gate is no longer always()" 's = s.replace("    name: Elixir gate\n    if: always()\n", "    name: Elixir gate\n    if: success()\n", 1)' "$E"

# readers guard: a planted reader of a folded file must red; the clean twin must not.
mkdir -p "$TMP/rg/scripts" && git -C "$TMP/rg" init -q
folded=go-tests; printf 'WF="$ROOT/.github/workflows/%s.yml"\n' "$folded" >"$TMP/rg/scripts/planted.sh"
printf '# .github/workflows/go-tests.yml in a comment is history, not a reader\n' >"$TMP/rg/scripts/clean.sh"
git -C "$TMP/rg" add -A >/dev/null 2>&1
if readers_guard "$TMP/rg" >"$TMP/out" 2>&1; then echo "FAIL [readers guard] a planted reader stayed green"; fail=$((fail+1))
else echo "ok   [readers guard] red — $(grep -m1 '^FAIL' "$TMP/out" | cut -c1-120)"; pass=$((pass+1)); fi
rm -f "$TMP/rg/scripts/planted.sh"
mkdir -p "$TMP/rg/scripts" && folded=doc-gates; printf 'X="$ROOT/.github/workflows/%s.yml"\n' "$folded" >"$TMP/rg/scripts/main-red-breaker.test.sh"
git -C "$TMP/rg" add -A >/dev/null 2>&1
if readers_guard "$TMP/rg" >"$TMP/out" 2>&1; then echo "FAIL [readers guard] a LIVE read inside an allowlisted file stayed green"; fail=$((fail+1))
else echo "ok   [readers guard] a live read inside an allowlisted file reds"; pass=$((pass+1)); fi
rm -f "$TMP/rg/scripts/main-red-breaker.test.sh"; git -C "$TMP/rg" add -A >/dev/null 2>&1
if readers_guard "$TMP/rg" >"$TMP/out" 2>&1; then echo "ok   [readers guard] the comment-only twin is green"; pass=$((pass+1))
else echo "FAIL [readers guard] a comment-only mention went red"; fail=$((fail+1)); fi

echo "fold-coverage-proof --selftest: $pass passed, $fail failed"
[ "$pass" -ge 26 ] || { echo "FAIL: fewer than 26 arms ran — a selftest over nothing"; exit 1; }
[ "$fail" -eq 0 ]
