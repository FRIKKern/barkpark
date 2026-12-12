defmodule Barkpark.Content.SchemaUnknownKeys do
  @moduledoc """
  The keys a schema apply carries that Barkpark never reads (task-415c5c02fad8a3c7).

  `POST /v1/schemas/:dataset` accepted a misspelled key without a word: a field
  key `requred: true` was stored and never read, a rule key
  `validation: {requird: true}` never ran, a schema key `singelton: true` was
  dropped by cast. `unknown/1` names each such key by its JSON-pointer path so
  the controller can answer the write with an advisory per key.

  ADVISORY ONLY. Whether an unknown key should refuse the write is an open
  owner decision ("schema typo strictness"); nothing here refuses anything.

  The vocabularies are the keys the schema changeset casts, the keys
  docs/contracts/schema-reference.md lists, and the keys shipped plugin
  schemas declare (`schema_unknown_keys_test.exs` walks every plugin's
  `register_schemas/1` and fails if one would be flagged).
  """

  # The SDK echo spells these camelCase; the changeset casts snake_case only.
  # `fold_camel_echo/1` moves each onto its snake_case key before the write, so
  # a pulled schema posted back keeps its list preview and initial values
  # (task-9374808559bc1bd4).
  @camel_echo %{
    "deskGroups" => "desk_groups",
    "listPreview" => "list_preview",
    "initialValues" => "initial_values",
    "crossValidations" => "cross_validations",
    "ownerScoped" => "owner_scoped"
  }

  # The changeset's cast list, plus `validations` (read by parse/2, not stored
  # — still flagged below as dropped) and the echo keys a pulled schema carries
  # back (`id`, `schemaHash` and the camelCase aliases above), so a pull → apply
  # round trip stays quiet.
  @schema_keys ~w(name title icon visibility owner_scoped singleton kind fields dataset
                  cors_origins actions groups fieldsets desk_groups desk list_preview initial_values
                  cross_validations layout prefill reader_writes readerWrites fixed_documents fixedDocuments live_edit liveEdit deprecated
                  workspace_id project_id dataset_id
                  id schemaHash) ++ Map.keys(@camel_echo)

  @doc """
  Moves each camelCase echo key (`listPreview`, `initialValues`, `deskGroups`,
  `crossValidations`, `ownerScoped`) in a schema apply body onto its
  snake_case key, the spelling the changeset casts. The camelCase key is
  removed either way.
  """
  @spec fold_camel_echo(map()) :: map()
  def fold_camel_echo(attrs) when is_map(attrs) do
    Enum.reduce(@camel_echo, attrs, fn {camel, snake}, acc ->
      case Map.fetch(acc, camel) do
        # Both spellings present: the snake_case value wins, the echo is dropped.
        {:ok, value} -> acc |> Map.delete(camel) |> Map.put_new(snake, value)
        :error -> acc
      end
    end)
  end

  # `namedType` is stamped by Schema.inline_field/3 when a field of a named
  # object type is inlined, served by GET /v1/schemas, and read by Forms and
  # the Studio field handlers, so a pulled schema posted back stays quiet
  # (task-c85d90756c6b6e97). `icon` rides along with it (task-835fe5219585ca80).
  @field_keys ~w(name type title description validation visibleWhen hidden readOnly group surface
                 namedType icon
                 encrypted private visibility readable_by options onix fields of
                 rows layout source refType to refTypes refTypeTolerant hotspot alt valueShape
                 editor blocks ordered codelistId version issue_version languages format
                 fallbackChain groups fieldset fieldsets default required? search)

  @rule_keys ~w(required min max pattern invert options unique message level
                positive negative greaterThan lessThan precision length uppercase lowercase)

  @type advisory :: %{path: String.t(), key: String.t(), message: String.t()}

  @doc """
  Every key in `attrs` (a schema apply body, path params already dropped) that
  Barkpark does not read, in document order. `[]` when there is none.
  """
  @spec unknown(map()) :: [advisory()]
  def unknown(attrs) when is_map(attrs) do
    top =
      for {k, _} <- attrs, k = to_string(k), k not in @schema_keys do
        advise("/" <> k, k, top_message(k))
      end

    top ++ fields(Map.get(attrs, "fields") || Map.get(attrs, :fields), "/fields")
  end

  def unknown(_), do: []

  defp top_message("validations"),
    do: "top-level `validations` is not stored; use `cross_validations`"

  defp top_message(k),
    do: "schema key `#{k}` is not a schema key Barkpark reads; it was dropped"

  defp fields(list, path) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn {f, i} -> field(f, "#{path}/#{i}") end)
  end

  defp fields(_, _), do: []

  defp field(f, path) when is_map(f) do
    f = Map.new(f, fn {k, v} -> {to_string(k), v} end)

    own =
      for {k, _} <- f, k not in @field_keys do
        advise("#{path}/#{k}", k, "field key `#{k}` is not a key Barkpark reads; it is ignored")
      end

    own ++
      rules(f["validation"], path <> "/validation", f) ++
      fields(f["fields"], path <> "/fields") ++
      of(f["of"], path <> "/of") ++
      blocks(f["blocks"], path <> "/blocks")
  end

  defp field(_, _), do: []

  # `of` is one field shape (arrayOf) or a list of member types / v1 entries;
  # a bare string entry (`of: ["string"]`) has no keys to check.
  defp of(m, path) when is_map(m), do: field(m, path)
  defp of(list, path) when is_list(list), do: fields(list, path)
  defp of(_, _), do: []

  # `blocks.of` object blocks and `blocks.inline` inline object types are both
  # `{name, fields}` entries; a bare string entry has no keys to check.
  defp blocks(%{} = b, path),
    do:
      fields(b["of"] || b[:of], path <> "/of") ++
        fields(b["inline"] || b[:inline], path <> "/inline")

  defp blocks(_, _), do: []

  defp rules(m, path, field) when is_map(m), do: rule_map(m, path, field)

  defp rules(list, path, field) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {m, i} when is_map(m) -> rule_map(m, "#{path}/#{i}", field)
      _ -> []
    end)
  end

  defp rules(_, _, _), do: []

  defp rule_map(m, path, field) do
    for {k, _} <- m, k = to_string(k), not known_rule?(k, field) do
      advise("#{path}/#{k}", k, "Barkpark ignores validation rule `#{k}` on this field")
    end
  end

  defp known_rule?("uniqueBy", field), do: field["type"] == "arrayOf"

  # Validation runs jsonSchema on composites, leaves, and each localized string.
  defp known_rule?("jsonSchema", %{"type" => type}) when type in ~w(arrayOf codelist), do: false

  defp known_rule?("jsonSchema", %{"type" => type, "fields" => [_ | _]})
       when type in ~w(file image),
       do: false

  defp known_rule?("jsonSchema", %{"type" => "image", "options" => %{"hotspot" => true}}),
    do: false

  defp known_rule?("jsonSchema", %{"type" => type}), do: is_binary(type)
  defp known_rule?(key, _field), do: key in @rule_keys

  defp advise(path, key, message), do: %{path: path, key: key, message: "#{path}: #{message}"}
end
