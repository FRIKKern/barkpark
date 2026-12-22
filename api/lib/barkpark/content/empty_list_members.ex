defmodule Barkpark.Content.EmptyListMembers do
  @moduledoc """
  Finds empty rows in scalar, reference and image list fields, so publish can
  refuse them (owner ruling #47, task-fe2dcfc7cb681922).

  Studio keeps a freshly added list row as `null` in the draft, so the row
  survives the next autosave while the editor fills it in. Publish used to copy
  that `null` (or an empty string, or a reference with no target) to the
  public API, and a site that loops over the list crashed on it. Publish now
  refuses with one message per empty row, for example
  `Keywords row 3 is empty, fill it in or remove it`. Drafts are untouched.

  An image row with no picture (`Picture.blank?/2`) is such a row too: the one
  Remove leaves, one just added, or one with words and no image chosen
  (task-55c5fa3274ae1182).

  Checks scalar, reference and image lists declared as `arrayOf` or `array` at the
  top level and inside `composite` fields. Implicit republishes also check
  named reference members of mixed lists with an error-level required rule.
  """

  alias Barkpark.Content.{Edges, Picture, Validation}

  @scalar_types ~w(string text number url email date datetime slug codelist boolean)
  @list_types ~w(arrayOf array)

  @typedoc "One empty row: the top-level field it belongs to, its row index and the message."
  @type finding :: %{field: String.t(), index: non_neg_integer(), message: String.t()}

  @doc """
  Every empty member in `content` per the schema's field list. `schema` is a
  `%Barkpark.Content.Schema{}` or any map with a `fields` (or `"fields"`) list
  of string-keyed field maps. Pass `include_mixed_references: true` for an
  implicit republish that uses the writer's schema verdict.
  """
  @spec findings(map() | nil, map() | nil, keyword()) :: [finding()]
  def findings(content, schema, opts \\ [])

  def findings(content, schema, opts) when is_map(content) and is_map(schema) do
    include_mixed? = Keyword.get(opts, :include_mixed_references, false)

    schema
    |> fields_of()
    |> Enum.flat_map(fn field -> field_findings(field, content, nil, field, include_mixed?) end)
  end

  def findings(_content, _schema, _opts), do: []

  @doc """
  The findings as the flat error map the write doors return in a 422
  `validation_failed` body: `%{field => [message, ...]}`.
  """
  @spec error_map([finding()]) :: %{optional(String.t()) => [String.t()]}
  def error_map(findings) do
    Enum.reduce(findings, %{}, fn %{field: f, message: m}, acc ->
      Map.update(acc, f, [m], &(&1 ++ [m]))
    end)
  end

  defp fields_of(%{fields: fields}) when is_list(fields), do: fields
  defp fields_of(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields_of(_), do: []

  defp field_findings(
         %{"type" => type, "name" => name} = field,
         content,
         prefix,
         top,
         include_mixed?
       )
       when is_binary(name) and is_map(content) do
    value = Map.get(content, name)
    label = join_label(prefix, label(field))
    kind = if type in @list_types and is_list(value), do: member_kind(field, include_mixed?)

    cond do
      kind != nil ->
        value
        |> Enum.with_index()
        |> Enum.filter(fn {member, _} -> empty?(member, kind) end)
        |> Enum.map(fn {_member, idx} ->
          %{
            field: top["name"],
            index: idx,
            message: "#{label} row #{idx + 1} is empty, fill it in or remove it"
          }
        end)

      type == "composite" and is_map(value) and is_list(field["fields"]) ->
        Enum.flat_map(field["fields"], &field_findings(&1, value, label, top, include_mixed?))

      true ->
        []
    end
  end

  defp field_findings(_field, _content, _prefix, _top, _include_mixed?), do: []

  defp member_kind(%{"of" => %{"type" => "image"} = of}, _include_mixed?),
    do: {:image, of["fields"]}

  defp member_kind(%{"of" => [%{"type" => "image"} = of]}, _include_mixed?),
    do: {:image, of["fields"]}

  defp member_kind(%{"of" => %{"type" => t}}, _include_mixed?), do: kind_of(t)

  defp member_kind(%{"of" => [_ | _] = descriptors}, include_mixed?) do
    kinds = descriptors |> Enum.map(&(is_map(&1) && kind_of(&1["type"]))) |> Enum.uniq()

    case kinds do
      [kind] when kind in [:scalar, :reference] ->
        kind

      _ when include_mixed? ->
        references =
          for %{"name" => name, "type" => "reference"} = member <- descriptors,
              is_binary(name) and name != "",
              into: %{},
              do: {name, member}

        if map_size(references) > 0, do: {:mixed, references}

      _ ->
        nil
    end
  end

  defp member_kind(_field, _include_mixed?), do: nil

  defp kind_of("reference"), do: :reference
  defp kind_of(t) when t in @scalar_types, do: :scalar
  defp kind_of(_), do: nil

  defp empty?(%{"_type" => name} = member, {:mixed, references}),
    do: Validation.missing_required_reference?(member, Map.get(references, name))

  defp empty?(_member, {:mixed, _references}), do: false
  defp empty?(image, {:image, fields}), do: Picture.blank?(image, fields)
  defp empty?(nil, _kind), do: true
  defp empty?(s, _kind) when is_binary(s), do: String.trim(s) == ""

  defp empty?(%{} = ref, :reference) do
    case Edges.reference_target(ref) do
      nil -> true
      target -> String.trim(target) == ""
    end
  end

  defp empty?(_member, _kind), do: false

  defp label(field) do
    case field["title"] do
      t when is_binary(t) and t != "" -> t
      _ -> humanize(field["name"])
    end
  end

  defp humanize(name) do
    name
    |> String.replace(~r/[_-]+/, " ")
    |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")
    |> String.capitalize()
  end

  defp join_label(nil, label), do: label
  defp join_label(prefix, label), do: "#{prefix} › #{label}"
end
