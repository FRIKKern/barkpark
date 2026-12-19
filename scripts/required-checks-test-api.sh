# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-api.sh — §10, §11 (live) of scripts/required-checks.test.sh:
# the API stage: §10 and §11's three live clauses (skipped under --hermetic).
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-api.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-api.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-api.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ the API stage — §10 and §11's three live clauses ════════════════════════
#
# EVERYTHING ABOVE THIS LINE IS HERMETIC. Everything below reads the live GitHub
# API, needs a token with ADMIN on this repo, and is therefore SKIPPED under
# --hermetic — which is the run CI blocks on. Measured with a failing `gh` shim
# on PATH: the four clauses in here are the ONLY ones that move.
api_stage() {
  section "10. the committed spec agrees with reality about whether protection exists"

  # This assertion follows the spec, not the calendar: while enforced is false the
  # branch MUST be unprotected; once the flip lands, the same assertion inverts and
  # an unprotected main is the failure. A test hard-coded to "main is unprotected"
  # would have to be deleted on the day it finally mattered.
  local protected=0
  gh api "repos/$(jq -r .repo "$SPEC")/branches/$(jq -r .branch "$SPEC")/protection" >/dev/null 2>&1 && protected=1
  if jq -e '.enforced == false' "$SPEC" >/dev/null; then
    if [ "$protected" -eq 0 ]; then
      ok "spec says enforced=false and main is unprotected — the flip belongs to hgw2-s7"
    else
      bad "main IS protected while the committed spec says enforced=false"
    fi
  else
    if [ "$protected" -eq 1 ]; then
      ok "spec says enforced=true and main is protected"
    else
      bad "the committed spec says enforced=true but main is NOT protected — the guard is claiming a gate that does not exist"
    fi
  fi

  section "11 (live half). full mode tracks the COMMITTED spec against reality"

  # THE SITE THE WHOLE EXIT-5 CONTRACT WAS BUILT FOR. This was
  # `if bash "$VERIFY" >/dev/null 2>&1` — any nonzero fell into `bad`, a MEASURED
  # BREACH of branch protection. On 2026-09-07 an E2BIG inside
  # scripts/lib/check-runs.sh made the feed unreadable, verify exited 1, and this
  # line reported "hgw2-s7's slice gate cannot pass" for hours over an input
  # nobody could read. The verdict and the hold now arrive as different integers,
  # so this routes them to different tallies. stderr is KEPT (it carries verify's
  # own BLOCKED: line, which is the only text that names what could not be read).
  #
  # AND THE REASON IS NEVER ALLOWED TO COME OUT EMPTY (task-244828df076d1138).
  # `grep -m1` matches nothing when verify dies BEFORE it can label its own
  # failure — no `gh` on PATH, a shell error, an OOM — and an empty tail after
  # the colon renders IDENTICALLY to the reason-free verdict this clause was
  # rewritten to kill. So the labelled line is a PREFERENCE, not a requirement:
  # with no marker, the last non-empty line of verify's own combined output is
  # quoted and SAID to be a fallback. And on any non-zero rc the whole of
  # verify's output is echoed under the verdict, so the operator reads the
  # verifier's own words, not this clause's summary of them.
  rc11_reason() {           # $@ = grep -e args, in preference order; reads RC11_OUT
    local line
    line="$(grep -m1 "$@" <<<"$RC11_OUT" || true)"
    if [ -n "$line" ]; then printf '%s' "$line"; return; fi
    line="$(grep -v '^[[:space:]]*$' <<<"$RC11_OUT" | tail -1 || true)"
    if [ -n "$line" ]; then printf 'no labelled line; verify last said: %s' "$line"; return; fi
    printf 'verify printed NOTHING on stdout or stderr'
  }
  rc11_dump() {             # verify's OWN output, verbatim, on the failing paths only
    echo "  ---- required-checks-verify.sh output (exit $RC11_RC) ----" >&2
    printf '%s\n' "$RC11_OUT" | sed 's/^/  | /' >&2
    echo "  ---- end required-checks-verify.sh output ----" >&2
  }
  RC11_OUT="$(bash "$VERIFY" 2>&1)" && RC11_RC=0 || RC11_RC=$?
  case "$RC11_RC" in
    0) ok "full mode is green on the COMMITTED spec (enforced=$(jq -r .enforced "$SPEC")) — hgw2-s7's slice gate passes" ;;
    5) blocked "full mode could not READ one of its inputs (verify exit 5), so this run has NO verdict about hgw2-s7's slice gate: $(rc11_reason -e '^BLOCKED:')"
       rc11_dump ;;
    *) bad "full mode reds on the committed spec (verify exit $RC11_RC) — hgw2-s7's slice gate cannot pass: $(rc11_reason -e '^FAIL:' -e DRIFT)"
       rc11_dump ;;
  esac

  if jq -e '.enforced == false' "$SPEC" >/dev/null; then
    if bash "$VERIFY" --spec "$FULLMUT" >/dev/null 2>&1; then
      bad "full mode PASSED with enforced=true against an unprotected main — it cannot fail"
    else
      ok "…and RED with enforced=true while main is unprotected (mutation-proven able to fail)"
    fi
  else
    # Post-flip. The flag inversion is green BY DESIGN (see above), so the
    # falsifying mutation is a context live protection does not publish.
    #
    # AND THE RED MUST BE THE RIGHT RED (wave 10). This clause used to assert
    # nothing but `verify exited non-zero`, which it does for a phantom context
    # AND for an unreadable protection API — so with the network down, or the
    # token lacking admin, it PASSED while proving nothing at all. It could not
    # tell its own claim from an outage. It now requires the phantom name to be
    # NAMED in the output, so a token-shaped red fails the clause instead of
    # satisfying it.
    local contentmut phantom cmout cmrc=0
    contentmut="$TMP/phantom-context.json"
    phantom="No workflow emits me"
    jq --arg p "$phantom" '.protection.required_status_checks.checks += [{"context":$p,"app_id":15368}]' \
      "$SPEC" > "$contentmut"
    cmout="$(bash "$VERIFY" --spec "$contentmut" 2>&1)" || cmrc=$?
    if [ "$cmrc" -eq 0 ]; then
      bad "full mode PASSED with a required context live protection does not carry — it cannot fail"
    elif grep -qF "MISSING from live: $phantom" <<<"$cmout"; then
      ok "…and RED *naming* the phantom context (mutation-proven able to fail post-flip, and proven to red for the RIGHT reason)"
    else
      bad "full mode red (exit $cmrc) without naming '$phantom' — that is an outage-shaped red, indistinguishable from the finding: $(grep -m2 -E 'FAIL|DRIFT' <<<"$cmout")"
    fi
    # THE INVERTED FLAG USED TO BE ASSERTED GREEN HERE, and that assertion was
    # the blindness written down as a requirement (cch-w51-s6). Post-flip the
    # branch IS protected, so a spec claiming `enforced=false` is not "a
    # committed, reviewable state" — it is a spec contradicting the live gate,
    # in the one direction the guard used to return 0 without reading. It must
    # red, and it must NAME the live contexts, or the red is outage-shaped.
    local imout imrc=0
    imout="$(bash "$VERIFY" --spec "$FULLMUT" 2>&1)" || imrc=$?
    if [ "$imrc" -eq 0 ]; then
      bad "full mode PASSED with enforced=false while the branch IS protected — the guard declined to look (cch-w51-s6)"
    elif grep -q "IS PROTECTED right now" <<<"$imout"; then
      ok "…and the INVERTED flag (enforced=false) REDS against a protected branch, naming the live contexts (the direction the guard used to skip)"
    else
      bad "full mode red on the inverted flag (exit $imrc) without naming the live protection — outage-shaped: $(grep -m2 FAIL <<<"$imout")"
    fi
  fi
}

# Under --hermetic the stage is skipped and says so. The arm is last in the
# suite's RC_ARMS, which is where the old single file ran it.
if [ "$HERMETIC" -eq 1 ]; then
  section "SKIPPED under --hermetic: §10 and §11's live half (4 clauses, all of them GitHub API reads)"
  echo "  Run without --hermetic, with a token carrying admin on this repo, to exercise them."
else
  api_stage
fi
