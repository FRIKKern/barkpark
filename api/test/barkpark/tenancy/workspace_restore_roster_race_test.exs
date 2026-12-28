defmodule Barkpark.Tenancy.WorkspaceRestoreRosterRaceTest do
  use ExUnit.Case, async: false

  import Barkpark.AccountsFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Audit, Repo, Scim, Sso, Tenancy, Unboxed}
  alias Barkpark.Accounts.Privacy
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Plugins.Tickets.Keys
  alias Barkpark.Scim.Group

  alias Barkpark.Tenancy.{
    AccessRequests,
    Auth,
    DefaultScopeCache,
    Invitation,
    Members,
    Membership,
    Workspace,
    WorkspaceBundle
  }

  alias Barkpark.Tenancy.WorkspaceBundle.{Archive, InvalidBundleError}

  setup do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    slug = "restore-roster-#{System.unique_integer([:positive])}"

    {org, workspace, user} =
      Unboxed.run(fn ->
        {:ok, org} = Tenancy.create_organization(%{slug: slug, name: slug})
        {:ok, workspace} = Tenancy.create_workspace(%{slug: slug, name: slug})
        {:ok, workspace} = Tenancy.assign_workspace_to_organization(workspace, org.id)
        {org, workspace, register_user("#{slug}@example.com")}
      end)

    on_exit(fn ->
      Unboxed.run(fn ->
        {:ok, _} = Tenancy.delete_workspace(workspace)
        Repo.delete!(org)
        Repo.delete!(Accounts.get_user(user.id))
      end)
    end)

    %{org: org, workspace: workspace, user: user}
  end

  for provider <- [:scim, :oidc] do
    @provider provider

    test "#{provider} sync can finish while partial restore waits in the FK pass", %{
      org: org,
      workspace: workspace,
      user: user
    } do
      Unboxed.run(fn ->
        group =
          Repo.insert!(%Group{
            organization_id: org.id,
            display_name: "Admins",
            role_name: "admin"
          })

        bundle = partial_bundle(workspace, ["workspace_memberships"])
        # Restore has no rows to upsert. It still drops the seat FK and takes
        # both relation locks, even though this is a partial bundle.
        {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")

        sync = fn ->
          case @provider do
            :scim -> Scim.add_group_member(org, group, user.id)
            :oidc -> {:ok, Sso.set_org_member_role(org.id, user.id, "admin")}
          end
        end

        restore = fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end

        {synced, restored} =
          race(
            &(String.contains?(&1, ~s(FROM "workspaces")) and String.ends_with?(&1, "FOR SHARE")),
            sync,
            restore,
            &fk_pass_wait?/1
          )

        assert {:ok, 1} = synced
        assert {:ok, %{attempts: 1}} = restored

        # Also start sync after the FK has actually been dropped and before
        # Restore has left the FK pass.
        {restored, synced} = race(&drops_seat_fk?/1, restore, sync)
        assert {:ok, %{attempts: 1}} = restored
        assert {:ok, _} = synced
        assert Auth.membership(user, workspace.id).role == "admin"
      end)
    end
  end

  test "a seat merge retries when the audit-chain holder still needs the workspace table", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
      bundle = partial_bundle(workspace, ["workspace_memberships"])
      supervisor = start_supervised!(Task.Supervisor)
      ref = make_ref()

      :ok =
        :telemetry.attach(
          ref,
          [:barkpark, :workspace_bundle, :import, :lock_refused],
          fn _, %{attempt: attempt}, %{code: code}, parent ->
            send(parent, {ref, attempt, code})

            receive do
              {^ref, :retry} -> :ok
            after
              5_000 -> flunk("the audit holder did not release its lock")
            end
          end,
          self()
        )

      try do
        {:ok, restore} =
          Repo.transaction(fn ->
            Audit.lock_chain!(workspace.id)

            restore =
              Task.Supervisor.async_nolink(supervisor, fn ->
                Unboxed.run(fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end)
              end)

            assert_receive {^ref, 1, "ddl_lock_not_available"}, 5_000
            assert Repo.get!(Workspace, workspace.id)
            restore
          end)

        send(restore.pid, {ref, :retry})
        assert {:ok, %{attempts: 2}} = Task.await(restore, 15_000)
      after
        :telemetry.detach(ref)
      end
    end)
  end

  test "invitation acceptance and restore serialize before touching invitations", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      invitation =
        Repo.insert!(%Invitation{workspace_id: workspace.id, user_id: user.id, role: "member"})

      bundle = partial_bundle(workspace, ["workspace_invitations"])

      {restore, accept} =
        race(
          &users_table_lock?/1,
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          fn -> Members.accept_invitation(user.id, invitation.id) end
        )

      assert {:ok, %{attempts: 1}} = restore
      assert {:ok, %{role: "member"}} = accept
      refute Repo.get(Invitation, invitation.id)
    end)
  end

  test "erasure and restore serialize before touching memberships or requests", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      assert {:ok, _} = AccessRequests.request(user, workspace.slug, nil)
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
      bundle = partial_bundle(workspace, ["workspace_memberships", "workspace_access_requests"])

      {restore, erasure} =
        race(
          &users_table_lock?/1,
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          fn -> Privacy.erase_subject(user) end
        )

      assert {:ok, %{attempts: 1}} = restore
      assert {:ok, %{memberships_deleted: 1, access_requests_deleted: 1}} = erasure
      refute Auth.membership(user, workspace.id)
      assert AccessRequests.list_for_user(user.id) == []
    end)
  end

  test "reclaim locks users before a token bundle reaches the FK pass", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      user = Repo.update!(Ecto.Changeset.change(user, confirmed_at: nil))

      {:ok, token} =
        Barkpark.Auth.create_token("reclaim-#{user.id}", "personal", "production", ["read"], nil,
          owner_user_id: user.id
        )

      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(token) end) end)
      bundle = partial_bundle(workspace, ["api_tokens"])

      {reclaimed, restored} =
        race(
          &String.contains?(&1, ~s(FROM "api_tokens")),
          fn -> Privacy.reclaim_unconfirmed(user) end,
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          &check_waiting_query(&1, fn query -> users_table_lock?(query) end)
        )

      assert {:ok, %{confirmed_at: %DateTime{}}} = reclaimed
      assert Repo.reload!(token).revoked_at
      assert {:ok, %{attempts: 1}} = restored
    end)
  end

  @tag :r13_regression
  test "workspace token mint waits before touching api_tokens during the restore FK pass", %{
    workspace: workspace
  } do
    Unboxed.run(fn ->
      bundle = partial_bundle(workspace, ["api_tokens"])
      token_id = Ecto.UUID.generate()

      on_exit(fn ->
        Unboxed.run(fn -> Repo.delete_all(from t in ApiToken, where: t.id == ^token_id) end)
      end)

      mint = fn ->
        try do
          Barkpark.Auth.create_token(
            "restore-race-#{workspace.id}",
            "restore race",
            "production",
            ["read"],
            workspace.id,
            id: token_id
          )
        rescue
          error in Postgrex.Error -> {:error, error}
        end
      end

      {restore, minted} =
        race(
          &(&1 == "LOCK TABLE public.workspaces IN ACCESS EXCLUSIVE MODE"),
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          mint
        )

      assert {:ok, %{attempts: 1}} = restore
      assert {:ok, %ApiToken{id: id}} = minted
      assert %Membership{principal_id: ^id} = Auth.membership(%ApiToken{id: id}, workspace.id)
    end)
  end

  @tag :ticket_key_mint_regression
  test "ticket key mint waits before touching api_tokens during the restore FK pass", %{
    workspace: workspace
  } do
    Unboxed.run(fn ->
      bundle = partial_bundle(workspace, ["api_tokens"])
      name = "ticket key for #{workspace.id}"

      on_exit(fn ->
        Unboxed.run(fn ->
          Repo.delete_all(from t in ApiToken, where: t.kind == "ticket" and t.name == ^name)
        end)
      end)

      mint = fn ->
        try do
          Keys.mint(%{name: name, workspace_id: workspace.id})
        rescue
          error in Postgrex.Error -> {:error, error}
        end
      end

      {restored, minted} =
        race(
          &(&1 == "LOCK TABLE public.workspaces IN ACCESS EXCLUSIVE MODE"),
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          mint
        )

      assert {:ok, %{attempts: 1}} = restored
      assert {:ok, %{key: %ApiToken{kind: "ticket"} = key, raw: "bptk_" <> _ = raw}} = minted
      assert key.workspace_id == workspace.id
      assert {:ok, ^key} = Keys.verify(raw)
      refute Auth.membership(key, workspace.id)
    end)
  end

  test "roster removal waits for erasure before touching requests or seats", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      assert {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
      assert {:ok, _} = AccessRequests.request(user, workspace.slug, "Please review", "admin")

      {erasure, removal} =
        race(
          &String.starts_with?(&1, ~s(DELETE FROM "workspace_access_requests")),
          fn -> Privacy.erase_subject(user) end,
          fn -> Members.remove_member(workspace.id, %{type: :user, id: user.id}) end,
          &check_waiting_query(&1, fn query ->
            String.contains?(query, "pg_advisory_xact_lock")
          end)
        )

      assert {:ok, %{memberships_deleted: 1, access_requests_deleted: 1}} = erasure
      assert removal == {:error, :not_found}
      assert AccessRequests.list_for_user(user.id) == []
    end)
  end

  test "roster removal waits for erasure before touching invitations", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      invitation = seat_with_invitation!(workspace, user)

      {erasure, removal} =
        race(
          &deletes_invitations?/1,
          fn -> Privacy.erase_subject(user) end,
          fn -> Members.remove_member(workspace.id, %{type: :user, id: user.id}) end,
          &check_waiting_query(&1, fn query ->
            String.contains?(query, "pg_advisory_xact_lock")
          end)
        )

      assert {:ok, %{memberships_deleted: 1, invitations_deleted: 1}} = erasure
      assert removal == {:error, :not_found}
      refute Repo.get(Invitation, invitation.id)
    end)
  end

  for path <- [:remove_member, :delete_user_memberships] do
    @path path

    test "accepting an invitation while #{path} deletes it answers not found", %{
      workspace: workspace,
      user: user
    } do
      Unboxed.run(fn ->
        invitation = seat_with_invitation!(workspace, user)

        {removal, accept} =
          race(
            &deletes_invitations?/1,
            fn -> remove_seat(@path, workspace, user) end,
            fn -> Members.accept_invitation(user.id, invitation.id) end,
            &check_waiting_query(&1, fn query -> deletes_invitations?(query) end)
          )

        assert {:ok, _} = removal
        assert accept == {:error, :not_found}
        refute Auth.membership(user, workspace.id)
        refute Repo.get(Invitation, invitation.id)
      end)
    end

    test "#{path} waits for an acceptance that holds the invitation", %{
      workspace: workspace,
      user: user
    } do
      Unboxed.run(fn ->
        invitation = seat_with_invitation!(workspace, user)

        {accept, removal} =
          race(
            &deletes_invitations?/1,
            fn -> Members.accept_invitation(user.id, invitation.id) end,
            fn -> remove_seat(@path, workspace, user) end,
            &check_waiting_query(&1, fn query -> deletes_invitations?(query) end)
          )

        assert {:ok, %{role: "member"}} = accept
        assert {:ok, _} = removal
        refute Auth.membership(user, workspace.id)
        refute Repo.get(Invitation, invitation.id)
      end)
    end
  end

  for door <- [:decline_invitation, :cancel_invitation] do
    @door door

    test "#{door} answers not found when a removal deletes the invitation first", %{
      workspace: workspace,
      user: user
    } do
      Unboxed.run(fn ->
        invitation = seat_with_invitation!(workspace, user)

        {removal, closed} =
          race(
            &deletes_invitations?/1,
            fn -> remove_seat(:remove_member, workspace, user) end,
            fn -> close_invitation(@door, workspace, user, invitation) end,
            &check_waiting_query(&1, fn query -> deletes_invitations?(query) end)
          )

        assert {:ok, _} = removal
        assert closed == {:error, :not_found}
        refute Auth.membership(user, workspace.id)
        refute Repo.get(Invitation, invitation.id)
      end)
    end
  end

  test "bulk seat removal waits for restore before touching seats or invitations", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      invitation = seat_with_invitation!(workspace, user)
      bundle = partial_bundle(workspace, ["workspace_invitations", "workspace_memberships"])

      {restore, removal} =
        race(
          &(&1 == "LOCK TABLE public.workspaces IN ACCESS EXCLUSIVE MODE"),
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          fn -> remove_seat(:delete_user_memberships, workspace, user) end,
          &check_waiting_query(&1, fn query ->
            query == "LOCK TABLE public.workspaces IN ROW SHARE MODE"
          end)
        )

      assert {:ok, %{attempts: 1}} = restore
      assert {:ok, {1, _}} = removal
      refute Auth.membership(user, workspace.id)
      refute Repo.get(Invitation, invitation.id)
    end)
  end

  test "erasure rejects a replacement request from the stale confirmed user", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      {:ok, seat} = Auth.create_membership(workspace.id, user.id, "contributor", "user")
      assert {:ok, _} = AccessRequests.request(user, workspace.slug, nil, "admin")
      Repo.update!(Ecto.Changeset.change(seat, role: "member"))

      {erasure, replacement} =
        race(
          &String.starts_with?(&1, ~s(DELETE FROM "workspace_access_requests")),
          fn -> Privacy.erase_subject(user) end,
          fn -> AccessRequests.request(user, workspace.slug, "Personal note", "admin") end
        )

      assert {:ok, %{access_requests_deleted: 1}} = erasure
      assert replacement == {:error, :email_unconfirmed}
      assert AccessRequests.list_for_user(user.id) == []
    end)
  end

  test "OIDC removal checks for a sole owner after a concurrent demotion", %{
    org: org,
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      other = register_user("#{workspace.slug}-oidc-owner@example.com")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(other) end) end)

      for owner <- [user, other],
          do: assert({:ok, _} = Auth.create_membership(workspace.id, owner.id, "owner", "user"))

      connection = %{
        id: Ecto.UUID.generate(),
        organization_id: org.id,
        group_role_mappings: %{"owners" => "owner"}
      }

      {demotion, count} =
        race(
          &String.starts_with?(&1, ~s(UPDATE "workspace_memberships")),
          fn -> Members.update_role(workspace.id, %{type: :user, id: other.id}, "member") end,
          fn -> Sso.remove_unmapped_user(connection, user) end,
          fn _pid -> :ok end,
          allow_completion: true
        )

      assert {:ok, %{role: "member"}} = demotion
      assert count == 0
      assert Auth.membership(user, workspace.id).role == "owner"
    end)
  end

  test "OIDC removal sees the remaining owner after account erasure commits", %{
    org: org,
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      other = register_user("#{workspace.slug}-erase-owner@example.com")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(Accounts.get_user(other.id)) end) end)

      for owner <- [user, other],
          do: assert({:ok, _} = Auth.create_membership(workspace.id, owner.id, "owner", "user"))

      connection = %{
        id: Ecto.UUID.generate(),
        organization_id: org.id,
        group_role_mappings: %{"owners" => "owner"}
      }

      {erasure, count} =
        race(
          &String.starts_with?(&1, ~s(DELETE FROM "workspace_memberships")),
          fn -> Privacy.erase_subject(other) end,
          fn -> Sso.remove_unmapped_user(connection, user) end,
          &check_waiting_query(&1, fn query ->
            String.contains?(query, "pg_advisory_xact_lock")
          end),
          allow_completion: true
        )

      assert {:ok, %{memberships_deleted: 1}} = erasure
      refute Auth.membership(other, workspace.id)
      assert %{role: "owner"} = Auth.membership(user, workspace.id)
      assert count == 0
    end)
  end

  for foreign_reference <- [:workspace_id, :id] do
    @foreign_reference foreign_reference

    test "a seats-only restore with a foreign #{foreign_reference} leaves its audit writer free",
         %{
           workspace: workspace,
           user: user
         } do
      Unboxed.run(fn ->
        slug = "#{workspace.slug}-foreign"
        {:ok, foreign} = Tenancy.create_workspace(%{slug: slug, name: slug})
        on_exit(fn -> Unboxed.run(fn -> Tenancy.delete_workspace(foreign) end) end)

        {:ok, root_seat} = Auth.create_membership(workspace.id, user.id, "admin", "user")
        {:ok, foreign_seat} = Auth.create_membership(foreign.id, user.id, "member", "user")

        bundle = partial_bundle(workspace, ["workspace_memberships"])
        {manifest, dumps} = Archive.unpack(bundle)
        dump = String.replace(dumps["workspace_memberships"], root_seat.id, foreign_seat.id)

        dump =
          if @foreign_reference == :workspace_id,
            do: String.replace(dump, workspace.id, foreign.id),
            else: dump

        # Leave room for the old import to upsert the foreign seat by primary key.
        Repo.delete!(root_seat)
        bundle = pack(manifest, %{dumps | "workspace_memberships" => dump})

        {audit, restore} =
          race(
            &String.contains?(&1, "pg_advisory_xact_lock"),
            fn ->
              Audit.emit(%{
                category: "membership",
                action: "fixture_checkpoint",
                workspace_id: foreign.id
              })
            end,
            fn ->
              try do
                WorkspaceBundle.import_bundle(bundle, mode: :merge)
              rescue
                error in InvalidBundleError -> {:error, error}
              end
            end,
            fn _pid -> :ok end,
            allow_completion: true
          )

        assert {:ok, %{workspace_id: id}} = audit
        assert id == foreign.id
        assert {:error, %InvalidBundleError{code: "invalid_bundle", message: message}} = restore
        assert message =~ "outside the bundle's workspace"
        assert %{role: "member"} = Auth.membership(user, foreign.id)
        refute Auth.membership(user, workspace.id)
        assert :ok = Audit.verify_chain(foreign.id)
      end)
    end
  end

  test "roster removal cannot remove the last owner while SCIM demotes the other", %{
    org: org,
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      other = register_user("#{workspace.slug}-second@example.com")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(other) end) end)

      for owner <- [user, other],
          do: assert({:ok, _} = Auth.create_membership(workspace.id, owner.id, "owner", "user"))

      group =
        Repo.insert!(%Group{organization_id: org.id, display_name: "Owners", role_name: "owner"})

      {demotion, removal} =
        race(
          &String.starts_with?(&1, ~s(UPDATE "workspace_memberships")),
          fn -> Scim.remove_group_member(org, group, user.id) end,
          fn -> Members.remove_member(workspace.id, %{type: :user, id: other.id}) end,
          fn _pid -> :ok end,
          allow_completion: true
        )

      assert {:ok, 1} = demotion
      assert removal == {:error, :last_owner}
      assert Auth.membership(other, workspace.id).role == "owner"
    end)
  end

  @tag :r10_regression
  test "erasure checks for the last owner after OIDC removes the other owner", %{
    org: org,
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      other = register_user("#{workspace.slug}-remaining-owner@example.com")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(Accounts.get_user(other.id)) end) end)

      for owner <- [user, other],
          do: assert({:ok, _} = Auth.create_membership(workspace.id, owner.id, "owner", "user"))

      connection = %{
        id: Ecto.UUID.generate(),
        organization_id: org.id,
        group_role_mappings: %{"owners" => "owner"}
      }

      {removed, erasure} =
        race(
          &String.starts_with?(&1, ~s(DELETE FROM "workspace_memberships")),
          fn -> Sso.remove_unmapped_user(connection, user) end,
          fn -> Privacy.erase_subject(other) end,
          &check_waiting_query(&1, fn query ->
            String.contains?(query, "pg_advisory_xact_lock")
          end)
        )

      assert removed == 1
      assert erasure == {:error, :last_owner}
      refute Auth.membership(user, workspace.id)
      assert %{role: "owner"} = Auth.membership(other, workspace.id)
      assert Accounts.get_user(other.id).email == other.email
    end)
  end

  @tag :r10_regression
  test "a full bundle rejects invalid staged seats before locking its audit chain or changing triggers",
       %{workspace: workspace, user: user} do
    Unboxed.run(fn ->
      foreign = another_workspace(workspace)
      {:ok, seat} = Auth.create_membership(workspace.id, user.id, "admin", "user")
      {:ok, foreign_seat} = Auth.create_membership(foreign.id, user.id, "member", "user")
      checkpoint(workspace)

      {:ok, bundle} = WorkspaceBundle.export(workspace.id)
      {manifest, dumps} = Archive.unpack(bundle)

      assert Enum.any?(
               manifest["tables"],
               &match?(%{"name" => "audit_events", "row_count" => 1}, &1)
             )

      seats = dumps["workspace_memberships"]

      no_keys =
        update_in(manifest["tables"], fn tables ->
          Enum.map(tables, fn
            %{"name" => "workspace_memberships"} = entry ->
              Map.put(entry, "order_columns", [])

            entry ->
              entry
          end)
        end)

      for {manifest, staged, message} <- [
            {manifest, String.replace(seats, workspace.id, foreign.id), "workspace_id"},
            {manifest, String.replace(seats, seat.id, foreign_seat.id), "existing row"},
            {no_keys, seats, "non-empty order_columns"}
          ] do
        assert_seat_preflight(fn ->
          error =
            assert_raise InvalidBundleError, fn ->
              WorkspaceBundle.import_bundle(
                pack(manifest, %{dumps | "workspace_memberships" => staged}),
                mode: :merge
              )
            end

          assert error.message =~ message
        end)

        assert %{role: "admin", id: id} = Auth.membership(user, workspace.id)
        assert id == seat.id
        assert %{role: "member", id: id} = Auth.membership(user, foreign.id)
        assert id == foreign_seat.id
      end
    end)
  end

  for {confinement, keys, message} <- [
        {:operator, ["id", "workspace_id"], "order_columns"},
        {:observe, ["id"], "workspace_id"},
        {:enforce, ["id"], "workspace_id"}
      ] do
    @confinement confinement
    @keys keys
    @message message

    @tag :r12_regression
    test "#{confinement} rejects invalid seats before audit locking or trigger DDL", %{
      workspace: workspace,
      user: user
    } do
      Unboxed.run(fn ->
        foreign = another_workspace(workspace)
        {:ok, seat} = Auth.create_membership(workspace.id, user.id, "owner", "user")
        {manifest, dumps} = Archive.unpack(partial_bundle(workspace, ["workspace_memberships"]))

        {opts, dumps} =
          if @confinement == :operator do
            {[], dumps}
          else
            confinement_mode(@confinement)
            seats = String.replace(dumps["workspace_memberships"], workspace.id, foreign.id)

            {[confine: true, grant_admin_to: {user.id, "user"}],
             Map.put(dumps, "workspace_memberships", seats)}
          end

        manifest =
          update_in(manifest["tables"], fn entries ->
            Enum.map(entries, fn
              %{"name" => "workspace_memberships"} = entry ->
                Map.put(entry, "order_columns", @keys)

              entry ->
                entry
            end)
          end)

        bundle = pack(manifest, dumps)

        assert_seat_preflight(fn ->
          error =
            assert_raise InvalidBundleError, fn ->
              WorkspaceBundle.import_bundle(bundle, [mode: :merge] ++ opts)
            end

          assert error.message =~ @message
        end)

        assert %{id: id, role: "owner"} = Auth.membership(user, workspace.id)
        assert id == seat.id
      end)
    end
  end

  for mode <- [:clean, :merge] do
    @mode mode

    @tag :r13_regression
    test "operator #{@mode} rejects a membership conflict strategy before audit locking or DDL",
         %{
           workspace: workspace,
           user: user
         } do
      Unboxed.run(fn ->
        {:ok, _} = Auth.create_membership(workspace.id, user.id, "owner", "user")
        {manifest, dumps} = Archive.unpack(partial_bundle(workspace, ["workspace_memberships"]))

        manifest =
          update_seat_entry(manifest, &Map.put(&1, "import_strategy", "insert_on_conflict"))

        assert_seat_preflight(fn ->
          assert_raise InvalidBundleError, ~r/workspace_memberships.*import_strategy.*copy/, fn ->
            WorkspaceBundle.import_bundle(pack(manifest, dumps), mode: @mode)
          end
        end)
      end)
    end
  end

  for confinement <- [:observe, :enforce],
      invalid <- [:unusable_arbiter, :missing_write_key] do
    @confinement confinement
    @invalid invalid

    @tag :r13_regression
    test "#{confinement} rejects #{invalid} before audit locking or DDL", %{
      workspace: workspace,
      user: user
    } do
      confinement_mode(@confinement)

      Unboxed.run(fn ->
        {:ok, seat} = Auth.create_membership(workspace.id, user.id, "owner", "user")
        {manifest, dumps} = Archive.unpack(partial_bundle(workspace, ["workspace_memberships"]))
        keys = ~w(workspace_id principal_type principal_id)
        manifest = update_seat_entry(manifest, &Map.put(&1, "order_columns", keys))

        assert {:error, :restore_schema} =
                 DefaultScopeCache.transaction(fn ->
                   {manifest, dumps, message} = invalid_seat_write_key(@invalid, manifest, dumps)
                   bundle = pack(manifest, dumps)

                   assert_seat_preflight(fn ->
                     assert_raise InvalidBundleError, message, fn ->
                       WorkspaceBundle.import_bundle(bundle,
                         mode: :merge,
                         confine: true,
                         grant_admin_to: {user.id, "user"}
                       )
                     end
                   end)

                   Repo.rollback(:restore_schema)
                 end)

        assert Auth.membership(user, workspace.id) == seat
      end)
    end
  end

  for revocation <- [:erase_subject, :reclaim_unconfirmed] do
    @revocation revocation

    @tag :r12_regression
    test "legacy Default token rotation waits before locking the token during #{revocation}", %{
      user: user
    } do
      Unboxed.run(fn ->
        user =
          if @revocation == :reclaim_unconfirmed,
            do: Repo.update!(Ecto.Changeset.change(user, confirmed_at: nil)),
            else: user

        default = Tenancy.get_default_workspace()
        label = "app:#{user.email}"

        {:ok, token} =
          Barkpark.Auth.create_token(
            "legacy-#{user.id}",
            label,
            "production",
            ["admin"],
            default.id
          )

        assert is_nil(token.owner_user_id)

        on_exit(fn ->
          Unboxed.run(fn ->
            ids =
              Repo.all(
                from t in ApiToken,
                  where: t.id == ^token.id or t.label == ^label,
                  select: t.id
              )

            Repo.delete_all(from j in Oban.Job, where: fragment("?->>'token_id'", j.args) in ^ids)

            Repo.delete_all(
              from m in Membership,
                where: m.principal_type == "api_token" and m.principal_id in ^ids
            )

            Repo.delete_all(from t in ApiToken, where: t.id in ^ids)
          end)
        end)

        {revoked, rotation} =
          race(
            &String.starts_with?(&1, "SELECT pg_advisory_xact_lock("),
            fn -> apply(Privacy, @revocation, [user]) end,
            fn -> Barkpark.Auth.rotate_token(token.id, token, workspace_id: default.id) end,
            &waiting_for_audit_before_token_lock/1
          )

        assert {:ok, _} = revoked
        assert rotation == {:error, :not_rotatable}
        assert Repo.reload!(token).revoked_at
      end)
    end
  end

  @tag :r12_regression
  test "restoring a roster cannot demote the remaining owner after erasure", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      successor = register_user("successor-#{workspace.slug}@example.com")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(successor) end) end)
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "owner", "user")
      {:ok, _} = Auth.create_membership(workspace.id, successor.id, "admin", "user")
      bundle = partial_bundle(workspace, ["workspace_memberships"])

      assert {:ok, _} =
               Members.update_role(workspace.id, %{type: :user, id: successor.id}, "owner")

      assert {:ok, %{memberships_deleted: 1}} = Privacy.erase_subject(user)
      owner = Auth.membership(successor, workspace.id)
      history = Audit.list_for_workspace(workspace.id)
      assert owner.role == "owner"

      assert_raise InvalidBundleError, ~r/at least one owner/, fn ->
        WorkspaceBundle.import_bundle(bundle, mode: :merge)
      end

      assert Auth.membership(successor, workspace.id) == owner
      refute Auth.membership(user, workspace.id)
      assert Audit.list_for_workspace(workspace.id) == history
    end)
  end

  @tag :r10_regression
  test "rotation waits before locking a token owned by a user being erased", %{user: user} do
    Unboxed.run(fn ->
      {:ok, token} =
        Barkpark.Auth.create_token(Ecto.UUID.generate(), "personal", "production", ["read"], nil,
          owner_user_id: user.id
        )

      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(token) end) end)

      {erasure, rotation} =
        race(
          &(String.contains?(&1, ~s(FROM "users")) and String.ends_with?(&1, "FOR UPDATE")),
          fn -> Privacy.erase_subject(user) end,
          fn -> Barkpark.Auth.rotate_token(token.id, token) end
        )

      assert {:ok, %{api_tokens_revoked: 1}} = erasure
      assert rotation == {:error, :not_rotatable}
      assert Repo.reload!(token).revoked_at
    end)
  end

  test "erasure revokes the successor when an owned token rotates first", %{user: user} do
    Unboxed.run(fn ->
      {:ok, token} =
        Barkpark.Auth.create_token(Ecto.UUID.generate(), "personal", "production", ["read"], nil,
          owner_user_id: user.id
        )

      on_exit(fn ->
        Unboxed.run(fn ->
          {_, tokens} =
            Repo.delete_all(from(t in ApiToken, where: t.owner_user_id == ^user.id, select: t.id))

          Repo.delete_all(
            from j in Oban.Job, where: fragment("?->>'token_id'", j.args) in ^tokens
          )
        end)
      end)

      {rotation, erasure} =
        race(
          &(String.contains?(&1, ~s(FROM "api_tokens")) and String.ends_with?(&1, "FOR UPDATE")),
          fn -> Barkpark.Auth.rotate_token(token.id, token) end,
          fn -> Privacy.erase_subject(user) end
        )

      assert {:ok, {_raw, successor, old}} = rotation
      assert {:ok, %{api_tokens_revoked: 2}} = erasure
      assert Repo.reload!(old).revoked_at
      assert Repo.reload!(successor).revoked_at
    end)
  end

  @tag :r10_regression
  test "an older bundle skips the erased user after waiting for erasure to commit", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
      active = register_user("erased-#{workspace.slug}@erased.invalid")
      on_exit(fn -> Unboxed.run(fn -> Repo.delete!(active) end) end)
      {:ok, active_seat} = Auth.create_membership(workspace.id, active.id, "member", "user")
      bundle = partial_bundle(workspace, ["workspace_memberships"])
      Repo.delete!(active_seat)

      {erasure, restore} =
        race(
          &String.starts_with?(&1, ~s(DELETE FROM "workspace_memberships")),
          fn -> Privacy.erase_subject(user) end,
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          &check_waiting_query(&1, fn query -> users_table_lock?(query) end)
        )

      assert {:ok, %{memberships_deleted: 1}} = erasure
      assert {:ok, %{attempts: 1, tables: %{"workspace_memberships" => 1}}} = restore
      assert Accounts.get_user(user.id).email == "erased-#{user.id}@erased.invalid"
      refute Auth.membership(user, workspace.id)
      assert %{id: id} = Auth.membership(active, workspace.id)
      assert id == active_seat.id
    end)
  end

  @tag :r10_regression
  test "an audit append uses the tail committed by a concurrent history-only restore", %{
    workspace: workspace
  } do
    Unboxed.run(fn ->
      event = checkpoint(workspace)
      history = partial_bundle(workspace, ["audit_events"])

      {:ok, _} =
        Repo.transaction(fn ->
          Repo.query!("SET LOCAL session_replication_role = replica")
          Repo.delete!(event)
        end)

      {restore, append} =
        race(
          &(&1 == ~s(ALTER TABLE public."audit_events" DISABLE TRIGGER USER)),
          fn -> WorkspaceBundle.import_bundle(history, mode: :merge) end,
          fn -> checkpoint(workspace) end
        )

      assert {:ok, %{attempts: 1, tables: %{"audit_events" => 1}}} = restore
      assert append.prev_hash == event.hash
      assert :ok = Audit.verify_chain(workspace.id)
    end)
  end

  @tag :r10_regression
  test "history-only restores acquire the workspace table without a lock upgrade", %{
    workspace: workspace
  } do
    Unboxed.run(fn ->
      other = another_workspace(workspace)
      checkpoint(workspace)
      checkpoint(other)
      history = partial_bundle(workspace, ["audit_events"])
      other_history = partial_bundle(other, ["audit_events"])

      {first, second} =
        race(
          &String.starts_with?(&1, "SELECT slug FROM workspaces WHERE slug = ANY"),
          fn -> WorkspaceBundle.import_bundle(history, mode: :merge) end,
          fn -> WorkspaceBundle.import_bundle(other_history, mode: :merge) end,
          &check_waiting_query(&1, fn query ->
            query == "LOCK TABLE public.workspaces IN ACCESS EXCLUSIVE MODE"
          end)
        )

      for result <- [first, second] do
        assert {:ok, %{attempts: 1, tables: %{"audit_events" => 1}}} = result
      end
    end)
  end

  @tag :r12_regression
  test "a history-only restore rolls back if a live append commits before an older event", %{
    workspace: workspace
  } do
    Unboxed.run(fn ->
      previous = checkpoint(workspace)
      historical = checkpoint(workspace)
      history = partial_bundle(workspace, ["audit_events"])

      {:ok, _} =
        Repo.transaction(fn ->
          Repo.query!("SET LOCAL session_replication_role = replica")
          Repo.delete!(historical)
        end)

      supervisor = start_supervised!(Task.Supervisor)
      ref = make_ref()

      :ok =
        :telemetry.attach(
          ref,
          [:barkpark, :workspace_bundle, :import, :lock_refused],
          fn _, %{attempt: 1}, %{code: "ddl_lock_not_available"}, parent ->
            send(parent, {ref, :refused})

            receive do
              {^ref, :retry} -> :ok
            after
              5_000 -> flunk("the audit append did not commit")
            end
          end,
          self()
        )

      try do
        {:ok, {append, restore}} =
          Repo.transaction(fn ->
            append = checkpoint(workspace)

            restore =
              Task.Supervisor.async_nolink(supervisor, fn ->
                Unboxed.run(fn ->
                  assert_raise InvalidBundleError, ~r/inconsistent audit chain/, fn ->
                    WorkspaceBundle.import_bundle(history, mode: :merge)
                  end
                end)
              end)

            assert_receive {^ref, :refused}, 5_000
            {append, restore}
          end)

        send(restore.pid, {ref, :retry})
        assert %InvalidBundleError{code: "invalid_bundle"} = Task.await(restore, 15_000)
        assert append.prev_hash == previous.hash
        refute Repo.get(Audit.Event, historical.id)
        assert :ok = Audit.verify_chain(workspace.id)
      after
        :telemetry.detach(ref)
      end
    end)
  end

  @tag :r12_regression
  test "a confined history-only restore with an API-key grant locks users before workspaces", %{
    workspace: workspace,
    user: user
  } do
    Unboxed.run(fn ->
      {:ok, _} = Auth.create_membership(workspace.id, user.id, "owner", "user")

      {:ok, token} =
        Barkpark.Auth.create_token(
          "history-#{user.id}",
          "history",
          "production",
          ["admin"],
          workspace.id
        )

      checkpoint(workspace)
      seats = partial_bundle(workspace, ["workspace_memberships"])
      history = partial_bundle(workspace, ["audit_events"])

      {seat_restore, history_restore} =
        race(
          &users_table_lock?/1,
          fn -> WorkspaceBundle.import_bundle(seats, mode: :merge) end,
          fn ->
            WorkspaceBundle.import_bundle(history,
              mode: :merge,
              confine: true,
              grant_admin_to: {token.id, "api_token"}
            )
          end,
          &check_waiting_query(&1, fn query ->
            query == "LOCK TABLE public.users IN ROW SHARE MODE"
          end)
        )

      assert {:ok, %{attempts: 1}} = seat_restore
      assert {:ok, %{attempts: 1, tables: %{"audit_events" => 1}}} = history_restore
      assert :ok = Audit.verify_chain(workspace.id)
    end)
  end

  defp assert_seat_preflight(reject) do
    parent = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:barkpark, :repo, :query],
        fn _, _, %{query: query}, _ ->
          if self() == parent and
               (String.contains?(query, "pg_try_advisory_xact_lock") or
                  String.contains?(query, "DISABLE TRIGGER USER") or
                  String.contains?(query, " DROP CONSTRAINT ") or
                  String.starts_with?(query, ~s(INSERT INTO "workspace_memberships"))) do
            send(parent, {ref, query})
          end
        end,
        nil
      )

    try do
      reject.()
      refute_received {^ref, _}
    after
      :telemetry.detach(ref)
    end
  end

  defp update_seat_entry(manifest, update) do
    update_in(manifest["tables"], fn entries ->
      Enum.map(entries, fn
        %{"name" => "workspace_memberships"} = entry -> update.(entry)
        entry -> entry
      end)
    end)
  end

  defp invalid_seat_write_key(:unusable_arbiter, manifest, dumps) do
    Repo.query!("""
    ALTER TABLE public.workspace_memberships
      DROP CONSTRAINT workspace_memberships_pkey,
      ADD PRIMARY KEY (id) DEFERRABLE
    """)

    {manifest, dumps, ~r/workspace_memberships.*catalog.*no usable unique index/}
  end

  defp invalid_seat_write_key(:missing_write_key, manifest, dumps) do
    Repo.query!(
      "ALTER TABLE public.workspace_memberships ALTER COLUMN id SET DEFAULT gen_random_uuid()"
    )

    entry = Enum.find(manifest["tables"], &(&1["name"] == "workspace_memberships"))
    id_index = Enum.find_index(entry["columns"], &(&1 == "id"))

    manifest =
      update_seat_entry(manifest, &update_in(&1["columns"], fn cols -> cols -- ["id"] end))

    seats =
      dumps["workspace_memberships"]
      |> String.split("\t")
      |> List.delete_at(id_index)
      |> Enum.join("\t")

    {manifest, %{dumps | "workspace_memberships" => seats},
     ~r/workspace_memberships.*every catalog.*key/}
  end

  defp confinement_mode(mode) do
    previous = System.get_env("BARKPARK_IMPORT_CONFINEMENT")
    System.put_env("BARKPARK_IMPORT_CONFINEMENT", Atom.to_string(mode))

    on_exit(fn ->
      if previous,
        do: System.put_env("BARKPARK_IMPORT_CONFINEMENT", previous),
        else: System.delete_env("BARKPARK_IMPORT_CONFINEMENT")
    end)
  end

  defp waiting_for_audit_before_token_lock(pid) do
    with :ok <-
           check_waiting_query(pid, &String.starts_with?(&1, "SELECT pg_advisory_xact_lock(")) do
      %{rows: [[token_locked?]]} =
        Repo.query!(
          """
          SELECT EXISTS (
            SELECT 1 FROM pg_locks
            WHERE pid = $1 AND relation = 'public.api_tokens'::regclass
              AND mode IN ('RowShareLock', 'RowExclusiveLock') AND granted
          )
          """,
          [pid]
        )

      if token_locked?, do: :token_locked, else: :ok
    end
  end

  defp another_workspace(workspace) do
    slug = "#{workspace.slug}-other"
    {:ok, other} = Tenancy.create_workspace(%{slug: slug, name: slug})
    on_exit(fn -> Unboxed.run(fn -> Tenancy.delete_workspace(other) end) end)
    other
  end

  defp checkpoint(workspace) do
    {:ok, event} =
      Audit.emit(%{
        category: "membership",
        action: "fixture_checkpoint",
        workspace_id: workspace.id
      })

    event
  end

  defp partial_bundle(workspace, members) do
    {:ok, bundle} = WorkspaceBundle.export(workspace.id, credentials: true)
    {manifest, dumps} = Archive.unpack(bundle)
    tables = ["workspaces" | members]

    pack(
      Map.update!(manifest, "tables", &Enum.filter(&1, fn t -> t["name"] in tables end)),
      Map.take(dumps, tables)
    )
  end

  defp pack(manifest, dumps) do
    dir = Archive.spill_dir()

    files =
      Map.new(dumps, fn {table, body} ->
        path = Archive.spill_path(dir, table)
        File.write!(path, body)
        {table, path}
      end)

    path = Archive.pack(manifest, files, dir: dir)

    try do
      File.read!(path)
    after
      File.rm(path)
    end
  end

  defp race(pause?, first, second, on_wait \\ fn _pid -> :ok end, opts \\ []) do
    parent = self()
    trace = make_ref()
    first_pid = backend_pid()
    supervisor = start_supervised!({Task.Supervisor, []}, id: trace)

    contender =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Unboxed.run(fn ->
          send(parent, {trace, :backend, backend_pid()})

          receive do
            {^trace, :start} -> :ok
          after
            5_000 -> flunk("the first transaction never reached its pause point")
          end

          try do
            second.()
          after
            send(parent, {trace, :completed})
          end
        end)
      end)

    assert_receive {^trace, :backend, second_pid}, 5_000
    assert second_pid != first_pid

    :ok =
      :telemetry.attach(
        trace,
        [:barkpark, :repo, :query],
        fn _, _, metadata, _ ->
          case metadata.result do
            {:error, %Postgrex.Error{postgres: %{pg_code: "40P01"}}} ->
              send(parent, {trace, :deadlock, metadata.query})

            _ ->
              :ok
          end

          if self() == parent and pause?.(metadata.query) and !Process.get(trace) do
            Process.put(trace, true)
            send(contender.pid, {trace, :start})
            deadline = System.monotonic_time(:millisecond) + 5_000
            wait = await_blocked(trace, first_pid, second_pid, deadline)
            send(parent, {trace, :wait, wait, if(wait == :blocked, do: on_wait.(second_pid))})
          end
        end,
        nil
      )

    try do
      result = first.()
      assert_received {^trace, :wait, wait, check}

      unless wait == :completed and opts[:allow_completion] do
        assert {wait, check} == {:blocked, :ok}
      end

      other = Task.await(contender, 15_000)
      refute_received {^trace, :deadlock, _}
      {result, other}
    after
      :telemetry.detach(trace)
      Process.delete(trace)
    end
  end

  defp await_blocked(trace, first, second, deadline) do
    receive do
      {^trace, :completed} -> :completed
    after
      0 ->
        %{rows: [[blocked]]} =
          Repo.query!("SELECT $1::int = ANY(pg_blocking_pids($2::int))", [first, second])

        cond do
          blocked ->
            :blocked

          System.monotonic_time(:millisecond) >= deadline ->
            :timeout

          true ->
            Process.sleep(10)
            await_blocked(trace, first, second, deadline)
        end
    end
  end

  defp backend_pid, do: Repo.query!("SELECT pg_backend_pid()").rows |> hd() |> hd()

  defp users_table_lock?(query), do: query == "LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE"

  defp deletes_invitations?(query),
    do: String.starts_with?(query, ~s(DELETE FROM "workspace_invitations"))

  defp seat_with_invitation!(workspace, user) do
    invitation =
      Repo.insert!(%Invitation{workspace_id: workspace.id, user_id: user.id, role: "member"})

    {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
    invitation
  end

  defp remove_seat(:remove_member, workspace, user),
    do: Members.remove_member(workspace.id, %{type: :user, id: user.id})

  defp remove_seat(:delete_user_memberships, _workspace, user),
    do: Members.delete_user_memberships(user.id, Membership)

  defp close_invitation(:decline_invitation, _workspace, user, invitation),
    do: Members.decline_invitation(user.id, invitation.id)

  defp close_invitation(:cancel_invitation, workspace, _user, invitation),
    do: Members.cancel_invitation(workspace.id, invitation.id)

  defp fk_pass_wait?(pid) do
    check_waiting_query(pid, fn query ->
      drops_seat_fk?(query) or query == "LOCK TABLE public.workspaces IN ACCESS EXCLUSIVE MODE"
    end)
  end

  defp check_waiting_query(pid, matches?) do
    %{rows: [[query]]} = Repo.query!("SELECT query FROM pg_stat_activity WHERE pid = $1", [pid])

    if matches?.(query), do: :ok, else: {:unexpected_waiting_query, query}
  end

  defp drops_seat_fk?(query),
    do: String.starts_with?(query, ~s(ALTER TABLE public."workspace_memberships" DROP CONSTRAINT))
end
