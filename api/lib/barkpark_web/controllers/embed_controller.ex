defmodule BarkparkWeb.EmbedController do
  @moduledoc """
  `GET /v1/embed/canvas`: where an embedder loads the paper canvas from
  (task-c57dd84f98c1296c).

  A studio on another origin loads `<bp-paper-canvas>` from this Barkpark:
  `bp-paper-editor.bundle.js` (about 1 MB) and three stylesheets. The plain
  `/assets/<name>` URLs answer `no-cache`, so every document page asked for all
  four again. This route names them under their content hash
  (`BarkparkWeb.StaticAssets.path/1`), which `BarkparkWeb.Plugs.StaticAssets`
  serves as `immutable` for a year: the embedder asks here (cheap, `no-cache`)
  and then loads each file once per deploy that changes it.

  The plain URLs keep working as before, so an embedder that never asks here is
  unaffected. A missing canvas file comes back as its plain URL.

  `GET /v1/embed/agility` requires a pinned bundle. It never substitutes a
  plain URL or computes a replacement integrity value for a missing pin.
  """
  use BarkparkWeb, :controller

  alias BarkparkWeb.{AgilityManifest, ErrorResponse, StaticAssets}

  @script "bp-paper-editor.bundle.js"
  @styles ["bp-paper-editor.css", "bp-paper-editor-shell.css", "bp-paper-surface.css"]

  def canvas(conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-cache")
    |> json(%{
      script: StaticAssets.path(@script),
      styles: Enum.map(@styles, &StaticAssets.path/1)
    })
  end

  def agility(conn, _params) do
    conn = put_resp_header(conn, "cache-control", "no-cache")

    case AgilityManifest.load() do
      {:ok, manifest} ->
        json(conn, manifest)

      :error ->
        ErrorResponse.emit_custom(
          conn,
          :service_unavailable,
          "storage_unavailable",
          "The Agility bundle is unavailable. Check the asset manifest and script integrity."
        )
    end
  end
end
