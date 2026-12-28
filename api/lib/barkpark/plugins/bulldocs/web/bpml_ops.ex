defmodule Barkpark.Plugins.Bulldocs.Web.BpmlOps do
  @moduledoc """
  Block ops whose payload is spelled as BPML:
  `{"op":"replace-block","id":…,"bpml":"<callout …>"}`.
  """

  alias Barkpark.PortableDoc.Bpml
  alias Barkpark.PortableDoc.Bpml.ListItems

  @doc """
  `ops` with each fragment as the block it spells. It must parse to EXACTLY one
  block — one op, one block, so op receipts and counts stay truthful; multi-block
  edits are multiple ops. A fragment may not bring in a list whose `task` is
  another text than the replaced block holds (`ListItems.check_tasks/2`); `stored`
  reads the Paper's blocks, and is asked only when a fragment holds one.
  """
  @spec expand([map()], (-> [map()])) ::
          {:ok, [map()]} | {:error, [map()]} | {:refused, map()}
  def expand(ops, stored) do
    with {:ok, ops} <- parsed(ops), :ok <- check(ops, stored) do
      {:ok, Enum.map(ops, fn {op, _fragment?} -> op end)}
    end
  end

  defp check(ops, stored) do
    fragments = for {op, true} <- ops, do: op

    case check_tasks(fragments, []) do
      :ok -> :ok
      _refused -> check_tasks(fragments, stored.())
    end
  end

  # Each against the block it replaces, wherever in the Paper that is.
  defp check_tasks(fragments, stored) do
    Enum.find_value(fragments, :ok, fn %{"block" => block} = op ->
      before = if op["op"] == "replace-block", do: find(stored, op["id"])
      # The fragment may leave the id out: the op names the block.
      block = if before, do: Map.put(block, "id", op["id"]), else: block

      case ListItems.check_tasks([block], List.wrap(before)) do
        :ok -> nil
        refused -> refused
      end
    end)
  end

  defp find(_stored, id) when not is_binary(id), do: nil
  defp find(%{"id" => id, "type" => _} = block, id), do: block
  defp find(%{} = map, id), do: map |> Map.values() |> Enum.find_value(&find(&1, id))
  defp find(list, id) when is_list(list), do: Enum.find_value(list, &find(&1, id))
  defp find(_other, _id), do: nil

  defp parsed(ops) do
    ops
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn
      {%{"bpml" => bpml} = op, idx}, {:ok, acc} when is_binary(bpml) ->
        case Bpml.parse_blocks(bpml) do
          {:ok, [block]} ->
            {:cont, {:ok, [{op |> Map.delete("bpml") |> Map.put("block", block), true} | acc]}}

          {:ok, blocks} ->
            {:halt,
             {:error,
              [
                %{
                  code: "bpml-fragment-arity",
                  message:
                    "op #{idx} bpml fragment parsed to #{length(blocks)} blocks — an op carries exactly one",
                  line: 1,
                  hint: "split into one op per block"
                }
              ]}}

          {:error, errors} ->
            {:halt, {:error, Enum.map(errors, &Map.put(&1, :op_index, idx))}}
        end

      {op, _idx}, {:ok, acc} ->
        {:cont, {:ok, [{op, false} | acc]}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end
end
