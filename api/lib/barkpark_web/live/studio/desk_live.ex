defmodule BarkparkWeb.Studio.DeskLive do
  @moduledoc """
  The desk slice: a read-only desk beside the Studio, built to prove the
  TanStack Studio's pane navigation in LiveView. Plan:
  `/papers/desk-vertical-slice`.

  The whole pane chain is one URL segment in the TanStack and Sanity format
  (`BarkparkWeb.Studio.Desk.Panes`), read against the same desk tree the
  Studio and `GET /v1/structure/:dataset` serve
  (`BarkparkWeb.Studio.Desk.Tree`):

      /w/:ws/p/:proj/d/:dataset/studio/_desk/post;post-01

  Every row is a real link that patches. This page reads the URL and the
  tree and nothing else; each pane reads its own data
  (`BarkparkWeb.Studio.Desk.PaneComponent`), so a click builds only the pane
  it opens. The tree is built once per dataset and kept for the visit.

  The last document of the chain is edited by the Studio's own editor
  (`StudioLive` loads it and takes its events); the other panes are
  read-only. LiveScope admits workspace seats with read access and rechecks
  them when a seat changes.

  This module is the page: the URL, the tree, the panes in order, and the
  reads kept from a hover. The rest lives beside it, and the callbacks here
  hand over to it:

    * `BarkparkWeb.Studio.Desk.EditorHost`  the active document's editor
    * `BarkparkWeb.Studio.Desk.LiveRefresh` someone else saved
    * `BarkparkWeb.Studio.Desk.Style`       the desk's CSS
    * `BarkparkWeb.Studio.Desk.DocStyle`    the document pane's BarkUI styles
  """

  require Logger

  use BarkparkWeb, :live_view

  alias Barkpark.Content.CallerContext
  alias BarkparkWeb.Studio.Caps
  alias Barkpark.Structure
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.Bulk
  alias BarkparkWeb.Studio.Desk.CommentActions
  alias BarkparkWeb.Studio.Desk.CommentsPanel
  alias BarkparkWeb.Studio.Desk.DocClip
  alias BarkparkWeb.Studio.Desk.DocFrame
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.Desk.DocUndo
  alias BarkparkWeb.Studio.Desk.EditorBuild
  alias BarkparkWeb.Studio.Desk.EditorHost
  alias BarkparkWeb.Studio.Desk.FieldActions
  alias BarkparkWeb.Studio.Desk.FieldComments
  alias BarkparkWeb.Studio.Desk.FocusMode
  alias BarkparkWeb.Studio.Desk.FrameHead
  alias BarkparkWeb.Studio.Desk.HoverRead
  alias BarkparkWeb.Studio.Desk.KeptOpens
  alias BarkparkWeb.Studio.Desk.LeaveGuard
  alias BarkparkWeb.Studio.Desk.ListFrame
  alias BarkparkWeb.Studio.Desk.ListMenu
  alias BarkparkWeb.Studio.Desk.LiveRefresh
  alias BarkparkWeb.Studio.Desk.ListFirst
  alias BarkparkWeb.Studio.Desk.NewDocMenu
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.Rows
  alias BarkparkWeb.Studio.Desk.SchedulePublish
  alias BarkparkWeb.Studio.Desk.ScopeSwitch
  alias BarkparkWeb.Studio.Desk.Search
  alias BarkparkWeb.Studio.Desk.Style
  alias BarkparkWeb.Studio.Desk.TasksPanel
  alias BarkparkWeb.Studio.Desk.TasksRead
  alias BarkparkWeb.Studio.Desk.DocStyle
  alias BarkparkWeb.Studio.Desk.Text
  alias BarkparkWeb.Studio.Desk.Toasts
  alias BarkparkWeb.Studio.Desk.Tree
  alias BarkparkWeb.Studio.Desk.Vision
  alias BarkparkWeb.Studio.Desk.VisionListen
  alias BarkparkWeb.Studio.Desk.VisionSaved
  alias BarkparkWeb.Studio.Desk.WhoMenu
  alias BarkparkWeb.Studio.StructureCopy
  alias BarkparkWeb.Studio.StudioLive.Handlers.ArrayItems
  alias BarkparkWeb.Studio.StudioLive.LeaveAsk
  alias BarkparkWeb.Studio.StudioLive.LeftPost
  alias BarkparkWeb.Studio.StudioLive.Paths
  alias BarkparkWeb.Studio.StudioLive.RejoinForm
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  defmodule NotFound do
    @moduledoc "Raised for a desk URL that names nothing: its dataset segment is not text."
    defexception message: "no such dataset", plug_status: 404
  end

  # A dataset slug is at most 63 characters (`Tenancy.Dataset`); this leaves
  # room for an older, longer dataset string.
  @dataset_max 255

  # Longer than any desk URL. The web server bounds a request line; a live
  # patch and a hovered href come over the socket, which bounds neither.
  # Refused before it is read byte by byte (`Text.text_only/1`) and parsed.
  @splat_max 8_192

  @impl true
  def mount(%{"dataset" => dataset} = params, session, socket) do
    # A dataset segment with a byte the database refuses as text names no
    # dataset. Refused here, before the first read and before any redirect
    # that would carry it.
    # Nor does one longer than any name can be (the Studio's tabs would
    # compile it into a pattern: Regex.CompileError at 100,000 bytes).
    validate_dataset!(dataset)

    # The active document is edited by the Studio's own editor, so this page
    # mounts as the Studio does: the same state, capability gate and quota gate.
    {:ok, socket} = EditorHost.mount(params, session, assign(socket, :desk_seat_only?, true))

    socket =
      socket
      |> assign_new(:scope_prefix, fn -> "" end)
      # The Studio's path before any document is loaded: a list's "Create
      # new" (J18) runs the Studio's `new-document` with no editor open yet.
      |> assign_new(:nav_path, fn -> [] end)
      |> assign(dataset: dataset, page_title: gettext("Desk"), desk_panes: [], desk: nil)
      # The tab reads "X | Barkpark", as the TanStack Studio's (J01 J02, R23).
      |> assign(:title_suffix, " | Barkpark")
      # A hover's reads (`HoverRead`): the one out, and the latest hover behind it.
      |> assign(warm: %{}, warm_out: nil, warm_next: nil, desk_kept_for: nil, desk_focus: nil)
      # The last documents the editor opened (`KeptOpens`).
      |> assign(:desk_opened, %{})
      |> assign(:titles, %{})
      # Each document's title as a list or a pane has read it, by id: a pane
      # drawn before its own read (a click, Back) is named by it, not its id.
      |> assign(:doc_titles, %{})
      # Each list type's sort as this editor keeps it (`ListMenu`).
      |> then(&assign(&1, :list_sorts, ListMenu.prefs(&1, dataset)))
      |> assign(:desk_inspect, false)
      # The question before leaving a held field (`LeaveGuard`): not asked.
      |> assign(desk_leave: nil, desk_leave_pass: false)
      |> attach_hook(:desk_leave, :after_render, &leave_follow/1)
      # The desk's own tool in place of the panes (`Vision`), from the URL.
      |> assign(:desk_tool, nil)
      # The navbar's workspace, project and dataset card (`ScopeSwitch`): closed.
      |> assign(:desk_scope, nil)
      # A rejoin after the socket dropped: its first render must hold the
      # open document's editor, or the join patch drops the one the browser
      # has, with what was typed offline (task-2f3d3e3835f2a755).
      |> assign(:desk_rejoin?, rejoin?(connected?(socket) && get_connect_params(socket)))
      # The same rejoin, for the editor's top-level rich text: read against
      # the digest the page kept (`TextConfirmed.loaded/1`).
      |> assign(:editor_rejoined?, rejoin?(connected?(socket) && get_connect_params(socket)))
      # The form generation the page's editor was drawn at (`RejoinForm`).
      |> assign(
        :editor_rejoin_form,
        RejoinForm.from_params(connected?(socket) && get_connect_params(socket))
      )
      |> assign(:desk_publish?, false)
      |> Bulk.init()
      # The navbar's Tasks sidebar (`TasksPanel`): offered while the Tasks
      # plugin is on for the workspace, closed until its button is pressed.
      |> assign(:desk_tasks_open?, false)
      |> offer_tasks()
      |> assign(:desk_tasks_refresh, nil)
      # The search's hits: up to 50, as the TanStack Studio's text search,
      # the first 40 drawn, then more as the list's end scrolls near (`Search`).
      |> assign(desk_search_limit: Search.limit(), desk_search_drawn: Search.step())
      |> LiveRefresh.init()

    {:ok, socket}
  end

  @doc "Update the open Desk after LiveScope rechecks its workspace seat."
  def seats_rechecked(socket) do
    case ViewerClamp.recheck_desk_viewer(socket, "desk seat change") do
      {:ok, viewer, checked} -> apply_seat_recheck(socket, checked, viewer)
      {:error, checked} -> seat_recheck_failed(checked)
    end
  end

  defp apply_seat_recheck(previous, socket, viewer) do
    socket =
      socket
      |> assign(
        shares_admin?: Caps.admin?(socket),
        scope: ScopeHelpers.scope_opts(socket),
        viewer_recheck_pending: false
      )
      |> VisionListen.recheck_seat()
      |> LiveRefresh.sync_viewer_with_refs(viewer)

    socket =
      if socket.assigns[:desk_viewer] != viewer,
        do: assign(socket, :viewer_recheck_pending, true),
        else: socket

    if Enum.any?(
         [:caps, :shares_admin?, :desk_viewer, :desk_publish?],
         &(socket.assigns[&1] != previous.assigns[&1])
       ) do
      socket
      |> clear_seat_controls()
      |> SchedulePublish.follow()
      |> recheck_group_menus(previous.assigns[:desk_viewer])
    else
      socket
    end
  end

  @doc "Keep the Desk open with anonymous reads when its seat cannot be verified."
  def seat_recheck_failed(socket) do
    viewer = CallerContext.anonymous()
    scope = Keyword.put(socket.assigns[:scope] || [], :caller_context, viewer)

    socket
    |> set_publish_access(false)
    |> assign(
      caps: %{read: false, write: false, admin: false},
      shares_admin?: false,
      scope: scope,
      viewer_recheck_pending: true
    )
    |> clear_seat_controls()
    |> VisionListen.seat_changed()
    |> LiveRefresh.sync_viewer(viewer)
  end

  defp clear_seat_controls(socket) do
    assign(socket,
      desk_bulk: %{},
      desk_bulk_confirm: nil,
      desk_used_in: nil,
      desk_schedule: nil,
      show_shares: false,
      shares_rows: [],
      item_share_open: false,
      item_share_links: [],
      show_delete: false,
      show_discard: false,
      show_unpublish_guard: false,
      confirm_modal: nil
    )
  end

  @doc "Update the publish affordance and close actions that require it when access drops."
  def set_publish_access(socket, true), do: assign(socket, :desk_publish?, true)

  def set_publish_access(%{assigns: assigns} = socket, false) do
    draft_delete? = assigns[:show_delete] == true and not DocStatus.state(assigns).published?

    socket
    |> assign(
      publish_review: nil,
      desk_publish?: false,
      show_unpublish_guard: false,
      unpublish_refs: [],
      show_discard: false,
      show_delete: draft_delete?,
      desk_used_in: if(draft_delete?, do: assigns[:desk_used_in])
    )
    |> SchedulePublish.close()
  end

  defp recheck_group_menus(%{assigns: assigns} = socket, previous_viewer) do
    if assigns[:desk_viewer] != previous_viewer and
         Enum.any?(assigns.desk_panes, &(&1.pane.kind == :menu)) do
      {:noreply, socket} = route(assigns.desk_route_params, assigns.desk_uri, socket)
      socket
    else
      socket
    end
  end

  @impl true
  def handle_params(params, uri, socket) do
    # A held field asks before the document is put away (`LeaveGuard`): the
    # panes and the editor stay as they are, the URL already moved.
    if LeaveGuard.ask?(socket) and not LeaveGuard.keeps?(socket, params) do
      {:noreply, LeaveGuard.ask(socket, {:patch, params, uri})}
    else
      socket = assign(socket, desk_leave: nil, desk_leave_pass: false, desk_route_params: params)
      {:noreply, socket} = route(params, uri, offer_tasks(socket))
      # Vision's Listen ends when Vision is left or the page's dataset changes.
      {:noreply, VisionListen.follow(socket)}
    end
  end

  defp route(params, uri, socket) do
    cond do
      # A live patch to such a dataset segment goes back to the desk it left.
      # So does one to a dataset longer than any name can be.
      not named?(params["dataset"] || socket.assigns.dataset) ->
        {:noreply, redirect(socket, to: socket.assigns.base)}

      # So does one to a pane splat past the cap; a first request for one
      # names nothing.
      splat_bytes(params) > @splat_max ->
        if base = socket.assigns[:base],
          do: {:noreply, redirect(socket, to: base)},
          else: raise(NotFound)

      # The desk's Vision: the desk's page with the query tool for its panes.
      params["panes"] == ["_tools", "vision"] ->
        {:noreply, socket} = follow(Map.delete(params, "panes"), uri, socket)

        {:noreply,
         assign(socket,
           desk_tool: :vision,
           page_title: gettext("Vision"),
           vision_datasets: Vision.datasets(socket.assigns)
         )
         |> then(&assign(&1, vision_saved: VisionSaved.mount(&1)))}

      true ->
        follow(params, uri, socket)
    end
  end

  # The Tasks plugin is the workspace's, so a live patch into another
  # workspace reads it again; where it is off the sidebar closes
  # (task-201728402ff92af7). The same workspace is not read twice.
  defp offer_tasks(socket) do
    ws = socket.assigns[:current_workspace]
    ws_id = match?(%{id: _}, ws) && ws.id

    if Map.has_key?(socket.assigns, :desk_tasks?) and socket.assigns[:desk_tasks_for] == ws_id do
      socket
    else
      on? = TasksRead.available?(ws)
      open? = on? and socket.assigns[:desk_tasks_open?] == true
      assign(socket, desk_tasks?: on?, desk_tasks_for: ws_id, desk_tasks_open?: open?)
    end
  end

  # Joined as `follow/3` joins it, so it takes what that takes.
  @doc false
  def validate_dataset!(dataset), do: named?(dataset) || raise(NotFound)

  defp named?(dataset), do: Text.text?(dataset) and byte_size(dataset) <= @dataset_max

  defp reads_doc?(panes), do: Enum.any?(panes, &(&1.kind == :doc))

  defp splat_bytes(params), do: params |> Map.get("panes", []) |> Enum.join("/") |> byte_size()

  defp follow(params, uri, socket) do
    dataset = params["dataset"] || socket.assigns.dataset
    # The router hands the splat over as decoded path segments; a param value
    # with a slash in it (`inspect=sanity/structure/history`) spans several.
    splat = params |> Map.get("panes", []) |> Enum.join("/") |> Text.text_only()
    previous_viewer = socket.assigns[:desk_viewer]

    {viewer, viewer_rechecked?, viewer_failed?, socket} =
      case ViewerClamp.recheck_desk_viewer(socket, "desk patch") do
        {:ok, fresh, checked} -> {fresh, true, false, checked}
        {:error, checked} -> {Barkpark.Content.CallerContext.anonymous(), false, true, checked}
      end

    scope = fresh_scope(socket)
    BarkparkWeb.StudioLocale.put(socket.assigns[:current_workspace])

    desk = desk(socket.assigns.desk, dataset, scope, socket.assigns)

    # Read in the page's perspective (`?perspective=published`), as TanStack's.
    panes = splat |> Tree.parse(desk.root) |> Panes.with_perspective(Panes.perspective(uri))

    desk =
      if viewer_failed? or desk[:group_viewer] != viewer do
        Map.merge(desk, %{nodes: Tree.index(desk.root), group_viewer: viewer})
      else
        desk
      end

    desk =
      if viewer_failed?,
        do: desk,
        else: expand_open(desk, panes, dataset, PaneComponent.with_viewer(scope, viewer))

    nodes = Tree.nodes_of(panes, desk.root, desk.nodes)

    viewer_restricted? = not is_nil(viewer)
    viewer_changed? = viewer_rechecked? and viewer != previous_viewer
    drop_writer_state? = viewer_restricted? and (viewer_failed? or viewer != previous_viewer)

    views =
      for {{pane, node}, index} <- panes |> Enum.zip(nodes) |> Enum.with_index() do
        %{
          id: "desk-pane-#{index}-#{Panes.pane_key(pane)}",
          pane: pane,
          index: index,
          node: node,
          key: PaneComponent.data_key(pane, dataset, node),
          title: known_title(socket, pane, viewer) || PaneComponent.provisional_title(pane, node)
        }
      end

    views = Enum.map(views, &Map.put(&1, :follows, leader(&1, views)))
    base = Paths.studio_path(socket.assigns.scope_prefix, ["_desk"], dataset)
    # A pane that stays does not read again, so the title it read is kept here.
    # Document panes and tree lists can both be named by a private title.
    # Drop cached titles on transition to a restricted viewer (or
    # a failed permission lookup) so neither FocusMode breadcrumbs nor
    # page_title reuse a writer's title.
    keep_ids =
      if drop_writer_state?,
        do: for(%{id: id, pane: pane} <- views, pane.kind not in [:doc, :list], do: id),
        else: Enum.map(views, & &1.id)

    titles = Map.take(socket.assigns.titles, keep_ids)
    last = List.last(views)

    comments_opened? =
      CommentsPanel.open?(last.pane) and
        !CommentsPanel.open?(List.last(socket.assigns[:chain] || []))

    # Following a hit (or any link) puts the search away. The Inspect dialog
    # is open while the URL says so (`inspect=on` on the last document, as
    # Sanity's), so Back after closing it opens it again.
    socket =
      assign(socket,
        desk_search: "",
        desk_search_hits: [],
        desk_inspect: match?(%{kind: :doc, inspect: "on"}, List.last(panes))
      )

    # Focus mode is for the panes it was turned on over (`FocusMode`).
    socket = FocusMode.follow(socket, splat)

    kept_last_title =
      unless last.pane.kind in [:doc, :list] and viewer_restricted?,
        do: kept_title(socket.assigns, last)

    socket = LiveRefresh.subscribe(socket, dataset)

    desk_gone =
      if drop_writer_state?,
        do: LiveRefresh.sanitize_gone(socket.assigns.desk_gone),
        else: socket.assigns.desk_gone

    desk_bulk_confirm =
      if drop_writer_state?,
        do: nil,
        else: socket.assigns.desk_bulk_confirm

    socket =
      assign(socket,
        dataset: dataset,
        desk: desk,
        scope: scope,
        desk_viewer: viewer,
        chain: panes,
        desk_panes: views,
        base: base,
        # `Shared.studio_path/4` prints the Studio's own navigation as desk URLs.
        desk_base: base,
        desk_uri: uri,
        desk_tool: nil,
        vision_datasets: [],
        vision_saved: nil,
        titles: titles,
        doc_titles: if(drop_writer_state?, do: %{}, else: socket.assigns.doc_titles),
        warm: if(drop_writer_state?, do: %{}, else: socket.assigns.warm),
        warm_next: if(drop_writer_state?, do: nil, else: socket.assigns.warm_next),
        desk_opened: if(drop_writer_state?, do: %{}, else: socket.assigns.desk_opened),
        desk_gone: desk_gone,
        desk_bulk_confirm: desk_bulk_confirm,
        page_title: titles[last.id] || kept_last_title || last.title
      )

    # A list's selection lives as long as its pane, in its dataset (`Bulk`).
    socket = Bulk.follow(socket, views)

    # The lists' first pages: read in the first render, handed to the
    # connected mount (ruling R12).
    socket = ListFirst.warm(socket, views)

    socket =
      cond do
        viewer_failed? ->
          socket
          |> assign(:viewer_recheck_pending, true)
          |> EditorHost.clamp_for_viewer(viewer)

        viewer_changed? and viewer_restricted? ->
          socket
          |> assign(:viewer_recheck_pending, false)
          |> EditorHost.clamp_for_viewer(viewer)

        viewer_changed? and reads_doc?(panes) and not is_nil(previous_viewer) and
            EditorHost.target(panes, dataset) == socket.assigns.editing ->
          case EditorHost.restore_for_writer(socket, previous_viewer) do
            {:ok, restored} ->
              restored = assign(restored, :viewer_recheck_pending, false)

              restored_title =
                case restored.assigns do
                  %{editor_doc: %{} = doc, editor_schema: schema} ->
                    BarkparkWeb.Studio.DocTitle.header(doc, schema)

                  _ ->
                    nil
                end

              if is_binary(restored_title),
                do: assign(restored, :page_title, restored_title),
                else: restored

            :error ->
              assign(socket, desk_viewer: previous_viewer, viewer_recheck_pending: true)
          end

        viewer_rechecked? ->
          assign(socket, :viewer_recheck_pending, false)

        true ->
          socket
      end

    socket = socket |> EditorHost.follow(panes, dataset, comments_opened?) |> left(socket.assigns)

    # The pane's frame goes out with this patch; the editor follows in the
    # next message, so a click is answered before the document is loaded.
    # On a rejoin's first patch the pending document loads here instead,
    # so the join render holds its editor in place (`rejoin?/1`).
    {rejoin?, socket} =
      {socket.assigns[:desk_rejoin?] == true, assign(socket, :desk_rejoin?, false)}

    # Only the document the rejoin's first patch loads is the page's own
    # (`TextConfirmed.loaded/1`); one opened later is drawn anew.
    socket =
      if rejoin? and socket.assigns.pending != nil,
        do: socket,
        else: socket |> assign(:editor_rejoined?, false) |> RejoinForm.forget()

    case socket.assigns.pending do
      nil ->
        {:noreply, socket}

      target when rejoin? ->
        EditorHost.edit(socket, target)

      target ->
        send(self(), {:desk_edit, target})
        {:noreply, socket}
    end
  end

  # `_mounts` is a connect param LiveView sets itself (phoenix_live_view
  # 1.1.33: `connectParams` in phoenix_live_view.js; one of the "reserved
  # params" in the `Phoenix.LiveView` docs): the times this view has mounted,
  # 0 on its first join, counting up on each reconnect. An upgrade that drops
  # it makes every join a first one: the deferred load, as before.
  @doc false
  def rejoin?(%{"_mounts" => n}) when is_integer(n) and n > 0, do: true
  def rejoin?(_connect_params), do: false

  # The same last pane after a patch that changed only its params (Inspect,
  # a view tab): the title it has is kept. The edit pane's title comes from
  # the editor, which a param change does not load again.
  defp kept_title(%{desk_panes: [_ | _] = views, page_title: title}, last),
    do: if(List.last(views).id == last.id, do: title)

  defp kept_title(_assigns, _last), do: nil

  defp known_title(_socket, %{kind: :doc}, viewer) when not is_nil(viewer), do: nil
  defp known_title(socket, %{kind: :doc, id: id}, nil), do: socket.assigns.doc_titles[id]
  defp known_title(_socket, _pane, _viewer), do: nil

  # A row was hovered or focused (`bp-desk.js`): read the pane it opens now,
  # so the click that follows opens it with its data (`HoverRead`). Kept for
  # a short while and for a few panes only; a pane never shows a read older
  # than that. The while is counted from the hover, as `bp-desk.js` counts
  # when it forgets the row: counted from the landing, a slow read would
  # refuse the next hover. One read is out at a time: the latest hover waits.
  @impl true
  def handle_event("warm", %{"href" => href}, socket) when is_binary(href) do
    %{base: base, desk: desk, dataset: dataset, scope: scope, warm: warm} = socket.assigns

    # A row's href keeps the page's `?perspective=published` (`Panes.keep_perspective/2`).
    [path | _] = String.split(href, "?", parts: 2)

    with true <- String.starts_with?(path, base <> "/"),
         true <- byte_size(path) - byte_size(base) <= @splat_max,
         splat = path |> String.replace_prefix(base <> "/", "") |> Text.text_only(),
         perspective = Panes.perspective(href),
         chain = splat |> Tree.parse(desk.root) |> Panes.with_perspective(perspective),
         last = List.last(chain),
         # A list in the sort its pane will read in: the pane takes this read.
         sort = ListMenu.kept(socket.assigns.list_sorts, desk.menus, last[:type]),
         pane = PaneComponent.with_query(last, chain, length(chain) - 1, Rows.page(), sort),
         true <- pane.kind in [:list, :doc],
         node = chain |> Tree.nodes_of(desk.root, desk.nodes) |> List.last(),
         key = PaneComponent.data_key(pane, dataset, node) do
      now = System.monotonic_time(:millisecond)
      hovered = assign(socket, :warm, Map.put(warm, key, {:reading, now}))

      cond do
        # Still out: nothing to read, but the row was hovered again just now.
        HoverRead.reading?(warm[key]) ->
          {:noreply, hovered}

        # A read a pane may still show: no need to read again.
        warm[key] && HoverRead.fresh?(warm[key], now) ->
          {:noreply, socket}

        # Another read is out: this hover is read when it lands.
        socket.assigns.warm_out != nil ->
          {:noreply, assign(socket, :warm_next, href)}

        true ->
          # The desk's key now: the click takes the document only under the same.
          build = EditorBuild.key(dataset, scope, socket.assigns)
          # Asked now: a read-ahead is redacted for who hovers (`ViewerClamp`),
          # and a pane takes it only for that viewer (`HoverRead.pane_data/3`).
          case ViewerClamp.recheck_desk_viewer(hovered, "desk hover") do
            {:ok, viewer, hovered} ->
              scope = PaneComponent.with_viewer(scope, viewer)

              read =
                PaneComponent.in_locale(fn ->
                  data = PaneComponent.read_pane(pane, node, dataset, scope, :warm)
                  {build, Map.put(data, :viewer, viewer)}
                end)

              {:noreply, hovered |> assign(:warm_out, key) |> start_async({:warm, key}, read)}

            {:error, checked} ->
              {:noreply, assign(checked, warm: %{}, warm_next: nil)}
          end
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("warm", _params, socket), do: {:noreply, socket}

  # The edit pane's focus mode button (J26).
  def handle_event("desk-focus", %{"index" => index}, socket),
    do: {:noreply, FocusMode.toggle(socket, index)}

  # The search box (`Search`): each new set of hits is drawn from its first 40.
  def handle_event("desk-search", params, socket) do
    {:noreply, socket} = EditorHost.handle_event("desk-search", params, socket)
    {:noreply, assign(socket, :desk_search_drawn, Search.step())}
  end

  # Leaving a held field (`LeaveGuard`). Create new asks before anything is
  # made; a link that leaves the page comes from `bp-desk.js`.
  def handle_event("new-document", params, socket) when is_map_key(params, "type") do
    if LeaveGuard.ask?(socket),
      do: {:noreply, LeaveGuard.ask(socket, {:event, "new-document", params})},
      else:
        DocUndo.around(
          "new-document",
          params,
          socket,
          &EditorHost.handle_event("new-document", params, &1)
        )
  end

  # A link `bp-desk.js` held back while a field is held: a desk link that
  # keeps the document goes on; any other asks. Its kind is its LiveView
  # link's (`data-phx-link`): "patch", "redirect", or none, a page load.
  def handle_event("desk-leave", %{"href" => href} = params, socket) do
    local? = LeaveGuard.local?(href)
    kind = if local?, do: LeaveGuard.kind(socket, href, params["kind"]), else: params["kind"]
    params = Map.put(params, "kind", kind)

    cond do
      not local? ->
        {:noreply, socket}

      kind == "patch" and (not LeaveGuard.ask?(socket) or LeaveGuard.keeps_path?(socket, href)) ->
        {:noreply, push_patch(socket, to: href)}

      kind == "patch" ->
        {:noreply, LeaveGuard.ask(socket, {:event, "desk-leave", params})}

      # The hold ended on the way: the link goes, as it would have.
      not LeaveGuard.ask?(socket) ->
        {:noreply,
         if(kind == "redirect",
           do: push_navigate(socket, to: href),
           else: redirect(socket, to: href)
         )}

      true ->
        {:noreply,
         LeaveGuard.ask(socket, {:link, href, if(kind == "redirect", do: :redirect, else: :page)})}
    end
  end

  # Stay: the URL goes back to the document, and `bp-desk.js` puts the caret
  # back where it was.
  def handle_event("desk-leave-stay", _params, socket) do
    socket =
      case socket.assigns.desk_leave do
        # Back moved the URL: a new entry for the document puts history as
        # it was before the press.
        %{to: {:patch, _, _}, back: back} -> push_patch(socket, to: back)
        _ -> socket
      end

    {:noreply, socket |> assign(:desk_leave, nil) |> push_event("bp:desk-leave-stayed", %{})}
  end

  # Leave: what was asked goes on, past the guard once. A press passed every
  # handle_event hook when it was made (LiveScope's grant gates, Caps, the
  # quota gate, …); it passes them again here, as a grant may have gone
  # while the question was open (`LeaveAsk.hooks/3`, task-91730f627f3b7fdb).
  def handle_event("desk-leave-go", _params, socket) do
    socket = assign(socket, desk_leave_pass: true)

    case socket.assigns.desk_leave do
      %{to: {:patch, params, uri}} ->
        handle_params(params, uri, socket)

      %{to: {:event, event, params}} ->
        socket = assign(socket, :desk_leave, nil)

        socket =
          case LeaveAsk.hooks(event, params, socket) do
            {:cont, socket} ->
              {:noreply, socket} = handle_event(event, params, socket)
              socket

            {:halt, socket} ->
              socket
          end

        # The pass is for the patch the event sent; with none, it ends here.
        {:noreply,
         if(socket.redirected, do: socket, else: assign(socket, :desk_leave_pass, false))}

      _ ->
        {:noreply, assign(socket, desk_leave: nil, desk_leave_pass: false)}
    end
  end

  # The hits' end scrolled near (`phx-viewport-bottom`): 40 more drawn.
  def handle_event("desk-search-more", _params, socket) do
    drawn = socket.assigns.desk_search_drawn + Search.step()
    {:noreply, assign(socket, :desk_search_drawn, min(drawn, Search.limit()))}
  end

  # A submit can arrive before the debounced search or before its patch
  # reaches the browser. Never interpret a position in a different list.
  def handle_event("desk-search-open", params, socket) do
    %{desk_search: query, desk_search_hits: hits} = socket.assigns
    value = params["value"]
    shown = params["shown"]
    current = value == query and shown == query

    # Run pending input or recheck the viewer's scope before opening. A late
    # submit of an older, unchanged query must not replace the newer results.
    {:noreply, socket} =
      if current or (value != query and value != shown),
        do: handle_event("desk-search", params, socket),
        else: {:noreply, socket}

    selected = &(&1.type == params["hit_type"] and &1.id == params["hit_id"])

    hit =
      if current and Enum.any?(hits, selected),
        do: Enum.find(socket.assigns.desk_search_hits, selected)

    case hit do
      # Opened from the keys: its first field takes the focus, as the
      # TanStack Studio's (`bp-desk.js` waits for the editor).
      %{} = hit ->
        to =
          socket.assigns.base
          |> Search.href(socket.assigns.desk.root, hit)
          |> Panes.in_perspective(socket.assigns.chain)

        # The search is still open, a modal over the question: the browser
        # closes it when told (`bp-desk-leave.js`).
        if LeaveGuard.ask?(socket) and not LeaveGuard.keeps_path?(socket, to),
          do:
            {:noreply,
             socket
             |> LeaveGuard.ask({:event, "desk-search-open", params})
             |> push_event("bp:desk-leave-asked", %{})},
          else:
            {:noreply,
             socket
             |> push_patch(to: to)
             |> push_event("bp:focus-new-doc", %{id: hit.id, search: true})}

      _ ->
        {:noreply, socket}
    end
  end

  # Everything else is the editor's: the Studio's own handlers.
  # Ctrl+Alt+I while a document is open, and the dialog's close (`bp-desk.js`):
  # `inspect=on` in, or out of, the last document's URL. Only over a document
  # the editor holds: the dialog renders that one.
  def handle_event("desk-inspect", %{"open" => open}, socket) do
    %{chain: panes, base: base} = socket.assigns
    last = List.last(panes)

    to =
      &push_patch(socket, to: Panes.with_params(panes, length(panes) - 1, %{inspect: &1}, base))

    cond do
      open == true and is_map(socket.assigns[:editor_doc]) and match?(%{kind: :doc}, last) ->
        {:noreply, to.("on")}

      open != true and match?(%{inspect: "on"}, last) ->
        {:noreply, to.(nil)}

      true ->
        {:noreply, assign(socket, :desk_inspect, false)}
    end
  end

  # A typed edit of the form: the editor's, and a step of the document's
  # undo when it landed (`DocUndo`).
  # A reading of the page before a patch took a row's rich text editor off
  # it, and a form too large for LiveView, come packed (`LeftPost`).
  def handle_event("autosave" = event, params, socket) do
    params = LeftPost.params(params)

    DocUndo.around(event, params, socket, fn socket ->
      EditorHost.handle_event(event, params, socket)
    end)
  end

  # The document's undo and redo, Mod+Z and Shift+Mod+Z (`DocUndo`).
  def handle_event("desk-undo", params, socket), do: DocUndo.handle_event(params, socket)

  # A field's "Field actions" menu (`FieldActions`).
  def handle_event("desk-field-" <> _ = event, params, socket),
    do: FieldActions.handle_event(event, params, socket)

  # A field's comment composer's send (`FieldComments`).
  def handle_event("desk-comment-post" = event, params, socket),
    do: FieldComments.handle_event(event, params, socket)

  # The Comments inspector: its Open / Resolved, the field a count opened
  # it at, and a thread's Resolve and Re-open (`CommentsPanel`).
  def handle_event("desk-comments-" <> _ = event, params, socket),
    do: CommentsPanel.handle_event(event, params, socket)

  def handle_event("desk-comment-state" = event, params, socket),
    do: CommentsPanel.handle_event(event, params, socket)

  # A comment's reply, edit, delete (asked first) and reaction (`CommentActions`).
  def handle_event(event, params, socket)
      when event in ~w(desk-comment-reply desk-comment-edit desk-comment-delete desk-comment-react
                       desk-comment-delete-ask desk-comment-delete-cancel),
      do: CommentActions.handle_event(event, params, socket)

  # The header menu's Copy document and Paste document (`DocClip`).
  def handle_event("desk-doc-" <> _ = event, params, socket),
    do: DocClip.handle_event(event, params, socket)

  # An array item's Copy (`Handlers.ArrayItems`): it writes nothing.
  def handle_event("desk-item-copy", params, %{assigns: %{editor_doc: %{}}} = socket) do
    case ViewerClamp.recheck_desk_viewer(socket, "desk item copy") do
      {:ok, viewer, checked} ->
        socket = LiveRefresh.sync_viewer_with_refs(checked, viewer)
        ArrayItems.copy_for_viewer(params, socket, viewer)

      {:error, checked} ->
        {:noreply, checked}
    end
  end

  def handle_event("desk-item-copy", _params, socket), do: {:noreply, socket}

  # A list's selection and its bulk publish and unpublish (`Bulk`). They are
  # the page's events, so the Studio's capability gate has passed them.
  def handle_event("bulk-" <> _ = event, params, socket),
    do: Bulk.handle_event(event, params, socket)

  # The navbar's and the drawer's Tasks button (`TasksPanel`).
  def handle_event("desk-tasks-toggle", _params, socket) do
    if socket.assigns.desk_tasks?,
      do: {:noreply, assign(socket, :desk_tasks_open?, !socket.assigns.desk_tasks_open?)},
      else: {:noreply, socket}
  end

  # Schedule publish and Cancel schedule (`SchedulePublish`).
  def handle_event("desk-schedule-" <> _ = event, params, socket),
    do: SchedulePublish.handle_event(event, params, socket)

  # The navbar's workspace, project and dataset switcher (`ScopeSwitch`).
  def handle_event("desk-scope-" <> _ = event, params, socket),
    do: ScopeSwitch.handle_event(event, params, socket)

  # The field this user has focused, for the others' who-is-here
  # (`bp-desk-presence.js`, `LiveRefresh.put_field/3`).
  def handle_event("desk-presence-field", params, socket),
    do: {:noreply, LiveRefresh.put_field(socket, params["doc"], params["path"])}

  # A who-is-here row (`WhoMenu`): their document, at their field.
  def handle_event("jump-to-user", %{"type" => type, "doc-id" => id} = params, socket)
      when is_binary(type) and is_binary(id),
      do: {:noreply, push_patch(socket, to: WhoMenu.jump(socket, type, id, params["field"]))}

  # Vision's Listen and its Stop (`VisionListen`).
  def handle_event("vision-listen-" <> _ = event, params, socket),
    do: VisionListen.handle_event(event, params, socket)

  # Vision's saved queries (`VisionSaved`).
  def handle_event("vision-saved-" <> _ = event, params, socket),
    do: VisionSaved.handle_event(event, params, socket)

  # The whole form, sent by its submit: packed as an autosave can be.
  def handle_event("save", %{"_bp_left" => query} = params, socket) when is_binary(query),
    do: handle_event("save", LeftPost.params(params), socket)

  # The rest is the editor's; a list's buttons (`array_op`) are a step of the
  # document's undo when they landed (`DocUndo`).
  # A publish that landed says so as a toast (`Toasts.told/3`).
  def handle_event(event, params, socket),
    do:
      DocUndo.around(event, params, socket, fn socket ->
        Toasts.told(event, socket, EditorHost.handle_event(event, params, socket))
      end)

  defp fresh_scope(socket) do
    ScopeHelpers.scope_opts(socket)
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      if is_list(socket.assigns[:scope]) do
        Logger.warning(
          "desk patch: scope not refreshed, the store failed: " <> Exception.message(e)
        )

        socket.assigns.scope
      else
        reraise e, __STACKTRACE__
      end
  end

  @impl true
  # Dropped while it was out (someone saved), it is not kept (`HoverRead.landed/4`).
  def handle_async({:warm, key}, {:ok, {build, data}}, socket),
    do:
      socket
      |> update(:warm, &HoverRead.landed(&1, key, build, data, socket.assigns.editing))
      |> warm_next()

  def handle_async({:warm, key}, {:exit, _reason}, socket),
    do: socket |> assign(:warm, Map.delete(socket.assigns.warm, key)) |> warm_next()

  # A bulk publish or unpublish is back (`Bulk`).
  def handle_async({:desk_bulk, task}, result, socket),
    do: Bulk.handle_async(task, result, socket)

  defp account_path(%{scope_prefix: prefix, dataset: dataset})
       when is_binary(prefix) and prefix != "" and is_binary(dataset),
       do: Paths.studio_path(prefix, ["_account"], dataset)

  defp account_path(_assigns), do: nil

  # The read out landed: the hover held behind it is read now.
  defp warm_next(socket) do
    next = socket.assigns.warm_next
    socket = assign(socket, warm_out: nil, warm_next: nil)

    if next, do: handle_event("warm", %{"href" => next}, socket), else: {:noreply, socket}
  end

  # The editor left the document it had open: its read is kept on only if
  # the editor still holds it as it was opened (`KeptOpens.left/3`).
  defp left(socket, %{editing: target} = before) when target != nil do
    if socket.assigns.editing == target do
      socket
    else
      held = {before[:editor_doc], before[:editor_is_draft], before[:editor_has_published]}
      update(socket, :desk_opened, &KeptOpens.left(&1, target, held))
    end
  end

  defp left(socket, _before), do: socket

  # When the store was read for the load about to run: the oldest kept read
  # it may be handed (a hover's, an earlier open's), else now. Never younger
  # than the read the editor shows.
  defp served_at(assigns, {dataset, _type, _id}) do
    build = EditorBuild.key(dataset, assigns.scope, assigns)

    [KeptOpens.served_at(assigns, build), HoverRead.served_at(assigns, build)]
    |> Enum.reject(&is_nil/1)
    |> Enum.min(fn -> KeptOpens.now() end)
  end

  # The click's editor load landed: what it read is kept (`KeptOpens.opened/5`).
  defp opened(
         %{assigns: %{editing: target, editor_type: type} = assigns} = socket,
         target,
         read_at
       )
       when is_map(assigns.editor_doc) do
    {dataset, ^type, _id} = target
    fetched = {assigns.editor_doc, assigns.editor_is_draft, assigns.editor_has_published}
    build = EditorBuild.key(dataset, assigns.scope, assigns)
    update(socket, :desk_opened, &KeptOpens.opened(&1, target, fetched, build, read_at))
  end

  defp opened(socket, _target, _read_at), do: socket

  # A document a hover read, or the editor opened before, is handed to this
  # one editor load only (`HoverRead.for_load/2`, `KeptOpens.for_load/2`):
  # named while it runs, cleared after it. The read it lands with is kept.
  @impl true
  def handle_info({:desk_edit, target}, socket) do
    socket = assign(socket, :desk_kept_for, target)
    read_at = served_at(socket.assigns, target)
    {:noreply, socket} = EditorHost.edit(socket, target)
    socket = socket |> assign(:desk_kept_for, nil) |> opened(target, read_at)
    {:noreply, update(socket, :warm, &HoverRead.used(&1, target))}
  end

  # A read kept of the changed document goes now, not at the refresh after.
  # Another editor's save of the open document goes into the editor, which
  # may have opened on a read kept from before it (`ListFrame`).
  def handle_info({:document_changed, %{type: _, doc_id: doc_id} = msg}, socket) do
    socket =
      socket
      |> update(:warm, &HoverRead.drop_doc(&1, doc_id))
      |> update(:desk_opened, &KeptOpens.drop_doc(&1, doc_id))
      |> ListFrame.take(msg)
      |> tasks_changed(msg)

    {:noreply, LiveRefresh.changed(socket, msg)}
  end

  # The open Tasks sidebar reads again, once for a burst of task saves.
  def handle_info(:desk_tasks_refresh, socket) do
    if socket.assigns.desk_tasks_open?, do: TasksPanel.refresh()
    {:noreply, assign(socket, :desk_tasks_refresh, nil)}
  end

  # The editor may have taken this save from its list frame (`ListFrame`).
  def handle_info({:doc_updated, _msg} = message, socket),
    do: ListFrame.doc_frame(message, socket)

  # A read kept from a hover may be older than the save: drop them all.
  def handle_info(:desk_refresh, socket),
    do: {:noreply, socket |> LiveRefresh.refresh() |> assign(:warm, %{})}

  # A pane's read landed: the tab title follows the last pane's real title.
  # The pane is named by its id, not its place: a title that lands after a
  # click replaced its pane is no longer anyone's, and a document pane title
  # scoped to a different viewer (e.g. writer-era queued across demotion) is
  # discarded.
  def handle_info({:desk_pane_title, id, title, viewer}, socket) when is_binary(title) do
    panes = socket.assigns.desk_panes

    case Enum.find(panes, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      %{pane: %{kind: kind}} = view when kind in [:doc, :list] ->
        if viewer == socket.assigns[:desk_viewer],
          do: {:noreply, apply_pane_title(socket, panes, view, id, title)},
          else: {:noreply, socket}

      view ->
        {:noreply, apply_pane_title(socket, panes, view, id, title)}
    end
  end

  def handle_info({:desk_pane_title, _id, _title, _viewer}, socket), do: {:noreply, socket}
  def handle_info({:desk_pane_title, _id, _title}, socket), do: {:noreply, socket}

  # A list's menu picked a sort: it sticks for the type, here and for this editor.
  # Titles a list or a document pane has read (`PaneComponent`). Kept for the
  # session's panes to come; a desk that has read more than @doc_titles_cap
  # starts over from the latest read.
  @doc_titles_cap 5_000
  def handle_info({:desk_doc_titles, titles}, socket) when is_map(titles) do
    if is_nil(socket.assigns[:desk_viewer]) do
      known = Map.merge(socket.assigns.doc_titles, titles)
      known = if map_size(known) > @doc_titles_cap, do: titles, else: known
      {:noreply, assign(socket, :doc_titles, known)}
    else
      {:noreply, socket}
    end
  end

  # A list pane says which rows a tick or a Shift-click names (`Bulk.pick/2`).
  # Nothing is written: the page keeps the selection.
  def handle_info({:desk_bulk_pick, pane, mode, ids, last}, socket),
    do: {:noreply, Bulk.picked(socket, pane, mode, ids, last)}

  def handle_info({:desk_list_sort, type, sort}, socket) when is_binary(type) do
    # Only a sort the type offers is kept (the pane checked it too).
    sort = ListMenu.pick(sort, (socket.assigns.desk.menus[type] || %{sorts: []}).sorts)
    :ok = ListMenu.remember(socket, socket.assigns.dataset, type, sort)

    sorts =
      if sort,
        do: Map.put(socket.assigns.list_sorts, type, sort),
        else: Map.delete(socket.assigns.list_sorts, type)

    # A read of the type's list kept from ahead of the pick is in the old
    # order: the re-drawn pane would take it in place of its own sorted read.
    warm = Map.reject(socket.assigns.warm, fn {{_pane, t, _ds, _filter}, _} -> t == type end)

    {:noreply, assign(socket, list_sorts: sorts, warm: warm)}
  end

  # A change Vision's Listen may show (`VisionListenStream`).
  def handle_info({:vision_listen, _ref, _message} = message, socket),
    do: VisionListen.handle_info(message, socket)

  # Vision's Listen stream died without a word; any other :DOWN goes on.
  def handle_info({:DOWN, monitor, :process, _pid, _reason} = message, socket) do
    case socket.assigns[:vision_listen] do
      %{monitor: ^monitor} -> VisionListen.handle_info(message, socket)
      _ -> EditorHost.handle_info(message, socket)
    end
  end

  # A pick or a Remove in a tree codelist (`TreeCodelistField`) comes as a
  # message, and is a step of the document's undo when it landed, as a typed
  # edit is (`DocUndo`, task-a895a60bcc1302d9).
  def handle_info({:tree_codelist_pick, %{} = msg} = message, socket),
    do:
      DocUndo.around("tree_codelist_pick", msg, socket, fn socket ->
        EditorHost.handle_info(message, socket)
      end)

  # The hold ended while the question was open: it closes, as Stay.
  def handle_info(:desk_leave_cleared, socket) do
    if socket.assigns.desk_leave && is_nil(LeaveGuard.doc(socket.assigns)),
      do: handle_event("desk-leave-stay", %{}, socket),
      else: {:noreply, socket}
  end

  def handle_info(message, socket), do: EditorHost.handle_info(message, socket)

  defp apply_pane_title(socket, panes, view, id, title) do
    socket = assign(socket, :titles, Map.put(socket.assigns.titles, id, title))

    if view.index == length(panes) - 1,
      do: assign(socket, :page_title, title),
      else: socket
  end

  # After each render (`LeaveGuard.follow/1`): a local capture, so the
  # receipt census reads the hook (LIVEVIEW-HOOK-FN-RESOLVES).
  defp leave_follow(socket), do: LeaveGuard.follow(socket)

  defp tasks_caller_context(assigns) do
    caller = assigns.desk_viewer || assigns.scope[:caller_context]

    if caller && not assigns.caps.admin,
      do: Barkpark.Content.CallerContext.without_admin(caller),
      else: caller
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Style.sheet barkui_loaded?={assigns[:desk_chrome?] == true} />
    <DocStyle.sheet />
    <BarkparkWeb.Studio.Desk.VisionStyle.sheet :if={@desk_tool == :vision} />
    <BarkparkWeb.Studio.Desk.TasksStyle.sheet :if={@desk_tasks?} />
    <div
      class="dk dk-tasks-host"
      data-tasks-open={@desk_tasks_open?}
      style="flex: 1 1 auto; min-height: 0; display: flex; flex-direction: column"
    >
    <%!-- The navbar's Tasks sidebar (`TasksPanel`), at the right of the panes. --%>
    <.live_component
      :if={@desk_tasks_open?}
      module={TasksPanel}
      id="dk-tasks"
      dataset={@dataset}
      workspace_id={@current_workspace.id}
      project_id={assigns[:current_project] && assigns[:current_project].id}
      skin={Barkpark.Tenancy.workspace_theme(@current_workspace)}
      target={active_doc_id(@active, assigns[:editor_doc])}
      base={@base}
      root={@desk.root}
      perspective={Panes.perspective(@desk_uri)}
      write_authz={BarkparkWeb.Studio.Desk.TaskWriteGate.authz(assigns)}
      caller_context={tasks_caller_context(assigns)}
      writable?={is_nil(@desk_viewer)}
    />
    <%!-- The search is a dialog, as the TanStack Studio's: the navbar's
          search button (`data-desk-search-open`), Cmd+K and "/" open it
          (`bp-desk.js`). A patch keeps it open: `open` is the browser's. --%>
    <dialog
      id="dk-search-dialog"
      class="dk-search-dialog"
      aria-label={gettext("Search documents")}
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
    >
      <Search.box
        query={@desk_search}
        hits={@desk_search_hits}
        drawn={@desk_search_drawn}
        root={@desk.root}
        base={@base}
        perspective={Panes.perspective(@desk_uri)}
      />
    </dialog>
    <%!-- In a box of its own: drawn among the desk's own children, the
          question moved `#desk-panes` in the DOM and the pane lost its
          scroll (`LeaveGuard`). --%>
    <div id="dk-leave-host">
      <LeaveGuard.dialog :if={@desk_leave} id="dk-leave-dialog" leave={@desk_leave} message={LeaveGuard.message(assigns)} />
    </div>
    <%!-- The navbar's Create new (J37): its button is the layout's. --%>
    <NewDocMenu.picker picks={NewDocMenu.picks(@desk.new, assigns)} />
    <%!-- The presence profile (the display name and colour others see):
          the navbar's own pill and the drawer's "Your profile" open it, with
          a document open or not. The hosted editor's shell leaves its own
          copy out (`EditorHost`), so there is one. --%>
    <BarkparkWeb.StudioComponents.profile_modal
      show_profile={@show_profile}
      user_name={@user_name}
      user_name_fallback={assigns[:user_name_fallback]}
      user_color={@user_color}
      account_label={assigns[:account_label]}
      account_path={account_path(assigns)}
      profile_error={assigns[:profile_error]}
    />
    <LiveRefresh.gone_notice gone={@desk_gone} panes={@desk_panes} chain={@chain} base={@base} />
    <%!-- `panes` is the TanStack Studio's name for this element. It is the
          page's main landmark until the Studio's editor, which brings its
          own, is hosted in it. The two labels are `bp-desk.js`'s: it names
          the strips and the dividers it draws, and fills in the title. --%>
    <%!-- What a document frame's header holds before the editor lands
          (`FrameHead`), outside the panes so their walk never meets it. --%>
    <FrameHead.template />
    <%!-- What an action did, as a toast at the bottom right (`Toasts`). --%>
    <BarkparkWeb.Studio.PublishReview.dialog review={assigns[:publish_review]} schema={assigns[:editor_schema]} />
    <Toasts.host flash={@flash} />
    <div
      class="pane-layout panes dk"
      id="desk-panes"
      data-testid="panes"
      data-skin={Barkpark.Tenancy.workspace_theme(@current_workspace)}
      role={if is_nil(@active), do: "main"}
      data-focus-mode={@desk_focus != nil}
      data-desk-expand={gettext("Expand %{title}", title: "%{title}")}
      data-desk-resize={gettext("Resize pane")}
      data-desk-field-actions={BarkparkWeb.StaticAssets.path("bp-desk-field-actions.js")}
      data-desk-comments={BarkparkWeb.StaticAssets.path("bp-desk-comments.js")}
      data-desk-doc-clip={BarkparkWeb.StaticAssets.path("bp-desk-doc-clip.js")}
      data-desk-tags={BarkparkWeb.StaticAssets.path("bp-desk-tags.js")}
      data-desk-codelist={BarkparkWeb.StaticAssets.path("bp-desk-codelist.js")}
      data-desk-lang-tabs={BarkparkWeb.StaticAssets.path("bp-desk-lang-tabs.js")}
      data-desk-validation={BarkparkWeb.StaticAssets.path("bp-desk-validation.js")}
      data-desk-bulk={BarkparkWeb.StaticAssets.path("bp-desk-bulk.js")}
      data-desk-row-window={BarkparkWeb.StaticAssets.path("bp-desk-row-window.js")}
      data-desk-array-menu={BarkparkWeb.StaticAssets.path("bp-desk-array-menu.js")}
      data-desk-image={BarkparkWeb.StaticAssets.path("bp-desk-image.js")}
      data-desk-navbar={BarkparkWeb.StaticAssets.path("bp-desk-navbar.js")}
      data-desk-undo={BarkparkWeb.StaticAssets.path("bp-desk-undo.js")}
      data-desk-locked-value={BarkparkWeb.StaticAssets.path("bp-desk-locked-value.js")}
      data-desk-revision-focus={BarkparkWeb.StaticAssets.path("bp-desk-revision-focus.js")}
      data-desk-vision-js={BarkparkWeb.StaticAssets.path("bp-desk-vision.js")}
      data-desk-new-doc={BarkparkWeb.StaticAssets.path("bp-desk-new-doc.js")}
      data-desk-leave={BarkparkWeb.StaticAssets.path("bp-desk-leave.js")}
      data-desk-toast={BarkparkWeb.StaticAssets.path("bp-desk-toast.js")}
      data-desk-presence={BarkparkWeb.StaticAssets.path("bp-desk-presence.js")}
      style="flex: 1 1 auto; min-height: 0"
      phx-hook="Desk"
    >
      <%!-- The desk's Vision (`Desk.Vision`) in place of the panes. --%>
      <Vision.tool
        :if={@desk_tool == :vision}
        dataset={@dataset}
        datasets={@vision_datasets}
        scope_prefix={@scope_prefix}
      />
      <VisionSaved.panel
        :if={@desk_tool == :vision and @vision_saved}
        saved={@vision_saved}
        skin={Barkpark.Tenancy.workspace_theme(@current_workspace)}
      />
      <%!-- One loop, so the panes are in the page in chain order: the layout
            and the keys read that order. --%>
      <%= for view <- @desk_panes, @desk_tool != :vision do %>
      <%!-- The editor's section has an id of its own. On the pane's id the
            patch turned the pane into the editor in place, so the browser
            never let the pane's component go; a Back to that document then
            drew the component as an empty section until the editor came
            (row 5). --%>
      {if view.index == @active, do: EditorHost.pane(assigns, %{view | id: view.id <> "-editor"})}
      <.live_component
        :if={view.index != @active}
        module={PaneComponent}
        id={view.id}
        pane={view.pane}
        index={view.index}
        node={view.node}
        follows={view.follows}
        hint={view.title}
        hold={
          (view.index == length(@desk_panes) - 1 and @pending != nil) or
            (@viewer_recheck_pending and view.pane.kind in [:doc, :list] and
               @desk_viewer == Barkpark.Content.CallerContext.anonymous())
        }
        warm={HoverRead.pane_data(@warm, view.key, @desk_viewer)}
        panes={@chain}
        base={@base}
        scope_prefix={@scope_prefix}
        ops?={assigns[:ops_access?] != false}
        dataset={@dataset}
        scope={@scope}
        viewer={@desk_viewer}
        seat_authz={Map.take(assigns, [:api_token, :current_user, :current_workspace])}
        seat_caps={Map.take(@caps, [:read, :write, :admin])}
        list_sort={ListMenu.kept(@list_sorts, @desk.menus, view.pane[:type])}
        orderings={menu(@desk, view).orderings}
        choices={if is_nil(@desk_viewer), do: @desk.new[view.pane[:type]] || [], else: []}
        writable?={is_nil(@desk_viewer)}
        admin?={@shares_admin?}
        sorts={menu(@desk, view).sorts}
        sort_aliases={menu(@desk, view)[:aliases]}
        default={menu(@desk, view).default}
        focus={FocusMode.of(assigns, view)}
        bulk={if @shares_admin?, do: Bulk.of(assigns, view.id)}
        bulk_confirm={@desk_bulk_confirm && @desk_bulk_confirm.pane == view.id && @desk_bulk_confirm}
        held={BarkparkWeb.Studio.StudioLive.PageTitle.held(assigns, view.pane[:type])}
        frames={@desk.frames}
      />
      <% end %>
    </div>
    </div>
    """
  end

  # The document open in the desk, for the Tasks sidebar's Active Document.
  defp active_doc_id(active, %{doc_id: id}) when is_integer(active) and is_binary(id),
    do: Barkpark.Content.published_id(id)

  defp active_doc_id(_active, _doc), do: nil

  # A task saved elsewhere, the Tasks sidebar open: it reads again a moment
  # later, so a burst of saves (an import, a bulk close) is one read
  # (task-e9d318ece27b4906). The read keeps to the desk's scope (`TasksRead`).
  defp tasks_changed(%{assigns: %{desk_tasks_open?: true, desk_tasks_refresh: nil}} = socket, %{
         type: "task"
       }),
       do:
         assign(socket, :desk_tasks_refresh, Process.send_after(self(), :desk_tasks_refresh, 120))

  defp tasks_changed(socket, _msg), do: socket

  # The tree is the same for every click in a dataset: build it once.
  # Kept while the dataset AND the scope (workspace, project) match: a live
  # patch to another workspace's desk URL with the same dataset slug kept the
  # old workspace's tree, menus and forms (task-15bd2128c7dbcd2a).
  # Keyed on the workspace and project only (`Bulk` keys the same): the
  # caller context in `scope` is rebuilt per call. And while the rest of the
  # key the editor takes the tree under still holds (`EditorBuild.key/3`): no
  # schema saved since (task-048d164f3ecb4edd), the same locale and the same
  # workspace and project rows (task-e0a94fe8a3314523). A tree the editor
  # would refuse is rebuilt, not kept for the panes alone.
  defp desk(%{dataset: dataset, scope: key, gated: %{key: built}} = desk, dataset, scope, assigns) do
    if key == tree_scope(scope) and built == EditorBuild.key(dataset, scope, assigns),
      do: desk,
      else: desk(nil, dataset, scope, assigns)
  end

  defp desk(_stale, dataset, scope, assigns) do
    # Read before the build (the socket, or the callback's memo, keeps it for
    # `keep/4`): a schema saved during the build moves it past the kept key.
    _version = EditorBuild.schema_version(assigns, scope)

    # The Studio's pane walk builds this same tree for the editor; it takes
    # this one when the key matches (`EditorBuild`).
    gated =
      dataset |> Structure.build([defer_group_by: true] ++ scope) |> StructureCopy.localize()

    root = gated |> root_title() |> Tree.normalize()

    # The list menus' sorts per type (`ListMenu`) and the types each type's
    # panes show through a reference (`LiveRefresh`), read with the tree: once.
    %{
      dataset: dataset,
      scope: tree_scope(scope),
      root: root,
      gated: EditorBuild.keep(gated, dataset, scope, assigns),
      nodes: Tree.index(root),
      menus: ListMenu.menus(dataset, scope),
      new: NewDocMenu.all(dataset, scope),
      targets: LiveRefresh.targets(dataset, scope),
      # The form each type's document loads in (`DocFrame`).
      frames: DocFrame.shapes(dataset, scope)
    }
  end

  defp tree_scope(scope), do: Keyword.take(scope, [:workspace_id, :project_id])

  defp menu(desk, view),
    do: desk.menus[view.pane[:type]] || %{orderings: [], sorts: [], default: "updated"}

  # The root's fallback title, when the desk document names none, is
  # Barkpark's word. Only the desk translates it: the old Studio makes its
  # pane's id from the title (`pane-structure`), so `StructureCopy` keeps it.
  # The TanStack Studio titles its root "Content" when no desk is declared
  # (a declared desk's own title otherwise); Barkpark.Structure's default is
  # "Structure". Two panes must not share a title (the strips, the headings
  # and the close links name them), so when a root row is itself titled
  # "Content" (Barkpark.Structure's content-types group) the root keeps
  # "Structure", in the viewer's language.
  @doc false
  def root_title(%{id: "root", title: "Structure"} = root) do
    content = gettext("Content")
    taken? = Enum.any?(root.items || [], &(Map.get(&1, :title) in [content, "Content"]))
    Map.put(root, :title, if(taken?, do: gettext("Structure"), else: content))
  end

  def root_title(root), do: root

  # A groupBy is built deferred, with no groups: the menu that opens it builds
  # them, as the Studio's own walk does (`Structure.expand/3`), and keeps them
  # for the visit, so its groups' lists find their nodes too.
  defp expand_open(desk, panes, dataset, scope) do
    Enum.reduce(panes, desk, fn
      %{missing: true}, desk ->
        desk

      %{kind: :menu, node: id}, desk ->
        case desk.nodes[id] do
          %{deferred: {:group_by, _item, _idx}} = node ->
            open =
              node
              |> Structure.expand(dataset, group_scope(scope, dataset))
              |> StructureCopy.localize()
              |> Tree.normalize()

            %{desk | nodes: Map.merge(desk.nodes, Tree.index(open))}

          _ ->
            desk
        end

      _pane, desk ->
        desk
    end)
  end

  defp group_scope(scope, dataset),
    do: ViewerClamp.projection_scope(scope, dataset, scope[:viewer])

  # The earlier pane that reads the same document (a split sibling's first):
  # the later one shows that read instead of making its own.
  defp leader(%{pane: %{kind: :doc}, key: key, index: index}, views),
    do: Enum.find_value(views, &((&1.key == key and &1.index < index) && &1.id))

  defp leader(_view, _views), do: nil
end
