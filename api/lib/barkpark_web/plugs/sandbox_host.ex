defmodule BarkparkWeb.Plugs.SandboxHost do
  @moduledoc """
  Answers every request for a sandbox host (see `BarkparkWeb.SandboxHost`)
  before Studio, the API, the static files or the session can run.

  It is the FIRST plug in `BarkparkWeb.Endpoint` after Phoenix's own socket
  dispatch. For a sandbox host it always halts:

    * `{:page, label}` → the handler a plugin declares through the optional
      `sandbox_host_handler/0` callback (`Barkpark.Plugins.Registry`), called
      as `handler.serve(conn, label)`. No plugin declares one (or the one that
      does is switched off) → 404.
    * `:parent` and `:other` → 404, until a handler for them exists.

  ## What it guarantees for every sandbox-host response

    * **No cookie.** A `before_send` callback deletes every `set-cookie`
      header, whatever the handler did. Nothing on a sandbox host ever reads
      or sets a session.
    * **No Studio.** The request never reaches `Plug.Static`, the session,
      the router or the request logger. A capability token in the path is
      therefore never written to the Phoenix request log either.
    * **A sandbox floor.** When the handler sets no `content-security-policy`,
      the response gets `sandbox; default-src 'none'`, so any byte served here
      runs in an opaque origin with nothing to reach. `nosniff` and
      `referrer-policy: no-referrer` are always set.

  Phoenix's socket routes (`/live`, `/socket`, `/quiz`, the pulse socket) are
  dispatched before any Endpoint plug, so they are not stopped here. They
  carry no Studio cookie on a sandbox host (the session cookie is host-only),
  and a browser page on a sandbox host is refused by `check_origin`, which
  never lists a sandbox origin: an opaque frame sends `Origin: null`, and
  `BarkparkWeb.SandboxHost.origin?/1` is the predicate the tests pin against
  the configured allowlist.
  """

  @behaviour Plug

  import Plug.Conn

  alias BarkparkWeb.SandboxHost

  @floor_csp "sandbox; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    case SandboxHost.match(conn.host) do
      :nomatch -> conn
      match -> conn |> guard() |> dispatch(match, opts) |> ensure_halted()
    end
  end

  @doc "The CSP a sandbox-host response gets when its handler sets none."
  def floor_csp, do: @floor_csp

  defp guard(conn) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> register_before_send(fn conn ->
      conn = %{conn | resp_cookies: %{}}
      conn = delete_resp_header(conn, "set-cookie")

      if get_resp_header(conn, "content-security-policy") == [] do
        put_resp_header(conn, "content-security-policy", @floor_csp)
      else
        conn
      end
    end)
  end

  defp dispatch(conn, {:page, label}, opts) do
    case handler(opts) do
      nil -> not_found(conn)
      module -> module.serve(conn, label)
    end
  end

  defp dispatch(conn, _parent_or_other, _opts), do: not_found(conn)

  # `handler:` in the plug opts is a test seam; production reads the registry.
  defp handler(opts) do
    case Keyword.fetch(opts, :handler) do
      {:ok, module} -> module
      :error -> Barkpark.Plugins.Registry.collect_sandbox_host_handler()
    end
  end

  defp not_found(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(404, "Not found.")
  end

  # A handler that forgot to send still must not fall through to Studio.
  defp ensure_halted(%Plug.Conn{state: :unset} = conn), do: conn |> not_found() |> halt()
  defp ensure_halted(conn), do: halt(conn)
end
