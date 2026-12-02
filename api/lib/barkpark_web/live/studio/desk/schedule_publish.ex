defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Sanity's "Schedule publish" in the desk. The document menu offers it where
  it offers Publish (a document with a draft), to a seat that may publish and
  while nothing is scheduled; a small dialog asks for a date and a time in the
  workspace's time zone (`Tenancy.workspace_time_zone/1`, UTC when it has
  none). While a schedule is pending, the pane's header says when it
  publishes, with Cancel schedule.

  The writes are `Content.ScheduledPublishes.schedule/5` and `cancel/3` under
  the page's scope and caller (`ScopeHelpers.scope_opts/1`): the same calls,
  and so the same checks, as the schedule API. The publish later runs as the
  person who scheduled it. `Caps` classifies the two writes as publish-side
  events, so a seat that may not publish is refused there too.

  `EditorHost` keeps the `desk_schedule` assign with `follow/1`:
  `%{key, may?, row, open?, error, date, time}`. Whether the seat may publish
  and the pending row are read again only when the open document, or whether
  it has a draft, changes; a save reads nothing.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.ScheduledPublishes
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog

  @tzdb Tz.TimeZoneDatabase

  @doc "Keeps `desk_schedule` in step with the open document."
  def follow(socket) do
    assigns = socket.assigns
    key = key(assigns)

    cond do
      key == nil -> assign(socket, :desk_schedule, nil)
      match?(%{key: ^key}, assigns[:desk_schedule]) -> socket
      true -> assign(socket, :desk_schedule, read(socket, key))
    end
  end

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset),
       do: {dataset, type, Barkpark.Content.published_id(id), assigns[:editor_is_draft] == true}

  defp key(_assigns), do: nil

  defp read(socket, {dataset, type, id, _draft?} = key) do
    row =
      dataset
      |> ScheduledPublishes.list(%{"id" => id, "type" => type, "limit" => "1"}, opts(socket))
      |> List.first()

    %{
      key: key,
      may?: may?(socket.assigns),
      row: row,
      open?: false,
      error: nil,
      date: nil,
      time: nil
    }
  end

  # The seat the schedule would run as: a person or a token that may write
  # and is not draft-only, as `Caps.gate/3` asks of Publish.
  defp may?(assigns) do
    CallerContext.from_conn(%{assigns: assigns}).principal_type in [:user, :api_token] and
      Caps.write_capable?(assigns, assigns[:caps] || %{}) and not Caps.publish_refused?(assigns)
  end

  @doc "The menu's items with Schedule publish after Publish, where it may be offered."
  def with_item(items, assigns) do
    case {assigns[:desk_schedule], Enum.split_while(items, &(&1.name != "publish"))} do
      {%{may?: true, row: nil}, {before, [publish | rest]}} ->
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

  @doc "The dialog's and the header's events: open, close, schedule and cancel."
  def handle_event(event, params, socket) do
    case {event, socket.assigns[:desk_schedule]} do
      {"desk-schedule-open", %{may?: true, row: nil} = s} ->
        {:noreply, put(socket, %{s | open?: true, error: nil})}

      {"desk-schedule-close", %{} = s} ->
        {:noreply, put(socket, %{s | open?: false, error: nil})}

      {"desk-schedule-publish", %{may?: true, row: nil} = s} ->
        schedule(params, s, socket)

      {"desk-schedule-cancel", %{row: %{id: id}} = s} ->
        case ScheduledPublishes.cancel(id, socket.assigns.dataset, opts(socket)) do
          {:ok, _row} -> {:noreply, put(socket, %{s | row: nil})}
          _ -> {:noreply, assign(socket, :desk_schedule, read(socket, s.key))}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp schedule(params, s, socket) do
    %{editor_doc: %{doc_id: doc_id}, editor_type: type, dataset: dataset} = socket.assigns
    s = %{s | date: params["date"], time: params["time"]}

    with {:ok, at} <- at(params["date"], params["time"], zone(socket.assigns)),
         {:ok, row} <- ScheduledPublishes.schedule(type, doc_id, dataset, at, opts(socket)) do
      {:noreply, put(socket, %{s | row: row, open?: false, error: nil})}
    else
      {:error, reason} -> {:noreply, put(socket, %{s | error: refusal(reason)})}
    end
  end

  defp refusal(:bad_time), do: gettext("Choose a date and a time in the future.")
  defp refusal({:schedule_invalid, _}), do: gettext("Choose a date and a time in the future.")
  defp refusal(_reason), do: gettext("The publish could not be scheduled.")

  # The form's date and time, read in `zone`. A time the clocks skip reads
  # as the first one after; one they repeat, as the first of the two.
  defp at(date, time, zone) when is_binary(date) and is_binary(time) do
    with {:ok, d} <- Date.from_iso8601(date),
         {:ok, t} <- Time.from_iso8601(if(byte_size(time) == 5, do: time <> ":00", else: time)),
         {:ok, naive} <- NaiveDateTime.new(d, t),
         %DateTime{} = local <- local(DateTime.from_naive(naive, zone, @tzdb)) do
      {:ok, DateTime.shift_zone!(local, "Etc/UTC", @tzdb)}
    else
      _ -> {:error, :bad_time}
    end
  end

  defp at(_date, _time, _zone), do: {:error, :bad_time}

  defp local({:ok, dt}), do: dt
  defp local({:ambiguous, first, _second}), do: first
  defp local({:gap, _before, after_gap}), do: after_gap
  defp local(_error), do: nil

  defp zone(assigns),
    do: Barkpark.Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"

  defp opts(socket), do: ScopeHelpers.scope_opts(socket)
  defp put(socket, s), do: assign(socket, :desk_schedule, s)

  @doc "When the pending schedule publishes, in the workspace's zone: `{date, time}`."
  def shown(%DateTime{} = at, assigns) do
    local =
      case DateTime.shift_zone(at, zone(assigns), @tzdb) do
        {:ok, local} -> local
        _ -> at
      end

    {Calendar.strftime(local, "%Y-%m-%d"), Calendar.strftime(local, "%H:%M")}
  end

  attr :schedule, :map, required: true, doc: "`desk_schedule`, with its pending row"
  attr :zone_of, :map, required: true, doc: "the page's assigns, for the zone"

  @doc "The header's line: when the draft publishes, and Cancel schedule."
  def pending(assigns) do
    {date, time} = shown(assigns.schedule.row.publish_at, assigns.zone_of)
    assigns = assign(assigns, date: date, time: time)

    ~H"""
    <span class="dk-schedule-pending" data-desk-schedule-pending>
      <span>{gettext("Publishes %{date} %{time}", date: @date, time: @time)}</span>
      <button
        type="button"
        class="dk-schedule-cancel"
        phx-click="desk-schedule-cancel"
        data-desk-schedule-cancel
      >
        {gettext("Cancel schedule")}
      </button>
    </span>
    <style>
      .dk .dk-schedule-pending { display: inline-flex; align-items: center; gap: 6px; flex: none; color: var(--dk-muted); font-size: 13px; }
      .dk .dk-schedule-cancel { padding: 2px 6px; border: 0; border-radius: 3px; background: none; color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit; cursor: pointer; }
      .dk .dk-schedule-cancel:hover { background: var(--dk-card-hover); }
    </style>
    """
  end

  attr :id, :string, required: true
  attr :schedule, :map, required: true
  attr :zone_of, :map, required: true

  @doc "The dialog: a date and a time, and Schedule publish."
  def dialog(assigns) do
    assigns = assign(assigns, :zone, zone(assigns.zone_of))

    ~H"""
    <DocDialog.frame
      id={@id}
      name="schedule-publish"
      title={gettext("Schedule publish")}
      close="desk-schedule-close"
    >
      <form id={"#{@id}-form"} phx-submit="desk-schedule-publish" class="dk-schedule-form">
        <p>{gettext("Times are in %{zone}.", zone: @zone)}</p>
        <label>
          {gettext("Date")} <input type="date" name="date" value={@schedule.date} required />
        </label>
        <label>
          {gettext("Time")} <input type="time" name="time" value={@schedule.time} required />
        </label>
        <p :if={@schedule.error} role="alert" data-desk-schedule-error>{@schedule.error}</p>
      </form>
      <:actions>
        <button
          type="button"
          class="dk-dialog-btn btn"
          phx-click="desk-schedule-close"
          data-modal-focus
        >
          {gettext("Cancel")}
        </button>
        <button
          type="submit"
          form={"#{@id}-form"}
          class="dk-dialog-btn btn"
          data-desk-confirm="schedule-publish"
        >
          {gettext("Schedule publish")}
        </button>
      </:actions>
    </DocDialog.frame>
    <style>
      .dk .dk-schedule-form label { display: flex; flex-direction: column; gap: 4px; margin: 0 0 12px; font-weight: 500; }
      .dk .dk-schedule-form input { min-height: 33px; padding: 6px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit; }
    </style>
    """
  end
end
