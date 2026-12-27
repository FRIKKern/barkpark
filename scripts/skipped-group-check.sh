#!/usr/bin/env bash
#
# skipped-group-check.sh — a check is never green over a test group that did not run.
#
# WHY. #37579 was merged on a green "Round-trip smoke + bundle freshness". The label `full-ci` was
# missing, so GitHub had skipped both of the editor's test groups, and a job with skipped steps is green.
#
# THE RULE
#   * a group a PR must run is JUDGED: the last word in its job is a step with `if: always()` that reads
#     `steps.<id>.outcome` and fails on anything but success (skipped, cancelled, failed, no such id)
#   * no other step or job on a pull request may hang on a label or a repository variable, unless it is
#     judged too or named in EXEMPT below
#   * a label that starts a round (`labeled`) starts it for that label only. Any other label starts no
#     job, cancels nothing, and publishes no check under a real job's name (GitHub counts a skipped job
#     as passed, and the newest check with a name hides the older one)
#
# It does not trust the text. It works out every `if:`, name and concurrency group for each event and
# runs the judging step itself with the outcomes that follow.
#
# USAGE   skipped-group-check.sh [--dir DIR]       check DIR (default .github/workflows)
#         skipped-group-check.sh --rounds [DIR]    print what a PR gets with and without the label
#         skipped-group-check.sh --selftest        break copies of the real workflow, one way at a time
# EXIT    0 the rule holds · 1 it does not · 2 could not measure
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

engine() { # scan|rounds DIR
  python3 - "$1" "$2" <<'PY'
import os, re, shutil, subprocess, sys, tempfile
try:
    import yaml
except ImportError:
    print("skipped-group-check: cannot measure, PyYAML is missing"); sys.exit(2)

# The groups a PR must run: workflow, job, the label that starts them, and what their steps run.
# The number is a floor, so a group that is emptied is found too.
FILE, JOB, LABEL = "paper-editor.yml", "smoke-and-bundle", "full-ci"
GROUPS = {"the editor's own suites": (r"^npm test$", 1),
          "the Barkpark host tests": (r"^node \.\./paper-editor-host-tests/\S+\.test\.mjs$", 100)}
# Steps that may hang on a label without being judged, and why.
EXEMPT = {
    ("paper-editor.yml", "Editor URL, paste and link safety tests (every PR)"): "the full groups hold the same tests",
    ("paper-rig.yml", "Re-capture baselines inside this image"): "makes new pictures by hand; the gate step runs on every PR",
    ("paper-rig.yml", "Baseline diff against the committed panel"): "same",
    ("paper-rig.yml", "Upload the re-captured panel"): "same",
}
SWITCH = re.compile(r"pull_request\.labels|event\.label\b|\bvars\.")
STATUS = re.compile(r"\b(always|cancelled|failure|success)\(\)")


class Unknown(Exception):
    pass


def bare(e):
    e = str(e).lower() if isinstance(e, bool) else " ".join(str(e).split())  # YAML reads `if: false` as a bool
    return e[3:-2].strip() if re.fullmatch(r"\$\{\{((?!\}\}).)*\}\}", e) else e


def value(e, ctx, ok=True):
    """The value of one GitHub expression. Raises Unknown on anything it was not written for."""
    out, i = [], 0
    token = re.compile(r"\s*(?:('(?:[^']|'')*')|(&&|\|\||==|!=|!|\(|\)|,)|([A-Za-z_][\w-]*(?:\.[\w*-]+)*)|(\d+))")
    calls = {"contains": "contains", "format": "fmt", "always": "always", "cancelled": "cancelled", "success": "success", "failure": "failure"}
    while i < len(e):
        m = token.match(e, i)
        if not m:
            raise Unknown(e)
        text, op, word, number = m.groups(); i = m.end()
        if text:
            out.append(repr(text[1:-1].replace("''", "'")))
        elif op:
            out.append({"&&": " and ", "||": " or ", "!": " not "}.get(op, op))
        elif number:
            out.append(number)
        elif word in ("true", "false"):
            out.append(word.capitalize())
        elif e[i:i + 1] == "(":
            if word not in calls:
                raise Unknown(e)
            out.append(calls[word])
        elif word.split(".")[0] in ("github", "steps", "matrix", "runner"):
            out.append(f"get({word!r})")
        else:
            raise Unknown(e)
    def get(k):
        # A field nobody taught this check could decide anything, so it is never taken for empty.
        if k.startswith(("github.", "runner.")) and k not in event("opened"):
            raise Unknown(k)
        return ctx.get(k, "")
    env = {"__builtins__": {}, "get": get, "contains": lambda a, b: b in a,
           "fmt": lambda s, *a: s.format(*a), "always": lambda: True, "cancelled": lambda: False,
           "success": lambda: ok, "failure": lambda: not ok}
    try:
        return eval("".join(out).strip(), env)
    except Unknown as err:
        raise Unknown(f"{e} (it reads {err})")
    except Exception as err:
        raise Unknown(f"{e} ({err})")


def fill(text, ctx):
    def one(m):
        v = value(m.group(1).strip(), ctx)
        return str(v).lower() if isinstance(v, bool) else str(v)
    return re.sub(r"\$\{\{(.*?)\}\}", one, str(text))


def shown(job, ctx):
    """The name of the job's check when it runs. Only a matrix of one value per key is known here."""
    matrix = (job.get("strategy") or {}).get("matrix") or {}
    if any(not isinstance(v, list) or len(v) != 1 for v in matrix.values()):
        raise Unknown(f"matrix of {job['name']}")
    return fill(job["name"], {**ctx, **{f"matrix.{k}": v[0] for k, v in matrix.items()}})


def skipped_names(job, ctx):
    """What the check may be called when the job is skipped: GitHub leaves the name unfilled, always so for a matrix."""
    return {job["name"]} if "matrix." in job["name"] else {job["name"], fill(job["name"], ctx)}


def event(action, labels=(), added="", run="1"):
    if action == "push":
        return {"github.event_name": "push", "github.ref": "refs/heads/main", "github.run_id": run, "runner.os": "Linux"}
    return {"github.event_name": "pull_request", "github.ref": "refs/pull/1/merge", "github.run_id": run, "runner.os": "Linux",
            "github.event.action": action, "github.event.label.name": added,
            "github.event.pull_request.draft": False, "github.event.pull_request.labels.*.name": list(labels)}


def judged_ids(step):
    return re.findall(r"\$\{\{\s*steps\.([\w-]+)\.outcome\s*\}\}", " ".join(str(v) for v in (step.get("env") or {}).values()))


def judge(step, ctx):
    """Run the judging step for real, with the outcomes in ctx."""
    env = {"PATH": os.environ["PATH"], **{k: fill(v, ctx) for k, v in step["env"].items()}}
    done = subprocess.run(["bash", "-e", "-c", step["run"]], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return done.returncode == 0, done.stdout.strip()


def run_job(job, ctx, forced=None):
    """(green, what it said, the names of the steps that ran). `forced`: step id -> outcome."""
    ctx, ok, said, ran = dict(ctx), True, "", []
    for step in job["steps"]:
        cond = bare(step.get("if", "success()"))
        go = bool(value(cond, ctx, ok)) and (ok or bool(STATUS.search(cond)))
        outcome = "skipped"
        if go:
            outcome = (forced or {}).get(step.get("id"), "success")
            ran.append(step.get("name", step.get("uses")))
            if judged_ids(step) and "run" in step:
                good, said = judge(step, ctx)
                outcome = "success" if good else "failure"
        if step.get("id"):
            ctx[f"steps.{step['id']}.outcome"] = outcome
        if outcome == "failure" and not step.get("continue-on-error"):
            ok = False
    return ok, said, ran


def judges_of(job):
    return [s for s in job.get("steps", []) if judged_ids(s) and "run" in s and bare(s.get("if", "")) == "always()"
            and not s.get("continue-on-error")]


def is_judged(job, step):
    """Some judging step turns red for every outcome of this step but success, all else being well."""
    if job.get("continue-on-error") or not step.get("id"):
        return False
    for j in judges_of(job):
        ids = judged_ids(j)
        if step["id"] not in ids:
            continue
        fine = {**event("synchronize"), **{f"steps.{i}.outcome": "success" for i in ids}}
        if judge(j, fine)[0] and not any(judge(j, {**fine, "github.event.pull_request.labels.*.name": labels, f"steps.{step['id']}.outcome": o})[0]
                                         for o in ("skipped", "cancelled", "failure", "") for labels in ([], [LABEL])):
            return True
    return False


def reds_named(body, pattern):
    """Run a list of test files where the first and the last are missing. True when the step fails and names both.
    `node` is a link to `cat` here: it fails on a file that is not there."""
    files = [line.split()[1] for line in re.findall(pattern, body, re.M)]
    with tempfile.TemporaryDirectory() as tmp:
        os.makedirs(f"{tmp}/bin"); os.makedirs(f"{tmp}/a/here")
        os.symlink(shutil.which("cat"), f"{tmp}/bin/node")
        for f in files[1:-1]:
            path = os.path.normpath(f"{tmp}/a/here/{f}")
            os.makedirs(os.path.dirname(path), exist_ok=True); open(path, "w").close()
        done = subprocess.run(["bash", "-e", "-c", body], cwd=f"{tmp}/a/here", env={"PATH": f"{tmp}/bin:{os.environ['PATH']}"},
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return done.returncode != 0 and all(os.path.basename(f) in done.stdout for f in (files[0], files[-1]))


mode, folder = sys.argv[1:]
docs = {}
for name in sorted(os.listdir(folder)):
    if name.endswith((".yml", ".yaml")):
        doc = yaml.safe_load(open(os.path.join(folder, name), encoding="utf-8"))
        on = doc.get("on", doc.get(True))
        on = dict.fromkeys([on] if isinstance(on, str) else on) if isinstance(on, (str, list)) else on
        for jid, j in doc["jobs"].items():
            j.setdefault("name", jid)  # what GitHub does
        if "pull_request" in on or "pull_request_target" in on:
            docs[name] = (doc, on.get("pull_request") or {})
if FILE not in docs or JOB not in docs[FILE][0]["jobs"]:
    print(f"skipped-group-check: cannot measure, {FILE} has no job '{JOB}' that starts on a pull request"); sys.exit(2)
doc, trigger = docs[FILE]
job = doc["jobs"][JOB]

if mode == "rounds":
    ids = [s["id"] for s in job["steps"] if s.get("id")]
    for title, ctx, forced in (("PR without the label", event("synchronize"), {}),
                               ("PR with the label", event("synchronize", [LABEL]), {}),
                               ("PR with the label, a group cancelled", event("synchronize", [LABEL]), dict.fromkeys(ids[-1:], "cancelled")),
                               ("push to main", event("push"), {})):
        green, said, _ = run_job(job, ctx, forced)
        print(f"{title}: {'GREEN' if green else 'RED'}{' — ' + said if said else ''}")
    sys.exit(0)

bad = []
try:
    # 1. The pinned groups are judged.
    for what, (pattern, floor) in GROUPS.items():
        lines = [(s, len(re.findall(pattern, str(s.get("run", "")).strip(), re.M))) for s in job["steps"]]
        lines = [(s, n) for s, n in lines if n and (FILE, s.get("name")) not in EXEMPT]
        if sum(n for _, n in lines) < floor:
            bad.append(f"{FILE}: {what} are gone from '{JOB}', or most of them are.")
        for s, n in lines:
            if n >= floor and not is_judged(job, s):
                bad.append(f"{FILE}: '{s.get('name')}' can be skipped or cancelled and the check is still green. The step that judges the groups must read its `steps.<id>.outcome`.")
            if n > 1 and n >= floor and not reds_named(s["run"], pattern):
                bad.append(f"{FILE}: '{s.get('name')}' does not run every file and list every red at the end.")
    # 2. A whole round, as GitHub would run it.
    if run_job(job, event("synchronize"))[0] and not run_job(job, event("synchronize"))[1]:
        bad.append(f"{FILE}: a PR without the label {LABEL} ends green, and nothing says which groups ran.")
    for title, ctx in (("a PR with the label", event("labeled", [LABEL], LABEL)), ("a push to main", event("push"))):
        green, _, ran = run_job(job, ctx)
        if not green:
            bad.append(f"{FILE}: {title} can never be green: a group does not run there.")
    # 3. The label starts the round, and no other label does anything.
    if not {"opened", "synchronize", "reopened", "ready_for_review", "labeled"} <= set(trigger.get("types") or []):
        bad.append(f"{FILE}: it must start on opened, synchronize, reopened, ready_for_review and labeled, or the label does not start the round by itself.")
    group = (doc.get("concurrency") or {}).get("group", "")
    pushed, started, other = event("synchronize"), event("labeled", [LABEL], LABEL, "2"), event("labeled", [LABEL, "ready"], "ready", "3")
    if fill(group, started) != fill(group, pushed):
        bad.append(f"{FILE}: the round the label starts does not replace the quick round.")
    if fill(group, other) == fill(group, pushed):
        bad.append(f"{FILE}: another label shares the concurrency group and can cancel a running round.")
    for jid, j in doc["jobs"].items():
        if "pull_request.labels" in str(j.get("if", "")):
            bad.append(f"{FILE}: job '{jid}' hangs on a label. GitHub counts a skipped job as passed.")
        for action in ("opened", "synchronize", "reopened", "ready_for_review"):
            if not value(bare(j.get("if", "always()")), event(action)):
                bad.append(f"{FILE}: job '{jid}' does not start on '{action}' on a PR without a label. GitHub counts a skipped job as passed.")
        if not value(bare(j.get("if", "always()")), started) or shown(j, started) != shown(j, pushed):
            bad.append(f"{FILE}: job '{jid}' does not start again, under the same name, when {LABEL} is added.")
        if value(bare(j.get("if", "always()")), other):
            bad.append(f"{FILE}: job '{jid}' starts on a label that is not {LABEL}.")
        elif shown(j, pushed) in skipped_names(j, other):
            bad.append(f"{FILE}: job '{jid}' is skipped on another label but keeps its name, so a skipped check hides the real one. Take part of `name:` from a matrix of one.")
    # 4. Nothing else on a pull request hangs on a label or a repository variable.
    seen = 0
    for name, (d, _) in docs.items():
        for jid, j in d["jobs"].items():
            if name != FILE and SWITCH.search(str(j.get("if", ""))):
                bad.append(f"{name}: job '{jid}' hangs on a label or a repository variable. GitHub counts a skipped job as passed.")
            for s in j.get("steps", []):
                if SWITCH.search(str(s.get("if", ""))):
                    seen += 1
                    if (name, s.get("name")) not in EXEMPT and not is_judged(j, s):
                        bad.append(f"{name}: '{s.get('name')}' hangs on a label or a repository variable, and the check is green without it. Judge its outcome as {FILE} does, or name it in EXEMPT with the reason.")
except Unknown as err:
    print(f"skipped-group-check: cannot measure {FILE}. It cannot work out this expression: {err}. Write it with fields the check knows, or teach them to event() and value() in scripts/skipped-group-check.sh."); sys.exit(2)

for line in dict.fromkeys(bad):
    print("skipped-group-check: " + line)
if bad:
    sys.exit(1)
print(f"skipped-group-check: OK, {len(GROUPS)} groups are judged, and {seen} steps in {len(docs)} pull request workflows hang on a label or a variable, all accounted for")
PY
}

selftest() {
  . "$ROOT/scripts/lib/harness.sh"
  harness_tmpdir skipped-group || exit 2
  local real="$ROOT/.github/workflows" f=paper-editor.yml out rc

  # expect RC TEXT LABEL: scan the copy in $TMP/w
  expect() {
    rc=0; out="$(engine scan "$TMP/w" 2>&1)" || rc=$?
    if [ "$rc" -eq "$1" ] && [[ "$out" == *"$2"* ]]; then ok "$3"; else bad "$3: exit $rc, wanted $1 with '$2'. $out"; fi
  }
  # round LINE LABEL: the copy's rounds hold this line
  round() {
    out="$(engine rounds "$TMP/w" 2>&1)" || true
    if [[ "$out" == *"$1"* ]]; then ok "$2"; else bad "$2: wanted '$1'. $out"; fi
  }
  fresh() { rm -rf "$TMP/w"; mkdir "$TMP/w"; cp "$real/$f" "$TMP/w/"; }
  # change AFTER OLD NEW: replace the first OLD after the text AFTER (from the top when it is empty)
  change() {
    python3 - "$TMP/w/$f" "$@" <<'PY'
import sys
path, after, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
at = text.index(old, text.index(after))
open(path, "w", encoding="utf-8").write(text[:at] + new + text[at + len(old):])
PY
  }
  local unit="- name: Smoke + unit suites" host="- name: Barkpark host-only editor assertions" last="- name: Every editor test group has run"
  local if_group="if: github.event_name != 'pull_request' || contains(github.event.pull_request.labels.*.name, 'full-ci')"
  local clause=" && (github.event.action != 'labeled' || github.event.label.name == 'full-ci')"

  section "the real workflows"
  rm -rf "$TMP/w"; mkdir "$TMP/w"; cp "$real"/*.yml "$TMP/w/"; expect 0 "OK" "the rule holds as committed"

  section "what a PR gets"
  fresh
  round "PR without the label: RED — ::error title=The editor's full test has not passed::Not passed: Smoke + unit suites (skipped), Barkpark host-only editor assertions (skipped). Add the label full-ci; the round starts by itself." "label missing: red, with both groups and what to do"
  round "PR with the label: GREEN" "with the label, and both groups passed: green"
  round "PR with the label, a group cancelled: RED — ::error title=The editor's full test has not passed::Not passed: Barkpark host-only editor assertions (cancelled)." "a group cancelled: red"
  round "push to main: GREEN" "main: green"
  fresh; change "$host" "id: host_only" "id: host_tests"
  round "PR with the label: RED — ::error title=The editor's full test has not passed::Not passed: Barkpark host-only editor assertions (no result)." "a group renamed: red"
  fresh; change "$unit" "$if_group" "if: false"
  round "PR with the label: RED — ::error title=The editor's full test has not passed::Not passed: Smoke + unit suites (skipped)." "a group whose if: was changed: red"

  section "the check finds a workflow that can be green over a skipped group"
  fresh; change "$last" "if: always()" "if: false"
  expect 1 "a PR without the label full-ci ends green" "label missing and no judge, as on #37579"
  fresh; change "$last" '[ "$HOST_ONLY" = "success" ]' '[ "$HOST_ONLY" != "skipped" ]'
  expect 1 "'Barkpark host-only editor assertions' can be skipped or cancelled" "a judge that lets a cancelled step through"
  fresh; change "$host" "id: host_only" "id: host_tests"
  expect 1 "'Barkpark host-only editor assertions' can be skipped or cancelled" "a step renamed under the judge"
  for new in "if: false" "if: github.event_name != 'pull_request'" "if: contains(github.event.pull_request.labels.*.name, 'full')"; do
    fresh; change "$unit" "$if_group" "$new"
    expect 1 "can never be green: a group does not run there" "a changed condition: $new"
  done
  fresh; change "$last" 'SMOKE_UNIT: ${{ steps.smoke_unit.outcome }}' "SMOKE_UNIT: \${{ contains(github.event.pull_request.labels.*.name, 'full-ci') && 'success' || 'skipped' }}"
  expect 1 "'Smoke + unit suites' can be skipped or cancelled" "a judge that looks at the label, not at what ran"
  fresh; change "$last" "          exit 1" "          exit 0"
  expect 1 "can be skipped or cancelled" "a judge that only talks"
  fresh; change "$last" "if: always()" "if: always()
        continue-on-error: true"
  expect 1 "can be skipped or cancelled" "a judge that may fail without stopping the job"
  fresh; change "$last" "if: always()" "if: success()"
  expect 1 "can be skipped or cancelled" "a judge that is skipped after a red step"
  fresh; change "  smoke-and-bundle:" "    runs-on:" "    continue-on-error: true
    runs-on:"
  expect 1 "can be skipped or cancelled" "a job that may fail"
  fresh; change "$unit" "run: npm test" "run: echo later"
  expect 1 "the editor's own suites are gone" "a group that was emptied"

  fresh; change "$host" '|| { echo "::error title=Editor host tests failed::${reds# }"; exit 1; }' '|| echo "$reds"'
  expect 1 "does not run every file and list every red" "a list of files whose reds do not fail the step"
  fresh; change "$host" 'node() { command node "$@" || reds="$reds ${1##*/}"; }' ':'
  expect 1 "does not run every file and list every red" "a list of files that stops at the first red"

  section "the label starts the round, and other labels start nothing"
  fresh; change "" "labeled, ready_for_review]" "ready_for_review]"
  expect 1 "it must start on" "a workflow that does not listen for the label"
  for job in smoke-and-bundle narrow-render; do
    fresh; change "  $job:" "$clause" ""
    expect 1 "job '$job' starts on a label that is not full-ci" "$job without the label clause"
  done
  for job in smoke-and-bundle narrow-render; do
    fresh; change "  $job:" "$clause" "$clause && (github.event_name != 'pull_request' || contains(github.event.pull_request.labels.*.name, 'full-ci'))"
    expect 1 "job '$job' does not start on 'synchronize' on a PR without a label" "$job behind the label"
  done
  fresh; change "  smoke-and-bundle:" "$clause" "$clause && github.event.action != 'synchronize'"
  expect 1 "job 'smoke-and-bundle' does not start on 'synchronize'" "a job that skips a push"
  fresh; change "  smoke-and-bundle:" "$clause" "$clause && !contains(github.event.pull_request.labels.*.name, 'skip')"
  expect 1 "job 'smoke-and-bundle' hangs on a label" "a label that turns a job off"
  fresh; change "" "  smoke-and-bundle:" "  slow:
    if: contains(github.event.pull_request.labels.*.name, 'full-ci')
    runs-on: ubuntu-latest
    steps:
      - run: make slow
  smoke-and-bundle:"
  expect 1 "job 'slow' does not start on 'synchronize' on a PR without a label" "a new job behind the label, without a name"
  fresh; change "$last" "if: always()" "if: always()
      - name: harmless
        if: runner.os == 'Linux'
        run: echo hello
      - name: judge again
        if: always()"
  expect 0 "OK" "a harmless step on runner.os"
  fresh; change "  smoke-and-bundle:" "name: Round-trip smoke\${{ matrix.rest }}" "name: Round-trip smoke + bundle freshness"
  expect 1 "keeps its name, so a skipped check hides the real one" "a skipped job under the real name"
  fresh; change "" "format('-label-{0}', github.run_id)" "''"
  expect 1 "can cancel a running round" "another label in the same concurrency group"

  section "the same trap in another workflow"
  fresh; printf 'name: new\non: pull_request\njobs:\n  a:\n    name: A\n    runs-on: ubuntu-latest\n    steps:\n      - name: slow\n        if: contains(github.event.pull_request.labels.*.name, '"'slow'"')\n        run: make slow\n' > "$TMP/w/new.yml"
  expect 1 "new.yml: 'slow' hangs on a label or a repository variable" "a new step behind a label"
  fresh; printf 'name: new\non: pull_request\njobs:\n  a:\n    name: A\n    if: vars.RUN_SLOW == '"'true'"'\n    runs-on: ubuntu-latest\n    steps:\n      - run: make slow\n' > "$TMP/w/new.yml"
  expect 1 "new.yml: job 'a' hangs on a label or a repository variable" "a new job behind a repository variable"

  section "nothing to measure is not a pass"
  rm -rf "$TMP/w"; mkdir "$TMP/w"; expect 2 "cannot measure" "an empty folder"
  fresh; change "$unit" "$if_group" "if: hashFiles('x') != ''"; expect 2 "It cannot work out this expression: hashFiles('x') != ''" "an expression it cannot work out"
  fresh; change "  narrow-render:" "$clause" "$clause && github.actor != 'somebody'"; expect 2 "it reads github.actor" "a job that hangs on a field it does not know"

  harness_finish "skipped-group-check.sh --selftest"
}

case "${1:-}" in
  --selftest) selftest ;;
  --dir) engine scan "${2:?--dir needs a folder}" ;;
  --rounds) engine rounds "${2:-$ROOT/.github/workflows}" ;;
  "") engine scan "$ROOT/.github/workflows" ;;
  *) echo "usage: skipped-group-check.sh [--dir DIR | --rounds [DIR] | --selftest]" >&2; exit 2 ;;
esac
