defmodule Barkpark.PortableDoc.PatchOpBoundaryTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Patch

  @a %{"id" => "a", "type" => "paragraph", "text" => "First"}
  @b %{"id" => "b", "type" => "paragraph", "text" => "Second"}
  @section %{"id" => "s", "type" => "section", "blocks" => [@a, @b], "layout" => %{}}
  @document %{"blocks" => [@section], "version" => 1}

  test "Canvas set and its inverse survive JSON and match canonical shallow patches" do
    old = %{"slots" => %{"body" => ["Å"]}, "label" => nil, "visible" => true, "depth" => 2}

    set = %{
      "slots" => %{"extra" => [nil, false, []]},
      "label" => "",
      "visible" => false,
      "depth" => 0
    }

    block = Map.merge(@a, old)
    before = [%{@section | "blocks" => [block]}]
    meta = %{"op" => "patch-block", "id" => "a", "ifRev" => "r1", "section" => "s"}
    op = Map.put(meta, "set", set)
    inverse = Map.put(meta, "set", old)

    assert {:ok, [%{"blocks" => [changed]}] = result} = Patch.apply_patch(before, op)
    assert changed === Map.merge(block, set)
    assert {:ok, ^result} = Patch.apply_patch(before, Map.put(meta, "patch", set))
    assert {:ok, ^before} = Patch.apply_patch(result, inverse)

    assert {:ok, ^before} =
             Patch.apply_patches(before, Jason.decode!(Jason.encode!([op, inverse])))
  end

  test "set rejects ambiguous or lossy changes, including a missing key whose inverse would delete it" do
    for payload <- [
          %{"set" => %{"text" => "A"}, "patch" => %{"text" => "B"}},
          %{"set" => nil, "patch" => %{}},
          %{"set" => []},
          %{"set" => %{"label" => nil}},
          %{"set" => %{"id" => "renamed"}}
        ] do
      op = Map.merge(%{"op" => "patch-block", "id" => "a"}, payload)
      assert {:error, {:invalid_op, ^op}} = Patch.apply_patch(@document, op)
    end

    canonical = %{"op" => "patch-block", "id" => "a", "patch" => %{"label" => nil}}
    assert {:ok, [%{"label" => nil}]} = Patch.apply_patch([@a], canonical)
  end

  test "neither the set nor its inverse may lose a value through field coercion" do
    for {old, new} <- [{false, "true"}, {"false", true}] do
      field = %{"id" => "f", "type" => "field-boolean", "value" => old}
      op = %{"op" => "patch-block", "id" => "f", "set" => %{"value" => new}}
      assert {:error, {:invalid_op, ^op}} = Patch.apply_patch([field], op)
    end
  end

  test "set cannot add a locked descendant that its inverse could never remove" do
    set = %{"blocks" => [Map.put(@a, "locked", true), @b]}
    op = %{"op" => "patch-block", "id" => "s", "set" => set}
    assert {:error, {:invalid_op, ^op}} = Patch.apply_patch(@document, op)
  end

  test "set rejects removing a child when undo would duplicate its id in another section" do
    sibling = %{@section | "id" => "other", "blocks" => [@a]}
    doc = %{@document | "blocks" => [@section, sibling]}
    op = %{"op" => "patch-block", "id" => "s", "set" => %{"blocks" => [@b]}}

    assert {:error, {:invalid_op, ^op}} = Patch.apply_patch(doc, op)
    assert {:error, {:invalid_op, ^op}} = Patch.apply_patches(doc, [op])
  end

  test "a direct child move requires an explicit section_id even at depth" do
    nested = [%{@section | "id" => "outer", "blocks" => [@section]}]
    move = %{"op" => "move-block", "id" => "b", "after" => nil}

    for doc <- [@document, nested, @section],
        op <- [move, Map.put(move, "section_id", nil), Map.put(move, "section_id", " ")] do
      assert {:error, {:invalid_op, ^op}} = Patch.apply_patch(doc, op)
    end

    assert {:ok, ^nested} = Patch.apply_patch(nested, %{move | "id" => "absent"})

    indexed = %{"op" => "move-block", "id" => "b", "section_id" => "s", "to" => 1}
    assert {:error, {:invalid_op, ^indexed}} = Patch.apply_patch(@document, indexed)
  end

  test "a scoped move and its inverse reorder only direct siblings and preserve the layout" do
    move = %{"op" => "move-block", "section_id" => "s", "id" => "b", "after" => nil}
    inverse = %{move | "after" => "a"}
    reordered = %{@section | "blocks" => [@b, @a]}
    outer = %{@section | "id" => "outer", "blocks" => [@section]}

    assert {:ok, ^reordered} = Patch.apply_patch(@section, move)
    assert {:ok, [%{"blocks" => [^reordered]}]} = Patch.apply_patch([outer], move)
    assert {:ok, @document} = Patch.apply_patches(@document, [move, inverse])

    assert {:error, {:block_not_found, "b", "move-block"}} =
             Patch.apply_patch([outer], %{move | "section_id" => "outer"})

    assert {:error, {:block_not_found, "outer", "move-block"}} =
             Patch.apply_patch([outer], %{move | "after" => "outer"})
  end

  test "scoped movement protects locked siblings and rejects ambiguous child ids" do
    move = %{"op" => "move-block", "section_id" => "s", "id" => "b", "after" => nil}
    locked = %{@section | "blocks" => [Map.put(@a, "locked", true), @b]}
    repeated = %{@section | "blocks" => [@b, @b]}

    assert {:error, {:locked_block, "a", "move-block"}} = Patch.apply_patch([locked], move)
    assert {:error, {:duplicate_id, "b", "move-block"}} = Patch.apply_patch([repeated], move)
  end

  test "editor-only operations are named refusals and halt a batch" do
    edit = %{"op" => "patch-block", "id" => "a", "set" => %{"text" => "edited"}}

    for name <- ~w(set-block-binding clear-block-binding restore-removed-block) do
      op = %{"op" => name, "id" => "a"}
      assert {:error, {:invalid_op, {:local_only, ^name}}} = Patch.apply_patch(@document, op)

      assert {:error, {:invalid_op, {:local_only, ^name}}} =
               Patch.apply_patches(@document, [edit, op])
    end
  end
end
