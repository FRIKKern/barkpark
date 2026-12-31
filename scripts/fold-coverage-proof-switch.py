#!/usr/bin/env python3
"""fold-coverage-proof-switch.py ELIXIR_YML — PR S's arm of the fold coverage proof.

PR S makes elixir.yml's Test shards (`mix-test`) wait for the path-escape
ratchet, behind the repository variable ELIXIR_WAITS_FOR_RATCHET. This proves,
for BOTH settings and every value the variable can hold:

  * the switch step is path-escape's first step, the variable is read there
    and nowhere else, and only the literal `false` defers (the step's own bash
    is executed for each value);
  * every ratchet step runs EXACTLY ONCE across `path-escape` and its twin
    `path-escape-beside` (each step's `if:` is evaluated, GitHub's rules);
  * the shards are never skipped by a red ratchet, only by the dispatcher;
  * `Elixir gate` is `if: always()`, so it never skips and never stays pending,
    and its real Decide step (extracted and executed) is green exactly when
    the ratchet that did the work is green, and red otherwise;
  * elixir.yml triggers on pull_request and push only, so schedule and
    workflow_dispatch never start it: there is no third event to judge.

Prints the truth table. Exit 1 on any FAIL, 2 when the file cannot be read.
"""
import os, re, subprocess, sys, tempfile

try:
    import yaml
except Exception as exc:  # pragma: no cover
    print("HARNESS-UNAVAILABLE: python3 cannot import yaml (%s)" % exc, file=sys.stderr)
    sys.exit(2)

VAR = "vars.ELIXIR_WAITS_FOR_RATCHET"
TWIN = "path-escape-beside"
GUARD = "steps.switch.outputs.deferred != 'true'"
VALUES = [None, "", "true", "false", "FALSE", "False", "no"]   # None = unset
fails = []


def fail(m):
    fails.append(m)
    print("FAIL switch: " + m)


# ── a small evaluator for the `if:` forms GitHub Actions accepts ──────────────
TOK = re.compile(r"\s*(\$\{\{|\}\}|&&|\|\||==|!=|!|\(|\)|'(?:[^']|'')*'|[A-Za-z_][A-Za-z0-9_.-]*)")
STATUS = {"always", "success", "failure", "cancelled"}


def tokens(expr):
    out, i = [], 0
    expr = expr.strip()
    while i < len(expr):
        m = TOK.match(expr, i)
        if not m:
            raise ValueError("cannot tokenise %r at %d" % (expr, i))
        if m.group(1) not in ("${{", "}}"):
            out.append(m.group(1))
        i = m.end()
    return out


def evaluate(expr, ctx, status):
    """expr: an `if:` value. ctx: dotted name -> value. status: dict of the
    four status functions. Returns a bool, applying GitHub's implicit
    `success() &&` when the expression names no status function."""
    if expr is None or str(expr).strip() == "":
        return status["success"]
    toks = tokens(str(expr))
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def truthy(v):
        return v not in (None, "", False, 0)

    def primary():
        t = take()
        if t == "!":
            return not truthy(primary())
        if t == "(":
            v = disj()
            assert take() == ")"
            return v
        if t.startswith("'"):
            return t[1:-1].replace("''", "'")
        if peek() == "(":
            take(); assert take() == ")"
            if t not in STATUS:
                raise ValueError("unknown function %s()" % t)
            return status[t]
        if t not in ctx:
            raise ValueError("unknown context %s in %r" % (t, expr))
        return ctx[t]

    def cmp_():
        a = primary()
        while peek() in ("==", "!="):
            op = take(); b = primary()
            eq = str(a if a is not None else "").lower() == str(b if b is not None else "").lower()
            a = eq if op == "==" else not eq
        return a

    def conj():
        a = cmp_()
        while peek() == "&&":
            take(); b = cmp_(); a = truthy(a) and truthy(b)
        return a

    def disj():
        a = conj()
        while peek() == "||":
            take(); b = conj(); a = truthy(a) or truthy(b)
        return a

    v = disj()
    if pos[0] != len(toks):
        raise ValueError("trailing tokens in %r" % expr)
    named = any(t in STATUS for t in toks)
    return truthy(v) if named else (status["success"] and truthy(v))


def run_switch(step, value):
    """Execute the switch step's own bash with the variable set to value."""
    with tempfile.NamedTemporaryFile("r+", delete=False) as f:
        out = f.name
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "GITHUB_OUTPUT": out}
    if value is not None:
        env["WAITS_FOR_RATCHET"] = value
    r = subprocess.run(["bash", "--noprofile", "--norc", "-e", "-c", step.get("run", "")],
                       env=env, capture_output=True, text=True)
    vals = dict(l.split("=", 1) for l in open(out).read().splitlines() if "=" in l)
    os.unlink(out)
    if r.returncode != 0:
        fail("the switch step exits %d for %r: %s" % (r.returncode, value, r.stderr.strip()))
    return vals.get("deferred")


def walk(o):
    if isinstance(o, dict):
        for v in o.values(): yield from walk(v)
    elif isinstance(o, list):
        for v in o: yield from walk(v)
    elif isinstance(o, str):
        yield o


def steps_that_run(steps, deferred, event):
    """Names of the steps that execute, all executed steps green."""
    ran, outcome = [], {}
    st = {"always": True, "success": True, "failure": False, "cancelled": False}
    for i, s in enumerate(steps):
        ctx = {"steps.switch.outputs.deferred": deferred,
               "steps.setup.outcome": outcome.get("setup", ""),
               "steps.harness-scope.outputs.decision": "run" if outcome.get("harness-scope") == "success" else "",
               "steps.ack-ex-scope.outputs.decision": "run" if outcome.get("ack-ex-scope") == "success" else "",
               "github.event_name": event}
        try:
            go = evaluate(s.get("if"), ctx, st)
        except ValueError as e:
            fail("step %d (%s): %s" % (i, s.get("name"), e)); go = False
        if s.get("id"):
            outcome[s["id"]] = "success" if go else "skipped"
        if go:
            ran.append(i)
    return ran


def gate_verdict(decide_run, env):
    cells = tempfile.mkdtemp()
    for p in (1, 2, 3, 4):
        os.makedirs(os.path.join(cells, "mix-test-cell-p%d" % p))
        open(os.path.join(cells, "mix-test-cell-p%d" % p, "cell.txt"), "w").write(
            "partition=%d\nof=4\nverdict=MEASURED-CLEAN\n" % p)
    full = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "MIX_TEST_CELLS": cells}
    full.update(env)
    r = subprocess.run(["bash", "--noprofile", "--norc", "-c", decide_run], env=full,
                       capture_output=True, text=True)
    text = r.stdout + r.stderr
    if r.returncode == 0 and "Elixir gate: every upstream job either succeeded" in text:
        return "green"
    if r.returncode == 1 and "::error" in text:
        return "red"
    return "CRASH rc=%d" % r.returncode


def main(path):
    try:
        wf = yaml.safe_load(open(path))
        jobs = wf["jobs"]
    except Exception as e:
        print("HARNESS-UNAVAILABLE: cannot read %s (%s)" % (path, e), file=sys.stderr)
        sys.exit(2)
    on = wf.get(True, wf.get("on")) or {}
    if set(on) != {"pull_request", "push"}:
        fail("elixir.yml triggers %s; the table below covers pull_request and push only" % sorted(on))
    pe, tw, mt, gate = (jobs.get(k) or {} for k in ("path-escape", TWIN, "mix-test", "elixir-gate"))
    if pe.get("if") or pe.get("needs"):
        fail("path-escape gained an if: or needs: (charter D26)")
    psteps, tsteps = pe.get("steps") or [], tw.get("steps") or []
    if not psteps or psteps[0].get("id") != "switch" or VAR not in str((psteps[0].get("env") or {})):
        fail("path-escape's first step is not the switch reading %s" % VAR)
        return
    reads = sum(v.count(VAR) for v in walk(wf))
    if reads != 1:
        fail("%s is read %d times; it must be read once, by the switch step" % (VAR, reads))
    if not tsteps or tsteps[1:] != psteps[1:]:
        fail("the twin's steps after its switch step differ from path-escape's")
    if tw.get("if") != "${{ !cancelled() && needs.path-escape.outputs.deferred == 'true' }}" \
            or tw.get("needs") != ["path-escape"]:
        fail("the twin's if:/needs: changed: %r / %r" % (tw.get("if"), tw.get("needs")))
    if gate.get("if") != "always()":
        fail("Elixir gate is not if: always(); it could skip or stay pending")
    if not {"path-escape", TWIN} <= set(gate.get("needs") or []) or "path-escape" not in (mt.get("needs") or []):
        fail("the gate must need path-escape and the twin, and the shards must need path-escape")
    work = [i for i, s in enumerate(psteps) if i > 0 and s.get("id") != "verdict"]
    decide = next((s for s in gate.get("steps") or [] if "run" in s), {}).get("run", "")

    print("switch: %-8s %-12s %-5s | %-21s | %-8s | %-13s | %s" % (
        "value", "event", "test", "jobs that run", "deferred", "gate (green)", "gate (ratchet red)"))
    rows = 0
    for value in VALUES:
        d = run_switch(psteps[0], value)
        want_d = "true" if value == "false" else "false"
        if d != want_d:
            fail("value %r: deferred=%r, want %r" % (value, d, want_d))
        for event in ("push", "pull_request"):
            for test in ("true", "false", ""):
                rows += 1
                ran_p = steps_that_run(psteps, d, event)
                ok_st = {"always": True, "success": True, "failure": False, "cancelled": False}
                bad_st = {"always": True, "success": False, "failure": True, "cancelled": False}
                twin_runs = {}
                for pr, st in (("success", ok_st), ("failure", bad_st)):
                    ctx = {"needs.path-escape.outputs.deferred": d, "needs.path-escape.result": pr}
                    twin_runs[pr] = evaluate(tw.get("if"), ctx, st)
                    if twin_runs[pr] != (d == "true"):
                        fail("value %r: path-escape %s -> twin runs=%s" % (value, pr, twin_runs[pr]))
                    sctx = {"needs.changes.outputs.test": test, "needs.path-escape.result": pr}
                    if evaluate(mt.get("if"), sctx, st) != (test == "true"):
                        fail("value %r test=%r: path-escape %s -> the shards %s" % (
                            value, test, pr, "run" if test != "true" else "are SKIPPED"))
                ran_t = steps_that_run(tsteps, "false", event) if twin_runs["success"] else []
                for i in work:
                    n = (i in ran_p) + (i in ran_t)
                    if n != 1:
                        fail("value %r %s: ratchet step %d (%s) runs %d times" % (
                            value, event, i, psteps[i].get("name"), n))
                if d == "true" and ran_p != [0] + [i for i, s in enumerate(psteps) if s.get("id") == "verdict"]:
                    fail("value %r: the deferring path-escape runs steps %s beyond its switch" % (value, ran_p))
                # test='' is the dispatcher failing: its outputs are empty
                # and every path-gated job skips behind it.
                live = "skipped" if test == "" else "success"
                base = {"R_CHANGES": "failure" if test == "" else "success",
                        "R_TEST": "success" if test == "true" else "skipped",
                        "R_PROD": live, "R_PERF": live, "R_FORMAT": live,
                        "O_COMPILE": "" if test == "" else "true", "O_TEST": test, "O_DEFERRED": d or ""}
                res = {}
                for case in ("green", "red", "twin-wrong"):
                    env = dict(base, R_ESCAPE="success",
                               R_ESCAPE_TWIN="success" if twin_runs["success"] else "skipped")
                    if case == "red":
                        env["R_ESCAPE_TWIN" if d == "true" else "R_ESCAPE"] = "failure"
                    if case == "twin-wrong":  # deferred but skipped, or ran undeferred
                        env["R_ESCAPE_TWIN"] = "skipped" if d == "true" else "success"
                    res[case] = gate_verdict(decide, env)
                if res["twin-wrong"] != "red":
                    fail("value %r %s test=%s: a %s twin is not red (%s)" % (
                        value, event, test, "skipped deferred" if d == "true" else "undeferred",
                        res["twin-wrong"]))
                for bogus in ("", "maybe"):
                    v = gate_verdict(decide, dict(base, R_ESCAPE="success", R_ESCAPE_TWIN="skipped",
                                                  O_DEFERRED=bogus))
                    if v != "red":
                        fail("switch value %r reached the gate and it said %s, not red" % (bogus, v))
                if test == "" and res["green"] != "red":
                    fail("value %r %s: a failed dispatcher (test='') must red the gate, got %s" % (value, event, res["green"]))
                if test != "" and res["green"] != "green":
                    fail("value %r %s test=%s: all green but the gate says %s" % (value, event, test, res["green"]))
                if res["red"] != "red":
                    fail("value %r %s test=%s: the ratchet is red but the gate says %s" % (value, event, test, res["red"]))
                jobs_run = "path-escape" + ("+twin" if twin_runs["success"] else "") + ("+shards" if test == "true" else "")
                print("switch: %-8s %-12s %-5s | %-21s | %-8s | %-13s | %s" % (
                    "unset" if value is None else repr(value), event, repr(test), jobs_run, d,
                    res["green"], res["red"]))
    print("switch: %d rows; %d ratchet steps each run once per row; gate if: always() (never skipped, never pending)"
          % (rows, len(work)))
    if rows < 42 or len(work) < 30:
        fail("judged %d rows over %d ratchet steps: a proof over too little (Z8)" % (rows, len(work)))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: fold-coverage-proof-switch.py ELIXIR_YML", file=sys.stderr)
        sys.exit(2)
    main(sys.argv[1])
    print("fold-coverage-proof-switch: %s" % ("RED" if fails else "GREEN"))
    sys.exit(1 if fails else 0)
