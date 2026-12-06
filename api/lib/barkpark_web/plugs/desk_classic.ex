defmodule BarkparkWeb.Plugs.DeskClassic do
  @moduledoc """
  Remembers a browser's choice of the old Studio over the desk
  (`BarkparkWeb.Studio.DeskDefault`), in its session.

  `?classic=1` (the desk's "Classic Studio" link) sets the choice and
  `?classic=0` (the old Studio's "Try the new desk" link) clears it. Any other
  request leaves the session as it is. While the choice is set, an old-shape
  document link opens in the old Studio instead of on the desk
  (`DeskDefault.attach_doc_redirect/2`). It decides nothing else: landings and
  access are unchanged.
  """

  @behaviour Plug

  import Plug.Conn

  alias BarkparkWeb.Studio.DeskDefault

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = fetch_query_params(conn)

    case conn.query_params["classic"] do
      "1" -> put_session(conn, DeskDefault.classic_key(), true)
      "0" -> clear(conn)
      _ -> conn
    end
  end

  # Only a session that holds the choice is written: `?classic=0` on any
  # other request leaves the session cookie as it is.
  defp clear(conn) do
    if get_session(conn, DeskDefault.classic_key()) == nil,
      do: conn,
      else: delete_session(conn, DeskDefault.classic_key())
  end
end
