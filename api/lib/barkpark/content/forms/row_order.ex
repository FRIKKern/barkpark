defmodule Barkpark.Content.Forms.RowOrder do
  @moduledoc """
  The rows of an array of keyed rows when a post meets another editor's
  save of them (task-e60262c0548ddcce, task-1ced2d751f4038fb).

  A post that left the page before another editor moved, inserted or
  removed rows carries them as its form was drawn. A post moves, inserts and
  removes no rows: each is its own press (`array_op`). So when the post's
  keys are the base's, in the base's order, and the store holds other keys
  or another order, the store's rows stand, in its order (`theirs/3`). A
  changed set of rows or order in the post (the editor's own press, written
  as a post) is written as posted, as before.

  A value read for a post's row is then read from the row of its `_key`
  (`as_posted/2`), not from the row the store holds at the post's index.
  """

  @doc """
  `{:ok, keys}`, the store's keys in its order, when the post (`mine`) kept
  the base's rows in the base's order and the store (`theirs`) moved,
  inserted or removed rows; else `:posted`.
  """
  @spec theirs(list(), list(), list()) :: {:ok, [String.t()]} | :posted
  def theirs(mine, base, theirs) when is_list(mine) and is_list(base) and is_list(theirs) do
    {m, b, t} = {keys(mine), keys(base), keys(theirs)}

    if m == b and t != b and Enum.all?(m ++ t, &is_binary/1) and unique?(b) and unique?(t),
      do: {:ok, t},
      else: :posted
  end

  def theirs(_mine, _base, _theirs), do: :posted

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
