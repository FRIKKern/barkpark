defmodule BarkparkWeb.GraphController.Corpus do
  @moduledoc """
  The `GET /v1/graph` whole-dataset corpus derivation behind
  `BarkparkWeb.GraphController.graph_corpus/2` (its `derive_graph_corpus/2`),
  and the caller-keyed schema-visibility clamp the derived graph reads share.
  Split out of `GraphController` unchanged (decision 0021): this builds the
  response body; the controller renders it.
  """

  alias Barkpark.Content

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # ─── GET /v1/graph (whole-dataset corpus graph) ─────────────────────────
  #
  # Returns EVERY published node + EVERY reference edge in the dataset so the
  # Web finder can render the full interactive graph as its landing view (the
  # Obsidian "show the whole vault" surface). Built on the LIVE corpus extractor
  # (slug-keyed, projection-independent) so node ids and edge endpoints share
  # ONE id space (the published doc-id). Orphans are included on purpose — like
  # Obsidian's showOrphans. A node budget guards a pathological corpus; the
  # tenancy + dataset scope ride scope_opts/request_dataset exactly like the
  # sibling graph actions.
  #
  # TWO ceilings, BOTH reported honestly (stw9-backlog-graph-server-honesty):
  #   - per_type_cap  — the per-type page ceiling (the list_documents hard cap).
  #     Deliberately NOT lifted: one derivation already costs ~9.6k queries and
  #     lifting the cap multiplies the dominant per-document term (the N+1 is
  #     filed separately as stw10-backlog-graph-n-plus-one). When a type's list
  #     comes back at the cap, one COUNT confirms whether more exist.
  #   - node_budget   — the whole-graph node ceiling. When it fires, edges are
  #     re-filtered to the SURVIVING node set so no edge endpoint dangles
  #     (previously the take dropped the phantom tail while every edge kept
  #     pointing at it).
  # `truncated` goes true whenever EITHER ceiling fired — clients (graph.ts)
  # discard `truncation_reason` unless `truncated` is true, so the flag is
  # load-bearing. Both values are config-overridable for tests only.
  @graph_corpus_node_budget 2000
  @graph_corpus_per_type_limit 1000

  # HOW MUCH OF ONE TYPE IS RESIDENT AT ONCE. `list_documents/3` returns a
  # type's whole page in one shot, so "one type at a time" still means up to
  # @graph_corpus_per_type_limit fully-decoded documents live together — and on
  # a corpus dominated by one large type that IS the peak. The fold walks each
  # type in pages of this size instead, so the bound is one PAGE of decoded
  # documents, not one type of them, and it no longer moves when a single type
  # grows.
  @graph_corpus_page_size 200

  @doc """
  Derives the `GET /v1/graph` body for `dataset`: `{:ok, body}`, or
  `{:error, message}` for a bad `types=` (the controller's 400).
  """
  def derive(conn, dataset, params) do
    per_type_limit = graph_corpus_per_type_limit()

    # per-type limit (default: the list_documents hard cap) so the corpus isn't
    # silently truncated at the default page size of 100 — BOTH the node list
    # and corpus_edges read through this opts.
    opts =
      scope_opts(conn) |> Keyword.put(:dataset, dataset) |> Keyword.put(:limit, per_type_limit)

    list_opts = Keyword.put(opts, :perspective, :published)

    # Keep the schema STRUCTS, not just their names: they are threaded into the
    # edge fold below as a prefetch. `extract_edges/2` used to re-read this same
    # invariant list once PER DOCUMENT — 4096 identical queries on the live
    # corpus, the dominant cost behind a measured 34s first paint.
    schemas = Content.list_schemas(dataset, opts) |> visible_schemas(conn)
    all_types = Enum.map(schemas, & &1.name)

    case parse_graph_types(params["types"], all_types) do
      {:error, message} ->
        {:error, message}

      {:ok, types} ->
        # ONE PAGE OF ONE TYPE AT A TIME — this fold IS the peak-heap bound.
        #
        # It used to read every type's documents into a `doc_lists` list and
        # hold that list live across the WHOLE derivation, because the edge
        # phase zipped over it afterwards and the budget/encode phases ran after
        # that. `doc_lists` is every published document of every type (cap
        # @graph_corpus_per_type_limit = 1000/type) with each document's full
        # decoded `content` map attached — the response keeps only
        # {id, doc_id, type, title} per node and {from_id, to_id, kind} per
        # edge, but the whole corpus stayed REACHABLE until the function
        # returned, including while Jason encoded the response.
        #
        # MEASURED from outside the BEAM on guerrilla (dr-bl-w9): three natural
        # /v1/graph calls moved beam.smp RSS +684 MB / +568 MB / +646 MB, each
        # within 2-4 s off a 403-446 MB idle floor, on a 3,819 MB two-core box;
        # both OOM kills in that 24 h window shot beam.smp itself.
        #
        # #10016 IS NOT THIS FIX. Its `dangling: :skip` (still set below) killed
        # ~1,300-2,300 serial per-reference existence round trips and the pool
        # connection they held — that is the POOL-TIMEOUT story. It nils a
        # per-edge boolean whose query results were already discarded; it does
        # not change what stays resident. This changes what stays resident.
        #
        # Documents are now live only for the page they arrived in — see
        # `fold_corpus_type/8`, which owns the paging, the projection and the
        # collect. Peak is one PAGE of decoded documents plus the projected
        # result, not the sum over every type; a single type growing no longer
        # moves it either.
        #
        # SEMANTICS ARE UNCHANGED, deliberately: same `types` order, same
        # FIRST-wins de-duplication (node by id, edge by {from_id, to_id,
        # field}), the same per-type ceiling, and the budget + edge-honesty
        # passes below are untouched. The truncation SIGNAL changed instrument
        # (a `has_more` probe row instead of a `count_documents/3` query) and
        # not meaning: it is still "this type has more rows than the cap".
        #
        # `dangling: :skip` — the OPT-IN escape from `extract_edges/2`'s
        # per-target existence query. This path NEVER reads that boolean: the
        # edge projection keeps only from_id/to_id/kind, and the phantom-node
        # pass answers "does the target exist?" in memory off `node_ids`. The
        # flag is local to THIS call site — /v1/graph/dangling (Graph.dangling/1),
        # EdgeProjector and corpus_edges/3 read through the unchanged `:resolve`
        # default and keep resolving.
        #
        # The schema STRUCTS (not just their names) are threaded in as a
        # prefetch: `extract_edges/2` used to re-read this same invariant list
        # once PER DOCUMENT — 4096 identical queries on the live corpus, the
        # dominant cost behind a measured 34s first paint.
        # `:visible_to` — no edge over a reference field this caller may not
        # read (task-855e091e60d5c008).
        edge_opts =
          opts
          |> Keyword.put(:schemas, schemas)
          |> Keyword.put(:dangling, :skip)
          |> Keyword.put(:visible_to, Barkpark.Content.CallerContext.from_conn(conn))

        page_size = graph_corpus_page_size()

        {rev_nodes, rev_edges, node_ids, _edge_keys, per_type_capped} =
          Enum.reduce(types, {[], [], MapSet.new(), MapSet.new(), false}, fn type, acc ->
            fold_corpus_type(
              type,
              dataset,
              list_opts,
              edge_opts,
              per_type_limit,
              page_size,
              0,
              acc
            )
          end)

        real_nodes = Enum.reverse(rev_nodes)
        raw_edges = Enum.reverse(rev_edges)

        edges =
          Enum.map(raw_edges, fn e ->
            %{
              from_id: e.from_id,
              to_id: e.to_id,
              kind: e.kind || "references",
              weight: nil,
              plugin_source: nil
            }
          end)

        phantom_nodes =
          raw_edges
          |> Enum.reject(fn e -> MapSet.member?(node_ids, e.to_id) end)
          |> Enum.map(& &1.to_id)
          |> Enum.uniq()
          |> Enum.map(fn tid -> %{id: tid, doc_id: tid, type: nil, title: tid, phantom: true} end)

        all_nodes = real_nodes ++ phantom_nodes
        node_budget = graph_corpus_node_budget()
        over_budget = length(all_nodes) > node_budget
        nodes = if over_budget, do: Enum.take(all_nodes, node_budget), else: all_nodes

        # Edge honesty: only edges whose BOTH endpoints survived the budget.
        # Under budget this is a no-op (every to_id has a real or phantom node);
        # over budget it kills the orphaned-edge class the old code shipped.
        kept_ids = MapSet.new(nodes, & &1.id)

        edges =
          Enum.filter(edges, fn e ->
            MapSet.member?(kept_ids, e.from_id) and MapSet.member?(kept_ids, e.to_id)
          end)

        {:ok,
         %{
           ok: true,
           dataset: dataset,
           nodes: nodes,
           edges: edges,
           truncated: per_type_capped or over_budget,
           truncation_reason: graph_truncation_reason(per_type_capped, over_budget)
         }}
    end
  end

  # ONE PAGE OF ONE TYPE AT A TIME — the peak-heap bound, tail-recursive.
  #
  # Each page is projected to node maps ({id, doc_id, type, title, phantom}) and
  # edge maps ({from_id, to_id, kind}) as it is read, de-duplicated against the
  # carried MapSets, and then dropped. `docs` is dead by the time the collect
  # runs, so the page's decoded documents are reclaimed BEFORE the next page is
  # read rather than whenever an allocation happens to trigger a GC — which on
  # this path used to be after the corpus was already resident.
  #
  # The per-type ceiling is enforced by `take` (never read past
  # `per_type_limit`), and the TRUNCATION SIGNAL is now exact and free:
  # `list_documents_page/3` costs one extra row to say whether anything exists
  # past the page, so `capped` is set when a page ends AT the ceiling with more
  # rows behind it. That replaces the separate `count_documents/3` probe the
  # single-shot read needed.
  #
  # HONEST LIMIT: offset paging over `updated_at_desc` can skip or repeat a row
  # if the corpus is written to mid-derivation. Repeats are absorbed by the
  # de-duplication sets; a skip is the same class of imprecision the 1000-row
  # per-type cap already shipped, and the response says `truncated` either way.
  defp fold_corpus_type(
         type,
         dataset,
         list_opts,
         edge_opts,
         per_type_limit,
         page_size,
         offset,
         acc
       ) do
    {nodes_acc, edges_acc, seen_nodes, seen_edges, capped} = acc
    take = min(page_size, per_type_limit - offset)

    if take <= 0 do
      acc
    else
      page_opts = list_opts |> Keyword.put(:limit, take) |> Keyword.put(:offset, offset)
      {docs, has_more} = Content.list_documents_page(type, dataset, page_opts)
      read = length(docs)
      titles = Content.Graph.Visibility.titles(docs, edge_opts)

      {nodes_acc, seen_nodes} =
        Enum.reduce(docs, {nodes_acc, seen_nodes}, fn d, {acc_n, seen} ->
          pid = Content.published_id(d.doc_id)

          if MapSet.member?(seen, pid) do
            {acc_n, seen}
          else
            node = %{
              id: pid,
              doc_id: pid,
              type: d.type,
              title: titles[d.id] || pid,
              phantom: false
            }

            {[node | acc_n], MapSet.put(seen, pid)}
          end
        end)

      {edges_acc, seen_edges} =
        docs
        |> Content.corpus_edges_for_docs(dataset, edge_opts)
        |> Enum.reduce({edges_acc, seen_edges}, fn e, {acc_e, seen} ->
          key = {e.from_id, e.to_id, e.field}

          if MapSet.member?(seen, key) do
            {acc_e, seen}
          else
            {[%{from_id: e.from_id, to_id: e.to_id, kind: e.kind} | acc_e], MapSet.put(seen, key)}
          end
        end)

      # `docs` is dead from here down.
      :erlang.garbage_collect()

      next_offset = offset + read
      capped = capped or (has_more and next_offset >= per_type_limit)
      acc = {nodes_acc, edges_acc, seen_nodes, seen_edges, capped}

      if has_more and read > 0 do
        fold_corpus_type(
          type,
          dataset,
          list_opts,
          edge_opts,
          per_type_limit,
          page_size,
          next_offset,
          acc
        )
      else
        acc
      end
    end
  end

  # types= validation: nil/blank → all schemas; otherwise a comma-separated
  # list validated against the schema-name set. An unknown type is a hard 400 —
  # silently ignoring it would ship a graph that quietly ignores the caller's
  # narrowing (the exact dishonesty class this endpoint's truncation fix kills).
  defp parse_graph_types(raw, all_types) when raw in [nil, ""], do: {:ok, all_types}

  defp parse_graph_types(raw, all_types) when is_binary(raw) do
    requested =
      raw
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    case {requested, requested -- all_types} do
      {[], _} -> {:ok, all_types}
      {_, []} -> {:ok, Enum.filter(all_types, &(&1 in requested))}
      {_, unknown} -> {:error, "unknown types: #{Enum.join(unknown, ", ")}"}
    end
  end

  defp parse_graph_types(_raw, _all_types),
    do: {:error, "types must be a comma-separated string of schema names"}

  defp graph_truncation_reason(true, true), do: "per_type_cap+node_budget"
  defp graph_truncation_reason(true, false), do: "per_type_cap"
  defp graph_truncation_reason(false, true), do: "node_budget"
  defp graph_truncation_reason(false, false), do: nil

  # ─── corpus visibility, keyed on the CALLER ──────────────────────────────
  #
  # The clamp itself lives in `Barkpark.Content.Schema.visible_schemas/2` —
  # the ONE owner, shared with `FinderLive.graph_payload/2` (the public
  # finder's inline twin of this derivation). It used to be defined HERE,
  # keyed `if PublicRead.public_read_token?(conn)` with an else-arm of "show
  # everything": an allow-list of one restricted tier that failed OPEN for
  # every principal it did not recognise — and FinderLive carried a second,
  # hand-copied derivation with no clamp at all, so an anonymous visitor read
  # every private type's titles through /finder (task-336d22b7722ea71e). The
  # shared function inverts the key — default-narrow, widen only for an
  # authenticated principal outside the public-read tier — and keying it on
  # `CallerContext.from_conn/1` means a tokenless caller lands in the narrow
  # arm by construction instead of falling through the tier test.
  #
  # The corpus read already pins `perspective: :published` (drafts never
  # leak); this is the schema-VISIBILITY half. Derived at READ TIME over the
  # schema rows this request already loaded (no extra query, no hardcoded
  # type list): flip a schema to private and the very next corpus read drops
  # it.
  #
  # Phantom nodes are deliberately NOT filtered — and that is now a MEASUREMENT,
  # not the shipped-as-is argument it used to be. A phantom is a referenced-but-
  # absent id with `title == id`, so for a public-read caller it can name a
  # private-type or an unpublished document. The question "is that a NEW leak?"
  # is answered per field shape by
  # `test/barkpark_web/controllers/graph_phantom_id_exposure_test.exs`
  # (dr-bl-graph-phantom-id-exposure, measured 2026-09-06), which drives ONE
  # public-read token at both routes and prints every response body:
  #
  #   shape                   | id via GET /v1/data/doc | phantom here | verdict
  #   ------------------------|-------------------------|--------------|--------
  #   `reference`             | YES                     | YES          | no new leak
  #   `arrayOf` of `reference`| YES                     | YES          | no new leak
  #   PortableDoc inline ref  | YES                     | NO           | never extracted
  #
  # The third row is the one the filing did not predict: `Edges.extract_field_edges/2`
  # has exactly two clauses (`reference`, `arrayOf`-of-`reference`) plus a `[]`
  # catch-all, so an inline PortableDoc ref produces no edge and therefore no
  # phantom at all. Every phantom this endpoint CAN emit carries an id the same
  # caller already reads off the referring document on the allowed doc route, so
  # dropping or hashing them would cost the dangling-edge signal without closing
  # anything. The test asserts the RELATIONSHIP (phantom ⇒ id already readable),
  # so narrowing the doc route later reds it here rather than silently voiding
  # this ruling.
  @doc "The caller-keyed schema-visibility clamp (see above)."
  def visible_schemas(schemas, conn) do
    Barkpark.Content.Schema.visible_schemas(
      schemas,
      Barkpark.Content.CallerContext.from_conn(conn)
    )
  end

  defp graph_corpus_node_budget,
    do: Application.get_env(:barkpark, :graph_corpus_node_budget, @graph_corpus_node_budget)

  defp graph_corpus_per_type_limit,
    do: Application.get_env(:barkpark, :graph_corpus_per_type_limit, @graph_corpus_per_type_limit)

  defp graph_corpus_page_size,
    do: Application.get_env(:barkpark, :graph_corpus_page_size, @graph_corpus_page_size)
end
