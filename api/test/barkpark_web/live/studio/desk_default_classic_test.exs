defmodule BarkparkWeb.Studio.DeskDefaultClassicTest do
  @moduledoc """
  task-2d8eff3351880280 — with the workspace's `desk_default` on, the
  "Classic Studio" link is a way out that holds. It carries `?classic=1`,
  which the browser's session keeps (`Plugs.DeskClassic`), and while the
  choice is set an old-shape document link opens in the old Studio instead
  of going to the desk. "Try the new desk" (`?classic=0`) clears the choice.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Studio.DeskDefault

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddc-#{n}", name: "Desk classic #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    ws = ws |> Ecto.Changeset.change(settings: %{"desk_default" => true}) |> Repo.update!()
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    id = "ddc-post-#{n}"

    {:ok, _} =
      Content.upsert_document(
        "post",
        %{"doc_id" => id, "title" => "A post", "content" => %{}},
        @dataset,
        Keyword.put(scope, :source, :api)
      )

    raw = "ddc-admin-" <> Ecto.UUID.generate()
    default_ws = Tenancy.get_default_workspace()

    {:ok, token} =
      Auth.create_token(raw, "ddc-admin", @dataset, ["read", "write", "admin"], default_ws.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin")
    admin = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    studio = "/w/#{ws.slug}/p/default/d/#{@dataset}/studio"

    {:ok,
     admin: admin,
     ws: ws,
     token: token,
     id: id,
     studio: studio,
     doc: "#{studio}/post/#{id}",
     desk: studio <> "/_desk"}
  end

  defp create_desk_workspace!(token, suffix) do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddc-#{suffix}", name: "Desk classic #{suffix}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    ws = ws |> Ecto.Changeset.change(settings: %{"desk_default" => true}) |> Repo.update!()
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    id = "ddc-post-#{suffix}"

    {:ok, _} =
      Content.upsert_document(
        "post",
        %{"doc_id" => id, "title" => "A post", "content" => %{}},
        @dataset,
        Keyword.put(scope, :source, :api)
      )

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin")
    studio = "/w/#{ws.slug}/p/default/d/#{@dataset}/studio"
    %{ws: ws, id: id, studio: studio, doc: "#{studio}/post/#{id}", desk: studio <> "/_desk"}
  end

  defp structure_tab(view) do
    view
    |> element(~s(a[data-test-id="top-menu-tab"][aria-label="Structure"]))
    |> render()
  end

  # Follow a link as the browser does: a page load, then the next request
  # carries the cookie it set.
  defp follow(conn, href), do: conn |> get(href) |> recycle()

  test "after Classic Studio, an admin opening a document stays in the old Studio", ctx do
    {:ok, desk, _html} = live(ctx.admin, ctx.desk)
    classic = desk |> element("#dk-help-menu a[data-desk-classic]") |> render()
    [href] = Regex.run(~r/href="([^"]+)"/, classic, capture: :all_but_first)
    assert href == ctx.studio <> "?classic=1"

    conn = follow(ctx.admin, href)
    assert {:ok, _view, _html} = live(conn, ctx.doc)

    # The old Studio rewrites this stale list path to its own canonical one;
    # it does not send it to the desk.
    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, "#{ctx.studio}/content/post/#{ctx.id}")

    assert to == ctx.doc
  end

  test "a document URL that carries ?classic=1 consumes it, redirects cleanly, and opens in the old Studio",
       ctx do
    res = get(ctx.admin, ctx.doc <> "?classic=1")
    assert redirected_to(res) == ctx.doc
    assert DeskDefault.classic?(get_session(res), ctx.ws)
    assert {:ok, _view, _html} = live(recycle(res), ctx.doc)
  end

  test "Try the new desk clears the choice: the next document link goes to the desk", ctx do
    conn = ctx.admin |> follow(ctx.studio <> "?classic=1") |> follow(ctx.desk <> "?classic=0")

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ctx.doc)
    assert to == "#{ctx.desk}/post;#{ctx.id}"
  end

  test "without the choice, a document link still goes to the desk", ctx do
    conn = follow(ctx.admin, ctx.studio <> "?classic=yes")

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ctx.doc)
    assert to == "#{ctx.desk}/post;#{ctx.id}"
  end

  test "the session choice: only 1 sets it, only 0 clears it (per workspace)", ctx do
    set = get(ctx.admin, ctx.studio <> "?classic=1")
    assert redirected_to(set) == ctx.studio
    assert DeskDefault.classic?(get_session(set), ctx.ws)

    kept = set |> recycle() |> get(ctx.studio <> "?lang=nb")
    assert kept.status == 200
    assert DeskDefault.classic?(get_session(kept), ctx.ws)

    cleared = kept |> recycle() |> get(ctx.studio <> "?classic=0")
    assert redirected_to(cleared) == ctx.studio
    refute DeskDefault.classic?(get_session(cleared), ctx.ws)
  end

  test "when Classic is active, the active Structure tab stays in Classic Studio", ctx do
    conn = follow(ctx.admin, ctx.studio <> "?classic=1")

    {:ok, view, _html} = live(conn, ctx.studio)
    tab = structure_tab(view)
    assert tab =~ ~s(aria-current="page")
    assert [ctx.studio] == Regex.run(~r/href="([^"]+)"/, tab, capture: :all_but_first)

    {:ok, doc_view, _html} = live(conn, ctx.doc)
    doc_tab = structure_tab(doc_view)
    assert doc_tab =~ ~s(aria-current="page")
    assert [ctx.studio] == Regex.run(~r/href="([^"]+)"/, doc_tab, capture: :all_but_first)
  end

  test "Classic preference is scoped per workspace and does not carry to workspace B", ctx do
    other = create_desk_workspace!(ctx.token, "other-#{System.unique_integer([:positive])}")

    conn = follow(ctx.admin, ctx.studio <> "?classic=1")

    # Workspace A stays in Classic Studio.
    assert {:ok, view_a, _html} = live(conn, ctx.doc)

    assert [ctx.studio] ==
             Regex.run(~r/href="([^"]+)"/, structure_tab(view_a), capture: :all_but_first)

    # Workspace B has no Classic choice: its Structure tab and old-format doc link stay on Desk.
    {:ok, view_b, _html} = live(conn, other.studio)

    assert [other.desk] ==
             Regex.run(~r/href="([^"]+)"/, structure_tab(view_b), capture: :all_but_first)

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, other.doc)
    assert to == "#{other.desk}/post;#{other.id}"

    # Clearing Classic in workspace B does not clear Classic in workspace A.
    conn_after_b_clear = follow(conn, other.desk <> "?classic=0")
    assert {:ok, _view_a2, _html} = live(conn_after_b_clear, ctx.doc)
  end

  test "?classic=1 consumes preference and redirects to stripped URL preserving other params byte-for-byte",
       ctx do
    res = get(ctx.admin, ctx.studio <> "?a=1%202&classic=1&b=c+d&flag&b=e")
    assert redirected_to(res) == ctx.studio <> "?a=1%202&b=c+d&flag&b=e"

    # Reloading the stripped URL after later clearing via ?classic=0 does not re-enable Classic.
    cleared = res |> recycle() |> follow(ctx.desk <> "?classic=0")
    reloaded = cleared |> get(redirected_to(res))
    assert reloaded.status == 200
    assert {:error, {:live_redirect, %{to: to}}} = live(recycle(reloaded), ctx.doc)
    assert to == "#{ctx.desk}/post;#{ctx.id}"
  end

  test "?classic=0 on a document URL strips classic and forwards other query params byte-for-byte to /_desk",
       ctx do
    conn = follow(ctx.admin, ctx.studio <> "?classic=1")

    res = get(conn, ctx.doc <> "?foo=bar%20baz&classic=0&z=1+2")
    assert redirected_to(res) == ctx.doc <> "?foo=bar%20baz&z=1+2"

    assert {:error, {:live_redirect, %{to: to}}} = live(recycle(res), redirected_to(res))
    assert to == "#{ctx.desk}/post;#{ctx.id}?foo=bar%20baz&z=1+2"
  end

  test "legacy scalar session value is ignored and cleanly migrated or cleared", ctx do
    legacy = %{DeskDefault.classic_key() => true}
    refute DeskDefault.classic?(legacy, ctx.ws)

    # ?classic=1 migrates legacy scalar to workspace-scoped list
    migrated =
      ctx.admin
      |> Plug.Test.init_test_session(%{DeskDefault.classic_key() => true})
      |> get(ctx.studio <> "?classic=1")

    assert redirected_to(migrated) == ctx.studio
    assert get_session(migrated, DeskDefault.classic_key()) == [ctx.ws.id]

    # ?classic=0 deletes legacy scalar cleanly
    cleaned =
      ctx.admin
      |> Plug.Test.init_test_session(%{DeskDefault.classic_key() => true})
      |> get(ctx.studio <> "?classic=0")

    assert redirected_to(cleaned) == ctx.studio
    assert get_session(cleaned, DeskDefault.classic_key()) == nil
  end

  test "per-workspace Classic session list is bounded and deduplicated MRU" do
    max = DeskDefault.max_classic_workspaces()

    list =
      Enum.reduce(1..(max + 5), nil, fn i, acc ->
        {:ok, next} = DeskDefault.put_classic(acc, "ws-#{i}")
        next
      end)

    assert length(list) == max
    assert hd(list) == "ws-#{max + 5}"
    refute "ws-1" in list

    # Re-selecting an existing workspace moves it to the head without growing the list.
    {:ok, bumped} = DeskDefault.put_classic(list, "ws-6")
    assert length(bumped) == max
    assert hd(bumped) == "ws-6"
    assert Enum.uniq(bumped) == bumped
  end

  test "strip_classic_query removes classic (including percent-encoded) while preserving other params byte-for-byte" do
    assert DeskDefault.strip_classic_query(nil) == nil
    assert DeskDefault.strip_classic_query("") == nil
    assert DeskDefault.strip_classic_query("classic=1") == nil
    assert DeskDefault.strip_classic_query("classic=0") == nil
    assert DeskDefault.strip_classic_query("%63lassic=1&foo=bar%20baz") == "foo=bar%20baz"

    assert DeskDefault.strip_classic_query("a=1%202&classic=0&b=c+d&flag&a=3&classic=1") ==
             "a=1%202&b=c+d&flag&a=3"
  end

  test "DeskClassic never redirects non-GET requests or off-origin paths", ctx do
    post_conn =
      Plug.Test.conn(:post, ctx.studio <> "?classic=1")
      |> Plug.Test.init_test_session(%{})
      |> Plug.Conn.assign(:current_workspace, ctx.ws)
      |> BarkparkWeb.Plugs.DeskClassic.call([])

    refute post_conn.halted
    assert post_conn.status == nil
    refute DeskDefault.classic?(get_session(post_conn), ctx.ws)

    for bad_path <- [
          "//evil.com/w/x/p/y/d/z/studio",
          "/\\evil.com/studio",
          "/%09/evil.example",
          "/studio\r\nSet-Cookie: evil=1",
          "/studio\0null",
          "https://evil.example/studio"
        ] do
      evil_conn =
        Plug.Test.conn(:get, "/studio?classic=1")
        |> Map.put(:request_path, bad_path)
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.assign(:current_workspace, ctx.ws)
        |> BarkparkWeb.Plugs.DeskClassic.call([])

      refute evil_conn.halted
      assert evil_conn.status == nil
    end
  end

  test "all 12 HEAD toggle combinations return 200 and never mutate Classic session state",
       ctx do
    routes = [ctx.studio, ctx.desk, ctx.doc]
    toggles = ["?classic=1", "?classic=0"]
    unset_conn = follow(ctx.admin, ctx.desk)

    # 6 combinations with Classic unset: every {studio, desk, doc} x {?classic=1, ?classic=0}
    # returns 200, empty Location, zero Set-Cookie writes, and leaves Classic unset.
    for path <- routes, toggle <- toggles do
      res = head(unset_conn, path <> toggle)

      assert res.status == 200,
             "expected 200 for HEAD #{path}#{toggle} (Classic unset), got #{res.status}"

      assert Plug.Conn.get_resp_header(res, "location") == []
      assert Plug.Conn.get_resp_header(res, "set-cookie") == []
      refute DeskDefault.classic?(get_session(res), ctx.ws)
      refute BarkparkWeb.Plugs.Head.head_request?()
    end

    # Follow-up navigation after HEAD ?classic=1 on studio and doc still routes to Desk.
    for path <- [ctx.studio, ctx.doc] do
      res = head(unset_conn, path <> "?classic=1")
      assert {:error, {:live_redirect, %{to: to}}} = live(recycle(res), ctx.doc)
      assert to == "#{ctx.desk}/post;#{ctx.id}"
    end

    # 6 combinations with Classic set: enable Classic via a real GET (and follow the
    # redirect as a browser does so the session already carries its CSRF token), then
    # verify every {studio, desk, doc} x {?classic=1, ?classic=0} returns 200, empty
    # Location, zero Set-Cookie writes, and keeps Classic set.
    classic_conn = ctx.admin |> follow(ctx.studio <> "?classic=1") |> follow(ctx.studio)

    for path <- routes, toggle <- toggles do
      res = head(classic_conn, path <> toggle)

      assert res.status == 200,
             "expected 200 for HEAD #{path}#{toggle} (Classic set), got #{res.status}"

      assert Plug.Conn.get_resp_header(res, "location") == []
      assert Plug.Conn.get_resp_header(res, "set-cookie") == []
      assert DeskDefault.classic?(get_session(res), ctx.ws)
      refute BarkparkWeb.Plugs.Head.head_request?()
    end

    # Follow-up navigation after HEAD ?classic=0 on desk and doc still stays in Classic Studio.
    for path <- [ctx.desk, ctx.doc] do
      res = head(classic_conn, path <> "?classic=0")
      assert {:ok, _view, _html} = live(recycle(res), ctx.doc)
    end

    # Plain HEAD <doc> (no ?classic= query, Classic unset) still matches GET <doc>:
    # 302 -> /_desk/post;<id> without setting Classic or writing a session cookie.
    plain_head = head(unset_conn, ctx.doc)
    assert plain_head.status == 302
    assert redirected_to(plain_head) == "#{ctx.desk}/post;#{ctx.id}"
    assert Plug.Conn.get_resp_header(plain_head, "set-cookie") == []
    refute DeskDefault.classic?(get_session(plain_head), ctx.ws)
    refute BarkparkWeb.Plugs.Head.head_request?()

    # Real GET <doc>?classic=0 (Classic unset) still strips classic and redirects cleanly to Desk.
    get_clear = get(unset_conn, ctx.doc <> "?classic=0")
    assert redirected_to(get_clear) == ctx.doc
    refute DeskDefault.classic?(get_session(get_clear), ctx.ws)

    assert {:error, {:live_redirect, %{to: to}}} =
             live(recycle(get_clear), redirected_to(get_clear))

    assert to == "#{ctx.desk}/post;#{ctx.id}"

    # Stale HEAD process flag (e.g. if an earlier HEAD raised before before_send) is cleared
    # on the next non-HEAD request.
    _unreturned_head = Plug.Test.conn(:head, ctx.doc) |> BarkparkWeb.Plugs.Head.call([])
    assert BarkparkWeb.Plugs.Head.head_request?()
    _next_get = Plug.Test.conn(:get, ctx.doc) |> BarkparkWeb.Plugs.Head.call([])
    refute BarkparkWeb.Plugs.Head.head_request?()
  end

  test "valid queries containing /%09 or %5C redirect 302 cleanly without 500 in DeskClassic and doc_redirect",
       ctx do
    # DeskClassic ?classic=1 with label=chapter/%09notes
    set_tab = get(ctx.admin, ctx.studio <> "?classic=1&label=chapter/%09notes")
    assert redirected_to(set_tab) == ctx.studio <> "?label=chapter/%09notes"
    assert DeskDefault.classic?(get_session(set_tab), ctx.ws)

    followed_set = set_tab |> recycle() |> get(redirected_to(set_tab))
    assert followed_set.status == 200

    # DeskClassic ?classic=0 with label=chapter/%09notes
    clear_tab =
      followed_set |> recycle() |> get(ctx.studio <> "?classic=0&label=chapter/%09notes")

    assert redirected_to(clear_tab) == ctx.studio <> "?label=chapter/%09notes"
    refute DeskDefault.classic?(get_session(clear_tab), ctx.ws)

    followed_clear = clear_tab |> recycle() |> get(redirected_to(clear_tab))
    assert followed_clear.status == 200

    # DeskClassic ?classic=1 with foo=a%5Cb
    set_bs = get(ctx.admin, ctx.studio <> "?classic=1&foo=a%5Cb")
    assert redirected_to(set_bs) == ctx.studio <> "?foo=a%5Cb"
    assert (set_bs |> recycle() |> get(redirected_to(set_bs))).status == 200

    # DeskDefault.doc_redirect with label=chapter/%09notes (Classic unset)
    doc_tab = get(ctx.admin, ctx.doc <> "?label=chapter/%09notes")
    assert redirected_to(doc_tab) == "#{ctx.desk}/post;#{ctx.id}?label=chapter/%09notes"
    assert (doc_tab |> recycle() |> get(redirected_to(doc_tab))).status == 200

    # DeskDefault.doc_redirect with foo=a%5Cb (Classic unset)
    doc_bs = get(ctx.admin, ctx.doc <> "?foo=a%5Cb")
    assert redirected_to(doc_bs) == "#{ctx.desk}/post;#{ctx.id}?foo=a%5Cb"
    assert (doc_bs |> recycle() |> get(redirected_to(doc_bs))).status == 200

    # Full ?classic=0 -> doc_redirect -> desk 200 chain with label=chapter/%09notes
    classic_conn = follow(ctx.admin, ctx.studio <> "?classic=1")
    step1 = get(classic_conn, ctx.doc <> "?classic=0&label=chapter/%09notes")
    assert redirected_to(step1) == ctx.doc <> "?label=chapter/%09notes"
    step2 = step1 |> recycle() |> get(redirected_to(step1))
    assert redirected_to(step2) == "#{ctx.desk}/post;#{ctx.id}?label=chapter/%09notes"
    step3 = step2 |> recycle() |> get(redirected_to(step2))
    assert step3.status == 200
  end

  test "DeskClassic falls back cleanly to bare path when raw query has control bytes or whitespace",
       ctx do
    for bad_query <- [
          "classic=1&bad=a\r\nX-Injected: 1",
          "classic=1&bad=a\tb",
          "classic=1&bad=a b",
          "classic=1&bad=a\0b",
          "classic=1&bad=a#frag",
          "classic=1&bad=æ"
        ] do
      conn =
        Plug.Test.conn(:get, ctx.studio)
        |> Map.put(:query_string, bad_query)
        |> Plug.Test.init_test_session(%{})
        |> Plug.Conn.assign(:current_workspace, ctx.ws)
        |> BarkparkWeb.Plugs.DeskClassic.call([])

      assert conn.halted
      assert redirected_to(conn) == ctx.studio
    end
  end
end
