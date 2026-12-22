defmodule BarkparkWeb.Studio.StudioLive.PostedReferences do
  @moduledoc """
  The references a post names, whole (task-4a756d15b1672d5a).

  The page posts a reference as the id its picker holds, for every reference
  in the form and at every change. The save made a new `{_ref, _type}` of
  each, and the form buffer took them: a list lost its rows' `_key`, a
  reference its own keys, also where nobody had touched it, and the next Add,
  Remove or move stored that.

  `whole/3` runs before a post is read. An id becomes the reference the form
  buffer holds for that row: as it is when it names the same document, else
  pointed at the one posted (`Barkpark.Content.Forms.PickedReference`).

  ## Which row (`match/3`)

  Every list on the way, of objects or of references, is matched as a whole:

    * by `_key`, when each posted row and each row of the form has one, no
      key is there twice, and the form knows each posted one;
    * by place, when no row on either side has one and the lists are as long;
    * else not at all. A row is never guessed, and never read as another.

  With no match the id is left as posted, and the save writes it as it did
  before. So is an index that is not a row's (`-1`, `01`, `x`, a gap), an
  empty key, and a value that is not text.

  A row of references posts its key as a row of objects does,
  `doc[refs][1]._key`. That input finds the row and is taken off here, matched
  or not: it is never written. The list written is the form's own, with the
  picks in it, since a post adds, removes and moves no rows.
  """

  alias Barkpark.Content.Forms.PickedReference
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.{Path, PostedRows}

  @doc """
  `params` (the page's post) with its references whole, read in `form` (the
  form buffer) by the schema's `fields`.
  """
  @spec whole(map(), map(), [map()] | nil) :: map()
  def whole(params, form, fields) when is_map(params) and is_map(form) and is_list(fields) do
    params = Path.unmangle_params(params, for(%{"name" => name} <- fields, do: name))
    lists = matched(params, form)
    params = take_keys(params)

    params
    |> objects_lists(lists, fields, form)
    |> Map.new(fn
      {"doc", %{} = doc} -> {"doc", top(doc, lists, fields, form)}
      {"doc[" <> _ = name, id} when is_binary(id) -> {name, single(name, id, lists, fields, form)}
      other -> other
    end)
  end

  def whole(params, _form, _fields), do: params

  # A row of references posts itself, `doc[refs][1]`, and its key beside it. A
  # row of objects never posts itself, so its key is another matter: it stays.
  defp take_keys(params) do
    doc = if is_map(params["doc"]), do: params["doc"], else: %{}

    Map.reject(params, fn
      {"doc[" <> _ = name, _key} ->
        row = String.replace_suffix(name, "._key", "")
        row != name and (is_map_key(params, row) or nested?(doc, row))

      _other ->
        false
    end)
  end

  defp nested?(doc, row) do
    case Regex.run(~r/\Adoc\[([^\[\]]*)\]\[([^\[\]]*)\]\z/, row) do
      [_, field, i] -> match?(%{^i => _}, doc[field])
      _ -> false
    end
  end

  # ── which row ─────────────────────────────────────────────────────────────

  # Each list the post names rows of, by the list's name: where it is in the
  # form, and the place there of each posted row. A list inside a row comes
  # after the list that row is in. One with no sure match is left out, and so
  # is every list inside it.
  defp matched(params, form) do
    keys = PostedRows.keys(params)

    params
    |> rows()
    |> Enum.sort_by(fn {list, _rows} -> byte_size(list) end)
    |> Enum.reduce(%{}, fn {list, posted}, lists ->
      with [_ | _] = at <- place(list, lists),
           stored when is_list(stored) <- FormPath.get(form, at),
           %{} = places <- match(posted, posted_keys(list, posted, params, keys), stored) do
        Map.put(lists, list, %{at: at, places: places})
      else
        _ -> lists
      end
    end)
  end

  # The indexes the post names in each list, as posted:
  # `%{"doc[box].refs" => ["0", "1"]}`.
  defp rows(params) do
    nested =
      for {"doc", %{} = doc} <- params,
          {field, %{} = value} <- doc,
          {i, _row} <- value,
          not unused?(i),
          do: {"doc[#{field}]", i}

    flat = for {"doc[" <> _ = name, _value} <- params, row <- lists_in(name), do: row

    (nested ++ flat)
    |> Enum.uniq()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # `doc[rows][0].refs[1]` names row "0" of `doc[rows]` and row "1" of
  # `doc[rows][0].refs`. The first bracket is the field, not a row.
  defp lists_in(name) do
    for [{at, _}, {from, long}] <- Regex.scan(~r/\[([^\[\]]*)\]/, name, return: :index),
        at > 3,
        do: {binary_part(name, 0, at), binary_part(name, from, long)}
  end

  # The posted rows' keys, in the rows' order: nil where none is posted, and
  # `:none` where what is posted is no key.
  defp posted_keys(list, posted, params, keys) do
    path = Path.parse_path(list)

    for i <- places(length(posted)) do
      if is_map_key(params, "#{list}[#{i}]._key"),
        do: Map.get(keys, path ++ [String.to_integer(i)], :none)
    end
  end

  # `%{"0" => 1}`: posted row "0" is the form's row 1. Nil with no sure match.
  defp match(posted, theirs, stored) do
    places = places(length(posted))
    ours = Enum.map(stored, &key/1)

    cond do
      Enum.sort(posted) != Enum.sort(places) ->
        nil

      once?(theirs) and once?(ours) and theirs -- ours == [] ->
        at = ours |> Enum.with_index() |> Map.new()
        places |> Enum.zip(theirs) |> Map.new(fn {i, key} -> {i, at[key]} end)

      Enum.all?(theirs ++ ours, &is_nil/1) and length(posted) == length(stored) ->
        Map.new(places, &{&1, String.to_integer(&1)})

      true ->
        nil
    end
  end

  defp places(count), do: Enum.map(0..(count - 1)//1, &Integer.to_string/1)
  defp once?(keys), do: Enum.all?(keys, &is_binary/1) and Enum.uniq(keys) == keys

  # The path in the form of the input `name`: the matched place of the last
  # row on the way, and the steps after it. Nil when that row has no match.
  defp place(name, lists) do
    path = Path.parse_path(name)

    case List.last(lists_in(name)) do
      nil ->
        path

      {list, i} ->
        after_row = path |> Enum.reverse() |> Enum.take_while(&is_binary/1) |> Enum.reverse()

        with %{at: at, places: %{^i => j}} <- lists[list],
             do: at ++ [j | after_row],
             else: (_ -> nil)
    end
  end

  # ── what is written ───────────────────────────────────────────────────────

  # Each list of references inside an object, as one value under its own name.
  defp objects_lists(params, lists, fields, form) do
    Enum.reduce(lists, params, fn {list, %{at: at, places: places}}, acc ->
      inputs = for {i, _j} <- places, do: "#{list}[#{i}]"
      posted = Map.take(acc, inputs)

      with true <- map_size(posted) == length(inputs),
           %{"of" => %{"type" => "reference"} = of} <- Path.field_at(fields, at, form),
           ids = Map.new(places, fn {i, _j} -> {i, posted["#{list}[#{i}]"]} end),
           rows when is_list(rows) <- list(of, ids, places, FormPath.get(form, at)) do
        acc |> Map.drop(inputs) |> Map.put(list, rows)
      else
        _ -> acc
      end
    end)
  end

  # The names Plug nests under `doc`: a field, or a list that is one.
  defp top(doc, lists, fields, form) do
    Enum.reduce(fields, doc, fn
      %{"name" => name, "type" => "reference"} = field, acc when is_map_key(acc, name) ->
        Map.update!(acc, name, &picked(field, form[name], &1))

      %{"name" => name, "type" => "arrayOf", "of" => %{"type" => "reference"} = of}, acc
      when is_map_key(acc, name) ->
        with %{places: places} <- lists["doc[#{name}]"],
             %{} = posted <- acc[name],
             ids = Map.reject(posted, fn {i, _id} -> unused?(i) end),
             rows when is_list(rows) <- list(of, ids, places, form[name]) do
          Map.put(acc, name, rows)
        else
          _ -> acc
        end

      _field, acc ->
        acc
    end)
  end

  # The form's list with the posted ids in it; nil when one is not text.
  defp list(of, ids, places, stored) do
    if Enum.all?(ids, fn {i, id} -> is_binary(id) and is_map_key(places, i) end) do
      Enum.reduce(ids, stored, fn {i, id}, rows ->
        List.update_at(rows, places[i], &row(of, &1, id))
      end)
    end
  end

  # A reference that is a field of an object.
  defp single(name, id, lists, fields, form) do
    with [_ | _] = at <- place(name, lists),
         true <- is_binary(List.last(at)),
         %{"type" => "reference"} = field <- Path.field_at(fields, at, form) do
      picked(field, FormPath.get(form, at), id)
    else
      _ -> id
    end
  end

  # A row whose document is taken away is still that row.
  defp row(_of, %{"_key" => _} = stored, ""), do: Map.take(stored, ["_key", "_type"])
  defp row(of, stored, id), do: picked(of, stored, id)

  defp picked(field, %{} = stored, id) when is_binary(id) and id != "",
    do: PickedReference.put(field, stored, id)

  defp picked(_field, _stored, posted), do: posted

  defp key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp key(%{"_key" => _}), do: :none
  defp key(_row), do: nil

  defp unused?(name), do: is_binary(name) and String.starts_with?(name, "_unused_")
end
