defmodule BarkparkWeb.Studio.Desk.EditorHost do
  @moduledoc """
  The desk slice's active document: the Studio's own editor, hosted in the
  last pane (`BarkparkWeb.Studio.DeskLive`).

  Decision in /papers/desk-vertical-slice (task 11): one real editor on the
  page, for the last document of the chain. The page hands the Studio the
  document's own Studio path; `StudioLive` loads it, subscribes to it and
  tracks presence exactly as it does for its own desk, and every event and
  message the page does not own goes to it. The other documents of the chain
  stay read-only panes.

  `DeskLive` keeps the callbacks and hands each one here; this module owns
  the `active`, `editing`, `pending`, `active_refs`, `desk_ref_ids`,
  `desk_nav`, `desk_incoming` (`IncomingRefs`) and `desk_used_in`
  (`DocDialog`) assigns.

  When a Studio handler navigates (delete, duplicate, discard, open a
  backlink, new document), it prints a Studio path under the desk's base
  (`Shared.studio_path/4`). `desk_nav` is the Studio path this module handed
  over; the asked path is read against it and the desk's own chain, so the
  panes the document was opened from stay (`steer/2`).
  """

  use BarkparkWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4, push_navigate: 2, push_patch: 2]

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.Envelope
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.Components.Fields.Visibility
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.CommentsPanel
  alias BarkparkWeb.Studio.Desk.CommentActions
  alias BarkparkWeb.Studio.Desk.DeleteDialog
  alias BarkparkWeb.Studio.Desk.DiscardDialog
  alias BarkparkWeb.Studio.Desk.Discarded
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.Desk.DocClip
  alias BarkparkWeb.Studio.Desk.DocMenu
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.Desk.FieldGroups
  alias BarkparkWeb.Studio.Desk.FocusMode
  alias BarkparkWeb.Studio.Desk.HistoryPanel
  alias BarkparkWeb.Studio.Desk.IncomingRefs
  alias BarkparkWeb.Studio.Desk.InspectDialog
  alias BarkparkWeb.Studio.Desk.ItemRefs
  alias BarkparkWeb.Studio.Desk.JustSaved
  alias BarkparkWeb.Studio.Desk.LeaveGuard
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.Desk.NewDoc
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.PresenceOthers
  alias BarkparkWeb.Studio.Desk.PublishedCanvas
  alias BarkparkWeb.Studio.Desk.PublishedView
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.Desk.ReviewChanges
  alias BarkparkWeb.Studio.Desk.RevisionView
  alias BarkparkWeb.Studio.Desk.SchedulePublish
  alias BarkparkWeb.Studio.Desk.ShareMenu
  alias BarkparkWeb.Studio.Desk.SlugInUse
  alias BarkparkWeb.Studio.Desk.Tree
  alias BarkparkWeb.Studio.Desk.UnpublishDialog
  alias BarkparkWeb.Studio.Desk.ValidationPanel
  alias BarkparkWeb.Studio.Desk.ViewerRestore
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags
  alias BarkparkWeb.Studio.GraphPane
  alias BarkparkWeb.Studio.StudioLive
  alias BarkparkWeb.Studio.StudioLive.Components
  alias BarkparkWeb.Studio.StudioLive.DocActions
  alias BarkparkWeb.Studio.StudioLive.DocTopic
  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.Scope
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Path, as: StudioPath
  alias BarkparkWeb.Studio.StudioLive.Paths
  alias BarkparkWeb.Studio.StudioLive.PostBases
  alias BarkparkWeb.Studio.StudioLive.PostIdentity
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp
  alias Phoenix.LiveView.JS

  @doc """
  Mounts as the Studio does (the same state, capability gate and quota
  gate), with no document open.
  """
  def mount(params, session, socket) do
    {:ok, socket} = StudioLive.mount(params, session, socket)

    {:ok,
     socket
     |> assign(
       active: nil,
       editing: nil,
       pending: nil,
       desk_incoming: nil,
       desk_used_in: nil,
       desk_history: nil,
       desk_revision: nil,
       desk_gone_latest: nil,
       desk_new: nil,
       desk_published: nil,
       desk_published_view: nil,
       desk_changes: nil,
       desk_review: nil
     )
     # The open Incoming references panel reads again when someone saves.
     |> attach_hook(:desk_incoming_refs, :handle_info, &on_info/2)
     |> put_away()}
  end

  # The hook's function is this module's own, so the page's hooks can be read
  # from where they are attached; the panel decides what a message means.
  # The deleted document's restore reads its newest revision on the same tick.
  defp on_info(message, socket) do
    {:cont, socket} = IncomingRefs.on_info(message, socket)

    {:cont,
     message
     |> HistoryPanel.on_info(socket)
     |> then(&RevisionView.on_info(message, &1))
     |> then(&PublishedView.on_info(message, &1))
     |> then(&ReviewChanges.on_info(message, &1))}
  end

  @doc "What the last pane edits, when it is a document whose type the URL states."
  def target(panes, dataset) do
    case List.last(panes) do
      %{kind: :doc, id: id, type: type} = pane ->
        if pane[:untyped], do: nil, else: {dataset, type, id}

      _ ->
        nil
    end
  end

  @doc """
  The URL changed to `panes`: keep the editor, leave the new document
  `pending` (the page then sends itself `{:desk_edit, target}`, answered by
  `edit/2`), or put the editor away.
  """
  def follow(socket, panes, dataset, comments_opened? \\ false) do
    target = target(panes, dataset)

    cond do
      # The same document is still the last pane (a pane closed to its left,
      # a param changed): its editor stays as it is, typing and all.
      # Its inspector may have opened or closed with the URL (`IncomingRefs`),
      # and its reference caches re-check the current viewer so a demotion
      # cannot keep writer titles across an earlier-pane patch.
      target != nil and target == socket.assigns.editing ->
        socket
        |> assign(:active, length(panes) - 1)
        |> load_inspectors_safely(comments_opened?)
        |> follow_refs_safely()

      # A new document: the page sends itself `{:desk_edit, target}` for it.
      target ->
        socket |> assign(active: nil, editing: nil, pending: target) |> put_away()

      true ->
        socket |> assign(active: nil, editing: nil, pending: nil) |> put_away()
    end
  end

  # No document is handed to the Studio: no path, no reference links. A
  # dialog one of the document's actions opened goes with the document: the
  # Studio still holds it, and would show the dialog again over the next.
  defp put_away(socket) do
    socket
    |> assign(
      active_refs: [],
      desk_ref_ids: nil,
      desk_nav: nil,
      edit_failed: false,
      desk_incoming: nil,
      desk_history: nil,
      desk_revision: nil,
      desk_gone_latest: nil,
      desk_new: nil,
      desk_published: nil,
      desk_published_view: nil,
      desk_changes: nil,
      desk_review: nil,
      desk_row_tags: nil
    )
    |> PostBases.reset()
    |> PostIdentity.close_dialogs()
    |> DocDialog.follow()
    |> SchedulePublish.follow()
    |> FieldComments.follow()
  end

  @doc """
  Loads the pending document into the Studio's editor.

  The Studio reads it in the page process. When the database is out that read
  raises, and an error there would take the whole page down, every pane with
  it (J50). So a database error keeps the socket from before the read and the
  pane says the document could not be read; the target stays `pending`, so
  its Retry loads it again.
  """
  def edit(%{assigns: %{pending: target}} = socket, target) do
    %{chain: panes, desk: desk, dataset: dataset, desk_uri: uri} = socket.assigns
    path = Tree.edit_path(panes, desk.root)
    # Its topic before its read: a save while the read is out is heard.
    socket = DocTopic.early(socket, target)

    try do
      {:noreply, loaded} =
        %{"dataset" => dataset, "path" => path}
        |> StudioLive.handle_params(uri, socket |> assign(:desk_nav, path) |> NewDoc.prepare())
        |> ours(:settled)

      {:noreply,
       loaded
       |> assign(
         active: length(panes) - 1,
         editing: target,
         pending: nil,
         edit_failed: false,
         desk_row_tags: nil
       )
       |> load_inspectors()
       |> BarkparkWeb.Studio.Desk.FieldPath.follow()}
    rescue
      error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
        Logger.warning(
          "desk: the editor could not read #{inspect(target)}: #{Exception.message(error)}"
        )

        # The topic goes back to the document the Studio still holds.
        socket = Shared.subscribe_to_doc(socket)
        {:noreply, assign(socket, active: length(panes) - 1, editing: nil, edit_failed: true)}
    end
  end

  # The URL moved on before the editor was loaded.
  def edit(socket, _stale_target), do: {:noreply, socket}

  # What the URL opens beside the form or in its place: the Incoming
  # references and History inspectors, an old revision (`rev`), and what
  # the draft changed (`ReviewChanges`: its change bars and its tab).
  defp load_inspectors(socket),
    do:
      socket
      |> IncomingRefs.load()
      |> HistoryPanel.load()
      |> RevisionView.load()
      |> ReviewChanges.follow()
      |> PublishedView.follow()
      |> FieldComments.follow()

  defp load_inspectors_safely(socket, comments_opened?) do
    socket
    |> safe_inspector("incoming references", &IncomingRefs.load/1)
    |> safe_history_load()
    |> safe_inspector("revision view", &RevisionView.load/1)
    |> safe_inspector("review changes", &ReviewChanges.follow/1)
    |> safe_inspector("published view", &PublishedView.follow/1)
    |> FieldComments.follow(comments_opened?)
  end

  defp safe_history_load(socket) do
    HistoryPanel.load(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk: history was not read on patch: #{Exception.message(error)}")
      assign(socket, :desk_history, nil)
  end

  defp safe_inspector(socket, label, fun) do
    fun.(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk: #{label} was not read on patch: #{Exception.message(error)}")
      socket
  end

  defp follow_refs_safely(socket) do
    socket |> strip() |> ItemRefs.follow()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk patch: editor references were not read: #{Exception.message(error)}")

      if is_nil(socket.assigns[:desk_viewer]) do
        assign(socket, :viewer_recheck_pending, true)
      else
        socket
        |> clear_ref_caches()
        |> Phoenix.LiveView.push_event("desk:ref-targets", %{refs: [], reset: true})
        |> assign(:viewer_recheck_pending, true)
      end
  end

  # The document's references, as links that open the next pane: the
  # Studio's reference fields pick a target, they do not follow one. The
  # links follow what the editor holds: a pick or a clear it saved shows at
  # once. The targets are read again (one query) only when the ids changed,
  # so a save of any other field reads nothing.
  defp strip(%{assigns: %{desk_nav: [_ | _], editor_doc: %{} = doc} = assigns} = socket) do
    with %{editor_schema: %{} = schema, dataset: dataset, scope: scope} <- assigns,
         ids = Refs.ids(doc, schema),
         has_refs? = Enum.any?(ids, fn {_field, targets} -> targets != [] end),
         viewer = if(has_refs?, do: ViewerClamp.viewer(socket)),
         key = {ids, viewer},
         true <- key != assigns.desk_ref_ids do
      scope = if has_refs?, do: PaneComponent.with_viewer(scope, viewer), else: scope
      resolved = Refs.resolve(doc, schema, dataset, scope)

      refs =
        for {field, targets} <- resolved,
            %{type: ref_type} = ref when is_binary(ref_type) <- targets,
            do: Map.put(ref, :path, field)

      # A single reference whose target cannot be read (deleted, never
      # there, or outside this scope): its card says "Document unavailable",
      # as TanStack's (RefInput.tsx `Unavailable`, odd-refs.spec.ts J27).
      single = for {name, :one} <- Refs.fields(schema), do: name

      missing =
        for {field, [%{type: nil, id: id}]} <- resolved,
            field in single,
            do: %{path: field, id: id, missing: true}

      # The reference cards in the form are drawn in the browser
      # (`bp-reference-picker.js`): they follow these same targets.
      socket
      |> assign(active_refs: refs, desk_ref_ids: key)
      |> Phoenix.LiveView.push_event("desk:ref-targets", %{
        refs: card_targets(refs) ++ missing
      })
    else
      _ -> socket
    end
  end

  defp strip(socket), do: socket

  # The header menu's items, none over a document that could not be read or
  # was deleted.
  defp header_items(%{edit_failed: true}), do: []

  defp header_items(assigns) do
    if gone?(assigns) do
      []
    else
      %{chain: chain, view: view, base: base} = assigns
      perspective = Panes.perspective(assigns[:desk_uri])

      assigns
      |> DocMenu.items()
      |> NewDoc.offered(assigns)
      |> DocMenu.with_incoming(IncomingRefs.menu_item(chain, view.index, base, perspective))
      |> DocMenu.with_refs(ref_items(assigns))
      |> DocClip.with_items()
      |> HistoryPanel.with_item(chain, view.index, base, perspective)
      |> RevisionView.menu(assigns)
      |> PublishedView.menu(assigns)
    end
  end

  defp card_targets(refs), do: Enum.map(refs, &Map.take(&1, [:path, :id, :title, :type]))

  # Only a visible single reference has its own link in the form.
  defp ref_items(%{active_refs: refs, chain: chain, view: view, base: base} = assigns) do
    schema = assigns[:editor_schema]
    form = assigns[:editor_form] || %{}
    group = FieldGroups.current(schema, assigns[:nav_group], form)

    carded =
      for %{"type" => "reference", "name" => name} = field <- (schema && schema.fields) || [],
          is_nil(group) or FieldGroups.in_group?(field, group),
          Visibility.visible?(field, form),
          do: name

    for ref <- refs, ref.path not in carded do
      %{
        label: gettext("Open reference: %{title}", title: ref.title),
        name: "open-reference",
        event: nil,
        patch: true,
        href:
          chain
          |> Panes.open_after(
            view.index,
            %{kind: :doc, id: ref.id, type: ref.type, parent_ref_path: ref.path},
            base
          )
          |> Panes.in_perspective(chain)
      }
    end
  end

  defp ref_items(_assigns), do: []

  @doc """
  A document the editor's references can point at changed (`LiveRefresh`):
  the strip and nested array item references read their targets again, though
  their ids are the same.
  """
  def refs_changed(socket),
    do:
      socket
      |> assign(desk_ref_ids: nil, desk_item_ref_ids: nil)
      |> strip()
      |> ItemRefs.follow()

  @doc """
  Clears cached editor reference titles and lookup keys so a restricted viewer
  cannot retain writer-era target titles when reference resolution fails or has
  not completed yet.
  """
  def clear_ref_caches(socket) do
    assign(socket,
      active_refs: [],
      desk_ref_ids: nil,
      desk_item_refs: %{},
      desk_item_ref_targets: %{},
      desk_item_ref_ids: nil,
      desk_item_ref_viewer: nil
    )
  end

  @doc """
  Projects the open editor's cached document, form, and companion assigns
  through `viewer` (`ViewerClamp.for_viewer/3`) when transitioning to a
  restricted viewer so no restricted values remain in `[data-desk-form-box]`,
  hidden inputs, or cached editor state while preserving in-progress user edits
  on readable fields. No-op when `viewer` is `nil` or no document is open.
  """
  def clamp_for_viewer(socket, nil), do: socket

  def clamp_for_viewer(
        %{assigns: %{editor_doc: %{} = raw_doc} = assigns} = socket,
        %CallerContext{} = viewer
      ) do
    schema = assigns[:editor_schema]
    owner_id = Map.get(raw_doc, :owner_id)
    old_form = assigns[:editor_form] || %{}

    doc = ViewerClamp.for_viewer(raw_doc, schema, viewer)
    store_doc = clamp_maybe_doc(assigns[:editor_store_doc], schema, viewer)
    raw_base_doc = Lifecycle.seen_doc(assigns) || raw_doc
    clamped_base_doc = ViewerClamp.for_viewer(raw_base_doc, schema, viewer)

    row_tags =
      RowTags.capture(
        raw_base_doc,
        clamped_base_doc,
        old_form,
        schema,
        viewer,
        assigns[:desk_row_tags]
      )

    form = sanitize_form(old_form, raw_base_doc, clamped_base_doc, schema, viewer)
    form_changed? = form != old_form

    published_doc = clamp_maybe_doc(assigns[:published_doc], schema, viewer)

    desk_published =
      case assigns[:desk_published] do
        %{doc: %{} = pub} = held -> %{held | doc: ViewerClamp.for_viewer(pub, schema, viewer)}
        other -> other
      end

    desk_revision = RevisionView.clamp_for_viewer(assigns[:desk_revision], schema, viewer)

    desk_published_view =
      PublishedView.clamp_for_viewer(assigns[:desk_published_view], schema, viewer)

    desk_history = HistoryPanel.clamp_for_viewer(assigns[:desk_history], schema, viewer)

    socket
    |> assign(
      editor_doc: doc,
      editor_form: form,
      editor_form_gen: Shared.next_form_gen(socket, form_changed?),
      editor_store_doc: store_doc,
      published_doc: published_doc,
      desk_published: desk_published,
      desk_history: desk_history,
      desk_revision: desk_revision,
      desk_published_view: desk_published_view,
      desk_row_tags: row_tags,
      object_dialog: nil,
      content_preview_rendered: nil,
      editor_remote_history: nil,
      editor_refused_clears: nil,
      editor_unsaved_keys:
        filter_readable_keys(assigns[:editor_unsaved_keys], schema, viewer, owner_id),
      editor_unsaved_bases:
        filter_readable_map(assigns[:editor_unsaved_bases], schema, viewer, owner_id),
      editor_held_paths:
        filter_readable_held_paths(assigns[:editor_held_paths], schema, viewer, owner_id),
      editor_rt_clash: filter_readable_map(assigns[:editor_rt_clash], schema, viewer, owner_id),
      editor_rt_held: filter_readable_map(assigns[:editor_rt_held], schema, viewer, owner_id),
      editor_rt_held_raw:
        filter_readable_map(assigns[:editor_rt_held_raw], schema, viewer, owner_id),
      editor_rt_log: filter_readable_map(assigns[:editor_rt_log], schema, viewer, owner_id),
      editor_rt_plain_wrote:
        filter_readable_map(assigns[:editor_rt_plain_wrote], schema, viewer, owner_id),
      editor_clash_fields:
        filter_readable_list(assigns[:editor_clash_fields], schema, viewer, owner_id),
      editor_text_paused:
        filter_readable_list(assigns[:editor_text_paused], schema, viewer, owner_id)
    )
    |> PostBases.reset()
    |> PostBases.remember(clamped_base_doc)
    |> ReviewChanges.recompute_changes(viewer)
    |> ReviewChanges.clamp_for_viewer(viewer)
    |> clear_ref_caches()
    |> clamp_editor_blocks(doc)
    |> refresh_special_editor(doc, viewer)
    |> FieldComments.follow()
    |> TextConfirmed.redrawn(socket)
  end

  def clamp_for_viewer(socket, _viewer), do: socket

  @doc """
  Reloads the active draft and published versions from the store when a
  restricted viewer regains write access (`desk_viewer` transitions from
  `%CallerContext{}` back to `nil`), preserving readable pending edits in
  `editor_form`, restoring `desk_published` / `published_doc`, and recomputing
  `desk_changes` via `ReviewChanges.recompute_changes/2` even while Review
  changes is closed.
  """
  def restore_for_writer(socket, previous_viewer) do
    case ViewerRestore.restore(socket, previous_viewer) do
      {:ok, restored} ->
        doc = restored.assigns[:editor_doc]

        {:ok,
         restored
         |> clamp_editor_blocks(doc)
         |> refresh_special_editor(doc, nil)
         |> FieldComments.follow()}

      :error ->
        :error
    end
  end

  defp refresh_special_editor(%{assigns: %{editor_view: :sheet}} = socket, %{} = doc, viewer) do
    assign(socket, sheet_doc: doc, sheet_viewer: viewer)
  end

  defp refresh_special_editor(%{assigns: %{editor_view: :graph}} = socket, %{} = doc, viewer) do
    graph =
      GraphPane.payload(
        doc,
        socket.assigns.dataset,
        ScopeHelpers.scope_opts(socket),
        viewer
      )

    Shared.setup_graph_view(socket, doc, graph)
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Shared.setup_graph_view(socket, doc, %{nodes: [], edges: []})
  end

  defp refresh_special_editor(socket, _doc, _viewer), do: socket

  @doc """
  Rebuilds a sanitized form map from `clamped_doc` while preserving in-progress
  edits from `old_form` only for fields readable by `viewer`.
  """
  def sanitize_form(old_form, raw_doc, clamped_doc, schema, %CallerContext{} = viewer) do
    base_form = Content.doc_to_form(clamped_doc, schema)
    owner_id = Map.get(raw_doc, :owner_id)
    old_form = if is_map(old_form), do: old_form, else: %{}

    redacted_old =
      old_form
      |> Map.delete("title")
      |> Envelope.redact(schema, viewer, owner_id)

    form = Map.merge(base_form, redacted_old)
    preserve_readable_title(form, old_form, raw_doc, clamped_doc, schema, viewer, owner_id)
  end

  def sanitize_form(old_form, _raw_doc, _clamped_doc, _schema, _viewer),
    do: if(is_map(old_form), do: old_form, else: %{})

  defp preserve_readable_title(form, old_form, raw_doc, clamped_doc, schema, viewer, owner_id) do
    old_title = Map.get(old_form, "title")
    raw_title = Map.get(raw_doc, :title) || ""
    clamped_title = Map.get(clamped_doc, :title) || ""
    derived_clamped? = is_nil(TitleDerivation.title_field(schema)) and clamped_title != raw_title

    cond do
      not is_binary(old_title) or old_title == raw_title or derived_clamped? ->
        form

      Map.has_key?(Envelope.redact(%{"title" => old_title}, schema, viewer, owner_id), "title") ->
        Map.put(form, "title", old_title)

      true ->
        form
    end
  end

  defp clamp_maybe_doc(%{} = doc, schema, viewer), do: ViewerClamp.for_viewer(doc, schema, viewer)
  defp clamp_maybe_doc(other, _schema, _viewer), do: other

  defp clamp_editor_blocks(
         %{assigns: %{editor_blocks: [_ | _], editor_type: type, dataset: dataset}} = socket,
         %Document{} = doc
       )
       when is_binary(type) and is_binary(dataset) do
    {blocks, synth?, identity_error, table_ids} = Paper.resolve_editor_blocks(doc, type, dataset)

    assign(socket,
      editor_blocks: blocks,
      editor_blocks_synth?: synth?,
      editor_blocks_identity_error: identity_error,
      editor_table_target_ids: table_ids
    )
  rescue
    DBConnection.ConnectionError -> assign(socket, :editor_blocks, [])
    Postgrex.Error -> assign(socket, :editor_blocks, [])
    Ecto.QueryError -> assign(socket, :editor_blocks, [])
  end

  defp clamp_editor_blocks(socket, _doc), do: socket

  defp filter_readable_keys(%MapSet{} = keys, schema, viewer, owner_id) do
    keys
    |> Enum.filter(&readable_key?(&1, schema, viewer, owner_id))
    |> MapSet.new()
  end

  defp filter_readable_keys(other, _schema, _viewer, _owner_id), do: other

  defp filter_readable_map(%{} = map, schema, viewer, owner_id) do
    Map.filter(map, fn {k, _v} -> readable_key?(k, schema, viewer, owner_id) end)
  end

  defp filter_readable_map(other, _schema, _viewer, _owner_id), do: other

  defp filter_readable_held_paths(%{} = map, schema, viewer, owner_id) do
    Map.filter(map, fn {k, path} ->
      readable_key?(k, schema, viewer, owner_id) and
        (not is_list(path) or path == [] or readable_key?(path, schema, viewer, owner_id))
    end)
  end

  defp filter_readable_held_paths(other, _schema, _viewer, _owner_id), do: other

  defp filter_readable_list(list, schema, viewer, owner_id) when is_list(list) do
    Enum.filter(list, &readable_key?(&1, schema, viewer, owner_id))
  end

  defp filter_readable_list(other, _schema, _viewer, _owner_id), do: other

  defp readable_key?(key, schema, %CallerContext{} = viewer, owner_id) do
    fields = schema_fields(schema)

    case normalize_key_segments(key, fields) do
      {:ok, segments} ->
        if not viewer.is_admin and encrypted_on_path?(segments, fields) do
          false
        else
          probe = build_visibility_probe(segments, fields)
          redacted = Envelope.redact(probe, schema, viewer, owner_id)
          probe_kept?(redacted, segments)
        end

      :error ->
        false
    end
  end

  defp readable_key?(_key, _schema, _viewer, _owner_id), do: false

  defp normalize_key_segments({tag, inner}, fields) when tag in [:lost, :rt, :text],
    do: normalize_key_segments(inner, fields)

  defp normalize_key_segments({list, _row_key, leaf}, fields)
       when is_binary(list) and is_binary(leaf),
       do: normalize_key_segments(list <> leaf, fields)

  defp normalize_key_segments(path, fields) when is_list(path) and path != [] do
    path
    |> Enum.reduce_while({:ok, []}, fn
      seg, {:ok, acc} when is_integer(seg) ->
        {:cont, {:ok, acc}}

      {:key, id}, {:ok, acc} when is_binary(id) ->
        {:cont, {:ok, acc}}

      seg, {:ok, acc} when is_binary(seg) and seg != "" ->
        cond do
          seg =~ ~r/\A\d+\z/ ->
            {:cont, {:ok, acc}}

          String.contains?(seg, ["[", "]", "."]) ->
            case parse_input_segments(seg, fields) do
              {:ok, parsed} -> {:cont, {:ok, Enum.reverse(parsed, acc)}}
              :error -> {:halt, :error}
            end

          true ->
            {:cont, {:ok, [seg | acc]}}
        end

      _other, _acc ->
        {:halt, :error}
    end)
    |> case do
      {:ok, [_ | _] = rev} -> {:ok, Enum.reverse(rev)}
      _ -> :error
    end
  end

  defp normalize_key_segments(key, fields) when is_binary(key) and key != "",
    do: parse_input_segments(key, fields)

  defp normalize_key_segments(_key, _fields), do: :error

  defp parse_input_segments(key, fields) do
    if valid_bracket_syntax?(key) do
      normalized =
        if String.starts_with?(key, "content.") and is_nil(find_schema_field(fields, "content")),
          do: String.replace_prefix(key, "content.", ""),
          else: key

      segments =
        normalized
        |> StudioPath.parse_path()
        |> Enum.filter(&(is_binary(&1) and &1 != ""))

      if segments != [], do: {:ok, segments}, else: :error
    else
      :error
    end
  end

  defp valid_bracket_syntax?(str) do
    not String.match?(str, ~r/\](?![.\[]|\z)/) and balanced_brackets?(str, 0)
  end

  defp balanced_brackets?(<<>>, depth), do: depth == 0
  defp balanced_brackets?(<<"[", rest::binary>>, depth), do: balanced_brackets?(rest, depth + 1)

  defp balanced_brackets?(<<"]", rest::binary>>, depth) when depth > 0,
    do: balanced_brackets?(rest, depth - 1)

  defp balanced_brackets?(<<"]", _rest::binary>>, _depth), do: false
  defp balanced_brackets?(<<_c, rest::binary>>, depth), do: balanced_brackets?(rest, depth)

  defp build_visibility_probe([seg], _fields), do: %{seg => ""}

  defp build_visibility_probe([seg | rest], fields) do
    field = find_schema_field(fields, seg)

    case array_item_kids(field) do
      {:array, kids} -> %{seg => [build_visibility_probe(rest, kids)]}
      :not_array -> %{seg => build_visibility_probe(rest, field_kids(field))}
    end
  end

  defp probe_kept?(%{} = map, [seg]), do: Map.has_key?(map, seg)

  defp probe_kept?(%{} = map, [seg | rest]) do
    case Map.fetch(map, seg) do
      {:ok, [inner]} when is_map(inner) -> probe_kept?(inner, rest)
      {:ok, inner} when is_map(inner) -> probe_kept?(inner, rest)
      _ -> false
    end
  end

  defp probe_kept?(_other, _segments), do: false

  defp encrypted_on_path?([], _fields), do: false

  defp encrypted_on_path?([seg | rest], fields) do
    case find_schema_field(fields, seg) do
      nil ->
        false

      field ->
        if field_attr(field, "encrypted") in [true, "true"] do
          true
        else
          next_fields =
            case array_item_kids(field) do
              {:array, kids} -> kids
              :not_array -> field_kids(field)
            end

          encrypted_on_path?(rest, next_fields)
        end
    end
  end

  defp schema_fields(%{fields: f}) when is_list(f), do: f
  defp schema_fields(%{raw: %{"fields" => f}}) when is_list(f), do: f
  defp schema_fields(%{"fields" => f}) when is_list(f), do: f
  defp schema_fields(_schema), do: []

  defp find_schema_field(fields, name) when is_list(fields) do
    Enum.find(fields, &(field_attr(&1, "name") == name))
  end

  defp find_schema_field(_fields, _name), do: nil

  defp field_kids(nil), do: []

  defp field_kids(field) do
    case field_attr(field, "fields") do
      kids when is_list(kids) -> kids
      _ -> []
    end
  end

  defp array_item_kids(nil), do: :not_array

  defp array_item_kids(field) do
    case field_attr(field, "of") do
      %{} = of ->
        {:array, field_kids(of)}

      members when is_list(members) ->
        kids = members |> Enum.filter(&is_map/1) |> Enum.flat_map(&field_kids/1)
        {:array, kids}

      _ ->
        :not_array
    end
  end

  defp field_attr(map, "name") when is_map(map), do: Map.get(map, "name") || Map.get(map, :name)

  defp field_attr(map, "fields") when is_map(map),
    do: Map.get(map, "fields") || Map.get(map, :fields)

  defp field_attr(map, "of") when is_map(map), do: Map.get(map, "of") || Map.get(map, :of)

  defp field_attr(map, "encrypted") when is_map(map),
    do: Map.get(map, "encrypted") || Map.get(map, :encrypted)

  defp field_attr(_map, _key), do: nil

  defp project_for_viewer(%{editor_doc: %{} = raw_doc} = assigns, %CallerContext{} = viewer) do
    schema = assigns[:editor_schema]
    owner_id = Map.get(raw_doc, :owner_id)
    doc = ViewerClamp.for_viewer(raw_doc, schema, viewer)
    raw_base_doc = Lifecycle.seen_doc(assigns) || raw_doc
    clamped_base_doc = ViewerClamp.for_viewer(raw_base_doc, schema, viewer)
    form = sanitize_form(assigns[:editor_form], raw_base_doc, clamped_base_doc, schema, viewer)
    store_doc = clamp_maybe_doc(assigns[:editor_store_doc], schema, viewer)
    published_doc = clamp_maybe_doc(assigns[:published_doc], schema, viewer)

    active_refs =
      if match?({_, ^viewer}, assigns[:desk_ref_ids]),
        do: assigns[:active_refs] || [],
        else: []

    {desk_item_refs, desk_item_ref_targets} =
      if assigns[:desk_item_ref_viewer] == viewer,
        do: {assigns[:desk_item_refs] || %{}, assigns[:desk_item_ref_targets] || %{}},
        else: {%{}, %{}}

    desk_published =
      case assigns[:desk_published] do
        %{doc: %{} = pub} = held -> %{held | doc: ViewerClamp.for_viewer(pub, schema, viewer)}
        other -> other
      end

    desk_revision = RevisionView.clamp_for_viewer(assigns[:desk_revision], schema, viewer)

    desk_published_view =
      PublishedView.clamp_for_viewer(assigns[:desk_published_view], schema, viewer)

    desk_history = HistoryPanel.clamp_for_viewer(assigns[:desk_history], schema, viewer)

    projected =
      assign(assigns,
        editor_doc: doc,
        editor_form: form,
        editor_store_doc: store_doc,
        published_doc: published_doc,
        active_refs: active_refs,
        desk_item_refs: desk_item_refs,
        desk_item_ref_targets: desk_item_ref_targets,
        desk_published: desk_published,
        desk_history: desk_history,
        desk_revision: desk_revision,
        desk_published_view: desk_published_view,
        editor_rt_clash: filter_readable_map(assigns[:editor_rt_clash], schema, viewer, owner_id),
        editor_text_paused:
          filter_readable_list(assigns[:editor_text_paused], schema, viewer, owner_id)
      )

    if is_map(projected[:desk_review]),
      do: assign(projected, :desk_review, ReviewChanges.clamp_review(projected, viewer)),
      else: projected
  end

  defp project_for_viewer(assigns, _viewer), do: assigns

  defp inspect_dialog_id(view_id, nil), do: "#{view_id}-inspect-dialog"

  defp inspect_dialog_id(view_id, viewer),
    do: "#{view_id}-inspect-dialog-v#{:erlang.phash2(viewer)}"

  @doc "An event the page does not own is the editor's: the Studio's own handlers."
  # The card's Retry, when the document could not be read: read it again.
  def handle_event("desk-edit-retry", _params, %{assigns: %{edit_failed: true}} = socket),
    do: edit(socket, socket.assigns.pending)

  def handle_event("desk-edit-retry", _params, socket), do: {:noreply, socket}

  # The Studio's `nav_path` says nothing about the pane a "+" was pressed in,
  # so a new document is placed by the event (and an optional `desk-pane`).
  # One that waits for its first edit (`NewDoc`) is only opened: its URL
  # names the way it was started; a type built at once is the Studio's.
  def handle_event("new-document", %{"type" => type} = params, socket) when is_binary(type) do
    case NewDoc.start(type, params, socket) do
      %{} = next ->
        {:noreply,
         socket
         |> repatch(place(socket.assigns, next, params))
         |> Phoenix.LiveView.push_event("bp:focus-new-doc", %{id: next.id})}

      nil ->
        "new-document" |> StudioLive.handle_event(params, socket) |> ours({:new, type, params})
    end
  end

  # Sent by hand with no type: nothing to create.
  def handle_event("new-document", _params, socket), do: {:noreply, socket}

  # The Studio's events that write the open document from its form.
  @form_writes ~w(save autosave paper-block-autosave paper-save-master object-dialog-save)

  # The browser has the form that replaced a draft discarded elsewhere
  # (`Discarded`): its saves are the editor's again. `lost`: keys typed in
  # the old form that were never sent went with it.
  def handle_event("desk-discard-seen", params, socket) do
    socket = if params["lost"] == true, do: Discarded.drop(socket, params["text"]), else: socket
    {:noreply, Discarded.seen(socket)}
  end

  # The open document was deleted by someone else (J32): a save of the form
  # would write it back as a draft. The pane drops the form (`pane/2`); a
  # save still in flight from it is dropped here. So is a save from the form
  # a draft discarded elsewhere had (live.spec:48), until the browser has the
  # new one.
  # While an old revision is shown in the form's place (`RevisionView`), the
  # page takes only the events that cannot write the open document.
  # Safe display-toggle events that reveal cached `editor_doc` / `published_doc`
  # / `content_preview_rendered` without a patch or refresh: recheck the live
  # viewer so a recent seat cut cannot leak private fields through DraftDiff or
  # content preview.
  @viewer_checked_toggles ~w(toggle-diff toggle-content-preview)

  def handle_event(event, params, socket) do
    cond do
      event in @form_writes and gone?(socket.assigns) ->
        {:noreply, socket}

      RevisionView.refuses?(event, socket.assigns) ->
        {:noreply, socket}

      # The published version is read-only: Unpublish is its one write.
      PublishedView.refuses?(event, socket.assigns) ->
        {:noreply, socket}

      event in @form_writes and Discarded.drop?(socket.assigns) ->
        {:noreply, Discarded.drop(socket)}

      true ->
        with {:ok, socket} <- maybe_recheck_viewer(event, socket),
             :cont <- NewDoc.guard(event, params, socket),
             :cont <- SlugInUse.guard(event, socket) do
          before = socket.assigns[:editor_doc]

          event
          |> StudioLive.handle_event(params, written(socket, event))
          |> clear_stale_row_tags(before)
          |> ours()
          |> after_restore(event, before)
          |> LeaveGuard.done(event)
        else
          {:error, checked} -> {:noreply, checked}
          {:halt, socket} -> {:noreply, socket}
        end
    end
  end

  defp maybe_recheck_viewer(event, %{assigns: %{editor_doc: %{}}} = socket)
       when event in @viewer_checked_toggles do
    case ViewerClamp.recheck_desk_viewer(socket, "desk #{event}") do
      {:ok, viewer, checked} -> {:ok, LiveRefresh.sync_viewer_with_refs(checked, viewer)}
      {:error, _checked} = error -> error
    end
  end

  defp maybe_recheck_viewer(_event, socket), do: {:ok, socket}

  @doc """
  A change the desk built itself for the open document (Paste field), with
  the guards a typed change gets above. It is no browser post and names no
  document (`Fields.autosave_built/2`).
  """
  def write_built(params, socket) do
    cond do
      gone?(socket.assigns) or RevisionView.shown?(socket.assigns) or
          PublishedView.active?(socket.assigns) ->
        {:noreply, socket}

      Discarded.drop?(socket.assigns) ->
        {:noreply, Discarded.drop(socket)}

      true ->
        case NewDoc.room(socket) do
          :cont ->
            params
            |> Fields.autosave_built(written(socket, "autosave"))
            |> Scope.settle_group()
            |> ours()

          {:halt, socket} ->
            {:noreply, socket}
        end
    end
  end

  defp after_restore({:noreply, socket}, event, before),
    do: {:noreply, RevisionView.restored(socket, event, before)}

  defp after_restore({:reply, reply, socket}, event, before),
    do: {:reply, reply, RevisionView.restored(socket, event, before)}

  # A save from the new form: the line that said the draft was discarded goes.
  defp written(socket, event) when event in @form_writes, do: Discarded.clear(socket)
  defp written(socket, _event), do: socket

  # Whether the document in the editor was deleted while it was on the desk.
  defp gone?(%{editing: {_dataset, type, id}} = assigns), do: LiveRefresh.gone?(assigns, type, id)
  defp gone?(_assigns), do: false

  # The Studio's shell, without its profile dialog: the desk draws that one
  # itself, outside the panes (`DeskLive`), so the navbar's pill and the
  # drawer open it with no document open too. Inside a shown revision its
  # form would sit in the revision's disabled fieldset.
  defp shell(assigns), do: Components.studio_live_shell(assign(assigns, :show_profile, false))

  # Whether nothing may be written from the form: its document is gone, or an
  # old revision or the published version is shown in its place.
  defp shut?(assigns),
    do: gone?(assigns) or RevisionView.shown?(assigns) or PublishedView.active?(assigns)

  @doc "A message the page does not own is the editor's."
  # Someone else discarded the open draft: the frame carries the dead draft,
  # which the Studio would put in the form (`Discarded`).
  def handle_info({:doc_updated, msg} = message, socket) do
    before = socket.assigns[:editor_doc]
    socket = SchedulePublish.heard(socket, msg)

    if Discarded.frame?(msg, socket.assigns) do
      {:noreply, Discarded.reload(socket)} |> clear_stale_row_tags(before) |> ours()
    else
      message
      |> StudioLive.handle_info(socket)
      |> quiet_remote()
      |> clear_stale_row_tags(before)
      |> ours()
    end
  end

  # A tree codelist's pick: the press went to its component
  # (`TreeCodelistField`), past `handle_event/3`'s guards, and comes here as a
  # message. It meets the same ones: nothing is written while an old revision
  # or the published version is shown, into a document deleted elsewhere, or
  # from the form of a draft discarded elsewhere.
  # The footer's "Saved" window of a save is over (`JustSaved`).
  def handle_info({:desk_saved_over, row}, socket), do: {:noreply, JustSaved.over(socket, row)}

  def handle_info({:tree_codelist_pick, _msg} = message, socket) do
    before = socket.assigns[:editor_doc]

    cond do
      shut?(socket.assigns) ->
        {:noreply, socket}

      Discarded.drop?(socket.assigns) ->
        {:noreply, Discarded.drop(socket)}

      true ->
        message
        |> StudioLive.handle_info(socket)
        |> clear_stale_row_tags(before)
        |> ours()
    end
  end

  def handle_info(message, socket) do
    before = socket.assigns[:editor_doc]
    message |> StudioLive.handle_info(socket) |> clear_stale_row_tags(before) |> ours()
  end

  defp clear_stale_row_tags({:noreply, socket}, before),
    do: {:noreply, clear_stale_row_tags_socket(socket, before)}

  defp clear_stale_row_tags({:reply, reply, socket}, before),
    do: {:reply, reply, clear_stale_row_tags_socket(socket, before)}

  defp clear_stale_row_tags(other, _before), do: other

  defp clear_stale_row_tags_socket(%{assigns: %{desk_viewer: nil} = assigns} = socket, before) do
    if assigns[:editor_doc] != before and not is_nil(assigns[:desk_row_tags]),
      do: assign(socket, :desk_row_tags, nil),
      else: socket
  end

  defp clear_stale_row_tags_socket(socket, _before), do: socket

  # The Studio's panes are not drawn here; its editor is.
  defp ours(result, how \\ :reload)
  defp ours({:noreply, socket}, how), do: {:noreply, settle(socket, how)}
  defp ours({:reply, reply, socket}, how), do: {:reply, reply, settle(socket, how)}

  defp settle(socket, how),
    do:
      socket
      |> steer(how)
      |> strip()
      |> ItemRefs.follow()
      |> form_only()
      |> DocDialog.follow()
      |> SchedulePublish.follow()
      |> HistoryPanel.follow()
      |> RevisionView.follow()
      |> ReviewChanges.follow()
      |> PublishedView.follow()
      |> NewDoc.settle()
      |> SlugInUse.refresh()
      |> FieldComments.follow()
      |> JustSaved.follow()
      |> assign(:panes, [])

  # A document the desk opens from a document node of its own (an
  # `S.document()` child: a singleton) shows the form only, as Sanity's
  # (singleton.spec:64): no view tabs, so no "Split pane right" (`pane/2`),
  # and no type line over the title (`Desk.Style`). The Studio sets the tabs
  # again on every rebuild, so they are cleared after each call it answers.
  defp form_only(socket) do
    if document_node?(List.last(socket.assigns[:chain] || [])),
      do: assign(socket, :editor_views, []),
      else: socket
  end

  # A doc pane that carries its desk node (`Tree.opens/1`, `Panes.parse_singleton/2`).
  defp document_node?(%{kind: :doc, node: node}) when is_binary(node), do: true
  defp document_node?(_pane), do: false

  # ── the Studio's navigation, read against the desk's chain ────────────────

  # A live patch the Studio printed under the desk's base (`Shared.studio_path/4`
  # joins its path with ";") is read back as that Studio path and answered with
  # the desk's own URL. Anything else (a navigate, a URL with a query, a patch
  # with no document handed over) goes out as the Studio printed it.
  #
  # A patch to a path outside the desk (the Studio opens another dataset when
  # the URL's does not exist) is no patch of this page: it leaves for it.
  defp steer(%{redirected: {:live, :patch, %{to: to}}} = socket, how) do
    with %{desk_base: base} when is_binary(base) <- socket.assigns,
         {:in, true} <- {:in, to == base or String.starts_with?(to, [base <> "/", base <> "?"])},
         {:ok, asked} <- asked(to, base) do
      route(socket, asked, how)
    else
      {:in, false} -> push_navigate(%{socket | redirected: nil}, to: to)
      _ -> socket
    end
  end

  defp steer(socket, _how), do: socket

  defp asked(base, base), do: {:ok, []}

  defp asked(to, base) do
    case String.split_at(to, byte_size(base) + 1) do
      {prefix, rest} when prefix == base <> "/" and rest != "" ->
        if String.contains?(rest, "?"), do: :error, else: {:ok, String.split(rest, ";")}

      _ ->
        :error
    end
  end

  # A new document opens as a typed pane after the list it belongs to: in the
  # last pane's place when that is a document, after it when it is a list, or
  # after the pane the "+" names (`desk-pane`). Its id is the Studio's last
  # segment.
  defp route(socket, [_ | _] = asked, {:new, type, params}),
    do:
      repatch(
        socket,
        place(socket.assigns, %{kind: :doc, id: List.last(asked), type: type}, params)
      )

  defp route(socket, _asked, {:new, _type, _params}), do: socket

  defp route(%{assigns: %{desk_nav: [_ | _] = nav, chain: chain}} = socket, asked, how) do
    %{id: id, type: type} = List.last(chain)
    parent = Enum.drop(nav, -1)
    last = length(chain) - 1
    base = socket.assigns.base

    cond do
      # Its parent (delete, a crumb to the list): the chain without it.
      asked == parent ->
        repatch(socket, chain |> Panes.close_from(last, base) |> Panes.in_perspective(chain))

      # The same document (discard, publish's re-open by type and id): the
      # URL stays; the editor reads what is stored now.
      asked == nav or match?(["open", _, ^id], asked) ->
        reload(%{socket | redirected: nil}, how)

      # A document by type and id (a backlink, a wikilink, a graph node): the
      # next pane, the document stays.
      match?(["open", _, _], asked) ->
        ["open", next_type, next_id] = asked
        next = %{kind: :doc, id: next_id, type: next_type}

        repatch(
          socket,
          chain |> Panes.open_after(last, next, base) |> Panes.in_perspective(chain)
        )

      # A Studio page the desk has no pane for (blast radius, which ends in
      # this document's id): leave for it; Back returns to the chain.
      List.first(asked) in ["graph", "open"] ->
        %{scope_prefix: prefix, dataset: dataset} = socket.assigns
        path = Paths.studio_path(prefix, asked, dataset)
        perspective = Panes.perspective(socket.assigns[:desk_uri])

        target =
          if perspective == :published and match?(["graph", _], asked),
            do: Panes.keep_perspective(path, perspective) <> "&structure=desk",
            else: path

        push_navigate(%{socket | redirected: nil}, to: target)

      # Another path to the same document (a canonical rewrite).
      List.last(asked) == id ->
        reload(%{socket | redirected: nil}, how)

      # A sibling (duplicate): the other document in the last pane's place.
      Enum.drop(asked, -1) == parent and length(asked) == length(nav) ->
        sibling = %{kind: :doc, id: List.last(asked), type: type}
        path = chain |> List.replace_at(last, sibling) |> Panes.to_path(base)
        repatch(socket, Panes.in_perspective(path, chain))

      true ->
        socket
    end
  end

  defp route(socket, _asked, _how), do: socket

  # Where a new document opens. From the navbar (`at=root`): its type's list
  # and it, as the TanStack Studio's navbar "+".
  # The page's perspective goes with it, as every desk link's (`Panes.in_perspective/2`).
  defp place(assigns, next, params),
    do: assigns |> place_path(next, params) |> Panes.in_perspective(assigns[:chain] || [])

  defp place_path(%{base: base}, %{type: type} = next, %{"at" => "root"}),
    do: Panes.to_path([%{kind: :types}, %{kind: :list, type: type}, next], base)

  defp place_path(%{chain: chain, base: base}, next, params) do
    last = length(chain) - 1

    case {desk_pane(params, chain), List.last(chain)} do
      {index, _} when is_integer(index) -> Panes.open_after(chain, index, next, base)
      {nil, %{kind: :doc}} -> Panes.to_path(Enum.take(chain, last) ++ [next], base)
      {nil, _} -> Panes.open_after(chain, last, next, base)
    end
  end

  # Another user's save over a form with nothing unsaved is taken in and
  # says nothing: TanStack's footer keeps its "Edited …" and has no words
  # for it (DocumentPane `DocFooter`, task-22f40460dbb71b27). Over unsaved
  # edits it is a conflict (`doc_conflict`) and keeps its words.
  defp quiet_remote({:noreply, socket}) do
    if socket.assigns[:save_status] == "Updated by another user" and
         socket.assigns[:doc_conflict] != true,
       do: {:noreply, assign(socket, :save_status, "")},
       else: {:noreply, socket}
  end

  defp quiet_remote(reply), do: reply

  defp repatch(socket, to), do: push_patch(%{socket | redirected: nil}, to: to)

  @doc """
  The open document was written by this page's own bulk action (`Bulk`): the
  editor reads what is stored now, as after its own Publish. The writes came
  from the action's task, so the Studio took their frames for another
  user's save; they were this tab's, and the footer stops saying so. With no
  document in the editor, nothing.
  """
  def reread(%{assigns: %{editing: {_dataset, _type, _id}, desk_nav: [_ | _]}} = socket) do
    socket = socket |> reload(:reload) |> settle(:settled)

    if socket.assigns[:save_status] == "Updated by another user",
      do: assign(socket, :save_status, ""),
      else: socket
  end

  def reread(socket), do: socket

  # The Studio loads the document again, as its own patch would have; the
  # flash its handler put stays. From the path the desk handed over, not the
  # one asked for, so the Studio's `nav_path` stays `desk_nav` and the next
  # navigation reads against it (after publish's `["open", type, id]`, a
  # duplicate would print like a backlink). Once per redirect: a second ask
  # for the same document is dropped.
  defp reload(socket, :settled), do: socket

  defp reload(socket, :reload) do
    %{dataset: dataset, desk_uri: uri, desk_nav: nav} = socket.assigns

    {:noreply, socket} =
      StudioLive.handle_params(%{"dataset" => dataset, "path" => nav}, uri, socket)

    steer(socket, :settled)
  end

  defp desk_pane(%{"desk-pane" => index}, chain) do
    case Integer.parse(to_string(index)) do
      {i, ""} when i >= 0 and i < length(chain) -> i
      _ -> nil
    end
  end

  defp desk_pane(_params, _chain), do: nil

  # What the URL asks for that the pane does not draw (`PaneComponent`). The
  # Incoming references and Validation inspectors are drawn, so their
  # `inspect` is not left out.
  # So are History and the revision it shows (`HistoryPanel`, `RevisionView`),
  # and Comments where the dataset has the comment schema (`CommentsPanel`).
  defp left_out(pane, assigns) do
    pane =
      if IncomingRefs.open?(pane) or ValidationPanel.open?(pane) or HistoryPanel.open?(pane) or
           (CommentsPanel.open?(pane) and CommentsPanel.on?(assigns)),
         do: Map.delete(pane, :inspect),
         else: pane

    pane =
      if RevisionView.shown?(assigns) or RevisionView.missing?(assigns),
        do: Map.delete(pane, :rev),
        else: pane

    # A sheet, a paper or a graph keeps its own editor: a picked History row
    # cannot be shown over it (`RevisionView`), so the note says where one is
    # restored instead of naming the revision's id.
    if pane[:rev] && not RevisionView.form_editor?(assigns),
      do: [own_editor_note() | PaneComponent.left_out(Map.delete(pane, :rev))],
      else: PaneComponent.left_out(pane)
  end

  defp own_editor_note,
    do:
      gettext(
        "This editor shows the current document only. To restore an earlier revision, open this document in Classic Studio (in the Help and resources menu) and use its History."
      )

  # The footer follows the page's perspective (`Panes.perspective/1`):
  # Unpublish in Publish's place at `?perspective=published`. A singleton is
  # never unpublished (the Studio withholds the action): no Unpublish. Over a
  # form the published version is shown read-only (`PublishedView`); a sheet
  # or a paper keeps its own editor and this footer.
  defp footer_perspective(assigns) do
    if "unpublish" in DocActions.withheld_action_names(assigns[:editor_schema]),
      do: :drafts,
      else: Panes.perspective(assigns[:desk_uri])
  end

  # The form's box is keyed by what it draws: a locked version (an old
  # revision, the published version) or the live form. Going back to the live
  # form, the box is a new element, so the form is drawn as on a first load.
  # Morphed back into the same box, Chrome gave the live form's new body no
  # layout box: the pane read blank until reloaded. The fieldset around it
  # keeps its id, so the holders after it, and a History row's focus, stay.
  defp form_key(assigns) do
    cond do
      RevisionView.shown?(assigns) -> "-revision"
      PublishedView.shown?(assigns) -> "-published"
      true -> ""
    end
  end

  # `inspect=on` is the Inspect dialog, drawn over the form, not an inspector.
  defp inspector(pane), do: if(pane[:inspect] == "on", do: nil, else: pane[:inspect])

  @doc """
  The pane that edits: a header row with the close link, the document's
  references, and the Studio's editor. Takes the page's own assigns, because the Studio's shell
  reads them.
  """
  def pane(assigns, view) do
    assigns =
      assigns
      |> assign(:view, view)
      |> project_for_viewer(assigns[:desk_viewer])

    # The document's problems (`ValidationPanel`): the header's button, the
    # panel and the footer's Publish read the one list. None over a document
    # that could not be read or was deleted.
    problems =
      if assigns.edit_failed or gone?(assigns), do: [], else: ValidationPanel.problems(assigns)

    assigns = assign(assigns, :desk_problems, problems)

    ~H"""
    <section
      id={@view.id}
      class="pane-column dk-pane pane doc dk-doc dk-edit"
      data-pane-index={@view.index}
      data-pane-kind="doc"
      data-testid="document-pane"
      data-pane={"doc:#{@view.pane.id}"}
      data-pane-editing
      data-desk-path={@view.pane[:path]}
      data-desk-ref-targets={Jason.encode!(card_targets(@active_refs))}
      data-desk-others={PresenceOthers.encode(assigns)}
      data-desk-focused={assigns[:desk_focus] == @view.index}
      data-desk-document={document_node?(@view.pane)}
      data-desk-save={BarkparkWeb.Studio.StudioLive.RefusedSave.token(assigns)}
      data-desk-conflict={
        assigns[:doc_conflict] == true and
          BarkparkWeb.Studio.StudioLive.RefusedSave.token(assigns) == "Updated by another user"
      }
      data-desk-inspecting={inspector(@view.pane) != nil}
      data-desk-held={BarkparkWeb.Studio.Desk.LeaveGuard.message(assigns)}
      data-desk-held-doc={BarkparkWeb.Studio.Desk.LeaveGuard.doc(assigns)}
      aria-label={@page_title}
    >
      <%!-- `data-desk-path`: the field the URL names (`,path=`), which
            `bp-desk-presence.js` focuses once per document and path. --%>
      <%!-- `data-desk-save`: the save token (`SaveStatus`), not its words;
            `bp-desk.js` asks before the tab closes over "Save failed".
            `data-desk-conflict`: another user saved over edits not saved
            here, and the status still says so. Both, as a guard: a save
            that said "Saved" with `doc_conflict` still set (the removed
            legacy pick's `{:autosave_form, …}` did) is no conflict.
            `Desk.DocStyle` tones the form's status by both marks.
            `data-desk-held`: what `bp-desk.js` asks before leaving this
            document while a field is held (`Desk.LeaveGuard`). --%>
      <%!-- The same header row the read-only panes have, so the close link
            covers none of the Studio's toolbar and the narrow layout's Back
            (`bp-desk.js`) finds it. It takes the focus the page gives the
            document's header (`bp:focus-doc-header`): the form's own is hidden. --%>
      <div class="pane-header" tabindex="-1" data-focus-doc-header>
        <%!-- The TanStack Studio's Published / Draft pills (`DocStatus`). With
              the form's big title drawn (`Desk.DocStyle`), the title below is
              for screen readers only, unless it holds focus mode's way back. --%>
        <%!-- They switch the perspective, as TanStack's (`PublishedView`). --%>
        <DocStatus.chips
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
          {DocStatus.state(assigns)}
          perspective={Panes.perspective(assigns[:desk_uri])}
          published_href={HistoryPanel.path(@chain, @view.index, @base, :published, %{})}
          drafts_href={HistoryPanel.path(@chain, @view.index, @base, :drafts, %{})}
        />
        <%!-- In focus mode the title line is the panes it hides, each a way
              back (`FocusMode`). One title element, the same tag, either way:
              an element that changed (a span or h2 swapped for a div) makes the
              patch re-insert the focus mode button after it, and a re-inserted
              button loses the focus. A div with the heading role, because the
              breadcrumb is a nav and a nav cannot sit in an h2. --%>
        <div class="pane-header-title" role="heading" aria-level="2">
          <%= if assigns[:desk_focus] == @view.index do %>
            <FocusMode.crumbs
              views={@desk_panes}
              titles={@titles}
              index={@view.index}
              chain={@chain}
              base={@base}
              title={@page_title}
            />
          <% else %>
            {@page_title}
          <% end %>
        </div>
        <%!-- TanStack's order: Share, the "…", Split, Focus, close. --%>
        <%!-- Sanity's "Share document": copy its ID or its URL. --%>
        <ShareMenu.menu
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
          id={"#{@view.id}-share"}
          doc={@editor_doc}
          chain={@chain}
          index={@view.index}
          base={@base}
        />
        <%!-- Sanity's Validation button, where TanStack has it: after Share,
              and only while there is a problem to show or its panel is open. --%>
        <ValidationPanel.button_sheet />
        <ValidationPanel.status
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
          id={"#{@view.id}-validation-status"}
          problems={@desk_problems}
        />
        <ValidationPanel.button
          id={"#{@view.id}-validation-button"}
          problems={@desk_problems}
          pane={@view.pane}
          chain={@chain}
          index={@view.index}
          base={@base}
          perspective={Panes.perspective(assigns[:desk_uri])}
        />
        <%!-- Sanity's Comments, where TanStack has it: after Validation. --%>
        <CommentsPanel.button
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc]) and CommentsPanel.on?(assigns)}
          id={"#{@view.id}-comments-button"}
          pane={@view.pane}
          chain={@chain}
          index={@view.index}
          base={@base}
          perspective={Panes.perspective(assigns[:desk_uri])}
        />
        <%!-- The document's actions, none over a document that could not be
              read or was deleted. --%>
        <%!-- The document's references are in it too, each a link that opens
              the next pane: the TanStack Studio has no row of them. --%>
        <%!-- Its list is drawn after the inspectors, below (`DocMenu.list/1`). --%>
        <DocMenu.menu id={"#{@view.id}-actions"} items={header_items(assigns)} with_list={false} />
        <%!-- Sanity's "Split pane right": the same document again, beside
              this pane in its group (`Panes.split_right/3`). The desk edits
              the last pane, so the editor moves to the new one and this pane
              shows the document read-only. --%>
        <.link
          :if={!@edit_failed and !gone?(assigns) and !document_node?(@view.pane)}
          patch={@chain |> Panes.split_right(@view.index, @base) |> Panes.in_perspective(@chain)}
          class="dk-split icon-btn"
          data-desk-split-right
          aria-label={gettext("Split pane right")}
          data-tip={gettext("Split pane right")}
        >
          <BarkparkWeb.Icons.icon name="columns" size={14} />
        </.link>
        <FocusMode.button
          id={"#{@view.id}-focus"}
          index={@view.index}
          on={assigns[:desk_focus] == @view.index}
        />
        <%!-- In a split, "Close split pane" drops just this pane
              (`Panes.close_split/3`); the close link drops it and the panes
              to its right. --%>
        <.link
          :if={Panes.split?(@chain, @view.index)}
          patch={@chain |> Panes.close_split(@view.index, @base) |> Panes.in_perspective(@chain)}
          class="dk-split icon-btn"
          aria-label={gettext("Close split pane")}
          data-tip={gettext("Close split pane")}
          data-desk-close-split
        >
          <BarkparkWeb.Icons.icon name="x" size={14} />
        </.link>
        <a
          href={@chain |> Panes.close_from(@view.index, @base) |> Panes.in_perspective(@chain)}
          data-phx-link="patch"
          data-phx-link-state="push"
          class="dk-close icon-btn"
          aria-label={gettext("Close %{title}", title: @page_title)}
          data-tip={gettext("Close %{title}", title: @page_title)}
        >
          <span aria-hidden="true">×</span>
        </a>
      </div>
      <%!-- The editor opens the current document, whatever the URL asked for.
            The holder is always in the page: a note that came and went
            between the rows with ids would make the patch move the
            references and the editor below it. --%>
      <div id={"#{@view.id}-notes"}>
        <%!-- Not over a document the editor did not open: it has no current
              one, still holds the one before (the read failed), or the one
              it held was deleted. --%>
        <p
          :for={
            note <-
              (assigns[:editor_doc] && !@edit_failed && !gone?(assigns) &&
                 left_out(@view.pane, assigns)) || []
          }
          class="dk-note"
          data-desk-left-out
        >
          {note}
        </p>
        <%!-- Why Beta is not offered (duplicate block ids, blocks it cannot
              edit safely). The Studio says it in its toolbar row, which the
              desk hides (`Desk.Style`). --%>
        <p
          :if={!@edit_failed and !gone?(assigns) and assigns[:editor_blocks_identity_error]}
          class="dk-note"
          role="alert"
          data-desk-identity-error
        >
          {Components.beta_identity_error_message(@editor_blocks_identity_error)}
        </p>
        <Discarded.note
          :if={!@edit_failed and !gone?(assigns) and Discarded.note?(assigns)}
          dropped={Discarded.dropped?(assigns)}
          lost_text={Discarded.lost_text(assigns)}
          cleared={Discarded.cleared?(assigns)}
        />
        <%!-- A pending scheduled publish, and its Cancel schedule. With the
              draft changed since the approval: that it must be approved
              again, and the way to it. --%>
        <SchedulePublish.pending_line
          :if={!@edit_failed and !gone?(assigns) and SchedulePublish.pending(assigns) != nil}
          row={SchedulePublish.pending(assigns)}
          standing={SchedulePublish.standing(assigns)}
          approve?={is_nil(assigns[:desk_viewer]) and SchedulePublish.may_schedule?(assigns)}
          cancel?={is_nil(assigns[:desk_viewer])}
          zone={assigns[:time_zone]}
        />
      </div>
      <%!-- The TanStack Studio's title bar (`.doc-title-bar`): the title, and
            under it the views, Editor and JSON (Sanity's). JSON is the
            desk's Inspect dialog, so the tab opens it (`inspect=on`, as
            Ctrl+Alt+I). A singleton has one view, so no tabs, as Sanity's.
            The bar is always in the page (with an id): a row that came and
            went would make the patch rebuild the editor below it. --%>
      <div id={"#{@view.id}-title-bar"} class="doc-title-bar dk-title-bar">
        <%= if !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc]) do %>
          <div class="title-row">
            <span class="title">
              {if PublishedView.shown?(assigns), do: PublishedView.title(assigns), else: @page_title}
            </span>
          </div>
          <div :if={!document_node?(@view.pane)} class="view-tabs" role="tablist" aria-label={gettext("Views")}>
            <button type="button" role="tab" aria-selected="true" tabindex="0">{gettext("Editor")}</button>
            <button
              type="button"
              role="tab"
              aria-selected="false"
              tabindex="-1"
              phx-click={JS.push("desk-inspect", value: %{open: true})}
              data-desk-json-tab
            >
              {gettext("JSON")}
            </button>
          </div>
        <% end %>
      </div>
      <%!-- `pane-body` and `doc-form` are the names the TanStack specs know
            the document's form region by. --%>
      <%!-- `bp-desk-presence.js` draws the others here (`data-desk-others`,
            `PresenceOthers`): an avatar on the field each is in, and an
            above/below hint for one scrolled out of view. --%>
      <div id={"#{@view.id}-presence"} class="dk-presence-layer" phx-update="ignore" data-desk-presence-layer></div>
      <div id={"#{@view.id}-body"} class="pane-body doc-form dk-edit-body" style="flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column; padding: 0; overflow: hidden">
        <%!-- Sanity's Inspect (Ctrl+Alt+I), TanStack's place for it: a layer
              over this pane's form only, under its header and over its
              footer (`InspectDialog`). The holder is always here, as the
              notes' is. --%>
        <div id={"#{@view.id}-inspect"} class="dk-inspect-layer" data-desk-inspect-layer>
          <InspectDialog.dialog
            :if={assigns[:desk_inspect] == true and !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={inspect_dialog_id(@view.id, assigns[:desk_viewer])}
            title={@page_title}
            doc={ViewerClamp.for_viewer(@editor_doc, assigns[:editor_schema], assigns[:desk_viewer])}
            schema={assigns[:editor_schema]}
            caller={assigns[:desk_viewer] || assigns[:caller_context]}
          />
        </div>
        <%!-- The Studio's shell brings the page's main landmark; the card,
              drawn in its place, is it while the shell is away. --%>
        <div :if={@edit_failed} class="dk-note" role="main" data-desk-edit-failed>
          <p role="alert">{gettext("This document could not be read.")}</p>
          <button type="button" class="btn" phx-click="desk-edit-retry">
            {gettext("Retry")}
          </button>
        </div>
        <%!-- Deleted by someone else: no form is left to write it back. The
              page's notice (`LiveRefresh.gone_notice/1`) says it too. --%>
        <div :if={!@edit_failed and gone?(assigns)} class="dk-note" role="main" data-desk-edit-gone>
          <p>{gettext("This document has been deleted.")}</p>
          <RevisionView.restore_latest
            doc={PostIdentity.of(%{assigns: assigns})}
            revision={assigns[:desk_gone_latest]}
          />
        </div>
        <%!-- The Studio's own delete and unpublish modals are kept out of the
              desk: the desk draws its dialogs below, from the same assigns. --%>
        <%!-- An old revision (`rev`) is the Studio's form over its values
              (`RevisionView`); one that is not shown says so. So is the
              published version in the published perspective
              (`PublishedView`). Their fields sit in a disabled fieldset inside
              the shell (`ReadonlyFields`), under group tabs that still switch.
              The live form sits in the same holder: the holders after it keep
              their place when a History row is picked, so the row keeps the
              focus. Inside it, the form's box is keyed by what it draws
              (`form_key/1`). --%>
        <%!-- `role="none"`: the holder is never disabled itself (the
              read-only fields are, inside it), so it is no group a screen
              reader should name. --%>
        <fieldset
          id={"#{@view.id}-form-holder"}
          class="dk-revision-form"
          role="none"
          data-desk-revision-form={RevisionView.shown?(assigns)}
          data-desk-published-form={PublishedView.shown?(assigns)}
        >
          <button
            :if={RevisionView.shown?(assigns) and !@edit_failed and !gone?(assigns)}
            id={"#{@view.id}-revision-back"}
            type="button"
            class="btn-text"
            data-desk-revision-back
            aria-describedby={"#{@view.id}-revision-footer-stamp"}
            phx-click={
              JS.patch(
                HistoryPanel.path(@chain, @view.index, @base, Panes.perspective(assigns[:desk_uri]), %{
                  inspect: "history",
                  rev: nil
                })
              )
            }
          >
            <BarkparkWeb.Icons.desk_icon name="chevron-left" size={21} />
            {gettext("History")}
          </button>
          <div id={"#{@view.id}-form-box#{form_key(assigns)}"} class="dk-form-box" data-desk-form-box>
          <%= cond do %>
            <% @edit_failed or gone?(assigns) -> %>
            <% RevisionView.shown?(assigns) -> %>
              {shell(RevisionView.shell_assigns(assigns))}
            <% PublishedCanvas.shown?(assigns) -> %>
              <PublishedCanvas.view
                view={@desk_published_view}
                kind={@editor_view}
                dataset={@dataset}
                user_id={assigns[:user_id]}
              />
            <% PublishedView.shown?(assigns) -> %>
              {shell(PublishedView.shell_assigns(assigns))}
            <% RevisionView.missing?(assigns) -> %>
              <p class="dk-note" role="alert" data-desk-revision-missing>
                {gettext("This revision can't be found. Pick another entry in the history.")}
              </p>
            <% true -> %>
              {shell(
                assigns
                |> assign(show_delete: false, show_unpublish_guard: false, show_discard: false)
                |> HistoryPanel.waiting()
              )}
          <% end %>
          </div>
        </fieldset>
        <%!-- The inspector's holder (TanStack's `aside` beside the form:
              validation, history, incoming references). Hidden until an
              inspector fills it; `data-inspect` is the pane's `inspect` from
              the URL, which says which one. Incoming references is the first
              (`IncomingRefs`), and never over a document that could not be
              read or was deleted. --%>
        <IncomingRefs.holder
          id={"#{@view.id}-inspector"}
          panel={if(@edit_failed or gone?(assigns), do: nil, else: assigns[:desk_incoming])}
          inspect={inspector(@view.pane)}
          chain={@chain}
          index={@view.index}
          base={@base}
          menu_button={"#{@view.id}-actions-button"}
          perspective={Panes.perspective(assigns[:desk_uri])}
        />
        <%!-- The History inspector, in the same place (`HistoryPanel`). --%>
        <HistoryPanel.holder
          id={"#{@view.id}-history"}
          panel={if(@edit_failed or gone?(assigns), do: nil, else: assigns[:desk_history])}
          pane={@view.pane}
          chain={@chain}
          index={@view.index}
          base={@base}
          menu_button={"#{@view.id}-actions-button"}
          perspective={Panes.perspective(assigns[:desk_uri])}
          review={assigns[:desk_review]}
          schema={assigns[:editor_schema]}
          viewer={assigns[:desk_viewer]}
        />
        <%!-- The Validation inspector, in the same place beside the form
              (`ValidationPanel`): one `inspect` in the URL, so one of the
              two at a time. --%>
        <ValidationPanel.holder
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
          id={"#{@view.id}-validation"}
          button={"#{@view.id}-validation-button"}
          problems={@desk_problems}
          pane={@view.pane}
          chain={@chain}
          index={@view.index}
          base={@base}
          perspective={Panes.perspective(assigns[:desk_uri])}
          schema={assigns[:editor_schema]}
          nav_group={assigns[:nav_group]}
          form={assigns[:editor_form]}
        />
        <%!-- The Comments inspector (`CommentsPanel`), in the same place. --%>
        <CommentsPanel.holder
          :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc]) and CommentsPanel.on?(assigns)}
          id={"#{@view.id}-comments"}
          button={"#{@view.id}-comments-button"}
          parent={assigns}
          pane={@view.pane}
          chain={@chain}
          index={@view.index}
          base={@base}
          perspective={Panes.perspective(assigns[:desk_uri])}
        />
        <%!-- The desk's own dialogs for the Studio's document actions
              (`DocDialog`): the Studio's handlers open and close them. The
              holder is always here, as the notes' is. --%>
        <div id={"#{@view.id}-dialogs"} data-desk-dialogs>
          <DeleteDialog.dialog
            :if={assigns[:show_delete] == true and !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={"#{@view.id}-delete-dialog"}
            title={@page_title}
            published?={DocStatus.state(assigns).published?}
            rows={DocDialog.rows(assigns[:desk_used_in])}
            base={@base}
          />
          <CommentActions.delete_dialog
            :if={!@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={"#{@view.id}-comment-delete-dialog"}
            parent={assigns}
          />
          <UnpublishDialog.dialog
            :if={assigns[:show_unpublish_guard] == true and !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={"#{@view.id}-unpublish-dialog"}
            title={@page_title}
            rows={DocDialog.rows(assigns[:desk_used_in])}
            base={@base}
            return_to={"#{@view.id}-actions-button"}
          />
          <SchedulePublish.dialog
            :if={SchedulePublish.open?(assigns) and !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={"#{@view.id}-schedule-dialog"}
            title={@page_title}
            error={@desk_schedule.error}
            at={SchedulePublish.planned_at(assigns)}
            zone={assigns[:time_zone]}
          />
          <DiscardDialog.dialog
            :if={assigns[:show_discard] == true and !@edit_failed and !gone?(assigns) and is_map(assigns[:editor_doc])}
            id={"#{@view.id}-discard-dialog"}
            return_to={"#{@view.id}-actions-button"}
          />
        </div>
      </div>
      <%!-- The header menu's list, after the inspectors: the open panel's
            heading comes first in the page (`DocMenu.list/1`). Outside the
            edit body, so the body's narrow-History rule (`HistoryPanel`:
            under 600 px only the inspector shows) never hides it. --%>
      <DocMenu.list id={"#{@view.id}-actions"} items={header_items(assigns)} />
      <%!-- Sanity's pane footer: what happened last, Publish, and the same
            actions behind its own "…" ("Open document actions"),
            `Desk.DocFooter`. It is the pane's last child, so its coming and
            going moves nothing. --%>
      <%!-- While an old revision is shown, its own footer: when it is from,
            and Revert to revision (`RevisionView`). --%>
      <RevisionView.footer
        :if={RevisionView.shown?(assigns) and !@edit_failed and !gone?(assigns)}
        id={"#{@view.id}-revision-footer"}
        revision={@desk_revision}
        menu_button={"#{@view.id}-actions-button"}
        seen_rev={BarkparkWeb.Studio.StudioLive.Handlers.History.seen_rev(assigns)}
      />
      <%!-- The published version's footer (`PublishedView`): its words and
            Unpublish, no "…", as TanStack's `PublishedFooter`. --%>
      <div
        :if={PublishedView.shown?(assigns) and !@edit_failed and !gone?(assigns)}
        id={"#{@view.id}-footer"}
        class="dk-edit-footer doc-footer"
      >
        <BarkparkWeb.Studio.Desk.DocFooter.bar
          id={"#{@view.id}-footer"}
          status={PublishedView.status(assigns)}
          menu_button={"#{@view.id}-actions-button"}
          perspective={:published}
          published?={PublishedView.published?(assigns)}
          unpublish?={is_nil(assigns[:desk_viewer]) and footer_perspective(assigns) == :published and !BarkparkWeb.Studio.Caps.publish_affordance_refused?(assigns)}
        />
      </div>
      <% items =
        if @edit_failed or gone?(assigns) or RevisionView.shown?(assigns) or
             PublishedView.shown?(assigns),
           do: [],
           else: NewDoc.offered(DocMenu.items(assigns), assigns) %>
      <div :if={items != []} id={"#{@view.id}-footer"} class="dk-edit-footer doc-footer">
        <BarkparkWeb.Studio.Desk.DocFooter.bar
          id={"#{@view.id}-footer"}
          status={BarkparkWeb.Studio.Desk.DocFooter.status(assigns)}
          publish={Enum.find(items, &(&1.event == "publish"))}
          menu_button={"#{@view.id}-footer-actions-button"}
          perspective={footer_perspective(assigns)}
          published?={DocStatus.state(assigns).published?}
          blocked={ValidationPanel.blocking(@desk_problems)}
          seen_at={BarkparkWeb.Studio.Desk.DocFooter.seen_at(assigns)}
          review={
            HistoryPanel.path(@chain, @view.index, @base, Panes.perspective(assigns[:desk_uri]), %{
              inspect: "review",
              rev: nil
            })
          }
        />
        <DocMenu.menu
          id={"#{@view.id}-footer-actions"}
          items={
            HistoryPanel.with_item(
              items,
              @chain,
              @view.index,
              @base,
              Panes.perspective(assigns[:desk_uri])
            )
          }
          place={:footer}
        />
      </div>
    </section>
    """
  end
end
