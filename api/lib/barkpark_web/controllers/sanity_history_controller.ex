defmodule BarkparkWeb.SanityHistoryController do
  @moduledoc """
  Sanity's history API: `GET /v<apiVersion>/data/history/:dataset/documents/:ids`
  with `?revision=<_rev>` or `?time=<ISO 8601>` answers `{documents: [...]}`,
  each document as it was then. Studio's history view and rollback scripts
  read it.

  Read from `Content.Revisions` with the scope opts `/v1/data/revision` passes,
  on the same pipeline, and redacted through `Envelope` for the caller as that
  read is. Each document is shaped as the GROQ API's raw perspective shapes a
  stored one: `_id`, `_type`, `_rev`, `_createdAt`, `_updatedAt` and the
  content. `ids` is comma-separated; a `drafts.` id reads the draft's history.
  An id with no revision there is left out.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Revision, Revisions}
  alias BarkparkWeb.ErrorResponse

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # Each id costs a few indexed reads; a request names at most this many.
  @max_ids 100

  def documents(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    ids = split_ids(raw_ids)

    case at(params) do
      {:ok, _at} when length(ids) > @max_ids ->
        malformed(conn, "ids", "name at most #{@max_ids} ids, got #{length(ids)}")

      {:ok, at} ->
        opts = scope_opts(conn)
        ctx = CallerContext.from_conn(conn)

        docs =
          for id <- ids,
              {:ok, rev} <- [find(at, id, dataset, opts)],
              do: render(rev, id, dataset, opts, ctx)

        json(conn, %{documents: docs})

      {:error, field, message} ->
        malformed(conn, field, message)
    end
  end

  defp split_ids(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp at(%{"revision" => _, "time" => _}),
    do: {:error, "time", "send revision or time, not both"}

  defp at(%{"revision" => rev}) when is_binary(rev) and rev != "", do: {:ok, {:revision, rev}}

  defp at(%{"time" => time}) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, dt, _offset} -> {:ok, {:time, dt}}
      {:error, _} -> {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}
    end
  end

  defp at(%{"time" => time}),
    do: {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}

  defp at(_params),
    do: {:error, "revision", "send revision=<_rev> or time=<ISO 8601 date-time>"}

  # A `_rev` names one write of one row: it answers only for the id it was
  # written to, the published row or its `drafts.` twin.
  defp find({:revision, rev}, id, dataset, opts) do
    with {:ok, %Revision{} = found} <- Revisions.get_revision_by_rev(rev, dataset, opts),
         true <- found.doc_id == Content.published_id(id),
         draft_row? = found.status != "published",
         true <- draft_row? == Content.draft?(id) do
      {:ok, found}
    else
      _ -> :none
    end
  end

  defp find({:time, at}, id, dataset, opts), do: Revisions.revision_at(id, dataset, at, opts)

  defp render(rev, id, dataset, opts, ctx) do
    schema =
      case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    # A revision carries no `owner_id`, so an `owner_only` field drops for a
    # non-admin, as on `/v1/data/revision`: fail closed.
    %{
      doc_id: id,
      type: rev.type,
      rev: rev.rev,
      title: rev.title,
      content: rev.content || %{},
      inserted_at: Revisions.first_written_at(id, rev, dataset, opts),
      updated_at: rev.inserted_at
    }
    |> Envelope.render(schema, ctx)
    |> Map.drop(["_draft", "_publishedId"])
    |> then(&if(is_nil(&1["title"]), do: Map.delete(&1, "title"), else: &1))
  end

  defp malformed(conn, field, message) do
    ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message: message,
      details: %{fields: [field]}
    })
  end
end
