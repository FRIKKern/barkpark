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
    * an old revision on the desk (`Desk.RevisionView`, `doc/3`);
    * another writer's save taken into the open editor
      (`Handlers.Lifecycle.doc_updated/2`, `doc/3`);
    * the document read anew for Beta blocks (`Shared.Paper.sync_editor_blocks/2`,
      `doc/3`), which the mode switch calls before it checks Beta is allowed.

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

  def doc(doc, _schema, _socket), do: doc

  defp redact(doc, schema, socket) do
    content =
      Content.Envelope.redact(
        Map.get(doc, :content) || %{},
        schema,
        Content.CallerContext.from_conn(socket),
        Map.get(doc, :owner_id)
      )

    Map.put(doc, :content, content)
  end
end
