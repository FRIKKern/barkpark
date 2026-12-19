defmodule Barkpark.PortableDoc.Bpml.WriteWall.TreeIds do
  @moduledoc """
  A block id names one block in the whole paper, at every depth
  (FRIKKern/barkpark#28411). The top-level rule in `WriteWall` sees only the
  outer list; this one walks every child list a block holds: a section's
  `blocks`, a `children` body, a figure's `child`, steps and tabs rows,
  columns, and a widget's `slots` (a callout body). List items are not blocks
  and keep their own ids.

  A push whose blocks hold an id twice is refused by name, with the id and the
  path of every block that holds it, unless the stored paper already repeats
  that id in the same seats. A seat is the list a holder sits in, named by the
  nearest enclosing block's id (or its path when it has none), so a block
  added above does not move it. An old paper keeps its repeats and stays
  pushable; a new holder of a repeated id is refused even when another repeat
  is renamed away and the count stays the same.
  """

  @containers ~w(blocks children steps tabs)

  @doc "`:ok`, or the refusal for `result` holding an id twice outside the seats `stored` repeats it in."
  @spec check([map()], [map()]) :: :ok | {:refused, map()}
  def check(result, stored) when is_list(result) and is_list(stored) do
    held = stored |> holders() |> Enum.group_by(&elem(&1, 0), &elem(&1, 2))

    result
    |> holders()
    |> Enum.group_by(&elem(&1, 0), &Tuple.delete_at(&1, 0))
    |> Enum.filter(fn {id, at} -> length(at) > 1 and new_seat?(at, Map.get(held, id, [])) end)
    |> Enum.sort_by(fn {_id, [{first, _seat} | _]} -> first end)
    |> case do
      [] -> :ok
      [{id, at} | _] -> refuse(id, Enum.map(at, &elem(&1, 0)))
    end
  end

  # Whether `at` seats a holder the stored paper has no holder for, counted.
  defp new_seat?(at, stored_seats) do
    at |> Enum.map(&elem(&1, 1)) |> Kernel.--(stored_seats) |> Enum.any?()
  end

  # Every `{id, path, seat}` in `blocks`, at every depth, in document order.
  defp holders(blocks), do: list(blocks, "blocks", "blocks")

  defp list(nodes, path, seat) do
    nodes
    |> Enum.with_index()
    |> Enum.flat_map(fn {node, i} -> walk(node, "#{path}[#{i}]", seat) end)
  end

  defp walk(%{} = node, path, seat) do
    {own, anchor} =
      case node do
        %{"id" => id} when is_binary(id) and id != "" -> {[{id, path, seat}], "#" <> id}
        _ -> {[], path}
      end

    own ++ Enum.flat_map(Enum.sort(node), &nested(&1, path, anchor))
  end

  defp walk(_other, _path, _seat), do: []

  defp nested({key, children}, path, anchor) when key in @containers and is_list(children),
    do: list(children, "#{path}.#{key}", "#{anchor}.#{key}")

  defp nested({"child", %{} = child}, path, anchor),
    do: walk(child, "#{path}.child", "#{anchor}.child")

  defp nested({"columns", columns}, path, anchor) when is_list(columns) do
    columns
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {children, i} when is_list(children) ->
        list(children, "#{path}.columns[#{i}]", "#{anchor}.columns[#{i}]")

      _opaque ->
        []
    end)
  end

  defp nested({"slots", %{} = slots}, path, anchor) do
    for {name, children} <- Enum.sort(slots),
        is_list(children),
        entry <- list(children, "#{path}.slots.#{name}", "#{anchor}.slots.#{name}"),
        do: entry
  end

  defp nested(_pair, _path, _anchor), do: []

  defp refuse(id, at) do
    {:refused,
     %{
       code: "bpml",
       message:
         ~s(block id "#{id}" is held by #{named(at)}; an id names one block in the whole paper),
       hint: "give the new block its own id, or leave the id off it",
       paths: at
     }}
  end

  defp named(at) do
    {init, [last]} = Enum.split(at, -1)
    Enum.join(init, ", ") <> " and by " <> last
  end
end
