# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-contracts.sh — §24, §25 of scripts/required-checks.test.sh:
# S7 reasons byte-identical, and the exit-code contract.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-contracts.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-contracts.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-contracts.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ── 24 ───────────────────────────────────────────────────────────────────────
# `S7 EXCLUDED BY DECISION` reasons are hand-maintained prose that lives in TWO
# files at once: the `EXCLUDED_BY_DECISION_REASONS` constants in
# scripts/required-checks-generate.sh, and the `.reason` of the matching row in
# .github/required-checks.json. The emit unions the two ledgers as
# `group_by(.context) | map(.[-1])` with the committed rows FIRST and the freshly
# generated rows APPENDED, so the LAST row wins: the GENERATOR's copy silently
# overwrites the file's on every regeneration, and §14b asserts that precedence
# as intended.
#
# WHY THIS SECTION EXISTS, and it is a MEASURED near-miss rather than a worry.
# The file's copy of the spec-gate reason was corrected BY HAND on 2026-08-06
# (wave 36) to delete a re-evaluation trigger that could never fire. The
# generator's copy was not. An offline regeneration on origin/main OVERWROTE
# BOTH committed S7 rows — the dead trigger back in the highest-authority file
# in the estate, and nothing in this suite noticing. The constants were realigned
# in #14710; this section is the tripwire that keeps them aligned, and it
# deliberately did NOT ship in that PR, because a guard co-merged with its own
# fix has no red to point at and arrives with a vacuous fail arm.
#
# TWO FILE READS. No network, no `gh`, no credential, no fixture, no clock.
#
# THE COMPARISON IS ON BYTES, NOT CHARACTERS, and that distinction is not
# pedantry: both reasons carry em dashes, so a character count reads 1999/990
# where the byte count reads 2012/998 — a length check written in the wrong unit
# would agree with itself while the text differed. The reasons also carry
# backticks, apostrophes and double quotes that survive only if the constants are
# read the way bash itself reads them, so the arrays are SOURCED out of the
# generator rather than re-parsed with a regex (a regex would be testing this
# section's own pattern, not the value the generator assigns) and compared with
# `cmp`, which names the first differing byte offset instead of merely saying no.
#
# THE REVERSE DIRECTION, STATED SO IT IS NOT MISREAD. The committed spec holds
# FOUR contexts under S7; the generator names only TWO. `Dispatch (compose-smoke
# paths)` and `PR task gate self-test` have no generator constant BY DESIGN —
# they survive a regeneration through the BASE half of that same union. So "every
# S7 row in the spec has a generator constant" is FALSE on a healthy tree and is
# not asserted here. What is asserted is the direction that can erase a
# correction: every generator constant must have EXACTLY ONE committed row, and
# that row must match it byte for byte.

section "24. the generator's hand-maintained S7 reasons are byte-identical to the committed rows a regeneration would overwrite"

# A pure function of (generator, spec) so the mutation twins below can re-run it
# against a MUTATED COPY of either side and watch it red. It never exits
# non-zero; the verdict is in the lines it prints, which is what lets one call
# serve both the clean read and the four mutants.
s7_report() {  # $1 = generator, $2 = spec, $3 = tag for temp files
  local gen="$1" spec="$2" blk="$TMP/s7-consts-$3.sh"
  # Only the two array literals, lifted verbatim. If either block is ever
  # renamed the extraction comes back empty and the CHECKED line below reads 0,
  # which is a red — never a silent skip.
  sed -n '/^EXCLUDED_BY_DECISION_NAMES=(/,/^)/p
          /^EXCLUDED_BY_DECISION_REASONS=(/,/^)/p' "$gen" > "$blk"
  (
    EXCLUDED_BY_DECISION_NAMES=()
    EXCLUDED_BY_DECISION_REASONS=()
    # shellcheck source=/dev/null
    . "$blk"
    i=0
    printf 'CHECKED\t%s\t%s\n' \
      "${#EXCLUDED_BY_DECISION_NAMES[@]}" "${#EXCLUDED_BY_DECISION_REASONS[@]}"
    if [ "${#EXCLUDED_BY_DECISION_NAMES[@]}" -ne "${#EXCLUDED_BY_DECISION_REASONS[@]}" ]; then
      # An off-by-one here does not merely lose an entry: it pairs every later
      # name with the WRONG reason, and each of those still looks like prose.
      printf 'ARITY\t%s\t%s\n' \
        "${#EXCLUDED_BY_DECISION_NAMES[@]}" "${#EXCLUDED_BY_DECISION_REASONS[@]}"
    fi
    while [ "$i" -lt "${#EXCLUDED_BY_DECISION_NAMES[@]}" ]; do
      n="${EXCLUDED_BY_DECISION_NAMES[$i]}"
      case "${EXCLUDED_BY_DECISION_REASONS[$i]:-}" in
        "S7 EXCLUDED BY DECISION"*) : ;;
        *) printf 'SHAPE\t%s\n' "$n" ;;
      esac
      rows="$(jq --arg c "$n" '[.exclusions[] | select(.context == $c)] | length' "$spec")"
      if [ "$rows" -eq 0 ]; then
        printf 'MISSING\t%s\n' "$n"
      elif [ "$rows" -ne 1 ]; then
        # The union keeps `.[-1]` per context, so a duplicate row means the file
        # already disagrees with itself and the comparison below is a coin flip.
        printf 'DUP\t%s\t%s\n' "$n" "$rows"
      else
        printf '%s' "${EXCLUDED_BY_DECISION_REASONS[$i]}" > "$TMP/s7-gen-$3-$i.txt"
        jq -rj --arg c "$n" 'first(.exclusions[] | select(.context == $c) | .reason)' \
          "$spec" > "$TMP/s7-spec-$3-$i.txt"
        if cmp -s "$TMP/s7-gen-$3-$i.txt" "$TMP/s7-spec-$3-$i.txt"; then
          printf 'MATCH\t%s\t%s bytes\n' "$n" "$(wc -c < "$TMP/s7-spec-$3-$i.txt" | tr -d ' ')"
        else
          printf 'DRIFT\t%s\t%s\n' "$n" \
            "$(cmp "$TMP/s7-gen-$3-$i.txt" "$TMP/s7-spec-$3-$i.txt" 2>&1 | sed 's/.*differ: //')"
        fi
      fi
      i=$((i + 1))
    done
  )
}

RC24_CLEAN="$(s7_report "$GEN" "$SPEC" clean)"

# NON-VACUITY FIRST. Every clause below is an ABSENCE claim over this report, and
# an empty report satisfies all of them. So the report must first be shown to
# have actually read something.
RC24_NAMES="$(grep '^CHECKED	' <<<"$RC24_CLEAN" | cut -f2)"
RC24_REASONS="$(grep '^CHECKED	' <<<"$RC24_CLEAN" | cut -f3)"
if [ -n "$RC24_NAMES" ] && [ -n "$RC24_REASONS" ] \
   && [ "$RC24_NAMES" -ge 2 ] 2>/dev/null && [ "$RC24_REASONS" -ge 2 ] 2>/dev/null; then
  ok "the S7 constants are SOURCED out of the generator by bash itself — $RC24_NAMES names, $RC24_REASONS reasons, neither list empty"
else
  bad "the S7 array extraction came back empty or too short — every clause below would pass vacuously: $(grep '^CHECKED	' <<<"$RC24_CLEAN" | tr '\n' ' ' || echo '(no CHECKED line at all)')"
fi

RC24_MATCHES="$(grep -c '^MATCH	' <<<"$RC24_CLEAN" || true)"
if [ "$RC24_MATCHES" = "$RC24_NAMES" ]; then
  ok "every generator S7 constant matches its committed row byte for byte ($RC24_MATCHES of $RC24_NAMES: $(grep '^MATCH	' <<<"$RC24_CLEAN" | cut -f2,3 | tr '\n' ';' | sed 's/;$//'))"
else
  bad "a hand-maintained S7 reason has drifted from the row it will overwrite on the next regeneration: $(grep -v '^MATCH	' <<<"$RC24_CLEAN" | tr '\n' ' ')"
fi

# The pristine tree passing IS the byte-honesty proof: these reasons carry
# backticks, apostrophes, double quotes and em dashes, and a comparison that
# mangled any of them could not come back clean on an unmodified tree.
if ! grep -qE '^(ARITY|MISSING|DUP|SHAPE)	' <<<"$RC24_CLEAN"; then
  ok "…and the ledger is well-formed: paired arrays, one committed row per constant, every reason still an S7 hold"
else
  bad "the S7 ledger is malformed: $(grep -E '^(ARITY|MISSING|DUP|SHAPE)	' <<<"$RC24_CLEAN" | tr '\n' ' ')"
fi

# ── MUTATION TWIN 1: the generator drifts away from the file. ────────────────
# This is the defect's own shape — the generator holding an older wording than
# the row it overwrites — reproduced by changing ONE character.
RC24_GEN_DRIFT="$TMP/rc24-gen-drift.sh"
sed 's/green on main head 6e53d2782/green on main head 6e53d2783/' "$GEN" > "$RC24_GEN_DRIFT"
if [ "$(grep -c '6e53d2783' "$RC24_GEN_DRIFT" || true)" = "1" ] \
   && [ "$(grep -c '6e53d2782' "$RC24_GEN_DRIFT" || true)" = "0" ]; then
  ok "the drift mutation applies: a COPY of the generator carries one changed character inside the \`Security gate\` reason"
else
  bad "the drift mutation did not apply — the anchor moved, so the clause below is vacuous"
fi
RC24_D="$(s7_report "$RC24_GEN_DRIFT" "$SPEC" gendrift)"
if grep -q '^DRIFT	Security gate	' <<<"$RC24_D"; then
  ok "…and the check REDS on it, naming the context and the first differing byte: $(grep '^DRIFT	Security gate	' <<<"$RC24_D" | cut -f3)"
else
  bad "one changed character in a generator S7 reason passed: $(tr '\n' ' ' <<<"$RC24_D")"
fi

# ── MUTATION TWIN 2: the file drifts away from the generator. ────────────────
# The mirror direction, and it is not the same clause: a hand-edit to the
# committed row that nobody carried back into the generator is exactly what
# 2026-08-06 did, and it is the state this section was written to catch.
RC24_SPEC_DRIFT="$TMP/rc24-spec-drift.json"
jq '(.exclusions[] | select(.context == "Required-check spec gate") | .reason)
    |= sub("wave 36"; "wave 37")' "$SPEC" > "$RC24_SPEC_DRIFT"
if [ "$(jq '[.exclusions[] | select(.reason | contains("wave 37"))] | length' "$RC24_SPEC_DRIFT")" = "1" ]; then
  ok "the spec-side mutation applies: a COPY of the committed file carries an edited \`Required-check spec gate\` reason"
else
  bad "the spec-side mutation did not apply — the anchor moved, so the clause below is vacuous"
fi
RC24_S="$(s7_report "$GEN" "$RC24_SPEC_DRIFT" specdrift)"
if grep -q '^DRIFT	Required-check spec gate	' <<<"$RC24_S"; then
  ok "…and the check REDS on that side too: $(grep '^DRIFT	Required-check spec gate	' <<<"$RC24_S" | cut -f3)"
else
  bad "a hand-edit to a committed S7 reason passed unnoticed: $(tr '\n' ' ' <<<"$RC24_S")"
fi

# ── MUTATION TWIN 3: the committed row disappears entirely. ──────────────────
# A DRIFT clause alone cannot see this: with no row to compare against, a
# comparison-only check has nothing to say and stays green while the hold is
# gone from the file the merge oracle reads.
RC24_SPEC_LOSS="$TMP/rc24-spec-loss.json"
jq 'del(.exclusions[] | select(.context == "Security gate"))' "$SPEC" > "$RC24_SPEC_LOSS"
if [ "$(jq '[.exclusions[] | select(.context == "Security gate")] | length' "$RC24_SPEC_LOSS")" = "0" ]; then
  ok "the loss mutation applies: a COPY of the committed file no longer carries a \`Security gate\` exclusion row"
else
  bad "the loss mutation did not apply — the row survived the delete, so the clause below is vacuous"
fi
if grep -q '^MISSING	Security gate$' <<<"$(s7_report "$GEN" "$RC24_SPEC_LOSS" specloss)"; then
  ok "…and the check REDS on the absence, not just on a difference"
else
  bad "a generator S7 constant with no committed row at all passed"
fi

# ── MUTATION TWIN 4: the two arrays fall out of step. ────────────────────────
# The quietest failure of the four. Drop a NAME and every later name inherits
# the wrong reason — each of which still reads as plausible S7 prose, so no
# per-row text comparison can be trusted until the pairing is.
RC24_GEN_ARITY="$TMP/rc24-gen-arity.sh"
sed 's/^  "Security gate"$//' "$GEN" > "$RC24_GEN_ARITY"
if [ "$(grep -c '^  "Security gate"$' "$RC24_GEN_ARITY" || true)" = "0" ]; then
  ok "the arity mutation applies: a COPY of the generator names one fewer context than it carries reasons"
else
  bad "the arity mutation did not apply — the entry survived, so the clause below is vacuous"
fi
# The expected ARITY line is DERIVED from the clean read above, never typed: one
# name fewer than the generator carries, against the reasons it still carries.
# A typed `5 6` went stale the day a seventh S7 name landed and redded a correct
# tree; this pair moves with the arrays and still reds a check that stays silent.
RC24_ARITY_WANT="$(printf 'ARITY\t%s\t%s' "$((RC24_NAMES - 1))" "$RC24_REASONS")"
if grep -qxF "$RC24_ARITY_WANT" <<<"$(s7_report "$RC24_GEN_ARITY" "$SPEC" genarity)"; then
  ok "…and the check REDS on the unpaired lists before it compares a single reason ($(tr '\t' ' ' <<<"$RC24_ARITY_WANT"), derived from the clean read's $RC24_NAMES/$RC24_REASONS)"
else
  bad "the S7 name and reason arrays can fall out of step without a red — every pairing below the gap would be silently wrong"
fi


section "25. the exit-code contract: a PRODUCER THAT REFUSED is 4, an ASSERTION THAT DRIFTED is 1, and neither can wear the other's code"

# WHY THIS SECTION EXISTS AT ALL. #14371 made a generator refusal READABLE and
# deliberately left the machine half alone, because promoting unreadable-input
# to its own exit code is a CONTRACT change and a contract change smuggled
# inside an outage fix is how a gate acquires two owners and no reviewer. This
# is that contract change, paid separately — and a contract with no mutation
# behind it re-conflates the moment someone writes the next `bad`. Both
# directions are pinned here, because a single-direction proof is worthless:
# the whole value is that the two are SEPARABLE.
#
# The end-to-end shape (chmod the generator unreadable, run the whole suite,
# watch it exit 4) cannot live inside the suite — it would have to re-invoke
# itself, and a ~4-minute run per clause is not a test, it is a second CI job.
# What lives here is the two things that decide the code: the TABLE, and the
# ROUTER that feeds it. Everything above them is ordinary assertion counting.

# (a) THE TABLE. rc_exit_code is the single copy of the rule the tally line
# also uses, so this clause is asserting the shipped mapping, not a restatement
# of it. Blocked outranks failed, and zero/zero is the only 0.
RC25_TABLE=""
for RC25_CASE in "0 0 0" "3 0 1" "0 2 4" "5 2 4"; do
  # shellcheck disable=SC2086
  set -- $RC25_CASE
  RC25_TABLE="$RC25_TABLE f=$1,b=$2->$(rc_exit_code "$1" "$2") expected $3;"
done
if [ "$RC25_TABLE" = " f=0,b=0->0 expected 0; f=3,b=0->1 expected 1; f=0,b=2->4 expected 4; f=5,b=2->4 expected 4;" ]; then
  ok "the exit-code table holds: clean=0, drift-only=1, blocked-only=4, and BOTH=4 (a run that could not read an input has no verdict to report, so the hold outranks the partial red)"
else
  bad "rc_exit_code does not implement the header's table: $RC25_TABLE"
fi

# (b) THE ROUTER, BOTH DIRECTIONS, against the REAL fail_emit — not a copy of
# its condition. The counters are saved and restored around the specimens so
# this section costs the tally exactly the assertions it declares.
RC25_P0=$PASS; RC25_F0=$FAIL; RC25_B0=$BLOCKED; RC25_ERR0="$GEN_EMIT_ERR"

GEN_EMIT_ERR="SELFTEST SPECIMEN: the generator REFUSED (exit 9), wrote no spec.json"
fail_emit "SELFTEST SPECIMEN — not a real failure, section 25 is proving the router" 2>/dev/null
RC25_REFUSAL_B=$((BLOCKED - RC25_B0)); RC25_REFUSAL_F=$((FAIL - RC25_F0))

GEN_EMIT_ERR=""
fail_emit "SELFTEST SPECIMEN — not a real failure, section 25 is proving the router" 2>/dev/null
RC25_DRIFT_B=$((BLOCKED - RC25_B0 - RC25_REFUSAL_B)); RC25_DRIFT_F=$((FAIL - RC25_F0 - RC25_REFUSAL_F))

PASS=$RC25_P0; FAIL=$RC25_F0; BLOCKED=$RC25_B0; GEN_EMIT_ERR="$RC25_ERR0"

if [ "$RC25_REFUSAL_B" -eq 1 ] && [ "$RC25_REFUSAL_F" -eq 0 ]; then
  ok "(a) with the producer's own refusal on record, a consuming site counts BLOCKED and not failed — the code the tally maps to 4"
else
  bad "a producer refusal did not route to BLOCKED (blocked +$RC25_REFUSAL_B, failed +$RC25_REFUSAL_F) — every generator outage would report as spec drift again, which is exactly what #14371 left unpaid"
fi
if [ "$RC25_DRIFT_F" -eq 1 ] && [ "$RC25_DRIFT_B" -eq 0 ]; then
  ok "(b) …and with NO refusal on record the identical call counts FAILED and not blocked — genuine drift still maps to 1, so 4 can never absorb a real verdict"
else
  bad "an ordinary assertion failure routed to BLOCKED (blocked +$RC25_DRIFT_B, failed +$RC25_DRIFT_F) — drift would be reported as a hold and nobody would fix the repo"
fi

# (c) THE RATCHET. The two clauses above prove the router; this one proves the
# router is still WIRED. A future site written as a bare `bad` over a file the
# generator never wrote re-conflates the contract silently — the suite would
# stay green and exit 1 on an outage again. The needles are SPLIT so this
# clause cannot match its own source lines (the trap that makes a self-grep
# report a phantom hit).
RC25_OLD_NEEDLE='bad "$('"why_emit"
RC25_NEW_NEEDLE='fail_emit "$('"why_emit"
# A COMMENT IS NOT A CALL SITE. `grep -cF` over the whole file counted the
# PROSE that names the old shape as an instance of it: §27's note "that ratchet
# counts `bad "$(why_emit` sites" carries the needle inside backticks, so this
# clause reported 1 surviving site and reddened the suite over a sentence. It
# was a standing red on main (2026-09-12 run 34701385467 named it at line 6548;
# 2026-09-13 PR run 34755410507 at 6700 — the line number moved with the file,
# the "finding" never did), invisible for a day because the E2BIG above stopped
# the suite before it. Comment lines are stripped from BOTH counts: an
# explanation of the defect must not read as the defect, and the non-vacuity
# count must be a count of real call sites too.
# The suite is its entry file AND every arm module it sources, so the sites are
# counted across all of them (RC_SUITE_FILES, set by the suite). `-h` keeps the
# `N:text` shape the two filters below were written for.
rc25_sites() { grep -hnF "$1" "${RC_SUITE_FILES[@]}" | sed 's/^[0-9]*://' | grep -vc '^[[:space:]]*#' || true; }
rc25_show()  { grep -hnF "$1" "${RC_SUITE_FILES[@]}" | awk -F: '{l=$0; sub(/^[0-9]+:/,"",l); if (l !~ /^[[:space:]]*#/) print}'; }
RC25_OLD_N="$(rc25_sites "$RC25_OLD_NEEDLE")"
RC25_NEW_N="$(rc25_sites "$RC25_NEW_NEEDLE")"
if [ "$RC25_NEW_N" -gt 0 ]; then
  ok "the ratchet is non-vacuous: $RC25_NEW_N site(s) consume a generator-written spec through the router"
else
  bad "no site routes a generator-written spec through fail_emit — the two clauses above are proving a function nothing calls"
fi
if [ "$RC25_OLD_N" -eq 0 ]; then
  ok "…and NO site still reds a generator-written spec with a bare failure — the exit-4 contract cannot be silently re-conflated one call site at a time"
else
  bad "$RC25_OLD_N site(s) still red a generator-written spec with a bare failure, so a generator outage there is reported as spec drift (exit 1): $(rc25_show "$RC25_OLD_NEEDLE" | head -3 | tr '\n' '⏎')"
fi

# An exit of zero is insufficient for both the nested verifier and an arm.
rc25_numbering() {
  local planned="$1" want="$2" got rc=0
  shift 2
  got="$(printf '  ok   %s probe\n' "$@" | rc9_count "$planned")" || rc=$?
  if [ "$rc:$got" = "$want" ]; then
    ok "selftest numbering $* returned $rc after $got numbered passes"
  else
    bad "selftest numbering $* gave status:count $rc:$got, expected $want"
  fi
}
rc25_numbering 3 0:3 1/3 2/3 3/3
rc25_numbering 3 1:2 1/3 3/3
rc25_numbering 3 1:3 1/3 1/3 3/3
rc25_numbering 2 1:2 1/3 2/2
rc25_numbering 1 1:0 0/0

# The identical 1/1 result is valid for one planned probe and invalid when
# a second probe was never reached. Exercise §9 with both kinds of call.
rc25_verify_case() {
  local label="$1" counters="$2" message="$3"
  cat > "$TMP/short-verify.sh" <<'RC25'
probe() { echo "  ok   $1 (exit 0)"; }
probe_says() { probe "$1"; }
RC25
  printf 'probe "%s first"\nexit 0\n' "$4" >> "$TMP/short-verify.sh"
  if [ "$5" = two ]; then
    echo 'probe_says "2/2 second"' >> "$TMP/short-verify.sh"
  fi
  if ( PASS=0 FAIL=0
       VERIFY="$TMP/short-verify.sh" rc9_arm specimen C
       [ "$PASS $FAIL" = "$counters" ] ) > "$TMP/short-verify.log" 2>&1 &&
     grep -qF "$message" "$TMP/short-verify.log"; then
    ok "§9 $label"
  else
    bad "§9 $label: $(cat "$TMP/short-verify.log")"
  fi
}
rc25_verify_case "accepts a complete one-probe plan" "1 0" "passes under specimen" 1/1 one
rc25_verify_case "rejects 1/1 with a second probe still planned" "0 1" "numbered passes: 1" 1/1 two
rc25_verify_case "rejects an early exit after 1/2" "0 1" "numbered passes: 1" 1/2 two

# Run the real bookkeeping in a subshell so the fixtures cannot change this
# arm's counters, result file or API settings.
rc25_empty_arm() (
  # shellcheck disable=SC2034  # rc_arm_stop reads the stage switches
  RC_ARM="$1" HERMETIC="$2" LIVE="$3" RC_RUN="$TMP/empty-arm"
  mkdir -p "$RC_RUN"
  rc_arm_start
  :
  rc_arm_stop 2>/dev/null
  read -r rc_p rc_f rc_b _ < "$RC_RUN/$RC_ARM.result"
  [ "$rc_p $rc_f $rc_b" = "0 $4 0" ]
)
if rc25_empty_arm sample 1 0 1 && rc25_empty_arm api 1 0 0 && rc25_empty_arm live 1 0 0 &&
   rc25_empty_arm api 0 0 1 && rc25_empty_arm live 0 1 1; then
  ok "only disabled API and live arms may run zero checks"
else
  bad "empty arm accounting disagrees with the API or live switch"
fi
