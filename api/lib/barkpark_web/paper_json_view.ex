defmodule BarkparkWeb.PaperJsonView do
  @moduledoc """
  On a full scoped paper GET, `bpmlView=true` requests the BPML reader's
  field visibility, even for privileged editors. Authentication still gates
  the row and its draft perspective. The one rendered document supplies
  both the JSON result and its `x-bpml-view` and `x-paper-rev` headers.

  HEAD, ordinary, partial, expanded, anonymous and non-paper reads omit both
  headers. Unprintable papers omit both in BPML mode. For native block
  operations, `bpmlView=blocks` binds the returned JSON blocks directly,
  including images that BPML cannot spell. The proof requires the matching
  `ifRev` and cannot be used for a BPML sync.
  """

  import Plug.Conn, only: [put_resp_header: 3]

  alias Barkpark.Content.Papers.BpmlView
  alias BarkparkWeb.AnonPerspective

  def eligible?(conn, %{type: "paper"}, schema, caller) do
    conn.private[:head_request?] != true and not is_nil(schema) and scoped_read?(conn, caller)
  end

  def eligible?(_conn, _doc, _schema, _caller), do: false

  def scoped_read?(conn, caller) do
    caller.principal_type != :anonymous and
      not AnonPerspective.anon_pinned?(conn) and
      match?(%{"workspace_slug" => _, "project_slug" => _}, conn.path_params) and
      not Enum.any?(~w(fields expand resolve), &Map.has_key?(conn.params, &1))
  end

  def attach(conn, paper, rendered, perspective) do
    mode = if conn.params["bpmlView"] == "blocks", do: :blocks, else: :bpml

    case BpmlView.json_anchor(paper, rendered, perspective, mode) do
      {:ok, result, view} ->
        conn =
          conn
          |> put_resp_header("x-paper-rev", to_string(result["rev"]))
          |> put_resp_header("x-bpml-view", view)

        {conn, result}

      :no_anchor ->
        {conn, rendered}
    end
  end
end
