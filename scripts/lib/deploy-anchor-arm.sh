# shellcheck shell=bash
# deploy-anchor-arm.sh — does a deploy start its diff from the right run?
#
# deploy.yml's `changes` step picks an earlier run of the same workflow and
# diffs from its commit. Two production incidents came from picking the wrong
# one, and no other arm can see it: the path lists, the diff command and the
# regexes are all correct about the range they are given.
#
#   2026-09-18  the newest SUCCESSFUL run had deployed nothing. The range
#               collapsed and #19327 was never deployed, under a green run.
#   2026-12-25  GitHub answered `--status=success` with a list whose newest row
#               was 2.5 days old (run 51755261397). The step used it, missed the
#               09:04 deploy and deployed Cloud a second time.
#
# THE RULE: the diff starts at the newest run that DEPLOYED, or the step ends
# red with nothing written and a sentence that says what to do.
#
# This arm extracts the real step and runs it against a small git history and a
# `gh` that answers from a scenario directory. Every case compares the starting
# point, both outputs, the exit code and the number of waits EXACTLY, so a step
# that stopped early can never read as a step that chose well.
#
# Sourced by scripts/check-deployyml-filters.sh (which owns
# extract_changes_step) and by scripts/deploy-concurrency-check.test.sh (which
# uses deploy_gh_stub only).

# deploy_gh_stub <bin dir> — writes a `gh` and a `sleep` into it. The step finds
# them first on PATH. Both read or write $GH_FIX:
#
#   list         every run GitHub has, newest first, one per line:
#                "<id> <attempt> <sha> <branch> <conclusion>", "-" = still going
#   list.<n>     the answer to the nth question about the starting point, when
#                it differs from `list`
#   list.fail    exists: that question fails
#   filtered     what the same question gets when it carries --status=success,
#                when that answer is staler than `list` (2026-12-25)
#   legs         ids of the runs whose instance job succeeded
#   jobs.fail    "<id> <n>": the first n job lookups of that run fail
#   jobs.empty   ids of the runs whose job list names no deploy job
#   asked, looked, slept   one line per question about the list, per job lookup
#                          (when some of them fail), per wait
#
# `sleep` returns at once: the whole check runs inside every deploy.
deploy_gh_stub() {
  mkdir -p "$1" || return 1
  cat >"$1/sleep" <<'STUB' || return 1
#!/bin/sh
echo "$1" >>"$GH_FIX/slept"
STUB
  cat >"$1/gh" <<'STUB' || return 1
#!/usr/bin/env bash
set -u
what="${1:-} ${2:-}"
filter=.; fields=""; limit=20; branch=""; status=""
while [ $# -gt 0 ]; do
  case "$1" in
    --*=*) key="${1%%=*}"; val="${1#*=}"; shift ;;
    --*)   key="$1"; val="${2:-}"; shift; [ $# -eq 0 ] || shift ;;
    *)     shift; continue ;;
  esac
  case "$key" in
    --jq) filter="$val" ;; --json) fields="$val" ;; --limit) limit="$val" ;;
    --branch) branch="$val" ;; --status) status="$val" ;;
  esac
done
has() { [ -f "$GH_FIX/$1" ] && grep -qx "$2" "$GH_FIX/$1"; }
case "$what" in
  "run list")
    rows="$GH_FIX/list"
    # The superseded-at-start question is the one that asks for createdAt. It has
    # its own tests, so here nothing newer is on its way. Everything else is the
    # question about the starting point.
    case ",$fields," in *,createdAt,*) exit 0 ;; esac
    echo list >>"$GH_FIX/asked"
    n="$(grep -c . "$GH_FIX/asked")"
    if [ -f "$GH_FIX/list.fail" ]; then echo "HTTP 502" >&2; exit 1; fi
    if [ -f "$GH_FIX/list.$n" ]; then rows="$GH_FIX/list.$n"; fi
    if [ -n "$status" ] && [ -f "$GH_FIX/filtered" ]; then rows="$GH_FIX/filtered"; fi
    # Only the fields that were asked for come back, as with the real gh.
    jq -Rn --arg f "$fields" --arg b "$branch" --arg s "$status" --argjson l "$limit" '
      [inputs | select(length > 0) | split(" ")
       | {databaseId: (.[0] | tonumber), attempt: (.[1] | tonumber), headSha: .[2],
          headBranch: .[3],
          status: (if .[4] == "-" then "in_progress" else "completed" end),
          conclusion: (if .[4] == "-" then "" else .[4] end)}
       | select($b == "" or .headBranch == $b)
       | select($s == "" or .conclusion == $s or .status == $s)
       | with_entries(select(.key as $k | $f | split(",") | index($k)))][:$l]' "$rows" |
      jq -r "$filter"
    ;;
  "api repos/"*"/actions/runs/"*"/jobs"*)
    id="${what#*/runs/}"; id="${id%%/*}"
    if [ -f "$GH_FIX/jobs.fail" ]; then
      echo "$id" >>"$GH_FIX/looked"
      fails="$(awk -v id="$id" '$1 == id { print $2 }' "$GH_FIX/jobs.fail")"
      if [ "$(grep -cx "$id" "$GH_FIX/looked")" -le "${fails:-0}" ]; then
        # The real gh prints the error body on stdout and exits 1.
        printf '{"message":"Server Error"}'; echo "gh: HTTP 502" >&2; exit 1
      fi
    fi
    # `changes` succeeds on every run, so a selector that ignores names is wrong.
    leg=skipped; if has legs "$id"; then leg=success; fi
    if has jobs.empty "$id"; then
      printf '{"jobs":[{"name":"changes","conclusion":"success"}]}'
    else
      printf '{"jobs":[{"name":"changes","conclusion":"success"},{"name":"control-plane","conclusion":"skipped"},{"name":"instance","conclusion":"%s"}]}' "$leg"
    fi | jq -r "$filter"
    ;;
  *) echo "gh stub: unexpected call: $what" >&2; exit 97 ;;
esac
STUB
  chmod +x "$1/gh" "$1/sleep"
}

ANCHOR_TMP=""
anchor_cleanup() { [ -n "$ANCHOR_TMP" ] && rm -rf "$ANCHOR_TMP"; return 0; }

# C0 docs              where a too old starting point lands
# C1 cloud/a.ex        run 111, the last that deployed
# C2 api/lib/x.ex      merged after it, so instance must be true
# C3 docs              run 222, which deployed nothing
# C4 docs              this run, 999
# From C1: cp=false instance=true. From C0: cp=true (Cloud deployed again, as on
# 2026-12-25). From C3: both false (C2 lost, as on 2026-09-18).
anchor_fixture() {
  [ -n "$ANCHOR_TMP" ] && return 0
  ANCHOR_TMP="$(mktemp -d)"
  local dr="$ANCHOR_TMP/repo" n f
  mkdir -p "$dr/docs" "$dr/api/lib" "$dr/cloud"
  git -C "$dr" init -q
  : >"$ANCHOR_TMP/shas"
  n=0
  for f in docs/guide.md cloud/a.ex api/lib/x.ex docs/guide.md docs/guide.md; do
    printf 'line %s\n' "$n" >>"$dr/$f"
    git -C "$dr" add -A >/dev/null 2>&1
    git -C "$dr" -c user.email=t@t -c user.name=t commit -qm "C$n" >/dev/null 2>&1
    printf 'C%s %s\n' "$n" "$(git -C "$dr" rev-parse HEAD)" >>"$ANCHOR_TMP/shas"
    n=$((n + 1))
  done
  echo "GONE 0123456789012345678901234567890123456789" >>"$ANCHOR_TMP/shas"
  deploy_gh_stub "$ANCHOR_TMP/bin"
}

# Rows are written with C0..C4 for the commits; this puts the real shas in.
anchor_rows() {
  awk 'NR == FNR { sha[$1] = $2; next } { $3 = sha[$3]; print }' "$ANCHOR_TMP/shas" -
}

# anchor_scene — a fresh scenario: the healthy history, first attempt, a push.
# A case then changes only what it is about.
anchor_scene() {
  export GH_FIX="$ANCHOR_TMP/gh"
  rm -rf "$GH_FIX"; mkdir -p "$GH_FIX"
  : >"$GH_FIX/asked"; : >"$GH_FIX/slept"
  SCENE_STEP="$ANCHOR_TMP/changes-step.sh"
  SCENE_EVENT=push; SCENE_TARGETS=""; SCENE_ATTEMPT=1
  anchor_rows >"$GH_FIX/list" <<'ROWS'
999 1 C4 main -
222 1 C3 main success
111 1 C1 main success
50 1 C0 main success
ROWS
  printf '111\n50\n' >"$GH_FIX/legs"
}

# The list as GitHub had it before 111 and 222 existed.
anchor_old_rows() { printf '50 1 C0 main success\n' | anchor_rows; }

# anchor_judge <key> <want> <text the log must hold> <what the case is>
# <want> is "<start> cp=<v> instance=<v> rc=<n> waits=<n>". RED is the one
# allowed red: no starting point, nothing written, exit 1, and what to do.
# "any" is for a named server, where the starting point decides nothing.
anchor_judge() {
  local key="$1" want="$2" text="$3" what="$4"
  local out="$ANCHOR_TMP/gh_output" log="$ANCHOR_TMP/step.out" rc=0 start sha got
  case "$want" in RED*) want="none cp=none instance=none rc=1${want#RED}" ;; esac
  : >"$out"
  # `bash -e` is what the runner uses. T_BEFORE is C0, so a silent fall back to
  # this push's own range shows up as C0.
  ( cd "$ANCHOR_TMP/repo" && env -u DISPATCH_TARGETS -u DISPATCH_REASON \
      PATH="$ANCHOR_TMP/bin:$PATH" GITHUB_REPOSITORY=FRIKKern/barkpark \
      GITHUB_EVENT_NAME="$SCENE_EVENT" DISPATCH_TARGETS="$SCENE_TARGETS" \
      GITHUB_RUN_ID=999 GITHUB_RUN_ATTEMPT="$SCENE_ATTEMPT" GITHUB_OUTPUT="$out" \
      T_SHA="$(awk '$1 == "C4" { print $2 }' "$ANCHOR_TMP/shas")" \
      T_BEFORE="$(awk '$1 == "C0" { print $2 }' "$ANCHOR_TMP/shas")" \
      bash --noprofile --norc -e "$SCENE_STEP" ) >"$log" 2>&1 || rc=$?
  sha="$(sed -n 's/^diff base: //p' "$log" | tail -1)"
  start="$(awk -v s="$sha" '$2 == s { print $1 }' "$ANCHOR_TMP/shas")"
  got="${start:-${sha:-none}}"
  case "$want" in any*) got=any ;; esac
  # Every value written, not the last one: a step that writes twice is wrong.
  got="$got $(awk -F= '{ v[$1] = v[$1] (v[$1] == "" ? "" : ",") $2 }
    END { print "cp=" (v["cp"] == "" ? "none" : v["cp"]), "instance=" (v["instance"] == "" ? "none" : v["instance"]) }' "$out")"
  got="$got rc=$rc waits=$(grep -c . "$GH_FIX/slept" || true)"
  if [ "$got" = "$want" ] && grep -qF -- "$text" "$log" &&
     { [ "$rc" -eq 0 ] || [ "$SCENE_TARGETS" = nonsense ] || grep -q '^::error.*Do not start or re-run a deploy to clear this\..*tell the person who runs the servers' "$log"; }; then
    echo "  anchor   $what  ->  $got"
    return 0
  fi
  {
    echo "  ANCHOR[$key]  $what"
    echo "           wanted $want, and the log to say: $text"
    echo "           got    $got"
    grep -E '^(::|anchor:|diff base:)' "$log" | tail -4 | cut -c1-230 | sed 's/^/           log    /'
  } >&2
  ANCHOR_FAILED="$ANCHOR_FAILED $key"
  return 0
}

# The step body with a child that eats the loop's stdin, as an `ssh` without -n
# does. The loop then sees one run and stops, and `read` cannot tell.
anchor_plant_drain() {
  awk '{ print } /^[[:space:]]*while read -r cand_id cand_sha; do$/ { print "cat >/dev/null || true"; n++ }
       END { exit n != 1 }' "$1" >"$2"
}

# check_anchor <yml> <label> — 0 when every case below holds. Leaves the keys of
# the failed ones in ANCHOR_FAILED, which is what the selftest compares.
check_anchor() {
  local yml="$1" label="$2" t i
  if ! command -v python3 >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "HARNESS-UNAVAILABLE[$label]: python3 and jq are both required — the anchor arm cannot run." >&2
    return 2
  fi
  anchor_fixture
  local step="$ANCHOR_TMP/changes-step.sh" seen
  if ! extract_changes_step "$yml" "$step" 2>"$ANCHOR_TMP/extract.err"; then
    echo "FAIL[$label]: could not extract the 'changes' job's step id 'f': $(cat "$ANCHOR_TMP/extract.err")" >&2
    return 1
  fi
  # --selftest judges some thirty copies of the workflow, and most of them leave
  # this step alone. The same step that already passed gets the same answer.
  seen="$ANCHOR_TMP/passed.$(cksum <"$step" | tr ' ' .)"
  if [ -f "$seen" ]; then cat "$seen"; ANCHOR_FAILED=""; return 0; fi
  ANCHOR_FAILED=""
  local good="C1 cp=false instance=true rc=0" again="Do not start or re-run a deploy to clear this"
  {
    # ── the right run ─────────────────────────────────────────────────────────
    anchor_scene
    anchor_judge no-leg "$good waits=0" "" "the newest success deployed NOTHING"
    anchor_scene
    anchor_judge count "$good waits=0" "anchor: candidates examined 2 of 3 listed" "the log says how many runs were looked at"
    anchor_scene; echo 222 >>"$GH_FIX/legs"
    anchor_judge newest "C3 cp=false instance=false rc=0 waits=0" "" "the newest success DID deploy"
    anchor_scene; sed -i.bak '/^222/s/success/failure/' "$GH_FIX/list"; echo 222 >>"$GH_FIX/legs"
    anchor_judge failed-run "$good waits=0" "" "the newest run failed after one server was deployed"
    anchor_scene; sed -i.bak '/^222/s/ main / elsewhere /' "$GH_FIX/list"; echo 222 >>"$GH_FIX/legs"
    anchor_judge branch "$good waits=0" "" "the newest success ran on another branch"
    anchor_scene
    { sed -n 1p "$GH_FIX/list"
      i=400; while [ "$i" -gt 355 ]; do sed -n '2s/^222/'"$i"'/p' "$GH_FIX/list"; i=$((i - 1)); done
      sed -n '3,$p' "$GH_FIX/list"; } >"$GH_FIX/long" && mv "$GH_FIX/long" "$GH_FIX/list"
    anchor_judge no-47 "$good waits=0" "" "the last deploy is run number 47 in the list"

    # ── a list that is not this run's ─────────────────────────────────────────
    anchor_scene; anchor_old_rows >"$GH_FIX/filtered"
    anchor_judge dec-25 "$good waits=0" "" "2026-12-25: the success filter answers with an old list"
    anchor_scene; anchor_old_rows | tee "$GH_FIX/list.1" >"$GH_FIX/list.2"
    anchor_judge late "$good waits=2" "" "an old list twice, then a fresh one"
    anchor_scene; anchor_old_rows >"$GH_FIX/list"
    anchor_judge stale "RED waits=4" "$again" "the list stays old"
    anchor_scene; { echo "1200 1 C4 main success" | anchor_rows; anchor_old_rows; } >"$GH_FIX/list"
    anchor_judge newer-id "RED waits=4" "$again" "the list holds a newer run, but not this one"
    anchor_scene; : >"$GH_FIX/list"
    anchor_judge empty "RED waits=4" "$again" "the list is empty"
    anchor_scene; : >"$GH_FIX/list.fail"
    anchor_judge no-answer "RED waits=4" "$again" "the list cannot be fetched"
    anchor_scene; SCENE_ATTEMPT=2; sed -i.bak 's/^999 1/999 2/' "$GH_FIX/list"
    anchor_judge re-run "$good waits=0" "" "attempt 2, and the list has attempt 2"
    anchor_scene; SCENE_ATTEMPT=2
    anchor_judge old-attempt "RED waits=4" "$again" "attempt 2, but the list still has attempt 1"

    # ── a fresh list that proves nothing ──────────────────────────────────────
    anchor_scene; sed -i.bak 's/ success$/ failure/' "$GH_FIX/list"
    anchor_judge no-success "RED waits=0" "none of them succeeded" "no run in the list succeeded"
    anchor_scene; : >"$GH_FIX/legs"
    anchor_judge none-deployed "RED waits=0" "none of them deployed" "runs succeeded, but none deployed"
    anchor_scene; echo 222 >>"$GH_FIX/legs"; echo "222 99" >"$GH_FIX/jobs.fail"
    anchor_judge jobs-fail "RED waits=4" "run 222" "the last deploy's jobs cannot be read"
    anchor_scene; echo 222 >>"$GH_FIX/legs"; echo "222 2" >"$GH_FIX/jobs.fail"
    anchor_judge jobs-late "C3 cp=false instance=false rc=0 waits=2" "" "its jobs can be read the third time"
    anchor_scene; echo 222 >"$GH_FIX/jobs.empty"
    anchor_judge jobs-empty "RED waits=4" "run 222" "its job list names no deploy job"
    anchor_scene; echo "222 1 GONE main success" | anchor_rows >>"$GH_FIX/list"; sed -i.bak '2,4d' "$GH_FIX/list"; echo 222 >>"$GH_FIX/legs"
    anchor_judge gone "RED waits=0" "is not in this checkout" "the last deploy's commit is not in the checkout"
    anchor_scene; SCENE_STEP="$ANCHOR_TMP/drained.sh"
    if ! anchor_plant_drain "$step" "$SCENE_STEP"; then
      echo "  ANCHOR[drained]  the loop header is not there exactly once, so nothing was planted" >&2
      ANCHOR_FAILED="$ANCHOR_FAILED drained"
    else
      anchor_judge drained "RED waits=0" "looked at 1 of 3" "something in the loop eats the list"
    fi

    # ── started by hand ───────────────────────────────────────────────────────
    for t in "cp cp=true instance=false" "instance cp=false instance=true" "both cp=true instance=true"; do
      anchor_scene; : >"$GH_FIX/list.fail"; SCENE_EVENT=workflow_dispatch; SCENE_TARGETS="${t%% *}"
      anchor_judge "hand-${t%% *}" "any ${t#* } rc=0 waits=0" "MANUAL REPLAY: targets=${t%% *}" "by hand with targets=${t%% *}, list down"
    done
    anchor_scene; SCENE_EVENT=workflow_dispatch; SCENE_TARGETS=auto
    anchor_judge hand-auto "$good waits=0" "MANUAL REPLAY: targets=auto" "by hand with targets=auto"
    anchor_scene; : >"$GH_FIX/list.fail"; SCENE_EVENT=workflow_dispatch; SCENE_TARGETS=auto
    anchor_judge hand-auto-down "RED waits=4" "$again" "by hand with targets=auto, list down"
    anchor_scene; SCENE_EVENT=workflow_dispatch; SCENE_TARGETS=nonsense
    anchor_judge hand-nonsense "any cp=none instance=none rc=1 waits=0" "unknown targets input" "by hand with an unknown target"
  } >"$ANCHOR_TMP/verdict"
  cat "$ANCHOR_TMP/verdict"
  if [ -n "$ANCHOR_FAILED" ]; then
    echo "FAIL[$label]: the 'changes' step can start from the wrong run, or stop without saying what to do:$ANCHOR_FAILED" >&2
    return 1
  fi
  cp "$ANCHOR_TMP/verdict" "$seen"
  return 0
}

# ── selftest ─────────────────────────────────────────────────────────────────

# anchor_mutant <keys that must fail> <old text> <new text> <what is taken away>
# The named cases must fail and every other one must hold: a case that fails for
# another change than its own says nothing.
anchor_mutant() {
  local want="$1" old="$2" new="$3" what="$4" real="$REPO_ROOT/$DEPLOY_YML_DEFAULT"
  local yml="$ANCHOR_TMP/mutant.yml"
  if ! python3 - "$real" "$yml" "$old" "$new" <<'PY'
import sys
src, dst, old, new = sys.argv[1:]
s = open(src).read()
if s.count(old) != 1 or old == new:
    sys.exit("the text to change is there %d times, wanted 1: %s" % (s.count(old), old))
open(dst, "w").write(s.replace(old, new))
PY
  then
    echo "SELFTEST FAIL: could not take away: $what" >&2
    return 1
  fi
  check_anchor "$yml" "mutant" >/dev/null 2>&1 || true
  if [ "${ANCHOR_FAILED# }" != "$want" ]; then
    echo "SELFTEST FAIL: without $what, wanted exactly [$want] to fail, got [${ANCHOR_FAILED# }]" >&2
    return 1
  fi
  echo "  ok: without $what  ->  red on $want"
}

anchor_selftest() {
  local rc=0
  local list='gh run list --workflow=deploy.yml --limit=100'
  local fresh='$1 == id && $2 == at { found = 1 }'
  local legs='length == 0 then "unlisted" else' none='[ -n "$base" ] || anchor_stop'
  anchor_fixture
  anchor_mutant "no-leg count no-47 dec-25 late re-run none-deployed drained hand-auto" \
    'if [ "$cand_legs" -gt 0 ]; then' 'if true; then' \
    "asking whether the run deployed" || rc=1
  anchor_mutant "no-leg count newest failed-run branch no-47 dec-25 late re-run no-success none-deployed jobs-fail jobs-late jobs-empty gone drained hand-auto" "$list" 'gh run list --workflow=deploy.yml --status=success --limit=100' \
    "an unfiltered list" || rc=1
  anchor_mutant "no-47" "$list" 'gh run list --workflow=deploy.yml --limit=30' \
    "all 100 runs" || rc=1
  anchor_mutant "late stale newer-id old-attempt" "$fresh" '{ found = 1 }' \
    "the demand that this run is in the list" || rc=1
  anchor_mutant "newer-id old-attempt" "$fresh" '$1 >= id { found = 1 }' \
    "the demand that it is this very run" || rc=1
  anchor_mutant "old-attempt" "$fresh" '$1 == id { found = 1 }' \
    "the demand that it is this attempt" || rc=1
  anchor_mutant "late stale newer-id empty no-answer old-attempt hand-auto-down" 'for try in 1 2 3 4 5; do
            [ "$try" -eq 1 ] || sleep 15
' 'for try in 1; do
' "asking again for the list" || rc=1
  anchor_mutant "count failed-run no-success drained" '$4 == "main" && $5 == "success"' '$4 == "main"' \
    "choosing only runs that succeeded" || rc=1
  anchor_mutant "branch" '$4 == "main" && $5 == "success"' '$5 == "success"' \
    "choosing only runs on main" || rc=1
  anchor_mutant "jobs-fail jobs-late" '</dev/null)" || cand_legs=""
              case' '</dev/null)" || cand_legs=0
              case' "treating an unread job list as unread" || rc=1
  anchor_mutant "jobs-empty" "if $legs" 'if false then "unlisted" else' \
    "the demand that the job list names a deploy job" || rc=1
  anchor_mutant "none-deployed" "$none" '[ -n "$base" ] || base="$cand_sha" || anchor_stop' \
    "the stop when no run deployed" || rc=1
  anchor_mutant "drained" '"$anchor_examined" -ne "$anchor_listed"' '"$anchor_examined" -lt 0' \
    "the count of runs looked at" || rc=1
  anchor_mutant "count" 'echo "anchor: candidates examined' ': "anchor: candidates examined' \
    "the printed count" || rc=1
  anchor_mutant "stale newer-id empty no-answer old-attempt no-success none-deployed jobs-fail jobs-empty gone drained hand-auto-down" 'who runs the servers."
            exit 1' 'who runs the servers."
            base="${{ github.event.before }}"' "the stop itself" || rc=1
  anchor_mutant "hand-cp hand-instance hand-both" 'if [ -n "$cp" ]; then' 'if false; then' \
    "settling a named server before the list is asked for" || rc=1
  return "$rc"
}
