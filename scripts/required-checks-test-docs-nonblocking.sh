# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-docs-nonblocking.sh — §20 of scripts/required-checks.test.sh:
# merge-gates.md: checks that cannot block.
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
