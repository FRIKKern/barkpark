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

  def redact(rendered, doc, caller, field_value, perspective \\ :published)
  def redact(rendered, _doc, :internal, _field_value, _perspective), do: rendered

  def redact(rendered, _doc, %CallerContext{is_admin: true}, _field_value, _perspective),
    do: rendered

  def redact(rendered, doc, caller, field_value, perspective) do
    content = doc.content || %{}

    case {top_blocks(content["blocks"]), body_blocks(content["body"])} do
      {nil, nil} ->
        rendered

      {blocks, body} ->
        redact_copies(rendered, doc, caller, field_value, blocks, body, perspective)
    end
  end

  defp top_blocks(blocks) when is_list(blocks), do: blocks
  defp top_blocks(_), do: nil

  defp body_blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp body_blocks(blocks) when is_list(blocks), do: blocks
  defp body_blocks(_), do: nil

  defp redact_copies(rendered, doc, caller, field_value, blocks, body, perspective) do
    dataset = Map.get(doc, :dataset)
    workspace = Map.get(doc, :workspace_id)

    scope = [
      workspace_id: workspace,
      project_id: Map.get(doc, :project_id),
      dataset_id: Map.get(doc, :dataset_id)
    ]

    caller = caller || CallerContext.anonymous()
    scoped? = is_binary(dataset) and dataset != "" and is_binary(workspace) and workspace != ""

    hidden =
      if scoped? do
        published_only = perspective not in [:drafts, :raw] or caller.principal_type == :anonymous

        ValueRefs.hidden_pairs(
          [blocks, body],
          dataset,
          Keyword.put(scope, :published_only, published_only),
          caller
        )
      else
        :all
      end

    scrub = &BodyWalk.map_nodes(&1, fn node -> redact_node(node, field_value, hidden) end)
    {safe_blocks, top_hidden?} = redact_copy(blocks, rendered["blocks"], scrub)
    {safe_body, body_hidden?} = redact_copy(body, body_blocks(rendered["body"]), scrub)

    render_opts = fn -> render_opts(doc, dataset, scope, scoped?) end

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

  defp render_opts(_doc, _dataset, _scope, false), do: %{style: :article}

  defp render_opts(%{type: "paper", content: content}, dataset, scope, true),
    do: Labels.paper_render_opts(dataset, content["style"], scope)

  defp render_opts(_doc, dataset, scope, true),
    do: Map.put(Labels.render_opts(dataset, scope), :style, :article)

  defp redact_copy(raw, raw, scrub) when is_list(raw) do
    safe = scrub.(raw)
    {safe, safe != raw}
  end

  defp redact_copy(raw, visible, scrub) when is_list(raw) do
    safe = if is_list(visible), do: scrub.(visible)
    {safe, scrub.(raw) != raw}
  end

  defp redact_copy(_raw, _visible, _scrub), do: {nil, false}

  defp redact_node(%{"type" => "valueref"} = node, _field_value, :all),
    do: blank_fallback(node)

  defp redact_node(
         %{"type" => "valueref", "target" => target, "field" => field} = node,
         _,
         hidden
       ) do
    if MapSet.member?(hidden, {target, field}) do
      blank_fallback(node)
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

  defp blank_fallback(node),
    do: node |> Map.put("fallback", "") |> Map.drop(~w(children content text value))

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
