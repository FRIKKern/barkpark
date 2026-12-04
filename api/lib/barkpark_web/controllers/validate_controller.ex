defmodule BarkparkWeb.ValidateController do
  @moduledoc """
  `GET /v1/data/validate/:dataset`: runs every stored document's schema rules
  and streams NDJSON, one line per document that breaks a rule
  (`{_id, _type, errors, warnings, cut}`, each finding with `path`, `code` and
  `message`), then one summary line,
  `{"_barkpark_validate": "summary", checked, failing, errors, warnings, stopped}`.
  The summary carries no `_id`, so it never reads as a document.

  `?type=a,b` narrows to at most 50 types. `?perspective` is `drafts` or
  `published`. With none, an editor reads drafts and a read-only caller reads
  published, as export's tiers do; a caller pinned to published reads
  published. The read stops after 50,000 documents with `"stopped": true`. Findings: `Barkpark.Content.DatasetValidation`.

  As in `ExportController`, the status is on the wire before the first row, so
  bad input is refused first, and a raise mid-stream ends with a summary line
  that says `"incomplete": true` and carries no counts.
  """
  use BarkparkWeb, :controller

  require Logger

  alias Barkpark.Content.{CallerContext, DatasetValidation}
  alias Barkpark.Repo
  alias BarkparkWeb.{AnonPerspective, ErrorResponse, ReadPerspective}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @perspectives ["drafts", "published"]
  @max_types 50
  @max_documents 50_000
  @stream_timeout :timer.minutes(10)

  def validate(conn, %{"dataset" => dataset} = params) do
    with {:ok, types} <- parse_types(params["type"]),
         {:ok, perspective} <- perspective(conn, params) do
      stream(conn, dataset, types, perspective)
    else
      {:refuse_perspective, value} ->
        ReadPerspective.refuse(conn, value, @perspectives,
          message:
            "unsupported perspective #{inspect(value)} for validate — supported values are " <>
              "drafts and published"
        )

      {:refuse_type, message} ->
        ErrorResponse.emit_custom(conn, 400, "invalid_filter", message)
    end
  end

  defp parse_types(nil), do: {:ok, nil}

  defp parse_types(value) when is_binary(value) do
    names = value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    case names do
      [] ->
        {:refuse_type, "the `type` filter names no type"}

      types when length(types) > @max_types ->
        {:refuse_type, "the `type` filter names #{length(types)} types; at most #{@max_types}"}

      types ->
        {:ok, Enum.uniq(types)}
    end
  end

  defp parse_types(_other) do
    {:refuse_type, "the `type` filter must be one comma-separated string (?type=post,author)"}
  end

  defp perspective(conn, params) do
    case ReadPerspective.unsupported(params, @perspectives) do
      nil ->
        cond do
          AnonPerspective.anon_pinned?(conn) -> {:ok, :published}
          is_binary(params["perspective"]) -> {:ok, AnonPerspective.parse(params["perspective"])}
          editor?(conn) -> {:ok, :drafts}
          true -> {:ok, :published}
        end

      bad ->
        {:refuse_perspective, bad}
    end
  end

  @editor_roles ~w(write admin owner editor)

  defp editor?(conn) do
    case Keyword.get(scope_opts(conn), :caller_context) do
      %CallerContext{is_admin: true} -> true
      %CallerContext{roles: roles} when is_list(roles) -> Enum.any?(roles, &(&1 in @editor_roles))
      _ -> false
    end
  end

  defp stream(conn, dataset, types, perspective) do
    opts = [types: types, perspective: perspective] ++ scope_opts(conn)

    conn =
      conn
      |> put_resp_content_type("application/x-ndjson")
      |> send_chunked(200)

    tally = %{"checked" => 0, "failing" => 0, "errors" => 0, "warnings" => 0, "stopped" => false}

    try do
      {:ok, {conn, tally}} =
        Repo.transaction(
          fn ->
            DatasetValidation.stream(dataset, opts)
            |> Stream.take(@max_documents + 1)
            |> Enum.reduce_while({conn, tally}, &step/2)
          end,
          timeout: @stream_timeout
        )

      summary(conn, tally)
    rescue
      error ->
        Logger.warning(
          "validate failed mid-stream (dataset=#{dataset}): " <>
            Exception.format(:error, error, __STACKTRACE__)
        )

        summary(conn, %{"incomplete" => true})
    end
  end

  defp step(_item, {conn, %{"checked" => @max_documents} = t}) do
    {:halt, {conn, %{t | "stopped" => true}}}
  end

  defp step(nil, {conn, t}), do: {:cont, {conn, %{t | "checked" => t["checked"] + 1}}}

  defp step({line, ne, nw}, {conn, t}) do
    t = %{
      t
      | "checked" => t["checked"] + 1,
        "failing" => t["failing"] + 1,
        "errors" => t["errors"] + ne,
        "warnings" => t["warnings"] + nw
    }

    case chunk(conn, Jason.encode!(line) <> "\n") do
      {:ok, conn} -> {:cont, {conn, t}}
      # The client hung up: stop reading; there is no one to send a summary to.
      {:error, _reason} -> {:halt, {conn, Map.put(t, "incomplete", true)}}
    end
  end

  defp summary(conn, tally) do
    line = Jason.encode!(Map.put(tally, "_barkpark_validate", "summary")) <> "\n"

    case chunk(conn, line) do
      {:ok, conn} -> conn
      {:error, _reason} -> conn
    end
  end
end
