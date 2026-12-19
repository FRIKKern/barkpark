# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-docs-nothing-ran.sh — §21 of scripts/required-checks.test.sh, first half:
# merge-gates.md: `green — nothing ran` — the roster, its rows and its prose.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-docs-nothing-ran.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-docs-nothing-ran.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-docs-nothing-ran.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

section "21. every gate that announces \`green — nothing ran\` is disclosed on merge-gates.md, and every gate the page says announces it still does"

# SIDE A. Derived: the annotation title IS the contract, so a gate is an emitter
# iff its workflow prints one. `<workflow basename>\t<gate name>`.
rc21_emitters() { # <workflow-dir>
  local f
  for f in "$1"/*.yml; do
    [ -f "$f" ] || continue
    { grep -o '::notice title=[^:]*: green — nothing ran::' "$f" || true; } \
      | sed 's/^::notice title=//; s/: green — nothing ran::$//' \
      | while IFS= read -r g; do
          [ -n "$g" ] && printf '%s\t%s\n' "$(basename "$f")" "$g"
        done
  done | sort -u
}

# SIDE B. The roster rows under the page's own header. `<gate>\t<workflow
# basename or ->\t<required yes|no>`. The header is matched on BOTH the leading
# `Gate` cell and the phrase the roster is about, so no other table on this page
# — the doc-gates step roster, the break-glass table — can be selected instead.
rc21_doc_roster() { # <doc>
  awk -F'|' '
    function clean(s) {
      gsub(/`/, "", s); gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); return s
    }
    /^\|[[:space:]]*Gate[[:space:]]*\|/ && /nothing ran/ { t = 1; next }
    t && $0 !~ /^\|/ { t = 0 }
    t && /^\|[[:space:]]*-{2,}/ { next }
    t {
      g = clean($2); src = clean($3); req = clean($4)
      if (g == "") next
      n = split(src, p, "/"); if (n > 1) src = p[n]
      print g "\t" src "\t" req
    }
  ' "$1"
}

# The one driver every clause below re-runs, so no mutation exercises a
# look-alike. `MISSING` = emits, page silent. `STALE` = page claims an emission
# the workflow no longer makes (both directions of the `—` row included).
# `REQ` = the page's required column disagrees with the spec. `UNLISTED` = a
# required context the roster does not carry at all. `UNRESOLVED` = a side that
# came back empty, which must refuse rather than pass.
rc21_report() { # <workflow-dir> <spec-json> <doc>
  local emit roster gates ctx g src req file
  emit="$(rc21_emitters "$1")"
  roster="$(rc21_doc_roster "$3")"
  if [ -z "$emit" ]; then
    printf 'UNRESOLVED\tno workflow under %s emits `gate: green — nothing ran` — side A derived empty\n' "$1"
    return
  fi
  if [ -z "$roster" ]; then
    printf 'UNRESOLVED\t%s carries no `| Gate | … nothing ran … |` roster — the page side derived empty\n' "$3"
    return
  fi
  gates="$(cut -f2 <<<"$emit" | sort -u)"

  # 1. emits ⇒ listed, with the right workflow named.
  while IFS=$'\t' read -r file g; do
    [ -n "$g" ] || continue
    if ! awk -F'\t' -v g="$g" -v f="$file" '$1 == g && $2 == f { found = 1 }
                                            END { exit !found }' <<<"$roster"; then
      printf 'MISSING\t%s\t%s emits the notice and the page does not disclose it against that workflow\n' "$g" "$file"
    fi
  done <<EOF
$emit
EOF

  # 2. listed ⇒ still emits (and a `—` row means it must NOT emit).
  while IFS=$'\t' read -r g src req; do
    [ -n "$g" ] || continue
    if [ "$src" = "—" ] || [ "$src" = "-" ]; then
      if grep -qxF "$g" <<<"$gates"; then
        printf 'STALE\t%s\tthe page says it does not announce, but a workflow emits the notice for it\n' "$g"
      fi
    elif ! awk -F'\t' -v g="$g" -v f="$src" '$2 == g && $1 == f { found = 1 }
                                             END { exit !found }' <<<"$emit"; then
      printf 'STALE\t%s\tthe page says %s emits the notice for it; that workflow does not\n' "$g" "$src"
    fi
    # 3. the required column is the spec's, not the page's opinion.
    if jq -e --arg c "$g" '.protection.required_status_checks.checks
                           | any(.context == $c)' "$2" >/dev/null; then
      [ "$req" = "yes" ] || printf 'REQ\t%s\tthe page says required=%s; required-checks.json lists it as a required context\n' "$g" "$req"
    else
      [ "$req" = "no" ] || printf 'REQ\t%s\tthe page says required=%s; required-checks.json does not list it\n' "$g" "$req"
    fi
  done <<EOF
$roster
EOF

  # 4. every required context appears in the roster — including the exempt one.
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    awk -F'\t' -v c="$ctx" '$1 == c { found = 1 } END { exit !found }' <<<"$roster" \
      || printf 'UNLISTED\t%s\ta required context the roster does not carry — a merger cannot tell whether its green ran anything\n' "$ctx"
  done <<EOF
$(jq -r '.protection.required_status_checks.checks[].context' "$2")
EOF
}

RC21_EMIT="$(rc21_emitters "$REPO_ROOT/.github/workflows")"
RC21_EMIT_LIST="$(cut -f2 <<<"$RC21_EMIT" | sort -u | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
RC21_MISSING_EMITTER=""
for g in 'Barkdown parity gate' 'Boundary gate' 'Cloud gate' 'Compose smoke' 'Console gate' 'Elixir gate' 'Go gate' 'Web gate'; do
  grep -qxF "$g" <<<"$(cut -f2 <<<"$RC21_EMIT")" || RC21_MISSING_EMITTER="$RC21_MISSING_EMITTER $g"
done
if [ -n "$RC21_EMIT" ] && [ -z "$RC21_MISSING_EMITTER" ]; then
  ok "derived the announcing gates from the workflow sources, nothing typed: $RC21_EMIT_LIST"
else
  bad "side A did not derive the announcing gates (missing:${RC21_MISSING_EMITTER:- none}) — the section would hold an empty roster and pass"
fi

# CLAUSE 2 — the doc side selects the roster and NOTHING else on a 700-line page
# carrying several other tables, AND the roster's size is the DERIVED one rather
# than a floor. Until 2026-09-17 this read `-ge 4`, which is the whole defect
# dr-merge-gates-roster-prose-is-gated-by-nothing was filed for: a roster that
# grew or lost a row passed unchallenged, so dr-w29-s8 had to repair the
# sentence under the table BY HAND once `the weakest of the five` had outlived a
# six-row table with nothing red.
#
# The expected size is a PREDICATE over the two sources, never a typed number: a
# row belongs on this roster iff its gate emits the notice OR it is a required
# context, so the roster is exactly `side A's gates ∪ the spec's contexts`. Both
# directions of the membership are already reported by rc21_report (MISSING /
# UNLISTED); asserting the SIZE is what makes the third case visible — a row
# that is NEITHER an emitter nor required, which no derivation produces and no
# other clause can see.
rc21_expected_rows() { # <workflow-dir> <spec-json> -> |emitting gates ∪ required contexts|
  { rc21_emitters "$1" | cut -f2
    jq -r '.protection.required_status_checks.checks[].context' "$2"
  } | sort -u | { grep -c . || true; } | tr -d ' '
}
rc21_roster_rows() { # <doc> -> row count
  rc21_doc_roster "$1" | { grep -c . || true; } | tr -d ' '
}
RC21_ROSTER="$(rc21_doc_roster "$MERGE_GATES_DOC")"
RC21_ROWS="$(rc21_roster_rows "$MERGE_GATES_DOC")"
RC21_EXPECT_ROWS="$(rc21_expected_rows "$REPO_ROOT/.github/workflows" "$SPEC")"
if [ "$RC21_EXPECT_ROWS" -gt 0 ] && [ "$RC21_ROWS" -eq "$RC21_EXPECT_ROWS" ] \
   && ! grep -q 'Doc budgets' <<<"$RC21_ROSTER" \
   && ! grep -qE '^[0-9]+\b' <<<"$RC21_ROSTER"; then
  ok "the page's roster parses to $RC21_ROWS gate rows — EXACTLY the $RC21_EXPECT_ROWS derived from the workflow sources and .github/required-checks.json, not a floor — and pulls in no row from any other table on the page"
else
  bad "the roster size is wrong — the page tables $RC21_ROWS rows against $RC21_EXPECT_ROWS derived (emitting gates ∪ required contexts), or they are not all gate rows:"
  printf '%s\n' "$RC21_ROSTER" | sed 's/^/       /' >&2
fi

# CLAUSE 2a — THE ARMS for that exactness, in both directions, on SCRATCH copies
# of the page. Without them "asserts the exact count" is an assertion nobody has
# ever watched fail, and a `-ge` could be reinstated silently.
RC21_ROWS_CTL="$TMP/rc21-rows-control.md"
cp "$MERGE_GATES_DOC" "$RC21_ROWS_CTL"
if [ "$(rc21_roster_rows "$RC21_ROWS_CTL")" -eq "$RC21_EXPECT_ROWS" ]; then
  ok "…control: a byte-identical COPY of the page still counts $RC21_EXPECT_ROWS rows, so the two arms below measure the mutation and not the scratch file"
else
  bad "a byte-identical copy of merge-gates.md counted differently — the row-count arms below would prove nothing"
fi
RC21_ROWS_ADD="$TMP/rc21-rows-added.md"
awk '{ print }
     /^\| `PR references an active task` \|/ { print "| `Planted ninth gate` | `.github/workflows/planted.yml` | no |" }' \
  "$MERGE_GATES_DOC" > "$RC21_ROWS_ADD"
RC21_ROWS_ADD_N="$(rc21_roster_rows "$RC21_ROWS_ADD")"
if [ "$RC21_ROWS_ADD_N" -eq "$((RC21_EXPECT_ROWS + 1))" ] && [ "$RC21_ROWS_ADD_N" -ne "$RC21_EXPECT_ROWS" ]; then
  ok "…and ADDING one roster row to a scratch page takes the count to $RC21_ROWS_ADD_N against $RC21_EXPECT_ROWS derived — the clause reds on a grown roster, which \`-ge 4\` could never do"
else
  bad "adding a roster row did not move the count off the derived figure (read $RC21_ROWS_ADD_N, derived $RC21_EXPECT_ROWS) — the exactness is not exact"
fi
RC21_ROWS_CUT="$TMP/rc21-rows-cut.md"
grep -v '^| `Web gate` |' "$MERGE_GATES_DOC" > "$RC21_ROWS_CUT"
RC21_ROWS_CUT_N="$(rc21_roster_rows "$RC21_ROWS_CUT")"
if [ "$RC21_ROWS_CUT_N" -eq "$((RC21_EXPECT_ROWS - 1))" ]; then
  ok "…and REMOVING one reds it in the other direction ($RC21_ROWS_CUT_N against $RC21_EXPECT_ROWS) — the old floor passed this page all the way down to four rows"
else
  bad "removing a roster row did not move the count (read $RC21_ROWS_CUT_N, derived $RC21_EXPECT_ROWS)"
fi

# CLAUSE 2b — THE PROSE UNDER THE TABLE, which is where the defect actually
# shipped. The sentences below the roster do arithmetic on it in words, and
# until now nothing read those words: dr-w29-s8 fixed one wrong sentence and the
# CLASS stayed open. Each expected phrase here is BUILT from the same two
# sources the table is derived from, so it is a predicate and not a snapshot —
# the day a third non-required emitter lands, the sentence that silently became
# wrong reds HERE instead of waiting for a reader to notice.
#
# Matching is done on a WHITESPACE-FLATTENED page: the phrases the page wraps
# across a line break ("a red one of the\nfour cannot block a merge") are the
# same claim, and a clause in a merge-blocking suite must not red on a re-flow.
# The rewrap control below proves that rather than asserting it.
rc21_flat() { tr '\n' ' ' < "$1" | tr -s ' '; }
rc21_ordinal_word() { # <n> -> the English ORDINAL this page spells
  case "$1" in
    1) printf 'first' ;;  2) printf 'second' ;; 3) printf 'third' ;;
    4) printf 'fourth' ;; 5) printf 'fifth' ;;  6) printf 'sixth' ;;
    7) printf 'seventh' ;; 8) printf 'eighth' ;; 9) printf 'ninth' ;;
    10) printf 'tenth' ;;
    *) printf '%sth' "$1" ;;
  esac
}
rc21_num_word() { # <n> -> the English word this page spells, digits past ten
  case "$1" in
    0) printf 'zero' ;; 1) printf 'one' ;;  2) printf 'two' ;;   3) printf 'three' ;;
    4) printf 'four' ;; 5) printf 'five' ;; 6) printf 'six' ;;   7) printf 'seven' ;;
    8) printf 'eight' ;; 9) printf 'nine' ;; 10) printf 'ten' ;;
    *) printf '%s' "$1" ;;
  esac
}
# <workflow-dir> <spec-json> <doc> -> one PROSE line per count word that
# disagrees with the derivation, or UNRESOLVED when a side came back empty.
rc21_prose_report() {
  local gates ctxs flat req_total req_emit nonreq_emit want nonemit_req nonemit_n pos
  gates="$(rc21_emitters "$1" | cut -f2 | sort -u)"
  ctxs="$(jq -r '.protection.required_status_checks.checks[].context' "$2" | sort -u)"
  if [ -z "$gates" ] || [ -z "$ctxs" ]; then
    printf 'UNRESOLVED\tthe prose clause derived an empty side (%s emitting gates, %s required contexts) — it cannot judge the page\n' \
      "$(printf '%s\n' "$gates" | { grep -c . || true; } | tr -d ' ')" \
      "$(printf '%s\n' "$ctxs" | { grep -c . || true; } | tr -d ' ')"
    return
  fi
  req_total="$(printf '%s\n' "$ctxs" | { grep -c . || true; } | tr -d ' ')"
  req_emit="$(comm -12 <(printf '%s\n' "$gates") <(printf '%s\n' "$ctxs") | { grep -c . || true; } | tr -d ' ')"
  nonreq_emit="$(comm -23 <(printf '%s\n' "$gates") <(printf '%s\n' "$ctxs") | { grep -c . || true; } | tr -d ' ')"
  flat="$(rc21_flat "$3")"
  want="So $(rc21_num_word "$req_emit") of the $(rc21_num_word "$req_total") required contexts"
  grep -qF -- "$want" <<<"$flat" \
    || printf 'PROSE\t%s\tthe page does not carry this derived sentence: %s of %s required contexts emit the notice\n' "$want" "$req_emit" "$req_total"
  # With exactly one non-required emitter (gh-36530 left `Security gate` alone)
  # the phrase is "a red one cannot block a merge"; "a red one of the one" is
  # not a sentence anyone would write. Any other count keeps the counted form.
  if [ "$nonreq_emit" -eq 1 ]; then
    want="a red one cannot block a merge"
  else
    want="a red one of the $(rc21_num_word "$nonreq_emit") cannot block a merge"
  fi
  grep -qF -- "$want" <<<"$flat" \
    || printf 'PROSE\t%s\tthe page does not carry this derived phrase: %s emitters are not required contexts\n' "$want" "$nonreq_emit"
  want="takes the required set $req_total -> $((req_total + 1))"
  grep -qF -- "$want" <<<"$flat" \
    || printf 'PROSE\t%s\tthe page does not carry this derived transition off a required set of %s\n' "$want" "$req_total"
  # 4. THE ORDINAL, which the three phrases above do not reach. The sentence
  # naming the one required context that does NOT emit calls it by its POSITION
  # among the required rows — `The fifth, \`PR references an active task\`, is
  # **exempt by construction**`. That is a count word beneath the table with the
  # same shape as the one dr-w29-s8 repaired by hand: promote another required
  # context above it and the ordinal is silently wrong, while every clause above
  # stays green because none of them reads an ordinal. The position is derived
  # from the roster's own order intersected with the spec, never typed.
  nonemit_req="$(comm -13 <(printf '%s\n' "$gates") <(printf '%s\n' "$ctxs"))"
  nonemit_n="$(printf '%s\n' "$nonemit_req" | { grep -c . || true; } | tr -d ' ')"
  if [ "$nonemit_n" -ne 1 ]; then
    printf 'PROSE\t(ordinal sentence no longer applies)\tthe page says `The <ordinal>, … is **exempt by construction**`, which assumes exactly ONE required context that does not emit; the sources now derive %s, so that paragraph must be rewritten rather than renumbered\n' "$nonemit_n"
  else
    # The position comes from THE SPEC'S OWN ORDER, not from the page's table:
    # the arms below re-run this report against a 40-column fold of the page,
    # which destroys every markdown row, so a roster-derived index would red on
    # a pure re-wrap and make a merge-blocking suite hostile to re-flowing a
    # doc. required-checks.json lists the contexts in the order the roster
    # tables them, and clause 3 already forces the two sets to agree.
    pos="$(jq -r --arg c "$nonemit_req" '
             [.protection.required_status_checks.checks[].context]
             | index($c) | if . == null then empty else . + 1 end' "$2")"
    if [ -z "$pos" ]; then
      printf 'PROSE\t(ordinal unresolvable)\t`%s` emits nothing and is not in the spec'"'"'s required list — the ordinal sentence cannot be derived\n' "$nonemit_req"
    else
      want="The $(rc21_ordinal_word "$pos"), \`$nonemit_req\`, is **exempt by construction**"
      grep -qF -- "$want" <<<"$flat" \
        || printf 'PROSE\t%s\tthe page does not carry this derived ordinal: the one non-emitting required context is position %s of the required set\n' "$want" "$pos"
    fi
  fi
}
RC21_PROSE_OUT="$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$MERGE_GATES_DOC")"
if [ -z "$RC21_PROSE_OUT" ]; then
  ok "…and the prose UNDER the roster spells the derived arithmetic, word for word — every count phrase beneath the table is rebuilt from the workflows and the spec and found on the page, so a new emitter cannot leave a true-looking sentence behind"
else
  bad "the prose under the roster disagrees with the table it describes — this is dr-w29-s8's defect, recurring:"
  printf '%s\n' "$RC21_PROSE_OUT" | sed 's/^/       /' >&2
fi

# CLAUSE 2c — THE PROSE ARMS. A scratch page whose count WORD is edited must red
# by naming the phrase it should have carried; a byte-identical copy must stay
# silent; and the same page re-wrapped at 40 columns — a width it never uses —
# must also stay silent, so the clause is proven to compare WORDS and not bytes.
RC21_PROSE_CTL="$TMP/rc21-prose-control.md"
cp "$MERGE_GATES_DOC" "$RC21_PROSE_CTL"
if [ -z "$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC21_PROSE_CTL")" ]; then
  ok "…control: a byte-identical COPY of the page stays silent, so the mutation arm below measures the reworded count and not the scratch file"
else
  bad "a byte-identical copy of merge-gates.md reddened the prose clause — its mutation arm would prove nothing"
fi
RC21_PROSE_WRAP="$TMP/rc21-prose-rewrap.md"
fold -s -w 40 "$MERGE_GATES_DOC" > "$RC21_PROSE_WRAP"
if [ -z "$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC21_PROSE_WRAP")" ]; then
  ok "…and the SAME page folded at 40 columns still passes — the clause compares words, so re-flowing the page is free and cannot manufacture a red in a merge-blocking suite"
else
  bad "a pure re-wrap of merge-gates.md reddened the prose clause — it is a byte compare wearing a derivation's clothes:"
  rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC21_PROSE_WRAP" | sed 's/^/       /' >&2
fi
RC21_PROSE_MUT="$TMP/rc21-prose-reworded.md"
sed 's/^So eight of the nine required contexts/So seven of the nine required contexts/' \
  "$MERGE_GATES_DOC" > "$RC21_PROSE_MUT"
RC21_PROSE_MUT_OUT="$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC21_PROSE_MUT")"
if [ "$(printf '%s\n' "$RC21_PROSE_MUT_OUT" | { grep -c '^PROSE' || true; } | tr -d ' ')" -eq 1 ] \
   && grep -q 'required contexts' <<<"$RC21_PROSE_MUT_OUT"; then
  ok "…and changing ONE count word on a scratch page reds this clause BY THE PHRASE — exactly one PROSE line, naming the sentence the derivation says the page must carry"
else
  bad "editing a count word under the roster changed nothing — the prose is still gated by nothing, which is the state this clause exists to end:"
  printf '%s\n' "$RC21_PROSE_MUT_OUT" | sed 's/^/       /' >&2
fi
# …and the ORDINAL arm, the same mutation one sentence later: renumbering the
# exempt row WITHOUT touching the table or any cardinal must red too. Until this
# landed, `The fourth` was the last count word beneath the roster that nothing
# read — the three cardinal phrases above all stayed green through it.
RC21_ORD_MUT="$TMP/rc21-prose-reordinaled.md"
sed 's/^The eighth, `PR references an active task`,/The seventh, `PR references an active task`,/' \
  "$MERGE_GATES_DOC" > "$RC21_ORD_MUT"
if ! cmp -s "$MERGE_GATES_DOC" "$RC21_ORD_MUT"; then
  ok "…plant confirmed: the ordinal mutation actually edited the scratch page (the arm below is not reading an unmodified copy)"
else
  bad "the ordinal mutation changed nothing on the scratch page — the arm below would prove nothing"
fi
RC21_ORD_MUT_OUT="$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$SPEC" "$RC21_ORD_MUT")"
if [ "$(printf '%s\n' "$RC21_ORD_MUT_OUT" | { grep -c '^PROSE' || true; } | tr -d ' ')" -eq 1 ] \
   && grep -q 'exempt by construction' <<<"$RC21_ORD_MUT_OUT"; then
  ok "…and changing the ORDINAL alone reds by the phrase — exactly one PROSE line naming the derived sentence"
else
  bad "renumbering the exempt row under the roster changed nothing — the ordinal is still the one count word beneath the table that nothing reads:"
  printf '%s\n' "$RC21_ORD_MUT_OUT" | sed 's/^/       /' >&2
fi
# …and THE REFUSAL: a spec with no required contexts leaves one side empty, and
# an empty side must refuse rather than agree with a page it never read.
RC21_PROSE_EMPTY="$TMP/rc21-prose-empty-spec.json"
jq '.protection.required_status_checks.checks = []' "$SPEC" > "$RC21_PROSE_EMPTY"
case "$(rc21_prose_report "$REPO_ROOT/.github/workflows" "$RC21_PROSE_EMPTY" "$MERGE_GATES_DOC")" in
  UNRESOLVED*) ok "…and a spec with an empty required set makes the prose clause REFUSE (UNRESOLVED), never pass — it cannot go green having derived nothing" ;;
  *) bad "the prose clause did not refuse on an empty required set — it can pass having compared nothing" ;;
esac
# …census, REPORTED not asserted, on clause 4's precedent: the spelled number
# words living in the paragraph between the roster and the annotation quote. The
# three above are checked; this figure makes a FOURTH one visible the day
# somebody writes it, without a merge-blocking suite reding on a word.
RC21_PROSE_WORDS="$(rc21_flat "$MERGE_GATES_DOC" \
  | sed 's/.*| `PR references an active task` | — | yes |//; s/The annotation says it in its own words.*//' \
  | grep -oE '\b(zero|one|two|three|four|five|six|seven|eight|nine|ten)\b' | sort | uniq -c \
  | awk '{ printf "%s×%s ", $1, $2 }')"
ok "…census: spelled number words in the paragraph beneath the roster: ${RC21_PROSE_WORDS:-none} (three count phrases are asserted above; a new one appearing here is a fact worth seeing, never a red)"
