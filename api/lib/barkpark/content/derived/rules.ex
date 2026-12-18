defmodule Barkpark.Content.Derived.Rules do
  @moduledoc """
  The derived-field rules a schema declares (publish hooks, gh-23013).

  A top-level schema field carries a `derived` object. The field's value is
  then written by the server after every publish, so a reader gets it from the
  row with no extra query:

      {"name": "urlPath", "type": "string",
       "derived": {"kind": "path", "from": "slug", "via": "parent", "prefix": "/kategori"}}

      {"name": "ancestors", "type": "array",
       "derived": {"kind": "ancestors", "via": "parent"}}

      {"name": "brand", "type": "string",
       "derived": {"kind": "inherit", "from": "ownBrand", "via": "parent"}}

  ## Kinds

    * `path`: the referenced document's `field`, then `/`, then this
      document's `from` (a string, or a slug object with `current`). With no
      referenced document the value is `prefix` + `/` + `from`. An empty
      `from` gives no value.
    * `ancestors`: the referenced document's `field` (a list of ids) with the
      referenced id appended, root first. No referenced document gives `[]`.
    * `inherit`: this document's `from` when it is set, otherwise the
      referenced document's `field`.

  `via` names a top-level `reference` field of the same schema. `field` names
  the field read on the referenced document and defaults to the derived
  field's own name, so a category's `urlPath` builds on its parent's
  `urlPath`. `via` is optional for `path` and required for the other kinds.

  The schema is the registration: a workspace, project and dataset declare
  their own rules with `bp schema apply`, and the rules apply only to
  documents in that same scope.
  """

  @kinds ~w(path ancestors inherit)
  @needs_via ~w(ancestors inherit)
  @keys ~w(kind from via field prefix)

  @type rule :: %{
          field: String.t(),
          kind: String.t(),
          from: String.t() | nil,
          via: String.t() | nil,
          source: String.t(),
          prefix: String.t()
        }

  @doc "The kinds a rule may name."
  def kinds, do: @kinds

  @doc """
  The rules a schema (a `%SchemaDefinition{}` or a map with `fields`)
  declares. Malformed rules are skipped: `validate/1` refuses them when the
  schema is applied, so only rows stored before that check can hold one.
  """
  @spec for_schema(map() | nil) :: [rule()]
  def for_schema(%{fields: fields}), do: from_fields(fields)
  def for_schema(%{"fields" => fields}), do: from_fields(fields)
  def for_schema(_), do: []

  @doc "Whether any schema in the list declares a rule."
  @spec any?([map()]) :: boolean()
  def any?(schemas), do: Enum.any?(schemas, &(for_schema(&1) != []))

  defp from_fields(fields) when is_list(fields) do
    for %{"name" => name, "derived" => spec} = _field <- fields,
        is_binary(name),
        errors(name, spec, fields) == [],
        do: build(name, spec)
  end

  defp from_fields(_), do: []

  defp build(name, spec) do
    %{
      field: name,
      kind: spec["kind"],
      from: spec["from"],
      via: spec["via"],
      source: spec["field"] || name,
      prefix: spec["prefix"] || ""
    }
  end

  @doc """
  Every problem with the `derived` objects in a schema's `fields`, as
  `"<field>: <message>"` strings. `[]` when every rule is well formed.
  """
  @spec validate(term()) :: [String.t()]
  def validate(fields) when is_list(fields) do
    top =
      for %{"name" => name, "derived" => spec} <- fields,
          message <- errors(name, spec, fields),
          do: "#{name}: #{message}"

    nested =
      for field <- fields,
          is_map(field),
          child <- List.wrap(field["fields"]) ++ List.wrap(field["of"]),
          path <- nested_derived(child, [field["name"]]),
          do: "#{Enum.join(path, ".")}: derived is read on top-level fields only"

    top ++ nested
  end

  def validate(_), do: []

  # Dotted paths of nested fields that carry `derived`, which no run reads.
  defp nested_derived(field, path) when is_map(field) do
    here = path ++ [field["name"] || "[]"]
    own = if Map.has_key?(field, "derived"), do: [here], else: []

    own ++
      Enum.flat_map(
        List.wrap(field["fields"]) ++ List.wrap(field["of"]),
        &nested_derived(&1, here)
      )
  end

  defp nested_derived(_field, _path), do: []

  defp errors(_name, spec, _fields) when not is_map(spec),
    do: ["derived must be an object"]

  defp errors(name, spec, fields) do
    names = for %{"name" => n} <- fields, is_binary(n), do: n
    kind = spec["kind"]

    [
      unknown_keys(spec),
      kind_error(kind),
      via_error(name, kind, spec["via"], fields),
      from_error(name, kind, spec["from"], names),
      string_error("field", spec["field"]),
      string_error("prefix", spec["prefix"]),
      if(Map.has_key?(spec, "prefix") and kind != "path", do: "prefix is only read by kind path")
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp unknown_keys(spec) do
    case Map.keys(spec) -- @keys do
      [] ->
        nil

      extra ->
        "unknown keys #{Enum.join(Enum.sort(extra), ", ")} (known: #{Enum.join(@keys, ", ")})"
    end
  end

  defp kind_error(kind) when kind in @kinds, do: nil
  defp kind_error(kind), do: "kind #{inspect(kind)} is not one of #{Enum.join(@kinds, ", ")}"

  defp via_error(_name, kind, nil, _fields) when kind in @needs_via,
    do: "kind #{kind} needs via, a reference field"

  defp via_error(_name, _kind, nil, _fields), do: nil
  defp via_error(name, _kind, name, _fields), do: "via cannot name the derived field itself"

  defp via_error(_name, _kind, via, fields) when is_binary(via) do
    case Enum.find(fields, &match?(%{"name" => ^via}, &1)) do
      %{"type" => "reference"} -> nil
      nil -> "via #{inspect(via)} is not a field of this schema"
      _ -> "via #{inspect(via)} is not a reference field"
    end
  end

  defp via_error(_name, _kind, _via, _fields), do: "via must be a field name"

  defp from_error(_name, "path", nil, _names), do: "kind path needs from, the segment field"

  defp from_error(_name, "ancestors", from, _names) when not is_nil(from),
    do: "kind ancestors does not read from"

  defp from_error(_name, _kind, nil, _names), do: nil
  defp from_error(name, _kind, name, _names), do: "from cannot name the derived field itself"

  defp from_error(_name, _kind, from, names) when is_binary(from) do
    if from in names, do: nil, else: "from #{inspect(from)} is not a field of this schema"
  end

  defp from_error(_name, _kind, _from, _names), do: "from must be a field name"

  defp string_error(_key, nil), do: nil
  defp string_error(_key, value) when is_binary(value), do: nil
  defp string_error(key, _value), do: "#{key} must be a string"

  @doc "Schema changeset step: refuses a malformed `derived` object on apply."
  @spec validate_changeset(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def validate_changeset(changeset) do
    case Ecto.Changeset.get_change(changeset, :fields) do
      nil ->
        changeset

      fields ->
        Enum.reduce(validate(fields), changeset, fn message, acc ->
          Ecto.Changeset.add_error(acc, :fields, "derived " <> message)
        end)
    end
  end
end
