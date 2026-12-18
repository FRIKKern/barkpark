defmodule BarkparkWeb.GroqResultCacheTest do
  @moduledoc """
  gh-23088: a repeated GROQ query is answered from `Barkpark.Groq.ResultCache`
  until a mutation of a document its sync tags name. Every mutation kind
  (create, patch, publish, unpublish, discard, delete) clears the entries
  tagged with that document or its type; a mutation elsewhere keeps them. An
  entry never crosses a workspace, project, perspective, caller or parameter
  set. Fixtures are synthetic.

  "Served from cache" is proven twice: the `[:barkpark, :groq, :result_cache]`
  telemetry says `:hit`, and a row changed by raw SQL (no announcement) stays
  invisible until a real mutation clears the entry.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Document
  alias Barkpark.Content.Broadcast
  alias Barkpark.Groq.ResultCache
  alias Barkpark.Groq.ResultCache.Tables

  @dataset "groq_cache_ds"
  @version "v2025-02-19"

  setup do
    prior = Application.get_env(:barkpark, :groq_result_cache)
    Application.put_env(:barkpark, :groq_result_cache, true)
    ResultCache.clear()

    on_exit(fn ->
      ResultCache.clear()

      if prior == nil,
        do: Application.delete_env(:barkpark, :groq_result_cache),
        else: Application.put_env(:barkpark, :groq_result_cache, prior)
    end)

    {:ok, ws} = Tenancy.create_workspace(%{slug: "groq-cache-a", name: "Cache A"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    {:ok, ws_b} = Tenancy.create_workspace(%{slug: "groq-cache-b", name: "Cache B"})
    {:ok, proj_b} = Tenancy.create_project(ws_b, %{slug: "site", name: "Site"})

    scope = [workspace_id: ws.id, project_id: proj.id]
    scope_b = [workspace_id: ws_b.id, project_id: proj_b.id]

    for type <- ["post", "author"], s <- [scope, scope_b] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => type, "title" => type, "visibility" => "public", "fields" => []},
          @dataset,
          s
        )
    end

    publish!("post", %{"_id" => "p1", "title" => "One"}, scope)
    publish!("author", %{"_id" => "a1", "name" => "Ada"}, scope)
    publish!("post", %{"_id" => "p1", "title" => "Other tenant"}, scope_b)

    token = "groq-cache-a-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token, "cache A", @dataset, ["read", "write"], ws.id)
    token_b = "groq-cache-b-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(token_b, "cache B", @dataset, ["read", "write"], ws_b.id)

    ref = make_ref()
    me = self()

    :telemetry.attach(
      "groq-result-cache-test-#{inspect(ref)}",
      [:barkpark, :groq, :result_cache],
      fn _event, _measure, meta, _ -> send(me, {:cache, meta.result}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("groq-result-cache-test-#{inspect(ref)}") end)

    {:ok, token: token, token_b: token_b, scope: scope, scope_b: scope_b}
  end

  defp publish!(type, attrs, scope) do
    {:ok, _} = Content.create_document(type, attrs, @dataset, scope)
    {:ok, _} = Content.publish_document(attrs["_id"], type, @dataset, scope)
  end

  defp query(token, query, extra \\ %{}, ws \\ "groq-cache-a") do
    body =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> get(
        "/w/#{ws}/p/site/#{@version}/data/query/#{@dataset}",
        Map.merge(%{"query" => query}, extra)
      )
      |> json_response(200)

    # The cache hears mutations by PubSub; let it catch up before the next read.
    ResultCache.sync()
    {body["result"], last_cache_result()}
  end

  defp last_cache_result do
    receive do
      {:cache, result} -> result
    after
      0 -> :none
    end
  end

  # A write no one announces: only a cached answer keeps the old title.
  defp silent_retitle!(doc_id, workspace_id, title) do
    from(d in Document,
      where: d.doc_id == ^doc_id and d.dataset == ^@dataset and d.workspace_id == ^workspace_id
    )
    |> Repo.update_all(set: [title: title])
    |> then(fn {n, _} -> assert n > 0 end)

    from(d in Document,
      where: d.doc_id == ^doc_id and d.dataset == ^@dataset and d.workspace_id == ^workspace_id
    )
    |> Repo.all()
    |> Enum.each(fn d ->
      d |> Ecto.Changeset.change(content: Map.put(d.content, "title", title)) |> Repo.update!()
    end)
  end

  @q ~s|*[_type == "post"]{_id, title}|

  test "a repeated query is served from cache; a mutation of a tagged document invalidates it",
       %{token: t, scope: scope} do
    assert {[%{"_id" => "p1", "title" => "One"}], :miss} = query(t, @q)
    assert {[%{"_id" => "p1", "title" => "One"}], :hit} = query(t, @q)

    silent_retitle!("p1", scope[:workspace_id], "Silent")
    assert {[%{"title" => "One"}], :hit} = query(t, @q)

    # A real mutation of the tagged document clears the entry.
    {:ok, _} =
      Content.apply_mutations(
        [%{"patch" => %{"id" => "p1", "type" => "post", "set" => %{"title" => "Two"}}}],
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("p1", "post", @dataset, scope)
    ResultCache.sync()

    assert {[%{"_id" => "p1", "title" => "Two"}], :miss} = query(t, @q)
    assert {[%{"title" => "Two"}], :hit} = query(t, @q)
  end

  test "a document read by id is cleared by its own mutation, not by an unrelated one",
       %{token: t, scope: scope} do
    q = ~s|*[_id == "a1"][0]{name}|
    assert {%{"name" => "Ada"}, :miss} = query(t, q)
    assert {_, :hit} = query(t, q)

    # Another type and document: the entry stays.
    publish!("post", %{"_id" => "p2", "title" => "Unrelated"}, scope)
    ResultCache.sync()
    assert {%{"name" => "Ada"}, :hit} = query(t, q)

    {:ok, _} =
      Content.apply_mutations(
        [%{"patch" => %{"id" => "a1", "type" => "author", "set" => %{"name" => "Ada L"}}}],
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("a1", "author", @dataset, scope)
    ResultCache.sync()
    assert {%{"name" => "Ada L"}, :miss} = query(t, q)
  end

  test "create, unpublish, discard and delete each clear the tagged entry",
       %{token: t, scope: scope} do
    count_q = ~s|count(*[_type == "post"])|
    drafts = %{"perspective" => "drafts"}

    assert {1, :miss} = query(t, count_q)
    assert {1, :hit} = query(t, count_q)

    # create (a new draft) clears the drafts view of the type.
    assert {1, :miss} = query(t, count_q, drafts)
    assert {1, :hit} = query(t, count_q, drafts)
    {:ok, _} = Content.create_document("post", %{"_id" => "p3", "title" => "D"}, @dataset, scope)
    ResultCache.sync()
    assert {2, :miss} = query(t, count_q, drafts)

    # discard of that draft.
    assert {2, :hit} = query(t, count_q, drafts)
    {:ok, _} = Content.discard_draft("p3", "post", @dataset, scope)
    ResultCache.sync()
    assert {1, :miss} = query(t, count_q, drafts)

    # unpublish. (The discard named the type, so the published entry went too.)
    assert {1, :miss} = query(t, count_q)
    assert {1, :hit} = query(t, count_q)
    {:ok, _} = Content.unpublish_document("p1", "post", @dataset, scope)
    ResultCache.sync()
    assert {0, :miss} = query(t, count_q)

    # delete.
    publish!("post", %{"_id" => "p4", "title" => "Four"}, scope)
    ResultCache.sync()
    assert {1, :miss} = query(t, count_q)
    assert {1, :hit} = query(t, count_q)
    {:ok, _} = Content.delete_document("p4", "post", @dataset, scope)
    ResultCache.sync()
    assert {0, :miss} = query(t, count_q)
  end

  test "an untyped scan carries _all: any mutation in the dataset clears it",
       %{token: t, scope: scope} do
    q = ~s|*[title == "One"][0]{_id}|
    assert {%{"_id" => "p1"}, :miss} = query(t, q)
    assert {_, :hit} = query(t, q)

    publish!("author", %{"_id" => "a2", "name" => "Bo"}, scope)
    ResultCache.sync()
    assert {_, :miss} = query(t, q)
  end

  test "entries never cross workspaces, perspectives, callers or params",
       %{token: t, token_b: t_b, scope: scope, scope_b: scope_b} do
    assert {[%{"title" => "One"}], :miss} = query(t, @q)
    assert {[%{"title" => "One"}], :hit} = query(t, @q)

    # Another workspace: its own answer, its own entry.
    assert {[%{"title" => "Other tenant"}], :miss} = query(t_b, @q, %{}, "groq-cache-b")
    assert {[%{"title" => "Other tenant"}], :hit} = query(t_b, @q, %{}, "groq-cache-b")

    # Another perspective.
    assert {_, :miss} = query(t, @q, %{"perspective" => "drafts"})
    # Another caller in the same workspace: its own entry.
    reader = "groq-cache-a-read-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(reader, "cache A reader", @dataset, ["read"], scope[:workspace_id])

    assert {[%{"title" => "One"}], :miss} = query(reader, @q)
    assert {[%{"title" => "One"}], :hit} = query(reader, @q)
    # Other params.
    pq = ~s|*[_type == "post" && _id == $id]{title}|
    assert {[%{"title" => "One"}], :miss} = query(t, pq, %{"$id" => ~s("p1")})
    assert {[], :miss} = query(t, pq, %{"$id" => ~s("nope")})
    assert {[%{"title" => "One"}], :hit} = query(t, pq, %{"$id" => ~s("p1")})

    # A mutation in workspace B leaves workspace A's entry alone ...
    {:ok, _} =
      Content.apply_mutations(
        [%{"patch" => %{"id" => "p1", "type" => "post", "set" => %{"title" => "B2"}}}],
        @dataset,
        scope_b
      )

    {:ok, _} = Content.publish_document("p1", "post", @dataset, scope_b)
    ResultCache.sync()
    assert {[%{"title" => "One"}], :hit} = query(t, @q)
    assert {[%{"title" => "B2"}], :miss} = query(t_b, @q, %{}, "groq-cache-b")

    # ... and one in A leaves B's.
    {:ok, _} =
      Content.apply_mutations(
        [%{"patch" => %{"id" => "p1", "type" => "post", "set" => %{"title" => "A2"}}}],
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("p1", "post", @dataset, scope)
    ResultCache.sync()
    assert {[%{"title" => "B2"}], :hit} = query(t_b, @q, %{}, "groq-cache-b")
    assert {[%{"title" => "A2"}], :miss} = query(t, @q)
  end

  test "a result read before a write's announcement is not stored after it", %{scope: scope} do
    opts = [dataset: @dataset, scope_opts: scope, perspective: :published]
    key = key!(@q, opts)
    generation = ResultCache.begin(key)

    # The write commits and is announced while the read is still running ...
    send(
      ResultCache,
      {:document_changed, %{type: "post", doc_id: "p1", workspace_id: scope[:workspace_id]}}
    )

    ResultCache.sync()

    # ... so the stale result it returns is not kept.
    ResultCache.put(key, generation, %{result_json: "[]", sync_tags: []}, [])
    ResultCache.sync()
    assert ResultCache.get(key) == :miss
    assert ResultCache.size() == 0
  end

  defp key!(query, opts, params \\ %{}) do
    {:ok, tree} = Barkpark.Groq.Parser.parse(query, params)
    ResultCache.key(query, params, tree, opts)
  end

  defp groq(query, scope_opts) do
    {:ok, out} = Barkpark.Groq.query(query, %{}, dataset: @dataset, scope_opts: scope_opts)
    # The result reaches the cache by a cast; let it land before the next read.
    ResultCache.sync()
    {out.result_json |> IO.iodata_to_binary() |> Jason.decode!(), last_cache_result()}
  end

  test "a grant-scoped read, or a caller holding grants, is never cached", %{scope: scope} do
    assert {_, :bypass} = groq(@q, scope ++ [grant_scoped: true])
    assert {_, :bypass} = groq(@q, scope ++ [grant_scoped: true])
    assert ResultCache.size() == 0

    granted = %Barkpark.Content.CallerContext{grants: [%Barkpark.Access.Grant{}]}
    assert key!(@q, dataset: @dataset, scope_opts: scope ++ [caller_context: granted]) == nil

    # The same scope without grants is cached.
    assert {[_], :miss} = groq(@q, scope)
    assert {[_], :hit} = groq(@q, scope)
  end

  test "a read right after a committed write misses, with the cache process stopped",
       %{token: t, scope: scope} do
    assert {[%{"title" => "One"}], :miss} = query(t, @q)
    assert {[%{"title" => "One"}], :hit} = query(t, @q)

    # The cache process hears nothing while suspended: only the writer's own
    # invalidation can clear the entry.
    pid = Process.whereis(ResultCache)
    :sys.suspend(pid)

    try do
      {:ok, _} =
        Content.apply_mutations(
          [%{"patch" => %{"id" => "p1", "type" => "post", "set" => %{"title" => "Now"}}}],
          @dataset,
          scope
        )

      {:ok, _} = Content.publish_document("p1", "post", @dataset, scope)

      # The same HTTP read, with no wait on the cache process.
      body =
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> t)
        |> get("/w/groq-cache-a/p/site/#{@version}/data/query/#{@dataset}", %{"query" => @q})
        |> json_response(200)

      assert body["result"] == [%{"_id" => "p1", "title" => "Now"}]
      assert last_cache_result() == :miss
    after
      :sys.resume(pid)
    end
  end

  test "a read begun before a cache restart stores nothing after it", %{scope: scope} do
    opts = [dataset: @dataset, scope_opts: scope, perspective: :published]
    key = key!(@q, opts)
    generation = ResultCache.begin(key)
    assert generation != nil

    restart!()

    # The restarted cache watches the scope again for a new read ...
    assert ResultCache.begin(key) not in [nil, generation]

    # ... and the old read's generation names the old incarnation.
    ResultCache.put(key, generation, %{result_json: "[]", sync_tags: []}, [])
    ResultCache.sync()
    assert ResultCache.get(key) == :miss
    assert ResultCache.size() == 0
  end

  defp restart! do
    old = Process.whereis(ResultCache)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}
    wait_restart(old)
  end

  defp put_config(kv) do
    prior = Application.get_env(:barkpark, ResultCache)
    on_exit(fn -> Application.put_env(:barkpark, ResultCache, prior || []) end)
    Application.put_env(:barkpark, ResultCache, Keyword.merge(prior || [], kv))
  end

  test "an entry whose generation moved while it was pending is never served",
       %{scope: scope} do
    key = key!(@q, dataset: @dataset, scope_opts: scope)
    {hash, ws, _dataset} = key
    tags = ["bp:ds:#{@dataset}:type:post"]
    out = %{result_json: "[]", sync_tags: tags}
    me = self()

    # Inside the store, between the pending insert and the generation check,
    # another process commits a write of ANOTHER type in the workspace: its
    # tags miss the entry, so only the generation can catch it.
    put_config(
      pending_hook: fn ^hash ->
        send(me, {:in_table, :ets.member(Tables.current().entries, hash)})
        send(me, {:pending, ResultCache.get(key)})

        Task.async(fn ->
          ResultCache.invalidate(
            {:document_changed, %{type: "author", doc_id: "a1", workspace_id: ws}}
          )
        end)
        |> Task.await()

        send(me, {:after_write, ResultCache.get(key)})
      end
    )

    ResultCache.put(key, ResultCache.begin(key), out, tags)
    ResultCache.sync()

    assert_received {:in_table, true}
    assert_received {:pending, :miss}
    assert_received {:after_write, :miss}
    assert ResultCache.get(key) == :miss
    assert %{entries: 0} = ResultCache.stats()

    # With no write in between, the same store is published and served.
    put_config(pending_hook: nil)
    ResultCache.put(key, ResultCache.begin(key), out, tags)
    ResultCache.sync()
    assert {:ok, %{result_json: "[]"}} = ResultCache.get(key)
  end

  test "tables from before a restart cannot touch or miscount the restarted cache's",
       %{scope: scope} do
    key = key!(@q, dataset: @dataset, scope_opts: scope)
    {hash, ws, dataset} = key
    old_generation = ResultCache.begin(key)
    old = Tables.current()

    restart!()
    new = Tables.current()
    assert new.entries != old.entries and new.incarnation != old.incarnation

    assert {[%{"title" => "One"}], :miss} = groq(@q, scope)
    assert {[%{"title" => "One"}], :hit} = groq(@q, scope)
    before = ResultCache.stats()
    assert %{entries: 1} = before

    # A store, removal or invalidation interrupted by the restart and resumed
    # with the old tables fails at once and touches nothing.
    entry = {hash, ws, dataset, [:all], 2, %{result_json: "[]", sync_tags: []}}
    assert_raise ArgumentError, fn -> Tables.store(old, entry, old_generation, 60_000, nil) end
    assert_raise ArgumentError, fn -> Tables.remove(old, hash) end
    assert_raise ArgumentError, fn -> Tables.drop_all(old) end

    assert_raise ArgumentError, fn ->
      Tables.invalidate(old, {:document_changed, %{type: "post", doc_id: "p1", workspace_id: ws}})
    end

    # Handed to the new process, the old read's result is refused too.
    ResultCache.put(key, old_generation, %{result_json: "[]", sync_tags: []}, [])
    ResultCache.sync()

    assert ResultCache.stats() == before
    assert Tables.lookup(new, {:live, ws, dataset}, 0) == 1
    assert {[%{"title" => "One"}], :hit} = groq(@q, scope)
  end

  test "a writer killed between taking an entry and its cleanup leaks no accounting",
       %{scope: scope, scope_b: scope_b} do
    key = key!(@q, dataset: @dataset, scope_opts: scope)
    {hash, ws, dataset} = key
    assert {_, :miss} = groq(@q, scope)
    tables = Tables.current()
    bytes = :ets.lookup_element(tables.entries, hash, 7)

    # The writer took the entry and died before anything else ran.
    assert [_] = :ets.take(tables.entries, hash)

    # Its bytes must not evict the next entry: room for one entry, not two.
    put_config(max_bytes: bytes + div(bytes, 2))
    assert {_, :miss} = groq(@q, scope_b)
    assert {_, :hit} = groq(@q, scope_b)

    # A prune finds the orphan's rows and counters and drops them.
    ResultCache.prune()
    assert [row] = :ets.tab2list(tables.order)
    kept = elem(row, 1)
    assert kept != hash
    assert :ets.match(tables.index, {:_, :_, hash, :_}) == []
    assert Tables.lookup(tables, {:live, ws, dataset}, 0) == 0
    assert %{entries: 1, watched: 1} = ResultCache.stats()
    assert Tables.lookup(tables, :bytes, 0) == :ets.lookup_element(tables.entries, kept, 7)
  end

  test "a store and an empty-scope prune never leave an entry without its subscription",
       %{scope: scope} do
    key = key!(@q, dataset: @dataset, scope_opts: scope)
    {_hash, ws, _dataset} = key
    tags = ["bp:ds:#{@dataset}:type:post"]
    out = %{result_json: "[]", sync_tags: tags}
    pid = Process.whereis(ResultCache)

    for order <- [:store_first, :prune_first] do
      ResultCache.clear()
      # Watched with no entry yet: the scope a prune unsubscribes.
      generation = ResultCache.begin(key)
      :sys.suspend(pid)

      prune =
        try do
          if order == :store_first do
            ResultCache.put(key, generation, out, tags)
            wait_queue(pid, 1)
            prune = Task.async(&ResultCache.prune/0)
            wait_queue(pid, 2)
            prune
          else
            prune = Task.async(&ResultCache.prune/0)
            wait_queue(pid, 1)
            ResultCache.put(key, generation, out, tags)
            wait_queue(pid, 2)
            prune
          end
        after
          :sys.resume(pid)
        end

      Task.await(prune)
      stats = ResultCache.stats()

      if order == :store_first do
        assert {:ok, _} = ResultCache.get(key)
        assert %{entries: 1, watched: 1, topics: topics} = stats
        assert topics > 0
      else
        assert ResultCache.get(key) == :miss
        assert stats == %{entries: 0, watched: 0, generations: 0, topics: 0}
      end

      # A write on another node reaches this cache only through the
      # subscription: the kept entry must hear it.
      Phoenix.PubSub.broadcast(
        Barkpark.PubSub,
        Broadcast.workspace_list_topic(@dataset, ws),
        {:document_changed, %{type: "post", doc_id: "p1", workspace_id: ws}}
      )

      ResultCache.sync()
      assert ResultCache.get(key) == :miss
      assert %{entries: 0} = ResultCache.stats()
    end
  end

  defp wait_queue(pid, n, tries \\ 200) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, len} when len >= n ->
        :ok

      _ when tries > 0 ->
        Process.sleep(5)
        wait_queue(pid, n, tries - 1)
    end
  end

  defp wait_restart(old, tries \\ 100) do
    case Process.whereis(ResultCache) do
      pid when is_pid(pid) and pid != old ->
        ResultCache.sync()

      _ when tries > 0 ->
        Process.sleep(10)
        wait_restart(old, tries - 1)
    end
  end

  test "now() is found in the parsed query, through comments; a $now param is not now()",
       %{token: t} do
    q = "count(*[_type == \"post\" && dateTime(_updatedAt) < dateTime::now // later\n()])"
    assert {1, :bypass} = query(t, q)
    assert {1, :bypass} = query(t, q)

    pq = ~s|count(*[_type == "post" && title != $now])|
    assert {1, :miss} = query(t, pq, %{"$now" => ~s("x")})
    assert {1, :hit} = query(t, pq, %{"$now" => ~s("x")})
  end

  test "subscriptions and counters go with the last entry of their scope", %{token: t} do
    query(t, @q)
    assert %{entries: 1, watched: 1, generations: 1, topics: topics} = ResultCache.stats()
    assert topics > 0

    ResultCache.clear()
    assert ResultCache.stats() == %{entries: 0, watched: 0, generations: 0, topics: 0}

    # Expiry, then a prune, drops them too.
    prior = Application.get_env(:barkpark, Barkpark.Groq.ResultCache)
    on_exit(fn -> Application.put_env(:barkpark, Barkpark.Groq.ResultCache, prior || []) end)
    Application.put_env(:barkpark, Barkpark.Groq.ResultCache, ttl_ms: 0)

    query(t, @q)
    assert %{watched: 1} = ResultCache.stats()
    ResultCache.prune()
    assert ResultCache.stats() == %{entries: 0, watched: 0, generations: 0, topics: 0}
  end

  test "a query that reads now() is never cached", %{token: t} do
    q = ~s|{"n": count(*[_type == "post" && dateTime(_updatedAt) < dateTime(now())])}|
    assert {%{"n" => 1}, :bypass} = query(t, q)
    assert {%{"n" => 1}, :bypass} = query(t, q)
  end

  test "memory is bounded: past :max_entries the oldest entries go", %{token: t} do
    prior = Application.get_env(:barkpark, Barkpark.Groq.ResultCache)
    Application.put_env(:barkpark, Barkpark.Groq.ResultCache, max_entries: 3)
    on_exit(fn -> Application.put_env(:barkpark, Barkpark.Groq.ResultCache, prior || []) end)

    for i <- 1..6, do: query(t, ~s|*[_type == "post"][0...#{i}]{_id}|)
    assert ResultCache.size() <= 3

    # The newest is still there, the first is gone.
    assert {_, :hit} = query(t, ~s|*[_type == "post"][0...6]{_id}|)
    assert {_, :miss} = query(t, ~s|*[_type == "post"][0...1]{_id}|)
  end
end
