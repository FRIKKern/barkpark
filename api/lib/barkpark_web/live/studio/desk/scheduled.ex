defmodule BarkparkWeb.Studio.Desk.Scheduled do
  @moduledoc """
  The desk's Scheduled view, at `…/studio/_desk/_tools/scheduled`: the
  dataset's pending and paused scheduled publishes, soonest first, with each
  document's title and type, the time in the workspace's time zone and who
  scheduled it. A row opens its document. An editor who may write sees
  Pause, Resume and Cancel; the row then shows its new state.

  The rows are `Barkpark.Content.ScheduledPublishes.list_page/3`, one page of
  at most 100 at a time (Load more reads the next), in the desk's own scope,
  so another workspace's or another dataset's schedule never shows. As the
  schedule API does for a signed-in person, a row shows only when its draft
  can be read. An action runs only on a row the view listed, and
  `ScheduledPublishes` checks its id against the dataset and the scope again.

  The list reads again shortly after a change in the dataset (a publish ran,
  a schedule moved), once for a burst.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Accounts.User
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, ScheduledPublishes}
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.Search

  @page 100
  @statuses ["scheduled", "paused"]

  @doc "The first page of the dataset's pending and paused schedules."
  def load(socket) do
    page = read(socket.assigns, 0)
    assign(socket, desk_sched: %{rows: page.rows, next: page.next, refresh: nil})
  end

  @doc "Read again shortly after a change in the dataset, once for a burst."
  def changed(%{assigns: %{desk_tool: :scheduled, desk_sched: %{refresh: nil} = s}} = socket) do
    timer = Process.send_after(self(), :desk_sched_refresh, 150)
    assign(socket, :desk_sched, %{s | refresh: timer})
  end

  def changed(socket), do: socket

  @doc "The timer `changed/1` set ran out."
  def refresh(%{assigns: %{desk_tool: :scheduled}} = socket), do: load(socket)
  def refresh(socket), do: socket

  def handle_event("desk-sched-more", _params, socket) do
    case socket.assigns[:desk_sched] do
      %{next: next} = s when is_integer(next) ->
        page = read(socket.assigns, next)
        {:noreply, assign(socket, :desk_sched, %{s | rows: s.rows ++ page.rows, next: page.next})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("desk-sched-" <> action, %{"id" => id}, socket)
      when action in ["pause", "resume", "cancel"] and is_binary(id) do
    rows = (socket.assigns[:desk_sched] || %{rows: []}).rows

    cond do
      not Caps.write_capable_now?(socket.assigns) ->
        {:noreply, put_flash(socket, :error, gettext("You don't have access to do that."))}

      not Enum.any?(rows, &(&1.id == id)) ->
        {:noreply, socket}

      true ->
        case run(action, id, socket.assigns) do
          {:ok, row} -> {:noreply, update_row(socket, row)}
          {:error, reason} -> {:noreply, put_flash(socket, :error, refusal(reason))}
        end
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp run("pause", id, a), do: ScheduledPublishes.pause(id, a.dataset, a.scope)
  defp run("resume", id, a), do: ScheduledPublishes.resume(id, a.dataset, nil, a.scope)
  defp run("cancel", id, a), do: ScheduledPublishes.cancel(id, a.dataset, a.scope)

  defp update_row(socket, row) do
    rows =
      Enum.map(socket.assigns.desk_sched.rows, fn r ->
        if r.id == row.id, do: %{r | status: row.status, at: row.publish_at}, else: r
      end)

    assign(socket, :desk_sched, %{socket.assigns.desk_sched | rows: rows})
  end

  defp refusal({:schedule_invalid, _}),
    do: gettext("Its time has passed. Cancel it and schedule the document again.")

  defp refusal(_), do: gettext("The schedule could not be changed.")

  # One page of `list_page/3`, the rows whose document this caller may read.
  defp read(assigns, offset) do
    opts = assigns.scope

    page =
      ScheduledPublishes.list_page(
        assigns.dataset,
        %{"status" => @statuses, "limit" => @page, "offset" => offset},
        opts
      )

    user? = match?(%CallerContext{principal_type: :user}, Keyword.get(opts, :caller_context))
    names = names(page.rows)
    zone = Tenancy.workspace_time_zone(assigns[:current_workspace]) || "Etc/UTC"
    root = assigns.desk.root

    rows =
      for row <- page.rows,
          doc <- [doc(row, assigns.dataset, opts, user?)],
          doc != :hidden do
        %{
          id: row.id,
          doc_id: row.doc_id,
          type: row.type,
          title: title(doc, row),
          status: row.status,
          at: row.publish_at,
          zone: zone,
          by: Map.get(names, row.principal_id) || gettext("Someone"),
          href: Search.href(assigns.base, root, %{type: row.type, id: row.doc_id})
        }
      end

    %{rows: rows, next: page.next_offset}
  end

  # The draft, as the schedule API reads it; a signed-in person sees no row
  # whose draft they cannot read. A token falls back to the published copy.
  defp doc(row, dataset, opts, user?) do
    case Content.get_document(Content.draft_id(row.doc_id), row.type, dataset, opts) do
      {:ok, doc} ->
        doc

      _ when user? ->
        :hidden

      _ ->
        case Content.get_document(row.doc_id, row.type, dataset, opts) do
          {:ok, doc} -> doc
          _ -> nil
        end
    end
  end

  defp title(%{title: title}, _row) when is_binary(title) and title != "", do: title
  defp title(_doc, row), do: row.doc_id

  # Who scheduled each row: a person's display name, a token's name.
  defp names(rows) do
    users = for r <- rows, r.principal_type == "user", uniq: true, do: r.principal_id
    tokens = for r <- rows, r.principal_type == "api_token", uniq: true, do: r.principal_id

    people =
      if users == [],
        do: [],
        else: Repo.all(from u in User, where: u.id in ^users, select: {u.id, u.display_name})

    keys =
      if tokens == [],
        do: [],
        else:
          Repo.all(
            from t in ApiToken, where: t.id in ^tokens, select: {t.id, coalesce(t.name, t.label)}
          )

    for {id, name} <- people ++ keys, is_binary(name) and name != "", into: %{}, do: {id, name}
  end

  attr :sched, :map, required: true
  attr :can_change?, :boolean, default: false

  @doc "The Scheduled view: the rows, or a word that there are none."
  def list(assigns) do
    ~H"""
    <section id="dk-scheduled" class="dk-scheduled" aria-labelledby="dk-scheduled-title">
      <h2 id="dk-scheduled-title">{gettext("Scheduled")}</h2>
      <p :if={@sched.rows == []} class="dk-scheduled-empty">
        {gettext("Nothing is scheduled to publish in this dataset.")}
      </p>
      <ul :if={@sched.rows != []} class="dk-scheduled-rows">
        <li :for={row <- @sched.rows} id={"dk-sched-" <> row.id} data-status={row.status}>
          <.link patch={row.href} class="dk-sched-doc">
            <span class="dk-sched-title">{row.title}</span>
            <span class="dk-sched-type">{row.type}</span>
          </.link>
          <time datetime={DateTime.to_iso8601(row.at)}>{local_time(row.at, row.zone)}</time>
          <span class="dk-sched-by">{row.by}</span>
          <span class="dk-sched-status">{status(row.status)}</span>
          <span :if={@can_change?} class="dk-sched-actions">
            <button :if={row.status == "scheduled"} type="button" phx-click="desk-sched-pause" phx-value-id={row.id}>
              {gettext("Pause")}
            </button>
            <button :if={row.status == "paused"} type="button" phx-click="desk-sched-resume" phx-value-id={row.id}>
              {gettext("Resume")}
            </button>
            <button :if={row.status in ["scheduled", "paused"]} type="button" phx-click="desk-sched-cancel" phx-value-id={row.id}>
              {gettext("Cancel")}
            </button>
          </span>
        </li>
      </ul>
      <button :if={@sched.next} type="button" class="dk-sched-more" phx-click="desk-sched-more">
        {gettext("Load more")}
      </button>
    </section>
    """
  end

  @doc "True when this socket may change a schedule: the schedule API's write check."
  def can_change?(assigns), do: Caps.write_capable_now?(assigns)

  defp local_time(at, zone) do
    local =
      case DateTime.shift_zone(at, zone, Tz.TimeZoneDatabase) do
        {:ok, local} -> local
        {:error, _} -> at
      end

    Calendar.strftime(local, "%Y-%m-%d %H:%M %Z")
  end

  defp status("scheduled"), do: gettext("Scheduled")
  defp status("paused"), do: gettext("Paused")
  defp status("cancelled"), do: gettext("Cancelled")
  defp status("published"), do: gettext("Published")
  defp status(other), do: other
end
