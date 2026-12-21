defmodule Barkpark.Plugins.Barkifact.FramePolicy do
  @moduledoc """
  The headers of every response `Barkpark.Plugins.Barkifact.Frame` sends: the
  page CSP, the framable error CSP, the hardening headers, the served content
  types and the origins they name.
  """

  import Plug.Conn

  @sandbox "allow-scripts allow-popups allow-popups-to-escape-sandbox"

  @cdns "https://cdnjs.cloudflare.com https://cdn.jsdelivr.net/npm/ https://unpkg.com " <>
          "https://cdn.tailwindcss.com https://code.jquery.com"

  @permissions "accelerometer=(), bluetooth=(), camera=(), clipboard-read=(), " <>
                 "display-capture=(), geolocation=(), gyroscope=(), hid=(), magnetometer=(), " <>
                 "microphone=(), midi=(), payment=(), publickey-credentials-create=(), " <>
                 "publickey-credentials-get=(), serial=(), usb=(), xr-spatial-tracking=()"

  # The content types served, and the header each is served with. Anything
  # else (PDF, XHTML, XML, archives, octet-stream) is refused: a browser may
  # run script in it or hand it to a plugin, and a download is not a page.
  @text_types ~w(text/html text/css text/plain text/markdown text/csv application/json image/svg+xml)
  @types Map.new(@text_types, &{&1, &1 <> "; charset=utf-8"})
         |> Map.merge(%{
           "text/javascript" => "text/javascript; charset=utf-8",
           "application/javascript" => "text/javascript; charset=utf-8",
           "image/png" => "image/png",
           "image/jpeg" => "image/jpeg",
           "image/gif" => "image/gif",
           "image/webp" => "image/webp",
           "image/avif" => "image/avif",
           "image/x-icon" => "image/x-icon",
           "image/vnd.microsoft.icon" => "image/x-icon",
           "font/woff" => "font/woff",
           "font/woff2" => "font/woff2",
           "font/ttf" => "font/ttf",
           "font/otf" => "font/otf",
           "audio/mpeg" => "audio/mpeg",
           "audio/ogg" => "audio/ogg",
           "audio/wav" => "audio/wav",
           "audio/webm" => "audio/webm",
           "video/mp4" => "video/mp4",
           "video/webm" => "video/webm"
         })

  @doc "The iframe `sandbox` attribute: no `allow-same-origin`, forms, top navigation or downloads."
  def sandbox_attr, do: @sandbox

  @doc "The content types the frame serves."
  def allowed_types, do: Map.keys(@types)

  @doc "The `content-type` a stored file is served with, or `:error` when it is not allowed."
  def served_type(content_type) do
    bare =
      (content_type || "")
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    Map.fetch(@types, bare)
  end

  @doc "The headers every frame response carries, with `csp`."
  def harden(conn, csp) do
    conn
    |> delete_resp_header("service-worker-allowed")
    |> put_resp_header("content-security-policy", csp)
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("cross-origin-opener-policy", "same-origin")
    |> put_resp_header("permissions-policy", @permissions)
    |> put_resp_header("origin-agent-cluster", "?1")
    |> put_resp_header("x-robots-tag", "noindex")
  end

  @doc """
  The page CSP. `own` is the page's token base (`<origin>/t/<token>/` or the
  fallback's frame path): the page loads only its own files, the listed CDNs
  and fonts, and may be framed only by Studio.
  """
  def csp(own) do
    Enum.join(
      [
        "sandbox #{@sandbox}",
        "default-src 'none'",
        "script-src #{own} 'unsafe-inline' #{@cdns}",
        "style-src #{own} 'unsafe-inline' https://fonts.googleapis.com",
        "font-src #{own} https://fonts.gstatic.com data:",
        "img-src #{own} data: blob:",
        "media-src #{own} data: blob:",
        "connect-src #{own}",
        "worker-src 'none'",
        "manifest-src 'none'",
        "frame-src 'none'",
        "child-src 'none'",
        "object-src 'none'",
        "form-action 'none'",
        "base-uri 'none'",
        "frame-ancestors #{studio_origin()}"
      ],
      "; "
    )
  end

  @doc """
  The CSP of an error on a frame route: sandboxed, loads nothing, and may be
  framed by Studio only, so the shell shows its text.
  """
  def error_csp do
    "sandbox; default-src 'none'; base-uri 'none'; form-action 'none'; " <>
      "frame-ancestors #{studio_origin()}"
  end

  @doc "Studio's origin, from the endpoint URL."
  def studio_origin do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(BarkparkWeb.Endpoint.url())
    origin(scheme, host, port)
  end

  @doc "The origin of `host` with the endpoint's scheme and port."
  def host_origin(host) do
    %URI{scheme: scheme, port: port} = URI.parse(BarkparkWeb.Endpoint.url())
    origin(scheme, host, port)
  end

  @doc false
  def origin(scheme, host, port) do
    default? = {scheme, port} in [{"http", 80}, {"https", 443}] or is_nil(port)
    "#{scheme}://#{String.downcase(host)}" <> if(default?, do: "", else: ":#{port}")
  end
end
