defmodule Barkpark.Content.StaleWriteTouchCompareTest do
  @moduledoc """
  task-a30a22a539b9794b — a write from an earlier rev is accepted only when every
  field and block it touches reads the same at that rev as now, and then every
  concurrent change reads byte-equal after it.

  Mutations (`"fence": "fields"`): one row per patch form (set, unset, inc, insert,
  nested set, diffMatchPatch), each accepted over another editor's writes to other
  fields and blocks, and refused (422 `field_conflict`, nothing written) when the
  other editor wrote the field it touches. The diffMatchPatch refusal is the row an
  accept that leaves diffMatchPatch paths out of the compare turns red.

  BlockOps (`fence: :blocks` and `fence: :fields` on `apply_field_block_ops/6`): the
  block ops, accepted over another editor's writes to other blocks and fields, and
  refused when a block they depend on changed, nested blocks (a `columns` cell, a
  `figure` child) and the section a layout verb rearranges included.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, TenancyFixtures}

  @dataset "stale_write_touch_compare_test"
  @type_name "stalepost"

  setup do
    {ws, proj} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Stale post",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "excerpt", "type" => "string"},
            %{"name" => "note", "type" => "string"},
            %{"name" => "count", "type" => "number"},
            %{"name" => "tags", "type" => "array", "of" => [%{"type" => "string"}]},
            %{"name" => "meta", "type" => "object"},
            %{
              "name" => "description",
              "type" => "richText",
              "editor" => "blocks",
              "blocks" => %{"styles" => ["normal"], "marks" => ["strong"], "of" => ["section"]}
            }
          ]
        },
        @dataset,
        scope
      )

    id = "sw-#{System.unique_integer([:positive])}"

    mutate!(
      [
        %{
          "createOrReplace" => %{
            "_id" => "drafts." <> id,
            "_type" => @type_name,
            "title" => "T",
            "excerpt" => "E",
            "note" => "N",
            "count" => 1,
            "tags" => ["a", "b"],
            "meta" => %{"author" => "A", "lang" => "nb"},
            "description" => %{
              "blocks" => [
                para("p1", "one"),
                para("p2", "two"),
                para("p3", "three"),
                %{
                  "id" => "cols",
                  "type" => "columns",
                  "columns" => [[para("c1", "left")], [para("c2", "right")]]
                },
                %{"id" => "fig", "type" => "figure", "child" => para("fc", "caption")},
                %{
                  "id" => "s1",
                  "type" => "section",
                  "layout" => layout(),
                  "blocks" => [para("a", "a"), para("b", "b")]
                }
              ]
            }
          }
        }
      ],
      scope
    )

    {:ok, scope: scope, id: id, r0: doc!(id, scope).rev}
  end

  defp layout do
    %{
      "mode" => "place",
      "grid" => %{"row" => "token:row.m", "gap" => "token:gap.m"},
      "frames" => %{
        "wide" => %{
          "cols" => 12,
          "ref" => true,
          "places" => %{
            "a" => %{"area" => [1, 1, 2, 7], "z" => 0},
            "b" => %{"area" => [1, 7, 2, 13], "z" => 1}
          }
        },
        "compact" => %{"cols" => 4}
      },
      "relations" => [%{"rel" => "lead", "block" => "a"}]
    }
  end

  defp para(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}

  defp mutate!(mutations, scope) do
    {:ok, _} = Content.apply_mutations(mutations, @dataset, scope)
    :ok
  end

  defp doc!(id, scope) do
    {:ok, doc} = Content.get_document("drafts." <> id, @type_name, @dataset, scope)
    doc
  end

  defp bytes(value), do: Jason.encode!(value)

  defp blocks_of(doc), do: doc.content["description"]["blocks"]

  defp block(doc, id), do: find(blocks_of(doc), id)

  defp find(list, id) when is_list(list), do: Enum.find_value(list, &find(&1, id))

  defp find(%{"id" => id} = block, id), do: block
  defp find(%{} = map, id), do: map |> Map.values() |> Enum.find_value(&find(&1, id))
  defp find(_other, _id), do: nil

  defp set_patch(id, set), do: patch(id, %{"set" => set})

  defp patch(id, body),
    do: [%{"patch" => Map.merge(%{"id" => id, "type" => @type_name}, body)}]

  defp stale(id, body, r0),
    do: patch(id, Map.merge(body, %{"ifRevisionID" => r0, "fence" => "fields"}))

  defp text_patch(block_id, text),
    do: %{
      "op" => "patch-block",
      "id" => block_id,
      "patch" => %{"content" => [%{"type" => "text", "value" => text}]}
    }

  defp block_ops(id, ops, scope, opts),
    do: Content.apply_field_block_ops(id, @type_name, "description", ops, @dataset, scope ++ opts)

  # Another editor, after this one read r0: a write to `note` and a block write in p1.
  defp concurrent_elsewhere!(id, scope) do
    mutate!(set_patch(id, %{"note" => "theirs"}), scope)
    {:ok, _} = block_ops(id, [text_patch("p1", "one by them")], scope, [])
    doc!(id, scope)
  end

  defp assert_concurrent_kept(after_write, concurrent) do
    assert bytes(after_write.content["note"]) == bytes(concurrent.content["note"])
    assert bytes(block(after_write, "p1")) == bytes(block(concurrent, "p1"))
  end

  defp assert_unwritten(id, scope, concurrent) do
    now = doc!(id, scope)
    assert now.rev == concurrent.rev
    assert bytes(now.content) == bytes(concurrent.content)
  end

  describe "Mutations, fence: fields — accepted when nothing it touches changed" do
    @accept_rows [
      {"set", %{"set" => %{"excerpt" => "mine"}}, "excerpt", "mine"},
      {"unset", %{"unset" => ["excerpt"]}, "excerpt", nil},
      {"inc", %{"inc" => %{"count" => 2}}, "count", 3},
      {"insert", %{"insert" => %{"after" => "tags[-1]", "items" => ["c"]}}, "tags",
       ["a", "b", "c"]},
      {"nested set", %{"set" => %{"meta.author" => "mine"}}, "meta",
       %{"author" => "mine", "lang" => "nb"}},
      {"diffMatchPatch", %{"diffMatchPatch" => %{"excerpt" => "@@ -1 +1,2 @@\n E\n+!\n"}},
       "excerpt", "E!"}
    ]

    for {name, body, field, expected} <- @accept_rows do
      @body body
      @field field
      @expected expected

      test "#{name} from r0 applies over another editor's field and block writes",
           %{scope: scope, id: id, r0: r0} do
        concurrent = concurrent_elsewhere!(id, scope)

        # Without the fence the same stale write is the document's 412.
        assert {:error, {:rev_mismatch, _}} =
                 Content.apply_mutations(
                   patch(id, Map.put(@body, "ifRevisionID", r0)),
                   @dataset,
                   scope
                 )

        assert {:ok, _} = Content.apply_mutations(stale(id, @body, r0), @dataset, scope)

        after_write = doc!(id, scope)
        refute after_write.rev == concurrent.rev
        assert Map.get(after_write.content, @field) == @expected
        assert_concurrent_kept(after_write, concurrent)
      end
    end
  end

  describe "Mutations, fence: fields — refused when a field it touches changed" do
    @refuse_rows [
      {"set", %{"set" => %{"excerpt" => "mine"}}, %{"excerpt" => "theirs"}, "excerpt"},
      {"unset", %{"unset" => ["excerpt"]}, %{"excerpt" => "theirs"}, "excerpt"},
      {"inc", %{"inc" => %{"count" => 2}}, %{"count" => 10}, "count"},
      {"insert", %{"insert" => %{"after" => "tags[-1]", "items" => ["c"]}}, %{"tags" => ["x"]},
       "tags"},
      {"nested set", %{"set" => %{"meta.author" => "mine"}}, %{"meta.lang" => "en"}, "meta"}
    ]

    for {name, body, theirs, field} <- @refuse_rows do
      @body body
      @theirs theirs
      @field field

      test "#{name} from r0 is a field_conflict when another editor wrote its field",
           %{scope: scope, id: id, r0: r0} do
        mutate!(set_patch(id, @theirs), scope)
        concurrent = doc!(id, scope)
        actual = concurrent.rev
        fields = [@field]

        assert {:error, {:field_conflict, %{expected: ^r0, actual: ^actual, fields: ^fields}}} =
                 Content.apply_mutations(stale(id, @body, r0), @dataset, scope)

        assert_unwritten(id, scope, concurrent)
      end
    end

    # The diffMatchPatch base row: its hunk was cut from "E" at r0; the field now reads
    # "E, rewritten" and the hunk's fuzzy context would still land in it ("E!, rewritten").
    # Refused, and the current text stays byte-equal. An accept that leaves diffMatchPatch
    # paths out of the compare sees no touched field changed and writes it: red here.
    test "a diffMatchPatch whose base differs from the current value is refused",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"excerpt" => "E, rewritten"}), scope)
      concurrent = doc!(id, scope)
      actual = concurrent.rev

      body = %{"diffMatchPatch" => %{"excerpt" => "@@ -1 +1,2 @@\n E\n+!\n"}}

      assert {:error, {:field_conflict, %{expected: ^r0, actual: ^actual, fields: ["excerpt"]}}} =
               Content.apply_mutations(stale(id, body, r0), @dataset, scope)

      assert_unwritten(id, scope, concurrent)
      assert bytes(doc!(id, scope).content["excerpt"]) == bytes("E, rewritten")
    end
  end

  describe "BlockOps, fence: blocks — accepted when no block it depends on changed" do
    @block_accept_rows [
      {"patch-block", [{:patch, "p2", "two by me"}]},
      {"insert-after", [{:insert_after, "p2", "p9"}]},
      {"replace-block", [{:replace, "p3", "three replaced"}]},
      {"remove-block", [{:remove, "p3"}]},
      {"move-block", [{:move, "p3", "p2"}]},
      {"patch-block in a columns cell", [{:patch, "c2", "right by me"}]},
      {"patch-block of a figure child", [{:patch, "fc", "caption by me"}]},
      {"unrelate", [{:unrelate, "s1", 0}]}
    ]

    for {name, ops} <- @block_accept_rows do
      @ops ops

      test "#{name} from r0 applies over another editor's block and field writes",
           %{scope: scope, id: id, r0: r0} do
        concurrent = concurrent_elsewhere!(id, scope)
        ops = Enum.map(@ops, &op/1)

        assert {:error, {:rev_mismatch, _}} = block_ops(id, ops, scope, if_rev: r0)
        assert {:ok, _} = block_ops(id, ops, scope, if_rev: r0, fence: :blocks)

        after_write = doc!(id, scope)
        refute after_write.rev == concurrent.rev
        assert_concurrent_kept(after_write, concurrent)
        assert_applied(after_write, @ops)
      end
    end
  end

  describe "BlockOps, fence: blocks — refused when a block it depends on changed" do
    @block_refuse_rows [
      {"patch-block", "p2", [{:patch, "p2", "two by me"}]},
      {"insert-after an anchor", "p2", [{:insert_after, "p2", "p9"}]},
      {"replace-block", "p3", [{:replace, "p3", "three replaced"}]},
      {"remove-block", "p3", [{:remove, "p3"}]},
      {"move-block onto an anchor", "p2", [{:move, "p3", "p2"}]},
      {"patch-block in a columns cell", "c2", [{:patch, "c2", "right by me"}]},
      {"replace-block in a columns cell", "c2", [{:replace, "c2", "right replaced"}]},
      {"patch-block of a figure child", "fc", [{:patch, "fc", "caption by me"}]},
      {"patch-block of a container whose cell changed", "c1", [{:patch_meta, "cols"}]}
    ]

    for {name, theirs, ops} <- @block_refuse_rows do
      @theirs theirs
      @ops ops

      test "#{name} from r0 is refused when another editor wrote #{theirs}",
           %{scope: scope, id: id, r0: r0} do
        {:ok, _} = block_ops(id, [text_patch(@theirs, "by them")], scope, [])
        concurrent = doc!(id, scope)

        assert {:error, {:rev_mismatch, _}} =
                 block_ops(id, Enum.map(@ops, &op/1), scope, if_rev: r0, fence: :blocks)

        assert_unwritten(id, scope, concurrent)
      end
    end
  end

  # `unrelate` names a relation by its index in the section's list. Another editor's
  # `relate` at the head shifts every index, so a stale `unrelate 0` would take out their
  # relation, not the one it was cut against: the section is a block the batch depends on.
  test "a layout verb from r0 is refused when another editor rearranged its section",
       %{scope: scope, id: id, r0: r0} do
    relate = %{
      "op" => "relate",
      "section" => "s1",
      "relation" => %{"rel" => "lead", "block" => "b"},
      "at" => 0
    }

    {:ok, _} = block_ops(id, [relate], scope, [])
    concurrent = doc!(id, scope)

    assert {:error, {:rev_mismatch, _}} =
             block_ops(id, [op({:unrelate, "s1", 0})], scope, if_rev: r0, fence: :blocks)

    assert_unwritten(id, scope, concurrent)
  end

  describe "BlockOps, fence: fields" do
    test "a batch from r0 applies over another field's write, keeping it byte-equal",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"note" => "theirs", "meta.lang" => "en"}), scope)
      concurrent = doc!(id, scope)

      assert {:ok, _} =
               block_ops(id, [text_patch("p2", "two by me")], scope, if_rev: r0, fence: :fields)

      after_write = doc!(id, scope)
      assert bytes(after_write.content["note"]) == bytes(concurrent.content["note"])
      assert bytes(after_write.content["meta"]) == bytes(concurrent.content["meta"])
      assert hd(block(after_write, "p2")["content"])["value"] == "two by me"
    end

    test "a batch from r0 is a field_conflict when another editor wrote any block of the field",
         %{scope: scope, id: id, r0: r0} do
      {:ok, _} = block_ops(id, [text_patch("p1", "one by them")], scope, [])
      concurrent = doc!(id, scope)

      assert {:error, {:field_conflict, %{fields: ["description"]}}} =
               block_ops(id, [text_patch("p2", "two by me")], scope, if_rev: r0, fence: :fields)

      assert_unwritten(id, scope, concurrent)
    end
  end

  defp op({:patch, id, text}), do: text_patch(id, text)

  defp op({:patch_meta, id}),
    do: %{"op" => "patch-block", "id" => id, "patch" => %{"gap" => "wide"}}

  defp op({:insert_after, after_id, new_id}),
    do: %{"op" => "insert-after", "afterId" => after_id, "block" => para(new_id, "new")}

  defp op({:replace, id, text}),
    do: %{"op" => "replace-block", "id" => id, "block" => para(id, text)}

  defp op({:unrelate, section, index}),
    do: %{"op" => "unrelate", "section" => section, "index" => index}

  defp op({:remove, id}), do: %{"op" => "remove-block", "id" => id}
  defp op({:move, id, after_id}), do: %{"op" => "move-block", "id" => id, "after" => after_id}

  defp assert_applied(doc, ops), do: Enum.each(ops, &assert_applied_op(doc, &1))

  defp assert_applied_op(doc, {kind, id, text}) when kind in [:patch, :replace],
    do: assert(hd(block(doc, id)["content"])["value"] == text)

  defp assert_applied_op(doc, {:insert_after, after_id, new_id}) do
    ids = Enum.map(blocks_of(doc), & &1["id"])
    assert Enum.at(ids, Enum.find_index(ids, &(&1 == after_id)) + 1) == new_id
  end

  defp assert_applied_op(doc, {:unrelate, section, 0}),
    do: assert(block(doc, section)["layout"]["relations"] == [])

  defp assert_applied_op(doc, {:remove, id}), do: assert(block(doc, id) == nil)

  defp assert_applied_op(doc, {:move, id, after_id}) do
    ids = Enum.map(blocks_of(doc), & &1["id"])
    assert Enum.at(ids, Enum.find_index(ids, &(&1 == after_id)) + 1) == id
  end
end
