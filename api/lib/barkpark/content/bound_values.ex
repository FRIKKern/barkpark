defmodule Barkpark.Content.BoundValues do
  @moduledoc false

  alias Barkpark.Content.{CallerContext, Labels, ValueRefs}
  alias Barkpark.Preview
  alias Barkpark.PortableDoc.{BodyWalk, Projection, Render}

  @doc "Include the source fields needed to redact a derived value in a partial read."
  def projection_keys(keys) do
    if Enum.any?(keys, &(&1 in ["body_html", "preview"])) do
      Enum.uniq(keys ++ ~w(blocks body style excerpt description summary))
    else
      Enum.uniq(keys)
    end
  end

  @doc "Omit values and derived text that could become private after indexing."
  def for_index(content) do
    blocks = [top_blocks(content["blocks"]), body_blocks(content["body"])]

    bindings = BodyWalk.collect(blocks, &binding_entry/1)

    if bindings == [] do
      content
    else
      # Indx is refreshed by document writes. Its previous records remain
      # visible when a schema changes, so omit the projected field there too.
      scrub = &BodyWalk.map_nodes(&1, fn node -> index_node(node) end)

      content
      |> Map.drop(["body_html" | bindings])
      |> put_blocks(scrub.(top_blocks(content["blocks"])))
      |> scrub_index_body(scrub)
      |> drop_index_preview()
    end
  end

  @doc "Whether a shared HTML fragment needs to be rendered for its reader."
  def reader_refetch?(block), do: BodyWalk.collect(block, &binding_entry/1) != []

  defp binding_entry(%{"type" => "valueref"}), do: [:valueref]
  defp binding_entry(%{"fieldName" => name}) when is_binary(name) and name != "", do: [name]
  defp binding_entry(_node), do: []

  defp index_node(%{"type" => "valueref"} = node),
    do: Map.drop(node, ~w(fallback children content text value))

  defp index_node(%{"fieldName" => name} = node) when is_binary(name) and name != "",
    do: Map.delete(node, "value")

  defp index_node(node), do: node

  defp scrub_index_body(%{"body" => %{"blocks" => blocks} = body} = content, scrub)
       when is_list(blocks),
       do: %{content | "body" => body |> Map.delete("html") |> Map.put("blocks", scrub.(blocks))}

  defp scrub_index_body(%{"body" => blocks} = content, scrub) when is_list(blocks),
    do: %{content | "body" => scrub.(blocks)}

  defp scrub_index_body(content, _scrub), do: content

  defp drop_index_preview(%{"preview" => %{} = preview} = content),
    do: %{content | "preview" => Map.delete(preview, "description")}

  defp drop_index_preview(content), do: content

  def redact(rendered, _doc, :internal, _field_value), do: rendered
  def redact(rendered, _doc, %CallerContext{is_admin: true}, _field_value), do: rendered

  def redact(rendered, doc, caller, field_value) do
    content = doc.content || %{}

    case {top_blocks(content["blocks"]), body_blocks(content["body"])} do
      {nil, nil} -> rendered
      {blocks, body} -> redact_copies(rendered, doc, caller, field_value, blocks, body)
    end
  end

  defp top_blocks(blocks) when is_list(blocks), do: blocks
  defp top_blocks(_), do: nil

  defp body_blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp body_blocks(blocks) when is_list(blocks), do: blocks
  defp body_blocks(_), do: nil

  defp redact_copies(rendered, doc, caller, field_value, blocks, body) do
    scope = [
      workspace_id: Map.get(doc, :workspace_id) || :shared_only,
      project_id: Map.get(doc, :project_id),
      dataset_id: Map.get(doc, :dataset_id),
      published_only: true
    ]

    dataset = Map.get(doc, :dataset)
    caller = caller || CallerContext.anonymous()

    hidden =
      if is_binary(dataset),
        do: ValueRefs.hidden_pairs([blocks, body], dataset, scope, caller),
        else: MapSet.new()

    scrub = &BodyWalk.map_nodes(&1, fn node -> redact_node(node, field_value, hidden) end)
    {safe_blocks, top_hidden?} = redact_copy(blocks, rendered["blocks"], scrub)
    {safe_body, body_hidden?} = redact_copy(body, body_blocks(rendered["body"]), scrub)

    render_opts = fn ->
      if doc.type == "paper",
        do: Labels.paper_render_opts(dataset, doc.content["style"], scope),
        else: Map.put(Labels.render_opts(dataset, scope), :style, :article)
    end

    rendered =
      rendered
      |> put_blocks(safe_blocks)
      |> put_body(safe_body, body_hidden?, render_opts)

    if top_hidden? or body_hidden? do
      source = if blocks, do: safe_blocks, else: safe_body

      rendered
      |> replace_html("body_html", source, render_opts)
      |> replace_preview(source)
    else
      rendered
    end
  end

  defp redact_copy(raw, raw, scrub) when is_list(raw) do
    safe = scrub.(raw)
    {safe, safe != raw}
  end

  defp redact_copy(raw, visible, scrub) when is_list(raw) do
    safe = if is_list(visible), do: scrub.(visible)
    {safe, scrub.(raw) != raw}
  end

  defp redact_copy(_raw, _visible, _scrub), do: {nil, false}

  defp redact_node(
         %{"type" => "valueref", "target" => target, "field" => field} = node,
         _,
         hidden
       ) do
    if MapSet.member?(hidden, {target, field}) do
      node |> Map.put("fallback", "") |> Map.drop(~w(children content text value))
    else
      node
    end
  end

  defp redact_node(%{"fieldName" => name, "value" => _} = node, field_value, _hidden)
       when is_binary(name) and name != "" do
    projected = Projection.projected_value(node)

    case field_value.(name, projected) do
      ^projected -> node
      safe -> %{node | "value" => safe}
    end
  end

  defp redact_node(node, _field_value, _hidden), do: node

  defp put_body(%{"body" => %{} = body} = rendered, blocks, hidden?, render_opts) do
    body = put_blocks(body, blocks)
    body = if hidden?, do: replace_html(body, "html", blocks, render_opts), else: body
    %{rendered | "body" => body}
  end

  defp put_body(%{"body" => body} = rendered, blocks, _, _)
       when is_list(body) and is_list(blocks),
       do: %{rendered | "body" => blocks}

  defp put_body(rendered, _blocks, _hidden?, _render_opts), do: rendered

  defp put_blocks(content, blocks) when is_list(blocks), do: Map.put(content, "blocks", blocks)
  defp put_blocks(content, _blocks), do: content

  defp replace_preview(%{"preview" => %{"description" => _} = preview} = content, blocks) do
    %{"description" => description} = Preview.project(content, blocks || [])
    %{content | "preview" => %{preview | "description" => description}}
  end

  defp replace_preview(content, _blocks), do: content

  defp replace_html(content, key, blocks, render_opts) do
    if is_binary(content[key]) do
      html = if is_list(blocks), do: Render.render_blocks(blocks, render_opts.()), else: ""
      Map.put(content, key, html)
    else
      content
    end
  end
end
