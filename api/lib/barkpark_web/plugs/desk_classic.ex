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

  alias BarkparkWeb.Plugs.{OptionalSessionToken, ResolveProject, ResolveWorkspace}
  alias BarkparkWeb.Studio.DeskDefault

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "GET", private: %{head_request?: true}} = conn, _opts), do: conn

  def call(%Plug.Conn{method: "GET"} = conn, opts) do
    conn = fetch_query_params(conn)

    case conn.query_params["classic"] do
      toggle when toggle in ["1", "0"] ->
        conn
        |> resolve_project_scope(opts)
        |> apply_toggle(toggle)

      _ ->
        conn
    end
  end

  def call(conn, _opts), do: conn

  # The project-level admin pages resolve scope at LiveView mount. Resolve it
  # here on toggle requests so the preference can be saved before the mount.
  defp resolve_project_scope(conn, resolve_project_scope: true) do
    conn =
      conn
      |> OptionalSessionToken.call([])
      |> ResolveWorkspace.call(allow_anonymous_default: :studio_demo)

    if conn.halted, do: conn, else: ResolveProject.call(conn, [])
  end

  defp resolve_project_scope(conn, _opts), do: conn

  defp apply_toggle(%Plug.Conn{halted: true} = conn, _toggle), do: conn
  defp apply_toggle(conn, "1"), do: set(conn, conn.assigns[:current_workspace])
  defp apply_toggle(conn, "0"), do: clear(conn, conn.assigns[:current_workspace])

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
