defmodule Barkpark.Content.Papers.BlockOps.BlockFence do
  @moduledoc """
  The compare behind `fence: :blocks` on a Paper field batch (`BlockOps`).

  A batch cut against an older rev applies to the current field only when
  everything it reads is the same at that rev as now:

  - every block it names (target, anchor, section, the id it inserts) and every
    block its payload puts in a block slot below that, compared exactly. A slot is
    where `Patch` reads child blocks (`Patch.visible_slots/1`: a section's or
    expandable's blocks, a `columns` cell, a `steps` or `tabs` row, a `figure`
    child, a terminal's children), in a `block` it inserts or replaces with and in
    the `patch` or `set` of a `patch-block`, at any depth. A map under any other key
    (a reference, a mark, a layout entry) is not a block and is not read;
  - for `remove-block`, the block's parent and that section's `layout`, since
    removing a section child also drops its places there;
  - for a batch that changes the shape of the tree, the skeleton of the whole
    field: every block's id and, under each of its slots, the ids in it, at every
    depth. A batch changes the shape when it removes, inserts, appends, moves or
    turns a block into another type, replaces a block with one of another id or
    one that holds blocks, or patches a block's slots (`patch` or `set`). However
    the batch spells it (a remove and an insert, three replacements that swap two
    blocks through a spare id, a patch writing a block back into a container, a
    lone remove), it was cut against an order and cells another editor may have
    rearranged since. Text written into a block does not change the skeleton, so
    a concurrent edit of another block's text does not refuse it;
  - the field body around the block list (every key but `blocks` and `html`,
    which the write rebuilds), so a key another editor set there is not dropped.
    A body with no block list (an `html`-only body, say) is compared whole: the
    write replaces it, so another editor's `html` there is not dropped either.

  An op naming a block by anything but a string cannot be compared, so the batch
  is refused.
  """

  alias Barkpark.PortableDoc.Patch

  @id_keys ["id", "afterId", "after", "section", "section_id"]

  # Ops that change the tree's shape whatever they carry.
  @reshaping ["append-block", "insert-after", "remove-block", "move-block", "turn-into"]

  # The keys a `patch-block` writes child blocks under, on one container type or another.
  @slot_keys ["blocks", "children", "steps", "tabs", "columns", "child"]
  @container_types ["section", "expandable", "steps", "tabs", "columns", "figure", "terminal"]

  @doc """
  True when `ops` reads the same in the field as it was (`before_body`, a
  `Map.fetch/2` result, and its blocks `before`) as in the field now.
  """
  @spec unchanged?(:error | {:ok, term()}, :error | {:ok, term()}, list(), list(), list()) ::
          boolean()
  def unchanged?(before_body, now_body, _before, _now, _ops) when before_body === now_body,
    do: true

  def unchanged?(before_body, now_body, before, now, ops) do
    case dependencies(ops, before) do
      {:ok, deps} ->
        envelope(before_body) === envelope(now_body) and
          Enum.all?(deps, &(read(before, &1) === read(now, &1)))

      :error ->
        false
    end
  end

  defp dependencies(ops, before) do
    ops
    |> Enum.reduce_while({:ok, []}, fn op, {:ok, acc} ->
      case op_dependencies(op) do
        {:ok, deps} -> {:cont, {:ok, acc ++ deps}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, deps} ->
        shape = if Enum.any?(ops, &reshapes?(&1, before)), do: [:skeleton], else: []
        {:ok, Enum.uniq(shape ++ deps)}

      :error ->
        :error
    end
  end

  defp reshapes?(%{"op" => kind}, _before) when kind in @reshaping, do: true

  defp reshapes?(%{"op" => "replace-block", "id" => id, "block" => block}, before),
    do:
      not match?(%{"id" => ^id}, block) or slot_blocks(block) != [] or
        Enum.any?(located(before, id), fn {target, _parent} -> slot_blocks(target) != [] end)

  defp reshapes?(%{"op" => "patch-block"} = op, _before),
    do:
      Enum.any?(payloads(op), fn payload -> Enum.any?(@slot_keys, &Map.has_key?(payload, &1)) end)

  defp reshapes?(_op, _before), do: false

  defp op_dependencies(%{"op" => kind} = op) when is_binary(kind) do
    with {:ok, ids} <- named_ids(op, kind) do
      {:ok, Enum.map(Enum.uniq(ids ++ carried_ids(op)), &{:block, &1}) ++ structure(op, kind)}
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

  # The ids of the blocks an op's payload puts in a block slot, at any depth: below the
  # `block` it carries, and in the slots its `patch` or `set` writes, read the way `Patch`
  # reads that slot on whichever container type holds the key.
  defp carried_ids(op) do
    below_block =
      case Map.get(op, "block") do
        %{} = block -> slot_blocks(block)
        _none -> []
      end

    written =
      for payload <- payloads(op),
          type <- @container_types,
          child <- slot_blocks(Map.put(payload, "type", type)),
          do: child

    (below_block ++ written) |> Enum.flat_map(&subtree_ids/1) |> Enum.uniq()
  end

  defp payloads(op), do: for(key <- ["patch", "set"], %{} = p <- [Map.get(op, key)], do: p)

  defp subtree_ids(%{} = block) do
    own = if is_binary(block_id(block)), do: [block_id(block)], else: []
    own ++ Enum.flat_map(slot_blocks(block), &subtree_ids/1)
  end

  defp subtree_ids(_not_a_block), do: []

  defp slot_blocks(block),
    do: for({_slot, children} <- Patch.visible_slots(block), child <- children, do: child)

  defp structure(%{"id" => id}, "remove-block"), do: [{:owner, id}]
  defp structure(_op, _kind), do: []

  defp read(blocks, {:block, id}),
    do: for({block, _parent} <- located(blocks, id), do: block)

  defp read(blocks, {:owner, id}),
    do: for({_block, parent} <- located(blocks, id), do: owner(parent))

  defp read(blocks, :skeleton), do: skeleton(blocks)

  defp owner(nil), do: :top

  defp owner(%{"type" => "section"} = section),
    do: {block_id(section), Map.fetch(section, "layout")}

  defp owner(parent), do: {block_id(parent), :not_a_section}

  # Each block's id, and under each of its slots (as `Patch.visible_slots/1` names it) the
  # skeleton of the blocks there.
  defp skeleton(blocks) do
    for block <- blocks do
      {block_id(block),
       for({slot, children} <- Patch.visible_slots(block), do: {slot, skeleton(children)})}
    end
  end

  # Every block carrying `id` where `Patch` can reach it, in document order, with the
  # block holding it (`nil` at the top level).
  defp located(blocks, id), do: blocks |> locate(id, nil, []) |> Enum.reverse()

  defp locate(blocks, id, parent, acc) do
    Enum.reduce(blocks, acc, fn block, acc ->
      acc = if block_id(block) == id, do: [{block, parent} | acc], else: acc

      Enum.reduce(Patch.visible_slots(block), acc, fn {_slot, children}, acc ->
        locate(children, id, block, acc)
      end)
    end)
  end

  defp envelope(:error), do: :absent
  # `html` is the projection of a block list and is rebuilt with it; without a list
  # under `blocks` it is the body itself.
  defp envelope({:ok, %{"blocks" => blocks} = body}) when is_list(blocks),
    do: {:blocks, Map.drop(body, ["blocks", "html"])}

  defp envelope({:ok, %{} = body}), do: {:map, body}
  defp envelope({:ok, body}) when is_list(body), do: :list
  defp envelope({:ok, body}), do: {:value, body}

  defp block_id(%{} = block), do: Map.get(block, "id")
  defp block_id(_block), do: nil
end
