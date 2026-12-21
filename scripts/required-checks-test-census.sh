# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-census.sh — §18 of scripts/required-checks.test.sh:
# the protection-claim census.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-census.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-census.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-census.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ 18. the protection-claim census ═════════════════════════════════════════

section "18. no UNPINNED in-repo text still claims this repo's \`main\` is unprotected"

# THE POINT. `main` IS protected — since 2026-07-28T22:42:10Z, with exactly four
# required contexts (Elixir gate, PR references an active task, Cloud gate,
# Console gate) and `enforce_admins: true`. Tracked text that still tells an
# agent the opposite does not just misinform: it retires the merge protocol the
# rest of this toolchain exists to enforce, and the fleet reads prose long
# before it reads an API.
#
# WHY THIS IS A NEW SIBLING CLAUSE AND NOT A WIDENING OF `advisory_prose_check`
# (required-checks-verify.sh:374). That clause is anchored on SPEC'D CONTEXT
# NAMES: it walks the required names and looks for a disclaimer within 200
# chars AFTER one of them. A blanket claim about protection AS A WHOLE names no
# context, so it is not merely unmatched — it is structurally unreachable.
# Measured: `.github/workflows/bp-graph-drift.yml` already sits INSIDE that
# clause's scanned directory and carried such a claim while passing. Widening
# WORKFLOWS_DIR buys nothing; adding a phrasing to PROSE_DISCLAIMERS buys
# nothing. Hence: its own scan, its own corpus, its own census.
#
# THE REGEX SHIPS NARROW, and each dropped term was dropped on a live reading:
#   `no rulesets`          — TRUE today. `gh api repos/FRIKKern/barkpark/rulesets`
#                            → `[]`. Protection here is CLASSIC branch protection,
#                            not a ruleset. docs/ops/merge-gates.md:241 already
#                            documents this as "a TRUE reading that produces the
#                            WRONG conclusion" — matching it would red a truth.
#   `Branch not protected` — GitHub's OWN 404 body, quoted as EXPECTED OUTPUT in
#                            breakglass.sh:153, breakglass.test.sh:81 and :255,
#                            breakglass-watch.sh:111 and :139, and
#                            required-checks-verify.sh:109. Matching it reds the
#                            break-glass toolchain's own fixtures.
#   bare `unprotected` /   — in this corpus it means an unprotected export path,
#   `not protected`          unprotected DB columns, an unprotected PR base, and a
#                            deliberately-unprotected test fixture. Four senses,
#                            none of them this one.
# Measured here on 2026-08-06, over the scan set below: restoring those loose
# terms takes the census to 89 hits; the claim-shape regex that ships returns 35
# (32 after the three live offenders were fixed in this same commit). The
# narrowing is not a convenience — it makes the API-LITERAL class STRUCTURALLY
# EMPTY rather than allowlisted, and an exemption that does not exist cannot be
# quietly widened later.
#
# `git grep --untracked`, NOT `git grep`. Measured on this repo: a plain
# `git grep` scores 0 on a NEW untracked file and 1 with the flag. Without it,
# every future "I proved this guard can fail" mutation planted in a new file is
# a vacuous green — inside the very guard written to attack vacuous greens.
# KNOWN PRICE, and it is the right way round: an UNCOMMITTED scratch note in a
# scanned directory reds the LOCAL run even though CI (which checks out clean)
# is green. Delete the scratch file or finish the note — do not drop the flag.
#
# WHEN THIS SECTION REDS ON A LINE THAT IS FINE (a new dated ledger, a new
# retraction): read the line, decide its class, and PIN it — the hash is already
# printed in the UNPINNED row, so paste `<hash>  <class>  <path>:<line>  <why>`
# into the list below. Never delete a line from the list to silence a STALE row
# without also confirming the member it pinned was genuinely fixed.
#
# WHAT WAVE 36 DID TO THIS SECTION, so the next reader does not re-derive it.
# Charter PR #9751 merged and this section went RED on main head 070c7584b: 11
# UNPINNED + 2 STALE, and NINE of the eleven were wave 35's OWN grip ledgers,
# flagged for quoting this census's search pattern inside the corpus it scans.
# It blocked nothing — the spec gate is not one of `main`'s four required
# contexts — and that is the exhibit, not the excuse: #9751's own spec gate
# concluded `failure` at 11:50:12Z and the PR merged 23 seconds later.
#
# The remedy was NOT to paste eleven pins. Eight of the eleven were pattern
# quoting, so the QUOTED-PATTERN FENCE below retires them as a CLASS (41 raw
# rows -> 33 AS MEASURED AT WAVE 36's COMMIT — it is 42 -> 33 today, and the
# fence's own comment carries the re-derivation; UNPINNED 11 -> 4), taking the
# pinned charter row `965d722b53f6`
# with it — which is why THREE stale pins were dropped in that commit
# (`ce745c039e38`, `562eb5d348c9`, `965d722b53f6`) and not the two this comment
# used to predict. The four survivors were READ and classified by hand: two
# class-B dated retractions in this epic's own charter, two class-C dated
# records in wave 35's census ledger. Their pin notes carry the reading.
#
# THE STANDING COST IS NOW MUCH SMALLER, BUT IT IS NOT ZERO, so nobody
# discovers it as a surprise and silences the section: `tooling/grip/ledger/**`
# is append-only, and a ledger that STATES a claim (rather than quoting a search
# for it) still arrives UNPINNED. That is the design — a dated record gets one
# human reading before it is exempt. The fallback this comment used to offer,
# exempting the ledger directory BY SUBJECT the way §13 does, is now REFUSED on
# a measurement: see the fence's own comment and mutation 4 below.
#
# THE LIMIT THIS GUARD CANNOT CLOSE, stated here rather than discovered later:
# THIS IS A PINNED CENSUS, NOT A SEMANTIC DETECTOR. It pins today's members by
# CONTENT HASH and reds on any NEW instance of the enumerated phrasings — a
# fresh paraphrase walks straight through it. Measured escape, exit 0:
# "Nothing in CI mechanically blocks a merge here; the gates are discipline."
# Nor can literal matching classify: this file's own charter row D106 matches
# only because it contains the SEARCH PATTERN `grep -c "no branch protection"`,
# which is not a claim at all. That is exactly why members are PINNED and
# re-reviewed on edit rather than auto-classified — an edited line loses its pin
# and comes back for a human reading.
#
# THE DECISION ON THAT LIMIT (cchi-bl-protection-claim-paraphrase-escape,
# 2026-09-24): KEEP THE PINNED CENSUS, and refuse a semantic detector. A prose
# detector that reds on "the gates are discipline" must also stay green on the
# dated retractions (class B) and records (class C) that quote the same idea,
# and the only thing that tells those apart is a reader. A detector that guesses
# would red truths or be tuned until it cannot fire; either is worse than a
# census that states its blind spot. The claim it hunts is also now checkable at
# its source rather than in prose: main requires these contexts under
# enforce_admins (scripts/required-checks-verify.sh reads live protection), and
# scripts/merge-authority-claim-check.sh reds the OPPOSITE phantom on a required
# context. So the escape sentence above stays green on purpose, and the term
# list widens only by the rule this section already states: a new wording is
# added together with a hand classification of every member it matches.
#
# THE PIN LIST BELOW IS CLASSIFIED, and the classes are the review contract:
#   B  a CORRECT dated retraction or correction — the line says the claim is now
#      false, and quotes it in order to retire it. Green because it is TRUE.
#   C  a DATED RECORD — a grip ledger recipe or a foreign epic's charter D-row,
#      true on the day it was measured. Rewriting a record to match today is
#      falsifying it (same ground as §13's ledger and charter exemptions).
#   D  NOT A CLAIM ABOUT THIS REPO — a search pattern quoted as a pattern, or a
#      statement about ANOTHER repo. jarl-gates-live-status:45 is about
#      FRIKKern/jarl-website and is STILL TRUE of it: that repo's
#      branches/main/protection returns 404 today. Exempt by SUBJECT, not by pin.
#   (Class A — a LIVE claim about THIS repo — is not pinnable. The three found
#   at wave 35 were FIXED in the same commit that added this clause:
#   .github/workflows/bp-graph-drift.yml:15, scripts/check-bp-graph-drift.sh:27,
#   and .claude/workflows/bp-search-template-charter.md:103 — the D72 row that
#   DECIDED both comments, so fixing only the two would leave the rationale
#   alive to be re-copied. Pinning your own live falsehood is the
#   "exempted by phrase = disarmed" failure this clause exists to attack.)
#
# ONE EXCLUSION, and it is the same one §13 makes for its own ratchet: THIS
# FILE. It necessarily contains the pattern, the planted canary text and the
# failure messages, so scanning itself would pin the guard to its own wording
# and red on every edit to this section. Nothing else in `scripts/` is exempt.
PROTECTION_CLAIM_RE='(no|No|NO|zero|Zero) branch protection|main is NOT PROTECTED|no CI check in this repo can block a merge'
# The suite is exempt as a whole: its entry file AND the arm modules it sources.
PROTECTION_SCAN=(.claude/workflows .github docs scripts tooling/grip/ledger CLAUDE.md
                 ':!scripts/required-checks.test.sh' ':!scripts/required-checks-test-*.sh')

# ═══ THE QUOTED-PATTERN FENCE (wave 36) ══════════════════════════════════════
#
# WHAT IT EXEMPTS, AND NOTHING ELSE: a phrasing that sits INSIDE THE QUOTED
# ARGUMENT of a search command (`grep`, `git grep`, `rg`, `ag`) or inside a
# regex ASSIGNMENT (`RE='…'`, `CLAIM_PATTERN="…"`). Those are not claims about
# this repo at all — they are the census's own search string, quoted so a human
# can re-run it. Wave 35 proved this the expensive way: eight of the forty-one
# census rows on main AT THAT COMMIT were documentation OF THIS GUARD, and the
# guard reddened on all eight. A required check that fails because someone wrote
# down how it works is a guard that punishes its own audit trail.
#
# MEASURED at main ef77af274 (wave 37, re-derived — see the recipe below, and
# RUN IT rather than trusting this line): 42 raw rows -> 33 fenced, removing 9 —
# 7 by the search-argument fence (charter D106, which quotes `grep -c "…"`, plus
# the wave-35 grip-ledger lines quoting `grep -rn`, `git grep -nIE` or
# `git grep --untracked -lIE`) and 2 by the regex-assignment fence (`RE='…'`).
#
# THE FIGURES ABOVE DRIFTED ONCE ALREADY, which is why the recipe is here. Wave
# 36 wrote "41 raw -> 33, removing exactly 8"; one new raw row arrived after
# #9849 and the search-argument fence ate it, so the removal count moved to 9
# while the FENCED total stayed 33 — the section stayed green while its own
# reproduction recipe misled the next reader. Re-derive, do not quote:
#
#   RE='(no|No|NO|zero|Zero) branch protection|main is NOT PROTECTED|no CI check in this repo can block a merge'
#   raw() { git grep --untracked -lE "$RE" -- .claude/workflows .github docs scripts \
#             tooling/grip/ledger CLAUDE.md ':!scripts/required-checks.test.sh' \
#           | tr '\n' '\0' | xargs -0 grep -nHE "$RE"; }
#   raw | wc -l                                        # raw rows        -> 42
#   raw | grep -vE "$ARG_RE" | grep -vE "$ASSIGN_RE" | wc -l   # fenced  -> 33
#
# (ARG_RE/ASSIGN_RE are the two variables assigned immediately below; the counts
# are of ROWS, and the fenced total is what the pin list is a set-equality over.)
#
# WHY NOT THE CHEAP ALTERNATIVE — SCOPING `tooling/grip/ledger` OUT, the shape
# §13 uses and this section's own comment offered as the fallback. REFUSED, and
# the refusal is MEASURED, not argued: the ledger directory is exactly where a
# wave writes its reading of `main`'s protection, so exempting it blinds the
# census in its highest-yield corpus. Planted specimen 3 below is a LIVE class-A
# claim written into `tooling/grip/ledger/` — the fence still FIRES on it, and a
# ledger-scoped variant misses it entirely. That contrast is the ruling; the two
# mutation clauses at the end of this section pin it so the fence cannot be
# widened back into a path exemption without reddening.
#
# THE FENCE CAN LOSE, BY CONSTRUCTION. It requires the quote to be the search
# command's own argument (command, then flags, then the opening quote), so
# co-mentioning a `grep` on the same line as a live claim does NOT buy an
# exemption — specimen 2 is exactly that shape and still fires. It matches on
# the SHAPE of a search invocation, not on a path, a filename or a phrase, so
# there is no "exempt directory" for a false claim to hide in.
PROTECTION_PATTERN_ARG_RE="(^|[^[:alnum:]_-])(git[[:space:]]+grep|grep|rg|ag)([[:space:]]+-[^[:space:]]+)*[[:space:]]+('[^']*($PROTECTION_CLAIM_RE)|\"[^\"]*($PROTECTION_CLAIM_RE))"
PROTECTION_PATTERN_ASSIGN_RE="(^|[^[:alnum:]_])[A-Za-z0-9_]*(RE|REGEX|PATTERN)=('[^']*($PROTECTION_CLAIM_RE)|\"[^\"]*($PROTECTION_CLAIM_RE))"

sha12() { # <string> — first 12 hex of its sha256, on Linux CI and stock macOS
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | cut -c1-12
  else
    printf '%s' "$1" | shasum -a 256 | cut -c1-12
  fi
}

# ONE scan, driven five times (real / new-claim canary / stale-pin canary /
# the two fence specimens). The canary runs append a path to the SAME function
# rather than re-typing the grep.
#
# The fence is applied HERE, to the matched LINE — never to the path. A path
# filter would be a directory exemption wearing a different hat; see the refusal
# above.
protection_claim_hits() { # [extra path…]
  {
    ( cd "$REPO_ROOT" && git grep --untracked -lE "$PROTECTION_CLAIM_RE" -- "${PROTECTION_SCAN[@]}" ) || true
    printf '%s\n' "$@"
  } \
    | grep -v '^$' \
    | ( cd "$REPO_ROOT" && tr '\n' '\0' | xargs -0 grep -nHE "$PROTECTION_CLAIM_RE" 2>/dev/null ) \
    | grep -vE "$PROTECTION_PATTERN_ARG_RE" \
    | grep -vE "$PROTECTION_PATTERN_ASSIGN_RE" || true
}

# The census is a SET EQUALITY, never a count. A count gate waves through the
# commit that fixes one member and ships another; this reports BOTH directions —
# UNPINNED (a claim nobody has reviewed) and STALE (a pin whose line is gone,
# i.e. someone fixed a member and left its pin behind to rot).
#
# The list lives in a FILE, not in a `"$(cat <<'PINS' … )"` assignment: stock
# macOS bash 3.2 mis-parses an apostrophe inside a heredoc nested in a quoted
# command substitution ("unexpected EOF while looking for matching `''"), and
# this suite must run on the maintainer's laptop as well as on ubuntu CI.
PROTECTION_PINS="$TMP/protection-pins.txt"
cat > "$PROTECTION_PINS" <<'PINS'
604fdeb69db8  C  .claude/workflows/bp-authoring-excellence-charter.md:267   D77 correction absorbed, dated
e11a1cf18c5b  C  .claude/workflows/bp-chat-tui-charter.md:386               reviewer-enforced ruling, measured then
2f149e72ca0b  B  .claude/workflows/bp-cloud-console-hardening-charter.md:326  D58 + inline dated retraction
be0074b37a5c  B  .claude/workflows/bp-cloud-console-hardening-charter.md:332  D64 + inline dated retraction
89ed1af64d9b  B  .claude/workflows/bp-cloud-console-hardening-charter.md:1539 READ 2026-08-06: scoped "at the time this wave-5 movement was written" and retracted in the SAME sentence, D397 + the 07-28T22:42:10Z date
6d06875ebcb3  B  .claude/workflows/bp-cloud-console-hardening-charter.md:4567 READ 2026-08-06: same shape in the wave-5 debrief — "as measured then", inline [RETRACTED … protection is live]; kept as reasoning, not as a claim
120ac92d2b12  C  .claude/workflows/bp-cloud-gui-remake-charter.md:113        GR86, measured at its Decide
7a7329787516  C  .claude/workflows/bp-cloud-gui-remake-charter.md:1294       wave narrative, dated record
1b56c84f49c0  C  .claude/workflows/bp-connectors-charter.md:541              D87, live-verified at its date
391861503ed4  C  .claude/workflows/bp-connectors-charter.md:801              D144, re-confirmed at its date
75ab60a12375  C  .claude/workflows/bp-connectors-charter.md:1243             D266, parenthetical context
4e66434d7ce9  C  .claude/workflows/bp-enterprise-ready-auth-charter.md:78    merge protocol as decided then
92fbc3a3a7c2  B  .claude/workflows/bp-felix-pristine-charter.md:2271         says the premise is FALSE
f4da604f5fe4  B  .claude/workflows/bp-felix-pristine-charter.md:2286         says the claim is now false
6c7c848eb784  B  .claude/workflows/bp-honest-gates-charter.md:205            quotes a premise that INVERTS
1a670aa32410  B  .claude/workflows/bp-honest-gates-charter.md:416            quotes what was REWRITTEN away
6cb651ae08bd  C  .claude/workflows/bp-pd-everything-editable-charter.md:83   dated record
0465a805d654  C  .claude/workflows/bp-scaffy-charter.md:22                   D9, verified at its date
84d0cb6c5f00  C  .claude/workflows/bp-search-template-charter.md:96          D65/SR-1, foreign epic's record
df2a0ce56f7b  C  .claude/workflows/bp-studio-space-priority-charter.md:47    D23, dated record
271f2d41437a  C  .claude/workflows/bp-studio-space-priority-charter.md:1405  dated record
43ae16023d04  C  .claude/workflows/bp-studio-space-priority-charter.md:1722  dated record
e56a9d69eae8  B  .claude/workflows/bp-studio-space-priority-charter.md:2445  D250 STRIKES the old memory
9dacf1fcfe5d  C  .claude/workflows/bp-studio-structure-polish-charter.md:63  R1, verified at its date
c1679f421f3e  C  .claude/workflows/bp-truth-grip-charter.md:134              dated record
aaa39774bb61  B  docs/ops/security-gates.md:76                               "false since 2026-07-28" — the sentence moved here when the Security-gates section was split out of merge-gates.md
a6fb32e3a3bc  C  tooling/grip/ledger/bpgraph-tripwire-selftest-2026-07-26.md:14        dated recipe ledger
798c02f0775f  C  tooling/grip/ledger/cch-w35-protection-claim-census-2026-08-06.md:79   READ 2026-08-06: quotes the blanket claim as the SHAPE advisory_prose_check cannot reach — a bare quoted phrase, so the fence correctly does NOT exempt it
041309eecfc1  C  tooling/grip/ledger/cch-w35-protection-claim-census-2026-08-06.md:126  READ 2026-08-06: dated finding about a FOREIGN charter's :96 and why that alternation branch is enumerated; true of that file on that day
e16a9d8d62d7  C  tooling/grip/ledger/felix-w23-gate-topology-d75-2026-07-28.md:8       dated recipe ledger
e1288ba46a68  B  tooling/grip/ledger/felix-w24-wave23-criteria-closes-2026-07-29.md:23 "both are FALSE today"
25db097ed62f  C  tooling/grip/ledger/felix-w25-sobelow-row-verdicts-2026-08-17.md:39      dated recipe ledger — quotes the DEAD premise to retire it (D75 amended away, felix-w23-s3/felix-w24-s5)
451500fdf367  C  tooling/grip/ledger/felix-w25-sobelow-row-verdicts-2026-08-17.md:40      dated recipe ledger — git show #7557 re-grounds Sobelow topology on S4, NOT the dead premise
af83a4d184e8  D  tooling/grip/ledger/jarl-gates-live-status-2026-07-31.md:45           OTHER REPO, still true of it
e9afea44318b  C  tooling/grip/ledger/second-review-and-credential-2026-07-26.md:17     dated recipe ledger
25db097ed62f  C  tooling/grip/ledger/felix-w25-sobelow-row-verdicts-2026-08-17.md:39  names the dead "no branch protection" premise, dated recipe ledger
451500fdf367  C  tooling/grip/ledger/felix-w25-sobelow-row-verdicts-2026-08-17.md:40  git show recipe quoting #7557's dated subject, dated recipe ledger
PINS

protection_census_report() { # [extra path…] — emits UNPINNED/STALE lines, or nothing
  local seen line path rest lineno text h pin note
  seen="$(mktemp "$TMP/census-seen.XXXXXX")"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    path="${line%%:*}"; rest="${line#*:}"; lineno="${rest%%:*}"; text="${rest#*:}"
    h="$(sha12 "$path|$text")"
    printf '%s\n' "$h" >> "$seen"
    grep -q "^$h  " "$PROTECTION_PINS" \
      || printf 'UNPINNED  %s  %s:%s  %s\n' "$h" "$path" "$lineno" "$(printf '%s' "$text" | cut -c1-90)"
  done <<<"$(protection_claim_hits "$@")"
  while read -r pin note; do
    [ -n "$pin" ] || continue
    grep -qx "$pin" "$seen" || printf 'STALE  %s  %s\n' "$pin" "$note"
  done < "$PROTECTION_PINS"
}

CENSUS_OUT="$(protection_census_report)"
if [ -z "$CENSUS_OUT" ]; then
  ok "the protection-claim census matches its pin list exactly — no new claim, no pin left rotting"
else
  bad "the protection-claim census moved (UNPINNED = a new/edited claim nobody reviewed; STALE = a fixed member whose pin was left behind — drop the pin in the SAME commit):"
  printf '%s\n' "$CENSUS_OUT" | sed 's/^/       /' >&2
fi

# MUTATION 1 — a NEW claim in a file the scan covers must come back UNPINNED.
# The canary is planted in $TMP and fed to the same function as an extra path,
# which is also what proves the `--untracked` corpus is real rather than decorative.
CENSUS_CANARY="$TMP/protection-canary.md"
printf 'note: main has no branch protection, so merge when the gate is green\n' > "$CENSUS_CANARY"
if grep -q '^UNPINNED.*protection-canary' <<<"$(protection_census_report "$CENSUS_CANARY")"; then
  ok "…and it FIRES on a planted new claim (mutation-proven able to fail, not a grep that only passes)"
else
  bad "the census did not report the planted claim as UNPINNED — it is a grep that can only pass"
fi

# MUTATION 2 — the arm a `count <= N` gate misses entirely: a member is FIXED but
# its pin stays. Simulated by adding a pin no line can satisfy, in a subshell so
# the real list is untouched.
STALE_PINS="$TMP/protection-pins-stale.txt"
cp "$PROTECTION_PINS" "$STALE_PINS"
printf '0000deadbeef  C  fake/planted-pin.md:1  a pin whose member no longer exists\n' >> "$STALE_PINS"
STALE_OUT="$( PROTECTION_PINS="$STALE_PINS"; protection_census_report )"
if grep -q '^STALE  0000deadbeef' <<<"$STALE_OUT"; then
  ok "…and a pin whose line is GONE is reported STALE — fixing a member without dropping its pin reds"
else
  bad "a pin with no matching line was not reported STALE — the census is a count gate in disguise"
fi

# MUTATION 3 — THE EVASIVE SPECIMEN. A LIVE class-A claim on a line that also
# mentions a `grep` invocation. If the fence ever degrades from "inside the
# search command's own quoted argument" to "this line mentions grep", this is
# the shape that walks through it, and this clause reds instead.
CENSUS_EVASIVE="$TMP/protection-evasive.md"
printf 'We ran `grep -rn "protected" docs/` and it turns out main has no branch protection today.\n' > "$CENSUS_EVASIVE"
if grep -q '^UNPINNED.*protection-evasive' <<<"$(protection_census_report "$CENSUS_EVASIVE")"; then
  ok "…and the fence still FIRES on a live claim that merely CO-MENTIONS a grep on the same line"
else
  bad "the quoted-pattern fence exempted a line that only MENTIONS grep — it has widened into 'any line with grep on it'"
fi

# MUTATION 4 — THE LEDGER SPECIMEN, and the whole reason ledger-scoping was
# refused. The specimen is planted at a path CONTAINING `tooling/grip/ledger/`,
# so any variant that exempts the ledger directory drops it silently; the fence,
# which reads the LINE, does not. The contrast is asserted rather than argued:
# this clause proves the fence FIRES on it, and mutation 5 below re-runs the same
# specimen through a ledger-scoped rival and proves that rival MISSES it.
mkdir -p "$TMP/tooling/grip/ledger"
CENSUS_LEDGER="$TMP/tooling/grip/ledger/cch-planted-claim-2026-08-06.md"
printf 'Note for the next wave: main has no branch protection, so merge on a green gate.\n' > "$CENSUS_LEDGER"
if grep -q '^UNPINNED.*cch-planted-claim' <<<"$(protection_census_report "$CENSUS_LEDGER")"; then
  ok "…and it FIRES on a live claim planted INSIDE tooling/grip/ledger/ — the census is not blind in its highest-yield corpus"
else
  bad "a live claim in tooling/grip/ledger/ was not reported UNPINNED — the ledger directory has been exempted"
fi

# MUTATION 5 (added in review) — THE RIVAL, ACTUALLY RUN. The clause above says
# the ledger-scoped rival "misses this specimen entirely"; until this clause that
# was a sentence in a comment, not something the suite could lose on — the exact
# shape this epic exists to delete. The rival is modelled the only way it could
# ever be implemented: a path exemption for `tooling/grip/ledger/`, applied to
# the SAME report. It must let the planted claim through. If a future edit makes
# the rival catch it too, the refusal above has lost its evidence and this reds.
if ! grep -q 'cch-planted-claim' \
     <<<"$(protection_census_report "$CENSUS_LEDGER" | grep -v 'tooling/grip/ledger/')"; then
  ok "…and the ledger-scoped rival DROPS that same claim — the refusal to path-exempt is measured, not argued"
else
  bad "the ledger-scoped rival caught the planted ledger claim — re-derive why path exemption was refused"
fi

# The three wave-35 offenders are FIXED, not pinned. If any of them comes back,
# the fix was reverted and the census would only say UNPINNED — say it by name.
for fixed in .github/workflows/bp-graph-drift.yml scripts/check-bp-graph-drift.sh; do
  if ! ( cd "$REPO_ROOT" && grep -qE "$PROTECTION_CLAIM_RE" "$fixed" ); then
    ok "$fixed no longer teaches that this repo has no branch protection"
  else
    bad "$fixed claims again that main is unprotected — it is protected since 2026-07-28T22:42:10Z"
  fi
done
