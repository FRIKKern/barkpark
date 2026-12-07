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
    * **Always sandboxed, never same-origin.** When the handler sets no
      `content-security-policy`, the response gets the floor
      `sandbox; default-src 'none'; …`. When it sets one, its `sandbox`
      directive is kept (or added) and any `allow-same-origin` in it is
      removed, because the family shares Studio's site. A page
      opened top-level skips the iframe's `sandbox` attribute, so the header
      is what keeps every byte served here in an opaque origin: no
      `document.cookie` on the parent domain, no same-site requests with a
      real origin. `nosniff` and `referrer-policy: no-referrer` are set last,
      after the handler, so it can't remove them.
    * **A failing handler** (raise, throw, exit, or a non-conn return) gets a
      plain, guarded 500, not the app's error page.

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

  # Registered FIRST, so it runs LAST of every before_send: whatever the
  # handler set or removed, these are the response's final headers. Every
  # `set-cookie` and every `content-security-policy` value is removed (by
  # key, in any case, all of them, not just the first) and the one CSP below
  # is put back.
  defp guard(conn) do
    register_before_send(conn, fn conn ->
      csp = sandboxed_csp(conn)

      %{conn | resp_cookies: %{}, resp_headers: normalize_and_drop_headers(conn.resp_headers)}
      |> delete_all_set_cookies()
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("content-security-policy", csp)
    end)
  end

  @dropped ~w(content-security-policy x-content-type-options referrer-policy)

  defp normalize_and_drop_headers(headers) do
    for {k, v} <- headers, down = String.downcase(k), down not in @dropped, do: {down, v}
  end

  defp delete_all_set_cookies(conn) do
    case get_resp_header(conn, "set-cookie") do
      [] -> conn
      _ -> conn |> delete_resp_header("set-cookie") |> delete_all_set_cookies()
    end
  end

  @doc false
  # The handler's CSP with a `sandbox` directive guaranteed and FIRST, and no
  # `allow-same-origin` in it: the family shares Studio's site, so a page
  # there must not get a real origin. Anything this can't rewrite with
  # certainty gets the floor: no CSP, several CSP headers, or a value holding
  # a comma (a comma separates POLICIES, each enforced on its own). A later
  # family on its own registrable domain (`{label}.barkpark.media`) is where
  # same-origin may change.
  def sandboxed_csp(conn) do
    values =
      for {k, v} <- conn.resp_headers, String.downcase(k) == "content-security-policy", do: v

    case values do
      [csp] -> if String.contains?(csp, ","), do: @floor_csp, else: rewrite(csp)
      _ -> @floor_csp
    end
  end

  defp rewrite(csp) do
    {sandbox, others} =
      csp
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.split_with(&(directive_name(&1) == "sandbox"))

    # A browser honours only the FIRST sandbox directive, so only its tokens
    # are kept; merging later ones would grant more than the handler got.
    tokens =
      sandbox
      |> Enum.take(1)
      |> Enum.flat_map(&(&1 |> String.split() |> tl()))
      |> Enum.reject(&(String.downcase(&1) == "allow-same-origin"))
      |> Enum.uniq()

    Enum.join([Enum.join(["sandbox" | tokens], " ") | others], "; ")
  end

  defp directive_name(d),
    do: d |> String.split() |> List.first() |> to_string() |> String.downcase()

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

  # A raise, a throw or an exit in the handler answers a guarded plain 500
  # here, never the app's error page; a handler that returns something other
  # than a conn is treated the same. When the handler already sent its
  # response before failing, nothing more is sent.
  defp serve(module, conn, label) do
    case module.serve(conn, label) do
      %Plug.Conn{} = served -> served
      other -> failed(conn, module, "returned #{inspect(other, limit: 5)}")
    end
  catch
    kind, reason ->
      failed(conn, module, Exception.format_banner(kind, reason))
  end

  defp failed(conn, module, why) do
    Logger.error("[SandboxHost] #{inspect(module)}.serve/2 #{why}")

    if already_sent?() do
      %{conn | state: :sent}
    else
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_content_type("text/plain", "utf-8")
      |> send_resp(500, "Something went wrong.")
    end
  end

  # Plug tells the owner process `{:plug_conn, :sent}` when a response goes
  # out. Peek for it without consuming it.
  defp already_sent? do
    receive do
      {:plug_conn, :sent} = msg ->
        send(self(), msg)
        true
    after
      0 -> false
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
  defp ensure_halted(%Plug.Conn{} = conn), do: halt(conn)
end
