#!/usr/bin/env bash
# deploy-instance-pause.test.sh: a push deploys the content server only after
# its autoupdate pause state in Cloud has clearly read "not paused".
#
# PART A runs the real "read" step of deploy.yml's `instance-pause` job, once for
# each way the read can go. The script it sends over SSH runs too: `ssh`,
# `docker` and `curl` are shell functions here, jq is real.
# PART B judges the real `if:` of `instance` for each of those answers, for an
# `instance-pause` that failed, timed out or never ran, and for a dispatch.
# PART C: what the run says about a server it did not deploy to.
#
# The steps and conditions are read out of the workflow with a YAML parser, never
# copied. Nothing here reaches the network, a credential or a server.
#
# Usage: deploy-instance-pause.test.sh [deploy.yml]
# EXIT CODES: 0 every case passed, 1 a case failed, 2 the harness could not run.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 2
WORKFLOW="${1:-.github/workflows/deploy.yml}"
command -v jq >/dev/null || { echo "HARNESS-UNAVAILABLE: no jq" >&2; exit 2; }
python3 -c 'import yaml' 2>/dev/null || { echo "HARNESS-UNAVAILABLE: no python3 with PyYAML" >&2; exit 2; }
[ -f "$WORKFLOW" ] || { echo "HARNESS-UNAVAILABLE: $WORKFLOW missing" >&2; exit 2; }
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir || exit 2

# wf step JOB [ID]  the run: body of that job's step (its only one with no ID)
# wf runs JOB EVENT INSTANCE PAUSE_RESULT PAUSED [INSTANCE_RESULT CP_RESULT CANCELLED]
#                   "yes" or "no": would GitHub run JOB?
# wf env JOB ID NAME, then as for runs: "yes" when that variable reads true
# wf text JOB       every string of the job, joined
cat > "$TMP/wf.py" <<'PY'
import importlib.util, sys, yaml
wf, what, job, *rest = sys.argv[1:]
job_def = yaml.safe_load(open(wf))["jobs"].get(job)
if job_def is None:
    print("no job " + job); sys.exit(3)
if what == "step":
    steps = [s for s in job_def["steps"] if "run" in s and (not rest or s.get("id") == rest[0])]
    if len(steps) != 1:
        print("%d steps match" % len(steps)); sys.exit(3)
    sys.stdout.write(steps[0]["run"])
elif what == "text":
    def strings(v):
        if isinstance(v, dict): return [t for x in v.values() for t in strings(x)]
        if isinstance(v, list): return [t for x in v for t in strings(x)]
        return [str(v)]
    print("\n".join(strings(job_def)))
else:
    if what == "env":
        step_id, name, *rest = rest
        condition = "always() && (%s) == 'true'" % next(s for s in job_def["steps"] if s.get("id") == step_id)["env"][name]
    else:
        condition = job_def.get("if")
    # The evaluator the Elixir fold proof uses for `if:` expressions.
    spec = importlib.util.spec_from_file_location("ev", "scripts/fold-coverage-proof-switch.py")
    ev = importlib.util.module_from_spec(spec); spec.loader.exec_module(ev)
    event, instance, pause_result, paused, inst_result, cp_result, cancelled = (rest + ["skipped", "skipped", "no"][len(rest) - 4:])[:7]
    results = {"changes": "success", "instance-pause": pause_result, "instance": inst_result, "control-plane": cp_result}
    ctx = {"needs.%s.result" % k: v for k, v in results.items()}
    ctx.update({"github.event_name": event, "github.ref": "refs/heads/main", "needs.changes.outputs.instance": instance,
                "needs.instance-pause.outputs.paused": paused})
    needs = job_def.get("needs") or []
    needs = [needs] if isinstance(needs, str) else needs
    status = {"always": True, "cancelled": cancelled == "yes", "success": all(results[n] == "success" for n in needs),
              "failure": any(results[n] == "failure" for n in needs)}
    print("yes" if ev.evaluate(condition, ctx, status) else "no")
PY
wf() { python3 "$TMP/wf.py" "$WORKFLOW" "$@"; }

# Behind every stand-in below there is one that refuses, first in the path. A case
# that lacks its own, or is passed by `command curl`, asks that one and never the
# network. The call is written down, and any call written down fails the file: an
# exit code alone can be swallowed by the step under test.
REFUSED="$TMP/refused"
: > "$REFUSED"
mkdir -p "$TMP/refuse" || exit 2
for tool in curl ssh docker gh; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\necho "no stand-in for: %s $*" >&2\nexit 97\n' "$tool" "$REFUSED" "$tool" > "$TMP/refuse/$tool" &&
    chmod +x "$TMP/refuse/$tool" || exit 2
done
export PATH="$TMP/refuse:$PATH"
none_refused() { [ ! -s "$REFUSED" ]; }

TOKEN=stand-in-token
HOST=content.example
ssh() { # the last argument is the script for the far side
  [ "${T_SSH_RC:-0}" = 0 ] || return "$T_SSH_RC"
  local script=""
  for script; do :; done
  bash -c "$script"
}
docker() {
  case "$1" in
    ps)   [ "${T_NO_CONTAINER:-}" = 1 ] || echo c1 ;;
    exec) [ "${T_NO_TOKEN:-}" = 1 ] || echo "$T_TOKEN" ;;
  esac
}
curl() {
  local out=""
  while [ $# -gt 0 ]; do
    if [ "$1" = -o ]; then out="$2"; shift; fi
    shift
  done
  printf '%s' "${T_BODY-}" > "$out"
  printf '%s' "${T_HTTP:-200}"
  return "${T_CURL_RC:-0}"
}
export -f ssh docker curl

wf step instance-pause read > "$TMP/read.raw" || { echo "HARNESS-UNAVAILABLE: no read step: $(cat "$TMP/read.raw")" >&2; exit 2; }
grep -q /tmp/deploy_key "$TMP/read.raw" || { echo "HARNESS-UNAVAILABLE: the key file moved" >&2; exit 2; }
sed "s#/tmp/deploy_key#$TMP/deploy_key#g" "$TMP/read.raw" > "$TMP/read.sh"

READ_OUT=""
read_state() { # VAR=value...: runs the step as the runner does; sets PAUSED, REASON, READ_OUT
  : > "$TMP/output"; : > "$TMP/summary"
  local rc=0
  READ_OUT="$(env DEPLOY_SSH_KEY=stand-in-key CP_HOST=cp.example GUERRILLA_HOST="$HOST" T_TOKEN="$TOKEN" \
    GITHUB_WORKSPACE="$PWD" GITHUB_OUTPUT="$TMP/output" GITHUB_STEP_SUMMARY="$TMP/summary" "$@" \
    bash -e "$TMP/read.sh" 2>&1)" || rc=$?
  PAUSED="$(sed -n 's/^paused=//p' "$TMP/output")"
  REASON="$(sed -n 's/^reason=//p' "$TMP/output")"
  [ "$rc" -eq 0 ] || PAUSED="the step exited $rc"
}

row() { printf '{"barkparks":[{"host":"other.example","autoupdate_paused":false},{"host":"%s"%s}]}' "$HOST" "$1"; }
expect() { # name, want paused, want deploy, VAR=value...
  local name="$1" want="$2" deploy="$3" got; shift 3
  read_state "$@"
  got="$(wf runs instance push true success "$PAUSED")"
  if [ "$PAUSED" = "$want" ] && [ "$got" = "$deploy" ]; then ok "$name -> $want, deploys: $got"
  else bad "$name -> wanted $want, deploys: $deploy; got '$PAUSED', deploys: $got"; fi
  case "$READ_OUT$(cat "$TMP/output" "$TMP/summary")" in *"$TOKEN"*) bad "$name: the token is in the output" ;; esac
  if [ "$want" = unknown ] && [ -z "$REASON" ]; then bad "$name: no reason is given"; fi
}

section "A. each way the read can go, and whether a push then deploys"
expect "A1 not paused"                       false   yes T_BODY="$(row ',"autoupdate_paused":false')"
expect "A2 paused"                           true    no  T_BODY="$(row ',"autoupdate_paused":true')"
expect "A3 SSH fails"                        unknown no  T_SSH_RC=255
expect "A4 no container"                     unknown no  T_NO_CONTAINER=1
expect "A5 no token"                         unknown no  T_NO_TOKEN=1
expect "A6 HTTP 500"                         unknown no  T_HTTP=500 T_BODY="$(row ',"autoupdate_paused":false')"
expect "A7 HTTP 401"                         unknown no  T_HTTP=401 T_BODY='{"error":"unauthorized"}'
expect "A8 curl times out"                   unknown no  T_CURL_RC=28 T_HTTP=000
expect "A9 no row for the host"              unknown no  T_BODY='{"barkparks":[{"host":"other.example","autoupdate_paused":false}]}'
expect "A10 an empty list"                   unknown no  T_BODY='{"barkparks":[]}'
expect "A11 the field is absent"             unknown no  T_BODY="$(row '')"
expect "A12 the field is null"               unknown no  T_BODY="$(row ',"autoupdate_paused":null')"
expect "A13 the field is a word"             unknown no  T_BODY="$(row ',"autoupdate_paused":"false"')"
expect "A14 bad JSON"                        unknown no  T_BODY='<html>busy</html>'
expect "A15 good JSON and then something"    unknown no  T_BODY="$(row ',"autoupdate_paused":false')}"
expect "A16 an empty body"                   unknown no  T_BODY=
expect "A17 DEPLOY_SSH_KEY is missing"       unknown no  DEPLOY_SSH_KEY= T_BODY="$(row ',"autoupdate_paused":false')"
expect "A18 CP_HOST is missing"              unknown no  CP_HOST= T_BODY="$(row ',"autoupdate_paused":false')"
expect "A19 GUERRILLA_HOST is missing"       unknown no  GUERRILLA_HOST= T_BODY="$(row ',"autoupdate_paused":false')"
expect "A20 two rows, one of them paused"    true    no  T_BODY='{"barkparks":[{"host":"'"$HOST"'","autoupdate_paused":false},{"host":"'"$HOST"'","autoupdate_paused":true}]}'
expect "A21 two rows, one without the field" unknown no  T_BODY='{"barkparks":[{"host":"'"$HOST"'","autoupdate_paused":false},{"host":"'"$HOST"'"}]}'

runs() { # name, want, args for wf runs
  local name="$1" want="$2" got; shift 2
  got="$(wf runs "$@")"
  if [ "$got" = "$want" ]; then ok "$name: $got"; else bad "$name: wanted $want, got $got"; fi
}

section "B. whether the instance job runs when instance-pause gave no answer, and on a dispatch"
runs "B1 instance-pause failed"                             no  instance push true failure ""
runs "B2 it failed after it had read not paused"            no  instance push true failure false
runs "B3 it timed out"                                      no  instance push true cancelled ""
runs "B4 it timed out after it had read not paused"         no  instance push true cancelled false
runs "B5 it was skipped"                                    no  instance push true skipped ""
runs "B6 it succeeded and said nothing"                     no  instance push true success ""
runs "B7 not paused, but the push does not touch the box"   no  instance push false success false
runs "B8 not paused, but the run was cancelled"             no  instance push true success false skipped skipped yes
runs "B9 a dispatch: instance-pause does not run"           no  instance-pause workflow_dispatch true "" ""
runs "B10 a dispatch for the box deploys"                   yes instance workflow_dispatch true skipped ""
runs "B11 a dispatch for the control plane alone does not"  no  instance workflow_dispatch false skipped ""

section "C. what the run says when the box was not deployed"
J=instance-not-deployed
runs "C1 unknown: the run says so"                          yes $J push true success unknown
runs "C2 instance-pause failed: the run says so"            yes $J push true failure ""
runs "C3 it timed out: the run says so"                     yes $J push true cancelled "" skipped skipped yes
runs "C4 it was skipped: the run says so"                   yes $J push true skipped ""
runs "C5 not paused: nothing to say"                        no  $J push true success false
runs "C6 paused: instance-pause has said it"                no  $J push true success true
runs "C7 the push does not touch the box: nothing to say"   no  $J push false skipped ""
runs "C8 a dispatch: nothing to say"                        no  $J workflow_dispatch true skipped ""
say_it() { # PAUSE_RESULT, PAUSE_REASON: prints log and summary
  : > "$TMP/summary"
  wf step $J > "$TMP/say.sh" || return 1
  env PAUSE_RESULT="$1" PAUSE_REASON="$2" GITHUB_STEP_SUMMARY="$TMP/summary" bash -e "$TMP/say.sh" > "$TMP/log" 2>&1
}
for case in "success|the control plane could not be reached over SSH|over SSH" "failure||ended as failure"; do
  IFS='|' read -r result reason want <<< "$case"
  if say_it "$result" "$reason" && grep -q '^::warning ' "$TMP/log"; then ok "C9 ($result) a warning"; else bad "C9 ($result) no warning"; fi
  for where in log summary; do
    if grep -q 'NOT deployed' "$TMP/$where" && grep -q "$want" "$TMP/$where" && grep -q 'Run workflow on main, with targets: instance' "$TMP/$where"; then
      ok "C10 ($result) the $where says it was not deployed, why, and how to deploy by hand"
    else bad "C10 ($result) the $where does not"; fi
  done
done
runs "C11 no delivery is recorded for a push where both were skipped" no  record-delivery push true success unknown skipped skipped
runs "C12 the control plane's own delivery is still recorded"         yes record-delivery push true success unknown skipped success
runs "C13 the control plane's success still checks the box"           yes convergence push true success unknown skipped success
# A push of api/ alone: the control plane is skipped too, so only the pause state
# can bring convergence in.
runs "C17 api/ alone, unknown: the box is still checked"              yes convergence push true success unknown skipped skipped
runs "C18 api/ alone, instance-pause failed: still checked"           yes convergence push true failure "" skipped skipped
runs "C19 api/ alone, it timed out: still checked"                    yes convergence push true cancelled "" skipped skipped yes
runs "C20 api/ alone, it failed after it had read paused: checked"    yes convergence push true failure true skipped skipped
runs "C21 api/ alone, paused: not checked"                            no  convergence push true success true skipped skipped
runs "C22 api/ alone, not paused and deployed: checked"               yes convergence push true success false success skipped
runs "C23 a push that touches neither, or superseded: not checked"    no  convergence push false skipped "" skipped skipped
runs "C24 a dispatch where both were skipped: not checked"            no  convergence workflow_dispatch false skipped "" skipped skipped
reads() { # name, want PAUSED, want UNREAD, args for wf runs from EVENT on
  local name="$1" want="$2 $3" got; shift 3
  got="$(wf env convergence check INSTANCE_PAUSED "$@") $(wf env convergence check INSTANCE_UNREAD "$@")"
  if [ "$got" = "$want" ]; then ok "$name: paused, unread = $got"; else bad "$name: paused, unread: wanted $want, got $got"; fi
}
reads "C25 paused"                                yes no  push true success true
reads "C26 unknown"                               no  yes push true success unknown
reads "C27 it failed after it had read paused"    no  yes push true failure true
reads "C28 not paused and deployed"               no  no  push true success false success
reads "C29 the push does not touch the box"       no  no  push false skipped ""
reads "C30 a dispatch"                            no  no  workflow_dispatch true skipped "" success

# C31-C33: the real check step, after a push of api/ alone whose pause state was
# not read. main and the boxes are a small repo of our own; gh and curl are stand-ins.
# REAL_GIT keeps the fetch off the network.
BOX="$TMP/box"
mkdir -p "$BOX/.github/workflows" "$BOX/api" "$BOX/deploy" && cp -R scripts "$BOX/" && cp deploy/*.sh "$BOX/deploy/" && cp "$WORKFLOW" "$BOX/.github/workflows/deploy.yml" || exit 2
box_git() { git -C "$BOX" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
box_commit() { box_git add -A && GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" box_git commit -qm "$2" && box_git rev-parse HEAD; }
box_git init -q -b main || exit 2
now="$(date +%s)"
SERVED="$(box_commit "$((now - 86400)) +0000" 'what the box serves')" || exit 2
echo changed > "$BOX/api/x.ex"
PUSHED="$(box_commit "$((now - 600)) +0000" 'a push of api/ alone')" || exit 2
wf step convergence check > "$TMP/check.sh" || { echo "HARNESS-UNAVAILABLE: no check step" >&2; exit 2; }
# curl is a file here: scripts/lib/bp-curl.sh calls it as `command curl`, which
# passes a function by.
mkdir -p "$TMP/bin" && cat > "$TMP/bin/curl" <<'CURL' && chmod +x "$TMP/bin/curl" || exit 2
#!/usr/bin/env bash
out=/dev/stdout
for url; do :; done
while [ $# -gt 0 ]; do if [ "$1" = -o ]; then out="$2"; fi; shift; done
case "$url" in
  https://barkpark.cloud/health) printf '{"git_sha":"%s"}' "$T_TIP" > "$out" ;;
  https://guerrilla.barkpark.cloud/status.json) printf '{"commit":"%s"}' "$T_BOX" > "$out" ;;
  *) echo "stand-in curl: not expected: $url" >&2; exit 97 ;;
esac
printf 200
CURL
converge() { # what the content server says it serves; other runs in flight
  (
    export T_BOX="$1" T_FLIGHT="$2" T_TIP="$PUSHED" REAL_GIT="$(command -v git)"
    git() { case "$1" in fetch) return 0 ;; rev-parse) echo "$T_TIP" ;; *) "$REAL_GIT" "$@" ;; esac; }
    gh() { case "$1 $*" in api*) date -u +%Y-%m-%dT%H:%M:%SZ ;; run*--status=queued*) [ -z "$T_FLIGHT" ] || echo "$T_FLIGHT" ;; esac; }
    export -f git gh
    PATH="$TMP/bin:$PATH"
    cd "$BOX" && : > "$TMP/output" && : > "$TMP/summary" &&
      env CP_RESULT=skipped INSTANCE_RESULT=skipped INSTANCE_PAUSED=false INSTANCE_UNREAD=true RUNNER_TEMP="$TMP" \
        GITHUB_RUN_ID=1 GITHUB_SHA="$PUSHED" GITHUB_REPOSITORY=o/r GITHUB_OUTPUT="$TMP/output" GITHUB_STEP_SUMMARY="$TMP/summary" \
        bash -e "$TMP/check.sh" > "$TMP/log" 2>&1
  )
}
told() { # name, want exit, want converged, words the detail must hold, args for converge
  local name="$1" want="$2" conv="$3" words="$4" rc=0; shift 4
  converge "$@" || rc=$?
  if [ "$rc" = "$want" ] && grep -qx "converged=$conv" "$TMP/output" &&
     grep '^detail=' "$TMP/output" | grep -q "NOT DEPLOYED by this run (pause state unknown).*$words"; then ok "$name (exit $rc)"
  else bad "$name: exit $rc, wanted $want; $(cat "$TMP/output")"; tail -5 "$TMP/log" >&2; fi
}
told "C31 the box lacks the push: the run is red and an issue is filed"          1 false "instance: STRANDED" "$SERVED" ""
told "C32 another deploy in flight may carry it: not red yet, an issue is filed" 0 false "instance: STRANDED" "$SERVED" "2 $PUSHED queued"
told "C33 the box has the push from another run: green"                          0 true  "instance: converged" "$PUSHED" ""
TEXT="$(wf text report-recorder-failure)"
if [[ "$TEXT" == *'needs.instance.result'* && "$TEXT" != *'Production is'*'running the merged commit'* ]]; then
  ok "C14 the recorder's report gives each host's result and does not say the box runs the commit"
else bad "C14 the recorder's report claims the box runs the commit"; fi
TEXT="$(wf text report-deploy-failure)"
if [[ "$TEXT" == *'needs.instance-pause.result'* && "$TEXT" != *'legitimately not dispatched'* ]]; then
  ok "C15 the failure report names instance-pause and does not call every skip legitimate"
else bad "C15 the failure report calls every skip legitimate"; fi
TEXT="$(wf text convergence)"
if [[ "$TEXT" == *'NOT DEPLOYED by this run (pause state unknown)'* ]]; then ok "C16 the convergence verdict says this run did not deploy the box"
else bad "C16 the convergence verdict does not say it"; fi

section "D. no case reached for the real curl, ssh, docker or gh"
if none_refused; then ok "D1 every call was to a stand-in of its own case"
else bad "D1 a case lacks its stand-in: $(sort -u "$REFUSED" | cut -c1-160 | tr '\n' ';')"; fi
for tool in curl ssh docker gh; do
  : > "$REFUSED"; rc=0
  (unset -f "$tool"; bash -c "command $tool one.example") > "$TMP/log" 2>&1 || rc=$?
  if [ "$rc" = 97 ] && ! none_refused && grep -qx "$tool one.example" "$REFUSED"; then ok "D2 $tool without a stand-in is refused, and D1 would fail"
  else bad "D2 $tool without a stand-in: exit $rc, $(cat "$REFUSED" "$TMP/log")"; fi
done

echo
harness_finish "deploy-instance-pause.test.sh"
