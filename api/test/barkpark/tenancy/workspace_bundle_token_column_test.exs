defmodule Barkpark.Tenancy.WorkspaceBundleTokenColumnTest do
  @moduledoc """
  `api_tokens.self_minted` across a workspace bundle.

  * The export leaves the column out.
  * A bundle whose `api_tokens` member names it is refused before anything
    commits.
  * Every token row an import inserts comes out `self_minted = false`, in a
    clean restore and in an operator's merge. A merge leaves a token row that
    already exists as it was.
  * A confined (observed) merge refuses a bundle that carries tokens.
  """
  use Barkpark.DataCase, async: false

  @moduletag :capture_log

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Tenancy}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, Catalog, InvalidBundleError}

  setup do
    prev = System.get_env("BARKPARK_IMPORT_CONFINEMENT")

    on_exit(fn ->
      if prev,
        do: System.put_env("BARKPARK_IMPORT_CONFINEMENT", prev),
        else: System.delete_env("BARKPARK_IMPORT_CONFINEMENT")
    end)

    :ok
  end

  # A workspace whose seated user U holds two tokens U minted for itself
  # (`own` and `fresh`), and an unowned admin token to import with. The
  # bundle is exported last, with its tokens.
  defp fixture do
    ws = create_workspace!("btc-#{System.unique_integer([:positive])}")
    _ = create_project!(ws)

    {:ok, u} =
      Accounts.register_user(%{
        email: "btc-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    u = Accounts.confirm_provisioned_user(u)
    {:ok, _} = TenancyAuth.create_membership(ws.id, u.id, "owner", "user")

    {:ok, own} =
      Auth.create_token(
        "btc-own-#{System.unique_integer([:positive])}",
        "own",
        "production",
        ["read"],
        ws.id,
        owner_user_id: u.id,
        minted_by_user_id: u.id
      )

    assert own.self_minted

    {:ok, fresh} =
      Auth.create_token(
        "btc-fresh-#{System.unique_integer([:positive])}",
        "fresh",
        "production",
        ["read"],
        ws.id,
        owner_user_id: u.id,
        minted_by_user_id: u.id
      )

    assert fresh.self_minted

    raw = "btc-importer-#{System.unique_integer([:positive])}"
    {:ok, importer} = Auth.create_token(raw, "btc", "production", ~w(read write admin))
    {:ok, _} = TenancyAuth.create_membership(ws.id, importer.id, "admin", "api_token")

    {:ok, bundle} = WorkspaceBundle.export(ws.id, credentials: true)
    %{ws: ws, u: u, own: own, fresh: fresh, importer: importer, bundle: bundle}
  end

  defp member(manifest, table), do: Enum.find(manifest["tables"], &(&1["name"] == table))

  # `audit_events` has no FK, so its rows outlive the workspace; the bundle
  # carries them, and a clean import would collide with them.
  defp drop_audit_rows!(ws_id) do
    Repo.query!("SET session_replication_role = replica", [])

    try do
      Repo.query!("DELETE FROM audit_events WHERE workspace_id = $1::uuid", [
        Ecto.UUID.dump!(ws_id)
      ])
    after
      Repo.query!("SET session_replication_role = DEFAULT", [])
    end
  end

  test "the export leaves self_minted out of api_tokens" do
    f = fixture()
    {manifest, dumps} = Archive.unpack(f.bundle)
    cols = member(manifest, "api_tokens")["columns"]

    refute "self_minted" in cols
    assert cols == Catalog.non_generated_columns(Repo, "api_tokens") -- ["self_minted"]
    assert dumps["api_tokens"] =~ f.own.id
  end

  test "operator: a merge keeps an existing token row and inserts a new one not self-minted" do
    f = fixture()
    Repo.query!("DELETE FROM api_tokens WHERE id = $1::uuid", [Ecto.UUID.dump!(f.fresh.id)])
    before = Repo.get!(ApiToken, f.own.id)

    assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle, mode: :merge)

    row = Repo.get!(ApiToken, f.own.id)
    assert row == before
    assert row.self_minted

    inserted = Repo.get!(ApiToken, f.fresh.id)
    assert inserted.owner_user_id == f.u.id
    refute inserted.self_minted
  end

  test "observe: a confined merge of a bundle carrying tokens is refused" do
    f = fixture()
    System.put_env("BARKPARK_IMPORT_CONFINEMENT", "observe")

    assert_raise InvalidBundleError, ~r/api_tokens.*carries credentials/s, fn ->
      WorkspaceBundle.import_bundle(f.bundle,
        mode: :merge,
        confine: true,
        grant_admin_to: {f.importer.id, "api_token"}
      )
    end

    assert Repo.get!(ApiToken, f.own.id).self_minted
  end

  test "clean: a restored token row is not self-minted" do
    f = fixture()
    assert {:ok, _} = Tenancy.delete_workspace(f.ws)
    drop_audit_rows!(f.ws.id)
    refute Repo.get(ApiToken, f.own.id)

    assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle)

    row = Repo.get!(ApiToken, f.own.id)
    assert row.owner_user_id == f.u.id
    refute row.self_minted
  end

  for mode <- [:merge, :clean] do
    @mode mode

    test "#{mode}: a bundle whose api_tokens member names self_minted is refused" do
      f = fixture()
      {manifest, dumps} = Archive.unpack(f.bundle)

      manifest =
        update_in(manifest["tables"], fn tables ->
          Enum.map(tables, fn
            %{"name" => "api_tokens"} = m -> Map.update!(m, "columns", &(&1 ++ ["self_minted"]))
            m -> m
          end)
        end)

      dumps =
        Map.update!(dumps, "api_tokens", fn body ->
          body
          |> String.split("\n", trim: true)
          |> Enum.map_join("", &(&1 <> "\tt\n"))
        end)

      if @mode == :clean do
        assert {:ok, _} = Tenancy.delete_workspace(f.ws)
        drop_audit_rows!(f.ws.id)
      else
        f.own |> Ecto.Changeset.change(self_minted: false) |> Repo.update!()
      end

      assert_raise InvalidBundleError, ~r/self_minted/, fn ->
        WorkspaceBundle.import_bundle(repack(manifest, dumps), mode: @mode)
      end

      row = Repo.get(ApiToken, f.own.id)

      if @mode == :clean,
        do: assert(is_nil(row)),
        else: refute(row.self_minted)
    end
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
end
