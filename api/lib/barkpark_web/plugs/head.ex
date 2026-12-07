defmodule BarkparkWeb.Plugs.Head do
  @moduledoc """
  Records whether the incoming HTTP method was `HEAD` in
  `conn.private[:head_request?]` and in the request process dictionary before
  delegating to `Plug.Head` (which rewrites `HEAD` to `GET` so GET routes serve
  header-only responses).

  Plugs and LiveView dead renders that perform side effects or redirects on
  `GET` query parameters (such as `BarkparkWeb.Plugs.DeskClassic` and
  `BarkparkWeb.Studio.DeskDefault`) check `conn.private[:head_request?]` or
  `head_request?/0` so `HEAD` requests remain strictly read-only.
  """

  @behaviour Plug

  import Plug.Conn, only: [put_private: 3, register_before_send: 2]

  @head_process_key :barkpark_head_request?

  @doc "True when the current request process is handling a `HEAD` request."
  @spec head_request?() :: boolean()
  def head_request?, do: Process.get(@head_process_key) == true

  @impl true
  def init(opts), do: Plug.Head.init(opts)

  @impl true
  def call(%Plug.Conn{method: "HEAD"} = conn, _opts) do
    Process.put(@head_process_key, true)

    conn
    |> put_private(:head_request?, true)
    |> register_before_send(fn resp_conn ->
      Process.delete(@head_process_key)
      resp_conn
    end)
    |> Plug.Head.call([])
  end

  def call(conn, _opts) do
    Process.delete(@head_process_key)
    Plug.Head.call(conn, [])
  end
end
