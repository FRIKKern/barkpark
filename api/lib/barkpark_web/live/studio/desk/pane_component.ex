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
  alias BarkparkWeb.PreviewDay
  alias BarkparkWeb.Studio.Desk.Bulk
  alias BarkparkWeb.Studio.Desk.BulkBar
  alias BarkparkWeb.Studio.Desk.DocFooter
  alias BarkparkWeb.Studio.Desk.DocFrame
  alias BarkparkWeb.Studio.Desk.DocStatus
  alias BarkparkWeb.Studio.Desk.FieldText
  alias BarkparkWeb.Studio.Desk.FocusMode
  alias BarkparkWeb.Studio.Desk.ListMenu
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
  alias Phoenix.LiveView.AsyncResult

  @page 100

  # The page says this pane's data changed under it (someone saved): read
  # again, keeping what is on screen until the new read lands. A read still
  # out is let land (a storm of saves would otherwise restart it for ever,
  # and the pane would never fill); one more read follows it.
  @impl true
  def update(%{refresh: _}, socket) do
    if socket.assigns[:in_flight],
      do: {:ok, assign(socket, :again, true)},
      else: {:ok, load(socket)}
  end

  # A pane with this pane's key (a split sibling) asks for its read rather
  # than reading too: answered now, or when the read under way lands.
  def update(%{share_with: id}, socket) do
    socket = assign(socket, :sharers, Enum.uniq([id | socket.assigns.sharers]))
    {:ok, if(socket.assigns.data.loading, do: socket, else: share(socket))}
  end

  def update(%{shared: {key, data}}, socket) do
    cond do
      key != socket.assigns.data_key -> {:ok, socket}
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
    socket =
      socket
      |> assign(
        Map.take(
          assigns,
          ~w(id pane index panes base scope_prefix ops? dataset scope node follows orderings sorts default hint focus bulk bulk_confirm choices held frames)a
        )
      )
      |> assign_new(:bulk, fn -> nil end)
      |> assign_new(:bulk_confirm, fn -> nil end)
      |> assign_new(:bulk_at, fn -> 1 end)
      |> assign_new(:sharers, fn -> [] end)
      |> assign_new(:hint, fn -> nil end)
      |> assign_new(:held, fn -> nil end)
      |> assign_new(:frames, fn -> %{} end)
      |> assign_new(:focus, fn -> nil end)
      |> assign_new(:orderings, fn -> [] end)
      |> assign_new(:choices, fn -> [] end)
      |> assign_new(:sorts, fn -> [] end)
      |> assign_new(:default, fn -> "updated" end)
      |> assign_new(:limit, fn -> Rows.page() end)
      # The sort this editor keeps for the type (`ListMenu`), at first.
      |> assign_new(:sort, fn -> assigns[:list_sort] end)
      |> assign_new(:in_flight, fn -> false end)
      |> assign_new(:again, fn -> false end)
      |> assign_new(:more_out, fn -> false end)
      |> ListSearch.init()
      |> RowWindow.init()

    key = data_key(assigns.pane, assigns.dataset, assigns.node)
    same? = socket.assigns[:data_key] == key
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
        socket = socket |> assign(:data_key, key) |> cancel_async(:load) |> adopt(warm)
        {:ok, assign(socket, in_flight: false, again: false)}

      # Loading with no read out and no editor coming: the pane was drawn on
      # hold for the editor and is a read-only parent now. Nothing else
      # would ever fill it.
      waiting? && !socket.assigns.in_flight && !assigns[:hold] ->
        {:ok, load(socket)}

      same? ->
        {:ok, socket}

      # The page is about to put the Studio's editor here: draw the frame and
      # leave the read to it.
      assigns[:hold] ->
        # A read for the key before is not this pane's: `in_flight` goes with
        # it, or the pane would wait for it once the hold lifts.
        socket = socket |> cancel_async(:load) |> assign(:in_flight, false)
        {:ok, socket |> assign(:data_key, key) |> assign(:data, AsyncResult.loading())}

      true ->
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
  def handle_event("retry", _params, socket), do: {:noreply, read_async(socket)}

  # A list's own controls. They are this pane's state, not the URL's.
  #
  # The list scrolled to its last row (`phx-viewport-bottom`): the rest, read
  # after the rows it holds and added below them, up to `Rows.max_rows/0`.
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
      {:noreply, socket |> assign(:sort, sort) |> load()}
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
  # A read is for the key it was started with. One that lands after the
  # pane's key has moved on (the pane was put on hold for the editor, or took
  # a hover's read, and the old read was already on its way) is not this
  # pane's data: it is dropped, and whoever fills the pane now still does.
  def handle_async(:load, {:ok, {key, data}}, %{assigns: %{data_key: key}} = socket),
    do: {:noreply, socket |> adopt(data) |> ListSearch.landed() |> landed()}

  def handle_async(:load, {:ok, {_key, _data}}, socket), do: {:noreply, socket}

  # Cancelled because the pane took a hover's read instead: not a failure.
  def handle_async(:load, {:exit, {:shutdown, :cancel}}, socket),
    do: {:noreply, assign(socket, :in_flight, false)}

  # The page reads a failed pane again by itself (`LiveRefresh`, J50).
  def handle_async(:load, {:exit, reason}, socket) do
    send(self(), {:desk_pane_failed, socket.assigns.id})
    data = AsyncResult.failed(socket.assigns.data, reason)
    {:noreply, socket |> assign(:data, data) |> share() |> landed()}
  end

  # The next page is back. A whole read started since then answers for it.
  def handle_async(:more, {:ok, %{entries: [_ | _] = rows, more?: more?}}, socket) do
    %{data: %AsyncResult{result: held}, limit: limit, in_flight: in_flight} = socket.assigns
    socket = assign(socket, :more_out, false)

    if in_flight do
      {:noreply, socket}
    else
      data = AsyncResult.ok(%{held | entries: held.entries ++ rows, more?: more?})

      {:noreply,
       socket
       |> assign(data: data, limit: limit + length(rows))
       |> RowWindow.grown(length(held.entries))}
    end
  end

  # Nothing more after all, a failed page, or one a whole read cancelled: the
  # rows on screen stay, and the next scroll to the bottom asks again.
  def handle_async(:more, _result, socket), do: {:noreply, assign(socket, :more_out, false)}

  defp more?(%{assigns: %{data: data} = assigns}) do
    data.ok? and !data.loading and !assigns.in_flight and !assigns.more_out and
      is_nil(assigns[:reading]) and data.result[:more?] == true and
      assigns.limit < Rows.max_rows()
  end

  # The list holds all it ever will and there are more.
  defp capped?(%{data: data, limit: limit}),
    do: data.result[:more?] == true and limit >= Rows.max_rows()

  # The rest up to the most in one read, as the TanStack Studio's list grows
  # (`setLimit(LIST_MAX)`): a page a read was a round trip per 100 rows, and a
  # fast scroll on guerrilla reached about 300 rows, never the end.
  defp read_more(socket) do
    %{pane: pane, node: node, dataset: dataset, scope: scope} = socket.assigns
    %{panes: panes, index: index, limit: held, sort: sort} = socket.assigns
    step = Rows.max_rows() - held
    pane = Map.put(pane, :query, Rows.query(panes, index, step, sort, held))

    socket
    |> assign(:more_out, true)
    |> start_async(:more, in_locale(fn -> read_pane(pane, node, dataset, scope) end))
  end

  # A read is back. A save that came while it was out is read now.
  defp landed(%{assigns: %{again: true}} = socket),
    do: socket |> assign(again: false) |> load()

  defp landed(socket), do: assign(socket, :in_flight, false)

  defp adopt(socket, data) do
    # The tab title follows the last pane; only the page can set it.
    send(self(), {:desk_pane_title, socket.assigns.id, data.title})
    socket = tell_titles(socket, doc_titles(socket.assigns.pane, data))
    data = Tree.tree_rows(data, socket.assigns.pane, socket.assigns.node)
    # Which key the result on screen was read for: while the pane reads for
    # another, the last result stays (`shown_key`).
    socket
    |> assign(:data, AsyncResult.ok(data))
    |> assign(:shown_key, socket.assigns.data_key)
    |> share()
  end

  # Hand this pane's read, landed or failed, to the panes that asked for it.
  # After a failure they stay on the list: the read that follows (Retry, or
  # the page's own) is theirs too.
  defp share(%{assigns: %{sharers: sharers, data_key: key, data: data}} = socket) do
    for id <- sharers, do: send_update(__MODULE__, id: id, shared: {key, data})
    if data.failed, do: socket, else: assign(socket, :sharers, [])
  end

  # The TanStack Studio's names for a pane: "types", or "doc:<id>".
  defp pane_name(%{kind: :types}), do: "types"
  defp pane_name(%{kind: :doc, id: id}), do: "doc:#{id}"
  defp pane_name(_pane), do: false

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :rw, RowWindow.drawn(assigns))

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
          :if={@pane.kind == :list}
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
          orderings={@orderings}
          named={(@data.ok? && @data.result[:sorts]) || []}
          selecting={if Bulk.selectable?(@pane, @node), do: Bulk.active?(@bulk)}
          myself={@myself}
        />
        <FocusMode.button :if={@focus} id={"#{@id}-focus"} index={@index} on={@focus.on} />
        <.link
          :if={@index > 0}
          patch={Panes.close_from(@panes, @index, @base)}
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
      <div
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
        <div :if={@data.failed} class="dk-note" role="alert">
          <p>{gettext("This pane could not be read.")}</p>
          <button type="button" class="btn" phx-click="retry" phx-target={@myself}>
            {gettext("Retry")}
          </button>
        </div>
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
            <%= for {entry, pos, row} <- rows(assigns) do %>
              <div :if={entry == :divider} class="pane-divider"></div>
              <%!-- A titled divider, as the TanStack root's "Settings": no row,
                   so no Tab or arrow stop. --%>
              <div :if={match?({:divider, _}, entry)} class="desk-divider">{elem(entry, 1)}</div>
              <div
                :if={is_map(entry)}
                id={row.id}
                class={["dk-row", row.lit && "dk-lit", row.tick && "bulk-row"]}
                data-lit={row.lit}
                data-picked={row.tick && Bulk.picked?(@bulk, entry.next.id)}
                role={@pane.kind == :list && "listitem"}
                aria-posinset={@pane.kind == :list && pos}
                aria-setsize={@rw && @rw.n}
              >
                <div :if={is_nil(entry.next) and is_nil(entry[:href])} class="pane-item">
                  <span class="pane-item-label">{entry.title}</span>
                </div>
                <%!-- A plugin's page: the browser follows it, as the old
                     Studio's plugin row. No `data-desk-row`, so the desk's
                     script draws no pane for it. --%>
                <a :if={entry[:href]} href={entry.href} class="pane-item" data-desk-plugin-link>
                  <span class="pane-item-label">
                    <span class="dk-row-title">{row.title}</span>
                  </span>
                  <span class="pane-item-chevron" aria-hidden="true">
                    <BarkparkWeb.Studio.Desk.Glyph.glyph name="chevron-right" />
                  </span>
                </a>
                <BulkBar.tick
                  :if={row.tick}
                  id={entry.next.id}
                  title={entry.title}
                  checked={Bulk.picked?(@bulk, entry.next.id)}
                  active={Bulk.active?(@bulk)}
                  target={@myself}
                  dom_id={row.id && row.id <> "-tick"}
                />
                <%!-- The link and the tick have ids of their row's: without
                     one, LiveView keys a node by its place in the loop, and a
                     window's move hands row 400's link to row 440. --%>
                <.link
                  :if={entry.next}
                  id={row.id && row.id <> "-open"}
                  patch={row_href(@panes, @index, entry.next, @base)}
                  class={["pane-item", selected?(@panes, @index, entry.next) && "selected"]}
                  aria-current={selected?(@panes, @index, entry.next) && "true"}
                  data-selected={selected?(@panes, @index, entry.next)}
                  data-desk-row
                  data-desk-title={entry[:header]}
              data-desk-opens={entry.next.kind}
              data-desk-type={framed?(entry.next, @frames) && entry.next.type}
              data-testid={@pane.kind == :list && entry.next.kind == :doc && "pane-item"}
            >
              <%!-- The title is an element of its own, as the TanStack row's
                   `.t`: a spec finds a row by its title alone. --%>
              <%!-- A document row's tile and status marks, as the TanStack
                   preview's media and its ring (draft) and dot (published). --%>
              <span :if={entry[:icon]} class="dk-media" aria-hidden="true">
                <img :if={entry[:media]} src={entry.media} alt="" loading="lazy" />
                <BarkparkWeb.Icons.desk_icon :if={!entry[:media]} name={entry.icon} size={21} />
              </span>
              <span class="pane-item-label">
                <span class="dk-row-title">{row.title}</span>
                <%!-- A date-time in it is a marker: `PreviewDay` prints the day
                     in the workspace's zone and format (06.09.2026). --%>
                <span :if={entry[:sub]} class="dk-row-sub"><PreviewDay.text text={entry.sub} /></span>
              </span>
              <%!-- The marks are named, not worded: the row's text is its
                   title (and subtitle) alone, as the TanStack row's, which a
                   spec reads to tell one row from the next. --%>
              <span :if={entry[:draft] || entry[:published]} class="dk-status">
                <span
                  :if={entry[:draft]}
                  class="dk-ring dk-draft"
                  role="img"
                  aria-label={gettext("Draft")}
                  title={gettext("Draft")}
                ></span>
                <span
                  :if={entry[:published]}
                  class="dk-dot"
                  role="img"
                  aria-label={gettext("Published")}
                  title={gettext("Published")}
                ></span>
              </span>
              <%!-- A singleton on the root opens its document as a pane, so it
                   has the chevron too, as the TanStack root's. --%>
              <span
                :if={entry.next.kind != :doc or @pane.kind == :types}
                class="pane-item-chevron"
                aria-hidden="true"
              >
                <BarkparkWeb.Studio.Desk.Glyph.glyph name="chevron-right" />
              </span>
                </.link>
              </div>
            <% end %>
            <div :if={@rw} data-rw-after role="none" style={elem(RowWindow.spacers(@rw), 1)}></div>
          </div>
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
            {gettext("Displaying a maximum of %{count} documents", count: Rows.max_rows())}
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
                      patch={Panes.open_after(@panes, @index, ref_pane(ref, field.path), @base)}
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

  # The title before the read lands: what the URL and the tree already say.
  defp title(%{data: %AsyncResult{ok?: true, result: %{title: title}}}), do: title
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
  defp row_href(panes, index, next, base) do
    perspective = if match?(%{perspective: :published}, Enum.at(panes, index)), do: :published
    panes |> Panes.open_after(index, next, base) |> Panes.keep_perspective(perspective)
  end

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
  defp rows(assigns) do
    placed = placed(assigns.data.result.entries)

    placed =
      if rw = assigns[:rw], do: Enum.slice(placed, rw.first..(rw.stop - 1)//1), else: placed

    for {entry, pos} <- placed do
      row =
        is_map(entry) &&
          %{
            id: assigns.pane.kind == :list && ListSearch.item_id(assigns.id, entry, pos - 1),
            title: row_title(entry, assigns.held),
            lit: ListSearch.lit?(assigns, pos - 1),
            tick: tick?(assigns, entry)
          }

      {entry, pos, row}
    end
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
    send_update(__MODULE__, id: leader, share_with: socket.assigns.id)

    socket
    |> assign(:in_flight, true)
    |> assign(:data, AsyncResult.loading(socket.assigns[:data] || AsyncResult.loading()))
  end

  defp load(socket), do: read_async(socket)

  # The read, with the key the pane had when it was started.
  defp keyed(%{assigns: %{data_key: key}}, read), do: fn -> {key, read.()} end

  defp read_async(socket) do
    %{pane: pane, node: node, dataset: dataset, scope: scope} = socket.assigns
    %{panes: panes, index: index, limit: limit, sort: sort} = socket.assigns
    pane = with_query(pane, panes, index, limit, sort)
    # A list being searched reads the search instead of its rows.
    q = pane.kind == :list && ListSearch.term(socket.assigns.q)
    pane = if q, do: Map.put(pane, :search, q), else: pane

    # A list asked for another order keeps its rows on screen; a page on its
    # way below them is read with them.
    socket
    |> cancel_async(:more)
    |> assign(:more_out, false)
    |> assign(:reading, q || nil)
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

  @doc false
  def read(%{kind: :list, type: type, search: q}, node, dataset, scope, provisional)
      when is_binary(q),
      do: ListSearch.read(type, q, node, dataset, scope, provisional)

  def read(%{kind: :list, type: type} = pane, node, dataset, scope, provisional) do
    rows = pane[:query] && Rows.read(type, pane.query, dataset, scope, node)

    case rows || Content.resolve_schema(type, dataset, scope) do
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

        list(schema, node, dataset, scope)
        |> Map.put(:title, title)
        |> Map.put(:creatable, PaneBuilder.author_creatable?(schema))
        |> Map.put(:type_title, schema.title)

      _ ->
        note = gettext("There is no document type named “%{type}” here.", type: type)
        %{title: provisional, note: note}
    end
  end

  def read(%{kind: :doc, id: id, type: type} = pane, _node, dataset, scope, provisional) do
    # A followed document with no `type=` in the URL: its type is looked up.
    type = (pane[:untyped] && Refs.type_of(id, dataset, scope)) || type

    with {:ok, schema} <- Content.resolve_schema(type, dataset, scope),
         {%{} = doc, draft?, published?} = fetched <-
           Content.fetch_doc_with_draft(type, id, dataset, scope) do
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
        fields: fields(doc, schema, dataset, scope),
        # The editor reads the same (`PaneBuilder`): a hover hands it on.
        editor_doc: {{type, id}, fetched}
      }
    else
      _ ->
        note = gettext("No document “%{id}” of type “%{type}” was found.", id: id, type: type)
        %{title: provisional, note: note}
    end
  end

  defp list(schema, node, dataset, scope) do
    opts =
      [
        perspective: :drafts,
        limit: @page,
        filter_map: Structure.parse_filter(node && node.filter),
        content_keys: [TitleDerivation.preview_title_field(schema) || "title"]
      ] ++ scope

    {docs, more?} = Content.list_documents_page(schema.name, dataset, opts)

    entries =
      for doc <- docs do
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

  defp fields(doc, schema, dataset, scope) do
    refs = Refs.resolve(doc, schema, dataset, scope)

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
