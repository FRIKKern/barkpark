defmodule Barkpark.Content.Papers.RecordedTitle do
  @moduledoc """
  Keep a Paper title written through the document API as its content title.

  Readers of a Paper without bindings see the save-rule title (content
  title, else first heading, else slug) when the stored column differs,
  because a stale column can hold once-hidden text
  (`Barkpark.Content.Papers.ReaderTitle`). A title a write sets or changes
  is the intended title, so it is kept as the content title and follows the
  save rule. An unchanged column is compared with the row it replaces, or
  the published Paper for a new draft, and is never recorded again: that
  would turn a stale copy into a recorded title.
  """

  alias Barkpark.Content.Papers.ReaderTitle

  @doc """
  Record `attrs["title"]` as the content title when the write sets or
  changes it. `base` returns the row the write replaces, or the published
  Paper, and is only called when needed.
  """
  def record(attrs, "paper", doc_id, base) when is_function(base, 0) do
    title = Map.get(attrs, "title")
    content = Map.get(attrs, "content") || %{}
    doc_id = Map.get(attrs, "doc_id") || doc_id

    cond do
      not is_binary(title) or String.trim(title) == "" or not is_map(content) ->
        attrs

      ReaderTitle.save_title(content, doc_id) in [nil, title] ->
        attrs

      ReaderTitle.bindings?(content) ->
        attrs

      intended?(title, base.()) ->
        Map.put(attrs, "content", Map.put(content, "title", title))

      true ->
        attrs
    end
  end

  def record(attrs, _type, _doc_id, _base), do: attrs

  defp intended?(_title, nil), do: true
  defp intended?(title, %{title: title, content: %{"title" => title}}), do: true
  defp intended?(title, %{title: previous}), do: previous != title
  defp intended?(_title, _base), do: true
end
