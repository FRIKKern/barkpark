defmodule BarkparkWeb.FederatedSearchController do
  @moduledoc """
  Unified discovery across documents and media via GET /v1/search/:dataset.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.SearchIntelligence
  alias Barkpark.Media
  alias Barkpark.Media.Storage.Access, as: MediaAccess
  alias Barkpark.Search.HitEnvelope
  alias Barkpark.Search.Intelligence
  alias BarkparkWeb.AnonPerspective
  alias BarkparkWeb.ReadPerspective
  alias BarkparkWeb.SearchIntel

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]
  import BarkparkWeb.ParamCoercion, only: [bin: 1]

  @default_surfaces ["documents", "media"]
  @max_limit 100
  @search_perspectives ["published", "drafts", "raw"]

  # An unsupported `?perspective` is REFUSED before any retrieval, exactly as
  # `/v1/data/search` refuses it. `AnonPerspective.parse/1` maps an unknown
  # value to published, so `?perspective=draft` used to answer published hits
  # labelled published, telling the caller nothing about the typo.
  def search(conn, params) do
    case ReadPerspective.unsupported(params, @search_perspectives) do
      nil -> do_search(conn, params)
      bad -> ReadPerspective.refuse(conn, bad, @search_perspectives)
    end
  end

  defp do_search(conn, %{"dataset" => dataset} = params) do
    t0 = System.monotonic_time(:microsecond)
    q = bin(params["q"]) || ""
    limit = bound_limit(params["limit"])
    # Same parse and clamp as `/v1/data/search`, and the same value is recorded
    # below, so the offset recorded is the offset served.
    offset = SearchIntelligence.parse_offset(params)
    surfaces = parse_surfaces(params["surfaces"])
    scope = scope_opts(conn)
    # Pin anonymous callers to :published (returns an ATOM). Previously this
    # controller passed `params["perspective"] || "published"` — a STRING that
    # never matched the retriever's atom-keyed filter, so it fell through to the
    # fail-open catch-all and returned drafts to anonymous callers by default.
    perspective = AnonPerspective.resolve(conn, params)

    # Media ceiling (r2-lane-c authz sweep, 2026-10-01): the media leg's
    # "may see non-public assets?" answer is the TIER-AWARE
    # `MediaAccess.authenticated?/1` — the one the V1 media controller keys its
    # clamp on — never mere token PRESENCE. A `public-read` site token is a real
    # token but a public-tier caller. And the ceiling is applied IN THE QUERY
    # (`visibility_clamp: :public`), so a private asset never enters the page,
    # its highlight snippets or `total`; the post-filter below is kept as a
    # second wall using the same answer.
    media_authed? = MediaAccess.authenticated?(conn)
    media_clamp = if media_authed?, do: [], else: [visibility_clamp: :public]
    page = {limit, offset}

    results =
      surfaces
      |> Enum.map(fn surface ->
        Task.async(fn ->
          search_surface(surface, dataset, q, page, params, scope, perspective, media_clamp)
        end)
      end)
      |> Enum.map(&Task.await(&1, 30_000))

    ms = div(System.monotonic_time(:microsecond) - t0, 1000)
    total_hits = Enum.reduce(results, 0, fn r, acc -> acc + r.total end)

    record_opts = [
      actor_key: SearchIntel.actor_key(conn),
      audience: SearchIntel.audience(conn),
      parent_event_id: SearchIntel.parent_event_id(conn),
      session_key: SearchIntel.session_key(conn),
      source: SearchIntel.source(conn, "federated"),
      record: SearchIntel.should_record?(conn),
      tags: SearchIntel.tags(conn) ++ ["federated"]
    ]

    context = %{
      query: q,
      offset: offset,
      filters: %{"surfaces" => Enum.join(surfaces, ",")}
    }

    record_result =
      Intelligence.record("federated", dataset, context, total_hits, ms, record_opts)

    # `searchEventId: null` IS the honest wire answer for every no-write
    # outcome here (pds-bl-w36-record6-conflation): the id's only use is
    # interaction linking, and "nothing was recorded" needs no companion
    # field — unlike the interaction receipt, no success claim is made. The
    # CAUSE is no longer destroyed: `record/6` names it ({:skipped, reason})
    # and telemetry carries it; a reader who wants it on the wire changes
    # this case, not the recorder.
    search_event_id =
      case record_result do
        {:ok, id} -> id
        {:skipped, _reason} -> nil
        {:rejected, _reason} -> nil
      end

    json(conn, %{
      query: q,
      surfaces: surfaces,
      # The perspective ACTUALLY used, echoed at the root exactly as
      # `QueryController` echoes it at `result.perspective` — same key name,
      # same `to_string/1` shape — so the two read surfaces agree instead of
      # this route inventing a third convention. Load-bearing because
      # `AnonPerspective.resolve/2` SILENTLY clamps an anonymous caller's
      # `?perspective=drafts` down to `:published`, and a decayed/unverifiable
      # bearer is an anonymous caller here (bare `:api` carries neither
      # `strict_on_presented` nor `Plugs.PublicRead`). Without this key the
      # only trace of the downgrade is the per-row `_draft` flag, which a
      # ZERO-ROW page does not carry — so a caller could not distinguish "no
      # drafts matched" from "drafts were never searched". SIGNAL ONLY: the
      # clamp is unchanged and still fails closed.
      perspective: to_string(perspective),
      results:
        Map.new(results, fn r ->
          {r.surface,
           surface_payload(r, CallerContext.from_conn(conn), params["view"], media_authed?)}
        end),
      searchEventId: search_event_id,
      ms: ms
    })
  end

  defp surface_payload(
         %{
           surface: "documents",
           hits: hits,
           total: total,
           meta: meta,
           offset: offset,
           dataset: dataset,
           scope: scope
         },
         caller_context,
         view,
         _media_authed?
       ) do
    # The documents surface rides the SAME shared hit-envelope builder as
    # REST/loopback/WS search (AXI R3), re-keyed to this surface's historical
    # shape (hits/total; no correctedTo/facets/truncation). Multi-type schema
    # resolution drops a non-encrypted private/owner_only/readable_by field for
    # a non-authorized caller; `?view=brief` returns brief hit cards.
    hits
    |> HitEnvelope.build(total, nil, meta,
      caller_context: caller_context,
      schema_resolver: schema_resolver(dataset, scope),
      view: view,
      offset: offset
    )
    |> HitEnvelope.rekey_federated()
  end

  defp surface_payload(
         %{
           surface: "media",
           hits: files,
           total: total,
           meta: meta,
           offset: offset,
           dataset: dataset,
           scope: scope
         },
         _caller_context,
         # Media hits are AssetResponse renders, not documents — the brief
         # document-card view does not apply (out of scope for AXI R3).
         _view,
         media_authed?
       ) do
    docs = Media.asset_docs_for_files(files, dataset, scope)
    render_opts = [include_urls: true]

    # VISIBILITY CLAMP (task-0fcec595765a7b00): this was the one AssetResponse
    # door with no ceiling — `caller_context` used to be discarded (`_caller_context`
    # in the head) and every hit rendered with `include_urls: true` regardless of
    # who asked. Predicate mirrors the private
    # `Barkpark.Media.Storage.Access.delivery_ok?/3` clauses in
    # api/lib/barkpark/media/storage/access.ex: `public` is visible to everyone; `token`/`private`
    # require an AUTHENTICATED caller. This clause mints no SignedUrl
    # (`render_opts` carries no `:conn`/`:sign_urls`), so `delivery_ok?/3`'s
    # `signed` arm never applies here and is intentionally not reproduced.
    # Shape (a), DROP rather than redact: a dropped hit cannot leak a filename,
    # matching the documents-surface sibling above (caller_context threaded into
    # `HitEnvelope.build/5`).
    visible_files =
      Enum.filter(files, fn file ->
        MediaAccess.visibility(Map.get(docs, file.id)) == "public" or media_authed?
      end)

    dropped = length(files) - length(visible_files)

    hits =
      Enum.map(visible_files, fn file ->
        Barkpark.Media.Delivery.AssetResponse.render(file, Map.get(docs, file.id), render_opts)
      end)

    visible_total = max(total - dropped, 0)

    # Paging, spelled as `HitEnvelope.build/5` spells it: the next page starts
    # after every row this page FETCHED (dropped ones included, since `offset`
    # indexes the query's own result set), and `hasMore` reads the total after
    # the visibility clamp, so a clamped-away row never promises a page.
    next_offset = offset + length(files)
    has_more = visible_total > next_offset

    %{
      hits: hits,
      # `total` is the retriever's PRE-FILTER corpus count (`Media.search_files/2`
      # counts before this clamp runs). Subtract the rows dropped from THIS page
      # so the number stays consistent with `hits` actually returned — it must
      # never advertise a clamped-away row. CAVEAT: rows clamped on pages this
      # request never fetched (beyond `limit`/`offset`) are not reflected here,
      # so `total` can still overstate an anonymous caller's true visible corpus
      # across the full result set, not just this page.
      total: visible_total,
      parsedQuery: meta[:parsed],
      highlights: meta[:highlights] || %{},
      recovery: meta[:recovery],
      hasMore: has_more,
      offset: offset,
      nextOffset: if(has_more, do: next_offset, else: nil)
    }
  end

  defp surface_payload(
         %{surface: _surface, hits: hits, total: total, meta: meta},
         _caller_context,
         _view,
         _media_authed?
       ) do
    %{
      hits: hits,
      total: total,
      parsedQuery: meta[:parsed],
      highlights: meta[:highlights] || %{},
      recovery: meta[:recovery]
    }
  end

  defp search_surface(
         "documents",
         dataset,
         q,
         {limit, offset},
         params,
         scope,
         perspective,
         _media_clamp
       ) do
    type = bin(params["type"])

    opts =
      [
        limit: limit,
        offset: offset,
        perspective: perspective,
        type: type
      ] ++ scope

    {docs, total, meta} = Content.search_documents(q, dataset, opts)

    %{
      surface: "documents",
      hits: docs,
      total: total,
      meta: meta,
      offset: offset,
      dataset: dataset,
      scope: scope
    }
  end

  defp search_surface(
         "media",
         dataset,
         q,
         {limit, offset},
         params,
         scope,
         _perspective,
         media_clamp
       ) do
    opts =
      [
        q: q,
        limit: limit,
        offset: offset,
        sort: params["sort"] || "relevance"
      ] ++ scope ++ media_clamp

    {files, total, _facets, meta} = Media.search_files(dataset, opts)

    %{
      surface: "media",
      hits: files,
      total: total,
      meta: meta,
      offset: offset,
      dataset: dataset,
      scope: scope
    }
  end

  defp search_surface(surface, _dataset, _q, _page, _params, _scope, _perspective, _media_clamp) do
    %{surface: surface, hits: [], total: 0, meta: %{}}
  end

  # Per-type schema resolver memoised by `Envelope.render_many_by_type` across
  # the federated document hits — closes the non-encrypted private-field leak on
  # this multi-type surface. Falls back to nil (ciphertext-guard only) on a type
  # whose schema cannot be resolved.
  defp schema_resolver(dataset, scope) do
    fn type ->
      case Content.Schema.get_schema_for_redaction(type, dataset, scope) do
        {:ok, schema} -> schema
        _ -> nil
      end
    end
  end

  defp parse_surfaces(nil), do: @default_surfaces

  defp parse_surfaces(str) when is_binary(str) do
    str
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&(&1 in @default_surfaces))
    # `?surfaces=documents,documents` would otherwise fan the same surface out
    # twice — a redundant parallel Postgres query that also double-counts
    # `total_hits`. Dedup so each requested surface is queried exactly once.
    |> Enum.uniq()
    |> case do
      [] -> @default_surfaces
      list -> list
    end
  end

  # Phoenix parses `?surfaces[]=x` into a list and `?surfaces[k]=v` into a map —
  # neither matched a clause, so an anonymous request 500'd (FunctionClauseError).
  # Fail soft to the defaults, same idiom as bin/1 and the parse_int catch-all below.
  defp parse_surfaces(_), do: @default_surfaces

  defp parse_int(nil, default), do: default

  defp parse_int(str, default) when is_binary(str) do
    case Integer.parse(str) do
      {n, _} when n > 0 -> n
      _ -> default
    end
  end

  defp parse_int(n, _default) when is_integer(n) and n > 0, do: n
  defp parse_int(_, default), do: default

  @doc """
  Clamp a caller-supplied `limit` param to a ceiling of #{@max_limit}, defaulting
  a missing, non-numeric, or non-positive value to 10 (via `parse_int/2`, whose
  `n > 0` guard already rejects `0`/negative).

  This endpoint is anonymous (`pipe_through :api`, no `:require_token`) and fans
  the limit out to EVERY surface (documents + media) in parallel with no
  downstream clamp, so an uncapped value lets a client ask Postgres for unbounded
  rows on two surfaces at once. The ceiling bounds worst-case row counts. Mirrors
  the sibling `SearchController.search` (`min(20)`) and `MediaController`
  (`@max_limit`) clamps.

  ## Examples

      iex> BarkparkWeb.FederatedSearchController.bound_limit("1000000")
      100

      iex> BarkparkWeb.FederatedSearchController.bound_limit("0")
      10

      iex> BarkparkWeb.FederatedSearchController.bound_limit(nil)
      10

      iex> BarkparkWeb.FederatedSearchController.bound_limit("25")
      25
  """
  def bound_limit(raw), do: parse_int(raw, 10) |> min(@max_limit)
end
