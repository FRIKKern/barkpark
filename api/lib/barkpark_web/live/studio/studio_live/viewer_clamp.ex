defmodule BarkparkWeb.Studio.StudioLive.ViewerClamp do
  @moduledoc """
  The editor clamp for a non-editing viewer (task-df2ea2e004ff4caf), and
  every other form the Studio draws from a stored version.

  A stored `%Document{}` (or revision) carries every field, private ones
  included, and `Content.doc_to_form/2` keeps them all. A socket the write
  tier denies (`Shared.Paper.write_denied?/1`: a share reader, a read-only
  seat) is a viewer: its document goes through the one field-visibility
  chokepoint (`Envelope.redact/4`) before a form is derived from it. A
  write-capable socket keeps the raw read, because an editor's form must
  hold every field it will save back.

  Three forms are drawn this way:

    * the Studio's editor (`Shared.rebuild_panes/1`, `editor/2`);
    * the desk's published view (`Desk.PublishedView`, `doc/3`);
    * an old revision on the desk (`Desk.RevisionView`, `doc/3`).

  A desk pane's read and a hover's read-ahead (`Desk.PaneComponent.read/5`)
  run outside the socket's process, so they take `viewer/1`'s answer
  instead (task-27aec1c173c4e45d).

  The two desk views are read-only, but a viewer who reaches them (a seat
  cut to read-only while the desk is open) must not read more there than
  the editor shows it (task-1c01f91f5bf0c446).
  """

  alias Barkpark.Content
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper

  @doc """
  The editor map (`%{doc, schema, form, …}`) with its document and form
  redacted for a viewer; unchanged for a write-capable socket.
  """
  def editor(%{doc: %{} = doc} = editor, socket) do
    if Paper.write_denied?(socket) do
      schema = editor[:schema]
      doc = redact(doc, schema, socket)
      %{editor | doc: doc, form: (schema && Content.doc_to_form(doc, schema)) || %{}}
    else
      editor
    end
  end

  def editor(editor, _socket), do: editor

  @doc """
  A stored version (`%{content: map}`) to draw with `schema`: its content
  redacted for a viewer, unchanged for a write-capable socket.
  """
  def doc(%{} = doc, schema, socket) do
    if Paper.write_denied?(socket), do: redact(doc, schema, socket), else: doc
  end

  @doc """
  Who a read outside the socket's process redacts for (a desk pane's read,
  a hover's read-ahead): `nil` for a write-capable socket, else the viewer's
  caller context, for `for_viewer/3`. Asked when the read is started.
  """
  def viewer(socket) do
    if Paper.write_denied?(socket), do: Content.CallerContext.from_conn(socket)
  end

  @doc "A stored version redacted for `viewer/1`'s answer; unchanged for `nil`."
  def for_viewer(doc, _schema, nil), do: doc

  def for_viewer(%{} = doc, schema, %Content.CallerContext{} = viewer) do
    content =
      Content.Envelope.redact(doc.content || %{}, schema, viewer, Map.get(doc, :owner_id))

    %{doc | content: content}
  end

  defp redact(doc, schema, socket),
    do: for_viewer(doc, schema, Content.CallerContext.from_conn(socket))
end
