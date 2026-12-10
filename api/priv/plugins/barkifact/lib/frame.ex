defmodule Barkpark.Plugins.Barkifact.Frame do
  @moduledoc """
  Serves a Barkifact's files into the shell's frame, never on the Studio origin.

  ## Where the bytes are served

    * **The sandbox host** (`BarkparkWeb.SandboxHost`, `{label}.media.<host>`):
      `https://<label>.media.<host>/t/<token>/<path>`. Core's
      `BarkparkWeb.Plugs.SandboxHost` calls `serve/2` before the session, the
      static files and the router run, deletes every `set-cookie`, and keeps
      the CSP's `sandbox` directive first without `allow-same-origin`. Studio
      cookies are host-only `__Host-` (decision 0012), so the browser never
      sends them here.
    * **The opaque-origin fallback**, a development aid that is off unless
      `config :barkpark, :barkifact_opaque_fallback, true` (dev and test set
      it) and only while no sandbox host is configured:
      `/a/<id>/frame/<token>/<path>` on the Studio host (`serve_opaque/3`).
      The response's CSP starts with `sandbox` (no `allow-same-origin`) and the
      shell's iframe carries the same `sandbox` attribute, so the page runs in
      an opaque origin: no `document.cookie`, no storage and no same-origin
      reads of Studio, and its own requests carry `Origin: null` and no
      SameSite=Strict cookie. The session is ignored and any `set-cookie` is
      dropped. The route answers 404 while a sandbox host exists or the
      fallback is off, and the shell then answers 503.

      The bytes are still on Studio's origin, which Studio's own CSP trusts
      (`script-src 'self'`). So the fallback refuses (403) every request that
      says `Sec-Fetch-Site: same-origin` unless it is the shell's frame
      (`Sec-Fetch-Dest` `iframe` or `frame`): a `<script src>` injected into
      a Studio page can't load a Barkifact file. The opaque frame's own
      requests say `cross-site`, so the page itself is unaffected.

  ## The capability token

  The frame host has no session, so the URL carries a `Phoenix.Token` (its own
  salt) over `{mode, workspace, dataset, page, rev}`, valid for one hour and
  minted only by the shell after it checked the viewer. A request is served
  only when the token verifies, was minted for this mode, and names this
  host's page (or this route's id). A leaked token opens one version of one
  page for at most an hour.

  ## What is refused

    * anything but GET and HEAD (405);
    * a service worker (403): a `Service-Worker` request header, a worker
      `Sec-Fetch-Dest`, or a `sw.js`-style path. `Service-Worker-Allowed` is
      never sent, and the CSP says `worker-src 'none'`;
    * a top-level open (403, «Open this page in Barkpark»): `Sec-Fetch-Dest`
      `document`, `embed` or `object`, or any other `navigate`. A browser that
      sends no `Sec-Fetch-*` is refused a navigation (`Upgrade-Insecure-Requests`
      or an HTML `Accept`) unless its `Referer` is the Studio origin, which the
      shell's `referrerpolicy="origin"` frame sends;
    * a bad, expired or foreign token (403); a version, file or page that does
      not exist, or Barkifact off for the workspace (404);
    * a file whose content type is not on the allow-list (415).

  A top-level refusal gets core's floor CSP (`frame-ancestors 'none'`). Every
  other error on a frame route is a short, fixed text that Studio may frame
  (`error_csp/0`), so an expired link or a missing version reads as a message
  inside the shell rather than the browser's "refused to connect".

  Files are looked up in the version's manifest by exact path, never joined
  onto a filesystem path.
  """

  import Ecto.Query
  import Plug.Conn

  alias Barkpark.Content.{Document, Revision}
  alias Barkpark.Plugins.Barkifact.{Files, FramePolicy, Input, Skeleton}
  alias Barkpark.Plugins.Enablement
  alias Barkpark.Repo
  alias BarkparkWeb.SandboxHost

  @salt "barkifact frame v1"
  @max_age 3600
  @refusal "Open this page in Barkpark."

  @service_worker ~r/(?:\A|[-_.])(?:sw|service-?worker)(?:[-_.][a-z0-9]+)*\.m?js\z/i

  defdelegate sandbox_attr, to: FramePolicy
  defdelegate allowed_types, to: FramePolicy
  defdelegate csp(own), to: FramePolicy
  defdelegate error_csp, to: FramePolicy
  @doc false
  defdelegate studio_origin, to: FramePolicy

  @doc """
  Whether this instance can show a page at all: a sandbox host is configured,
  or the opaque-origin fallback is switched on (dev and test only).
  """
  def servable?, do: is_binary(SandboxHost.suffix()) or opaque_fallback?()

  @doc "Whether the opaque-origin fallback is switched on (`:barkifact_opaque_fallback`)."
  def opaque_fallback?, do: Application.get_env(:barkpark, :barkifact_opaque_fallback) == true

  @doc "Wrap a page fragment in the skeleton (`Barkpark.Plugins.Barkifact.Skeleton`)."
  defdelegate skeleton(html), to: Skeleton, as: :wrap

  @doc """
  The sandbox host label for one page: a DNS label derived from its dataset
  and id (an id may hold upper-case letters and `_`, a host label may not).
  """
  def label(dataset_id, doc_id) do
    :crypto.hash(:sha256, "#{dataset_id}/#{doc_id}")
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end

  @doc """
  The frame URL for one version of a page. Only the shell calls this, after
  it decided the viewer may see the page. Absolute on the sandbox host; a
  Studio path (the opaque-origin fallback) while none is configured.
  """
  def url(%{workspace_id: ws, dataset_id: ds, doc_id: id}, rev) when is_binary(rev) do
    claims = %{"w" => ws, "d" => ds, "i" => id, "r" => rev}

    case SandboxHost.host_for(label(ds, id)) do
      nil ->
        "/a/#{encode(id)}/frame/#{sign(claims, "opaque")}/index.html"

      host ->
        "#{FramePolicy.host_origin(host)}/t/#{sign(claims, "host")}/index.html"
    end
  end

  @doc "The shell's `frame-src` for a frame URL: its origin, or its path on Studio."
  def frame_src("/" <> _ = path),
    do: FramePolicy.studio_origin() <> String.replace(path, ~r{[^/]+/[^/]+\z}, "")

  def frame_src(url) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    FramePolicy.origin(scheme, host, port)
  end

  defp sign(claims, mode),
    do: Phoenix.Token.sign(BarkparkWeb.Endpoint, @salt, Map.put(claims, "m", mode))

  # ── Serving ───────────────────────────────────────────────────────────

  @doc "The sandbox host handler: core calls it for `<label>.<suffix>`."
  def serve(%Plug.Conn{method: method} = conn, _label) when method not in ["GET", "HEAD"],
    do: plain(conn, 405, "Method not allowed.")

  def serve(conn, label) do
    case segments(conn) do
      ["t", token | rest] ->
        own = FramePolicy.host_origin(conn.host) <> "/t/" <> token <> "/"
        respond(conn, "host", token, rest, own, &(label(&1["d"], &1["i"]) == label))

      _ ->
        refuse(conn, 404, "Not found.")
    end
  end

  @doc """
  The opaque-origin fallback on the Studio host (`/a/:id/frame/:token/*path`).
  Closed (404) while a sandbox host is configured or the fallback is off.
  """
  def serve_opaque(conn, id, token) do
    conn =
      conn
      |> configure_session(ignore: true)
      |> register_before_send(&strip_studio/1)

    cond do
      is_binary(SandboxHost.suffix()) or not opaque_fallback?() ->
        refuse(conn, 404, "Not found.")

      conn.method not in ["GET", "HEAD"] ->
        plain(conn, 405, "Method not allowed.")

      true ->
        case segments(conn) do
          ["a", _id, "frame", ^token | rest] ->
            own = FramePolicy.studio_origin() <> "/a/" <> encode(id) <> "/frame/" <> token <> "/"
            respond(conn, "opaque", token, rest, own, &(&1["i"] == id))

          _ ->
            refuse(conn, 404, "Not found.")
        end
    end
  end

  # The fallback runs on the Studio pipeline: nothing it set may leave with a
  # page's bytes.
  defp strip_studio(conn) do
    %{conn | resp_cookies: %{}}
    |> delete_resp_header("set-cookie")
    |> delete_resp_header("x-frame-options")
    |> delete_resp_header("service-worker-allowed")
  end

  # The path as the browser sent it, empty segments included, so `a//b`
  # never matches `a/b`.
  defp segments(conn) do
    conn.request_path |> String.split("/") |> tl() |> Enum.map(&URI.decode/1)
  end

  defp respond(conn, mode, token, rest, own, names_page?) do
    path = Enum.join(rest, "/")

    with :ok <- no_service_worker(conn, path),
         :ok <- framed_only(conn),
         :ok <- not_from_studio(conn, mode),
         {:ok, claims} <- verify(token, mode),
         :ok <- names_page(claims, names_page?),
         :ok <- valid_path(path),
         :ok <- enabled(claims),
         {:ok, content} <- version(claims),
         {:ok, file} <- find(content, path),
         {:ok, type} <- allowed(file),
         {:ok, bytes} <- read(file, claims) do
      body = if path == "index.html", do: Skeleton.wrap(bytes), else: bytes
      send_page(conn, own, type, body)
    else
      {:status, status, text} -> plain(conn, status, text)
      {:refuse, status, text} -> refuse(conn, status, text)
    end
  end

  defp no_service_worker(conn, path) do
    dest = header(conn, "sec-fetch-dest")

    cond do
      header(conn, "service-worker") != nil -> sw_refused()
      dest in ~w(serviceworker sharedworker worker) -> sw_refused()
      Regex.match?(@service_worker, path |> String.split("/") |> List.last()) -> sw_refused()
      true -> :ok
    end
  end

  defp sw_refused, do: {:status, 403, "Service workers are not allowed here."}

  defp framed_only(conn) do
    dest = header(conn, "sec-fetch-dest")
    mode = header(conn, "sec-fetch-mode")

    cond do
      dest in ["iframe", "frame"] -> :ok
      dest in ["document", "embed", "object", "fencedframe"] -> {:refuse, 403, @refusal}
      mode == "navigate" -> {:refuse, 403, @refusal}
      is_binary(dest) -> :ok
      navigation?(conn) and not studio_referer?(conn) -> {:refuse, 403, @refusal}
      true -> :ok
    end
  end

  # The fallback serves from Studio's own origin. Only the shell's frame may
  # load from it same-origin; a script, style or fetch from a Studio page is
  # refused, so HTML injected into Studio can't run a Barkifact file there.
  defp not_from_studio(conn, "opaque") do
    if header(conn, "sec-fetch-site") == "same-origin" and
         header(conn, "sec-fetch-dest") not in ["iframe", "frame"] do
      {:refuse, 403, "Barkifact files are not served to Barkpark itself."}
    else
      :ok
    end
  end

  defp not_from_studio(_conn, _mode), do: :ok

  # No Sec-Fetch-*: a navigation asks to upgrade insecure requests or accepts
  # HTML first; a subresource does neither.
  defp navigation?(conn) do
    header(conn, "upgrade-insecure-requests") == "1" or
      String.starts_with?(header(conn, "accept") || "", "text/html")
  end

  defp studio_referer?(conn) do
    case header(conn, "referer") do
      nil ->
        false

      referer ->
        %URI{scheme: scheme, host: host, port: port} = URI.parse(referer)
        is_binary(host) and FramePolicy.origin(scheme, host, port) == FramePolicy.studio_origin()
    end
  end

  defp verify(token, mode) do
    case Phoenix.Token.verify(BarkparkWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, %{"m" => ^mode} = claims} ->
        {:ok, claims}

      {:error, :expired} ->
        {:status, 403, "This view expired. Reload the page to see it again."}

      _ ->
        {:status, 403, "This link is not valid here."}
    end
  end

  defp names_page(claims, names_page?) do
    if names_page?.(claims), do: :ok, else: {:status, 403, "This link is for another page."}
  end

  defp valid_path("_bark/barkui.css"), do: :ok

  defp valid_path(path),
    do: if(Input.valid_path?(path), do: :ok, else: {:status, 404, "Not found."})

  defp enabled(%{"w" => workspace_id}) do
    case Enablement.effective(workspace_id)["barkifact"] do
      %{enabled: true} -> :ok
      _ -> {:status, 404, "Not found."}
    end
  end

  defp version(%{"w" => ws, "d" => ds, "i" => id, "r" => rev}) do
    doc =
      Repo.one(
        from d in Document,
          where:
            d.type == "barkifact" and d.status == "published" and d.workspace_id == ^ws and
              d.dataset_id == ^ds and d.doc_id == ^id,
          select: %{id: d.id, rev: d.rev, content: d.content}
      )

    cond do
      is_nil(doc) ->
        {:status, 404, "Not found."}

      doc.rev == rev ->
        {:ok, doc.content}

      true ->
        from(r in Revision,
          where:
            r.document_id == ^doc.id and r.rev == ^rev and r.action == "publish" and
              r.type == "barkifact",
          select: r.content,
          limit: 1
        )
        |> Repo.one()
        |> case do
          %{} = content -> {:ok, content}
          _ -> {:status, 404, "No such version."}
        end
    end
  end

  defp find(_content, "_bark/barkui.css"), do: {:ok, :barkui}

  # `index.html` is `files[0]` (inline or in the blobstore, read like any other
  # file); a document stored before that keeps it in `entry`.
  defp find(content, path) do
    files = Enum.reject([Input.index_file(content) | Input.additional_files(content)], &is_nil/1)

    case Enum.find(files, &(&1["path"] == path)) do
      nil -> {:status, 404, "Not found."}
      file -> {:ok, file}
    end
  end

  defp allowed(:barkui), do: FramePolicy.served_type("text/css")

  defp allowed(file) do
    case FramePolicy.served_type(file["contentType"]) do
      {:ok, type} -> {:ok, type}
      :error -> {:status, 415, "This file type is not served here."}
    end
  end

  defp read(:barkui, _claims), do: {:ok, Skeleton.barkui_css()}

  defp read(file, %{"d" => ds}) do
    case Files.read(file, %{dataset: %{id: ds}}) do
      {:ok, %{"text" => text}} -> {:ok, text}
      {:ok, %{"base64" => data}} -> {:ok, Base.decode64!(data)}
      {:error, :storage_unavailable} -> {:status, 503, "File storage is unavailable."}
      _ -> {:status, 404, "Not found."}
    end
  end

  # The body is the page's own stored bytes, served under a `sandbox` CSP on
  # the sandbox host or in an opaque origin, with nosniff and an allow-listed
  # type: it is untrusted by design and never runs with Studio's origin.
  defp send_page(conn, own, type, body) do
    html? = String.starts_with?(type, "text/html")

    conn
    |> FramePolicy.harden(csp(own))
    |> put_resp_header("content-type", type)
    |> put_resp_header(
      "cross-origin-resource-policy",
      if(html?, do: "same-site", else: "cross-origin")
    )
    |> cors(html?)
    |> send_resp(200, body)
  end

  # Scripts, fonts and fetches from the page's opaque origin are CORS requests
  # (`Origin: null`). The files are the page's own, reachable only with the
  # token in the URL, and no credentials are ever allowed.
  defp cors(conn, true), do: conn
  defp cors(conn, false), do: put_resp_header(conn, "access-control-allow-origin", "*")

  # An error never carries page bytes, only a short fixed text. Inside the
  # shell's frame it is framable by Studio, so the viewer reads it.
  defp plain(conn, status, text), do: send_text(conn, error_csp(), status, text)

  # A top-level refusal, or a path that is no frame route, is never framed:
  # core's floor CSP, the same as a page host with no handler.
  defp refuse(conn, status, text),
    do: send_text(conn, BarkparkWeb.Plugs.SandboxHost.floor_csp(), status, text)

  defp send_text(conn, csp, status, text) do
    conn
    |> FramePolicy.harden(csp)
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(status, text)
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value | _] -> String.downcase(String.trim(value))
      [] -> nil
    end
  end

  defp encode(id), do: URI.encode(id, &URI.char_unreserved?/1)
end
