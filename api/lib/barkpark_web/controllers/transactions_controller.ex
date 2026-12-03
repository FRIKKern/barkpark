defmodule BarkparkWeb.TransactionsController do
  @moduledoc """
  Sanity's transactions call,
  `GET …/v{apiVersion}/data/history/:dataset/transactions/:ids`: one NDJSON
  line per revision of the named documents, `{id, timestamp, author,
  documentIDs, mutations}`. Scope and owner rule are
  `Content.Revisions.list_transactions/3`'s; each snapshot is redacted for the
  caller as `HistoryController.show/2` redacts a revision, then shaped as the
  GROQ API renders a document.

  The route sits below `/v1/data/history/:dataset/:type/:doc_id`, so `/v1/…`
  keeps meaning history by type; a Sanity client sends a dated version.
  Bounds: at most 100 ids, `limit` 1 to 1,000 (default 100), revisions read
  200 at a time and written as they are read.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Revisions}
  alias BarkparkWeb.ErrorResponse

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100
  @max_limit 1_000
  @page 200

  def index(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    opts = scope_opts(conn)

    with {:ok, ids} <- parse_ids(raw_ids),
         {:ok, limit} <- parse_limit(params["limit"]),
         {:ok, from} <- parse_time(params, "fromTime"),
         {:ok, to} <- parse_time(params, "toTime"),
         {:ok, from} <- tx_bound(params, "fromTransaction", from, ids, dataset, opts),
         {:ok, to} <- tx_bound(params, "toTransaction", to, ids, dataset, opts) do
      window = [from: from, to: to, reverse: params["reverse"] == "true"] ++ opts

      shape = %{
        dataset: dataset,
        opts: opts,
        ctx: CallerContext.from_conn(conn),
        content?: params["excludeContent"] != "true"
      }

      conn
      |> put_resp_content_type("application/x-ndjson")
      |> send_chunked(200)
      |> write_pages(ids, window, limit, nil, shape, %{})
    else
      {:error, field, message} ->
        ErrorResponse.emit_custom(conn, :bad_request, "malformed", message, %{field: field})
    end
  end

  defp write_pages(conn, _ids, _window, 0, _cursor, _shape, _schemas), do: conn

  defp write_pages(conn, ids, window, left, cursor, shape, schemas) do
    page_opts = [limit: min(left, @page), after: cursor] ++ window
    {rows, next} = Revisions.list_transactions(ids, shape.dataset, page_opts)
    schemas = Enum.reduce(rows, schemas, &put_schema(&1.type, &2, shape))
    lines = Enum.map(rows, &[Jason.encode_to_iodata!(line(&1, schemas, shape)), ?\n])

    case chunk_lines(conn, lines) do
      {:ok, conn} when next != nil ->
        write_pages(conn, ids, window, left - length(rows), next, shape, schemas)

      {:ok, conn} ->
        conn

      {:error, _closed} ->
        conn
    end
  end

  defp chunk_lines(conn, []), do: {:ok, conn}
  defp chunk_lines(conn, lines), do: chunk(conn, lines)

  defp put_schema(type, schemas, shape) do
    Map.put_new_lazy(schemas, type, fn ->
      case Content.Schema.get_schema_for_redaction(type, shape.dataset, shape.opts) do
        {:ok, schema} -> schema
        _ -> nil
      end
    end)
  end

  defp line(rev, schemas, shape) do
    id = if rev.status == "published", do: rev.doc_id, else: Content.draft_id(rev.doc_id)

    base = %{
      id: rev.rev,
      timestamp: DateTime.to_iso8601(rev.inserted_at),
      author: rev.actor_id || rev.actor_user_id,
      documentIDs: [id]
    }

    if shape.content?,
      do: Map.put(base, :mutations, [mutation(rev, id, schemas[rev.type], shape.ctx)]),
      else: base
  end

  defp mutation(%{action: action}, id, _schema, _ctx) when action in ["delete", "discardDraft"],
    do: %{delete: %{id: id}}

  # A revision knows neither its document's owner (so an `owner_only` field
  # drops for a non-admin, as on `/v1/data/revision`) nor its `_createdAt`.
  defp mutation(rev, id, schema, ctx) do
    snapshot = %{
      doc_id: id,
      type: rev.type,
      title: rev.title,
      content: rev.content,
      rev: rev.rev,
      inserted_at: rev.inserted_at,
      updated_at: rev.inserted_at
    }

    doc =
      snapshot
      |> Envelope.render(schema, ctx)
      |> Map.drop(["_draft", "_publishedId", "_createdAt"])
      |> Map.reject(fn {k, v} -> k == "title" and is_nil(v) end)

    %{createOrReplace: doc}
  end

  defp parse_ids(raw) do
    ids = raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      ids == [] -> {:error, "ids", "name at least one document id"}
      length(ids) > @max_ids -> {:error, "ids", "at most #{@max_ids} document ids per call"}
      true -> {:ok, Enum.uniq(ids)}
    end
  end

  defp parse_limit(nil), do: {:ok, 100}

  defp parse_limit(raw) do
    case is_binary(raw) && Integer.parse(raw) do
      {n, ""} when n in 1..@max_limit -> {:ok, n}
      _ -> {:error, "limit", "limit must be an integer from 1 to #{@max_limit}"}
    end
  end

  defp parse_time(params, field) do
    with raw when is_binary(raw) <- params[field],
         {:ok, t, _offset} <- DateTime.from_iso8601(raw) do
      {:ok, %{t | microsecond: {elem(t.microsecond, 0), 6}}}
    else
      nil -> {:ok, nil}
      _ -> {:error, field, "#{field} must be an ISO 8601 time, e.g. 2026-01-31T12:00:00Z"}
    end
  end

  # fromTransaction / toTransaction name a revision of these documents; its
  # time is the bound (inclusive), tightening any fromTime / toTime.
  defp tx_bound(params, field, bound, ids, dataset, opts) do
    lookup = fn tx -> Revisions.list_transactions(ids, dataset, [rev: tx, limit: 1] ++ opts) end

    with tx when is_binary(tx) and tx != "" <- params[field],
         {[rev | _], _} <- lookup.(tx) do
      {:ok, tighter(field, bound, rev.inserted_at)}
    else
      nil -> {:ok, bound}
      _ -> {:error, field, "#{field} names no transaction of these documents"}
    end
  end

  defp tighter(_field, nil, t), do: t
  defp tighter("fromTransaction", b, t), do: Enum.max([b, t], DateTime)
  defp tighter("toTransaction", b, t), do: Enum.min([b, t], DateTime)
end
