# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-docs-nonblocking.sh — §20 of scripts/required-checks.test.sh, first half:
# merge-gates.md: checks that cannot block — the name sets, clauses 1–5.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-docs-nonblocking.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-docs-nonblocking.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-docs-nonblocking.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ── 20 ───────────────────────────────────────────────────────────────────────
# §19 reds when the page UNDERSTATES a gate. Nothing red when it OVERSTATED one,
# and on 2026-08-07 four checks that cannot stop a merge were listed on this page
# as checks a PR must clear: `plugin-node` ("the workflow is always present in
# the required-status list", contradicted by the same page 380 lines on),
# `vendored-assets` (under "A PR targeting `main` must clear:", no disclosure, in
# no aggregator's `needs:`), the `PR task gate self-test` job (item 7 reasoned
# ABOUT required names while implying the self-test carries one), and `doc-gates`
# (whose own spec files it S4 PATHS-FILTERED). §20 is §19's exact inverse, over
# the same three derived sets and the SAME RC_NONBLOCKING_RE: 19 reds on a
# disclosure that is FALSE, 20 reds on a disclosure that is MISSING.
#
# THREE CONSTRUCTION RULES, EACH LEARNED BY A MEASURED FAILURE:
#
# (i) THE NAME UNIVERSE MUST INCLUDE THE WORKFLOW-LEVEL `name:`, not only job ids
# and job `name:`s. The overstatements are made about WORKFLOWS: neither
# `vendored-assets` nor `plugin-node` is a job id or a job name anywhere in this
# tree (vendored-assets.yml's only job is `check` / "deploy.sh ↔ embedded asset
# in sync"), so with §19's two-source universe the two loudest instances are
# INVISIBLE and this section passes with three of the four standing. A clause
# below re-derives the universe from job sources alone and asserts both names are
# missing from it, so the third source cannot be dropped quietly.
#
# (ii) NAMING SCOPE IS THE HEADING TEXT; DISCLOSURE SCOPE IS THE SECTION BODY. A
# prototype that took names from the whole section body reported SEVEN names the
# page makes no claim about (`release`, `console-harness`, `gate-shape`,
# `sobelow`, `Security gate`, `mix-audit`, `Doc budgets + anchors` — all off
# ordinary prose under "Security gates" and "When to override"). Narrowing the
# NAMING scope to the heading — and, for a roster item, to its **bold** lead,
# which is how this page writes an assertion — took false positives to zero
# while keeping all four instances. The body still supplies the disclosure: a
# section that says anywhere in its body that a check cannot block is excused.
#
# (iii) THE CARDINALITY CLAUSE IS SENTENCE-SCOPED, NOT LINE-SCOPED. The offending
# phrase soft-wrapped — "…is one of the two\nrequired contexts" — so a line-
# scoped grep ran GREEN against the very page it exists to catch: §19's vacuous-
# green lesson recurring one clause over. The count itself is PARSED from
# `.github/required-checks.json`, never typed here; a clause below grows a copy
# of the spec to five contexts and watches the page's honest "four" get reported.
#
# THE STANDING COST, stated so the next wave fixes the sentence instead of
# silencing the section: a unit whose heading names a check that is neither
# required nor a transitive upstream is reported for ANY reason it is named,
# including item 7 — which is fundamentally about a check that IS required and
# earns its green from one disclosure clause about the self-test. Symmetrically,
# ONE disclosure anywhere in a body excuses every name in that heading: the unit,
# not the sentence, is the grain. Both are the price of a scope narrow enough to
# have zero false positives on a 700-line page.
#
# WHAT IT CANNOT DO: like §19 it is a phrase matcher. A check named only in prose
# the page never asserts about, or a disclosure written in a phrasing outside
# RC_NONBLOCKING_RE, is out of reach. And its window is merge-gates.md alone —
# `.github/workflows/required-checks-drift.yml:9-11` commits the same offence
# about its own `Required-check spec gate` and is not in scope (filed as
# cch-w49-bl-required-checks-drift-calls-its-own-job-blocking).
section "20. docs/ops/merge-gates.md never presents a check that CANNOT block as one a PR must clear"

# THE 2026-09-04 FLIP (same one §19's header records). Clause 5 and clause 7 both
# named a moving part in a string literal — clause 5 sed'd one sentence of
# merge-gates.md about `format`, clause 7 sed'd `elixir-gate`'s five-name
# `needs:` line. #15971 (15f3d9607a) rewrote the sentence AND appended `format`
# to the line, so both mutations stopped applying and both clauses reddened
# while proving nothing. Neither is typed any more: the DELETE specimen is
# derived from the graph crossed with the page, and the ADD anchor walks to the
# job key. A mutation that does not apply is now its own FAIL, said in those
# words, so the next flip reports "the mutation did not apply" instead of
# accusing the tree.

# The third name source §19 does not need and this section cannot work without.
rc20_workflow_names() { # <workflow-dir> -> `<file>\t<workflow name>`
  local f n
  for f in "$1"/*.yml; do
    [ -f "$f" ] || continue
    n="$(awk '/^name:[[:space:]]*/ { sub(/^name:[[:space:]]*/, ""); gsub(/^["'"'"']|["'"'"']$/, ""); print; exit }' "$f")"
    [ -n "$n" ] && printf '%s\t%s\n' "$(basename "$f")" "$n"
  done
}

# Every name a merge-gates.md heading could be ABOUT: §19's job ids and rendered
# job names, PLUS the workflow-level names.
rc20_all_names() { # <workflow-dir>
  { rc_all_job_names "$(rc_job_index "$1")"; rc20_workflow_names "$1" | cut -f2; } | sort -u
}

# Every name that CAN stop a merge: the required contexts themselves, the jobs
# they resolve to, those jobs' transitive upstreams, and the workflow-level name
# of each file that carries a required aggregator. All of it derived — the spec
# supplies the contexts, `.github/workflows/` supplies the graph.
rc20_blocking_names() { # <workflow-dir> <spec-json>
  local idx wfn ctx row rf rj rn rneeds
  idx="$(rc_job_index "$1")"
  wfn="$(rc20_workflow_names "$1")"
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    printf '%s\n' "$ctx"
    row="$(awk -F'\t' -v c="$ctx" '$3 == c { print; exit }' <<EOF
$idx
EOF
)"
    [ -n "$row" ] || continue
    IFS=$'\t' read -r rf rj rn rneeds <<<"$row"
    printf '%s\n' "$rj"
    if [ -n "$rn" ] && ! grep -q '\${{' <<<"$rn"; then printf '%s\n' "$rn"; fi
    awk -F'\t' -v f="$rf" '$1 == f { print $2 }' <<EOF
$wfn
EOF
    rc_walk_needs "$idx" "$rf" "$rneeds" | grep '^JOB' | cut -f2 || true
  done <<EOF
$(jq -r '.protection.required_status_checks.checks[].context' "$2")
EOF
}

# <doc> <all-names> <blocking-names> [naming-scope: heading|body]
# -> `OVER<TAB><name><TAB><kind><TAB><excerpt>`
rc20_overstatements() {
  awk -v allf="$2" -v blkf="$3" -v neg="$RC_NONBLOCKING_RE" -v scope="${4:-heading}" '
    function trunc(s) { gsub(/[[:space:]]+/, " ", s); return (length(s) > 110 ? substr(s, 1, 107) "…" : s) }
    # A roster item asserts in its **bold** lead, exactly as a section asserts in
    # its heading; the rest of the item is prose about the mechanism.
    function bolds(t,   out) {
      out = ""
      while (match(t, /\*\*[^*]+\*\*/)) {
        out = out " " substr(t, RSTART + 2, RLENGTH - 4)
        t = substr(t, RSTART + RLENGTH)
      }
      return out
    }
    function consider(naming, body, kind,   k, nm) {
      gsub(/[[:space:]]+/, " ", naming)
      gsub(/[[:space:]]+/, " ", body)
      if (scope == "body") naming = body
      for (k = 1; k <= na; k++) {
        nm = ALL[k]
        if (nm in BLK) continue
        if (nm in SEEN) continue
        # Backticked is the page convention; a BARE hyphenated name is matched
        # too (`doc-gates`, `vendored-assets` appear unbackticked in headings),
        # never a bare English word, and never inside a path or a filename.
        if (index(naming, "`" nm "`") == 0) {
          if (nm !~ /^[a-z0-9]+(-[a-z0-9]+)+$/) continue
          if (naming !~ ("(^|[^A-Za-z0-9`_/.-])" nm "([^A-Za-z0-9`_/.-]|$)")) continue
        }
        if (body ~ neg) continue
        SEEN[nm] = 1
        print "OVER\t" nm "\t" kind "\t" trunc(naming)
      }
    }
    BEGIN {
      while ((getline l < allf) > 0) if (l != "") ALL[++na] = l
      while ((getline l < blkf) > 0) if (l != "") BLK[l] = 1
    }
    { line[++n] = $0 }
    END {
      f = 0
      for (i = 1; i <= n; i++) {
        if (line[i] ~ /^[[:space:]]*```/) { f = !f; masked[i] = 1; continue }
        masked[i] = f
      }
      # 1. the roster under the page assertive stem
      start = 0
      for (i = 1; i <= n; i++) if (!masked[i] && line[i] ~ /must clear:[[:space:]]*$/) { start = i; break }
      if (start == 0)
        print "UNRESOLVED\tthe assertive stem (\"A PR targeting `main` must clear:\") is not on the page — the roster scope resolved to nothing"
      else {
        item = ""
        for (i = start + 1; i <= n; i++) {
          if (masked[i]) continue
          s = line[i]
          if (s ~ /^[[:space:]]*$/) continue
          if (s ~ /^#/) break
          if (s ~ /^[0-9]+\.[[:space:]]/) { if (item != "") consider(bolds(item), item, "roster item"); item = s; continue }
          if (s ~ /^[[:space:]]/) { if (item != "") item = item " " s; continue }
          break
        }
        if (item != "") consider(bolds(item), item, "roster item")
      }
      # 2. headings — naming scope is the heading TEXT, disclosure scope is the
      #    body down to the next heading of the same or higher level
      for (i = 1; i <= n; i++) {
        if (masked[i]) continue
        if (line[i] !~ /^#+[[:space:]]/) continue
        h = line[i]; sub(/[^#].*$/, "", h); lvl = length(h)
        head = line[i]; sub(/^#+[[:space:]]*/, "", head)
        body = ""
        for (j = i + 1; j <= n; j++) {
          if (!masked[j] && line[j] ~ /^#+[[:space:]]/) {
            hh = line[j]; sub(/[^#].*$/, "", hh)
            if (length(hh) <= lvl) break
          }
          body = body " " line[j]
        }
        consider(head, body, "heading")
      }
      # 3. any block that labels its subject `(blocking)`
      blk = ""
      for (i = 1; i <= n + 1; i++) {
        if (i <= n && !masked[i] && line[i] !~ /^[[:space:]]*$/) { blk = blk " " line[i]; continue }
        if (blk != "") { if (index(blk, "(blocking)") > 0) consider(bolds(blk), blk, "(blocking) label"); blk = "" }
      }
    }
  ' "$1"
}

rc20_count_word() { # <n>
  case "$1" in
    1) echo one ;; 2) echo two ;; 3) echo three ;; 4) echo four ;; 5) echo five ;;
    6) echo six ;; 7) echo seven ;; 8) echo eight ;; 9) echo nine ;; 10) echo ten ;;
    *) echo "$1" ;;
  esac
}

# SENTENCE-scoped: the phrase this exists to catch wraps between "the two" and
# "required contexts". `one of the` is stripped first — it is an idiom, not a
# count — and the number must sit directly against the noun, so a sentence that
# merely contains a digit and the words "required contexts" is not a claim.
rc20_cardinality_claims() { # <doc> <n> <word>
  awk -v want="$2" -v word="$3" '
    function trunc(s) { gsub(/[[:space:]]+/, " ", s); return (length(s) > 110 ? substr(s, 1, 107) "…" : s) }
    function flush(   u, m, parts, i, s, t, num) {
      if (unit == "") return
      u = unit; unit = ""
      gsub(/[[:space:]]+/, " ", u)
      m = split(u, parts, /[.!?] +/)
      for (i = 1; i <= m; i++) {
        s = parts[i]; t = s
        gsub(/[*`_]/, "", t)
        gsub(/one of the /, "", t)
        if (t !~ /(required contexts?|contexts? (are|is) required)/) continue
        if (match(t, /(zero|one|two|three|four|five|six|seven|eight|nine|ten|[0-9]+) +(required contexts?|contexts? (are|is) required)/)) {
          num = substr(t, RSTART, RLENGTH); sub(/ .*$/, "", num)
          if (num != want && num != word) print "COUNT\t" num "\t" trunc(s)
        }
      }
    }
    /^[[:space:]]*```/ { flush(); fence = !fence; next }
    fence { next }
    /^[[:space:]]*$/ { flush(); next }
    /^#/ { flush(); next }
    /^[[:space:]]*([-*+][[:space:]]|[0-9]+\.[[:space:]])/ { flush() }
    { unit = (unit == "" ? $0 : unit " " $0) }
    END { flush() }
  ' "$1"
}

RC20_ALL="$TMP/rc20-all.txt"
RC20_BLK="$TMP/rc20-blk.txt"
rc20_all_names "$REPO_ROOT/.github/workflows" > "$RC20_ALL"
rc20_blocking_names "$REPO_ROOT/.github/workflows" "$SPEC" | sort -u > "$RC20_BLK"

# CLAUSE 1 — the name universe really is three-sourced, and the third source is
# load-bearing rather than decorative.
RC20_JOBS_ONLY="$(rc_all_job_names "$(rc_job_index "$REPO_ROOT/.github/workflows")" | sort -u)"
if grep -qx 'vendored-assets' "$RC20_ALL" && grep -qx 'plugin-node' "$RC20_ALL" \
   && ! grep -qx 'vendored-assets' <<<"$RC20_JOBS_ONLY" && ! grep -qx 'plugin-node' <<<"$RC20_JOBS_ONLY"; then
  ok "the name universe includes WORKFLOW-level \`name:\` — \`vendored-assets\` and \`plugin-node\` are names ONLY that source reaches (job ids + job names alone do not contain them)"
else
  bad "the workflow-level name source is missing or redundant — without it the two loudest overstatements are invisible to this section"
fi

# CLAUSE 2 — the blocking set is derived, and it is not empty.
if [ -s "$RC20_BLK" ] && grep -qx 'Elixir gate' "$RC20_BLK" && grep -qx 'mix-prod-compile' "$RC20_BLK" \
   && grep -qx 'elixir' "$RC20_BLK"; then
  ok "derived what CAN block from source: $(wc -l < "$RC20_BLK" | tr -d ' ') names — required contexts, their jobs, their transitive upstreams, and the workflows that carry them"
else
  bad "the blocking set did not derive — every name would look non-blocking and the section would red on the whole page"
fi

# CLAUSE 3 — the page itself.
RC20_OUT="$(rc20_overstatements "$MERGE_GATES_DOC" "$RC20_ALL" "$RC20_BLK")"
if [ -z "$RC20_OUT" ]; then
  ok "merge-gates.md presents no check as one a PR must clear that is neither required, transitively upstream of a required context, nor disclosed as non-blocking"
else
  bad "merge-gates.md tells a reader a PR must clear a check that cannot stop a merge:"
  printf '%s\n' "$RC20_OUT" | sed 's/^/       /' >&2
fi

# THE CANARY — the four sentences as they stood on `main` before this commit,
# copied verbatim rather than paraphrased, so the proof is that the section
# catches what was actually there. It is its own file, never an append: a run
# against the whole page could score its hits somewhere else and look competent.
RC20_CANARY="$TMP/rc20-canary.md"
cat > "$RC20_CANARY" <<'MD'
A PR targeting `main` must clear:

5. **`plugin-node` CI job** — `.github/workflows/plugin-node.yml`. Discovers
   plugins under `api/priv/plugins/` whose `plugin.json` declares a top-level
   `"node"` object and runs `npm ci` + lint + typecheck per plugin. Emits a
   no-op success when no plugin declares Node, so the workflow is always
   present in the required-status list.
6. **`vendored-assets` CI job** — `.github/workflows/vendored-assets.yml`,
   path-triggered on `deploy.sh` / `internal/cli/setup/assets/**`. Runs
   `make cli-assets-check` so the go:embedded deploy.sh copy can never drift
   from the root copy again (it diverged both ways on main, fixed 2026-07-02).
   Edit the ROOT deploy.sh, then `make cli-assets-sync`.

7. **`pr-task-gate` CI job** — `.github/workflows/pr-task-gate.yml`. The pure
   ledger decision is the unit-tested `scripts/pr-task-gate.sh`
   (`bash scripts/pr-task-gate.test.sh`, hermetic, and run in CI by this same
   workflow's **`PR task gate self-test`** job — deliberately not in
   `shell-harnesses.yml`, which is paths-filtered and so can never carry a
   required name); the workflow only plumbs PR context in.

## Documentation review rules (doc-gates)

`doc-gates` is a single job (`Doc budgets + anchors`) whose name badly
undersells it: it runs **17 steps labelled `(blocking)`** plus 6 `(tripwire)`
self-tests that prove a scanner still reds on a planted defect.

**This gate is now BINDING** — `PR references an active task` is one of the two
required contexts live on `main` (2026-07-28; see *Pre-merge gates*).
MD
RC20_CANARY_OUT="$(rc20_overstatements "$RC20_CANARY" "$RC20_ALL" "$RC20_BLK")"

# CLAUSE 4 — mutation-proven able to fail, on every instance at once.
# A canary name that NO workflow publishes any more cannot be reported by a
# section whose name universe is derived from the workflow tree — that is the
# section working, not missing. `PR task gate self-test` left the tree on
# 2026-12-06 (task-71872f03e2739f61: it is a step of pr-meta.yml's `PR meta
# gates` now), so it is skipped BY THE SAME DERIVATION, never by a typed list,
# and the clause still demands at least three live names fire.
RC20_MISSED=""
RC20_FIRED=0
for nm in 'plugin-node' 'vendored-assets' 'PR task gate self-test' 'doc-gates'; do
  grep -qxF "$nm" "$RC20_ALL" || continue
  if grep -q "^OVER	$nm	" <<<"$RC20_CANARY_OUT"; then RC20_FIRED=$((RC20_FIRED + 1)); else RC20_MISSED="$RC20_MISSED $nm"; fi
done
if [ -z "$RC20_MISSED" ] && [ "$RC20_FIRED" -ge 3 ]; then
  ok "…and it FIRES, BY NAME, on every retired claim put back verbatim whose name the workflow tree still publishes ($RC20_FIRED of plugin-node, vendored-assets, PR task gate self-test, doc-gates)"
else
  bad "the canary put back the pre-fix sentences and this section missed:$RC20_MISSED"
  printf '%s\n' "$RC20_CANARY_OUT" | sed 's/^/       /' >&2
fi

# CLAUSE 5 — DELETE. A genuinely advisory job that this page lists as one a PR
# must clear is saved from the report by ONE thing: its disclosure. Strip it from
# a copy and the name must appear. The green on that roster item is therefore
# earned by the sentence, not by blindness.
#
# THE SPECIMEN IS DERIVED, TWICE OVER, AND THAT IS THE 2026-09-04 LESSON. It used
# to be `format`, with the mutation a `sed` on one typed sentence. #15971 made
# `format` blocking (so it can never be reported here again) AND rewrote that
# exact sentence, so the sed matched nothing and the clause reddened on a correct
# tree. Now: `rc_advisory_specimen` supplies the jobs that CANNOT block, and
# `rc20_disclosure_saved` asks the section itself which of them the live page
# would report if its disclosure vanished. Nothing about the page's wording is
# typed here.
#
# THE MUTATION IS A REPLACEMENT, NOT A PHRASE EDIT, on purpose: merge-gates.md
# soft-wraps, so a disclosure ("**Advisory\n only**") routinely straddles two
# physical lines and no line-scoped sed can reliably remove it. The whole roster
# item is replaced by a disclosure-FREE item naming the same job, which is
# exactly the drift being guarded against.

# The names the live page would report if the disclosure regex matched nothing —
# i.e. the names a disclosure is currently saving.
# SUBSHELL, not a `VAR=x func` prefix: bash keeps such an assignment after a
# FUNCTION call (unlike a command), which would silently disarm the disclosure
# regex for every clause below it.
rc20_disclosure_saved() { # <doc> <all-names> <blocking-names>
  ( RC_NONBLOCKING_RE='RC20_DISCLOSURE_REGEX_THAT_MATCHES_NOTHING'
    rc20_overstatements "$1" "$2" "$3" ) | grep '^OVER' | cut -f2
}

# Replace <name>'s numbered roster item with a disclosure-free one. Range is
# found by the item's own numbering, never by line number.
rc20_strip_disclosure() { # <doc> <name> <out>
  awk -v nm="$2" '
    BEGIN { inside = 0; done = 0 }
    /^[0-9]+\.[[:space:]]/ {
      if (inside) { inside = 0 }
      if (!done && index($0, "`" nm "`") > 0) {
        num = $0; sub(/\..*$/, "", num)
        print num ". **`" nm "` CI job** — see `.github/workflows/`."
        inside = 1; done = 1; next
      }
      print; next
    }
    inside && /^[[:space:]]/ { next }
    inside && /^[[:space:]]*$/ { inside = 0; print; next }
    inside { inside = 0 }
    { print }
  ' "$1" > "$3"
}

# Same SIGPIPE rule as §19: no `| head -1` under `pipefail`.
RC20_ADV_SAVED_ALL="$(comm -12 \
  <(rc_advisory_specimen "$REPO_ROOT/.github/workflows" "$SPEC" "$MERGE_GATES_DOC" | sort -u) \
  <(rc20_disclosure_saved "$MERGE_GATES_DOC" "$RC20_ALL" "$RC20_BLK" | sort -u))"
# FALLBACK (2026-12-06, task-71872f03e2739f61): the continue-on-error specimen
# was `reland-check`, whose job is now steps of pr-meta.yml's `PR meta gates`.
# A job outside every required context's transitive closure cannot block
# either, continue-on-error or not, so when no continue-on-error job is on the
# roster the specimen is the first name that is DERIVED non-blocking (the
# name universe minus what can block) and saved by its disclosure.
# Only a name on a NUMBERED roster item qualifies: that is the unit the strip
# below replaces.
if [ -z "$RC20_ADV_SAVED_ALL" ]; then
  while IFS= read -r rc20c; do
    [ -n "$rc20c" ] || continue
    if grep -qF -- "\`$rc20c\`" <<<"$(grep -E '^[0-9]+\.[[:space:]]' "$MERGE_GATES_DOC")"; then
      RC20_ADV_SAVED_ALL="$rc20c"; break
    fi
  done <<<"$(comm -12 \
    <(comm -23 <(sort -u "$RC20_ALL") <(sort -u "$RC20_BLK")) \
    <(rc20_disclosure_saved "$MERGE_GATES_DOC" "$RC20_ALL" "$RC20_BLK" | sort -u))"
fi
RC20_ADV_SAVED="${RC20_ADV_SAVED_ALL%%$'\n'*}"
if [ -n "$RC20_ADV_SAVED" ]; then
  ok "derived the DELETE specimen: \`$RC20_ADV_SAVED\` is on the must-clear roster, carries continue-on-error, is in no required aggregator's needs, and is reported the moment its disclosure stops matching"
else
  bad "no roster item names a genuinely advisory job whose disclosure is load-bearing — clause 5 has nothing to mutate and would pass by having nothing to test"
fi
RC20_DEL="$TMP/rc20-nodisclosure.md"
rc20_strip_disclosure "$MERGE_GATES_DOC" "$RC20_ADV_SAVED" "$RC20_DEL"
RC20_DEL_ITEM_N="$(grep -cF "**\`$RC20_ADV_SAVED\` CI job** — see \`.github/workflows/\`." "$RC20_DEL" || true)"
if [ "$RC20_DEL_ITEM_N" -eq 1 ] && ! diff -q "$MERGE_GATES_DOC" "$RC20_DEL" >/dev/null \
   && ! grep -qE "$RC_NONBLOCKING_RE" <<<"$(grep -F "\`$RC20_ADV_SAVED\` CI job" "$RC20_DEL")"; then
  ok "the DELETE mutation APPLIED: \`$RC20_ADV_SAVED\`'s roster item is replaced EXACTLY ONCE by a disclosure-free item that still names it"
else
  bad "the disclosure-strip did not apply ($RC20_DEL_ITEM_N replacement(s)) — the clause below would be reding on an unmutated page"
fi
RC20_DEL_OUT="$(rc20_overstatements "$RC20_DEL" "$RC20_ALL" "$RC20_BLK")"
if grep -q "^OVER	$RC20_ADV_SAVED	" <<<"$RC20_DEL_OUT" && ! grep -q "^OVER	$RC20_ADV_SAVED	" <<<"$RC20_OUT"; then
  ok "…and DELETING \`$RC20_ADV_SAVED\`'s disclosure reds it by name, while the unmutated page does not report it at all — the disclosure is what earns the green"
else
  bad "removing the \`$RC20_ADV_SAVED\` disclosure changed nothing (or \`$RC20_ADV_SAVED\` was already reported) — the section is not reading the disclosure:"
  printf '%s\n' "$RC20_DEL_OUT" | sed 's/^/       /' >&2
fi
