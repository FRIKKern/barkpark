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
  3.38x-3.78x. The old 5x ceiling sat one table step above that top, and on
  main it failed once.

  ONE UNIT FOR EVERY NUMBER. The baseline, the one-type control and the request
  are all read the same way: the live words a `gc_major_end` trace event
  reports (heap + old heap, times the word size). Mixing a live reading with an
  allocated `process_info(:memory)` one would fold block slack into the ratio.

  THE DISCRIMINATOR IS SHAPE, NOT SIZE. The corpus below is @types types of
  @docs_per_type documents each. Holding every type at once costs
  @types x (one type's documents); holding one at a time costs one type's
  documents plus the projected nodes. The ceiling asserted here sits between
  those two, so it cannot pass by accident on a fast machine or a small heap.

  RED-WITHOUT PROOF (rerun it before trusting this file): keep each page's
  `docs` live in the request process inside `fold_corpus_type/8` in
  `BarkparkWeb.GraphController.Corpus` (the shape the old `doc_lists` phase
  had; `Process.put({:held, type, offset}, docs)` after the page read does
  it) and this test fails with a retained set several times the ceiling
  (12.56x one type with every page held, against the 3x ceiling).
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
  # the heap trace would not see the corpus at all — which is exactly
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

  # Run `fun` with a garbage-collection trace on the calling process and report,
  # in bytes, the live set (heap + old heap) at the end of the LARGEST and of the
  # LAST major collection during `fun`, plus the largest allocated block total
  # seen at the start of any collection. Every number this test compares comes
  # from here, so all of them are the same unit: post-major-GC live words.
  # Only the live numbers are asserted on; see the moduledoc.
  defp trace_heap(fun) do
    parent = self()

    tracer =
      spawn(fn ->
        # A tracer that outlives its test would sit in the VM forever: watch the
        # parent and leave with it.
        mon = Process.monitor(parent)

        loop = fn loop, max_live, last_live, alloc ->
          receive do
            {:trace, ^parent, :gc_major_end, info} ->
              live = info[:heap_size] + info[:old_heap_size]
              loop.(loop, max(max_live, live), live, alloc)

            {:trace, ^parent, event, info} when event in [:gc_minor_start, :gc_major_start] ->
              blocks = info[:heap_block_size] + info[:old_heap_block_size] + info[:mbuf_size]
              loop.(loop, max_live, last_live, max(alloc, blocks))

            {:trace, _, _, _} ->
              loop.(loop, max_live, last_live, alloc)

            {:stop, ^parent} ->
              w = :erlang.system_info(:wordsize)
              send(parent, {:heap, self(), max_live * w, last_live * w, alloc * w})

            {:DOWN, ^mon, :process, ^parent, _} ->
              :ok
          end
        end

        loop.(loop, 0, 0, 0)
      end)

    try do
      :erlang.trace(self(), true, [:garbage_collection, {:tracer, tracer}])
      result = fun.()
      :erlang.trace(self(), false, [:garbage_collection])

      # Every GC event emitted before the trace was switched off is in the
      # tracer's mailbox once this acknowledgement arrives — only then is
      # `:stop` guaranteed to land behind the last of them.
      ref = :erlang.trace_delivered(self())

      receive do
        {:trace_delivered, _, ^ref} -> :ok
      after
        5_000 -> flunk("the garbage-collection trace was never delivered")
      end

      send(tracer, {:stop, self()})

      receive do
        {:heap, ^tracer, max_live, last_live, alloc} -> {result, max_live, last_live, alloc}
      after
        5_000 -> flunk("the garbage-collection tracer never reported")
      end
    after
      # Normal return, flunk or exception alike: no trace and no tracer left.
      :erlang.trace(self(), false, [:garbage_collection])
      Process.exit(tracer, :kill)
    end
  end

  # The live set of the calling process right now, in bytes, read off the
  # trace of one forced major collection — the same instrument as the request.
  defp live_bytes_after(fun) do
    {result, _max, last, _alloc} =
      trace_heap(fn ->
        r = fun.()
        :erlang.garbage_collect()
        r
      end)

    {result, last}
  end

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  test "the corpus derivation's peak heap is bounded by ONE type, not the corpus", %{
    conn: conn,
    scope: scope
  } do
    # The control: one type's documents, decoded, as the fold sees them. This is
    # measured, not guessed, so the ceiling below is derived from the machine
    # this test runs on rather than from a constant someone tuned once. Both
    # readings are post-major-GC live words off the same trace as the request.
    {:ok, before_live} = live_bytes_after(fn -> :ok end)

    # `live_bytes_after/1` collects while the returned documents are still LIVE,
    # so this is the RETAINED cost of one type's documents and not decode
    # garbage a GC would drop. The > 100_000 guard catches a reading of ZERO.
    {one_type_docs, with_one_type} =
      live_bytes_after(fn ->
        Content.list_documents(
          "heapt1",
          @dataset,
          [limit: 1000, perspective: :published] ++ scope
        )
      end)

    one_type_cost = with_one_type - before_live

    assert length(one_type_docs) == @docs_per_type,
           "fixture did not publish #{@docs_per_type} documents — the ceiling would be nonsense"

    assert one_type_cost > 100_000,
           "one type's documents cost only #{one_type_cost} bytes of heap — the fixture is too " <>
             "small for this test to discriminate anything"

    {:ok, baseline} = live_bytes_after(fn -> :ok end)

    {resp, live, _last, alloc} =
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

    # The ceiling: THREE times one type's retained documents, every number in
    # post-major-GC live bytes. MEASURED, not picked — over 50 runs on this code
    # (one type = ~1,089,000 B live) the request's live set read 0.60x-1.52x one
    # type (p50 1.47x, p95 1.51x); with every page's `docs` kept live in the
    # request process it reads 12.56x. If you widen the fixture, RE-MEASURE: a
    # ceiling that both sides satisfy is not a test.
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
