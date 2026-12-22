defmodule Barkpark.Content.ItemTypes do
  @moduledoc """
  An array item's `_type`, where Barkpark stores none.

  Sanity stores `_type` on every object-array item. Barkpark's single-member
  `arrayOf` stores the type in a marker field (`kind`, or the one the member's
  `options.typeField` names) or nowhere, when the member's `name` is the type.

  Both sides of the wire use these functions, so they cannot disagree:
  `Barkpark.Groq.DocumentSource` adds the type to what GROQ, a Sanity document
  read and the Sanity export answer, and tests it in SQL; and
  `Barkpark.Content.Mutations.AddedItemTypes` keeps an added type from being
  stored when a client sends it back.
  """

  @doc """
  The item's stored `_type`, else its marker field when the item has one, else
  the member's name. nil when none of them says. `of` is the array's member.
  """
  def type_of(%{"_type" => type}, _of), do: type

  def type_of(item, of) do
    case marker(of) do
      nil -> member_name(of)
      marker when is_map_key(item, marker) -> if is_binary(item[marker]), do: item[marker]
      _ -> member_name(of)
    end
  end

  @doc """
  The field that names an item's type: `options.typeField`, else `kind` when
  the member does not declare a `kind` of its own (then `kind` is the user's
  data, not a type).
  """
  def marker(%{"options" => %{"typeField" => field}}) when is_binary(field), do: field

  def marker(of) do
    if Enum.any?(of["fields"] || [], &match?(%{"name" => "kind"}, &1)), do: nil, else: "kind"
  end

  @doc "The member's own name, or nil."
  def member_name(%{"name" => name}) when is_binary(name) and name != "", do: name
  def member_name(_of), do: nil

  @doc "Adds `type_of/2` to each item of a rendered document that has no `_type`."
  def put(doc, %{fields: fields}) when is_list(fields), do: typed_fields(doc, fields)
  def put(doc, _schema), do: doc

  defp typed_fields(obj, fields) do
    Enum.reduce(fields, obj, fn
      %{"name" => name} = field, acc when is_binary(name) and is_map_key(acc, name) ->
        Map.update!(acc, name, &typed_value(&1, field))

      _, acc ->
        acc
    end)
  end

  defp typed_value(items, %{"type" => "arrayOf", "of" => %{"fields" => sub} = of})
       when is_list(items) and is_list(sub) do
    Enum.map(items, fn
      %{} = item ->
        item = typed_fields(item, sub)

        case type_of(item, of) do
          type when is_binary(type) -> Map.put_new(item, "_type", type)
          _ -> item
        end

      other ->
        other
    end)
  end

  defp typed_value(%{} = obj, %{"type" => t, "fields" => sub})
       when t in ["composite", "object"] and is_list(sub),
       do: typed_fields(obj, sub)

  defp typed_value(value, _field), do: value
end
