#!/usr/bin/env bash
#
# security-gate-shape.test.sh — the shape ratchet for .github/workflows/security.yml.
#
# security.yml gained the wave-9 skip shim in wave 10: no workflow-level
# `on: … paths:`, an always-running `changes` dispatcher that FAILS rather than
# guesses, and an unmatrixed `Security gate` aggregator that ASSERTS on every
# upstream result. This harness pins that shape so it cannot quietly rot back.
#
# THE ONE FACT THIS FILE EXISTS FOR — `coe_in_needs`:
#
#   MEASURED on a throwaway probe repo: a job with `continue-on-error: true`
#   that exits 1 CONCLUDES FAILURE and renders a RED check run, but
#   `needs.<job>.result` reads `success` — byte-identical to a genuine pass.
#   `failure` and `skipped` stay distinguishable; `success` does NOT decompose,
#   and no rewrite of the aggregator's `decide()` can recover the difference,
#   because the information is destroyed before the aggregator's shell starts.
#
#   So a continue-on-error job in the aggregator's `needs` launders its own red
#   into a green context, accidentally and unfalsifiably, unless it is judged
#   on its `outputs.verdict` instead (the channelling rule, case 2).
#
# …and its mirror, `blocking_not_in_needs`: a BLOCKING job present in the
# workflow but absent from `needs` is a job the aggregator cannot judge, so it
# greens while that job reds. Both sets are DERIVED FROM security.yml, never
# hardcoded — that is what makes this ratchet self-correcting.
#
# ── THE ZERO-COE DECISION (2026-09-25, task-7a3842d12cd5437d) ───────────────
# `sobelow` was the last job carrying job-level continue-on-error; the flag was
# dropped (task-f248c4889c3322fd). That left the channelling arms with an EMPTY
# population, and `coe_in_needs_unchannelled = ""` over an empty set is the
# vacuous green this file exists to prevent. Decided shape:
#   1. The contract on the real file is the POPULATION ITSELF: `coe_jobs = ""`.
#      Re-adding the flag to sobelow, or adding it to any other job, reds that
#      arm by name. Bringing a continue-on-error job back is a deliberate edit
#      of this pin, not a side effect.
#   2. Over an empty population the emitter REFUSES: the three channelling
#      facts read EMPTY-POPULATION, never "", so an arm that still asserts ""
#      on them reds instead of greening. The real-file channelling asserts run
#      only when the population is non-empty.
#   3. The channelling machinery is kept and proven on PLANTED specimens in
#      case 4: the mutator re-adds the flag to `sobelow` (the job the rule was
#      built for) and every channelling arm must fire on that copy.
# Rejected: re-pointing the arms at another continue-on-error job (there is
# none), and letting them assert over whatever set exists (empty = vacuous).
#
# ── THE FOLDED SHAPE (the CI fold, task-71872f03e2739f61) ───────────────────
# security.yml is now ONE job, `security-gate`: the dispatcher, the shape
# ratchet and the four scan groups are steps, and `Decide` is the last step.
# Every rule above has a step-level twin, and cases 1-4 pin the twins:
#   * job `needs` -> step bindings. A result is `steps.<id>.outcome`, which
#     step-level continue-on-error does NOT launder; `steps.<id>.conclusion`
#     is the laundered channel and may never be bound (conclusion_bound).
#   * `blocking_not_in_needs` -> every muted gate step is OWNED by a breaker
#     (coe_unowned), every breaker is JUDGED (breaker_unjudged), every plain
#     id'd step is judged (plain_unjudged), and no other job exists
#     (jobs_outside_gate) except the post-verdict reporter.
#   * a job's `outputs.verdict` -> the breaker step's own outputs.verdict,
#     written by run-instrument.sh, bound to a V_* (breaker_verdict_unbound),
#     reset by the step ahead of each breaker (breaker_no_reset).
#   * the zero-coe contract still holds for JOBS (coe_jobs = "").
#
# A harness with only green cases is the defect, not the proof, so every
# assertion below has a planted mutant that makes it FIRE.

set -euo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REAL_ROOT="$(cd -- "$HERE/.." && pwd)"
WF="$REAL_ROOT/.github/workflows/security.yml"

. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

# A fixture step that fails aborts the run: a half-built repo or a missing stub
# would let a case judge the wrong head, or reach the real mix/curl.
fixture_failed() { echo "security-gate-shape.test.sh: fixture step failed: $*" >&2; exit 1; }

# ── charter D37: never `printf … | grep -q` ────────────────────────────────
# `printf '%s\n' "$x" | grep -q …` under `set -o pipefail` is a SIGPIPE trap on
# BSD grep (macOS): grep exits 0 the instant it matches, printf is killed by
# SIGPIPE, pipefail promotes 141 over grep's success, and the `if` takes the
# ELSE branch — a FALSE failure for a match that did occur. A here-string has no
# writer process to kill.
has() { grep -q -- "$2" <<<"$1"; }

harness_tmpdir security-gate-shape || exit 1
TMPROOT="$TMP"

echo "security-gate-shape.test.sh"
echo

if [ ! -f "$WF" ]; then
  echo "  FAIL — $WF does not exist" >&2
  exit 1
fi

if ! python3 -c "import yaml" 2>/dev/null; then
  echo "  FAIL — python3 with PyYAML is required to read the workflow structurally." >&2
  echo "         Refusing to fall back to regex: a regex reader silently agrees with" >&2
  echo "         every shape, which is the failure mode this ratchet exists to remove." >&2
  exit 1
fi

# ── the emitter ────────────────────────────────────────────────────────────
# A FILE rather than an inline heredoc, so the mutation proofs below run the
# very same code over deliberately-broken copies of security.yml. A detector
# never pointed at a broken input has not been shown to detect anything.
EMIT="$TMPROOT/emit-security-yml-facts.py"
cat >"$EMIT" <<'PY'
import json, re, sys, yaml

wf = yaml.safe_load(open(sys.argv[1]))
out = open(sys.argv[2], "w")
on = wf.get(True, wf.get("on"))            # PyYAML parses bare `on:` as True
jobs = wf["jobs"]
AGG = "security-gate"


def emit(k, v):
    out.write(f"{k}={v}\n")


def csv(xs):
    return ",".join(sorted(set(xs)))


# D18: a paths filter on the PULL_REQUEST arm emits NO check run — the
# context then sits "is expected." forever with nothing to fix. NARROWED TO
# THAT ARM 2026-09-10 (task-7ef9d81ed33d2b9c), from `any arm`: branch
# protection never evaluates a push-to-main run, and it is the same predicate
# scripts/shim-trigger-filter-check.sh has always used
# (`on.pull_request.paths`/`paths-ignore`, nothing else).
emit("workflow_paths", any(
    isinstance((on or {}).get(arm), dict)
    and ("paths" in on[arm] or "paths-ignore" in on[arm])
    for arm in ("pull_request", "pull_request_target")))

# THE VENUE PIN, the positive half (task-7ef9d81ed33d2b9c). The push:main arm
# IS paths-filtered on purpose; asserted TRUE so deleting that filter is a RED
# here and not a silent return to a full run per merge.
push = (on or {}).get("push")
emit("push_paths", isinstance(push, dict) and "paths" in push)

agg = jobs.get(AGG, {})
steps = [s for s in (agg.get("steps") or []) if isinstance(s, dict)]
emit("agg_present", bool(agg))
emit("agg_matrix", "strategy" in agg and "matrix" in (agg.get("strategy") or {}))
emit("agg_name", agg.get("name"))
# THE FOLDED SHAPE (task-71872f03e2739f61): the gate is ONE job. It has no
# `needs` (nothing upstream to wait on or to be skipped by) and no job-level
# `if:` (it must render on every head). Both pinned as ABSENT.
emit("agg_if", str(agg.get("if")).strip())
needs = agg.get("needs") or []
emit("agg_needs", ",".join([needs] if isinstance(needs, str) else list(needs)))

# JOB-LEVEL continue-on-error launders a red into a green context. DERIVED,
# never hardcoded; the contract is the population ZERO.
emit("coe_jobs", csv(n for n, j in jobs.items() if j.get("continue-on-error") is True))

# THE POST-VERDICT CATEGORY, unchanged from the multi-job shape. Exactly one
# shape of job legitimately lives OUTSIDE the gate: a reporter that runs AFTER
# it concluded, to carry main's own red to a human (wiring it in would be a
# cycle). A job is post-verdict iff ALL THREE hold:
#   (1) needs == [AGG] EXACTLY;
#   (2) its `if:` starts with an ANCHORED failure() — the loose \bfailure\(\)
#       admits `success() || failure()`, a job that runs on EVERY GREEN;
#   (3) it is NOT continue-on-error, so it keeps its own exit-1.
POST_VERDICT_IF = re.compile(r"^failure\(\)(\s|&|$)")
def post_verdict_shape(j):
    return (list(j.get("needs") or []) == [AGG]
            and bool(POST_VERDICT_IF.match(str(j.get("if", "")).strip())))
post_verdict = {n for n, j in jobs.items()
                if post_verdict_shape(j) and j.get("continue-on-error") is not True}
post_verdict_muted = {n for n, j in jobs.items()
                      if post_verdict_shape(j) and j.get("continue-on-error") is True}
emit("post_verdict_jobs", csv(post_verdict))
emit("post_verdict_muted", csv(post_verdict_muted))

# THE MIRROR HAZARD, in the folded shape: any OTHER job is a job the gate
# cannot judge — it has no `needs` to read it through — so the gate greens
# while that job reds. (This was `blocking_not_in_needs`.)
emit("jobs_outside_gate", csv(n for n in jobs if n != AGG and n not in post_verdict))

# ── the Decide step: the run step that defines decide() ─────────────────────
DECIDE_DEF = re.compile(r"^\s*decide\(\)\s*\{", re.M)
dec_i = next((i for i, s in enumerate(steps)
              if DECIDE_DEF.search(str(s.get("run") or ""))), None)
dec = steps[dec_i] if dec_i is not None else {}
run = str(dec.get("run") or "")
env = dec.get("env") or {}
emit("decide_present", bool(dec))
# `if: always()`: else an earlier failure skips the judge, and with it the
# fail-closed reading of every skip.
emit("decide_if", str(dec.get("if")).strip())
# LAST: a step after it would run unjudged.
emit("decide_last", dec_i is not None and dec_i == len(steps) - 1)

# THE LAUNDERING PREDICATE, folded. Step-level continue-on-error leaves a
# step's `outcome` honest and launders its `conclusion` to `success` — the
# exact analogue of the job-level measurement this file was built on. So:
#   * NO env binding may read `steps.<id>.conclusion` (MUST be empty);
#   * a result is bound as `steps.<id>.outcome`; a verdict as
#     `steps.<id>.outputs.verdict`.
outcome_var_for, verdict_var_for, conclusion_vars = {}, {}, []
for var, expr in env.items():
    e = str(expr)
    m = re.search(r"steps\.([A-Za-z0-9_-]+)\.outcome", e)
    if m:
        outcome_var_for[m.group(1)] = var
    m = re.search(r"steps\.([A-Za-z0-9_-]+)\.outputs\.verdict", e)
    if m:
        verdict_var_for[m.group(1)] = var
    if re.search(r"steps\.[A-Za-z0-9_-]+\.conclusion", e):
        conclusion_vars.append(var)
emit("conclusion_bound", csv(conclusion_vars))

consumed = set(re.findall(
    r'^\s*decide\s+"[^"]*"\s+"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"', run, re.M))
verdict_consumed = set(re.findall(
    r'^\s*decide_verdict\s+"[^"]*"\s+"\$\{?([A-Za-z_][A-Za-z0-9_]*)(?::-)?\}?"', run, re.M))

def judged(sid):
    return (outcome_var_for.get(sid) in consumed
            or verdict_var_for.get(sid) in verdict_consumed)

# ── the breakers: one per scan group, each owning its gate steps ────────────
def is_breaker(s):
    body = [l for l in str(s.get("run") or "").strip().splitlines() if l.strip()]
    return (len(body) == 1 and body[0].strip().rstrip('"').endswith("main-red-breaker.sh")
            and "STEP_NAMES" in (s.get("env") or {}))
breakers = [s for s in steps if is_breaker(s)]
emit("breaker_count", len(breakers))
owned = {}
for b in breakers:
    try:
        names = json.loads((b.get("env") or {}).get("STEP_NAMES") or "{}")
    except Exception:
        names = {}
    for k in names:
        owned.setdefault(k, str(b.get("id") or ""))
# Every breaker must carry an id and be JUDGED by Decide — on its outcome via
# decide(), or on its verdict via decide_verdict(). A breaker nobody reads is a
# scan group whose red reaches nothing but its own step.
emit("breaker_unjudged", csv(str(b.get("id") or "<no id>") for b in breakers
                             if not b.get("id") or not judged(str(b["id"]))))
# …and each is CHANNELLED: wrapped in run-instrument.sh (whose `verdict=` lands
# on the step's own outputs), with that verdict bound to a V_* in Decide, and
# with a reset step (BP_STEP_VERDICT= and BP_REFUSALS= into $GITHUB_ENV, run
# always()) directly ahead of it, so one group's verdict cannot bleed into the
# next group's (run-instrument combines worst-first across a job).
emit("breaker_unchannelled", csv(str(b.get("id") or "<no id>") for b in breakers
                                 if "run-instrument.sh" not in str(b.get("run"))))
emit("breaker_verdict_unbound", csv(str(b.get("id") or "<no id>") for b in breakers
                                    if str(b.get("id") or "") not in verdict_var_for))
RESET = re.compile(r'echo "BP_STEP_VERDICT=" >> "\$GITHUB_ENV"')
def reset_before(b):
    i = steps.index(b)
    if i == 0:
        return False
    prev = steps[i - 1]
    return (bool(RESET.search(str(prev.get("run") or "")))
            and "BP_REFUSALS=" in str(prev.get("run") or "")
            and str(prev.get("if", "")).replace(" ", "").startswith("${{always()"))
emit("breaker_no_reset", csv(str(b.get("id") or "<no id>") for b in breakers
                             if not reset_before(b)))

# Every continue-on-error step with an id is a GATE step and must be OWNED by a
# breaker (named in some STEP_NAMES): its own red is muted, so a step no
# breaker owns is a red that reaches nothing. And it must NOT be judged
# directly — that would bypass the breaker's inherited-from-main reading.
coe_steps = [s for s in steps if s.get("continue-on-error") is True]
emit("coe_unowned", csv(str(s["id"]) for s in coe_steps if s.get("id") and str(s["id"]) not in owned))
emit("coe_judged_directly", csv(str(s["id"]) for s in coe_steps if s.get("id")
                                and (str(s["id"]) in outcome_var_for or str(s["id"]) in verdict_var_for)))
# An id-less continue-on-error step reaches NO verdict at all. Pinned as an
# exact set: today only the cloud deps fetch, whose failure the oracle step
# then reads as CANNOT READ (exit 3).
emit("coe_idless", "|".join(sorted(str(s.get("name")) for s in coe_steps if not s.get("id"))))

# Every OTHER id'd run step (not continue-on-error, not a breaker, not Decide)
# fails the job by itself, and must ALSO be judged, so a skip of it is read
# against its gate: the dispatcher and the shape ratchet.
plain = [str(s["id"]) for s in steps
         if s.get("id") and "run" in s and s.get("continue-on-error") is not True
         and not is_breaker(s) and s is not dec]
emit("plain_steps", csv(plain))
emit("plain_unjudged", csv(i for i in plain if not judged(i)))

# Which breakers are judged on the verdict route (pinned in case 2).
emit("judged_on_verdict", csv(str(b["id"]) for b in breakers if b.get("id")
                              and outcome_var_for.get(str(b["id"])) not in consumed
                              and verdict_var_for.get(str(b["id"])) in verdict_consumed))

# Companion cardinalities: an empty difference is only meaningful if the sets
# it is computed from are populated.
emit("outcome_bindings_count", len(outcome_var_for))
emit("verdict_bindings_count", len(verdict_var_for))
emit("decide_consumes_count", len(consumed) + len(verdict_consumed))
emit("coe_steps_count", len(coe_steps))

# ── the dispatcher step ─────────────────────────────────────────────────────
disp = next((s for s in steps if s.get("id") == "sets"), {})
emit("dispatcher_present", bool(disp))
emit("dispatcher_if", str(disp.get("if", "")))
emit("dispatcher_outputs", csv(re.findall(r"steps\.sets\.outputs\.([A-Za-z0-9_]+)", json.dumps(agg))))

# ── every scan group is gated on its own dispatcher output ──────────────────
# Group = a breaker plus the gate steps its STEP_NAMES owns, keyed by the
# breaker's run-instrument slug. gate::<slug> is the set of primary outputs
# (api|locks) those steps' `if:` read; ungated::<slug> names any step of the
# group whose `if:` reads neither.
by_id = {str(s.get("id")): s for s in steps if s.get("id")}
GATE = re.compile(r"steps\.sets\.outputs\.(api|locks) == 'true'")
for b in breakers:
    m = re.search(r"run-instrument\.sh\"?\s+(\S+)", str(b.get("run")))
    slug = m.group(1) if m else str(b.get("id"))
    try:
        names = json.loads((b.get("env") or {}).get("STEP_NAMES") or "{}")
    except Exception:
        names = {}
    group = [b] + [by_id[k] for k in names if k in by_id]
    gates = set()
    ungated = []
    for s in group:
        g = set(GATE.findall(str(s.get("if", ""))))
        if not g:
            ungated.append(str(s.get("id")))
        gates |= g
    emit(f"gate::{slug}", csv(gates))
    emit(f"ungated::{slug}", csv(ungated))
out.close()
PY

FACTS="$TMPROOT/security-yml-facts.txt"
python3 "$EMIT" "$WF" "$FACTS"

fact() { sed -n "s|^$1=||p" "$FACTS"; }
assert_fact() {
  if [ "$(fact "$1")" = "$2" ]; then ok "$1 = $2"; else bad "$1 = '$(fact "$1")', wanted '$2'"; fi
}
# A lower bound, never an equality: pinning the exact roster would red this
# harness the day a legitimate group is added, which is churn, not safety. The
# bound only has to exclude ZERO — what a broken parser returns.
assert_fact_min() {
  local got
  got="$(fact "$1")"
  case "$got" in
    '' | *[!0-9]*) bad "$1 = '$got' — not a number, the emitter is broken" ;;
    *)
      if [ "$got" -ge "$2" ]; then ok "$1 = $got (>= $2)"; else
        bad "$1 = $got, wanted >= $2 — the detector is neutered, not the tree clean"
      fi
      ;;
  esac
}

echo "case 1: security.yml carries the shim shape (folded: one job)"
assert_fact workflow_paths False
assert_fact push_paths True
assert_fact agg_present True
assert_fact agg_matrix False
assert_fact agg_name "Security gate"
# One job: no job-level if (it renders on every head) and no needs.
assert_fact agg_if "None"
assert_fact agg_needs ""
assert_fact decide_present True
assert_fact decide_if "always()"
assert_fact decide_last True
assert_fact dispatcher_present True
assert_fact dispatcher_if ""
# THREE outputs: `api` gates the three code-reading groups, `locks` gates
# mix-audit (task-76e529e61d9e34d0), `sobelow_gate` gates two STEPS inside the
# sobelow group (task-7d13174d1e8ef0a9). Pinned as the exact set, so a new
# venue split nobody judged reds here, and so does dropping one.
assert_fact dispatcher_outputs "api,locks,sobelow_gate"
echo "  info — continue-on-error steps in security.yml: $(fact coe_steps_count)"
echo

echo "case 2: THE LAUNDERING GUARD and its mirror, folded"
# No JOB carries continue-on-error (the zero-coe contract, task-7a3842d12cd5437d).
assert_fact coe_jobs ""
# No binding reads a laundered `conclusion`.
assert_fact conclusion_bound ""
# Every muted gate step is owned by a breaker, and judged only through it.
assert_fact coe_unowned ""
assert_fact coe_judged_directly ""
assert_fact coe_idless "Fetch cloud deps (hex.audit cannot load a lock whose deps are absent)"
# Every breaker is judged, channelled, bound and isolated.
assert_fact breaker_unjudged ""
assert_fact breaker_unchannelled ""
assert_fact breaker_verdict_unbound ""
assert_fact breaker_no_reset ""
# The verdict route is live for exactly the group judged on it today.
assert_fact judged_on_verdict "brk_sobelow"
# The dispatcher and the shape ratchet fail the job themselves AND are judged.
assert_fact plain_steps "sets,shape"
assert_fact plain_unjudged ""
# No job the gate cannot judge; the reporter is the one exemption, unmuted.
assert_fact jobs_outside_gate ""
assert_fact post_verdict_jobs "report-main-failure"
assert_fact post_verdict_muted ""
assert_fact_min breaker_count 4
assert_fact_min outcome_bindings_count 3
assert_fact_min verdict_bindings_count 3
assert_fact_min decide_consumes_count 3
assert_fact_min coe_steps_count 3
echo

echo "case 3: every scan group is gated on the dispatcher, not on a path filter"
# THE THREE CODE-READING GROUPS share one gate: they analyse api/ source.
for g in main-red-breaker-sobelow main-red-breaker-inline-overlap main-red-breaker-baseline-fingerprint; do
  assert_fact "gate::$g" "api"
  assert_fact "ungated::$g" ""
done
# mix-audit IS NOT ONE OF THEM (2026-09-20, task-76e529e61d9e34d0). It reads no
# source at all: it resolves the LOCKFILES against an advisory database, so its
# gate is the lock set. Pinned by predicate, so reverting it to `api` reds here.
assert_fact "gate::main-red-breaker-mix-audit" "locks"
assert_fact "ungated::main-red-breaker-mix-audit" ""
# …and the gate it is judged against in Decide must be the SAME output.
if grep -Eq '^ *decide "mix-audit" +"\$\{R_AUDIT\}" +"\$\{O_LOCKS' "$WF"; then
  ok "the aggregator judges mix-audit's skip against O_LOCKS, the output that gates it"
else
  bad "the aggregator does not judge mix-audit against O_LOCKS — a skip authorised by locks=false would red"
fi
if grep -q 'O_LOCKS: \${{ steps.sets.outputs.locks }}' "$WF"; then
  ok "the aggregator binds O_LOCKS from the dispatcher"
else
  bad "O_LOCKS is not bound in the aggregator — it would always be empty, and an empty gate is not 'false'"
fi
echo

# ── case 4: the mutants — every assertion above must be able to FIRE ────────
echo "case 4: each assertion is proven able to fail"
MUT="$TMPROOT/mutate-security-yml.py"
cat >"$MUT" <<'PY'
import re, sys, yaml

src, dst, mode = sys.argv[1], sys.argv[2], sys.argv[3]
wf = yaml.safe_load(open(src))
jobs = wf["jobs"]
agg = jobs["security-gate"]
steps = agg["steps"]
dec = next(s for s in steps if re.search(r"^\s*decide\(\)\s*\{", str(s.get("run") or ""), re.M))
def step(i): return next(s for s in steps if s.get("id") == i)
def drop_line(prefix):
    old = dec["run"]
    dec["run"] = "\n".join(l for l in old.split("\n") if not l.lstrip().startswith(prefix))
    assert dec["run"] != old, "the line to drop is not there: " + prefix

if mode == "clean":
    pass
elif mode == "coe-job":
    agg["continue-on-error"] = True
elif mode == "extra-job":
    jobs["fleet-drift"] = {"runs-on": "ubuntu-latest", "steps": [{"run": "exit 1"}]}
elif mode == "agg-needs":
    jobs["fleet-drift"] = {"runs-on": "ubuntu-latest", "steps": [{"run": "true"}]}
    agg["needs"] = ["fleet-drift"]
elif mode == "agg-if":
    agg["if"] = "github.event_name == 'push'"
elif mode == "conclusion-bound":
    # the laundered channel: a coe step's CONCLUSION reads success over a red
    dec["env"]["R_LAUNDERED"] = "${{ steps.ov1.conclusion }}"
elif mode == "coe-direct":
    dec["env"]["R_DIRECT"] = "${{ steps.ov2.outcome }}"
elif mode == "coe-unowned":
    i = steps.index(dec)
    steps.insert(i, {"name": "rogue", "id": "rogue", "continue-on-error": True, "run": "exit 1"})
elif mode == "overlap-unjudged":
    drop_line('decide "sobelow-inline-overlap"')
elif mode == "verdict-unjudged":
    drop_line('decide_verdict "sobelow"')
elif mode == "verdict-unbound":
    del dec["env"]["V_SOBELOW"]
elif mode == "breaker-bare":
    b = step("brk_audit")
    b["run"] = 'bash "$GITHUB_WORKSPACE/scripts/main-red-breaker.sh"'
elif mode == "no-reset":
    i = steps.index(step("brk_fingerprint"))
    assert "BP_STEP_VERDICT" in str(steps[i - 1].get("run")), "no reset step to delete"
    del steps[i - 1]
elif mode == "shape-unjudged":
    drop_line('decide "gate-shape"')
elif mode == "decide-if":
    dec.pop("if", None)
elif mode == "decide-not-last":
    steps.append({"name": "after the judge", "id": "late", "run": "exit 1"})
elif mode == "regate":
    s = step("aud2")
    s["if"] = s["if"].replace("steps.sets.outputs.locks", "steps.sets.outputs.api")
elif mode == "ungate":
    s = step("ov3")
    s["if"] = "${{ !cancelled() }}"
elif mode == "paths":
    on = wf.pop(True, None) or wf.pop("on", None)
    on["pull_request"] = {"paths": ["api/**"]}
    wf["on"] = on
elif mode == "pushpaths":
    on = wf.pop(True, None) or wf.pop("on", None)
    on["push"].pop("paths", None)
    wf["on"] = on
elif mode == "matrix":
    agg["strategy"] = {"matrix": {"otp": ["27.0"]}}
elif mode == "reporter-muted":
    jobs["report-main-failure"]["continue-on-error"] = True
elif mode == "reporter-alwaysruns":
    jobs["report-main-failure"]["if"] = "success() || failure()"
elif mode == "reporter-unwired":
    jobs["report-main-failure"]["needs"] = []
else:
    raise SystemExit("unknown mode " + mode)

yaml.safe_dump(wf, open(dst, "w"))
PY

# mutant <mode> <fact> <expected>
mutant() {
  local mode="$1" key="$2" want="$3" f="$TMPROOT/mut-$1.yml" ff="$TMPROOT/mut-$1.facts" got
  # `clean` goes through the same load/dump round-trip as the broken copies, so
  # the ONLY variable between them is the mutation itself.
  python3 "$MUT" "$WF" "$f" "$mode"
  python3 "$EMIT" "$f" "$ff"
  got="$(sed -n "s|^${key}=||p" "$ff")"
  if [ "$got" = "$want" ]; then
    ok "mutation[$mode]: $key = '${got}'"
  else
    bad "mutation[$mode]: $key = '${got}', wanted '${want}'"
  fi
}

mutant clean            coe_jobs              ""
mutant clean            jobs_outside_gate     ""
mutant clean            plain_unjudged        ""
mutant clean            breaker_unjudged      ""
mutant coe-job          coe_jobs              "security-gate"
mutant extra-job        jobs_outside_gate     "fleet-drift"       # a job the gate cannot judge
mutant agg-needs        agg_needs             "fleet-drift"
mutant agg-if           agg_if                "github.event_name == 'push'"
mutant conclusion-bound conclusion_bound      "R_LAUNDERED"       # the laundered channel
mutant conclusion-bound coe_judged_directly   ""                  # …is caught by name, not by luck
mutant coe-direct       coe_judged_directly   "ov2"               # a muted step judged past its breaker
mutant coe-unowned      coe_unowned           "rogue"             # a muted step no breaker owns
mutant overlap-unjudged breaker_unjudged      "brk_overlap"       # noted is not judged
mutant verdict-unjudged breaker_unjudged      "brk_sobelow"
mutant verdict-unjudged judged_on_verdict     ""
mutant verdict-unbound  breaker_verdict_unbound "brk_sobelow"
mutant breaker-bare     breaker_unchannelled  "brk_audit"
mutant no-reset         breaker_no_reset      "brk_fingerprint"
mutant shape-unjudged   plain_unjudged        "shape"
mutant decide-if        decide_if             "None"
mutant decide-not-last  decide_last           "False"
mutant regate           "gate::main-red-breaker-mix-audit" "api,locks"
mutant ungate           "ungated::main-red-breaker-inline-overlap" "ov3"
mutant paths            workflow_paths        "True"              # a re-added pull_request paths is DETECTED
mutant clean            push_paths            "True"              # the venue pin is TRUE on the shipped file
mutant pushpaths        push_paths            "False"             # deleting the push paths filter is DETECTED
mutant matrix           agg_matrix            "True"              # a matrixed gate is DETECTED
# The post-verdict exemption is a PREDICATE, and each of its three clauses is
# proven able to withdraw it.
mutant clean               post_verdict_jobs  "report-main-failure"
mutant clean               post_verdict_muted ""
mutant reporter-muted      post_verdict_jobs  ""                    # clause (3): muting withdraws it
mutant reporter-muted      post_verdict_muted "report-main-failure"
mutant reporter-alwaysruns post_verdict_jobs  ""                    # clause (2): an unanchored if is refused
mutant reporter-alwaysruns jobs_outside_gate  "report-main-failure"
mutant reporter-unwired    post_verdict_jobs  ""                    # clause (1): empty needs is not the cycle
mutant reporter-unwired    jobs_outside_gate  "report-main-failure"
echo

# ── case 5: the dispatcher, driven against a real git repo ─────────────────
# The step body is EXTRACTED FROM security.yml and executed, so this cannot
# drift from what CI runs. The two `${{ … }}` expressions are substituted from
# the environment so the body can run outside Actions.
echo "case 5: the dispatcher fails rather than skips when it cannot tell"
DISP="$TMPROOT/dispatch-step.sh"
python3 - "$WF" "$DISP" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
# Any job: `changes` until the CI fold, a step of `security-gate` since.
step = [s for j in wf["jobs"].values() for s in (j.get("steps") or [])
        if s.get("id") == "sets"][0]
body = (step["run"]
        .replace("${{ github.event_name }}", "${T_EVENT}")
        .replace("${{ github.event.pull_request.base.sha }}", "${T_BASE}"))
open(sys.argv[2], "w").write(body)
PY

OUT="$TMPROOT/step.out"
DR="$TMPROOT/dispatchrepo"
# NON-EMPTY moved.ex on purpose: the rename cases below need git's rename
# detection to actually fire, and an empty blob is not a rename source worth
# the name.
mkdir -p "$DR/api/lib" "$DR/docs" "$DR/.github/workflows" &&
  : >"$DR/api/lib/thing.ex" &&
  printf 'moved-a\nmoved-b\nmoved-c\n' >"$DR/api/lib/moved.ex" &&
  : >"$DR/docs/guide.md" &&
  : >"$DR/.github/workflows/security.yml" &&
  : >"$DR/.github/workflows/elixir.yml" &&
  git -C "$DR" init -q &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm base >/dev/null 2>&1 ||
  fixture_failed "the dispatch repo's base commit"
BASE_SHA="$(git -C "$DR" rev-parse HEAD)" && [ -n "$BASE_SHA" ] || fixture_failed "rev-parse of the base commit"

# dispatch <label> <expected-rc> <expected-api> <event> <base> <expected-locks>
#
# THE SIXTH ARGUMENT IS REQUIRED, not optional (2026-09-20,
# task-76e529e61d9e34d0). An optional one would leave every pre-existing call
# site silently unmeasured on the new output, and an output no arm reads is
# exactly how a venue split disarms a gate without reddening anything. `-` is
# the explicit "this arm does not reach a verdict" marker, the same spelling the
# api column already uses for the refusal cases.
dispatch() {
  local label="$1" want="$2" wa="$3" ev="$4" bs="$5" wl="${6:?dispatch: the expected locks value is required}"
  local rc got gotl
  : >"$TMPROOT/gh_output"
  (cd "$DR" && env T_EVENT="$ev" T_BASE="$bs" GITHUB_OUTPUT="$TMPROOT/gh_output" \
    bash --noprofile --norc "$DISP") >"$OUT" 2>&1 && rc=0 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    ok "$label -> exit $rc"
  else
    bad "$label -> exit $rc, wanted $want"
    sed 's/^/        /' "$OUT" >&2
    return 0
  fi
  # A bare `return` here would propagate the test's exit status and, under
  # `set -e`, abort the whole harness mid-run — silently truncating the
  # remaining cases into an apparent pass.
  [ "$want" -eq 0 ] || return 0
  got="$(sed -n 's/^api=//p' "$TMPROOT/gh_output")"
  if [ "$got" = "$wa" ]; then
    ok "  …emits api=$got"
  else
    bad "  …emitted api=$got, wanted api=$wa"
  fi
  gotl="$(sed -n 's/^locks=//p' "$TMPROOT/gh_output")"
  if [ "$gotl" = "$wl" ]; then
    ok "  …emits locks=$gotl"
  else
    bad "  …emitted locks='$gotl', wanted locks=$wl"
  fi
}

says() {
  if has "$(cat "$OUT")" "$1"; then ok "  …$2"; else
    bad "  …never printed '$1': $(cat "$OUT")"
  fi
}

# a docs-only PR is the whole point of the shim: skip the heavy jobs honestly —
# and, unlike the old workflow-level filter, still publish a check run.
git -C "$DR" checkout -q -b docs-only &&
  : >"$DR/docs/another.md" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm docs >/dev/null 2>&1 ||
  fixture_failed "the docs-only branch"
dispatch "docs-only PR" 0 false pull_request "$BASE_SHA" false

git -C "$DR" checkout -q -b apichange "$BASE_SHA" &&
  printf 'x\n' >"$DR/api/lib/thing.ex" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm api >/dev/null 2>&1 ||
  fixture_failed "the apichange branch"
dispatch "api/** PR" 0 true pull_request "$BASE_SHA" false

# the workflow's own file is in the set — editing the gate must run the gate
git -C "$DR" checkout -q -b wfchange "$BASE_SHA" &&
  printf 'x\n' >"$DR/.github/workflows/security.yml" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm wf >/dev/null 2>&1 ||
  fixture_failed "the wfchange branch"
dispatch "security.yml-only PR" 0 true pull_request "$BASE_SHA" true

# …and a NEIGHBOURING workflow is not, so the filter is a filter and not a
# tautology that returns true for everything.
git -C "$DR" checkout -q -b otherwf "$BASE_SHA" &&
  printf 'x\n' >"$DR/.github/workflows/elixir.yml" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm otherwf >/dev/null 2>&1 ||
  fixture_failed "the otherwf branch"
dispatch "elixir.yml-only PR" 0 false pull_request "$BASE_SHA" false

# ── THE LOCK SET (task-76e529e61d9e34d0) ─────────────────────────────────
# `api/** PR` above already carries the headline: api=true with locks=FALSE —
# an api/lib edit runs Sobelow and does NOT run the CVE audit. These two arms
# are the other side of it, so the pair cannot pass by the lock arm being
# unreachable: a lockfile edit MUST dispatch the audit, and a lockfile in the
# OTHER tree (cloud/) must too, because the second oracle reads both.
git -C "$DR" checkout -q -b lockchange "$BASE_SHA" &&
  mkdir -p "$DR/api" &&
  printf 'lock\n' >"$DR/api/mix.lock" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm lock >/dev/null 2>&1 ||
  fixture_failed "the lockchange branch"
dispatch "api/mix.lock PR" 0 true pull_request "$BASE_SHA" true

git -C "$DR" checkout -q -b cloudlock "$BASE_SHA" &&
  mkdir -p "$DR/cloud" &&
  printf 'lock\n' >"$DR/cloud/mix.lock" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm cloudlock >/dev/null 2>&1 ||
  fixture_failed "the cloudlock branch"
# api=FALSE, locks=TRUE — the ONE shape that proves the two outputs are
# independent and not two names for the same predicate. (The job is still gated
# behind this dispatcher only; the pre-existing topological note in the
# mix-audit step about cloud-only PRs is what this arm now makes reachable.)
dispatch "cloud/mix.lock-only PR" 0 false pull_request "$BASE_SHA" true

git -C "$DR" checkout -q -b oraclechange "$BASE_SHA" &&
  mkdir -p "$DR/scripts" &&
  printf 'x\n' >"$DR/scripts/hex-audit-oracle.sh" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm oracle >/dev/null 2>&1 ||
  fixture_failed "the oraclechange branch"
dispatch "the oracle script itself" 0 false pull_request "$BASE_SHA" true

# push to main never skips, regardless of what changed — BOTH sets, because a
# `locks` that forgot this arm would strand the CVE audit off main entirely and
# the venue move would be a deletion wearing a venue move's comment.
dispatch "push event" 0 true push "" true

# ── THE FALSE-GREEN CLASSES the plain `--name-only` producer let through ────
# Wave 10 closed these in elixir.yml, cloud.yml and console-harness.yml; this
# workflow was transplanted from the PRE-FIX shim and carried them in. Every
# probe above this line is ASCII and rename-free, which is exactly why the shape
# ratchet could not have caught either family — and here the consequence is that
# `Security gate` greens over a Sobelow/mix-audit run that never happened.
# `git diff --name-only` QUOTES a path containing `"` (even under
# core.quotepath=false), and rename detection prints only the DESTINATION.

# (1) a DOUBLE-QUOTE path inside the declared set. Not merely a non-ASCII one:
#     core.quotepath=false silences the octal escaping and leaves this class
#     wide open, so a fix tested only against é would certify a hole.
git -C "$DR" checkout -q -b dquote "$BASE_SHA" &&
  printf 'x\n' >"$DR/api/lib/we\"ird.ex" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm dquote >/dev/null 2>&1 ||
  fixture_failed "the dquote branch"
dispatch 'a path containing a double quote' 0 true pull_request "$BASE_SHA" false

# (2) a rename OUT of the declared set. Analysed code just left api/** — the
#     scan MUST run — but rename detection names only docs/.
git -C "$DR" checkout -q -b renameout "$BASE_SHA" &&
  git -C "$DR" mv api/lib/moved.ex docs/moved.ex >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm renameout >/dev/null 2>&1 ||
  fixture_failed "the renameout branch"
dispatch "a rename OUT of the declared set" 0 true pull_request "$BASE_SHA" false

# (3) …and a rename INTO the set still classifies true — `--no-renames` prints
#     BOTH sides, so closing (2) must not have cost the obvious direction.
git -C "$DR" checkout -q -b renamein "$BASE_SHA" &&
  git -C "$DR" mv docs/guide.md api/lib/guide.md >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm renamein >/dev/null 2>&1 ||
  fixture_failed "the renamein branch"
dispatch "a rename INTO the declared set" 0 true pull_request "$BASE_SHA" false

# (4) A NEWLINE INSIDE A PATH (cch-bl-nul-native-path-matcher). The case loop
#     now reads NUL records (`read -d ''`), so `api/li<LF>b/x.ex` reaches the
#     `api/*` arm WHOLE. Green on the old tr producer too — its `api/li`
#     fragment still matched — so this pins the new reader rather than
#     reproducing a skip: `api/*` cannot be skipped by a split.
git -C "$DR" checkout -q -b nldir "$BASE_SHA" &&
  mkdir -p "$DR/api/li"$'\n'"b" &&
  printf 'x\n' >"$DR/api/li"$'\n'"b/x.ex" &&
  git -C "$DR" add -A >/dev/null 2>&1 &&
  git -C "$DR" -c user.email=t@t -c user.name=t commit -qm nldir >/dev/null 2>&1 ||
  fixture_failed "the nldir branch"
dispatch '(4) a NEWLINE inside the directory of an in-set path (api/li<LF>b/x.ex)' 0 true pull_request "$BASE_SHA" false

# THE FAILURE PATHS — the polarity that makes the shim safe.
# An empty diff is the ONE "cannot tell" that does not fail: a revert pair or a
# branch-sync PR nets to nothing and is perfectly legal, and an ::error:: there
# leaves its author with a red check run and no self-service fix. It dispatches
# TRUE — the whole security suite: expensive, never wrong. Everything else reds.
git -C "$DR" checkout -q -b emptydiff "$BASE_SHA" || fixture_failed "the emptydiff branch"
dispatch "empty diff (base == HEAD)" 0 true pull_request "$(git -C "$DR" rev-parse HEAD)" true
says "changed-file set is EMPTY" "names the shape"
says "::warning" "as a WARNING, not a brick"
dispatch "unresolvable base sha" 1 - pull_request 0000000000000000000000000000000000000000 -
says "not resolvable in this checkout" "refuses to guess a base"
says "::error::" "refuses with an annotation"
dispatch "missing base sha" 1 - pull_request "" -
says "carries no base sha" "says why"
says "::error::" "refuses with an annotation"

# a base with NO common ancestor: `git diff base...HEAD` exits 128 with a bare
# `fatal: … no merge base` and zero annotation. Named, not fatalled.
git -C "$DR" checkout -q --orphan noancestor >/dev/null 2>&1
git -C "$DR" rm -rq --cached . >/dev/null 2>&1 || true
rm -rf "${DR:?}/api" "${DR:?}/docs"
mkdir -p "$DR/api/lib"
printf 'z\n' >"$DR/api/lib/orphan.ex"
git -C "$DR" add -A >/dev/null 2>&1
git -C "$DR" -c user.email=t@t -c user.name=t commit -qm orphan >/dev/null 2>&1
dispatch "a base with no common ancestor" 1 - pull_request "$BASE_SHA" -
says "share NO common ancestor" "names the condition, not a raw git fatal"
says "refusing a two-dot fallback" "refuses the fallback that sweeps in the whole base"
echo

# ── case 6: the Security gate decides, and can be made red on purpose ───────
# The step body is EXTRACTED FROM security.yml and executed, so this cannot be a
# paraphrase of what CI runs. Each case supplies exactly the env GitHub would.
echo "case 6: the Security gate decides over every upstream result"
AGG="$TMPROOT/security-gate-step.sh"
python3 - "$WF" "$AGG" <<'PY'
import re, sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
# the Decide step: the one that defines decide() (the folded job runs the
# dispatcher and every scan as earlier steps).
step = [s for s in wf["jobs"]["security-gate"]["steps"]
        if re.search(r"^\s*decide\(\)\s*\{", str(s.get("run") or ""), re.M)][0]
open(sys.argv[2], "w").write(step["run"])
PY

# gate <label> <expected-rc> KEY=VAL...
gate() {
  local label="$1" want="$2" rc
  shift 2
  # V_SOBELOW defaults to the clean verdict so the pre-existing arms below keep
  # measuring what they were written to measure; `env` takes the LAST occurrence
  # of a name, so any caller that passes its own V_SOBELOW overrides this.
  env -i PATH="$PATH" HOME="$HOME" V_SOBELOW=MEASURED-CLEAN "$@" bash --noprofile --norc "$AGG" >"$OUT" 2>&1 && rc=0 || rc=$?
  if [ "$rc" -eq "$want" ]; then
    ok "$label -> exit $rc"
  else
    bad "$label -> exit $rc, wanted $want"
    sed 's/^/        /' "$OUT" >&2
  fi
}

gate "everything succeeded" 0 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true
gate "docs-only: gated jobs skipped against api=false" 0 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=skipped R_FINGERPRINT=skipped R_AUDIT=skipped O_API=false O_LOCKS=false V_SOBELOW=
# ── THE VENUE MOVE, BOTH DIRECTIONS (task-76e529e61d9e34d0) ────────────────
# The new shape is api=true + locks=false: an api/ PR that does not move a
# lockfile. Without the first arm the move is unmeasured; without the second the
# gate would accept ANY mix-audit skip and the move would have silently disarmed
# the CVE audit's aggregation instead of relocating it. Both arms run the
# EXTRACTED step body, so neither is a paraphrase of the decision in CI.
gate "api PR that touches no lockfile: the CVE audit skipped against locks=false" 0 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=skipped O_API=true O_LOCKS=false
gate "the CVE audit skipped though locks said true" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=skipped O_API=true O_LOCKS=true
gate "the CVE audit skipped with an EMPTY locks gate (unbound O_LOCKS)" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=skipped O_API=true
gate "a blocking job FAILED" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=failure O_API=true
gate "the CVE audit was CANCELLED" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=cancelled O_API=true
gate "a job skipped though its gate said true" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=skipped R_FINGERPRINT=success R_AUDIT=success O_API=true O_LOCKS=true
gate "the dispatcher itself failed" 1 \
  R_CHANGES=failure R_SHAPE=success R_OVERLAP=skipped R_FINGERPRINT=skipped R_AUDIT=skipped O_API=
gate "an EMPTY result (job not in needs)" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT= O_API=true
gate "an unrecognised result" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=neutral O_API=true
# The shape ratchet is unfiltered, so a SKIP of it is never legitimate — it can
# only mean the job never ran. Without this clause the new needs entry would be
# judged by `decide` but never exercised in any direction that can red.
gate "the shape ratchet was SKIPPED (never legitimate — it is unfiltered)" 1 \
  R_CHANGES=success R_SHAPE=skipped R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true
gate "the shape ratchet FAILED" 1 \
  R_CHANGES=success R_SHAPE=failure R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true
# Same reasoning for the fingerprint ratchet: reaching `needs` and being read by
# `decide` proves it is WIRED, not that either verdict travels. These two drive
# it in the only directions that can red.
gate "the fingerprint ratchet FAILED" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=failure R_AUDIT=success O_API=true
gate "the fingerprint ratchet skipped though its gate said true" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=skipped R_AUDIT=success O_API=true
echo

# ── case 6b: the Sobelow verdict actually travels (dr-w25-bl-security-gate-
#    cannot-see-sobelow) ──────────────────────────────────────────────────────
# The whole point of the change these arms guard: BEFORE it, the extracted step
# body above exited 0 for EVERY Sobelow state — MEASURED-DEFECT, REFUSED,
# UNKNOWN and empty alike, with `needs.sobelow.result` set to `failure` or to
# `success`, 8 of 8 green — because `sobelow` was in no `needs` and bound to no
# env var. The gate could not distinguish "Sobelow found nothing" from "Sobelow
# was never in the picture". Each arm below is one of those eight worlds, now
# driven through the channel `continue-on-error` cannot launder.
#
# These use the REAL vocabulary scripts/run-instrument.sh emits
# (MEASURED-CLEAN / MEASURED-DEFECT / REFUSED / UNKNOWN / empty) — a fixture
# encoding a shape the tool never emits measures nothing.
echo "case 6b: a Sobelow regression reaches the aggregate"
gate "Sobelow measured clean" 0 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=MEASURED-CLEAN
gate "Sobelow found a NEW finding (the regression this gate was blind to)" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=MEASURED-DEFECT
says "MEASURED-DEFECT" "names the verdict, not just 'something is wrong'"
gate "Sobelow REFUSED to measure — not installed, crashed, wiring broken" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=REFUSED
says "REFUSED TO MEASURE" "an unreadable result is CANNOT READ, never a pass"
gate "Sobelow exited on a signal (UNKNOWN)" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=UNKNOWN
# THE ABSENCE ARM. An empty verdict on a DISPATCHED job is the shape a deleted
# Publish step, an early job death, or a broken binding all produce — and it is
# exactly the state the old wiring made indistinguishable from clean.
gate "Sobelow was dispatched and published NO verdict" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=
says "CANNOT READ is not a pass" "refuses over the hole instead of greening"
gate "an unrecognised verdict word" 1 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=success R_FINGERPRINT=success R_AUDIT=success O_API=true V_SOBELOW=neutral
# …and the one legitimate empty: the dispatcher said api was untouched, so the
# job never ran. Without this arm the CANNOT-READ rule above would red every
# docs-only head.
gate "docs-only: Sobelow legitimately not dispatched" 0 \
  R_CHANGES=success R_SHAPE=success R_OVERLAP=skipped R_FINGERPRINT=skipped R_AUDIT=skipped O_API=false O_LOCKS=false V_SOBELOW=
echo

# ── case 7: the baseline census in security.yml's header is DERIVED, not told ─
#
# THE DEFECT THIS EXISTS FOR. security.yml's header carried a row count for
# api/.sobelow-skips. It read 57, then 41, then 35 — each true when written,
# each rotted in place. The wave that wrote 35 noticed the rot and its remedy
# was PROSE: it published the derivation command beside the number so "the next
# reader re-measures instead of trusting this line". Nobody ran it. Measured at
# 6c4b904f9 the file held 24 rows, and three of six per-class figures had
# drifted (Traversal.FileModule 18->9, DOS.StringToAtom 6->4, AST-anchored
# 28->17). A command in a comment is not an instrument — nothing executes it.
#
# This case executes it. The `census:` lines in the header are a table; the
# table is compared against the file it describes, and a mismatch NAMES the
# class that drifted rather than saying "something is stale".
#
# WHY IT BELONGS HERE. `gate-shape` is unfiltered and NEVER-gated, so it runs
# on every head, and it is a step of `Security gate` — which is ADVISORY
# (S7 exclusion, .github/required-checks.json), so this reds a context nobody
# merges on and blocks nothing. It is the same job that already pins the rest
# of this workflow's shape.
echo "case 7: the .sobelow-skips census in the header is compared, not trusted"

# census_diff <workflow-file> <baseline-file>
#   prints one line per disagreement; prints nothing when the table is true.
#   REFUSES loudly (prints a REFUSED line) when either input is unreadable or
#   the header carries no census table at all — an absent table must never read
#   as "nothing disagrees".
census_diff() {
  local wf="$1" bl="$2"
  if [ ! -r "$wf" ]; then echo "REFUSED: cannot read $wf"; return; fi
  if [ ! -r "$bl" ]; then echo "REFUSED: cannot read $bl"; return; fi

  local declared
  declared="$(sed -n 's/^#[[:space:]]*census:[[:space:]]*\(.*\)$/\1/p' "$wf")"
  if [ -z "$declared" ]; then
    echo "REFUSED: $wf declares no 'census:' table — an absent census is not a clean one"
    return
  fi

  # DERIVED, never hardcoded: total = non-blank rows; per-class = the detector
  # prefix before the first colon on each non-blank row.
  local actual
  actual="$(
    {
      awk 'NF{n++} END{printf "total=%d\n", n+0}' "$bl"
      grep -v '^[[:space:]]*$' "$bl" | sed 's/:.*//' | sort | uniq -c \
        | awk '{printf "%s=%d\n", $2, $1}'
    } | sort
  )"
  local want
  want="$(printf '%s\n' "$declared" | sed 's/[[:space:]]*$//' | sort)"

  # Both directions: a class that appeared in the file and was never declared is
  # as much a rot as a declared class that vanished.
  #
  # TEMP FILES, NOT `comm -3 <(…) <(…)`. Process substitution is a bashism that
  # scripts/posix-vacuous-green-census.sh reds on by name: under `sh` it is a
  # syntax error, and a harness that dies before its first assertion exits
  # having compared NOTHING while still looking like it ran. This file carries
  # no interpreter guard, so it must not contain one.
  local wf_want="$TMPROOT/census-want.$$" wf_have="$TMPROOT/census-have.$$"
  printf '%s\n' "$want"   > "$wf_want"
  printf '%s\n' "$actual" > "$wf_have"
  comm -3 "$wf_want" "$wf_have" \
    | sed -e 's/^\t/FILE-HAS-NOT-DECLARED: /' -e 's/^\([^ ]\)/DECLARED-NOT-IN-FILE: \1/'
  rm -f "$wf_want" "$wf_have"
}

CENSUS_BL="$REAL_ROOT/api/.sobelow-skips"

# ARM (b) — THE REAL TREE. This must be green against the baseline as it
# actually is, not a hypothetical clean one: a ratchet that reds on arrival gets
# dismissed and then guards nothing.
d="$(census_diff "$WF" "$CENSUS_BL")"
if [ -z "$d" ]; then
  ok "the header census matches api/.sobelow-skips exactly (real tree, both directions)"
else
  bad "the header census disagrees with api/.sobelow-skips:"$'\n'"$d"
fi

# The declared table must actually be a table — this is the control that proves
# the arm above is not passing on an empty comparison (an absence is never
# caught by inspection: print the key set).
n_declared="$(sed -n 's/^#[[:space:]]*census:.*/x/p' "$WF" | wc -l | tr -d ' ')"
if [ "$n_declared" -ge 2 ]; then
  ok "the census table is non-empty ($n_declared rows declared) — the arm above compared something"
else
  bad "the census table has $n_declared rows; the match above is vacuous"
fi

# ── the mutants: every assertion above must be able to FIRE ─────────────────
CENSUS_MUT="$TMPROOT/census"
mkdir -p "$CENSUS_MUT"

# M1 — the total rots (the exact historical failure: 57 -> 41 -> 35, file moved on)
sed 's/^#\([[:space:]]*\)census: total=.*/#\1census: total=999/' "$WF" > "$CENSUS_MUT/m1.yml"
d="$(census_diff "$CENSUS_MUT/m1.yml" "$CENSUS_BL")"
if has "$d" "total=999"; then
  ok "MUTANT total: a rotted row count fires, and the line names total"
else
  bad "MUTANT total: a rotted row count did NOT fire"
fi

# M2 — one class rots while the total stays right (the half that a bare row
#      count can never see, and the half that actually drifted this time).
#
#      THE CLASS IS DERIVED FROM THE TABLE, NEVER TYPED. This arm used to sed
#      for the literal `Traversal.FileModule`, and when api #19726 emptied that
#      detector out of api/.sobelow-skips the correcting PR deleted the row --
#      at which point the sed matched nothing, the mutant was byte-identical to
#      the original, and the arm could not fire. It was caught only because the
#      `no` branch reds; a mutation arm that silently matches nothing is the
#      same vacuous green this whole case exists to prevent. An enumeration is
#      a snapshot of the roster; the rule is "whatever per-class row is there".
# NO TRUNCATING READER. The first draft of this ended `| grep -vx 'total' | head -1`,
# and `head` never reads to EOF: it takes its N lines and CLOSES the pipe, so the
# upstream `sed` dies of SIGPIPE and the command substitution yields 141 under
# pipefail — no buffer overrun needed. scripts/pipefail-sigpipe-scan.sh rates a
# head reader HIGH unless the producer is provably bounded, and this one is not:
# the census table's length is whatever security.yml declares. That one line took
# the high-confidence ratchet from its 89 baseline to 90 and reddened main.
# The fix is the scanner's own preference 1, no pipe to truncate: `grep -v` reads
# to EOF, and the shell takes the first line with a parameter expansion.
mut_class_list="$(sed -n 's/^#[[:space:]]*census:[[:space:]]*\([A-Za-z][A-Za-z0-9._]*\)=.*/\1/p' "$WF" \
  | grep -vx 'total' || true)"
mut_class="${mut_class_list%%$'\n'*}"
if [ -z "$mut_class" ]; then
  bad "MUTANT per-class: the table declares no per-class row to mutate — nothing to prove"
else
  sed "s/^#\([[:space:]]*\)census: ${mut_class}=.*/#\1census: ${mut_class}=18/" "$WF" > "$CENSUS_MUT/m2.yml"
  # PLANT CHECK: the mutation must actually have changed the file. Without it a
  # sed that matches nothing yields a mutant equal to the original and the arm
  # below would be asserting against an unmutated table.
  if cmp -s "$WF" "$CENSUS_MUT/m2.yml"; then
    bad "MUTANT per-class: the plant did not change the table (class '${mut_class}' did not sed) — the arm would have proven nothing"
  else
    d="$(census_diff "$CENSUS_MUT/m2.yml" "$CENSUS_BL")"
    if has "$d" "$mut_class"; then
      ok "MUTANT per-class: a drifted class fires even with the total correct (mutated '${mut_class}', derived from the table)"
    else
      bad "MUTANT per-class: a drifted class did NOT fire (mutated '${mut_class}')"
    fi
  fi
fi

# M3 — the baseline gains a row and nobody updates the table
{ cat "$CENSUS_BL"; echo "XSS.Raw: Unsafe raw,lib/barkpark_web/nope.ex:1,DEADBEE"; } > "$CENSUS_MUT/m3-skips"
d="$(census_diff "$WF" "$CENSUS_MUT/m3-skips")"
if has "$d" "total="; then
  ok "MUTANT baseline-grew: adding a baseline row without touching the table fires"
else
  bad "MUTANT baseline-grew: adding a baseline row did NOT fire"
fi

# M4 — a WHOLE CLASS appears in the file that the table never mentions. The
#      direction a one-way check misses.
{ cat "$CENSUS_BL"; echo "SQL.Query: SQL injection,lib/barkpark/nope.ex:1,DEADBEE"; } > "$CENSUS_MUT/m4-skips"
d="$(census_diff "$WF" "$CENSUS_MUT/m4-skips")"
if has "$d" "SQL.Query"; then
  ok "MUTANT new-class: an undeclared detector class fires by name"
else
  bad "MUTANT new-class: an undeclared detector class did NOT fire"
fi

# M5 — the table is DELETED. The failure a "no disagreements" check reports as
#      clean unless it refuses on an absent table.
if grep -v '^#[[:space:]]*census:' "$WF" > "$CENSUS_MUT/m5.yml" && [ -s "$CENSUS_MUT/m5.yml" ]; then
  d="$(census_diff "$CENSUS_MUT/m5.yml" "$CENSUS_BL")"
  if has "$d" "REFUSED"; then
    ok "MUTANT table-deleted: an absent census REFUSES instead of reading clean"
  else
    bad "MUTANT table-deleted: an absent census read as clean — the hole this case exists for"
  fi
else
  bad "MUTANT table-deleted: could not plant $CENSUS_MUT/m5.yml"
fi

# M6 — the baseline file is gone. Unreadable input is CANNOT READ, not a pass.
d="$(census_diff "$WF" "$CENSUS_MUT/does-not-exist")"
if has "$d" "REFUSED"; then
  ok "MUTANT baseline-missing: an unreadable baseline REFUSES rather than greening"
else
  bad "MUTANT baseline-missing: an unreadable baseline read as clean"
fi
echo

# ── case 8: the CVE audit job's light tells the truth (task-eb4b9903a92011cd) ─
# The advisory oracle step's verdict must REACH the job's verdict: an advisory
# at or above the floor (HIGH, CRITICAL, or no severity) that is neither in the
# lock's mix.exs `ignored_advisories` nor in .github/hex-audit-baseline.txt
# reds `Dependency CVE audit` by name. The path is driven end to end, with no
# network: the real oracle (copied onto a fixture root, `mix` stubbed to replay
# a planted report) runs with the step's own arguments read from security.yml;
# its exit becomes that step's outcome in a `toJSON(steps)`-shaped
# STEP_OUTCOMES, keyed by the step's `id:` (a step without one is absent, as
# Actions renders it); and the job's own Decide step, scripts/main-red-breaker.sh,
# decides with the Decide step's own STEP_NAMES and JOB_NAME.
echo "case 8: a planted unrecorded HIGH reaches the CVE audit job's verdict"
C8="$TMPROOT/c8"
mkdir -p "$C8/bin" || fixture_failed "mkdir $C8/bin"
C8_REQ="$REAL_ROOT/.github/required-checks.json"
C8_BPM="$REAL_ROOT/scripts/bp-merge.sh"

# The mix-audit job's wiring, read structurally: <workflow> <facts.json>
c8_facts() {
  python3 - "$1" "$2" <<'PY'
import json, re, sys, yaml
wf, out = sys.argv[1], sys.argv[2]
d = yaml.safe_load(open(wf))
jobs = d.get("jobs") or {}
# The CVE audit is a STEP GROUP of the one `security-gate` job since the CI
# fold (task-71872f03e2739f61): its breaker is the Decide step channelled as
# `main-red-breaker-mix-audit`, and its gate steps are the ids that breaker's
# STEP_NAMES owns.
job = jobs.get("security-gate") or {}
steps = job.get("steps") or []
def run(s): return s.get("run") or ""
oracle = [s for s in steps if re.search(r"hex-audit-oracle\.sh\s+--baseline", run(s))]
decide = [s for s in steps if "main-red-breaker-mix-audit" in run(s)
          and "main-red-breaker.sh" in run(s)]
o = oracle[0] if len(oracle) == 1 else {}
line = next((l for l in run(o).splitlines() if "hex-audit-oracle.sh" in l), "")
on = d.get(True, d.get("on")) or {}
report = [j for j in jobs.values() if any("file-ci-failure-issue.sh" in run(s) for s in j.get("steps") or [])]
json.dump({
    "job_name": job.get("name", ""),
    "oracle_count": len(oracle),
    "oracle_id": str(o.get("id") or ""),
    "oracle_name": o.get("name", ""),
    "oracle_args": re.sub(r"^.*?hex-audit-oracle\.sh\s*", "", line).strip(),
    "ids": list(json.loads((decide[0].get("env") or {}).get("STEP_NAMES") or "{}")) if len(decide) == 1 else [],
    "step_names": ((decide[0].get("env") or {}).get("STEP_NAMES", "")) if len(decide) == 1 else "",
    "crons": [c.get("cron") for c in ((on.get("schedule") or []) if isinstance(on, dict) else [])],
    "hold_writers": [f"{k}: {s.get('name', '')}" for k, j in jobs.items() for s in j.get("steps") or []
                     if re.search(r"main-red-hold\.sh\s+(open|lift)\b", run(s))],
    "job_names": [j.get("name") for j in jobs.values() if j.get("name")],
    "report_ifs": [str(j.get("if", "")) for j in report],
}, open(out, "w"))
PY
}
c8f() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(v if isinstance(v, str) else json.dumps(v))' "$1" "$2"; }

cat >"$C8/bin/mix" <<'STUB' || fixture_failed "writing the mix stub"
#!/usr/bin/env bash
# replays a planted report per lock directory; no network, no project
case "$1" in
  deps.audit) echo "No vulnerabilities found." ;;
  hex.audit) f="$C8_REPORTS/$(basename "$PWD").txt"; if [ -f "$f" ]; then cat "$f"; else echo "No retired or security advisory packages found"; fi ;;
  *) exit 2 ;;
esac
STUB
printf '#!/usr/bin/env bash\necho "curl stubbed in case 8: no network" >&2\nexit 7\n' >"$C8/bin/curl" &&
  chmod +x "$C8/bin/mix" "$C8/bin/curl" &&
  [ -x "$C8/bin/mix" ] && [ -x "$C8/bin/curl" ] &&
  [ "$(PATH="$C8/bin:$PATH" command -v mix)" = "$C8/bin/mix" ] &&
  [ "$(PATH="$C8/bin:$PATH" command -v curl)" = "$C8/bin/curl" ] ||
  fixture_failed "the curl/mix stubs are not executable or not resolved first on PATH"

# Planted reports. The ids are invented and match no real advisory.
c8_report() {  # <file> <severity or ""> : one api advisory
  { echo "Advisories:"
    echo "  planted 0.0.1 - EEF-CVE-2099-80001${2:+ ($2)}"
    echo "    aka: CVE-2099-80001"; } >"$1"
}
mkdir -p "$C8/reports" &&
  c8_report "$C8/reports/high.txt" HIGH &&
  c8_report "$C8/reports/medium.txt" MEDIUM &&
  c8_report "$C8/reports/unknown.txt" "" || fixture_failed "the planted reports"

# run_c8 <workflow> <api report|-> <event> [mix.exs list id] [baseline record] [main jobs fixture] [main log fixture]
# Sets C8_ORC (the oracle's exit), C8_RC (the breaker's exit) and C8_OUT.
run_c8() {
  local wf="$1" rep="$2" ev="$3" exs="${4:-}" brec="${5:-}" mainjobs="${6:-}" mainlog="${7:-}" r="$C8/root"
  rm -rf "$r" "$C8/rep" &&
    mkdir -p "$r/scripts" "$r/api" "$r/cloud" "$r/.github" "$C8/rep" &&
    cp "$REAL_ROOT/scripts/hex-audit-oracle.sh" "$r/scripts/" &&
    : >"$r/api/mix.lock" && : >"$r/cloud/mix.lock" &&
    { [ "$rep" = "-" ] || cp "$rep" "$C8/rep/api.txt"; } &&
    { [ -z "$exs" ] || printf '  defp ignored_advisories do\n    [\n      "%s"\n    ]\n  end\n' "$exs" >"$r/api/mix.exs"; } &&
    { cat "$REAL_ROOT/.github/hex-audit-baseline.txt" && { [ -z "$brec" ] || echo "$brec"; }; } >"$r/.github/hex-audit-baseline.txt" ||
    fixture_failed "the case 8 oracle root"
  c8_facts "$wf" "$C8/facts.json"
  local args; args="$(c8f "$C8/facts.json" oracle_args)"
  # shellcheck disable=SC2086  # the step's own argument words, as the runner splits them
  C8_ORC=0
  ( cd "$r" && C8_REPORTS="$C8/rep" PATH="$C8/bin:$PATH" bash scripts/hex-audit-oracle.sh $args ) >"$C8/oracle.out" 2>&1 || C8_ORC=$?
  local outcomes
  outcomes="$(python3 - "$C8/facts.json" "$C8_ORC" <<'PY'
import json, sys
f = json.load(open(sys.argv[1])); rc = int(sys.argv[2])
o = {i: {"outcome": "success", "conclusion": "success", "outputs": {}} for i in f["ids"]}
if f["oracle_id"]:
    o[f["oracle_id"]] = {"outcome": "failure" if rc else "success", "conclusion": "success", "outputs": {}}
print(json.dumps(o))
PY
)"
  C8_RC=0
  C8_OUT="$( (unset GITHUB_EVENT_PATH MAIN_RED_BREAKER_FIXTURE MAIN_RED_BREAKER_RUNS_FIXTURE MAIN_RED_BREAKER_LOG_FIXTURE
    export PATH="$C8/bin:$PATH" STEP_OUTCOMES="$outcomes" STEP_NAMES="$(c8f "$C8/facts.json" step_names)" \
      JOB_NAME="$(c8f "$C8/facts.json" job_name)" WORKFLOW_FILE=security.yml GITHUB_EVENT_NAME="$ev" \
      GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$C8/summary.md"
    [ -z "$mainjobs" ] || export MAIN_RED_BREAKER_FIXTURE="$mainjobs"
    [ -z "$mainlog" ] || export MAIN_RED_BREAKER_LOG_FIXTURE="$mainlog"
    bash "$REAL_ROOT/scripts/main-red-breaker.sh" 2>&1) )" || C8_RC=$?
}

c8_facts "$WF" "$C8/real.json"
C8_JOB="$(c8f "$C8/real.json" job_name)"
C8_STEP="$(c8f "$C8/real.json" oracle_name)"
if [ "$(c8f "$C8/real.json" oracle_count)" = 1 ] && [ -n "$C8_STEP" ]; then
  ok "the CVE job has exactly one ratchet oracle step: '$C8_STEP'"
else
  bad "the CVE job has $(c8f "$C8/real.json" oracle_count) steps running hex-audit-oracle.sh --baseline, wanted 1"
fi

# 8a — THE RED. A planted unrecorded HIGH, on a push to main.
c8_names_step() { has "$C8_OUT" "MAIN-FAILED-STEP in '$C8_JOB': $C8_STEP"; }
run_c8 "$WF" "$C8/reports/high.txt" push
if [ "$C8_ORC" = 1 ] && [ "$C8_RC" = 1 ] && c8_names_step; then
  ok "8a: an unrecorded HIGH reds '$C8_JOB' by name on a push (oracle exit 1, Decide exit 1, step named)"
else
  bad "8a: an unrecorded HIGH did not red '$C8_JOB' by name (oracle exit $C8_ORC, Decide exit $C8_RC): ${C8_OUT##*$'\n'}"
fi
# 8b — the same HIGH on a lock pull request, main green on that step: this PR's own.
# Main's green is proven the way the breaker requires: its jobs listing has the
# step, and its Decide line says no gate step failed (a continue-on-error step
# reads 'success' in the jobs API whatever it did).
printf '{"jobs":[{"name":"%s","conclusion":"success","steps":[{"name":"%s","conclusion":"success"}]}]}' \
  "$C8_JOB" "$C8_STEP" >"$C8/main-green.json"
printf "2026-11-21T04:45:00.0000000Z main-red-breaker: no gate step failed in '%s' — nothing to decide\n" "$C8_JOB" >"$C8/main-green.log"
run_c8 "$WF" "$C8/reports/high.txt" pull_request "" "" "$C8/main-green.json" "$C8/main-green.log"
if [ "$C8_ORC" = 1 ] && [ "$C8_RC" = 1 ] && has "$C8_OUT" "the red is this PR's own" && has "$C8_OUT" "$C8_STEP"; then
  ok "8b: on a lock PR with main green on the step, the HIGH is the PR's own red (Decide exit 1)"
else
  bad "8b: on a lock PR with main green on the step, Decide exit $C8_RC (oracle $C8_ORC), wanted 1 and 'the red is this PR's own': ${C8_OUT##*$'\n'}"
fi
# 8c/8d — the controls: the same HIGH excepted in mix.exs, or recorded in the baseline.
run_c8 "$WF" "$C8/reports/high.txt" push "EEF-CVE-2099-80001"
if [ "$C8_ORC" = 0 ] && [ "$C8_RC" = 0 ]; then
  ok "8c: CONTROL — the same HIGH in api/mix.exs ignored_advisories leaves the job green"
else
  bad "8c: the HIGH excepted in mix.exs still reds (oracle exit $C8_ORC, Decide exit $C8_RC)"
fi
run_c8 "$WF" "$C8/reports/high.txt" push "" "api:EEF-CVE-2099-80001 planted 0.0.1 HIGH"
if [ "$C8_ORC" = 0 ] && [ "$C8_RC" = 0 ]; then
  ok "8d: CONTROL — the same HIGH recorded in the baseline leaves the job green"
else
  bad "8d: the HIGH recorded in the baseline still reds (oracle exit $C8_ORC, Decide exit $C8_RC)"
fi
# 8e/8f — the floor: MEDIUM prints and does not red; no severity counts as HIGH.
run_c8 "$WF" "$C8/reports/medium.txt" push
if [ "$C8_ORC" = 0 ] && [ "$C8_RC" = 0 ] && has "$(cat "$C8/oracle.out")" "EEF-CVE-2099-80001"; then
  ok "8e: FLOOR — an unrecorded MEDIUM is printed and leaves the job green"
else
  bad "8e: an unrecorded MEDIUM: oracle exit $C8_ORC, Decide exit $C8_RC, wanted 0 and 0 with the id printed"
fi
run_c8 "$WF" "$C8/reports/unknown.txt" push
if [ "$C8_ORC" = 1 ] && [ "$C8_RC" = 1 ] && c8_names_step; then
  ok "8f: FLOOR — an unrecorded advisory with no severity reds by name (never downgraded)"
else
  bad "8f: an unrecorded advisory with no severity: oracle exit $C8_ORC, Decide exit $C8_RC, wanted 1 and 1"
fi
# 8g — MUTANT: the oracle step loses its id. 8a's red must vanish, or 8a proves nothing.
python3 - "$WF" "$C8/no-id.yml" "$C8_STEP" <<'PY'
import sys
src, dst, name = sys.argv[1], sys.argv[2], sys.argv[3]
lines, out, at = open(src).read().split("\n"), [], False
for l in lines:
    if l.strip() == f"- name: {name}":
        at = True
    elif at and l.strip().startswith("- name:"):
        at = False
    if at and l.strip().startswith("id:"):
        at = False
        continue
    out.append(l)
open(dst, "w").write("\n".join(out))
PY
if cmp -s "$WF" "$C8/no-id.yml"; then
  bad "8g: MUTANT no-id: the plant did not change the workflow (the oracle step carries no id)"
else
  run_c8 "$C8/no-id.yml" "$C8/reports/high.txt" push
  if [ "$C8_RC" = 0 ]; then
    ok "8g: MUTANT no-id — without the step's id the same HIGH leaves Decide at exit 0, so 8a can fire"
  else
    bad "8g: MUTANT no-id — Decide still exit $C8_RC without the step's id; 8a is not testing the id"
  fi
fi
# 8h — the daily run: a new advisory reds main within a day, with no diff.
if has "$(c8f "$C8/real.json" crons)" '"41 4 \* \* \*"'; then
  ok "8h: security.yml runs daily on a schedule (cron 41 4 * * *)"
else
  bad "8h: security.yml has no daily schedule (crons: $(c8f "$C8/real.json" crons))"
fi

# 8i-8l — WHY A RED HERE STOPS NO OTHER PR'S MERGE. The job's light is its own;
# these four facts keep a red security run from holding anyone else's merge.
# Each takes its files as arguments, so a planted copy proves it can fire.
c8_row_a() {  # <workflow>: no step opens or lifts a main-red hold from a CI run
  c8_facts "$1" "$C8/row.json"; local w; w="$(c8f "$C8/row.json" hold_writers)"
  [ "$w" = "[]" ] || { echo "a step runs main-red-hold.sh open/lift: $w"; return 1; }
}
c8_row_b() {  # <required-checks.json> <workflow>: Security gate and the CVE job are excluded, never required
  c8_facts "$2" "$C8/row.json"
  python3 - "$1" "$(c8f "$C8/row.json" job_name)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); job = sys.argv[2]
excl = [e.get("context", "") for e in d.get("exclusions") or []]
req = [c.get("context", "") for c in ((d.get("protection") or {}).get("required_status_checks") or {}).get("checks") or []]
ours = lambda c: c == "Security gate" or c == job or c.startswith(job + " (") or c.startswith("Dependency CVE audit (")
bad = [c for c in req if ours(c)]
if "Security gate" not in excl: bad.append("'Security gate' missing from exclusions")
if not any(c == job or c.startswith(job + " (") for c in excl): bad.append(f"'{job}' missing from exclusions")
if bad: print("; ".join(bad)); sys.exit(1)
PY
}
c8_row_c() {  # <bp-merge.sh> <workflow>: the merge helper names no security.yml check
  c8_facts "$2" "$C8/row.json"
  local n hit=""
  while IFS= read -r n; do
    [ -n "$n" ] && grep -qF -- "$n" "$1" && hit="$hit'$n' "
  done <<<"$(python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["job_names"]))' "$C8/row.json")"
  [ -z "$hit" ] || { echo "bp-merge.sh names $hit"; return 1; }
}
c8_row_d() {  # <workflow>: the report job still fires on a scheduled red on main
  c8_facts "$1" "$C8/row.json"
  python3 - "$C8/row.json" <<'PY'
import json, re, sys
ifs = json.load(open(sys.argv[1]))["report_ifs"]
if len(ifs) != 1: print(f"{len(ifs)} jobs call file-ci-failure-issue.sh, wanted 1"); sys.exit(1)
c = ifs[0]
if "github.ref == 'refs/heads/main'" not in c: print("its if: no longer matches main"); sys.exit(1)
if re.search(r"github\.event_name\s*[!=]=", c): print("its if: is narrowed by event: " + " ".join(c.split())); sys.exit(1)
PY
}
c8_row() {  # <label> <want: pass|fire> <function> <args…>
  local label="$1" want="$2" f="$3" why rc=0; shift 3
  why="$("$f" "$@" 2>&1)" || rc=$?
  if [ "$want" = pass ] && [ "$rc" = 0 ]; then ok "$label"
  elif [ "$want" = fire ] && [ "$rc" != 0 ]; then ok "$label (fired: $why)"
  else bad "$label (exit $rc${why:+: $why})"; fi
}
c8_row "8i: no step in security.yml opens or lifts a main-red hold" pass c8_row_a "$WF"
c8_row "8j: Security gate and the CVE job are excluded and not required" pass c8_row_b "$C8_REQ" "$WF"
c8_row "8k: scripts/bp-merge.sh names no security.yml check" pass c8_row_c "$C8_BPM" "$WF"
c8_row "8l: the report job's if: still covers a scheduled red on main" pass c8_row_d "$WF"
# Their mutants, on copies. A plant that fails is a red, never a "fired" row:
# a missing copy would make the row's reader fail, and that reads as fired.
if python3 - "$WF" "$C8/hold.yml" <<'PY'
import sys
s = open(sys.argv[1]).read()
o = "      - name: Decide (main-red breaker — inherited reds are neutral, own reds fail)\n"
assert o in s, "no Decide step to plant before"
open(sys.argv[2], "w").write(s.replace(o, "      - name: planted hold\n        run: bash scripts/main-red-hold.sh open --tree api\n\n" + o, 1))
PY
then
  c8_row "8i MUTANT: a planted 'main-red-hold.sh open' step" fire c8_row_a "$C8/hold.yml"
else
  bad "8i MUTANT: the hold step could not be planted"
fi
if python3 - "$C8_REQ" "$C8/req.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["protection"]["required_status_checks"]["checks"].append({"context": "Security gate", "app_id": 15368})
json.dump(d, open(sys.argv[2], "w"))
PY
then
  c8_row "8j MUTANT: Security gate moved into the required set" fire c8_row_b "$C8/req.json" "$WF"
else
  bad "8j MUTANT: the required-set copy could not be planted"
fi
if { cat "$C8_BPM" && echo "CVE_CHECK_NAME=\"$C8_JOB\""; } >"$C8/bp-merge.sh"; then
  c8_row "8k MUTANT: bp-merge.sh names the CVE job" fire c8_row_c "$C8/bp-merge.sh" "$WF"
else
  bad "8k MUTANT: the bp-merge.sh copy could not be planted"
fi
if sed "s/      failure()\$/      failure() \&\& github.event_name == 'push'/" "$WF" >"$C8/narrow.yml"; then
  cmp_rc=0; cmp -s "$WF" "$C8/narrow.yml" || cmp_rc=$?
  if [ "$cmp_rc" -eq 0 ]; then
    bad "8l MUTANT: the plant did not change the report job's if:"
  elif [ "$cmp_rc" -eq 1 ]; then
    c8_row "8l MUTANT: the report job's if: narrowed to push" fire c8_row_d "$C8/narrow.yml"
  else
    bad "8l MUTANT: cmp failed with rc=$cmp_rc comparing $WF and $C8/narrow.yml"
  fi
else
  bad "8l MUTANT: could not plant $C8/narrow.yml"
fi
echo

echo "----"
harness_finish "security-gate-shape.test.sh"
