defmodule BarkparkWeb.Studio.Desk.SchedulePublish do
  @moduledoc """
  Scheduled publishing in the desk (Sanity's "Schedule draft for
  publishing"): the document menu's "Schedule publish…", its dialog, and,
  while a schedule is pending, the header's line "Publishes <date> <time>"
  with Cancel schedule.

  The job publishes only the revision that was approved
  (`ScheduledPublishes.run/1`), so the line promises a time only while the
  stored draft is that revision. Once it is not (any save, also one that puts
  the old words back), the line says the draft must be approved again, and
  opens the same dialog and review for it. The new approval takes the old
  schedule's place; nothing is approved on its own.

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
  pending schedule and the stored draft's revision. They are read again when
  the document, or whether it has a draft, changed (a schedule that ran
  published it), and, while a schedule is pending, when a save of the document
  is seen, this page's or another's. Typing that is not saved reads nothing.
  `heard/2` reads them when someone else scheduled or cancelled.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.PublishApproval
  alias Barkpark.Content.ScheduledPublishes
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.Studio.Desk.DocDialog
  alias BarkparkWeb.Studio.StudioLive.Handlers.History
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle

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

  defp offered?(assigns), do: pending(assigns) == nil and may_schedule?(assigns)

  @doc "Whether this seat may approve and schedule a publish."
  def may_schedule?(assigns),
    do:
      Caps.write_capable?(assigns, assigns[:caps] || %{}) and
        assigns[:desk_publish?] != false

  @doc "The open document's pending schedule, nil when none."
  def pending(assigns), do: if(standing(assigns), do: assigns.desk_schedule.row)

  @doc "The time the pending schedule was set to, nil when none."
  def planned_at(assigns), do: if(row = pending(assigns), do: row.publish_at)

  @doc """
  What the pending schedule will do, by the job's own rule: `:holds` (the
  stored draft is the approved one), `:changed` (it is not, or was never
  approved: it must be approved again) or `:no_draft`. Nil when none is
  pending, or when its time has come and the draft is gone: it ran.
  """
  def standing(%{desk_schedule: %{row: %{} = row, draft: draft}}) do
    cond do
      is_nil(draft) -> if(future(row.publish_at) == :ok, do: :no_draft)
      holds?(row, draft) -> :holds
      true -> :changed
    end
  end

  def standing(_assigns), do: nil

  defp holds?(row, draft),
    do: is_binary(row.approval_digest) and row.draft_rev in [nil, draft]

  @doc "Whether the dialog is open."
  def open?(%{desk_schedule: %{open: open}}), do: open
  def open?(_assigns), do: false

  @doc "Close the dialog while keeping any pending schedule."
  def close(%{assigns: %{desk_schedule: %{open: true}}} = socket),
    do: update_state(socket, open: false, error: nil)

  def close(socket), do: socket

  @doc """
  Reads the pending schedule and the stored draft's revision again when the
  open document changed, or, with one pending, when the document was saved.
  """
  def follow(socket) do
    key = key(socket.assigns)
    seen = seen(socket.assigns)

    case socket.assigns[:desk_schedule] do
      %{key: ^key, seen: ^seen} ->
        socket

      %{key: ^key, row: nil} ->
        update_state(socket, seen: seen)

      %{key: ^key} ->
        socket |> update_state(seen: seen) |> refresh()

      _ ->
        state = %{key: key, seen: seen, open: false, error: nil}
        assign(socket, :desk_schedule, Map.merge(state, read(key, socket)))
    end
  end

  @doc """
  A message about the open document: someone else scheduled its publish,
  cancelled it, or it ended without publishing. No save says so.
  """
  def heard(%{assigns: %{desk_schedule: %{key: _}}} = socket, %{mutation: kind, sender: sender})
      when kind in ~w(schedule unschedule) and sender != self(),
      do: refresh(socket)

  def heard(socket, _msg), do: socket

  defp key(%{editor_doc: %{doc_id: id}, editor_type: type, dataset: dataset} = assigns)
       when is_binary(id) and is_binary(type) and is_binary(dataset),
       do: {dataset, type, Content.published_id(id), assigns[:editor_is_draft] == true}

  defp key(_assigns), do: nil

  # The revisions the page has seen, to tell that the document was saved: its
  # own row or another editor's last save, and a paper's own.
  defp seen(%{editor_doc: %{}} = assigns),
    do: {History.seen_rev(assigns), Map.get(Lifecycle.seen_doc(assigns) || %{}, :rev)}

  defp seen(_assigns), do: nil

  defp refresh(%{assigns: %{desk_schedule: %{key: key}}} = socket),
    do: update_state(socket, read(key, socket))

  # The pending schedule, and the revision the store holds of its draft, which
  # is what the job compares. The shared layer can hold more than one
  # schedule for a document: the one that will publish is the one shown.
  defp read(nil, _socket), do: %{row: nil, draft: nil}

  defp read({dataset, type, id, _draft?}, socket) do
    scope = ScopeHelpers.scope_opts(socket)
    filters = %{"id" => id, "type" => type, "status" => "scheduled", "limit" => 20}

    case ScheduledPublishes.list_page(dataset, filters, scope).rows do
      [] ->
        %{row: nil, draft: nil}

      [first | _] = rows ->
        draft = draft_rev(id, type, dataset, scope)
        %{row: Enum.find(rows, first, &holds?(&1, draft)), draft: draft}
    end
  end

  defp draft_rev(id, type, dataset, scope) do
    case Content.get_document(Content.draft_id(id), type, dataset, scope) do
      {:ok, %{rev: rev}} -> rev
      _ -> nil
    end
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
      %{key: {dataset, _, _, _}, row: %{id: schedule_id}} ->
        case ScheduledPublishes.cancel(schedule_id, dataset, ScopeHelpers.scope_opts(socket)) do
          {:ok, _row} ->
            {:noreply, refresh(socket)}

          {:error, _reason} ->
            {:noreply,
             socket
             |> refresh()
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
    with %{key: {dataset, ^type, ^id, _} = key} <- socket.assigns[:desk_schedule],
         opts = PublishReview.opts(socket, id, ScopeHelpers.scope_opts(socket)),
         :ok <- make_room(read(key, socket), at, opts),
         {:ok, row} <- ScheduledPublishes.schedule(type, id, dataset, at, opts) do
      {:noreply, update_state(socket, row: row, draft: row.draft_rev, open: false, error: nil)}
    else
      {:error, reason} ->
        {:noreply, socket |> refresh() |> update_state(open: true, error: refusal(reason))}

      _ ->
        {:noreply, socket}
    end
  end

  # A schedule whose draft changed never publishes, but holds the document's
  # one pending place. It is cancelled only once the new time and approval are
  # good, so a refused one leaves it. One that still holds is never replaced:
  # `schedule/5` answers that the document has one.
  defp make_room(%{row: row} = stored, at, opts) do
    if standing(%{desk_schedule: stored}) == :changed do
      with :ok <- future(at),
           {:ok, draft} <-
             Content.get_document(Content.draft_id(row.doc_id), row.type, row.dataset, opts),
           {:ok, _digest} <- PublishApproval.schedule(draft, opts),
           {:ok, _row} <- ScheduledPublishes.cancel(row.id, row.dataset, opts),
           do: :ok
    else
      :ok
    end
  end

  @empty %{key: nil, seen: nil, row: nil, draft: nil, open: false, error: nil}

  defp update_state(socket, changes) do
    state = socket.assigns[:desk_schedule] || @empty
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
  attr :at, :any, default: nil

  @doc """
  The dialog: a date and a time, in the workspace's zone. `at` is the time of
  the schedule to approve again, offered while it is still to come.
  """
  def dialog(assigns) do
    zone = assigns.zone || "Etc/UTC"
    now = DateTime.utc_now()

    # Added in UTC: the default database knows no other zone.
    assigns =
      assign(assigns,
        zone: zone,
        min: now |> local(zone) |> Calendar.strftime("%Y-%m-%dT%H:%M"),
        value: offered_time(assigns.at, now, zone)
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

  defp offered_time(at, now, zone) do
    if at && DateTime.compare(at, now) == :gt,
      do: at |> local(zone) |> Calendar.strftime("%Y-%m-%dT%H:%M"),
      else: now |> DateTime.add(3600) |> local(zone) |> Calendar.strftime("%Y-%m-%dT%H:00")
  end

  attr :row, :map, required: true
  attr :standing, :atom, default: :holds, values: [:holds, :changed, :no_draft]
  attr :approve?, :boolean, default: false
  attr :cancel?, :boolean, default: true
  attr :zone, :string, default: nil

  @doc """
  The header's line while a schedule is pending, and its Cancel schedule. It
  names the time only while the schedule will publish (`standing/1`). A
  changed draft can be scheduled and approved again from it, by a seat that may.
  """
  def pending_line(assigns) do
    at = local(assigns.row.publish_at, assigns.zone || "Etc/UTC")

    assigns =
      assign(assigns,
        date: Calendar.strftime(at, "%Y-%m-%d"),
        time: Calendar.strftime(at, "%H:%M")
      )

    ~H"""
    <p class="dk-note" role="status" data-desk-schedule-pending style="display: flex; align-items: center; gap: 8px">
      <span style="flex: 1 1 auto">
        <%= case @standing do %>
          <% :holds -> %>
            {gettext("Publishes %{date} %{time}", date: @date, time: @time)}
          <% :changed -> %>
            {gettext("The draft changed and must be approved again to be published.")}
          <% :no_draft -> %>
            {gettext("There is no draft to publish.")}
        <% end %>
      </span>
      <button
        :if={@standing == :changed and @approve?}
        type="button"
        class="btn btn-sm"
        phx-click="desk-schedule-open"
        data-desk-schedule-again
      >
        {gettext("Schedule publish…")}
      </button>
      <button :if={@cancel?} type="button" class="btn btn-sm" phx-click="desk-schedule-cancel" data-desk-schedule-cancel>
        {gettext("Cancel schedule")}
      </button>
    </p>
    """
  end
end
