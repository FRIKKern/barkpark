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
  what the save wrote (`follow/4`). A subfield A changed keeps A's. All
  three are read in form shape (`Forms.doc_to_form/2`).

  The redraw does not reach an input that has the caret: LiveView leaves a
  focused input alone, so A's page can still show, and post, the old note,
  and it is written over B's as before. The server alone cannot tell that
  page from A setting the note back on purpose (#29478 review, X2b): the
  page has to say what it shows (task-fce4b6031c92c857). Nothing is kept
  between posts.

  As `ObjectRebase` reads rows: only a field whose `_key`s are unique in the
  post, the base and the save, only a row whose `_type` is the saved row's,
  and only scalar subfields of the row's member type. A row's rich text
  keeps its own reads (`RichTextRemote`); nested lists and objects are not
  walked; a keyless row is left as posted.
  """

  alias Barkpark.Content.Forms

  @not_scalar ~w(richText arrayOf composite)

  @doc """
  `form` (the buffer after the post) with each untouched scalar subfield of
  a keyed row set to `saved_doc`'s, where `base_doc` (what the post was read
  against) held another value.
  """
  def follow(form, base_doc, saved_doc, %{fields: fields} = schema)
      when is_map(form) and is_map(base_doc) and is_map(saved_doc) and is_list(fields) do
    base = Forms.doc_to_form(base_doc, schema)
    saved = Forms.doc_to_form(saved_doc, schema)

    Enum.reduce(fields, form, fn
      %{"name" => key, "type" => "arrayOf", "of" => of}, f when is_binary(key) ->
        with rows when is_list(rows) <- Map.get(f, key),
             b when is_list(b) <- Map.get(base, key),
             s when is_list(s) <- Map.get(saved, key),
             true <- Enum.all?([rows, b, s], &unique_keys?/1) do
          Map.put(f, key, rows(rows, by_key(b), by_key(s), List.wrap(of)))
        else
          _ -> f
        end

      _, f ->
        f
    end)
  rescue
    # A document the form cannot project: the buffer stays as posted.
    _ -> form
  end

  def follow(form, _base_doc, _saved_doc, _schema), do: form

  defp rows(rows, base, saved, of) do
    Enum.map(rows, fn
      %{"_key" => k} = row when is_binary(k) and k != "" ->
        with %{} = b <- Map.get(base, k),
             %{} = s <- Map.get(saved, k),
             true <- Map.get(row, "_type") == Map.get(s, "_type") do
          scalars = scalars(of, row)

          Enum.reduce(row, row, fn {sub, value}, r ->
            if sub in scalars and Map.has_key?(b, sub) and Map.has_key?(s, sub) and
                 value == b[sub] and s[sub] != b[sub],
               do: Map.put(r, sub, s[sub]),
               else: r
          end)
        else
          _ -> row
        end

      row ->
        row
    end)
  end

  defp unique_keys?(rows) do
    keys = for %{"_key" => k} <- rows, do: k
    keys == Enum.uniq(keys)
  end

  defp by_key(rows) do
    for %{"_key" => k} = row <- rows, is_binary(k) and k != "", into: %{}, do: {k, row}
  end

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
