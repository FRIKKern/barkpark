# shellcheck shell=bash
# shellcheck disable=SC2153,SC2154  # SPEC, TMP and the first half's names are set before this is sourced
# required-checks-test-loss-2.sh — the rest of §14b, §14e–§14g of scripts/required-checks.test.sh:
# the intersection in both directions, the argv shape, and the ACK_EX ratchet.
#
# A MODULE, the SECOND HALF of arm `loss`: sourced right after
# required-checks-test-loss.sh in one shell or lane (one RC_CHAINS chain), it reads
# what that half left behind. Read the suite's header and that file first.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-loss-2.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-loss-2.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac
[ -n "${RC_SUITE:-}" ] || { echo "required-checks-test-loss-2.sh: a module of scripts/required-checks.test.sh, sourced by it; run: bash scripts/required-checks.test.sh" >&2; exit 2; }
rc_after_arm loss

# ── THE INTERSECTION, IN BOTH DIRECTIONS (cgsiw-s4 c6) ──────────────────────
#
# The clause above proves ONE direction, and only for ONE name: a committed
# EXCLUSION (`Cloud gate`) that this run derives as REQUIRED is refused, and its
# acknowledgement drops the row. That leaves the mirror unasserted. A spec can
# also go incoherent the other way round — a context the COMMITTED spec requires
# arriving in the emitted `.exclusions` — and nothing here would have noticed,
# because every predicate above is keyed on `Cloud gate` by name.
#
# So state the invariant as a SET operation over the whole emitted document,
# spelled out in both directions rather than once (a jq `index` on one list is
# not a symmetric read of two: it asks whether THIS name is on THAT list, and
# the answer depends on which list you iterate). Applied to every spec this
# section had the generator write.
rc_intersect_empty() { # <spec.json> -> prints the offending contexts, if any
  jq -r '([.protection.required_status_checks.checks[]?.context] // []) as $req
         | ([.exclusions[]?.context] // []) as $exc
         | (($req | map(. as $c | $exc | index($c) != null) | indices(true) | map($req[.])) +
            ($exc | map(. as $c | $req | index($c) != null) | indices(true) | map($exc[.])))
         | unique | .[]' "$1" 2>/dev/null
}
RC_INT_BAD=""
for rc_int_f in "$TMP/seeded-spec.json" "$TMP/promoted-spec.json"; do
  [ -s "$rc_int_f" ] || { RC_INT_BAD="$RC_INT_BAD $(basename "$rc_int_f"):unwritten"; continue; }
  rc_int_hits="$(rc_intersect_empty "$rc_int_f" | tr '\n' ',')"
  [ -z "$rc_int_hits" ] || RC_INT_BAD="$RC_INT_BAD $(basename "$rc_int_f"):$rc_int_hits"
done
# Non-vacuity FIRST: a predicate that reads zero names from both lists reports an
# empty intersection for the same reason an empty file does.
RC_INT_REQ_N="$(jq '[.protection.required_status_checks.checks[]?.context] | length' "$TMP/promoted-spec.json" 2>/dev/null || echo 0)"
RC_INT_EXC_N="$(jq '[.exclusions[]?.context] | length' "$TMP/promoted-spec.json" 2>/dev/null || echo 0)"
if [ "$RC_INT_REQ_N" -ge 1 ] && [ "$RC_INT_EXC_N" -ge 1 ] && [ -z "$RC_INT_BAD" ]; then
  ok "the emitted spec's required×excluded intersection is EMPTY in BOTH directions ($RC_INT_REQ_N required × $RC_INT_EXC_N excluded, read as a set operation over the whole document rather than an \`index\` on one name)"
elif [ "$RC_INT_REQ_N" -lt 1 ] || [ "$RC_INT_EXC_N" -lt 1 ]; then
  bad "the intersection clause read $RC_INT_REQ_N required and $RC_INT_EXC_N excluded context(s) — one empty list makes the predicate vacuous"
else
  bad "a context is emitted as BOTH required and excluded:$RC_INT_BAD"
fi
# …and the committed side of the mirror: no context the COMMITTED spec REQUIRES
# may arrive in an emitted `.exclusions`. This is the direction the clause above
# does not cover at all.
RC_INT_CROSS="$(jq -r --slurpfile b "$SPEC" \
  '[.exclusions[]?.context] as $exc
   | [$b[0].protection.required_status_checks.checks[]?.context]
   | map(. as $c | select($exc | index($c) != null)) | .[]' \
  "$TMP/promoted-spec.json" 2>/dev/null | tr '\n' ',')"
if [ -z "$RC_INT_CROSS" ]; then
  ok "…and no context the COMMITTED spec REQUIRES appears in the emitted exclusions (committed-REQUIRED × derived-EXCLUDED — the direction the \`Cloud gate\` clause above never reads)"
else
  bad "a committed REQUIRED context was emitted as an exclusion: $RC_INT_CROSS"
fi
# MUTATION PROOF of the predicate itself. Both clauses above are ASSERTIONS over
# a document, not a guard with a call site to remove — so what has to be shown is
# that the predicate can SEE the state it forbids. Plant the contradiction in a
# scratch copy and it must name the planted context, in both directions.
RC_INT_MUT="$TMP/int-contradiction.json"
RC_INT_PLANT="$(jq -r '.protection.required_status_checks.checks[0].context' "$TMP/promoted-spec.json" 2>/dev/null)"
jq --arg c "$RC_INT_PLANT" '.exclusions += [{context: $c, reason: "PLANTED BY THE TEST SUITE"}]' \
  "$TMP/promoted-spec.json" > "$RC_INT_MUT" 2>/dev/null || : > "$RC_INT_MUT"
RC_INT_MUT_HITS="$(rc_intersect_empty "$RC_INT_MUT" | tr '\n' ',')"
if [ -n "$RC_INT_PLANT" ] && [ "$RC_INT_MUT_HITS" = "$RC_INT_PLANT," ]; then
  ok "…and the predicate is mutation-proven able to fail: planting \`$RC_INT_PLANT\` on the exclusion list of an otherwise-coherent spec makes it name exactly that context (mutation-proven able to fail)"
else
  bad "the planted both-lists contradiction was not reported (planted '$RC_INT_PLANT', predicate said '${RC_INT_MUT_HITS:-nothing}') — the intersection clauses above are vacuous"
fi

section "14e. THE EMIT'S ARGV SHAPE — no single jq argument may cross Linux's 128 KiB per-argument cap"

# WHAT BROKE, AND WHY NO ASSERTION IN THIS FILE SAW IT. Until 2026-09-13 the emit
# passed the whole committed spec to jq as `--argjson base "$base_json"` — one
# execve argument holding the entire file. Linux caps a SINGLE argument at
# MAX_ARG_STRLEN (32 pages = 131072 bytes) independently of ARG_MAX, so the cap
# is a per-string one that total-size headroom never relieves. #17989 grew
# .github/required-checks.json from 98,463 to 133,127 bytes (661e87d9f) to give
# the 22 unaccounted rendered names a written status — and from that commit EVERY
# generator call on a Linux runner died with
#   scripts/required-checks-generate.sh: line 1493: /usr/bin/jq: Argument list too long
# exit 126. §14/§14b/§24 and the promoted-spec clauses all route that through
# `fail_emit` into BLOCKED, which is correct — it IS a producer refusal — and the
# workflow then reds as a HOLD. Measured: required-checks-drift concluded failure
# on every main head from 661e87d9f (run 34745232714) through a9f727cbc (run
# 34752269932) with the census clause GREEN underneath it, i.e. the drift detector
# had stopped being able to say anything about drift.
#
# MACOS CANNOT REPRODUCE IT: Darwin enforces a total ARG_MAX (~1 MiB) and no
# per-argument cap, so the same call succeeds on a developer laptop and dies in
# CI. A test that waited for the limit would therefore be a test that only ever
# runs in the place it cannot help. So this section asserts the SHAPE instead —
# it measures the longest single argument every jq call in a full emit receives,
# on any platform, and refuses one over the cap.
RC_ARGV_DIR="$TMP/argv-shim"
RC_ARGV_LOG="$TMP/argv-maxlen.txt"
mkdir -p "$RC_ARGV_DIR"
: > "$RC_ARGV_LOG"
RC_REAL_JQ="$(command -v jq)"
# LC_ALL=C makes bash's ${#a} count BYTES, which is the quantity execve measures;
# under a UTF-8 locale it counts characters and would under-report every reason
# string carrying an em dash — the exact strings that make this file large.
cat > "$RC_ARGV_DIR/jq" <<RC_SHIM
#!/usr/bin/env bash
LC_ALL=C
rc_max=0
for rc_a in "\$@"; do
  rc_n=\${#rc_a}
  [ "\$rc_n" -gt "\$rc_max" ] && rc_max=\$rc_n
done
printf '%s\n' "\$rc_max" >> "$RC_ARGV_LOG"
exec "$RC_REAL_JQ" "\$@"
RC_SHIM
chmod +x "$RC_ARGV_DIR/jq"

# MAX_ARG_STRLEN on Linux: 32 pages x 4096. Not a preference — the kernel's own
# constant (fs/exec.c), unchanged across every runner image this repo uses.
RC_ARGV_CAP=131072

# THE SHIM CANNOT MEASURE WHAT THE KERNEL REFUSES TO START. On Linux the plant
# below dies in execve BEFORE the shim's first line runs, so the over-cap
# argument is never logged and the maximum reads like an ordinary small one —
# measured in CI 2026-09-13: `FAIL the planted argv argument measured 2012
# byte(s)`, on a runner where the fault the plant reproduces is precisely what
# killed it. The probe therefore keeps the producer's EXIT STATUS and OUTPUT
# beside the measurement: over-cap-by-measurement (Darwin, which has no
# per-argument cap) and refused-by-name (Linux) are two readings of one fault,
# and the clause below accepts either as the detection.
rc_argv_probe() {  # $1 = the emit's --out path, rest = the command; sets RC_PROBE_*
  local out="$1"; shift
  : > "$RC_ARGV_LOG"
  rm -f "$out"
  RC_PROBE_OUT="$(PATH="$RC_ARGV_DIR:$PATH" "$@" 2>&1)" && RC_PROBE_RC=0 || RC_PROBE_RC=$?
  RC_PROBE_CALLS="$(grep -c . "$RC_ARGV_LOG" || true)"
  RC_PROBE_MAX="$(awk 'BEGIN{m=0} {if ($1+0 > m) m=$1+0} END{print m}' "$RC_ARGV_LOG")"
  RC_PROBE_SPEC=0; [ -s "$out" ] && RC_PROBE_SPEC=1
  return 0
}

rc_argv_probe "$TMP/argv-spec.json" \
  bash "$GEN" "${FIXARGS[@]}" "${ACK[@]}" --out "$TMP/argv-spec.json"
RC_ARGV_MAX="$RC_PROBE_MAX"
RC_ARGV_CALLS="$RC_PROBE_CALLS"
RC_ARGV_SPEC="$RC_PROBE_SPEC"

# THE PRECONDITION, FIRST: a shim that was never reached measures nothing, and an
# empty log would otherwise read byte-identically to "every argument is small".
if [ "${RC_ARGV_CALLS:-0}" -gt 0 ] && [ "$RC_ARGV_SPEC" -eq 1 ]; then
  ok "the shim is on the path the emit actually walks: $RC_ARGV_CALLS jq call(s) observed in one full emit, and the emit still wrote its spec (generator exit $RC_PROBE_RC)"
else
  bad "the argv shim recorded ${RC_ARGV_CALLS:-0} jq call(s) and the emit wrote $( [ "$RC_ARGV_SPEC" -eq 1 ] && echo "a spec" || echo "nothing") (generator exit $RC_PROBE_RC) — this section would be vacuous, fix the shim before reading the clause below"
fi

if [ -n "$RC_ARGV_MAX" ] && [ "$RC_ARGV_MAX" -le "$RC_ARGV_CAP" ]; then
  ok "no single jq argument in the emit exceeds MAX_ARG_STRLEN: longest is $RC_ARGV_MAX byte(s) of $RC_ARGV_CAP (committed spec is $(wc -c < "$SPEC" | tr -d ' ') bytes, and it travels by --slurpfile, not argv)"
else
  bad "a single jq argument is ${RC_ARGV_MAX:-unmeasured} byte(s), over the $RC_ARGV_CAP-byte per-argument cap — this emit dies \`Argument list too long\` (exit 126) on every Linux runner while passing on macOS"
fi

# MUTATION: the clause is only worth its line if it can SEE the shape it forbids.
# Plant the committed spec back into argv as one `--arg`, which is byte-for-byte
# the shape 661e87d9f hit, and leave the --slurpfile inputs alone so the emit
# still succeeds — the single variable under test is the argv shape, not the
# output.
RC_ARGV_MUT="$TMP/gen-argv-plant.sh"
sed 's|--slurpfile base_in "$argdir/base.json" \\|--slurpfile base_in "$argdir/base.json" --arg argv_plant "$base_json" \\|' \
  "$GEN" > "$RC_ARGV_MUT"
if grep -q 'argv_plant' "$RC_ARGV_MUT"; then
  ok "the argv-plant mutation applies: a copy of the generator passes the committed spec as one execve argument again"
else
  bad "the argv-plant mutation did not apply — the emit's --slurpfile line moved, so the proof below is vacuous"
fi
rc_argv_probe "$TMP/argv-plant-spec.json" \
  bash "$RC_ARGV_MUT" "${FIXARGS[@]}" "${ACK[@]}" --out "$TMP/argv-plant-spec.json"
RC_ARGV_MUT_MAX="$RC_PROBE_MAX"
RC_ARGV_MUT_E2BIG=0
case "$RC_PROBE_OUT" in *"Argument list too long"*) RC_ARGV_MUT_E2BIG=1 ;; esac
if [ "${RC_ARGV_MUT_MAX:-0}" -gt "$RC_ARGV_CAP" ]; then
  ok "…and with the spec back in argv the SAME measurement reads $RC_ARGV_MUT_MAX byte(s) — over the cap, so this clause reds on exactly the regression it was written for (mutation-proven able to fail, by measurement: this kernel has no per-argument cap)"
elif [ "$RC_ARGV_MUT_E2BIG" -eq 1 ] && [ "$RC_PROBE_RC" -ne 0 ] && [ "$RC_PROBE_SPEC" -eq 0 ]; then
  ok "…and with the spec back in argv this kernel REFUSES the emit by name — the producer exits $RC_PROBE_RC writing no spec and says \`Argument list too long\` (mutation-proven able to fail, by the kernel: execve dies before the shim's first line, which is why the measurement above reads only $RC_ARGV_MUT_MAX byte(s))"
else
  bad "the planted argv argument measured ${RC_ARGV_MUT_MAX:-nothing} byte(s), not over $RC_ARGV_CAP, AND the producer did not refuse by name (exit $RC_PROBE_RC, spec written=$RC_PROBE_SPEC) — the clause above cannot be shown able to fail"
fi

section "14f. THE CONSUMERS' ARGV SHAPE — the floor and the verifier read the SAME growing file, and neither may put it in argv"

# §14e closed the PRODUCER. This closes the two CONSUMERS, because the fault is a
# property of the FILE, not of the script that happened to hit it first: every
# tool in this family reads .github/required-checks.json, and that file grew from
# 98,463 to 133,127 bytes in a single PR (661e87d9f / #17989) and stood at
# 136,352 bytes at e029337793eb (measured 2026-09-13; the clauses below print
# the live number, this one dates itself deliberately). Whatever crosses MAX_ARG_STRLEN
# next will cross it the same way: a value that was comfortably small on the day
# it was written.
#
# LEFT STANDING DELIBERATELY, THEN CLOSED HERE. The #18123 fix converted the
# generator only, so its hunk stayed readable, and filed the survivor rather than
# forgetting it: scripts/required-checks-floor.sh passed the spec's whole
# `_readme` array as one execve argument (`--argjson g "$got_readme"`). Measured
# on origin/main at e029337793eb, 2026-09-13: `_readme` serialises to 8,005 bytes
# against the 131,072-byte cap — LATENT at roughly 16x margin, not live, and
# closing, because `_readme` is where essentially all of this file's growth goes
# (136,352 bytes of spec, of which `.protection` is 509). The floor now passes
# every spec-derived value by --slurpfile; scripts/required-checks-verify.sh
# still passes `.protection`-derived values in argv and is recorded SAFE for a
# reason this section MEASURES rather than asserts: those values are the
# protection subtree, which never carries `_readme` at all.
#
# MACOS CANNOT REPRODUCE ANY OF IT. Darwin enforces a total ARG_MAX and no
# per-argument cap, so every call here succeeds on a developer laptop at any
# size, and a local green proves nothing whatever about whether a Linux runner
# can start the process. That is the whole reason this clause measures a SHAPE
# on every platform instead of waiting for a size.
RC_CONS_CAP=131072

# One probe, no --out contract: the floor and the verifier write verdicts to
# stdout/stderr, so the PRECONDITION is that the shim saw calls at all. An empty
# log reads byte-identically to "every argument is small", which is why the
# call count is asserted separately below before any maximum is believed.
rc_cons_probe() {  # $@ = the command; sets RC_CONS_*
  : > "$RC_ARGV_LOG"
  RC_CONS_OUT="$(PATH="$RC_ARGV_DIR:$PATH" "$@" 2>&1)" && RC_CONS_RC=0 || RC_CONS_RC=$?
  RC_CONS_CALLS="$(grep -c . "$RC_ARGV_LOG" || true)"
  RC_CONS_MAX="$(awk 'BEGIN{m=0} {if ($1+0 > m) m=$1+0} END{print m}' "$RC_ARGV_LOG")"
  RC_CONS_E2BIG=0
  case "$RC_CONS_OUT" in *"Argument list too long"*) RC_CONS_E2BIG=1 ;; esac
  return 0
}

# A full floor run against the COMMITTED spec as both reference and candidate —
# the shape that walks every jq call in the script, including the _readme clause.
rc_cons_probe bash "$FLOOR" --reference "$SPEC" "$SPEC"
RC_FLOOR_MAX="$RC_CONS_MAX"; RC_FLOOR_CALLS="$RC_CONS_CALLS"; RC_FLOOR_RC="$RC_CONS_RC"
RC_FLOOR_VERDICT=0
case "$RC_CONS_OUT" in *"FLOOR OK"*) RC_FLOOR_VERDICT=1 ;; esac

if [ "${RC_FLOOR_CALLS:-0}" -gt 0 ] && [ "$RC_FLOOR_VERDICT" -eq 1 ]; then
  ok "the shim is on the path the floor actually walks: $RC_FLOOR_CALLS jq call(s) in one full floor run, and the run still reached its verdict (exit $RC_FLOOR_RC, FLOOR OK printed)"
else
  bad "the argv shim recorded ${RC_FLOOR_CALLS:-0} jq call(s) and the floor $( [ "$RC_FLOOR_VERDICT" -eq 1 ] && echo "printed" || echo "did NOT print") a verdict (exit $RC_FLOOR_RC) — this section would be vacuous, fix the probe before reading the clauses below"
fi

if [ -n "$RC_FLOOR_MAX" ] && [ "$RC_FLOOR_MAX" -le "$RC_CONS_CAP" ]; then
  ok "no single jq argument in a full floor run exceeds MAX_ARG_STRLEN: longest is $RC_FLOOR_MAX byte(s) of $RC_CONS_CAP (the spec is $(wc -c < "$SPEC" | tr -d ' ') bytes and its _readme $(jq -c '._readme // []' "$SPEC" | tr -d '\n' | wc -c | tr -d ' '); both travel by --slurpfile, not argv)"
else
  bad "a single jq argument in the floor run is ${RC_FLOOR_MAX:-unmeasured} byte(s), over the $RC_CONS_CAP-byte per-argument cap — this floor dies \`Argument list too long\` on every Linux runner while passing on macOS, and a floor that cannot start is a floor that cannot refuse"
fi

# THE SIBLING, MEASURED RATHER THAN TRUSTED. required-checks-verify.sh keeps
# `--argjson w "$(jq -c '.protection.required_status_checks.checks' "$SPEC")"`
# and `--argjson spec "$(jq -c '.protection' "$SPEC")"` in argv. Recording a site
# as safe is only worth its line if something re-measures it, so the same probe
# walks a full verify run: the day `.protection` starts carrying the growth,
# this clause reds here instead of the runner refusing the process there.
if [ -f "$TMP/enforced.json" ] && [ -f "$TMP/rb.json" ] && [ -f "$TMP/runs.json" ]; then
  rc_cons_probe bash "$VERIFY" --spec "$TMP/enforced.json" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe
  RC_VERIFY_MAX="$RC_CONS_MAX"; RC_VERIFY_CALLS="$RC_CONS_CALLS"
  if [ "${RC_VERIFY_CALLS:-0}" -gt 0 ] && [ "${RC_VERIFY_MAX:-0}" -le "$RC_CONS_CAP" ]; then
    ok "…and no single jq argument in a full verify run exceeds the cap either: longest is $RC_VERIFY_MAX byte(s) of $RC_CONS_CAP over $RC_VERIFY_CALLS call(s) — the argv values there are the .protection subtree ($(jq -c '.protection' "$SPEC" | tr -d '\n' | wc -c | tr -d ' ') bytes), which never carries _readme"
  else
    bad "the verify run recorded ${RC_VERIFY_CALLS:-0} jq call(s) with a longest argument of ${RC_VERIFY_MAX:-unmeasured} byte(s) against the $RC_CONS_CAP-byte cap — either the probe missed the run or .protection has grown into the same fault the floor just left"
  fi
else
  bad "the §6 verify fixtures are missing, so the verifier's argv shape went unmeasured — this is a gap, not a pass"
fi

# MUTATION: the floor clause is only worth its line if it can SEE the shape it
# forbids. Plant the whole reference spec back into argv on the same jq call the
# conversion touched — byte-for-byte the shape 661e87d9f hit in the generator,
# and the shape `_readme` reaches on its own after roughly one more #17989.
RC_CONS_MUT="$TMP/floor-argv-plant.sh"
sed 's|--slurpfile g_in "$argdir/got.json"|--slurpfile g_in "$argdir/got.json" --arg argv_plant "$ref"|' \
  "$FLOOR" > "$RC_CONS_MUT"
if grep -q 'argv_plant' "$RC_CONS_MUT"; then
  ok "the argv-plant mutation applies: a copy of the floor passes the whole reference spec as one execve argument again"
else
  bad "the argv-plant mutation did not apply — the floor's --slurpfile line moved, so the proof below is vacuous"
fi
rc_cons_probe bash "$RC_CONS_MUT" --reference "$SPEC" "$SPEC"
RC_MUT_MAX="$RC_CONS_MAX"; RC_MUT_RC="$RC_CONS_RC"; RC_MUT_E2BIG="$RC_CONS_E2BIG"
RC_MUT_VERDICT=0
case "$RC_CONS_OUT" in *"FLOOR OK"*) RC_MUT_VERDICT=1 ;; esac
if [ "${RC_MUT_MAX:-0}" -gt "$RC_CONS_CAP" ]; then
  ok "…and with the spec back in argv the SAME measurement reads $RC_MUT_MAX byte(s) — over the $RC_CONS_CAP-byte cap, so this clause reds on exactly the regression it was written for (mutation-proven able to fail, BY MEASUREMENT: this kernel has no per-argument cap)"
elif [ "$RC_MUT_E2BIG" -eq 1 ] && [ "$RC_MUT_RC" -ne 0 ] && [ "$RC_MUT_VERDICT" -eq 0 ]; then
  ok "…and with the spec back in argv this kernel REFUSES the floor BY NAME — it exits $RC_MUT_RC printing no verdict and says \`Argument list too long\` (mutation-proven able to fail, BY THE KERNEL: execve dies before the shim's first line, which is why the measurement above reads only $RC_MUT_MAX byte(s) — the trap §14e hit in CI on 2026-09-13)"
else
  bad "the planted argv argument measured ${RC_MUT_MAX:-nothing} byte(s), not over $RC_CONS_CAP, AND the floor did not refuse by name (exit $RC_MUT_RC, verdict printed=$RC_MUT_VERDICT) — the floor clause above cannot be shown able to fail"
fi

section "14g. ACK_EX IS A RATCHET IN BOTH DIRECTIONS — a needed name deleted reds, and so does a name no row needs"

# WHY (cch-w57-fu-exclusion-acks-are-typed-by-hand-every-regeneration). The
# header above ACK_EX says a row that STOPS being unrenderable reds this file.
# From a33e5ae39 (2026-09-10) that held in one direction only:
# scripts/required-checks-ack-derive.sh redded a MISSING acknowledgement and
# printed an EXTRA one as "note: ... (harmless ...)", exit 0. #19991 deleted two
# such names by hand after they sat unread. The deriver now reds on both; this
# section proves each direction by mutating a scratch copy of THIS file and
# re-running the deriver against the set it derived from the real tree.
#
# ONE derive (two generator passes over the frozen pair), then three cheap
# compares via --derived: the mutation arms test the ACK side only, which is
# the whole subject — the derivation is the deriver's own selftest's job
# (elixir.yml, `required-checks-ack-derive-selftest`).
ACKD="$REPO_ROOT/scripts/required-checks-ack-derive.sh"
ACKD_HARNESS="$REPO_ROOT/scripts/required-checks.test.sh"
ACKD_DER="$TMP/ackd-derived.txt"
ACKD_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --dump-derived "$ACKD_DER" 2>&1)" && ACKD_RC=0 || ACKD_RC=$?
if [ "$ACKD_RC" -eq 0 ] && grep -q "OK  ACK_EX == the derived set" <<<"$ACKD_OUT" \
   && ! grep -qE "^ +(MISSING|EXTRA) ACK_EX " <<<"$ACKD_OUT"; then
  ok "the real tree: ACK_EX equals the derived set exactly — 0 MISSING, 0 EXTRA ($(grep -o 'all [0-9]* derived rows' <<<"$ACKD_OUT"))"
else
  bad "the real tree's ACK_EX is not the derived set (exit $ACKD_RC): $(grep -m5 -E '^ +(MISSING|EXTRA) ACK_EX |CANNOT READ' <<<"$ACKD_OUT" | tr '\n' '⏎')"
fi
if [ -s "$ACKD_DER" ]; then
  ok "the precondition holds: the derived set was dumped ($(wc -l < "$ACKD_DER" | tr -d ' ') names) for the arms below"
else
  bad "the deriver dumped no derived set — every arm below would be vacuous"
fi

# CONTROL: the untouched harness through the --derived path is GREEN, so a red
# below is the mutation's and not the path's.
ACKD_C_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_HARNESS" --derived "$ACKD_DER" 2>&1)" && ACKD_C_RC=0 || ACKD_C_RC=$?
if [ "$ACKD_C_RC" -eq 0 ]; then
  ok "control: the untouched harness through --derived is GREEN"
else
  bad "control: the untouched harness through --derived is not green (exit $ACKD_C_RC): $(head -3 <<<"$ACKD_C_OUT" | tr '\n' '⏎')"
fi

# ARM 1 — PLANT an EXTRA. One name no .exclusions row carries, right after the
# `ACK_EX=(` line of a scratch copy.
ACKD_PLANT="Planted by §14g — no .exclusions row carries this name"
ACKD_PSRC="$TMP/ackd-harness-planted.sh"
ACKD_PLANT="$ACKD_PLANT" awk '{ print }
  !d && /^ACK_EX=\(/ { printf "        --expect-unrendered \"%s\"\n", ENVIRON["ACKD_PLANT"]; d = 1 }' \
  "$ACKD_HARNESS" > "$ACKD_PSRC"
if [ "$(wc -l < "$ACKD_PSRC" | tr -d ' ')" -eq $(( $(wc -l < "$ACKD_HARNESS" | tr -d ' ') + 1 )) ] \
   && grep -qF -e "--expect-unrendered \"$ACKD_PLANT\"" "$ACKD_PSRC"; then
  ok "the plant applies: the scratch copy is one ACK_EX line longer and carries the planted name"
else
  bad "the plant did not apply — ACK_EX=( moved, so the proof below is vacuous"
fi
ACKD_P_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_PSRC" --derived "$ACKD_DER" 2>&1)" && ACKD_P_RC=0 || ACKD_P_RC=$?
if [ "$ACKD_P_RC" -eq 1 ] && grep -qF "EXTRA ACK_EX  $ACKD_PLANT" <<<"$ACKD_P_OUT" \
   && grep -qE "^  $ACKD_PSRC:[0-9]+: +--expect-unrendered \"$ACKD_PLANT\"$" <<<"$ACKD_P_OUT" \
   && ! grep -q "MISSING ACK_EX " <<<"$ACKD_P_OUT"; then
  ok "an EXTRA ACK_EX name REDS (exit 1), NAMES it, and prints the exact FILE:LINE to delete — and nothing else moved"
else
  bad "the planted EXTRA did not red by name with its delete line (exit $ACKD_P_RC): $(grep -m5 -E 'ACK_EX|CANNOT READ|note:' <<<"$ACKD_P_OUT" | tr '\n' '⏎')"
fi

# ARM 2 — DELETE a needed one. The victim is the first standalone ACK_EX line
# (not the one carrying `ACK_EX=(`, not the one carrying the closing paren),
# and it must be in the derived set, or the deletion proves nothing.
ACKD_VICTIM="$(awk '/^ACK_EX=\(/{f=1; next}
  f && /^[[:space:]]+--expect-unrendered "[^"$]*"[[:space:]]*$/ {
    sub(/^[[:space:]]+--expect-unrendered "/, ""); sub(/"[[:space:]]*$/, ""); print; exit }' "$ACKD_HARNESS")"
if [ -n "$ACKD_VICTIM" ] && grep -qxF "$ACKD_VICTIM" "$ACKD_DER"; then
  ok "the deletion victim is a derived, acknowledged name: $ACKD_VICTIM"
else
  bad "no standalone ACK_EX line names a derived row (victim='$ACKD_VICTIM') — the deletion arm would be vacuous"
fi
ACKD_DSRC="$TMP/ackd-harness-deleted.sh"
ACKD_VICTIM="$ACKD_VICTIM" awk '!d && /--expect-unrendered/ && index($0, "\"" ENVIRON["ACKD_VICTIM"] "\"") { d = 1; next } { print }' \
  "$ACKD_HARNESS" > "$ACKD_DSRC"
ACKD_D_OUT="$(bash "$ACKD" --repo-root "$REPO_ROOT" --harness "$ACKD_DSRC" --derived "$ACKD_DER" 2>&1)" && ACKD_D_RC=0 || ACKD_D_RC=$?
if [ "$ACKD_D_RC" -eq 1 ] && grep -qF "MISSING ACK_EX  $ACKD_VICTIM" <<<"$ACKD_D_OUT" \
   && ! grep -q "EXTRA ACK_EX " <<<"$ACKD_D_OUT"; then
  ok "a needed ACK_EX name DELETED reds (exit 1) and NAMES it — and nothing else moved"
else
  bad "deleting $ACKD_VICTIM did not red by name (exit $ACKD_D_RC): $(grep -m5 -E 'ACK_EX|CANNOT READ' <<<"$ACKD_D_OUT" | tr '\n' '⏎')"
fi
