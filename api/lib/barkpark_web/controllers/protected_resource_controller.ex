defmodule BarkparkWeb.ProtectedResourceController do
  @moduledoc """
  `GET /.well-known/oauth-protected-resource/mcp` — RFC 9728 protected resource
  metadata for the remote MCP door (`/mcp`, served by `bp mcp serve --http`
  behind the box's Caddy route).

  RFC 9728 §3 puts the metadata for a resource with a path at
  `/.well-known/oauth-protected-resource` + that path, so `/mcp` publishes here.
  The `resource` value is this box's public URL + `/mcp` (§3.3: it must match
  the URL the client used, minus the well-known part).

  The door answers a refused bearer with 401 and a `WWW-Authenticate: Bearer
  resource_metadata="…"` pointing at this document, so an MCP client can find
  out how to present a credential. Barkpark runs no OAuth authorization server
  yet, so `authorization_servers` is left out (it is OPTIONAL in §2) and the
  only supported method is a bearer in the `Authorization` header.

  No token needed (the `:api` pipeline, as `/status.json`): discovery happens
  before the client holds a credential. Nothing here names a workspace,
  dataset or user.
  """
  use BarkparkWeb, :controller

  def mcp(conn, _params) do
    conn
    |> put_resp_header("cache-control", "public, max-age=3600")
    |> json(%{
      resource: BarkparkWeb.Endpoint.url() <> "/mcp",
      resource_name: "Barkpark MCP",
      bearer_methods_supported: ["header"]
    })
  end
end
