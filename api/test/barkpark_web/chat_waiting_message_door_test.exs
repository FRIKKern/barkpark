defmodule BarkparkWeb.ChatWaitingMessageDoorTest do
  @moduledoc """
  A message that waited is given exactly when the door it came through would let its
  sender in now (`BarkparkWeb.ChatSenderAccess`, task-99aabf1cbf8c059d). Each case
  asks the real door, a request or a page opened now, and then the host's poll, and
  they must agree.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :requires_plugins

  import Barkpark.SharingFixtures, only: [plant_shares!: 1, snapshot_shares!: 0]
  import Barkpark.TenancyFixtures, only: [ensure_default_scope!: 0]
  import Barkpark.WaitingMessages
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, Auth, Repo, Sharing, Tenancy}
  alias Barkpark.Access.Grant
  alias Barkpark.Accounts.User
  alias Barkpark.ChatHosts.ExecutionLease
  alias Barkpark.Tenancy.{Members, Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: Seats

  setup do
    Barkpark.ChatSessionResidue.purge!()
    prev = Application.get_env(:barkpark, :claude_chat)
    demo = Application.get_env(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    Application.put_env(:barkpark, :public_demo_studio, false)

    on_exit(fn ->
      if pid = Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
        for {_, child, _, _} <- DynamicSupervisor.which_children(pid),
            is_pid(child),
            do: DynamicSupervisor.terminate_child(pid, child)
      end

      if prev,
        do: Application.put_env(:barkpark, :claude_chat, prev),
        else: Application.delete_env(:barkpark, :claude_chat)

      Application.put_env(:barkpark, :public_demo_studio, demo)
    end)

    {default, _project} = ensure_default_scope!()
    %{default: default}
  end

  # Who sends; what then changes; whether the door still lets them in.
  @api [
    {"the workspace's token", :token,
     [
       {"nothing", :nothing, true},
       {"the workspace is archived", :archive, false},
       {"the token is revoked", :revoke, false},
       {"its seat is made ordinary", :demote, false}
     ]},
    {"a token with an owner's rights", :owned,
     [
       {"nothing", :nothing, true},
       {"the workspace is archived", :archive, false},
       {"the owner is taken out", :owner_out, false}
     ]},
    {"the server's own operator, with a seat here", :operator,
     [
       {"nothing", :nothing, true},
       {"the seat here is made ordinary", :demote, false}
     ]},
    {"a token with an owner and no workspace", :homeless,
     [
       {"nothing", :nothing, true},
       {"the owner's grant for the Default workspace ends", :grant_ends, false}
     ]}
  ]
  @studio [
    {"an admin", :person,
     [
       {"nothing", :nothing, true},
       {"the workspace is archived", :archive, false},
       {"made an ordinary member", :demote, false},
       {"taken out", :out, false},
       {"taken out, and the page is shared", :shared, false}
     ]},
    {"a role of the workspace's own", :own_role,
     [
       {"nothing", :nothing, true},
       {"it may not administer", {:loses, "admin"}, false},
       {"it may not read", {:loses, "read"}, false}
     ]},
    {"a token with an owner", :held,
     [
       {"nothing", :nothing, true},
       {"the owner is taken out", :owner_out, false},
       {"the workspace is archived", :archive, false}
     ]},
    {"an owner's own token, with a seat", :own,
     [
       {"nothing", :nothing, true},
       {"its seat is made ordinary", :demote, false}
     ]}
  ]
  @flat [
    {"an admin of the Default workspace, in its chat", :person,
     [
       {"nothing", :nothing, true},
       {"made an ordinary member", :demote, false},
       {"taken out", :out, false}
     ]},
    {"a token of the chat's workspace", :token,
     [
       {"nothing", :nothing, true},
       {"its seat is made ordinary", :demote, false},
       {"it may read and write, and not administer", :less, false},
       {"it belongs to another workspace now", :moves, false}
     ]},
    {"the unbound token, with a seat here", :unbound,
     [
       {"nothing", :nothing, true},
       {"the seat here is made ordinary", :demote, false}
     ]}
  ]

  for {door, groups} <- [{"api", @api}, {"studio", @studio}, {"studio_flat", @flat}],
      {sender, who, changes} <- groups,
      {name, change, open?} <- changes do
    @door door
    @who who
    @change change
    @open open?
    test "#{door}, #{sender}: #{name}", %{default: default} do
      # A person on the page that names no workspace has the Default one's chats.
      ctx = conversation(if @door == "studio_flat" and @who == :person, do: default)
      person!(ctx.ws, "owner")
      {who, way_in} = who!(@door, @who, ctx, default)
      b = waits!(ctx, who, @door)

      # The sender is let in to begin with, or the case proves nothing.
      assert let_in?(@door, way_in, ctx)
      changes!(@change, who, ctx)

      assert let_in?(@door, way_in, ctx) == @open, "the door itself"
      assert b in polled(ctx.host) == @open, "the message that waited"
      assert length(notes(ctx.sid)) == if(@open, do: 0, else: 1)
    end
  end

  test "each page notes on the message that it was the door", %{default: default} do
    for door <- ["studio", "studio_flat"] do
      ctx = conversation(default)
      {person, way_in} = who!(door, :person, ctx, default)
      {:ok, page, _html} = scoped_conn() |> init_test_session(way_in) |> live(address(door, ctx))
      render_submit(element(page, "form[phx-submit=send]"), %{"message" => "The words"})
      render(page)
      assert [sent] = Repo.all(where(ExecutionLease, session_id: ^ctx.sid))
      sender = %{"kind" => "user", "id" => person.id, "door" => door}
      assert sent.turn_command["sender"] == sender
    end
  end

  # ── the real doors ──────────────────────────────────────────────────────────

  # Another chat on the same host, so the one that waits is left alone.
  defp let_in?("api", raw, ctx) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/chat/sessions/#{chat!(ctx.host)}/messages", Jason.encode!(%{content: "Me?"}))
    |> then(&(&1.status == 202))
  end

  defp let_in?(page, way_in, ctx), do: opens?(way_in, address(page, ctx), ctx.sid)

  defp address("studio", ctx), do: "/w/#{ctx.ws.slug}/p/default/studio/chat/#{ctx.sid}"
  defp address("studio_flat", ctx), do: "/studio/chat/#{ctx.sid}"

  # The page opens, and on the chat itself.
  defp opens?(way_in, path, sid) do
    case scoped_conn() |> init_test_session(way_in) |> live(path) do
      {:ok, page, _html} -> :sys.get_state(page.pid).socket.assigns.store_session_id == sid
      {:error, _redirect} -> false
    end
  end

  # ── who ─────────────────────────────────────────────────────────────────────

  # `{principal, the way in}`: a raw token for the chat API, a session for a page.
  defp who!("api", kind, ctx, default), do: token_for!(kind, ctx, default)

  defp who!(_page, kind, ctx, _default) when kind in [:person, :own_role] do
    role = if kind == :person, do: "admin", else: role!(ctx.ws, ~w(admin read))
    person = person!(ctx.ws, role)
    {:ok, session} = Accounts.create_user_session_token(person)
    {person, %{"user_session" => session}}
  end

  defp who!(_page, kind, ctx, default) do
    {token, raw} = token_for!(kind, ctx, default)
    {token, %{"api_token" => raw}}
  end

  defp token_for!(:token, ctx, _default), do: token!(ctx.ws, ~w(read write admin))
  defp token_for!(:operator, ctx, default), do: seated(token!(default, ~w(read write admin)), ctx)
  defp token_for!(:unbound, ctx, _default), do: seated(token!(nil, ~w(read write admin)), ctx)

  defp token_for!(:held, ctx, _default),
    do: token!(ctx.ws, ~w(read write admin), owner_user_id: person!(ctx.ws, "admin").id)

  defp token_for!(:own, ctx, _default) do
    owner = person!(ctx.ws, "owner")
    token!(ctx.ws, ~w(read write admin), owner_user_id: owner.id, self_minted: true)
  end

  defp token_for!(:owned, ctx, _default) do
    owner = person!(ctx.ws, "owner")
    token!(ctx.ws, ~w(chat), owner_user_id: owner.id, self_minted: true)
  end

  defp token_for!(:homeless, ctx, default) do
    owner = person!(ctx.ws, "owner")

    grant = %{
      workspace_id: default.id,
      grantor_id: owner.id,
      grantee_user_id: owner.id,
      grantee_email: owner.email,
      capabilities: ["read"],
      link_token_hash: "waits-#{unique()}",
      claimed_at: DateTime.utc_now()
    }

    Repo.insert!(Grant.changeset(%Grant{}, grant))
    token!(nil, ~w(read write admin), owner_user_id: owner.id, self_minted: true)
  end

  defp seated({token, raw}, ctx) do
    {:ok, _} = Seats.create_membership(ctx.ws.id, token.id, "admin")
    {token, raw}
  end

  # ── what changes ────────────────────────────────────────────────────────────

  defp changes!(:nothing, _who, _ctx), do: :ok
  defp changes!(:archive, _who, ctx), do: {:ok, _} = Tenancy.archive_workspace(ctx.ws)
  defp changes!(:revoke, token, _ctx), do: {:ok, _} = Auth.revoke_token(token.id)

  defp changes!(:less, token, _ctx),
    do: Repo.update!(Ecto.Changeset.change(token, permissions: ~w(read write)))

  defp changes!(:moves, token, _ctx) do
    other = workspace!()
    {:ok, _} = Seats.create_membership(other.id, token.id, "admin")
    Repo.update!(Ecto.Changeset.change(token, workspace_id: other.id))
  end

  defp changes!(:demote, who, ctx),
    do: {:ok, _} = Members.update_role(ctx.ws.id, member(who), "member")

  defp changes!(:out, person, ctx),
    do: {:ok, _} = Members.remove_member(ctx.ws.id, member(person))

  defp changes!(:shared, person, ctx) do
    snapshot_shares!()
    plant_shares!("#{ctx.ws.slug}/default/production:docs:read")
    assert Sharing.shared?(ctx.ws.slug, "default", "production", :docs)
    changes!(:out, person, ctx)
  end

  defp changes!(:owner_out, token, ctx) do
    owner = %{type: :user, id: token.owner_user_id}
    {:ok, _} = Members.remove_member(ctx.ws.id, owner)
  end

  defp changes!({:loses, action}, person, ctx) do
    role = Repo.get_by!(Role, name: Seats.membership_role(person, ctx.ws.id))
    {1, _} = Repo.delete_all(where(RolePermission, role_id: ^role.id, action: ^action))
  end

  defp changes!(:grant_ends, token, _ctx) do
    mine = where(Grant, grantee_user_id: ^token.owner_user_id)
    {1, _} = Repo.update_all(mine, set: [revoked_at: DateTime.utc_now()])
  end

  defp member(%User{id: id}), do: %{type: :user, id: id}
  defp member(%{id: id}), do: %{type: :api_token, id: id}
end
