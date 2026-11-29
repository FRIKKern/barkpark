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
  what the save wrote. A subfield A changed keeps A's. All three are read in
  form shape (`Forms.doc_to_form/2`). Only scalar subfields are followed: a
  row's rich text keeps its own reads (`RichTextRemote`), and a nested list
  or object is not walked.

  A keyless row, or one whose `_key` is in the list twice, is left as
  posted: nothing tells which stored row it is.
  """

  alias Barkpark.Content.Forms

  @not_scalar ~w(richText arrayOf composite)

  @doc """
  `form` (the buffer after the post) with each untouched scalar subfield of a
  keyed row set to `saved_doc`'s, where `base_doc` (what the post was read
  against) held another value.
  """
  def follow(form, base_doc, saved_doc, %{fields: fields} = schema)
      when is_map(form) and is_map(base_doc) and is_map(saved_doc) and is_list(fields) do
    base = Forms.doc_to_form(base_doc, schema)
    saved = Forms.doc_to_form(saved_doc, schema)

    Enum.reduce(fields, form, fn
      %{"name" => key, "type" => "arrayOf", "of" => of}, acc when is_binary(key) ->
        case {Map.get(acc, key), Map.get(base, key), Map.get(saved, key)} do
          {rows, b, s} when is_list(rows) and is_list(b) and is_list(s) ->
            Map.put(acc, key, rows(rows, keyed(b), keyed(s), keyed(rows), List.wrap(of)))

          _ ->
            acc
        end

      _, acc ->
        acc
    end)
  rescue
    # A document the form cannot project: the buffer stays as posted.
    _ -> form
  end

  def follow(form, _base_doc, _saved_doc, _schema), do: form

  defp rows(rows, base, saved, mine, of) do
    Enum.map(rows, fn
      %{"_key" => k} = row when is_binary(k) and is_map_key(mine, k) ->
        with %{} = b <- Map.get(base, k), %{} = s <- Map.get(saved, k) do
          scalars = scalars(of, row)

          Enum.reduce(row, row, fn {sub, value}, acc ->
            if sub in scalars and Map.has_key?(b, sub) and Map.has_key?(s, sub) and
                 value == b[sub] and s[sub] != b[sub],
               do: Map.put(acc, sub, s[sub]),
               else: acc
          end)
        else
          _ -> row
        end

      row ->
        row
    end)
  end

  # Each row by its `_key`, leaving out a key held twice.
  defp keyed(rows) do
    rows
    |> Enum.flat_map(fn
      %{"_key" => k} = row when is_binary(k) and k != "" -> [{k, row}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn
      {k, [row]} -> [{k, row}]
      _ -> []
    end)
    |> Map.new()
  end

  # The scalar subfields the row's member type declares.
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
