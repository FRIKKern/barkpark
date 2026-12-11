#!/usr/bin/env bash
# required-checks-floor.sh — the SUPERSET floor for a regenerated spec.
#
# WHY A FLOOR AT ALL (honest-gates D64, D74)
#
# `scripts/required-checks-generate.sh` derives the required set from check runs
# it observed on the sampled heads. That is the right way to build the list —
# and it is also a silent downgrade waiting to happen. Sample two heads where
# one required job happened to be cancelled, and the generator honestly emits a
# SMALLER set. Nothing in the toolchain notices: `--payload` builds, the PUT
# returns 200, `required-checks-verify.sh` compares the spec against live
# protection and both agree, because the spec IS the thing that shrank. A
# one-name spec passes its own verify end to end. That is the shape this script
# refuses.
#
# WHY A COUNT FLOOR IS NOT ENOUGH, and this is the whole reason the script is
# not three lines of `jq length`:
#
#   committed: ["Elixir gate", "PR references an active task"]
#   candidate: ["PR references an active task", "Boundary gate (advisory)"]
#
# Two in, two out. A `>= 2` floor is GREEN on that specimen, and it has swapped
# the repo's only blocking Elixir gate for a check that carries
# continue-on-error and therefore cannot fail. So the comparison is a SET
# comparison, on the pair (context, app_id) — an app_id that drifted to `null`
# means "any app with checks:write may satisfy this name" (D21) and is exactly
# as much of a loss as the name disappearing.
#
# WHY THE REFERENCE COMES FROM `git show origin/main:…` AND NEVER THE WORKTREE
#
# The PR that regenerates the spec REWRITES `.github/required-checks.json`. A
# floor that reads the worktree copy compares the candidate to itself and passes
# unconditionally — a guard that structurally cannot fail, in an epic about
# guards that cannot fail. The reference is therefore read out of git, from the
# branch protection is actually installed on.
#
# GROWTH IS NOT SILENTLY FINE EITHER (D69)
#
# A name the generator newly promotes is a real decision — it becomes a context
# every PR in the repo must render forever, and a job that is green today and
# paths-filtered tomorrow deadlocks the branch. So growth exits NON-ZERO with
# the added names printed, and the caller must pass `--acknowledge-growth` to
# say a human looked. Loss is never acknowledgeable; it is exit 1, always.
#
# THE SET OF NAMES IS NOT THE WHOLE SPEC — `_readme` AND `enforced` ARE FLOORED
# TOO, and until this was written the floor was measurably blind to both.
#
# `grep -c '_readme\|enforced' scripts/required-checks-floor.sh` returned 0. A
# candidate byte-identical to the committed spec except with `_readme` replaced
# by `["gone"]` and `enforced` flipped to `false` printed
# `FLOOR OK … identical on context AND app_id` and exited 0.
#
# AND THE REACHABLE VERSION OF THAT SPECIMEN IS THE GENERATOR'S OWN DEFAULT.
# Re-derived against required-checks-generate.sh as it stands, because the
# original filing described an older generator and half of it has since been
# fixed — say what is true today, not what was true when the row was written:
#
#   `_readme` is now MERGED onto the committed base, not overwritten (the
#   `($b._readme // []) | reduce $owned[] …` emit), so a plain regeneration no
#   longer drops the floor/exclusions/merge-protocol paragraphs wholesale. Two
#   shapes still lose entries: `--no-merge`, the deliberate greenfield emit,
#   writes only the six paragraphs the generator owns against the committed
#   nine; and the `enforced=` paragraph's TEXT is conditioned on the same
#   variable as the flag, so the flip below rewrites that entry — a set loss in
#   its own right.
#
#   `ENFORCED` defaults to `false` and nothing in the generator refuses to
#   downgrade a base that says `true`. So `required-checks-generate.sh --sha …
#   --out .github/required-checks.json`, typed exactly as an agent would type
#   it, emits `enforced: false` over a committed `enforced: true`.
#
# So the flip is not a hypothetical: it is what you get by not passing a flag.
# Neither loss is cosmetic:
#
#   `_readme` is the ONLY place the repo records WHY a name is required, why a
#   count floor is insufficient, and what the exclusions census is for. It is
#   the prose an agent reads before regenerating. Losing it does not red a
#   single gate — it deletes the reason the gates exist, which is how the next
#   wave repeats the clobber verbatim.
#
#   `enforced: false` is worse than cosmetic, because it makes a DOWNSTREAM
#   guard vacuous: `required-checks-verify.sh` skips the live-protection diff on
#   an `enforced: false` spec, so the only three-way drift guard goes green
#   without looking. `required-checks-apply.sh` does refuse `enforced: false`
#   loudly, but that is the WRITE path only — a PR that commits the flipped spec
#   never runs apply, and nothing else was watching.
#
# Both are therefore LOSSES, not growth: exit 1, never acknowledgeable. Growth
# in `_readme` (a candidate that ADDS paragraphs) is silently fine — more
# explanation is never a downgrade. `enforced` going false → true is likewise
# an improvement and passes.
#
# The floor holds `_readme` by SET, exactly as it holds the contexts: every
# entry present in the reference must be present in the candidate. Reordering
# and rewrapping therefore red, and that is deliberate — an edited paragraph is
# a paragraph whose edit should be visible in a diff a human approves, and the
# escape hatch is to change the reference on main in a PR that says why, which
# is the same escape hatch a removed context has.
#
# ONE NAMED PR MAY ACKNOWLEDGE ITS OWN GROWTH, AND ONLY ITS OWN (gh-36530 / #36568)
#
# CI never passes `--acknowledge-growth`, and must not: it is a general switch,
# and a general switch in a workflow is a growth gate that cannot fail. So a PR
# that MEANS to grow the set says so in `.github/required-checks-growth.allow`,
# one row per added context, and the floor reads that file itself:
#
#   growth <pr> <app_id> <context>
#   readme <pr> <sha256 of the committed entry> <sha256 of its replacement> <label>
#
# A row counts only when <pr> is the PR this run is FOR — `--pr N`, else
# `GITHUB_REF=refs/pull/N/merge` (a pull_request run). With no PR known, no row
# counts. Growth is cleared only when EVERY added (context, app_id) has its own
# row for this PR; one unlisted name leaves the whole growth at exit 2 and is
# named. So after the PR merges its rows are inert, and the next unannounced
# growth — any other PR, any other name — reds exactly as before.
#
# A `readme` row lets ONE committed `_readme` entry be rewritten: the entry whose
# exact text hashes to the first sha256, replaced by a NEW entry (absent from the
# reference) whose exact text hashes to the second. Any other lost paragraph is
# still a loss. A lost context and `enforced` going true → false are never
# acknowledgeable, by row or by flag. `--selftest` proves each of these arms.
#
# EXIT CODES
#   0  candidate ⊇ committed, and no unacknowledged growth
#   1  LOSS — a committed (context, app_id) is missing or weakened, OR a
#      committed `_readme` entry is gone, OR `enforced` regressed true → false.
#      Hard, and never clearable with --acknowledge-growth.
#   2  GROWTH — the candidate is a strict superset and nobody acknowledged it
#  64  USAGE — the caller typed the command wrong. NOT a measurement at all, and
#      that is the whole point of giving it a code of its own: until this was
#      split out, `required-checks-floor.sh` with no candidate answered
#      `FAIL: no candidate spec given` at exit 1 — the same word and the same
#      code as a real LOSS. A did-not-run rendered as the most alarming verdict
#      this repo can produce. 64 and not 2, because 2 is already a MEASURED
#      verdict here (GROWTH) and `required-checks-apply.sh` maps rc 2 onto
#      "acknowledgeable growth": reusing 2 would let a typo'd flag be waved
#      through by `--acknowledge-growth`, rebuilding the same conflation one
#      code over. 64 is sysexits' EX_USAGE, and apply's `*)` arm is fail-closed
#      ("an unreadable reference is a refusal, never a pass").
#
# USAGE
#   scripts/required-checks-floor.sh <candidate.json>
#   scripts/required-checks-floor.sh --reference <ref.json> <candidate.json>
#   scripts/required-checks-floor.sh --acknowledge-growth <candidate.json>
#   scripts/required-checks-floor.sh --ref-rev origin/main <candidate.json>
#   scripts/required-checks-floor.sh --growth-allow FILE --pr N <candidate.json>
#   scripts/required-checks-floor.sh --selftest

# Interpreter guard (scripts/posix-vacuous-green-census.sh): the allow-row
# reader below uses process substitution, which POSIX sh cannot parse. Refuse
# before any check runs. Exit 3, not 2: 2 means GROWTH to every caller.
if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-floor.sh: needs bash (this gate uses process substitution); run: bash scripts/required-checks-floor.sh" >&2
  exit 3
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*)
    echo "required-checks-floor.sh: bash is in POSIX mode (invoked as \`sh\`?), which cannot parse this gate's process substitution; run: bash scripts/required-checks-floor.sh" >&2
    exit 3
    ;;
esac
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPEC_PATH=".github/required-checks.json"

REF_FILE=""
REF_REV="origin/main"
ACK_GROWTH=0
CANDIDATE=""
QUIET=0
GROWTH_ALLOW="$REPO_ROOT/.github/required-checks-growth.allow"
PR_NUMBER=""

fail() { echo "FAIL: $*" >&2; exit 1; }

# A usage error is not a verdict. `fail` is what this script says about something
# it MEASURED; a caller who typed the command wrong measured nothing, so it must
# not borrow `fail`'s word (FAIL) or its code (1). See EXIT CODES above for why
# the code is 64 rather than 2.
usage_error() { echo "usage error: $*" >&2; exit 64; }

# Reading the reference is itself a thing that can fail, and an unreadable
# reference must never degrade into "nothing to compare against, so pass".
read_reference() {
  if [ -n "$REF_FILE" ]; then
    [ -f "$REF_FILE" ] || fail "cannot read reference file $REF_FILE"
    jq -e . "$REF_FILE" >/dev/null 2>&1 || fail "$REF_FILE is not valid JSON"
    cat "$REF_FILE"
    return
  fi
  local out
  out="$(git -C "$REPO_ROOT" show "$REF_REV:$SPEC_PATH" 2>&1)" \
    || fail "cannot read $REF_REV:$SPEC_PATH — the floor has no reference to compare against (failure, never a skip): $out"
  jq -e . <<<"$out" >/dev/null 2>&1 || fail "$REF_REV:$SPEC_PATH is not valid JSON"
  printf '%s' "$out"
}

# The pair, normalized: a missing app_id and an explicit null are the same
# weakening and must compare equal so neither can hide behind the other.
checks_of() {
  jq -S -c '
    .protection.required_status_checks.checks
    // error("no .protection.required_status_checks.checks")
    | map({context: .context, app_id: (.app_id // null)})
    | sort_by(.context, (.app_id | tostring))
  ' 2>/dev/null || fail "input does not carry .protection.required_status_checks.checks"
}

# The `_readme` block, normalized to a list of strings. A spec that carries no
# `_readme` at all yields the empty list, which floors nothing — the reference
# decides how much prose there is to lose, never the candidate. A `_readme` that
# is not an array (the clobber shape is a bare string) is wrapped rather than
# rejected, so the comparison below reports it as the loss it is instead of
# dying on a type error and looking like a broken script.
readme_of() {
  jq -c 'if has("_readme") | not then []
         elif (._readme | type) == "array" then (._readme | map(tostring))
         else [(._readme | tostring)] end' 2>/dev/null \
    || fail "input carries an _readme that could not be read"
}

# `enforced` as one of three words, because ABSENT and `false` are different
# stories and only one of them is a regression from a reference that says true.
enforced_of() {
  jq -r 'if has("enforced") then (.enforced | tostring) else "absent" end' 2>/dev/null \
    || fail "input carries an enforced flag that could not be read"
}

# sha256 of stdin, hex only. Linux runners carry sha256sum, macOS shasum.
sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  else shasum -a 256 | cut -d' ' -f1; fi
}

# The PR this run is FOR. `--pr` wins; otherwise a pull_request run's GITHUB_REF.
# Anything else (a main push, a laptop) is no PR, and then no allow row counts.
resolve_pr() {
  if [ -n "$PR_NUMBER" ]; then printf '%s' "$PR_NUMBER"; return; fi
  case "${GITHUB_REF:-}" in
    refs/pull/*/merge) local n="${GITHUB_REF#refs/pull/}"; n="${n%/merge}"
      case "$n" in ''|*[!0-9]*) ;; *) printf '%s' "$n" ;; esac ;;
  esac
}

# The allow rows for ONE PR, normalised to tab-separated lines:
#   growth<TAB><app_id><TAB><context>
#   readme<TAB><old sha256><TAB><new sha256>
# A missing file is no rows (nothing acknowledged — growth stays exit 2). A
# malformed row is a refusal, never skipped: a typo must not read as "no ack".
allow_rows_for() {
  local pr="$1" file="$2" n=0 line kind rpr a b rest
  [ -n "$pr" ] && [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    read -r kind rpr a b rest <<<"$line"
    case "$rpr" in ''|*[!0-9]*) fail "$file:$n: the PR column is not a number: $line" ;; esac
    case "$kind" in
      growth)
        case "$a" in ''|*[!0-9]*) fail "$file:$n: growth row needs <pr> <app_id> <context>: $line" ;; esac
        [ -n "$b" ] || fail "$file:$n: growth row names no context: $line"
        [ "$rpr" = "$pr" ] && printf 'growth\t%s\t%s\n' "$a" "$(printf '%s' "$b${rest:+ $rest}")"
        ;;
      readme)
        [[ "$a" =~ ^[0-9a-f]{64}$ && "$b" =~ ^[0-9a-f]{64}$ ]] \
          || fail "$file:$n: readme row needs <pr> <old sha256> <new sha256> <label>: $line"
        [ -n "$rest" ] || fail "$file:$n: readme row carries no label saying which paragraph: $line"
        [ "$rpr" = "$pr" ] && printf 'readme\t%s\t%s\n' "$a" "$b"
        ;;
      *) fail "$file:$n: unknown row kind '$kind' (growth | readme): $line" ;;
    esac
  done < "$file"
  return 0
}

# ── selftest ────────────────────────────────────────────────────────────────
# Hermetic: mktemp fixtures, no git, no network. It runs THIS file (via "$0")
# and asserts the exit code AND a substring, so an arm cannot pass on a verdict
# reached for the wrong reason. GITHUB_REF is cleared for every arm except the
# one that tests it, so a pull_request runner cannot colour the result.
selftest() {
  local self="$0" d fails=0 out rc
  d="$(mktemp -d)" || { echo "selftest: no temp dir" >&2; return 1; }
  # shellcheck disable=SC2064
  trap "rm -rf '$d'" RETURN
  local five='[{"context":"Barkdown parity gate","app_id":15368},{"context":"Cloud gate","app_id":15368},{"context":"Console gate","app_id":15368},{"context":"Elixir gate","app_id":15368},{"context":"PR references an active task","app_id":15368}]'
  local three='[{"context":"Go gate","app_id":15368},{"context":"Web gate","app_id":15368},{"context":"Compose smoke","app_id":15368}]'
  local p1="THE SAMPLING RULE (fixture). This file was generated from aaaaaaa and bbbbbbb."
  local p1new="THE SAMPLING RULE (fixture). This file was generated from ccccccc and ddddddd."
  local p2="THE FLOOR IS A SEPARATE ARTIFACT (fixture)."
  jq -n --argjson c "$five" --arg p1 "$p1" --arg p2 "$p2" \
    '{enforced: true, _readme: [$p1, $p2], protection: {required_status_checks: {strict: false, checks: $c}}}' > "$d/ref.json"
  jq --argjson t "$three" '.protection.required_status_checks.checks += $t' "$d/ref.json" > "$d/grow.json"
  jq '.protection.required_status_checks.checks += [{"context":"Lint gate","app_id":15368}]' "$d/grow.json" > "$d/grow4.json"
  jq '.protection.required_status_checks.checks |= map(select(.context != "Cloud gate"))' "$d/grow.json" > "$d/grow-lose.json"
  jq --arg n "$p1new" '._readme[0] = $n' "$d/ref.json" > "$d/rewrite.json"
  jq --arg n "$p1new" '._readme = [$n]' "$d/ref.json" > "$d/rewrite-drop.json"
  jq '._readme[0] = "something else entirely"' "$d/ref.json" > "$d/rewrite-other.json"
  local h_old h_new
  h_old="$(printf '%s' "$p1" | sha256_stdin)"; h_new="$(printf '%s' "$p1new" | sha256_stdin)"
  printf '# fixture\ngrowth 36568 15368 Go gate\ngrowth 36568 15368 Web gate\ngrowth 36568 15368 Compose smoke\nreadme 36568 %s %s THE SAMPLING RULE (fixture)\n' "$h_old" "$h_new" > "$d/ok.allow"
  sed 's/^growth 36568/growth 36569/' "$d/ok.allow" > "$d/otherpr.allow"
  sed 's/^growth 36568 15368 Compose smoke$/growth 36568 15368 Docs gate/' "$d/ok.allow" > "$d/othername.allow"
  sed 's/^growth 36568 15368 Web gate$/growth 36568 99999 Web gate/' "$d/ok.allow" > "$d/otherapp.allow"
  sed 's/^readme 36568/readme 36569/' "$d/ok.allow" > "$d/readme-otherpr.allow"
  printf 'growth 36568 Go gate\n' > "$d/bad.allow"

  arm() { # label want_rc want_substring -- args…
    local label="$1" want="$2" sub="$3"; shift 4
    out="$(env -u GITHUB_REF bash "$self" "$@" 2>&1)" && rc=0 || rc=$?
    if [ "$rc" -eq "$want" ] && grep -qF -- "$sub" <<<"$out"; then
      echo "ok    $label (exit $rc)"
    else
      echo "FAIL  $label: want exit $want with '$sub', got exit $rc: $(head -3 <<<"$out" | tr '\n' ' ')"; fails=$((fails + 1))
    fi
  }
  local R=(--reference "$d/ref.json")
  arm "5 → 8, each added name has a row for this PR → pass" 0 "ACKNOWLEDGED for PR #36568 by 3 growth row(s)" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/grow.json"
  arm "a FOURTH, unlisted context beside the three → growth, and it is named" 2 "UNLISTED  Lint gate" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/grow4.json"
  arm "the rows name a DIFFERENT PR (36569) → growth" 2 "UNLISTED  Go gate" -- "${R[@]}" --growth-allow "$d/otherpr.allow" --pr 36568 "$d/grow.json"
  arm "a row names a context NOT in the added set → the missing one stays growth" 2 "UNLISTED  Compose smoke" -- "${R[@]}" --growth-allow "$d/othername.allow" --pr 36568 "$d/grow.json"
  arm "a row pins the wrong app_id → growth" 2 "UNLISTED  Web gate" -- "${R[@]}" --growth-allow "$d/otherapp.allow" --pr 36568 "$d/grow.json"
  arm "no PR known (no --pr, no GITHUB_REF) → no row counts" 2 "No PR is known" -- "${R[@]}" --growth-allow "$d/ok.allow" "$d/grow.json"
  out="$(GITHUB_REF=refs/pull/36568/merge bash "$self" "${R[@]}" --growth-allow "$d/ok.allow" "$d/grow.json" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -eq 0 ] && grep -qF "for PR #36568" <<<"$out"; then echo "ok    GITHUB_REF=refs/pull/36568/merge names the PR (exit 0)"
  else echo "FAIL  GITHUB_REF did not name the PR: exit $rc: $(head -2 <<<"$out" | tr '\n' ' ')"; fails=$((fails + 1)); fi
  out="$(GITHUB_REF=refs/heads/main bash "$self" "${R[@]}" --growth-allow "$d/ok.allow" "$d/grow.json" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -eq 2 ]; then echo "ok    a main push (GITHUB_REF=refs/heads/main) is no PR → growth (exit 2)"
  else echo "FAIL  a main push cleared growth: exit $rc"; fails=$((fails + 1)); fi
  arm "a LOST context is never cleared by growth rows" 1 "LOST  Cloud gate" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/grow-lose.json"
  arm "the named _readme rewrite, its replacement present → pass" 0 "1 of them REWRITTEN under a readme row for PR #36568" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/rewrite.json"
  arm "the same rewrite, readme row for a DIFFERENT PR → loss" 1 "LOST README  THE SAMPLING RULE (fixture)" -- "${R[@]}" --growth-allow "$d/readme-otherpr.allow" --pr 36568 "$d/rewrite.json"
  arm "the old paragraph replaced by OTHER text than the row hashes → loss" 1 "LOST README  THE SAMPLING RULE (fixture)" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/rewrite-other.json"
  arm "the rewrite row does not cover a SECOND lost paragraph" 1 "LOST README  THE FLOOR IS A SEPARATE ARTIFACT" -- "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/rewrite-drop.json"
  arm "a malformed row is a refusal, never 'no ack'" 1 "growth row needs" -- "${R[@]}" --growth-allow "$d/bad.allow" --pr 36568 "$d/grow.json"
  arm "--pr takes a number" 64 "--pr takes a PR number" -- "${R[@]}" --pr abc "$d/grow.json"

  # THE COMMITTED ROWS, against the committed spec with the three removed from
  # the reference: the rows that ship are the rows that clear #36568, and no other PR.
  local spec="$REPO_ROOT/.github/required-checks.json" allow="$REPO_ROOT/.github/required-checks-growth.allow"
  if [ -f "$spec" ] && [ -f "$allow" ]; then
    jq --argjson t "$three" '.protection.required_status_checks.checks |= map(select(. as $c | $t | index($c) | not))' "$spec" > "$d/main-before.json"
    arm "the COMMITTED allow file clears 5 → 8 for #36568" 0 "ACKNOWLEDGED for PR #36568 by 3 growth row(s)" -- --reference "$d/main-before.json" --growth-allow "$allow" --pr 36568 "$spec"
    arm "…and for any other PR it clears nothing" 2 "UNLISTED  Go gate" -- --reference "$d/main-before.json" --growth-allow "$allow" --pr 36600 "$spec"
  else
    echo "FAIL  the committed spec or allow file is missing ($spec, $allow) — the committed rows are unproven"; fails=$((fails + 1))
  fi

  # MUTATION PROOF: blank the row subtraction on a copy; the pass arm must red.
  sed -E 's|^.*# GROWTH-ACK CLAUSE$|    unlisted="$gained" # GROWTH-ACK CLAUSE REMOVED|' "$self" > "$d/mutant.sh"
  if [ "$(grep -c '^    unlisted="\$gained" # GROWTH-ACK CLAUSE REMOVED$' "$d/mutant.sh")" -ne 1 ]; then
    echo "FAIL  the GROWTH-ACK mutation did not apply exactly once"; fails=$((fails + 1))
  else
    out="$(env -u GITHUB_REF bash "$d/mutant.sh" "${R[@]}" --growth-allow "$d/ok.allow" --pr 36568 "$d/grow.json" 2>&1)" && rc=0 || rc=$?
    if [ "$rc" -eq 2 ]; then echo "ok    without the GROWTH-ACK clause the acknowledged growth reds (exit 2) — the pass arm is not vacuous"
    else echo "FAIL  the mutant still passed the acknowledged growth (exit $rc)"; fails=$((fails + 1)); fi
  fi

  if [ "$fails" -eq 0 ]; then echo "selftest: all arms passed"; return 0; fi
  echo "selftest: $fails arm(s) failed"; return 1
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --reference) [ $# -ge 2 ] || usage_error "--reference requires a value"
         REF_FILE="$2"; shift 2 ;;
      --ref-rev) [ $# -ge 2 ] || usage_error "--ref-rev requires a value"
         REF_REV="$2"; shift 2 ;;
      --spec-path) [ $# -ge 2 ] || usage_error "--spec-path requires a value"
         SPEC_PATH="$2"; shift 2 ;;
      --acknowledge-growth) ACK_GROWTH=1; shift ;;
      --growth-allow) [ $# -ge 2 ] || usage_error "--growth-allow requires a value"
         GROWTH_ALLOW="$2"; shift 2 ;;
      --pr) [ $# -ge 2 ] || usage_error "--pr requires a value"
         case "$2" in ''|*[!0-9]*) usage_error "--pr takes a PR number, got: $2" ;; esac
         PR_NUMBER="$2"; shift 2 ;;
      --selftest) selftest; exit $? ;;
      --quiet) QUIET=1; shift ;;
      -h|--help) awk 'NR==1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; exit 0 ;;
      -*) usage_error "unknown argument: $1 ($0 [--reference REF] <candidate.json>)" ;;
      *) [ -z "$CANDIDATE" ] || usage_error "exactly one candidate spec, got a second: $1"
         CANDIDATE="$1"; shift ;;
    esac
  done

  [ -n "$CANDIDATE" ] || usage_error "no candidate spec given ($0 [--reference REF] <candidate.json>)"
  [ -f "$CANDIDATE" ] || fail "cannot read candidate spec $CANDIDATE"
  jq -e . "$CANDIDATE" >/dev/null 2>&1 || fail "$CANDIDATE is not valid JSON"

  local ref want got
  ref="$(read_reference)"
  want="$(printf '%s' "$ref" | checks_of)"
  got="$(checks_of < "$CANDIDATE")"

  # A reference that requires nothing cannot floor anything. Say so rather than
  # returning the vacuous pass.
  [ "$(jq 'length' <<<"$want")" -gt 0 ] \
    || fail "the reference lists ZERO required contexts — there is no floor to hold"
  [ "$(jq 'length' <<<"$got")" -gt 0 ] \
    || fail "the candidate lists ZERO required contexts — a spec that requires nothing cannot fail"

  # NOTHING DERIVED FROM THE SPEC FILE TRAVELS IN ARGV (honest-gates; the #18123
  # class). `--argjson g "$got"` puts the whole value into ONE execve argument,
  # and Linux caps a SINGLE argument at MAX_ARG_STRLEN (32 pages = 131072 bytes)
  # independently of the much larger ARG_MAX — so no amount of total-size
  # headroom relieves it. That is exactly how `--argjson base "$base_json"` in
  # scripts/required-checks-generate.sh died: .github/required-checks.json grew
  # from 98,463 to 133,127 bytes in one PR (661e87d9f / #17989) and from that
  # commit every generator call on a Linux runner exited 126 with
  # `jq: Argument list too long`, so required-checks-drift concluded failure on
  # every main head for a day. This script reads the SAME file under the SAME
  # growth pressure: measured on origin/main 2026-09-13 (spec 136,352 bytes),
  # `$got`/`$want` serialise to 182 bytes and `$got_readme` to 8,005 — the
  # `_readme` handoff at roughly 16x margin and closing, since _readme is where
  # essentially all of this file's growth lands.
  #
  # MACOS CANNOT REPRODUCE THIS. Darwin enforces a total ARG_MAX and no
  # per-argument cap, so every one of these calls succeeds on a developer
  # laptop no matter how large the value gets, and a local green says nothing
  # whatever about whether the CI runner can start the process. That is why the
  # remedy is a SHAPE the script holds unconditionally rather than a size
  # somebody re-checks: §14f of scripts/required-checks.test.sh measures the
  # longest single jq argument across a full floor run, on any platform, and
  # refuses one over the cap.
  #
  # `--slurpfile` wraps the single JSON value in the file in an OUTER array,
  # hence the `$x_in[0] as $x` unwrapping in each program below — every
  # reference stays the `$g`/`$w` the argv form bound, so the emit is unchanged.
  local argdir
  argdir="$(mktemp -d)" || fail "could not create a temp dir for the floor's jq inputs"
  # shellcheck disable=SC2064
  trap "rm -rf '$argdir'" EXIT
  printf '%s\n' "$want" >"$argdir/want.json"
  printf '%s\n' "$got"  >"$argdir/got.json"

  local lost gained
  lost="$(jq -r --slurpfile g_in "$argdir/got.json" '($g_in[0]) as $g | [.[] | select(. as $w | $g | index($w) | not)] | .[] | "\(.context)\t\(.app_id // "null")"' <<<"$want")"
  gained="$(jq -r --slurpfile w_in "$argdir/want.json" '($w_in[0]) as $w | [.[] | select(. as $g | $w | index($g) | not)] | .[] | "\(.context)\t\(.app_id // "null")"' <<<"$got")"

  # The other two floored fields. Read here rather than inside the `if`s so a
  # candidate that breaches on several axes at once reports ALL of them in one
  # run — a guard that names one loss and hides the next teaches the reader to
  # fix and re-run instead of to look.
  local want_readme got_readme readme_lost want_enforced got_enforced enforced_regressed
  want_readme="$(printf '%s' "$ref" | readme_of)"
  got_readme="$(readme_of < "$CANDIDATE")"
  printf '%s\n' "$got_readme" >"$argdir/got_readme.json"
  readme_lost="$(jq -c --slurpfile g_in "$argdir/got_readme.json" '($g_in[0]) as $g | [.[] | select(IN($g[]) | not)] | .[]' <<<"$want_readme")"  # README-LOSS CLAUSE
  want_enforced="$(printf '%s' "$ref" | enforced_of)"
  got_enforced="$(enforced_of < "$CANDIDATE")"
  enforced_regressed=0
  [ "$want_enforced" != "true" ] || [ "$got_enforced" = "true" ] || enforced_regressed=1  # ENFORCED-REGRESSION CLAUSE

  # THE ALLOW ROWS FOR THIS PR (header: ONE NAMED PR MAY ACKNOWLEDGE ITS OWN
  # GROWTH). Each lost _readme entry is hashed on its exact text; a `readme` row
  # clears it only when its replacement is present in the candidate AND new.
  local pr_for rows readme_acked=0
  pr_for="$(resolve_pr)"
  local allow_label="${GROWTH_ALLOW#"$REPO_ROOT"/}"
  rows="$(allow_rows_for "$pr_for" "$GROWTH_ALLOW")"
  if [ -n "$readme_lost" ] && grep -q '^readme' <<<"$rows"; then
    local got_hashes want_hashes kept="" entry h new_h cleared
    got_hashes="$(jq -c '.[]' <<<"$got_readme" | while IFS= read -r entry; do jq -j . <<<"$entry" | sha256_stdin; done)"
    want_hashes="$(jq -c '.[]' <<<"$want_readme" | while IFS= read -r entry; do jq -j . <<<"$entry" | sha256_stdin; done)"
    while IFS= read -r entry; do
      h="$(jq -j . <<<"$entry" | sha256_stdin)"
      cleared=0
      while IFS=$'\t' read -r _ old_h new_h; do
        [ "$old_h" = "$h" ] || continue
        grep -Fxq "$new_h" <<<"$got_hashes" || continue    # the replacement is in the candidate
        grep -Fxq "$new_h" <<<"$want_hashes" && continue    # …and is NEW, not a paragraph main already has
        cleared=1
      done < <(grep '^readme' <<<"$rows")
      if [ "$cleared" -eq 1 ]; then
        readme_acked=$((readme_acked + 1))
      else
        kept="${kept:+$kept$'\n'}$entry"
      fi
    done <<<"$readme_lost"
    readme_lost="$kept"
  fi
  readme_lost="$( [ -z "$readme_lost" ] || jq -r 'if length > 96 then .[0:96] + " …" else . end' <<<"$readme_lost")"

  local breached=0
  local ref_label
  ref_label="$( [ -n "$REF_FILE" ] && printf '%s' "$REF_FILE" || printf '%s:%s' "$REF_REV" "$SPEC_PATH" )"

  # The words the PASS line uses. A reference that carries no `_readme` and no
  # `enforced` floors neither, and the summary must SAY that rather than imply a
  # check it did not make.
  local readme_note enforced_note
  if [ "$(jq 'length' <<<"$want_readme")" -eq 0 ]; then
    readme_note="the reference carries no _readme, so none is floored"
  else
    readme_note="all $(jq 'length' <<<"$want_readme") committed _readme entr(y/ies) still present"
    [ "$readme_acked" -eq 0 ] || readme_note="$(jq 'length' <<<"$want_readme") committed _readme entr(y/ies) held, $readme_acked of them REWRITTEN under a readme row for PR #$pr_for in $allow_label"
  fi
  if [ "$want_enforced" = "true" ]; then
    enforced_note="enforced still true"
  else
    enforced_note="the reference does not say enforced=true (it says $want_enforced), so no enforcement floor applies"
  fi

  if [ -n "$lost" ]; then
    {
      echo "FLOOR BREACH — the candidate spec is NOT a superset of $ref_label."
      echo "Every line below is a gate that is live on the protected branch today and would stop being one:"
      printf '%s\n' "$lost" | sed 's/^/  LOST  /'
      echo
      echo "A count floor (>= N) would have PASSED a swap that keeps the count and drops the only blocking gate."
      echo "Regenerate from heads where every required job actually ran, or, if the removal is intended,"
      echo "change the reference on main in a PR that says why — never by letting a sample shrink the set."
    } >&2
    breached=1
  fi

  if [ "$enforced_regressed" -eq 1 ]; then
    {
      echo "FLOOR BREACH — ENFORCED REGRESSED: $ref_label says enforced=true, the candidate says $got_enforced."
      echo "This is not a flag about intent. required-checks-verify.sh SKIPS the live-protection diff on an"
      echo "enforced=false spec, so committing this turns the repo's only three-way drift guard into a green"
      echo "that never looked. required-checks-apply.sh refuses it on the WRITE path; nothing was watching the"
      echo "COMMIT path, which is how a regenerated spec carries the flip in."
      echo "The generator emits enforced=false by design — set it back to true before committing."
    } >&2
    breached=1
  fi

  if [ -n "$readme_lost" ]; then
    {
      echo "FLOOR BREACH — README LOST: $(jq 'length' <<<"$want_readme") entr(y/ies) in $ref_label, $(jq 'length' <<<"$got_readme") in the candidate,"
      echo "and the paragraph(s) below are present in the reference and ABSENT from the candidate:"
      printf '%s\n' "$readme_lost" | sed 's/^/  LOST README  /'
      echo
      echo "_readme is the only place this repo records WHY each name is required and why a count floor is not"
      echo "enough, and losing it reds no gate at all — it deletes the reason the gates exist. The two shapes"
      echo "that reach here: \`required-checks-generate.sh --no-merge\` (greenfield, keeps only the paragraphs the"
      echo "generator owns), and a regeneration that flipped \`enforced\`, which rewrites the enforced= paragraph."
      echo "Carry the committed paragraphs forward, or, if a rewrite is intended, land it on main in a PR that"
      echo "says why — the same escape hatch a removed context has."
    } >&2
    breached=1
  fi

  [ "$breached" -eq 0 ] || exit 1

  if [ -n "$gained" ]; then
    {
      echo "FLOOR: the candidate ADDS required context(s). This is a decision, not a detail —"
      echo "every PR in this repo must render these forever, and a job that is green today and"
      echo "paths-filtered tomorrow deadlocks main (D69)."
      printf '%s\n' "$gained" | sed 's/^/  ADDED  /'
    } >&2
    if [ "$ACK_GROWTH" -eq 1 ]; then
      echo "FLOOR OK: superset held; growth ACKNOWLEDGED (--acknowledge-growth), $(jq 'length' <<<"$got") context(s); $readme_note; $enforced_note."
      exit 0
    fi
    # Every added pair needs its OWN row for THIS PR; the rows never clear part
    # of a growth. `unlisted` is what is left once the rows are subtracted.
    local unlisted
    unlisted="$(awk -F'\t' 'NR == FNR { if ($1 == "growth") ok[$3 "\t" $2] = 1; next } !($0 in ok)' <(printf '%s\n' "$rows") - <<<"$gained")"  # GROWTH-ACK CLAUSE
    if [ -z "$unlisted" ]; then
      echo "FLOOR OK: superset held; growth ACKNOWLEDGED for PR #$pr_for by $(grep -c '^growth' <<<"$rows") growth row(s) in $allow_label, $(jq 'length' <<<"$got") context(s); $readme_note; $enforced_note."
      exit 0
    fi
    {
      printf '%s\n' "$unlisted" | sed 's/^/  UNLISTED  /'
      if [ -z "$pr_for" ]; then
        echo "No PR is known for this run (no --pr, GITHUB_REF is not refs/pull/N/merge), so no allow row counts."
      else
        echo "Each name above has no \`growth $pr_for <app_id> <context>\` row in $allow_label."
      fi
      echo "Re-run with --acknowledge-growth once a human has decided each added name belongs,"
      echo "or add one row per name for this PR to the allow file (see this script's header)."
    } >&2
    exit 2
  fi

  # Name every axis that was actually checked. A summary that says "identical on
  # context AND app_id" while silently not looking at `_readme` is how this
  # script spent its whole life so far reading as more thorough than it was.
  [ "$QUIET" -eq 1 ] || echo "FLOOR OK: the candidate holds the floor exactly — $(jq 'length' <<<"$got") context(s), identical on context AND app_id; $readme_note; $enforced_note."
  exit 0
}

main "$@"
