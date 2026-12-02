defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Sanity's "Schedule draft for publishing", in the desk: "Schedule
  publish…" in the document menu, right after Publish and only where it is;
  its dialog, a date and a time in the workspace's time zone; and, while a
  schedule is pending, "Publishes <date> <time>" under the header, with
  Cancel schedule.

  The writes are `ScheduledPublishes.schedule/5` and `cancel/3` as the
  editor (`ScopeHelpers.scope_opts/1`), so the schedule API's checks run:
  someone to publish as, a time in the future, a readable draft, one pending
  schedule per document. `Caps` classes the events as publish-side, so the
  page's gate refuses them to a seat that may not publish.

  `desk_schedule` is the pending row and whether this seat may schedule,
  read when the document, its draft or the seat changes, never per render.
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

  @doc """
  Keeps `desk_schedule` in step with the open document. The dialog belongs
  to the document and draft it was opened for: it closes when they change.
  """
  def follow(socket) do
    case {key(socket.assigns), socket.assigns[:desk_schedule]} do
      {key, %{key: key}} ->
        socket

      {key, _} ->
        socket
        |> assign(:desk_schedule, key && read(socket, key))
        |> assign(show_schedule: false, schedule_error: nil)
    end
  end

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset) do
    draft? = assigns[:editor_is_draft] == true
    {dataset, type, Content.published_id(id), draft?, assigns[:caps]}
  end

  defp key(_assigns), do: nil

  defp read(socket, {dataset, type, id, _draft?, _caps} = key) do
    filters = %{"id" => id, "type" => type, "limit" => 1}
    rows = ScheduledPublishes.list(dataset, filters, ScopeHelpers.scope_opts(socket))
    %{key: key, row: List.first(rows), can?: may_schedule?(socket.assigns)}
  end

  # `Caps.gate/3`'s `:publish` tier: a seat that may write and is not draft-only.
  defp may_schedule?(assigns),
    do: Caps.write_capable?(assigns, assigns[:caps] || %{}) and not Caps.publish_refused?(assigns)

  @doc "The menu's items, with Schedule publish… after Publish where it is offered."
  def with_item(items, assigns) do
    if offered?(assigns) do
      Enum.flat_map(items, fn
        %{name: "publish"} = publish -> [publish, item()]
        item -> [item]
      end)
    else
      items
    end
  end

  defp item do
    %{label: gettext("Schedule publish…"), name: "schedule-publish", event: "schedule-publish"}
  end

  # A draft, a seat that may schedule, and no schedule pending.
  defp offered?(assigns) do
    key = key(assigns)

    assigns[:editor_is_draft] == true and key != nil and
      match?(%{key: ^key, can?: true, row: nil}, assigns[:desk_schedule])
  end

  @doc """
  Answers the page's schedule events (`EditorHost`). The confirm and Cancel
  schedule name the document they were drawn for (`PostIdentity`).
  """
  def handle("schedule-publish", _params, socket) do
    if offered?(socket.assigns),
      do: {:noreply, assign(socket, show_schedule: true, schedule_error: nil)},
      else: {:noreply, socket}
  end

  def handle("schedule-publish-close", _params, socket),
    do: {:noreply, assign(socket, show_schedule: false, schedule_error: nil)}

  def handle("schedule-publish-confirm", params, socket),
    do: PostIdentity.pressed(params, socket, &confirm/2)

  def handle("schedule-publish-cancel", params, socket),
    do: PostIdentity.pressed_in(params, socket, &cancel/1)

  defp confirm(params, %{assigns: assigns} = socket) do
    with true <- offered?(assigns),
         {:ok, at} <- publish_at(params, zone(assigns)),
         id = Content.published_id(assigns.editor_doc.doc_id),
         opts = ScopeHelpers.scope_opts(socket),
         {:ok, row} <-
           ScheduledPublishes.schedule(assigns.editor_type, id, assigns.dataset, at, opts) do
      {:noreply,
       socket
       |> assign(show_schedule: false, schedule_error: nil)
       |> assign(:desk_schedule, %{assigns.desk_schedule | row: row})}
    else
      false ->
        {:noreply, assign(socket, show_schedule: false)}

      # Set elsewhere since this page read it: the header shows that one.
      {:error, :schedule_exists} ->
        {:noreply, reread(socket)}

      {:error, reason} ->
        {:noreply, assign(socket, :schedule_error, message(reason))}
    end
  end

  defp cancel(socket) do
    with %{row: %{id: id}} = shown <- socket.assigns[:desk_schedule],
         opts = ScopeHelpers.scope_opts(socket),
         {:ok, _row} <- ScheduledPublishes.cancel(id, socket.assigns.dataset, opts) do
      {:noreply, assign(socket, :desk_schedule, %{shown | row: nil})}
    else
      {:error, _refused} ->
        {:noreply,
         socket
         |> reread()
         |> Phoenix.LiveView.put_flash(:error, gettext("The schedule could not be cancelled."))}

      _none_shown ->
        {:noreply, socket}
    end
  end

  defp reread(socket), do: socket |> assign(:desk_schedule, nil) |> follow()

  defp message(:bad_time), do: gettext("Pick a time in the future.")
  defp message({:schedule_invalid, _}), do: gettext("Pick a time in the future.")

  defp message(_reason), do: gettext("The publish could not be scheduled. Try again.")

  @doc """
  The dialog's date and time, read in `zone`, as a UTC instant. A local time
  that happens twice (clocks back) is the first; one that never happens
  (clocks forward) is the first after the gap. A zone the database does not
  know reads UTC.
  """
  def publish_at(%{"date" => date, "time" => time}, zone)
      when is_binary(date) and is_binary(time) do
    with {:ok, day} <- Date.from_iso8601(date),
         {:ok, clock} <- Time.from_iso8601(seconds(time)),
         {:ok, naive} <- NaiveDateTime.new(day, clock),
         {:ok, local} <- local(naive, zone) do
      DateTime.shift_zone(local, "Etc/UTC", @tzdb)
    else
      _ -> {:error, :bad_time}
    end
  end

  def publish_at(_params, _zone), do: {:error, :bad_time}

  # A time input sends "HH:MM".
  defp seconds(<<_::binary-size(2), ":", _::binary-size(2)>> = time), do: time <> ":00"
  defp seconds(time), do: time

  defp local(naive, zone) do
    case DateTime.from_naive(naive, zone, @tzdb) do
      {:ok, at} -> {:ok, at}
      {:ambiguous, first, _second} -> {:ok, first}
      {:gap, _before, after_gap} -> {:ok, after_gap}
      {:error, _} -> DateTime.from_naive(naive, "Etc/UTC")
    end
  end

  @doc "The workspace's time zone, UTC when it has none."
  def zone(assigns),
    do: Barkpark.Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"

  # `at` in `zone`: its date and its time, as the dialog asks for them.
  defp local_parts(%DateTime{} = at, zone) do
    local =
      case DateTime.shift_zone(at, zone, @tzdb) do
        {:ok, local} -> local
        {:error, _} -> at
      end

    {Calendar.strftime(local, "%Y-%m-%d"), Calendar.strftime(local, "%H:%M")}
  end

  attr :schedule, :any, required: true, doc: "`desk_schedule`"
  attr :zone, :string, required: true
  attr :doc, :string, default: nil, doc: "the open document's `PostIdentity` value"

  @doc "The line under the header while a schedule is pending."
  def pending(assigns) do
    assigns =
      case assigns.schedule do
        %{row: %{publish_at: at}} -> assign(assigns, :at, local_parts(at, assigns.zone))
        _ -> assign(assigns, :at, nil)
      end

    ~H"""
    <p :if={@at} class="dk-note dk-schedule" role="status" data-desk-schedule>
      <BarkparkWeb.Icons.desk_icon name="clock" size={21} />
      <span>{gettext("Publishes %{date} %{time}", date: elem(@at, 0), time: elem(@at, 1))}</span>
      <button
        :if={@schedule.can?}
        type="button"
        class="btn"
        phx-click="schedule-publish-cancel"
        phx-value-_bp_doc={@doc}
        data-desk-schedule-cancel
      >
        {gettext("Cancel schedule")}
      </button>
    </p>
    """
  end

  attr :id, :string, required: true
  attr :zone, :string, required: true
  attr :error, :string, default: nil
  attr :doc, :string, default: nil, doc: "the open document's `PostIdentity` value"

  @doc "The dialog: a date and a time in the workspace's time zone, an hour ahead to start."
  def dialog(assigns) do
    start = DateTime.utc_now() |> DateTime.add(3600) |> Map.merge(%{minute: 0, second: 0})
    assigns = assign(assigns, :start, local_parts(start, assigns.zone))

    ~H"""
    <DocDialog.frame
      id={@id}
      title={gettext("Schedule publish")}
      close="schedule-publish-close"
      name="schedule-publish"
    >
      <form id={"#{@id}-form"} phx-submit="schedule-publish-confirm" class="dk-schedule-form">
        <input type="hidden" name="_bp_doc" value={@doc} />
        <label>
          <span>{gettext("Date")}</span>
          <input type="date" name="date" value={elem(@start, 0)} required />
        </label>
        <label>
          <span>{gettext("Time")}</span>
          <input type="time" name="time" value={elem(@start, 1)} required />
        </label>
        <p>{gettext("Time zone: %{zone}", zone: @zone)}</p>
        <p :if={@error} role="alert" data-desk-schedule-error>{@error}</p>
      </form>
      <:actions>
        <button
          type="button"
          class="dk-dialog-btn"
          phx-click="schedule-publish-close"
          data-modal-focus
        >
          {gettext("Cancel")}
        </button>
        <button
          type="submit"
          form={"#{@id}-form"}
          class="dk-dialog-btn"
          data-desk-schedule-confirm
        >
          {gettext("Schedule")}
        </button>
      </:actions>
    </DocDialog.frame>
    <style>
      .dk .dk-schedule-form label { display: flex; align-items: center; gap: 8px; }
      .dk .dk-schedule-form label { margin: 0 0 8px; }
      .dk .dk-schedule-form label span { flex: 0 0 48px; color: var(--dk-muted); }
      .dk .dk-schedule-form input { font: inherit; color: var(--dk-fg); }
      .dk .dk-schedule-form input { background: var(--dk-bg); }
    </style>
    """
  end
end
