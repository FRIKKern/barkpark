defmodule Barkpark.PdsElixirCensusTest do
  @moduledoc """
  The PDS Elixir receipt census (`scripts/pds-elixir-receipt-census.exs`) has had
  exit codes since wave 38 and no job that runs them. This case is that job:
  `api/test/**` rides the already-required `Elixir gate` context, so an ExUnit
  case that shells the census wires the instrument to a required gate without
  touching a single byte of `.github/`.

  ## The honest sentence

  Some of this epic's instruments run under a required gate, on every PR that
  could affect THEM -- not on every PR; and record-parity's harness is HERMETIC
  (zero of its checks read a live ledger row), so it gates the ARM's own logic
  against regression, NOT the epic's record.

  THE FRACTION IS DELIBERATELY NOT WRITTEN HERE. It used to read "3 of 19", which
  was true only until #9380 moved the inventory (the door census enters its own
  denominator by design, and says so). `scripts/pds-door-census.sh --check`
  DERIVES both numbers on every run; a copy of them in this moduledoc is a figure
  with no meter behind it, which is the exact defect this case exists to catch.

  The second half of that sentence is the part that is easy to drop. This door
  is cheap and real, and it is not a claim that the epic's record is checked on
  every merge.

  ## Why `System.cmd` and not `Code.require_file`

  The census is a self-running script: it ends in `main(System.argv())` and
  halts with its own exit code, so requiring it would halt the WHOLE ExUnit
  suite at the census's chosen code. It has to be a subprocess.

  ## Why `--selftest` is NOT gated here

  Leaf-metered it cost ~210 s USER CPU across 33 port-child invocations on the
  PDS-D633/PDS-D625 run -- illustrative, that run only; the census now DERIVES the
  floor on its output's one volatile line -- the MULTIPLIER counted off its own
  selftest case table (the cases whose corpus is the live tree), not typed, and
  guarded by SELFTEST-FLOOR-MULTIPLIER -- so re-read it there rather than quoting
  this paragraph. A `9` sat in this sentence while that count had grown past
  thirty, which is the drift the counting removes. Either way `--selftest` is
  disqualified on price, not on merit. The arms below buy the same thing the
  selftest's cheap arms buy: the census runs, it can red — twice, on two different
  arms — and it refuses garbage ARGV.

  THE PRICE MOVED WHEN THE FOURTH ARM LANDED, AND THE OLD FIGURE IS NOT REUSED.
  `28,09 s / 28,31 s of CPU per rider run` was metered over TWO trials of THREE
  arms and does not describe four. What was measured here (wave 47, ExUnit's own
  `Finished in` line, one trial each, wall not CPU): 28,9 s for the three arms,
  42,0 s for the four. The added arm is one more full census run over `api/lib`.
  Re-meter before quoting either number for anything else.

  AND BOTH FIGURES DESCRIBE ARMS RUN ONE AFTER ANOTHER, which stopped being how
  this case runs. NOR IS "four arms, all of them, concurrently" a description of
  today's run either, which is what this sentence said until the gate below
  landed: the case now declares SIX arms, spawns them from `setup_all` together,
  and spawns only FOUR of the six on a pull request whose diff does not reach the
  census (see "## THE TWO MUTANT ARMS ARE GATED" below). The two figures above
  are kept because they are what the serial three- and four-arm shapes actually
  cost and they are the baseline the later changes are measured against — they
  are not a description of today's run.

  ## CONCURRENCY WAS NOT THE LEVER, AND SAYING SO IS THE POINT

  Spawning the four arms together bought NOTHING on the CI runner and the wave-47
  prose above does not say so. THE MEASUREMENT, NOT A STORY ABOUT CORE COUNTS: the
  arms are CPU-bound and `ubuntu-latest` has few cores to spare, but this file does
  not know how many and does not claim to — what it knows is that the gap did not
  move. Measured on main by the team lead with `scripts/ci-log-gap-census.sh`, the
  module's silent gap in the required Test job's log read 38,1 s BEFORE the
  concurrency change (run 33720395852) and 38,1 s / 39,5 s AFTER it (runs
  33739945118 / 33768348712). A wall-clock win on a machine with cores to spare is
  not a win on the machine that runs the gate.

  THE LEVER WAS THE CENSUS'S OWN PRICE. `report_depth_sweep/2` and the LiveView
  depth sweep each answered the same reachability question at 12 budgets by
  re-walking the call graph from scratch 12 times; 11 of those 12 walks were
  re-derivations of a walk already taken. `bfs_budgets/3` in the census now reads
  every budget off ONE walk (see the comment above it, and the 0-1 queue rule that
  makes the reduction exact rather than approximate).

  METERED IN PAIRS, BECAUSE ON THIS BOX AN UNPAIRED FIGURE IS A FIGURE ABOUT THE
  NEIGHBOURS. load1 swung 16 to 95 over the session; the very first wall pair taken
  here read 144 s before / 175 s AFTER — the change "made it slower" — because the
  after-run raced a dependency compile. Everything below alternates A/B/A/B so the
  drift lands on both sides. Whole module, four arms, OS user CPU summed
  (`/usr/bin/time -p`, one arm at a time): 76,44 s -> 45,97 s, ratio 0,60. The
  census's own in-BEAM `user cpu` line over three paired trials: 0,709 / 0,583 /
  0,517. The whole process under `+S 1:1 +sbwt none` (one scheduler, no busy wait)
  over two paired trials: 0,508 / 0,632. Six pairs, three meters, 0,51-0,71,
  centred on ~0,60 — about 40 percent off the module's CPU. THE CONTROL IS THE ARGV
  ARM: this change cannot touch it (it refuses before any census work), and its own
  figure moved 6,17 -> 3,55 s on pure noise, which is how much of any single number
  here is load.

  THIS MODULE, BY ExUnit'S OWN `Finished in`, paired, warm build, load1 18-23:
  58,7 -> 29,4 s and 52,3 -> 30,3 s. That halving is a TEN-CORE box, where the four
  concurrent arms do have cores to run on; do not carry it to CI. `--slowest 5` is
  BLIND to all of it and saying so is the point: every one of the four tests reports
  0,0-104 ms because the whole price is in `setup_all`, which ExUnit attributes to
  no test at all. The module's price is `Finished in`, never the slowest list.

  WHAT IT DID NOT BUY: the census still prints exactly what it printed. The whole
  api/lib census output is BYTE-IDENTICAL before and after, save the census's own
  `user cpu` line, which it labels THE ONE VOLATILE LINE itself.

  AND THE CI FIGURE IS NOT MEASURED HERE. This module's gap on a main run can only
  be read off a main run's Test log; a local box cannot produce it. The command is
  `bash scripts/ci-log-gap-census.sh <Test job log>` against the first green main
  run after this merges.

  ## THE PRICE AGAIN, 2026-12-11 (gh-36528)

  CI read this module at 291 s (12-03/04) and 342 s (12-10), the slowest in the
  suite by 4x. A sampling profile of one plain arm put 42 % of it in the census's
  call-graph walk, 14 % in building the same label string for the same def again,
  10 % in rebuilding one module-to-file map per exclusion row, and 22 % in
  compiling the script itself, which every arm pays. The census now memoises the
  label, never queues a child the walk has already seen, builds the map once, and
  skips the Erlang optimiser (`@compile [:no_ssa_opt]`, measured in the census).
  The arms, the assertions and the files they read are unchanged.

  Local, one run each, `mix test <this file> --slowest 5` at 4 schedulers on a
  shared Mac, load1 18-26: 237,2 s before, 133,1 s after. The ARGV arms went
  11,6 / 11,0 s -> 4,0 / 3,3 s. All four full arms printed byte-identical output
  before and after, save the census's own `user cpu` line. As above, the CI
  figure is read off the first green main run, not here.

  ## THE TWO MUTANT ARMS ARE GATED ON THE MERGE-BASE DIFF

  The plain census arm reads the LIVE corpus, so any PR can move it and it runs
  on every PR. The two one-token MUTANT arms (`FAIL  CLASSIFICATION-TOTAL`,
  `FAIL  D448-DRIFT-REFUSES`) read only the census's own logic: they prove the
  instrument CAN red, and that proof is re-earned exactly when the instrument
  moves. So on a `pull_request` whose changed set against the merge-base touches
  none of `scripts/pds-*census*`, this file, or
  `api/test/support/pds_census_mutant_gate.ex`, those two arms are NOT spawned —
  and `setup_all` PRINTS one line naming the rule and the merge-base sha, and
  each gated test prints its own NOT RUN line and asserts that line's shape. A
  skip that printed nothing would be the silent green this whole case exists to
  refuse. Every other state RUNS: push to main, an unreadable `HEAD^1`, a failed
  `git diff`, an empty changed set. `Barkpark.PdsCensusMutantGate` holds the
  decision and its own test file proves both directions.

  ## Why the assertions are on prose, never on numbers

  `CENSUS OK` and `FAIL  CLASSIFICATION-TOTAL` are the census's own verdict
  sentences. The site/shape counts (16/74/91 today) move whenever the corpus
  moves, which is the most likely innocent reason for this case to red — so
  they are not asserted on (`pds-w28-census-check-count-citations-stale`).

  ## Why the fail-demo runs with `cd: root`

  The corpus glob is CWD-relative, so a mutant executed from its own tmp dir
  censuses an EMPTY tree. This comment used to say that exits 0 — "a vacuous
  green dressed as a fail-demo." BY RUN it exits 2:

      REFUSED: TRUNCATED CORPUS
        corpus is EMPTY — nothing to census
      The census does not report zeros it cannot stand behind. Exit 2.

  `cd: root` is STILL load-bearing — this test asserts `rc == 1`, and 2 is not 1,
  so a tmp-dir mutant reds here either way — but the failure mode it was guarding
  against stopped existing when the census grew its empty-corpus guard, and the
  comment did not notice. A rationale that outlives the behaviour it cites is the
  same defect as a price that outlives its meter.

  `async: false`: each arm shells a subprocess that walks the whole `api/lib`
  tree; it has no business racing the async lane.
  """
  use ExUnit.Case, async: false

  # MEASURED, not guessed (`/usr/bin/time -p` around a shell, 2 trials, load1
  # stamped 1,70 → 1,97): the arms run 12,12 / 12,07 s wall (plain), 13,70 /
  # 11,77 s (mutant) and 2,95 / 3,20 s (refusal). On THIS host at THAT load no arm
  # comes near ExUnit's 60 s default — so this timeout is HEADROOM for a loaded CI
  # runner, not a measured necessity, and saying so is the point. Earlier prose
  # here claimed "~23 s wall per arm", and a wave-46 brief claimed a 73,91 s mutant
  # arm; both are refuted by the run above. Re-meter before quoting either.
  # (api/config/test.exs's 45_000 is the DB checkout timeout — a different thing.)
  @moduletag timeout: 600_000

  # The "../../../scripts/…" STRING LITERAL is load-bearing, not cosmetic:
  # scripts/elixir-path-escape-check.sh resolves exactly these literals to build
  # the path set elixir.yml dispatches on. Without it (and its matching
  # ELIXIR_TEST_ONLY_PATHS entry) a PR touching ONLY the census would compute
  # changes.outputs.test == 'false', mix-test would be LEGITIMATELY skipped, and
  # the instrument's own guard would not run on the very PR that changed it.
  # That is not hypothetical: #9290 and #9292 each published `Test (Elixir
  # 1.18.1 / OTP 27.0) :: skipped` for exactly this reason.
  @census_rel "../../../scripts/pds-elixir-receipt-census.exs"

  # A ONE-TOKEN mutant: `tl/1` drops a single classified site, so the emitted
  # population no longer equals classified + unclassified and the census's own
  # CLASSIFICATION-TOTAL check reds. Everything else in the run is untouched.
  @mutant_from "classified = Enum.map(routed" <> ", &classify(&1, index))"
  @mutant_to "classified = tl(Enum.map(routed, &classify(&1, index)))"

  # THE SECOND MUTANT (PDS-D678, wave 47). Until this wave the census printed
  # `DRIFT vs PDS-D448 (advisory — printed, never enforced)` with FIVE of its
  # eight population rows drifted, on every run, at exit 0. Those rows were
  # re-derived by run and the block is now ARMED (`D448-DRIFT-REFUSES`), so this
  # arm rides the required Elixir gate for the same reason the one above does:
  # an enforcement nothing executes is the shape this case exists to refuse.
  # ONE TOKEN, ON THE RECORDED SIDE: the mutation moves the committed BASELINE,
  # never the tree, so it cannot be confused with an honest lens correction.
  #
  # AND THE TOKEN IS DERIVED FROM THE SOURCE, NEVER TRANSCRIBED. This arm shipped
  # `@baseline_from "unrouted: 23"` with a matching `derived 23` assertion below --
  # a bucket count, in the file whose own "Why the assertions are on prose, never
  # on numbers" section forbids exactly that, ON THE REQUIRED ELIXIR GATE. The
  # census's `textual` row moved 104 -> 106 -> 108 in three waves, every move an
  # honest re-derivation; the day `unrouted` does the same, a pinned literal here
  # reds MAIN and accuses a PR whose bytes never touched the census. See
  # `baseline_perturbation/1` below: it reads today's figure out of @rederived and
  # perturbs it by one, so the arm is always exactly one off whatever the tree
  # currently says and can only ever red for the reason it was written for.

  # ## Why the arms run in setup_all, CONCURRENTLY (and why two may not run)
  #
  # Each arm is one `elixir` subprocess walking the whole `api/lib` corpus, and
  # nothing about any arm depends on another. Run one after another they cost
  # ~22 s each and, because a subprocess prints nothing while it works, they
  # showed up as the three largest silent gaps in the required Elixir gate's log
  # — 22,7 + 21,9 + 17,8 s, 62,4 s of the run's 111,6 s of >= 10 s gaps
  # (task-18f209f185f5b3f1). They are now spawned TOGETHER here and awaited, so
  # the module costs one arm's wall clock instead of four.
  #
  # AND THAT PARAGRAPH IS TRUE ONLY OF A MACHINE WITH FOUR CORES TO SPARE. The
  # arms are CPU-bound and the CI runner has no such cores going spare, so the
  # gate's measured gap did not move at all when they were made concurrent
  # (38,1 s before, 38,1 / 39,5 s after — figures and runs in the moduledoc's
  # "CONCURRENCY WAS NOT THE LEVER" section). The concurrency is KEPT because it
  # costs nothing and helps a developer's laptop; it is not the reason this
  # module got cheaper.
  #
  # WHAT THIS DOES NOT CHANGE: every arm still runs, over the live corpus, from
  # the root, as its own subprocess, and every assertion below still reads that
  # arm's own rc and output. The mutation anchors are still checked for
  # exactly-one occurrence, and that check still fails IN THE ARM'S OWN TEST —
  # `occurrences` is computed here as data and asserted there, so an anchor that
  # drifts still names the arm it broke rather than collapsing all four into one
  # setup_all error.
  #
  # AND TWO OF THEM ARE GATED. `Barkpark.PdsCensusMutantGate.decide/1` answers
  # whether this diff reaches the census; on `:skip` the `classification` and
  # `baseline` arms are never spawned and the reason line — which carries the
  # merge-base sha — is printed here and re-printed, and asserted on, by each
  # gated test. The gate fails toward RUN on every unreadable git state.
  #
  # `async: false` still holds: concurrent corpus walks have no business racing
  # the async lane either.
  setup_all do
    census = Path.expand(@census_rel, __DIR__)

    unless File.regular?(census) do
      flunk(
        "the gate is pointed at nothing: #{census} does not exist. " <>
          "Do not skip this test — a skip here is D26 (green fixtures executed by nothing). " <>
          "Fix the path or delete the instrument, but never both quietly."
      )
    end

    elixir =
      System.find_executable("elixir") ||
        flunk(
          "the gate is pointed at nothing: no `elixir` executable on PATH, so the receipt " <>
            "census cannot be run. Failing loud rather than skipping."
        )

    root = Path.expand("../../..", __DIR__)
    source = File.read!(census)

    {baseline_from, baseline_to, derived, mutated} = baseline_perturbation(source)

    dir =
      Path.join(
        System.tmp_dir!(),
        "pds-elixir-census-mutants-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    # rc/out for every arm, gathered two at a time. `plain` and `unknown_flag` run
    # the committed census; `classification` and `baseline` each run a one-token
    # mutant written outside the tree and executed FROM THE ROOT (`cd: root` is
    # load-bearing — the corpus glob is CWD-relative and a tmp-dir mutant
    # censuses an empty tree, exiting 2 REFUSED: TRUNCATED CORPUS).
    always = [
      plain: fn -> System.cmd(elixir, [census], cd: root, stderr_to_stdout: true) end,
      unknown_flag: fn ->
        System.cmd(elixir, [census, "--not-a-real-flag"], cd: root, stderr_to_stdout: true)
      end,
      # THE DISPOSITION REGEN AFFORDANCE, ON THE SAME REQUIRED GATE. `--routed-rows`
      # prints paste-ready @routed_excluded rows for every undisposed member and NEVER
      # writes a file. Two arms, and only one of them is a full corpus walk: the typo arm
      # refuses in parse_args/3 and exits before the glob, so it costs milliseconds.
      routed_rows: fn ->
        System.cmd(elixir, [census, "--routed-rows"], cd: root, stderr_to_stdout: true)
      end,
      routed_rows_typo: fn ->
        System.cmd(elixir, [census, "--routed-row"], cd: root, stderr_to_stdout: true)
      end
    ]

    # THE TWO EXPENSIVE MUTANT ARMS. Each is a second full `api/lib` AST walk and
    # each proves only that the census CAN red, so they are spawned only when the
    # diff reaches the instrument.
    mutants = [
      classification: fn ->
        mutant = write_mutant(dir, "classification", source, @mutant_from, @mutant_to)
        System.cmd(elixir, [mutant], cd: root, stderr_to_stdout: true)
      end,
      baseline: fn ->
        mutant = write_mutant(dir, "baseline", source, baseline_from, baseline_to)
        System.cmd(elixir, [mutant], cd: root, stderr_to_stdout: true)
      end
    ]

    gate = Barkpark.PdsCensusMutantGate.decide(root: root)
    {gate_decision, gate_line} = gate

    # PRINTED, ALWAYS, ON BOTH BRANCHES. A gate whose skip is inferable only from
    # a wall-clock difference is a gate nobody can audit.
    IO.puts("\n[PdsElixirCensusTest] " <> gate_line)

    arms = if gate_decision == :skip, do: always, else: always ++ mutants

    # Two arms at a time, never all of them: each full arm is a VM of its own
    # holding ~3.8 GB on CI, and four at once took a 16 GB runner down
    # (task-6d4727b7cff1f2bd; the measurements are on PdsCensusMutantGate).
    results = Barkpark.PdsCensusMutantGate.run_arms(arms)

    {
      :ok,
      # THE BYTES AS THEY WERE BEFORE ANY ARM RAN. Read above, at the top of setup_all,
      # strictly before the four arms are spawned — which is what lets the --routed-rows
      # test compare the file against its own pre-run state and call the flag write-free.
      census: census,
      source: source,
      elixir: elixir,
      root: root,
      runs: results,
      mutant_gate: gate,
      anchors: %{
        classification: occurrences(source, @mutant_from),
        baseline: occurrences(source, baseline_from)
      },
      baseline: %{from: baseline_from, derived: derived, mutated: mutated}
    }
  end

  test "the receipt census runs GREEN over the live corpus", ctx do
    {out, rc} = ctx.runs.plain

    assert rc == 0, "expected `elixir #{@census_rel}` (no flag) to exit 0, got #{rc}:\n#{out}"

    assert out =~ "CENSUS OK",
           "the census exited 0 without printing its own green verdict — an exit code alone is " <>
             "not a receipt (the epic's law since wave 22). Output:\n#{out}"
  end

  # THE HYPOTHESIS COLUMN'S TWO ARMS, READ OFF THE PLAIN RUN — no new subprocess, so this
  # door is free. It asserts the PASS lines AND the tripwire's refusal by name: the arm
  # that matters here is a REFUSAL, and "the tripwire did not fire" reads identically
  # whether it was refused or was never reached at all (a control says nothing about the
  # precondition). Both sentences are required, so the precondition is asserted too.
  test "RESPONSE-CARRIES-THE-READ is armed and REFUSES its own tripwire", ctx do
    {out, rc} = ctx.runs.plain

    assert rc == 0, out

    assert out =~ "PASS  RESPONSE-CARRIES-THE-READ-PINNED",
           "the hypothesis arm is not in the integrity block at all, or it went red. A " <>
             "hypothesis column nobody can see arm is a column nobody knows is asleep.\n#{out}"

    assert out =~ "PASS  RESPONSE-CARRIES-READ-REFUSES-CAPTURE",
           "the tripwire arm is missing or red. An arm that fires on a runtime-configured " <>
             "capture is matching SYNTAX rather than evidence and must not ship.\n#{out}"

    # THE ANCHOR CARRIES A LINE, SO A MOVE OF THE SITE IS A CHANGE HERE. It moved
    # 65 -> 92 when `status/2` grew the workspace-membership fence: the call is now
    # `status_fun().(filter)` over a `filter` keyword list built above it, which is
    # more lines before the same call. The census still PRINTS `status_fun().()` —
    # it names the runtime capture it refuses to resolve, not the argument list — so
    # only the line number moved. RE-DERIVED, not guessed: `elixir
    # scripts/pds-elixir-receipt-census.exs` from the repo root, read off its
    # "THE CAPTURE REFUSALS, NAMED IN FULL" block.
    assert out =~
             "barkpark/plugins/github/web/github_status_controller.ex:92  health: status_fun().()",
           "the tripwire site was never REACHED by this run, so the refusal above is a control " <>
             "over an absent site and proves nothing. Re-derive the anchor before editing " <>
             "this assertion away.\n#{out}"

    refute out =~ "HYPOTHESIS  barkpark/plugins/github/web/github_status_controller.ex",
           "the arm emitted a HYPOTHESIS for the tripwire — the one site it must leave " <>
             "UNJUDGED.\n#{out}"
  end

  # THE AFFORDANCE IS A PROPOSAL, AND THE NEGATIVE HALF IS THE ONE THAT MATTERS. The run
  # must print the three proposal sections and must NOT print any sentence claiming it
  # edited the census — the point of the flag is that a HUMAN decides the class.
  test "--routed-rows emits a PASTE-READY proposal and never writes the file", ctx do
    {out, rc} = ctx.runs.routed_rows

    assert rc == 0, "expected `--routed-rows` over a green tree to exit 0, got #{rc}:\n#{out}"

    assert out =~
             "PASTE-READY @routed_excluded PROPOSAL (--routed-rows) — A PROPOSAL, NEVER A WRITE",
           out

    for section <- ["ADD ", "DELETE ", "RE-CLASS "] do
      assert out =~ section,
             "the proposal is missing its #{section}section — all three directions are " <>
               "emitted on every run, including the zeroes, so a reader never has to " <>
               "wonder whether a direction was checked.\n#{out}"
    end

    assert File.read!(ctx.census) == ctx.source,
           "the census script CHANGED while `--routed-rows` ran. The flag emits a PROPOSAL " <>
             "and must never write @routed_excluded: a flag that edits the table in place " <>
             "launders an arrival into an exclusion with no human ruling attached, which is " <>
             "the false compliance PDS-D469 demoted static shapes for. (`ctx.source` was read " <>
             "in setup_all BEFORE any arm was spawned, so this comparison is against the " <>
             "pre-run bytes, not against itself.)"

    assert out =~ "CENSUS OK", out
  end

  test "--routed-rows is on the STRICT ARGV list: an adjacent misspelling exits 2", ctx do
    {out, rc} = ctx.runs.routed_rows_typo

    assert rc == 2,
           "expected `--routed-row` (one character short of the real flag) to REFUSE at exit " <>
             "2, got #{rc}. A swallowed near-miss prints the ordinary census and reads as " <>
             "'the affordance found nothing', which is the worst answer this flag could " <>
             "give.\n#{out}"

    assert out =~ "REFUSED: UNKNOWN ARGUMENT", out
    assert out =~ ~s(unknown argument "--routed-row"), out
    assert out =~ "--routed-rows", out
  end

  test "the gate CAN red: a one-token mutant exits 1 with FAIL  CLASSIFICATION-TOTAL", ctx do
    if skipped?(ctx, "classification") do
      :ok
    else
      classification_mutant_reds(ctx)
    end
  end

  defp classification_mutant_reds(ctx) do
    assert_single_anchor(ctx.anchors.classification, @mutant_from)

    {out, rc} = ctx.runs.classification

    assert rc == 1,
           "a mutated census exited #{rc}; the census cannot distinguish a site that fell out " <>
             "of the taxonomy from one that did not, which makes the green above vacuous.\n#{out}"

    assert out =~ "FAIL  CLASSIFICATION-TOTAL",
           "the mutant exited 1 without printing FAIL  CLASSIFICATION-TOTAL — the exit code " <>
             "did not descend from the check. Output:\n#{out}"

    assert out =~ "fell out of the taxonomy entirely",
           "the mutant reded without the prose that says WHY — a verdict line with no reason " <>
             "is the shape this epic exists to stop. Output:\n#{out}"
  end

  test "the population baseline REFUSES: a perturbed literal exits 1 with FAIL  D448-DRIFT-REFUSES",
       ctx do
    if skipped?(ctx, "baseline") do
      :ok
    else
      baseline_mutant_refuses(ctx)
    end
  end

  defp baseline_mutant_refuses(ctx) do
    assert_single_anchor(ctx.anchors.baseline, ctx.baseline.from)

    {out, rc} = ctx.runs.baseline

    assert rc == 1,
           "a census whose committed population baseline no longer matches the tree exited #{rc}. " <>
             "That is the pre-wave-47 behaviour: five of eight rows printed DRIFT at exit 0 for " <>
             "four waves, which is a gate whose green costs nothing.\n#{out}"

    assert out =~ "FAIL  D448-DRIFT-REFUSES",
           "the mutant exited 1 without naming the arm — the exit code did not descend from the " <>
             "baseline check. Output:\n#{out}"

    assert out =~ "unrouted baseline #{ctx.baseline.mutated} derived #{ctx.baseline.derived}",
           "the refusal named no row and no pair of numbers. A verdict that does not say WHICH " <>
             "population moved cannot be repaired by re-derivation. Expected the pair " <>
             "#{ctx.baseline.mutated}/#{ctx.baseline.derived}, both READ OUT OF the census source " <>
             "rather than typed here. Output:\n#{out}"

    assert out =~ "RE-DERIVE, never re-type",
           "the refusal shipped without the repair instruction, so the cheapest fix a reader can " <>
             "see is editing the literal until it matches — the defect, wearing the guard's " <>
             "name. Output:\n#{out}"
  end

  test "the census REFUSES an unknown flag — ARGV-STRICT, not a shrug", ctx do
    {out, rc} = ctx.runs.unknown_flag

    assert rc == 2,
           "expected the census to REFUSE an unknown flag with exit 2, got #{rc}. A census that " <>
             "swallows ARGV is a census measuring something nobody asked for.\n#{out}"

    assert out =~ "REFUSED: UNKNOWN ARGUMENT", out
    assert out =~ "unknown argument", out
  end

  # THE SKIP, MADE LOUD AND CHECKED. Returns true when this arm was gated out,
  # and on that branch it still ASSERTS: the reason line must carry the gate's own
  # prefix and a merge-base sha, so a reader can re-derive the verdict with one
  # `git diff` instead of trusting a green. A `true` returned without those two
  # assertions would be the silent green this case refuses.
  defp skipped?(ctx, arm) do
    case ctx.mutant_gate do
      {:skip, line} ->
        IO.puts("[PdsElixirCensusTest] #{arm} mutant arm NOT RUN — #{line}")

        assert String.starts_with?(line, Barkpark.PdsCensusMutantGate.skip_prefix()),
               "the gate skipped an arm with a line that does not announce itself as a skip: " <>
                 inspect(line)

        assert line =~ ~r/merge-base [0-9a-f]{7,40}\b/,
               "the skip line names no merge-base sha, so the verdict is unattributable and " <>
                 "cannot be reproduced: " <> inspect(line)

        refute Map.has_key?(ctx.runs, String.to_atom(arm)),
               "the gate said SKIP but the #{arm} arm was spawned anyway — the printed reason " <>
                 "and the work done disagree, and the printed one is the lie."

        true

      {:run, _line} ->
        assert Map.has_key?(ctx.runs, String.to_atom(arm)),
               "the gate said RUN but the #{arm} arm is absent from the results."

        false
    end
  end

  # THE EXACTLY-ONCE GUARD, unchanged in force and moved in place. It is the same
  # guard the census's own selftest applies to every mutation anchor: at 0 the
  # fail-demo proves nothing, above 1 the mutant rewrites a site nobody reasoned
  # about. It is asserted HERE, in the arm's own test, so a drifted anchor names
  # the arm it broke — the count itself is taken once in setup_all.
  defp assert_single_anchor(count, anchor) do
    assert count == 1,
           "the mutation anchor #{inspect(anchor)} occurs #{count}x in the census " <>
             "(expected exactly 1). At 0 this fail-demo proves nothing; above 1 the mutant " <>
             "would rewrite a site this demo never reasoned about. Re-anchor it on a live " <>
             "single-occurrence site rather than deleting the demo."
  end

  defp occurrences(source, anchor), do: length(String.split(source, anchor)) - 1

  # ONE ANCHORED EDIT, WRITTEN OUTSIDE THE TREE. Each mutant gets its own file so
  # the concurrent arms cannot overwrite one another's source.
  defp write_mutant(dir, name, source, from, to) do
    path = Path.join(dir, "#{name}-pds-elixir-receipt-census.exs")
    File.write!(path, String.replace(source, from, to, global: false))
    path
  end

  # WHAT THE BASELINE ARM PERTURBS, READ OUT OF THE CENSUS RATHER THAN TYPED HERE.
  # Returns the anchor pair for the mutant plus both sides of the comparison the
  # census must then print, so the assertion above names a row and a pair of
  # numbers without this file ever transcribing one. An honest re-derivation of
  # @rederived.unrouted moves all four together and this arm does not notice.
  defp baseline_perturbation(source) do
    case Regex.run(~r/@rederived\s+%\{.*?unrouted:\s*(\d+)/s, source) do
      [_, n] ->
        derived = String.to_integer(n)
        {"unrouted: #{derived}", "unrouted: #{derived + 1}", derived, derived + 1}

      nil ->
        flunk(
          "could not read @rederived.unrouted out of the census source. This arm perturbs that " <>
            "literal; if the attribute was renamed or the key removed, RE-POINT the derivation " <>
            "rather than pinning a number back into this file -- a pinned number is what this " <>
            "arm was repaired to stop carrying."
        )
    end
  end
end
