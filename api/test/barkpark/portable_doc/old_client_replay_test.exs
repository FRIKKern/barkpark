defmodule Barkpark.PortableDoc.OldClientReplayTest do
  @moduledoc """
  task-bd639a133641c5c3 (R2.2): an editor still open on an older contract keeps
  saving. Each fixture under `test/fixtures/portable_doc/old_client_replay/` is
  what one contract's editor tree sent for the same synthetic edits, recorded by
  `api/assets/paper-editor/scripts/record-replay.mjs` from that tree's source at
  the commit the fixture names. Every batch must apply through today's `Patch`
  or the canvas's batch write, and land as the client believed it did.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content
  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.PortableDoc.Patch
  alias Barkpark.PortableDoc.TableEditing

  @dir Path.expand("../../fixtures/portable_doc/old_client_replay", __DIR__)
  @contracts ~w(1.14 1.15 1.16 1.17 1.18 1.19)

  @scenes ~w(type-and-mark split-and-heading lists move-and-remove turn-into-quote
             select-all-retype insert-blocks wikilink-menu-pick wikilink-typed wikilink-pasted
             wikilink-alias markdown-paste undo-redo type-then-unmount empty-picker-enter
             card-body table-cells table-structure nested-edits)

  # The last older contract that sent something else than contract 1.19 does, new ids
  # aside. Every other recording repeats one of these or 1.19.
  @older_scenes [
    {"1.14", "type-then-unmount"},
    {"1.15", "empty-picker-enter"},
    {"1.16", "wikilink-typed"},
    {"1.17", "wikilink-pasted"},
    {"1.18", "wikilink-alias"}
  ]

  # Tables, nested blocks, links and long runs of batches: what storing can change.
  @through_batch_write ~w(lists select-all-retype wikilink-alias markdown-paste undo-redo
                          table-cells table-structure nested-edits)

  test "a recording exists for every contract and nothing else" do
    recorded =
      @dir |> Path.join("*.json") |> Path.wildcard() |> Enum.map(&Path.basename(&1, ".json"))

    assert Enum.sort(recorded) == @contracts
  end

  test "each recording is its own contract's editor, every scene recorded" do
    for contract <- @contracts do
      recording = @dir |> Path.join("#{contract}.json") |> File.read!() |> Jason.decode!()
      assert recording["contract"] == contract <> ".0"
      assert recording["commit"] =~ ~r/^[0-9a-f]{10}$/
      assert Enum.all?(recording["scenes"], &(is_binary(&1["scene"]) and &1["batches"] != []))
    end
  end

  # The batch write folds a batch through the same `Patch`, so a scene runs once.
  for {contract, scene} <- Enum.map(@scenes, &{"1.19", &1}) ++ @older_scenes do
    path = Path.join(@dir, "#{contract}.json")
    @external_resource path
    @scene path
           |> File.read!()
           |> Jason.decode!()
           |> Map.fetch!("scenes")
           |> Enum.find(&(&1["scene"] == scene))

    if scene in @through_batch_write do
      test "contract #{contract}, #{scene}: every batch applies through the canvas batch write" do
        assert {:ok, blocks} = through_batch_write(@scene)
        assert_landed(@scene, blocks)
      end
    else
      test "contract #{contract}, #{scene}: every batch applies through Patch" do
        assert {:ok, blocks} = through_patch(@scene)
        assert_landed(@scene, blocks)
      end
    end
  end

  @nested_enter @dir
                |> Path.join("1.19.json")
                |> File.read!()
                |> Jason.decode!()
                |> Map.fetch!("scenes")
                |> Enum.find(&(&1["scene"] == "nested-enter"))

  test "nested-enter: the canvas batch write refuses the repeated id an old editor's split sends; current editors never send it and a stale tab reloads into one" do
    assert {:error, {:duplicate_id, "p-day", "replace-block"}} =
             through_batch_write(@nested_enter)
  end

  defp through_patch(%{"before" => before, "batches" => batches}) do
    batches
    |> Enum.concat()
    |> Enum.reduce_while({:ok, before}, fn op, {:ok, blocks} ->
      with {:ok, lowered} <- BlockOps.lower_editor_op(blocks, op),
           {:ok, next} <- Patch.apply_patch(blocks, lowered) do
        {:cont, {:ok, next}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp through_batch_write(%{"before" => before, "batches" => batches}) do
    slug = "replay-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_paper(Barkpark.LabelFixtures.paper_attrs(%{slug: slug, blocks: before}))

    Enum.reduce_while(batches, {:ok, nil}, fn batch, _ ->
      rev = get_in(Content.get_paper(slug).content, ["rev"])

      case Content.apply_paper_block_ops(slug, batch, "production", if_rev: rev) do
        {:ok, _receipt} -> {:cont, {:ok, Content.paper_blocks(slug)}}
        error -> {:halt, error}
      end
    end)
  end

  defp assert_landed(%{"element" => "bp-paper-editor" <> _, "client_after" => expected}, blocks),
    do: assert(Enum.map(blocks, &as_editor_reads/1) == expected)

  defp assert_landed(%{"client_after" => expected}, blocks), do: assert(blocks == expected)

  defp as_editor_reads(%{"type" => "table"} = table) do
    {:ok, projection} = TableEditing.project(table)

    %{
      "id" => table["id"],
      "type" => "table",
      "shape" => projection.shape,
      "head" => projection.head,
      "rows" => projection.rows
    }
  end

  defp as_editor_reads(block), do: block
end
