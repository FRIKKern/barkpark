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
  alias BarkparkWeb.GraphController.{Corpus, CorpusAdmission}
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
      |> Corpus.visible_schemas(conn)
      |> Enum.map(& &1.name)

    opts
    |> Keyword.put(:types, types)
    |> Keyword.put(:visible_to, Barkpark.Content.CallerContext.from_conn(conn))
  end

  # ─── GET /v1/graph (whole-dataset corpus graph) ─────────────────────────
  #
  # Every published node + every reference edge in the dataset, for the Web
  # finder's landing graph. The derivation and its ceilings live in
  # `GraphController.Corpus`; the concurrent-derivation cap (503 +
  # Retry-After past it) lives in `GraphController.CorpusAdmission`.
  def graph_corpus(conn, params) do
    case CorpusAdmission.acquire() do
      {:ok, slot} ->
        try do
          derive_graph_corpus(conn, params)
        after
          CorpusAdmission.release(slot)
        end

      :busy ->
        retry_after = CorpusAdmission.retry_after_seconds()

        conn
        |> put_resp_header("retry-after", Integer.to_string(retry_after))
        |> put_status(:service_unavailable)
        |> json(%{
          ok: false,
          reason: "graph_corpus_busy",
          retry_after: retry_after,
          message:
            "too many concurrent /v1/graph derivations (limit #{CorpusAdmission.max_concurrency()}); retry in #{retry_after}s — a slot is held for a whole derivation, not for a moment"
        })
    end
  end

  defp derive_graph_corpus(conn, params) do
    case Corpus.derive(conn, request_dataset(conn), params) do
      {:ok, body} -> json(conn, body)
      {:error, message} -> bad_request(conn, message)
    end
  end

  @doc false
  # Test seam: hold a real slot from the test process so the admission cap can be
  # driven deterministically (no sleeping, no spawned load).
  def __acquire_graph_corpus_slot_for_test__, do: CorpusAdmission.acquire()

  @doc false
  def __release_graph_corpus_slot_for_test__(ref), do: CorpusAdmission.release(ref)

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
