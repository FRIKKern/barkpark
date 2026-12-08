defmodule BarkparkWeb.Studio.Desk.PublishedCanvas do
  @moduledoc """
  The published perspective (`PublishedView`) for a paper and a sheet
  (task-3bab191d692cff29), as the TanStack Studio draws every type at
  `?perspective=published`: the published version, read-only.

  A paper's canvas and a sheet's grid are their own editors: LiveComponents
  whose events never pass the page's guard (`PublishedView.refuses?/2`). So
  the published view does not lock them; it draws something else in their
  place, and the live editors are not mounted at all:

  - a paper: the published version's reader HTML (`Content.Papers.reader_html/3`,
    the one the public reader serves, read in the page's scope), with no
    editor hook;
  - a sheet: the grid over the published version with no write capability
    and no live session (`SheetGrid`'s `write_capable: false`,
    `live_session: false`), so no draft byte reaches it and nothing in it
    writes. Its id differs from the live grid's, so a switch of perspective
    mounts a new grid either way. The id also carries the published rev: the
    grid keeps the content it mounted with, so a new publish (read again on
    the desk's refresh) mounts a new grid.

  A document with no published version says "Not published" in their place.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.PublishedView

  @kinds [:paper, :sheet]

  @doc "The editor kinds drawn here, not as the form."
  def kinds, do: @kinds

  @doc "Whether the published view is drawn here, in a paper's or sheet's place."
  def shown?(assigns), do: assigns[:editor_view] in @kinds and PublishedView.shown?(assigns)

  @doc """
  The published view's read (`PublishedView`) with what a paper draws: its
  reader HTML, rendered once per read. Other kinds pass through.

  The HTML is drawn from `stored`, the published row as stored, never from
  the view's `doc`: a viewer's `doc` is redacted (`ViewerClamp`), and
  `reader_html/3` can write the row's cache back (task-4b46da22ae81bc7e), so
  a redacted doc would be stored without its private fields. The reader
  applies its own visibility to what it draws.
  """
  def with_html(view, stored, socket)

  def with_html(
        %{published?: true} = view,
        %{} = stored,
        %{assigns: %{editor_view: :paper}} = socket
      ) do
    html =
      case Content.Papers.reader_html(
             stored,
             socket.assigns.dataset,
             ScopeHelpers.scope_opts(socket)
           ) do
        {:ok, html} -> html
        {:error, _reason} -> ""
      end

    Map.put(view, :html, html)
  end

  def with_html(view, _stored, _socket), do: view

  attr :view, :map, required: true, doc: "`desk_published_view`"
  attr :kind, :atom, required: true, doc: "`:paper` or `:sheet`"
  attr :dataset, :string, required: true
  attr :user_id, :any, default: nil

  @doc "The published paper or sheet, read-only."
  def view(%{view: %{published?: false}} = assigns) do
    ~H"""
    <p class="dk-note" data-desk-published-none>
      {gettext("Not published")}
    </p>
    """
  end

  def view(%{kind: :paper} = assigns) do
    ~H"""
    <article
      id={"desk-published-paper-#{Content.published_id(@view.doc.doc_id)}"}
      class="dk-published-paper"
      data-desk-published-paper
      style={Barkpark.PortableDoc.HtmlSanitizer.contain()}
    >
      {Phoenix.HTML.raw(@view[:html] || "")}
    </article>
    """
  end

  def view(%{kind: :sheet} = assigns) do
    ~H"""
    <.live_component
      module={BarkparkWeb.Studio.SheetGrid}
      id={"sheet-grid-published-#{Content.published_id(@view.doc.doc_id)}-#{@view.doc.rev}"}
      doc={@view.doc}
      dataset={@dataset}
      is_draft={false}
      write_capable={false}
      live_session={false}
      chrome={:studio}
      user_id={@user_id}
    />
    """
  end
end
