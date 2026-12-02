defmodule BarkparkWeb.Studio.Desk.Schedule do
  @moduledoc """
  Sanity's "Schedule draft for publishing" in the desk. The header menu's
  "Schedule publish…" (where Publish is, for a seat that may write, while
  nothing is pending) opens a dialog for a date and time in the workspace's
  zone (UTC without one); the header then says "Publishes <date> <time>"
  with Cancel schedule. Both go through `Content.ScheduledPublishes` with
  the request's scope and caller, so the schedule API's rules apply, and the
  publish runs later as the person who scheduled it. In `Caps`, opening and
  saving are `:publish` (a draft-only seat is refused), cancelling `:write`.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Tenancy
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @tzdb Tz.TimeZoneDatabase

  @doc "The header menu's items with \"Schedule publish…\" after Publish, where it is offered."
  def with_item(items, assigns) do
    case Enum.split_while(items, &(&1[:name] != "publish")) do
      {before, [publish | rest]} ->
        if offered?(assigns), do: before ++ [publish, item() | rest], else: items

      {_all, []} ->
        items
    end
  end

  defp item do
    %{label: gettext("Schedule publish…"), name: "schedule-publish", event: "desk-schedule-open"}
  end

  defp offered?(assigns),
    do: assigns[:desk_schedule] == nil and Caps.write_capable?(assigns, assigns[:caps] || %{})

  @doc "The open document's pending schedule, read again; no dialog open."
  def load(socket),
    do: assign(socket, desk_schedule: pending(socket.assigns), desk_schedule_dialog: nil)

  @doc "No document: no schedule and no dialog."
  def clear(socket), do: assign(socket, desk_schedule: nil, desk_schedule_dialog: nil)

  defp pending(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset) do
    opts = ScopeHelpers.scope_opts_from_assigns(assigns)
    dataset |> ScheduledPublishes.list(%{"id" => id, "type" => type}, opts) |> List.first()
  end

  defp pending(_assigns), do: nil

  @doc "The dialog's events (`desk-schedule-*`)."
  def handle_event("desk-schedule-open", _params, socket) do
    if offered?(socket.assigns) and socket.assigns[:editor_is_draft] == true,
      do: {:noreply, assign(socket, :desk_schedule_dialog, %{at: nil, error: nil})},
      else: {:noreply, socket}
  end

  def handle_event("desk-schedule-close", _params, socket),
    do: {:noreply, assign(socket, :desk_schedule_dialog, nil)}

  def handle_event("desk-schedule-save", params, socket),
    do: PostIdentity.pressed(params, socket, &save(&1["at"], &2))

  def handle_event("desk-schedule-cancel", _params, socket) do
    opts = ScopeHelpers.scope_opts(socket)

    with %{id: id} <- socket.assigns[:desk_schedule],
         {:ok, _row} <- ScheduledPublishes.cancel(id, socket.assigns.dataset, opts) do
      {:noreply, assign(socket, :desk_schedule, nil)}
    else
      nil ->
        {:noreply, socket}

      {:error, _reason} ->
        {:noreply,
         socket |> load() |> put_flash(:error, gettext("The schedule could not be cancelled."))}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp save(at, %{assigns: %{desk_schedule_dialog: %{}} = assigns} = socket) do
    %{editor_doc: doc, editor_type: type, dataset: dataset} = assigns
    opts = ScopeHelpers.scope_opts(socket)

    with {:ok, publish_at} <- utc(at, zone(assigns)),
         {:ok, row} <- ScheduledPublishes.schedule(type, doc.doc_id, dataset, publish_at, opts) do
      {:noreply, assign(socket, desk_schedule: row, desk_schedule_dialog: nil)}
    else
      error ->
        {:noreply, assign(socket, :desk_schedule_dialog, %{at: at, error: refusal(error)})}
    end
  end

  defp save(_at, socket), do: {:noreply, socket}

  defp refusal(:no_time), do: gettext("Pick a date and a time.")

  # The only `schedule_invalid` a DateTime can meet is a time not in the future.
  defp refusal({:error, {:schedule_invalid, _}}), do: gettext("Pick a time in the future.")

  defp refusal({:error, :schedule_exists}),
    do: gettext("This document already has a scheduled publish.")

  defp refusal({:error, {:not_found, _}}), do: gettext("There is no draft to schedule.")
  defp refusal(_error), do: gettext("The publish could not be scheduled. Try again.")

  @doc "The time zone the dialog's time is read and the header's is shown in."
  def zone(assigns), do: Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"

  # The form's `datetime-local` value, a wall time in `zone`, as UTC. A time
  # the clocks skip reads as the first one after; a time they pass twice as
  # the first.
  defp utc(at, zone) when is_binary(at) do
    with {:ok, naive} <-
           NaiveDateTime.from_iso8601(if(byte_size(at) == 16, do: at <> ":00", else: at)),
         {:ok, local} <- local(naive, zone),
         {:ok, utc} <- DateTime.shift_zone(local, "Etc/UTC", @tzdb) do
      {:ok, utc}
    else
      _ -> :no_time
    end
  end

  defp utc(_at, _zone), do: :no_time

  defp local(naive, zone) do
    case DateTime.from_naive(naive, zone, @tzdb) do
      {:ok, local} -> {:ok, local}
      {:ambiguous, first, _second} -> {:ok, first}
      {:gap, _before, after_gap} -> {:ok, after_gap}
      error -> error
    end
  end

  defp in_zone(utc, zone) do
    case DateTime.shift_zone(utc, zone, @tzdb) do
      {:ok, local} -> local
      {:error, _} -> utc
    end
  end

  @doc "When a schedule publishes, in the workspace's time zone: `2026-12-24 09:30`."
  def shown(%{publish_at: %DateTime{} = at}, assigns),
    do: at |> in_zone(zone(assigns)) |> Calendar.strftime("%Y-%m-%d %H:%M")

  attr :schedule, :any, required: true
  attr :at, :string, required: true, doc: "`shown/2`"

  @doc "The header's line while a schedule is pending: when, and Cancel schedule."
  def pending_line(assigns) do
    ~H"""
    <span
      :if={@schedule}
      class="dk-schedule"
      data-desk-schedule
      role="status"
      style="display: inline-flex; align-items: center; gap: 6px; flex: none; color: var(--dk-muted); white-space: nowrap"
    >
      <BarkparkWeb.Icons.desk_icon name="calendar" size={17} />
      <span>{gettext("Publishes %{at}", at: @at)}</span>
      <button
        type="button"
        class="dk-schedule-cancel"
        phx-click="desk-schedule-cancel"
        style="border: 0; background: none; color: var(--dk-fg); font: inherit; font-weight: 500; cursor: pointer"
      >
        {gettext("Cancel schedule")}
      </button>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :dialog, :map, required: true
  attr :zone, :string, required: true
  attr :mark, :string, default: nil, doc: "`PostIdentity.of/1`: the document it schedules"

  @doc "The dialog, open: a date and a time, and Schedule."
  def dialog(assigns) do
    assigns = assign(assigns, :key, PostIdentity.key())

    ~H"""
    <DocDialog.frame id={@id} name="schedule" title={gettext("Schedule publish")} close="desk-schedule-close">
      <form id={"#{@id}-form"} phx-submit="desk-schedule-save">
        <input type="hidden" name={@key} value={@mark} />
        <p>{gettext("The draft is published at this time, as you.")}</p>
        <label for={"#{@id}-at"}>{gettext("Date and time (%{zone})", zone: @zone)}</label>
        <input
          id={"#{@id}-at"}
          class="dk-schedule-at"
          type="datetime-local"
          name="at"
          value={@dialog.at}
          required
          style="display: block; box-sizing: border-box; width: 100%; margin: 4px 0 12px; padding: 6px 8px; border: 0; border-radius: 3px; background: var(--dk-bg); color: var(--dk-fg); box-shadow: inset 0 0 0 1px var(--dk-border); font: inherit"
        />
        <p :if={@dialog.error} role="alert" data-desk-schedule-error>{@dialog.error}</p>
      </form>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="desk-schedule-close" data-modal-focus>
          {gettext("Cancel")}
        </button>
        <button type="submit" form={"#{@id}-form"} class="dk-dialog-btn btn" data-desk-confirm="schedule">
          {gettext("Schedule")}
        </button>
      </:actions>
    </DocDialog.frame>
    """
  end
end
