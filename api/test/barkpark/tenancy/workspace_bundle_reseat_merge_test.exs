defmodule Barkpark.Tenancy.WorkspaceBundleReseatMergeTest do
  @moduledoc """
  task-dafcfc075c05f444: a merge import completes when the person already has
  a seat in the target, in every mode.

  Each case: U holds a seat, the workspace is exported, U is removed and
  seated again (a new seat row, so a new `id`), and the bundle is merged back
  over the target. The bundle's seat row and the live one name the same
  person under different ids. Before the fix `observe` and `operator` failed
  on `workspace_memberships_principal_unique_idx`; `enforce` withholds seats,
  so it always completed.

  Afterwards the person has exactly one seat row, and what it holds follows
  the mode's seat rules: `enforce` leaves the live seat as it is; `observe`
  and `operator` merge the bundle's seat onto it, as for any seat already in
  the target.
  """
  use Barkpark.DataCase, async: false

  @moduletag :capture_log

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Auth}
  alias Barkpark.Tenancy.{Members, Membership}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle

  @modes [:enforce, :observe, :operator]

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
    raw = "reseat-#{role}-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "reseat", "production", ~w(read write admin))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, role, "api_token")
    token
  end

  defp user! do
    {:ok, user} =
      Accounts.register_user(%{
        email: "reseat-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    Accounts.confirm_provisioned_user(user)
  end

  # U seated as `exported_role` and exported; then removed and seated again
  # as `live_role`.
  defp fixture(exported_role, live_role) do
    ws = create_workspace!("reseat-#{System.unique_integer([:positive])}")
    _ = create_project!(ws)
    f = %{ws: ws, importer: token!(ws, "admin"), u: user!()}
    {:ok, old} = TenancyAuth.create_membership(ws.id, f.u.id, exported_role, "user")
    {:ok, bundle} = WorkspaceBundle.export(ws.id)

    assert {:ok, _} = Members.remove_member(ws.id, %{type: :user, id: f.u.id})

    assert {:ok, _} =
             Members.add_user_member(ws.id, f.u.email, live_role,
               actor: f.importer,
               consented: true
             )

    [live] = seats(f)
    refute live.id == old.id
    Map.merge(f, %{bundle: bundle, live: live})
  end

  defp seats(f) do
    Repo.all(
      from m in Membership,
        where:
          m.workspace_id == ^f.ws.id and m.principal_type == "user" and
            m.principal_id == ^f.u.id
    )
  end

  defp opts(:operator, _f), do: [mode: :merge]

  defp opts(mode, f) do
    System.put_env("BARKPARK_IMPORT_CONFINEMENT", Atom.to_string(mode))
    [mode: :merge, confine: true, grant_admin_to: {f.importer.id, "api_token"}]
  end

  # What the live seat holds after a merge of a bundle seat holding `bundle_role`.
  defp expected_role(:enforce, _bundle_role, live_role), do: live_role
  defp expected_role(_mode, bundle_role, _live_role), do: bundle_role

  for mode <- @modes,
      {exported, live} <- [{"member", "member"}, {"member", "contributor"}] do
    @mode mode
    @exported exported
    @live live

    test "#{mode}: merge over a re-seated person (bundle #{exported}, live #{live}) keeps one seat" do
      f = fixture(@exported, @live)

      assert {:ok, _stats} = WorkspaceBundle.import_bundle(f.bundle, opts(@mode, f))

      assert [seat] = seats(f)
      assert seat.id == f.live.id
      assert seat.role == expected_role(@mode, @exported, @live)
    end
  end
end
