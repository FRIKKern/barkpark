defmodule BarkparkWeb.Live.RemovedMemberDeskTest do
  @moduledoc """
  task-e7e9553d2d965108 (#29492 review): an admin seat deleted mid-session
  by raw SQL still read the document on the next desk click. Raw SQL sends
  no seat broadcast, and `LiveScope` re-checks a seat at mount, on a
  scope-changing patch, and on the seats topic only.

  Here the seat goes through the product's own door, `DELETE
  /w/:ws/p/:proj/v1/members/:ref` (`MemberController.delete/2` ->
  `Tenancy.Members.remove_member/3`, which announces on the workspace's
  seats topic). The removed admin's open desk is sent to /login and draws
  no document after it, a new mount is refused, and the token's API read is
  refused. Each refusal has a control: another member's removal leaves the
  desk reading.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}

  @one "SEAT-DOC-ONE"
  @two "SEAT-DOC-TWO"

  setup %{conn: conn} do
    ws = create_workspace!("seat-desk-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Posts",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        "production",
        workspace_id: ws.id,
        project_id: proj.id
      )

    {:ok, one} = create_document_in!(ws, proj, "post", %{"title" => @one}, "production")
    {:ok, two} = create_document_in!(ws, proj, "post", %{"title" => @two}, "production")

    # B, the owner who removes A through the members API.
    {b_raw, _b} = token!(ws, "owner")

    {:ok,
     conn: conn,
     ws: ws,
     b_raw: b_raw,
     one: one,
     two: two,
     desk: "/w/#{ws.slug}/p/default/d/production/studio/_desk"}
  end

  # A token holding `admin`, seated in `ws` with `role`.
  defp token!(ws, role) do
    raw = "seat-desk-" <> Ecto.UUID.generate()

    {:ok, tok} =
      Auth.create_token(raw, "seat-desk", "production", ["read", "write", "admin"], ws.id)

    {1, _} =
      Repo.update_all(
        from(m in Tenancy.Membership,
          where: m.principal_id == ^tok.id and m.principal_type == "api_token"
        ),
        set: [role: role]
      )

    {raw, tok}
  end

  defp user!(ws, role) do
    email = "seat-desk-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, role, "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    {user, raw}
  end

  defp token_conn(conn, raw), do: Plug.Test.init_test_session(conn, %{"api_token" => raw})
  defp user_conn(conn, raw), do: Plug.Test.init_test_session(conn, %{"user_session" => raw})

  defp doc_path(ctx, doc),
    do: "#{ctx.desk}/post;#{String.replace_prefix(doc.doc_id, "drafts.", "")}"

  # B's removal through the product's door.
  defp b_removes(ctx, ref, type) do
    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> ctx.b_raw)
      |> delete("/w/#{ctx.ws.slug}/p/default/v1/members/#{ref}?principal_type=#{type}")

    assert conn.status == 200, conn.resp_body
  end

  defp api_read(ctx, raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> get("/w/#{ctx.ws.slug}/p/default/v1/data/query/production/post?perspective=drafts")
  end

  for principal <- [:api_token, :user] do
    @principal principal

    test "#{principal}: the removed admin's open desk goes to /login and draws no document after it",
         ctx do
      {conn, ref} = a_admin(ctx, @principal)
      {:ok, view, _html} = live(conn, doc_path(ctx, ctx.one))
      assert render_async(view, 5_000) =~ @one, "the desk did not show the document: no test"

      b_removes(ctx, ref, @principal)

      assert_redirect(view, "/login", 2_000)
      # The next click: the socket is gone, so nothing is drawn for it.
      refute Process.alive?(view.pid)
      # The page load after the redirect is refused by the plug. The same
      # conn mounted the desk above, so a 403 here is the removal's doing.
      # (The document text loads async, so a body refute could not fail.)
      page = get(conn, doc_path(ctx, ctx.two))
      assert page.status == 403, "#{page.status}: the reload was served"
    end

    test "#{principal}: control: another member's removal leaves the admin's desk reading",
         ctx do
      {conn, _ref} = a_admin(ctx, @principal)
      {other, _} = user!(ctx.ws, "member")
      {:ok, view, _html} = live(conn, doc_path(ctx, ctx.one))

      b_removes(ctx, other.id, :user)

      _ = :sys.get_state(view.pid)
      assert Process.alive?(view.pid)
      assert render_patch(view, doc_path(ctx, ctx.two)) =~ @two
    end
  end

  test "api_token: after the removal the token's API read is refused; before it, it reads", ctx do
    {raw, tok} = token!(ctx.ws, "admin")

    before = api_read(ctx, raw)
    assert before.status == 200
    assert before.resp_body =~ @one

    b_removes(ctx, tok.id, :api_token)

    conn = api_read(ctx, raw)
    assert conn.status == 403, conn.resp_body
    refute conn.resp_body =~ @one
  end

  defp a_admin(ctx, :api_token) do
    {raw, tok} = token!(ctx.ws, "admin")
    {token_conn(ctx.conn, raw), tok.id}
  end

  defp a_admin(ctx, :user) do
    {user, raw} = user!(ctx.ws, "admin")
    {user_conn(ctx.conn, raw), user.id}
  end
end
