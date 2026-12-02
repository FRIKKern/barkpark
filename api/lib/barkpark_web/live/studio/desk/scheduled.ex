defmodule BarkparkWeb.Studio.Desk.Scheduled do
  @moduledoc """
  The desk's Scheduled view (`…/studio/_desk/_tools/scheduled`): the
  dataset's pending and paused scheduled publishes, soonest first, each with
  its document's title and type, its time in the workspace's time zone (UTC
  when none is set) and who scheduled it. A row opens its document.

  Reads `ScheduledPublishes.list_page/3` one page at a time, 100 rows at
  most, with Load more. As `GET /v1/data/schedules/:dataset` does, a signed-in
  person sees a row only when they can read its draft.

  Pause, Resume and Cancel are drawn for a seat that may write
  (`Caps.write_capable_now?/1`, the Studio's write tier), and only act on a
  row this list read for its dataset. The button sends the action to the
  page (`DeskLive`), which asks the write tier again, fresh, and then runs
  the schedule API's own functions in the page's scope: a component's event
  never passes the page's event gate. Resume keeps the schedule's own time.

  Any change in the dataset (a publish that ran, a schedule made elsewhere)
  reads the first page again a moment later (`changed/1`).
  """
  use Phoenix.LiveComponent
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, ScheduledPublishes}
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.Search

  @id "dk-scheduled"
  @page 100
  @open ~w(scheduled paused)
  @tzdb Tz.TimeZoneDatabase

  @doc "The page's assigns while the view is open."
  def open(socket) do
    assign(socket,
      desk_tool: :scheduled,
      page_title: gettext("Scheduled"),
      desk_scheduled_write?: Caps.write_capable_now?(socket.assigns)
    )
  end

  @doc "A document changed in the dataset: read again a moment later, once for a burst."
  def changed(%{assigns: %{desk_tool: :scheduled}} = socket) do
    if socket.assigns[:desk_scheduled_timer] do
      socket
    else
      timer = Process.send_after(self(), :desk_scheduled_refresh, 120)
      assign(socket, :desk_scheduled_timer, timer)
    end
  end

  def changed(socket), do: socket

  @doc "The page's messages for this view: the read again, and an action."
  def handle_info(:desk_scheduled_refresh, socket) do
    if socket.assigns.desk_tool == :scheduled, do: send_update(__MODULE__, id: @id, refresh: true)
    {:noreply, assign(socket, :desk_scheduled_timer, nil)}
  end

  def handle_info({__MODULE__, action, id}, socket) do
    %{dataset: dataset, scope: scope} = socket.assigns

    result =
      if Caps.write_capable_now?(socket.assigns),
        do: act(action, id, dataset, scope),
        else: {:error, :forbidden}

    case result do
      {:ok, row} ->
        send_update(__MODULE__, id: @id, changed: row)
        {:noreply, socket}

      {:error, _} ->
        send_update(__MODULE__, id: @id, refresh: true)
        {:noreply, put_flash(socket, :error, gettext("This schedule could not be changed."))}
    end
  end

  defp act("pause", id, dataset, scope), do: ScheduledPublishes.pause(id, dataset, scope)
  defp act("resume", id, dataset, scope), do: ScheduledPublishes.resume(id, dataset, nil, scope)
  defp act("cancel", id, dataset, scope), do: ScheduledPublishes.cancel(id, dataset, scope)

  @impl true
  def update(%{refresh: true}, socket), do: {:ok, first_page(socket)}

  def update(%{changed: row}, socket) do
    rows =
      Enum.map(socket.assigns.rows, fn
        %{id: id} = view when id == row.id -> %{view | status: row.status}
        view -> view
      end)

    {:ok, assign(socket, :rows, rows)}
  end

  def update(assigns, socket) do
    key = {assigns.dataset, assigns.scope[:workspace_id], assigns.scope[:project_id]}
    socket = assign(socket, assigns)

    if socket.assigns[:key] == key,
      do: {:ok, socket},
      else: {:ok, socket |> assign(:key, key) |> first_page()}
  end

  @impl true
  def handle_event("more", _params, socket) do
    case socket.assigns.next_offset do
      nil -> {:noreply, socket}
      offset -> {:noreply, read(socket, offset, socket.assigns.rows)}
    end
  end

  # Only an action on a row this list read for its dataset, and only for a
  # seat drawn the buttons; the page asks the write tier again before it runs.
  def handle_event(action, %{"id" => id}, socket) when action in ~w(pause resume cancel) do
    if socket.assigns.can_write and Enum.any?(socket.assigns.rows, &(&1.id == id)),
      do: send(self(), {__MODULE__, action, id})

    {:noreply, socket}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp first_page(socket), do: read(socket, 0, [])

  defp read(socket, offset, kept) do
    %{dataset: dataset, scope: scope} = socket.assigns
    filters = %{"status" => @open, "limit" => @page, "offset" => offset}
    page = ScheduledPublishes.list_page(dataset, filters, scope)

    ids = Enum.flat_map(page.rows, &[Content.draft_id(&1.doc_id), &1.doc_id])
    docs = Content.get_documents_by_ids(ids, dataset, scope)
    names = page.rows |> Enum.map(& &1.acting_user_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    names = Accounts.display_names(names)
    user? = match?(%CallerContext{principal_type: :user}, scope[:caller_context])

    rows =
      for row <- page.rows,
          not user? or Map.has_key?(docs, Content.draft_id(row.doc_id)),
          do: view(row, docs, names, socket.assigns)

    seen = MapSet.new(kept, & &1.id)
    rows = kept ++ Enum.reject(rows, &MapSet.member?(seen, &1.id))
    assign(socket, rows: rows, next_offset: page.next_offset)
  end

  defp view(row, docs, names, assigns) do
    doc = docs[Content.draft_id(row.doc_id)] || docs[row.doc_id]
    local = local(row.publish_at, assigns.zone)

    %{
      id: row.id,
      type: row.type,
      title: (doc && doc.title not in [nil, ""] && doc.title) || gettext("Untitled"),
      href: Search.href(assigns.base, assigns.root, %{type: row.type, id: row.doc_id}),
      iso: DateTime.to_iso8601(row.publish_at),
      local: Calendar.strftime(local, "%Y-%m-%d %H:%M") <> " " <> local.zone_abbr,
      who: who(row, names),
      status: row.status
    }
  end

  defp local(at, zone) do
    case DateTime.shift_zone(at, zone || "Etc/UTC", @tzdb) do
      {:ok, local} -> local
      {:error, _} -> DateTime.shift_zone!(at, "Etc/UTC", @tzdb)
    end
  end

  defp who(%{principal_type: "api_token"}, _names), do: gettext("API token")
  defp who(row, names), do: names[row.acting_user_id] || gettext("Someone")

  defp status("scheduled"), do: gettext("Scheduled")
  defp status("paused"), do: gettext("Paused")
  defp status("cancelled"), do: gettext("Cancelled")
  defp status("published"), do: gettext("Published")
  defp status(other), do: other

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :open, @open)

    ~H"""
    <section id={@id} class="dk-scheduled" aria-labelledby="dk-scheduled-title">
      <style>
        .dk .dk-scheduled { box-sizing: border-box; flex: 1 1 auto; min-width: 0; overflow: auto; padding: 16px; font-size: 13px; color: var(--dk-fg); background: var(--dk-bg); }
        .dk .dk-scheduled h1 { margin: 0 0 12px; font-size: 17px; }
        .dk .dk-scheduled table { width: 100%; border-collapse: collapse; }
        .dk .dk-scheduled :is(th, td) { padding: 8px; text-align: left; border-bottom: 1px solid var(--dk-border); }
        .dk .dk-scheduled th { font-weight: 500; color: var(--dk-muted); }
        .dk .dk-scheduled td button { margin-right: 6px; }
      </style>
      <h1 id="dk-scheduled-title">{gettext("Scheduled")}</h1>
      <p :if={@rows == []} class="dk-scheduled-empty">
        {gettext("Nothing is scheduled to publish in this dataset.")}
      </p>
      <table :if={@rows != []}>
        <thead>
          <tr>
            <th scope="col">{gettext("Document")}</th>
            <th scope="col">{gettext("Type")}</th>
            <th scope="col">{gettext("Time")}</th>
            <th scope="col">{gettext("Scheduled by")}</th>
            <th scope="col">{gettext("Status")}</th>
            <th :if={@can_write} scope="col">{gettext("Actions")}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"dk-scheduled-#{row.id}"} data-status={row.status}>
            <td><.link patch={row.href}>{row.title}</.link></td>
            <td>{row.type}</td>
            <td><time datetime={row.iso}>{row.local}</time></td>
            <td>{row.who}</td>
            <td>{status(row.status)}</td>
            <td :if={@can_write}>
              <button :if={row.status == "scheduled"} type="button" class="btn-text" phx-click="pause" phx-value-id={row.id} phx-target={@myself}>{gettext("Pause")}</button>
              <button :if={row.status == "paused"} type="button" class="btn-text" phx-click="resume" phx-value-id={row.id} phx-target={@myself}>{gettext("Resume")}</button>
              <button :if={row.status in @open} type="button" class="btn-text" phx-click="cancel" phx-value-id={row.id} phx-target={@myself}>{gettext("Cancel")}</button>
            </td>
          </tr>
        </tbody>
      </table>
      <button :if={@next_offset} type="button" class="btn-text" phx-click="more" phx-target={@myself}>
        {gettext("Load more")}
      </button>
    </section>
    """
  end
end
