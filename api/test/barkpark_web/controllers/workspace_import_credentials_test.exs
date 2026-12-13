defmodule BarkparkWeb.WorkspaceImportCredentialsTest do
  @moduledoc """
  A bundle import never mints a credential (#36451 R5). The uploader picks
  every `token_hash` in a bundle, so a token row is a token whose secret they
  know.

    * A confined import (a caller the operator allowlist does not name)
      refuses any `api_tokens` or `token_sessions` row, in every confinement
      mode, before anything is written.
    * A tenant export leaves both tables out, so its round trip still works.
    * A listed operator's restore takes only `api`/`ticket` tokens, never a new
      one whose id is on the operator token-id list, and never rewrites an
      existing token's hash, owner, permissions or kind.
    * Nothing an import brings can pass `RequirePlatformOperator`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{AccountsFixtures, Auth, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Archive
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  import Ecto.Query

  @admin ["read", "write", "admin"]

  setup do
    on_exit(fn ->
      for key <- [
            :operator_emails,
            :operator_token_ids,
            :import_confinement,
            :allow_bundle_import
          ],
          do: Application.delete_env(:barkpark, key)
    end)
  end

  defp authed(conn, raw), do: put_req_header(conn, "authorization", "Bearer " <> raw)
  defp raw(label), do: "#{label}-#{System.unique_integer([:positive])}"

  # An admin token whose home is its own workspace, seated as admin in `ws`.
  defp admin_of!(ws, label) do
    raw = raw(label)
    {:ok, home} = Tenancy.create_workspace(%{slug: raw(label <> "-home"), name: raw})
    {:ok, token} = Auth.create_token(raw, label, "test", @admin, home.id)
    if ws, do: {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin", "api_token")
    {raw, token}
  end

  defp workspace!(label) do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "#{label}-#{n}", name: "#{label} #{n}"})
    project = Tenancy.get_project(ws.slug, "default")
    {:ok, _} = TenancyFixtures.create_document_in!(ws, project, "post", %{}, "test")
    ws
  end

  defp user!(label),
    do: AccountsFixtures.register_user("#{raw(label)}@example.com")

  # A token in `ws`, owned by `owner` (or nobody), whose raw secret we know.
  defp token_in!(ws, owner, perms \\ @admin) do
    raw = raw("pat")
    {:ok, token} = Auth.create_token(raw, "pat", "test", perms, ws.id)

    if owner do
      Repo.query!("UPDATE api_tokens SET owner_user_id = $1::uuid WHERE id = $2::uuid", [
        Ecto.UUID.dump!(owner.id),
        Ecto.UUID.dump!(token.id)
      ])
    end

    {raw, token}
  end

  defp delete_token!(id),
    do: Repo.query!("DELETE FROM api_tokens WHERE id = $1::uuid", [Ecto.UUID.dump!(id)])

  # A bundle as an older export, or a hand-made one, carries it.
  defp credential_bundle!(ws) do
    {:ok, bundle} = WorkspaceBundle.export(ws.id, credentials: true)
    {manifest, _} = Archive.unpack(bundle)
    assert Enum.any?(manifest["tables"], &(&1["name"] == "api_tokens" and &1["row_count"] > 0))
    bundle
  end

  defp delete_workspace!(ws) do
    {:ok, _} = Tenancy.delete_workspace(ws)
    Repo.query!("SET session_replication_role = replica", [])

    try do
      Repo.query!("DELETE FROM audit_events WHERE workspace_id = $1::uuid", [
        Ecto.UUID.dump!(ws.id)
      ])
    after
      Repo.query!("SET session_replication_role = DEFAULT", [])
    end
  end

  defp import(raw, slug, bundle, query \\ "") do
    scoped_conn()
    |> authed(raw)
    |> put_req_header("content-type", "application/x-tar")
    |> post("/api/workspaces/#{slug}/import#{query}", bundle)
  end

  # Set `column` on every row of the bundle's `table` member.
  defp rewrite_column(bundle, table, column, value) do
    {manifest, dumps} = Archive.unpack(bundle)
    entry = Enum.find(manifest["tables"], &(&1["name"] == table))
    i = Enum.find_index(entry["columns"], &(&1 == column))

    body =
      dumps[table]
      |> String.split("\n", trim: true)
      |> Enum.map_join(
        "",
        &((&1 |> String.split("\t") |> List.replace_at(i, value) |> Enum.join("\t")) <> "\n")
      )

    repack(manifest, Map.put(dumps, table, body))
  end

  defp repack(manifest, dumps) do
    dir = Archive.spill_dir()

    files =
      Map.new(dumps, fn {table, body} ->
        spill = Archive.spill_path(dir, table)
        File.write!(spill, body)
        {table, spill}
      end)

    path = Archive.pack(manifest, files, dir: dir)

    try do
      File.read!(path)
    after
      File.rm(path)
    end
  end

  # Who each token is and what it may do; `last_used_at` moves on every request.
  defp tokens_fingerprint do
    Repo.query!(
      "SELECT md5(coalesce(string_agg(concat_ws('|', a.id, a.token_hash, a.owner_user_id, " <>
        "a.permissions, a.kind, a.workspace_id), ',' ORDER BY a.id), '')) FROM api_tokens a",
      []
    ).rows
  end

  defp kind_of(id) do
    Repo.one!(from t in "api_tokens", where: t.id == type(^id, :binary_id), select: t.kind)
  end

  defp authenticates?(raw), do: match?({:ok, _}, Auth.verify_token(raw))

  defp member_names(bundle) do
    {manifest, _} = Archive.unpack(bundle)
    Enum.map(manifest["tables"], & &1["name"])
  end

  # An operator-gated route (`RequirePlatformOperator`).
  defp operator_route(raw), do: scoped_conn() |> authed(raw) |> get("/v1/plugins")

  describe "a confined import refuses credentials" do
    for mode <- [:default, :observe, :enforce] do
      test "#{mode}: an admin api token row refuses the whole import 422" do
        if unquote(mode) != :default,
          do: Application.put_env(:barkpark, :import_confinement, unquote(mode))

        ws = workspace!("cred-#{unquote(mode)}")
        {secret, _} = token_in!(ws, nil)
        bundle = credential_bundle!(ws)
        delete_workspace!(ws)
        refute authenticates?(secret)
        {importer, _} = admin_of!(nil, "cred-importer")
        before = tokens_fingerprint()

        resp = import(importer, ws.slug, bundle)

        assert resp.status == 422, resp.resp_body
        message = Jason.decode!(resp.resp_body)["error"]["message"]
        assert message =~ ~s("api_tokens")
        assert message =~ "Re-export"
        refute message =~ ApiToken.hash_token(secret)
        assert tokens_fingerprint() == before
        refute Tenancy.get_workspace_by_slug(ws.slug)
        refute authenticates?(secret)
      end
    end

    test "a user-owned admin token is refused, and can never pass the operator gate" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      owner = user!("owner")
      ws = workspace!("cred-user-owned")
      {:ok, _} = TenancyAuth.create_membership(ws.id, owner.id, "admin", "user")
      {importer, _} = admin_of!(ws, "cred-owned-importer")
      {secret, token} = token_in!(ws, owner)
      bundle = credential_bundle!(ws)
      delete_token!(token.id)
      before = tokens_fingerprint()

      resp = import(importer, ws.slug, bundle, "?mode=merge")

      assert resp.status == 422, resp.resp_body
      assert tokens_fingerprint() == before
      refute authenticates?(secret)
      assert operator_route(secret).status == 401
    end

    test "a token session row is refused 422" do
      ws = workspace!("cred-session")
      {secret, token} = token_in!(ws, nil)
      {:ok, _session} = Auth.create_token_session(secret, token)
      {:ok, bundle} = WorkspaceBundle.export(ws.id, credentials: true)
      {manifest, dumps} = Archive.unpack(bundle)

      # Only the session travels: it would point at an existing token.
      tables =
        Enum.map(manifest["tables"], fn
          %{"name" => "api_tokens"} = e -> %{e | "row_count" => 0}
          e -> e
        end)

      bundle = repack(%{manifest | "tables" => tables}, Map.put(dumps, "api_tokens", ""))
      delete_workspace!(ws)
      {importer, _} = admin_of!(nil, "cred-session-importer")

      resp = import(importer, ws.slug, bundle)

      assert resp.status == 422, resp.resp_body
      assert Jason.decode!(resp.resp_body)["error"]["message"] =~ ~s("token_sessions")
    end
  end

  describe "a merge never rewrites an existing token's hash" do
    test "confined: refused 422, and the original secret still authenticates" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      ws = workspace!("cred-merge")
      {importer, _} = admin_of!(ws, "cred-merge-importer")
      {secret, _} = token_in!(ws, nil)
      takeover = raw("takeover")

      bundle =
        rewrite_column(
          credential_bundle!(ws),
          "api_tokens",
          "token_hash",
          ApiToken.hash_token(takeover)
        )

      resp = import(importer, ws.slug, bundle, "?mode=merge")

      assert resp.status == 422, resp.resp_body
      assert authenticates?(secret)
      refute authenticates?(takeover)
    end

    test "listed operator: refused 422, and the original secret still authenticates" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      ws = workspace!("cred-merge-op")
      {operator, op} = admin_of!(ws, "cred-merge-op")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])
      {secret, _} = token_in!(ws, nil)
      takeover = raw("takeover")

      bundle =
        rewrite_column(
          credential_bundle!(ws),
          "api_tokens",
          "token_hash",
          ApiToken.hash_token(takeover)
        )

      resp = import(operator, ws.slug, bundle, "?mode=merge")

      assert resp.status == 422, resp.resp_body
      assert authenticates?(secret)
      refute authenticates?(takeover)
    end
  end

  describe "a merge never rewrites an existing token's kind" do
    test "confined: refused 422, and the kind is unchanged" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      ws = workspace!("cred-kind")
      {importer, _} = admin_of!(ws, "cred-kind-importer")
      {secret, token} = token_in!(ws, nil)
      bundle = rewrite_column(credential_bundle!(ws), "api_tokens", "kind", "ticket")

      assert import(importer, ws.slug, bundle, "?mode=merge").status == 422
      assert kind_of(token.id) == "api"
      assert authenticates?(secret)
    end

    test "listed operator: refused 422, and the kind is unchanged" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      ws = workspace!("cred-kind-op")
      {operator, op} = admin_of!(ws, "cred-kind-op")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])
      {secret, token} = token_in!(ws, nil)
      bundle = rewrite_column(credential_bundle!(ws), "api_tokens", "kind", "ticket")

      assert import(operator, ws.slug, bundle, "?mode=merge").status == 422
      assert kind_of(token.id) == "api"
      assert authenticates?(secret)
    end
  end

  describe "a merge never updates an existing token" do
    test "listed operator: a revoked operator token stays revoked" do
      Application.put_env(:barkpark, :allow_bundle_import, true)
      ws = workspace!("cred-revive")
      {operator, op} = admin_of!(ws, "cred-revive-op")
      {secret, token} = token_in!(ws, nil)
      Application.put_env(:barkpark, :operator_token_ids, [op.id, token.id])
      bundle = credential_bundle!(ws)

      Repo.query!("UPDATE api_tokens SET revoked_at = now() WHERE id = $1::uuid", [
        Ecto.UUID.dump!(token.id)
      ])

      refute authenticates?(secret)

      resp = import(operator, ws.slug, bundle, "?mode=merge")

      assert resp.status == 200, resp.resp_body
      refute authenticates?(secret)
      assert operator_route(secret).status == 401
    end
  end

  describe "a listed operator's restore" do
    setup do
      {raw, op} = admin_of!(nil, "cred-restore-op")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])
      %{raw: raw, op: op}
    end

    test "a new token whose id is on the operator token-id list is refused 422",
         %{raw: raw, op: op} do
      ws = workspace!("cred-restore-listed")
      {secret, token} = token_in!(ws, nil)
      Application.put_env(:barkpark, :operator_token_ids, [op.id, token.id])
      bundle = credential_bundle!(ws)
      delete_workspace!(ws)
      refute Repo.exists?(from t in "api_tokens", where: t.id == type(^token.id, :binary_id))
      before = tokens_fingerprint()

      resp = import(raw, ws.slug, bundle)

      assert resp.status == 422, resp.resp_body
      message = Jason.decode!(resp.resp_body)["error"]["message"]
      assert message =~ "that would be new credentials of a platform operator"
      assert tokens_fingerprint() == before
      refute Repo.exists?(from t in "api_tokens", where: t.id == type(^token.id, :binary_id))
      refute authenticates?(secret)
      assert operator_route(secret).status == 401
    end

    # The legacy `:operator_emails` setting names nobody: a token owned by a
    # user on it is an ordinary admin token, so the restore lands it, and it
    # still cannot pass the operator gate.
    test "a token owned by a user on the legacy email setting is restored, and is no operator",
         %{raw: raw} do
      owner = user!("legacy-email-owner")
      Application.put_env(:barkpark, :operator_emails, [owner.email])
      ws = workspace!("cred-restore-legacy")
      {secret, token} = token_in!(ws, owner)
      bundle = credential_bundle!(ws)
      delete_workspace!(ws)
      refute authenticates?(secret)

      resp = import(raw, ws.slug, bundle)

      assert resp.status == 200, resp.resp_body
      assert {:ok, %ApiToken{id: id} = restored} = Auth.verify_token(secret)
      assert id == token.id
      refute RequirePlatformOperator.listed?(restored)
      assert operator_route(secret).status in [401, 403]
    end

    test "a token of a kind other than api or ticket is refused 422", %{raw: raw} do
      ws = workspace!("cred-restore-kind")
      {secret, _} = token_in!(ws, nil)
      bundle = rewrite_column(credential_bundle!(ws), "api_tokens", "kind", "share")
      delete_workspace!(ws)

      assert import(raw, ws.slug, bundle).status == 422

      refute Repo.exists?(
               from t in "api_tokens", where: t.token_hash == ^ApiToken.hash_token(secret)
             )
    end

    test "a plain api token of a normal user is restored", %{raw: raw} do
      ws = workspace!("cred-restore-plain")
      {secret, token} = token_in!(ws, user!("plain"), ["read"])
      bundle = credential_bundle!(ws)
      delete_workspace!(ws)
      refute authenticates?(secret)

      resp = import(raw, ws.slug, bundle)

      assert resp.status == 200, resp.resp_body
      assert {:ok, %{id: id}} = Auth.verify_token(secret)
      assert id == token.id
      assert operator_route(secret).status == 403
    end
  end

  describe "export" do
    test "a tenant export leaves credentials out, and its round trip lands no token" do
      ws = workspace!("cred-export")
      {admin, _} = admin_of!(ws, "cred-export-admin")
      {secret, token} = token_in!(ws, nil)
      {:ok, _} = Auth.create_token_session(secret, token)

      resp = scoped_conn() |> authed(admin) |> get("/api/workspaces/#{ws.slug}/export")
      assert resp.status == 200
      names = member_names(resp.resp_body)
      assert "documents" in names
      refute "api_tokens" in names
      refute "token_sessions" in names

      {:ok, engine_default} = WorkspaceBundle.export(ws.id)
      refute "api_tokens" in member_names(engine_default)

      delete_workspace!(ws)
      {importer, _} = admin_of!(nil, "cred-export-importer")

      assert import(importer, ws.slug, resp.resp_body).status == 200
      assert Tenancy.get_workspace_by_slug(ws.slug)
      refute authenticates?(secret)

      refute Repo.exists?(
               from t in "api_tokens", where: t.workspace_id == type(^ws.id, :binary_id)
             )
    end

    test "a listed operator's export keeps credentials" do
      ws = workspace!("cred-export-op")
      {operator, op} = admin_of!(ws, "cred-export-op")
      Application.put_env(:barkpark, :operator_token_ids, [op.id])
      token_in!(ws, nil)

      resp = scoped_conn() |> authed(operator) |> get("/api/workspaces/#{ws.slug}/export")

      assert resp.status == 200
      assert "api_tokens" in member_names(resp.resp_body)
    end
  end
end
