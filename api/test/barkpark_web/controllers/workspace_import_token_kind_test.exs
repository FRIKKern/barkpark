defmodule BarkparkWeb.WorkspaceImportTokenKindTest do
  @moduledoc """
  gh-36474 R2: a workspace bundle carries `api_tokens` rows as raw COPY text,
  so `kind` is the uploader's choice. Main's import (#36451 R5) already keeps
  `instance_health`, the on-box agent's credential, out: a confined import
  refuses every credential row ("carries credentials"), and a listed
  operator's unconfined restore goes through `Rows.restore_tokens!/3`, which
  takes only kinds `api` and `ticket`. These tests pin that for the health
  kind.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Auth.InstanceHealthToken
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.ImportConfinement

  import Ecto.Query

  setup do
    prior =
      for k <- [:operator_emails, :operator_token_ids, :operator_fail_closed],
          do: {k, Application.get_env(:barkpark, k)}

    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])
    Application.put_env(:barkpark, :operator_fail_closed, false)

    on_exit(fn ->
      for {k, v} <- prior do
        if is_nil(v),
          do: Application.delete_env(:barkpark, k),
          else: Application.put_env(:barkpark, k, v)
      end
    end)

    :ok
  end

  defp authed(conn, raw), do: put_req_header(conn, "authorization", "Bearer " <> raw)

  defp importer(label) do
    n = System.unique_integer([:positive])
    raw = "#{label}-#{n}"
    {:ok, ws} = Tenancy.create_workspace(%{slug: "#{label}-home-#{n}", name: "#{label} #{n}"})
    {:ok, token} = Auth.create_token(raw, label, "test", ["read", "write", "admin"], ws.id)
    {raw, token}
  end

  # A workspace carrying one token row of `kind`, shaped like the forged row
  # the review proved: workspace-bound, `["read"]`, any label. Exported, then
  # the workspace deleted, so a clean import creates it anew.
  defp bundle_with_token!(kind) do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "tk-#{n}", name: "tk #{n}"})
    project = Tenancy.get_project(ws.slug, "default")
    {:ok, _} = TenancyFixtures.create_document_in!(ws, project, "post", %{}, "test")

    raw = "forged-#{kind}-#{n}"
    {:ok, token} = Auth.create_token(raw, "anything", "test", ["read"], ws.id)

    Repo.query!("UPDATE api_tokens SET kind = $1 WHERE id = $2::uuid", [
      kind,
      Ecto.UUID.dump!(token.id)
    ])

    {:ok, bundle} = WorkspaceBundle.export(ws.id, credentials: true)
    {:ok, _} = Tenancy.delete_workspace(ws)
    Repo.query!("SET session_replication_role = replica", [])

    try do
      Repo.query!("DELETE FROM audit_events WHERE workspace_id = $1::uuid", [
        Ecto.UUID.dump!(ws.id)
      ])
    after
      Repo.query!("SET session_replication_role = DEFAULT", [])
    end

    Repo.query!("DELETE FROM api_tokens WHERE id = $1::uuid", [Ecto.UUID.dump!(token.id)])
    %{bundle: bundle, slug: ws.slug, token_id: token.id, raw: raw}
  end

  defp import(raw, slug, bundle) do
    scoped_conn()
    |> authed(raw)
    |> put_req_header("content-type", "application/x-tar")
    |> post("/api/workspaces/#{slug}/import", bundle)
  end

  defp token_kind(id) do
    Repo.one(from t in "api_tokens", where: t.id == type(^id, :binary_id), select: t.kind)
  end

  describe "a confined import (importer not on the allowlist), :observe" do
    test "refuses an instance_health row 422 as carrying credentials and lands nothing" do
      assert ImportConfinement.mode() == :observe

      %{bundle: bundle, slug: slug, token_id: id, raw: forged} =
        bundle_with_token!("instance_health")

      {raw, _} = importer("ih-confined")

      resp = import(raw, slug, bundle)

      assert resp.status == 422, resp.resp_body
      assert resp.resp_body =~ "carries credentials"
      assert is_nil(token_kind(id))
      assert is_nil(Tenancy.get_workspace_by_slug(slug))
      assert {:error, :unauthorized} = InstanceHealthToken.verify(forged)
    end
  end

  describe "an unconfined restore (importer listed as an operator)" do
    test "restore_tokens! refuses an instance_health row 422 and lands nothing" do
      %{bundle: bundle, slug: slug, token_id: id} = bundle_with_token!("instance_health")
      {raw, op} = importer("ih-operator")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])

      resp = import(raw, slug, bundle)

      assert resp.status == 422, resp.resp_body
      assert resp.resp_body =~ "token kind an import may not carry"
      assert is_nil(token_kind(id))
      assert is_nil(Tenancy.get_workspace_by_slug(slug))
    end
  end
end
