defmodule Barkpark.Content.Graph do
  @moduledoc """
  The content-graph BFS engine (Goal `ges/graph-edge-seam`, Phase 4).

  Walks the materialised `content_edges` table from a root document, bounded by
  three trip-wires, and returns a node/edge payload the Studio Canvas2D graph
  pane (Phase 5, bp-graph.js) and the `/v1/graph/*` HTTP surface consume.

  ## What it reads

  `content_edges` rows are keyed by `documents.id` UUIDs (the FK target), NOT
  the `doc_id` slug. `traverse/2` therefore takes a root `documents.id` UUID and
  walks `Content.list_outbound_edges/2` (forward) and
  `Content.list_inbound_edges/2` (reverse). Node metadata (title, type, doc_id)
  is hydrated by a keyed read on the `documents` table.

  ## Trip-wires (whichever fires first wins)

    * `visited >= @node_budget` (1000) → stop, `truncation_reason: :node_budget`.
    * readable edges at one level `> @fan_out` (200) → take 200, mark truncated,
      `truncation_reason: :fan_out`.
    * `depth > clamped_depth` → stop, `truncation_reason: :depth`.

  A FOURTH condition exists on the `:drafts` path only, and it is not a BFS
  bound at all — the CORPUS READ under `build_drafts_index/1` can itself stop
  at `corpus_limit/0`. It reports as `truncation_reason: :corpus_cap` and is
  detailed by `corpus_truncation` (see below), because a capped corpus is a
  categorically different defect from a capped walk: it makes the index a
  PREFIX, which used to render real references as `dangling` phantoms.

  `depth` is CLAMPed to `1..5` (clamp, never 4xx). The response ALWAYS carries
  `truncated` (bool) + `truncation_reason` (atom | nil) + `corpus_truncation`
  (map | nil).

  ## `corpus_truncation` — the payload half of the corpus bound

  `nil` on every complete read (and on the whole `:published` path, which has
  no corpus read). When the drafts corpus read capped:

      %{truncated: true, limit: <corpus_limit/0>, read: <docs actually folded>}

  It exists so a consumer can tell a PHANTOM REFERENCE (a target that really
  is not there) from an UNREAD one (a target past the bound). Before it, the
  two were the same `dangling` edge and the truncation was reported as a
  broken link — a wrong diagnosis, not merely an incomplete one.

  ## Perspective

  Default `:published` — the materialised `content_edges` table is
  published-only (Phase 3) and `traverse_published/2` walks it keyed by
  `documents.id` UUIDs.

  `:drafts` is a token-gated HYBRID handled by a SEPARATE path
  (`traverse_drafts/2`).

  IT USED TO SAY: "it NEVER reads the materialised table, which holds no draft
  rows." THAT SENTENCE IS RETIRED, and here is the reason, because a contract
  should not change in silence.

  The drafts path folded `Content.extract_edges/2` PLUS the plugin
  `resolve_extract_edges` chain over the WHOLE dataset corpus on every request.
  On guerrilla that is 8,597 tasks (~9.5 KB each) and 1,048 papers (~62 KB
  each): ~150 MB of `content` jsonb read, shipped, JSON-decoded and recursively
  walked, per request, for a depth-2 graph. Measured live: 18.4 s, then 11.8 s
  after the read was reshaped (task `graph-endpoint-latency`). A projection
  cannot rescue it — `Plugins.Bulldocs.extract_edges/2` walks the whole content
  with no type guard, so the bytes are load-bearing and dropping them buys
  1.7x, not the 12x needed.

  What IS true is that only 8.4% of those documents have a `drafts.` twin. So
  the drafts graph now reads:

    * **live, with content** — the documents whose edges cannot be in
      `content_edges`: every `drafts.` twin (the table is published-only), plus
      every document written inside the PROJECTOR-LAG WINDOW
      (`projection_lag_window_s/0` — projection is async and debounced, and
      nothing records per-document projection state);
    * **materialised** — every other source's edges, straight from
      `content_edges`, the same indexed table `traverse_published/2` walks;
    * **slugs only, no content** — the whole corpus's ids, for the phantom
      membership lens (56 ms instead of 810 ms over 9,646 documents).

  Edges are keyed by published-coalesced slug (`extract_edges/2`'s key model).
  The drafts walk starts at the resolved root's published slug and applies
  the same BFS bound over the union.

  TWO CONSEQUENCES A READER MUST KNOW:

    1. A published-only document's edges are now as fresh as the projector,
      not as fresh as the request. `traverse_published/2` has always had that
      tolerance; the drafts path did not, and now shares it, bounded by the lag
      window above.
    2. `content_edges` CANNOT hold a dangling edge (`Content.Edge`: the `to_id`
      FK forbids it), so phantoms are recovered separately — see
      `recover_visited_dangling/3`, which re-extracts visited documents in
      batches and shares each frontier's fan-out bound.

  ## Dangling / phantom nodes

  A reference whose target is not resolvable under the `:published` lens is a
  phantom node: the materialised table cannot store the broken edge (the `to_id`
  FK forbids it), so dangling targets surface ONLY at read time via
  `Content.extract_edges/2`'s dangling pass. `dangling/1` reports them, and the
  traversal flags `phantom: true` ghosts (capped `@ghost_cap` per source).
  Reference resolution treats hidden targets as missing when building phantoms.

  ## Ranking

  `rank_dependents/1` orders by topology — distance ASC, inbound-edge-count
  DESC, inserted_at ASC. It NEVER reads `weight` (see the forbidding comment at
  `rank_dependents/1`).

  ## Phase-5 dependency

  `reverse_referencers/2` is the inbound-edge query the Studio unpublish guard
  (Phase 5) uses INSTEAD of the scalar-only `Content.find_referencing_docs/3` —
  it covers arrayOf-of-reference because Phase 2 already materialised those
  edges into `content_edges`. Phase 5 depends on this module existing first.
  """

  import Ecto.Query

  require Logger

  # The drafts fold holds the whole corpus in memory to build its adjacency
  # indexes, so the read is bounded on purpose: 20,000 documents for the WHOLE
  # dataset — the same budget the per-type OFFSET walk this replaces carried
  # (page_size 1000 x max_pages 20), now applied ONCE across every type rather
  # than to each type separately. That is a strictly TIGHTER memory bound: the
  # old shape let a five-type dataset materialise 100,000 documents into the
  # BEAM before any bound fired. Overridable per call via :corpus_limit and
  # config-overridable (:graph_drafts_corpus_limit) for tests, the same escape
  # hatch `corpus_scan_limit/0` has and for the same reason.
  @corpus_limit 20_000

  # THE PROJECTOR-LAG WINDOW. Every document written inside it joins the
  # live-extract set, because `content_edges` may not have caught up. Derived
  # from `Barkpark.EdgeProjector.ProjectorWorker`, not guessed: `schedule_in:
  # 5` seconds of debounce, `unique: [period: 30]` across
  # `:available`/`:scheduled`/`:executing` (a save inside that window rides an
  # already-scheduled job that may predate it), a concurrency-2 queue, and a
  # default REBUILD op under a `timeout: 60_000` transaction — ~95 s before the
  # queue backlog term, which on a write-hot board is the one that moves. 120 s
  # is that derivation plus headroom. Config-overridable
  # (`:barkpark, :graph_projection_lag_window_s`) for TESTS ONLY.
  @projection_lag_window_s 120

  # Bound on the MATERIALISED arm — the `content_edges` read that replaces
  # live-extracting the published-only corpus. Five times `@node_budget`, the
  # same ratio `@corpus_scan_limit` takes to it, so the edge set the walk draws
  # from stays strictly more generous than the walk it feeds.
  @materialised_edge_limit 50_000

  # Bound on the WHOLE-CORPUS scans behind `/v1/graph/orphans` and
  # `/v1/graph/dangling`. Both used to be unbounded `Repo.all/1`s over every
  # published document in scope, and `dangling/1` then paid a per-document
  # reference-resolution fold on top — so a large tenant's click materialised
  # the entire corpus into the BEAM. Five times the traversal `@node_budget`,
  # so the derived surfaces stay strictly more generous than the graph walk
  # they summarise, and small enough that a runaway dataset truncates instead
  # of exhausting the node.
  @corpus_scan_limit 5_000

  @doc """
  The derived-corpus scan bound (`orphans_bounded/1` / `dangling_bounded/1`).

  Config-overridable (`:barkpark, :graph_corpus_scan_limit`) for TESTS ONLY —
  the same escape hatch `/v1/graph`'s node budget has, and for the same reason:
  a bound whose only proof needs 5,001 fixture rows is a bound nobody tests.
  """
  @spec corpus_scan_limit() :: pos_integer()
  def corpus_scan_limit,
    do: Application.get_env(:barkpark, :graph_corpus_scan_limit, @corpus_scan_limit)

  @doc """
  The whole-corpus bound the drafts fold reads under
  (`build_drafts_index/1`). Config-overridable
  (`:barkpark, :graph_drafts_corpus_limit`) for TESTS ONLY — a bound whose only
  proof needs 20,001 fixture rows is a bound nobody tests.
  """
  @spec corpus_limit() :: pos_integer()
  def corpus_limit,
    do: Application.get_env(:barkpark, :graph_drafts_corpus_limit, @corpus_limit)

  @doc """
  The projector-lag window in SECONDS (`build_drafts_index/1`). Every document
  written inside it is live-extracted regardless of whether it has a draft
  twin. Config-overridable (`:barkpark, :graph_projection_lag_window_s`) for
  TESTS ONLY — a window whose only proof needs a two-minute sleep is a window
  nobody tests.
  """
  @spec projection_lag_window_s() :: non_neg_integer()
  def projection_lag_window_s,
    do: Application.get_env(:barkpark, :graph_projection_lag_window_s, @projection_lag_window_s)

  @doc """
  The bound on the materialised `content_edges` read behind the drafts graph.
  Config-overridable (`:barkpark, :graph_materialised_edge_limit`) for TESTS.
  """
  @spec materialised_edge_limit() :: pos_integer()
  def materialised_edge_limit,
    do: Application.get_env(:barkpark, :graph_materialised_edge_limit, @materialised_edge_limit)

  alias Barkpark.{Content, Repo}

  alias Barkpark.Content.{
    BoundBodyQuery,
    CallerContext,
    Document,
    DocumentAccess,
    DraftId,
    Edge,
    Envelope,
    Scope
  }

  alias Barkpark.Content.Graph.{PluginEdgeVisibility, Visibility}
  alias Barkpark.Content.Papers.ReaderTitle

  @node_budget 1000
  @fan_out 200
  @ghost_cap 20
  @min_depth 1
  @max_depth 5
  @default_depth 2

  @type direction :: :out | :in | :both

  @doc """
  Clamp a requested depth into `1..5`. Never raises, never errors — an
  out-of-range request is silently brought into range (clamp-don't-error per the
  endpoint contract).
  """
  @spec clamp_depth(integer() | nil) :: pos_integer()
  def clamp_depth(nil), do: @default_depth
  def clamp_depth(depth) when is_integer(depth), do: depth |> max(@min_depth) |> min(@max_depth)
  def clamp_depth(_), do: @default_depth

  @doc """
  The traversal node budget (#{@node_budget}). Exposed so graph-DERIVED list
  surfaces (e.g. `Barkpark.Tasks.Expectations.driven_tasks/2`) bound
  themselves with the engine's OWN ceiling instead of inventing a second
  constant that could drift.
  """
  @spec node_budget() :: pos_integer()
  def node_budget, do: @node_budget

  @doc """
  BFS-traverse the content graph from a resolved document or a root UUID.
  Direct callers of the drafts path may supply a published slug.

  ## Options

    * `:depth`       — clamped `1..5` (default 2).
    * `:direction`   — `:out` | `:in` | `:both` (default `:both`).
    * `:kinds`       — list of kind strings to keep (default: all).
    * `:sources`     — list of `plugin_source` strings to keep (default: all).
    * `:perspective` — `:published` (default; reads the materialised table) or
                       `:drafts` (live extract over the drafts corpus).
    * `:dataset`     — required for the `:drafts` live-extract path and for
                       phantom-node resolution.
    * `:workspace_id` / `:project_id` — tenancy scope for hydration + phantom
      resolution.
    * `:node_titles`  — optional function projecting the hydrated published
      nodes' titles into a map keyed by document UUID.

  Returns:

      %{
        root: doc_id,
        nodes: [%{id, doc_id, type, title, phantom: bool, ...}],
        edges: [%{from_id, to_id, kind, weight, plugin_source}],
        dependents: [ranked node maps],
        truncated: bool,
        truncation_reason: :node_budget | :fan_out | :depth | :corpus_cap | nil,
        corpus_truncation: nil | %{truncated: true, limit: pos_integer, read: non_neg_integer}
      }
  """
  @spec traverse(Document.t() | binary(), keyword()) :: map()
  def traverse(root, opts \\ [])

  def traverse(%Document{} = root, opts) do
    # Check the resolved row before coalescing to a slug shared by other types.
    case {DocumentAccess.generic?(root), opts[:perspective]} do
      {true, :drafts} -> walk_drafts(DraftId.published_id(root.doc_id), opts)
      {true, _} -> traverse_published(root.id, opts)
      {false, _} -> empty_traversal()
    end
  end

  def traverse(root_id, opts) do
    case Keyword.get(opts, :perspective, :published) do
      :drafts -> traverse_drafts(root_id, opts)
      _ -> traverse_published(root_id, opts)
    end
  end

  # The default, materialised path: BFS over the published-only `content_edges`
  # table keyed by `documents.id` UUIDs.
  defp traverse_published(root_id, opts) do
    opts = with_field_visibility(opts)
    depth = clamp_depth(Keyword.get(opts, :depth))
    direction = Keyword.get(opts, :direction, :both)
    perspective = Keyword.get(opts, :perspective, :published)

    state = %{
      visited: MapSet.new([root_id]),
      edges: [],
      truncated: false,
      reason: nil,
      distance: %{root_id => 0},
      docs: %{}
    }

    state = bfs([root_id], 1, depth, direction, perspective, opts, state)

    node_ids = MapSet.to_list(state.visited)
    all_edges = Enum.reverse(state.edges) |> Enum.uniq()

    # Reuse source rows already read for visibility and load the remaining
    # visited documents under the same scope for nodes and phantoms.
    hydrated_docs =
      node_ids
      |> Visibility.hydrate_docs(published_traversal_scope(opts, perspective), state.docs)
      |> Map.values()

    edge_opts_for =
      if opts[:dataset] || Visibility.caller(opts),
        do: Visibility.schema_prefetch_fun(hydrated_docs, opts),
        else: fn _doc -> opts end

    titles =
      case opts[:node_titles] do
        nil -> Map.new(hydrated_docs, &{&1.id, Visibility.title(&1, edge_opts_for.(&1))})
        project -> project.(hydrated_docs)
      end

    real_nodes = Enum.map(hydrated_docs, &node_map(&1, titles[&1.id]))

    # Keep only edges whose endpoints still exist and pass scope at hydration.
    surviving_ids = MapSet.new(real_nodes, & &1.id)

    if MapSet.member?(surviving_ids, root_id) do
      edges =
        Enum.filter(all_edges, fn %Edge{from_id: from, to_id: to} ->
          MapSet.member?(surviving_ids, from) and MapSet.member?(surviving_ids, to)
        end)

      phantoms = phantom_nodes(hydrated_docs, opts, edge_opts_for)

      dependents =
        real_nodes
        |> Enum.reject(fn n -> n.id == root_id end)
        |> rank_dependents(state.distance, edges)

      %{
        root: root_id,
        nodes: real_nodes ++ phantoms,
        edges: Enum.map(edges, &render_edge/1),
        dependents: dependents,
        truncated: state.truncated,
        truncation_reason: state.reason,
        corpus_truncation: nil
      }
    else
      empty_traversal()
    end
  end

  defp empty_traversal do
    %{
      root: nil,
      nodes: [],
      edges: [],
      dependents: [],
      truncated: false,
      truncation_reason: nil,
      corpus_truncation: nil
    }
  end

  # ── Drafts live-extract path ────────────────────────────────────────────────
  #
  # Drafts traversal combines live and stored edges keyed by published slug.
  defp traverse_drafts(root_id, opts) do
    root_slug = Keyword.get(opts, :root_pub_id) || Content.published_id(root_id)
    walk_drafts(root_slug, opts)
  end

  defp walk_drafts(root_slug, opts) do
    if opts[:grant_scoped] && is_nil(resolve_doc(root_slug, opts[:dataset], opts)) do
      empty_traversal()
    else
      walk_drafts_from_root(root_slug, opts)
    end
  end

  defp walk_drafts_from_root(root_slug, opts) do
    opts = with_field_visibility(opts)
    depth = clamp_depth(Keyword.get(opts, :depth))
    direction = Keyword.get(opts, :direction, :both)
    {index, live_edges, live_docs, corpus_truncation} = build_drafts_index(opts)

    state = %{
      visited: MapSet.new([root_slug]),
      edges: [],
      seen_edges: MapSet.new(),
      frontier_counts: %{},
      truncated: false,
      reason: nil,
      distance: %{root_slug => 0},
      visibility: materialised_visibility_cache(live_docs)
    }

    state = drafts_bfs([root_slug], 1, depth, direction, index, state)

    visited = MapSet.to_list(state.visited)

    nodes =
      Enum.map(visited, fn slug ->
        %{id: slug, doc_id: slug, type: nil, title: slug, phantom: false}
      end)

    {recovered, state} = recover_visited_dangling(state, live_edges, index)
    dangling_edges = Enum.filter(live_edges, &(&1.dangling and &1.from_id in state.visited))
    dangling_edges = dangling_edges ++ recovered
    edges = Enum.reverse(state.edges, Enum.map(recovered, &render_drafts_edge/1))

    phantoms =
      dangling_edges
      |> Enum.uniq_by(& &1.to_id)
      |> Enum.map(fn e ->
        %{
          id: nil,
          broken_id: e.to_id,
          via_field: e.field,
          refType: e.refType,
          source: e.from_id,
          phantom: true,
          title: e.to_id
        }
      end)

    dependents =
      nodes
      |> Enum.reject(fn n -> n.id == root_slug end)
      |> rank_dependents(state.distance, edges)

    %{
      root: root_slug,
      nodes: nodes ++ phantoms,
      edges: edges,
      dependents: dependents,
      # A capped corpus truncates the graph just as surely as a BFS bound does,
      # so it flips the SAME flag — a consumer that only reads `truncated` is
      # not lied to. `truncation_reason` keeps whichever bound the BFS hit (a
      # walk that also blew its node budget is still a node-budget walk); when
      # the walk itself was complete, `:corpus_cap` is the reason.
      truncated: state.truncated or corpus_truncation != nil,
      truncation_reason: state.reason || if(corpus_truncation != nil, do: :corpus_cap, else: nil),
      corpus_truncation: corpus_truncation
    }
  end

  # Index live-extracted and stored edges by coalesced slug. Keep the live
  # edges and documents for dangling-reference recovery.
  defp build_drafts_index(opts) do
    dataset = Keyword.get(opts, :dataset)

    # Share the dataset's schema list across extraction and visibility checks.
    schemas =
      if is_binary(dataset) and dataset != "", do: Content.list_schemas(dataset, opts), else: []

    # Only drafts and recent writes need live extraction. Older published
    # edges are already indexed, and the phantom lens needs slugs alone.
    # Read each arm separately for owner-scoped and plain types because
    # Content.Query applies ownership at the schema level.
    {owned_schemas, plain_schemas} = Enum.split_with(schemas, & &1.owner_scoped)
    owned_types = Enum.map(owned_schemas, & &1.name)
    plain_types = Enum.map(plain_schemas, & &1.name)

    # Keep the corpus's dataset-string scope when the caller omits a workspace.
    corpus_opts =
      opts
      |> Keyword.put(:limit, Keyword.get(opts, :corpus_limit, corpus_limit()))
      |> Keyword.put_new(:workspace_id, nil)
      |> Keyword.delete(:owner_scoped)

    both_classes = fn read ->
      {plain, plain_trunc} = read.(plain_types, corpus_opts)
      {owned, owned_trunc} = read.(owned_types, Keyword.put(corpus_opts, :owner_scoped, true))
      {plain ++ owned, plain_trunc || owned_trunc}
    end

    dataset? = is_binary(dataset) and dataset != ""

    # READ 1 — the live-extract set, WITH content. Bounded by the number of
    # draft twins plus the lag window, never by the corpus.
    live_since = DateTime.add(DateTime.utc_now(), -projection_lag_window_s(), :second)

    {live_docs, live_trunc} =
      if dataset? do
        both_classes.(fn types, o ->
          Content.collect_live_extract_documents(
            types,
            dataset,
            Keyword.put(o, :live_since, live_since)
          )
        end)
      else
        {[], nil}
      end

    # READ 2 — the corpus SLUG set, WITHOUT content. `corpus_slugs` decides
    # whether a plugin edge's target is a real document or a phantom, and that
    # question is membership, not content: 56 ms instead of 810 ms.
    {slug_rows, slug_trunc} =
      if dataset? do
        both_classes.(fn types, o -> Content.collect_corpus_slugs(types, dataset, o) end)
      else
        {[], nil}
      end

    corpus_slugs =
      slug_rows
      |> Enum.map(fn row ->
        Content.published_id(Map.get(row, :doc_id) || Map.get(row, "doc_id"))
      end)
      |> MapSet.new()

    live_slugs =
      live_docs
      |> Enum.map(fn doc ->
        Content.published_id(Map.get(doc, :doc_id) || Map.get(doc, "doc_id"))
      end)
      |> MapSet.new()

    # READ 3 — stored edges from sources outside the live-extract set.
    {materialised, mat_trunc} =
      if dataset? do
        both_classes.(fn types, o ->
          if types == [],
            do: {[], nil},
            else: materialised_drafts_edges(types, live_slugs, dataset, o)
        end)
      else
        {[], nil}
      end

    truncated = live_trunc || slug_trunc || mat_trunc
    corpus_capped? = truncated == :cap

    corpus_truncation =
      if corpus_capped?,
        do: %{
          truncated: true,
          limit: Keyword.get(opts, :corpus_limit, corpus_limit()),
          # Count the slug rows that determine whether a target looks missing.
          read: length(slug_rows)
        },
        else: nil

    if corpus_capped? do
      Logger.warning(
        "Content.Graph: drafts graph read for dataset=#{dataset} hit a bound " <>
          "(live_extract=#{inspect(live_trunc)} slugs=#{inspect(slug_trunc)} " <>
          "materialised=#{inspect(mat_trunc)}) — the index is built from a PREFIX, so " <>
          "edges to documents beyond it may render as DANGLING even though their targets " <>
          "exist."
      )
    end

    # Resolve dangling references in one batched pass after extraction.
    edge_opts = opts |> Keyword.put(:schemas, schemas) |> Keyword.put(:dangling, :skip)

    live_edges =
      live_docs
      |> Enum.flat_map(fn doc ->
        drafts_edges_for_doc(doc, corpus_slugs, corpus_capped?, edge_opts)
      end)
      |> resolve_drafts_paper_uuids(dataset, edge_opts)
      |> resolve_core_dangling(dataset, opts)
      |> filter_drafts_edges(opts)

    edges = live_edges ++ filter_drafts_edges(materialised, opts)

    index = %{
      out: Enum.group_by(edges, & &1.from_id),
      in: Enum.group_by(edges, & &1.to_id),
      resolved_live:
        live_edges |> Enum.reject(& &1.dangling) |> MapSet.new(&render_drafts_edge/1),
      opts: edge_opts
    }

    {index, live_edges, live_docs, corpus_truncation}
  end

  defp materialised_drafts_edges(types, live_slugs, dataset, opts) do
    limit = Keyword.get(opts, :materialised_edge_limit, materialised_edge_limit())

    # Apply the hydration filters to both schema classes for restricted callers.
    source_opts =
      if Visibility.caller(opts),
        do: Keyword.put(opts, :owner_scoped, true),
        else: Keyword.delete(opts, :published_only)

    visible_sources =
      types
      |> Content.corpus_scope_ids_query(dataset, source_opts)
      |> maybe_published_only(source_opts)
      |> exclude(:select)
      |> select([d], map(d, [:id, :doc_id]))

    # Bound the UUID lookup before applying tenancy filters so it uses the PK.
    visible_targets =
      from(d in Document, where: d.id == parent_as(:edge).to_id, limit: 1)
      |> DocumentAccess.scope_generic()
      |> select(
        [d],
        map(d, [:doc_id, :type, :dataset, :dataset_id, :workspace_id, :project_id, :owner_id])
      )
      |> subquery()
      |> Content.WriteScope.scope_to_dataset(dataset, opts)
      |> scope_query(opts)
      |> select([d], %{doc_id: d.doc_id})

    rows =
      from(e in Edge,
        as: :edge,
        join: f in subquery(visible_sources),
        on: f.id == e.from_id,
        inner_lateral_join: t in subquery(visible_targets),
        on: true,
        select: %{
          from_id: e.from_id,
          to_id: e.to_id,
          from_slug: f.doc_id,
          to_slug: t.doc_id,
          kind: e.kind,
          plugin_source: e.plugin_source
        },
        order_by: [asc: e.inserted_at, asc: e.id],
        limit: ^(limit + 1)
      )
      |> Repo.all()

    {rows, truncated} =
      if length(rows) > limit, do: {Enum.take(rows, limit), :cap}, else: {rows, nil}

    # The current live extraction supersedes stored edges from the same slug.
    edges =
      for row <- rows, not MapSet.member?(live_slugs, Content.published_id(row.from_slug)) do
        %{
          from_id: Content.published_id(row.from_slug),
          to_id: Content.published_id(row.to_slug),
          from_uuid: row.from_id,
          to_uuid: row.to_id,
          kind: row.kind,
          field: nil,
          refType: nil,
          plugin_source: row.plugin_source,
          dangling: false
        }
      end

    {edges, truncated}
  end

  # The edge table cannot store missing targets. Recover those edges from
  # the visited sources, using the remaining slots at each source's level.
  defp recover_visited_dangling(state, live_edges, index) do
    if index.opts[:grant_scoped] do
      {[], state}
    else
      recover_dangling_frontiers(state, live_edges, index)
    end
  end

  defp recover_dangling_frontiers(state, live_edges, index) do
    already_seen = Enum.into(live_edges, state.seen_edges, &render_drafts_edge/1)
    frontiers = Enum.group_by(state.distance, &elem(&1, 1), &elem(&1, 0))

    {recovered, state} =
      frontiers
      |> Enum.sort()
      |> Enum.map_reduce(state, fn {distance, slugs}, state ->
        slots = @fan_out - Map.get(state.frontier_counts, distance, 0)
        edges = recover_dangling_frontier(slugs, slots + 1, state, index, already_seen)
        cap_drafts_frontier(edges, slots, state)
      end)

    {List.flatten(recovered), state}
  end

  defp recover_dangling_frontier(slugs, limit, state, index, already_seen) do
    # Finish checking each payload batch before fetching the next one.
    slugs
    |> stream_draft_payload_batches(index.opts, state.visibility)
    |> Stream.transform({already_seen, state.visibility, limit}, fn docs, {seen, cache, left} ->
      candidates =
        for doc <- docs,
            edge <- drafts_edges_for_doc(doc, state.visited, false, index.opts),
            do: {doc, edge}

      check_batch = fn batch, cache -> recover_dangling_batch(batch, index, seen, cache) end

      {edges, cache} =
        Visibility.take_visible_batches(
          candidates,
          left,
          cache,
          check_batch,
          &render_drafts_edge/1
        )

      {edges, {Enum.into(edges, seen, &render_drafts_edge/1), cache, left - length(edges)}}
    end)
    |> Enum.take(limit)
  end

  defp recover_dangling_batch(batch, index, already_seen, cache) do
    opts = index.opts

    recovered =
      batch
      |> Enum.map(&elem(&1, 1))
      |> resolve_drafts_paper_uuids(opts[:dataset], opts)
      |> resolve_core_dangling(opts[:dataset], opts)
      |> Enum.filter(& &1.dangling)
      |> filter_drafts_edges(opts)
      |> Enum.reject(&MapSet.member?(already_seen, render_drafts_edge(&1)))

    # A readable stored counterpart can exist outside the walk's direction or
    # depth. Match its slug key, then check visibility at the UUID level.
    keys = MapSet.new(recovered, &drafts_edge_key/1)

    candidates =
      for slug <- Enum.uniq(Enum.map(recovered, & &1.from_id)),
          %{from_uuid: _} = edge <- Map.get(index.out, slug, []),
          MapSet.member?(keys, drafts_edge_key(edge)),
          do: {slug, edge}

    if candidates == [] do
      {recovered, cache}
    else
      docs = Map.new(batch, fn {doc, _edge} -> {doc.id, doc} end)
      cache = %{cache | docs: Map.merge(cache.docs, docs)}
      {visible, cache} = visible_drafts_edges(candidates, opts, cache)
      stored_keys = MapSet.new(visible, fn {_, edge} -> drafts_edge_key(edge) end)
      {Enum.reject(recovered, &MapSet.member?(stored_keys, drafts_edge_key(&1))), cache}
    end
  end

  defp stream_draft_payload_batches(slugs, opts, cache) do
    dataset = opts[:dataset]
    wanted = slugs ++ Enum.map(slugs, &(DraftId.drafts_prefix() <> &1))

    query =
      Document
      |> where([d], d.doc_id in ^wanted)
      |> scope_query(opts)
      |> then(fn q ->
        if is_binary(dataset) and dataset != "", do: where(q, [d], d.dataset == ^dataset), else: q
      end)

    ids =
      query
      |> select([d], map(d, [:id, :type, :doc_id]))
      |> Repo.all()
      |> prefer_draft_twin()
      |> Enum.sort_by(&{Content.published_id(&1.doc_id), &1.type})
      |> Enum.map(& &1.id)

    Visibility.stream_hydrated_doc_batches(ids, query, Map.merge(cache.live_docs, cache.docs))
  end

  # Match the corpus read's draft-first tiebreaker.
  defp prefer_draft_twin(docs) do
    docs
    |> Enum.group_by(fn d -> {d.type, Content.published_id(d.doc_id)} end)
    |> Enum.map(fn {_key, group} ->
      Enum.find(group, fn d -> DraftId.draft?(d.doc_id) end) || hd(group)
    end)
  end

  # Task citations may name either paper twin by UUID. Resolve those IDs
  # inside the same scope as the drafts corpus before indexing edge endpoints.
  defp resolve_drafts_paper_uuids(edges, dataset, opts) do
    ids =
      for edge <- edges,
          paper_citation?(edge),
          {:ok, _} <- [Ecto.UUID.dump(edge.to_id)],
          uniq: true,
          do: edge.to_id

    case ids do
      [] ->
        edges

      ids ->
        owner_scoped? = Enum.any?(opts[:schemas], &(&1.name == "paper" and &1.owner_scoped))
        paper_opts = Keyword.put(opts, :owner_scoped, owner_scoped?)
        paper_ids = Content.corpus_scope_ids_query(["paper"], dataset, paper_opts)

        slugs =
          Document
          |> DocumentAccess.scope_generic()
          |> where([d], d.id in ^ids and d.id in subquery(paper_ids))
          |> select([d], {d.id, d.doc_id})
          |> Repo.all()
          |> Map.new(fn {id, slug} -> {id, Content.published_id(slug)} end)

        Enum.map(edges, fn edge ->
          with true <- paper_citation?(edge),
               {:ok, slug} <- Map.fetch(slugs, String.downcase(edge.to_id)) do
            %{edge | to_id: slug, dangling: false}
          else
            _ -> edge
          end
        end)
    end
  end

  defp paper_citation?(%{plugin_source: "tasks", kind: kind}),
    do: kind in ["papers", "wave_paper"]

  defp paper_citation?(_edge), do: false

  # THE BATCHED DANGLING PASS. Core edges leave `drafts_edges_for_doc/3` with
  # `dangling: nil` — `extract_edges/2`'s documented "NOT COMPUTED" marker under
  # `dangling: :skip`. On a COMPLETE corpus read plugin edges never carry nil:
  # `normalize_plugin_drafts_edge/3` already decided theirs from `corpus_slugs`
  # (the deliberate lens difference documented there), so the `nil` test is then
  # exactly "a core edge still owing an answer". On a CAPPED read a plugin edge
  # whose target missed the prefix hands its verdict here too — deliberately,
  # because a prefix cannot prove an absence — and it joins the same batch.
  #
  # ONE `resolvable_targets/3` call for the whole fold: bounded by the number of
  # DISTINCT `refType`s, never by the number of documents or reference values.
  defp resolve_core_dangling(edges, dataset, opts) do
    pending = Enum.filter(edges, fn e -> Map.get(e, :dangling) == nil end)

    case pending do
      [] ->
        edges

      _ ->
        resolvable =
          pending
          |> Enum.map(fn e -> {e.to_id, Map.get(e, :refType)} end)
          |> Content.Edges.resolvable_targets(dataset, opts)

        Enum.map(edges, fn e ->
          if Map.get(e, :dangling) == nil do
            %{e | dangling: not MapSet.member?(resolvable, {e.to_id, Map.get(e, :refType)})}
          else
            e
          end
        end)
    end
  end

  # The per-doc union, mirroring `EdgeProjector.Projector.edges_for_doc/2`
  # (lvw-t12 / wire §7(2)): core reference-field edges seed the baseline, then
  # the `resolve_extract_edges` chain unions every plugin's projected edges —
  # so a DRAFT paper's valueref/wikilink/ref edges (Bulldocs) appear in the
  # drafts graph without waiting for publish. Plugin extractors are
  # contractually PURE (no DB — plugin.ex), so folding them into this LIVE
  # per-request path adds no queries beyond the existing core pass.
  #
  # Boundary (documented, NOT folded): extractors that depend on
  # projector-side resolution context still under-emit here. Concretely, the
  # Tasks plugin's dependency edges ("blocks"/"discovered-from") require
  # `doc.task_edges` hydrated by the EdgeProjector worker
  # (`Tasks.hydrate_edges/1`). The live extraction sees a task's `parent`
  # edge. The materialised arm supplies dependency edges for sources outside
  # the live set. Hydrating dependencies in the live set would add a query
  # per source.
  defp drafts_edges_for_doc(doc, corpus_slugs, corpus_capped?, opts) do
    doc
    |> Visibility.extract_edges(opts)
    |> Enum.map(fn
      # Core edges arrive fully formed (dangling/field/refType resolved).
      %{dangling: _} = edge -> edge
      edge -> normalize_plugin_drafts_edge(edge, corpus_slugs, corpus_capped?)
    end)
  end

  # Plugin edges arrive as `%{from_id, to_id, kind, plugin_source}` —
  # slug-keyed, with no dangling/field/refType (on the published path the
  # WRITE-side resolution in `add_edges/2` decides what materialises). The
  # drafts BFS needs `dangling`, so resolve it against the in-memory SCOPED
  # drafts corpus. NOTE the deliberate lens difference vs core edges: core
  # resolves dangling per target under the `:published` DB lens; plugin edges
  # use drafts-corpus membership — the natural lens for a drafts surface (a
  # draft-only valueref target is a real drafts node, not a phantom), and free
  # of per-target DB reads (constraint: no per-request storms).
  #
  # WHEN THE CORPUS READ CAPPED, `corpus_slugs` IS A PREFIX AND ITS ABSENCES
  # MEAN NOTHING. "Not in the corpus set" then conflates "no such document"
  # with "past the bound", and the second one rendered as a PHANTOM — a
  # truncation reported as a broken reference. So under a cap the membership
  # test may only CONFIRM (a hit is still a real drafts node), never DENY: a
  # miss becomes `nil` — `extract_edges/2`'s "not computed" marker — and the
  # ALREADY-BATCHED `resolve_core_dangling/3` pass settles it against the DB.
  # That costs no extra round-trip per edge (the pass runs either way, bounded
  # by DISTINCT `{to_id, refType}`), so the no-per-request-storm constraint
  # holds. The lens under a cap is therefore the UNION of the two: dangling
  # only when the target is in neither the read prefix nor the published DB.
  defp normalize_plugin_drafts_edge(edge, corpus_slugs, corpus_capped?) do
    dangling =
      cond do
        MapSet.member?(corpus_slugs, edge.to_id) -> false
        corpus_capped? -> nil
        true -> true
      end

    %{
      from_id: edge.from_id,
      to_id: edge.to_id,
      kind: edge.kind,
      field: Map.get(edge, :field),
      refType: Map.get(edge, :refType),
      plugin_source: Map.get(edge, :plugin_source),
      dangling: dangling
    }
  end

  # kinds + sources parity with the published path's `filter_edges/2`. Core
  # live-extracted edges have no plugin_source key (nil via Map.get — matching
  # their materialised rows' NULL column); plugin edges carry their producer.
  defp filter_drafts_edges(edges, opts) do
    kinds = Keyword.get(opts, :kinds)
    sources = Keyword.get(opts, :sources)

    # An unresolved target can be a document outside the caller's grants.
    edges = if opts[:grant_scoped], do: Enum.reject(edges, & &1.dangling), else: edges

    edges
    |> maybe_filter(kinds, fn e -> e.kind in kinds end)
    |> maybe_filter(sources, fn e -> Map.get(e, :plugin_source) in sources end)
  end

  # Slug-space BFS mirroring `bfs/7`'s bounds: 1000-node budget, 200/level fan-out,
  # and the boundary depth trip-wire's false-positive guard (only :depth when the
  # boundary frontier still has an unvisited, NON-dangling neighbour to expand).
  defp drafts_bfs([], _level, _max, _dir, _index, state), do: state

  defp drafts_bfs(_frontier, level, max, _dir, _index, %{truncated: true} = state)
       when level > max,
       do: state

  defp drafts_bfs(frontier, level, max, dir, index, state) when level > max do
    candidates =
      frontier
      |> drafts_frontier_edges(dir, index)
      |> Stream.reject(fn {slug, edge} ->
        edge.dangling or MapSet.member?(state.visited, drafts_other_end(edge, slug))
      end)

    {visible, cache} = take_visible_drafts_edges(candidates, index.opts, state.visibility, 1)
    state = %{state | visibility: cache}

    if visible == [], do: state, else: %{state | truncated: true, reason: state.reason || :depth}
  end

  defp drafts_bfs(frontier, level, max, dir, index, state) do
    if MapSet.size(state.visited) >= @node_budget do
      %{state | truncated: true, reason: state.reason || :node_budget}
    else
      candidates =
        frontier
        |> drafts_frontier_edges(dir, index)
        |> Stream.reject(fn {_, edge} ->
          MapSet.member?(state.seen_edges, render_drafts_edge(edge))
        end)

      {level_edges, cache} =
        take_visible_drafts_edges(candidates, index.opts, state.visibility, @fan_out + 1)

      {kept, state} = cap_drafts_frontier(level_edges, @fan_out, state)

      state = %{
        state
        | visibility: cache,
          frontier_counts: Map.put(state.frontier_counts, level - 1, length(kept))
      }

      {next_frontier, state} =
        Enum.reduce(kept, {[], state}, fn {slug, edge}, {acc, st} ->
          neighbor = drafts_other_end(edge, slug)
          rendered = render_drafts_edge(edge)

          st = %{
            st
            | edges: [rendered | st.edges],
              seen_edges: MapSet.put(st.seen_edges, rendered)
          }

          # Live extraction can yield typed and untyped references with the
          # same rendering. A resolved variant permits traversal even when
          # the first variant was dangling.
          dangling? = edge.dangling and not MapSet.member?(index.resolved_live, rendered)

          cond do
            dangling? or is_nil(neighbor) ->
              {acc, st}

            MapSet.member?(st.visited, neighbor) ->
              {acc, st}

            MapSet.size(st.visited) >= @node_budget ->
              {acc, %{st | truncated: true, reason: st.reason || :node_budget}}

            true ->
              st = %{
                st
                | visited: MapSet.put(st.visited, neighbor),
                  distance: Map.put_new(st.distance, neighbor, level)
              }

              {[neighbor | acc], st}
          end
        end)

      drafts_bfs(Enum.reverse(next_frontier), level + 1, max, dir, index, state)
    end
  end

  defp cap_drafts_frontier(edges, slots, state) do
    {kept, extra} = Enum.split(edges, slots)

    state =
      if extra == [],
        do: state,
        else: %{state | truncated: true, reason: state.reason || :fan_out}

    {kept, state}
  end

  defp drafts_frontier_edges(frontier, dir, index) do
    Stream.flat_map(frontier, fn slug ->
      Stream.map(drafts_neighbor_edges(slug, dir, index), &{slug, &1})
    end)
  end

  defp drafts_neighbor_edges(slug, :out, index), do: Map.get(index.out, slug, [])
  defp drafts_neighbor_edges(slug, :in, index), do: Map.get(index.in, slug, [])

  defp drafts_neighbor_edges(slug, :both, index),
    do: drafts_neighbor_edges(slug, :out, index) ++ drafts_neighbor_edges(slug, :in, index)

  # Check UUID-level visibility in batches before coalescing twins into a
  # rendered edge. The extra distinct edge proves fan-out without loading the tail.
  defp take_visible_drafts_edges(candidates, opts, cache, limit) do
    check_batch = fn batch, cache -> visible_drafts_edges(batch, opts, cache) end
    distinct_by = fn {_, edge} -> render_drafts_edge(edge) end
    Visibility.take_visible_batches(candidates, limit, cache, check_batch, distinct_by)
  end

  defp visible_drafts_edges(candidates, opts, cache) do
    stored =
      for {_, %{from_uuid: from, to_uuid: to} = edge} <- candidates do
        %{from_id: from, to_id: to, kind: edge.kind, plugin_source: edge.plugin_source}
      end

    {visible, cache} = visible_materialised_edges(Enum.uniq(stored), opts, cache)
    keys = MapSet.new(visible, &drafts_edge_key/1)

    visible =
      Enum.filter(candidates, fn
        {_, %{from_uuid: from, to_uuid: to, kind: kind}} -> MapSet.member?(keys, {from, to, kind})
        {_, _live_edge} -> true
      end)

    {visible, cache}
  end

  defp drafts_edge_key(edge), do: {edge.from_id, edge.to_id, edge.kind}

  defp drafts_other_end(%{from_id: from, to_id: to}, slug) do
    cond do
      from == slug -> to
      to == slug -> from
      true -> nil
    end
  end

  defp render_drafts_edge(e) do
    %{
      from_id: e.from_id,
      to_id: e.to_id,
      kind: e.kind,
      weight: nil,
      plugin_source: Map.get(e, :plugin_source)
    }
  end

  # BFS over the frontier. `level` is the 1-based depth currently being expanded.
  defp bfs([], _level, _max, _dir, _persp, _opts, state), do: state

  defp bfs(_frontier, level, max, _dir, _persp, _opts, %{truncated: true} = state)
       when level > max,
       do: state

  defp bfs(frontier, level, max, dir, persp, opts, state) when level > max do
    # Probe the boundary for another readable neighbor.
    frontier_ids = MapSet.new(frontier)

    {visible, docs} =
      frontier
      |> neighbor_edges(dir, persp, opts)
      |> filter_edges(opts)
      |> Enum.filter(fn edge ->
        neighbor = other_end(edge, frontier_ids)
        not is_nil(neighbor) and not MapSet.member?(state.visited, neighbor)
      end)
      |> Visibility.take_indexed(opts, published_traversal_scope(opts, persp), 1, state.docs)

    state = %{state | docs: docs}

    if visible != [] do
      %{state | truncated: true, reason: state.reason || :depth}
    else
      state
    end
  end

  defp bfs(frontier, level, max, dir, persp, opts, state) do
    if MapSet.size(state.visited) >= @node_budget do
      %{state | truncated: true, reason: state.reason || :node_budget}
    else
      candidates =
        frontier
        |> neighbor_edges(dir, persp, opts)
        |> filter_edges(opts)

      {level_edges, docs} =
        Visibility.take_indexed(
          candidates,
          opts,
          published_traversal_scope(opts, persp),
          @fan_out + 1,
          state.docs
        )

      state = %{state | docs: docs}

      {kept_edges, extra} = Enum.split(level_edges, @fan_out)

      state =
        if extra != [] do
          %{state | truncated: true, reason: state.reason || :fan_out}
        else
          state
        end

      frontier_ids = MapSet.new(frontier)

      {next_frontier, state} =
        Enum.reduce(kept_edges, {[], state}, fn edge, {acc, st} ->
          neighbor = other_end(edge, frontier_ids)
          st = %{st | edges: [edge | st.edges]}

          cond do
            is_nil(neighbor) ->
              {acc, st}

            MapSet.member?(st.visited, neighbor) ->
              {acc, st}

            MapSet.size(st.visited) >= @node_budget ->
              {acc, %{st | truncated: true, reason: st.reason || :node_budget}}

            true ->
              st = %{
                st
                | visited: MapSet.put(st.visited, neighbor),
                  distance: Map.put_new(st.distance, neighbor, level)
              }

              {[neighbor | acc], st}
          end
        end)

      bfs(Enum.reverse(next_frontier), level + 1, max, dir, persp, opts, state)
    end
  end

  defp neighbor_edges(id, direction, perspective, opts) do
    scope = opts |> published_traversal_scope(perspective) |> select([d], d.id)
    scan_opts = Keyword.put(edge_opts(opts), :endpoint_scope, scope)

    case direction do
      :out ->
        Content.list_outbound_edges(id, scan_opts)

      :in ->
        Content.list_inbound_edges(id, scan_opts)

      :both ->
        Content.list_outbound_edges(id, scan_opts) ++ Content.list_inbound_edges(id, scan_opts)
    end
  end

  defp edge_opts(opts) do
    case Keyword.get(opts, :kinds) do
      [single] when is_binary(single) -> [kind: single, generic_only: true]
      _ -> [generic_only: true]
    end
  end

  # Check the caller's projected source before crossing materialized edges.
  defp visible_materialised_edges(edges, opts) do
    {visible, _cache} = visible_materialised_edges(edges, opts, materialised_visibility_cache([]))
    visible
  end

  defp materialised_visibility_cache(live_docs) do
    %{docs: %{}, sources: %{}, live_docs: Map.new(live_docs, &{&1.id, &1})}
  end

  defp visible_materialised_edges([], _opts, cache), do: {[], cache}

  defp visible_materialised_edges(edges, opts, cache) do
    case Visibility.caller(opts) do
      %CallerContext{} ->
        docs = materialised_documents(edges, opts, cache)
        {sources, source_cache} = materialised_sources(edges, opts, docs, cache.sources)
        target_pks = PluginEdgeVisibility.resolve_targets(sources)
        dependencies = PluginEdgeVisibility.task_dependencies(sources)

        visible =
          sources
          |> Enum.flat_map(&readable_outbound_edges(&1, docs, target_pks, dependencies))
          |> MapSet.new()

        {Enum.filter(edges, &MapSet.member?(visible, &1)),
         %{cache | docs: docs, sources: source_cache}}

      _ ->
        {edges, cache}
    end
  end

  defp materialised_documents(edges, opts, cache) do
    ids =
      edges
      |> Enum.flat_map(&[&1.from_id, &1.to_id])
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(cache.docs, &1))

    {live, missing} = Enum.split_with(ids, &Map.has_key?(cache.live_docs, &1))
    fresh = Visibility.hydrate_docs(missing, scope_query(Document, opts), %{})

    # A live-extracted document can be the target of a stored edge. Recheck
    # the keyed read's scope using its UUID alone and reuse its payload.
    live =
      case live do
        [] ->
          %{}

        ids ->
          Document
          |> where([d], d.id in ^ids)
          |> scope_query(opts)
          |> select([d], d.id)
          |> Repo.all()
          |> then(&Map.take(cache.live_docs, &1))
      end

    Enum.reduce(ids, cache.docs, fn id, acc ->
      Map.put(acc, id, fresh[id] || live[id])
    end)
  end

  defp materialised_sources(edges, opts, docs, cache) do
    outgoing = Enum.group_by(edges, & &1.from_id)

    fresh_docs =
      for {id, _} <- outgoing, not Map.has_key?(cache, id), doc = docs[id], do: doc

    edge_opts_for =
      Visibility.schema_prefetch_fun(fresh_docs, Keyword.put(opts, :dangling, :skip))

    Enum.flat_map_reduce(outgoing, cache, fn {id, edges}, acc ->
      source = Map.get_lazy(acc, id, fn -> materialised_source(docs[id], edge_opts_for) end)

      cond do
        is_nil(source) ->
          {[], Map.put(acc, id, nil)}

        Enum.any?(edges, & &1.plugin_source) ->
          source =
            Map.put_new_lazy(source, :plugin_refs, fn -> plugin_refs(source.visible_source) end)

          {[Map.put(source, :outgoing, edges)], Map.put(acc, id, source)}

        true ->
          {[Map.merge(source, %{outgoing: edges, plugin_refs: []})], Map.put(acc, id, source)}
      end
    end)
  end

  defp materialised_source(nil, _edge_opts_for), do: nil

  defp materialised_source(doc, edge_opts_for) do
    opts = edge_opts_for.(doc)

    if schema = Enum.find(opts[:schemas], &(&1.name == doc.type)) do
      visible_source = Visibility.redact_source(doc, opts)

      %{
        type: doc.type,
        fields: MapSet.new(schema.fields || [], & &1["name"]),
        visible_source: visible_source,
        visible_refs:
          MapSet.new(Content.extract_edges(visible_source, opts), &{&1.kind, &1.to_id}),
        plugin_scopes: PluginEdgeVisibility.scopes(doc)
      }
    end
  end

  defp readable_outbound_edges(source, docs, pks_by_scope, dependencies) do
    plugin_refs = PluginEdgeVisibility.index(source, pks_by_scope)

    Enum.filter(source.outgoing, fn edge ->
      case docs[edge.to_id] do
        nil ->
          false

        target ->
          if edge.plugin_source do
            PluginEdgeVisibility.readable?(edge, plugin_refs, dependencies)
          else
            not MapSet.member?(source.fields, edge.kind) or
              MapSet.member?(
                source.visible_refs,
                {edge.kind, Content.published_id(target.doc_id)}
              )
          end
      end
    end)
  end

  defp plugin_refs(visible_source) do
    for %{kind: kind, to_id: ref} = edge <-
          Visibility.plugin_edges(visible_source),
        is_binary(ref) do
      {Map.get(edge, :plugin_source), kind, ref}
    end
  end

  # Given an edge and the set of frontier ids, return the id on the OTHER side
  # (the neighbour we may visit). nil if neither end is in the frontier (cannot
  # happen for edges we just gathered, but keeps the reducer total).
  defp other_end(%Edge{from_id: from, to_id: to}, frontier_ids) do
    cond do
      MapSet.member?(frontier_ids, from) -> to
      MapSet.member?(frontier_ids, to) -> from
      true -> nil
    end
  end

  # Apply kind + plugin_source filters (the `kinds`/`sources` query params).
  defp filter_edges(edges, opts) do
    kinds = Keyword.get(opts, :kinds)
    sources = Keyword.get(opts, :sources)

    edges
    |> maybe_filter(kinds, fn e -> e.kind in kinds end)
    |> maybe_filter(sources, fn e -> e.plugin_source in sources end)
  end

  defp published_traversal_scope(opts, perspective) do
    Document
    |> scope_query(opts)
    |> maybe_published_only(published_only: perspective == :published)
  end

  defp maybe_filter(edges, nil, _pred), do: edges
  defp maybe_filter(edges, [], _pred), do: edges
  defp maybe_filter(edges, list, pred) when is_list(list), do: Enum.filter(edges, pred)

  defp node_map(%Document{} = d, title) do
    %{
      id: d.id,
      doc_id: d.doc_id,
      type: d.type,
      title: title,
      phantom: false
    }
  end

  # Phantom (ghost) nodes — dangling targets that are NOT in `content_edges`
  # (the FK forbids them) so they never appear as a real node. We re-derive them
  # by re-extracting the visited source docs and keeping the dangling targets,
  # capped @ghost_cap per source with a '+N more broken' overflow marker.
  defp phantom_nodes(hydrated_docs, opts, edge_opts_for) do
    if opts[:dataset] do
      hydrated_docs
      |> Enum.flat_map(fn doc ->
        edge_opts = edge_opts_for.(doc)

        doc
        |> Visibility.redact_source(edge_opts)
        |> Content.extract_edges(Keyword.delete(edge_opts, :visible_to))
        |> Enum.filter(& &1.dangling)
        |> cap_ghosts(doc.doc_id)
      end)
      |> Enum.uniq_by(& &1.broken_id)
    else
      []
    end
  end

  defp with_field_visibility(opts) do
    case opts[:caller_context] do
      nil -> opts
      caller -> Keyword.put_new(opts, :visible_to, caller)
    end
  end

  defp cap_ghosts(dangling_edges, source_doc_id) do
    kept = Enum.take(dangling_edges, @ghost_cap)
    overflow = length(dangling_edges) - length(kept)

    ghosts =
      Enum.map(kept, fn e ->
        %{
          id: nil,
          broken_id: e.to_id,
          via_field: e.field,
          refType: e.refType,
          source: source_doc_id,
          phantom: true,
          title: e.to_id
        }
      end)

    if overflow > 0 do
      ghosts ++
        [
          %{
            id: nil,
            broken_id: "+#{overflow} more broken",
            via_field: nil,
            refType: nil,
            source: source_doc_id,
            phantom: true,
            title: "+#{overflow} more broken"
          }
        ]
    else
      ghosts
    end
  end

  defp render_edge(%Edge{} = e) do
    # `weight` is emitted for the Canvas2D force-sim LAYOUT ONLY — it is NEVER read by
    # ranking (see rank_dependents/3).
    %{
      from_id: e.from_id,
      to_id: e.to_id,
      kind: e.kind,
      weight: e.weight,
      plugin_source: e.plugin_source
    }
  end

  @doc """
  Rank dependent nodes by TOPOLOGY.

  Order: distance ASC → inbound-edge-count DESC → inserted_at ASC.

  NEVER sort by weight — weight is Canvas2D-force-sim-layout-only; ranking is topology
  (distance, fan-in, inserted_at). A future author wiring `edge.weight` into
  this sort would silently couple layout to ranking — do NOT.
  """
  @spec rank_dependents([map()], %{optional(binary()) => non_neg_integer()}, [Edge.t()]) :: [
          map()
        ]
  def rank_dependents(nodes, distance, edges) do
    inbound_counts =
      edges
      |> Enum.group_by(& &1.to_id)
      |> Map.new(fn {to_id, es} -> {to_id, length(es)} end)

    nodes
    |> Enum.map(fn node ->
      Map.merge(node, %{
        distance: Map.get(distance, node.id, 0),
        inbound_count: Map.get(inbound_counts, node.id, 0)
      })
    end)
    # distance ASC, inbound DESC (negate), inserted_at via doc_id tiebreak left to
    # caller ordering — inserted_at is not on the hydrated node, so we sort by the
    # stable doc_id as the inserted_at proxy (hydration order is inserted-stable).
    |> Enum.sort_by(fn n -> {n.distance, -n.inbound_count, n.doc_id} end)
  end

  # Single-arg convenience used by tests / callers that don't need distance/edge
  # context — ranks by inbound_count alone (still weight-free).
  @spec rank_dependents([map()]) :: [map()]
  def rank_dependents(nodes) when is_list(nodes) do
    Enum.sort_by(nodes, fn n -> {Map.get(n, :distance, 0), -Map.get(n, :inbound_count, 0)} end)
  end

  @doc """
  Inbound-edge query over `content_edges` for a published doc id (slug or UUID).

  THE Phase-5 dependency: the Studio unpublish guard uses this INSTEAD of the
  scalar-only `Content.find_referencing_docs/3` because `content_edges` already
  materialised arrayOf-of-reference edges (Phase 2) — `find_referencing_docs`
  undercounts them, the exact blast-radius bug the feature targets.

  Resolves the slug to its `documents.id`, then reads `list_inbound_edges/2` and
  hydrates each referencing source with `via_field` (the `kind`) for the modal.
  Returns `[]` for an unresolvable id (nothing references a non-existent doc).

  ## The public reader's card fields (task-e5c77251c2de9c81)

  Under `published_only: true` (the anonymous `/papers/:slug` reader, its only
  caller) `description` and `event_type` are read off the source rendered by
  `Envelope.render/3` as the ANONYMOUS caller, under the schema
  `opts[:card_schemas]` maps the source's type to. A type with no entry in that
  map gets `nil` for both: the walk resolves no schema of its own (the reader's
  statement budget), so a type it was not handed a schema for fails CLOSED.
  Every other caller is unchanged and reads the raw content.
  """
  @spec reverse_referencers(binary(), keyword()) :: [map()]
  # @canonical capability:doc-backlinks aka:backlinks,references,referenced_by,who_references
  def reverse_referencers(pub_id, opts \\ []) do
    case resolve_pk(pub_id, opts) do
      nil ->
        []

      pk ->
        inbound =
          pk
          |> Content.list_inbound_edges(edge_opts(opts))
          |> Visibility.filter_indexed(
            opts,
            maybe_published_only(scope_query(Document, opts), opts)
          )

        referencer_cards(inbound, opts)
    end
  end

  defp referencer_cards(inbound, opts) do
    from_ids = Enum.map(inbound, & &1.from_id)
    docs_by_id = docs_by_id(from_ids, opts)
    card_fields = referencer_card_fields(opts)

    caller =
      if Keyword.get(opts, :published_only) == true,
        do: CallerContext.anonymous(),
        else: Keyword.get(opts, :caller_context)

    # Fail-closed hydration (MEDIUM-5): a source that did NOT hydrate under
    # the caller's scope — owner_scoped + owned by another user (now dropped
    # by `docs_by_id/2`'s `scope_to_owner`), or out-of-tenant — is REJECTED
    # entirely. Emitting a stub (its UUID as `from_id`/`title`) would leak
    # the existence of an inbound link the caller may not see; dropping it
    # matches `hydrate_docs/2`'s "hydrates to NOTHING" tenancy posture and
    # `PaperBacklinks.section_html`, which already renders nil-source rows
    # as empty.
    inbound
    |> Enum.flat_map(fn %Edge{} = e ->
      case Map.get(docs_by_id, e.from_id) do
        nil ->
          []

        src ->
          fields = card_fields.(src)

          [
            %{
              from_id: e.from_id,
              from_doc_id: src.doc_id,
              title: ReaderTitle.reader_title(src, caller) || e.from_id,
              description: Map.get(fields, "description"),
              event_type: Map.get(fields, "event_type"),
              rev: src.rev,
              updated_at: src.updated_at,
              type: src.type,
              kind: e.kind,
              via_field: e.kind,
              plugin_source: e.plugin_source
            }
          ]
      end
    end)
  end

  @doc """
  Authenticated used-in cards: live schema-declared references plus projected plugin
  edges. Drafts and recent writes do not depend on the published edge index.
  One card per logical source document, preferring a referring draft's title.
  Public readers continue to use `reverse_referencers/2` unchanged.
  """
  def backlinks(id, opts) do
    with %Document{} = target <- resolve_doc(id, Keyword.fetch!(opts, :dataset), opts),
         {:ok, _} <- Map.fetch(docs_by_id([target.id], opts), target.id) do
      dataset = Keyword.fetch!(opts, :dataset)
      schemas = Content.list_schemas(dataset, opts)
      schemas_by_type = Map.new(schemas, &{&1.name, &1})
      ctx = Keyword.get(opts, :caller_context) || CallerContext.anonymous()

      live =
        Content.Query.list_reference_holders(id, dataset, Keyword.put(opts, :schemas, schemas))
        |> reader_titles(ctx)
        |> Enum.map(fn src ->
          %{
            from_id: src.id,
            from_doc_id: Content.published_id(src.doc_id),
            title: src.title || src.doc_id,
            type: src.type,
            rev: src.rev,
            updated_at: src.updated_at,
            description: src.description,
            event_type: src.event_type,
            kind: "references",
            via_field: src.via_field,
            plugin_source: nil
          }
        end)

      projected =
        target.id
        |> Content.list_inbound_edges(edge_opts(opts))
        |> visible_materialised_edges(Keyword.put(opts, :visible_to, ctx))
        |> referencer_cards(opts)
        |> Enum.filter(fn row ->
          row.plugin_source ||
            Envelope.content_field_readable?(schemas_by_type[row.type], row.via_field, ctx)
        end)
        |> Enum.map(&Map.update!(&1, :from_doc_id, fn id -> Content.published_id(id) end))

      (live ++ projected)
      |> Enum.uniq_by(&{&1.type, Content.published_id(&1.from_doc_id)})
    else
      _ -> []
    end
  end

  # Holder rows carry the title column. Re-read each Paper's title with the
  # content it is checked against, so a card shows what the envelope shows.
  defp reader_titles(rows, ctx) do
    ids = for %{type: "paper", id: id} <- rows, do: id

    if ids == [] or BoundBodyQuery.privileged?(ctx) do
      rows
    else
      titles =
        Document
        |> where([d], d.id in ^ids)
        |> select([d], %{
          id: d.id,
          type: d.type,
          doc_id: d.doc_id,
          title: d.title,
          content:
            fragment(
              "jsonb_build_object('title', ?->'title', 'blocks', ?->'blocks', 'body', ?->'body')",
              d.content,
              d.content,
              d.content
            )
        })
        |> Repo.all()
        |> Map.new(&{&1.id, ReaderTitle.reader_title(&1, ctx)})

      Enum.map(rows, fn row ->
        case Map.fetch(titles, row.id) do
          {:ok, title} -> %{row | title: title}
          :error -> row
        end
      end)
    end
  end

  # The map `reverse_referencers/2` reads a source's card fields from. See its
  # @doc: the public reader (`published_only: true`) gets the anonymous Envelope
  # render under the handed schema, or nothing for a type it holds no schema
  # for; every other caller keeps the raw content.
  defp referencer_card_fields(opts) do
    if Keyword.get(opts, :published_only) == true do
      schemas = Keyword.get(opts, :card_schemas, %{})

      fn src ->
        case Map.fetch(schemas, src.type) do
          {:ok, schema} -> Envelope.render(src, schema, CallerContext.anonymous())
          :error -> %{}
        end
      end
    else
      fn src -> src.content || %{} end
    end
  end

  @doc """
  Documents with ZERO inbound AND ZERO outbound edges in `content_edges` — the
  isolated corpus. Scoped by `:workspace_id` / `:project_id` (+ optional
  `:dataset`). Returns hydrated node maps.
  """
  @spec orphans(keyword()) :: [map()]
  def orphans(opts \\ []), do: orphans_bounded(opts).orphans

  @doc """
  `orphans/1` with the BOUND REPORTED — `%{orphans: rows, count: n, limit: l,
  truncated: bool}`.

  The scan bound (`@corpus_scan_limit`) has always been there; what was missing
  was any way for a caller to know it FIRED. A bare list that stops at 5,000 is
  indistinguishable from a corpus that happens to hold exactly 5,000 orphans,
  and `/v1/graph/orphans` shipped that ambiguity to clients as if it were the
  whole answer. This reads `limit + 1` rows and drops the probe row, so
  `truncated` is a MEASUREMENT, not a guess — the same honesty contract
  `/v1/graph` already holds for its node budget.
  """
  @spec orphans_bounded(keyword()) :: %{
          orphans: [map()],
          count: non_neg_integer(),
          limit: pos_integer(),
          truncated: boolean()
        }
  def orphans_bounded(opts \\ []) do
    docs = scoped_docs_query(opts)
    ids = select(docs, [d], d.id)

    connected =
      from(e in Edge,
        where: e.from_id == parent_as(:doc).id or e.to_id == parent_as(:doc).id,
        where: e.from_id in subquery(ids) and e.to_id in subquery(ids),
        select: 1
      )

    rows =
      from(d in subquery(docs),
        as: :doc,
        where: not exists(connected),
        order_by: [asc: d.inserted_at, asc: d.id],
        # +1 PROBE ROW: read one past the bound so a full page can be told
        # apart from an exactly-full corpus. The probe is dropped below.
        limit: ^(corpus_scan_limit() + 1)
      )
      |> Repo.all()
      |> Enum.map(fn d ->
        %{id: d.id, doc_id: d.doc_id, type: d.type, title: d.title}
      end)

    limit = corpus_scan_limit()
    truncated = length(rows) > limit
    rows = Enum.take(rows, limit)

    %{orphans: rows, count: length(rows), limit: limit, truncated: truncated}
  end

  @doc """
  Broken references — the live typed+untyped resolution pass over the scoped
  corpus reporting every reference whose target is not resolvable under the
  `:published` lens. Uses the SAME `Content.extract_edges/2` dangling signal
  (shared `resolve_target_existence` from Phase 2), so a typed and an untyped
  broken ref are reported consistently.

  Returns `[%{from_id, to_id, via_field, refType}]`.
  """
  @spec dangling(keyword()) :: [map()]
  def dangling(opts \\ []), do: dangling_bounded(opts).dangling

  @doc """
  `dangling/1` with the BOUND REPORTED — `%{dangling: rows, count: n, limit: l,
  truncated: bool}`. See `orphans_bounded/1` for why the bare list was dishonest.

  TWO ceilings here, and `truncated` goes true when EITHER fires: the document
  SCAN bound (the corpus walk stops at `limit` docs — the pre-existing one) and
  the ROW bound (one document can emit many broken references, so the folded
  output was unbounded even though its input was not).
  """
  @spec dangling_bounded(keyword()) :: %{
          dangling: [map()],
          count: non_neg_integer(),
          limit: pos_integer(),
          truncated: boolean()
        }
  def dangling_bounded(opts \\ []) do
    opts = with_field_visibility(opts)

    scanned =
      scoped_docs_query(opts)
      |> order_by([d], asc: d.inserted_at, asc: d.id)
      # +1 probe row, exactly as in `orphans_bounded/1`.
      |> limit(^(corpus_scan_limit() + 1))
      |> Repo.all()

    limit = corpus_scan_limit()
    scan_truncated = length(scanned) > limit
    docs = Enum.take(scanned, limit)

    # ONE schema read for the whole fold (per distinct dataset) instead of one
    # per document. The prefetch follows the `:schemas` contract in `edges.ex`.
    edge_opts_for = Visibility.schema_prefetch_fun(docs, opts)

    rows =
      Enum.flat_map(docs, fn doc ->
        edge_opts = edge_opts_for.(doc)

        doc
        |> Visibility.redact_source(edge_opts)
        |> Content.extract_edges(Keyword.delete(edge_opts, :visible_to))
        |> Enum.filter(& &1.dangling)
        |> Enum.map(fn e ->
          %{from_id: e.from_id, to_id: e.to_id, via_field: e.field, refType: e.refType}
        end)
      end)

    row_truncated = length(rows) > limit
    rows = Enum.take(rows, limit)

    %{
      dangling: rows,
      count: length(rows),
      limit: limit,
      truncated: scan_truncated or row_truncated
    }
  end

  # ── Internal scope helpers ──────────────────────────────────────────────────

  # All published docs in the caller's scope. Used by orphans/dangling — both
  # emit a document's title + doc_id + existence, so they carry the SAME
  # row/ownership ACL as the keyed hydration reads (MEDIUM-5): `scope_to_owner/2`
  # is applied UNCONDITIONALLY (typeless corpus read; non-owner_scoped rows have
  # a NULL `owner_id` and pass unchanged), dropping an owner_scoped doc owned by
  # another user from a non-owner's orphans/dangling listing. nil caller_context
  # fails CLOSED to unowned-only (LOW-12).
  defp scoped_docs_query(opts) do
    dataset = Keyword.get(opts, :dataset)
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)
    prefix = "drafts.%"

    query =
      Document
      |> where([d], not like(d.doc_id, ^prefix))
      |> Barkpark.Content.DocumentAccess.scope_generic()
      |> Barkpark.Content.Scope.scope_to_workspace_or_global(workspace_id, project_id)
      |> Barkpark.Content.Scope.scope_to_owner(Keyword.get(opts, :caller_context))
      |> maybe_scope_to_types(Keyword.get(opts, :types))

    query =
      if is_binary(dataset) and dataset != "" do
        where(query, [d], d.dataset == ^dataset)
      else
        query
      end

    # Layer-2 grant narrowing, defense-in-depth (airdrop-grants,
    # ag-backlinks-grant-leak). Inert today — `/v1/graph` orphans/dangling is
    # `:require_token` with no grant fold, so no live caller sets `grant_scoped`
    # here — but the seam keeps the corpus read fail-closed the moment a
    # grant-derived surface ever calls `orphans/1` / `dangling/1`. Byte-identical
    # for every current caller (flag absent; no-op inside the wrapper).
    Scope.maybe_scope_to_grants(query, opts)
  end

  # SCHEMA-VISIBILITY narrowing for the derived corpus reads (orphans/dangling).
  #
  # These two endpoints emit a document's `type` and `title`, so they answer the
  # same question `/v1/graph` answers — "what lives in this corpus?" — and must
  # honour the same clamp. `/v1/graph` runs it as
  # `Content.list_schemas/2 |> Schema.visible_schemas/2`; the caller passes the
  # surviving type NAMES down here as `:types` rather than this module reaching
  # for the schema table itself (`Content.Graph` is kernel-side and has no
  # principal). The clamp's canonical owner stays
  # `Content.Schema.visible_schemas/2` — one predicate, not a hand-copy.
  #
  # `nil` means "no clamp requested" (every direct caller inside the kernel and
  # the test suite), NOT "no types" — the narrowing is opt-in at the seam that
  # knows the principal. An EMPTY list is a real clamp and fails CLOSED: a
  # caller that may see no schemas sees no orphans.
  #
  # OBSERVABLE DELTA TODAY: ~zero, and deliberately so. `/v1/graph/orphans` and
  # `/v1/graph/dangling` are `:require_token`, and `PublicRead.allowed_route?/1`
  # admits only the EXACT two-segment `/v1/graph` — so the one tier the clamp
  # narrows (public-read) is already 403 at the route. This is the same
  # defense-in-depth posture `graph_perspective/2` documents: the route gate is
  # load-bearing today, and this makes the derived reads safe the moment the
  # route gate widens.
  defp maybe_scope_to_types(query, nil), do: query

  defp maybe_scope_to_types(query, types) when is_list(types),
    do: where(query, [d], d.type in ^types)

  defp maybe_scope_to_types(query, _), do: query

  # Resolve a slug/UUID to its documents.id, published-preferred (CASE-ordered,
  # mirroring reference_title/4), scoped by workspace/project (+ optional
  # dataset). Returns the UUID or nil.
  @doc """
  Resolve a `doc_id` (a slug; published-preferred) to its `Document`, within
  `dataset` and the caller's tenancy scope. The single canonical slug→doc
  resolver, shared by the graph engine (`resolve_pk/2`) and the Studio graph
  pane (`PaneBuilder`) — it replaces what were two byte-identical private copies
  (the resolve_pk / resolve_graph_doc duplication). Returns `nil` for a nil or
  unresolvable id.

  Distinct from `Barkpark.Content.Edges.resolve_doc_pk/3`, which ALSO matches a
  raw UUID and scopes datasets via `WriteScope` for edge-endpoint resolution — a
  deliberately richer variant, not a duplicate of this one.

  RAISES `Barkpark.Tasks.AmbiguousTwinError` (409 `ambiguous_dataset`) when the
  id is a `type: "task"` whose winning-tier rows span more than one dataset in
  scope and no `dataset` was named — `Barkpark.Tasks.TwinResolver` rule 3, the
  same refusal `GET /v1/tasks/:doc_id` gives. Non-task types never raise.
  """
  @spec resolve_doc(String.t() | nil, String.t() | nil, keyword()) :: Document.t() | nil
  # @canonical capability:slug-resolve aka:resolve_doc,resolve_pk,slug_to_pk,resolve_doc_pk
  def resolve_doc(nil, _dataset, _opts), do: nil

  def resolve_doc(doc_id, dataset, opts) when is_binary(doc_id) do
    pub_id = Content.published_id(doc_id)
    draft = Content.draft_id(pub_id)

    query =
      Document
      |> where([d], d.doc_id == ^pub_id or d.doc_id == ^draft)
      |> Barkpark.Content.DocumentAccess.scope_generic()
      |> Scope.scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> order_by([d], asc: fragment("CASE WHEN ? LIKE 'drafts.%' THEN 1 ELSE 0 END", d.doc_id))

    query =
      if is_binary(dataset) and dataset != "" do
        where(query, [d], d.dataset == ^dataset)
      else
        query
      end

    # Layer-2 grant narrowing (airdrop-grants, ag-backlinks-grant-leak). Inert
    # unless `opts[:grant_scoped]` (only AssignGrantScope / ResolveWorkspace /
    # LiveScope ever set it), so members/tokens/anonymous stay byte-identical;
    # when set, a grant-derived caller's slug resolution is narrowed to the union
    # of its grant scopes, failing CLOSED (`where: false` → nil) on an uncovered
    # target — that nil is what makes `reverse_referencers` return `[]` for a doc
    # outside the grant ladder instead of leaking its referencers.
    query =
      query
      |> Scope.scope_to_owner(opts[:caller_context])
      |> Scope.maybe_scope_to_grants(opts)
      |> maybe_published_only(opts)

    rows = Repo.all(query)

    # THE ONE RULE (`Barkpark.Tasks.TwinResolver` — read that moduledoc; this
    # resolver writes no second rule). This is the canonical slug resolver for
    # EVERY type, so the refusal is TASK-SCOPED: a `type == "task"` id whose
    # winning-tier rows span more than one dataset of the caller's
    # workspace/project, with no `dataset` named, RAISES
    # `Barkpark.Tasks.AmbiguousTwinError` (409 `ambiguous_dataset`, naming both)
    # instead of letting `List.first` pick a dataset the caller never named.
    # Every other type is untouched — a second copy of a non-task document in
    # another dataset is content replication working as designed.
    #
    # Why RAISE and not `nil`: all three callers (`resolve_pk/2`,
    # `Content.Related`, the Studio `PaneBuilder`) collapse `nil` into "not
    # found"/empty, so a nil would recreate the silent-wrong-answer family one
    # level up — an empty backlinks pane reading as truth. The raise reaches
    # every door identically and already renders as the task doors' own 409.
    #
    # `limit(1) |> Repo.one()` became `Repo.all` + `List.first` for the same
    # reason `choose/3` takes rows: the rule cannot decide from a row the query
    # already dropped. The `where` is an exact doc_id match on two spellings, so
    # the read stays bounded by (types x datasets) for one id.
    Barkpark.Tasks.TwinResolver.refuse_ambiguous_task!(rows, pub_id, dataset)

    List.first(rows)
  end

  defp resolve_pk(id, opts) when is_binary(id) do
    case resolve_doc(id, Keyword.get(opts, :dataset), opts) do
      %Document{id: pk} -> pk
      _ -> nil
    end
  end

  defp docs_by_id([], _opts), do: %{}

  defp docs_by_id(ids, opts) do
    Document
    |> where([d], d.id in ^ids)
    |> scope_query(opts)
    |> maybe_published_only(opts)
    |> Repo.all()
    |> Map.new(fn d -> {d.id, d} end)
  end

  # `published_only: true` — the PUBLIC reader's posture (task-1005db05b44e2c39). The
  # edge table is meant to be the published graph, but that holds only on the
  # default REBUILD path: with `incremental_project` on, a draft save projects
  # the draft row's outbound edges (`Projector.doc_pk/2` falls back to the
  # `drafts.` twin when no published row exists). A source that hydrates to a
  # `drafts.` row is then dropped exactly like an out-of-scope source — the
  # walk's existing fail-closed rule. Studio and other authenticated callers
  # omit the flag and keep seeing drafts.
  defp maybe_published_only(query, opts) do
    if Keyword.get(opts, :published_only) == true,
      do: where(query, [d], not like(d.doc_id, "drafts.%")),
      else: query
  end

  # Apply the caller's tenancy scope to a keyed Document read. Pulls
  # `:workspace_id` / `:project_id` off `opts` and pipes through
  # `Scope.scope_to_workspace_or_global/3` — a real workspace scopes the read
  # (out-of-scope ids drop), an absent one is a deliberate global read (the
  # documented single-tenant / direct-caller back-compat bridge).
  #
  # Row/ownership ACL (MEDIUM-5, core-auth). The graph hydration reads
  # (traversal hydration and `docs_by_id/2`) emit a document's
  # title + doc_id + existence to the caller — the backlinks pane, the Studio
  # graph, the public papers backlinks. Like `Query.get_documents_by_ids/3`,
  # this read is TYPELESS (a graph spans many types), so `scope_to_owner/2` is
  # applied UNCONDITIONALLY: non-owner_scoped rows carry a NULL `owner_id` and
  # always satisfy the clause (byte-identical), while an owner_scoped node owned
  # by another user is dropped from a non-owner's hydration. The
  # `:caller_context` is threaded from the graph's callers via `scope_opts/1`;
  # a caller that threads none (nil) now fails CLOSED to unowned-only rows
  # (LOW-12) instead of leaking every owner's nodes.
  defp scope_query(query, opts) do
    # Layer-2 grant narrowing (airdrop-grants, ag-backlinks-grant-leak) rides
    # last: inert unless `opts[:grant_scoped]` — the flag ONLY AssignGrantScope /
    # ResolveWorkspace / LiveScope set — so every existing caller (members,
    # tokens, anonymous, the graph_test suite's plain `[dataset: ...]` opts) is
    # byte-identical. When set, the keyed graph hydration reads (`docs_by_id/2`,
    # traversal hydration) are restricted to the union of the
    # caller's grant scopes, failing CLOSED (`where: false`) on an
    # absent/uncovering grant — so a grant-derived socket's graph/blast-radius
    # pane can only hydrate nodes within its grant ladder.
    query
    |> Ecto.Queryable.to_query()
    |> Scope.scope_to_workspace_or_global(
      Keyword.get(opts, :workspace_id),
      Keyword.get(opts, :project_id)
    )
    |> Barkpark.Content.DocumentAccess.scope_generic()
    |> Scope.scope_to_owner(Keyword.get(opts, :caller_context))
    |> Scope.maybe_scope_to_grants(opts)
  end
end
