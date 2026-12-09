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

  @doc """
  The `{target, field}` pairs, in node or mark form, whose value this reader may
  see. A malformed binding, a missing or unreadable target, and an unreadable or
  encrypted field are all left out, so a caller blanks everything not listed.
  """
  def visible_pairs(blocks, dataset, opts, caller) do
    case bound_pairs(blocks) do
      [] ->
        MapSet.new()

      pairs ->
        rows = target_rows(pairs, dataset, Keyword.put(opts, :caller_context, caller))

        {visible, _schemas} =
          Enum.flat_map_reduce(pairs, %{}, fn {target, field} = pair, schemas ->
            case preferred_row(rows, target) do
              nil ->
                {[], schemas}

              doc ->
                {schema, schemas} = schema_for(schemas, doc.type, dataset, opts)

                readable? =
                  type_readable?(schema, caller) and
                    Envelope.content_field_readable?(schema, field, caller, doc.owner_id) and
                    not FieldCipher.encrypted?(Map.get(doc.content || %{}, field))

                {if(readable?, do: [pair], else: []), schemas}
            end
          end)

        MapSet.new(visible)
    end
  end

  @doc """
  The pair a `valueref` node or mark binds, or `nil` when it is malformed. A mark
  carries its binding in `attrs`; a node carries it at the top level.
  """
  def pair(%{"type" => "valueref", "attrs" => %{} = attrs} = node)
      when not is_map_key(node, "target"),
      do: well_formed(attrs)

  def pair(%{"type" => "valueref"} = node), do: well_formed(node)
  def pair(_node), do: nil

  @doc "The valueref marks on a text leaf."
  def valueref_marks(%{"marks" => marks}) when is_list(marks),
    do: Enum.filter(marks, &match?(%{"type" => "valueref"}, &1))

  def valueref_marks(_node), do: []

  # Same rule as `BoundFieldGuard.valueref_pairs/1`: a non-empty string target
  # and a single top-level field name.
  defp well_formed(%{"target" => target, "field" => field})
       when is_binary(target) and target != "" and is_binary(field) and field != "" do
    if String.contains?(field, "."), do: nil, else: {target, field}
  end

  defp well_formed(_node), do: nil

  # Node-form pairs only: the live-value pre-resolve pass reads nodes.
  defp pairs(blocks) do
    blocks
    |> BodyWalk.collect_nodes(["valueref"])
    |> Enum.flat_map(&List.wrap(well_formed(&1)))
    |> Enum.uniq()
  end

  defp bound_pairs(blocks) do
    blocks
    |> BodyWalk.collect(&List.wrap(pair(&1)))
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
