defmodule Barkpark.PortableDoc.Bpml.WriteWall.TreeIds do
  @moduledoc """
  A block id names one block in the whole paper, at every depth
  (FRIKKern/barkpark#28411). The top-level rule in `WriteWall` sees only the
  outer list; this one walks every child list a block holds: a section's
  `blocks`, a `children` body, a figure's `child`, steps and tabs rows,
  columns, and a widget's `slots` (a callout body). List items are not blocks
  and keep their own ids.

  A push whose blocks hold an id more often than the stored paper does is
  refused by name, with the id and the path of each block that holds it. An id
  the stored paper already repeats, as often, is left to the rules that read
  it, so an old paper stays pushable.
  """

  @containers ~w(blocks children steps tabs)

  @doc "`:ok`, or the refusal for `result` adding a repeat of an id `stored` holds fewer times."
  @spec check([map()], [map()]) :: :ok | {:refused, map()}
  def check(result, stored) when is_list(result) and is_list(stored) do
    held = stored |> paths() |> Enum.map(&elem(&1, 0)) |> Enum.frequencies()

    result
    |> paths()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.filter(fn {id, at} -> length(at) > max(1, Map.get(held, id, 0)) end)
    |> Enum.sort_by(fn {_id, [first | _]} -> first end)
    |> case do
      [] -> :ok
      [{id, at} | _] -> refuse(id, at)
    end
  end

  # Every `{id, path}` in `blocks`, at every depth, in document order.
  defp paths(blocks), do: list(blocks, "blocks")

  defp list(nodes, path) do
    nodes
    |> Enum.with_index()
    |> Enum.flat_map(fn {node, i} -> walk(node, "#{path}[#{i}]") end)
  end

  defp walk(%{} = node, path) do
    own =
      case node do
        %{"id" => id} when is_binary(id) and id != "" -> [{id, path}]
        _ -> []
      end

    own ++ Enum.flat_map(Enum.sort(node), &nested(&1, path))
  end

  defp walk(_other, _path), do: []

  defp nested({key, children}, path) when key in @containers and is_list(children),
    do: list(children, "#{path}.#{key}")

  defp nested({"child", %{} = child}, path), do: walk(child, "#{path}.child")

  defp nested({"columns", columns}, path) when is_list(columns) do
    columns
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {children, i} when is_list(children) -> list(children, "#{path}.columns[#{i}]")
      _opaque -> []
    end)
  end

  defp nested({"slots", %{} = slots}, path) do
    for {name, children} <- Enum.sort(slots),
        is_list(children),
        entry <- list(children, "#{path}.slots.#{name}"),
        do: entry
  end

  defp nested(_pair, _path), do: []

  defp refuse(id, [first, second | _] = at) do
    {:refused,
     %{
       code: "bpml",
       message:
         ~s(block id "#{id}" is held by #{first} and by #{second}; an id names one block in the whole paper),
       hint: "give the new block its own id, or leave the id off it",
       paths: at
     }}
  end
end
