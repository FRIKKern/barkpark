defmodule Barkpark.PrecheckBuildAsideTest do
  @moduledoc """
  `make precheck` must never delete or overwrite `api/_build/prod`.

  On the prod box `api/_build/prod` is the LIVE build. The old recipe ran
  `rm -rf api/_build/prod` and then compiled in place with `MIX_ENV=prod`, so
  prod had no build until the compile finished, and none at all if it failed.
  `docs/ops/merge-gates.md` recommends `make precheck` as the local gate, so it
  has to be safe to run anywhere.

  The recipe now builds aside with `MIX_BUILD_ROOT=_build_precheck`, the same
  way `scripts/deploy-rebuild.sh` builds in `api/_build_next`. This case reads
  the Makefile's `precheck` recipe and reds if it names `_build` again, or runs
  a `mix` command that would fall back to the default build root
  (`_build/prod` under `MIX_ENV=prod`).

  It rides the required `Elixir gate`. `Makefile` is declared in
  ELIXIR_TEST_ONLY_PATHS in `scripts/elixir-path-escape-check.sh`, so a PR that
  only edits the Makefile still runs this suite.
  """
  use ExUnit.Case, async: true

  @makefile_rel "../../../Makefile"

  @aside "MIX_BUILD_ROOT=_build_precheck"

  @why "`api/_build/prod` is LIVE; precheck must build aside (MIX_BUILD_ROOT=_build_precheck)."

  @must_prove ["MIX_ENV=prod", "mix deps.compile --force", "mix compile --warnings-as-errors"]

  setup_all do
    recipe = @makefile_rel |> Path.expand(__DIR__) |> File.read!() |> precheck_recipe()
    {:ok, recipe: recipe}
  end

  test "the precheck recipe parses and still proves a clean prod compile", %{recipe: recipe} do
    assert recipe != [],
           "found no `precheck:` recipe in #{@makefile_rel}; a guard that " <>
             "reads nothing passes vacuously."

    text = Enum.join(recipe, "\n")

    for needed <- @must_prove do
      assert text =~ needed,
             "precheck no longer contains `#{needed}`; it must stay a clean " <>
               "prod-env compile with warnings as errors, the same as CI."
    end
  end

  test "the precheck recipe never names the live _build root", %{recipe: recipe} do
    hits = Enum.filter(recipe, &Regex.match?(~r/_build(?![\w])/, &1))

    assert hits == [],
           @why <> " Offending line(s):\n" <> Enum.map_join(hits, "\n", &("  " <> &1))
  end

  test "every mix call in precheck runs with the aside build root", %{recipe: recipe} do
    bare = Enum.filter(recipe, &bare_mix?/1)

    assert bare == [],
           @why <>
             " These shell line(s) run mix without MIX_BUILD_ROOT=_build_precheck set " <>
             "first, so mix would build in _build/prod:\n" <>
             Enum.map_join(bare, "\n", &("  " <> &1))
  end

  # A shell line that runs mix before setting the aside root builds in the
  # default root, which is `_build/prod` under MIX_ENV=prod.
  defp bare_mix?(line) do
    case Regex.run(~r/\bmix\s/, line, return: :index) do
      [{at, _}] -> not String.contains?(binary_part(line, 0, at), @aside)
      nil -> false
    end
  end

  # The recipe is the tab-indented block under `precheck:`. Make runs each
  # logical line (backslash continuations joined) in its own shell, so an
  # env var set on one logical line does not reach the next. Joining here
  # makes "set before mix" mean what the shell means.
  defp precheck_recipe(makefile) do
    makefile
    |> String.split("\n")
    |> Enum.drop_while(&(not String.starts_with?(&1, "precheck:")))
    |> Enum.drop(1)
    |> Enum.take_while(&String.starts_with?(&1, "\t"))
    |> Enum.map(&String.trim/1)
    |> Enum.chunk_while(
      "",
      fn line, acc ->
        joined = acc <> line

        if String.ends_with?(joined, "\\") do
          {:cont, String.trim_trailing(joined, "\\") <> " "}
        else
          {:cont, joined, ""}
        end
      end,
      fn
        "" -> {:cont, ""}
        acc -> {:cont, acc, ""}
      end
    )
  end
end
