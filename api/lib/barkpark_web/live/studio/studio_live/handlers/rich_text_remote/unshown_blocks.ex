defmodule BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.UnshownBlocks do
  @moduledoc """
  A block the page never showed is not one the person took out
  (task-b053fb1c828b5f2c).

  A post that only lacks a custom block or an empty paragraph the stored
  value holds is saved as its removal (`Forms.takes_out_only?/3`). The post
  of a page that was drawn without the block looks the same: another editor
  added it since, or the page holds an older text. Losing that block is worse
  than keeping one the person removed, so the removal is saved only when this
  socket knows what the page showed (`RichTextRemote.UnderLock`, whose value
  the save then merges the post from):

    * a top-level text: the digest the page reports is the stored value's or
      one this socket logged for the field (`TextConfirmed.draw_known?/4`);
    * a text in an object or a row: the post names the number or the draw it
      was typed on;
    * a held text: the view the page shows holds every such block of the
      stored value.

  Else the post is read as the value the editor drew, and the block stays.
  A post with any other change is read as before.
  """

  alias Barkpark.Content.Forms
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @doc """
  `posted` (the save's fields, rich texts as the page's HTML) with each post
  that only takes out a block the page is not known to have shown put back to
  what the editor draws for `doc`.
  """
  def keep(posted, socket, %{content: %{} = content}, schema) do
    Forms.map_rich_text(posted, content, schema, fn path, field, html, stored ->
      if Forms.takes_out_only?(field, html, stored) and not shown?(socket, path, stored),
        do: PortableText.to_html(stored),
        else: html
    end)
  end

  def keep(posted, _socket, _doc, _schema), do: posted

  defp shown?(socket, path, stored) do
    texts = socket.assigns[:editor_rt_under_lock] || %{}

    case Enum.find(texts, fn {_name, {at, _was, _page}} -> at == path end) do
      nil ->
        false

      {_name, {_path, :unknown, _page}} ->
        false

      {name, {_path, was, _page}} ->
        case (socket.assigns[:editor_rt_held] || %{})[name] do
          %{view: view} -> holds_all?(view, stored)
          nil -> match?([_, _ | _], path) or draw_known?(socket, name, was)
        end
    end
  end

  defp draw_known?(socket, name, was),
    do: TextConfirmed.draw_known?(socket, name, was, socket.assigns[:editor_page_seen])

  # Each custom block and empty paragraph of `stored` that a post without
  # the stored blocks cannot name is in `view`.
  defp holds_all?(view, stored) when is_list(view) and is_list(stored) do
    held = MapSet.new(view, &Map.get(&1, "_key"))

    Enum.all?(stored, fn block ->
      PortableText.outline(PortableText.to_html([block])) == [:text] or
        MapSet.member?(held, block["_key"])
    end)
  end

  defp holds_all?(_view, _stored), do: false
end
