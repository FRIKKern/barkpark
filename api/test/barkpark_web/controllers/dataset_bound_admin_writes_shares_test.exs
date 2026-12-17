defmodule BarkparkWeb.DatasetBoundAdminWritesSharesTest do
  @moduledoc """
  A dataset-bound admin token sharing its OWN dataset in `:enforce` (#26795).

  Like a share-edit token mint (`ShareController.mint_token/2`), a public share
  write is confined to the dataset the token is bound to instead of refused:
  `POST /v1/shares`, `DELETE /v1/shares` and `POST /v1/shares/media` on the
  bound dataset answer 2xx; on another dataset 403 `dataset_binding`, and that
  dataset's share is left as it was.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  alias Barkpark.{Auth, Sharing, Tenancy}
  alias Barkpark.TenancyFixtures

  @admin ["read", "write", "admin"]

  setup do
    previous = Application.get_env(:barkpark, :dataset_bound_admin_reads)
    on_exit(fn -> Application.put_env(:barkpark, :dataset_bound_admin_reads, previous) end)
    Application.put_env(:barkpark, :dataset_bound_admin_reads, :enforce)

    ws = TenancyFixtures.create_workspace!()
    proj = TenancyFixtures.create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "staging")

    raw = "bound-shares-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(raw, "bound shares", "production", @admin, ws.id, dataset_bound: true)

    {:ok, ws: ws, raw: raw}
  end

  defp send_as(raw, method, path, body) do
    scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer " <> raw)
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  defp scope(ctx, dataset), do: "#{ctx.ws.slug}/default/#{dataset}"

  defp shared?(ctx, dataset, surface),
    do: Sharing.shared?(ctx.ws.slug, "default", dataset, surface)

  defp assert_binding_refusal(conn) do
    assert conn.status == 403, "answered #{conn.status}: #{conn.resp_body}"
    error = Jason.decode!(conn.resp_body)["error"]
    assert error["code"] == "forbidden"
    assert error["reason"] == "dataset_binding"
  end

  test "a production-bound admin token creates and removes a public share of production", ctx do
    conn =
      send_as(ctx.raw, :post, "/v1/shares", %{scope: scope(ctx, "production"), surfaces: "docs"})

    assert conn.status == 201, "answered #{conn.status}: #{conn.resp_body}"
    assert shared?(ctx, "production", :docs)

    conn = send_as(ctx.raw, :delete, "/v1/shares", %{scope: scope(ctx, "production")})
    assert conn.status == 200, "answered #{conn.status}: #{conn.resp_body}"
    refute shared?(ctx, "production", :docs)
  end

  test "a scope that leaves the dataset out means production, so it is the token's own", ctx do
    conn = send_as(ctx.raw, :post, "/v1/shares", %{scope: ctx.ws.slug, surfaces: "docs"})
    assert conn.status == 201, "answered #{conn.status}: #{conn.resp_body}"
    assert shared?(ctx, "production", :docs)
  end

  test "a production-bound admin token publishes production's media", ctx do
    conn = send_as(ctx.raw, :post, "/v1/shares/media", %{scope: scope(ctx, "production")})
    assert conn.status == 201, "answered #{conn.status}: #{conn.resp_body}"
    assert shared?(ctx, "production", :media)
  end

  test "creating a public share of staging is refused with dataset_binding", ctx do
    conn =
      send_as(ctx.raw, :post, "/v1/shares", %{scope: scope(ctx, "staging"), surfaces: "docs"})

    assert_binding_refusal(conn)
    refute shared?(ctx, "staging", :docs)
  end

  test "removing a public share of staging is refused and the share stays", ctx do
    {:ok, _} = Sharing.add_share(scope(ctx, "staging") <> ":docs:read")
    conn = send_as(ctx.raw, :delete, "/v1/shares", %{scope: scope(ctx, "staging")})
    assert_binding_refusal(conn)
    assert shared?(ctx, "staging", :docs)
  end

  test "publishing staging's media is refused with dataset_binding", ctx do
    conn = send_as(ctx.raw, :post, "/v1/shares/media", %{scope: scope(ctx, "staging")})
    assert_binding_refusal(conn)
    refute shared?(ctx, "staging", :media)
  end

  test "delimiter-bearing fields cannot smuggle a staging share past confinement", ctx do
    staging = scope(ctx, "staging")
    prod = scope(ctx, "production")

    payloads = [
      %{scope: "*;#{staging}", surfaces: "docs", access: "read"},
      %{scope: prod, surfaces: "bogus;#{staging}:docs", access: "read"},
      %{scope: prod, surfaces: "docs", access: "bad;#{staging}:docs:read"}
    ]

    for body <- payloads do
      conn = send_as(ctx.raw, :post, "/v1/shares", body)
      assert conn.status == 422, "expected 422 for #{inspect(body)}, got #{conn.status}"
      refute shared?(ctx, "staging", :docs)
    end

    media_conn =
      send_as(ctx.raw, :post, "/v1/shares/media", %{
        scope: "#{ctx.ws.slug}/default;other/production"
      })

    assert media_conn.status == 422
    refute Sharing.media_shared?("other", "production", "production")
  end
end
