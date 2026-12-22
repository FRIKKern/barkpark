defmodule BarkparkWeb.Studio.StudioLive.PostedReferences do
  @moduledoc """
  A reference the person points at another document keeps what else is stored on
  it (task-084d5e8471b6e403).

  The page posts a reference as the id its picker holds, for every reference in
  the form and at every change. The save made a new `{_ref, _type}` of a changed
  one, and with `:canonical_shape_writes` off, as Barkpark is delivered, the id
  alone in a list or an object: a row's `_key` and the reference's own keys went.

  `whole/4` runs before a post is read. It makes a posted id the reference that
  is stored there, as this tab last heard (`Lifecycle.base_doc/1`: the form
  buffer can hold ids alone), pointed at the new document
  (`Barkpark.Content.Forms.PickedReference`), only where both are certain:

    * the person chose it: it is another id than the stored one, and either the
      post names that input as the changed one, or this page was never drawn with
      that id there (`PostBases.contents/1`);
    * what is stored there is an object that names a document.

  Every other id is left as it was posted, and the save reads it as it always
  has. It alone decides that a field is untouched: an id the page still showed
  from before another editor's save must reach it as an id.

  A list with such a choice in it is written as one value: the stored rows, with
  the changed ones changed, since a post adds, removes and moves none.
  Which row a posted one is, `Barkpark.Content.Forms.stored_rows/3` says, as for
  the save and the form: by `_key`, else by place in a list whose keys are the
  same in the same places, else none. References are asked about as objects are,
  since their rows post their keys too. With a row in doubt, or an index that is
  no row's (`-1`, `01`, `x`, a gap), the whole list is left as posted.

  A row of references posts its key as a row of objects does,
  `doc[refs][1]._key`. That input finds the row and is taken off here, matched
  or not: it is never written.
  """

  alias Barkpark.Content.Forms
  alias Barkpark.Content.Forms.PickedReference
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path

  # Every list here has rows of its own keys (`Forms.stored_rows/3`).
  @rows %{"type" => "arrayOf", "of" => %{"type" => "composite"}}

  @doc """
  `params` (the page's post) with each reference it changes whole, read in
  `stored` (the document's content) by the schema's `fields`, marked for their
  stored shapes (`CanonicalShapes.for_type/2`). `drawn`: the contents this page
  has been drawn with.
  """
  @spec whole(map(), map(), [map()] | nil, [map()]) :: map()
  def whole(params, stored, fields, drawn \\ [])

  def whole(params, stored, fields, drawn)
      when is_map(params) and is_map(stored) and is_list(fields) do
    params = Path.unmangle_params(params, for(%{"name" => name} <- fields, do: name))

    page = %{
      now: {stored, matched(params, stored)},
      drawn: for(content <- drawn, is_map(content), do: {content, matched(params, content)}),
      target: target(params),
      fields: fields
    }

    params = take_keys(params)

    params
    |> objects_lists(page)
    |> Map.new(fn
      {"doc", %{} = doc} -> {"doc", top(doc, page)}
      {"doc[" <> _ = name, id} when is_binary(id) -> {name, single(name, id, page)}
      other -> other
    end)
  end

  def whole(params, _stored, _fields, _drawn), do: params

  # The changed input's own name. LiveView hands on `doc[box].refs[0]` as Plug
  # reads it, `["doc", "box].refs[0"]`.
  defp target(%{"_target" => ["doc" | [_ | _] = rest]}), do: "doc[#{Enum.join(rest, "][")}]"
  defp target(%{"_target" => [name]}), do: name
  defp target(_params), do: nil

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

  # Whether `doc[a][0][1]`, as Plug nests it at any depth, was posted.
  defp nested?(doc, "doc" <> steps) do
    Regex.match?(~r/\A(\[[^\[\]]*\]){2,}\z/, steps) and
      ~r/[^\[\]]+/
      |> Regex.scan(steps)
      |> Enum.reduce(doc, fn [key], at -> if is_map(at), do: at[key] end)
      |> is_nil()
      |> Kernel.not()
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

  # ── what the person chose ─────────────────────────────────────────────────

  # The reference stored at the input `name`, when the post points it at
  # another document; else nil.
  defp chosen(name, id, page) do
    with true <- is_binary(id) and id != "",
         %{"_ref" => _} = held <- held(name, page.now),
         true <- FieldInputs.reference_id(held) != id,
         false <- stale?(name, id, page) do
      held
    else
      _ -> nil
    end
  end

  # An id this page has shown there, and the post is no change of that input: it
  # can be what another editor's save has since replaced.
  defp stale?(name, id, page),
    do: name != page.target and Enum.any?(page.drawn, &(shows(name, &1) == id))

  # The id the input `name` shows for a content; nil where it has no such place.
  defp shows(name, {_content, lists} = seen),
    do: if(place(name, lists), do: name |> held(seen) |> FieldInputs.reference_id())

  defp held(name, {content, lists}) do
    case place(name, lists) do
      [_ | _] = at -> FormPath.get(content, at)
      _ -> nil
    end
  end

  # ── what is written ───────────────────────────────────────────────────────

  # Each list of references inside an object, as one value under its own name.
  defp objects_lists(params, %{now: {stored, lists}} = page) do
    Enum.reduce(lists, params, fn {list, %{at: at, posted: rows}}, acc ->
      ids = for i <- rows, into: %{}, do: {i, acc["#{list}[#{i}]"]}

      with %{"of" => %{"type" => "reference"} = of} <- Path.field_at(page.fields, at, stored),
           rows when is_list(rows) <- list(list, of, ids, page) do
        acc |> Map.drop(Enum.map(ids, fn {i, _id} -> "#{list}[#{i}]" end)) |> Map.put(list, rows)
      else
        _ -> acc
      end
    end)
  end

  # The names Plug nests under `doc`: a field, or a list that is one.
  defp top(doc, page) do
    Enum.reduce(page.fields, doc, fn
      %{"name" => name, "type" => "reference"}, acc when is_map_key(acc, name) ->
        Map.update!(acc, name, &single("doc[#{name}]", &1, page))

      %{"name" => name, "type" => "arrayOf", "of" => %{"type" => "reference"} = of}, acc
      when is_map(:erlang.map_get(name, acc)) ->
        ids = Map.reject(acc[name], fn {i, _id} -> unused?(i) end)
        rows = list("doc[#{name}]", of, ids, page)
        if rows, do: Map.put(acc, name, rows), else: acc

      _field, acc ->
        acc
    end)
  end

  # The stored list with what the person changed in it. Nil when no reference in
  # it is pointed elsewhere, or a row is in doubt.
  defp list(list, of, ids, %{now: {stored, lists}} = page) do
    with %{at: at, places: places} <- lists[list],
         true <- Enum.all?(ids, fn {i, id} -> is_binary(id) and is_map_key(places, i) end),
         chosen = for({i, id} <- ids, held = chosen("#{list}[#{i}]", id, page), do: {i, held}),
         true <- chosen != [] do
      chosen = Map.new(chosen)

      Enum.reduce(ids, FormPath.get(stored, at), fn {i, id}, rows ->
        List.replace_at(rows, places[i], row(of, "#{list}[#{i}]", id, chosen[i], page))
      end)
    else
      _ -> nil
    end
  end

  # A row left alone is as stored; any other change of one is as posted.
  defp row(of, _name, id, %{} = held, _page), do: PickedReference.put(of, held, id)

  defp row(_of, name, id, nil, page) do
    if shows(name, page.now) == id or stale?(name, id, page),
      do: held(name, page.now),
      else: id
  end

  # A reference that is a field, of the document or of an object.
  defp single(name, id, %{now: {stored, lists}} = page) do
    with %{} = held <- chosen(name, id, page),
         at = place(name, lists),
         true <- is_binary(List.last(at)),
         %{"type" => "reference"} = field <- Path.field_at(page.fields, at, stored) do
      PickedReference.put(field, held, id)
    else
      _ -> id
    end
  end

  defp unused?(name), do: is_binary(name) and String.starts_with?(name, "_unused_")
end
