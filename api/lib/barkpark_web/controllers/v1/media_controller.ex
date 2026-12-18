defmodule BarkparkWeb.V1.MediaController do
  @moduledoc """
  Versioned media API at `/v1/media/:dataset`.

  Returns unified assets (blob + `mediaAsset` metadata). Binary bytes are
  still served from `/media/files/*path`.
  """

  use BarkparkWeb, :controller

  alias Barkpark.Content.Errors
  alias Barkpark.Media
  alias Barkpark.Media.Storage.{Access, Actor, Checkout, MediaFile, Relations}
  alias Barkpark.Media.Delivery.{AssetResponse, Events}
  alias Barkpark.Media.{Usage, WhereUsed}
  alias Barkpark.Search.{MediaIntelligence, SurfaceConfigs, Synonyms}
  alias Barkpark.Media.Delivery.SearchParams, as: MediaSearchParams
  alias BarkparkWeb.AnonPerspective
  alias BarkparkWeb.MediaVisibilityCopy
  alias BarkparkWeb.Plugs.RequireWritePermission
  alias BarkparkWeb.{SearchIntel, SearchRulesImport}

  import BarkparkWeb.ParamCoercion, only: [bin: 1]
  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  action_fallback BarkparkWeb.FallbackController

  @default_limit 50
  @max_limit 500

  def search(conn, %{"dataset" => dataset} = params) do
    t0 = System.monotonic_time(:microsecond)
    opts = MediaSearchParams.parse(params) ++ scope_opts(conn) ++ visibility_clamp_opts(conn)
    {files, total, facets, meta} = Media.search_files(dataset, opts)
    # Batched: one asset-doc pass and one schema per tenant, so the cost of a
    # page does not grow with its size (task-55a32a11405d5e9b).
    docs = Media.resolve_asset_docs(files, dataset, scope_opts(conn))

    render_opts =
      render_opts(conn, params) ++
        [
          asset_doc_resolved: true,
          asset_schemas: AssetResponse.asset_schemas(Map.values(docs), dataset)
        ]

    hits =
      Enum.map(files, fn file ->
        AssetResponse.render(file, Map.get(docs, file.id), render_opts)
      end)

    ms = div(System.monotonic_time(:microsecond) - t0, 1000)

    record_opts = [
      actor_key: SearchIntel.actor_key(conn),
      audience: SearchIntel.audience(conn),
      parent_event_id: SearchIntel.parent_event_id(conn),
      session_key: SearchIntel.session_key(conn),
      source: SearchIntel.source(conn, "explorer"),
      record: SearchIntel.should_record?(conn),
      tags: SearchIntel.tags(conn),
      metadata: search_metadata(meta),
      # Stamp the resolved tenant at ingest so the crystallizer rolls this event
      # up on its OWN row instead of merging tenants that share a scope.
      workspace_id: workspace_id(conn)
    ]

    record_result =
      MediaIntelligence.record(dataset, params, total, ms, record_opts)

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

    # A next page exists only when the current page is FULL *and* the rows the
    # client has now seen (`offset + length(files)`) are still short of the full
    # distinct match count (`total`). The old check was `length(files) >= limit`
    # alone, which false-positived on an exact page boundary — a final page that
    # happens to be exactly `limit` rows reported hasMore:true with a cursor onto
    # an empty page. The `offset + length(files) < total` term closes that: on an
    # exact-`limit` last page the running total equals `total`, so hasMore:false.
    # The `>= limit` term is retained so cursor-following (offset stays 0 while
    # `total` still counts earlier pages) doesn't over-report on a partial final
    # page. Emit the cursor only when a next page genuinely exists, so an
    # exhausted result set never leaves a dangling cursor.
    limit = opts[:limit] || @default_limit
    offset = opts[:offset] || 0
    has_more = length(files) >= limit and offset + length(files) < total
    next_cursor = if has_more, do: Barkpark.Media.Delivery.Search.next_cursor(files), else: nil

    json(conn, %{
      result: %{
        hits: hits,
        total: total,
        limit: opts[:limit],
        offset: opts[:offset],
        facets: facets,
        nextCursor: next_cursor,
        hasMore: has_more
      },
      parsedQuery: meta[:parsed],
      highlights: meta[:highlights] || %{},
      recovery: meta[:recovery],
      searchEventId: search_event_id,
      syncTags: ["bp:ds:#{dataset}:media"],
      ms: ms
    })
  end

  def search_insights(conn, %{"dataset" => dataset} = params) do
    period = params["period"] || "week"

    # Read the caller's resolved `current_workspace`, matching the workspace the
    # record path stamps at ingest — so insights and events roll up on the SAME
    # tenant row. On the flat `[:api, :require_admin]` route AssignDefaultScope
    # resolves the seeded Default workspace; true per-tenant isolation comes via
    # the scoped `/w/:ws/p/:project` mirror or a workspace-bound token upstream.
    opts = [period: period, workspace_id: workspace_id(conn)]

    opts =
      case SearchIntel.parse_period_start(params["periodStart"]) do
        %Date{} = date -> Keyword.put(opts, :period_start, date)
        _ -> opts
      end

    result = MediaIntelligence.insights(dataset, opts)

    json(conn, %{result: result, syncTags: ["bp:ds:#{dataset}:media:search:insights"]})
  end

  def search_synonyms(conn, %{"dataset" => dataset}) do
    json(conn, %{
      result: Synonyms.list("media", dataset, workspace_id(conn)),
      syncTags: ["bp:ds:#{dataset}:media:search:synonyms"]
    })
  end

  def create_search_synonym(conn, %{"dataset" => dataset} = params) do
    # D58/D71 fail-closed — mirrors update_search_settings. `workspace_id(conn)`
    # reads `:current_workspace`, which `AssignDefaultScope` has ALREADY masked
    # from nil to Default, so a genuinely nil-workspace admin token would silently
    # write the Default/global media synonym row (an operator footgun). Read the
    # RAW pre-mask token workspace_id and refuse when nil, BEFORE any insert. A
    # workspace-bound admin token is unaffected — it writes its own row.
    case token_workspace_id(conn) do
      nil ->
        nil_workspace_write_error(conn)

      _ws_id ->
        case Synonyms.create("media", dataset, params, workspace_id(conn)) do
          {:ok, row} ->
            json(conn, %{result: row, syncTags: ["bp:ds:#{dataset}:media:search:synonyms"]})

          {:error, %Ecto.Changeset{} = changeset} ->
            validation_error(conn, changeset)
        end
    end
  end

  # Bulk synonyms + decompound rules from a CSV or JSON file (#23006).
  def import_search_synonyms(conn, %{"dataset" => dataset} = params) do
    case token_workspace_id(conn) do
      nil -> nil_workspace_write_error(conn)
      _ws_id -> SearchRulesImport.respond(conn, "media", dataset, params, workspace_id(conn))
    end
  end

  def promote_search_synonym(conn, %{"dataset" => dataset} = params) do
    case token_workspace_id(conn) do
      nil ->
        nil_workspace_write_error(conn)

      _ws_id ->
        case Synonyms.promote("media", dataset, params, workspace_id(conn)) do
          {:ok, row} ->
            json(conn, %{result: row, syncTags: ["bp:ds:#{dataset}:media:search:synonyms"]})

          {:error, reason} when reason in [:invalid, :missing_fields] ->
            error_json(conn, {:error, promote_fields_changeset()}, "from and to are required")

          {:error, %Ecto.Changeset{} = changeset} ->
            validation_error(conn, changeset)
        end
    end
  end

  def preview_search_synonym(conn, %{"dataset" => dataset} = params) do
    q = bin(params["q"]) || bin(params["from"])
    result = Synonyms.preview("media", dataset, q, params, workspace_id(conn))
    json(conn, %{result: result})
  end

  def search_settings(conn, %{"dataset" => dataset}) do
    json(conn, %{
      result: SurfaceConfigs.get("media", dataset, workspace_id(conn)),
      syncTags: ["bp:ds:#{dataset}:media:search:settings"]
    })
  end

  def update_search_settings(conn, %{"dataset" => dataset} = params) do
    # D58/D71 fail-closed — mirrors the documents surface. `workspace_id(conn)`
    # reads `:current_workspace`, which `AssignDefaultScope` has ALREADY masked
    # from nil to Default, so a genuinely nil-workspace admin token would
    # silently write the Default/global media config. Read the RAW pre-mask token
    # workspace_id (assigned by `RequireToken`) and refuse when nil, BEFORE the
    # upsert. A workspace-bound admin token still writes its own row.
    case token_workspace_id(conn) do
      nil ->
        nil_workspace_write_error(conn)

      _ws_id ->
        case SurfaceConfigs.upsert("media", dataset, params, workspace_id(conn)) do
          {:ok, row} ->
            json(conn, %{result: row, syncTags: ["bp:ds:#{dataset}:media:search:settings"]})

          {:error, %Ecto.Changeset{} = changeset} ->
            validation_error(conn, changeset)
        end
    end
  end

  def delete_search_synonym(conn, %{"dataset" => dataset, "id" => id}) do
    case token_workspace_id(conn) do
      nil ->
        nil_workspace_write_error(conn)

      # CATCH-ALL-TO-SUCCESS — DECLARED-HONEST (task-ef7f93eebba52fd3).
      #
      # SPELLING, DELIBERATE: this comment writes the receipt as `ok:true`, with no
      # space. The census counts that literal substring corpus-wide and its
      # D448-DRIFT baseline exits 1 on a new one — prose ABOUT a receipt must not
      # be counted AS a receipt. Re-spacing it here reds the census.
      # `scripts/pds-elixir-receipt-census.exs` fires its CATCH-ALL-TO-SUCCESS
      # arm on THIS clause: the head is a discarding variable (`_ws_id`) and the
      # body renders an `ok:true` literal. The shape is real; the accusation the
      # shape carries is not, and this comment is the basis a reader gets instead
      # of an argument.
      #
      # THE HEAD IS NOT A FAILURE SINK. It is the non-nil half of an explicit
      # two-way split on `token_workspace_id/1`, whose `nil ->` half one line up
      # REFUSES the write (422, `nil_workspace_write_error/1`). Nothing falls
      # here that was not already named there.
      #
      # NO FAILURE REACHES THIS RECEIPT. `Synonyms.delete/4` is @spec'd
      # `:ok | {:error, :not_found}` and returns nothing else: a non-UUID id, an
      # absent row, a surface/scope mismatch, a sibling workspace's row, and a
      # lost `Ecto.StaleEntryError` double-DELETE race are ALL folded into
      # `{:error, :not_found}` by `api/lib/barkpark/search/synonyms.ex`, and the
      # clause beside this one answers that 404. `ok:true` is emitted only from
      # the `:ok` clause, which means the row was found, tenant-checked and
      # deleted. The case is closed, so a future return tag CaseClauseErrors
      # rather than passing as success.
      _ws_id ->
        case Synonyms.delete(id, "media", dataset, workspace_id(conn)) do
          :ok ->
            json(conn, %{ok: true, syncTags: ["bp:ds:#{dataset}:media:search:synonyms"]})

          {:error, :not_found} ->
            error_json(conn, {:error, {:not_found, "synonym not found"}})
        end
    end
  end

  def search_suggestions(conn, %{"dataset" => dataset} = params) do
    prefix = bin(params["q"]) || bin(params["prefix"])
    limit = parse_int(params["limit"], 8) |> min(20)

    result =
      MediaIntelligence.suggestions(
        dataset,
        SearchIntel.actor_key(conn),
        prefix,
        limit: limit,
        workspace_id: workspace_id(conn),
        audience: SearchIntel.audience(conn)
      )

    json(conn, %{
      result: result,
      syncTags: ["bp:ds:#{dataset}:media:search"]
    })
  end

  def search_interaction(conn, %{"dataset" => dataset} = params) do
    record_opts = [
      actor_key: SearchIntel.actor_key(conn),
      session_key: SearchIntel.session_key(conn),
      source: SearchIntel.source(conn, "explorer"),
      disabled: SearchIntel.recording_disabled?(conn),
      workspace_id: workspace_id(conn)
    ]

    # `recorded:` is the post-condition the caller actually asked about. A
    # switched-off recorder is a deliberate no-op and keeps its honest 200; a
    # lost write says so, with a status to match.
    case MediaIntelligence.record_interaction(dataset, params, record_opts) do
      {:ok, id} ->
        json(conn, %{ok: true, recorded: true, interactionEventId: id})

      {:skipped, :recording_disabled} ->
        json(conn, %{ok: true, recorded: false, reason: "recording_disabled"})

      {:skipped, reason} ->
        status = if reason == :error, do: :internal_server_error, else: :unprocessable_entity

        conn
        |> put_status(status)
        |> json(%{ok: false, recorded: false, reason: Atom.to_string(reason)})
    end
  end

  def index(conn, %{"dataset" => dataset} = params) do
    case media_type_filters(params) do
      {:ok, type_opts} -> do_index(conn, dataset, params, type_opts)
      {:error, message} -> bad_request(conn, message)
    end
  end

  defp do_index(conn, dataset, params, type_opts) do
    t0 = System.monotonic_time(:microsecond)

    opts =
      [
        limit: parse_int(params["limit"], @default_limit) |> min(@max_limit),
        # SAME ceiling as `MediaSearchParams.parse/1` — this action does not go
        # through it, and it reaches the identical paginator: `query_files/2`
        # tail-calls `Delivery.Search.search/2`, whose `paginate_ids/2` fetches
        # `limit + offset + 20` rows into the BEAM before dropping `offset`.
        # Derived by grepping every `parse_int(params["offset"]` site, not from
        # the filing's list, which named only the SearchParams door.
        offset: MediaSearchParams.clamp_offset(parse_int(params["offset"], 0)),
        mime_type: blank_to_nil(params["type"] || params["mimeType"]),
        kind: blank_to_nil(params["kind"]),
        q: blank_to_nil(params["q"]),
        # task-b6e57c37f6928344 — exact content-hash lookup, so a client can
        # skip the transfer. Same scope as every other filter on this list.
        sha1: sha1_param(params["sha1"])
      ] ++ type_opts ++ scope_opts(conn) ++ visibility_clamp_opts(conn)

    {files, total} = Media.query_files(dataset, opts)
    docs = Media.asset_docs_for_files(files, dataset, scope_opts(conn))
    render_opts = render_opts(conn, params)

    assets =
      Enum.map(files, fn file ->
        AssetResponse.render(file, Map.get(docs, file.id), render_opts)
      end)

    ms = div(System.monotonic_time(:microsecond) - t0, 1000)

    # `count` KEEPS ITS SHIPPED VALUE — the grand total — and that is deliberate.
    # Re-pointing it at the page rows to match the document query path (§4,
    # "`count` = page rows") would silently change the meaning of a live key for
    # whichever consumer reads it correctly today, which is the same silent
    # failure this row exists to end, aimed the other way. The ambiguity is
    # closed ADDITIVELY instead: `total` and `hasMore` say what they mean on
    # every /v1/media/* list, so no consumer ever has to know which of the two
    # `count` conventions it just met. See task-3d7a770cf4ea11cd.
    #
    # `hasMore` is exact, not an inference from `count == limit`: on a last page
    # that happens to be exactly `limit` rows, `offset + length(assets)` equals
    # `total` and the answer is false. That is the same law #13616 gave the
    # document query, and the shape `media.search` already had.
    total_returned = length(assets)
    has_more = opts[:offset] + total_returned < total

    json(conn, %{
      result:
        %{
          assets: assets,
          count: total,
          total: total,
          hasMore: has_more,
          limit: opts[:limit],
          offset: opts[:offset]
        }
        |> maybe_next_offset(has_more, opts[:offset], total_returned),
      syncTags: ["bp:ds:#{dataset}:media"],
      ms: ms
    })
  end

  # `nextOffset` only when a next page genuinely exists — an exhausted result
  # set never hands back an offset onto an empty page.
  defp maybe_next_offset(result, false, _offset, _returned), do: result

  defp maybe_next_offset(result, true, offset, returned),
    do: Map.put(result, :nextOffset, offset + returned)

  @doc """
  Single asset, gated by `Access.allowed?/4` at `:view`.

  The versioned twin of `MediaController.show/2`, which grew the identical gate
  for the identical reason (the felix W14 field-visibility leak) and left every
  sibling door open. Without it an anonymous caller read a `private` or `token`
  asset's `filename` / `path` / `size` — and `visibility`, the tier this action
  was reporting but not enforcing — from a route the `:api` pipeline never
  halts. `Envelope` redaction reaches only the nested `asset` document; the blob
  row it is wrapped around had no gate at all.

  403, not 404, for parity with the legacy sibling: both doors answer the same
  question, and disagreeing about the status code would make a caller's probe of
  one door mean something different at the other.
  """
  def show(conn, %{"dataset" => dataset, "id" => id} = params) do
    t0 = System.monotonic_time(:microsecond)

    with {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         doc = asset_doc(file, dataset),
         :ok <- ensure_viewable(conn, file, doc) do
      ms = div(System.monotonic_time(:microsecond) - t0, 1000)

      asset =
        file
        |> AssetResponse.render(doc, render_opts(conn, params, dataset: dataset))
        |> Map.put(:visibilityNotice, visibility_notice(conn, dataset))
        |> put_checkout_label(doc, conn)

      json(conn, %{
        result: asset,
        syncTags: sync_tags(dataset, file.id),
        ms: ms
      })
    end
  end

  # THE OPERATOR AFFORDANCE, READ HALF (task-cbb112a9b4c600cc). `bp media get`
  # renders this action, so this is where `bp`'s asset output says what the
  # asset's `public` visibility actually promises: readable WITHIN this scope's
  # sharing, plus whether the scope currently carries a `:media` share.
  #
  # The copy is `BarkparkWeb.MediaVisibilityCopy`'s and nobody else's — the
  # Studio media library banner renders the SAME functions, so the two surfaces
  # cannot drift into describing the same door differently.
  #
  # IT RIDES INSIDE `result`, AND THAT PLACEMENT IS LOAD-BEARING. bp's Go client
  # renders a successful body through `unwrapResult` (internal/cli/run.go),
  # which returns the `result` value and DROPS every top-level sibling. A key
  # beside `result` — where this first shipped — never reaches `bp media get`'s
  # output at all, so the copy would exist in the JSON and be invisible to the
  # one surface the criterion names. Inside `result` it survives the unwrap.
  #
  # The key is `visibilityNotice`, NOT `visibility`: `AssetResponse.render/3`
  # already puts `visibility` in that map (the asset's delivery tier string), so
  # reusing the name would change an existing field's TYPE. Additive as placed —
  # nothing that was in `result` moves or changes shape.
  defp visibility_notice(conn, dataset) do
    MediaVisibilityCopy.public_option(
      slug_of(conn.assigns[:current_workspace]),
      slug_of(conn.assigns[:current_project]),
      dataset
    )
  end

  defp slug_of(%{slug: slug}) when is_binary(slug), do: slug
  defp slug_of(_other), do: nil

  def relations(conn, %{"dataset" => dataset, "id" => id} = params) do
    with {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         :ok <- ensure_viewable(conn, file, asset_doc(file, dataset)) do
      # Thread the tenancy scope into the relation graph so every back-link
      # query + related-asset/file resolution is bounded to the caller's
      # workspace — the related assets/titles/signed-urls in another workspace
      # sharing the `dataset` STRING no longer leak (barkpark-m21z). The scope
      # opts ride alongside the render keys; graph/3 splits them.
      graph_opts = render_opts(conn, params, dataset: dataset) ++ scope_opts(conn)
      graph = Relations.graph(file, dataset, graph_opts)

      json(conn, %{
        result: graph,
        syncTags: sync_tags(dataset, file.id)
      })
    end
  end

  @doc """
  `GET /v1/media/:dataset/:id/usage` — the documents that use this file, as
  this caller may read them (`Barkpark.Media.Usage`). `bp media usage` and the
  Studio media library's "Used in" list read it.

  A caller with no principal is refused before the file is looked up: who
  uses a file is an editor's question, and an anonymous answer would have to
  hold every row to the public tier anyway. Past that, the file is gated
  exactly like `show/2`: out of scope or in another dataset is a 404.
  """
  def usage(conn, %{"dataset" => dataset, "id" => id}) do
    with :ok <- require_principal(conn),
         {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         :ok <- ensure_viewable(conn, file, asset_doc(file, dataset)) do
      opts = scope_opts(conn) ++ [published_only: AnonPerspective.anon_pinned?(conn)]
      json(conn, %{result: Usage.list(file, dataset, opts)})
    end
  end

  defp require_principal(conn) do
    if Access.authenticated?(conn), do: :ok, else: {:error, :unauthorized}
  end

  def upload(conn, %{"dataset" => dataset, "file" => upload} = params) do
    with :ok <- require_write(conn),
         {:ok, source_id} <- source_id_param(params),
         {:ok, id} <- media_file_id_param(params) do
      metadata = upload_metadata(params)

      case Media.upload(
             upload,
             dataset,
             [
               dedupe: true,
               asset_metadata: metadata,
               source_id: source_id,
               id: id,
               meta: meta_param(params)
             ] ++
               scope_opts(conn)
           ) do
        # task-b6e57c37f6928344 — the same bytes already live in this dataset
        # and workspace, or (task-0bc9247eca1bd741) a file there already
        # carries this `sourceId`: answer with that asset, 200 not 201,
        # `existing: true`, and store nothing. The upload's inline metadata is NOT applied: it
        # would overwrite an asset other documents already show.
        {:existing, file} ->
          conn
          |> put_status(:ok)
          |> json(%{
            result:
              AssetResponse.render(
                file,
                asset_doc(file, dataset),
                render_opts(conn, params, dataset: dataset)
              ),
            existing: true,
            syncTags: sync_tags(dataset, file.id)
          })

        {:ok, file} ->
          # INLINE METADATA (task-57ee9fff4aae9217 #13). altText / caption /
          # tags / title / description used to cost one extra PATCH per FIELD
          # after the upload; a 816-asset import paid that four times over.
          # The same allowlist the `update/2` action uses applies here —
          # `Media.patch_asset_metadata/3` runs everything through
          # `pick_metadata/1` (@metadata_fields), so a multipart part named
          # `path` or `mimeType` still cannot touch a blob column.
          doc = apply_upload_metadata(file, metadata, dataset)

          conn
          |> put_status(:created)
          |> json(%{
            result: AssetResponse.render(file, doc, render_opts(conn, params, dataset: dataset)),
            syncTags: sync_tags(dataset, file.id)
          })

        {:error, changeset} ->
          {:error, changeset}
      end
    end
  end

  def upload(conn, %{"dataset" => _dataset}) do
    env =
      {:error, :malformed}
      |> Errors.to_envelope(conn)
      |> Map.put(:message, "missing 'file' field in multipart upload")

    conn
    |> put_status(:bad_request)
    |> json(%{error: Map.delete(env, :status)})
  end

  # Return the document the receipt should render. Upload passes the inline
  # metadata to `Media.upload/3` as `:asset_metadata`, and the media plugin
  # writes it in the same create as the asset document. The patch below runs
  # only when the created document does not hold it (an asset document that
  # already existed, or a plugin that did not apply it), so the common upload
  # is one document write instead of two.
  #
  # FAIL-SOFT ON PURPOSE: the BYTES are already persisted and the row is
  # committed, so a metadata patch that fails must not turn a successful upload
  # into an error the client reads as "nothing was stored" — it would retry and
  # duplicate the blob. The receipt then renders the unpatched document, which
  # states plainly that the metadata did not land.
  defp apply_upload_metadata(file, metadata, dataset) do
    doc = asset_doc(file, dataset)

    if map_size(metadata) == 0 or metadata_applied?(doc, metadata) do
      doc
    else
      case Media.patch_asset_metadata(file, metadata, dataset) do
        {:ok, doc} -> doc
        _ -> doc
      end
    end
  end

  defp metadata_applied?(%{content: content, title: title}, metadata) when is_map(content) do
    Enum.all?(metadata, fn
      {"title", value} -> title == value
      {key, value} -> Map.get(content, key) == value
    end)
  end

  defp metadata_applied?(_doc, _metadata), do: false

  # `metadata` as a nested object (JSON clients) or the flat multipart parts
  # (`altText=…`, `tags=a,b,c`). `tags` arrives as ONE string over multipart —
  # a comma-separated string is split, a repeated part already arrives as a
  # list and is left alone.
  defp upload_metadata(params) do
    params
    |> metadata_params()
    |> Map.take(Media.metadata_fields())
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
    |> normalize_tags()
  end

  defp normalize_tags(%{"tags" => tags} = metadata) when is_binary(tags) do
    Map.put(
      metadata,
      "tags",
      tags |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    )
  end

  defp normalize_tags(metadata), do: metadata

  # Sanity's `meta` upload parameter (task-fd05a9327034f89c): the optional image
  # metadata to read besides the default set, as a list or comma-separated
  # (`meta=exif,location`). Only the names Sanity knows pass; the default set
  # (`palette`, `lqip`, `blurhash`) is always read, so naming it changes nothing.
  @optional_meta ~w(exif location)
  defp meta_param(%{"meta" => meta}) when is_list(meta),
    do: meta |> Enum.filter(&is_binary/1) |> Enum.flat_map(&String.split(&1, ",")) |> known_meta()

  defp meta_param(%{"meta" => meta}) when is_binary(meta),
    do: meta |> String.split(",") |> known_meta()

  defp meta_param(_params), do: []

  defp known_meta(names),
    do: names |> Enum.map(&String.trim/1) |> Enum.filter(&(&1 in @optional_meta)) |> Enum.uniq()

  # `sourceId` (task-0bc9247eca1bd741): the id the file had in the system it
  # was imported from, such as a Sanity asset id. Sanity-shaped image and file
  # URLs resolve by it. Absent or blank is nil; a malformed value is a 422.
  defp source_id_param(params) do
    case blank_to_nil(params["sourceId"]) do
      nil ->
        {:ok, nil}

      value ->
        if MediaFile.valid_source_id?(value),
          do: {:ok, value},
          else: {:error, invalid_source_id_changeset(value)}
    end
  end

  # `mediaFileId` (task-fa5aedea4a584d34): the id the new file takes, so a
  # copy from another instance keeps its asset ids. Off unless sent. A UUID,
  # or the upload is refused before anything is stored.
  defp media_file_id_param(params) do
    case blank_to_nil(params["mediaFileId"]) do
      nil ->
        {:ok, nil}

      value ->
        case Ecto.UUID.cast(value) do
          {:ok, id} ->
            {:ok, id}

          :error ->
            {:error,
             %MediaFile{}
             |> Ecto.Changeset.change()
             |> Ecto.Changeset.add_error(:mediaFileId, "must be a UUID")}
        end
    end
  end

  defp invalid_source_id_changeset(value),
    do: MediaFile.source_id_changeset(%MediaFile{}, value)

  # PATCH sets `sourceId` when the body names it; `null` or "" clears it.
  defp maybe_set_source_id(file, %{"sourceId" => value}),
    do: Media.set_source_id(file, blank_to_nil(value))

  defp maybe_set_source_id(file, _params), do: {:ok, file}

  def update(conn, %{"dataset" => dataset, "id" => id} = params) do
    metadata = metadata_params(params)

    with :ok <- require_write(conn),
         {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         doc = asset_doc(file, dataset),
         :ok <- ensure_edit(conn, file, doc),
         {:ok, file} <- maybe_set_source_id(file, params),
         {:ok, updated} <- Media.patch_asset_metadata(file, metadata, dataset) do
      # A site caching alt text, caption or tags hears of the edit.
      :ok = Events.dispatch_updated(dataset, file, doc, updated, Map.keys(metadata))

      json(conn, %{
        result: AssetResponse.render(file, updated, render_opts(conn, params, dataset: dataset)),
        syncTags: sync_tags(dataset, file.id)
      })
    else
      error -> error
    end
  end

  # Who holds the checkout, as THIS viewer may see it (task-36a302b2e981d5e1):
  # "you", a token's label, or "another editor" — never an email or a raw
  # "user:<id>". The Studio media panel renders this instead of checkedOutBy.
  defp put_checkout_label(asset, doc, conn) do
    holder =
      case doc do
        %{content: %{} = content} -> Map.get(content, "checkedOutBy")
        _ -> nil
      end

    Map.put(asset, :checkoutLabel, Actor.display(holder, Actor.of(conn)))
  end

  def checkout(conn, %{"dataset" => dataset, "id" => id} = params) do
    with :ok <- require_write(conn),
         {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         actor <- Actor.of(conn),
         {:ok, doc} <- Checkout.checkout(file, actor, dataset) do
      json(conn, %{
        result:
          file
          |> AssetResponse.render(doc, render_opts(conn, params, dataset: dataset))
          |> put_checkout_label(doc, conn),
        syncTags: sync_tags(dataset, file.id)
      })
    else
      {:error, :checked_out} ->
        conflict(conn, "asset is checked out by another editor")

      error ->
        error
    end
  end

  def undo_checkout(conn, %{"dataset" => dataset, "id" => id} = params) do
    with :ok <- require_write(conn),
         {:ok, file} <- Media.get_file(id, scope_opts(conn)),
         :ok <- ensure_dataset(file, dataset),
         actor <- Actor.of(conn),
         admin? <- admin?(conn),
         {:ok, doc} <- Checkout.undo_checkout(file, actor, dataset, admin?) do
      json(conn, %{
        result:
          file
          |> AssetResponse.render(doc, render_opts(conn, params, dataset: dataset))
          |> put_checkout_label(doc, conn),
        syncTags: sync_tags(dataset, file.id)
      })
    else
      {:error, :forbidden} ->
        {:error, :forbidden}

      error ->
        error
    end
  end

  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # This action is a NARROW row in @exclusion_anchors
  # (scripts/pds-elixir-receipt-census.exs). Any edit inside these clauses, a
  # `mix format` reflow included, moves its def fingerprint and fails
  # EXCLUSION-ANCHORS-FRESH. Re-derive IN THE SAME COMMIT, READING the three
  # values out of the STDOUT of
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # and never typing them from a log. Editing that register is a DECLARED
  # allowed cross-fence edit for the lane that moved it — the ruling, its
  # limits and the steps: docs/ops/exclusion-anchor-rederive.md
  def delete(conn, %{"dataset" => dataset, "id" => id} = params) do
    scope = scope_opts(conn)

    with :ok <- require_write(conn),
         {:ok, file} <- Media.get_file(id, scope),
         :ok <- ensure_dataset(file, dataset),
         # WHERE-USED GUARD (pe-w2-bl-media-delete-where-used): papers embed
         # media as RAW `/media/files/...` URL STRINGS, invisible to every
         # reference graph (`Relations.graph/3` walks mediaAsset<->mediaAsset
         # edges only), so this door used to answer 200 while blanking a live
         # page. Consult usage BEFORE the irreversible delete.
         {:ok, override} <- refuse_if_referenced(conn, file, params),
         # The forced-delete WITNESS rides down to the `media.deleted` webhook
         # too (task-303e3b171435d767): the receipt below only reaches the
         # CALLER, while a link-graph rebuilder or reindexer sees a delete it
         # must apply and could not learn it was contested.
         {:ok, deleted} <-
           Media.delete_file(id, Keyword.merge(scope, where_used: :guard, override: override)) do
      # RECEIPT LAW (pds w40): `Media.delete_file/2` returns the row
      # `Repo.delete(file, stale_error_field: :id)` removed (media.ex:413-455).
      # This used to discard it and echo the `:id` path param. NOTE the trap the
      # legacy twin (media_controller.ex:362-371) does not have: `file` is bound
      # at :403 by a PRE-WRITE `Media.get_file/2` read, so `file.filename` would
      # be store-SHAPED but not descended from the write. Every field below
      # comes off `deleted` — the delete's own return.
      #
      # `override` is nil unless the caller disarmed the where-used guard, so an
      # ordinary delete's receipt is byte-for-byte what it always was and only a
      # FORCED one grows `forced` + `referencedByCount`.
      result = %{deleted: deleted.id, filename: deleted.filename, dataset: deleted.dataset}

      json(conn, %{
        result: Map.merge(result, override || %{}),
        syncTags: ["bp:ds:#{dataset}:media"]
      })
    else
      error -> error
    end
  end

  @delete_many_max 100

  @doc """
  `POST /v1/media/:dataset/delete-many` — delete up to #{@delete_many_max} media
  files in one request (task-60a5883edeb49cbe). Body `{"ids": [...] | "a,b,c",
  "force": bool}`. `bp media delete-many --ids a,b,c`.

  The single DELETE's guarantees hold for each id: the file must be in
  `:dataset`, the where-used guard refuses a referenced file unless `force` is
  true, and a forced file leaves the same witness. The work is batched
  (task-597c98acab512fbf): one query reads the files, `Media.delete_files/2`
  locks them and runs one where-used census for all of them inside its
  transaction, and a forced batch is witnessed from one census. Asked one id
  at a time the census ran twice per file and a 50-id request took 172.7 s on a
  2 vCPU VM.

  The batch is not atomic toward the caller: a refused id leaves the others
  deleted. An id with no file in the dataset is `gone`, which counts as done:
  a retried batch whose first attempt deleted some files answers 200 again.
  The 200 is `{result: {deleted: [ids], gone: [ids], refused: []}}`. When any
  id is refused the answer is 409 `conflict` with the same three lists in
  `details`; the deleted ids stay deleted.
  """
  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # Re-derive its @exclusion_anchors values from
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # in the same commit: docs/ops/exclusion-anchor-rederive.md
  def delete_many(conn, %{"dataset" => dataset} = params) do
    scope = scope_opts(conn)
    force? = params["force"] in [true, "true", "1"]

    with :ok <- require_write(conn),
         {:ok, ids} <- delete_many_ids(params["ids"]),
         {:ok, outcomes} <- delete_many_run(conn, ids, dataset, scope, force?) do
      outcome =
        Enum.reduce(ids, %{deleted: [], gone: [], refused: []}, fn id, acc ->
          case Map.fetch!(outcomes, id) do
            :deleted -> Map.update!(acc, :deleted, &[id | &1])
            :gone -> Map.update!(acc, :gone, &[id | &1])
            {:refused, env} -> Map.update!(acc, :refused, &[Map.put(env, :id, id) | &1])
          end
        end)
        |> Map.new(fn {k, v} -> {k, Enum.reverse(v)} end)

      if outcome.refused == [] do
        json(conn, %{result: outcome, syncTags: ["bp:ds:#{dataset}:media"]})
      else
        env =
          Errors.stamp(
            %{
              code: "conflict",
              message:
                "#{length(outcome.refused)} of #{length(ids)} media files were not deleted; " <>
                  "the #{length(outcome.deleted)} deleted stay deleted",
              details: outcome
            },
            conn
          )

        conn |> put_status(:conflict) |> json(%{error: env})
      end
    end
  end

  # `{:ok, %{id => :deleted | :gone | {:refused, envelope}}}` for every id, or
  # the write-admission refusal `Media.delete_files/2` answers for the batch.
  defp delete_many_run(conn, ids, dataset, scope, force?) do
    files = Media.get_files(ids, scope)

    {present, gone} =
      Enum.split_with(ids, fn id ->
        match?(%{dataset: ^dataset}, Map.get(files, id))
      end)

    present_files = Enum.map(present, &Map.fetch!(files, &1))

    # A forced file is not re-checked inside the transaction, so its witness
    # census is taken here, once for the whole batch.
    entries =
      if force? do
        censuses = WhereUsed.referrers_many(present_files)

        Enum.map(present_files, fn file ->
          {file, WhereUsed.witness_forced_delete(conn, file, Map.fetch!(censuses, file.id))}
        end)
      else
        Enum.map(present_files, &{&1, nil})
      end

    case Media.delete_files(entries, Keyword.merge(scope, where_used: :guard)) do
      {:error, _reason} = error ->
        error

      results ->
        by_file_id =
          Map.new(results, fn {file_id, result} -> {file_id, delete_many_outcome(result)} end)

        {:ok,
         Map.new(gone, &{&1, :gone})
         |> Map.merge(Map.new(present, fn id -> {id, Map.fetch!(by_file_id, files[id].id)} end))}
    end
  end

  defp delete_many_outcome(:deleted), do: :deleted
  defp delete_many_outcome(:gone), do: :gone
  defp delete_many_outcome({:referenced, file, census}), do: {:refused, refusal(file, census)}

  defp delete_many_outcome({:error, reason}) do
    env = Errors.to_envelope(reason)
    {:refused, %{code: env[:code], message: env[:message]}}
  end

  # Only the message and the count ride a delete-many row, never the sample,
  # so no document is named and no read is needed.
  defp refusal(file, census) do
    env = WhereUsed.refusal_envelope(file, %{census | sample: []}, [])
    %{code: env.code, message: env.message, referencedByCount: census.count}
  end

  defp delete_many_ids(raw) do
    ids =
      cond do
        is_list(raw) -> Enum.filter(raw, &is_binary/1)
        is_binary(raw) -> String.split(raw, ",")
        true -> []
      end
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      ids == [] ->
        delete_many_error("give the media ids as ids: [\"a\", \"b\"] or \"a,b\"")

      length(ids) > @delete_many_max ->
        delete_many_error("at most #{@delete_many_max} ids per request; got #{length(ids)}")

      true ->
        {:ok, ids}
    end
  end

  defp delete_many_error(message) do
    {:error,
     {:validation_failed, "body field ids", %{"ids" => [message]},
      "Send 1 to #{@delete_many_max} media ids per request."}}
  end

  # `:ok` to proceed, or a HALTED conn carrying the 409 census. Returning the
  # conn (not an error tuple) keeps the refusal out of `Content.Errors` — the
  # envelope reuses the public `conflict` code but carries a `details` census
  # that no shared builder would know how to assemble.
  #
  # Returns `{:ok, override}` — `override` is `nil` on the unforced path and the
  # witness receipt fields on the forced one (task-ef676cfc88e71fae). The forced
  # branch used to return a bare `:ok` and skip the census, so an override left
  # no trace anywhere: no log line, and a 200 indistinguishable from an unforced
  # delete of an unreferenced blob.
  defp refuse_if_referenced(conn, file, params) do
    if WhereUsed.forced?(params) do
      {:ok, WhereUsed.witness_forced_delete(conn, file)}
    else
      case WhereUsed.referrers(file) do
        %{count: 0} ->
          {:ok, nil}

        census ->
          env =
            Errors.stamp(
              WhereUsed.refusal_envelope(
                file,
                census,
                BarkparkWeb.ScopeHelpers.scope_opts_with_binding(conn)
              ),
              conn
            )

          conn
          |> put_status(:conflict)
          |> json(%{error: env})
          |> halt()
      end
    end
  end

  defp ensure_dataset(%{dataset: ds}, ds), do: :ok
  defp ensure_dataset(_, _), do: {:error, :not_found}

  defp ensure_edit(conn, file, doc) do
    if Access.allowed?(conn, file, doc, :edit_metadata), do: :ok, else: {:error, :forbidden}
  end

  # ONE JUDGMENT, ONE OWNER (task-6e22b3922dc42e8c). This used to re-derive the
  # write judgment from `conn.assigns[:api_token]` — a second implementation of
  # what `BarkparkWeb.Plugs.RequireWritePermission` already decided on this same
  # request, which had drifted from it in two ways (a member the gate ADMITS was
  # 403'd here; a missing credential answered 401 here and 403 there). It now
  # reads the gate's own verdict. Still a REAL check, not a no-op: an ungated
  # route carries no grant assign and is refused, so the collapse fails CLOSED
  # rather than trusting the pipeline. `share_writer` is honoured by the gate
  # itself, so a P5 share-token upload still passes.
  defp require_write(conn) do
    if RequireWritePermission.granted?(conn), do: :ok, else: {:error, :forbidden}
  end

  # FORCE-RELEASE IS ADMIN-ONLY (felix-w28-bl-checkout-tighten-adjudication,
  # ruled 2026-09-09). This helper used to fold "write" in alongside "admin", so
  # ANY write token could release ANY other editor's checkout lock and the
  # holder-only fallback in `Checkout.ensure_can_release/3` was dead on the API
  # path. That fold was copy-paste, not design — it was unique against the
  # pure-admin siblings `Media.Storage.Access.admin?/1` (access.ex) and
  # `Studio.Caps.admin?/1` (studio/caps.ex).
  #
  # The posture now: `require_write/1` still gates the route, so a write token
  # reaches `Checkout.undo_checkout/4` — but with `admin? == false`, which means
  # it may release ONLY a lock it holds itself (the `holder == actor` branch of
  # `ensure_can_release/3`, now live rather than dead). Releasing SOMEONE ELSE's
  # lock requires a true `admin` permission. A stuck lock is an annoyance; a
  # silent steal of another editor's in-flight work is not.
  #
  # "Admin" is the token's ROLE in the request's workspace, not its global
  # permission (#24159): a global-admin token seated `member` here may not take
  # another editor's lock, and a token seated `admin` here may. The rule lives
  # in `Access.token_admin?/2`, shared with the lock override on metadata edits.
  #
  # A token-less principal reaches here since the account arm on `require_write/1`
  # (and, before it, `share_writer`). Match the token first, so a nil token
  # denies instead of raising.
  defp admin?(conn) do
    case conn.assigns[:api_token] do
      %Barkpark.Auth.ApiToken{} = token ->
        Access.token_admin?(token, conn.assigns[:current_workspace])

      _ ->
        false
    end
  end

  # Attribution, not authorization. For a token this is its human-chosen LABEL;
  # for an account session the equivalent human identity is the email, matching
  # `auth_controller.ex`'s existing `created_by: user.email`. "member" would name
  # nobody, which is strictly worse than the token path.
  # THE SIGNING SWITCH IS A PRINCIPAL TEST (task-d55b02001cf589f0).
  #
  # `appendRequestSecret` used to be the WHOLE condition, read straight off the
  # query string. For a `bp_visibility: "token"` asset `Urls.maybe_sign/3` then
  # minted a real `SignedUrl` into the JSON — and `Access.delivery_ok?/3` admits
  # a valid signature ALONE on the bytes route. So an anonymous caller holding
  # nothing but an asset id turned `GET /v1/media/:ds/:id?appendRequestSecret=1`
  # into gated BYTES. The `token` tier's entire premise is that the signature is
  # something only an authorised caller can obtain; it was obtainable by asking.
  #
  # The param stays load-bearing (a caller still opts IN to signed URLs), but it
  # can no longer CREATE authority. `Access.authenticated?/1` is the same
  # predicate `allowed?/4` uses, deliberately — a local "is there an api_token"
  # here would refuse the account-session workspace member that module went out
  # of its way to admit.
  #
  # This closes every door at once: index / show / search / relations / upload
  # all render through here, on the flat routes AND on their /w/:ws/p/:proj
  # twins, which run the same actions.
  defp render_opts(conn, params, extra \\ []) do
    dataset = Keyword.get(extra, :dataset, Map.get(params, "dataset", "production"))

    [
      conn: conn,
      dataset: dataset,
      sign_urls: params["appendRequestSecret"] in ["true", "1"] and Access.authenticated?(conn)
    ]
  end

  # A caller with NO principal reads the public tier only. This is the
  # query-shaped twin of `ensure_viewable/3`: a listing has no per-row place to
  # answer 403, and a post-render filter would leave `count` describing rows the
  # caller never received — so the clamp rides into the query itself and the
  # total counts what was actually returned.
  #
  # `Access.allowed?(conn, _, doc, :view)` for an unauthenticated caller reduces
  # to `delivery_ok?(vis, false, signed)`, and a LISTING carries no signature, so
  # "public" is the exact set. Authorised callers pass `[]` and see every tier,
  # unchanged.
  defp visibility_clamp_opts(conn) do
    if Access.authenticated?(conn), do: [], else: [visibility_clamp: :public]
  end

  defp ensure_viewable(conn, file, doc) do
    if Access.allowed?(conn, file, doc, :view), do: :ok, else: {:error, :forbidden}
  end

  # THE GATE MUST READ THE DOCUMENT THE RENDERER READS, or it is decorative.
  #
  # `Media.asset_doc_for_file/2` defaults `opts` to `[]`, and an unscoped
  # `find_by_media_file_id/3` resolves the `dataset` STRING inside the DEFAULT
  # project. For an asset living in another workspace — every asset reached
  # through a `/w/:ws/p/:proj/v1/media/...` route — that resolves to a different
  # `dataset_id` and the lookup returns nil. `Access.visibility(nil)` is
  # "public", so on the scoped twin a `private` asset rendered as public and a
  # `token` asset was never signed. MEASURED: the workspace-member positive
  # control in v1_media_anon_read_clamp_test.exs failed for this reason on
  # UNMODIFIED main, before any gate existed to blame.
  #
  # Left unfixed it would have made this row's own gate vacuous on exactly the
  # door criterion 5 asks about: `ensure_viewable/3` would ask "may you view
  # this public asset?" about an asset that is not public.
  #
  # `MediaFile.scope_opts/1` (the CORE row-scope accessor, ex-`file_scope_opts/1`)
  # derives the tenant from the blob row — the SAME helper
  # `AssetResponse.render/3` already uses for its internal resolution, so the
  # gate and the response cannot disagree about which document they mean. The
  # blob itself was already tenancy-confined by `Media.get_file/2` above, so
  # this narrows the doc lookup to that confinement rather than widening
  # anything.
  defp asset_doc(file, dataset) do
    Media.asset_doc_for_file(file, dataset, MediaFile.scope_opts(file))
  end

  defp conflict(conn, message) do
    BarkparkWeb.ErrorResponse.emit(conn, {:error, :conflict}, message)
  end

  # Emit a §9 error envelope ({error:{code,message,request_id,...}}) via the ONE
  # shared emitter, which routes through Content.Errors so code + hint +
  # request_id stay canonical. `message_override` swaps the human message while
  # keeping the canonical code/status (e.g. a resource-specific not_found text).
  defp error_json(conn, reason, message_override \\ nil) do
    BarkparkWeb.ErrorResponse.emit(conn, reason, message_override)
  end

  # Schemaless changeset that yields the canonical `validation_failed` envelope
  # for the promote endpoint's required from/to fields.
  defp promote_fields_changeset do
    {%{}, %{from: :string, to: :string}}
    |> Ecto.Changeset.cast(%{}, [:from, :to])
    |> Ecto.Changeset.validate_required([:from, :to])
  end

  defp sync_tags(dataset, file_id) do
    ["bp:ds:#{dataset}:media", "bp:ds:#{dataset}:media:#{file_id}"]
  end

  defp parse_int(nil, default), do: default

  defp parse_int(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} when n >= 0 -> n
      _ -> default
    end
  end

  defp parse_int(value, _default) when is_integer(value) and value >= 0, do: value
  defp parse_int(_, default), do: default

  # Coerce a query param to a non-empty binary, or nil. A non-binary shape
  # (Phoenix parses `?q[]=x` into a list, `?q[k]=v` into a map) collapses to
  # nil — the "absent" sentinel query_files handles — rather than flowing into
  # the `:q`/`:mimeType`/`:kind` filter builders where `escape_like/1` would
  # 500 on a non-binary. Mirrors the `is_binary` guard on the sibling copies in
  # MediaSearchParams / BulldocsIngestController.
  defp blank_to_nil(v) when is_binary(v) and v != "", do: v
  defp blank_to_nil(_), do: nil

  # task-774f99d9dd029e24 — the file picker's two filters, both server-side so
  # they paginate and count like every other filter on this list:
  #   * `mime=application/pdf,text/*` — any of these exact types or `type/*`
  #     families;
  #   * `exclude_type=image` (or `image,video`) — drop these top-level types.
  # Each entry is validated; a bad one is a 400 that names it, never a silent
  # drop that would widen the list.
  @max_type_filter_entries 20
  @mime_entry ~r{\A[a-z0-9][a-z0-9!#$&^_.+-]*/(\*|[a-z0-9][a-z0-9!#$&^_.+-]*)\z}
  @top_type ~r{\A[a-z0-9][a-z0-9!#$&^_.+-]*\z}

  defp media_type_filters(params) do
    with {:ok, mimes} <- type_list(params["mime"], "mime", @mime_entry, "type/subtype or type/*"),
         {:ok, excluded} <-
           type_list(
             params["exclude_type"],
             "exclude_type",
             @top_type,
             "a top-level type such as image"
           ) do
      {:ok, [mime_types: mimes, exclude_types: excluded]}
    end
  end

  defp type_list(nil, _name, _re, _want), do: {:ok, nil}
  defp type_list("", _name, _re, _want), do: {:ok, nil}

  defp type_list(raw, name, re, want) when is_binary(raw) do
    entries = raw |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> String.downcase()))

    cond do
      length(entries) > @max_type_filter_entries ->
        {:error,
         "#{name} takes at most #{@max_type_filter_entries} entries, got #{length(entries)}"}

      bad = Enum.find(entries, &(not Regex.match?(re, &1))) ->
        {:error, "#{name} entry #{inspect(bad)} is not #{want}"}

      true ->
        {:ok, Enum.uniq(entries)}
    end
  end

  defp type_list(_raw, name, _re, want), do: {:error, "#{name} must be a comma list of #{want}"}

  defp bad_request(conn, message) do
    env =
      {:error, :malformed}
      |> Errors.to_envelope(conn)
      |> Map.put(:message, message)

    conn
    |> put_status(:bad_request)
    |> json(%{error: Map.delete(env, :status)})
  end

  # Lower-cased, so an upper-case hex digest still matches. A present but
  # malformed value is kept, never dropped: it matches nothing, so a typo
  # answers an empty list instead of the whole unfiltered dataset.
  defp sha1_param(v) when is_binary(v) and v != "", do: v |> String.trim() |> String.downcase()
  defp sha1_param(_), do: nil

  defp metadata_params(%{"metadata" => metadata}) when is_map(metadata), do: metadata

  defp metadata_params(params) do
    Map.drop(params, ["dataset", "id"])
  end

  defp search_metadata(meta) when is_map(meta) do
    %{}
    |> maybe_put_meta("recovery", meta[:recovery])
    |> maybe_put_meta("parsed", meta[:parsed])
  end

  defp search_metadata(_), do: %{}

  defp maybe_put_meta(map, _key, nil), do: map
  defp maybe_put_meta(map, key, value), do: Map.put(map, key, value)

  # Canonical validation_failed envelope (code + details + request_id), built via
  # Content.Errors' changeset path — the details map matches the traverse_errors
  # shape this used to hand-roll. Keep the "validation failed" message override.
  defp validation_error(conn, changeset) do
    error_json(conn, {:error, changeset}, "validation failed")
  end

  # The resolved tenant for per-workspace media surface-config attribution
  # (charter D45/D49). The bespoke `:flat_admin_api` pipeline derives
  # `:current_workspace` from the admin token BEFORE `AssignDefaultScope`, so on
  # a multi-tenant instance this is the caller's OWN workspace — workspace A can
  # no longer overwrite workspace B's media config on a shared dataset slug.
  # `nil` on a fresh DB with no Default Workspace → the workspace-agnostic global
  # config (pre-tenancy behaviour preserved).
  defp workspace_id(conn) do
    case conn.assigns[:current_workspace] do
      %{id: id} -> id
      _ -> nil
    end
  end

  # The RAW pre-mask workspace of the calling admin token (assigned by
  # `RequireToken`, BEFORE `AssignDefaultScope` masks nil → Default). The D58/D71
  # fail-closed guard reads THIS, not `workspace_id/1`, so a legacy-null token is
  # refused instead of silently attributing its write to Default.
  defp token_workspace_id(conn) do
    case conn.assigns[:api_token] do
      %{workspace_id: ws_id} -> ws_id
      _ -> nil
    end
  end

  # 422 for a nil-workspace admin settings WRITE (D58/D71). `unprocessable` is a
  # registered §9 code; the message tells the operator to use a workspace-bound
  # token rather than have the write land on the global/Default config.
  defp nil_workspace_write_error(conn) do
    BarkparkWeb.ErrorResponse.emit_custom(
      conn,
      422,
      "unprocessable",
      "search-settings write requires a workspace-scoped token; this token has no workspace"
    )
  end
end
