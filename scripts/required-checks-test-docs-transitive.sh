# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-docs-transitive.sh — §19 of scripts/required-checks.test.sh:
# merge-gates.md: transitive upstreams of a required aggregator.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-docs-transitive.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-docs-transitive.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-docs-transitive.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "19. docs/ops/merge-gates.md never calls a TRANSITIVE UPSTREAM of a required aggregator non-blocking"

# THE DEFECT THIS CLAUSE EXISTS FOR. Two canonical artifacts disagreed about the
# same two check names. `.github/required-checks.json` files `mix-prod-compile`
# and `validation-perf` under "S3 SUBSUMED: an upstream `needs` of a required
# aggregator — the aggregator already fails when it fails". docs/ops/merge-gates.md
# — canonical-for: merge-gates, the page an agent actually reads before pushing —
# said they "do not block". The spec is right: elixir.yml:667 declares
# `needs: [changes, mix-test, mix-prod-compile, validation-perf, path-escape]`
# and the aggregator's Decide body fails closed over every upstream result, so a
# red in either one reds `Elixir gate`, which is one of the required
# contexts under `enforce_admins: true`.
#
# WHY A GUARD AND NOT JUST A COMMIT. The doc was not wrong about topology it
# never mentioned; it was wrong about a CONSEQUENCE, and a consequence drifts
# back the moment someone adds a job to `needs:` and describes it here from
# memory. So the two lists are DERIVED, never typed: the aggregators' `needs:`
# come out of `.github/workflows/`, the required contexts out of
# `.github/required-checks.json`. Editing either one re-aims the guard.
#
# THREE CLASSES, AND THE GUARD MUST NOT COLLAPSE THEM. Some jobs really ARE
# advisory — `continue-on-error: true`, and deliberately NOT in any required
# aggregator's `needs:` — so a guard that simply deleted every "do not block"
# sentence would ship a NEW lie about those. The guard therefore reds only on a
# name that is a transitive upstream, which is what forces the doc to make the
# split rather than to soften the wording.
#
# THE 2026-09-04 FLIP, AND WHY THE SPECIMEN IS NOW DERIVED. Until #15971
# (15f3d9607a, task-e31b816b4b416db6) this section and §20 named `format` as
# THE canonical advisory specimen, typed into both the mutation below and §20's
# clause 5. That PR dropped `format`'s `continue-on-error` and put it in
# `elixir-gate`'s `needs:` — diff-scoped, but a real blocking upstream — and
# rewrote merge-gates.md's format disclosure. Both typed premises flipped at
# once, so five assertions across §19/§20 went red on a CORRECT tree and main's
# `Required-check spec gate` stayed red for twelve hours (run 33907498184,
# b2529b02c, "239 passed, 5 failed"; the run on 68d85542e twelve hours earlier
# was green). NOTHING here names a specimen any more: `rc_advisory_specimen`
# derives one from the live graph and `rc_doc_disclosure_specimen` picks the one
# merge-gates.md actually discloses, and if the tree ever runs out of advisory
# jobs the fixture PLANTS one. The next job that changes class re-aims this
# section instead of reddening main.
#
# SENTENCE-SCOPED, NOT LINE-SCOPED, AND THIS IS MEASURED. merge-gates.md soft-
# wraps its prose at ~78 columns, so a subject and its predicate routinely sit on
# different physical lines: the fixed sentence at the head of item 4 spans four.
# A line-scoped prototype run against this file found ONE of THREE promises — a
# vacuous green inside the suite written to attack vacuous greens. Mutation 3
# below runs the line-scoped rival on a specimen and proves it misses.
#
# THE UNIT IS A MARKDOWN BLOCK (paragraph, list item, heading), split into
# sentences on `. ` / `! ` / `? `. Within a unit the guard carries the SUBJECT
# forward, because "…nothing mechanically enforces it" — the second false
# sentence fixed in this commit — names no job at all; its subject is the
# `validation-perf` heading two sentences earlier. Carry applies ONLY when the
# sentence names no job whatsoever: a sentence that names `format` is a sentence
# about `format`, not about whatever the item started with, which is exactly the
# false positive that killed the naive version on item 2.
#
# NAMES ARE MATCHED BACKTICKED, deliberately. Job ids in this tree include
# `test`, `compile` and `changes`; matching those as bare words would red on
# ordinary English. The doc's own convention is a backticked job id or a
# backticked rendered check name, and a name written without backticks is out of
# reach — stated here rather than discovered later.
#
# THE STANDING COST, so nobody discovers it as a surprise and silences the
# section: a sentence that MENTIONS a blocking job while denying about a
# different one is reported. Measured on the pre-fix doc — item 2's "It was
# split out of `mix-test` … but today a red `format` check does not block merge"
# came back as a CLAIM against `mix-test`, and the fix is to end the sentence
# after the clause about `mix-test` (which is what the shipped item 2 does).
# That is a fair price rather than a defect: a sentence carrying both a blocking
# and a non-blocking subject is genuinely ambiguous to a reader too.
#
# WHAT IT CANNOT DO: it is a phrase matcher, not a reader. A fresh paraphrase
# ("`validation-perf` is a courtesy signal") walks straight through it, the same
# limit §18 records for its census. It closes the SHAPE that was actually
# present, and reds when that shape returns.
MERGE_GATES_DOC="$REPO_ROOT/docs/ops/merge-gates.md"

# `<file>\t<job id>\t<name: template>\t<needs csv>` for every job in a workflow
# directory. Independent of required-checks-generate.sh's own index ON PURPOSE:
# a guard that shared the generator's parser would inherit its blind spots and
# could only ever agree with it.
rc_job_index() { # <workflow-dir>
  local dir="$1" f
  for f in "$dir"/*.yml; do
    [ -f "$f" ] || continue
    awk -v file="$(basename "$f")" '
      BEGIN { injobs = 0; job = ""; jname = ""; needs = ""; inneeds = 0 }
      function flush() { if (job != "") print file "\t" job "\t" jname "\t" needs }
      /^jobs:[[:space:]]*$/ { injobs = 1; next }
      injobs && /^[^[:space:]#]/ { flush(); job = ""; jname = ""; needs = ""; injobs = 0; next }
      injobs && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ {
        flush()
        j = $0; sub(/^  /, "", j); sub(/:.*$/, "", j)
        job = j; jname = ""; needs = ""; inneeds = 0; next
      }
      injobs && job != "" {
        if ($0 ~ /^    name:/) {
          v = $0; sub(/^    name:[[:space:]]*/, "", v)
          gsub(/^["'"'"']|["'"'"']$/, "", v); jname = v; next
        }
        if ($0 ~ /^    needs:[[:space:]]*\[/) {
          v = $0; sub(/^    needs:[[:space:]]*\[/, "", v); sub(/\].*$/, "", v)
          gsub(/[[:space:]]/, "", v); needs = v; inneeds = 0; next
        }
        if ($0 ~ /^    needs:[[:space:]]*$/) { inneeds = 1; next }
        if (inneeds && $0 ~ /^      - /) {
          v = $0; sub(/^      - /, "", v); gsub(/[[:space:]]/, "", v)
          needs = (needs == "" ? v : needs "," v); next
        }
        if (inneeds && $0 !~ /^      /) { inneeds = 0 }
      }
      END { flush() }
    ' "$f"
  done
}

# Every name a merge-gates.md sentence could be ABOUT: job ids plus the rendered
# `name:` of any job whose template interpolates nothing.
rc_all_job_names() { # <index>
  local f j n rest
  while IFS=$'\t' read -r f j n rest; do
    [ -n "$j" ] || continue
    printf '%s\n' "$j"
    if [ -n "$n" ] && ! grep -q '\${{' <<<"$n"; then printf '%s\n' "$n"; fi
  done <<EOF
$1
EOF
}

# Walk one aggregator's `needs:` transitively, emitting `JOB<TAB><name>` for each
# upstream. A `needs:` entry naming a job that does not exist in that workflow is
# `UNRESOLVED` — the guard FAILS on it rather than quietly walking a shorter
# graph, because a rename that outruns this file must refuse, not pass.
rc_walk_needs() { # <index> <file> <needs-csv>
  local idx="$1" file="$2" queue="$3" seen="" cur rest row rf rj rn rneeds
  while [ -n "$queue" ]; do
    cur="${queue%%,*}"; rest="${queue#*,}"
    [ "$rest" = "$queue" ] && rest=""
    queue="$rest"
    [ -n "$cur" ] || continue
    case ",$seen," in *",$cur,"*) continue ;; esac
    seen="$seen,$cur"
    row="$(awk -F'\t' -v f="$file" -v j="$cur" '$1 == f && $2 == j { print; exit }' <<EOF
$idx
EOF
)"
    if [ -z "$row" ]; then
      printf 'UNRESOLVED\t%s declares `needs: %s`, which is not a job in that workflow\n' "$file" "$cur"
      continue
    fi
    IFS=$'\t' read -r rf rj rn rneeds <<<"$row"
    printf 'JOB\t%s\n' "$rj"
    if [ -n "$rn" ] && ! grep -q '\${{' <<<"$rn"; then printf 'JOB\t%s\n' "$rn"; fi
    [ -n "$rneeds" ] && queue="${queue:+$queue,}$rneeds"
  done
}

# The required contexts, resolved to jobs, expanded to their transitive
# upstreams. A required context matching no job `name:` is UNRESOLVED — the same
# refusal: an aggregator someone renamed must red here, never silently vanish
# from the guard's scope taking its whole upstream set with it.
rc_transitive_upstreams() { # <workflow-dir> <spec-json>
  local idx ctx row rf rj rn rneeds
  idx="$(rc_job_index "$1")"
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    row="$(awk -F'\t' -v c="$ctx" '$3 == c { print; exit }' <<EOF
$idx
EOF
)"
    if [ -z "$row" ]; then
      printf 'UNRESOLVED\trequired context `%s` matches no job `name:` under %s\n' "$ctx" "$1"
      continue
    fi
    IFS=$'\t' read -r rf rj rn rneeds <<<"$row"
    rc_walk_needs "$idx" "$rf" "$rneeds"
  done <<EOF
$(jq -r '.protection.required_status_checks.checks[].context' "$2")
EOF
}

# The phrasings that assert a check cannot stop a merge. Narrow on purpose:
# bare "advisory" is NOT here — merge-gates.md uses the word correctly about
# `format` and about the shape of an advisory job, and matching it would red a
# truth (the same reasoning §18 applies to `no rulesets`).
RC_NONBLOCKING_RE='do(es)? not block|do not block|don.t block|never blocks?|not blocking|non-blocking|cannot block|unable to block|do(es)? not gate|nothing mechanically enforces|nothing enforces|is advisory|are advisory|purely advisory|merely advisory|advisory only|is not required to pass|does not stop a merge|cannot stop a merge'

# <doc> <all-names-file> <target-names-file> -> `CLAIM<TAB><name><TAB><sentence>`
rc_nonblocking_claims() {
  awk -v allf="$2" -v tgtf="$3" -v neg="$RC_NONBLOCKING_RE" '
    function trunc(s) { return (length(s) > 120 ? substr(s, 1, 117) "…" : s) }
    function flush(   u, n, parts, i, s, k, named, nnamed, hit, m) {
      if (unit == "") return
      u = unit; unit = ""
      gsub(/[[:space:]]+/, " ", u)
      n = split(u, parts, /[.!?] +/)
      for (i = 1; i <= n; i++) {
        s = parts[i]
        nnamed = 0
        for (k = 1; k <= na; k++) if (index(s, "`" ALL[k] "`") > 0) {
          named[++nnamed] = ALL[k]
          carry[++nc] = ALL[k]
        }
        if (s ~ neg) {
          if (nnamed > 0) {
            for (k = 1; k <= nnamed; k++) if (named[k] in TGT) print "CLAIM\t" named[k] "\t" trunc(s)
          } else {
            for (k = 1; k <= nc; k++) if (carry[k] in TGT) print "CLAIM\t" carry[k] "\t" trunc(s)
          }
        }
        for (k = 1; k <= nnamed; k++) delete named[k]
      }
      for (k = 1; k <= nc; k++) delete carry[k]
      nc = 0
    }
    BEGIN {
      while ((getline l < allf) > 0) if (l != "") ALL[++na] = l
      while ((getline l < tgtf) > 0) if (l != "") TGT[l] = 1
      fence = 0; unit = ""; nc = 0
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

# One driver, pointed at a workflow dir / spec / doc, so every mutation below
# re-runs the SAME code path rather than a look-alike.
#
# VARIADIC IN THE DOC, AND THE DERIVATION IS HOISTED OUT OF THE LOOP. The corpus
# is now every doc the doc contract governs (~143 files), not one; re-deriving
# the upstream graph per file cost ~2.5s each and the measurement run took over
# ten minutes before the hoist and 18s after. The reports are ORDERED per doc and
# each CLAIM carries its file as a TRAILING field, so the existing
# `^CLAIM<TAB><name><TAB>` greps in the mutations below keep matching unchanged.
rc_gate_report() { # <workflow-dir> <spec-json> <doc>...
  local up all tgt wfdir spec d
  wfdir="$1"; spec="$2"; shift 2
  up="$(rc_transitive_upstreams "$wfdir" "$spec")"
  grep '^UNRESOLVED' <<<"$up" || true
  all="$TMP/rc19-all.txt"; tgt="$TMP/rc19-tgt.txt"
  rc_all_job_names "$(rc_job_index "$wfdir")" | sort -u > "$all"
  grep '^JOB' <<<"$up" | cut -f2 | sort -u > "$tgt"
  [ -s "$tgt" ] || printf 'UNRESOLVED\tno required aggregator resolved to a single upstream job — the derivation produced an empty target set\n'
  for d in "$@"; do
    [ -f "$d" ] || { printf 'UNRESOLVED\tcorpus member %s does not exist\n' "$d"; continue; }
    rc_nonblocking_claims "$d" "$all" "$tgt" \
      | awk -F'\t' -v f="$d" 'BEGIN { OFS = "\t" } { print $0, f }'
  done
}

# Job ids carrying a JOB-LEVEL `continue-on-error: true`. Step-level ones are
# out of scope on purpose: they do not change `needs.<job>.result`, which is the
# whole mechanism this class is about (elixir.yml's format guard STEP is exactly
# that case and must not be mistaken for the job).
rc_coe_jobs() { # <workflow-dir>
  local f
  for f in "$1"/*.yml; do
    [ -f "$f" ] || continue
    awk '
      BEGIN { injobs = 0; job = "" }
      /^jobs:[[:space:]]*$/ { injobs = 1; next }
      injobs && /^[^[:space:]#]/ { job = ""; injobs = 0; next }
      injobs && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ {
        j = $0; sub(/^  /, "", j); sub(/:.*$/, "", j); job = j; next
      }
      # A TRAILING COMMENT IS THE COMMON SHAPE, not the exception:
      # reland-check.yml writes `continue-on-error: true # advisory — report,
      # never block`, and an end-anchored `true$` dropped it silently — measured,
      # the derived candidate list came back one job short and §20 clause 5 had
      # nothing to mutate.
      injobs && job != "" && /^    continue-on-error:[[:space:]]*true([[:space:]]*#.*)?[[:space:]]*$/ { print job }
    ' "$f"
  done | sort -u
}

# THE SPECIMEN, DERIVED. Every `continue-on-error: true` job that is neither a
# required context nor a transitive upstream of one — i.e. every job the doc may
# honestly call non-blocking. Emitted sorted, so the pick below is deterministic
# and a reader can reproduce it with two greps.
rc_advisory_specimen() { # <workflow-dir> <spec-json> [must-appear-in-doc]
  local tgt doc j
  tgt="$( { rc_transitive_upstreams "$1" "$2" | grep '^JOB' | cut -f2
            jq -r '.protection.required_status_checks.checks[].context' "$2"; } | sort -u )"
  doc="${3:-}"
  while IFS= read -r j; do
    [ -n "$j" ] || continue
    if grep -qxF "$j" <<EOF
$tgt
EOF
    then continue; fi
    if [ -n "$doc" ] && ! grep -qF "\`$j\`" "$doc"; then continue; fi
    printf '%s\n' "$j"
  done <<EOF
$(rc_coe_jobs "$1")
EOF
}

# The `needs:` line of the job that publishes a required context, BY JOB KEY —
# never by its current contents. #15971 appended one entry to `elixir-gate`'s
# list and three mutations below, each `sed`-anchored on the five-name line,
# silently stopped applying. An anchor that reads the job key survives the next
# append.
rc_needs_lineno() { # <workflow-file> <job-key>
  awk -v key="  $2:" '
    $0 == key { inj = 1; next }
    inj && /^  [A-Za-z0-9_.-]+:[[:space:]]*$/ { exit }
    inj && /^    needs:[[:space:]]*\[/ { print NR; exit }
  ' "$1"
}

# ── THE CORPUS, AS A PREDICATE (task-4f686b3c70162907) ───────────────────────
#
# WHAT IT WAS. One file: docs/ops/merge-gates.md, the `canonical-for` owner. A
# false "does not block" sentence about a blocking upstream was caught there and
# NOWHERE ELSE — a card, docs/setup/*, the router, any of them could carry the
# same inversion unwatched, and an agent is just as likely to read it there.
#
# WHY NOT A LIST OF FILENAMES. The enumeration would be a snapshot: it goes
# stale the instant someone adds a doc, and a guard that silently stops covering
# new material is the SAME defect class this section exists to catch. So the
# corpus is derived.
#
# THE PREDICATE, AND WHY THIS ONE. It is the doc contract's own jurisdiction,
# read from the contract's own enforcer: exactly the file set that
# docs-anchors-check.sh §4 (G1) requires a `doc-tier` header on — every
# non-fixture `*.md` under docs/, plus every CLAUDE.md / AGENTS.md within two
# levels of the root — minus `doc-tier: cold`. Two properties fall out for free
# that a hand-rolled find would not have: a new doc enters this guard the moment
# it enters G1, and because G1 already REDS on a header-less member, the
# UNTIERED refusal below is satisfiable rather than decorative.
#
# COLD IS EXCLUDED BY THE CONTRACT, NOT BY A FAVOUR. CLAUDE.md's doc contract
# defines cold as retired — "never load" — and requires a dated HISTORICAL
# RECORD banner on its commands. A retired page recording what used to be true
# is not teaching anybody anything, and reddening on it would push a fix into a
# file nobody may load. Same reasoning §18 applies to `no rulesets`, and the
# exemption is keyed on the tier header, never on a path.
#
# WHAT IS DELIBERATELY OUT, MEASURED RATHER THAN ASSUMED. `.claude/workflows/`
# epic charters. Running the unchanged phrase set over all 244 tracked docs +
# charters scored 184 CLAIM lines: 182 in bp-cloud-console-hardening-charter.md,
# 2 in bp-deploy-reliability-charter.md, and ZERO across all of docs/ and every
# CLAUDE.md. All 184 reduce to 14 distinct sentences, every one of them prose
# ABOUT this very defect class ("#11377 is precedent AGAINST making REFUSED
# non-blocking", "A comment that tells a builder their red is advisory when it
# will in fact block their merge is this wave's thesis"), multiplied out by the
# subject-carry across a charter's very long analytic blocks. A charter is a
# dated working record of an argument, not a page that teaches a reader how the
# gates behave; including it would buy 0 true positives for 184 false ones and
# the section would be silenced inside a day. That is a measurement, not a
# preference, and the numbers are here so a future reader can re-take them.
#
# THE RESULT OF THE WIDENING, STATED UP FRONT: 0 hits across the whole widened
# corpus. A clean widening is exactly the shape of a green with no subject, so
# the corpus is never trusted to be non-empty (the floor clause), and mutation 7
# below plants an overclaim in a NEWLY covered doc and proves it reds while the
# old single-file corpus walks past it.

# The G1 header line: the first line, or the first non-empty line after a leading
# YAML frontmatter block. Deliberately a re-implementation of
# docs-anchors-check.sh's `header_line` rather than a source of it — the same
# reason rc_job_index does not share the generator's parser.
rc_doc_header_line() { # <file>
  local f="$1" first
  first="$(head -n 1 "$f")"
  case "$first" in '<!-- doc-tier:'*) printf '%s\n' "$first"; return 0 ;; esac
  [ "$first" = "---" ] || return 0
  awk 'NR == 1 { next } /^---$/ { fm = 1; next } fm && NF { print; exit }' "$f"
}

# `<tier><TAB><repo-relative path>` for every doc under the contract, where tier
# is agent / human / cold / UNTIERED.
rc_doc_corpus() { # <repo-root>
  local root="$1" f h tier
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    h="$(rc_doc_header_line "$root/$f")"
    case "$h" in
      *'doc-tier: agent'*) tier=agent ;;
      *'doc-tier: human'*) tier=human ;;
      *'doc-tier: cold'*)  tier=cold ;;
      *)                   tier=UNTIERED ;;
    esac
    printf '%s\t%s\n' "$tier" "$f"
  done <<EOF
$( cd "$root" && {
     find docs -name '*.md' -not -path 'docs/cli/fixtures/*'
     find . -maxdepth 2 \( -name 'CLAUDE.md' -o -name 'AGENTS.md' \) \
       -not -path './_attic/*' -not -path './node_modules/*' \
       -not -path './web/CLAUDE.md'
   } | sed 's|^\./||' | sort -u )
EOF
}

RC19_TARGETS="$(rc_transitive_upstreams "$REPO_ROOT/.github/workflows" "$SPEC" | grep '^JOB' | cut -f2 | sort -u | tr '\n' ' ')"
if [ -n "$RC19_TARGETS" ]; then
  ok "derived the required aggregators' transitive upstreams from source, nothing typed: $RC19_TARGETS"
else
  bad "no transitive upstreams derived — the guard would pass by having nothing to check"
fi

RC19_CORPUS="$(rc_doc_corpus "$REPO_ROOT")"
RC19_SCAN="$(awk -F'\t' '$1 == "agent" || $1 == "human" { print $2 }' <<<"$RC19_CORPUS")"
RC19_UNTIERED="$(awk -F'\t' '$1 == "UNTIERED" { print $2 }' <<<"$RC19_CORPUS")"
RC19_SCAN_N="$(grep -c . <<<"$RC19_SCAN" || true)"
RC19_COLD_N="$(awk -F'\t' '$1 == "cold"' <<<"$RC19_CORPUS" | grep -c . || true)"

# THE FLOOR. A predicate that silently resolves to nothing — a renamed docs/
# tree, a `find` that stopped matching — would make every clause below pass by
# having no subject, which is the exact failure this suite exists to delete. The
# floor is a PROPERTY, not a pinned count: the corpus must still contain the one
# file §19 covered before the widening, and it must contain more than that file.
# The size itself is REPORTED, on §20 clause 6's precedent, so a reader watches
# it move without a ratchet reddening when the tree legitimately grows or shrinks.
if grep -qx 'docs/ops/merge-gates.md' <<<"$RC19_SCAN" && [ "$RC19_SCAN_N" -gt 1 ]; then
  ok "the doc corpus is DERIVED from the doc contract's own jurisdiction, nothing typed: $RC19_SCAN_N agent/human doc(s) scanned, $RC19_COLD_N cold doc(s) exempt by tier header, and docs/ops/merge-gates.md — §19's entire corpus before this — is still one of them"
else
  bad "the derived doc corpus lost its floor ($RC19_SCAN_N file(s), merge-gates.md present: $(grep -qx 'docs/ops/merge-gates.md' <<<"$RC19_SCAN" && echo yes || echo NO)) — every clause below would pass by having nothing to read"
fi

# THE REFUSAL. A doc under the contract with no tier header is neither scanned
# nor honestly exempt: it is a hole. docs-anchors-check.sh G1 reds on exactly
# this, so the set is empty today and this clause says so rather than assuming
# it — the same fail-closed shape as UNRESOLVED above, one jurisdiction over.
if [ -z "$RC19_UNTIERED" ]; then
  ok "…and every member of that corpus declares a tier, so nothing sits in it un-scanned and un-exempt"
else
  bad "doc(s) under the contract carry no doc-tier header — they are in neither the scan nor the cold exemption:"
  printf '%s\n' "$RC19_UNTIERED" | sed 's/^/       /' >&2
fi

RC19_OUT="$(rc_gate_report "$REPO_ROOT/.github/workflows" "$SPEC" $RC19_SCAN)"
if [ -z "$RC19_OUT" ]; then
  ok "no agent- or human-tier doc calls a transitive upstream of a required aggregator non-blocking ($RC19_SCAN_N doc(s) read, was 1)"
else
  bad "a doc tells a reader that a check which reds a REQUIRED aggregator cannot stop a merge (file is the last field):"
  printf '%s\n' "$RC19_OUT" | sed 's/^/       /' >&2
fi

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
