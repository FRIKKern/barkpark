# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-authority.sh — §26 of scripts/required-checks.test.sh:
# the inverse blocking-authority clause.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-authority.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-authority.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-authority.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 26. the INVERSE blocking-authority clause, planted as suite clauses ════

section "26. a workflow may not claim BLOCKING authority the committed spec DENIES — and may not be accused when it is telling the truth"

# WHAT THIS SECTION IS FOR (cgsiw-s4, clause group A). cgsiw-s1 shipped
# `blocking_authority_check` and recorded its disarm proof BY HAND, in a comment
# block at required-checks-verify.sh:1035-1057. A proof that lives in a comment
# re-earns itself never. This section is that proof, mechanized, so it runs on
# every CI invocation of this suite.
#
# THE TRAP, AND WHY NOTHING BELOW USES `--selftest`. `probe()` inside the
# verifier used to re-exec "$REPO_ROOT/scripts/required-checks-verify.sh" rather
# than the file it was launched from, so a fully disarmed COPY graded the
# COMMITTED script and printed SELFTEST OK at rc=0. cgsiw-s1 repaired that (it
# re-execs $SELF now), but a suite clause must not depend on the repair of the
# thing it is testing: every mutation below invokes the mutant DIRECTLY with
# --spec/--readback/--runs/--sha/--workflows, which is §8b(d)'s template and the
# only non-vacuous way to mutation-prove one clause.
#
# AND THE MUTANT LIVES INSIDE scripts/. required-checks-verify.sh resolves
# REPO_ROOT from its own dirname, so a copy under $TMP has $TMP for a repo: the
# workflow scan, the tracked-prose corpus and the committed spec all resolve to
# nothing, every probe exits 127 or refuses for a reason that is not the clause
# under test, and a widened flag list "fixing" that would be widening the wrong
# thing. §8b(d) writes the same trap down. So the mutant is written next to the
# original, and removed on the way out whatever happens.

RC26_MUT="$REPO_ROOT/scripts/.rc26-mutant-verify.$$.sh"
rc26_cleanup() { rm -f "$REPO_ROOT"/scripts/.rc26-mutant-verify.*.sh; }
# CHAIN the EXIT trap, never replace it. `trap cleanup EXIT` at :225 is what
# turns a crash into the 70 this file's exit-code table promises and what removes
# $TMP; a bare `trap rc26_cleanup EXIT` here would silently drop both, and the
# only symptom would be a suite that exits 0 out of a crash. Pinned rather than
# assumed: if the installed handler stops being `cleanup`, say so instead of
# overwriting whatever replaced it.
if [ "$(trap -p EXIT | sed -E "s/^trap -- '(.*)' EXIT$/\\1/")" = "cleanup" ]; then
  # CAPTURE $? AS THE FIRST COMMAND OF THE TRAP STRING. `trap 'rc26_cleanup;
  # cleanup' EXIT` — the shape that stood here — is chained correctly and is
  # STILL wrong, because `cleanup` reads the status with `$?` and by then `$?`
  # belongs to `rc26_cleanup`, whose `rm -f` always succeeds. Measured, not
  # theorised: with that string installed, `exit "$(rc_exit_code 1 0)"` on the
  # tally line left the process at 0, and `Required-check spec gate` was green
  # over `289 passed, 1 failed`. Chaining preserved the HANDLER and destroyed the
  # VERDICT. Same class as workflow-run-shell-check's arm-A clobber (a captured
  # status destroyed by an intervening command), reached by a different vector.
  # shellcheck disable=SC2154  # rc26_trap_rc IS assigned — by the first command
  # of this same trap string, which shellcheck does not read as code. Deliberately
  # NOT pre-initialised: if that assignment is ever deleted, `set -u` must kill the
  # trap loudly rather than let a defaulted 0 reinstate the swallowed exit code.
  trap 'rc26_trap_rc=$?; rc26_cleanup; cleanup "$rc26_trap_rc"' EXIT
  ok "§26 chains the EXIT trap onto \`cleanup\` and hands it the captured status (the mutant copy is removed AND the script's own exit code survives the chain)"
else
  bad "the EXIT trap is no longer plain \`cleanup\` ($(trap -p EXIT)) — §26 refuses to overwrite it; chain by hand"
fi

# ── (f) THE CHAIN PRESERVES A NON-ZERO EXIT — PROVED, NOT ASSERTED ───────────
# The clause above used to say "the 70-on-crash contract survives" and was
# believed for as long as it stood there, because nothing ran it. A pin on the
# SHAPE of a trap string cannot see a status the string throws away. So this
# clause EXECUTES the trap string that is actually installed, in a sub-bash
# carrying THIS FILE'S OWN `cleanup` body (extracted, never re-typed — a hand
# copy would drift and then prove nothing), and watches an `exit 1` come out the
# other side. The disarmed arm is the pre-fix string: it must come out 0, or the
# probe is not able to fail and this clause is decoration.
# `cleanup` is defined in the suite's ENTRY file (RC_ENTRY), not in this module.
RC26_CLEAN_BODY="$(awk '/^cleanup\(\) \{$/,/^\}$/' "$RC_ENTRY")"
RC26_TRAP_STR="$(trap -p EXIT | sed -E "s/^trap -- '(.*)' EXIT$/\1/")"
RC26_PROBE="$TMP/rc26-exit-probe.sh"
cat > "$RC26_PROBE" <<'RC26PROBE'
#!/usr/bin/env bash
set -uo pipefail
RC_TALLY_REACHED=0
rc26_cleanup() { rm -f "$TMP"/.rc26-probe.*.sh; }
RC26PROBE
# `cleanup` removes $TMP through scripts/lib/harness.sh's harness_cleanup, so the
# probe loads the same lib the suite does before it carries the body.
printf '. %q\nharness_tmpdir || exit 2\n' "$RC_DIR/lib/harness.sh" >> "$RC26_PROBE"
printf '%s\n' "$RC26_CLEAN_BODY" >> "$RC26_PROBE"
cat >> "$RC26_PROBE" <<'RC26PROBE'
trap "$1" EXIT
RC_TALLY_REACHED=1
exit 1
RC26PROBE
if ! grep -q 'RC_TALLY_REACHED' "$RC26_PROBE" || ! grep -q 'local rc=' "$RC26_PROBE"; then
  bad "§26(f) could not extract this file's \`cleanup\` body (the \`cleanup() {\`…\`}\` block moved) — the exit-code proof below would run against an empty function and pass vacuously"
else
  # `cmd; RC=$?` is WRONG here and cost a full 25-minute run to learn: this file
  # runs under `set -e`, the probe's whole job is to exit NON-ZERO, and a bare
  # failing simple command kills the suite before the assignment on the next
  # line — the run died right here with 263 of 290 assertions and no tally line.
  # `|| RC=$?` is the only form that both survives `set -e` and keeps the code.
  RC26_ARMED_RC=0
  bash "$RC26_PROBE" "$RC26_TRAP_STR" >/dev/null 2>&1 || RC26_ARMED_RC=$?
  RC26_DISARMED_RC=0
  bash "$RC26_PROBE" 'rc26_cleanup; cleanup' >/dev/null 2>&1 || RC26_DISARMED_RC=$?
  if [ "$RC26_ARMED_RC" -eq 1 ]; then
    ok "(f) the EXIT trap string §26 installs carries a non-zero exit THROUGH the chain (probe exited $RC26_ARMED_RC) — the tally line's \`exit \$(rc_exit_code …)\` reaches the caller"
  else
    bad "(f) the installed EXIT trap SWALLOWS the exit code: a probe carrying this file's own \`cleanup\` and the string \`$RC26_TRAP_STR\` turned \`exit 1\` into exit $RC26_ARMED_RC — every FAIL this suite prints is invisible to \`Required-check spec gate\`"
  fi
  if [ "$RC26_DISARMED_RC" -eq 0 ]; then
    ok "…and the pre-fix string \`rc26_cleanup; cleanup\` turns the SAME \`exit 1\` into exit $RC26_DISARMED_RC — the probe is mutation-proven able to fail, and that 0 is the defect this section shipped with"
  else
    bad "the pre-fix chain did not swallow the code (exit $RC26_DISARMED_RC) — clause (f) is vacuous: it would pass whatever string were installed"
  fi
fi

RC26_WF_DENY="$TMP/rc26-wf-deny"        # the violation
RC26_WF_HATCH="$TMP/rc26-wf-hatch"      # annotated with a real reason
RC26_WF_EMPTY="$TMP/rc26-wf-hatch-empty"
RC26_WF_LEAF="$TMP/rc26-wf-leaf"        # the S3-shaped false-red guard
mkdir -p "$RC26_WF_DENY" "$RC26_WF_HATCH" "$RC26_WF_EMPTY" "$RC26_WF_LEAF"

# Each fixture gets its OWN directory: the clause scans every *.yml/*.yaml in
# the one it is handed, so a shared directory would leak one specimen into
# another section's verdict.
cat > "$RC26_WF_DENY/widget.yml" <<'YML'
name: Widget
on: [pull_request]
jobs:
  widget:
    name: Widget gate (blocking)
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC26_WF_HATCH/widget.yml" <<'YML'
name: Widget
on: [pull_request]
jobs:
  # spec-authority: advisory-ok — planted by required-checks.test.sh §26 to
  # assert the hatch greens an overclaim that carries a reviewable reason.
  widget:
    name: Widget gate (blocking)
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC26_WF_EMPTY/widget.yml" <<'YML'
name: Widget
on: [pull_request]
jobs:
  # spec-authority: advisory-ok —
  widget:
    name: Widget gate (blocking)
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML

# THE FIXTURE SPEC AND ITS MIRROR. `Widget gate (blocking)` is in neither the
# committed `.checks` nor the transitive needs-closure of anything in it — the
# denied set is a COMPLEMENT, so it does not need a ledger row to be denied.
RC26_SPEC="$TMP/enforced.json"
RC26_WIDGET_SPEC="$TMP/rc26-widget-spec.json"
RC26_WIDGET_RB="$TMP/rc26-widget-rb.json"
RC26_WIDGET_RUNS="$TMP/rc26-widget-runs.json"
jq '.protection.required_status_checks.checks += [{"context":"Widget gate (blocking)","app_id":15368}]' \
  "$RC26_SPEC" > "$RC26_WIDGET_SPEC"
jq '.required_status_checks.contexts = ((.required_status_checks.contexts // []) + ["Widget gate (blocking)"])
    | .required_status_checks.checks += [{"context":"Widget gate (blocking)","app_id":15368}]' \
  "$TMP/rb.json" > "$RC26_WIDGET_RB"
jq '.check_runs += [{"name":"Widget gate (blocking)","conclusion":"success","started_at":"2026-07-28T01:00:00Z"}]' \
  "$TMP/runs.json" > "$RC26_WIDGET_RUNS"

rc26_run() { # <verify-script> <spec> <readback> <runs> <workflows-dir> -> sets RC26_OUT/RC26_RC
  RC26_OUT="$(bash "$1" --spec "$2" --readback "$3" --runs "$4" --sha probe --workflows "$5" 2>&1)" \
    && RC26_RC=0 || RC26_RC=$?
}

# (a) THE VIOLATION. A context in neither `.checks` nor its needs-closure,
#     claiming `(blocking)` in its rendered job name -> red, and red BY NAME:
#     a bare non-zero is satisfied by any of the dozen other refusals in the file.
rc26_run "$VERIFY" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_DENY"
if [ "$RC26_RC" -eq 1 ] && grep -q "claims BLOCKING authority the committed spec DENIES" <<<"$RC26_OUT" \
   && grep -qF "Widget gate (blocking)" <<<"$RC26_OUT"; then
  ok "a job claiming \`(blocking)\` for a context that is neither in the spec's \`.checks\` nor in its transitive needs-closure REDS by name (exit $RC26_RC)"
else
  bad "the blocking overclaim was not caught by name (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
fi

# (b) THE MIRROR, and the whole point of the complement: the SAME file greens the
#     moment that context IS required. A clause that stayed red here would be
#     pinning a string, not tracking the committed set. Read-back and rendered
#     names move with the spec so the other clauses stay honest.
rc26_run "$VERIFY" "$RC26_WIDGET_SPEC" "$RC26_WIDGET_RB" "$RC26_WIDGET_RUNS" "$RC26_WF_DENY"
if [ "$RC26_RC" -eq 0 ]; then
  ok "…and the IDENTICAL file GREENS once that context is in \`.checks\` — the clause reads the complement of the committed set, not a frozen string"
else
  bad "the mirror did not green (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
fi

# (c) THE ESCAPE HATCH, three ways. A reason greens; an EMPTY reason reds (a bare
#     token is a silencer, a reason is a decision somebody can review); and the
#     annotation on a context that IS required reds, because that is the lie
#     advisory_prose_check catches wearing a machine-readable hat.
rc26_run "$VERIFY" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_HATCH"
if [ "$RC26_RC" -eq 0 ]; then
  ok "the escape hatch WITH a reason greens the identical violation (\`# spec-authority: advisory-ok — <why>\`)"
else
  bad "the annotated overclaim did not green (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
fi
rc26_run "$VERIFY" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_EMPTY"
if [ "$RC26_RC" -eq 1 ] && grep -q "annotation carries no reason text" <<<"$RC26_OUT"; then
  ok "…the hatch with an EMPTY reason REDS by name — a bare token silences the guard without recording a decision"
else
  bad "the reasonless hatch did not red by name (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
fi
rc26_run "$VERIFY" "$RC26_WIDGET_SPEC" "$RC26_WIDGET_RB" "$RC26_WIDGET_RUNS" "$RC26_WF_HATCH"
if [ "$RC26_RC" -eq 1 ] && grep -q "annotation sits on a context the committed spec REQUIRES" <<<"$RC26_OUT"; then
  ok "…and the SAME annotation on a context the spec REQUIRES REDS — the hatch is checked in both directions, so it cannot be used to under-claim"
else
  bad "the hatch lying in the other direction was not caught (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
fi

# (d) THE FALSE-RED GUARD, and it is the clause most likely to be lost in a
#     later edit. A leaf job INSIDE the needs-closure of a required aggregator
#     genuinely does block the merge, through the aggregator — so `(blocking)`
#     on its name is TRUE and must not be accused. This is the S3 shape: the
#     closure half is what keeps the complement honest in the other direction.
#     Membership is by file+job id, so the leaf never renders a required name.
RC26_AGG="$(jq -r '.protection.required_status_checks.checks[0].context' "$RC26_SPEC")"
{ printf 'name: Aggregated\n'
  printf '"on": [pull_request]\n'
  printf 'jobs:\n'
  printf '  leaf:\n'
  printf '    name: Leaf unit tests (blocking)\n'
  printf '    runs-on: ubuntu-latest\n'
  printf '    steps:\n'
  printf "      - run: 'true'\n"
  printf '  agg:\n'
  printf '    name: %s\n' "$RC26_AGG"
  printf '    needs: [leaf]\n'
  printf '    runs-on: ubuntu-latest\n'
  printf '    steps:\n'
  printf "      - run: 'true'\n"
} > "$RC26_WF_LEAF/aggregated.yml"
rc26_run "$VERIFY" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_LEAF"
if [ "$RC26_RC" -eq 0 ]; then
  ok "an S3-shaped leaf inside \`$RC26_AGG\`'s needs-closure may say \`(blocking)\` — it is telling the truth, and the clause does NOT red on it (the false-red guard)"
else
  bad "the clause accused a leaf that genuinely blocks through \`$RC26_AGG\` (exit $RC26_RC) — it has become a word filter: $(grep -m3 FAIL <<<"$RC26_OUT")"
fi
# …and the same fixture proves the leaf is really INSIDE the closure rather than
# merely unexamined: drop the `needs:` edge and the identical leaf must be
# accused. Without this, (d) passes on a clause that scans nothing at all.
sed '/^    needs: \[leaf\]$/d' "$RC26_WF_LEAF/aggregated.yml" > "$RC26_WF_LEAF/../rc26-noneeds.yml"
mkdir -p "$TMP/rc26-wf-noneeds" && mv "$RC26_WF_LEAF/../rc26-noneeds.yml" "$TMP/rc26-wf-noneeds/aggregated.yml"
if [ "$(grep -c 'needs: \[leaf\]' "$TMP/rc26-wf-noneeds/aggregated.yml" || true)" -eq 0 ] \
   && ! diff -q "$RC26_WF_LEAF/aggregated.yml" "$TMP/rc26-wf-noneeds/aggregated.yml" >/dev/null; then
  ok "the closure mutation applies: a copy of the fixture drops the \`needs:\` edge (non-empty diff, anchor gone)"
  rc26_run "$VERIFY" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$TMP/rc26-wf-noneeds"
  if [ "$RC26_RC" -eq 1 ] && grep -qF "Leaf unit tests (blocking)" <<<"$RC26_OUT"; then
    ok "…and WITHOUT the edge the identical leaf IS accused — (d) greens because the leaf is in the closure, not because the clause is asleep"
  else
    bad "the un-needed leaf was not accused (exit $RC26_RC) — clause (d) above is vacuous: $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi
else
  bad "the closure mutation did not apply — the \`needs:\` line moved, so clause (d) is unproven"
fi

# (e) THE DISARM. Neuter the clause's STRUCTURAL EVIDENCE — the name token — in
#     a copy inside scripts/, and (a)'s exact fixture must sail through green.
#     Without this, (a) passes on any refusal the file happens to raise.
rm -f "$RC26_MUT"
sed -E "s%^BLOCKING_NAME_TOKEN=.*%BLOCKING_NAME_TOKEN='@@RC26_NEUTERED@@' # NAME TOKEN NEUTERED%" \
  "$VERIFY" > "$RC26_MUT"
RC26_MUTN="$(grep -c 'NAME TOKEN NEUTERED' "$RC26_MUT" || true)"
if [ "$RC26_MUTN" -ne 1 ]; then
  bad "the blocking-evidence mutation applied $RC26_MUTN times, not exactly 1 — BLOCKING_NAME_TOKEN moved, so the proof below is vacuous"
elif diff -q "$VERIFY" "$RC26_MUT" >/dev/null 2>&1; then
  bad "the mutant is byte-identical to the committed verifier — nothing was disarmed, so the proof below is vacuous"
else
  ok "the mutation applies: a copy INSIDE scripts/ (so its REPO_ROOT is this repo, never \$TMP) has BLOCKING_NAME_TOKEN neutered, and the diff is non-empty"
  rc26_run "$RC26_MUT" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_DENY"
  if [ "$RC26_RC" -eq 0 ] && ! grep -q "claims BLOCKING authority" <<<"$RC26_OUT"; then
    ok "…and WITHOUT it the SAME violation fixture exits 0 in silence — the clause is mutation-proven able to lose (armed rc=1, disarmed rc=0)"
  else
    bad "the disarmed copy still refused (exit $RC26_RC) — clause (a) may be reding for an unrelated reason: $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi
fi

# ── (g) THE HEADER WINDOW REACHES PROSE WRITTEN UNDER `name:` ────────────────
# THE DEFECT THIS EXISTS FOR. The file-header arm of this clause used to close
# its window on the first non-blank non-comment line. Every workflow in this
# repo opens with `name: <workflow>`, so the window shut on line 1 and the block
# a human calls the file header — the one starting on line 3 — was never read.
# BLOCKING_HEADER_UNRESOLVED_BASELINE sat at 0 and the 0 was VACUOUS: 63 of 79
# workflows contributed an empty header string, and connectors.yml's header
# claimed merge authority the spec denies for a month under a comment that
# excused it by citing a baseline it was never counted against.
#
# THE BASELINE IS THE REASON THESE ARMS USE A MUTANT. A fixture directory
# contributes ONE header hit, and one is not greater than the committed
# baseline, so the committed script is green on the violation fixture by
# arithmetic rather than by judgement. Forcing the constant to 0 in a copy is a
# FIXTURE PARAMETER, not a disarm — the disarm is arm (g2), which restores the
# OLD window and must let the same fixture through.
RC26_WF_HDR="$TMP/rc26-wf-hdr"          # header prose under `name:`
RC26_WF_HDRQ="$TMP/rc26-wf-hdr-quiet"   # same shape, no authority claim
RC26_WF_HDR1="$TMP/rc26-wf-hdr-first"   # header prose ABOVE `name:` (old form)
mkdir -p "$RC26_WF_HDR" "$RC26_WF_HDRQ" "$RC26_WF_HDR1"
cat > "$RC26_WF_HDR/widget.yml" <<'YML'
name: Widget

# This job BLOCKING the merge is a claim the committed spec denies, planted by
# required-checks.test.sh §26(g) under the `name:` key on purpose.

on: [pull_request]
jobs:
  widget:
    name: Widget build
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC26_WF_HDRQ/widget.yml" <<'YML'
name: Widget

# A header that discusses nothing about authority at all, planted by
# required-checks.test.sh §26(g) as the control: the widened window must not
# invent a hit out of ordinary preamble prose.

on: [pull_request]
jobs:
  widget:
    name: Widget build
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML
cat > "$RC26_WF_HDR1/widget.yml" <<'YML'
# This job BLOCKING the merge is a claim the committed spec denies, planted by
# required-checks.test.sh §26(g) ABOVE the `name:` key — the one shape the old
# window could already read, kept so the widening is proved additive.
name: Widget
on: [pull_request]
jobs:
  widget:
    name: Widget build
    runs-on: ubuntu-latest
    steps:
      - run: 'true'
YML

RC26_HDR_MUT="$REPO_ROOT/scripts/.rc26-mutant-verify.$$.hdr.sh"
RC26_HDR_OLD="$REPO_ROOT/scripts/.rc26-mutant-verify.$$.hdrold.sh"
sed -E "s%^BLOCKING_HEADER_UNRESOLVED_BASELINE=.*%BLOCKING_HEADER_UNRESOLVED_BASELINE=0 # HEADER BASELINE ZEROED%" \
  "$VERIFY" > "$RC26_HDR_MUT"
# The marker rides INSIDE the awk condition as a tautology, never as a trailing
# `#` comment: awk would read the comment to end of line and swallow the `{ … }`
# body, so the mutant would die of a syntax error that looks nothing like the
# clause under test.
sed -E 's%\(line ~ /\^"\?on"\?:\|\^jobs:/\)%(line !~ /^[ \\t]*$/ \&\& "OLD NARROW HEADER WINDOW" != "")%' \
  "$RC26_HDR_MUT" > "$RC26_HDR_OLD"
RC26_HDRN="$(grep -c 'HEADER BASELINE ZEROED' "$RC26_HDR_MUT" || true)"
RC26_OLDN="$(grep -c 'OLD NARROW HEADER WINDOW' "$RC26_HDR_OLD" || true)"
if [ "$RC26_HDRN" -ne 1 ]; then
  bad "§26(g) could not zero BLOCKING_HEADER_UNRESOLVED_BASELINE (applied $RC26_HDRN times, not 1) — the constant moved and every arm below is vacuous"
elif [ "$RC26_OLDN" -ne 1 ]; then
  bad "§26(g) could not restore the OLD header window (applied $RC26_OLDN times, not 1) — the terminator moved, so the widening has no disarm and (g1) proves nothing"
else
  ok "§26(g) mutants build: one copy with the header baseline at 0 (a fixture parameter), one that ALSO restores the pre-widening window (the disarm)"

  # (g1) ARMED. Header prose under `name:` is read, and reds BY NAME.
  rc26_run "$RC26_HDR_MUT" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_HDR"
  if [ "$RC26_RC" -eq 1 ] && grep -q "file-header blocking prose rose above the committed baseline" <<<"$RC26_OUT"; then
    ok "(g1) a file header written UNDER the \`name:\` key that claims authority the spec denies reds by name (exit $RC26_RC)"
  else
    bad "(g1) the under-\`name:\` header claim was not caught (exit $RC26_RC): $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi

  # (g2) THE DISARM — the REVERT arm. Same fixture, pre-widening window: silent.
  rc26_run "$RC26_HDR_OLD" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_HDR"
  if [ "$RC26_RC" -eq 0 ] && ! grep -q "file-header blocking prose" <<<"$RC26_OUT"; then
    ok "(g2) …and with the OLD window restored the SAME fixture exits 0 in silence — the widening is mutation-proven to be what catches it, and that 0 is the blind spot this shipped with"
  else
    bad "(g2) the pre-widening copy still refused (exit $RC26_RC) — (g1) may be reding for an unrelated reason, so the widening is unproven: $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi

  # (g3) THE CONTROL that must stay quiet: a preamble with no authority claim.
  rc26_run "$RC26_HDR_MUT" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_HDRQ"
  if [ "$RC26_RC" -eq 0 ]; then
    ok "(g3) a header carrying ordinary preamble prose and no authority claim stays SILENT at baseline 0 — the widened window reads more text without inventing hits"
  else
    bad "(g3) the widened window red on a header that claims nothing (exit $RC26_RC) — it is matching prose, not claims: $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi

  # (g4) THE CAPABILITY THAT ALREADY EXISTED, asserted so the widening is proved
  #      ADDITIVE: a header ABOVE `name:` was readable before and still is.
  rc26_run "$RC26_HDR_MUT" "$RC26_SPEC" "$TMP/rb.json" "$TMP/runs.json" "$RC26_WF_HDR1"
  if [ "$RC26_RC" -eq 1 ] && grep -q "file-header blocking prose rose above the committed baseline" <<<"$RC26_OUT"; then
    ok "(g4) a header written ABOVE \`name:\` — the only shape the old window could read — is still caught, so the widening added a shape rather than trading one for another"
  else
    bad "(g4) the widened window LOST the above-\`name:\` shape (exit $RC26_RC) — the change is a trade, not an addition: $(grep -m2 FAIL <<<"$RC26_OUT")"
  fi
fi
rc26_cleanup
