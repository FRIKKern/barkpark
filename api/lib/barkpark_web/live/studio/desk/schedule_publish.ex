defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Sanity's "Schedule draft for publishing": "Schedule publish…" after Publish
  in the document's "…" menu (`DocMenu`) opens a dialog with a date and a time
  in the workspace's zone; while a schedule is pending the header says
  "Publishes <date> <time>", with Cancel schedule. It writes through
  `ScheduledPublishes.schedule/5` and `cancel/3` under the page's scope and
  caller, as the schedule API does, so the publish runs as this editor; its
  events are publish-tier in `Caps`. It owns `desk_schedule`: the open
  document's `key`, its pending `row`, `may?` (this seat may schedule) and the
  open `dialog`'s form.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.ScheduledPublishes
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.Desk.NewDoc

  @tzdb Tz.TimeZoneDatabase

  @doc "Reads the open document's schedule again when the editor holds another document."
  def follow(socket) do
    key = key(socket.assigns)

    case socket.assigns[:desk_schedule] do
      %{key: ^key} -> socket
      nil when key == nil -> socket
      _stale -> load(socket)
    end
  end

  @doc "Reads the open document's pending schedule; the dialog closes."
  def load(socket) do
    assigns = socket.assigns

    case key(assigns) do
      nil ->
        assign(socket, :desk_schedule, nil)

      {dataset, type, id} = key ->
        filters = %{"id" => id, "type" => type}
        rows = ScheduledPublishes.list(dataset, filters, ScopeHelpers.scope_opts(socket))
        schedule = %{key: key, row: List.first(rows), may?: may?(assigns), dialog: nil}
        assign(socket, :desk_schedule, schedule)
    end
  end

  @doc "Whether the menu offers Schedule publish: beside Publish, to a seat that may publish."
  def offered?(assigns) do
    draft? = assigns[:editor_is_draft] == true and not NewDoc.unborn?(assigns)
    draft? and match?(%{may?: true, row: nil}, assigns[:desk_schedule])
  end

  @doc "The menu's items with Schedule publish after Publish, where it is offered."
  def with_item(items, assigns) do
    if offered?(assigns) do
      Enum.flat_map(items, fn
        %{name: "publish"} = publish -> [publish, item()]
        other -> [other]
      end)
    else
      items
    end
  end

  defp item do
    %{label: gettext("Schedule publish…"), name: "schedule-publish", event: "desk-schedule-open"}
  end

  @doc "Whether the dialog is open."
  def open?(assigns), do: match?(%{dialog: %{}}, assigns[:desk_schedule])

  @doc "The zone the dialog and the header read times in: the workspace's, else UTC."
  def zone(assigns),
    do: Barkpark.Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"

  @doc "The menu's, the dialog's and the header's events."
  def handle_event("desk-schedule-open", _params, socket) do
    socket = load(socket)

    if offered?(socket.assigns),
      do: {:noreply, put_dialog(socket, defaults(zone(socket.assigns)))},
      else: {:noreply, socket}
  end

  def handle_event("desk-schedule-close", _params, socket),
    do: {:noreply, put_dialog(socket, nil)}

  def handle_event("desk-schedule-save", params, socket) do
    socket = load(socket)
    form = %{date: params["date"], time: params["time"], error: nil}
    opts = ScopeHelpers.scope_opts(socket)

    with true <- offered?(socket.assigns) || :closed,
         {:ok, at} <- chosen(form, zone(socket.assigns)),
         {dataset, type, id} = socket.assigns.desk_schedule.key,
         {:ok, row} <- ScheduledPublishes.schedule(type, id, dataset, at, opts) do
      {:noreply, put_schedule(socket, row: row, dialog: nil)}
    else
      :closed -> {:noreply, put_dialog(socket, nil)}
      {:error, reason} -> {:noreply, put_dialog(socket, %{form | error: refusal(reason)})}
    end
  end

  def handle_event("desk-schedule-cancel", _params, socket) do
    socket = load(socket)

    case socket.assigns.desk_schedule do
      %{may?: true, row: %{id: schedule_id}, key: {dataset, _type, _id}} ->
        case ScheduledPublishes.cancel(schedule_id, dataset, ScopeHelpers.scope_opts(socket)) do
          {:ok, _row} ->
            {:noreply, put_schedule(socket, row: nil)}

          {:error, _reason} ->
            message = gettext("The schedule could not be cancelled.")
            {:noreply, socket |> load() |> put_flash(:error, message)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset})
       when is_binary(id) and is_binary(type) and is_binary(dataset) do
    {dataset, type, Content.published_id(id)}
  end

  defp key(_assigns), do: nil

  # Someone the publish can run as (a user or a token, as the API asks), whose
  # seat may write and publish here.
  defp may?(assigns) do
    %CallerContext{user_id: user, token_id: token} = CallerContext.from_conn(%{assigns: assigns})
    seat? = Caps.write_capable_now?(assigns) and not Caps.publish_refused?(assigns)
    (is_binary(user) or is_binary(token)) and seat?
  end

  defp put_dialog(socket, dialog) do
    case socket.assigns[:desk_schedule] do
      %{} = schedule -> assign(socket, :desk_schedule, %{schedule | dialog: dialog})
      nil -> socket
    end
  end

  defp put_schedule(socket, changes),
    do: assign(socket, :desk_schedule, Enum.into(changes, socket.assigns.desk_schedule))

  # The next whole hour, in the zone.
  defp defaults(zone) do
    local = DateTime.utc_now() |> DateTime.add(3600) |> in_zone(zone)
    time = hh_mm(%{local | minute: 0})
    %{date: Date.to_iso8601(DateTime.to_date(local)), time: time, error: nil}
  end

  # The form's date and time, read in the zone, as a UTC time in the future.
  defp chosen(%{date: date, time: time}, zone) when is_binary(date) and is_binary(time) do
    with {:ok, day} <- Date.from_iso8601(date),
         {:ok, clock} <- Time.from_iso8601(seconds(time)),
         {:ok, naive} <- NaiveDateTime.new(day, clock),
         {:ok, at} <- from_naive(naive, zone) do
      at = DateTime.shift_zone!(at, "Etc/UTC", @tzdb)
      if DateTime.compare(at, DateTime.utc_now()) == :gt, do: {:ok, at}, else: {:error, :past}
    else
      _ -> {:error, :unreadable}
    end
  end

  defp chosen(_form, _zone), do: {:error, :unreadable}

  defp seconds(<<_::binary-size(5)>> = short), do: short <> ":00"
  defp seconds(time), do: time

  # A skipped time reads as the first after it; a doubled one, as the first.
  defp from_naive(naive, zone) do
    case DateTime.from_naive(naive, zone, @tzdb) do
      {:ok, at} -> {:ok, at}
      {:ambiguous, first, _second} -> {:ok, first}
      {:gap, _before, just_after} -> {:ok, just_after}
      {:error, _} -> DateTime.from_naive(naive, "Etc/UTC")
    end
  end

  defp in_zone(at, zone) do
    case DateTime.shift_zone(at, zone, @tzdb) do
      {:ok, local} -> local
      {:error, _} -> at
    end
  end

  defp hh_mm(at), do: Calendar.strftime(at, "%H:%M")

  defp refusal(:past), do: gettext("Pick a time in the future.")
  defp refusal(:unreadable), do: gettext("Enter a date and a time.")
  defp refusal({:schedule_invalid, _message}), do: gettext("Pick a time in the future.")
  defp refusal(:schedule_exists), do: gettext("This document already has a scheduled publish.")
  defp refusal({:not_found, _message}), do: gettext("There is no draft to publish.")
  defp refusal(:forbidden), do: gettext("You can't schedule a publish here.")
  defp refusal(_reason), do: gettext("The publish could not be scheduled.")

  defp zone_label("Etc/UTC"), do: "UTC"
  defp zone_label(zone), do: zone

  attr :schedule, :any, required: true
  attr :zone, :string, required: true

  @doc "The header's line while a schedule is pending: when, and Cancel schedule."
  def pending(assigns) do
    ~H"""
    <span :if={match?(%{row: %{}}, @schedule)} class="dk-schedule" role="status" data-desk-schedule
      title={zone_label(@zone)} style="display: inline-flex; align-items: center; gap: 6px; font-size: 12px; color: var(--dk-muted); white-space: nowrap">
      {when_text(@schedule.row, @zone)}
      <button :if={@schedule.may?} type="button" phx-click="desk-schedule-cancel" data-desk-schedule-cancel
        style="padding: 0; border: 0; background: none; color: var(--dk-fg); font: inherit; text-decoration: underline; cursor: pointer">{gettext("Cancel schedule")}</button>
    </span>
    """
  end

  defp when_text(%{publish_at: %DateTime{} = at}, zone) do
    local = in_zone(at, zone)
    date = Date.to_iso8601(DateTime.to_date(local))
    gettext("Publishes %{date} %{time}", date: date, time: hh_mm(local))
  end

  @input "display: block; box-sizing: border-box; width: 100%; margin: 4px 0 12px; padding: 6px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit"

  attr :id, :string, required: true
  attr :schedule, :map, required: true
  attr :zone, :string, required: true

  @doc "The dialog: a date and a time in the zone, in the desk's dialog look (`DocDialog`)."
  def dialog(assigns) do
    assigns = assign(assigns, form: assigns.schedule.dialog, input: @input)

    ~H"""
    <DocDialog.frame id={@id} title={gettext("Schedule publish")} close="desk-schedule-close" name="schedule-publish">
      <form id={"#{@id}-form"} phx-submit="desk-schedule-save" data-desk-schedule-form>
        <p>{gettext("The draft is published at this date and time.")}</p>
        <label for={"#{@id}-date"}>{gettext("Date")}</label>
        <input id={"#{@id}-date"} type="date" name="date" value={@form.date} required style={@input} />
        <label for={"#{@id}-time"}>{gettext("Time")}</label>
        <input id={"#{@id}-time"} type="time" name="time" value={@form.time} required style={@input} />
        <p>{gettext("Times are in %{zone}.", zone: zone_label(@zone))}</p>
        <p :if={@form.error} role="alert" data-desk-schedule-error>{@form.error}</p>
      </form>
      <:actions>
        <button type="button" class="dk-dialog-btn" phx-click="desk-schedule-close" data-modal-focus>{gettext("Cancel")}</button>
        <button type="submit" form={"#{@id}-form"} class="dk-dialog-btn">{gettext("Schedule")}</button>
      </:actions>
    </DocDialog.frame>
    """
  end
end
