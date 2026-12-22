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
# wf env JOB/NAME EVENT ...   the same for an expression in the env of JOB's step
# wf text JOB       every string of the job, joined
cat > "$TMP/wf.py" <<'PY'
import importlib.util, sys, yaml
wf, what, job, *rest = sys.argv[1:]
job, _, env_name = job.partition("/")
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
    expr = job_def.get("if")
    if what == "env":
        expr, status = next(s["env"][env_name] for s in job_def["steps"] if env_name in s.get("env", {})), {"success": True}
    print("yes" if ev.evaluate(expr, ctx, status) else "no")
PY
wf() { python3 "$TMP/wf.py" "$WORKFLOW" "$@"; }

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
expect "A22 two good answers in one"         unknown no  T_BODY="$(row ',"autoupdate_paused":false')$(row ',"autoupdate_paused":false')"
expect "A23 an answer that forges an output" unknown no  T_HTTP=$'500\nPAUSE_ERROR=x\nPAUSE_ERROR=paused=false'
if [ "$(grep -c . "$TMP/output")" = 2 ] && [ "$REASON" = "x paused=false" ]; then ok "A24 its reason stays on one line, as text"
else bad "A24 the reason broke out of its line: $(tr '\n' '|' < "$TMP/output")"; fi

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
J="instance-not-deployed"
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
# shellcheck disable=SC2016 # the reason is text, and must stay text
if say_it success '$(echo ran) `echo ran` "; echo ran; "' && ! grep -qx 'ran' "$TMP/log" && grep -qF '$(echo ran) `echo ran` "; echo ran; "' "$TMP/summary"; then
  ok "C10b a reason with shell in it is printed, not run"
else bad "C10b a reason with shell in it is not printed as it is"; fi
runs "C11 no delivery is recorded for a push where both were skipped" no  record-delivery push true success unknown skipped skipped
runs "C12 the control plane's own delivery is still recorded"         yes record-delivery push true success unknown skipped success
runs "C13 the control plane's success still checks the box"           yes convergence push true success unknown skipped success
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
# The convergence step and instance-not-deployed must agree on what "unknown" is.
differ="" tried=0
for event in push workflow_dispatch; do for instance in true false; do for result in success failure cancelled skipped; do for paused in true false unknown ""; do
  tried=$((tried + 1))
  a="$(wf runs $J $event $instance $result "$paused")"; b="$(wf env convergence/INSTANCE_UNREAD $event $instance $result "$paused")"
  [ "$a" = "$b" ] || differ="$differ [$event $instance $result '$paused': $a/$b]"
done; done; done; done
if [ "$tried" = 64 ] && [ -z "$differ" ]; then ok "C17 convergence calls the state unknown exactly when the run says so ($tried combinations)"
else bad "C17 they differ:$differ"; fi
if [ "$(wf env convergence/INSTANCE_PAUSED push true success true)$(wf env convergence/INSTANCE_PAUSED push true failure true)" = yesno ]; then
  ok "C18 convergence calls the box paused only after a read that finished"
else bad "C18 convergence calls the box paused after a read that did not finish"; fi

echo
harness_finish "deploy-instance-pause.test.sh"
