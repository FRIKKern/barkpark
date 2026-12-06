defmodule Barkpark.Plugins.Barkifact.Web.Frame do
  @moduledoc """
  The page server on the sandbox host: `https://<page>.<sandbox suffix>/t/<token>/v/<rev>/<path>`.

  Core's `BarkparkWeb.Plugs.SandboxHost` calls `serve/2` for every request
  on a page host, before the session, the static files or the router, and
  guarantees the response carries no cookie and a CSP whose first directive
  is `sandbox` without `allow-same-origin` (an opaque origin).

  ## The capability token

  A page is private, and a frame host carries no session. So the frame URL
  carries a capability: a `Phoenix.Token` (its own salt) over
  `{workspace, project, page, rev}`, valid for one hour, minted only by the
  shell (`url/4`) after it checked who is looking. A request is served only
  when the token verifies, names THIS host's page, and names THIS path's
  rev. Leaking a token leaks one version of one page, which the page's own
  code could leak anyway. The path is never logged: core answers this host
  before the request logger runs.

  ## What is refused

    * anything but GET and HEAD (405);
    * a request carrying `Service-Worker` (403): no worker may take over;
    * an HTML, SVG or XML file whose request is not `Sec-Fetch-Dest: iframe`
      (403): page code runs only inside the shell's frame. A browser that
      sends no `Sec-Fetch-Dest` (Safari before 16.4) is refused too;
    * a bad, expired or foreign token, or a rev the token does not name (403);
    * a page that was deleted (410), a file the version does not hold (404),
      and a workspace with Barkifact off (404).

  Files are looked up in the version's manifest by their exact path, never
  joined onto a filesystem path.
  """

  import Plug.Conn

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.{Config, Files, Pages}

  @salt "barkifact frame v1"
  @max_age 3600
  # Types a browser runs script in when it NAVIGATES to them. They are served
  # only into the shell's frame; an SVG may also load as an image (no script).
  @document_types ~w(text/html image/svg+xml)

  @cdns "https://cdnjs.cloudflare.com https://cdn.jsdelivr.net/npm/ https://unpkg.com " <>
          "https://cdn.tailwindcss.com https://code.jquery.com"

  @permissions "camera=(), microphone=(), geolocation=(), usb=(), payment=(), " <>
                 "display-capture=(), serial=(), bluetooth=(), hid=(), midi=(), " <>
                 "clipboard-read=(), publickey-credentials-get=()"

  # ── Minting (the shell) ───────────────────────────────────────────────

  @doc """
  The frame URL for one version of a page. Only the shell calls this, after
  it decided the viewer may see the page.
  """
  @spec url(map(), String.t()) :: String.t() | nil
  def url(%{doc_id: id, workspace_id: ws, project_id: proj}, rev) when is_binary(rev) do
    with host when is_binary(host) <- BarkparkWeb.SandboxHost.host_for(id) do
      token = Phoenix.Token.sign(BarkparkWeb.Endpoint, @salt, %{"w" => ws, "j" => proj, "p" => id, "r" => rev})
      %URI{scheme: scheme, port: port} = URI.parse(BarkparkWeb.Endpoint.url())
      port_part = if port in [80, 443, nil], do: "", else: ":#{port}"
      "#{scheme}://#{host}#{port_part}/t/#{token}/v/#{URI.encode_www_form(rev)}/index.html"
    end
  end

  @doc "The frame host pattern for the shell's `frame-src`."
  def frame_src do
    case BarkparkWeb.SandboxHost.suffix() do
      nil ->
        "'none'"

      suffix ->
        %URI{scheme: scheme, port: port} = URI.parse(BarkparkWeb.Endpoint.url())
        port_part = if port in [80, 443, nil], do: "", else: ":#{port}"
        "#{scheme}://*.#{suffix}#{port_part}"
    end
  end

  # ── Serving (the sandbox host) ────────────────────────────────────────

  @doc "Called by core's `SandboxHost` plug for `<label>.<suffix>`."
  def serve(%Plug.Conn{method: method} = conn, _label) when method not in ["GET", "HEAD"],
    do: plain(conn, 405, "Method not allowed.")

  def serve(conn, label) do
    with :ok <- no_service_worker(conn),
         {:ok, token, rev, path} <- parse_path(conn.path_info),
         {:ok, claims} <- verify(token, label, rev),
         :ok <- enabled(claims),
         {:ok, content} <- version(claims),
         {:ok, entry} <- find(content, path),
         :ok <- frame_only(conn, path) do
      send_file_entry(conn, claims, entry, path)
    else
      {:status, status, text} -> plain(conn, status, text)
    end
  end

  defp no_service_worker(conn) do
    if get_req_header(conn, "service-worker") == [],
      do: :ok,
      else: {:status, 403, "Service workers are not allowed here."}
  end

  defp parse_path(["t", token, "v", raw_rev | rest]) when rest != [] do
    path = Enum.join(rest, "/")
    rev = URI.decode_www_form(raw_rev)

    if Files.valid_path?(path) or bark_asset?(path),
      do: {:ok, token, rev, path},
      else: {:status, 404, "Not found."}
  end

  defp parse_path(_), do: {:status, 404, "Not found."}

  defp bark_asset?(path), do: path == "_bark/barkui.css"

  defp verify(token, label, rev) do
    case Phoenix.Token.verify(BarkparkWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"p" => ^label, "r" => ^rev} = claims} -> {:ok, claims}
      {:ok, _other} -> {:status, 403, "This link is for another page or version."}
      {:error, :expired} -> {:status, 403, "This link expired. Reopen the page in Barkpark."}
      {:error, _} -> {:status, 403, "Not allowed."}
    end
  end

  defp enabled(%{"w" => ws}) do
    if Config.enabled_for?(ws), do: :ok, else: {:status, 404, "Not found."}
  end

  # The frame host has no viewer: the token IS the permission, checked above.
  # Reads run as a workspace-scoped internal caller.
  defp internal_scope(%{"w" => ws, "j" => proj}) do
    [
      workspace_id: ws,
      project_id: proj,
      caller_context: %CallerContext{principal_type: :api_token, is_admin: true, roles: ["admin"]}
    ]
  end

  defp version(%{"p" => id, "r" => rev} = claims) do
    scope = internal_scope(claims)

    case Content.get_document(id, "barkifact", Pages.dataset(), scope) do
      {:ok, %{rev: ^rev, content: content} = doc} ->
        {:ok, Map.put(content, "_doc", doc)}

      {:ok, doc} ->
        case Content.get_revision_by_rev(rev, Pages.dataset(), scope) do
          {:ok, %{doc_id: ^id, type: "barkifact", content: %{} = content}} ->
            {:ok, Map.put(content, "_doc", doc)}

          _ -> {:status, 404, "No such version."}
        end

      _ ->
        {:status, 410, "This page was deleted."}
    end
  end

  defp find(_content, "_bark/barkui.css"), do: {:ok, :barkui}

  defp find(content, path) do
    case Enum.find(content["files"] || [], &(&1["path"] == path)) do
      nil -> {:status, 404, "Not found."}
      entry -> {:ok, Map.put(entry, "_doc", content["_doc"])}
    end
  end

  # The type is ALWAYS re-derived from the path (never the stored manifest),
  # and the gate keys on that type, not on the raw extension text.
  defp frame_only(_conn, "_bark/barkui.css"), do: :ok

  defp frame_only(conn, path) do
    type = path |> Files.content_type() |> to_string() |> String.split(";") |> hd()
    dest = List.first(get_req_header(conn, "sec-fetch-dest"))

    cond do
      type not in @document_types -> :ok
      dest in ["iframe", "frame"] -> :ok
      type == "image/svg+xml" and dest == "image" -> :ok
      true -> {:status, 403, "Open this page in Barkpark."}
    end
  end

  defp send_file_entry(conn, _claims, :barkui, _path) do
    conn
    |> common_headers()
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> put_resp_content_type("text/css", "utf-8")
    |> send_resp(200, barkui_css())
  end

  defp send_file_entry(conn, claims, entry, path) do
    case Files.read(claims["w"], entry) do
      {:ok, bytes} ->
        html? = path == Files.entry_path()
        body = if html?, do: skeleton(bytes), else: bytes

        conn
        |> common_headers()
        |> put_resp_header("content-type", Files.content_type(path) || "application/octet-stream")
        |> put_resp_header("cache-control", if(html?, do: "private, no-cache", else: "private, max-age=3600"))
        |> maybe_cors(html?)
        |> send_resp(200, body)

      _ ->
        plain(conn, 404, "Not found.")
    end
  end

  # Module scripts and fonts are CORS requests, and the frame's origin is the
  # opaque `null`, so file bytes say `*`. They are the page's own files,
  # reachable only with the token in the URL.
  defp maybe_cors(conn, true), do: conn
  defp maybe_cors(conn, false), do: put_resp_header(conn, "access-control-allow-origin", "*")

  defp common_headers(conn) do
    conn
    |> put_resp_header("content-security-policy", csp())
    |> put_resp_header("permissions-policy", @permissions)
    |> put_resp_header("cross-origin-opener-policy", "same-origin")
  end

  @doc "The page CSP. Core makes sure `sandbox` stays first and same-origin stays off."
  def csp do
    Enum.join(
      [
        "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox",
        "default-src 'none'",
        "script-src 'self' 'unsafe-inline' #{@cdns}",
        "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
        "font-src 'self' https://fonts.gstatic.com data:",
        "img-src 'self' data: blob:",
        "media-src 'self' data: blob:",
        "connect-src 'self'",
        "worker-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "form-action 'none'",
        "base-uri 'none'",
        "frame-ancestors #{studio_origin()}"
      ],
      "; "
    )
  end

  defp studio_origin do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(BarkparkWeb.Endpoint.url())
    port_part = if port in [80, 443, nil], do: "", else: ":#{port}"
    "#{scheme}://#{host}#{port_part}"
  end

  @doc """
  Wrap a page fragment in our skeleton (doctype, charset, viewport, the
  BarkUI base sheet). A page that is already a full document is served as
  written. `<meta name="bark:barkui" content="off">` leaves the sheet out.
  """
  def skeleton(html) when is_binary(html) do
    head = html |> String.trim_leading() |> String.slice(0, 32) |> String.downcase()

    cond do
      String.starts_with?(head, "<!doctype") or String.starts_with?(head, "<html") ->
        html

      true ->
        sheet =
          if html =~ ~r/<meta\s+name=["']bark:barkui["']\s+content=["']off["']/i,
            do: "",
            else: ~s(<link rel="stylesheet" href="_bark/barkui.css">\n)

        """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        #{sheet}</head>
        <body>
        #{html}
        </body></html>
        """
    end
  end

  # The BarkUI base sheet a page gets by default: the neutral skin's
  # `--bark-*` tokens (the first block of core's generated
  # `priv/barkui/tokens.css`, each colour a light-dark() pair), cut at
  # compile time, plus a small reset. Pages use the tokens instead of
  # hard-coded colours, and follow the viewer's light or dark scheme.
  @tokens_path Path.expand("../../../../../priv/barkui/tokens.css", __DIR__)
  @external_resource @tokens_path
  @barkui (case File.read(@tokens_path) do
             {:ok, css} ->
               block =
                 case Regex.run(~r/:root,?[^{]*\{[^}]*\}/s, css) do
                   [b] -> b
                   _ -> ""
                 end

               block <>
                 "\n:root{color-scheme:light dark}\n" <>
                 "*,*::before,*::after{box-sizing:border-box}\n" <>
                 "body{margin:0;font:16px/1.5 system-ui,-apple-system,\"Segoe UI\",sans-serif;" <>
                 "background:var(--bark-base-background);color:var(--bark-base-foreground)}\n" <>
                 "a{color:inherit}\n"

             _ ->
               ""
           end)

  defp barkui_css, do: @barkui

  defp plain(conn, status, text) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(status, text)
  end
end
