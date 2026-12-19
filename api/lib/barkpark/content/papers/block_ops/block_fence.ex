defmodule Barkpark.Content.Papers.BlockOps.BlockFence do
  @moduledoc """
  The compare behind `fence: :blocks` on a Paper field batch (`BlockOps`).

  A batch cut against an older rev applies to the current field only when
  everything it reads is the same at that rev as now:

  - every block it names (target, anchor, section, the id it inserts), found
    where `Patch` can address it, compared exactly;
  - for `remove-block`, the block's parent and that section's `layout`, since
    removing a section child also drops its places there;
  - for a `move-block` outside a section, the order of the top-level blocks,
    since the move rewrites that order;
  - the field body around the block list (every key but `blocks` and `html`,
    which the write rebuilds), so a key another editor set there is not dropped.

  An op naming a block by anything but a string cannot be compared, so the batch
  is refused.
  """

  alias Barkpark.PortableDoc.Patch

  @id_keys ["id", "afterId", "after", "section", "section_id"]

  @doc """
  True when `ops` reads the same in the field as it was (`before_body`, a
  `Map.fetch/2` result, and its blocks `before`) as in the field now.
  """
  @spec unchanged?(:error | {:ok, term()}, :error | {:ok, term()}, list(), list(), list()) ::
          boolean()
  def unchanged?(before_body, now_body, before, now, ops) do
    case dependencies(ops) do
      {:ok, deps} ->
        envelope(before_body) === envelope(now_body) and
          Enum.all?(deps, &(read(before, &1) === read(now, &1)))

      :error ->
        false
    end
  end

  defp dependencies(ops) do
    Enum.reduce_while(ops, {:ok, []}, fn op, {:ok, acc} ->
      case op_dependencies(op) do
        {:ok, deps} -> {:cont, {:ok, acc ++ deps}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, deps} -> {:ok, Enum.uniq(deps)}
      :error -> :error
    end
  end

  defp op_dependencies(%{"op" => kind} = op) when is_binary(kind) do
    with {:ok, ids} <- named_ids(op, kind) do
      {:ok, Enum.map(ids, &{:block, &1}) ++ structure(op, kind)}
    end
  end

  defp op_dependencies(_op), do: :error

  defp named_ids(op, kind) do
    keyed =
      Enum.flat_map(@id_keys, fn key ->
        case Map.fetch(op, key) do
          :error -> []
          {:ok, id} when is_binary(id) -> [id]
          # `after: null` moves a block to the front of its list.
          {:ok, nil} when key == "after" and kind == "move-block" -> []
          {:ok, _not_an_id} -> [:error]
        end
      end)

    block =
      case Map.fetch(op, "block") do
        :error -> []
        {:ok, %{"id" => id}} when is_binary(id) -> [id]
        {:ok, _no_id} -> [:error]
      end

    ids = keyed ++ block
    if :error in ids, do: :error, else: {:ok, ids}
  end

  defp structure(%{"id" => id}, "remove-block"), do: [{:owner, id}]

  defp structure(op, "move-block"),
    do: if(Map.has_key?(op, "section_id"), do: [], else: [:top_order])

  defp structure(_op, _kind), do: []

  defp read(blocks, {:block, id}), do: for({block, _parent} <- located(blocks, id), do: block)

  defp read(blocks, {:owner, id}),
    do: for({_block, parent} <- located(blocks, id), do: owner(parent))

  defp read(blocks, :top_order), do: Enum.map(blocks, &block_id/1)

  defp owner(nil), do: :top

  defp owner(%{"type" => "section"} = section),
    do: {block_id(section), Map.fetch(section, "layout")}

  defp owner(parent), do: {block_id(parent), :not_a_section}

  # Every block carrying `id` where `Patch` can reach it, with the block holding it
  # (`nil` at the top level), in document order. A map under another key (a mark, a
  # reference, a layout entry) is not a block and is not read.
  defp located(blocks, id), do: blocks |> locate(id, nil, []) |> Enum.reverse()

  defp locate(blocks, id, parent, acc) when is_list(blocks) do
    Enum.reduce(blocks, acc, fn block, acc ->
      acc = if block_id(block) == id, do: [{block, parent} | acc], else: acc

      block
      |> Patch.child_lists()
      |> Enum.reduce(acc, &locate(&1, id, block, &2))
    end)
  end

  defp locate(_not_a_list, _id, _parent, acc), do: acc

  defp envelope(:error), do: :absent
  defp envelope({:ok, %{} = body}), do: {:map, Map.drop(body, ["blocks", "html"])}
  defp envelope({:ok, body}) when is_list(body), do: :list
  defp envelope({:ok, body}), do: {:value, body}

  defp block_id(%{} = block), do: Map.get(block, "id")
  defp block_id(_block), do: nil
end
