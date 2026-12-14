#!/usr/bin/env bash
# Mutation proof that the re-land advisory FAILS LOUDLY instead of false-greening.
# Run: bash tooling/task-obsession/reland_loudfail.test.sh   (exit 0 = all green)
#
# Every assertion is on the PRINTED classification (RELAND_STATUS / RELAND_PAGES /
# RELAND_ZERO_DIGEST), never on an exit code of the CI job: `reland-check.yml`
# carries `continue-on-error: true` by design, so its job conclusion is
# meaningless as a signal and asserting on it would be a vacuous green.
#
# The three silent-green modes this pins (re-derived live 2026-08-17 —
# c318eed604:tooling/grip/ledger/arpss-w2-reland-check-falsegreen-rederivation-2026-08-17.md):
#   1. an HTTP error body read as an empty ledger  -> status=infra
#   2. limit=1000 with no offset walk (6212 tasks) -> pages >= 2 on a page_size+1 corpus
#   3. a healthy scan of a corpus with 0 digests   -> RELAND_ZERO_DIGEST=1
# Plus: an unparseable body is infra (not a crash swallowed by `|| true`), and a
# tokenless run refused by the ledger is `skipped`, distinct from a rotated
# token's 401, which is `infra`.

set -uo pipefail
cd "$(dirname "$0")"
FIX="fixtures"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
printf 'shipped.ex\n' > "$tmp/files.txt"

pass=0 fail=0
check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); printf 'ok   %-52s (%s)\n' "$1" "$3"
  else fail=$((fail + 1)); printf 'FAIL %-52s want %s got %s\n' "$1" "$2" "$3"; fi
}

# The printed value of one machine line, from the check's stderr.
line() { # line <KEY> <tasks-json> [extra args...]
  local key="$1" tasks="$2"; shift 2
  python3 reland_check.py --files "$tmp/files.txt" --tasks "$tasks" \
    --out "$tmp/findings.json" "$@" 2>&1 >/dev/null \
    | sed -n "s/^${key}=//p" | head -1
}

echo "== 1. HTTP-error body is infra, not an empty ledger =="
check "live 404 envelope -> status"          infra "$(line RELAND_STATUS "$FIX/ledger-404-error.json" --strict)"
check "live 404 envelope -> findings"        0     "$(line RELAND_FINDINGS "$FIX/ledger-404-error.json" --strict)"
python3 reland_check.py --files "$tmp/files.txt" --tasks "$FIX/ledger-404-error.json" \
  --out "$tmp/f.json" --strict >/dev/null 2>&1
check "--strict exit code on infra"          2     "$?"
python3 reland_check.py --files "$tmp/files.txt" --tasks "$FIX/ledger-404-error.json" \
  --out "$tmp/f.json" >/dev/null 2>&1
check "tolerant (no --strict) still exits 0" 0     "$?"

echo "== 2. an unparseable body is infra, not a swallowed crash =="
check "502 HTML body -> status"              infra "$(line RELAND_STATUS "$FIX/ledger-unparseable.json" --strict)"

echo "== 3. the offset walk reaches page 2 on a page_size+1 corpus =="
pages="$(line RELAND_PAGES "$FIX/ledger-two-pages.json" --strict)"
check "committed two-page artifact -> pages" 2     "$pages"
check "two-page artifact -> status"          ok    "$(line RELAND_STATUS "$FIX/ledger-two-pages.json" --strict)"
check "page-2 doc IS scanned (finding)"      1     "$(line RELAND_FINDINGS "$FIX/ledger-two-pages.json" --strict)"

# …and the walk that produced it is real: a localhost stub serving 4 docs at
# page_size 3 must be walked to exhaustion by reland_fetch.py.
python3 - "$tmp" <<'PY'
import http.server, json, socketserver, sys, threading, urllib.parse
DOCS = json.load(open("fixtures/ledger-two-pages.json"))["result"]["documents"]
LIMIT = 3

class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        off = int(q.get("offset", ["0"])[0]); lim = int(q.get("limit", ["1000"])[0])
        page = DOCS[off:off + min(lim, LIMIT)]
        inner = {"documents": page, "count": len(page)}
        if q.get("count") == ["true"]:
            inner["total"] = len(DOCS)
        body = json.dumps({"result": inner}).encode()
        self.send_response(200); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body))); self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a): pass

srv = socketserver.TCPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
open(sys.argv[1] + "/stub_base", "w").write("http://127.0.0.1:%d" % srv.server_address[1])

import reland_fetch
meta, docs = reland_fetch.fetch(
    "http://127.0.0.1:%d" % srv.server_address[1], "production", "task",
    "stub-token", LIMIT, 20, 5.0)
srv.shutdown()
open(sys.argv[1] + "/walk.json", "w").write(json.dumps(meta))
PY
walk="$tmp/walk.json"
jget() { python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])" "$walk" "$1"; }
check "live localhost walk -> pages"         2     "$(jget pages)"
check "live localhost walk -> docs"          4     "$(jget docs)"
check "live localhost walk -> total"         4     "$(jget total)"
check "live localhost walk -> truncated"     False "$(jget truncated)"
check "live localhost walk -> status"        ok    "$(jget status)"
# The committed fixture is not hand-waved: it matches what the real walk reports.
check "fixture pages == live walk pages"     "$(jget pages)" "$pages"

echo "== 4. a healthy scan with zero land digests is hollow, and says so =="
check "no-landed corpus -> status"           ok    "$(line RELAND_STATUS "$FIX/ledger-no-landed.json" --strict)"
check "no-landed corpus -> docs_scanned"     3     "$(line RELAND_DOCS_SCANNED "$FIX/ledger-no-landed.json" --strict)"
check "no-landed corpus -> digests_scanned"  0     "$(line RELAND_DIGESTS_SCANNED "$FIX/ledger-no-landed.json" --strict)"
check "no-landed corpus -> ZERO_DIGEST"      1     "$(line RELAND_ZERO_DIGEST "$FIX/ledger-no-landed.json" --strict)"
check "a real digest corpus -> ZERO_DIGEST"  0     "$(line RELAND_ZERO_DIGEST "$FIX/ledger-two-pages.json" --strict)"

echo "== 5. fork (no secret) is skipped; a rotated token is infra =="
python3 - "$tmp" <<'PY'
import http.server, json, socketserver, sys, threading
class Deny(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"error": {"code": "unauthorized", "message": "unauthorized"}}).encode()
        self.send_response(401); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body))); self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a): pass

srv = socketserver.TCPServer(("127.0.0.1", 0), Deny)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d" % srv.server_address[1]
import reland_fetch
anon, _ = reland_fetch.fetch(base, "production", "task", "", 1000, 20, 5.0)
tok, _ = reland_fetch.fetch(base, "production", "task", "rotated", 1000, 20, 5.0)
srv.shutdown()
json.dump({"anon": anon, "tok": tok}, open(sys.argv[1] + "/auth.json", "w"))
PY
aget() { # aget <anon|tok> <field>
  python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])" \
    "$tmp/auth.json" "$1" "$2"
}
check "401 with NO token -> status"          skipped "$(aget anon status)"
check "401 with NO token -> auth"            anon    "$(aget anon auth)"
check "401 WITH a token -> status"           infra   "$(aget tok status)"
rotated_note="$(python3 -c "import json;print('rotated' in json.load(open('$tmp/auth.json'))['tok']['note'])")"
check "rotated-token note names rotation"    True    "$rotated_note"

echo "== 6. the WORKFLOW's own shell, run against a localhost stub ledger =="
# reland_workflow_sim.py extracts the re-land steps' real `run:` blocks (job
# `pr-meta` of pr-meta.yml since 2026-12-06) and
# executes them, so a shell edit that reintroduces a silent green reds here.
# The stub holds 1000+1 docs and the ONE task that landed the changed file sits
# at index 1000: a finding appears if and ONLY if the offset walk happened.
if python3 -c 'import yaml' 2>/dev/null; then
  # Plain files, not an associative array: this must run on bash 3.2 too.
  sim() { sed -n "s/^$2=//p" "$tmp/sim-$1.txt" | head -1; }
  scenarios="healthy short error rotated fork-refused fork-anon no-signal"
  for sc in $scenarios; do
    python3 reland_workflow_sim.py --scenario "$sc" --repo-root ../.. > "$tmp/sim-$sc.txt"
  done

  check "healthy: status"                      ok      "$(sim healthy SIM_STATUS)"
  check "healthy: pages walked (limit 1000)"   2       "$(sim healthy SIM_PAGES)"
  check "healthy: docs scanned"                1001    "$(sim healthy SIM_DOCS)"
  check "healthy: page-2 overlap IS found"     1       "$(sim healthy SIM_FINDINGS)"
  check "healthy: advisory posted"             1       "$(sim healthy SIM_ADVISORY_POSTED)"
  check "healthy: summary prints status"       1       "$(sim healthy SIM_SUMMARY_HAS_STATUS)"
  check "healthy: summary prints pages"        1       "$(sim healthy SIM_SUMMARY_HAS_PAGES)"
  check "healthy: summary prints digests"      1       "$(sim healthy SIM_SUMMARY_HAS_DIGESTS)"

  check "healthy: NOT flagged as truncated"    0       "$(sim healthy SIM_WARN_TRUNCATED)"

  # THE NO-SIGNAL BANNER, AND WHAT IT BLAMES (2026-09-15).
  # A ledger that answers with real closed tasks but carries NO content.landed
  # digest used to be the steady state, and the banner said so: "no closer
  # passes a landed map — the CLI close sends no such key". That is now FALSE.
  # scripts/landed-mark.sh runs on every push to main and stamps the digest;
  # re-measured against the live ledger 2026-09-15, 16 done rows carry
  # content.landed.files, all from 2026-09-13 or later, and the CI job reads
  # RELAND_DIGESTS_SCANNED=16 / RELAND_ZERO_DIGEST=0.
  #
  # So a zero TODAY is a landed-mark regression, and the banner must send the
  # reader there instead of at a gap that shipped. Three arms, because "it
  # fired" and "it said the right thing" are different claims — and the third
  # is the one that reds if the retired wording is ever restored:
  check "no-signal: ledger still scanned ok"    ok      "$(sim no-signal SIM_STATUS)"
  check "no-signal: docs really were read"      3       "$(sim no-signal SIM_DOCS)"
  check "no-signal: 0 findings"                 0       "$(sim no-signal SIM_FINDINGS)"
  check "no-signal: NO SIGNAL banner fires"     1       "$(sim no-signal SIM_WARN_NO_SIGNAL)"
  check "no-signal: banner names the REGRESSION" 1      "$(sim no-signal SIM_NO_SIGNAL_NAMES_REGRESSION)"
  check "no-signal: does NOT blame retired gap" 0       "$(sim no-signal SIM_NO_SIGNAL_BLAMES_RETIRED_GAP)"
  # CONTROL — the same banner must stay SILENT when digests exist, or the two
  # arms above would pass on a check that simply always fires.
  check "healthy: NO SIGNAL banner is SILENT"   0       "$(sim healthy SIM_WARN_NO_SIGNAL)"

  check "total > reachable rows: status"        ok      "$(sim short SIM_STATUS)"
  check "total > reachable rows: PARTIAL warn"  1       "$(sim short SIM_WARN_TRUNCATED)"

  check "404 ledger: status"                   infra   "$(sim error SIM_STATUS)"
  check "404 ledger: says DID NOT RUN"         1       "$(sim error SIM_WARN_DID_NOT_RUN)"
  check "404 ledger: summary still printed"    1       "$(sim error SIM_SUMMARY_HAS_STATUS)"
  check "404 ledger: no advisory posted"       0       "$(sim error SIM_ADVISORY_POSTED)"

  check "rotated token (401+token): status"    infra   "$(sim rotated SIM_STATUS)"
  check "rotated token: names rotation"        1       "$(sim rotated SIM_NOTE_HAS_ROTATED)"
  check "rotated token: NOT the fork exemption" 0      "$(sim rotated SIM_WARN_ANON)"

  check "fork refused (401, no token): status" skipped "$(sim fork-refused SIM_STATUS)"
  check "fork refused: read as anon"           anon    "$(sim fork-refused SIM_AUTH)"
  check "fork refused: not DID NOT RUN"        0       "$(sim fork-refused SIM_WARN_DID_NOT_RUN)"

  check "fork anon read: status"               ok      "$(sim fork-anon SIM_STATUS)"
  check "fork anon read: LOUD anon notice"     1       "$(sim fork-anon SIM_WARN_ANON)"
  check "fork anon read: notice on advisory"   1       "$(sim fork-anon SIM_ADVISORY_ANON_NOTICE)"
  check "advisory step is gated on status"     1       "$(sim fork-anon SIM_ADVISORY_GATED_ON_STATUS)"

  for sc in $scenarios; do
    check "no ::error annotation ($sc)"        0       "$(sim "$sc" SIM_ERROR_ANNOTATION)"
  done
elif [ -n "${RELAND_REQUIRE_YAML:-}" ]; then
  # In CI a skipped section IS a vacuous green, so there it is a failure.
  check "PyYAML present for the workflow sim" 1 0
else
  printf 'SKIP %-52s (no PyYAML — workflow sim not run locally)\n' "workflow shell simulation"
fi

echo "== 7. the pre-existing damper suite still passes =="
if bash reland_check.test.sh >/dev/null 2>&1; then
  check "reland_check.test.sh" 0 0
else
  check "reland_check.test.sh" 0 1
fi


echo "== 8. the task-id extractor cannot kill the step (mode 4) =="
# THE FOURTH SILENT MODE. Modes 1-3 above are "0 findings" meaning three
# different realities. This one is worse: the step DIED, the job rendered RED,
# and nothing was checked — a red that reads as "overlap detected" when it means
# "I could not parse the body". Measured on a real PR body: the ONLY difference
# between exit 0 and exit 1 was a pair of backticks around the task id.
#
# The step body is EXTRACTED FROM THE WORKFLOW and executed, never copied here.
# A copy would keep passing after someone re-tightens the regex — which is the
# regression this section exists to stop.
#
# TWO PROPERTIES, AND ONLY THE FIRST IS ABOUT SURVIVAL.
#   SURVIVAL (mode 4): every body below, parseable or not, leaves the step alive
#   with rc=0. That is unconditional and is what this section was built for.
#
#   AGREEMENT (added when the step stopped carrying its own regex): the id it
#   yields must equal what scripts/pr-task-gate.sh --extract-task-id yields,
#   because that script is the grammar of record for the BLOCKING merge gate.
#   While reland kept a private copy the two drifted, and the drift was not
#   cosmetic: the copy allowed leading whitespace, so a trailer quoted INSIDE A
#   FENCED CODE BLOCK matched and `head -1` handed the example's id to the
#   suppressor — silencing a bystander task while the PR's OWN task stayed
#   unsuppressed and could surface as a self-overlap finding. The copy also
#   resolved two distinct trailers BY POSITION, which is guessing.
#
# So the wrapper forms the merge gate REFUSES (bold, link, quote) are asserted
# here as EMPTY + PARSED=0, not as extractions. That is not a capability loss:
# such a PR is failed by pr-task-gate regardless, and reland must not silently
# suppress on an id the gate would not accept. Widening reland alone would put
# the two instruments back out of step, which is the defect, not the fix.
WF="../../.github/workflows/pr-meta.yml"
check "pr-meta.yml (re-land steps) is readable" 1  "$([ -r "$WF" ] && echo 1 || echo 0)"

# Pull the `run:` body of the step whose id is `ref`, dedent it, and run it the
# way GitHub does: `bash -e`, with PR_BODY in the environment.
extract_step() {
  python3 - "$WF" <<'PY'
import sys, re
src = open(sys.argv[1]).read()
# the step is identified by `id: ref`; take the run: block that follows it
m = re.search(r'\n( +)- name: Extract the PR.s task id.*?\n\1  id: ref\n(.*?)(?=\n\1- name: )', src, re.S)
if not m:
    sys.stderr.write("EXTRACT_FAILED: could not locate the `id: ref` step\n"); sys.exit(3)
block = m.group(2)
run = re.search(r'\n( +)run: \|\n(.*)$', block, re.S)
if not run:
    sys.stderr.write("EXTRACT_FAILED: step has no `run: |` body\n"); sys.exit(3)
indent, body = run.group(1) + '  ', run.group(2)
out = []
for line in body.split('\n'):
    if line.strip() == '': out.append(''); continue
    if not line.startswith(indent):
        break
    out.append(line[len(indent):])
sys.stdout.write('\n'.join(out))
PY
}

STEP="$tmp/ref-step.sh"
if extract_step > "$STEP" 2>"$tmp/extract.err"; then
  check "extracted the id:ref step body"      1  "$([ -s "$STEP" ] && echo 1 || echo 0)"
  # NON-VACUITY: the extracted text must actually be the extractor, or every
  # assertion below passes against an empty file.
  check "extracted body sets task_id"         1  "$(grep -c 'task_id=' "$STEP" | head -1 | awk '{print ($1>0)?1:0}')"

  # Run it exactly as CI does. GITHUB_OUTPUT is a file the step appends to, and
  # GITHUB_WORKSPACE is the checkout root — the runner exports it, so a harness
  # that omitted it would only prove the step dies when the repo is elsewhere.
  WS="$(cd ../.. && pwd)"
  run_step() { # run_step <pr-body> -> prints "rc=<n> id=<parsed>"
    local body="$1" rc
    : > "$tmp/gh_output"
    PR_BODY="$body" GITHUB_OUTPUT="$tmp/gh_output" GITHUB_WORKSPACE="$WS" \
      bash -e "$STEP" >"$tmp/step.out" 2>&1
    rc=$?
    printf 'rc=%s id=%s' "$rc" "$(sed -n 's/^task_id=//p' "$tmp/gh_output" | head -1)"
  }
  # NON-VACUITY, second guard: the step must be REACHING the shared extractor.
  # If scripts/pr-task-gate.sh went missing or moved, every "yields empty"
  # assertion below would pass for the wrong reason.
  check "shared extractor is on disk"         1  "$([ -r "$WS/scripts/pr-task-gate.sh" ] && echo 1 || echo 0)"

  ID='task-2abbac8d7975050c'

  # ── ACCEPTED by the merge gate, therefore extracted here ──────────────────
  # THE REGRESSION. Backticks are the natural markdown for an id; on the
  # pre-fix extractor this exited 1 and killed the step.
  check "backticked id: extracted"            "rc=0 id=$ID"  "$(run_step "Task: \`$ID\` (PDS-D700, wave 49)")"
  check "bare id: extracted"                  "rc=0 id=$ID"  "$(run_step "Task: $ID (wave 49)")"
  check "slug id: extracted"                  "rc=0 id=tgw10-bl-screencommand-bypass-census" \
                                                             "$(run_step "Task: \`tgw10-bl-screencommand-bypass-census\`")"

  # ── REFUSED by the merge gate, therefore NOT suppressed on here ───────────
  # Survival is still unconditional: rc=0, empty id, PARSED=0 below.
  check "bold id: survives, no id"            "rc=0 id="     "$(run_step "Task: **$ID**")"
  check "linked id: survives, no id"          "rc=0 id="     "$(run_step "Task: [$ID](https://example/x)")"
  check "quoted id: survives, no id"          "rc=0 id="     "$(run_step "Task: \"$ID\"")"

  # ── THE TWO DIVERGENCES THE PRIVATE COPY CARRIED ──────────────────────────
  # A fenced EXAMPLE must not be mistaken for the trailer: the copy allowed
  # leading whitespace and took head -1, so the example WON and the real
  # column-0 trailer below it was never seen.
  check "fenced example loses to the trailer" "rc=0 id=$ID" \
        "$(run_step "\`\`\`
    Task: task-quoted-example
\`\`\`
Task: $ID")"
  # Two DISTINCT trailers: the copy picked the first. Picking by position is
  # guessing, and the gate refuses (exit 4) rather than guess. Here the refusal
  # must land as "no suppression", never as a dead step.
  check "two distinct trailers: refused"      "rc=0 id="     "$(run_step "Task: first-one
Task: second-one")"
  run_step "Task: first-one
Task: second-one" >/dev/null
  check "ambiguity says so, not 'no task id'" 1  "$(grep -c 'ambiguous task reference' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"
  check "ambiguity disclaims an overlap"      1  "$(grep -c 'NOT AN OVERLAP FINDING' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"

  # ── AGREEMENT: reland's id == the merge gate's id, body for body ──────────
  # The assertion that makes a future private copy impossible to reintroduce
  # quietly: whatever the gate says, this step must say.
  agree=1
  for body in "Task: \`$ID\`" "Task: $ID" "Task: **$ID**" "Task: [$ID](https://x)" \
              "Task: \"$ID\"" "TASK: $ID" "no trailer at all" ""; do
    step_id="$(run_step "$body" | sed -n 's/^rc=[0-9]* id=//p')"
    gate_id="$(PR_BODY="$body" bash "$WS/scripts/pr-task-gate.sh" --extract-task-id 2>/dev/null || true)"
    [ "$step_id" = "$gate_id" ] || { agree=0; printf '     DRIFT on %-32s step=%s gate=%s\n' "$body" "$step_id" "$gate_id"; }
  done
  check "reland id == pr-task-gate id (8 bodies)" 1 "$agree"

  # AN UNPARSEABLE BODY MUST NOT KILL THE STEP EITHER — it must yield an empty
  # id and say so. "I could not parse" and "this PR re-lands landed work" were
  # the same red; they must now be different lines.
  check "no task line: step survives"         "rc=0 id="     "$(run_step "a body with no task marker at all")"
  check "empty body: step survives"           "rc=0 id="     "$(run_step "")"

  run_step "a body with no task marker at all" >/dev/null
  check "unparsed body prints PARSED=0"       1  "$(grep -c 'RELAND_TASK_ID_PARSED=0' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"
  check "unparsed body disclaims an overlap"  1  "$(grep -c 'NOT AN OVERLAP FINDING' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"
  run_step "Task: \`$ID\`" >/dev/null
  check "parsed body prints PARSED=1"         1  "$(grep -c 'RELAND_TASK_ID_PARSED=1' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"
  check "parsed body emits no false disclaim" 0  "$(grep -c 'NOT AN OVERLAP FINDING' "$tmp/step.out" | awk '{print ($1>0)?1:0}')"
else
  check "extract the id:ref step from the workflow" 0 1
  cat "$tmp/extract.err" >&2
fi
echo "== 9. the FETCH's verdict wins over a scannable body =="
# THE FIFTH SILENT MODE, and the one closest to the first: here the body IS a
# healthy documents list, so every shape-based reader downstream sees a clean
# scan. The only thing that knows the read never really happened is the fetch
# step's own verdict, written into `reland_fetch.status` — it saw the HTTP code,
# which reland_check.py never can. So the verdict must WIN over the body.
#
# Sections 1-2 pin the case where the body itself is broken (an error envelope,
# unparseable HTML). Section 5 pins the FETCHER assigning skipped/infra. NEITHER
# crosses the seam: nothing asserted that reland_check.py, handed a skipped/infra
# artifact that still carries documents, refuses to re-read it as `ok`. Disarming
# that branch (reland_check.py classify(): `meta.get("status") in (STATUS_INFRA,
# STATUS_SKIPPED)`) left all 76 assertions above green.
#
# NON-VACUITY: the same four documents, under an `ok` verdict, DO scan to a real
# finding — that is ledger-two-pages.json in section 3 (status ok, findings 1).
# So a 0 here is the verdict winning, not an inert fixture.
check "same docs under an ok verdict DO flag"  1       "$(line RELAND_FINDINGS "$FIX/ledger-two-pages.json" --strict)"

check "skipped fetch + clean body -> status"   skipped "$(line RELAND_STATUS "$FIX/ledger-skipped-fetch-clean-docs.json" --strict)"
check "skipped fetch + clean body -> findings" 0       "$(line RELAND_FINDINGS "$FIX/ledger-skipped-fetch-clean-docs.json" --strict)"
check "infra fetch + clean body -> status"     infra   "$(line RELAND_STATUS "$FIX/ledger-infra-fetch-clean-docs.json" --strict)"
check "infra fetch + clean body -> findings"   0       "$(line RELAND_FINDINGS "$FIX/ledger-infra-fetch-clean-docs.json" --strict)"

# And the exit codes follow the verdict, not the body: `skipped` is a deliberate
# non-evaluation (exit 0), `infra` is a broken pipeline (exit 2 under --strict).
python3 reland_check.py --files "$tmp/files.txt" --tasks "$FIX/ledger-skipped-fetch-clean-docs.json" \
  --out "$tmp/f9.json" --strict >/dev/null 2>&1
check "skipped fetch: --strict exits 0"        0       "$?"
python3 reland_check.py --files "$tmp/files.txt" --tasks "$FIX/ledger-infra-fetch-clean-docs.json" \
  --out "$tmp/f9.json" --strict >/dev/null 2>&1
check "infra fetch: --strict exits 2"          2       "$?"

echo "---"; echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
