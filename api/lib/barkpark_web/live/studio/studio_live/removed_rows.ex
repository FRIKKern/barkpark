defmodule BarkparkWeb.Studio.StudioLive.RemovedRows do
  @moduledoc """
  A row another editor removed stays removed on a dirty form
  (task-4e5a5f644b7c38cc), and a row it added stays added
  (task-12aac8153ae09b62).

  A's save of a change in a list did not land, so the list is one of A's
  unsaved fields. B removes a row of it and saves. The list clashes
  (`Lifecycle.clash/6`: a list both changed keeps A's), so A's form kept
  every row it had, the removed one too. A's next post was folded into
  that form (`Fields.fold_dot_paths/2` seeds from it) and wrote the
  removed row back, with no banner.

  So the list A keeps loses each keyed row the base held and theirs does
  not (`drop/4`). A row A changed is gone from the form too: never written
  back over B's removal. A's words in its string subfields are returned,
  by the input name A's page draws them under, for the banner
  (`DroppedRows.keep/2`); a later post of the row is dropped by the fold
  and its words go to the banner as well (`DroppedRows.plain/5`).

  The mirror: B adds a row and saves. A's form kept A's list without it,
  and A's next post deleted it, with no banner. So the list A keeps takes
  each keyed row theirs holds and the base did not (`add/3`), placed after
  the row in front of it in theirs, or first.

  Rows are read by `_key`, as `MergedRows` reads them: only a list whose
  `_key`s are unique in all three, and never a keyless row.
  """

  @doc """
  `mine` (the list A keeps) without the keyed rows `base` held and
  `theirs` dropped, and A's words in the ones A changed, `{name, [text]}`
  with `name` the row's input under `key` at its index in `mine`.
  """
  def drop(key, mine, base, theirs)
      when is_list(mine) and is_list(base) and is_list(theirs) do
    if Enum.all?([mine, base, theirs], &keyed?/1) do
      was = by_key(base)
      now = by_key(theirs)

      {rows, lost} =
        mine
        |> Enum.with_index()
        |> Enum.reduce({[], []}, fn {%{"_key" => k} = row, i}, {rows, lost} ->
          case {Map.fetch(was, k), Map.has_key?(now, k)} do
            {{:ok, b}, false} -> {rows, lost ++ words(key, i, row, b)}
            _ -> {[row | rows], lost}
          end
        end)

      {Enum.reverse(rows), lost}
    else
      {mine, []}
    end
  end

  def drop(_key, mine, _base, _theirs), do: {mine, []}

  @doc """
  `mine` with each keyed row `theirs` holds and `base` and `mine` do not,
  after the row in front of it in `theirs` that `mine` holds, or first.
  """
  def add(mine, base, theirs) when is_list(mine) and is_list(base) and is_list(theirs) do
    if Enum.all?([mine, base, theirs], &keyed?/1) do
      was = by_key(base)

      {rows, _} =
        Enum.reduce(theirs, {mine, nil}, fn %{"_key" => k} = row, {rows, prev} ->
          cond do
            Enum.any?(rows, &(&1["_key"] == k)) -> {rows, k}
            Map.has_key?(was, k) -> {rows, prev}
            true -> {insert_after(rows, prev, row), k}
          end
        end)

      rows
    else
      mine
    end
  end

  def add(mine, _base, _theirs), do: mine

  defp insert_after(rows, nil, row), do: [row | rows]

  defp insert_after(rows, prev, row) do
    case Enum.find_index(rows, &(&1["_key"] == prev)) do
      nil -> [row | rows]
      i -> List.insert_at(rows, i + 1, row)
    end
  end

  defp keyed?(rows) do
    keys = for %{"_key" => k} when is_binary(k) and k != "" <- rows, do: k
    length(keys) == length(rows) and keys == Enum.uniq(keys)
  end

  defp by_key(rows), do: Map.new(rows, &{&1["_key"], &1})

  # The string subfields of `row` A changed from `base`'s, as A's page
  # names their inputs.
  defp words(key, i, row, base) do
    for {sub, value} <- Enum.sort(row),
        sub not in ["_key", "_type"],
        is_binary(value),
        value != Map.get(base, sub),
        (text = String.trim(value)) != "",
        do: {"doc[#{key}][#{i}].#{sub}", [text]}
  end
end
