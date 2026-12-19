defmodule Barkpark.PortableDoc.SpecRendererFieldsTest do
  @moduledoc """
  Every field a renderer reads has a shape the schema checks (#27350). For
  each tightened field:

    * an old document that already holds the now-refused value saves
      unchanged, and saves with an unrelated edit (`Validate.NewErrors` counts
      only the errors a write adds);
    * writing the refused value fresh is refused, and the message names the
      field and the values it allows.

  The refused values all passed the schema before #27350, so the fresh-write
  test fails on the old schema. Synthetic docs only.
  """

  use ExUnit.Case, async: false

  alias Barkpark.PortableDoc.Spec
  alias Barkpark.PortableDoc.Validate
  alias Barkpark.PortableDoc.Validate.NewErrors

  setup do
    previous = Application.get_env(:barkpark, :portable_doc_refuse_new_errors)
    Application.put_env(:barkpark, :portable_doc_refuse_new_errors, true)
    on_exit(fn -> Application.put_env(:barkpark, :portable_doc_refuse_new_errors, previous) end)
    :ok
  end

  defp para(id),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => id}]}

  # {field, packs, block holding the refused value, error code, error path, allowed text}
  @cases [
    {"heatmap.mode", ["data-viz"],
     %{"id" => "b", "type" => "heatmap", "cells" => [[1, 2]], "mode" => "matrix"},
     :value_not_allowed, "/blocks/1/mode", ~s(heatmap.mode allows one of "calendar")},
    {"stat.verdict", ["data-viz"],
     %{"id" => "b", "type" => "stat", "value" => "3", "verdict" => "win"}, :value_not_allowed,
     "/blocks/1/verdict", ~s(stat.verdict allows one of "loss", "peace")},
    {"stats.items", ["data-viz"],
     %{"id" => "b", "type" => "stats", "items" => [%{"label" => "n", "value" => [3]}]},
     :wrong_field_type, "/blocks/1/items/0/value",
     "stats.items[0].value allows a string or a number"},
    {"table.spans", [],
     %{
       "id" => "b",
       "type" => "table",
       "rows" => [["a", "b"]],
       "spans" => [%{"row" => "0", "col" => 0, "colspan" => 2}]
     }, :wrong_field_type, "/blocks/1/spans/0/row",
     "table.spans[0].row allows an integer of at least 0"},
    {"table.cols", [],
     %{"id" => "b", "type" => "table", "rows" => [["1"]], "cols" => [%{"type" => "number"}]},
     :value_not_allowed, "/blocks/1/cols/0/type",
     ~s(table.cols[0].type allows one of "text", "num", "delta", "spark")},
    {"table.columns", [], %{"id" => "b", "type" => "table", "rows" => [], "columns" => [[1]]},
     :wrong_field_type, "/blocks/1/columns/0",
     "table.columns[0] allows a string or a number or true or false or an object with key, " <>
       "label, text"},
    {"code.emphasis", [],
     %{
       "id" => "b",
       "type" => "code",
       "value" => "x = 1",
       "emphasis" => [%{"from" => 0, "tone" => "comment"}]
     }, :value_not_allowed, "/blocks/1/emphasis/0/from",
     "code.emphasis[0].from allows an integer of at least 1"},
    {"marks", [],
     %{
       "id" => "b",
       "type" => "paragraph",
       "content" => [%{"type" => "text", "value" => "x", "marks" => "strong"}]
     }, :wrong_field_type, "/blocks/1/content/0/marks",
     "text.marks allows a list, each a string or an object with attrs, href, type " <>
       "(requires type)"},
    {"stat.query", ["data-viz", "tasks"],
     %{"id" => "b", "type" => "stat", "value" => "3", "query" => %{"groupBy" => 5}},
     :wrong_field_type, "/blocks/1/query/groupBy",
     "stat.query.groupBy allows a string or an object with bucket, on (requires bucket) or a " <>
       "list, each a string or an object with bucket, on (requires bucket)"},
    # `Tasks.Query` refuses a time window or dimension with no `bucket`.
    {"stat.query.over", ["data-viz", "tasks"],
     %{"id" => "b", "type" => "stat", "value" => "3", "query" => %{"over" => %{}}},
     :missing_required_field, "/blocks/1/query/over/bucket",
     "stat.query.over.bucket allows a string"},
    {"stat.query.groupBy object", ["data-viz", "tasks"],
     %{"id" => "b", "type" => "stat", "value" => "3", "query" => %{"groupBy" => %{}}},
     :missing_required_field, "/blocks/1/query/groupBy/bucket",
     "stat.query.groupBy.bucket allows a string"},
    {"stat.query.groupBy list", ["data-viz", "tasks"],
     %{
       "id" => "b",
       "type" => "stat",
       "value" => "3",
       "query" => %{"groupBy" => ["status", %{"on" => "inserted_at"}]}
     }, :missing_required_field, "/blocks/1/query/groupBy/1/bucket",
     "stat.query.groupBy[1].bucket allows a string"}
  ]

  defp doc([], blocks), do: blocks
  defp doc(packs, blocks), do: %{"packs" => packs, "blocks" => blocks}

  for {field, packs, block, code, path, allowed} <- @cases do
    describe field do
      @packs packs
      @block block
      @code code
      @path path
      @allowed allowed

      test "an old document holding the refused value saves unchanged" do
        old = doc(@packs, [para("a"), @block])
        assert [%{code: @code, path: @path}] = Validate.all_errors(as_doc(old))
        assert :ok = NewErrors.check(old, old)
        assert :ok = NewErrors.check_touched(old_blocks(old), old_blocks(old), old)
      end

      test "an old document holding the refused value saves with an unrelated edit" do
        old = doc(@packs, [para("a"), @block])

        edited =
          doc(@packs, [
            %{para("a") | "content" => [%{"type" => "text", "value" => "z"}]},
            @block,
            para("c")
          ])

        assert :ok = NewErrors.check(old, edited)
        assert :ok = NewErrors.check_touched(old_blocks(old), old_blocks(edited), edited)
      end

      test "writing the refused value fresh is refused, naming the field and what it allows" do
        stored = doc(@packs, [para("a")])
        written = doc(@packs, [para("a"), @block])

        assert {:error, {:halted, message}} = NewErrors.check(stored, written)
        assert message =~ "#{@code} at #{@path} (#{@allowed})"

        assert {:error, {:halted, ^message}} =
                 NewErrors.check_touched(old_blocks(stored), old_blocks(written), written)
      end
    end
  end

  defp as_doc(%{"blocks" => _} = doc), do: doc
  defp as_doc(blocks), do: %{"blocks" => blocks}

  defp old_blocks(%{"blocks" => blocks}), do: blocks
  defp old_blocks(blocks), do: blocks

  test "the published schemas carry the declared shapes" do
    core = Jason.decode!(Spec.json())
    blocks = core["definitions"]["blocks"]

    assert blocks["code"]["properties"]["emphasis"]["items"]["required"] == ["from", "tone"]
    assert blocks["table"]["properties"]["spans"]["items"]["required"] == ["row", "col"]

    assert blocks["table"]["properties"]["cols"]["items"]["properties"]["type"]["enum"] ==
             ~w(text num delta spark)

    assert blocks["table"]["properties"]["columns"]["items"]["anyOf"] != nil
    assert core["definitions"]["inline"]["properties"]["marks"]["type"] == "array"

    viz = Jason.decode!(Spec.json(Spec.pack("data-viz")))["definitions"]["blocks"]
    assert viz["heatmap"]["properties"]["mode"] == %{"enum" => ["calendar"]}
    assert viz["stat"]["properties"]["verdict"] == %{"enum" => ["loss", "peace"]}
    assert viz["stats"]["properties"]["items"]["items"]["type"] == "object"

    tasks = Jason.decode!(Spec.json(Spec.pack("tasks")))
    query = tasks["x-extensions"]["stat"]["query"]["properties"]
    assert query["groupBy"]["anyOf"] != nil
    assert query["over"]["required"] == ["bucket"]
    assert Enum.any?(query["groupBy"]["anyOf"], &(&1["required"] == ["bucket"]))
    assert tasks["x-extensions"]["chart"]["query"] == %{"type" => "object"}
  end

  test "the checked-in schemas are what the generator writes" do
    for {path, json} <- Spec.files() do
      assert File.read!(path) == json, "#{path} is stale: run mix barkpark.portable_doc.gen_spec"
    end
  end
end
