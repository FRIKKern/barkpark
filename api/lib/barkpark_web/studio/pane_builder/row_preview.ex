defmodule BarkparkWeb.Studio.PaneBuilder.RowPreview do
  @moduledoc false

  alias Barkpark.Content.PreviewText

  # A declared list_preview meta spec WINS; only spec-less docs (block docs —
  # paper/sheet/form — declare none) read the write-time manifest description.
  # Identical priority to the Go TUI's `rowMeta` (listpreview_render_test.go
  # pins it there; pane_builder_test.exs pins it here).
  def row_meta(doc, nil), do: manifest_description(doc)
  def row_meta(doc, spec), do: preview_value(doc, spec)

  # The OG description off a doc's write-time preview manifest, or nil when the
  # doc carries no manifest (task/ticket/classic docs) or an empty description.
  # The manifest is `content["preview"]`, a string-keyed map (Barkpark.Preview).
  defp manifest_description(doc) do
    with %{} = content <- Map.get(doc, :content),
         %{"description" => desc} when is_binary(desc) <- Map.get(content, "preview"),
         trimmed when trimmed != "" <- String.trim(desc) do
      trimmed
    else
      _ -> nil
    end
  end

  def schema_list_preview(nil), do: %{}

  def schema_list_preview(schema) do
    case Map.get(schema, :list_preview) || Map.get(schema, "list_preview") do
      m when is_map(m) -> m
      _ -> %{}
    end
  end

  # The ids a preview reads for a reference target, first found wins. The
  # desk's drafts perspective asks for the draft first (J23). At
  # `?perspective=published` only the published version counts, as the
  # TanStack Studio's `publishedListQuery`: a target never published is
  # missing, not its draft (task-dc7869e8f689d9cc). Otherwise published first.
  def target_keys(opts) do
    cond do
      opts[:perspective] == :published -> &[&1]
      opts[:prefer_draft_targets] -> &["drafts." <> &1, &1]
      true -> &[&1, "drafts." <> &1]
    end
  end

  def preview_value(_doc, nil), do: nil

  def preview_value(doc, field) when is_binary(field),
    do: format_preview(content_value(doc, field), "")

  def preview_value(doc, %{} = spec) do
    field = Map.get(spec, "field") || Map.get(spec, :field)
    prefix = Map.get(spec, "prefix") || Map.get(spec, :prefix) || ""

    if is_binary(field), do: format_preview(content_value(doc, field), prefix)
  end

  def preview_value(_doc, _spec), do: nil

  # A dotted `badge` / `meta` field walks into objects, the same way
  # `subtitle` paths do (task-86b6aa7ee423ecaf).
  defp content_value(doc, field), do: PreviewText.field_value(Map.get(doc, :content), field)

  # Only scalar values render; nil / "" / structured values are skipped
  # so a misdeclared field degrades to "no badge", never a crash.
  defp format_preview(nil, _prefix), do: nil
  defp format_preview("", _prefix), do: nil

  defp format_preview(value, prefix) when is_binary(value) or is_number(value),
    do: prefix <> to_string(value)

  defp format_preview(_value, _prefix), do: nil
end
