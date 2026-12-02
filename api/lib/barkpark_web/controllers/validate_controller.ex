defmodule BarkparkWeb.ValidateController do
  @moduledoc """
  `GET /v1/data/validate/:dataset`: streams NDJSON, one line per document
  that breaks a schema rule (`Barkpark.Content.DatasetValidation`), then a
  summary line with no `_id`:

      {"_barkpark_validate":"summary","checked":120,"failing":3,"errors":4,
       "warnings":2,"stopped":false,"complete":true}

  `stopped`: the read ended at the document limit. `complete: false`: the
  server failed part-way, after the 200 was sent (as on export).
  """
  use BarkparkWeb, :controller

  require Logger

  alias Barkpark.Content.DatasetValidation
  alias Barkpark.Repo
  alias BarkparkWeb.{AnonPerspective, ErrorResponse, ExportController, ReadPerspective}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @perspectives ["drafts", "published"]
  @stream_timeout :timer.minutes(10)

  def validate(conn, %{"dataset" => dataset} = params) do
    with {:ok, types} <- DatasetValidation.parse_types(params["type"]),
         {:ok, perspective} <- resolve_perspective(conn, params) do
      opts = if(types, do: [type: types], else: []) ++ [perspective: perspective]
      stream(conn, dataset, opts ++ scope_opts(conn))
    else
      {:refuse_perspective, value} -> ReadPerspective.refuse(conn, value, @perspectives)
      {:error, message} -> ErrorResponse.emit_custom(conn, 400, "invalid_filter", message)
    end
  end

  # Drafts (draft over published) for an editor, as the Studio shows them;
  # published for everyone else, as on export.
  defp resolve_perspective(conn, params) do
    case ReadPerspective.unsupported(params, @perspectives) do
      nil ->
        cond do
          AnonPerspective.anon_pinned?(conn) -> {:ok, :published}
          is_binary(params["perspective"]) -> {:ok, AnonPerspective.parse(params["perspective"])}
          ExportController.editor?(conn) -> {:ok, :drafts}
          true -> {:ok, :published}
        end

      bad ->
        {:refuse_perspective, bad}
    end
  end

  # checked, failing, errors, warnings: counters, so a raise part-way still
  # reports how far the check got.
  defp stream(conn, dataset, opts) do
    conn = conn |> put_resp_content_type("application/x-ndjson") |> send_chunked(200)
    counts = :counters.new(4, [])

    try do
      {:ok, {conn, outcome}} =
        Repo.transaction(
          fn ->
            dataset
            |> DatasetValidation.stream(opts)
            |> Enum.reduce_while({conn, :done}, fn
              :stopped, {conn, _} ->
                {:halt, {conn, :stopped}}

              {n, lines}, {conn, _} ->
                :counters.add(counts, 1, n)

                case send_lines(conn, lines, counts) do
                  {:ok, conn} -> {:cont, {conn, :done}}
                  # The client hung up: stop reading, nobody is left to tell.
                  :closed -> {:halt, {conn, :closed}}
                end
            end)
          end,
          timeout: @stream_timeout
        )

      if outcome == :closed, do: conn, else: summary(conn, counts, outcome == :stopped, true)
    rescue
      error ->
        Logger.warning(
          "validate failed mid-stream (dataset=#{dataset}): " <>
            Exception.format(:error, error, __STACKTRACE__)
        )

        summary(conn, counts, false, false)
    end
  end

  defp send_lines(conn, lines, counts) do
    Enum.reduce_while(lines, {:ok, conn}, fn line, {:ok, conn} ->
      case chunk(conn, Jason.encode!(line) <> "\n") do
        {:ok, conn} ->
          :counters.add(counts, 2, 1)
          :counters.add(counts, 3, length(line["errors"]))
          :counters.add(counts, 4, length(line["warnings"]))
          {:cont, {:ok, conn}}

        {:error, _reason} ->
          {:halt, :closed}
      end
    end)
  end

  defp summary(conn, counts, stopped?, complete?) do
    line =
      Jason.encode!(%{
        "_barkpark_validate" => "summary",
        "checked" => :counters.get(counts, 1),
        "failing" => :counters.get(counts, 2),
        "errors" => :counters.get(counts, 3),
        "warnings" => :counters.get(counts, 4),
        "stopped" => stopped?,
        "complete" => complete?
      })

    case chunk(conn, line <> "\n") do
      {:ok, conn} -> conn
      {:error, _reason} -> conn
    end
  end
end
