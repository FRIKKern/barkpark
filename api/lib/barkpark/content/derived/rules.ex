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

  `via` names a top-level `reference` field of the same schema. Neither
  `from` nor `via` may name another derived field: its stored value is the
  server's, and a draft could forge it before the run replaces it. `field` names
  the field read on the referenced document and defaults to the derived
  field's own name, so a category's `urlPath` builds on its parent's
  `urlPath`. `via` is optional for `path` and required for the other kinds.
  The referenced document is looked up among the types the `via` field names
  (`refType`, `to`, `refTypes`); an id that two of them publish, or that two
  types publish when the field names none, resolves to nothing.

  A derived field is the server's: a value a draft carries for it is replaced
  on publish (`Barkpark.Content.Derived.stamp/1`). Its name may not be a
  reserved envelope key (`_id`, `_type`, `_rev`, …), which content never keeps.

  A rule never copies a value to readers who could not read its source
  (`Barkpark.Content.Derived.Disclosure`): `from` and `via` must be readable
  by everyone who reads the derived field, or the schema is refused, and a
  referenced document's `field` that is narrower than the derived field is not
  copied (the run writes no value).

  The schema is the registration: a workspace, project and dataset declare
  their own rules with `bp schema apply`, and the rules apply only to
  documents in that same scope.
  """

  alias Barkpark.Content.Derived.Disclosure
  alias Barkpark.Content.Envelope

  @kinds ~w(path ancestors inherit)
  @needs_via ~w(ancestors inherit)
  @keys ~w(kind from via field prefix)

  @type rule :: %{
          field: String.t(),
          kind: String.t(),
          from: String.t() | nil,
          via: String.t() | nil,
          source: String.t(),
          prefix: String.t(),
          targets: [String.t()],
          audience: Disclosure.audience(),
          from_field: map() | nil,
          schema: map()
        }

  @doc "The kinds a rule may name."
  def kinds, do: @kinds

  @doc """
  The rules a schema (a `%SchemaDefinition{}` or a map with `fields`)
  declares. Malformed rules are skipped: `validate/1` refuses them when the
  schema is applied, so only rows stored before that check can hold one.
  """
  @spec for_schema(map() | nil) :: [rule()]
  def for_schema(%{} = schema) do
    case fields_of(schema) do
      fields when is_list(fields) ->
        for %{"name" => name, "derived" => spec} = field <- fields,
            is_binary(name),
            errors(name, spec, fields, schema) == [],
            do: build(field, spec, fields, schema)

      _ ->
        []
    end
  end

  def for_schema(_), do: []

  @doc """
  The names of every top-level field that declares `derived`, well formed or
  not: the keys only the server writes. Reserved envelope keys are left out.
  """
  @spec derived_fields(map() | nil) :: [String.t()]
  def derived_fields(%{} = schema) do
    case fields_of(schema) do
      fields when is_list(fields) ->
        for %{"name" => name, "derived" => _} <- fields,
            is_binary(name),
            name not in Envelope.reserved_keys(),
            do: name

      _ ->
        []
    end
  end

  def derived_fields(_), do: []

  @doc "Whether any schema in the list declares a rule."
  @spec any?([map()]) :: boolean()
  def any?(schemas), do: Enum.any?(schemas, &(for_schema(&1) != []))

  defp fields_of(%{fields: fields}), do: fields
  defp fields_of(%{"fields" => fields}), do: fields
  defp fields_of(_), do: nil

  defp build(field, spec, fields, schema) do
    name = field["name"]
    via = spec["via"]

    %{
      field: name,
      kind: spec["kind"],
      from: spec["from"],
      via: via,
      source: spec["field"] || name,
      prefix: spec["prefix"] || "",
      targets: via && fields |> field_named(via) |> ref_types(),
      audience: Disclosure.audience(field, schema),
      from_field: spec["from"] && field_named(fields, spec["from"]),
      schema: caps(schema)
    }
  end

  # Only what `Disclosure.audience/2` reads of the schema.
  defp caps(schema) do
    %{
      "visibility" => Map.get(schema, :visibility, Map.get(schema, "visibility")),
      "owner_scoped" => Map.get(schema, :owner_scoped, Map.get(schema, "owner_scoped"))
    }
  end

  @doc "The type names a reference field may point at; `[]` when it names none."
  @spec ref_types(map() | nil) :: [String.t()]
  def ref_types(%{} = field) do
    ([field["refType"]] ++ type_names(field["to"]) ++ type_names(field["refTypes"]))
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  def ref_types(_), do: []

  defp type_names(list) when is_list(list),
    do:
      Enum.map(list, fn
        %{"type" => t} -> t
        t -> t
      end)

  defp type_names(t) when is_binary(t), do: [t]
  defp type_names(_), do: []

  defp field_named(fields, name), do: Enum.find(fields, &match?(%{"name" => ^name}, &1))

  @doc """
  Every problem with the `derived` objects in a schema's `fields`, as
  `"<field>: <message>"` strings. `[]` when every rule is well formed.
  """
  @spec validate(term(), map()) :: [String.t()]
  def validate(fields, schema \\ %{})

  def validate(fields, schema) when is_list(fields) do
    top =
      for %{"name" => name, "derived" => spec} <- fields,
          message <- errors(name, spec, fields, schema),
          do: "#{name}: #{message}"

    nested =
      for field <- fields,
          is_map(field),
          child <- List.wrap(field["fields"]) ++ List.wrap(field["of"]),
          path <- nested_derived(child, [field["name"]]),
          do: "#{Enum.join(path, ".")}: derived is read on top-level fields only"

    top ++ nested
  end

  def validate(_fields, _schema), do: []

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

  defp errors(name, spec, _fields, _schema) when not is_map(spec) do
    [reserved_error(name), "derived must be an object"] |> Enum.reject(&is_nil/1)
  end

  defp errors(name, spec, fields, schema) do
    names = for %{"name" => n} <- fields, is_binary(n), do: n
    kind = spec["kind"]

    [
      reserved_error(name),
      unknown_keys(spec),
      kind_error(kind),
      via_error(name, kind, spec["via"], fields),
      from_error(name, kind, spec["from"], names),
      derived_input_error(name, "from", spec["from"], fields),
      derived_input_error(name, "via", spec["via"], fields),
      string_error("field", spec["field"]),
      string_error("prefix", spec["prefix"]),
      if(Map.has_key?(spec, "prefix") and kind != "path", do: "prefix is only read by kind path"),
      disclosure_error(name, "via", spec["via"], fields, schema),
      disclosure_error(name, "from", spec["from"], fields, schema)
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp reserved_error(name) do
    if name in Envelope.reserved_keys(),
      do:
        "#{inspect(name)} is a reserved envelope key; " <>
          "name the derived field something else"
  end

  # A derived field's stored value is whatever a draft sent until the run
  # replaces it, so no rule may read one: `from` and `via` name authored
  # fields only.
  defp derived_input_error(name, key, input, fields) when is_binary(input) and input != name do
    case field_named(fields, input) do
      %{"derived" => _} ->
        "#{key} #{inspect(input)} is itself a derived field; read the field it is derived from"

      _ ->
        nil
    end
  end

  defp derived_input_error(_name, _key, _input, _fields), do: nil

  # `from` and `via` sit on the same row as the derived field. A value read
  # from them may only reach readers who could read them.
  defp disclosure_error(name, key, input, fields, schema) when is_binary(input) do
    with %{} = source <- field_named(fields, input),
         %{} = target <- field_named(fields, name),
         false <-
           Disclosure.allowed?(
             Disclosure.audience(source, schema),
             Disclosure.audience(target, schema),
             true
           ) do
      "#{key} #{inspect(input)} is readable by fewer readers than #{name}; " <>
        "give #{name} the same private, visibility or readable_by"
    else
      _ -> nil
    end
  end

  defp disclosure_error(_name, _key, _input, _fields, _schema), do: nil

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
    # A change of who reads the schema can widen a derived field too.
    if Enum.any?([:fields, :visibility, :owner_scoped], &Ecto.Changeset.changed?(changeset, &1)) do
      schema = %{
        visibility: Ecto.Changeset.get_field(changeset, :visibility),
        owner_scoped: Ecto.Changeset.get_field(changeset, :owner_scoped)
      }

      changeset
      |> Ecto.Changeset.get_field(:fields)
      |> validate(schema)
      |> Enum.reduce(changeset, fn message, acc ->
        Ecto.Changeset.add_error(acc, :fields, "derived " <> message)
      end)
    else
      changeset
    end
  end
end
