defmodule BarkparkWeb.Studio.OrgAdminLiveOwnerSeatTest do
  # #26650 (task-8fcce29cb32c4313): the org-admin page scoped organizations and
  # audit rows by `Tenancy.Auth.workspace_admin?/2` alone. A USER-OWNED token
  # holding an admin seat in workspace B, while its owner held no seat there,
  # passed that predicate although `Tenancy.Auth.authorize(tok, ws_b, :admin)`
  # refused it: it saw organization B, wrote its policy and read B's audit rows.
  # Both scopes now also need `authorize/3` to grant `:admin` in the workspace.
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Audit, Auth, Repo, Tenancy}
  alias Barkpark.Scim.Token

  @refused "You do not administer this organization."

  setup do
    prev =
      {Application.get_env(:barkpark, :operator_emails),
       Application.get_env(:barkpark, :operator_token_ids)}

    on_exit(fn ->
      {emails, ids} = prev
      restore(:operator_emails, emails)
      restore(:operator_token_ids, ids)
    end)

    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])

    n = System.unique_integer([:positive])
    {org_a, ws_a} = org_with_ws("oseat-a-#{n}")
    {org_b, ws_b} = org_with_ws("oseat-b-#{n}")

    {:ok, owner} =
      Barkpark.Accounts.register_user(%{
        email: "org-seat-#{n}@example.com",
        password: "correct-horse-battery"
      })

    # The owner administers A only; the token is seated as admin in A and B.
    {:ok, _} = Tenancy.Auth.create_membership(ws_a.id, owner.id, "admin", "user")

    raw = "org-seat-#{n}"

    {:ok, token} =
      Auth.create_token(raw, "user-owned admin", "production", ~w(read write admin), ws_a.id)

    token = token |> Ecto.Changeset.change(owner_user_id: owner.id) |> Repo.update!()
    {:ok, _} = Tenancy.Auth.create_membership(ws_b.id, token.id, "admin", "api_token")

    emit("zz_oseat.in_a", ws_a.id)
    emit("zz_oseat.in_b", ws_b.id)

    %{raw: raw, token: token, owner: owner, org_a: org_a, org_b: org_b, ws_b: ws_b}
  end

  defp restore(key, nil), do: Application.delete_env(:barkpark, key)
  defp restore(key, value), do: Application.put_env(:barkpark, key, value)

  defp org_with_ws(slug) do
    {:ok, org} = Tenancy.create_organization(%{slug: slug, name: slug})
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug <> "-ws", name: slug})
    {:ok, ws} = Tenancy.assign_workspace_to_organization(ws, org.id)
    {org, ws}
  end

  defp emit(action, ws_id) do
    {:ok, _} =
      Audit.emit(%{category: "access", action: action, actor_id: "zz-actor", workspace_id: ws_id})
  end

  defp open(conn, raw),
    do: live(init_test_session(conn, %{"api_token" => raw}), "/studio/org-admin")

  defp scim_count(org),
    do: Repo.aggregate(from(t in Token, where: t.organization_id == ^org.id), :count)

  test "the fixture is the reported shape: admin? says yes, authorize says no",
       %{token: token, ws_b: ws_b} do
    assert Tenancy.Auth.workspace_admin?(token, ws_b.id)
    assert Tenancy.Auth.authorize(token, ws_b.id, :admin) == {:error, :forbidden}
  end

  test "a user-owned admin token whose owner has no seat in B sees no org-B card",
       %{conn: conn, raw: raw, org_a: org_a, org_b: org_b} do
    {:ok, _view, html} = open(conn, raw)

    assert html =~ ~s(data-org="#{org_a.slug}")
    refute html =~ org_b.slug
  end

  test "the same token cannot write org B", %{conn: conn, raw: raw, org_b: org_b} do
    {:ok, view, _html} = open(conn, raw)

    assert render_click(view, "toggle_require_mfa", %{"org" => org_b.id, "to" => "true"}) =~
             @refused

    assert render_click(view, "mint_scim", %{"org" => org_b.id}) =~ @refused
    refute Repo.reload!(org_b).require_mfa
    assert scim_count(org_b) == 0
  end

  test "the same token reads no audit row of workspace B", %{conn: conn, raw: raw} do
    {:ok, _view, html} = open(conn, raw)

    assert html =~ "zz_oseat.in_a"
    refute html =~ "zz_oseat.in_b"
  end

  test "once the owner holds an admin seat in B, the token sees and writes B and its rows",
       %{conn: conn, raw: raw, owner: owner, org_b: org_b, ws_b: ws_b} do
    {:ok, _} = Tenancy.Auth.create_membership(ws_b.id, owner.id, "admin", "user")

    {:ok, view, html} = open(conn, raw)
    assert html =~ ~s(data-org="#{org_b.slug}")
    assert html =~ "zz_oseat.in_b"

    render_click(view, "toggle_require_mfa", %{"org" => org_b.id, "to" => "true"})
    assert Repo.reload!(org_b).require_mfa
  end

  test "an unowned admin token and a signed-in admin user seated in B still see and write B",
       %{conn: conn, org_b: org_b, ws_b: ws_b} do
    n = System.unique_integer([:positive])
    raw = "org-seat-unowned-#{n}"

    {:ok, _} =
      Auth.create_token(raw, "unowned admin", "production", ~w(read write admin), ws_b.id)

    {:ok, view, html} = open(conn, raw)
    assert html =~ ~s(data-org="#{org_b.slug}")
    assert html =~ "zz_oseat.in_b"
    render_submit(view, "set_session_policy", %{"org" => org_b.id, "idle" => "60"})
    assert Repo.reload!(org_b).session_idle_timeout_seconds == 60

    {:ok, user} =
      Barkpark.Accounts.register_user(%{
        email: "org-seat-user-#{n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Tenancy.Auth.create_membership(ws_b.id, user.id, "admin", "user")

    {:ok, _} =
      Tenancy.Auth.create_membership(Tenancy.get_default_workspace().id, user.id, "admin", "user")

    {:ok, session} = Barkpark.Accounts.create_user_session_token(user)

    {:ok, view, html} =
      live(init_test_session(conn, %{"user_session" => session}), "/studio/org-admin")

    assert html =~ ~s(data-org="#{org_b.slug}")
    assert html =~ "zz_oseat.in_b"
    render_click(view, "toggle_require_mfa", %{"org" => org_b.id, "to" => "true"})
    assert Repo.reload!(org_b).require_mfa
  end
end
