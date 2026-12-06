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

  Four views are drawn this way:

    * the Studio's editor (`Shared.rebuild_panes/1`, `editor/2`);
    * the desk's published view (`Desk.PublishedView`, `doc/3`);
    * an old revision on the desk (`Desk.RevisionView`, `doc/3`);
    * the desk's Review changes diff (`Desk.ReviewChanges`, `docs/3`): the
      draft, the published version and old revisions (task-a22c68296c66f720).

  The desk views are read-only, but a viewer who reaches them (a seat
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
  `doc/3` over several stored versions with one viewer check; a `nil`
  (no published version) stays `nil`.
  """
  def docs(docs, schema, socket) when is_list(docs) do
    if Paper.write_denied?(socket),
      do: Enum.map(docs, &(&1 && redact(&1, schema, socket))),
      else: docs
  end

  defp redact(doc, schema, socket) do
    content =
      Content.Envelope.redact(
        doc.content || %{},
        schema,
        Content.CallerContext.from_conn(socket),
        Map.get(doc, :owner_id)
      )

    %{doc | content: content}
  end
end
