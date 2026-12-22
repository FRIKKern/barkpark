defmodule BarkparkWeb.Studio.StudioLive.PostedReferences do
  @moduledoc """
  The references a post names, whole (task-084d5e8471b6e403).

  The page posts a reference as the id its picker holds, for every reference
  in the form and at every change. The save made a new `{_ref, _type}` of
  each, and the form buffer took them: a list lost its rows' `_key`, a
  reference its own keys, also where nobody had touched it, and the next Add,
  Remove or move stored that.

  `whole/3` runs before a post is read. An id becomes the reference the form
  buffer holds for that row: as it is when it names the same document, else
  pointed at the one posted (`Barkpark.Content.Forms.PickedReference`).

  ## Which row

  `Barkpark.Content.Forms.stored_rows/3` says, as for the save and the form: by
  `_key`, else by place in a list whose keys are the same in the same places,
  else none. References are asked about as objects are, since their rows post
  their keys too.

  A list of references is written as one value, so one row with no match there
  leaves the whole list. A list of objects is not: each row stands alone.

  With no match the id is left as posted, and the save writes it as it did
  before. So is a list with an index that is no row's (`-1`, `01`, `x`, a gap),
  and a value that is not text.

  ## Which form

  The one stored. With `:canonical_shape_writes` off, as Barkpark is delivered,
  an object stays an object and an id an id, in a list and in an object too,
  and a pick where nothing was stored is the id (owner ruling #42,
  `CanonicalShapes`). A row that names no document yet becomes an object beside
  objects, and an id in any other list: its readers know ids. With the setting
  on, every reference written is an object.

  A row of references posts its key as a row of objects does,
  `doc[refs][1]._key`. That input finds the row and is taken off here, matched
  or not: it is never written. The list written is the form's own, with the
  picks in it, since a post adds, removes and moves no rows.
  """

  alias Barkpark.Content.{CanonicalShapes, Forms}
  alias Barkpark.Content.Forms.PickedReference
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path

  # Every list here has rows of its own keys (`Forms.stored_rows/3`).
  @rows %{"type" => "arrayOf", "of" => %{"type" => "composite"}}

  @doc """
  `params` (the page's post) with its references whole, read in `form` (the
  form buffer) by the schema's `fields`, marked for their stored shapes
  (`CanonicalShapes.for_type/2`).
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
  # after the list that row is in. A row with no match has no place, and a list
  # inside it is left out.
  defp matched(params, form) do
    params
    |> rows()
    |> Enum.sort_by(fn {list, _rows} -> byte_size(list) end)
    |> Enum.reduce(%{}, fn {list, posted}, lists ->
      with [_ | _] = at <- place(list, lists),
           stored when is_list(stored) <- FormPath.get(form, at),
           %{} = places <- match(list, posted, params, stored) do
        Map.put(lists, list, %{at: at, posted: posted, places: places})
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

  # `%{"0" => 1}`: posted row "0" is the form's row 1. Nil when what is posted
  # is not rows 0, 1, 2 … of a list.
  defp match(list, posted, params, stored) do
    places = Enum.map(0..(length(posted) - 1)//1, &Integer.to_string/1)

    if Enum.sort(posted) == Enum.sort(places) do
      rows = for i <- places, do: own(&params["#{list}[#{i}].#{&1}"])
      was = for {row, j} <- Enum.with_index(stored), do: row |> named() |> Map.put(:at, j)

      for {i, {:ok, %{at: j}}} <- Enum.zip(places, Forms.stored_rows(@rows, rows, was)),
          into: %{},
          do: {i, j}
    end
  end

  # What tells a row from another: its key and its type.
  defp own(get),
    do: for(name <- ["_key", "_type"], value = get.(name), into: %{}, do: {name, value})

  defp named(%{} = row), do: own(&row[&1])
  defp named(_row), do: %{}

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
    Enum.reduce(lists, params, fn {list, %{at: at, posted: rows, places: places}}, acc ->
      inputs = for i <- rows, do: "#{list}[#{i}]"
      posted = Map.take(acc, inputs)

      with true <- map_size(posted) == length(inputs),
           %{"of" => %{"type" => "reference"} = of} <- Path.field_at(fields, at, form),
           ids = Map.new(rows, &{&1, posted["#{list}[#{&1}]"]}),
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

  # The form's list with the posted ids in it; nil when one is not text, or
  # names no row there.
  defp list(of, ids, places, stored) do
    if Enum.all?(ids, fn {i, id} -> is_binary(id) and is_map_key(places, i) end) do
      blank = if canonical?(of) or objects?(stored), do: :object, else: :id

      Enum.reduce(ids, stored, fn {i, id}, rows ->
        List.update_at(rows, places[i], &row(of, &1, id, blank))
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

  # A row whose document is taken away is still that row; one that had none
  # is as it was.
  defp row(_of, %{"_key" => _, "_ref" => _} = stored, "", _blank),
    do: Map.take(stored, ["_key", "_type"])

  defp row(_of, %{"_key" => _} = stored, "", _blank), do: stored
  defp row(_of, %{} = stored, id, :id) when not is_map_key(stored, "_ref"), do: id

  # A bare id: only with the setting on, which makes it an object at any save.
  defp row(_of, stored, id, :object) when is_binary(stored) and id != "",
    do: %{"_ref" => id, "_type" => "reference"}

  defp row(of, stored, id, _blank), do: picked(of, stored, id)

  # Its rows are objects: one names a document, and none is a bare id.
  defp objects?(rows),
    do: Enum.any?(rows, &match?(%{"_ref" => _}, &1)) and not Enum.any?(rows, &is_binary/1)

  defp picked(field, %{} = stored, id)
       when is_binary(id) and id != "" and
              (is_map_key(stored, "_ref") or :erlang.map_get("_type", stored) == "reference") do
    now = PickedReference.put(field, stored, id)
    if now != stored and canonical?(field), do: Map.put_new(now, "_type", "reference"), else: now
  end

  defp picked(_field, _stored, posted), do: posted

  defp canonical?(field), do: not is_map_key(field, CanonicalShapes.keep_key())

  defp unused?(name), do: is_binary(name) and String.starts_with?(name, "_unused_")
end
