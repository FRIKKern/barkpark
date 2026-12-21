defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Scheduled publishing in the desk (Sanity's "Schedule draft for
  publishing"): the document menu's "Schedule publish…", its dialog, and,
  while a schedule is pending, the header's line "Publishes <date> <time>"
  with Cancel schedule.

  The writes are the schedule API's own (`ScheduleController`):
  `Content.ScheduledPublishes.schedule/5` and `cancel/3`, with the page's
  scope and caller (`ScopeHelpers.scope_opts/1`), so the schedule is the
  editor's and runs as them, with every check that module makes (a future
  time, a draft to publish, one pending schedule per document). Before
  that, the Studio's capability gate (`Caps`) passes the events: opening and
  scheduling are publish-tier, as Publish is; cancelling is a write. The
  schedule's id is read from the page, never from the browser.

  The time is typed and shown in the workspace's time zone (the page's
  `time_zone`, `Tenancy.workspace_time_zone/1`), UTC when it has none.

  `follow/1` keeps `desk_schedule` in step with the open document: its
  pending schedule, read again only when the document, or whether it has a
  draft, changed (a schedule that ran published it).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublishes
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.Studio.Desk.DocDialog

  @tzdb Tz.TimeZoneDatabase

  @doc """
  The menu's items with "Schedule publish…" after Publish: only where
  Publish is offered, to a seat that may write, with none pending.
  """
  def with_item(items, assigns) do
    case Enum.split_while(items, &(&1.name != "publish")) do
      {before, [publish | rest]} ->
        if offered?(assigns), do: before ++ [publish, item() | rest], else: items

      {_all, []} ->
        items
    end
  end

  defp item,
    do: %{
      label: gettext("Schedule publish…"),
      name: "schedule-publish",
      event: "desk-schedule-open"
    }

  defp offered?(assigns),
    do:
      pending(assigns) == nil and Caps.write_capable?(assigns, assigns[:caps] || %{}) and
        assigns[:desk_publish?] != false

  @doc "The open document's pending schedule, nil when none."
  def pending(%{desk_schedule: %{row: row}}), do: row
  def pending(_assigns), do: nil

  @doc "Whether the dialog is open."
  def open?(%{desk_schedule: %{open: open}}), do: open
  def open?(_assigns), do: false

  @doc "Close the dialog while keeping any pending schedule."
  def close(%{assigns: %{desk_schedule: %{open: true}}} = socket),
    do: update_state(socket, open: false, error: nil)

  def close(socket), do: socket

  @doc "Reads the pending schedule again when the open document changed."
  def follow(socket) do
    key = key(socket.assigns)

    case socket.assigns[:desk_schedule] do
      %{key: ^key} ->
        socket

      _ ->
        assign(socket, :desk_schedule, %{
          key: key,
          row: read(key, socket),
          open: false,
          error: nil
        })
    end
  end

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset),
       do: {dataset, type, Content.published_id(id), assigns[:editor_is_draft] == true}

  defp key(_assigns), do: nil

  defp read(nil, _socket), do: nil

  defp read({dataset, type, id, _draft?}, socket) do
    filters = %{"id" => id, "type" => type, "status" => "scheduled", "limit" => 1}

    dataset
    |> ScheduledPublishes.list_page(filters, ScopeHelpers.scope_opts(socket))
    |> Map.fetch!(:rows)
    |> List.first()
  end

  @doc "The dialog's and the header line's events."
  def handle_event("desk-schedule-open", _params, socket),
    do: {:noreply, update_state(socket, open: true, error: nil)}

  def handle_event("desk-schedule-close", _params, socket), do: {:noreply, close(socket)}

  def handle_event("desk-schedule-publish" = event, params, socket) do
    review = socket.assigns[:publish_review]

    PublishReview.press(params, socket, event, fn socket ->
      case socket.assigns[:confirming_publish] do
        nil ->
          with %{open: true, key: {_, type, id, _}} <- socket.assigns[:desk_schedule],
               {:ok, instant} <- parse(params["at"], zone(socket.assigns)),
               :ok <- future(instant) do
            PublishReview.ask(close(socket), event, type, [id], nil, %{
              at: params["at"],
              instant: instant
            })
          else
            {:error, reason} -> {:noreply, update_state(socket, error: refusal(reason))}
            _ -> {:noreply, socket}
          end

        _ ->
          confirm(socket, review)
      end
    end)
  end

  def handle_event("desk-schedule-cancel", _params, socket) do
    case socket.assigns[:desk_schedule] do
      %{key: {dataset, _, _, _} = key, row: %{id: schedule_id}} ->
        case ScheduledPublishes.cancel(schedule_id, dataset, ScopeHelpers.scope_opts(socket)) do
          {:ok, _row} ->
            {:noreply, update_state(socket, row: nil)}

          {:error, _reason} ->
            {:noreply,
             socket
             |> update_state(row: read(key, socket))
             |> put_flash(:error, gettext("The schedule could not be cancelled."))}
        end

      _none ->
        {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp future(at) do
    if DateTime.compare(at, DateTime.utc_now()) == :gt,
      do: :ok,
      else: {:error, {:schedule_invalid, :past}}
  end

  defp confirm(socket, %{context: %{instant: at}, reviews: [%{type: type, id: id}]}) do
    with %{key: {dataset, ^type, ^id, _}} <- socket.assigns[:desk_schedule],
         opts = PublishReview.opts(socket, id, ScopeHelpers.scope_opts(socket)),
         {:ok, row} <- ScheduledPublishes.schedule(type, id, dataset, at, opts) do
      {:noreply, update_state(socket, row: row, open: false, error: nil)}
    else
      {:error, reason} -> {:noreply, update_state(socket, open: true, error: refusal(reason))}
      _ -> {:noreply, socket}
    end
  end

  defp update_state(socket, changes) do
    state = socket.assigns[:desk_schedule] || %{key: nil, row: nil, open: false, error: nil}
    assign(socket, :desk_schedule, Map.merge(state, Map.new(changes)))
  end

  # A `datetime-local` value, read in the workspace's zone. A time a clock
  # change skips is read as the first one after it; one it repeats, as the first.
  defp parse(value, zone) when is_binary(value) do
    value = if byte_size(value) == 16, do: value <> ":00", else: value

    with {:ok, naive} <- NaiveDateTime.from_iso8601(value) do
      case DateTime.from_naive(naive, zone, @tzdb) do
        {:ok, at} -> {:ok, at}
        {:ambiguous, first, _second} -> {:ok, first}
        {:gap, _before, after_gap} -> {:ok, after_gap}
        {:error, _} -> {:error, :bad_time}
      end
    else
      _ -> {:error, :bad_time}
    end
  end

  defp parse(_value, _zone), do: {:error, :bad_time}

  defp refusal(:publish_review_stale),
    do: gettext("The document changed. Review it again before scheduling.")

  defp refusal(:bad_time), do: gettext("Pick a date and a time.")
  defp refusal({:schedule_invalid, _}), do: gettext("Pick a time in the future.")
  defp refusal(:schedule_exists), do: gettext("This document already has a scheduled publish.")
  defp refusal({:not_found, _}), do: gettext("There is no draft to publish.")
  defp refusal(:forbidden), do: gettext("You cannot schedule a publish.")
  defp refusal(_reason), do: gettext("The publish could not be scheduled.")

  defp zone(assigns), do: assigns[:time_zone] || "Etc/UTC"

  defp local(at, zone) do
    case DateTime.shift_zone(at, zone, @tzdb) do
      {:ok, local} -> local
      _ -> at
    end
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :error, :string, default: nil
  attr :zone, :string, default: nil

  @doc "The dialog: a date and a time, in the workspace's zone."
  def dialog(assigns) do
    zone = assigns.zone || "Etc/UTC"
    now = DateTime.utc_now()

    # Added in UTC: the default database knows no other zone.
    assigns =
      assign(assigns,
        zone: zone,
        min: now |> local(zone) |> Calendar.strftime("%Y-%m-%dT%H:%M"),
        value: now |> DateTime.add(3600) |> local(zone) |> Calendar.strftime("%Y-%m-%dT%H:00")
      )

    ~H"""
    <DocDialog.frame id={@id} title={gettext("Schedule publish")} close="desk-schedule-close" name="schedule-publish">
      <form id={"#{@id}-form"} phx-submit="desk-schedule-publish">
        <p>{gettext("Publish the draft of “%{title}” at this time.", title: @title)}</p>
        <label for={"#{@id}-at"}>{gettext("Date and time (%{zone})", zone: @zone)}</label>
        <input
          id={"#{@id}-at"}
          type="datetime-local"
          name="at"
          value={@value}
          min={@min}
          required
          data-modal-focus
          style="display: block; box-sizing: border-box; width: 100%; margin: 4px 0 12px; font: inherit"
        />
        <p :if={@error} role="alert" data-desk-schedule-error>{@error}</p>
      </form>
      <:actions>
        <button type="button" class="dk-dialog-btn btn" phx-click="desk-schedule-close">
          {gettext("Cancel")}
        </button>
        <button type="submit" form={"#{@id}-form"} class="dk-dialog-btn btn">{gettext("Schedule")}</button>
      </:actions>
    </DocDialog.frame>
    """
  end

  attr :row, :map, required: true
  attr :cancel?, :boolean, default: true
  attr :zone, :string, default: nil

  @doc "The header's line while a schedule is pending, and its Cancel schedule."
  def pending_line(assigns) do
    at = local(assigns.row.publish_at, assigns.zone || "Etc/UTC")

    assigns =
      assign(assigns,
        date: Calendar.strftime(at, "%Y-%m-%d"),
        time: Calendar.strftime(at, "%H:%M")
      )

    ~H"""
    <p class="dk-note" role="status" data-desk-schedule-pending style="display: flex; align-items: center; gap: 8px">
      <span style="flex: 1 1 auto">{gettext("Publishes %{date} %{time}", date: @date, time: @time)}</span>
      <button :if={@cancel?} type="button" class="btn btn-sm" phx-click="desk-schedule-cancel" data-desk-schedule-cancel>
        {gettext("Cancel schedule")}
      </button>
    </p>
    """
  end
end
