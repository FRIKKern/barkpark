# shellcheck shell=bash
# shellcheck disable=SC2153,SC2154  # SPEC, TMP and the first half's names are set before this is sourced
# required-checks-test-docs-nonblocking-2.sh — §20 of scripts/required-checks.test.sh, second half:
# merge-gates.md: checks that cannot block — clauses 6 onward and the cross-references.
#
# A MODULE, the SECOND HALF of arm `docs-nonblocking`: sourced right after
# required-checks-test-docs-nonblocking.sh in one shell or lane (one RC_CHAINS chain), it reads
# what that half left behind. Read the suite's header and that file first.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-docs-nonblocking-2.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-docs-nonblocking-2.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac
[ -n "${RC_SUITE:-}" ] || { echo "required-checks-test-docs-nonblocking-2.sh: a module of scripts/required-checks.test.sh, sourced by it; run: bash scripts/required-checks.test.sh" >&2; exit 2; }
rc_after_arm docs-nonblocking

# CLAUSE 6 — the NAMING scope really is the heading. The body-scoped rival — the
# prototype that reported seven names off ordinary prose — is run on a FIXED
# specimen, not on the live page: a clause whose contrast depends on the doc
# still happening to mention a non-blocking name in some body would red on an
# innocent edit. The live page's own extras are reported in the message.
RC20_PROSE="$TMP/rc20-prose.md"
cat > "$RC20_PROSE" <<'MD'
## Supporting workflows (vendored assets + plugin builds)

The `vendored-assets` workflow re-checks the vendored copies and `plugin-node`
builds the plugin bundles. Neither is claimed here to be anything; this
paragraph is prose ABOUT them.
MD
# (The specimen named security.yml's `sobelow` and `mix-audit` JOBS until the
# CI fold, task-71872f03e2739f61, folded them into steps of `security-gate`;
# a name the universe no longer holds cannot be reported by either scope.
# `vendored-assets` and `plugin-node` are workflow-level names clause 1 pins as
# present and non-blocking.)
# The specimen carries no roster stem, so both runs also emit the UNRESOLVED
# line for it; this clause is about the OVER rows and reads only those.
RC20_PROSE_HEAD="$(rc20_overstatements "$RC20_PROSE" "$RC20_ALL" "$RC20_BLK" | grep '^OVER' || true)"
RC20_PROSE_BODY="$(rc20_overstatements "$RC20_PROSE" "$RC20_ALL" "$RC20_BLK" body | grep '^OVER' || true)"
RC20_BODY_OUT="$(rc20_overstatements "$MERGE_GATES_DOC" "$RC20_ALL" "$RC20_BLK" body)"
RC20_BODY_EXTRA="$(comm -13 <(cut -f2 <<<"$RC20_OUT" | sort -u) <(cut -f2 <<<"$RC20_BODY_OUT" | sort -u) | tr '\n' ' ')"
if [ -z "$RC20_PROSE_HEAD" ] \
   && grep -q '^OVER	vendored-assets	' <<<"$RC20_PROSE_BODY" && grep -q '^OVER	plugin-node	' <<<"$RC20_PROSE_BODY"; then
  ok "…and on a specimen that only MENTIONS \`vendored-assets\` and \`plugin-node\` the body-scoped rival reports both while the shipped heading scope reports neither — the narrowing is measured, not preferred (on the live page the rival's extras today are:${RC20_BODY_EXTRA:- none})"
else
  bad "the heading/body scope contrast did not reproduce on the fixed specimen — heading scope has widened to the body, or the rival is broken:"
  printf 'head: %s\nbody: %s\n' "$RC20_PROSE_HEAD" "$RC20_PROSE_BODY" | sed 's/^/       /' >&2
fi

# CLAUSE 7 — ADD. Wire a `doc-gates` job into the required `Elixir gate`'s
# `needs:` in a SCRATCH workflow tree and change not one byte of the doc: the
# canary's doc-gates claim becomes TRUE and must stop being reported. Paired
# with a non-vacuity assertion, so an empty or broken run cannot buy the flip.
RC20_WF="$TMP/rc20-workflows"
rm -rf "$RC20_WF"; mkdir -p "$RC20_WF"
cp "$REPO_ROOT"/.github/workflows/*.yml "$RC20_WF/"
# ANCHORED ON THE JOB KEY. Same 2026-09-04 lesson as §19's mutation 5: this sed
# matched the literal five-name `needs:` line, #15971 appended `format`, and the
# clause below reddened because `doc-gates` was never actually wired.
RC20_NEEDS_LN="$(rc_needs_lineno "$RC20_WF/elixir.yml" elixir-gate)"
if [ -n "$RC20_NEEDS_LN" ]; then
  sed -i.bak "${RC20_NEEDS_LN}s/\]$/, doc-gates]/" \
    "$RC20_WF/elixir.yml" && rm -f "$RC20_WF/elixir.yml.bak"
fi
RC20_ADD_N="$(grep -c ', doc-gates\]$' "$RC20_WF/elixir.yml" || true)"
if [ -n "$RC20_NEEDS_LN" ] && [ "$RC20_ADD_N" -eq 1 ] \
   && ! diff -q "$REPO_ROOT/.github/workflows/elixir.yml" "$RC20_WF/elixir.yml" >/dev/null; then
  ok "the ADD mutation APPLIED: \`doc-gates\` joined \`elixir-gate\`'s needs line (line $RC20_NEEDS_LN, found by job key), exactly once"
else
  bad "the doc-gates ADD mutation did not apply (needs line '${RC20_NEEDS_LN:-<none>}', $RC20_ADD_N occurrence(s)) — the topology flip below would be vacuous"
fi
cat >> "$RC20_WF/elixir.yml" <<'YAML'
  doc-gates:
    name: Doc budgets + anchors
    runs-on: ubuntu-latest
YAML
RC20_ADD_ALL="$TMP/rc20-add-all.txt"; RC20_ADD_BLK="$TMP/rc20-add-blk.txt"
rc20_all_names "$RC20_WF" > "$RC20_ADD_ALL"
rc20_blocking_names "$RC20_WF" "$SPEC" | sort -u > "$RC20_ADD_BLK"
RC20_ADD_OUT="$(rc20_overstatements "$RC20_CANARY" "$RC20_ADD_ALL" "$RC20_ADD_BLK")"
if ! grep -q '^OVER	doc-gates	' <<<"$RC20_ADD_OUT" && grep -q '^OVER	doc-gates	' <<<"$RC20_CANARY_OUT"; then
  ok "…and ADDING \`doc-gates\` to the required aggregator's \`needs:\` (scratch tree, doc untouched) drops it from the report — the section reads TOPOLOGY, not keywords"
else
  bad "wiring \`doc-gates\` upstream of \`Elixir gate\` did not change the verdict — the section is matching names, not the graph"
fi
if grep -q '^OVER	plugin-node	' <<<"$RC20_ADD_OUT" && grep -q '^OVER	vendored-assets	' <<<"$RC20_ADD_OUT"; then
  ok "…and that same run STILL reports \`plugin-node\` and \`vendored-assets\` — the flip above was one name changing class, not a run that stopped reporting"
else
  bad "the ADD run went quiet on the other instances too — the doc-gates flip is vacuous"
fi

# CLAUSE 8 — the cardinality of the required set, read from the spec.
RC20_N="$(jq '.protection.required_status_checks.checks | length' "$SPEC")"
RC20_W="$(rc20_count_word "$RC20_N")"
RC20_CARD_OUT="$(rc20_cardinality_claims "$MERGE_GATES_DOC" "$RC20_N" "$RC20_W")"
if [ -z "$RC20_CARD_OUT" ]; then
  ok "every sentence on the page that counts the required contexts says $RC20_W ($RC20_N), matching \`.github/required-checks.json\`"
else
  bad "the page states a required-context count that the spec does not support (it is $RC20_N):"
  printf '%s\n' "$RC20_CARD_OUT" | sed 's/^/       /' >&2
fi

# CLAUSE 9 — and it catches the SOFT-WRAPPED phrase that was actually there,
# where the line-scoped rival ran green.
if grep -q '^COUNT	two	' <<<"$(rc20_cardinality_claims "$RC20_CANARY" "$RC20_N" "$RC20_W")"; then
  ok "…and it FIRES on \"one of the two<newline>required contexts\" — the scope is the sentence, not the line"
else
  bad "the soft-wrapped cardinality claim was missed — the clause has degraded to line scope on a page that wraps at 78 columns"
fi
if ! grep -qE "(one|two|three|five|six|[0-9]+) +required contexts" "$RC20_CANARY"; then
  ok "…and the LINE-scoped rival DROPS that same claim — this is why the clause is not a grep"
else
  bad "the line-scoped rival caught the wrapped specimen — re-derive why sentence scope was required"
fi

# CLAUSE 10 — growing a scratch spec must make the page's current count stale.
RC20_GROWN_SPEC="$TMP/rc20-grown-spec.json"
jq '.protection.required_status_checks.checks += [{"context": "Fixture gate", "app_id": 15368}]' "$SPEC" > "$RC20_GROWN_SPEC"
RC20_GROWN_N="$(jq '.protection.required_status_checks.checks | length' "$RC20_GROWN_SPEC")"
if grep -q "^COUNT	$RC20_W	" <<<"$(rc20_cardinality_claims "$MERGE_GATES_DOC" "$RC20_GROWN_N" "$(rc20_count_word "$RC20_GROWN_N")")"; then
  ok "…and growing the spec to $RC20_GROWN_N contexts makes the page's count of $RC20_W stale"
else
  bad "adding a required context to a copy of the spec changed nothing — the expected count is hardcoded in this file"
fi

# CLAUSE 11 — the doc-gates roster's own arithmetic. The page claimed 17 while
# the workflow declared 19; the two the table omitted were
# `Never-cancel-main concurrency ratchet` and `Nil-polarity fail-closed gate`.
RC20_DG_YML="$REPO_ROOT/.github/workflows/lane-gates.yml"  # Doc's host since the fold (PR F)
# The label token is a UNION, and both arms are load-bearing. cgsiw-s1 renamed
# all 21 of these step names from `(blocking)` to `(fails this job)`, because
# doc-gates publishes ONE context and that context is not required — the steps
# fail the job, and the job blocks nothing. The count is what this clause is
# about, so it must survive the rename; keeping the old arm means a workflow
# that reverts to the old label is still counted rather than silently read as
# zero. RESIDUE, DISCHARGED 2026-08-19: merge-gates.md used to spell the label
# `(blocking)` in its prose, teach that word as current, and name
# `grep -c '(blocking)' .github/workflows/doc-gates.yml` as the producer of the
# 21 — a command that returns 1 on main and so refuted the page's own number.
# cgsiw-s1-followup-merge-gates-step-label is closed by
# pws-s2-merge-authority-corrections: the prose now quotes the old words as a
# correction, names the anchored derivation
# `grep -cE '^[[:space:]]*- name: .*\(fails this job\)'`, and states the
# boundary negatively. The arithmetic below was never affected (it compares
# NUMBERS) and is unchanged, including the pass message's `(blocking)` wording.
#
# The `|| true` is not a softening: `grep -c` exits 1 on a count of zero, and
# under `set -e` that KILLED this suite mid-section-20 with no summary and no
# message when the rename landed. A guard that dies is strictly worse than one
# that reds — the `-gt 0` test below is the decision, and it still reds on zero.
#
# JOB-SCOPED SINCE THE FOLD. The host is lane-gates.yml, which also carries the
# weekly pipefail scan (job `scan`), whose five steps are labelled
# `(fails this job)` too and are not on this roster. A whole-file count read 36
# against the page's correct 31 — so the count reads the `doc-gates:` job alone,
# the same window rc20_dg_yml_steps below names its steps from.
RC20_DG_REAL="$(awk '/^  doc-gates:[[:space:]]*$/ { j = 1; next } j && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { j = 0 } j' "$RC20_DG_YML" \
  | { grep -cE '^[[:space:]]*- name: .*(\(blocking\)|\(fails this job\))' || true; } | tr -d ' ')"
rc20_roster_claim() { grep -oE '\*\*[0-9]+ steps labelled' "$1" | head -1 | grep -oE '[0-9]+' || true; }
rc20_roster_rows() {
  awk '/^\|[[:space:]]*#[[:space:]]*\|[[:space:]]*Step[[:space:]]*\|/ { t = 1; next }
       t && $0 !~ /^\|/ { t = 0 }
       t && /^\|[[:space:]]*[0-9]+[[:space:]]*\|/ { c++ }
       END { print c + 0 }' "$1"
}
RC20_DG_CLAIM="$(rc20_roster_claim "$MERGE_GATES_DOC")"
RC20_DG_ROWS="$(rc20_roster_rows "$MERGE_GATES_DOC")"

# THE NUMBERS ARE THE VERDICT; THE NAMES ARE THE REMEDY (2026-09-17).
# `28 declared, 26 tabled` is a true statement that tells the reader nothing
# about WHICH two steps to write down. It reddened main for three merges on
# 2026-09-16 and every reader had to re-derive the delta by hand out of
# doc-gates.yml. These two extractors and the reconciler below make the FAIL
# line name the steps, in the workflow's own words.
#
# Names are extracted, never typed. The page ABBREVIATES ("Preview parity +
# no-oEmbed" for "Preview parity + D10 no-oEmbed gate"; "PortableDoc render
# parity" for "PortableDoc render-parity completeness"), so equality would
# report all 26 correct rows as unmatched. The relation is: a row matches a
# declared step when the row's alphanumerics-only key is a SUBSEQUENCE of the
# step's. That is loose enough to survive the page's shortenings and tight
# enough that a step no row mentions has nothing to match against.
rc20_dg_yml_steps() { # <lane-gates.yml> -> the doc-gates job's declared step names, workflow order
  # Only the `doc-gates:` job: the host (PR F) also carries the pipefail scan,
  # whose steps say "(blocking)" too and are not on this page's roster.
  awk '/^  doc-gates:[[:space:]]*$/ { j = 1; next } j && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { j = 0 } j' "$1" \
    | sed -nE 's/^[[:space:]]*- name:[[:space:]]*(.*)[[:space:]]\((blocking|fails this job)\)[[:space:]]*$/\1/p'
}
rc20_dg_doc_steps() { # <merge-gates.md> -> the roster table's Step column, table order
  awk -F'|' '/^\|[[:space:]]*#[[:space:]]*\|[[:space:]]*Step[[:space:]]*\|/ { t = 1; next }
             t && $0 !~ /^\|/ { t = 0 }
             t && /^\|[[:space:]]*[0-9]+[[:space:]]*\|/ {
               s = $3; gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); if (s != "") print s
             }' "$1"
}
# <doc-steps-file> <yml-steps-file> -> one indented line per unreconciled name,
# in BOTH directions: a declared step no row covers (the append case), and a row
# naming no declared step (the delete/rename case).
rc20_dg_unreconciled() {
  awk '
    function key(s) { s = tolower(s); gsub(/[^a-z0-9]/, "", s); return s }
    function subseq(a, b,   i, j) {
      i = 1; j = 1
      while (i <= length(a) && j <= length(b)) {
        if (substr(a, i, 1) == substr(b, j, 1)) i++
        j++
      }
      return i > length(a)
    }
    NR == FNR { dn++; dtext[dn] = $0; dkey[dn] = key($0); next }
    {
      yn++; ytext[yn] = $0; k = key($0)
      for (i = 1; i <= dn; i++) if (dkey[i] != "" && !dhit[i] && subseq(dkey[i], k)) { dhit[i] = 1; yhit[yn] = 1; break }
    }
    END {
      for (i = 1; i <= yn; i++) if (!yhit[i]) print "       DECLARED, NOT TABLED: " ytext[i]
      for (i = 1; i <= dn; i++) if (!dhit[i]) print "       TABLED, NOT DECLARED: " dtext[i]
    }
  ' "$1" "$2"
}

if [ "$RC20_DG_REAL" -gt 0 ] && [ "$RC20_DG_CLAIM" = "$RC20_DG_REAL" ] && [ "$RC20_DG_ROWS" = "$RC20_DG_REAL" ]; then
  ok "the doc-gates roster counts what the workflow declares: $RC20_DG_REAL \`(blocking)\` steps, $RC20_DG_CLAIM claimed in prose, $RC20_DG_ROWS rows in the table"
else
  bad "the doc-gates roster miscounts: lane-gates.yml's doc-gates job declares $RC20_DG_REAL \`(blocking)\` steps, the page claims $RC20_DG_CLAIM and tables $RC20_DG_ROWS"
  rc20_dg_unreconciled \
    <(rc20_dg_doc_steps "$MERGE_GATES_DOC") \
    <(rc20_dg_yml_steps "$RC20_DG_YML") >&2
fi

# CLAUSE 11a — THE ARM. The reconciler is exercised on a PLANTED append: a copy
# of doc-gates.yml grows one step the page cannot know about, and the report has
# to name it in the workflow's own words. Fixtures, not the live pair, so this
# clause says the same thing whether or not main's page is currently in sync.
# Under $TMP, so the suite's EXIT trap removes it on EVERY way out. A bare
# `mktemp -d` here sat outside $TMP and leaked one directory per run that died
# between this line and the `rm -rf` below.
RC20_DG_ARM_DIR="$(mktemp -d "$TMP/rc20-dg-arm.XXXXXX")"
RC20_DG_ARM_YML="$RC20_DG_ARM_DIR/lane-gates.yml"
# Planted as the doc-gates job's first step (the host has jobs after it).
awk '{ print } /^  doc-gates:[[:space:]]*$/ { j = 1 } j && /^    steps:[[:space:]]*$/ { print "      - name: Planted roster arm step (fails this job)"; j = 0 }' \
  "$RC20_DG_YML" > "$RC20_DG_ARM_YML"
RC20_DG_ARM_OUT="$(rc20_dg_unreconciled \
  <(rc20_dg_doc_steps "$MERGE_GATES_DOC") \
  <(rc20_dg_yml_steps "$RC20_DG_ARM_YML") 2>/dev/null || true)"
if grep -q 'DECLARED, NOT TABLED: Planted roster arm step' <<<"$RC20_DG_ARM_OUT"; then
  ok "the roster reconciler NAMES a declared step no table row covers (mutation-proven able to fail: a planted append is reported in the workflow's own words)"
else
  bad "the roster reconciler did not name the planted append — the FAIL line is numbers only, which is the state this clause exists to prevent"
  printf '%s\n' "$RC20_DG_ARM_OUT" | sed 's/^/       /' >&2
fi
# …and the DELETE direction: a row the workflow no longer declares.
RC20_DG_ARM_DOC="$RC20_DG_ARM_DIR/merge-gates.md"
rc20_dg_doc_steps "$MERGE_GATES_DOC" > "$RC20_DG_ARM_DIR/doc-steps.txt"
printf 'Planted roster ghost row\n' >> "$RC20_DG_ARM_DIR/doc-steps.txt"
RC20_DG_GHOST_OUT="$(rc20_dg_unreconciled \
  "$RC20_DG_ARM_DIR/doc-steps.txt" \
  <(rc20_dg_yml_steps "$RC20_DG_YML") 2>/dev/null || true)"
if grep -q 'TABLED, NOT DECLARED: Planted roster ghost row' <<<"$RC20_DG_GHOST_OUT"; then
  ok "…and it names a TABLED row the workflow no longer declares — the reconciler is two-sided, so a deleted or renamed step is reported rather than absorbed by the count"
else
  bad "the roster reconciler did not name the planted ghost row — the delete direction is not covered"
  printf '%s\n' "$RC20_DG_GHOST_OUT" | sed 's/^/       /' >&2
fi

# CLAUSE 11b — THE CONTROL. The same reconciler, on a pair that IS in sync, must
# say nothing at all. Built by DERIVING the page's roster from the workflow (the
# abbreviating page is replaced by its own declared names), so this clause is a
# statement about the reconciler and not about today's merge-gates.md. Without
# it "names the planted step" would be satisfied by a reconciler that names
# every step on every run.
RC20_DG_CTRL_DOC="$RC20_DG_ARM_DIR/in-sync-steps.txt"
rc20_dg_yml_steps "$RC20_DG_YML" > "$RC20_DG_CTRL_DOC"
RC20_DG_CTRL_OUT="$(rc20_dg_unreconciled "$RC20_DG_CTRL_DOC" <(rc20_dg_yml_steps "$RC20_DG_YML") 2>/dev/null || true)"
if [ -z "$RC20_DG_CTRL_OUT" ] && [ -s "$RC20_DG_CTRL_DOC" ]; then
  ok "…and on an in-sync pair it reports NOTHING (control: $(wc -l < "$RC20_DG_CTRL_DOC" | tr -d ' ') declared steps, zero unreconciled — the reconciler is a diff, not a lister)"
else
  bad "the roster reconciler reported something on an in-sync pair — it is a lister, not a diff"
  printf '%s\n' "$RC20_DG_CTRL_OUT" | sed 's/^/       /' >&2
fi
# …and the ABBREVIATION control: the LIVE page's 26 rows, against the 26 steps
# they actually describe, reconcile silently. This is the clause that proves the
# subsequence relation survives the page's own shortenings — an equality-keyed
# reconciler reports 8 of these 26 as unmatched.
RC20_DG_ABBR_OUT="$(rc20_dg_unreconciled \
  <(rc20_dg_doc_steps "$MERGE_GATES_DOC") \
  <(rc20_dg_yml_steps "$RC20_DG_YML" | awk -v n="$RC20_DG_ROWS" 'NR <= n') 2>/dev/null || true)"
if ! grep -q 'TABLED, NOT DECLARED' <<<"$RC20_DG_ABBR_OUT"; then
  ok "…and every one of the page's $RC20_DG_ROWS abbreviated rows reconciles against the step it describes — the subsequence key survives shortenings like \"Preview parity + no-oEmbed\" for \"Preview parity + D10 no-oEmbed gate\""
else
  bad "an abbreviated roster row failed to reconcile against the step it describes — the key is too tight and would report correct rows"
  printf '%s\n' "$RC20_DG_ABBR_OUT" | sed 's/^/       /' >&2
fi
rm -rf "$RC20_DG_ARM_DIR"

# CLAUSE 12 — and that arithmetic is able to fail: the canary's 17 is reported
# against the same derived 19.
if [ "$(rc20_roster_claim "$RC20_CANARY")" != "$RC20_DG_REAL" ]; then
  ok "…and the pre-fix \"17 steps labelled \`(blocking)\`\" does NOT match the $RC20_DG_REAL derived from lane-gates.yml's doc-gates job — the count is derived by running, not transcribed"
else
  bad "the canary's 17 matched the derived count — the derivation is not reading lane-gates.yml's doc-gates job"
fi


# ── 21 ───────────────────────────────────────────────────────────────────────
# §19 reds when the page UNDERSTATES a gate, §20 when it OVERSTATES one. Neither
# covers OMISSION, and omission is the shape that was actually on the page: on
# 2026-08-08 merge-gates.md — 744 lines, canonical-for: merge-gates, opening with
# "Why a PR cannot be merged until every gate below is green" — had ZERO hits
# across `nothing ran`, `not applicable`, `not dispatched`, `::notice`, `did not
# run`. Meanwhile three of the four required contexts routinely conclude GREEN
# having dispatched nothing: on merged #10565 (head bb15f596d, a single ledger
# `.md`) the per-commit check-runs read `Cloud control-plane (compile + format) |
# skipped`, `Cloud control-plane (test) | skipped`, `Cloud gate | success` with
# one annotation; #10450 (head 5a43bf893) is the same shape. The PLUMBING is
# honest — each path-gated aggregator emits a `::notice` saying so, and
# scripts/gate-announces-skips.test.sh pins the DELIVERED title from inside the
# `Elixir gate` aggregator's own `needs:`. The PAGE a human reads was silent.
#
# WHAT THIS SECTION HOLDS: both sides of one roster, neither side typed here.
# Side A is the emission set, grepped out of `.github/workflows/` — a gate is an
# emitter iff its workflow contains `::notice title=<gate>: green — nothing ran`.
# Side B is the table under merge-gates.md's `| Gate | … nothing ran … |` header.
# It reds when a gate EMITS and the page does not list it (the omission that was
# there), when the page lists a gate whose workflow no longer emits (the stale
# claim), when the page's `—` row claims a gate does not emit while it does, and
# when the page's `Required context` column disagrees with
# `.github/required-checks.json`. It also reds when a REQUIRED context is absent
# from the roster entirely, which is what keeps `PR references an active task` —
# the path-unfiltered fourth, exempt by construction — on the page.
#
# THE MATCHER IS A TABLE PARSE, NOT A PHRASE MATCHER, AND THAT IS THE POINT.
# §19 and §20 each needed three construction rules learned by measured failure
# (D559), because both must read English about checks. This section refuses that
# problem instead of re-solving it: the disclosure's machine-checkable part is a
# THREE-COLUMN ROSTER, so the doc side is `awk -F'|'` over the rows under one
# header, and no sentence anywhere else on the page — or in the repo — can enter
# the report. The false-positive census below is therefore about SELECTION (does
# the parser grab a neighbouring table?) rather than about interpretation, and
# it is run against the live page and against a decoy-table specimen.
#
# WHAT IT CANNOT DO: it holds the roster, not the prose around it. The
# taxonomy paragraph, the quoted annotation and the `gh api` recipe are ordinary
# doc content — deleting them leaves the table intact and this section green.
# The clause that DOES bite on a table left standing over a dead emission is
# clause 5; a page that keeps a correct table beside wrong prose is out of reach
# here, as it is for every other doc guard in this file.
# ── §20 CLAUSE: EVERY `**N · <script>**` CROSS-REFERENCE RESOLVES ───────────
#
# THE HOLE (cgsiw-s4). §20 gates the doc-gates step count three ways — the
# workflow grep, the prose claim, the table row count — and canaries it against
# the pre-fix 17. It gates NO OTHER numeric cross-reference on this page, and
# four of them have already rotted by exactly +2: the "Touching root.html.heex"
# section calls studio-literal-check.sh #10, design/check.mjs Part E #9,
# paper-editor-mirror-check.sh #6 and studio-link-lint.sh #11, while the roster
# table numbers those same scripts 12, 11, 8 and 13. A reader following #10
# lands on `scripts/preview-parity-check.sh`, which has nothing to do with
# Studio colour literals. That is exactly the failure mode §19/§20 exist for,
# on a number instead of a sentence.
#
# THE RESOLVER READS THE TABLE, NEVER A TYPED MAP. Rows are parsed out of the
# `| N | Step | Runs |` grid and each `**N · \`<path>\`**` reference is resolved
# by asking which ROW's Runs cell names that path. A typed number-to-script map
# in this file would rot the same way the page did — and rot silently, since
# nothing would compare it to anything.
#
# THE BASELINE IS EMPTY, AND STAYS EMPTY. It held the four root.html.heex
# references #16063 could not renumber in its own PR (docs/ops/merge-gates.md
# was out of that slice's fence). The renumbering landed with this diff, all
# four now resolve, and the pins came down in the same commit — so the clause
# guards EVERY citation on the page rather than reddening only on a fifth
# drift. Same shape as BLOCKING_HEADER_UNRESOLVED_BASELINE: a NEW mis-reference
# reds, a REPAIRED one prints a note asking for the baseline to come down, and
# the baseline names each entry rather than counting them — a count is
# satisfied by any four wrong numbers at all. Re-pinning here is a ratchet
# release: fix the page instead.
RC20_XREF_BASELINE=''

rc20_xref_report() { # <merge-gates.md> -> one "KIND<TAB>cited<TAB>path<TAB>actual" line per bad reference
  awk '
    # THE ROSTER GRID. `| N | Step | Runs |` — the first cell is the number and
    # everything past the second pipe is the Runs cell.
    /^\|[ \t]*[0-9]+[ \t]*\|/ {
      n = $0; sub(/^\|[ \t]*/, "", n); sub(/[ \t]*\|.*$/, "", n)
      rest = $0; sub(/^\|[^|]*\|[^|]*\|/, "", rest)
      row[n] = rest
      if (n + 0 > maxrow) maxrow = n + 0
      next
    }
    # THE REFERENCES. `**N · `path`**`, anywhere on the page.
    {
      s = $0
      while (match(s, /\*\*[0-9]+ · `[^`]+`/)) {
        m = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        num = m; sub(/^\*\*/, "", num); sub(/ ·.*$/, "", num)
        pi = index(m, "`"); path = substr(m, pi + 1); sub(/`.*$/, "", path)
        # Deterministic: walk the rows in NUMERIC order, never `for (k in row)`,
        # whose order awk does not define — a nondeterministic verdict on a
        # page where two rows can legitimately name the same script.
        found = ""
        for (k = 1; k <= maxrow; k++)
          if (k in row && index(row[k], "`" path "`") > 0) { found = k; break }
        if (found == "")        printf "UNRESOLVED\t%s\t%s\t-\n", num, path
        else if (found != num)  printf "MISNUMBERED\t%s\t%s\t%s\n", num, path, found
        else                    printf "OK\t%s\t%s\t%s\n", num, path, found
      }
    }
  ' "$1"
}

RC20_XREF_ALL="$(rc20_xref_report "$MERGE_GATES_DOC")"
RC20_XREF_N="$(grep -c . <<<"$RC20_XREF_ALL" || true)"
RC20_XREF_ROWS="$(grep -cE '^\|[ \t]*[0-9]+[ \t]*\|' "$MERGE_GATES_DOC" || true)"
# NON-VACUITY FIRST. A resolver that reads zero rows or zero references reports
# an empty problem list for the same reason a clean page does.
if [ "$RC20_XREF_N" -ge 4 ] && [ "$RC20_XREF_ROWS" -ge 20 ]; then
  ok "the §20 cross-reference resolver reads the page: $RC20_XREF_ROWS numbered roster row(s) and $RC20_XREF_N \`**N · <script>**\` reference(s), each resolved through the row whose Runs cell names that script (never a typed map)"
else
  bad "the cross-reference resolver read $RC20_XREF_ROWS row(s) and $RC20_XREF_N reference(s) — too few to be reading the page at all, so every clause below is vacuous"
fi
# The bad references, minus the committed baseline. `comm` over sorted keys, so
# a baselined entry whose ACTUAL row moves is NOT waved through by its cited
# number matching.
# THE FILTER IS awk's `$1 != "OK"`, NEVER `grep -vE '^OK\t'`. `\t` inside an ERE
# is not portable: this box resolves `grep` to ugrep, which honours it as a tab,
# and the clause passed here while the SAME TREE reported three failures on the
# runner, whose grep matched nothing and let every OK row through as a problem
# (measured 2026-09-08 on 4d820bf83 vs CI job 101862015284, and on main's own
# job 101860822447, which carried the identical leak). awk splits on a real tab
# by -F and compares a whole field, so there is no escape to get wrong.
# `|| true` is kept deliberately: awk exits 0 on an empty read, but an empty
# problem list is the SUCCESS case here and the guard costs nothing.
RC20_XREF_BAD="$(awk -F'\t' '$1 != "OK" { printf "%s|%s|%s\n", $2, $3, $4 }' <<<"$RC20_XREF_ALL" | sort || true)"
RC20_XREF_BASE_SORTED="$(printf '%s\n' "$RC20_XREF_BASELINE" | sort)"
RC20_XREF_NEW="$(comm -23 <(printf '%s\n' "$RC20_XREF_BAD") <(printf '%s\n' "$RC20_XREF_BASE_SORTED"))"
RC20_XREF_FIXED="$(comm -13 <(printf '%s\n' "$RC20_XREF_BAD") <(printf '%s\n' "$RC20_XREF_BASE_SORTED"))"
if [ -z "$RC20_XREF_NEW" ]; then
  ok "…and no \`**N · <script>**\` reference points at the wrong roster row, beyond the $(grep -c . <<<"$RC20_XREF_BASE_SORTED" || true) committed baseline entries (the baseline is empty: every citation on the page resolves through the roster row that names its script)"
else
  bad "a NEW cross-reference points at the wrong roster row: $(tr '\n' '⏎' <<<"$RC20_XREF_NEW")"
fi
if [ -n "$RC20_XREF_FIXED" ]; then
  echo "  note   $(grep -c . <<<"$RC20_XREF_FIXED") baselined cross-reference(s) now RESOLVE — drop them from RC20_XREF_BASELINE to ratchet: $(tr '\n' '⏎' <<<"$RC20_XREF_FIXED")"
fi
# MUTATION PROOF, BOTH ARMS, on a scratch copy of the page. Every reference the
# page carries today is already in the baseline, so the arm that matters is a
# reference the baseline does NOT know about: plant a CORRECT one (green) and
# the same reference with its number moved by one (red). Without the correct
# arm, the red one passes on a resolver that reds on any new text at all.
RC20_XREF_SCRATCH="$TMP/rc20-xref-doc.md"
# SEED FROM ANY RESOLVED REFERENCE, not from a BROKEN one. The page is clean
# now, so keying the seed on a MISNUMBERED line would make both arms below
# vacuous the moment the page is correct — a mutation proof that only works
# while the bug is still there proves nothing about the fix.
RC20_XREF_PATH="$(awk -F'\t' '$4 != "-" { print $3; exit }' <<<"$RC20_XREF_ALL")"
RC20_XREF_TRUE="$(awk -F'\t' -v p="$RC20_XREF_PATH" '$4 != "-" && $3 == p { print $4; exit }' <<<"$RC20_XREF_ALL")"
cp "$MERGE_GATES_DOC" "$RC20_XREF_SCRATCH"
printf '\n**%s · `%s`** — planted by required-checks.test.sh §20, correct arm.\n' \
  "$RC20_XREF_TRUE" "$RC20_XREF_PATH" >> "$RC20_XREF_SCRATCH"
if [ -n "$RC20_XREF_PATH" ] && [ -n "$RC20_XREF_TRUE" ] \
   && ! diff -q "$MERGE_GATES_DOC" "$RC20_XREF_SCRATCH" >/dev/null; then
  ok "the cross-reference mutation applies: a scratch copy of the page carries a planted \`**$RC20_XREF_TRUE · $RC20_XREF_PATH**\` (non-empty diff, and the page itself is never written — it is out of fence)"
else
  bad "the cross-reference mutation did not apply (path='$RC20_XREF_PATH' row='$RC20_XREF_TRUE') — the two arms below are vacuous"
fi
RC20_XREF_GOOD="$(rc20_xref_report "$RC20_XREF_SCRATCH" | awk -F'\t' '$1 != "OK" { printf "%s|%s|%s\n", $2, $3, $4 }' | sort \
                  | comm -23 - <(printf '%s\n' "$RC20_XREF_BASE_SORTED") || true)"
if [ -z "$RC20_XREF_GOOD" ]; then
  ok "…and a reference citing the RIGHT row number resolves clean — the clause is reading the table, not reddening on any \`**N · …**\` it has not seen before"
else
  bad "a correctly-numbered planted reference was reported bad: $(tr '\n' '⏎' <<<"$RC20_XREF_GOOD")"
fi
printf '\n**%s · `%s`** — planted by required-checks.test.sh §20, WRONG arm.\n' \
  "$((RC20_XREF_TRUE + 1))" "$RC20_XREF_PATH" >> "$RC20_XREF_SCRATCH"
RC20_XREF_RED="$(rc20_xref_report "$RC20_XREF_SCRATCH" | awk -F'\t' '$1 != "OK" { printf "%s|%s|%s\n", $2, $3, $4 }' | sort \
                 | comm -23 - <(printf '%s\n' "$RC20_XREF_BASE_SORTED") || true)"
if [ "$RC20_XREF_RED" = "$((RC20_XREF_TRUE + 1))|$RC20_XREF_PATH|$RC20_XREF_TRUE" ]; then
  ok "…and moving that ONE number by one makes the clause name it — cited $((RC20_XREF_TRUE + 1)), resolves to row $RC20_XREF_TRUE (mutation-proven able to fail)"
else
  bad "the mutated number was not caught (got '${RC20_XREF_RED:-nothing}') — the cross-reference clause cannot fail, which is the disease"
fi
