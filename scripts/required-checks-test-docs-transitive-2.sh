# shellcheck shell=bash
# shellcheck disable=SC2153,SC2154  # SPEC, TMP and the first half's names are set before this is sourced
# required-checks-test-docs-transitive-2.sh — §19 of scripts/required-checks.test.sh, second half:
# merge-gates.md: transitive upstreams — the advisory specimen, the mutations, the scope proofs.
#
# A MODULE, the SECOND HALF of arm `docs-transitive`: sourced right after
# required-checks-test-docs-transitive.sh in one shell or lane (one RC_CHAINS chain), it reads
# what that half left behind. Read the suite's header and that file first.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-docs-transitive-2.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2; exit 2
fi
case ":${SHELLOPTS:-}:" in *:posix:*) echo "required-checks-test-docs-transitive-2.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;; esac
[ -n "${RC_SUITE:-}" ] || { echo "required-checks-test-docs-transitive-2.sh: a module of scripts/required-checks.test.sh, sourced by it; run: bash scripts/required-checks.test.sh" >&2; exit 2; }
rc_after_arm docs-transitive

# THE ADVISORY SPECIMEN FOR MUTATION 2, DERIVED FROM THE LIVE GRAPH. If the
# tree ever carries no advisory job at all, one is PLANTED into a fixture copy
# rather than the split going untested — a section that quietly stops testing
# the split is the same vacuous green this suite exists to delete. The workflow
# dir the two clauses below run against is therefore a variable, not a constant.
#
# NEVER `| head -1` HERE. This file runs under `set -euo pipefail`: `head` closes
# the pipe on line one, the producer takes SIGPIPE, and the whole SUITE dies
# mid-section with "printf: write error: Broken pipe" — measured, once, on the
# first draft of this very clause. The first line is taken by expansion instead.
RC19_WFDIR="$REPO_ROOT/.github/workflows"
RC19_ADV_ALL="$(rc_advisory_specimen "$RC19_WFDIR" "$SPEC")"
RC19_ADV="${RC19_ADV_ALL%%$'\n'*}"
if [ -n "$RC19_ADV" ]; then
  ok "derived the advisory specimen from the live graph: \`$RC19_ADV\` carries continue-on-error and is in no required aggregator's needs (candidates: $(tr '\n' ' ' <<<"$RC19_ADV_ALL"))"
else
  RC19_WFDIR="$TMP/rc19-planted-workflows"
  rm -rf "$RC19_WFDIR"; mkdir -p "$RC19_WFDIR"
  cp "$REPO_ROOT"/.github/workflows/*.yml "$RC19_WFDIR/"
  cat > "$RC19_WFDIR/rc19-planted.yml" <<'YAML'
name: rc19 planted advisory
on: pull_request
jobs:
  rc19-planted-advisory:
    name: rc19 planted advisory
    runs-on: ubuntu-latest
    continue-on-error: true
YAML
  RC19_ADV_ALL="$(rc_advisory_specimen "$RC19_WFDIR" "$SPEC")"
  RC19_ADV="${RC19_ADV_ALL%%$'\n'*}"
  if [ "$RC19_ADV" = "rc19-planted-advisory" ]; then
    ok "no advisory job survives on the live tree, so one is PLANTED in the fixture copy — the split below is still tested rather than skipped"
  else
    bad "no advisory job on the live tree and the planted one did not derive either (got '${RC19_ADV:-<empty>}') — the split is untested"
  fi
fi

# MUTATION 1 — DIRECTION 1, the doc lies. A copy of the doc with the retired
# sentence put back must be reported, naming the check.
RC19_DOC_CANARY="$TMP/merge-gates-canary.md"
cp "$MERGE_GATES_DOC" "$RC19_DOC_CANARY"
printf '\nEverything else on a PR is advisory: `mix-prod-compile`, `validation-perf`\nand `%s` do not block.\n' "$RC19_ADV" >> "$RC19_DOC_CANARY"
RC19_CANARY_N="$(grep -cF "and \`$RC19_ADV\` do not block." "$RC19_DOC_CANARY" || true)"
if [ "$RC19_CANARY_N" -eq 1 ] && ! diff -q "$MERGE_GATES_DOC" "$RC19_DOC_CANARY" >/dev/null; then
  ok "the canary sentence APPLIED exactly once, naming the derived specimen \`$RC19_ADV\` — the two clauses below are not reading a doc copy that never changed"
else
  bad "the canary sentence landed $RC19_CANARY_N time(s) — the two mutation proofs below would be vacuous"
fi
RC19_CANARY_OUT="$(rc_gate_report "$RC19_WFDIR" "$SPEC" "$RC19_DOC_CANARY")"
if grep -q '^CLAIM	mix-prod-compile' <<<"$RC19_CANARY_OUT" \
   && grep -q '^CLAIM	validation-perf' <<<"$RC19_CANARY_OUT"; then
  ok "…and it FIRES, BY NAME, on the retired sentence put back (mutation-proven able to fail)"
else
  bad "the planted 'do not block' sentence was not reported — the guard is a grep that can only pass:"
  printf '%s\n' "$RC19_CANARY_OUT" | sed 's/^/       /' >&2
fi

# MUTATION 2 — the SPLIT. The same planted sentence names the DERIVED advisory
# job. If the guard ever red on it, the honest fix (say the mechanism) and the
# dishonest one (delete the sentence) would be indistinguishable, and deleting
# it would ship a new lie about that job. THE NAME HERE WAS TYPED AS `format`
# until 2026-09-04: #15971 made `format` a blocking upstream and this clause
# reddened on a correct tree for twelve hours. It is derived now.
if ! grep -q "^CLAIM	$RC19_ADV	" <<<"$RC19_CANARY_OUT"; then
  ok "…and it does NOT fire on \`$RC19_ADV\`, which is genuinely advisory — the split is measured, not asserted"
else
  bad "the guard reddened on \`$RC19_ADV\`, a continue-on-error job in no required aggregator's needs — it has become a word filter"
fi

# MUTATION 3 — SENTENCE vs LINE, run rather than argued. The specimen is one
# sentence soft-wrapped so that the check name and the phrase land on different
# physical lines. The shipped scanner catches it; a line-scoped rival, modelled
# the only way it could be written, misses it. That contrast is why this guard
# is not three greps.
#
# The specimen is its own file, NOT an append to the doc: a rival run against
# the whole doc could score a hit on some OTHER line and look competent. Both
# scanners see exactly the same two lines and nothing else.
RC19_WRAP="$TMP/merge-gates-wrapped.md"
printf 'The `validation-perf` bench is worth watching, though a red run of it\ndoes not block anything on this repo.\n' > "$RC19_WRAP"
if grep -q '^CLAIM	validation-perf' <<<"$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC19_WRAP")"; then
  ok "…and it FIRES on a claim soft-wrapped across two lines — the scope is the sentence, not the line"
else
  bad "a soft-wrapped claim was missed — the scanner has degraded to line scope on a file that wraps at 78 columns"
fi
if ! grep -qE "\`validation-perf\`.*($RC_NONBLOCKING_RE)" "$RC19_WRAP"; then
  ok "…and the LINE-scoped rival DROPS that same claim — the sentence scope is measured, not preferred"
else
  bad "the line-scoped rival caught the wrapped specimen — re-derive why sentence scope was required"
fi

# MUTATION 4 — DIRECTION 2, the graph moves under the doc. A renamed aggregator
# must make the guard REFUSE. The failure mode being closed is the comfortable
# one: an unresolvable name silently removes an aggregator's whole upstream set
# from scope, and every claim about those checks turns green overnight.
RC19_WF="$TMP/rc19-workflows"
rm -rf "$RC19_WF"; mkdir -p "$RC19_WF"
cp "$REPO_ROOT"/.github/workflows/*.yml "$RC19_WF/"
sed -i.bak 's/^    name: Elixir gate$/    name: Elixir gate v2/' "$RC19_WF/elixir.yml" && rm -f "$RC19_WF/elixir.yml.bak"
if grep -q '^UNRESOLVED.*Elixir gate' <<<"$(rc_gate_report "$RC19_WF" "$SPEC" "$MERGE_GATES_DOC")"; then
  ok "…and a RENAMED required aggregator is UNRESOLVED, not silently out of scope (the guard refuses rather than passes)"
else
  bad "renaming \`Elixir gate\` did not make the guard refuse — a rename would silently empty its upstream set"
fi

# MUTATION 5 — a `needs:` edge pointed at a job that does not exist. Same
# refusal, one level down: the walk must not simply find nothing and continue.
cp "$REPO_ROOT"/.github/workflows/elixir.yml "$RC19_WF/elixir.yml"
# ANCHORED ON THE JOB KEY, NOT ON THE LIST'S CONTENTS. This sed used to match the
# literal five-name `needs:` line; #15971 appended `format` to it on 2026-09-04,
# the mutation silently stopped applying, and the clause below reddened while
# asserting nothing about the guard at all. `rc_needs_lineno` finds the line by
# walking to the `elixir-gate` job key, so the next append re-aims it.
RC19_NEEDS_LN="$(rc_needs_lineno "$RC19_WF/elixir.yml" elixir-gate)"
if [ -n "$RC19_NEEDS_LN" ]; then
  sed -i.bak "${RC19_NEEDS_LN}s/mix-prod-compile/mix-prod-compile-renamed/" \
    "$RC19_WF/elixir.yml" && rm -f "$RC19_WF/elixir.yml.bak"
fi
RC19_DANGLE_N="$(grep -c 'mix-prod-compile-renamed' "$RC19_WF/elixir.yml" || true)"
if [ -n "$RC19_NEEDS_LN" ] && [ "$RC19_DANGLE_N" -eq 1 ] \
   && ! diff -q "$REPO_ROOT/.github/workflows/elixir.yml" "$RC19_WF/elixir.yml" >/dev/null; then
  ok "the dangling-\`needs:\` mutation APPLIED: \`elixir-gate\`'s needs line (line $RC19_NEEDS_LN, found by job key) now names a job that does not exist, exactly once"
else
  bad "the dangling-\`needs:\` mutation did not apply (needs line '${RC19_NEEDS_LN:-<none>}', $RC19_DANGLE_N occurrence(s)) — the clause below would be reding on an UNMUTATED tree"
fi
if grep -q '^UNRESOLVED.*mix-prod-compile-renamed' <<<"$(rc_gate_report "$RC19_WF" "$SPEC" "$MERGE_GATES_DOC")"; then
  ok "…and a \`needs:\` entry naming no job is UNRESOLVED — a job rename refuses instead of shrinking the graph"
else
  bad "a dangling \`needs:\` entry was walked past in silence — the derivation fails open"
fi

# MUTATION 6 — the derivation reads the SPEC, not a list in this file. Drop
# `Elixir gate` from a copy of the spec and its upstreams must leave the target
# set; if they survive, they were typed here.
RC19_SPEC="$TMP/rc19-spec.json"
jq '.protection.required_status_checks.checks |= map(select(.context != "Elixir gate"))' "$SPEC" > "$RC19_SPEC"
if ! grep -qx 'mix-prod-compile' \
     <<<"$(rc_transitive_upstreams "$REPO_ROOT/.github/workflows" "$RC19_SPEC" | grep '^JOB' | cut -f2 | sort -u)"; then
  ok "…and dropping a context from the SPEC drops its upstreams — the required list is read, not hardcoded"
else
  bad "\`mix-prod-compile\` survived removing \`Elixir gate\` from the spec — the target set is typed into this file"
fi

# MUTATION 7 — THE VACUITY CONTROL FOR THE WIDENING (task-4f686b3c70162907).
# The widened scan came back CLEAN on its first run, over ~143 docs. A clean
# sweep is indistinguishable from a sweep that reads nothing, and this section's
# whole corpus grew by two orders of magnitude in one commit — so "0 hits" is
# not evidence until a planted overclaim in a NEWLY covered doc is shown to red.
#
# THE SPECIMEN DOC IS DERIVED, never named: the first agent-tier corpus member
# that is NOT merge-gates.md. If a future edit narrows the corpus back to the
# one file, `RC19_NEW` comes back empty and the first clause reds, so the
# narrowing cannot pass quietly as "still clean".
#
# THREE CLAUSES, because one proves nothing on its own:
#   (a) the doc is genuinely IN the widened scan set — coverage, asserted;
#   (b) a planted overclaim in a copy of it is REPORTED BY NAME — losability;
#   (c) the OLD corpus (merge-gates.md alone) does NOT report it — the widening
#       is what caught it, measured against the rival it replaced rather than
#       argued. Without (c), (b) would pass just as well before this commit.
RC19_NEW="$(awk -F'\t' '$1 == "agent" && $2 != "docs/ops/merge-gates.md" { print $2; exit }' <<<"$RC19_CORPUS")"
if [ -n "$RC19_NEW" ]; then
  ok "the widening covers a doc §19 could not see before: \`$RC19_NEW\` is agent-tier and in the scan set"
else
  bad "no agent-tier doc other than merge-gates.md is in the corpus — the widening has been narrowed back and the clauses below would be vacuous"
fi

RC19_NEW_CANARY="$TMP/rc19-new-doc-canary.md"
cp "$REPO_ROOT/${RC19_NEW:-docs/ops/merge-gates.md}" "$RC19_NEW_CANARY"
# The name is the derived target set's first member, so this sentence stays a
# lie about a genuinely blocking upstream whatever the graph does next.
RC19_NEW_TGT="$(rc_transitive_upstreams "$REPO_ROOT/.github/workflows" "$SPEC" | grep '^JOB' | cut -f2 | sort -u | grep -x 'mix-prod-compile' || true)"
[ -n "$RC19_NEW_TGT" ] || RC19_NEW_TGT="${RC19_TARGETS%% *}"
printf '\nFor the record, a red `%s` does not block merge on this repo.\n' "$RC19_NEW_TGT" >> "$RC19_NEW_CANARY"
RC19_NEW_OUT="$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC19_NEW_CANARY")"
if grep -q "^CLAIM	$RC19_NEW_TGT	" <<<"$RC19_NEW_OUT"; then
  ok "…and an overclaim planted in that newly covered doc is REPORTED by name (\`$RC19_NEW_TGT\`) — the widened corpus is readable, not decorative"
else
  bad "a planted overclaim in a newly covered doc was NOT reported — the widened scan is a sweep that can only pass:"
  printf '%s\n' "${RC19_NEW_OUT:-<empty>}" | sed 's/^/       /' >&2
fi

# (c) THE RIVAL: §19 AS IT SHIPPED YESTERDAY. Same planted sentence, same
# scanner, corpus of one — and it must MISS, or the widening bought nothing.
if [ -z "$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" "$MERGE_GATES_DOC")" ]; then
  ok "…and the single-file corpus this replaced reports nothing on that same tree — the widening is what catches it, measured against the rival"
else
  bad "the single-file rival also reported something — re-derive what the widening actually bought"
fi

# MUTATION 8 — THE OTHER DIRECTION, which is what keeps this section alive. The
# required contexts really ARE blocking, and docs say so constantly. A
# guard that reddened on a doc CORRECTLY stating a requirement would be disabled
# within a day, and the 184-hit charter measurement above is what that failure
# looks like at scale. A true sentence about a true blocking upstream must stay
# quiet.
RC19_TRUE="$TMP/rc19-true-statement.md"
printf 'A red `%s` reds `Elixir gate`, which is a required context, so it blocks the merge.\nThis is required to pass before anyone can merge.\n' "$RC19_NEW_TGT" > "$RC19_TRUE"
if [ -z "$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC19_TRUE")" ]; then
  ok "…and a doc CORRECTLY calling \`$RC19_NEW_TGT\` blocking stays quiet — the widened guard is not a filter on the word \"required\""
else
  bad "the guard reddened on a doc that states the requirement CORRECTLY — it has become a word filter and will be silenced:"
  printf '%s\n' "$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC19_TRUE")" | sed 's/^/       /' >&2
fi
