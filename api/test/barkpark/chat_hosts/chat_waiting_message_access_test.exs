defmodule Barkpark.ChatHosts.ChatWaitingMessageAccessTest do
  @moduledoc """
  A message that waited is given on its sender's access as it is when its turn
  comes (`ChatHosts.SenderAccess`, task-99aabf1cbf8c059d). When that has ended, the
  message is not delivered, the chat says so and its text stays. When it cannot be
  read, the message waits on, in its place.
  """
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins

  import Barkpark.AccountsFixtures, only: [register_user: 1]
  import Ecto.Query
  import ExUnit.CaptureLog

  alias Barkpark.{Auth, ChatHosts, LockWaiter, StudioChat, Tenancy, Unboxed}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.ChatHosts.{ExecutionLease, SenderAccess, Transport}
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Runtime.Command
  alias Barkpark.Tenancy.{Members, Membership, Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: Seats

  @done %{"kind" => "turn_completed", "terminal_state" => "completed"}
  @refused %{
    "kind" => "terminal",
    "terminal_state" => "error",
    "error" => %{"message" => ~s(session "x" already has an active turn)}
  }

  # The answer of the test's own choosing: `:unreadable`, or a function.
  defmodule Gate do
    @behaviour SenderAccess
    def may_send?(sender, session) do
      case Application.get_env(:barkpark, :test_sender_access) do
        :unreadable -> raise DBConnection.ConnectionError, "no answer"
        fun -> fun.(fn -> BarkparkWeb.ChatSenderAccess.may_send?(sender, session) end)
      end
    end
  end

  setup do
    real = Application.fetch_env!(:barkpark, :chat_sender_access)

    on_exit(fn ->
      Application.put_env(:barkpark, :chat_sender_access, real)
      Application.delete_env(:barkpark, :test_sender_access)
    end)
  end

  defp gate!(answer) do
    Application.put_env(:barkpark, :test_sender_access, answer)
    Application.put_env(:barkpark, :chat_sender_access, __MODULE__.Gate)
  end

  describe "access that ended while the message waited" do
    setup :conversation

    # Who sends, through which door, and how their access ends.
    for {name, who, door} <- [
          {"the person is taken out of the workspace", :person, "studio"},
          {"the person is made an ordinary member", :person, "studio"},
          {"the person's own role loses its rights", :role, "studio"},
          {"the person's account is removed", :person, "studio"},
          {"the person is moved to another workspace", :person, "studio"},
          {"the conversation is moved to another workspace", :person, "studio"},
          {"the token is revoked", :token, "api"},
          {"the token has expired", :token, "api"},
          {"the token is bound to another workspace", :token, "api"},
          {"the token's owner is taken out of the workspace", :owned, "api"},
          {"a Studio token is revoked", :token, "studio"}
        ] do
      @name name
      @who who
      @door door
      test "#{name}: not delivered, and the chat says so", ctx do
        %{host: host, sid: sid, keeper: keeper} = ctx
        Phoenix.PubSub.subscribe(Barkpark.PubSub, Recorder.topic(sid))
        a = running!(host, sid, keeper)
        sender = who!(@who, ctx)
        b = send!(host, sid, "Please read the second one", {sender, @door})
        c = send!(host, sid, "c", keeper)
        assert polled(host) == [a]

        ends!(@name, sender, ctx)
        accept(host, a, 2, @done)
        assert polled(host) == []

        assert %{status: "completed", handed_out_at: nil, turn_command: nil} = lease(b)
        assert notes(sid) == [note("Please read the second one")]
        assert_received {:chat_note, "A message was not delivered" <> _}
        assert_received {:chat_undelivered, "Please read the second one"}
        assert "Please read the second one" in said(sid), "the text stands in the chat"

        # Told once, and the next goes on: unless the whole conversation is gone.
        moved? = @name =~ "conversation"
        assert polled(host) == if(moved?, do: [], else: [c])
        assert length(notes(sid)) == if(moved?, do: 2, else: 1)
        refute StudioChat.get_session(sid).status == "working"
      end
    end

    test "while access stands, each of them is given", ctx do
      %{host: host, sid: sid, keeper: keeper} = ctx

      for {who, door} <-
            [person: "studio", role: "studio", token: "studio"] ++
              [token: "api", owned: "api"] do
        a = running!(host, sid, keeper)
        b = send!(host, sid, "b", {who!(who, ctx), door})
        assert polled(host) == [a]
        accept(host, a, 2, @done)
        assert {who, door, polled(host)} == {who, door, [b]}
        accept(host, b, 1, @done)
      end

      assert notes(sid) == []
    end

    test "only the one who lost it: the others' are given, in the order they were sent", ctx do
      %{host: host, sid: sid, keeper: keeper} = ctx
      a = running!(host, sid, keeper)
      lost = who!(:person, ctx)
      other = who!(:person, ctx)
      b = send!(host, sid, "b", {other, "studio"})
      c = send!(host, sid, "c", {lost, "studio"})
      d = send!(host, sid, "d", keeper)
      e = send!(host, sid, "e", {lost, "studio"})
      f = send!(host, sid, "f", {other, "studio"})
      assert polled(host) == [a]
      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: lost.id})
      accept(host, a, 2, @done)

      given =
        for _poll <- 1..8, lease <- polled(host) do
          accept(host, lease, 1, %{"kind" => "turn_started"})
          accept(host, lease, 2, @done)
          lease
        end

      assert given == [b, d, f]
      assert Enum.all?([c, e], &(lease(&1).handed_out_at == nil))
      assert notes(sid) == [note("c"), note("e")]
    end

    test "after a refusal and after a restart too, with one line in the chat", ctx do
      %{host: host, sid: sid} = ctx

      for how <- [:refused, :restarted] do
        sid = if how == :refused, do: sid, else: conversation!(host)
        sender = who!(:person, ctx)
        id = send!(host, sid, "b", {sender, "studio"})

        id =
          if how == :refused do
            assert polled(host) == [id]
            accept(host, id, 1, @refused)
            [again] = open(sid)
            turn = Map.delete(lease(again).turn_command, "not_before")
            set!(again, turn_command: turn)
            again
          else
            set!(id, inserted_at: ago(60))
            GenServer.stop(Transport.Server)
            id
          end

        {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})
        assert polled(host) == []
        assert lease(id).status == "completed"
        assert notes(sid) == [note("b")]
      end
    end

    test "a long message is named by how it begins", %{host: host, sid: sid} = ctx do
      sender = who!(:person, ctx)
      long = String.duplicate("å", 200)
      b = send!(host, sid, long, {sender, "studio"})
      set!(b, inserted_at: ago(60))
      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})
      assert polled(host) == []
      assert notes(sid) == [note(String.duplicate("å", 80) <> "…")]
    end

    test "one with only a picture says so, and quotes nothing", %{host: host, sid: sid} = ctx do
      sender = who!(:person, ctx)
      b = send!(host, sid, "", {sender, "studio"})
      set!(b, inserted_at: ago(60))
      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})
      assert polled(host) == []

      assert notes(sid) == [
               "A message without words was not delivered, because its sender no longer has access to this chat. What was attached is still here."
             ]
    end

    test "a lease that names no sender is not delivered when it waited", ctx do
      %{host: host, sid: sid} = ctx
      b = send!(host, sid, "b", nil)
      set!(b, inserted_at: ago(60))
      assert polled(host) == []
      assert notes(sid) == [note("b")]
    end
  end

  describe "access that cannot be read" do
    setup :conversation

    test "the message waits on in its place, and is given when it can be read", ctx do
      %{host: host, sid: sid, keeper: keeper} = ctx
      a = running!(host, sid, keeper)
      b = send!(host, sid, "b", keeper)
      c = send!(host, sid, "c", keeper)
      assert polled(host) == [a]
      accept(host, a, 2, @done)
      stop = lease!(host, sid, :interrupt, %{}, nil)
      other = send!(host, conversation!(host), "other", keeper)

      gate!(:unreadable)

      log =
        capture_log(fn ->
          assert Enum.sort(polled(host)) == Enum.sort([stop, other]), "the others go"
          assert Enum.sort(polled(host)) == Enum.sort([stop, other]), "tried again"
        end)

      assert log =~ "waits on"
      assert %{status: "leased", handed_out_at: nil} = lease(b)
      assert notes(sid) == []

      gate!(& &1.())
      assert b in polled(host) and c not in polled(host)
    end

    test "a chat line that cannot be stored: the message is not ended in silence", ctx do
      %{host: host, sid: sid} = ctx
      sender = who!(:person, ctx)
      b = send!(host, sid, "b", {sender, "studio"})
      set!(b, inserted_at: ago(60))
      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})

      Repo.query!("""
      ALTER TABLE chat_messages ADD CONSTRAINT no_line CHECK (role <> 'system') NOT VALID
      """)

      capture_log(fn -> assert polled(host) == [] end)
      assert %{status: "leased", turn_command: %{}} = lease(b)

      Repo.query!("ALTER TABLE chat_messages DROP CONSTRAINT no_line")
      assert polled(host) == []
      assert %{status: "completed"} = lease(b)
      assert notes(sid) == [note("b")]
    end
  end

  describe "handed over, and no host has begun on it" do
    setup :conversation

    # The answer that carried it may never have come to the host.
    test "it is asked about again, and its host cannot begin on it once access ended", ctx do
      %{host: host, sid: sid, keeper: keeper} = ctx
      a = running!(host, sid, keeper)
      sender = who!(:person, ctx)
      key = Ecto.UUID.generate()
      b = send!(host, sid, "b", {sender, "studio"}, key)
      assert polled(host) == [a]
      accept(host, a, 2, @done)
      assert polled(host) == [b]
      assert polled(host) == [b]

      # One that a poll left out would be started anew when it is listed again.
      gate!(:unreadable)
      assert_raise DBConnection.ConnectionError, fn -> polled(host) end
      gate!(& &1.())

      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})
      assert polled(host) == []
      assert notes(sid) == [note("b")]
      assert {:error, _} = event(host, b, 1, %{"kind" => "turn_started"})

      # A host may have had it, so a resend never makes it a second turn.
      {:ok, _} = Seats.create_membership(ctx.ws.id, sender.id, "admin", "user")
      assert send!(host, sid, "b", {sender, "studio"}, key) == b
      assert polled(host) == []
    end

    test "one that was begun goes on", ctx do
      %{host: host, sid: sid} = ctx
      sender = who!(:person, ctx)
      b = send!(host, sid, "b", {sender, "studio"})
      set!(b, inserted_at: ago(60))
      assert polled(host) == [b]
      accept(host, b, 1, %{"kind" => "turn_started"})
      gate!(:unreadable)
      assert polled(host) == [b]
    end
  end

  describe "a resend with the same key" do
    setup :conversation

    test "is a new try when access is back, and changes nothing before", ctx do
      %{host: host, sid: sid} = ctx
      sender = who!(:person, ctx)
      key = Ecto.UUID.generate()
      b = send!(host, sid, "b", {sender, "studio"}, key)
      set!(b, inserted_at: ago(60))
      {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: sender.id})

      assert send!(host, sid, "b", {sender, "studio"}, key) == b,
             "the same message, still waiting"

      assert polled(host) == []
      assert notes(sid) == [note("b")]

      {:ok, _} = Seats.create_membership(ctx.ws.id, sender.id, "admin", "user")
      again = send!(host, sid, "b", {sender, "studio"}, key)
      assert again != b
      assert polled(host) == [again]
    end
  end

  describe "a message given at once" do
    setup :conversation

    test "is given on the answer it was sent with, as before", ctx do
      gate!(:unreadable)
      a = send!(ctx.host, ctx.sid, "a", ctx.keeper)
      assert polled(ctx.host) == [a]
      assert polled(ctx.host) == [a]
    end
  end

  # Real connections, as two transactions meet.
  describe "the answer and the hand-over" do
    test "access cannot be taken away between them" do
      on_real_rows(fn %{host: host, sender: sender, lease: b} ->
        me = self()

        gate!(fn real ->
          answer = real.()
          {task, backend} = LockWaiter.start(fn -> take_away(sender) end)
          LockWaiter.await_lock!(backend)
          send(me, {:taking, task, lease(b).handed_out_at})
          answer
        end)

        assert polled(host) == [b]
        assert_received {:taking, task, nil}
        assert {1, _} = Task.await(task)
        assert lease(b).handed_out_at, "handed over first, and then it was taken away"
      end)
    end

    test "a change that is not done yet is no answer: the message waits for it" do
      on_real_rows(fn %{host: host, sender: sender, lease: b, sid: sid} ->
        me = self()

        {task, _backend} =
          LockWaiter.start(fn ->
            Repo.transaction(fn ->
              take_away(sender)
              send(me, :taken)
              receive do: (:commit -> :ok)
            end)
          end)

        assert_receive :taken, 5_000

        # A test that fails here leaves no open transaction behind, only its error.
        try do
          capture_log(fn -> assert polled(host) == [] end)
        rescue
          error ->
            Task.shutdown(task, :brutal_kill)
            reraise error, __STACKTRACE__
        end

        assert %{status: "leased", handed_out_at: nil} = lease(b)
        assert notes(sid) == []

        send(task.pid, :commit)
        assert {:ok, :ok} = Task.await(task)
        assert polled(host) == []
        assert %{status: "completed", handed_out_at: nil} = lease(b)
        assert notes(sid) == [note("b")]
      end)
    end

    defp take_away(sender),
      do: Repo.delete_all(where(Membership, principal_id: ^sender.id, principal_type: "user"))

    defp on_real_rows(fun) do
      Unboxed.run(fn ->
        {:ok, ctx} = conversation(%{})
        sender = who!(:person, ctx)

        try do
          b = send!(ctx.host, ctx.sid, "b", {sender, "studio"})
          set!(b, inserted_at: ago(60))
          fun.(Map.merge(ctx, %{sender: sender, lease: b}))
        after
          {:ok, _} = Tenancy.delete_workspace(ctx.ws)
          Repo.delete_all(where(ApiToken, workspace_id: ^ctx.ws.id))
          for {who, _door} <- [ctx.keeper, {sender, nil}], do: Repo.delete!(who)
        end
      end)
    end
  end

  # ── who sends ───────────────────────────────────────────────────────────────

  defp who!(:person, ctx), do: seated!(ctx.ws, "admin")

  defp who!(:role, ctx) do
    role = Repo.insert!(%Role{workspace_id: ctx.ws.id, name: "keeper-#{unique()}"})
    # A role opens Studio with both; `admin` alone would be refused from the start.
    for act <- ~w(admin read), do: Repo.insert!(%RolePermission{role_id: role.id, action: act})
    seated!(ctx.ws, role.name)
  end

  defp who!(:token, ctx), do: token!(ctx.ws, [])
  defp who!(:owned, ctx), do: token!(ctx.ws, owner_user_id: seated!(ctx.ws, "owner").id)

  defp seated!(ws, role) do
    user = register_user("chat-waits-#{unique()}@example.test")
    {:ok, _} = Seats.create_membership(ws.id, user.id, role, "user")
    user
  end

  # One holds an admin seat of its own; the other has only what its owner's gives.
  defp token!(ws, opts) do
    permissions = if opts == [], do: ~w(admin), else: ~w(chat)

    {:ok, token} =
      Auth.create_token("waits-#{unique()}", "sends", "production", permissions, ws.id, opts)

    if opts == [],
      do: token,
      else: token |> Ecto.Changeset.change(self_minted: true) |> Repo.update!()
  end

  defp ends!("the person is taken out of the workspace", person, ctx),
    do: {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: person.id})

  defp ends!("the person is made an ordinary member", person, ctx),
    do: {:ok, _} = Members.update_role(ctx.ws.id, %{type: :user, id: person.id}, "member")

  defp ends!("the person's own role loses its rights", person, ctx) do
    role = Repo.get_by!(Role, name: Seats.membership_role(person, ctx.ws.id))
    {1, _} = Repo.delete_all(where(RolePermission, role_id: ^role.id, action: "admin"))
  end

  defp ends!("the person's account is removed", person, _ctx), do: Repo.delete!(person)

  defp ends!("the person is moved to another workspace", person, ctx) do
    {:ok, _} = Seats.create_membership(workspace!().id, person.id, "admin", "user")
    {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: person.id})
  end

  # The person may write there too, but it is not the workspace of the computer.
  defp ends!("the conversation is moved to another workspace", person, ctx) do
    other = workspace!()
    {:ok, _} = Seats.create_membership(other.id, person.id, "admin", "user")
    sessions = where(StudioChat.Session, id: ^ctx.sid)
    {1, _} = Repo.update_all(sessions, set: [owner_workspace_id: other.id])
  end

  defp ends!("the token has expired", token, _ctx),
    do: set_token!(token, expires_at: DateTime.truncate(ago(1), :second))

  defp ends!("the token is bound to another workspace", token, _ctx),
    do: set_token!(token, workspace_id: workspace!().id)

  defp ends!("the token's owner is taken out" <> _, token, ctx),
    do: {:ok, _} = Members.remove_member(ctx.ws.id, %{type: :user, id: token.owner_user_id})

  defp ends!(_revoked, token, _ctx), do: {:ok, _} = Auth.revoke_token(token.id)

  defp set_token!(token, set),
    do: {1, _} = Repo.update_all(where(ApiToken, id: ^token.id), set: set)

  # ── the conversation and its host ───────────────────────────────────────────

  defp conversation(_ctx) do
    ws = workspace!()
    # The last owner cannot be taken out of a workspace.
    keeper = seated!(ws, "owner")

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{name: "laptop", approved_roots: [System.tmp_dir!()]})

    {:ok, enrolled} = ChatHosts.enroll(issued.enrollment_token)
    {:ok, host} = ChatHosts.authenticate(enrolled.credential)
    {:ok, _} = ChatHosts.heartbeat(host, %{held_leases: []})
    {:ok, %{ws: ws, host: host, sid: conversation!(host), keeper: {keeper, "studio"}}}
  end

  defp workspace! do
    {:ok, ws} = Tenancy.create_workspace(%{slug: "chat-access-#{unique()}", name: "W"})
    ws
  end

  defp conversation!(host) do
    sid = Ecto.UUID.generate()
    on = %{execution_target: "registered_host", execution_host_id: host.id}
    row = Map.merge(%{id: sid, mode: "plan", provider: "claude"}, on)
    {:ok, _} = StudioChat.create_session(row, host.workspace_id)
    sid
  end

  defp running!(host, sid, sender) do
    a = send!(host, sid, "a", sender)
    assert polled(host) == [a]
    accept(host, a, 1, %{"kind" => "turn_started"})
    a
  end

  defp send!(host, sid, content, sender, key \\ Ecto.UUID.generate()) do
    StudioChat.append_message(sid, %{role: "user", source_markdown: content})
    lease!(host, sid, :send_turn, %{cwd: "/tmp", content: content}, sender, key)
  end

  defp lease!(host, sid, operation, payload, sender, key \\ Ecto.UUID.generate()) do
    command = %Command{
      operation: operation,
      provider: "claude",
      session_id: sid,
      idempotency_key: key,
      payload: payload
    }

    sender = with({who, door} <- sender, do: SenderAccess.sender(who, door))
    {:ok, %{lease_id: id}} = ChatHosts.lease_and_enqueue(host, command, sender: sender)
    id
  end

  defp polled(host), do: host |> ChatHosts.next_commands() |> Enum.map(& &1.lease_id)

  defp accept(host, lease, cursor, e),
    do: assert({:ok, :accepted} = event(host, lease, cursor, e))

  defp event(host, lease, cursor, event) do
    ChatHosts.accept_event(host, %{
      lease_id: lease,
      epoch: 1,
      cursor: cursor,
      idempotency_key: "#{lease}:1:#{cursor}",
      event: event
    })
  end

  defp lease(id), do: Repo.get!(ExecutionLease, id)
  defp set!(id, set), do: Repo.update_all(where(ExecutionLease, id: ^id), set: set)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)
  defp unique, do: System.unique_integer([:positive])

  defp open(sid) do
    Repo.all(
      from(l in ExecutionLease,
        where: l.session_id == ^sid and l.status == "leased",
        select: l.id
      )
    )
  end

  defp notes(sid), do: rows(sid, "system")
  defp said(sid), do: rows(sid, "user")

  defp rows(sid, role),
    do: for(%{role: ^role} = m <- StudioChat.list_messages(sid, :global), do: m.source_markdown)

  defp note(words),
    do:
      "A message was not delivered, because its sender no longer has access to this chat. Its text is still here to copy: “#{words}”"
end
