defmodule Barkpark.Content.Forms.PickedOver do
  @moduledoc """
  What a pick in a reference or an image field leaves as it was
  (task-4a756d15b1672d5a).

  The reference picker posts the id of the document picked, and nothing else.
  The save made a new `{_ref, _type}` of it, so a stored reference lost its
  `_weak`, a row its `_key`, and both any key of their own, when the editor
  only chose another document. Here the id is put into the stored reference
  instead, wherever it sits: a field, an object, a row, an object in a row.

  Remove in a row of references or images posts "". The row is still there,
  empty, so it keeps its `_key` (and `_type`), as an empty row the desk adds
  has: the next pick lands in the same row.

  Only a value the page posted as text is read as a pick. A reference posted
  as an object (an undo, a moved row, a whole object pasted) says itself what
  it holds and is taken as it is. A reference posted with the id it has
  stored was not touched, and is left to `Barkpark.Content.Forms`, which
  keeps the stored value.

  An image's picker posts the whole image, so what it keeps is decided there
  (`bp-media-picker.js`).
  """

  alias Barkpark.Content.Forms

  @doc """
  `posted` (in storage shape) with each pick in it written into what
  `stored` holds at the same place. `raw` is the same post as the browser
  sent it, and `fields` the schema's.
  """
  @spec keep(map(), map(), map(), [map()] | nil) :: map()
  def keep(posted, raw, stored, fields)
      when is_map(posted) and is_map(raw) and is_map(stored) and is_list(fields) do
    Enum.reduce(fields, posted, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(raw, name) ->
        Map.put(acc, name, value(field, acc[name], raw[name], stored[name]))

      _field, acc ->
        acc
    end)
  end

  def keep(posted, _raw, _stored, _fields), do: posted

  defp value(%{"type" => "reference"}, posted, raw, %{} = stored) when is_binary(raw) do
    id = String.trim(raw)

    if id == "" or id == stored["_ref"] or not (is_map_key(stored, "_ref") or keyed?(stored)),
      do: posted,
      else: Map.put(stored, "_ref", id)
  end

  defp value(%{"type" => "composite", "fields" => fields}, %{} = posted, %{} = raw, %{} = stored)
       when not is_struct(posted),
       do: keep(posted, raw, stored, fields)

  defp value(%{"type" => "arrayOf"} = field, posted, raw, stored) when is_list(stored) do
    with rows when is_list(rows) <- rows(posted),
         sent when is_list(sent) and length(sent) == length(rows) <- rows(raw) do
      same_length? = length(rows) == length(stored)

      [rows, sent]
      |> Enum.zip()
      |> Enum.with_index(fn {row, raw}, i ->
        at = if same_length?, do: Enum.at(stored, i)
        row(field["of"], row, raw, stored_row(row, at, stored))
      end)
    else
      _ -> posted
    end
  end

  defp value(_field, posted, _raw, _stored), do: posted

  # A row that names its `_key` is that row wherever it now is; any other is
  # the row at its place, while no row was added or taken away.
  defp stored_row(%{"_key" => key}, %{"_key" => key} = at, _stored), do: at

  defp stored_row(%{"_key" => key}, _at, stored),
    do: Enum.find(stored, &match?(%{"_key" => ^key}, &1))

  defp stored_row(_row, at, _stored), do: at

  defp row(%{"type" => type}, _row, "", %{"_key" => key} = stored)
       when type in ~w(reference image) and is_binary(key),
       do: Map.take(stored, ["_key", "_type"])

  defp row(%{} = of, row, raw, stored), do: value(of, row, raw, stored)

  # A list of several kinds of row: the member the row's `_type` names.
  defp row(members, %{} = row, raw, stored) when is_list(members) do
    case Forms.member_for(members, row["_type"]) do
      %{} = member -> value(member, row, raw, stored)
      nil -> row
    end
  end

  defp row(_of, row, _raw, _stored), do: row

  defp keyed?(stored), do: is_binary(stored["_key"])

  # The page posts a list as a map by index (`Forms.indexed_map_to_list/1`).
  defp rows(list) when is_list(list), do: list
  defp rows(%{} = map) when not is_struct(map), do: Forms.indexed_map_to_list(map)
  defp rows(_value), do: nil
end
