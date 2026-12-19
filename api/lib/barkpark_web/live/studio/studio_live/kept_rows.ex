defmodule BarkparkWeb.Studio.StudioLive.KeptRows do
  @moduledoc """
  A kept row's `_json` counts only for a row the form buffer holds
  (task-7655868c8b346c43, #26168 review).

  A stored object or list in a list of plain values has no input.
  `ArrayField` draws it as it is, with a hidden input `…[0][_json]` holding
  its JSON, and `Forms.coerce_params/2` saves that JSON back as the row.

  `only_stored/2` checks each posted `_json` against the form buffer's list
  it sits in:

  1. The buffer holds that row at that index: the post stands. It holds
     it at another index (another editor's save moved it, or put a row in
     front of it, since the page drew it): the page's rows are its old
     ones, read by index against the new ones, so the buffer's list stands
     whole. Read row by row it wrote the kept row, or the row after it,
     twice, and lost the other editor's row (#26260). A kept row is the
     same row by its `_key`, its content changed or not, and a keyless one
     by its content. The page posted fewer rows of that list than the
     buffer holds (another editor put a row after the kept row, so it
     stayed where it was): the post is an old one too. The rows are
     counted in the post as it came, before the dotted-path fold filled an
     object's list from the buffer. A row removed in the page changes the
     buffer at once (`Handlers.Fields.array_op/2`), so the page's next
     post is not shorter.
  2. The buffer holds a row with the same `_key` and other content: the
     buffer's row is posted in its place, the one at the kept row's own
     index first, so a row another editor changed is not lost to an older
     copy of it beside it.
  3. Neither, and the buffer holds a row at that index: the buffer's row is
     posted there (a string row stays the string).
  4. Neither, and the buffer has no row there (another editor removed it):
     the element is dropped. No empty row is written.

  So a `_json` can only ever write a value the buffer already holds, and
  never one it holds at another index.
  """

  alias BarkparkWeb.Studio.StudioLive.{Path, PostedRows}

  @doc """
  `params` (the event's params, `doc` folded) checked against `form`, the
  form buffer. `raw` is the post before the fold, and `schema` the
  editor's schema: the rows the page posted are counted in them.
  """
  def only_stored(params, form, raw \\ nil, schema \\ nil)

  def only_stored(%{"doc" => %{} = doc} = params, form, raw, schema) do
    form = if is_map(form), do: form, else: %{}
    posted = posted_rows(raw || params, schema, form)
    Map.put(params, "doc", rows(doc, form, {[], posted}))
  end

  def only_stored(params, _form, _raw, _schema), do: params

  defp walk(%{"_json" => json}, stored, siblings, _at) when is_binary(json) do
    row =
      case Jason.decode(json) do
        {:ok, row} when is_map(row) or is_list(row) -> row
        _ -> nil
      end

    cond do
      row != nil and row === stored -> %{"_json" => json}
      here_key?(stored, row) -> %{"_json" => Jason.encode!(stored)}
      row != nil and row in siblings -> %{"_json" => json}
      same = row != nil && same_key(siblings, row) -> %{"_json" => Jason.encode!(same)}
      is_map(stored) or is_list(stored) -> %{"_json" => Jason.encode!(stored)}
      is_nil(stored) -> :drop
      true -> stored
    end
  end

  defp walk(posted, stored, _siblings, at)
       when (is_map(posted) and not is_struct(posted)) or is_list(posted),
       do: rows(posted, stored, at)

  defp walk(posted, _stored, _siblings, _at), do: posted

  # The rows of a posted map (index-keyed for a list) or list, against the
  # buffer's value at the same place. `at` is the place's path and the
  # post's row indexes by list path.
  defp rows(posted, stored, at) when is_list(stored) and (is_map(posted) or is_list(posted)) do
    if old?(posted, stored, at),
      do: as_drawn(posted, stored),
      else: each_row(posted, stored, at)
  end

  defp rows(posted, stored, at), do: each_row(posted, stored, at)

  defp each_row(%{} = posted, stored, {path, counts}) do
    siblings = if is_list(stored), do: stored, else: []

    # `kept <- [..]`, not `kept = ..`: a posted `false` or `nil` is a value
    # to keep, and a bare match in a `for` filters a falsy one out.
    for {key, value} <- posted,
        kept <- [walk(value, child(stored, key), siblings, {path ++ [segment(key)], counts})],
        kept != :drop,
        into: %{},
        do: {key, kept}
  end

  defp each_row(posted, stored, {path, counts}) when is_list(posted) do
    siblings = if is_list(stored), do: stored, else: []

    posted
    |> Enum.with_index()
    |> Enum.map(fn {value, index} ->
      walk(value, child(stored, index), siblings, {path ++ [index], counts})
    end)
    |> Enum.reject(&(&1 == :drop))
  end

  defp each_row(posted, _stored, _at), do: posted

  # The post holds a kept row, and that row is in the buffer at another
  # index, or the page posted fewer rows of the list than the buffer holds.
  defp old?(posted, stored, {path, counts}) do
    kept = for {index, value} <- entries(posted), row = kept_row(value), do: {index, row}

    kept != [] and
      (Enum.any?(kept, fn {index, row} -> moved?(row, index, stored) end) or
         MapSet.size(Map.get(counts, path, MapSet.new())) in 1..(length(stored) - 1)//1)
  end

  defp kept_row(%{"_json" => json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, row} when is_map(row) or is_list(row) -> row
      _ -> nil
    end
  end

  defp kept_row(_value), do: nil

  # By its `_key` if it has one, its content changed or not; else by content.
  # A row with that `_key` at its own index has not moved, though another
  # row shares the key.
  defp moved?(%{"_key" => key}, index, stored) when is_binary(key) do
    case Enum.at(stored, index) do
      %{"_key" => ^key} -> false
      _ -> Enum.any?(stored, &match?(%{"_key" => ^key}, &1))
    end
  end

  defp moved?(row, index, stored), do: row in stored and Enum.at(stored, index) != row

  # The row indexes the page posted, by list path (`["box", "notes"]`):
  # from the post's `doc` tree and its dotted names, before the fold. A
  # keyed row's path is the one the fold writes it at (`PostedRows.index/5`):
  # another editor put a row in front of it, and its rows are counted there.
  defp posted_rows(raw, schema, form) do
    raw = Path.unmangle_params(raw, Path.field_names(schema))
    keys = PostedRows.keys(raw)

    dotted =
      for {"doc[" <> _ = name, _value} <- raw,
          path = Path.parse_path(name),
          path = now_path(path, keys, form),
          do: path

    tree = leaf_paths(Map.get(raw, "doc"), [])

    for path <- dotted ++ tree,
        {index, at} <- Enum.with_index(path),
        is_integer(index),
        reduce: %{} do
      acc -> Map.update(acc, Enum.take(path, at), MapSet.new([index]), &MapSet.put(&1, index))
    end
  end

  # The posted path with each keyed row at its index in the form now; nil
  # for a row the form no longer holds (the fold drops its leaves).
  defp now_path(path, keys, form), do: now_path(path, [], [], {keys, form})

  defp now_path([], _posted, now, _ctx), do: Enum.reverse(now)

  defp now_path([i | rest], posted, now, {keys, form} = ctx) when is_integer(i) do
    prefix = Enum.reverse(posted)

    with {:ok, key} <- Map.fetch(keys, prefix ++ [i]),
         rows when is_list(rows) <- at(form, Enum.reverse(now)) do
      case PostedRows.index(rows, key, i, keys, prefix) do
        nil -> nil
        j -> now_path(rest, [i | posted], [j | now], ctx)
      end
    else
      _ -> now_path(rest, [i | posted], [i | now], ctx)
    end
  end

  defp now_path([seg | rest], posted, now, ctx),
    do: now_path(rest, [seg | posted], [seg | now], ctx)

  defp at(value, []), do: value
  defp at(%{} = map, [key | rest]) when is_binary(key), do: at(Map.get(map, key), rest)

  defp at(list, [i | rest]) when is_list(list) and is_integer(i),
    do: at(Enum.at(list, i), rest)

  defp at(_value, _path), do: nil

  defp leaf_paths(%{} = tree, path) when not is_struct(tree),
    do: Enum.flat_map(tree, fn {key, value} -> leaf_paths(value, path ++ [segment(key)]) end)

  defp leaf_paths(list, path) when is_list(list),
    do: list |> Enum.with_index() |> Enum.flat_map(fn {v, i} -> leaf_paths(v, path ++ [i]) end)

  defp leaf_paths(_leaf, path), do: [path]

  defp segment(key) when is_binary(key) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> index
      _ -> key
    end
  end

  defp segment(key), do: key

  defp entries(posted) when is_list(posted), do: Enum.with_index(posted, &{&2, &1})

  defp entries(%{} = posted) do
    for {key, value} <- posted,
        {index, ""} <- [Integer.parse(to_string(key))],
        index >= 0,
        do: {index, value}
  end

  # The buffer's list in the post's shape: a kept row as its `_json`, a
  # plain value as its input posts it.
  defp as_drawn(posted, stored) when is_list(posted), do: Enum.map(stored, &drawn/1)

  defp as_drawn(_posted, stored),
    do: stored |> Enum.with_index() |> Map.new(fn {row, i} -> {to_string(i), drawn(row)} end)

  defp drawn(row) when is_map(row) or is_list(row), do: %{"_json" => Jason.encode!(row)}
  defp drawn(nil), do: ""
  defp drawn(row) when is_binary(row), do: row
  defp drawn(row), do: to_string(row)

  defp same_key(siblings, %{"_key" => key}) when is_binary(key),
    do: Enum.find(siblings, &match?(%{"_key" => ^key}, &1))

  defp same_key(_siblings, _row), do: nil

  # The buffer's row at the kept row's own index has its `_key`: that row,
  # not another sibling with the same key (#26260 R4).
  defp here_key?(%{"_key" => key}, %{"_key" => key}) when is_binary(key), do: true
  defp here_key?(_stored, _row), do: false

  defp child(%{} = stored, key), do: Map.get(stored, key)
  defp child(stored, index) when is_list(stored) and is_integer(index), do: Enum.at(stored, index)

  defp child(stored, key) when is_list(stored) and is_binary(key) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> Enum.at(stored, index)
      _ -> nil
    end
  end

  defp child(_stored, _key), do: nil
end
