defmodule BarkparkWeb.Studio.Desk.TasksRead do
  @moduledoc """
  The reads behind the desk's Tasks sidebar (`Desk.TasksPanel`): whether the
  sidebar is offered at all, the two lists, and one task.

  ## When it is offered

  Only on a desk with a workspace, and only while the Tasks plugin is on for
  that workspace. The plugin check is `PaperTaskSeam.resolver/1`, the same
  answer the Studio's paper editor and chat use, so the desk cannot disagree
  with them. Workspace readers can open the sidebar.

  ## What it reads

  The rows the plugin's own Tasks list reads (`ListQuery.scoped_rows/2`): task
  documents in the desk's dataset, held to the desk's workspace and project
  as `/v1/tasks` holds them (`Scope.scope_to_workspace/3`, so a row with no
  project is not listed), draft twins collapsed. Every read needs a workspace
  id and a project id; there is no read across workspaces or projects. Fields go through the board's fail-closed predicate
  (`Board.field_visibility_gate/2`), so a field the workspace's own task schema keeps private
  is left out here as it is on the board.

  The views, against TanStack's (`TasksPanel.tsx`):

    * All: every task, To Do and Done. Barkpark's analogue of a plain list.
    * Active Document: the tasks that link to the document open in the desk,
      through their linked papers, their design paper, or their parent.

  TanStack's Assigned and Subscribed are left out. A Barkpark task's assignee
  is a worker id, not a desk user, and a task has no subscriber list.
  """

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Barkpark.Content.Document
  alias Barkpark.Content.DraftId
  alias Barkpark.Plugins.Tasks.Web.ListQuery
  alias Barkpark.Repo
  alias Barkpark.Tasks
  alias Barkpark.Tasks.Board
  alias Barkpark.Tasks.Query
  alias BarkparkWeb.Studio.StudioLive.PaperTaskSeam

  # To Do is every status but these two (TanStack's: every state but done).
  @done ~w(done)
  @hidden ~w(cancelled)

  @doc "True when the desk offers the Tasks sidebar for `workspace`."
  @spec available?(term()) :: boolean()
  def available?(%{id: ws_id}) when is_binary(ws_id), do: PaperTaskSeam.resolver(ws_id) != nil
  def available?(_), do: false

  @doc false
  def empty_list, do: %{todo: [], done: [], more: 0, done_more: 0, done_pages: 1}

  @doc """
  Newest first, one page of To Do and up to `:done_pages` of Done (default one).
  `more` and `done_more` count the remaining rows in each group.
  `tab` is `"all"` or `"document"`; the document tab with no `:target` is empty.

  `opts`: `:dataset`, `:workspace_id` and `:project_id` (all required), `:target`.
  """
  @spec list(String.t(), keyword()) :: %{
          todo: [map()],
          done: [map()],
          more: non_neg_integer(),
          done_more: non_neg_integer(),
          done_pages: pos_integer()
        }
  def list("document", opts) do
    case Keyword.get(opts, :target) do
      id when is_binary(id) -> read_list(opts, id)
      _ -> empty_list()
    end
  end

  def list(_all, opts), do: read_list(opts, nil)

  defp read_list(opts, target) do
    dataset = Keyword.fetch!(opts, :dataset)
    scope = scope(opts)

    readable? = Board.field_visibility_gate(dataset, scope)
    page_opts = [dataset: dataset, readable?: readable?] ++ scope

    if readable?.("lifecycle_status") do
      grouped_list(page_opts, target, Keyword.get(opts, :done_pages, 1))
    else
      page = ListQuery.page(filters([], target), page_opts)
      rows = Enum.map(page.rows, &%{&1 | status: nil})
      %{empty_list() | todo: rows, more: max(0, page.total - length(rows))}
    end
  end

  # Both groups, all visible pages and their counts share one statement snapshot.
  # Count before limiting, and fetch documents only for the IDs on screen.
  defp grouped_list(opts, target, pages) do
    size = ListQuery.page_size()
    readable? = opts[:readable?]
    base = ListQuery.scoped_rows(opts[:dataset], opts)
    tasks = Query.collapse_twins(base, base)
    linked = linked_to(tasks, target, readable?)
    todo = visible_ids(linked, ListQuery.statuses() -- (@done ++ @hidden), size)
    done = visible_ids(linked, @done, size * pages)
    ids = from(t in subquery(todo), union_all: ^done)
    parents? = readable?.("title") and readable?.("parent_id")

    # Look up the two spellings by doc_id. A published parent wins, even
    # when its title is nil. Both lookups use the same scoped rows.
    rows =
      from(d in Document,
        join: i in subquery(ids),
        on: i.id == d.id,
        left_join: p in subquery(base),
        on:
          ^parents? and
            p.doc_id == fragment("regexp_replace(?->>'parent_id', '^drafts\\.', '')", d.content),
        left_join: draft in subquery(base),
        on:
          ^parents? and is_nil(p.id) and
            draft.doc_id ==
              fragment(
                "'drafts.' || regexp_replace(?->>'parent_id', '^drafts\\.', '')",
                d.content
              ),
        order_by: [desc: d.updated_at, desc: d.id],
        select: {d, coalesce(p.title, draft.title), i.total}
      )
      |> Repo.all()

    {done, todo} =
      Enum.split_with(rows, fn {d, _, _} -> d.content["lifecycle_status"] in @done end)

    total = group_total(done)

    %{
      todo: Enum.map(todo, &list_row(&1, readable?)),
      more: group_total(todo) - length(todo),
      done: Enum.map(done, &list_row(&1, readable?)),
      done_more: total - length(done),
      done_pages: min(pages, max(1, ceil(total / size)))
    }
  end

  defp group_total([]), do: 0
  defp group_total([{_, _, total} | _]), do: total

  defp visible_ids(tasks, statuses, limit) do
    from(d in tasks,
      where: fragment("COALESCE(?->>'lifecycle_status', 'open')", d.content) in ^statuses,
      order_by: [desc: d.updated_at, desc: d.id],
      limit: ^limit,
      select: %{id: d.id, total: over(count())}
    )
  end

  defp linked_to(tasks, nil, _readable?), do: tasks

  defp linked_to(tasks, id, readable?) do
    from(d in tasks,
      where:
        (^readable?.("papers") and fragment("?->'papers' @> to_jsonb(?::text)", d.content, ^id)) or
          (^readable?.("design_doc") and
             fragment("regexp_replace(?->>'design_doc', '^drafts\\.', '')", d.content) == ^id) or
          (^readable?.("parent_id") and
             fragment("regexp_replace(?->>'parent_id', '^drafts\\.', '')", d.content) == ^id)
    )
  end

  defp list_row({doc, parent_title, _}, readable?) do
    row = view(doc, readable?)
    parent = if is_binary(row.parent_id), do: DraftId.published_id(row.parent_id)

    labels =
      case readable?.("labels") && doc.content["labels"] do
        values when is_list(values) -> Enum.filter(values, &is_binary/1)
        _ -> []
      end

    # Keep ListQuery's row shape and its three-label preview.
    row
    |> Map.delete(:description)
    |> Map.merge(%{
      parent_id: parent,
      parent_title: if(parent, do: parent_title),
      labels: Enum.take(labels, 3),
      more_labels: max(0, length(labels) - 3),
      updated_at: doc.updated_at,
      due_at: if(is_binary(row.due_at), do: row.due_at)
    })
  end

  defp filters(statuses, target) do
    %{
      q: "",
      statuses: statuses,
      priorities: [],
      assignee: "",
      label: "",
      parent: nil,
      target: target,
      sort: "updated",
      dir: :desc,
      page: 1
    }
  end

  @doc """
  One task by its id, or nil when the workspace has no such task in the
  dataset. The fields the sidebar's task view shows, each gated as on the
  board.

  `opts`: `:dataset`, `:workspace_id` and `:project_id` (all required).
  """
  @spec get(term(), keyword()) :: map() | nil
  def get(id, opts) do
    case row(id, opts) do
      nil ->
        nil

      doc ->
        view(
          doc,
          Board.field_visibility_gate(Keyword.fetch!(opts, :dataset),
            workspace_id: workspace!(opts),
            project_id: project!(opts)
          )
        )
    end
  end

  @doc """
  The stored row behind `get/2`, held to the same workspace, project and
  dataset, or nil. The status verbs (`Desk.TaskStatus`) act on this row only.
  """
  @spec row(term(), keyword()) :: Document.t() | nil
  def row(id, opts) when is_binary(id) and id != "" do
    dataset = Keyword.fetch!(opts, :dataset)
    published = DraftId.published_id(id)

    base = ListQuery.scoped_rows(dataset, scope(opts))

    base
    |> then(&from(d in &1, where: d.doc_id in ^[published, "drafts." <> published]))
    |> Query.collapse_twins(base)
    |> Repo.all()
    |> Enum.sort_by(&DraftId.draft?(&1.doc_id))
    |> List.first()
  end

  def row(_id, _opts), do: nil

  defp view(%Document{} = doc, readable?) do
    content = doc.content || %{}
    shown = fn field -> if readable?.(field), do: present(Map.get(content, field)) end

    %{
      doc_id: DraftId.published_id(doc.doc_id),
      title: if(readable?.("title"), do: doc.title, else: DraftId.published_id(doc.doc_id)),
      status: if(readable?.("lifecycle_status"), do: content["lifecycle_status"] || "open"),
      description: shown.("description"),
      priority: if(readable?.("priority"), do: Map.get(content, "priority")),
      due_at: shown.("due_at"),
      worker:
        if(readable?.("assignee") and readable?.("claim"),
          do: present(Map.get(content, "assignee") || get_in(content, ["claim", "worker"]))
        ),
      parent_id: shown.("parent_id"),
      criteria:
        if(readable?.("acceptance_criteria"),
          do: Tasks.criteria_progress(content),
          else: %{met: 0, total: 0}
        )
    }
  end

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(value) when is_integer(value), do: value
  defp present(_), do: nil

  defp scope(opts) do
    [
      workspace_id: workspace!(opts),
      project_id: project!(opts),
      caller_context: opts[:caller_context]
    ]
  end

  # The desk's project: `/v1/tasks` holds its rows to it (and leaves out a row
  # with none), so the sidebar does too. A read without one reads nothing.
  defp project!(opts) do
    case Keyword.fetch!(opts, :project_id) do
      p_id when is_binary(p_id) and p_id != "" ->
        p_id

      other ->
        raise ArgumentError, "a desk task read needs a project id, got: #{inspect(other)}"
    end
  end

  # A read without a workspace would read every workspace (`ListQuery`'s nil).
  defp workspace!(opts) do
    case Keyword.fetch!(opts, :workspace_id) do
      ws_id when is_binary(ws_id) and ws_id != "" ->
        ws_id

      other ->
        raise ArgumentError, "a desk task read needs a workspace id, got: #{inspect(other)}"
    end
  end
end
