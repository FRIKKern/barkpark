defmodule Barkpark.PortableDoc.PatchLockedNestedTest do
  @moduledoc """
  A template lock protects a block's existence and its place, also when the
  locked block sits inside another one. `turn-into` and `replace-block` of the
  block that HOLDS it must not drop, change or move it: they are refused with
  the error a direct op on the locked block gets, `{:locked_block, id, op}`.
  Without a lock, both ops behave exactly as before.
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

  test "a new block that moves or changes the locked grandchild is refused" do
    lead = %{"id" => "lead", "type" => "paragraph", "text" => "Pushed in front"}
    unlocked = para(false)

    for inner_blocks <- [[lead, para(true)], [unlocked], [Map.put(para(true), "text", "New")]] do
      op = %{"op" => "replace-block", "id" => "outer", "block" => outer(true, inner_blocks)}
      result = Patch.apply_patch(doc([outer(true)]), op)

      assert result == {:error, {:locked_block, "p", "replace-block"}},
             "replace-block to #{inspect(inner_blocks)} gave #{inspect(result)}"
    end
  end
end
