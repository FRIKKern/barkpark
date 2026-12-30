defmodule Barkpark.ChatHosts.ChatWaitingMessageHoldTest do
  @moduledoc """
  The answer about a sender's access holds until the message is handed over
  (`Barkpark.ChatHosts.SenderAccess`, task-99aabf1cbf8c059d). On real connections:
  each row the answer rests on is changed from another transaction, right after the
  answer is given, and has to wait; and one whose change is not done yet gives no
  answer at all.
  """
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins

  import Barkpark.WaitingMessages
  import Ecto.Query
  import ExUnit.CaptureLog

  alias Barkpark.{Accounts, ChatHosts, LockWaiter, StudioChat, Tenancy, Unboxed}
  alias Barkpark.Access.Grant
  alias Barkpark.Accounts.WebauthnCredential
  alias Barkpark.Auth.ApiToken
  alias Barkpark.ChatHosts.SenderAccess
  alias Barkpark.Tenancy.{Membership, Organization, Role, RolePermission, Workspace}

  # The real answer, and then the test's own step.
  defmodule Gate do
    @behaviour SenderAccess
    def may_send?(sender, session) do
      answer = BarkparkWeb.ChatSenderAccess.may_send?(sender, session)
      if step = Application.get_env(:barkpark, :test_after_answer), do: step.()
      answer
    end
  end

  setup do
    real = Application.fetch_env!(:barkpark, :chat_sender_access)
    Application.put_env(:barkpark, :chat_sender_access, __MODULE__.Gate)

    on_exit(fn ->
      Application.put_env(:barkpark, :chat_sender_access, real)
      Application.delete_env(:barkpark, :test_after_answer)
    end)
  end

  @ways [
    seat: "the person's seat",
    account: "the person's account",
    conversation: "the conversation",
    workspace: "the workspace",
    own_role: "a role of the workspace's own",
    own_right: "what that role may do",
    shared_right: "what a role of every workspace may do",
    token: "the token",
    owner_seat: "the seat of the token's owner",
    default_seat: "the seat in the Default workspace",
    owner_default_seat: "the seat of the owner in the Default workspace",
    grant: "the owner's grant for the Default workspace",
    firm: "whether the firm asks for a second factor",
    passkey: "the person's second factor"
  ]

  for {way, name} <- @ways do
    @way way
    test "#{name} can't change between the answer and the hand-over" do
      on_real_rows(@way, fn ctx, b, take ->
        me = self()

        Application.put_env(:barkpark, :test_after_answer, fn ->
          {task, backend} = LockWaiter.start(take)
          LockWaiter.await_lock!(backend)
          send(me, {:taking, task})
        end)

        {given, statements} = statements(fn -> polled(ctx.host) end)
        assert given == [b]
        assert_received {:taking, task}
        Task.await(task)

        # Stamped in the very transaction that holds them, not after it.
        held = Enum.find_index(statements, &(&1 =~ "FOR SHARE NOWAIT"))
        rest = Enum.drop(statements, held)
        stamped = Enum.find_index(rest, &(&1 =~ ~s(UPDATE "chat_execution_leases")))
        assert stamped < Enum.find_index(rest, &(&1 =~ ~r/^commit/i))
      end)
    end

    test "#{name} is being changed: no answer, and the message waits" do
      on_real_rows(@way, fn ctx, b, take ->
        me = self()

        {task, _backend} =
          LockWaiter.start(fn ->
            Barkpark.Repo.transaction(fn ->
              take.()
              send(me, :taken)
              receive do: (:go_on -> :ok)
            end)
          end)

        assert_receive :taken, 5_000

        try do
          capture_log(fn -> send(me, {:given, polled(ctx.host)}) end)
        after
          send(task.pid, :go_on)
          Task.await(task)
        end

        assert_received {:given, []}
        assert notes(ctx.sid) == []
        # Done, and then it is an answer: no.
        assert polled(ctx.host) == []
        assert %{status: "completed", handed_out_at: nil} = lease(b)
        assert length(notes(ctx.sid)) == 1
      end)
    end
  end

  # A workspace import locks these tables whole while it runs, and `NOWAIT` is about
  # rows. (`EXCLUSIVE` lets the test's own open transaction go on reading.) The host's other commands must not wait with the message.
  test "a table that is locked whole gives no answer, and a Stop goes at once" do
    for table <- ~w(users workspaces) do
      on_real_rows(:seat, fn ctx, b, _take ->
        me = self()
        # Before the lock, as it reads the tables too.
        stop = lease!(ctx.host, ctx.sid, :interrupt, %{})

        {task, _backend} =
          LockWaiter.start(fn ->
            Barkpark.Repo.transaction(fn ->
              Barkpark.Repo.query!("SET LOCAL lock_timeout = '5s'")
              Barkpark.Repo.query!("LOCK TABLE #{table} IN EXCLUSIVE MODE")
              send(me, :locked)
              receive do: (:go_on -> :ok)
            end)
          end)

        assert_receive :locked, 6_000

        try do
          capture_log(fn -> send(me, {:poll, :timer.tc(fn -> polled(ctx.host) end)}) end)
        after
          send(task.pid, :go_on)
          Task.await(task)
        end

        assert_received {:poll, {microseconds, [^stop]}}
        assert microseconds < 3_000_000
        assert %{status: "leased", handed_out_at: nil} = lease(b)
        assert b in polled(ctx.host)
      end)
    end
  end

  # The answer is given inside the transaction, and the row says so there and then.
  test "a second poll at the same moment does not give it too" do
    on_real_rows(:seat, fn ctx, b, _take ->
      Application.put_env(:barkpark, :test_after_answer, fn -> Process.sleep(100) end)

      polls =
        for _ <- 1..4, do: Task.async(fn -> Unboxed.run(fn -> commands(ctx.host) end) end)

      firsts = polls |> Task.await_many(20_000) |> List.flatten()
      assert Enum.uniq(firsts) == [b]
      assert length(notes(ctx.sid)) == 0
    end)
  end

  defp commands(host), do: for(c <- ChatHosts.next_commands(host), do: c.lease_id)

  # ── who, and what the answer about them rests on ────────────────────────────

  # `{principal, door, how it is taken away}`.
  defp who!(:seat, ctx) do
    person = person!(ctx.ws, "admin")
    {person, "studio", fn -> drop!(where(Membership, principal_id: ^person.id)) end}
  end

  defp who!(:account, ctx) do
    person = person!(ctx.ws, "admin")
    {person, "studio", fn -> drop!(where(Accounts.User, id: ^person.id)) end}
  end

  defp who!(:conversation, ctx) do
    chat = where(StudioChat.Session, id: ^ctx.sid)
    other = Barkpark.Repo.one!(from w in Workspace, where: w.is_default, select: w.id)
    {person!(ctx.ws, "admin"), "studio", fn -> put!(chat, owner_workspace_id: other) end}
  end

  defp who!(:workspace, ctx),
    do: {person!(ctx.ws, "admin"), "studio", fn -> Tenancy.archive_workspace(ctx.ws) end}

  defp who!(:own_role, ctx) do
    role = role!(ctx.ws, ~w(admin read))
    named = where(Role, name: ^role)
    {person!(ctx.ws, role), "studio", fn -> put!(named, name: role <> "-2") end}
  end

  defp who!(:own_right, ctx) do
    role = role!(ctx.ws, ~w(admin read))
    {person!(ctx.ws, role), "studio", fn -> drop!(rights(role, ctx.ws.id)) end}
  end

  # Administers by the workspace's own role, and reads by the one they all share.
  defp who!(:shared_right, ctx) do
    role = role!(ctx.ws, ~w(admin))
    role!(nil, ~w(read), role)
    {person!(ctx.ws, role), "studio", fn -> drop!(rights(role, nil)) end}
  end

  defp who!(:token, ctx) do
    {token, _raw} = token!(ctx.ws, ~w(read write admin))
    now = DateTime.truncate(DateTime.utc_now(), :second)
    {token, "api", fn -> put!(where(ApiToken, id: ^token.id), revoked_at: now) end}
  end

  defp who!(:owner_seat, ctx) do
    owner = person!(ctx.ws, "admin")
    {token, _raw} = token!(ctx.ws, ~w(read write admin), owner_user_id: owner.id)
    {token, "studio", fn -> drop!(where(Membership, principal_id: ^owner.id)) end}
  end

  # The page that names no workspace goes by the Default one.
  defp who!(:default_seat, ctx) do
    person = person!(ctx.ws, "admin")
    {person, "studio_flat", fn -> drop!(where(Membership, principal_id: ^person.id)) end}
  end

  # A token without a workspace is let in by its owner's place in the Default one.
  defp who!(:owner_default_seat, ctx) do
    owner = person!(ctx.ws, "owner")
    default = Barkpark.Repo.one!(from w in Workspace, where: w.is_default)
    {:ok, _} = Tenancy.Auth.create_membership(default.id, owner.id, "member", "user")
    opts = [owner_user_id: owner.id, self_minted: true]
    {token, _raw} = token!(nil, ~w(read write admin), opts)
    there = where(Membership, principal_id: ^owner.id, workspace_id: ^default.id)
    {token, "api", fn -> drop!(there) end}
  end

  defp who!(:grant, ctx) do
    owner = person!(ctx.ws, "owner")
    default = Barkpark.Repo.one!(from w in Workspace, where: w.is_default, select: w.id)

    grant = %{
      workspace_id: default,
      grantor_id: owner.id,
      grantee_user_id: owner.id,
      grantee_email: owner.email,
      capabilities: ["read"],
      link_token_hash: "waits-#{unique()}",
      claimed_at: DateTime.utc_now()
    }

    Barkpark.Repo.insert!(Grant.changeset(%Grant{}, grant))
    opts = [owner_user_id: owner.id, self_minted: true]
    {token, _raw} = token!(nil, ~w(read write admin), opts)
    mine = where(Grant, grantee_user_id: ^owner.id)
    {token, "api", fn -> put!(mine, revoked_at: DateTime.utc_now()) end}
  end

  defp who!(:firm, ctx) do
    firm = firm!(ctx.ws, false)
    asks = fn -> put!(where(Organization, id: ^firm.id), require_mfa: true) end
    {person!(ctx.ws, "admin"), "studio", asks}
  end

  defp who!(:passkey, ctx) do
    firm!(ctx.ws, true)
    person = person!(ctx.ws, "admin")

    Barkpark.Repo.insert!(%WebauthnCredential{
      user_id: person.id,
      credential_id: :crypto.strong_rand_bytes(16),
      cose_key: :erlang.term_to_binary(%{})
    })

    {person, "studio", fn -> drop!(where(WebauthnCredential, user_id: ^person.id)) end}
  end

  defp firm!(ws, asks?) do
    firm = %Organization{slug: "waits-firm-#{unique()}", name: "Firm", require_mfa: asks?}
    firm = Barkpark.Repo.insert!(firm)
    put!(where(Workspace, id: ^ws.id), organization_id: firm.id)
    firm
  end

  defp rights(role, ws_id) do
    from p in RolePermission,
      join: r in Role,
      on: r.id == p.role_id,
      where: r.name == ^role,
      where:
        ^if(ws_id,
          do: dynamic([p, r], r.workspace_id == ^ws_id),
          else: dynamic([p, r], is_nil(r.workspace_id))
        )
  end

  defp drop!(query), do: {_, _} = Barkpark.Repo.delete_all(query)
  defp put!(query, set), do: {1, _} = Barkpark.Repo.update_all(query, set: set)

  # ── real rows, and none left ────────────────────────────────────────────────

  defp on_real_rows(way, fun) do
    Unboxed.run(fn ->
      default = Barkpark.Repo.one!(from w in Workspace, where: w.is_default)
      ctx = conversation(if way == :default_seat, do: default)
      before = people()

      try do
        {who, door, take} = who!(way, ctx)
        fun.(ctx, waits!(ctx, who, door), take)
      after
        put!(where(StudioChat.Session, id: ^ctx.sid), owner_workspace_id: ctx.ws.id)
        clear(way, ctx)
        for id <- people() -- before, do: remove_person(id)
      end
    end)
  end

  defp clear(:default_seat, ctx) do
    {:ok, _} = StudioChat.delete_session(ctx.sid, :global)
    drop!(where(ChatHosts.RegisteredHost, id: ^ctx.host.id))
  end

  defp clear(way, ctx) when way in [:firm, :passkey] do
    {:ok, _} = Tenancy.delete_workspace(ctx.ws)
    drop!(where(Organization, [o], like(o.slug, "waits-firm-%")))
  end

  defp clear(_way, ctx), do: {:ok, _} = Tenancy.delete_workspace(ctx.ws)

  defp people, do: Barkpark.Repo.all(from u in Accounts.User, select: u.id)

  defp remove_person(id) do
    tokens = Barkpark.Repo.all(from t in ApiToken, where: t.owner_user_id == ^id, select: t.id)
    drop!(where(Membership, [m], m.principal_id in ^[id | tokens]))
    drop!(where(Grant, grantee_user_id: ^id))
    drop!(where(ApiToken, [t], t.id in ^tokens))
    drop!(where(Accounts.User, id: ^id))
    drop!(where(Role, [r], is_nil(r.workspace_id) and like(r.name, "own-%")))
  end

  # The statements this process sent meanwhile, in order.
  defp statements(fun) do
    me = self()
    ref = make_ref()
    keep = fn _, _, meta, _ -> if self() == me, do: send(me, {ref, meta.query}) end
    :telemetry.attach(inspect(ref), [:barkpark, :repo, :query], keep, nil)

    try do
      {fun.(), drain(ref)}
    after
      :telemetry.detach(inspect(ref))
    end
  end

  defp drain(ref) do
    receive do
      {^ref, statement} -> [statement | drain(ref)]
    after
      0 -> []
    end
  end
end
