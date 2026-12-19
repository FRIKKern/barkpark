defmodule Barkpark.PortableDoc.Bpml.Diff do
  @moduledoc """
  Old blocks → new blocks as a DocPatchOp batch (BPML masterplan W3). The
  working copy's keystone: `bp paper push` sends an edited BPML document and
  the server derives the ops here — nobody hand-writes an op, and the op
  vocabulary stays the only write path.

  Pure and self-verifying: `derive/2` id-keys both lists (minting ids for new
  blocks via the same `BlockIds.ensure_block_ids/1` every write path uses —
  `Content.Papers.BlockOps.ensure_block_ids/1` is a delegate to it),
  emits removes → then a single left-to-right walk that inserts, moves and
  replaces — and then PROVES the batch by replaying it through
  `Patch.apply_patches/2`: a batch that does not reproduce the target
  exactly is refused (`{:error, :diff_verification_failed}`), never applied.
  Top-level granularity on purpose: a change inside a section replaces the
  section block wholesale (`replace-block` is total), which keeps the derivation
  obviously correct at the cost of coarser ops. A block that leaves a section
  for the top level is inserted only after the block it left is replaced, so
  the insert never finds its id still nested (#28401).
  """

  alias Barkpark.PortableDoc.BlockIds
  alias Barkpark.PortableDoc.Patch

  # The key a pushed block is matched to its stored block by, at every depth
  # `BlockIds.ensure_block_ids/1` mints it.
  @match_key "id"

  @doc """
  The keys a push needs to match a pushed block to its stored one. A reader's
  view that hides one of them cannot be pushed (`Papers.BpmlView` refuses it).
  """
  def match_keys, do: [@match_key]

  @doc """
  `{:ok, minted_new_blocks, ops}` — ops transform `old` into `minted_new_blocks`
  (the caller persists ops and treats `minted_new_blocks` as the result truth) —
  or `{:error, :diff_verification_failed}` if the replay proof fails.
  `{:ok, new, []}` means the documents are already equal.

  `shown` is the blocks the pull printed for `old`, read back from its text
  (`Papers.BpmlView`); a pushed block that spells the same as its shown block
  was not edited. There is no default: a caller that has no view refuses the
  push rather than diff against `old`.
  """
  @spec derive([map()], [map()], [map()]) ::
          {:ok, [map()], [op :: map()]} | {:error, :diff_verification_failed}
  def derive(old, new, shown) when is_list(old) and is_list(new) and is_list(shown),
    do: derive_target(old, target(old, new, shown))

  @doc """
  The blocks `derive/3` writes, before any op derives: `new` with ids minted
  and every unedited block replaced by its stored bytes.
  """
  @spec target([map()], [map()], [map()]) :: [map()]
  def target(old, new, shown) when is_list(old) and is_list(new) and is_list(shown) do
    new
    |> BlockIds.ensure_block_ids()
    |> keep_unedited(old, shown)
  end

  @doc "`derive/3` from a `target/3` already computed."
  @spec derive_target([map()], [map()]) ::
          {:ok, [map()], [op :: map()]} | {:error, :diff_verification_failed}
  def derive_target(old, new) when is_list(old) and is_list(new) do
    if old == new do
      {:ok, new, []}
    else
      {lifts, old_after} = lifts(old, new)
      verify(old, new, removes(old, new) ++ lifts ++ walk(old_after, new))
    end
  end

  # AN UNEDITED BLOCK KEEPS ITS STORED BYTES (Run-4 round-trip matrix).
  #
  # The parser emits the CANONICAL spelling of a block, and the store holds
  # whatever dialect wrote it: object marks (`%{"type" => "bold"}`) where BPML
  # reads back `"strong"`, an empty step with no `blocks` key where the parser
  # adds `[]`, a `role`/`locked` the grammar cannot spell. Compared by full map
  # equality, every such block derived a `replace-block` on a push nobody
  # edited — rewriting stored data (and, for a locked block, a refused batch).
  #
  # A pushed block whose BPML spelling equals the spelling of the block the
  # pull SHOWED was not edited: the author can only change what the pull
  # printed. So it is replaced by the stored block before the diff, and derives
  # no op. A block the printer cannot spell is compared by map equality.
  #
  # A block lifted out of a section to the top level (#28401) is matched to
  # its stored and shown block below the top by id — only when that id sits
  # exactly once in the stored blocks, in the shown blocks and in the push.
  # An id held twice keeps the pushed block.
  defp keep_unedited(new, old, shown) do
    old_by_id = Map.new(old, &{&1[@match_key], &1})
    shown_by_id = Map.new(shown, &{&1[@match_key], &1})
    old_below = unique_below(old)
    shown_below = unique_below(shown)
    pushed_counts = new |> all_blocks() |> Enum.frequencies_by(& &1[@match_key])

    Enum.map(new, fn block ->
      id = block[@match_key]

      case Map.fetch(old_by_id, id) do
        {:ok, stored} when stored != block ->
          if same_spelling?(Map.get(shown_by_id, id, stored), block),
            do: stored,
            else: block

        {:ok, _same} ->
          block

        :error ->
          with 1 <- Map.get(pushed_counts, id),
               {:ok, stored} <- Map.fetch(old_below, id),
               {:ok, shown_block} <- Map.fetch(shown_below, id),
               true <- same_spelling?(shown_block, block) do
            stored
          else
            _ -> block
          end
      end
    end)
  end

  # Every block held below the top level whose id sits exactly once in all of
  # `blocks`, by id.
  defp unique_below(blocks) do
    counts = blocks |> all_blocks() |> Enum.frequencies_by(& &1[@match_key])

    blocks
    |> Enum.flat_map(&blocks_below/1)
    |> Enum.filter(&(is_binary(&1[@match_key]) and counts[&1[@match_key]] == 1))
    |> Map.new(&{&1[@match_key], &1})
  end

  defp all_blocks(blocks), do: Enum.flat_map(blocks, &[&1 | blocks_below(&1)])

  defp blocks_below(%{} = block),
    do: block |> Map.delete(@match_key) |> Map.values() |> maps_in()

  defp maps_in(values) when is_list(values) do
    Enum.flat_map(values, fn
      %{@match_key => _} = map -> [map | blocks_below(map)]
      %{} = map -> blocks_below(map)
      list when is_list(list) -> maps_in(list)
      _ -> []
    end)
  end

  defp same_spelling?(a, b) do
    Barkpark.PortableDoc.Bpml.print_blocks([a]) == Barkpark.PortableDoc.Bpml.print_blocks([b])
  rescue
    _ -> false
  end

  defp removes(old, new) do
    keep = MapSet.new(new, & &1[@match_key])

    old
    |> Enum.reject(&MapSet.member?(keep, &1[@match_key]))
    |> Enum.map(&%{"op" => "remove-block", "id" => &1[@match_key]})
  end

  # A kept top-level block that holds, below it, the id of a block the push
  # puts at the top level is replaced first: Patch refuses an insert whose id
  # still sits anywhere in the blocks. The walk then reads it as replaced.
  defp lifts(old, new) do
    old_top = MapSet.new(old, & &1[@match_key])

    lifted =
      new
      |> Enum.map(& &1[@match_key])
      |> Enum.reject(&MapSet.member?(old_top, &1))
      |> MapSet.new()

    new_by_id = Map.new(new, &{&1[@match_key], &1})

    lifts? = fn block ->
      wanted = Map.get(new_by_id, block[@match_key])
      wanted not in [nil, block] and not MapSet.disjoint?(nested_ids(block), lifted)
    end

    ops =
      for block <- old,
          lifts?.(block),
          do: %{
            "op" => "replace-block",
            "id" => block[@match_key],
            "block" => new_by_id[block[@match_key]]
          }

    {ops, Enum.map(old, &if(lifts?.(&1), do: new_by_id[&1[@match_key]], else: &1))}
  end

  defp nested_ids(%{} = block) do
    block
    |> Map.delete(@match_key)
    |> Map.values()
    |> nested_ids()
    |> MapSet.new()
  end

  defp nested_ids(values) when is_list(values) do
    Enum.flat_map(values, fn
      %{} = map -> [map[@match_key] | MapSet.to_list(nested_ids(map))]
      list when is_list(list) -> nested_ids(list)
      _ -> []
    end)
  end

  # One pass over the DESIRED list, simulating the working order as ops land:
  # every desired block must sit directly after `prev` (nil = head) with the
  # desired content.
  defp walk(old, new) do
    keep = MapSet.new(new, & &1[@match_key])
    old_by_id = Map.new(old, &{&1[@match_key], &1})

    sim =
      old
      |> Enum.filter(&MapSet.member?(keep, &1[@match_key]))
      |> Enum.map(& &1[@match_key])

    {ops, _sim, _prev} =
      Enum.reduce(new, {[], sim, nil}, fn block, {ops, sim, prev} ->
        id = block[@match_key]
        expected = if prev == nil, do: 0, else: Enum.find_index(sim, &(&1 == prev)) + 1

        cond do
          id not in sim and prev == nil ->
            # New block at the very head: append lands it last, the move lifts
            # it to the front (insert-after has no head form).
            ops = [
              %{"op" => "move-block", "id" => id, "after" => nil},
              %{"op" => "append-block", "block" => block} | ops
            ]

            {ops, List.insert_at(sim, 0, id), id}

          id not in sim ->
            ops = [%{"op" => "insert-after", "afterId" => prev, "block" => block} | ops]
            {ops, List.insert_at(sim, expected, id), id}

          true ->
            at = Enum.find_index(sim, &(&1 == id))

            {ops, sim} =
              if at == expected do
                {ops, sim}
              else
                sim =
                  sim
                  |> List.delete(id)
                  |> List.insert_at(
                    if(prev == nil,
                      do: 0,
                      else: Enum.find_index(List.delete(sim, id), &(&1 == prev)) + 1
                    ),
                    id
                  )

                {[%{"op" => "move-block", "id" => id, "after" => prev} | ops], sim}
              end

            ops =
              if Map.fetch!(old_by_id, id) == block do
                ops
              else
                [%{"op" => "replace-block", "id" => id, "block" => block} | ops]
              end

            {ops, sim, id}
        end
      end)

    Enum.reverse(ops)
  end

  # The replay proof: the batch must reproduce the target byte-equal.
  defp verify(old, new, ops) do
    case Patch.apply_patches(old, ops) do
      {:ok, ^new} -> {:ok, new, ops}
      _ -> {:error, :diff_verification_failed}
    end
  end
end
