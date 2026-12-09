defmodule Barkpark.Content.BoundBodyRender do
  @moduledoc false

  alias Barkpark.Content.{BoundBodyQuery, DraftId, Envelope}
  alias Barkpark.Crypto.FieldCipher
  alias Barkpark.PortableDoc.{BodyWalk, Projection}

  def render(rows, schema_for, caller, perspective, load_targets) do
    rendered = Envelope.render_many_by_type(rows, schema_for, caller, perspective)
    pairs = Enum.zip(rows, rendered)

    if BoundBodyQuery.privileged?(caller) do
      pairs
    else
      caller = BoundBodyQuery.caller(caller)

      bodies =
        Enum.map(pairs, fn {row, rendered} ->
          schema = schema_for.(row.type)
          keys = BoundBodyQuery.projection_keys(schema)

          sources =
            if Enum.any?(keys, &Map.has_key?(rendered, &1)),
              do: sources(row.content, keys),
              else: []

          {row, rendered, schema, keys, sources}
        end)

      values = visible_values(bodies, schema_for, caller, load_targets)

      Enum.map(bodies, fn {row, rendered, schema, keys, sources} ->
        if Enum.all?(sources, &readable?(&1, values, row, schema, caller)),
          do: {row, rendered},
          else: {row, Map.drop(rendered, keys)}
      end)
    end
  end

  defp sources(content, keys) do
    body = Map.take(content || %{}, keys)
    html = [body["body_html"], html(body["body"])]

    BodyWalk.collect(body, &block_source/1) ++ Enum.flat_map(html, &html_sources/1)
  end

  defp block_source(%{"type" => "embed"}), do: [:unverified]

  defp block_source(%{"type" => "valueref"} = node) do
    attrs = if is_map(node["attrs"]), do: node["attrs"], else: node
    children = node["children"] || []
    ref_source(attrs["target"], attrs["field"], attrs["fallback"], children)
  end

  defp block_source(node) do
    if Projection.bound?(node), do: [{:field, node["fieldName"]}], else: []
  end

  defp html(%{"html" => html}), do: html
  defp html(value), do: value

  defp html_sources(html) when is_binary(html) do
    cond do
      String.contains?(html, "data-embed=") ->
        [:unverified]

      String.contains?(html, "data-valueref=") ->
        nodes =
          html
          |> LazyHTML.from_fragment()
          |> LazyHTML.query("[data-valueref]")
          |> LazyHTML.to_tree()

        case nodes do
          [] -> [:unverified]
          nodes -> Enum.flat_map(nodes, &html_ref/1)
        end

      true ->
        []
    end
  end

  defp html_sources(_), do: []

  defp html_ref({"span", attrs, text}) do
    attrs = Map.new(attrs)

    if Enum.all?(text, &is_binary/1) do
      ref_source(attrs["data-valueref"], attrs["data-field"], Enum.join(text), [])
    else
      [:unverified]
    end
  end

  defp html_ref(_), do: [:unverified]

  defp ref_source(target, field, fallback, children)
       when is_binary(target) and target != "" and is_binary(field) and field != "" and
              is_list(children) do
    # Legacy nodes also keep fallback text in their children. Either snapshot
    # is shown only while the caller can read the target field (see
    # target_values/4); anything but plain text keeps the body hidden.
    child_text =
      Enum.map(children, fn
        %{"type" => "text"} = child -> leaf_text(child)
        _ -> :unverified
      end)

    if String.contains?(field, ".") or :unverified in child_text do
      [:unverified]
    else
      [{:ref, {DraftId.published_id(target), field}, [fallback, Enum.join(child_text)]}]
    end
  end

  defp ref_source(_, _, _, _), do: [:unverified]

  # A text leaf keeps its words under `value`, or the legacy `text`; the
  # renderer reads both (Render.Inline), so both count as the snapshot.
  defp leaf_text(child) do
    case child |> Map.take(["value", "text"]) |> Map.values() do
      [] -> :unverified
      words -> if Enum.all?(words, &is_binary/1), do: Enum.join(words), else: :unverified
    end
  end

  defp visible_values(bodies, schema_for, caller, load_targets) do
    fields_by_id =
      for {_row, _doc, _schema, _keys, sources} <- bodies,
          {:ref, {id, field}, _} <- sources,
          reduce: %{} do
        acc -> Map.update(acc, id, MapSet.new([field]), &MapSet.put(&1, field))
      end

    if map_size(fields_by_id) == 0 do
      %{}
    else
      ids = Map.keys(fields_by_id)

      ids
      |> Enum.flat_map(&[&1, DraftId.draft_id(&1)])
      |> load_targets.()
      |> Enum.group_by(&DraftId.published_id(&1.doc_id))
      |> Map.new(fn {id, rows} ->
        fields = Map.fetch!(fields_by_id, id)
        {id, target_values(pick_target(rows, id), fields, schema_for, caller)}
      end)
    end
  end

  defp pick_target(rows, id) do
    case Enum.filter(rows, &(&1.doc_id == id)) do
      [row] -> row
      [] -> if length(rows) == 1, do: hd(rows)
      _ -> nil
    end
  end

  defp target_values(nil, _fields, _schema_for, _caller), do: %{}

  # A binding is verified when this caller can read the target field on the
  # target document now. Its pinned text may lag behind today's value (drift
  # lasts until someone accepts a new baseline), but an older value of a field
  # the caller can read is not private from that caller.
  defp target_values(row, fields, schema_for, caller) do
    schema = schema_for.(row.type)

    Map.new(fields, fn field ->
      {field,
       Envelope.declared_body_source?(schema, field) and
         Envelope.bound_source_readable?(schema, field, caller, row.owner_id) and
         not FieldCipher.encrypted?(Map.get(row.content || %{}, field))}
    end)
  end

  defp readable?({:field, name}, _values, row, schema, caller),
    do:
      Envelope.bound_source_readable?(schema, name, caller, row.owner_id) and
        not FieldCipher.encrypted?(Map.get(row.content || %{}, name))

  defp readable?({:ref, {id, field}, snapshots}, values, _row, _schema, _caller) do
    get_in(values, [id, field]) == true and
      Enum.all?(snapshots, &(is_nil(&1) or is_binary(&1) or is_number(&1)))
  end

  defp readable?(:unverified, _values, _row, _schema, _caller), do: false
end
