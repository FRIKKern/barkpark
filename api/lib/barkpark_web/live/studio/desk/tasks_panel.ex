defmodule BarkparkWeb.Studio.Desk.TasksPanel do
  @moduledoc """
  The desk's Tasks sidebar, as the TanStack Studio's (`TasksPanel.tsx`, J66):
  the navbar's Tasks button opens it at the right under the navbar, and the
  phone drawer has the same button. Under 900 px it lies over the panes;
  under 600 px it takes the whole width.

  It opens on a list with two tabs (`Desk.TasksRead` says what each reads):

    * All: To Do open, Done folded, each the newest first.
    * Active Document: the tasks that link to the document open in the desk.

  A task's title opens its view: its status, description, deadline, worker,
  priority, criteria, and a link that opens the task in the desk to edit it.
  The view reads only. "Tasks" goes back to the list, and the previous and
  next buttons walk the list it was opened from.

  The focus never falls to the page: a task's view puts it on "Tasks", and
  going back puts it on the task's title in the list, unfolding Done when the
  task is done (or on the tab, when the task is not listed there). The previous and next buttons stay focusable at
  the ends (`aria-disabled`), so the focus stays on them.

  While open it is live, as TanStack's: a task saved elsewhere reads the list
  and the open task again (`refresh/0`, sent by `DeskLive`).

  The open state is `DeskLive`'s (`:desk_tasks_open?`), so the navbar's
  button shows `aria-pressed`; the list and the view are this component's.
  """
  use Phoenix.LiveComponent
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.CallerContext
  alias BarkparkWeb.LiveScope
  alias BarkparkWeb.Studio.Desk.Panes
  alias BarkparkWeb.Studio.Desk.Search
  alias BarkparkWeb.Studio.Desk.TaskCreate
  alias BarkparkWeb.Studio.Desk.TaskCreateForm
  alias BarkparkWeb.Studio.Desk.TaskStatus
  alias BarkparkWeb.Studio.Desk.TasksRead
  alias Phoenix.LiveView.JS

  @doc """
  Asks the open sidebar to read again: a task was saved elsewhere. Several
  changes in a burst are one read (`DeskLive` waits a moment first).
  """
  def refresh, do: send_update(__MODULE__, id: "dk-tasks", refresh: true)

  @doc "The navbar's Tasks button. Under 900 px it gives way to the drawer's."
  attr :open, :boolean, default: false
  attr :skin, :string, required: true

  def button(assigns) do
    ~H"""
    <button
      id="dk-tasks-btn"
      type="button"
      class="icon-btn tasks-btn"
      data-bp-theme={@skin}
      aria-label={gettext("Tasks")}
      data-tip={gettext("Tasks")}
      aria-pressed={to_string(@open)}
      aria-controls={@open && "dk-tasks"}
      phx-click="desk-tasks-toggle"
    >
      <BarkparkWeb.Icons.desk_icon name="checkmark-circle" size={21} />
    </button>
    """
  end

  @doc "The drawer's Tasks button: it closes the drawer and toggles the sidebar."
  def drawer_item(assigns) do
    ~H"""
    <button
      type="button"
      class="drawer-item drawer-tasks"
      aria-pressed="false"
      phx-click="desk-tasks-toggle"
      data-desk-drawer-pick
      data-desk-drawer-tasks
    >
      <span class="menu-icon-text">
        <BarkparkWeb.Icons.desk_icon name="checkmark-circle" size={21} />{gettext("Tasks")}
      </span>
    </button>
    """
  end

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> BarkparkWeb.Studio.ComponentReadMemo.attach()
     |> assign(
       tab: "all",
       task: nil,
       walk: [],
       back_to: nil,
       lists: %{},
       refusal: nil,
       create_form: nil,
       task_review: nil,
       create_error: nil,
       tag_names: []
     )}
  end

  # A task saved elsewhere (`DeskLive`, `refresh/0`): read the list and the
  # open task again. A refresh never moves the focus; a task that is gone
  # from the desk's scope goes back to the list.
  @impl true
  def update(%{refresh: true}, socket) do
    at_end? = socket.assigns.back_to == :done_end
    socket = socket |> assign(back_to: nil) |> reload()

    case socket.assigns.task do
      # Keep the same paragraph in the DOM without asking for focus again.
      nil when at_end? and socket.assigns.lists.done_more == 0 ->
        {:ok, assign(socket, back_to: :done_end)}

      nil ->
        {:ok, socket}

      %{doc_id: id} ->
        case read_task(socket, id) do
          nil -> {:ok, assign(socket, task: nil, back_to: :tab)}
          task -> {:ok, assign(socket, task: task)}
        end
    end
  end

  def update(assigns, socket) do
    target_moved? = Map.get(socket.assigns, :target, :unset) != assigns[:target]
    # A live patch to another dataset, workspace or project: the rows read
    # under the old one are not this desk's (task-5316f30cfdb0835b).
    scope_moved? = scope_moved?(socket.assigns, assigns)

    socket =
      assign(
        socket,
        Map.take(assigns, [
          :id,
          :dataset,
          :workspace_id,
          :project_id,
          :skin,
          :target,
          :base,
          :root,
          :write_authz,
          :caller_context,
          :writable?
        ])
      )
      |> assign(:perspective, assigns[:perspective] || :drafts)

    socket =
      cond do
        scope_moved? ->
          back_to = if socket.assigns.create_form, do: :tab

          socket
          |> close_create()
          |> assign(task: nil, walk: [], back_to: back_to, refusal: nil)
          |> load()

        socket.assigns.lists == %{} ->
          load(socket)

        target_moved? and socket.assigns.tab == "document" ->
          load(socket)

        true ->
          socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event("tab", %{"tab" => tab}, socket) when tab in ["all", "document"] do
    {:noreply, socket |> assign(tab: tab, task: nil, back_to: nil) |> load()}
  end

  def handle_event("more-done", _params, socket) do
    lists = socket.assigns.lists
    socket = load(socket, lists.done_pages + 1)

    seen = MapSet.new(lists.done, & &1.doc_id)
    first = Enum.find(socket.assigns.lists.done, &(&1.doc_id not in seen))

    # A title moved from To Do is already mounted. Focus it after the patch.
    target = if first, do: "dk-task-" <> first.doc_id, else: "dk-tasks-end"

    {:noreply,
     socket
     |> assign(back_to: if(first, do: nil, else: :done_end))
     |> push_event("desk:focus-done", %{id: target})}
  end

  # "Change status", in a row or in the task's view (`TaskStatus`).
  def handle_event("status", %{"id" => id}, socket) when is_binary(id) do
    %{assigns: assigns} = socket

    case TaskStatus.toggle(id, assigns[:write_authz], read_opts(socket)) do
      :ok ->
        socket = socket |> assign(refusal: nil) |> reload()

        case socket.assigns.task do
          %{doc_id: ^id} -> {:noreply, show(socket, id, socket.assigns.walk)}
          _ -> {:noreply, socket}
        end

      {:error, words} ->
        {:noreply, assign(socket, refusal: {id, words})}
    end
  end

  # "New task" and "Create new task" (`TaskCreateForm`).
  def handle_event("new", _params, socket) do
    tags =
      Barkpark.Content.TagRegistry.registered_names(socket.assigns.dataset,
        workspace_id: socket.assigns.workspace_id,
        project_id: socket.assigns[:project_id]
      )

    form = {scope_key(socket.assigns), Ecto.UUID.generate()}

    {:noreply,
     assign(socket,
       create_form: form,
       task_review: nil,
       create_error: nil,
       tag_names: tags,
       task: nil
     )}
  end

  def handle_event("discard", _params, socket) do
    {:noreply, socket |> close_create() |> assign(back_to: :tab) |> reload()}
  end

  def handle_event("create", %{"task" => params, "form_token" => token}, socket)
      when is_map(params) and is_binary(token) do
    %{assigns: assigns} = socket

    if assigns.create_form == {scope_key(assigns), token} do
      result = TaskCreate.review(params, assigns.dataset, assigns[:write_authz])

      case result do
        {:ok, pending} ->
          dialog = %{
            nonce: Ecto.UUID.generate(),
            reviews: [pending.review],
            event: "approve-task",
            pane: nil,
            identity: nil
          }

          {:noreply,
           assign(socket, task_review: %{pending: pending, dialog: dialog}, create_error: nil)}

        error ->
          created(socket, error)
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("create", _params, socket), do: {:noreply, socket}

  def handle_event("close-publish-review", _, socket),
    do: {:noreply, assign(socket, task_review: nil)}

  def handle_event("approve-task", %{"confirm_review" => nonce}, socket) do
    assigns = socket.assigns

    case assigns.task_review do
      %{pending: pending, dialog: %{nonce: ^nonce}} ->
        created(socket, TaskCreate.file(pending, assigns.dataset, assigns[:write_authz]))

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("open", %{"id" => id}, socket) when is_binary(id) do
    %{todo: todo, done: done} = socket.assigns.lists
    walk = Enum.map(todo ++ done, & &1.doc_id)
    {:noreply, show(socket, id, walk)}
  end

  def handle_event("walk", %{"to" => dir}, socket) when dir in ["prev", "next"] do
    %{walk: walk, task: task} = socket.assigns
    at = task && Enum.find_index(walk, &(&1 == task.doc_id))
    to = at && if(dir == "prev", do: at - 1, else: at + 1)

    if to && to >= 0 && to < length(walk),
      do: {:noreply, show(socket, Enum.at(walk, to), walk)},
      else: {:noreply, socket}
  end

  def handle_event("back", _params, socket) do
    back_to = if socket.assigns.task, do: socket.assigns.task.doc_id, else: :tab
    {:noreply, socket |> assign(task: nil, back_to: back_to) |> reload()}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp created(socket, result) do
    socket = assign(socket, task_review: nil)

    case result do
      {:ok, id} ->
        {:noreply, socket |> close_create() |> assign(tab: "all", back_to: id) |> load()}

      {:error, :title_required} ->
        {:noreply, assign(socket, create_error: gettext("Title is required"))}

      {:error, words} ->
        {:noreply, assign(socket, create_error: words)}
    end
  end

  defp close_create(socket),
    do: assign(socket, create_form: nil, task_review: nil, create_error: nil, tag_names: [])

  defp show(socket, id, walk) do
    case read_task(socket, id) do
      nil -> socket
      task -> assign(socket, task: task, walk: walk, refusal: keep_refusal(socket, id))
    end
  end

  defp keep_refusal(%{assigns: %{refusal: {id, _} = refusal}}, id), do: refusal
  defp keep_refusal(_socket, _id), do: nil

  defp reload(socket), do: load(socket, socket.assigns.lists.done_pages)

  defp load(socket, done_pages \\ 1) do
    lists =
      case seated_read_opts(socket) do
        {:ok, opts} ->
          TasksRead.list(socket.assigns.tab, Keyword.put(opts, :done_pages, done_pages))

        :error ->
          TasksRead.empty_list()
      end

    listed? = Enum.any?(lists.todo ++ lists.done, &(&1.doc_id == socket.assigns.back_to))

    back_to =
      if socket.assigns.back_to in [nil, :tab] or listed?, do: socket.assigns.back_to, else: :tab

    assign(socket, lists: lists, back_to: back_to)
  end

  defp read_task(socket, id) do
    case seated_read_opts(socket) do
      {:ok, opts} -> TasksRead.get(id, opts)
      :error -> nil
    end
  end

  defp seated_read_opts(socket) do
    with %{desk_seat_only?: true} = authz <- socket.assigns[:write_authz],
         {:ok, principal, {_, seat, caps, _}} <- LiveScope.workspace_read_seat(authz) do
      caller =
        case principal do
          %ApiToken{} = token ->
            %{CallerContext.from_token(token) | is_admin: caps.admin, roles: [seat.role]}

          user ->
            CallerContext.from_user(user.id,
              roles: [seat.role],
              is_admin: caps.admin,
              load_grants: false
            )
        end

      {:ok, Keyword.put(read_opts(socket), :caller_context, caller)}
    else
      _ -> :error
    end
  end

  @scope_keys [:workspace_id, :project_id, :dataset]

  # Only the keys this update carries can move.
  defp scope_moved?(had, given) do
    Enum.any?([:caller_context | @scope_keys], fn key ->
      Map.has_key?(given, key) and Map.get(had, key) != Map.fetch!(given, key)
    end)
  end

  defp scope_key(assigns), do: Map.take(assigns, @scope_keys)

  defp read_opts(socket) do
    [
      dataset: socket.assigns.dataset,
      workspace_id: socket.assigns.workspace_id,
      project_id: socket.assigns[:project_id],
      target: socket.assigns.target,
      caller_context: socket.assigns[:caller_context]
    ]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <aside id={@id} class="tasks-panel" data-bp-theme={@skin} aria-label={gettext("Tasks")} phx-hook="DeskTasks">
      <%= cond do %>
        <% @create_form -> %>
          <BarkparkWeb.Studio.PublishReview.dialog :if={@task_review} review={@task_review.dialog} target={@myself} />
          <TaskCreateForm.form
            token={elem(@create_form, 1)}
            tags={@tag_names}
            error={@create_error}
            myself={@myself}
          />
        <% @task -> %>
          <.task_view
            task={@task}
            walk={@walk}
            base={@base}
            root={@root}
            perspective={@perspective}
            refusal={@refusal}
            myself={@myself}
            writable?={@writable?}
          />
        <% true -> %>
          <.task_list
            tab={@tab}
            lists={@lists}
            target={@target}
            back_to={@back_to}
            refusal={@refusal}
            myself={@myself}
            writable?={@writable?}
          />
      <% end %>
    </aside>
    """
  end

  attr :tab, :string, required: true
  attr :lists, :map, required: true
  attr :target, :string, default: nil
  attr :back_to, :any, default: nil
  attr :refusal, :any, default: nil
  attr :myself, :any, required: true
  attr :writable?, :boolean, required: true

  defp task_list(assigns) do
    grouped? = Enum.all?(assigns.lists.todo, & &1.status)

    assigns =
      assign(assigns,
        empty?: assigns.lists.todo == [] and assigns.lists.done == [],
        grouped?: grouped?,
        todo_label: if(grouped?, do: gettext("To Do"), else: gettext("Tasks"))
      )

    ~H"""
    <header class="tasks-head">
      <h2>{gettext("Tasks")}</h2>
      <button type="button" class="btn-text tasks-new" phx-click="new" phx-target={@myself}>
        <BarkparkWeb.Icons.desk_icon name="add" size={21} />{gettext("New task")}
      </button>
    </header>
    <div class="tasks-tabs" role="tablist" aria-label={gettext("Tasks")}>
      <button
        :for={{id, label} <- tabs()}
        id={"dk-tasks-tab-" <> id}
        type="button"
        role="tab"
        aria-selected={to_string(@tab == id)}
        aria-controls="dk-tasks-body"
        phx-click="tab"
        phx-value-tab={id}
        phx-target={@myself}
        phx-mounted={@tab == id and @back_to == :tab && JS.focus()}
      >{label}</button>
    </div>
    <div id="dk-tasks-body" class="tasks-body" role="tabpanel" aria-labelledby={"dk-tasks-tab-" <> @tab}>
      <.refusal refusal={@refusal} />
      <div :if={@empty?} class="tasks-empty">
        <h3>{empty(@tab, @target) |> elem(0)}</h3>
        <p>{empty(@tab, @target) |> elem(1)}</p>
        <button type="button" class="btn-primary" phx-click="new" phx-target={@myself}>
          <BarkparkWeb.Icons.desk_icon name="add" size={21} />{gettext("Create new task")}
        </button>
      </div>
      <%= if !@empty? do %>
        <%!-- Open or folded is the reader's once drawn: a patch keeps it. --%>
        <details
          :if={@lists.todo != []}
          class="tasks-group"
          open
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary>{@todo_label}<BarkparkWeb.Icons.desk_icon name="chevron-down" size={21} /></summary>
          <ul class="tasks-list" aria-label={@todo_label}>
            <.row :for={task <- @lists.todo} task={task} back_to={@back_to} myself={@myself} writable?={@writable?} />
          </ul>
          <p :if={@lists.more > 0} class="tasks-more">
            <%= if @grouped? do %>
              {ngettext("1 more task to do is not shown", "%{count} more tasks to do are not shown", @lists.more)}
            <% else %>
              {ngettext("1 more task is not shown", "%{count} more tasks are not shown", @lists.more)}
            <% end %>
          </p>
        </details>
        <%!-- Folded, unless the task the view came back from is in it. --%>
        <details
          id="dk-tasks-done"
          class="tasks-group tasks-done"
          open={Enum.any?(@lists.done, &(&1.doc_id == @back_to))}
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary>{gettext("Done")}<BarkparkWeb.Icons.desk_icon name="chevron-down" size={21} /></summary>
          <ul class="tasks-list" aria-label={gettext("Done")}>
            <.row :for={task <- @lists.done} task={task} back_to={@back_to} myself={@myself} writable?={@writable?} />
          </ul>
          <p :if={@lists.done_more > 0} class="tasks-more">
            {ngettext("1 more task is not shown", "%{count} more tasks are not shown", @lists.done_more)}
            <button type="button" class="btn-text" phx-click="more-done" phx-target={@myself}>
              {gettext("Show more")}
            </button>
          </p>
        </details>
      <% end %>
      <p :if={@back_to == :done_end} id="dk-tasks-end" class="tasks-end" tabindex="-1">
        {gettext("No more completed tasks")}
      </p>
    </div>
    """
  end

  attr :task, :map, required: true
  attr :back_to, :any, default: nil
  attr :myself, :any, required: true
  attr :writable?, :boolean, required: true

  defp row(assigns) do
    ~H"""
    <li class="task-row" data-done={@task.status == "done"}>
      <.toggle :if={@task.status} task={@task} myself={@myself} writable?={@writable?} />
      <div class="task-text">
        <button
          id={"dk-task-" <> @task.doc_id}
          type="button"
          class="task-title"
          phx-click="open"
          phx-value-id={@task.doc_id}
          phx-target={@myself}
          phx-mounted={@back_to == @task.doc_id && JS.focus()}
        >{@task.title || @task.doc_id}</button>
        <span
          :if={@task.status not in [nil, "open", "done"] or @task.parent_title || @task.due_at}
          class="task-meta"
        >
          <span :if={@task.status not in [nil, "open", "done"]}>{status_label(@task.status)}</span>
          <span :if={@task.parent_title} class="task-meta-target">
            <BarkparkWeb.Icons.desk_icon name="document" size={21} />{@task.parent_title}
          </span>
          <span :if={@task.due_at}>{day(@task.due_at)}</span>
        </span>
      </div>
      <span :if={@task.worker} class="task-assignee" title={@task.worker}>
        <span aria-hidden="true">{initials(@task.worker)}</span>
        <span class="sr-only">{gettext("Worker: %{worker}", worker: @task.worker)}</span>
      </span>
    </li>
    """
  end

  attr :task, :map, required: true
  attr :walk, :list, required: true
  attr :base, :string, required: true
  attr :perspective, :atom, default: :drafts
  attr :root, :any, required: true
  attr :refusal, :any, default: nil
  attr :myself, :any, required: true
  attr :writable?, :boolean, required: true

  defp task_view(assigns) do
    at = Enum.find_index(assigns.walk, &(&1 == assigns.task.doc_id))

    assigns =
      assign(assigns, first?: at in [nil, 0], last?: is_nil(at) or at >= length(assigns.walk) - 1)

    ~H"""
    <header class="tasks-head">
      <nav class="tasks-crumbs" aria-label={gettext("Tasks")}>
        <button type="button" class="btn-text" phx-click="back" phx-target={@myself} phx-mounted={JS.focus()}>
          {gettext("Tasks")}
        </button>
        <span class="tasks-crumb-sep" aria-hidden="true"><BarkparkWeb.Icons.desk_icon name="chevron-right" size={21} /></span>
        <h2>{@task.title || @task.doc_id}</h2>
      </nav>
      <button
        type="button"
        class="icon-btn"
        aria-label={gettext("Go to previous task")}
        data-tip={gettext("Go to previous task")}
        aria-disabled={to_string(@first?)}
        phx-click="walk"
        phx-value-to="prev"
        phx-target={@myself}
      ><BarkparkWeb.Icons.desk_icon name="chevron-left" size={21} /></button>
      <button
        type="button"
        class="icon-btn"
        aria-label={gettext("Go to next task")}
        data-tip={gettext("Go to next task")}
        aria-disabled={to_string(@last?)}
        phx-click="walk"
        phx-value-to="next"
        phx-target={@myself}
      ><BarkparkWeb.Icons.desk_icon name="chevron-right" size={21} /></button>
    </header>
    <div class="tasks-body task-form">
      <div class="task-view-title" data-done={@task.status == "done"}>
        <.toggle :if={@task.status} task={@task} myself={@myself} writable?={@writable?} />
        <h3>{@task.title || @task.doc_id}</h3>
      </div>
      <.refusal refusal={@refusal} />
      <p :if={@task.description} class="task-description">{@task.description}</p>
      <dl class="task-facts">
        <dt :if={@task.status}>{gettext("Status")}</dt>
        <dd :if={@task.status}>{status_label(@task.status)}</dd>
        <%= if @task.due_at do %><dt>{gettext("Deadline")}</dt><dd>{day(@task.due_at)}</dd><% end %>
        <%= if @task.worker do %><dt>{gettext("Worker")}</dt><dd>{@task.worker}</dd><% end %>
        <%= if is_integer(@task.priority) do %><dt>{gettext("Priority")}</dt><dd>{@task.priority}</dd><% end %>
        <%= if @task.criteria do %>
          <dt>{gettext("Criteria")}</dt>
          <dd>{gettext("%{met} of %{total} met", met: @task.criteria.met, total: @task.criteria.total)}</dd>
        <% end %>
        <dt>{gettext("Task id")}</dt>
        <dd><code>{@task.doc_id}</code></dd>
      </dl>
      <.link
        patch={@base |> Search.href(@root, %{type: "task", id: @task.doc_id}) |> Panes.keep_perspective(@perspective)}
        class="task-open"
      >
        {gettext("Open the task to edit it")}
      </.link>
    </div>
    """
  end

  attr :task, :map, required: true
  attr :myself, :any, required: true
  attr :writable?, :boolean, required: true

  # TanStack's StatusToggle: an empty circle while not done, a check when done.
  defp toggle(assigns) do
    ~H"""
    <button
      type="button"
      class="task-status task-state"
      disabled={!@writable?}
      role="checkbox"
      aria-checked={to_string(@task.status == "done")}
      aria-label={gettext("Change status")}
      data-tip={gettext("Change status")}
      phx-click="status"
      phx-value-id={@task.doc_id}
      phx-target={@myself}
    >
      <BarkparkWeb.Icons.desk_icon :if={@task.status == "done"} name="checkmark-circle" size={21} />
      <span :if={@task.status != "done"} class="task-unchecked"></span>
    </button>
    """
  end

  attr :refusal, :any, default: nil

  # A verb's refusal, in the API's words (`TaskStatus`).
  defp refusal(assigns) do
    ~H"""
    <p :if={@refusal} class="task-refusal" role="alert">{elem(@refusal, 1)}</p>
    """
  end

  defp tabs, do: [{"all", gettext("All")}, {"document", gettext("Active Document")}]

  defp empty("document", nil),
    do:
      {gettext("Open a document to see its task"),
       gettext("Tasks on your active document will be shown here.")}

  defp empty("document", _id),
    do:
      {gettext("This document doesn't have any tasks yet"),
       gettext("Once a document has connected tasks, they will be shown here.")}

  defp empty(_all, _id),
    do: {gettext("No tasks"), gettext("Tasks in this workspace and dataset will be shown here.")}

  @doc "A status as the sidebar names it."
  def status_label("open"), do: pgettext("task status", "Open")
  def status_label("in_progress"), do: gettext("In progress")
  def status_label("blocked"), do: gettext("Blocked")
  def status_label("done"), do: gettext("Done")
  def status_label("cancelled"), do: gettext("Cancelled")
  def status_label("considering"), do: gettext("Considering")
  def status_label("researching"), do: gettext("Researching")
  def status_label(other), do: other

  # The date of a deadline, as the API stores it (ISO 8601): no clock time.
  defp day(<<date::binary-size(10), _::binary>>), do: date
  defp day(other), do: other

  defp initials(worker) do
    worker
    |> String.split(~r/[^[:alnum:]]+/u, trim: true)
    |> Enum.take(2)
    |> Enum.map_join(&String.first/1)
    |> String.upcase()
    |> case do
      "" -> "?"
      text -> text
    end
  end
end
