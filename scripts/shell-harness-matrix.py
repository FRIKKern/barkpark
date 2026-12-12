#!/usr/bin/env python3
"""shell-harness-matrix.py — turn the dispatcher's per-slug true/false verdicts
into the matrix the `harness` job fans out over.

WHY THIS EXISTS. shell-harnesses.yml used to carry 53 sibling jobs, each gated
by one uniform `if: needs.changes.outputs.<slug> == 'true'`. GitHub renders a
check run for a job it SKIPS, so every head that started this workflow rendered
54 names whether or not any harness had anything to measure — and on a head
whose diff hit a broad path all 53 BOOTED (measured 2026-09-17 on PR #18915:
0 skipped / 54 success, 15 minutes wall, more real compute than all four
required workflows combined). A matrix leg that is not in the matrix renders
NOTHING, so N selected harnesses now cost N+1 names instead of 54.

THE NAMES ARE THE CONTRACT. `harness` sets `name: ${{ matrix.leg.name }}`, and
an explicit `name:` on a matrix job is rendered VERBATIM — GitHub appends the
`(leg)` suffix only when the job has no name of its own. So every one of the 53
check-run names is byte-identical to the name its sibling job published before
the collapse. scripts/shell-harness-name-census.sh proves that against any git
ref and is wired in this workflow's own `dispatch-selftest` leg.

THE EMPTY MATRIX IS THE TRAP. A `strategy.matrix` that evaluates to an empty
list does not skip the job — it makes the whole job VANISH, and a vanished job
is indistinguishable from a workflow that never started. The `harness` job is
therefore additionally gated on `needs.changes.outputs.any == 'true'`, which
this script emits alongside the matrix, so the zero-selection case is an
explicit skip rather than a hole.

TWO JOB SHAPES, NEVER BOTH IN ONE RUN (task PENDING-shell-harness-batched).
A main run selects all 56 legs, and one hosted job per leg behind
`max-parallel: 2` took ~2.5 h, almost all of it queue wait (measured on main
run 48961645015: a median 77-96 s wait per leg for ~20 s of work). So:
  · ONE selected leg   -> the per-leg `harness` job, under the leg's own name,
                          exactly as before (most PRs).
  · TWO OR MORE legs   -> the `harness-batch` job, which runs its legs one
                          after another in one runner:
        - if their measured seconds fit in the largest static batch, ONE job
          named "shell-harness selected legs";
        - otherwise the static batches of .github/shell-harness-batches.json,
          each cut down to the selected legs, empty ones dropped (a full
          roster is every batch, whole).
The two shapes are exclusive, so the run never holds more than the one
`max-parallel: 2` it always had.

USAGE
  python3 scripts/shell-harness-matrix.py '<json map slug -> "true"/"false">'
writes `matrix=<json>`, `any=true|false`, `batches=<json>` and
`any-batch=true|false` on stdout in $GITHUB_OUTPUT form.

EXIT CODES
  0  a matrix was emitted (possibly empty, with any=false)
  2  CANNOT MEASURE — the legs file is missing/unparseable/empty, the selection
     argument is not a JSON object, or the selection names a slug the legs file
     does not carry (or omits one it does). Never a vacuous empty matrix: a
     disagreement between the roster and the legs file is a REFUSAL, because an
     empty matrix silently runs nothing and reports nothing. The same holds
     for a batches file that does not carry every leg exactly once, or that
     puts two node versions in one batch. An ABSENT batches file (a head that
     predates it) is not a refusal: every selected leg then runs per-leg, as
     before, so nothing is skipped.
"""
import json
import os
import sys

LEGS = os.environ.get("SHELL_HARNESS_LEGS", ".github/shell-harness-legs.json")
BATCHES = os.environ.get("SHELL_HARNESS_BATCHES", ".github/shell-harness-batches.json")


def die(msg):
    sys.stderr.write("::error::shell-harness-matrix: %s\n" % msg)
    raise SystemExit(2)


def main(argv):
    if len(argv) != 2:
        die("expected exactly one argument (the selection JSON), got %d" % (len(argv) - 1))
    try:
        with open(LEGS) as fh:
            legs = json.load(fh)
    except Exception as exc:  # noqa: BLE001 - any failure here is CANNOT MEASURE
        die("cannot read %s: %s" % (LEGS, exc))
    if not isinstance(legs, list) or not legs:
        die("%s must be a non-empty JSON list of legs" % LEGS)
    try:
        selection = json.loads(argv[1])
    except Exception as exc:  # noqa: BLE001
        die("selection argument is not JSON: %s" % exc)
    if not isinstance(selection, dict):
        die("selection argument must be a JSON object of slug -> 'true'/'false'")

    leg_slugs = [leg["slug"] for leg in legs]
    if len(set(leg_slugs)) != len(leg_slugs):
        die("duplicate slug in %s" % LEGS)

    # The dispatcher step also writes non-slug bookkeeping keys; only slugs the
    # legs file knows are considered, but a leg with NO verdict is a refusal —
    # that is the shape where a harness silently stops being dispatched.
    missing = [s for s in leg_slugs if s not in selection]
    if missing:
        die("the dispatcher emitted no verdict for %d leg(s): %s" % (len(missing), " ".join(missing)))

    chosen = [leg for leg in legs if str(selection[leg["slug"]]).strip() == "true"]
    per_leg, batches = chosen, []
    if len(chosen) >= 2 and os.path.exists(BATCHES):
        per_leg, batches = [], plan_batches(legs, chosen)
    elif len(chosen) >= 2:
        sys.stderr.write("::warning::shell-harness-matrix: %s is absent at this head; "
                         "running the %d selected legs per-leg\n" % (BATCHES, len(chosen)))
    out = json.dumps([{"slug": l["slug"], "name": l["name"], "timeout": l["timeout"],
                       "fetch_depth": l["fetch_depth"], "node": l["node"]} for l in per_leg],
                     separators=(",", ":"))
    sys.stdout.write("matrix=%s\n" % out)
    sys.stdout.write("any=%s\n" % ("true" if per_leg else "false"))
    sys.stdout.write("batches=%s\n" % json.dumps(batches, separators=(",", ":")))
    sys.stdout.write("any-batch=%s\n" % ("true" if batches else "false"))
    sys.stderr.write("shell-harness-matrix: %d of %d legs selected -> %d per-leg job(s), "
                     "%d batch job(s)\n" % (len(chosen), len(legs), len(per_leg), len(batches)))
    for b in batches:
        sys.stderr.write("  %s: %s\n" % (b["name"], b["legs"]))
    return 0


def plan_batches(legs, chosen):
    """Selected legs -> batch jobs. Refuses (exit 2) on a batches file that does
    not carry every leg exactly once: a leg in no batch would never run."""
    try:
        with open(BATCHES) as fh:
            doc = json.load(fh)
    except Exception as exc:  # noqa: BLE001
        die("cannot read %s: %s" % (BATCHES, exc))
    static = doc.get("batches") if isinstance(doc, dict) else None
    if not isinstance(static, list) or not static:
        die("%s carries no batches" % BATCHES)
    placed = [s for b in static for s in (b.get("legs") or [])]
    slugs = [l["slug"] for l in legs]
    if sorted(placed) != sorted(slugs):
        missing = sorted(set(slugs) - set(placed))
        doubled = sorted(set(s for s in placed if placed.count(s) > 1))
        unknown = sorted(set(placed) - set(slugs))
        die("%s does not carry every leg exactly once (missing: %s; doubled: %s; unknown: %s) "
            "- run python3 scripts/shell-harness-batches.py --write"
            % (BATCHES, " ".join(missing) or "-", " ".join(doubled) or "-", " ".join(unknown) or "-"))
    secs = doc.get("leg_seconds") or {}
    want = set(l["slug"] for l in chosen)
    budget = max(int(b.get("est_seconds") or 0) for b in static)
    if sum(int(secs.get(s, 60)) for s in want) <= budget:
        groups = [(doc.get("selected_name") or "shell-harness selected legs",
                   [l["slug"] for l in chosen])]
    else:
        groups = [(b["name"], [s for s in b["legs"] if s in want]) for b in static]
    by_slug = dict((l["slug"], l) for l in legs)
    out = []
    for name, members in groups:
        if not members:
            continue
        nodes = sorted(set(by_slug[s]["node"] for s in members if by_slug[s]["node"]))
        if len(nodes) > 1:
            die("batch %r would need node %s at once; one setup-node per job"
                % (name, " and ".join(nodes)))
        out.append({
            "name": name,
            "legs": " ".join(members),
            # Each leg keeps its own limit inside the job (shell-harness-batch-run.sh
            # wraps it in `timeout`); the job's limit is their sum plus checkout,
            # at most GitHub's 360-minute ceiling for a hosted job.
            "timeout": min(360, sum(int(by_slug[s]["timeout"]) for s in members) + 10),
            "fetch_depth": 0 if any(int(by_slug[s]["fetch_depth"]) == 0 for s in members) else 1,
            "node": nodes[0] if nodes else "",
        })
    return out


if __name__ == "__main__":
    sys.exit(main(sys.argv))
