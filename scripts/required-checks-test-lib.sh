# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-lib.sh — what every arm of scripts/required-checks.test.sh shares:
# the emit router (emit_spec / why_emit / fail_emit), the miniature fixture
# repo the generator arms read, and the three helpers more than one lane calls
# (excluded_by, kept_in, SPEC_CONTEXTS).
#
# A MODULE, NOT A SCRIPT. The suite sources it once, in its own shell, after
# scripts/lib/harness.sh and before any arm. Building the fixtures writes into
# $TMP; a lane copies them into its own $TMP, so no two lanes share a file.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-lib.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-lib.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-lib.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}


# ── AN EMIT THAT REFUSES MUST SAY SO IN ITS OWN WORDS ────────────────────────
#
# THE TWO-DAY BLACKOUT THIS EXISTS TO PREVENT (#14073, main red from 253a83184a
# 2026-08-24T21:59Z to 2026-08-31T20:14Z — 6d22h elapsed, spanning EIGHT calendar
# dates, and still red on main head 8cf6af2b0e at 19:55Z on the day this was
# written; quote the bracket, not a rounded day count, because the two framings
# disagree by one and the bracket is checkable). Every section that wants the generator to EMIT a
# spec used to run it as
#
#     bash "$GEN" … --out "$TMP/foo.json" >/dev/null 2>&1 || true
#     if jq -e '…' "$TMP/foo.json" >/dev/null 2>&1; then ok …; else bad "… $(jq -c '…' "$TMP/foo.json" 2>&1)"; fi
#
# and that line drops the generator's exit status TWICE over: `|| true` discards
# the code and `2>&1 >/dev/null` discards the refusal text. When the generator
# refused it wrote no file, and the assertion below then jq'd a path that does
# not exist — so the headline every reader saw was
#
#     FAIL the acknowledged emit is jq: error: Could not open file …: No such file or directory
#
# eight times over. That names the SYMPTOM (a missing file) and buries the CAUSE
# (`EXCLUSION LOSS — … LOST Sobelow baseline rows still hash to their own
# fingerprint (blocking)`), which is precisely why a one-line acknowledgement fix
# went undiagnosed for that whole bracket while every open PR carried the red.
#
# THE RULE, and it is general: a sub-script's exit status must be checked BEFORE
# its output file is consumed, and its own stderr must survive to the failure
# text. `emit_spec` does both — it captures the combined output, checks the
# status AND that a non-empty file actually appeared, prints the refusal inline
# where it happened, and parks a headline in GEN_EMIT_ERR. `why_emit` then makes
# the assertion prefer that headline over whatever jq has to say about a file
# that was never written. Assertion COUNT is unchanged, so a refusal still reds
# exactly one assertion per site — it just reds it with the true cause.
GEN_EMIT_ERR=""
emit_spec() {
  local out="$1"; shift
  local rc=0 log
  rm -f "$out"
  log="$("$@" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -s "$out" ]; then
    local why banner
    # The headline must NAME THE ROW, not just the refusal class. The generator
    # puts the class on line 1 and the offending name on an indented `LOST  …` /
    # `STALE  …` line several lines down, so take the class line plus every
    # diagnostic line — a plain `head -n` truncates exactly the half that
    # identifies what to fix.
    banner="$(printf '%s\n' "$log" | grep -v '^[[:space:]]*$' | head -1 || true)"
    why="$(printf '%s\n' "$log" | grep -E '^ *(LOST|STALE|UNMAPPED|POISONED) ' | head -6 | tr '\n' '⏎' || true)"
    [ -n "$why" ] || why="$(printf '%s\n' "$log" | grep -v '^[[:space:]]*$' | head -4 | tr '\n' '⏎' || true)"
    GEN_EMIT_ERR="the generator REFUSED (exit $rc), wrote no $(basename "$out"), and said: ${banner:-<no output>} ⇢ ${why:-<no diagnostic lines>}"
    echo "  ---- $(basename "$out"): generator refused (exit $rc); its own output follows ----" >&2
    printf '%s\n' "$log" >&2
    echo "  ---- end generator output ----" >&2
    return 1
  fi
  GEN_EMIT_ERR=""
  return 0
}
# Prefer the generator's own refusal over the caller's jq-derived text.
why_emit() { if [ -n "$GEN_EMIT_ERR" ]; then printf '%s' "$GEN_EMIT_ERR"; else printf '%s' "$1"; fi; }
# …and the MACHINE half of the same distinction. `why_emit` fixes the TEXT a
# human reads; `fail_emit` fixes the EXIT CODE a caller reads. The condition is
# identical and deliberately so — the producer's own refusal is on record in
# GEN_EMIT_ERR or it is not, and nothing else may promote a red to a hold. Every
# site that consumes a file `emit_spec` was supposed to write goes through this;
# section 25 reds if one of them goes back to a bare `bad`.
fail_emit() { if [ -n "$GEN_EMIT_ERR" ]; then blocked "$1"; else bad "$1"; fi; }

# ═══ fixtures ════════════════════════════════════════════════════════════════
# A miniature repo: four workflows covering every selection stage, plus a
# check-run feed carrying one specimen per rejection rule.

WF="$TMP/workflows"
FIX="$TMP/fixtures"
mkdir -p "$WF" "$FIX"

cat > "$WF/probe.yml" <<'YAML'
name: probe
on:
  pull_request:
jobs:
  good:
    name: Good gate
    runs-on: ubuntu-latest
  adv:
    name: Advisory gate
    continue-on-error: true
    runs-on: ubuntu-latest
  matrixed:
    name: Matrixed gate
    strategy:
      matrix:
        otp: ["27.0"]
        elixir: ["1.18.1"]
    runs-on: ubuntu-latest
  agg:
    name: Aggregate gate
    needs: [good, matrixed]
    runs-on: ubuntu-latest
YAML

cat > "$WF/filtered.yml" <<'YAML'
name: filtered
on:
  pull_request:
    paths:
      - "api/**"
jobs:
  filtered:
    name: Filtered gate
    runs-on: ubuntu-latest
YAML

cat > "$WF/red.yml" <<'YAML'
name: red
on:
  pull_request:
jobs:
  red:
    name: Red on main gate
    runs-on: ubuntu-latest
YAML

# The check-run feed. One specimen per rule, each caught by exactly ONE rule
# except the `${{` one, which is skipped in real life too (that is the whole
# reason it needs isolating instead of assuming).
runs_json() { # $1 = extra rows
  cat <<JSON
{ "check_runs": [
  { "name": "Good gate",            "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Advisory gate",        "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Matrixed gate (27.0, 1.18.1)", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Aggregate gate",       "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Filtered gate",        "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Red on main gate",     "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Skipped specimen",     "conclusion": "skipped", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Prod compile gate (Elixir \${{ matrix.elixir }} / OTP \${{ matrix.otp }})", "conclusion": "skipped", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Vercel – barkpark",    "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } },
  { "name": "Vercel Preview Comments", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 8329 } }
  ${1:-}
] }
JSON
}

runs_json > "$FIX/checkruns-shaA.json"
runs_json ',
  { "name": "Only on B", "conclusion": "success", "started_at": "2026-07-28T01:00:00Z", "app": { "id": 15368 } }' \
  > "$FIX/checkruns-shaB.json"

# main: everything green except `Red on main gate`, which is the S5 specimen.
cat > "$FIX/checkruns-shaMAIN.json" <<'JSON'
{ "check_runs": [
  { "name": "Good gate",      "conclusion": "success", "started_at": "2026-07-28T00:00:00Z", "app": { "id": 15368 } },
  { "name": "Aggregate gate", "conclusion": "success", "started_at": "2026-07-28T00:00:00Z", "app": { "id": 15368 } },
  { "name": "Matrixed gate (27.0, 1.18.1)", "conclusion": "success", "started_at": "2026-07-28T00:00:00Z", "app": { "id": 15368 } },
  { "name": "Red on main gate", "conclusion": "failure", "started_at": "2026-07-28T00:00:00Z", "app": { "id": 15368 } }
] }
JSON
echo "shaMAIN" > "$FIX/main-shas.txt"

# The poisoned feed: /status. A LEGITIMATE name arriving here must still be
# rejected — that is the only thing R0 catches that no other rule does.
cat > "$FIX/status-shaA.json" <<'JSON'
{ "state": "failure", "statuses": [
  { "context": "Good gate", "state": "success" },
  { "context": "Vercel – barkpark", "state": "failure" }
] }
JSON

gen() { # args… -> ledger+notes on stdout, never dies the suite
  RC_DISABLE_RULES="${RC_DISABLE_RULES:-}" RC_NORMALIZE="${RC_NORMALIZE:-1}" \
    bash "$GEN" --workflows "$WF" --fixture-dir "$FIX" --no-merge --explain "$@" 2>&1 || true
}

verdict_for() { # name, ledger
  printf '%s\n' "$2" | awk -F'\t' -v n="$3" '$3 == n { print $2 }' | head -1 || true
}

# Both helpers take the run's output EXPLICITLY — an earlier draft closed over
# $SEL and silently asserted section 3's run inside section 3b. (Moved here from
# §3 so the lanes running §3e, §27, §29 and §30 have them too.)
excluded_by() { # output name stage
  grep -q "$3" <<<"$(grep -F "  exclude  $2  " <<<"$1")"
}
kept_in() { # output name
  grep -q "^  keep     $2" <<<"$1"
}

# The committed spec's required contexts, one per line. Why the fixtures are
# built from it rather than typed is told at its first use, §6.
SPEC_CONTEXTS() { jq -r '.protection.required_status_checks.checks[].context' "$SPEC"; }

# ── §9's two arms (selftest-c and selftest-utf8) run in different lanes, so
# the locale probe and the arm itself live here. ─────────────────────────────
# The hostile arm needs a locale the system ACTUALLY HAS: an unknown LC_ALL is
# silently ignored and the tools fall back to C, which would make the arm
# vacuous — green for having never run in UTF-8 at all. So pick a name and then
# PROVE it with `locale charmap`, which answers ANSI_X3.4-1968 (not UTF-8) for a
# name the host does not carry. macOS ships en_US.UTF-8; ubuntu runners ship
# C.UTF-8.
# shellcheck disable=SC2034  # read by the selftest-utf8 arm
RC9_UTF8=""
# shellcheck disable=SC2034
for rc9_cand in en_US.UTF-8 C.UTF-8 en_US.utf8 C.utf8; do
  if [ "$(LC_ALL="$rc9_cand" locale charmap 2>/dev/null || true)" = "UTF-8" ]; then
    RC9_UTF8="$rc9_cand"; break
  fi
done

# Count successful probes against the plan even when a partial run claims 1/1.
rc9_count() {
  LC_ALL=C awk -v total="$1" '
    /^  ok   / {
      if ($2 !~ /^[1-9][0-9]*\/[1-9][0-9]*$/ || NF < 3) { invalid = 1; next }
      split($2, part, "/")
      count++
      if (part[1] != count || part[2] != total) invalid = 1
    }
    END {
      print count + 0
      if (invalid || !count || count != total) exit 1
    }'
}

# One arm, run twice. LANG/LC_CTYPE/LC_COLLATE are UNSET rather than left
# alone so that LC_ALL is the only locale input the arm has — an inherited
# LC_CTYPE would make the two arms differ by less than their labels claim.
rc9_arm() {
  local label="$1" loc="$2" out rc n planned
  # Each verifier clause starts a line with a probe or probe_says call.
  # Count the calls before running the verifier, independent of their labels.
  if ! planned="$(LC_ALL=C awk '/^[[:space:]]*probe(_says)?[[:space:]]+/ { n++ } END { print n+0 }' "$VERIFY")"; then
    blocked "cannot read the selftest plan in $VERIFY under $label"
    return
  fi
  if [ "$planned" -eq 0 ]; then
    bad "no selftest probes declared in $VERIFY under $label"
    return
  fi
  out="$(env -u LANG -u LC_CTYPE -u LC_COLLATE LC_ALL="$loc" bash "$VERIFY" --selftest 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then
    if n="$(rc9_count "$planned" <<<"$out")"; then
      ok "verify --selftest passes under $label ($n mutation clauses)"
    else
      bad "verify --selftest exited 0 under $label but expected 1/$planned through $planned/$planned (numbered passes: ${n:-0})"
    fi
  else
    bad "verify --selftest is red under $label (exit $rc): $(LC_ALL=C grep -m2 -a 'SELFTEST FAIL\|BLOCKED\|towc\|illegal byte' <<<"$out" | tr -d '\200-\377')"
  fi
}

# ── the §5b/§6 verify fixtures, derived from the committed spec ──────────────
# Written ONCE here, before any lane forks, because arms in several lanes read
# them (§6–§8b, §11b, §14f, §22, §26, §31); every lane copies them with the rest
# of $TMP. Why they are derived and never typed is told in §6.
cat > "$TMP/enforced.json" <<JSON
$(jq '.enforced = true' "$SPEC")
JSON
jq '{
  required_status_checks: {
    strict: .protection.required_status_checks.strict,
    checks: .protection.required_status_checks.checks
  },
  enforce_admins:                   { enabled: .protection.enforce_admins },
  required_signatures:              { enabled: false },
  required_linear_history:          { enabled: .protection.required_linear_history },
  allow_force_pushes:               { enabled: .protection.allow_force_pushes },
  allow_deletions:                  { enabled: .protection.allow_deletions },
  block_creations:                  { enabled: .protection.block_creations },
  required_conversation_resolution: { enabled: .protection.required_conversation_resolution },
  lock_branch:                      { enabled: .protection.lock_branch },
  allow_fork_syncing:               { enabled: .protection.allow_fork_syncing }
}' "$SPEC" > "$TMP/rb.json"

# `runs.json`: one green rendered row per required context.
runs_from_spec() { # [jq filter applied to the rows array]
  jq -c --argjson f 0 '[ .protection.required_status_checks.checks[]
        | { name: .context, conclusion: "success", started_at: "2026-07-28T01:00:00Z" } ]
      | { check_runs: . }' "$SPEC"
}
runs_from_spec > "$TMP/runs.json"
