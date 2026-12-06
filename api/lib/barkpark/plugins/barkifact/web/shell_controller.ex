defmodule Barkpark.Plugins.Barkifact.Web.ShellController do
  @moduledoc """
  The share link and shell: `GET /a/:id` on the Studio host (the
  `:browser_root` bucket: the browser session, CSRF and the Strict-cookie
  bounce).

  It shows a page to a signed-in person who may see it (its owner, or an
  owner or admin of its workspace) and to nobody else: a signed-out browser
  goes to `/login`, anyone else gets 404. It draws a title bar that is always
  visible (title, version, owner, "Made with Barkifact", a version picker),
  so a page can never pass itself off as Barkpark, and frames the page from
  the sandbox host:

      <iframe sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
              allow="" referrerpolicy="no-referrer" src="https://<page>.<sandbox host>/t/…">

  No `allow-same-origin`, `allow-forms`, `allow-top-navigation`,
  `allow-downloads` or `allow-modals`. The shell's own CSP has no script at
  all; `frame-src` names only the sandbox host family.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.{Config, Pages}
  alias Barkpark.Plugins.Barkifact.Web.Frame
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @sandbox "allow-scripts allow-popups allow-popups-to-escape-sandbox"

  def sandbox_attr, do: @sandbox

  def show(conn, %{"id" => id} = params) do
    conn = BarkparkWeb.Plugs.OptionalUserSession.call(conn, [])

    case conn.assigns[:current_user] do
      nil ->
        redirect(conn, to: "/login?return_to=" <> URI.encode_www_form("/a/" <> id))

      user ->
        with false <- mfa_blocked?(conn, user),
             true <- Pages.valid_id?(id),
             {:ok, doc} <- find(user, id),
             true <- Config.enabled_for?(doc.workspace_id),
             true <- may_view?(user, doc) do
          render_shell(conn, doc, params["v"])
        else
          _ -> not_found(conn)
        end
    end
  end

  # A page id names no workspace, and core reads are workspace-scoped (a read
  # with no workspace returns nothing). So the shell looks only inside the
  # workspaces this person is a member of; a page anywhere else is a 404.
  # The `LiveAuth :require_org_mfa` rule, as the Studio pane gets it: a
  # session born from the IdP's MFA stands in for a factor; otherwise a
  # governed user needs one enrolled before seeing any page.
  defp mfa_blocked?(conn, user) do
    case conn.assigns[:current_user_session] do
      %{idp_mfa: true} -> false
      _ -> BarkparkWeb.SessionIssuer.org_mfa_enrolment_blocked?(user)
    end
  end

  defp find(user, id) do
    user
    |> TenancyAuth.list_workspaces_for()
    |> Enum.find_value({:error, :not_found}, fn ws ->
      case Content.get_document(id, "barkifact", Pages.dataset(),
             workspace_id: ws.id,
             caller_context: admin_ctx()
           ) do
        {:ok, doc} -> {:ok, doc}
        _ -> nil
      end
    end)
  end

  defp admin_ctx, do: %CallerContext{principal_type: :api_token, is_admin: true, roles: ["admin"]}

  defp may_view?(user, doc) do
    is_binary(doc.owner_id) and
      (doc.owner_id == user.id or TenancyAuth.workspace_admin?(user.id, doc.workspace_id, "user"))
  end

  defp scope(doc),
    do: [workspace_id: doc.workspace_id, project_id: doc.project_id, caller_context: admin_ctx()]

  defp render_shell(conn, doc, wanted_rev) do
    versions =
      doc.doc_id
      |> Content.list_revisions("barkifact", Pages.dataset(), scope(doc) ++ [limit: 200])
      |> Enum.filter(&(is_binary(&1.rev) and is_map(&1.content) and &1.type == "barkifact"))
      |> Enum.uniq_by(& &1.rev)

    rev =
      if is_binary(wanted_rev) and Enum.any?(versions, &(&1.rev == wanted_rev)),
        do: wanted_rev,
        else: doc.rev

    shown = Enum.find(versions, &(&1.rev == rev))
    content = if shown, do: shown.content, else: doc.content

    conn
    |> put_resp_header("content-security-policy", shell_csp())
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("text/html", "utf-8")
    |> send_resp(200, page_html(doc, content, rev, versions))
  end

  defp shell_csp do
    "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; " <>
      "frame-src #{Frame.frame_src()}; frame-ancestors 'self'; base-uri 'none'; form-action 'self'"
  end

  defp page_html(doc, content, rev, versions) do
    title = esc(content["pageTitle"] || "Untitled")
    src = Frame.url(doc, rev) || "about:blank"
    owner = owner_label(doc.owner_id)

    picker =
      versions
      |> Enum.map(fn v ->
        label = "v#{v.content["version"] || "?"}"
        cur = if v.rev == rev, do: ~s( aria-current="page"), else: ""
        ~s(<a#{cur} href="/a/#{doc.doc_id}?v=#{URI.encode_www_form(v.rev)}">#{esc(label)}</a>)
      end)
      |> Enum.join(" ")

    """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex">
    <title>#{title} · Barkifact</title>
    <style>
    :root{color-scheme:light dark;--bg:light-dark(#fff,#0a0a0a);--fg:light-dark(#0a0a0a,#f2f2f2);--muted:light-dark(#666,#999);--line:light-dark(#e0e0e0,#222)}
    html,body{margin:0;height:100%;background:var(--bg);color:var(--fg);font:14px/1.4 system-ui,-apple-system,"Segoe UI",sans-serif}
    body{display:flex;flex-direction:column}
    header{display:flex;flex-wrap:wrap;gap:8px 16px;align-items:center;padding:10px 16px;border-bottom:1px solid var(--line)}
    header h1{font-size:15px;margin:0;font-weight:600;overflow-wrap:anywhere}
    header .meta,header nav{color:var(--muted)} header nav a{color:inherit;text-decoration:none;padding:2px 6px;border-radius:6px}
    header nav a[aria-current]{color:var(--fg);outline:1px solid var(--line)}
    header .made{margin-left:auto;color:var(--muted)}
    iframe{flex:1;width:100%;border:0;background:#fff}
    </style></head>
    <body>
    <header data-test-id="barkifact-shell">
      <h1 data-test-id="barkifact-title">#{title}</h1>
      <nav aria-label="Versions" data-test-id="barkifact-versions">#{picker}</nav>
      <span class="meta" data-test-id="barkifact-owner">by #{esc(owner)}</span>
      <span class="made">Made with Barkifact, not by Barkpark</span>
    </header>
    <iframe data-test-id="barkifact-frame" title="#{title}" sandbox="#{@sandbox}" allow="" referrerpolicy="no-referrer" src="#{esc(src)}"></iframe>
    </body></html>
    """
  end

  # The owner as the viewer (the owner or a workspace admin) knows them.
  defp owner_label(owner_id) do
    case Barkpark.Accounts.get_user(owner_id) do
      %{email: email} when is_binary(email) -> email
      _ -> "a member"
    end
  rescue
    _ -> "a member"
  end

  defp esc(s), do: s |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp not_found(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(404, "No such page.")
  end
end
