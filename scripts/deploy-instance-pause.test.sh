#!/usr/bin/env bash
# deploy-instance-pause.test.sh: nothing is put on the content server unless its
# autoupdate pause state in Cloud was read as "not paused" right before, in the
# job that puts it there, whatever started the run.
#
# It plays whole runs of deploy.yml. sim.py works out from the real `if:`,
# `needs:`, outputs and `env:` which jobs run, and runs for real every step that
# reaches the content server or reads or reports the pause, in order, with
# stand-ins for ssh, scp, docker, curl and timeout. On the content server the real
# deploy/instance-deploy.sh runs until it has its lock; what comes after counts as
# the deploy. The rest of the steps count as passed. A run is a push, a manual start, or a second attempt after "Re-run
# failed jobs" or "Re-run all jobs", which keep and forget the first answer.
#
# The workflow is read with a YAML parser, never copied. Nothing here reaches the
# network, a credential or a server.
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
mkdir -p "$TMP/bin" "$TMP/a" "$TMP/first" || exit 2

# sim.py EVENT CP INSTANCE ATTEMPT [cancelled] [inputs.NAME=VALUE]... [JOB=RESULT[:NAME=VALUE]]...
#   ATTEMPT  first, failed ("Re-run failed jobs") or all ("Re-run all jobs"). The
#            first attempt of the last two gets the answers in $FIRST, and its
#            deploy fails.
# The run keeps its files in $NOW, with the answers it gets in $NOW/a.
#   JOB=...  that job ends so, without being run.
# Prints one `name=value` a line: deployed, red, reads, told, leak, each job that
# did not get skipped, and convergence's INSTANCE_* variables.
cat > "$TMP/sim.py" <<'PY'
import importlib.util, os, re, shutil, subprocess, sys, yaml
wf, event, cp, instance, attempt, *rest = sys.argv[1:]
tmp = os.environ["NOW"]
jobs = yaml.safe_load(open(wf))["jobs"]
spec = importlib.util.spec_from_file_location("ev", "scripts/fold-coverage-proof-switch.py")
ev = importlib.util.module_from_spec(spec); spec.loader.exec_module(ev)
run_cancelled = "cancelled" in rest
inputs = {n: "" for n in ("targets", "reason", "break_deploy_lock")}
forced = {}
for r in rest:
    if r.startswith("inputs."):
        inputs.update([r[len("inputs."):].split("=", 1)])
    elif "=" in r:
        job, _, how = r.partition("=")
        result, _, outs = how.partition(":")
        forced[job] = (result, dict([outs.split("=", 1)] if outs else []))
needs = {j: [d["needs"]] if isinstance(d.get("needs"), str) else list(d.get("needs") or []) for j, d in jobs.items()}
order = []
while len(order) < len(jobs):
    order += [j for j in jobs if j not in order and all(n in order for n in needs[j])]
def above(j):
    return set(needs[j]).union(*[above(n) for n in needs[j]]) if needs[j] else set()
def code(step):
    return "\n".join(l for l in step.get("run", "").splitlines() if not l.strip().startswith("#"))
def real(job, step):
    return "run" in step and (job in ("instance-pause", "instance-not-deployed") or "GUERRILLA_HOST" in code(step) + str(step.get("env"))
                              or re.search(r"/tmp/instance-deploy|root@(?!\$\{?CP_HOST)", code(step)))
log = os.path.join(tmp, "log"); said = os.path.join(tmp, "said")

def play(kept, answers, deploy_rc):
    results, outputs, conv = {}, {}, {}
    for j in order:
        d = jobs[j]; reach = [n for n in order if n in above(j)]
        status = {"always": True, "cancelled": run_cancelled, "failure": any(results[n] == "failure" for n in reach),
                  "success": not run_cancelled and all(results[n] == "success" for n in reach)}
        ctx = {"github.event_name": event, "github.ref": "refs/heads/main"}
        for name, given in inputs.items():
            ctx["inputs." + name] = ctx["github.event.inputs." + name] = given
        for n in needs[j]:
            ctx["needs.%s.result" % n] = results[n]
            for name in re.findall(r"needs\.%s\.outputs\.([\w-]+)" % re.escape(n), str(d)):
                ctx["needs.%s.outputs.%s" % (n, name)] = outputs[n].get(name, "")
        if j in kept:
            results[j], outputs[j] = kept[j]; continue
        if not ev.evaluate(d.get("if"), ctx, status):
            results[j], outputs[j] = "skipped", {}; continue
        if j in forced:
            results[j], outputs[j] = forced[j]; continue
        # A secret of the production environment is empty in a job outside it, and
        # the job's token writes issues only when the job asks for that.
        prod = d.get("environment") == "production"
        may = (d.get("permissions") or {}).get("issues") == "write"
        secret = {"GITHUB_TOKEN": "may-write-issues" if may else "may-read"}
        if prod:
            secret.update(DEPLOY_SSH_KEY="stand-in-key", CP_HOST="cp.example", GUERRILLA_HOST="content.example")
        out, ok = {}, True
        def value(text, st):
            def one(m):
                e = m.group(1).strip()
                if e.startswith("secrets."): return secret.get(e[8:], "")
                if e == "github.token": return ""
                if e.startswith("steps."): return out.get(e.split(".")[1], {}).get(e.split(".")[3], "")
                if e in ctx: return str(ctx[e] or "")
                return "true" if ev.evaluate("always() && (%s)" % e, ctx, st) else "false"
            return re.sub(r"\$\{\{(.*?)\}\}", one, str(text))
        def step_env(step, st):
            return {k: value(v, st) for k, v in {**(d.get("env") or {}), **(step.get("env") or {})}.items()}
        place = os.path.join(tmp, "empty"); os.makedirs(place, exist_ok=True)
        for n, step in enumerate(d["steps"]):
            st = {"always": True, "cancelled": False, "failure": not ok, "success": ok}
            if j == "convergence" and step.get("id") == "check":
                conv = {k: v for k, v in step_env(step, st).items() if k.startswith("INSTANCE_")}
            if not ev.evaluate(step.get("if"), ctx, st): continue
            if "checkout@" in step.get("uses", ""):
                place = os.getcwd()
                listed = (step.get("with") or {}).get("sparse-checkout")
                if listed:
                    place = os.path.join(tmp, "sparse-" + j)
                    for f in listed.split():
                        os.makedirs(os.path.join(place, os.path.dirname(f)), exist_ok=True)
                        if os.path.exists(f): shutil.copy(f, os.path.join(place, f))
            if not real(j, step): continue
            files = {k: os.path.join(tmp, "%s-%s-%d" % (k, j, n)) for k in ("GITHUB_OUTPUT", "GITHUB_STEP_SUMMARY")}
            for f in files.values(): open(f, "w").close()
            env = {**os.environ, "RUNNER_TEMP": tmp, "GITHUB_WORKSPACE": place, "GITHUB_REPOSITORY": "o/r", "GITHUB_RUN_ID": "1",
                   "PAUSE_READ_WAIT": "0", "PAUSE_READ_FOR": os.environ.get("T_FOR", "0"), "T_JOB": j, "T_LOG": log, "T_ANSWERS": answers,
                   "T_DEPLOY_RC": deploy_rc, "TMPDIR": tmp, **files, **step_env(step, st)}
            r = subprocess.run(["bash", "-e", "-c", value(step["run"], st).replace("/tmp/deploy_key", tmp + "/deploy_key")],
                               cwd=place, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            with open(said, "a") as f: f.write(r.stdout + "".join(open(p).read() for p in files.values()))
            out[step.get("id") or "step %d" % n] = dict(l.split("=", 1) for l in open(files["GITHUB_OUTPUT"]).read().splitlines() if "=" in l)
            ok = ok and (r.returncode == 0 or bool(step.get("continue-on-error")))
        results[j] = "success" if ok else "failure"
        outputs[j] = {k: value(v, {}) for k, v in (d.get("outputs") or {}).items()}
        if j == "changes": outputs[j] = {"cp": cp, "instance": instance}
        if j == "convergence": outputs[j] = {"converged": "true"}
        if j == "record-delivery": outputs[j] = {"delivered": "true"}
    return results, outputs, conv

kept = {}
def clean():
    for f in (log, said): open(f, "w").close()
clean()
if attempt != "first":
    before, outs, _ = play({}, os.environ["FIRST"], "14")
    if attempt == "failed":
        again = {j for j in order if before[j] in ("failure", "cancelled")}
        again |= {j for j in order if above(j) & again}
        kept = {j: (before[j], outs[j]) for j in order if j not in again}
    clean()
results, outputs, conv = play(kept, os.path.join(tmp, "a"), "0")
lines = open(log).read().splitlines(); text = open(said).read()
# Right: a reading before the first file is copied, the lock, a reading, the deploy.
deploys = [i for i, l in enumerate(lines) if l.endswith(" deploys")]
def right(i):
    j = lines[i][:-len(" deploys")]
    return (lines[i - 2:i] == [j + " has the lock", j + " reads"] and j + " copies" in lines
            and any(l == j + " reads" for l in lines[:lines.index(j + " copies")]))
told = [w for w, sign in (("notice", "::notice title=content server not deployed"), ("held-back", "::error title=content server not deployed"),
                          ("not-read", "::error title=pause state not read")) if sign in text]
told += [l.split(" files ")[1] for l in lines if " files " in l]
print("deployed=" + ("no" if not deploys else "yes" if all(right(i) for i in deploys) else "WITHOUT-READING"))
print("red=" + ("yes" if any(results[j] in ("failure", "cancelled") for j in order) else "no"))
print("reads=%d" % sum(l.endswith(" reads") for l in lines))
print("told=" + ",".join(told))
filed = os.path.join(tmp, "issues")
text += open(filed).read() if os.path.exists(filed) else ""
print("leak=" + ("yes" if re.search(r"stand-in-(token|key)|(cp|content)\.example", text) else "no"))
for j in order:
    if results[j] != "skipped": print("%s=%s" % (j, results[j]))
for k, v in conv.items(): print("%s=%s" % (k, v))
PY

# The stand-ins. Each refuses a call it does not know and writes it down: any call
# written down fails the file, since an exit code alone can be swallowed.
export REFUSED="$TMP/refused" T_TOKEN=stand-in-token
: > "$REFUSED"
none_refused() { [ ! -s "$REFUSED" ]; }
stand_in() { # NAME: the body is on stdin
  { printf '#!/usr/bin/env bash\nrefuse() { echo "%s $*" >> "$REFUSED"; echo "no stand-in for: %s $*" >&2; exit 97; }\n' "$1" "$1"; cat; } > "$TMP/bin/$1" &&
    chmod +x "$TMP/bin/$1" || exit 2
}
stand_in gh <<< 'refuse "$@"'
stand_in timeout <<'SH'
case "$1" in ''|*[!0-9]*) refuse "$@" ;; esac
# T_SILENT: the number of the reading that is ended by its time limit and says nothing.
echo x >> "$NOW/readings"
[ "$(wc -l < "$NOW/readings")" -ne "${T_SILENT:-0}" ] || exit 124
shift; exec "$@"
SH
# The content server: a folder for its /tmp, a lock, and the lock's log.
export SERVER="$TMP/server"
mkdir -p "$SERVER/tmp" && : > "$SERVER/log" || exit 2
[ "$(grep -c '^export PATH="$HOME/.asdf/shims:' deploy/instance-deploy.sh)" = 1 ] ||
  { echo "HARNESS-UNAVAILABLE: the first line after the lock has moved in instance-deploy.sh" >&2; exit 2; }
{ sed '/^export PATH="$HOME\/.asdf\/shims:/,$d' deploy/instance-deploy.sh
  cat <<'SH'
echo "$T_JOB deploys" >> "$T_LOG"; echo "$NOW deploys" >> "$SERVER/log"
[ -z "${BASH_ENV:-}" ] || { echo "every program from here on would read $BASH_ENV"; exit 1; }
sleep "${T_DEPLOY_SECS:-0}"
echo "$NOW is done" >> "$SERVER/log"
exit "$T_DEPLOY_RC"
SH
} > "$SERVER/instance-deploy.sh"
stand_in scp <<'SH'
for to; do from="${last:-}"; last="$to"; done
case "$from $to" in
  "deploy/instance-deploy.sh root@content.example:/tmp/"*) from="$SERVER/instance-deploy.sh" ;;
  "scripts/ask-before-deploy.sh root@content.example:/tmp/"*) [ -z "${T_NO_COPY:-}" ] || exit 0 ;;
  *) refuse "$@" ;;
esac
echo "$T_JOB copies" >> "$T_LOG"
cp "$from" "$SERVER/tmp/${to##*/}-${NOW##*/}"
SH
stand_in fuser <<< 'exit 0'
stand_in lsof <<< 'exit 0'
# macOS has no flock. The lock belongs to the open file, so it stays when this ends.
stand_in flock <<'SH'
python3 - "$@" <<'PY' || { [ "$1" != -n ] || echo "$NOW" >> "$SERVER/waiting"; exit 1; }
import fcntl, sys, time
end = time.time() + (0 if sys.argv[1] == "-n" else float(sys.argv[2]))
while True:
    try: fcntl.flock(int(sys.argv[-1]), fcntl.LOCK_EX | fcntl.LOCK_NB); break
    except OSError:
        if time.time() >= end: sys.exit(1)
        time.sleep(0.05)
PY
[ -z "${T_JOB:-}" ] || { echo "$T_JOB has the lock" >> "$T_LOG"; echo "$NOW has the lock" >> "$SERVER/log"; }
SH
stand_in ssh <<'SH'
key=/dev/null hosts="" strict="" target="" script="" all="$*"
while [ $# -gt 0 ]; do
  case "$1" in
    -i) key="$2"; shift ;;
    -o) case "$2" in UserKnownHostsFile=*) hosts="${2#*=}" ;; StrictHostKeyChecking=yes) strict=1 ;; esac; shift ;;
    *)  if [ -z "$target" ]; then target="$1"; else script="$1"; fi ;;
  esac
  shift
done
case "$target" in
  root@cp.example) ;;
  root@content.example)
    case "$script" in
      *"bash /tmp/instance-deploy.1.sh"*) [ -f "$SERVER/tmp/instance-deploy.1.sh-${NOW##*/}" ] || refuse "$all" ;;
      "cat /opt/barkpark/.instance-deploy-last"|S=/opt/barkpark/.instance-deploy-last*) exit 0 ;; # only read
      *) refuse "$all" ;;
    esac
    script="$(sed -E "s#/tmp/([a-z-]+\.[0-9]+\.sh)#$SERVER/tmp/\1-${NOW##*/}#g" <<< "$script")"
    export BARKPARK_DEPLOY_LOCK="$SERVER/lock" BARKPARK_APP_DIR="$SERVER/none"
    exec bash -c "$script" ;;
  *) refuse "$all" ;;
esac
# No connection without the key, a pinned host and a file to pin it with.
[ "$(cat "$key")" = stand-in-key ] && [ -n "$strict" ] && [ -f "$hosts" ] || exit 255
echo "$T_JOB reads" >> "$T_LOG"
# The answers are files 1, 2, ...; the last one repeats.
n="$(grep -c ' reads$' "$T_LOG")"
while [ ! -f "$T_ANSWERS/$n" ]; do n=$((n - 1)); [ "$n" -gt 0 ] || refuse "no answers"; done
set -a; . "$T_ANSWERS/$n"; set +a
[ "${T_SSH_RC:-0}" = 0 ] || exit "$T_SSH_RC"
[ -z "${T_SAYS:-}" ] || { printf '%b\n' "$T_SAYS"; exit 0; }
exec bash -c "$script"
SH
stand_in docker <<'SH'
case "$*" in
  "ps --format "*) # as docker does: a label that no container has is empty
    line() { local l="${format//"{{.ID}}"/$1}"; l="${l//"{{.Label \"com.docker.compose.service\"}}"/$2}"; sed 's/{{[^}]*}}//g' <<< "$l"; }
    format="$3"; line p1 postgres; [ "${T_NO_CONTAINER:-}" = 1 ] || line c1 control_plane_green ;;
  # A build has taken the tag `latest`, and the new container is not up yet.
  "ps -q --filter ancestor="*) [ "${T_NO_CONTAINER:-}${T_RETAGGED:-}" ] || echo c1 ;;
  "exec c1 printenv WORKER_TOKEN") [ "${T_NO_TOKEN:-}" = 1 ] || echo "$T_TOKEN" ;;
  *) refuse "$@" ;;
esac
SH
stand_in curl <<'SH'
all="$*"; out=/dev/stdout; url=""; auth=""; verb=GET; data=""; code=200
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -H) case "$2" in [Aa]uthorization:*) auth="${2#*: }" ;; esac; shift ;;
    -X) verb="$2"; shift ;;
    -d) data="$2"; shift ;;
    -w|--max-time|--connect-timeout) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
case "$verb $url" in
  "GET https://barkpark.cloud/v1/internal/barkparks")
    if [ "$auth" = "Bearer $T_TOKEN" ]; then printf '%s' "${T_BODY-}" > "$out"; code="${T_HTTP:-200}"; else code=401; fi
    printf '%s' "$code"; exit "${T_CURL_RC:-0}" ;;
  "GET https://api.github.com/repos/o/r/issues?"*) echo '[]' > "$out" ;;
  "POST https://api.github.com/repos/o/r/issues")
    if [ "$auth" = "Bearer may-write-issues" ]; then
      echo "$data" >> "$NOW/issues"
      echo "$T_JOB files $(jq -r .title <<< "$data" | sed 's/^CI failure: //')" >> "$T_LOG"
      echo '{"number":7,"assignees":[{"login":"o"}]}' > "$out"; code=201
    else code=403; fi ;;
  "GET https://barkpark.cloud/health") printf '{"git_sha":"%s"}' "$T_TIP" > "$out" ;;
  "GET https://guerrilla.barkpark.cloud/status.json") [ -n "$T_BOX" ] || exit 7; printf '{"commit":"%s"}' "$T_BOX" > "$out" ;;
  *) refuse "$all" ;;
esac
printf '%s' "$code"
SH
export PATH="$TMP/bin:$PATH"

row() { printf '{"barkparks":[{"host":"other.example","autoupdate_paused":false},{"host":"content.example"%s}]}' "$1"; }
answer() { # NAME VAR=value...: what Cloud says to one reading
  local name="$1" pair; shift
  for pair; do printf '%s=%q\n' "${pair%%=*}" "${pair#*=}"; done > "$TMP/a/$name"
}
OFF="$(row ',"autoupdate_paused":false')"
answer off    T_BODY="$OFF"
answer on     T_BODY="$(row ',"autoupdate_paused":true')"
answer empty  T_BODY=
answer error  T_SSH_RC=255
answer odd    T_BODY="$(row ',"autoupdate_paused":"false"')"
cp "$TMP/a/off" "$TMP/first/1" || exit 2
export FIRST="$TMP/first"

PLAYS=0
ready() { # ANSWERS: one name for each reading, joined by commas. Sets NOW.
  local n=0 name
  PLAYS=$((PLAYS + 1)); export NOW="$TMP/now-$PLAYS"
  mkdir -p "$NOW/a" || exit 2
  for name in ${1//,/ }; do n=$((n + 1)); cp "$TMP/a/$name" "$NOW/a/$n" || exit 2; done
}
play() { # ANSWERS, args for sim.py
  ready "$1"; shift
  GOT="$(python3 "$TMP/sim.py" "$WORKFLOW" "$@" 2>&1)" || GOT="sim failed: $GOT"
}
got() { sed -n "s/^$1=//p" <<< "$GOT"; }
run() { # NAME "WANTED" ANSWERS, args for sim.py. WANTED: name=value... ; name= for a job that is skipped
  local name="$1" want="$2" pair miss=""; shift 2
  play "$@"
  for pair in $want leak=no; do [ "$(got "${pair%%=*}")" = "${pair#*=}" ] || miss="$miss $pair"; done
  if [ -z "$miss" ]; then ok "$name"; else bad "$name: wanted$miss; got: $(tr '\n' ' ' <<< "$GOT")"; tail -4 "$NOW/said" >&2; fi
}
ISSUE=deploy-pause-unreadable

section "A. every way to start a run, and every answer right before the deploy"
road() { # NAME, args for sim.py
  local name="$1"; shift
  run "$name, not paused: it deploys, right after a reading" "deployed=yes red=no told="        off   "$@"
  run "$name, paused: nothing is put out"                    "deployed=no"                      on    "$@"
  for a in empty error odd; do
    run "$name, $a: nothing is put out, the run is red, an issue is filed" "deployed=no red=yes" "$a" "$@"
    case ",$(got told)," in *",$ISSUE,"*) ok "$name, $a: the issue is $ISSUE" ;; *) bad "$name, $a: told '$(got told)'" ;; esac
  done
}
road "A1 a push"                                   push true true first
road "A2 a push for the content server alone"      push false true first
road "A3 a manual start"                           workflow_dispatch true true first
road "A4 a manual start, content server alone"     workflow_dispatch false true first
road "A5 a push, Re-run failed jobs"               push true true failed
road "A6 a push, Re-run all jobs"                  push true true all
road "A7 a manual start, Re-run failed jobs"       workflow_dispatch false true failed
road "A8 a manual start, Re-run all jobs"          workflow_dispatch false true all
run "A9 paused before the run: no deploy job, a notice, not red" "deployed=no red=no told=notice instance= reads=1" on push true true first
run "A10 a manual start for a server that is already paused: no deploy job, a notice" \
  "deployed=no instance-pause=success instance= told=notice" on workflow_dispatch false true first
run "A11 the pause is set after the first reading: held back, red, no issue" \
  "deployed=no red=yes told=held-back instance=failure" off,on push true true first
if grep -q copies "$NOW/log"; then bad "A14 a file was copied to the server"; else ok "A14 not even a file is copied to it"; fi
run "A12 the second reading fails: held back, red, an issue" \
  "deployed=no red=yes told=held-back,$ISSUE instance=failure" off,error push true true first
run "A13 the pause ends after the first reading: nothing is put out" "deployed=no reads=1" on,off push true true first

run "A15 the pause is set after the second reading: it asks once more at the lock" \
  "deployed=no red=yes told=held-back instance=failure reads=3" off,off,on push true true first
run "A16 the reading at the lock fails: held back, red, an issue" \
  "deployed=no red=yes told=held-back,$ISSUE instance=failure reads=3" off,off,error push true true first

for n in 1 2 3; do
  T_SILENT=$n run "A17 reading $n is ended by its time limit and says nothing: nothing is put out, an issue" "deployed=no red=yes instance-not-deployed=success" off push false true first
  case ",$(got told)," in *",$ISSUE,"*) ok "A17 reading $n: the issue is $ISSUE" ;; *) bad "A17 reading $n: told '$(got told)'" ;; esac
done
for targets in auto instance both; do
  for break in true false; do
    M="workflow_dispatch true true first inputs.targets=$targets inputs.reason=x inputs.break_deploy_lock=$break"
    # shellcheck disable=SC2086
    { run "A18 targets=$targets, break_deploy_lock=$break, not paused: it deploys" "deployed=yes red=no" off $M
      run "A18 the same, paused: nothing is put out" "deployed=no red=no reads=1" on $M
      run "A18 the same, paused after the first reading: not even a file is copied" "deployed=no red=yes reads=2" off,on $M
      if grep -q copies "$NOW/log"; then bad "A18 a file was copied"; else ok "A18 no file was copied"; fi
      run "A18 the same, paused after the second: nothing is put out" "deployed=no red=yes reads=3" off,off,on $M; }
  done
done
for break in true false; do
  for a in off on; do
    run "A19 targets=cp, break_deploy_lock=$break, the pause is $a: only the control plane" "deployed=no red=no control-plane=success instance=" \
      "$a" workflow_dispatch true false first inputs.targets=cp inputs.reason=x "inputs.break_deploy_lock=$break"
  done
done

section "W. deploys that wait for the server's lock"
hold() { # N: somebody else has the lock until N deploys wait for it, or until $SERVER/enough is there
  rm -f "$SERVER/held" "$SERVER/enough"; : > "$SERVER/waiting"
  ( exec 9> "$SERVER/lock"; T_JOB="" flock -n 9 && : > "$SERVER/held"
    for _ in $(seq 1 600); do
      if [ -f "$SERVER/enough" ] || [ "$(wc -l < "$SERVER/waiting")" -ge "$1" ]; then break; fi
      sleep 0.1
    done ) &
  HOLDER=$!
  until [ -f "$SERVER/held" ]; do sleep 0.05; kill -0 "$HOLDER" 2> /dev/null || break; done
}
waited() { if grep -q "another deploy holds the lock" "$NOW/said"; then ok "$1: it did wait"; else bad "$1: it did not wait"; fi; }
export BARKPARK_LOCK_HEARTBEAT_SECS=1
hold 1; run "W1 an ordinary deploy waits, and gets through" "deployed=yes red=no reads=3" off push false true first; waited W1; wait "$HOLDER"
hold 1; run "W2 the pause is set while it waits: nothing is put out" "deployed=no red=yes told=held-back" off,off,on push false true first; waited W2; wait "$HOLDER"
hold 1; run "W3 the pause cannot be read when its turn comes: the same, and an issue" "deployed=no red=yes told=held-back,$ISSUE" off,off,error push false true first
waited W3; wait "$HOLDER"
run "W4 the lock is free again after a deploy was held back" "deployed=yes red=no" off push false true first
hold 99; BARKPARK_DEPLOY_LOCK_QUEUE_SECS=1 run "W5 the time limit is reached: a failed deploy as before, and no pause" \
  "deployed=no red=yes told= report-deploy-failure=success INSTANCE_WITHHELD= reads=2" off push false true first
waited W5; : > "$SERVER/enough"; wait "$HOLDER"
hold 2; : > "$SERVER/log"
ready off; one="$NOW"; T_DEPLOY_SECS=1 python3 "$TMP/sim.py" "$WORKFLOW" push false true first > "$one/got" 2>&1 & first=$!
ready off; two="$NOW"; T_DEPLOY_SECS=1 python3 "$TMP/sim.py" "$WORKFLOW" push false true first > "$two/got" 2>&1 & second=$!
wait "$first" "$second" "$HOLDER"
if [ "$(cat "$one/got" "$two/got" | grep -cE '^(deployed=yes|red=no)$')" = 4 ]; then ok "W6 two that wait at once: both get through, each with its own reading at the lock"
else bad "W6 $(cat "$one/got" "$two/got" | tr '\n' ' ')"; fi
a="$(sed -n '1s/ has the lock$//p' "$SERVER/log")"; b="$(sed -n '4s/ has the lock$//p' "$SERVER/log")"
if [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ] &&
   [ "$(cat "$SERVER/log")" = "$(printf '%s\n' "$a has the lock" "$a deploys" "$a is done" "$b has the lock" "$b deploys" "$b is done")" ]; then ok "W7 and never both at the same time"
else bad "W7 the server saw: $(cat "$SERVER/log")"; fi
T_NO_COPY=1 run "W8 the file that asks did not reach the server: nothing is put out" "deployed=no red=yes" off push false true first
for word in stop "" going; do
  said="$(printf '%s\n' "$word" | T_JOB="" bash -c 'exec 9> "$SERVER/lock"; . scripts/ask-before-deploy.sh; flock -n 9; echo DEPLOYS')"; rc=$?
  if [ "$rc" = 16 ] && [[ "$said" != *DEPLOYS* ]]; then ok "W9 the server gets '$word' for an answer: it stops"; else bad "W9 '$word': exit $rc, $said"; fi
done
said="$(T_JOB="" bash -c 'exec 9> "$SERVER/lock"; . scripts/ask-before-deploy.sh; flock -n 9; echo DEPLOYS' < /dev/null)"; rc=$?
if [ "$rc" = 16 ] && [[ "$said" != *DEPLOYS* ]]; then ok "W10 the runner is gone: it stops"; else bad "W10 exit $rc, $said"; fi
# The limit is two minutes. Here it is one second, and the runner is there but silent.
sed 's/read -r -t 120 word/read -r -t 1 word/' scripts/ask-before-deploy.sh > "$TMP/ask-1s.sh"
if cmp -s scripts/ask-before-deploy.sh "$TMP/ask-1s.sh"; then bad "W11 the server waits for an answer without a limit of two minutes"
else
  begun=$SECONDS
  mkfifo "$TMP/silent"; exec 7<> "$TMP/silent"
  said="$(T_JOB="" bash -c 'exec 9> "$SERVER/lock"; . "$1"; flock -n 9; echo DEPLOYS' _ "$TMP/ask-1s.sh" <&7)"; rc=$?
  exec 7>&-
  if [ "$rc" = 16 ] && [[ "$said" != *DEPLOYS* ]] && [ $((SECONDS - begun)) -lt 15 ]; then ok "W11 the runner says nothing: the server stops by itself, after two minutes"
  else bad "W11 exit $rc after $((SECONDS - begun)) s, $said"; fi
fi

section "B. each way one reading can go"
reading() { # NAME, WANTED for that reading, VAR=value...
  local name="$1" want="$2"; shift 2
  answer it "$@"
  case "$want" in
    off)     run "$name: not paused" "deployed=yes" it push false true first ;;
    on)      run "$name: paused" "deployed=no red=no" it push false true first ;;
    unknown) run "$name: not read, by the first reading" "deployed=no red=yes instance= told=not-read,$ISSUE" it push false true first
             run "$name: not read, by the second" "deployed=no red=yes told=held-back,$ISSUE" off,it push false true first ;;
  esac
}
reading "B1 false"                         off     T_BODY="$OFF"
reading "B2 true"                          on      T_BODY="$(row ',"autoupdate_paused":true')"
reading "B3 a build has taken latest"      off     T_BODY="$OFF" T_RETAGGED=1
reading "B4 no container"                  unknown T_NO_CONTAINER=1
reading "B5 no token"                      unknown T_NO_TOKEN=1
reading "B6 HTTP 500"                      unknown T_HTTP=500 T_BODY="$OFF"
reading "B7 curl times out"                unknown T_CURL_RC=28 T_HTTP=000
reading "B8 no row for the host"           unknown T_BODY='{"barkparks":[{"host":"other.example","autoupdate_paused":false}]}'
reading "B9 an empty list"                 unknown T_BODY='{"barkparks":[]}'
reading "B10 the field is absent"          unknown T_BODY="$(row '')"
reading "B11 the field is null"            unknown T_BODY="$(row ',"autoupdate_paused":null')"
reading "B12 HTML"                         unknown T_BODY='<html>busy</html>'
reading "B13 good JSON and then something" unknown T_BODY="$OFF}"
reading "B14 two rows, one of them paused" on      T_BODY='{"barkparks":[{"host":"content.example","autoupdate_paused":false},{"host":"content.example","autoupdate_paused":true}]}'
reading "B15 two rows, one says nothing"   unknown T_BODY='{"barkparks":[{"host":"content.example","autoupdate_paused":false},{"host":"content.example"}]}'
for said in "PAUSE_ERROR=cp.example" "PAUSE_ERROR=stand-in-token" "PAUSE_CURL_RC=content.example\nPAUSE_HTTP=200" "PAUSE_CURL_RC=0\nPAUSE_HTTP=stand-in-key" \
            "PAUSE_CURL_RC=0\nPAUSE_HTTP=200\nPAUSE_BODY=content.example" "content.example"; do
  reading "B18 the other side says '$said', and none of it is told" unknown T_SAYS="$said"
done
T_FOR=30 run "B16 no answer, then an answer: it tries again" "deployed=yes red=no reads=5" error,empty,off push false true first
for name in DEPLOY_SSH_KEY CP_HOST GUERRILLA_HOST; do
  said="$(env DEPLOY_SSH_KEY=k CP_HOST=cp.example GUERRILLA_HOST=content.example "$name=" bash scripts/read-instance-pause.sh)"
  if [ "$said" = "paused=unknown
reason=DEPLOY_SSH_KEY, CP_HOST or GUERRILLA_HOST is not set" ]; then ok "B17 without $name: not read"; else bad "B17 without $name: $said"; fi
done

section "C. a first reading that ended badly"
P=instance-pause
for how in failure cancelled skipped success; do
  for said in "" ":paused=" ":paused=false" ":paused=true" ":paused=unknown"; do
    case "$how$said" in success:paused=false|success:paused=true) continue ;; esac
    run "C1 it ended as $how$said: nothing is put out, an issue is filed" "deployed=no reads=0 instance= told=$ISSUE convergence=success INSTANCE_UNREAD=true INSTANCE_PAUSED=false" \
      off push false true first "$P=$how$said"
  done
done
run "C6 a person cancels the run while the pause is read: no issue" "deployed=no instance= told="   off push true true first cancelled "$P=cancelled"
run "C2 the run is cancelled after it read not paused"  "deployed=no instance="                    off push true true first cancelled "$P=success:paused=false"
run "C3 a safety check in changes failed, a push"       "deployed=no control-plane= $P= instance=" off push true true first changes=failure:instance=true
run "C4 the same on a manual start"                     "deployed=no control-plane= $P= instance=" off workflow_dispatch true true first changes=failure:instance=true
run "C5 a run that touches neither server"              "deployed=no red=no reads=0 $P= convergence= told=" off push false false first

section "D. a run for the control plane alone"
run "D1 paused: not red, and nothing to tell"            "red=no told= $P=success instance= INSTANCE_PAUSED=true INSTANCE_UNREAD=false" on push true false first
run "D2 not paused: the content server is still checked" "red=no told= instance= convergence=success INSTANCE_PAUSED=false INSTANCE_UNREAD=false" off push true false first
run "D3 not read: red, an issue, and the control plane is deployed" "red=yes told=not-read,$ISSUE control-plane=success instance= INSTANCE_UNREAD=true" error push true false first

section "E. what the run says afterwards"
F=report-deploy-failure
run "E1 a deploy that failed is reported as one"         "$F=success instance-not-deployed=" off push true true first "instance=failure"
run "E2 one that was held back by a pause is not"        "$F= INSTANCE_WITHHELD=paused INSTANCE_PAUSED=true INSTANCE_UNREAD=false"   off,on push false true first
run "E3 nor one that was held back unread"               "$F= INSTANCE_WITHHELD=unknown INSTANCE_PAUSED=false INSTANCE_UNREAD=true" off,error push false true first
run "E4 a paused content server alone: no check, no delivery" "convergence= record-delivery=" on push false true first
run "E5 the control plane's own delivery is recorded"    "record-delivery=success convergence=success" on push true true first

# The real check step of convergence. main and the boxes are a small repo of our
# own; REAL_GIT keeps the fetch off the network.
BOX="$TMP/box"
mkdir -p "$BOX/.github/workflows" "$BOX/api" "$BOX/deploy" "$BOX/scripts" && cp -R scripts/lib scripts/deploy-convergence-check.sh "$BOX/scripts/" && cp deploy/*.sh "$BOX/deploy/" && cp "$WORKFLOW" "$BOX/.github/workflows/deploy.yml" || exit 2
box_git() { git -C "$BOX" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
box_commit() { box_git add -A && GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" box_git commit -qm "$2" && box_git rev-parse HEAD; }
box_git init -q -b main || exit 2
now="$(date +%s)"
SERVED="$(box_commit "$((now - 86400)) +0000" 'what the box serves')" || exit 2
echo changed > "$BOX/api/x.ex"
PUSHED="$(box_commit "$((now - 600)) +0000" 'a push of api/ alone')" || exit 2
python3 - "$WORKFLOW" > "$TMP/check.sh" <<'PY' || { echo "HARNESS-UNAVAILABLE: no check step" >&2; exit 2; }
import sys, yaml
print(next(s["run"] for s in yaml.safe_load(open(sys.argv[1]))["jobs"]["convergence"]["steps"] if s.get("id") == "check"))
PY
converge() { # what the content server says it serves ("" for no answer); other runs in flight. The rest is from the last run played.
  (
    export T_BOX="$1" T_FLIGHT="$2" T_TIP="$PUSHED" REAL_GIT
    REAL_GIT="$(command -v git)"
    git() { case "$1" in fetch) return 0 ;; rev-parse) echo "$T_TIP" ;; *) "$REAL_GIT" "$@" ;; esac; }
    gh() { case "$1 $*" in api*) date -u +%Y-%m-%dT%H:%M:%SZ ;; run*--status=queued*) [ -z "$T_FLIGHT" ] || echo "$T_FLIGHT" ;; esac; }
    export -f git gh
    grep '^INSTANCE_' <<< "$GOT" > "$TMP/instance-env"
    while IFS= read -r pair; do export "${pair?}"; done < "$TMP/instance-env"
    cd "$BOX" && : > "$TMP/output" && : > "$TMP/summary" &&
      env CP_RESULT=skipped RUNNER_TEMP="$TMP" GITHUB_RUN_ID=1 GITHUB_SHA="$PUSHED" GITHUB_REPOSITORY=o/r \
        GITHUB_OUTPUT="$TMP/output" GITHUB_STEP_SUMMARY="$TMP/summary" bash -e "$TMP/check.sh" > "$TMP/check.log" 2>&1
  )
}
told() { # name, want exit, want converged, words the detail must hold, args for converge
  local name="$1" want="$2" conv="$3" words="$4" rc=0; shift 4
  converge "$@" || rc=$?
  if [ "$rc" = "$want" ] && grep -qx "converged=$conv" "$TMP/output" && grep -q "^detail=.*$words" "$TMP/output"; then ok "$name (exit $rc)"
  else bad "$name: exit $rc, wanted $want; $(cat "$TMP/output")"; tail -5 "$TMP/check.log" >&2; fi
}
UNREAD="NOT DEPLOYED by this run (pause state unknown)"
play error push false true first
told "E6 not read, and the box lacks the push: red"         1 false "$UNREAD.*instance: STRANDED" "$SERVED" ""
if grep -q "do not start a deploy" "$TMP/check.log"; then ok "E7 it says not to start a deploy"; else bad "E7 it does not say so"; fi
told "E8 another deploy may carry it: not red by this step" 0 false "$UNREAD.*instance: STRANDED" "$SERVED" "2 $PUSHED queued"
told "E9 the box has the push from another run"             0 true  "$UNREAD.*instance: converged" "$PUSHED" ""
told "E10 the box does not answer: this step is green"      0 true  "$UNREAD.*instance: UNCHECKED" "" ""
if [ "$(got red)" = yes ]; then ok "E11 the run is red in all of them, by the reading itself"; else bad "E11 the run is green"; fi
play on push true false first
told "E12 a run for the control plane alone, the content server paused: not stranded" 0 true "instance: PAUSED" "$SERVED" ""
play off,on push false true first
told "E13 held back by a pause: not stranded, no failed attempt"  0 true  "instance: PAUSED" "$SERVED" ""
play off,error push false true first
told "E14 held back unread: the box is checked"                   1 false "$UNREAD.*instance: STRANDED" "$SERVED" ""
play off push false true first
told "E15 deployed, and the box still lacks it: stranded"         1 false "instance: STRANDED" "$SERVED" ""

section "F. the parts a run cannot show"
python3 - "$WORKFLOW" > "$TMP/parts" <<'PY'
import re, sys, yaml
wf = yaml.safe_load(open(sys.argv[1])); jobs = wf["jobs"]
def say(good, name): print(("ok " if good else "bad ") + name)
limit = jobs["instance-pause"].get("timeout-minutes")
say(isinstance(limit, int) and 5 <= limit <= 10, "F1 instance-pause has a time limit with room for its tries: %s" % limit)
for job in ("instance-pause", "instance"):
    lines = [l for s in jobs[job]["steps"] for l in s.get("run", "").splitlines() if "bash scripts/read-instance-pause.sh" in l]
    say(lines and all(re.search(r'timeout (240|"\$2") bash scripts/', l) for l in lines), "F2 %s ends a reading that hangs" % job)
services = [n for n in yaml.safe_load(open("cloud/docker-compose.yml"))["services"] if n.startswith("control_plane")]
say(sorted(services) == ["control_plane_blue", "control_plane_green"], "F6 the containers are still called what the reading looks for: %s" % services)
on = wf.get("on", wf.get(True))
say(sorted(on["workflow_dispatch"]["inputs"]) == ["break_deploy_lock", "reason", "targets"], "F3 a manual start has no input that overrides the pause")
def strings(v):
    if isinstance(v, dict): return [t for x in v.values() for t in strings(x)]
    if isinstance(v, list): return [t for x in v for t in strings(x)]
    return [str(v)]
texts = "\n".join(l for l in "\n".join(strings(jobs)).splitlines() + open("scripts/deploy-convergence-check.sh").read().splitlines()
                  if not l.strip().startswith("#"))
found = re.findall(r"(?i)run workflow|targets: ?(?:both|instance)|by hand|re-?run of the deploy", texts)
say(not found, "F4 no text of a run tells anybody to start a deploy: %s" % found)
PY
while read -r how name; do if [ "$how" = ok ]; then ok "$name"; else bad "$name"; fi; done < "$TMP/parts"
if [ "$(wc -l < "$TMP/parts")" -ne 6 ]; then bad "F5 the parts were not all checked"; fi

section "G. no case reached for the real curl, ssh, scp, docker or gh"
if none_refused; then ok "G1 every call was one that its stand-in knows"
else bad "G1 a call without a stand-in: $(sort -u "$REFUSED" | cut -c1-160 | tr '\n' ';')"; fi
for tool in curl ssh scp docker gh; do
  : > "$REFUSED"; rc=0
  bash -c "command $tool one.example" > "$TMP/out" 2>&1 || rc=$?
  if [ "$rc" = 97 ] && grep -qx "$tool one.example" "$REFUSED"; then ok "G2 $tool with an unknown address is refused, and G1 would fail"
  else bad "G2 $tool: exit $rc, $(cat "$REFUSED" "$TMP/out")"; fi
done

echo
harness_finish "deploy-instance-pause.test.sh"
