defmodule Barkpark.Content.Papers.BlockOps.LayoutVerbs do
  @moduledoc """
  Where the five seam 2 verbs (`place`, `relate`, `unrelate`, `pin-frame` and
  `turn-into`, `Barkpark.PortableDoc.Patch`) land on the paper write path.

  `BlockOps` applies an op, then asks which block it changed: that block feeds
  the delta fragment, the receipt's block ids and the frame the editor
  re-places. Its own clauses answer for the block-list ops; every other op
  comes here.

  - `place`, `relate`, `unrelate` and `pin-frame` rewrite one section's
    `layout`, so the affected block is the section (`"section"`).
  - `turn-into` rewrites one block in place, so it is that block (`"id"`).

  `position` is the block's top-level index, or `nil` when it sits deeper, as
  for `patch-block`. Any other op is `{:error, {:invalid_op, op}}`, the refusal
  `BlockOps` gives a verb it does not know.
  """

  alias Barkpark.PortableDoc.Patch

  @doc "The block `op` changed, read from `blocks`, the list after the op."
  @spec locate(map(), list()) ::
          {:ok, %{block: map() | nil, block_id: String.t(), position: non_neg_integer() | nil}}
          | {:error, {:invalid_op, term()}}
  def locate(%{"op" => kind, "section" => id}, blocks)
      when kind in ["place", "relate", "unrelate", "pin-frame"] and is_binary(id),
      do: located(blocks, id)

  def locate(%{"op" => "turn-into", "id" => id}, blocks) when is_binary(id),
    do: located(blocks, id)

  def locate(op, _blocks), do: {:error, {:invalid_op, op}}

  defp located(blocks, id) do
    position = Enum.find_index(blocks, &match?(%{"id" => ^id}, &1))
    {:ok, %{block: find(blocks, id), block_id: id, position: position}}
  end

  # Patch's own walk, so the block found is the one the verb rewrote, at any
  # depth Patch reaches. The callback refuses at once, so nothing is rebuilt.
  defp find(blocks, id) do
    case Patch.update_block(blocks, id, &{:error, {:found, &1}}) do
      {:error, {:found, block}} -> block
      _not_found -> nil
    end
  end
end
