defmodule Barkpark.Content.Papers.RecordedTitle do
  @moduledoc """
  Keep a Paper title written through the document API as its content title.

  Readers of a Paper without bindings see the save-rule title (content
  title, else first heading, else slug) when the stored column differs,
  because a stale column can hold once-hidden text
  (`Barkpark.Content.Papers.ReaderTitle`). A title a write sets or changes
  is the intended title, so it is kept as the content title and follows the
  save rule. Never recorded:

    * an unchanged column, compared with the row the write replaces or the
      published Paper for a new draft: that would turn a stale copy into a
      recorded title;
    * a restore or import (`restore`, `restore_revision`), which carries a
      stored title as it was, not one the writer chose;
    * a template Paper, whose locked title block is its title;
    * a Paper with bindings, which keeps the binding checks.

  Clearing the title also clears the copy recorded here.
  """

  alias Barkpark.Content.Papers.{ReaderTitle, Template}

  @doc """
  Record `attrs["title"]` as the content title when the write sets or
  changes it. `base` returns the row the write replaces, or the published
  Paper, and is only called when needed.
  """
  def record(attrs, "paper", doc_id, opts, base) when is_function(base, 0) do
    title = Map.get(attrs, "title")
    content = Map.get(attrs, "content") || %{}
    doc_id = Map.get(attrs, "doc_id") || doc_id

    cond do
      opts[:restore] == true or opts[:restore_revision] == true or not is_map(content) ->
        attrs

      ReaderTitle.bindings?(content) ->
        attrs

      not is_binary(title) or String.trim(title) == "" ->
        clear(attrs, content, base.())

      Template.derive_title(%{}, content["blocks"])["title"] != nil ->
        attrs

      ReaderTitle.save_title(content, doc_id) in [nil, title] ->
        attrs

      intended?(title, base.()) ->
        Map.put(attrs, "content", recorded(content, title))

      true ->
        attrs
    end
  end

  def record(attrs, _type, _doc_id, _opts, _base), do: attrs

  @doc """
  The title a copy of `doc` starts from: the title readers of the source
  see. A stale column on a Paper without bindings is not copied.
  """
  def source_title(doc, "paper") do
    title = Map.get(doc, :title)
    content = Map.get(doc, :content)
    row = %{title: title, content: content, doc_id: Map.get(doc, :doc_id)}

    if not is_binary(title) or ReaderTitle.bindings?(content) or ReaderTitle.saved_title?(row),
      do: title,
      else: ReaderTitle.save_title(content, row.doc_id) || title
  end

  def source_title(doc, _type), do: Map.get(doc, :title)

  # The preview was projected from the previous content title, so its title
  # copies follow the new one too. An image's own alt text stays.
  defp recorded(content, title) do
    alts = ReaderTitle.image_alts(content["blocks"])

    content =
      case content do
        %{"preview" => %{} = preview} ->
          preview =
            case preview do
              %{"title" => _} -> Map.put(preview, "title", title)
              _ -> preview
            end

          preview =
            case preview do
              %{"image" => %{"alt" => alt} = image} when is_binary(alt) ->
                if alt in alts,
                  do: preview,
                  else: Map.put(preview, "image", Map.put(image, "alt", title))

              _ ->
                preview
            end

          Map.put(content, "preview", preview)

        _ ->
          content
      end

    Map.put(content, "title", title)
  end

  defp clear(attrs, %{"title" => old} = content, %{title: old, content: %{"title" => old}}),
    do: Map.put(attrs, "content", Map.delete(content, "title"))

  defp clear(attrs, _content, _base), do: attrs

  defp intended?(_title, nil), do: true
  defp intended?(title, %{title: title, content: %{"title" => title}}), do: true
  defp intended?(title, %{title: previous}), do: previous != title
  defp intended?(_title, _base), do: true
end
