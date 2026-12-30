defmodule BarkparkWeb.Studio.Desk.PaneComponent do
  @moduledoc """
  One pane of the desk slice (`BarkparkWeb.Studio.DeskLive`). Each pane owns
  its own data, so a click builds only the pane it opens: the panes that
  stay keep what they read, and the new one draws its frame at once and
  fills in when its read lands.

  A desk list or the root needs no read (the tree is in memory). A document
  list and a document read in a task (`start_async/3`); a read that fails is
  this pane's to show, with a Retry, and the other panes stay up.

  Every read emits `[:barkpark, :desk, :pane_load]` with `%{kind, key}`, so
  a test or the scorecard can count what a click cost.
  """

  use BarkparkWeb, :live_component

  alias Barkpark.Content
  alias Barkpark.Content.TitleDerivation
  alias Barkpark.Structure
  alias BarkparkWeb.LiveAuth
  alias BarkparkWeb.LiveScope
  alias BarkparkWeb.PreviewDay
  alias BarkparkWeb.Studio.Desk.Bulk
  alias BarkparkWeb.Studio.Desk.BulkBar
  alias BarkparkWeb.Studio.Desk.DocFooter
  alias BarkparkWeb.Studio.Desk.DocFrame
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.Desk.FieldText
  alias BarkparkWeb.Studio.Desk.FocusMode
  alias BarkparkWeb.Studio.Desk.ListMenu
  alias BarkparkWeb.Studio.Desk.ListRow
  alias BarkparkWeb.Studio.Desk.ListSearch
  alias BarkparkWeb.Studio.Desk.NewDocMenu
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.Refs
  alias BarkparkWeb.Studio.Desk.RowWindow
  alias BarkparkWeb.Studio.Desk.Rows
  alias BarkparkWeb.Studio.Desk.Tree
  alias BarkparkWeb.Studio.DocTitle
  alias BarkparkWeb.Studio.PaneBuilder
  alias BarkparkWeb.Studio.StudioLive.Paths
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp
  alias Phoenix.LiveView.AsyncResult

  @page 100

  @impl true
  def mount(socket), do: {:ok, BarkparkWeb.Studio.ComponentReadMemo.attach(socket)}

  # The page says this pane's data changed under it (someone saved): read
  # again, keeping what is on screen until the new read lands. A read still
  # out is let land (a storm of saves would otherwise restart it for ever,
  # and the pane would never fill); one more read follows it.
  #
  # The read is for the pane's own `:viewer`, which only the page's render
  # writes (`update/2` below): a refresh is queued, so one asked before a
  # seat cut may run after the page drew this pane for the viewer it is now,
  # and it must not put the old viewer back (#35937 round 2). The page asks
  # the viewer afresh and draws the panes with it before its refresh runs
  # (`LiveRefresh.refresh/1`); a viewer change there drops the read for the
  # old one and reads for the new.
  #
  # `refresh: :retry` is the Retry button of a document pane, routed through
  # the page so the viewer is asked afresh (`LiveRefresh`): a read already
  # under way was started by that render, for that viewer, and answers it.
  @impl true
  def update(%{refresh: how}, socket) do
    cond do
      socket.assigns[:in_flight] and how == :retry -> {:ok, socket}
      socket.assigns[:in_flight] -> {:ok, assign(socket, :again, true)}
      how == :retry -> {:ok, read_async(socket)}
      true -> {:ok, load(socket)}
    end
  end

  # A pane with this pane's key (a split sibling) asks for its read rather
  # than reading too: answered now, or when the read under way lands.
  def update(%{share_with: {id, viewer}}, socket) do
    socket = assign(socket, :sharers, Enum.uniq([id | socket.assigns.sharers]))

    {:ok,
     if(socket.assigns.data.loading || read_viewer(socket.assigns) != viewer,
       do: socket,
       else: share(socket)
     )}
  end

  def update(%{shared: {key, viewer, data}}, socket) do
    cond do
      key != socket.assigns.data_key -> {:ok, socket}
      viewer != read_viewer(socket.assigns) -> {:ok, socket}
      # A failure is for a pane still waiting; one that has read since keeps it.
      data.failed && !socket.assigns.in_flight -> {:ok, socket}
      data.failed -> {:ok, socket |> assign(:data, data) |> landed()}
      true -> {:ok, socket |> adopt(data.result) |> landed()}
    end
  end

  # A document of this list was deleted from the editor (`Handlers.Delete`):
  # the page is told where its row sat among the rows drawn, so the desk's
  # script can focus the row that takes its place (#28243). nil when the
  # list did not draw it.
  def update(%{focus_after_delete: %{type: type, id: id}}, socket) do
    {:ok,
     push_event(socket, "bp:focus-after-delete", %{type: type, id: id, index: row_at(socket, id)})}
  end

  # A bulk action under way says how far it is (`Bulk`).
  def update(%{bulk_at: at}, socket), do: {:ok, assign(socket, :bulk_at, at)}

  # Typing in the list's search box paused (`ListSearch`).
  def update(%{list_search_due: due}, socket), do: {:ok, ListSearch.due(socket, due, &load/1)}

  def update(assigns, socket) do
    had_key? = Map.has_key?(socket.assigns, :data_key)
    before_viewer = if had_key?, do: read_viewer(socket.assigns)

    socket =
      socket
      |> assign(
        Map.take(
          assigns,
          ~w(id pane index panes base scope_prefix ops? dataset scope viewer node follows orderings sorts sort_aliases default hint focus bulk bulk_confirm choices held frames writable? admin? seat_authz seat_caps)a
        )
      )
      |> assign_new(:bulk, fn -> nil end)
      |> assign_new(:bulk_confirm, fn -> nil end)
      |> assign_new(:bulk_at, fn -> 1 end)
      |> assign_new(:sharers, fn -> [] end)
      |> assign_new(:hint, fn -> nil end)
      |> assign_new(:viewer, fn -> nil end)
      |> assign_new(:held, fn -> nil end)
      |> assign_new(:frames, fn -> %{} end)
      |> assign_new(:focus, fn -> nil end)
      |> assign_new(:orderings, fn -> [] end)
      |> assign_new(:choices, fn -> [] end)
      |> assign_new(:sorts, fn -> [] end)
      |> assign_new(:default, fn -> "updated" end)
      |> assign_new(:limit, fn -> Rows.page() end)
      |> assign_new(:search_limit, fn -> Rows.page() end)
      # The sort this editor keeps for the type (`ListMenu`), at first.
      |> assign_new(:sort, fn -> assigns[:list_sort] end)
      |> assign_new(:in_flight, fn -> false end)
      |> assign_new(:again, fn -> false end)
      |> assign_new(:more, fn -> :idle end)
      |> ListSearch.init()
      |> RowWindow.init()

    key = data_key(assigns.pane, assigns.dataset, assigns.node)
    viewer_changed? = had_key? and read_viewer(socket.assigns) != before_viewer
    same? = socket.assigns[:data_key] == key and not viewer_changed?
    socket = if viewer_changed?, do: clear_data(socket), else: socket
    # `loading` is nil once the read has landed, so `&&`, not `and`.
    waiting? = same? && socket.assigns.data.loading
    warm = assigns[:warm]

    cond do
      # What a hover already read: the pane opens with its data. A pane that
      # shows rows and reads again (a search, a sort) keeps its newer read:
      # any hover re-draws the page and hands the old page back. Not a pane
      # held for the editor: it keeps the frame `bp-desk.js` drew at the
      # click until the editor lands, with no read-only copy of the form in
      # between (task-32a5956065c81200).
      warm && !assigns[:hold] && ((waiting? && !socket.assigns.data.ok?) || not same?) ->
        socket = socket |> assign(:data_key, key) |> adopt(warm)
        {:ok, assign(socket, in_flight: false, again: false)}

      # Loading with no read out and no editor coming: the pane was drawn on
      # hold for the editor and is a read-only parent now. Nothing else
      # would ever fill it.
      waiting? && !socket.assigns.in_flight && !assigns[:hold] ->
        {:ok, load(socket)}

      same? ->
        {:ok, socket}

      # Wait for the editor or for the page to verify the viewer again.
      assigns[:hold] ->
        {:ok,
         assign(socket,
           data_key: key,
           data: AsyncResult.loading(),
           in_flight: false,
           again: false,
           more: :idle
         )}

      true ->
        socket =
          if viewer_changed?,
            do: assign(socket, in_flight: false, again: false),
            else: socket

        {:ok, socket |> assign(:data_key, key) |> load()}
    end
  end

  @doc """
  What a pane's data depends on: two panes with one key show one read. A
  list read published (`Panes.with_perspective/2`) is another read.
  """
  @spec data_key(Panes.pane(), String.t(), struct() | nil) :: term()
  def data_key(pane, dataset, node) do
    name = Panes.pane_key(pane)
    name = if pane[:perspective] == :published, do: {name, :published}, else: name
    {name, pane[:type], dataset, node && node.filter}
  end

  @doc """
  One pane's read, as the pane itself runs it. `DeskLive` runs it ahead of a
  click when a row is hovered (`source: :warm`), and a list's first page in
  the page's first render (`source: :first`, `ListFirst`).
  """
  @spec read_pane(Panes.pane(), struct() | nil, String.t(), keyword(), :pane | :warm | :first) ::
          map()
  def read_pane(pane, node, dataset, scope, source \\ :pane) do
    meta = %{kind: pane.kind, key: data_key(pane, dataset, node), source: source}
    :telemetry.execute([:barkpark, :desk, :pane_load], %{count: 1}, meta)
    data = reader().(pane, node, dataset, scope, provisional_title(pane, node))
    # The editor's document goes with a hover's read only (`HoverRead`).
    if source == :warm, do: data, else: Map.delete(data, :editor_doc)
  end

  @impl true
  # A document pane's read redacts for its viewer, which the page asks afresh
  # (the seat may have been cut since the read failed) and hands back with a
  # `refresh: :retry` (`LiveRefresh`). Any other pane reads at once.
  def handle_event("retry", _params, %{assigns: %{pane: %{kind: :doc}}} = socket) do
    send(self(), {:desk_pane_retry_click, socket.assigns.id})
    {:noreply, socket}
  end

  def handle_event("retry", _params, socket), do: {:noreply, read_async(socket)}

  # A list's own controls. They are this pane's state, not the URL's.
  #
  # The list scrolled to its last row (`phx-viewport-bottom`).
  def handle_event("more", _params, socket),
    do: {:noreply, if(more?(socket), do: read_more(socket), else: socket)}

  # A pick in the list menu (`ListMenu`); the page keeps it for the type.
  # "" is Default sort; anything else must be one the type offers, or the
  # pick is ignored: nothing read, nothing kept.
  def handle_event("sort", %{"sort" => name}, socket) when is_binary(name) do
    sort = if name != "", do: ListMenu.pick(name, socket.assigns.sorts)

    if name != "" and is_nil(sort) do
      {:noreply, socket}
    else
      send(self(), {:desk_list_sort, socket.assigns.pane.type, sort})
      {:noreply, socket |> assign(sort: sort, lit: 0) |> load()}
    end
  end

  # A long list's rows in view (`RowWindow`, bp-desk-row-window.js).
  def handle_event("rows-window", params, socket),
    do: {:noreply, RowWindow.move(socket, params)}

  # A row's tick, or a Shift-click on a row (`Bulk`): the page keeps the selection.
  def handle_event("bulk-pick", params, socket), do: Bulk.pick(socket, params)

  # The list's own search box (`ListSearch`): typing, its keys, Enter, Clear.
  def handle_event("list-search" <> _ = event, params, socket),
    do: ListSearch.handle(event, params, socket, &load/1)

  @impl true
  def handle_async(:load, _result, %{assigns: %{in_flight: false}} = socket),
    do: {:noreply, socket}

  # A read is for the key and viewer it was started with. One that lands
  # after the pane's key or viewer has moved on (the pane was put on hold for
  # the editor, took a hover's read, or its seat was cut) is not this pane's
  # data: it is dropped without adopting or sharing it.
  def handle_async(:load, {:ok, {key, viewer, data}}, socket) do
    cond do
      key != socket.assigns.data_key ->
        {:noreply, socket}

      viewer != read_viewer(socket.assigns) ->
        {:noreply, landed(socket)}

      true ->
        {:noreply, socket |> adopt(data) |> ListSearch.landed() |> landed()}
    end
  end

  # The page reads a failed pane again by itself (`LiveRefresh`, J50).
  def handle_async(:load, {:exit, reason}, socket) do
    send(self(), {:desk_pane_failed, socket.assigns.id})
    data = AsyncResult.failed(socket.assigns.data, reason)
    {:noreply, socket |> assign(:data, data) |> share() |> landed()}
  end

  # A whole read supersedes the page, even if the page task exits. Keep the
  # request in the task name so a late failure cannot affect another search.
  def handle_async({:more, request}, result, %{assigns: %{more: request}} = socket) do
    socket = assign(socket, :more, :idle)
    {:noreply, if(more?(socket), do: apply_page(socket, result), else: socket)}
  end

  def handle_async({:more, _request}, _result, socket), do: {:noreply, socket}

  defp apply_page(socket, {:ok, {seat, %{entries: rows, more?: more?} = page}}) do
    cond do
      page[:refused] || pagination_seat(socket) != {:ok, seat} ->
        assign(socket, :more, :failed)

      page[:searched] ->
        socket
        |> assign(:search_limit, max(Rows.page(), length(rows)))
        |> adopt(page)
        |> ListSearch.landed()

      rows == [] ->
        socket

      true ->
        held = socket.assigns.data.result
        {socket, page} = prepare_rows(socket, page)
        data = AsyncResult.ok(%{held | entries: held.entries ++ page.entries, more?: more?})

        socket
        |> assign(:data, data)
        |> assign(:limit, socket.assigns.limit + length(rows))
        |> RowWindow.grown(length(held.entries))
    end
  end

  # A task exit or a read that returned only an error note. Keep the rows
  # and limit so Retry and another scroll both ask for the same page.
  defp apply_page(socket, _failure), do: assign(socket, :more, :failed)

  # The ordinary list and the current search grow independently.
  defp limit_key(nil), do: :limit
  defp limit_key(_term), do: :search_limit

  defp more?(%{assigns: %{data: data} = assigns}) do
    data.ok? and !data.loading and !assigns.in_flight and !is_reference(assigns.more) and
      data.result[:searched] == ListSearch.term(assigns.q) and data.result[:more?] == true and
      !capped?(assigns)
  end

  # A refresh can return fewer distinct matches than the requested limit.
  defp capped?(%{data: %{result: %{more?: true, searched: q, entries: rows}}})
       when is_binary(q),
       do: length(rows) >= Rows.max_rows()

  defp capped?(%{data: %{result: result}} = assigns),
    do: result[:more?] == true and assigns.limit >= Rows.max_rows()

  # Check the seat both before reading more and before showing the result.
  defp read_more(socket) do
    case pagination_seat(socket) do
      {:ok, seat} -> read_more(socket, seat)
      :error -> assign(socket, :more, :failed)
    end
  end

  defp pagination_seat(%{assigns: %{seat_authz: authz, seat_caps: caps}}) do
    with {:ok, _, {_, _, live_caps, _} = seat} <- LiveScope.workspace_read_seat(authz),
         ^caps <- Map.take(live_caps, [:read, :write, :admin]) do
      {:ok, seat}
    else
      _ -> :error
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] -> :error
  end

  defp read_more(socket, seat) do
    %{pane: pane, node: node, dataset: dataset, scope: scope} = socket.assigns
    %{panes: panes, index: index, sort: sort} = socket.assigns

    pane =
      if q = socket.assigns.data.result[:searched] do
        # A save can move an unseen match above the old page boundary.
        limit = min(socket.assigns.search_limit + Rows.page(), Rows.max_rows())
        pane |> with_query(panes, index, limit, sort) |> Map.put(:search, q)
      else
        # Ordinary lists still append the rest in one read.
        held = socket.assigns.limit
        Map.put(pane, :query, Rows.query(panes, index, Rows.max_rows() - held, sort, held))
      end

    scope = with_viewer(scope, read_viewer(socket.assigns))
    request = make_ref()

    socket
    |> assign(:more, request)
    |> start_async(
      {:more, request},
      in_locale(fn -> {seat, read_pane(pane, node, dataset, scope)} end)
    )
  end

  # A read is back. A save that came while it was out is read now.
  defp landed(%{assigns: %{again: true}} = socket),
    do: socket |> assign(again: false) |> load()

  defp landed(socket), do: assign(socket, :in_flight, false)

  # Tell the page the document titles before turning tree rows into links
  # to their children, on the first page and every page added by scrolling.
  defp prepare_rows(%{assigns: %{pane: pane, node: node}} = socket, data) do
    socket = tell_titles(socket, doc_titles(pane, data))
    {socket, Tree.tree_rows(data, pane, node)}
  end

  defp adopt(socket, data) do
    # The tab title follows the last pane; only the page can set it.
    # Include the viewer this read was scoped to so a writer-era announcement
    # queued across demotion cannot overwrite the restricted title cache.
    send(self(), {:desk_pane_title, socket.assigns.id, data.title, read_viewer(socket.assigns)})
    {socket, data} = prepare_rows(socket, data)

    # Which key the result on screen was read for: while the pane reads for
    # another, the last result stays (`shown_key`).
    socket
    |> ListSearch.keep_lit(data)
    |> assign(:more, :idle)
    |> assign(:data, AsyncResult.ok(data))
    |> assign(:shown_key, socket.assigns.data_key)
    |> share()
  end

  # Hand this pane's read, landed or failed, to the panes that asked for it.
  # After a failure they stay on the list: the read that follows (Retry, or
  # the page's own) is theirs too.
  defp share(%{assigns: %{sharers: sharers, data_key: key, data: data} = assigns} = socket) do
    viewer = read_viewer(assigns)
    for id <- sharers, do: send_update(__MODULE__, id: id, shared: {key, viewer, data})
    if data.failed, do: socket, else: assign(socket, :sharers, [])
  end

  defp clear_data(socket), do: assign(socket, data: AsyncResult.loading(), shown_key: nil)

  # Discard content reads started for the previous seat.
  defp read_viewer(%{pane: %{kind: kind}, viewer: viewer}) when kind in [:doc, :list, :menu],
    do: viewer

  defp read_viewer(_assigns), do: nil

  # The TanStack Studio's names for a pane: "types", or "doc:<id>".
  defp pane_name(%{kind: :types}), do: "types"
  defp pane_name(%{kind: :doc, id: id}), do: "doc:#{id}"
  defp pane_name(_pane), do: false

  @impl true
  def render(assigns) do
    # A combobox's active descendant must stay in the DOM as the list scrolls.
    rw = unless ListSearch.searching?(assigns), do: RowWindow.drawn(assigns)
    assigns = assign(assigns, :rw, rw)

    ~H"""
    <section
      id={@id}
      class={["pane-column", "dk-pane", "pane", to_string(@pane.kind), @pane.kind == :doc && "dk-doc"]}
      data-pane-index={@index}
      data-pane-kind={@pane.kind}
      data-testid={@pane.kind == :doc && "document-pane"}
      data-pane={pane_name(@pane)}
      aria-label={title(assigns)}
      aria-busy={@data.loading && "true"}
      data-desk-focused={@focus[:on] == true}
    >
      <div class="pane-header">
        <%!-- A read-only document says its state as the edit pane does, with
              the TanStack Studio's Published / Draft pills (`DocStatus`); its
              title is then the big one in the column, and this one is for
              screen readers (`Desk.Style`). --%>
        <DocStatus.chips
          :if={@pane.kind == :doc && @data.ok? && is_boolean(@data.result[:draft?])}
          doc={@data.result}
          draft?={@data.result.draft?}
          published?={@data.result[:published?] == true}
        />
        <%!-- A document pane's title is a div with the heading role, as the
              edit pane's (`EditorHost`): in focus mode it holds the
              breadcrumb nav, and one tag in both modes keeps the focus on the
              button after it. --%>
        <h2 :if={!@focus} class="pane-header-title">{title(assigns)}</h2>
        <div :if={@focus} class="pane-header-title" role="heading" aria-level="2">
          <%= if @focus.on do %>
            <FocusMode.crumbs
              views={@focus.views}
              titles={@focus.titles}
              index={@index}
              chain={@focus.chain}
              base={@focus.base}
              title={title(assigns)}
            />
          <% else %>
            {title(assigns)}
          <% end %>
        </div>
        <%!-- J18: Create new, its ways to start (`NewDocMenu`); the new
              document opens after this pane. --%>
        <NewDocMenu.button
          :if={@pane.kind == :list and assigns[:writable?] != false}
          id={@id}
          index={@index}
          type={@pane.type}
          label={gettext("Create new %{type}", type: (@data.ok? && @data.result[:type_title]) || @pane.type)}
          choices={@choices}
          creatable={creatable?(assigns)}
        />
        <ListMenu.menu
          :if={@pane.kind == :list}
          id={@id}
          index={@index}
          sort={@sort}
          default={ListMenu.default(@default, @node)}
          drawn={ListSearch.sorted(assigns)}
          aliases={assigns[:sort_aliases] || %{}}
          orderings={@orderings}
          named={(@data.ok? && @data.result[:sorts]) || []}
          selecting={if assigns[:admin?] != false and Bulk.selectable?(@pane, @node), do: Bulk.active?(@bulk)}
          myself={@myself}
        />
        <FocusMode.button :if={@focus} id={"#{@id}-focus"} index={@index} on={@focus.on} />
        <.link
          :if={@index > 0}
          patch={@panes |> Panes.close_from(@index, @base) |> Panes.in_perspective(@panes)}
          class={["dk-close", @pane.kind == :doc && "icon-btn"]}
          aria-label={gettext("Close %{title}", title: title(assigns))}
        >
          <span aria-hidden="true">×</span>
        </.link>
      </div>
      <ListSearch.box
        :if={@pane.kind == :list}
        id={@id}
        q={@q}
        active={ListSearch.lit_id(assigns)}
        searching={ListSearch.searching?(assigns)}
        myself={@myself}
      />
      <%!-- Replace the scroller only when a different search lands. The
           box keeps focus, and adding pages keeps the scroll position. --%>
      <div
        id={@data.ok? && @data.result[:searched] && "#{@id}-scroll-#{Base.url_encode64(@data.result.searched)}"}
        class={["pane-body", @pane.kind == :list && "list-rows"]}
        data-selecting={Bulk.active?(@bulk)}
        data-windowed={@rw != nil}
      >
        <%!-- A document loads in its type's form (`DocFrame`), the frame
              `bp-desk.js` drew at the click from the list's template. --%>
        <DocFrame.frame
          :if={@data.loading && !@data.ok? && framed?(@pane, @frames)}
          shape={@frames[@pane[:type]]}
          title={title(assigns)}
        />
        <div
          :if={@data.loading && !@data.ok? && !framed?(@pane, @frames)}
          class="dk-skeleton"
          aria-hidden="true"
        >
          <div :for={_ <- 1..6} class="pane-item"><span class="dk-bone"></span></div>
        </div>
        <.read_error :if={@data.failed} event="retry" target={@myself} />
        <%= if @data.ok? do %>
          <%!-- Not over a document that was not found: it has no current one.
               Nor over the one before, still shown while this one is read. --%>
          <p :for={note <- (@data.result[:fields] && assigns[:shown_key] == @data_key && left_out(@pane)) || []} class="dk-note" data-desk-left-out>{note}</p>
          <p :if={@data.result[:note]} class="dk-note">{@data.result.note}</p>
          <%!-- The TanStack Studio's names (ruling R1): a document list is a
               `role="list"` named after its pane, each row a `listitem` that
               knows its place; the link inside stays the thing with focus. --%>
          <div
            :if={(@data.result[:entries] || []) != []}
            id={@pane.kind == :list && ListSearch.rows_id(@id)}
            class="dk-rows"
            role={@pane.kind == :list && "list"}
            aria-label={@pane.kind == :list && title(assigns)}
            phx-viewport-bottom={@pane.kind == :list && "more"}
            phx-target={@pane.kind == :list && @myself}
            data-row-window={@rw && @rw.n}
            data-rw-first={@rw && @rw.first}
            data-rw-stop={@rw && @rw.stop}
          >
            <%!-- A long list's rows not drawn (`RowWindow`): the spacers keep
                 the scroll height, and the one after stays the last child, so
                 LiveView's scroll hook still asks for more at the list's end. --%>
            <div
              :if={RowWindow.before?(@rw)}
              data-rw-before
              role="none"
              style={elem(RowWindow.spacers(@rw), 0)}
            >
            </div>
            <%!-- Keyed by row (`ListRow`): a window's move or a live insert
                 sends the rows new to it, not every row again. --%>
            <ListRow.row
              :for={{entry, pos, row, key} <- rows(assigns)}
              :key={key}
              entry={entry}
              pos={pos}
              row={row}
              target={@myself}
            />
            <div :if={@rw} data-rw-after role="none" style={elem(RowWindow.spacers(@rw), 1)}></div>
          </div>
          <.read_error :if={@more == :failed} event="more" target={@myself} />
          <%!-- Room below the last row while there are more. LiveView's scroll
               hook asks for more once the last row is wholly inside the pane,
               which it never is flush with the pane's bottom; and a pane
               scrolled to its very end hands a fast wheel to the page, so the
               rows read below would never be scrolled to. --%>
          <div
            :if={@pane.kind == :list && @data.result[:more?] == true && !capped?(assigns)}
            class="dk-list-more"
            aria-hidden="true"
            style="height: 480px"
          >
          </div>
          <%!-- As the TanStack Studio's list (and Sanity's): it holds 2,000;
               its search reaches the rest. --%>
          <p :if={capped?(assigns)} class="dk-note dk-list-max" role="status">
            <%= if @data.result[:searched] do %>
              {gettext("Showing %{count} matches. Narrow your search to find the rest.", count: Rows.max_rows())}
            <% else %>
              {gettext("Displaying a maximum of %{count} documents", count: Rows.max_rows())}
            <% end %>
          </p>
          <%!-- The document as the TanStack Studio's form draws it, read-only:
               the type (none for a singleton), the title, then each field's
               label over its value in a ringed box. A list of terms, so a
               value is still found by its label. --%>
          <div :if={@data.result[:fields]} class="dk-ro" data-desk-read-only>
            <div :if={@data.result[:kind] && !is_binary(@pane[:node])} class="dk-kind">
              {@data.result.kind}
            </div>
            <div class="dk-big-title">{@data.result.title}</div>
            <dl class="dk-fields">
              <div :for={field <- @data.result.fields}>
                <dt>{field.title}</dt>
                <%!-- A date-time is a marker (`FieldText`): `PreviewDay` prints it
                      as its day in the workspace's time zone. --%>
                <dd :if={!field[:refs]}><PreviewDay.text text={field.value} /></dd>
                <%!-- An empty reference field is an empty box; each reference is
                      TanStack's card (`.ref-box`, as the edit pane's): the type's
                      tile, the title, the type under it. --%>
                <dd :if={field[:refs]} class="dk-refs">
                  <span :if={field.refs == []} class="dk-ref-none"></span>
                  <%= for ref <- field.refs do %>
                    <span :if={!ref.type} class="dk-ref-missing">{ref.title}</span>
                    <.link
                      :if={ref.type}
                      patch={
                        @panes
                        |> Panes.open_after(@index, ref_pane(ref, field.path), @base)
                        |> Panes.in_perspective(@panes)
                      }
                      class="dk-ref ref-box ref-row"
                      aria-current={selected?(@panes, @index, ref_pane(ref, field.path)) && "true"}
                      data-desk-ref
                    >
                      <span class="preview">
                        <span class="dk-media" aria-hidden="true">
                          <BarkparkWeb.Icons.desk_icon name={ref[:icon] || "document"} size={21} />
                        </span>
                        <span class="text">
                          <span class="t">{ref.title}</span>
                          <span :if={ref[:type_title]} class="s">{ref.type_title}</span>
                        </span>
                      </span>
                    </.link>
                  <% end %>
                </dd>
              </div>
            </dl>
          </div>
        <% end %>
      </div>
      <%!-- The form each document row opens in, for the frame `bp-desk.js`
            draws at the click, before the server answers. --%>
      <DocFrame.template :for={type <- row_types(@data, @frames)} type={type} shape={@frames[type]} />
      <BulkBar.bar
        :if={@bulk && @bulk.ids != []}
        pane={@id}
        count={length(@bulk.ids)}
        running={@bulk.running}
        at={@bulk_at}
        confirm={@bulk_confirm}
        base={@base}
      />
      <%!-- The edit pane's footer words (`DocFooter`), with no Publish: this
            document is read here, not edited. --%>
      <div
        :if={@pane.kind == :doc && @data.ok? && is_map(@data.result[:edited])}
        class="dk-edit-footer dk-ro-footer"
        data-desk-ro-footer
      >
        <span class="dk-footer-status" data-desk-footer-status>
          {DocFooter.status(%{editor_doc: @data.result.edited, editor_is_draft: @data.result.draft?})}
        </span>
      </div>
    </section>
    """
  end

  defp read_error(assigns) do
    ~H"""
    <div class="dk-note" role="alert">
      <p>{gettext("This pane could not be read.")}</p>
      <button type="button" class="btn" phx-click={@event} phx-target={@target}>
        {gettext("Retry")}
      </button>
    </div>
    """
  end

  # The title before the read lands: what the URL and the tree already say.
  defp title(%{data: %AsyncResult{ok?: true, result: %{title: title}}}), do: title
  # A document pane read for a restricted viewer waits for its own redacted
  # read: a cached hint may hold a writer's or list's unredacted title.
  defp title(%{pane: %{kind: :doc} = pane, viewer: viewer, node: node})
       when not is_nil(viewer),
       do: provisional_title(pane, node)

  # What the page already knows (a title its list read): never the bare id.
  defp title(%{hint: hint}) when is_binary(hint) and hint != "", do: hint
  defp title(%{pane: pane, node: node}), do: provisional_title(pane, node)

  # The documents' titles this read names, by id, for the page (`DeskLive`).
  defp doc_titles(%{kind: :doc, id: id}, %{title: title}) when is_binary(title),
    do: %{id => title}

  # A list names each document as its pane's header will (`header`), not as
  # its row does: these name the pane that opens.
  defp doc_titles(%{kind: :list}, %{entries: entries}) when is_list(entries) do
    for %{next: %{kind: :doc, id: id}} = entry <- entries,
        title = entry[:header] || entry[:title],
        is_binary(title),
        into: %{},
        do: {id, title}
  end

  defp doc_titles(_pane, _data), do: %{}

  # Tell the page only titles it has not had from this pane: a refresh of a
  # long list that names the same documents sends nothing.
  defp tell_titles(socket, titles) when titles == %{}, do: socket
  defp tell_titles(%{assigns: %{told_titles: titles}} = socket, titles), do: socket

  defp tell_titles(socket, titles) do
    send(self(), {:desk_doc_titles, titles})
    assign(socket, :told_titles, titles)
  end

  @doc "A pane's title from the URL and the tree alone, before anything is read."
  @spec provisional_title(Panes.pane(), struct() | nil) :: String.t()
  def provisional_title(%{kind: :doc, id: id}, _node), do: id
  def provisional_title(pane, %{} = node), do: node.pane_title || node.title || fallback(pane)
  def provisional_title(pane, nil), do: fallback(pane)

  # What a link from the TanStack Studio or Sanity asks for that this desk does
  # not draw. Said in the pane, so the current document is not taken for an
  # old revision. From the URL, not the read: panes that differ only in these
  # share one read.
  @doc false
  def left_out(%{kind: :doc} = pane) do
    Enum.filter(
      [
        pane[:rev] &&
          gettext("This is the current document. Revision “%{rev}” is not shown here.",
            rev: pane.rev
          ),
        # `inspect=on` is the Inspect dialog, which the desk draws.
        (pane[:view] || pane[:inspect] not in [nil, "on"]) &&
          gettext("Other views and inspectors are not shown here.")
      ],
      & &1
    )
  end

  def left_out(_pane), do: []

  defp fallback(%{kind: :types}), do: gettext("Content")
  defp fallback(%{kind: :menu, node: id}), do: id
  defp fallback(%{kind: :list, type: type}), do: type

  # A reference opens its target beside this document, as the TanStack Studio
  # writes it: `author-ada,type=author,parentRefPath=author`.
  defp ref_pane(ref, path), do: %{kind: :doc, id: ref.id, type: ref.type, parent_ref_path: path}

  defp selected?(panes, index, next), do: same?(Enum.at(panes, index + 1), next)

  # A row opens its pane in the page's perspective (`Panes.with_perspective/2`).
  defp row_href(panes, index, next, base),
    do: panes |> Panes.open_after(index, next, base) |> Panes.in_perspective(panes)

  # Whether the list's "Create new" is offered: its read is in and allows it.
  defp creatable?(%{data: data}), do: data.ok? and data.result[:creatable] == true

  # A row with a tick (`Bulk`): a document's row in a plain document list.
  defp tick?(%{pane: pane, node: node}, entry),
    do: match?(%{next: %{kind: :doc}}, entry) and Bulk.selectable?(pane, node)

  # The open document's row names the title this tab holds unsaved, as its
  # header does (`PageTitle.held/2`, task-82becc4945d1ad1e); every other
  # row, and every other tab, the stored one.
  defp row_title(%{next: %{kind: :doc, id: id, type: type}} = entry, {held_id, type, title})
       when is_binary(id) do
    if Content.published_id(id) == held_id, do: title, else: entry.title
  end

  defp row_title(entry, _held), do: entry.title

  # The types this list's document rows open in a frame.
  defp row_types(%{ok?: true, result: %{entries: entries}}, frames) when is_list(entries),
    do: Enum.uniq(for %{next: next} <- entries, framed?(next, frames), do: next.type)

  defp row_types(_data, _frames), do: []

  # A document pane that loads in its type's form (`DocFrame`). Not a desk
  # node's document (a singleton): its editor has no views and no type line.
  defp framed?(%{kind: :doc, type: type} = pane, frames) when is_binary(type),
    do: not is_binary(pane[:node]) and frames[type] != nil

  defp framed?(_pane, _frames), do: false

  # Where the document `id` (published) sits among the rows drawn, 0-based,
  # dividers not counted (the script counts `a[data-desk-row]`).
  defp row_at(%{assigns: %{data: %{ok?: true, result: %{entries: entries}}}}, id)
       when is_list(entries) do
    entries
    |> Enum.reject(&match?(:divider, &1))
    |> Enum.reject(&match?({:divider, _}, &1))
    |> Enum.find_index(fn
      %{next: %{kind: :doc, id: row}} when is_binary(row) -> Content.published_id(row) == id
      _ -> false
    end)
  end

  defp row_at(_socket, _id), do: nil

  # Each row with its place among the rows (a divider has none).
  # Each placed entry with what its row draws from the pane's assigns: its
  # title (the held one for the open document), whether it is lit and
  # whether it has a tick. Worked out here, the row's markup reads only the
  # loop's own values, so LiveView's comprehension tracking sends a row again
  # only when one of them changed: a held title's keystroke re-sends the open
  # row alone, not every row of the list (task-dfd5b9df60547682).
  # A long list draws only its window's rows (`RowWindow`).
  # Each row also has its `:key`: the dataset its rows were read from
  # (`shown_key`), its id (the document's) and a hash of its entry, a divider
  # its place. Never two alike: a key LiveView sees twice raises. The dataset
  # and the hash are in it so a row whose document changed (a switch, a
  # publish, an unpublish that also re-sorts the list) is drawn as a new row,
  # not as a row moved and changed: LiveView 1.1's test client cannot merge
  # that (fixed in 1.2.12, `resolve_templates` skipped a moved row;
  # task-9222db2c96b7c828), though the browser's can. A held title's
  # keystroke is not in the entry, so it is still a small diff.
  defp rows(assigns) do
    placed = assigns.data.result.entries |> placed() |> Enum.with_index()

    placed =
      if rw = assigns[:rw], do: Enum.slice(placed, rw.first..(rw.stop - 1)//1), else: placed

    {rows, _seen} =
      Enum.map_reduce(placed, MapSet.new(), fn {{entry, pos}, i}, seen ->
        key = row_key(assigns, entry, pos, i)
        key = if MapSet.member?(seen, key), do: "#{key}@#{i}", else: key
        {{entry, pos, is_map(entry) && row(assigns, entry, pos), key}, MapSet.put(seen, key)}
      end)

    rows
  end

  defp row_key(assigns, entry, pos, _i) when is_map(entry),
    do:
      shown_dataset(assigns) <>
        "/" <>
        ListSearch.item_id(assigns.id, entry, pos - 1) <>
        "#" <> Integer.to_string(:erlang.phash2(entry))

  defp row_key(_assigns, _divider, _pos, i), do: "divider-#{i}"

  defp shown_dataset(%{shown_key: {_pane, _type, dataset, _filter}}) when is_binary(dataset),
    do: dataset

  defp shown_dataset(_assigns), do: ""

  defp row(%{pane: pane, bulk: bulk, rw: rw} = assigns, entry, pos) do
    list? = pane.kind == :list
    next = entry.next
    tick = tick?(assigns, entry)

    %{
      id: list? && ListSearch.item_id(assigns.id, entry, pos - 1),
      list?: list?,
      setsize: rw && rw.n,
      title: row_title(entry, assigns.held),
      lit: ListSearch.lit?(assigns, pos - 1),
      tick: tick,
      picked: tick && Bulk.picked?(bulk, next.id),
      active: Bulk.active?(bulk),
      patch: next && row_href(assigns.panes, assigns.index, next, assigns.base),
      selected: next && selected?(assigns.panes, assigns.index, next),
      framed_type: next && framed?(next, assigns.frames) && next.type,
      chevron: next && (next.kind != :doc or pane.kind == :types)
    }
  end

  defp placed(entries) do
    {placed, _} =
      Enum.map_reduce(entries, 1, fn
        :divider, pos -> {{:divider, nil}, pos}
        {:divider, _title} = divider, pos -> {{divider, nil}, pos}
        entry, pos -> {{entry, pos}, pos + 1}
      end)

    placed
  end

  defp same?(%{kind: :doc, id: id}, %{kind: :doc, id: id}), do: true

  defp same?(%{kind: kind, node: node} = open, %{kind: kind, node: node} = next)
       when kind != :doc,
       do: open[:tree_parent] == next[:tree_parent]

  defp same?(_open, _next), do: false

  # ── reading ────────────────────────────────────────────────────────────────

  defp load(%{assigns: %{pane: %{kind: kind}} = assigns} = socket) when kind in [:types, :menu] do
    data =
      case assigns.node do
        nil -> %{title: title(assigns), note: gettext("This list is not on the desk.")}
        node -> %{title: title(assigns), entries: node_entries(node, link_opts(assigns))}
      end

    assign(socket, :data, AsyncResult.ok(data))
  end

  # An earlier pane reads the same thing: ask it, so the two cost one read.
  defp load(%{assigns: %{follows: leader}} = socket) when is_binary(leader) do
    send_update(__MODULE__,
      id: leader,
      share_with: {socket.assigns.id, read_viewer(socket.assigns)}
    )

    socket
    |> assign(:in_flight, true)
    |> assign(:data, AsyncResult.loading(socket.assigns[:data] || AsyncResult.loading()))
  end

  defp load(socket), do: read_async(socket)

  # The read, with the key and viewer the pane had when it was started.
  defp keyed(%{assigns: %{data_key: key} = assigns}, read) do
    viewer = read_viewer(assigns)
    fn -> {key, viewer, read.()} end
  end

  defp read_async(socket) do
    %{pane: pane, node: node, dataset: dataset, scope: scope} = socket.assigns
    %{panes: panes, index: index, sort: sort} = socket.assigns
    scope = with_viewer(scope, read_viewer(socket.assigns))
    q = if pane.kind == :list, do: ListSearch.term(socket.assigns.q)
    key = limit_key(q)
    limit = if q && q != socket.assigns.reading, do: Rows.page(), else: socket.assigns[key]

    pane = with_query(pane, panes, index, limit, sort)
    pane = if q, do: Map.put(pane, :search, q), else: pane

    # Replacing the async result lets any previous reader release its connection.
    socket
    |> assign(:more, :idle)
    |> assign(:reading, q)
    |> assign(key, limit)
    |> assign(:in_flight, true)
    |> assign(:data, AsyncResult.loading(socket.assigns[:data] || AsyncResult.loading()))
    |> start_async(
      :load,
      keyed(socket, in_locale(fn -> read_pane(pane, node, dataset, scope) end))
    )
  end

  @doc """
  `read` as a task body that renders in this process's Gettext locale. A
  task has none of its own, so a read's notes came out English in an nb-NO
  workspace. Call it in the LiveView's process, where the locale is put.
  """
  @spec in_locale((-> result)) :: (-> result) when result: term()
  def in_locale(read) do
    locale = Gettext.get_locale(BarkparkWeb.Gettext)

    fn ->
      Gettext.put_locale(BarkparkWeb.Gettext, locale)
      read.()
    end
  end

  @doc """
  A list pane together with what it is asked for (`Rows.query/4`); any other
  pane as it is. The read needs the query; the URL grammar never sees it.
  """
  @spec with_query(Panes.pane(), [Panes.pane()], non_neg_integer(), pos_integer(), term()) ::
          map()
  def with_query(pane, panes, index, limit \\ Rows.page(), sort \\ nil)

  def with_query(%{kind: :list} = pane, panes, index, limit, sort),
    do: Map.put(pane, :query, Rows.query(panes, index, limit, sort))

  def with_query(pane, _panes, _index, _limit, _sort), do: pane

  # Test seam: `config :barkpark, #{inspect(__MODULE__)}, reader: fun` swaps the
  # read, so a test can hold it or fail it. Unset everywhere else.
  defp reader, do: Application.get_env(:barkpark, __MODULE__, [])[:reader] || (&read/5)

  # The TanStack Studio draws no line between plain type rows, only the
  # dividers a structure declares (Sanity's S.divider()). `Barkpark.Structure`
  # joins its host groups and plugin tiers with positional dividers it makes
  # up itself (`div-<n>`); the desk leaves those out and keeps every declared
  # one, titled or not. One made-up divider stays: the one that closes a
  # titled section (Sanity's Settings: its title, its singletons, then a
  # plain line before the next row).
  #
  # A plugin link's row is a plain link to the plugin's page, as the old
  # Studio's (`PaneBuilder.list_items/2`): its flat href made canonical for
  # the scope (`Paths.plugin_link_href/2`), and left out for a viewer the
  # page's `:ops` gate would bounce (`LiveAuth.ops_gated_path?/1`).
  @doc false
  def node_entries(node, opts \\ []) do
    prefix = Keyword.get(opts, :scope_prefix, "")
    ops? = Keyword.get(opts, :ops?, true)

    node
    |> Map.update!(:items, fn items -> Enum.reject(items || [], &bounced_link?(&1, ops?)) end)
    |> Tree.rows()
    |> Enum.map_reduce(false, fn
      %{type: :divider, title: title}, _in_titled when is_binary(title) ->
        {{:divider, title}, true}

      %{type: :divider} = item, in_titled ->
        {if(in_titled or not synthesized_divider?(item), do: :divider), false}

      %{type: :plugin_link} = item, in_titled ->
        href = Paths.plugin_link_href(prefix, item.filter)
        {%{title: item.title || item.id, next: nil, href: href}, in_titled}

      item, in_titled ->
        {%{title: item.title || item.id, next: Tree.opens(item)}, in_titled}
    end)
    |> elem(0)
    |> Enum.reject(&is_nil/1)
  end

  defp bounced_link?(%{type: :plugin_link, filter: href}, false),
    do: LiveAuth.ops_gated_path?(href)

  defp bounced_link?(_item, _ops?), do: false

  defp link_opts(assigns),
    do: [scope_prefix: assigns[:scope_prefix] || "", ops?: assigns[:ops?] != false]

  defp synthesized_divider?(%{type: :divider, title: nil, id: "div-" <> n}),
    do: n != "" and String.match?(n, ~r/^\d+$/)

  defp synthesized_divider?(_), do: false

  @doc "`scope` with the viewer a read redacts for (`read/5`), when there is one."
  def with_viewer(scope, nil), do: scope

  def with_viewer(scope, viewer),
    do: scope |> Keyword.put(:viewer, viewer) |> Keyword.put(:caller_context, viewer)

  @doc """
  The reader. `scope` may carry `viewer:` (`ViewerClamp.viewer/1`, asked by
  whoever starts the read): a document pane's fields, and the document a
  hover hands to the editor, are then redacted for that viewer
  (task-27aec1c173c4e45d). It is taken off before the scope is used.
  """
  def read(pane, node, dataset, scope, provisional) do
    {viewer, scope} = Keyword.pop(scope, :viewer)
    read(pane, node, dataset, scope, provisional, viewer)
  end

  defp read(
         %{kind: :list, type: type, search: q} = pane,
         node,
         dataset,
         scope,
         provisional,
         viewer
       )
       when is_binary(q),
       do:
         ListSearch.read(
           type,
           q,
           node,
           dataset,
           scope,
           provisional,
           pane[:perspective] || :drafts,
           viewer,
           pane[:query] || %{}
         )

  defp read(%{kind: :list, type: type} = pane, node, dataset, scope, provisional, viewer) do
    query = pane[:query] && Map.put(pane.query, :viewer, viewer)
    rows = query && Rows.read(type, query, dataset, scope, node)

    case rows || ViewerClamp.list_schema(type, dataset, scope, viewer) do
      %{entries: entries} ->
        note =
          cond do
            is_binary(rows.refused) -> rows.refused
            rows.refused -> gettext("This list's filter could not be read.")
            entries == [] -> gettext("No documents here yet.")
            true -> nil
          end

        rows |> Map.put(:note, note) |> Map.put(:title, rows.title || provisional)

      {:ok, schema} ->
        title = if node, do: provisional, else: schema.title || type

        list(schema, node, dataset, scope, viewer)
        |> Map.put(:title, title)
        |> Map.put(:creatable, PaneBuilder.author_creatable?(schema))
        |> Map.put(:type_title, schema.title)

      _ ->
        note = gettext("There is no document type named “%{type}” here.", type: type)
        %{title: provisional, note: note}
    end
  end

  defp read(%{kind: :doc, id: id, type: type} = pane, _node, dataset, scope, provisional, viewer) do
    # A followed document with no `type=` in the URL: its type is looked up.
    type = (pane[:untyped] && Refs.type_of(id, dataset, scope)) || type

    with {:ok, schema} <- Content.resolve_schema(type, dataset, scope),
         {%{} = raw, draft?, published?} <- Content.fetch_doc_with_draft(type, id, dataset, scope) do
      doc = ViewerClamp.for_viewer(raw, schema, viewer)
      fetched = {doc, draft?, published?}
      # The state is the header's pills, as the edit pane's, not a row.
      %{
        # Named as its editor names it (`DocTitle.header/2`), so a document
        # pane's header says the same words read-only and edited.
        title: DocTitle.header(doc, schema),
        kind: schema.title || schema.name,
        draft?: draft?,
        published?: published?,
        # What the footer says: "Edited 5m ago" or "Last published 2h ago".
        edited: %{updated_at: doc.updated_at, status: Map.get(doc, :status)},
        fields: fields(doc, schema, dataset, scope, viewer),
        # The editor reads the same (`PaneBuilder`): a hover hands it on.
        editor_doc: {{type, id}, fetched}
      }
    else
      _ ->
        note = gettext("No document “%{id}” of type “%{type}” was found.", id: id, type: type)
        %{title: provisional, note: note}
    end
  end

  defp list(schema, node, dataset, scope, viewer) do
    opts =
      [
        perspective: :drafts,
        limit: @page,
        filter_map: Structure.parse_filter(node && node.filter),
        content_keys: [TitleDerivation.preview_title_field(schema) || "title"]
      ] ++ scope

    {docs, more?} = Content.list_documents_page(schema.name, dataset, opts)

    entries =
      for raw <- docs do
        doc = ViewerClamp.for_viewer(raw, schema, viewer)
        next = %{kind: :doc, id: Content.published_id(doc.doc_id), type: schema.name}
        %{title: doc_title(doc, schema), header: DocTitle.header(doc, schema), next: next}
      end

    note =
      cond do
        entries == [] -> gettext("No documents here yet.")
        more? -> gettext("Showing the first %{count}.", count: @page)
        true -> nil
      end

    %{entries: entries, note: note}
  rescue
    # A desk filter the query layer refuses is this pane's to state.
    e in Barkpark.Content.InvalidFilterError -> %{entries: [], note: Exception.message(e)}
  end

  # ── a document, read-only ──────────────────────────────────────────────────

  defp doc_title(doc, schema) do
    presence(doc.title) || TitleDerivation.preview_title(doc, schema) ||
      Content.published_id(doc.doc_id)
  end

  defp fields(doc, schema, dataset, scope, viewer) do
    refs = Refs.resolve(doc, schema, dataset, with_viewer(scope, viewer))

    for %{"name" => name} = field <- schema.fields || [] do
      title = field["title"] || name

      case refs do
        %{^name => targets} ->
          %{title: title, refs: targets, path: name}

        _ ->
          value = if name == "title", do: doc.title, else: (doc.content || %{})[name]
          %{title: title, value: FieldText.value(value, field)}
      end
    end
  end

  defp presence(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp presence(_value), do: nil
end
