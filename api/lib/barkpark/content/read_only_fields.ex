defmodule Barkpark.Content.ReadOnlyFields do
  @moduledoc """
  Enforces a schema field's `"readOnly" => true` on the client write doors
  (owner ruling #35, item 5).

  `readOnly` used to be advice for Studio only. A write token could patch a
  ticket's `key_id` to another submitter key through `POST /v1/data/mutate` and
  hand that key holder the whole thread, or rewrite a form submission's `site`
  or `source`.

  WHO IS REFUSED. The API checks writes with `source: :api` (the default)
  and a non-admin `Barkpark.Content.CallerContext`. Admin callers keep the
  write. Replication (`source: :sync`) mirrors upstream rows verbatim.
  Server writes can omit the caller context. Both HTTP doors set one
  (`BarkparkWeb.ScopeHelpers.scope_opts/1`). Classic Studio and Desk request
  the recursive check with `:desk_field_locks` unless the caller is a
  workspace admin (`BarkparkWeb.Studio.Caps.admin?/1`).

  WHAT IS A CHANGE. Each readOnly field is compared, by value, between the row
  the write starts from and the content it will store. A field sent at its
  stored value is not a change, so re-saving a whole document passes. Removing
  a stored value (`unset`, a `createOrReplace` without it) is a change. On a
  create the base is the published row when one exists, otherwise empty, so a
  client that supplies a readOnly value on a new document is refused.

  A CONDITION. `readOnly` may also be a `visibleWhen`-shaped predicate
  (`%{"field" => "stage", "operator" => "eq", "value" => "done"}`, evaluated by
  `Barkpark.Content.FieldVisibility`): the field is read-only while the predicate
  holds on the row the write starts from (task-00eac0b023b11517). So the write
  that moves `stage` to `done` may still set the field, and later writes may not.
  The field is locked when the condition holds on the content alone (as
  before) or on the row as a client reads it: its content with the
  envelope keys over it (`_id`, `_type`, `_createdAt`, `_updatedAt`, …,
  `Barkpark.Content.Envelope.system_keys/1`). So `{"field": "_createdAt",
  "operator": "non_empty"}` locks a field once the document is saved, as the
  Studio shows it, and the create that first sets it is let through.

  WHAT IT DOES NOT COVER. Plugin code that writes through `Content` directly
  (the ticket thread, form ingestion) never reaches these doors, so the server
  keeps setting the fields it owns. API checks cover top-level fields. Studio
  checks also walk stored objects, array members, rich text blocks and inline objects.
  """

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.Envelope
  alias Barkpark.Content.FieldVisibility
  alias Barkpark.Content.Forms
  alias Barkpark.Content.RichTextFormat
  alias Barkpark.Content.Today
  alias Barkpark.PortableDoc.{BodyWalk, FieldVocabulary}

  @doc """
  `:ok`, or `{:error, {:read_only_fields, names}}` naming every readOnly field
  whose value `merged` changes from `base`.

  `base` is the stored row (a `%Document{}`), its content map, or a zero-arity
  function returning either, so a create only reads the published row when the
  check actually applies. Changes are compared on the content; a condition
  reads a row's envelope keys too.
  """
  @spec check(String.t() | nil, map() | (-> map()), map(), String.t(), keyword()) ::
          :ok | {:error, {:read_only_fields, [String.t()]}}
  def check(type, base, merged, dataset, opts) do
    with true <- enforced?(opts),
         [_ | _] = rules <- read_only_rules(type, dataset, opts) do
      base = if is_function(base, 0), do: base.(), else: base
      {base, row} = as_read(base)
      merged = if is_map(merged), do: merged, else: %{}

      check_changes(rules, base, row, merged)
    else
      _ -> :ok
    end
  end

  @doc "Check a Studio write against the stored record before it reaches the writer."
  #
  # An array member the write adds is compared with what a new member starts
  # with (`Forms.member_start/1`: defaults and the member's `initialValue`), its
  # `"$today"` resolved in the write's workspace zone, else the schema's
  # (task-4a676e4c83835f8f). So a locked field the Studio's "Add item" filled
  # saves, and any other value in it is still a change.
  def check_desk(type, previous, attrs, dataset, opts) do
    with true <- opts[:desk_field_locks],
         {:ok, %{fields: [_ | _] = fields} = schema} <- resolve_schema(type, dataset, opts) do
      previous = previous || published_base(type, attrs["doc_id"], dataset, opts)
      {base, row} = as_read(previous)
      base = with_title(base, Map.get(previous, :title, base["title"]))

      merged =
        with_title(Map.get(attrs, "content", base) || %{}, Map.get(attrs, "title", base["title"]))

      clock = Today.later([opts[:workspace_id], Map.get(schema, :workspace_id)], opts)

      fields
      |> desk_changes(base, merged, {base, Map.merge(row, base), clock}, [])
      |> Enum.uniq()
      |> result()
    else
      _ -> :ok
    end
  end

  defp check_changes(rules, base, row, merged) do
    names = for {name, rule} <- rules, locked?(rule, base) or locked?(rule, row), do: name

    names |> Enum.filter(&(Map.get(base, &1) != Map.get(merged, &1))) |> result()
  end

  defp result([]), do: :ok
  defp result(changed), do: {:error, {:read_only_fields, changed}}

  defp desk_changes(_fields, same, same, _root, _path), do: []

  defp desk_changes(fields, before, after_write, root, path) do
    before = map_or_empty(before)
    after_write = map_or_empty(after_write)

    Enum.flat_map(fields, fn field ->
      case field_name(field) do
        name when is_binary(name) ->
          field_changes(field, before[name], after_write[name], before, root, [name | path])

        _ ->
          []
      end
    end)
  end

  defp field_changes(_field, same, same, _parent, _root, _path), do: []

  defp field_changes(field, before, after_write, parent, {base, row, _clock} = root, path) do
    rule = read_only_rule(field)

    if locked?(rule, base, parent) or locked?(rule, row, parent) do
      [path |> Enum.reverse() |> Enum.join(".")]
    else
      child_changes(field, before, after_write, root, path)
    end
  end

  defp child_changes(%{"type" => "arrayOf", "of" => members}, before, after_write, root, path) do
    key = fn item, index ->
      item = map_or_empty(item)
      {item_key(item["_key"], index), item["_type"]}
    end

    compare_members(before, after_write, key, fn a, b ->
      members
      |> member_fields(a || b)
      |> Enum.flat_map(fn member ->
        if is_nil(a) and is_map(b),
          do: added_changes(member, b, root, path),
          else: field_changes(member, a, b, map_or_empty(a), root, path)
      end)
    end)
  end

  defp child_changes(%{"type" => "richText"} = field, before, after_write, root, path) do
    %{objects: block_types, inline_objects: inline_types} = FieldVocabulary.from_field(field)

    objects =
      Map.merge(block_types, inline_types, fn _type, fields, inlines -> fields ++ inlines end)

    case objects do
      objects when map_size(objects) == 0 ->
        []

      objects ->
        nodes = fn value ->
          BodyWalk.collect(rich_text_blocks(value), fn node ->
            case Map.fetch(objects, RichTextFormat.node_type(field, node)) do
              {:ok, fields} -> [{node, fields}]
              :error -> []
            end
          end)
        end

        format = RichTextFormat.format(field)

        key = fn {node, _fields}, index ->
          id = rich_text_block_id(format, node)
          {item_key(id, index), RichTextFormat.node_type(field, node)}
        end

        compare_members(nodes.(before), nodes.(after_write), key, fn a, b ->
          {_node, fields} = a || b
          desk_changes(fields, block_value(a), block_value(b), root, path)
        end)
    end
  end

  defp child_changes(%{"fields" => fields}, before, after_write, root, path)
       when is_list(fields) do
    desk_changes(fields, before, after_write, root, path)
  end

  defp child_changes(_field, _before, _after_write, _root, _path), do: []

  # A keyed item can move without changing its fields. Keep duplicate keys in
  # separate occurrences and compare unkeyed legacy items by position.
  defp compare_members(before, after_write, key, compare) do
    before = indexed_members(before, key)
    after_write = indexed_members(after_write, key)

    (Map.keys(before) ++ Map.keys(after_write))
    |> Enum.uniq()
    |> Enum.flat_map(fn key ->
      old = Map.get(before, key, [])
      new = Map.get(after_write, key, [])

      Enum.zip(
        old ++ List.duplicate(nil, max(length(new) - length(old), 0)),
        new ++ List.duplicate(nil, max(length(old) - length(new), 0))
      )
      |> Enum.flat_map(fn {a, b} -> compare.(a, b) end)
    end)
  end

  defp indexed_members(items, key) when is_list(items) do
    items
    |> Enum.with_index()
    |> Enum.group_by(fn {item, index} -> key.(item, index) end, &elem(&1, 0))
  end

  defp indexed_members(_, _), do: %{}

  defp item_key(key, _index) when is_binary(key), do: key
  defp item_key(_key, index), do: index

  defp rich_text_blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp rich_text_blocks(blocks) when is_list(blocks), do: blocks
  defp rich_text_blocks(_), do: []

  defp rich_text_block_id(:portable_doc, node), do: node["id"]
  defp rich_text_block_id(:portable_text, node), do: node["_key"]

  defp rich_text_block_id(:legacy, %{"_type" => type} = node) when is_binary(type) and type != "",
    do: node["_key"]

  defp rich_text_block_id(:legacy, node), do: node["id"]

  # An added member: the member's own lock is checked as for any new value
  # (an added member a member-level `readOnly` covers is refused). Its fields
  # are compared with what it starts with, as `Handlers.Fields.add_row/5` makes
  # it (defaults and `initialValue`, "$today" resolved). Every lock inside it
  # reads an empty parent, as there is no stored item for a condition to read.
  defp added_changes(member, added, {base, row, clock} = root, path) do
    rule = read_only_rule(member)

    cond do
      locked?(rule, base, %{}) or locked?(rule, row, %{}) ->
        [path |> Enum.reverse() |> Enum.join(".")]

      is_list(member["fields"]) ->
        start = member |> Forms.member_start() |> Today.resolve(clock)
        started_changes(member["fields"], start, added, root, path)

      true ->
        child_changes(member, nil, added, root, path)
    end
  end

  defp started_changes(fields, start, value, {base, row, _clock} = root, path) do
    start = map_or_empty(start)
    value = map_or_empty(value)

    Enum.flat_map(fields, fn field ->
      with name when is_binary(name) <- field_name(field),
           false <- start[name] == value[name] do
        rule = read_only_rule(field)
        path = [name | path]

        cond do
          locked?(rule, base, %{}) or locked?(rule, row, %{}) ->
            [path |> Enum.reverse() |> Enum.join(".")]

          is_list(field["fields"]) and not Map.has_key?(field, "of") ->
            started_changes(field["fields"], start[name], value[name], root, path)

          true ->
            child_changes(field, nil, value[name], root, path)
        end
      else
        _ -> []
      end
    end)
  end

  defp block_value({node, _fields}), do: node
  defp block_value(nil), do: nil

  defp member_fields(%{} = member, _item), do: [member]
  defp member_fields([%{} = member], _item), do: [member]

  defp member_fields(members, item) when is_list(members) do
    case Forms.member_for(members, map_or_empty(item)["_type"]) do
      %{} = member -> [member]
      nil -> Enum.filter(members, &is_map/1)
    end
  end

  defp member_fields(_, _), do: []

  defp map_or_empty(%{} = map), do: map
  defp map_or_empty(_), do: %{}

  defp locked?(nil, _doc, _parent), do: false
  defp locked?(true, _doc, _parent), do: true

  defp locked?(predicate, doc, parent),
    do: FieldVisibility.visible?(%{"visibleWhen" => predicate}, doc, parent)

  defp with_title(fields, title), do: Map.put(fields, "title", title)

  defp published_base(type, "drafts." <> id, dataset, opts) do
    case Content.get_document(id, type, dataset, opts) do
      {:ok, doc} -> doc
      _ -> %{}
    end
  end

  defp published_base(_type, _id, _dataset, _opts), do: %{}

  # `{content, the row a condition reads}`: a stored row's content with its
  # envelope keys over it, as `Envelope.render/3` gives it to a client.
  defp as_read(%Document{content: content} = doc) do
    content = if is_map(content), do: content, else: %{}
    {content, Map.merge(content, Envelope.system_keys(doc))}
  end

  defp as_read(%{content: content}), do: as_read(if(is_map(content), do: content, else: %{}))
  defp as_read(%{} = content), do: {content, content}
  defp as_read(_), do: {%{}, %{}}

  defp enforced?(opts) do
    Keyword.get(opts, :source, :api) == :api and
      match?(%CallerContext{is_admin: false}, Keyword.get(opts, :caller_context))
  end

  # `{name, true | predicate}` for every top-level field `type`'s schema marks
  # readOnly, unconditionally or by a condition.
  defp read_only_rules(type, dataset, opts) do
    for f when is_map(f) <- schema_fields(type, dataset, opts),
        rule = read_only_rule(f),
        rule != nil,
        name = field_name(f),
        is_binary(name),
        do: {name, rule}
  end

  defp schema_fields(type, dataset, opts) do
    case resolve_schema(type, dataset, opts) do
      {:ok, %{fields: fields}} when is_list(fields) -> fields
      _ -> []
    end
  end

  defp resolve_schema(type, dataset, opts) when is_binary(type),
    do: Content.resolve_schema(type, dataset, opts)

  defp resolve_schema(_type, _dataset, _opts), do: :error

  defp read_only_rule(f) do
    case Map.get(f, "readOnly", Map.get(f, :readOnly)) do
      true -> true
      %{} = predicate when map_size(predicate) > 0 -> predicate
      _ -> nil
    end
  end

  @doc """
  `field` with a conditional `readOnly` resolved to `true` or `false` against
  `values` (a Studio form), so a renderer that knows only `readOnly: true` shows
  a locked field display-only. Any other field comes back unchanged.
  """
  @spec resolve_for(map(), map() | nil) :: map()
  def resolve_for(%{"readOnly" => %{} = predicate} = field, values) when map_size(predicate) > 0,
    do: Map.put(field, "readOnly", locked?(predicate, values || %{}))

  def resolve_for(field, _values), do: field

  defp locked?(true, _base), do: true
  defp locked?(predicate, base), do: FieldVisibility.visible?(%{"visibleWhen" => predicate}, base)

  defp field_name(%{} = f), do: Map.get(f, "name") || Map.get(f, :name)
  defp field_name(_), do: nil
end
