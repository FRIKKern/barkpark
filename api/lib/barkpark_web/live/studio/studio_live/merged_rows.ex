defmodule BarkparkWeb.Studio.StudioLive.MergedRows do
  @moduledoc """
  The form buffer after an autosave follows what the save kept of another
  editor's row (task-6358266bc9c536fd).

  B saves `r3.note` before A's tab hears of it. A autosaves `r1`: the save
  keeps B's note (`ObjectRebase`, a subfield the post did not change takes
  the store's), and the socket's base becomes the saved document. The buffer
  took the post, which still held the old note. A's next post sent it, it
  differed from the new base, and it was written over B's as A's edit: by a
  second autosave, or by a press such as removing a row.

  So a subfield of a keyed row that the post left as the base had it takes
  what the save wrote (`follow/5`). A subfield A changed keeps A's. All
  three are read in form shape (`Forms.doc_to_form/2`).

  The redraw does not reach an input that has the caret: LiveView leaves a
  focused input alone, so A's page can still show, and post, the old note.
  Each followed subfield is kept as `{old, new}` until the page posts
  something else there (`posted/2`): a post that still carries `old` is the
  page that was never drawn `new`, and reads as `new`, never as A's edit.
  A post of other words there is A's, typed on `old`: `TextRejoin` holds
  it under the banner (`stale?/3`, task-848d80ae74a5661b), and a Save
  writes it.

  As `ObjectRebase` reads rows: only a field whose `_key`s are unique in the
  post, the base and the save, only a row whose `_type` is the saved row's,
  and only scalar subfields of the row's member type. A row's rich text
  keeps its own reads (`RichTextRemote`); nested lists and objects are not
  walked; a keyless row is left as posted.
  """

  alias Barkpark.Content.Forms

  @not_scalar ~w(richText arrayOf composite)

  @doc """
  `{params, followed}`: the post with each followed subfield (the socket's
  `:editor_rows_followed`) that the page still shows as `old` read as `new`,
  and the entries still followed. One the page posted otherwise, or whose
  buffer no longer holds `new`, is dropped.
  """
  def posted(params, socket) when is_map(params) do
    form = socket.assigns[:editor_form] || %{}

    case socket.assigns[:editor_rows_followed] do
      {id, %{} = followed} when map_size(followed) > 0 ->
        if id == doc_id(socket.assigns[:editor_doc]),
          do: Enum.reduce(followed, {params, %{}}, &posted_one(&1, &2, form)),
          else: {params, %{}}

      _ ->
        {params, %{}}
    end
  end

  def posted(params, _socket), do: {params, %{}}

  @doc """
  Whether `mine`, posted at a followed subfield (`{field, _key, sub}`), is
  A's words typed on `old`: neither `old` nor `new`, while the buffer still
  holds `new` (task-848d80ae74a5661b). The page never showed `new` there,
  so `TextRejoin` holds it, as it holds a row string typed on a value the
  page was never sent.
  """
  def stale?(socket, {key, k, sub} = path, mine) do
    with {id, %{} = followed} <- socket.assigns[:editor_rows_followed],
         true <- id == doc_id(socket.assigns[:editor_doc]),
         {old, new} <- Map.get(followed, {key, k, sub}) do
      mine not in [old, new] and at(socket.assigns[:editor_form] || %{}, path) == new
    else
      _ -> false
    end
  end

  defp posted_one({{key, k, sub} = path, {old, new}}, {params, kept}, form) do
    with {:ok, i} <- index(Map.get(params, key), k),
         ^new <- at(form, path),
         %{} = row <- params |> Map.fetch!(key) |> Enum.at(i),
         ^old <- Map.get(row, sub) do
      rows = List.replace_at(Map.fetch!(params, key), i, Map.put(row, sub, new))
      {Map.put(params, key, rows), Map.put(kept, path, {old, new})}
    else
      _ -> {params, kept}
    end
  end

  @doc """
  `{form, followed}`: `form` (the buffer after the post) with each untouched
  scalar subfield of a keyed row set to `saved_doc`'s where `base_doc` (what
  the post was read against) held another value, and `followed` (from
  `posted/2`) with those added, under the saved document's id.
  """
  def follow(form, base_doc, saved_doc, %{fields: fields} = schema, followed)
      when is_map(form) and is_map(base_doc) and is_map(saved_doc) and is_list(fields) do
    base = Forms.doc_to_form(base_doc, schema)
    saved = Forms.doc_to_form(saved_doc, schema)

    {form, followed} =
      Enum.reduce(fields, {form, followed}, fn
        %{"name" => key, "type" => "arrayOf", "of" => of}, {f, acc} when is_binary(key) ->
          with rows when is_list(rows) <- Map.get(f, key),
               b when is_list(b) <- Map.get(base, key),
               s when is_list(s) <- Map.get(saved, key),
               true <- Enum.all?([rows, b, s], &unique_keys?/1) do
            {rows, acc} = rows(rows, by_key(b), by_key(s), List.wrap(of), {key, acc})
            {Map.put(f, key, rows), acc}
          else
            _ -> {f, acc}
          end

        _, f_acc ->
          f_acc
      end)

    {form, {doc_id(saved_doc), followed}}
  rescue
    # A document the form cannot project: the buffer stays as posted.
    _ -> {form, {doc_id(saved_doc), %{}}}
  end

  def follow(form, _base_doc, saved_doc, _schema, _followed),
    do: {form, {doc_id(saved_doc), %{}}}

  defp rows(rows, base, saved, of, {key, followed}) do
    Enum.map_reduce(rows, followed, fn
      %{"_key" => k} = row, acc when is_binary(k) and k != "" ->
        with %{} = b <- Map.get(base, k),
             %{} = s <- Map.get(saved, k),
             true <- Map.get(row, "_type") == Map.get(s, "_type") do
          scalars = scalars(of, row)

          Enum.reduce(row, {row, acc}, fn {sub, value}, {r, a} ->
            if sub in scalars and Map.has_key?(b, sub) and Map.has_key?(s, sub) and
                 value == b[sub] and s[sub] != b[sub],
               do: {Map.put(r, sub, s[sub]), Map.put(a, {key, k, sub}, {value, s[sub]})},
               else: {r, a}
          end)
        else
          _ -> {row, acc}
        end

      row, acc ->
        {row, acc}
    end)
  end

  defp unique_keys?(rows) do
    keys = for %{"_key" => k} <- rows, do: k
    keys == Enum.uniq(keys)
  end

  defp by_key(rows) do
    for %{"_key" => k} = row <- rows, is_binary(k) and k != "", into: %{}, do: {k, row}
  end

  defp index(rows, k) when is_list(rows) do
    case Enum.find_index(rows, &match?(%{"_key" => ^k}, &1)) do
      nil -> :error
      i -> {:ok, i}
    end
  end

  defp index(_rows, _k), do: :error

  defp at(form, {key, k, sub}) do
    with {:ok, i} <- index(Map.get(form, key), k),
         %{} = row <- form |> Map.fetch!(key) |> Enum.at(i),
         do: Map.get(row, sub)
  end

  defp doc_id(%{doc_id: id}), do: id
  defp doc_id(_doc), do: nil

  # The scalar subfields the row's member type declares, by its `_type`
  # (the one member when the row names none).
  defp scalars(of, row) do
    type = Map.get(row, "_type")

    member =
      Enum.find(of, fn m ->
        is_map(m) and m["type"] == "composite" and
          (m["name"] == type or (is_nil(type) and length(of) == 1))
      end)

    for %{"name" => name, "type" => t} <- (member && member["fields"]) || [],
        t not in @not_scalar,
        do: name
  end
end
