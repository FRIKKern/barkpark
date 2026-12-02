defmodule BarkparkWeb.DocumentHistoryController do
  @moduledoc """
  Sanity's history API: `GET …/v{apiVersion}/data/history/:dataset/documents/:ids`
  with `?revision=<_rev>` or `?time=<ISO 8601>` answers `{documents: [...]}`,
  each id (comma list; `drafts.` reads the draft) as it was; an id with no
  revision there is left out. The scope, grant and owner checks are
  `GET /v1/data/revision`'s; each document renders as the GROQ API's raw
  document, through `Envelope.render/3` and its field redaction, without
  Barkpark's `_draft` and `_publishedId`.

  The route sits below `/v1/data/history/:dataset/:type/:doc_id` in the
  router, so `/v1/…/history/<ds>/documents/<id>` stays the revision list of a
  type named `documents`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @max_ids 100

  def show(conn, %{"dataset" => dataset, "ids" => ids} = params) do
    ids = ids |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    with :ok <- check_ids(Enum.uniq(ids)),
         {:ok, point} <- parse_point(params["revision"], params["time"]) do
      opts = scope_opts(conn)
      caller_context = CallerContext.from_conn(conn)

      documents =
        for id <- Enum.uniq(ids),
            {:ok, rev} <- [at_point(id, dataset, point, opts)],
            do: render(id, rev, dataset, opts, caller_context)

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

  defp check_ids([]), do: {:error, "ids", "name at least one document id"}

  defp check_ids(ids) when length(ids) > @max_ids,
    do: {:error, "ids", "name at most #{@max_ids} document ids"}

  defp check_ids(_ids), do: :ok

  defp parse_point(rev, nil) when is_binary(rev) and rev != "", do: {:ok, {:revision, rev}}

  defp parse_point(nil, time) when is_binary(time) do
    case DateTime.from_iso8601(time) do
      {:ok, at, _offset} -> {:ok, {:time, at}}
      {:error, _} -> {:error, "time", "time must be an ISO 8601 timestamp, got: #{time}"}
    end
  end

  defp parse_point(nil, nil), do: {:error, "revision", "send revision or time"}
  defp parse_point(nil, _time), do: {:error, "time", "time must be an ISO 8601 timestamp"}
  defp parse_point(_rev, nil), do: {:error, "revision", "revision must be a non-empty string"}
  defp parse_point(_rev, _time), do: {:error, "revision", "send revision or time, not both"}

  defp at_point(id, dataset, {:revision, rev}, opts) do
    published = Content.published_id(id)

    case Content.get_revision_by_rev(rev, dataset, opts) do
      {:ok, %{doc_id: ^published} = found} -> {:ok, found}
      _ -> {:error, :not_found}
    end
  end

  defp at_point(id, dataset, {:time, at}, opts), do: Content.revision_at(id, dataset, at, opts)

  # A revision carries no `owner_id`, so an `owner_only` field drops for a
  # non-admin, as on `GET /v1/data/revision`: fail closed.
  defp render(id, rev, dataset, opts, caller_context) do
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
      inserted_at: Content.first_saved_at(id, dataset, opts) || rev.inserted_at,
      updated_at: rev.inserted_at
    }
    |> Envelope.render(schema, caller_context)
    |> Map.drop(["_draft", "_publishedId"])
    |> drop_nil_title()
  end

  # As the GROQ API's raw document: no `title` key when none was saved.
  defp drop_nil_title(%{"title" => nil} = doc), do: Map.delete(doc, "title")
  defp drop_nil_title(doc), do: doc
end
