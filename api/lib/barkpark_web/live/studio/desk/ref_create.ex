defmodule BarkparkWeb.Studio.Desk.RefCreate do
  @moduledoc """
  A reference field's Create (J22), the TanStack Studio's (`onCreate` in
  `app/src/components/RefInput.tsx`): a new document of the field's type,
  opened in the pane after the field's, its title started from the text in
  the field's search.

  The picker sends the desk's own `new-document` (`bp-reference-picker`'s
  Create and "Create…"), with the field's path (`ref-path`) and the search
  text (`ref-title`). The new document is the one Create new opens
  (`Desk.NewDoc`): it exists only in the page until its first edit. Its pane
  names the field, `;<uuid>,type=<type>,parentRefPath=<field>,template=<id>`,
  as TanStack's URL does.

  The text becomes the title field the type's list preview names, else
  `title`, else `name`, when the type has that field and the new document
  left it empty. Only the page that pressed Create holds the text, for that
  one new document: a reload opens it without.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.Studio.StudioLive.Shared

  @path ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/
  @longest 1000

  @doc """
  The new document Create new opens (`next`), for a press of a reference
  field's Create: its pane names the field, and the page keeps the search
  text for it. Any other press, or a path that is no field name, as it was.
  """
  @spec attach(map(), map(), Phoenix.LiveView.Socket.t()) :: {map(), Phoenix.LiveView.Socket.t()}
  def attach(%{kind: :doc, id: id} = next, %{"ref-path" => path} = params, socket)
      when is_binary(path) do
    if Regex.match?(@path, path) do
      title = params["ref-title"]

      title =
        if is_binary(title), do: title |> String.trim() |> String.slice(0, @longest), else: ""

      socket = assign(socket, :desk_ref_title, if(title != "", do: {id, title}))
      {Map.put(next, :parent_ref_path, path), socket}
    else
      {next, socket}
    end
  end

  def attach(next, _params, socket), do: {next, socket}

  @doc """
  The new document the editor is loading (`desk_new`, `NewDoc.prepare/1`),
  with the kept search text as its title when it is the one Create opened.
  """
  @spec seed(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def seed(
        %{
          assigns: %{
            desk_new: %{id: id, type: type, content: content} = new,
            desk_ref_title: {id, title}
          }
        } = socket
      ) do
    with {:ok, schema} <-
           Content.resolve_schema(type, socket.assigns.dataset, Shared.hook_opts(socket)),
         field when is_binary(field) <- title_field(schema),
         empty when empty in [nil, ""] <- content[field] do
      assign(socket, :desk_new, %{new | content: Map.put(content, field, title)})
    else
      _ -> socket
    end
  end

  def seed(socket), do: socket

  # TanStack's `titleField`: the list preview's title, else `title`, else
  # `name`; here only a text field the type has.
  defp title_field(schema) do
    names =
      for %{"name" => name, "type" => t} <- Map.get(schema, :fields) || [],
          t in ~w(string text),
          do: name

    Enum.find([TitleDerivation.preview_title_field(schema), "title", "name"], &(&1 in names))
  end
end
