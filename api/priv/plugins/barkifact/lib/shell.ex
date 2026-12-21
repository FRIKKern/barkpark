defmodule Barkpark.Plugins.Barkifact.Shell do
  @moduledoc """
  The share link and shell: `GET /a/:id` on the Studio host (the
  `:browser_root` bucket: the browser session, CSRF and the Strict-cookie
  bounce).

  A signed-in member sees a page they may read (their own, a page shared with
  the workspace, or any page as a workspace admin); a signed-out browser goes
  to sign in, and anyone else gets 404. The shell draws a title bar that is
  always visible (title, version picker, "Made with Barkifact"), so a page can
  never pass itself off as Barkpark, and frames one version of the page:

      <iframe sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
              allow="" referrerpolicy="origin" credentialless src="…">

  No `allow-same-origin`, forms, top navigation, downloads or modals. The src
  is the sandbox host, or the opaque-origin fallback path while none is
  configured and the fallback is switched on (dev and test,
  `Barkpark.Plugins.Barkifact.Frame`). With neither, a page the viewer may see
  answers 503 «Barkifact pages need the sandbox host».

  Theme sync: a nonce'd script reads Studio's `barkpark_theme` choice (or the
  system scheme), sets the shell's theme and the frame's `color-scheme`, and
  posts `{type: "barkpark:theme", theme}` to the frame on load and on change.
  The shell's CSP allows that script and the frame's origin, nothing else.

  `/a/:id/frame/:token/*path` is the opaque-origin fallback for the frame
  itself (`Frame.serve_opaque/3`).
  """
  use BarkparkWeb, :controller

  import Ecto.Query

  alias Barkpark.Content.{Document, Revision}
  alias Barkpark.Plugins.Barkifact.Frame
  alias Barkpark.Plugins.Enablement
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.OptionalUserSession

  @id ~r/\A[A-Za-z0-9_-]{1,64}\z/

  @theme_boot ~S|(function(){var t=null;try{t=localStorage.getItem("barkpark_theme")}catch(e){}if(t!=="light"&&t!=="dark")t=matchMedia("(prefers-color-scheme: light)").matches?"light":"dark";document.documentElement.dataset.theme=t})();|

  @theme_sync ~S"""
  (function(){
    var KEY="barkpark_theme",root=document.documentElement,frame=document.getElementById("barkifact-frame");
    function theme(){var t=null;try{t=localStorage.getItem(KEY)}catch(e){}
      return t==="light"||t==="dark"?t:(matchMedia("(prefers-color-scheme: light)").matches?"light":"dark")}
    function sync(){var t=theme();root.dataset.theme=t;frame.style.colorScheme=t;
      if(frame.contentWindow)frame.contentWindow.postMessage({type:"barkpark:theme",theme:t},"*")}
    frame.addEventListener("load",sync);
    addEventListener("storage",function(e){if(e.key===KEY)sync()});
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change",sync);
    var picker=document.getElementById("barkifact-version");
    picker.addEventListener("change",function(){picker.form.submit()});
    sync();
  })();
  """

  @style """
  :root{color-scheme:light dark;--bg:light-dark(#fff,#0a0a0a);--fg:light-dark(#0a0a0a,#f2f2f2);--muted:light-dark(#666,#999);--line:light-dark(#e0e0e0,#222)}
  :root[data-theme=light]{color-scheme:light}:root[data-theme=dark]{color-scheme:dark}
  html,body{margin:0;height:100%;background:var(--bg);color:var(--fg);font:14px/1.4 system-ui,-apple-system,"Segoe UI",sans-serif}
  body{display:flex;flex-direction:column}
  header{display:flex;flex-wrap:wrap;gap:8px 16px;align-items:center;padding:10px 16px;border-bottom:1px solid var(--line)}
  header h1{font-size:15px;margin:0;font-weight:600;overflow-wrap:anywhere}
  header form{display:flex;gap:6px;align-items:center;color:var(--muted)}
  header select,header button{font:inherit;color:inherit;background:transparent;border:1px solid var(--line);border-radius:6px;padding:2px 6px}
  .made{margin-left:auto;color:var(--muted)}
  iframe{flex:1;width:100%;border:0}
  """

  def show(conn, %{"id" => id} = params) do
    conn = OptionalUserSession.call(conn, [])

    case conn.assigns[:current_user] do
      nil ->
        redirect(conn, to: "/login?return_to=" <> URI.encode_www_form("/a/" <> id))

      user ->
        with false <- mfa_blocked?(conn, user),
             true <- Regex.match?(@id, id),
             %Document{} = doc <- find(user, id),
             true <- enabled?(doc.workspace_id),
             true <- may_view?(user, doc) do
          if Frame.servable?(),
            do: render_shell(conn, doc, params["v"]),
            else: no_sandbox_host(conn)
        else
          _ -> not_found(conn)
        end
    end
  end

  def frame(conn, %{"id" => id, "token" => token}), do: Frame.serve_opaque(conn, id, token)

  # The `LiveAuth :require_org_mfa` rule: a session born from the IdP's MFA
  # stands in for a factor; otherwise a governed user needs one enrolled.
  defp mfa_blocked?(conn, user) do
    case conn.assigns[:current_user_session] do
      %{idp_mfa: true} -> false
      _ -> BarkparkWeb.SessionIssuer.org_mfa_enrolment_blocked?(user)
    end
  end

  # A page id names no workspace: look only inside the viewer's own
  # workspaces, so a page anywhere else is a 404.
  defp find(user, id) do
    case user |> TenancyAuth.list_workspaces_for() |> Enum.map(& &1.id) do
      [] ->
        nil

      workspace_ids ->
        Repo.one(
          from d in Document,
            where:
              d.type == "barkifact" and d.status == "published" and d.doc_id == ^id and
                d.workspace_id in ^workspace_ids,
            limit: 1
        )
    end
  end

  defp enabled?(workspace_id),
    do: match?(%{enabled: true}, Enablement.effective(workspace_id)["barkifact"])

  defp may_view?(user, doc) do
    doc.owner_id == user.id or doc.content["visibility"] == "workspace" or
      TenancyAuth.authorize(user, doc.workspace_id, :admin) == :ok
  end

  defp render_shell(conn, doc, wanted) do
    versions = versions(doc)
    current = Enum.find(versions, &(&1.rev == wanted)) || hd(versions)

    src =
      Frame.url(
        %{workspace_id: doc.workspace_id, dataset_id: doc.dataset_id, doc_id: doc.doc_id},
        current.rev
      )

    nonce = BarkparkWeb.CSP.nonce()

    conn
    |> put_resp_header("content-security-policy", shell_csp(nonce, Frame.frame_src(src)))
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("cross-origin-opener-policy", "same-origin")
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("text/html", "utf-8")
    # Every interpolated value below is HTML-escaped by esc/1; the page's own
    # bytes are never in this document, only in the sandboxed frame.
    |> send_resp(200, page_html(doc, versions, current, src, nonce))
  end

  # Published versions, newest first, numbered from the oldest.
  defp versions(doc) do
    rows =
      Repo.all(
        from r in Revision,
          where:
            r.document_id == ^doc.id and r.action == "publish" and r.type == "barkifact" and
              not is_nil(r.rev),
          order_by: [asc: r.inserted_at, asc: r.id],
          select: %{rev: r.rev, title: r.title, at: r.inserted_at}
      )
      |> Enum.uniq_by(& &1.rev)

    rows =
      if Enum.any?(rows, &(&1.rev == doc.rev)),
        do: rows,
        else: rows ++ [%{rev: doc.rev, title: doc.title, at: doc.updated_at}]

    rows
    |> Enum.with_index(1)
    |> Enum.map(fn {row, n} -> Map.put(row, :number, n) end)
    |> Enum.reverse()
  end

  defp shell_csp(nonce, frame_src) do
    Enum.join(
      [
        "default-src 'none'",
        "script-src 'nonce-#{nonce}'",
        "style-src 'nonce-#{nonce}'",
        "img-src 'self' data:",
        "frame-src #{frame_src}",
        "child-src #{frame_src}",
        "frame-ancestors 'none'",
        "base-uri 'none'",
        "form-action 'self'",
        "object-src 'none'"
      ],
      "; "
    )
  end

  defp page_html(doc, versions, current, src, nonce) do
    title = esc(current.title || doc.title || "Untitled")
    action = "/a/" <> URI.encode(doc.doc_id, &URI.char_unreserved?/1)

    options =
      Enum.map_join(versions, "\n", fn v ->
        selected = if v.rev == current.rev, do: " selected", else: ""
        when_ = if v.at, do: " · " <> Calendar.strftime(v.at, "%Y-%m-%d %H:%M"), else: ""
        ~s(<option value="#{esc(v.rev)}"#{selected}>v#{v.number}#{when_}</option>)
      end)

    """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex">
    <title>#{title} · Barkifact</title>
    <script nonce="#{nonce}">#{@theme_boot}</script>
    <style nonce="#{nonce}">#{@style}</style>
    </head>
    <body>
    <header data-test-id="barkifact-shell">
      <h1 data-test-id="barkifact-title">#{title}</h1>
      <form method="get" action="#{action}">
        <label>Version
          <select name="v" id="barkifact-version" data-test-id="barkifact-versions">
    #{options}
          </select>
        </label>
        <button type="submit">Open</button>
      </form>
      <span class="made" data-test-id="barkifact-made-with">Made with Barkifact</span>
    </header>
    <iframe id="barkifact-frame" data-test-id="barkifact-frame" title="#{title}" sandbox="#{Frame.sandbox_attr()}" allow="" referrerpolicy="origin" credentialless src="#{esc(src)}"></iframe>
    <script nonce="#{nonce}">#{@theme_sync}</script>
    </body></html>
    """
  end

  defp esc(value),
    do: value |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp no_sandbox_host(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(503, "Barkifact pages need the sandbox host.")
  end

  defp not_found(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(404, "No such page.")
  end
end
