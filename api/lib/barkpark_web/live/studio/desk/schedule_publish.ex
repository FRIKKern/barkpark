defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Sanity's "Schedule draft for publishing", on the desk. The header's
  document menu offers "Schedule publish…" right after Publish, only where
  Publish is (a document with a draft), to a seat that may publish, and
  while no schedule is pending. It opens a dialog in the desk's look
  (`DocDialog.frame/1`): a date and a time in the workspace's time zone.
  Its confirm calls `ScheduledPublishes.schedule/5` as the editor, under the
  page's scope and caller, as the schedule API does. While a schedule is
  pending the header says "Publishes <date> <time>", with Cancel schedule
  (`ScheduledPublishes.cancel/3`).

  Open and close are `:none` in `Caps`; the confirm and the cancel are
  `:publish`, so the seat checks the Studio's own Publish gets run first.
  Both name the document they were pressed in (`PostIdentity.pressed/3`).
  `desk_schedule` holds the open document's pending schedule. It is read
  again when another document opens, or when the document's stream says a
  schedule changed or the document was published (`heard/2`).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublishes
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @tzdb Tz.TimeZoneDatabase
  @events ~w(desk-schedule-open desk-schedule-close desk-schedule-publish desk-schedule-cancel)

  @doc "Whether `event` is one of this module's."
  def event?(event), do: event in @events

  @doc "Keeps `desk_schedule` on the open document; it reads only when another opens."
  def follow(socket) do
    key = key(socket.assigns)

    case socket.assigns[:desk_schedule] do
      %{key: ^key} -> socket
      _ -> assign(socket, :desk_schedule, read(key, socket))
    end
  end

  @doc "The document's stream said a schedule changed: read it again on the next `follow/1`."
  def heard(socket, %{mutation: mutation}) when mutation in ~w(schedule unschedule publish) do
    case socket.assigns[:desk_schedule] do
      %{} = state -> assign(socket, :desk_schedule, %{state | key: :stale})
      _ -> socket
    end
  end

  def heard(socket, _msg), do: socket

  @doc "The menu's items with \"Schedule publish…\" after Publish, where it is offered."
  def with_item(items, assigns) do
    case {assigns[:desk_schedule], Enum.split_while(items, &(&1.name != "publish"))} do
      {%{can?: true, row: nil}, {before, [publish | rest]}} ->
        item = %{
          label: gettext("Schedule publish…"),
          name: "schedule-publish",
          event: "desk-schedule-open"
        }

        before ++ [publish, item | rest]

      _ ->
        items
    end
  end

  @doc "The pending schedule of the open document, or nil."
  def pending(%{desk_schedule: %{row: %{} = row}}), do: row
  def pending(_assigns), do: nil

  @doc "Whether the dialog is open."
  def open?(assigns), do: match?(%{open?: true}, assigns[:desk_schedule])

  @doc "The workspace's time zone, when the zone database knows it; else UTC."
  def zone(assigns) do
    zone = assigns[:time_zone]
    if is_binary(zone) and match?({:ok, _}, DateTime.now(zone, @tzdb)), do: zone, else: "Etc/UTC"
  end

  @doc "A date (`YYYY-MM-DD`) and a time (`HH:MM`) in `zone`, as a UTC instant."
  def at(date, time, zone) when is_binary(date) and is_binary(time) do
    with {:ok, d} <- Date.from_iso8601(date),
         {:ok, t} <- Time.from_iso8601(if(byte_size(time) == 5, do: time <> ":00", else: time)),
         {:ok, naive} <- NaiveDateTime.new(d, t) do
      case DateTime.from_naive(naive, zone, @tzdb) do
        {:ok, at} -> {:ok, utc(at)}
        {:ambiguous, first, _second} -> {:ok, utc(first)}
        {:gap, _before, just_after} -> {:ok, utc(just_after)}
        _ -> {:error, :bad_time}
      end
    else
      _ -> {:error, :bad_time}
    end
  end

  def at(_date, _time, _zone), do: {:error, :bad_time}

  defp utc(at), do: DateTime.shift_zone!(at, "Etc/UTC", @tzdb)

  def handle_event("desk-schedule-open", _params, socket) do
    # An hour from now, as the dialog's first answer.
    local =
      DateTime.utc_now()
      |> DateTime.add(3600)
      |> DateTime.shift_zone!(zone(socket.assigns), @tzdb)

    {:noreply, put_state(socket, open?: true, error: nil, at: local_parts(local))}
  end

  def handle_event("desk-schedule-close", _params, socket),
    do: {:noreply, put_state(socket, open?: false, error: nil)}

  def handle_event("desk-schedule-publish", params, socket),
    do: PostIdentity.pressed(params, socket, &schedule/2)

  def handle_event("desk-schedule-cancel", params, socket),
    do: PostIdentity.pressed_in(params, socket, &cancel/1)

  defp schedule(params, socket) do
    %{dataset: dataset, editor_type: type, editor_doc: doc} = socket.assigns

    result =
      with {:ok, at} <- at(params["date"], params["time"], zone(socket.assigns)) do
        ScheduledPublishes.schedule(
          type,
          doc.doc_id,
          dataset,
          at,
          ScopeHelpers.scope_opts(socket)
        )
      end

    case result do
      {:ok, row} -> {:noreply, put_state(socket, row: row, open?: false, error: nil)}
      {:error, reason} -> {:noreply, put_state(socket, error: refusal(reason))}
    end
  end

  defp cancel(socket) do
    with %{id: id} <- pending(socket.assigns),
         {:ok, _row} <-
           ScheduledPublishes.cancel(id, socket.assigns.dataset, ScopeHelpers.scope_opts(socket)) do
      {:noreply, put_state(socket, row: nil)}
    else
      nil ->
        {:noreply, socket}

      {:error, _reason} ->
        {:noreply,
         socket
         |> Phoenix.LiveView.put_flash(:error, gettext("The schedule could not be cancelled."))
         |> heard(%{mutation: "unschedule"})
         |> follow()}
    end
  end

  defp refusal(:bad_time), do: gettext("Enter a date and a time.")
  defp refusal({:schedule_invalid, _why}), do: gettext("Pick a time in the future.")
  defp refusal(_reason), do: gettext("The publish could not be scheduled.")

  defp put_state(socket, changes) do
    state = socket.assigns[:desk_schedule] || read(nil, socket)
    assign(socket, :desk_schedule, Enum.into(changes, state))
  end

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset})
       when is_binary(id) and is_binary(type) and is_binary(dataset),
       do: {dataset, type, Content.published_id(id)}

  defp key(_assigns), do: nil

  defp read(nil, _socket),
    do: %{key: nil, row: nil, can?: false, open?: false, error: nil, at: nil}

  defp read({dataset, type, id} = key, socket) do
    opts = ScopeHelpers.scope_opts(socket)
    row = dataset |> ScheduledPublishes.list(%{"id" => id, "type" => type}, opts) |> List.first()
    can? = Caps.write_capable_now?(socket.assigns) and not Caps.publish_refused?(socket.assigns)
    %{key: key, row: row, can?: can?, open?: false, error: nil, at: nil}
  end

  defp local_parts(%DateTime{} = at),
    do: {Calendar.strftime(at, "%Y-%m-%d"), Calendar.strftime(at, "%H:%M")}

  attr :row, :map, required: true
  attr :zone, :string, required: true
  attr :doc, :string, required: true, doc: "`PostIdentity.value/3` of the open document"

  attr :cancel, :boolean,
    default: true,
    doc: "false where nothing may be written (an old revision)"

  @doc "The header's \"Publishes <date> <time>\" and its Cancel schedule."
  def line(assigns) do
    {date, time} =
      assigns.row.publish_at |> DateTime.shift_zone!(assigns.zone, @tzdb) |> local_parts()

    assigns = assign(assigns, date: date, time: time)

    ~H"""
    <style>
      .dk .dk-schedule { flex: none; display: inline-flex; align-items: center; gap: 4px; color: var(--dk-muted); font-size: 12px; white-space: nowrap; }
      .dk .dk-schedule-cancel { padding: 2px 6px; border: 0; border-radius: 3px; background: none; color: var(--dk-fg); font: inherit; font-weight: 500; cursor: pointer; }
      .dk .dk-schedule-cancel:hover { background: var(--dk-card-hover); }
      .dk .dk-schedule-cancel:focus-visible { outline: 2px solid var(--dk-focus-ring); outline-offset: 2px; }
    </style>
    <span class="dk-schedule" data-desk-schedule>
      <span role="status">{gettext("Publishes %{date} %{time}", date: @date, time: @time)}</span>
      <button
        :if={@cancel}
        type="button"
        class="dk-schedule-cancel"
        phx-click="desk-schedule-cancel"
        phx-value-_bp_doc={@doc}
        data-desk-schedule-cancel
      >
        {gettext("Cancel schedule")}
      </button>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :state, :map, required: true, doc: "`desk_schedule`"
  attr :zone, :string, required: true
  attr :doc, :string, required: true, doc: "`PostIdentity.value/3` of the open document"

  @doc "The dialog, open: a date, a time, and its confirm."
  def dialog(assigns) do
    {date, time} = assigns.state[:at] || {nil, nil}
    assigns = assign(assigns, date: date, time: time)

    ~H"""
    <DocDialog.frame
      id={@id}
      name="schedule-publish"
      title={gettext("Schedule publish")}
      close="desk-schedule-close"
    >
      <style>
        .dk .dk-schedule-form label { display: flex; flex-direction: column; gap: 4px; margin: 0 0 12px; font-weight: 500; }
        .dk .dk-schedule-form input { box-sizing: border-box; min-height: 33px; padding: 6px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit; }
      </style>
      <form id={"#{@id}-form"} class="dk-schedule-form" phx-submit="desk-schedule-publish">
        <input type="hidden" name="_bp_doc" value={@doc} />
        <label>{gettext("Date")} <input type="date" name="date" value={@date} required /></label>
        <label>{gettext("Time")} <input type="time" name="time" value={@time} required /></label>
        <p>{gettext("Times are in %{zone}.", zone: @zone)}</p>
        <p :if={@state.error} role="alert" data-desk-schedule-error>{@state.error}</p>
      </form>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="desk-schedule-close" data-modal-focus>
          {gettext("Cancel")}
        </button>
        <button type="submit" form={"#{@id}-form"} class="dk-dialog-btn btn" data-desk-confirm="schedule-publish">
          {gettext("Schedule publish")}
        </button>
      </:actions>
    </DocDialog.frame>
    """
  end
end
