defmodule BarkparkWeb.HistoryDocumentsController do
  @moduledoc """
  Sanity's history read, `?revision=` or `?time=` → `{documents: [...]}` as
  they were: docs/contracts/sanity-history.md. Scope, grants, owner rule and
  field redaction as on `/v1/data/revision`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Revisions}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  # Each id costs two reads; a request naming more is refused, not truncated.
  @max_ids 100

  def show(conn, %{"dataset" => dataset, "ids" => ids} = params) do
    with {:ok, ids} <- parse_ids(ids),
         {:ok, at} <- parse_point(params) do
      opts = scope_opts(conn)
      caller = CallerContext.from_conn(conn)

      documents =
        ids
        |> Enum.flat_map(&document_at(&1, at, dataset, opts))
        |> Enum.map(fn {id, rev} -> render(id, rev, dataset, opts, caller) end)

      json(conn, %{documents: documents})
    else
      {:error, field, message} -> malformed(conn, field, message)
    end
  end

  defp document_at(id, {:revision, rev}, dataset, opts),
    do: found(id, Revisions.document_revision(id, rev, dataset, opts))

  defp document_at(id, {:time, at}, dataset, opts),
    do: found(id, Revisions.revision_at(id, at, dataset, opts))

  defp found(id, {:ok, rev}), do: [{id, rev}]
  defp found(_id, _), do: []

  defp render(id, rev, dataset, opts, caller) do
    schema =
      case Content.Schema.get_schema_for_redaction(rev.type, dataset, opts) do
        {:ok, s} -> s
        _ -> nil
      end

    # No `owner_id` on a revision: an `owner_only` field drops for a non-admin.
    %{
      doc_id: id,
      type: rev.type,
      rev: rev.rev,
      title: rev.title,
      content: rev.content || %{},
      inserted_at: Revisions.first_recorded_at(id, dataset, opts) || rev.inserted_at,
      updated_at: rev.inserted_at
    }
    |> Envelope.render(schema, caller)
    |> to_sanity()
  end

  # As the GROQ read shapes a stored document (`Groq.DocumentSource`): Sanity
  # has no `_draft` / `_publishedId`, and no `title` key when there is none.
  defp to_sanity(doc) do
    doc = Map.drop(doc, ["_draft", "_publishedId"])
    if is_nil(doc["title"]), do: Map.delete(doc, "title"), else: doc
  end

  defp parse_ids(ids) when is_binary(ids) do
    list = ids |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    cond do
      list == [] -> {:error, "ids", "name at least one document id"}
      length(list) > @max_ids -> {:error, "ids", "name at most #{@max_ids} ids"}
      true -> {:ok, Enum.uniq(list)}
    end
  end

  defp parse_point(%{"revision" => _, "time" => _}),
    do: {:error, "revision", "send revision or time, not both"}

  defp parse_point(%{"revision" => rev}) when is_binary(rev), do: {:ok, {:revision, rev}}

  defp parse_point(%{"time" => time}) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, {:time, at}}
      {:error, _} -> bad_time(time)
    end
  end

  defp parse_point(%{"time" => time}), do: bad_time(time)

  defp parse_point(_), do: {:error, "revision", "send revision or time"}

  defp bad_time(time),
    do: {:error, "time", "time must be an ISO 8601 date-time, got: #{inspect(time)}"}

  defp malformed(conn, field, message) do
    BarkparkWeb.ErrorResponse.emit_fields(conn, :bad_request, %{
      code: "malformed",
      message: message,
      details: %{fields: [field]}
    })
  end
end
