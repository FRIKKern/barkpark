#!/usr/bin/env python3
"""fold-coverage-proof.py — PR F's coverage proof (driven by fold-coverage-proof.sh).

Compares every (workflow, job, step) of the five pre-fold workflows with
lane-gates.yml and the two cron-only files. Prints one line per allowed
difference and one FAIL line per unexplained one; exit 1 on any FAIL, 2 when
the inputs cannot be read (never a pass over nothing, Z8).

Inputs: OLD_DIR holds the five pre-fold files (the .sh extracts them from git
by pinned blob sha); NEW_ROOT is the tree under test.
"""
import hashlib, json, os, re, sys

try:
    import yaml
except Exception as exc:  # pragma: no cover
    print("HARNESS-UNAVAILABLE: python3 cannot import yaml (%s)" % exc, file=sys.stderr)
    sys.exit(2)

HOST = "lane-gates.yml"
CRON = {"deploy": "deploy-harnesses.yml", "pipefail": "pipefail-sigpipe-scan.yml"}
OLD = ["compose-smoke.yml", "go-tests.yml", "doc-gates.yml", "deploy-harnesses.yml",
       "pipefail-sigpipe-scan.yml"]
# (old file, old job id) -> (host job id, part)
JOBMAP = {
    ("compose-smoke.yml", "compose-gate"): ("compose-gate", "compose"),
    ("go-tests.yml", "go-gate"): ("go-gate", "go"),
    ("go-tests.yml", "report-main-failure"): ("go-report-main-failure", "go"),
    ("doc-gates.yml", "doc-gates"): ("doc-gates", "doc"),
    ("deploy-harnesses.yml", "offline-deploy-harnesses"): ("offline-deploy-harnesses", "deploy"),
    ("deploy-harnesses.yml", "git-2-34-fetch"): ("git-2-34-fetch", "deploy"),
    ("deploy-harnesses.yml", "report-main-failure"): ("deploy-report-main-failure", "deploy"),
    ("pipefail-sigpipe-scan.yml", "changes"): ("changes", "pipefail"),
    ("pipefail-sigpipe-scan.yml", "scan"): ("scan", "pipefail"),
}
NEW_JOBS = {"dispatch": "Dispatch (lane-gate paths)",
            "fold-proof": "Fold coverage proof (lane-gates)",
            "doc-latest": "Doc: newer doc commit on main?"}
PART_JOBS = {"go": {"go-gate", "go-report-main-failure"},
             "deploy": {"offline-deploy-harnesses", "git-2-34-fetch", "deploy-report-main-failure"},
             "doc": {"doc-gates", "doc-latest"}, "pipefail": {"changes", "scan"},
             "compose": {"compose-gate"}}
NEEDS = {
    "compose-gate": None, "go-gate": None,
    "go-report-main-failure": ["go-gate"],
    "doc-latest": ["dispatch", "compose-gate"],
    "doc-gates": ["dispatch", "compose-gate", "doc-latest"],
    "changes": ["dispatch"],
    "scan": ["dispatch", "doc-gates", "changes"],
    "offline-deploy-harnesses": ["dispatch", "go-gate"],
    "git-2-34-fetch": ["dispatch", "offline-deploy-harnesses"],
    "deploy-report-main-failure": ["offline-deploy-harnesses", "git-2-34-fetch"],
    "dispatch": None,
    "fold-proof": ["dispatch"],
}
TIMEOUTS = {"go-gate": 30, "doc-gates": 40, "offline-deploy-harnesses": 25, "scan": 15}
FLAG = "needs.dispatch.outputs.%s != 'false'"
# The two reporter rewrites (bare failure() read every ancestor; REVIEW #2).
REPORTER_IF = {
    "go-report-main-failure": "${{ !cancelled() && (github.ref == 'refs/heads/main' || github.head_ref == 'ci-drill/main-push-failure-arm') && needs.go-gate.result == 'failure' }}",
    "deploy-report-main-failure": "${{ !cancelled() && github.event_name != 'pull_request' && github.ref == 'refs/heads/main' && (needs.offline-deploy-harnesses.result == 'failure' || needs.git-2-34-fetch.result == 'failure') }}",
}
EXTRA_IF = {"doc-gates": " && needs.doc-latest.outputs.superseded != 'true'"}
# Cron-only reporters (REVIEW-code #2). pipefail's weekly red was read through
# its old push arm (main-red-owner, R2); the arm moved to the host, so the cron
# file gains ONE reporter job with no host copy. Pinned exactly: dropping it,
# widening its if: or pointing it at another part reds the proof.
CRON_REPORTERS = {
    "pipefail": ("report-main-failure", {
        "name": "Report main-push failure to a human",
        "needs": ["changes", "scan"],
        "if": "${{ !cancelled() && github.ref == 'refs/heads/main' && (needs.changes.result == 'failure' || needs.scan.result == 'failure') }}",
        "runs-on": "ubuntu-latest",
        "permissions": {"contents": "read", "issues": "write"},
    }),
}
# Literal self-path rewrites inside step bodies: (host job, step name, key, old, new).
LITERALS = [
    ("compose-gate", None, "env", "WORKFLOW_FILE: compose-smoke.yml", "WORKFLOW_FILE: lane-gates.yml"),
    ("compose-gate", None, "run", "|\\.github/workflows/compose-smoke\\.yml)$|", "|\\.github/workflows/lane-gates\\.yml)$|"),
    ("doc-gates", None, "env", "WORKFLOW_FILE: doc-gates.yml", "WORKFLOW_FILE: lane-gates.yml"),
    ("go-gate", "Decide (fail-closed over every upstream result)", "run",
     "declared in go-tests.yml on.push.paths, NOT because", "declared in .github/ci-paths/go.txt, NOT because"),
    # Not a self-path: compose-smoke's blessing grep scans lane-gates.yml, so
    # this run-block comment drops the banned word (the meaning is unchanged).
    ("doc-gates", "Design-token drift gate (fails this job)", "run",
     "# supported search template stamps", "# documented search template stamps"),
]
# AFTER THE FOLD (CA06, #36732): changes made to a folded job after PR F,
# pinned exactly like the fold's own allowances. Literals on one step chain in
# list order. POST_FOLD_STEPS are steps a later PR added: they must sit right
# after the named step id, in this order, with these names.
LITERALS += [
    ("compose-gate", None, "run",
     "scripts/env-census\\.py|\\.github/workflows/lane-gates\\.yml)$|",
     "scripts/env-census\\.py|scripts/self-host-guide-timed\\.sh|scripts/studio-guide-screenshot(\\.test)?\\.mjs|\\.github/workflows/lane-gates\\.yml)$|"),
    # (run values are the YAML-parsed block, so no step indentation here)
    ("compose-gate", None, "run", "# image reports.\nif printf",
     "# image reports.\n#\n"
     "# `scripts/self-host-guide-timed.sh` and\n"
     "# `scripts/studio-guide-screenshot(.test).mjs` (2026-12-13, CA06) are\n"
     "# the scripts s5 and s7 below run. They are this gate's own scripts,\n"
     "# so they are in the subject AND in IMAGE_SURFACE_ERE: a PR that\n"
     "# edits only them builds the stack and runs those two steps, instead\n"
     "# of leaving its own change to main.\nif printf"),
    ("compose-gate", "Self-host guide, timed (README to admin token)", "run",
     "bash scripts/self-host-guide-timed.sh --ci\n", "bash scripts/self-host-guide-timed.sh --ci --keep-stack\n"),
]
# AFTER THE FOLD (plan v2 step 2.5, #36733): the clean-profile check (s8).
# Chained on CA06's literals above: each one starts from the text they leave.
LITERALS += [
    ("compose-gate", None, "run",
     "scripts/studio-guide-screenshot(\\.test)?\\.mjs|\\.github/workflows/lane-gates\\.yml)$|",
     "scripts/studio-guide-screenshot(\\.test)?\\.mjs|scripts/clean-profile-schemas\\.(sh|py)|\\.github/workflows/lane-gates\\.yml)$|"),
    ("compose-gate", None, "run", "# of leaving its own change to main.\nif printf",
     "# of leaving its own change to main.\n#\n"
     "# `scripts/clean-profile-schemas.(sh|py)` (2026-12-13, plan v2 step\n"
     "# 2.5) is the script s8 below runs, and the Python it calls. Same\n"
     "# rule: in the subject AND in IMAGE_SURFACE_ERE, so a PR that edits\n"
     "# only them boots the clean box and runs s8. Its test harness\n"
     "# (clean-profile-schemas.test.sh) is a shell-harness leg, not here.\nif printf"),
]
# (host job, step name, env key, old, new): applied to the parsed env value.
ENV_LITERALS = [
    ("compose-gate", "Decide (main-red breaker — inherited reds are neutral, own reds fail)", "STEP_NAMES",
     '"s6": "Operator list (fresh Solo box, open operator route groups must be 0)"}',
     '"s6": "Operator list (fresh Solo box, open operator route groups must be 0)", '
     '"s7": "Studio screenshot after the guide (first page, 1440 wide)"}'),
    # plan v2 step 2.5 (#36733), chained on the s7 entry above
    ("compose-gate", "Decide (main-red breaker — inherited reds are neutral, own reds fail)", "STEP_NAMES",
     '"s7": "Studio screenshot after the guide (first page, 1440 wide)"}',
     '"s7": "Studio screenshot after the guide (first page, 1440 wide)", '
     '"s8": "Clean profile registers only the schemas SETUP.md lists"}'),
]
POST_FOLD_STEPS = {
    "compose-gate": [
        ("s5", ["Setup Node (Studio screenshot)",
                "Studio screenshot after the guide (first page, 1440 wide)",
                "Upload the Studio screenshot"]),                        # CA06, #36732
        ("s6", ["Clean profile registers only the schemas SETUP.md lists"]),  # plan v2 2.5, #36733
    ],
}
# Go's dispatcher (`sets`) is rewritten (list source + push arm). Pinned both
# ends by sha256 so dropping a sentinel or a fail-closed arm reds (REVIEW-v2 6a);
# go-path-escape-check.test.sh case 6 runs the new body (arms A-C, NL, P1-P5).
GO_SETS_OLD = "5e0c407f58ba974f73ccb57a40d3fe6ab338f600c8e29d624753d036f43c827a"
GO_SETS_NEW = "78d80f187a64ea226820fdbf0feed2d66078b7355924642f86ea3b9d1a4314b1"
STEP_KEYS = ["name", "id", "if", "env", "shell", "working-directory", "continue-on-error",
             "timeout-minutes", "run", "uses", "with"]
JOB_KEYS = ["name", "runs-on", "outputs", "strategy", "env", "defaults", "container",
            "services", "continue-on-error", "concurrency", "environment"]
# ADR 0023. Only the old Doc job lost these steps. Pin the complete
# parsed steps between s27 and s30, including the otherwise anonymous setup.
RETIRED_DOC_STEPS = [
    ("Set up Go", None, "6911da26a832acf7"),
    ("Scaffy anchor-drift gate (fails this job)", "s28", "b0f00ee3aaeca790"),
    ("Scaffy anchor-drift gate self-test (tripwire)", "s29", "7a6d4e8ec646b808"),
]
RETIRED_PATHS = {
    "go": {"scaffy/commands/**", "scaffy/seed/**", "internal/scaffy/testdata/**"},
    "doc": {"scaffy/commands/**"},
}
LIST_RENAMES = {
    "go": ({".github/workflows/go-tests.yml", ".github/workflows/doc-gates.yml"},
           {".github/workflows/lane-gates.yml", ".github/ci-paths/go.txt", ".github/ci-paths/doc.txt"}),
    # design/check-selftest.mjs moved into design/check/, which design/check/**
    # already covers, so its own glob went.
    "doc": ({".github/workflows/doc-gates.yml", "design/check-selftest.mjs"},
            {".github/workflows/lane-gates.yml", ".github/ci-paths/doc.txt"}),
    "deploy": (set(), {".github/workflows/lane-gates.yml", ".github/ci-paths/deploy.txt"}),
    "pipefail": (set(), set()),
}
# Paths a later PR added to a list on purpose, each with its reason. They are
# not in the pre-fold filter, so they are named here rather than tolerated.
POST_FOLD_PATHS = {
    "go": {
        # TestOpenAPIDeclaresIdempotencyCommittedResponseHeader reads it
        # (task-4f5bd0d01b878d81); go-path-escape-check.sh requires the glob.
        "docs/openapi.json",
        # internal/pdrender/conformance_test.go runs every renderer against both
        # golden packs there (task-aa00231e546c888a).
        "api/priv/portable_doc_app_packs/**",
        # internal/cli TestSaveContract reads this fixture directly, so a
        # fixture-only change must run Go (task-89cf243a89fc0256).
        "api/test/fixtures/save_contract.json",
        # Go tests in internal/cli and internal/firstpublish run these scripts,
        # and file-order.sh sources bp-curl.sh.
        "scripts/bp-vercel-quick-setup.sh",
        ".claude/skills/fleet-orchestrator/helpers/file-order.sh",
        "scripts/lib/bp-curl.sh",
    },
}
LIST_SRC = {"go": "go-tests.yml", "doc": "doc-gates.yml", "deploy": "deploy-harnesses.yml",
            "pipefail": "pipefail-sigpipe-scan.yml"}

fails, notes = [], []


def fail(m):
    fails.append(m)
    print("FAIL " + m)


def note(m):
    notes.append(m)
    print("allowed: " + m)


def load(path):
    try:
        with open(path) as fh:
            return yaml.safe_load(fh)
    except Exception as exc:
        print("HARNESS-UNAVAILABLE: cannot parse %s (%s)" % (path, exc), file=sys.stderr)
        sys.exit(2)


def on_of(wf):
    return (wf or {}).get(True, (wf or {}).get("on")) or {}


def h(obj):
    return hashlib.sha256(json.dumps(obj, sort_keys=True, default=str).encode()).hexdigest()[:16]


def sha(s):
    return hashlib.sha256((s or "").encode()).hexdigest()


def read_list(path):
    try:
        lines = open(path).read().splitlines()
    except OSError:
        return None
    return [l.strip() for l in lines if l.strip() and not l.strip().startswith("#")]


def step_label(i, s):
    return "#%d %r" % (i, s.get("name") or s.get("id") or s.get("uses"))


def strip_post_fold(where, new_steps, job):
    if job not in POST_FOLD_STEPS:
        return new_steps
    # Groups are stripped in list order; a group that is not exactly where it
    # is pinned leaves the steps in place, so the step count reds as well.
    for after, names in POST_FOLD_STEPS[job]:
        ids = [s.get("id") for s in new_steps]
        if after not in ids:
            fail("%s: post-fold steps want to follow id %r, which is gone" % (where, after))
            return new_steps
        i = ids.index(after) + 1
        got = [s.get("name") for s in new_steps[i:i + len(names)]]
        if got != names:
            fail("%s: post-fold steps after %r are %r, want %r" % (where, after, got, names))
            return new_steps
        note("%s: %d post-fold step(s) after %r: %s" % (where, len(names), after, ", ".join(names)))
        new_steps = new_steps[:i] + new_steps[i + len(names):]
    return new_steps


def retire_scaffy(where, steps):
    # Transform only the pinned baseline. The host still has to match exactly,
    # including the order of the remaining steps and the entire breaker map.
    ids = [s.get("id") for s in steps]
    if ids.count("s27") != 1:
        fail("%s: expected one s27 before retired Doc steps" % where)
        return steps
    start = ids.index("s27") + 1
    end = start + len(RETIRED_DOC_STEPS)
    group = [(s.get("name"), s.get("id"), h(s)) for s in steps[start:end]]
    if group != RETIRED_DOC_STEPS or ids[end:end + 1] != ["s30"]:
        fail("%s: pre-fold Scaffy steps between s27 and s30 changed" % where)
        return steps
    steps = steps[:start] + steps[end:]
    breaker = steps[-1]
    names = breaker.get("env", {}).get("STEP_NAMES", "")
    removed = "".join(', "%s": "%s"' % (sid, name) for name, sid, _ in group if sid)
    if names.count(removed) != 1:
        fail("%s: expected exactly one s28/s29 pair in pre-fold STEP_NAMES" % where)
        return steps
    steps[-1] = {**breaker, "env": {**breaker["env"], "STEP_NAMES": names.replace(removed, "")}}
    note("%s: retired Scaffy setup, s28, s29 and their STEP_NAMES entries" % where)
    return steps


def cmp_steps(where, old_steps, new_steps, job, allow=True):
    if allow:
        new_steps = strip_post_fold(where, new_steps, job)
    if len(old_steps) != len(new_steps):
        fail("%s: %d steps before, %d after (a step was dropped or added)" % (where, len(old_steps), len(new_steps)))
        return
    for i, (o, n) in enumerate(zip(old_steps, new_steps)):
        for k in sorted(set(o) | set(n)):
            if k not in STEP_KEYS:
                fail("%s %s: unknown step key %r (teach the proof)" % (where, step_label(i, n), k))
                continue
        for k in STEP_KEYS:
            ov, nv = o.get(k), n.get(k)
            if ov == nv:
                continue
            if not allow:
                fail("%s %s: %s differs between the host and the cron copy" % (where, step_label(i, n), k))
                continue
            if job == "go-gate" and o.get("id") == "sets" and k == "run":
                if sha(ov) == GO_SETS_OLD and sha(nv) == GO_SETS_NEW:
                    note("%s %s: Go dispatcher rewrite (go.txt + push arm), pinned old=%s… new=%s…"
                         % (where, step_label(i, n), GO_SETS_OLD[:12], GO_SETS_NEW[:12]))
                else:
                    fail("%s %s: the Go dispatcher body is not the pinned rewrite (old %s… want %s…, new %s… want %s…)"
                         % (where, step_label(i, n), sha(ov)[:12], GO_SETS_OLD[:12], sha(nv)[:12], GO_SETS_NEW[:12]))
                continue
            ok = False
            cur, used = ov, []
            if k == "env" and isinstance(cur, dict):
                cur = dict(cur)
                for (lj, ln, ek, a, b) in ENV_LITERALS:
                    if lj == job and ln == o.get("name") and isinstance(cur.get(ek), str) and a in cur[ek]:
                        cur[ek] = cur[ek].replace(a, b)
                        used.append("%s[%s] %r -> %r" % (k, ek, a, b))
            oj = yaml.safe_dump(cur, sort_keys=True) if k == "env" else cur
            nj = yaml.safe_dump(nv, sort_keys=True) if k == "env" else nv
            for (lj, ln, lk, a, b) in LITERALS:
                if lj == job and (ln is None or ln == o.get("name")) and lk == k:
                    if isinstance(oj, str) and a in oj:
                        oj = oj.replace(a, b)
                        used.append("%s literal %r -> %r" % (k, a, b))
            if used and oj == nj:
                for u in used:
                    note("%s %s: %s" % (where, step_label(i, n), u))
                ok = True
            if not ok:
                fail("%s %s: step %s changed (%s -> %s)" % (where, step_label(i, n), k, h(ov), h(nv)))


def bare_failure(expr):
    return bool(re.search(r"(?<![\w.])(failure|success)\(\)", expr or ""))


def main(old_dir, root):
    old = {f: load(os.path.join(old_dir, f)) for f in OLD}
    wfd = os.path.join(root, ".github", "workflows")
    host = load(os.path.join(wfd, HOST))
    if not isinstance(host, dict) or not host.get("jobs"):
        fail("the host %s has no jobs" % HOST)
        return
    cron = {p: load(os.path.join(wfd, f)) for p, f in CRON.items()}
    for f in ("compose-smoke.yml", "go-tests.yml", "doc-gates.yml"):
        if os.path.exists(os.path.join(wfd, f)):
            fail("%s still exists; it was folded into the host" % f)

    hj = host["jobs"]
    want_ids = {v[0] for v in JOBMAP.values()} | set(NEW_JOBS)
    if set(hj) != want_ids:
        fail("host job ids %s != expected %s" % (sorted(hj), sorted(want_ids)))
    for jid, name in NEW_JOBS.items():
        if (hj.get(jid) or {}).get("name") != name:
            fail("new job %s must be named %r" % (jid, name))

    rows = 0
    for (of, oj), (nj, part) in JOBMAP.items():
        o = old[of]["jobs"].get(oj)
        n = hj.get(nj)
        where = "%s:%s -> %s:%s" % (of, oj, HOST, nj)
        if o is None or n is None:
            fail("%s: job missing (old=%s new=%s)" % (where, o is not None, n is not None))
            continue
        for k in JOB_KEYS:
            if o.get(k) != n.get(k):
                fail("%s: job %s changed (%s -> %s)" % (where, k, h(o.get(k)), h(n.get(k))))
        operm = o.get("permissions", old[of].get("permissions"))
        if operm != n.get("permissions"):
            fail("%s: permissions %r -> %r" % (where, operm, n.get("permissions")))
        elif "permissions" not in o and operm is not None:
            note("%s: workflow-level permissions %r moved to the job" % (where, operm))
        ot, nt = o.get("timeout-minutes"), n.get("timeout-minutes")
        if ot != nt:
            if TIMEOUTS.get(nj) == nt and ot is None:
                note("%s: new timeout-minutes %s (was the 360 default)" % (where, nt))
            else:
                fail("%s: timeout-minutes %r -> %r" % (where, ot, nt))
        on = o.get("needs")
        on = [on] if isinstance(on, str) else on
        nn = n.get("needs")
        nn = [nn] if isinstance(nn, str) else nn
        if nn != NEEDS[nj]:
            fail("%s: needs %r, the lane wants %r" % (where, nn, NEEDS[nj]))
        elif on != nn:
            note("%s: lane needs %r (was %r)" % (where, nn, on))
        oi, ni = o.get("if"), n.get("if")
        if nj in REPORTER_IF:
            want = REPORTER_IF[nj]
        elif part == "compose" or nj == "go-gate":
            want = oi
        else:
            core = "!cancelled() && " + FLAG % part
            want = "${{ " + core + (" && (%s)" % oi if oi else "") + EXTRA_IF.get(nj, "") + " }}"
        if ni != want:
            fail("%s: if %r, want %r" % (where, ni, want))
        elif oi != ni:
            note("%s: if = !cancelled() AND part flag AND old if (%r)" % (where, oi))
        baseline = o.get("steps") or []
        if nj == "doc-gates":
            baseline = retire_scaffy(where, baseline)
        cmp_steps(where, baseline, n.get("steps") or [], nj)
        rows += len(baseline)

    # no bare failure()/success() at job level; a reporter names only its own part
    for jid, j in hj.items():
        if bare_failure(j.get("if")):
            fail("host job %s: if: holds bare failure()/success(), which reads every ancestor" % jid)
        if jid in REPORTER_IF:
            part = "go" if jid.startswith("go-") else "deploy"
            for ref in re.findall(r"needs\.([\w-]+)\.", j.get("if") or ""):
                if ref not in PART_JOBS[part]:
                    fail("reporter %s names %s, a job of another part" % (jid, ref))
    for jid, j in hj.items():
        for p in ("doc", "deploy", "pipefail", "go"):
            if re.search(r"needs\.dispatch\.outputs\.%s\s*==\s*'true'" % p, j.get("if") or ""):
                fail("host job %s reads the %s flag as == 'true': a failed Dispatch would skip it" % (jid, p))
    for jid in ("compose-gate", "go-gate"):
        j = hj.get(jid) or {}
        if j.get("if") != "always()" or j.get("needs"):
            fail("required job %s must keep if: always() and no needs" % jid)

    # triggers
    hon = on_of(host)
    if set(hon) != {"push", "pull_request"}:
        fail("host triggers %s, want exactly push + pull_request (no schedule, no dispatch)" % sorted(hon))
    if (hon.get("push") or {}).get("branches") != ["main"] or "paths" in (hon.get("push") or {}) \
            or (hon.get("pull_request") or {}):
        fail("host push must be branches [main] with no paths, pull_request bare")
    conc = (host.get("concurrency") or {})
    if "github.sha" not in str(conc.get("group")) or conc.get("cancel-in-progress") != "${{ github.ref != 'refs/heads/main' }}":
        fail("host concurrency must be per-sha on main and replace only off main: %r" % conc)
    for p, f in CRON.items():
        con, oon = on_of(cron[p]), on_of(old[f])
        if set(con) != {"schedule", "workflow_dispatch"}:
            fail("%s triggers %s, want exactly schedule + workflow_dispatch" % (f, sorted(con)))
        if sorted(c["cron"] for c in con.get("schedule") or []) != sorted(c["cron"] for c in oon.get("schedule") or []):
            fail("%s crons differ from the pre-fold file" % f)
        if (con.get("workflow_dispatch") or {}) != (oon.get("workflow_dispatch") or {}):
            fail("%s workflow_dispatch inputs differ" % f)
        rep = CRON_REPORTERS.get(p)
        cjobs = dict(cron[p]["jobs"])
        if rep:
            rj = cjobs.pop(rep[0], None)
            if rj is None:
                fail("%s lost its reporter job %s; its scheduled red reaches nobody" % (f, rep[0]))
            else:
                for k, v in rep[1].items():
                    if rj.get(k) != v:
                        fail("%s:%s %s is %r, the proof pins %r" % (f, rep[0], k, rj.get(k), v))
                for ref in re.findall(r"needs\.([\w-]+)\.", rj.get("if") or ""):
                    if ref not in PART_JOBS[p]:
                        fail("%s:%s names %s, a job of another part" % (f, rep[0], ref))
                if bare_failure(rj.get("if")):
                    fail("%s:%s if: holds bare failure()/success()" % (f, rep[0]))
                runs = [st.get("run") for st in rj.get("steps") or []]
                if "bash scripts/file-ci-failure-issue.sh" not in runs:
                    fail("%s:%s no longer runs scripts/file-ci-failure-issue.sh" % (f, rep[0]))
                else:
                    note("%s: new cron-only reporter %s (no host copy; a push red is read by R2 on the host)" % (f, rep[0]))
        if set(cjobs) != set(old[f]["jobs"]):
            fail("%s job ids changed" % f)
        for jid, cj in cjobs.items():
            hid = JOBMAP[(f, jid)][0]
            if cj.get("if") != old[f]["jobs"][jid].get("if") or cj.get("needs") != old[f]["jobs"][jid].get("needs") \
                    or cj.get("runs-on") != hj[hid].get("runs-on"):
                fail("%s:%s if/needs/runs-on changed" % (f, jid))
            cmp_steps("%s:%s == host:%s" % (f, jid, hid), cj.get("steps") or [], hj[hid].get("steps") or [], hid, allow=False)
    for f in ("compose-smoke.yml", "go-tests.yml"):
        if set(on_of(old[f])) - {"push", "pull_request"}:
            fail("%s had a trigger the host does not carry" % f)

    # paths, set-equal per part
    for part, f in LIST_SRC.items():
        oon = on_of(old[f])
        push = set((oon.get("push") or {}).get("paths") or [])
        prp = (oon.get("pull_request") or {}).get("paths")
        if prp is not None and set(prp) != push:
            fail("%s: pull_request paths != push paths before the fold; one list cannot carry both" % f)
        lst = read_list(os.path.join(root, ".github", "ci-paths", part + ".txt"))
        if not lst:
            fail("ci-paths/%s.txt is absent or empty" % part)
            continue
        drop, add = LIST_RENAMES[part]
        retired = RETIRED_PATHS.get(part, set())
        if retired:
            if not retired <= push:
                fail("%s: retired globs absent from original paths: %s" % (f, sorted(retired - push)))
            note("%s: retired Scaffy paths %s" % (f, sorted(retired)))
        later = POST_FOLD_PATHS.get(part, set())
        if later & push:
            fail("%s: post-fold paths already in the original paths: %s" % (f, sorted(later & push)))
        if later:
            note("%s: post-fold paths %s" % (f, sorted(later)))
        want = (push - drop - retired) | add | later
        olist = (oon.get("push") or {}).get("paths") or []
        rep = sorted({g for g in lst if lst.count(g) > 1})
        orep = sorted({g for g in olist if olist.count(g) > 1})
        if rep != orep:
            fail("ci-paths/%s.txt repeats %s (the pre-fold list repeated %s)" % (part, rep, orep))
        if set(lst) != want:
            fail("ci-paths/%s.txt != pre-fold on.push.paths of %s: missing %s, extra %s"
                 % (part, f, sorted(want - set(lst)), sorted(set(lst) - want)))
        else:
            note("ci-paths/%s.txt == %s on.push.paths (%d globs; self-paths %s -> %s)"
                 % (part, f, len(lst), sorted(drop), sorted(add)))
        if any(g.startswith("!") for g in lst):
            fail("ci-paths/%s.txt holds a ! pattern; the matcher has no negation" % part)
    print("proof: %d old steps compared, %d allowed differences, %d failures" % (rows, len(notes), len(fails)))
    if rows < 90:
        fail("compared only %d steps; the five files hold ~110 (Z8: a proof over nothing)" % rows)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("usage: fold-coverage-proof.py OLD_DIR NEW_ROOT", file=sys.stderr)
        sys.exit(2)
    main(sys.argv[1], sys.argv[2])
    sys.exit(1 if fails else 0)
