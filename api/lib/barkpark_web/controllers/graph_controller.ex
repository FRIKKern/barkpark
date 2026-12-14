defmodule BarkparkWeb.GraphController do
  @moduledoc """
  The content graph's read surface, mounted by CORE in `router.ex` under
  `scope "/v1"` with the `[:api, :require_token]` pipeline:

    * `GET /v1/graph`             — the whole-dataset corpus graph (`graph_corpus/2`)
    * `GET /v1/graph/orphans`     — documents nothing references (`graph_orphans/2`)
    * `GET /v1/graph/dangling`    — references to documents that are not there (`graph_dangling/2`)
    * `GET /v1/graph/:id`         — a BFS over `content_edges` from any content doc (`graph_show/2`)
    * `GET /v1/graph/:id/tasks`   — tasks that cite the doc, the expectation reverse view (`graph_tasks/2`)

  The graph roots on ANY content document, so it is core: it serves with every
  plugin off (`plugin_free_boot_test.exs`), and `Barkpark.Plugins.Capabilities`
  lists these paths as core commands. The actions lived in
  `BarkparkWeb.TasksController`, which the Tasks plugin's `register_routes/1`
  names, so removing Tasks left five routes into its controller
  (decision 0021). They moved here unchanged: same paths, pipeline, responses
  and errors.
  """

  use BarkparkWeb, :controller

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Barkpark.{Content, Repo, Tasks}
  alias Barkpark.Content.Document
  alias Barkpark.Content.Errors
  alias Barkpark.Content.Graph
  alias Barkpark.Tasks.TwinResolver
  alias BarkparkWeb.AnonPerspective
  alias BarkparkWeb.ReadPerspective
  alias BarkparkWeb.TasksController.Params

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # The value set `GET /v1/graph/:id` declares in `Barkpark.Plugins.Capabilities`
  # ("published (default) | drafts (live extract over the drafts corpus)") and
  # therefore in `docs/openapi.json`. NARROWER than the document reads on
  # purpose: `raw` is not offered on this surface.
  @graph_perspectives ["published", "drafts"]

  # ─── GET /v1/graph/:id ──────────────────────────────────────────────────
  #
  # Goal ges/graph-edge-seam Phase 4. BFS over `content_edges` from ANY content
  # doc (gap #4 — mediaAsset, post, book; the blast-radius use case), NOT just
  # tasks. We therefore resolve the root GENERICALLY (no `type == "task"`
  # filter) — see resolve_graph_root/2 — and hand the resolved root's
  # `documents.id` UUID to `Content.Graph.traverse/2`.
  #
  # Query params: depth (clamp 1..5, never 4xx), direction (out|in|both),
  # kinds (csv), sources (csv plugin_source), perspective (published default;
  # `drafts`/`?drafts=true` token-gated — already inside the :require_token
  # tier — flips to a live extract over the drafts corpus, NOT the materialised
  # published-only table).
  # ─── THE READ-SIDE DBConnection CLASSIFICATION, GRAPH DOOR ──────────────
  # task-5a7f007878b56e6a. This is the door the deploy evidence NAMES: the
  # failures read `HEALTH gate failed … bp-doc-id marker is empty — the SSR
  # could not read a content document: graph 500: unknown error
  # (DBConnection.ConnectionError)`. The SSR reaches it through the JS SDK's
  # `GET /v1/graph/:id` (js/packages/core/src/graph.ts).
  #
  # A REGION, for the same reason the query door wraps one: TWO Repo calls sit
  # on this path and either can be refused a checkout — `Repo.all/1` in
  # `resolve_graph_root/2` (the root lookup) and the traversal inside
  # `Content.Graph.traverse/2`. The caller's remedy is `resend` at both.
  #
  # RENDERED HERE, NOT VIA A FALLBACK. This controller declares no
  # `action_fallback`, so this action cannot return an `{:error, …}` tuple the
  # way `QueryController` does. It renders the SAME envelope through
  # `Barkpark.Content.Errors.to_envelope/2`, so the body, the `code`, the 503
  # and the `request_id` stamp are byte-identical to the query door's — one
  # fault, one shape, both doors.
  #
  # NO FAIL-OPEN, AND THE 404 IS THE TRAP HERE. `resolve_graph_root/2` answers
  # `{:error, :not_found}` for a document that genuinely is not there, and a
  # connection fault must NEVER be rounded into that arm: a 404 would tell an
  # SSR build the document is gone, which is a permanent verdict on a transient
  # fault and is exactly the mis-caption this row exists to remove. The rescue
  # is on `DBConnection.ConnectionError` alone; it returns a 503 and never a
  # 404, never `nodes: []`, never a success envelope.
  #
  # BLAST RADIUS, STATED. This covers `GET /v1/graph/:id` and NOTHING ELSE.
  # `graph_corpus/2`, `graph_orphans/2`, `graph_dangling/2` and `graph_tasks/2`
  # are DELIBERATELY NOT WRAPPED and still raise exactly as they did before —
  # the `:graph_orphans` fault seam below exists so a test can PROVE one of
  # those untouched doors is untouched rather than asserting it in prose, the
  # way #15489's `:upsert_prev_doc_lookup` seam pinned `upsert_document/4`.
  def graph_show(conn, %{"id" => id} = params) do
    graph_show!(conn, id, params)
  rescue
    e in DBConnection.ConnectionError ->
      Logger.error(
        "BarkparkWeb.GraphController.graph_show/2: the database connection was lost " <>
          "mid-read (id=#{inspect(id)}) — answering 503 " <>
          "storage_unavailable/connection_unavailable. exception=#{Exception.message(e)}"
      )

      render_connection_fault(conn, e)
  end

  # The graph door's caller-facing sentence. Same contract as the query door's:
  # nothing was read, nothing changed, and an EMPTY GRAPH IS NOT THE ANSWER.
  defp render_connection_fault(conn, %DBConnection.ConnectionError{} = e) do
    message =
      "the database connection was lost while reading the content graph " <>
        "(#{Exception.message(e)}). No nodes or edges were read and nothing " <>
        "was changed. This is transient: resend the identical request. Do NOT " <>
        "treat this as an empty graph — a build that renders what it managed " <>
        "to read will ship a page with no content."

    env = Errors.to_envelope({:error, {:connection_unavailable, :read, message}}, conn)

    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end

  # Test-only fault seam — see `Content.Writer.inject_write_fault!/1` (#15489)
  # for the full argument. `{site, exception_module, message}` so the same seam
  # proves the named 503 AND that a non-connection exception still propagates.
  defp inject_read_fault!(site) do
    case Application.get_env(:barkpark, :reader_fault) do
      {^site, module, message} when is_atom(module) and is_binary(message) ->
        raise module, message

      _ ->
        :ok
    end
  end

  defp graph_show!(conn, id, params) do
    case resolve_graph_root(id, conn) do
      {:ok, %Document{} = root} ->
        # AFTER the existence-hiding 404 below, never before. This is the route
        # with the draft-leak history (graph_draft_leak_test.exs): a refusal
        # raised ahead of root resolution would answer "that id exists, your
        # perspective is wrong" to a caller the endpoint is meant to tell
        # nothing. `raw` is refused here on purpose — the manifest declares this
        # route as published | drafts only, so it is not a missing branch.
        case ReadPerspective.unsupported(params, @graph_perspectives) do
          nil -> graph_traverse(conn, root, params)
          bad -> ReadPerspective.refuse(conn, bad, @graph_perspectives)
        end

      {:error, :not_found} ->
        not_found(conn, "document not found")
    end
  end

  defp graph_traverse(conn, %Document{} = root, params) do
    opts = graph_traverse_opts(root, params, conn)
    inject_read_fault!(:graph_traverse)
    result = Graph.traverse(root, opts)

    json(conn, %{
      ok: true,
      # Published-coalesced so a draft-only root still reports its stable
      # published id (the graph identity), never the `drafts.` twin.
      root: Content.published_id(root.doc_id),
      nodes: result.nodes,
      edges: result.edges,
      dependents: result.dependents,
      truncated: result.truncated,
      truncation_reason: result.truncation_reason,
      # THE PHANTOM-VS-UNREAD DISCRIMINATOR (task-09889a18f174fcb2). `truncated`
      # says the graph is partial; this says WHICH bound made it partial and how
      # much of the corpus was actually read, so a consumer can tell an edge to
      # a target that does not exist (a real broken reference) from one to a
      # target the read never reached. `nil` on every complete read.
      corpus_truncation: result.corpus_truncation
    })
  end

  # ─── GET /v1/graph/:id/tasks — the expectation REVERSE VIEW (lvw-t8) ─────
  #
  # Tasks that cite the root doc (in practice: a paper's `design_doc`/`papers`
  # referencers in `content_edges`), each with its acceptance-criteria
  # expectation state — living-values §8/§9: closing a task with met=true +
  # evidence (the lvw-t9 close mechanism) flips `satisfied` here on the next
  # read. Read-side only; published corpus by construction (the projector
  # rebuilds at `perspective: :published`); bounded by the graph engine's node
  # budget. Root resolution + scope mirror `graph_show` exactly.
  def graph_tasks(conn, %{"id" => id}) do
    case resolve_graph_root(id, conn) do
      {:ok, %Document{} = root} ->
        scope = scope_opts(conn)

        opts =
          scope ++
            [dataset: root.dataset, visible_to: scope[:caller_context], published_only: true]

        %{tasks: tasks, truncated: truncated, unhydrated: unhydrated} =
          Tasks.driven_tasks(root.doc_id, opts)

        json(conn, %{
          ok: true,
          # Published-coalesced, like graph_show — the graph identity.
          root: Content.published_id(root.doc_id),
          tasks: Enum.map(tasks, &render_driven_task/1),
          count: length(tasks),
          truncated: truncated,
          # A citing task whose edge was read but whose document did not
          # hydrate under this read's scope. `truncated` cannot carry it (the
          # node budget never bit), and a short list that reports itself
          # complete is how three real citations stayed invisible for two
          # weeks — task-464b89f30e3f8e41. Always present, `[]` when clean.
          unhydrated: unhydrated
        })

      {:error, :not_found} ->
        not_found(conn, "document not found")
    end
  end

  # `criteria_progress` is omitted when nil (the lvw-t6 envelope convention:
  # consumers omit the segment, never render 0/0).
  defp render_driven_task(%{criteria_progress: nil} = task),
    do: Map.delete(task, :criteria_progress)

  defp render_driven_task(task), do: task

  # ─── GET /v1/graph/orphans ──────────────────────────────────────────────

  # Both derived corpus reads run through `graph_derived_opts/1`, which adds the
  # SAME schema-visibility clamp `/v1/graph` applies (`visible_schemas/2`, the
  # canonical owner) — these endpoints emit a document's `type` and `title`, so
  # they answer the corpus question and must answer it under the corpus clamp.
  # Both also report their BOUND now (`limit` + `truncated`): the 5,000-row scan
  # ceiling was already enforced inside `Content.Graph`, but a bare list that
  # stops at the ceiling is indistinguishable from a complete answer — the same
  # dishonesty `/v1/graph`'s `truncated` flag already fixed for the corpus.
  def graph_orphans(conn, _params) do
    # THE UNTOUCHED-DOOR CONTROL (task-5a7f007878b56e6a). Deliberately NOT
    # wrapped: this seam exists only so a test can prove a connection fault here
    # still propagates as it always did, rather than the PR asserting that
    # blast-radius claim in prose.
    inject_read_fault!(:graph_orphans)

    %{orphans: orphans, count: count, limit: limit, truncated: truncated} =
      Graph.orphans_bounded(graph_derived_opts(conn))

    json(conn, %{
      ok: true,
      orphans: orphans,
      count: count,
      limit: limit,
      truncated: truncated
    })
  end

  # ─── GET /v1/graph/dangling ─────────────────────────────────────────────

  def graph_dangling(conn, _params) do
    %{dangling: dangling, count: count, limit: limit, truncated: truncated} =
      Graph.dangling_bounded(graph_derived_opts(conn))

    json(conn, %{
      ok: true,
      dangling: dangling,
      count: count,
      limit: limit,
      truncated: truncated
    })
  end

  # Scope + dataset + the schema-visibility TYPE allowlist for the two derived
  # corpus reads. The allowlist is derived at READ TIME off the schema rows this
  # caller may see, so a schema flipped to private drops out of orphans/dangling
  # on the very next read — and an empty allowlist fails CLOSED (no types → no
  # rows), never open.
  defp graph_derived_opts(conn) do
    dataset = request_dataset(conn)
    opts = scope_opts(conn) |> Keyword.put(:dataset, dataset)

    types =
      dataset
      |> Content.list_schemas(opts)
      |> visible_schemas(conn)
      |> Enum.map(& &1.name)

    opts
    |> Keyword.put(:types, types)
    |> Keyword.put(:visible_to, Barkpark.Content.CallerContext.from_conn(conn))
  end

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
  # `truncated` goes true whenever EITHER ceiling fired — clients (graph.ts:193)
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

  # THIRD ceiling, and the only one that protects the BOX rather than the
  # payload: a CONCURRENT-DERIVATION CAP.
  #
  # One corpus derivation is cheap in statements and expensive in wall time (it
  # holds a pool connection across every type's document page). During the
  # 2026-07-28 storm `graph_corpus/2` was the top application crash frame in
  # guerrilla's journal — 9,566 frames that day — because concurrent static-site
  # builds each asked for the whole corpus at once, exhausted `POOL_SIZE=10`
  # (config/runtime.exs) and 500-ed UNRELATED requests ("Sent 500 in 32003ms").
  # Denying the route to public-read tokens accidentally shed that load; this
  # slice re-admits the route, so the shedding has to become deliberate.
  #
  # Beyond the cap the request is REFUSED FAST (503 + Retry-After) instead of
  # queueing on the DB pool: a shed request costs one ETS lookup, a queued one
  # costs a connection every other route also needs. Slots are ETS rows keyed by
  # a ref and carrying {owner_pid, deadline}; every acquire first sweeps rows
  # whose OWNER DIED, so a slot cannot leak even if a request process is killed
  # mid-derivation (`after` covers every ordinary exit AND every raise).
  #
  # The ACQUIRE path's saturation races resolve toward REFUSAL, never toward
  # over-admission: the row is inserted BEFORE `:ets.info(:size)` is read, so the
  # latest admitter necessarily counts itself and every racer, sees cap+1 and
  # backs out. Two racers can both back out; at saturation shedding is the
  # intended behaviour, so a spurious 503 is the safe error.
  #
  # THAT CLAIM HELD FOR ACQUIRE AND DID NOT HOLD FOR THE TTL SWEEP. The sweep
  # also reaped rows whose `deadline` had passed, and a deadline is a wall-time
  # GUESS about whether a derivation has finished, not a fact about it. A
  # derivation outliving @graph_corpus_slot_ttl_ms had its row deleted while its
  # owner was still alive and still holding the pool connection this cap exists
  # to protect — and because every acquire sweeps first, an ARRIVING request
  # performed that reap on the live holders' behalf and was then admitted over
  # the cap. It refilled without limit (effective concurrency ~
  # ceil(duration / TTL) x cap) and it was self-amplifying: extra admissions
  # lengthen every derivation, which crosses the TTL more often. Fail-open in
  # the only regime where the cap matters. The deadline arm is now GONE; the
  # deadline itself stays on the row as diagnostic data.
  # The table itself is CORE (`Barkpark.Content.Graph.CorpusSlots`), created at
  # boot by `Barkpark.Application.start/2` so it exists with every plugin off.
  @graph_corpus_slots Barkpark.Content.Graph.CorpusSlots.table()
  @graph_corpus_max_concurrency 4
  @graph_corpus_slot_ttl_ms 60_000

  # WHEN a shed client should come back. This header used to say `1`, which was
  # not derived from anything: a slot is held for a whole derivation, and at
  # SATURATION a derivation is an order of magnitude longer than one second.
  #
  # MEASURED on guerrilla (live, token-carrying, 2026-08-22): one derivation is
  # 2.45 / 2.80 / 3.36s serial-warm; FOUR concurrent — the cap — hold their
  # slots 10.18 / 10.38 / 10.57 / 10.76s. So every shed inside a saturated
  # window is answered ~10s before capacity actually exists.
  #
  # THAT NUMBER IS LOAD-BEARING, not cosmetic: `retry-after: 1` is what a
  # retrying client obeys. search-starter's SSR landing retries a 503 twice
  # (`templates/search-starter/lib/bp-fetch.ts`), so under a saturated cap all
  # three of its attempts landed at t+0.31s / t+1.44s / t+3.58s — every one of
  # them inside the 10.2s hold, every one shed — it then rendered an EMPTY
  # `bp-doc-id`, and the deploy HEALTH gate correctly refused to switch
  # (`deploy/site-deploy-node.sh` health_gate_node, which does NOT retry an
  # empty marker). The cap protected the box by failing every concurrent
  # deploy's health probe. See `stw10-backlog-flagship-health-pool`.
  #
  # The value must therefore OUTLAST a saturated derivation, with headroom over
  # the 10.8s worst case measured above. Clients clamp it (the SDK's
  # MAX_RATE_LIMIT_BACKOFF_MS, bp-fetch's MAX_RETRY_AFTER_MS), so it is advice a
  # caller is free to bound — it is not a promise to block for this long.
  @graph_corpus_retry_after_seconds 12

  def graph_corpus(conn, params) do
    case acquire_graph_corpus_slot() do
      {:ok, slot} ->
        try do
          derive_graph_corpus(conn, params)
        after
          release_graph_corpus_slot(slot)
        end

      :busy ->
        retry_after = graph_corpus_retry_after_seconds()

        conn
        |> put_resp_header("retry-after", Integer.to_string(retry_after))
        |> put_status(:service_unavailable)
        |> json(%{
          ok: false,
          reason: "graph_corpus_busy",
          retry_after: retry_after,
          message:
            "too many concurrent /v1/graph derivations (limit #{graph_corpus_max_concurrency()}); retry in #{retry_after}s — a slot is held for a whole derivation, not for a moment"
        })
    end
  end

  defp derive_graph_corpus(conn, params) do
    dataset = request_dataset(conn)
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
        bad_request(conn, message)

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

        json(conn, %{
          ok: true,
          dataset: dataset,
          nodes: nodes,
          edges: edges,
          truncated: per_type_capped or over_budget,
          truncation_reason: graph_truncation_reason(per_type_capped, over_budget)
        })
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

      {nodes_acc, seen_nodes} =
        Enum.reduce(docs, {nodes_acc, seen_nodes}, fn d, {acc_n, seen} ->
          pid = Content.published_id(d.doc_id)

          if MapSet.member?(seen, pid) do
            {acc_n, seen}
          else
            node = %{id: pid, doc_id: pid, type: d.type, title: d.title || pid, phantom: false}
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
  defp visible_schemas(schemas, conn) do
    Barkpark.Content.Schema.visible_schemas(
      schemas,
      Barkpark.Content.CallerContext.from_conn(conn)
    )
  end

  # ─── corpus admission cap (see the @graph_corpus_max_concurrency comment) ──

  defp acquire_graph_corpus_slot do
    # NO lazy `:ets.new` here. The table is created once from
    # `Barkpark.Application.start/2` via the core
    # `Barkpark.Content.Graph.CorpusSlots.init/0`; a request-path create would hand ownership
    # of the bound to a transient request process, and the bound would die (and
    # silently RESET) with it. If the table is somehow absent the `rescue` below
    # sheds rather than 500s.
    sweep_graph_corpus_slots()

    ref = make_ref()
    deadline = System.monotonic_time(:millisecond) + @graph_corpus_slot_ttl_ms
    :ets.insert(@graph_corpus_slots, {ref, self(), deadline})

    if :ets.info(@graph_corpus_slots, :size) > graph_corpus_max_concurrency() do
      :ets.delete(@graph_corpus_slots, ref)
      emit_graph_corpus_refused()
      :busy
    else
      {:ok, ref}
    end
  rescue
    # The table is created at application boot and never deleted, so this arm is
    # unreachable in a running system. It exists so that a bookkeeping accident
    # can never become a 500 on a read route: with no table there is no bound,
    # and an UNBOUNDED corpus derivation is the failure this cap was built to
    # prevent — so the safe answer is to shed, exactly as saturation races do.
    ArgumentError -> :busy
  end

  # The ONLY consumer of the row's `deadline`, and the accepted answer to the
  # capacity loss recorded on `sweep_graph_corpus_slots/0` below: a slot held by
  # an alive-but-wedged holder is now VISIBLE rather than bounded. Every refused
  # acquire says how many slots are held and how long the OLDEST has been held,
  # so an operator can tell a saturated cap (ages in seconds, ages that move)
  # from a wedged one (ages in minutes, ages that only grow) without reaching
  # into the ETS table. Age is derived from the row's deadline, which is stamped
  # at acquire as `now + @graph_corpus_slot_ttl_ms`.
  defp emit_graph_corpus_refused do
    now = System.monotonic_time(:millisecond)

    oldest_age_ms =
      @graph_corpus_slots
      |> :ets.tab2list()
      |> Enum.map(fn {_ref, _pid, deadline} -> now - deadline + @graph_corpus_slot_ttl_ms end)
      |> Enum.max(fn -> 0 end)

    :telemetry.execute(
      [:barkpark, :graph_corpus, :slot, :refused],
      %{slots: :ets.info(@graph_corpus_slots, :size), oldest_holder_age_ms: oldest_age_ms},
      %{cap: graph_corpus_max_concurrency()}
    )
  end

  defp release_graph_corpus_slot(ref) do
    :ets.delete(@graph_corpus_slots, ref)
  rescue
    # Runs from an `after` clause, i.e. AFTER the response was sent. Raising
    # here would crash the request process for a slot that no longer exists.
    ArgumentError -> :ok
  end

  # Reap slots whose owner DIED, and only those. Liveness is a fact about the
  # holder; the row's deadline is not, so it is diagnostic data here and nothing
  # more (see the @graph_corpus_max_concurrency comment for the over-admission
  # the deadline arm caused).
  #
  # WHY DEAD-ONLY LOSES NOTHING. `graph_corpus/2` wraps the derivation in a
  # lexical `try/after`, and `after` runs on an ordinary return, on a raise, on
  # a throw and on an in-process `exit/1` — so a 15s DBConnection timeout
  # releases its own slot without any sweep. What `after` does NOT cover is an
  # exit signal delivered from ANOTHER process to this untrapping one — `:kill`
  # is the un-trappable case, but `Process.exit(pid, :shutdown)` skips `after`
  # just the same. Every one of those leaves the owner DEAD, which is exactly
  # what this arm reclaims: it is load-bearing and must survive.
  #
  # THE TRADE, stated rather than discovered under review: an alive-but-wedged
  # holder now keeps its slot until it finishes, so a permanently stuck
  # derivation costs one slot of capacity for its lifetime. That is fail-CLOSED
  # capacity loss — the cap sheds a little more than strictly necessary — and it
  # matches this cap's own doctrine that at saturation a spurious 503 is the
  # safe error. Nothing in api/config bounds handler wall time, so the previous
  # behaviour was not "reclaiming stuck work": it was cancelling the bound on
  # HEALTHY long derivations. Killing a wedged owner is a different mechanism
  # with real blast radius (a broken connection instead of a clean 503) and is
  # deliberately NOT done here (filed: acpc-bl-graph-slot-wedged-live-holder).
  #
  # THAT FILING IS NOW RESOLVED, AND THE ANSWER IS: ACCEPT THE CAPACITY LOSS.
  # The kill-bound is not built, for three reasons, recorded here so the next
  # reader does not re-open the trade from the symptom alone:
  #
  #   1. It is a DIFFERENT MECHANISM, not a tighter version of this one. Every
  #      other arm of this cap answers a shed client with a clean 503 and a
  #      `retry-after`; `Process.exit(pid, :kill)` answers an in-flight client
  #      with a broken connection. And because `after` does not run on a kill,
  #      the sweep would have to delete the row itself — so the sweep stops
  #      being a reader of facts about holders and becomes a writer that acts on
  #      a wall-time GUESS, which is exactly the property that made the deleted
  #      deadline arm fail open.
  #
  #   2. ONLY ONE HALF OF A WEDGE IS EVEN UNBOUNDED, and it has no observed
  #      instance. A DB-bound derivation is self-limiting: Ecto's per-query
  #      default raises DBConnection.ConnectionError at 15s and `after` runs on
  #      a raise, so the slot frees itself with no sweep at all (proven by
  #      `graph_corpus_slot_wedge_acceptance_test.exs`). What is unbounded is the
  #      in-memory node/edge dedup — `List.flatten |> Enum.uniq_by` over the
  #      derived documents — which is pure BEAM work with no timeout in front of
  #      it, and nothing in api/config bounds handler wall time (`queue_target`
  #      appears once in the whole api tree, in `config/test.exs`; Bandit's
  #      `read_timeout` gates reading request BYTES, not handler execution). We
  #      have no production or CI report of that phase actually wedging — the
  #      2026-07-28 storm was pool exhaustion, i.e. the DB half. Building a kill
  #      path against a failure mode nobody has seen buys a real blast radius
  #      with a hypothetical.
  #
  #   3. The honest remedy for capacity loss is OBSERVABILITY, not a guess.
  #      There was no way to see this cap's occupancy from outside; there is now
  #      (`emit_graph_corpus_refused/0` above). If a wedge is ever observed —
  #      `oldest_holder_age_ms` climbing past minutes while `slots` sits at the
  #      cap — reopen this with the evidence, and set any TTL well clear of the
  #      32003ms storm request so a healthy slow derivation is never reaped.
  defp sweep_graph_corpus_slots do
    for {ref, pid, _deadline} <- :ets.tab2list(@graph_corpus_slots),
        not Process.alive?(pid) do
      :ets.delete(@graph_corpus_slots, ref)
    end

    :ok
  end

  defp graph_corpus_max_concurrency,
    do:
      Application.get_env(
        :barkpark,
        :graph_corpus_max_concurrency,
        @graph_corpus_max_concurrency
      )

  defp graph_corpus_retry_after_seconds,
    do:
      Application.get_env(
        :barkpark,
        :graph_corpus_retry_after_seconds,
        @graph_corpus_retry_after_seconds
      )

  @doc false
  # Test seam: hold a real slot from the test process so the admission cap can be
  # driven deterministically (no sleeping, no spawned load).
  def __acquire_graph_corpus_slot_for_test__, do: acquire_graph_corpus_slot()

  @doc false
  def __release_graph_corpus_slot_for_test__(ref), do: release_graph_corpus_slot(ref)

  defp graph_corpus_node_budget,
    do: Application.get_env(:barkpark, :graph_corpus_node_budget, @graph_corpus_node_budget)

  defp graph_corpus_per_type_limit,
    do: Application.get_env(:barkpark, :graph_corpus_per_type_limit, @graph_corpus_per_type_limit)

  defp graph_corpus_page_size,
    do: Application.get_env(:barkpark, :graph_corpus_page_size, @graph_corpus_page_size)

  # A graph root may have any visible content type. Draft-only roots are
  # available under the explicit drafts perspective.
  defp resolve_graph_root(id, conn) do
    scope = scope_opts(conn)
    workspace_id = Keyword.get(scope, :workspace_id)
    project_id = Keyword.get(scope, :project_id)
    dataset = conn.params["dataset"]

    pub_id = Content.published_id(id)

    query =
      case graph_perspective(conn, conn.params) do
        :published ->
          from(d in Document, where: d.doc_id == ^pub_id)

        _drafts_or_raw ->
          draft = Content.draft_id(pub_id)

          from(d in Document,
            where: d.doc_id == ^pub_id or d.doc_id == ^draft,
            order_by: [
              asc: fragment("CASE WHEN ? LIKE 'drafts.%' THEN 1 ELSE 0 END", d.doc_id),
              asc: d.id
            ]
          )
      end
      |> Barkpark.Content.DocumentAccess.scope_generic()
      |> Params.maybe_filter_workspace(workspace_id)
      |> Params.maybe_filter_project(project_id)
      |> Params.maybe_filter_dataset(dataset)
      |> Barkpark.Content.Scope.scope_to_owner(scope[:caller_context])
      |> Barkpark.Content.Scope.maybe_scope_to_grants(scope)

    inject_read_fault!(:graph_root)
    rows = Repo.all(query)
    TwinResolver.refuse_ambiguous_task!(rows, pub_id, dataset)

    case List.first(rows) do
      %Document{} = doc -> {:ok, doc}
      _ -> {:error, :not_found}
    end
  end

  # The graph read perspective, clamped through the AnonPerspective chokepoint.
  # Params.parse_perspective keeps this surface's `?drafts=true` alias, but an
  # anon-pinned caller (tokenless, or the browser-shipped public-read
  # credential — charter D60/D61) is pinned to :published regardless of the
  # param. DEFENSE-IN-DEPTH ONLY on this route today: public-read is already
  # 403 at /v1/graph/* (route-level), so this clamp's observable delta is ~zero
  # — the LOAD-BEARING gate is resolve_graph_root honouring the perspective.
  defp graph_perspective(conn, params) do
    if AnonPerspective.anon_pinned?(conn) do
      :published
    else
      Params.parse_perspective(params)
    end
  end

  # Build the keyword opts for Content.Graph.traverse/2 from query params + the
  # resolved root (for dataset/scope). perspective rides graph_perspective/2 —
  # the AnonPerspective-clamped resolver — NOT the conn-blind param parse alone
  # (the old comment's ":require_token IS the gate" assumption was invalidated
  # by the browser-shipped public-read token, #6270 / SR-2).
  defp graph_traverse_opts(%Document{} = root, params, conn) do
    scope_opts(conn)
    |> Keyword.put(:dataset, root.dataset)
    |> Keyword.put(:visible_to, Barkpark.Content.CallerContext.from_conn(conn))
    |> Keyword.put(:depth, Params.parse_int(params["depth"], nil))
    |> Keyword.put(:direction, Params.parse_direction(params["direction"]))
    |> Keyword.put(:kinds, Params.csv_list(params["kinds"]))
    |> Keyword.put(:sources, Params.csv_list(params["sources"]))
    |> Keyword.put(:perspective, graph_perspective(conn, params))
  end

  # The dataset string a graph read scopes to: the optional `dataset` query
  # param, "production" by default. Fails soft on a non-binary value, like the
  # same helper in `BarkparkWeb.TasksController`.
  defp request_dataset(conn) do
    case conn.params["dataset"] do
      dataset when is_binary(dataset) -> dataset
      _ -> "production"
    end
  end

  defp bad_request(conn, message) do
    conn
    |> put_status(:bad_request)
    |> json(%{ok: false, reason: "bad_request", message: message})
  end

  defp not_found(conn, message) do
    conn
    |> put_status(:not_found)
    |> json(%{ok: false, reason: "not_found", message: message})
  end
end
