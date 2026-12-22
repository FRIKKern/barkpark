defmodule BarkparkWeb.Studio.StudioLive.HtmlTexts do
  @moduledoc """
  The rich texts of the open document that are stored as an HTML string
  (task-17e71e1567aa0ab3), on the editor's socket.

  `drawn/2` keeps the editor's schema in step with the stored document: which
  of them are drawn as a long text (`EditorSchema.html_texts/3`). It is asked
  when a document is loaded, after this tab's save and when another editor's
  save is taken in, so once for each.

  `made/3` and `still_drawn/2`: a string that can be blocks is drawn in the rich
  text editor and becomes blocks at the first save of any field. The page is
  not drawn again for that, and goes on posting the string for a text nobody
  typed in. Read as an edit of the blocks, a line end in the string became a
  line break in the text.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content.HtmlString
  alias BarkparkWeb.Studio.EditorSchema
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @doc "The socket with the editor's schema for `content`, the newest stored one."
  def drawn(socket, content) do
    unsaved = socket.assigns[:editor_unsaved_keys] || MapSet.new()
    schema = EditorSchema.html_texts(socket.assigns[:editor_schema], content, unsaved)
    assign(socket, :editor_schema, schema)
  end

  @doc "Remembers each top-level string of `was` that `now`, what this tab's save stored, holds as blocks."
  def made(socket, %{} = was, %{} = now) do
    strings =
      for %{"type" => "richText", "name" => name} <- fields(socket.assigns[:editor_schema]),
          is_binary(was[name]) and is_list(now[name]),
          into: %{},
          do: {name, was[name]}

    if strings == %{},
      do: socket,
      else:
        assign(
          socket,
          :editor_html_made,
          {PostIdentity.of(socket), Map.merge(all(socket), strings)}
        )
  end

  def made(socket, _was, _now), do: socket

  @doc "The fields of the post `raw` that hold only such a string: untouched."
  def still_drawn(socket, raw) do
    for {name, string} <- all(socket),
        is_binary(raw[name]) and HtmlString.same?(raw[name], string),
        do: name
  end

  defp all(socket) do
    case socket.assigns[:editor_html_made] do
      {doc, %{} = strings} when not is_nil(doc) ->
        if doc == PostIdentity.of(socket), do: strings, else: %{}

      _ ->
        %{}
    end
  end

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []
end
