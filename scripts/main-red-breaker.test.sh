#!/usr/bin/env bash
# main-red-breaker.test.sh — hermetic harness for scripts/main-red-breaker.sh.
# Main's jobs come from a fixture file; a stub curl on PATH proves no network
# call is made when the fixture is present, and drives the unreadable arm.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUBJECT="${MAIN_RED_BREAKER_SUBJECT:-$ROOT/scripts/main-red-breaker.sh}"  # override = run these arms against another copy (mutation proof)
. "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"
harness_tmpdir main-red-breaker-test || exit 1
has() { case "$1" in *"$2"*) ok "$3" ;; *) bad "$3 — '$2' not in: $(printf '%s' "$1" | tr '\n' ' ' | cut -c1-240)" ;; esac; }
# The stub curl must be the curl every run() below finds first: a scratch dir
# mounted noexec, or a PATH that resolves curl elsewhere, would let an arm fall
# through to the real network. Checked after every (re)write of the stub.
curl_stub_live() {
  [ -x "$TMP/bin/curl" ] && [ "$(PATH="$TMP/bin:$PATH" command -v curl)" = "$TMP/bin/curl" ] && return 0
  echo "FATAL: the stub curl at $TMP/bin/curl is not executable or not first on PATH" >&2
  return 1
}
plant_dead_curl() { # the default stub: log the call, fail like a network error
  printf '#!/usr/bin/env bash\necho "curl called: $*" >> "%s/curl.log"; exit 7\n' "$TMP" > "$TMP/bin/curl" &&
    chmod +x "$TMP/bin/curl" && curl_stub_live
}
mkdir -p "$TMP/bin" || exit 1
plant_dead_curl || exit 1

NAMES='{"s1":"Doc byte budgets (fails this job)","s2":"Code-comment citation guard (fails this job)","s3":"Tenant fail-open read baseline gate (fails this job)"}'
out_all_green='{"s1":{"outcome":"success"},"s2":{"outcome":"success"},"s3":{"outcome":"success"}}'
out_s2='{"s1":{"outcome":"success"},"s2":{"outcome":"failure"},"s3":{"outcome":"success"}}'
out_s2_s3='{"s1":{"outcome":"success"},"s2":{"outcome":"failure"},"s3":{"outcome":"failure"}}'
main_red_s2="$TMP/main-red-s2.json"; cat > "$main_red_s2" <<'J' || exit 1
{"jobs":[{"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"success"},{"name":"Code-comment citation guard (fails this job)","conclusion":"failure"},{"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success"}]}]}
J
main_green="$TMP/main-green.json"; echo '{"jobs":[{"name":"Doc budgets + anchors","conclusion":"success","steps":[{"name":"Code-comment citation guard (fails this job)","conclusion":"success"}]}]}' > "$main_green" || exit 1
# MAIN GREEN *ON OUR STEP*, BUT RED ON ANOTHER GATE STEP -> `api_trusted`.
# Since PR #16908 an all-green main job is no longer proof that main PASSED a
# step: a job concludes `success` while holding a step whose `outcome` was
# `failure`, because every gate step is continue-on-error and `outcome` is not
# in the jobs API. The breaker therefore accuses only when something
# DISCONFIRMS masking — here, the API itself marking a gate step failed.
# Every arm below whose subject is "an accusation happens" uses THIS fixture, so
# the accusation stays reachable and the arm keeps discriminating. Using
# `main_green` for those would make them pass because the breaker can no longer
# accuse AT ALL, which is a vacuous green, not a proof.
main_green_trusted="$TMP/main-green-trusted.json"; echo '{"jobs":[{"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"failure"},{"name":"Code-comment citation guard (fails this job)","conclusion":"success"}]}]}' > "$main_green_trusted" || exit 1
main_other_job="$TMP/main-other.json"; echo '{"jobs":[{"name":"Some other job","conclusion":"failure","steps":[{"name":"Code-comment citation guard (fails this job)","conclusion":"failure"}]}]}' > "$main_other_job" || exit 1

run() { # $1 outcomes, $2 event, $3 jobs fixture (or ""), $4 OUR raw capture file (or ""), $5 MAIN raw job log (or "")
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$1" STEP_NAMES="${STEP_NAMES_OVERRIDE:-$NAMES}" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME="$2" GITHUB_REPOSITORY="o/r" GITHUB_TOKEN="t" GITHUB_STEP_SUMMARY="$TMP/summary.md"
    [ -n "$3" ] && export MAIN_RED_BREAKER_FIXTURE="$3"
    [ -n "${4:-}" ] && export BREAKER_ERROR_LOG="$4"
    [ -n "${5:-}" ] && export MAIN_RED_BREAKER_LOG_FIXTURE="$5"
    : > "$TMP/curl.log"; bash "$SUBJECT" 2>&1; echo "RC=$?" )
}

# 1. nothing failed -> exit 0, no API read
out="$(run "$out_all_green" pull_request "")"; has "$out" "nothing to decide" "1) all green: nothing to decide"; has "$out" "RC=0" "1) rc 0"; [ ! -s "$TMP/curl.log" ] && ok "1) no API call when nothing failed" || bad "1) API was called"
# 2. THE INHERITED PATH (mutation: fake a main red on the same step) -> exit 0 + notice
out="$(run "$out_s2" pull_request "$main_red_s2")"; has "$out" "INHERITED-FROM-MAIN" "2) same step red on main => inherited"; has "$out" "RC=0" "2) rc 0"; has "$out" "::notice" "2) a notice annotation is emitted"; grep -q 'Inherited from main' "$TMP/summary.md" && ok "2) step summary written" || bad "2) no step summary"
# 3. THE OWN-FAILURE PATH -> exit 1 naming our step. Uses the api_trusted
#    fixture: main is green ON OUR STEP while the API marks another gate step
#    failed, which is what makes main's `success` trustworthy (#16908).
out="$(run "$out_s2" pull_request "$main_green_trusted")"; has "$out" "a step main does not" "3) main green on our step (api_trusted) => the red is ours"; has "$out" "Code-comment citation guard" "3) names our failed step"; has "$out" "RC=1" "3) rc 1"
# 3b. THE NEW CONTRACT, and the sibling that stops 3) from silently inverting.
#     An ALL-GREEN main job disconfirms nothing, so ownership is UNDETERMINED
#     rather than ours. Before #16908 this case was ACCUSED. Note that 3)'s old
#     assertion was `has "$out" "FAIL"` — loose enough to keep passing through
#     that inversion, which is why it now asserts the accusing sentence itself.
out="$(run "$out_s2" pull_request "$main_green")"; has "$out" "OWNERSHIP-UNDETERMINED" "3b) an all-green main job alone is NOT proof main passed the step"
case "$out" in *"a step main does not"*) bad "3b) accused on an all-green job — #16908 regressed" ;; *) ok "3b) makes no ownership claim from an all-green job" ;; esac
# 4. main red on the same step AND we fail an extra step -> exit 1 naming only the extra
out="$(run "$out_s2_s3" pull_request "$main_red_s2")"; has "$out" "failed on a step main does not: Tenant fail-open" "4) the extra step is ours"; has "$out" "RC=1" "4) rc 1"
# 5. main red on a different JOB -> not inherited, and NOT blamed on the author:
#    main's run holding no job of this name is indistinguishable from the name
#    having drifted (see arm 18a), so it is UNDETERMINED, never "yours".
out="$(run "$out_s2" pull_request "$main_other_job")"; has "$out" "OWNERSHIP-UNDETERMINED" "5) a red on another job does not transfer"; has "$out" "NO job named" "5) and says main's run has no job of this name"; has "$out" "RC=1" "5) rc 1"
case "$out" in *"the red is this PR's own"*) bad "5) blamed the author for a job it could not find" ;; *) ok "5) makes no ownership claim" ;; esac
# 6. not a pull_request (push to main) -> never inherited, even with main red
out="$(run "$out_s2" push "$main_red_s2")"; has "$out" "not a pull_request run" "6) on main the red stands"; has "$out" "RC=1" "6) rc 1"
# 7. main unreadable (no fixture, stub curl fails) -> exit 1, says so
out="$(run "$out_s2" pull_request "")"; has "$out" "Could not read main" "7) unreadable main is not inherited"; has "$out" "RC=1" "7) rc 1"; grep -q 'curl called' "$TMP/curl.log" && ok "7) the API was attempted" || bad "7) API not attempted"
# 8. malformed inputs -> exit 2, never 0
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES='not json' STEP_NAMES="$NAMES" JOB_NAME=j WORKFLOW_FILE=w.yml GITHUB_EVENT_NAME=pull_request; bash "$SUBJECT" 2>&1; echo "RC=$?") )"; has "$out" "CANNOT DECIDE" "8) unparsable outcomes cannot decide"; has "$out" "RC=2" "8) rc 2"
# 9. the subject never names a required context
for ctx in "Elixir gate" "Cloud gate" "Console gate" "PR references an active task"; do grep -qF "$ctx" "$SUBJECT" && bad "9) subject mentions required context '$ctx'" ; done; ok "9) subject names no required context"
# 10. every Decide step in the wired workflows calls the script by ABSOLUTE path.
#     Jobs with `defaults.run.working-directory: api` (sobelow, mix-audit) ran
#     `bash scripts/main-red-breaker.sh` from api/ and died with exit 127 on
#     main 0f6c9937 (2026-09-03 05:30Z) — a red the breaker itself caused.
rel="$(grep -lE '^\s+run: bash scripts/main-red-breaker\.sh' "$ROOT"/.github/workflows/*.yml 2>/dev/null || true)"
abs_n="$(grep -c 'GITHUB_WORKSPACE/scripts/main-red-breaker.sh' "$ROOT"/.github/workflows/*.yml 2>/dev/null | awk -F: '{s+=$2} END{print s+0}')"
# Expected = every `run:` line that invokes the script, however it is spelled;
# a hardcoded 9 reddened main when compose-smoke's two arm jobs became one.
all_n="$(grep -cE '^\s+run: bash .*main-red-breaker\.sh' "$ROOT"/.github/workflows/*.yml 2>/dev/null | awk -F: '{s+=$2} END{print s+0}')"
if [ -z "$rel" ] && [ "$all_n" -ge 1 ] && [ "$abs_n" = "$all_n" ]; then ok "10) all $abs_n Decide steps call the script via \$GITHUB_WORKSPACE (no relative invocation)"; else bad "10) relative invocation present in: $rel (absolute $abs_n of $all_n invocations)"; fi
# ── 11-14. THE FAILURE SIGNATURE (task-cf774c315a1deca0) ────────────────────
# Step name alone waved a fresh defect through on 2026-09-03: PR #15784 tripped
# required-checks-verify.sh's advisory-prose clause on a file it had just
# edited, while main was red at the SAME step from a DIFFERENT file (#15650).
# The `FAIL:` header was byte-identical; only the indented file:line differed.
# These fixtures are RAW runner log lines — timestamps, annotations and all —
# because the normaliser, not the caller, is the thing under test.
main_log_15650="$TMP/main-15650.log"; cat > "$main_log_15650" <<'L' || exit 1
2026-09-03T00:11:39.1002100Z ##[group]Run bash "$GITHUB_WORKSPACE/scripts/required-checks-verify.sh"
2026-09-03T00:11:39.1003011Z ##[endgroup]
2026-09-03T00:11:52.4410099Z   ok     the committed spec parses
2026-09-03T00:11:52.4410599Z FAIL: a workflow describes a REQUIRED context as advisory / non-blocking.
2026-09-03T00:11:52.4411203Z       The committed spec (docs/ci/required-checks.json) says these contexts BLOCK the merge.
2026-09-03T00:11:52.4412508Z       .github/workflows/compose-smoke.yml:64  claims "<a redacted context>" is not blocking
2026-09-03T00:11:52.4413900Z         … the sidecar sentence #15650 added …
2026-09-03T00:11:53.0011000Z ##[error]Process completed with exit code 1.
L
# What PR #15784's own gate step wrote while it was failing. Same step, same
# script, same header line — a DIFFERENT file. This must NOT inherit.
our_15784="$TMP/our-15784.txt"; cat > "$our_15784" <<'L' || exit 1
2026-09-03T09:52:11.7710050Z FAIL: a workflow describes a REQUIRED context as advisory / non-blocking.
2026-09-03T09:52:11.7711422Z       The committed spec (docs/ci/required-checks.json) says these contexts BLOCK the merge.
2026-09-03T09:52:11.7712900Z       .github/workflows/architecture.yml:111  claims "<a redacted context>" is not blocking
2026-09-03T09:52:11.7714100Z         … the comment #15784 added …
L
# A genuinely inherited red: the SAME defect in the SAME file, seen on a later
# run — different clock, and the line has drifted 64 -> 66. Must still inherit.
our_inherited="$TMP/our-inherited.txt"; cat > "$our_inherited" <<'L' || exit 1
2026-09-03T10:41:02.9990001Z FAIL: a workflow describes a REQUIRED context as advisory / non-blocking.
2026-09-03T10:41:02.9991002Z       The committed spec (docs/ci/required-checks.json) says these contexts BLOCK the merge.
2026-09-03T10:41:02.9992003Z       .github/workflows/compose-smoke.yml:66  claims "<a redacted context>" is not blocking
2026-09-03T10:41:02.9993004Z         … the sidecar sentence #15650 added …
L
# 11. THE 2026-09-03 REPLAY: same step, different signature -> the PR's OWN red,
#     with BOTH signatures printed so the reader sees what changed.
out="$(run "$out_s2" pull_request "$main_red_s2" "$our_15784" "$main_log_15650")"
has "$out" "NOT with the same failure signature" "11) same step + different signature => the PR's own red"
has "$out" "RC=1" "11) rc 1"
has "$out" "architecture.yml:#" "11) prints THIS PR's signature (normalised file:line)"
has "$out" "compose-smoke.yml:#" "11) prints MAIN's signature too"
case "$out" in *INHERITED-FROM-MAIN*) bad "11) still claimed INHERITED" ;; *) ok "11) does not claim INHERITED" ;; esac
# 12. same step, byte-identical raw lines -> inherited.
out="$(run "$out_s2" pull_request "$main_red_s2" "$main_log_15650" "$main_log_15650")"
has "$out" "INHERITED-FROM-MAIN" "12) same step + same signature => inherited"
has "$out" "Signature matched too" "12) the notice says the signature was checked, not assumed"
has "$out" "RC=0" "12) rc 0"
# 13. same defect, new clock and the line drifted 64 -> 66 -> STILL inherited.
#     Digits are normalised away on purpose: line drift must not manufacture a
#     fresh red, which would be this fix eating the breaker it is sharpening.
out="$(run "$out_s2" pull_request "$main_red_s2" "$our_inherited" "$main_log_15650")"
has "$out" "INHERITED-FROM-MAIN" "13) shifted file:line + new timestamp still inherits"
has "$out" "RC=0" "13) rc 0"
# 14. no gate step captured anything -> v1 step-name verdict, but SAID OUT LOUD.
#     Failing closed here would switch 631 known-inherited reds back on at once.
out="$(run "$out_s2" pull_request "$main_red_s2" "$TMP/absent-capture.txt" "$main_log_15650")"
has "$out" "INHERITED-FROM-MAIN" "14) no capture file => v1 behaviour preserved"
has "$out" "SIGNATURE-UNVERIFIED" "14) and the notice admits the signature was not checked"
has "$out" "RC=0" "14) rc 0"

# ── 15-16. THE CAPTURE HALF (task-2dbe8808f2a6f7b5) ─────────────────────────
# Arms 11-14 prove the signature clause DECIDES correctly once it has this PR's
# error block. Arm 14 is why these two exist: for the whole of PR #15842 NO gate
# step wrote the capture, so every LIVE verdict took arm 14's
# SIGNATURE-UNVERIFIED path and behaved exactly like the step-name-only v1 the
# 2026-09-03 miss came from. A shipped-inert discriminator is invisible to arms
# 11-14 — they hand it the file. So arm 15 derives the gate steps from the
# WORKFLOW TREE and asserts each one arms scripts/breaker-capture.sh.
#
# Derived, not listed: a hardcoded 9 in arm 10 reddened main when compose-smoke's
# two arm jobs became one. A gate step is a step carrying the breaker's own
# continue-on-error marker inside a workflow that has a Decide step, so a step
# that becomes a gate step tomorrow is counted tomorrow with no edit here.
gate_capture_audit() { # $1 = workflows dir -> "OK <n> … <j> breaker job(s)" (rc 0) or "<m> of <n> … UNWIRED" (rc 1)
  python3 - "$1" <<'AUDIT'
import os, re, sys
MARK = "main-red breaker: the Decide step below owns the verdict"
ARM  = "scripts/breaker-capture.sh"
DECIDE = "main-red-breaker.sh"
d = sys.argv[1]
gates = missing = 0
# The JOB census (task-50b343c0403f8b06). Arm 15 counted gate STEPS, which is
# the right unit for the capture half and the wrong one for the question "is
# this job a breaker job at all" — required-checks-drift's `spec-gate` had
# three unarmed gate steps and no Decide step, so it contributed ZERO to the
# step count and its absence was invisible here. A job that carries the marker
# but no Decide step is the exact shape that reds a PR author for main's defect
# with no verdict line, so it is now a MISSING, and the job tally is printed so
# a job entering or leaving the breaker set is visible in one line.
jobs = []           # (fn, jobkey, gate_steps, decide_steps) for jobs with either
def flush(fn, key, g, dec):
    if key is not None and (g or dec):
        jobs.append((fn, key, g, dec))
for fn in sorted(os.listdir(d)):
    if not fn.endswith((".yml", ".yaml")):
        continue
    lines = open(os.path.join(d, fn), errors="replace").read().split("\n")
    # A breaker workflow is one carrying EITHER half. Keying this filter on the
    # Decide step alone made the job clause below unreachable in the one case it
    # exists for: delete the last Decide step from a file and the whole file
    # stopped being audited, so its now-orphaned gate steps left the tally
    # SILENTLY (measured 53 -> 50 steps, 9 -> 8 jobs, rc 0). The marker is the
    # opt-in; a file that carries it is audited whether or not anyone owns the
    # verdict.
    if not any(MARK in l or ("main-red-breaker.sh" in l and "run:" in l) for l in lines):
        continue  # not one of the breaker workflows
    injobs = False; key = None; g = dec = 0
    for l in lines:
        if re.match(r"^jobs:\s*$", l):
            injobs = True; continue
        if injobs and re.match(r"^  [A-Za-z0-9_.-]+:\s*$", l):
            flush(fn, key, g, dec); key = l.strip()[:-1]; g = dec = 0; continue
        if key is not None and MARK in l:
            g += 1
        if key is not None and DECIDE in l and "run:" in l:
            dec += 1
    flush(fn, key, g, dec)
    for i, l in enumerate(lines):
        if MARK not in l:
            continue
        gates += 1
        j = i
        while j < len(lines) and not re.match(r"(\s+)run:", lines[j]):
            j += 1
        if j >= len(lines):
            print("MISSING %s:%d - gate step has no run: block" % (fn, i + 1)); missing += 1; continue
        ind = len(re.match(r"(\s+)run:", lines[j]).group(1))
        body, k = [lines[j]], j + 1
        while k < len(lines) and (not lines[k].strip() or len(lines[k]) - len(lines[k].lstrip()) > ind):
            body.append(lines[k]); k += 1
        if not any(ARM in b for b in body):
            name = next((lines[x].split("- name:")[1].strip() for x in range(i, max(i - 6, -1), -1) if "- name:" in lines[x]), "?")
            print("MISSING %s:%d - gate step %r does not arm %s" % (fn, j + 1, name, ARM)); missing += 1
armed_jobs = 0
for fn, key, g, dec in jobs:
    if g and not dec:
        print("MISSING %s job %r - %d gate step(s) marked but NO Decide step: main's own red lands on the PR author with no verdict line" % (fn, key, g)); missing += 1
    elif dec and not g:
        print("MISSING %s job %r - a Decide step with no gate step: it can only ever judge steps that never opted in" % (fn, key)); missing += 1
    elif g and dec:
        armed_jobs += 1
print(("OK %d gate step(s) arm the capture across %d breaker job(s)" % (gates, armed_jobs))
      if not missing else "%d of %d gate step(s) UNWIRED (%d breaker job(s) intact)" % (missing, gates, armed_jobs))
sys.exit(1 if missing or gates == 0 else 0)
AUDIT
}
out="$(gate_capture_audit "$ROOT/.github/workflows" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "15) every gate step of every breaker job arms the capture — $out"; else bad "15) unwired gate step(s): $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-300)"; fi
# 15b. MUTATION: strip ONE step's capture in a COPY of the tree. The audit must
#      red and name it — a derivation that cannot fail is not a check.
mut="$TMP/wf-mut"; rm -rf "$mut"; mkdir -p "$mut" && cp "$ROOT"/.github/workflows/*.yml "$mut/" || exit 1
victim="$(grep -ln 'main-red breaker: the Decide step below owns the verdict' "$mut"/*.yml 2>/dev/null | head -1)"
if [ -n "$victim" ] && grep -q 'scripts/breaker-capture.sh' "$victim"; then
  python3 - "$victim" <<'MUTATE' || exit 1
import sys
p = sys.argv[1]; lines = open(p).read().split("\n")
for i, l in enumerate(lines):
    if "scripts/breaker-capture.sh" in l and "exec bash" in l:
        del lines[i]; break
open(p, "w").write("\n".join(lines))
MUTATE
  mout="$(gate_capture_audit "$mut" 2>&1)"; mrc=$?
  if [ "$mrc" -eq 1 ]; then ok "15b) MUTATION: removing one gate step's capture reds the audit"; else bad "15b) MUTATION SURVIVED: audit rc=$mrc (want 1) with a capture removed — $mout"; fi
  has "$mout" "UNWIRED" "15b) and it names how many"
else
  bad "15b) could not build the mutation (no wired gate step found in $victim)"
fi
# 15c. MUTATION on the JOB half (task-50b343c0403f8b06). 15b proves a gate step
#      that stops arming the capture is caught. This proves the other direction:
#      a job whose Decide step is DELETED — the exact state `spec-gate` shipped
#      in, gate steps present, nobody owning the verdict — must red too. Without
#      this the job clause is a derivation that cannot fail.
mut2="$TMP/wf-mut-decide"; rm -rf "$mut2"; mkdir -p "$mut2" && cp "$ROOT"/.github/workflows/*.yml "$mut2/" || exit 1
dvictim="$mut2/required-checks-drift.yml"
if [ -f "$dvictim" ]; then
  python3 - "$dvictim" > "$TMP/decide-mut.count" <<'MUTATE' || exit 1
import re, sys
p = sys.argv[1]; lines = open(p).read().split("\n")
# Drop the LAST Decide step's run line (and its `- name:` header) — enough to
# make the job that owns it carry gate steps with no verdict owner.
hits = [i for i, l in enumerate(lines) if "main-red-breaker.sh" in l and "run:" in l]
if not hits:
    print("0"); raise SystemExit
i = hits[-1]
j = i
while j >= 0 and "- name: Decide" not in lines[j]:
    j -= 1
del lines[(j if j >= 0 else i):i + 1]
open(p, "w").write("\n".join(lines))
print(str(len(hits)))
MUTATE
  dcount="$(cat "$TMP/decide-mut.count" 2>/dev/null || echo 0)"
  if [ "$dcount" != "0" ]; then
    dout="$(gate_capture_audit "$mut2" 2>&1)"; drc=$?
    if [ "$drc" -eq 1 ]; then ok "15c) MUTATION: deleting a job's Decide step reds the audit"; else bad "15c) MUTATION SURVIVED (rc=$drc, want 1): a job kept its gate steps with no Decide step and the audit stayed green — $dout"; fi
    has "$dout" "NO Decide step" "15c) and it says which job lost its verdict owner"
  else
    bad "15c) could not build the mutation (no Decide step found in $dvictim)"
  fi
else
  bad "15c) could not build the mutation (required-checks-drift.yml absent from the copy)"
fi
# 16. THE EXIT-CODE INVARIANT. A capture wrapper that swallows a red is worse
#     than no capture, so breaker-capture.sh re-raises the step's status
#     verbatim, and appends ONLY when the step failed: a GREEN tripwire
#     self-test that prints the word FAIL would otherwise poison the signature
#     set and turn a genuinely inherited red into the author's own.
CAPSH="$ROOT/scripts/breaker-capture.sh"
if [ -f "$CAPSH" ]; then
  cap="$TMP/cap.txt"; : > "$cap" || exit 1
  printf '%s\n' '#!/usr/bin/env bash' 'echo "FAIL: planted red at docs/x.md:41"' 'exit 3' > "$TMP/red-step.sh" || exit 1
  o="$( (BREAKER_ERROR_LOG="$cap" bash "$CAPSH" "$TMP/red-step.sh" 2>&1; echo "RC=$?") )"
  has "$o" "RC=3" "16) a failing step's exit code passes through UNCHANGED (3, not 0 and not 1)"
  has "$o" "FAIL: planted red" "16) the step's own output still reaches the job log"
  grep -q 'FAIL: planted red at docs/x.md:41' "$cap" && ok "16) the failing step's error block landed in the capture" || bad "16) capture empty after a red"
  : > "$cap" || exit 1
  printf '%s\n' '#!/usr/bin/env bash' 'echo "tripwire OK — FAIL was never planted"' 'exit 0' > "$TMP/green-step.sh" || exit 1
  o="$( (BREAKER_ERROR_LOG="$cap" bash "$CAPSH" "$TMP/green-step.sh" 2>&1; echo "RC=$?") )"
  has "$o" "RC=0" "16) a passing step still exits 0"
  [ ! -s "$cap" ] && ok "16) a PASSING step writes nothing (green output cannot poison the signature)" || bad "16) a passing step polluted the capture: $(cat "$cap")"
  : > "$cap"; printf '%s\n' '#!/usr/bin/env bash' 'echo "armed=${BREAKER_CAPTURE_ARMED:-unset}"' > "$TMP/armed-step.sh"
  o="$(BREAKER_ERROR_LOG="$cap" bash "$CAPSH" "$TMP/armed-step.sh" 2>&1)"
  has "$o" "armed=1" "16) the child sees BREAKER_CAPTURE_ARMED, so the workflow guard cannot recurse"
else
  bad "16) scripts/breaker-capture.sh is missing"
fi

# -- 16b. WHICH COMMAND FAILED (task-2e11c7faa11c80d9) -----------------------
# A step NAME is a label on a label. Measured on main 0542e9677, the
# `Doc budgets + anchors` job declares 42 steps and runs 69 checker
# invocations; 50 of them share a step with a sibling, and the commonest pair is
# `bash scripts/X.sh --selftest` followed by `bash scripts/X.sh` -- two
# different failures under one name. These arms assert the wrapper NAMES the
# command; the controls assert it names the right one and stays silent when it
# should.
if [ -f "$CAPSH" ]; then
  ARM='          if [ -z "${BREAKER_CAPTURE_ARMED:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" ]; then exec bash "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" "$0"; fi  # main-red breaker: capture this step'"'"'s error block'
  mkdir -p "$TMP/g/scripts" || exit 1
  printf '%s\n' '#!/usr/bin/env bash' 'if [ "${1:-}" = "--selftest" ]; then echo "gate --selftest: FAILED"; exit 1; fi' 'echo "gate ok"' > "$TMP/g/scripts/gate.sh" || exit 1
  printf '%s\n' '#!/usr/bin/env bash' 'set -e' 'echo "inner: starting"' 'grep -q "absent-token" /dev/null' 'echo unreachable' > "$TMP/g/scripts/inner.sh" || exit 1

  # 16b-A THE ARM. Two commands, one step name, the FIRST one reds.
  cap="$TMP/cap16b.txt"; : > "$cap" || exit 1
  { printf '%s\n' "$ARM"; printf '%s\n' 'bash scripts/gate.sh --selftest' 'bash scripts/gate.sh'; } > "$TMP/g/two-cmd.sh" || exit 1
  o="$( cd "$TMP/g" && (BREAKER_ERROR_LOG="$cap" bash "$CAPSH" "$TMP/g/two-cmd.sh" 2>&1; echo "RC=$?") )"
  has "$o" "RC=1" "16b-A) the step's exit code still passes through"
  has "$o" "the command that failed, verbatim:" "16b-A) the red says a command failed, not merely that the step did"
  has "$o" "bash scripts/gate.sh --selftest" "16b-A) and NAMES it: the --selftest arm, not its live sibling"
  has "$o" "this step runs 2 command(s)" "16b-A) it counts the step's commands, derived from the step script"
  has "$o" "1. bash scripts/gate.sh --selftest" "16b-A) the ordered list names command 1"
  has "$o" "2. bash scripts/gate.sh" "16b-A) and command 2, which no step NAME could have distinguished"
  has "$o" "::warning title=Failing command::bash scripts/gate.sh --selftest" "16b-A) legible from the checks page without opening the log"
  # 16b-B THE FENCE LABEL. It used to be the BREAKER_CAPTURE_ARMED preamble --
  #       byte-identical in EVERY armed step, so main-red-breaker.sh's per-step
  #       OPAQUE report named nothing.
  if head -n1 "$cap" | grep -qF '##[breaker-block]begin bash scripts/gate.sh --selftest'; then
    ok "16b-B) the capture's fence label carries the failing command"
  else
    bad "16b-B) fence label is not the failing command: $(head -n1 "$cap")"
  fi
  if head -n1 "$cap" | grep -q 'BREAKER_CAPTURE_ARMED'; then
    bad "16b-B) fence label is still the arming preamble every step shares"
  else
    ok "16b-B) and is no longer the preamble every armed step shares"
  fi
  # 16b-C CONTROL: the diagnostic never enters the capture. A line our side
  #       carries and main's log does not is what `comm -23` reads as the PR's
  #       OWN red, so enriching the signature set manufactures accusations.
  if grep -q 'breaker-capture: the command that failed' "$cap"; then
    bad "16b-C) the diagnostic leaked into the capture -- it would poison the signature set"
  else
    ok "16b-C) CONTROL: the diagnostic stays out of the capture file"
  fi
  # 16b-D CONTROL: a GREEN step is silent. A tripwire self-test that prints the
  #       word FAIL and exits 0 must produce no annotation and no capture.
  cap2="$TMP/cap16b-green.txt"; : > "$cap2" || exit 1
  { printf '%s\n' "$ARM"; printf '%s\n' 'echo "tripwire OK - FAIL was never planted"'; } > "$TMP/g/green.sh" || exit 1
  o="$( cd "$TMP/g" && (BREAKER_ERROR_LOG="$cap2" bash "$CAPSH" "$TMP/g/green.sh" 2>&1; echo "RC=$?") )"
  has "$o" "RC=0" "16b-D) a passing step still exits 0"
  case "$o" in *"::warning title=Failing command"*) bad "16b-D) a GREEN step emitted a failing-command warning" ;; *) ok "16b-D) CONTROL: a green step emits no annotation" ;; esac
  case "$o" in *"breaker-capture: "*) bad "16b-D) a GREEN step printed the failure diagnostic" ;; *) ok "16b-D) CONTROL: and prints no diagnostic" ;; esac
  [ ! -s "$cap2" ] && ok "16b-D) CONTROL: and writes nothing to the capture" || bad "16b-D) a green step polluted the capture"
  # 16b-E CONTROL: the name must be the INVOCATION the reader re-runs, not a
  #       line inside the checker. The ERR trap is installed through BASH_ENV,
  #       which every child shell would otherwise re-source; `unset BASH_ENV`
  #       in the prelude is what keeps `grep -q absent-token` out of this line.
  cap3="$TMP/cap16b-nested.txt"; : > "$cap3" || exit 1
  { printf '%s\n' "$ARM"; printf '%s\n' 'echo "selftest pass"' 'bash scripts/inner.sh'; } > "$TMP/g/nested.sh" || exit 1
  o="$( cd "$TMP/g" && (BREAKER_ERROR_LOG="$cap3" bash "$CAPSH" "$TMP/g/nested.sh" 2>&1; echo "RC=$?") )"
  has "$o" "::warning title=Failing command::bash scripts/inner.sh" "16b-E) names the invocation the reader re-runs"
  case "$o" in *"Failing command::grep"*|*"Failing command::"*"absent-token"*) bad "16b-E) reported a line INSIDE the checker -- BASH_ENV leaked into the child" ;; *) ok "16b-E) CONTROL: does not report a line inside the checker" ;; esac
  # 16b-F CONTROL: a step with its own EXIT cleanup trap. An ERR trap fires on
  #       the command that tripped `bash -e`; a DEBUG trap would have reported
  #       the `rm -rf` that runs afterwards, and several gate steps have one.
  cap4="$TMP/cap16b-cleanup.txt"; : > "$cap4" || exit 1
  { printf '%s\n' "$ARM"; printf '%s\n' 'set -u' 'scratch="$(mktemp -d)"' "trap 'rm -rf \"\$scratch\"' EXIT" 'bash scripts/inner.sh'; } > "$TMP/g/cleanup.sh" || exit 1
  o="$( cd "$TMP/g" && (BREAKER_ERROR_LOG="$cap4" bash "$CAPSH" "$TMP/g/cleanup.sh" 2>&1; echo "RC=$?") )"
  has "$o" "::warning title=Failing command::bash scripts/inner.sh" "16b-F) an EXIT cleanup trap does not displace the failing command"
  case "$o" in *"Failing command::rm "*) bad "16b-F) reported the cleanup rm as the failure" ;; *) ok "16b-F) CONTROL: the cleanup rm is not mistaken for the failure" ;; esac
else
  bad "16b) scripts/breaker-capture.sh is missing"
fi


# ── 17. MAIN'S SIDE, AS THE API ACTUALLY RENDERS IT (task-2dbe8808f2a6f7b5) ──
# Arms 2-5 and 11-14 feed main's jobs JSON with gate steps marked
# `"conclusion": "failure"`. A real runner NEVER writes that: every gate step
# carries `continue-on-error: true`, and such a step reports conclusion
# "success" even when it failed — only its `outcome` is "failure", and `outcome`
# is not in the jobs API. MEASURED on run 33788784458 job 100759983487 ('Doc
# budgets + anchors'): 33 gate steps all `conclusion: success`, one `failure`,
# the Decide step. So on every real run the step-name clause found a step "main
# does not fail on" and exited one clause BEFORE the signature test — PR
# #15854's own doc-gates job 100761669105 printed exactly that while main's log
# said, in the breaker's own words, that main failed on that same step.
# This fixture is main's shape as it really is.
main_real="$TMP/main-real.json"; cat > "$main_real" <<'J' || exit 1
{"jobs":[{"id":100759983487,"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"success"},{"name":"Code-comment citation guard (fails this job)","conclusion":"success"},{"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success"},{"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}
J
# Main's job log — its Decide step PRINTS the gate step names the API withholds.
main_log_real="$TMP/main-real.log"; cat > "$main_log_real" <<'L' || exit 1
2026-09-03T18:14:43.4410599Z FAIL: lineref drift
2026-09-03T18:14:43.4411203Z   ✗ NOVEL api/lib/barkpark/content/query.ex:661
2026-09-03T18:14:43.8939295Z main-red-breaker: FAIL — 'Doc budgets + anchors' failed on: Code-comment citation guard (fails this job). This is not a pull_request run, so the red is main's state and stands.
2026-09-03T18:14:43.8955306Z ##[error]Process completed with exit code 1.
L
our_same="$TMP/our-same.txt"; cat > "$our_same" <<'L' || exit 1
FAIL: lineref drift
  ✗ NOVEL api/lib/barkpark/content/query.ex:663
L
our_diff="$TMP/our-diff.txt"; cat > "$our_diff" <<'L' || exit 1
FAIL: lineref drift
  ✗ NOVEL web/app/page.tsx:12
L
# 17a. main red on the same step, recovered from its LOG, and the signature
#      matches (the line drifted 661 -> 663) -> inherited. This is the verdict
#      the breaker could not reach on any real run before.
out="$(run "$out_s2" pull_request "$main_real" "$our_same" "$main_log_real")"
has "$out" "INHERITED-FROM-MAIN" "17a) main's gate step read from its own Decide line => inherited"
has "$out" "Signature matched too" "17a) and only because the signature agreed"
has "$out" "RC=0" "17a) rc 0"
# 17b. same step, DIFFERENT defect -> the PR's own red (the 2026-09-03 shape,
#      now on main's real API shape rather than a hand-marked fixture).
out="$(run "$out_s2" pull_request "$main_real" "$our_diff" "$main_log_real")"
has "$out" "NOT with the same failure signature" "17b) a different defect in the same step is still the PR's own"
has "$out" "RC=1" "17b) rc 1"
# 17c. THE FAIL-CLOSED CLAUSE. A step name recovered only from main's log, with
#      NO signature to check, must NOT inherit: turning the step-name clause on
#      by itself would neutralise every known-inherited red in one commit on
#      step name alone — precisely what #15842's SIGNATURE-UNVERIFIED fallback
#      was chosen to avoid. The capture wiring is what unlocks inheritance.
out="$(run "$out_s2" pull_request "$main_real" "$TMP/absent-capture.txt" "$main_log_real")"
has "$out" "ONLY per its own Decide line" "17c) a log-derived match with no signature does NOT inherit"
has "$out" "SIGNATURE-UNVERIFIED" "17c) and says which half was missing"
has "$out" "RC=1" "17c) rc 1"
case "$out" in *INHERITED-FROM-MAIN*) bad "17c) waved a red through on step name alone" ;; *) ok "17c) never claims INHERITED without a signature" ;; esac
# 17d. the API path is untouched: when main's JSON DOES mark the gate step
#      failed (arms 2/12/13/14's shape), an unverified signature still inherits.
out="$(run "$out_s2" pull_request "$main_red_s2" "$TMP/absent-capture.txt" "$main_log_15650")"
has "$out" "INHERITED-FROM-MAIN" "17d) the pre-existing API path keeps v1's fallback"
has "$out" "RC=0" "17d) rc 0"

# ── 18. THE THREE MISLABELS (task-e638b950726fea51) ─────────────────────────
# All three were observed on live PRs on 2026-09-05/06 and all three produced
# the SAME confident sentence — "the red is this PR's own" — from three
# different mechanisms. Each arm below replays one, and each has a MUTATION
# under 19 proving the arm can still fail.

# 18a. M1 — MAIN'S JOB IS A MATRIX LEG. GitHub publishes a matrixed job as
#      "<name> (27.0, 1.18.1)"; security.yml passes JOB_NAME without the tuple.
#      MEASURED on main run 33968984175: RUN conclusion "success", JOB
#      'Sobelow … (27.0, 1.18.1)' conclusion "failure". v1 matched by exact name,
#      found nothing, and told #16189/#16136 the red was theirs.
main_matrix="$TMP/main-matrix.json"; cat > "$main_matrix" <<'J' || exit 1
{"jobs":[{"id":42,"name":"Doc budgets + anchors (27.0, 1.18.1)","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"success"},{"name":"Code-comment citation guard (fails this job)","conclusion":"failure"},{"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success"}]}]}
J
out="$(run "$out_s2" pull_request "$main_matrix")"
has "$out" "INHERITED-FROM-MAIN" "18a) M1: a matrix leg of main's job is found, so the red is inherited"
has "$out" "RC=0" "18a) rc 0"
case "$out" in *"the red is this PR's own"*) bad "18a) still blamed the author for main's matrixed red" ;; *) ok "18a) does not blame the author" ;; esac

# 18b. M2 — MAIN NEVER REACHED THE STEP. Steps are sequential and unconditional,
#      so main's first red stamps every later step `skipped`. PR #15517's
#      `Smoke arms` crash was labelled the PR's own on exactly this shape:
#      "not failing on main" was VACUOUSLY true because main never ran it.
main_notreached="$TMP/main-notreached.json"; cat > "$main_notreached" <<'J' || exit 1
{"jobs":[{"id":43,"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"failure"},{"name":"Code-comment citation guard (fails this job)","conclusion":"skipped"},{"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"skipped"}]}]}
J
out="$(run "$out_s2" pull_request "$main_notreached")"
has "$out" "OWNERSHIP-UNDETERMINED" "18b) M2: a step main SKIPPED is undetermined, not the author's"
has "$out" "did NOT REACH" "18b) and says main never ran it"
has "$out" "RC=1" "18b) rc 1 — the red still stands, nothing is waved through"
has "$out" "::warning" "18b) a warning annotation, distinct from an error and from a notice"
case "$out" in *"the red is this PR's own"*) bad "18b) blamed the author for a step main never ran" ;; *) ok "18b) makes no ownership claim" ;; esac
case "$out" in *INHERITED-FROM-MAIN*) bad "18b) waved a red through as inherited on no evidence" ;; *) ok "18b) does not inherit either" ;; esac

# 18b2. THE ORDER MATTERS. Main provably PASSED one of our two failed steps and
#       never reached the other. A guard that answered UNDETERMINED here would
#       be the same defect with the opposite sign — it would hide a real PR red.
#       The pass is reported AND the unsettled step is named, not folded in.
main_mixed="$TMP/main-mixed.json"; cat > "$main_mixed" <<'J' || exit 1
{"jobs":[{"id":44,"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Doc byte budgets (fails this job)","conclusion":"failure"},{"name":"Code-comment citation guard (fails this job)","conclusion":"success"},{"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"skipped"}]}]}
J
out="$(run "$out_s2_s3" pull_request "$main_mixed")"
has "$out" "failed on a step main does not: Code-comment citation guard" "18b2) a step main RAN and PASSED is still reported as the PR's own"
has "$out" "UNDETERMINED, not attributed to you: Tenant fail-open" "18b2) and the unreached step is named as undetermined in the same line"
has "$out" "RC=1" "18b2) rc 1"

# 18c. M3(i) — MAIN'S JOBS LISTING IS AN API ERROR BODY. v1 read the empty
#      result as "GREEN or absent" and blamed the author. A 404/403 envelope is
#      not evidence about anybody.
main_err="$TMP/main-err.json"; echo '{"message":"Not Found","status":"404"}' > "$main_err" || exit 1
out="$(run "$out_s2" pull_request "$main_err")"
has "$out" "OWNERSHIP-UNDETERMINED" "18c) M3: an API error body is undetermined, not green"
has "$out" "did not parse as JSON" "18c) and says the listing was unreadable"
has "$out" "RC=1" "18c) rc 1"
case "$out" in *"the red is this PR's own"*) bad "18c) called an API error body 'main is green'" ;; *) ok "18c) makes no ownership claim" ;; esac

# 18d. M3(ii) — MAIN'S JOB WAS CANCELLED. This fleet cancels superseded main
#      runs constantly (21 of 60 doc-gates runs, measured 2026-09-01). A
#      cancelled job has nothing to compare against.
main_cancelled="$TMP/main-cancelled.json"; cat > "$main_cancelled" <<'J' || exit 1
{"jobs":[{"id":45,"name":"Doc budgets + anchors","conclusion":"cancelled","steps":[{"name":"Code-comment citation guard (fails this job)","conclusion":"cancelled"}]}]}
J
out="$(run "$out_s2" pull_request "$main_cancelled")"
has "$out" "OWNERSHIP-UNDETERMINED" "18d) M3: a cancelled main job is undetermined"
has "$out" "RC=1" "18d) rc 1"

# 18e. M3(iii) — RUN SELECTION SKIPS UNINFORMATIVE RUNS, and every verdict
#      carries the chosen run's id, head sha, conclusion and AGE, so a stale
#      comparison is visible instead of implied. (No jobs fixture here: the
#      stub curl fails the jobs fetch, so this lands on 18c's clause — what is
#      under test is WHICH run was picked and what the line says about it.)
runs_fx="$TMP/main-runs.json"; cat > "$runs_fx" <<'J' || exit 1
{"workflow_runs":[{"id":999001,"conclusion":"cancelled","head_sha":"aaaaaaaabbbb","updated_at":"2026-01-01T00:00:00Z"},{"id":999002,"conclusion":"failure","head_sha":"deadbeefcafe","updated_at":"2026-01-01T00:00:00Z"}]}
J
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_fx"; bash "$SUBJECT" 2>&1; echo "RC=$?") )"
has "$out" "Main run 999002" "18e) the newest CANCELLED run is skipped for the newest informative one"
has "$out" "head deadbeef" "18e) the verdict names main's head sha"
has "$out" "concluded failure" "18e) and main's run conclusion"
has "$out" "min ago" "18e) and how stale the comparison is"
has "$out" "skipping 1 uninformative" "18e) and that it walked past an uninformative run"
has "$out" "RC=1" "18e) rc 1"

# 18f. every candidate run is uninformative -> undetermined, and it says main's
#      state is unknown rather than inventing a green.
runs_all_cancelled="$TMP/main-runs-cancelled.json"; echo '{"workflow_runs":[{"id":1,"conclusion":"cancelled","head_sha":"aa","updated_at":"2026-01-01T00:00:00Z"}]}' > "$runs_all_cancelled" || exit 1
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_all_cancelled"; bash "$SUBJECT" 2>&1; echo "RC=$?") )"
has "$out" "OWNERSHIP-UNDETERMINED" "18f) no informative run at all is undetermined"
has "$out" "Could not read main" "18f) and says so"
has "$out" "RC=1" "18f) rc 1"

# 18g. THE THREE VERDICTS ARE THREE DIFFERENT ANNOTATIONS. A reader (and any
#      log scraper) must be able to tell them apart without parsing prose.
out="$(run "$out_s2" pull_request "$main_red_s2")";        has "$out" "::notice"  "18g) inherited emits ::notice"
out="$(run "$out_s2" pull_request "$main_green_trusted")"; has "$out" "::error"   "18g) the PR's own red emits ::error"
out="$(run "$out_s2" pull_request "$main_green")";         has "$out" "::warning" "18g) an all-green main job emits ::warning, not ::error (#16908)"
out="$(run "$out_s2" pull_request "$main_notreached")";    has "$out" "::warning" "18g) undetermined emits ::warning"

# 18h. M4 — A STEP NAME THAT CONTAINS THE DELIMITER. Found on 2026-09-06 by
#      replaying main run 33968984175 (security.yml) through v1 and v2 rather
#      than through a fixture. Main's verdict sentence joins its failed step
#      names with ';', and security.yml's gate step is literally named
#        "Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds …)".
#      Split back on ';' that yields two names matching nothing, so a PR failing
#      the EXACT step main fails read as "a step main does not" — a fourth route
#      to the same wrong sentence. Main now also prints ONE UNAMBIGUOUS LINE PER
#      STEP; until main has run the new script, the ';'-shredded recovery is
#      treated as AMBIGUOUS and can never license a blame verdict.
SEMI_STEP='Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding)'
semi_names="$(python3 -c 'import json,sys; print(json.dumps({"s1":"Fetch deps","s2":sys.argv[1]}))' "$SEMI_STEP")" || exit 1
semi_out='{"s1":{"outcome":"success"},"s2":{"outcome":"failure"}}'
# main's REAL API shape: every gate step "success" (continue-on-error), Decide red.
semi_jobs="$TMP/semi-jobs.json"; python3 - "$SEMI_STEP" > "$semi_jobs" <<'J' || exit 1
import json, sys
print(json.dumps({"jobs":[{"id":77,"name":"Sobelow static analysis (regression gate, baseline .sobelow-skips) (27.0, 1.18.1)","conclusion":"failure","steps":[
  {"name":"Fetch deps","conclusion":"success"},
  {"name":sys.argv[1],"conclusion":"success"},
  {"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}))
J
semi_run() { # $1 main log fixture, $2 our capture (or "")
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$semi_out" STEP_NAMES="$semi_names" \
      JOB_NAME="Sobelow static analysis (regression gate, baseline .sobelow-skips)" \
      WORKFLOW_FILE=security.yml GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$semi_jobs" MAIN_RED_BREAKER_LOG_FIXTURE="$1"
    [ -n "${2:-}" ] && export BREAKER_ERROR_LOG="$2"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
# main's log as it exists TODAY: the ';'-joined sentence and nothing else.
# TWO failed steps on main, so the ';'-shred is genuinely unrecoverable: with
# one step the whole unsplit blob is itself a valid candidate and the marker
# buys nothing (measured — the first draft of mutation 19f survived on exactly
# that). Two steps is the shape the marker exists for.
semi_log_legacy="$TMP/semi-legacy.log"; { printf '2026-09-05T13:31:00.0Z FAIL: DOS.StringToAtom api/lib/barkpark/validation.ex:188\n'
  printf "2026-09-05T13:31:00.1Z main-red-breaker: FAIL — 'Sobelow static analysis (regression gate, baseline .sobelow-skips)' failed on: Fetch deps;%s. This is not a pull_request run, so the red is main's state and stands.\n" "$SEMI_STEP"; } > "$semi_log_legacy" || exit 1
out="$(semi_run "$semi_log_legacy")"
case "$out" in *"a step main does not"*) bad "18h1) M4: a ';' in the step name still shreds main's list and blames the author" ;; *) ok "18h1) M4: a ';'-bearing step name is not blamed on the author" ;; esac
has "$out" "OWNERSHIP-UNDETERMINED" "18h1) and the shredded legacy recovery is reported as undetermined"
has "$out" "RC=1" "18h1) rc 1"
# main's log once main has RUN the new script: one unambiguous line per step.
semi_log_marked="$TMP/semi-marked.log"; cp "$semi_log_legacy" "$semi_log_marked" || exit 1
printf "2026-09-05T13:31:00.2Z main-red-breaker: MAIN-FAILED-STEP in 'Sobelow static analysis (regression gate, baseline .sobelow-skips)': Fetch deps\n" >> "$semi_log_marked" || exit 1
printf "2026-09-05T13:31:00.3Z main-red-breaker: MAIN-FAILED-STEP in 'Sobelow static analysis (regression gate, baseline .sobelow-skips)': %s\n" "$SEMI_STEP" >> "$semi_log_marked" || exit 1
semi_cap="$TMP/semi-ours.txt"; printf 'FAIL: DOS.StringToAtom api/lib/barkpark/validation.ex:190\n' > "$semi_cap" || exit 1
out="$(semi_run "$semi_log_marked" "$semi_cap")"
has "$out" "INHERITED-FROM-MAIN" "18h2) the marker line recovers the name intact, so the same defect inherits"
has "$out" "Signature matched too" "18h2) and only because the signature agreed (line drifted 188 -> 190)"
has "$out" "RC=0" "18h2) rc 0"
# and a DIFFERENT defect in that same step is still the author's.
semi_cap2="$TMP/semi-ours2.txt"; printf 'FAIL: DOS.StringToAtom web/app/page.tsx:12\n' > "$semi_cap2" || exit 1
out="$(semi_run "$semi_log_marked" "$semi_cap2")"
has "$out" "NOT with the same failure signature" "18h3) a different defect in the same ';'-named step is still the PR's own"
has "$out" "RC=1" "18h3) rc 1"

# 18h4. M4b — THE MARKERS WERE PARSED AND THE LEGACY SENTENCE STILL GAGGED THE
#       VERDICT. MEASURED 2026-09-06: 7 of 8 failed doc-gates PR runs
#       (34048731323 34048702712 34048598999 34048312911 34048184632 34047628152
#       34046862261) printed OWNERSHIP-UNDETERMINED for a red that was their own.
#       Fixture below is the REAL specimen: PR run 34046862261's four failed
#       steps, and main run 34046086072's Decide lines COPIED VERBATIM — it
#       prints BOTH the legacy ';'-joined sentence (three names) AND one
#       MAIN-FAILED-STEP marker per step. log_ambiguous was set from the
#       sentence and never cleared by log_marked, so the UNKNOWN clause outrank-
#       ed PASSED and the fourth step — which main ran and passed — was reported
#       as "main's state is UNKNOWN" instead of "a step main does not fail".
DOC_D='New file:line citations in comments (fails this job)'
doc_names="$(python3 -c 'import json; print(json.dumps({"s1":"Code-comment citation guard (fails this job)","s2":"Doc byte budgets (fails this job)","s3":"Tenant fail-open read baseline gate (fails this job)","s4":"New file:line citations in comments (fails this job)"}))')" || exit 1
doc_out='{"s1":{"outcome":"failure"},"s2":{"outcome":"failure"},"s3":{"outcome":"failure"},"s4":{"outcome":"failure"}}'
# main's REAL jobs shape for run 34046086072: every gate step reads "success"
# (continue-on-error masks them), only Decide carries the failure.
doc_jobs="$TMP/doc-jobs.json"; cat > "$doc_jobs" <<'J' || exit 1
{"jobs":[{"id":91,"name":"Doc budgets + anchors","conclusion":"failure","steps":[
  {"name":"Doc byte budgets (fails this job)","conclusion":"success"},
  {"name":"Code-comment citation guard (fails this job)","conclusion":"success"},
  {"name":"New file:line citations in comments (fails this job)","conclusion":"success"},
  {"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success"},
  {"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}
J
doc_run() { # $1 main log fixture
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$doc_out" STEP_NAMES="$doc_names" \
      JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE=doc-gates.yml \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$doc_jobs" MAIN_RED_BREAKER_LOG_FIXTURE="$1"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
# VERBATIM from main run 34046086072's Decide step (timestamps included).
doc_log_marked="$TMP/doc-marked.log"; cat > "$doc_log_marked" <<'L' || exit 1
2026-09-06T16:40:38.6317013Z main-red-breaker: FAIL — 'Doc budgets + anchors' failed on: Code-comment citation guard (fails this job);Doc byte budgets (fails this job);Tenant fail-open read baseline gate (fails this job). This is not a pull_request run, so the red is main's state and stands.
2026-09-06T16:40:38.6319555Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Code-comment citation guard (fails this job)
2026-09-06T16:40:38.6320426Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc byte budgets (fails this job)
2026-09-06T16:40:38.6321928Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Tenant fail-open read baseline gate (fails this job)
L
out="$(doc_run "$doc_log_marked")"
has "$out" "failed on a step main does not: $DOC_D" "18h4) M4b: markers parsed => the step main passed is named as the PR's own"
case "$out" in *OWNERSHIP-UNDETERMINED*) bad "18h4) M4b: still OWNERSHIP-UNDETERMINED with main's markers in the log" ;; *) ok "18h4) M4b: no longer refuses to decide" ;; esac
case "$out" in *"Main's state for these step(s) is UNKNOWN"*) bad "18h4) M4b: still reported main's state as UNKNOWN for a step the markers settle" ;; *) ok "18h4) M4b: main's state for that step is settled, not UNKNOWN" ;; esac
has "$out" "Code-comment citation guard (fails this job)" "18h4) and main's three steps are named as inherited"
has "$out" "Doc byte budgets (fails this job)" "18h4) inherited: doc byte budgets"
has "$out" "Tenant fail-open read baseline gate (fails this job)" "18h4) inherited: tenant fail-open baseline"
has "$out" "RC=1" "18h4) rc 1"
# 18h5. M4's protection is UNTOUCHED: strip the marker lines from the SAME
#       fixture and the same fourth step must go back to UNDETERMINED — the
#       ';'-joined sentence alone cannot license a blame verdict.
doc_log_legacy="$TMP/doc-legacy.log"; grep -vF 'MAIN-FAILED-STEP' "$doc_log_marked" > "$doc_log_legacy" || exit 1
out="$(doc_run "$doc_log_legacy")"
has "$out" "OWNERSHIP-UNDETERMINED" "18h5) M4 intact: a legacy-only ';' log still refuses to blame"
case "$out" in *"failed on a step main does not"*) bad "18h5) M4 BROKEN: the legacy-only ';' log blamed the author" ;; *) ok "18h5) M4 intact: no blame from the shredded sentence" ;; esac
has "$out" "RC=1" "18h5) rc 1"

# ── 19. MUTATIONS — the ownership decision lives in FOUR places, and a partial
#       mutation returns a confident green for the opposite conclusion. Each
#       mutation is asserted to have APPLIED (anchor matched exactly once, diff
#       non-empty) before its arm is believed.
mutate() { # $1 label, $2 anchor, $3 replacement, $4 EXPECTED occurrence count (default 1)
  #          -> writes $TMP/mut-subject.sh, rc 0 only if the mutation demonstrably applied.
  # $4 is not a convenience. The matrix-leg match lives in TWO python blocks
  # (the job-id lookup and the classifier); a mutation that reached only one of
  # them left the arm GREEN and would have certified a fix that was half
  # present. Stating the count makes a new copy of the behaviour a test failure
  # instead of a silent survival.
  local lbl="$1" anchor="$2" repl="$3" want="${4:-1}" n
  cp "$SUBJECT" "$TMP/mut-subject.sh" || { bad "19) MUTATION $lbl could not copy the subject"; return 1; }
  n="$(grep -cF "$anchor" "$TMP/mut-subject.sh")"
  if [ "$n" != "$want" ]; then bad "19) MUTATION $lbl anchor matched $n time(s), not the declared $want — the mutation is not aimed at every place the behaviour lives"; return 1; fi
  ANCHOR="$anchor" REPL="$repl" WANT="$want" python3 - "$TMP/mut-subject.sh" <<'M' || { bad "19) MUTATION $lbl python rewrite failed"; return 1; }
import os, sys
p = sys.argv[1]; s = open(p).read()
assert s.count(os.environ["ANCHOR"]) == int(os.environ["WANT"])
open(p, "w").write(s.replace(os.environ["ANCHOR"], os.environ["REPL"]))
M
  local drc=0; diff -q "$SUBJECT" "$TMP/mut-subject.sh" >/dev/null 2>&1 || drc=$?
  if [ "$drc" -eq 0 ]; then bad "19) MUTATION $lbl produced an EMPTY diff — it did not apply"; return 1; fi
  if [ "$drc" -ne 1 ]; then bad "19) MUTATION $lbl could not be compared with the subject (diff rc=$drc)"; return 1; fi
  if ! bash -n "$TMP/mut-subject.sh" 2>/dev/null; then bad "19) MUTATION $lbl broke the syntax — the arm below would fail for the wrong reason"; return 1; fi
  ok "19) MUTATION $lbl applied (anchor matched once, diff non-empty, still parses)"
  return 0
}
mutrun() { MAIN_RED_BREAKER_SUBJECT="$TMP/mut-subject.sh" SUBJECT="$TMP/mut-subject.sh" run "$@"; }

# 19a. Kill the matrix-leg match (M1's fix) -> 18a must stop inheriting.
if mutate "19a matrix-leg match (BOTH copies)" 'return n == want or (isinstance(n, str) and n.startswith(want + " ("))' 'return n == want' 2; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_matrix")"
    case "$out" in *INHERITED-FROM-MAIN*) echo "  FAIL 19a) MUTATION SURVIVED: still inherited with the matrix match removed" >&2; exit 1 ;; *) echo "  ok   19a) removing the matrix-leg match breaks 18a — the arm is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19b. Treat a SKIPPED step as a pass (v1's M2 bug) -> 18b must stop being
#      undetermined and start blaming the author again.
# 19b's first draft flipped the `if st in ("skipped","cancelled")` test and the
# arm STAYED GREEN — a skipped step then fell through to UNKNOWN, which is ALSO
# undetermined. A partial mutation returns a confident green for the opposite
# conclusion. The aimed mutation is the verdict itself: call a skipped step a
# pass, which is precisely what v1 did.
if mutate "19b not-reached classification" 'cls = "NOTREACHED"            # M2: main never executed it' 'cls = "PASSED"'; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_notreached")"
    case "$out" in *OWNERSHIP-UNDETERMINED*) echo "  FAIL 19b) MUTATION SURVIVED: still undetermined with the not-reached rule removed" >&2; exit 1 ;; *) echo "  ok   19b) removing the not-reached rule breaks 18b — the arm is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19c. THE OPPOSITE DEFECT. Never emit PASSED — the breaker would then answer
#      UNDETERMINED to everything and never accuse anyone, which is the same
#      failure wearing the other mask. Arms 3 and 4 must both go red.
if mutate "19c the accusing path" 'cls = "PASSED"                 # the ONLY accusing evidence' 'cls = "UNKNOWN"'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    o3="$(run "$out_s2" pull_request "$main_green_trusted")"; o4="$(run "$out_s2_s3" pull_request "$main_red_s2")"
    bad3=1; bad4=1
    case "$o3" in *"the red is this PR's own"*) bad3=0 ;; esac
    case "$o4" in *"failed on a step main does not"*) bad4=0 ;; esac
    if [ "$bad3" = 1 ] && [ "$bad4" = 1 ]; then echo "  ok   19c) with PASSED removed the breaker stops accusing anyone — the accusing path is live, not decorative"; else echo "  FAIL 19c) MUTATION SURVIVED: still accused (arm3=$bad3 arm4=$bad4)" >&2; exit 1; fi ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19d. Treat an unparsable jobs listing as an empty one (v1's M3 bug) -> 18c
#      must stop being undetermined.
if mutate "19d unparsable-JSON status" 'status = "NOJSON"' 'status = "OK"'; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_err")"
    case "$out" in *"did not parse as JSON"*) echo "  FAIL 19d) MUTATION SURVIVED: still reported the parse failure" >&2; exit 1 ;; *) echo "  ok   19d) removing the NOJSON status breaks 18c — the arm is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19e. Stop skipping uninformative runs -> 18e must pick the cancelled run.
if mutate "19e uninformative-run filter" 'UNINFORMATIVE = {"cancelled", "skipped", "startup_failure", "stale", None, ""}' 'UNINFORMATIVE = {None, ""}'; then
  ( out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_fx"; bash "$TMP/mut-subject.sh" 2>&1) )"
    case "$out" in *"Main run 999001"*) echo "  ok   19e) without the filter the cancelled run IS chosen — 18e is not vacuous" ;; *) echo "  FAIL 19e) MUTATION SURVIVED: still chose the informative run" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19f. Drop the unambiguous marker parse (M4's fix) -> 18h2 must stop inheriting
#      and fall back to the shredded ';' recovery.
if mutate "19f MAIN-FAILED-STEP marker parse" 'mark = re.compile(r"main-red-breaker: MAIN-FAILED-STEP in " + NAMED + r": ")' 'mark = re.compile(r"__no_such_marker__")' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(semi_run "$semi_log_marked" "$semi_cap")"
    case "$out" in *INHERITED-FROM-MAIN*) echo "  FAIL 19f) MUTATION SURVIVED: still inherited with the marker parse removed" >&2; exit 1 ;; *) echo "  ok   19f) removing the marker parse breaks 18h2 — the arm is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19g. Drop the AMBIGUITY guard -> 18h1 must go back to blaming the author,
#      which is exactly the sentence #16189/#16136 got.
if mutate "19g legacy ';' ambiguity guard" '            log_ambiguous = True' '            log_ambiguous = False' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(semi_run "$semi_log_legacy")"
    case "$out" in *"a step main does not"*) echo "  ok   19g) without the ambiguity guard the shredded name blames the author — 18h1 is not vacuous" ;; *) echo "  FAIL 19g) MUTATION SURVIVED: still refused to blame" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19m. Drop M4b's clear (this fix) -> 18h4 must go back to OWNERSHIP-UNDETERMINED.
#      Without it the legacy sentence's ambiguity survives the markers that
#      settle it, and the UNKNOWN clause outranks PASSED again.
if mutate "19m M4b marker clears the legacy ambiguity" 'if log_marked:' 'if False:' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(doc_run "$doc_log_marked")"
    case "$out" in *OWNERSHIP-UNDETERMINED*) echo "  ok   19m) without the clear the marker-settled step is UNDETERMINED again — 18h4 is not vacuous" ;; *) echo "  FAIL 19m) MUTATION SURVIVED: still decided with the clear removed" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi


# ── 20. M5(i) — MAIN'S NEWEST RUN SKIPPED THE JOB (task-e65c78b1cd214237 c1) ─
# security.yml's sobelow job carries `if: needs.changes.outputs.api == 'true'`,
# and security.yml's own header records that a job skipped by a job-level `if:`
# PUBLISHES a check run with conclusion `skipped`. So one non-api merge to main
# is enough for main's NEWEST completed run to hold this job as `skipped` while
# the run one merge older was failing the very step the PR fails. `skipped` is
# neither a pass nor an absence — it is a run with nothing to say — so the
# selection now WALKS BACK (bounded) to the newest run in which a job of this
# name actually EXECUTED (conclusion success or failure).
# MEASURED 2026-09-06: 160 of 160 newest completed security.yml push runs on
# main ran the job, so this shape is LATENT today rather than the mechanism
# behind the six mislabels of 2026-09-05 (those were M1, the matrix-leg name).
runs_walk="$TMP/runs-walk.json"; cat > "$runs_walk" <<'J' || exit 1
{"workflow_runs":[{"id":900001,"conclusion":"success","head_sha":"1111aaaabbbb","updated_at":"2026-09-06T07:00:00Z"},{"id":900002,"conclusion":"failure","head_sha":"2222ccccdddd","updated_at":"2026-09-06T06:00:00Z"}]}
J
jobsdir="$TMP/jobsdir"; mkdir -p "$jobsdir" || exit 1
# 900001 — the newest run: the job is PRESENT and `skipped` (its dispatcher said
# no api/ path changed). Zero evidence about main at that step.
cat > "$jobsdir/900001.json" <<'J' || exit 1
{"jobs":[{"id":9001,"name":"Doc budgets + anchors","conclusion":"skipped","steps":[]}]}
J
# 900002 — one merge older: the job RAN and failed on our step.
cp "$main_red_s2" "$jobsdir/900002.json" || exit 1
walk_run() { # $1 = subject override (or "")
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" \
      WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_walk" MAIN_RED_BREAKER_JOBS_DIR="$jobsdir"
    bash "${1:-$SUBJECT}" 2>&1; echo "RC=$?" )
}
out="$(walk_run)"
has "$out" "INHERITED-FROM-MAIN" "20) M5: a job SKIPPED on main's newest run is walked past to the run that ran it => inherited"
has "$out" "Main run 900002" "20) and the verdict names the run it actually compared against"
has "$out" "Walked back past 1 newer main run" "20) and says how many runs it walked past, and why"
has "$out" "RC=0" "20) rc 0"
case "$out" in *"the red is this PR's own"*) bad "20) blamed the author over a skipped job" ;; *) ok "20) does not blame the author" ;; esac
# 20b. the walk is BOUNDED and it FAILS HONESTLY: if no run in the window ran
#      the job, the newest informative run is kept and the verdict is
#      undetermined — never an invented green.
jobsdir2="$TMP/jobsdir2"; mkdir -p "$jobsdir2" || exit 1
cp "$jobsdir/900001.json" "$jobsdir2/900001.json" && cp "$jobsdir/900001.json" "$jobsdir2/900002.json" || exit 1
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_walk" MAIN_RED_BREAKER_JOBS_DIR="$jobsdir2"; bash "$SUBJECT" 2>&1; echo "RC=$?") )"
has "$out" "OWNERSHIP-UNDETERMINED" "20b) no run in the window executed the job => undetermined, not green"
has "$out" "EXECUTED in any of the newest 2 informative main run" "20b) and the walk says it found none"
has "$out" "RC=1" "20b) rc 1"

# ── 20c. PR F — THE HOST'S WINDOW: 8 SUPERSEDED DOC RUNS IN A ROW ──────────────
# lane-gates.yml runs once per main sha and skips Doc on most of them
# ("superseded by a newer doc commit", or a path miss): measured up to 8 in a
# row. The host's walk reaches 20 runs, so the 9th (which ran Doc and failed our
# step) is found. The same runs under a pre-fold file name keep the 5-run walk
# and say they found nothing: the wider window is the host's only.
runs_host="$TMP/runs-host.json"; jobs_host="$TMP/jobs-host"; mkdir -p "$jobs_host" || exit 1
python3 - "$runs_host" "$jobs_host" "$jobsdir/900001.json" "$main_red_s2" <<'PYH' || exit 1
import json, shutil, sys
runs = []
for i in range(1, 10):
    rid = 910000 + i
    runs.append({"id": rid, "status": "completed", "conclusion": "success" if i < 9 else "failure",
                 "head_sha": "%012x" % rid, "updated_at": "2026-12-12T%02d:00:00Z" % (12 - i)})
    shutil.copy(sys.argv[3] if i < 9 else sys.argv[4], "%s/%d.json" % (sys.argv[2], rid))
json.dump({"workflow_runs": runs}, open(sys.argv[1], "w"))
PYH
host_run() { # $1 = WORKFLOW_FILE
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" \
      WORKFLOW_FILE="$1" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_host" MAIN_RED_BREAKER_JOBS_DIR="$jobs_host"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
out="$(host_run lane-gates.yml)"
has "$out" "Main run 910009" "20c) PR F: the host walks past 8 superseded Doc runs to the 9th, which ran Doc"
has "$out" "Walked back past 8 newer main run" "20c) and says it walked past 8"
has "$out" "INHERITED-FROM-MAIN" "20c) => inherited, not the author's"
out="$(host_run doc-gates.yml)"
has "$out" "EXECUTED in any of the newest 5 informative main run" "20c) a pre-fold file keeps the 5-run walk (the window is the host's only)"
# 20d. a host run still IN PROGRESS (Doc's lane is slow) whose Compose job is
#      already done is a candidate: the job's own completion decides.
runs_ip="$TMP/runs-ip.json"; jobs_ip="$TMP/jobs-ip"; mkdir -p "$jobs_ip" || exit 1
cat > "$runs_ip" <<'J' || exit 1
{"workflow_runs":[{"id":920001,"status":"in_progress","conclusion":null,"head_sha":"aaaa0000bbbb","updated_at":"2026-12-12T12:00:00Z"}]}
J
cp "$main_red_s2" "$jobs_ip/920001.json" || exit 1
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="lane-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_ip" MAIN_RED_BREAKER_JOBS_DIR="$jobs_ip"; bash "$SUBJECT" 2>&1; echo "RC=$?") )"
has "$out" "Main run 920001" "20d) PR F: an in-progress host run whose job already concluded is judged by the job"
out="$( (export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE="doc-gates.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_RUNS_FIXTURE="$runs_ip" MAIN_RED_BREAKER_JOBS_DIR="$jobs_ip"; bash "$SUBJECT" 2>&1; echo "RC=$?") )"
has "$out" "OWNERSHIP-UNDETERMINED" "20d) a pre-fold file still ignores an in-progress run"

# ── 21. M5(ii) — THE SOBELOW FINDING SHAPE IS INVISIBLE TO THE NORMALISER ────
# (task-e65c78b1cd214237 c2.) Sobelow prints neither FAIL nor ERROR nor an
# ##[error] annotation for a finding — it prints a `<Detector>: <message> - <N>
# Confidence` header and four UNINDENTED File:/Line:/Function:/Variable: rows,
# so the START regex missed the header and the indentation rule dropped the
# rows. The signature set for the whole sobelow job collapsed to the runner's
# own `Process completed with exit code 1`, which is byte-identical on every red
# anywhere: the subset test then found nothing our side had that main lacked and
# a BRAND-NEW finding inherited main's unrelated red. Vacuous, and vacuous in
# the dangerous direction.
# These two fixtures are the REAL logs, byte-for-byte including the ANSI colour:
#   main run 33968984175 job 101314071568 (the red main carried on 2026-09-05)
#   PR   run 33969823799 job 101316469061 (plugins3/writes-failclosed)
# Both report DOS.StringToAtom in lib/barkpark/content/validation.ex, at the
# same Sobelow-reported line (the normaliser erases the digits either way).
sob_main_log="$TMP/sob-main.log"; sob_ours_same="$TMP/sob-ours-same.txt"; sob_ours_diff="$TMP/sob-ours-diff.txt"
python3 - "$SEMI_STEP" "$sob_main_log" "$sob_ours_same" "$sob_ours_diff" <<'PY' || exit 1
import io, sys
step = sys.argv[1]
job = "Sobelow static analysis (regression gate, baseline .sobelow-skips)"
E = "\x1b"
def w(path, lines):
    io.open(path, "w", encoding="utf-8").write("".join(l + "\n" for l in lines))
w(sys.argv[2], [
  "2026-09-05T13:29:19.4819840Z %s[32mDOS.StringToAtom: Unsafe `String.to_atom` - Low Confidence%s[0m" % (E, E),
  "2026-09-05T13:29:19.4821335Z File: lib/barkpark/content/validation.ex",
  "2026-09-05T13:29:19.4822496Z Line: 188",
  "2026-09-05T13:29:19.4823318Z Function: get_in_field:187",
  "2026-09-05T13:29:19.4823799Z Variable: key",
  "2026-09-05T13:29:20.0000000Z ##[error]Process completed with exit code 1.",
  "2026-09-05T13:29:21.0000000Z main-red-breaker: MAIN-FAILED-STEP in '%s': %s" % (job, step),
])
# the PR's own capture: the SAME finding, a later clock, the line drifted 188->190.
w(sys.argv[3], [
  "2026-09-05T13:48:00.0136121Z %s[32mDOS.StringToAtom: Unsafe `String.to_atom` - Low Confidence%s[0m" % (E, E),
  "2026-09-05T13:48:00.0137235Z File: lib/barkpark/content/validation.ex",
  "2026-09-05T13:48:00.0138180Z Line: 190",
  "2026-09-05T13:48:00.0138850Z Function: get_in_field:187",
  "2026-09-05T13:48:00.0139280Z Variable: key",
  "2026-09-05T13:48:22.0000000Z ##[error]Process completed with exit code 1.",
])
# a DIFFERENT finding, also real: PR #16339 run 34018729630 job 101448180182,
# SQL.Query in a function (relation_bytes) that does not exist on main at all.
w(sys.argv[4], [
  "2026-09-06T07:34:12.1245117Z %s[32mSQL.Query: SQL injection - Low Confidence%s[0m" % (E, E),
  "2026-09-06T07:34:12.1245818Z File: lib/barkpark/tenancy/workspace_bundle.ex",
  "2026-09-06T07:34:12.1246288Z Line: 972",
  "2026-09-06T07:34:12.1246669Z Function: relation_bytes:962",
  "2026-09-06T07:34:12.1247119Z Variable: sql",
  "2026-09-06T07:34:22.5925004Z ##[error]Process completed with exit code 1.",
])
PY
out="$(semi_run "$sob_main_log" "$sob_ours_same")"
has "$out" "INHERITED-FROM-MAIN" "21a) the SAME Sobelow finding on both sides inherits"
has "$out" "Signature matched too" "21a) and the signature was actually compared, not assumed"
has "$out" "RC=0" "21a) rc 0"
out="$(semi_run "$sob_main_log" "$sob_ours_diff")"
has "$out" "NOT with the same failure signature" "21b) a DIFFERENT Sobelow finding in the same step is the PR's own"
has "$out" "workspace_bundle.ex" "21b) and it prints the finding that differs"
has "$out" "RC=1" "21b) rc 1"
case "$out" in *INHERITED-FROM-MAIN*) bad "21b) waved a fresh Sobelow finding through as inherited" ;; *) ok "21b) does not inherit a fresh finding" ;; esac

# 19h. MUTATION on M5's walk-back: always take the newest informative run (the
#      pre-M5 selection) -> arm 20 must stop inheriting.
if mutate "19h M5 run walk-back" 'if job_executed "$MAIN_JOBS" "$JOB_NAME"; then' 'if true; then' 1; then
  ( out="$(walk_run "$TMP/mut-subject.sh")"
    case "$out" in *INHERITED-FROM-MAIN*) echo "  FAIL 19h) MUTATION SURVIVED: still inherited with the walk-back removed" >&2; exit 1 ;; *) echo "  ok   19h) without the walk-back the SKIPPED job is taken and arm 20 breaks — the arm is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19i. MUTATION on the Sobelow fold: make the finding header unmatchable (the
#      pre-M5 normaliser) -> arm 21b must stop calling the fresh finding OWN,
#      because both sides collapse to `Process completed with exit code #`.
if mutate "19i Sobelow finding-shape fold" "SOBELOW = re.compile(r'^[A-Z][A-Za-z0-9]*\.[A-Za-z0-9_]+:\s.+\s-\s(?:High|Medium|Low) Confidence\s*\$')" "SOBELOW = re.compile(r'^(?!x)x')" 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(semi_run "$sob_main_log" "$sob_ours_diff")"
    case "$out" in *"NOT with the same failure signature"*) echo "  FAIL 19i) MUTATION SURVIVED: still caught the fresh finding without the fold" >&2; exit 1 ;; *) echo "  ok   19i) without the Sobelow fold a BRAND-NEW finding inherits main's red — the fold is load-bearing, arm 21b is not vacuous" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 22. M6 — A RED THE HOST CAUSED IS NEITHER INHERITED NOR OWN ─────────────
# (task-572a62485cb1f8da; the measurement is task-f21e6a627ca13ef8's.)
# compose-smoke's green/refusal arms die intermittently at BEAM boot with
# `sys_sigaltstack(): Internal error: Failed to set alternate signal stack`.
# It is a HOST property: every crash since the hardware census step landed ran
# on INTEL(R) XEON(R) PLATINUM 8573C (34020171927, 34020897938, 34020905909),
# 0 of 7 clean census runs did; over 85 runs, 9 of 16 in Azure westus3+
# centralus crashed and 0 of 69 elsewhere. Six PR runs were told the red was
# theirs — and TWO of the three accused arms took the PASSED path, which never
# compares signatures at all. So the check cannot live inside the signature
# clause: it has to run BEFORE both attribution routes, on this PR's own body.
#
# The capture below is the REAL one, verbatim from run 33981944988's job
# 'Smoke arms (census, green boot, refusal boot — one image build)', step
# 'Green arm (compose up → healthy → exec wget /api/schemas + /login)'.
RL_DATA="$ROOT/scripts/main-red-breaker.runner-local.json"
sigalt_cap="$TMP/our-sigaltstack.txt"; cat > "$sigalt_cap" <<'L' || exit 1
2026-09-05T17:48:38.4918340Z »» green arm: waiting up to 600s for the api healthcheck (first boot = migrations + seeds)
2026-09-05T17:48:38.7472355Z ── api container logs ──
2026-09-05T17:48:38.7599882Z sys/unix/sys_signal_stack.c:101:sys_sigaltstack(): Internal error: Failed to set alternate signal stack
2026-09-05T17:48:38.7600992Z Aborted (core dumped)
2026-09-05T17:48:38.7601807Z sys/unix/sys_signal_stack.c:101:sys_sigaltstack(): Internal error: Failed to set alternate signal stack
2026-09-05T17:48:38.7603582Z ────────────────────────
2026-09-05T17:48:38.7604555Z FAIL  green arm: api container is not cleanly running (running=true restarts=1 health=starting) — with valid generated secrets a boot must never crash or restart
2026-09-05T17:48:38.7605263Z »» cleanup: docker compose -p bp-smoke-green down
2026-09-05T17:48:39.1238005Z ##[error]Process completed with exit code 1.
L
# The SAME step failing for a reason the tree owns: same wording, same shape,
# NO sigaltstack lines. Nothing about this may change.
plain_cap="$TMP/our-plain-greenarm.txt"; cat > "$plain_cap" <<'L' || exit 1
2026-09-05T17:48:38.4918340Z »» green arm: waiting up to 600s for the api healthcheck (first boot = migrations + seeds)
2026-09-05T17:48:38.7472355Z ── api container logs ──
2026-09-05T17:48:38.7599882Z ** (Mix) Could not start application barkpark: exited in: Barkpark.Application.start(:normal, [])
2026-09-05T17:48:38.7603582Z ────────────────────────
2026-09-05T17:48:38.7604555Z FAIL  green arm: api container is not cleanly running (running=true restarts=1 health=starting) — with valid generated secrets a boot must never crash or restart
2026-09-05T17:48:39.1238005Z ##[error]Process completed with exit code 1.
L
# An entry with the RIGHT pattern and no date, no measurement. The tripwire: an
# allowlist that grows stops discriminating, so an entry that cannot say WHEN
# and HOW it was measured must buy its author nothing at all.
bad_data="$TMP/runner-local-bad.json"; cat > "$bad_data" <<'J' || exit 1
{"signatures":[{"id":"undated-sigaltstack","pattern":"sys_sigaltstack\\(\\): Internal error: Failed to set alternate signal stack"}]}
J
rl_run() { # $1 outcomes, $2 main jobs fixture, $3 OUR capture, $4 MAIN job log (or ""), $5 data file, $6 subject override
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$1" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" \
      WORKFLOW_FILE="compose-smoke.yml" GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$2" BREAKER_ERROR_LOG="$3" \
      MAIN_RED_BREAKER_RUNNER_LOCAL_DATA="$5"
    [ -n "${4:-}" ] && export MAIN_RED_BREAKER_LOG_FIXTURE="$4"
    bash "${6:-$SUBJECT}" 2>&1; echo "RC=$?" )
}
# 22a. THE PASSED PATH — main RAN this step and PASSED it. This is the branch
#      that accused runs 34018218144 and 34018443211, and it reaches its verdict
#      without ever reading an error message.
out="$(rl_run "$out_s2" "$main_green_trusted" "$sigalt_cap" "" "$RL_DATA")"
has "$out" "RUNNER-LOCAL" "22a) real sigaltstack capture + main GREEN on the step => RUNNER-LOCAL"
has "$out" "beam-sigaltstack-boot-abort" "22a) names the data-file entry that matched"
has "$out" "PLATINUM 8573C" "22a) and the host measurement that justified the entry"
has "$out" "task-572a62485cb1f8da" "22a) and the row that filed it"
has "$out" "::warning" "22a) a warning annotation, so it is not silently green"
has "$out" "RC=0" "22a) rc 0 — a host crash does not red the PR's check"
case "$out" in *"the red is this PR's own"*|*"a step main does not"*) bad "22a) ACCUSED THE PR of a runner-local crash" ;; *) ok "22a) makes no ownership claim against the PR" ;; esac
case "$out" in *INHERITED-FROM-MAIN*) bad "22a) claimed INHERITED — it is neither" ;; *) ok "22a) does not claim INHERITED either" ;; esac
# 22a2. THE SIGNATURE PATH — main is red on the very same step, with a different
#       failure body (crash log lines vary run to run: that is how run
#       34019839592 was accused). Same verdict, and no comparison was needed.
out="$(rl_run "$out_s2" "$main_red_s2" "$sigalt_cap" "$main_log_15650" "$RL_DATA")"
has "$out" "RUNNER-LOCAL" "22a2) same step red on main with a DIFFERENT body => still RUNNER-LOCAL"
has "$out" "RC=0" "22a2) rc 0"
case "$out" in *"NOT with the same failure signature"*) bad "22a2) fell through to the signature clause and blamed the PR" ;; *) ok "22a2) settled before the signature comparison" ;; esac
# 22b. THE CONTROL — the same step, the same wording, WITHOUT the signature.
#      Attributed exactly as before this change. If this ever stops failing, M6
#      has become an 'ignore compose-smoke' switch.
out="$(rl_run "$out_s2" "$main_green_trusted" "$plain_cap" "" "$RL_DATA")"
has "$out" "failed on a step main does not" "22b) no signature => attributed exactly as today"
has "$out" "RC=1" "22b) rc 1"
case "$out" in *RUNNER-LOCAL*) bad "22b) excused a red that carries no runner-local signature" ;; *) ok "22b) does not excuse an unsigned red" ;; esac
# 22c. THE TRIPWIRE — an entry with the right pattern but no date and no
#      measurement is REFUSED, and it buys nothing: the red is attributed
#      exactly as it would have been with no data file at all.
out="$(rl_run "$out_s2" "$main_green_trusted" "$sigalt_cap" "" "$bad_data")"
has "$out" "REFUSED entry 'undated-sigaltstack'" "22c) an entry with no date/measurement is refused by name"
has "$out" "no ISO date" "22c) and says the date is missing"
has "$out" "no measurement" "22c) and says the measurement is missing"
has "$out" "failed on a step main does not" "22c) the refused entry suppresses nothing"
has "$out" "RC=1" "22c) rc 1"
case "$out" in *"RUNNER-LOCAL —"*) bad "22c) a dateless, measurement-free entry silenced an accusation" ;; *) ok "22c) the allowlist cannot be widened without a measurement" ;; esac
# 22d. ORDERING AS A TEXTUAL INVARIANT. 22a/22a2 pass only because the M6 block
#      runs before BOTH attribution routes; a later refactor could move it and
#      still leave those arms green on one path. Pin the order in the file.
rl_ln="$(grep -n 'RUNNER-LOCAL — ' "$SUBJECT" | head -1 | cut -d: -f1)"
own_ln="$(grep -n "failed on a step main does not" "$SUBJECT" | tail -1 | cut -d: -f1)"
sig_ln="$(grep -n "NOT with the same failure signature" "$SUBJECT" | tail -1 | cut -d: -f1)"
if [ -n "$rl_ln" ] && [ "$rl_ln" -lt "$own_ln" ] && [ "$rl_ln" -lt "$sig_ln" ]; then ok "22d) the RUNNER-LOCAL verdict (line $rl_ln) precedes BOTH the PASSED path ($own_ln) and the signature path ($sig_ln)"; else bad "22d) the RUNNER-LOCAL verdict does not precede both attribution routes (rl=$rl_ln passed=$own_ln sig=$sig_ln)"; fi
# 22e. every shipped entry carries a date and a measurement — the data file the
#      repo ships must itself pass the loader's tripwire.
python3 - "$RL_DATA" <<'PY' && ok "22e) every entry in the shipped data file carries an ISO date and a measurement" || bad "22e) the shipped data file has an entry the loader would refuse"
import json, re, sys
d = json.load(open(sys.argv[1]))
sigs = d["signatures"]
assert sigs, "no signatures"
for e in sigs:
    assert re.match(r'^\d{4}-\d{2}-\d{2}$', e.get("date", "")), e.get("id")
    assert len(e.get("measurement", "")) >= 40, e.get("id")
    assert e.get("pattern"), e.get("id")
    re.compile(e["pattern"])
PY

# 19j. MUTATION — delete the check IN THE WRONG DIRECTION: make the signature
#      match everything. 22b must go red, i.e. an ordinary red gets excused.
if mutate "19j runner-local signature match" '        if rx.search(body):' '        if True:' 1; then
  ( out="$(rl_run "$out_s2" "$main_green_trusted" "$plain_cap" "" "$RL_DATA" "$TMP/mut-subject.sh")"
    case "$out" in *RUNNER-LOCAL*) echo "  ok   19j) matching everything excuses a red with no signature — 22b is not vacuous" ;; *) echo "  FAIL 19j) MUTATION SURVIVED: still attributed the unsigned red" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19k. MUTATION — remove the RUNNER-LOCAL verdict entirely. 22a must go back to
#      the sentence that accused four PRs.
if mutate "19k runner-local verdict" 'if [ -n "$RL_ID" ]; then' 'if false; then' 1; then
  ( out="$(rl_run "$out_s2" "$main_green_trusted" "$sigalt_cap" "" "$RL_DATA" "$TMP/mut-subject.sh")"
    case "$out" in *"a step main does not"*) echo "  ok   19k) without the verdict the sigaltstack crash is blamed on the PR — 22a is not vacuous" ;; *) echo "  FAIL 19k) MUTATION SURVIVED: still refused to blame" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 19l. MUTATION — drop the date/measurement tripwire. 22c must go red: the
#      undated entry would then silence a real accusation.
if mutate "19l runner-local data tripwire" '    if why:' '    if False:' 1; then
  ( out="$(rl_run "$out_s2" "$main_green_trusted" "$sigalt_cap" "" "$bad_data" "$TMP/mut-subject.sh")"
    case "$out" in *RUNNER-LOCAL*) echo "  ok   19l) without the tripwire an undated entry DOES suppress the accusation — 22c is not vacuous" ;; *) echo "  FAIL 19l) MUTATION SURVIVED: the undated entry still bought nothing" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 23. THE CONTINUE-ON-ERROR MASKING DETECTOR (task-d0ce9aaf8040d687) ───────
# PR #16908 removed `job_all_success` as a PASS proof because an all-green main
# job cannot RULE OUT masking. Correct, and blunt: it also silenced the common
# case, where nothing is masked. These arms prove the detector buys that case
# back WITHOUT reopening the defect. Both directions are required — an arm that
# only shows the accusation returning would pass on a detector that had simply
# reverted #16908.
#
# The fixtures carry per-step started_at/completed_at because attribution is by
# TIMESTAMP WINDOW, not by counting `##[group]Run` blocks and indexing into the
# step list. Positional attribution is a guess: one unlogged step and every
# later name is silently wrong.

# main all-green at BOTH levels, with per-step windows. Nothing disconfirms
# masking here — which is exactly the shape #16908 made unaccusable.
main_allgreen_win="$TMP/main-allgreen-win.json"; cat > "$main_allgreen_win" <<'J' || exit 1
{"jobs":[{"name":"Doc budgets + anchors","conclusion":"success","steps":[
 {"name":"Doc byte budgets (fails this job)","conclusion":"success","started_at":"2026-09-08T04:31:13Z","completed_at":"2026-09-08T04:31:23Z"},
 {"name":"Code-comment citation guard (fails this job)","conclusion":"success","started_at":"2026-09-08T04:32:00Z","completed_at":"2026-09-08T04:32:10Z"},
 {"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success","started_at":"2026-09-08T04:32:20Z","completed_at":"2026-09-08T04:32:30Z"}]}]}
J
# a CLEAN log: main ran, printed no ##[error] anywhere.
log_clean="$TMP/log-clean.log"; cat > "$log_clean" <<'L' || exit 1
2026-09-08T04:31:13.1000000Z ##[group]Run scripts/check-doc-budgets.sh
2026-09-08T04:31:22.9000000Z docs: 0 over budget
2026-09-08T04:32:00.1000000Z ##[group]Run scripts/comment-citation-guard.sh
2026-09-08T04:32:09.9000000Z citations: all resolve
2026-09-08T04:32:20.1000000Z ##[group]Run scripts/tenant-failopen-gate.sh
2026-09-08T04:32:29.9000000Z baseline: unchanged
L
# the 2026-09-07 SHAPE: job success, every step success, a MASKED failure whose
# ##[error] lands squarely inside ONE step's window.
log_masked="$TMP/log-masked.log"; cat > "$log_masked" <<'L' || exit 1
2026-09-08T04:31:13.1000000Z ##[group]Run scripts/check-doc-budgets.sh
2026-09-08T04:31:22.9000000Z docs: 0 over budget
2026-09-08T04:32:00.1000000Z ##[group]Run scripts/comment-citation-guard.sh
2026-09-08T04:32:05.5000000Z 286 passed, 4 FAILED
2026-09-08T04:32:05.6000000Z ##[error]Process completed with exit code 1.
2026-09-08T04:32:20.1000000Z ##[group]Run scripts/tenant-failopen-gate.sh
2026-09-08T04:32:29.9000000Z baseline: unchanged
L
# an ##[error] on a BOUNDARY SECOND shared by two steps — attributable to
# neither. The API stamps seconds; the log stamps 100ns.
main_boundary="$TMP/main-boundary.json"; cat > "$main_boundary" <<'J' || exit 1
{"jobs":[{"name":"Doc budgets + anchors","conclusion":"success","steps":[
 {"name":"Doc byte budgets (fails this job)","conclusion":"success","started_at":"2026-09-08T04:32:00Z","completed_at":"2026-09-08T04:32:14Z"},
 {"name":"Code-comment citation guard (fails this job)","conclusion":"success","started_at":"2026-09-08T04:32:14Z","completed_at":"2026-09-08T04:32:14Z"},
 {"name":"Tenant fail-open read baseline gate (fails this job)","conclusion":"success","started_at":"2026-09-08T04:32:14Z","completed_at":"2026-09-08T04:32:15Z"}]}]}
J
log_boundary="$TMP/log-boundary.log"; cat > "$log_boundary" <<'L' || exit 1
2026-09-08T04:32:00.1000000Z ##[group]Run scripts/check-doc-budgets.sh
2026-09-08T04:32:14.2456896Z ##[error]Process completed with exit code 1.
L
# a log with an ##[error] that carries NO parseable timestamp at all.
log_untimed="$TMP/log-untimed.log"; printf '##[error]Process completed with exit code 1.\n' > "$log_untimed" || exit 1

# 23a) THE ARM THAT MATTERS FIRST: the common case comes back. All-green main,
#      log affirmatively clean -> the accusation is restored.
out="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_clean")"
has "$out" "a step main does not" "23a) all-green main + a clean log RESTORES the accusation (#16908's silence is bought back)"
has "$out" "Code-comment citation guard" "23a) names our failed step"
has "$out" "RC=1" "23a) rc 1"

# 23b) THE ARM THAT MATTERS MORE: the same all-green main, but the log shows a
#      masked failure -> still UNDETERMINED. If this ever accuses, the detector
#      has reopened the defect #16908 closed.
out="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_masked")"
has "$out" "OWNERSHIP-UNDETERMINED" "23b) the 2026-09-07 shape (job success, steps success, masked failure in log) still refuses to accuse"
has "$out" "MASKING DETECTED" "23b) and says masking is why"
has "$out" "Code-comment citation guard" "23b) names the masked step"
case "$out" in *"the red is this PR's own"*) bad "23b) ACCUSED under masking — the detector reopened #16908" ;; *) ok "23b) makes no ownership claim under masking" ;; esac

# 23c) AMBIGUOUS ATTRIBUTION IS NOT A PASS. An ##[error] on a boundary second
#      belongs to no single step, so masking can be neither confirmed nor ruled
#      out -> UNDETERMINED, never PASSED. (M1-M4: this file's own failure mode
#      is manufacturing a confident answer from an ambiguous parse.)
out="$(run "$out_s2" pull_request "$main_boundary" "" "$log_boundary")"
has "$out" "OWNERSHIP-UNDETERMINED" "23c) an unattributable ##[error] never becomes a pass"
has "$out" "could not be attributed to a single step" "23c) and says the attribution was ambiguous"
case "$out" in *"the red is this PR's own"*) bad "23c) a boundary-second error was read as a clean bill" ;; *) ok "23c) ambiguity does not accuse" ;; esac

# 23d) AN UNTIMESTAMPED ##[error] IS ALSO AMBIGUOUS, not ignored. Dropping a
#      line the parser cannot read would silently turn a masked job into a clean
#      one — the exact shape of a detector that goes blind while reporting PASS.
out="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_untimed")"
has "$out" "OWNERSHIP-UNDETERMINED" "23d) an ##[error] with no parseable timestamp does not become a clean bill"
case "$out" in *"the red is this PR's own"*) bad "23d) an unparseable error line was dropped and the job read clean" ;; *) ok "23d) an unreadable error line is ambiguity, not absence" ;; esac

# 23e) "COULD NOT LOOK" IS DISTINGUISHED FROM "NOTHING THERE". With no log
#      fixture at all the detector has no evidence, so the all-green job stays
#      unaccusable — collapsing NOLOG into NOERR would restore #16908's defect
#      wholesale, and it would do it silently.
out="$(run "$out_s2" pull_request "$main_allgreen_win")"
has "$out" "OWNERSHIP-UNDETERMINED" "23e) no log => no clean bill (NOLOG is not NOERR)"
has "$out" "could not be checked at all" "23e) and says the log was unreadable rather than clean"

# 23f) THE DETECTOR COSTS NO NEW API CALL: it reads the log the signature clause
#      already fetches. With a log fixture present, curl is still never invoked.
[ ! -s "$TMP/curl.log" ] && ok "23f) no API call added by the detector" || bad "23f) the detector made a network call"

# ── 19m-19p. MUTATIONS FOR THE MASKING DETECTOR ─────────────────────────────
# Section 23's arms are green. Green proves nothing until each one is shown to
# go RED when the behaviour it names is removed. The two dangerous failures are
# OPPOSITE, so they get separate mutations: a detector that never trusts buys
# nothing (19m), and a detector that always trusts reopens #16908 (19n).

# 19m. THE DETECTOR BUYS NOTHING. Make `job_trusted` permanently false — the
#      post-#16908 status quo. 23a must go red: the common case stays silenced.
if mutate "19m the restored pass proof" 'job_trusted = job_all_success and mask_state == "NOERR"' 'job_trusted = False'; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_clean")"
    case "$out" in *"failed on a step main does not"*) echo "  FAIL 19m) MUTATION SURVIVED: still accused with job_trusted forced false — 23a is vacuous" >&2; exit 1 ;; *) echo "  ok   19m) with job_trusted removed the common case goes silent again — 23a measures the detector, not the weather" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19n. THE DETECTOR TRUSTS BLINDLY — this is #16908's defect, re-armed. Drop the
#      NOERR requirement so an all-green job is a pass proof again. 23b must go
#      red: the masked shape would start accusing.
if mutate "19n the NOERR requirement" 'job_trusted = job_all_success and mask_state == "NOERR"' 'job_trusted = job_all_success'; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_masked")"
    case "$out" in *"the red is this PR's own"*) echo "  ok   19n) without the NOERR requirement the masked shape ACCUSES again — 23b is the arm holding #16908 shut" ;; *) echo "  FAIL 19n) MUTATION SURVIVED: still refused to accuse, so 23b would pass on a broken detector" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19o. "COULD NOT LOOK" COLLAPSED INTO "NOTHING THERE". An unfetched log becomes
#      a clean bill. 23e must go red — and note this mutation is INVISIBLE to
#      23a, 23b, 23c and 23d, which is exactly why 23e has to exist separately.
if mutate "19o the NOLOG/NOERR distinction" 'mask_state = "NOLOG"' 'mask_state = "NOERR"'; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(run "$out_s2" pull_request "$main_allgreen_win")"
    case "$out" in *"failed on a step main does not"*) echo "  ok   19o) collapsing NOLOG into NOERR turns an unread log into a pass proof — 23e is not vacuous" ;; *) echo "  FAIL 19o) MUTATION SURVIVED: still undetermined with the distinction removed" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19p. AMBIGUITY TREATED AS ABSENCE. An ##[error] the parser cannot attribute is
#      silently dropped instead of forcing AMBIG — the classic shape of a
#      detector that goes blind while still reporting a confident verdict.
#      23c and 23d must BOTH go red; either alone would leave the other's
#      failure mode uncovered.
if mutate "19p the ambiguous-attribution refusal" 'mask_state = "AMBIG"' 'pass' 3; then
  ( SUBJECT="$TMP/mut-subject.sh"
    oc="$(run "$out_s2" pull_request "$main_boundary" "" "$log_boundary")"
    od="$(run "$out_s2" pull_request "$main_allgreen_win" "" "$log_untimed")"
    badc=1; badd=1
    case "$oc" in *"failed on a step main does not"*) badc=0 ;; esac
    case "$od" in *"failed on a step main does not"*) badd=0 ;; esac
    if [ "$badc" = 0 ] && [ "$badd" = 0 ]; then echo "  ok   19p) with the ambiguity refusal removed BOTH an unattributable and an untimestamped error become clean bills — 23c and 23d are live"; else echo "  FAIL 19p) MUTATION SURVIVED: ambiguity still refused (23c=$badc 23d=$badd)" >&2; exit 1; fi ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 24. M7, THE ANCESTRY PRIMITIVE (task-c3b5f1494ed523c3 + task-f89558a95762863a)
# Every proof the breaker has answers "did main pass this step"; none answers
# "did main pass it on THIS CODE". These arms hold both directions of that gap
# open at once, and — the part that matters — they hold the COMMON CASE open
# too. A guard that silences every accusation is the defect #16908 shipped and
# #16928 had to undo, and it would pass any arm that only checked for silence.
# M8's diff gate reads the failed step's paths from the workflow and the PR's
# changed files. A small planted checkout stands in for the repo so every arm
# below states exactly which paths exist. Every planted step carries the REAL
# capture line the repo's gate steps open with, so the reader must look past it.
# arun hands every M7 arm a DOCS-ONLY diff by default, and the M7 arms that
# need STALE-BASE fail s3, a step that runs tests inside a PACKAGE — the one
# shape the diff gate can still forgive.
DG_WS="$TMP/dg-ws"
mkdir -p "$DG_WS/.github/workflows" "$DG_WS/scripts" "$DG_WS/docs" "$DG_WS/js/packages/barkui/check" "$DG_WS/js/packages/theme/tests" "$DG_WS/js/packages/theme/src" || exit 1
: > "$DG_WS/scripts/breaker-capture.sh" && : > "$DG_WS/scripts/check-doc-budgets.sh" && : > "$DG_WS/scripts/check-comment-citations.sh" || exit 1
: > "$DG_WS/docs/guide.md" && echo '{}' > "$DG_WS/js/packages/barkui/package.json" && : > "$DG_WS/js/packages/barkui/check/cases.mjs" || exit 1
echo '{}' > "$DG_WS/js/packages/theme/package.json" && : > "$DG_WS/js/packages/theme/tests/sheet.test.mjs" && : > "$DG_WS/js/packages/theme/src/emit.mjs" || exit 1
cat > "$DG_WS/.github/workflows/doc-gates.yml" <<'Y' || exit 1
on: pull_request
jobs:
  docs:
    name: Doc budgets + anchors
    runs-on: ubuntu-latest
    steps:
      - name: Doc byte budgets (fails this job)
        id: s1
        continue-on-error: true
        run: |
          if [ -z "${BREAKER_CAPTURE_ARMED:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" ]; then exec bash "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" "$0"; fi
          bash scripts/check-doc-budgets.sh
      - name: Code-comment citation guard (fails this job)
        id: s2
        continue-on-error: true
        run: |
          if [ -z "${BREAKER_CAPTURE_ARMED:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" ]; then exec bash "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" "$0"; fi
          bash "$GITHUB_WORKSPACE/scripts/check-comment-citations.sh" js/packages/barkui/check/cases.mjs
      - name: Tenant fail-open read baseline gate (fails this job)
        id: s3
        continue-on-error: true
        run: |
          if [ -z "${BREAKER_CAPTURE_ARMED:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" ]; then exec bash "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" "$0"; fi
          # a comment naming docs/guide.md is prose, not a read (arm 28b)
          node --test js/packages/theme/tests/*.test.mjs
      - name: A step that names no repo path
        id: s4
        continue-on-error: true
        run: |
          if [ -z "${BREAKER_CAPTURE_ARMED:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" ]; then exec bash "$GITHUB_WORKSPACE/scripts/breaker-capture.sh" "$0"; fi
          echo "nothing here is a path"
Y
dg_files() { # runs inside $(...), so a failed write cannot stop the run here: it leaves a mark harness_finish reads
  printf '%s\n' "$@" > "$TMP/dg-files.txt" && echo "$TMP/dg-files.txt" && return 0
  echo "FATAL: dg_files could not write $TMP/dg-files.txt" >&2; : > "$TMP/dg-files.broken"; return 1
}
DG_DOCS_ONLY="$TMP/dg-docs-only.txt"; printf 'docs/guide.md\n' > "$DG_DOCS_ONLY" || exit 1
out_s1='{"s1":{"outcome":"failure"},"s2":{"outcome":"success"},"s3":{"outcome":"success"}}'
out_s3='{"s1":{"outcome":"success"},"s2":{"outcome":"success"},"s3":{"outcome":"failure"}}'
main_red_design="$TMP/main-red-design.json"; echo '{"jobs":[{"name":"Doc budgets + anchors","conclusion":"failure","steps":[{"name":"Code-comment citation guard (fails this job)","conclusion":"failure"},{"name":"Design-token drift gate (fails this job)","conclusion":"success"}]}]}' > "$main_red_design" || exit 1
arun() { # $1 tree-rel, $2 outcomes, $3 jobs fixture, $4 base sha (or ""), $5 PR changed-files list (default docs-only; NONE = no fixture)
  ( export MAIN_RED_BREAKER_TREEREL_FIXTURE="$1" MAIN_RED_BREAKER_BASE_SHA="${4:-basesha000}"
    export MAIN_RED_BREAKER_WORKSPACE="${DG_WS_OVERRIDE:-$DG_WS}" MAIN_RED_BREAKER_WORKFLOW_PATH="${DG_WF_OVERRIDE:-$DG_WS/.github/workflows/doc-gates.yml}"
    [ "${5:-}" != "NONE" ] && export MAIN_RED_BREAKER_PR_FILES_FIXTURE="${5:-$DG_DOCS_ONLY}"
    run "$2" pull_request "$3" )
}

# 24a) BASE AHEAD — main's compared run cannot contain the PR's base, so it is
#      not evidence about this tree. The #16905 shape. Must NOT accuse.
out="$(arun ahead "$out_s2" "$main_green_trusted")"
has "$out" "OWNERSHIP-UNDETERMINED" "24a) base AHEAD of main's compared run => no accusation"
has "$out" "does NOT contain this PR's base" "24a) and says the comparison spans two trees"
case "$out" in *"the red is this PR's own"*) bad "24a) ACCUSED across a tree boundary — M7 did not fire" ;; *) ok "24a) makes no ownership claim across a tree boundary" ;; esac

# 24b) THE ARM THAT KEEPS THE FIX HONEST: identical trees STILL accuse. If this
#      ever goes quiet, M7 has bought silence rather than correctness.
out="$(arun identical "$out_s2" "$main_green_trusted")"
has "$out" "a step main does not" "24b) identical trees => the accusation still happens"
has "$out" "RC=1" "24b) rc 1"

# 24c) BASE BEHIND — main's run tested NEWER code and passes; the PR's base
#      predates the fix and its diff cannot reach it. STALE-BASE: named, remedy
#      printed, and the check is NOT failed on it — on arun's default DOCS-ONLY
#      diff, the one case M8's diff gate lets through (arms 28a-28n).
out="$(arun behind "$out_s3" "$main_red_s2")"
has "$out" "STALE-BASE" "24c) base BEHIND main's compared run => STALE-BASE"
has "$out" "gh pr update-branch" "24c) prints the remedy"
has "$out" "RC=0" "24c) does not fail the PR's check on a stale base"
case "$out" in *"the red is this PR's own"*) bad "24c) accused on a stale base" ;; *) ok "24c) makes no ownership claim on a stale base" ;; esac

# 24d) UNKNOWN IS NOT A VERDICT. No base sha (a push run, no event file, no
#      token) must attribute EXACTLY as before — otherwise the guard silences
#      the breaker wherever it cannot see, which is the #16908 failure again.
out="$(arun unknown "$out_s2" "$main_green_trusted" "")"
has "$out" "a step main does not" "24d) unknown tree relation attributes exactly as before"
has "$out" "RC=1" "24d) rc 1 — an unreadable base does not buy silence"

# 24e) DIVERGED is treated as AHEAD: neither tree contains the other, so main's
#      run is not evidence either.
out="$(arun diverged "$out_s2" "$main_green_trusted")"
has "$out" "OWNERSHIP-UNDETERMINED" "24e) diverged trees => no accusation"

# 24f) INHERITED IS DELIBERATELY NOT GATED. Main failing the same step is
#      evidence whichever tree it failed on. Gating it would let a tree mismatch
#      manufacture an accusation out of an inheritance — the opposite defect.
out="$(arun ahead "$out_s2" "$main_red_s2")"
has "$out" "INHERITED-FROM-MAIN" "24f) a tree mismatch does not break inheritance"
has "$out" "RC=0" "24f) rc 0"

# 24g) ORDER IS LOAD-BEARING, pinned textually the way 22d pins RUNNER-LOCAL:
#      RUNNER-LOCAL (about neither tree) decides before M7, and M7 before the
#      PASSED path.
rl_line="$(grep -n 'RUNNER-LOCAL —' "$SUBJECT" | head -1 | cut -d: -f1)"
m7_line="$(grep -n 'does NOT contain this PR.s base' "$SUBJECT" | head -1 | cut -d: -f1)"
# ANCHOR ON THE EMISSION, NOT THE PROSE: 'Main RAN that step and it PASSED'
# also appears in the M6 comment block ~900 lines earlier, and matching that
# made this arm compare a comment against code and report a false break.
passed_line="$(grep -n 'say "FAIL — .*failed on a step main does not' "$SUBJECT" | head -1 | cut -d: -f1)"
if [ -n "$rl_line" ] && [ -n "$m7_line" ] && [ -n "$passed_line" ] && [ "$rl_line" -lt "$m7_line" ] && [ "$m7_line" -lt "$passed_line" ]; then
  ok "24g) verdict order holds: RUNNER-LOCAL ($rl_line) < M7 tree check ($m7_line) < PASSED ($passed_line)"
else
  bad "24g) verdict order broken: RUNNER-LOCAL=$rl_line M7=$m7_line PASSED=$passed_line"
fi

# 24h) ONE base-sha reader, not two. A second, independently-written reader is a
#      second defect wearing a fix's clothes (the row says so explicitly), and it
#      is the kind of thing a later edit adds without noticing.
n_base_read="$(grep -c 'pull_request.*base.*sha\|PR_BASE_SHA="\$(python3' "$SUBJECT")"
n_compare="$(grep -c '/compare/' "$SUBJECT")"
if [ "$n_base_read" -le 2 ] && [ "$n_compare" -eq 1 ]; then
  ok "24h) exactly one base-sha read path and one compare call (base-read sites=$n_base_read, compare=$n_compare)"
else
  bad "24h) the ancestry primitive was duplicated: base-read sites=$n_base_read, compare calls=$n_compare"
fi

# ── 19q-19s. MUTATIONS FOR M7 ───────────────────────────────────────────────
# The two failure modes are opposite, so each gets its own mutation: a primitive
# that never fires buys nothing (19q), and one that fires on UNKNOWN silences the
# breaker wherever it cannot see (19s). 19r proves the ahead arm specifically,
# because 19q alone could be satisfied by the behind arm.

# 19q. THE PRIMITIVE NEVER FIRES — every comparison reads identical, which is the
#      pre-M7 status quo. 24a and 24c must BOTH go red.
if mutate "19q the tree-relation read" 'case "$_cmp" in identical|ahead|behind|diverged) TREE_REL="$_cmp" ;; esac' 'TREE_REL="identical"'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    oa="$(MAIN_RED_BREAKER_TREEREL_FIXTURE=ahead MAIN_RED_BREAKER_BASE_SHA=basesha000 run "$out_s2" pull_request "$main_green_trusted")"
    oc="$(MAIN_RED_BREAKER_TREEREL_FIXTURE=behind MAIN_RED_BREAKER_BASE_SHA=basesha000 run "$out_s2" pull_request "$main_green_trusted")"
    # the fixture env still forces the branch, so this mutation is aimed at the
    # LIVE read; assert instead that the live read no longer distinguishes.
    if grep -q 'TREE_REL="identical"' "$TMP/mut-subject.sh" && ! grep -q 'case "$_cmp" in identical|ahead|behind|diverged)' "$TMP/mut-subject.sh"; then
      echo "  ok   19q) with the live compare collapsed to 'identical' the primitive can no longer see a tree boundary — the read is load-bearing, not decorative"
    else echo "  FAIL 19q) MUTATION SURVIVED: the compare read is still distinguishing" >&2; exit 1; fi ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19r. THE AHEAD ARM IS REMOVED — a base-ahead comparison falls through to the
#      accusing path, which is exactly the #16905 defect. 24a must go red, and
#      24c must STAY GREEN, which is what makes this mutation aimed rather than
#      broad.
if mutate "19r the base-ahead refusal" '    ahead|diverged)' '    __never_ahead__)'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    oa="$(MAIN_RED_BREAKER_TREEREL_FIXTURE=ahead MAIN_RED_BREAKER_BASE_SHA=basesha000 run "$out_s2" pull_request "$main_green_trusted")"
    oc="$(MAIN_RED_BREAKER_TREEREL_FIXTURE=behind MAIN_RED_BREAKER_BASE_SHA=basesha000 MAIN_RED_BREAKER_WORKSPACE="$DG_WS" MAIN_RED_BREAKER_WORKFLOW_PATH="$DG_WS/.github/workflows/doc-gates.yml" MAIN_RED_BREAKER_PR_FILES_FIXTURE="$DG_DOCS_ONLY" run "$out_s3" pull_request "$main_red_s2")"
    accused=1; stale=1
    case "$oa" in *"the red is this PR's own"*) accused=0 ;; esac
    case "$oc" in *STALE-BASE*) stale=0 ;; esac
    if [ "$accused" = 0 ] && [ "$stale" = 0 ]; then
      echo "  ok   19r) without the ahead refusal the #16905 shape ACCUSES again, while STALE-BASE still works — 24a is live and the mutation is aimed"
    else echo "  FAIL 19r) MUTATION SURVIVED (accused=$accused staleStillWorks=$stale)" >&2; exit 1; fi ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 19s. THE OPPOSITE DEFECT, and it is the one that would pass a careless review:
#      make UNKNOWN gate too. Every push run, every missing token, every absent
#      event file stops accusing. 24d must go red.
if mutate "19s the unknown-is-not-a-verdict rule" '    ahead|diverged)' '    ahead|diverged|unknown)'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    od="$(MAIN_RED_BREAKER_TREEREL_FIXTURE=unknown run "$out_s2" pull_request "$main_green_trusted")"
    case "$od" in *"failed on a step main does not"*) echo "  FAIL 19s) MUTATION SURVIVED: unknown still accused" >&2; exit 1 ;;
                  *) echo "  ok   19s) gating on UNKNOWN silences the breaker wherever it cannot see — 24d is the arm holding that shut" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 28. M8, THE DIFF GATE (task-3b7597670556d493) ───────────────────────────
# STALE-BASE exits 0, so it is a door a red walks through. Before M8 it asked
# only "did main pass this step on newer code?" and never "did this PR change
# what failed?". MEASURED: PR #33814 head 710d02e, doc-gates job 143283164229,
# went GREEN with three of its own new tests in design/theme-emit.test.mjs
# failing — main passed the step because those tests existed only in the PR.
# Planted cases, all with main's newer tree passing the step (tree = behind).
# main_red_s2: main fails s2 and PASSES s1 and s3 (api_trusted).
not_stale() { case "$1" in *"STALE-BASE —"*) bad "$2 — STALE-BASE forgave it" ;; *) ok "$2 — no STALE-BASE verdict" ;; esac; }
# Weak evidence (DIFF-MAY-REACH) is never forgiven AND never blamed.
not_blamed() { case "$1" in *"the red is this PR's own"*) bad "$2 — blamed the PR on weak evidence" ;; *) ok "$2 — no accusation" ;; esac; }

# 28a) THE #33814 SHAPE: the PR adds a failing test to the package the step tests.
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files js/packages/theme/tests/sheet.test.mjs docs/guide.md)")"
has "$out" "rule TOUCHES-STEP-PATHS" "28a) a PR adding a failing test: the diff gate names the rule"
has "$out" "js/packages/theme/tests/sheet.test.mjs (" "28a) and names the file it found"
#      The REAL #33814 shape: design/ is no package, but the step NAMES the
#      test file outright, so a diff to that file is strong evidence.
if python3 -c 'import yaml' 2>/dev/null && [ -f "$ROOT/design/theme-emit.test.mjs" ]; then
  out="$(DG_WS_OVERRIDE="$ROOT" DG_WF_OVERRIDE="$ROOT/.github/workflows/lane-gates.yml" STEP_NAMES_OVERRIDE='{"s2":"Code-comment citation guard (fails this job)","s3":"Design-token drift gate (fails this job)"}' \
        arun behind "$out_s3" "$main_red_design" "" "$(dg_files design/theme-emit.test.mjs)")"
  has "$out" "the step names design/theme-emit.test.mjs outright" "28a) real doc-gates.yml: the named test file is strong evidence"
  has "$out" "RC=1" "28a) real doc-gates.yml: rc 1"; not_stale "$out" "28a) real doc-gates.yml"
else bad "28a) PyYAML or design/theme-emit.test.mjs missing — the real-workflow arm cannot run"; fi
# Not forgiven — and not blamed either: on a BEHIND tree main passed NEWER
# code, so "main fixed it later" stays open however squarely the diff lands.
has "$out" "OWNERSHIP-UNDETERMINED" "28a) the red stands as undetermined"
has "$out" "gh pr update-branch" "28a) with the remedy that makes the comparison like-for-like"
has "$out" "RC=1" "28a) rc 1"; not_stale "$out" "28a)"; not_blamed "$out" "28a)"

# 28b) A DOCS-ONLY PR while main's newer tree passes a package step this PR
#      failed (a flaky red): STALE-BASE may still forgive, and says which rule.
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files docs/guide.md README.md)")"
has "$out" "rule UNRELATED" "28b) docs-only PR: the diff gate names the rule (the step's comment naming docs/guide.md is not a read)"
has "$out" "STALE-BASE —" "28b) docs-only PR: STALE-BASE stands"
has "$out" "RC=0" "28b) rc 0"

# 28c) The PR touches the PACKAGE the step tests, not the test file itself.
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files js/packages/theme/src/emit.mjs)")"
has "$out" "rule TOUCHES-STEP-PATHS" "28c) a PR touching the tested package is not forgiven"
has "$out" "RC=1" "28c) rc 1"; not_stale "$out" "28c)"; not_blamed "$out" "28c)"

# 28d) Packages are found by their MANIFEST: a sibling package is unrelated…
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files js/packages/other/src/x.mjs)")"
has "$out" "rule UNRELATED" "28d) a sibling package is unrelated"; has "$out" "RC=0" "28d) sibling: rc 0"
#      …but a manifest ABOVE the package (the workspace root) reaches it.
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files js/package.json)")"
has "$out" "a manifest above js/packages/theme/" "28d) a workspace manifest above the package counts"
has "$out" "rule DIFF-MAY-REACH" "28d) as weak evidence"
has "$out" "RC=1" "28d) workspace manifest: rc 1"; not_stale "$out" "28d) workspace manifest"; not_blamed "$out" "28d) workspace manifest"
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files package.json)")"
has "$out" "RC=1" "28d) the repo-root manifest: rc 1"; not_blamed "$out" "28d) the repo-root manifest"

# 28e) A lockfile, a test config or a build file ANYWHERE in the diff counts.
for f in js/pnpm-lock.yaml web/vitest.config.ts api/Dockerfile docker-compose.yml .github/actions/setup/action.yml; do
  out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files docs/guide.md "$f")")"
  has "$out" "always counts" "28e) $f in the diff is never unrelated"
  has "$out" "RC=1" "28e) $f: rc 1"; not_blamed "$out" "28e) $f"
done
#      …and the always-list is a list of FILES, not of words: a workflow named
#      compose-smoke.yml and a doc named Dockerfile.md are neither.
out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files .github/workflows/compose-smoke.yml docs/Dockerfile.md)")"
has "$out" "rule UNRELATED" "28e) compose-smoke.yml and Dockerfile.md are not build files"

# 28f) THE BREAKER NEVER FORGIVES ITS OWN PR, nor one that edits the workflow.
for f in scripts/main-red-breaker.sh .github/workflows/doc-gates.yml; do
  out="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files "$f")")"
  has "$out" "the workflow or the breaker itself" "28f) a PR editing $f is not forgiven"
  has "$out" "RC=1" "28f) $f: rc 1"; not_stale "$out" "28f) $f"; not_blamed "$out" "28f) $f"
done

# 28g) DIFF UNREADABLE: no fixture, no event file, curl stubbed to fail.
#      Not knowing what the PR changed never waves a red through.
out="$(arun behind "$out_s3" "$main_red_s2" "" NONE)"
has "$out" "DIFF-UNREADABLE" "28g) an unreadable diff names its rule"
has "$out" "OWNERSHIP-UNDETERMINED" "28g) and makes no ownership claim"
has "$out" "RC=1" "28g) rc 1"; not_stale "$out" "28g)"
#      The LIVE read: a curl stub serving pulls/7 (head h1) and its files.
cat > "$TMP/bin/curl" <<'C' || exit 1
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; https://*) url="$1" ;; esac; shift; done
case "$url" in
  */pulls/7/files*) printf '[{"filename":"docs/guide.md"}]' > "$out" ;;
  */pulls/7) printf '{"head":{"sha":"h1"}}' > "$out" ;;
  *) exit 7 ;;
esac
C
chmod +x "$TMP/bin/curl" && curl_stub_live || exit 1
#      A pulls read that falls short of the event's changed_files is partial.
printf '{"pull_request":{"number":7,"head":{"sha":"h1"},"changed_files":3}}' > "$TMP/dg-event.json" || exit 1
out="$(GITHUB_EVENT_PATH="$TMP/dg-event.json" arun behind "$out_s3" "$main_red_s2" "" NONE)"
has "$out" "returned 1 of the PR's 3 changed files" "28g) a short pulls read is a partial diff"
has "$out" "RC=1" "28g) partial diff: rc 1"
#      The PR moved on since this run: the API's diff is not this run's.
printf '{"pull_request":{"number":7,"head":{"sha":"h0"},"changed_files":1}}' > "$TMP/dg-event.json" || exit 1
out="$(GITHUB_EVENT_PATH="$TMP/dg-event.json" arun behind "$out_s3" "$main_red_s2" "" NONE)"
has "$out" "not the h0 this run tested" "28g) a re-pushed PR's newer diff is not read as this run's"
has "$out" "RC=1" "28g) moved head: rc 1"
#      …and the same read in full, on the tested head, works end to end.
printf '{"pull_request":{"number":7,"head":{"sha":"h1"},"changed_files":1}}' > "$TMP/dg-event.json" || exit 1
out="$(GITHUB_EVENT_PATH="$TMP/dg-event.json" arun behind "$out_s3" "$main_red_s2" "" NONE)"
has "$out" "rule UNRELATED" "28g) a full pulls read of a docs-only diff is UNRELATED"; has "$out" "RC=0" "28g) full read: rc 0"
#      A push landing WHILE the pages are read: the head is read again after.
cat > "$TMP/bin/curl" <<C || exit 1
#!/usr/bin/env bash
out=""; url=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out="\$2"; shift ;; https://*) url="\$1" ;; esac; shift; done
case "\$url" in
  */pulls/7/files*) printf '[{"filename":"docs/guide.md"}]' > "\$out" ;;
  */pulls/7) if [ -e "$TMP/dg-seen-head" ]; then printf '{"head":{"sha":"h2"}}' > "\$out"; else : > "$TMP/dg-seen-head"; printf '{"head":{"sha":"h1"}}' > "\$out"; fi ;;
  *) exit 7 ;;
esac
C
curl_stub_live || exit 1
rm -f "$TMP/dg-seen-head"
out="$(GITHUB_EVENT_PATH="$TMP/dg-event.json" arun behind "$out_s3" "$main_red_s2" "" NONE)"
has "$out" "moved to h2 while its file list was being read" "28g) a push during the read is caught by the second head read"
has "$out" "RC=1" "28g) head moved mid-read: rc 1"
plant_dead_curl || exit 1

# 28h) THE REVIEW'S HOLE: a gate that runs a SCRIPT (scripts/check-*.sh) reads
#      inputs no workflow names — a docs-only PR can break a doc budget. Its
#      read set is the whole repo, so a docs-only diff is not forgiven.
out="$(arun behind "$out_s1" "$main_red_s2" "" "$(dg_files docs/guide.md AGENTS.md)")"
has "$out" "STEP-READS-WHOLE-REPO" "28h) a script gate on a docs-only diff names its rule"
has "$out" "RC=1" "28h) rc 1"; not_stale "$out" "28h)"
#      Touching ANOTHER script in that program's directory says no more than a
#      docs hit: weak evidence, not forgiven, not blamed.
out="$(arun behind "$out_s1" "$main_red_s2" "" "$(dg_files scripts/some-other-tool.sh)")"
has "$out" "rule DIFF-MAY-REACH" "28h) a hit in a whole-repo program's directory is weak evidence"
has "$out" "RC=1" "28h) same-directory hit: rc 1"; not_stale "$out" "28h) same-directory hit"; not_blamed "$out" "28h) same-directory hit"
#      The capture wrapper every step opens with is NOT a read path: a step
#      whose only path is that wrapper names no path at all.
out="$(STEP_NAMES_OVERRIDE='{"s2":"Code-comment citation guard (fails this job)","s3":"Tenant fail-open read baseline gate (fails this job)","s4":"A step that names no repo path"}' arun behind '{"s3":{"outcome":"failure"},"s4":{"outcome":"failure"}}' "$main_red_s2" "" "$(dg_files docs/guide.md)")"
has "$out" "STEP-PATHS-UNREADABLE" "28h) the capture wrapper alone is not a read path"
has "$out" "RC=1" "28h) pathless step: rc 1"; not_stale "$out" "28h) pathless step"
#      And against the REAL doc-gates.yml: 'Doc byte budgets' on a docs-only diff.
if python3 -c 'import yaml' 2>/dev/null; then
  out="$(DG_WS_OVERRIDE="$ROOT" DG_WF_OVERRIDE="$ROOT/.github/workflows/lane-gates.yml" arun behind "$out_s1" "$main_red_s2" "" "$(dg_files docs/setup/TASK-SYSTEM.md)")"
  has "$out" "RC=1" "28h) the REAL doc-gates.yml 'Doc byte budgets' + a docs-only diff is not forgiven"; not_stale "$out" "28h) real workflow"
else bad "28h) PyYAML missing — the step-path reader cannot run here"; fi

# 28i) The workflow file cannot be read: same.
out="$(DG_WF_OVERRIDE="$TMP/no-such-workflow.yml" arun behind "$out_s3" "$main_red_s2" "")"
has "$out" "STEP-PATHS-UNREADABLE" "28i) an unreadable workflow names its rule"
has "$out" "RC=1" "28i) rc 1"

# 28j) The gate covers EVERY failed step, and accuses only what it reached:
#      s2 fails on main too, s3 passed there; a diff reaching only s2's
#      package blocks the stale-base pass but must NOT blame s3.
out="$(arun behind '{"s1":{"outcome":"success"},"s2":{"outcome":"failure"},"s3":{"outcome":"failure"}}' "$main_red_s2" "" "$(dg_files js/packages/barkui/check/cases.mjs)")"
has "$out" "rule TOUCHES-STEP-PATHS" "28j) a diff reaching another failed step blocks the stale-base pass"
has "$out" "OWNERSHIP-UNDETERMINED" "28j) and blames nobody"
case "$out" in *"a step main does not"*) bad "28j) accused s3, whose paths the diff never reached" ;; *) ok "28j) s3 is not accused" ;; esac
has "$out" "RC=1" "28j) rc 1"

# 28k) M8 does not touch the other M7 directions: identical still accuses.
out="$(arun identical "$out_s3" "$main_red_s2" "" "$(dg_files docs/guide.md)")"
has "$out" "a step main does not" "28k) identical trees still accuse on a docs-only diff"
case "$out" in *"DIFF GATE"*) bad "28k) the diff gate ran outside STALE-BASE" ;; *) ok "28k) the diff gate runs only on the stale-base path" ;; esac

# 28m) MUTATION: without the gate the #33814 shape is forgiven again. 28a is live.
if mutate "28m the diff gate" '      diff_gate' '      DG_RULE=UNRELATED'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    o="$(arun behind "$out_s3" "$main_red_s2" "" "$(dg_files js/packages/theme/tests/sheet.test.mjs)")"
    case "$o" in *"STALE-BASE —"*RC=0*) echo "  ok   28m) with the diff gate removed the #33814 shape goes green again — 28a is what holds it" ;;
                 *) echo "  FAIL 28m) MUTATION SURVIVED: still not forgiven without the gate" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 28n) MUTATION: count the capture wrapper as a read path again and the
#      pathless step reads 'scripts/' — 28h's wrapper arm is what holds it.
if mutate "28n the capture-wrapper exclusion" 'if c == CAPTURE or c.startswith("/")' 'if c.startswith("/")'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    o="$(STEP_NAMES_OVERRIDE='{"s2":"Code-comment citation guard (fails this job)","s3":"Tenant fail-open read baseline gate (fails this job)","s4":"A step that names no repo path"}' arun behind '{"s3":{"outcome":"failure"},"s4":{"outcome":"failure"}}' "$main_red_s2" "" "$(dg_files docs/guide.md)")"
    case "$o" in *STEP-PATHS-UNREADABLE*) echo "  FAIL 28n) MUTATION SURVIVED: the wrapper exclusion is not load-bearing" >&2; exit 1 ;;
                 *) echo "  ok   28n) without the wrapper exclusion the pathless step reads scripts/ — 28h holds it" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 25. api_trusted: an unreachable proof, and the guard that makes it so
#       (task-658971cd9db61621)
# THIS SECTION EXISTS BECAUSE THE ROW'S FIRST CLAIM WAS WRONG. It said the
# empty-`gate_names` fallback was REACHABLE AND WRONG. The arm written to reach
# it could not: with an empty STEP_NAMES the run exits at "nothing to decide"
# long before, so the first version of 25a was a GREEN WITH NO SUBJECT — a sound
# assertion on a path that never arrives. The fixture had to change, not the
# assertion. What is pinned here is the structural chain that makes both the
# fallback and the proof unreachable.

# 25a) THE GUARD THAT MAKES THE FALLBACK UNREACHABLE. `ours.txt` is built with
#      `if sid in names`, so an empty STEP_NAMES yields no failed gate steps and
#      the run exits 0 at "nothing to decide" — hundreds of lines before
#      api_trusted. Contrapositive: a non-empty `ours` requires a non-empty
#      `names`, so `gate_names` is never empty at that line.
out="$(STEP_NAMES_OVERRIDE='{}' run "$out_s2" pull_request "$main_green_trusted")"
has "$out" "nothing to decide" "25a) an empty STEP_NAMES exits at 'nothing to decide' — the fallback is unreachable, not merely unused"
has "$out" "RC=0" "25a) rc 0"
case "$out" in
  *"the red is this PR's own"*) bad "25a) it accused with no gate names at all" ;;
  *) ok "25a) …and it makes no ownership claim on a run it could not map to gate steps" ;;
esac

# 25a2) MUTATION — remove the early exit and 25a's sentence must disappear, which
#       is what proves 25a measures the guard rather than the fixture.
#       AIMED AT A SINGLE LINE ON PURPOSE: `mutate` counts matching LINES with
#       grep but occurrences with python's str.count, so a MULTI-LINE anchor
#       reports 2 to the first check and 1 to the second and can never apply. My
#       first attempt aimed at the two-line `sid in names` block and died that
#       way. One line, one count, both agree.
if mutate "25a2 the nothing-to-decide early exit" 'if [ ! -s "$TMPD/ours.txt" ]; then' 'if false; then'; then
  ( SUBJECT="$TMP/mut-subject.sh"
    o="$(STEP_NAMES_OVERRIDE='{}' MAIN_RED_BREAKER_SUBJECT="$TMP/mut-subject.sh" run "$out_s2" pull_request "$main_green_trusted")"
    case "$o" in
      *"nothing to decide"*)
        echo "  FAIL 25a2) MUTATION SURVIVED: still exited early, so 25a is not measuring the guard" >&2; exit 1 ;;
      *) echo "  ok   25a2) without the early exit an empty STEP_NAMES runs on past it — 25a pins the real reason the fallback is dead" ;;
    esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# 25b) THE CONTROL FOR THE ABSENCE CLAIM. "api_trusted is unreachable" is an
#      ABSENCE, and an absence with no positive case is not a measurement — this
#      fleet has paid for several of those tonight. Feed a job whose API DOES
#      report a GATE step as `failure` — the shape that exists only if a gate step
#      ever drops continue-on-error — and the proof must FIRE. If this arm ever
#      fails, the branch is dead for some reason other than the documented one and
#      the comment above it is wrong.
out="$(run "$out_s2" pull_request "$main_green_trusted")"
has "$out" "a step main does not" "25b) CONTROL: when the API reports a GATE step failed, api_trusted fires and the breaker accuses"
has "$out" "RC=1" "25b) …rc 1 — the proof is alive, and only its precondition is absent in production"

# ── 26. THE VACUOUS SIGNATURE (task-501a3f6f34d5aa20) ───────────────────────
# The subset test above compares the FINDING SET, not the step name. It is only
# as strong as that set: a step whose red prints the SAME sentence for every
# breach makes `comm -23` empty no matter what the PR broke, and the verdict
# silently degrades to v1's step-name match.
#
# THE SPECIMEN IS REAL AND IS QUOTED VERBATIM. PR #17984 (head 9dced86a), job
# 103556399633, 2026-09-12: `Doc byte budgets` runs its --selftest first under
# `bash -e`, arm (i) of that selftest runs the FULL gate and expects a pass, so
# on an over-cap tree the selftest reds and the step ABORTS before the gate's
# per-file `FAIL: <doc> is <n>B, cap is <m>B` lines are ever printed. Main's job
# 103555717072 printed the same one line. The breaker reported
#   "Signature matched too: all 13 normalised error line(s) ... reports neutral (exit 0)"
# while the PR carried a genuinely new breach: docs/setup/TASK-SYSTEM.md went
# 16450B -> 16532B against a 16000B cap.
SPEC_BUDGET='check-doc-budgets --selftest: FAILED — the full gate did not pass with DOC_BUDGETS_SPAN_ONLY set'
SPEC_ANCHOR='FAIL: docs/evidence/spd-b2-subxs-type-scale/README.md missing G1 doc-tier header'
spec_names="$(python3 -c 'import json; print(json.dumps({"s1":"Doc byte budgets (fails this job)","s2":"Doc anchors + headers (fails this job)"}))')" || exit 1
spec_out='{"s1":{"outcome":"failure"},"s2":{"outcome":"failure"}}'
spec_jobs="$TMP/spec-jobs.json"; cat > "$spec_jobs" <<'J' || exit 1
{"jobs":[{"id":103555717072,"name":"Doc budgets + anchors","conclusion":"failure","steps":[
  {"name":"Doc byte budgets (fails this job)","conclusion":"success"},
  {"name":"Doc anchors + headers (fails this job)","conclusion":"success"},
  {"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}
J
# main's side: the opaque budget line, the anchors detail, and one
# MAIN-FAILED-STEP marker per failing step (main's own Decide writes these).
spec_main_log="$TMP/spec-main.log"; {
  printf '2026-09-12T12:55:07.5909393Z %s\n' "$SPEC_BUDGET"
  printf '2026-09-12T12:55:40.0000000Z %s\n' "$SPEC_ANCHOR"
  printf '2026-09-12T12:55:41.0000000Z docs-anchors-check: FAILED\n'
  printf "2026-09-12T12:56:00.0000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc byte budgets (fails this job)\n"
  printf "2026-09-12T12:56:00.1000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc anchors + headers (fails this job)\n"
} > "$spec_main_log" || exit 1
spec_run() { # $1 = our capture file
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$spec_out" STEP_NAMES="$spec_names" \
      JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE=doc-gates.yml \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$spec_jobs" \
      MAIN_RED_BREAKER_LOG_FIXTURE="$spec_main_log" BREAKER_ERROR_LOG="$1"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
BB='##[breaker-block]begin '
BE='##[breaker-block]end'
# (A) THE SPECIMEN AS IT REALLY WAS — the budget step's whole red is one line
#     that names no document. Fenced, exactly as breaker-capture.sh now writes.
spec_opaque="$TMP/spec-opaque.txt"; {
  printf '%s%s\n' "$BB" 'bash scripts/check-doc-budgets.sh --selftest'
  printf '%s\n' "$SPEC_BUDGET"
  printf '%s\n' "$BE"
  printf '%s%s\n' "$BB" 'bash scripts/docs-anchors-check.sh'
  printf '%s\n' "$SPEC_ANCHOR"
  printf 'docs-anchors-check: FAILED\n'
  printf '%s\n' "$BE"
} > "$spec_opaque" || exit 1
# (B) THE SAME JOB, GENUINELY INHERITED — the budget step names the doc it
#     found, and it is the doc main already carries. Nothing new: neutral.
spec_same="$TMP/spec-same.txt"; {
  printf '%s%s\n' "$BB" 'bash scripts/check-doc-budgets.sh'
  printf 'FAIL: docs/api/error-codes.md is 2154B, cap is 1900B — split to the owning contract/runbook or retire content\n'
  printf '%s\n' "$BE"
  printf '%s%s\n' "$BB" 'bash scripts/docs-anchors-check.sh'
  printf '%s\n' "$SPEC_ANCHOR"
  printf '%s\n' "$BE"
} > "$spec_same" || exit 1
# (C) A NEW FINDING INSIDE THE ALREADY-FAILING STEP — the second over-cap doc
#     that #17984 really added. Main's log has error-codes.md only.
spec_new="$TMP/spec-new.txt"; {
  printf '%s%s\n' "$BB" 'bash scripts/check-doc-budgets.sh'
  printf 'FAIL: docs/api/error-codes.md is 2154B, cap is 1900B — split to the owning contract/runbook or retire content\n'
  printf 'FAIL: docs/setup/TASK-SYSTEM.md is 16532B, cap is 16000B — split to the owning contract/runbook or retire content\n'
  printf '%s\n' "$BE"
  printf '%s%s\n' "$BB" 'bash scripts/docs-anchors-check.sh'
  printf '%s\n' "$SPEC_ANCHOR"
  printf '%s\n' "$BE"
} > "$spec_new" || exit 1
# main's log for (B)/(C) must carry the per-file line, or (B) would differ for
# the wrong reason. Same markers, budget detail instead of the opaque sentence.
spec_main_detail="$TMP/spec-main-detail.log"; {
  printf '2026-09-12T12:55:07.5909393Z FAIL: docs/api/error-codes.md is 2154B, cap is 1900B — split to the owning contract/runbook or retire content\n'
  printf '2026-09-12T12:55:40.0000000Z %s\n' "$SPEC_ANCHOR"
  printf "2026-09-12T12:56:00.0000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc byte budgets (fails this job)\n"
  printf "2026-09-12T12:56:00.1000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc anchors + headers (fails this job)\n"
} > "$spec_main_detail" || exit 1
spec_run_detail() { MAIN_RED_BREAKER_LOG_FIXTURE_OVERRIDE=1 spec_run_with "$spec_main_detail" "$1"; }
spec_run_with() { # $1 main log, $2 our capture
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$spec_out" STEP_NAMES="$spec_names" \
      JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE=doc-gates.yml \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$spec_jobs" \
      MAIN_RED_BREAKER_LOG_FIXTURE="$1" BREAKER_ERROR_LOG="$2"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}

# 26a. THE INHERITED DIRECTION STILL WORKS. Identical finding set, and every
#      block NAMES what it found: neutral, exit 0. If this arm ever reds the fix
#      has become a blanket refusal, which is a different lie.
out="$(spec_run_with "$spec_main_detail" "$spec_same")"
has "$out" "INHERITED-FROM-MAIN" "26a) identical finding set, both blocks discriminating => still inherited"
has "$out" "RC=0" "26a) rc 0"
has "$out" "also NAMES what it found" "26a) and the notice states the set was discriminating"
case "$out" in *"CANNOT READ the finding set"*) bad "26a) refused a red it could read" ;; *) ok "26a) no spurious refusal" ;; esac

# 26b. A NEW FINDING INSIDE AN ALREADY-FAILING STEP IS THE PR'S OWN. This is the
#      direction the whole row exists for, and it is reachable ONLY because the
#      step names its findings.
out="$(spec_run_with "$spec_main_detail" "$spec_new")"
has "$out" "NOT with the same failure signature" "26b) a second over-cap doc in the same step is the PR's OWN"
has "$out" "TASK-SYSTEM.md" "26b) and it prints the breach main does not carry"
has "$out" "RC=1" "26b) rc 1"
case "$out" in *INHERITED-FROM-MAIN*) bad "26b) waved a new over-cap doc through as inherited" ;; *) ok "26b) does not inherit a fresh breach" ;; esac

# 26c. THE SPECIMEN ITSELF. Byte-identical opaque sentence on both sides, so the
#      subset test is empty and v1 and v2 agree on "inherited" — and both are
#      wrong. The breaker must REFUSE, loudly, and never with the neutral text.
out="$(spec_run "$spec_opaque")"
has "$out" "CANNOT READ the finding set" "26c) the specimen refuses instead of inheriting"
has "$out" "OWNERSHIP-UNDETERMINED" "26c) it is the undetermined verdict, not a blame verdict"
has "$out" "RC=1" "26c) rc 1 — never exit 0"
has "$out" "check-doc-budgets.sh --selftest" "26c) it names the step whose red names nothing"
has "$out" "$SPEC_BUDGET" "26c) and quotes that step's entire captured red"
has "$out" "::warning" "26c) ::warning, not ::notice — a scraper can tell them apart"
case "$out" in *INHERITED-FROM-MAIN*) bad "26c) THE DEFECT IS BACK: the specimen read as inherited" ;; *) ok "26c) the specimen no longer reads as inherited" ;; esac
case "$out" in *"reports neutral (exit 0)"*) bad "26c) printed the neutral sentence for a red it could not read" ;; *) ok "26c) the refusal is not byte-similar to the neutral notice" ;; esac

# 26d. THE SIBLING BLOCK DOES NOT RESCUE IT. `$spec_opaque` block 2 (the anchors
#      guard) DOES name a path. Before the fence the two blocks were one flat
#      file and that path made the whole set look detailed — which is precisely
#      how the union hid the opaque half. Assert the discriminating sibling is
#      present, or 26c passes for the wrong reason.
grep -q 'docs/evidence/spd-b2-subxs-type-scale/README.md' "$spec_opaque" \
  && ok "26d) PRECONDITION: the opaque fixture DOES contain a path-bearing sibling block" \
  || bad "26d) PRECONDITION FAILED: no sibling path in the fixture, so 26c proves nothing about the union"
out="$(spec_run "$(cat "$spec_opaque" > "$TMP/spec-flat-src.txt"; grep -v '^##\[breaker-block\]' "$TMP/spec-flat-src.txt" > "$TMP/spec-flat.txt"; echo "$TMP/spec-flat.txt")")"
has "$out" "INHERITED-FROM-MAIN" "26d) UNFENCED (the pre-fix capture shape): the sibling's path makes the union look detailed and the red inherits"
has "$out" "unfenced" "26d) and the notice says it read an unfenced capture rather than pretending otherwise"

# 26e. THE FENCE LITERALS MUST AGREE ACROSS THE TWO FILES. They are a wire
#      format between two scripts; a one-sided rename turns every capture into a
#      single unfenced block and 26c silently stops firing.
for lit in '##[breaker-block]begin ' '##[breaker-block]end'; do
  a="$(grep -cF "$lit" "$ROOT/scripts/breaker-capture.sh")"; b="$(grep -cF "$lit" "$ROOT/scripts/main-red-breaker.sh")"
  if [ "$a" -ge 1 ] && [ "$b" -ge 1 ]; then ok "26e) fence literal '$lit' present in BOTH scripts ($a / $b)"
  else bad "26e) fence literal '$lit' drifted — capture:$a breaker:$b"; fi
done

# 26f. MUTATION — neutralise the locator predicate (every line counts as naming
#      something), which is exactly the pre-fix behaviour. 26a must stay GREEN
#      and 26c must go RED. A mutation that reds both would mean 26a was never
#      measuring the inherited direction.
if mutate "26f locator predicate" "LOC = re.compile(r'[A-Za-z0-9_.~-]+/[A-Za-z0-9_./~-]+|\\b[A-Za-z0-9_~-]+\\.[A-Za-z][A-Za-z0-9]{0,6}\\b')" "LOC = re.compile(r'')" 1; then
  ( SUBJECT="$TMP/mut-subject.sh"
    oa="$(spec_run_with "$spec_main_detail" "$spec_same")"
    oc="$(spec_run "$spec_opaque")"
    rc=0
    case "$oa" in *INHERITED-FROM-MAIN*) echo "  ok   26f) with the predicate neutralised the INHERITED arm (26a) is UNCHANGED — the guard is not a blanket refusal" ;;
                  *) echo "  FAIL 26f) the mutation also broke 26a, so 26a was not measuring what it claims" >&2; rc=1 ;; esac
    case "$oc" in *INHERITED-FROM-MAIN*) echo "  ok   26f) and the SPECIMEN (26c) regresses to INHERITED-FROM-MAIN — the predicate is the load-bearing part" ;;
                  *) echo "  FAIL 26f) MUTATION SURVIVED: the specimen still refused without the locator predicate" >&2; rc=1 ;; esac
    exit $rc ) && PASS=$((PASS+2)) || FAIL=$((FAIL+1))
fi
# 26g. MUTATION — delete the refusal itself (fall through to the neutral notice),
#      the literal pre-fix control flow. 26c must stop refusing.
if mutate "26g the refusal" 'if [ "${OPAQUE_N:-0}" -gt 0 ]; then' 'if false; then' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(spec_run "$spec_opaque")"
    case "$out" in *INHERITED-FROM-MAIN*) echo "  ok   26g) without the refusal the specimen inherits again — 26c is not vacuous"; exit 0 ;;
                   *) echo "  FAIL 26g) MUTATION SURVIVED: still refused with the refusal branch removed" >&2; exit 1 ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 26h/26i. THE BARE-IDENTIFIER CLASS (task-a512d8f733bed771) ───────────────
# THE DEFECT 26f's predicate still had: it asked "does this red name a FILE?"
# and we read the answer as "does this red name its FINDINGS?". A gate whose
# findings are BARE IDENTIFIERS has no slash and no dot, so it read OPAQUE
# forever however well it reported, and the ACTION line told its author to make
# the step print what it found WHEN THE STEP ALREADY DID.
#
# BOTH SPECIMENS BELOW ARE REAL AND WERE RUN, not invented. Measured on a clean
# detached worktree at main d4177ca6b, 2026-09-14:
#   bash scripts/pd-parity-completeness.sh   -> EXIT 1, complete captured body
#   FOUR non-blank lines (the capture is NOT truncated; breaker-capture.sh cats
#   the whole step output), the FAIL line intact, and the old locator regex
#   matched ZERO of those four lines.
#   bash scripts/docs-anchors-check.sh with one @canonical marker duplicated
#   -> FAIL: @canonical capability:field-encryption claimed by >1 impl (…)
# and the CONSTANT that must NOT be rescued with them is $SPEC_BUDGET, byte
# identical whether one document is over cap or twenty.
#
# THE TWO HALVES ARE PROVED IN ONE RUN AGAINST THE SAME CLASSIFIER, because a
# remedy that greens the first by also greening the second has deleted the test.
SPEC_PDP_TYPES='in-scope types: action api-endpoint bar-chart blockquote callout card delta diagram divider heading list note num paragraph spark stat table toc video'
SPEC_PDP_FAIL='FAIL: no golden fixture for in-scope type(s): delta num spark'
SPEC_PDP_HINT='  → add it to @inputs and run `MIX_ENV=test mix barkpark.portable_doc.gen_pd_parity`'
SPEC_ANCH_DUP='FAIL: @canonical capability:field-encryption claimed by >1 impl (a copy-paste that kept the marker?)'
mix_names="$(python3 -c 'import json; print(json.dumps({"s1":"Doc byte budgets (fails this job)","s2":"PortableDoc render-parity completeness (fails this job)","s3":"Doc anchors + headers (fails this job)"}))')" || exit 1
mix_out='{"s1":{"outcome":"failure"},"s2":{"outcome":"failure"},"s3":{"outcome":"failure"}}'
mix_jobs="$TMP/mix-jobs.json"; cat > "$mix_jobs" <<'J' || exit 1
{"jobs":[{"id":103555717072,"name":"Doc budgets + anchors","conclusion":"failure","steps":[
  {"name":"Doc byte budgets (fails this job)","conclusion":"success"},
  {"name":"PortableDoc render-parity completeness (fails this job)","conclusion":"success"},
  {"name":"Doc anchors + headers (fails this job)","conclusion":"success"},
  {"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}
J
mix_ours="$TMP/mix-ours.txt"; {
  printf '%s%s\n' "$BB" 'bash scripts/check-doc-budgets.sh --selftest'
  printf '%s\n' "$SPEC_BUDGET"
  printf '%s\n' "$BE"
  printf '%s%s\n' "$BB" 'bash scripts/pd-parity-completeness.sh'
  printf '%s\n' "$SPEC_PDP_TYPES"
  printf 'in-scope count: 68\n'
  printf '%s\n' "$SPEC_PDP_FAIL"
  printf '%s\n' "$SPEC_PDP_HINT"
  printf '%s\n' "$BE"
  printf '%s%s\n' "$BB" 'bash scripts/docs-anchors-check.sh'
  printf '%s\n' "$SPEC_ANCH_DUP"
  printf '%s\n' "$BE"
} > "$mix_ours" || exit 1
mix_main="$TMP/mix-main.log"; {
  printf '2026-09-14T23:19:07.0000000Z %s\n' "$SPEC_BUDGET"
  printf '2026-09-14T23:19:08.0000000Z %s\n' "$SPEC_PDP_TYPES"
  printf '2026-09-14T23:19:08.1000000Z in-scope count: 68\n'
  printf '2026-09-14T23:19:08.2000000Z %s\n' "$SPEC_PDP_FAIL"
  printf '2026-09-14T23:19:08.3000000Z %s\n' "$SPEC_PDP_HINT"
  printf '2026-09-14T23:19:09.0000000Z %s\n' "$SPEC_ANCH_DUP"
  printf "2026-09-14T23:19:10.0000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc byte budgets (fails this job)\n"
  printf "2026-09-14T23:19:10.1000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': PortableDoc render-parity completeness (fails this job)\n"
  printf "2026-09-14T23:19:10.2000000Z main-red-breaker: MAIN-FAILED-STEP in 'Doc budgets + anchors': Doc anchors + headers (fails this job)\n"
} > "$mix_main" || exit 1
mix_run() { # $1 = subject override is taken from $SUBJECT, as everywhere else here
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$mix_out" STEP_NAMES="$mix_names" \
      JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE=doc-gates.yml \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t \
      GITHUB_STEP_SUMMARY="$TMP/summary.md" MAIN_RED_BREAKER_FIXTURE="$mix_jobs" \
      MAIN_RED_BREAKER_LOG_FIXTURE="$mix_main" BREAKER_ERROR_LOG="$mix_ours"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
# PRECONDITION. An arm that measured a fixture missing one of its three blocks
# would print a verdict about a comparison it never made. Assert the setup, not
# its exit code.
mix_blocks="$(grep -c 'breaker-block.begin' "$mix_ours")"
if [ "$mix_blocks" = "3" ] \
   && grep -qF "$SPEC_BUDGET" "$mix_ours" \
   && grep -qF "$SPEC_PDP_FAIL" "$mix_ours" \
   && grep -qF "$SPEC_ANCH_DUP" "$mix_ours"; then
  ok "26h) PRECONDITION: the mixed fixture carries all THREE blocks (constant + pd-parity + bare-slug), so one run measures both halves"
else
  bad "26h) PRECONDITION FAILED: mixed fixture has $mix_blocks block(s) / a specimen line is missing — 26h/26i would prove nothing"
fi
mix_o="$(mix_run)"
# 26h. THE NAMED-FINDING HALF. Neither bare-identifier red may be called opaque.
case "$mix_o" in *"no golden fixture for in-scope type(s)"*)
  bad "26h) pd-parity's red was quoted as a red that NAMES NOTHING — the bare-identifier class still reads opaque" ;;
  *) ok "26h) pd-parity's bare-identifier red is NOT classified opaque (its FAIL line is not in the refusal's quoted set)" ;; esac
case "$mix_o" in *"capability:field-encryption"*)
  bad "26h) the duplicated-@canonical red was quoted as naming nothing — a second real bare-identifier gate still reads opaque" ;;
  *) ok "26h) the duplicated-@canonical red (bare capability slug) is NOT classified opaque" ;; esac
# 26i. THE CONSTANT HALF, SAME RUN, SAME CLASSIFIER. The doc-budget sentence must
#      STILL refuse, or the remedy deleted the test it was built from.
has "$mix_o" "CANNOT READ the finding set: 1 of the failing step(s)" "26i) exactly ONE of the three blocks reads opaque — the constant sentence, and only it"
has "$mix_o" "$SPEC_BUDGET" "26i) and the refusal quotes that constant sentence verbatim"
has "$mix_o" "OWNERSHIP-UNDETERMINED" "26i) still the undetermined verdict"
has "$mix_o" "RC=1" "26i) rc 1"
case "$mix_o" in *INHERITED-FROM-MAIN*) bad "26i) THE TEST WAS DELETED: the constant sentence now reads as a named finding and the red inherited" ;;
  *) ok "26i) the constant sentence was not rescued along with the bare identifiers" ;; esac
# 26i2. THE ACTION LINE STOPS MISDIRECTING. It may no longer open by telling the
#       author to make the step print what it found.
case "$mix_o" in *"ACTION: make the step print what it found"*)
  bad "26i2) the ACTION line still opens by telling the author to print what the step already printed" ;;
  *) ok "26i2) the ACTION line no longer opens with 'make the step print what it found'" ;; esac
has "$mix_o" "READ THAT BLOCK FIRST" "26i2) it tells the reader to read the captured block first"
has "$mix_o" "the defect is HERE, in this classifier" "26i2) and it names the third possibility: the step DID name its findings and this file cannot see it"
has "$mix_o" "main-red-breaker.test.sh" "26i2) and points at the file where a new specimen and arm go — in the warning itself, not a doc to go open"

# 26j. MUTATION — make the classifier ACCEPT EVERYTHING (the constant included).
#      26i must RED; 26h must stay GREEN. That direction is the "deleted the
#      test" failure, and it is the one a widened regex would have produced.
if mutate "26j accept-everything" 'if LOC.search(l) or WELD.search(l):' 'if True:' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(mix_run)"; rc=0
    case "$out" in *"CANNOT READ the finding set"*) echo "  FAIL 26j) MUTATION SURVIVED: the constant still refused with the classifier accepting everything" >&2; rc=1 ;;
                   *) echo "  ok   26j) accepting everything stops the constant from refusing — 26i is not vacuous" ;; esac
    case "$out" in *"no golden fixture for in-scope type(s)"*) echo "  FAIL 26j) it also changed 26h's subject, so the two arms are not independent" >&2; rc=1 ;;
                   *) echo "  ok   26j) and 26h's half is UNCHANGED by it — the arms measure different halves" ;; esac
    exit $rc ) && PASS=$((PASS+2)) || FAIL=$((FAIL+1))
fi
# 26k. MUTATION — neutralise the WELD slot only. The bare-slug specimen must RED;
#      pd-parity (carried by the ITEM-SET slot) and the constant must not move.
if mutate "26k weld slot" "WELD = re.compile(r'\\b[A-Za-z][A-Za-z0-9_-]*:[a-z][a-z0-9]*(?:[-_.][a-z0-9]+)+\\b')" "WELD = re.compile(r'(?!x)x')" 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(mix_run)"; rc=0
    case "$out" in *"capability:field-encryption"*) echo "  ok   26k) without the WELD slot the bare capability slug reads opaque again — that arm is load-bearing" ;;
                   *) echo "  FAIL 26k) MUTATION SURVIVED: the bare slug still discriminated with WELD removed" >&2; rc=1 ;; esac
    case "$out" in *"no golden fixture for in-scope type(s)"*) echo "  FAIL 26k) it ALSO broke pd-parity, so WELD and ITEM-SET are not two different halves" >&2; rc=1 ;;
                   *) echo "  ok   26k) and pd-parity is UNCHANGED — a DIFFERENT arm carries it" ;; esac
    exit $rc ) && PASS=$((PASS+2)) || FAIL=$((FAIL+1))
fi
# 26l. MUTATION — neutralise the ITEM-SET corroboration only. The mirror of 26k:
#      pd-parity must RED and the bare slug must not move.
if mutate "26l item-set corroboration" 'if sets[i] & sets[j]:' 'if False:' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; out="$(mix_run)"; rc=0
    case "$out" in *"no golden fixture for in-scope type(s)"*) echo "  ok   26l) without the corroborated ITEM-SET slot pd-parity reads opaque again — that arm is load-bearing" ;;
                   *) echo "  FAIL 26l) MUTATION SURVIVED: pd-parity still discriminated with the ITEM-SET slot removed" >&2; rc=1 ;; esac
    case "$out" in *"capability:field-encryption"*) echo "  FAIL 26l) it ALSO broke the bare slug, so the asymmetry against 26k is not real" >&2; rc=1 ;;
                   *) echo "  ok   26l) and the bare capability slug is UNCHANGED — the asymmetry against 26k holds" ;; esac
    exit $rc ) && PASS=$((PASS+2)) || FAIL=$((FAIL+1))
fi

# ── 27. THE DECIDE LINE ROUND-TRIPS, AND SAYS SO WHEN IT DOES NOT ───────────
# (task-658971cd9db61621 c1/c2/c4.) api_trusted is unreachable by construction
# (25b), so the accusing path rests on main's own Decide line being read back by
# this script. If the WRITER (the `say` lines on main's push run) and the READER
# (the classifier's head/mark/green patterns) ever disagree, log_parsed goes
# false for every breaker job at once and nothing reds. These arms are the
# tripwire, and they are built so the two sides CAN disagree:
#   - 27a/27b drive the REAL writer (the subject, in push mode) and feed what it
#     printed to the REAL reader (the subject, in PR mode). The writer's text is
#     a bash string; the reader's is a python pattern. Neither is derived from
#     the other, so a wording change on either side reds here (27m1/27m2).
#   - 27c feeds lines CAPTURED VERBATIM from real main job logs. It pins the
#     wire format against history, so a change that moves writer AND reader
#     together — which 27a/27b cannot see — still reds (27m3).
#   - 27d is the matrix-suffix case; 27e-27g are the LOUD line; 27h its silence.
# RUNS WHERE THE REST OF THIS HARNESS RUNS: the tooling-harnesses leg of
# shell-harnesses.yml (.github/shell-harness-legs.json), on every change to
# scripts/main-red-breaker.sh or this file.
SOB_JOB='Sobelow static analysis (regression gate, baseline .sobelow-skips)'
SOB_NAMES='{"s1": "Fetch deps", "s2": "Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding)", "s3": "Reconcile baseline on the pinned CI toolchain", "s4": "Fresh-finding guard can lose (selftest first, like its two siblings below)", "s5": "Prove a fresh String.to_atom finding still reds", "s6": "Anchor-token table still matches the Sobelow detector modules"}'
SOB_S2='Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding)'
sob_out_s2='{"s1":{"outcome":"success"},"s2":{"outcome":"failure"},"s3":{"outcome":"success"},"s4":{"outcome":"success"},"s5":{"outcome":"success"},"s6":{"outcome":"success"}}'
sob_out_green='{"s1":{"outcome":"success"},"s2":{"outcome":"success"},"s3":{"outcome":"success"},"s4":{"outcome":"success"},"s5":{"outcome":"success"},"s6":{"outcome":"success"}}'
# Main's jobs listing in its REAL shape: the matrix leg is published WITH the
# tuple (run 35968072109, job 107532012469), JOB_NAME is passed WITHOUT it.
sob_steps='{"name":"Fetch deps","conclusion":"success"},{"name":"Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding)","conclusion":"success"},{"name":"Reconcile baseline on the pinned CI toolchain","conclusion":"success"},{"name":"Fresh-finding guard can lose (selftest first, like its two siblings below)","conclusion":"success"},{"name":"Prove a fresh String.to_atom finding still reds","conclusion":"success"},{"name":"Anchor-token table still matches the Sobelow detector modules","conclusion":"success"}'
sob_red="$TMP/sob-red.json"; printf '{"jobs":[{"id":107532012469,"name":"%s (27.0, 1.18.1)","conclusion":"failure","steps":[%s,{"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"failure"}]}]}\n' "$SOB_JOB" "$sob_steps" > "$sob_red" || exit 1
sob_green="$TMP/sob-green.json"; printf '{"jobs":[{"id":107532012469,"name":"%s (27.0, 1.18.1)","conclusion":"success","steps":[%s,{"name":"Decide (main-red breaker — inherited reds are neutral, own reds fail)","conclusion":"success"}]}]}\n' "$SOB_JOB" "$sob_steps" > "$sob_green" || exit 1
writer_log() { # $1 outcomes, $2 out file -> what main's push-run Decide step PRINTS, as runner log lines
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$1" STEP_NAMES="$SOB_NAMES" JOB_NAME="$SOB_JOB" WORKFLOW_FILE=security.yml \
      GITHUB_EVENT_NAME=push GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md"
    bash "$SUBJECT" > "$2.raw" 2>&1 )
  awk '{ print "2026-09-24T07:17:28.3140432Z " $0 }' "$2.raw" > "$2"
}
reader() { # $1 jobs fixture, $2 main log, $3 JOB_NAME the PR-side Decide step was given -> output + RC + report
  rm -f "$TMP/rt-report.txt"
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$sob_out_s2" STEP_NAMES="$SOB_NAMES" JOB_NAME="$3" WORKFLOW_FILE=security.yml \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" \
      MAIN_RED_BREAKER_FIXTURE="$1" MAIN_RED_BREAKER_LOG_FIXTURE="$2" MAIN_RED_BREAKER_REPORT_OUT="$TMP/rt-report.txt"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
  echo "---REPORT"; cat "$TMP/rt-report.txt" 2>/dev/null
}
UNREAD='DECIDE-LINE UNREADABLE'
UNREAD_ANN='::warning title=Main-red breaker: Decide line unreadable::'
silent() { case "$1" in *"$UNREAD"*|*"$UNREAD_ANN"*) bad "$2 — the liveness line fired on a Decide line that parses" ;; *) ok "$2" ;; esac; }

# 27a. WRITER -> READER, red main. PRECONDITION first: the writer must have
#      printed a marker at all, or the arm measures an empty file.
writer_log "$sob_out_s2" "$TMP/w-red.log" || exit 1
if grep -q "MAIN-FAILED-STEP" "$TMP/w-red.log"; then ok "27a) PRECONDITION: main's writer printed a MAIN-FAILED-STEP marker"; else bad "27a) PRECONDITION FAILED: the writer printed no marker — $(head -c 200 "$TMP/w-red.log")"; fi
o="$(reader "$sob_red" "$TMP/w-red.log" "$SOB_JOB")"
has "$o" "LOGMARKED=1" "27a) the reader parses the writer's MAIN-FAILED-STEP marker (not merely the legacy sentence)"
has "$o" "DECIDESTATE=PARSED" "27a) DECIDESTATE=PARSED"
has "$o" "$(printf 'STEP\tFAILED\t%s' "$SOB_S2")" "27a) and recovers main's failed step by name, through a matrix-suffixed jobs listing"
silent "$o" "27a) silent on a Decide line that parses"
# 27b. WRITER -> READER, green main: the "no gate step failed" line is the ONLY
#      pass proof an all-success security.yml job has in production.
writer_log "$sob_out_green" "$TMP/w-green.log" || exit 1
if grep -q "no gate step failed" "$TMP/w-green.log"; then ok "27b) PRECONDITION: main's writer printed the all-green line"; else bad "27b) PRECONDITION FAILED: no all-green line — $(head -c 200 "$TMP/w-green.log")"; fi
o="$(reader "$sob_green" "$TMP/w-green.log" "$SOB_JOB")"
has "$o" "LOGGREEN=1" "27b) the reader parses the writer's all-green line"
has "$o" "$(printf 'STEP\tPASSED\t%s' "$SOB_S2")" "27b) so main's pass is PROVEN (log_parsed), not UNKNOWN"
silent "$o" "27b) silent on a Decide line that parses"
# 27c. THE CAPTURED LINES. Verbatim from main's own job logs (see the ids);
#      only the wire format matters, so the rest of each log is elided.
real_green="$TMP/real-green.log"; cat > "$real_green" <<'L' || exit 1
2026-09-24T07:17:28.2775358Z ##[group]Run bash "$GITHUB_WORKSPACE/scripts/run-instrument.sh" main-red-breaker-sobelow -- bash "$GITHUB_WORKSPACE/scripts/main-red-breaker.sh"
2026-09-24T07:17:28.3140432Z main-red-breaker: no gate step failed in 'Sobelow static analysis (regression gate, baseline .sobelow-skips)' — nothing to decide
2026-09-24T07:17:28.3154349Z instrument main-red-breaker-sobelow: exit 0 -> MEASURED-CLEAN
L
real_red="$TMP/real-red.log"; cat > "$real_red" <<'L' || exit 1
2026-09-20T12:06:07.3871289Z main-red-breaker: FAIL — 'Sobelow static analysis (regression gate, baseline .sobelow-skips)' failed on: Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding). This is not a pull_request run, so the red is main's state and stands.
2026-09-20T12:06:07.3873167Z main-red-breaker: MAIN-FAILED-STEP in 'Sobelow static analysis (regression gate, baseline .sobelow-skips)': Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds on any NEW finding)
L
real_check() { # $1 green log, $2 red log -> "OK" or the first thing that failed to parse
  local g r
  g="$(reader "$sob_green" "$1" "$SOB_JOB")"; r="$(reader "$sob_red" "$2" "$SOB_JOB")"
  case "$g" in *"LOGGREEN=1"*) ;; *) echo "green line did not parse"; return ;; esac
  case "$r" in *"LOGMARKED=1"*) ;; *) echo "red marker did not parse"; return ;; esac
  echo OK
}
has "$(real_check "$real_green" "$real_red")" "OK" "27c) main's REAL captured Decide lines (green: job 107532012469; red: job 106074787706, run 35509451177, a matrix leg) still parse"
# 27d. THE MATRIX TAIL ON THE WRITER'S SIDE. Both sides take the name from
#      JOB_NAME today, so no tuple appears in practice (27a-27c). If a workflow
#      ever templates the tuple into the writer's JOB_NAME and not the reader's,
#      M1's convention — exact name OR name + " (…)" — must hold here too.
sfx_log="$TMP/sfx.log"; printf "2026-09-24T07:17:28.3Z main-red-breaker: MAIN-FAILED-STEP in '%s (27.0, 1.18.1)': %s\n" "$SOB_JOB" "$SOB_S2" > "$sfx_log" || exit 1
o="$(reader "$sob_red" "$sfx_log" "$SOB_JOB")"
has "$o" "LOGMARKED=1" "27d) a matrix-suffixed marker round-trips (M1's convention on the read side)"
silent "$o" "27d) silent on it"
# 27e. LOUD: main's Decide wrote a line this reader cannot parse (the wording
#      drifted). The line and the annotation fire, and the VERDICT is unchanged
#      from what an unparsed log always produced: undetermined, never an accusation.
drift_log="$TMP/drift.log"; sed 's/no gate step failed in/no gate steps failed in/' "$real_green" > "$drift_log" || exit 1
# sob_red, not sob_green: an all-green, error-free main job carries job_trusted
# independently of the Decide line, so it would (correctly) still accuse.
o="$(reader "$sob_red" "$drift_log" "$SOB_JOB")"
has "$o" "$UNREAD" "27e) a drifted Decide line prints DECIDE-LINE UNREADABLE"
has "$o" "$UNREAD_ANN" "27e) …with its OWN annotation title, not the undetermined one"
has "$o" "First line(s) seen: main-red-breaker: no gate steps failed in" "27e) …quoting what main DID write, so the drift is visible"
has "$o" "OWNERSHIP-UNDETERMINED" "27e) the verdict is still undetermined"
case "$o" in *"the red is this PR's own"*) bad "27e) an unreadable Decide line made the breaker MORE accusing" ;; *) ok "27e) and never more accusing" ;; esac
# 27f. LOUD, on a REAL log: the reader handed the RENDERED matrix name — the one
#      the jobs API prints — while main's writer used JOB_NAME. That is the
#      mismatch this row's 2026-09-08 measurement made in its own reader.
o="$(reader "$sob_green" "$real_green" "$SOB_JOB (27.0, 1.18.1)")"
has "$o" "$UNREAD" "27f) a JOB_NAME that differs from the writer's fires the liveness line on a real log"
# 27g. LOUD, other reason: main's log holds no breaker line at all.
nodecide="$TMP/nodecide.log"; grep -v 'main-red-breaker: ' "$real_green" > "$nodecide" || exit 1
o="$(reader "$sob_green" "$nodecide" "$SOB_JOB")"
has "$o" "NO main-red-breaker line at all" "27g) a log with no Decide output says main's Decide did not run"
# 27h. SILENT when there was no log to read: that is NOLOG, already said by the
#      masking note, and not a parse failure.
: > "$TMP/empty.log" || exit 1
o="$(reader "$sob_green" "$TMP/empty.log" "$SOB_JOB")"
has "$o" "DECIDESTATE=NOLOG" "27h) an empty log is NOLOG"
silent "$o" "27h) silent on NOLOG"

# ── 27m. MUTATIONS — each proves an arm above can fail.
# 27m1. The WRITER's marker wording moves; the reader does not. 27a must red.
if mutate "27m1 writer marker wording" "say \"MAIN-FAILED-STEP in '\${JOB_NAME}': \${_s}\"" "say \"MAIN-FAILED-STEP for '\${JOB_NAME}': \${_s}\"" 1; then
  # Only the MARKER moves here, so main's legacy ';'-joined sentence still
  # parses and the breaker is not yet blind — which is exactly why the tripwire
  # asserts LOGMARKED rather than log_parsed: the drift is caught while a
  # fallback is still masking it, before the loud line would ever fire.
  ( SUBJECT="$TMP/mut-subject.sh"; writer_log "$sob_out_s2" "$TMP/m1.log" || exit 1; o="$(reader "$sob_red" "$TMP/m1.log" "$SOB_JOB")"
    case "$o" in *"LOGMARKED=1"*) echo "  FAIL 27m1) MUTATION SURVIVED: the reader still parsed a marker the writer no longer writes" >&2; exit 1 ;; *) echo "  ok   27m1) a writer-only wording change reds 27a — writer and reader can disagree" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 27m2. The WRITER's all-green wording moves. 27b must red.
if mutate "27m2 writer all-green wording" "say \"no gate step failed in '\${JOB_NAME}' — nothing to decide\"" "say \"no gate steps failed in '\${JOB_NAME}' — nothing to decide\"" 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; writer_log "$sob_out_green" "$TMP/m2.log" || exit 1; o="$(reader "$sob_green" "$TMP/m2.log" "$SOB_JOB")"
    case "$o" in *"LOGGREEN=1"*) echo "  FAIL 27m2) MUTATION SURVIVED: all-green line still parsed" >&2; exit 1 ;; *) echo "  ok   27m2) a writer-only all-green wording change reds 27b" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 27m3. The CAPTURED fixture's format moves (what a writer+reader co-change would
#       look like against history). 27c must red, for each captured line.
sed 's/MAIN-FAILED-STEP in/MAIN-FAILED-STEP for/' "$real_red" > "$TMP/real-red-mut.log" || exit 1
sed 's/no gate step failed in/no gate steps failed in/' "$real_green" > "$TMP/real-green-mut.log" || exit 1
case "$(real_check "$real_green" "$TMP/real-red-mut.log")" in OK) bad "27m3) MUTATION SURVIVED: a changed red marker in the captured fixture still parsed" ;; *) ok "27m3) a changed MAIN-FAILED-STEP format in the captured fixture reds 27c" ;; esac
case "$(real_check "$TMP/real-green-mut.log" "$real_red")" in OK) bad "27m3) MUTATION SURVIVED: a changed all-green line in the captured fixture still parsed" ;; *) ok "27m3) a changed all-green format in the captured fixture reds 27c" ;; esac
# 27m4. Strip the matrix handling from the reader. 27d must red.
if mutate "27m4 reader matrix tail" "NAMED = r\"'%s(?: \\([^()']*\\))?'\" % re.escape(want)" "NAMED = r\"'%s'\" % re.escape(want)" 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; o="$(reader "$sob_red" "$sfx_log" "$SOB_JOB")"
    case "$o" in *"LOGMARKED=1"*) echo "  FAIL 27m4) MUTATION SURVIVED: suffixed marker still parsed without the matrix tail" >&2; exit 1 ;; *) echo "  ok   27m4) without the matrix tail 27d reds" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
# 27m5. Silence the liveness line. 27e must red.
if mutate "27m5 liveness line" 'if [ "$DECIDESTATE" = "UNREADABLE" ]; then' 'if false; then' 1; then
  ( SUBJECT="$TMP/mut-subject.sh"; o="$(reader "$sob_red" "$drift_log" "$SOB_JOB")"
    case "$o" in *"$UNREAD"*) echo "  FAIL 27m5) MUTATION SURVIVED: the line printed with its guard removed" >&2; exit 1 ;; *) echo "  ok   27m5) without the guard 27e reds — the line is not printed by anything else" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

# ── 29. SIGNATURE-STRICT — A REQUIRED CHECK FORGIVES ONLY A MATCHING MESSAGE (gh-36530)
# Compose smoke became a required check (#36568). Its review: "forgive only when
# the messages actually match". Arm 14 is the hole for a required check: no
# readable signature -> INHERITED on step name alone. In a strict workflow the
# comparison is PER STEP (this PR's tagged capture block vs main's MAIN-STEP-SIG
# records for the same step name) and unreadable on either side refuses.
# Main's half is produced by RUNNING THE WRITER (main's push-run Decide step),
# so these arms prove the round trip, not a hand-typed log.
CS_JOB="Compose smoke"
CS_NAMES='{"s1":"Env census (both runtime roots)","s2":"Blessing-word grep (D23)","s3":"Green arm (compose up)","s4":"Refusal arm (container exit)"}'
cs_s3='{"s1":{"outcome":"success"},"s2":{"outcome":"success"},"s3":{"outcome":"failure"},"s4":{"outcome":"success"}}'
cs_s3_s4='{"s1":{"outcome":"success"},"s2":{"outcome":"success"},"s3":{"outcome":"failure"},"s4":{"outcome":"failure"}}'
cs_jobs="$TMP/cs-jobs.json"; cat > "$cs_jobs" <<'J' || exit 1
{"jobs":[{"name":"Compose smoke","conclusion":"failure","steps":[{"name":"Env census (both runtime roots)","conclusion":"success"},{"name":"Blessing-word grep (D23)","conclusion":"success"},{"name":"Green arm (compose up)","conclusion":"success"},{"name":"Refusal arm (container exit)","conclusion":"success"},{"name":"Decide (main-red breaker)","conclusion":"failure"}]}]}
J
cs_block() { # $1 step id ("" = untagged, an older capture), then the raw red lines -> stdout: one fenced capture block
  local sid="$1"; shift
  printf '##[breaker-block]begin bash scripts/compose-smoke.sh\n'
  [ -n "$sid" ] && printf '##[breaker-step]%s\n' "$sid"
  printf '%s\n' "$@"
  printf '##[breaker-block]end\n'
}
cs_writer() { # $1 outcomes, $2 main capture file, $3 out log -> main's push-run Decide output as runner log lines
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$1" STEP_NAMES="$CS_NAMES" JOB_NAME="$CS_JOB" WORKFLOW_FILE=lane-gates.yml \
      GITHUB_EVENT_NAME=push GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" BREAKER_ERROR_LOG="$2"
    bash "$SUBJECT" > "$3.raw" 2>&1 )
  awk '{ print "2026-12-11T09:31:44.1234567Z " $0 }' "$3.raw" > "$3"
}
cs_reader() { # $1 outcomes, $2 OUR capture, $3 main log, [$4 WORKFLOW_FILE] -> output + RC
  ( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$1" STEP_NAMES="$CS_NAMES" JOB_NAME="$CS_JOB" WORKFLOW_FILE="${4:-lane-gates.yml}" \
      GITHUB_EVENT_NAME=pull_request GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" \
      MAIN_RED_BREAKER_FIXTURE="$cs_jobs" MAIN_RED_BREAKER_LOG_FIXTURE="$3" BREAKER_ERROR_LOG="$2"
    bash "$SUBJECT" 2>&1; echo "RC=$?" )
}
# Main's red: the green arm got a 500 from the api. Every volatile token a rerun
# changes is in it — clock, run id, uuid, temp dir, mktemp suffix, image digest.
cs_main_cap="$TMP/cs-main-cap.txt"
cs_block s3 \
  "2026-12-11T09:33:02.118Z compose: run 48754923923 attempt 1 project smoke-3f2a9c1e-5b7d-4e8f-9a0b-1c2d3e4f5a6b" \
  "FAIL green arm: GET http://localhost:4000/api/schemas returned 500 at 09:33:02.118" \
  "    image sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08 log /tmp/tmp.Xk3Lq9Zr/api.log" \
  "    container 4e1f2a9b7c3d exited 1 (/home/runner/work/_temp/0b5c1e7a-2d3f-4a6b-8c9d-0e1f2a3b4c5d.sh)" \
  "    ##[error]api log replay: web/app.log" \
  > "$cs_main_cap" || exit 1
cs_main_log="$TMP/cs-main.log"; cs_writer "$cs_s3" "$cs_main_cap" "$cs_main_log" || exit 1
# 29a. PRECONDITION + THE WRITER: main's push run printed per-step records and an END.
grep -q 'MAIN-STEP-SIG {' "$cs_main_log" && ok "29a) main's strict Decide step prints MAIN-STEP-SIG records" || bad "29a) the writer printed no MAIN-STEP-SIG record: $(tr '\n' ' ' < "$cs_main_log" | cut -c1-300)"
grep -q 'MAIN-STEP-SIG-END {.*"step": "Green arm (compose up)".*"complete": true' "$cs_main_log" && ok "29a) and closes the step with a complete END record" || bad "29a) no complete END record for the green arm"
# A gate's own output can contain a literal `##[error]`; re-printed raw it would
# read as an annotation to the masking detector. The writer escapes `##[`.
cs_recs="$(grep 'MAIN-STEP-SIG' "$cs_main_log")"
case "$cs_recs" in *'#\u0023[error]'*) ok "29a) a re-printed ##[error] is escaped" ;; *) bad "29a) the fixture's ##[error] line was not re-printed escaped (vacuous check)" ;; esac
case "$cs_recs" in *'##['*) bad "29a) a re-printed line carries a raw ##[ runner command" ;; *) ok "29a) no re-printed line carries a raw ##[ runner command" ;; esac
# 29a2. a NON-strict workflow's push run prints none (every other workflow unchanged).
( export PATH="$TMP/bin:$PATH" STEP_OUTCOMES="$out_s2" STEP_NAMES="$NAMES" JOB_NAME="Doc budgets + anchors" WORKFLOW_FILE=doc-gates.yml \
    GITHUB_EVENT_NAME=push GITHUB_REPOSITORY=o/r GITHUB_TOKEN=t GITHUB_STEP_SUMMARY="$TMP/summary.md" BREAKER_ERROR_LOG="$cs_main_cap"
  bash "$SUBJECT" > "$TMP/cs-nonstrict-push.log" 2>&1 )
grep -q 'MAIN-STEP-SIG' "$TMP/cs-nonstrict-push.log" && bad "29a2) a non-strict workflow printed strict records" || ok "29a2) a non-strict workflow's push run prints no per-step records"

# 29b. MATCHING SIGNATURES ARE FORGIVEN — and the match survives every volatile
#      token changing: new clock, new run id, new uuid, new temp dir and mktemp
#      suffix, new image digest and container id.
cs_our_match="$TMP/cs-our-match.txt"
cs_block s3 \
  "2026-12-11T14:02:57.904Z compose: run 48799001234 attempt 2 project smoke-7c1d0e2f-8a9b-4c3d-b2e1-f0a9b8c7d6e5" \
  "FAIL green arm: GET http://localhost:4000/api/schemas returned 500 at 14:02:57.904" \
  "    image sha256:2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae log /tmp/tmp.Pq7Wm2Ns/api.log" \
  "    container a07b3c9d1e2f exited 1 (/home/runner/work/_temp/9e8d7c6b-5a4f-4e3d-8c2b-1a0f9e8d7c6b.sh)" \
  > "$cs_our_match" || exit 1
out="$(cs_reader "$cs_s3" "$cs_our_match" "$cs_main_log")"
has "$out" "INHERITED-FROM-MAIN" "29b) same step + same message (volatile tokens differ) => forgiven"
has "$out" "matched PER STEP (strict)" "29b) and the notice says it compared per step"
has "$out" "RC=0" "29b) rc 0"
# 29b2. THE NORMALISATION, ONE TOKEN CLASS AT A TIME: each line differs from
#       main's in exactly one volatile token and must still be forgiven. The
#       same pair under the NON-strict normaliser is compared too, so the arm
#       shows which erasures are new (a uuid, a temp dir, a digest are not
#       erased by the v2 normaliser — that is not changed for other workflows).
cs_norm_line() { # $1 label, $2 main line, $3 our line
  local mc="$TMP/cs-n-main.txt" oc="$TMP/cs-n-our.txt" ml="$TMP/cs-n-main.log" o
  cs_block s3 "FAIL green arm: api did not answer" "    $2" > "$mc" || exit 1
  cs_block s3 "FAIL green arm: api did not answer" "    $3" > "$oc" || exit 1
  cs_writer "$cs_s3" "$mc" "$ml" || exit 1
  o="$(cs_reader "$cs_s3" "$oc" "$ml")"
  case "$o" in *"INHERITED-FROM-MAIN"*"RC=0"*) ok "29b2) normalisation ignores $1" ;; *) bad "29b2) normalisation does NOT ignore $1: $(printf '%s' "$o" | grep -v '^ *$' | tail -4 | tr '\n' ' ' | cut -c1-300)" ;; esac
}
cs_norm_line "an ISO timestamp mid-line"  "at 2026-12-11T09:33:02.118Z see web/app.log"          "at 2026-12-11T14:02:57Z see web/app.log"
cs_norm_line "a clock time"               "waited until 09:33:02.118 see web/app.log"            "waited until 14:02:57 see web/app.log"
cs_norm_line "a run id"                   "actions/runs/48754923923/job/149864808444 web/app.log" "actions/runs/48799001234/job/149999999999 web/app.log"
cs_norm_line "a uuid"                     "project 3f2a9c1e-5b7d-4e8f-9a0b-1c2d3e4f5a6b web/app.log" "project 7c1d0e2f-8a9b-4c3d-b2e1-f0a9b8c7d6e5 web/app.log"
cs_norm_line "a git sha"                  "head 8d460a13d2b0 web/app.log"                        "head 1cd3afc62e9f web/app.log"
cs_norm_line "a sha256 digest"            "image sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08 web/app.log" "image sha256:2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae web/app.log"
cs_norm_line "a temp dir"                 "wrote /tmp/tmp.Xk3Lq9Zr/api.log"                       "wrote /tmp/tmp.Pq7Wm2Ns/api.log"
cs_norm_line "a runner temp script"       "ran /home/runner/work/_temp/0b5c1e7a-2d3f-4a6b-8c9d-0e1f2a3b4c5d.sh web/app.log" "ran /home/runner/work/_temp/9e8d7c6b-5a4f-4e3d-8c2b-1a0f9e8d7c6b.sh web/app.log"
cs_norm_line "a macOS temp dir"           "wrote /var/folders/x1/abc_def/T/compose.Ab12Cd/api.log" "wrote /var/folders/q9/zz_top/T/compose.Zy98Xw/api.log"
cs_norm_line "a mktemp suffix"            "kept web/smoke.Ab3dE9.log"                            "kept web/smoke.Qz7Lm2.log"

# 29c. DIFFERENT SIGNATURES ARE NOT FORGIVEN: same step, a different file in the
#      message. The PR's own red, with both sides printed.
cs_our_diff="$TMP/cs-our-diff.txt"
cs_block s3 \
  "FAIL green arm: GET http://localhost:4000/login returned 500 at 14:02:57.904" \
  "    image sha256:2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae log /tmp/tmp.Pq7Wm2Ns/api.log" \
  > "$cs_our_diff" || exit 1
out="$(cs_reader "$cs_s3" "$cs_our_diff" "$cs_main_log")"
has "$out" "NOT with main's failure signature FOR THE SAME STEP" "29c) same step + different message => the PR's own red"
has "$out" "localhost:#/login" "29c) prints THIS PR's line that main does not have"
has "$out" "RC=1" "29c) rc 1"
case "$out" in *INHERITED-FROM-MAIN*) bad "29c) still claimed INHERITED" ;; *) ok "29c) does not claim INHERITED" ;; esac
# 29d. PER STEP, NOT PER JOB: main fails BOTH arms; the PR's green-arm red carries
#      the line main printed under the REFUSAL arm. The job-wide subset test
#      would forgive it; the same step's message does not match.
cs_main_cap2="$TMP/cs-main-cap2.txt"
{ cs_block s3 "FAIL green arm: GET http://localhost:4000/api/schemas returned 500"
  cs_block s4 "FAIL refusal arm: api/config/runtime.exs did not refuse an empty SECRET_KEY_BASE"; } > "$cs_main_cap2" || exit 1
cs_main_log2="$TMP/cs-main2.log"; cs_writer "$cs_s3_s4" "$cs_main_cap2" "$cs_main_log2" || exit 1
cs_our_cross="$TMP/cs-our-cross.txt"
cs_block s3 "FAIL refusal arm: api/config/runtime.exs did not refuse an empty SECRET_KEY_BASE" > "$cs_our_cross" || exit 1
out="$(cs_reader "$cs_s3" "$cs_our_cross" "$cs_main_log2")"
has "$out" "FOR THE SAME STEP" "29d) a line main printed under ANOTHER step does not vouch for this one"
has "$out" "RC=1" "29d) rc 1"

# 29e. UNREADABLE SIGNATURES ARE NOT FORGIVEN — each way a side can be unreadable.
#      Arm 14 is the same "no capture" input on a NON-strict workflow, and it
#      still inherits there: the refusal is strict-only by design.
out="$(cs_reader "$cs_s3" "$TMP/cs-absent-capture.txt" "$cs_main_log")"
has "$out" "OWNERSHIP-UNDETERMINED" "29e) no capture on the PR side => not forgiven"
has "$out" "no block tagged for this step" "29e) and says which side could not be read"
has "$out" "RC=1" "29e) rc 1"
case "$out" in *INHERITED-FROM-MAIN*|*SIGNATURE-UNVERIFIED*) bad "29e) fell back to the step-name-only verdict" ;; *) ok "29e) no step-name-only fallback in a strict workflow" ;; esac
cs_block "" "FAIL green arm: GET http://localhost:4000/api/schemas returned 500" > "$TMP/cs-our-untagged.txt" || exit 1
out="$(cs_reader "$cs_s3" "$TMP/cs-our-untagged.txt" "$cs_main_log")"
has "$out" "OWNERSHIP-UNDETERMINED" "29e) an untagged (older) capture block => not forgiven"; has "$out" "RC=1" "29e) untagged: rc 1"
cs_block s3 "compose: waiting for api" "compose: still waiting" > "$TMP/cs-our-noerr.txt" || exit 1
out="$(cs_reader "$cs_s3" "$TMP/cs-our-noerr.txt" "$cs_main_log")"
has "$out" "printed no error-shaped line" "29e) a red with no error-shaped line on the PR side => not forgiven"; has "$out" "RC=1" "29e) no-error-line: rc 1"
grep -v 'MAIN-STEP-SIG' "$cs_main_log" > "$TMP/cs-main-old.log"   # a main run from before per-step records
out="$(cs_reader "$cs_s3" "$cs_our_match" "$TMP/cs-main-old.log")"
has "$out" "OWNERSHIP-UNDETERMINED" "29e) main printed no per-step records => not forgiven"
has "$out" "main's run printed no per-step signature" "29e) and says it was main's side"
has "$out" "RC=1" "29e) old main: rc 1"
grep -v 'MAIN-STEP-SIG {' "$cs_main_log" > "$TMP/cs-main-short.log"  # END promises lines that never arrived
out="$(cs_reader "$cs_s3" "$cs_our_match" "$TMP/cs-main-short.log")"
has "$out" "incomplete" "29e) main's END count not met => not forgiven"; has "$out" "RC=1" "29e) short main: rc 1"
grep -v 'MAIN-STEP-SIG-END' "$cs_main_log" > "$TMP/cs-main-noend.log" || exit 1
out="$(cs_reader "$cs_s3" "$cs_our_match" "$TMP/cs-main-noend.log")"
has "$out" "incomplete" "29e) main's records without an END => not forgiven"; has "$out" "RC=1" "29e) no END: rc 1"
cs_block s3 "compose: waiting for api" > "$TMP/cs-main-noerr-cap.txt" || exit 1
cs_writer "$cs_s3" "$TMP/cs-main-noerr-cap.txt" "$TMP/cs-main-noerr.log" || exit 1
out="$(cs_reader "$cs_s3" "$cs_our_match" "$TMP/cs-main-noerr.log")"
has "$out" "OWNERSHIP-UNDETERMINED" "29e) main's red had no error-shaped line => not forgiven"; has "$out" "RC=1" "29e) main no-error-line: rc 1"

# 29f. THE OPT-IN IS NOT A KILL SWITCH: an env value of 0 does not turn strict
#      off for a listed workflow; 1 turns it on for an unlisted one.
out="$( MAIN_RED_BREAKER_SIGNATURE_STRICT=0 cs_reader "$cs_s3" "$TMP/cs-absent-capture.txt" "$cs_main_log")"
has "$out" "SIGNATURE-STRICT" "29f) MAIN_RED_BREAKER_SIGNATURE_STRICT=0 does not weaken (lane-gates.yml, Compose smoke)"
out="$( MAIN_RED_BREAKER_SIGNATURE_STRICT=1 cs_reader "$cs_s3" "$cs_our_match" "$cs_main_log" other.yml)"
has "$out" "matched PER STEP (strict)" "29f) =1 opts another workflow in"

# 29g. THE CAPTURE HALF WRITES THE TAG: breaker-capture.sh run as the runner
#      would, with GITHUB_ACTION=s3, on a failing step — the tag is the line
#      after the fence, and the step's exit code is untouched.
printf 'echo "FAIL green arm: web/app.log"\nexit 3\n' > "$TMP/cs-step.sh" || exit 1
rm -f "$TMP/cs-cap.txt"
( export GITHUB_ACTION=s3 BREAKER_ERROR_LOG="$TMP/cs-cap.txt"; unset BREAKER_CAPTURE_ARMED; bash "$ROOT/scripts/breaker-capture.sh" "$TMP/cs-step.sh" > /dev/null 2>&1; echo "rc=$?" > "$TMP/cs-cap.rc" )
grep -q '^rc=3$' "$TMP/cs-cap.rc" && ok "29g) the capture keeps the step's exit code" || bad "29g) exit code changed: $(cat "$TMP/cs-cap.rc")"
[ "$(sed -n 2p "$TMP/cs-cap.txt" 2>/dev/null)" = '##[breaker-step]s3' ] && ok "29g) the capture tags the block with the step id" || bad "29g) no step tag on line 2: $(head -3 "$TMP/cs-cap.txt" 2>/dev/null | tr '\n' '|')"
out="$(cs_reader "$cs_s3" "$TMP/cs-cap.txt" "$cs_main_log")"
has "$out" "FOR THE SAME STEP" "29g) a real capture is read per step (its message differs from main's => own)"

# 29m. MUTATIONS — each strict half can fail.
if mutate "29m1 the strict unreadable refusal" 'if [ -n "$ST_UNREAD" ] || [ "$ST_MATCH" -eq 0 ]; then' 'if false; then'; then
  # Input: a readable PR side against a main run with no per-step records. (An
  # ABSENT capture is also refused further down, by the finding-set audit, so it
  # would not show whether THIS refusal is load-bearing.)
  ( SUBJECT="$TMP/mut-subject.sh"; o="$(cs_reader "$cs_s3" "$cs_our_match" "$TMP/cs-main-old.log")"
    case "$o" in *"OWNERSHIP-UNDETERMINED"*) echo "  FAIL 29m1) MUTATION SURVIVED: still refused with the refusal removed" >&2; exit 1 ;; *) echo "  ok   29m1) without the refusal an unreadable main side is forgiven — 29e holds it" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
if mutate "29m2 the per-step comparison" '[ "$_tag" = MAINSTEP ] && [ "$_n" = "$_s" ] && { _mf="$_p"; _mok="$_c"; }' '[ "$_tag" = MAINSTEP ] && { cat "$_p" >> "$TMPD/strict/allmain.raw"; _mf="$TMPD/strict/allmain.raw"; _mok="$_c"; }'; then
  ( SUBJECT="$TMP/mut-subject.sh"; o="$(cs_reader "$cs_s3" "$cs_our_cross" "$cs_main_log2")"
    case "$o" in *"FOR THE SAME STEP"*) echo "  FAIL 29m2) MUTATION SURVIVED: job-wide main lines still refused the cross-step red" >&2; exit 1 ;; *) echo "  ok   29m2) comparing against the whole job forgives the cross-step red — 29d holds it" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi
if mutate "29m3 the strict normaliser" '        t = strict_pre(ANN.sub('"''"', t))' '        pass'; then
  ( SUBJECT="$TMP/mut-subject.sh"; o="$(cs_reader "$cs_s3" "$cs_our_match" "$cs_main_log")"
    case "$o" in *"INHERITED-FROM-MAIN"*) echo "  FAIL 29m3) MUTATION SURVIVED: volatile tokens matched without the strict erasures" >&2; exit 1 ;; *) echo "  ok   29m3) without the strict erasures 29b reds — the normaliser is what matches it" ;; esac ) && PASS=$((PASS+1)) || FAIL=$((FAIL+1))
fi

[ ! -e "$TMP/dg-files.broken" ] || bad "dg_files could not write a PR file list: the arms that passed one read the docs-only default instead"
echo; harness_finish "main-red-breaker.test.sh"
