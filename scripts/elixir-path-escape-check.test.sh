#!/usr/bin/env bash
#
# elixir-path-escape-check.test.sh — the harness for the Elixir path ratchet.
#
# Charter D26: a harness nobody runs is not a ratchet. This one is executed by
# elixir.yml's `path-escape` job (unfiltered, so it can never go dark) and by
# the slice gate, via `elixir-path-escape-check.sh --selftest`.
#
# The cases that matter are the ones that prove the ratchet can FAIL:
#   * an uncovered repo-root read must red                  (case 3)
#   * each CLOSED blind shape must red, and its door must be
#     load-bearing under mutation      (cases 3b-3f, and 3g/3h/3i/3j for the
#                                       four shapes the RESIDUE note last
#                                       listed as STILL BLIND: concatenated
#                                       literal, sigil literal, execution
#                                       cwd, chained anchor)
#   * a chained anchor must NOT red on the intermediate      (case 3j) — the
#     one FALSE-RED in the set: a required gate that reds for the wrong
#     reason costs more than one that misses
#   * an uncovered read reached ONLY through the ROOT-ANCHOR
#     idiom must red                                        (case 3b) — the
#     newest measured false OK: `@repo_root Path.expand("../../../..",
#     __DIR__)` + `Path.join(@repo_root, "deploy/site-deploy.sh")` carries no
#     `"../<file>"` literal at the read site, so the literal doors never saw
#     it. On origin/main the ratchet printed `OK: every repo-root read … is
#     dispatched on.` at rc=0 on a byte-clean tree while FOUR such reads went
#     undeclared, inside the REQUIRED Elixir gate.
#   * an uncovered read in an UNTRACKED file must red       (case 4) — the
#     measured vacuous pass this ratchet was redesigned to avoid: a prototype
#     enumerating via `git ls-files` printed "OK: every repo-root read is
#     covered" and exited 0 with the mutation fixture sitting untracked on disk
#   * a neutered scanner must red rather than report clean  (case 5)
#   * a PARTIALLY neutered scanner must red too             (case 5b) — the
#     mutation the old whole-population floor could not see: deleting `api/test`
#     from list_escapes' `find` collapsed the census 29 -> 11 on origin/main and
#     still printed OK, exit 0, inside the REQUIRED Elixir gate. Case 5 only
#     ever exercised a TOTAL collapse, so it certified a floor that could not
#     fire on the failure its own comment named.
#   * a scanner door with no declared floor must red        (case 5c)
#   * a read the census is STRUCTURALLY BLIND to must still be
#     DISPATCHED on                                          (case 6) — the
#     async-env-seam guard reaches cloud/test through a runtime
#     `Path.join(repo_root(), "cloud/test")` in a third file, so no door in
#     list_escapes can ever see it. Measured: 38 census paths, zero holding
#     `cloud/`, and `--match test` FALSE for a path that reds the api suite.
#     Declared entries have no census row to protect them, so the harness is
#     the only guard a deletion has to get past.
# A harness with only green cases is the defect, not the proof.

set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/elixir-path-escape-check.sh"
REAL_ROOT="$(cd -- "$HERE/.." && pwd)"

# ok/bad, the PASS/FAIL counters, harness_tmpdir and harness_finish.
# shellcheck source=/dev/null
. "$HERE/lib/harness.sh"

# ── charter D37: never `printf … | grep -q` ────────────────────────────────
# `printf '%s\n' "$x" | grep -q …` under `set -o pipefail` is a SIGPIPE trap on
# BSD grep (macOS): grep exits 0 the instant it matches, printf is killed by
# SIGPIPE, pipefail promotes 141 over grep's success, and the `if` takes the
# ELSE branch — reporting a FALSE failure for a match that did occur. Six
# consecutive local runs gave 6, 4, 3, 4, 5, 5 failures, never zero, while the
# same harness was 12/12 green on ubuntu/bash-5. That is wave 1's disease
# inverted: an assertion inside the anti-vacuous-pass harness returning a
# verdict for a reason foreign to what it tests.
#
# A here-string has no writer process to kill, so these are deterministic on
# every platform. Use them for EVERY match against a captured string; matches
# against a FILE (`grep -q … "$f"`) were never at risk and stay as they are.
has()      { grep -q  -- "$2" <<<"$1"; }   # substring/BRE anywhere in $1
has_line() { grep -qx -- "$2" <<<"$1"; }   # a whole line of $1 equals the BRE
# differs A B: true when the two files differ, false when they are identical.
# cmp's "could not compare" (rc 2) stops the run instead of reading as "differs",
# so a mutant that was never written cannot pass as an applied mutation.
differs() {
  local r=0
  cmp -s "$1" "$2" || r=$?
  [ "$r" -le 1 ] || { echo "cmp could not compare $1 and $2 (rc=$r)" >&2; exit 1; }
  [ "$r" -eq 1 ]
}

harness_tmpdir elixir-path-escape-test || exit 1
TMPROOT="$TMP"

# Build a synthetic mini-repo whose api/ tree escapes to known repo-root paths.
# `covered_rel` is a path INSIDE a declared set; `uncovered_rel` is not in any.
#
# THE FIXTURE MUST CLEAR EVERY IDIOM FLOOR, not one aggregate number. The
# ratchet floors each of its doors separately (`--print-floors`: test-cwd 8,
# test-dir 8, lib-cwd 5, lib-dir 5, test-root 2), so a fixture that reads only
# from api/test would red on `lib-*: 0` and the coverage cases below would
# "prove" coverage using a floor failure. Every `../../../…` literal written
# from api/{lib,test}/barkpark resolves identically under BOTH bases — the
# file's own directory and `api/` — so one literal feeds one `-dir` row and one
# `-cwd` row. Hence: ten literals in the api/test file, six in the api/lib file,
# which leaves real headroom over 8 and 5 rather than sitting exactly on them.
#
# The `test-root` block is the ROOT-ANCHOR idiom — an anchor bound once with
# `Path.expand("../../..", __DIR__)` and then `Path.join(@root, "literal")` at
# each read site. It is here for the same reason the api/lib literals are: it
# is a door with its own floor, and a fixture that omitted it would make every
# mutation case below red on `test-root: 0` instead of on the thing it tests.
# The anchor's own literal contributes NO `-dir`/`-cwd` row (it normalises to
# the empty string — which is exactly why the literal doors could never see
# this idiom, and why the door had to be added).
make_fixture() {
  local root="$1"
  mkdir -p "$root/api/lib/barkpark" "$root/api/test/barkpark" \
    "$root/internal/taskboard" "$root/internal/chat/testdata" \
    "$root/internal/pdrender/testdata" "$root/cmd/barkpark/testdata" \
    "$root/.codex/skills/epic-cycle/scripts" "$root/design" "$root/web/__tests__/fixtures" || return 1
  : >"$root/internal/taskboard/components.go" || return 1
  : >"$root/internal/taskboard/tokens_gen.go" || return 1
  : >"$root/internal/chat/testdata/workflow_summary.json" || return 1
  : >"$root/internal/pdrender/testdata/blocks.json" || return 1
  : >"$root/cmd/barkpark/testdata/preview-parity.json" || return 1
  : >"$root/.codex/skills/epic-cycle/scripts/run_concurrency_benchmark.py" || return 1
  : >"$root/design/status-manifest.json" || return 1
  : >"$root/design/tokens.json" || return 1
  : >"$root/web/__tests__/fixtures/preview-parity.json" || return 1
  # Ten covered reads from api/test -> test-dir 10, test-cwd 10 (floors: 8, 8).
  cat >"$root/api/test/barkpark/covered_test.exs" <<'EX' || return 1
  @a Path.expand("../../../internal/taskboard/components.go", __DIR__)
  @b Path.expand("../../../internal/taskboard/tokens_gen.go", __DIR__)
  @c Path.expand("../../../internal/chat/testdata/workflow_summary.json", __DIR__)
  @d Path.expand("../../../.codex/skills/epic-cycle/scripts/run_concurrency_benchmark.py", __DIR__)
  @e Path.expand("../../../design/status-manifest.json", __DIR__)
  @f Path.expand("../../../web/__tests__/fixtures/preview-parity.json", __DIR__)
  @g Path.expand("../../../internal/chat/testdata", __DIR__)
  @h Path.expand("../../../web/__tests__/fixtures", __DIR__)
  @j Path.expand("../../../internal/pdrender/testdata/blocks.json", __DIR__)
  @k Path.expand("../../../cmd/barkpark/testdata/preview-parity.json", __DIR__)
  @i File.read!("../design/status-manifest.json")
  # ROOT-ANCHOR idiom -> test-root 4 (floor: 2). The anchor literal itself
  # normalises to "" and is dropped, so these rows can ONLY come from the
  # `-root` door.
  @root Path.expand("../../..", __DIR__)
  @r1 Path.join(@root, "internal/taskboard/components.go")
  @r2 Path.join(@root, "design/tokens.json")
  @r3 Path.join(@root, "cmd/barkpark/testdata/preview-parity.json")
  @r4 Path.join(@root, "internal/pdrender/testdata/blocks.json")
  # traversal-attack fixtures: asserted on, never read — must NOT be counted
  @x "../etc/passwd"
  @y "../up"
EX
  # Six covered reads from api/lib -> lib-dir 6, lib-cwd 6 (floors: 5, 5). The
  # real tree reads across both halves (mix tasks in api/lib, tests in
  # api/test); a fixture that only had one half could not exercise the doors
  # that catch the other half going blind.
  cat >"$root/api/lib/barkpark/covered.ex" <<'EX' || return 1
  @a Path.expand("../../../design/status-manifest.json", __DIR__)
  @b Path.expand("../../../design/tokens.json", __DIR__)
  @c Path.expand("../../../cmd/barkpark/testdata/preview-parity.json", __DIR__)
  @d Path.expand("../../../internal/pdrender/testdata/blocks.json", __DIR__)
  @e Path.expand("../../../internal/taskboard/components.go", __DIR__)
  @f Path.expand("../../../internal/chat/testdata/workflow_summary.json", __DIR__)
EX
}

echo "elixir-path-escape-check.test.sh"
echo

# ── case 1: the real repo passes, and reports the measured population ───────
echo "case 1: the real repository is clean"
out="$("$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then ok "exit 0 on the real repo"; else bad "expected exit 0, got $rc: $out"; fi
if has "$out" "OK: every repo-root read"; then
  ok "prints the OK verdict"
else
  bad "missing OK verdict: $out"
fi
# Kept for case ROUTE, which asserts the routed arm ran on the real tree.
REAL_CHECK_OUT="$out"
# The count is the anti-vacuity signal: a run that says "0 reads" is a broken
# scanner, and this case would notice it even if the floor were removed.
#
# NO HARD-CODED POPULATION HERE. This assertion used to read `-ge 20` under a
# label claiming the measured population was 24 — a PASSING test whose own name
# was stale by five (the tree measures 29), and a threshold nine under the live
# population, so the census could have lost nine reads and still said ok. Both
# halves are DERIVED now, and neither can rot:
#   (a) --check's count must agree with --list-escapes' own distinct count. Two
#       modes, one census; if they disagree, one of them is lying.
#   (b) every idiom the script declares a floor for must actually clear that
#       floor in --list-escapes. Computed from --list-escapes and --print-floors,
#       so it does not just re-read --check's arithmetic back to itself.
n="$(printf '%s' "$out" | sed -n 's/^elixir-path-escape-check: \([0-9]*\) distinct.*/\1/p')"
listed="$("$SCRIPT" --list-escapes | cut -f1 | sed '/^$/d' | sort -u | wc -l | tr -d ' ')"
if [ "${n:-0}" = "$listed" ] && [ "${n:-0}" -gt 0 ]; then
  ok "--check's count ($n) agrees with --list-escapes' distinct census"
else
  bad "--check says ${n:-0} reads, --list-escapes says $listed — the two modes disagree"
fi
census_tagged="$("$SCRIPT" --list-escapes | cut -f1,3 | sed '/^$/d' | sort -u)"
floors="$("$SCRIPT" --print-floors)"
thin_idioms=0
while IFS= read -r frow; do
  [ -n "$frow" ] || continue
  fidiom="${frow%%	*}"
  fmin="${frow##*	}"
  fgot="$(printf '%s\n' "$census_tagged" | awk -F'\t' -v k="$fidiom" '$2 == k' | wc -l | tr -d ' ')"
  if [ "$fgot" -ge "$fmin" ]; then
    ok "idiom $fidiom is live: $fgot read(s), floor $fmin"
  else
    bad "idiom $fidiom resolved $fgot read(s) but its floor is $fmin — this door is blind"
    thin_idioms=$((thin_idioms + 1))
  fi
done <<<"$floors"
if [ "$thin_idioms" -eq 0 ]; then
  ok "every declared idiom clears its own floor on the real tree"
else
  bad "$thin_idioms idiom(s) are under their floor"
fi
if has "$out" "exempt: scripts/claude-pinned-version.txt"; then
  ok "the :real_binary-only read is reported as exempt, not silently dropped"
else
  bad "exemption not reported"
fi
echo

# ── case 2: the census carries the three families the obvious list misses ───
echo "case 2: the census carries the three easily-missed families"
census="$("$SCRIPT" --list-escapes | cut -f1 | sort -u)"
for want in internal/taskboard/components.go internal/chat/testdata \
  .codex/skills/epic-cycle/scripts/run_concurrency_benchmark.py; do
  if has_line "$census" "$want"; then
    ok "census carries $want"
  else
    bad "census MISSES $want"
  fi
done
# and the two measured over-inclusions are absent from the declared sets
sets="$("$SCRIPT" --print-set test)"
if has_line "$sets" 'templates/\*\*'; then
  bad "repo-root templates/** is declared — measured over-inclusion"
else
  ok "repo-root templates/** is not declared"
fi
if has_line "$sets" 'scripts/claude-pinned-version.txt'; then
  bad "scripts/claude-pinned-version.txt is declared — measured over-inclusion"
else
  ok "scripts/claude-pinned-version.txt is not declared"
fi
echo

# ── case 3: an uncovered repo-root read REDS (tracked file) ─────────────────
echo "case 3: an uncovered repo-root read reds (mutation)"
FX="$TMPROOT/tracked"
make_fixture "$FX" || exit 1
mkdir -p "$FX/nowhere" || exit 1
: >"$FX/nowhere/secret.json" || exit 1
cat >"$FX/api/test/barkpark/escaping_test.exs" <<'EX' || exit 1
  @bad Path.expand("../../../nowhere/secret.json", __DIR__)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then ok "exit $rc (non-zero) on an uncovered read"; else bad "PASSED with an uncovered read — vacuous"; fi
if has "$out" "UNCOVERED repo-root read: nowhere/secret.json"; then
  ok "names the uncovered path"
else
  bad "did not name the uncovered path: $out"
fi
if has "$out" "read from: api/test/barkpark/escaping_test.exs"; then
  ok "names the file that reads it"
else
  bad "did not attribute the read: $out"
fi
echo

# ── case 3b: THE ROOT-ANCHOR DOOR — the read no `"../…"` literal reveals ────
# The mutation that used to pass GREEN. `@repo_root Path.expand("../../..",
# __DIR__)` + `Path.join(@repo_root, "…")` carries no `"../<file>"` literal at
# the read site: the only literal is the anchor, which norm_path reduces to the
# empty string and the scanner discards. On origin/main this exact fixture
# exited 0 with the OK verdict — the same false-OK shape that hid four live
# undeclared reads (deploy/site-deploy.sh, deploy/site-deploy-node.sh,
# .github/workflows/deploy.yml, scripts/check-deployyml-filters.sh) inside the
# REQUIRED Elixir gate.
#
# The uncovered path is reached ONLY through this idiom, so a scanner that
# loses the `-root` door greens here again — which is what makes this a case
# that can fail, not decoration.
echo "case 3b: an uncovered read via the ROOT-ANCHOR idiom reds"
FX_ROOT="$TMPROOT/rootanchor"
make_fixture "$FX_ROOT" || exit 1
mkdir -p "$FX_ROOT/nowhere" || exit 1
: >"$FX_ROOT/nowhere/anchored.json" || exit 1
cat >"$FX_ROOT/api/test/barkpark/anchored_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @bad Path.join(@repo_root, "nowhere/anchored.json")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ROOT" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a root-anchored uncovered read"
else
  bad "PASSED with a root-anchored uncovered read — the -root door is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/anchored.json"; then
  ok "names the path the anchor+Path.join resolved to"
else
  bad "did not name the root-anchored path: $out"
fi
if has "$out" "read from: api/test/barkpark/anchored_test.exs"; then
  ok "attributes the root-anchored read to its file"
else
  bad "did not attribute the root-anchored read: $out"
fi
# The `lower-case var =` binding form, not just the `@attr` form.
cat >"$FX_ROOT/api/test/barkpark/anchored_test.exs" <<'EX' || exit 1
  root = Path.expand("../../..", __DIR__)
  bad = Path.join(root, "nowhere/anchored.json")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ROOT" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && has "$out" "UNCOVERED repo-root read: nowhere/anchored.json"; then
  ok "the plain-variable anchor binding is seen too"
else
  bad "a plain-variable anchor binding is invisible to the -root door: $out"
fi
# A root-anchored read that IS declared must stay green — the door must not
# turn every anchored read into a red.
rm -f "$FX_ROOT/api/test/barkpark/anchored_test.exs" || exit 1
cat >"$FX_ROOT/api/test/barkpark/anchored_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @good Path.join(@repo_root, "internal/taskboard/tokens_gen.go")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ROOT" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a DECLARED root-anchored read stays green"
else
  bad "a declared root-anchored read redded — the door over-reports: $out"
fi
echo

# ── case 3c: THE OTHER TWO JOIN FORMS — pipe and list ───────────────────────
# Case 3b proves the `-root` door sees `Path.join(@root, "lit")`. It proves
# NOTHING about the two other ways the same anchor reaches the same file, and
# both are live idioms in api/lib + api/test:
#
#   `@root |> Path.join("lit")`        the pipe form   (tag `test-rootpipe`)
#   `Path.join([@root, "lit", …])`     the list form   (tag `test-rootlist`)
#
# MEASURED, and the reason this case exists: a 14-shape probe matrix planted in
# api/test — one file per idiom, each reading the undeclared repo-root file
# CLAUDE.md — was run against origin/main's scanner. It resolved 4 of the 14
# shapes cleanly. The pipe and list forms were among the nine it could not see,
# and NEITHER was named in the script's RESIDUE note, which listed only three
# known-blind shapes. So the gate was credited with 5 doors at full strength
# while seeing 4 of 14 shapes: counting doors is not counting what a door sees.
#
# Each form gets its OWN tag and therefore its own case. A single fused `-root`
# count would let one form's grep be deleted while the tag stayed populated by
# the other two — the aggregate blindness this whole file exists to refuse.
echo "case 3c: the PIPE and LIST join forms are seen, and each is load-bearing"
FX_FORMS="$TMPROOT/joinforms"
make_fixture "$FX_FORMS" || exit 1
mkdir -p "$FX_FORMS/nowhere" || exit 1
: >"$FX_FORMS/nowhere/piped.json" || exit 1
: >"$FX_FORMS/nowhere/listed.json" || exit 1

# --- the pipe form ---------------------------------------------------------
cat >"$FX_FORMS/api/test/barkpark/piped_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r, do: @repo_root |> Path.join("nowhere/piped.json") |> File.read!()
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_FORMS" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a PIPE-form uncovered read"
else
  bad "PASSED with a pipe-form uncovered read — the rootpipe arm is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/piped.json"; then
  ok "names the path the pipe form resolved to"
else
  bad "did not name the pipe-form path: $out"
fi
if has "$out" "read from: api/test/barkpark/piped_test.exs"; then
  ok "attributes the pipe-form read to its file"
else
  bad "did not attribute the pipe-form read: $out"
fi
if has "$out" "idiom test-rootpipe: "; then
  ok "reports test-rootpipe as its own idiom, not folded into test-root"
else
  bad "the pipe form has no tag of its own — a fused count cannot see it die: $out"
fi
rm -f "$FX_FORMS/api/test/barkpark/piped_test.exs" || exit 1

# --- the list form ---------------------------------------------------------
cat >"$FX_FORMS/api/test/barkpark/listed_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r, do: File.read!(Path.join([@repo_root, "nowhere/listed.json"]))
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_FORMS" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a LIST-form uncovered read"
else
  bad "PASSED with a list-form uncovered read — the rootlist arm is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/listed.json"; then
  ok "names the path the list form resolved to"
else
  bad "did not name the list-form path: $out"
fi
if has "$out" "idiom test-rootlist: "; then
  ok "reports test-rootlist as its own idiom"
else
  bad "the list form has no tag of its own: $out"
fi

# --- a DECLARED read through either form must stay green -------------------
# The forms must not turn every anchored read into a red; over-reporting costs
# the dispatcher exactly what it exists to save.
rm -f "$FX_FORMS/api/test/barkpark/listed_test.exs" || exit 1
cat >"$FX_FORMS/api/test/barkpark/forms_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def a, do: @repo_root |> Path.join("internal/taskboard/tokens_gen.go")
  def b, do: Path.join([@repo_root, "internal/taskboard/components.go"])
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_FORMS" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "DECLARED reads through the pipe and list forms stay green"
else
  bad "a declared pipe/list read redded — the new arms over-report: $out"
fi

# --- the arms are LOAD-BEARING --------------------------------------------
# A case that only ever watches the arm succeed has agreed with it, not tested
# it. Delete the two new arms from a COPY and the pipe fixture must green again
# — that green IS the proof the arm is what caught it.
rm -f "$FX_FORMS/api/test/barkpark/forms_ok_test.exs" || exit 1
cat >"$FX_FORMS/api/test/barkpark/piped_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r, do: @repo_root |> Path.join("nowhere/piped.json") |> File.read!()
EX
MUT_FORMS="$TMPROOT/mutant-no-join-forms.sh"
sed 's|for form in root rootpipe rootlist; do|for form in root; do|' "$SCRIPT" >"$MUT_FORMS" || exit 1
if differs "$MUT_FORMS" "$SCRIPT"; then
  ok "the join-form mutation applied (the form loop really changed)"
else
  bad "the join-form mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_FORMS" bash "$MUT_FORMS" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without the rootpipe/rootlist arms the same read greens — the arms are load-bearing"
else
  bad "the pipe fixture redded even with the arms deleted — case 3c proves nothing: $out"
fi
echo

# ── case 3d: SHAPE 1 — the INTERPOLATED ANCHOR is seen (tag test-rootinterp) ─
# `Path.expand("../../..#{""}", __DIR__)` — the anchor's own literal carries a
# splice. wbt-jwt-path-escape-blind-idioms closes this: the anchor regex used
# to require the literal to be PURE dots-and-slashes, so an interpolated
# anchor failed the match entirely and everything joined off it went dark.
# Every join form resolves off the SAME computed anchor directory, so this
# uses the plain `Path.join(@anchor, "lit")` form already proven live by case
# 3b; the point here is the ANCHOR capture itself, not a new join shape.
echo "case 3d: SHAPE 1 — an interpolated anchor literal is seen, tagged test-rootinterp"
FX_INTERP="$TMPROOT/interpanchor"
make_fixture "$FX_INTERP" || exit 1
mkdir -p "$FX_INTERP/nowhere" || exit 1
: >"$FX_INTERP/nowhere/interp.json" || exit 1
cat >"$FX_INTERP/api/test/barkpark/interp_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..#{""}", __DIR__)
  @bad Path.join(@repo_root, "nowhere/interp.json")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_INTERP" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on an interpolated-anchor uncovered read"
else
  bad "PASSED with an interpolated-anchor uncovered read — shape 1 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/interp.json"; then
  ok "names the path the interpolated anchor resolved to"
else
  bad "did not name the interpolated-anchor path: $out"
fi
if has "$out" "read from: api/test/barkpark/interp_test.exs"; then
  ok "attributes the interpolated-anchor read to its file"
else
  bad "did not attribute the interpolated-anchor read: $out"
fi
if has "$out" "idiom test-rootinterp: "; then
  ok "reports test-rootinterp as its own idiom, not folded into test-root"
else
  bad "the interpolated anchor has no tag of its own — a fused count cannot see it die: $out"
fi
# a DECLARED read through an interpolated anchor must stay green — the door
# must not turn every interpolated anchor into a red.
rm -f "$FX_INTERP/api/test/barkpark/interp_test.exs" || exit 1
cat >"$FX_INTERP/api/test/barkpark/interp_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..#{""}", __DIR__)
  @good Path.join(@repo_root, "internal/taskboard/tokens_gen.go")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_INTERP" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a DECLARED read through an interpolated anchor stays green"
else
  bad "a declared interpolated-anchor read redded — the door over-reports: $out"
fi
# the fix is LOAD-BEARING: reverting the anchor literal back to its pre-fix
# `[./]+` (pure dots-and-slashes, no splice tolerance) must make the very same
# uncovered fixture green again — that green IS the proof the widened regex
# is what caught it, not a fixture quirk.
rm -f "$FX_INTERP/api/test/barkpark/interp_ok_test.exs" || exit 1
cat >"$FX_INTERP/api/test/barkpark/interp_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..#{""}", __DIR__)
  @bad Path.join(@repo_root, "nowhere/interp.json")
EX
MUT_INTERP="$TMPROOT/mutant-no-interp-anchor.sh"
python3 - "$SCRIPT" "$MUT_INTERP" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src).read()
old = r'"[./]*(\#\{[^}]*\})?[./]*"'
new = r'"[./]+"'
assert text.count(old) == 1, "anchor regex literal not found exactly once — mutation would prove nothing"
open(dst, "w").write(text.replace(old, new, 1))
PY
if differs "$MUT_INTERP" "$SCRIPT"; then
  ok "the interpolated-anchor mutation applied (the anchor regex really changed)"
else
  bad "the interpolated-anchor mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_INTERP" bash "$MUT_INTERP" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without interpolation tolerance the same read greens — shape 1's fix is load-bearing"
else
  bad "the interpolated-anchor fixture redded even with the widened regex reverted — case 3d proves nothing: $out"
fi
echo

# ── case 3e: SHAPE 4 — NON-__DIR__ BASE is seen (tag test-rootbase) ─────────
# `Path.expand("lit", @root)` / `Path.absname("lit", @root)` — the anchor is
# the SECOND argument, so none of the three join-form doors (all of which
# look for the anchor BEFORE the comma) ever see it.
echo "case 3e: SHAPE 4 — Path.expand/absname(\"lit\", @anchor) is seen, tagged test-rootbase"
FX_BASE="$TMPROOT/rootbase"
make_fixture "$FX_BASE" || exit 1
mkdir -p "$FX_BASE/nowhere" || exit 1
: >"$FX_BASE/nowhere/based.json" || exit 1
: >"$FX_BASE/nowhere/absbased.json" || exit 1
cat >"$FX_BASE/api/test/barkpark/based_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @bad Path.expand("nowhere/based.json", @repo_root)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_BASE" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a Path.expand(lit, @anchor) uncovered read"
else
  bad "PASSED with a Path.expand(lit, @anchor) uncovered read — shape 4 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/based.json"; then
  ok "names the path Path.expand(lit, @anchor) resolved to"
else
  bad "did not name the Path.expand(lit, @anchor) path: $out"
fi
if has "$out" "read from: api/test/barkpark/based_test.exs"; then
  ok "attributes the Path.expand(lit, @anchor) read to its file"
else
  bad "did not attribute the Path.expand(lit, @anchor) read: $out"
fi
if has "$out" "idiom test-rootbase: "; then
  ok "reports test-rootbase as its own idiom"
else
  bad "Path.expand(lit, @anchor) has no tag of its own: $out"
fi
# the Path.absname sibling form must be seen too, not just Path.expand
rm -f "$FX_BASE/api/test/barkpark/based_test.exs" || exit 1
cat >"$FX_BASE/api/test/barkpark/absbased_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @bad Path.absname("nowhere/absbased.json", @repo_root)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_BASE" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && has "$out" "UNCOVERED repo-root read: nowhere/absbased.json"; then
  ok "the Path.absname(lit, @anchor) sibling form is seen too"
else
  bad "Path.absname(lit, @anchor) is invisible to the rootbase door: $out"
fi
# a DECLARED read through this form must stay green
rm -f "$FX_BASE/api/test/barkpark/absbased_test.exs" || exit 1
cat >"$FX_BASE/api/test/barkpark/based_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @good Path.expand("internal/taskboard/tokens_gen.go", @repo_root)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_BASE" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a DECLARED read through Path.expand(lit, @anchor) stays green"
else
  bad "a declared Path.expand(lit, @anchor) read redded — the door over-reports: $out"
fi
# the door is LOAD-BEARING: disabling its grep must make the uncovered
# fixture green again.
rm -f "$FX_BASE/api/test/barkpark/based_ok_test.exs" || exit 1
cat >"$FX_BASE/api/test/barkpark/based_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @bad Path.expand("nowhere/based.json", @repo_root)
EX
MUT_BASE="$TMPROOT/mutant-no-rootbase.sh"
python3 - "$SCRIPT" "$MUT_BASE" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    if 'based="$(grep -Eoh' in line:
        target = i
        break
assert target is not None, "the shape-4 grep line was not found — mutation would prove nothing"
indent = lines[target][:len(lines[target]) - len(lines[target].lstrip())]
lines[target] = indent + 'based=""\n'
open(dst, "w").writelines(lines)
PY
if differs "$MUT_BASE" "$SCRIPT"; then
  ok "the rootbase mutation applied (the Path.expand/absname grep really changed)"
else
  bad "the rootbase mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_BASE" bash "$MUT_BASE" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without the rootbase grep the same read greens — shape 4's door is load-bearing"
else
  bad "the based fixture redded even with the grep disabled — case 3e proves nothing: $out"
fi
echo

# ── case 3f: SHAPE 6 — a MULTI-LINE Path.join( is seen (tag test-rootmulti) ──
# A `Path.join(` whose anchor and literal sit on the lines AFTER the opener —
# every other door is line-based, so none of them see it. This door reads a
# WINDOW instead. LIVE today, anchored on `System.tmp_dir!()` rather than a
# tracked repo-root anchor, at api/lib/barkpark/plugins/tickets/
# attachments.ex:253 and api/lib/barkpark/plugins/onixedit/export/
# validator.ex:93 — so this case proves BOTH halves: a tracked anchor in this
# shape is caught, and the two real sites are SEEN (the opener scan runs
# unconditionally) without being wrongly resolved to a new read.
echo "case 3f: SHAPE 6 — a multi-line Path.join( is seen, tagged test-rootmulti"
FX_MULTI="$TMPROOT/multiline"
make_fixture "$FX_MULTI" || exit 1
mkdir -p "$FX_MULTI/nowhere" || exit 1
: >"$FX_MULTI/nowhere/multiline.json" || exit 1
cat >"$FX_MULTI/api/test/barkpark/multiline_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    Path.join(
      @repo_root,
      "nowhere/multiline.json"
    )
  end
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_MULTI" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a multi-line-join uncovered read"
else
  bad "PASSED with a multi-line-join uncovered read — shape 6 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/multiline.json"; then
  ok "names the path the multi-line join resolved to"
else
  bad "did not name the multi-line-join path: $out"
fi
if has "$out" "read from: api/test/barkpark/multiline_test.exs"; then
  ok "attributes the multi-line-join read to its file"
else
  bad "did not attribute the multi-line-join read: $out"
fi
if has "$out" "idiom test-rootmulti: "; then
  ok "reports test-rootmulti as its own idiom"
else
  bad "the multi-line join has no tag of its own: $out"
fi
# a DECLARED read through the multi-line form must stay green
rm -f "$FX_MULTI/api/test/barkpark/multiline_test.exs" || exit 1
cat >"$FX_MULTI/api/test/barkpark/multiline_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    Path.join(
      @repo_root,
      "internal/taskboard/tokens_gen.go"
    )
  end
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_MULTI" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a DECLARED read through the multi-line form stays green"
else
  bad "a declared multi-line-join read redded — the door over-reports: $out"
fi
rm -f "$FX_MULTI/api/test/barkpark/multiline_ok_test.exs" || exit 1

# sanity against the REAL tree: the two live sites the task names really do
# carry the bare `Path.join(` opener this door scans for, and contribute no
# census row — "seen, not resolved", because neither binds its anchor
# (System.tmp_dir!()) via Path.expand(…, __DIR__).
for site in api/lib/barkpark/plugins/tickets/attachments.ex \
  api/lib/barkpark/plugins/onixedit/export/validator.ex; do
  if grep -qE '^[[:space:]]*Path\.join\([[:space:]]*$' "$REAL_ROOT/$site"; then
    ok "the live multi-line opener in $site matches what shape 6 scans for"
  else
    bad "the live multi-line opener in $site no longer matches — the task's claim is stale"
  fi
done
# `--list-escapes` rows are `<path><TAB><source-file><TAB><idiom>`; the source
# file is the SECOND column, so check it there rather than a bare substring
# search (which could in principle also match a resolved PATH by accident).
real_census_sources="$("$SCRIPT" --list-escapes | cut -f2 | sort -u)"
for site in api/lib/barkpark/plugins/tickets/attachments.ex \
  api/lib/barkpark/plugins/onixedit/export/validator.ex; do
  if has_line "$real_census_sources" "$site"; then
    bad "$site unexpectedly contributes a census row via shape 6"
  else
    ok "$site is seen by the opener scan but resolves to no new read (anchors on System.tmp_dir!(), not tracked)"
  fi
done

# the door is LOAD-BEARING: disabling the opener scan must make the synthetic
# fixture green again.
cat >"$FX_MULTI/api/test/barkpark/multiline_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    Path.join(
      @repo_root,
      "nowhere/multiline.json"
    )
  end
EX
MUT_MULTI="$TMPROOT/mutant-no-multiline.sh"
python3 - "$SCRIPT" "$MUT_MULTI" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    # The opener scan is BATCHED: one `grep -EonH` over the whole file list in
    # list_escapes' pre-scan, not a `grep -noE` per file. Neuter it by giving
    # that one grep a pattern nothing matches — the pipeline shape, and so the
    # `O)` drain below it, stay valid, and `openers` comes out empty for every
    # file exactly as the old per-file `openers=""` made it.
    if 'grep -EonH' in line:
        target = i
        break
assert target is not None, "the shape-6 opener-scan line was not found — mutation would prove nothing"
indent = lines[target][:len(lines[target]) - len(lines[target].lstrip())]
lines[target] = indent + "xargs -0 grep -EonH 'ZZZ_OPENER_SCAN_DISABLED_BY_HARNESS' 2>/dev/null |\n"
open(dst, "w").writelines(lines)
PY
if differs "$MUT_MULTI" "$SCRIPT"; then
  ok "the multi-line-join mutation applied (the opener scan really changed)"
else
  bad "the multi-line-join mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_MULTI" bash "$MUT_MULTI" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without the opener scan the same read greens — shape 6's door is load-bearing"
else
  bad "the multi-line fixture redded even with the opener scan disabled — case 3f proves nothing: $out"
fi
echo

# ── case 3g: SHAPE 3 — a CONCATENATED literal is seen (tag test-rootconcat) ──
# `Path.join(@root, "nowhere" <> "/concat.json")`. The `-root` grep stops at the
# first closing quote, so before this door it saw `nowhere` and nothing else.
# The fixture is built so that truncation is VISIBLE rather than silently
# dropped by the existence filter: `nowhere` is a real directory here, so the
# old behaviour reported a repo-root read of `nowhere` — the deep file's own
# read never appearing at all. Both halves are asserted: the real path IS
# named, and the truncated prefix is NOT.
echo "case 3g: SHAPE 3 — a concatenated literal is seen, tagged test-rootconcat"
FX_CONCAT="$TMPROOT/concat"
make_fixture "$FX_CONCAT" || exit 1
mkdir -p "$FX_CONCAT/nowhere" || exit 1
: >"$FX_CONCAT/nowhere/concat.json" || exit 1
cat >"$FX_CONCAT/api/test/barkpark/concat_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @bad Path.join(@repo_root, "nowhere" <> "/concat.json")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CONCAT" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a concatenated-literal uncovered read"
else
  bad "PASSED with a concatenated-literal uncovered read — shape 3 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/concat.json"; then
  ok "names the path the whole <> chain resolved to"
else
  bad "did not name the concatenated path: $out"
fi
if has "$out" "read from: api/test/barkpark/concat_test.exs"; then
  ok "attributes the concatenated read to its file"
else
  bad "did not attribute the concatenated read: $out"
fi
if has "$out" "idiom test-rootconcat: "; then
  ok "reports test-rootconcat as its own idiom"
else
  bad "the concatenated literal has no tag of its own: $out"
fi
# THE SUPPRESSION HALF: the `-root` door must NOT also report the truncated
# prefix. Two rows for one read, one of them wrong, is the false RED this door
# exists to remove — not a smaller version of the blindness.
if has "$out" "UNCOVERED repo-root read: nowhere$"; then
  bad "the -root door ALSO reported the truncated prefix 'nowhere' — a false red: $out"
else
  ok "the truncated prefix 'nowhere' is suppressed on -root, so the site reds ONCE"
fi
# the door is LOAD-BEARING: disabling the `<>` grep must green the same read.
MUT_CONCAT="$TMPROOT/mutant-no-concat.sh"
python3 - "$SCRIPT" "$MUT_CONCAT" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    if 'concats="$(grep -Eoh' in line:
        target = i
        break
assert target is not None, "the shape-3 concat grep was not found — mutation would prove nothing"
indent = lines[target][:len(lines[target]) - len(lines[target].lstrip())]
lines[target] = indent + 'concats=""\n'
open(dst, "w").writelines(lines)
PY
if differs "$MUT_CONCAT" "$SCRIPT"; then
  ok "the concat mutation applied (the <> grep really changed)"
else
  bad "the concat mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CONCAT" bash "$MUT_CONCAT" 2>&1)" && rc=0 || rc=$?
# NOT "the mutant greens": without this door the site still reds — on the
# TRUNCATED PREFIX, which is exactly the pre-fix behaviour and exactly the
# false red the suppression removes. The load-bearing proof is that the REAL
# path stops being reported and the wrong one comes back.
if has "$out" "UNCOVERED repo-root read: nowhere/concat.json"; then
  bad "the deep path was still reported with the <> grep disabled — case 3g proves nothing: $out"
else
  ok "without the <> grep the real path nowhere/concat.json is not reported — shape 3's door is load-bearing"
fi
if has "$out" "UNCOVERED repo-root read: nowhere$"; then
  ok "…and the truncated prefix comes back, which is the pre-fix false red this door removes"
else
  bad "the mutant reported neither path — the fixture is not exercising the -root door at all: $out"
fi
echo

# ── case 3h: SHAPE 5 — SIGIL literals are seen (tags test-sigildir/-sigilcwd) ─
# `~s(../x)`, `~S{…}`, `~c[…]`, `~C<…>`. Every literal grep in list_escapes
# required a double quote, so only `~s"…"` was ever visible. Both resolution
# bases are asserted, because the sigil form is tagged along the SAME base axis
# as the quoted form and a fused tag could not see one base die.
echo "case 3h: SHAPE 5 — sigil literals are seen, tagged test-sigildir/test-sigilcwd"
FX_SIGIL="$TMPROOT/sigil"
make_fixture "$FX_SIGIL" || exit 1
mkdir -p "$FX_SIGIL/nowhere" || exit 1
: >"$FX_SIGIL/nowhere/sigil.json" || exit 1
: >"$FX_SIGIL/nowhere/sigil2.json" || exit 1
: >"$FX_SIGIL/nowhere/sigil3.json" || exit 1
cat >"$FX_SIGIL/api/test/barkpark/sigil_test.exs" <<'EX' || exit 1
  @a Path.expand(~s(../../../nowhere/sigil.json), __DIR__)
  @b Path.expand(~S{../../../nowhere/sigil2.json}, __DIR__)
  @c Path.expand(~c[../../../nowhere/sigil3.json], __DIR__)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_SIGIL" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a sigil-literal uncovered read"
else
  bad "PASSED with a sigil-literal uncovered read — shape 5 is blind: $out"
fi
for want in nowhere/sigil.json nowhere/sigil2.json nowhere/sigil3.json; do
  if has "$out" "UNCOVERED repo-root read: $want"; then
    ok "names the sigil read $want"
  else
    bad "did not name the sigil read $want: $out"
  fi
done
for tag in test-sigildir test-sigilcwd; do
  if has "$out" "idiom $tag: "; then
    ok "reports $tag as its own idiom"
  else
    bad "the sigil form has no $tag tag — a fused count cannot see one base die: $out"
  fi
done
# the door is LOAD-BEARING: dropping the sigil alternation must green it.
MUT_SIGIL="$TMPROOT/mutant-no-sigil.sh"
python3 - "$SCRIPT" "$MUT_SIGIL" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    # Same batching as the opener scan: the literal/sigil grep is one
    # `grep -EoH` over the whole file list in the pre-scan. Strip the sigil
    # arms from THAT alternation, leaving the plain double-quoted arm.
    if 'grep -EoH' in line and '~[sScC]' in line:
        target = i
        break
assert target is not None, "the shape-5 sigil alternation was not found — mutation would prove nothing"
indent = lines[target][:len(lines[target]) - len(lines[target].lstrip())]
lines[target] = indent + 'xargs -0 grep -EoH \'"\\.\\./[^"]*"\' 2>/dev/null |\n'
open(dst, "w").writelines(lines)
PY
if differs "$MUT_SIGIL" "$SCRIPT"; then
  ok "the sigil mutation applied (the literal grep really lost its sigil arms)"
else
  bad "the sigil mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_SIGIL" bash "$MUT_SIGIL" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without the sigil arms the same reads green — shape 5's door is load-bearing"
else
  bad "the sigil fixture redded even with the sigil arms removed — case 3h proves nothing: $out"
fi
echo

# ── case 3i: SHAPE 2 — EXECUTION CWD is seen (tag test-rootexec) ─────────────
# `System.cmd(bin, [args], cd: @root)`. A separate CLASS, not a separate form:
# the read never produces a path literal that anything resolves — the child
# process resolves its arguments against the cwd it was handed. LIVE today at
# api/test/barkpark/pds_door_census_test.exs and pds_elixir_census_test.exs,
# both of which pass command AND arguments as variables, so this case proves
# BOTH halves the way case 3f does: a literal argument is caught, and the two
# real sites are SEEN without being wrongly resolved to a new read.
echo "case 3i: SHAPE 2 — System.cmd(…, cd: anchor) is seen, tagged test-rootexec"
FX_EXEC="$TMPROOT/execcwd"
make_fixture "$FX_EXEC" || exit 1
mkdir -p "$FX_EXEC/nowhere" || exit 1
: >"$FX_EXEC/nowhere/exec.json" || exit 1
cat >"$FX_EXEC/api/test/barkpark/exec_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    System.cmd("cat", ["nowhere/exec.json"], cd: @repo_root)
  end
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_EXEC" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on an execution-cwd uncovered read"
else
  bad "PASSED with an execution-cwd uncovered read — shape 2 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/exec.json"; then
  ok "names the path the child process would have read"
else
  bad "did not name the execution-cwd path: $out"
fi
if has "$out" "read from: api/test/barkpark/exec_test.exs"; then
  ok "attributes the execution-cwd read to its file"
else
  bad "did not attribute the execution-cwd read: $out"
fi
if has "$out" "idiom test-rootexec: "; then
  ok "reports test-rootexec as its own idiom"
else
  bad "the execution-cwd class has no tag of its own: $out"
fi
# the non-path arguments must NOT become reads: `"cat"` resolves to nothing on
# disk, which is what the existence filter is for. A door that reported it
# would red every System.cmd in the tree.
if has "$out" "UNCOVERED repo-root read: cat"; then
  bad "the binary name 'cat' was reported as a repo-root read — the existence filter is not holding: $out"
else
  ok "the non-path argument 'cat' is not reported — the existence filter holds"
fi
# a DECLARED read through the execution-cwd form must stay green
rm -f "$FX_EXEC/api/test/barkpark/exec_test.exs" || exit 1
cat >"$FX_EXEC/api/test/barkpark/exec_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    System.cmd("cat", ["internal/taskboard/tokens_gen.go"], cd: @repo_root)
  end
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_EXEC" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a DECLARED read through the execution-cwd form stays green"
else
  bad "a declared execution-cwd read redded — the door over-reports: $out"
fi
rm -f "$FX_EXEC/api/test/barkpark/exec_ok_test.exs" || exit 1
# sanity against the REAL tree: the live `cd:` sites the task names are seen by
# this door's opener scan and contribute no census row (their command and args
# are variables, not literals).
for site in api/test/barkpark/pds_door_census_test.exs \
  api/test/barkpark/pds_elixir_census_test.exs; do
  if grep -qE 'cd:[[:space:]]*(@?[a-zA-Z_][a-zA-Z0-9_.]*)' "$REAL_ROOT/$site"; then
    ok "the live execution-cwd site in $site still matches what shape 2 scans for"
  else
    bad "the live execution-cwd site in $site no longer matches — the task's claim is stale"
  fi
done
le_rc=0; le_out=$("$SCRIPT" --list-escapes) || le_rc=$?
if [ "$le_rc" != 0 ]; then
  bad "--list-escapes on the real tree exited $le_rc, want 0 — no verdict on its cd: sites"
elif has_line "$(cut -f3 <<<"$le_out" | sort -u)" "test-rootexec"; then
  bad "the real tree unexpectedly resolves an execution-cwd read — declare it or explain it here"
else
  ok "the real tree's cd: sites are seen but resolve to no new read (args are variables, not literals)"
fi
# the door is LOAD-BEARING: dropping the System.cmd arm of the opener grep
# must green the synthetic fixture. That arm is SHARED with shape 6, so the
# mutation removes only the alternation branch, never the whole grep.
cat >"$FX_EXEC/api/test/barkpark/exec_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  def r do
    System.cmd("cat", ["nowhere/exec.json"], cd: @repo_root)
  end
EX
MUT_EXEC="$TMPROOT/mutant-no-exec.sh"
python3 - "$SCRIPT" "$MUT_EXEC" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src).read()
old = "|System\\.(cmd|shell)\\("
assert text.count(old) == 1, "the shape-2 opener arm was not found exactly once — mutation would prove nothing"
open(dst, "w").write(text.replace(old, "", 1))
PY
if differs "$MUT_EXEC" "$SCRIPT"; then
  ok "the execution-cwd mutation applied (the opener grep lost its System.cmd arm)"
else
  bad "the execution-cwd mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_EXEC" bash "$MUT_EXEC" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "without the System.cmd arm the same read greens — shape 2's door is load-bearing"
else
  bad "the exec fixture redded even with the System.cmd arm removed — case 3i proves nothing: $out"
fi
echo

# ── case 3j: SHAPE 7 — the CHAINED anchor, a FALSE RED (tag test-rootchain) ──
# `@sub Path.join(@root, "docs")` then `Path.join(@sub, "api-v1.md")`. Unlike
# every other shape here this was a PRECISION fault, not a blindness: the
# scanner resolved the INTERMEDIATE `docs` and emitted `::error:: UNCOVERED
# repo-root read: docs` even though the real target `docs/api-v1.md` IS
# declared in ELIXIR_TEST_ONLY_PATHS. A required gate that reds for the wrong
# reason costs more than one that misses — so this case asserts the GREEN
# direction first, and the census row that proves the chain was actually
# resolved rather than merely ignored.
echo "case 3j: SHAPE 7 — a chained anchor resolves to the real file, not the intermediate"
FX_CHAIN="$TMPROOT/chain"
make_fixture "$FX_CHAIN" || exit 1
mkdir -p "$FX_CHAIN/docs" "$FX_CHAIN/nowhere" || exit 1
: >"$FX_CHAIN/docs/api-v1.md" || exit 1
: >"$FX_CHAIN/nowhere/chain.json" || exit 1
cat >"$FX_CHAIN/api/test/barkpark/chain_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @sub Path.join(@repo_root, "docs")
  @good Path.join(@sub, "api-v1.md")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CHAIN" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "a chained read landing on a DECLARED file stays green"
else
  bad "a chained read on a declared file redded — the false RED shape 7 names is still live: $out"
fi
if has "$out" "UNCOVERED repo-root read: docs"; then
  bad "still reports the intermediate 'docs' — the precision fault is not fixed: $out"
else
  ok "does not report the intermediate directory as a read"
fi
cens="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CHAIN" "$SCRIPT" --list-escapes)"
if has "$cens" "^docs/api-v1\.md	api/test/barkpark/chain_ok_test\.exs	test-rootchain$"; then
  ok "the census carries docs/api-v1.md tagged test-rootchain — the chain really resolved"
else
  bad "no test-rootchain census row — green here would mean 'ignored', not 'resolved': $cens"
fi
# and the RED direction: a chain landing on an UNDECLARED file must still red,
# naming the deep path rather than the intermediate.
rm -f "$FX_CHAIN/api/test/barkpark/chain_ok_test.exs" || exit 1
cat >"$FX_CHAIN/api/test/barkpark/chain_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @sub Path.join(@repo_root, "nowhere")
  @bad Path.join(@sub, "chain.json")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CHAIN" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on a chained uncovered read"
else
  bad "PASSED with a chained uncovered read — the suppression turned a red into silence: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/chain.json"; then
  ok "names the file the chain resolved to, not the directory"
else
  bad "did not name the chained path: $out"
fi
if has "$out" "idiom test-rootchain: "; then
  ok "reports test-rootchain as its own idiom"
else
  bad "the chained anchor has no tag of its own: $out"
fi
# THE SUPPRESSION IS NARROW, and this is the half that keeps it from becoming a
# laundered baseline: a binding with NOTHING chained off it is a real directory
# read and must still red exactly as it does today.
rm -f "$FX_CHAIN/api/test/barkpark/chain_test.exs" || exit 1
cat >"$FX_CHAIN/api/test/barkpark/unchained_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @dir Path.join(@repo_root, "nowhere")
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CHAIN" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if has "$out" "UNCOVERED repo-root read: nowhere"; then
  ok "a binding nothing is chained off still reds as its own directory read"
else
  bad "the suppression swallowed an UNCHAINED directory read — a false OK: $out"
fi
rm -f "$FX_CHAIN/api/test/barkpark/unchained_test.exs" || exit 1
# the door is LOAD-BEARING in the direction that matters: without the chain
# grep the DECLARED case reds again (the intermediate 'docs' comes back).
cat >"$FX_CHAIN/api/test/barkpark/chain_ok_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @sub Path.join(@repo_root, "docs")
  @good Path.join(@sub, "api-v1.md")
EX
MUT_CHAIN="$TMPROOT/mutant-no-chain.sh"
python3 - "$SCRIPT" "$MUT_CHAIN" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    if 'chains="$(grep -Eoh' in line:
        target = i
        break
assert target is not None, "the shape-7 chain grep was not found — mutation would prove nothing"
indent = lines[target][:len(lines[target]) - len(lines[target].lstrip())]
lines[target] = indent + 'chains=""\n'
open(dst, "w").writelines(lines)
PY
if differs "$MUT_CHAIN" "$SCRIPT"; then
  ok "the chain mutation applied (the chain grep really changed)"
else
  bad "the chain mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_CHAIN" bash "$MUT_CHAIN" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && has "$out" "UNCOVERED repo-root read: docs"; then
  ok "without the chain door the declared read reds on the intermediate 'docs' — shape 7's door is load-bearing"
else
  bad "the declared chained read stayed green with the chain door disabled — case 3j proves nothing (rc=$rc): $out"
fi
rm -f "$FX_CHAIN/api/test/barkpark/chain_ok_test.exs" || exit 1
echo

# ── case 3k: SHAPE 8 — an ATTRIBUTE-INDIRECTED literal is seen ──────────────
# `@mirrors ["nowhere/attr.json"]` + `Path.join(@repo_root, m)`. Every door
# before this one needs the literal AT the call site, so one binding of
# indirection took the read out of the census entirely: MEASURED on 974d3d2cb,
# the attribute form resolved 66 reads and printed OK at rc=0 while the SAME
# read written inline resolved 67 and redded — a false OK inside the REQUIRED
# Elixir gate (task-5a00c588a808f523 / task-c605ea24bbe5066c).
#
# FOUR ARMS, because this door's whole risk is the opposite of blindness:
#   (a) the join form reds and is TAGGED (the positive control — a non-zero
#       test-rootattr count, so the door cannot go vacuous);
#   (b) the `"../…" <> var` expand form reds the same way;
#   (c) the door is LOAD-BEARING — disarm the pre-scan's `I` stream and the
#       same read greens;
#   (d) the ARMING is load-bearing too: the same attribute literals with NO
#       indirect join site in the file must NOT red. A door that reported
#       every attribute literal in every file would be a false-RED machine in
#       a required gate, which costs more than the blindness it removes.
echo "case 3k: SHAPE 8 — an attribute-indirected literal is seen, tagged test-rootattr"
FX_ATTR="$TMPROOT/attr"
make_fixture "$FX_ATTR" || exit 1
mkdir -p "$FX_ATTR/nowhere" || exit 1
: >"$FX_ATTR/nowhere/attr.json" || exit 1
cat >"$FX_ATTR/api/test/barkpark/attr_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @mirrors [
    "nowhere/attr.json"
  ]
  def read_all, do: Enum.map(@mirrors, fn m -> File.read!(Path.join(@repo_root, m)) end)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ATTR" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) on an attribute-indirected uncovered read"
else
  bad "PASSED with an attribute-indirected uncovered read — shape 8 is blind: $out"
fi
if has "$out" "UNCOVERED repo-root read: nowhere/attr.json"; then
  ok "names the path the attribute held"
else
  bad "did not name the attribute-held path: $out"
fi
if has "$out" "read from: api/test/barkpark/attr_test.exs"; then
  ok "attributes the indirected read to its file"
else
  bad "did not attribute the indirected read: $out"
fi
# THE POSITIVE CONTROL: the tag must actually carry a count. `test-rootattr: 0`
# next to a red would mean some OTHER door caught this and shape 8 measured
# nothing — the vacuous pass this case exists to refuse.
if has "$out" "idiom test-rootattr: [1-9]"; then
  ok "test-rootattr resolved a non-zero count — the door itself saw the read"
else
  bad "test-rootattr is zero (or missing) while the read redded — shape 8 proved nothing: $out"
fi
# ARM (b): the `Path.expand("../…" <> var, __DIR__)` form of the same fault.
FX_ATTRC="$TMPROOT/attrconcat"
make_fixture "$FX_ATTRC" || exit 1
mkdir -p "$FX_ATTRC/nowhere" || exit 1
: >"$FX_ATTRC/nowhere/attr.json" || exit 1
cat >"$FX_ATTRC/api/test/barkpark/attrconcat_test.exs" <<'EX' || exit 1
  @mirrors ["nowhere/attr.json"]
  def read_all, do: Enum.map(@mirrors, fn rel -> File.read!(Path.expand("../../../" <> rel, __DIR__)) end)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ATTRC" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && has "$out" "UNCOVERED repo-root read: nowhere/attr.json"; then
  ok "the \"../..\" <> var expand form reds on the same read"
else
  bad "the concatenated-prefix expand form did not red (rc=$rc): $out"
fi
# ARM (c): LOAD-BEARING. Disarm the pre-scan's `I` stream — the rows still get
# collected, but under a tag nothing drains — and the same read must green.
MUT_ATTR="$TMPROOT/mutant-no-indirect.sh"
python3 - "$SCRIPT" "$MUT_ATTR" <<'PY' || exit 1
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().splitlines(keepends=True)
target = None
for i, line in enumerate(lines):
    if "awk -v t=I " in line:
        target = i
        break
assert target is not None, "the shape-8 `I` pre-scan stream was not found — mutation would prove nothing"
lines[target] = lines[target].replace("awk -v t=I ", "awk -v t=Z ")
open(dst, "w").writelines(lines)
PY
if differs "$MUT_ATTR" "$SCRIPT"; then
  ok "the indirect-join mutation applied (the I stream really changed)"
else
  bad "the indirect-join mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ATTR" bash "$MUT_ATTR" 2>&1)" && rc=0 || rc=$?
if has "$out" "UNCOVERED repo-root read: nowhere/attr.json"; then
  bad "the indirected read was still reported with the I stream disarmed — case 3k proves nothing: $out"
else
  ok "without the I stream the read goes dark again — shape 8's door is load-bearing"
fi
# ARM (d): the ARMING is load-bearing. Same attribute, NO indirect join site.
FX_ATTRQ="$TMPROOT/attrquiet"
make_fixture "$FX_ATTRQ" || exit 1
mkdir -p "$FX_ATTRQ/nowhere" || exit 1
: >"$FX_ATTRQ/nowhere/attr.json" || exit 1
cat >"$FX_ATTRQ/api/test/barkpark/attrquiet_test.exs" <<'EX' || exit 1
  @repo_root Path.expand("../../..", __DIR__)
  @mirrors ["nowhere/attr.json"]
  def names, do: @mirrors
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_ATTRQ" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ] && ! has "$out" "UNCOVERED repo-root read: nowhere/attr.json"; then
  ok "an attribute with NO indirect join site stays quiet — no false red"
else
  bad "shape 8 redded on an attribute nothing joins (rc=$rc) — a false red in a required gate: $out"
fi
echo

# ── case 4: THE UNTRACKED CASE — the measured vacuous pass ──────────────────
# Same mutation, but inside a real git repo where the offending fixture is
# present on disk and NOT tracked. A `git ls-files` enumeration reports clean
# here; a working-tree enumeration reds.
echo "case 4: an uncovered read in an UNTRACKED file still reds"
FX2="$TMPROOT/untracked"
make_fixture "$FX2" || exit 1
git -C "$FX2" init -q || exit 1
git -C "$FX2" add -A >/dev/null 2>&1 || exit 1
git -C "$FX2" -c user.email=t@t -c user.name=t commit -qm base >/dev/null 2>&1 || exit 1
mkdir -p "$FX2/nowhere" || exit 1
: >"$FX2/nowhere/secret.json" || exit 1
cat >"$FX2/api/test/barkpark/untracked_escape_test.exs" <<'EX' || exit 1
  @bad Path.expand("../../../nowhere/secret.json", __DIR__)
EX
# sanity: the fixture really is invisible to git
if git -C "$FX2" ls-files --error-unmatch api/test/barkpark/untracked_escape_test.exs >/dev/null 2>&1; then
  bad "fixture setup wrong — the mutation file is TRACKED, so this case proves nothing"
else
  ok "fixture is genuinely untracked (git ls-files does not see it)"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX2" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) — the working-tree scan sees untracked code"
else
  bad "PASSED on an untracked uncovered read — this is the git ls-files vacuous pass (D31)"
fi
if has "$out" "read from: api/test/barkpark/untracked_escape_test.exs"; then
  ok "attributes the read to the untracked file"
else
  bad "did not attribute the untracked read: $out"
fi
echo

# ── case 5: a neutered scanner reds on the floor, never reports clean ───────
echo "case 5: the min-escapes floor catches a neutered scanner"
FX3="$TMPROOT/thin"
mkdir -p "$FX3/api/lib" "$FX3/api/test" "$FX3/design" || exit 1
: >"$FX3/design/status-manifest.json" || exit 1
cat >"$FX3/api/test/one_test.exs" <<'EX' || exit 1
  @a Path.expand("../../design/status-manifest.json", __DIR__)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX3" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) when the population collapses below the floor"
else
  bad "reported CLEAN with 1 read — a neutered scanner would pass"
fi
if has "$out" "SCANNER is broken, not the repo clean"; then
  ok "says the scanner is broken, not that the repo is clean"
else
  bad "wrong diagnosis: $out"
fi
# and the floor is NOT overridable outside the harness
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX3" ELIXIR_ESCAPE_IDIOM_MIN='test-dir	0
test-cwd	0
lib-dir	0
lib-cwd	0' "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "ELIXIR_ESCAPE_IDIOM_MIN in the environment cannot lower the floors"
else
  bad "the floors were lowered by an env var — that is a one-line CI bypass"
fi
echo

# ── case 5b: THE PARTIAL BLINDING — one door goes dark, on the REAL tree ────
# This is the case the old whole-population floor could not have: it never
# exercised anything but a TOTAL collapse (case 5's one-read fixture), so it
# certified a floor that could not fire on the failure its own comment named.
#
# Measured on origin/main at the time this case was written: deleting `api/test`
# from list_escapes' `find` — ONE WORD — collapsed the census 29 -> 11, a 62%
# loss of scanner coverage, and the ratchet printed `OK` and exited 0 inside the
# REQUIRED Elixir gate. The surviving api/lib reads alone cleared the old floor
# of 8. So the mutation is applied to a COPY of the real script and run against
# the REAL repository: a partially-blinded scanner must red, and it must accuse
# itself rather than the repo.
echo "case 5b: blinding ONE door (api/test) reds on the real tree"
MUT="$TMPROOT/mutant-no-api-test.sh"
sed 's|find api/lib api/test|find api/lib|' "$SCRIPT" >"$MUT" || exit 1
if differs "$MUT" "$SCRIPT"; then
  ok "the mutation applied (the find in list_escapes really changed)"
else
  bad "the mutation did NOT apply — this case would prove nothing"
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$REAL_ROOT" bash "$MUT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) when the api/test door goes blind"
else
  bad "a scanner that lost api/test reported CLEAN — the exact origin/main defect"
fi
if has "$out" "idiom 'test-dir' resolved only 0 repo-root read"; then
  ok "names the blind door: test-dir"
else
  bad "did not name the blind door: $out"
fi
if has "$out" "idiom 'test-cwd' resolved only 0 repo-root read"; then
  ok "names the blind door: test-cwd"
else
  bad "did not name the blind door: $out"
fi
if has "$out" "SCANNER is broken, not the repo clean"; then
  ok "accuses the scanner, not the repository"
else
  bad "wrong diagnosis: $out"
fi
# …and the surviving door is reported LIVE in the same breath, so the operator
# can see which half went dark instead of guessing.
if has "$out" "idiom lib-dir: "; then
  ok "still reports the surviving door's population"
else
  bad "no per-idiom breakdown to diagnose from: $out"
fi
echo

# ── case 5c: a door with NO floor entry is an unguarded door ────────────────
# The floor table doubles as the idiom inventory. Widening list_escapes' `find`
# without adding a floor would ship a new door that nothing can catch going
# blind, so the tag it emits (`other-*`) must red on sight.
echo "case 5c: a scanner door with no floor entry reds"
MUT2="$TMPROOT/mutant-undeclared-door.sh"
sed 's|find api/lib api/test|find api/lib api/test scripts|' "$SCRIPT" >"$MUT2" || exit 1
FX4="$TMPROOT/newdoor"
make_fixture "$FX4" || exit 1
mkdir -p "$FX4/scripts" || exit 1
cat >"$FX4/scripts/probe.exs" <<'EX' || exit 1
  @a Path.expand("../design/status-manifest.json", __DIR__)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX4" bash "$MUT2" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "exit $rc (non-zero) when the scanner emits an undeclared idiom"
else
  bad "an undeclared door shipped with no floor and the ratchet said OK"
fi
if has "$out" "has no entry in ELIXIR_ESCAPE_IDIOM_MIN"; then
  ok "names the unguarded door"
else
  bad "did not name the unguarded door: $out"
fi
echo

# ── case 6: --match, the predicate elixir.yml actually dispatches on ────────
echo "case 6: --match agrees with the declared sets"
m() { "$SCRIPT" --match "$2" <<<"$1"; }
check_match() {
  local got mrc=0
  got="$(m "$1" "$2")" || mrc=$?
  if [ "$mrc" -eq 0 ] && [ "$got" = "$3" ]; then
    ok "$2: '$1' -> $3"
  else
    bad "$2: '$1' -> $got (rc=$mrc), wanted $3"
  fi
}
check_match "api/lib/barkpark.ex" compile true
check_match "design/status-manifest.json" compile true
check_match ".github/workflows/elixir.yml" compile true
check_match "scripts/elixir-path-escape-check.sh" compile true
check_match "docs/ops/merge-gates.md" compile false
# BOTH FLIPPED TO true 2026-09-13 (task-4c9c1682f5ba5c7a), and the flip is the
# fact, not a fixture repair: merge-gates.md and README.md are now DECLARED in
# ELIXIR_TEST_ONLY_PATHS because they carry byte caps in
# scripts/check-doc-budgets.sh, and api/test/barkpark/doc_budget_cap_test.exs
# enforces those caps from the required `Elixir gate`. A capped doc that does not
# dispatch the test job would skip the only gate that can refuse it.
check_match "docs/ops/merge-gates.md" test true
check_match "README.md" test true
# The DOC negative specimen the two above used to be. SETUP.md carries no cap, so
# it stays out — which is what proves the doc entries are EXACT FILES and not a
# `docs/**` tree that would dispatch the whole suite on every documentation PR.
check_match "docs/setup/SETUP.md" test false
check_match "web/src/app/page.tsx" test false
check_match "internal/taskboard/components.go" test true
check_match "internal/taskboard/components.go" compile false
check_match "internal/chat/testdata" test true
check_match "docs/openapi.json" test true
check_match "docs/api-v1.md" test true
check_match "docs/api/error-codes.md" test true
# exact-file entries must not match by prefix
check_match "docs/openapi.json.bak" test false
check_match "scripts/async_env_seam_scan.exs.orig" test false
# ── the cloud/test coupling: DECLARED, because the census cannot see it ─────
# The api suite's async-env-seam guard
# (api/test/barkpark/async_global_seam_guard_test.exs) scans cloud/test at
# RUNTIME, through a third file it `Code.require_file`s, so no `"../…"`
# literal in api/test reveals the read and --list-escapes is STRUCTURALLY
# blind to it — measured on origin/main: 38 census paths, zero containing
# `cloud/`, while a cloud/test-only change dispatched `--match test -> false`
# on a suite it is able to RED. Case 3/3b cannot cover this: they prove the
# ratchet reds on a read the census SEES. These arms are therefore the only
# thing standing between a deleted `cloud/test/**` entry and a silent return
# to that hole.
check_match "cloud/test/barkpark_cloud/accounts_test.exs" test true
check_match "cloud/test/support/fixtures/account_fixtures.ex" test true
# …and it is a TEST-only read, never a compile one: cloud/test compiles
# nothing the api app links against.
check_match "cloud/test/barkpark_cloud/accounts_test.exs" compile false
# `cloud/` is not blanket-declared — only the root the scanner actually walks.
check_match "cloud/lib/barkpark_cloud/accounts.ex" test false
# THE DECLARATION STAYS DERIVED RATHER THAN DECORATIVE. Read the roots back
# out of the scanner itself: every root it names outside api/ must be
# dispatched on. Narrow `default_roots/0` and this loop stops producing that
# root, retiring the arm together with the coupling — it can never certify a
# root nobody scans. Deriving ZERO roots is itself a failure, or the loop
# would pass vacuously the day the grep stops matching.
seam_scan="$REAL_ROOT/scripts/async_env_seam_scan.exs"
if [ ! -f "$seam_scan" ]; then
  bad "scripts/async_env_seam_scan.exs is missing — the cloud/test declaration cannot be re-derived"
else
  # Tolerating a no-match is LOAD-BEARING and was MEASURED, not dressing. Under
  # this harness's `set -euo pipefail` a grep that matches nothing exits 1, the
  # command substitution inherits it, and the ASSIGNMENT kills the whole
  # harness — the blinded-grep mutation below first produced a run that simply
  # STOPPED after this case's fourth arm, printing no `FAIL` and no tally at
  # all while exiting 1. A red for a reason foreign to what is being tested is
  # the disease this file exists to refuse, and "it exited non-zero" would have
  # been accepted as the mutation proof. Split across two substitutions so the
  # tolerance covers ONLY the grep and pipefail still governs the sed|sort. It
  # tolerates grep's "no match" (1), never its "could not read" (2): a read
  # error is a broken setup, not a blind scanner.
  seam_rc=0
  seam_roots="$(grep -Eoh 'Path\.join\(repo_root\(\),[[:space:]]*"[^"]*"\)' "$seam_scan")" || seam_rc=$?
  [ "$seam_rc" -le 1 ] || { echo "grep could not read $seam_scan (rc=$seam_rc)" >&2; exit 1; }
  seam_roots="$(sed -e 's/.*"\(.*\)")$/\1/' <<<"$seam_roots" | LC_ALL=C sort -u)" || exit 1
  if [ -z "$seam_roots" ]; then
    bad "derived ZERO scan roots from async_env_seam_scan.exs — the derivation went blind and the arms below would pass vacuously"
  else
    ok "derived seam-scan roots from the scanner: $(tr '\n' ' ' <<<"$seam_roots")"
    while IFS= read -r seam_root; do
      [ -n "$seam_root" ] || continue
      case "$seam_root" in api | api/*) continue ;; esac
      check_match "$seam_root/probe_test.exs" test true
    done <<EOF
$seam_roots
EOF
  fi
fi
# ── Cost meter entries (2026-09-11, pds-w49-meter-ci-decision) ─
# METER.md §6 decided that `tooling/cost-meter/meter.py` is to be WIRED, and
# named the only blocking route: these declarations plus
# api/test/barkpark/pds_meter_rider_test.exs, riding the required `Elixir gate`.
# A workflow-level `on: paths:` filter is refused as the venue (S4: such a
# workflow can never be required), so if these arms stop passing the instrument
# is back to where wave 48 found it — correct, fast, and run by nothing.
#
# DERIVED FROM THE RIDER, NOT PINNED HERE. Every `"../../../tooling/…"` literal
# in the rider is a read `--list-escapes` resolves and `--check` demands be
# dispatched; this loop asserts the OTHER half — that the dispatcher answers
# true for each. Add a read to the rider without declaring it and case 3 reds;
# declare it and this loop starts covering it, with no edit here. Deriving ZERO
# literals is itself a failure, or the loop passes vacuously the day the grep
# stops matching.
rider="$REAL_ROOT/api/test/barkpark/pds_meter_rider_test.exs"
if [ ! -f "$rider" ]; then
  bad "api/test/barkpark/pds_meter_rider_test.exs is missing — meter.py is wired to nothing again"
else
  # The rc capture covers ONLY the grep, for the reason the seam-scan block
  # above records at length: under `set -euo pipefail` a non-matching grep in a
  # command substitution kills the harness mid-case with no tally. A read
  # error (rc 2) still stops the run.
  meter_rc=0
  meter_lits="$(grep -Eoh '"\.\./\.\./\.\./tooling/cost-meter/[^"]*"' "$rider")" || meter_rc=$?
  [ "$meter_rc" -le 1 ] || { echo "grep could not read $rider (rc=$meter_rc)" >&2; exit 1; }
  meter_lits="$(sed -e 's/^"\.\.\/\.\.\/\.\.\///' -e 's/"$//' <<<"$meter_lits" | LC_ALL=C sort -u)" || exit 1
  # EXISTENCE-FILTERED, MIRRORING THE CENSUS. `list_escapes` discards a literal
  # that resolves to nothing on disk, so a path-shaped string in the rider's
  # moduledoc is not a read and must not be required to dispatch. MEASURED: an
  # `…`-elided path inside a prose heading reded this loop for a reason foreign
  # to what it measures, while `--check` correctly ignored it. Filtering here
  # keeps the two halves asking the same question.
  meter_real=""
  while IFS= read -r meter_path; do
    [ -n "$meter_path" ] || continue
    [ -e "$REAL_ROOT/$meter_path" ] || continue
    meter_real="$meter_real$meter_path
"
  done <<EOF
$meter_lits
EOF
  meter_lits="$meter_real"
  if [ -z "$meter_lits" ]; then
    bad "derived ZERO tooling/cost-meter reads from the rider — the arms below would pass vacuously"
  else
    ok "derived meter reads from the rider: $(tr '\n' ' ' <<<"$meter_lits")"
    while IFS= read -r meter_path; do
      [ -n "$meter_path" ] || continue
      check_match "$meter_path" test true
    done <<EOF
$meter_lits
EOF
  fi
fi
# The corpus is declared as a TREE on purpose: the change that rotted METER.md
# was an ADDED envelope, and an added file has no name this list could have
# carried in advance. The literal below is deliberately a filename that does
# not exist.
check_match "tooling/cost-meter/results/a-duel-not-yet-run--A--1.agent.json" test true
# TEST-only, never compile: nothing in api/ links against the instrument.
check_match "tooling/cost-meter/meter.py" compile false
check_match "tooling/cost-meter/results/a-duel-not-yet-run--A--1.agent.json" compile false
# FOUR DECLARATIONS, not `tooling/**` and not `tooling/cost-meter/**`. The
# neighbours below are in the same directory and must stay OUT — a PR touching
# only them has no business paying for the full Elixir suite.
check_match "tooling/cost-meter/fixtures/README.md" test false
check_match "tooling/cost-meter/count_tokens_calibrate.py" test false
check_match "tooling/cost-meter/test_meter.py" test false
check_match "tooling/grip/ledger/some-note.md" test false
# exact-file entries must not match by prefix (the sibling arms above)
check_match "tooling/cost-meter/meter.py.bak" test false
check_match "tooling/cost-meter/METER.md.orig" test false
# Every compile path is also a test path. The invariant belongs to the SETS,
# not to any `needs` edge between the jobs: compile ⊆ test must hold however
# the graph is wired. elixir.yml's dispatcher asserts it at runtime and hard-
# fails ("compile=true but test=…"), so a set edit that broke containment would
# deadlock every api/** PR rather than mis-dispatch one. Proven statically here
# so that failure lands in the harness instead of on a stranger's PR.
cs_rc=0; compile_set=$("$SCRIPT" --print-set compile) || cs_rc=$?
if [ "$cs_rc" != 0 ] || [ -z "$compile_set" ]; then
  bad "--print-set compile exited $cs_rc with $(printf '%s' "$compile_set" | wc -c | tr -d ' ') bytes, want 0 and a nonempty set — compile ⊆ test unchecked"
else
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    probe="${g%/\*\*}"
    case "$g" in */'**') probe="$probe/probe.txt" ;; esac
    check_match "$probe" test true
  done <<EOF
$compile_set
EOF
fi
echo

# ── case 6b: a glob-consumed family is dispatched WHOLE ────────────────────
# task-ac7392fa242a09ef. The sets used to name nine `scripts/pds-*` files one
# at a time while scripts/pds-door-census.sh — the program
# api/test/barkpark/pds_door_census_test.exs shells — enumerates
# `scripts/pds-*.sh` / `scripts/pds-*.exs` / `tooling/pds/*.mjs` from the tree.
# deploy #19577 added the tenth file, the dispatcher answered `test=false`,
# mix-test SKIPPED and the required `Elixir gate` reported SUCCESS over zero
# tests (run 35532446963) while that same test reddened main's push arm.
#
# EVERY ARM HERE PROBES A PATH THAT IS NOT ON DISK. Asking about a file the
# tree already holds is the assertion a nine-file hand list passes, which is
# how the hole survived: the dispatcher answers about a RULE, not about a
# directory listing, and only an absent member can tell the two apart.
#
# DERIVED, never typed: the families come back out of `--print-families`, so
# retiring a program retires its arms and no arm can certify a family nobody
# enumerates. Deriving ZERO is itself a failure — the loop would otherwise
# pass vacuously the day the extractor goes blind.
echo "case 6b: glob-consumed families are dispatched whole"
fams_rc=0
fams="$("$SCRIPT" --print-families 2>/dev/null)" || fams_rc=$?
if [ "$fams_rc" -ne 0 ]; then
  bad "--print-families exited $fams_rc — the families cannot be derived and every arm below would pass vacuously"
elif [ -z "$fams" ]; then
  bad "derived ZERO glob-consumed families — the derivation went blind and every arm below would pass vacuously"
else
  nfam=0
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    prog="${row%%	*}"
    fam="${row#*	}"
    nfam=$((nfam + 1))
    probe="$(sed -e 's,\*\*,zz-harness-absent-member,g' -e 's,\*,zz-harness-absent-member,g' <<<"$fam")" || exit 1
    prc=0
    pans="$(m "$probe" test)" || prc=$?
    if [ -e "$REAL_ROOT/$probe" ]; then
      bad "$fam: the probe member $probe EXISTS on disk — this arm would prove nothing"
    elif [ "$prc" -eq 0 ] && [ "$pans" = true ]; then
      ok "$fam (enumerated by $prog): an absent member $probe -> test true"
    else
      bad "$fam (enumerated by $prog): an absent member $probe -> test FALSE ('$pans', rc=$prc) — the family is only partially declared"
    fi
  done <<EOF
$fams
EOF
  ok "derived $nfam family row(s) from the programs themselves"
fi
# THE INCIDENT'S OWN PATHS, named because a class that cannot reproduce its
# founding case is a class nobody checked. Both are real scripts/pds-* names;
# the first landed in #19577 and matched NOTHING on 97271476d.
check_match "scripts/pds-secret-scan_test.sh" test true
check_match "scripts/pds-zz-new.sh" test true
check_match "scripts/pds-zz-new.exs" test true
check_match "tooling/pds/zz-new.mjs" test true
# …and the family is a FAMILY, not a licence for the tree it lives in. A
# scripts/ path no api test consumes must still skip the suite, or the fix has
# bought coverage by dispatching everything, which is the over-inclusion the
# templates/** and tooling/** notes in the ratchet refuse.
check_match "scripts/deploy-rebuild.sh" test false
check_match "scripts/which-gates.sh" test false
check_match "tooling/cost-meter/zz-unrelated.txt" test false
# The `*` is single-segment: it must not eat a `/`.
check_match "scripts/pds-nested/inner.sh" test false
echo

# ── case 6c: the derivation cannot silently go empty ───────────────────────
# Two different failures, deliberately given two different answers, because
# conflating them is what a first cut of this got wrong:
#
# (a) PROGRAMS READ, ZERO FAMILIES — the extractor rotted. Nothing survives
#     this: every mode exits 2 before it can answer. Mutated by blinding the
#     enumeration-verb regex, the one line between the credited families and
#     the unfiltered form that swallowed `scripts/**` out of the ratchet's own
#     prose.
# (b) THE PRODUCTION SHAPE. elixir.yml runs the PINNED script out of
#     `$RUNNER_TEMP/elixir-dispatcher-pinroot` — a directory holding exactly one
#     file — with its CWD on the head checkout. The families must still derive
#     there, or the fix is inert in the only place it ships. Asserted with the
#     absent member, not an on-disk one.
# (c) NO PROGRAM TO READ AT ALL — a fixture tree. `--check` REFUSES (it only
#     ever runs against the real checkout, from elixir.yml's unfiltered
#     path-escape job), while `--match` says so on stderr and contributes no
#     derived half. Forcing `true` here instead would make every dispatcher
#     fixture below answer `test=true` for a docs-only diff, i.e. certify the
#     shim can never skip — a green bought by measuring nothing.
echo "case 6c: a blind derivation refuses rather than answering quietly"
BLINDDIR="$TMPROOT/blind"
mkdir -p "$BLINDDIR" || exit 1
sed -e "s|^ELIXIR_FAMILY_ENUM_VERBS=.*|ELIXIR_FAMILY_ENUM_VERBS='zzzz-no-such-verb-zzzz'|" \
  "$SCRIPT" >"$BLINDDIR/blinded.sh" || exit 1
if ! grep -q "zzzz-no-such-verb-zzzz" "$BLINDDIR/blinded.sh"; then
  bad "could not blind ELIXIR_FAMILY_ENUM_VERBS — the mutation did not apply and (a) would be vacuous"
else
  out="$(ELIXIR_FAMILY_ROOT="$REAL_ROOT" bash "$BLINDDIR/blinded.sh" --match test <<<'api/lib/barkpark.ex' 2>&1)" && rc=0 || rc=$?
  if [ "${rc:-0}" = 2 ]; then
    ok "(a) a blinded extractor exits 2 rather than answering"
  else
    bad "(a) a blinded extractor exited ${rc:-0} and answered '$out'"
  fi
  if has "$out" "ZERO path families derived"; then
    ok "(a) names the blindness"
  else
    bad "(a) did not name the blindness: $out"
  fi
fi
# (b) the pin root, built exactly as elixir.yml builds it, run from the real
#     checkout — the shipped invocation.
PINROOT="$TMPROOT/pinroot"
rm -rf "$PINROOT" || exit 1
mkdir -p "$PINROOT/scripts" || exit 1
cp "$SCRIPT" "$PINROOT/scripts/elixir-path-escape-check.sh" || exit 1
out="$(cd "$REAL_ROOT" && bash "$PINROOT/scripts/elixir-path-escape-check.sh" --match test <<<'scripts/pds-zz-new.sh' 2>&1)" && rc=0 || rc=$?
if [ "$out" = true ]; then
  ok "(b) the PINNED script, run from the checkout, still dispatches an absent family member"
else
  bad "(b) the pinned script answered '$out' (rc=${rc:-0}) — the fix is inert in the shipped invocation"
fi
# (c) a tree with no declared program in it.
NOPROG="$TMPROOT/noprog"
rm -rf "$NOPROG" || exit 1
mkdir -p "$NOPROG/scripts" || exit 1
out="$(ELIXIR_FAMILY_ROOT="$NOPROG" bash "$SCRIPT" --match test <<<'docs/setup/SETUP.md' 2>&1)" && rc=0 || rc=$?
if has "$out" "NO declared program found under"; then
  ok "(c) --match names a family root it cannot derive from"
else
  bad "(c) degraded without naming the reason: $out"
fi
out="$(ELIXIR_FAMILY_ROOT="$NOPROG" bash "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "${rc:-0}" != 0 ]; then
  ok "(c) --check refuses a family root it can derive nothing from (exit ${rc:-0})"
else
  bad "(c) --check PASSED against a tree it could derive nothing from — vacuous"
fi
echo

# ── case 6e: the FAMILY arm's verdict is the PROCESS exit ─────────────────
# task-92a213f01ca30817. Every family case above asks `--match` / `--print-*`
# a question and reads the ANSWER; none runs `--check` far enough to reach the
# family arm's `exit 1`, so flipping it to `exit 0` kept this harness green
# while the REQUIRED Elixir gate would certify a family dispatched in part.
# Same idiom as PR #13405 / #20180: RE-EXEC THE WHOLE PROGRAM and assert the
# PROCESS exit. The plant is the ratchet's own recorded mutation (see THE
# FAMILY ARM in the script): a copy of "$SCRIPT" whose set_globs no longer
# appends the derived half. It must exit 1 naming the family and must NOT red
# on the census arm first (or the exit would be the wrong arm's); the pristine
# script under the same env must exit 0. The copy is made FROM "$SCRIPT", so a
# disarmed family exit in the file under test is inherited by the plant.
echo "case 6e: the family arm's verdict is the process exit (whole program)"
FAMX="$TMPROOT/famexit"
mkdir -p "$FAMX" || exit 1
sed -e 's/^        derived_family_globs$/        :/' "$SCRIPT" >"$FAMX/no-derived-half.sh" || exit 1
if ! differs "$SCRIPT" "$FAMX/no-derived-half.sh"; then
  bad "(6e) the plant did not apply — set_globs carries no derived_family_globs line to drop, so the arm would be vacuous"
else
  out="$(ELIXIR_PATH_ESCAPE_ROOT="$REAL_ROOT" ELIXIR_FAMILY_ROOT="$REAL_ROOT" bash "$FAMX/no-derived-half.sh" 2>&1)" && rc=0 || rc=$?
  if [ "${rc:-0}" = 1 ] && has "$out" "UNDECLARED glob-consumed family" && ! has "$out" "UNCOVERED repo-root read"; then
    ok "(6e) planted: the derived half dropped -> --check exits 1 from the FAMILY arm, naming the family"
  else
    bad "(6e) planted: --check exited ${rc:-0}; family named: $(has "$out" "UNDECLARED glob-consumed family" && echo yes || echo no); census arm red first: $(has "$out" "UNCOVERED repo-root read" && echo yes || echo no)"
  fi
fi
out="$(ELIXIR_PATH_ESCAPE_ROOT="$REAL_ROOT" ELIXIR_FAMILY_ROOT="$REAL_ROOT" bash "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "${rc:-0}" = 0 ]; then
  ok "(6e) removed: the pristine script under the same env exits 0"
else
  bad "(6e) removed: the pristine script under the same env exited ${rc:-0} — the planted red above is not the plant's alone: $(grep -m3 '::error::' <<<"$out" | tr '\n' ' ')"
fi
echo

# ── case 6d: the two halves of the test set answer different questions ─────
# WHY THIS EXISTS, AND IT IS AN INCIDENT AND NOT A STYLE. When case 6b's
# derivation landed, `--match test` began answering `true` for every member of
# `scripts/pds-*.{sh,exs}` and `tooling/pds/*.mjs`. scripts/pds-door-census.sh
# reads that answer as its leg B and its DEAD-DECLARATION class means "somebody
# TYPED this path into a list and no ExUnit case executes it" — so 43
# ledger-disposed instruments were reclassified DEAD-DECLARATION in one commit
# and every one of their dispositions then read as ORPHANED, five arms of
# api/test/barkpark/pds_door_census_test.exs red. The set did not become wrong;
# it started answering a QUESTION its consumer was not asking. `--literal` is
# the narrow half, and these arms are what keeps the two from re-merging.
echo "case 6d: --literal is the typed half, the bare form is the dispatched whole"
ml() { "$SCRIPT" --match "$2" --literal <<<"$1"; }
check_literal() {
  # $1 path, $2 want-whole, $3 want-literal
  local gw gl wrc=0 lrc=0
  gw="$(m "$1" test)" || wrc=$?
  gl="$(ml "$1" test)" || lrc=$?
  if [ "$wrc" -eq 0 ] && [ "$lrc" -eq 0 ] && [ "$gw" = "$2" ] && [ "$gl" = "$3" ]; then
    ok "'$1' -> whole=$2 literal=$3"
  else
    bad "'$1' -> whole=$gw (rc=$wrc) literal=$gl (rc=$lrc), wanted whole=$2 literal=$3"
  fi
}
# A FAMILY MEMBER NOBODY TYPED: gated, and NOT a typed declaration. This is the
# row the census must not call DEAD-DECLARATION. It is an ABSENT path on
# purpose — asking about a file the tree already holds is the assertion a hand
# list passes too.
check_literal "scripts/pds-zz-new.sh" true false
check_literal "tooling/pds/zz-new.mjs" true false
# A TYPED ENTRY: identical under both halves, which is what makes the arm above
# a discriminator rather than a blanket `literal=false`.
check_literal "api/lib/barkpark.ex" true true
# A PATH IN NEITHER HALF stays false under both — the narrow half is a subset,
# never an independent set that could answer true where the whole set says no.
check_literal "scripts/deploy-rebuild.sh" false false
# THE FLAG IS NOT A NO-OP, ASSERTED AS A SET DIFFERENCE AND NOT AS ONE PATH:
# --print-set test --literal must be a STRICT subset of --print-set test, and
# the difference must be exactly what --print-families derived. A --literal that
# silently kept the derived half would pass every check_literal above only if
# every probe were typed; this arm reds even then.
# FILES, NOT PROCESS SUBSTITUTION: bash 3.2 — what macOS ships and therefore
# what the local gate runs — segfaults on `<(...)` inside a command
# substitution, and that is a RUN-time crash, not a parse error.
"$SCRIPT" --print-set test | LC_ALL=C sort -u >"$TMPROOT/set-whole.txt"
"$SCRIPT" --print-set test --literal | LC_ALL=C sort -u >"$TMPROOT/set-literal.txt"
"$SCRIPT" --print-families | cut -f2 | LC_ALL=C sort -u >"$TMPROOT/set-families.txt"
fam_set="$(cat "$TMPROOT/set-families.txt")"
only_lit="$(comm -23 "$TMPROOT/set-literal.txt" "$TMPROOT/set-whole.txt")"
diff_set="$(comm -13 "$TMPROOT/set-literal.txt" "$TMPROOT/set-whole.txt")"
if [ -n "$only_lit" ]; then
  bad "--literal returned globs the whole set does not contain: $only_lit"
elif [ -z "$diff_set" ]; then
  bad "--literal and the bare form returned the SAME set — the flag is a no-op and the census's leg B halves are still one thing"
elif [ "$diff_set" = "$fam_set" ]; then
  ok "whole - literal == the derived families exactly ($(printf '%s\n' "$fam_set" | wc -l | tr -d ' ') glob(s))"
else
  bad "whole - literal is not the derived family set. difference: $(printf '%s' "$diff_set" | tr '\n' ' ') / families: $(printf '%s' "$fam_set" | tr '\n' ' ')"
fi
# AND AN UNKNOWN FLAG IN THAT SLOT REFUSES. It printed its complaint to stderr
# and then answered `false` with rc=0 the first time this was written: the
# refusal lived in a command substitution, i.e. a subshell, whose exit status
# the caller discarded. A refusal that still answers is worse than none.
out="$("$SCRIPT" --match test --bogus <<<'api/lib/barkpark.ex' 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "an unknown flag after --match SET exits $rc"
else
  bad "an unknown flag after --match SET answered '$out' with rc=0"
fi
echo

# ── case 7: a bad set name is an error, not a silent false ──────────────────
echo "case 7: an unknown set name errors"
out="$("$SCRIPT" --match nonsense <<<'api/x' 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then ok "exit $rc on an unknown set"; else bad "unknown set returned '$out' instead of failing"; fi
out="$("$SCRIPT" --bogus-flag 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then ok "exit $rc on an unknown flag"; else bad "unknown flag silently accepted"; fi
echo

# ── case 8: elixir.yml's structural invariants ─────────────────────────────
# These are the ones a reviewer's eye slides over and a required-check spec
# cannot recover from. Asserted mechanically, against the real file.
echo "case 8: elixir.yml structural invariants"
WF="$TMPROOT/elixir.yml"  # the full round; draft-round-check.sh judges the draft rule
bash "$REAL_ROOT/scripts/draft-round-check.sh" --without "$REAL_ROOT/.github/workflows/elixir.yml" >"$WF" || exit 1
if [ ! -f "$WF" ]; then
  bad "elixir.yml not found at $WF"
else
  # Written to a file, not captured inline: bash 3.2 (macOS, and therefore the
  # local gate) mis-parses a heredoc inside a command substitution.
  #
  # The emitter itself is a FILE rather than an inline heredoc so the mutation
  # proof below can run the very same code over deliberately-broken copies of
  # elixir.yml. A detector that is never pointed at a broken input has not been
  # shown to detect anything.
  FACTS="$TMPROOT/elixir-yml-facts.txt"
  EMIT="$TMPROOT/emit-elixir-yml-facts.py"
  cat >"$EMIT" <<'PY' || exit 1
import re, sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
out = open(sys.argv[2], "w")
on = wf.get(True, wf.get("on"))            # PyYAML parses bare `on:` as True
jobs = wf["jobs"]
def emit(k, v): out.write(f"{k}={v}\n")
# D18: a workflow-level paths filter deadlocks any required name pointing here.
emit("workflow_paths", any(
    isinstance(v, dict) and ("paths" in v or "paths-ignore" in v)
    for v in (on or {}).values()))
agg = jobs.get("elixir-gate", {})
emit("agg_present", bool(agg))
emit("agg_matrix", "strategy" in agg and "matrix" in agg.get("strategy", {}))
emit("agg_if", str(agg.get("if")).strip())
emit("agg_name", agg.get("name"))
emit("agg_needs", ",".join(agg.get("needs", [])))
# continue-on-error jobs must never appear in the aggregator's needs set:
# needs.<job>.result reads `success` for a FAILED continue-on-error job.
coe = [n for n, j in jobs.items() if j.get("continue-on-error") is True]
emit("coe_jobs", ",".join(sorted(coe)))
emit("coe_in_needs", ",".join(sorted(set(coe) & set(agg.get("needs", [])))))
# THE POST-VERDICT CATEGORY, same shape as scripts/cloud-path-escape-check.test.sh
# and scripts/security-gate-shape.test.sh. Exactly one kind of blocking job
# legitimately cannot live in `needs`: a reporter that runs AFTER the aggregator
# concluded, to carry main's own red to a human. Wiring it in is not a trade-off,
# it is a CYCLE (elixir-gate -> reporter -> elixir-gate) and GitHub refuses to
# load it.
#
# A PREDICATE, NOT A SKIP LIST — a named exemption goes stale the moment a second
# reporter is added, and would also exempt a job that merely borrowed the name.
# Post-verdict iff ALL THREE hold: (1) needs == ["elixir-gate"] EXACTLY, so
# `needs` is really the cycle and not a wiring decision somebody declined to
# make; (2) the `if:` starts with an ANCHORED failure() — the loose
# \bfailure\(\) admits `success() || failure()`, a job that runs on EVERY GREEN
# wearing post-verdict clothes; (3) it is NOT continue-on-error, so it keeps its
# own exit-1, which is what the exemption is granted in exchange for. A MUTED
# reporter is named by post_verdict_muted and never exempted.
POST_VERDICT_IF = re.compile(r"^failure\(\)(\s|&|$)")
def post_verdict_shape(j):
    return (list(j.get("needs") or []) == ["elixir-gate"]
            and bool(POST_VERDICT_IF.match(str(j.get("if", "")).strip())))
post_verdict = {n for n, j in jobs.items()
                if post_verdict_shape(j) and j.get("continue-on-error") is not True}
post_verdict_muted = {n for n, j in jobs.items()
                      if post_verdict_shape(j) and j.get("continue-on-error") is True}
emit("post_verdict_jobs", ",".join(sorted(post_verdict)))
emit("post_verdict_muted", ",".join(sorted(post_verdict_muted)))
# …and the mirror hazard, which the allow-set cannot see: a BLOCKING job added
# to elixir.yml but never wired into `needs`. The aggregator cannot judge a job
# nobody told it about, so it would green while that job is red. Post-verdict
# jobs are subtracted — they cannot be in `needs` without a cycle, and they are
# held to the three-part predicate above instead, which is STRICTER, not laxer.
blocking = {n for n, j in jobs.items()
            if j.get("continue-on-error") is not True and n != "elixir-gate"}
emit("blocking_not_in_needs",
     ",".join(sorted(blocking - set(agg.get("needs", [])) - post_verdict)))
# D36 — THE OTHER HALF OF THAT GUARD. `blocking_not_in_needs` proves a job
# reached the aggregator's `needs`. Nothing proved the step body actually
# JUDGES it, and reaching `needs` alone changes nothing: `needs.<job>.result`
# is only consulted if the job is bound to a step env var AND that var is
# passed to `decide`. Measured: add a blocking job, wire it into `needs` and
# into `env:` as R_CEILING but omit its `decide` line, and every fact above is
# byte-identical to a clean tree while the real extracted step body greens at
# EXIT=0 with R_CEILING=failure. So walk the whole chain per job —
#   needs entry -> env var bound to needs.<job>.result -> decide's 2nd argument
# — and name every job that falls out of it. The decide side keys on the
# SECOND positional argument, which is label-independent: the first argument is
# a human label ("changes (dispatcher)") that deliberately does not match the
# job name, so matching on it would be a guard that reds on a rename.
agg_needs = list(agg.get("needs", []))
step = next((s for s in agg.get("steps", []) if "run" in s), {})
var_for = {}
for var, expr in (step.get("env") or {}).items():
    m = re.search(r"needs\.([A-Za-z0-9_.-]+)\.result", str(expr))
    if m:
        var_for[m.group(1)] = var
consumed = set(re.findall(
    r'^\s*decide\s+"[^"]*"\s+"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"',
    step.get("run", ""), re.M))
emit("needs_without_decide",
     ",".join(sorted(j for j in agg_needs if var_for.get(j) not in consumed)))
# Companion cardinalities. An empty difference is only meaningful if the three
# sets it is computed from are populated: a regex that stops matching, or a
# `needs` list read as empty, would report a serene "" forever. These make a
# NEUTERED detector red instead of clean.
emit("needs_count", len(agg_needs))
emit("needs_results_count", len(var_for))
emit("decide_consumes_count", len(consumed))
# ── the allow-set guard never asserted decide()'s THIRD positional ─────────
# `consumed` above only proves a job's result reaches `decide` at all — not
# that it is judged against the RIGHT pole. `decide "path-escape ratchet"
# "${R_ESCAPE}" "${O_COMPILE}"` reaches `decide` exactly as easily as the
# correct "NEVER", and every fact above stays byte-identical between the two:
# `consumed`'s regex only ever captures the SECOND positional. So capture the
# THIRD too, derive what it SHOULD be from the job's own `if:`, and compare.
#
# Derivation: a job with no `if:` at all must be gated NEVER (it always runs,
# so a skip is never legitimate for it). A job whose `if:` is exactly
# `needs.changes.outputs.<X> == 'true'` must be gated on whichever env var the
# aggregator itself binds to `needs.changes.outputs.<X>`. Anything else — a
# compound `if:`, or one that does not reference a dispatcher output at all —
# cannot be derived, and MUST surface as an explicit mismatch rather than
# silently defaulting to NEVER: defaulting there would launder exactly the
# kind of job this guard exists to catch (one gated on something that is not
# a dispatcher output at all).
decide_calls = re.findall(
    r'^\s*decide\s+"([^"]*)"\s+"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"\s+"([^"]*)"',
    step.get("run", ""), re.M)
emit("decide_gates_count", len(decide_calls))
result_var_to_job = {v: k for k, v in var_for.items()}
out_var_for = {}
for var, expr in (step.get("env") or {}).items():
    m = re.search(r"needs\.changes\.outputs\.([A-Za-z0-9_]+)", str(expr))
    if m:
        out_var_for[m.group(1)] = var
# ELIXIR_WAITS_FOR_RATCHET (PR S) adds exactly two forms, and nothing looser:
#  * a dispatcher guard behind `!cancelled() && `, REQUIRED (and the bare form
#    refused) once the job needs more than `changes`: with a bare guard a red
#    `path-escape` would skip the Test shards instead of letting them run;
#  * the deferred ratchet `path-escape-beside`: `if:` exactly TWIN_IF, needs
#    exactly [path-escape], judged against G_TWIN, which the gate's switch sets
#    to NEVER when deferred and 'false' otherwise (`switch_arms` pins it).
BARE_GUARD = r"needs\.changes\.outputs\.([A-Za-z0-9_]+) == 'true'"
LIVE_GUARD = r"\$\{\{ !cancelled\(\) && needs\.changes\.outputs\.([A-Za-z0-9_]+) == 'true' \}\}"
TWIN_IF = "${{ !cancelled() && needs.path-escape.outputs.deferred == 'true' }}"
def needs_of(job):
    n = jobs.get(job, {}).get("needs") or []
    return [n] if isinstance(n, str) else list(n)
def expected_gate(job):
    if_expr = str(jobs.get(job, {}).get("if") or "").strip()
    if if_expr == "":
        return "NEVER"
    m = re.fullmatch(BARE_GUARD, if_expr)
    if m and needs_of(job) != ["changes"]:
        return None   # bare guard behind a second need: a red need skips it
    m = m or re.fullmatch(LIVE_GUARD, if_expr)
    if m:
        var = out_var_for.get(m.group(1))
        if var:
            return "${%s}" % var
    if (job == "path-escape-beside" and if_expr == TWIN_IF
            and needs_of(job) == ["path-escape"]
            and not jobs.get("path-escape", {}).get("if")):
        return "${G_TWIN}"
    return None   # unresolvable — never defaults to NEVER
mismatches = []
for label, second_var, third_val in decide_calls:
    job = result_var_to_job.get(second_var)
    if job is None:
        continue
    want = expected_gate(job)
    if want is None:
        mismatches.append("%s: if: %r is not a recognised dispatcher-output "
                           "guard, got gate=%s"
                           % (job, jobs.get(job, {}).get("if"), third_val))
    elif third_val != want:
        mismatches.append("%s: gate=%s want=%s" % (job, third_val, want))
emit("gate_mismatches", ",".join(mismatches))
disp = jobs.get("changes", {})
emit("dispatcher_if", str(disp.get("if", "")))
emit("dispatcher_matrix", "strategy" in disp)
emit("dispatcher_outputs", ",".join(sorted(disp.get("outputs", {}))))
esc = jobs.get("path-escape", {})
emit("escape_if", str(esc.get("if", "")))
emit("escape_needs", ",".join(esc.get("needs", [])))
for n in ("mix-test", "mix-prod-compile", "validation-perf"):
    emit(f"if::{n}", str(jobs.get(n, {}).get("if", "")))
    emit(f"needs::{n}", ",".join(needs_of(n)))
# ── THE SWITCH (ELIXIR_WAITS_FOR_RATCHET, PR S) ──────────────────────────
# path-escape reads the repository variable ONCE, in its first step, and
# every later step but the verdict step carries the guard; the twin copies the
# steps after its own switch step exactly and never reads the variable.
GUARD = "steps.switch.outputs.deferred != 'true'"
def walk(o):
    if isinstance(o, dict):
        for v in o.values(): yield from walk(v)
    elif isinstance(o, list):
        for v in o: yield from walk(v)
    elif isinstance(o, str):
        yield o
esteps = esc.get("steps") or []
emit("switch_var_reads", sum(v.count("vars.ELIXIR_WAITS_FOR_RATCHET") for v in walk(wf)))
sw = esteps[0] if esteps else {}
emit("escape_switch", "%s|%s" % (sw.get("id"), (sw.get("env") or {}).get("WAITS_FOR_RATCHET")))
emit("escape_switch_defers_on", ",".join(re.findall(r'"\$\{WAITS_FOR_RATCHET-\}" = "([^"]*)"', str(sw.get("run", "")))))
emit("escape_outputs", ",".join(sorted(esc.get("outputs") or {})))
emit("escape_deferred_output", str((esc.get("outputs") or {}).get("deferred", "")))
emit("escape_unguarded", ",".join(str(st.get("id") or st.get("name")) for st in esteps[1:]
                                   if GUARD not in str(st.get("if", ""))))
twin = jobs.get("path-escape-beside", {})
tsteps = twin.get("steps") or []
emit("twin_name", twin.get("name"))
emit("twin_if", str(twin.get("if", "")))
emit("twin_needs", ",".join(needs_of("path-escape-beside")))
emit("twin_outputs", ",".join(sorted(twin.get("outputs") or {})))
emit("twin_steps_equal", bool(tsteps) and len(esteps) > 1 and tsteps[1:] == esteps[1:])
emit("twin_switch", "%s|%s" % (tsteps[0].get("id") if tsteps else None,
                               "vars." in str(tsteps[0] if tsteps else "")))
# the gate's two `case "${O_DEFERRED:-}"` blocks, arm by arm: which result
# each arm decides (var/gate) and which verdict it reads
def arms(run, fn):
    out_, cur, on = [], None, False
    for ln in run.splitlines():
        t = ln.strip()
        if t == 'case "${O_DEFERRED:-}" in':
            on, blk = True, []
            continue
        if on and t == "esac":
            if any(a[1] for a in blk):
                out_.append(";".join("%s:%s" % (a, "+".join(c)) for a, c in blk))
            on = False
            continue
        if not on:
            continue
        m = re.match(r"^(true|false|\*)\)\s*(.*)$", t)
        if m:
            blk.append((m.group(1), []))
            t = m.group(2)
        if blk:
            if fn == "gate":
                blk[-1][1].extend("G_TWIN=" + g for g in re.findall(r'^G_TWIN="([^"]*)"', t))
                if re.match(r"^bad=1$", t):
                    blk[-1][1].append("red")
            else:
                blk[-1][1].extend(re.findall(r'^note_verdict\s+"[^"]*"\s+"\$\{([A-Za-z_]+):-\}"', t))
    return "|".join(out_)
grun = step.get("run", "")
emit("switch_arms", arms(grun, "gate"))
# a twin that RAN while nothing was deferred is red (the gate value 'false'
# alone would accept its success)
emit("switch_undeferred_red", bool(re.search(
    r'if \[ "\$\{O_DEFERRED:-\}" != "true" \] && \[ "\$\{R_ESCAPE_TWIN:-\}" != "skipped" \]; then\n'
    r'(?:[^\n]*\n){1}\s*bad=1\n', grun)))
# the twin's decide carries the switch's gate, kept out of the D377 tally
emit("twin_decide", ";".join(re.findall(
    r'^\s*decide\s+"path-escape ratchet \(beside the shards\)"\s+(.*)$', grun, re.M)))
emit("switch_verdicts", arms(grun, "note_verdict"))
emit("gate_env_switch", "%s|%s|%s" % ((step.get("env") or {}).get("O_DEFERRED"),
                                      (step.get("env") or {}).get("R_ESCAPE_TWIN"),
                                      (step.get("env") or {}).get("V_ESCAPE_TWIN")))
# ── the Test PARTITIONS (task-8345bf4c2ca2b989) ──────────────────────────
# The matrix list and TEST_PARTITIONS are two spellings of one number, and the
# gate's fold trusts the number. They must agree, and the list must be 1..N.
mt = jobs.get("mix-test", {})
parts = ((mt.get("strategy") or {}).get("matrix") or {}).get("partition")
total = str((mt.get("env") or {}).get("TEST_PARTITIONS", ""))
# Two legal shapes. LITERAL: a list 1..N beside TEST_PARTITIONS "N". FROM THE
# DISPATCHER (the PR test scope): both read the `changes` outputs that one
# emit_scope call writes together, and every emit_scope call in the dispatcher
# writes one of the two agreeing pairs [1,2,3,4]/4 or [1]/1 — nothing else.
literal_ok = (isinstance(parts, list) and total.isdigit() and int(total) >= 1
              and parts == list(range(1, int(total) + 1)))
dsteps = disp.get("steps") or []
scope_run = "".join(str(st.get("run", "")) for st in dsteps if st.get("id") == "scope")
other_runs = "".join(str(st.get("run", "")) for st in dsteps if st.get("id") != "scope")
pairs = re.findall(r"^\s*emit_scope '(\[[0-9,]*\])' ([0-9]+) ", scope_run, re.M)
# every CALL of emit_scope must be one of the matched literal pairs (a call
# with variable arguments would slip past the regex above)
calls = re.findall(r"(?<![A-Za-z0-9_])emit_scope(?!\(\))", scope_run)
body = re.search(r"emit_scope\(\)\s*\{\s*\n\s*(.*?)\n\s*\}", scope_run, re.S)
body_ok = bool(body) and body.group(1).strip() == (
    "printf 'test_cells=%s\\ntest_partitions=%s\\ntest_mode=%s\\ntest_direct=%s\\n' "
    "\"$1\" \"$2\" \"$3\" \"$4\" >> \"$GITHUB_OUTPUT\"")
# nothing outside the emit_scope body writes the sizing outputs, in any step
stray = (len(re.findall(r"test_(cells|partitions)=", scope_run)) != 2
         or re.search(r"test_(cells|partitions)=", other_runs) is not None)
outs = disp.get("outputs") or {}
bound_ok = (outs.get("test_cells") == "${{ steps.scope.outputs.test_cells }}"
            and outs.get("test_partitions") == "${{ steps.scope.outputs.test_partitions }}")
pairs_ok = (bool(pairs) and len(calls) == len(pairs) and body_ok and not stray and bound_ok
            and all(p.isdigit() and int(p) >= 1
                    and c == "[" + ",".join(str(i) for i in range(1, int(p) + 1)) + "]"
                    for c, p in pairs))
emit("test_scope_shape", "calls=%d pairs=%d body=%s stray=%s bound=%s"
     % (len(calls), len(pairs), body_ok, stray, bound_ok))
emit("test_scope_pairs", ",".join(sorted("%s/%s" % cp for cp in set(pairs))))
dispatched_ok = (parts == "${{ fromJSON(needs.changes.outputs.test_cells) }}"
                 and total == "${{ needs.changes.outputs.test_partitions }}"
                 and pairs_ok)
emit("test_partitions_agree", literal_ok or dispatched_ok)
# A matrix job's outputs are last-writer-wins, so the refusal channel may not
# ride one ALONE: the job output stays (and stays bound as V_TEST, the shape
# gate-refusal-vocabulary-check requires), and the per-cell records the gate
# downloads and folds worst-first on top of it are the authority.
emit("mix_test_outputs", ",".join(sorted((mt.get("outputs") or {}).keys())))
gsteps = agg.get("steps", []) or []
emit("gate_run_steps", sum(1 for st in gsteps if "run" in st))
emit("cells_downloaded", any("download-artifact" in str(st.get("uses", ""))
                             and "mix-test-cell-p" in str((st.get("with") or {}).get("pattern", ""))
                             for st in gsteps))
dec = next((st for st in gsteps if "run" in st), {})
emit("v_test_bound_in_env", "V_TEST" in (dec.get("env") or {}))
emit("cells_env", str((dec.get("env") or {}).get("MIX_TEST_CELLS", "")))
out.close()
PY
  python3 "$EMIT" "$WF" "$FACTS" || exit 1
  # fact KEY: the emitted value; fails when KEY is absent, so a renamed or
  # dropped fact cannot pass an assertion that expects the empty string.
  fact() { grep -q "^$1=" "$FACTS" && sed -n "s|^$1=||p" "$FACTS"; }
  assert_fact() {
    local got frc=0
    got="$(fact "$1")" || frc=$?
    if [ "$frc" -eq 0 ] && [ "$got" = "$2" ]; then ok "$1 = $2"; else bad "$1 = '$got' (rc=$frc), wanted '$2'"; fi
  }
  # A lower bound, never an equality: pinning the exact roster here would red
  # this harness the day a legitimate blocking job is added (S4's format
  # ceiling is the next one), which is churn, not safety. The bound only has
  # to exclude ZERO — the value a broken parser returns.
  assert_fact_min() {
    local got
    got="$(fact "$1")" || got=""
    case "$got" in
      '' | *[!0-9]*) bad "$1 = '$got' — not a number, the emitter is broken" ;;
      *)
        if [ "$got" -ge "$2" ]; then ok "$1 = $got (>= $2)"; else
          bad "$1 = $got, wanted >= $2 — the detector is neutered, not the tree clean"
        fi
        ;;
    esac
  }
  assert_fact workflow_paths False
  assert_fact agg_present True
  assert_fact agg_matrix False
  assert_fact agg_if "always()"
  assert_fact agg_name "Elixir gate"
  # EMPTY since task-e31b816b4b416db6. `format` was elixir.yml's only
  # continue-on-error job and it stopped being one when its verdict became
  # diff-scoped and load-bearing; nothing else may quietly become advisory
  # here, which is what this now-stricter equality says.
  assert_fact coe_jobs ""
  assert_fact coe_in_needs ""
  # Every blocking job must be in the aggregator's needs set. Without this, a
  # future slice (S4's format ceiling is the next one) can add a blocking job
  # and the required context stays green while that job reds — the aggregator's
  # one structural blind spot, closed here rather than left to a reviewer's eye.
  assert_fact blocking_not_in_needs ""
  # The reporter that carries main's post-merge red to a human is the one
  # blocking job that cannot be in `needs` (it would be a cycle). It must be
  # PRESENT, and it must not be MUTED: a continue-on-error reporter cannot
  # report its own non-delivery, which is the failure this arm exists to make
  # loud. Both directions are mutation-proven below.
  assert_fact post_verdict_jobs "report-main-failure"
  assert_fact post_verdict_muted ""
  # …and every job that IS in needs must actually be judged (D36). Empty means
  # every needs entry survives needs -> env -> decide. The three cardinalities
  # are the anti-vacuity companions: without them a detector that matched
  # nothing would report this same serene "".
  assert_fact needs_without_decide ""
  assert_fact_min needs_count 5
  assert_fact_min needs_results_count 5
  assert_fact_min decide_consumes_count 5
  assert_fact dispatcher_if ""
  assert_fact dispatcher_matrix False
  assert_fact dispatcher_outputs "compile,test,test_cells,test_direct,test_mode,test_partitions"
  assert_fact escape_if ""
  assert_fact escape_needs ""
  # The Test shards wait for the ratchet (PR S) and still run when it is red.
  assert_fact "if::mix-test" "\${{ !cancelled() && needs.changes.outputs.test == 'true' }}"
  assert_fact "needs::mix-test" "changes,path-escape"
  assert_fact "needs::mix-prod-compile" "changes"
  assert_fact "needs::validation-perf" "changes"
  # ── THE SWITCH (ELIXIR_WAITS_FOR_RATCHET) ──────────────────────────────
  # read once, in path-escape's first step, deferring only on the literal false
  assert_fact switch_var_reads 1
  assert_fact escape_switch "switch|\${{ vars.ELIXIR_WAITS_FOR_RATCHET }}"
  assert_fact escape_switch_defers_on "false"
  assert_fact escape_outputs "deferred,verdict"
  assert_fact escape_deferred_output "\${{ steps.switch.outputs.deferred }}"
  # every step after the switch is guarded, except the always() verdict step
  assert_fact escape_unguarded "verdict"
  # the twin: its own name, the one `if:`, after path-escape, the same steps
  assert_fact twin_name "Elixir path-escape ratchet (beside the shards)"
  assert_fact twin_if "\${{ !cancelled() && needs.path-escape.outputs.deferred == 'true' }}"
  assert_fact twin_needs "path-escape"
  assert_fact twin_outputs "verdict"
  assert_fact twin_steps_equal True
  assert_fact twin_switch "switch|False"
  # the gate judges whichever job did the work, and reads that job's verdict
  assert_fact gate_env_switch "\${{ needs.path-escape.outputs.deferred }}|\${{ needs.path-escape-beside.result }}|\${{ needs.path-escape-beside.outputs.verdict }}"
  assert_fact switch_arms "true:G_TWIN=NEVER;false:G_TWIN=false;*:G_TWIN=false+red"
  assert_fact switch_undeferred_red True
  assert_fact twin_decide '"${R_ESCAPE_TWIN}" "${G_TWIN}" untallied'
  assert_fact switch_verdicts "true:V_ESCAPE_TWIN;*:V_ESCAPE"
  # The Test partitions fold fail-closed (task-8345bf4c2ca2b989): the list and
  # the number agree, the (last-writer-wins) job output is kept but is not the
  # authority, the per-cell records are downloaded, and Decide stays the
  # aggregator's ONE run step (every shape harness extracts it by that rule)
  # and folds them itself.
  assert_fact test_partitions_agree True
  assert_fact test_scope_pairs "[1,2,3,4]/4,[1]/1"
  assert_fact test_scope_shape "calls=2 pairs=2 body=True stray=False bound=True"
  assert_fact mix_test_outputs "verdict"
  assert_fact gate_run_steps 1
  assert_fact cells_downloaded True
  assert_fact v_test_bound_in_env True
  assert_fact cells_env '${{ runner.temp }}/mix-test-cells'
  assert_fact "if::mix-prod-compile" "needs.changes.outputs.compile == 'true'"
  assert_fact "if::validation-perf" "needs.changes.outputs.compile == 'true'"
  # …and every decide() call's THIRD positional (the gate) matches what the
  # job's own `if:` says it should be. `needs_without_decide` above proves the
  # job's RESULT is judged; this proves it is judged against the RIGHT POLE —
  # a job silently gated NEVER (always accepted skipped) while its `if:` says
  # it only runs conditionally is invisible to every fact above it.
  assert_fact gate_mismatches ""
  assert_fact_min decide_gates_count 5

  # ── D36 mutation proof: the fifth fact must FIRE, and must go quiet ────────
  # Four deliberately-broken copies of the REAL elixir.yml, one per direction
  # the guard has to tell apart. This is the only thing separating a guard from
  # a decoration: `needs_without_decide = ""` above proves nothing unless the
  # same emitter, on the same file, returns a non-empty answer when the wiring
  # is genuinely broken. The mutation is the one measured in charter D36 — a
  # blocking `format-ceiling` job, added in three increasingly-complete stages.
  MUT="$TMPROOT/mutate-elixir-yml.py"
  cat >"$MUT" <<'PY' || exit 1
import sys, yaml
src, dst, mode = sys.argv[1], sys.argv[2], sys.argv[3]
wf = yaml.safe_load(open(src))
agg = wf["jobs"]["elixir-gate"]
step = next(s for s in agg["steps"] if "run" in s)
MODES = ("clean", "needs", "env", "wired",
         "gate-mixtest-never", "gate-escape-compile", "gate-compound-if",
         "reporter-muted", "reporter-alwaysruns", "reporter-unwired",
         "shards-always", "shards-bare", "twin-if-flipped", "twin-gate-swapped", "twin-undeferred-unchecked",
         "twin-verdict-escape", "twin-step-drift", "escape-unguarded",
         "switch-second-read", "switch-defers-on-FALSE")
assert mode in MODES, mode   # a typo'd mode is not a pass
if mode in ("needs", "env", "wired"):
    # a BLOCKING job (no continue-on-error), wired into the aggregator's needs
    wf["jobs"]["format-ceiling"] = {"runs-on": "ubuntu-latest",
                                    "steps": [{"run": "exit 1"}]}
    agg["needs"] = list(agg["needs"]) + ["format-ceiling"]
if mode in ("env", "wired"):
    step.setdefault("env", {})["R_CEILING"] = "${{ needs.format-ceiling.result }}"
if mode == "wired":
    step["run"] = step["run"].replace(
        'decide "changes (dispatcher)"',
        'decide "format ceiling"         "${R_CEILING}" "NEVER"\n'
        'decide "changes (dispatcher)"', 1)
# ── the two directions the THIRD-positional guard exists to catch (D... this
#    slice) ──────────────────────────────────────────────────────────────
# MUT1: a job whose `if:` DOES gate it on a dispatcher output, mutated to the
# literal NEVER — the false-RED direction's mirror: it would now accept a skip
# that its own `if:` never licensed.
if mode == "gate-mixtest-never":
    step["run"] = step["run"].replace(
        'decide "mix-test"                "${R_TEST}"    "${O_TEST}"',
        'decide "mix-test"                "${R_TEST}"    "NEVER"', 1)
# MUT2: the unfiltered ratchet — gated NEVER because it has no `if:` at all —
# mutated onto a dispatcher output. This is the false-GREEN this slice exists
# for: measured on origin/main, it passes the pre-fix harness 101/101 while a
# docs-only PR would then legitimately skip a job that must never skip.
if mode == "gate-escape-compile":
    step["run"] = step["run"].replace(
        'decide "path-escape ratchet"     "${R_ESCAPE}"  "NEVER"',
        'decide "path-escape ratchet"     "${R_ESCAPE}"  "${O_COMPILE}"', 1)
# a job gated on a COMPOUND if: (references a dispatcher output but is not
# exactly `needs.changes.outputs.X == 'true'`) must be an explicit mismatch,
# never a silent default to NEVER — the derivation cannot tell what pole a
# compound condition implies, so it must say so rather than guess.
if mode == "gate-compound-if":
    wf["jobs"]["compound-job"] = {
        "runs-on": "ubuntu-latest",
        "if": "needs.changes.outputs.test == 'true' && github.actor != 'nobody'",
        "steps": [{"run": "exit 0"}],
    }
    agg["needs"] = list(agg["needs"]) + ["compound-job"]
    step.setdefault("env", {})["R_COMPOUND"] = "${{ needs.compound-job.result }}"
    step["run"] = step["run"].replace(
        'decide "changes (dispatcher)"',
        'decide "compound job"           "${R_COMPOUND}" "${O_TEST}"\n'
        'decide "changes (dispatcher)"', 1)
# ── the three clauses of the post-verdict predicate, each proven withdrawable ──
if mode == "reporter-muted":
    # A muted reporter cannot report its own non-delivery: exemption withdrawn.
    wf["jobs"]["report-main-failure"]["continue-on-error"] = True
if mode == "reporter-alwaysruns":
    # `success() || failure()` runs on EVERY GREEN wearing post-verdict clothes.
    wf["jobs"]["report-main-failure"]["if"] = "success() || failure()"
if mode == "reporter-unwired":
    # A blocking job that merely LOOKS post-verdict because someone deleted its
    # needs is the mirror hazard, not a reporter.
    wf["jobs"]["report-main-failure"]["needs"] = []
# ── ELIXIR_WAITS_FOR_RATCHET (PR S): each weakened form must be seen ──────
J = wf["jobs"]
if mode == "shards-always":      # runs even when the run is cancelled
    J["mix-test"]["if"] = "${{ always() && needs.changes.outputs.test == 'true' }}"
if mode == "shards-bare":        # a red ratchet would SKIP the shards
    J["mix-test"]["if"] = "needs.changes.outputs.test == 'true'"
if mode == "twin-if-flipped":    # the twin runs when nothing was deferred
    J["path-escape-beside"]["if"] = "${{ !cancelled() && needs.path-escape.outputs.deferred == 'false' }}"
if mode == "twin-gate-swapped":   # deferred, a SKIPPED twin would pass
    step["run"] = step["run"].replace('G_TWIN="NEVER" ;;', 'G_TWIN="false" ;;', 1)
if mode == "twin-undeferred-unchecked":
    step["run"] = step["run"].replace(
        'if [ "${O_DEFERRED:-}" != "true" ] && [ "${R_ESCAPE_TWIN:-}" != "skipped" ]; then',
        'if false; then', 1)
if mode == "twin-verdict-escape":  # a refusing twin read as a plain failure
    step["run"] = step["run"].replace('"${V_ESCAPE_TWIN:-}"', '"${V_ESCAPE:-}"', 1)
if mode == "twin-step-drift":
    J["path-escape-beside"]["steps"][3]["if"] = "always()"
if mode == "escape-unguarded":
    J["path-escape"]["steps"][4]["if"] = "${{ !cancelled() && steps.setup.outcome == 'success' }}"
if mode == "switch-second-read":
    J["path-escape-beside"]["steps"][0]["env"] = {"W": "${{ vars.ELIXIR_WAITS_FOR_RATCHET }}"}
if mode == "switch-defers-on-FALSE":
    J["path-escape"]["steps"][0]["run"] = J["path-escape"]["steps"][0]["run"].replace(
        '"${WAITS_FOR_RATCHET-}" = "false"', '"${WAITS_FOR_RATCHET-}" = "FALSE"', 1)
yaml.safe_dump(wf, open(dst, "w"))
PY
  # fact_mutation <mode> <fact key> <expected> — the post-verdict predicate is
  # three clauses, and each one is shown to WITHDRAW the exemption on its own.
  fact_mutation() {
    local mode="$1" key="$2" want="$3" f="$TMPROOT/mut-$1.yml" ff="$TMPROOT/mut-$1.facts" got
    python3 "$MUT" "$WF" "$f" "$mode" || return 1
    python3 "$EMIT" "$f" "$ff" || return 1
    grep -q "^${key}=" "$ff" || { bad "  mutation[$mode]: $key is absent from $ff"; return 0; }
    got="$(sed -n "s|^${key}=||p" "$ff")" || return 1
    if [ "$got" = "$want" ]; then
      ok "  mutation[$mode]: $key = '${got}'"
    else
      bad "  mutation[$mode]: $key = '${got}', wanted '${want}'"
    fi
  }
  fact_mutation clean              post_verdict_jobs     "report-main-failure" || exit 1
  fact_mutation clean              post_verdict_muted    "" || exit 1
  fact_mutation clean              blocking_not_in_needs "" || exit 1
  # clause (3): muting withdraws the exemption. Its detector is post_verdict_muted,
  # NOT blocking_not_in_needs — continue-on-error removes the job from `blocking`
  # in the first place, so that guard stays silent here and must not be read as
  # cover.
  fact_mutation reporter-muted     post_verdict_muted    "report-main-failure" || exit 1
  fact_mutation reporter-muted     post_verdict_jobs     "" || exit 1
  fact_mutation reporter-muted     blocking_not_in_needs "" || exit 1
  # clause (2): an unanchored `if:` is refused, and the job falls back into the
  # mirror guard.
  fact_mutation reporter-alwaysruns post_verdict_jobs     "" || exit 1
  fact_mutation reporter-alwaysruns blocking_not_in_needs "report-main-failure" || exit 1
  # clause (1): empty needs is not the cycle.
  fact_mutation reporter-unwired   post_verdict_jobs     "" || exit 1
  fact_mutation reporter-unwired   blocking_not_in_needs "report-main-failure" || exit 1

  # direction <mode> <expected needs_without_decide>
  direction() {
    local mode="$1" want="$2" f="$TMPROOT/mut-$1.yml" ff="$TMPROOT/mut-$1.facts" got
    # `clean` goes through the same load/dump round-trip as the three broken
    # copies, so the ONLY variable between the four is the mutation itself —
    # not a YAML-dumper artefact.
    python3 "$MUT" "$WF" "$f" "$mode" || return 1
    python3 "$EMIT" "$f" "$ff" || return 1
    grep -q '^needs_without_decide=' "$ff" || { bad "  mutation[$mode]: needs_without_decide is absent from $ff"; return 0; }
    got="$(sed -n 's|^needs_without_decide=||p' "$ff")" || return 1
    if [ "$got" = "$want" ]; then
      ok "  mutation[$mode]: needs_without_decide = '${got}'"
    else
      bad "  mutation[$mode]: needs_without_decide = '${got}', wanted '${want}'"
    fi
  }
  direction clean "" || exit 1                             # untouched tree — silent
  direction needs "format-ceiling" || exit 1               # in needs, no env binding
  direction env   "format-ceiling" || exit 1               # in needs + env, never decided
  direction wired "" || exit 1                             # fully wired — silent again

  # ── mutation proof for gate_mismatches, BOTH directions + the third case ──
  # direction_gate <mode> <fact-must-contain>
  direction_gate() {
    local mode="$1" want_substr="$2" f="$TMPROOT/mut-$1.yml" ff="$TMPROOT/mut-$1.facts" got
    python3 "$MUT" "$WF" "$f" "$mode" || return 1
    python3 "$EMIT" "$f" "$ff" || return 1
    grep -q '^gate_mismatches=' "$ff" || { bad "  mutation[$mode]: gate_mismatches is absent from $ff"; return 0; }
    got="$(sed -n 's|^gate_mismatches=||p' "$ff")" || return 1
    if has "$got" "$want_substr"; then
      ok "  mutation[$mode]: gate_mismatches names it ($got)"
    else
      bad "  mutation[$mode]: gate_mismatches = '${got}', wanted to contain '${want_substr}'"
    fi
  }
  # a clean tree must report no mismatches even after the round-trip
  ff="$TMPROOT/mut-clean.facts"
  grc=0
  grep -q '^gate_mismatches=' "$ff" || grc=$?
  got="$(sed -n 's|^gate_mismatches=||p' "$ff")" || exit 1
  if [ "$grc" -eq 0 ] && [ "$got" = "" ]; then
    ok "  mutation[clean]: gate_mismatches = ''"
  else
    bad "  mutation[clean]: gate_mismatches = '${got}' (key check rc=$grc), wanted ''"
  fi
  # MUT1: mix-test's gate mutated to the literal NEVER — its `if:` says
  # otherwise, so this must be reported as got=NEVER want=${O_TEST}.
  direction_gate gate-mixtest-never "mix-test: gate=NEVER want=\${O_TEST}" || exit 1
  # MUT2: path-escape's gate mutated onto the compile output — it has no
  # `if:` at all, so this must be reported as got=${O_COMPILE} want=NEVER.
  direction_gate gate-escape-compile 'path-escape: gate=${O_COMPILE} want=NEVER' || exit 1
  # a compound `if:` cannot be derived and must be an EXPLICIT mismatch, not a
  # silent default to NEVER.
  direction_gate gate-compound-if "compound-job: if:" || exit 1
  # ── ELIXIR_WAITS_FOR_RATCHET (PR S): the new forms cannot be weakened ────
  # Each mutant is one weakened form; each must move a fact off its clean value.
  direction_gate shards-always   "mix-test: if:" || exit 1
  direction_gate shards-bare     "mix-test: if:" || exit 1
  direction_gate twin-if-flipped "path-escape-beside: if:" || exit 1
  fact_mutation shards-bare            "if::mix-test"     "needs.changes.outputs.test == 'true'" || exit 1
  fact_mutation twin-gate-swapped      switch_arms        "true:G_TWIN=false;false:G_TWIN=false;*:G_TWIN=false+red" || exit 1
  fact_mutation twin-undeferred-unchecked switch_undeferred_red False || exit 1
  fact_mutation twin-verdict-escape    switch_verdicts    "true:V_ESCAPE;*:V_ESCAPE" || exit 1
  fact_mutation twin-step-drift        twin_steps_equal   "False" || exit 1
  fact_mutation escape-unguarded       escape_unguarded   "$(python3 -c 'import sys,yaml; s=yaml.safe_load(open(sys.argv[1]))["jobs"]["path-escape"]["steps"][4]; print(s.get("id") or s.get("name"))' "$WF"),verdict" || exit 1
  fact_mutation switch-second-read     switch_var_reads   2 || exit 1
  fact_mutation switch-defers-on-FALSE escape_switch_defers_on "FALSE" || exit 1
fi
echo

# ── case 9: the aggregator's allow-set, driven by mutation ─────────────────
# The step body is EXTRACTED FROM elixir.yml and executed, so this cannot
# drift from what CI runs (charter D26: a harness must execute the step body,
# not a paraphrase of it). Each case supplies exactly the env GitHub would.
echo "case 9: the aggregator decides, and can be made red on purpose"
AGG="$TMPROOT/elixir-gate-step.sh"
python3 - "$WF" "$AGG" <<'PY' || exit 1
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = [s for s in wf["jobs"]["elixir-gate"]["steps"] if "run" in s][0]
open(sys.argv[2], "w").write(step["run"])
PY

# gate <label> <expected-rc> KEY=VAL...
#
# The step's output lands in $GATE_OUT, never on stdout: a `gate` call wrapped
# in `$( … )` would run its ok/no in a SUBSHELL and silently lose the counter —
# a pass that proves nothing, which is the exact defect class this epic exists
# to remove. Follow-up assertions read the file.
GATE_OUT="$TMPROOT/gate.out"
# cells <dir> <partition>:<of>:<verdict>... — the per-partition records the
# mix-test matrix uploads and elixir-gate downloads (task-8345bf4c2ca2b989).
cells() {
  local dir="$1" spec p o v
  shift
  mkdir -p "$dir" || return 1
  for spec in "$@"; do
    IFS=: read -r p o v <<<"$spec" || return 1
    mkdir -p "$dir/mix-test-cell-p$p-$RANDOM" || return 1
    printf 'partition=%s\nof=%s\nverdict=%s\n' "$p" "$o" "$v" >"$(ls -d "$dir"/mix-test-cell-p"$p"-* | tail -1)/cell.txt" || return 1
  done
}
CELLS_OK="$TMPROOT/cells-ok"
cells "$CELLS_OK" "1:2:MEASURED-CLEAN" "2:2:" || exit 1
gate() {
  local label="$1" want="$2"
  shift 2
  local rc
  # MIX_TEST_CELLS defaults to a complete clean set; a case that passes its
  # own MIX_TEST_CELLS overrides it (env's later assignment wins).
  # The ratchet switch defaults to its unset state (not deferred, twin
  # skipped); the switch matrix below overrides both.
  env -i PATH="$PATH" HOME="$HOME" MIX_TEST_CELLS="$CELLS_OK" O_DEFERRED=false R_ESCAPE_TWIN=skipped "$@" bash --noprofile --norc "$AGG" >"$GATE_OUT" 2>&1 && rc=0 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    ok "$label -> exit $rc"
  else
    bad "$label -> exit $rc, wanted $want"
    sed 's/^/        /' "$GATE_OUT" >&2
  fi
  # The exit code ALONE is not a verdict. Eight of the ten cases below expect
  # exit 1 — and a step body that never decided anything exits 1 too: an
  # unbound variable under `set -u`, a syntax error, a `decide` that was
  # renamed out from under its call sites. Every one of those would have read
  # as `ok` here while proving nothing about the allow-set. So also require the
  # aggregator to have reached its own conclusion, in the polarity expected.
  local verdict
  if [ "$want" -eq 0 ]; then
    verdict="Elixir gate: every upstream job either succeeded"
  else
    verdict="::error::Elixir gate: at least one upstream job is not in the allow-set"
  fi
  if grep -qF -- "$verdict" "$GATE_OUT"; then
    ok "  …and reached its own verdict line"
  else
    bad "  …but printed NO verdict line — the step body crashed rather than decided"
    sed 's/^/        /' "$GATE_OUT" >&2
  fi
}
gate_says() {
  if grep -q -- "$1" "$GATE_OUT"; then ok "$2"; else bad "$2 (not in the step output)"; fi
}
# gate_names <must-name> <must-not-name> — D770/D771.
#
# `gate_says` reads the whole step OUTPUT, which has always named the failing
# job in its log. This reads the `::error::` ANNOTATION ONLY — the single line
# the check-run API carries, and therefore the only line a human at the merge
# button or the merge queue ever sees. Until this slice that line said "at least
# one upstream job" and stopped.
#
# It is a PAIR by construction: naming the job that failed is worth nothing on
# its own (a hardcoded sentence satisfies it), so the same call also refuses an
# annotation that names a job which PASSED in this very run.
gate_names() {
  local ann named
  ann="$(grep '^::error' "$GATE_OUT" | tr '\n' ' ')"
  named="${ann#*NOT IN THE ALLOW-SET: }"
  if [ -z "$ann" ] || [ "$named" = "$ann" ]; then
    bad "  …but the annotation names no job at all: ${ann:-<no ::error:: line>}"
    return 0
  fi
  case "$named" in
    *"$1"*) ok "  …and the annotation names the refusing '$1'" ;;
    *) bad "  …but the annotation never named the refusing '$1': $ann" ;;
  esac
  case "$named" in
    *"$2"*) bad "  …and it names '$2', which PASSED in this run: $ann" ;;
    *) ok "  …and does not name the passing '$2'" ;;
  esac
}

# (a) the happy path: a full api/** PR, everything ran and passed
gate "full run, all green" 0 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true

# (a2) THE PARTITIONS (task-8345bf4c2ca2b989). A matrix whose cells all
#      SUCCEEDED can still be half a suite: a partition dropped from the matrix
#      is simply absent. So a missing record is red and names mix-test, and
#      a refusal in a LATER cell survives the fold instead of being overwritten
#      the way a last-writer-wins job output would overwrite it.
CELLS_MISSING="$TMPROOT/cells-missing"
cells "$CELLS_MISSING" "1:2:MEASURED-CLEAN" || exit 1
gate "a Test partition never reported (matrix [1] of 2)" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true MIX_TEST_CELLS="$CELLS_MISSING"
gate_says "partition 2 of 2 reported 0 times" "…and says which partition is missing"
gate_names "mix-test (partitions incomplete)" "validation-perf"
CELLS_THREE="$TMPROOT/cells-three"
cells "$CELLS_THREE" "1:4:MEASURED-CLEAN" "2:4:" "3:4:" || exit 1
gate "the fourth Test partition never reported (matrix [1,2,3] of 4)" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true MIX_TEST_CELLS="$CELLS_THREE"
gate_says "partition 4 of 4 reported 0 times" "…and says which partition is missing"
CELLS_NONE="$TMPROOT/cells-none"
mkdir -p "$CELLS_NONE" || exit 1
# A refusal is red on its OWN annotation ("an instrument REFUSED TO MEASURE"),
# not the allow-set one `gate` looks for, so these two arms read it directly.
gate_refused() {
  local label="$1" rc
  shift
  env -i PATH="$PATH" HOME="$HOME" MIX_TEST_CELLS="$CELLS_OK" O_DEFERRED=false R_ESCAPE_TWIN=skipped "$@" bash --noprofile --norc "$AGG" >"$GATE_OUT" 2>&1 && rc=0 || rc=$?
  if [ "$rc" -eq 1 ]; then ok "$label -> exit 1"; else bad "$label -> exit $rc, wanted 1"; fi
  if grep -qF -- "::error title=Elixir gate RED — an instrument REFUSED TO MEASURE" "$GATE_OUT" \
     || grep -qF -- "::error title=Elixir gate RED — a refusal reached the aggregate" "$GATE_OUT"; then
    ok "  …and reached its own REFUSED verdict line"
  else
    bad "  …but printed NO refusal verdict line — the step body crashed rather than decided"
    sed 's/^/        /' "$GATE_OUT" >&2
  fi
}
gate_refused "no Test partition uploaded a record" \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true MIX_TEST_CELLS="$CELLS_NONE"
gate_says "no partition uploaded a record" "…and says no record arrived"
CELLS_REFUSED="$TMPROOT/cells-refused"
cells "$CELLS_REFUSED" "1:2:MEASURED-CLEAN" "2:2:REFUSED" || exit 1
gate_refused "a later Test partition REFUSED" \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true MIX_TEST_CELLS="$CELLS_REFUSED"
gate_says "REFUSED mix-test" "…and the refusal from partition 2 survives the fold"

# (b) a legitimate docs-only skip greens the required context
gate "docs-only PR, expensive jobs legitimately skipped" 0 \
  R_CHANGES=success R_TEST=skipped R_PROD=skipped R_PERF=skipped R_ESCAPE=success R_FORMAT=skipped \
  O_COMPILE=false O_TEST=false
gate_says "legitimately not dispatched" "…and says so, rather than claiming the suite passed"

# (c) an upstream FAILURE reds it
gate "mix-test failed" 1 \
  R_CHANGES=success R_TEST=failure R_PROD=skipped R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true
gate_names "mix-test" "validation-perf"

# (d) THE BYPASS THIS SLICE EXISTS TO CLOSE: prod-compile `skipped` only
#     because its dependency died, while the dispatcher said it WAS needed.
gate "prod-compile skipped behind a live gate (upstream died)" 1 \
  R_CHANGES=success R_TEST=success R_PROD=skipped R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true
gate_says "its gate is 'true', not 'false'" "…and names the reason (a skip is not a pass)"
# …and the SKIP arm accumulates too, not just the failure arm: this red never
# passes through `failure`, so an accumulator wired only there would leave the
# annotation contentless on exactly the bypass this shape exists to close.
gate_names "mix-prod-compile" "mix-test"

# (d2) THE DIFF-SCOPED FORMAT ARM (task-e31b816b4b416db6). `format` stopped
#      being continue-on-error and joined `needs`, so a red here is a red on the
#      required context — but ONLY a diff-scoped one: the job fails just when a
#      file the PR TOUCHES is unformatted, and inherited main drift leaves it
#      green (case (a) above is that green, since a format job that merely
#      PRINTED inherited drift still exits success). Both poles, so this is not
#      a guard that would pass on a gate reddening for everything.
gate "format failed on a file THIS diff touches" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=failure \
  O_COMPILE=true O_TEST=true
gate_names "format (diff-scoped)" "mix-test"
# …and a skip against a live gate is a skip that never ran, exactly as for the
# other path-gated jobs.
gate "format skipped behind a live gate" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=skipped \
  O_COMPILE=true O_TEST=true
gate_names "format (diff-scoped)" "mix-prod-compile"

# (e) the dispatcher itself failing reds it, with empty outputs
gate "dispatcher failed, outputs empty" 1 \
  R_CHANGES=failure R_TEST=skipped R_PROD=skipped R_PERF=skipped R_ESCAPE=success R_FORMAT=success \
  O_COMPILE= O_TEST=

# (f) the unfiltered ratchet may never skip
gate "path-escape skipped" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=skipped R_FORMAT=success \
  O_COMPILE=true O_TEST=true

# (g) cancelled is not success
gate "a cancelled upstream" 1 \
  R_CHANGES=success R_TEST=cancelled R_PROD=skipped R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true
gate_says "CANCELLED — this job did not fail" "…and the step log names CANCELLATION (the D57 arm), not a generic failure"
gate_names "mix-test (cancelled, not failed)" "validation-perf"

# (h) anything unrecognised is red — "cannot tell" is a failure, not a pass
gate "an unrecognised result value" 1 \
  R_CHANGES=success R_TEST=neutral R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true

# (i) an EMPTY result (a job silently dropped from `needs`) is red
gate "an empty result string" 1 \
  R_CHANGES=success R_TEST= R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true

# (j) a garbage gate value must not license a skip
gate "skip against a garbage gate value" 1 \
  R_CHANGES=success R_TEST=skipped R_PROD=skipped R_PERF=skipped R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=maybe O_TEST=maybe

# (j2) THE RATCHET SWITCH (ELIXIR_WAITS_FOR_RATCHET, PR S). Every switch value
#      path-escape can publish (true, false, empty = the switch never ran, and
#      a stray value) × every result of path-escape and of its twin. Exactly
#      two combinations are green: deferred with both jobs green, and not
#      deferred with path-escape green and the twin skipped. All others red,
#      and each must reach the gate's own verdict line, never crash.
sw_green=0; sw_red=0; sw_bad=0
for d in true false "" bogus; do
  for re_ in success failure skipped cancelled; do
    for rt in success failure skipped cancelled; do
      want=1
      if { [ "$d" = true ] && [ "$re_" = success ] && [ "$rt" = success ]; } \
         || { [ "$d" = false ] && [ "$re_" = success ] && [ "$rt" = skipped ]; }; then want=0; fi
      env -i PATH="$PATH" HOME="$HOME" MIX_TEST_CELLS="$CELLS_OK" \
        R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_FORMAT=success \
        O_COMPILE=true O_TEST=true O_DEFERRED="$d" R_ESCAPE="$re_" R_ESCAPE_TWIN="$rt" \
        bash --noprofile --norc "$AGG" >"$GATE_OUT" 2>&1 && rc=0 || rc=$?
      if [ "$want" -eq 0 ]; then line="Elixir gate: every upstream job either succeeded"
      else line="::error::Elixir gate: at least one upstream job is not in the allow-set"; fi
      if [ "$rc" -eq "$want" ] && grep -qF -- "$line" "$GATE_OUT"; then
        if [ "$want" -eq 0 ]; then sw_green=$((sw_green + 1)); else sw_red=$((sw_red + 1)); fi
      else
        sw_bad=$((sw_bad + 1))
        bad "switch: deferred='$d' path-escape=$re_ twin=$rt -> exit $rc, wanted $want with its verdict line"
        sed 's/^/        /' "$GATE_OUT" >&2
      fi
    done
  done
done
if [ "$sw_bad" -eq 0 ] && [ "$sw_green" -eq 2 ] && [ "$sw_red" -eq 62 ]; then
  ok "switch matrix: 64 combinations, exactly 2 green (deferred+both green, undeferred+twin skipped), 62 red, none crashed"
else
  bad "switch matrix: green=$sw_green red=$sw_red wrong=$sw_bad (wanted 2/62/0)"
fi
gate "switch deferred: the twin is skipped (path-escape green, nothing ran the ratchet)" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true O_DEFERRED=true R_ESCAPE_TWIN=skipped
gate_names "path-escape ratchet (beside the shards)" "mix-test"
gate "switch undeferred: the twin ran anyway" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true O_DEFERRED=false R_ESCAPE_TWIN=success
gate_names "ran undeferred" "mix-test"
gate "switch: path-escape published no value" 1 \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true O_DEFERRED= R_ESCAPE_TWIN=skipped
gate_names "path-escape switch (no value)" "mix-test"
# the refusal channel follows the work: a twin that exits 2 is a REFUSAL
gate_refused "switch deferred: the twin REFUSED" \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=success R_FORMAT=success \
  O_COMPILE=true O_TEST=true O_DEFERRED=true R_ESCAPE_TWIN=failure V_ESCAPE_TWIN=REFUSED
gate_says "REFUSED path-escape ratchet (beside the shards)" "…and names the twin as the refusing job"
gate_refused "switch undeferred: path-escape REFUSED (a stale twin verdict cannot hide it)" \
  R_CHANGES=success R_TEST=success R_PROD=success R_PERF=success R_ESCAPE=failure R_FORMAT=success \
  O_COMPILE=true O_TEST=true O_DEFERRED=false V_ESCAPE=REFUSED V_ESCAPE_TWIN=MEASURED-CLEAN
gate_says "REFUSED path-escape ratchet:" "…and names path-escape as the refusing job"

# (k) the aggregator's own step body must be able to fail. If the extracted
#     script were empty or unparseable every case above would "pass" at exit 0
#     for the wrong reason — so assert it produced a real verdict line.
if [ -s "$AGG" ] && grep -q "unrecognised result" "$AGG"; then
  ok "the extracted step body is the real one (non-empty, carries the allow-set)"
else
  bad "extracted an empty or wrong step body — every case above proved nothing"
fi
echo

# ── case 10: the dispatcher, driven against a real git repo ────────────────
# Same extraction discipline as case 9. The two `${{ … }}` expressions are
# substituted from the environment so the body can run outside Actions.
echo "case 10: the dispatcher fails rather than skips when it cannot tell"
DISP="$TMPROOT/dispatch-step.sh"

# THE MUTATION HOOK for every arm in this case. Point ELIXIR_DISPATCH_WF at another copy
# of this workflow — `git show origin/main:.github/workflows/<f>.yml > /tmp/f` —
# and the SAME fixtures below are driven through THAT file's dispatcher. It is
# how the version-skew arm is quoted red on the pre-fix shape rather than
# asserted about.
DISP_WF="${ELIXIR_DISPATCH_WF:-$WF}"

# The `${{ … }}` expressions are substituted from the environment so the body
# can run outside Actions — and the substitution is CLOSED, not a best effort.
# An expression this list does not know survives into the body verbatim, bash
# dies on it with `bad substitution`, and the reader sees every arm below fail
# with no clue that the EXTRACTION is what went stale.
if python3 - "$DISP_WF" "$DISP" <<'PY'
import sys, re, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = [s for s in wf["jobs"]["changes"]["steps"] if s.get("id") == "sets"][0]
body = (step["run"]
        .replace("${{ github.event_name }}", "${T_EVENT}")
        .replace("${{ github.event.pull_request.base.sha }}", "${T_BASE}")
        .replace("${{ github.event.pull_request.number }}", "${T_PRNUM}"))
left = sorted(set(re.findall(r"\$\{\{.*?\}\}", body)))
if left:
    sys.stderr.write(
        "EXTRACTION IS OUT OF DATE: the `sets` step uses Actions expressions this "
        "harness does not substitute: %s. Add each to the replace() chain above "
        "(and pass its value from dispatch()), or every arm below measures "
        "nothing.\n" % ", ".join(left))
    sys.exit(3)
open(sys.argv[2], "w").write(body)
PY
then
  ok "extracted the 'sets' step body with every Actions expression substituted"
else
  bad "could not extract the 'sets' step body from $DISP_WF (see the line above) — every dispatcher arm below measures nothing"
fi

DR="$TMPROOT/dispatchrepo"
mkdir -p "$DR/api/lib" "$DR/api/test" "$DR/docs" "$DR/internal/taskboard" "$DR/scripts" || exit 1
cp "$SCRIPT" "$REAL_ROOT/scripts/elixir-path-escape-check.test.sh" "$DR/scripts/" || exit 1
: >"$DR/api/lib/a.ex" || exit 1
: >"$DR/api/test/a_test.exs" || exit 1
printf '# @impacted-by lib/a.ex\n' >"$DR/api/test/http_test.exs" || exit 1
: >"$DR/api/lib/b.ex" || exit 1
: >"$DR/api/test/b_test.exs" || exit 1
printf '# @impacted-by lib/b.ex\n' >"$DR/api/test/reader_test.exs" || exit 1
# NON-EMPTY on purpose: the rename cases below need git's rename detection to
# actually fire, and an empty blob is not a rename source worth the name.
printf 'moved-a\nmoved-b\nmoved-c\n' >"$DR/api/lib/moved.ex" || exit 1
: >"$DR/docs/guide.md" || exit 1
: >"$DR/internal/taskboard/components.go" || exit 1
git -C "$DR" init -q || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm base >/dev/null 2>&1 || exit 1
BASE_SHA="$(git -C "$DR" rev-parse HEAD)"

# THE STAND-IN FOR refs/pull/N/merge. The dispatcher pins the path-set script to
# the ref the WORKFLOW FILE came from; inside this fixture that ref is a branch
# of the fixture repo, reached with the remote `.`. Every arm below therefore
# exercises the PINNED read — the shipped path — not the fallback. An arm that
# wants the fallback sets PIN_REF to a ref that does not exist.
git -C "$DR" branch pinned-merge "$BASE_SHA" || exit 1
mkdir -p "$TMPROOT/runner-temp" || exit 1

# dispatch <label> <expected-rc> <expected-compile> <expected-test> <event> <base>
dispatch() {
  local label="$1" want="$2" wc="$3" wt="$4" ev="$5" bs="$6"
  local rc gotc gott
  : >"$TMPROOT/gh_output" || return 1
  (cd "$DR" && env T_EVENT="$ev" T_BASE="$bs" T_PRNUM="${PIN_PRNUM:-0}" \
    DISPATCH_PIN_REMOTE="${PIN_REMOTE:-.}" \
    DISPATCH_PIN_REF="${PIN_REF:-refs/heads/pinned-merge}" \
    RUNNER_TEMP="$TMPROOT/runner-temp" \
    GITHUB_OUTPUT="$TMPROOT/gh_output" \
    bash --noprofile --norc "$DISP") >"$GATE_OUT" 2>&1 && rc=0 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    ok "$label -> exit $rc"
  else
    bad "$label -> exit $rc, wanted $want"
    sed 's/^/        /' "$GATE_OUT" >&2
    return 0
  fi
  # A bare `return` here would propagate the test's exit status and, under
  # `set -e`, abort the whole harness mid-run — silently truncating the
  # remaining cases into an apparent pass.
  [ "$want" -eq 0 ] || return 0
  gotc="$(sed -n 's/^compile=//p' "$TMPROOT/gh_output")" || return 1
  gott="$(sed -n 's/^test=//p' "$TMPROOT/gh_output")" || return 1
  if [ "$gotc" = "$wc" ] && [ "$gott" = "$wt" ]; then
    ok "  …emits compile=$gotc test=$gott"
  else
    bad "  …emitted compile=$gotc test=$gott, wanted compile=$wc test=$wt"
  fi
}

# a docs-only PR is the whole point of the shim: skip the suite, honestly
git -C "$DR" checkout -q -b docs-only || exit 1
: >"$DR/docs/another.md" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm docs >/dev/null 2>&1 || exit 1
dispatch "docs-only PR" 0 false false pull_request "$BASE_SHA" || exit 1

# a Go glyph-table change selects the TEST set but not the compile set — the
# family the obvious `api/**` filter silently drops (charter D31)
git -C "$DR" checkout -q -b taskboard "$BASE_SHA" || exit 1
printf 'x\n' >"$DR/internal/taskboard/components.go" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm glyphs >/dev/null 2>&1 || exit 1
dispatch "internal/taskboard-only PR" 0 false true pull_request "$BASE_SHA" || exit 1

# an api/** change selects everything
git -C "$DR" checkout -q -b apichange "$BASE_SHA" || exit 1
printf 'x\n' >"$DR/api/lib/a.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm api >/dev/null 2>&1 || exit 1
dispatch "api/** PR" 0 true true pull_request "$BASE_SHA" || exit 1

# push to main never skips, regardless of what changed
dispatch "push event" 0 true true push "" || exit 1

# ── gh-36553: a workflow-only PR runs the tests that read workflow files ────
# #36316 changed only a workflow; `sets` said test=false, the Test job skipped,
# and main went red on coupled_artifacts_test.exs ("every derived coupling
# names a producer"). MUTATION HOOK: run with
# ELIXIR_DISPATCH_WF=<origin/main's elixir.yml from before gh-36553> and the
# `sets` arm answers test=false and the `scope` arm names no routed test.
git -C "$DR" checkout -q -b workflow-only "$BASE_SHA" || exit 1
mkdir -p "$DR/.github/workflows" || exit 1
printf 'x\n' >"$DR/.github/workflows/x.yml" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm workflow >/dev/null 2>&1 || exit 1
dispatch "a workflow-only PR (.github/workflows/x.yml) turns the Test job on" 0 false true pull_request "$BASE_SHA" || exit 1

# …and the `scope` step narrows it to ONE cell. Only routed tests: mode
# `routed` (just those files). With an api/test change too: mode `direct`
# (that test, the routed ones, and the selector's ALWAYS set).
SCOPE_STEP="$TMPROOT/scope-step.sh"
if python3 - "$DISP_WF" "$SCOPE_STEP" <<'PY'
import sys, re, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = [s for s in wf["jobs"]["changes"]["steps"] if s.get("id") == "scope"][0]
body = step["run"]
left = sorted(set(re.findall(r"\$\{\{.*?\}\}", body)))
if left:
    sys.stderr.write("the `scope` step body uses Actions expressions: %s\n" % ", ".join(left))
    sys.exit(3)
open(sys.argv[2], "w").write(body)
PY
then
  scope_ok=1
else
  scope_ok=0
  bad "could not extract the 'scope' step body from $DISP_WF — the scope arms measure nothing"
fi

# scope_run <label> <base> <mode> <direct> [cells], against the branch checked
# out in $DR. cells defaults to the one-cell answer.
scope_run() {
  local label="$1" bs="$2" wm="$3" wd="$4" wcells="${5:-[1]}" sc_rc=0 sc_mode sc_cells sc_direct
  [ "$scope_ok" -eq 1 ] || return 0
  # The step looks for the door predicate in the checkout. UNTRACKED copies,
  # removed below: committed, they would be in-set paths in later arms. The
  # predicate is a declared program that derives no family, so a tree holding
  # it alone reads as a BLIND extractor (exit 2); check-doc-budgets.sh rides
  # along to derive one, as it does on the real tree.
  cp "$REAL_ROOT/scripts/elixir-impacted-tests.sh" "$REAL_ROOT/scripts/elixir-test-files.sh" \
    "$REAL_ROOT/scripts/check-doc-budgets.sh" "$DR/scripts/" || return 1
  : >"$TMPROOT/scope_output" || return 1
  (cd "$DR" && env EVENT_NAME=pull_request BASE_SHA="$bs" FULL_CI=false \
    RUNNER_TEMP="$TMPROOT/runner-temp" GITHUB_OUTPUT="$TMPROOT/scope_output" \
    bash --noprofile --norc "$SCOPE_STEP") >"$GATE_OUT" 2>&1 || sc_rc=$?
  rm -f "$DR/scripts/elixir-impacted-tests.sh" "$DR/scripts/elixir-test-files.sh" "$DR/scripts/check-doc-budgets.sh" || return 1
  sc_mode="$(sed -n 's/^test_mode=//p' "$TMPROOT/scope_output")" || return 1
  sc_cells="$(sed -n 's/^test_cells=//p' "$TMPROOT/scope_output")" || return 1
  sc_direct="$(sed -n 's/^test_direct=//p' "$TMPROOT/scope_output")" || return 1
  if [ "$sc_rc" -eq 0 ] && [ "$sc_mode" = "$wm" ] && [ "$sc_cells" = "$wcells" ] && [ "$sc_direct" = "$wd" ]; then
    ok "  …scope: $label"
  else
    bad "  …scope ($label) gave rc=$sc_rc mode='$sc_mode' cells='$sc_cells' direct='$sc_direct', wanted mode=$wm cells=$wcells direct='$wd'"
    sed 's/^/        /' "$GATE_OUT" >&2
  fi
}

scope_run "ONE cell, mode routed: coupled_artifacts_test.exs and pds_door_census_test.exs only" \
  "$BASE_SHA" routed "test/barkpark/coupled_artifacts_test.exs test/barkpark/pds_door_census_test.exs" || exit 1

git -C "$DR" checkout -q -b workflow-plus-test "$BASE_SHA" || exit 1
mkdir -p "$DR/.github/workflows" "$DR/api/test/barkpark" || exit 1
printf 'x\n' >"$DR/.github/workflows/x.yml" || exit 1
printf 'x\n' >"$DR/api/test/barkpark/own_test.exs" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm workflow-plus-test >/dev/null 2>&1 || exit 1
scope_run "a workflow plus an api/test file stays mode direct, routed tests added" \
  "$BASE_SHA" direct "test/barkpark/coupled_artifacts_test.exs test/barkpark/own_test.exs test/barkpark/pds_door_census_test.exs" || exit 1

git -C "$DR" checkout -q apichange || exit 1
scope_run "a lib edit selects both its mirror and its marked HTTP test" \
  "$BASE_SHA" direct "test/a_test.exs test/http_test.exs" || exit 1

printf 'x\n' >"$DR/api/lib/b.ex" || exit 1
git -C "$DR" add api/lib/b.ex || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm second-lib || exit 1
scope_run "two lib edits select both mirrors and both marked tests" \
  "$BASE_SHA" direct "test/a_test.exs test/b_test.exs test/http_test.exs test/reader_test.exs" || exit 1

# ── a plugin's own tests are tests ──────────────────────────────────────────
git -C "$DR" checkout -q -b plugin-test "$BASE_SHA" || exit 1
mkdir -p "$DR/api/priv/plugins/p/test" "$DR/api/priv/plugins/p/lib" || exit 1
printf 'x\n' >"$DR/api/priv/plugins/p/test/own_test.exs" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm plugin-test >/dev/null 2>&1 || exit 1
scope_run "a plugin's changed test file runs in ONE cell, as a core one does" \
  "$BASE_SHA" direct "priv/plugins/p/test/own_test.exs" || exit 1
printf 'x\n' >"$DR/api/priv/plugins/p/lib/p.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm plugin-lib >/dev/null 2>&1 || exit 1
scope_run "a plugin's changed lib file keeps the four cells, which hold the plugin's tests" \
  "$BASE_SHA" impacted "" "[1,2,3,4]" || exit 1

# ── THE FIVE FALSE-GREEN CLASSES the plain `--name-only` producer let through ─
# Every probe above this line is ASCII and rename-free, which is exactly why the
# harness could never have caught either family — and `Elixir gate` is a
# REGISTERED, enforced-today required context, so a false `compile=false
# test=false` here skips the whole suite under a green check. `git diff
# --name-only` QUOTES a path containing `"` (even under core.quotepath=false),
# and rename detection prints only the DESTINATION. Both classify FALSE on the
# pre-fix line.

# (1) a DOUBLE-QUOTE path inside the declared set. Not merely a non-ASCII one:
#     core.quotepath=false silences the octal escaping and leaves this class
#     wide open, so a fix tested only against é would certify a hole.
git -C "$DR" checkout -q -b dquote "$BASE_SHA" || exit 1
printf 'x\n' >"$DR/api/lib/we\"ird.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm dquote >/dev/null 2>&1 || exit 1
dispatch 'a path containing a double quote' 0 true true pull_request "$BASE_SHA" || exit 1

# (2) a rename OUT of the declared set. Compiled code just left api/** — the
#     suite MUST run — but rename detection names only docs/.
git -C "$DR" checkout -q -b renameout "$BASE_SHA" || exit 1
git -C "$DR" mv api/lib/moved.ex docs/moved.ex >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm renameout >/dev/null 2>&1 || exit 1
dispatch "a rename OUT of the declared set" 0 true true pull_request "$BASE_SHA" || exit 1

# (3) …and a rename INTO the set still classifies true — `--no-renames` prints
#     BOTH sides, so closing (2) must not have cost the obvious direction.
git -C "$DR" checkout -q -b renamein "$BASE_SHA" || exit 1
git -C "$DR" mv docs/guide.md api/lib/guide.md >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm renamein >/dev/null 2>&1 || exit 1
dispatch "a rename INTO the declared set" 0 true true pull_request "$BASE_SHA" || exit 1

# ── (4) A NEWLINE INSIDE A PATH (cch-bl-nul-native-path-matcher) ────────────
# `-z` closed quoting, but the old producer's `| tr '\0' '\n'` re-opened ONE
# class: a path holding a literal NEWLINE was split into two pseudo-paths
# before the anchored ERE saw it. The dispatcher now hands the NUL records
# straight to `--match … --null`. MUTATION HOOK: ELIXIR_DISPATCH_WF=<a pre-fix copy
# of the workflow> drives these same arms through the tr producer.
#   (4a) THE FALSE SKIP. A glob anchored at BOTH ends — the derived family
#        `docs/cards/*.md`, enumerated by scripts/check-doc-budgets.sh — and the
#        path `docs/cards/a<LF>b.md`. Split, `docs/cards/a` and `b.md` each
#        miss, so the tr producer answered compile=false test=false for a path
#        IN the test set: the suite skipped under a green required context.
#   (4b) a newline inside the DIRECTORY of an in-set path, `api/li<LF>b/x.ex`.
#        The split fragment `api/li` still matches `^api(/|$)`, so this is
#        green on BOTH producers — a `dir/**` glob cannot be skipped by a
#        split, which is why (4a) needs a two-ended family to be red.
#   (4c) the filing's own example, `api<LF>foo/lib/x.ex`. Its top directory is
#        `api<LF>foo`, not `api`, so the true answer is false/false. The tr
#        producer answered true/true (its `api` fragment matches
#        `^api(/|$)`) — an over-run, not the skip the filing described.
#        Asserted so a matcher that still splits records cannot pass.
git -C "$DR" checkout -q -b nlfamily-base "$BASE_SHA" || exit 1
cp "$REAL_ROOT/scripts/check-doc-budgets.sh" "$DR/scripts/" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm nlfamily-base >/dev/null 2>&1 || exit 1
NL_BASE="$(git -C "$DR" rev-parse HEAD)"
# THE PRECONDITION: the fixture must DERIVE the family, or (4a) is vacuous.
nl_rc=0
nl_fam="$( (cd "$DR" && bash scripts/elixir-path-escape-check.sh --print-families) 2>&1 )" || nl_rc=$?
if [ "$nl_rc" -eq 0 ] && grep -qF -- 'docs/cards/*.md' <<<"$nl_fam"; then
  ok "(4) the fixture derives the two-ended family docs/cards/*.md"
else
  bad "(4) the fixture does not derive docs/cards/*.md (rc=$nl_rc) — (4a) cannot fail for the right reason. It printed: $nl_fam"
fi
git -C "$DR" checkout -q -b nlfamily "$NL_BASE" || exit 1
mkdir -p "$DR/docs/cards" || exit 1
printf 'x\n' >"$DR/docs/cards/a"$'\n'"b.md" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm nlfamily >/dev/null 2>&1 || exit 1
dispatch '(4a) a NEWLINE inside a two-ended family path (docs/cards/a<LF>b.md)' 0 false true pull_request "$NL_BASE" || exit 1
git -C "$DR" checkout -q -b nldir "$BASE_SHA" || exit 1
mkdir -p "$DR/api/li"$'\n'"b" || exit 1
printf 'x\n' >"$DR/api/li"$'\n'"b/x.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm nldir >/dev/null 2>&1 || exit 1
dispatch '(4b) a NEWLINE inside the directory of an in-set path (api/li<LF>b/x.ex)' 0 true true pull_request "$BASE_SHA" || exit 1
git -C "$DR" checkout -q -b nltop "$BASE_SHA" || exit 1
mkdir -p "$DR/api"$'\n'"foo/lib" || exit 1
printf 'x\n' >"$DR/api"$'\n'"foo/lib/x.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm nltop >/dev/null 2>&1 || exit 1
dispatch '(4c) the filing example api<LF>foo/lib/x.ex is NOT under api/' 0 false false pull_request "$BASE_SHA" || exit 1

# ── THE WORKFLOW/SCRIPT VERSION SKEW (task-3a81e68f7027ca98) ───────────────
# GitHub takes the WORKFLOW FILE for a pull_request run from the MERGE REF while
# this job checks out the PR HEAD (D34), so main's invocation used to run against
# the BRANCH's older script. Measured in cloud.yml's twin on PR #17575
# (2026-09-11, job 103113143741): exit 2, `unknown path set`, a RED required gate
# with no defect in the PR. The fixture head below carries a script that does NOT
# know the `test` set; the pin points at a ref that does.
git -C "$DR" checkout -q -b oldscript "$BASE_SHA" || exit 1
sed 's/^    compile | test) ;;$/    compile) ;;/' \
  "$REAL_ROOT/scripts/elixir-path-escape-check.sh" >"$DR/scripts/elixir-path-escape-check.sh" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm oldscript >/dev/null 2>&1 || exit 1

# THE PRECONDITION, asserted before the verdict — never inferred from it. A sed
# that matched nothing leaves the CURRENT script on the head and the arm below
# passes having measured no skew at all.
skew_rc=0
skew_out="$( (cd "$DR" && bash scripts/elixir-path-escape-check.sh --match test <<<"docs/x.md") 2>&1 )" || skew_rc=$?
if [ "$skew_rc" -eq 2 ] && has "$skew_out" "unknown path set 'test'"; then
  ok "the fixture head's script REFUSES --match test (exit 2) — the skew is real"
else
  bad "the fixture head's script still answers --match test (rc=$skew_rc, '$skew_out') — the arm below cannot fail for the right reason"
fi

# scripts/elixir-path-escape-check.sh is in BOTH sets (measured: --match compile
# and --match test both answer true for it), so the pinned answer is
# compile=true test=true. The load-bearing half is the EXIT CODE: without the
# pin this step dies on the `--match test` refusal under `set -euo pipefail`
# and emits no verdict at all.
dispatch "version skew: the head's script predates the test set name" 0 true true pull_request "$BASE_SHA" || exit 1
gate_says "path-set script: refs/heads/pinned-merge" "  …and says which ref it read the script from"

# THE NEGATIVE CONTROL for the pin: an unreadable pin ref (a conflicted PR has no
# merge ref) must NOT be silent. It warns by name and falls back to the head's own
# copy — which here is the skewed one — so the step still dies rather than
# emitting a verdict nothing measured.
PIN_REF=refs/heads/no-such-merge-ref \
  dispatch "version skew, pin UNREADABLE: warns by name, then refuses" 2 - - pull_request "$BASE_SHA"
gate_says "could NOT read scripts/elixir-path-escape-check.sh out of" "  …names the pin read that failed"

# THE FAILURE PATHS — the polarity that makes the shim safe.
# An empty diff is the ONE "cannot tell" that does not fail: a revert pair or a
# branch-sync PR nets to nothing and is perfectly legal, and the old ::error::
# left its author with a permanently red required context and no self-service
# fix. It dispatches TRUE — the full suite, measured 9m31s-16m29s: expensive,
# never wrong. Everything else still reds.
git -C "$DR" checkout -q -b emptydiff "$BASE_SHA" || exit 1
dispatch "empty diff (base == HEAD)" 0 true true pull_request "$(git -C "$DR" rev-parse HEAD)" || exit 1
gate_says "changed-file set is EMPTY" "  …and names the shape"
gate_says "::warning" "  …as a WARNING, not a brick"
gate_says "9m31s-16m29s" "  …and names the cost it just chose to pay"
dispatch "unresolvable base sha" 1 - - pull_request 0000000000000000000000000000000000000000 || exit 1
gate_says "not resolvable in this checkout" "  …and refuses to guess a base"
dispatch "missing base sha" 1 - - pull_request "" || exit 1
gate_says "carries no base sha" "  …and says why"

# a base with NO common ancestor: `git diff base...HEAD` exits 128 with a bare
# `fatal: … no merge base` and zero annotation. Named, not fatalled.
git -C "$DR" checkout -q --orphan noancestor >/dev/null 2>&1 || exit 1
git -C "$DR" rm -rq --cached . >/dev/null 2>&1 || exit 1
rm -rf "${DR:?}/api" "${DR:?}/docs" "${DR:?}/internal" || exit 1
mkdir -p "$DR/api/lib" || exit 1
printf 'z\n' >"$DR/api/lib/orphan.ex" || exit 1
git -C "$DR" add -A >/dev/null 2>&1 || exit 1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm orphan >/dev/null 2>&1 || exit 1
dispatch "a base with no common ancestor" 1 - - pull_request "$BASE_SHA" || exit 1
gate_says "share NO common ancestor" "  …and names the condition, not a raw git fatal"
gate_says "refusing a two-dot fallback" "  …and refuses the fallback that sweeps in the whole base"
echo


# ── case 11: a ZERO-CENSUS door must PROVE itself or the run refuses ─────────
# The floor table cannot judge a zero population: `0 < 0` is false however
# broken the door is, and twelve idioms sit at floor 0 AND population 0 on the
# real tree. --check therefore proves each such door on a synthetic fixture
# before it is allowed to succeed (ELIXIR_ESCAPE_IDIOM_FIXTURE).
#
# The proof runs on a SELF-SCAN, so these cases give it one: the script is
# COPIED into a fixture tree's own scripts/ directory and run from there, which
# makes that tree its checkout without ELIXIR_PATH_ESCAPE_ROOT. That is also
# what lets the mutation arms below delete a door for real.
echo "case 11: a zero-census idiom proves its detector on a synthetic case, or the run refuses"
FX_PROVE="$TMPROOT/prove"
make_fixture "$FX_PROVE" || exit 1
mkdir -p "$FX_PROVE/scripts" || exit 1
cp "$SCRIPT" "$FX_PROVE/scripts/elixir-path-escape-check.sh" || exit 1
# A self-scan also runs the routed arm (gh-36553), which wants every routed test
# on disk in the checkout. Empty stand-ins, named by the script's own table:
# they carry no read, so the census this case measures is unchanged.
prove_routed="$(printf '%s\n' .github/workflows/x.yml .github/required-checks.json | bash "$SCRIPT" --route 2>/dev/null)" || exit 1
[ -n "$prove_routed" ] || { echo "--route named no test for the case 11 stand-ins" >&2; exit 1; }
while IFS= read -r rt; do
  [ -n "$rt" ] || continue
  mkdir -p "$FX_PROVE/$(dirname -- "$rt")" || exit 1
  : >"$FX_PROVE/$rt" || exit 1
done <<EOF
$prove_routed
EOF

out="$(bash "$FX_PROVE/scripts/elixir-path-escape-check.sh" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "case 11a: a self-scan of a clean fixture checkout is green"
else
  bad "case 11a: the clean fixture self-scan redded — every arm below would prove nothing: $out"
fi
if has "$out" "detector PROVEN on a synthetic case"; then
  ok "case 11a: the zero-census doors are PROVEN, not assumed"
else
  bad "case 11a: no proof line — the zero-census arm never ran: $out"
fi
if has "$out" "idiom lib-rootattr: 0 live read(s), detector PROVEN"; then
  ok "case 11a: lib-rootattr — the one idiom with no arm anywhere in this harness — is proven"
else
  bad "case 11a: lib-rootattr is still unproven: $out"
fi

# --- 7b: a BLINDED door must be named, not counted -------------------------
# The sigil door is the mutation subject: it is the one whose deletion leaves
# every other tag intact, so a red here cannot be a collapse in disguise.
MUT_PROVE="$FX_PROVE/scripts/elixir-path-escape-check.sh"
cp "$SCRIPT" "$MUT_PROVE" || exit 1
perl -0pi -e "s/      case \"\\\$lit\" in\n        '~'\\*\\)/      case \"\\\$lit\" in\n        'ZZNEVERZZ'*)/" "$MUT_PROVE" || exit 1
if grep -q 'ZZNEVERZZ' "$MUT_PROVE"; then
  ok "case 11b: the sigil-door mutation applied (the fixture really changed)"
else
  bad "case 11b: the sigil-door mutation did NOT apply — this case would prove nothing"
fi
out="$(bash "$MUT_PROVE" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "case 11b: exit $rc (non-zero) with the sigil door blinded"
else
  bad "case 11b: a blinded door still greened — the proof is inert: $out"
fi
if has "$out" "idiom 'test-sigildir' resolved 0 reads on this tree AND did not fire on its own synthetic fixture"; then
  ok "case 11b: names the blind door and says its zero was never coverage"
else
  bad "case 11b: did not name test-sigildir as BLIND: $out"
fi
if has "$out" "idiom test-rootpipe: 0 live read(s), detector PROVEN"; then
  ok "case 11b: the OTHER zero-census doors still prove — the red is the sigil door, not a collapse"
else
  bad "case 11b: every door went dark at once, so this red says nothing about the sigil door: $out"
fi

# --- 7c: a zero-census door with NO fixture must REFUSE --------------------
# The predicate polices its own registry: adding a door and forgetting its
# fixture cannot ship as silent coverage.
cp "$SCRIPT" "$MUT_PROVE" || exit 1
perl -ni -e 'print unless m{^test-rootexec\tapi/test}' "$MUT_PROVE" || exit 1
if grep -qE '^test-rootexec\tapi/test' "$MUT_PROVE"; then
  bad "case 11c: the fixture-removal mutation did NOT apply — this case would prove nothing"
else
  ok "case 11c: the fixture row for test-rootexec is gone (the mutation applied)"
fi
out="$(bash "$MUT_PROVE" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "case 11c: exit $rc (non-zero) for a zero-census idiom with no fixture"
else
  bad "case 11c: an unprovable door passed as coverage: $out"
fi
if has "$out" "idiom 'test-rootexec' resolved 0 reads and has NO entry in ELIXIR_ESCAPE_IDIOM_FIXTURE"; then
  ok "case 11c: refuses by name rather than counting an unproven door"
else
  bad "case 11c: no NO-FIXTURE refusal: $out"
fi
rm -rf "$FX_PROVE/scripts" || exit 1
echo

# ── case 12: a read the scanner CANNOT resolve is said out loud ─────────────
# task-c605ea24bbe5066c's original shape: `Path.expand("../../../" <> rel,
# __DIR__)` where `rel` is not bound to anything the doors can reach. The
# census cannot see it, and before this arm the output was identical to a tree
# with no such read: silence, then OK.
echo "case 12: an unresolvable path expression is REPORTED, and refuses when nothing binds it"
FX_UNSEEN="$TMPROOT/unseen"
make_fixture "$FX_UNSEEN" || exit 1
cat >"$FX_UNSEEN/api/test/barkpark/unseen_test.exs" <<'EX' || exit 1
  def r, do: File.read!(Path.expand("../../../" <> mirror_rel(), __DIR__))
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_UNSEEN" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -ne 0 ]; then
  ok "case 12a: exit $rc (non-zero) on a read the scanner cannot resolve"
else
  bad "case 12a: an unresolvable read passed as OK — the original defect: $out"
fi
if has "$out" "CANNOT SEE this read: api/test/barkpark/unseen_test.exs"; then
  ok "case 12a: names the file, the line and the operand it cannot resolve"
else
  bad "case 12a: no CANNOT SEE line — the arm is silent on its own subject: $out"
fi

# --- 8b: the SAME expression, bound to a literal list, must NOT refuse -----
# The FALSE-RED control. The shape-8 door resolves this one, so a red here
# would be the gate refusing code it can in fact see — case 3j's lesson.
cat >"$FX_UNSEEN/api/test/barkpark/unseen_test.exs" <<'EX' || exit 1
  @mirrors ["design/tokens.json"]
  def r, do: Enum.map(@mirrors, fn mirror_rel -> File.read!(Path.expand("../../../" <> mirror_rel, __DIR__)) end)
EX
out="$(ELIXIR_PATH_ESCAPE_ROOT="$FX_UNSEEN" "$SCRIPT" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  ok "case 12b: the same expression bound to a literal list is green"
else
  bad "case 12b: a read the doors DO resolve was refused — a false red: $out"
fi
if has "$out" "cannot see directly: api/test/barkpark/unseen_test.exs"; then
  ok "case 12b: still REPORTED as unresolvable-at-the-read-site, not silently counted"
else
  bad "case 12b: green and silent — the honesty half is missing: $out"
fi
rm -f "$FX_UNSEEN/api/test/barkpark/unseen_test.exs" || exit 1
echo

# ── case NUL: `--match … --null` reads one path per NUL record ─────────────
# (cch-bl-nul-native-path-matcher) The dispatchers now feed `git diff -z`
# output straight in. A path holding a NEWLINE must reach the anchored ERE as
# ONE record, in both directions; newline-mode stdin must keep working for
# every other caller (scripts/which-gates.sh).
echo "case NUL: --match test --null reads NUL-terminated records"
NUL_IN="$TMPROOT/nul-match.in"
printf '%s\0%s\0' docs/x.md "docs/cards/a"$'\n'"b.md" >"$NUL_IN" || exit 1
nul_rc=0
nul_out="$(bash "$SCRIPT" --match test --null <"$NUL_IN" 2>&1)" || nul_rc=$?
if [ "$nul_rc" -eq 0 ] && [ "$nul_out" = true ]; then
  ok "--null: docs/cards/a<LF>b.md (family docs/cards/*.md) is IN the set -> true"
else
  bad "--null: docs/cards/a<LF>b.md (family docs/cards/*.md) answered '$nul_out' (rc=$nul_rc), wanted true"
fi
printf '%s\0' docs/x.md "api"$'\n'"foo/lib/x.ex" >"$NUL_IN" || exit 1
nul_rc=0
nul_out="$(bash "$SCRIPT" --match test --null <"$NUL_IN" 2>&1)" || nul_rc=$?
if [ "$nul_rc" -eq 0 ] && [ "$nul_out" = false ]; then
  ok "--null: api<LF>foo/lib/x.ex (the filing's example) is ONE record, not in the set -> false"
else
  bad "--null: api<LF>foo/lib/x.ex (the filing's example) answered '$nul_out' (rc=$nul_rc), wanted false — the matcher still splits records"
fi
printf '%s\0%s' docs/x.md "docs/cards/a"$'\n'"b.md" >"$NUL_IN" || exit 1
nul_rc=0
nul_out="$(bash "$SCRIPT" --match test --null <"$NUL_IN" 2>&1)" || nul_rc=$?
if [ "$nul_rc" -eq 0 ] && [ "$nul_out" = true ]; then
  ok "--null: an unterminated LAST record is still read"
else
  bad "--null: an unterminated last record was dropped ('$nul_out', rc=$nul_rc)"
fi
nul_rc=0
nul_out="$(printf '%s\n%s\n' docs/x.md "docs/cards/a"$'\n'"b.md" | bash "$SCRIPT" --match test 2>&1)" || nul_rc=$?
if [ "$nul_rc" -eq 0 ] && [ "$nul_out" = false ]; then
  ok "control: the same bytes read as LINES answer false — the SPLIT: both halves miss a two-ended glob, which is the false skip --null closes"
else
  bad "control: newline mode answered '$nul_out' (rc=$nul_rc), wanted false"
fi
nul_rc=0
nul_out="$(bash "$SCRIPT" --match test --nul </dev/null 2>&1)" || nul_rc=$?
if [ "$nul_rc" -eq 2 ]; then
  ok "--nul (a typo) is REFUSED with exit 2, never read as newline mode"
else
  bad "--nul exited $nul_rc ('$nul_out'), wanted 2"
fi
echo

# ── case ERE: the fork-free glob_to_ere emits the sed spelling's ERE ────────
# task-94379622c9572d2c. glob_to_ere used to be three `printf | sed` forms;
# it is now done in bash so `--match` stops paying two forks per glob. The
# ERE is what elixir.yml dispatches on, so the two spellings must agree BYTE
# FOR BYTE. The reference below is the sed spelling verbatim; the candidate
# is extracted from the live script, so an edit to either side is measured.
echo "case ERE: fork-free glob_to_ere == the sed spelling, byte for byte"
ere_ref() {
  local g="$1" body
  case "$g" in
    */'**')
      body="${g%/**}"
      printf '^%s(/|$)' "$(printf '%s' "$body" | sed -e 's/[][\\.^$*+?(){}|]/\\&/g')"
      ;;
    *'*'*)
      printf '^%s$' "$(printf '%s' "$g" |
        sed -e 's/[][\\.^$+?(){}|]/\\&/g' \
            -e 's/\*\*/@@ELIXIRDSTAR@@/g' \
            -e 's,\*,[^/]*,g' \
            -e 's,@@ELIXIRDSTAR@@,.*,g')"
      ;;
    *)
      printf '^%s$' "$(printf '%s' "$g" | sed -e 's/[][\\.^$*+?(){}|]/\\&/g')"
      ;;
  esac
}
ere_src="$(awk '/^ere_escape_var\(\) \{/{on=1} on{print} on && /^glob_to_ere\(\) \{/{last=1} last && /^\}/{exit}' "$SCRIPT")"
if ! printf '%s\n' "$ere_src" | grep -q '^glob_to_ere() {'; then
  bad "could not extract ere_escape_var..glob_to_ere from $SCRIPT — the case would measure nothing"
else
  eval "$ere_src"
  ere_globs="$(
    {
      bash "$SCRIPT" --print-set test
      bash "$SCRIPT" --print-set test --literal
      bash "$SCRIPT" --print-set compile
      printf '%s\n' 'a/b' 'a/**' 'a/*.ex' 'a/**/*.ex' '**' '*' 'a**b' 'a/*/b/**' \
        'x.y+z?(a){b}|c^d$e[f]g\h' 'weird\*star/**' 'dir with space/**' 'a/b-*.{sh,exs}'
    } | LC_ALL=C sort -u
  )"
  ere_n=0
  ere_bad=""
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    ere_n=$((ere_n + 1))
    [ "$(ere_ref "$g")" = "$(glob_to_ere "$g")" ] || ere_bad="$ere_bad $g"
  done <<EOF
$ere_globs
EOF
  if [ -z "$ere_bad" ] && [ "$ere_n" -ge 100 ]; then
    ok "all $ere_n globs (the real compile/test sets + 12 edge cases) emit the identical ERE"
  else
    bad "$ere_n globs compared; differing:$ere_bad"
  fi
  # CAN IT RED: a candidate that forgets to escape `.` must be caught.
  eval "$(printf '%s\n' "$ere_src" | sed "s/'\\.' | //")"
  if [ "$(ere_ref 'a/b.ex')" != "$(glob_to_ere 'a/b.ex')" ]; then
    ok "control: a candidate that does not escape '.' DIFFERS — the comparison can red"
  else
    bad "control: the mutated candidate still matched; the comparison is vacuous"
  fi
fi
echo

# ── case ROUTE: a workflow-only diff routes to the tests that read workflows ─
# gh-36553. #36316 changed only .github/workflows/security.yml; `--match test`
# said false, the Test job skipped, and main went red for three tips on
# coupled_artifacts_test.exs ("every derived coupling names a producer").
# `--route` names the tests that
# read such a path, so the dispatcher can run them in one cell.
# MUTATION HOOK: ELIXIR_ROUTE_SCRIPT=<a copy of origin/main's script> drives
# these arms through a script with no routing; every arm but the controls reds.
echo "case ROUTE: --route names the tests a workflow-only diff must run"
ROUTE_SCRIPT="${ELIXIR_ROUTE_SCRIPT:-$SCRIPT}"
ROUTE_IN="$TMPROOT/route.in"
route() { bash "$ROUTE_SCRIPT" --route "$@" 2>&1; }

printf '%s\0' .github/workflows/x.yml >"$ROUTE_IN" || exit 1
r_rc=0
r_out="$(route --null <"$ROUTE_IN")" || r_rc=$?
if [ "$r_rc" -eq 0 ] && grep -qxF api/test/barkpark/coupled_artifacts_test.exs <<<"$r_out"; then
  ok "a diff of only .github/workflows/x.yml (--null) selects coupled_artifacts_test.exs"
else
  bad "a diff of only .github/workflows/x.yml (--null) gave rc=$r_rc '$r_out', wanted api/test/barkpark/coupled_artifacts_test.exs"
fi
if [ "$r_rc" -eq 0 ] && grep -qxF api/test/barkpark/pds_door_census_test.exs <<<"$r_out"; then
  ok "…and pds_door_census_test.exs, whose census greps .github/workflows"
else
  bad "…pds_door_census_test.exs is missing from '$r_out'"
fi
# the control: the same path is NOT in the TEST set, so before routing the
# dispatcher answered test=false and the Test job skipped.
r_mrc=0
r_match="$(bash "$SCRIPT" --match test --null <"$ROUTE_IN" 2>&1)" || r_mrc=$?
if [ "$r_mrc" -eq 0 ] && [ "$r_match" = false ]; then
  ok "control: --match test says false for it — routing is the only thing that runs a test"
else
  bad "control: --match test said '$r_match' (rc=$r_mrc) for .github/workflows/x.yml; the routing case no longer measures the gap"
fi

r_rc=0
r_out="$(printf '%s\n' .github/required-checks.json | route)" || r_rc=$?
if [ "$r_rc" -eq 0 ] && [ "$r_out" = api/test/barkpark/coupled_artifacts_test.exs ]; then
  ok "line mode: .github/required-checks.json selects coupled_artifacts_test.exs only"
else
  bad "line mode: .github/required-checks.json gave '$r_out' (rc=$r_rc)"
fi

r_rc=0
r_out="$(printf '%s\n' docs/guide.md api/lib/a.ex .github/workflowsX/a.yml .github/x.yml | route)" || r_rc=$?
if [ "$r_rc" -eq 0 ] && [ -z "$r_out" ]; then
  ok "nothing routes for docs, api/lib, .github/workflowsX/ or another .github file (anchored globs)"
else
  bad "a diff with no workflow file routed to '$r_out' (rc=$r_rc)"
fi

r_rc=0
r_out="$(route </dev/null)" || r_rc=$?
if [ "$r_rc" -eq 0 ] && [ -z "$r_out" ]; then
  ok "an empty diff routes nothing (the dispatcher decides empty diffs itself)"
else
  bad "an empty diff routed to '$r_out' (rc=$r_rc)"
fi

r_rc=0
r_out="$(route --nul </dev/null)" || r_rc=$?
if [ "$r_rc" -eq 2 ]; then
  ok "--route --nul (a typo) is REFUSED with exit 2"
else
  bad "--route --nul exited $r_rc ('$r_out'), wanted 2"
fi

# the routed arm of --check: on the real tree it ran and passed…
if has "$REAL_CHECK_OUT" "routed row(s), each naming a test on disk"; then
  ok "--check on this tree verified every routed test is on disk"
else
  bad "--check on this tree printed no routed-arm verdict"
fi
# …and a row whose test is gone REDS it: a copy of the script with one row
# repointed, its routed arm run against this checkout.
mkdir -p "$TMPROOT/route-rot" || exit 1
sed 's|coupled_artifacts_test\.exs\(	CoupledArtifacts\.derive\)|renamed_away_test.exs\1|' \
  "$SCRIPT" >"$TMPROOT/route-rot/elixir-path-escape-check.sh" || exit 1
if grep -qF 'renamed_away_test.exs	CoupledArtifacts.derive' "$TMPROOT/route-rot/elixir-path-escape-check.sh"; then
  r_rc=0
  r_out="$(ELIXIR_PATH_ESCAPE_ROOT="$REAL_ROOT" ELIXIR_FAMILY_ROOT="$REAL_ROOT" \
    bash "$TMPROOT/route-rot/elixir-path-escape-check.sh" --check-routes 2>&1)" || r_rc=$?
  if [ "$r_rc" -eq 1 ] && has "$r_out" "renamed_away_test.exs, which is not on disk"; then
    ok "a routed row naming a missing test reds --check-routes (exit 1) and names the file"
  else
    bad "a routed row naming a missing test gave rc=$r_rc: $r_out"
  fi
  r_rc=0
  r_out="$(ELIXIR_PATH_ESCAPE_ROOT="$REAL_ROOT" ELIXIR_FAMILY_ROOT="$REAL_ROOT" \
    bash "$SCRIPT" --check-routes 2>&1)" || r_rc=$?
  if [ "$r_rc" -eq 0 ]; then
    ok "control: the unmutated table passes --check-routes on the same checkout"
  else
    bad "control: the unmutated table failed --check-routes (rc=$r_rc): $r_out"
  fi
else
  bad "could not repoint a routed row in a copy of the script — the rot arm measures nothing"
fi
echo

echo "----"
# Non-vacuity floor: 441 assertions on 2026-12-18 (e66334a845). Some arms are
# DERIVED from the tree (family rows, seam roots, meter reads, idiom floors), so
# the floor leaves room for a legitimate retirement but not a gutted run.
[ "$PASS" -ge 420 ] || { echo "only $PASS assertions passed, expected >= 420 — the harness shrank" >&2; exit 2; }
harness_finish "elixir-path-escape-check.test.sh"
