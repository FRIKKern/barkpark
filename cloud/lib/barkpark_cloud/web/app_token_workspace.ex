defmodule BarkparkCloud.Web.AppTokenWorkspace do
  @moduledoc """
  The optional `workspace` of `POST /v1/barkparks/:id/app-token` (#36383), at
  the edge: its shape. The route itself emits the two answers it adds.

  `workspace` comes in the JSON body or the query string. Absent or null, the
  route mints for the box's bootstrap workspace as it always has. Present, it
  must be a workspace slug or id: lowercase letters, digits and hyphens, at
  most 63, not starting with a hyphen (a lowercase UUID fits). Anything else is
  a 422 `invalid_workspace` from the route, and the instance is never called.

  The instance mints into a named workspace only for a user already seated
  there, and refuses a stranger and an unknown workspace alike. Cloud relays
  that as ONE answer, 403 `workspace_forbidden`, so the route is no oracle for
  which workspaces exist on a box. The rule itself lives in
  `BarkparkCloud.Registry.AppTokenWorkspace`.
  """

  import Plug.Conn

  @shape ~r/\A[a-z0-9][a-z0-9-]{0,62}\z/

  @doc "nil when absent, the slug or id when well-shaped, :invalid otherwise."
  @spec param(Plug.Conn.t()) :: String.t() | nil | :invalid
  def param(conn) do
    raw =
      case conn.body_params do
        %{"workspace" => ws} -> ws
        _ -> Map.get(fetch_query_params(conn).query_params, "workspace")
      end

    case raw do
      nil -> nil
      ws when is_binary(ws) -> if ws =~ @shape, do: ws, else: :invalid
      _ -> :invalid
    end
  end
end
