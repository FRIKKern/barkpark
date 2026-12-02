defmodule BarkparkWeb.HistoryDocumentsController do
  @moduledoc """
  Sanity's history read (docs/api-v1.md §4b):
  `GET /w/:ws/p/:proj/v{apiVersion}/data/history/:dataset/documents/:ids` with
  `?revision=<_rev>` or `?time=<ISO 8601>` answers `{documents: [...]}`, each
  document as it was at that revision or time. Sanity Studio's history view and
  rollback scripts read it.

  `ids` is comma-separated; a `drafts.` id reads the draft's revisions. An id
  with no matching revision is left out, as Sanity leaves it out.

  Each id is read through `Content.Revisions` with the request's scope opts, so
  the checks `/v1/data/history` and `/v1/data/revision` apply hold here too:
  dataset, workspace, grants and the owner rule. A document is rendered as the
  GROQ API renders a raw one (`_id`, `_type`, `_rev`, `_createdAt`,
  `_updatedAt` and the content) through `Envelope.render/3`, so a field the
  caller may not read is redacted. A stored snapshot carries no `owner_id`, so
  an `owner_only` field drops for a non-admin, as on the revision read.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Document, Envelope, Revision, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100

  def show(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    with {:ok, point} <- point(params),
         {:ok, ids} <- ids(raw_ids) do
      opts = scope_opts(conn)
      caller_context = CallerContext.from_conn(conn)

      documents =
        for id <- ids,
            {:ok, rev} <- [find(id, dataset, point, opts)],
            do: render(id, rev, dataset, opts, caller_context)

      json(conn, %{documents: documents})
    else
      {:error, fields, message} ->
        BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
          code: "malformed",
          message: message,
          details: %{fields: fields}
        })
    end
  end

  defp point(%{"revision" => _, "time" => _}),
    do: {:error, ["revision", "time"], "send revision or time, not both"}

  defp point(%{"revision" => rev}) when is_binary(rev) and rev != "", do: {:ok, {:revision, rev}}

  defp point(%{"revision" => rev}),
    do: {:error, ["revision"], "revision must be a non-empty string, got: #{inspect(rev)}"}

  defp point(%{"time" => time}) do
    case is_binary(time) && DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, {:time, at}}
      _ -> {:error, ["time"], "time must be an ISO 8601 date-time, got: #{inspect(time)}"}
    end
  end

  defp point(_params), do: {:error, ["revision", "time"], "send revision or time"}

  defp ids(raw) do
    ids =
      raw
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      ids == [] -> {:error, ["ids"], "name at least one document id"}
      length(ids) > @max_ids -> {:error, ["ids"], "name at most #{@max_ids} document ids"}
      true -> {:ok, ids}
    end
  end

  defp find(id, dataset, {:time, at}, opts), do: Revisions.get_revision_at(id, dataset, at, opts)

  # `get_revision_by_rev/3` reads a `_rev` across the dataset; the row must be
  # one of this id's twin, or the id is left out.
  defp find(id, dataset, {:revision, rev}, opts) do
    case Revisions.get_revision_by_rev(rev, dataset, opts) do
      {:ok, %Revision{} = found} -> if Revisions.twin?(found, id), do: {:ok, found}, else: :none
      _ -> :none
    end
  end

  defp render(id, rev, dataset, opts, caller_context) do
    schema =
      case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    doc =
      %Document{
        doc_id: id,
        type: rev.type,
        dataset: dataset,
        rev: rev.rev,
        title: rev.title,
        content: rev.content || %{},
        inserted_at: Revisions.first_recorded_at(rev),
        updated_at: rev.inserted_at
      }
      |> Envelope.render(schema, caller_context)
      |> Map.drop(["_draft", "_publishedId"])

    if is_nil(doc["title"]), do: Map.delete(doc, "title"), else: doc
  end
end
