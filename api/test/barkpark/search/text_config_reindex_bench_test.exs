defmodule Barkpark.Search.TextConfigReindexBenchTest do
  @moduledoc """
  gh-23003 [3]: switching a dataset of 30,000 documents to `norwegian`
  reindexes it online. Runs on purpose, not in the default lane (it commits
  30,000 rows to the shared test database and takes tens of seconds):

      mix test --include text_config_bench test/barkpark/search/text_config_reindex_bench_test.exs

  While the reindex runs, a reader searches the dataset and a writer edits its
  documents, each on its own connection, and a third connection samples
  `pg_locks` and `pg_stat_activity`. The test fails when any session holds a
  lock on `documents` that blocks reads or writes, when a reader or writer
  waits on a lock, when either of them got no work done during the reindex,
  or when a row is left without its language vector. It prints the timings.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Search.{TextConfig, TextConfigReindex}

  @moduletag :text_config_bench
  @moduletag timeout: 600_000

  @n 30_000
  @batch 1_000
  @admin %CallerContext{principal_type: :api_token, is_admin: true}
  @strong ~w(ShareLock ShareRowExclusiveLock ExclusiveLock AccessExclusiveLock)

  setup %{dataset: dataset} do
    %{rows: [[project_id]]} =
      Repo.query!(
        "SELECT id::text FROM projects WHERE slug = 'default' ORDER BY inserted_at LIMIT 1"
      )

    %{rows: [[dataset_id]]} =
      Repo.query!(
        """
        INSERT INTO datasets (id, slug, name, project_id, inserted_at, updated_at)
        VALUES (gen_random_uuid(), $1, $1, $2::text::uuid, now(), now())
        RETURNING id::text
        """,
        [dataset, project_id]
      )

    # Runs before the case's own purge: the documents first, then the row they
    # point at, then a re-read so a leftover reds here.
    on_exit(fn ->
      Repo.query!("DELETE FROM documents WHERE dataset_id = $1::text::uuid", [dataset_id])
      Repo.query!("DELETE FROM datasets WHERE id = $1::text::uuid", [dataset_id])

      %{rows: [[docs, sets]]} =
        Repo.query!(
          """
          SELECT (SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid),
                 (SELECT count(*) FROM datasets WHERE id = $1::text::uuid)
          """,
          [dataset_id]
        )

      if docs + sets > 0, do: raise("bench teardown left #{docs} documents, #{sets} datasets")
    end)

    seed!(dataset, dataset_id, project_id)
    {:ok, dataset_id: dataset_id}
  end

  # Synthetic Norwegian books: every 10th has "bok" in its body, every 7th
  # "roman" in its category, and every one a few hundred bytes of folded and
  # unfolded words, an author and a title with æ/ø/å.
  defp seed!(dataset, dataset_id, project_id) do
    Repo.query!(
      """
      INSERT INTO documents (id, doc_id, type, dataset, dataset_id, project_id, title, status,
                             content, inserted_at, updated_at, rev)
      SELECT gen_random_uuid(), 'b' || g, 'book', $1, $2::text::uuid, $3::text::uuid,
             'Blåbærturen ' || g, 'published',
             jsonb_build_object(
               'author', 'Forfatter Nesbø ' || (g % 500),
               'category', CASE WHEN g % 7 = 0 THEN 'roman' ELSE 'sakprosa' END,
               'slug', 'item' || g,
               'body', CASE WHEN g % 10 = 0 THEN 'Dette er en bok. ' ELSE 'Dette er en tekst. ' END
                       || repeat('Kjærlighet og økonomi på fjellet, ærlig talt. ', 8) || g),
             now(), now(), md5(g::text)
      FROM generate_series(1, $4::int) AS g
      """,
      [dataset, dataset_id, project_id, @n],
      timeout: :infinity
    )

    Repo.query!("ANALYZE documents", [], timeout: :infinity)
  end

  defp search_count(dataset, q) do
    {_hits, n, _} = Content.search_documents(q, dataset, caller_context: @admin, limit: 10)
    n
  end

  # Runs `fun` in a loop on its own connection until told to stop; returns
  # `{microseconds, result}` of each call.
  defp loop(fun) do
    Task.async(fn ->
      Repo.checkout(fn -> loop(fun, 0, []) end, timeout: :infinity)
    end)
  end

  defp loop(fun, i, acc) do
    receive do
      :stop -> acc
    after
      0 ->
        {us, result} = :timer.tc(fn -> fun.(i) end)
        loop(fun, i + 1, [{us, result} | acc])
    end
  end

  defp stop(task) do
    send(task.pid, :stop)
    Task.await(task, :infinity)
  end

  defp ms(us), do: Float.round(us / 1000, 1)

  defp summary(runs) do
    sorted = runs |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    n = length(sorted)
    p = fn q -> ms(Enum.at(sorted, min(n - 1, trunc(q * n)))) end
    "n=#{n} p50=#{p.(0.5)}ms p95=#{p.(0.95)}ms max=#{ms(List.last(sorted))}ms"
  end

  test "30k documents switch to norwegian online", %{dataset: dataset, dataset_id: dataset_id} do
    assert search_count(dataset, "bøkene") == 0
    before = for _ <- 1..5, do: elem(:timer.tc(fn -> search_count(dataset, "bok") end), 0)
    assert search_count(dataset, "bok") == div(@n, 10)

    {:ok, %{from: "english", to: "norwegian"}} = TextConfig.put(dataset_id, "norwegian")

    reader = loop(fn _ -> search_count(dataset, "bok") end)

    writer =
      loop(fn i ->
        Repo.query!(
          "UPDATE documents SET content = content || jsonb_build_object('edit', $2::int) WHERE dataset = $1 AND doc_id = $3",
          [dataset, i, "b#{rem(i * 7919, @n) + 1}"]
        )
      end)

    # A writer may wait for the row lock of the batch that holds its row
    # (wait_event `transactionid` or `tuple`, and a `tuple` lock in pg_locks);
    # that is counted, not failed. A table lock that blocks reads or writes,
    # or a wait for a table lock (`relation`), is a failure.
    sampler =
      loop(fn _ ->
        %{rows: [row]} =
          Repo.query!(
            """
            SELECT (SELECT count(*) FROM pg_locks
                    WHERE locktype = 'relation' AND relation = 'documents'::regclass
                      AND granted AND mode = ANY($1)),
                   (SELECT count(*) FROM pg_stat_activity
                    WHERE datname = current_database() AND wait_event_type = 'Lock'
                      AND wait_event = 'relation'),
                   (SELECT count(*) FROM pg_stat_activity
                    WHERE datname = current_database() AND wait_event_type = 'Lock'
                      AND wait_event <> 'relation')
            """,
            [@strong]
          )

        Process.sleep(5)
        row
      end)

    batches = :ets.new(:batches, [:public, :bag])

    stats =
      TextConfigReindex.run(dataset_id,
        batch: @batch,
        on_batch: fn b -> :ets.insert(batches, {b.ms}) end
      )

    reads = stop(reader)
    writes = stop(writer)
    samples = stop(sampler)

    %{rows: [[strong_after]]} =
      Repo.query!(
        "SELECT count(*) FROM pg_locks WHERE locktype = 'relation' AND relation = 'documents'::regclass AND mode = ANY($1)",
        [@strong]
      )

    batch_ms = batches |> :ets.tab2list() |> Enum.map(&elem(&1, 0)) |> Enum.sort()

    %{rows: [[missing]]} =
      Repo.query!(
        "SELECT count(*) FROM documents WHERE dataset_id = $1::text::uuid AND search_vector_lang IS NULL",
        [dataset_id]
      )

    after_ms = for _ <- 1..5, do: elem(:timer.tc(fn -> search_count(dataset, "bok") end), 0)
    found = search_count(dataset, "bøkene")
    romans = search_count(dataset, "romaner")

    IO.puts("""

    gh-23003 reindex bench: #{@n} documents, batch #{@batch}
      reindex        #{stats.ms} ms, #{stats.batches} batches, #{stats.rows} rows, #{stats.written} written
      batch time     p50=#{Enum.at(batch_ms, div(length(batch_ms), 2))}ms max=#{stats.max_batch_ms}ms
      search before  #{before |> Enum.map(&ms/1) |> inspect()}
      reader during  #{summary(reads)}
      writer during  #{summary(writes)}
      lock samples   #{length(samples)}: strong table locks seen #{Enum.count(samples, fn {_, [s, _, _]} -> s > 0 end)}, table-lock waits #{Enum.count(samples, fn {_, [_, w, _]} -> w > 0 end)}, row-lock waits #{Enum.count(samples, fn {_, [_, _, r]} -> r > 0 end)}
      search after   #{after_ms |> Enum.map(&ms/1) |> inspect()}
      after          'bøkene' -> #{found} hits, 'romaner' -> #{romans} hits, #{missing} rows without a vector
    """)

    assert stats.rows == @n and stats.batches == div(@n, @batch)
    assert missing == 0
    assert found == div(@n, 10)
    assert romans == div(@n, 7)
    assert length(reads) > 0 and length(writes) > 0

    assert Enum.all?(reads, fn {_us, count} -> count == div(@n, 10) end),
           "concurrent 'bok' searches dropped hits during reindex: #{inspect(Enum.reject(reads, fn {_, c} -> c == div(@n, 10) end) |> Enum.take(5))}"

    assert length(samples) > 10
    assert strong_after == 0

    flagged = for {_us, [s, w, _r]} <- samples, s > 0 or w > 0, do: {s, w}

    assert flagged == [],
           "table locks or table-lock waits during the reindex: #{inspect(flagged)}"
  end
end
