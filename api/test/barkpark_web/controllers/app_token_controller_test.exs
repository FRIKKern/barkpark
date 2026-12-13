defmodule BarkparkWeb.AppTokenControllerTest do
  @moduledoc """
  Mobile charter D4/D5/D9 — the app-token exchange, instance half.

  `POST /v1/auth/app-tokens` is admin-bearer-gated (the `mint_login_ticket`
  idiom), JIT-provisions the cloud identity as a workspace MEMBER, and mints a
  member-shaped `[read,write,chat]` token via the EXISTING `Auth.create_token/5`
  (atomic token + role=member membership — no new mint primitive).

  The cross-tenant block is the D19a shape cloned from
  `chat_controller_test.exs` "cross-tenant isolation": two workspaces, two
  MINTED app tokens, wrong-tenant reads join the not-found oracle, the owner
  still reads its own, and a `:global` admin retains instance-wide authority.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.OperatorAllowlistFixtures
  import Barkpark.TenancyFixtures

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Membership

  import Ecto.Query

  @dataset "production"

  setup do
    # The cross-tenant block drives /v1/chat with the minted tokens — same
    # fake-CLI + demo-off flips as chat_controller_test.exs, so session create
    # works without a real `claude` and RequireChatAccess is live.
    prev = Application.get_env(:barkpark, :claude_chat)
    prev_demo = Application.get_env(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    Application.put_env(:barkpark, :public_demo_studio, false)

    on_exit(fn ->
      # Restore the node-global env FIRST: with studio_chat off there is no
      # RuntimeSupervisor, and a raise in the reap below used to skip these
      # restores, leaving public_demo_studio false for every later Studio test.
      if prev,
        do: Application.put_env(:barkpark, :claude_chat, prev),
        else: Application.delete_env(:barkpark, :claude_chat)

      Application.put_env(:barkpark, :public_demo_studio, prev_demo)

      if Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
        Barkpark.StudioChat.RuntimeSupervisor
        |> DynamicSupervisor.which_children()
        |> Enum.each(fn
          {_, pid, _, _} when is_pid(pid) ->
            DynamicSupervisor.terminate_child(Barkpark.StudioChat.RuntimeSupervisor, pid)

          _ ->
            :ok
        end)
      end
    end)

    admin = "app-token-admin-#{System.unique_integer([:positive])}"
    reader = "app-token-reader-#{System.unique_integer([:positive])}"
    {:ok, admin_tok} = Auth.create_token(admin, "app-admin", @dataset, ["read", "write", "admin"])
    {:ok, _} = Auth.create_token(reader, "app-reader", @dataset, ["read"])
    # This admin stands in for the Cloud control plane's stored credential,
    # which mints for other users into workspaces it holds no seat in: the
    # platform operator's mint, so it is on the operator allowlist.
    list_operator!(admin_tok)

    %{admin: admin, reader: reader}
  end

  defp as(conn, raw) do
    conn
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp json_conn(raw), do: as(scoped_conn(), raw)

  defp unique_email, do: "mobile-#{System.unique_integer([:positive])}@example.com"

  defp mint(bearer, body) do
    json_conn(bearer) |> post("/v1/auth/app-tokens", Jason.encode!(body))
  end

  defp memberships(ws_id, principal_id) do
    Repo.all(
      from(m in Membership,
        where: m.workspace_id == ^ws_id and m.principal_id == ^principal_id
      )
    )
  end

  describe "admin gate (mint_login_ticket idiom)" do
    test "no bearer → 401" do
      conn =
        scoped_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/v1/auth/app-tokens", Jason.encode!(%{email: unique_email()}))

      assert json_response(conn, 401)
    end

    test "a non-admin bearer gets the SAME generic unauthorized as an invalid one (no tier oracle)",
         %{reader: reader} do
      ws = create_workspace!()

      lesser =
        mint(reader, %{email: unique_email(), workspace: ws.slug}) |> json_response(401)

      invalid =
        mint("not-a-real-token", %{email: unique_email(), workspace: ws.slug})
        |> json_response(401)

      assert lesser["error"]["code"] == invalid["error"]["code"]
    end
  end

  describe "mint — JIT member + member-shaped workspace-bound token (D4/D5/D9)" do
    test "201 mints [read,write,chat] bound to the workspace; user JIT-provisioned as member; token membership row is role=member",
         %{admin: admin} do
      ws = create_workspace!()
      email = unique_email()

      assert Accounts.get_user_by_email(email) == nil

      body =
        mint(admin, %{email: email, workspace: ws.slug, provision_seat: true})
        |> json_response(201)

      assert "bpapp_" <> _ = body["token"]
      assert body["workspace_id"] == ws.id
      assert body["permissions"] == ["read", "write", "chat"]
      assert body["expires_at"] == nil
      refute "admin" in body["permissions"]

      # JIT identity: the user exists, confirmed, with a MEMBER seat (D5).
      user = Accounts.get_user_by_email(email)
      assert user != nil
      assert user.confirmed_at != nil

      assert [user_seat] = memberships(ws.id, user.id)
      assert user_seat.role == "member"
      assert user_seat.principal_type == "user"

      # The minted credential verifies and is member-shaped ROW-LEVEL (D9):
      # workspace-bound, [read,write,chat], and its membership row is
      # role=member / principal_type=api_token — never admin.
      assert {:ok, minted} = Auth.verify_token(body["token"])
      assert minted.workspace_id == ws.id
      assert Enum.sort(minted.permissions) == ["chat", "read", "write"]
      refute Auth.has_permission?(minted, "admin")

      assert [token_seat] = memberships(ws.id, minted.id)
      assert token_seat.role == "member"
      assert token_seat.principal_type == "api_token"
    end

    test "second mint for the same email reuses the identity — no duplicate user, no duplicate seat",
         %{admin: admin} do
      ws = create_workspace!()
      email = unique_email()

      first =
        mint(admin, %{email: email, workspace: ws.slug, provision_seat: true})
        |> json_response(201)

      second =
        mint(admin, %{email: email, workspace: ws.slug, provision_seat: true})
        |> json_response(201)

      # Two DISTINCT credentials (each device gets its own token)...
      assert first["token"] != second["token"]

      # ...but ONE identity and ONE member seat for the user.
      user = Accounts.get_user_by_email(email)
      assert [_one_seat] = memberships(ws.id, user.id)
    end

    test "workspace accepts an id as well as a slug", %{admin: admin} do
      ws = create_workspace!()

      body =
        mint(admin, %{email: unique_email(), workspace: ws.id, provision_seat: true})
        |> json_response(201)

      assert body["workspace_id"] == ws.id
    end

    test "permissions may narrow within the allowlist but keep canonical order",
         %{admin: admin} do
      ws = create_workspace!()

      body =
        mint(admin, %{
          email: unique_email(),
          workspace: ws.slug,
          provision_seat: true,
          permissions: ["chat", "read"]
        })
        |> json_response(201)

      assert body["permissions"] == ["read", "chat"]
    end
  end

  describe "fail-closed validation" do
    test "missing / blank / non-email email → 422", %{admin: admin} do
      ws = create_workspace!()

      for bad <- [%{}, %{email: ""}, %{email: "   "}, %{email: "not-an-email"}] do
        conn = mint(admin, Map.put(bad, :workspace, ws.slug))
        assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      end
    end

    test "admin (or any off-allowlist permission) is unmintable → 422, no token created",
         %{admin: admin} do
      ws = create_workspace!()
      email = unique_email()

      for perms <- [["read", "admin"], ["admin"], ["read", "delete"], [], "read"] do
        conn = mint(admin, %{email: email, workspace: ws.slug, permissions: perms})
        assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      end

      # Nothing was JIT-provisioned on the rejected legs.
      assert Accounts.get_user_by_email(email) == nil
    end

    test "unknown workspace → 422; absent workspace falls back to the Default Workspace; no Default at all → 422 (never an unbound token)",
         %{admin: admin} do
      unknown =
        mint(admin, %{
          email: unique_email(),
          workspace: "no-such-workspace-#{System.unique_integer([:positive])}"
        })

      assert json_response(unknown, 422)["error"]["code"] == "unprocessable"

      # The migration backfill seeds a Default Workspace — an absent
      # `workspace` binds there (guerrilla's live shape).
      default_ws = Barkpark.Tenancy.get_default_workspace()
      assert default_ws != nil

      absent = mint(admin, %{email: unique_email()}) |> json_response(201)
      assert absent["workspace_id"] == default_ws.id

      # With NO Default Workspace resolvable the fallback fails CLOSED: a
      # workspace-less [read,write,chat] token is the tenant-less credential
      # this endpoint must never mint. (Rename inside the sandbox — rolled back.)
      #
      # The rename alone stopped hiding it at task-566dc5be4871353b: the seat is
      # `workspaces.is_default` now, not the slug, so the seat is cleared through
      # the shared fixture and the rename only frees the name.
      default_ws
      |> Ecto.Changeset.change(slug: "default-hidden-#{System.unique_integer([:positive])}")
      |> Repo.update!()

      vacate_default_seat!()

      hidden = mint(admin, %{email: unique_email()})
      assert json_response(hidden, 422)["error"]["code"] == "unprocessable"
    end
  end

  describe "#36383 — a named workspace mints only for an existing member" do
    # A user with an account and a seat somewhere ELSE on the instance — the
    # Barkever shape: a cloud identity the box already knows.
    defp seated_user!(ws, role) do
      email = unique_email()
      user = Barkpark.Sso.find_or_create_user(email)
      {:ok, _} = Barkpark.Tenancy.Auth.create_membership(ws.id, user.id, role, "user")
      {email, user}
    end

    defp all_memberships_of(principal_id) do
      Repo.all(from(m in Membership, where: m.principal_id == ^principal_id))
    end

    defp doc_status(raw, ws, proj) do
      json_conn(raw)
      |> get(
        "/w/#{ws.slug}/p/#{proj.slug}/v1/data/doc/#{@dataset}/post/post-36383?perspective=drafts"
      )
      |> Map.fetch!(:status)
    end

    test "default unchanged: no workspace JIT-seats the user in the Default Workspace",
         %{admin: admin} do
      default_ws = Barkpark.Tenancy.get_default_workspace()
      email = unique_email()

      body = mint(admin, %{email: email}) |> json_response(201)

      assert body["workspace_id"] == default_ws.id
      assert body["seat"] == "provisioned"
      user = Accounts.get_user_by_email(email)
      assert [%{role: "member", principal_type: "user"}] = memberships(default_ws.id, user.id)
    end

    test "naming the Default Workspace does not self-seat: same 422 as an unknown workspace",
         %{admin: admin} do
      default_ws = Barkpark.Tenancy.get_default_workspace()

      strip = fn conn ->
        conn |> json_response(422) |> update_in(["error"], &Map.delete(&1, "request_id"))
      end

      unknown =
        mint(admin, %{
          email: unique_email(),
          workspace: "no-such-ws-#{System.unique_integer([:positive])}"
        })

      for name <- [default_ws.slug, default_ws.id] do
        stranger = unique_email()
        conn = mint(admin, %{email: stranger, workspace: name})

        assert strip.(conn) == strip.(unknown)
        assert Accounts.get_user_by_email(stranger) == nil
      end

      # A user the box knows, seated elsewhere, gets no Default seat either.
      {email, user} = seated_user!(create_workspace!(), "member")
      conn = mint(admin, %{email: email, workspace: default_ws.slug})
      assert strip.(conn) == strip.(unknown)
      assert memberships(default_ws.id, user.id) == []

      # An existing Default member still mints there, and is not re-seated.
      {member_email, _} = seated_user!(default_ws, "member")

      body =
        mint(admin, %{email: member_email, workspace: default_ws.slug}) |> json_response(201)

      assert body["workspace_id"] == default_ws.id
      assert body["seat"] == "existing"
    end

    test "the declared provisioning workspace (Cloud's bootstrap mint) still JIT-seats",
         %{admin: admin} do
      ws = create_workspace!()
      email = unique_email()

      body =
        mint(admin, %{email: email, workspace: ws.slug, provision_seat: true})
        |> json_response(201)

      assert body["seat"] == "provisioned"
      assert [%{role: "member"}] = memberships(ws.id, Accounts.get_user_by_email(email).id)
    end

    test "a member of the named workspace gets a token bound there; nothing is seated",
         %{admin: admin} do
      ws = create_workspace!()

      for role <- ~w(member admin owner) do
        {email, user} = seated_user!(ws, role)
        before = all_memberships_of(user.id)

        body = mint(admin, %{email: email, workspace: ws.slug}) |> json_response(201)

        assert body["workspace_id"] == ws.id
        assert body["seat"] == "existing"
        assert body["permissions"] == ["read", "write", "chat"]
        refute "admin" in body["permissions"]
        assert all_memberships_of(user.id) == before

        assert {:ok, minted} = Auth.verify_token(body["token"])
        assert minted.workspace_id == ws.id
        refute Auth.has_permission?(minted, "admin")
      end
    end

    test "by id as well as by slug", %{admin: admin} do
      ws = create_workspace!()
      {email, _user} = seated_user!(ws, "member")

      body = mint(admin, %{email: email, workspace: ws.id}) |> json_response(201)
      assert body["workspace_id"] == ws.id
    end

    test "not a member → refused, and no user, seat or token is created", %{admin: admin} do
      ws = create_workspace!()
      elsewhere = create_workspace!()

      # A known user seated in another workspace...
      {email, user} = seated_user!(elsewhere, "member")
      before = all_memberships_of(user.id)
      conn = mint(admin, %{email: email, workspace: ws.slug})
      assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      assert all_memberships_of(user.id) == before
      assert memberships(ws.id, user.id) == []

      # ...and an email the instance has never seen: no user row either.
      stranger = unique_email()
      conn = mint(admin, %{email: stranger, workspace: ws.slug})
      assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      assert Accounts.get_user_by_email(stranger) == nil

      assert Repo.all(
               from(t in Barkpark.Auth.ApiToken,
                 where: t.workspace_id == ^ws.id and like(t.label, "app:%")
               )
             ) == []
    end

    test "a seat below member (contributor) is refused like a stranger", %{admin: admin} do
      ws = create_workspace!()
      {email, user} = seated_user!(ws, "contributor")

      conn = mint(admin, %{email: email, workspace: ws.slug})
      assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      assert [%{role: "contributor"}] = memberships(ws.id, user.id)
    end

    test "an unknown workspace gets the byte-identical refusal (no existence oracle)",
         %{admin: admin} do
      ws = create_workspace!()
      {email, _user} = seated_user!(create_workspace!(), "member")

      not_member = mint(admin, %{email: email, workspace: ws.slug})

      unknown =
        mint(admin, %{email: email, workspace: "no-such-ws-#{System.unique_integer([:positive])}"})

      # Byte-identical bar the per-request id.
      strip = fn conn ->
        conn |> json_response(422) |> update_in(["error"], &Map.delete(&1, "request_id"))
      end

      assert strip.(not_member) == strip.(unknown)
    end

    test "provision_seat must be a boolean", %{admin: admin} do
      ws = create_workspace!()
      email = unique_email()

      for bad <- ["true", 1, %{}] do
        conn = mint(admin, %{email: email, workspace: ws.slug, provision_seat: bad})
        assert json_response(conn, 422)["error"]["code"] == "unprocessable"
      end

      assert Accounts.get_user_by_email(email) == nil
    end

    test "the token reads in its own workspace and is refused in another", %{admin: admin} do
      ws = create_workspace!()
      other = create_workspace!()
      proj = create_project!(ws)
      other_proj = create_project!(other)

      Barkpark.Content.upsert_schema(
        %{"name" => "post", "title" => "Post", "visibility" => "private", "fields" => []},
        @dataset
      )

      for {w, p} <- [{ws, proj}, {other, other_proj}] do
        create_document_in!(w, p, "post", %{"doc_id" => "post-36383"}, @dataset)
      end

      {email, _user} = seated_user!(ws, "member")

      raw =
        mint(admin, %{email: email, workspace: ws.slug})
        |> json_response(201)
        |> Map.fetch!("token")

      assert doc_status(raw, ws, proj) == 200
      assert doc_status(raw, other, other_proj) in [403, 404]
    end

    test "the mint audit names the workspace and the seat kind", %{admin: admin} do
      ws = create_workspace!()
      {email, user} = seated_user!(ws, "member")

      body = mint(admin, %{email: email, workspace: ws.slug}) |> json_response(201)
      {:ok, minted} = Auth.verify_token(body["token"])

      event =
        Repo.one!(
          from(e in Barkpark.Audit.Event,
            where: e.action == "app_token_minted" and e.subject == ^minted.id
          )
        )

      assert event.workspace_id == ws.id
      assert event.actor_id == user.id
      assert event.metadata["seat"] == "existing"
    end
  end

  describe "#36383 — POST /v1/auth/app-tokens/member never seats anyone" do
    defp mint_member(bearer, body) do
      json_conn(bearer) |> post("/v1/auth/app-tokens/member", Jason.encode!(body))
    end

    # Byte-identical bar the per-request id.
    defp refusal(conn),
      do: conn |> json_response(422) |> update_in(["error"], &Map.delete(&1, "request_id"))

    defp unknown_refusal(admin) do
      ws = "no-such-ws-#{System.unique_integer([:positive])}"
      admin |> mint_member(%{email: unique_email(), workspace: ws}) |> refusal()
    end

    test "a seated user gets a 201 bound to the workspace with seat existing; nothing is seated",
         %{admin: admin} do
      ws = create_workspace!()
      {email, user} = seated_user!(ws, "member")
      before = all_memberships_of(user.id)

      body = mint_member(admin, %{email: email, workspace: ws.slug}) |> json_response(201)

      assert body["workspace_id"] == ws.id
      assert body["seat"] == "existing"
      assert body["permissions"] == ["read", "write", "chat"]
      assert all_memberships_of(user.id) == before
      assert {:ok, %{workspace_id: ws_id}} = Auth.verify_token(body["token"])
      assert ws_id == ws.id
    end

    test "provision_seat: true is ignored: a stranger gets the unknown-workspace 422; no user or seat",
         %{admin: admin} do
      ws = create_workspace!()
      unknown = unknown_refusal(admin)

      stranger = unique_email()

      conn =
        mint_member(admin, %{email: stranger, workspace: ws.slug, provision_seat: true})

      assert refusal(conn) == unknown
      assert Accounts.get_user_by_email(stranger) == nil

      # A user the box knows, seated elsewhere, gets no seat here either.
      {email, user} = seated_user!(create_workspace!(), "member")
      before = all_memberships_of(user.id)
      conn = mint_member(admin, %{email: email, workspace: ws.slug, provision_seat: true})
      assert refusal(conn) == unknown
      assert all_memberships_of(user.id) == before

      assert Repo.all(
               from(t in Barkpark.Auth.ApiToken,
                 where: t.workspace_id == ^ws.id and like(t.label, "app:%")
               )
             ) == []
    end

    test "no workspace → the unknown-workspace 422, never a Default seat", %{admin: admin} do
      default_ws = Barkpark.Tenancy.get_default_workspace()
      unknown = unknown_refusal(admin)
      {email, user} = seated_user!(create_workspace!(), "member")
      stranger = unique_email()

      for body <- [
            %{email: email},
            %{email: email, workspace: ""},
            %{email: email, workspace: nil, provision_seat: true},
            %{email: stranger, provision_seat: true}
          ] do
        assert refusal(mint_member(admin, body)) == unknown, inspect(body)
      end

      assert memberships(default_ws.id, user.id) == []
      assert Accounts.get_user_by_email(stranger) == nil
    end

    test "a non-admin bearer is refused exactly as on the create route", %{reader: reader} do
      ws = create_workspace!()

      strip = fn conn ->
        conn |> json_response(401) |> update_in(["error"], &Map.delete(&1, "request_id"))
      end

      for body <- [%{email: unique_email(), workspace: ws.slug}, %{email: unique_email()}] do
        assert strip.(mint_member(reader, body)) == strip.(mint(reader, body)), inspect(body)
      end

      assert strip.(mint_member("not-a-real-token", %{email: unique_email()})) ==
               strip.(mint(reader, %{email: unique_email()}))
    end
  end

  describe "cross-tenant isolation — minted app tokens cannot reach another tenant (D19a shape)" do
    # Drives /v1/chat, which the studio_chat capability mounts.
    @describetag :requires_plugins

    setup %{admin: admin} do
      ws_a = create_workspace!()
      ws_b = create_workspace!()

      token_a =
        mint(admin, %{email: unique_email(), workspace: ws_a.slug, provision_seat: true})
        |> json_response(201)
        |> Map.fetch!("token")

      token_b =
        mint(admin, %{email: unique_email(), workspace: ws_b.slug, provision_seat: true})
        |> json_response(201)
        |> Map.fetch!("token")

      %{ws_a: ws_a, ws_b: ws_b, token_a: token_a, token_b: token_b}
    end

    test "a ws-B app token hits the not-found oracle on ws-A's session across every id route, the owner still reads its own, and a :global admin reads both",
         %{admin: admin, token_a: token_a, token_b: token_b} do
      # ws-A's minted token creates a session (its `chat` permission +
      # workspace binding are LIVE through RequireChatAccess)...
      created =
        json_conn(token_a) |> post("/v1/chat/sessions", Jason.encode!(%{})) |> json_response(201)

      sid = created["id"]
      assert {:ok, _} = Ecto.UUID.cast(sid)

      # POSITIVE isolation leg: the owner reads back what it created and sees
      # it in its own list.
      assert json_conn(token_a) |> get("/v1/chat/sessions/#{sid}") |> json_response(200)

      a_listed = json_conn(token_a) |> get("/v1/chat/sessions") |> json_response(200)
      assert Enum.any?(a_listed["sessions"], &(&1["id"] == sid))

      # ws-B's minted token joins the not-found oracle on that session — the
      # wrong-tenant read is indistinguishable from a missing id (never 403).
      not_found_calls = [
        fn -> json_conn(token_b) |> get("/v1/chat/sessions/#{sid}") end,
        fn ->
          json_conn(token_b)
          |> post("/v1/chat/sessions/#{sid}/messages", Jason.encode!(%{content: "x"}))
        end,
        fn -> json_conn(token_b) |> post("/v1/chat/sessions/#{sid}/interrupt", "") end,
        fn ->
          json_conn(token_b)
          |> post(
            "/v1/chat/sessions/#{sid}/approval",
            Jason.encode!(%{request_id: "r", decision: "allow"})
          )
        end,
        fn -> json_conn(token_b) |> get("/v1/chat/sessions/#{sid}/events") end
      ]

      nonexistent =
        json_conn(token_b)
        |> get("/v1/chat/sessions/#{Ecto.UUID.generate()}")
        |> json_response(404)

      for call <- not_found_calls do
        body = call.() |> json_response(404)

        assert body["error"]["code"] == "not_found",
               "cross-tenant read must join the not-found oracle, not a distinct 403"

        assert body["error"]["code"] == nonexistent["error"]["code"]
      end

      # ws-B's list never surfaces ws-A's session, and the 404s are ISOLATION,
      # not a dead token: ws-B can create its OWN session.
      b_listed = json_conn(token_b) |> get("/v1/chat/sessions") |> json_response(200)
      refute Enum.any?(b_listed["sessions"], &(&1["id"] == sid))

      own =
        json_conn(token_b) |> post("/v1/chat/sessions", Jason.encode!(%{})) |> json_response(201)

      assert {:ok, _} = Ecto.UUID.cast(own["id"])

      # Admin control case: a :global admin retains instance-wide authority.
      assert json_conn(admin) |> get("/v1/chat/sessions/#{sid}") |> json_response(200)
    end
  end
end
