defmodule Barkpark.Content.Papers.BlockOps.BlockFence do
  @moduledoc """
  The compare behind `fence: :blocks` on a Paper field batch (`BlockOps`).

  A batch cut against an older rev applies to the current field only when
  everything it reads is the same at that rev as now:

  - every block it names (target, anchor, section, the id it inserts) and every
    block its payload carries below that (the children a `patch-block` writes, a
    replacement's or an insert's subtree, at any depth), found where `Patch` can
    address it, compared exactly;
  - for `remove-block`, the block's parent and that section's `layout`, since
    removing a section child also drops its places there;
  - for a `move-block` outside a section, the order of the top-level blocks,
    since the move rewrites that order;
  - for a batch that removes a block and also inserts one (`append-block`,
    `insert-after`, any op carrying a removed id back in, or any op whose payload
    carries nested blocks), the order of the top-level blocks and the path down to
    each removed block and each place the batch inserts at: at every container on
    the way, its id, the slot the path takes (a `columns` cell by its index, a
    `steps` or `tabs` row by its index) and the ids in every one of its slots.
    Together they are a move, and a concurrent move of that block, or of the cells
    and rows around it, would be undone;
  - the field body around the block list (every key but `blocks` and `html`,
    which the write rebuilds), so a key another editor set there is not dropped.
    A body with no block list (an `html`-only body, say) is compared whole: the
    write replaces it, so another editor's `html` there is not dropped either.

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
      {:ok, deps} -> {:ok, Enum.uniq(deps ++ reinsertion(ops))}
      :error -> :error
    end
  end

  # A batch that removes a block and inserts one is a move however it is spelled
  # (`remove-block p2` then `insert-after p3` carrying p2, or a `patch-block` writing p2
  # into a container's blocks, or a replacement subtree carrying it: an op whose payload
  # carries nested blocks inserts). It reads the top-level order a `move-block` reads,
  # and the path down to each removed block and each block it inserts at or into.
  defp reinsertion(ops) do
    removed = for %{"op" => "remove-block", "id" => id} <- ops, is_binary(id), do: id
    inserting = Enum.filter(ops, &inserts?(&1, removed))

    if removed != [] and inserting != [] do
      at = for op <- inserting, id <- [op["afterId"], op["id"]], is_binary(id), do: id
      [:top_order | Enum.map(Enum.uniq(removed ++ at), &{:path, &1})]
    else
      []
    end
  end

  defp inserts?(op, removed) do
    op["op"] in ["append-block", "insert-after"] or inserted_id(op) in removed or
      nested_ids(op) != []
  end

  defp inserted_id(%{"block" => %{"id" => id}}) when is_binary(id), do: id
  defp inserted_id(_op), do: nil

  # The ids of the blocks an op's payload carries below the block it names: under its
  # `patch` and inside its `block`, at any depth. A block is a map with a string `id`
  # and `type`; reading one more map as a block only compares more.
  defp nested_ids(op) do
    below = fn
      %{} = map -> Map.values(map)
      _other -> []
    end

    (below.(Map.get(op, "patch")) ++ below.(Map.get(op, "block")))
    |> Enum.flat_map(&carried_ids/1)
    |> Enum.uniq()
  end

  defp carried_ids(list) when is_list(list), do: Enum.flat_map(list, &carried_ids/1)

  defp carried_ids(%{} = map) do
    own =
      case map do
        %{"id" => id, "type" => type} when is_binary(id) and is_binary(type) -> [id]
        _not_a_block -> []
      end

    own ++ Enum.flat_map(Map.values(map), &carried_ids/1)
  end

  defp carried_ids(_value), do: []

  defp op_dependencies(%{"op" => kind} = op) when is_binary(kind) do
    with {:ok, ids} <- named_ids(op, kind) do
      {:ok, Enum.map(Enum.uniq(ids ++ nested_ids(op)), &{:block, &1}) ++ structure(op, kind)}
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

  defp read(blocks, {:block, id}),
    do: for({block, _parent, _path} <- located(blocks, id), do: block)

  defp read(blocks, {:owner, id}),
    do: for({_block, parent, _path} <- located(blocks, id), do: owner(parent))

  defp read(blocks, :top_order), do: Enum.map(blocks, &block_id/1)

  defp read(blocks, {:path, id}),
    do: for({_block, _parent, path} <- located(blocks, id), do: path)

  defp owner(nil), do: :top

  defp owner(%{"type" => "section"} = section),
    do: {block_id(section), Map.fetch(section, "layout")}

  defp owner(parent), do: {block_id(parent), :not_a_section}

  # Every block carrying `id` where `Patch` can reach it, in document order, with the
  # block holding it (`nil` at the top level) and its path from the top: one step per
  # container above it, `{container id, the slot it is in, every slot of the container
  # with the ids in it}`. A cell swap changes the slot; a cell's or row's blocks moving
  # changes the ids. A map under another key (a mark, a reference, a layout entry) is not
  # a block and is not read.
  defp located(blocks, id), do: blocks |> locate(id, nil, [], []) |> Enum.reverse()

  defp locate(blocks, id, parent, path, acc) when is_list(blocks) do
    Enum.reduce(blocks, acc, fn block, acc ->
      acc = if block_id(block) == id, do: [{block, parent, path} | acc], else: acc
      slots = Patch.visible_slots(block)
      shape = for {slot, children} <- slots, do: {slot, Enum.map(children, &block_id/1)}

      Enum.reduce(slots, acc, fn {slot, children}, acc ->
        locate(children, id, block, path ++ [{block_id(block), slot, shape}], acc)
      end)
    end)
  end

  defp locate(_not_a_list, _id, _parent, _path, acc), do: acc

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
