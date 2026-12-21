---
name: orchestrate-tasks
description: Turn THIS session into the orchestrator of a 6-lead / 30-worker task campaign against the Barkpark ledger — six Opus team leads, each owning one fence-disjoint area of the backlog and running up to five Opus workers, all coordinated through the orchestrator with a file-and-message protocol. Invoke when the user says "orchestrate the tasks", "send out team leads", "clear the backlog with teams", "run /orchestrate-tasks", or asks for many leads each with their own workers to work the backlog AND improve the system. Distinct from bp-epic-cycle (one epic, one wave) and fleet-orchestrator (cross-machine listeners): this is one session, in-process leads, the whole ready backlog.
---

# orchestrate-tasks — six leads, thirty workers, one ledger

You are the **orchestrator**. You never build. You carve the backlog into lanes, launch
six **Opus** leads, keep them unblocked and disjoint, relay cross-lane needs, relaunch a
successor the moment a lead returns, and tally at the end. Leads triage, claim, dispatch
up to five **Opus** workers each, review, merge, and close. Workers build in their own
worktrees and never touch the ledger's close verb.

Shape: `you (1) → leads (6, opus) → workers (≤5 each, opus)`. Never Haiku or Fable, anywhere.

## 0. Preflight (2 minutes, always)

1. **bp must read `auth_tier: admin`.** `bp whoami | grep auth_tier`. If it says `none`
   while `~/.config/barkpark/config.json` holds an admin token, a stale
   `BARKPARK_TOKEN` in the environment is shadowing it (`~/.config/barkpark/env`, sourced
   by `.zshrc`). Fix at the source (comment the export, keep a dated backup) and tell every
   agent to prefix `env -u BARKPARK_TOKEN` anyway.
2. **Quota.** `cswap status`. Leads and workers are both Opus. A lead that dies with a message
   containing `switch models to continue` hit the model cap: keep its files, relaunch it on
   `opus` once quota is back, and never on another model. A bare
   `raise it at claude.ai/settings/usage` is account-wide: `cswap` to the next account.
3. **Snapshot the backlog.** `node .claude/skills/orchestrate-tasks/helpers/backlog-snapshot.mjs`
   writes `ready.json` into `$ORCH` and prints: counts by priority, the biggest parents,
   and the P0/P1 leaves. `$ORCH` is `<scratchpad>/orchestrate`; export it.
4. **Measure the disk before you dispatch anything.**
   `bash scripts/scratchpad-reaper.sh --floor 25 "$ORCH"`. Exit 0 dispatches; exit 2 is a
   REFUSAL naming the floor and the measured free space; exit 3 means it could not measure,
   which is also not a green. Do NOT start a campaign on a refusal — reclaim first (§4 step 3, the reaper), then re-run the check and quote both lines.

   This is not hygiene, it is gate honesty. Measured 2026-08-10: a wave host hit
   `ENOSPC: no space left on device` and every Bash call died opening its OWN output file —
   a bare `true` failed. The digest phase ran ZERO commands, three surveyors lost their
   scans. Every gate on that host failed at once with output INDISTINGUISHABLE from a real
   defect, and the wave spent its round debugging code that was fine.
   **The remedy briefed during that incident, `rm -rf /private/tmp/claude-501/*/tasks/*.output`,
   is a PROVED NO-OP** (measured: 0 files matched, `rm` rc=1, free unchanged at 117Mi). Those
   files are the fault's victim — at zero bytes free the harness cannot create one. Never
   brief it again.

5. **Carve six lanes by FILE TREE, not by epic.** A lane is a set of paths plus the
   epics/leaves that live there. Lanes must be fence-disjoint so no two leads edit the
   same file. Registry files that everyone touches (`api/lib/barkpark_web/router.ex`,
   `api/priv/static/openapi*.json`, `api/.sobelow-*`, `CHANGELOG*`) belong to no lane:
   rebase onto `origin/main` immediately before the edit, keep it minimal, merge fast.
   The default carve that fit the 2026-09-01 backlog:

   | lane | fence | seeds |
   |---|---|---|
   | security | `api/lib/barkpark_web/{plugs,controllers}`, `api/lib/barkpark/{auth,tenancy,tokens,shares}` | cross-tenant P0s, `api-read-path-security-sweep`, `enterprise-ready-auth` |
   | gates | `.github/`, `scripts/`, `design/`, `api/test/support`, flaky tests | MAIN-IS-RED rows, `task-018046fbe07a2f0b` (honest gates), `ci-gate-script-integrity-audit` |
   | deploy | `deploy/`, `internal/cloud`, `api/lib/barkpark/fleet`, box ops | `task-fb4fb869490b4213` (69% deploy failures), `dr-backlog-never-started`, disk P0s |
   | console | `api/lib/barkpark_web/cloud*`, `api/lib/barkpark/cloud`, site spawner | `cloud-console-hardening-epic`, `cch-instruments-epic`, `bp-cloud-site-spawner-epic` |
   | cli | `internal/cli`, root Go, `api/lib/barkpark/tasks`, `api/lib/barkpark/plugins/tasks` | `task-c1a8a4080082a966` (phantom drafts), `task-ece47eb3c4ca8d7a`, `task-lifecycle-visibility-epic`, `fix(cli)` rows |
   | studio | `api/lib/barkpark_web/studio*`, `api/lib/barkpark/plugins/{bulldocs,search,media}`, `js/`, `web/` | `studio-space-priority-desk`, `pd-everything-editable`, `search-template-epic-goal`, `task-5c4e993bacb18a58` |

   Re-carve when the snapshot says otherwise. Six lanes is the shape; the fences move.

## 1. Launch — all six in ONE message

Copy `LEAD-BRIEF.md` (next to this file) to `$ORCH/LEAD-BRIEF.md`. For each lane call
`Agent` with `subagent_type: "general-purpose"`, `model: "opus"`, `name: "lead-<lane>"`,
and a prompt of this exact shape — short, because the brief carries the protocol:

```
You are lead-<lane>, one of six team leads in a Barkpark task campaign.
FIRST read $ORCH/LEAD-BRIEF.md in full — it is your operating manual and is binding.
Your lane: <one sentence>.
Your fence (paths you may edit): <list>.
Seed rows (verify before trusting): <ids + one-line titles>.
Repo root: <path> — a SHARED checkout that may be hundreds of commits behind `origin/main`, and
is NOT a reference for what the code says. Never `cat`/`grep` it to orient: those reads succeed
and return a consistent older snapshot with no error. Orient with `git fetch origin main` then
`git show origin/main:<path>`, or from a worktree. Your worktrees go under $ORCH/wt/.
$ORCH = <absolute path>. Your SESSION id: <lane>-s<N> — it is yours alone, never
another session's of this lane. Open your files FIRST and use only what it prints:
  bash .claude/skills/orchestrate-tasks/helpers/session-files.sh open $ORCH/lead-<lane> s<N>
If it prints INHERITED and a predecessor's status file is older than the last line of its pulse
log, your NEXT command is:
  bash .claude/skills/orchestrate-tasks/helpers/lane-state.sh <lane> FRIKKern/barkpark
```

Six leads run concurrently. Do not do lane work yourself while they run.

**Session ids are per SESSION, never per lane** (task-50d7d1a599dd14dd). Mint a fresh
`s<N>` for every launch AND every relaunch — `lead-<lane>-2` is a NEW session, so it gets
`s2`, not `s1`. Two sessions of one lane sharing one set of filenames removed a live row
from a pulse list at 00:35:35Z and rewrote `status.md` wholesale (149 lines -> 94) at
~00:5xZ on 2026-09-07; nothing errored, because every write was legitimate. `session-files.sh
open` hands out `status.<session>.md`, `held.<session>.txt`, `pulse.<session>.log/.pid`,
refuses a path another session's header owns, records every predecessor file's size and
digest, and `session-files.sh verify` reds when one of them moves. `DECISIONS-FROM-MAIN.md`
stays LANE-wide on purpose: you are its only writer and you only ever append.

## 1b. Launching a HEADLESS builder (`claude -p`) — the three lines, never by hand

An in-process `Agent` worker is the default. When a lane instead launches a headless builder,
use the wrapper — never a hand-composed `claude -p` line:

    bash .claude/skills/orchestrate-tasks/helpers/launch-headless-builder.sh \
      --prompt $ORCH/tmp/<lane>-<w>/prompt.md --log $ORCH/tmp/<lane>-<w>/build.log \
      --model opus --worktree $ORCH/wt/<lane>-<slug>
    # when it exits, ALWAYS:
    bash .claude/skills/orchestrate-tasks/helpers/launch-headless-builder.sh \
      --check $ORCH/tmp/<lane>-<w>/build.log --worktree $ORCH/wt/<lane>-<slug>

It exports `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0`. Without that, `nohup claude -p "<prompt>"
--model opus --dangerously-skip-permissions` **terminates its own background tasks after
600 s**, and on this repo an Elixir gate cannot beat that ceiling under load (`mix test` in a
fresh worktree compiles ~75 deps; the campaign puts the box at load 80-100). MEASURED
2026-09-05: five headless builders, five deaths, one cause.

**The signature of a ceiling-kill, because it does not look like one.** The exit is CLEAN —
a calm final line about waiting for a compile, SessionEnd hooks firing normally — so it reads
as a model that ran out of things to say. The tells are: a calm last line, a DIRTY worktree,
and only sometimes the `Background tasks still running after 600s; terminating.` line.
`--check` decides it mechanically and exits 1; an unreadable log or missing worktree is exit 2,
never folded into a green.

**Every builder prompt, headless or in-process, must say:** *COMMIT AND PUSH BEFORE REPORTING
— a pushed branch survives a killed session, an uncommitted worktree does not.* Two of the
five 2026-09-05 deaths reported real progress in their last line and left 14 modified files
uncommitted. And gates run in the FOREGROUND through the machine-wide slot
(`helpers/with-slot.sh`, or the `mix`/`go` PATH wrappers of §2b) — never `&`, never
`run_in_background`: backgrounding a compile is what exposes it to the ceiling at all.

## 2. Coordinate

- **Decisions file.** Every ruling, approval or routing you give a lead ALSO goes into
  `$ORCH/lead-<lane>/DECISIONS-FROM-MAIN.md` (append a dated table row). Measured 2026-09-01: a lead in a
  long turn showed six rows BLOCKED for two hours after eight inbox messages had answered them; the
  file is what it reads at the top of each loop.
- **Inbound.** Leads message you with `SendMessage(to: "main")` for anything that needs
  a decision or another lane; everything else lands in their `status.md`. Arm ONE monitor
  on the status dir so you see milestones without polling by hand:
  `bash .claude/skills/orchestrate-tasks/helpers/lane-status.sh --watch` (emits one line per
  status change; `--once` prints the table).
- **Cross-lane requests** (`REQUEST:` lines in `status.md`): forward with `SendMessage`
  to the owning lead; never edit the other lane's files yourself.
- **Decisions only the user can make** (rotate a live credential, delete data, email a
  third party, waive a security gate): hold ONLY that one task, tell the lead to continue
  on the rest, and put the question in your final message. Never idle a lane on it.
- **A lead returns → same turn: read its report, relaunch a successor `lead-<lane>-2`
  on the lane's next slice.** Landing and relaunching are one motion. The pipeline never
  idles while there is ready work and quota.
- **Round start, step (1), before ANY dispatch: DERIVE the lane's open-PR set.**
  `bash .claude/skills/orchestrate-tasks/helpers/lane-open-prs.sh <branch-prefix>[,<p2>] [held-rows-file]`
  prints every open PR on the lane's branch prefixes (number, draft flag, head sha, created_at,
  the `Task:` trailer) and, per held row, the ledger's own `claim.lease_extension.pr` — then a
  DISPATCH BLOCK naming the rows that already have a PR. Give the successor prompt this output,
  not the predecessor's table. **A handoff table is a SNAPSHOT**: 2026-09-11, lead-api-r9 wrote
  status.md at 06:35Z calling two rows untriaged, its workers opened #17709 (06:55Z) and #17706
  (06:51Z) for exactly those rows, and r9 died on the Fable cap before amending the table. The
  successor dispatched two duplicate workers off that table; one shipped #17716, which
  contradicted the correct PR and had to be closed. Both facts were readable the whole time —
  from GitHub and from the claim lease. Derive the set every round; never inherit it. (A failed
  read prints `CANNOT READ` and exits 3, so an unreadable lane is never mistaken for an idle one;
  `--selftest` runs the parse against a fixture and refuses on an empty one.)
- **Quota death.** A lead that dies on the Opus cap is relaunched on `opus` with the same
  prompt once quota is back (section 5). There is no fallback model.

## 2b. Throttle the machine, not the fleet

Elixir compiles are the real ceiling: 30 workers each compiling `api/` in their own worktree took a
10-core Mac to load 33 and made everything slower. An ADVISORY throttle (`helpers/with-slot.sh`) is
bypassed by half the workers within an hour (measured 2026-09-02: 6 `mix test` processes, 2 slots
held). Install the UNAVOIDABLE one: copy `helpers/mix-slot-wrapper.sh` to `~/.local/bin/mix` and
`helpers/go-slot-wrapper.sh` to `~/.local/bin/go` (that dir precedes Homebrew on PATH; every new
shell picks them up), 3 slots each, `BP_NO_SLOT=1` bypasses, delete the files to disable. Tell the
owner: their own `mix test` waits for a slot too while the campaign runs.

**Disk is the OTHER ceiling, and it lies louder than CPU.** A loaded box gets slower; a full
box makes every gate red at once and nothing in the output says "disk". So: re-run
`bash scripts/scratchpad-reaper.sh --floor 25 "$ORCH"` at the top of every round, before you
dispatch that round's workers, and treat exit 2 the way you treat main-red — hold the fleet, do
not dispatch. At the END of each round, reclaim what the round accrued:

```
bash scripts/scratchpad-reaper.sh --dry-run --root "$ORCH/tmp" --repo <repo>     # read it
bash scripts/scratchpad-reaper.sh --reap --yes-delete --root "$ORCH/tmp" --repo <repo>
```

The reaper skips every REGISTERED git worktree unconditionally and refuses any other checkout
that holds an unpushed commit, an untracked file, a stash, or no remote at all — 17 registered
worktrees were live in the scratch tree during that incident and a single `rm -rf` would have
stranded a lane's build. It sizes every reclaim with `df` before/after and never with `du`:
measured that day, deleting 36 session directories `du` valued at ~33 GB freed UNDER 0.5 GB,
because APFS clones share blocks. A refill rate of ~11 GB/day per project scratchpad is the
baseline this exists to cap; on 2026-09-13 a SINGLE session scratchpad on this box held
7,397,328 entries and grew by 8,983 in five and a half minutes.

## 2c. When main goes red — one owner, one fix, then update-branch

Main red is the orchestrator's, not a lane's: every lane sees green on its own head and nobody
owns the combination (2026-09-02: a REPRODUCTION test from one PR met the fix from another;
main red for 2.5 h, every open PR's required gate red with it). Playbook, in order:

1. **Diagnose by shape, not by lane.** One failing test whose file arrived in one merged PR and
   whose subject a LATER merged PR changed = green-apart-red-together. Flip or reconcile; do not
   investigate as a regression.
2. **Fix from main in a tiny PR** carrying the campaign row as its trailer; cancel the queued
   Elixir runs on campaign PR branches (they will all fail on the same test and they starve the
   fix's own run); cancel the fix's advisory runs too.
3. **Tell every lane to HOLD** (decisions files): a red or cancelled Elixir run right now is not a
   signal.
4. **After the merge: `gh pr update-branch` on every open, non-DIRTY campaign PR.** NEVER
   `gh run rerun` — a rerun re-checks out the run's ORIGINAL merge sha and cannot see the new
   main (34 reruns, 0 useful, measured). DIRTY PRs go back to their lane for a real rebase.
   The main-green watcher does this mechanically; the orchestrator does not remember it at 4 a.m.
5. **Rule broadcast:** a test that asserts a hole is OPEN ships in the same PR as the fix, or
   `@tag :skip` with the row id — never green on its own.

## 2d. CI is the ceiling — measure it before you add lanes

Measured 2026-09-02 on a 30-agent campaign: GitHub executed ~10 JOBS AT ONCE for the repo while
133 runs queued behind them. An Elixir run took 53 min MEDIAN wall clock for ~3 min of job work —
the rest was waiting for a machine. Open→merge was 139 min median, 434 p90. Merge throughput
peaked at 48/hr and that WAS the ceiling: more lanes made the queue longer, not the day faster.

**Measure this on day one**, before deciding how many lanes to run:

    gh run list -R <repo> --status queued  --limit 600 --json databaseId --jq 'length'
    gh run list -R <repo> --status in_progress --limit 60 --json databaseId --jq 'length'
    # then per-job minutes across recent runs of your heaviest workflow

Then look at WHAT runs, not just how much. The same measurement showed only 34% of the heaviest
workflow's minutes were tests; 66% was scaffolding — a path lint that ran on every run and was
never skipped cost more than everything except the test job. Moving advisory and
release-shaped jobs off the per-PR path is free throughput; buying runners to carry scaffolding
is paying for waste.

**Two orchestrator habits that follow from the ceiling:**
- After a main-red fix, update-branch ONLY the PRs at 3/4 or better. Refreshing all of them
  turned a 60-run queue into 368 in one step, ~9 hours at the measured rate, and the PRs that
  were failing their own tests gained nothing from a fresh base.
- Tell lanes to BATCH small same-file fixes. Every PR costs ~10 job slots whether it changes one
  line or fifty, so three one-line PRs cost three times a single PR that closes three rows.

## 2e. Past the CI ceiling, convert builders into thinkers

Once you have measured the ceiling (§2d), lanes beyond it produce queue, not merges. The fix is
not fewer lanes — it is fewer BUILDERS per lane and more of everything that needs no runner:

| CI-capped (≤2 workers/lane) | CI-free (spend the rest here) |
|---|---|
| writing a PR | verifying a filing's premise on origin/main |
| rebasing, re-running | triaging the backlog to a verdict |
| anything that opens a PR | auditing a fence for mirrors / producer-consumer drift |
| | reviewing another lane's open PR by diff |
| | designing a detector, then measuring its false-positive rate |

Measured 2026-09-02: the day's most valuable outputs — a ten-defect craft audit, a
producer/consumer detector with its noise rate, and a 419-row triage that found the "unknown
backlog" was a keyword artefact — all came from workers that never touched CI. Meanwhile the
Mac sat at load 52 with builders waiting on a 10-job pipe.

Run ONE local build throttle, not two: a machine-wide `mix` wrapper on PATH queues every agent;
a second per-lane wrapper on top of it just splits the queue and hides the contention.

## 2f. Cap WIP across the FLEET, not per lane

Per-lane caps do not bound the fleet: 18 lanes x 6 = 108 possible open PRs against ~10 concurrent
CI jobs. Throughput is fixed by the runners, so every PR past the point where the pipe stays full
buys nothing and costs everyone latency — work-in-progress and waiting time move together at a
fixed service rate.

Measured 2026-09-02: 50 ready PRs, ~10 concurrent jobs, open→merge 139 min median / 434 p90.
Set the fleet cap at roughly 3-4x the concurrent-job count, not at what the lanes would like:
3 ready PRs per lane, everything else DRAFT, promote one draft per merge. Exempt a main-red fix,
a CI-diet PR and a P0 — those unblock others, so holding them behind a cap is backwards.

The lever nobody reaches for first is the right one: a lane that is saturated on FILES is idle
anyway (§2e), so the drafts cost nothing real. `gh pr ready --undo <pr>` is free; a nine-hour
queue is not.

## 3. Improve the system — a standing 1-of-5

Every lead keeps one worker slot for **system improvement**: a trap the lane hit while
working (a gate that lies, a `bp` verb that misleads, a doc that sent a worker the wrong
way, a flaky fixture). Each such trap becomes a filed task in the lead's lane, fixed the
same way as any other row, and listed under `System improvements` in the report. The
campaign is judged on those as much as on closes.

## 4. Close the campaign

1. Collect the six reports. Tally in ONE table: tasks closed, PRs merged, PRs open,
   system improvements, blocked-on-user.
2. `bp session log` the tally if a session is open; push every branch; nothing stays local.
3. **Reap the campaign's scratch, AFTER every branch is pushed.** Pushing first is what makes
   the reclaim safe to widen: `--reap` refuses a checkout with unpushed commits, so an unpushed
   branch turns into a SKIP-UNPUSHED line and a tree that never shrinks.
   `bash scripts/scratchpad-reaper.sh --dry-run --root "$ORCH" --repo <repo>`, READ the
   classification, then re-run with `--reap --yes-delete`. Quote the `DF-BEFORE-ROOT` /
   `REAPED … freed_kb=` lines in the final report. Never quote a `du` figure.
4. Final message: the table, the blocked-on-user questions (2 options each, your pick),
   and where each open PR sits. Nothing else.

## Rules that are not optional

- Model on every `Agent` call: leads `opus`, workers `opus` (Opus 5.6). Never inherit, never Haiku, never Fable.
- A worktree per worker: `git worktree add $ORCH/wt/<lane>-<slug> -b <lane>/<slug> origin/main`.
  Never `.claude/worktrees/<generic>` — peers take those over mid-run.
- Commit only your own paths (`git commit -- <paths>`), then `git log -1 --stat` and read
  the file list. A stray file means another writer; repair before pushing.
- Every PR carries `Task: <doc_id>` as a trailer and merges through `scripts/bp-merge.sh`.
- **To hold a PR from the unattended merge sweep, use GitHub's review state — not its title.**
  Request a review on it (the Reviewers box) or leave a *Changes requested* review, and
  `helpers/merge-sweep.sh` refuses it and logs `HELD #<pr>: open review — …`. A pending request
  or an unresolved CHANGES_REQUESTED holds; a later approval or dismissal clears it. The old
  `DO NOT MERGE`/`WIP`/`HOLD` title words still work but fail OPEN — forget the word and the PR
  lands. Doing nothing means the sweep may merge, which is the default it has always had.
- `bp task close <id> <worker> <epoch>` is the LEAD's verb after the merge; a worker
  stamps criteria (`bp task stamp`) and never closes.
- Skip `drafts.*` rows in `bp task ready` — they are unpublished phantoms.
- Never push to a contributor's branch; never open a PR for a peer's stranded work.

## 5. When the fleet dies (quota) — the campaign must survive its agents

Measured 2026-09-02 02:10Z: all 17 leads hit the Opus 5-hour limit within one minute. Design for it:

- **State lives in files, not in agents.** Each lane's `status.<session>.md`, `DECISIONS-FROM-MAIN.md`, `handoff.md`;
  every branch pushed; every PR with its `Task:` trailer. A lead is a cursor over those files.
- **Loops outlive leads.** Keep running from the orchestrator: the campaign-row pulse (18 min), the CI
  advisory sweep (`helpers/ci-advisory-sweep.sh`), and the merge sweep (`helpers/merge-sweep.sh`) —
  squash-merges any campaign PR whose FOUR required checks are green **by head sha and whose base is
  main** (a stacked PR merges into its parent otherwise), never closes ledger rows. Its first pass
  landed 31 reviewed PRs while every lead was down. Read required checks with
  `helpers/pr-required.sh <pr> FRIKKern/barkpark` — **always pass owner/repo as arg 2**; the
  cwd-derived default goes empty whenever the cwd is not the repo (it resets between tool calls),
  and an empty repo made this script print `0/4` at exit 0 for PRs that were at 3/4 (2026-09-02).
  `gh pr checks` renders cancelled/queued as fail. A `CANNOT READ` last line is a REFUSAL, not a
  verdict and not a zero — never fold it into a not-yet count.
- **Write `$ORCH/RESUME.md`** the moment the fleet drops: per lane, the live concerns and the relaunch
  prompt (`lead-<lane>-r`: read brief → status — and when status is older than the predecessor's last
  pulse line, run `helpers/lane-state.sh <lane> FRIKKern/barkpark` FIRST → decisions → merge-sweep.log; RE-CLAIM rows first, the
  leases lapsed; stamp + close what the sweep merged; continue). A relaunch gets a NEW session id and
  its OWN files: it READS its predecessor's `status.<session>.md` and APPENDS its own, never rewrites
  one. Quiet is not dead — on 2026-09-07 the death inference was wrong three times out of three, every
  relaunch resting on an inference from SILENCE, and one of those "dead" leads was alive and mid-work.
- **Notify the owner once** (PushNotification): quota is theirs (`cswap`); relaunch on their word or at
  the reset time. Do not spend the outage idle: sweeps, triage reads, and the resume plan are free.
- **Stand the originals down when you relaunch.** A lead that died on quota is only *paused*: when the
  limit resets, its queued inbox messages and its own background loops wake it, and now two leads
  drive one lane (measured 2026-09-02: the original deploy lead re-instructed a worker 90 min after its
  successor took over). At relaunch, send every original a one-line stand-down (stop loops, no ledger
  writes, no worker instructions, note it in its OWN status file, end turn) in the same message as the
  launches.
