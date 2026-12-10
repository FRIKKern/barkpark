defmodule BarkparkWeb.Plugs.RefuseScopedAdminToken do
  @moduledoc "Keeps workspace admin seat tokens off credential and administration routes."

  import Plug.Conn

  alias Barkpark.Auth.ApiToken
  alias BarkparkWeb.ErrorResponse

  def init(opts), do: opts

  def call(%{assigns: %{api_token: %ApiToken{seat_scope: "workspace_admin"}}} = conn, _opts) do
    conn
    |> ErrorResponse.emit_custom(
      403,
      "scoped_admin_token_forbidden",
      "this route is unavailable to workspace admin seat tokens"
    )
    |> halt()
  end

  def call(conn, _opts), do: conn
end
