defmodule BarkparkWeb.HistoryController do
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Errors, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # [loop-low-history-offset-retention] `?offset=` — history beyond page one.
  #
  # The endpoint accepted only `limit` (max 200), so a document with a long
  # trail had no surfaced path to its OLDER revisions at all: the 201st was
  # unreachable through the API, however the caller asked. `restore` could
  # still bring such a revision back — if you already knew its UUID, which
  # only this listing publishes. Evidence that existed and could not be found.
  #
  # OFFSET (not a cursor) because the ordering key is now total
  # (`{inserted_at, id}` — see `Content.Revisions.list_revisions/4`), so a page
  # boundary cannot duplicate or skip a row, and callers already hold `limit`.
  #
  # `has_more` is derived by asking for ONE row past the page and dropping it,
  # never by a second COUNT query: the count would be a separate snapshot and
  # could disagree with the page it describes.
  def index(conn, params) do
    # Owner ruling #53 (2026-10-03): a non-integer `?limit` / `?offset` is a 400
    # naming the parameter. It used to read as the default page (limit 50,
    # offset 0), so a typo looked like it had worked. Out-of-range integers are
    # still clamped by `parse_int/2` / `parse_offset/1` below.
    case BarkparkWeb.StrictReadParams.malformed_int(params, ["limit", "offset"]) do
      nil when is_map_key(params, "sinceRev") -> revisions_since(conn, params)
      nil -> list_revisions(conn, params)
      bad -> BarkparkWeb.StrictReadParams.refuse_int(conn, bad)
    end
  end

  # `?sinceRev=<_rev or revision id>` — the per-paper history pull of offline
  # sync (barkpark#36447, barkdown#7). An additive mode of this route: without
  # the parameter nothing above changes. With it, the revisions AFTER that
  # point come back OLDEST first, each with its content redacted as `show/2`
  # redacts one, so a client can replay what it missed in order. Like
  # `GET revision/:id`, it takes a `_rev` hash or a revision id;
  # `next_since_rev` (with `has_more`) is the last row's revision id, exact
  # even when a delete or publish snapshot repeats a `_rev`.
  #
  # 404 for a document the caller cannot see in its scope — an unknown id,
  # another tenant's, out of grant, another owner's — the same answer for
  # each, so the miss is no existence oracle. A visible document whose history
  # does not hold the rev is a 404 naming `sinceRev`, so the client knows to
  # resync the paper rather than give up on it. The token, workspace and
  # dataset-binding refusals stay the pipeline's, unchanged.
  defp revisions_since(conn, %{"sinceRev" => rev} = params)
       when not is_binary(rev) or rev == "" or is_map_key(params, "offset") do
    BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message:
        if(is_map_key(params, "offset"),
          do: "send sinceRev or offset, not both",
          else: "sinceRev must be a non-empty rev string, got: #{inspect(rev)}"
        ),
      details: %{fields: ["sinceRev"]}
    })
  end

  defp revisions_since(conn, %{"dataset" => dataset, "type" => type, "doc_id" => doc_id} = params) do
    limit = parse_int(params["limit"], 50)
    rev = params["sinceRev"]
    opts = scope_opts(conn)

    case Content.revisions_since(doc_id, type, dataset, rev, [limit: limit + 1] ++ opts) do
      {:ok, fetched} ->
        schema =
          case Content.Schema.get_schema_for_redaction(type, dataset, opts) do
            {:ok, s} -> s
            _ -> nil
          end

        caller_context = CallerContext.from_conn(conn)
        page = Enum.take(fetched, limit)
        has_more = length(fetched) > limit

        revisions =
          page
          |> Barkpark.Accounts.Privacy.redact_actor_labels()
          |> Enum.map(&render_revision_full(&1, schema, caller_context))

        json(conn, %{
          revisions: revisions,
          count: length(revisions),
          limit: limit,
          since_rev: rev,
          has_more: has_more,
          next_since_rev: if(has_more, do: List.last(page).id)
        })

      {:error, :not_found} ->
        not_found(conn, "document not found")

      {:error, :rev_not_found} ->
        BarkparkWeb.ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "rev #{inspect(rev)} is not in this document's history",
          %{parameter: "sinceRev", received: rev},
          "Read the document and its full history again, then resume from its current _rev."
        )
    end
  end

  defp list_revisions(conn, %{"dataset" => dataset, "type" => type, "doc_id" => doc_id} = params) do
    limit = parse_int(params["limit"], 50)
    offset = parse_offset(params["offset"])

    fetched =
      Content.list_revisions(
        doc_id,
        type,
        dataset,
        [limit: limit + 1, offset: offset] ++ scope_opts(conn)
      )

    has_more = length(fetched) > limit
    # An erased user's stamped email is never served (Accounts.Privacy).
    revisions =
      fetched
      |> Enum.take(limit)
      |> Barkpark.Accounts.Privacy.redact_actor_labels()
      |> Enum.map(&render_revision/1)

    json(conn, %{
      revisions: revisions,
      count: length(revisions),
      limit: limit,
      offset: offset,
      has_more: has_more,
      # The continuation, minted from the SAME `has_more` that promises it
      # (task-de4df581f611d49a): the `?offset=` that reads the next page, or
      # nil on the last one. Before this the caller had to compute it, and
      # the pagination guard could not tell "signals more" from "can reach it".
      next_offset: if(has_more, do: offset + length(revisions))
    })
  end

  def show(conn, %{"dataset" => dataset, "id" => id}) do
    with {:ok, rev} <- resolve_revision(id, dataset, scope_opts(conn)) do
      # WS-B (revision-detail leak): the stored snapshot `rev.content` is raw
      # plaintext — a non-encrypted `private` / `owner_only` / `readable_by`
      # field lives there in the clear. Route it through the Envelope redaction
      # boundary (the same chokepoint the sibling `restore/2` uses) so a
      # non-authorized token receives the redacted snapshot, never the raw dump.
      schema =
        case Content.Schema.get_schema_for_redaction(rev.type, dataset, scope_opts(conn)) do
          {:ok, s} -> s
          _ -> nil
        end

      caller_context = CallerContext.from_conn(conn)
      [rev] = Barkpark.Accounts.Privacy.redact_actor_labels([rev])
      json(conn, %{revision: render_revision_full(rev, schema, caller_context)})
    else
      {:error, :invalid_uuid} -> not_found(conn, "revision not found")
      {:error, :not_found} -> not_found(conn, "revision not found")
    end
  end

  @max_history_ids 100

  # Sanity's history API, `GET /v{apiVersion}/data/history/:dataset/documents/:ids`
  # with `?revision=<rev>` or `?time=<ISO 8601>`: `{documents: [...]}`, each the
  # document as it was, shaped as the GROQ API shapes a raw document and
  # redacted as `show/2` redacts a revision. An id with no revision there is
  # left out. The lookups are `Content.Revisions.document_at_rev/4` and
  # `document_at_time/4`.
  def documents(conn, %{"dataset" => dataset, "ids" => ids} = params) do
    with {:ok, ids} <- history_ids(ids),
         {:ok, point} <- history_point(params) do
      opts = scope_opts(conn)
      caller_context = CallerContext.from_conn(conn)

      documents =
        for id <- ids,
            {:ok, rev, created_at} <- [document_at(id, point, dataset, opts)],
            do: render_history_document(id, rev, created_at, dataset, opts, caller_context)

      json(conn, %{documents: documents})
    else
      {:error, field, message} ->
        BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
          code: "malformed",
          message: message,
          details: %{fields: [field]}
        })
    end
  end

  defp history_ids(raw) do
    ids =
      raw
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      ids == [] ->
        {:error, "ids", "name at least one document id"}

      length(ids) > @max_history_ids ->
        {:error, "ids", "name at most #{@max_history_ids} document ids"}

      true ->
        {:ok, ids}
    end
  end

  defp history_point(params) do
    case {params["revision"], params["time"]} do
      {rev, nil} when is_binary(rev) and rev != "" ->
        {:ok, {:revision, rev}}

      {nil, time} when is_binary(time) ->
        case DateTime.from_iso8601(time) do
          {:ok, at, _offset} -> {:ok, {:time, at}}
          _ -> {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}
        end

      {nil, nil} ->
        {:error, "revision", "send revision or time"}

      {rev, nil} ->
        {:error, "revision", "revision must be a non-empty string, got: #{inspect(rev)}"}

      {nil, time} ->
        {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}

      _ ->
        {:error, "revision", "send revision or time, not both"}
    end
  end

  defp document_at(id, {:revision, rev}, dataset, opts),
    do: Revisions.document_at_rev(id, rev, dataset, opts)

  defp document_at(id, {:time, at}, dataset, opts),
    do: Revisions.document_at_time(id, at, dataset, opts)

  # As `Groq.DocumentSource` shapes a row: the envelope, without Barkpark's
  # `_draft` / `_publishedId`, and without a `title` the document never had. A
  # revision carries no owner, so an `owner_only` field drops for a non-admin.
  defp render_history_document(id, rev, created_at, dataset, opts, caller_context) do
    schema =
      case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    doc = %{
      doc_id: id,
      type: rev.type,
      rev: rev.rev,
      title: rev.title,
      dataset: rev.dataset,
      dataset_id: rev.dataset_id,
      workspace_id: rev.workspace_id,
      project_id: rev.project_id,
      content: rev.content || %{},
      inserted_at: created_at,
      updated_at: rev.inserted_at
    }

    rendered =
      doc |> Envelope.render(schema, caller_context) |> Map.drop(["_draft", "_publishedId"])

    if is_nil(rendered["title"]), do: Map.delete(rendered, "title"), else: rendered
  end

  # The state the caller asked against, optional (task-e89ff0279fb83fc6):
  # `ifRevisionID` ("I saw this rev", named like a `/v1` mutate patch's field)
  # or `ifAbsent: true` ("I saw no document"). A restore naming a state the
  # document has moved on from is refused 412 `precondition_failed` and writes
  # nothing; `Content.restore_revision/4` holds the compare. `ifRevisionID` must
  # be a non-empty string and `ifAbsent` exactly `true`; any other value of a sent
  # field (null included), or both fields at once, is a 400 `malformed` and writes
  # nothing. A field not sent is no guard.
  def restore(conn, %{"dataset" => dataset, "id" => id} = params) do
    case restore_fence(params) do
      {:ok, fence} -> restore_with(conn, dataset, id, params, fence)
      {:error, message} -> malformed_fence(conn, message)
    end
  end

  defp restore_with(conn, dataset, id, params, fence) do
    type = get_type(conn, params)
    opts = [source: :api] ++ scope_opts(conn) ++ fence

    with :ok <- validate_uuid(id),
         {:ok, doc} <- Content.restore_revision(id, type, dataset, opts) do
      schema =
        case Content.Schema.get_schema_for_redaction(type, dataset, scope_opts(conn)) do
          {:ok, s} -> s
          _ -> nil
        end

      json(conn, %{
        restored: true,
        document: Envelope.render(doc, schema, CallerContext.from_conn(conn))
      })
    else
      {:error, :invalid_uuid} ->
        not_found(conn, "revision not found")

      {:error, :not_found} ->
        not_found(conn, "revision not found")

      {:error, :conflict} = conflict ->
        restore_error(conn, conflict)

      {:error, %Ecto.Changeset{}} = error ->
        restore_error(conn, error)

      {:error, {reason, _details}} = error when reason in [:rev_mismatch, :halted] ->
        restore_error(conn, error)
    end
  end

  defp restore_error(conn, error) do
    env = Errors.to_envelope(error, conn)

    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end

  defp get_type(_conn, params), do: params["type"]

  defp restore_fence(params) do
    case {Map.fetch(params, "ifRevisionID"), Map.fetch(params, "ifAbsent")} do
      {:error, :error} ->
        {:ok, []}

      {{:ok, _}, {:ok, _}} ->
        {:error, "send ifRevisionID or ifAbsent, not both"}

      {{:ok, rev}, :error} when is_binary(rev) and rev != "" ->
        {:ok, [if_rev: rev]}

      {{:ok, rev}, :error} ->
        {:error, "ifRevisionID must be a non-empty string, got: #{inspect(rev)}"}

      {:error, {:ok, true}} ->
        {:ok, [if_absent: true]}

      {:error, {:ok, other}} ->
        {:error, "ifAbsent must be true, got: #{inspect(other)}"}
    end
  end

  defp malformed_fence(conn, message) do
    BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message: message,
      details: %{fields: ["ifRevisionID", "ifAbsent"]}
    })
  end

  @uuid_regex ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
  defp validate_uuid(id) when is_binary(id) do
    if Regex.match?(@uuid_regex, id), do: :ok, else: {:error, :invalid_uuid}
  end

  # [rev-hash-has-no-read] `GET /v1/data/revision/:dataset/:id` accepts EITHER a
  # revision UUID or a document `_rev` hash. The envelope publishes `"_rev"` on
  # every read and acceptance criteria cite it, but the hash previously resolved
  # to nothing: this path 404'd every non-UUID before it ever reached a lookup.
  #
  # Surfacing it HERE — rather than on a new route — is deliberate: the read is
  # already reachable, already token-gated, and already carries the dataset /
  # workspace / grant scoping, so an existing CLI verb starts resolving `_rev`
  # with no new surface to secure. The two id shapes are disjoint (a `_rev` hash
  # is not UUID-shaped), so a UUID caller's behaviour is byte-identical.
  #
  # `get_revision_by_rev/3` applies the SAME scope clauses as `get_revision/3`,
  # so this is a new key on the existing read, never a wider one.
  defp resolve_revision(id, dataset, opts) do
    case validate_uuid(id) do
      :ok -> Content.get_revision(id, dataset, opts)
      {:error, :invalid_uuid} -> Content.get_revision_by_rev(id, dataset, opts)
    end
  end

  defp not_found(conn, message) do
    env =
      {:error, :not_found}
      |> Errors.to_envelope(conn)
      |> Map.put(:message, message)

    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end

  defp render_revision(rev) do
    %{
      id: rev.id,
      action: rev.action,
      # [rev-hash-has-no-read] The document `_rev` this entry captured — the
      # same hash the envelope publishes. Surfacing it in the LISTING is what
      # lets a seal citing a `_rev` be matched to its history entry by eye;
      # without it a caller holding a hash had nothing to compare against.
      # NULL on history written before the column existed.
      rev: rev.rev,
      actor_user_id: rev.actor_user_id,
      # Edit-on-the-link slice 4: WHO, with the kind that makes the id
      # readable. NULL on history written before the columns existed.
      actor_kind: rev.actor_kind,
      actor_id: rev.actor_id,
      actor_label: rev.actor_label,
      title: rev.title,
      status: rev.status,
      timestamp: rev.inserted_at
    }
  end

  defp render_revision_full(rev, schema, caller_context) do
    %{
      id: rev.id,
      doc_id: rev.doc_id,
      type: rev.type,
      dataset: rev.dataset,
      action: rev.action,
      rev: rev.rev,
      actor_user_id: rev.actor_user_id,
      actor_kind: rev.actor_kind,
      actor_id: rev.actor_id,
      actor_label: rev.actor_label,
      title: rev.title,
      status: rev.status,
      # `owner_id` is unknown for a stored snapshot (revisions carry none), so an
      # `owner_only` field conservatively drops for non-admins — fail closed.
      content: Envelope.redact_content(rev, schema, caller_context),
      timestamp: rev.inserted_at
    }
  end

  # Offset has no upper clamp (the page it lands on is bounded by `limit`) and
  # a floor of 0. A negative integer reads as 0 — the first page — rather than
  # inverting the window. A non-numeric or list-shaped param never gets here:
  # `index/2` refuses it with a 400 first; the fallbacks stay as defence.
  defp parse_offset(nil), do: 0

  defp parse_offset(val) when is_binary(val) do
    case Integer.parse(val) do
      {n, _} -> max(n, 0)
      :error -> 0
    end
  end

  defp parse_offset(val) when is_integer(val), do: max(val, 0)
  defp parse_offset(_), do: 0

  defp parse_int(nil, default), do: default

  defp parse_int(val, default) when is_binary(val) do
    case Integer.parse(val) do
      {n, _} -> min(max(n, 1), 200)
      :error -> default
    end
  end

  defp parse_int(val, _default) when is_integer(val), do: min(max(val, 1), 200)

  # Catch-all: a list param (`?limit[]=1` → Plug parses to `["1"]`) or any other
  # non-scalar falls back to the default instead of raising FunctionClauseError → 500.
  defp parse_int(_, default), do: default
end
