defmodule BarkparkWeb.Plugs.Head do
  @moduledoc """
  Records whether the incoming HTTP method was `HEAD` in
  `conn.private[:head_request?]` before delegating to `Plug.Head` (which
  rewrites `HEAD` to `GET` so GET routes serve header-only responses).

  Plugs that perform side effects or redirects on `GET` query parameters
  (such as `BarkparkWeb.Plugs.DeskClassic`) check `conn.private[:head_request?]`
  so `HEAD` requests remain strictly read-only.
  """

  @behaviour Plug

  import Plug.Conn, only: [put_private: 3]

  @impl true
  def init(opts), do: Plug.Head.init(opts)

  @impl true
  def call(%Plug.Conn{method: "HEAD"} = conn, opts) do
    conn
    |> put_private(:head_request?, true)
    |> Plug.Head.call(opts)
  end

  def call(conn, opts), do: Plug.Head.call(conn, opts)
end
