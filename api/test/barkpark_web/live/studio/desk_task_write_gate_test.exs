defmodule BarkparkWeb.Studio.DeskTaskWriteGateTest do
  @moduledoc """
  `Desk.TaskWriteGate` runs, at the press, every check `DeskLive`'s
  `handle_event` hooks run, because the Tasks sidebar is a LiveComponent and
  its events never pass those hooks (#33637 review).

    * The tripwire: a mounted desk's hooks are listed, and each must be one
      the gate runs or one placed as not bearing on a write. A new hook fails
      here until it is placed.
    * A read-only Classic Studio mount pins the shared write-hook order and
      supplies the restricted assigns for the Tasks gate.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccessFixtures
  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.WriteScope
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.LiveScope
  alias BarkparkWeb.Studio.Desk.TaskWriteGate
  alias BarkparkWeb.Studio.StudioLive.LeaveScope

  @dataset "production"

  # Every hook `TaskWriteGate.check/2` runs, by its hook id.
  @run_by_gate ~w(live_scope_readonly live_scope_write_scope read_memo_reset_event
                  studio_leave_scope studio_caps_gate studio_quota_gate)a

  # Hooks that do not bear on a task write, and why.
  @placed_aside %{
    studio_chrome_nav: "handles the chrome's navigation events only",
    schema_watch_event: "re-reads the schema version; writes nothing",
    paper_canvas_resume_halt: "halts paper-* events only"
  }

  setup do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, ws: Tenancy.get_default_workspace() || ws, proj: proj}
  end

  test "every handle_event hook on a mounted desk is run by the gate or placed aside",
       %{conn: conn, ws: ws, proj: proj} do
    raw = "desk-gate-" <> Ecto.UUID.generate()
    {:ok, _} = Barkpark.Auth.create_token(raw, "desk-gate", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, view, _html} = live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk")

    ids = Enum.map(:sys.get_state(view.pid).socket.private.lifecycle.handle_event, & &1.id)
    assert :studio_caps_gate in ids and :studio_quota_gate in ids

    unplaced = ids -- (@run_by_gate ++ Map.keys(@placed_aside))

    assert unplaced == [],
           "DeskLive carries handle_event hooks TaskWriteGate has not placed: " <>
             "#{inspect(unplaced)}. Run it in TaskWriteGate.check/2, or add it to " <>
             "@placed_aside with why it does not bear on a task write."
  end

  test "a read-only share requires a Desk seat and checks LiveScope before resetting the memo",
       %{conn: conn} do
    ws = TenancyFixtures.create_workspace!()
    proj = TenancyFixtures.create_project!(ws)
    Barkpark.SharingFixtures.snapshot_shares!()
    Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{proj.slug}/#{@dataset}:docs:read")

    # An admin action alone leaves the account dependent on the share for reads.
    role = Repo.insert!(Role.changeset(%Role{}, %{name: "admin-only", workspace_id: ws.id}))

    Repo.insert!(
      RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "admin"})
    )

    {:ok, user} =
      Accounts.register_user(%{email: "desk-share@example.com", password: "a long password 123"})

    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, role.name, "user")
    {:ok, session} = Accounts.create_user_session_token(user)
    conn = Plug.Test.init_test_session(conn, %{"user_session" => session})

    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    assert {:error, {:redirect, %{to: "/login?return_to=" <> _}}} =
             live(conn, studio <> "/_desk")

    {:ok, view, _html} = live(conn, studio)
    socket = :sys.get_state(view.pid).socket

    assert Enum.map(socket.private.lifecycle.handle_event, & &1.id) == [
             :live_scope_readonly,
             :studio_chrome_nav,
             :read_memo_reset_event,
             :schema_watch_event,
             :studio_leave_scope,
             :paper_canvas_resume_halt,
             :studio_caps_gate,
             :studio_quota_gate
           ]

    WriteScope.with_process_memo(fn ->
      assert WriteScope.request_memo([], :desk_gate_probe, fn -> :kept end) == :kept

      assert TaskWriteGate.check(TaskWriteGate.authz(socket.assigns), :create) ==
               {:error, "This workspace is shared read-only"}

      assert WriteScope.request_memo([], :desk_gate_probe, fn -> :reset end) == :kept
    end)
  end

  defp authz(ws, proj, extra) do
    Map.merge(
      %{current_workspace: ws, current_project: proj, dataset: @dataset},
      extra
    )
  end

  test "a read-only socket is refused in the hook's words", %{ws: ws, proj: proj} do
    a =
      authz(ws, proj, %{
        readonly_gate?: true,
        readonly_gate_message: "Your access grant is read-only"
      })

    assert TaskWriteGate.check(a, :create) == {:error, "Your access grant is read-only"}
    assert TaskWriteGate.check(a, {:change, "t-1"}) == {:error, "Your access grant is read-only"}
  end

  test "a write grant admits its own task and refuses one outside it", %{ws: ws, proj: proj} do
    email = "desk-gate-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "a long password 123"})

    grant =
      bind_grant!(ws, user, %{
        project_id: proj.id,
        dataset: @dataset,
        type: "task",
        doc_id: "t-mine",
        capabilities: ["read", "write"]
      })

    ctx = %CallerContext{grants: [grant]}
    a = authz(ws, proj, %{write_gate?: true, write_gate_ctx: ctx, caller_context: ctx})

    assert LiveScope.write_check(a, %{
             workspace_id: ws.id,
             project_id: proj.id,
             dataset: @dataset,
             type: "task",
             doc_id: "t-mine"
           }) == :ok

    outside = "That action is outside your access grant's scope"
    assert TaskWriteGate.check(a, {:change, "t-theirs"}) == {:error, outside}
    # A doc-scoped grant cannot create: the target is the type.
    assert TaskWriteGate.check(a, :create) == {:error, outside}
  end

  test "an open leave question refuses the write in the notice's words", %{ws: ws, proj: proj} do
    a = authz(ws, proj, %{leave_held?: true})
    assert TaskWriteGate.check(a, {:change, "t-1"}) == {:error, LeaveScope.notice()}
  end

  test "no authz is refused", _c do
    assert {:error, _} = TaskWriteGate.check(nil, :create)
  end
end
