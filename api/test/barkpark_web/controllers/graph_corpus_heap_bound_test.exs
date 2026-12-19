defmodule BarkparkWeb.GraphCorpusHeapBoundTest do
  @moduledoc """
  `/v1/graph` derives the corpus ONE TYPE AT A TIME — the peak-heap bound.

  WHAT THIS MEASURES AND WHY IT IS NOT A LATENCY TEST. `derive_graph_corpus/2`
  read every type's published documents into a `doc_lists` list and held that
  list live across the whole derivation (the edge phase zipped over it, and the
  budget + Jason phases ran after that). Every document carries its full decoded
  `content` map; the response keeps four fields per node. So the request process
  held the ENTIRE published corpus resident while it built and encoded a
  response two orders of magnitude smaller.

  Measured from outside the BEAM on guerrilla (dr-bl-w9): three natural
  /v1/graph calls moved beam.smp RSS +684 MB / +568 MB / +646 MB off a
  403-446 MB idle floor on a 3,819 MB box, and both OOM kills in that window
  shot beam.smp itself. #10016's `dangling: :skip` deleted the per-reference
  existence round trips — the POOL-TIMEOUT story — and changed none of this.

  THE ASSERTION IS ON THE REQUEST PROCESS'S RETAINED HEAP, not on RSS: RSS is
  the whole VM and is not attributable to one call inside a test.
  `Phoenix.ConnTest` dispatches the endpoint IN THE CALLER, so the test
  process's heap IS the derivation's heap. A garbage-collection trace on it
  reports the live data left after EVERY major collection during the request —
  what the derivation actually holds, read at every point the VM itself sized
  the heap, so no collection can be missed.

  WHY NOT THE ALLOCATED PEAK (#22946). This test used to poll
  `process_info(:memory)` from a 1 ms sampler and assert on the largest
  reading. That reading is the size of the heap BLOCKS the VM has allocated,
  not what is live in them, and block sizes come off a growth table in ~1.6x
  steps: one major collection landing a step higher moves it by 60% with the
  retained data unchanged. Over 51 runs on the fixture below (one type =
  1,570,192 B) the sampled growth read 1.62x-3.33x one type idle and
  2.31x-3.77x under 3x scheduler contention, the allocator's true top read
  3.38x-3.78x, and the live set never read above 1.05x. The old 5x
  ceiling sat one table step above that top, and on main it failed once.

  THE DISCRIMINATOR IS SHAPE, NOT SIZE. The corpus below is @types types of
  @docs_per_type documents each. Holding every type at once costs
  @types x (one type's documents); holding one at a time costs one type's
  documents plus the projected nodes. The ceiling asserted here sits between
  those two, so it cannot pass by accident on a fast machine or a small heap.

  RED-WITHOUT PROOF (rerun it before trusting this file): keep each page's
  `docs` live in the accumulator of `fold_corpus_type/8` in
  `BarkparkWeb.GraphController.Corpus` (the shape the old `doc_lists` phase
  had) and this test fails with a retained set several times the ceiling. The
  measured numbers are in the PR body.
  """

  use BarkparkWeb.ConnCase, async: false

  # The fixture publishes @types x @docs_per_type documents and the derivation
  # then walks all of them; on a loaded shared test database that is well past
  # ExUnit's 60s default AND past the sandbox's ownership ceiling — the second
  # one surfaces as a DBConnection.OwnershipError mid-derivation, not as a
  # timeout. Both are fixture cost, not a slow assertion.
  @moduletag timeout: 300_000
  @moduletag ownership_timeout: 300_000

  alias Barkpark.{Auth, Content, TenancyFixtures}

  @admin_token "barkpark-test-graph-heap-admin"
  @dataset "production"

  # 12 types x 40 documents. The per-type cap is 1000 and the node budget 2000,
  # so 320 nodes trips neither — this test measures the derivation, not the
  # truncation passes.
  @types 12
  @docs_per_type 40

  # Each document's content is a map of many SMALL values. Small binaries live
  # ON the process heap; a single large binary would be refcounted OFF it and
  # `process_info(:memory)` would not see the corpus at all — which is exactly
  # how this test could have been vacuous.
  @fields_per_doc 120

  setup do
    Barkpark.LabelFixtures.register_tags!(@dataset)

    {:ok, _} =
      Auth.create_token(@admin_token, "graph-heap-admin", @dataset, ["read", "write", "admin"])

    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    types =
      for i <- 1..@types do
        name = "heapt#{i}"

        {:ok, _} =
          Content.upsert_schema(
            %{"name" => name, "title" => "Heap #{i}", "visibility" => "public", "fields" => []},
            @dataset,
            scope
          )

        name
      end

    for type <- types, n <- 1..@docs_per_type do
      doc_id = "#{type}-#{n}"

      content =
        for f <- 1..@fields_per_doc, into: %{} do
          {"f#{f}", "v#{f}-#{doc_id}-padpadpadpadpadpadpadpad"}
        end

      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => doc_id, "title" => "T-#{doc_id}", "content" => content},
          @dataset,
          scope
        )

      {:ok, _} = Content.publish_document(doc_id, type, @dataset, scope)
    end

    %{scope: scope, types: types}
  end

  # Run `fun` with a garbage-collection trace on the calling process and report
  # the largest live set (heap + old heap, in bytes) seen at the end of any
  # major collection, plus the largest allocated block total seen at the start
  # of any collection. Only the first is asserted on; see the moduledoc.
  defp trace_heap(fun) do
    parent = self()

    tracer =
      spawn(fn ->
        loop = fn loop, live, alloc ->
          receive do
            {:trace, _, :gc_major_end, info} ->
              loop.(loop, max(live, info[:heap_size] + info[:old_heap_size]), alloc)

            {:trace, _, event, info} when event in [:gc_minor_start, :gc_major_start] ->
              blocks = info[:heap_block_size] + info[:old_heap_block_size] + info[:mbuf_size]
              loop.(loop, live, max(alloc, blocks))

            {:trace, _, _, _} ->
              loop.(loop, live, alloc)

            :stop ->
              words = :erlang.system_info(:wordsize)
              send(parent, {:heap, live * words, alloc * words})
          end
        end

        loop.(loop, 0, 0)
      end)

    :erlang.trace(self(), true, [:garbage_collection, {:tracer, tracer}])

    result =
      try do
        fun.()
      after
        :erlang.trace(self(), false, [:garbage_collection])
      end

    send(tracer, :stop)

    receive do
      {:heap, live, alloc} -> {result, live, alloc}
    after
      5_000 -> flunk("the garbage-collection tracer never reported")
    end
  end

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  test "the corpus derivation's peak heap is bounded by ONE type, not the corpus", %{
    conn: conn,
    scope: scope
  } do
    # The control: one type's documents, decoded, as the fold sees them. This is
    # measured, not guessed, so the ceiling below is derived from the machine
    # this test runs on rather than from a constant someone tuned once.
    :erlang.garbage_collect()
    {:memory, before_mem} = :erlang.process_info(self(), :memory)

    one_type_docs =
      Content.list_documents(
        "heapt1",
        @dataset,
        [limit: 1000, perspective: :published] ++ scope
      )

    # Collect while `one_type_docs` is still LIVE — the assert BELOW is what
    # keeps it live across the collect, so this is the RETAINED cost of one
    # type's documents and not decode garbage a GC would drop. Reorder those two
    # lines and the compiler drops the binding at the collect and the cost reads
    # ZERO; the > 100_000 guard is what caught exactly that.
    :erlang.garbage_collect()
    {:memory, with_one_type} = :erlang.process_info(self(), :memory)
    one_type_cost = with_one_type - before_mem

    assert length(one_type_docs) == @docs_per_type,
           "fixture did not publish #{@docs_per_type} documents — the ceiling would be nonsense"

    assert one_type_cost > 100_000,
           "one type's documents cost only #{one_type_cost} bytes of heap — the fixture is too " <>
             "small for this test to discriminate anything"

    :erlang.garbage_collect()
    {:memory, baseline} = :erlang.process_info(self(), :memory)

    {resp, live, alloc} =
      trace_heap(fn -> conn |> bearer(@admin_token) |> get("/v1/graph") end)

    assert resp.status == 200
    body = Jason.decode!(resp.resp_body)
    assert body["ok"] == true

    nodes = body["nodes"]

    assert length(nodes) >= @types * @docs_per_type,
           "the response is missing nodes — a cheap derivation that lost documents is not a fix"

    assert live > 0, "no major collection ran during the request — the trace measured nothing"

    growth = live - baseline

    IO.puts(
      "graph-heap-bound: one_type_cost=#{one_type_cost} baseline=#{baseline} live=#{live} " <>
        "growth=#{growth} nodes=#{length(nodes)} ratio=#{Float.round(growth / one_type_cost, 2)} " <>
        "alloc_ratio=#{Float.round((alloc - baseline) / one_type_cost, 2)}"
    )

    # The ceiling: THREE times one type's retained documents. MEASURED, not
    # picked — over 51 runs, idle and under 3x scheduler contention, the live
    # set read 0.63x-1.05x one type on this code (p50 1.01x-1.03x); with each page's `docs` kept
    # live (the old shape) it reads 8.71x. A major collection can run before
    # the last pages arrive, so the red reading is a lower bound on what was
    # held, not 12x. If you widen the fixture, RE-MEASURE: a ceiling that both
    # sides satisfy is not a test.
    ceiling = one_type_cost * 3

    assert growth < ceiling,
           """
           /v1/graph's request process retained #{growth} bytes over a #{baseline}-byte baseline
           after a major collection. One type's documents cost #{one_type_cost} bytes; the ceiling
           is #{ceiling} (#{@types} types, so materialising all of them costs up to
           #{@types * one_type_cost}). A retained set at or above the ceiling means the derivation
           is holding more than one type's documents at a time — the corpus is materialised in the
           request heap again.
           """
  end
end
