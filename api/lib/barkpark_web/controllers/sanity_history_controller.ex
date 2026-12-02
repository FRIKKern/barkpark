defmodule BarkparkWeb.SanityHistoryController do
  @moduledoc """
  Sanity's history API, `GET …/v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=<_rev>` or `?time=<ISO 8601>`: `{documents: [...]}`, each
  named document as it was at that revision or time. Sanity Studio's history
  view and rollback scripts read it.

  `:ids` is one id or several, comma-separated; a `drafts.` id reads the
  draft's revisions. An id with no revision there is left out. Each document is
  drawn as the GROQ API draws a raw one, redacted per field as
  `HistoryController.show/2` redacts a snapshot; a revision carries no owner,
  so an `owner_only` field drops for a non-admin.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Document, Envelope, Revision, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100

  def show(conn, %{"dataset" => dataset, "ids" => ids} = params) do
    ids = ids |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    with {:ok, point} <- point(params), :ok <- within_cap(ids) do
      opts = scope_opts(conn)
      context = CallerContext.from_conn(conn)

      documents =
        ids
        |> Enum.uniq()
        |> Enum.flat_map(&document_at(&1, point, dataset, opts, context))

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

  defp point(%{"revision" => rev}) when is_binary(rev) and rev != "", do: {:ok, {:revision, rev}}

  defp point(%{"time" => time}) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, {:time, at}}
      _ -> {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}
    end
  end

  defp point(%{"time" => time}),
    do: {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}

  defp point(_params), do: {:error, "revision", "send revision=<_rev> or time=<ISO 8601>"}

  defp within_cap(ids) when length(ids) <= @max_ids, do: :ok
  defp within_cap(_ids), do: {:error, "ids", "at most #{@max_ids} ids, comma-separated"}

  defp document_at(id, {:revision, rev}, dataset, opts, context) do
    case Revisions.get_revision_by_rev(rev, dataset, opts) do
      {:ok, %Revision{} = revision} ->
        if Revisions.on_row?(revision, id),
          do: [render(revision, id, dataset, opts, context)],
          else: []

      {:error, :not_found} ->
        []
    end
  end

  defp document_at(id, {:time, at}, dataset, opts, context) do
    case Revisions.revision_at(id, dataset, at, opts) do
      {:ok, revision} -> [render(revision, id, dataset, opts, context)]
      {:error, :not_found} -> []
    end
  end

  # The revision as a stored row, through `Envelope.render/3` (field
  # redaction), then shaped as `Groq.DocumentSource` shapes a raw document:
  # no `_draft` / `_publishedId`, and no `title` key when it is nil.
  defp render(%Revision{} = revision, id, dataset, opts, context) do
    schema =
      case Content.Schema.get_schema_for_redaction(revision.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    doc =
      %Document{
        doc_id: id,
        type: revision.type,
        rev: revision.rev,
        title: revision.title,
        content: revision.content || %{},
        inserted_at: Revisions.first_revision_at(id, dataset, opts) || revision.inserted_at,
        updated_at: revision.inserted_at
      }
      |> Envelope.render(schema, context)
      |> Map.drop(["_draft", "_publishedId"])

    if is_nil(doc["title"]), do: Map.delete(doc, "title"), else: doc
  end
end
