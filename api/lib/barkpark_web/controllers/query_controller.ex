defmodule BarkparkWeb.QueryController do
  use BarkparkWeb, :controller

  import Ecto.Query, only: [from: 2, where: 3]

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.DraftId
  alias Barkpark.Content.Envelope
  alias Barkpark.Content.Expand
  alias Barkpark.Content.PreviewLocations
  alias Barkpark.Content.Scope
  alias Barkpark.Repo
  alias BarkparkWeb.AnonPerspective
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Http.IfNoneMatch
  alias BarkparkWeb.ReadPerspective
  alias BarkparkWeb.StrictReadParams

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  require Logger

  action_fallback(BarkparkWeb.FallbackController)

  # The value sets THESE routes declare in `Barkpark.Plugins.Capabilities` (and
  # therefore in `docs/openapi.json`). Kept as attributes so the refusal envelope
  # and the acceptance check can never drift apart the way the private forks did.
  @document_perspectives ["published", "drafts", "raw"]
  @counts_perspectives ["published"]

  def index(conn, %{"dataset" => dataset, "type" => _type} = params) do
    # task-8b96938b28964500: an unknown dataset leaf is a 404 that names it,
    # for EVERY principal, before the auth gate. It used to be an admin-only
    # 200 empty page beside an anonymous "document not found".
    case dataset_gate(:index_dataset, "index/2 (dataset=#{inspect(dataset)})", conn, dataset) do
      :ok -> index_in_dataset(conn, params)
      refusal -> refusal
    end
  end

  defp index_in_dataset(conn, %{"dataset" => dataset, "type" => type} = params) do
    # THE AUTH-PATH READ IS ITS OWN REGION (task-66ec6750399f649f). The
    # `schema_public?/3` leg of the gate below is a Repo read that sat OUTSIDE
    # `query_index/4`'s rescue region — see `public_gate/5`. Its three answers
    # are kept SEPARATE from each other on purpose: `false` is an authorization
    # verdict, `{:error, …}` is a storage refusal, and they must never collapse.
    case public_gate(
           :index_auth,
           "index/2 (dataset=#{inspect(dataset)} type=#{inspect(type)})",
           conn,
           type,
           dataset
         ) do
      # The storage refusal answers from the SAME position in the ordering the
      # raise used to leave from: after nothing, before the perspective check.
      {:error, _} = fault ->
        fault

      false ->
        {:error, :not_found}

      true ->
        cond do
          # An unsupported ?perspective is a 400, not a silent downgrade — the
          # existence-hiding 404 above comes FIRST so the refusal can never become
          # an existence probe, exactly the ordering counts/2 uses.
          bad = unsupported_read_perspective(params) ->
            refuse_read_perspective(conn, bad)

          # Owner ruling #53 (2026-10-03): `?limit=abc` used to answer 200 with
          # the default page and `?offset=abc` read as page one. A non-integer is
          # now a 400 naming the parameter; an out-of-range integer is still
          # clamped below. Same position as the perspective refusal: after the
          # existence-hiding 404, so it cannot become an existence probe.
          bad = StrictReadParams.malformed_int(params, ["limit", "offset"]) ->
            StrictReadParams.refuse_int(conn, bad)

          # A list-shaped `?fields[]=` or `?order[]=` used to be ignored:
          # whole documents, sorted by update time. Refused like ?limit.
          bad = StrictReadParams.malformed_shape(params, ["fields", "order"]) ->
            StrictReadParams.refuse_shape(conn, bad)

          true ->
            query_index(conn, dataset, type, params)
        end
    end
  end

  # ─── THE AUTH-PATH READ, OUTSIDE BOTH REGIONS (task-66ec6750399f649f) ───
  #
  # THE GAP A RESCUE-SHAPED AUDIT CANNOT SEE. `index/2` and `show/2` each have
  # a rescue region — `query_index/4` and `show_doc/5` — so both pass the
  # predicate "does this action have a rescue?", which is the predicate the two
  # previous rounds of this work used. But the gate they consult FIRST,
  # `Content.schema_public?/3` (→ `Content.Schema.get_schema/3` → `Repo`), is
  # evaluated in the action body, OUTSIDE its own region. A checkout refused at
  # that one call rendered an opaque, non-retryable 500 on the two doors
  # everyone believed were covered.
  #
  # WHY THIS IS A RESTRUCTURE AND NOT A WRAP. The call sat inside a `cond`
  # whose CLAUSE ORDERING implements existence-hiding: the 404 arm must be
  # decided BEFORE the `?perspective` 400, or the refusal becomes an existence
  # probe (pinned by `query_controller_perspective_test.exs` "an ANONYMOUS
  # caller on a private type gets 404, not the 400" and the sibling arm in
  # `read_perspective_strict_test.exs`). You cannot hoist the call above the
  # cond without either evaluating it for callers who never needed it, or
  # moving the decision. So the SHORT-CIRCUIT is preserved literally — the
  # Repo read still happens only when the caller is neither preview nor
  # token-authed, exactly as `preview?(conn) or authed?(conn) or
  # schema_public?(…)` did — and only its RESULT is widened from a boolean to
  # three values.
  #
  # NO FAIL-OPEN, AND HERE THAT IS SHARPER THAN AT A LIST DOOR. The other
  # doors' trap is an empty page; this one's is an AUTHORIZATION VERDICT. A
  # rescue that recovered into `false` would render a refused checkout as
  # "this type is not public" — a permanent 404, manufactured out of a
  # transient fault, on a type that may well be public. The callers below
  # match `true` and `false` EXPLICITLY and never `_`, so a fault value can
  # never take the open branch by falling through, and this helper returns the
  # `{:error, …}` tuple unchanged rather than folding it into a boolean.
  #
  # NARROW: `read_region/3` is reused verbatim (not a third spelling of the
  # same refusal), so this arm matches `DBConnection.ConnectionError` and
  # nothing wider, and answers the same 503
  # `storage_unavailable`/`connection_unavailable` as the other seven doors.
  #
  # BLAST RADIUS. The `:index_auth` and `:doc_show_auth` seams are this
  # helper's only sites; `backlinks/2`, `related/2`, `counts/2`,
  # `tag_browse/2` and `tag_docs/2` gate on `preview?/1` + `authed?/1` alone,
  # which read `conn.assigns` and reach no storage at all — derived by reading
  # every module-level `def` in this file and classifying its storage reads,
  # not by trusting the lists in the comments above.
  @spec public_gate(atom(), String.t(), Plug.Conn.t(), String.t(), String.t()) ::
          boolean() | {:error, {:connection_unavailable, :read, String.t()}}
  defp public_gate(site, where, conn, type, dataset) do
    if preview?(conn) or authed?(conn) do
      true
    else
      read_region(site, where, fn -> Content.schema_public?(type, dataset, scope_opts(conn)) end)
    end
  end

  # ─── THE READ-SIDE DBConnection CLASSIFICATION (task-5a7f007878b56e6a) ───
  #
  # THE READ TWIN OF PR #15489. That row wrapped `Content.Writer.create_document/4`
  # so a checkout lost mid-write answers 503 `storage_unavailable` /
  # `connection_unavailable` instead of 500 `internal_error / "unknown error
  # (DBConnection.ConnectionError)"`. It deliberately did not widen into the read
  # path, and the read path had the identical hole: zero `rescue` in all of
  # `content/query.ex`, `content/graph.ex` and `content.ex`.
  #
  # WHY THE READ SIDE IS THE WORSE HALF. A 500 on create fails loudly and the
  # caller resends. A 500 on read happens INSIDE an SSR build: the page renders
  # with no content document, the deploy's HEALTH gate reads an empty
  # `bp-doc-id` marker and refuses the switch after the whole build has been
  # paid for — and the failure is then captioned by its SYMPTOM ("marker is
  # empty") rather than its CAUSE (the pool). `internal_error` is not on
  # `BarkparkCloud.Sites.Deploy.transient_refusal?/1`'s list, so the one
  # condition that clears by itself was the one every caller was told to
  # escalate.
  #
  # THE FIX IS A REGION, NOT A CALL SITE — the same argument #15489 made at the
  # write door. Every Repo call inside `query_index!/4` can be refused a
  # checkout (`fetch_schema`, `Content.list_documents_page/3`, `Expand.expand/4`,
  # the optional `?count=true` total, `Content.schema_hash_for_dataset/2`,
  # `maybe_resolve_tasks/3`) and the caller's remedy is identical at every one of
  # them: resend. Naming a single call site would leave the other five raising.
  #
  # NO FAIL-OPEN — THE SHARP EDGE ON A READ PATH. `rescue e in
  # DBConnection.ConnectionError` matches that ONE struct. The rescue returns an
  # `{:error, …}` tuple and can never return `{:ok, _}`, `[]`, or a 200 with an
  # empty `documents` list. That matters more here than at the write door: an
  # empty 200 is precisely the shape that produced the deploy failures this row
  # was filed from, so a rescue that "recovered" into an empty page would ship a
  # WORSE defect than the 500 it replaced. Any other exception — a
  # `Postgrex.Error`, an `Ecto.QueryError`, an `ArgumentError` from a bad filter
  # — propagates exactly as it did before.
  #
  # BLAST RADIUS, STATED. This region covers `GET /v1/data/query/:dataset/:type`
  # and NOTHING ELSE. It originally recorded `backlinks/2`, `related/2`,
  # `counts/2` and the document-show door as DELIBERATELY NOT WRAPPED; all of
  # them have since been brought to this same arm — show_doc/5 by
  # pds-bl-census-read-path-500-under-load, and the rest (plus `tag_browse/2`
  # and `tag_docs/2`, which this comment never knew about) by
  # task-410d4f889ee526c1 via `read_region/3`. The `:query_index` fault seam
  # below is still this region's only site, and a sibling
  # seam in `TasksController` pins the untouched graph doors the same way
  # #15489's `:upsert_prev_doc_lookup` seam pinned `upsert_document/4`.
  defp query_index(conn, dataset, type, params) do
    query_index!(conn, dataset, type, params)
  rescue
    e in DBConnection.ConnectionError ->
      Logger.error(
        "BarkparkWeb.QueryController.index/2: the database connection was lost mid-read " <>
          "(dataset=#{inspect(dataset)} type=#{inspect(type)}) — answering 503 " <>
          "storage_unavailable/connection_unavailable. exception=#{Exception.message(e)}"
      )

      {:error, {:connection_unavailable, :read, read_fault_message(e)}}
  catch
    :throw, {:expand_too_large, count, cap} -> expand_too_large(conn, count, cap)
  end

  # The caller-facing sentence. Where the write twin's message warns that the
  # write is AMBIGUOUS, this one says the opposite and says it first: nothing
  # was read, nothing changed, and an empty result is NOT the answer to this
  # request. That sentence is the deliverable — the deploys this row came from
  # failed because an unreadable corpus was rendered as an empty page.
  defp read_fault_message(%DBConnection.ConnectionError{} = e) do
    "the database connection was lost while reading documents " <>
      "(#{Exception.message(e)}). No documents were read and nothing was " <>
      "changed. This is transient: resend the identical request. Do NOT treat " <>
      "this as an empty result — a build that renders what it managed to read " <>
      "will ship a page with no content."
  end

  # Test-only fault seam, mirroring `Content.Writer.inject_write_fault!/1`
  # (PR #15489) verbatim in intent: the SQL sandbox cannot produce a REAL
  # rescuable transport failure — a pool timeout under
  # `Ecto.Adapters.SQL.Sandbox` arrives as an ownership-shutdown EXIT and takes
  # the test's own connection with it — so the test raises the exact exception
  # the live 500 carried, at the exact read it was raised at. The config value
  # is `{site, exception_module, message}` so the SAME seam proves both halves:
  # a `DBConnection.ConnectionError` becomes the named 503, and ANY OTHER
  # exception still propagates untouched. `nil` in every non-test env.
  defp inject_read_fault!(site) do
    case Application.get_env(:barkpark, :reader_fault) do
      {^site, module, message} when is_atom(module) and is_binary(message) ->
        raise module, message

      _ ->
        :ok
    end
  end

  # ─── THE SAME CLASSIFICATION AT THE FIVE REMAINING READ DOORS (task-410d4f889ee526c1) ───
  #
  # THE RESIDUE THE TWO REGIONS ABOVE NAMED. `query_index/4` and `show_doc/5`
  # each stated their blast radius and each named the doors left outside it.
  # Those doors are in the SAME controller, answer the SAME pool fault, and
  # were still rendering it as 500 `internal_error` — which
  # `BarkparkCloud.Sites.Deploy.transient_refusal?/1` does not treat as
  # transient, so a caller that retries transient failures does NOT retry
  # these. A census or gate that reaches one of them during a degraded-pool
  # minute reads a hard, permanent failure wearing a generic sentence.
  #
  # THE DOOR SET IS DERIVED, NOT INHERITED. Every public action in this
  # controller that can reach storage: `index/2` and `show/2` (already inside
  # their regions), and `backlinks/2`, `related/2`, `counts/2`, `tag_browse/2`
  # and `tag_docs/2` — FIVE, not the three the filing named. `tag_browse/2` and
  # `tag_docs/2` post-date the comments above and were never on anyone's list.
  #
  # AND THE DOOR-SHAPED DERIVATION WAS ITSELF TOO COARSE, which is the lesson
  # this helper now carries: `index/2` and `show/2` were classified "already
  # inside their regions" on the strength of the action HAVING a region, while
  # their `Content.schema_public?/3` auth read sat outside it. The unit is a
  # storage READ, not an action. `public_gate/5` (task-66ec6750399f649f) routes
  # those two reads through this same helper, so `read_region/3` now has SEVEN
  # sites: `:backlinks`, `:related`, `:counts`, `:tag_browse`, `:tag_docs`,
  # `:index_auth` and `:doc_show_auth`.
  #
  # ONE REGION HELPER, BECAUSE THE ARGUMENT IS IDENTICAL AT ALL FIVE. Each door
  # is a single storage region — `Content.Graph.reverse_referencers/2`,
  # `Content.Related.related_documents/3`, the `published_type_counts/2`
  # aggregate, `Content.TagDistribution.per_type/3`, `Content.docs_with_tag/4`
  # — and at every one of them the caller's remedy is the same: resend.
  #
  # NARROW ON PURPOSE. `rescue e in DBConnection.ConnectionError` matches that
  # ONE struct. A bare `rescue`, or one that also took `Ecto.QueryError`, would
  # make the storage fault this exists to make LEGIBLE indistinguishable from a
  # bug in the query. Every other exception propagates exactly as before.
  #
  # NO FAIL-OPEN. The arm returns an `{:error, …}` tuple and can never return a
  # 200. These five doors all answer a COUNT or a LIST, so the trap here is the
  # empty one: `{backlinks: [], count: 0}` read as "this document has no
  # backlinks" is a false answer a caller cannot tell from a true one. They
  # also all hide existence with 404, so degrading into not-found would be the
  # same lie in the other direction. Both are asserted, per door.
  defp read_region(site, where, fun) when is_function(fun, 0) do
    inject_read_fault!(site)
    fun.()
  rescue
    e in DBConnection.ConnectionError ->
      Logger.error(
        "BarkparkWeb.QueryController.#{where}: the database connection was lost mid-read " <>
          "— answering 503 storage_unavailable/connection_unavailable. " <>
          "exception=#{Exception.message(e)}"
      )

      {:error, {:connection_unavailable, :read, read_fault_message(e)}}
  end

  defp query_index!(conn, dataset, type, params) do
    inject_read_fault!(:query_index)
    t0 = System.monotonic_time(:microsecond)
    perspective = AnonPerspective.resolve(conn, params)
    # Clamp to the same bounds Content.list_documents enforces (limit [1,1000],
    # offset [0,100_000] — see Content.Query) so the echoed limit/offset in the
    # response body match what the query actually used. Otherwise a paginator
    # reading `limit`/`offset` back computes the wrong next page.
    limit = parse_int(params["limit"], 100) |> min(1000) |> max(1)
    offset = parse_int(params["offset"], 0) |> max(0) |> min(100_000)
    order = parse_order_param(params["order"])
    collation = parse_collation(params["collation"])

    filter_map =
      params
      |> Map.get("filter", %{})
      |> normalize_filter_map()
      |> with_id_prefix(params["id_prefix"])

    expand_spec = parse_expand(params["expand"])
    facets = parse_facet_params(params)
    collapse = parse_collapse(params["collapse"])

    schema = fetch_schema(conn, type, dataset)
    caller_context = CallerContext.from_conn(conn)

    cond do
      # task-341a5d9e63ffdcc3: a broken bracket spelling (`?filter[[=x`,
      # `filter[title=x`) decodes to a top-level key nothing reads, and a blank
      # or bracketed field (`filter[%20]=x`, `filter[a]]=x`) is no field at all.
      # Either one used to run the query as if unfiltered. Refuse it by name.
      param = malformed_filter_param(params) ->
        {:error, {:malformed_filter_param, param}}

      # Owner ruling #53: `?expand=` naming a field that is not a reference
      # field on this type used to answer 200 with nothing expanded.
      refusal = expand_refusal(conn, params["expand"], expand_spec, type, dataset, schema) ->
        refusal

      # An unparseable flat --filter string normalizes to an {:error, …}
      # sentinel, never %{} — an empty map here used to slip past both
      # guards below and SILENTLY return the UNFILTERED set (D75: `--filter
      # 'tags hasStrong x:50'` exited 0 with every row). A refusal naming
      # the accepted grammar beats a silent passthrough.
      match?({:error, _}, filter_map) ->
        filter_map

      # An unrecognised non-empty ?order= spec used to silently default to
      # :updated_at_desc (a DIFFERENT order than asked), hiding a client typo
      # as a successful response — the Gyldendal S2 silent-failures class.
      # parse_order_param/1 now returns {:error, {:invalid_order, spec}}
      # instead; route it to the existing Ecto.Changeset 422 validation_failed
      # envelope (no new error code) naming the bad spec and the grammar.
      match?({:error, _}, order) ->
        order_error(order)

      # An unknown ?collation= is refused by name, like an unknown order spec:
      # answering in the database collation would be a different order than
      # the one asked for.
      match?({:error, _}, collation) ->
        collation_error(collation)

      # Fail CLOSED on an unknown filter operator. Otherwise it falls through
      # the query builder's catch-all (apply_field_op/4) and SILENTLY returns
      # every row — a typo'd op (?filter[status][bogus]=x) looked like it
      # filtered but didn't. Checked here so the reject beats the query.
      bad = invalid_filter_op(filter_map, reference_ops_allowed?(conn)) ->
        case bad do
          # A documented operator whose value/shape can't be honoured carries
          # its OWN message — the shared "unknown filter operator" wording
          # contradicted itself for hasStrong/is/$or (see invalid_filter_op/1).
          {:clause, message, details} ->
            {:error, {:invalid_filter_clause, message, details}}

          {field, op} ->
            {:error, {:invalid_filter_op, field, op}}
        end

      # WS-B MEDIUM-4: reject a filter/order that targets a field this caller may
      # not SEE — otherwise the WHERE/ORDER becomes an oracle to binary-search or
      # sort by a hidden field's value even though the body is redacted. Checked
      # BEFORE the query so the COUNT/order never runs over a forbidden field.
      field = forbidden_query_field(filter_map, order, schema, caller_context) ->
        {:error, {:forbidden_field, field}}

      # A malformed `?facet=` / `?facet_range[…]=` is a 400 naming the parameter.
      match?({:error, _, _, _}, facets) ->
        refuse_facets(conn, facets)

      # A facet counts a field's values, so it is an oracle like a filter.
      field = forbidden_facet_field(facets, schema, caller_context) ->
        {:error, {:forbidden_field, field}}

      # `?collapse=` groups by a field's value, an oracle like a filter.
      collapse == :error ->
        refuse_collapse(conn, params["collapse"])

      is_binary(collapse) and not Envelope.field_readable?(schema, collapse, caller_context) ->
        {:error, {:forbidden_field, collapse}}

      true ->
        # TRUNCATION SIGNAL. `list_documents_page/3` reads one row past the page
        # and reports whether it materialised, so `hasMore` is an EXACT answer
        # for the price of one row — no COUNT. Without it an exhausted page and
        # a truncated one were byte-identical: `count`, `limit` and `offset` read
        # the same whether the type holds exactly `limit` rows or a million,
        # `total` appeared only if the caller knew to pass ?count=true, and the
        # default page is 100 — so every type past 100 documents silently
        # truncated for every consumer that did not know the trick.
        # `/v1/media/:dataset/search` has carried hasMore all along; this brings
        # the document query path to the same contract.
        {docs, has_more} =
          Content.list_documents_page(
            type,
            dataset,
            [
              perspective: perspective,
              filter_map: filter_map,
              limit: limit,
              offset: offset,
              order: order,
              collation: collation,
              content_keys: content_keys(params, expand_spec, type, conn)
            ] ++ collapse_opts(collapse) ++ scope_opts(conn)
          )

        base_rendered = Envelope.render_many(docs, schema, caller_context)
        # A collapsed set's representatives depend on the order, so the total,
        # facets and group counts read it too.
        read_opts =
          [filter_map: filter_map, order: order, collation: collation] ++ collapse_opts(collapse)

        # Same split as `show_doc!/5` (task-0e0cb2167c6fcdea): captured
        # between Expand.expand/4 and project_fields/maybe_resolve_tasks, so
        # `maybe_source_map_many/5` can diff it against `base_rendered` for
        # expand provenance before `?fields=`/task-resolution touch it.
        expanded =
          base_rendered
          |> Expand.expand(
            expand_spec,
            dataset,
            [published_only: AnonPerspective.anon_pinned?(conn), caller_context: caller_context] ++
              scope_opts(conn)
          )

        rendered =
          expanded
          |> project_fields(parse_fields(params["fields"]))
          |> maybe_resolve_tasks(conn, params)

        source_map = maybe_source_map_many(conn, params, docs, base_rendered, expanded)

        inner =
          %{
            perspective: to_string(perspective),
            documents: rendered,
            count: length(docs),
            limit: limit,
            offset: offset,
            hasMore: has_more
          }
          |> maybe_put_next_offset(has_more, limit, offset)
          |> maybe_put_total(conn, params, type, dataset, perspective, read_opts)
          |> maybe_put_facets(conn, type, dataset, perspective, read_opts, facets)
          |> maybe_put_collapse(conn, type, dataset, perspective, read_opts, docs)

        schema_hash = Content.schema_hash_for_dataset(dataset, scope_opts(conn))
        etag = list_etag(dataset, type, rendered)

        respond(
          conn,
          inner,
          schema_hash,
          list_sync_tags(dataset, type, rendered),
          etag,
          cache_validator(etag, schema_hash, page_shape(inner)),
          t0,
          source_map
        )
    end
  end

  # A media asset's holders include fields holding its blob's Sanity id
  # (image-<sha1>-…, file-<sha1>-…, source_id), as the delete guard counts them
  # (task-bace4f482af160a9). Media resolves them; the graph read stays generic.
  defp asset_holder_opts(opts, id) do
    case Barkpark.Media.sanity_ref_patterns_for_asset(id, Keyword.fetch!(opts, :dataset), opts) do
      [] -> opts
      patterns -> Keyword.put(opts, :asset_ref_patterns, patterns)
    end
  end

  @doc """
  Inbound references — the documents that reference `:id` (Sanity's
  `*[references($id)]`). Wraps `Content.Graph.backlinks/2`, which is
  FAIL-CLOSED: a referencing source the caller can't see (out-of-tenant,
  owner-scoped to another user, unpublished-to-anon) is dropped entirely — never
  stubbed — so backlinks never leak the existence of an unreadable link. Scoping
  is `[dataset: dataset] ++ scope_opts/1`, the same opts an internal caller
  passes (see `Content.Edges`). Auth mirrors a doc read: preview or a token,
  otherwise 404 (existence-hiding, like `index`).
  """
  def backlinks(conn, %{"dataset" => dataset, "id" => id}) do
    if preview?(conn) or authed?(conn) do
      # See `read_region/3`: a pool checkout refused here used to render as an
      # opaque, NON-retryable 500. `{backlinks: [], count: 0}` would be worse —
      # a caller cannot tell it from "this document is referenced by nothing".
      read_region(:backlinks, "backlinks/2 (dataset=#{inspect(dataset)} id=#{inspect(id)})", fn ->
        opts = [dataset: dataset] ++ scope_opts(conn)

        backlinks =
          id
          |> Content.Graph.backlinks(asset_holder_opts(opts, id))
          |> redact_backlink_content(dataset, opts)

        json(conn, %{
          result: %{backlinks: backlinks, count: length(backlinks)},
          syncTags: ["bp:ds:#{dataset}:backlinks:#{id}"]
        })
      end)
    else
      {:error, :not_found}
    end
  end

  # Ids one batch read takes (task-09a413c1d4d582d3).
  @backlinks_batch_max 100

  @doc """
  `backlinks/2` for several documents in one request (task-09a413c1d4d582d3):
  `?ids=a,b,c` (at most #{@backlinks_batch_max}) answers
  `{"result": {"byId": {"a": {"backlinks": [...], "count": n}, ...}}}`. Each id
  goes through the same `Content.Graph.backlinks/2` and redaction as a single
  read, so an id the caller cannot read answers an empty list, as it does there.
  A studio that read one id per selected document (a bulk unpublish of 300) spent
  300 requests of its token's budget; this is one. Same auth: preview or a token,
  otherwise 404.
  """
  def backlinks_batch(conn, %{"dataset" => dataset} = params) do
    if preview?(conn) or authed?(conn) do
      with {:ok, ids} <- backlinks_batch_ids(params["ids"]) do
        read_region(
          :backlinks,
          "backlinks_batch/2 (dataset=#{inspect(dataset)} ids=#{length(ids)})",
          fn ->
            opts = [dataset: dataset] ++ scope_opts(conn)

            by_id =
              Map.new(ids, fn id ->
                backlinks =
                  id
                  |> Content.Graph.backlinks(asset_holder_opts(opts, id))
                  |> redact_backlink_content(dataset, opts)

                {id, %{backlinks: backlinks, count: length(backlinks)}}
              end)

            json(conn, %{
              result: %{byId: by_id},
              syncTags: Enum.map(ids, &"bp:ds:#{dataset}:backlinks:#{&1}")
            })
          end
        )
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  How many documents reference each id, without reading them
  (task-881bbea8c99b1599): `?ids=a,b,c` (at most #{@backlinks_batch_max}),
  optional `?type=` for the referring type. Answers
  `{"result": {"byId": {"a": 12, ...}, "source": "schema", "note": ...}}`.

  Counts the referrers `backlinks/2` reads live, through fields the schema
  declares (and objects inside them), under the same scope and field
  visibility, so a referrer the caller could not read never moves a number.
  A document counts once per id. A preview or anonymous-pinned caller counts
  published referrers only. Projected plugin edges are NOT counted, so a
  count can be lower than `len(backlinks)` for a target only a plugin links
  to; `source` and `note` say so in the body. Same auth as backlinks.
  """
  def backlink_counts(conn, %{"dataset" => dataset} = params) do
    if preview?(conn) or authed?(conn) do
      with {:ok, ids} <- backlinks_batch_ids(params["ids"]) do
        read_region(
          :backlinks,
          "backlink_counts/2 (dataset=#{inspect(dataset)} ids=#{length(ids)})",
          fn ->
            opts =
              [
                require_published: preview?(conn) or AnonPerspective.anon_pinned?(conn),
                type: if(is_binary(params["type"]) and params["type"] != "", do: params["type"])
              ] ++ scope_opts(conn)

            json(conn, %{
              result: %{
                byId: Content.count_reference_holders(ids, dataset, opts),
                source: "schema",
                note: "schema-declared references only; plugin edges are not counted"
              },
              syncTags: Enum.map(ids, &"bp:ds:#{dataset}:backlinks:#{&1}")
            })
          end
        )
      end
    else
      {:error, :not_found}
    end
  end

  defp backlinks_batch_ids(raw) do
    ids =
      if(is_binary(raw), do: String.split(raw, ","), else: [])
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      ids == [] ->
        backlinks_batch_error("give the document ids as ?ids=a,b,c")

      length(ids) > @backlinks_batch_max ->
        backlinks_batch_error(
          "at most #{@backlinks_batch_max} ids per request; got #{length(ids)}"
        )

      true ->
        {:ok, ids}
    end
  end

  defp backlinks_batch_error(message) do
    {:error,
     {:validation_failed, "query parameter ids", %{"ids" => [message]},
      "Send 1 to #{@backlinks_batch_max} comma-separated document ids, or read one id at /v1/data/backlinks/:dataset/:id."}}
  end

  @doc """
  "Used on N pages" (Studio J62, task-c5d5e045e7efcc96): backlinks/2's own
  list, resolved into readable consumer-site URLs via each backlink's own
  schema desk.preview template. Byte-identical scoping/auth to backlinks/2
  -- same Content.Graph.backlinks/2 call (live + indexed reference holders,
  deduplicated, field-visibility filtered), same preview-or-token gate, so
  this can never surface more than backlinks already does. A backlink whose
  type declares no template, or whose template needs :slug and the document
  has none, is OMITTED -- never emitted with a guessed/wrong URL
  (PreviewLocations.resolve/4).
  """
  def locations(conn, %{"dataset" => dataset, "id" => id} = params) do
    if preview?(conn) or authed?(conn) do
      read_region(:locations, "locations/2 (dataset=#{inspect(dataset)} id=#{inspect(id)})", fn ->
        opts = [dataset: dataset] ++ scope_opts(conn)
        backlinks = Content.Graph.backlinks(id, asset_holder_opts(opts, id))

        url_scope = %{
          workspace_slug: params["workspace_slug"],
          project_slug: params["project_slug"]
        }

        locations = PreviewLocations.resolve(backlinks, dataset, opts, url_scope)

        json(conn, %{
          result: %{locations: locations, count: length(locations)},
          syncTags: ["bp:ds:#{dataset}:backlinks:#{id}"]
        })
      end)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Related documents — shared weighted tags fused with inbound references
  (authoring-excellence D68–D71). Wraps `Content.Related.related_documents/3`:
  the tag leg is strength-aware SQL over the `tags_meta` GENERATED column
  (LEAST min-strength credit per shared name + main_tag bonus), the reference
  leg reuses `Content.Graph.reverse_referencers/2`'s FAIL-CLOSED hydration
  (an unreadable referencing source is dropped, never stubbed), and fusion is
  by doc identity in Elixir. A source with zero weighted tags degrades to
  backlink-only related. Scoping threads `scope_opts/1` exactly like
  `backlinks/2`; auth mirrors a doc read: preview or a token, otherwise 404
  (existence-hiding, like `backlinks`).
  """
  def related(conn, %{"dataset" => dataset, "id" => id} = params) do
    if preview?(conn) or authed?(conn) do
      # See `read_region/3`. Both legs of the fusion (the tags_meta SQL and
      # `reverse_referencers/2`) can be refused a checkout, and an empty
      # `related` list is indistinguishable from a genuinely unrelated document.
      read_region(:related, "related/2 (dataset=#{inspect(dataset)} id=#{inspect(id)})", fn ->
        related =
          Content.Related.related_documents(
            id,
            dataset,
            [limit: parse_int(params["limit"], 10)] ++ scope_opts(conn)
          )

        json(conn, %{
          result: %{related: related, count: length(related)},
          syncTags: ["bp:ds:#{dataset}:related:#{id}"]
        })
      end)
    else
      {:error, :not_found}
    end
  end

  # A backlink row's `description` / `event_type` are lifted from the
  # referencing document's `content` by `Graph.reverse_referencers/2`. Every
  # other read sends content through `Envelope.render/3`, which drops a private
  # / owner_only / readable_by field; this route handed it out raw (found in
  # the task-3c68de39a19285c4 authz sweep, graph.ex ~1370). The gate lives HERE,
  # on the one JSON route that emits both fields, rather than inside
  # `reverse_referencers/2`: that function feeds the anonymous paper readers
  # under a pinned statement budget (reader_query_baseline_test.exs), and a
  # per-type schema read there blows it. One schema read per SOURCE type, and
  # only for rows that carry one of the two fields.
  defp redact_backlink_content(rows, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context) || CallerContext.anonymous()

    if match?(%CallerContext{is_admin: true}, ctx) do
      rows
    else
      types =
        for r <- rows, r.description != nil or r.event_type != nil, uniq: true, do: r.type

      schemas =
        Map.new(types, fn type ->
          case Content.Schema.get_schema_for_redaction(type, dataset, opts) do
            {:ok, schema} -> {type, schema}
            _ -> {type, nil}
          end
        end)

      Enum.map(rows, fn r ->
        schema = Map.get(schemas, r.type)

        r
        |> gate_backlink_field(:description, "description", schema, ctx)
        |> gate_backlink_field(:event_type, "event_type", schema, ctx)
      end)
    end
  end

  defp gate_backlink_field(row, key, field, schema, ctx) do
    if Map.get(row, key) != nil and not Envelope.field_readable?(schema, field, ctx),
      do: Map.put(row, key, nil),
      else: row
  end

  @doc """
  Bundled per-type published-document counts for a dataset (AXI charter
  decision 19 / `data.counts`). ONE `GROUP BY d.type` aggregate — never a
  per-type loop — over the tenancy-scoped, published set, so a bare `bp <noun>`
  can show live counts across every type in a single cheap round trip
  (index-covered by `documents_workspace_project_type_dataset_id_index`).

  Perspective is fixed to `:published` (the single perspective agents care
  about; per-perspective counts change the query shape) and a `?perspective`
  naming anything else is REFUSED with a 400 (PDS-D303). It used to be read and
  silently discarded: `?perspective=raw` and `?perspective=zzzbogus` both
  returned 200 with a byte-identical published body still labelled
  `"perspective":"published"` — a caller counting drafts got the published
  number and no way to know. Honouring `raw` here would change a frozen shape
  AND widen an existence-count surface this design deliberately hides, so the
  endpoint says no instead of lying. FROZEN response shape, which the CLI slice
  consumes verbatim:

      {"ok": true, "dataset": "<ds>", "perspective": "published",
       "counts": {"<type>": N, ...}}

  Tenancy FAILS CLOSED: the aggregate pipes through
  `Scope.scope_to_workspace/3` (a `nil` workspace yields zero rows, never every
  tenant's counts) + project narrowing. An unscoped `GROUP BY` would be a
  cross-tenant existence-count leak — the exact class the batch-count helpers
  guard against. Auth mirrors a doc read: preview or a token, otherwise 404
  (existence-hiding, like `backlinks`) — a per-type census across ALL types
  must not surface private-type existence to an anonymous caller.
  """
  def counts(conn, %{"dataset" => dataset} = params) do
    cond do
      # Existence-hiding FIRST: an anonymous caller gets the same 404 whatever
      # perspective it names, so the refusal below never becomes a probe.
      not (preview?(conn) or authed?(conn)) ->
        {:error, :not_found}

      unsupported_perspective(params) ->
        refuse_perspective(conn, unsupported_perspective(params))

      true ->
        # See `read_region/3`. The FROZEN shape's `counts` map is the trap: a
        # pool checkout refused mid-aggregate must not render as `{}`, which a
        # caller reads as "this dataset is empty".
        read_region(:counts, "counts/2 (dataset=#{inspect(dataset)})", fn ->
          json(conn, %{
            ok: true,
            dataset: dataset,
            perspective: "published",
            counts: published_type_counts(conn, dataset)
          })
        end)
    end
  end

  # `nil` (absent) and "published" are the honoured inputs; anything else comes
  # back so the refusal can name the value the caller actually sent. The
  # published-only list is what THIS route declares in the capabilities
  # manifest — `ReadPerspective` is deliberately per-route, not one hardcoded
  # set, because counts, graph and the document reads honour three different
  # value sets.
  defp unsupported_perspective(params),
    do: ReadPerspective.unsupported(params, @counts_perspectives)

  # Canonical 400 `malformed` envelope (code/hint/request_id owned by
  # Content.Errors), with a message that names the parameter and the one value
  # this endpoint honours — a refusal a caller can act on, unlike the silent
  # published body it used to get.
  defp refuse_perspective(conn, value) do
    ReadPerspective.refuse(conn, value, @counts_perspectives,
      message:
        "unsupported perspective #{inspect(value)} on /v1/data/counts — this endpoint " <>
          "counts the published perspective only; omit ?perspective or pass published"
    )
  end

  # ONE grouped aggregate: published docs (drafts.-prefixed ids excluded, the
  # `apply_perspective(:published)` clause), scoped to the tenant + dataset,
  # grouped by type. Returns `%{type => count}`; an empty scope is `%{}`.
  defp published_type_counts(conn, dataset) do
    opts = scope_opts(conn)
    prefix = DraftId.drafts_prefix() <> "%"

    from(d in Document,
      where: not like(d.doc_id, ^prefix),
      group_by: d.type,
      select: {d.type, count(d.id)}
    )
    |> Scope.scope_to_workspace(
      Keyword.get(opts, :workspace_id),
      Keyword.get(opts, :project_id)
    )
    # task-e6939d27b7e0b3aa: the same row narrowing every document read applies
    # (`Content.Query`): owner-scoped rows of other owners, and — for a
    # grant-derived caller (`AssignGrantScope` sits on this route) — only the
    # grant's ladder. Without these a grantee got the census of EVERY type and
    # dataset in the workspace, outside the grant it holds.
    |> Scope.scope_to_owner(Keyword.get(opts, :caller_context))
    |> Scope.maybe_scope_to_grants(opts)
    |> scope_counts_to_dataset(dataset, opts)
    |> Repo.all()
    |> Map.new()
  end

  # Same dataset discriminator `Content.Query.list_documents` applies (resolve
  # the dataset_id, else fall back to the dataset string), so counts see exactly
  # the rows a list read of the same dataset would.
  defp scope_counts_to_dataset(query, dataset, opts) do
    case Content.resolve_read_dataset_id(dataset, opts) do
      id when is_binary(id) ->
        where(query, [d], d.dataset_id == ^id or (is_nil(d.dataset_id) and d.dataset == ^dataset))

      _ ->
        where(query, [d], d.dataset == ^dataset)
    end
  end

  @doc """
  Tag-registry browse — per-tag per-type published-document counts
  (authoring-excellence ae-w10 / manifest `tag.browse`). Wraps
  `Content.TagDistribution.per_type/3` with the CALLER'S tenant scope
  (`scope_opts/1`) — NEVER the daily worker's `opts: []` global call shape,
  which here would be a cross-tenant existence-count leak (the exact class
  `data_counts_test.exs` guards). The SQL rows `{type, tag, count}` are
  regrouped in Elixir to per-tag rows `{tag, counts: {type => n}, total}`
  sorted total DESC (tag asc tie-break).

  Perspective is published-only BY DESIGN: draft and published copies are
  SEPARATE rows, so counting drafts would double-count every doc with an open
  draft twin — the registry counts the published vocabulary, the corpus the
  publish wall governs. NOT an extension of the FROZEN `/v1/data/counts`
  shape (per-TYPE census) — this is the per-TAG registry, a different read.
  Auth mirrors a doc read: preview or a token, otherwise 404
  (existence-hiding, like `backlinks`).
  """
  def tag_browse(conn, %{"dataset" => dataset} = params) do
    if preview?(conn) or authed?(conn) do
      # See `read_region/3`. This door is NOT in either older region's stated
      # blast radius because it did not exist when they were written — it was
      # found by enumerating the module, not by reading a list.
      read_region(:tag_browse, "tag_browse/2 (dataset=#{inspect(dataset)})", fn ->
        rows =
          Content.TagDistribution.per_type(parse_types(params["type"]), dataset, scope_opts(conn))

        tags = regroup_tag_rows(rows)

        json(conn, %{
          result: %{tags: tags, count: length(tags)},
          syncTags: ["bp:ds:#{dataset}:tags"]
        })
      end)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Tag detail — the documents carrying `:tag`, RANKED BY THAT TAG'S STRENGTH
  (authoring-excellence ae-w10 / manifest `tag.docs`). Wraps
  `Content.docs_with_tag/4` with `order: :strength`: a `desc_nulls_last`
  lateral over the `tags_meta` GENERATED column (NULLS LAST is mandatory —
  legacy unweighted carriers rank last, not first), tie-broken title asc,
  doc_id asc. Each entry projects `{doc_id, type, title, strength, rationale,
  main_tag_match}` — the title COLUMN, and the matched (strongest) entry's
  strength/rationale (NULL for a legacy flat carrier). The generic `order=`
  grammar cannot express a parameterized per-tag order — dedicated read only.

  Published-only (`published_only: true` — same by-design posture as
  `tag_browse`); tenancy threads `scope_opts/1` exactly like `backlinks/2`;
  auth mirrors a doc read: preview or a token, otherwise 404
  (existence-hiding).
  """
  def tag_docs(conn, %{"dataset" => dataset, "tag" => tag} = params) do
    if preview?(conn) or authed?(conn) do
      # See `read_region/3`. Same derivation as `tag_browse/2`; an empty
      # `documents` list here says "no document carries this tag".
      read_region(:tag_docs, "tag_docs/2 (dataset=#{inspect(dataset)} tag=#{inspect(tag)})", fn ->
        docs =
          Content.docs_with_tag(
            tag,
            parse_types(params["type"]),
            dataset,
            [order: :strength, published_only: true] ++ scope_opts(conn)
          )

        json(conn, %{
          result: %{tag: tag, documents: docs, count: length(docs)},
          syncTags: ["bp:ds:#{dataset}:tags:#{tag}"]
        })
      end)
    else
      {:error, :not_found}
    end
  end

  # The tag reads' `?type=` grammar: a comma list, default paper,task (the two
  # weighted-tag corpora). Blank/absent falls back to the default.
  @default_tag_types ~w(paper task)
  defp parse_types(nil), do: @default_tag_types

  defp parse_types(param) when is_binary(param) do
    case param |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> @default_tag_types
      types -> types
    end
  end

  defp parse_types(_), do: @default_tag_types

  # `{type, tag, count}` SQL rows → per-tag registry rows, biggest first.
  defp regroup_tag_rows(rows) do
    rows
    |> Enum.group_by(& &1.tag)
    |> Enum.map(fn {tag, tag_rows} ->
      %{
        tag: tag,
        counts: Map.new(tag_rows, &{&1.type, &1.count}),
        total: tag_rows |> Enum.map(& &1.count) |> Enum.sum()
      }
    end)
    |> Enum.sort_by(&{-&1.total, &1.tag})
  end

  def show(conn, %{"dataset" => dataset, "type" => type, "doc_id" => doc_id} = params) do
    # NO anonymous caller may fetch a draft by id — neither a read-only
    # public share nor a plain tokenless read of a public schema (publish is
    # the act of making content public; a `drafts.` id is unpublished by
    # definition). Rejected as not-found BEFORE any get_document call — the
    # same 404 path the controller already returns for a missing doc. An
    # `:edit` share and any token/preview caller pass through unchanged.
    #
    # STILL FIRST. This clause reads `conn.assigns` and the id string only, so
    # it reaches no storage and cannot fault; keeping it ahead of the auth gate
    # preserves the original cond's first-clause-wins ordering exactly.
    if AnonPerspective.anon_pinned?(conn) and String.starts_with?(doc_id, "drafts.") do
      {:error, :not_found}
    else
      case dataset_gate(:doc_show_dataset, "show/2 (dataset=#{inspect(dataset)})", conn, dataset) do
        :ok -> show_in_dataset(conn, dataset, type, doc_id, params)
        refusal -> refusal
      end
    end
  end

  # task-8b96938b28964500: the doc door answers an unknown dataset leaf the
  # same 404 the query door does, after the storage-free drafts refusal above.
  defp show_in_dataset(conn, dataset, type, doc_id, params) do
    # See `public_gate/5` (task-66ec6750399f649f): the `schema_public?/3` leg
    # of this gate is a Repo read that sat outside `show_doc/5`'s region.
    case public_gate(
           :doc_show_auth,
           "show/2 (dataset=#{inspect(dataset)} type=#{inspect(type)} doc_id=#{inspect(doc_id)})",
           conn,
           type,
           dataset
         ) do
      {:error, _} = fault ->
        fault

      false ->
        {:error, :not_found}

      true ->
        cond do
          # AFTER the two existence-hiding 404s above, never before — otherwise the
          # refusal answers "this document exists but your perspective is wrong" to
          # a caller the endpoint is meant to tell nothing. Same ordering as counts/2.
          bad = unsupported_read_perspective(params) ->
            refuse_read_perspective(conn, bad)

          # A list-shaped `?fields[]=` used to return the whole document.
          bad = StrictReadParams.malformed_shape(params, ["fields"]) ->
            StrictReadParams.refuse_shape(conn, bad)

          true ->
            show_doc(conn, dataset, type, doc_id, params)
        end
    end
  end

  # task-8b96938b28964500: an unknown dataset leaf, for every principal. The
  # read runs in its OWN region site, so the auth gate's short-circuit (an
  # authed caller never pays the schema read) is untouched, and a pool fault
  # here answers the same 503 as every other read door.
  defp dataset_gate(site, where, conn, dataset) do
    case read_region(site, where, fn ->
           Barkpark.Content.WriteScope.read_dataset_known?(dataset, scope_opts(conn))
         end) do
      true -> :ok
      false -> {:error, {:not_found, "dataset #{inspect(dataset)} not found"}}
      {:error, _} = fault -> fault
    end
  end

  # `?perspective` on the two document read paths honours exactly the three
  # values the manifest advertises. Anything else USED TO BE SILENTLY ACCEPTED:
  # AnonPerspective.parse/1 has a catch-all that maps every unrecognised string
  # to :published, so `?perspective=bogus` returned 200 over the published set —
  # on doc-get with no echo at all, and on query with `"perspective":"published"`
  # in the body, actively telling the caller its typo had been honoured.
  #
  # /v1/data/counts has refused this since it learned to (refuse_perspective/2
  # below); these two endpoints are brought to the same model rather than the
  # catch-all being changed, because parse/1's fail-safe default is relied on by
  # every OTHER caller and narrowing it there would be a much wider blast radius
  # than this defect justifies.
  #
  # nil (absent) is fine. The value is returned so the refusal can name what the
  # caller actually sent.
  defp unsupported_read_perspective(params),
    do: ReadPerspective.unsupported(params, @document_perspectives)

  defp refuse_read_perspective(conn, value),
    do: ReadPerspective.refuse(conn, value, @document_perspectives)

  # ─── THE SAME CLASSIFICATION AT THE DOC-GET DOOR (pds-bl-census-read-path-500-under-load) ───
  #
  # WHY THIS DOOR, AND WHY IT WAS THE ONE LEFT. The read-side rescue above
  # covers `GET /v1/data/query/:dataset/:type` and says so: "`backlinks/2`,
  # `related/2`, `counts/2` and the document-show door are DELIBERATELY NOT
  # WRAPPED". That was a defensible line to draw until you read what the census
  # actually does when the paginated door misbehaves. The filing this arm comes
  # from records the remedy verbatim: "WORKAROUND USED THIS WAVE, not a fix:
  # per-row verification switched to GET /v1/data/doc/production/task/<id>".
  #
  # So the fallback the board gate reaches for when the sweep door is unhappy —
  # under exactly the concurrent write load that made the sweep door unhappy —
  # was the one door still answering 500 `internal_error` for a pool checkout
  # it was merely refused. `BarkparkCloud.Sites.Deploy.transient_refusal?/1`
  # keys retry grace on the CODE and `internal_error` is not on its transient
  # list, so the degraded-pool minute escalated as a hard failure on the very
  # path chosen to survive it.
  #
  # THE FAULT SHAPE IS MEASURED, NOT ASSUMED. A starved real pool (a second
  # `Barkpark.Repo` instance, `pool: DBConnection.ConnectionPool`, `pool_size:
  # 1`, `queue_target: 10`, one held connection) refused the census read with
  # `** (DBConnection.ConnectionError) connection not available and request was
  # dropped from queue after 54ms` — raised, not exited, so a `rescue` on that
  # one struct is the right instrument and `catch :exit` would be cargo.
  #
  # SAME REGION ARGUMENT, SAME NON-FAIL-OPEN. Every Repo call inside
  # `show_doc!/5` can be refused a checkout — `get_document_for_perspective`,
  # `fetch_schema`, `Expand.expand/4`, `maybe_resolve_tasks/3`,
  # `Content.schema_hash_for_dataset/2` — and the remedy at all of them is
  # resend. `rescue e in DBConnection.ConnectionError` matches that ONE struct;
  # the arm returns an `{:error, …}` tuple and can never return `{:ok, _}`, a
  # 404, or a 200 carrying a half-rendered document. The 404 matters here the
  # way an empty list mattered next door: this door hides existence with
  # not-found, so a rescue that degraded into 404 would tell a census the row
  # was DELETED. Any other exception propagates exactly as before.
  #
  # BLAST RADIUS, STATED. `GET /v1/data/doc/:dataset/:type/:doc_id` (and its
  # `/w/:ws/p/:project` mirror) and NOTHING else; the `:doc_show` seam is this
  # region's only site. `backlinks/2`, `related/2` and `counts/2` were listed
  # here as still raising — task-410d4f889ee526c1 closed them, and the two
  # tag doors this comment never enumerated, through `read_region/3`.
  defp show_doc(conn, dataset, type, doc_id, params) do
    show_doc!(conn, dataset, type, doc_id, params)
  rescue
    e in DBConnection.ConnectionError ->
      Logger.error(
        "BarkparkWeb.QueryController.show/2: the database connection was lost mid-read " <>
          "(dataset=#{inspect(dataset)} type=#{inspect(type)} doc_id=#{inspect(doc_id)}) — " <>
          "answering 503 storage_unavailable/connection_unavailable. " <>
          "exception=#{Exception.message(e)}"
      )

      {:error, {:connection_unavailable, :read, read_fault_message(e)}}
  catch
    :throw, {:expand_too_large, count, cap} -> expand_too_large(conn, count, cap)
  end

  defp show_doc!(conn, dataset, type, doc_id, params) do
    inject_read_fault!(:doc_show)
    t0 = System.monotonic_time(:microsecond)
    expand_spec = parse_expand(params["expand"])
    schema = fetch_schema(conn, type, dataset)

    # Owner ruling #53: an `?expand=` naming a non-reference field is a 400. It
    # depends on the type's schema only, never on whether `doc_id` exists, so
    # answering it before the lookup reveals nothing about the document.
    with nil <- expand_refusal(conn, params["expand"], expand_spec, type, dataset, schema),
         {:ok, doc} <- get_document_for_perspective(conn, doc_id, type, dataset, params) do
      caller_context = CallerContext.from_conn(conn)

      base_rendered = Envelope.render(doc, schema, caller_context)

      # Captured BETWEEN Expand.expand/4 and project_fields/maybe_resolve_tasks
      # (task-0e0cb2167c6fcdea) — `source_map` needs the post-expand,
      # pre-projection envelope to diff against `base_rendered` and find which
      # fields Expand actually resolved; `?fields=` narrowing or task
      # resolution afterward would hide or further mutate those fields for no
      # reason `maybe_source_map/5` cares about (it already reads from
      # `base_rendered`, not the `?fields=`-projected `rendered`, for the
      # SAME reason — see that function's doc).
      expanded =
        [base_rendered]
        |> Expand.expand(
          expand_spec,
          dataset,
          [published_only: AnonPerspective.anon_pinned?(conn), caller_context: caller_context] ++
            scope_opts(conn)
        )
        |> hd()

      rendered =
        [expanded]
        |> project_fields(parse_fields(params["fields"]))
        |> maybe_resolve_tasks(conn, params)
        |> hd()

      schema_hash = Content.schema_hash_for_dataset(dataset, scope_opts(conn))
      etag = doc_etag(doc)
      sync_tags = doc_sync_tags(dataset, type, doc.doc_id)
      source_map = maybe_source_map(conn, params, doc, base_rendered, expanded)

      respond(
        conn,
        rendered,
        schema_hash,
        sync_tags,
        etag,
        cache_validator(etag, schema_hash),
        t0,
        source_map
      )
    end
  end

  # task-f18edb4599e06308 (candidate 1) — `?sourceMap=true`, DRAFTS/RAW ONLY.
  # Never published: a published/production read returning a source map leaks
  # internal doc_id/field-path structure to a public caller for no reason,
  # mirroring AnonPerspective's own anon-pinning and PreviewToken's doc-scoped
  # posture — the same rule this session applied twice already, not a new one.
  # "Refused or ignored": ignored, not erred — the query is well-formed, the
  # FLAG just isn't honoured outside drafts/raw, the same way `AnonPerspective.
  # resolve/2` silently clamps `?perspective=drafts` for an anonymous caller
  # rather than 400ing it.
  # `expanded` (task-0e0cb2167c6fcdea) — the post-`Expand.expand/4` sibling
  # of `base_rendered`, so a caller's `?expand=` gets provenance into the
  # expanded sub-document too. `Envelope.source_map/3` already no-ops
  # whenever `expanded` is identical to `base_rendered` (no `?expand=` was
  # asked for — `Expand.expand/4`'s own `[]`-spec fast path returns its input
  # untouched), so this is never gated on `expand_spec` here — one fewer
  # thing for this function to get wrong relative to the one Expand.expand/4
  # itself already decided.
  defp maybe_source_map(conn, params, doc, base_rendered, expanded) do
    if source_map_requested?(conn, params) do
      Envelope.source_map(doc, base_rendered, expanded)
    end
  end

  # List-result sibling (task-b54d854d43769266) — SAME opt-in flag, SAME
  # drafts/raw-only rule as the doc-get candidate above; only the Envelope
  # function differs (source_map_many/3, one row per result instead of one
  # whole document). `expanded_list` is `source_map/3`'s `expanded` arg's
  # per-row sibling — same task, same reasoning.
  defp maybe_source_map_many(conn, params, docs, base_rendered_list, expanded_list) do
    if source_map_requested?(conn, params) do
      Envelope.source_map_many(docs, base_rendered_list, expanded_list)
    end
  end

  defp source_map_requested?(conn, params) do
    truthy = params["sourceMap"] in ["true", "1", true]
    truthy and AnonPerspective.resolve(conn, params) != :published
  end

  # doc-get USED TO READ `?perspective` AND THROW IT AWAY. show_doc/5 did a bare
  # exact-id `get_document`, so a caller that asked for the draft got the
  # PUBLISHED row at 200 with `_draft: false` and no signal of any kind — while
  # the sibling `GET /v1/data/query/:dataset/:type?perspective=drafts` honoured
  # the same flag, on the same document, in the same instant. Two read paths
  # disagreeing about one document, and the by-id one silently answering a
  # question nobody asked. Both spellings declare the identical
  # `perspective` flag in `GET /v1/capabilities` (doc.get and doc.query), so the
  # divergence was a defect, not a design choice.
  #
  # `:drafts` prefers the draft twin and FALLS BACK to the published row. The
  # fallback is what matches the query endpoint: its drafts perspective returns
  # drafts where they exist and published rows where they do not, so a
  # published-only document must not start 404ing under `?perspective=drafts`.
  #
  # `:raw` means NO perspective filter, so it prefers the row the id names and
  # falls back to the draft twin when the bare id names nothing
  # (task-aa22f3bd921e1c56). Before that fallback existed, `doc get <type>
  # <publishedId> --perspective raw` answered not_found for an unpublished
  # document that `doc patch`, `doc publish`, `doc discardDraft` and `doc
  # delete` all reach by the SAME bare id — `Mutations.get_patch_base/4` and
  # `Content.publish_document/4` each try `drafts.<id>`. So the read-back
  # straight after a create reported the document did not exist, which is the
  # false negative that makes an operator or an agent retry the create and
  # produce duplicates. The accepted id set is now one set across read and
  # write.
  #
  # The order is the opposite of `:drafts` on purpose. Under `:drafts` the twin
  # WINS when both rows exist, because the caller asked for the unpublished
  # edit. Under `:raw` the exact row wins, because the caller named a row; the
  # twin is reached only when the bare id resolves to nothing, and
  # `drafts.<id>` still names it explicitly.
  #
  # `:published` keeps the exact-id lookup with no fallback, and that is the
  # correct answer rather than the same defect: publishing is the act of making
  # a document public, so an unpublished document is genuinely absent from the
  # published perspective.
  #
  # NO NEW EXPOSURE, and this is the part worth checking rather than assuming.
  # `AnonPerspective.resolve/2` pins every anonymous and `public-read` caller to
  # `:published` before this runs, and show/2 already 404s an anon caller that
  # names a `drafts.` id. For an authed caller nothing widens either: doc-get
  # already served `GET /v1/data/doc/:ds/:type/drafts.<id>` to any read token, so
  # honouring the flag reaches the SAME row by a different spelling. Pinned both
  # ways in query_controller_perspective_test.exs, and for `:raw` in
  # doc_get_id_parity_test.exs.
  defp get_document_for_perspective(conn, doc_id, type, dataset, params) do
    case AnonPerspective.resolve(conn, params) do
      :drafts -> first_hit(conn, [DraftId.draft_id(doc_id), doc_id], type, dataset)
      :raw -> first_hit(conn, [doc_id, DraftId.draft_id(doc_id)], type, dataset)
      _ -> Content.get_document(doc_id, type, dataset, scope_opts(conn))
    end
  end

  # Try each spelling in order and answer with the first row that resolves.
  # `DraftId.draft_id/1` is idempotent, so a caller who already spelled
  # `drafts.<id>` asks the same question twice and gets the same answer — no
  # second row is reachable that the exact-id lookup would not have found.
  defp first_hit(conn, spellings, type, dataset) do
    opts = scope_opts(conn)

    Enum.reduce_while(spellings, {:error, :not_found}, fn spelling, acc ->
      case Content.get_document(spelling, type, dataset, opts) do
        {:ok, _doc} = ok -> {:halt, ok}
        _ -> {:cont, acc}
      end
    end)
  end

  # ─── ?resolve=tasks — the API resolve seam (p-resolve-seam) ────────────────
  #
  # Resolve-at-read for task blocks lived only in the LiveView reader
  # (BulldocsLive → Papers.resolve_tasks_in_blocks), so every API consumer —
  # Go pdrender, web portable-doc.tsx, exports — received RAW `query` blocks and
  # could not render live plans. Opt-in `?resolve=tasks` runs the SAME resolver
  # over each rendered doc's `blocks` before responding: query-carrying task
  # blocks become snapshot-carrying ones; author-pinned snapshots and every
  # other block pass through untouched. Off by default — the wire contract is
  # byte-identical unless a caller asks.
  #
  # Scope mirrors the public reader (BulldocsLive.reader_task_scope): the
  # request's own workspace/project scope wins; an unscoped caller falls back
  # to the seeded Default workspace — the exact tenant whose tasks the public
  # /papers reader already exposes on the same paper. Underneath, the fetcher
  # (Tasks.Query.rows_for_query → Scope.scope_to_workspace) stays fail-closed:
  # a nil workspace resolves to zero rows, never to a cross-tenant leak.
  defp maybe_resolve_tasks(rendered, conn, %{"resolve" => "tasks", "dataset" => dataset} = params)
       when is_list(rendered) do
    scope = api_task_scope(conn, params)

    Enum.map(rendered, fn doc ->
      case doc do
        %{"blocks" => blocks} when is_list(blocks) ->
          Map.put(
            doc,
            "blocks",
            Barkpark.Content.Papers.resolve_tasks_in_blocks(blocks, scope, dataset)
          )

        _ ->
          doc
      end
    end)
  end

  defp maybe_resolve_tasks(rendered, _conn, _params), do: rendered

  # Perspective-threaded exactly like the resolved DOCUMENTS around it: the
  # caller's `AnonPerspective.resolve/2` verdict (a plain anonymous or
  # public-read caller is pinned to `:published`) decides whether the embedded
  # task rows may include unpublished ones. Without this an anonymous
  # `?resolve=tasks` read returned draft-only task titles that the very same
  # response's document perspective would have hidden (task-b10e10b944f6f55b).
  defp api_task_scope(conn, params) do
    opts = scope_opts(conn)
    perspective = AnonPerspective.resolve(conn, params)

    ws_id =
      Keyword.get(opts, :workspace_id) ||
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: id} -> id
          _ -> nil
        end

    [
      workspace_id: ws_id,
      project_id: Keyword.get(opts, :project_id),
      published_only: perspective == :published
    ]
  end

  # Query params that RESHAPE the body without moving the `(dataset, type,
  # _id:_rev)` tuple the ETag is folded from. `?fields=` projects (and
  # `project_fields/2` deliberately keeps every `_`-prefixed system key, so
  # `_id`/`_rev` survive the projection untouched); `?expand=` hydrates nested
  # references; `?resolve=tasks` swaps query blocks for snapshots. None of the
  # three reaches `list_etag/3` or `doc_etag/1`. `?count=true` is the fourth of
  # the same shape: `maybe_put_total/7` adds `result.total` to the body from a
  # SECOND query (`Content.count_documents/3`) and touches `rendered` not at
  # all, so an anonymous `?count=true` request and the plain one used to share
  # one validator — and replaying the plain page's ETag against `?count=true`
  # answered 304 with an empty body, the same transcript `?fields=` produced on
  # prod.
  @shaping_params ~w(fields expand resolve count)

  # PRESENCE, not parsed effect — deliberate. `?expand=false` and `?fields=,,`
  # both parse to "no shaping", so keying on the parsed spec would keep the ETag
  # for them. Presence is chosen anyway for two reasons: it costs only a 304 on
  # a request nobody sends, and it cannot DRIFT — re-deriving the parse here
  # would fork `parse_expand/1` and `parse_fields/1`, and the day one of those
  # grows a value this copy does not know, the fork fails OPEN and hands back a
  # validator for a shaped body. A blank/absent param is still treated as
  # unshaped, which is the one case that matters for the anonymous fast path.

  # An ETag is a promise about a REPRESENTATION (RFC 9110 §8.8.1: a strong
  # validator must change whenever the representation changes). Two axes break
  # that promise here, so both suppress the header:
  #
  #   * SHAPING — proven live against prod: `/v1/data/doc/production/task/<id>`
  #     and the same URL with `?fields=title` returned the identical strong ETag
  #     `"b75c68f1…"` over a 10,174-byte and a 630-byte body, and replaying the
  #     first ETag against the `?fields=` URL answered 304. The server told the
  #     caller its full document was a valid answer to a projected request.
  #
  #   * PRINCIPAL — `Envelope.render/3` decides FIELD visibility from the
  #     `CallerContext` (an admin token sets `is_admin: true` and sees `private`
  #     / `readable_by` fields). The ETag folds only ids and revs, so the same
  #     validator spans an admin's body and an anonymous one. The ids/revs DO
  #     distinguish which documents each caller may see; it is which FIELDS of
  #     them get rendered that the validator is blind to.
  #
  # A third axis, SCHEMA, is handled by FOLDING rather than by suppression
  # (task-496f010fa8f4d9dc). `Envelope.render/3` picks the visible field set out
  # of the SCHEMA as well as the caller, and a schema edit moves no document
  # `_rev` — so on the one branch that still emits a validator (anonymous +
  # unshaped) an editor marking a field `private` left the ETag identical and a
  # replayed If-None-Match answered 304 with the pre-redaction body still cached
  # downstream. `cache_validator/2` now folds
  # `Content.schema_hash_for_dataset/2` — the same value the envelope already
  # carries as `schemaHash`, computed once per request and threaded down — on
  # top of the document token, so any schema change moves the HEADER. The
  # envelope BODY's `etag` is UNCHANGED: it is the SDK's `ifMatch` token, not a
  # cache validator (see `cache_validator/2`). Suppression was not the right tool:
  # the anonymous unshaped read is exactly the one this file works to keep
  # cacheable, and the schema axis, unlike shaping and principal, has a cheap
  # exact discriminator already in hand.
  #
  # Direction, per charter D1: this only ever WITHDRAWS a validator. It removes
  # cacheability, never grants it — a request that used to 304 now gets a full
  # 200, which is a cost, never a stale or cross-principal body. Folding an
  # extra input into the ETag has the same direction.
  defp conditional_safe?(conn) do
    unshaped? = Enum.all?(@shaping_params, fn p -> blank?(Map.get(conn.params, p)) end)
    unshaped? and anonymous_principal?(conn)
  end

  defp blank?(nil), do: true
  defp blank?(v) when is_binary(v), do: String.trim(v) == ""
  defp blank?(_), do: false

  # Anonymous means no bound principal at all: no token resolved by
  # OptionalToken/RequireToken, and no richer context installed by
  # RequireUserSession. Mirrors `CallerContext.from_conn/1`'s resolution order
  # so the two can never disagree about who is asking.
  defp anonymous_principal?(conn) do
    is_nil(Map.get(conn.assigns, :api_token)) and
      case Map.get(conn.assigns, :caller_context) do
        nil -> true
        %CallerContext{principal_type: :anonymous} -> true
        _ -> false
      end
  end

  # `Vary: Authorization, Accept` rides EVERY query response, including the ones
  # that keep their ETag. Both are request headers this response is a function
  # of: the body's field set is a function of `Authorization`, and
  # `maybe_vendor_content_type/1` switches the response Content-Type on
  # `conn.assigns[:barkpark_vendor_accept]`, which
  # `BarkparkWeb.Plugs.AcceptBarkparkVendor` derives from the `Accept` REQUEST
  # header. Two callers of one url differing only in `Accept` get different
  # Content-Type under the SAME ETag; without `Vary: Accept` a shared cache may
  # hand one of them the other's representation metadata. Body is unchanged
  # there — this is metadata variance, not a body leak — but the fix costs a
  # token.
  #
  # MERGED, never overwritten. Two `vary` writers are already known: DatasetCors
  # sets `Origin` in-app, and prod responses arrive carrying `accept-encoding`
  # from a hop OUTSIDE this app (nothing in api/lib writes it) — so a bare put
  # here would drop a directive this code cannot see. The reverse case is the
  # one tests cannot catch: if that outside hop SETS rather than APPENDS, it
  # drops ours instead, and only a post-deploy curl can tell. That check is the
  # slice's D2/D13 L1 transcript: assert prod `vary` carries BOTH tokens.
  defp put_vary_authorization(conn) do
    existing =
      conn
      |> get_resp_header("vary")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    merged =
      Enum.reduce(["authorization", "accept"], existing, fn token, acc ->
        if Enum.any?(acc, &(String.downcase(&1) == token)) do
          acc
        else
          acc ++ [token]
        end
      end)

    put_resp_header(conn, "vary", Enum.join(merged, ", "))
  end

  defp respond(conn, inner, schema_hash, sync_tags, etag, validator, t0, source_map) do
    elapsed_ms = div(System.monotonic_time(:microsecond) - t0, 1000)

    conn =
      conn
      |> put_vary_authorization()
      |> maybe_vendor_content_type()

    if conditional_safe?(conn) do
      entity_tag = ~s("#{validator}")
      conn = put_resp_header(conn, "etag", entity_tag)

      # Compare against the ENTITY-TAG we just emitted (quotes included), not
      # the bare validator: the old matcher stripped the quotes off the client's
      # entry, so a bare `abc123` — a token this server never sends — bought a
      # 304. It also read only the first header line.
      if IfNoneMatch.match?(conn, entity_tag) do
        conn |> send_resp(304, "") |> halt()
      else
        respond_json(conn, inner, sync_tags, etag, elapsed_ms, schema_hash, source_map)
      end
    else
      # No header, and therefore no 304 branch: a validator we would refuse to
      # honor must not be advertised either. The envelope's own `etag` field is
      # UNCHANGED — it is the SDK's change-detection token, not a cache
      # validator (the SDK never sends If-None-Match itself — see runFetch in
      # js/packages/nextjs/src/server/core.ts), so consumers keep working.
      respond_json(conn, inner, sync_tags, etag, elapsed_ms, schema_hash, source_map)
    end
  end

  defp respond_json(conn, inner, sync_tags, etag, elapsed_ms, schema_hash, source_map) do
    if Map.get(conn.assigns, :barkpark_filterresponse, true) do
      json(conn, envelope(inner, sync_tags, etag, elapsed_ms, schema_hash, source_map))
    else
      json(conn, inner)
    end
  end

  defp maybe_vendor_content_type(conn) do
    if conn.assigns[:barkpark_vendor_accept] do
      put_resp_content_type(conn, "application/vnd.barkpark+json", "utf-8")
    else
      conn
    end
  end

  # `schema_hash` arrives ALREADY COMPUTED from the action (one
  # `Content.schema_hash_for_dataset/2` read per request) because the same value
  # is now folded into the cache validator. Recomputing it here would be a
  # second identical DB read AND — worse — could disagree with the value the
  # ETag was built from if a schema landed in between.
  defp envelope(result, sync_tags, etag, ms, schema_hash, source_map) do
    %{
      result: result,
      syncTags: sync_tags,
      ms: ms,
      etag: etag,
      schemaHash: schema_hash
    }
    |> maybe_put_source_map(source_map)
  end

  # Key OMITTED (never `sourceMap: null`) when absent — the opt-in param is
  # absent, the perspective is published, or there were no user-content keys
  # to map — so a consumer that never asked for it sees a byte-identical body.
  defp maybe_put_source_map(envelope, nil), do: envelope
  defp maybe_put_source_map(envelope, source_map), do: Map.put(envelope, :sourceMap, source_map)

  # Fold each doc's `_id` AND `_rev` into the ETag IN LIST ORDER (not a sorted
  # set): an in-place edit (same id, new rev) or a reorder must change the ETag,
  # otherwise a conditional GET with If-None-Match returns a spurious 304 over
  # stale data. Genuinely-unchanged lists still hash identically → 304 fast-path.
  defp list_etag(dataset, type, rendered) do
    parts = Enum.map(rendered, fn d -> "#{d["_id"]}:#{d["_rev"] || ""}" end)
    payload = "#{dataset}|#{type}|" <> Enum.join(parts, ",")
    :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower) |> binary_part(0, 32)
  end

  defp doc_etag(%{rev: rev}) when is_binary(rev) and rev != "", do: rev
  defp doc_etag(_), do: "0"

  # THE CACHE VALIDATOR — deliberately NOT the body's `etag` (task-496f010fa8f4d9dc).
  #
  # Two different tokens ride one response and they answer different questions:
  #
  #   * the envelope BODY's `etag` answers "has this DOCUMENT changed?". It is a
  #     documented SDK contract — `js/packages/core/src/doc.ts` returns it as
  #     `DocResult.etag` ("Unquoted ETag ( = document _rev). Pass back as
  #     ifMatch on writes") and `Content.Mutations.if_rev/1` compares `ifMatch`
  #     to the stored rev. Folding anything into it turns every documented
  #     read-then-write into a 412, so it stays EXACTLY what it was.
  #
  #   * the HTTP `ETag` header answers "is the cached REPRESENTATION still
  #     valid?" (RFC 9110 §8.8.1). The representation is a function of the
  #     SCHEMA too: `Envelope.render/3` reads the schema's `private` /
  #     `visibility` / `readable_by` attributes per field, and
  #     `Content.Schema.upsert_schema/3` writes the SchemaDefinition row and
  #     touches NO document — so marking a field private moved no `_rev` and
  #     left the validator identical. An anonymous caller replaying its pre-edit
  #     ETag got a 304 and kept serving the field the schema now hides. So the
  #     header folds the schema hash on top of the document token.
  #
  # Adding an input can only ever WITHDRAW a 304 that used to be granted, never
  # grant a new one.
  defp cache_validator(etag, schema_hash) do
    :crypto.hash(:sha256, "#{etag}|#{schema_hash}")
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end

  # The LIST validator folds one more input: the page envelope's own scalars.
  # `list_etag/3` folds only the `_id:_rev` tuples, so an EMPTY page collapsed
  # to the constant `"<dataset>|<type>|"` — every past-the-end request of a type
  # shared ONE validator, while the body still echoed `limit`/`offset`/`hasMore`
  # back to the caller. `?offset=900&limit=10` and `?offset=500&limit=50` are
  # both empty, return DIFFERENT bodies, and each used to 304 against the
  # other's ETag. The same hole exists with documents present (two requests can
  # return the same slice under different `limit`s), so this folds the shape for
  # every page, not just the empty one.
  #
  # It is taken from `inner` AFTER `maybe_put_next_offset/4` and
  # `maybe_put_total/7`, so it covers exactly the non-document keys the body
  # actually carries — a new echoed scalar is folded the day it is added
  # instead of the day someone remembers this function. Same direction as every
  # other input here: an extra input can only WITHDRAW a 304, never grant one.
  defp cache_validator(etag, schema_hash, page_shape) do
    :crypto.hash(:sha256, "#{etag}|#{schema_hash}|#{page_shape}")
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end

  # Every key of the list envelope EXCEPT `documents` (whose identity `etag`
  # already folds), rendered in a stable key order.
  defp page_shape(inner) do
    inner
    |> Map.delete(:documents)
    |> Enum.sort_by(fn {k, _} -> to_string(k) end)
    |> Enum.map_join(",", fn {k, v} -> "#{k}=#{inspect(v)}" end)
  end

  defp list_sync_tags(dataset, type, rendered) do
    type_tag = "bp:ds:#{dataset}:type:#{type}"
    doc_tags = for d <- rendered, do: "bp:ds:#{dataset}:doc:#{Content.published_id(d["_id"])}"
    [type_tag | doc_tags]
  end

  defp doc_sync_tags(dataset, type, doc_id) do
    [
      "bp:ds:#{dataset}:doc:#{Content.published_id(doc_id)}",
      "bp:ds:#{dataset}:type:#{type}"
    ]
  end

  # Tenancy scope opts come from BarkparkWeb.ScopeHelpers.scope_opts/1, the
  # shared seam over the conn assigns set by ResolveWorkspace / ResolveProject
  # (scoped routes) or AssignDefaultScope (flat back-compat routes). Completes
  # the cross-dataset read-leak fix at the query layer: the route-level
  # membership gate decides WHETHER the caller reaches a workspace; this WHERE
  # workspace_id filter decides WHICH rows come back.

  # Resolve the type's schema (for field-visibility redaction in Envelope.render)
  # under the SAME tenant scope as the document read, with the GLOBAL-schema
  # fallback. The two-step lookup and its load-bearing tenancy guard now live in
  # ONE place — `Content.Schema.get_schema_for_redaction/3` (@canonical
  # capability:schema-resolution-for-redaction) — which every Envelope render
  # site shares. Nil on miss.
  defp fetch_schema(conn, type, dataset) do
    case Content.Schema.get_schema_for_redaction(type, dataset, scope_opts(conn)) do
      {:ok, schema} -> schema
      :error -> nil
    end
  end

  @doc """
  The query API's `?order=` and `?collation=` for `/v1/data/search`
  (task-5ddc3e08684f0d48), read and refused exactly as on the query route:
  an unknown spec or collation is a 422, a field this caller may not read a
  `forbidden_field`. Returns `{:ok, {order, collation}}` or `{:error, reason}`.
  """
  def search_order(conn, params, schema) do
    order = parse_order_param(params["order"])
    collation = parse_collation(params["collation"])

    cond do
      match?({:error, _}, order) ->
        order_error(order)

      match?({:error, _}, collation) ->
        collation_error(collation)

      field = forbidden_query_field(%{}, order, schema, CallerContext.from_conn(conn)) ->
        {:error, {:forbidden_field, field}}

      true ->
        {:ok, {order, collation}}
    end
  end

  @doc """
  The `?filter[...]` map of a search request (task-c7395e0d27e1121b), read and
  refused exactly as `/v1/data/query` reads and refuses it: the same three
  spellings, the same operator door, the same malformed-param and
  hidden-field refusals. `schema` is the searched type's schema (nil when the
  type has none). Returns `{:ok, map}` (`%{}` without a filter) or
  `{:error, reason}` for `ErrorResponse.emit/3`.
  """
  @spec search_filter_map(Plug.Conn.t(), map(), map() | nil) :: {:ok, map()} | {:error, term()}
  def search_filter_map(conn, params, schema) do
    filter_map = params |> Map.get("filter", %{}) |> normalize_filter_map()

    cond do
      param = malformed_filter_param(params) ->
        {:error, {:malformed_filter_param, param}}

      match?({:error, _}, filter_map) ->
        filter_map

      # The search engine reads its own filter shape; `$or` is the query
      # route's form only (task-02d4488c460185c0).
      is_map(filter_map) and Map.has_key?(filter_map, "$or") ->
        {:error,
         {:invalid_filter_clause,
          "filter[$or] is supported on /v1/data/query, not on search; " <>
            "repeat the filter param to AND conditions", %{field: "$or"}}}

      bad = invalid_filter_op(filter_map, reference_ops_allowed?(conn)) ->
        case bad do
          {:clause, message, details} -> {:error, {:invalid_filter_clause, message, details}}
          {field, op} -> {:error, {:invalid_filter_op, field, op}}
        end

      field = forbidden_query_field(filter_map, [], schema, CallerContext.from_conn(conn)) ->
        {:error, {:forbidden_field, field}}

      true ->
        {:ok, filter_map}
    end
  end

  # WS-B MEDIUM-4 guard: the first filter/order field NOT readable by this
  # caller (per the type schema + CallerContext), or nil when every referenced
  # field is allowed. Internal/admin callers and undeclared/promoted fields pass
  # through `Envelope.field_readable?/3` unrestricted.
  defp forbidden_query_field(filter_map, order, schema, caller_context) do
    (filter_fields(filter_map) ++ order_fields(order))
    |> Enum.find(fn field -> not Envelope.field_readable?(schema, field, caller_context) end)
  end

  # Every field a filter reads, the ones inside `$or` branches included, so a
  # group can never filter on a field the caller cannot read.
  defp filter_fields(%{} = filter_map) do
    Enum.flat_map(filter_map, fn
      {"$or", groups} when is_list(groups) -> Enum.flat_map(groups, &filter_fields/1)
      {field, _} -> [field]
    end)
  end

  defp filter_fields(_other), do: []

  defp order_fields(specs) when is_list(specs), do: Enum.flat_map(specs, &order_fields/1)
  defp order_fields({:field, field, _dir}), do: [field]
  defp order_fields(_), do: []

  # The documented public filter operators (api-v1.md §4). An op outside this set
  # has no `apply_field_op/4` clause, so it must be rejected up front — otherwise
  # it hits the catch-all and the filter is silently a no-op (returns every row).
  # ONE OWNER for the PUBLIC operator list (gfr-w1-filter-door-validator-drift).
  # Derived at compile time from `Content.Query.valid_filter_ops/0` rather than
  # re-spelled, so adding a documented op to the builder cannot leave the door
  # silently refusing it — and so this module's "valid operators: …" message
  # cannot drift from the set the builder actually honours.
  #
  # DELIBERATELY NOT a delegation to `Content.Query.validate_filter_map/1`. The
  # builder is FIELD-AWARE and accepts `@doc_id_only_ops` (`starts_with`,
  # `not_starts_with`, and since E9 `referencedBy` / `notReferencedBy`) on
  # `doc_id`/`_id`, which `query.ex` records as
  # "builder-only spellings … no public wire form — QueryController's door
  # rejects them". The door is SUPPOSED to be narrower than the builder here;
  # delegating would put those spellings on the public wire. Pinned by
  # `filter_ops_test.exs`, "the door stays narrower than the builder".
  @valid_filter_ops Content.Query.valid_filter_ops()

  # `in`/`nin` bind a LIST (normalize_filter_op/1 splits their comma form into
  # one). EVERY OTHER op binds a SCALAR: array-bracket syntax
  # (`?filter[price][gt][]=1`, `?filter[title][eq][]=a`) delivers a list, which
  # `parse_number/1` can't read and Postgrex can't bind into a scalar SQL
  # compare. `gt/gte/lt/lte` were guarded; `eq`/`neq`/`contains`/… were NOT, so
  # `?filter[title][eq][]=a` raised an Ecto.Query.CastError and surfaced as a
  # 400 `internal_error` reading "unknown error (Ecto.Query.CastError)" with a
  # "Retry shortly" hint — a permanently malformed request dressed as a
  # transient server fault. The rule is now stated once, from the list side.
  @list_value_ops Content.Query.list_value_ops()

  # Returns nil when every clause is honourable, or the FIRST offence as either
  #   * `{field, op}` — an operator outside @valid_filter_ops, rendered by
  #     `{:invalid_filter_op, …}` ("unknown filter operator …"), or
  #   * `{:clause, message, details}` — a documented operator whose VALUE or
  #     SHAPE this route cannot honour, rendered verbatim by
  #     `{:invalid_filter_clause, …}`.
  #
  # The split exists because one shared message was LYING. A malformed
  # `hasStrong` value was reported as `unknown filter operator "hasStrong"` by
  # a message that then listed hasStrong as valid, and `filter[$or][0][…]`
  # reported `"0"` as the offending operator on field `"$or"` — the caller was
  # told to fix the operator when the operator was fine (or when the whole
  # boolean-group spelling is unsupported). Every value/shape refusal now says
  # what is actually wrong and what to type instead.
  #
  # A bare `filter[field]=value` scalar carries no op (it's `eq` sugar) and is
  # accepted; a bare LIST/MAP value is not (same CastError family).
  # `referencedBy` / `notReferencedBy` on `_id` (task-f343d828861d7a7a): the
  # desk's «Kategorier uten utgivelser» list. Builder-only until now; the wire
  # takes them from a caller that reads with a token and is not grant-narrowed,
  # because the clause reads ANOTHER type's rows (drafts included) and a
  # grant-narrowed or anonymous caller must not learn from rows it cannot read.
  @wire_reference_ops ~w(referencedBy notReferencedBy)
  @id_fields_on_wire ~w(_id doc_id)

  defp reference_ops_allowed?(conn),
    do: authed?(conn) and conn.assigns[:grant_scoped_read] != true

  defp invalid_filter_op(filter_map, reference_ops? \\ false) do
    Enum.find_value(filter_map, fn
      # `$or`/`$and`: not fields, and this route has no boolean-group form. Checked
      # BEFORE the operator scan so the group INDEX is never reported as an operator.
      # `$or` (task-02d4488c460185c0): a list of ordinary filter maps, each
      # ANDed inside itself, the row matching any one. Every branch is checked
      # here exactly as a top-level map is, and a fault names its branch.
      {"$or", groups} ->
        invalid_or_groups(groups, reference_ops?)

      {"$" <> _ = field, _value} ->
        {:clause,
         "boolean filter group #{inspect(field)} is not supported on /v1/data/query; " <>
           "the one group form is $or (filter[$or][0][field][op]=value). Repeat the " <>
           "filter param (filter[]=a=1&filter[]=b=2) to AND conditions.", %{field: field}}

      {field, %{} = ops} ->
        cond do
          op =
              Enum.find(Map.keys(ops), fn op ->
                op not in @valid_filter_ops and
                    not (reference_ops? and field in @id_fields_on_wire and
                             op in @wire_reference_ops)
              end) ->
            {field, op}

          op =
              Enum.find(@wire_reference_ops, fn op ->
                Map.has_key?(ops, op) and not (is_binary(ops[op]) and String.trim(ops[op]) != "")
              end) ->
            {:clause, "filter[#{field}][#{op}] takes a document type name",
             %{field: field, op: op}}

          Map.has_key?(ops, "is") and Map.get(ops, "is") not in ["null", "notnull"] ->
            {:clause,
             "filter[#{field}][is] takes \"null\" or \"notnull\", got " <>
               "#{inspect(Map.get(ops, "is"))}; for equality use filter[#{field}][eq]",
             %{field: field, op: "is"}}

          # `hasStrong` needs its VALUE checked with the same grammar the SQL
          # arm parses (`<tag>:<min_strength>`, split at the LAST colon): a
          # malformed value hits the op's :error arm and would silently no-op
          # — the same fail-open the `is` guard above prevents. One parser,
          # two callers (`Content.Query.parse_has_strong/1`).
          Map.has_key?(ops, "hasStrong") and
              Content.Query.parse_has_strong(Map.get(ops, "hasStrong")) == :error ->
            {:clause,
             "filter[#{field}][hasStrong] takes \"<tag>:<min_strength>\" " <>
               "(e.g. \"epic:50\"), got #{inspect(Map.get(ops, "hasStrong"))}",
             %{field: field, op: "hasStrong"}}

          # The array-length ops take an integer (task-aaf4d51bf8a51aec); the SQL
          # arm reads it with the same parser.
          op =
              Enum.find(Content.Query.count_ops(), fn op ->
                Map.has_key?(ops, op) and Content.Query.parse_count(Map.get(ops, op)) == :error
              end) ->
            {:clause,
             "filter[#{field}][#{op}] takes a whole number (an array length), got " <>
               "#{inspect(Map.get(ops, op))}", %{field: field, op: op}}

          # `nbetween` (task-cecd2cb193365b71) binds EXACTLY two bounds — a
          # door-level check, same reason `hasStrong`/count ops get one: catch
          # the malformed shape here with a specific message, rather than
          # falling through to `Content.Query`'s own generic refusal.
          Map.has_key?(ops, "nbetween") and not match?([_, _], Map.get(ops, "nbetween")) ->
            {:clause,
             "filter[#{field}][nbetween] takes exactly two bounds, a comma list (a,b) or " <>
               "the repeated form filter[#{field}][nbetween][]=a&filter[#{field}][nbetween][]=b, " <>
               "got #{inspect(Map.get(ops, "nbetween"))}", %{field: field, op: "nbetween"}}

          op = Enum.find(Map.keys(ops), &non_scalar_op_value?(ops, &1)) ->
            {:clause,
             "filter[#{field}][#{op}] takes a single value, not a list or object; " <>
               "the list form filter[#{field}][#{op}][]=… is only valid for " <>
               Enum.join(@list_value_ops, "/"), %{field: field, op: op}}

          op = Enum.find(@list_value_ops, &non_list_op_value?(ops, &1)) ->
            {:clause,
             "filter[#{field}][#{op}] takes a comma list (a,b) or the repeated form " <>
               "filter[#{field}][#{op}][]=a&filter[#{field}][#{op}][]=b, got " <>
               "#{inspect(Map.get(ops, op))}", %{field: field, op: op}}

          true ->
            nil
        end

      {field, value} when is_list(value) ->
        {:clause,
         "filter[#{field}] takes a single value; for membership use " <>
           "filter[#{field}][in]=a,b", %{field: field}}

      {_field, _scalar} ->
        nil
    end)
  end

  @max_or_branches Content.Query.max_or_branches()

  defp invalid_or_groups(groups, _reference_ops?)
       when is_list(groups) and length(groups) > @max_or_branches do
    {:clause,
     "filter[$or] has #{length(groups)} branches; the limit is #{@max_or_branches}. " <>
       "Split the query or narrow it with an ANDed filter.",
     %{field: "$or", limit: @max_or_branches}}
  end

  defp invalid_or_groups([_ | _] = groups, reference_ops?) do
    groups
    |> Enum.with_index()
    |> Enum.find_value(fn
      {%{} = branch, i} when map_size(branch) > 0 ->
        if Map.has_key?(branch, "$or"),
          do: {:clause, "filter[$or][#{i}] may not hold another $or", %{field: "$or[#{i}]"}},
          else: or_branch_fault(invalid_filter_op(branch, reference_ops?), i)

      {_other, i} ->
        {:clause, "filter[$or][#{i}] takes a filter map (field => operators), not empty",
         %{field: "$or[#{i}]"}}
    end)
  end

  defp invalid_or_groups(_groups, _reference_ops?) do
    {:clause,
     "filter[$or] takes a list of filter maps: filter[$or][0][field][op]=value&" <>
       "filter[$or][1][field][op]=value", %{field: "$or"}}
  end

  defp or_branch_fault(nil, _i), do: nil

  defp or_branch_fault({:clause, message, details}, i),
    do: {:clause, "in filter[$or][#{i}]: " <> message, Map.put(details, :group, i)}

  defp or_branch_fault({field, op}, i),
    do:
      {:clause,
       "in filter[$or][#{i}]: unknown filter operator #{inspect(op)} on field #{inspect(field)}",
       %{field: field, op: op, group: i}}

  # True when `ops` carries `op` with a value the op cannot bind: a list/map for
  # a scalar op (array-bracket syntax or a nested container).
  defp non_scalar_op_value?(_ops, op) when op in @list_value_ops, do: false

  defp non_scalar_op_value?(ops, op) do
    case Map.fetch(ops, op) do
      {:ok, v} -> is_list(v) or is_map(v)
      :error -> false
    end
  end

  # True when a list-binding op (`in`/`nin`) carries something that isn't a list
  # — a nested object (`?filter[x][in][k]=v`), which `apply_field_op/4`'s
  # is_list-guarded clause would skip straight past into a silent no-op.
  defp non_list_op_value?(ops, op) do
    case Map.fetch(ops, op) do
      {:ok, v} -> not is_list(v)
      :error -> false
    end
  end

  @doc false
  # Thin public wrapper exposing the pure guard for unit tests (no ConnCase/DB).
  def invalid_filter_op_for_test(m), do: invalid_filter_op(m)

  defp preview?(conn), do: is_binary(conn.assigns[:forced_perspective])

  # "May this caller read at all" — a token or a preview JWT, EXCEPT the
  # public-read tier, which is treated exactly like an anonymous caller here.
  #
  # The parity partner of `DocumentsRetriever.restrict_anonymous_to_public_types/3`,
  # moved in the SAME commit: both used to key on "is authenticated"
  # (`not is_nil(:api_token)` / `principal_type in [:api_token, :user]`), and a
  # public-read token satisfies both. Tightening one alone reproduces the leak
  # one layer up, so they move together or not at all.
  #
  # STILL REACHABLE, which is why this is not cosmetic: the flat reads ride
  # `:api_grant_read` and the scoped `/v1/data/*` reads ride `:shared_docs_api`,
  # both of which mount `Plugs.PublicRead` — but the SCOPED PREVIEW block rides
  # bare `:scoped_api` with no PublicRead, so `authed?/1` was the ONLY thing
  # between a public-read token and `GET /w/:ws/p/:proj/v1/preview/query/:ds/:type`
  # on a private type (plus the five preview siblings). Post-clamp those fall to
  # the same 404 an anonymous caller gets — existence-hiding, not a 403, so the
  # refusal never becomes a probe. `index`/`show` keep their `schema_public?`
  # arm, so a public-read token still reads PUBLIC types normally.
  #
  # ONE definition of the tier: `Plugs.PublicRead.public_read_token?/1` is public
  # on purpose (its own comment: "a second copy in the controller is exactly how
  # a clamp and its downstream filter drift apart"). Never re-derive it here.
  # A token (not the public-read tier), OR a login session that
  # `ResolveWorkspace` admitted by MEMBERSHIP (`:member_user`,
  # task-ce99fd602a697010) — a seated member reads as themselves, cookie or
  # bearer, exactly as their own API token would.
  defp authed?(conn) do
    (not is_nil(conn.assigns[:api_token]) and
       not BarkparkWeb.Plugs.PublicRead.public_read_token?(conn)) or
      conn.assigns[:member_user] == true
  end

  # Perspective resolution + the anon/public-read pin live in ONE place —
  # `BarkparkWeb.AnonPerspective` (error-emitters-duplicated: this controller
  # carried private twins of resolve/anon_pinned? that drifted from the shared
  # chokepoint the search controllers use; stw7-backlog-drafts-clamp-gap
  # deleted them). `preview?/1` and `authed?/1` stay: they gate
  # backlinks/related/tag_browse/tag_docs above, a different question
  # ("may this caller read at all") from perspective pinning.

  defp parse_int(nil, d), do: d

  defp parse_int(s, d) when is_binary(s) do
    case Integer.parse(s) do
      {n, _} -> n
      :error -> d
    end
  end

  defp parse_int(n, _) when is_integer(n), do: n

  # Catch-all: a list param (`?limit[]=1` → Plug parses to `["1"]`) or any other
  # non-scalar falls back to the default instead of raising FunctionClauseError → 500.
  defp parse_int(_, default), do: default

  # Adds the total matching count (the paginator total) only when `?count=true` —
  # it's a second DB query (COUNT over the filtered set), so it stays opt-in.
  # The offset that reads the NEXT page, present only when one exists — so a
  # caller never has to re-derive it, and never derives one for a page with no
  # successor. Withheld past the 100_000 offset ceiling, where
  # `Content.Query.list_documents/3` clamps and a further read would re-serve
  # this same page rather than advance.
  defp maybe_put_next_offset(inner, false, _limit, _offset), do: inner

  defp maybe_put_next_offset(inner, true, limit, offset) do
    next = offset + limit

    if next > 100_000, do: inner, else: Map.put(inner, :nextOffset, next)
  end

  # `read_opts` is the list's filter and order, plus `collapse: field` when the
  # list collapses, so the total counts groups.
  defp maybe_put_total(inner, conn, %{"count" => "true"}, type, dataset, perspective, read_opts) do
    total =
      Content.count_documents(
        type,
        dataset,
        [perspective: perspective] ++ read_opts ++ scope_opts(conn)
      )

    Map.put(inner, :total, total)
  end

  defp maybe_put_total(inner, _conn, _params, _type, _dataset, _perspective, _read_opts),
    do: inner

  # ── Collapse (task-3fbfafa3d1035ec2) ──────────────────────────────────────
  #
  # `collapse=familyId` keeps one document per value of a top-level field, the
  # first by the list's order; a document with no value stands alone. The
  # page, `total` and the facets count groups. `result.collapse.counts` maps
  # each listed `_id` to how many matched documents its group holds.
  defp parse_collapse(nil), do: nil

  defp parse_collapse(field) when is_binary(field) do
    field = String.trim(field)
    if facet_field?(field), do: field, else: :error
  end

  defp parse_collapse(_), do: :error

  defp collapse_opts(field) when is_binary(field), do: [collapse: field]
  defp collapse_opts(_), do: []

  defp refuse_collapse(conn, received) do
    ErrorResponse.emit_custom(
      conn,
      400,
      "malformed",
      "collapse takes one top-level field name (collapse=familyId); got " <> inspect(received),
      %{parameter: "collapse", received: inspect(received)}
    )
  end

  defp maybe_put_collapse(inner, conn, type, dataset, perspective, read_opts, docs) do
    case read_opts[:collapse] do
      nil ->
        inner

      field ->
        counts =
          Content.collapse_counts(
            type,
            dataset,
            [perspective: perspective] ++ read_opts ++ scope_opts(conn),
            Enum.map(docs, & &1.id)
          )

        Map.put(inner, :collapse, %{
          field: field,
          counts: Map.new(docs, &{&1.doc_id, Map.get(counts, &1.id, 1)})
        })
    end
  end

  # ── Facets (task-8af256dcd8f17902) ────────────────────────────────────────
  #
  #   * `facet=a,b` (or repeated `facet[]=`) — value counts of up to
  #     #{@max_facet_fields} top-level fields over the filtered set, the same
  #     spelling search takes. `facets.fields.<f>` is `[{label, count}]`.
  #   * `facet_range[price]=100,200,500` (or `facet_range=price:100,200,500`,
  #     repeatable, the CLI's spelling) — numeric buckets for up to
  #     #{@max_range_fields} fields, 1–#{@max_range_edges} ascending edges.
  #     `facets.ranges.<f>` is `[{from, to, count}]`, open ends null.
  #
  # Both count the set `?count=true` totals, in one extra round of SQL.
  @max_facet_fields 10
  @max_range_fields 5
  @max_range_edges 20
  @facet_field_re ~r/^[A-Za-z_][A-Za-z0-9_]*$/
  @facet_edge_re ~r/^-?\d+(\.\d+)?$/

  defp parse_facet_params(params) do
    with {:ok, fields} <- parse_facet_fields(params["facet"]),
         {:ok, ranges} <- parse_facet_ranges(params["facet_range"]) do
      {:ok, %{fields: fields, ranges: ranges}}
    end
  end

  defp parse_facet_fields(nil), do: {:ok, []}

  defp parse_facet_fields(value) do
    fields =
      value
      |> List.wrap()
      |> Enum.flat_map(fn
        v when is_binary(v) -> v |> String.split(",") |> Enum.map(&String.trim/1)
        _ -> [:invalid]
      end)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    if length(fields) <= @max_facet_fields and Enum.all?(fields, &facet_field?/1),
      do: {:ok, fields},
      else:
        {:error, "facet",
         "facet takes up to #{@max_facet_fields} top-level field names, comma separated " <>
           "(facet=format,language)", value}
  end

  defp parse_facet_ranges(nil), do: {:ok, []}

  defp parse_facet_ranges(value) when is_map(value) and map_size(value) <= @max_range_fields do
    value
    |> Enum.sort()
    |> Enum.reduce_while({:ok, []}, fn {field, raw}, {:ok, acc} ->
      case facet_edges(raw) do
        {:ok, edges} when is_binary(field) ->
          if facet_field?(field),
            do: {:cont, {:ok, acc ++ [{field, edges}]}},
            else: {:halt, range_error(value)}

        _ ->
          {:halt, range_error(value)}
      end
    end)
  end

  # The flat spelling the CLI sends: `facet_range=price:100,200` (repeatable).
  defp parse_facet_ranges(value) when is_binary(value) or is_list(value) do
    pairs =
      value
      |> List.wrap()
      |> Enum.map(fn
        v when is_binary(v) -> String.split(v, ":", parts: 2)
        _ -> []
      end)

    if Enum.all?(pairs, &match?([_, _], &1)) and
         length(Enum.uniq_by(pairs, &hd/1)) == length(pairs),
       do: parse_facet_ranges(Map.new(pairs, fn [f, e] -> {String.trim(f), e} end), value),
       else: range_error(value)
  end

  defp parse_facet_ranges(value), do: range_error(value)

  defp parse_facet_ranges(map, original) do
    case parse_facet_ranges(map) do
      {:error, _, _, _} -> range_error(original)
      ok -> ok
    end
  end

  defp range_error(value),
    do:
      {:error, "facet_range",
       "facet_range[field]=e1,e2,… (or facet_range=field:e1,e2,…) takes up to " <>
         "#{@max_range_fields} fields, each with 1–#{@max_range_edges} ascending numbers " <>
         "(facet_range[price]=100,200,500)", value}

  defp facet_edges(raw) when is_binary(raw) do
    parts = raw |> String.split(",") |> Enum.map(&String.trim/1)

    with true <- length(parts) in 1..@max_range_edges,
         true <- Enum.all?(parts, &Regex.match?(@facet_edge_re, &1)),
         decimals = Enum.map(parts, &Decimal.new/1),
         true <-
           decimals
           |> Enum.chunk_every(2, 1, :discard)
           |> Enum.all?(fn [a, b] -> Decimal.lt?(a, b) end) do
      {:ok, Enum.zip(decimals, Enum.map(parts, &edge_number/1))}
    else
      _ -> :error
    end
  end

  defp facet_edges(_raw), do: :error

  defp edge_number(text),
    do: if(String.contains?(text, "."), do: String.to_float(text), else: String.to_integer(text))

  defp facet_field?(field), do: is_binary(field) and Regex.match?(@facet_field_re, field)

  defp refuse_facets(conn, {:error, parameter, message, received}) do
    ErrorResponse.emit_custom(conn, 400, "malformed", message <> "; got " <> inspect(received), %{
      parameter: parameter,
      received: inspect(received)
    })
  end

  defp forbidden_facet_field({:ok, %{fields: fields, ranges: ranges}}, schema, caller_context) do
    Enum.find(
      fields ++ Enum.map(ranges, &elem(&1, 0)),
      &(not Envelope.field_readable?(schema, &1, caller_context))
    )
  end

  defp maybe_put_facets(
         inner,
         _conn,
         _type,
         _dataset,
         _perspective,
         _read_opts,
         {:ok, %{fields: [], ranges: []}}
       ),
       do: inner

  defp maybe_put_facets(inner, conn, type, dataset, perspective, read_opts, {:ok, facets}) do
    counts =
      Content.facet_counts(
        type,
        dataset,
        [
          perspective: perspective,
          facet_fields: facets.fields,
          facet_ranges:
            Enum.map(facets.ranges, fn {f, edges} -> {f, Enum.map(edges, &elem(&1, 0))} end)
        ] ++ read_opts ++ scope_opts(conn)
      )

    fields =
      Map.new(counts.fields, fn {f, buckets} ->
        {f, Enum.map(buckets, fn {label, n} -> %{label: label, count: n} end)}
      end)

    ranges =
      Map.new(facets.ranges, fn {f, edges} ->
        bounds = Enum.map(edges, &elem(&1, 1))
        froms = [nil | bounds]
        tos = bounds ++ [nil]

        {f,
         [froms, tos, counts.ranges[f]]
         |> Enum.zip()
         |> Enum.map(fn {from, to, n} -> %{from: from, to: to, count: n} end)}
      end)

    Map.put(inner, :facets, %{fields: fields, ranges: ranges})
  end

  # Comma-separated specs → multi-field sort (`title:asc,price:desc` sorts by title,
  # then price as a tiebreak). A single spec stays a single parsed value (back-compat).
  # An ABSENT ?order= (nil, or "" after split/trim) keeps defaulting to
  # :updated_at_desc — that is the documented default, not a fallback. An
  # UNRECOGNISED non-empty spec is different: see parse_order/1 below.
  defp parse_order_param(s) when is_binary(s) do
    case String.split(s, ",", trim: true) do
      [] -> :updated_at_desc
      [single] -> parse_order(single)
      multi -> collect_order_specs(multi)
    end
  end

  defp parse_order_param(other), do: parse_order(other)

  # Parses every spec in a multi-field sort; the FIRST unrecognised spec wins
  # and short-circuits the rest, so the caller sees exactly the term it typo'd
  # rather than a rest-ignored partial sort.
  defp collect_order_specs(specs) do
    specs
    |> Enum.reduce_while([], fn spec, acc ->
      case parse_order(spec) do
        {:error, _} = error -> {:halt, error}
        parsed -> {:cont, [parsed | acc]}
      end
    end)
    |> case do
      {:error, _} = error -> error
      parsed -> Enum.reverse(parsed)
    end
  end

  defp parse_order("_updatedAt:asc"), do: :updated_at_asc
  defp parse_order("_updatedAt:desc"), do: :updated_at_desc
  defp parse_order("_createdAt:asc"), do: :created_at_asc
  defp parse_order("_createdAt:desc"), do: :created_at_desc

  # `_id` (task-7432da7989196de0): the natural key for stable offset paging,
  # as in Sanity's `order(_id asc)`. It and its column name `doc_id` sort by
  # the `doc_id` column, never by a content key of that name.
  defp parse_order("_id:" <> dir) when dir in ~w(asc desc),
    do: {:field, "_id", String.to_existing_atom(dir)}

  defp parse_order("doc_id:" <> dir) when dir in ~w(asc desc),
    do: {:field, "_id", String.to_existing_atom(dir)}

  # View counts (task-5feac4e826cff9a5, docs/search/VIEWS.md). `popularity` is
  # the plain-word alias of `_popularity`, the decayed 30-day score.
  defp parse_order(spec) when spec in ~w(popularity:asc popularity:desc) do
    parse_order("_" <> spec)
  end

  defp parse_order("_popularity:" <> dir) when dir in ~w(asc desc),
    do: {:views, :score, String.to_existing_atom(dir)}

  defp parse_order("_views7d:" <> dir) when dir in ~w(asc desc),
    do: {:views, :views_7d, String.to_existing_atom(dir)}

  defp parse_order("_views30d:" <> dir) when dir in ~w(asc desc),
    do: {:views, :views_30d, String.to_existing_atom(dir)}

  # `<field>:asc` / `<field>:desc` — order by any document field, including a
  # dot-path into JSONB content (`price.amount:desc`). apply_order in
  # Content.Query resolves it against the promoted columns / nested JSONB content
  # (it already dot-splits via nested_segments). The dot-path group MUST match
  # the SDK's order validator — without it, `price.amount:desc` failed this regex
  # and used to silently fall back to :updated_at_desc, so nested-field sorts the
  # SDK advertised + sent were ignored.
  #
  # An UNRECOGNISED non-empty spec now fails LOUD instead of defaulting — the
  # `_ -> :updated_at_desc` arm this replaces is exactly the silent fallback
  # that swallowed `price.amount:desc` above before the regex grew the dot-path
  # group, and it would swallow the next typo the same way (Gyldendal S2
  # silent-failures class). `order_error/1` turns this into a 422 naming the
  # bad spec and the accepted grammar.
  defp parse_order(spec) when is_binary(spec) do
    case Regex.run(~r/^([a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_]+)*):(asc|desc)$/, spec) do
      [_, field, "asc"] -> {:field, field, :asc}
      [_, field, "desc"] -> {:field, field, :desc}
      _ -> {:error, {:invalid_order, spec}}
    end
  end

  defp parse_order(_), do: :updated_at_desc

  # Turns {:error, {:invalid_order, spec}} into the EXISTING Ecto.Changeset
  # validation-error envelope (FallbackController already renders any
  # %Ecto.Changeset{} as 422 `validation_failed`, details keyed by field) —
  # reusing that shape instead of inventing a new error code. The one message
  # carries both the rejected spec and the accepted grammar.
  #
  # The envelope names the QUERY PARAMETER, not a document (task-7f0e58f885c3e363):
  # the changeset route rendered "document failed validation" with a hint to
  # match the schema, for a GET that sent neither a document nor a schema.
  defp order_error({:error, {:invalid_order, spec}}) do
    {:error,
     {:validation_failed, "query parameter order",
      %{
        "order" => [
          "unrecognised order spec #{inspect(spec)}; expected <field>[.<path>]:asc|desc " <>
            "(dot-paths into JSONB content allowed), _id, _updatedAt or _createdAt with :asc|desc, " <>
            "or a view count: popularity, _popularity, _views7d or _views30d with :asc|desc"
        ]
      }, "Fix the order parameter to one of the accepted forms listed above, then resend."}}
  end

  # `?collation=` (task-4973be61eff3bbe5): absent or blank keeps the database
  # collation; any other value must be one Content.Query compiles a clause for.
  defp parse_collation(nil), do: nil
  defp parse_collation(""), do: nil

  defp parse_collation(value) do
    if value in Content.Query.order_collations(),
      do: value,
      else: {:error, {:invalid_collation, value}}
  end

  defp collation_error({:error, {:invalid_collation, value}}) do
    {:error,
     {:validation_failed, "query parameter collation",
      %{
        "collation" => [
          "unrecognised collation #{inspect(value)}; expected one of " <>
            Enum.join(Content.Query.order_collations(), ", ")
        ]
      }, "Omit collation for the database order, or send one of the accepted values."}}
  end

  defp parse_expand(nil), do: []
  defp parse_expand(""), do: []
  defp parse_expand("false"), do: []
  defp parse_expand("true"), do: :all

  defp parse_expand(fields) when is_binary(fields) do
    fields
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  # Catch-all: a list param (`?expand[]=author` → Plug parses to `["author"]`) or
  # a map param (`?expand[k]=v` → `%{"k" => "v"}`). It used to fall back to no
  # expansion (a silent 200); since owner ruling #53 it is refused with a 400 by
  # `expand_refusal/6`. Never a FunctionClauseError → 500.
  defp parse_expand(_), do: :malformed

  # nil when `?expand` is absent, `true`/`false`, or names only reference fields
  # this caller can read on `type`; otherwise the 400 conn. The expandable set
  # comes from `Expand.expandable_fields/3` (the lookup the expansion itself
  # uses) narrowed to fields this caller may read, so the refusal never names a
  # private field to a caller who cannot see it.
  defp expand_refusal(_conn, _raw, spec, _type, _dataset, _schema) when spec in [:all, []],
    do: nil

  defp expand_refusal(conn, raw, spec, type, dataset, schema) do
    caller_context = CallerContext.from_conn(conn)

    expandable =
      type
      |> Expand.expandable_fields(dataset, scope_opts(conn))
      |> Enum.filter(&Envelope.field_readable?(schema, &1, caller_context))

    case spec do
      :malformed ->
        StrictReadParams.refuse_expand(conn, raw, nil, expandable)

      fields when is_list(fields) ->
        # A nested path (`product.contributors`, task-053249d91d178353) is
        # judged by its first segment here, like a plain field, then walked.
        heads = Enum.map(fields, &(&1 |> String.split(".") |> hd()))

        case Enum.uniq(heads) -- expandable do
          [] -> nested_expand_refusal(conn, raw, fields, type, dataset)
          unknown -> StrictReadParams.refuse_expand(conn, raw, unknown, expandable)
        end
    end
  end

  defp nested_expand_refusal(conn, raw, fields, type, dataset) do
    max = Expand.max_depth()

    cond do
      deep = Enum.find(fields, &(length(String.split(&1, ".")) > max)) ->
        ErrorResponse.emit_custom(
          conn,
          400,
          "malformed",
          "?expand= path #{inspect(deep)} has more than #{max} segments; expand at most " <>
            "#{max} references deep",
          %{parameter: "expand", received: raw, path: deep, max_depth: max}
        )

      bad =
          Enum.find_value(fields, fn path ->
            String.contains?(path, ".") &&
                case Expand.unknown_segment(type, path, dataset, scope_opts(conn)) do
                  nil -> nil
                  segment -> {path, segment}
                end
          end) ->
        {path, segment} = bad

        ErrorResponse.emit_custom(
          conn,
          400,
          "malformed",
          "?expand= path #{inspect(path)}: #{inspect(segment)} is not a reference field " <>
            "on the type the path reaches there",
          %{parameter: "expand", received: raw, path: path, unknown: segment}
        )

      true ->
        nil
    end
  end

  # `Expand.expand/4` throws past its cap on documents resolved below the
  # first hop of a nested path; the 400 names the cap.
  defp expand_too_large(conn, count, cap) do
    ErrorResponse.emit_custom(
      conn,
      400,
      "malformed",
      "?expand= would resolve #{count} documents below the first hop, over the cap of " <>
        "#{cap}; ask for fewer rows (limit) or a shorter path",
      %{parameter: "expand", resolved: count, max_nested_documents: cap}
    )
  end

  # `?fields=title,slug` — projection. Returns the requested content field names, or
  # nil (no projection → whole document) when the param is absent/blank.
  defp parse_fields(s) when is_binary(s) do
    case s |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) do
      [] -> nil
      fields -> fields
    end
  end

  defp parse_fields(_), do: nil

  # The top-level content keys `project_fields/2` keeps, read in SQL alone
  # (`Content.Query`'s `:content_keys`), or nil to read all of `content`.
  # Render and its redaction work key by key, so the kept keys come out as
  # they would from the whole document; `title` is read because render falls
  # back to it. A paper promotes its blocks from other keys, and an expansion
  # or a source map reads the documents as loaded, so those read everything.
  defp content_keys(params, [], type, conn) when type != "paper" do
    with fields when is_list(fields) <- parse_fields(params["fields"]),
         false <- source_map_requested?(conn, params) do
      Enum.uniq(["title" | Enum.map(fields, &(&1 |> String.split(".") |> hd()))])
    else
      _ -> nil
    end
  end

  defp content_keys(_params, _expand_spec, _type, _conn), do: nil

  # Keep each rendered doc's system keys (`_id`, `_type`, `_rev`, …) plus the
  # selected content fields; drop the rest. nil/empty → no projection (pass through).
  defp project_fields(rendered, nil), do: rendered

  defp project_fields(rendered, fields) do
    # Match on the TOP-LEVEL segment of each selected field, so a dotted path
    # (`meta.seo`) keeps its parent object (`meta`) rather than silently dropping it.
    # Projection is top-level — a dotted select yields the whole parent, not a sub-slice.
    keep = fields |> Enum.map(&(&1 |> String.split(".") |> hd())) |> MapSet.new()

    Enum.map(rendered, fn doc ->
      Map.filter(doc, fn {k, _v} -> String.starts_with?(k, "_") or MapSet.member?(keep, k) end)
    end)
  end

  # `?id_prefix=` -> an `_id startsWith` clause on the SAME filter map, or an
  # `{:error, _}` sentinel that the `match?({:error, _}, filter_map)` guard in
  # `query_index!/4` already turns into a 400 `invalid_filter`. The rule itself
  # lives in `Content.Query.merge_id_prefix/2` — ONE derivation shared with
  # `LegacyController.index/2`, because the two list doors are the duplicated
  # emitter this fix exists for. An already-failed filter map short-circuits:
  # the first refusal is the one the caller gets.
  defp with_id_prefix({:error, _} = err, _id_prefix), do: err

  defp with_id_prefix(filter_map, id_prefix) when is_map(filter_map) do
    case Content.Query.merge_id_prefix(filter_map, id_prefix) do
      {:ok, merged} -> merged
      {:error, _} = err -> err
    end
  end

  # The first malformed filter param, spelled as the caller sent it, or nil. A
  # PREDICATE, not a list of known typos: any top-level key that starts `filter`
  # and then a bracket is a bracket form Plug could not nest, and any field key
  # in a nested `filter` map that is blank or still carries a bracket is not a
  # field name. `filters`/`fil` are other params and stay ignored.
  defp malformed_filter_param(params) when is_map(params) do
    stray =
      params
      |> Map.keys()
      |> Enum.filter(&(is_binary(&1) and String.match?(&1, ~r/^filter[\[\]]/)))
      |> Enum.sort()
      |> List.first()

    stray || malformed_filter_field(Map.get(params, "filter"))
  end

  defp malformed_filter_field(%{} = filter) do
    filter
    |> Map.keys()
    |> Enum.filter(&(is_binary(&1) and (String.trim(&1) == "" or String.match?(&1, ~r/[\[\]]/))))
    |> Enum.sort()
    |> Enum.map(&"filter[#{&1}]")
    |> List.first()
  end

  defp malformed_filter_field(_), do: nil

  defp normalize_filter_map(map) when is_map(map) do
    Enum.into(map, %{}, fn
      {"$or", groups} -> {"$or", normalize_or_groups(groups)}
      {field, %{} = ops} -> {field, Enum.into(ops, %{}, &normalize_filter_op/1)}
      {field, value} -> {field, value}
    end)
  end

  # Accept a flat scalar string as a filter — the form both the CLI (`--filter
  # 'status=draft'`) and the TUI use without Plug's nested bracket syntax. Two
  # families, tried in order:
  #   1. operator forms — `=`/`==`/`!=`/`>`/`>=`/`<`/`<=` plus the CSS-selector
  #      shorthands `^=`/`$=`/`*=` (starts/ends/contains).
  #   2. keyword forms — `is null` / `is not null`, `hasStrong <tag>:<min>`,
  #      and `in` / `not in`.
  # Operators are tried FIRST so a value that itself contains ` is `/` in ` after
  # an operator is preserved (`notes=a in b` → eq value `a in b`, NOT an `in`
  # filter). Keyword forms only apply to an operator-less string.
  #
  # A non-empty string NEITHER family parses is an {:error, {:invalid_flat_filter,
  # raw}} sentinel, never %{} — the empty-map fall-through was a SILENT
  # passthrough (D75): the string was discarded as noise, the fail-closed
  # invalid_filter_op guard had nothing to inspect, and the caller got the
  # UNFILTERED set with exit 0. index/2 turns the sentinel into a 400 naming
  # the accepted grammar. Whitespace-only stays a no-filter no-op, like absent.
  defp normalize_filter_map(s) when is_binary(s) do
    case String.trim(s) do
      "" ->
        %{}

      trimmed ->
        parse_scalar_op(trimmed) || parse_scalar_keyword(trimmed) ||
          {:error, {:invalid_flat_filter, trimmed}}
    end
  end

  # A REPEATED filter param (`?filter[]=status=published&filter[]=title=Alpha`,
  # what a repeated `bp doc query --filter` now emits) arrives from Plug as a
  # LIST. It used to hit the `%{}` catch-all below and mean NO FILTER AT ALL —
  # the one HTTP shape that still answered 200 with the UNFILTERED set, and
  # structurally invisible to the invalid_filter_op guard because that guard
  # inspects an empty map and finds nothing wrong with it (Gyldendal #16).
  #
  # Every element runs through the SAME parsers a lone filter param uses, and
  # the results are AND-composed into one `field => ops` map — `apply_filter_map/2`
  # already reduces map keys with AND, so composition needs no query-builder
  # change. A single element that fails to parse fails the WHOLE request: half
  # a filter is the silent over-return this clause exists to end.
  #
  # CONFLICT RULE (explicit, not last-wins): clauses on the SAME field merge
  # when their operators differ (`price>10` + `price<20` → one field, two ops,
  # ANDed). The same field with the SAME operator twice is REFUSED — under AND
  # `title=a AND title=b` can never hold, so silently keeping either one would
  # answer a question the caller did not ask. The refusal names `in` as the
  # membership form they probably wanted. A bare scalar (eq sugar) is promoted
  # to `%{"eq" => value}` only when it has to merge, so the common single-clause
  # shape is byte-identical to before.
  defp normalize_filter_map(list) when is_list(list) do
    Enum.reduce_while(list, %{}, fn element, acc ->
      with %{} = one <- normalize_filter_map(element),
           %{} = merged <- merge_filter_clauses(acc, one) do
        {:cont, merged}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  # Sealed catch-all. It used to be `%{}` — an unrecognised filter param shape
  # silently meant "no filter", so a request that asked to narrow got every row
  # at 200 OK. Anything the clauses above don't recognise is now a 400 that
  # names the three accepted spellings.
  defp normalize_filter_map(other) do
    {:error,
     {:invalid_filter_clause,
      "unsupported filter param shape #{inspect(other)}; use filter=field<op>value, " <>
        "filter[field][op]=value, or a repeated filter[]=field<op>value (ANDed)",
      %{filter: inspect(other)}}}
  end

  # `filter[$or][0][x][eq]=1&filter[$or][1][y][is]=null` (task-02d4488c460185c0)
  # reaches here as `%{"0" => …, "1" => …}`: an index map, read as a list in
  # index order. A JSON list passes through. Each branch is an ordinary filter
  # map. Anything else is left for `invalid_filter_op/2` to name.
  defp normalize_or_groups(%{} = indexed) do
    if indexed != %{} and Enum.all?(Map.keys(indexed), &match?({_, ""}, Integer.parse(&1))),
      do:
        indexed
        |> Enum.sort_by(fn {i, _} -> String.to_integer(i) end)
        |> Enum.map(fn {_, branch} -> normalize_or_branch(branch) end),
      else: indexed
  end

  defp normalize_or_groups(list) when is_list(list), do: Enum.map(list, &normalize_or_branch/1)
  defp normalize_or_groups(other), do: other

  defp normalize_or_branch(%{} = branch), do: normalize_filter_map(Map.delete(branch, "$or"))
  defp normalize_or_branch(other), do: other

  # Merge one element's clauses into the accumulated filter map. See the
  # CONFLICT RULE above: differing ops on a field compose, a repeated op is a 400.
  defp merge_filter_clauses(acc, one) do
    Enum.reduce_while(one, acc, fn {field, clause}, acc ->
      case Map.fetch(acc, field) do
        :error ->
          {:cont, Map.put(acc, field, clause)}

        {:ok, existing} ->
          existing_ops = as_filter_ops(existing)
          new_ops = as_filter_ops(clause)

          case Enum.find(Map.keys(new_ops), &Map.has_key?(existing_ops, &1)) do
            nil ->
              {:cont, Map.put(acc, field, Map.merge(existing_ops, new_ops))}

            op ->
              {:halt,
               {:error,
                {:invalid_filter_clause,
                 "repeated filters are ANDed, so #{inspect(field)} cannot carry two " <>
                   "#{inspect(op)} clauses — no row satisfies both; use " <>
                   "filter=#{field} in a,b for membership", %{field: field, op: op}}}}
          end
      end
    end)
  end

  # A bare scalar filter is `eq` sugar (apply_filter_map/2 applies it as eq);
  # spell it out so two clauses on one field can be merged as ops.
  defp as_filter_ops(%{} = ops), do: ops
  defp as_filter_ops(scalar), do: %{"eq" => scalar}

  @doc false
  # Thin public wrapper exposing the pure flat-grammar parser for unit tests
  # (no ConnCase/DB) — same pattern as invalid_filter_op_for_test/1.
  def normalize_filter_map_for_test(s), do: normalize_filter_map(s)

  # Split on the LEFTMOST operator (2-char ops `^=`/`$=`/`*=`/`>=`/`<=`/`!=`/`==`
  # take precedence at a given index). The non-greedy field capture keeps the split
  # at the first operator, so a value that itself contains an operator char is
  # preserved (`notes=a>b` → field `notes`, eq, value `a>b`). `=`/`==` mean equality;
  # `^=`/`$=`/`*=` are prefix/suffix/substring; the rest map to the corresponding
  # nested op (`status!=archived` → `%{"status" => %{"neq" => "archived"}}`). Value
  # whitespace-trimmed, one pair of quotes stripped. Returns nil when no operator.
  defp parse_scalar_op(trimmed) do
    case Regex.run(~r/^(.+?)\s*(\^=|\$=|\*=|>=|<=|!=|==|>|<|=)\s*(.*)$/, trimmed) do
      [_, field, sym, value] ->
        v = unquote_filter_value(value)

        case scalar_op(sym) do
          "eq" -> %{String.trim(field) => v}
          op -> %{String.trim(field) => %{op => v}}
        end

      _ ->
        nil
    end
  end

  # Keyword forms (only reached for operator-less strings): `<field> is null` /
  # `is not null` (the scalar form of the SDK's eq/neq null), then
  # `hasStrong`, then `in` / `not in`.
  defp parse_scalar_keyword(trimmed) do
    case Regex.run(~r/^(.+?)\s+is\s+(not\s+)?null$/i, trimmed) do
      [_, field | rest] ->
        not? = String.trim(List.first(rest) || "") != ""
        %{String.trim(field) => %{"is" => if(not?, do: "notnull", else: "null")}}

      nil ->
        parse_scalar_has_strong(trimmed)
    end
  end

  # `<field> hasStrong <tag>:<min>` — the flat form of the weighted-tag
  # strength-floor op (D75: it had no flat spelling, only the nested
  # filter[field][hasStrong]=tag:min wire form). Keyword matched
  # case-insensitively, emitted as the canonical "hasStrong" nested op so ONE
  # value parser and ONE SQL arm serve both wire forms: the value is checked
  # up front by invalid_filter_op/1 via Content.Query.parse_has_strong/1, so a
  # malformed `<tag>:<min>` is a 400 here too, never a silent no-op. Tried
  # BEFORE `in`/`not in` so a hasStrong value containing ` in ` reads as a
  # (rejected) hasStrong value rather than a bogus membership filter.
  defp parse_scalar_has_strong(trimmed) do
    case Regex.run(~r/^(.+?)\s+hasStrong\s+(.+)$/i, trimmed) do
      [_, field, value] ->
        %{String.trim(field) => %{"hasStrong" => unquote_filter_value(value)}}

      nil ->
        parse_scalar_in(trimmed)
    end
  end

  # `<field> in a,b,c` / `<field> not in a,b,c` — membership against a comma list
  # (the scalar form of the SDK's `.in` / `.nin`). `not in` is matched first so the
  # leading `not` isn't folded into the field capture.
  defp parse_scalar_in(trimmed) do
    case Regex.run(~r/^(.+?)\s+not\s+in\s+(.+)$/i, trimmed) do
      [_, field, csv] ->
        %{String.trim(field) => %{"nin" => split_csv(csv)}}

      nil ->
        case Regex.run(~r/^(.+?)\s+in\s+(.+)$/i, trimmed) do
          [_, field, csv] -> %{String.trim(field) => %{"in" => split_csv(csv)}}
          nil -> nil
        end
    end
  end

  defp split_csv(s), do: s |> String.split(",", trim: true) |> Enum.map(&String.trim/1)

  defp scalar_op(">="), do: "gte"
  defp scalar_op("<="), do: "lte"
  defp scalar_op("!="), do: "neq"
  defp scalar_op(">"), do: "gt"
  defp scalar_op("<"), do: "lt"
  defp scalar_op("^="), do: "startsWith"
  defp scalar_op("$="), do: "endsWith"
  defp scalar_op("*="), do: "contains"
  defp scalar_op(_), do: "eq"

  # Trim whitespace, then strip exactly ONE pair of surrounding double-quotes
  # when both ends carry one (`"published"` → `published`). Inner quotes are
  # kept (`say "hi"` unchanged); a lone quote char is not stripped.
  defp unquote_filter_value(v) do
    trimmed = String.trim(v)

    with <<?", rest::binary>> when byte_size(rest) >= 1 <- trimmed,
         true <- String.ends_with?(rest, "\"") do
      binary_part(rest, 0, byte_size(rest) - 1)
    else
      _ -> trimmed
    end
  end

  defp normalize_filter_op({op, csv}) when op in ["in", "nin", "nbetween"] and is_binary(csv) do
    {op, csv |> String.split(",", trim: true) |> Enum.map(&String.trim/1)}
  end

  defp normalize_filter_op(pair), do: pair
end
