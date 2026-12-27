defmodule Barkpark.Content.Mutations.AddedItemTypes do
  @moduledoc """
  Keeps an item `_type` the server added on read from being stored when a
  client sends the array back (task-b20940a795db36b2), for
  `Barkpark.Content.Mutations`.

  GROQ, a Sanity document read and the Sanity export add `_type` to an array
  item that stores none (`Barkpark.Content.ItemTypes`). A client that reads a
  page, changes one paragraph and saves the whole array sends every added
  `_type` along, and each was stored on a block nobody edited.

  An incoming `_type` is dropped only when all of these hold; anything else is
  stored as sent:

    1. the item is the same block as one in the stored document
       (`same_blocks/2`): it is matched by the `_key` or `id` it carries, in the
       same list, never by position or by looking alike;
    2. the stored block has no `_type`;
    3. the value is what the read adds to the stored block, from the same
       function, over the fields this caller can read;
    4. the block without it still says its type. A client that removed the
       block's `kind` and sent `_type` alone has named the type there.

  A block nested in another is compared inside its own matched parent, so all
  inside a new, copied or unidentified block is stored as sent, and so is a
  block moved to another list.

  WHICH STORED DOCUMENT. The row the write starts from: the draft, or the
  published row when there is no draft (a first edit).

  WHO IS EXEMPT. Replication (`source: :sync`) and `restore: true` store a
  document as it was exported.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, DraftId, Envelope, ItemTypes}

  # What identifies a block, in the order it is trusted.
  @identity ["_key", "id"]

  @doc """
  `content` without the types the read added. `base` is the row the write
  starts from, nil when there is none, or `{:published, id}` to read the
  published row, which happens only when an item in `content` carries a `_type`.
  """
  @spec drop(map(), map() | {:published, term()} | nil, term(), String.t(), keyword()) :: map()
  def drop(content, base, type, dataset, opts) do
    with false <- is_nil(base) or opts[:source] == :sync or opts[:restore] == true,
         true <- is_map(content) and is_binary(type),
         [_ | _] = names <- changed_names(content, base),
         {:ok, schema} <- Content.Schema.get_schema_for_redaction(type, dataset, opts),
         [_ | _] = fields <- typed_fields(schema, names, content),
         %{content: %{} = stored} = row <- base_row(base, type, dataset, opts) do
      caller = opts[:caller_context] || CallerContext.anonymous()

      read =
        stored
        |> Map.take(Enum.map(fields, & &1["name"]))
        |> Envelope.redact(schema, caller, Map.get(row, :owner_id))

      clean_fields(content, read, fields)
    else
      _ -> content
    end
  end

  @doc """
  `drop/5` for the create family, whose `attrs` hold the document's fields
  either beside the envelope keys or under `content`.
  """
  @spec drop_from_attrs(term(), map() | {:published, term()} | nil, term(), String.t(), keyword()) ::
          term()
  def drop_from_attrs(%{} = attrs, base, type, dataset, opts) when not is_nil(base) do
    case Content.Writer.from_envelope(attrs, type, dataset, opts) do
      %{"content" => %{} = sent} ->
        kept = drop(sent, base, type, dataset, opts)

        for {name, value} <- kept, value != sent[name], reduce: attrs do
          acc ->
            if Map.fetch(attrs, name) == Map.fetch(sent, name),
              do: Map.put(acc, name, value),
              else: put_in(acc, ["content", name], value)
        end

      _ ->
        attrs
    end
  end

  def drop_from_attrs(attrs, _base, _type, _dataset, _opts), do: attrs

  # The fields that can hold an array and are not what the row holds already.
  # A patch keeps the fields it does not touch, so most writes stop here.
  defp changed_names(content, base) do
    stored =
      case base do
        %{content: %{} = stored} -> stored
        _ -> %{}
      end

    for {name, value} <- content,
        is_list(value) or is_map(value),
        value !== Map.get(stored, name),
        do: name
  end

  defp typed_fields(%{fields: fields}, names, content) when is_list(fields) do
    Enum.filter(fields, fn
      %{"name" => name} = field -> name in names and typed?(content[name], field)
      _ -> false
    end)
  end

  defp typed_fields(_schema, _names, _content), do: []

  # Does an item the read could have typed carry a `_type`?
  defp typed?(items, %{"type" => "arrayOf", "of" => %{"fields" => sub}})
       when is_list(items) and is_list(sub) do
    Enum.any?(items, fn
      %{"_type" => type} when is_binary(type) -> true
      %{} = item -> any_typed?(item, sub)
      _ -> false
    end)
  end

  defp typed?(%{} = obj, %{"type" => t, "fields" => sub})
       when t in ["composite", "object"] and is_list(sub),
       do: any_typed?(obj, sub)

  defp typed?(_value, _field), do: false

  defp any_typed?(obj, fields),
    do: Enum.any?(fields, &(is_map(&1) and typed?(Map.get(obj, &1["name"]), &1)))

  defp base_row({:published, id}, type, dataset, opts) when is_binary(id) do
    case Content.get_document(DraftId.published_id(id), type, dataset, opts) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp base_row(%{} = row, _type, _dataset, _opts), do: row
  defp base_row(_base, _type, _dataset, _opts), do: nil

  # The walk of `ItemTypes.put/2`, over the sent value and the read one.
  defp clean_fields(obj, read, fields) do
    Enum.reduce(fields, obj, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(read, name) ->
        Map.update!(acc, name, &clean(&1, read[name], field))

      _, acc ->
        acc
    end)
  end

  defp clean(items, read, %{"type" => "arrayOf", "of" => %{"fields" => sub} = of})
       when is_list(items) and is_list(read) and is_list(sub) do
    items
    |> Enum.zip(same_blocks(items, read))
    |> Enum.map(fn
      {item, nil} -> item
      {item, was} -> item |> drop_added(was, of) |> clean_fields(was, sub)
    end)
  end

  defp clean(%{} = obj, %{} = read, %{"type" => t, "fields" => sub})
       when t in ["composite", "object"] and is_list(sub),
       do: clean_fields(obj, read, sub)

  defp clean(value, _read, _field), do: value

  defp drop_added(%{"_type" => type} = item, was, of) when not is_map_key(was, "_type") do
    bare = Map.delete(item, "_type")

    if is_binary(type) and ItemTypes.type_of(was, of) == type and says_type?(bare, type, of),
      do: bare,
      else: item
  end

  defp drop_added(item, _was, _of), do: item

  # Its next read adds the same type, or the one its changed marker names.
  defp says_type?(bare, type, of) do
    case ItemTypes.type_of(bare, of) do
      ^type -> true
      other -> is_binary(other) and is_map_key(bare, ItemTypes.marker(of) || "")
    end
  end

  # For each sent item, the stored block it is, or nil when that is unsure:
  # nothing identifies it, two blocks in either list share the identity, its
  # `_key` and `id` disagree, or two sent items name one stored block.
  defp same_blocks(items, read) do
    sent = by_identity(items)
    stored = by_identity(read)
    found = Enum.map(items, &same_block(&1, sent, stored))
    claims = Enum.frequencies_by(found, &(&1 && elem(&1, 0)))

    Enum.map(found, fn
      {index, was} -> if claims[index] == 1, do: was
      nil -> nil
    end)
  end

  defp same_block(item, sent, stored) do
    ids = identities(item)

    Enum.reduce_while(ids, nil, fn identity, nil ->
      case {sent[identity], stored[identity]} do
        # The stored list has no such `_key` (one added to the sent item, say):
        # its `id` may still name it.
        {[_], nil} -> {:cont, nil}
        {[_], [found]} -> {:halt, if(agree?(ids, found, stored), do: found)}
        _ -> {:halt, nil}
      end
    end)
  end

  # Neither side carries an identity the other contradicts: the stored block
  # has no other `_key` or `id` than the sent one, and none of the sent ones
  # belongs to another stored block only.
  defp agree?(ids, {index, was}, stored) do
    sent = Map.new(ids)

    Enum.all?(identities(was), fn {key, value} -> Map.get(sent, key, value) == value end) and
      Enum.all?(ids, fn identity ->
        holders = stored[identity]
        is_nil(holders) or List.keymember?(holders, index, 0)
      end)
  end

  defp by_identity(items) do
    for {item, index} <- Enum.with_index(items), identity <- identities(item), reduce: %{} do
      acc -> Map.update(acc, identity, [{index, item}], &[{index, item} | &1])
    end
  end

  defp identities(%{} = item) do
    for key <- @identity, value = item[key], is_binary(value) and value != "", do: {key, value}
  end

  defp identities(_item), do: []
end
