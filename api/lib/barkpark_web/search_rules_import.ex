defmodule BarkparkWeb.SearchRulesImport do
  @moduledoc """
  The HTTP answer for a synonym and decompound rule import (#23006), shared by
  the documents and media search surfaces.

  Body: `{"format": "csv" | "json", "content": "<the file's text>"}`.
  200 with the counts, or 422 `validation_failed` with every problem row in
  `error.details.problems`; one bad row writes nothing.
  """

  import Phoenix.Controller, only: [json: 2]
  alias Barkpark.Search.RulesImport
  alias BarkparkWeb.ErrorResponse

  @spec respond(Plug.Conn.t(), String.t(), String.t(), map(), binary() | nil) :: Plug.Conn.t()
  def respond(conn, surface, dataset, params, workspace_id) do
    # A `format` that is not a string (a map, a list, a number) is refused as an
    # unknown format, never passed to `to_string/1`.
    format =
      case Map.get(params, "format") do
        format when is_binary(format) -> String.downcase(format)
        _ -> ""
      end

    case RulesImport.run(surface, dataset, format, params["content"], workspace_id) do
      {:ok, summary} ->
        json(conn, %{result: summary, syncTags: ["bp:ds:#{dataset}:#{surface}:search:synonyms"]})

      {:error, problems} ->
        ErrorResponse.emit_custom(
          conn,
          422,
          "validation_failed",
          "import refused: nothing was written",
          %{
            problems: problems
          }
        )
    end
  end
end
