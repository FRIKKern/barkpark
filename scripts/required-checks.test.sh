#!/usr/bin/env bash
# required-checks.test.sh — the mutation proofs for the required-check toolchain.
#
# The rule of this epic is that a guard which cannot be shown to FAIL has not
# been shown to work. So nothing here asserts "the script ran". Every rejection
# is disarmed and the specimen watched turning ACCEPTED; every selection stage is
# removed and the name watched surviving; every verify clause is corrupted one
# field at a time.
#
#   scripts/required-checks.test.sh --hermetic  # no network, no credentials,
#                                               #   no writes — the BLOCKING run
#   scripts/required-checks.test.sh             # + §10/§11: READ-ONLY calls to
#                                               #   the GitHub API (needs a token
#                                               #   with admin on this repo)
#   scripts/required-checks.test.sh --live      # + a throwaway PROTECTED branch:
#                                               #   the contexts+checks 422, the
#                                               #   non-convergence red, and the
#                                               #   converged green, for real
#
# THE LAYOUT: THIS FILE IS THE ENTRY, THE CLAUSES LIVE IN ARMS
#
# Until 2026-12-19 every clause lived in this one file, 8,733 lines long. They
# now live in twenty-six ARM modules, scripts/required-checks-test-<arm>.sh
# (an arm too long for one file continues in <arm>-2, next in its chain), plus
# the shared helpers and fixtures in scripts/required-checks-test-lib.sh. This
# file keeps the flags, the preconditions, the EXIT trap, the ACK arrays (three
# readers parse ACK_EX out of THIS file: scripts/required-checks-ack-derive.sh,
# §14g, and js/packages/barkui/tests/growth.test.mjs), the lane runner and the
# tally. The modules sit flat in scripts/ on purpose: every dispatcher that
# decides whether this suite runs keys on `scripts/required-checks*`
# (required-checks-drift.yml `on.push.paths`, pr-meta.yml's RCD_TOUCHED
# predicate, scripts/required-checks-proof-dispatch.sh), and none of them
# reaches into a subdirectory. scripts/selftest-wiring-census.sh reads the
# modules as part of this file because of the next two lines, and only the
# modules RC_ARMS below names: a file that merely matches the naming is not
# part of the suite, so it is not credited with what it calls.
# selftest-wiring-census: sources scripts/required-checks-test-lib.sh
# selftest-wiring-census: sources scripts/required-checks-test-<RC_ARMS>.sh
#
#   RC_JOBS=4 (default)  up to four LANES run the arms at once, each lane in its
#                        own subshell with its own $TMP. Arms that share state
#                        run in one lane, in order (RC_CHAINS). Each arm's
#                        output is held and printed in suite order once the
#                        lanes finish; FAIL and BLOCKED lines still go to
#                        stderr. §26, §32 and the live stage run afterwards in
#                        this shell: §26 chains this shell's EXIT trap (its
#                        mutants live under $TMP with explicit --prose),
#                        §32 reads §26's fixtures, and live writes a branch.
#   RC_JOBS=1            every arm in this shell, one after another, printed as
#                        it runs, in the old single-file order.
#
# Each arm module is sourced with helpers, scripts/required-checks-test-lib.sh,
# ACK arrays and RC_SUITE=1 loaded, and carries a compact bash/POSIX/RC_SUITE
# exit-2 guard so direct invocation refuses cleanly. An arm that dies before its
# last line is a FAIL named after the arm, never a silent gap: its held output
# is printed, then `arm <name> did not reach its end`. The table before the
# tally line gives each arm's counts and seconds.
#
# THREE STAGES, AND THE DEFAULT IS NOT THE HERMETIC ONE (wave 10)
#
# The header of this file used to claim the bare run was "hermetic, no network,
# no writes". It was not, and had not been for some time: §10 makes one admin
# protection read and §11 makes three bare full-mode `verify` runs, each of which
# reads live branch protection. Measured with a `gh` shim on PATH that exits 1
# (note that `env -u GH_TOKEN -u GITHUB_TOKEN` does NOT deauthenticate gh — the
# credential lives in the keyring), the bare run is 72 passed / 3 FAILED with
# nothing wrong with the repo at all. So the claim is retired and replaced by a
# FLAG: `--hermetic` (or `RC_HERMETIC=1`) skips exactly §10 and §11's three
# API clauses and nothing else, and that is the run CI blocks on.
#
# The remaining stages are additive, never alternative: `--live` implies the API
# stage, and neither can be reached from `--hermetic`.
#
# --live mutates a throwaway branch in the repo (never main; it refuses) and
# cleans up after itself.
#
# THE EXIT-CODE TABLE — AND WHY 4 EXISTS
#
#   0   every assertion passed, and the tally line was reached
#   1   ASSERTION DRIFT: the suite read every input it needed and something it
#       asserts about the toolchain is no longer true. A verdict AGAINST the
#       repo — someone must fix the repo.
#   2   you invoked me wrong (unknown flag, contradictory flags, a non-bash or
#       POSIX-mode interpreter)
#   3   no git object database / no shared check-runs lib — a PRECONDITION of
#       the run is absent, refused before the first assertion
#   4   INPUT UNREADABLE / PRODUCER REFUSED: the suite could not obtain an input
#       it needed to make an assertion — the generator refused and wrote no
#       spec, a fixture could not be read. NOT a verdict about the repo's
#       required set; the suite never got far enough to have one. A caller
#       should HOLD, not report drift.
#   70  the run ended before its tally line while reporting success (a crash is
#       not a pass; see the EXIT trap below)
#
# 4 IS THE MACHINE HALF OF #14371. That fix made the generator's refusal
# READABLE ("the generator REFUSED (exit N), wrote no <file>, and said: …")
# after `Required-check spec gate` sat red for the 2026-08-24T21:59Z ->
# 2026-08-31 bracket and the whole fleet learned to ignore the red. The human
# half alone leaves a machine reading `exit 1` unable to tell "your PR drifted
# the spec" from "our generator is down", which is how a red gets ignored in
# the first place. 4 separates them.
#
# PRECEDENCE, AND IT IS DELIBERATE: 4 outranks 1. A run that could not read an
# input cannot be trusted to have completed the assertions that WOULD have
# found drift, so a run with both a blocked site and a failed one reports the
# blocked one — "I could not tell you" beats a partial verdict. The tally line
# still prints, and it prints the blocked count separately from the failed
# count so neither is hidden inside the other. No assertion drift ever maps to
# 4: only `blocked()` raises it, and only `fail_emit` routes to `blocked()`,
# and only when the producer's own refusal is on record in GEN_EMIT_ERR.
# Section 25 pins both directions.
#
# THE VERIFIER SPEAKS THE SAME DISTINCTION NOW, IN A DIFFERENT NUMBER, AND THE
# TRANSLATION HAPPENS HERE. scripts/required-checks-verify.sh exits 5 for
# BLOCKED — an input it could not read, a producer that refused. It is 5 and not
# 4 on purpose: 4 in THAT file is RE-RUN (every required context rendered, but
# one concluded `cancelled`), so a shared integer would carry two meanings across
# one call and a mapping written without noticing would silently convert one into
# the other. Both directions look plausible, which is what makes it dangerous.
#
#   verify 5 (BLOCKED)  -> this suite's `blocked()`  -> this suite exits 4 (HOLD)
#   verify 4 (RE-RUN)   -> NOT blocked; a verdict about a head, routed on its own
#   verify 1 (DRIFT)    -> this suite's `bad()`      -> this suite exits 1
#
# §11b exercises both of the first two against the real verifier. Before the
# verifier had a fifth code, §11's live half was `if bash "$VERIFY"` and called
# `bad` — a MEASURED BREACH — on any nonzero. On 2026-09-07 an E2BIG inside
# scripts/lib/check-runs.sh made the check-run feed unreadable, verify exited 1,
# and this line reported "full mode reds on the committed spec — hgw2-s7's slice
# gate cannot pass" for hours. A cannot-read was filed, triaged and prioritised
# as a live branch-protection defect.
#
# THE INTERPRETER GUARD, AND THE VACUOUS GREEN IT DELETES (wave 53)
#
# The shebang above only decides who runs this file when it is EXECUTED. An
# agent or a human who types `sh scripts/required-checks.test.sh` overrides it,
# and until wave 53 that invocation produced the exact defect this epic exists
# to delete — a green nothing earned, inside the epic's own instrument:
#
#   sh scripts/required-checks.test.sh >/tmp/out 2>&1; echo "exit=$?"  ->  exit=0
#   grep -c '^  ok' /tmp/out                                           ->  68
#
# 68 of 170 assertions, §18 never reached, and a SUCCESS exit code. bash reads a
# script incrementally, so it ran a third of the file before parsing the first
# `done < <(...)` process substitution, which bash in POSIX mode cannot parse;
# the syntax error killed the shell mid-run and the exit status of the last
# completed command — a passing assertion — was what the caller saw.
#
# CI WAS NEVER EXPOSED: both jobs that invoke this suite from
# .github/workflows/required-checks-drift.yml call it with `bash`. This was an agent- and human-facing trap, not a
# CI hole, and it is recorded here as one.
#
# So the file now refuses a non-bash or POSIX-mode interpreter BEFORE the first
# assertion, rather than trusting a shebang the caller may have bypassed. The
# guard below must stay POSIX-parseable and must stay FIRST — anything it is
# placed after is code a POSIX-mode shell has already run.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "required-checks.test.sh: needs bash (this suite uses process substitution); run: bash scripts/required-checks.test.sh${1:+ $1}" >&2
  exit 2
fi
case ":${SHELLOPTS:-}:" in
  *:posix:*)
    echo "required-checks.test.sh: bash is in POSIX mode (invoked as \`sh\`?), which cannot parse this suite's process substitution; run: bash scripts/required-checks.test.sh${1:+ $1}" >&2
    exit 2
    ;;
esac

set -euo pipefail


REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GEN="$REPO_ROOT/scripts/required-checks-generate.sh"
# shellcheck disable=SC2034  # APPLY and FLOOR are read by the arm modules
APPLY="$REPO_ROOT/scripts/required-checks-apply.sh"
VERIFY="$REPO_ROOT/scripts/required-checks-verify.sh"
# shellcheck disable=SC2034
FLOOR="$REPO_ROOT/scripts/required-checks-floor.sh"
SPEC="$REPO_ROOT/.github/required-checks.json"
# The suite's own files: this entry, the shared lib, and one module per arm.
RC_DIR="$REPO_ROOT/scripts"
RC_ENTRY="$RC_DIR/$(basename "$0")"

# ok / bad / section / die and the PASS and FAIL counters are the shared ones in
# scripts/lib/harness.sh; their output is this file's old output byte for byte
# ("  ok   …", "  FAIL …" on stderr, "── title ──"). A missing lib is a
# precondition, exit 3, like the check-runs reader below.
[ -f "$RC_DIR/lib/harness.sh" ] || {
  echo "required-checks.test.sh: no shared test harness at $RC_DIR/lib/harness.sh — ok/bad/section and the counters live there" >&2
  exit 3
}
# shellcheck source=lib/harness.sh
. "$RC_DIR/lib/harness.sh"
SELF="required-checks.test.sh"
HARNESS_DIE_RC=3

# THE MUTANTS RUN FROM A TEMP DIRECTORY, AND THE SHARED READER LIVES IN THE REPO.
# Both instruments now source scripts/lib/check-runs.sh instead of each keeping a
# private copy of the check-run pipeline (cch-adopt-check-runs-lib-in-required-checks),
# and both resolve it through $0-derived REPO_ROOT. Every `sed`-mutated copy in
# this suite is written to $TMP, whose REPO_ROOT is the temp directory's parent —
# so without this handle each mutant would die on a missing lib instead of on the
# clause it is meant to prove. It is the same accommodation the mutants already
# make with an explicit --workflows and --prose, and it points at the REAL lib,
# so nothing is stubbed. §4 re-runs the generator with it UNSET, which is
# what keeps the default resolution from rotting behind this export.
export BARKPARK_CHECK_RUNS_LIB="$REPO_ROOT/scripts/lib/check-runs.sh"
[ -f "$BARKPARK_CHECK_RUNS_LIB" ] \
  || die "no shared check-runs reader at $BARKPARK_CHECK_RUNS_LIB — both instruments source it, so every clause below would red on the lib rather than on itself"

LIVE=0
# `--hermetic` gates the API stage the way `--live` gates the branch stage: a
# named flag on a named function, never a line range. A line range rots the next
# time anyone adds a section above it, and the whole point of this file is that a
# guard which cannot be shown to fail has not been shown to work.
HERMETIC="${RC_HERMETIC:-0}"
while [ $# -gt 0 ]; do
  case "$1" in
    --live)     LIVE=1; shift ;;
    --hermetic) HERMETIC=1; shift ;;
    -h|--help)  awk 'NR==1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
done
if [ "$LIVE" -eq 1 ] && [ "$HERMETIC" -eq 1 ]; then
  echo "--hermetic and --live are contradictory: --live is the API stage plus a branch write" >&2
  exit 2
fi
# How many lanes run arms at once (see THE LAYOUT in the header). Bounded at
# four: each lane drives one generator or verifier process at a time, so four
# lanes keep a shared build host well under its load ceiling.
RC_JOBS="${RC_JOBS:-4}"
case "$RC_JOBS" in
  1|2|3|4) ;;
  *) echo "RC_JOBS must be 1, 2, 3 or 4 (got '$RC_JOBS'); 1 runs every arm in this shell, in order" >&2; exit 2 ;;
esac

#
# FOURTH SIGHTING of the same trap (charter D423, D547, and the third-sighting
# paragraph). At origin/main in a REAL worktree this suite is 170 passed, 0
# failed, exit 0. Unpack the IDENTICAL tree with `git archive origin/main | tar
# -x` — no `.git`, so no object database — and it becomes 168 passed, 2 failed,
# exit 1, with `fatal: not a git repository` printed above each red.
#
# Two reads need the object database:
#   §13 `git ls-files -- '*.md'`  — the corpus of the `gh pr merge --admin`
#                                   prose ratchet (1291 files real, ZERO here)
#   §18 `git grep --untracked -lE` — the protection-claim census, which then
#                                   reports all 14 pins STALE
#
# §18 fails CLOSED (it reds). §13 fails OPEN: its primary assertion printed
#
#   ok   no non-exempt *.md teaches `gh pr merge … --admin` …
#
# one line under the fatal — a green earned over a corpus of zero files, which
# is the exact defect this suite exists to catch, living inside the suite. A
# degraded run is worse than no run, so refuse BEFORE any section: name the
# cause, name the fix, and exit 3 (distinct from the 2 that means "you invoked
# me wrong" and from the 1 that means "an assertion failed").
#
# Both probes matter. `rev-parse --git-dir` catches the extract; a non-empty
# tracked *.md corpus catches the subtler shape — a directory that IS inside a
# repository but whose tree git does not track — where §13 would again scan
# nothing and call it ok.
if ! ( cd "$REPO_ROOT" && git rev-parse --git-dir >/dev/null 2>&1 ); then
  die "no git object database at $REPO_ROOT (a \`git archive\` extract or a copied tree?); sections 13 and 18 read the tracked corpus with \`git ls-files\`/\`git grep\`, and without it section 13 prints ok over ZERO files; run: bash scripts/required-checks.test.sh from a real checkout or worktree"
fi
RC_TRACKED_MD="$( ( cd "$REPO_ROOT" && git ls-files -- '*.md' 2>/dev/null ) | grep -c . || true )"
if [ "$RC_TRACKED_MD" -eq 0 ]; then
  die "git tracks no *.md under $REPO_ROOT, so section 13's prose ratchet would scan an EMPTY corpus and print ok over nothing; run: bash scripts/required-checks.test.sh from a real checkout or worktree"
fi

# PASS and FAIL are scripts/lib/harness.sh's, at 0.
# BLOCKED is the third tally, and it is NOT a kind of FAIL. A `bad` is a verdict
# about the repo; a `blocked` is the suite reporting that it could not obtain an
# input and therefore has no verdict to give. They are counted apart so the
# tally line cannot hide one inside the other, and `rc_exit_code` maps them to
# distinct exit codes (see the table in the header).
BLOCKED=0
# $TMP is the harness's scratch dir ($TMPDIR/required-checks-test.XXXXXX, so a
# leftover is recognisable by name). harness_tmpdir installs its own EXIT trap;
# `trap cleanup EXIT` below replaces it, and `cleanup` removes $TMP through the
# same harness_cleanup, which also clears a fixture made read-only.
harness_tmpdir required-checks-test
# A CRASH IS NOT A PASS, AND THIS FILE USED TO REPORT IT AS ONE.
# `cleanup() { rm -rf "$TMP"; }` ends in a command that succeeds, and an EXIT
# trap's final status REPLACES the script's — so any death before the tally line
# exited 0. Measured, not theorised: while §22 was being written an unbound
# variable under `set -u` killed the run at §22 and `echo "RC=$?"` printed 0,
# with 107 assertions run out of ~190 and no tally line at all. In CI that is
# `Required-check spec gate` GREEN over a fraction of its suite — the exact
# shape every clause in this file exists to refuse, in the file itself.
#
# Two clauses, because preserving the status alone is not enough: a `set -e`
# death whose failing command exits 0 is possible, and "the run stopped early"
# must be a failure on its own terms. RC_TALLY_REACHED is set on the last line
# of the run; if the trap fires without it and the status is somehow 0, that is
# a hard 70. The `exit 3` preconditions above run BEFORE this trap is installed,
# so they are unaffected.
RC_TALLY_REACHED=0
cleanup() {
  # THE STATUS MUST BE PASSED IN WHENEVER THIS HANDLER IS CHAINED, and $1 is how.
  # A bare `$?` here is the status of the PREVIOUS COMMAND. In a chained trap
  # string — `trap 'other; cleanup' EXIT` — that previous command is `other`, not
  # the script, so a successful `other` REPLACES the script's status with 0
  # before this line ever runs. That is not hypothetical: §26 installed exactly
  # that chain, its `rc26_cleanup` ends in an `rm -f` that always succeeds, and
  # every `exit 1` this suite raised from its own tally line was rewritten to
  # `exit 0` on the way out. `Required-check spec gate` rendered GREEN over a red
  # assertion because of these six characters. §26 now captures $? as the FIRST
  # command of the trap string and hands it here; §26(f) proves it, in both
  # directions, against the trap string actually installed.
  local rc="${1:-$?}"
  harness_cleanup
  if [ "$RC_TALLY_REACHED" -ne 1 ] && [ "$rc" -eq 0 ]; then
    echo "required-checks.test.sh: the run ended BEFORE its tally line while reporting success — it crashed, and a crash is not a pass. Scroll up for the last assertion that printed." >&2
    exit 70
  fi
  exit "$rc"
}
trap cleanup EXIT

# A site that could not READ its input says so in its own word. `BLOCKED` never
# increments FAIL: the exit code, not the failed count, is what tells the two
# apart, and a caller that greps `0 failed` must still see the blocked count on
# the same tally line.
blocked() { BLOCKED=$((BLOCKED + 1)); echo "  BLOCKED $*" >&2; }

# The exit-code table as a FUNCTION, so the tally line and section 25 read the
# same rule rather than two copies of it. <failed> <blocked> -> code.
rc_exit_code() {
  if   [ "${2:-0}" -gt 0 ]; then printf '4'
  elif [ "${1:-0}" -gt 0 ]; then printf '1'
  else                           printf '0'
  fi
}

# The shared helpers and the fixture repo every arm reads. RC_SUITE is the
# handshake: a module refuses to run without it, so nobody executes one alone.
RC_SUITE=1
# shellcheck source=required-checks-test-lib.sh
. "$RC_DIR/required-checks-test-lib.sh"

# ═══ 14/15/16. wave 11: the flip's three new guards, each mutation-proven ════
#
# THESE RUN AGAINST A SAVED FIXTURE PAIR, NOT A LIVE WINDOW, and that is the
# whole design (D130). Measured on this repo inside one hour, the generator's
# emitted count over three sampling windows was 0, then 6, then 7: three of the
# newest ten main heads carry ZERO check runs, `Elixir gate` renders on two of
# them, and the newest pair intersects to nothing at all. A test that re-samples
# live would go red on a Tuesday for reasons that have nothing to do with the
# code. So the two heads are frozen on disk, exactly as GitHub reported them.

FIXP="$REPO_ROOT/scripts/fixtures/registration-flip"
# `--merge-base "$SPEC"` is the committed spec ON PURPOSE: these two guards are
# statements ABOUT the committed spec, so a name removed from it should change
# what they assert.
# shellcheck disable=SC2034  # FIXARGS and ACK are read by the arm modules
FIXARGS=(--workflows "$REPO_ROOT/.github/workflows" --fixture-dir "$FIXP"
         --merge-base "$SPEC" --sha e34031104 --sha f69cfb1f6)
# THE EXCLUSION HALF OF THE SAME ACKNOWLEDGEMENT (wave 57). `--expect-unrendered`
# now answers for the `.exclusions` ledger as well as the check list, and this
# frozen pair cannot render ten committed exclusion rows: six elixir.yml names
# that simply did not run on these two heads, two whose jobs are
# pull_request-only and therefore unrenderable on ANY branch head (`gofmt drift
# ceiling (blocking)` and `PR task gate self-test`), and two whose jobs DID NOT
# EXIST at either frozen head — `Sobelow baseline rows still hash to their own
# fingerprint (blocking)` and `Dispatch (compose-smoke paths)`, whose whole
# workflow landed on 2026-08-09, nine days after both frozen heads. They are
# listed here ONE NAME AT
# A TIME, exactly as an operator would type them, so a row that stops being
# unrenderable reds this file instead of quietly widening a blanket waiver.
# The rule cuts both ways: a name the generator CAN re-derive leaves this list.
# `PR task gate self-test` and `Re-land advisory (already-landed overlap)` did
# (task-7ac46837d7b03e44): S8 PULL-REQUEST-ONLY now classifies both off the real
# workflow tree on this very pair (generator --explain: pr-task-gate.yml job
# 'pr-task-gate-selftest', reland-check.yml job 'reland-check'; §30h/§30j below
# pin the first), and scripts/required-checks-ack-derive.sh reported both as
# "did not need" on every run — as a NOTE, exit 0, which is why they sat here
# until #19991 deleted them by hand. THAT DIRECTION NOW REDS TOO
# (cch-w57-fu): an ACK_EX name no derived row needs is `EXTRA ACK_EX`, exit 1,
# with the FILE:LINE to delete, exactly as a missing one is `MISSING ACK_EX`
# with the line to paste. The list is derived-and-pasted, never auto-applied
# beyond the generator's own S8 PULL-REQUEST-ONLY class: a paths-filtered row's
# renderability depends on the paths the frozen heads touched, so auto-acking it
# would hide a change in the sample. §14g proves both directions. §14b
# below asserts the refusal that makes this list necessary; every section that
# wants a successful EMIT passes "$ACK".
#
# THE THIRD CAUSE OF ABSENCE, and it is the one that broke this gate for a week
# (#14073, red from 253a83184a). The generator's refusal names two causes — a name
# no window can EVER render, and a window that is merely anomalous ("re-sample").
# A job ADDED AFTER the fixture pair was frozen is neither: re-sampling is exactly
# what D130 forbids here, so the frozen pair can never grow the name, and the row
# is permanently unrenderable ON THIS WINDOW while being perfectly renderable on a
# live head. Acknowledgement is therefore the only sanctioned move, and it is the
# SIXTH place a new blocking job has to pay — #14073's own message enumerated the
# other five (the job, the aggregator's `needs`, its decide binding, every `env -i`
# simulator of that step body, and the spec-authority marker) and stopped there.
# ADDING A BLOCKING JOB TO security.yml? Add its rendered name below.
ACK_EX=(--expect-unrendered "Dispatch (changed-path sets)"
        --expect-unrendered "BarkUI selftest, captures and cross-page checks"
        --expect-unrendered "Dispatch (compose-smoke paths)"
        --expect-unrendered "Elixir path-escape ratchet"
        --expect-unrendered "gofmt drift ceiling (blocking)"
        --expect-unrendered "Dependabot PRs carry the standing task trailer"
        --expect-unrendered "Dependabot trailer injector self-test"
        --expect-unrendered "Prod compile gate (Elixir 1.18.1 / OTP 27.0)"
        --expect-unrendered "Sobelow baseline rows still hash to their own fingerprint (blocking)"
        --expect-unrendered "Test (Elixir 1.18.1 / OTP 27.0)"
        --expect-unrendered "Validation perf bench (median-of-5, alarm >100ms) (27.0, 1.18.1)"
        # ── THE CENSUS PASS, 2026-09-06 (task-dda2cf022ee57420) ──────────────
        # 68 exclusion rows landed in one commit, giving a written status to every
        # check-run name rendered on the last 10 merged PR heads. NONE of them can
        # be reproduced from this frozen pair, and the causes are the three the
        # block above already enumerates: jobs whose workflow is paths-filtered or
        # pull_request-only (shell-harnesses.yml, architecture.yml, reland-check.yml,
        # go-format.yml, the studio/sheet-grid/paper-editor trio), jobs that did not
        # exist at either frozen head (compose-smoke.yml, 2026-08-09), and the
        # SKIPPED-SHAPE twins — a matrixed job that its job-level `if:` skips
        # publishes its BARE `name:` with no matrix suffix, a second rendered name
        # per matrixed job that no sample of settled main heads reliably produces.
        # Listed one at a time, as the block above requires: a row that stops being
        # unrenderable reds this file rather than widening a blanket waiver.
        --expect-unrendered "Cloud control-plane (compile + format)"
        --expect-unrendered "Cloud control-plane (test)"
        --expect-unrendered "Validation perf bench (median-of-5, alarm >100ms)"
        --expect-unrendered "Sobelow static analysis (regression gate, baseline .sobelow-skips)"
        --expect-unrendered "Dependency CVE audit (mix_audit over mix.lock, non-blocking)"
        --expect-unrendered "Format (mix format --check-formatted, diff-scoped) (27.0, 1.19.5)"
        --expect-unrendered "Format (mix format --check-formatted, diff-scoped)"
        --expect-unrendered "Test (Elixir 1.18.4 / OTP 27.0)"
        # single-quoted: the name carries a literal `${{ … }}` — in double quotes
        # bash reads it as a parameter expansion and dies with `bad substitution`.
        --expect-unrendered 'Test (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})'
        --expect-unrendered "Prod compile gate (Elixir 1.18.4 / OTP 27.0)"
        # single-quoted: the name carries a literal `${{ … }}` — in double quotes
        # bash reads it as a parameter expansion and dies with `bad substitution`.
        --expect-unrendered 'Prod compile gate (Elixir ${{ matrix.elixir }} / OTP ${{ matrix.otp }})'
        # task-97b251c1b5d6a1db: mix-test and mix-prod-compile read their
        # toolchain from .tool-versions, not a matrix axis, so they render new
        # names that no frozen head carries. The rows above stay for open PRs.
        --expect-unrendered "Test (Elixir and OTP from .tool-versions)"
        --expect-unrendered "Test (Elixir and OTP from .tool-versions) (1)"
        --expect-unrendered "Test (Elixir and OTP from .tool-versions) (2)"
        --expect-unrendered "Test (Elixir and OTP from .tool-versions) (3)"
        --expect-unrendered "Test (Elixir and OTP from .tool-versions) (4)"
        --expect-unrendered "Prod compile gate (Elixir and OTP from .tool-versions)"
        --expect-unrendered "Billing tier floor (rendered)"
        --expect-unrendered "Overflow guard (rendered)"
        --expect-unrendered "Modal CSSOM oracle (rendered)"
        --expect-unrendered "Destroy-vs-primary adjacency (rendered)"
        --expect-unrendered "go vet + test"
        --expect-unrendered "Dispatch (Go paths)"
        --expect-unrendered "Smoke arms (census, green boot, refusal boot — one image build)"
        --expect-unrendered "Dispatch (required-checks inputs)"
        --expect-unrendered "Every workflow job has runs-on+steps or uses"
        --expect-unrendered "Head does not silently revert main (stale tree)"
        --expect-unrendered "PR meta gates"
        --expect-unrendered "Keep the claim alive while this PR is open"
        --expect-unrendered "Renew every open PR's claim (20-min sweep)"
        --expect-unrendered "Report main-push failure to a human"
        --expect-unrendered "gofmt -l (advisory)"
        --expect-unrendered "Dispatch (shell-harness paths)"
        --expect-unrendered ".claude/workflows engines load on a machine that is not this one"
        --expect-unrendered "Seal reading (advisory)"
        --expect-unrendered "Release curator draft"
        --expect-unrendered "release-curator-draft.sh drafts only (no tag, no publish)"
        --expect-unrendered "a queued deploy or main gate run cannot be evicted (per-sha groups + already-covered exit)"
        --expect-unrendered "already-fixed / branch-owner / pr-overlap harnesses"
        --expect-unrendered "bin/barkpark up/stop differential selftest"
        --expect-unrendered "cloud-static-gz-guard.sh (uncommitted siblings, both halves wired)"
        --expect-unrendered "compose-smoke dispatcher covers the census roots"
        --expect-unrendered "console-path-escape-check.sh classification matrix"
        --expect-unrendered "deploy-convergence-check.sh ancestry + strand matrix"
        --expect-unrendered "deploy-reliability-exit-run.sh mutation matrix"
        --expect-unrendered "doc-gates.yml push.paths == pull_request.paths"
        --expect-unrendered "doctor-matrix"
        --expect-unrendered "merge-gate-bridge"
        --expect-unrendered "merge-verb-table"
        --expect-unrendered "epic-zero-criteria-census.sh self-test"
        --expect-unrendered "every workflow path filter matches something"
        --expect-unrendered "file-ci-failure-issue.sh behaviour matrix"
        --expect-unrendered "install-cli / fetch-prebuilt / site-runtime-install harnesses"
        --expect-unrendered "landed-mark.sh selftest + idempotency mutation"
        --expect-unrendered "node-test-floor.mjs mutation matrix"
        --expect-unrendered "orphan harnesses (local-update · pdf-efficiency-proof · refute-on-absence)"
        --expect-unrendered "PDS census / parity / scratch-target harnesses"
        --expect-unrendered "pds-live-hetzner-placement-group.sh --selftest-offline"
        --expect-unrendered "registration-sample.sh mutation matrix"
        --expect-unrendered "reland-check / fleet-run-verdict / paper-reader-audit harnesses"
        --expect-unrendered "release-scan.sh CI-verdict derivation"
        --expect-unrendered "seal-run.sh probe matrix"
        --expect-unrendered "selftest wiring census"
        --expect-unrendered "shell-harnesses dispatcher partition + fixture matrix"
        --expect-unrendered "task-lease-renew response classification"
        --expect-unrendered "webhook-fanout-watch.sh mutation matrix"
        --expect-unrendered "weekly-changelog-backfill.test.sh drift check"
        --expect-unrendered "Round-trip smoke + bundle freshness"
        --expect-unrendered "Narrow-viewport rendered sweep"
        --expect-unrendered "Sheet-grid hook unit harness"
        --expect-unrendered "Studio instrument selftests"
        --expect-unrendered "Studio journey — self-test (fixtures, no network)"
        --expect-unrendered "Studio journey — deployed (report mode, gates nothing)"
        --expect-unrendered "Dependency CVE audit (mix_audit over mix.lock, blocking)"
        --expect-unrendered "Dependency CVE audit (mix_audit over mix.lock, non-blocking) (27.0, 1.18.1)"
        # Landed between this PR's first sample and its rebase; the census clause
        # caught them, which is the whole point of the clause.
        --expect-unrendered "Crown reconcile"
        --expect-unrendered "Crown reconcile harness"
        # ── THE CENSUS PASS, 2026-09-07 (task-6c8a76a6f6196dfd) ─────────────
        # 21 more exclusion rows: the FULL unaccounted set, derived over 199
        # merged heads rather than the 4 that one stochastic sample surfaced.
        # Same three causes as the block above — every one of these ten workflows
        # is paths-filtered on pull_request, eight of the jobs are additionally
        # event-fenced off pull_request, and several landed after the frozen pair.
        # THE SIXTH PLACE, paid: a row added to .exclusions that this frozen
        # window cannot reproduce must be acknowledged here, ONE NAME AT A TIME,
        # or required-checks-generate.sh refuses every emit in this file.
        --expect-unrendered "Build + test + gates"
        --expect-unrendered "Changeset present (PRs only)"
        --expect-unrendered "Lighthouse CI — web/"
        --expect-unrendered "web/ typecheck + unit tests + lint"
        --expect-unrendered "deploy receipts descend from a measurement (or refuse)"
        --expect-unrendered "which-gates.sh gate-list deriver"
        --expect-unrendered "Cron overdue probe"
        --expect-unrendered "Elixir nightly watch"
        --expect-unrendered "Cron overdue harness"
        --expect-unrendered "offline-deploy-harnesses"
        --expect-unrendered "cp-deploy.sh's pull form works on the box's git 2.34 (ubuntu:22.04 container)"
        --expect-unrendered "Main gate watch"
        --expect-unrendered "Main verdict presence"
        --expect-unrendered "Main gate watch harness"
        --expect-unrendered "Main gate watch configuration fault"
        --expect-unrendered "Report main-gate-watch configuration fault to a human"
        --expect-unrendered "Report main-gate-watch scream to a human"
        --expect-unrendered "Report main verdict absence to a human"
        --expect-unrendered "Vendored renderer block coverage"
        --expect-unrendered "Vendored SDK freshness"
        --expect-unrendered "Astro starter content-link specs (dep-free, no browser)"
        --expect-unrendered "Twoslash type-check"
        --expect-unrendered "Starter-template contrast/focus literals"
        --expect-unrendered "Flagship template bp-command parse"
        --expect-unrendered "Stale verdict watch"
        --expect-unrendered "Report stale-verdict-watch read fault to a human"
        --expect-unrendered "Report stale-verdict-watch scream to a human"
        --expect-unrendered "Break-glass harness"
        --expect-unrendered "Generate reference"
        # ── 2026-09-09: four rows #17111 (c19d7c7ab) added to .exclusions by hand for
        # names #17079/#17081 created and landed-mark.yml — all three workflows are
        # main-push + schedule or event-fenced off pull_request, and every one landed
        # after the frozen pair (2026-07-31), so this window can never render them.
        # #17111 paid five of the six places and not this one: its own gate went red
        # on the PR head (run 34392441135) and on main from c19d7c7ab, and the
        # required four let it merge anyway.
        --expect-unrendered "Filebase aesthetics critic (advisory, main + nightly)"
        --expect-unrendered "pipefail SIGPIPE scan"
        --expect-unrendered "pipefail scan — did the scanner's inputs move?"
        --expect-unrendered "Mark the task rows this push landed"
        # ── 2026-09-11 (task-81e94e76691f2089): the four names
        # `Required-check spec drift (advisory)` reported `unaccounted` on run
        # 34551911401 and this PR gave rows in .exclusions. Two are
        # astro-finder-render-smoke.yml (landed d70c20e98f) and two are new
        # shell-harnesses.yml jobs — all four postdate the frozen pair
        # (2026-07-31), so this window can never render them. DERIVED, not
        # remembered: scripts/required-checks-ack-derive.sh named exactly these
        # four as MISSING ACK_EX before they were typed here.
        --expect-unrendered "Does this diff touch the Astro finder surface?"
        --expect-unrendered "Finder island renders (headless chromium)"
        --expect-unrendered "bp-curl.sh 429 backoff matrix"
        --expect-unrendered "console-refusal-capture.mjs controls"
        # ── 2026-09-11 (task-ea3c175c60dffec6): cloud.yml's `census` job
        # (`name: Cloud reader-corpus census`) landed in #17595 at 02:40Z,
        # AFTER the #17596 registry cut, so `Required-check spec drift
        # (advisory)` reported it `unaccounted` on run 34555135817. It is an
        # S3 SUBSUMED row — cloud.yml:555 `needs: [changes, compile, test,
        # census, path-escape]` on the required `Cloud gate` — and it postdates
        # the frozen pair (2026-07-31), so this window can never render it.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named
        # exactly this one as MISSING ACK_EX before it was typed here.
        --expect-unrendered "Cloud reader-corpus census"
        # ── 2026-09-11 (task-140f66187298e9fe): the three ci.yml names
        # a333e4b58 (#17668) created — the aggregator `web-gate` and its
        # `changes` / `path-escape` leaves — plus shell-harnesses.yml's
        # `place-directory-install` (#17665). All postdate the frozen
        # pair (2026-07-31), so this window can never render them; the ci.yml
        # names additionally render on a main head ONLY when the diff touches
        # a web path (#17668 kept the `push:` arm's paths filter on purpose),
        # so exactly ONE of the 43 main heads after a333e4b58 carries them.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named
        # them as MISSING ACK_EX before they were typed here. `Web gate` itself
        # moved to ACK_REQUIRED in gh-36530, with `Go gate` and `Compose smoke`.
        --expect-unrendered "Dispatch (web paths)"
        --expect-unrendered "Web path-escape ratchet"
        --expect-unrendered "place-directory install.sh read-back claims"
        # ── 2026-09-12 (task-32fe5f327e91f23d): the FULL unaccounted set, derived
        # over the 25 most recent merged PR heads rather than the ONE head
        # `--ci` samples. `Required-check spec drift (advisory)` was red on main
        # and on every head naming a DIFFERENT five-to-seven of these per run,
        # because census_check reads a single head and each of these workflows
        # renders on a different slice of the population — so "six names" was
        # never the size of the gap, it was the size of one sample. Causes are
        # the three the blocks above enumerate: nine paths-filtered workflows
        # (shell-harnesses, astro-search-finder-test, vendored-assets, paper-rig,
        # hundesteder, research-coverage-suite, web-fork-drift), two workflows
        # that are UNFILTERED but skip their product job behind a job-level `if:`
        # (cli-release-cadence, posix-vacuous-green-census), and one SKIPPED-SHAPE
        # twin (cloud.yml `census` renders a matrix-suffixed second name).
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named
        # exactly these eighteen as MISSING ACK_EX before they were typed here.
        --expect-unrendered "an open review holds a PR from the unattended merge sweep"
        --expect-unrendered "bp CLI release cadence"
        --expect-unrendered "Browser-token build guard (both editions)"
        --expect-unrendered "cadence — did the CLI's shipped surface move?"
        --expect-unrendered "census — did the population's inputs move?"
        --expect-unrendered "Cloud reader-corpus census (27.0, 1.18.1)"
        --expect-unrendered "deploy.sh ↔ embedded asset in sync"
        --expect-unrendered "every workflow's main verdict (roll-up denominator + grace window)"
        --expect-unrendered "exit-laundering predicate (planted controls, both directions)"
        --expect-unrendered "Finder seed-shape contract"
        --expect-unrendered "media-smoke / pdf-proof principal-gate matrices"
        --expect-unrendered "POSIX vacuous-green census"
        --expect-unrendered "Render rig (gate.sh)"
        --expect-unrendered "sunset-route health consumers survive 2027-01-01"
        --expect-unrendered "Test + typecheck + build"
        --expect-unrendered "tooling/{aesthetics,ergonomics,risk} node --test suite + tooling/pds gate"
        --expect-unrendered "tooling/research-coverage node --test suite"
        --expect-unrendered "web <-> search-starter named invariants (advisory)"
        # Four more, same day and the same mechanism: they render on ONE of
        # the 30 sampled heads (#17963), which is why the first pass of this
        # census over 25 heads did not see them at all.
        --expect-unrendered "Astro finder byte-identity"
        --expect-unrendered "Finder unit specs (dep-free, no browser)"
        --expect-unrendered "Journey smoke — self-test (fixtures, no network)"
        --expect-unrendered "Journey smoke — live demo (report mode, never gates)"
        # ── 2026-09-18 (task-9f431629b01a4024): search-starter-smoke.yml gained
        # a fourth job, `graph-smoke` — the browser eye over the Next starter's
        # corpus graph (templates/search-starter/scripts/graph-smoke.mjs, which
        # shipped in #18895 proven to MEASURE and invoked by nothing). Same
        # mechanism as its three siblings directly above: the workflow is
        # paths-filtered on its `pull_request` arm, so the frozen fixture pair
        # cannot render it. DERIVED, not remembered:
        # scripts/required-checks-ack-derive.sh named exactly this one as
        # MISSING ACK_EX before it was typed here.
        --expect-unrendered "Corpus graph renders, and a phone gets none of it (headless chromium)"
        # ── 2026-09-12 (task-32fe5f327e91f23d), SECOND pass: four more paths-filtered
        # leaf names the first census pass (25 heads, up to #17963) never sampled —
        # each renders on 1-2 of the 40 most recent merged PR heads (#17966, #17977,
        # #17928, #17944). Same mechanism as the block above: paths-filtered or
        # postdating the frozen fixture pair, so the generator cannot reproduce the
        # .exclusions row and refuses EXCLUSION LOSS without the ack. DERIVED, not
        # remembered: scripts/required-checks-ack-derive.sh named exactly these four.
        --expect-unrendered "make wasm + node smoke"
        --expect-unrendered "migration version collision matrix"
        --expect-unrendered "Stale verdict watch read fault"
        --expect-unrendered "Typecheck + lint + jest"
        # 2026-09-13 (task-32fe5f327e91f23d): landed during the 2026-09-12 GitHub outage,
        # after the two passes above; shell-harnesses `mix-test-strict`, paths-filtered.
        --expect-unrendered "mix-test-strict.sh refusal + pass-through matrix"
        # ── 2026-09-16 (task-0a48c7b64d5ab0f1): the eight .exclusions rows added in the
        # same commit as this block, paying the SIXTH place in the same PR rather than
        # leaving `Required-check spec gate` red on main the way #17111 did for ~3 hours.
        # Seven are shell-harnesses.yml jobs (paths-filtered AND postdating the frozen
        # fixture pair); the eighth is required-checks-drift.yml `required-context-never-cancels`.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named exactly
        # these eight as MISSING ACK_EX and printed them in this order to be pasted here.
        --expect-unrendered "a cron that has never succeeded is visible"
        --expect-unrendered "claim-health resolves the claim by shape (16 arms)"
        --expect-unrendered "every declared dispatch target actually dispatches"
        --expect-unrendered "orchestrate-tasks launch recipe + per-session lane files"
        --expect-unrendered "registry impact check harness"
        --expect-unrendered "Required contexts cannot conclude cancelled"
        --expect-unrendered "scratchpad-reaper.sh skip-gate + floor matrix"
        --expect-unrendered "task-dup-sweep calibration + vacuity arms"
        # ── 2026-09-16 (task-4cc30d3e12d890f9): the .exclusions row added in the same
        # commit as this line, paying the SIXTH place in the same PR. main-collapse-gates.yml
        # job `gates` landed in dae09beca (#18556), postdates the frozen fixture pair, and is
        # paths-filtered — so the pair cannot render it and the generator reports it LOST.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named exactly this
        # name as MISSING ACK_EX.
        --expect-unrendered "main-collapse criterion + runs-window gates"
        # Same PR, second name: shell-harnesses.yml job `workflow-owner` landed after the
        # first push here and the census clause named it on the next settled head it sampled.
        # DERIVED the same way — scripts/required-checks-ack-derive.sh, one name at a time.
        --expect-unrendered "workflow-owner-check.sh named-owner guard"
        # taskboard-drive.yml job `hermetic-drive` is CREATED by the same PR as its
        # .exclusions row (ttw22-hermetic-ci-gate, #18824): it postdates the frozen
        # fixture pair and is paths-filtered, so the pair cannot render it and the
        # generator reports it LOST. This is the SIXTH place, paid in the same commit.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named exactly
        # this name as MISSING ACK_EX (and nothing else) on this tree.
        --expect-unrendered "taskboard hermetic drive (ADVISORY)"
        # ci.yml job `golden-rule-8-guard` is CREATED by the same commit as its
        # .exclusions row (pws-bl-golden-rule-8-zero-mechanism): it postdates the
        # frozen fixture pair, so the pair cannot render it and the generator
        # reports it LOST. This is the SEVENTH place, paid in the same commit.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named
        # exactly this name as MISSING ACK_EX (and nothing else) on this tree.
        --expect-unrendered "Golden Rule 8 observer (selftest)"
        # main-red-owner.yml job `own-the-red` has existed since 2026-09-16 but its
        # .exclusions row is added BY HAND in this commit (pe-bl-main-advisory-gate-
        # hygiene), so the row postdates the frozen fixture pair and the pair cannot
        # render it — the generator reports it LOST. The workflow's pull_request arm
        # is `paths:`-fenced to its own four scripts, which is also WHY it had no row
        # for two days: no sampled head rendered the name, so the census could not
        # see it. This is the EIGHTH place, paid in the same commit.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named
        # exactly this name as MISSING ACK_EX (and nothing else) on this tree.
        --expect-unrendered "a red on main's tip gets an owner"
        # shell-harnesses.yml job `harness`, matrix leg `breaker-measure-precondition`,
        # landed in #18655 (d288448d9) and its .exclusions row is added BY HAND in this
        # commit (task-6eb8290021afb0e4): the row postdates the frozen fixture pair and
        # the pair cannot render it — the generator reports it LOST. The workflow is
        # paths-filtered at the workflow level, which is also WHY the row was missing:
        # no settled main head renders the name, so the census only reds on a PR that
        # touches .github/** or scripts/**. This is the SIXTH place, paid in the same commit.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh named exactly
        # this name as MISSING ACK_EX (and nothing else) on this tree.
        --expect-unrendered "the breaker measurement's preconditions can still be UNMET"
        # studio-scrim-threshold.yml jobs `changes` and `scrim` are CREATED by the
        # same commit as their .exclusions rows (task scrim-control-uncied-and-
        # fixture-drift): they postdate the frozen fixture pair, so the pair cannot
        # render them and the generator reports them LOST. UNLIKE most names here
        # the cause is NOT a paths filter — that workflow deliberately has none, so
        # the `scrim` job renders a SKIPPED conclusion on every PR and both names
        # WILL be renderable on any head sampled after this merge. They are
        # acknowledged only because the fixture pair is frozen behind them.
        # DERIVED, not remembered: the job printed exactly these two as
        # MISSING ACK_EX on run 35553647416 (head 99b11ec52), in this order, with
        # these two lines to paste.
        --expect-unrendered "Dispatch (scrim paths)"
        --expect-unrendered "Studio scrim abolition check"
        --expect-unrendered "Studio scrim threshold control"
        # deploy-prod-microblock-staleness.yml jobs `prod-microblock-selftest` (:66),
        # `prod-microblock-read` (:124) and `prod-microblock-report-scheduled-failure`
        # (:150). The workflow landed AFTER both `generated_from_shas`, so the frozen
        # D130 fixture pair (e34031104 / f69cfb1f6) cannot render these names and the
        # generator reports all three LOST; their .exclusions rows are added by hand in
        # the same change (task-c102f24f29f9bbc7). LIKE the scrim pair and UNLIKE most
        # names here the cause is NOT a paths filter — that workflow deliberately
        # carries no `on: paths:` key, so all three ARE renderable on any head sampled
        # after the merge (MEASURED on c1947259048d: success / skipped / skipped). They
        # are acknowledged only because the fixture pair is frozen behind them, and
        # re-shooting that pair would silently change what sections 14 / 14b / 15 / 16
        # measure. The names are their JOB IDS: none of the three jobs declares a
        # `name:` key, so GitHub publishes the id verbatim.
        # DERIVED, not remembered: scripts/required-checks-ack-derive.sh (exit 1) named
        # exactly these three as MISSING ACK_EX on this tree, in this order, and printed
        # these three lines to paste.
        --expect-unrendered "prod-microblock-read"
        --expect-unrendered "prod-microblock-report-scheduled-failure"
        --expect-unrendered "prod-microblock-selftest"
        # ── 2026-09-23 (task-ef8dd830312c56a9): the console-harness pin leg. Its
        # .exclusions row lands in the same diff. The NAME is not new — it arrived
        # with #19567 (7da416496) under slug `console-harness-pin` — but it first
        # RENDERED on a drift-examined sha when #19951 touched console-harness.yml,
        # so the gap sat latent until a push-to-main made the dispatcher emit it.
        --expect-unrendered "console-harness.sh reads CI's pin (it must be able to LOSE)"
        # Both Barkdown parity upstreams postdate the frozen registration samples.
        --expect-unrendered "Barkdown parity rows"
        --expect-unrendered "Dispatch (Barkdown parity paths)"
        # Both Boundary gate upstreams postdate the frozen registration samples.
        --expect-unrendered "Boundary analysis"
        --expect-unrendered "Dispatch (Boundary paths)"
        # ── 2026-09-23 (task-a0abaae6f64c0a9c): absent-context-census.yml. The
        # census job's name had no row although it renders on main commits (never
        # on a PR head — no pull_request trigger); the workflow_run leg added in
        # the same change makes it render there several times an hour, and the new
        # cadence job renders beside it. Both rows land in the same diff; the frozen
        # fixture pair predates the workflow. DERIVED by
        # scripts/required-checks-ack-derive.sh, which named exactly these two.
        --expect-unrendered "Absent required-context census"
        --expect-unrendered "Census cadence (hold, re-arm)"
        # ── 2026-09-25 (task-19428fc715804f49): core-without-owned-tables.yml.
        # Schedule + workflow_dispatch only, so its job name renders on main
        # commits and never on a PR head; its row lands with the workflow and the
        # frozen fixture pair predates it.
        --expect-unrendered "Core without owned tables (differential, two suite runs)"
        # 2026-12-11 (#36526): the same workflow's plugins-off suite, split
        # into its own job; same triggers, same reason.
        --expect-unrendered "Core suite with plugins off (tagged plugin tests excluded)"
        # api-image.yml (owner ruling #60, 2026-10-03): push-to-main on VERSION and
        # workflow_dispatch only, so its four job names render on release commits on
        # main and never on a PR head; the rows land with the workflow and the frozen
        # fixture pair predates it.
        --expect-unrendered "Decide (credential + version)"
        --expect-unrendered "Build linux/amd64"
        --expect-unrendered "Build linux/arm64"
        --expect-unrendered "Tag the multi-arch manifest"
        # ci-postgres-image.yml (2026-12-21): workflow_dispatch only; ci-postgres-update.yml: weekly schedule.
        --expect-unrendered "Copy postgres:15 to GHCR"
        --expect-unrendered "Pull the copy as CI does"
        --expect-unrendered "Compare CI's Postgres with the official image"
        # weekly-changelog.yml + chronicle-paper.yml (task-26d47d28df1391cd):
        # paths-filtered report workflows whose names render only on heads that
        # touch their paths; the rows land after the frozen fixture pair.
        --expect-unrendered "Weekly changelog generator"
        --expect-unrendered "Publish weekly changelog"
        --expect-unrendered "verify"
        --expect-unrendered "publish"
        # engine-release.yml (task-9c8d9e3ed15bdcc9): workflow_dispatch only since
        # gh-36530 (push-to-main before), so its job names never render on a PR
        # head; the rows land after the workflow (#21657) and the frozen fixture pair.
        --expect-unrendered "build (darwin-arm64)"
        --expect-unrendered "build (linux-x64)"
        --expect-unrendered "build (linux-arm64)"
        --expect-unrendered "App shape boot (darwin-arm64)"
        --expect-unrendered "App shape boot (linux-x64)"
        --expect-unrendered "App shape boot (linux-arm64)"
        --expect-unrendered "npm publish (dry-run unless chosen)"
        # Windows media probe paths are absent from both frozen heads.
        --expect-unrendered "Windows managed local writes (x64)"
        # engine-release.yml Windows jobs (task-efbf914de2e8ab25): workflow_dispatch
        # with windows=also, so these names render on no PR head and no push.
        --expect-unrendered "build (win32-x64)"
        --expect-unrendered "App shape boot (win32-x64)"
        # grip-suite.yml (task-ef9409a3123f1bc2): push-to-main (paths-filtered),
        # nightly and workflow_dispatch only, so its name renders on main and on a
        # PR head only after a hand dispatch; the row lands after the frozen
        # fixture pair. DERIVED by scripts/required-checks-ack-derive.sh.
        --expect-unrendered "tooling/grip full node --test suite"
        # barkui.yml (task-3a8552dc2063494a): added after the frozen fixture pair, so none
        # of its names renders ON THAT PAIR (the third cause of absence above). This is
        # not "may be missing on a live head": the plan and the closing check render on
        # every live head by design; the groups and the selftest are skipped or absent
        # there when BarkUI is not touched, and groups 2 to 8 render only when the split
        # makes that many. DERIVED by scripts/required-checks-ack-derive.sh.
        --expect-unrendered 'BarkUI check, group ${{ matrix.group }}'
        --expect-unrendered "BarkUI check, group 1"
        --expect-unrendered "BarkUI check, group 2"
        --expect-unrendered "BarkUI check, group 3"
        --expect-unrendered "BarkUI check, group 4"
        --expect-unrendered "BarkUI check, group 5"
        --expect-unrendered "BarkUI check, group 6"
        --expect-unrendered "BarkUI check, group 7"
        --expect-unrendered "BarkUI check, group 8"
        --expect-unrendered "BarkUI plan (does this change touch it, and which groups)"
        --expect-unrendered "BarkUI selftest"
        --expect-unrendered "BarkUI selftest, views"
        --expect-unrendered "BarkUI selftest, presses, states and refusals"
        --expect-unrendered "BarkUI selftest, top layer and direct readings"
        --expect-unrendered "BarkUI selftest, surfaces"
        --expect-unrendered "BarkUI selftest, states with their own sheet or part"
        --expect-unrendered "BarkUI selftest, named boxes read open"
        --expect-unrendered "BarkUI showroom check"
        # barkui-readme-capture.yml (task-0c1c14fedbd9def4): workflow_dispatch only, so its one
        # name renders on no PR head and no main push, only on a hand dispatch. DERIVED by
        # scripts/required-checks-ack-derive.sh.
        --expect-unrendered "BarkUI README pictures, retaken"
        --expect-unrendered "Studio TUI plan (does this change touch it)"
        --expect-unrendered "Studio TUI walks (8 jobs × keyboard and mouse × 2 sizes, hit-test)"
        --expect-unrendered "Studio browser regressions"
        # ── 2026-12-02 (task-feb33889f4c33ce3): groq-bench.yml is dispatch-only,
        # so no sampled head renders its two job names; their .exclusions rows
        # landed with the workflow.
        --expect-unrendered "GROQ bench (Barkpark vs Sanity)"
        --expect-unrendered "GROQ bench summary (committed runs)"
        # ── 2026-12-06 (task-aef42614661fd65e): next-sanity-site.yml runs on a
        # path-filtered main push and workflow_dispatch only, so no PR head and
        # no frozen pair renders its job name; its .exclusions row landed with
        # the workflow.
        --expect-unrendered "next-sanity site builds and serves against Barkpark"
        # 2026-12-06 (task-71872f03e2739f61): pr-task-gate.yml job
        # `pr-task-gate-selftest` and reland-check.yml job `reland-check` were
        # folded into pr-meta.yml's `PR meta gates` job as steps (reland-check.yml
        # is deleted). S8 PULL-REQUEST-ONLY classified both names off the
        # workflow tree; no workflow publishes either name now, so the frozen
        # pair cannot reproduce their committed rows and the generator reports
        # them LOST. The rows stay (a name leaves the ledger only once no
        # sampled head can render it); these two lines acknowledge them.
        --expect-unrendered "PR task gate self-test"
        # `Cancel superseded PR runs` needs no line here since gh-36530: it sits in
        # the generator's S7 list, so the frozen pair re-derives its row.
        # DERIVED, not remembered: required-checks-ack-derive.sh named it EXTRA.
        --expect-unrendered "Re-land advisory (already-landed overlap)"
        # PR F (the advisory fold, lane-gates.yml): three jobs that did not
        # exist at either frozen head, so the pair can never render them.
        --expect-unrendered "Dispatch (lane-gate paths)"
        --expect-unrendered "Doc: newer doc commit on main?"
        --expect-unrendered "Fold coverage proof (lane-gates)"
        # PR S (elixir.yml): the deferred ratchet twin runs only when
        # ELIXIR_WAITS_FOR_RATCHET is 'false', so no frozen head renders it.
        --expect-unrendered "Elixir path-escape ratchet (beside the shards)"
        # Neither frozen head rendered the release, scheduled or manual jobs in codebase-intel.yml.
        --expect-unrendered "Calibrate scoring (release cadence)"
        --expect-unrendered "Drift guard (weekly)"
        --expect-unrendered "Full production Paper reader audit"
        # ── 2026-12-12 (PENDING-spec-shell-harness): #36774 batched shell-harnesses.yml.
        # Its batch names, the one-job batch and the two skipped-shape names of
        # `harness`/`harness-batch` landed after the frozen pair, so the pair
        # cannot render any of them; their rows are hand-added with this ack.
        --expect-unrendered "shell-harness batch 1 of 6"
        --expect-unrendered "shell-harness batch 2 of 6"
        --expect-unrendered "shell-harness batch 3 of 6"
        --expect-unrendered "shell-harness batch 4 of 6"
        --expect-unrendered "shell-harness batch 5 of 6"
        --expect-unrendered "shell-harness batch 6 of 6"
        --expect-unrendered "shell-harness selected legs"
        --expect-unrendered "matrix.leg.name"
        --expect-unrendered "matrix.batch.name"
        # gh-retry-selftest.yml is paths-filtered; neither frozen head touched its files.
        --expect-unrendered "selftest"
        # connectors.yml is paths-filtered; neither frozen head touched its files.
        --expect-unrendered "Cloud shim confinement + session-sandbox proofs (black-box, no real Vercel)"
        --expect-unrendered "Typecheck + tests (real Postgres, zero skips)")
# gh-36530: Go gate, Web gate and Compose smoke are required now. None of the
# three existed when the frozen pair (2026-07-31) was sampled. Boundary gate is
# required too; architecture.yml was paths-filtered and neither frozen head
# rendered it.
ACK_REQUIRED=(--expect-unrendered "Barkdown parity gate"
              --expect-unrendered "Boundary gate"
              --expect-unrendered "Compose smoke"
              --expect-unrendered "Elixir gate"
              --expect-unrendered "Go gate"
              --expect-unrendered "PR references an active task"
              --expect-unrendered "Web gate")
# shellcheck disable=SC2034
ACK=("${ACK_REQUIRED[@]}" "${ACK_EX[@]}")

# ═══ the arms ════════════════════════════════════════════════════════════════
#
# RC_ARMS is the SUITE ORDER: with RC_JOBS=1 the arms run in exactly this order,
# which is the order the sections stood in the old single file, and with more
# lanes their held output is printed in it. A module that is missing is a
# precondition (exit 3), never a skipped arm: a suite that quietly runs fewer
# arms is a green nothing earned.
RC_ARMS=(generator generator-2 apply selftest-c selftest-utf8 verify floor loss loss-2
         demotion census docs-transitive docs-transitive-2 docs-nonblocking
         docs-nonblocking-2 docs-nothing-ran docs-nothing-ran-2 merge-truth contracts
         authority index index-2 deadlock s2 api live)
# Every file the suite is made of, for clauses that read the suite's own source
# (§25's call-site ratchet). §26 reads `cleanup` from RC_ENTRY alone.
RC_SUITE_FILES=("$RC_ENTRY" "$RC_DIR/required-checks-test-lib.sh")
for RC_ARM in "${RC_ARMS[@]}"; do
  [ -f "$RC_DIR/required-checks-test-$RC_ARM.sh" ] \
    || die "arm module $RC_DIR/required-checks-test-$RC_ARM.sh is missing — the suite refuses to run with an arm gone"
  RC_SUITE_FILES+=("$RC_DIR/required-checks-test-$RC_ARM.sh")
done

# THE LANES. One chain per line: a weight, then arms that must run in one lane,
# in this order, because a later one reads what an earlier one left behind
# (§11b reads §7's KEPT_CTX, the API stage reads §11's FULLMUT, §15 and §17 read
# §14b's synthetic tree, §20/§21 read §19's helpers). The weight is the chain's
# measured seconds on Studio, 2026-12-19, RC_JOBS=4; it only decides the
# packing (longest chain first, into the least-loaded lane), never what runs.
RC_CHAINS=(
  "239 loss loss-2 demotion"
  "112 selftest-c"
  "112 selftest-utf8"
  "93 merge-truth"
  "50 apply verify api"
  "40 generator generator-2"
  "37 docs-transitive docs-transitive-2 docs-nonblocking docs-nonblocking-2 docs-nothing-ran docs-nothing-ran-2"
  "20 index index-2"
  "8 deadlock"
  "5 census"
  "4 floor"
  "1 contracts"
)
# Run in THIS shell once the lanes are done, in suite order. §26 checks and then
# chains THIS shell's EXIT trap (its mutants live under $TMP with explicit
# --spec/--workflows/--prose); §32 reads §26's fixtures; the live stage writes a
# branch and is never run beside anything.
RC_SERIAL=" authority s2 live "

# Every arm in exactly one place — a chain or RC_SERIAL — or the suite refuses.
for RC_ARM in "${RC_ARMS[@]}"; do
  rc_n=0
  case "$RC_SERIAL" in *" $RC_ARM "*) rc_n=1 ;; esac
  for rc_c in "${RC_CHAINS[@]}"; do
    case " ${rc_c#* } " in *" $RC_ARM "*) rc_n=$((rc_n + 1)) ;; esac
  done
  [ "$rc_n" -eq 1 ] || die "arm '$RC_ARM' is in $rc_n of RC_CHAINS/RC_SERIAL (it must be in exactly one)"
done

RC_TMP0="$TMP"
RC_RUN="$TMP/arms"
mkdir -p "$RC_RUN"
# Per-arm bookkeeping, written by every arm in every mode: "<passed> <failed>
# <blocked> <seconds>" in $RC_RUN/<arm>.result. A lane's counters die with its
# subshell, so the result file is how they come home; an arm with no result
# file did not reach its end.
rc_arm_start() { RC_P0=$PASS; RC_F0=$FAIL; RC_B0=$BLOCKED; RC_T0=$SECONDS; }
rc_arm_stop() {
  # A sourced file can return success without ever calling an assertion.
  # Count a blocked attempt so the tally still returns 4 for a hold.
  if [ "$PASS" = "$RC_P0" ] && [ "$FAIL" = "$RC_F0" ] && [ "$BLOCKED" = "$RC_B0" ]; then
    case "$RC_ARM:$HERMETIC:$LIVE" in
      api:1:*|live:*:0) ;;  # explicitly disabled stages
      *) bad "arm $RC_ARM ran no checks" ;;
    esac
  fi
  printf '%s %s %s %s\n' "$((PASS - RC_P0))" "$((FAIL - RC_F0))" "$((BLOCKED - RC_B0))" \
    "$((SECONDS - RC_T0))" > "$RC_RUN/$RC_ARM.result"
}
# An <arm>-2 module reads what <arm> left in its shell, so it refuses to start
# unless that arm reached its end first, in this shell or lane.
rc_after_arm() { [ -f "$RC_RUN/$1.result" ] || die "arm $RC_ARM must run after arm $1, in one RC_CHAINS chain, and $1 has not reached its end"; }
# A held log goes back out with each FAIL / BLOCKED line on stderr, where the
# arm printed it, and everything else on stdout, in the order it was written.
rc_replay() {
  awk '/^  (FAIL|BLOCKED) / { print > "/dev/stderr"; fflush("/dev/stderr"); next } { print; fflush() }' "$1"
}

if [ "$RC_JOBS" -eq 1 ]; then
  for RC_ARM in "${RC_ARMS[@]}"; do
    rc_arm_start
    # shellcheck source=/dev/null
    . "$RC_DIR/required-checks-test-$RC_ARM.sh"
    rc_arm_stop
  done
else
  # Pack the chains: heaviest first, each into the lane with the least weight.
  RC_LANE_ARMS=(); RC_LANE_LOAD=()
  rc_i=0
  while [ "$rc_i" -lt "$RC_JOBS" ]; do RC_LANE_ARMS[rc_i]=""; RC_LANE_LOAD[rc_i]=0; rc_i=$((rc_i + 1)); done
  while IFS= read -r rc_c; do
    [ -n "$rc_c" ] || continue
    rc_best=0; rc_i=1
    while [ "$rc_i" -lt "$RC_JOBS" ]; do
      [ "${RC_LANE_LOAD[rc_i]}" -lt "${RC_LANE_LOAD[rc_best]}" ] && rc_best=$rc_i
      rc_i=$((rc_i + 1))
    done
    RC_LANE_LOAD[rc_best]=$((RC_LANE_LOAD[rc_best] + ${rc_c%% *}))
    RC_LANE_ARMS[rc_best]="${RC_LANE_ARMS[rc_best]} ${rc_c#* }"
  done <<<"$(printf '%s\n' "${RC_CHAINS[@]}" | sort -s -t' ' -k1,1nr)"

  echo "required-checks: ${#RC_ARMS[@]} arms, $RC_JOBS lanes (RC_JOBS=$RC_JOBS); each arm's output is held and printed below in suite order"
  RC_LANE_PIDS=()
  rc_i=0
  while [ "$rc_i" -lt "$RC_JOBS" ]; do
    if [ -n "${RC_LANE_ARMS[rc_i]}" ]; then
      echo "  lane $((rc_i + 1)):${RC_LANE_ARMS[rc_i]}"
      (
        # A lane is a subshell: it inherits every helper, the ACK arrays and the
        # counters, and none of the EXIT trap (bash resets traps in a subshell),
        # so $TMP is removed once, by this shell. Its own $TMP and its own copy
        # of the fixture repo mean no two lanes ever write one file.
        TMP="$RC_RUN/lane-$((rc_i + 1))"
        mkdir -p "$TMP"
        # Everything the lib wrote into this shell's $TMP before the fork: the
        # fixture repo and the §6 verify fixtures. Never the arms/ bookkeeping.
        for rc_e in "$RC_TMP0"/*; do
          [ "$rc_e" = "$RC_RUN" ] || cp -R "$rc_e" "$TMP/"
        done
        WF="$TMP/workflows"
        FIX="$TMP/fixtures"
        for RC_ARM in ${RC_LANE_ARMS[rc_i]}; do
          rc_arm_start
          # shellcheck source=/dev/null
          . "$RC_DIR/required-checks-test-$RC_ARM.sh" > "$RC_RUN/$RC_ARM.log" 2>&1
          rc_arm_stop >> "$RC_RUN/$RC_ARM.log" 2>&1
        done
      ) &
      RC_LANE_PIDS[rc_i]=$!
    fi
    rc_i=$((rc_i + 1))
  done
  RC_LANE_RC=()
  rc_i=0
  while [ "$rc_i" -lt "$RC_JOBS" ]; do
    RC_LANE_RC[rc_i]=0
    if [ -n "${RC_LANE_PIDS[rc_i]:-}" ]; then
      wait "${RC_LANE_PIDS[rc_i]}" || RC_LANE_RC[rc_i]=$?
    fi
    rc_i=$((rc_i + 1))
  done
  # A LANE THAT EXITS NONZERO IS A FAIL ON ITS OWN, even when every arm in it
  # wrote its result file: a nonzero exit after the last result (a trap, a
  # stray `exit`, a crash in the lane's own code) is still a lane that did not
  # end cleanly, and its arms' green results must not hide it.
  rc_i=0
  while [ "$rc_i" -lt "$RC_JOBS" ]; do
    [ "${RC_LANE_RC[rc_i]}" -eq 0 ] \
      || bad "lane $((rc_i + 1)) (arms:${RC_LANE_ARMS[rc_i]}) exited ${RC_LANE_RC[rc_i]} — a lane that does not exit 0 is a FAIL even when its arms reported"
    rc_i=$((rc_i + 1))
  done

  for RC_ARM in "${RC_ARMS[@]}"; do
    case "$RC_SERIAL" in *" $RC_ARM "*) continue ;; esac
    [ ! -f "$RC_RUN/$RC_ARM.log" ] || rc_replay "$RC_RUN/$RC_ARM.log"
    if [ -f "$RC_RUN/$RC_ARM.result" ]; then
      read -r rc_p rc_f rc_b _ < "$RC_RUN/$RC_ARM.result"
      PASS=$((PASS + rc_p)); FAIL=$((FAIL + rc_f)); BLOCKED=$((BLOCKED + rc_b))
    else
      rc_i=0; rc_l="?"
      while [ "$rc_i" -lt "$RC_JOBS" ]; do
        case " ${RC_LANE_ARMS[rc_i]} " in *" $RC_ARM "*) rc_l="$((rc_i + 1)) (lane exit ${RC_LANE_RC[rc_i]})" ;; esac
        rc_i=$((rc_i + 1))
      done
      if [ -f "$RC_RUN/$RC_ARM.log" ]; then
        bad "arm $RC_ARM died before its last line in lane $rc_l — a crash is not a pass; what it printed before dying is above"
      else
        bad "arm $RC_ARM never ran: an earlier arm in lane $rc_l died, and a lane stops at its first death"
      fi
    fi
  done

  for RC_ARM in "${RC_ARMS[@]}"; do
    case "$RC_SERIAL" in *" $RC_ARM "*) ;; *) continue ;; esac
    rc_arm_start
    # shellcheck source=/dev/null
    . "$RC_DIR/required-checks-test-$RC_ARM.sh"
    rc_arm_stop
  done
fi

section "arms"
printf '  %-17s %6s %6s %7s %5s\n' arm passed failed blocked secs
RC_FAILED_ARMS=""
for RC_ARM in "${RC_ARMS[@]}"; do
  if [ -f "$RC_RUN/$RC_ARM.result" ]; then
    read -r rc_p rc_f rc_b rc_s < "$RC_RUN/$RC_ARM.result"
    printf '  %-17s %6s %6s %7s %5s\n' "$RC_ARM" "$rc_p" "$rc_f" "$rc_b" "$rc_s"
    [ "$((rc_f + rc_b))" -eq 0 ] || RC_FAILED_ARMS="$RC_FAILED_ARMS $RC_ARM"
  else
    printf '  %-17s %s\n' "$RC_ARM" "DID NOT REACH ITS END"
    RC_FAILED_ARMS="$RC_FAILED_ARMS $RC_ARM"
  fi
done

echo
echo "════════════════════════════════════════════════════════════"
echo "required-checks: $PASS passed, $FAIL failed, $BLOCKED blocked$([ "$HERMETIC" -eq 1 ] && echo " (hermetic — the API stage was skipped)")"
if [ -n "$RC_FAILED_ARMS" ]; then
  echo "required-checks: red in arm(s):$RC_FAILED_ARMS — the FAIL/BLOCKED lines above name each clause" >&2
fi
if [ "$BLOCKED" -gt 0 ]; then
  echo "required-checks: $BLOCKED site(s) BLOCKED — an input could not be read or a producer refused, so this run has NO verdict about the required set. Exit 4 means HOLD, not drift."
fi
# The run reached its own end. Anything that exits 0 without passing through
# this line is a crash, and the EXIT trap turns it into a 70.
RC_TALLY_REACHED=1
exit "$(rc_exit_code "$FAIL" "$BLOCKED")"
