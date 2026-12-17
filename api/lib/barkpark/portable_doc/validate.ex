defmodule Barkpark.PortableDoc.Validate do
  @moduledoc """
  Barkpark's answer to "is this a PortableDoc?": the same refusals, codes,
  JSON-pointer paths and order as `@portable-doc/validate`
  (FRIKKern/portable-doc `packages/validate/index.js`, codes in its `CODES.md`).

  `POST /v1/plugins/bulldocs/render` calls it before it renders, and stores
  nothing. Paper writes call it through `Barkpark.PortableDoc.Validate.NewErrors`,
  which counts only the errors a write adds and is report-only until
  `:portable_doc_refuse_new_errors` is on.

  The checks come from core and the document’s declared packs, compiled once by
  `Barkpark.PortableDoc.Validate.Schema`. A schema keyword the walk cannot follow
  fails the build. Three checks are Barkpark's own: `portable_text_block`
  (`portable_text_block?/1`, which `Content.Validation` uses too),
  `duplicate_block_id`, and the rules of a section's `layout.mode: "place"` the
  schema cannot state (`Barkpark.PortableDoc.Validate.PlaceLayout`, after the
  section's schema errors, with the shared codes).

  Two depth limits, each `too_deep` at the first path past it: blocks nest at
  most `max_depth/0` (100) block levels, and any JSON value at most
  `max_value_depth/0` (1000) JSON levels from the doc root
  (`Barkpark.PortableDoc.Validate.ValueDepth`, which also reaches open fields).
  The value-depth errors follow the schema walk's, before `duplicate_block_id`,
  as in the JS.

  A result lists at most `max_errors/0` (1000) errors, the first found
  (`MAX_ERRORS`, stated as `maxErrors` beside `maxValueDepth` in the golden
  pack's `limits/value-too-deep.json`). With more, it is
  `{:error, errors, more: n}`, `n` the errors left out; with 1000 or fewer
  there is no `more`. `all_errors/2` is every error, uncapped, for callers that
  count errors rather than show them.

  The schema describes a finite number of inline levels. For each children
  array the walk reuses the inline rule, so nested references also count toward
  duplicate ids. Legacy string and object children are not inline arrays.
  Every error is reported. Top-level blocks are depth 0; a block reached at
  depth `max_depth/0` gets only `too_deep` and nothing in or under it is
  checked, not even whether it is an object, and its `id` does not count toward
  duplicates. The Portable Text check runs first on every value the walk
  reaches, so a Portable Text block at that depth gets `portable_text_block`
  instead of `too_deep`, exactly as in the JS.
  """

  alias Barkpark.PortableDoc.Validate.Packs
  alias Barkpark.PortableDoc.Validate.PlaceLayout
  alias Barkpark.PortableDoc.Validate.Schema
  alias Barkpark.PortableDoc.Validate.ValueDepth

  @codes ~w(not_a_doc block_not_object portable_text_block missing_required_field
            unknown_block_type wrong_field_type value_not_allowed duplicate_block_id too_deep)a
  @max_depth 100
  @max_value_depth ValueDepth.max()
  @max_errors 1000

  @schema Packs.core()

  @type code ::
          :not_a_doc
          | :block_not_object
          | :portable_text_block
          | :missing_required_field
          | :unknown_block_type
          | :wrong_field_type
          | :value_not_allowed
          | :duplicate_block_id
          | :too_deep
  @type error :: %{code: code(), path: String.t()}

  @spec codes() :: [code()]
  def codes, do: @codes

  @spec max_depth() :: pos_integer()
  def max_depth, do: @max_depth

  @doc "How many JSON levels any value may nest from the doc root (`MAX_VALUE_DEPTH`)."
  @spec max_value_depth() :: pos_integer()
  def max_value_depth, do: ValueDepth.max()

  @doc "How many errors a result lists, the first found (`MAX_ERRORS`)."
  @spec max_errors() :: pos_integer()
  def max_errors, do: @max_errors

  @doc "A Sanity Portable Text block: `_type: \"block\"` with `children`, `markDefs` or `listItem`."
  @spec portable_text_block?(term()) :: boolean()
  def portable_text_block?(%{"_type" => "block"} = value),
    do: Enum.any?(~w(children markDefs listItem), &Map.has_key?(value, &1))

  def portable_text_block?(_value), do: false

  @doc """
  Validates a decoded JSON doc: a blocks array, or an object with a `blocks`
  array. Lists at most `max_errors/0` errors; `more:` counts the rest.
  """
  @spec validate(term(), Schema.t() | nil) ::
          :ok | {:error, [error()]} | {:error, [error()], more: pos_integer()}
  def validate(doc, schema \\ nil) do
    case all_errors(doc, schema) do
      [] ->
        :ok

      errors ->
        case Enum.split(errors, @max_errors) do
          {listed, []} -> {:error, listed}
          {listed, rest} -> {:error, listed, more: length(rest)}
        end
    end
  end

  @doc "Every error of `validate/2`, uncapped and in the same order; `[]` for a valid doc."
  @spec all_errors(term(), Schema.t() | nil) :: [error()]
  def all_errors(doc, schema \\ nil)

  def all_errors(doc, nil), do: all_errors(doc, Packs.for_doc(doc))

  def all_errors(blocks, schema) when is_list(blocks), do: walk(blocks, blocks, "", schema)

  def all_errors(%{"blocks" => blocks} = doc, schema) when is_list(blocks),
    do: walk(doc, blocks, "/blocks", schema)

  def all_errors(doc, _schema) when is_map(doc), do: [%{code: :not_a_doc, path: "/blocks"}]

  def all_errors(_doc, _schema), do: [%{code: :not_a_doc, path: ""}]

  @doc "Check the stored layout against the section schema and placement rules without revalidating nested sections."
  @spec valid_place_layout?(map()) :: boolean()
  def valid_place_layout?(%{"type" => "section", "layout" => %{"mode" => "place"}} = section) do
    fields = Map.take(section, ["type", "layout"])

    passes?(check_node(fields, @schema.root, "", {1, 1}, @schema, {[], []})) and
      PlaceLayout.errors(section, "") == []
  end

  def valid_place_layout?(_section), do: false

  @doc """
  The errors and block ids (`{id, path}`) of the one top-level block at
  `/blocks/<index>` of a `%{"blocks" => ...}` doc, in walk order, without
  `duplicate_block_id`: the one rule that spans blocks (`duplicate_errors/1`).
  Its value-depth errors (the block is 3 JSON levels deep) follow its schema
  errors. `validate/2` on a doc is every block's schema errors in order, then
  the value-depth errors, then `duplicate_errors/1` of every block's ids.
  """
  @spec check_top_block(term(), non_neg_integer(), Schema.t()) ::
          {[error()], [{String.t(), String.t()}]}
  def check_top_block(block, index, schema \\ @schema) do
    path = pointer("/blocks", index)
    {errors, ids} = check(block, schema.root, path, {0, 3}, schema, {[], []})
    errors = Enum.reverse(errors)
    {errors ++ ValueDepth.errors(block, path, 3, stopped(errors)), Enum.reverse(ids)}
  end

  @doc "A `duplicate_block_id` error at every later `{id, path}` of an id seen before."
  @spec duplicate_errors([{String.t(), String.t()}]) :: [error()]
  def duplicate_errors(ids), do: duplicates(ids)

  defp walk(doc, blocks, base, schema) do
    level = if base == "", do: 2, else: 3

    {errors, ids} =
      blocks
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {block, i}, acc ->
        check(block, schema.root, pointer(base, i), {0, level}, schema, acc)
      end)

    errors = Enum.reverse(errors)
    too_deep = ValueDepth.errors(doc, "", 1, stopped(errors))

    errors ++ too_deep ++ duplicates(Enum.reverse(ids))
  end

  # The blocks the schema walk stopped at max_depth: only check_block/5 says
  # too_deep there, and the value-depth walk does not count them again.
  defp stopped(errors),
    do: for(%{code: :too_deep, path: path} <- errors, into: MapSet.new(), do: path)

  defp duplicates(ids) do
    {dups, _first} =
      Enum.reduce(ids, {[], MapSet.new()}, fn {id, path}, {dups, seen} ->
        if MapSet.member?(seen, id),
          do: {[%{code: :duplicate_block_id, path: path} | dups], seen},
          else: {dups, MapSet.put(seen, id)}
      end)

    Enum.reverse(dups)
  end

  # Inline children recurse without entering a block. Stop at the JSON
  # depth limit too, leaving ValueDepth to report the error in walk order.
  defp check(value, _node, _path, {_, level}, _schema, acc)
       when level > @max_value_depth and (is_map(value) or is_list(value)),
       do: acc

  defp check(value, node, path, depth, schema, acc) do
    target = deref(node, schema)

    cond do
      portable_text_block?(value) -> error(acc, :portable_text_block, path)
      target.at == [] -> check_block(value, path, depth, schema, acc)
      true -> check_node(value, target, path, depth, schema, acc)
    end
  end

  defp check_block(_value, path, {@max_depth, _}, _schema, acc), do: error(acc, :too_deep, path)

  defp check_block(value, path, _depth, _schema, acc) when not is_map(value),
    do: error(acc, :block_not_object, path)

  defp check_block(value, path, {depth, level}, schema, {errors, ids}) do
    ids =
      case value do
        %{"id" => id} when is_binary(id) and id != "" -> [{id, pointer(path, "id")} | ids]
        _ -> ids
      end

    {errors, ids} =
      check_node(value, schema.root, path, {depth + 1, level}, schema, {errors, ids})

    {Enum.reverse(PlaceLayout.errors(value, path), errors), ids}
  end

  defp check_node(value, node, path, depth, schema, acc) do
    if node.type && not accepts?(node, value, schema) do
      error(acc, :wrong_field_type, path)
    else
      acc
      |> check_values(value, node, path, schema)
      |> check_fields(value, node, path, depth, schema)
      |> check_items(value, node, path, depth, schema)
      |> check_all_of(value, node, path, depth, schema)
      |> check_if_then(value, node, path, depth, schema)
      |> check_any_of(value, node, path, depth, schema)
      |> check_not(value, node, path, depth, schema)
    end
  end

  defp check_values(acc, value, node, path, schema) do
    acc
    |> error_if(match?({:ok, c} when c != value, node.const), :value_not_allowed, path)
    |> error_if(
      node.binding_path and is_binary(value) and
        not Regex.match?(Barkpark.PortableDoc.Spec.Fields.binding_path(), value),
      :value_not_allowed,
      path
    )
    |> error_if(
      node.enum != nil and not Enum.any?(node.enum, &(&1 == value)),
      if(node.at == schema.type_at, do: :unknown_block_type, else: :value_not_allowed),
      path
    )
    |> error_if(
      is_number(value) and node.minimum != nil and value < node.minimum,
      :value_not_allowed,
      path
    )
    |> error_if(
      is_number(value) and node.maximum != nil and value > node.maximum,
      :value_not_allowed,
      path
    )
  end

  defp check_fields(acc, value, node, path, {depth, level}, schema) when is_map(value) do
    acc =
      Enum.reduce(node.required, acc, fn key, acc ->
        error_if(acc, not Map.has_key?(value, key), :missing_required_field, pointer(path, key))
      end)

    Enum.reduce(node.properties, acc, fn {key, child}, acc ->
      case value do
        %{^key => field} ->
          check(field, child, pointer(path, key), {depth, level + 1}, schema, acc)

        _ ->
          acc
      end
    end)
  end

  defp check_fields(acc, _value, _node, _path, _depth, _schema), do: acc

  defp check_items(acc, value, %{items: items} = node, path, {depth, level}, schema)
       when is_list(value) and items != nil do
    # Reuse the top-level inline rule so each nested field-ref goes through
    # check_block exactly once, even beyond the published schema's last level.
    items =
      case node.at do
        ["definitions", "inline", "allOf", _, "properties", "children"] ->
          Map.fetch!(schema.refs, ~w(definitions inline))

        _ ->
          items
      end

    value
    |> Enum.with_index()
    |> Enum.reduce(acc, fn {item, i}, acc ->
      check(item, items, pointer(path, i), {depth, level + 1}, schema, acc)
    end)
  end

  defp check_items(acc, _value, _node, _path, _depth, _schema), do: acc

  defp check_all_of(acc, value, %{at: []}, path, depth, %{type_dispatch: dispatch} = schema)
       when is_map(dispatch) do
    branches = if is_map(value), do: Map.get(dispatch, Map.get(value, "type"), []), else: []
    Enum.reduce(branches, acc, &check(value, &1, path, depth, schema, &2))
  end

  defp check_all_of(acc, value, node, path, depth, schema),
    do: Enum.reduce(node.all_of, acc, &check(value, &1, path, depth, schema, &2))

  defp check_if_then(acc, value, %{if: if_node, then: then}, path, depth, schema)
       when if_node != nil and then != nil do
    if passes?(trial(value, if_node, path, depth, schema)),
      do: check(value, then, path, depth, schema, acc),
      else: acc
  end

  defp check_if_then(acc, _value, _node, _path, _depth, _schema), do: acc

  defp check_any_of(acc, _value, %{any_of: nil}, _path, _depth, _schema), do: acc

  defp check_any_of(acc, value, %{any_of: branches}, path, depth, schema) do
    trials = Enum.map(branches, &{&1, trial(value, &1, path, depth, schema)})

    case Enum.find(trials, fn {_branch, result} -> passes?(result) end) ||
           Enum.find(trials, fn {branch, _result} -> accepts?(branch, value, schema) end) do
      {_branch, result} -> merge(acc, result)
      nil -> error(acc, :wrong_field_type, path)
    end
  end

  defp check_not(acc, _value, %{not: nil}, _path, _depth, _schema), do: acc

  defp check_not(acc, value, %{not: not_node}, path, depth, schema) do
    forbidden = passes?(trial(value, not_node, path, depth, schema))
    error_if(acc, forbidden, :value_not_allowed, path)
  end

  defp accepts?(node, value, schema) do
    target = deref(node, schema)

    cond do
      target.type -> Enum.any?(target.type, &type?(&1, value))
      match?({:ok, _}, target.const) -> js_typeof(elem(target.const, 1)) == js_typeof(value)
      target.enum -> Enum.any?(target.enum, &(js_typeof(&1) == js_typeof(value)))
      true -> true
    end
  end

  defp type?("object", value), do: is_map(value)
  defp type?("array", value), do: is_list(value)
  defp type?("string", value), do: is_binary(value)
  defp type?("boolean", value), do: is_boolean(value)
  defp type?("number", value), do: is_number(value)

  defp type?("integer", value),
    do: is_integer(value) or (is_float(value) and value == trunc(value))

  defp type?("null", value), do: is_nil(value)

  defp js_typeof(value) when is_binary(value), do: :string
  defp js_typeof(value) when is_number(value), do: :number
  defp js_typeof(value) when is_boolean(value), do: :boolean
  defp js_typeof(_value), do: :object

  defp deref(%{ref: nil} = node, _schema), do: node
  defp deref(%{ref: at}, schema), do: deref(Map.fetch!(schema.refs, at), schema)

  defp trial(value, node, path, depth, schema),
    do: check(value, node, path, depth, schema, {[], []})

  defp passes?({errors, _ids}), do: errors == []

  defp merge({errors, ids}, {more_errors, more_ids}), do: {more_errors ++ errors, more_ids ++ ids}

  defp error_if(acc, true, code, path), do: error(acc, code, path)
  defp error_if(acc, false, _code, _path), do: acc

  defp error({errors, ids}, code, path), do: {[%{code: code, path: path} | errors], ids}

  defp pointer(path, key) when is_integer(key), do: pointer(path, Integer.to_string(key))

  defp pointer(path, key),
    do: path <> "/" <> (key |> String.replace("~", "~0") |> String.replace("/", "~1"))
end
