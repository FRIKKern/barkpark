defmodule BarkparkWeb.Plugs.DeskClassic do
  @moduledoc """
  Remembers a browser's per-workspace choice of the old Studio over the desk
  (`BarkparkWeb.Studio.DeskDefault`), in its session.

  On `GET` requests, `?classic=1` (the desk's "Classic Studio" link) sets the
  choice for the resolved workspace and `?classic=0` (the old Studio's "Try the
  new desk" link) clears it for that workspace, then redirects to the same local
  path with `classic` stripped (preserving all other query parameters
  byte-for-byte) so browser reloads cannot replay the toggle. Non-`GET`
  requests, requests without a resolved workspace, invalid `classic` values, and
  unsafe paths are never redirected.
  """

  @behaviour Plug

  import Plug.Conn

  alias BarkparkWeb.Studio.DeskDefault

  @impl true
  def init(opts), do: opts

  @impl true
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
    if safe_local_path?(path) do
      to = DeskDefault.with_query(path, DeskDefault.strip_classic_query(conn.query_string))

      conn
      |> Phoenix.Controller.redirect(to: to)
      |> halt()
    else
      conn
    end
  end

  defp safe_local_path?(path) when is_binary(path) do
    String.starts_with?(path, "/") and
      not String.starts_with?(path, "//") and
      not String.contains?(path, ["\\", "\r", "\n"])
  end

  defp safe_local_path?(_), do: false
end
