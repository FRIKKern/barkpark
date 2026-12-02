defmodule BarkparkWeb.HistoryDocumentsController do
  @moduledoc """
  Sanity's history read, `GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=<_rev>` or `?time=<ISO 8601>`: `{documents: [...]}`, each
  document as it was. Sanity Studio's history view and rollback scripts call it.

  `ids` is one id or several, comma-separated; a `drafts.` id reads the draft's
  revisions. An id with no such revision is left out. `revision` wins when
  both are sent; neither, or a time that is not ISO 8601, is a 400.

  Each document is shaped as the GROQ API shapes a raw one (`_id`, `_type`,
  `_rev`, `_createdAt`, `_updatedAt`, then the content) and goes through the
  same `Envelope` field redaction as `GET /v1/data/revision/:dataset/:id`. A
  revision carries no owner, so an `owner_only` field drops for a non-admin.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100

  def show(conn, %{"dataset" => dataset, "ids" => ids} = params) do
    ids = ids |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    with {:ok, at} <- point(params),
         :ok <- within_cap(ids) do
      opts = scope_opts(conn)
      caller = CallerContext.from_conn(conn)

      documents =
        for id <- Enum.uniq(ids),
            {:ok, rev, created_at} <- [Revisions.document_at(id, dataset, at, opts)],
            do: render(id, rev, created_at, dataset, opts, caller)

      json(conn, %{documents: documents})
    else
      {:error, field, message} -> malformed(conn, field, message)
    end
  end

  defp point(%{"revision" => rev}) when is_binary(rev) and rev != "", do: {:ok, {:rev, rev}}
  defp point(%{"revision" => rev}), do: {:error, "revision", bad("revision", rev)}

  defp point(%{"time" => time}) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, {:time, DateTime.add(at, 0, :microsecond)}}
      {:error, _} -> {:error, "time", bad("time", time)}
    end
  end

  defp point(%{"time" => time}), do: {:error, "time", bad("time", time)}
  defp point(_params), do: {:error, "revision", "send revision=<_rev> or time=<ISO 8601>"}

  defp bad("revision", value),
    do: "revision must be a non-empty document _rev, got: #{inspect(value)}"

  defp bad("time", value),
    do: "time must be an ISO 8601 date-time such as 2025-02-19T12:00:00Z, got: #{inspect(value)}"

  defp within_cap(ids) when length(ids) <= @max_ids, do: :ok
  defp within_cap(_ids), do: {:error, "ids", "at most #{@max_ids} ids per request"}

  defp malformed(conn, field, message) do
    BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message: message,
      details: %{fields: [field]}
    })
  end

  defp render(id, rev, created_at, dataset, opts, caller) do
    schema =
      case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    %{
      doc_id: id,
      type: rev.type,
      rev: rev.rev,
      title: rev.title,
      content: rev.content,
      inserted_at: created_at,
      updated_at: rev.inserted_at
    }
    |> Envelope.render(schema, caller)
    |> Map.drop(["_draft", "_publishedId"])
    |> then(fn doc -> if is_nil(doc["title"]), do: Map.delete(doc, "title"), else: doc end)
  end
end
