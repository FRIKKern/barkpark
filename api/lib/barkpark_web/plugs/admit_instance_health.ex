defmodule BarkparkWeb.Plugs.AdmitInstanceHealth do
  @moduledoc """
  Admits the on-box agent's HEALTH token (`Barkpark.Auth.InstanceHealthToken`,
  gh-36474) on the two instance reads the agent polls every beat:

      GET /v1/instance/site-deploy     (:require_admin + :require_platform_operator)
      GET /v1/instance/request-stats   (:require_token + :scoped_roster_admin)

  It is the `:instance_health` pipeline, and the router mounts that pipeline on
  those two routes and no other (`AdmitInstanceHealthTest` reads the router and
  reds on a third). It runs FIRST in each route's gate list.

  On a GET or HEAD whose bearer `InstanceHealthToken.verify/1` accepts, it marks
  the conn (`conn.private[:barkpark_instance_health]`, the token id; a client
  cannot set `private`) and `RequireToken`, `RequireAdmin` and
  `RequirePlatformOperator` pass a marked conn through. For every other request
  it does nothing at all, so an admin token, a missing token or a revoked health
  token meets the same gates as before this plug existed.

  Everywhere else the health token is refused by construction: it is
  `kind = "instance_health"`, and `Auth.verify_token/1` — every other bearer
  door — resolves only `kind = "api"`.
  """

  import Plug.Conn

  alias Barkpark.Auth
  alias Barkpark.Auth.InstanceHealthToken

  @private_key :barkpark_instance_health

  def init(opts), do: opts

  def call(%Plug.Conn{method: method} = conn, _opts) when method in ["GET", "HEAD"] do
    with ["Bearer " <> raw] <- get_req_header(conn, "authorization"),
         {:ok, token} <- InstanceHealthToken.verify(raw) do
      _ = Auth.touch_last_used(token)
      put_private(conn, @private_key, token.id)
    else
      _ -> conn
    end
  end

  def call(conn, _opts), do: conn

  @doc "True when this plug admitted the request's health token."
  @spec admitted?(Plug.Conn.t()) :: boolean()
  def admitted?(%Plug.Conn{private: private}), do: is_binary(Map.get(private, @private_key))
end
