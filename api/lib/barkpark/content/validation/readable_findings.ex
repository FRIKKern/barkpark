defmodule Barkpark.Content.Validation.ReadableFindings do
  @moduledoc """
  The findings of a refused publish that its caller may see.

  A publish checks the whole stored draft, so it can find an error in a field
  the caller's own read leaves out. Such a finding is dropped: its path, code
  and params would say more about the field than a read does.

  The schema answers whether a field is one the caller reads: the finding's path
  is walked along the field definitions, and each field on it is judged by a
  read's own rule (`Envelope.content_field_readable?/4`). A field marked
  `encrypted` is never read, set or not. No stored value is looked at, except the
  type an array item or a block names, and whether an item of no known type is
  sealed. A field the schema does not declare, or one inside an item of no known
  type, counts as not readable.

  A cross-field rule's finding names every field of the rule, so it is kept only
  when the caller may read them all.
  """

  alias Barkpark.Content.{CallerContext, Document, Envelope, Forms, RichTextFormat, Validation}
  alias Barkpark.Crypto.FieldCipher
  alias Barkpark.PortableDoc.FieldVocabulary

  # What an image or file holds beside its declared fields, and a rich text
  # node beside its type's: parts of the field itself.
  @asset_parts ~w(asset crop hotspot)
  @node_parts ~w(children content items level listItem markDefs marks style text)
  # What says only that a value is not the object, or not of a type, the list takes.
  @shape_codes [:expected_object, :unknown_type]

  @doc "`findings`, in order, without those at a field `caller` may not read."
  @spec filter([Validation.finding()], Document.t(), map() | nil, term()) ::
          [Validation.finding()]
  def filter(findings, _draft, _schema, :internal), do: findings
  def filter(findings, _draft, _schema, %CallerContext{is_admin: true}), do: findings

  def filter(findings, %Document{} = draft, schema, caller) do
    caller = caller || CallerContext.anonymous()

    reads? = fn %{"name" => name} = field ->
      not encrypted?(field) and
        Envelope.content_field_readable?(%{"fields" => [field]}, name, caller, draft.owner_id)
    end

    # The title is the row's own; a type may declare it, and then rules it.
    row = %{"fields" => fields(schema) ++ [%{"name" => "title"}]}
    Enum.filter(findings, fn f -> Enum.all?(paths(f), &walk(row, draft.content, &1, reads?)) end)
  end

  @doc """
  The write door's schema outcome with a direct publish's findings filtered.

  On a dataset that enforces its schema, a direct publish (`:build_only`) is
  refused by the write door, before `Lifecycle` sees it. The errors by field and
  every other write's outcome pass through as they are.
  """
  def on_direct_publish({:error, _, _, _} = outcome, schema, attrs, true, {prev, opts}) do
    if Keyword.get(opts, :build_only, false) do
      {:error, errors, findings, warnings} = outcome

      draft = %Document{
        title: attr(attrs, "title", :title),
        content: attr(attrs, "content", :content),
        # The owner the built row gets (`Writer`'s `keep_row_owner/3`).
        owner_id: if(prev, do: prev.owner_id, else: attr(attrs, "owner_id", :owner_id))
      }

      {:error, errors, filter(findings, draft, schema, opts[:caller_context]), warnings}
    else
      outcome
    end
  end

  def on_direct_publish(outcome, _schema, _attrs, _enforce?, _write), do: outcome

  defp attr(attrs, key, atom), do: Map.get(attrs, key) || Map.get(attrs, atom)

  # The fields a finding names, each as its path from the top.
  #
  # A JSON schema rule sits on one field and names the spot inside it in params.
  defp paths(%{path: path, code: :json_schema, params: %{path: "#" <> inner}}),
    do: [segments(path <> inner)]

  # A cross-field rule's path is the document's or an item's, then its first
  # field; its other fields sit beside that one. A rule may name no field.
  defp paths(%{path: "/_document", code: :cross_validation}), do: []

  defp paths(%{path: path, code: :cross_validation, params: %{fields: [first | _] = fields}}) do
    at = path |> String.replace_suffix("/" <> first, "") |> segments()
    Enum.map(fields, &(at ++ String.split(&1, ".", trim: true)))
  end

  defp paths(%{path: path, code: code}) when code in @shape_codes,
    do: [segments(path) ++ [:shape]]

  defp paths(%{path: path}), do: [segments(path)]

  defp segments(path), do: String.split(path, "/", trim: true)

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []

  # Whether the rest of `path`, below a field already judged, is readable.
  defp walk(_field, _value, rest, _reads?) when rest in [[], [:shape]], do: true

  defp walk(%{"type" => "richText"} = field, value, path, reads?) do
    # The value may wrap its blocks; a path counts the blocks either way.
    nodes = if is_map(value), do: value["blocks"], else: value
    walk_node(field, node_types(field), nodes, path, reads?)
  end

  defp walk(%{"fields" => [_ | _] = kids} = field, value, [key | rest], reads?) do
    case Enum.find(kids, &(&1["name"] == key)) do
      nil -> field["type"] in ["image", "file"] and key in @asset_parts
      kid -> reads?.(kid) and walk(kid, child(value, key), rest, reads?)
    end
  end

  defp walk(%{"of" => of}, value, [key | rest] = path, reads?) when is_map(of) or is_list(of) do
    members = of |> List.wrap() |> Enum.filter(&is_map/1)

    if index(key) do
      item = child(value, key)

      case {members, Forms.member_for(members, child(item, "_type"))} do
        {[member], _} -> walk_item(member, item, rest, reads?)
        {_, %{} = member} -> walk_item(member, item, rest, reads?)
        _ when rest == [:shape] -> not Enum.any?(members, &encrypted?/1) or unsealed?(value, key)
        _ -> rest == [] and not Enum.any?(members, &encrypted?/1)
      end
    else
      # A field named without an index is that field of every item, so of every
      # member that has it, whatever the list holds.
      case Enum.split_with(members, fn m -> Enum.any?(fields(m), &(&1["name"] == key)) end) do
        {[], _} ->
          part_readable?(Enum.filter(members, &part?(&1, key)), path, reads?)

        {having, others} ->
          Enum.all?(having, &walk_item(&1, nil, path, reads?)) and
            not Enum.any?(others, &item_hides?(&1, path, reads?))
      end
    end
  end

  # Nothing declared below: the rest of the path is inside this one field.
  defp walk(_field, _value, _path, _reads?), do: true

  # A read shows an item by its fields' rules; only encryption hides it whole.
  defp walk_item(member, item, path, reads?),
    do: not encrypted?(member) and walk(member, item, path, reads?)

  # Whether `list` holds an item at `key` that is plainly not a sealed one: a
  # sealed item is a map and names no type.
  defp unsealed?(list, key) when is_list(list) do
    case Enum.fetch(list, index(key)) do
      {:ok, %{"_type" => type} = item} when is_binary(type) -> not FieldCipher.encrypted?(item)
      {:ok, item} -> not is_map(item)
      :error -> false
    end
  end

  defp unsealed?(_value, _key), do: false

  # Whether an item of this type has `key` without declaring it: a reference's
  # `_ref`, an image's `asset`, or a field of a list inside the list.
  defp part?(%{"type" => type}, key) when type in ["image", "file"] and key in @asset_parts,
    do: true

  defp part?(%{"type" => "richText"}, _key), do: true
  defp part?(%{"fields" => _}, _key), do: false
  defp part?(%{"type" => type}, _key), do: type != "composite"
  defp part?(_member, _key), do: false

  # Such a part has no rule of its own, so the item type's own marks count too.
  # In a rich text it may be any block's field, so it counts as not readable.
  defp part_readable?([], _path, _reads?), do: false

  defp part_readable?(members, path, reads?) do
    Enum.all?(members, fn member ->
      member["type"] != "richText" and reads?.(Map.put(member, "name", "item")) and
        walk(member, nil, path, reads?)
    end)
  end

  # Whether an item type that does not declare the path's first field holds a
  # field of that name further in, a list's items or a rich text's blocks, that
  # the caller may not read. Inside an encrypted one, no field is readable.
  defp item_hides?(member, path, reads?),
    do: hides?(member, path, if(encrypted?(member), do: fn _field -> false end, else: reads?))

  defp hides?(_field, rest, _reads?) when rest in [[], [:shape]], do: false

  defp hides?(%{"type" => "richText"} = field, [_ | rest] = path, reads?) do
    kids = for {_type, kids} <- node_types(field), kid <- kids, do: kid
    any_hides?(kids, path, reads?) or hides?(field, rest, reads?)
  end

  defp hides?(%{"of" => of}, path, reads?) when is_map(of) or is_list(of),
    do: of |> List.wrap() |> Enum.any?(&(is_map(&1) and item_hides?(&1, path, reads?)))

  defp hides?(field, path, reads?), do: any_hides?(fields(field), path, reads?)

  defp any_hides?(kids, [key | rest], reads?) do
    Enum.any?(kids, &(&1["name"] == key and (not reads?.(&1) or hides?(&1, rest, reads?))))
  end

  # The blocks, inline objects and annotations a rich text declares, each a
  # `{type, fields}`.
  defp node_types(field) do
    vocabulary = FieldVocabulary.from_field(field)
    Enum.concat([vocabulary.objects, vocabulary.inline_objects, vocabulary.annotation_fields])
  end

  defp walk_node(_field, _types, _node, rest, _reads?) when rest in [[], [:shape]], do: true

  defp walk_node(field, types, node, [key | rest], reads?) do
    type = RichTextFormat.node_type(field, node)
    next = child(node, key)
    named = for {type, kids} <- types, %{"name" => ^key} = kid <- kids, do: {type, kid}

    case for({^type, kid} <- named, do: kid) do
      [] ->
        # A path that names no one node may mean any type's field.
        (is_map(node) or Enum.all?(named, fn {_type, kid} -> reads?.(kid) end)) and
          (index(key) != nil or key in @node_parts) and
          walk_node(field, types, next, rest, reads?)

      declared ->
        Enum.all?(declared, &(reads?.(&1) and walk(&1, next, rest, reads?)))
    end
  end

  defp child(%{} = map, key), do: Map.get(map, key)
  defp child(list, key) when is_list(list), do: if(i = index(key), do: Enum.at(list, i))
  defp child(_value, _key), do: nil

  defp encrypted?(field), do: field["encrypted"] in [true, "true"]

  defp index(key), do: if(key =~ ~r/\A\d+\z/, do: String.to_integer(key))
end
