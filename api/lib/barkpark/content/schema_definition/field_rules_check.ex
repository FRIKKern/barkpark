defmodule Barkpark.Content.SchemaDefinition.FieldRulesCheck do
  @moduledoc """
  Field rules a schema save refuses because they could never work as written
  (task-3e869c5cf35966c0).

    * **`pattern`** in a field's `validation` (one map or a list of maps). A
      pattern that is not a string, is empty, is longer than
      `SafeRegex.max_length/0` or does not compile is refused. Before this
      check it was stored and then skipped on every write.
    * **`hidden` and `readOnly` conditions.** Each may be `true` or a
      `visibleWhen`-shaped predicate on other values of the document
      (`{"field", "operator", "value" | "valueField", "scope"}`, combined with
      `all`, `any` or `one`). The field is hidden, or read-only, while the
      predicate holds. A predicate is refused when a leaf has no string
      `field`, names an operator `Barkpark.Content.FieldVisibility` does not
      know (an unknown operator always holds, so the field would be hidden or
      locked for good), or uses `"scope": "parent"` on a top-level field of a
      document schema, which has no parent. `visibleWhen` itself keeps its
      older rule that an unknown operator means visible.

  `problems/2` returns one sentence per problem, each starting with the field
  path (`seo.title`, `links[].url`). It walks the places
  `SchemaDefinition.parse/2` reads fields from: the top-level list, any
  field's `fields`, an `of` shape or member list, and a rich text field's
  `blocks.of` and `blocks.inline` types. The changeset runs it only on a
  changed `fields` list, so an unrelated update to a stored row is never
  blocked.
  """

  alias Barkpark.Content.FieldVisibility
  alias Barkpark.Content.Validation.SafeRegex

  @doc """
  One message per refused rule. `nested?` is true for a `kind: "object"`
  schema, whose top-level fields sit inside the object where it is used.
  """
  @spec problems([map()], boolean()) :: [String.t()]
  def problems(fields, nested? \\ false)
  def problems(fields, nested?) when is_list(fields), do: list_problems(fields, [], nested?)
  def problems(_fields, _nested?), do: []

  defp list_problems(fields, prefix, nested?) when is_list(fields) do
    Enum.flat_map(fields, fn
      %{} = field -> field_problems(field, prefix ++ [name_of(field)], nested?)
      _ -> []
    end)
  end

  defp list_problems(_fields, _prefix, _nested?), do: []

  # A named field at `at`, or an unnamed `of` shape whose path is the list's.
  defp field_problems(field, at, nested?) do
    path = Enum.join(at, ".")

    pattern_problems(get(field, "validation"), path) ++
      condition_problems(field, "hidden", path, nested?) ++
      condition_problems(field, "readOnly", path, nested?) ++
      list_problems(get(field, "fields"), at, true) ++
      of_problems(get(field, "of"), at) ++
      block_problems(get(field, "blocks"), at)
  end

  defp of_problems(%{} = shape, at), do: field_problems(shape, item(at), true)
  defp of_problems(members, at) when is_list(members), do: list_problems(members, item(at), true)
  defp of_problems(_of, _at), do: []

  defp block_problems(%{} = blocks, at) do
    types = List.wrap(get(blocks, "of")) ++ List.wrap(get(blocks, "inline"))
    list_problems(Enum.filter(types, &is_map/1), at, true)
  end

  defp block_problems(_blocks, _at), do: []

  defp item(at), do: List.update_at(at, -1, &(&1 <> "[]"))

  # ── pattern ────────────────────────────────────────────────────────────────

  defp pattern_problems(rules, path) when is_list(rules),
    do: Enum.flat_map(rules, &pattern_problems(&1, path))

  defp pattern_problems(%{} = rules, path) do
    pattern_entry =
      case Map.fetch(rules, "pattern") do
        {:ok, _} = hit -> hit
        :error -> Map.fetch(rules, :pattern)
      end

    case pattern_entry do
      {:ok, nil} ->
        []

      {:ok, pattern} ->
        case SafeRegex.problem(pattern) do
          nil -> []
          reason -> [~s("#{path}": validation "pattern" #{reason})]
        end

      :error ->
        []
    end
  end

  defp pattern_problems(_rules, _path), do: []

  # ── hidden / readOnly conditions ───────────────────────────────────────────

  defp condition_problems(field, key, path, nested?) do
    case get(field, key) do
      %{} = pred when map_size(pred) > 0 -> predicate_problems(pred, key, path, nested?)
      _ -> []
    end
  end

  defp predicate_problems(%{} = pred, key, path, nested?) do
    case group_of(pred) do
      {op, []} ->
        [~s("#{path}": #{key} "#{op}" needs at least one condition)]

      {_op, preds} ->
        Enum.flat_map(preds, &predicate_problems(&1, key, path, nested?))

      nil ->
        leaf_problems(pred, key, path, nested?)
    end
  end

  defp predicate_problems(other, key, path, _nested?),
    do: [~s("#{path}": #{key} conditions must be objects, got #{inspect(other)})]

  defp leaf_problems(pred, key, path, nested?) do
    field_problem(pred, key, path) ++
      operator_problem(pred, key, path) ++ scope_problem(pred, key, path, nested?)
  end

  defp field_problem(pred, key, path) do
    case get(pred, "field") do
      ref when is_binary(ref) and ref != "" -> []
      _ -> [~s("#{path}": #{key} condition needs a "field" naming the value it reads)]
    end
  end

  defp operator_problem(pred, key, path) do
    op = get(pred, "operator")

    if is_binary(op) and op in FieldVisibility.operators() do
      []
    else
      known = Enum.join(FieldVisibility.operators(), ", ")
      [~s("#{path}": #{key} "operator" must be one of #{known}; got #{inspect(op)})]
    end
  end

  defp scope_problem(pred, key, path, nested?) do
    case get(pred, "scope") do
      scope when scope in [nil, "document"] ->
        []

      "parent" when nested? ->
        []

      "parent" ->
        [
          ~s("#{path}": #{key} "scope": "parent" needs an enclosing object or array item; ) <>
            ~s(a top-level field reads its siblings with "document" \(the default\))
        ]

      other ->
        [~s("#{path}": #{key} "scope" must be "document" or "parent", got #{inspect(other)})]
    end
  end

  defp group_of(pred) do
    Enum.find_value(~w(all any one), fn op ->
      case get(pred, op) do
        list when is_list(list) -> {op, list}
        _ -> nil
      end
    end)
  end

  defp name_of(field) do
    case get(field, "name") do
      name when is_binary(name) -> name
      _ -> "?"
    end
  end

  # Schemas arrive string-keyed from JSON and atom-keyed from plugin code. The
  # keys are fixed literals, so the atom form never creates a new atom.
  @atoms %{
    "name" => :name,
    "validation" => :validation,
    "hidden" => :hidden,
    "readOnly" => :readOnly,
    "fields" => :fields,
    "of" => :of,
    "blocks" => :blocks,
    "inline" => :inline,
    "field" => :field,
    "operator" => :operator,
    "scope" => :scope,
    "all" => :all,
    "any" => :any,
    "one" => :one
  }

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Map.fetch!(@atoms, key))
    end
  end
end
