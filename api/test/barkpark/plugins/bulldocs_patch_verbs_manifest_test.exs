defmodule Barkpark.Plugins.BulldocsPatchVerbsManifestTest do
  @moduledoc """
  `bp bulldocs patch` accepts fourteen op verbs and, before this test, named NONE of
  them anywhere a caller could reach: `--help` printed only `{"ops":[…]}`, and
  the capabilities manifest carried no verb string. The CLI is manifest-driven,
  so the help text IS this entry — fixing the manifest fixes both surfaces.

  The verbs are pinned against `Barkpark.Content.Papers.BlockOps`' own dispatch
  rather than a hand-copied list, so a verb added to the server without being
  documented reds here.
  """
  use ExUnit.Case, async: true

  @verbs ~w(append-block insert-after patch-block replace-block remove-block move-block patch-card-body patch-table-cells patch-table-structure place relate unrelate pin-frame turn-into)

  defp patch_entry do
    Barkpark.Plugins.Bulldocs.cli_commands()
    |> Enum.find(&(&1[:id] == "bulldocs.patch"))
  end

  defp file_flag_summary do
    patch_entry()
    |> Map.get(:flags, [])
    |> Enum.find(&(&1[:name] == "file"))
    |> Map.get(:summary)
  end

  test "the manifest entry exists and carries a file flag" do
    entry = patch_entry()

    assert match?(%{}, entry),
           "bulldocs.patch vanished from the capabilities manifest, got #{inspect(entry)}"

    assert is_binary(file_flag_summary())
  end

  test "every accepted op verb is named in the manifest a caller reads" do
    summary = file_flag_summary()

    missing = Enum.reject(@verbs, &String.contains?(summary, &1))

    assert missing == [],
           "these op verbs are accepted by the server but named nowhere a caller can " <>
             "discover them: #{inspect(missing)}. `bp bulldocs patch --help` is rendered " <>
             "from this manifest entry, so an undocumented verb is an undiscoverable one."
  end

  test "the pinned verb list still matches the server's own dispatch" do
    # The authority is BlockOps, not this test. If the server learns another
    # verb, this reds and whoever added it updates the manifest in the same
    # change — which is the whole point of pinning against the source.
    #
    # The scan MUST be open. It used to be a closed alternation over the same
    # six strings as @verbs, which makes `dispatched ⊆ @verbs` a theorem: a
    # seventh verb was invisible to it, so the test could only ever detect
    # REMOVAL of one of the six — the exact opposite of the sentence above.
    #
    # `locate_paper_affected/2` dispatches in two shapes, so both are scanned:
    #   * a literal head — `%{"op" => "append-block", ...}`
    #   * a guard list   — `when kind in ["patch-block", "replace-block"]`
    #
    # Its last clause hands every other op to `BlockOps.LayoutVerbs.locate/2`
    # (the five seam 2 verbs), whose heads have the same two shapes.
    source =
      ~w(lib/barkpark/content/papers/block_ops.ex lib/barkpark/content/papers/block_ops/layout_verbs.ex)
      |> Enum.map_join("\n", &File.read!/1)

    dispatched = dispatch_verbs(source)

    # Floor: an open scan that matches NOTHING must not silently pass.
    assert length(dispatched) >= 6,
           "the dispatch scan found #{inspect(dispatched)} — it stopped matching " <>
             "BlockOps' clause shapes, so this test is no longer checking anything"

    assert dispatched == Enum.sort(@verbs),
           "BlockOps dispatches #{inspect(dispatched)} but this test pins #{inspect(Enum.sort(@verbs))} — " <>
             "reconcile, and update the manifest summary in the same change."
  end

  test "the open scan discovers new dispatch verbs but ignores internal operation labels" do
    source = ~S'''
    defmodule Example do
      # %{"op" => "comment-only"}
      defp dispatch(%{"op" => "future-verb"}), do: %{"op" => "canvas-run"}
      defp dispatch(%{"op" => kind}) when kind in ["another-verb", "third-verb"], do: :ok
    end
    '''

    assert dispatch_verbs(source) == ~w(another-verb future-verb third-verb)
  end

  defp dispatch_verbs(source) do
    # Only clause heads declare accepted operations. Bodies may construct
    # internal validation contexts, which are not public dispatch verbs.
    {_, heads} =
      source
      |> Code.string_to_quoted!()
      |> Macro.prewalk([], fn
        {definition, _, [head, _body]} = node, heads when definition in [:def, :defp] ->
          {node, [Macro.to_string(head) | heads]}

        node, heads ->
          {node, heads}
      end)

    source = Enum.join(heads, "\n")

    literal_verbs =
      ~r/"op" => "([a-z][a-z-]*)"/
      |> Regex.scan(source)
      |> Enum.map(&List.last/1)

    guarded_verbs =
      ~r/kind in \[([^\]]*)\]/
      |> Regex.scan(source)
      |> Enum.map(&List.last/1)
      |> Enum.flat_map(fn list ->
        ~r/"([a-z][a-z-]*)"/ |> Regex.scan(list) |> Enum.map(&List.last/1)
      end)

    (literal_verbs ++ guarded_verbs) |> Enum.uniq() |> Enum.sort()
  end
end
