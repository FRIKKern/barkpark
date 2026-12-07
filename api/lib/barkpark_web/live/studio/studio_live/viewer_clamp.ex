defmodule BarkparkWeb.Studio.StudioLive.ViewerClamp do
  @moduledoc """
  The editor clamp for a non-editing viewer (task-df2ea2e004ff4caf), and
  every other form the Studio draws from a stored version.

  A stored `%Document{}` (or revision) carries every field, private ones
  included, and `Content.doc_to_form/2` keeps them all. A socket that is
  not write-capable (`Caps.write_capable?/2`: a share reader, a read-only
  seat) is a viewer: its document goes through the one field-visibility
  chokepoint (`Envelope.redact/4`) before a form is derived from it. A
  write-capable socket keeps the raw read, because an editor's form must
  hold every field it will save back.

  The leave question (`LeaveScope.moved?/1`) does not make a writer a
  viewer. `Shared.Paper.write_denied?/1` is true under it too, but it is a
  hold on a writer's saves: a form redacted under it was saved after Stay,
  and the save deleted the private fields from the stored document.

  Six views are drawn this way:

    * the Studio's editor (`Shared.rebuild_panes/1`, `editor/2`);
    * the desk's published view (`Desk.PublishedView`, `doc/3`);
    * an old revision on the desk (`Desk.RevisionView`, `doc/3`);
    * the desk's Review changes diff (`Desk.ReviewChanges`, `docs/3`): the
      draft, the published version and old revisions (task-a22c68296c66f720);
    * another writer's save taken into the open editor
      (`Handlers.Lifecycle.doc_updated/2`, `doc/3`);
    * the document read anew for Beta blocks (`Shared.Paper.sync_editor_blocks/2`,
      `doc/3`), which the mode switch calls before it checks Beta is allowed.

  A desk pane's read and a hover's read-ahead (`Desk.PaneComponent.read/5`)
  run outside the socket's process, so they take `viewer/1`'s answer
  instead (task-27aec1c173c4e45d).

  The desk views are read-only, but a viewer who reaches them (a seat
  cut to read-only while the desk is open) must not read more there than
  the editor shows it (task-1c01f91f5bf0c446).
  """

  alias Barkpark.Content
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.Studio.Caps

  @doc """
  The editor map (`%{doc, schema, form, …}`) with its document and form
  redacted for a viewer; unchanged for a write-capable socket.
  """
  def editor(%{doc: %{} = doc} = editor, socket) do
    if viewer?(socket) do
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
    if viewer?(socket), do: redact(doc, schema, socket), else: doc
  end

  def doc(doc, _schema, _socket), do: doc

  @doc """
  `doc/3` over several stored versions with one viewer check; a `nil`
  (no published version) stays `nil`.
  """
  def docs(docs, schema, socket) when is_list(docs) do
    if viewer?(socket),
      do: Enum.map(docs, &(&1 && redact(&1, schema, socket))),
      else: docs
  end

  @doc """
  Who a read outside the socket's process redacts for (a desk pane's read,
  a hover's read-ahead): `nil` for a write-capable socket, else the viewer's
  caller context (`context/1`), for `for_viewer/3`. Asked when the read is
  started.
  """
  def viewer(socket) do
    if viewer?(socket), do: context(socket)
  end

  @doc """
  The caller context a viewer's document is redacted for: the socket's own
  (`CallerContext.from_conn/1`), with admin visibility withdrawn
  (`CallerContext.without_admin/1`).

  The socket is a viewer because its seat in the workspace it is on does
  not write (`Caps.write_capable?/2`), and a seat that does not write is
  not an admin's. `from_conn/1` grades a service token by its `admin`
  permission alone, apart from that seat, so a token holding `admin` on a
  read-only seat came back `is_admin: true` and `Envelope.redact/4` skipped
  it whole (#35937 round 3).
  """
  def context(socket),
    do: socket |> Content.CallerContext.from_conn() |> Content.CallerContext.without_admin()

  @doc """
  A stored version redacted for `viewer/1`'s answer; unchanged for `nil`.

  Its `title` column goes too when it may be a copy of a field the viewer
  cannot read: for a type with no `title` field, the writer copies the
  `list_preview.title` field's value into it (`TitleDerivation`). It is then
  derived again from the redacted content, so the pane's header and the
  document a hover hands to the editor name it only by what the viewer may
  read (#35937 round 3).
  """
  def for_viewer(doc, _schema, nil), do: doc

  def for_viewer(%{} = doc, schema, %Content.CallerContext{} = viewer) do
    raw = Map.get(doc, :content) || %{}
    content = Content.Envelope.redact(raw, schema, viewer, Map.get(doc, :owner_id))

    doc
    |> Map.put(:content, content)
    |> clamp_title(raw, schema, viewer)
  end

  # The title is kept only when its preview source is one the viewer reads,
  # and reads as it is stored. Else it is derived from what the viewer reads
  # (nil when the source is hidden), as an unnamed document's is.
  defp clamp_title(%{content: content} = doc, raw, schema, viewer) do
    with true <- Map.has_key?(doc, :title),
         nil <- TitleDerivation.title_field(schema),
         field when is_binary(field) <- TitleDerivation.preview_title_field(schema),
         false <- source_readable?(field, raw, content, schema, viewer) do
      Map.put(doc, :title, TitleDerivation.preview_title(%{content: content}, schema))
    else
      _ -> doc
    end
  end

  defp source_readable?(field, raw, content, schema, viewer) do
    Content.Envelope.field_readable?(schema, field, viewer) and
      TitleDerivation.preview_title(%{content: raw}, schema) ==
        TitleDerivation.preview_title(%{content: content}, schema)
  end

  # Not write-capable, read fresh (`Caps.derive/1`); the leave hold is not asked.
  defp viewer?(socket), do: not Caps.write_capable?(socket.assigns, Caps.derive(socket))

  defp redact(doc, schema, socket), do: for_viewer(doc, schema, context(socket))
end
