defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Scheduled publishing in the desk (Sanity's "Schedule draft for publishing").

  "Schedule publish…" follows Publish in the document menu, for a stored draft
  and a seat that may publish (`Caps`). Its dialog takes a date and time in
  the workspace's zone (UTC when it has none) and calls
  `ScheduledPublishes.schedule/5` as the editor, under the page's scope: the
  schedule API's checks. While one is pending, the title bar says
  "Publishes <date> <time>" with Cancel schedule (`cancel/3`).

  `desk_schedule` is read when the editor holds another document or its draft
  comes or goes (`follow/1`), and after this module's writes; a schedule set
  elsewhere shows when the document is opened again.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content.DraftId
  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Tenancy
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.Desk.PublishedView
  alias BarkparkWeb.Studio.Desk.RevisionView
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @tzdb Tz.TimeZoneDatabase

  @doc "Reads the schedule again for another document, or when its draft came or went."
  def follow(socket) do
    case socket.assigns[:desk_schedule] do
      %{key: key} when key != nil ->
        if key == key(socket.assigns), do: socket, else: load(socket)

      _ ->
        load(socket)
    end
  end

  @doc "The open document's pending schedule and whether this seat may set one; the dialog closed."
  def load(socket) do
    assigns = socket.assigns

    case key(assigns) do
      nil ->
        assign(socket, :desk_schedule, nil)

      {dataset, type, id, draft?, born?} = key ->
        seat? = Caps.write_capable_now?(assigns) and not Caps.publish_refused?(assigns)

        assign(socket, :desk_schedule, %{
          key: key,
          zone: zone(assigns),
          row: pending_row(dataset, type, id, socket),
          seat?: seat?,
          may?: seat? and draft? and born?,
          open?: false,
          error: nil
        })
    end
  end

  defp key(%{editor_doc: %{doc_id: id, rev: rev}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset),
       do:
         {dataset, type, DraftId.published_id(id), assigns[:editor_is_draft] == true, rev != nil}

  defp key(_assigns), do: nil

  defp pending_row(dataset, type, id, socket) do
    dataset
    |> ScheduledPublishes.list(%{"id" => id, "type" => type}, ScopeHelpers.scope_opts(socket))
    |> List.first()
  end

  # The workspace's zone when the zone database knows it, else UTC.
  defp zone(assigns) do
    zone = Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"

    case DateTime.shift_zone(DateTime.utc_now(), zone, @tzdb) do
      {:ok, _} -> zone
      _ -> "Etc/UTC"
    end
  end

  @doc "The menu's items with \"Schedule publish…\" after Publish, where this seat may schedule."
  def with_item(items, %{desk_schedule: %{may?: true, row: nil}}) do
    case Enum.split_while(items, &(&1.name != "publish")) do
      {before, [publish | rest]} ->
        item = %{
          label: gettext("Schedule publish…"),
          name: "schedule-publish",
          event: "desk-schedule-open"
        }

        before ++ [publish, item | rest]

      {all, []} ->
        all
    end
  end

  def with_item(items, _assigns), do: items

  @doc "The dialog's and the title bar's events."
  def handle_event("desk-schedule-open", _params, socket),
    do: {:noreply, put_state(socket, open?: may?(socket), error: nil)}

  def handle_event("desk-schedule-close", _params, socket),
    do: {:noreply, put_state(socket, open?: false, error: nil)}

  def handle_event("desk-schedule-publish", params, socket) do
    if may?(socket) and PostIdentity.ours?(params, socket),
      do: {:noreply, schedule(params["at"], socket)},
      else: {:noreply, socket}
  end

  def handle_event("desk-schedule-cancel", params, socket) do
    with %{row: %{id: id}} <- socket.assigns[:desk_schedule],
         true <- PostIdentity.ours?(params, socket) do
      case ScheduledPublishes.cancel(id, socket.assigns.dataset, ScopeHelpers.scope_opts(socket)) do
        {:ok, _row} ->
          {:noreply, load(socket)}

        {:error, _} ->
          {:noreply,
           socket |> load() |> put_flash(:error, gettext("The schedule could not be cancelled."))}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp may?(socket) do
    match?(%{may?: true, row: nil}, socket.assigns[:desk_schedule]) and
      not RevisionView.shown?(socket.assigns) and not PublishedView.active?(socket.assigns)
  end

  defp put_state(%{assigns: %{desk_schedule: %{} = state}} = socket, changes),
    do: assign(socket, :desk_schedule, Map.merge(state, Map.new(changes)))

  defp put_state(socket, _changes), do: socket

  defp schedule(value, socket) do
    {dataset, type, id, _draft?, _born?} = socket.assigns.desk_schedule.key

    with {:ok, at} <- local_time(value, socket.assigns.desk_schedule.zone),
         {:ok, _row} <-
           ScheduledPublishes.schedule(type, id, dataset, at, ScopeHelpers.scope_opts(socket)) do
      load(socket)
    else
      error -> put_state(socket, error: refusal(error))
    end
  end

  # A `datetime-local` value ("2030-06-01T12:00", seconds optional) read in `zone`.
  # A time the clocks skip is refused; a time they pass twice is the first one.
  defp local_time(value, zone) when is_binary(value) do
    value = if byte_size(value) == 16, do: value <> ":00", else: value

    with {:ok, naive} <- NaiveDateTime.from_iso8601(value) do
      case DateTime.from_naive(naive, zone, @tzdb) do
        {:ok, at} -> {:ok, DateTime.shift_zone!(at, "Etc/UTC", @tzdb)}
        {:ambiguous, first, _second} -> {:ok, DateTime.shift_zone!(first, "Etc/UTC", @tzdb)}
        _gap -> {:error, :gap}
      end
    else
      _ -> {:error, :unreadable}
    end
  end

  defp local_time(_value, _zone), do: {:error, :unreadable}

  defp refusal({:error, :unreadable}), do: gettext("Pick a date and a time.")
  defp refusal({:error, :gap}), do: gettext("A clock change skips that time. Pick another.")
  defp refusal({:error, {:schedule_invalid, _}}), do: gettext("Pick a time in the future.")
  defp refusal({:error, :schedule_exists}), do: gettext("A publish is already scheduled.")
  defp refusal(_error), do: gettext("The publish could not be scheduled.")

  @doc "When a pending schedule publishes, in the workspace's zone: `{date, time}`."
  def local(%{publish_at: %DateTime{} = at}, zone) do
    local = DateTime.shift_zone!(at, zone, @tzdb)
    {Calendar.strftime(local, "%Y-%m-%d"), Calendar.strftime(local, "%H:%M")}
  end

  attr :id, :string, required: true
  attr :state, :map, default: nil, doc: "`desk_schedule`"
  attr :doc, :string, default: nil, doc: "`PostIdentity.of/1`: the press names the document"

  @doc "\"Publishes <date> <time>\", and Cancel schedule for a seat that may publish."
  def pending(%{state: %{row: %{} = row, zone: zone}} = assigns) do
    {date, time} = local(row, zone)

    assigns =
      assign(assigns, :words, gettext("Publishes %{date} %{time}", date: date, time: time))

    ~H"""
    <div id={@id} class="dk-schedule" data-desk-schedule>
      <span role="status">{@words}</span>
      <button
        :if={@state.seat?}
        type="button"
        class="dk-dialog-btn btn"
        phx-click="desk-schedule-cancel"
        phx-value-_bp_doc={@doc}
        data-desk-schedule-cancel
      >
        {gettext("Cancel schedule")}
      </button>
    </div>
    """
  end

  def pending(assigns), do: ~H""

  attr :id, :string, required: true
  attr :state, :map, required: true
  attr :doc, :string, default: nil

  @doc "The dialog: a date and a time in the workspace's zone, Cancel and Schedule."
  def dialog(assigns) do
    now = DateTime.shift_zone!(DateTime.utc_now(), assigns.state.zone, @tzdb)
    hour = DateTime.add(%{now | minute: 0, second: 0, microsecond: {0, 0}}, 3600, :second, @tzdb)

    assigns =
      assign(assigns,
        value: Calendar.strftime(hour, "%Y-%m-%dT%H:%M"),
        min: Calendar.strftime(now, "%Y-%m-%dT%H:%M")
      )

    ~H"""
    <DocDialog.frame
      id={@id}
      name="schedule-publish"
      title={gettext("Schedule publish")}
      close="desk-schedule-close"
    >
      <form id={"#{@id}-form"} phx-submit="desk-schedule-publish">
        <input type="hidden" name={PostIdentity.key()} value={@doc} />
        <p>{gettext("The draft is published at this time (%{zone}).", zone: @state.zone)}</p>
        <label for={"#{@id}-at"}>{gettext("Date and time")}</label>
        <input
          id={"#{@id}-at"}
          type="datetime-local"
          name="at"
          value={@value}
          min={@min}
          required
          style="display: block; box-sizing: border-box; width: 100%; margin: 4px 0 12px; padding: 6px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit"
        />
        <p :if={@state.error} role="alert" data-desk-schedule-error>{@state.error}</p>
      </form>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="desk-schedule-close" data-modal-focus>
          {gettext("Cancel")}
        </button>
        <button type="submit" form={"#{@id}-form"} class="dk-dialog-btn btn" data-desk-confirm="schedule-publish">
          {gettext("Schedule")}
        </button>
      </:actions>
    </DocDialog.frame>
    """
  end
end
