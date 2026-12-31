defmodule Barkpark.CoupledArtifactsTest do
  @moduledoc """
  THE NAMED TRIGGER for task-0f8776aa215d2d4e.

  A written finding does not fire by itself. `Barkpark.CoupledArtifacts` states
  the rule; this file is what REDS when the rule stops holding. It runs in
  `mix test`, which runs inside the `Elixir gate` — the required context — so a
  PR that breaks the derivation cannot merge on the strength of the prose alone.

  Each test names the specific way the coupling declaration can go wrong:

    * the derivation stops seeing the openapi coupling at all (vacuous green),
    * the derivation stops attributing it to a REQUIRED gate (advisory drift),
    * the rule degenerates into the naive same-string rule and sweeps in
      `docs/cli/fixtures/full-manifest.json`, which has NO producer and which
      doctrine forbids both hand-editing and regenerating,
    * `--check`'s decision function stops reporting a dirty artifact, or starts
      reporting a clean one,
    * PREDICATE 2 (task-c5b0e402137a2d4f) stops seeing a committed pin that a
      workflow-invoked script compares against and offers to re-pin,
    * the pin parser goes UNIFORM — classifying every script the same way,
      which is the signature of a broken instrument rather than a rule.

  THE TWO ARMS RED ON DIFFERENT MUTATIONS, which is the point of having two:
  neutering `@diff_re` reds only the regenerate-then-diff arm; neutering
  `@repin_vocab` reds only the pin-comparison arm. Both were run; see the PR.
  """
  use ExUnit.Case, async: true

  alias Barkpark.CoupledArtifacts

  @repo_root Path.expand("../../..", __DIR__)

  # ONE derivation per module. `derive/1` parses every workflow and script in
  # the repo (about 1.8 s), and the helpers below used to re-run it on every
  # call: about ten derivations per run, 17 s for this module on main run
  # 36775391161. The tree does not change between tests of one run, so every
  # test now reads the one real derivation. The fixtures the mutation arms build
  # are still derived fresh, because they are different inputs.
  setup_all do
    %{derived_couplings: CoupledArtifacts.derive(@repo_root)}
  end

  setup %{derived_couplings: cs} do
    Process.put({__MODULE__, :couplings}, cs)
    :ok
  end

  defp couplings do
    Process.get({__MODULE__, :couplings}) ||
      flunk("the module setup did not hand this test the derivation")
  end

  defp openapi_coupling do
    Enum.find(couplings(), &("docs/openapi.json" in &1.artifacts))
  end

  describe "the derivation sees the coupling this row was filed about" do
    test "docs/openapi.json is derived, with its producer and its REQUIRED gate" do
      c = openapi_coupling()

      refute is_nil(c),
             """
             docs/openapi.json is no longer derived as a coupled generated artifact.
             Either the drift step in .github/workflows/elixir.yml changed shape, or
             the predicate in Barkpark.CoupledArtifacts stopped matching it. Run
             `mix barkpark.coupled` and compare against the step named
             "OpenAPI drift check" in that workflow.
             """

      assert "mix barkpark.openapi" in c.producer,
             "the producer must be NAMED, not implied. got: #{inspect(c.producer)}"

      assert c.producer_dir == "api"
      assert c.workflow == ".github/workflows/elixir.yml"

      assert c.required?,
             """
             The openapi drift check is no longer attributed to a REQUIRED context.
             A coupling behind an advisory check costs a lane a round trip; one
             behind a required check blocks the merge. gates seen: #{inspect(c.gates)}
             required contexts: #{inspect(CoupledArtifacts.required_contexts(@repo_root))}
             """

      assert "Elixir gate" in c.gates
    end

    test "every derived coupling names a producer — an unnamed producer is not actionable" do
      for c <- couplings() do
        assert c.producer != [],
               "coupling at #{c.workflow}:#{c.line} (#{c.step}) derived artifacts " <>
                 "#{inspect(c.artifacts)} with NO producer. A lane told 'this must move' " <>
                 "and not told what writes it will hand-edit it, which is the defect."
      end
    end
  end

  describe "the check reds when the coupling is violated, and only then" do
    setup do
      c = openapi_coupling()
      %{coupling: c}
    end

    test "a dirty artifact after regeneration is a violation naming the artifact", %{
      coupling: c
    } do
      # The dirtiness probe is injected, so this arm tests the DECISION, not the
      # 40-second producer run. The producer run itself is exercised for real by
      # `mix barkpark.coupled --check`.
      dirty_fun = fn ^c -> ["docs/openapi.json"] end

      assert [{^c, ["docs/openapi.json"]}] = CoupledArtifacts.violations([c], dirty_fun)
    end

    test "a clean tree is silent — the check does not red on a legitimate commit", %{
      coupling: c
    } do
      assert [] == CoupledArtifacts.violations([c], fn _ -> [] end)
    end
  end

  # ── PREDICATE 2: the pin comparison (task-c5b0e402137a2d4f) ───────────────

  defp pins, do: Enum.filter(couplings(), &(&1.kind == :pin_comparison))

  defp bindings_pin do
    Enum.find(pins(), &("api/.sobelow-annotation-bindings" in &1.artifacts))
  end

  describe "PREDICATE 2 sees the pin coupling predicate 1 is blind to" do
    test "api/.sobelow-annotation-bindings is derived, with its regen affordance named" do
      c = bindings_pin()

      refute is_nil(c),
             """
             api/.sobelow-annotation-bindings is no longer derived as a coupled
             artifact. It is guarded by api/scripts/sobelow-inline-overlap-check.sh,
             which a step in .github/workflows/security.yml runs, and cured by
             --regen-bindings-pin. Either that script changed shape (it no longer
             reads the pin, no longer writes it, or no longer prints the cure beside
             $0) or the pin predicate stopped matching it.
             derived pins: #{inspect(Enum.flat_map(pins(), & &1.artifacts))}
             """

      assert c.producer == [
               "bash api/scripts/sobelow-inline-overlap-check.sh --regen-bindings-pin"
             ],
             "the AFFORDANCE must be the producer, not the guard. got: #{inspect(c.producer)}"

      assert c.guard == ["bash api/scripts/sobelow-inline-overlap-check.sh"],
             """
             The guard must be the BARE invocation — the command the gate runs.
             A guard carrying --selftest judges a fixture tree, not this one.
             got: #{inspect(c.guard)}
             """

      assert c.workflow == ".github/workflows/security.yml"
      # The overlap check is a step of the one security-gate job since the CI
      # fold (task-71872f03e2739f61); it was the sobelow-inline-overlap job.
      assert c.job == "security-gate"
    end
  end

  describe "PREDICATE 2 goes QUIET on a clean tree" do
    # Runs the real guard script over the checkout: 10.6 s alone, 8.6-9.2 s serial in CI (gh-36528)
    @tag timeout: 120_000
    test "the real guard exits 0 on this checkout, so the pin arm reports nothing" do
      c = bindings_pin()
      [cmd] = c.guard
      [exe | args] = String.split(cmd, ~r/\s+/, trim: true)

      {out, status} =
        System.cmd(exe, args, cd: @repo_root, stderr_to_stdout: true)

      assert status == 0,
             """
             The pin guard reds on a tree with no pending change, which means either
             the pin is genuinely stale (re-pin it, in THIS commit, with
             #{Enum.join(c.producer, " ")} — then READ THE DIFF) or the guard is
             measuring something else. Guard output:
             #{out}
             """

      # The decision function, given that live result, must be silent.
      assert [] == CoupledArtifacts.violations([c], fn _ -> [] end)
    end
  end
end
