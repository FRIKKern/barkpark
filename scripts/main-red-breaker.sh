#!/usr/bin/env bash
# main-red-breaker.sh — the DECIDE step for a non-required CI job: a red that
# main already carries on the same step is INHERITED, not the author's.
#
# THE NUMBER THIS EXISTS FOR (task-e638b950726fea51). 631 of 1,207 PR reds in
# 14 days (52 percent) were main's own defect showing up on every PR: doc-gates
# citation guard (186), doc-gates EXIT-trap selftest (171), required-checks-
# drift (148), Sobelow stale pin (32), compose env census (32), gofmt drift
# (25). Each cost an author a read and often a rerun for a defect that was not
# theirs, while the main watcher already owned it.
#
# THE DAMAGE IS NOT THE WASTED TIME — IT IS THE HABIT. A breaker that
# CONFIDENTLY MISLABELS is worse than no breaker, because people act on it: a
# required gate's red starts reading as noise. So this script has THREE
# verdicts, not two, and "I cannot tell" is never folded into "yours":
#
#   INHERITED-FROM-MAIN      exit 0, ::notice   main already fails this, same signature
#   FAIL (this PR's own)     exit 1, ::error    main PROVABLY ran the step and passed it
#   OWNERSHIP-UNDETERMINED   exit 1, ::warning  main's state is unreadable, absent,
#                                               cancelled, or never reached the step
#   RUNNER-LOCAL             exit 0, ::warning  the HOST caused it — a known signature
#                                               in this red's OWN body (see M6)
#   STALE-BASE               exit 0, ::warning  main's compared run tested NEWER code
#                                               and passes; your base predates the fix
#                                               your diff cannot reach (see M7) — and
#                                               only when NO changed file sits under
#                                               what the failed step reads (see M8)
#
# VERDICT ORDER, and it is load-bearing (pinned by a textual arm, as #16384's
# 22d pins RUNNER-LOCAL): RUNNER-LOCAL is decided FIRST, because a host-caused
# crash is about neither tree. Then M7's tree check, because a comparison across
# different code cannot support ANY ownership claim. Only then PASSED. INHERITED
# is deliberately NOT gated by M7 — main failing the same step is evidence
# whichever tree it failed on, and gating it would let a tree mismatch
# manufacture an accusation out of an inheritance.
#
# UNDETERMINED still exits 1 — these are non-required jobs, so the red blocks
# nothing, and failing closed can never wave a real PR defect through. What
# changes is the CLAIM: it says out loud that it is not accusing the author.
#
# HOW A JOB USES IT. Every gate step in the job carries `id: sN` and
# `continue-on-error: true`, so the job runs to the end and the outcome of
# each step is known. The LAST step runs this script with:
#
#   STEP_OUTCOMES   ${{ toJSON(steps) }}          — id -> {outcome, ...}
#   STEP_NAMES      JSON {"sN": "<step name>", …} — generated next to the ids
#   JOB_NAME        the job's display name (matched against main's run)
#   WORKFLOW_FILE   e.g. doc-gates.yml
#   GITHUB_EVENT_NAME, GITHUB_REPOSITORY, GITHUB_TOKEN (actions: read)
#
# ── THE THREE MISLABELS THIS VERSION CLOSES (all observed 2026-09-05/06) ─────
#
# M1. IT MATCHED MAIN'S JOB BY EXACT NAME, AND A MATRIX JOB IS NOT NAMED THAT.
#     MEASURED: main run 33968984175 (security.yml, 2026-09-05T13:28Z) reads
#     `"conclusion": "success"` at the RUN level while its job
#     'Sobelow static analysis (regression gate, baseline .sobelow-skips)
#      (27.0, 1.18.1)' reads `"conclusion": "failure"`. security.yml passes
#     JOB_NAME without the ` (27.0, 1.18.1)` matrix tuple GitHub appends, so
#     `j["name"] == JOB_NAME` matched NOTHING and the breaker printed
#     "has this job GREEN or absent, so the red is this PR's own" on #16189 and
#     #16136 — for a `DOS.StringToAtom` finding in api/lib/barkpark/validation.ex,
#     a file neither PR touched. Main's job had failed. FIX: match the exact name OR
#     `JOB_NAME + " ("` (the matrix leg), union every leg, and never key the
#     lookup on the RUN's conclusion — a continue-on-error job leaves the run
#     green over a failed job.
#
# M2. IT COMPARED AGAINST A RUN THAT NEVER REACHED THE STEP.
#     MEASURED: PR #15517, `Smoke arms` — a `sys_sigaltstack(): Internal error
#     … Aborted (core dumped)` in a diff containing zero API code. Main's own
#     run had reddened on an EARLIER step, and steps in these jobs are
#     sequential, so main stamped every later step `skipped` and NEVER EXECUTED
#     the arm being compared. The breaker asked "is this failing on main?", got
#     "no", and read that as "then it is yours" — when the truth was
#     **"main never ran it."** Absence of a failure is not evidence of a pass
#     when the step never executed. FIX: classify each of our failed steps
#     against main as FAILED / PASSED / NOT-REACHED / UNKNOWN, and only a
#     PASSED — main demonstrably ran the step and it succeeded — can carry the
#     verdict "this is yours". NOT-REACHED and UNKNOWN are UNDETERMINED.
#
# M3. IT READ A STALE, OR AN UNINFORMATIVE, MAIN RUN — AND CALLED IT GREEN.
#     MEASURED: PR #16233's Decide step printed "Main's newest completed run
#     has this job GREEN or absent, so the red is this PR's own" naming a run
#     that had concluded FAILURE 36 minutes earlier. That one sentence
#     conflated four different states: main is green / main's run has no job of
#     this name / main's jobs JSON did not parse / the API returned an error
#     body. Only the first is evidence about the author. FIX: they are now four
#     distinct verdicts, three of them UNDETERMINED; the run is chosen from the
#     newest INFORMATIVE completed runs (a `cancelled` or `startup_failure` run
#     carries no information about main's health — this fleet cancels
#     superseded runs constantly); and every verdict line states the run's id,
#     head sha, conclusion and AGE IN MINUTES so a stale comparison is visible
#     rather than implied.
#
# M4. ITS OWN OUTPUT WAS NOT A ROUND-TRIPPABLE FORMAT. Found 2026-09-06 by
#     replaying main run 33968984175 through v1 and v2 instead of through a
#     fixture — no arm in the harness had it. Main's verdict sentence joins its
#     failed step names with ';', and security.yml's gate step is named
#     "Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds …)".
#     Split back on ';' that yields two names matching nothing, so a PR failing
#     the EXACT step main fails read as "a step main does not": a FOURTH route
#     to the same wrong sentence, from the breaker parsing its own prose. FIX:
#     main also prints one unambiguous MAIN-FAILED-STEP line per step, the
#     parser prefers those, and a legacy ';'-joined recovery that contained a
#     ';' is marked AMBIGUOUS — it can still inherit, but it can never blame.
#     M4b (2026-09-06, task-11060320ab1e6650): that AMBIGUOUS flag was set from
#     the sentence and never cleared when the markers WERE parsed, so on a main
#     failing 2+ steps every PR-own red read OWNERSHIP-UNDETERMINED — 7 of 8
#     doc-gates PR reds that day. The flag now means what it says: legacy-only.
#
# M5. IT COMPARED AGAINST A RUN THAT NEVER RAN THE JOB, AND AGAINST A SIGNATURE
#     THAT COULD NOT SEE THE FINDING. Both closed here; see the M5 block at the
#     run selection and the SOBELOW block in the normaliser.
#
# M6. IT ACCUSED FOUR PRs OF A CRASH THE RUNNER CAUSED (task-572a62485cb1f8da).
#     MEASURED 2026-09-06 (task-f21e6a627ca13ef8): compose-smoke's green and
#     refusal arms die intermittently with
#       sys/unix/sys_signal_stack.c:101:sys_sigaltstack(): Internal error:
#       Failed to set alternate signal stack   ->   Aborted (core dumped)
#       ->   FAIL green arm: api container is not cleanly running
#     The BEAM aborts at boot inside the musl runtime image, before any repo
#     code runs. It is a HOST property: every crash since the hardware census
#     step landed ran on INTEL(R) XEON(R) PLATINUM 8573C (runs 34020171927,
#     34020897938, 34020905909) and 0 of 7 clean census runs did; over 85
#     executed runs, 9 of 16 in Azure westus3+centralus crashed and 0 of 69
#     elsewhere (p~1e-8), runner/image/agent/OS identical across all 85.
#
#     Every verdict this script had was a claim about the TREE — main's or the
#     author's — so a host-caused red could only be sorted into one of them,
#     and it was sorted into the worst one. Runs 33981944988, 33985199172,
#     33988481430, 34018218144, 34018443211 and 34019839592 were told the red
#     was the PR's own. TWO OF THE THREE ACCUSED ARMS TOOK THE **PASSED** PATH:
#     main had run the same step and passed it, so the script said "yours"
#     WITHOUT EVER COMPARING SIGNATURES. A third (34019839592) took the
#     signature path and read OWN because the crash log lines vary between
#     runs. And 34019702764 read INHERITED only by luck — main happened to
#     crash on the same host minutes earlier.
#
#     FIX, and the ORDER IS THE FIX: a RUNNER-LOCAL check on the PR's OWN
#     failure body, running BEFORE main is read at all — therefore before both
#     the PASSED path and the signature path, the only two routes to an
#     accusation. It needs nothing from main, because "the host did this" is
#     not a comparative claim. Its verdict is a FOURTH one: neither inherited
#     nor own. It does not red the check (exit 0), and it is not silently green
#     either — it prints a ::warning naming the signature, the host measurement
#     that justified the entry, and the row that filed it.
#
#     THE SIGNATURE LIST IS DATA, NOT A REGEX IN THIS FILE:
#     scripts/main-red-breaker.runner-local.json, one entry per signature, each
#     carrying the DATE and the MEASUREMENT that established the host-property
#     claim. An allowlist that grows stops discriminating, so the loader
#     REFUSES an entry missing either field, says so in the log, and attributes
#     the red exactly as if the entry were absent. A future entry therefore
#     costs its author a measurement, which is the price of the exemption.
#
# M7. IT COMPARED AGAINST A DIFFERENT TREE AND CALLED THE DIFFERENCE "YOURS"
#     (task-c3b5f1494ed523c3 base-behind, task-f89558a95762863a base-ahead).
#     EVERY PROOF THIS SCRIPT HAD ANSWERS "DID MAIN PASS THIS STEP". NONE OF
#     THEM ANSWERS "DID MAIN PASS IT ON THIS CODE." api_trusted, log_parsed and
#     job_trusted are all statements about main's RUN; the verdict is a
#     statement about the PR's TREE.
#
#     MEASURED 2026-09-08, 60 failed pull_request runs, 19 carrying the accusing
#     sentence, each classified by comparing the PR's baseRefOid against the
#     head_sha of the main run THE BREAKER ITSELF NAMES:
#       base AHEAD of main's compared run   7 / 19
#       identical (a sound comparison)      9 / 19
#       base BEHIND main's compared run     3 / 19
#       diverged / unclassifiable           0 / 19
#     FEWER THAN HALF OF ITS ACCUSATIONS RESTED ON A LIKE-FOR-LIKE COMPARISON.
#
#     PROVEN WRONG END TO END on PR #16905, doc-gates run 34184567216: the
#     breaker printed "Main RAN that step and it PASSED, so the red is this PR's
#     own. (Main run 34184554269, head 5ebf6e29 …)". What failed was a NOVEL
#     stale-lineref finding against the events-landed payload test, whose comment
#     cited a line in tasks/landed.ex that had since moved. (Named without the
#     file:line form on purpose — quoting a line number here would itself be the
#     defect the sweep exists to stop, and the escape hatch is not the answer.)
#     #16905 changed only plugins/tasks.ex and docs/openapi.json — neither file.
#     The citing test ARRIVED ON MAIN in eb582a3f0 at 03:44:33Z; the compared
#     main run was created 03:44:32Z, ONE SECOND EARLIER, and
#     compare(5ebf6e293...eb582a3f0) = ahead 1 / behind 0. #16905's base IS
#     eb582a3f0. Lineref counts: main 03:44Z 145 known / 0 novel; #16905 145 / 1
#     novel; main 04:30Z 145 / 5 novel INCLUDING the identical finding — main
#     caught up and failed on the same thing 43 minutes later. A ONE-SECOND
#     WINDOW IN A FLEET THAT MERGES CONSTANTLY IS NOT A CORNER CASE.
#
#     THE LIMIT ON THAT NUMBER, stated because it is easy to inflate: base-ahead
#     proves the COMPARISON IS UNSOUND, not that each of those 7 verdicts was
#     factually wrong. Only #16905 is proven wrong end to end. Do not restate
#     7/19 as "7 false accusations".
#
#     FIX: ONE base-sha read and ONE compare call, consumed by BOTH directions.
#     ahead/diverged -> UNDETERMINED (main's run is not evidence about this
#     tree); behind -> STALE-BASE, exit 0, naming `gh pr update-branch`;
#     identical -> attributed exactly as before; unknown -> attributed exactly
#     as before, because a guard that fires when it cannot see would silence the
#     breaker wholesale (which is what #16908 did and #16928 had to undo).
#     A SECOND, INDEPENDENTLY-WRITTEN BASE-SHA READER WOULD BE A SECOND DEFECT
#     WEARING A FIX'S CLOTHES: there is exactly one, and both verdicts use it.
#
#     NOT COVERED HERE, AND NOT PRETENDED TO BE: a genuinely FLAKY job. On the
#     same sha as #16905's doc-gates red, compose-smoke run 34184567197 failed
#     on attempt 1 — the breaker accusing via its Smoke arms Decide step — and
#     SUCCEEDED on attempt 2 of the SAME run id, i.e. an unchanged tree by
#     construction. There the comparison was SOUND and the job is simply
#     non-deterministic. M7 leaves that case untouched by design; it is sized
#     first and built second under task-f89558a95762863a, because one instance
#     is not a rate.
#
#     WHY ONLY ON A PULL REQUEST. The not-a-pull_request clause below still
#     exits first, so a push to main never prints RUNNER-LOCAL. That is
#     deliberate twice over: main's red is MAIN'S STATE (a host that keeps
#     crashing main is a thing to see, not to excuse), and the log-recovery
#     parser reads exactly one wording out of main's log.
#
# ── HOW A FAILED SOBELOW JOB REACHES THE SECURITY GATE (history, corrected) ─
# Recorded 2026-09-05 (task-e65c78b1cd214237 criterion c3), when `sobelow` was
# continue-on-error and absent from `Security gate`'s needs. Both have changed:
# since 2026-09-17 the aggregator judges `sobelow` on `outputs.verdict`, and
# since 2026-09-25 (task-f248c4889c3322fd, a ruling from main) the job carries
# no continue-on-error, so a failed Sobelow job reds its own run and the gate.
# The reason once given here for the advisory posture — fingerprints "derived
# from compiled AST", unstable across toolchains — was false: Sobelow 0.14.1
# hashes phash2([type, vuln_source, filename, vuln_line_no]) and parses source,
# it never compiles it. security.yml's header states what was measured (the
# Config.* family only). This script still only decides WHOSE red it is, never
# whether a red blocks.
#
# DECISION (in order)
#   no step failed                          -> exit 0 (nothing to decide)
#   event is not pull_request               -> exit 1 on any failure. On main
#                                              itself the red is MAIN'S STATE and
#                                              must never be waved through. This
#                                              is also why main's log only ever
#                                              carries the FAIL wording, never
#                                              UNDETERMINED — see LOG RECOVERY.
#   our own failure body matches a known
#     runner-local signature                 -> exit 0, RUNNER-LOCAL (M6). FIRST,
#                                              before main is read: it is not a
#                                              claim about either tree.
#   main unreadable / no informative run     -> UNDETERMINED
#   main's jobs JSON unparsable              -> UNDETERMINED
#   no job of this name in main's run        -> UNDETERMINED (M1's shape)
#   any of our steps PROVABLY PASSED on main -> exit 1, that step is ours (and
#                                              any step it could not settle is
#                                              named as UNDETERMINED in the same
#                                              line, never folded into the blame)
#   any of our steps NOT-REACHED on main     -> UNDETERMINED (M2's shape)
#   main's step list came back ';'-shredded  -> UNDETERMINED (M4's shape)
#   all our steps FAILED on main, signature matches or is unverifiable
#                                            -> exit 0, INHERITED-FROM-MAIN
#   same steps, DIFFERENT failure signature  -> exit 1, the red is this PR's own
#   SIGNATURE-STRICT workflows (compose-smoke.yml, gh-36530) replace the two
#   lines above: signatures compared PER STEP against main's MAIN-STEP-SIG
#   records; a different one -> exit 1, own; one UNREADABLE on either side ->
#   UNDETERMINED, exit 1 — never "unverifiable, so inherited".
#
# The comparison is by STEP NAME within the SAME JOB NAME **and by a normalised
# FAILURE SIGNATURE**. Step name alone is too coarse, and it cost us a merge:
#
#   MEASURED 2026-09-03 (task-cf774c315a1deca0). PR #15784 added prose to
#   .github/workflows/architecture.yml that tripped required-checks-verify.sh's
#   advisory-prose clause. The 'Required-check spec gate' job was ALREADY red on
#   main at the SAME step from a DIFFERENT file (#15650's sidecar sentence), so
#   the PR's brand-new hit read as inherited and merged; main then carried two
#   hits instead of one. Same step, same script, same `FAIL:` header line — only
#   the file:line differed. A fresh defect hid inside an already-red step.
#
# SIGNATURE. Every error line of a red is normalised (leading runner timestamp,
# ANSI colour, `##[error]`/`##[warning]` annotation prefix stripped; 7-40 char
# hex runs -> <sha>; every remaining digit run -> #; whitespace collapsed) so
# that the SAME defect reported at a shifted line, in a rerun, or under a new
# run id still matches, while a DIFFERENT file or a different message does not.
# Digits are erased on purpose: line drift must not manufacture a fresh red.
# The comparison is a SUBSET test, exactly like the step-name test: inherit only
# when every one of our normalised error lines also appears in main's.
#
# WHERE OUR SIGNATURE COMES FROM — and what is NOT available. The breaker runs
# as the LAST step of the very job it judges, so the job's own log is NOT
# readable: `gh api /actions/jobs/{id}/logs` 404s until the job is complete, and
# a check-run's annotations are not final either. The one source that exists at
# that moment is a CAPTURE FILE a gate step wrote while it was failing:
#
#   BREAKER_ERROR_LOG   default ${RUNNER_TEMP}/main-red-breaker-errors.txt
#                       plain raw log lines, appended by any gate step that
#                       wants its red discriminated. Raw is the contract: this
#                       script does the normalising, callers do not.
#
# When that file is absent or empty our signature is UNKNOWN. An unknown
# signature falls back to the v1 step-name-only verdict and SAYS SO in the
# notice (`SIGNATURE-UNVERIFIED`) — because failing closed there would turn all
# 631 known-inherited reds back on in one commit, and failing silently is what
# this change exists to stop. Main's side has no such problem: main's run is
# complete, so its job log is always readable.
#
# LOG RECOVERY — WHY THE JOBS API IS NOT ENOUGH. MEASURED 2026-09-03
# (task-2dbe8808f2a6f7b5). Every gate step carries `continue-on-error: true`,
# and the runner reports such a step as `"conclusion": "success"` even when it
# failed (only its `outcome` is `failure`, and `outcome` is not in the jobs
# API). Run 33788784458 job 100759983487 ('Doc budgets + anchors'): 33 gate
# steps, all `conclusion: success`, one `failure`, the Decide step. So a
# conclusion-keyed reader can only ever see the Decide step on main. The
# recovery needs no new API: main's Decide step PRINTED its gate-step names,
# and it prints them in exactly one wording because on a push run this script
# exits at the not-a-pull_request clause. A name recovered that way inherits
# ONLY on a VERIFIED signature.
#
# Because a gate step's `success` is ambiguous under continue-on-error, "main
# PASSED this step" is only ever asserted from one of three PROOFS:
#   (a) main's job concluded success        — nothing in it failed, full stop;
#   (b) main's Decide line was parsed       — we know main's complete failed set;
#   (c) main's jobs JSON marks some GATE step `conclusion: failure` — the job is
#       not continue-on-error-masked, so its step conclusions are truthful.
# Without one of those, a `success` step conclusion is UNKNOWN, not a pass.
#
# This script must never be wired into a required context
# (required-checks-floor.sh guards the four names; this script's harness asserts
# it names none of them).
#
# READING MAIN. One REST call for the newest completed push runs on main, one
# for the chosen run's jobs, one for the failing job's plain-text log.
# Unreadable main == UNDETERMINED (the job still reds), so an API outage can
# only make the breaker LESS forgiving and never more accusing; an unreadable
# main LOG only makes the signature unknown, which the notice states.
#
# HARNESS HOOKS. MAIN_RED_BREAKER_RUNNER_LOCAL_DATA=<file> overrides the
# runner-local signature data file, MAIN_RED_BREAKER_RUNS_FIXTURE=<file> supplies the runs listing,
# MAIN_RED_BREAKER_FIXTURE=<file> main's jobs JSON and
# MAIN_RED_BREAKER_LOG_FIXTURE=<file> main's raw job log, instead of the API
# (the harness also stubs curl); nothing else differs. M8's diff gate adds
# MAIN_RED_BREAKER_PR_FILES_FIXTURE, MAIN_RED_BREAKER_WORKSPACE and
# MAIN_RED_BREAKER_WORKFLOW_PATH (see the M8 block).
set -uo pipefail

say() { echo "main-red-breaker: $*"; }
[ -n "${STEP_OUTCOMES:-}" ] || { say "CANNOT DECIDE — STEP_OUTCOMES is empty; the Decide step must pass toJSON(steps)" >&2; exit 2; }
[ -n "${STEP_NAMES:-}" ]    || { say "CANNOT DECIDE — STEP_NAMES is empty; the step-id -> name map was not generated" >&2; exit 2; }
[ -n "${JOB_NAME:-}" ]      || { say "CANNOT DECIDE — JOB_NAME is empty" >&2; exit 2; }
[ -n "${WORKFLOW_FILE:-}" ] || { say "CANNOT DECIDE — WORKFLOW_FILE is empty" >&2; exit 2; }

# ── SIGNATURE-STRICT (gh-36530) ──────────────────────────────────────────────
# Compose smoke became a REQUIRED check (#36568), and for a required check the
# v1 fallback above is not acceptable: SIGNATURE-UNVERIFIED waves a red through
# on STEP NAME ALONE, and the job-wide subset test lets a line main printed
# under one step vouch for the same line under another. The #36568 review:
# "forgive only when the messages actually match". In a strict workflow:
#
#   * the comparison is PER STEP: a failed step is forgiven only when every
#     normalised error line this PR's capture holds FOR THAT STEP also appears
#     in main's failure FOR THE SAME STEP. Main's side comes from main's own
#     Decide step, which (strict workflows only) prints each failed step's
#     selected error lines as `MAIN-STEP-SIG` records keyed by step name. The
#     raw job log has no step names, and this file refutes positional and
#     timestamp attribution above (see the masking detector), so main says it.
#   * UNREADABLE ON EITHER SIDE IS NOT A MATCH. No tagged capture block for the
#     step, a block with no error-shaped line, a main run that printed no
#     records for the step (an older main run, a cancelled Decide step), or a
#     record set main marked incomplete -> OWNERSHIP-UNDETERMINED, exit 1.
#   * the normaliser additionally erases what differs between two runs of the
#     SAME failure: ISO timestamps and clock times anywhere in the line, UUIDs,
#     hashes of any length (sha256 included), temp paths and mktemp suffixes.
#
# WHY NOT EVERY WORKFLOW. The refusal half would switch every SIGNATURE-
# UNVERIFIED inheritance in the advisory jobs back to a red in one commit (the
# header's 631), which is not clearly safe; so the list below is the opt-in and
# every other workflow keeps the exact v1/v2 behaviour. The env knob can turn
# strict ON for another workflow (and the harness), never OFF for a listed one:
# a switch that silently weakens a required check is not a knob this file has.
SIGNATURE_STRICT_WORKFLOWS="compose-smoke.yml"
SIG_STRICT=0
case " ${SIGNATURE_STRICT_WORKFLOWS} " in *" ${WORKFLOW_FILE} "*) SIG_STRICT=1 ;; esac
[ "${MAIN_RED_BREAKER_SIGNATURE_STRICT:-}" = 1 ] && SIG_STRICT=1

TMPD="$(mktemp -d -t main-red-breaker.XXXXXX)"; trap 'rm -rf "$TMPD"' EXIT
printf '%s' "$STEP_OUTCOMES" > "$TMPD/outcomes.json"
printf '%s' "$STEP_NAMES"    > "$TMPD/names.json"

# ── the signature SELECTOR + NORMALISER, shared by every path below ────────
sigfile() { # $1 = file of RAW log lines, $2 = mode -> stdout: the selected error lines
  # mode ""      normalised, sorted -u           (every non-strict workflow, unchanged)
  # mode strict  STRICT-normalised, sorted -u    (SIGNATURE-STRICT, gh-36530)
  # mode raw     selected lines NOT normalised, in log order, duplicates kept —
  #              what main's strict Decide step prints, so the PR side applies
  #              ITS OWN normaliser to both halves (selection is idempotent:
  #              re-reading the selected lines selects them all again).
  python3 - "$1" "${2:-}" <<'PY'
import re, sys
MODE = sys.argv[2] if len(sys.argv) > 2 else ""
TS    = re.compile(r'^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s')
ANSI  = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
ANN   = re.compile(r'^##\[(?:error|warning|notice)\]')
SHA   = re.compile(r'\b[0-9a-f]{7,40}\b')
DIG   = re.compile(r'\d+')
# An error line OPENS a block; indented non-empty lines CONTINUE it. The
# continuation is not decoration: in the 2026-09-03 case the `FAIL:` header was
# byte-identical on both sides and the only thing that differed was the indented
# file:line detail underneath it. A first-line-only signature would have
# inherited that red too.
START = re.compile(r'##\[error\]|(?:^|[^A-Za-z])(?:FAIL|FAILED|ERROR)\b|\berror:|^\s*✗')
# THE SOBELOW FINDING SHAPE (task-e65c78b1cd214237, criterion c2). Sobelow does
# not print FAIL, ERROR, or an ##[error] annotation for a finding: it prints
#
#     DOS.StringToAtom: Unsafe `String.to_atom` - Low Confidence
#     File: lib/barkpark/content/validation.ex
#     Line: 188
#     Function: get_in_field:187
#     Variable: key
#
# — a header matching none of START's alternatives, and four UNINDENTED
# continuation lines that the indentation rule below therefore also drops. So
# for the whole security.yml sobelow job the signature set collapsed to the one
# line the runner appends, `Process completed with exit code 1`, which is
# byte-identical on every red anywhere. That is not a weak signature; it is a
# VACUOUS one, and it fails in the DANGEROUS direction: `comm -23` finds nothing
# our side has that main's lacks, so a PR carrying a BRAND-NEW Sobelow finding
# inherits main's unrelated red — the exact 2026-09-03 miss (#15784) the
# signature clause was built to stop, reopened for this one job.
# MEASURED 2026-09-05: main run 33968984175 job 101314071568 and PR job
# 101316469061 both report DOS.StringToAtom at
# lib/barkpark/content/validation.ex (Sobelow's own reported line, which the
# normaliser erases as a digit run anyway) — the harness feeds those two logs
# verbatim and asserts INHERITED, and asserts a DIFFERENT file still reads OWN.
SOBELOW = re.compile(r'^[A-Z][A-Za-z0-9]*\.[A-Za-z0-9_]+:\s.+\s-\s(?:High|Medium|Low) Confidence\s*$')
SOBELOW_FIELD = re.compile(r'^(?:File|Line|Col|Function|Variable|Template|Parameter):\s*\S')
# STRICT-only erasures (gh-36530): what differs between two runs of the SAME
# failure. Applied before the sha/digit rules, which would otherwise shred a
# UUID or a mixed-case mktemp suffix into letters-and-# that still differ.
ISO   = re.compile(r'\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?')
CLOCK = re.compile(r'\b\d{1,2}:\d{2}:\d{2}(?:[.,]\d+)?\b')
UUID  = re.compile(r'\b[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}\b')
TMPP  = re.compile(r'(?:/private)?/(?:var/)?tmp/[^/\s\'"`:;,()]+'
                   r'|(?:/private)?/var/folders/[^/\s]+/[^/\s]+/T/[^/\s\'"`:;,()]+'
                   r'|/home/runner/work/_temp/[^/\s\'"`:;,()]+|/__w/_temp/[^/\s\'"`:;,()]+'
                   r'|/github/runner_temp/[^/\s\'"`:;,()]+')
MKTMP = re.compile(r'\.([A-Za-z0-9]{6,})\b')
HASH  = re.compile(r'\b(?:sha(?:1|256|512):)?([0-9a-fA-F]{7,})\b')
def _mixed(tok):  # a random token mixes digits and letters, or both cases
    return (any(c.isdigit() for c in tok) and any(c.isalpha() for c in tok)) or \
           (any(c.isupper() for c in tok) and any(c.islower() for c in tok))
def strict_pre(t):
    t = ISO.sub('<ts>', t)
    t = CLOCK.sub('<ts>', t)
    t = UUID.sub('<uuid>', t)
    t = TMPP.sub('<tmp>', t)
    t = MKTMP.sub(lambda m: '.<rand>' if _mixed(m.group(1)) else m.group(0), t)
    t = HASH.sub(lambda m: '<hash>' if (_mixed(m.group(1)) or len(m.group(1)) >= 32) else m.group(0), t)
    return t
def norm(t):
    if MODE == "strict":
        t = strict_pre(ANN.sub('', t))
    t = DIG.sub('#', SHA.sub('<sha>', ANN.sub('', t)))
    return ' '.join(t.split())
out, inblock, insob = set(), False, False
rawout = []
for raw in open(sys.argv[1], errors='replace'):
    body = ANSI.sub('', TS.sub('', raw.rstrip('\r\n')))
    if body.startswith('##[breaker-step]'):
        continue                             # breaker-capture.sh's step tag, not output
    if SOBELOW.search(body):
        insob, inblock = True, False        # a finding block OPENS
    elif insob and SOBELOW_FIELD.match(body):
        pass                                 # its unindented File:/Line:/... rows
    else:
        insob = False
        if START.search(body):
            inblock = True
        elif not (inblock and body.strip() and body[:1].isspace()):
            inblock = False
            continue
    if MODE == "raw":
        if body.strip():
            rawout.append(body)
        continue
    n = norm(body)
    if n:
        out.add(n)
for n in (rawout if MODE == "raw" else sorted(out)):
    print(n)
PY
}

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

# Our failed step names, one per line, from the two JSON inputs.
python3 - "$TMPD/outcomes.json" "$TMPD/names.json" > "$TMPD/ours.txt" <<'PY' || { say "CANNOT DECIDE — STEP_OUTCOMES / STEP_NAMES did not parse as JSON" >&2; exit 2; }
import json, sys
outcomes = json.load(open(sys.argv[1])); names = json.load(open(sys.argv[2]))
for sid, meta in outcomes.items():
    # Only steps named in STEP_NAMES are GATE steps; a step that was already
    # advisory (continue-on-error before the breaker) is deliberately absent.
    if sid in names and isinstance(meta, dict) and meta.get("outcome") == "failure":
        print(names[sid])
PY

if [ ! -s "$TMPD/ours.txt" ]; then
  say "no gate step failed in '${JOB_NAME}' — nothing to decide"
  exit 0
fi
OURS="$(sort -u "$TMPD/ours.txt")"
OURS_1L="$(printf '%s' "$OURS" | tr '\n' ';')"

if [ "${GITHUB_EVENT_NAME:-}" != "pull_request" ]; then
  # THE ONE WORDING MAIN EVER PRINTS. The log-recovery parser below reads this
  # exact sentence out of main's job log; do not reshape it. It is also why
  # UNDETERMINED can never appear in a main log: main never reaches that code.
  say "FAIL — '${JOB_NAME}' failed on: ${OURS_1L}. This is not a pull_request run, so the red is main's state and stands."
  # M4, MEASURED 2026-09-06 by replaying main run 33968984175 through both
  # versions: the sentence above joins step names with ';' and security.yml's
  # Sobelow gate step is literally named
  #   "Sobelow (--skip reads api/.sobelow-skips baseline; --exit Low reds ...)".
  # Splitting that back on ';' yields two names that match nothing, so a PR
  # failing the very step main fails read as "a step main does not" — a fourth
  # route to the same wrong sentence, and one no fixture in the harness had.
  # These marker lines carry ONE NAME EACH and no delimiter at all. The
  # sentence stays for the logs already written; the parser prefers these.
  while IFS= read -r _s; do
    [ -n "$_s" ] && say "MAIN-FAILED-STEP in '${JOB_NAME}': ${_s}"
  done <<< "$OURS"
  # SIGNATURE-STRICT, the WRITE side (gh-36530): each failed step's selected
  # error lines, RAW, keyed by step name, closed by an END record carrying the
  # count. A step whose capture held no tagged block or no error-shaped line
  # still gets an END with 0 lines, so the PR side reads "main's message for
  # this step is unreadable" rather than "main printed nothing at all".
  if [ "$SIG_STRICT" = 1 ]; then
    _cap="${BREAKER_ERROR_LOG:-${RUNNER_TEMP:-/nonexistent}/main-red-breaker-errors.txt}"
    mkdir -p "$TMPD/emit"
    stepsig split "$_cap" "$TMPD/names.json" "$TMPD/emit" > "$TMPD/emit.idx" 2>/dev/null || : > "$TMPD/emit.idx"
    while IFS= read -r _s; do
      [ -n "$_s" ] || continue
      _f="$(awk -F'\t' -v OFS='\t' '$1 == "STEPFILE" { print $2, $3 }' "$TMPD/emit.idx" | while IFS="$(printf '\t')" read -r _n _p; do [ "$_n" = "$_s" ] && printf '%s\n' "$_p"; done | head -1)"
      : > "$TMPD/emit/sel.raw"
      [ -n "$_f" ] && [ -s "$_f" ] && sigfile "$_f" raw > "$TMPD/emit/sel.raw"
      stepsig emit "$TMPD/emit/sel.raw" "$JOB_NAME" "$_s"
    done <<< "$OURS"
  fi
  exit 1
fi

# ── M6: IS THIS RED THE HOST'S? (task-572a62485cb1f8da) ─────────────────────
# FIRST, and on THIS PR's failure body alone. Both routes to an accusation read
# main: the PASSED path ("main ran this step and passed it") and the signature
# path ("same step, different error text"). Two of the three accused compose-
# smoke runs took the PASSED path, which never looks at an error message at all
# — so a check placed inside the signature comparison would have caught one of
# three. A host-caused crash is not a claim about either tree, so it is settled
# before either tree is read, and it needs no API call to settle.
OUR_LOG="${BREAKER_ERROR_LOG:-${RUNNER_TEMP:-/nonexistent}/main-red-breaker-errors.txt}"
RUNNER_LOCAL_DATA="${MAIN_RED_BREAKER_RUNNER_LOCAL_DATA:-$(cd "$(dirname "$0")" && pwd)/main-red-breaker.runner-local.json}"
python3 - "$RUNNER_LOCAL_DATA" "$OUR_LOG" > "$TMPD/runner-local.txt" 2>/dev/null <<'PY' || : > "$TMPD/runner-local.txt"
import json, re, sys
data_path, log_path = sys.argv[1:3]
try:
    d = json.load(open(data_path))
except FileNotFoundError:
    print("NODATA\t%s\t\t" % data_path); raise SystemExit
except Exception as err:
    print("BADFILE\t%s\t%s\t" % (data_path, err)); raise SystemExit
sigs = d.get("signatures")
if not isinstance(sigs, list):
    print("BADFILE\t%s\tno 'signatures' list\t" % data_path); raise SystemExit

# THE TRIPWIRE THAT KEEPS THE ALLOWLIST HONEST. An entry here suppresses an
# accusation, so it must carry the two things that make the suppression
# checkable by a reader: WHEN the host-property claim was established, and HOW.
# A missing one is not a warning to fix later — the entry is REFUSED and the red
# is attributed exactly as it would have been with no file at all.
DATE = re.compile(r'^\d{4}-\d{2}-\d{2}$')
TS   = re.compile(r'^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s')
ANSI = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
MIN_MEASUREMENT = 40   # a sentence, not a shrug
good = []
for i, e in enumerate(sigs):
    if not isinstance(e, dict):
        print("REJECT\tentry #%d\tnot an object\t" % i); continue
    sid  = str(e.get("id") or "").strip()
    pat  = str(e.get("pattern") or "")
    date = str(e.get("date") or "").strip()
    meas = str(e.get("measurement") or "").strip()
    label = sid or ("entry #%d" % i)
    why = []
    if not sid:                    why.append("no id")
    if not pat:                    why.append("no pattern")
    if not DATE.match(date):       why.append("no ISO date (YYYY-MM-DD) saying when this was measured")
    if len(meas) < MIN_MEASUREMENT:why.append("no measurement saying how the host-property claim was established")
    if why:
        print("REJECT\t%s\t%s\t" % (label, "; ".join(why))); continue
    try:
        rx = re.compile(pat)
    except re.error as err:
        print("REJECT\t%s\tpattern is not a valid regular expression: %s\t" % (label, err)); continue
    good.append((sid, date, meas, rx))
print("LOADED\t%d\t%d\t" % (len(good), len(sigs)))
try:
    fh = open(log_path, errors="replace")
except Exception:
    raise SystemExit
for raw in fh:
    body = ANSI.sub('', TS.sub('', raw.rstrip('\r\n'))).strip()
    for sid, date, meas, rx in good:
        if rx.search(body):
            # One field per line, NEVER an empty one: tab is IFS whitespace,
            # so bash's `read` collapses a run of tabs into a single delimiter
            # and an empty middle field would shift every field after it.
            print("MATCH\t%s\t%s\t%s" % (sid, date, ' '.join(body.split())[:300]))
            print("MEASUREMENT\t%s" % ' '.join(meas.split()))
            raise SystemExit
PY

RL_ID=""; RL_DATE=""; RL_LINE=""; RL_MEAS=""
while IFS="$(printf '\t')" read -r _k _f2 _f3 _f4; do
  case "$_k" in
    REJECT)
      say "RUNNER-LOCAL DATA: REFUSED entry '${_f2}' in ${RUNNER_LOCAL_DATA} — ${_f3}. An allowlist entry that cannot say WHEN and HOW the host-property claim was measured may not suppress an accusation, so this red is attributed exactly as if the entry were absent." >&2
      echo "::warning title=Main-red breaker: runner-local entry REFUSED::'${_f2}' in ${RUNNER_LOCAL_DATA}: ${_f3}. It suppresses nothing."
      ;;
    NODATA)  say "RUNNER-LOCAL DATA: no signature file at ${_f2} — every red is attributed on the tree alone." ;;
    BADFILE) say "RUNNER-LOCAL DATA: ${_f2} did not load (${_f3}); no signature suppresses anything." >&2 ;;
    MATCH)       RL_ID="$_f2"; RL_DATE="$_f3"; RL_LINE="$_f4" ;;
    MEASUREMENT) RL_MEAS="$_f2" ;;
  esac
done < "$TMPD/runner-local.txt"

if [ -n "$RL_ID" ]; then
  MSG="RUNNER-LOCAL — '${JOB_NAME}' failed on: ${OURS_1L}, and this red's OWN failure body carries the known runner-local signature '${RL_ID}' (recorded ${RL_DATE} in ${RUNNER_LOCAL_DATA}, filed as task-572a62485cb1f8da): \"${RL_LINE}\". That is a property of the HOST this job landed on, not of this branch. ${RL_MEAS} So this red is NOT attributed to this PR, and it is not inherited from main either — it is neither, and no comparison against main was made. ACTION: rerun this job; it will usually land on a different host. If it reproduces across several reruns, the entry above is wrong for your case — remove or narrow it with a new measurement, never widen it."
  say "$MSG"
  echo "::warning title=Main-red breaker: RUNNER-LOCAL, not this PR::${MSG}"
  { echo "### Runner-local failure — not attributed to this PR"; echo; echo "$MSG"; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
fi

# ── the three verdicts ──────────────────────────────────────────────────────
# UNDETERMINED is the whole point of this version: a breaker that confidently
# mislabels trains the fleet to read reds as noise. It exits 1 (the red stands,
# nothing is waved through) but makes NO claim about the author.
undetermined() {
  say "OWNERSHIP-UNDETERMINED — '${JOB_NAME}' failed on: ${OURS_1L}. $1 This is NOT a claim that the red is yours: the breaker could not establish that main passes these step(s), and it will not guess. ${MAIN_RUN_DESC:-}" >&2
  echo "::warning title=Main-red breaker: ownership undetermined::'${JOB_NAME}' failed on ${OURS_1L}. $1 Not attributed to this PR. ${MAIN_RUN_DESC:-}"
  { echo "### Ownership undetermined"; echo; echo "'${JOB_NAME}' failed on ${OURS_1L}."; echo; echo "$1"; echo; echo "${MAIN_RUN_DESC:-}"; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 1
}

# Main's newest INFORMATIVE completed push run of this workflow, and its jobs.
# "Informative" excludes cancelled / skipped / startup_failure: this fleet
# cancels superseded main runs constantly (21 of 60 doc-gates runs, measured
# 2026-09-01), and a cancelled run has no job conclusions to compare against —
# taking it and finding nothing is exactly how M3 read a red main as green.
MAIN_JOBS="$TMPD/main-jobs.json"
MAIN_RUN_DESC=""
# M5's predicate: did a job of this name actually EXECUTE in this run's jobs
# listing? `skipped` and `cancelled` are NOT executions — they are the two ways
# a job can be present and carry no evidence. Absent is not an execution either.
# The matrix-leg match is the same one the classifier uses (M1).
job_executed() { # $1 = jobs JSON, $2 = JOB_NAME -> rc 0 if some leg ran to a verdict
  python3 - "$1" "$2" <<'PY'
import json, sys
want = sys.argv[2]
try:
    d = json.load(open(sys.argv[1]))
    jobs = d.get("jobs") or []
except Exception:
    raise SystemExit(1)
for j in jobs:
    n = j.get("name")
    if n == want or (isinstance(n, str) and n.startswith(want + " (")):
        if j.get("conclusion") in ("success", "failure"):
            raise SystemExit(0)
raise SystemExit(1)
PY
}
if [ -n "${MAIN_RED_BREAKER_FIXTURE:-}" ]; then
  cp -- "$MAIN_RED_BREAKER_FIXTURE" "$MAIN_JOBS" 2>/dev/null || : > "$MAIN_JOBS"
  MAIN_RUN_ID="fixture"
  MAIN_RUN_DESC="(main run fixture)"
else
  API="https://api.github.com/repos/${GITHUB_REPOSITORY:-}"
  auth=(-H "Authorization: Bearer ${GITHUB_TOKEN:-}" -H "Accept: application/vnd.github+json")
  RUNS="$TMPD/main-runs.json"
  if [ -n "${MAIN_RED_BREAKER_RUNS_FIXTURE:-}" ]; then
    cp -- "$MAIN_RED_BREAKER_RUNS_FIXTURE" "$RUNS" 2>/dev/null || : > "$RUNS"
  else
    curl -sS --max-time 20 "${auth[@]}" "${API}/actions/workflows/${WORKFLOW_FILE}/runs?branch=main&event=push&status=completed&per_page=10" -o "$RUNS" 2>/dev/null || : > "$RUNS"
  fi
  # id, head sha, conclusion, and how many minutes ago it finished — the age is
  # printed in every verdict so a stale comparison is visible, not implied.
  python3 - "$RUNS" > "$TMPD/runsel.txt" 2>/dev/null <<'PY' || : > "$TMPD/runsel.txt"
import calendar, json, sys, time
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("  "); raise SystemExit
runs = d.get("workflow_runs") or []
UNINFORMATIVE = {"cancelled", "skipped", "startup_failure", "stale", None, ""}
skipped = 0
# M5: emit up to LIMIT candidates, newest first, instead of stopping at the
# first one. The bash side walks them until it finds a run that actually RAN
# the job of interest; without candidates there is nothing to walk.
LIMIT = 5
out = []
for r in runs:
    c = r.get("conclusion")
    if c in UNINFORMATIVE:
        skipped += 1
        continue
    age = "?"
    try:
        t = calendar.timegm(time.strptime(r.get("updated_at") or "", "%Y-%m-%dT%H:%M:%SZ"))
        age = str(max(0, int((time.time() - t) // 60)))
    except Exception:
        pass
    out.append(r)
    print("%s %s %s %s %d" % (r.get("id"), (r.get("head_sha") or "?")[:8], c, age, skipped))
    if len(out) >= LIMIT:
        break
print("")
PY
  MAIN_RUN_ID=""; MAIN_RUN_SHA=""; MAIN_RUN_CONCL=""; MAIN_RUN_AGE=""; MAIN_SKIPPED=""
  read -r MAIN_RUN_ID MAIN_RUN_SHA MAIN_RUN_CONCL MAIN_RUN_AGE MAIN_SKIPPED < "$TMPD/runsel.txt" || true
  if [ -z "${MAIN_RUN_ID:-}" ]; then
    undetermined "Could not read main: no informative completed run of ${WORKFLOW_FILE} on main was returned by the API (every one of the newest 10 was cancelled/skipped, or the request failed). Main's state is unknown from here."
  fi

  # ── M5: THE NEWEST RUN NEED NOT HAVE RUN THIS JOB (task-e65c78b1cd214237) ──
  # A run being informative says nothing about the JOB inside it. security.yml's
  # sobelow job carries `if: needs.changes.outputs.api == 'true'` (security.yml:274),
  # and the workflow's own header records that a job skipped by a job-level `if:`
  # PUBLISHES a check run with conclusion `skipped`. So after any main merge that
  # touches no api/ path, main's newest completed run holds this job as
  # `skipped` — a state carrying zero evidence about main's health at that step,
  # which the classifier can only render as NOT-REACHED (undetermined) while the
  # run one merge older was failing the very step this PR fails.
  #
  # A skipped job is NOT a green job and it is NOT an absent job: it is a run
  # that has nothing to say. So the selection WALKS BACK, newest first, over at
  # most MAIN_RUN_WALKBACK informative runs, and stops at the first one where a
  # job of this name actually EXECUTED — conclusion `success` or `failure`.
  # Bounded on purpose: an unbounded walk turns one API read into a paging loop
  # and, worse, would silently compare against a tree that is hours old. If no
  # candidate ran the job, the newest informative run is kept (the pre-M5
  # behaviour) and the existing NOJOB / NOT-REACHED clauses answer UNDETERMINED.
  #
  # MEASURED 2026-09-06: 160 of 160 newest completed security.yml push runs on
  # main ran the sobelow job (7 jobs each), so this shape is LATENT here today
  # rather than the mechanism behind the six mislabels of 2026-09-05 (those were
  # M1, the matrix-leg name). It is one non-api merge away from being live, and
  # every dispatcher-gated job in every breaker workflow shares it.
  MAIN_RUN_WALKBACK="${MAIN_RUN_WALKBACK:-5}"
  _cand_id=""; _cand_sha=""; _cand_concl=""; _cand_age=""; _cand_skipped=""; _walked=0; _chosen=0
  while read -r _cand_id _cand_sha _cand_concl _cand_age _cand_skipped; do
    [ -n "${_cand_id:-}" ] || continue
    [ "$_walked" -lt "$MAIN_RUN_WALKBACK" ] || break
    if [ -n "${MAIN_RED_BREAKER_JOBS_DIR:-}" ]; then
      cp -- "${MAIN_RED_BREAKER_JOBS_DIR}/${_cand_id}.json" "$MAIN_JOBS" 2>/dev/null || : > "$MAIN_JOBS"
    else
      curl -sS --max-time 20 "${auth[@]}" "${API}/actions/runs/${_cand_id}/jobs?per_page=100" -o "$MAIN_JOBS" 2>/dev/null || : > "$MAIN_JOBS"
    fi
    _walked=$((_walked + 1))
    if job_executed "$MAIN_JOBS" "$JOB_NAME"; then
      MAIN_RUN_ID="$_cand_id"; MAIN_RUN_SHA="$_cand_sha"; MAIN_RUN_CONCL="$_cand_concl"
      MAIN_RUN_AGE="$_cand_age"; MAIN_SKIPPED="$_cand_skipped"; _chosen=1
      break
    fi
  done < "$TMPD/runsel.txt"
  if [ "$_chosen" = 0 ]; then
    # Nothing in the window executed the job. Keep the newest informative run so
    # the verdict still names a real run, and say the walk found nothing.
    if [ -n "${MAIN_RED_BREAKER_JOBS_DIR:-}" ]; then
      cp -- "${MAIN_RED_BREAKER_JOBS_DIR}/${MAIN_RUN_ID}.json" "$MAIN_JOBS" 2>/dev/null || : > "$MAIN_JOBS"
    else
      curl -sS --max-time 20 "${auth[@]}" "${API}/actions/runs/${MAIN_RUN_ID}/jobs?per_page=100" -o "$MAIN_JOBS" 2>/dev/null || : > "$MAIN_JOBS"
    fi
  fi
  MAIN_RUN_DESC="(Main run ${MAIN_RUN_ID}, head ${MAIN_RUN_SHA}, concluded ${MAIN_RUN_CONCL} ${MAIN_RUN_AGE} min ago${MAIN_SKIPPED:+, after skipping ${MAIN_SKIPPED} uninformative cancelled/skipped run(s)}.)"
  if [ "$_chosen" = 1 ] && [ "$_walked" -gt 1 ]; then
    MAIN_RUN_DESC="${MAIN_RUN_DESC} (Walked back past $((_walked - 1)) newer main run(s) in which '${JOB_NAME}' did not EXECUTE — a job skipped by its dispatcher is not a green job.)"
  elif [ "$_chosen" = 0 ] && [ "$_walked" -gt 0 ]; then
    MAIN_RUN_DESC="${MAIN_RUN_DESC} (No job named '${JOB_NAME}' EXECUTED in any of the newest ${_walked} informative main run(s).)"
  fi
fi

# Main's job log. Fetched BEFORE the classification, because it carries main's
# failed GATE step names (the API cannot: continue-on-error) as well as its
# signature. The job id comes from the classifier's first pass, so this is a
# two-pass read of the same JSON — cheap, and it keeps the id logic in one file.
python3 - "$MAIN_JOBS" "$JOB_NAME" > "$TMPD/mainjob.id" 2>/dev/null <<'PY' || : > "$TMPD/mainjob.id"
import json, sys
want = sys.argv[2]
def matches(n):
    # M1: a matrix leg is published as "<name> (27.0, 1.18.1)". Exact name OR
    # the matrix-suffixed form; never the run's conclusion.
    return n == want or (isinstance(n, str) and n.startswith(want + " ("))
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    raise SystemExit
best = ""
for j in d.get("jobs") or []:
    if not matches(j.get("name")):
        continue
    if j.get("conclusion") == "failure":
        print(j.get("id") or ""); raise SystemExit
    best = best or str(j.get("id") or "")
print(best)
PY
MAIN_JOB_ID="$(head -1 "$TMPD/mainjob.id" 2>/dev/null | tr -d "[:space:]")"

# ── M7: THE ANCESTRY PRIMITIVE — WHICH TREE DID MAIN RUN? ────────────────────
# Every proof this script had answers "did main pass this step". NONE of them
# answers "did main pass it on THIS CODE". `api_trusted`, `log_parsed` and
# `job_trusted` are all statements about main's RUN; the verdict is a statement
# about the PR's TREE. That gap is M7, and it produces false accusations in BOTH
# directions off the same missing fact:
#
#   BASE AHEAD  — the PR's base contains commits no completed main run has yet
#                 exercised. Main's job could not have executed the defect, so
#                 "Main RAN that step and it PASSED" is true of a tree that does
#                 not contain the bug, asserted about a tree that does.
#   BASE BEHIND — main's compared run tested NEWER code than the PR. A step main
#                 passes may pass BECAUSE OF A FIX THE PR'S BASE PREDATES, which
#                 the PR's diff cannot reach. That is the STALE-BASE class.
#
# ONE READ AND ONE COMPARE SETTLE BOTH. A second, independently-written base-sha
# reader would be a second defect wearing a fix's clothes, so there is exactly
# one here and both verdicts consume it.
#
# MEASURED 2026-09-08 over 60 failed pull_request runs: 19 carried the accusing
# sentence — 7 base-ahead, 3 base-behind, 9 identical, 0 unclassifiable. FEWER
# THAN HALF OF THE BREAKER'S ACCUSATIONS RESTED ON A LIKE-FOR-LIKE COMPARISON.
# That line alone justifies the primitive without any single verdict having to
# be proven wrong — and the limit is stated on purpose: base-ahead proves the
# COMPARISON UNSOUND, not that each of those 7 verdicts was factually wrong.
# Only PR #16905 is proven wrong end to end (main run 34184554269 created
# 03:44:32Z on head 5ebf6e293; the citing test arrived in eb582a3f0 at
# 03:44:33Z; compare = ahead 1 / behind 0; #16905's base IS eb582a3f0; main
# failed the identical finding 43 minutes later).
#
# UNKNOWN IS NOT A VERDICT AND MUST NOT SILENCE ANYTHING. On a push run there is
# no base; with no token or no event file the read fails. In every such case
# TREE_REL is `unknown` and attribution proceeds exactly as before — a guard
# that fires when it cannot see would silence the breaker wholesale, which is
# the failure #16908 caused and #16928 had to undo.
PR_BASE_SHA="${MAIN_RED_BREAKER_BASE_SHA:-}"
if [ -z "$PR_BASE_SHA" ] && [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && [ -s "${GITHUB_EVENT_PATH:-/nonexistent}" ]; then
  PR_BASE_SHA="$(python3 -c 'import json,sys
try:
    print((json.load(open(sys.argv[1])).get("pull_request") or {}).get("base",{}).get("sha") or "")
except Exception:
    print("")' "$GITHUB_EVENT_PATH" 2>/dev/null | tr -d "[:space:]")"
fi

# identical | ahead | behind | diverged | unknown.
# `ahead` means the SECOND ref is ahead of the first: base is a DESCENDANT of
# main's compared head, i.e. main's run never contained the base. The direction
# is easy to invert, so it is asserted by a harness arm rather than by comment.
TREE_REL="${MAIN_RED_BREAKER_TREEREL_FIXTURE:-}"
if [ -z "$TREE_REL" ]; then
  TREE_REL="unknown"
  if [ -n "$PR_BASE_SHA" ] && [ -n "${MAIN_RUN_SHA:-}" ] && [ -z "${MAIN_RED_BREAKER_FIXTURE:-}" ]; then
    _cmp="$(curl -sS --max-time 20 "${auth[@]}" "${API}/compare/${MAIN_RUN_SHA}...${PR_BASE_SHA}" 2>/dev/null \
            | python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("status") or "")
except Exception:
    print("")' 2>/dev/null | tr -d "[:space:]")"
    case "$_cmp" in identical|ahead|behind|diverged) TREE_REL="$_cmp" ;; esac
  fi
fi

MAIN_LOG="$TMPD/main-job.log"; : > "$MAIN_LOG"
if [ -n "${MAIN_RED_BREAKER_LOG_FIXTURE:-}" ]; then
  cp -- "$MAIN_RED_BREAKER_LOG_FIXTURE" "$MAIN_LOG" 2>/dev/null || : > "$MAIN_LOG"
elif [ -z "${MAIN_RED_BREAKER_FIXTURE:-}" ] && [ -n "$MAIN_JOB_ID" ]; then
  curl -sSL --max-time 20 "${auth[@]}" "${API}/actions/jobs/${MAIN_JOB_ID}/logs" -o "$MAIN_LOG" 2>/dev/null || : > "$MAIN_LOG"
fi

# ── CLASSIFY each of our failed steps against main ──────────────────────────
# FAILED      main fails it too            -> inheritable
# PASSED      main PROVABLY ran and passed -> this PR's own (the only accusing evidence)
# NOTREACHED  main skipped/cancelled it    -> UNDETERMINED (M2)
# UNKNOWN     main's success is masked by continue-on-error, or the job/JSON is
#             missing                      -> UNDETERMINED
python3 - "$MAIN_JOBS" "$JOB_NAME" "$TMPD/ours.txt" "$TMPD/names.json" "$MAIN_LOG" > "$TMPD/report.txt" 2>/dev/null <<'PY'
import calendar, json, re, sys, time

jobs_path, want, ours_path, names_path, log_path = sys.argv[1:6]
ours = [l.rstrip("\n") for l in open(ours_path) if l.strip()]
try:
    gate_names = set(json.load(open(names_path)).values())
except Exception:
    gate_names = set()

def matches(n):
    return n == want or (isinstance(n, str) and n.startswith(want + " ("))

status = "OK"
try:
    d = json.load(open(jobs_path))
    if not isinstance(d, dict) or "jobs" not in d:
        raise ValueError("no jobs key")
    alljobs = d.get("jobs") or []
except Exception:
    status = "NOJSON"
    alljobs = []

legs = [j for j in alljobs if matches(j.get("name"))]
if status == "OK" and not legs:
    status = "NOJOB"

# ── main's failed GATE steps, recovered from its own Decide line ────────────
# The jobs API reports every continue-on-error gate step as "success"; main's
# Decide step printed the truth. LOG_GREEN is the other half of the recovery:
# main saying "nothing to decide" is POSITIVE evidence that every gate step ran
# and passed — without it the common case would be UNKNOWN forever.
log_failed, log_parsed, log_green = set(), False, False
log_marked = False      # main used the unambiguous one-name-per-line markers
log_ambiguous = False   # only the legacy ';'-joined sentence was available AND it
                        # held a ';' — so the split may have shredded a step name
                        # that legitimately contains one (M4).
# THE QUOTED JOB NAME, and why it is a pattern rather than a literal
# (task-658971cd9db61621). These three lines are the READ side of a wire format
# whose WRITE side is the `say` calls near the top of this file, on main's push
# run. Both sides take the name from the Decide step's JOB_NAME env, not from the
# jobs API, so today they agree for every breaker job INCLUDING the security.yml
# matrix jobs: JOB_NAME there carries no ' (27.0, 1.18.1)' tuple on either side
# (main job 107532012469, 2026-09-24: "no gate step failed in 'Sobelow static
# analysis (regression gate, baseline .sobelow-skips)'", parsed). The optional
# ' (…)' tail is M1's matrix-leg convention applied to the one name-matching
# site that lacked it, so a JOB_NAME that someday carries the tuple on the
# writer's side and not the reader's still round-trips. It is NOT a second
# spelling of the name: the leading part is re.escape()d and must match whole.
NAMED = r"'%s(?: \([^()']*\))?'" % re.escape(want)
head = re.compile(r"main-red-breaker: FAIL — " + NAMED + r" failed on")
mark = re.compile(r"main-red-breaker: MAIN-FAILED-STEP in " + NAMED + r": ")
green = re.compile(r"main-red-breaker: no gate step failed in " + NAMED)
legacy = set()
# LIVENESS (task-658971cd9db61621 c1/c4). log_parsed going false is SILENT: the
# classifier just stops finding PASSED and every red reads UNDETERMINED. So the
# reader also records whether it READ a log at all and whether that log held ANY
# line this script writes — the difference between "main's Decide did not run"
# and "main's Decide wrote something this reader no longer understands".
decide_lines_read, breaker_seen = 0, []
try:
    for raw in open(log_path, errors="replace"):
        line = raw.rstrip("\r\n")
        decide_lines_read += 1
        if "main-red-breaker: " in line and len(breaker_seen) < 3:
            breaker_seen.append(line[line.find("main-red-breaker: "):][:160])
        if green.search(line):
            log_green = True; log_parsed = True
        km = mark.search(line)
        if km:
            name = line[km.end():].strip()
            if name:
                log_failed.add(name); log_marked = True; log_parsed = True
            continue
        hm = head.search(line)
        if not hm:
            continue
        m = re.search(r":\s*(.*?)\.\s+(?:This is not a pull_request run|\(Main run |Main's newest)", line[hm.end():])
        if not m:
            continue
        log_parsed = True
        blob = m.group(1)
        if ";" in blob:
            log_ambiguous = True
        # the whole blob is a candidate too: a SINGLE step whose name contains a
        # ';' round-trips only this way.
        for name in [q.strip() for q in blob.split(";")] + [blob.strip()]:
            if name:
                legacy.add(name)
except Exception:
    pass
# M4b: the ';' ambiguity is a property of the LEGACY sentence being the ONLY
# source. Once main printed the unambiguous one-name-per-line markers its failed
# set is known EXACTLY, so whether the prose sentence would have shredded a name
# is no longer a fact about anything. Leaving the flag set made the UNKNOWN
# clause below outrank PASSED on every main that fails 2+ steps — which is
# main's state all day: 7 of 8 doc-gates PR reds on 2026-09-06 (runs 34048731323
# 34048702712 34048598999 34048312911 34048184632 34047628152 34046862261) were
# told OWNERSHIP-UNDETERMINED for a red that was demonstrably their own
# (task-11060320ab1e6650). Legacy-only logs keep M4's protection untouched.
if log_marked:
    log_ambiguous = False
if not log_marked:
    log_failed |= legacy

api_failed, api_state, job_concls = set(), {}, []
for j in legs:
    job_concls.append(j.get("conclusion"))
    for s in j.get("steps") or []:
        n, c = s.get("name"), s.get("conclusion")
        if c == "failure":
            api_failed.add(n)
        prev = api_state.get(n)
        # union across matrix legs: a real failure anywhere wins, then a pass,
        # then a skip. Never let one leg's skip erase another leg's evidence.
        rank = {"failure": 3, "success": 2}.get(c, 1)
        if prev is None or rank > prev[0]:
            api_state[n] = (rank, c)

# (c) of the three PASS proofs: if the API marks a GATE step failed, this job's
# step conclusions are NOT continue-on-error-masked, so `success` means passed.
#
# WHY THIS BRANCH NEVER FIRES IN PRODUCTION, MEASURED RATHER THAN ASSUMED
# (task-658971cd9db61621). Across the SIX workflows that invoke this script,
# every step carrying an `id: sN` — which is exactly what STEP_NAMES maps, so
# exactly what `gate_names` holds — also carries `continue-on-error: true`.
# 57 of 57, read from the workflow files on 2026-09-08:
#     compose-smoke.yml 4/4 · doc-gates.yml 30/30 · go-format.yml 3/3 ·
#     required-checks-drift.yml 6/6 · security.yml 14/14
# Repo-wide the ratio is about 73 `continue-on-error` keys over ~886 step-starts
# across 64 workflow files (~8%), so the concentration is a property of the
# BREAKER JOBS specifically — and it is the shape this file's own header
# prescribes, not a smell. A continue-on-error step is reported by the jobs API
# with conclusion "success" EVEN WHEN IT FAILED, so `api_failed` can never
# contain a gate step and this intersection is empty BY CONSTRUCTION. That is
# why it fired 0 times in 34 sampled main jobs: an unreachable branch, not a
# quiet week.
#
# THE FAILURES ARE NOT SWALLOWED, WHICH IS WHY THAT SHAPE IS CORRECT: the Decide
# step running this script is not continue-on-error, and it fails the job on what
# the gate steps recorded (main run 34187182735: job `failure`, step 35 Decide
# `failure`, every gate step `success`). continue-on-error is how one adjudicator
# gets to see every failed gate before judging, not how failures disappear.
#
# IT IS KEPT, NOT DELETED. The unreachability is a property of the current job
# SHAPE, not of this logic: the moment any gate step drops `continue-on-error`,
# or a new breaker job adopts a different shape, this becomes live and is the
# strongest of the three proofs. Arm 25b is the CONTROL that keeps the claim
# honest — it feeds a job whose API DOES report a gate step `failure` and asserts
# this fires, so "unreachable" rests on a positive case rather than on an absence
# nobody probed.
#
# THE EMPTY-`gate_names` FALLBACK IS REMOVED, AND IT WAS DEAD CODE RATHER THAN A
# LIVE BUG — a correction to this row's own first claim. It read
# `... if gate_names else bool(api_failed)`, widening to EVERY step main ran. That
# would be wrong if reached: Decide is the only non-continue-on-error step, so on
# any red main it is in `api_failed`, and the fallback would have read TRUE —
# asserting "this job's conclusions are not masked" ON THE STRENGTH OF MAIN'S OWN
# DECIDE STEP HAVING FAILED. But it cannot be reached, and the chain is
# structural: `ours.txt` is built with `if sid in names`, so an empty STEP_NAMES
# yields no failed gate steps and the run exits at "no gate step failed — nothing
# to decide" hundreds of lines earlier. Contrapositive: a non-empty `ours`
# REQUIRES a non-empty `names`, and `set(names.values())` of a non-empty mapping
# is non-empty. An unparseable STEP_NAMES exits 2 earlier still. Arm 25a pins that
# early exit with a mutation on the guard that produces it.
#
# It is deleted anyway, because it was unreachable only by virtue of a guard three
# hundred lines away: a reader who changes that guard would silently re-arm a
# predicate that reads main's own failure as proof of someone else's health.
api_trusted = bool(api_failed & gate_names)
job_all_success = bool(legs) and all(c == "success" for c in job_concls)
job_cancelled = any(c in ("cancelled", None, "") for c in job_concls)

# ── (d) the CONTINUE-ON-ERROR MASKING DETECTOR ──────────────────────────────
# `job_all_success` was removed as a PASS proof (task-11e4855cc32c281c, PR
# #16908) because an all-green job cannot RULE OUT masking: a step whose
# `outcome` was `failure` still reports `conclusion: success`, and `outcome` is
# absent from the jobs API entirely. That removal was correct and it was blunt —
# it silenced the accusation in the common case too, where nothing is masked at
# all. This detector buys the common case back by answering the question
# `job_all_success` could not: IS anything masked in this job?
#
# The evidence is main's OWN job log, which this script has already fetched for
# the signature clause — no new API call. A step that printed `##[error]` under
# an API conclusion of `success` is masked BY DEFINITION.
#
# ATTRIBUTION IS DELIBERATELY NOT POSITIONAL. The raw job log carries no step
# names, so the tempting move is to count `##[group]Run` blocks and index into
# the API's ordered step list. That is a guess wearing a structure's clothes: one
# unlogged step and every later name is wrong, silently. Instead each log line's
# own timestamp is matched against the API's per-step [started_at, completed_at]
# window. The API stamps at SECOND precision while the log stamps at 100ns, so
# adjacent steps routinely share a boundary second and a line can land inside
# more than one window — that case is AMBIGUOUS and is reported as such. A
# masked job with an unattributable step is still a masked job; the verdict that
# matters is the job-level one, and the step name is a courtesy.
#
# MEASURED ON REAL DATA, 2026-09-08, main run 34187182735 job 101937772871
# ('Doc budgets + anchors', 39 steps, job conclusion `failure` while EVERY gate
# step reads `success` — the masking shape, live on main):
#   - its 2 `##[error]` lines attributed to 3 and 9 candidate steps, never to 1.
#     A job of many sub-second gates shares boundary seconds constantly, so on
#     real logs this detector resolves to AMBIG far more often than to a named
#     step. That is the honest answer and it costs nothing: AMBIG and MASKED
#     both refuse to trust the job, which is the verdict `job_trusted` needs.
#     THE STEP NAME IS A BONUS THAT USUALLY WILL NOT ARRIVE. Do not "fix" this
#     by narrowing to one owner — picking among equals is guessing.
#   - the positional alternative is REFUTED, not merely disliked: that job's log
#     holds 34 `##[group]Run` blocks against 37 executed steps. Indexing the
#     step list by log block would have mis-named every step after the third
#     divergence, silently and confidently.
#
# FOUR STATES, because "no masking found" and "could not look" are different
# claims and collapsing them is how a detector manufactures a confident wrong
# answer (this file's own M1-M4 failure mode):
#   NOLOG   the log was absent or empty — we could not look. NOT a clean bill.
#   NOERR   the log was read and contains no `##[error]` at all — positive
#           evidence of no masking, and the ONLY state that restores a pass.
#   MASKED  at least one `##[error]` under a step the API calls `success`.
#   AMBIG   errors present but not attributable to a step, or the log parsed
#           strangely. Treated exactly like MASKED: never a clean bill.
TS = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?Z?\s")

def _secs(t):
    try:
        return calendar.timegm(time.strptime(t[:19], "%Y-%m-%dT%H:%M:%S"))
    except Exception:
        return None

mask_state, masked_steps = "NOLOG", set()
err_times, log_lines_seen = [], 0
try:
    with open(log_path, errors="replace") as fh:
        for raw in fh:
            log_lines_seen += 1
            line = raw.rstrip("\r\n")
            if "##[error]" not in line:
                continue
            m = TS.match(line)
            err_times.append(_secs(m.group(1)) if m else None)
except Exception:
    err_times, log_lines_seen = [], 0

if log_lines_seen == 0:
    mask_state = "NOLOG"
elif not err_times:
    mask_state = "NOERR"
else:
    # windows: step name -> list of (start, end) across matrix legs
    windows = []
    for j in legs:
        for s in j.get("steps") or []:
            a, b = _secs(s.get("started_at") or ""), _secs(s.get("completed_at") or "")
            if a is None or b is None:
                continue
            windows.append((a, b, s.get("name"), s.get("conclusion")))
    if not windows:
        mask_state = "AMBIG"        # errors, but no windows to attribute them to
    else:
        mask_state = "NOERR"
        for t in err_times:
            if t is None:
                mask_state = "AMBIG"      # an ##[error] we could not even timestamp
                continue
            owners = [(n, c) for (a, b, n, c) in windows if a <= t <= b]
            if len(owners) == 1:
                n, c = owners[0]
                if c == "success":
                    masked_steps.add(n)
                    if mask_state != "AMBIG":
                        mask_state = "MASKED"
                # an ##[error] under a step the API ALREADY calls failure is not
                # masking — it is the API telling the truth. Not a clean bill
                # either, but it disconfirms nothing, so leave the state alone.
            else:
                # zero owners (an error outside every step window, e.g. a job
                # level annotation) or several (a shared boundary second).
                mask_state = "AMBIG"

# The proof `job_all_success` was NOT: an all-green job whose log affirmatively
# shows no masking. NOERR is doing the load-bearing work here — without it this
# is the same weak evidence #16908 removed, and re-adding it would reopen that
# defect rather than fix this one.
#
# WHAT THIS ACTUALLY BUYS, MEASURED 2026-09-08 over 34 breaker-bearing main jobs
# across 120 main runs (task-d0ce9aaf8040d687 asked for a number, not an
# impression):
#     carried an old pass proof already : 24 / 34   (log_parsed 24, api_trusted 0)
#     job_trusted true                  : 29 / 34
#     NEWLY accusable because of this   : 10 / 34
#     no proof at all, before or after  :  0 / 34
# `api_trusted` fired ZERO times in the sample: after #16908 the accusing path
# was resting almost entirely on main's own Decide line being readable.
#
# THE FIRST PASS OF THIS MEASUREMENT SAID 31 AND WAS WRONG BY 3x. It counted
# every all-green, clean-log job as newly accusable without checking whether the
# job ALREADY had a proof — and an all-green main job makes the breaker print
# "no gate step failed in '<job>'" into its own log, which sets `log_green` ->
# `log_parsed` -> already a pass. A denominator derived from the property being
# measured cannot detect that property's absence.
#
# AND THE "10 THAT REMAIN" WERE ALSO AN INSTRUMENT ERROR — RE-MEASURED
# 2026-09-24 (task-658971cd9db61621 c0). They were the security.yml matrix jobs
# (Sobelow, Dependency CVE audit), said not to round-trip under their
# matrix-suffixed names. They do round-trip: main's writer and this reader both
# take the name from JOB_NAME, which carries no tuple. The 2026-09-08 pass read
# the log with the jobs API's RENDERED name ("… (27.0, 1.18.1)"), which this
# script never does. Re-derived by running THIS classifier (fixture mode +
# MAIN_RED_BREAKER_REPORT_OUT) over 377 executed breaker jobs in 203 main push
# runs, 2026-09-10..09-24, all 10 breaker jobs:
#     api_trusted 0/377 · log_parsed 377/377 · job_trusted 252/377 · none 0/377
#     log_parsed the ONLY proof: 125/377 (every red main job, plus 24 green
#     CVE-audit jobs whose ##[error] the masking detector reads as AMBIG)
# Handing the reader the rendered name instead reproduces the old claim
# exactly: Sobelow + CVE audit drop to log_parsed 0/88, the rest unchanged.
# THE SINGLE-LEG DEPENDENCY IS REAL; ITS KNOWN CRACK WAS NOT. The DECIDE-LINE
# UNREADABLE line below exists because the leg can still break silently.
job_trusted = job_all_success and mask_state == "NOERR"

print("STATUS=%s" % status)
print("LEGS=%d" % len(legs))
print("JOBCONCL=%s" % ",".join(str(c) for c in job_concls))
print("LOGPARSED=%d" % int(log_parsed))
print("LOGGREEN=%d" % int(log_green))
print("LOGAMBIGUOUS=%d" % int(log_ambiguous))
print("LOGMARKED=%d" % int(log_marked))
# PARSED: a Decide line for this job was read. NOLOG: there was no log to read.
# UNREADABLE: a log WAS read and none of the three lines parsed — the silent
# global failure this state exists to make loud.
print("DECIDESTATE=%s" % ("PARSED" if log_parsed else ("NOLOG" if decide_lines_read == 0 else "UNREADABLE")))
print("DECIDESEEN=%s" % " | ".join(x.replace("\t", " ") for x in breaker_seen))
print("APITRUSTED=%d" % int(api_trusted))
print("MASKSTATE=%s" % mask_state)
print("MASKEDSTEPS=%s" % ";".join(sorted(masked_steps)))
print("JOBTRUSTED=%d" % int(job_trusted))
print("MAINFAILED=%s" % ";".join(sorted(api_failed | log_failed)))
# LOG_DERIVED: at least one of OUR steps matched only through main's log line.
print("LOGDERIVED=%d" % int(bool([s for s in ours if s in log_failed and s not in api_failed])))

for s in ours:
    if s in api_failed or s in log_failed:
        cls = "FAILED"
    else:
        st = (api_state.get(s) or (None, None))[1]
        if st in ("skipped", "cancelled"):
            cls = "NOTREACHED"            # M2: main never executed it
        elif s not in api_state and status == "OK":
            # present on our side, absent from main's step list entirely: main's
            # job died before the runner ever recorded it.
            cls = "NOTREACHED"
        elif job_cancelled:
            cls = "NOTREACHED"
        elif st == "success" and log_ambiguous and not api_trusted and not job_trusted:
            # M4: main's failed-step list came back ';'-joined and a name may
            # have been shredded by the split, so "absent from main's set" is
            # not trustworthy. Undetermined — never blame.
            cls = "UNKNOWN"
        elif st == "success" and (log_parsed or api_trusted or job_trusted):
            # `job_all_success` USED TO BE A THIRD PROOF HERE AND IT IS NOT ONE.
            # It is back as `job_trusted`, WHICH IS NOT THE SAME PREDICATE: it is
            # `job_all_success` AND the masking detector affirmatively finding no
            # `##[error]` anywhere in main's log (MASKSTATE=NOERR). The bare form
            # asserted a pass from the ABSENCE of disconfirming evidence; this one
            # asserts it from PRESENT evidence that nothing was masked. NOLOG and
            # AMBIG both refuse it — "I could not look" is not "nothing there".
            # (task-11e4855cc32c281c, measured 2026-09-07 on PR #16791.) The
            # sibling proof `api_trusted` two blocks up carries the correct
            # reasoning in its own comment: "if the API marks a GATE step failed,
            # this job's step conclusions are NOT continue-on-error-masked, so
            # `success` means passed." `job_all_success` is the case where
            # NOTHING disconfirms masking — an all-green job is the weakest
            # possible evidence, not a third proof, because a job concludes
            # `success` while containing a step whose `outcome` was `failure`.
            #
            # WHAT IT COST: main's `Required-check spec gate` concluded success
            # with every step reading `conclusion: success`, while its own log
            # said `286 passed, 4 FAILED` — s1's `outcome: failure` is invisible
            # to the jobs API. This clause therefore emitted "Main RAN that step
            # and it PASSED, so the red is this PR's own" against the one PR that
            # was FIXING the swallow. A breaker that accuses the repair is worse
            # than one that stays quiet.
            #
            # An all-green-job-only case now falls through to UNKNOWN, whose
            # message already names this exact hazard. THE TWO ERRORS ARE NOT
            # SYMMETRIC: a false accusation sends a lane hunting a red it did not
            # cause; a missed accusation leaves it undetermined, where it looks.
            cls = "PASSED"                 # the ONLY accusing evidence
        else:
            cls = "UNKNOWN"
    print("STEP\t%s\t%s" % (cls, s))
PY
if [ ! -s "$TMPD/report.txt" ]; then
  undetermined "Main's jobs listing could not be classified at all (the classifier produced no output)."
fi
# Read-only diagnostic seam. The verdict lines below are ordered — a step main's
# own Decide line already names as failed is settled BEFORE the masking clause
# is ever consulted — so on a real run the detector's verdict is usually not
# visible in the output at all. This makes it inspectable without a second copy
# of the classifier, which would be an instrument that agrees with itself.
[ -n "${MAIN_RED_BREAKER_REPORT_OUT:-}" ] && cp -- "$TMPD/report.txt" "$MAIN_RED_BREAKER_REPORT_OUT" 2>/dev/null

get() { sed -n "s/^$1=//p" "$TMPD/report.txt" | head -1; }
STATUS="$(get STATUS)"; LEGS="$(get LEGS)"; LOG_DERIVED="$(get LOGDERIVED)"
# How many of main's jobs carried this name. >1 means matrix legs were unioned —
# printed because "main fails it" reading across legs is a different claim from
# one job failing, and a reader should not have to guess which they were told.
[ "${LEGS:-0}" -gt 1 ] 2>/dev/null && MAIN_RUN_DESC="${MAIN_RUN_DESC} (${LEGS} matrix legs of this job were unioned.)"
MAINS_1L="$(get MAINFAILED)"
# The masking detector's verdict, stated in words rather than left implicit. A
# reader who is told "UNDETERMINED" deserves to know WHICH of the two very
# different reasons applies: main's log showed a masked failure, or the log
# could not be read at all. Silence that does not say why is the thing this
# script exists to stop.
MASKSTATE="$(get MASKSTATE)"; MASKEDSTEPS="$(get MASKEDSTEPS)"
case "$MASKSTATE" in
  MASKED) MASK_1L=" MASKING DETECTED in main's job: main's log prints '##[error]' under step(s) the jobs API calls 'success'${MASKEDSTEPS:+ — ${MASKEDSTEPS}}, so main's step conclusions are not trustworthy here and an all-green job proves nothing." ;;
  AMBIG)  MASK_1L=" Main's log holds '##[error]' that could not be attributed to a single step (adjacent steps share a boundary second, or the error sits outside every step window), so masking can be neither confirmed nor ruled out." ;;
  NOLOG)  MASK_1L=" Main's job log was empty or could not be fetched, so masking could not be checked at all — that is not a clean bill of health." ;;
  NOERR)  MASK_1L=" Main's log contains no '##[error]' anywhere, so nothing in that job is continue-on-error masked." ;;
  *)      MASK_1L="" ;;
esac
cls_of() { awk -F'\t' -v c="$1" '$1=="STEP" && $2==c {print $3}' "$TMPD/report.txt"; }
NOTREACHED="$(cls_of NOTREACHED)"; PASSED="$(cls_of PASSED)"; UNKNOWN="$(cls_of UNKNOWN)"; FAILEDONMAIN="$(cls_of FAILED)"

# ── DECIDE-LINE LIVENESS (task-658971cd9db61621 c1/c4) ──────────────────────
# The accusing path rests on main's own Decide line round-tripping: api_trusted
# is unreachable by construction (every gate step is continue-on-error, see its
# comment) and job_trusted needs an all-green, error-free main job. If that line
# stops parsing — its wording changes, a workflow stops emitting it, JOB_NAME
# drifts between main and the PR — log_parsed goes false for EVERY breaker job
# at once and nothing reds: every red simply reads OWNERSHIP-UNDETERMINED. That
# is a guard failing by going quiet. So when main's log WAS read and no Decide
# line for this job parsed, say so on its own line and its own annotation,
# distinct from the UNDETERMINED verdict that may follow. It is a SIGNAL, not a
# verdict: nothing below changes because of it, and it can never make the
# breaker more accusing (it only ever fires when a pass proof is MISSING).
# The harness pins it both ways (arms 27a-27h, and the writer->reader round trip
# that reds when either side's wording moves).
DECIDESTATE="$(get DECIDESTATE)"
if [ "$DECIDESTATE" = "UNREADABLE" ]; then
  DECIDESEEN="$(get DECIDESEEN)"
  if [ -n "$DECIDESEEN" ]; then
    _dl_why="main's log DOES carry main-red-breaker line(s), so its Decide step ran and wrote something this reader cannot parse for this job — the marker FORMAT or the JOB_NAME has drifted between writer and reader, which silences the accusing path for every breaker job at once. First line(s) seen: ${DECIDESEEN}"
  else
    _dl_why="main's log carries NO main-red-breaker line at all, so main's Decide step did not run or printed nothing (job cancelled or timed out before it, or the step was removed or renamed)."
  fi
  say "DECIDE-LINE UNREADABLE — main's job log for '${JOB_NAME}' was READ but none of the lines main's Decide step writes for this job parsed. Looked for: \"main-red-breaker: MAIN-FAILED-STEP in '${JOB_NAME}': <step>\", \"main-red-breaker: FAIL — '${JOB_NAME}' failed on: …\", \"main-red-breaker: no gate step failed in '${JOB_NAME}'\". ${_dl_why} Without it the breaker cannot use main's own verdict as a pass proof, so it will accuse only on other evidence. ${MAIN_RUN_DESC}" >&2
  echo "::warning title=Main-red breaker: Decide line unreadable::main's log for '${JOB_NAME}' was read but its Decide line did not parse (looked for MAIN-FAILED-STEP / FAIL / no gate step failed in '${JOB_NAME}'). ${_dl_why}"
fi

# M3: four states that used to share one confident "GREEN or absent" sentence.
if [ "$STATUS" = "NOJSON" ]; then
  undetermined "Main's jobs listing for that run did not parse as JSON — the API returned an error body or nothing at all, which is not the same thing as main being green."
fi
if [ "$STATUS" = "NOJOB" ]; then
  undetermined "Main's run has NO job named '${JOB_NAME}' (nor any matrix leg '${JOB_NAME} (…)'). Either the job did not run on main, or its display name has drifted from the JOB_NAME this Decide step was given — a name mismatch is indistinguishable from a green job and must not be reported as one."
fi
# ── M8: THE DIFF GATE — STALE-BASE MAY FORGIVE ONLY WHAT THE DIFF CANNOT REACH ─
# (task-3b7597670556d493). M7's STALE-BASE verdict exits 0 on one fact: main
# passed the step on a commit NEWER than this PR's base. It never asked whether
# the PR changed what failed. MEASURED 2026-12-02: PR #33814 head 710d02e,
# doc-gates job 143283164229 ('Doc budgets + anchors') went GREEN while three
# tests the PR had just added to design/theme-emit.test.mjs failed inside
# 'Design-token drift gate' — main "passed" that step because those tests
# existed only in the PR. The PR's own diff was the failure, and the breaker
# called it a stale base.
#
# THE RULE, and it is deliberately the simplest one that fails closed. Each
# failed step's READ SET is taken from the step itself in the workflow file:
# every repo path its run/env/with/working-directory text names that exists in
# the checkout (the breaker's own capture wrapper excepted — it is plumbing,
# not what the gate reads). A path inside a PACKAGE (the nearest directory
# below the repo root carrying package.json, mix.exs, go.mod, pyproject.toml
# or Cargo.toml) reads that package. A path in no package — a script such as
# scripts/check-*.sh or a loose design/*.mjs — is a PROGRAM whose inputs this
# file cannot know: it may read docs, api/, anything. Then, in order:
#   TOUCHES-STEP-PATHS     a changed file is a path a failed step NAMES (or sits
#                          under a directory it names), or sits INSIDE a
#                          package it reads -> UNDETERMINED, exit 1.
#   DIFF-MAY-REACH         a changed file is ALWAYS-counted (any lockfile, test
#                          or tool config, Dockerfile/compose/Makefile, anything
#                          under .github/actions/, the step's workflow, the
#                          breaker's own files — so it never forgives its own
#                          PR), a manifest above a read package, or under the
#                          top-level directory of a program outside any
#                          package -> UNDETERMINED, exit 1.
#   STEP-READS-WHOLE-REPO  some failed step runs a program outside any package
#                          -> UNDETERMINED, exit 1: nothing shows the diff
#                          misses what it reads.
#   STEP-PATHS-UNREADABLE / DIFF-UNREADABLE -> UNDETERMINED, exit 1.
#   UNRELATED              -> STALE-BASE stands, exit 0.
# Every rule but UNRELATED is UNDETERMINED, never an accusation: on a BEHIND
# tree main passed newer code, so even a diff that lands on the step cannot
# rule out "main fixed it later" (M7's different-code problem). The red stays
# (exit 1), the remedy is printed, and nobody is told it is theirs.
# It gates EVERY failed gate step of the job, not only the PASSED ones,
# because STALE-BASE's exit 0 waves the whole job through. The consequence is
# stated, not hidden: STALE-BASE now forgives only steps that run code inside a
# package the diff does not touch. A repo-wide gate script on a stale base
# reads UNDETERMINED — the remedy (gh pr update-branch) is the same.
#
# HARNESS HOOKS: MAIN_RED_BREAKER_PR_FILES_FIXTURE=<file> (changed paths, one
# per line) replaces the API read; MAIN_RED_BREAKER_WORKSPACE and
# MAIN_RED_BREAKER_WORKFLOW_PATH replace the checkout and the workflow file.
DG_RULE=""; DG_DETAIL=""
diff_gate() {
  local ws wf files="$TMPD/pr-files.txt" n_expect="" n_got pg ev pr_num="" ev_head="" api_head out
  ws="${MAIN_RED_BREAKER_WORKSPACE:-${GITHUB_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}}"
  wf="${MAIN_RED_BREAKER_WORKFLOW_PATH:-$ws/.github/workflows/${WORKFLOW_FILE}}"
  : > "$files"
  if [ -n "${MAIN_RED_BREAKER_PR_FILES_FIXTURE:-}" ]; then
    sed '/^[[:space:]]*$/d' "$MAIN_RED_BREAKER_PR_FILES_FIXTURE" > "$files" 2>/dev/null || : > "$files"
  else
    # The PR number, the head this run tested and its changed-file count come
    # from the event payload; the file list from the pulls API, every page,
    # renames on both names — and only if the API's head is the tested head
    # (a re-push or a re-run of an old job would otherwise read another diff).
    ev="$(python3 -c 'import json,sys
try:
    p = json.load(open(sys.argv[1])).get("pull_request") or {}
    print("%s %s %s" % (p.get("number") or "-", (p.get("head") or {}).get("sha") or "-", p.get("changed_files") if p.get("changed_files") is not None else "-"))
except Exception:
    print("- - -")' "${GITHUB_EVENT_PATH:-/nonexistent}" 2>/dev/null)"
    read -r pr_num ev_head n_expect <<< "$ev"
    [ "$pr_num" = "-" ] && pr_num=""; [ "$ev_head" = "-" ] && ev_head=""; [ "$n_expect" = "-" ] && n_expect=""
    local gh_api="https://api.github.com/repos/${GITHUB_REPOSITORY:-}"
    local -a gh_hdr=(-H "Authorization: Bearer ${GITHUB_TOKEN:-}" -H "Accept: application/vnd.github+json")
    if [ -n "$pr_num" ] && [ -n "$ev_head" ]; then
      api_head="$(curl -sS --max-time 20 "${gh_hdr[@]}" "${gh_api}/pulls/${pr_num}" -o "$TMPD/pr.json" 2>/dev/null \
        && python3 -c 'import json,sys
try:
    print((json.load(open(sys.argv[1])).get("head") or {}).get("sha") or "")
except Exception:
    print("")' "$TMPD/pr.json" 2>/dev/null)"
      if [ "$api_head" != "$ev_head" ]; then
        DG_RULE="DIFF-UNREADABLE"; DG_DETAIL="the PR's head is now ${api_head:-unreadable}, not the ${ev_head} this run tested, so the pulls API's file list is not this run's diff."
        return
      fi
      for pg in $(seq 1 30); do
        curl -sS --max-time 20 "${gh_hdr[@]}" "${gh_api}/pulls/${pr_num}/files?per_page=100&page=${pg}" -o "$TMPD/pr-files-${pg}.json" 2>/dev/null || { : > "$files"; break; }
        n_got="$(python3 - "$TMPD/pr-files-${pg}.json" "$files" <<'PY' 2>/dev/null || echo ERR
import json, sys
d = json.load(open(sys.argv[1]))
if not isinstance(d, list):
    raise SystemExit(1)
with open(sys.argv[2], "a") as out:
    for f in d:
        for k in ("filename", "previous_filename"):
            if f.get(k):
                out.write(f[k] + "\n")
print(len(d))
PY
)"
        case "$n_got" in ''|ERR) : > "$files"; break ;; esac
        [ "$n_got" -lt 100 ] && break
      done
      # A push that landed while the pages were read would pair a newer diff
      # with this run: read the head once more and refuse on any move.
      if [ -s "$files" ]; then
        api_head="$(curl -sS --max-time 20 "${gh_hdr[@]}" "${gh_api}/pulls/${pr_num}" -o "$TMPD/pr2.json" 2>/dev/null \
          && python3 -c 'import json,sys
try:
    print((json.load(open(sys.argv[1])).get("head") or {}).get("sha") or "")
except Exception:
    print("")' "$TMPD/pr2.json" 2>/dev/null)"
        if [ "$api_head" != "$ev_head" ]; then
          DG_RULE="DIFF-UNREADABLE"; DG_DETAIL="the PR's head moved to ${api_head:-unreadable} while its file list was being read, so that list is not this run's diff."
          return
        fi
      fi
    fi
  fi
  if [ ! -s "$files" ]; then
    DG_RULE="DIFF-UNREADABLE"; DG_DETAIL="the PR's changed-file list could not be read (no PR number or head in the event, an API error, or an empty list), so nothing proves the diff misses what failed."
    return
  fi
  if [ -z "${MAIN_RED_BREAKER_PR_FILES_FIXTURE:-}" ] && [ -n "$n_expect" ]; then
    # Renames add a second (old) name, so count API entries, not lines; the
    # read may never fall short of the event's count — that is a partial diff.
    n_got="$(python3 - "$TMPD" <<'PY' 2>/dev/null
import glob, json, os, sys
print(sum(len(json.load(open(p))) for p in glob.glob(os.path.join(sys.argv[1], "pr-files-*.json"))))
PY
)"
    if [ "${n_got:-0}" -lt "$n_expect" ] 2>/dev/null; then
      DG_RULE="DIFF-UNREADABLE"; DG_DETAIL="the pulls API returned ${n_got:-0} of the PR's ${n_expect} changed files, so the diff read is partial."
      return
    fi
  fi
  out="$(python3 - "$wf" "$ws" "$TMPD/ours.txt" "$files" ".github/workflows/${WORKFLOW_FILE}" <<'PY' 2>&1
import os, re, sys
wf, ws, ours_path, files_path, wf_rel = sys.argv[1:6]
ours = [l.rstrip("\n") for l in open(ours_path) if l.strip()]
changed = sorted({l.strip() for l in open(files_path) if l.strip()})
try:
    import yaml
    doc = yaml.safe_load(open(wf))
    jobs = doc.get("jobs") or {}
except Exception as e:
    print("STEP-PATHS-UNREADABLE\tthe workflow file %s did not load (%s), so what the failed step(s) read is unknown." % (wf, type(e).__name__)); raise SystemExit
MANIFESTS = ("package.json", "mix.exs", "go.mod", "pyproject.toml", "Cargo.toml")
CAPTURE = "scripts/breaker-capture.sh"   # the breaker wrapper itself, not a read
TOK = re.compile(r"[A-Za-z0-9_.@+*-]+(?:/[A-Za-z0-9_.@+*-]+)+|\b[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(?:sh|py|mjs|cjs|js|ts|tsx|exs|ex|go|json|ya?ml|toml)\b")
def strings(v):
    if isinstance(v, str): yield v
    elif isinstance(v, dict):
        for x in v.values(): yield from strings(x)
    elif isinstance(v, list):
        for x in v: yield from strings(x)
def clean(t):
    for pre in ("GITHUB_WORKSPACE/", "./"):
        while t.startswith(pre): t = t[len(pre):]
    segs = []
    for s in t.split("/"):
        if "*" in s or s in ("", ".", ".."): break
        segs.append(s)
    return "/".join(segs)
def package(p):
    d = p if os.path.isdir(os.path.join(ws, p)) else os.path.dirname(p)
    while d:
        if any(os.path.isfile(os.path.join(ws, d, m)) for m in MANIFESTS):
            return d
        d = os.path.dirname(d)
    return None
info = {}   # name -> (packages, top-level dirs of package-less programs)
named = {}  # name -> the repo paths the step names outright
for name in ours:
    hits = []
    for job in jobs.values():
        if not isinstance(job, dict): continue
        dwd = ((job.get("defaults") or {}).get("run") or {}).get("working-directory")
        for st in job.get("steps") or []:
            if isinstance(st, dict) and st.get("name") == name:
                hits.append((st, st.get("working-directory") or dwd))
    if not hits:
        print("STEP-PATHS-UNREADABLE\tno step named '%s' was found in %s, so what it reads is unknown." % (name, wf_rel)); raise SystemExit
    pkgs, tops, nm = set(), set(), set()
    for st, wd in hits:
        # Full-line shell comments are prose ABOUT the step, not what it runs.
        text = ["\n".join(l for l in s.split("\n") if not l.lstrip().startswith("#"))
                for k, v in st.items() if k not in ("name", "id", "if", "continue-on-error", "uses", "timeout-minutes", "shell") for s in strings(v)]
        wdc = clean(wd) if isinstance(wd, str) else ""
        cands = {wdc} if wdc else set()
        for s in text:
            for m in TOK.finditer(s):
                t = clean(m.group(0))
                if not t: continue
                cands.add(t)
                if wdc: cands.add(wdc + "/" + t)
        for c in cands:
            if c == CAPTURE or c.startswith("/") or not os.path.exists(os.path.join(ws, c)):
                continue
            nm.add(c)
            pk = package(c)
            if pk: pkgs.add(pk)
            else: tops.add(c.split("/")[0])
    if not pkgs and not tops:
        print("STEP-PATHS-UNREADABLE\tstep '%s' names no repo path that exists in the checkout, so what it reads is unknown." % name); raise SystemExit
    info[name] = (sorted(pkgs), sorted(tops))
    named[name] = sorted(nm)
ALWAYS_BASE = re.compile(r"^(package-lock\.json|npm-shrinkwrap\.json|pnpm-lock\.yaml|pnpm-workspace\.yaml|yarn\.lock|bun\.lockb?|mix\.lock|go\.sum|go\.work(\.sum)?|Cargo\.lock|poetry\.lock|uv\.lock|Pipfile\.lock|\.tool-versions|\.nvmrc|\.node-version|tsconfig(\..*)?\.json|(vitest|jest|playwright|karma|cypress|vite|babel)\.config\..*|\.mocharc.*|\.babelrc.*|\.npmrc|eslint\.config\..*|\.eslintrc.*|\.prettierrc.*|prettier\.config\..*|biome\.jsonc?|pytest\.ini|conftest\.py|test_helper\.exs|\.formatter\.exs|\.credo\.exs|Dockerfile(\.(?!md$)[A-Za-z0-9_-]+)?|[A-Za-z0-9_-]+\.Dockerfile|(docker-)?compose(\.[A-Za-z0-9_.-]+)?\.ya?ml|Makefile)$")
ALWAYS_PATH = {wf_rel, "scripts/main-red-breaker.sh", "scripts/main-red-breaker.test.sh", "scripts/main-red-breaker.runner-local.json", CAPTURE}
def under(f, d): return f == d or f.startswith(d.rstrip("/") + "/")
def above_manifest(f, pkg):
    d = os.path.dirname(pkg)
    while True:
        if f in [os.path.join(d, m) if d else m for m in MANIFESTS]: return True
        if not d: return False
        d = os.path.dirname(d)
# STRONG evidence: a changed file the step NAMES outright (or sits under a
# directory it names), or one inside a PACKAGE it reads. WEAK evidence (an always-counted file, a manifest above
# the package, or a hit in the top-level directory of a program outside any
# package — a whole-repo reader, which says no more than a docs hit) only
# means the diff MAY reach the step: never forgiven, never blamed.
strong, why, weak = set(), [], []
for f in changed:
    if f in ALWAYS_PATH or f.startswith(".github/actions/") or ALWAYS_BASE.match(os.path.basename(f)):
        weak.append("%s (always counts: a lockfile, test/tool config, build file, the workflow or the breaker itself)" % f); continue
    for name, (pkgs, tops) in info.items():
        hit = next((c for c in named[name] if under(f, c)), None)
        if hit:
            strong.add(name); why.append("%s (the step names %s outright: '%s')" % (f, hit, name)); continue
        hit = next((d for d in pkgs if under(f, d)), None)
        if hit:
            strong.add(name); why.append("%s (inside package %s/, read by '%s')" % (f, hit, name)); continue
        hit = next((pk for pk in pkgs if above_manifest(f, pk)), None)
        if hit:
            weak.append("%s (a manifest above %s/, read by '%s')" % (f, hit, name)); continue
        hit = next((d for d in tops if under(f, d)), None)
        if hit:
            weak.append("%s (under %s/, where '%s' runs a program outside any package)" % (f, hit, name))
reads = "; ".join("'%s' reads %s" % (n, ", ".join([p + "/ (package)" for p in pk] + [t + "/ (program outside any package)" for t in tp])) for n, (pk, tp) in info.items())
def cut(xs): return "; ".join(xs[:8]) + (" …" if len(xs) > 8 else "")
if strong:
    print("TOUCHES-STEP-PATHS\t%d of the %d changed file(s) sit inside a package the failed step(s) read: %s.%s (%s.)" % (len(why), len(changed), cut(why), (" Also: " + cut(weak) + ".") if weak else "", reads))
elif weak:
    print("DIFF-MAY-REACH\tno changed file sits inside a package the failed step(s) read, but %d may still reach them: %s. (%s.)" % (len(weak), cut(weak), reads))
elif any(tp for _, tp in info.values()):
    print("STEP-READS-WHOLE-REPO\tno changed file sits under a named read path, but a failed step runs a program outside any package, whose inputs cannot be read from the workflow — it may read any file this PR changed. (%s.)" % reads)
else:
    print("UNRELATED\tnone of the %d changed file(s) sits under what the failed step(s) read (%s), and none is a lockfile, test/tool config, build file, the workflow or the breaker." % (len(changed), reads))
PY
)"
  DG_RULE="$(printf '%s\n' "$out" | head -1 | cut -f1)"
  DG_DETAIL="$(printf '%s\n' "$out" | head -1 | cut -f2-)"
  case "$DG_RULE" in
    UNRELATED|TOUCHES-STEP-PATHS|DIFF-MAY-REACH|STEP-READS-WHOLE-REPO|STEP-PATHS-UNREADABLE) ;;
    *) DG_RULE="STEP-PATHS-UNREADABLE"; DG_DETAIL="the step-path reader failed: $(printf '%s' "$out" | tail -1 | cut -c1-200)" ;;
  esac
}
# PROVABLY PASSED OUTRANKS UNDETERMINED, and the order is load-bearing. If we
# failed A and B, main provably ran and passed A, and main never reached B, then
# the A-red IS the author's and hiding it behind "undetermined" would be this
# same defect wearing the opposite mask — a breaker that never accuses is as
# useless as one that always does. So a PASSED step is reported, and the steps
# that could not be settled are named in the SAME line rather than dropped.
# ── M7 GATES THE ACCUSING PATH, AND ONLY THE ACCUSING PATH ──────────────────
# These sit AFTER the RUNNER-LOCAL verdict (which is about the host, not either
# tree) and BEFORE the PASSED path, because PASSED is the only verdict that
# claims "this red is yours" and therefore the only one a tree mismatch can
# falsify. INHERITED is untouched: main failing the same step is evidence
# regardless of which tree it failed on, and gating it would let a tree mismatch
# manufacture an accusation out of an inheritance — the opposite defect.
if [ -n "$PASSED" ]; then
  case "$TREE_REL" in
    ahead|diverged)
      undetermined "Main's compared run does NOT contain this PR's base, so it is not evidence about this tree: main run ${MAIN_RUN_ID} tested head ${MAIN_RUN_SHA:-?}, this PR's base is ${PR_BASE_SHA:-?}, and comparing them reports '${TREE_REL}' — the base carries commit(s) that run never executed. 'Main runs and passes this step' is therefore a statement about DIFFERENT CODE. Step(s) held back from attribution: $(printf '%s' "$PASSED" | tr '\n' ';'). Measured 2026-09-08: 7 of 19 accusations were made across this boundary."
      ;;
    behind)
      # STALE-BASE. Main's run tested NEWER code and passed; the PR's base
      # predates that. The red is neither main's (main is green there now) nor
      # reachable by the PR's diff — but that last clause is a CLAIM, and M8's
      # diff gate is what checks it before anything is waved through.
      diff_gate
      case "$DG_RULE" in
        UNRELATED) ;;
        *)
          # NOT forgiven, and NOT blamed either. Even when the diff lands right
          # on what the step reads, main's newer tree may pass BECAUSE of a fix
          # the base predates — the same DIFFERENT-CODE problem M7 refuses for
          # ahead/diverged. The exit code is 1 either way; only the label is at
          # stake, and a confident mislabel is the one error this file exists
          # to avoid. On a current base the comparison is like-for-like.
          undetermined "Main's newer tree passes the failed step(s), so this could be a stale base — but the DIFF GATE could not show this PR's diff misses what failed (rule ${DG_RULE}: ${DG_DETAIL}), so it is NOT forgiven. Nor is it blamed on the PR: main's run tested newer code, which may be why it passes. REMEDY: gh pr update-branch, then re-run — on a current base the breaker compares like for like."
          ;;
      esac
      if [ "$DG_RULE" = UNRELATED ]; then
      say "DIFF GATE — rule UNRELATED: ${DG_DETAIL}"
      say "STALE-BASE — '${JOB_NAME}' failed on step(s) main's newer tree passes: $(printf '%s' "$PASSED" | tr '\n' ';'). Main's compared run ${MAIN_RUN_ID} tested head ${MAIN_RUN_SHA:-?}, which is AHEAD of this PR's base ${PR_BASE_SHA:-?} — so main may pass that step because of a fix your base predates, and your diff cannot reach it. REMEDY: gh pr update-branch, then re-run. This is not attributed to you and this job does not fail on it. ${MAIN_RUN_DESC}"
      echo "::warning title=Main-red breaker: stale base::'${JOB_NAME}' failed on step(s) main's NEWER tree passes. Your base (${PR_BASE_SHA:-?}) predates main's compared head (${MAIN_RUN_SHA:-?}). Remedy: gh pr update-branch."
      exit 0
      fi
      ;;
  esac
  UNSETTLED="$(printf '%s\n%s' "$NOTREACHED" "$UNKNOWN" | sed '/^$/d' | tr '\n' ';')"
  say "FAIL — '${JOB_NAME}' failed on a step main does not: $(printf '%s' "$PASSED" | tr '\n' ';'). Main RAN that step and it PASSED, so the red is this PR's own.${MAINS_1L:+ (Main is red on: ${MAINS_1L}; those are inherited, the rest is yours.)}${UNSETTLED:+ Ownership of these other failed step(s) is UNDETERMINED, not attributed to you: ${UNSETTLED}} ${MAIN_RUN_DESC}"
  echo "::error title=Main-red breaker: this PR's own red::'${JOB_NAME}' failed on a step main runs and passes: $(printf '%s' "$PASSED" | tr '\n' ';')."
  exit 1
fi
# M2: main never executed the step, so "not failing on main" is vacuously true.
if [ -n "$NOTREACHED" ]; then
  undetermined "Main's job did NOT REACH these step(s): $(printf '%s' "$NOTREACHED" | tr '\n' ';') — they are skipped/cancelled or absent from main's step list, because one red step skips every later step in the same job. Main not failing a step it never ran is not evidence that it passes."
fi
if [ -n "$UNKNOWN" ]; then
  undetermined "Main's state for these step(s) is UNKNOWN: $(printf '%s' "$UNKNOWN" | tr '\n' ';'). Main's jobs API reports them 'success', but every gate step runs with continue-on-error — which reports 'success' for a FAILED step — and main's own Decide line could not be read to settle it.${MASK_1L}"
fi
if [ -z "$FAILEDONMAIN" ]; then
  undetermined "No step could be classified against main at all."
fi

# ── the FAILURE SIGNATURE clause ────────────────────────────────────────────
# The step names agree. That is exactly where v1 stopped, and exactly where a
# fresh defect got in on 2026-09-03 (see the header). Now compare what the red
# actually SAID.
# sigfile() is defined near the top (the strict writer on main's push run needs it
# before this point); its normaliser and selection rules are documented there.

: > "$TMPD/our-sigs.txt"
[ -s "$OUR_LOG" ] && sigfile "$OUR_LOG" > "$TMPD/our-sigs.txt"

: > "$TMPD/main-sigs.txt"
[ -s "$MAIN_LOG" ] && sigfile "$MAIN_LOG" > "$TMPD/main-sigs.txt"

# ── SIGNATURE-STRICT, the READ side (gh-36530) ───────────────────────────────
# Per step: this PR's tagged capture block vs main's MAIN-STEP-SIG records for
# the SAME step name, both through the STRICT normaliser. Any step whose
# message cannot be read on either side refuses; any step whose lines are not
# all in main's refuses harder (the PR's own). Only all-MATCH falls through to
# the discrimination test below and then to INHERITED.
if [ "$SIG_STRICT" = 1 ]; then
  mkdir -p "$TMPD/strict/ours" "$TMPD/strict/main"
  stepsig split "$OUR_LOG" "$TMPD/names.json" "$TMPD/strict/ours" > "$TMPD/strict/ours.idx" 2>/dev/null || : > "$TMPD/strict/ours.idx"
  stepsig main "$MAIN_LOG" "$JOB_NAME" "$TMPD/strict/main" > "$TMPD/strict/main.idx" 2>/dev/null || : > "$TMPD/strict/main.idx"
  _T="$(printf '\t')"
  ST_UNREAD=""; ST_MISMATCH=""; ST_MATCH=0; _k=0
  : > "$TMPD/strict/report.txt"
  while IFS= read -r _s; do
    [ -n "$_s" ] || continue
    _k=$((_k + 1))
    _of=""; _mf=""; _mok=0
    while IFS="$_T" read -r _tag _n _p; do
      [ "$_tag" = STEPFILE ] && [ "$_n" = "$_s" ] && _of="$_p"
    done < "$TMPD/strict/ours.idx"
    while IFS="$_T" read -r _tag _n _p _c _l; do
      [ "$_tag" = MAINSTEP ] && [ "$_n" = "$_s" ] && { _mf="$_p"; _mok="$_c"; }
    done < "$TMPD/strict/main.idx"
    : > "$TMPD/strict/o$_k.sig"; : > "$TMPD/strict/m$_k.sig"
    [ -n "$_of" ] && sigfile "$_of" strict > "$TMPD/strict/o$_k.sig"
    [ -n "$_mf" ] && [ "$_mok" = 1 ] && sigfile "$_mf" strict > "$TMPD/strict/m$_k.sig"
    if [ -z "$_of" ]; then
      ST_UNREAD="${ST_UNREAD}'${_s}': this PR's capture holds no block tagged for this step (no capture, or one written before step tags); "
    elif [ ! -s "$TMPD/strict/o$_k.sig" ]; then
      ST_UNREAD="${ST_UNREAD}'${_s}': this PR's red for this step printed no error-shaped line, so it has no message to compare; "
    elif [ -z "$_mf" ]; then
      ST_UNREAD="${ST_UNREAD}'${_s}': main's run printed no per-step signature for this step (a main run from before per-step signatures, or its Decide step did not run); "
    elif [ "$_mok" != 1 ]; then
      ST_UNREAD="${ST_UNREAD}'${_s}': main's per-step signature for this step is incomplete (no END record, a short count, or over the line cap); "
    elif [ ! -s "$TMPD/strict/m$_k.sig" ]; then
      ST_UNREAD="${ST_UNREAD}'${_s}': main's red for this step printed no error-shaped line, so it has no message to compare; "
    else
      _new="$(LC_ALL=C comm -23 "$TMPD/strict/o$_k.sig" "$TMPD/strict/m$_k.sig")"
      if [ -n "$_new" ]; then
        ST_MISMATCH="${ST_MISMATCH}${_s};"
        { echo "  step '${_s}' — THIS PR's line(s) main's failure of the same step does not have:"
          printf '%s\n' "$_new" | sed 's/^/    /'
          echo "  MAIN's line(s) for that step (run ${MAIN_RUN_ID}):"
          sed 's/^/    /' "$TMPD/strict/m$_k.sig"; } >> "$TMPD/strict/report.txt"
      else
        ST_MATCH=$((ST_MATCH + 1))
      fi
    fi
  done <<< "$FAILEDONMAIN"
  if [ -n "$ST_MISMATCH" ]; then
    say "FAIL — '${JOB_NAME}' failed on the same step(s) main does (${OURS_1L}) but NOT with main's failure signature FOR THE SAME STEP (${ST_MISMATCH}), so the red is this PR's OWN. ${MAIN_RUN_DESC}" >&2
    cat "$TMPD/strict/report.txt" >&2
    echo "::error title=Main-red breaker: this PR's own red::'${JOB_NAME}' failed on main's step(s) but step(s) ${ST_MISMATCH} carry a DIFFERENT failure signature than main's for the same step."
    exit 1
  fi
  if [ -n "$ST_UNREAD" ] || [ "$ST_MATCH" -eq 0 ]; then
    undetermined "SIGNATURE-STRICT (${WORKFLOW_FILE} is a required check): main fails the same step(s), but the failure messages could not be compared, and a required red is never forgiven on step name alone. ${ST_UNREAD:-no step was compared at all.}"
  fi
  SIG_NOTE=" Signature matched PER STEP (strict): for each of the ${ST_MATCH} failed step(s), every normalised error line of this red also appears in main's failure of the SAME step."
fi

if [ "$SIG_STRICT" != 1 ] && { [ ! -s "$TMPD/our-sigs.txt" ] || [ ! -s "$TMPD/main-sigs.txt" ]; }; then
  if [ ! -s "$TMPD/our-sigs.txt" ]; then
    SIG_NOTE=" SIGNATURE-UNVERIFIED: no gate step wrote ${OUR_LOG}, so this red was matched on STEP NAME ALONE — a different defect inside the same red step is indistinguishable from here."
  else
    SIG_NOTE=" SIGNATURE-UNVERIFIED: main's job log was empty or unreadable, so this red was matched on STEP NAME ALONE."
  fi
  if [ "$LOG_DERIVED" = 1 ]; then
    undetermined "Main's run fails there too, but ONLY per its own Decide line — the jobs API reports every continue-on-error gate step as 'success', so the step names came from main's log. That match alone is not enough to wave a red through:${SIG_NOTE}"
  fi
else
  # LC_ALL=C: sigfile sorts in Python codepoint order, and `comm` compares under
  # LC_COLLATE. Under a UTF-8 locale the runner actually uses, a line opening
  # with a non-ASCII glyph — `  ✗ NOVEL …`, which is exactly how the doc-gates
  # citation guard reports a novel lineref — collates BEFORE an ASCII line that
  # codepoint order puts first, so comm reads both files as unsorted and reports
  # a difference that is not there. Byte order on both sides or not at all.
  NEW_SIG=""
  [ "$SIG_STRICT" = 1 ] || NEW_SIG="$(LC_ALL=C comm -23 "$TMPD/our-sigs.txt" "$TMPD/main-sigs.txt")"
  if [ -n "$NEW_SIG" ]; then
    say "FAIL — '${JOB_NAME}' failed on the same step(s) main does (${OURS_1L}) but NOT with the same failure signature, so the red is this PR's OWN. ${MAIN_RUN_DESC}" >&2
    say "  THIS PR's signature line(s) that main does not have:" >&2; printf '    %s\n' "$NEW_SIG" >&2
    say "  MAIN's signature line(s) (run ${MAIN_RUN_ID}):" >&2; sed 's/^/    /' "$TMPD/main-sigs.txt" >&2
    echo "::error title=Main-red breaker: this PR's own red::'${JOB_NAME}' failed on main's step(s) but with a DIFFERENT failure signature."
    exit 1
  fi
  [ "$SIG_STRICT" = 1 ] || SIG_NOTE=" Signature matched too: all $(wc -l < "$TMPD/our-sigs.txt" | tr -d ' ') normalised error line(s) of this red also appear in main's."

  # ── the DISCRIMINATION test (task-501a3f6f34d5aa20) ────────────────────────
  # A SUBSET TEST IS ONLY AS STRONG AS THE SET IT COMPARES. Everything above
  # compares the FINDING SET, not the step name — that has been true since
  # #15842. What it could not see is a step whose red SET IS A CONSTANT: for a
  # per-file or per-finding gate (a byte-budget cap, a census, a path-escape
  # ratchet) the red is one breach among many, and if the step prints the SAME
  # sentence for every breach then `comm -23` finds nothing our side has that
  # main's lacks NO MATTER WHAT WE BROKE. The subset test degrades, silently and
  # exactly, to the v1 step-name verdict this file's header exists to bury.
  #
  # THE REAL SPECIMEN (PR #17984, job 103556399633, 2026-09-12). `Doc byte
  # budgets` runs `check-doc-budgets.sh --selftest` before the gate itself under
  # `bash -e`, and arm (i) of that selftest RUNS THE FULL GATE AND EXPECTS IT TO
  # PASS. So the moment the tree is over cap the selftest reds, the step aborts,
  # and the per-file `FAIL: <doc> is <n>B, cap is <m>B` lines never reach the
  # log. The step's entire captured red is one line that names no document:
  #   check-doc-budgets --selftest: FAILED — the full gate did not pass with DOC_BUDGETS_SPAN_ONLY set
  # Main printed it. The PR printed it. The breaker said "Signature matched too:
  # all 13 normalised error line(s)" and reported neutral at exit 0 — for a
  # genuinely new breach (docs/setup/TASK-SYSTEM.md, 16450B -> 16532B against a
  # 16000B cap). That is the defect: not a step-name match, a VACUOUS set.
  #
  # HOW THE CLASS IS DERIVED, AND WHY IT IS NOT A LIST. There is no enumeration
  # of "per-file gates" here and there must not be: the class is open (39 capped
  # docs, a growing discovery census, several ratchets) and a two-item skip list
  # for an open class expires the day someone adds the third. The question is
  # answered from the OUTPUT SHAPE instead, per failing step:
  #
  #     a red that reports a FINDING names the finding.
  #
  # A locator is ONE shape that sentence takes, and for a long time it was the
  # only one this file could see — which made "does this red name a FILE?" stand
  # in for "does this red name its FINDINGS?". Those are different questions, and
  # for a whole class of gates the first is permanently NO however well the gate
  # reports: a gate whose findings are BARE IDENTIFIERS — block type names,
  # capability slugs, atoms, colour tokens — has no slash and no dot anywhere in
  # its red. Two REAL specimens on main (measured 2026-09-14, head d4177ca6b):
  #   scripts/pd-parity-completeness.sh  ->  FAIL: no golden fixture for in-scope type(s): delta num spark
  #   scripts/docs-anchors-check.sh      ->  FAIL: @canonical capability:field-encryption claimed by >1 impl (a copy-paste that kept the marker?)
  # Both name exactly what they found; both matched the locator test ZERO times,
  # so both routed to OWNERSHIP-UNDETERMINED under an ACTION line telling the
  # author to make the step print what it found — when the step already did.
  #
  # SO THE QUESTION IS ASKED ABOUT THE SLOT, NOT THE VOCABULARY. A red that
  # reports a finding puts the thing it found in a PAYLOAD SLOT — a position the
  # program FILLED. A constant sentence has no slot: it is byte-identical whether
  # one document is over its cap or twenty, which is precisely why subtracting it
  # from main's proves nothing. Three slot shapes are recognised, and each is
  # carried by a real specimen in scripts/main-red-breaker.test.sh:
  #   (1) LOCATOR   a path, or a bare filename with an extension.   (lineref-sweep)
  #   (2) WELD      `label:value` with NO space, the value lowercase and carrying
  #                 an internal separator — `capability:field-encryption`. A space
  #                 after the colon starts a SENTENCE, not a value, which is why
  #                 `--selftest: FAILED — the full gate did not pass …` has none.
  #   (3) ITEM-SET  a `: `-terminated tail that is two or more BARE item tokens
  #                 (lowercase, no punctuation) — AND corroborated by a SECOND
  #                 such tail elsewhere in the same block sharing a token with it
  #                 (`in-scope types: … delta … num … spark …` above
  #                 `type(s): delta num spark`). One list alone is not enough: on
  #                 shape alone `delta num spark` and `something went wrong` are
  #                 the same thing, and this file refuses rather than guesses, so
  #                 an uncorroborated list stays OPAQUE — the SAFE direction.
  #
  # WHY THAT IS A PREDICATE AND NOT AN ENUMERATION. It names no gate, no file and
  # no finding vocabulary; it asks of ANY line "is there a slot here a program
  # filled?". A gate added tomorrow is classified the first time it reds with no
  # edit here — which is the same property the locator arm always had, just no
  # longer restricted to findings that happen to be filenames.
  #
  # AND IT MUST NOT BE WIDENED UNTIL THE CONSTANT PASSES. Widening the locator
  # regex until pd-parity matched would also match the doc-budget sentence above,
  # and that sentence MUST keep reading OPAQUE — it is the specimen this whole
  # test was built for. Arms 26h/26i prove BOTH halves in ONE run against the
  # SAME classifier for exactly that reason.
  #
  # AND IT REFUSES RATHER THAN GUESSES. An opaque block does not become "the
  # author's" — we genuinely cannot tell, and this file's founding rule is that
  # "I cannot tell" is never folded into either answer. It routes to
  # OWNERSHIP-UNDETERMINED (exit 1, ::warning) under its own CANNOT READ
  # sentence, which is nothing like the neutral notice. The cost is bounded: the
  # doc-gates job is advisory and cannot block a merge, so refusing costs a
  # warning, while guessing cost two over-cap merges (#17878, #17984) nobody
  # could see.
  #
  # THE FENCES COME FROM scripts/breaker-capture.sh. A capture written by an
  # older copy has none; such a file is ONE block — the pre-fence behaviour —
  # and the sentence says which shape it read rather than pretending.
  BLOCK_AUDIT="$(python3 - "$OUR_LOG" 2>/dev/null <<'BLKPY'
import re, sys
BEGIN, END = "##[breaker-block]begin ", "##[breaker-block]end"
# The only property this test needs is "does any line fill a PAYLOAD SLOT with
# the thing it found". Digits are NOT a payload: the signature normaliser erases
# them (`<sha>`, `#`), so a line whose only variation is a number is already
# indistinguishable downstream and must not count as detail.
# (1) LOCATOR.
LOC = re.compile(r'[A-Za-z0-9_.~-]+/[A-Za-z0-9_./~-]+|\b[A-Za-z0-9_~-]+\.[A-Za-z][A-Za-z0-9]{0,6}\b')
# (2) WELD: label:value, no space, value lowercase WITH an internal separator.
#     The separator requirement is what keeps `MIX_ENV=test` and a bare English
#     `note:see` out; the no-space requirement is what keeps a sentence out.
WELD = re.compile(r'\b[A-Za-z][A-Za-z0-9_-]*:[a-z][a-z0-9]*(?:[-_.][a-z0-9]+)+\b')
# (3) ITEM-SET: a `: `-terminated tail of >=2 bare item tokens. Corroboration is
#     applied per BLOCK below, not per line.
ITEM = re.compile(r'^[a-z][a-z0-9]*(?:[-_.][a-z0-9]+)*$')
TAIL = re.compile(r':[ \t]+')
def item_sets(body):
    out = []
    for l in body:
        for m in TAIL.finditer(l):
            toks = l[m.end():].split()
            if len(toks) >= 2 and all(ITEM.match(t) for t in toks):
                out.append(set(toks))
    return out
def names_a_finding(body):
    for l in body:
        if LOC.search(l) or WELD.search(l):
            return True
    sets = item_sets(body)
    for i in range(len(sets)):
        for j in range(i + 1, len(sets)):
            if sets[i] & sets[j]:
                return True
    return False
try:
    raw = open(sys.argv[1], errors="replace").read().split("\n")
except Exception as e:
    print("READFAIL\t%s" % e); raise SystemExit
blocks, cur, label, fenced = [], [], "(unfenced capture - an older breaker-capture.sh wrote it)", False
for line in raw:
    if line.startswith(BEGIN):
        fenced = True
        if cur and any(l.strip() for l in cur): blocks.append((label, cur))
        label, cur = line[len(BEGIN):].strip() or "(step command unreadable)", []
    elif line.strip() == END:
        blocks.append((label, cur)); label, cur = "(output after a closing fence)", []
    elif line.startswith("##[breaker-step]"):
        continue    # the step tag written by breaker-capture.sh (gh-36530) is metadata, not red output
    else:
        cur.append(line)
if cur and any(l.strip() for l in cur): blocks.append((label, cur))
print("SHAPE\t%s\t%d" % ("fenced" if fenced else "unfenced", len(blocks)))
for label, body in blocks:
    if not any(l.strip() for l in body): continue
    if not names_a_finding(body):
        print("OPAQUE\t%s\t%s" % (label, " / ".join(l.strip() for l in body if l.strip())[:300]))
BLKPY
)"
  if [ -z "$BLOCK_AUDIT" ]; then
    undetermined "CANNOT READ the finding set: the per-step block audit of ${OUR_LOG} produced no output at all, so a 'signature matched' cannot be told apart from a signature that says nothing. No red is waved through on an instrument that did not run."
  fi
  AUDIT_SHAPE="$(printf '%s\n' "$BLOCK_AUDIT" | awk -F'\t' '$1 == "SHAPE" { print $2 ", " $3 " block(s)" }')"
  if printf '%s\n' "$BLOCK_AUDIT" | grep -q '^READFAIL'; then
    undetermined "CANNOT READ the finding set: the per-step block audit of ${OUR_LOG} failed ($(printf '%s\n' "$BLOCK_AUDIT" | awk -F'\t' '$1 == "READFAIL" { print $2 }')). No red is waved through on an instrument that could not read its input."
  fi
  OPAQUE_N="$(printf '%s\n' "$BLOCK_AUDIT" | grep -c '^OPAQUE' || :)"
  if [ "${OPAQUE_N:-0}" -gt 0 ]; then
    say "OPAQUE-RED — CANNOT READ the finding set of this red, so 'main fails it too' cannot be checked against WHAT main fails:" >&2
    # awk, not sed: BSD sed does not read `\t` in a pattern nor emit `\n` in a
    # replacement, so a sed version of this printed NOTHING on macOS while the
    # verdict above still reddened — a refusal that names no step is half a
    # refusal. (Caught by arm 26c, which asserts the step and its output appear.)
    printf '%s\n' "$BLOCK_AUDIT" | awk -F'\t' '$1 == "OPAQUE" { print "    step: " $2; print "      its entire captured red: " $3 }' >&2
    undetermined "CANNOT READ the finding set: ${OPAQUE_N} of the failing step(s) printed a red that NAMES NOTHING — no path, no file, no finding (capture shape: ${AUDIT_SHAPE:-unknown}). For a per-file or per-finding gate that sentence is a CONSTANT: byte-identical whether one document is over its cap or twenty, so matching it against main's proves only that both sides failed the same step — the v1 verdict this breaker replaced. The step(s) and their captured output are printed above. ACTION: READ THAT BLOCK FIRST — this verdict says the red carries no per-finding SUBJECT, and there are three different reasons for that, with three different fixes. (a) THE STEP ABORTED BEFORE REPORTING: a --selftest or pre-flight that runs the full gate first and dies under 'bash -e', which is exactly what the doc-budget gate does — its per-file 'FAIL: <doc> is <n>B' lines are never printed, so fix the abort, not the reporting. (b) THE RED IS A CONSTANT SENTENCE that says only that something failed — then, and only then, make the step print what it found. (c) THE STEP DID NAME WHAT IT FOUND and this refusal is still firing — then the defect is HERE, in this classifier, not in your step: it recognises a payload slot in three shapes (a path or dotted filename; a 'label:value' welded with no space; a ': '-terminated list of bare item tokens corroborated by a second such list in the same block), and a gate whose findings sit in none of them reads opaque however well it reports. Add your specimen and a new arm to scripts/main-red-breaker.test.sh and widen the slot test — never by relaxing it until the constant sentence in (b) passes too, which would delete this test. Or fix main's red so there is nothing to inherit."
  fi
  SIG_NOTE="${SIG_NOTE} Every failing step's red also NAMES what it found (capture shape: ${AUDIT_SHAPE:-unknown}), so the subset test compared findings and not merely the fact of failure."
fi

MSG="INHERITED-FROM-MAIN — '${JOB_NAME}' failed only on step(s) main's newest completed run (${MAIN_RUN_ID}) already fails: ${OURS_1L}.${SIG_NOTE} This is main's defect, not this PR's; the main watcher owns it. This job reports neutral (exit 0). ${MAIN_RUN_DESC}"
echo "::notice title=Inherited from main::${MSG}"
say "$MSG"
{ echo "### Inherited from main"; echo; echo "$MSG"; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit 0
