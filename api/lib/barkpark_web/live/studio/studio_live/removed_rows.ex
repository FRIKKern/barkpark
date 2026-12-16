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

  And a move (task-f9073c4c560099a3): B moves a row and saves. A's form kept
  A's list in the old order, and A's next post wrote it back, with no banner.
  So when A's list holds the rows it shares with the base in the base's
  order (A moved none), the rows it shares with theirs take theirs' order
  (`order/3`). A's words stay in A's rows; a row only A holds keeps its
  place. A list A reordered itself keeps A's order. A list inside a row A,
  the base and theirs all hold is read the same way, as its own list
  (task-8174ce427cd803b3): B's move of the items in a section stands.

  Each list inside a row A, the base and theirs all hold loses the rows
  theirs dropped and takes the ones it added, as the outer list does
  (task-31ae84365977189e): A's words in an item B removed go to the banner
  under the item's input. So is each list in an object inside such a row
  (task-6adfb6c15f80a37d), and in an object field at the document's top
  level (task-d57d28d8d8ba2363).

  A rich text inside such a row is never walked as rows (`rows?/3`): A's
  spans are re-keyed as A types. One A did not type in (A's is the base's)
  takes theirs whole (task-cc82b4c07b5a8c1f): B's move of its paragraphs
  stands, and A's editor is told of it.

  When in doubt the field keeps its clash, as before the walk (#31264
  review): a row B removed that A changed where the banner cannot say it
  (below its own strings, as in a sub-item or its rich text) stays as A has
  it, and a key that sits in more than one list of the field (B or A moved
  it between sections) is neither added nor dropped.

  Rows are read by `_key`, as `MergedRows` reads them: only a list whose
  `_key`s are unique in all three, and never a keyless row.

  A keyless list is read only for B's append (`appended/3`,
  task-04dde6cc65825a60): B kept every row the base held, in place, and
  added rows after them, and A's list holds as many rows as the base. A's
  form takes B's tail rows after A's own, so A's next post does not delete
  them unseen. Any other keyless change keeps its clash.
  """

  @doc """
  `mine` (the list A keeps) without the keyed rows `base` held and
  `theirs` dropped, and A's words in the ones A changed, `{name, [text]}`
  with `name` the row's input under `key` at its index in `mine`.
  """
  def drop(key, mine, base, theirs),
    do: drop_at("doc[#{key}]", mine, base, theirs, moved(mine, base, theirs))

  # `drop/4` of the list A's page names `at`: each row it keeps that base and
  # theirs hold too loses, in each list inside it, the rows theirs dropped
  # (task-31ae84365977189e), A's words named under the row's input. A row
  # whose key is `moved`, or that A changed where the banner cannot say it,
  # stays as A has it: the field keeps its clash, as before the walk.
  defp drop_at(at, mine, base, theirs, moved)
       when is_list(mine) and is_list(base) and is_list(theirs) do
    if Enum.all?([mine, base, theirs], &keyed?/1) do
      was = by_key(base)
      now = by_key(theirs)

      {rows, lost} =
        mine
        |> Enum.with_index()
        |> Enum.reduce({[], []}, fn {%{"_key" => k} = row, i}, {rows, lost} ->
          case {Map.fetch(was, k), Map.fetch(now, k)} do
            {{:ok, b}, :error} ->
              if MapSet.member?(moved, k) or not said?(row, b),
                do: {[row | rows], lost},
                else: {rows, lost ++ words("#{at}[#{i}]", row, b)}

            {{:ok, b}, {:ok, t}} ->
              {row, words} = inner_drop("#{at}[#{i}]", row, b, t, moved)
              {[row | rows], lost ++ words}

            _ ->
              {[row | rows], lost}
          end
        end)

      {Enum.reverse(rows), lost}
    else
      {mine, []}
    end
  end

  # An object field at the document's top level (task-d57d28d8d8ba2363):
  # the lists in it, as in an object inside a row.
  defp drop_at(at, mine, base, theirs, moved) when is_map(mine) and not is_struct(mine) do
    if objects?(base, theirs),
      do: inner_drop(at, mine, base, theirs, moved),
      else: {mine, []}
  end

  defp drop_at(_at, mine, _base, _theirs, _moved), do: {mine, []}

  defp inner_drop(at, row, b, t, moved) do
    row
    |> Enum.sort()
    |> Enum.map_reduce([], fn
      {k, v}, lost when is_list(v) ->
        if rows?(v, b[k], t[k]) do
          {v, words} = drop_at("#{at}.#{k}", v, b[k], t[k], moved)
          {{k, v}, lost ++ words}
        else
          {{k, v}, lost}
        end

      # An object in the row (task-6adfb6c15f80a37d): the lists in it.
      {k, %{} = v}, lost ->
        if is_map(b[k]) and is_map(t[k]) do
          {v, words} = inner_drop("#{at}.#{k}", v, b[k], t[k], moved)
          {{k, v}, lost ++ words}
        else
          {{k, v}, lost}
        end

      kv, lost ->
        {kv, lost}
    end)
    |> then(fn {kvs, lost} -> {Map.new(kvs), lost} end)
  end

  @doc """
  `mine` with each keyed row `theirs` holds and `base` and `mine` do not,
  after the row in front of it in `theirs` that `mine` holds, or first.
  """
  def add(mine, base, theirs), do: add_in(mine, base, theirs, moved(mine, base, theirs))

  # A `moved` key is never added: B put it here from another list of the
  # field, and A's copy of it (or A's removal) stands, with the clash.
  defp add_in(mine, base, theirs, moved)
       when is_list(mine) and is_list(base) and is_list(theirs) do
    if Enum.all?([mine, base, theirs], &keyed?/1) do
      was = by_key(base)

      {rows, _} =
        Enum.reduce(theirs, {mine, nil}, fn %{"_key" => k} = row, {rows, prev} ->
          cond do
            Enum.any?(rows, &(&1["_key"] == k)) -> {rows, k}
            Map.has_key?(was, k) or MapSet.member?(moved, k) -> {rows, prev}
            true -> {insert_after(rows, prev, row), k}
          end
        end)

      now = by_key(theirs)
      add = fn v, b, t -> add_in(v, b, t, moved) end
      Enum.map(rows, &inner(&1, was[&1["_key"]], now[&1["_key"]], add))
    else
      mine
    end
  end

  defp add_in(mine, base, theirs, moved) when is_map(mine) and not is_struct(mine) do
    if objects?(base, theirs),
      do: inner(mine, base, theirs, fn v, b, t -> add_in(v, b, t, moved) end),
      else: mine
  end

  defp add_in(mine, _base, _theirs, _moved), do: mine

  @doc """
  `mine` with the rows `theirs` appended to a keyless `base`, when `theirs`
  is `base` with rows after it and `mine` holds as many rows as `base`.
  A keyed list is `add/3`'s.
  """
  def appended(mine, base, theirs)
      when is_list(mine) and is_list(base) and is_list(theirs) do
    n = length(base)

    if not Enum.all?([mine, base, theirs], &keyed?/1) and length(mine) == n and
         length(theirs) > n and Enum.take(theirs, n) == base,
       do: mine ++ Enum.drop(theirs, n),
       else: mine
  end

  def appended(mine, _base, _theirs), do: mine

  @doc """
  `mine` with the rows it shares with `theirs` in theirs' order, when `mine`
  holds the rows it shares with `base` in base's order. Each such row keeps
  A's version; the places of rows `theirs` does not hold do not move. Each
  list inside a row all three hold is ordered so too, by itself.
  """
  def order(mine, base, theirs) when is_list(mine) and is_list(base) and is_list(theirs) do
    if Enum.all?([mine, base, theirs], &keyed?/1) do
      rows = if same_order?(mine, base), do: theirs_order(mine, theirs), else: mine
      {was, now} = {by_key(base), by_key(theirs)}

      Enum.map(
        rows,
        &inner(&1, was[&1["_key"]], now[&1["_key"]], fn v, b, t -> order(v, b, t) end)
      )
    else
      mine
    end
  end

  def order(mine, base, theirs) when is_map(mine) and not is_struct(mine) do
    if objects?(base, theirs), do: inner(mine, base, theirs, &order/3), else: mine
  end

  def order(mine, _base, _theirs), do: mine

  defp theirs_order(mine, theirs) do
    theirs_keys = MapSet.new(theirs, & &1["_key"])
    {shared, _} = Enum.split_with(mine, &MapSet.member?(theirs_keys, &1["_key"]))
    mine_by_key = by_key(shared)
    queue = for %{"_key" => k} <- theirs, Map.has_key?(mine_by_key, k), do: mine_by_key[k]

    {rows, []} =
      Enum.map_reduce(mine, queue, fn row, queue ->
        if MapSet.member?(theirs_keys, row["_key"]),
          do: {hd(queue), tl(queue)},
          else: {row, queue}
      end)

    rows
  end

  # A row (or an object in it) base and theirs hold too: each list in it,
  # and in each object in it, is read as its own list
  # (`fun`, task-8174ce427cd803b3, task-31ae84365977189e), so B's move, add
  # or removal inside a section stands.
  defp inner(row, %{} = b, %{} = t, fun) do
    Map.new(row, fn
      {k, v} when is_list(v) ->
        cond do
          rows?(v, b[k], t[k]) -> {k, fun.(v, b[k], t[k])}
          untyped_text?(v, b[k], t[k]) -> {k, t[k]}
          true -> {k, v}
        end

      # An object in the row (task-6adfb6c15f80a37d): the lists in it.
      {k, %{} = v} ->
        {k, inner(v, b[k], t[k], fun)}

      kv ->
        kv
    end)
  end

  defp inner(row, _b, _t, _fun), do: row

  # A list of rows the walk reads inside a row: in all three, and not a rich
  # text's Portable Text, whose blocks and spans `RichTextRemote` reads. Its
  # spans are re-keyed as they are typed, so taking B's and dropping A's
  # would splice two editors' words into one sentence.
  defp rows?(mine, base, theirs) do
    lists = [mine, base, theirs]

    Enum.all?(lists, &is_list/1) and not Enum.any?(lists, &text?/1)
  end

  # A rich text A did not type in (task-cc82b4c07b5a8c1f): A's Portable
  # Text is the base's, so theirs (B's move of its paragraphs, or B's words)
  # is taken whole, and `RichTextRemote.push/3` puts it in A's editor. One A
  # typed in stays as A has it (`rows?/3`).
  defp untyped_text?(mine, base, theirs),
    do: mine == base and is_list(theirs) and mine != theirs and (text?(mine) or text?(theirs))

  defp text?(blocks), do: Enum.any?(blocks, &match?(%{"_type" => "block"}, &1))

  # The rows `mine` and `base` both hold come in the same order in each.
  defp same_order?(mine, base) do
    in_base = MapSet.new(base, & &1["_key"])
    in_mine = MapSet.new(mine, & &1["_key"])

    for(%{"_key" => k} <- mine, MapSet.member?(in_base, k), do: k) ==
      for(%{"_key" => k} <- base, MapSet.member?(in_mine, k), do: k)
  end

  defp insert_after(rows, nil, row), do: [row | rows]

  defp insert_after(rows, prev, row) do
    case Enum.find_index(rows, &(&1["_key"] == prev)) do
      nil -> [row | rows]
      i -> List.insert_at(rows, i + 1, row)
    end
  end

  defp objects?(base, theirs),
    do: is_map(base) and not is_struct(base) and is_map(theirs) and not is_struct(theirs)

  defp keyed?(rows) do
    keys = for %{"_key" => k} when is_binary(k) and k != "" <- rows, do: k
    length(keys) == length(rows) and keys == Enum.uniq(keys)
  end

  defp by_key(rows), do: Map.new(rows, &{&1["_key"], &1})

  # The keys that sit in more than one list of the field, in any of the
  # three: a row B (or A) moved from one section to another. Neither side's
  # add or removal of it is taken; the field keeps its clash.
  defp moved(mine, base, theirs) do
    [mine, base, theirs]
    |> Enum.flat_map(&homes(&1, []))
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.filter(fn {_k, homes} -> length(homes) > 1 end)
    |> MapSet.new(&elem(&1, 0))
  end

  # {key, the list it sits in} for each keyed row in `rows` and below it.
  defp homes(rows, at) when is_list(rows) do
    Enum.flat_map(rows, fn
      %{"_key" => k} = row when is_binary(k) ->
        here = [{k, at}]

        below =
          Enum.flat_map(row, fn
            {f, v} when is_list(v) or is_map(v) -> homes(v, at ++ [k, f])
            _ -> []
          end)

        here ++ below

      _ ->
        []
    end)
  end

  defp homes(%{} = object, at),
    do: Enum.flat_map(object, fn {f, v} -> homes(v, at ++ [f]) end)

  defp homes(_value, _at), do: []

  # Every change A made to `row` from `base` is a string the banner can show
  # (`words/3`); one below it (a nested row, a rich text) or of another kind
  # is not, so the row is not dropped unseen (task-31ae84365977189e).
  defp said?(row, base) do
    row
    |> Map.keys()
    |> Enum.concat(Map.keys(base))
    |> Enum.uniq()
    |> Enum.all?(fn k ->
      v = Map.get(row, k)

      v == Map.get(base, k) or
        (is_binary(v) and String.trim(v) != "" and is_binary(Map.get(base, k, "")))
    end)
  end

  # The string subfields of `row` A changed from `base`'s, as A's page
  # names their inputs.
  defp words(at, row, base) do
    for {sub, value} <- Enum.sort(row),
        sub not in ["_key", "_type"],
        is_binary(value),
        value != Map.get(base, sub),
        (text = String.trim(value)) != "",
        do: {"#{at}.#{sub}", [text]}
  end
end
