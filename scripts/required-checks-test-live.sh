# shellcheck shell=bash
# shellcheck disable=SC2153  # SPEC, ACK, TMP … are set by the suite before it sources this file
# required-checks-test-live.sh — the live stage of scripts/required-checks.test.sh:
# the --live stage on a throwaway protected branch.
#
# A MODULE, NOT A SCRIPT. The suite sources it after loading its helpers,
# scripts/required-checks-test-lib.sh and the ACK arrays, either in its own
# shell or in a lane subshell (RC_JOBS). The arm list, the lanes and the
# tally live in the suite; read its header first. The clauses below moved
# here verbatim from the old single file, section numbers unchanged.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks-test-live.sh: a module of scripts/required-checks.test.sh; run: bash scripts/required-checks.test.sh" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*) echo "required-checks-test-live.sh: bash is in POSIX mode; run: bash scripts/required-checks.test.sh" >&2; exit 2 ;;
esac
[ -n "${RC_SUITE:-}" ] || {
  echo "required-checks-test-live.sh: a module of scripts/required-checks.test.sh, sourced by it with the suite's helpers and fixtures loaded; run: bash scripts/required-checks.test.sh" >&2
  exit 2
}

# ═══ live stage ══════════════════════════════════════════════════════════════

live_stage() {
  section "LIVE — a throwaway PROTECTED branch: the 422, the non-convergence, the converged green"
  local repo branch
  repo="$(jq -r .repo "$SPEC")"
  branch="hgw3-s6-protection-probe"
  [ "$branch" != "$(jq -r .branch "$SPEC")" ] || { bad "the probe branch is the protected branch"; return; }

  local base
  base="$(gh api "repos/$repo/commits/$(jq -r .branch "$SPEC")" --jq .sha)"
  gh api -X POST "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$base" >/dev/null 2>&1 || true

  local cleanup_live
  cleanup_live() {
    gh api -X DELETE "repos/$repo/branches/$branch/protection" >/dev/null 2>&1 || true
    gh api -X DELETE "repos/$repo/git/refs/heads/$branch" >/dev/null 2>&1 || true
  }

  # (a) contexts alongside checks is a hard 422
  local out
  out="$(jq -n '{required_status_checks:{strict:false,contexts:[],checks:[{context:"Elixir gate",app_id:15368}]},enforce_admins:true,required_pull_request_reviews:null,restrictions:null}' \
        | gh api -X PUT "repos/$repo/branches/$branch/protection" --input - 2>&1 || true)"
  if grep -q "422" <<<"$out"; then
    ok "LIVE: contexts alongside checks returns 422 — the apply script never sends it"
  else
    bad "LIVE: contexts+checks did not 422: $(printf '%s' "$out" | head -2)"
  fi

  # (b) apply the real spec to the probe branch
  jq '.enforced = true | .branch = "'"$branch"'"' "$SPEC" > "$TMP/live-spec.json"
  if bash "$APPLY" --spec "$TMP/live-spec.json" --confirm >/dev/null 2>&1; then
    ok "LIVE: apply + verify agree on a freshly protected branch"
  else
    bad "LIVE: apply/verify failed on the probe branch"
  fi

  # (c) out-of-band mutation the PUT would NOT reset by omission.
  #     Two earlier drafts of this probe were FAKE: a PATCH on the protection
  #     url (no such verb) and a POST to …/protection/required_linear_history
  #     (404) both did nothing, and the assertion still read "RED" off an
  #     unrelated clause. So the mutation is a hand-rolled full PUT — the exact
  #     shape of the recipe in docs/ops/merge-gates.md — and it is CONFIRMED to
  #     have landed before anything is concluded from the red.
  bash "$APPLY" --payload --spec "$TMP/live-spec.json" \
    | jq '.required_linear_history = true' \
    | gh api -X PUT "repos/$repo/branches/$branch/protection" --input - >/dev/null 2>&1 || true
  if [ "$(gh api "repos/$repo/branches/$branch/protection" --jq '.required_linear_history.enabled' 2>/dev/null)" = "true" ]; then
    ok "LIVE: the out-of-band mutation landed (required_linear_history is true on the branch, and no spec asked for it)"
  else
    bad "LIVE: the out-of-band mutation did not land — the next assertion would be vacuous"
  fi
  local vout vrc=0
  vout="$(bash "$VERIFY" --spec "$TMP/live-spec.json" 2>&1)" || vrc=$?
  if [ "$vrc" -ne 0 ] && grep -q "DRIFT  required_linear_history" <<<"$vout"; then
    ok "LIVE: verify goes RED and names required_linear_history — the field the PUT does NOT reset by omission (D41)"
  else
    bad "LIVE: verify exit=$vrc and did not name required_linear_history: $(grep DRIFT <<<"$vout" | head -3)"
  fi

  # (d) re-apply converges it
  if bash "$APPLY" --spec "$TMP/live-spec.json" --confirm >/dev/null 2>&1; then
    ok "LIVE: re-apply CONVERGES the branch and verify goes green again"
  else
    bad "LIVE: re-apply did not converge the branch"
  fi

  cleanup_live
  if gh api "repos/$repo/branches/$branch/protection" >/dev/null 2>&1; then
    bad "LIVE: the probe branch is still protected — clean it up by hand"
  else
    ok "LIVE: probe branch and its protection removed"
  fi
}

if [ "$LIVE" -eq 1 ]; then
  live_stage
fi
