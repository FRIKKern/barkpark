defmodule Barkpark.Content.ValueRefs do
  @moduledoc false

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, DraftId, Envelope, Schema}
  alias Barkpark.Crypto.FieldCipher
  alias Barkpark.PortableDoc.BodyWalk

  def with_targets(blocks, dataset, opts) do
    pairs = pairs(blocks)
    caller = Keyword.get(opts, :caller_context) || CallerContext.anonymous()
    opts = Keyword.put(opts, :caller_context, caller)

    rows = target_rows(pairs, dataset, opts)

    {resolved, _schemas} =
      Enum.flat_map_reduce(pairs, %{}, fn {target, _field} = pair, schemas ->
        case preferred_row(rows, target) do
          nil ->
            {[], schemas}

          doc ->
            {schema, schemas} = schema_for(schemas, doc.type, dataset, opts)
            {if(type_readable?(schema, caller), do: [{pair, doc, schema}], else: []), schemas}
        end
      end)

    resolved
  end

  def hidden_pairs(blocks, dataset, opts, caller) do
    pairs = pairs(blocks)

    if pairs == [] do
      MapSet.new()
    else
      # The second lookup only distinguishes an inaccessible row from a dangling
      # link. It never supplies a value to the reader.
      readable = target_rows(pairs, dataset, Keyword.put(opts, :caller_context, caller))
      unresolved = Enum.reject(pairs, fn {target, _} -> preferred_row(readable, target) end)

      known =
        target_rows(
          unresolved,
          dataset,
          opts
          |> Keyword.put(:caller_context, %CallerContext{is_admin: true})
          |> Keyword.put(:published_only, false)
        )

      {hidden, _schemas} =
        Enum.flat_map_reduce(pairs, %{}, fn {target, field} = pair, schemas ->
          case preferred_row(readable, target) do
            nil ->
              {if(preferred_row(known, target), do: [pair], else: []), schemas}

            doc ->
              {schema, schemas} = schema_for(schemas, doc.type, dataset, opts)

              readable? =
                type_readable?(schema, caller) and
                  Envelope.content_field_readable?(schema, field, caller, doc.owner_id) and
                  not FieldCipher.encrypted?(Map.get(doc.content || %{}, field))

              {if(readable?, do: [], else: [pair]), schemas}
          end
        end)

      MapSet.new(hidden)
    end
  end

  defp pairs(blocks) do
    blocks
    |> BodyWalk.collect_nodes(["valueref"])
    |> Enum.flat_map(fn
      %{"target" => target, "field" => field} when is_binary(field) and field != "" ->
        if String.contains?(field, "."), do: [], else: [{target, field}]

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  defp target_rows([], _dataset, _opts), do: %{}

  defp target_rows(pairs, dataset, opts) do
    published_only = Keyword.get(opts, :published_only, false)

    ids =
      pairs
      |> Enum.flat_map(fn {target, _field} ->
        published = DraftId.published_id(target)
        if published_only, do: [published], else: [published, DraftId.draft_id(published)]
      end)
      |> Enum.uniq()

    # The ordered query already puts the preferred row first for each spelling.
    ids
    |> Content.resolve_docs_by_ids(dataset, opts)
    |> Enum.reduce(%{}, &Map.put_new(&2, &1.doc_id, &1))
  end

  defp preferred_row(rows, target) do
    published = DraftId.published_id(target)
    Map.get(rows, published) || Map.get(rows, DraftId.draft_id(published))
  end

  defp type_readable?(nil, _caller), do: false
  defp type_readable?(%{visibility: "public"}, _caller), do: true
  defp type_readable?(_schema, caller), do: Schema.bypasses_visibility_gate?(caller)

  defp schema_for(cache, type, dataset, opts) do
    case Map.fetch(cache, type) do
      {:ok, schema} ->
        {schema, cache}

      :error ->
        schema =
          case Schema.get_schema_for_redaction(type, dataset, opts) do
            {:ok, schema} -> schema
            :error -> nil
          end

        {schema, Map.put(cache, type, schema)}
    end
  end
end
