defmodule Barkpark.PrecheckBuildAsideTest do
  @moduledoc """
  `make precheck` must never delete or overwrite `api/_build/prod`.

  On the prod box `api/_build/prod` is the LIVE build. The old recipe ran
  `rm -rf api/_build/prod` and then compiled in place with `MIX_ENV=prod`, so
  prod had no build until the compile finished, and none at all if it failed.
  `docs/ops/merge-gates.md` recommends `make precheck` as the local gate, so it
  has to be safe to run anywhere.

  The recipe now builds aside in a fresh per-run `api/_build_precheck.XXXXXX`
  (`mktemp`, exported as `MIX_BUILD_ROOT`), the same idea as
  `scripts/deploy-rebuild.sh` building in `api/_build_next`. A per-run root
  means two concurrent prechecks never wipe each other's build. This case reads
  the Makefile's `precheck` recipe and reds if it names `_build` again, runs any
  `mix` command before both `unset MIX_BUILD_PATH` and the aside root are in
  effect (an inherited `MIX_BUILD_PATH` overrides `MIX_BUILD_ROOT`), or ever
  unsets `MIX_BUILD_ROOT` or sets `MIX_BUILD_PATH`. Either would make mix fall
  back to the default build root (`_build/prod` under `MIX_ENV=prod`).

  It rides the required `Elixir gate`. `Makefile` is declared in
  ELIXIR_TEST_ONLY_PATHS in `scripts/elixir-path-escape-check.sh`, so a PR that
  only edits the Makefile still runs this suite.
  """
  use ExUnit.Case, async: true

  @makefile_rel "../../../Makefile"

  @mktemp "mktemp -d _build_precheck.XXXXXX"

  @aside ~s(MIX_BUILD_ROOT="$$d")

  @unset_path "unset MIX_BUILD_PATH"

  @forbidden ["unset MIX_BUILD_ROOT", "MIX_BUILD_PATH="]

  @why "`api/_build/prod` is LIVE; precheck must build aside (per-run MIX_BUILD_ROOT)."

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

    for needed <- [@mktemp | @must_prove] do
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
             " These shell line(s) run mix before both `#{@unset_path}` and " <>
             "`#{@aside}` are set, so mix could build in _build/prod:\n" <>
             Enum.map_join(bare, "\n", &("  " <> &1))
  end

  test "precheck never undoes the aside build root", %{recipe: recipe} do
    hits =
      for line <- recipe, bad <- @forbidden, String.contains?(line, bad), do: {bad, line}

    assert hits == [],
           @why <>
             " Unsetting MIX_BUILD_ROOT or setting MIX_BUILD_PATH sends mix back " <>
             "to the default root:\n" <>
             Enum.map_join(hits, "\n", fn {bad, line} -> "  `#{bad}` in: " <> line end)
  end

  # A shell line that runs mix (any occurrence, not just the first) before the
  # aside root is set and MIX_BUILD_PATH is cleared builds in the default
  # root, which is `_build/prod` under MIX_ENV=prod.
  defp bare_mix?(line) do
    ~r/\bmix\s/
    |> Regex.scan(line, return: :index)
    |> Enum.any?(fn [{at, _}] ->
      before = binary_part(line, 0, at)
      not (String.contains?(before, @aside) and String.contains?(before, @unset_path))
    end)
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
