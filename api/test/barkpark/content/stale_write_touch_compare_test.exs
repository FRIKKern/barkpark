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
            %{"name" => "subtitle", "type" => "string"},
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
      {"unset", %{"unset" => ["excerpt"]}, "excerpt", :absent},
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
        # An unset field is gone, not a `null` one.
        if @expected == :absent,
          do: assert(Map.fetch(after_write.content, @field) == :error),
          else: assert(Map.fetch(after_write.content, @field) == {:ok, @expected})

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
      {"move-block", [{:move, "p2", "p3"}]},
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

  describe "BlockOps, fence: blocks — what a batch reads besides its blocks" do
    # Removing a section child also drops its places in the section's layout. Another
    # editor's `place` of that child since r0 would go with it: the batch reads the layout.
    test "a remove-block of a section child is refused when another editor moved its place",
         %{scope: scope, id: id, r0: r0} do
      place = %{
        "op" => "place",
        "section" => "s1",
        "frame" => "wide",
        "id" => "a",
        "area" => [2, 1, 3, 7]
      }

      {:ok, _} = block_ops(id, [place], scope, [])
      concurrent = doc!(id, scope)

      assert block(concurrent, "s1")["layout"]["frames"]["wide"]["places"]["a"]["area"] == [
               2,
               1,
               3,
               7
             ]

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:remove, "a"})], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    test "a remove-block of a section child applies when its section's layout is unchanged",
         %{scope: scope, id: id, r0: r0} do
      concurrent = concurrent_elsewhere!(id, scope)

      assert {:ok, _} = block_ops(id, [op({:remove, "a"})], scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert_concurrent_kept(after_write, concurrent)
      assert block(after_write, "a") == nil
      refute Map.has_key?(block(after_write, "s1")["layout"]["frames"]["wide"]["places"], "a")
    end

    # A move rewrites the top-level order. Another editor moved p3 to the front since r0;
    # a stale move of p2 after p3 would put their order back to one neither of them saw.
    test "a top-level move-block is refused when another editor reordered the blocks",
         %{scope: scope, id: id, r0: r0} do
      to_front = %{"op" => "move-block", "id" => "p3", "after" => nil}
      {:ok, _} = block_ops(id, [to_front], scope, [])
      concurrent = doc!(id, scope)
      assert top_ids(concurrent) == ["p3", "p1", "p2", "cols", "fig", "s1"]

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:move, "p2", "p3"})], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # A remove and an insert of the same block is a move. Another editor moved p2 to the
    # front since r0; the stale pair would put p2 after p3 and undo their move.
    test "a remove-block and insert-after of that block is refused when another editor moved it",
         %{scope: scope, id: id, r0: r0} do
      to_front = %{"op" => "move-block", "id" => "p2", "after" => nil}
      {:ok, _} = block_ops(id, [to_front], scope, [])
      concurrent = doc!(id, scope)
      assert top_ids(concurrent) == ["p2", "p1", "p3", "cols", "fig", "s1"]

      ops = [
        op({:remove, "p2"}),
        %{"op" => "insert-after", "afterId" => "p3", "block" => para("p2", "two")}
      ]

      assert {:error, {:rev_mismatch, _}} = block_ops(id, ops, scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    test "a remove-block and insert-after of that block applies when the order is unchanged",
         %{scope: scope, id: id, r0: r0} do
      concurrent = concurrent_elsewhere!(id, scope)

      ops = [
        op({:remove, "p2"}),
        %{"op" => "insert-after", "afterId" => "p3", "block" => para("p2", "two")}
      ]

      assert {:ok, _} = block_ops(id, ops, scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert_concurrent_kept(after_write, concurrent)
      assert top_ids(after_write) == ["p1", "p3", "p2", "cols", "fig", "s1"]
    end

    # Another editor replaced the field's blocks with a body of `html` alone. The write
    # would rebuild the body from the blocks it read and drop their `html`.
    test "a batch is refused when another editor replaced the body with html alone",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"description" => %{"html" => "<p>theirs</p>"}}), scope)
      concurrent = doc!(id, scope)
      assert concurrent.content["description"] == %{"html" => "<p>theirs</p>"}

      append = %{"op" => "append-block", "block" => para("p9", "new")}

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [append], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # An op naming its block by anything but a string cannot be compared: the batch is
    # refused rather than read as depending on nothing.
    for {name, bad} <- [
          {"a remove-block whose id is null", %{"op" => "remove-block", "id" => nil}},
          {"a remove-block whose id is a number", %{"op" => "remove-block", "id" => 7}},
          {"an append-block whose block has no id",
           %{"op" => "append-block", "block" => %{"type" => "paragraph", "content" => []}}}
        ] do
      @bad bad

      test "#{name} is refused under fence: blocks", %{scope: scope, id: id, r0: r0} do
        concurrent = concurrent_elsewhere!(id, scope)
        ops = [text_patch("p2", "two by me"), @bad]

        assert {:error, {:rev_mismatch, _}} =
                 block_ops(id, ops, scope, if_rev: r0, fence: :blocks)

        assert_unwritten(id, scope, concurrent)
      end
    end

    # The write rebuilds `blocks` and `html`; another key another editor set on the field
    # body since r0 would be dropped by it, so a changed body around the blocks refuses.
    test "a batch is refused when another editor set a key on the field body",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"description.lead" => "theirs"}), scope)
      concurrent = doc!(id, scope)
      assert concurrent.content["description"]["lead"] == "theirs"

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [text_patch("p2", "two by me")], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
      assert doc!(id, scope).content["description"]["lead"] == "theirs"
    end

    # A map that is not a block (here a reference on p2) can carry an `"id"` too. It is not
    # p1, so another editor's change to it does not refuse a stale write to p1.
    test "a map under a non-block key sharing a block's id is not that block",
         %{scope: scope, id: id, r0: r0} do
      ref = %{"op" => "patch-block", "id" => "p2", "patch" => %{"ref" => %{"id" => "p1"}}}
      {:ok, _} = block_ops(id, [ref], scope, [])
      concurrent = doc!(id, scope)

      assert {:ok, _} =
               block_ops(id, [text_patch("p1", "one by me")], scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert hd(block(after_write, "p1")["content"])["value"] == "one by me"
      assert bytes(block(after_write, "p2")) == bytes(block(concurrent, "p2"))
    end

    # A remove and a patch that writes the removed block back as a container's child is a
    # move too. Another editor moved p2 to the front since r0; the stale pair would take
    # it from there and put it in s1, undoing their move.
    test "a remove-block and a patch-block writing that block into a container is refused when another editor moved it",
         %{scope: scope, id: id, r0: r0} do
      to_front = %{"op" => "move-block", "id" => "p2", "after" => nil}
      {:ok, _} = block_ops(id, [to_front], scope, [])
      concurrent = doc!(id, scope)

      nest = %{
        "op" => "patch-block",
        "id" => "s1",
        "patch" => %{"blocks" => [para("a", "a"), para("b", "b"), para("p2", "two")]}
      }

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:remove, "p2"}), nest], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # The cell a block sits in is part of what a move reads. Another editor swapped the two
    # columns; a stale remove of x and insert after b would put x back in the first column.
    test "a remove-block and insert-after is refused when another editor swapped the columns",
         %{scope: scope, id: id} do
      {r1, concurrent} = swapped_grid!(id, scope)

      ops = [
        op({:remove, "gx"}),
        %{"op" => "insert-after", "afterId" => "gb", "block" => para("gx", "x")}
      ]

      assert {:error, {:rev_mismatch, _}} = block_ops(id, ops, scope, if_rev: r1, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # `set` is `patch` spelled for an undoable merge: it writes a container's blocks the
    # same way. Another editor moved p2 to the front since r0; the stale pair would take
    # it from there and put it in s1.
    test "a remove-block and a patch-block set writing that block into a container is refused when another editor moved it",
         %{scope: scope, id: id, r0: r0} do
      to_front = %{"op" => "move-block", "id" => "p2", "after" => nil}
      {:ok, _} = block_ops(id, [to_front], scope, [])
      concurrent = doc!(id, scope)

      nest = %{
        "op" => "patch-block",
        "id" => "s1",
        "set" => %{"blocks" => [para("a", "a"), para("b", "b"), para("p2", "two")]}
      }

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:remove, "p2"}), nest], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # Three replacements swap p2 and p3 through a spare id, with no remove and no insert.
    # Another editor already swapped them since r0; the stale three would swap them back.
    test "three replace-blocks swapping two blocks through a spare id are refused when another editor swapped them",
         %{scope: scope, id: id, r0: r0} do
      swap = %{"op" => "move-block", "id" => "p3", "after" => "p1"}
      {:ok, _} = block_ops(id, [swap], scope, [])
      concurrent = doc!(id, scope)
      assert top_ids(concurrent) == ["p1", "p3", "p2", "cols", "fig", "s1"]

      ops = [
        %{"op" => "replace-block", "id" => "p2", "block" => para("tmp", "three")},
        %{"op" => "replace-block", "id" => "p3", "block" => para("p2", "two")},
        %{"op" => "replace-block", "id" => "tmp", "block" => para("p3", "three")}
      ]

      assert {:error, {:rev_mismatch, _}} = block_ops(id, ops, scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # A lone remove reads the cells too: another editor swapped the two columns since r1,
    # and the remove was cut against the cells as they were.
    test "a lone remove-block is refused when another editor swapped the columns",
         %{scope: scope, id: id} do
      {r1, concurrent} = swapped_grid!(id, scope)

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:remove, "gx"})], scope, if_rev: r1, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # A reference on p2 carries p1's id and a type, but it sits under no block slot: it is
    # not p1, so another editor's edit of p1 does not refuse a stale write of it to p2.
    test "a patch-block writing a reference to a block does not read that block",
         %{scope: scope, id: id, r0: r0} do
      concurrent = concurrent_elsewhere!(id, scope)
      ref = %{"id" => "p1", "type" => "reference"}
      write_ref = %{"op" => "patch-block", "id" => "p2", "patch" => %{"ref" => ref}}

      assert {:ok, _} = block_ops(id, [write_ref], scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert_concurrent_kept(after_write, concurrent)
      assert block(after_write, "p2")["ref"] == ref
    end
  end

  describe "Mutations, fence: fields — a document whose block list projects into fields" do
    # `blocks` at the top of a document projects: a bound block writes its field. A stale
    # `set.blocks` that binds a block to `excerpt` writes `excerpt`, so it reads it.
    test "a set of blocks binding a block to a field is refused when another editor wrote that field",
         %{scope: scope} do
      {pid, r0} = projected_doc!(scope, [free("f1", "one")])
      mutate!(set_patch(pid, %{"excerpt" => "theirs"}), scope)
      concurrent = doc!(pid, scope)
      assert concurrent.content["excerpt"] == "theirs"

      blocks = [free("f1", "one"), bound("bx", "excerpt", "mine")]

      assert {:error, {:field_conflict, %{fields: fields}}} =
               Content.apply_mutations(
                 stale(pid, %{"set" => %{"blocks" => blocks}}, r0),
                 @dataset,
                 scope
               )

      assert "excerpt" in fields
      assert_unwritten(pid, scope, concurrent)
    end

    # No block binds `note`, so a write to `note` does not read the free paragraphs.
    test "a set of a field no block binds applies over another editor's free paragraph edit",
         %{scope: scope} do
      {pid, r0} = projected_doc!(scope, [free("f1", "one"), free("f2", "two")])

      mutate!(
        set_patch(pid, %{"blocks" => [free("f1", "one by them"), free("f2", "two")]}),
        scope
      )

      concurrent = doc!(pid, scope)

      assert {:ok, _} =
               Content.apply_mutations(
                 stale(pid, %{"set" => %{"note" => "mine"}}, r0),
                 @dataset,
                 scope
               )

      after_write = doc!(pid, scope)
      assert after_write.content["note"] == "mine"
      assert bytes(after_write.content["blocks"]) == bytes(concurrent.content["blocks"])
    end

    # A `diffMatchPatch` of a block's `fieldName` binds it to another field: the write
    # then projects that block into `excerpt`, so it reads `excerpt`.
    test "a diffMatchPatch rebinding a block to a field is refused when another editor wrote that field",
         %{scope: scope} do
      {pid, r0} = projected_doc!(scope, [bound("bn", "note", "N")])
      mutate!(set_patch(pid, %{"excerpt" => "theirs"}), scope)
      concurrent = doc!(pid, scope)

      rebind = %{
        "diffMatchPatch" => %{"blocks[0].fieldName" => "@@ -1,4 +1,7 @@\n-note\n+excerpt\n"}
      }

      assert {:error, {:field_conflict, %{fields: fields}}} =
               Content.apply_mutations(stale(pid, rebind, r0), @dataset, scope)

      assert "excerpt" in fields
      assert_unwritten(pid, scope, concurrent)
    end

    # A document with no block list at its top: a write that brings one projects the free
    # blocks into `body`, replacing the body another editor wrote, scalar or map.
    for {shape, base, theirs} <- [
          {"a scalar body", "B", "theirs"},
          {"a body block list", %{"blocks" => [%{"id" => "o1", "type" => "paragraph"}]},
           %{"blocks" => [%{"id" => "o2", "type" => "paragraph"}]}}
        ] do
      @base base
      @theirs theirs

      test "a set introducing blocks is refused when another editor wrote #{shape}",
           %{scope: scope} do
        pid = "swb-#{System.unique_integer([:positive])}"
        doc = %{"_id" => "drafts." <> pid, "_type" => @type_name, "title" => "T", "body" => @base}
        mutate!([%{"createOrReplace" => doc}], scope)
        r0 = doc!(pid, scope).rev
        mutate!(set_patch(pid, %{"body" => @theirs}), scope)
        concurrent = doc!(pid, scope)
        assert concurrent.content["body"] == @theirs

        assert {:error, {:field_conflict, %{fields: ["body"]}}} =
                 Content.apply_mutations(
                   stale(pid, %{"set" => %{"blocks" => [free("f1", "one")]}}, r0),
                   @dataset,
                   scope
                 )

        assert_unwritten(pid, scope, concurrent)
      end
    end

    # The blocks it writes bind nothing; `meta.fieldName` is a key of `meta`, not a
    # binding. Another editor's `excerpt` is a field this write does not touch.
    test "a set of free blocks and of a fieldName key elsewhere applies over another editor's field",
         %{scope: scope} do
      {pid, r0} = projected_doc!(scope, [free("f1", "one")])
      mutate!(set_patch(pid, %{"excerpt" => "theirs"}), scope)

      body = %{
        "set" => %{
          "blocks" => [free("f1", "one"), free("f2", "two")],
          "meta.fieldName" => "excerpt"
        }
      }

      assert {:ok, _} = Content.apply_mutations(stale(pid, body, r0), @dataset, scope)

      after_write = doc!(pid, scope)
      assert after_write.content["excerpt"] == "theirs"
      assert after_write.content["meta"]["fieldName"] == "excerpt"
      assert Enum.map(after_write.content["blocks"], & &1["id"]) == ["f1", "f2"]
    end

    # A schema that owns `blocks` as an ordinary array stores it as sent: an item with a
    # `fieldName` is data there, not a binding, so a stale `set` of `note` neither reads it
    # nor writes through into it, and another editor's item stays as they wrote it.
    test "a set of a field keeps another editor's item in a blocks array the schema owns",
         %{scope: scope} do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "stalegrid",
            "title" => "Stale grid",
            "fields" => [
              %{"name" => "note", "type" => "string"},
              %{"name" => "blocks", "type" => "array", "of" => [%{"type" => "object"}]}
            ]
          },
          @dataset,
          scope
        )

      gid = "swg-#{System.unique_integer([:positive])}"
      item = fn value -> %{"_key" => "k1", "fieldName" => "note", "value" => value} end

      doc = %{
        "_id" => "drafts." <> gid,
        "_type" => "stalegrid",
        "note" => "N",
        "blocks" => [item.("N")]
      }

      grid_patch = fn body ->
        [%{"patch" => Map.merge(%{"id" => gid, "type" => "stalegrid"}, body)}]
      end

      get = fn ->
        elem(Content.get_document("drafts." <> gid, "stalegrid", @dataset, scope), 1)
      end

      mutate!([%{"createOrReplace" => doc}], scope)
      r0 = get.().rev
      mutate!(grid_patch.(%{"set" => %{"blocks" => [item.("theirs")]}}), scope)
      concurrent = get.()

      stale_note = %{"set" => %{"note" => "mine"}, "ifRevisionID" => r0, "fence" => "fields"}
      assert {:ok, _} = Content.apply_mutations(grid_patch.(stale_note), @dataset, scope)

      after_write = get.()
      assert after_write.content["note"] == "mine"
      assert bytes(after_write.content["blocks"]) == bytes(concurrent.content["blocks"])
    end
  end

  describe "Mutations, fence: fields — what counts as a changed field" do
    test "a field another editor wrote as null is not the missing field it read",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"subtitle" => nil}), scope)
      concurrent = doc!(id, scope)
      assert Map.fetch(concurrent.content, "subtitle") == {:ok, nil}
      actual = concurrent.rev
      body = %{"setIfMissing" => %{"subtitle" => "mine"}}

      assert {:error, {:field_conflict, %{expected: ^r0, actual: ^actual, fields: ["subtitle"]}}} =
               Content.apply_mutations(stale(id, body, r0), @dataset, scope)

      assert_unwritten(id, scope, concurrent)
    end

    # `append` writes `"meta.tags"` as the key it is spelled as, not a path into `meta`.
    test "an append to a dotted key is refused when another editor appended to that key",
         %{scope: scope, id: id, r0: r0} do
      mutate!(patch(id, %{"append" => %{"meta.tags" => ["theirs"]}}), scope)
      concurrent = doc!(id, scope)
      assert concurrent.content["meta.tags"] == ["theirs"]
      actual = concurrent.rev
      body = %{"append" => %{"meta.tags" => ["mine"]}}

      assert {:error, {:field_conflict, %{expected: ^r0, actual: ^actual, fields: ["meta.tags"]}}} =
               Content.apply_mutations(stale(id, body, r0), @dataset, scope)

      assert_unwritten(id, scope, concurrent)
    end

    # `"meta.tags"` under `append` is its own key, so another editor's `meta.lang` is a
    # different field: the stale append applies and both writes stay.
    test "an append to a dotted key applies over another editor's write into its root",
         %{scope: scope, id: id, r0: r0} do
      mutate!(set_patch(id, %{"meta.lang" => "en"}), scope)
      concurrent = doc!(id, scope)
      assert concurrent.content["meta"] == %{"author" => "A", "lang" => "en"}
      body = %{"append" => %{"meta.tags" => ["mine"]}}

      assert {:ok, _} = Content.apply_mutations(stale(id, body, r0), @dataset, scope)

      after_write = doc!(id, scope)
      refute after_write.rev == concurrent.rev
      assert bytes(after_write.content["meta"]) == bytes(concurrent.content["meta"])
      assert after_write.content["meta.tags"] == ["mine"]
    end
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

  describe "R6 — replace of a container, preview, legacy string, patch-block set" do
    # Replacing s1 with a paragraph of the same id drops s1's children: the batch was cut
    # against a tree another editor may have rearranged since.
    test "a same-id replace of a section with a paragraph is refused when another editor reordered the blocks",
         %{scope: scope, id: id, r0: r0} do
      {:ok, _} = block_ops(id, [%{"op" => "move-block", "id" => "p3", "after" => nil}], scope, [])
      concurrent = doc!(id, scope)

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [op({:replace, "s1", "flat"})], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    test "a same-id replace of a section with a paragraph applies over another block's text edit",
         %{scope: scope, id: id, r0: r0} do
      concurrent = concurrent_elsewhere!(id, scope)

      assert {:ok, _} =
               block_ops(id, [op({:replace, "s1", "flat"})], scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert_concurrent_kept(after_write, concurrent)
      assert hd(block(after_write, "s1")["content"])["value"] == "flat"
      assert block(after_write, "a") == nil
    end

    # A write introducing `blocks` projects `preview` and replaces another editor's.
    test "a set introducing blocks is refused when another editor set preview",
         %{scope: scope} do
      pid = "swv-#{System.unique_integer([:positive])}"
      doc = %{"_id" => "drafts." <> pid, "_type" => @type_name, "title" => "T"}
      mutate!([%{"createOrReplace" => doc}], scope)
      r0 = doc!(pid, scope).rev
      mutate!(set_patch(pid, %{"preview" => %{"title" => "theirs"}}), scope)
      concurrent = doc!(pid, scope)
      assert concurrent.content["preview"] == %{"title" => "theirs"}

      assert {:error, {:field_conflict, %{fields: fields}}} =
               Content.apply_mutations(
                 stale(pid, %{"set" => %{"blocks" => [free("f1", "one")]}}, r0),
                 @dataset,
                 scope
               )

      assert "preview" in fields
      assert_unwritten(pid, scope, concurrent)
    end

    test "a set of blocks over another editor's block edit names no preview conflict",
         %{scope: scope} do
      {pid, r0} = projected_doc!(scope, [free("f1", "one"), free("f2", "two")])

      mutate!(
        set_patch(pid, %{"blocks" => [free("f1", "one by them"), free("f2", "two")]}),
        scope
      )

      concurrent = doc!(pid, scope)
      blocks = [free("f1", "one"), free("f2", "two by me")]

      assert {:error, {:field_conflict, %{fields: fields}}} =
               Content.apply_mutations(
                 stale(pid, %{"set" => %{"blocks" => blocks}}, r0),
                 @dataset,
                 scope
               )

      assert "blocks" in fields
      refute "preview" in fields
      assert_unwritten(pid, scope, concurrent)
    end

    # A legacy string body reads as blocks the field rebuilds on each read; the same
    # string at both revs is the same field.
    test "an append-block to a legacy string field applies over another field's write",
         %{scope: scope, id: id} do
      mutate!(set_patch(id, %{"description" => "legacy text"}), scope)
      r1 = doc!(id, scope).rev
      mutate!(set_patch(id, %{"note" => "theirs"}), scope)
      concurrent = doc!(id, scope)
      append = %{"op" => "append-block", "block" => para("p9", "new")}

      assert {:ok, _} = block_ops(id, [append], scope, if_rev: r1, fence: :blocks)

      after_write = doc!(id, scope)
      assert after_write.content["note"] == concurrent.content["note"]
      assert List.last(blocks_of(after_write))["id"] == "p9"
    end

    test "an append-block to a legacy string field is refused when another editor changed the string",
         %{scope: scope, id: id} do
      mutate!(set_patch(id, %{"description" => "legacy text"}), scope)
      r1 = doc!(id, scope).rev
      mutate!(set_patch(id, %{"description" => "legacy text, theirs"}), scope)
      concurrent = doc!(id, scope)
      append = %{"op" => "append-block", "block" => para("p9", "new")}

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [append], scope, if_rev: r1, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    # A lone `patch-block` whose `set` writes a container's blocks reads the skeleton.
    test "a patch-block set of a container's blocks is refused when another editor reordered the blocks",
         %{scope: scope, id: id, r0: r0} do
      {:ok, _} = block_ops(id, [%{"op" => "move-block", "id" => "p3", "after" => nil}], scope, [])
      concurrent = doc!(id, scope)

      assert {:error, {:rev_mismatch, _}} =
               block_ops(id, [set_section_blocks()], scope, if_rev: r0, fence: :blocks)

      assert_unwritten(id, scope, concurrent)
    end

    test "a patch-block set of a container's blocks applies over another block's text edit",
         %{scope: scope, id: id, r0: r0} do
      concurrent = concurrent_elsewhere!(id, scope)

      assert {:ok, _} = block_ops(id, [set_section_blocks()], scope, if_rev: r0, fence: :blocks)

      after_write = doc!(id, scope)
      assert_concurrent_kept(after_write, concurrent)
      assert Enum.map(block(after_write, "s1")["blocks"], & &1["id"]) == ["b", "a"]
    end
  end

  defp set_section_blocks,
    do: %{
      "op" => "patch-block",
      "id" => "s1",
      "set" => %{"blocks" => [para("b", "b"), para("a", "a")]}
    }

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

  defp assert_applied_op(doc, {:move, "p2", "p3"}),
    do: assert(top_ids(doc) == ["p1", "p3", "p2", "cols", "fig", "s1"])

  defp top_ids(doc), do: Enum.map(blocks_of(doc), & &1["id"])

  # A document of this type with a block list at its top, which projects into fields.
  defp projected_doc!(scope, blocks) do
    pid = "swp-#{System.unique_integer([:positive])}"

    doc = %{
      "_id" => "drafts." <> pid,
      "_type" => @type_name,
      "title" => "T",
      "excerpt" => "E",
      "note" => "N",
      "meta" => %{"author" => "A"},
      "blocks" => blocks
    }

    mutate!([%{"createOrReplace" => doc}], scope)
    {pid, doc!(pid, scope).rev}
  end

  defp free(id, text), do: para(id, text)

  defp grid(cells), do: %{"id" => "grid", "type" => "columns", "columns" => cells}

  # A 2×2 grid added at r1, its columns then swapped by another editor: `{r1, after}`.
  defp swapped_grid!(id, scope) do
    left = [para("ga", "a"), para("gx", "x")]
    right = [para("gb", "b"), para("gy", "y")]
    with_grid = blocks_of(doc!(id, scope)) ++ [grid([left, right])]

    mutate!(set_patch(id, %{"description" => %{"blocks" => with_grid}}), scope)
    r1 = doc!(id, scope).rev

    swapped =
      Enum.map(
        blocks_of(doc!(id, scope)),
        &if(&1["id"] == "grid", do: grid([right, left]), else: &1)
      )

    mutate!(set_patch(id, %{"description" => %{"blocks" => swapped}}), scope)
    concurrent = doc!(id, scope)

    assert block(concurrent, "grid")["columns"] |> Enum.map(&Enum.map(&1, fn b -> b["id"] end)) ==
             [["gb", "gy"], ["ga", "gx"]]

    {r1, concurrent}
  end

  defp bound(id, field, value),
    do: %{"id" => id, "type" => "field-string", "fieldName" => field, "value" => value}
end
