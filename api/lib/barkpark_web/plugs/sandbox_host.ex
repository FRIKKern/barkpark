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
    * **Always sandboxed.** When the handler sets no `content-security-policy`,
      the response gets the floor `sandbox; default-src 'none'; …`. When it
      sets one WITHOUT a `sandbox` directive, `; sandbox` is appended. A page
      opened top-level skips the iframe's `sandbox` attribute, so the header
      is what keeps every byte served here in an opaque origin: no
      `document.cookie` on the parent domain, no same-site requests with a
      real origin. `nosniff` and `referrer-policy: no-referrer` are always set.
    * **A raising handler** gets a plain, guarded 500, not the app's error page.

  Phoenix's socket routes (`/live`, `/socket`, `/quiz`, the pulse socket) are
  dispatched before any Endpoint plug, so they are not stopped here. They
  carry no Studio cookie on a sandbox host (the session cookie is host-only),
  and a browser page on a sandbox host is refused by `check_origin`, which
  never lists a sandbox origin: an opaque frame sends `Origin: null`, and
  every byte on a sandbox host is served sandboxed (see above), so no page
  there has a real origin to send. `BarkparkWeb.SandboxHost.validate!/3`
  checks the configured `check_origin` list at boot and warns about an entry
  that covers the family.
  """

  @behaviour Plug

  import Plug.Conn

  require Logger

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

      put_resp_header(conn, "content-security-policy", sandboxed_csp(conn))
    end)
  end

  @doc false
  # The handler's CSP with a `sandbox` directive guaranteed, or the floor.
  def sandboxed_csp(conn) do
    case get_resp_header(conn, "content-security-policy") do
      [] ->
        @floor_csp

      [csp | _] ->
        if has_sandbox_directive?(csp),
          do: csp,
          else: String.trim_trailing(csp, ";") <> "; sandbox"
    end
  end

  defp has_sandbox_directive?(csp) do
    csp
    |> String.split(";")
    |> Enum.any?(fn d ->
      d |> String.trim() |> String.downcase() |> String.split() |> List.first() == "sandbox"
    end)
  end

  defp dispatch(conn, {:page, label}, opts) do
    case handler(opts) do
      nil -> not_found(conn)
      module -> serve(module, conn, label)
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

  defp serve(module, conn, label) do
    module.serve(conn, label)
  rescue
    e ->
      Logger.error("[SandboxHost] #{inspect(module)}.serve/2 raised: " <> Exception.message(e))

      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_content_type("text/plain", "utf-8")
      |> send_resp(500, "Something went wrong.")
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
