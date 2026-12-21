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
    do: node |> Map.drop(~w(fallback children content text value)) |> drop_attrs_fallback()

  defp index_node(%{"fieldName" => name} = node) when is_binary(name) and name != "",
    do: Map.delete(node, "value")

  defp index_node(node) do
    # A text leaf with a valueref mark carries the pinned value as its text.
    if ValueRefs.valueref_marks(node) != [], do: Map.drop(node, ~w(text value)), else: node
  end

  defp drop_attrs_fallback(%{"attrs" => %{} = attrs} = node),
    do: %{node | "attrs" => Map.delete(attrs, "fallback")}

  defp drop_attrs_fallback(node), do: node

  defp scrub_index_body(%{"body" => %{"blocks" => blocks} = body} = content, scrub)
       when is_list(blocks),
       do: %{content | "body" => body |> Map.delete("html") |> Map.put("blocks", scrub.(blocks))}

  defp scrub_index_body(%{"body" => blocks} = content, scrub) when is_list(blocks),
    do: %{content | "body" => scrub.(blocks)}

  defp scrub_index_body(content, _scrub), do: content

  defp drop_index_preview(%{"preview" => %{} = preview} = content),
    do: %{content | "preview" => Map.delete(preview, "description")}

  defp drop_index_preview(content), do: content

  @doc """
  Blank the bound values `caller` may not see in a rendered copy of `doc`.

  `opts[:visible]` is a set `visible_set/3` already built for the same doc,
  caller and perspective. A caller that needs both the redacted copy and the
  visible pairs passes it, so the target and schema lookups run once.
  """
  def redact(rendered, doc, caller, field_value, perspective \\ :published, opts \\ [])
  def redact(rendered, _doc, :internal, _field_value, _perspective, _opts), do: rendered

  def redact(rendered, _doc, %CallerContext{is_admin: true}, _field_value, _perspective, _opts),
    do: rendered

  def redact(rendered, doc, caller, field_value, perspective, opts) do
    content = doc.content || %{}

    case {top_blocks(content["blocks"]), body_blocks(content["body"])} do
      {nil, nil} ->
        rendered

      {blocks, body} ->
        redact_copies(rendered, doc, caller, field_value, blocks, body, perspective, opts)
    end
  end

  defp top_blocks(blocks) when is_list(blocks), do: blocks
  defp top_blocks(_), do: nil

  defp body_blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  defp body_blocks(blocks) when is_list(blocks), do: blocks
  defp body_blocks(_), do: nil

  defp redact_copies(rendered, doc, caller, field_value, blocks, body, perspective, opts) do
    {dataset, scope, scoped?} = scope_of(doc)

    visible =
      Keyword.get_lazy(opts, :visible, fn -> visible_set(doc, caller, perspective) end)

    scrub = &scrub(&1, field_value, visible)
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

  @doc """
  The bound `[target, field]` pairs a reader may see in a document, sorted. A
  reader's cache validator includes it, since it changes with a target's field
  policy even when the stored fallback text does not.
  """
  def visible_pairs(doc, caller, perspective \\ :published),
    do: doc |> visible_set(caller, perspective) |> pair_list()

  @doc """
  The bound `{target, field}` pairs a reader may see in a document, as a set.
  It looks up every bound target and its schema. Hand it to `redact/6` (or
  `Envelope.redact_content/4`) as `visible:` and to `pair_list/1`, so one
  request makes those lookups once.
  """
  def visible_set(doc, caller, perspective \\ :published) do
    visible_for_versions([doc], caller, perspective)
  end

  @doc "Resolve all bindings once across the before and after versions of one row."
  def visible_for_versions([doc | _] = versions, caller, perspective) do
    blocks =
      Enum.flat_map(versions, fn version ->
        content = version.content || %{}
        [top_blocks(content["blocks"]), body_blocks(content["body"])]
      end)

    case scope_of(doc) do
      {dataset, scope, true} ->
        visible_pairs(
          blocks,
          dataset,
          scope,
          caller || CallerContext.anonymous(),
          perspective
        )

      _unscoped ->
        MapSet.new()
    end
  end

  @doc "A `visible_set/3` as the sorted `[target, field]` list `visible_pairs/3` returns."
  def pair_list(visible), do: visible |> Enum.map(&Tuple.to_list/1) |> Enum.sort()

  # Without a dataset and workspace no target can be looked up, so every
  # binding is treated as unreadable.
  defp scope_of(doc) do
    dataset = Map.get(doc, :dataset)
    workspace = Map.get(doc, :workspace_id)

    scope = [
      workspace_id: workspace,
      project_id: Map.get(doc, :project_id),
      dataset_id: Map.get(doc, :dataset_id)
    ]

    {dataset, scope,
     is_binary(dataset) and dataset != "" and is_binary(workspace) and workspace != ""}
  end

  defp visible_pairs(blocks, dataset, scope, caller, perspective) do
    published_only = perspective not in [:drafts, :raw] or caller.principal_type == :anonymous

    ValueRefs.visible_pairs(
      blocks,
      dataset,
      Keyword.put(scope, :published_only, published_only),
      caller
    )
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

  # A walk that knows where it is: an entry of a text leaf's `marks` is a mark
  # and is judged by its `attrs`; any other `valueref` map is a node and is
  # judged at its top level. The renderer draws each from those same places.
  defp scrub(node, field_value, visible) when is_map(node) and not is_struct(node) do
    node
    |> redact_node(field_value, visible)
    |> Map.new(fn
      {"marks", marks} when is_list(marks) ->
        {"marks", Enum.map(marks, &scrub_mark(&1, field_value, visible))}

      {key, child} ->
        {key, scrub(child, field_value, visible)}
    end)
  end

  defp scrub(list, field_value, visible) when is_list(list),
    do: Enum.map(list, &scrub(&1, field_value, visible))

  defp scrub(other, _field_value, _visible), do: other

  defp scrub_mark(%{"type" => "valueref"} = mark, field_value, visible) do
    # Both the server and React renderers read a valueref mark's pinned value from attrs.
    mark = Map.drop(mark, ~w(children content fallback text value))
    mark = if mark_visible?(mark, visible), do: mark, else: blank_attrs_fallback(mark)
    Map.new(mark, fn {key, child} -> {key, scrub(child, field_value, visible)} end)
  end

  defp scrub_mark(mark, field_value, visible), do: scrub(mark, field_value, visible)

  # A node or mark whose binding is malformed, or whose target or field this
  # reader cannot read, shows nothing rather than its pinned fallback.
  defp redact_node(%{"type" => "valueref"} = node, _field_value, visible) do
    if node_visible?(node, visible), do: node, else: blank_node(node)
  end

  defp redact_node(%{"fieldName" => name, "value" => _} = node, field_value, _hidden)
       when is_binary(name) and name != "" do
    projected = Projection.projected_value(node)

    case field_value.(name, projected) do
      ^projected -> node
      safe -> %{node | "value" => safe}
    end
  end

  defp redact_node(node, _field_value, visible) do
    # The marks themselves are blanked as the walk reaches them.
    if Enum.all?(ValueRefs.valueref_marks(node), &mark_visible?(&1, visible)),
      do: node,
      else: blank_text(node)
  end

  defp node_visible?(node, visible), do: member?(ValueRefs.node_pair(node), visible)
  defp mark_visible?(mark, visible), do: member?(ValueRefs.mark_pair(mark), visible)

  defp member?(nil, _visible), do: false
  defp member?(pair, visible), do: MapSet.member?(visible, pair)

  # A node keeps its pinned value at the top level. Any `attrs` copy goes too.
  defp blank_node(node) do
    node
    |> Map.drop(~w(children content text value))
    |> Map.put("fallback", "")
    |> blank_attrs_fallback()
  end

  defp blank_attrs_fallback(%{"attrs" => %{"fallback" => _} = attrs} = node),
    do: %{node | "attrs" => %{attrs | "fallback" => ""}}

  defp blank_attrs_fallback(node), do: node

  defp blank_text(node) do
    Enum.reduce(~w(text value), node, fn key, acc ->
      if Map.has_key?(acc, key), do: %{acc | key => ""}, else: acc
    end)
  end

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
