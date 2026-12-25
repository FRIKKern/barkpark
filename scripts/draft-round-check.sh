#!/usr/bin/env bash
#
# draft-round-check.sh — a draft PR gets the quick checks only, and leaving draft starts the rest.
#
# THE RULE, the same words in every workflow that has it:
#   * a slow job starts with      if: github.event.pull_request.draft != true
#     or, where a test pins the job's keys, with a first step that fails on a draft
#   * its workflow listens for    ready_for_review
#   * its concurrency group ends in "-draft" on a draft, so a draft run can never cancel a full round
#     (a new push still stops both: supersede-sweep.yml cancels every run on an older head)
#   * a required gate has a step that fails while the PR is a draft
#
# WHY THE GATE FAILS AND IS NOT SKIPPED. GitHub counts a job skipped by `if:` as passed. A PR that
# leaves draft keeps its head, so a skipped gate from the draft would let it merge before the full
# round had run. A red gate cannot, and the full round replaces it.
#
# ONE FULL ROUND ON A DRAFT: gh pr ready <number> && gh pr ready <number> --undo
# Nothing here listens for "converted to draft", so the round that started keeps running.
#
# On push, schedule and manual runs there is no pull request, so the rule is always true there.
#
# A new pull_request workflow must have the rule or be named in QUICK below.
#
# USAGE   draft-round-check.sh [--dir DIR]   check DIR (default .github/workflows)
#         draft-round-check.sh --without FILE  print FILE as the full round sees it, for the gate shape tests
#         draft-round-check.sh --selftest    break copies of the real workflows, one way at a time
# EXIT    0 the rule holds · 1 it does not · 2 could not measure
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPEC="$ROOT/.github/required-checks.json"

scan() { # DIR
  python3 - "$1" "$SPEC" <<'PY'
import json, os, re, subprocess, sys
try:
    import yaml
except ImportError:
    print("draft-round-check: cannot measure, PyYAML is missing"); sys.exit(2)

RULE = "github.event.pull_request.draft != true"
DRAFT = "github.event.pull_request.draft == true"
SUFFIX = "${{ github.event.pull_request.draft == true && '-draft' || '' }}"
EVENTS = {"opened", "synchronize", "reopened", "ready_for_review"}

# Runs in full on a draft: the task line, secrets and docs links, and small jobs behind a path filter
# (measured 2026-12-22: about two minutes or less).
QUICK = set("""
pr-task-gate pr-meta security go-format supersede-sweep task-lease-renew dependabot-task-trailer
astro-finder-drift astro-search-finder-test bp-graph-drift breakglass-watch chronicle-paper
cron-overdue-probe crown-reconcile gh-retry-selftest grip-suite hundesteder main-collapse-gates
main-gate-watch main-red-owner pdrender-wasm plugin-node posix-vacuous-green-census
research-coverage-suite sheet-grid-js studio-instrument-selftests studio-scrim-threshold studio-tui
typedoc vendored-assets web-fork-drift weekly-changelog windows-smoke
""".split())
# Quick jobs inside a workflow that has the rule: Elixir format and the docs gates with their path jobs,
# BarkUI's closing check, which is red in seconds when its plan has stopped, and Elixir's path-escape
# ratchet with its twin. That one may never have an `if:` (merge-authority-claim-check.test.sh, B6), and
# it holds the size rule, which a builder should meet early.
QUICK_JOBS = {"elixir": {"changes", "format", "path-escape", "path-escape-beside"}, "lane-gates": {"dispatch", "doc-gates"}, "barkui": {"barkui"}}
# Conditions that are never true on a pull request.
NOT_A_PR = {"github.ref == 'refs/heads/main'", "github.event_name == 'push'", "github.event_name == 'schedule'",
            "github.event_name == 'workflow_dispatch'", "github.event_name != 'pull_request'",
            "github.head_ref == 'ci-drill/main-push-failure-arm'"}


def expr(cfg):
    e = " ".join(str(cfg.get("if", "")).split())
    return e[3:-2].strip() if e.startswith("${{") and e.endswith("}}") else e


def split(e, op):
    """Split on `op` outside parentheses, and drop parentheses around a whole part."""
    parts, depth, last, i = [], 0, 0, 0
    while i < len(e):
        depth += {"(": 1, ")": -1}.get(e[i], 0)
        if depth == 0 and e.startswith(op, i):
            parts.append(e[last:i]); i += len(op); last = i
            continue
        i += 1
    parts.append(e[last:])
    return [p.strip()[1:-1].strip() if re.fullmatch(r"\s*\([^()]*\)\s*", p) else p.strip() for p in parts]


def stops(step, condition):
    """The step runs under exactly this condition, and fails."""
    return expr(step) == condition and "run" in step and not step.get("continue-on-error") \
        and subprocess.run(["bash", "-e", "-c", step["run"]], stdout=subprocess.DEVNULL).returncode != 0


def waits(jobs, jid):
    """True when the job does not start on a draft, or stops at its first step there."""
    if jobs[jid].get("steps") and not jobs[jid].get("continue-on-error") and stops(jobs[jid]["steps"][0], DRAFT):
        return True
    e = expr(jobs[jid])
    needs = jobs[jid].get("needs") or []
    needs = [needs] if isinstance(needs, str) else needs
    if len(split(e, "||")) == 1:
        for part in split(e, "&&"):
            m = re.fullmatch(r"needs\.([\w-]+)\.outputs\.[\w-]+ == 'true'", part)
            if part == RULE or (m and m.group(1) in needs and waits(jobs, m.group(1))):
                return True
            if all(alt in NOT_A_PR for alt in split(part, "||")):
                return True
    elif all(alt in NOT_A_PR for alt in split(e, "||")):
        return True
    return not re.search(r"\b(always|cancelled|failure)\(\)", e) and any(waits(jobs, n) for n in needs)


def is_red_on_draft(job):
    """The gate runs on a draft, and one of its steps always fails there."""
    if expr(job) != "always()" or job.get("continue-on-error"):
        return False
    return stops(job["steps"][0], DRAFT) or any(stops(step, "always() && " + DRAFT) for step in job["steps"])


folder, spec = sys.argv[1], sys.argv[2]
required = {c["context"] for c in json.load(open(spec))["protection"]["required_status_checks"]["checks"]}
found, bad, held = {}, [], 0
for name in sorted(os.listdir(folder)):
    wf, ext = os.path.splitext(name)
    if ext not in (".yml", ".yaml"):
        continue
    text = open(os.path.join(folder, name), encoding="utf-8").read()
    doc = yaml.safe_load(text)
    on = doc.get("on", doc.get(True))
    if isinstance(on, (str, list)):
        on = dict.fromkeys([on] if isinstance(on, str) else on)
    if "pull_request" not in on and "pull_request_target" not in on:
        continue
    jobs = doc["jobs"]
    for jid, job in jobs.items():
        if job.get("name") in required:
            found[job["name"]] = wf
    if wf in QUICK:
        if RULE in text or DRAFT in text:
            bad.append(f"{name}: listed as quick, but it reads the draft state. Take it out of QUICK.")
        continue
    held += 1
    missing = EVENTS - set((on.get("pull_request") or {}).get("types") or [])
    if missing:
        bad.append(f"{name}: does not start on {', '.join(sorted(missing))}. Leaving draft would not start the full round.")
    group = str((doc.get("concurrency") or {}).get("group", ""))
    if group and not group.endswith(SUFFIX):
        bad.append(f"{name}: a draft run shares the concurrency group of the full round and can cancel it. End `group:` with {SUFFIX}")
    if any(job.get("name") in required for job in jobs.values()) and "github.run_attempt" not in group:
        bad.append(f"{name}: a rerun shares the concurrency group of a live round and can cancel it. Put github.run_attempt in `group:`.")
    for jid, job in jobs.items():
        if job.get("name") in required:
            if not is_red_on_draft(job):
                bad.append(f"{name}: the required gate '{job['name']}' can pass on a draft. It needs the step that fails there.")
        elif jid not in QUICK_JOBS.get(wf, ()) and not waits(jobs, jid):
            bad.append(f"{name}: job '{jid}' runs on a draft. Give it `if: {RULE}`.")

if not held or not required:
    print(f"draft-round-check: cannot measure, {held} workflow(s) with the rule and {len(required)} required check(s)"); sys.exit(2)
for context in sorted(required - set(found)):
    bad.append(f"no pull_request workflow publishes the required check '{context}'.")
for line in bad:
    print("draft-round-check: " + line)
if bad:
    sys.exit(1)
print(f"draft-round-check: OK, {held} workflows wait for the full round and {len(found)} required checks are covered")
PY
}

without() { # FILE
  sed -e '/^      # A draft gets the quick checks only/,/^          exit 1$/d' \
      -e '/^    if: github\.event\.pull_request\.draft != true$/d' \
      -e '/^    types: \[opened, synchronize, reopened, ready_for_review\]$/d' \
      -e "s/\\\${{ github\.event\.pull_request\.draft == true && '-draft' || '' }}\$//" \
      -e 's/github\.event\.pull_request\.draft != true && //' \
      -e 's/ && github\.event\.pull_request\.draft != true//' "$1"
}

selftest() {
  . "$ROOT/scripts/lib/harness.sh"
  harness_tmpdir draft-round || exit 2
  local real="$ROOT/.github/workflows" out rc n=0 file

  # expect RC TEXT LABEL: scan the copy in $TMP/w
  expect() {
    rc=0; out="$(scan "$TMP/w" 2>&1)" || rc=$?
    if [ "$rc" -eq "$1" ] && [[ "$out" == *"$2"* ]]; then ok "$3"; else bad "$3: exit $rc, wanted $1 with '$2'. $out"; fi
  }
  # fresh [FILE]: all workflows, or only FILE. The first case shows that none of the messages below appears untouched.
  fresh() { rm -rf "$TMP/w"; mkdir "$TMP/w"; if [ $# = 0 ]; then cp "$real"/*.yml "$TMP/w/"; else cp "$real/$1" "$TMP/w/"; fi; }
  # change FILE JOB OLD NEW: replace the first OLD after `  JOB:` (or in the whole file when JOB is empty)
  change() {
    python3 - "$TMP/w/$1" "$2" "$3" "$4" <<'PY'
import sys
path, job, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
start = text.index(f"\n  {job}:\n") if job else 0
at = text.index(old, start)
open(path, "w", encoding="utf-8").write(text[:at] + new + text[at + len(old):])
PY
  }

  section "the real workflows"
  fresh; expect 0 "OK" "the rule holds as committed"

  section "leaving draft must start the full round"
  for file in $(grep -l "ready_for_review]" "$real"/*.yml); do
    file="$(basename "$file")"; n=$((n + 1))
    fresh "$file"; change "$file" "" ", ready_for_review]" "]"
    expect 1 "$file: does not start on ready_for_review" "$file without ready_for_review"
  done
  [ "$n" -ge 20 ] && ok "$n workflows were broken one at a time" || bad "only $n workflows were broken, wanted at least 20"

  section "a draft run or a rerun must not cancel the full round"
  n=0
  for file in $(grep -l "'-draft'" "$real"/*.yml); do
    file="$(basename "$file")"; n=$((n + 1))
    fresh "$file"; change "$file" "" "&& '-draft' ||" "&& '' ||"
    expect 1 "$file: a draft run shares" "$file with one group for both"
  done
  [ "$n" -ge 20 ] && ok "$n groups were broken one at a time" || bad "only $n groups were broken, wanted at least 20"
  for file in architecture barkdown-parity ci cloud console-harness elixir lane-gates; do
    fresh "$file.yml"; change "$file.yml" "" "github.run_attempt == '1' && " ""; change "$file.yml" "" "{1}-{2}" "{1}"; change "$file.yml" "" ", github.run_attempt)" ")"
    expect 1 "$file.yml: a rerun shares" "$file.yml without its own group for reruns"
  done

  section "a required gate must not pass on a draft"
  local g f j
  for g in architecture:boundary-gate barkdown-parity:parity-gate ci:web-gate cloud:cloud-gate \
           console-harness:console-gate elixir:elixir-gate lane-gates:compose-gate lane-gates:go-gate; do
    f="${g%%:*}.yml"; j="${g##*:}"
    fresh "$f"; change "$f" "$j" "github.event.pull_request.draft == true" "false"
    expect 1 "can pass on a draft" "$j without its draft step"
    fresh "$f"; change "$f" "$j" "    if: always()" "    if: github.event.pull_request.draft != true"
    expect 1 "can pass on a draft" "$j skipped on a draft (GitHub counts that as passed)"
    fresh "$f"; change "$f" "$j" "ready <number> --undo\"
          exit 1" "ready <number> --undo\""
    expect 1 "can pass on a draft" "$j whose draft step does not fail"
  done
  fresh ci.yml; change ci.yml web-gate "        if: github.event.pull_request.draft == true" "        continue-on-error: true
        if: github.event.pull_request.draft == true"
  expect 1 "can pass on a draft" "a draft step that may fail without stopping the gate"

  section "a slow job must wait"
  fresh elixir.yml; change elixir.yml mix-test "github.event.pull_request.draft != true && " ""
  expect 1 "elixir.yml: job 'mix-test' runs on a draft" "the Elixir tests without the rule"
  fresh cloud.yml; change cloud.yml changes "    if: github.event.pull_request.draft != true
" ""
  expect 1 "cloud.yml: job 'changes' runs on a draft" "a path job without the rule, and everything behind it"
  fresh js-tests.yml; change js-tests.yml test "github.event.pull_request.draft == true" "false"
  expect 1 "js-tests.yml: job 'test' runs on a draft" "a job without its first step"
  fresh barkui.yml; change barkui.yml barkui-plan "github.event.pull_request.draft == true" "false"
  expect 1 "barkui.yml: job 'barkui-check' runs on a draft" "BarkUI's plan without its first step"
  fresh elixir.yml; change elixir.yml mix-test "github.event.pull_request.draft != true && !cancelled()" "github.event.pull_request.draft != true || !cancelled()"
  expect 1 "elixir.yml: job 'mix-test' runs on a draft" "the rule joined with OR"
  fresh mobile.yml; printf 'name: new\non:\n  pull_request:\njobs:\n  slow:\n    runs-on: ubuntu-latest\n    steps:\n      - run: sleep 600\n' > "$TMP/w/new.yml"
  expect 1 "new.yml: job 'slow' runs on a draft" "a new workflow that nobody sorted"
  fresh mobile.yml; cp "$real/security.yml" "$TMP/w/"; printf '# github.event.pull_request.draft != true\n' >> "$TMP/w/security.yml"
  expect 1 "security.yml: listed as quick" "a quick workflow that starts to read the draft state"

  section "--without leaves no trace of the rule"
  for f in architecture barkdown-parity cloud console-harness elixir lane-gates; do
    out="$(without "$real/$f.yml")"
    if [[ "$out" != *"pull_request.draft"* && "$out" != *"ready_for_review"* && "$out" == *"Decide (fail-closed"* ]]; then ok "$f"; else bad "$f still has the rule, or lost its Decide step"; fi
  done

  section "nothing to measure is not a pass"
  rm -rf "$TMP/w"; mkdir "$TMP/w"; expect 2 "cannot measure" "an empty folder"

  harness_finish "draft-round-check.sh --selftest"
}

case "${1:-}" in
  --selftest) selftest ;;
  --dir) scan "${2:?--dir needs a folder}" ;;
  --without) without "${2:?--without needs a file}" ;;
  "") scan "$ROOT/.github/workflows" ;;
  *) echo "usage: draft-round-check.sh [--dir DIR | --without FILE | --selftest]" >&2; exit 2 ;;
esac
