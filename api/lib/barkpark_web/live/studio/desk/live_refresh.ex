defmodule BarkparkWeb.Studio.Desk.LiveRefresh do
  @moduledoc """
  The desk slice's live updates: someone else saved (`BarkparkWeb.Studio.DeskLive`).

  Every document change in the dataset is announced on one of two topics
  (`Content.Broadcast`: the workspace's own, or the shared layer's). The
  panes that show the changed type read again, a moment later so a burst of
  saves is one read.

  A pane that is asked to read again drops the read it had in flight, so a
  steady stream of changes (an import, a bulk publish) must not ask faster
  than a read can land. The wait before a read doubles while changes keep
  arriving right behind the last read, up to `@refresh_max_ms`, and falls back
  to `@refresh_after_ms` as soon as the stream pauses. The last change is
  always followed by one read.

  `DeskLive` keeps the `handle_info/2` clauses and hands each one here; this
  module owns the `topics`, `stale`, `refresh_timer`, `refresh_gap` and `last_read_ms` assigns.
  """

  use BarkparkWeb, :html

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, send_update: 2]

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.Presence
  alias BarkparkWeb.Studio.Desk.IncomingRefs
  alias BarkparkWeb.Studio.Desk.EditorHost
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.Desk.ItemRefs
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.PresenceField
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.Desk.Tree
  alias BarkparkWeb.Studio.DocTitle
  alias BarkparkWeb.Studio.PresenceState
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Paths
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  require Logger

  @refresh_after_ms 120
  # A change this soon after a read means more are coming: wait longer.
  @storm_within_ms 250
  @refresh_max_ms 1_920

  @doc "The assigns this module owns, empty."
  def init(socket) do
    assign(socket,
      topics: [],
      stale: MapSet.new(),
      viewer_recheck_pending: false,
      refresh_timer: nil,
      refresh_gap: @refresh_after_ms,
      last_read_ms: nil
    )
  end

  @doc """
  Listens to the dataset's two list topics and joins its presence room, and
  leaves the last dataset's.
  """
  def subscribe(socket, dataset) do
    socket
    |> assign_new(:desk_gone, fn -> %{} end)
    |> assign_new(:desk_retries, fn -> %{} end)
    |> subscribe_lists(dataset)
    |> join(dataset)
  end

  defp subscribe_lists(socket, dataset) do
    ws = socket.assigns[:current_workspace]

    topics =
      [Broadcast.global_list_topic(dataset)] ++
        if(is_map(ws) and is_binary(ws.id),
          do: [Broadcast.workspace_list_topic(dataset, ws.id)],
          else: []
        )

    if connected?(socket) and topics != socket.assigns.topics do
      Enum.each(socket.assigns.topics, &Phoenix.PubSub.unsubscribe(Barkpark.PubSub, &1))
      Enum.each(topics, &Phoenix.PubSub.subscribe(Barkpark.PubSub, &1))
      socket |> listen() |> assign(:topics, topics)
    else
      socket
    end
  end

  @doc """
  A `{:document_changed, msg}` arrived: remember what went stale and ask for
  one `:desk_refresh` a moment later. Another tenant's frame is dropped.
  """
  def changed(socket, %{type: type, doc_id: doc_id} = msg) do
    if ours?(msg, socket) do
      stale = MapSet.put(socket.assigns.stale, {type, Content.published_id(doc_id)})

      if socket.assigns.refresh_timer do
        assign(socket, :stale, stale)
      else
        gap = gap(socket.assigns.refresh_gap, socket.assigns.last_read_ms)
        timer = Process.send_after(self(), :desk_refresh, gap)
        assign(socket, stale: stale, refresh_timer: timer, refresh_gap: gap)
      end
    else
      socket
    end
  end

  @doc """
  `:desk_refresh` fired: every stale pane but the one being edited reads
  again. A document pane is stale when its own document changed, or a
  document of a type its references can point at: it shows their titles (J23).
  A list pane is stale when a document of its type changed, or of a type its
  rows' preview reads through a reference (`author.name`).
  The pane being edited keeps its form; its reference strip reads again on
  the same rule (`EditorHost.refs_changed/1`).
  """
  def refresh(socket) do
    cancel_pending_timer(socket)

    stale = socket.assigns.stale
    types = MapSet.new(stale, &elem(&1, 0))

    comments_changed? =
      MapSet.member?(types, FieldComments.type_name()) or MapSet.member?(types, "comment")

    panes =
      for %{pane: pane, id: id, index: index} <- socket.assigns.desk_panes,
          index != socket.assigns.active,
          stale?(pane, stale, types) or refers?(pane, types, socket.assigns),
          do: {id, pane}

    active_due? =
      active_doc_due?(socket.assigns, stale, types) or
        (comments_changed? and is_tuple(socket.assigns[:editing]))

    before_viewer = socket.assigns[:desk_viewer]

    # Who a document pane's read redacts for, asked again (`ViewerClamp.viewer/1`).
    # The page's render hands it to the panes, before the refreshes below run
    # (they are queued); a refresh carries no viewer, so one queued before a
    # seat cut cannot put the old one back after a patch drew the pane anew.
    # When only the active document is due, the viewer is still rechecked so
    # `desk_viewer`, `editor_doc`, `editor_form`, `page_title`, `desk_gone`,
    # `InspectDialog`, and `DocClip` drop writer-era state without querying on
    # unrelated no-op refreshes.
    # A store outage must not crash the desk: skip document pane refreshes when
    # the viewer cannot be asked (matching Retry).
    {panes, viewer_state, socket} = refresh_panes(socket, panes, active_due?)

    for {id, _pane} <- panes, do: send_update(PaneComponent, id: id, refresh: true)

    viewer_changed? =
      match?({:ok, _}, viewer_state) and socket.assigns[:desk_viewer] != before_viewer

    socket =
      if viewer_changed? or editor_refers?(socket.assigns, types),
        do: refresh_editor_refs(socket, viewer_state),
        else: socket

    socket =
      if viewer_state != :error and (comments_changed? or viewer_changed?),
        do: FieldComments.refresh(socket),
        else: socket

    next_stale =
      if viewer_state == :error or socket.assigns[:viewer_recheck_pending] == true,
        do: stale,
        else: MapSet.new()

    assign(socket,
      stale: next_stale,
      refresh_timer: nil,
      last_read_ms: System.monotonic_time(:millisecond)
    )
  end

  defp cancel_pending_timer(%{assigns: %{refresh_timer: ref}}) when is_reference(ref) do
    case Process.cancel_timer(ref, async: false, info: true) do
      false ->
        # Timer already expired before cancellation and may have placed a
        # now-superseded `:desk_refresh` in this process's mailbox; drain
        # that single tick so it does not trigger an extra unscheduled refresh.
        receive do
          :desk_refresh -> :ok
        after
          0 -> :ok
        end

      _remaining_ms ->
        :ok
    end
  end

  defp cancel_pending_timer(_socket), do: :ok

  defp refresh_panes(socket, panes, active_due?) do
    if active_due? or Enum.any?(panes, fn {_, pane} -> pane.kind in [:doc, :list] end) do
      case fresh_viewer(socket, "desk refresh") do
        {:ok, viewer} ->
          updated = assign_viewer(socket, viewer)

          if updated.assigns[:desk_viewer] == viewer do
            {panes, {:ok, viewer}, assign(updated, :viewer_recheck_pending, false)}
          else
            {panes, :error, assign(updated, :viewer_recheck_pending, true)}
          end

        # The store cannot say who the viewer is (it is down). Fail closed by
        # dropping writer-era viewer state and skipping document pane refreshes
        # so no read runs for a viewer not asked; non-doc panes still refresh,
        # and the desk stays mounted with a pending recheck for the next refresh.
        :error ->
          {Enum.reject(panes, fn {_, pane} -> pane.kind in [:doc, :list] end), :error,
           socket
           |> assign_viewer(Barkpark.Content.CallerContext.anonymous())
           |> assign(:viewer_recheck_pending, true)}
      end
    else
      {panes, :unasked, socket}
    end
  end

  defp active_doc_due?(assigns, stale, types) do
    active = assigns[:active]

    active_pane? =
      is_integer(active) and
        Enum.any?(assigns[:desk_panes] || [], fn
          %{index: ^active, pane: %{kind: :doc} = pane} ->
            stale?(pane, stale, types) or refers?(pane, types, assigns)

          _ ->
            false
        end)

    active_pane? or
      assigns[:viewer_recheck_pending] == true or
      is_map(assigns[:desk_published_view]) or
      is_map(assigns[:desk_revision]) or
      is_map(assigns[:desk_review])
  end

  defp refresh_editor_refs(socket, :error), do: socket

  defp refresh_editor_refs(socket, :unasked) do
    case fresh_viewer(socket, "desk refresh") do
      {:ok, viewer} ->
        updated = assign_viewer(socket, viewer)

        if updated.assigns[:desk_viewer] == viewer do
          updated
          |> assign(:viewer_recheck_pending, false)
          |> refresh_editor_refs({:ok, viewer})
        else
          assign(updated, :viewer_recheck_pending, true)
        end

      :error ->
        socket
        |> assign_viewer(Barkpark.Content.CallerContext.anonymous())
        |> assign(:viewer_recheck_pending, true)
    end
  end

  defp refresh_editor_refs(socket, {:ok, viewer}) do
    EditorHost.refs_changed(socket)
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "desk refresh: editor references not read again, the store failed: " <>
          Exception.message(e)
      )

      if is_nil(viewer) do
        assign(socket, :viewer_recheck_pending, true)
      else
        socket
        |> EditorHost.clear_ref_caches()
        |> Phoenix.LiveView.push_event("desk:ref-targets", %{refs: [], reset: true})
        |> assign(:viewer_recheck_pending, true)
      end
  end

  # The wait before the next read: twice the last one when this change came
  # right behind a read, the short one otherwise.
  defp gap(last, last_read_ms) when is_integer(last_read_ms) do
    if System.monotonic_time(:millisecond) - last_read_ms < @storm_within_ms,
      do: min(last * 2, @refresh_max_ms),
      else: @refresh_after_ms
  end

  defp gap(_last, _last_read_ms), do: @refresh_after_ms

  defp stale?(%{kind: :list, type: type}, _stale, types), do: MapSet.member?(types, type)

  defp stale?(%{kind: :doc, type: type, id: id}, stale, _types),
    do: MapSet.member?(stale, {type, id})

  defp stale?(_pane, _stale, _types), do: false

  @doc """
  Per document type, the types its panes show through a reference: `:doc`,
  a document pane's reference fields (it shows their titles); `:list`, what
  a list row's preview reads (`author.name`). `:any` when a reference names
  no type. Read once with the desk's tree, so a refresh asks the store for
  no schema.
  """
  @spec targets(String.t(), keyword()) :: %{
          String.t() => %{doc: MapSet.t() | :any, list: MapSet.t() | :any}
        }
  def targets(dataset, scope) do
    for schema <- Content.list_schemas(dataset, scope), into: %{} do
      {schema.name, %{doc: Refs.target_types(schema), list: Refs.preview_target_types(schema)}}
    end
  end

  # A document pane's reference fields, or a list's row previews, can point at
  # a changed type (J23). Read from the targets the desk read with its tree:
  # the page does not hold the pane's data, and a burst of saves elsewhere
  # costs no schema read.
  defp refers?(%{kind: kind, type: type} = pane, types, assigns)
       when kind in [:doc, :list] and is_binary(type) do
    targets = (MapSet.size(types) > 0 and pane[:untyped] != true) && desk_targets(assigns, type)

    case targets && targets[kind] do
      :any -> true
      %MapSet{} = targets -> not MapSet.disjoint?(targets, types)
      _ -> false
    end
  end

  defp refers?(_pane, _types, _assigns), do: false

  defp desk_targets(%{desk: %{targets: %{} = targets}}, type), do: targets[type]
  defp desk_targets(_assigns, _type), do: nil

  # The editor's references can point at a changed type: read from the
  # schema the editor holds (top-level reference fields and reference
  # subfields inside object arrays).
  defp editor_refers?(%{editor_schema: %{} = schema}, types) do
    MapSet.size(types) > 0 and
      (refers_types?(Refs.target_types(schema), types) or
         refers_types?(ItemRefs.target_types(schema), types))
  end

  defp editor_refers?(_assigns, _types), do: false

  defp refers_types?(:any, _types), do: true
  defp refers_types?(%MapSet{} = targets, types), do: not MapSet.disjoint?(targets, types)
  defp refers_types?(_targets, _types), do: false

  # Another workspace's frame on the shared topic, or a sibling project's
  # document with the same id, is not this desk's (as StudioLive refuses them).
  defp ours?(msg, socket) do
    ws = socket.assigns[:current_workspace]
    proj = socket.assigns[:current_project]

    Shared.own_tenant?(msg, is_map(ws) && ws.id) and
      not (is_binary(msg[:project_id]) and is_map(proj) and is_binary(proj.id) and
             msg.project_id != proj.id)
  end

  # ── Presence ─────────────────────────────────────────────────────────────
  #
  # The hosted editor (`StudioLive`) joins the presence room and tracks its
  # document only when it loads one, so a desk showing lists only was in
  # nobody's room, and closing the document pane left its document tracked.
  # The page joins the room itself, as the Studio's own desk does: on the
  # first URL (and a new dataset) it is tracked browsing; the editor then
  # tracks the document it loads; a URL with no document to edit tracks it
  # browsing again. The room, the meta and `presence_diff` are the Studio's
  # (`Shared.track_presence/1`, `Lifecycle.presence_diff/2`), so the navbar's
  # "who's online" and the editor's dots read the same `presences`.

  defp join(socket, dataset) do
    user_id = socket.assigns[:user_id]

    if connected?(socket) and is_binary(user_id) do
      topic =
        PresenceState.topic(
          id(socket.assigns[:current_workspace]),
          id(socket.assigns[:current_project]),
          dataset
        )

      old = socket.assigns[:presence_topic]

      cond do
        topic != old ->
          if old do
            Presence.untrack(self(), old, user_id)
            Phoenix.PubSub.unsubscribe(Barkpark.PubSub, old)
          end

          Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
          browse(socket, topic, user_id, dataset)

        leaves_document?(socket, dataset) ->
          browse(socket, topic, user_id, dataset)

        true ->
          socket
      end
    else
      # The first render is not in the room; `presence_session` is read by
      # the page's render all the same.
      assign_new(socket, :presence_session, fn -> nil end)
    end
  end

  # Tracked on no document: the Studio's meta with `doc_id` and `type` nil.
  defp browse(socket, topic, user_id, dataset) do
    meta = %{
      doc_id: nil,
      type: nil,
      dataset: dataset,
      project_id: id(socket.assigns[:current_project]),
      name: socket.assigns[:user_name],
      color: socket.assigns[:user_color],
      joined_at: System.system_time(:second),
      session_id: socket.id
    }

    case Presence.track(self(), topic, user_id, meta) do
      {:ok, _ref} ->
        :ok

      {:error, {:already_tracked, _pid, _topic, _key}} ->
        Presence.update(self(), topic, user_id, meta)
    end

    assign(socket,
      presence_topic: topic,
      presence_session: socket.id,
      presences: PresenceState.list(topic)
    )
  end

  @doc """
  The field this page's user has focused in the open document, carried in
  the page's presence meta as `:field`: the TanStack Studio's path
  (`excerpt`, `meta.rows[_key=="r1"].rt`), which `/api/presence` hands its
  Studio as well. `bp-desk-presence.js` sends it on focus, and nil when the
  focus leaves the form. The meta takes the path as `PresenceField.clean/2`
  prints it from the open document's schema, never the text sent: a path
  the schema does not name changes nothing. The send names the document it
  was taken in, and one that lands after the editor moved to another is
  dropped. A move to another document tracks a fresh meta, with no field
  (`Shared.track_presence/1`).
  """
  def put_field(socket, doc, path) do
    topic = socket.assigns[:presence_topic]
    user_id = socket.assigns[:user_id]
    field = path && PresenceField.clean(path, socket.assigns[:editor_schema])

    if connected?(socket) and is_binary(topic) and is_binary(user_id) and
         open?(socket.assigns[:editor_doc], doc) and (is_nil(path) or is_binary(field)) do
      Presence.update(self(), topic, user_id, &Map.put(&1, :field, field))
    end

    socket
  end

  defp open?(%{doc_id: id}, doc) when is_binary(id) and is_binary(doc),
    do: Content.published_id(id) == Content.published_id(doc)

  defp open?(_editor_doc, _doc), do: false

  # The editor is on a document and the URL being handled edits none (its
  # last pane closed, a list or menu took its place). `subscribe/2` runs
  # before the page assigns the new chain, so the chain is read from the URL
  # the chrome's `:handle_params` hook just put in `current_path`.
  defp leaves_document?(socket, dataset) do
    socket.assigns[:editing] != nil and
      case chain(socket, dataset) do
        {:ok, chain} -> EditorHost.target(chain, dataset) == nil
        :unknown -> false
      end
  end

  defp chain(socket, dataset) do
    base = Paths.studio_path(socket.assigns[:scope_prefix], ["_desk"], dataset)

    with %{root: root} <- socket.assigns[:desk],
         path when is_binary(path) <- socket.assigns[:current_path],
         {:ok, splat} <- splat(path, base) do
      {:ok, Tree.parse(splat, root)}
    else
      _ -> :unknown
    end
  end

  defp splat(base, base), do: {:ok, ""}

  defp splat(path, base) do
    if String.starts_with?(path, base <> "/"),
      do: {:ok, path |> String.replace_prefix(base <> "/", "") |> URI.decode()},
      else: :unknown
  end

  defp id(%{id: id}) when is_binary(id), do: id
  defp id(_), do: nil

  @doc """
  The other people on each document of `dataset`, by published id: what a
  list row marks. `session` (the page's `presence_session`) is left out.
  """
  def on_rows(presences, dataset, session) do
    presences
    |> Enum.filter(
      &(is_binary(&1[:doc_id]) and &1[:dataset] == dataset and &1[:session_id] != session)
    )
    |> Enum.group_by(& &1.doc_id)
  end

  @doc "A list row's mark: one dot per other person who has its document open."
  attr :people, :list, default: []

  def row_mark(assigns) do
    ~H"""
    <span
      :if={@people != []}
      class="dk-row-presence"
      style="display: inline-flex; align-items: center; margin-left: auto"
      role="img"
      aria-label={label(@people)}
    >
      <span :for={p <- @people} class="presence-dot-sm" style={"background: #{p.color}"}></span>
    </span>
    """
  end

  defp label(people) do
    case Enum.map(people, &(&1[:name] || gettext("User"))) do
      [one] -> gettext("%{name} is editing", name: one)
      many -> gettext("%{names} are editing", names: Enum.join(many, ", "))
    end
  end

  # ── a pane whose read failed, and a document someone else deleted ──────────
  #
  # Both are the page's to notice, so they ride one `:handle_info` hook,
  # attached with the first subscription (a connected page only). It owns
  # `{:desk_pane_failed, id}` (a pane's read failed: the pane sends it),
  # `{:desk_pane_retry, id}` (this module's own timer) and
  # `{:desk_pane_retry_click, id}` (a document pane's Retry button, so its
  # read takes a viewer asked afresh); it looks at, and passes
  # on, `{:desk_pane_title, id, _}` (a pane's read landed) and
  # `{:document_changed, msg}`. Assigns: `desk_retries` and `desk_gone`.

  # J50, as Sanity's document list does it (useDocumentList.ts): a failed read
  # tries again at once, then after 1 s, 2 s, ... ten times, then waits for Retry.
  @retry_waits_ms for n <- 0..9, do: n * 1_000

  @doc """
  The waits before each automatic read of a failed pane, in order; after the
  last one the pane keeps its card and Retry. A pane's read that lands starts
  the count again. Test seam: `config :barkpark, #{inspect(__MODULE__)}, retry_waits_ms: [...]`.
  """
  def retry_waits_ms,
    do: Application.get_env(:barkpark, __MODULE__, [])[:retry_waits_ms] || @retry_waits_ms

  defp listen(%{assigns: %{topics: []}} = socket),
    do: attach_hook(socket, :desk_live_refresh, :handle_info, &on_info/2)

  defp listen(socket), do: socket

  defp on_info({:desk_pane_failed, id}, socket), do: {:halt, failed(socket, id)}

  defp on_info({:desk_pane_retry, id}, socket) do
    if Map.has_key?(socket.assigns.desk_retries, id),
      do: {:halt, retry(socket, id, true)},
      else: {:halt, socket}
  end

  defp on_info({:desk_pane_retry_click, id}, socket), do: {:halt, retry(socket, id, :retry)}

  defp on_info({:desk_pane_title, id, _title, viewer}, socket) do
    if pane_title_viewer_matches?(socket.assigns, id, viewer),
      do: {:cont, landed(socket, id)},
      else: {:cont, socket}
  end

  defp on_info({:document_changed, %{type: _, doc_id: _} = msg}, socket),
    do: {:cont, note_gone(socket, msg)}

  defp on_info(_message, socket), do: {:cont, socket}

  defp failed(socket, id) do
    tries = Map.get(socket.assigns.desk_retries, id, 0)

    case Enum.at(retry_waits_ms(), tries) do
      nil ->
        socket

      wait ->
        Process.send_after(self(), {:desk_pane_retry, id}, wait)
        assign(socket, :desk_retries, Map.put(socket.assigns.desk_retries, id, tries + 1))
    end
  end

  # The pane may have closed meanwhile, or become the editor's. `how` is the
  # pane's `refresh:` (`PaneComponent.update/2`): `:retry` for its button.
  defp retry(socket, id, how) do
    case Enum.find(
           socket.assigns.desk_panes,
           &(&1.id == id and &1.index != socket.assigns.active)
         ) do
      %{pane: %{kind: :doc}} ->
        # Asked fresh (`ViewerClamp.viewer/1`): the seat may have been cut
        # while the failed read waited to retry. The page's render hands it
        # to the pane before the queued refresh runs; a change drops the
        # pane's old data and reads for the new viewer.
        case fresh_viewer(socket, "desk pane retry") do
          {:ok, viewer} ->
            before_viewer = socket.assigns[:desk_viewer]
            send_update(PaneComponent, id: id, refresh: how)
            socket = assign_viewer(socket, viewer)

            if socket.assigns[:desk_viewer] != before_viewer,
              do: refresh_editor_refs(socket, {:ok, socket.assigns[:desk_viewer]}),
              else: socket

          # The store cannot say who the viewer is (it is down: the same
          # outage the read failed on). No read is started, so none runs for
          # a viewer not asked; the pane keeps its card and Retry, and the
          # next automatic try is counted as if this one had failed.
          :error ->
            failed(socket, id)
        end

      %{} ->
        send_update(PaneComponent, id: id, refresh: how)
        socket

      nil ->
        assign(socket, :desk_retries, Map.delete(socket.assigns.desk_retries, id))
    end
  end

  # `ViewerClamp.viewer/1` reads the seat (membership, token, grants) in this,
  # the page's, process. A store outage raises there, and raised here it took
  # the whole desk down, every pane with it (#35937 rounds 3–4). Only the
  # store's failures are caught (the connection, or Postgres refusing the
  # query): anything else is a bug and still raises.
  defp fresh_viewer(socket, context) do
    {:ok, ViewerClamp.viewer(socket)}
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("#{context}: viewer not asked, the store failed: " <> Exception.message(e))
      :error
  end

  @doc """
  Replaces cached deletion-notice titles with document IDs when transitioning to
  a restricted viewer so no writer-era private title survives in `desk_gone`.
  """
  def sanitize_gone(gone) when is_map(gone) do
    Map.new(gone, fn {{type, id}, _title} -> {{type, id}, id} end)
  end

  def sanitize_gone(_gone), do: %{}

  @doc """
  Updates `desk_viewer` and, when transitioning to a restricted viewer, drops
  cached writer-era titles/confirmations and projects the open editor's
  document and form through the new viewer (`EditorHost.clamp_for_viewer/2`).
  """
  def sync_viewer(socket, viewer), do: assign_viewer(socket, viewer)

  @doc """
  `sync_viewer/2` plus refreshing editor reference targets (`active_refs`,
  `desk:ref-targets`, and `desk_item_refs`) when the viewer changed, so an
  out-of-band live viewer recheck (e.g. copy or preview toggle) never leaves
  reference caches on writer titles.
  """
  def sync_viewer_with_refs(socket, viewer) do
    before_viewer = socket.assigns[:desk_viewer]
    socket = assign_viewer(socket, viewer)

    if socket.assigns[:desk_viewer] != before_viewer,
      do: refresh_editor_refs(socket, {:ok, socket.assigns[:desk_viewer]}),
      else: socket
  end

  # When the page moves to a restricted viewer, drop cached document titles and
  # clamp the open editor so pending post-demotion renders never reuse a
  # writer's private values via `[data-desk-form-box]`, `hint`, FocusMode
  # breadcrumbs, `desk_gone`, `desk_bulk_confirm`, or `page_title`.
  # When a restricted viewer regains write access (`%CallerContext{}` -> `nil`),
  # reload the active draft and published versions under the newly verified
  # permissions so `desk_changes` and writer form state restore cleanly.
  defp assign_viewer(socket, viewer) do
    previous_viewer = Map.get(socket.assigns, :desk_viewer)

    cond do
      viewer == previous_viewer ->
        socket

      not is_nil(viewer) ->
        views =
          Enum.map(socket.assigns[:desk_panes] || [], fn
            %{pane: %{kind: :doc} = pane, node: node} = view ->
              %{view | title: PaneComponent.provisional_title(pane, node)}

            view ->
              view
          end)

        doc_ids = for %{id: id, pane: %{kind: :doc}} <- views, do: id
        titles = Map.drop(socket.assigns[:titles] || %{}, doc_ids)
        gone = sanitize_gone(socket.assigns[:desk_gone])

        socket
        |> assign(:desk_viewer, viewer)
        |> assign(:desk_panes, views)
        |> assign(:titles, titles)
        |> assign(:doc_titles, %{})
        |> assign(:warm, %{})
        |> assign(:warm_next, nil)
        |> assign(:desk_opened, %{})
        |> assign(:desk_gone, gone)
        |> assign(desk_bulk_confirm: nil, desk_search_hits: [], desk_used_in: nil)
        |> EditorHost.clamp_for_viewer(viewer)
        |> IncomingRefs.reclamp()
        |> assign_redacted_page_title(views, titles, viewer)

      true ->
        case EditorHost.restore_for_writer(socket, previous_viewer) do
          {:ok, restored} ->
            assign_redacted_page_title(
              IncomingRefs.reclamp(restored),
              restored.assigns[:desk_panes] || [],
              restored.assigns[:titles] || %{},
              nil
            )

          :error ->
            socket
        end
    end
  end

  defp assign_redacted_page_title(
         %{assigns: %{desk_tool: :vision}} = socket,
         _views,
         _titles,
         _viewer
       ),
       do: socket

  defp assign_redacted_page_title(socket, views, titles, viewer) do
    case List.last(views) do
      nil ->
        socket

      %{index: index, pane: %{kind: :doc}} = last ->
        title =
          case socket.assigns do
            %{active: ^index, editor_doc: %{} = doc} ->
              schema = socket.assigns[:editor_schema]
              seen = Lifecycle.seen_doc(socket.assigns) || doc
              seen |> ViewerClamp.for_viewer(schema, viewer) |> DocTitle.header(schema)

            _ ->
              titles[last.id] || Map.get(last, :title)
          end

        if is_binary(title), do: assign(socket, :page_title, title), else: socket

      last ->
        case titles[last.id] || Map.get(last, :title) do
          title when is_binary(title) -> assign(socket, :page_title, title)
          _ -> socket
        end
    end
  end

  defp landed(socket, id),
    do: assign(socket, :desk_retries, Map.delete(socket.assigns.desk_retries, id))

  defp pane_title_viewer_matches?(assigns, id, viewer) do
    case Enum.find(assigns[:desk_panes] || [], &(&1.id == id)) do
      %{pane: %{kind: kind}} when kind in [:doc, :list] -> viewer == assigns[:desk_viewer]
      %{} -> true
      nil -> false
    end
  end

  # J32. A delete names one row (`drafts.x` or `x`), and discarding a draft is
  # announced the same way while the published document stays, so a delete of
  # a document on the desk is checked against the store. Any other change to
  # it (a restore, someone writing it again) means it is back.
  @gone_mutations ~w(delete discardDraft)

  defp note_gone(socket, %{type: type, doc_id: doc_id} = msg) do
    id = Content.published_id(doc_id)
    gone = socket.assigns.desk_gone

    cond do
      not ours?(msg, socket) ->
        socket

      msg[:mutation] not in @gone_mutations ->
        assign(socket, :desk_gone, Map.delete(gone, {type, id}))

      shown?(socket.assigns.desk_panes, type, id) and missing?(socket, type, id) ->
        title = gone_title(socket, msg, type, id)
        assign(socket, :desk_gone, Map.put(gone, {type, id}, title))

      true ->
        socket
    end
  end

  defp shown?(views, type, id),
    do: Enum.any?(views, &(match?(%{pane: %{kind: :doc, id: ^id}}, &1) and doc_type(&1, type)))

  defp gone_title(socket, msg, type, id) do
    raw_doc = msg[:doc]

    title =
      case fresh_viewer(socket, "desk delete notice") do
        {:ok, nil} ->
          get_in(msg, [:doc, :title])

        {:ok, viewer} when is_map(raw_doc) ->
          %{dataset: dataset, scope: scope} = socket.assigns

          case Content.resolve_schema(type, dataset, scope) do
            {:ok, schema} -> ViewerClamp.for_viewer(raw_doc, schema, viewer).title
            _ -> nil
          end

        _ ->
          nil
      end

    if is_binary(title) and title != "", do: title, else: id
  rescue
    _ -> id
  end

  # A followed reference with no `type=` in the URL is matched by id alone.
  defp doc_type(%{pane: pane}, type), do: pane[:untyped] || pane[:type] in [nil, type]

  defp missing?(socket, type, id) do
    %{dataset: dataset, scope: scope} = socket.assigns
    match?({nil, _, _}, Content.fetch_doc_with_draft(type, id, dataset, scope))
  rescue
    # The store cannot say: the desk says nothing rather than something false.
    _ -> false
  end

  @doc """
  Whether `{type, id}` was deleted by someone else while it was on the desk
  (`desk_gone`). For a caller that must not write to it, such as the editor.
  """
  def gone?(assigns, type, id), do: Map.has_key?(assigns[:desk_gone] || %{}, {type, id})

  @doc """
  The desk's notice for each document in the chain that someone else deleted,
  with a link that closes its pane. Takes the page's `desk_gone`, `desk_panes`,
  `chain` and `base` as `gone`, `panes`, `chain` and `base`.
  """
  def gone_notice(assigns) do
    items =
      for %{pane: %{kind: :doc, id: id} = pane, index: index} <- assigns.panes,
          {{type, ^id}, title} <- assigns.gone,
          pane[:untyped] || pane[:type] in [nil, type],
          do: %{index: index, title: title}

    assigns = assign(assigns, :items, items)

    ~H"""
    <div :if={@items != []} class="dk-gone" role="alert" data-desk-gone>
      <p :for={item <- @items} class="dk-note" data-desk-gone-pane={item.index}>
        {gettext("This document has been deleted.")}
        <strong>{item.title}</strong>
        <.link patch={@chain |> Panes.close_from(item.index, @base) |> Panes.in_perspective(@chain)} class="btn">
          {gettext("Close")}
        </.link>
      </p>
    </div>
    """
  end
end
