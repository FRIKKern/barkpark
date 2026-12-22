defmodule BarkparkWeb.Studio.StudioLive.Path do
  @moduledoc """
  Path-based navigation for nested `arrayOf` inside composites, extracted from
  `BarkparkWeb.Studio.StudioLive`. Pure string→key-list parsing
  (`parse_path/1`), schema descent (`field_at/2`), and the hand-rolled
  get/put on the editor form (`list_value_at/2`, `put_value_at/3`,
  `empty_for_of/1`). No socket — the schema-side entry point takes the
  `editor_schema` fields list directly.

  The ArrayField component emits `phx-value-path` on every reorder button.
  The string has the shape `doc[a][b].c[d]` — top-level uses bracket form
  (from `Studio.Plugins.Adapter.render/2`: `"doc[<name>]"`), composite descents use dot
  form (from composite_field.ex `child_path`: `"<parent>.<child>"`),
  and array rows append `[<idx>]`. We strip the `doc[` envelope, then
  tokenize on `]` / `.` / `[` to recover the key list.

  Numeric segments (array row indices) are PRESERVED as Elixir integers
  so the data-access helpers (`do_get_in`, `put_value_at`) can descend
  into lists via `Enum.at` / `List.replace_at`. The schema-descent helper
  (`descend_field`) skips integer segments because the schema has no
  per-row variation — an integer in the path tells us "we're inside an
  arrayOf row," not which schema field to resolve to.

  Without the integer being preserved, walking
  `productSupplies[0].market.territory.countries` would replace the
  `productSupplies` list with a `%{"market" => …}` map — catastrophic
  data corruption. See barkpark-i2d4.
  """

  @doc """
  Undo what `Plug.Conn.Query.decode/1` does to an input name that has a dotted
  segment AND ends in a bracket, such as `doc[sections][3].resources[0]` (a
  reference row inside an array row). Plug reads it as the key
  `"3].resources[0"` under `doc` → `sections`. Left there, that map took the
  place of the whole list: the save never seeded the field from the buffer and
  stored `sections` as a map (task-e24e33a2a1a4fe10). Each such key goes back
  to its flat name (`"doc[sections][3].resources[0]"`), the shape every other
  dotted name already arrives in. LiveView's `_unused_` bookkeeping names are
  dropped. A post without such keys comes back unchanged.
  """
  def unmangle_params(params, names \\ [])

  def unmangle_params(%{} = params, names) do
    Enum.reduce(params, params, fn
      {root, %{} = tree}, acc when root in ["doc"] ->
        {clean, flat} = split_mangled(tree, root, names)

        if flat == %{} do
          acc
        else
          acc = if clean == %{}, do: Map.delete(acc, root), else: Map.put(acc, root, clean)
          Map.merge(acc, flat)
        end

      _, acc ->
        acc
    end)
  end

  def unmangle_params(other, _names), do: other

  @doc """
  `params` with `_target`, the input a change came from, named whole when it is
  a row of a list inside an object or a row: `doc[box].tags[0]`. LiveView reads
  that name as Plug does (`unmangle_params/2`) and hands on `["doc",
  "box].tags[0"]`, which no reader knew. So a row emptied there was taken for
  one nobody had touched, and its old value stayed.
  Any other target is as it was.
  """
  def whole_target(%{"_target" => ["doc", _ | _] = target} = params) do
    if Enum.any?(target, &(is_binary(&1) and String.contains?(&1, "]"))),
      do: Map.put(params, "_target", ["doc[" <> Enum.join(tl(target), "][") <> "]"]),
      else: params
  end

  def whole_target(params), do: params

  @doc """
  The top-level field a key under `doc` in `_target` names, given the
  schema's top-level field `names`. A checkbox list in an object or a row
  posts its whole path dotted in one bracket (`obj.tags`), so its field is
  the first part. A key that is a top-level field's own name is that field:
  a schema may name a field `x.y`.
  """
  def target_field(key, names) when is_binary(key) do
    if key in names or not String.contains?(key, "."),
      do: key,
      else: key |> String.split(".", parts: 2) |> hd()
  end

  @doc "A schema's top-level field names, for `unmangle_params/2` and `target_field/2`."
  def field_names(%{fields: fields}) when is_list(fields), do: names_of(fields)
  def field_names(%{"fields" => fields}) when is_list(fields), do: names_of(fields)
  def field_names(_schema), do: []

  defp names_of(fields), do: for(%{"name" => name} when is_binary(name) <- fields, do: name)

  defp split_mangled(map, prefix, names) do
    Enum.reduce(map, {%{}, %{}}, fn {k, v}, {clean, flat} ->
      name = prefix <> "[" <> to_string(k) <> "]"

      cond do
        dotted_list?(prefix, k, v) and k not in names ->
          {clean, Map.put(flat, dotted_name(k), Enum.reject(v, &(&1 == "")))}

        is_binary(k) and String.contains?(k, ["]", "[", "."]) ->
          {clean, Map.merge(flat, flatten_value(name, v))}

        is_map(v) and map_size(v) > 0 ->
          {inner, inner_flat} = split_mangled(v, name, [])
          clean = if inner == %{}, do: clean, else: Map.put(clean, k, inner)
          {clean, Map.merge(flat, inner_flat)}

        true ->
          {Map.put(clean, k, v), flat}
      end
    end)
  end

  # A checkbox list inside an object or an array row posts its whole path
  # dotted in one bracket (`doc[obj.tags][]`, `ArrayField`), so Plug gives
  # back a list under `"obj.tags"`. It goes back to the name the fold reads,
  # `doc[obj].tags`, without the empty value that keeps the key in a post
  # with nothing ticked. A key that is a top-level field's own name (`x.y`)
  # is that field's list, and stays as Plug gave it.
  defp dotted_list?("doc", k, v) when is_binary(k) and is_list(v),
    do: String.contains?(k, ".") and not String.contains?(k, ["[", "]"])

  defp dotted_list?(_prefix, _k, _v), do: false

  defp dotted_name(k) do
    [root | rest] = String.split(k, ".")
    "doc[" <> root <> "]." <> Enum.join(rest, ".")
  end

  defp flatten_value(name, %{} = v) when map_size(v) > 0 do
    Enum.reduce(v, %{}, fn {k, inner}, acc ->
      Map.merge(acc, flatten_value(name <> "[" <> to_string(k) <> "]", inner))
    end)
  end

  defp flatten_value(name, v) do
    if String.contains?(name, "_unused_"), do: %{}, else: %{name => v}
  end

  @doc false
  def parse_path("doc[" <> rest), do: parse_brackets(rest, [])
  def parse_path(""), do: []

  def parse_path(other) when is_binary(other) do
    # Accept paths from nested array_field / composite_field components
    # that don't carry the doc[ envelope. Routes through parse_dots so
    # brackets and dots both work, e.g.
    # `productSupplies[0].market.territory.countries`.
    parse_dots(other, [])
  end

  def parse_path(_), do: []

  defp parse_brackets("", acc), do: Enum.reverse(convert_indices(acc))

  defp parse_brackets(rest, acc) do
    case String.split(rest, "]", parts: 2) do
      [key, "[" <> more] -> parse_brackets(more, [key | acc])
      [key, "." <> more] -> parse_dots(more, [key | acc])
      [key, ""] -> Enum.reverse(convert_indices([key | acc]))
      _ -> Enum.reverse(convert_indices(acc))
    end
  end

  defp parse_dots(rest, acc) do
    case String.split(rest, ~r/[\.\[]/, parts: 2, include_captures: true) do
      [key, ".", more] -> parse_dots(more, [key | acc])
      [key, "[", more] -> parse_brackets(more, [key | acc])
      [key] when key != "" -> Enum.reverse(convert_indices([key | acc]))
      _ -> Enum.reverse(convert_indices(acc))
    end
  end

  # Drop empty segments (from malformed input like `doc[]`) and convert
  # numeric strings to Elixir integers in place. Integers stay in the path
  # so `put_value_at` / `do_get_in` can descend into list rows; named-field
  # resolution (`descend_field`) skips them.
  defp convert_indices(acc) do
    acc
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn s ->
      if is_binary(s) do
        case Integer.parse(s) do
          {n, ""} -> n
          _ -> s
        end
      else
        s
      end
    end)
  end

  # Walk a schema `fields` list by string-keyed name to find the field at the
  # deepest path position. `descend_field` traverses composite → fields and
  # arrayOf → of transparently so the caller's path doesn't need to mention
  # the `of` envelope. Integer segments (array row indices) are consumed
  # transparently — they carry no schema meaning.
  @doc false
  def field_at(fields, [head | rest]) when is_integer(head) do
    # Defensive: a path starting with an integer is nonsensical at the
    # schema root, but if it ever happens we just skip it and continue.
    field_at(fields, rest)
  end

  def field_at(fields, [head | rest]) when is_list(fields) do
    case Enum.find(fields, fn f -> Map.get(f, "name") == head end) do
      nil -> nil
      f -> descend_field(f, rest)
    end
  end

  def field_at(_, []), do: nil
  def field_at(_, _), do: nil

  @doc """
  `field_at/2` that also reads the form value along the path, so it can step
  into an `arrayOf` whose `of` is a list of named members (Sanity's
  page-builder array): the row index picks the row, and the row's `_type`
  picks the member (task-e24e33a2a1a4fe10). Without a typed array on the path
  it answers what `field_at/2` answers.
  """
  def field_at(fields, path, form) when is_list(fields) and is_list(path) do
    case path do
      [head | rest] when is_binary(head) ->
        case Enum.find(fields, fn f -> Map.get(f, "name") == head end) do
          nil -> nil
          f -> descend_valued(f, rest, map_get(form, head))
        end

      [head | rest] when is_integer(head) ->
        field_at(fields, rest, form)

      _ ->
        nil
    end
  end

  def field_at(_, _, _), do: nil

  defp descend_valued(field, [], _value), do: field

  defp descend_valued(%{"type" => "arrayOf", "of" => members}, [idx | rest], value)
       when is_list(members) and is_integer(idx) do
    row = if is_list(value), do: Enum.at(value, idx)

    case Barkpark.Content.Forms.member_for(members, row_type(row)) do
      nil -> nil
      member -> descend_valued(member, rest, row)
    end
  end

  defp descend_valued(%{"type" => "arrayOf", "of" => of}, [idx | rest], value)
       when is_map(of) and is_integer(idx) do
    row = if is_list(value), do: Enum.at(value, idx)
    descend_valued(of, rest, row)
  end

  defp descend_valued(field, [idx | rest], value) when is_integer(idx),
    do: descend_valued(field, rest, value)

  defp descend_valued(%{"type" => "composite", "fields" => subs}, [head | rest], value)
       when is_list(subs) do
    case Enum.find(subs, fn s -> Map.get(s, "name") == head end) do
      nil -> nil
      s -> descend_valued(s, rest, map_get(value, head))
    end
  end

  defp descend_valued(%{"type" => "arrayOf", "of" => of}, path, value) when is_map(of),
    do: descend_valued(of, path, value)

  defp descend_valued(_, _, _), do: nil

  defp map_get(%{} = m, k), do: Map.get(m, k)
  defp map_get(_, _), do: nil

  defp row_type(%{"_type" => t}) when is_binary(t), do: t
  defp row_type(_), do: nil

  defp descend_field(field, []), do: field

  defp descend_field(field, [head | rest]) when is_integer(head) do
    # An integer index = "we're inside an arrayOf row." Drop it; the
    # schema-side descent stays on the named-field axis. The arrayOf
    # clause below will collapse `arrayOf → of` automatically if the
    # next segment is named.
    descend_field(field, rest)
  end

  defp descend_field(%{"type" => "composite", "fields" => subs}, [head | rest])
       when is_list(subs) do
    case Enum.find(subs, fn s -> Map.get(s, "name") == head end) do
      nil -> nil
      s -> descend_field(s, rest)
    end
  end

  defp descend_field(%{"type" => "arrayOf", "of" => of}, path), do: descend_field(of, path)
  defp descend_field(_, _), do: nil

  # Read the list value at the path from editor_form.
  @doc false
  def list_value_at(form, path) when is_list(path) do
    case do_get_in(form, path) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  # Hand-rolled get_in that tolerates nil/non-map intermediates and walks
  # both maps (string-keyed) and lists (integer-indexed).
  defp do_get_in(value, []), do: value

  defp do_get_in(list, [idx | rest]) when is_list(list) and is_integer(idx) do
    case Enum.at(list, idx) do
      nil -> nil
      v -> do_get_in(v, rest)
    end
  end

  defp do_get_in(map, [key | rest]) when is_map(map),
    do: do_get_in(Map.get(map, key), rest)

  defp do_get_in(_, _), do: nil

  # Write the list value at the path in editor_form. Initializes missing
  # intermediate maps along the way so adding a row to a yet-unset nested
  # arrayOf works on first click. Integer segments descend into lists via
  # List.replace_at — out-of-bounds indices return the list unchanged
  # rather than corrupting the structure.
  #
  # A named step into a value that is not a map (a string row another save
  # put where an object row was) leaves it as it is: the write falls through
  # to the no-op below instead of raising `BadMapError` and taking the post's
  # other fields down with it (task-594d92cb0de811d8).
  @doc false
  def put_value_at(form, [], _value), do: form
  def put_value_at(nil, [key], value) when is_binary(key), do: %{key => value}

  def put_value_at(%{} = form, [key], value) when is_binary(key),
    do: Map.put(form, key, value)

  def put_value_at(list, [idx], value) when is_list(list) and is_integer(idx) do
    if idx >= 0 and idx < length(list) do
      List.replace_at(list, idx, value)
    else
      list
    end
  end

  def put_value_at(list, [idx | rest], value) when is_list(list) and is_integer(idx) do
    case Enum.at(list, idx) do
      nil ->
        # Out-of-bounds — leave the list alone. Better silent no-op than
        # auto-extending with placeholders the schema didn't ask for.
        list

      existing ->
        List.replace_at(list, idx, put_value_at(existing, rest, value))
    end
  end

  def put_value_at(form, [head | rest], value)
      when is_binary(head) and (is_map(form) or is_nil(form)) do
    inner =
      case form do
        %{} -> Map.get(form, head)
        _ -> nil
      end

    cond do
      # If the existing value at `head` is a list and the next path step
      # is a string key (not an integer index), the caller's path is
      # malformed for the data shape. Silently leave the list alone
      # rather than replacing it with a map (the pre-fix data-loss bug).
      is_list(inner) and rest != [] and is_binary(hd(rest)) ->
        form || %{}

      true ->
        base =
          case inner do
            %{} -> inner
            list when is_list(list) -> list
            _ -> %{}
          end

        Map.put(form || %{}, head, put_value_at(base, rest, value))
    end
  end

  # Anything else (an integer head into a non-list form, a named head into a
  # string) → no-op.
  def put_value_at(form, _, _), do: form

  # Empty-element factory — picks a sensible default for a freshly-added row
  # based on the arrayOf element's declared type. composite → empty map;
  # arrayOf → empty list; localizedText → empty map; string and text → "" (as
  # the TanStack Studio stores it); everything else → nil.
  @doc false
  # A new composite row is seeded with each subfield's declared `default`
  # (Sanity's `initialValue` on an array member — Gyldendal parity E1.5), so a
  # freshly added feature card already reads linkType=document / variant=auto
  # instead of every select sitting on "— Select —". The member's own
  # `initialValue` map goes over them (task-4a676e4c83835f8f); `"$today"` in
  # either is resolved by the caller, in its workspace (`Fields.add_row/5`).
  def empty_for_of(%{"of" => %{"type" => "composite"} = of}) do
    (of["fields"] || [])
    |> Enum.reduce(%{}, fn sub, acc ->
      Map.put(acc, sub["name"], Map.get(sub, "default", empty_for_type(sub["type"])))
    end)
    |> Map.merge(if is_map(of["initialValue"]), do: of["initialValue"], else: %{})
  end

  def empty_for_of(%{"of" => %{"type" => "arrayOf"}}), do: []
  def empty_for_of(%{"of" => %{"type" => "codelist"}}), do: nil
  def empty_for_of(%{"of" => %{"type" => "localizedText"}}), do: %{}
  def empty_for_of(%{"of" => %{"type" => t}}) when t in ["string", "text"], do: ""
  def empty_for_of(%{"of" => %{"type" => _}}), do: nil
  def empty_for_of(_), do: nil

  # A new item of a several-member array: Sanity's shape, `_type` naming the
  # member and a fresh `_key`, plus its start (`Forms.member_start/1`).
  def empty_for_of(%{"of" => members}, member_name)
      when is_list(members) and is_binary(member_name) do
    case Barkpark.Content.Forms.member_for(members, member_name) do
      nil ->
        nil

      member ->
        member
        |> Barkpark.Content.Forms.member_start()
        |> Map.put("_type", member_name)
        |> Map.put("_key", new_key())
    end
  end

  def empty_for_of(field, _member), do: empty_for_of(field)

  # Sanity's array item key: 12 lowercase hex characters.
  @doc false
  def new_key, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)

  @doc "See `Barkpark.Content.Forms.declared_defaults/1`."
  defdelegate seed_defaults(fields), to: Barkpark.Content.Forms, as: :declared_defaults

  defp empty_for_type("composite"), do: %{}
  defp empty_for_type("arrayOf"), do: []
  defp empty_for_type("localizedText"), do: %{}
  # strings, codelists, booleans, datetimes, etc. — all start as nil so the
  # validator surfaces "required" errors instead of fake-empty values.
  defp empty_for_type(_), do: nil
end
