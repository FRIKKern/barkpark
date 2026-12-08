defmodule BarkparkWeb.Plugs.DeskClassic do
  @moduledoc """
  Remembers a browser's per-workspace choice of the old Studio over the desk
  (`BarkparkWeb.Studio.DeskDefault`), in its session.

  On real `GET` requests (never `HEAD` — `BarkparkWeb.Plugs.Head` marks
  rewritten `HEAD` requests in `conn.private[:head_request?]`), `?classic=1`
  (the desk's "Classic Studio" link) sets the choice for the resolved workspace
  and `?classic=0` (the old Studio's "Try the new desk" link) clears it for
  that workspace, then redirects to the same local path with `classic` stripped
  so browser reloads cannot replay the toggle. Choosing Classic also clears
  a carried `structure=desk` return target. Other printable ASCII query
  parameters are preserved byte-for-byte. Non-`GET` requests, `HEAD` requests,
  requests without a resolved workspace, invalid `classic` values, and unsafe
  paths are never redirected.
  """

  @behaviour Plug

  import Plug.Conn

  alias BarkparkWeb.Studio.DeskDefault

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "GET", private: %{head_request?: true}} = conn, _opts), do: conn

  def call(%Plug.Conn{method: "GET"} = conn, _opts) do
    conn = fetch_query_params(conn)
    workspace = conn.assigns[:current_workspace]

    case conn.query_params["classic"] do
      "1" -> set(conn, workspace)
      "0" -> clear(conn, workspace)
      _ -> conn
    end
  end

  def call(conn, _opts), do: conn

  defp set(conn, workspace) do
    key = DeskDefault.classic_key()

    case DeskDefault.put_classic(get_session(conn, key), workspace) do
      {:ok, updated} ->
        conn
        |> put_session(key, updated)
        |> redirect_stripped()

      :error ->
        conn
    end
  end

  # Only a session that holds the choice (or a legacy scalar) is written:
  # `?classic=0` when unset leaves the session cookie as it is, while still
  # stripping the toggle param from the URL on safe local paths.
  defp clear(conn, workspace) do
    key = DeskDefault.classic_key()

    case DeskDefault.drop_classic(get_session(conn, key), workspace) do
      {:ok, :unchanged} ->
        redirect_stripped(conn)

      {:ok, :delete} ->
        conn
        |> delete_session(key)
        |> redirect_stripped()

      {:ok, {:put, updated}} ->
        conn
        |> put_session(key, updated)
        |> redirect_stripped()

      :error ->
        conn
    end
  end

  defp redirect_stripped(%Plug.Conn{halted: true} = conn), do: conn

  defp redirect_stripped(%Plug.Conn{request_path: path} = conn) do
    drop_desk? = conn.query_params["classic"] == "1" and conn.query_params["structure"] == "desk"
    query = DeskDefault.strip_classic_query(conn.query_string, drop_desk?)

    case DeskDefault.safe_local_target(path, query) do
      {:ok, to} ->
        conn
        |> put_resp_header("location", to)
        |> send_resp(302, "")
        |> halt()

      :error ->
        conn
    end
  end
end
