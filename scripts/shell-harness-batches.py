#!/usr/bin/env python3
"""shell-harness-batches.py — group the shell-harness legs into a few balanced
batches, and prove every leg is in exactly one of them.

WHY. A full-roster run (every push to main) fanned out one hosted job per leg:
56 jobs of ~20 s each behind `max-parallel: 2`. Measured on main run
48961645015 (2026-12-12): each leg waited a median of 77-96 s for a hosted runner
after a slot freed, so the run took ~2.5 h for ~33 min of leg time. Running the
legs one after another inside a handful of jobs pays that queue wait once per
batch instead of once per leg, with the same legs and the same cap.

THE FILE IS STATIC AND CHECKED IN: .github/shell-harness-batches.json. Each
batch is a fixed list of leg slugs, so which runner ran which leg is readable
from the file, not decided at run time. The grouping is longest-processing-time
first over the MEASURED per-leg seconds in the same file: legs sorted by
seconds (descending, slug as the tie-break), each one placed in the batch with
the smallest running total. Deterministic, so `--check` can regenerate and
compare byte for byte. A leg's seconds are its `harness arms` step, not the
whole job: the batch pays setup and checkout once.

Legs that need a non-default job setup are kept together: the two that need
actions/setup-node in one batch (so only that batch's other legs see the node
version a leg asked for instead of the image's), and the six that need a full
clone (fetch-depth 0) in one batch, so only one batch pays the full clone.
Measured 2026-12-12 the full-clone group is 305 s of work against a largest
single leg of 294 s; if it ever outgrows the other batches by much, split it.

USAGE
  python3 scripts/shell-harness-batches.py --write        regenerate the file
  python3 scripts/shell-harness-batches.py --check        exit 1 unless the
      committed file covers every leg exactly once AND equals a regeneration
  python3 scripts/shell-harness-batches.py --measure jobs-*.json [--write]
      take per-leg seconds (median `harness arms` step) from GitHub REST
      `actions/runs/<id>/jobs` dumps, matched by check-run name

EXIT CODES
  0  ok
  1  --check found a coverage gap, a doubled leg, an unknown leg, or drift
  2  CANNOT MEASURE: a file is missing or unparseable
"""
import json
import os
import statistics
import sys
from datetime import datetime

LEGS = os.environ.get("SHELL_HARNESS_LEGS", ".github/shell-harness-legs.json")
BATCHES = os.environ.get("SHELL_HARNESS_BATCHES", ".github/shell-harness-batches.json")
N_BATCHES = 6
NAME_FMT = "shell-harness batch %d of %d"
SELECTED_NAME = "shell-harness selected legs"
# A leg with no measurement yet (a new leg) is planned at this many seconds
# until the next --measure. It is never a reason to drop the leg.
DEFAULT_SECONDS = 60


def die(msg, code=2):
    sys.stderr.write("shell-harness-batches: %s\n" % msg)
    raise SystemExit(code)


def load_json(path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except Exception as exc:  # noqa: BLE001 - any failure is CANNOT MEASURE
        die("cannot read %s: %s" % (path, exc))


def load_legs():
    legs = load_json(LEGS)
    if not isinstance(legs, list) or not legs:
        die("%s must be a non-empty list" % LEGS)
    return legs


def coverage_errors(legs, doc):
    """Every leg exactly once, nothing else. Returns a list of sentences."""
    errs = []
    slugs = [l["slug"] for l in legs]
    batches = doc.get("batches") if isinstance(doc, dict) else None
    if not isinstance(batches, list) or not batches:
        return ["the batches file carries no batches"]
    seen = {}
    for b in batches:
        if not b.get("legs"):
            errs.append("batch %r carries ZERO legs (a green over nothing)" % b.get("name"))
        for s in b.get("legs") or []:
            seen.setdefault(s, []).append(b.get("name"))
    for s in slugs:
        if s not in seen:
            errs.append("leg %r is in no batch (it would never run on main)" % s)
        elif len(seen[s]) > 1:
            errs.append("leg %r is in %d batches: %s" % (s, len(seen[s]), ", ".join(seen[s])))
    for s in seen:
        if s not in slugs:
            errs.append("batch leg %r is not a leg in %s" % (s, LEGS))
    names = [b.get("name") for b in batches]
    if len(set(names)) != len(names):
        errs.append("duplicate batch name")
    if not 6 <= len(batches) <= 8:
        errs.append("%d batches; the design is 6-8" % len(batches))
    return errs


def plan(legs, seconds, source):
    by_slug = {l["slug"]: l for l in legs}
    secs = {s: int(seconds.get(s, DEFAULT_SECONDS)) for s in by_slug}
    # Items: legs that need a non-default job setup travel together — the
    # node legs (one setup-node) and the full-clone legs (one fetch-depth 0
    # checkout) — and every other leg alone.
    groups = {}
    for s, l in sorted(by_slug.items()):
        key = (l.get("node") or "", int(l.get("fetch_depth", 1)) == 0)
        groups.setdefault(key, []).append(s)
    items = [v for k, v in groups.items() if k != ("", False)]
    items += [[s] for s in groups.get(("", False), [])]
    items.sort(key=lambda it: (-sum(secs[s] for s in it), it[0]))
    bins = [[] for _ in range(N_BATCHES)]
    totals = [0] * N_BATCHES
    for it in items:
        i = min(range(N_BATCHES), key=lambda k: (totals[k], k))
        bins[i] += it
        totals[i] += sum(secs[s] for s in it)
    order = sorted(range(N_BATCHES), key=lambda k: (-totals[k], k))
    roster = [l["slug"] for l in legs]
    batches = []
    for n, k in enumerate(order, 1):
        batches.append({
            "name": NAME_FMT % (n, N_BATCHES),
            "est_seconds": totals[k],
            # Roster order inside a batch, so a batch log reads like the legs file.
            "legs": [s for s in roster if s in bins[k]],
        })
    return {
        "_readme": [
            "GENERATED by scripts/shell-harness-batches.py --write. Never hand-edit: "
            "--check (run by scripts/shell-harness-batches.test.sh in the "
            "dispatch-selftest leg) regenerates this file and reds on any difference.",
            "Every leg in .github/shell-harness-legs.json is in exactly one batch. "
            "A full-roster run (push to main, workflow_dispatch, or a PR that "
            "selects enough legs) runs these batches, each leg one after another "
            "in one hosted job; a one-leg PR runs the leg under its own name.",
            "leg_seconds are each leg's measured work (median `harness arms` step over "
            "the source runs); est_seconds is their sum, before the one setup + "
            "checkout a batch job pays. A leg without a measurement is planned at "
            "%d s." % DEFAULT_SECONDS,
        ],
        "source": source,
        "selected_name": SELECTED_NAME,
        "check_run_names": [b["name"] for b in batches] + [SELECTED_NAME],
        "batches": batches,
        "leg_seconds": dict(sorted(secs.items())),
    }


def measure(paths, legs):
    name_to_slug = {l["name"]: l["slug"] for l in legs}
    runs, samples = [], {}
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    for p in paths:
        d = load_json(p)
        n = 0
        for j in d.get("jobs", []):
            s = name_to_slug.get(j.get("name"))
            if not s or j.get("status") != "completed" or j.get("conclusion") != "success":
                continue
            # The leg's WORK is its `harness arms` step: inside a batch the
            # legs share one job's setup and checkout, so a whole-job duration
            # (median 15 s of it is setup) would overweight the short legs.
            # A job with no such step counts whole.
            step = [x for x in j.get("steps") or []
                    if x.get("name") == "harness arms" and x.get("started_at") and x.get("completed_at")]
            a, b = (step[0]["started_at"], step[0]["completed_at"]) if step else (j["started_at"], j["completed_at"])
            dur = (datetime.strptime(b, fmt) - datetime.strptime(a, fmt)).total_seconds()
            samples.setdefault(s, []).append(dur)
            n += 1
        if n:
            runs.append(d["jobs"][0]["run_id"])
    secs = {s: int(round(statistics.median(v))) for s, v in samples.items()}
    return secs, sorted(set(runs))


def render(doc):
    return json.dumps(doc, indent=2) + "\n"


def main(argv):
    args = argv[1:]
    legs = load_legs()
    if args[:1] == ["--measure"]:
        paths = [a for a in args[1:] if a != "--write"]
        if not paths:
            die("--measure needs at least one jobs dump")
        secs, runs = measure(paths, legs)
        source = {"method": "median duration of the successful job's `harness arms` step "
                            "(GitHub REST actions/runs/<id>/jobs); setup and checkout are "
                            "paid once per batch and are not in these numbers",
                  "runs": runs}
        doc = plan(legs, secs, source)
        unmeasured = sorted(set(l["slug"] for l in legs) - set(secs))
        sys.stderr.write("measured %d of %d legs from %d run(s); unmeasured: %s\n"
                         % (len(secs), len(legs), len(runs), " ".join(unmeasured) or "none"))
        if "--write" in args:
            open(BATCHES, "w").write(render(doc))
        else:
            sys.stdout.write(render(doc))
        return 0
    if args == ["--write"] or args == ["--check"]:
        current = load_json(BATCHES) if os.path.exists(BATCHES) else None
        if args == ["--check"]:
            if current is None:
                die("%s is missing" % BATCHES, 1)
            errs = coverage_errors(legs, current)
            if errs:
                for e in errs:
                    sys.stderr.write("FAIL: %s\n" % e)
                return 1
        seconds = (current or {}).get("leg_seconds") or {}
        source = (current or {}).get("source") or {"method": "default", "runs": []}
        doc = plan(legs, seconds, source)
        if args == ["--write"]:
            open(BATCHES, "w").write(render(doc))
            return 0
        if render(doc) != open(BATCHES).read():
            sys.stderr.write("FAIL: %s is not what --write produces from the current legs "
                             "file; run `python3 scripts/shell-harness-batches.py --write`\n"
                             % BATCHES)
            return 1
        total = sum(len(b["legs"]) for b in current["batches"])
        print("ok - %d legs in %d batches, each exactly once; file matches a regeneration"
              % (total, len(current["batches"])))
        return 0
    die("usage: --write | --check | --measure <jobs.json>... [--write]")


if __name__ == "__main__":
    sys.exit(main(sys.argv))
