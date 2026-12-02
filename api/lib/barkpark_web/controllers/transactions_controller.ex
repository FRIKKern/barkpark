defmodule BarkparkWeb.TransactionsController do
  @moduledoc """
  Sanity's transactions read, `GET …/v{apiVersion}/data/history/:dataset/transactions/:ids`:
  the named documents' revisions as NDJSON, one `{id, timestamp, author,
  documentIDs, mutations}` a line, each document rendered and redacted as the
  GROQ API renders it. Contract: docs/contracts/sanity-history.md.

  Every parameter is checked before the first byte; a bad one is a 400.
  `fromTransaction` / `toTransaction` are refused rather than ignored, so a
  caller never reads a wider window than it asked for.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Revisions}
  alias BarkparkWeb.ErrorResponse

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100
  @max_limit 1_000
  @default_limit 100
  @page 200
  @unsupported ["fromTransaction", "toTransaction"]

  def index(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    with {:ok, ids} <- parse_ids(raw_ids),
         {:ok, limit} <- parse_limit(params["limit"]),
         {:ok, from} <- parse_time(params, "fromTime"),
         {:ok, to} <- parse_time(params, "toTime"),
         :ok <- refuse_unsupported(params) do
      scope = scope_opts(conn)

      q = %{
        ids: ids,
        dataset: dataset,
        scope: scope,
        opts: [from: from, to: to, reverse: params["reverse"] == "true"] ++ scope,
        exclude_content: params["excludeContent"] == "true",
        caller_context: CallerContext.from_conn(conn)
      }

      conn
      |> put_resp_content_type("application/x-ndjson")
      |> send_chunked(200)
      |> stream_pages(q, nil, limit, %{})
    else
      {:error, field, message} ->
        ErrorResponse.emit_fields(conn, :bad_request, %{
          code: "malformed",
          message: message,
          details: %{fields: [field]}
        })
    end
  end

  defp parse_ids(raw) when is_binary(raw) do
    ids = raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      ids == [] -> {:error, "ids", "name at least one document id"}
      length(ids) > @max_ids -> {:error, "ids", "at most #{@max_ids} document ids per call"}
      true -> {:ok, Enum.uniq(ids)}
    end
  end

  defp parse_limit(nil), do: {:ok, @default_limit}

  defp parse_limit(raw) when is_binary(raw) do
    case Integer.parse(raw) do
      {n, ""} when n >= 1 and n <= @max_limit -> {:ok, n}
      _ -> {:error, "limit", "limit must be an integer from 1 to #{@max_limit}"}
    end
  end

  defp parse_limit(_), do: {:error, "limit", "limit must be an integer from 1 to #{@max_limit}"}

  defp parse_time(params, field) do
    case Map.get(params, field) do
      nil ->
        {:ok, nil}

      raw when is_binary(raw) ->
        case DateTime.from_iso8601(raw) do
          # Microsecond precision, as `revisions.inserted_at` is stored.
          {:ok, at, _offset} -> {:ok, %{at | microsecond: {elem(at.microsecond, 0), 6}}}
          _ -> bad_time(field)
        end

      _ ->
        bad_time(field)
    end
  end

  defp bad_time(field),
    do: {:error, field, "#{field} must be an ISO 8601 time, like 2026-01-31T12:00:00Z"}

  defp refuse_unsupported(params) do
    case Enum.find(@unsupported, &Map.has_key?(params, &1)) do
      nil -> :ok
      field -> {:error, field, "#{field} is not supported yet; narrow by fromTime and toTime"}
    end
  end

  defp stream_pages(conn, q, cursor, left, schemas) do
    page_opts = [limit: min(@page, left), after: cursor] ++ q.opts
    {revisions, next} = Content.transactions_page(q.ids, q.dataset, page_opts)
    {lines, schemas} = Enum.map_reduce(revisions, schemas, &line(&1, q, &2))
    left = left - length(revisions)

    case chunk(conn, lines) do
      {:ok, conn} when next != nil and left > 0 -> stream_pages(conn, q, next, left, schemas)
      {:ok, conn} -> conn
      # The client hung up; the 200 is already on the wire.
      {:error, _reason} -> conn
    end
  end

  defp line(rev, q, schemas) do
    id = if Revisions.draft_revision?(rev), do: Content.draft_id(rev.doc_id), else: rev.doc_id

    base = %{
      "id" => rev.rev || rev.id,
      "timestamp" => DateTime.to_iso8601(rev.inserted_at),
      "author" => rev.actor_id || rev.actor_user_id,
      "documentIDs" => [id]
    }

    {entry, schemas} =
      if q.exclude_content do
        {base, schemas}
      else
        {schema, schemas} = schema_for(rev.type, q, schemas)
        {Map.put(base, "mutations", [mutation(rev, id, schema, q.caller_context)]), schemas}
      end

    {[Jason.encode!(entry), "\n"], schemas}
  end

  defp mutation(%{action: action}, id, _schema, _ctx) when action in ["delete", "discardDraft"],
    do: %{"delete" => %{"id" => id}}

  defp mutation(rev, id, schema, ctx) do
    doc = %{
      doc_id: id,
      type: rev.type,
      rev: rev.rev,
      title: rev.title,
      content: rev.content,
      inserted_at: rev.inserted_at,
      updated_at: rev.inserted_at
    }

    # A revision does not record when its document was created.
    %{"createOrReplace" => doc |> Envelope.render(schema, ctx) |> Map.delete("_createdAt")}
  end

  defp schema_for(type, q, schemas) do
    case schemas do
      %{^type => schema} ->
        {schema, schemas}

      _ ->
        schema =
          case Content.Schema.get_schema_for_redaction(type, q.dataset, q.scope) do
            {:ok, s} -> s
            _ -> nil
          end

        {schema, Map.put(schemas, type, schema)}
    end
  end
end
