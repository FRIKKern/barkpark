defmodule BarkparkWeb.WorkspaceImportTokenKindTest do
  @moduledoc """
  gh-36474 R2: a workspace bundle carries `api_tokens` rows as raw COPY text,
  so `kind` is the uploader's choice. An import refuses any row whose kind is
  not importable (`ImportConfinement.Rows.importable_token_kinds/0`), above all
  `instance_health`, the on-box agent's credential. Confined imports refuse it
  in `:observe` (the default) as in `:enforce`; a listed operator's unconfined
  import refuses it too. Each refusal has a control: the same bundle with the
  row's kind set to `api` imports, so the refusal is the kind and nothing else.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Auth.InstanceHealthToken
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.ImportConfinement
  alias Barkpark.Tenancy.WorkspaceBundle.ImportConfinement.Rows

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

    {:ok, bundle} = WorkspaceBundle.export(ws.id)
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

  test "the importable set is api and ticket; instance_health is not in it" do
    assert Rows.importable_token_kinds() == ["api", "ticket"]
    refute InstanceHealthToken.kind() in Rows.importable_token_kinds()
  end

  describe "a confined import (importer not on the allowlist), :observe" do
    test "refuses an instance_health row 422 and lands nothing" do
      assert ImportConfinement.mode() == :observe

      %{bundle: bundle, slug: slug, token_id: id, raw: forged} =
        bundle_with_token!("instance_health")

      {raw, _} = importer("ih-confined")

      resp = import(raw, slug, bundle)

      assert resp.status == 422, resp.resp_body
      assert resp.resp_body =~ "token kind an import may not carry"
      assert is_nil(token_kind(id))
      assert is_nil(Tenancy.get_workspace_by_slug(slug))
      assert {:error, :unauthorized} = InstanceHealthToken.verify(forged)
    end

    test "control: the same row as kind api imports" do
      %{bundle: bundle, slug: slug, token_id: id} = bundle_with_token!("api")
      {raw, _} = importer("ih-confined-ctl")

      resp = import(raw, slug, bundle)

      assert resp.status == 200, resp.resp_body
      assert token_kind(id) == "api"
    end
  end

  describe "an unconfined import (importer listed as an operator)" do
    test "refuses an instance_health row 422 and lands nothing" do
      %{bundle: bundle, slug: slug, token_id: id} = bundle_with_token!("instance_health")
      {raw, op} = importer("ih-operator")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])

      resp = import(raw, slug, bundle)

      assert resp.status == 422, resp.resp_body
      assert resp.resp_body =~ "token kind an import may not carry"
      assert is_nil(token_kind(id))
      assert is_nil(Tenancy.get_workspace_by_slug(slug))
    end

    test "control: the same row as kind api imports" do
      %{bundle: bundle, slug: slug, token_id: id} = bundle_with_token!("api")
      {raw, op} = importer("ih-operator-ctl")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])

      resp = import(raw, slug, bundle)

      assert resp.status == 200, resp.resp_body
      assert token_kind(id) == "api"
    end
  end
end
