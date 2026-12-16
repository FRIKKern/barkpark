defmodule BarkparkWeb.LegacyController do
  @moduledoc "Backward-compatible API matching the Go TUI's original endpoints."

  use BarkparkWeb, :controller

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]
  import BarkparkWeb.ParamCoercion, only: [bin: 1]

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, ClientFieldChecks, Envelope, Schema}
  alias BarkparkWeb.AnonPerspective
  alias BarkparkWeb.ErrorResponse

  action_fallback BarkparkWeb.FallbackController

  @dataset "production"

  # Every action here works on `production` by name and the routes name no
  # dataset, so the request-level fence has nothing to compare. A token minted
  # with an explicit OTHER dataset is held to that one: it is refused here.
  plug :refuse_other_dataset_binding
  plug BarkparkWeb.Plugs.DocumentContract when action != :schemas

  defp refuse_other_dataset_binding(conn, _opts) do
    if Barkpark.Auth.ApiToken.bound_dataset(conn.assigns[:api_token]) in [nil, @dataset],
      do: conn,
      else: conn |> ErrorResponse.emit({:error, :forbidden_dataset}) |> halt()
  end

  # The legacy list serves up to 10_000 documents — the number this route has
  # always PASSED as `:limit`, and never actually received (see `index/2`).
  # Ten pages of the server's 1000-row page cap is that same ceiling, now
  # honestly reached and honestly reported.
  @list_page_size 1000
  @list_max_pages 10

  # The 400 message for a list/map-shaped `id`/`doc_id` on create/2 — see the
  # NON-BINARY ID GUARD comment there.
  @non_binary_id_message "id/doc_id must be a string; a list or map value " <>
                           "(e.g. ?id[]=a or ?id[k]=v) is not a document id"

  def index(conn, %{"type" => type} = params) do
    # `bin/1` collapses a non-binary `?filter[]=x` / `?filter[k]=v` to nil
    # BEFORE parse_legacy_filter's `String.split/2` — which would otherwise
    # 500 with a FunctionClauseError on a list/map. nil → the empty-filter path.
    # `?id_prefix=` — THE SECOND LIST DOOR. `/v1/data/query` ignored this
    # parameter and answered the unfiltered page at 200; this route did the
    # same, and it is worse here because `collect_all_documents/3` WALKS up to
    # 10,000 rows, so an ignored prefix hands a sweep ten pages of unrelated
    # documents instead of one. Same rule, same refusals, one derivation:
    # `Content.Query.merge_id_prefix/2`. The `with` threads it exactly like the
    # filter parse above, so an error reaches `action_fallback` as a 400
    # `invalid_filter` and never as a 200.
    with {:ok, filter_map} <- parse_legacy_filter(bin(Map.get(params, "filter"))),
         {:ok, filter_map} <-
           Content.Query.merge_id_prefix(filter_map, Map.get(params, "id_prefix")) do
      schema = fetch_schema(conn, type)
      caller_context = CallerContext.from_conn(conn)

      # WS-B MEDIUM-4 (legacy path): a `filter=field=value` over a field the caller
      # may not SEE turns row-selection + `count` into an equality oracle on a
      # hidden value, even though the response BODY is redacted. Reject BEFORE the
      # query so the WHERE never runs over a forbidden field — the same guard
      # /v1/data/query enforces, now closed on the legacy surface too.
      case forbidden_filter_field(filter_map, schema, caller_context) do
        nil ->
          # DRAFTS-LIST CLAMP (api-read-path-security-sweep w3) — the LIST twin
          # of the show/2 by-id clamp above. `list_documents` defaults to the
          # `:raw` perspective (content/query.ex:57 — the identity apply at :166),
          # so `drafts.` rows ARE in the result set. QueryController.index has
          # always narrowed anon reads via `perspective: AnonPerspective.resolve`
          # (query_controller.ex:66); this action passed no perspective, so the
          # LIST arm had the same latent shape the show/2 clamp closed on the
          # by-id arm. Pin an `anon_pinned?` caller to `:published` here too.
          #
          # `anon_pinned?`-SCOPED, never a blanket `:published`: read-tier draft
          # LISTING is the legacy contract (legacy_crud_test pins an admin token
          # seeing `drafts.lc-list-2`), so an unconditional clamp would break it —
          # non-anon callers keep the `:raw` default. Latent today only because
          # `pipeline :require_token` mounts Plugs.PublicRead, which 403s the one
          # anon_pinned principal that can reach this route (a public-read token)
          # two plugs upstream — so a future allowlist change cannot re-open the
          # list arm alone while the show/2 arm stays clamped.
          perspective = if AnonPerspective.anon_pinned?(conn), do: :published, else: :raw

          # THE CAP THIS ROUTE NEVER GOT. It asked `list_documents/3` for
          # `limit: 10_000` — but that function CLAMPS :limit to 1000, so the
          # request was silently answered with a 1000-row PREFIX and the
          # response then reported `count: length(documents)` = 1000 as though
          # 1000 were the total. A client with 4,000 documents of a type was
          # told, in the API's own words, that it had exactly 1000.
          #
          # WALK instead, bounded to the same @list_ceiling this route always
          # meant to serve, and SAY SO when the ceiling cut the corpus short:
          # `truncated` is the signal the old shape could not carry, and
          # `count` is now the number of documents actually in `documents`
          # (which, when `truncated` is false, IS the corpus total).
          {documents, walk} =
            Content.collect_all_documents(
              type,
              @dataset,
              [
                perspective: perspective,
                filter_map: filter_map,
                page_size: @list_page_size,
                max_pages: @list_max_pages
              ] ++ scope_opts(conn)
            )

          json(conn, %{
            type: type,
            documents: Enum.map(documents, &render_legacy_doc(&1, schema, caller_context, conn)),
            count: length(documents),
            truncated: walk == :cap
          })

        field ->
          {:error, {:forbidden_field, field}}
      end
    end
  end

  def show(conn, %{"type" => type, "id" => doc_id}) do
    cond do
      # DRAFTS-BY-ID CLAMP (api-read-path-security-sweep w2) — the guard
      # QueryController.show/2 has always carried (query_controller.ex:371),
      # absent here: this action passed the RAW id straight to get_document, so
      # a `drafts.` id was fetchable by any published-pinned principal. Latent
      # today only because `pipeline :require_token` mounts Plugs.PublicRead,
      # which 403s the one anon_pinned principal that can reach this route (a
      # public-read token) two plugs upstream — NOT RequireToken, which accepts
      # any verified token (require_token.ex only 403s a share-token off its
      # surface). Defense in depth, so a future mount/allowlist change cannot
      # re-open a drafts read here. Rejected as not-found BEFORE get_document,
      # the same 404 the action already returns for a missing id.
      #
      # `anon_pinned?`-SCOPED, never a blanket prefix block: read-tier draft
      # access by id IS the legacy contract (legacy_crud_test pins a 200 on
      # `drafts.lc-show-1` for an admin/read/write token), and a bare
      # String.starts_with? guard would break it.
      AnonPerspective.anon_pinned?(conn) and String.starts_with?(doc_id, "drafts.") ->
        {:error, :not_found}

      true ->
        with {:ok, doc} <- Content.get_document(doc_id, type, @dataset, scope_opts(conn)) do
          json(
            conn,
            render_legacy_doc(doc, fetch_schema(conn, type), CallerContext.from_conn(conn), conn)
          )
        end
    end
  end

  def create(conn, %{"type" => type} = params) do
    attrs = Map.drop(params, ["type"])

    # Map legacy format to internal format
    doc_id = Map.get(attrs, "id") || Map.get(attrs, "doc_id")

    # NON-BINARY ID GUARD (task-0fba128e04ab8aee). `POST /api/documents/:type`
    # has NO `:id` path segment, so "id"/"doc_id" are caller-controlled query
    # params with nothing to override them — and `Plug.Conn.Query` parses
    # `?id[]=a` to a LIST and `?id[k]=v` to a MAP, both TRUTHY, so the `||`
    # above picks them up. The value then rode three frames down:
    # `Content.upsert_document/4` does `raw_id && DraftId.draft_id(raw_id)`
    # (content/writer.ex), and `DraftId.draft_id/1` calls
    # `String.starts_with?(["a"], "drafts.")` — every clause of which guards
    # `is_binary/1` on its first argument. FunctionClauseError AFTER dispatch,
    # i.e. a 500 reachable by any holder of a write-tier token (the bar is a
    # disposable 48h playground token: `["read", "write", "publish"]`). `action_fallback`
    # maps RETURNED `{:error, _}` tuples, never a raise, so nothing downstream
    # could have caught it. `?doc_id[]=a` / `?doc_id[k]=v` take the same path.
    #
    # Refuse at the door with the canonical 400 envelope rather than coercing
    # to nil through `bin/1` (the read-side seam this module already uses for
    # `filter`): on a WRITE, silently collapsing a supplied id to "absent"
    # would persist the document under a server-chosen id while the caller
    # believes it named one — a fail-open the read path cannot produce.
    if non_binary_id?(doc_id) do
      ErrorResponse.emit(conn, {:error, :malformed}, @non_binary_id_message)
    else
      do_create(conn, type, attrs, doc_id)
    end
  end

  defp non_binary_id?(nil), do: false
  defp non_binary_id?(value) when is_binary(value), do: false
  defp non_binary_id?(_value), do: true

  # THE CREATE-FAMILY FORK FENCE, SECOND DOOR (task-f0de48637a21d3dc).
  # `Content.upsert_document/4` does `raw_id && DraftId.draft_id(raw_id)`
  # (content/writer.ex) — always draft-prefixed, no published-first resolution,
  # no `land_patch` publish leg — and this controller does NOT go through
  # `Content.apply_mutations/3`, so none of the task claim guards that live in
  # `Content.Mutations` are on this path at all. `POST /api/documents/task?id=<an
  # existing published task id>` therefore forks the same `drafts.<id>` twin the
  # mutate create family forks, on a route that takes the id from a QUERY PARAM.
  # Same fence, same predicate, same error family: refuse when the published row
  # carries a live claim, otherwise land as today. The advisory half is inert
  # here (this controller never opens the `Warnings` queue with `reset/0`, and
  # `Warnings.put/3` drops silently when nobody listens) — the refusal is the
  # half that matters on this door.
  defp do_create(conn, type, attrs, doc_id) do
    opts = [source: :api] ++ scope_opts(conn)

    case Content.Mutations.ensure_create_not_forking_published_task(
           type,
           doc_id,
           @dataset,
           opts
         ) do
      :ok -> do_create_write(conn, type, attrs, doc_id, opts)
      {:error, _} = err -> err
    end
  end

  defp do_create_write(conn, type, attrs, doc_id, opts) do
    content = Map.drop(attrs, ["id", "doc_id", "title", "status", "updatedAt"])

    own_status? =
      Map.has_key?(attrs, "status") and
        Content.Writer.schema_declares_status?(type, @dataset, opts)

    internal_attrs = %{"doc_id" => doc_id, "title" => attrs["title"], "content" => content}

    internal_attrs =
      if own_status?,
        do: put_in(internal_attrs, ["content", "status"], attrs["status"]),
        else: Map.put(internal_attrs, "status", Map.get(attrs, "status", "draft"))

    with :ok <- check_authored_status(own_status?, type, internal_attrs, opts),
         {:ok, doc} <- Content.upsert_document(type, internal_attrs, @dataset, opts) do
      # Echo the created doc through the REAL caller (same redaction boundary
      # as a read), not the :internal no-redaction sentinel — uniform with the
      # mutation echo. The caller supplied this content, so redaction only
      # hides schema-default private values it never set; admins see all.
      conn
      |> put_status(:created)
      |> json(
        render_legacy_doc(doc, fetch_schema(conn, type), CallerContext.from_conn(conn), conn)
      )
    end
  end

  defp check_authored_status(false, _type, _attrs, _opts), do: :ok

  defp check_authored_status(true, type, attrs, opts) do
    base = fn ->
      if is_binary(attrs["doc_id"]) do
        {doc, _, _} = Content.fetch_doc_with_draft(type, attrs["doc_id"], @dataset, opts)
        doc
      end
    end

    ClientFieldChecks.check(type, base, attrs["content"], @dataset, opts)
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
  def delete(conn, %{"type" => type, "id" => doc_id}) do
    case Content.delete_document(doc_id, type, @dataset, [source: :api] ++ scope_opts(conn)) do
      # RECEIPT LAW (pds w39): render the row the write returned, never the
      # request. `delete_document/4` returns `{:ok, target}` — the document it
      # actually removed (content/lifecycle.ex:694) — and `rev` is the store's
      # own value, absent from the request, so an echo-of-`doc_id` revert reds.
      {:ok, deleted} ->
        json(conn, %{deleted: deleted.doc_id, type: deleted.type, rev: deleted.rev})

      # Halts + other errors fall through to action_fallback for the canonical
      # envelope (was a bare %{error: "halted", reason: reason}).
      {:error, _} = err ->
        err
    end
  end

  def schemas(conn, _params) do
    # ANON FIELD DISCLOSURE (api-read-path-security-sweep w2): this route is
    # deliberately NOT token-gated (see router.ex — public schema discovery),
    # and it echoed `fields` for EVERY schema, private ones included — the full
    # field definition of every private type to any anonymous reader (guerrilla:
    # 39 schemas, 31 of them private-declared). Filter to explicitly-public
    # schemas through the SAME predicate the query route, the anonymous search
    # allowlist and the corpus graph use, so a schema flipped to private drops
    # out of this list on the very next read — never a hardcoded public set.
    #
    # The 200 and the array shape are UNCHANGED on purpose: every external
    # consumer of this route (deploy.sh, the docker-compose healthcheck,
    # cloud/support.go) probes reachability/parse-ability, not membership.
    schemas =
      @dataset
      |> Content.list_schemas(scope_opts(conn))
      |> Enum.filter(&Schema.public_schema?/1)

    json(
      conn,
      Enum.map(schemas, fn s ->
        %{
          name: s.name,
          title: s.title,
          icon: s.icon,
          fields: s.fields
        }
      end)
    )
  end

  # WS-B MEDIUM-4 guard (legacy): the first filtered field NOT readable by this
  # caller (per schema + CallerContext), or nil when every key is allowed.
  # Mirrors QueryController.forbidden_query_field — internal/admin callers and
  # undeclared/promoted fields pass through `Envelope.rest_field_readable?/3`.
  defp forbidden_filter_field(filter_map, schema, caller_context) do
    Map.keys(filter_map)
    |> Enum.find(fn field -> not Envelope.rest_field_readable?(schema, field, caller_context) end)
  end

  # Parse legacy "field=value" filter string into a map for list_documents/3.
  # Nil/empty means "no filter" (unchanged). A non-empty string that doesn't
  # parse to a field=value pair (e.g. "price>10") used to fall through to a
  # bare `%{}` — silently returning EVERY document instead of erroring, the
  # same fail-open class query_controller.ex guards for its filter operators.
  # Fail CLOSED here too: route it through action_fallback as a 400.
  defp parse_legacy_filter(nil), do: {:ok, %{}}
  defp parse_legacy_filter(""), do: {:ok, %{}}

  defp parse_legacy_filter(s) do
    case String.split(s, "=", parts: 2) do
      [field, value] -> {:ok, %{field => value}}
      _ -> {:error, {:invalid_filter, s}}
    end
  end

  # Resolve the type's schema for field-visibility redaction, under the SAME
  # tenant scope as the read, with the GLOBAL-schema fallback. The two-step
  # lookup and its load-bearing tenancy guard live in ONE place —
  # `Content.Schema.get_schema_for_redaction/3` (@canonical
  # capability:schema-resolution-for-redaction). Nil on miss.
  defp fetch_schema(conn, type) do
    case Content.Schema.get_schema_for_redaction(type, @dataset, scope_opts(conn)) do
      {:ok, schema} -> schema
      :error -> nil
    end
  end

  # WS-B HIGH-1: this legacy surface formerly dumped raw `doc.content` into
  # `:values`, bypassing the Envelope redaction boundary. Route the content
  # through `Envelope.render/3` (the single chokepoint) so a `private` /
  # `owner_only` / `readable_by` / encrypted field is dropped for a
  # non-authorized caller, then re-nest the SURVIVING content fields under
  # `:values` to preserve the legacy wire shape. With no private fields the
  # output is byte-identical to before.
  defp render_legacy_doc(doc, schema, caller_context, conn) do
    base = %{
      id: doc.doc_id,
      title: doc.title,
      status: doc.status,
      updatedAt: doc.updated_at
    }

    visible =
      doc
      |> Envelope.render(schema, caller_context)
      |> Map.reject(fn {k, _v} -> String.starts_with?(k, "_") end)

    version = BarkparkWeb.Plugs.DocumentContract.representation(conn)
    values = Map.delete(visible, "title")
    base = Envelope.with_field_revs(base, doc, version, visible)
    if map_size(values) > 0, do: Map.put(base, :values, values), else: base
  end
end
