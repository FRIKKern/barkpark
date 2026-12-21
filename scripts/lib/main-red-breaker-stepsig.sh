# shellcheck shell=bash
# main-red-breaker-stepsig.sh — the PER-STEP parser of SIGNATURE-STRICT
# (gh-36530), sourced by scripts/main-red-breaker.sh. Split out of that file
# to keep it under the 2,000-line cap (scripts/file-size-ratchet.py); the
# signature selector and normaliser, sigfile(), stays in the breaker.
# Defines one function and runs nothing when sourced.

# ── stepsig: the PER-STEP halves of SIGNATURE-STRICT (gh-36530) ─────────────
# split   CAPTURE NAMES OUTDIR
#         breaker-capture.sh tags each fenced block with `##[breaker-step]<id>`
#         (the step's GITHUB_ACTION, i.e. its `id:`), so a block names its step
#         without any positional or timestamp guess. Writes OUTDIR/<n>.raw per
#         gate step that has at least one tagged block and prints
#         `STEPFILE<TAB><name><TAB><path>`. A fenced block with no tag (an older
#         capture) or an id that is not a gate step is counted, never guessed.
# main    MAINLOG JOB OUTDIR
#         reads main's `MAIN-STEP-SIG` / `MAIN-STEP-SIG-END` records for JOB and
#         prints `MAINSTEP<TAB><name><TAB><path><TAB><complete 0|1><TAB><lines>`.
#         A step with records but no END is printed complete=0.
# emit    RAWFILE JOB STEP [CAP]   (main's push run) prints the records for one step.
stepsig() {
  python3 - "$@" <<'STEPPY'
import json, os, re, sys
TS   = re.compile(r'^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s')
ANSI = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
BEGIN, END, TAG = "##[breaker-block]begin ", "##[breaker-block]end", "##[breaker-step]"
REC, RECEND = "main-red-breaker: MAIN-STEP-SIG ", "main-red-breaker: MAIN-STEP-SIG-END "
mode = sys.argv[1]
def enc(o):
    # `##[` is escaped so a re-printed line can never read as a runner command
    # or an `##[error]` to the masking detector; JSON decodes it back.
    return json.dumps(o, ensure_ascii=True).replace("##[", "#\\u0023[")
if mode == "split":
    cap, names_path, outdir = sys.argv[2:5]
    names = json.load(open(names_path))
    per, untagged, strays = {}, 0, 0
    try:
        lines = open(cap, errors="replace").read().split("\n")
    except Exception:
        lines = []
    inb, sid, body = False, None, []
    def close():
        global untagged, strays
        if not inb:
            return
        if sid is None:
            untagged += 1
        elif sid not in names:
            strays += 1
        else:
            per.setdefault(names[sid], []).extend(body)
    for l in lines:
        if l.startswith(BEGIN):
            close(); inb, sid, body = True, None, []
        elif l.strip() == END:
            close(); inb, sid, body = False, None, []
        elif inb and l.startswith(TAG) and sid is None and not body:
            sid = l[len(TAG):].strip() or None
        elif inb:
            body.append(l)
    close()
    for i, (name, body) in enumerate(sorted(per.items())):
        p = os.path.join(outdir, "%d.raw" % i)
        open(p, "w").write("\n".join(body) + "\n")
        print("STEPFILE\t%s\t%s" % (name, p))
    print("UNTAGGED\t%d" % untagged)
    print("STRAY\t%d" % strays)
elif mode == "main":
    log, job, outdir = sys.argv[2:5]
    lines, done = {}, {}
    try:
        fh = open(log, errors="replace")
    except Exception:
        fh = []
    for raw in fh:
        body = ANSI.sub("", TS.sub("", raw.rstrip("\r\n")))
        for pre, sink in ((RECEND, "end"), (REC, "line")):
            i = body.find(pre)
            if i < 0:
                continue
            try:
                o = json.loads(body[i + len(pre):])
            except Exception:
                break
            if not isinstance(o, dict) or o.get("job") != job or not isinstance(o.get("step"), str):
                break
            if sink == "end":
                done[o["step"]] = (bool(o.get("complete")), int(o.get("lines") or 0))
            elif isinstance(o.get("line"), str):
                lines.setdefault(o["step"], []).append(o["line"])
            break
    for i, step in enumerate(sorted(set(lines) | set(done))):
        p = os.path.join(outdir, "%d.raw" % i)
        open(p, "w").write("\n".join(lines.get(step, [])) + "\n")
        complete, n = done.get(step, (False, 0))
        # complete only when the END record exists AND the count it promised arrived
        ok = complete and n == len(lines.get(step, []))
        print("MAINSTEP\t%s\t%s\t%d\t%d" % (step, p, int(ok), len(lines.get(step, []))))
elif mode == "emit":
    rawf, job, step = sys.argv[2:5]
    cap = int(sys.argv[5]) if len(sys.argv) > 5 else 400
    try:
        sel = [l for l in open(rawf, errors="replace").read().split("\n") if l.strip()]
    except Exception:
        sel = []
    for l in sel[:cap]:
        print(REC + enc({"job": job, "step": step, "line": l}))
    print(RECEND + enc({"job": job, "step": step, "lines": min(len(sel), cap), "complete": len(sel) <= cap}))
STEPPY
}
