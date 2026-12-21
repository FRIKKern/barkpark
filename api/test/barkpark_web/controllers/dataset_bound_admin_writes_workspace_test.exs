defmodule BarkparkWeb.DatasetBoundAdminWritesWorkspaceTest do
  @moduledoc """
  Which workspace an observed bound-admin write is recorded under (#26814).

  A dataset-bound admin token homed in workspace A that also holds an admin
  seat in workspace B writes to B through the flat routes `POST/DELETE
  /v1/shares`, `POST /v1/shares/media` and `DELETE /v1/access/:id`. The path
  names no workspace, so the audit row must take it from the share's scope or
  the grant's row: B, so B's admins see it. A target that resolves to no
  workspace keeps the token's home.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  import Ecto.Query

  alias Barkpark.{Access, Auth, Repo, Sharing, Tenancy}
  alias Barkpark.Audit.Event
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Membership
  alias Barkpark.TenancyFixtures

  @admin ["read", "write", "admin"]
  @action "bound_token.admin_write"

  setup do
    previous = Application.get_env(:barkpark, :dataset_bound_admin_reads)
    on_exit(fn -> Application.put_env(:barkpark, :dataset_bound_admin_reads, previous) end)
    Application.put_env(:barkpark, :dataset_bound_admin_reads, :observe)

    home = workspace!()
    other = workspace!()
    bound = token!(home.id, dataset_bound: true)

    Repo.insert!(%Membership{
      workspace_id: other.id,
      principal_id: bound.id,
      principal_type: "api_token",
      role: "admin"
    })

    {:ok, home: home, other: other, bound: bound, other_admin: token!(other.id, [])}
  end

  defp workspace! do
    ws = TenancyFixtures.create_workspace!()
    proj = TenancyFixtures.create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "staging")
    ws
  end

  defp token!(ws_id, opts) do
    raw = "bound-ws-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "bound ws", "production", @admin, ws_id, opts)
    %{raw: raw, id: token.id}
  end

  defp send_as(raw, method, path, body) do
    scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> raw)
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  defp records, do: Repo.all(from(e in Event, where: e.action == @action, order_by: e.id))

  defp assert_one_row_in(ctx, conn, status, ws_id) do
    assert conn.status == status, "answered #{conn.status}: #{conn.resp_body}"
    assert [row] = records()
    assert row.actor_id == ctx.bound.id
    assert row.workspace_id == ws_id
    refute row.workspace_id == ctx.home.id
    row
  end

  test "creating a share in B is recorded under B", ctx do
    scope = "#{ctx.other.slug}/default/staging"
    conn = send_as(ctx.bound.raw, :post, "/v1/shares", %{scope: scope, surfaces: "docs"})
    assert_one_row_in(ctx, conn, 201, ctx.other.id)
    assert Sharing.shared?(ctx.other.slug, "default", "staging", :docs)
  end

  test "removing a share in B is recorded under B", ctx do
    {:ok, _} = Sharing.add_share("#{ctx.other.slug}/default/staging:docs:read")
    scope = "#{ctx.other.slug}/default/staging"
    conn = send_as(ctx.bound.raw, :delete, "/v1/shares", %{scope: scope})
    assert_one_row_in(ctx, conn, 200, ctx.other.id)
    refute Sharing.shared?(ctx.other.slug, "default", "staging", :docs)
  end

  test "publishing B's media is recorded under B", ctx do
    scope = "#{ctx.other.slug}/default/staging"
    conn = send_as(ctx.bound.raw, :post, "/v1/shares/media", %{scope: scope})
    assert_one_row_in(ctx, conn, 201, ctx.other.id)
  end

  test "revoking a grant in B is recorded under B", ctx do
    {:ok, %{grant: grant}} =
      Access.mint(Repo.get!(ApiToken, ctx.other_admin.id), %{
        "workspace_id" => ctx.other.id,
        "grantee_email" => "bw-#{System.unique_integer([:positive])}@example.com",
        "capabilities" => ["read"]
      })

    conn = send_as(ctx.bound.raw, :delete, "/v1/access/" <> grant.id, %{})
    assert_one_row_in(ctx, conn, 200, ctx.other.id)
    refute is_nil(Access.get_grant(grant.id).revoked_at)
  end

  test "a scope naming no workspace keeps the token's home", ctx do
    scope = "ghost-#{System.unique_integer([:positive])}/default/staging"
    conn = send_as(ctx.bound.raw, :delete, "/v1/shares", %{scope: scope})
    assert conn.status == 200, "answered #{conn.status}: #{conn.resp_body}"
    assert [row] = records()
    assert row.workspace_id == ctx.home.id
  end

  test "a share in the token's home is still recorded under the home", ctx do
    scope = "#{ctx.home.slug}/default/staging"
    conn = send_as(ctx.bound.raw, :post, "/v1/shares", %{scope: scope, surfaces: "docs"})
    assert conn.status == 201, "answered #{conn.status}: #{conn.resp_body}"
    assert [row] = records()
    assert row.workspace_id == ctx.home.id
  end
end
