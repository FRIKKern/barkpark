defmodule BarkparkWeb.Studio.Desk.RevisionView do
  @moduledoc """
  An old revision of the document in the desk's edit pane, shown read-only
  in the form's place, as the TanStack Studio shows one (`DocumentPane.tsx`,
  `RevisionFooter`): the pane's URL names it (`rev=<id>`, which the History
  inspector's rows put there, `HistoryPanel`), so the deep URL survives a
  reload.

  - The form is the Studio's own, drawn from the revision's title and
    content in a disabled fieldset: nothing in it can be typed in or
    pressed. Every field is drawn locked (`FieldLock`'s display): a text
    field keeps its input, read-only, and any other field shows its value
    with no widget. So no rich text, reference or block canvas is mounted
    for the revision. Such a widget is `phx-update="ignore"`, so one mounted
    here would carry the revision's value into the live form after it
    (or the live value into this one). The editor keeps the document as it
    is now.
  - While a revision is shown, the page takes only the events that cannot
    write the open document (`refuses?/2`): a form post, a field's press, a
    document action or a plugin's event is dropped (`EditorHost`). The
    header menu keeps only what opens or links (`menu/2`), so neither it nor
    its keys (Ctrl+Alt+P, Ctrl+Alt+D) can publish, discard or delete.
  - The footer says when the revision is from and offers "Revert to
    revision". It asks first ("Are you sure you want to restore this
    document?"); Confirm sends the Studio's own `restore-revision`, which
    writes the revision back as the draft through `PostIdentity.pressed/3`
    and the Studio's own check that the revision is the open document's
    (`Handlers.History`). Once it is written the URL drops `rev`. Confirm
    gives the focus to the header's "…" button, since the footer it sits in
    goes with the revision.
  - A revision that is not the open document's, or that cannot be read,
    is not shown: the pane says so, as TanStack's does.
  - A viewer the write tier denies sees the revision redacted, as the
    editor shows it the draft (`ViewerClamp`).
  - Only a document the form edits shows one. A sheet's grid and a paper's
    canvas are their own editors (LiveComponents, whose events never pass
    the page's guard): for those the revision is not shown, and the pane's
    note says so over the live editor: Classic Studio's History restores one.

  The deleted document's "Restore most recent revision" (J32) is here too:
  `latest/1` reads the newest revision that is the document itself, and
  its button sends the same `restore-revision`.

  `EditorHost` owns the `desk_revision` assign: `nil` when the URL names no
  revision, `%{id: id, missing: true}` for one that is not shown, else
  `%{id: id, at: at, doc: doc, form: form}`; and `desk_gone_latest`, the id
  the deleted document's restore writes back, or `nil`.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  require Logger

  alias Phoenix.LiveView.JS

  alias Barkpark.Content
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.HistoryPanel
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @doc """
  Reads the revision the last pane names, when it is the edited document;
  `nil` when the URL names none, the document itself was not found, or the
  form is not its editor (a sheet, a paper). The one already read is kept.
  """
  def load(socket) do
    was_shown? = shown?(socket.assigns)
    was_read? = socket.assigns[:desk_revision] != nil
    socket = read_named(socket)

    cond do
      was_shown? and not shown?(socket.assigns) -> left(socket)
      not was_read? and socket.assigns[:desk_revision] != nil -> close_dialogs(socket)
      true -> socket
    end
  end

  @doc """
  The live form's dialogs (an item's, Discard, a schema action's), closed as
  a read-only view is entered. Same-document navigation keeps the socket, so
  a dialog only hidden while the view is drawn would open again over the
  live form on the way back (#26980).
  """
  def close_dialogs(socket),
    do: assign(socket, object_dialog: nil, show_discard: false, confirm_modal: nil)

  # The live form is drawn again where the revision's was (#26994). While
  # the revision was shown, another editor's save was told to the page, but
  # its locked field did not show it, so the page kept the number of the
  # value before (bp-array-focus.js `recordSeen`): the next edit would be
  # merged from that and bring the other's words back. The page is told the
  # live form's values with fresh numbers, which each field now shows.
  defp left(socket),
    do: socket |> assign(:editor_text_born, nil) |> RemoteValues.born()

  defp read_named(%{assigns: %{editing: {dataset, type, id}, chain: [_ | _] = chain}} = socket) do
    rev = List.last(chain)[:rev]
    found? = is_map(socket.assigns[:editor_doc])
    form? = form_editor?(socket.assigns)

    cond do
      # No revision named, no document found, or a sheet/paper whose own editor
      # cannot be replaced by a locked form (`PaneComponent.left_out/1`).
      not is_binary(rev) or not found? or not form? ->
        assign(socket, :desk_revision, nil)

      true ->
        viewer = ViewerClamp.revision_viewer(socket, type)
        key = {dataset, type, id, rev, viewer}

        case socket.assigns[:desk_revision] do
          %{key: ^key} ->
            socket

          _ ->
            assign(socket, :desk_revision, read(socket, key, rev, dataset, type, id, viewer))
        end
    end
  end

  defp read_named(socket), do: assign(socket, :desk_revision, nil)

  @doc "`load/1` only while a revision is shown, for every answer the editor gives."
  def follow(%{assigns: %{desk_revision: %{}}} = socket), do: load(socket)
  def follow(socket), do: socket

  defp read(socket, key, rev_id, dataset, type, id, viewer) do
    with {:ok, rev} <- Content.get_revision(rev_id, dataset, ScopeHelpers.scope_opts(socket)),
         true <-
           rev.type == type and Content.published_id(rev.doc_id) == Content.published_id(id),
         %{} = doc <- socket.assigns[:editor_doc] do
      schema = socket.assigns[:editor_schema]
      rev = ViewerClamp.revision_for_viewer(rev, schema, viewer)
      shown = %{doc | title: rev.title, content: rev.content || %{}}

      %{
        key: key,
        id: rev_id,
        at: rev.inserted_at,
        doc: shown,
        form: Content.doc_to_form(shown, schema)
      }
    else
      _ -> %{key: key, id: rev_id, missing: true}
    end
  end

  @doc "Whether the open document's editor is the form (not a sheet, a paper or a graph)."
  def form_editor?(assigns), do: assigns[:editor_view] in [nil, :form]

  @doc "Whether the pane shows an old revision in the form's place."
  def shown?(assigns), do: match?(%{form: _}, assigns[:desk_revision])

  @doc "Whether the URL names a revision that is not shown."
  def missing?(assigns), do: match?(%{missing: true}, assigns[:desk_revision])

  @doc """
  Re-clamps a cached `desk_revision` assign through `viewer` when the desk
  transitions to a restricted viewer so no writer-era private revision values
  remain cached or renderable.
  """
  def clamp_for_viewer(
        %{doc: %{} = doc} = rev,
        schema,
        %Barkpark.Content.CallerContext{} = viewer
      ) do
    clamped = ViewerClamp.revision_for_viewer(doc, schema, viewer)
    rev = %{rev | doc: clamped, form: Content.doc_to_form(clamped, schema)}

    case rev[:key] do
      {dataset, type, id, rev_id, _old_viewer} ->
        %{rev | key: {dataset, type, id, rev_id, viewer}}

      _ ->
        rev
    end
  end

  def clamp_for_viewer(rev, _schema, _viewer), do: rev

  @doc """
  The page's assigns for drawing the Studio's form over the revision: its
  values, no findings, no change bars, the classic form with every field
  and no dialog.
  """
  def shell_assigns(%{desk_revision: %{doc: doc, form: form}} = assigns) do
    schema = assigns[:editor_schema]

    {doc, form} =
      case assigns[:desk_viewer] do
        %Barkpark.Content.CallerContext{} = viewer ->
          clamped = ViewerClamp.revision_for_viewer(doc, schema, viewer)
          {clamped, Content.doc_to_form(clamped, schema)}

        _ ->
          {doc, form}
      end

    assigns
    |> assign(
      editor_doc: doc,
      editor_form: form,
      editor_schema: locked(schema),
      editor_mode: :classic,
      validation_errors: %{},
      validation_warnings: %{},
      cross_violations: [],
      show_delete: false,
      show_unpublish_guard: false,
      object_dialog: nil,
      desk_changes: nil
    )
    |> HistoryPanel.waiting()
  end

  @text_types ~w(string text url email slug number)

  @doc """
  The schema with every field as `FieldLock` draws one its condition locks:
  a text field keeps its input (`readonly`), any other is display-only. The
  published view draws its form the same way (`PublishedView`).
  """
  def locked(%{fields: fields} = schema) when is_list(fields),
    do: %{schema | fields: Enum.map(fields, &lock/1)}

  def locked(schema), do: schema

  defp lock(%{"type" => type} = field),
    do: Map.merge(field, %{"lockedByRule" => true, "readOnly" => type not in @text_types})

  defp lock(field), do: field

  # The page's events that write nothing of the open document. While a
  # revision is shown every other event is refused: the revision's own
  # Restore is the one write it offers.
  @reads ~w(select select-group select-view view-more select-desk switch-workspace
            switch-project switch-dataset toggle-create create-workspace create-project
            expand-pane desk-search desk-search-clear desk-list-more select-sort
            width-bucket show-profile close-profile preview-profile save-profile
            jump-to-user backlinks-refresh open-backlink view-graph node-clicked
            close-delete close-discard close-unpublish-guard close-confirm-modal
            close-history object-dialog-close
            close-secondary-picker close-secondary restore-revision)

  @doc "Whether `event` is refused because a revision is shown in the form's place."
  def refuses?(event, assigns), do: shown?(assigns) and event not in @reads

  @doc "The page's events that write nothing of the open document, and the revision's Restore."
  def reads, do: @reads

  # The header menu's items that send an event and write nothing: Copy
  # document copies the revision shown (`DocClip`).
  @menu_reads ~w(desk-doc-copy)

  @doc """
  The header menu's items while a revision is shown: only those that open
  something or link somewhere (History, Incoming references, the
  document's links), and Copy document. An item that sends the Studio an
  event that writes (Publish, Discard draft, Duplicate, Delete, Paste
  document, a schema action) is left out, as TanStack's revision view has
  none.
  """
  def menu(items, assigns) do
    if shown?(assigns),
      do: Enum.reject(items, &(is_binary(&1.event) and &1.event not in @menu_reads)),
      else: items
  end

  @doc """
  After an event the Studio answered: a revert that wrote the revision back
  (the editor now holds a newer document) takes `rev` out of the URL.
  """
  def restored(socket, "restore-revision", before) do
    with %{desk_revision: %{id: _}, chain: chain, base: base} <- socket.assigns,
         true <- newer?(before, socket.assigns[:editor_doc]) do
      index = length(chain) - 1
      perspective = BarkparkWeb.Studio.Desk.Panes.perspective(socket.assigns[:desk_uri])

      Phoenix.LiveView.push_patch(socket,
        to: HistoryPanel.path(chain, index, base, perspective, %{rev: nil})
      )
    else
      _ -> socket
    end
  end

  def restored(socket, _event, _before), do: socket

  defp newer?(%{updated_at: a}, %{updated_at: b}), do: a != b
  defp newer?(_before, %{}), do: true
  defp newer?(_before, _after), do: false

  @doc """
  A `handle_info` hook step: on the desk's refresh tick (which follows every
  change it is told of), the newest revision of a deleted open document is
  read, for its restore; `nil` while it is not deleted.
  """
  def on_info(:desk_refresh, socket) do
    socket = assign(socket, :desk_gone_latest, latest(socket))
    if is_map(socket.assigns[:desk_revision]), do: load(socket), else: socket
  rescue
    # The database is out: the restore keeps what it had, the page stays up,
    # and the next tick reads again.
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "desk: latest revision for deleted document was not read again: #{Exception.message(error)}"
      )

      socket
  end

  def on_info(_message, socket), do: socket

  @doc "The newest revision of the deleted open document that is the document itself."
  def latest(%{assigns: %{editing: {dataset, type, id}} = assigns} = socket) do
    if LiveRefresh.gone?(assigns, type, id) do
      id
      |> Content.list_revisions(type, dataset, [limit: 10] ++ ScopeHelpers.scope_opts(socket))
      |> Enum.find_value(&(&1.action != "delete" && &1.id))
    end
  end

  def latest(_socket), do: nil

  attr :id, :string, required: true
  attr :revision, :map, required: true
  attr :menu_button, :string, required: true, doc: "the \"…\" button Confirm gives the focus to"

  attr :seen_rev, :string,
    default: nil,
    doc: "the open document's rev; Confirm sends it as `if_rev`"

  @doc "The footer while a revision is shown: when it is from, and its revert."
  def footer(assigns) do
    ~H"""
    <footer id={@id} class="dk-edit-footer doc-footer revision-footer" data-desk-revision-footer>
      <span id={"#{@id}-stamp"} class="save-state" role="status">
        <BarkparkWeb.Icons.desk_icon name="restore" size={21} />
        {gettext("Revision from")} <strong>{stamp(@revision.at)}</strong>
      </span>
      <div class="dk-revert">
        <button
          type="button"
          id={"#{@id}-revert"}
          class="dk-publish publish caution"
          popovertarget={"#{@id}-confirm"}
          style="anchor-name: --dk-revert"
        >
          <BarkparkWeb.Icons.desk_icon name="undo" size={21} />
          {gettext("Revert to revision")}
        </button>
        <div
          id={"#{@id}-confirm"}
          popover
          role="dialog"
          aria-label={gettext("Restore this document?")}
          class="dk-confirm dk-menu"
          style="position-anchor: --dk-revert; inset: auto; bottom: anchor(top); right: anchor(right); margin: 0 0 4px"
        >
          <p>{gettext("Are you sure you want to restore this document?")}</p>
          <div class="confirm-actions">
            <button
              type="button"
              class="btn"
              popovertarget={"#{@id}-confirm"}
              popovertargetaction="hide"
              autofocus
            >
              {gettext("Cancel")}
            </button>
            <button
              type="button"
              class="btn danger"
              phx-click={
                JS.push("restore-revision", value: revert_value(@revision.id, @seen_rev))
                |> JS.focus(to: ~s([id="#{@menu_button}"]))
              }
              popovertarget={"#{@id}-confirm"}
              popovertargetaction="hide"
              data-desk-revert-confirm
            >
              {gettext("Confirm")}
            </button>
          </div>
        </div>
      </div>
      <style>
        .dk [data-desk-revision-back] { display: none; }
        @media (max-width: 599px) {
          .dk [data-desk-revision-back] { display: inline-flex; align-items: center; align-self: flex-start; min-height: 44px; margin-left: 12px; padding: 4px; border: 0; background: none; font: inherit; font-size: 13px; font-weight: 500; color: var(--bark-base-foreground); cursor: pointer; }
        }
        .dk .revision-footer { margin: 4px; padding: 8px 8px 8px 12px; align-items: center; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-warning-soft); }
        .dk .revision-footer .save-state { display: inline-flex; align-items: center; gap: 8px; color: var(--bark-base-warning-text); }
        .dk .revision-footer .save-state strong { color: var(--bark-base-warning-text); }
        .dk .revision-footer .save-state svg { flex: none; color: var(--bark-base-warning-text); }
        .dk .revision-footer .dk-revert { margin-left: auto; }
        .dk .dk-confirm { width: 320px; padding: 0; }
        .dk .dk-confirm p { margin: 0; padding: 16px; font-size: 13px; border-bottom: 1px solid var(--bark-base-border); }
        .dk .dk-confirm .confirm-actions { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; padding: 8px; }
        @media (pointer: coarse) { .dk .dk-confirm .btn { min-height: 44px; } }
      </style>
    </footer>
    """
  end

  # The state the Confirm was drawn against (task-5b74471e6a2d6de8).
  defp revert_value(id, rev) when is_binary(rev), do: %{id: id, if_rev: rev}
  defp revert_value(id, _rev), do: %{id: id}

  attr :doc, :string, default: nil, doc: "the open document's mark (`PostIdentity.of/1`)"
  attr :revision, :string, default: nil, doc: "`desk_gone_latest`"

  @doc """
  The deleted document's "Restore most recent revision", with the page's
  copy of the document's mark: the deleted document has no form to read it from.
  """
  def restore_latest(assigns) do
    ~H"""
    <PostIdentity.holder doc={@doc} />
    <button
      :if={@revision}
      type="button"
      class="btn"
      phx-click="restore-revision"
      phx-value-id={@revision}
      phx-value-if_absent="true"
      data-desk-restore-latest
    >
      {gettext("Restore most recent revision")}
    </button>
    """
  end

  # Sanity's revision date: "Oct 6, 2026 @ 2:29:19 AM" (the server's clock, UTC).
  defp stamp(%DateTime{} = at), do: Calendar.strftime(at, "%b %-d, %Y @ %-I:%M:%S %p")
  defp stamp(_at), do: "…"
end
