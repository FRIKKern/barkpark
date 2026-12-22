defmodule Barkpark.Content.PortableTextPaths do
  @moduledoc """
  Where a document's Portable Text `richText` values sit, at any depth: a
  top-level field, a member of a `composite`, a declared field of an `image`
  or `file` (schema-v2 checks those like a composite's), or an item (or an
  item's member) of an `arrayOf`. One walk for the `/v1` rule
  (`Barkpark.Content.PortableTextStrings`) and the census that counts the
  documents it touches (`Barkpark.Content.ShapeMigrations.HtmlRichText`), so
  the two name the same fields.

  A field is Portable Text when its type is `richText` and its format is
  (`Barkpark.Content.RichTextFormat.portable_text?/1`): not PortableDoc, not
  the legacy `body` / `blocks` region. That legacy name rule is for top-level
  fields only: a nested `richText` named `body` or `blocks` with no declared
  format is Portable Text (task-c96429380a5d589e).

  Paths are written as `/v1` patch paths are: `meta.inner`, and in an array
  `items[_key=="k1"].inner`, or `items[0].inner` for an item with no `_key`.
  The census names a field by its schema path, `items[].inner`.
  """

  alias Barkpark.Content.RichTextFormat

  @doc "True when `field`, a top-level field, is a Portable Text `richText` field."
  @spec portable_text?(map()) :: boolean()
  def portable_text?(field), do: pt?(field, false)

  # A nested field's name is not the legacy `body` / `blocks` region's, so
  # its format is read without it.
  defp pt?(field, nested?) when is_map(field) do
    field = stringify(field)

    field["type"] == "richText" and is_binary(field["name"]) and
      RichTextFormat.portable_text?(if nested?, do: Map.delete(field, "name"), else: field)
  end

  defp pt?(_field, _nested?), do: false

  @doc "True when `field` is a `composite` or `arrayOf` with a Portable Text field inside."
  @spec holds_portable_text?(map()) :: boolean()
  def holds_portable_text?(field) when is_map(field),
    do: Enum.any?(members(field), &(pt?(&1, true) or holds_portable_text?(&1)))

  def holds_portable_text?(_field), do: false

  @doc """
  Every non-blank string a Portable Text field of `fields` holds in
  `content`, at any depth, as `{path, string}`.
  """
  @spec strings([map()], map()) :: [{String.t(), String.t()}]
  def strings(fields, content), do: walk(fields, content, false)

  defp walk(fields, content, nested?) when is_list(fields) and is_map(content) do
    for f when is_map(f) <- fields,
        name = get(f, "name"),
        is_binary(name),
        found <- at(f, Map.get(content, name), name, nested?),
        do: found
  end

  defp walk(_fields, _content, _nested?), do: []

  # What one field's value holds, the field at `path`.
  defp at(field, value, path, nested?) do
    cond do
      pt?(field, nested?) ->
        if blank?(value), do: [], else: [{path, value}]

      is_map(value) and kind(field) == :composite ->
        walk(members(field), value, true) |> under(path <> ".")

      is_list(value) and kind(field) == :array ->
        items(field, value, path)

      true ->
        []
    end
  end

  defp items(field, value, path) do
    value
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} ->
      item_path = path <> segment(item, i)

      case item_shape(field, item) do
        %{} = shape -> at(Map.put(stringify(shape), "name", item_path), item, item_path, true)
        nil -> []
      end
    end)
  end

  # One item's shape: the array's `of`, or the named member its `_type` picks.
  defp item_shape(field, item) do
    case get(field, "of") do
      %{} = of -> of
      [_ | _] = named when is_map(item) -> Enum.find(named, &(get(&1, "name") == item["_type"]))
      _ -> nil
    end
  end

  defp under(found, prefix), do: Enum.map(found, fn {path, v} -> {prefix <> path, v} end)

  @doc """
  `value` of `field` with `fun` applied to each Portable Text string inside
  it and the field it is the value of (the census's convert).
  """
  @spec map_strings(map(), term(), (String.t(), map() -> term())) :: term()
  def map_strings(field, value, fun), do: map_strings(field, value, fun, false)

  defp map_strings(field, value, fun, nested?) do
    cond do
      pt?(field, nested?) and not blank?(value) ->
        fun.(value, stringify(field))

      is_map(value) and kind(field) == :composite ->
        Enum.reduce(members(field), value, fn f, acc ->
          name = get(f, "name")

          if is_binary(name) and Map.has_key?(acc, name),
            do: Map.update!(acc, name, &map_strings(f, &1, fun, true)),
            else: acc
        end)

      is_list(value) and kind(field) == :array ->
        Enum.map(value, fn item ->
          case item_shape(field, item) do
            %{} = shape -> map_strings(Map.put(stringify(shape), "name", "item"), item, fun, true)
            nil -> item
          end
        end)

      true ->
        value
    end
  end

  @doc """
  Where `from` and `to` (the census's old and new value of field `name`)
  differ by a string turned into blocks: `{schema_path, path, string, blocks}`.
  """
  @spec converted(String.t(), term(), term()) :: [{String.t(), String.t(), term(), term()}]
  def converted(name, from, to), do: diff(from, to, name, name)

  defp diff(from, to, schema_path, path) when is_binary(from) and is_list(to),
    do: [{schema_path, path, from, to}]

  defp diff(%{} = from, %{} = to, schema_path, path) do
    Enum.flat_map(from, fn {k, v} ->
      if is_binary(k) and Map.has_key?(to, k),
        do: diff(v, to[k], schema_path <> "." <> k, path <> "." <> k),
        else: []
    end)
  end

  defp diff(from, to, schema_path, path)
       when is_list(from) and is_list(to) and length(from) == length(to) do
    [from, to, Enum.to_list(0..(length(from) - 1)//1)]
    |> Enum.zip()
    |> Enum.flat_map(fn {a, b, i} -> diff(a, b, schema_path <> "[]", path <> segment(a, i)) end)
  end

  defp diff(_from, _to, _schema_path, _path), do: []

  defp segment(%{"_key" => key}, _i) when is_binary(key) and key != "",
    do: ~s([_key=="#{key}"])

  defp segment(_item, i), do: "[#{i}]"

  # A named array member (`of: [{name, fields}]`) may carry no `type`: its
  # `fields` make it an object. So do an `image`'s or `file`'s declared
  # `fields`, kept on the asset object beside `url` / `asset`
  # (task-96415bc1647c4330); a bare URL string holds none.
  defp kind(field) do
    case get(field, "type") do
      t when t in ["composite", "object"] -> :composite
      "arrayOf" -> :array
      t when t in [nil, "image", "file"] -> if is_list(get(field, "fields")), do: :composite
      _ -> nil
    end
  end

  # The fields a field holds: a composite's own, or every item shape of an array.
  defp members(field) do
    case kind(field) do
      :composite ->
        List.wrap(get(field, "fields")) |> Enum.filter(&is_map/1)

      :array ->
        case get(field, "of") do
          %{} = of -> [Map.put(of, "name", "item")]
          [_ | _] = named -> Enum.flat_map(named, &member_fields/1)
          _ -> []
        end

      nil ->
        []
    end
  end

  defp member_fields(%{} = m), do: List.wrap(get(m, "fields")) |> Enum.filter(&is_map/1)
  defp member_fields(_m), do: []

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  defp get(map, key), do: Map.get(map, key) || Map.get(map, String.to_existing_atom(key))

  defp stringify(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
end
