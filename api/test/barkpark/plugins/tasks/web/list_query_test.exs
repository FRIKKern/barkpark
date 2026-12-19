defmodule Barkpark.Plugins.Tasks.Web.ListQueryTest do
  @moduledoc """
  The Tasks list's read (FRIKKern/barkpark#26359): a text search rides
  `documents_task_search_trgm_idx`, the count stops at a cap, and a NUL in a
  text param is dropped before it reaches Postgres.

  The plan pin follows `Barkpark.Tasks.ChildrenParentIndexTest`, with
  `enable_seqscan = off` asking whether the search CAN ride an index at all. A
  disabled node is penalised, not forbidden. The pinned search is "wombat",
  in 5 titles and 5 doc ids of 2,000 tasks. A word whose trigrams every row
  shares (`lq-task-…`) or a corpus of a few hundred rows makes reading every
  task through `documents_type_dataset_index` the cheaper plan, and the pin
  would test the fixture instead of the index. Measured while writing this,
  10,000 tasks and no settings override: a rare doc id took the trigram
  `BitmapOr` (3 ms); a word in 2% of the titles took a seq scan (5 ms).
  """

  use Barkpark.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Tasks.Web.ListQuery
  alias Barkpark.Repo

  @index_name "documents_task_search_trgm_idx"
  @dataset "production"

  setup do
    Repo.delete_all(from(d in Document, where: d.type == "task"))
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    # 200 quokka titles; 5 wombat titles on `wombat-` doc ids; the rest routine.
    rows =
      for i <- 1..2_000 do
        %{
          id: Ecto.UUID.generate(),
          doc_id: if(rem(i, 400) == 1, do: "wombat-#{i}", else: "lq-task-#{i}"),
          type: "task",
          dataset: @dataset,
          title: title(i),
          status: "published",
          content: %{"lifecycle_status" => "open"},
          inserted_at: now,
          updated_at: DateTime.add(now, i, :second),
          rev: "lq-#{i}"
        }
      end

    {2_000, nil} = Repo.insert_all(Document, rows)

    Repo.query!("ANALYZE documents")
    :ok
  end

  defp title(i) when rem(i, 10) == 0, do: "Quokka importer #{i}"
  defp title(i) when rem(i, 400) == 1, do: "Wombat ledger #{i}"
  defp title(i), do: "Routine chore #{i}"

  defp opts(extra \\ []),
    do: [dataset: @dataset, workspace_id: nil, readable?: fn _ -> true end] ++ extra

  defp filters(params), do: ListQuery.parse(params, fn _ -> true end)

  describe "documents_task_search_trgm_idx" do
    test "the migration built it, valid, over the doc id without drafts." do
      %{rows: rows} =
        Repo.query!(
          """
          SELECT pg_get_indexdef(i.indexrelid), i.indisvalid
            FROM pg_index i
            JOIN pg_class c ON c.oid = i.indexrelid
           WHERE c.relname::text = $1
          """,
          [@index_name]
        )

      assert [[indexdef, valid]] = rows, "#{@index_name} does not exist"
      assert valid, "#{@index_name} exists but is INVALID: a timed-out CONCURRENTLY build"
      assert indexdef =~ "USING gin (regexp_replace((doc_id)::text, '^drafts\\.'::text"
      assert indexdef =~ "gin_trgm_ops"
      assert indexdef =~ "WHERE ((type)::text = 'task'::text)"
    end

    test "the count of a search rides an index on both arms" do
      {result, statements} =
        capture(fn -> ListQuery.page(filters(%{"q" => "wombat"}), opts()) end)

      assert result.total == 5
      assert Enum.all?(result.rows, &(&1.title =~ "Wombat"))

      nodes = count_plan(statements)

      assert Enum.any?(nodes, &(&1["Relation Name"] == "documents")),
             "the plan never touched `documents`; the fixture, not the index, is broken"

      assert search_index(nodes, "title") != nil,
             "no index answers the title arm (index conds: #{inspect(index_conds(nodes))})"

      assert search_index(nodes, "regexp_replace") == @index_name,
             "#{@index_name} does not answer the doc id arm " <>
               "(indexes in plan: #{inspect(index_names(nodes))}, " <>
               "index conds: #{inspect(index_conds(nodes))})"
    end

    test "with the title hidden, the doc id arm alone still rides it" do
      readable? = &(&1 != "title")
      f = ListQuery.parse(%{"q" => "wombat-16"}, readable?)
      opts = [dataset: @dataset, workspace_id: nil, readable?: readable?]

      {result, statements} = capture(fn -> ListQuery.page(f, opts) end)
      assert Enum.map(result.rows, & &1.doc_id) == ["wombat-1601"]

      nodes = count_plan(statements)
      refute search_index(nodes, "title"), "a hidden title is still searched"
      assert search_index(nodes, "regexp_replace") == @index_name, inspect(index_conds(nodes))
    end

    # Red-without, in the suite: the same search under the same settings, with
    # the index dropped inside this test's transaction (rolled back with it),
    # has no index for the doc id arm. Without this, the pin above could pass
    # because some other index happened to serve it.
    test "red-without: drop the index and no index answers the doc id arm" do
      Repo.query!("DROP INDEX #{@index_name}")

      {_result, statements} =
        capture(fn -> ListQuery.page(filters(%{"q" => "wombat"}), opts()) end)

      nodes = count_plan(statements)
      assert Enum.any?(nodes, &(&1["Relation Name"] == "documents"))
      assert search_index(nodes, "regexp_replace") == nil, inspect(index_conds(nodes))
    end
  end

  describe "the count cap" do
    test "a broad search stops counting at the cap and pages by probing one row past" do
      search = fn page ->
        ListQuery.page(filters(%{"q" => "quokka", "page" => page}), opts(count_cap: 120))
      end

      {page1, statements} = capture(fn -> search.("1") end)
      assert %{total: 120, capped?: true, page: 1, pages: 2} = page1
      assert length(page1.rows) == 50

      # The count itself is bounded: it reads at most cap + 1 rows.
      {count_sql, count_params} = Enum.find(statements, fn {sql, _} -> sql =~ "count(" end)
      assert count_sql =~ "LIMIT"
      assert 121 in count_params

      # A page past the cap still pages, without a full count.
      assert %{capped?: true, page: 3, pages: 4, rows: rows} = search.("3")
      assert length(rows) == 50

      # The last page (200 matches) has no next page.
      assert %{capped?: true, page: 4, pages: 4, rows: rows} = search.("4")
      assert length(rows) == 50

      # A page past the last row is clamped to the page holding row 121, the
      # last row the count saw, and still counts nothing past the cap.
      {deep, statements} = capture(fn -> search.("40") end)
      counts = Enum.filter(statements, fn {sql, _} -> sql =~ "count(" end)
      assert counts != []

      for {sql, params} <- counts do
        assert sql =~ "LIMIT" and 121 in params, "uncapped count: " <> sql
      end

      assert %{capped?: true, total: 120, page: 3, pages: 4, rows: rows} = deep
      assert rows == search.("3").rows
    end

    test "the cap is a bound, not a threshold: exactly cap rows count exactly" do
      assert %{total: 200, capped?: false, page: 1, pages: 4} =
               ListQuery.page(filters(%{"q" => "quokka"}), opts(count_cap: 200))

      assert %{total: 199, capped?: true, page: 1, pages: 2} =
               ListQuery.page(filters(%{"q" => "quokka"}), opts(count_cap: 199))
    end

    test "under the cap the count is exact, and the default cap is 1,000" do
      assert ListQuery.count_cap() == 1_000

      assert %{total: 200, capped?: false, page: 1, pages: 4} =
               ListQuery.page(filters(%{"q" => "quokka"}), opts())

      assert %{total: 1_000, capped?: true} = ListQuery.page(filters(%{}), opts())

      assert %{total: 2_000, capped?: false} =
               ListQuery.page(filters(%{}), opts(count_cap: nil))
    end
  end

  describe "text params" do
    test "a NUL in q is dropped instead of crashing the read" do
      f = filters(%{"q" => "quo\u0000kka", "label" => "a\u0000", "assignee" => <<0>>})
      assert f.q == "quokka"
      assert f.label == "a"
      assert f.assignee == ""

      assert %{total: 200} = ListQuery.page(filters(%{"q" => "quo\u0000kka"}), opts())
    end

    test "a q that is not valid UTF-8 is ignored" do
      assert filters(%{"q" => <<0xFF, ?a>>}).q == ""
    end
  end

  # ── helpers ─────────────────────────────────────────────────────────────────

  # Every statement `fun` issues from this process, with its params. The
  # handler is node-global, so it keeps only this process's statements.
  defp capture(fun) do
    test_pid = self()
    ref = make_ref()
    handler = "list-query-test-#{inspect(ref)}"

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn _event, _measurements, meta, _config ->
          if self() == test_pid, do: send(test_pid, {ref, meta[:query], meta[:params]})
        end,
        nil
      )

    try do
      result = fun.()
      {result, drain(ref, [])}
    after
      :telemetry.detach(handler)
    end
  end

  defp drain(ref, acc) do
    receive do
      {^ref, sql, params} -> drain(ref, [{sql, params} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # The plan of the count `page/2` ran, with seq scans priced out.
  defp count_plan(statements) do
    {sql, params} = Enum.find(statements, fn {sql, _} -> sql =~ "count(" end)
    Repo.query!("SET LOCAL enable_seqscan = off")
    explain_nodes(sql, params)
  end

  # The index whose `Index Cond` is the `ILIKE` on `column`, or nil.
  defp search_index(nodes, column) do
    Enum.find_value(nodes, fn node ->
      index_cond = node["Index Cond"] || ""
      if index_cond =~ "~~*" and index_cond =~ column, do: node["Index Name"]
    end)
  end

  defp explain_nodes(sql, params) do
    explain = Repo.query!("EXPLAIN (FORMAT JSON) " <> sql, params)
    explain.rows |> hd() |> hd() |> hd() |> plan_nodes()
  end

  defp plan_nodes(value) when is_list(value), do: Enum.flat_map(value, &plan_nodes/1)

  defp plan_nodes(value) when is_map(value),
    do: [value | value |> Map.values() |> Enum.flat_map(&plan_nodes/1)]

  defp plan_nodes(_value), do: []

  defp index_names(nodes), do: nodes |> Enum.map(& &1["Index Name"]) |> Enum.reject(&is_nil/1)
  defp index_conds(nodes), do: nodes |> Enum.map(& &1["Index Cond"]) |> Enum.reject(&is_nil/1)
end
