# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-merge-truth.sh — §22, §23 of scripts/required-checks.test.sh:
# the merge-truth prose clause and --ci on enforced=false.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-merge-truth.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-merge-truth.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-merge-truth.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "22. the merge-truth prose clause reads the WHOLE TRACKED corpus, and tells an assertion apart from a record of one"

# THE BLIND SPOT THIS SECTION PINS (cch-w34). `advisory_prose_check` scans
# `find "$WORKFLOWS_DIR" -maxdepth 1` — .github/workflows, one level. Every
# charter under `.claude/workflows/`, every page under `docs/`, every README is
# outside it, and those are what an agent is handed BY NAME, in full, before it
# has run a single `gh api`. The founding defect (cch-w32-s4) was a workflow
# comment calling `Console gate` advisory while it was required; the SAME
# sentence re-copied into a charter was invisible to every clause in the file.
#
# The widening is only half of it, and the smaller half. Pointed at narrative
# prose unchanged, the workflow clause's PROXIMITY reading is 94% noise — so the
# corpus widens and the lens tightens with it, to ATTRIBUTION: the span stops at
# the clause, the disclaimer must be predicated of the context by a copula, and
# a dated record / a quotation / a fenced transcript are fenced rather than
# asserted. This section is that discrimination, one context per case so all
# four are observable in ONE run (the scanner reports the first hit per context,
# so four cases sharing a name would hide three of themselves).

RC22_ROOT="$TMP/mt-prose"
mkdir -p "$RC22_ROOT/nested/deeper"
RC22_DOC="$RC22_ROOT/nested/deeper/bp-fixture-charter.md"
# TWO DIRECTORIES DEEP AND NAMED .md — the two properties the depth-1 workflow
# glob is structurally blind to. The filler paragraphs are load-bearing: the
# record fence reads 160 characters to the LEFT of a name, so without them one
# row's marker would classify the next row.
cat > "$RC22_DOC" <<'MD'
# Fixture corpus

- **D1 — the assertion.** Land on green. `Console gate` is ADVISORY today, so a
  red one does not stop the merge button; treat it as blocking anyway.

Filler paragraph, holding nothing for any rule here to bite on, long enough to
push the row above out of the window that the row below reads behind itself.

- **D2 — a quotation, which must stay green.** The seal printed *"`Cloud gate`
  is NOT a required status check on main"* under the spec of the day.

Filler paragraph, holding nothing for any rule here to bite on, long enough to
push the row above out of the window that the row below reads behind itself.

- **D3 — a dated record, which must stay green.** At the time this wave was
  written `Elixir gate` was advisory; it is required now.

Filler paragraph, holding nothing for any rule here to bite on, long enough to
push the row above out of the window that the row below reads behind itself.

- **D4 — proximity, not attribution, which must stay green.** The required set
  is `PR references an active task` and three others (branch-protection API) —
  doc-gates hosts the shell check but is NOT required.
MD

# Writes to a FILE and returns verify's exit code, rather than printing the
# output and setting a global: `X="$(fn)"` runs fn in a SUBSHELL, so a global
# assigned inside it never reaches the caller — under `set -u` the caller then
# dies on an unbound variable instead of grading anything.
RC22_OUT="$TMP/rc22-out.txt"
rc22_run() { # <prose-root> [extra args…]  -> writes $RC22_OUT, returns verify's rc
  local root="$1"; shift
  bash "$VERIFY" --spec "$SPEC" --readback "$TMP/rb.json" --runs "$TMP/runs.json" \
    --sha probe --prose "$root" "$@" > "$RC22_OUT" 2>&1
}

# (a) THE DEFECT. A charter the workflow glob cannot reach, calling a REQUIRED
#     context advisory, must red — and red by NAME. A bare non-zero would be
#     satisfied by a missing fixture or any other refusal in the file.
rc22_run "$RC22_ROOT" && RC22_RC=0 || RC22_RC=$?
RC22_A="$(cat "$RC22_OUT")"
# The path is printed absolute here: `rel` strips REPO_ROOT, and under --prose
# the fixture lives in $TMP instead. The assertion still names the file and the
# context, which is what "red by name" means.
if [ "$RC22_RC" -ne 0 ] \
   && grep -q 'UNPINNED .*nested/deeper/bp-fixture-charter.md' <<<"$RC22_A" \
   && grep -q 'claims "Console gate" is not blocking' <<<"$RC22_A"; then
  ok "a charter TWO directories deep, named .md, calling a required context advisory REDS by name (exit $RC22_RC) — the corpus the depth-1 workflow glob cannot reach"
else
  bad "the outside-workflows claim was not caught by name (exit $RC22_RC): $(grep -m2 -e FAIL -e UNPINNED <<<"$RC22_A")"
fi

# (b) …AND EVERYTHING ELSE IN THE SAME FILE STAYS GREEN, counted rather than
#     merely absent. Delete ONLY D1. If the quotation, the dated record or the
#     proximity row red, the widening is the 94%-noise clause that gets switched
#     off in a wave — and a green that never SAW them would prove nothing, so
#     the fence tallies are read off the pass line.
sed '/D1 — the assertion/,+1d' "$RC22_DOC" > "$RC22_DOC.x" && mv "$RC22_DOC.x" "$RC22_DOC"
rc22_run "$RC22_ROOT" && RC22_RC=0 || RC22_RC=$?
RC22_B="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 0 ] \
   && grep -q '1 dated record(s), 1 quotation(s)' <<<"$RC22_B"; then
  ok "…and with ONLY the assertion removed the file is GREEN with the quotation and the dated record COUNTED as fenced — seen and told apart, not merely absent"
else
  bad "the audit-trail half did not survive the widening (exit $RC22_RC): $(grep -e 'ok  *no tracked prose' -e UNPINNED <<<"$RC22_B" | head -2)"
fi

# (c) PROXIMITY NEVER FIRED AT ALL, which the tallies in (b) cannot show on
#     their own: `PR references an active task` sits one clause from `is NOT
#     required`, and rule 1 stops the attributed span at the `)` before it. On
#     its own, with no record and no quotation anywhere in the corpus, both
#     fence counters must read ZERO — a green reached by fencing would not.
RC22_PROX="$TMP/mt-prose-prox"
mkdir -p "$RC22_PROX"
cat > "$RC22_PROX/roster.md" <<'MD'
The required set is `PR references an active task` and three others
(branch-protection API) — doc-gates hosts the shell check but is NOT required.
MD
rc22_run "$RC22_PROX" && RC22_RC=0 || RC22_RC=$?
RC22_C="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 0 ] && grep -q '0 dated record(s), 0 quotation(s)' <<<"$RC22_C"; then
  ok "…and the proximity sentence is green with BOTH fences at zero — rule 1 stopped the span, so nothing was fenced away to get there"
else
  bad "the proximity sentence was not handled by attribution (exit $RC22_RC): $(grep -e 'ok  *no tracked prose' -e UNPINNED <<<"$RC22_C" | head -2)"
fi

# (d) THE TRANSCRIPT FENCE. The wave ledgers paste planted probe fixtures and
#     shell sessions verbatim inside ``` blocks — a fixture written to make THIS
#     suite red is not a sentence telling an agent anything. The identical
#     sentence from (a), inside a fence, must go green with the fence counted.
RC22_FENCE="$TMP/mt-prose-fence"
mkdir -p "$RC22_FENCE"
{ printf '%s\n' 'Transcript of the probe that was planted in wave 32:'
  printf '%s\n' '```'
  printf '%s\n' '# PROBE: `Console gate` is ADVISORY today and does not block a merge.'
  printf '%s\n' '```'
} > "$RC22_FENCE/ledger.md"
rc22_run "$RC22_FENCE" && RC22_RC=0 || RC22_RC=$?
RC22_D="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 0 ] && grep -qE '[1-9][0-9]* code-fence line\(s\) fenced' <<<"$RC22_D"; then
  ok "…and the SAME sentence inside a \`\`\` block is green with the code-fence lines COUNTED — a pasted transcript is evidence about a claim, not the claim"
else
  bad "the transcript fence did not hold or did not report its size (exit $RC22_RC): $(grep -e 'ok  *no tracked prose' -e UNPINNED <<<"$RC22_D" | head -2)"
fi

# (e) THE CENSUS IS THE WHOLE TRACKED CORPUS, and the count is checked against
#     `git ls-files` rather than trusted. This is the criterion the row states in
#     as many words ("any TRACKED text file"), and it is the one a root list
#     silently fails: `.claude/workflows docs CLAUDE.md` reached 217 files and
#     read as a green. A directory allowlist is the same shape as the depth-1
#     glob this clause exists to delete.
RC22_TRACKED="$(cd "$REPO_ROOT" && git ls-files -- '*.md' '*.markdown' '*.txt' \
  | while IFS= read -r f; do [ -f "$f" ] && printf 'x\n'; done | grep -c .)"
RC22_E="$(bash "$VERIFY" --spec "$SPEC" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe 2>&1)" \
  && RC22_E_RC=0 || RC22_E_RC=$?
RC22_SCANNED="$(sed -n 's/.*(\([0-9]*\) tracked file(s) scanned outside .github\/workflows.*/\1/p' <<<"$RC22_E")"
if [ "$RC22_E_RC" -eq 0 ] && [ -n "$RC22_SCANNED" ] && [ "$RC22_SCANNED" = "$RC22_TRACKED" ]; then
  ok "the committed corpus scans all $RC22_TRACKED tracked *.md/*.markdown/*.txt — the census is \`git ls-files\`, not a directory allowlist, and the run is green"
else
  bad "the committed-corpus scan did not cover the tracked census (exit $RC22_E_RC, scanned '${RC22_SCANNED:-none}' of $RC22_TRACKED): $(grep -m2 -e FAIL -e UNPINNED <<<"$RC22_E")"
fi

# (f) THE PIN CANNOT ROT INTO AN EXEMPTION. A census is a SET EQUALITY, never a
#     count: a pin whose sentence has been fixed must be reported STALE, so the
#     commit that fixes a claim has to drop its pin in the same breath. Append a
#     pin that matches nothing and the clause must say so.
#
#     The mutant is SOURCED with `$0` set to the real script, because REPO_ROOT
#     is derived from `$0` and the committed-corpus arm runs `git ls-files` in
#     it — a copy in $TMP would scan a directory that is not a checkout and red
#     for a reason that has nothing to do with the pin.
RC22_PINMUT="$TMP/verify-stale-pin.sh"
perl -pe 's{^(PROSE_CLAIM_PINS=\x27.*)\x27$}{$1\ndocs/this-file-does-not-exist.md|Console gate|` is advisory in a file nobody has\x27}' \
  "$VERIFY" > "$RC22_PINMUT"
if ! grep -q 'this-file-does-not-exist' "$RC22_PINMUT"; then
  bad "the stale-pin mutation did not apply — PROSE_CLAIM_PINS is no longer a single-quoted assignment, so the proof below would be vacuous"
else
  ok "the mutation applies: a second pin, matching nothing in the committed corpus, is appended to a copy of verify"
  RC22_F="$(bash -c 'M="$1"; shift; . "$M"' "$VERIFY" "$RC22_PINMUT" \
    --spec "$SPEC" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe 2>&1)" \
    && RC22_F_RC=0 || RC22_F_RC=$?
  if [ "$RC22_F_RC" -ne 0 ] && grep -q 'STALE  the pin "docs/this-file-does-not-exist.md' <<<"$RC22_F"; then
    ok "…and a pin matching nothing REDS as STALE — fixing a claim must drop its pin in the same commit, so a pin cannot outlive the sentence it excuses"
  else
    bad "a pin that matches nothing passed in silence (exit $RC22_F_RC) — the pin list is an exemption list: $(grep -m2 -e FAIL -e STALE <<<"$RC22_F")"
  fi
fi

# (g) MUTATION PROOF. Remove the clause's CALL from a copy and (a)'s exact
#     fixture must sail through green again. Without this, (a) passes on any
#     refusal the file happens to raise for another reason, and the BEFORE half
#     of this slice's claim is unproven. `--workflows` explicitly for the reason
#     §8b(d) already wrote down: the mutant's own REPO_ROOT is $TMP.
RC22_NOCLAUSE="$TMP/verify-no-merge-truth.sh"
sed -E 's%^( *)merge_truth_prose_check \|\| (rc=1|return 1)%\1: # MERGE-TRUTH CLAUSE REMOVED%' "$VERIFY" > "$RC22_NOCLAUSE"
RC22_MUTN="$(grep -c 'MERGE-TRUTH CLAUSE REMOVED' "$RC22_NOCLAUSE" || true)"
if [ "$RC22_MUTN" -ne 3 ]; then
  bad "the merge-truth mutation applied $RC22_MUTN times, not 3 (run_full's two arms and run_ci) — the call moved, so the proof below is vacuous"
else
  ok "the mutation applies: the merge-truth call is removed from all 3 of its call sites in a copy of verify"
  # Restore D1 — (b) deleted it in place.
  sed '1a\
- **D1 — the assertion.** `Console gate` is ADVISORY today, so a red one does not stop the merge button.' \
    "$RC22_DOC" > "$RC22_DOC.x" && mv "$RC22_DOC.x" "$RC22_DOC"
  RC22_G="$(bash "$RC22_NOCLAUSE" --spec "$SPEC" --readback "$TMP/rb.json" --runs "$TMP/runs.json" \
    --sha probe --prose "$RC22_ROOT" --workflows "$REPO_ROOT/.github/workflows" 2>&1)" \
    && RC22_G_RC=0 || RC22_G_RC=$?
  if [ "$RC22_G_RC" -eq 0 ]; then
    ok "…and WITHOUT it the SAME charter sails through green — the blind spot, reproduced on demand"
  else
    bad "the unguarded verify did not reproduce the blindness (exit $RC22_G_RC) — clause (a) may be reding for an unrelated reason: $(grep -m2 FAIL <<<"$RC22_G")"
  fi
fi

# (h) THE CLAUSE'S OWN VACUOUS EXIT (cchi-w39). Everything above proves the
#     clause reds on the right sentence. This proves what it does when its
#     PRE-FILTER hands the attribution scanner NOTHING: `candidates` empty means
#     the awk never runs, and until this slice the clause returned 0 there with
#     a printed count as its only disclosure — and a count printed is not a
#     refusal. It cannot red unconditionally (--selftest's neutral corpus is
#     built to name no required context, so ~27 probes reach that state
#     legitimately), so the shape is wave 39's: state the absence always,
#     REFUSE under a flag a caller who is standing on the clause must pass.
RC22_NOCAND="$TMP/mt-prose-nocand"
mkdir -p "$RC22_NOCAND"
cat > "$RC22_NOCAND/silent.md" <<'MD'
A corpus that names no required status check at all. Every rule in the
merge-truth clause is anchored on an occurrence of a required context NAME, so
the pre-filter selects nothing here and the attribution scanner is handed no
file whatsoever.
MD

# (h1) THE PRECONDITION, asserted rather than assumed: this corpus really does
#      reach zero candidates. A green read off a corpus that quietly DID have a
#      candidate would make every arm below a statement about the wrong state.
rc22_run "$RC22_NOCAND" && RC22_RC=0 || RC22_RC=$?
RC22_H1="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 0 ] && grep -q '0 naming a required context' <<<"$RC22_H1"; then
  ok "the zero-candidate corpus reaches the state this arm is about — 0 of the scanned file(s) name any required context, and the run is green"
else
  bad "the zero-candidate fixture did not reach zero candidates (exit $RC22_RC) — every arm of (h) would be a statement about the wrong state: $(grep -m2 -e 'ok  *no tracked prose' -e FAIL <<<"$RC22_H1")"
fi

# (h2) …AND THE GREEN SAYS SO. The absence is STATED on stdout, unconditionally,
#      so there is a line to quote — and so that quoting it under an
#      authorization is visibly the wrong thing to paste.
if grep -q '^NO COVERAGE: the merge-truth pre-filter selected 0 of' <<<"$RC22_H1"; then
  ok "…and that green PRINTS NO COVERAGE naming what was not examined — the scanner was handed no file, and the run says so instead of reporting a clean corpus"
else
  bad "the zero-candidate green disclosed nothing — a clause that examined nothing read as one that found nothing: $(grep -m2 -e 'ok  *no tracked prose' -e 'NO COVERAGE' <<<"$RC22_H1")"
fi

# (h3) THE REFUSAL. The same corpus, under the flag, is exit 1 through the
#      file's own `fail()` — not a new word and not a new code.
rc22_run "$RC22_NOCAND" --require-prose-candidates && RC22_RC=0 || RC22_RC=$?
RC22_H3="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 1 ] && grep -q '^FAIL: the merge-truth pre-filter selected 0 of' <<<"$RC22_H3"; then
  ok "…and under --require-prose-candidates the SAME corpus is FAIL/exit 1 through the existing fail() — a caller standing on this clause cannot be handed a green it never measured"
else
  bad "--require-prose-candidates did not refuse the zero-candidate corpus (exit $RC22_RC): $(grep -m2 -e FAIL -e 'NO COVERAGE' <<<"$RC22_H3")"
fi

# (h4) THE FLAG IS NOT A BLANKET RED, which (h3) alone cannot show: a refusal
#      that fires on every corpus would satisfy (h3) and mean nothing. The
#      proximity corpus from (c) NAMES a required context, so the scanner is
#      handed a file — and the same flag must stay green and print no
#      NO COVERAGE line.
rc22_run "$RC22_PROX" --require-prose-candidates && RC22_RC=0 || RC22_RC=$?
RC22_H4="$(cat "$RC22_OUT")"
if [ "$RC22_RC" -eq 0 ] && ! grep -q 'NO COVERAGE' <<<"$RC22_H4"; then
  ok "…while a corpus that DOES name a required context is green under the same flag with no NO COVERAGE line — the refusal is keyed on what was scanned, not on the flag"
else
  bad "--require-prose-candidates reds (or disclaims) a corpus it actually scanned (exit $RC22_RC) — the flag is a blanket refusal, which proves nothing in (h3): $(grep -m2 -e FAIL -e 'NO COVERAGE' <<<"$RC22_H4")"
fi

# (h5) MUTATION CONTROL. Delete the refusal from a copy and (h3) must go GREEN
#      again. Without this, (h3) passes on any refusal the file happens to raise
#      for another reason and the clause is unproven.
RC22_NOREF="$TMP/verify-no-prose-cand-refusal.sh"
sed -E 's%^( *)if \[ "\$REQUIRE_PROSE_CANDIDATES" -eq 1 \]; then%\1if false; then # ZERO-CANDIDATE REFUSAL DISARMED%' \
  "$VERIFY" > "$RC22_NOREF"
RC22_H5N="$(grep -c 'ZERO-CANDIDATE REFUSAL DISARMED' "$RC22_NOREF" || true)"
if [ "$RC22_H5N" -ne 1 ]; then
  bad "the zero-candidate mutation applied $RC22_H5N times, not 1 — the refusal's guard moved, so (h3) proves nothing"
else
  ok "the mutation applies: the zero-candidate refusal is disarmed in a copy of verify"
  RC22_H5="$(bash "$RC22_NOREF" --spec "$SPEC" --readback "$TMP/rb.json" --runs "$TMP/runs.json" \
    --sha probe --prose "$RC22_NOCAND" --workflows "$REPO_ROOT/.github/workflows" \
    --require-prose-candidates 2>&1)" && RC22_H5_RC=0 || RC22_H5_RC=$?
  if [ "$RC22_H5_RC" -eq 0 ]; then
    ok "…and with it disarmed the SAME flagged run sails through green — (h3)'s red is this clause's, and the vacuous exit is reproduced on demand"
  else
    bad "the disarmed verify did not reproduce the vacuous green (exit $RC22_H5_RC) — (h3) may be reding for an unrelated reason: $(grep -m2 FAIL <<<"$RC22_H5")"
  fi
fi

section "23. --ci reads live protection on enforced=false too — the arm every PR runs"

# THE DEFECT THIS SECTION PINS (cchi-w51). §8b closed this hole in `run_full`
# and deliberately stopped there: `--ci` is what `required-checks-drift.yml`
# runs on every PR, so flipping its polarity is a merge-path change that
# deserved its own review. Until this commit `run_ci`'s enforced=false branch
# printed four sentences arguing that enforced=false is a committed, reviewable
# state — and never read the live branch. The prose was not wrong; it was
# answering a question nobody asked. Reviewable is not the same as TRUE, and the
# one direction a spec-reader can never see is SPEC SAYS THE GATE IS OFF WHILE
# THE GATE IS ON.
#
# The three read-back fixtures are §8b's, deliberately: protected, GitHub's OWN
# 404 body, and a path that does not exist. A false red here blocks the repo.

RC23_UNAPPLIED="$TMP/rc23-unapplied.json"
jq '.enforced = false' "$SPEC" > "$RC23_UNAPPLIED"
RC23_UNPROTECTED="$TMP/rc23-rb-unprotected.json"
printf '%s\n' '{"message":"Branch not protected","documentation_url":"https://docs.github.com/rest/branches/branch-protection"}' > "$RC23_UNPROTECTED"

# (a) THE DRIFT DIRECTION, through --ci this time.
RC23_OUT="$(bash "$VERIFY" --ci --spec "$RC23_UNAPPLIED" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe 2>&1)" && RC23_RC=0 || RC23_RC=$?
RC23_MISSING=""
while IFS= read -r c; do
  grep -qF "$c" <<<"$RC23_OUT" || RC23_MISSING="$RC23_MISSING $c"
done < <(SPEC_CONTEXTS)
if [ "$RC23_RC" -ne 0 ] && grep -q "IS PROTECTED right now" <<<"$RC23_OUT" && [ -z "$RC23_MISSING" ]; then
  ok "--ci on an enforced=false spec against a PROTECTED branch REDS (exit $RC23_RC) and names all $(SPEC_CONTEXTS | grep -c .) live context(s)"
else
  bad "the --ci enforced=false/protected drift was not caught as a named red (exit $RC23_RC, unnamed:${RC23_MISSING:- none}): $(grep -m2 FAIL <<<"$RC23_OUT")"
fi
# …and the four lines it used to print instead must be gone. A red that also
# says "committed, reviewable state" is read as OK by whoever skims it.
if grep -q "COMMITTED, reviewable state" <<<"$RC23_OUT"; then
  bad "the --ci drift red still printed the reviewable-state prose — a red that also reassures is read as a green"
else
  ok "…and the run does NOT print the \`COMMITTED, reviewable state\` prose it used to exit 0 on"
fi

# (b) THE LEGITIMATE CASE. Without this the fix is indistinguishable from
#     "always red here", which is how a guard on the merge path gets disabled.
#     Anchored on the live probe's OWN agreement line, not on the exit code:
#     `--ci` never prints run_full's "genuinely unprotected" summary, and a bare
#     exit 0 here would also be satisfied by the clause never running at all —
#     which is the defect, not the fix.
RC23_OK_OUT="$(bash "$VERIFY" --ci --spec "$RC23_UNAPPLIED" --readback "$RC23_UNPROTECTED" --runs "$TMP/runs.json" --sha probe 2>&1)" && RC23_OK_RC=0 || RC23_OK_RC=$?
if [ "$RC23_OK_RC" -eq 0 ] && grep -q "the spec's enforced=false claim matches reality" <<<"$RC23_OK_OUT"; then
  ok "…while --ci on the same spec against a genuinely unprotected branch still exits 0, having LOOKED and agreed — this is not \"always red\", and not a skip either"
else
  bad "the --ci pre-flip case broke (exit $RC23_OK_RC): $(tail -2 <<<"$RC23_OK_OUT")"
fi

# (c) COULD-NOT-LOOK IS NOT AGREEMENT — the whole finding is a guard that
#     greened because it declined to look.
RC23_BLIND_OUT="$(bash "$VERIFY" --ci --spec "$RC23_UNAPPLIED" --readback "$TMP/rc23-nope.json" --runs "$TMP/runs.json" --sha probe 2>&1)" && RC23_BLIND_RC=0 || RC23_BLIND_RC=$?
if [ "$RC23_BLIND_RC" -ne 0 ] && grep -q "could not look at live protection" <<<"$RC23_BLIND_OUT"; then
  ok "…and an unreadable live protection on --ci's enforced=false path REDS as \"could not look\", never as agreement"
else
  bad "the --ci no-read path did not degrade honestly (exit $RC23_BLIND_RC): $(tail -2 <<<"$RC23_BLIND_OUT")"
fi

# (d) MUTATION PROOF, §8b(d)'s shape. run_ci's call is the ONLY
#     `unapplied_spec_matches_reality || rc=1` in the file — run_full's is
#     `|| return 1` and §8b mutates that one — so the count is asserted, not
#     assumed.
RC23_NOCHECK="$TMP/verify-no-ci-clause.sh"
sed -E 's%^( *)unapplied_spec_matches_reality \|\| rc=1%\1: # RUN_CI CLAUSE REMOVED%' "$VERIFY" > "$RC23_NOCHECK"
RC23_MUTN="$(grep -c 'RUN_CI CLAUSE REMOVED' "$RC23_NOCHECK" || true)"
if [ "$RC23_MUTN" -ne 1 ]; then
  bad "the run_ci mutation applied $RC23_MUTN times, not once — the call moved or run_full's arm now shares its shape, so the proof below is vacuous"
else
  ok "the mutation applies: run_ci's live-probe call — and only run_ci's — is removed from a copy of verify"
  RC23_MUT_OUT="$(bash "$RC23_NOCHECK" --ci --spec "$RC23_UNAPPLIED" --readback "$TMP/rb.json" --runs "$TMP/runs.json" --sha probe --workflows "$REPO_ROOT/.github/workflows" --prose "$RC22_PROX" 2>&1)" && RC23_MUT_RC=0 || RC23_MUT_RC=$?
  if [ "$RC23_MUT_RC" -eq 0 ]; then
    ok "…and WITHOUT it the SAME protected read-back exits 0 through --ci — the old blindness on the arm every PR runs, reproduced on demand"
  else
    bad "the unguarded --ci did not reproduce the blindness (exit $RC23_MUT_RC) — clause (a) may be reding for an unrelated reason: $(tail -2 <<<"$RC23_MUT_OUT")"
  fi
fi
