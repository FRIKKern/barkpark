defmodule BarkparkWeb.HistoryDocumentsController do
  @moduledoc """
  Sanity's history document read (docs/api-v1.md §4b):
  `GET /v{apiVersion}/data/history/:dataset/documents/:ids` with `?revision=<rev>`
  or `?time=<ISO 8601>` answers `{documents: [...]}`, each document as it was
  then, rendered as the GROQ API renders a raw document. Sanity Studio's
  history view and rollback scripts read it.

  `ids` is comma-separated; an id with no revision there is left out. The read
  checks are the history listing's: the conn's scope opts (workspace, project,
  dataset, grants) and the owner rule, in `Content.Revisions.revision_at/4`.
  Fields the caller may not read are redacted by `Envelope.render/3`; a stored
  snapshot carries no owner, so an `owner_only` field drops for non-admins.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Document, Envelope, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  def show(conn, %{"dataset" => dataset, "ids" => raw_ids} = params) do
    case selector(params) do
      {:ok, at} -> json(conn, %{documents: documents(conn, dataset, split_ids(raw_ids), at)})
      {:error, message} -> malformed(conn, message)
    end
  end

  defp selector(%{"revision" => _, "time" => _}), do: {:error, "send revision or time, not both"}

  defp selector(%{"revision" => rev}) when is_binary(rev) and rev != "", do: {:ok, {:rev, rev}}

  defp selector(%{"revision" => rev}),
    do: {:error, "revision must be a non-empty string, got: #{inspect(rev)}"}

  defp selector(%{"time" => time}) do
    with true <- is_binary(time),
         {:ok, at, _offset} <- DateTime.from_iso8601(time) do
      {:ok, {:time, at}}
    else
      _ -> {:error, "time must be an ISO 8601 date-time with an offset, got: #{inspect(time)}"}
    end
  end

  defp selector(_params), do: {:error, "send revision or time"}

  defp split_ids(raw_ids) do
    raw_ids
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp documents(conn, dataset, ids, at) do
    opts = scope_opts(conn)
    caller_context = CallerContext.from_conn(conn)

    for id <- ids,
        {:ok, rev, created_at} <- [Revisions.revision_at(id, dataset, at, opts)] do
      schema =
        case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
          {:ok, s} -> s
          _ -> nil
        end

      %Document{
        doc_id: id,
        type: rev.type,
        rev: rev.rev,
        title: rev.title,
        content: rev.content || %{},
        inserted_at: created_at,
        updated_at: rev.inserted_at
      }
      |> Envelope.render(schema, caller_context)
    end
  end

  defp malformed(conn, message) do
    BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message: message,
      details: %{fields: ["revision", "time"]}
    })
  end
end
