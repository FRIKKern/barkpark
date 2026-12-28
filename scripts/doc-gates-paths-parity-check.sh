#!/usr/bin/env bash
#
# doc-gates-paths-parity-check.sh — by default, check that lane-gates.yml
# uses the shared .github/ci-paths/doc.txt list and gates jobs.doc-gates
# on the dispatcher's doc flag. For workflows with separate trigger lists,
# compare push and pull_request sets for both paths and paths-ignore.
#
# WHY THIS EXISTS (CI gate-wiring + spec-generator wave, cgsiw-s3)
# -----------------------------------------------------------------------------
# The premise of the whole wave: a guard can be perfectly written and still
# vacuous AS A GATE if the wiring never invokes it on the PR that breaks it.
# doc-gates originally hosted roughly fourteen guards behind a `paths:`
# filter twice, because push and pull_request each carried their
# own copy. Two hand-maintained copies of a 70-entry list is a drift machine.
# The two failure directions are NOT symmetric and both are silent:
#
#   * an entry on `pull_request` but not on `push` — the gate checks the PR and
#     then goes dark on the merge, so a main-only regression (a direct push, or
#     a merge that resolves differently than either parent) is never
#     re-asserted.
#   * an entry on `push` but not on `pull_request` — the gate reds AFTER the
#     merge, on protected main, which is the failure mode this epic exists to
#     remove: a permanently-correct red nobody can land a fix through.
#
# It HAD ALREADY DRIFTED when this guard was written, which is the point. On
# origin/main then, `push.paths` carried `api/test/**/*.exs` and
# `pull_request.paths` did not — 70 globs against 69. That specific asymmetry
# was behaviourally harmless because `**/*.exs` is in BOTH lists and subsumes
# it, and THAT is exactly why it went unnoticed: a harmless drift and a
# load-bearing one arrive by the identical mechanism (someone edits one list and
# not the other) and look identical in a diff. A guard is cheap and re-earns
# itself every run; a code review does not. That entry was added to
# `pull_request.paths` by cgsiw-s5-doc-gates-paths-gaps, and its pin deleted in
# the same change (see THE PIN below); the lists are set-equal at 87/87 today.
#
# `paths-ignore`, THE OTHER HALF OF THE FILTER (cgsiw-parity-paths-ignore-blind-spot)
# -----------------------------------------------------------------------------
# `paths` is not the only hand-maintained trigger list GitHub honours. A
# `paths-ignore:` block SUBTRACTS from the trigger set, it is per-side exactly
# like `paths` is, and it is edited by the same hand in the same file — so a
# `paths-ignore` added to `push` and forgotten on `pull_request` reproduces both
# silent failures above, with the polarity inverted and therefore harder to
# read: the PR keeps running the gate green while the MERGE quietly stops
# triggering it.
#
# Nothing in this repo uses `paths-ignore` today, on either side of either
# watched file. That is exactly why the original guard shipped blind to it and
# reported OK: it was complete for the file as it STOOD, and silent about the
# file as it might become. This arm distinguishes THREE states, not two:
#
#   * absent from BOTH sides — the state today. Symmetric, so it is a GREEN,
#     and it is now printed by name. "No drift" and "not looked at" were the
#     same output before this change, which is the whole finding.
#   * present on ONE side only — DRIFT (exit 1). The finding is the KEY, not a
#     glob: there is nothing to set-compare, and the guard says so and names
#     the side that is missing it rather than manufacturing a glob diff.
#   * present on BOTH — the globs are set-compared exactly like `paths`, with
#     the same one-sided reporting and the same pin machinery. A paths-ignore
#     pin is KEY-QUALIFIED — `<side>:paths-ignore:<glob>` — so it cannot
#     collide with a `paths` pin naming the same glob; an unqualified
#     `<side>:<glob>` pin still means `paths`.
#
# A present-but-EMPTY `paths-ignore` (`[]`, or null) is HARNESS-UNAVAILABLE, not
# an absence. `[] == []` is the same vacuous green the `paths` arm already
# refuses, and reading a half-finished edit as "there is no paths-ignore here"
# would hand that green straight back through the new arm.
#
# NOT BYTE-ANCHORED, and it inherits no anchoring. The extraction is a PyYAML
# parse of the whole document that reads `paths-ignore` off the same `on.<side>`
# mapping `paths` comes from, so a quoted `"pull_request":`, a flow mapping, or
# any other legal spelling is handled by the parser rather than by a line-shape
# assumption. There is no sed sweep in this file for the new arm to inherit one
# from, and the arm adds none.
#
# THE PIN, AND WHY IT IS NOT A WAIVER
# -----------------------------------------------------------------------------
# The one-sided entry above WAS PINNED in KNOWN_ONE_SIDED below rather than
# fixed here, because .github/workflows/doc-gates.yml was owned by a sibling
# slice this wave (cgsiw-s1) and a second writer would have collided with it.
# The pin set is now EMPTY: cgsiw-s5 added `api/test/**/*.exs` to
# `pull_request.paths` and deleted the pin line in the same change, which is
# exactly the retirement the mechanism below was built to force. The grammar and
# both selftest arms stay — the next drift that needs buying will use them. The
# pin is a ratchet, not a waiver, and it cuts BOTH ways:
#
#   * any one-sided entry that is NOT pinned reds immediately (exit 1). The pin
#     buys today's known drift, never tomorrow's.
#   * a pinned entry that has STOPPED drifting also reds (exit 1, STALE PIN).
#     So the PR that finally adds `api/test/**/*.exs` to `pull_request.paths`
#     must delete its pin line in the same change. The pin cannot rot into a
#     permanent blind spot, because it retires itself loudly.
#
# The one-line fix was handed to cgsiw-s5-doc-gates-paths-gaps, which owns
# doc-gates.yml's paths block after cgsiw-s1 landed. Removing the pin line here
# was part of that fix, and the STALE PIN red is what demanded it: the parity
# run on the fixing branch reported the pin stale before the pin was deleted.
#
# FAIL CLOSED. Scanning zero globs is the vacuous pass this guard exists to
# refuse. A doc-gates.yml that cannot be read, cannot be parsed, has no
# push/pull_request `paths:` block, or has a block that extracts to ZERO
# entries, is a HARNESS FAILURE — exit 2 with a `HARNESS-UNAVAILABLE:` line —
# never a pass. An unparseable workflow is precisely when a parity claim is
# worth least, so it must not be able to produce one.
#
# MUTATION-PROVEN, ARM BY ARM. The bundled `--selftest` drives THIS script over
# mktemp fixtures in both directions for BOTH keys (a matched pair PASSES and a
# one-sided pair REDS — a guard that only ever reds is not a measurement
# either), plus the fail-closed arm and the unknown-argument refusal. Each
# comparison was then disarmed in a scratch copy to prove the selftest reds when
# that arm stops guarding. Re-run in full at cgsiw-parity-paths-ignore-blind-spot
# (the counts below supersede the 15-case ones from #12633):
#
#     armed:    doc-gates-paths-parity-check --selftest: 22 passed, 0 failed, rc 0
#
#     disarm A (the `paths` set comparison): both `comm` lines in the MUT-SETCMP
#               block replaced by `true` in a scratch copy — 18 passed, 4
#               FAILED, rc 1. The four reds are the `paths` drift-detectors:
#               "push-only entry reds" and "pull_request-only entry reds" both
#               returned rc 0 with an "OK — 2 globs on push, 1 on pull_request"
#               line (the vacuous green), and the two pin cases inverted,
#               because a guard that sees no drift necessarily reports every pin
#               as STALE. Every paths-ignore case stayed GREEN — the two arms
#               are independent, and disarming one does not smear over the
#               other.
#
#     disarm B (the paths-ignore arm): the three branch conditions of the
#               MUT-IGNORE block replaced by `false` in a scratch copy, so no
#               presence drift is ever recorded and no paths-ignore glob is ever
#               compared — 18 passed, 4 FAILED, rc 1. The four reds are exactly
#               the new drift-detectors: both one-sided-KEY cases returned rc 0
#               with "OK — 2 globs on push, 2 on pull_request" (the vacuous
#               green this slice exists to remove), the one-sided-ENTRY case
#               returned rc 0, and the paths-ignore pin case inverted to STALE
#               PIN for the same reason as above. The symmetric and
#               absent-from-both cases stayed green, correctly: they are the
#               green arm and do not depend on the comparison. Every `paths`
#               case stayed green.
#
# HERMETIC: no network, no `bp`, no `gh`, writes only under mktemp. python3 +
# PyYAML is the only dependency, and its absence is exit 2, never a skip.
#
# USAGE
#   doc-gates-paths-parity-check.sh              # the tripwire (CI + local gate)
#   doc-gates-paths-parity-check.sh --selftest   # mutation-prove both directions
#
# EXIT CODES
#   0  the twin lists are set-equal, `paths` AND `paths-ignore` (modulo pinned,
#      still-current entries). paths-ignore absent from both sides is set-equal.
#   1  drift: an unpinned one-sided entry, a one-sided `paths-ignore:` KEY, or a
#      stale pin
#   2  harness unavailable, or an argument this script does not understand

set -euo pipefail

SELF="doc-gates-paths-parity-check"
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_TARGET="$REPO_ROOT/.github/workflows/doc-gates.yml"  # fold-proof: absence-probe (its ABSENCE selects fold_check)
# THE FOLD (PR F). doc-gates.yml is now the Doc part of lane-gates.yml and
# its two twin lists became ONE file, .github/ci-paths/doc.txt, which the host's
# Dispatch job reads for push AND pull_request alike. The drift this guard was
# built for is then impossible by construction; what can still go wrong is the
# list reappearing as twin `on.*.paths` in the host, the list going missing,
# or doc-gates dropping the dispatch flag. The default run checks all three.
# The parity check still runs on shell-harnesses.yml.
FOLD_HOST="$REPO_ROOT/.github/workflows/lane-gates.yml"
FOLD_LIST="$REPO_ROOT/.github/ci-paths/doc.txt"

# DOC_GATES_PATHS_PARITY_TARGET retargets the read at another file. Two callers:
# the selftest (fixtures), and the LIVE shell-harnesses.yml invocation in the
# doc-gates-paths-parity job — added after the 2026-09-01 measurement found that
# file's twin lists had drifted 94 vs 85 with nine one-way entries, the exact
# hazard this guard was built for, on a file it did not watch.
TARGET="${DOC_GATES_PATHS_PARITY_TARGET:-$DEFAULT_TARGET}"

# The pinned one-sided entries, one per line, as `<side-it-is-ON>:<glob>` for a
# `paths` entry, or `<side-it-is-ON>:paths-ignore:<glob>` for a paths-ignore
# one. A one-sided paths-ignore KEY is deliberately NOT pinnable: a pin buys a
# known glob-level asymmetry, and a whole trigger key present on one side only
# is not a rounding error somebody should be able to park here.
# See "THE PIN, AND WHY IT IS NOT A WAIVER" above: an entry here must STILL be
# one-sided or the guard reds. Deleting a line is how the fix lands.
# EMPTY on purpose (cgsiw-s5): the one drift this ever bought,
# `push:api/test/**/*.exs`, is fixed in doc-gates.yml. An empty pin set means
# EVERY one-sided entry reds, which is the intended resting state.
KNOWN_ONE_SIDED=''

# The pin set is env-overridable ONLY when the target has been retargeted away
# from the real doc-gates.yml. For the DEFAULT target there is deliberately NO
# environment hatch that can silence the gate. For a retargeted LIVE run the
# pins arrive from the workflow step that sets the env — which is the same
# reviewed surface as this constant, so a pin cannot appear without a diff in
# .github/workflows/ any more than one can appear here.
if [ "$TARGET" != "$DEFAULT_TARGET" ]; then
  KNOWN_ONE_SIDED="${DOC_GATES_PATHS_PARITY_PINS-}"
fi

harness_unavailable() {
  echo "HARNESS-UNAVAILABLE: $SELF: $1"
  exit 2
}

# ---------------------------------------------------------------------------
# extract — the trigger glob lists, as `<side><TAB><key><TAB><glob>` lines
# ---------------------------------------------------------------------------
# A REAL yaml parse, not a sed sweep: "unparseable" has to be a state this guard
# can reach and refuse, and only a parser can report it. PyYAML resolves the
# bare `on:` key to the boolean True (YAML 1.1), so both spellings are tried.
extract_paths() {
  python3 - "$TARGET" <<'PY'
import sys

try:
    import yaml
except Exception as exc:  # any import failure is unavailability, never a skip
    print("python3 cannot import yaml (%s)" % exc, file=sys.stderr)
    sys.exit(3)

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as fh:
        doc = yaml.safe_load(fh)
except Exception as exc:  # read/parse failure is unavailability, never a skip
    print("cannot parse %s (%s)" % (path, exc), file=sys.stderr)
    sys.exit(3)

if not isinstance(doc, dict):
    print("%s did not parse to a mapping" % path, file=sys.stderr)
    sys.exit(3)

# `on:` resolves to the YAML 1.1 boolean True; accept the quoted spelling too.
triggers = doc.get(True, doc.get("on"))
if not isinstance(triggers, dict):
    print("%s has no `on:` mapping" % path, file=sys.stderr)
    sys.exit(3)

out = []
for side in ("push", "pull_request"):
    block = triggers.get(side)
    if not isinstance(block, dict):
        print("%s has no `on.%s:` mapping" % (path, side), file=sys.stderr)
        sys.exit(3)
    if "paths" not in block:
        print("%s has no `on.%s.paths:` block" % (path, side), file=sys.stderr)
        sys.exit(3)
    globs = block.get("paths")
    if not isinstance(globs, list):
        print("%s: on.%s.paths is not a list" % (path, side), file=sys.stderr)
        sys.exit(3)
    for g in globs:
        if not isinstance(g, str) or not g.strip():
            print("%s: on.%s.paths has a non-string entry" % (path, side), file=sys.stderr)
            sys.exit(3)
        out.append("%s\tpaths\t%s" % (side, g))

    # `paths-ignore` is OPTIONAL: absent from BOTH sides is the state of every
    # workflow in this repo today and is not a finding. Present on ONE side is,
    # and that verdict is the shell's to make — this only reports what is there.
    # Present-but-unusable is refused right here rather than reported as an
    # absence: a null or `[]` block is a half-finished edit, and reading it as
    # "no paths-ignore" would turn the vacuous shape into a green.
    if "paths-ignore" not in block:
        continue
    ignores = block.get("paths-ignore")
    if not isinstance(ignores, list) or not ignores:
        print(
            "%s: on.%s.paths-ignore is present but not a non-empty list"
            " — scanning zero globs is the vacuous pass this guard exists to refuse"
            % (path, side),
            file=sys.stderr,
        )
        sys.exit(3)
    for g in ignores:
        if not isinstance(g, str) or not g.strip():
            print("%s: on.%s.paths-ignore has a non-string entry" % (path, side), file=sys.stderr)
            sys.exit(3)
        out.append("%s\tpaths-ignore\t%s" % (side, g))

sys.stdout.write("\n".join(out) + ("\n" if out else ""))
PY
}

# ---------------------------------------------------------------------------
# check — set-equality of the two lists, against the pin
# ---------------------------------------------------------------------------
check() {
  # Byte collation everywhere: sort and comm must agree or the set difference is
  # a locale artefact rather than a finding.
  export LC_ALL=C

  command -v python3 >/dev/null 2>&1 \
    || harness_unavailable "python3 is not on PATH — the workflow is yaml-parsed with it"
  [ -f "$TARGET" ] \
    || harness_unavailable "cannot read $TARGET — the parity clause has nothing to scan (a failure, never a skip)"

  local raw rc=0
  raw="$(extract_paths 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    harness_unavailable "$(printf '%s' "$raw" | tr '\n' ' ')"
  fi

  local push_list pr_list n_push n_pr
  push_list="$(printf '%s\n' "$raw" | awk -F'\t' '$1=="push" && $2=="paths"{print $3}' | sort -u)"
  pr_list="$(printf '%s\n' "$raw" | awk -F'\t' '$1=="pull_request" && $2=="paths"{print $3}' | sort -u)"
  n_push="$(printf '%s' "$push_list" | grep -c . || true)"
  n_pr="$(printf '%s' "$pr_list" | grep -c . || true)"

  # THE FAIL-CLOSED ARM. A block that extracts to zero globs would make every
  # comparison below trivially satisfiable — scanning zero globs is the vacuous
  # pass this guard exists to refuse.
  [ "$n_push" -gt 0 ] \
    || harness_unavailable "on.push.paths extracted 0 globs from $TARGET — scanning zero globs is the vacuous pass this guard exists to refuse"
  [ "$n_pr" -gt 0 ] \
    || harness_unavailable "on.pull_request.paths extracted 0 globs from $TARGET — scanning zero globs is the vacuous pass this guard exists to refuse"

  # The paths-ignore twins. Absent from BOTH sides is the state of every
  # workflow in this repo today: symmetric, therefore GREEN, and n_*_ign is 0 on
  # both. It is NOT the fail-closed shape the two assertions above catch — there
  # is nothing to scan, as opposed to a list that should have entries and does
  # not. A `paths-ignore: []` never reaches here; the extractor refuses it.
  local push_ign pr_ign n_push_ign n_pr_ign
  push_ign="$(printf '%s\n' "$raw" | awk -F'\t' '$1=="push" && $2=="paths-ignore"{print $3}' | sort -u)"
  pr_ign="$(printf '%s\n' "$raw" | awk -F'\t' '$1=="pull_request" && $2=="paths-ignore"{print $3}' | sort -u)"
  n_push_ign="$(printf '%s' "$push_ign" | grep -c . || true)"
  n_pr_ign="$(printf '%s' "$pr_ign" | grep -c . || true)"

  # `push:<glob>` for every glob on push and not on pull_request, and mirrored.
  # MUT-SETCMP: the two comm(1) invocations below ARE the set comparison. The
  # disarm proof recorded in this file's header neuters exactly this block and
  # watches the selftest go red.
  local one_sided
  one_sided="$(
    {
      comm -23 <(printf '%s\n' "$push_list") <(printf '%s\n' "$pr_list") | sed 's/^/push:/'
      comm -13 <(printf '%s\n' "$push_list") <(printf '%s\n' "$pr_list") | sed 's/^/pull_request:/'
    } | grep -Ev '^(push|pull_request):$' | sort || true
  )"

  # MUT-IGNORE: the paths-ignore arm. THREE states, not two — the KEY being
  # present on one side only is itself the finding, and it has no globs to
  # compare, so it is carried separately rather than squeezed into the set
  # difference. Disarming this block is what the header's second disarm proof
  # neuters. paths-ignore one-sided entries are tagged `<side>:paths-ignore:`
  # inside `one_sided` so they share the pin machinery without colliding with a
  # `paths` glob of the same name.
  local ignore_presence_drift=""
  if [ "$n_push_ign" -gt 0 ] && [ "$n_pr_ign" -eq 0 ]; then
    ignore_presence_drift="push"
  elif [ "$n_pr_ign" -gt 0 ] && [ "$n_push_ign" -eq 0 ]; then
    ignore_presence_drift="pull_request"
  elif [ "$n_push_ign" -gt 0 ]; then
    one_sided="$(
      {
        printf '%s\n' "$one_sided" | grep . || true
        comm -23 <(printf '%s\n' "$push_ign") <(printf '%s\n' "$pr_ign") | sed 's/^/push:paths-ignore:/'
        comm -13 <(printf '%s\n' "$push_ign") <(printf '%s\n' "$pr_ign") | sed 's/^/pull_request:paths-ignore:/'
      } | grep -Ev '^(push|pull_request):(paths-ignore:)?$' | sort || true
    )"
  fi

  local pinned
  pinned="$(printf '%s\n' "${KNOWN_ONE_SIDED-}" | grep . | sort -u || true)"

  local unpinned stale problems=0
  unpinned="$(comm -23 <(printf '%s\n' "$one_sided" | grep . || true) \
                       <(printf '%s\n' "$pinned"    | grep . || true) || true)"
  stale="$(comm -13 <(printf '%s\n' "$one_sided" | grep . || true) \
                    <(printf '%s\n' "$pinned"    | grep . || true) || true)"

  # A token is `<side>:<glob>` for a `paths` entry and `<side>:paths-ignore:<glob>`
  # for a paths-ignore one; `key` is the difference and it is NOT guessed from
  # the glob's shape.
  local line side glob other key keylabel
  decode_token() {
    side="${1%%:*}"
    glob="${1#*:}"
    key="paths"
    case "$glob" in
      paths-ignore:*)
        key="paths-ignore"
        glob="${glob#paths-ignore:}"
        ;;
    esac
    keylabel=""
    [ "$key" = "paths-ignore" ] && keylabel=" (paths-ignore)"
    other="pull_request"
    [ "$side" = "pull_request" ] && other="push"
    return 0
  }

  if [ -n "$ignore_presence_drift" ]; then
    other="pull_request"
    [ "$ignore_presence_drift" = "pull_request" ] && other="push"
    echo "::error::$SELF: DRIFT: on.$ignore_presence_drift has a \`paths-ignore:\` block but on.$other does not — a trigger KEY present on one side only is the same asymmetry, by the same hand-edit, that this guard exists to catch" >&2
    echo "::error::$SELF: a one-sided paths-ignore SUBTRACTS from one event's trigger set and not the other's: mirror it onto on.$other, or delete it." >&2
    problems=$((problems + 1))
  fi

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    decode_token "$line"
    echo "::error::$SELF: DRIFT: '$glob' is on on.$side.$key but MISSING from on.$other.$key" >&2
    problems=$((problems + 1))
  done <<< "$unpinned"

  while IFS= read -r line; do
    [ -n "$line" ] || continue
    decode_token "$line"
    echo "::error::$SELF: STALE PIN: '$glob' is pinned as $side-only$keylabel but the two lists now agree on it — delete its line from KNOWN_ONE_SIDED in scripts/$SELF.sh" >&2
    problems=$((problems + 1))
  done <<< "$stale"

  if [ "$problems" -gt 0 ]; then
    echo "$SELF: $problems problem(s) — the push and pull_request trigger lists have drifted" >&2
    echo "$SELF: the twin lists must stay set-equal, paths AND paths-ignore; edit BOTH sides or neither." >&2
    return 1
  fi

  # The pinned, still-current entries are reported loudly on the GREEN path too:
  # a green that quietly carries a known asymmetry is how the next reader learns
  # the wrong lesson.
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    decode_token "$line"
    echo "$SELF: NOTE: '$glob' is $side-only$keylabel and PINNED (known drift, owner cgsiw-s5-doc-gates-paths-gaps)"
  done <<< "$pinned"

  # The paths-ignore verdict is printed on the GREEN path too, and names which
  # of its two greens this is. "absent from both" and "present and set-equal"
  # are different facts, and a reader who cannot tell them apart cannot tell
  # either from "not looked at" — which is what this run said before
  # cgsiw-parity-paths-ignore-blind-spot.
  if [ "$n_push_ign" -gt 0 ] || [ "$n_pr_ign" -gt 0 ]; then
    echo "$SELF: paths-ignore: $n_push_ign on push, $n_pr_ign on pull_request, set-equal modulo the pin"
  else
    echo "$SELF: paths-ignore: absent from both sides (symmetric — nothing to compare)"
  fi
  echo "$SELF: OK — $n_push globs on push, $n_pr on pull_request, set-equal modulo the pin ($TARGET)"
  return 0
}

# ---------------------------------------------------------------------------
# --selftest — BOTH directions, over mktemp fixtures, planting nothing
# ---------------------------------------------------------------------------
ST_PASS=0
ST_FAIL=0
# The fixture dir is a GLOBAL, not a `local`: the EXIT trap fires after the
# function frame is gone, so `set -u` would turn a `local tmp` into an
# unbound-variable error inside the cleanup itself — a red that has nothing to
# do with the verdict.
ST_TMP=""

st_ok() { ST_PASS=$((ST_PASS + 1)); echo "  PASS  $1"; }
st_no() { ST_FAIL=$((ST_FAIL + 1)); echo "  FAIL  $1"; }

# run_case <label> <expected-rc> <fixture> <pins> <needle-that-must-appear>
run_case() {
  local label="$1" want="$2" fixture="$3" pins="$4" needle="$5"
  local out rc=0
  out="$(DOC_GATES_PATHS_PARITY_TARGET="$fixture" DOC_GATES_PATHS_PARITY_PINS="$pins" \
        bash "${BASH_SOURCE[0]}" 2>&1)" || rc=$?
  # HERE-STRING, NOT A PIPE (cgsiw-s5). `printf ... | grep -qF` is an
  # EARLY-EXIT pipe reader under `set -o pipefail` (line 153): grep -q exits on
  # the first match, printf takes SIGPIPE, the pipeline reports 141, and this
  # `&&` reads a REAL MATCH AS A MISS. It is load-dependent, so it presents as a
  # flaky selftest — measured on origin/main at ~1 spurious FAIL in 3 runs on a
  # busy box, always on whichever arm's `$out` is longest. Same defect class as
  # #16182 in the two doc gates. A here-string has no second process and cannot
  # SIGPIPE.
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<<"$out"; then
    st_ok "$label (rc=$rc)"
  else
    st_no "$label — expected rc=$want with '$needle', got rc=$rc"
    printf '%s\n' "$out" | sed 's/^/          /'
  fi
}

# write_fixture <file> <push-paths> <pr-paths> [<push-paths-ignore>] [<pr-paths-ignore>]
# All lists are newline-separated. The two paths-ignore arguments are OPTIONAL
# and an EMPTY one omits the `paths-ignore:` key entirely rather than writing an
# empty block — "the key is not there" and "the key is there and empty" are
# different states to this guard (green-if-symmetric vs HARNESS-UNAVAILABLE),
# and a fixture writer that could not express both would leave one untested.
write_fixture() {
  local file="$1" push="$2" pr="$3" push_ign="${4-}" pr_ign="${5-}"
  {
    echo "name: fixture"
    echo "on:"
    echo "  push:"
    echo "    branches: [main]"
    echo "    paths:"
    printf '%s\n' "$push" | grep . | sed 's/^/      - "/; s/$/"/' || true
    if grep -q . <<<"$push_ign"; then
      echo "    paths-ignore:"
      printf '%s\n' "$push_ign" | grep . | sed 's/^/      - "/; s/$/"/' || true
    fi
    echo "  pull_request:"
    echo "    paths:"
    printf '%s\n' "$pr" | grep . | sed 's/^/      - "/; s/$/"/' || true
    if grep -q . <<<"$pr_ign"; then
      echo "    paths-ignore:"
      printf '%s\n' "$pr_ign" | grep . | sed 's/^/      - "/; s/$/"/' || true
    fi
    echo "jobs:"
    echo "  noop:"
    echo "    runs-on: ubuntu-latest"
    echo "    steps:"
    echo "      - run: true"
  } > "$file"
}

selftest() {
  local tmp
  ST_TMP="$(mktemp -d)"
  trap 'if [ -n "${ST_TMP:-}" ]; then rm -rf "$ST_TMP"; fi' EXIT
  tmp="$ST_TMP"

  echo "$SELF --selftest: fixtures under $tmp (nothing is written to the tree)"

  # ── direction 1: a MATCHED pair PASSES. A guard that only ever reds is not a
  # measurement either — the green arm has to be exercised too.
  write_fixture "$tmp/matched.yml" $'**/*.md\n**/*.ex\nscripts/foo.sh' $'**/*.md\n**/*.ex\nscripts/foo.sh'
  run_case "a matched pair passes" 0 "$tmp/matched.yml" "" \
    "3 globs on push, 3 on pull_request"

  # ── direction 2: a one-sided pair REDS, with the missing side named.
  write_fixture "$tmp/push_only.yml" $'**/*.md\napi/test/**/*.exs' $'**/*.md'
  run_case "push-only entry reds" 1 "$tmp/push_only.yml" "" \
    "'api/test/**/*.exs' is on on.push.paths but MISSING from on.pull_request.paths"

  write_fixture "$tmp/pr_only.yml" $'**/*.md' $'**/*.md\nweb/**/*.tsx'
  run_case "pull_request-only entry reds" 1 "$tmp/pr_only.yml" "" \
    "'web/**/*.tsx' is on on.pull_request.paths but MISSING from on.push.paths"

  # ── ordering is not drift: these are SETS, not sequences.
  write_fixture "$tmp/reordered.yml" $'b\na\nc' $'c\nb\na'
  run_case "a reordered but equal pair passes (sets, not sequences)" 0 "$tmp/reordered.yml" "" \
    "3 globs on push, 3 on pull_request"

  # ── the paths-ignore arm (cgsiw-parity-paths-ignore-blind-spot). Before it,
  # every fixture below returned "OK — N globs on push, N on pull_request": the
  # guard read `paths` and nothing else, so a one-sided `paths-ignore:` — the
  # identical asymmetry, produced by the identical hand-edit — was a GREEN.

  # Absence from BOTH sides is the live state of every workflow in this repo and
  # must stay a pass. It is asserted on its own line, not inferred from rc=0:
  # "symmetric" and "never looked at" are the same exit code and the whole point
  # of this slice is that they were the same OUTPUT too.
  run_case "paths-ignore absent from BOTH sides is symmetric, not drift" 0 \
    "$tmp/matched.yml" "" "paths-ignore: absent from both sides"

  # DIRECTION 1: the key on push only. This is the nastier polarity — the PR
  # keeps running the gate green while the merge quietly stops triggering it.
  write_fixture "$tmp/ignore_push_only.yml" $'**/*.md\n**/*.ex' $'**/*.md\n**/*.ex' \
    $'docs/**' ''
  run_case "a paths-ignore on push only reds" 1 "$tmp/ignore_push_only.yml" "" \
    'on.push has a `paths-ignore:` block but on.pull_request does not'

  # DIRECTION 2: the key on pull_request only.
  write_fixture "$tmp/ignore_pr_only.yml" $'**/*.md\n**/*.ex' $'**/*.md\n**/*.ex' \
    '' $'docs/**'
  run_case "a paths-ignore on pull_request only reds" 1 "$tmp/ignore_pr_only.yml" "" \
    'on.pull_request has a `paths-ignore:` block but on.push does not'

  # A MATCHED pair of paths-ignore blocks passes — the green arm of the new
  # comparison. A guard that reds on every paths-ignore would be a ban on the
  # key, not a parity check.
  write_fixture "$tmp/ignore_symmetric.yml" $'**/*.md\n**/*.ex' $'**/*.md\n**/*.ex' \
    $'docs/**\nREADME.md' $'README.md\ndocs/**'
  run_case "a symmetric (and reordered) paths-ignore pair passes" 0 \
    "$tmp/ignore_symmetric.yml" "" "paths-ignore: 2 on push, 2 on pull_request, set-equal"

  # Present on BOTH sides but with a one-sided ENTRY: the key-presence check is
  # satisfied and the glob set-difference is what has to catch this. Without a
  # separate case, disarming the comparison while keeping the presence check
  # would still show green here.
  write_fixture "$tmp/ignore_glob_drift.yml" $'**/*.md' $'**/*.md' \
    $'docs/**\nREADME.md' $'README.md'
  run_case "a one-sided paths-ignore ENTRY reds even when both sides have the key" 1 \
    "$tmp/ignore_glob_drift.yml" "" \
    "'docs/**' is on on.push.paths-ignore but MISSING from on.pull_request.paths-ignore"

  # The pin grammar reaches paths-ignore too, and is written with the key in it
  # (`<side>:paths-ignore:<glob>`) so it cannot collide with a `paths` pin for a
  # glob of the same name. An unqualified `<side>:<glob>` pin still means paths.
  # This case exists because a documented pin format nobody exercises is a claim,
  # not a mechanism.
  run_case "a paths-ignore pin is key-qualified and passes with a NOTE" 0 \
    "$tmp/ignore_glob_drift.yml" 'push:paths-ignore:docs/**' \
    "is push-only (paths-ignore) and PINNED"

  # An EMPTY paths-ignore block is not an absence. `[] == []` is the vacuous
  # green the paths arm already refuses, and reading a half-finished edit as
  # "no paths-ignore" would hand it back through the new arm instead.
  printf 'name: emptyignore\non:\n  push:\n    branches: [main]\n    paths:\n      - "**/*.md"\n  pull_request:\n    paths:\n      - "**/*.md"\n    paths-ignore: []\njobs:\n  noop:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$tmp/empty_ignore.yml"
  run_case "a zero-entry paths-ignore is HARNESS-UNAVAILABLE, not an absence" 2 \
    "$tmp/empty_ignore.yml" "" "on.pull_request.paths-ignore is present but not a non-empty list"

  # ── the PIN, both ways: it buys today's known drift and nothing else, and it
  # retires itself the moment the drift it named is gone.
  run_case "a pinned one-sided entry passes with a NOTE" 0 "$tmp/push_only.yml" \
    'push:api/test/**/*.exs' "is push-only and PINNED"
  run_case "a STALE pin reds (the drift it named is gone)" 1 "$tmp/matched.yml" \
    'push:api/test/**/*.exs' "STALE PIN"
  run_case "an unpinned one-sided entry reds even with an unrelated pin" 1 "$tmp/pr_only.yml" \
    'push:api/test/**/*.exs' "'web/**/*.tsx' is on on.pull_request.paths"

  # ── FAIL CLOSED, five shapes. Every one is exit 2 with HARNESS-UNAVAILABLE and
  # NONE of them may reach exit 0: an unparseable workflow is exactly when a
  # parity claim is worth least.
  # An EXPLICIT empty sequence: `paths: []` parses to a perfectly valid list of
  # length zero, which every glob comparison below is trivially true over. This
  # is the vacuous pass, and it is the one shape a set-equality guard would
  # otherwise green on with a straight face — `[] == []`.
  printf 'name: emptypr\non:\n  push:\n    branches: [main]\n    paths:\n      - "**/*.md"\n  pull_request:\n    paths: []\njobs:\n  noop:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$tmp/empty_pr.yml"
  run_case "a zero-entry pull_request.paths is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/empty_pr.yml" "" "scanning zero globs is the vacuous pass this guard exists to refuse"

  printf 'name: emptypush\non:\n  push:\n    branches: [main]\n    paths: []\n  pull_request:\n    paths:\n      - "**/*.md"\njobs:\n  noop:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$tmp/empty_push.yml"
  run_case "a zero-entry push.paths is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/empty_push.yml" "" "on.push.paths extracted 0 globs"

  # BOTH sides empty — `[] == []` is the set-equality a naive guard reports as
  # OK. It must be exit 2 here, never exit 0.
  printf 'name: bothempty\non:\n  push:\n    branches: [main]\n    paths: []\n  pull_request:\n    paths: []\njobs:\n  noop:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$tmp/both_empty.yml"
  run_case "two EQUAL but empty lists are HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/both_empty.yml" "" "scanning zero globs is the vacuous pass this guard exists to refuse"

  # A `paths:` key that is present but null (the shape a half-finished edit
  # leaves behind) is refused by the parser arm rather than read as empty.
  write_fixture "$tmp/null_pr.yml" $'**/*.md' ''
  run_case "a null pull_request.paths is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/null_pr.yml" "" "on.pull_request.paths is not a list"

  printf 'name: broken\non:\n  push:\n    paths:\n   - "["\n  bad indent: [\n' > "$tmp/unparseable.yml"
  run_case "an unparseable doc-gates.yml is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/unparseable.yml" "" "HARNESS-UNAVAILABLE"

  printf 'name: nopr\non:\n  push:\n    paths:\n      - "**/*.md"\njobs:\n  noop:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$tmp/no_pr.yml"
  run_case "a missing on.pull_request block is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/no_pr.yml" "" 'has no `on.pull_request:` mapping'

  run_case "a target that does not exist is HARNESS-UNAVAILABLE, not a pass" 2 \
    "$tmp/does-not-exist.yml" "" "the parity clause has nothing to scan"

  # Both jobs normally read the flag. A match in doc-latest alone once
  # masked its removal from doc-gates.
  local FOLD_HOST="$tmp/lane-gates.yml" FOLD_LIST="$tmp/doc.txt" out rc=0
  printf 'docs/%s/**\n' {1..30} > "$FOLD_LIST"
  cat > "$FOLD_HOST" <<'YAML'
on:
  push:
  pull_request:
jobs:
  doc-latest:
    if: needs.dispatch.outputs.doc != 'false'
  doc-gates:
    if: "!cancelled()"
YAML
  out="$(fold_check 2>&1)" || rc=$?
  if [ "$rc" -eq 1 ] && grep -qF 'jobs.doc-gates.if' <<<"$out"; then
    st_ok "the doc flag in doc-latest alone fails (rc=$rc)"
  else
    st_no "expected jobs.doc-gates.if failure, got rc=$rc: $out"
  fi
  sed "s/!cancelled()/needs.dispatch.outputs.doc != 'false'/" "$FOLD_HOST" > "$tmp/restored.yml"
  if FOLD_HOST="$tmp/restored.yml" fold_check >/dev/null; then
    st_ok "restoring the doc flag in doc-gates passes"
  else
    st_no "restoring the doc flag in doc-gates should pass"
  fi
  local form comparison
  for form in compact multiline; do
    case "$form" in
      compact) comparison="needs.dispatch.outputs.doc!='false'" ;;
      multiline) comparison="needs.dispatch.outputs.doc !="$'\n'"      'false'" ;;
    esac
    printf 'jobs:\n  doc-gates:\n    if: |\n      %s\n' "$comparison" > "$FOLD_HOST"
    if fold_check >/dev/null; then
      st_ok "jobs.doc-gates.if accepts a $form comparison"
    else
      st_no "jobs.doc-gates.if rejected a $form comparison"
    fi
  done
  sed 's/needs\.dispatch/xneeds.dispatch/g' "$tmp/restored.yml" > "$FOLD_HOST"
  if fold_check >/dev/null; then
    st_no "a suffix of another identifier passed as the dispatch flag"
  else
    st_ok "jobs.doc-gates.if requires a complete dispatch identifier"
  fi

  # ── the terminal unknown-argument arm (#12558): --bogus must REFUSE, never
  # fall through into the full gate.
  rc=0
  out="$(bash "${BASH_SOURCE[0]}" --bogus 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ] && grep -qF -- "unknown argument '--bogus'" <<<"$out"; then
    st_ok "an unknown argument refuses at exit 2 (rc=$rc)"
  else
    st_no "an unknown argument should exit 2 with a usage line — got rc=$rc"
    printf '%s\n' "$out" | sed 's/^/          /'
  fi

  echo "$SELF --selftest: $ST_PASS passed, $ST_FAIL failed"
  [ "$ST_FAIL" -eq 0 ]
}

fold_check() {
  [ -f "$FOLD_HOST" ] || harness_unavailable "$FOLD_HOST is missing"
  local n
  n="$(sed -e 's/^[[:space:]]*//' "$FOLD_LIST" 2>/dev/null | grep -v -e '^#' -e '^$' | wc -l | tr -d ' ')"
  [ "${n:-0}" -ge 30 ] || { echo "FAIL: $FOLD_LIST holds ${n:-0} glob(s) (< 30): the Doc list is gone or truncated"; return 1; }
  if ! python3 - "$FOLD_HOST" "$FOLD_LIST" <<'PY'
import re, sys, yaml
with open(sys.argv[1]) as fh:
    workflow = yaml.safe_load(fh)
on = workflow.get(True) or workflow.get("on") or {}
if any(isinstance(v, dict) and ("paths" in v or "paths-ignore" in v) for v in on.values()):
    print(f"FAIL: lane-gates.yml grew on.*.paths: the Doc list must stay ONE file ({sys.argv[2]}), read for both events")
    sys.exit(1)
job = (workflow.get("jobs") or {}).get("doc-gates") or {}
condition = job.get("if")
doc_flag = r"(?<![\w.-])needs\.dispatch\.outputs\.doc\s*!=\s*'false'(?![\w.'-])"
if not isinstance(condition, str) or not re.search(doc_flag, condition):
    print("FAIL: jobs.doc-gates.if no longer reads the Dispatch job's doc flag")
    sys.exit(1)
PY
  then
    return 1
  fi
  echo "OK: doc-gates.yml is folded; its one list ($n globs, .github/ci-paths/doc.txt) serves push and pull_request — parity by construction."
}

case "${1:---check}" in
  --selftest)
    selftest
    exit $?
    ;;
  --check) ;;
  *)
    echo "$SELF: unknown argument '$1'" >&2
    echo "usage: $0 [--check|--selftest]" >&2
    exit 2
    ;;
esac

if [ "$TARGET" = "$DEFAULT_TARGET" ] && [ ! -f "$DEFAULT_TARGET" ]; then
  fold_check
  exit $?
fi
check
