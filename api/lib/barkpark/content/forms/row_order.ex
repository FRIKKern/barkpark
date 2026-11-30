defmodule Barkpark.Content.Forms.RowOrder do
  @moduledoc """
  The rows of an array of keyed rows when a post meets another editor's
  save of them (task-e60262c0548ddcce, task-1ced2d751f4038fb).

  A post that left the page before another editor moved, inserted or
  removed rows carries them as its form was drawn. A post moves, inserts and
  removes no rows: each is its own press (`array_op`). So when the post's
  keys are the base's, in the base's order, and the store holds other keys
  or another order, the store's rows stand, in its order (`theirs/3`).

  A press A made before A's page heard B's insert or removal changed the
  set or order too, and it wrote A's whole list: B's removed row came
  back, or B's inserted row was dropped (task-6547318e3684303f). The two
  are now woven: A's adds, removals and order onto the store's
  (`weave/3`). When both sides reordered the rows they share, A's press is
  written as posted, as before.

  A value read for a post's row is then read from the row of its `_key`
  (`as_posted/2`), not from the row the store holds at the post's index.
  """

  @doc """
  `{:ok, keys}` when the store (`theirs`) moved, inserted or removed rows
  since the base: the store's keys in its order when the post (`mine`)
  kept the base's rows in the base's order, else both sides' changes
  woven (`weave/3`). `:posted` when the store changed none, or both
  reordered the rows they share.
  """
  @spec theirs(list(), list(), list()) :: {:ok, [String.t()]} | :posted
  def theirs(mine, base, theirs) when is_list(mine) and is_list(base) and is_list(theirs) do
    {m, b, t} = {keys(mine), keys(base), keys(theirs)}

    cond do
      t == b or not Enum.all?(m ++ b ++ t, &is_binary/1) -> :posted
      not (unique?(m) and unique?(b) and unique?(t)) -> :posted
      m == b -> {:ok, t}
      true -> weave(m, b, t)
    end
  end

  def theirs(_mine, _base, _theirs), do: :posted

  # Both sides changed the rows. Each side's removals and adds are kept;
  # the order of the rows both hold is the side's that reordered them (the
  # store's when neither did). An added row goes after the row before it on
  # its own side, or first.
  defp weave(m, b, t) do
    {m_moved?, t_moved?} = {moved?(m, b), moved?(t, b)}

    cond do
      m_moved? and t_moved? -> :posted
      # A row both sides hold that the base did not (the post carries the
      # store's insert: a desk Save posts the form the socket took it in)
      # is one row, put in once (#29412 regression, retarget INS+EDIT).
      m_moved? -> {:ok, put_after(m -- (b -- t), (t -- b) -- m, t)}
      true -> {:ok, put_after(t -- (b -- m), (m -- b) -- t, m)}
    end
  end

  # Whether `side` holds the rows it shares with `base` in another order.
  defp moved?(side, base) do
    shared = MapSet.new(side) |> MapSet.intersection(MapSet.new(base))

    Enum.filter(side, &MapSet.member?(shared, &1)) !=
      Enum.filter(base, &MapSet.member?(shared, &1))
  end

  # `into` with each of `added` put after the row before it in `from`.
  defp put_after(into, added, from) do
    added = MapSet.new(added)

    from
    |> Enum.reduce({into, nil}, fn key, {acc, prev} ->
      cond do
        not MapSet.member?(added, key) -> {acc, if(key in acc, do: key, else: prev)}
        is_nil(prev) -> {[key | acc], key}
        true -> {insert_after(acc, prev, key), key}
      end
    end)
    |> elem(0)
  end

  defp insert_after(list, prev, key) do
    {head, tail} = Enum.split_while(list, &(&1 != prev))
    head ++ Enum.take(tail, 1) ++ [key] ++ Enum.drop(tail, 1)
  end

  @doc """
  `content` with each array of keyed rows put in the order `posted` holds
  its rows in: a value read at a posted row's index is then the store's
  value of that row. A posted row the store does not hold (another editor
  removed it) is read as posted, and a row only the store holds is left
  out. An array whose rows are not keyed is left as it is. A rich text's
  blocks are not rows.
  """
  @spec as_posted(term(), term()) :: term()
  def as_posted(%{} = content, %{} = posted)
      when not is_struct(content) and not is_struct(posted) do
    Map.new(content, fn {k, v} ->
      case Map.fetch(posted, k) do
        {:ok, p} -> {k, as_posted(v, rows(p))}
        :error -> {k, v}
      end
    end)
  end

  def as_posted(content, posted) when is_list(content) and is_list(posted) do
    {c, p} = {keys(content), keys(posted)}

    if rows?(content) and rows?(posted) and unique?(c) and unique?(p) do
      by_key = Map.new(content, &{&1["_key"], &1})
      Enum.map(posted, fn row -> as_posted(Map.get(by_key, row["_key"], row), row) end)
    else
      content
    end
  end

  def as_posted(content, _posted), do: content

  # A posted array arrives as an index-keyed map (`doc[rows][0]`).
  defp rows(%{} = map) when not is_struct(map) and map_size(map) > 0 do
    if Enum.all?(Map.keys(map), &(is_binary(&1) and &1 =~ ~r/^\d+$/)),
      do: map |> Enum.sort_by(fn {i, _} -> String.to_integer(i) end) |> Enum.map(&elem(&1, 1)),
      else: map
  end

  defp rows(value), do: value

  defp rows?(list),
    do:
      list != [] and
        Enum.all?(
          list,
          &(is_map(&1) and not is_struct(&1) and is_binary(&1["_key"]) and &1["_type"] != "block")
        )

  defp keys(rows), do: Enum.map(rows, &(is_map(&1) and not is_struct(&1) and Map.get(&1, "_key")))
  defp unique?(keys), do: length(keys) == length(Enum.uniq(keys))
end
