defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Sanity's "Schedule draft for publishing" in the desk: "Schedule publish…"
  after Publish in the document menu, for a seat that may publish. Its dialog
  takes a date and a time in the workspace's zone and calls
  `ScheduledPublishes.schedule/5` as the editor, with the page's scope, as
  the schedule API does. While one is pending the header says "Publishes
  <date> <time>", with Cancel schedule (`cancel/3`). `desk_schedule` holds
  `key`, the pending `row`, `may?` and the open `dialog`; it is read again
  when the key changes (another document, the draft published or made).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Tenancy
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog

  @tzdb Tz.TimeZoneDatabase

  @doc "Reads the open document's schedule when the document or its draft changed."
  def follow(socket) do
    case {key(socket.assigns), current(socket.assigns)} do
      {nil, _} -> assign(socket, :desk_schedule, nil)
      {_key, %{}} -> socket
      {key, nil} -> assign(socket, :desk_schedule, read(socket.assigns, key))
    end
  end

  @doc "The open document's state; nil while it is not read for this document."
  def current(assigns) do
    key = key(assigns)

    case assigns[:desk_schedule] do
      %{key: ^key} = state when key != nil -> state
      _ -> nil
    end
  end

  @doc "The menu's items with \"Schedule publish…\" after Publish, when there is one to offer."
  def with_item(items, assigns) do
    with %{may?: true, row: nil} <- current(assigns),
         {before, [%{name: "publish"} = publish | rest]} <-
           Enum.split_while(items, &(&1.name != "publish")) do
      item = %{
        label: gettext("Schedule publish…"),
        name: "schedule-publish",
        event: "desk-schedule-open"
      }

      before ++ [publish, item | rest]
    else
      _ -> items
    end
  end

  @doc "The workspace's time zone, UTC when it has none the zone database knows."
  def zone(assigns) do
    zone = Tenancy.workspace_time_zone(assigns[:current_workspace])
    if is_binary(zone) and match?({:ok, _}, DateTime.now(zone, @tzdb)), do: zone, else: "Etc/UTC"
  end

  @doc "A date (`YYYY-MM-DD`) and a time (`HH:MM`) in `zone`, as a UTC `DateTime`."
  def to_utc(date, time, zone) when is_binary(date) and is_binary(time) do
    with {:ok, d} <- Date.from_iso8601(date),
         [_, h, m] <- Regex.run(~r/\A(\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?\z/, time),
         {:ok, t} <- Time.new(String.to_integer(h), String.to_integer(m), 0),
         {:ok, local} <- local(d, t, zone) do
      DateTime.shift_zone(local, "Etc/UTC", @tzdb)
    else
      _ -> :error
    end
  end

  def to_utc(_date, _time, _zone), do: :error

  # A time the clocks skip reads as the first one after the gap; a time
  # they pass twice, as the first of the two.
  defp local(date, time, zone) do
    case DateTime.new(date, time, zone, @tzdb) do
      {:ok, at} -> {:ok, at}
      {:ambiguous, first, _second} -> {:ok, first}
      {:gap, _before, after_gap} -> {:ok, after_gap}
      error -> error
    end
  end

  @doc "The menu item, the dialog's buttons and the header's Cancel schedule."
  def handle_event(event, params, socket) do
    case current(socket.assigns) do
      %{may?: true} = state -> {:noreply, on(event, params, state, socket)}
      %{} = state when event == "desk-schedule-close" -> {:noreply, close(socket, state)}
      _ -> {:noreply, socket}
    end
  end

  defp on("desk-schedule-open", _params, state, socket) do
    today = DateTime.now!(zone(socket.assigns), @tzdb) |> DateTime.to_date()
    date = today |> Date.add(1) |> Date.to_iso8601()
    put(socket, %{state | dialog: %{date: date, time: "09:00", error: nil}})
  end

  defp on("desk-schedule-close", _params, state, socket), do: close(socket, state)

  defp on("desk-schedule-save", params, %{dialog: %{}, key: key} = state, socket) do
    {dataset, type, id, _draft?} = key
    typed = %{date: params["date"], time: params["time"], error: nil}

    result =
      with {:ok, at} <- to_utc(typed.date, typed.time, zone(socket.assigns)) do
        ScheduledPublishes.schedule(type, id, dataset, at, ScopeHelpers.scope_opts(socket))
      end

    case result do
      {:ok, row} -> put(socket, %{state | row: row, dialog: nil})
      :error -> put(socket, %{state | dialog: %{typed | error: refusal(:typed)}})
      {:error, why} -> put(socket, %{state | dialog: %{typed | error: refusal(why)}})
    end
  end

  defp on("desk-schedule-cancel", _params, %{row: %{id: schedule_id}, key: key} = state, socket) do
    {dataset, _type, _id, _draft?} = key

    case ScheduledPublishes.cancel(schedule_id, dataset, ScopeHelpers.scope_opts(socket)) do
      {:ok, _row} ->
        put(socket, %{state | row: nil})

      {:error, _reason} ->
        socket
        |> put(%{state | row: pending(socket.assigns, key)})
        |> put_flash(:error, gettext("This schedule is no longer pending."))
    end
  end

  defp on(_event, _params, _state, socket), do: socket

  defp close(socket, state), do: put(socket, %{state | dialog: nil})

  defp put(socket, state), do: assign(socket, :desk_schedule, state)

  defp key(%{editing: {dataset, type, id}, editor_doc: %{}} = assigns) when is_binary(id),
    do: {dataset, type, Content.published_id(id), assigns[:editor_is_draft] == true}

  defp key(_assigns), do: nil

  defp read(assigns, key) do
    may? = Caps.write_capable_now?(assigns) and not Caps.publish_refused?(assigns)
    %{key: key, row: pending(assigns, key), may?: may?, dialog: nil}
  end

  defp pending(assigns, {dataset, type, id, _draft?}) do
    opts = ScopeHelpers.scope_opts_from_assigns(assigns)
    dataset |> ScheduledPublishes.list(%{"id" => id, "type" => type}, opts) |> List.first()
  end

  defp refusal(:typed), do: gettext("Pick a date and a time.")
  defp refusal({:schedule_invalid, _}), do: gettext("Pick a time in the future.")
  defp refusal(:schedule_exists), do: gettext("This document already has a scheduled publish.")
  defp refusal(:forbidden), do: gettext("Sign in to schedule a publish.")
  defp refusal({:not_found, _}), do: gettext("There is no draft to publish.")
  defp refusal(_reason), do: gettext("The publish could not be scheduled.")

  defp shown(%DateTime{} = at, zone) do
    local =
      case DateTime.shift_zone(at, zone, @tzdb) do
        {:ok, local} -> local
        _ -> at
      end

    gettext("Publishes %{date} %{time}",
      date: Calendar.strftime(local, "%Y-%m-%d"),
      time: Calendar.strftime(local, "%H:%M")
    )
  end

  attr :state, :map, default: nil, doc: "`current/1`"
  attr :zone, :string, required: true

  @doc "The header's line while a schedule is pending, with Cancel schedule for a seat that may."
  def pending_line(assigns) do
    ~H"""
    <div :if={match?(%{row: %{}}, @state)} class="dk-schedule-pending" data-desk-schedule-pending>
      <style>
        .dk .dk-schedule-pending { flex: none; display: flex; align-items: center; gap: 6px; margin: 0; font-size: 13px; color: var(--dk-muted); white-space: nowrap; }
        .dk .dk-schedule-pending button { padding: 2px 6px; border: 0; border-radius: 3px; background: none; color: var(--dk-fg); font: inherit; font-weight: 500; cursor: pointer; box-shadow: inset 0 0 0 1px var(--dk-border); }
        .dk .dk-schedule-pending button:hover { background: var(--dk-card-hover); }
      </style>
      <BarkparkWeb.Icons.desk_icon name="calendar" size={17} />
      <span>{shown(@state.row.publish_at, @zone)}</span>
      <button :if={@state.may?} type="button" phx-click="desk-schedule-cancel">
        {gettext("Cancel schedule")}
      </button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true, doc: "the open document's title"
  attr :state, :map, required: true, doc: "`current/1`, open"
  attr :zone, :string, required: true

  @doc "The dialog: a date and a time in the workspace's zone, Cancel and Schedule."
  def dialog(assigns) do
    ~H"""
    <DocDialog.frame id={@id} name="schedule-publish" title={gettext("Schedule publish")} close="desk-schedule-close">
      <form id={"#{@id}-form"} phx-submit="desk-schedule-save" class="dk-schedule-form">
        <style>
          .dk .dk-schedule-form label { display: flex; flex-direction: column; gap: 4px; margin: 0 0 12px; font-weight: 500; }
          .dk .dk-schedule-form input { font: inherit; padding: 5px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); }
        </style>
        <p>{gettext("Publish “%{title}” at this time.", title: @title)}</p>
        <label>{gettext("Date")} <input type="date" name="date" value={@state.dialog.date} required /></label>
        <label>{gettext("Time")} <input type="time" name="time" value={@state.dialog.time} required /></label>
        <p data-desk-schedule-zone>{gettext("Time zone: %{zone}", zone: String.replace_prefix(@zone, "Etc/", ""))}</p>
        <p :if={@state.dialog.error} role="alert">{@state.dialog.error}</p>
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
