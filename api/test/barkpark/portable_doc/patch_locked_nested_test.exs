defmodule Barkpark.PortableDoc.PatchLockedNestedTest do
  @moduledoc """
  A template lock protects a block's existence and its place, also when the
  locked block sits inside another one. `turn-into`, `replace-block`,
  `remove-block` and `patch-block` of the block that HOLDS it must not drop,
  change or move it to another list: they are refused with the error a direct
  op on the locked block gets, `{:locked_block, id, op}`. Its index in its own
  list may shift, as an insert or remove of a sibling already allows. Without a
  lock, every op behaves exactly as before.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Patch

  defp doc(blocks), do: %{"version" => 1, "title" => "Notes", "blocks" => blocks}

  defp para(locked) do
    base = %{"id" => "p", "type" => "paragraph", "text" => "Kept by the template"}
    if locked, do: Map.put(base, "locked", true), else: base
  end

  # figure → section → paragraph: the paragraph is the figure's grandchild.
  defp figure(locked) do
    %{
      "id" => "f",
      "type" => "figure",
      "src" => "/shore.jpg",
      "alt" => "Shore",
      "child" => %{"id" => "inner", "type" => "section", "blocks" => [para(locked)]}
    }
  end

  # section → section → paragraph: the paragraph is the outer section's grandchild.
  defp outer(locked, inner_blocks \\ nil) do
    inner = %{"id" => "inner", "type" => "section", "blocks" => inner_blocks || [para(locked)]}
    %{"id" => "outer", "type" => "section", "title" => "Shore", "blocks" => [inner]}
  end

  @to_image %{
    "op" => "turn-into",
    "id" => "f",
    "type" => "image",
    "map" => %{"src" => "src", "alt" => "alt"},
    "drops" => ["child"]
  }

  @image %{"id" => "f", "type" => "image", "src" => "/shore.jpg", "alt" => "Shore"}

  @replacement %{"id" => "outer", "type" => "paragraph", "text" => "Flattened"}

  test "turn-into refuses to drop a locked grandchild, and converts as before without a lock" do
    result = Patch.apply_patch(doc([figure(true)]), @to_image)

    assert result == {:error, {:locked_block, "p", "turn-into"}},
           "turn-into of a figure holding a locked grandchild gave #{inspect(result)}"

    result = Patch.apply_patch(doc([figure(false)]), @to_image)

    assert result == {:ok, doc([@image])},
           "turn-into without a lock gave #{inspect(result)}"
  end

  test "replace-block refuses to drop a locked grandchild, and replaces as before without a lock" do
    op = %{"op" => "replace-block", "id" => "outer", "block" => @replacement}
    result = Patch.apply_patch(doc([outer(true)]), op)

    assert result == {:error, {:locked_block, "p", "replace-block"}},
           "replace-block of a section holding a locked grandchild gave #{inspect(result)}"

    result = Patch.apply_patch(doc([outer(false)]), op)

    assert result == {:ok, doc([@replacement])},
           "replace-block without a lock gave #{inspect(result)}"
  end

  test "a new block that keeps the locked grandchild unchanged and in place is allowed" do
    keep = %{
      "op" => "turn-into",
      "id" => "f",
      "type" => "figure",
      "map" => %{"child" => "child", "src" => "src"},
      "drops" => ["alt"]
    }

    expected = figure(true) |> Map.delete("alt")
    result = Patch.apply_patch(doc([figure(true)]), keep)

    assert result == {:ok, doc([expected])},
           "figure → figure keeping the child gave #{inspect(result)}"

    retitled = Map.put(outer(true), "title", "Shore, again")
    op = %{"op" => "replace-block", "id" => "outer", "block" => retitled}
    result = Patch.apply_patch(doc([outer(true)]), op)
    assert result == {:ok, doc([retitled])}, "a retitling replace gave #{inspect(result)}"

    op = %{"op" => "patch-block", "id" => "outer", "patch" => %{"title" => "Shore, again"}}
    result = Patch.apply_patch(doc([outer(true)]), op)
    assert result == {:ok, doc([retitled])}, "patch-block on the parent gave #{inspect(result)}"
  end

  test "a new block that moves, unlocks or changes the locked grandchild is refused" do
    unlocked = para(false)
    changed = Map.put(para(true), "text", "New")
    elsewhere = %{"id" => "inner", "type" => "section", "blocks" => []}
    moved_out = %{outer(true) | "blocks" => [elsewhere, para(true)]}

    for block <- [outer(true, [unlocked]), outer(true, [changed]), moved_out] do
      op = %{"op" => "replace-block", "id" => "outer", "block" => block}
      result = Patch.apply_patch(doc([outer(true)]), op)

      assert result == {:error, {:locked_block, "p", "replace-block"}},
             "replace-block to #{inspect(block)} gave #{inspect(result)}"
    end
  end

  # Today a sibling may be inserted in front of a nested locked block, or
  # removed from in front of it: only a TOP-LEVEL locked block holds its index.
  # A replace that does the same is not stricter.
  test "a sibling put in front of the locked grandchild is allowed, as insert-after allows it" do
    lead = %{"id" => "lead", "type" => "paragraph", "text" => "Pushed in front"}
    shifted = outer(true, [lead, para(true)])
    op = %{"op" => "replace-block", "id" => "outer", "block" => shifted}
    result = Patch.apply_patch(doc([outer(true)]), op)
    assert result == {:ok, doc([shifted])}, "a replace adding a lead gave #{inspect(result)}"

    other = %{"id" => "q", "type" => "paragraph", "text" => "Also kept", "locked" => true}
    two = outer(true, [para(true), other])
    swapped = outer(true, [other, para(true)])
    op = %{"op" => "replace-block", "id" => "outer", "block" => swapped}
    result = Patch.apply_patch(doc([two]), op)

    assert result == {:error, {:locked_block, "p", "replace-block"}},
           "swapping two locked siblings gave #{inspect(result)}"
  end

  test "remove-block refuses a block holding a locked descendant, and removes as before without one" do
    deep = %{"id" => "top", "type" => "section", "blocks" => [outer(true)]}

    for {blocks, id} <- [{[outer(true)], "outer"}, {[deep], "top"}, {[deep], "outer"}] do
      result = Patch.apply_patch(doc(blocks), %{"op" => "remove-block", "id" => id})

      assert result == {:error, {:locked_block, "p", "remove-block"}},
             "remove-block #{id} gave #{inspect(result)}"
    end

    result = Patch.apply_patch(doc([outer(false)]), %{"op" => "remove-block", "id" => "outer"})
    assert result == {:ok, doc([])}, "remove-block without a lock gave #{inspect(result)}"

    result = Patch.apply_patch(doc([outer(true)]), %{"op" => "remove-block", "id" => "gone"})

    assert result == {:ok, doc([outer(true)])},
           "remove-block of an absent id gave #{inspect(result)}"
  end

  test "patch-block on a parent may not drop or unlock a locked child" do
    for blocks <- [[], [para(false)]] do
      op = %{"op" => "patch-block", "id" => "inner", "patch" => %{"blocks" => blocks}}
      result = Patch.apply_patch(doc([outer(true)]), op)

      assert result == {:error, {:locked_block, "p", "patch-block"}},
             "patch-block of inner to #{inspect(blocks)} gave #{inspect(result)}"
    end

    op = %{"op" => "patch-block", "id" => "inner", "patch" => %{"blocks" => []}}
    result = Patch.apply_patch(doc([outer(false)]), op)

    assert result == {:ok, doc([outer(false, [])])},
           "patch-block without a lock gave #{inspect(result)}"
  end

  test "a locked block in a callout's body slot is held as well" do
    callout = %{
      "id" => "c",
      "type" => "callout",
      "tone" => "info",
      "text" => "Note",
      "slots" => %{"body" => [para(true)]}
    }

    to_paragraph = %{
      "op" => "turn-into",
      "id" => "c",
      "type" => "paragraph",
      "map" => %{"text" => "text"},
      "drops" => ["slots", "tone"]
    }

    result = Patch.apply_patch(doc([callout]), to_paragraph)

    assert result == {:error, {:locked_block, "p", "turn-into"}},
           "turn-into of a callout with a locked body block gave #{inspect(result)}"

    result = Patch.apply_patch(doc([callout]), %{"op" => "remove-block", "id" => "c"})

    assert result == {:error, {:locked_block, "p", "remove-block"}},
           "remove-block of the callout gave #{inspect(result)}"
  end

  test "an allowed turn-into can be undone by the replace-block that restores the old block" do
    keep = %{
      "op" => "turn-into",
      "id" => "f",
      "type" => "figure",
      "map" => %{"child" => "child", "src" => "src"},
      "drops" => ["alt"]
    }

    assert {:ok, converted} = Patch.apply_patch(doc([figure(true)]), keep)
    undo = %{"op" => "replace-block", "id" => "f", "block" => figure(true)}
    result = Patch.apply_patch(converted, undo)
    assert result == {:ok, doc([figure(true)])}, "the undo replace gave #{inspect(result)}"

    batch = [keep, undo]
    result = Patch.apply_patches(doc([figure(true)]), batch)

    assert result == {:ok, doc([figure(true)])},
           "turn-into then undo in a batch gave #{inspect(result)}"
  end
end
