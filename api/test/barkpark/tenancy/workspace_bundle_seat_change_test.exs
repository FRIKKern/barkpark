defmodule Barkpark.Tenancy.WorkspaceBundleSeatChangeTest do
  @moduledoc """
  The seat change stamp across a workspace bundle (task-018e79d8734a1b08).

  * The export leaves `seat_change` out, so seat rows keep the shape they had
    before the column.
  * Every seat row an import writes (merge, observed or operator; clean) gets
    a new stamp from this database, so a role request the target made before
    the import is stale after it, including after a promotion or demotion.
  * Removing the seat closes its requests. A merge import leaves them closed.
  * A bundle whose `workspace_memberships` member names `seat_change` is
    refused before anything commits.
  """
  use Barkpark.DataCase, async: false

  @moduletag :capture_log

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Audit, Auth, Tenancy, Webhooks}
  alias Barkpark.Audit.Event
  alias Barkpark.Tenancy.{AccessRequests, Members, Membership, Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, Catalog, InvalidBundleError}
  alias Barkpark.Webhooks.Dispatcher

  setup do
    prev = System.get_env("BARKPARK_IMPORT_CONFINEMENT")

    on_exit(fn ->
      if prev,
        do: System.put_env("BARKPARK_IMPORT_CONFINEMENT", prev),
        else: System.delete_env("BARKPARK_IMPORT_CONFINEMENT")
    end)

    :ok
  end

  defp token!(ws, role) do
    raw = "bsc-#{role}-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "bsc", "production", ~w(read write admin))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, role, "api_token")
    token
  end

  defp role!(ws, name, actions) do
    {:ok, r} = Repo.insert(Role.changeset(%Role{}, %{name: name, workspace_id: ws.id}))

    for a <- actions,
        do:
          {:ok, _} =
            Repo.insert(RolePermission.changeset(%RolePermission{}, %{role_id: r.id, action: a}))
  end

  # U is seated as `viewer`; the bundle is exported with U's seat in it.
  defp fixture do
    ws = create_workspace!("bsc-#{System.unique_integer([:positive])}")
    _ = create_project!(ws)
    role!(ws, "viewer", ~w(read))
    role!(ws, "bottom", [])

    {:ok, u} =
      Accounts.register_user(%{
        email: "bsc-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    u = Accounts.confirm_provisioned_user(u)
    {:ok, _} = TenancyAuth.create_membership(ws.id, u.id, "viewer", "user")
    f = %{ws: ws, u: u, importer: token!(ws, "admin"), approver: token!(ws, "admin")}
    {:ok, bundle} = WorkspaceBundle.export(ws.id)
    Map.put(f, :bundle, bundle)
  end

  defp opts(:operator, _f), do: [mode: :merge]

  defp opts(mode, f) do
    System.put_env("BARKPARK_IMPORT_CONFINEMENT", Atom.to_string(mode))
    [mode: :merge, confine: true, grant_admin_to: {f.importer.id, "api_token"}]
  end

  defp stamps(ws_id) do
    from(m in Membership, where: m.workspace_id == ^ws_id, select: {m.id, m.seat_change})
    |> Repo.all()
    |> Map.new()
  end

  defp seat_role(f) do
    case TenancyAuth.membership(f.u.id, f.ws.id, :user) do
      nil -> nil
      seat -> seat.role
    end
  end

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

  defp member(manifest, table), do: Enum.find(manifest["tables"], &(&1["name"] == table))

  # The reviewer's cases (review_import_seat_rewrite_test.exs): the target's
  # own role request, the seat changed in the target, then a merge import
  # puts the source's seat row back.
  for mode <- [:enforce, :observe, :operator] do
    @mode mode

    for {change, role} <- [promoted: "member", demoted: "bottom"] do
      @role role

      test "#{mode}: a role request, seat #{change} after the ask, then a merge import: stale" do
        f = fixture()
        {:ok, %{id: rid}} = AccessRequests.request(f.u, f.ws.slug, nil, "admin")
        seat = %{type: :user, id: f.u.id}
        {:ok, _} = Members.update_role(f.ws.id, seat, @role)

        assert [%{stale: true}] = AccessRequests.list_pending(f.ws.id)
        assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle, opts(@mode, f))
        after_import = seat_role(f)

        assert [%{stale: true}] = AccessRequests.list_pending(f.ws.id)
        assert AccessRequests.approve(f.ws.id, rid, nil, f.approver) == {:error, :request_stale}
        assert seat_role(f) == after_import
      end
    end

    test "#{mode}: a merge import keeps the request closed after membership removal" do
      f = fixture()
      {:ok, %{id: rid}} = AccessRequests.request(f.u, f.ws.slug, nil, "admin")
      {:ok, _} = Members.remove_member(f.ws.id, %{type: :user, id: f.u.id})

      assert AccessRequests.list_pending(f.ws.id) == []
      assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle, opts(@mode, f))
      after_import = seat_role(f)

      assert AccessRequests.list_pending(f.ws.id) == []
      assert AccessRequests.approve(f.ws.id, rid, nil, f.approver) == {:error, :not_found}
      assert seat_role(f) == after_import
    end
  end

  for mode <- [:observe, :operator] do
    @mode mode

    test "#{mode}: merge restore audits a role change once and skips unchanged seats" do
      f = fixture()
      seat = %{type: :user, id: f.u.id}
      assert {:ok, _} = Members.update_role(f.ws.id, seat, "member")

      for _ <- 1..2 do
        assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle, opts(@mode, f))
        assert seat_role(f) == "viewer"
      end

      changes =
        for %{action: "role_changed", subject: subject} = event <-
              Audit.list_for_workspace(f.ws.id),
            subject == f.u.id,
            do: event

      assert [restored, _previous] = changes

      assert %{actor_type: "system", metadata: %{"from_role" => "member", "to_role" => "viewer"}} =
               restored

      assert :ok = Audit.verify_chain(f.ws.id)
    end

    test "#{mode}: every seat a merge import writes gets a new stamp" do
      f = fixture()
      before = stamps(f.ws.id)
      {manifest, _} = Archive.unpack(f.bundle)
      assert member(manifest, "workspace_memberships")["row_count"] == map_size(before)

      assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle, opts(@mode, f))
      later = stamps(f.ws.id)

      for {id, stamp} <- before,
          do: assert(later[id] not in [nil, stamp], "seat #{id} kept its stamp")
    end
  end

  test "merge restore appends after a restored audit tail ahead of the local sequence" do
    f = fixture()

    {:ok, event} =
      Audit.emit(%{category: "membership", action: "fixture_checkpoint", workspace_id: f.ws.id})

    {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
    {manifest, dumps} = Archive.unpack(bundle)
    audit = member(manifest, "audit_events")
    id_column = Enum.find_index(audit["columns"], &(&1 == "id"))
    restored_id = event.id + 100

    audit_dump =
      dumps["audit_events"]
      |> String.split("\t")
      |> List.replace_at(id_column, Integer.to_string(restored_id))
      |> Enum.join("\t")

    bundle = repack(manifest, %{dumps | "audit_events" => audit_dump})
    drop_audit_rows!(f.ws.id)

    TenancyAuth.membership(f.u, f.ws.id)
    |> Ecto.Changeset.change(role: "member")
    |> Repo.update!()

    assert {:ok, _} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
    assert [change, %{id: ^restored_id}] = Audit.list_for_workspace(f.ws.id)
    assert change.action == "role_changed"
    assert change.id > restored_id
    assert :ok = Audit.verify_chain(f.ws.id)
  end

  test "a history-only import advances the audit sequence before the next event" do
    f = fixture()

    {:ok, event} =
      Audit.emit(%{category: "membership", action: "checkpoint", workspace_id: f.ws.id})

    restored_id = event.id + 100
    {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
    history = partial_bundle(bundle, ["audit_events"], restored_id)
    drop_audit_rows!(f.ws.id)

    assert {:ok, %{tables: %{"audit_events" => 1}}} =
             WorkspaceBundle.import_bundle(history, mode: :merge)

    assert {:ok, next} =
             Audit.emit(%{category: "membership", action: "after_restore", workspace_id: f.ws.id})

    assert next.id > restored_id
    assert :ok = Audit.verify_chain(f.ws.id)
  end

  test "a seats-only merge appends after an audit tail left ahead of the sequence" do
    f = fixture()

    {:ok, event} =
      Audit.emit(%{category: "membership", action: "checkpoint", workspace_id: f.ws.id})

    restored_id = event.id + 100
    drop_audit_rows!(f.ws.id)
    Repo.insert!(%{event | id: restored_id})

    TenancyAuth.membership(f.u, f.ws.id)
    |> Ecto.Changeset.change(role: "member")
    |> Repo.update!()

    seats = partial_bundle(f.bundle, ["workspace_memberships"])
    assert {:ok, _} = WorkspaceBundle.import_bundle(seats, mode: :merge)
    assert [change, %{id: ^restored_id}] = Audit.list_for_workspace(f.ws.id)
    assert change.action == "role_changed"
    assert change.id > restored_id
    assert :ok = Audit.verify_chain(f.ws.id)
  end

  test "an operator merge refuses an audit ID owned by another workspace" do
    f = fixture()
    other = create_workspace!("other-audit-#{System.unique_integer([:positive])}")

    {:ok, existing} =
      Audit.emit(%{category: "membership", action: "other", workspace_id: other.id})

    {:ok, event} =
      Audit.emit(%{category: "membership", action: "checkpoint", workspace_id: f.ws.id})

    {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
    history = partial_bundle(bundle, ["audit_events"], existing.id)
    drop_audit_rows!(f.ws.id)

    assert_raise InvalidBundleError, ~r/existing row of another workspace/, fn ->
      WorkspaceBundle.import_bundle(history, mode: :merge)
    end

    assert Repo.get!(Event, existing.id) == existing
    refute Repo.get(Event, event.id)
    assert :ok = Audit.verify_chain(other.id)
  end

  test "a restored role change reaches organization-scoped audit subscriptions" do
    f = fixture()
    {:ok, org} = Tenancy.create_organization(%{slug: "restore-role-hooks", name: "Role hooks"})
    {:ok, _} = Tenancy.assign_workspace_to_organization(f.ws, org.id)
    {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
    seats = partial_bundle(bundle, ["workspace_memberships"])

    {:ok, webhook} =
      Webhooks.create_webhook(%{
        "name" => "Restored roles",
        "url" => "https://sink.example/hook",
        "secret" => "test-secret",
        "audit_categories" => ["membership"],
        "audit_actions" => ["role_changed"],
        "organization_id" => org.id
      })

    TenancyAuth.membership(f.u, f.ws.id)
    |> Ecto.Changeset.change(role: "member")
    |> Repo.update!()

    assert {:ok, _} = WorkspaceBundle.import_bundle(seats, mode: :merge)
    assert [event] = Audit.list_for_workspace(f.ws.id)
    assert event.metadata["organization_id"] == org.id
    assert {[%{id: id}], payload} = Dispatcher.audit_targets(event)
    assert id == webhook.id
    assert Jason.decode!(payload)["organization_id"] == org.id
  end

  test "clean: every seat a restore writes gets a new stamp" do
    f = fixture()
    before = stamps(f.ws.id)
    assert {:ok, _} = Tenancy.delete_workspace(f.ws)
    drop_audit_rows!(f.ws.id)

    assert {:ok, _} = WorkspaceBundle.import_bundle(f.bundle)
    later = stamps(f.ws.id)
    assert Map.keys(later) == Map.keys(before)

    for {id, stamp} <- before,
        do: assert(later[id] != stamp, "seat #{id} kept its stamp")
  end

  test "the export leaves seat_change out; seat rows keep the shape they had before it" do
    f = fixture()
    {manifest, dumps} = Archive.unpack(f.bundle)

    for table <- ["workspace_memberships", "workspace_access_requests"] do
      cols = member(manifest, table)["columns"]
      refute "seat_change" in cols
      assert cols == Catalog.non_generated_columns(Repo, table) -- ["seat_change"]
    end

    cols = member(manifest, "workspace_memberships")["columns"]

    for row <- String.split(dumps["workspace_memberships"], "\n", trim: true),
        do: assert(length(String.split(row, "\t")) == length(cols))
  end

  for mode <- [:merge, :clean] do
    @mode mode

    test "#{mode}: a bundle whose memberships name seat_change is refused and writes nothing" do
      f = fixture()
      {manifest, dumps} = Archive.unpack(f.bundle)
      forged = "00000000-0000-0000-0000-0000000000aa"

      manifest =
        Map.update!(manifest, "tables", fn tables ->
          Enum.map(tables, fn
            %{"name" => "workspace_memberships"} = m ->
              Map.update!(m, "columns", &(&1 ++ ["seat_change"]))

            m ->
              m
          end)
        end)

      dumps =
        Map.update!(dumps, "workspace_memberships", fn body ->
          body
          |> String.split("\n", trim: true)
          |> Enum.map_join("", &(&1 <> "\t" <> forged <> "\n"))
        end)

      bundle = repack(manifest, dumps)

      if @mode == :clean do
        assert {:ok, _} = Tenancy.delete_workspace(f.ws)
        drop_audit_rows!(f.ws.id)
      end

      before = stamps(f.ws.id)

      assert_raise InvalidBundleError, ~r/seat_change/, fn ->
        WorkspaceBundle.import_bundle(bundle, mode: @mode)
      end

      assert stamps(f.ws.id) == before
      refute forged in Map.values(stamps(f.ws.id))
    end
  end

  # The access-request member is left out whole, so a seat_change it names is
  # not refused: the import succeeds and none of its rows lands.
  for mode <- [:merge, :clean] do
    @mode mode

    test "#{mode}: an access-request member naming seat_change imports, and none of its rows lands" do
      f = fixture()
      {:ok, _} = AccessRequests.request(f.u, f.ws.slug, nil, "admin")
      {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
      {manifest, dumps} = Archive.unpack(bundle)
      forged = "00000000-0000-0000-0000-0000000000bb"
      table = "workspace_access_requests"
      assert member(manifest, table)["row_count"] == 1

      manifest =
        Map.update!(manifest, "tables", fn tables ->
          Enum.map(tables, fn
            %{"name" => ^table} = m -> Map.update!(m, "columns", &(&1 ++ ["seat_change"]))
            m -> m
          end)
        end)

      dumps =
        Map.update!(dumps, table, fn body ->
          body
          |> String.split("\n", trim: true)
          |> Enum.map_join("", &(&1 <> "\t" <> forged <> "\n"))
        end)

      ws_id = Ecto.UUID.dump!(f.ws.id)

      if @mode == :clean do
        assert {:ok, _} = Tenancy.delete_workspace(f.ws)
        drop_audit_rows!(f.ws.id)
      else
        Repo.query!("DELETE FROM workspace_access_requests WHERE workspace_id = $1", [ws_id])
      end

      assert {:ok, stats} =
               WorkspaceBundle.import_bundle(repack(manifest, dumps), mode: @mode)

      assert stats.access_requests_left_out == 1

      assert %{rows: [[0]]} =
               Repo.query!(
                 "SELECT count(*) FROM workspace_access_requests WHERE workspace_id = $1",
                 [ws_id]
               )

      assert %{rows: [[0]]} =
               Repo.query!(
                 "SELECT count(*) FROM workspace_access_requests WHERE seat_change = $1",
                 [Ecto.UUID.dump!(forged)]
               )
    end
  end

  test "an unconfined merge refuses a seat whose principal type is omitted" do
    f = fixture()
    seat = TenancyAuth.membership(f.u, f.ws.id)
    {:ok, bundle} = WorkspaceBundle.export(f.ws.id)
    {manifest, dumps} = Archive.unpack(bundle)
    table = "workspace_memberships"
    columns = member(manifest, table)["columns"]
    cols = List.delete(columns, "principal_type")
    missing_id = Ecto.UUID.generate()

    row =
      dumps[table]
      |> String.split("\n", trim: true)
      |> Enum.map(&Map.new(Enum.zip(columns, String.split(&1, "\t"))))
      |> Enum.find(&(&1["id"] == seat.id))
      |> Map.put("principal_id", missing_id)

    body = Enum.map_join(cols, "\t", &Map.fetch!(row, &1)) <> "\n"

    manifest =
      update_in(manifest["tables"], fn tables ->
        Enum.map(tables, fn
          %{"name" => ^table} = m ->
            %{
              m
              | "columns" => cols,
                "row_count" => 1,
                "md5" => Base.encode16(:erlang.md5(body), case: :lower)
            }

          m ->
            m
        end)
      end)

    bundle = repack(manifest, Map.put(dumps, table, body))

    error =
      assert_raise InvalidBundleError, fn ->
        WorkspaceBundle.import_bundle(bundle, mode: :merge)
      end

    assert error.code == "invalid_bundle"
    assert error.message =~ "principal_type"
    assert %{principal_type: "user", principal_id: user_id} = Repo.get!(Membership, seat.id)
    assert user_id == f.u.id
  end

  defp partial_bundle(bundle, tables, audit_id \\ nil) do
    {manifest, dumps} = Archive.unpack(bundle)
    names = ["workspaces" | tables]
    manifest = update_in(manifest["tables"], &Enum.filter(&1, fn t -> t["name"] in names end))
    dumps = Map.take(dumps, names)

    dumps =
      if audit_id do
        id_column = Enum.find_index(member(manifest, "audit_events")["columns"], &(&1 == "id"))

        update_in(dumps["audit_events"], fn dump ->
          dump
          |> String.split("\t")
          |> List.replace_at(id_column, Integer.to_string(audit_id))
          |> Enum.join("\t")
        end)
      else
        dumps
      end

    repack(manifest, dumps)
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
