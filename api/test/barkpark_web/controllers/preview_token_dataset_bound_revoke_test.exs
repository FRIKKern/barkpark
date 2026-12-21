defmodule BarkparkWeb.PreviewTokenDatasetBoundRevokeTest do
  @moduledoc """
  `DELETE /w/:ws/p/:proj/v1/preview-tokens/:jti` with a dataset-bound admin
  token (#26794): the row's `dataset` is checked against the token's binding.

  A production-bound admin token revoking a staging preview token is refused
  in `:enforce` (403 `dataset_not_bound`, the token stays valid) and recorded
  in `:observe` (the revoke goes through, one audit row). Its own dataset's
  preview tokens and an unbound admin token revoke as before, unrecorded.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  import Ecto.Query

  alias Barkpark.{Auth, PreviewToken, Repo, Tenancy}
  alias Barkpark.Audit.Event
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.Plugs.DatasetBoundAdminReads

  @admin ["read", "write", "admin"]
  @action "bound_token.admin_write"

  setup do
    ws = TenancyFixtures.create_workspace!()
    proj = TenancyFixtures.create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "staging")

    previous = Application.get_env(:barkpark, :dataset_bound_admin_reads)
    on_exit(fn -> Application.put_env(:barkpark, :dataset_bound_admin_reads, previous) end)

    {:ok,
     ws: ws,
     proj: proj,
     path: "/w/#{ws.slug}/p/default/v1/preview-tokens/",
     bound: token!(ws.id, dataset_bound: true),
     unbound: token!(ws.id, [])}
  end

  defp token!(ws_id, opts) do
    raw = "pt-bound-revoke-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "bound revoke", "production", @admin, ws_id, opts)
    %{raw: raw, id: token.id}
  end

  # A preview token already seen once: its row carries the dataset it reads.
  defp preview_jti!(ctx, dataset) do
    jti = Ecto.UUID.generate()
    now = System.system_time(:second)

    {:ok, _} =
      PreviewToken.record_jti(%{
        "jti" => jti,
        "dataset" => dataset,
        "workspace_id" => ctx.ws.id,
        "project_id" => ctx.proj.id,
        "iat" => now,
        "exp" => now + 600
      })

    jti
  end

  defp enforce!, do: Application.put_env(:barkpark, :dataset_bound_admin_reads, :enforce)

  defp revoke(ctx, token, jti) do
    scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token.raw)
    |> delete(ctx.path <> jti)
  end

  defp records, do: Repo.all(from(e in Event, where: e.action == @action, order_by: e.id))

  test "enforce: a production-bound admin token cannot revoke a staging preview token", ctx do
    enforce!()
    jti = preview_jti!(ctx, "staging")

    conn = revoke(ctx, ctx.bound, jti)

    assert conn.status == 403, conn.resp_body
    error = Jason.decode!(conn.resp_body)["error"]
    assert error["code"] == "forbidden"
    assert error["reason"] == "dataset_not_bound"
    refute PreviewToken.revoked?(jti)
    assert records() == []
  end

  test "observe: the staging revoke goes through and writes one audit row", ctx do
    assert DatasetBoundAdminReads.mode() == :observe
    jti = preview_jti!(ctx, "staging")

    conn = revoke(ctx, ctx.bound, jti)

    assert conn.status == 200, conn.resp_body
    assert PreviewToken.revoked?(jti)
    assert [row] = records()
    assert row.actor_id == ctx.bound.id
    assert row.workspace_id == ctx.ws.id
    assert row.metadata["surface"] == "preview_tokens_write"
    assert row.metadata["dataset"] == "staging"
    refute inspect(Map.from_struct(row)) =~ ctx.bound.raw
  end

  test "its own dataset's preview token: revoked in both modes, never recorded", ctx do
    jti = preview_jti!(ctx, "production")
    assert revoke(ctx, ctx.bound, jti).status == 200
    assert PreviewToken.revoked?(jti)

    enforce!()
    jti = preview_jti!(ctx, "production")
    assert revoke(ctx, ctx.bound, jti).status == 200
    assert PreviewToken.revoked?(jti)
    assert records() == []
  end

  test "an unbound admin token revokes the staging preview token, unrecorded", ctx do
    enforce!()
    jti = preview_jti!(ctx, "staging")

    assert revoke(ctx, ctx.unbound, jti).status == 200
    assert PreviewToken.revoked?(jti)
    assert records() == []
  end

  test "an unknown jti is still 404 for a bound token in enforce", ctx do
    enforce!()
    assert revoke(ctx, ctx.bound, Ecto.UUID.generate()).status == 404
  end
end
