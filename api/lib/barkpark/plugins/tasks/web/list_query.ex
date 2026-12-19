defmodule Barkpark.Plugins.Tasks.Web.ListQuery do
  @moduledoc """
  The URL state and the paged SQL read behind the Tasks list page
  (`Barkpark.Plugins.Tasks.Web.ListLive`).

  The board loads its whole corpus and shows 12 done tasks. This read pages in
  SQL instead: one count, one page of rows, and one lookup for the parent
  titles of that page. It never loads the whole task ledger.

  The count stops at `count_cap/0` rows. Past that the page reports
  `capped?: true`, the total is shown as "1,000+", and paging reads one row
  past the page to know whether a next page exists. No read counts past the
  cap: a page asked for past the last row is clamped to the page that holds
  row `cap + 1`, the last row the count saw.

  ## Scope

  The same rows the board reads: `type == "task"` in the board's dataset,
  every workspace on the operator's flat mount and one workspace on a scoped
  mount (`BarkparkWeb.OpsOperatorGate.scoped_workspace_id/1`). Draft twins
  collapse through `Barkpark.Tasks.Query.collapse_twins/1`, the same rule the
  `/v1/tasks` index uses.

  ## Field visibility

  `readable?` is the board's fail-closed predicate
  (`Barkpark.Tasks.Board.field_visibility_gate/2`). A field the reader may not
  see is left out of the row, and its filter and sort are dropped in
  `parse/2`, so a hidden value cannot be found by narrowing the count either.
  Title, doc id and lifecycle status are the fields the board shows ungated.
  The criteria count is ungated on the board too; it carries no text.

  ## Search

  `q` is a case-insensitive substring match on the title and the doc id
  without its `drafts.` prefix. The title arm rides the title trigram indexes;
  the doc id arm rides `documents_task_search_trgm_idx` (migration
  20261219120000), whose expression must stay the one `filter_text/3` sends.
  The description is not searched: it has no index, and a scan of every task
  body per keystroke is the cost this page exists to avoid.

  Every text param drops NUL bytes and is ignored if it is not valid UTF-8:
  Postgres refuses both in a text parameter, and the page would crash.
  """

  import Ecto.Query, only: [from: 2, dynamic: 2, subquery: 1]

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.Scope
  alias Barkpark.Content.DraftId
  alias Barkpark.Repo
  alias Barkpark.Tasks
  alias Barkpark.Tasks.Query

  @page_size 50
  @sorts ~w(updated priority title)
  @label_cap 3
  @count_cap 1_000

  @type filters :: %{
          q: String.t(),
          statuses: [String.t()],
          priorities: [String.t()],
          assignee: String.t(),
          label: String.t(),
          parent: nil | :none | String.t(),
          target: nil | String.t(),
          sort: String.t(),
          dir: :asc | :desc,
          page: pos_integer()
        }

  @doc "Rows per page."
  def page_size, do: @page_size

  @doc "The most matches `page/2` counts before it reports `capped?: true`."
  def count_cap, do: @count_cap

  @doc "The lifecycle statuses a task can hold, in the schema's own order."
  def statuses, do: Tasks.lifecycle_statuses()

  @doc "The priorities the filter offers."
  def priorities, do: ~w(0 1 2 3 4)

  @doc """
  Parse URL params into the filter map. Unknown statuses, sorts and directions
  are dropped, never turned into atoms. A filter on a field `readable?` denies
  is dropped too.
  """
  @spec parse(map(), (String.t() -> boolean())) :: filters()
  def parse(params, readable?) when is_map(params) and is_function(readable?, 1) do
    worker? = readable?.("assignee") and readable?.("claim")
    priority? = readable?.("priority")
    sort = parse_sort(params["sort"], priority?)

    %{
      q: text(params["q"]),
      statuses: Enum.filter(csv(params["status"]), &(&1 in statuses())),
      priorities: if(priority?, do: Enum.filter(csv(params["priority"]), &digits?/1), else: []),
      assignee: if(worker?, do: text(params["assignee"]), else: ""),
      label: if(readable?.("labels"), do: text(params["label"]), else: ""),
      parent: if(readable?.("parent_id"), do: parse_parent(params["parent"])),
      target: nil,
      sort: sort,
      dir: parse_dir(params["dir"], sort),
      page: parse_page(params["page"])
    }
  end

  @doc "The filter map as URL params, with every default left out."
  @spec to_params(filters()) :: [{String.t(), String.t()}]
  def to_params(f) do
    [
      {"q", f.q},
      {"status", Enum.join(f.statuses, ",")},
      {"priority", Enum.join(f.priorities, ",")},
      {"assignee", f.assignee},
      {"label", f.label},
      {"parent", parent_param(f.parent)},
      {"sort", if(f.sort == "updated", do: "", else: f.sort)},
      {"dir", if(f.dir == default_dir(f.sort), do: "", else: Atom.to_string(f.dir))},
      {"page", if(f.page == 1, do: "", else: Integer.to_string(f.page))}
    ]
    |> Enum.reject(fn {_k, v} -> v == "" end)
  end

  @doc "True when any search or filter narrows the list."
  @spec filtered?(filters()) :: boolean()
  def filtered?(f) do
    f.q != "" or f.statuses != [] or f.priorities != [] or f.assignee != "" or f.label != "" or
      f.parent != nil
  end

  @doc "The direction a sort starts in: newest first, lowest priority number first, A to Z."
  def default_dir("updated"), do: :desc
  def default_dir(_), do: :asc

  @doc """
  One page of rows plus the match count.

  `opts`: `:dataset` (required), `:workspace_id` (nil reads every workspace),
  `:readable?` (required, the field-visibility predicate), and `:project_id`
  (opt-in). With `:project_id` the rows are held to the workspace AND that
  project by `Scope.scope_to_workspace/3`, the clamp `/v1/tasks` reads with,
  so a row with no project is left out as it is there; a nil `:project_id`
  (or workspace) reads nothing. Without the key the read is the workspace's,
  as the plugin's own list page reads.
  A `:caller_context` applies the task schema's ownership rules. An absent
  context permits only unowned rows on an owner-scoped schema.
  `:count_cap` (default `count_cap/0`, `nil` for an exact count) bounds the
  count.

  Returns `%{rows, total, page, pages, capped?}`; a page past the end is
  clamped to the last one. With `capped?: true` the total is the cap, and
  `pages` is the page after this one when more rows follow, else this one. A
  capped page past the end is clamped to the page holding row `cap + 1`
  instead, since the last page is not known without a full count.
  """
  @spec page(filters(), keyword()) :: %{
          rows: [map()],
          total: non_neg_integer(),
          page: pos_integer(),
          pages: pos_integer(),
          capped?: boolean()
        }
  def page(filters, opts) do
    dataset = Keyword.fetch!(opts, :dataset)
    readable? = Keyword.fetch!(opts, :readable?)
    base = scoped_rows(dataset, opts)
    title_readable? = readable?.("title")
    filters = drop_hidden_sort(filters, title_readable?)
    matched = matched(filters, opts)
    cap = Keyword.get(opts, :count_cap, @count_cap)

    {docs, total, page, pages, capped?} =
      case count(matched, cap) do
        {:capped, total} -> capped_page(matched, filters, total)
        {:exact, total} -> exact_page(matched, filters, total)
      end

    parent_ids = if title_readable? and readable?.("parent_id"), do: parent_ids(docs), else: []
    titles = parent_titles(parent_ids, base)

    %{
      rows: Enum.map(docs, &row(&1, titles, readable?)),
      total: total,
      page: page,
      pages: pages,
      capped?: capped?
    }
  end

  @doc """
  The query for every row the filters match, before order and paging: what
  `page/2` counts and pages. Takes the same `opts` as `page/2`.
  """
  @spec matched(filters(), keyword()) :: Ecto.Query.t()
  def matched(filters, opts) do
    readable? = Keyword.fetch!(opts, :readable?)
    base = scoped_rows(Keyword.fetch!(opts, :dataset), opts)
    title_readable? = readable?.("title")

    base
    |> Query.collapse_twins(base)
    |> apply_filters(filters, title_readable?)
    |> filter_target(Map.get(filters, :target), readable?)
  end

  defp drop_hidden_sort(%{sort: "title"} = filters, false = _title_readable?),
    do: %{filters | sort: "updated"}

  defp drop_hidden_sort(filters, _title_readable?), do: filters

  # The count reads at most `cap + 1` rows, so a broad search stops early.
  defp count(matched, nil), do: {:exact, Repo.aggregate(matched, :count)}

  defp count(matched, cap) do
    seen =
      from(d in matched, select: d.id, limit: ^(cap + 1))
      |> subquery()
      |> Repo.aggregate(:count)

    if seen > cap, do: {:capped, cap}, else: {:exact, seen}
  end

  defp exact_page(matched, filters, total) do
    pages = max(1, ceil(total / @page_size))
    page = min(filters.page, pages)
    {page_rows(matched, filters, page, @page_size), total, page, pages, false}
  end

  # One row past the page says whether a next page exists. A page past the
  # last row (a hand-typed URL) is clamped to the page holding row `cap + 1`:
  # the count saw that row, so the page has rows, and nothing counts every match.
  defp capped_page(matched, filters, cap) do
    rows = page_rows(matched, filters, filters.page, @page_size + 1)
    seen_page = ceil((cap + 1) / @page_size)

    cond do
      rows == [] and filters.page > seen_page ->
        capped_page(matched, %{filters | page: seen_page}, cap)

      length(rows) > @page_size ->
        {Enum.take(rows, @page_size), cap, filters.page, filters.page + 1, true}

      true ->
        {rows, cap, filters.page, filters.page, true}
    end
  end

  defp page_rows(matched, filters, page, limit) do
    from(d in matched,
      order_by: ^order(filters),
      limit: ^limit,
      offset: ^((page - 1) * @page_size)
    )
    |> Repo.all()
  end

  # ── scope ───────────────────────────────────────────────────────────────────

  @doc "The tenant- and owner-scoped task rows before draft twins collapse."
  def scoped_rows(dataset, opts) do
    tenant = {opts[:workspace_id], Keyword.get(opts, :project_id, :any)}

    from(d in Document, where: d.type == "task" and d.dataset == ^dataset)
    |> clamp(tenant)
    |> clamp_owner(dataset, opts)
  end

  defp clamp_owner(query, dataset, opts) do
    case opts[:caller_context] do
      %CallerContext{is_admin: true} ->
        query

      caller ->
        if Content.owner_scoped?("task", dataset, opts),
          do: Scope.scope_to_owner(query, caller),
          else: query
    end
  end

  # No `:project_id`: the workspace's rows, and every workspace's on nil (the
  # operator's flat mount). With one: `/v1/tasks`'s clamp, fail-closed on nil.
  defp clamp(query, {nil, :any}), do: query

  defp clamp(query, {ws_id, :any}) when is_binary(ws_id),
    do: from(d in query, where: d.workspace_id == ^ws_id)

  defp clamp(query, {ws_id, project_id}) when is_binary(project_id),
    do: Scope.scope_to_workspace(query, ws_id, project_id)

  defp clamp(query, {_ws_id, _no_project}), do: from(d in query, where: false)

  # ── filters ─────────────────────────────────────────────────────────────────

  defp apply_filters(query, f, title_readable?) do
    query
    |> filter_text(f.q, title_readable?)
    |> filter_statuses(f.statuses)
    |> filter_priorities(f.priorities)
    |> filter_assignee(f.assignee)
    |> Query.maybe_filter_label(f.label)
    |> filter_parent(f.parent)
  end

  defp filter_text(query, "", _title_readable?), do: query

  # Each arm has a trigram index, so the `OR` can be a `BitmapOr`; the doc id
  # expression is `documents_task_search_trgm_idx`'s. A hidden title leaves its
  # arm out of the SQL, not behind a bound boolean the plan cannot see through.
  defp filter_text(query, q, title_readable?) do
    pattern = "%" <> escape_like(q) <> "%"

    id_arm =
      dynamic([d], fragment("regexp_replace(?, '^drafts\\.', '') ILIKE ?", d.doc_id, ^pattern))

    match =
      if title_readable?,
        do: dynamic([d], ilike(d.title, ^pattern) or ^id_arm),
        else: id_arm

    from(d in query, where: ^match)
  end

  defp filter_statuses(query, []), do: query

  defp filter_statuses(query, statuses) do
    from(d in query,
      where: fragment("COALESCE(?->>'lifecycle_status', 'open')", d.content) in ^statuses
    )
  end

  defp filter_priorities(query, []), do: query

  defp filter_priorities(query, priorities),
    do: from(d in query, where: fragment("?->>'priority'", d.content) in ^priorities)

  defp filter_assignee(query, ""), do: query

  # The board's worker is `assignee`, else the claim holder (`Board.to_card/5`).
  defp filter_assignee(query, worker) do
    from(d in query,
      where:
        fragment("COALESCE(?->>'assignee', ?->'claim'->>'worker')", d.content, d.content) ==
          ^worker
    )
  end

  defp filter_parent(query, nil), do: query

  defp filter_parent(query, :none),
    do: from(d in query, where: fragment("COALESCE(?->>'parent_id', '') = ''", d.content))

  defp filter_parent(query, parent_id), do: Query.maybe_filter_parent_id(query, parent_id)

  # The desk's Tasks sidebar, Active Document (`BarkparkWeb.Studio.Desk.TasksRead`):
  # the tasks that link to one document, through the fields the reader may see.
  # Its linked papers, its design paper, or (for a task) its parent. With none of
  # them readable, nothing matches: a hidden link cannot be found by narrowing.
  defp filter_target(query, nil, _readable?), do: query

  defp filter_target(query, id, readable?) when is_binary(id) do
    links =
      Enum.filter(
        [
          readable?.("papers") &&
            dynamic([d], fragment("?->'papers' @> to_jsonb(?::text)", d.content, ^id)),
          readable?.("design_doc") &&
            dynamic(
              [d],
              fragment(
                "regexp_replace(COALESCE(?->>'design_doc', ''), '^drafts\\.', '') = ?",
                d.content,
                ^id
              )
            ),
          readable?.("parent_id") &&
            dynamic(
              [d],
              fragment(
                "regexp_replace(COALESCE(?->>'parent_id', ''), '^drafts\\.', '') = ?",
                d.content,
                ^id
              )
            )
        ],
        & &1
      )

    case links do
      [] ->
        from(d in query, where: false)

      [first | rest] ->
        linked = Enum.reduce(rest, first, fn link, acc -> dynamic([d], ^acc or ^link) end)
        from(d in query, where: ^linked)
    end
  end

  defp escape_like(s), do: String.replace(s, ["\\", "%", "_"], fn c -> "\\" <> c end)

  # ── order ───────────────────────────────────────────────────────────────────

  # `d.id` ends every order so two rows with equal keys never swap pages.
  defp order(%{sort: "title", dir: dir}) do
    [{nulls_last(dir), dynamic([d], fragment("lower(?)", d.title))}, {:asc, :id}]
  end

  # A priority that is not a small whole number sorts with the tasks that have none.
  defp order(%{sort: "priority", dir: dir}) do
    priority =
      dynamic(
        [d],
        fragment(
          "CASE WHEN ?->>'priority' ~ '^[0-9]{1,6}$' THEN (?->>'priority')::int END",
          d.content,
          d.content
        )
      )

    [{nulls_last(dir), priority}, {:desc, :updated_at}, {:desc, :id}]
  end

  defp order(%{dir: dir}), do: [{dir, :updated_at}, {dir, :id}]

  defp nulls_last(:asc), do: :asc_nulls_last
  defp nulls_last(:desc), do: :desc_nulls_last

  # ── rows ────────────────────────────────────────────────────────────────────

  defp parent_ids(docs) do
    docs
    |> Enum.map(&parent_of/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp parent_of(%Document{content: content}) do
    case Map.get(content || %{}, "parent_id") do
      id when is_binary(id) and id != "" -> DraftId.published_id(id)
      _ -> nil
    end
  end

  # One query for every parent title on the page, held to the same dataset,
  # workspace and project as the rows. A published row's title wins over its draft twin's.
  defp parent_titles([], _query), do: %{}

  defp parent_titles(ids, query) do
    from(d in query,
      where: fragment("regexp_replace(?, '^drafts\\.', '')", d.doc_id) in ^ids,
      select: {d.doc_id, d.title}
    )
    |> Repo.all()
    |> Enum.sort_by(fn {doc_id, _title} -> if DraftId.draft?(doc_id), do: 0, else: 1 end)
    |> Map.new(fn {doc_id, title} -> {DraftId.published_id(doc_id), title} end)
  end

  defp row(%Document{} = doc, titles, readable?) do
    content = doc.content || %{}
    parent_id = if readable?.("parent_id"), do: parent_of(doc)
    labels = if readable?.("labels"), do: labels(content), else: []

    %{
      doc_id: DraftId.published_id(doc.doc_id),
      title: if(readable?.("title"), do: doc.title, else: DraftId.published_id(doc.doc_id)),
      status: Map.get(content, "lifecycle_status") || "open",
      priority: if(readable?.("priority"), do: Map.get(content, "priority")),
      worker: worker(content, readable?),
      parent_id: parent_id,
      parent_title: if(parent_id && readable?.("title"), do: Map.get(titles, parent_id)),
      labels: Enum.take(labels, @label_cap),
      more_labels: max(0, length(labels) - @label_cap),
      criteria:
        if(readable?.("acceptance_criteria"),
          do: Tasks.criteria_progress(content),
          else: %{met: 0, total: 0}
        ),
      due_at: if(readable?.("due_at"), do: text_or_nil(Map.get(content, "due_at"))),
      updated_at: doc.updated_at
    }
  end

  # Hidden unless BOTH sources are readable, as on the board card.
  defp worker(content, readable?) do
    if readable?.("assignee") and readable?.("claim") do
      Map.get(content, "assignee") || get_in(content, ["claim", "worker"])
    end
  end

  defp text_or_nil(value) when is_binary(value) and value != "", do: value
  defp text_or_nil(_), do: nil

  defp labels(content) do
    case Map.get(content, "labels") do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      _ -> []
    end
  end

  # ── param parsing ───────────────────────────────────────────────────────────

  defp text(raw) when is_binary(raw) do
    if String.valid?(raw),
      do: raw |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, 200),
      else: ""
  end

  defp text(_), do: ""

  defp csv(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp csv(_), do: []

  defp digits?(s), do: s =~ ~r/\A[0-9]{1,6}\z/

  defp parse_parent("none"), do: :none

  defp parse_parent(raw) when is_binary(raw) do
    case text(raw) do
      "" -> nil
      id -> id
    end
  end

  defp parse_parent(_), do: nil

  defp parent_param(nil), do: ""
  defp parent_param(:none), do: "none"
  defp parent_param(id), do: id

  defp parse_sort("priority", false), do: "updated"
  defp parse_sort(raw, _priority?) when raw in @sorts, do: raw
  defp parse_sort(_, _priority?), do: "updated"

  defp parse_dir("asc", _sort), do: :asc
  defp parse_dir("desc", _sort), do: :desc
  defp parse_dir(_, sort), do: default_dir(sort)

  defp parse_page(raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} when n >= 1 -> min(n, 100_000)
      _ -> 1
    end
  end

  defp parse_page(_), do: 1
end
