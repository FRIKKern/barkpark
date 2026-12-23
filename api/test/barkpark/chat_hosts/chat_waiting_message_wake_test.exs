defmodule Barkpark.ChatHosts.ChatWaitingMessageWakeTest do
  @moduledoc """
  A computer that slept while messages waited polls before it sends a heartbeat,
  and may answer into a chat that is closed (`ChatHosts.WaitingMessage`,
  `Recorder.ClosedChat`, task-99aabf1cbf8c059d).
  """
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins

  import Barkpark.WaitingMessages
  import Ecto.Query

  alias Barkpark.ChatHosts
  alias Barkpark.ChatHosts.{ExecutionEvent, ExecutionLease, RegisteredHost, SenderAccess}
  alias Barkpark.ChatHosts.Transport
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Recorder.ClosedChat

  @begun %{"kind" => "turn_started"}
  @done %{"kind" => "turn_completed", "terminal_state" => "completed"}
  @failed %{
    "kind" => "terminal",
    "terminal_state" => "error",
    "error" => %{"message" => "usage limit"}
  }
  # The Go host's own words (internal/chathost/local_handler.go).
  @refused %{
    "kind" => "terminal",
    "terminal_state" => "error",
    "error" => %{"message" => ~s(session "x" already has an active turn)}
  }
  @not_begun "The bot's computer went away before it began on your message. Send it again if you still need an answer."

  setup do
    prev = Application.get_env(:barkpark, :claude_chat)
    demo = Application.get_env(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    # A public demo has no chat process.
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

    ctx = conversation()
    Map.put(ctx, :who, person!(ctx.ws, "admin"))
  end

  describe "a computer that slept for ten minutes, and polls before its heartbeat" do
    setup ctx do
      a = send!(ctx, "a")
      assert polled(ctx.host) == [a]
      accept(ctx, a, 1, @begun)
      b = send!(ctx, "b")
      c = send!(ctx, "c")
      %{a: a, b: b, c: c}
    end

    test "is given the messages that waited one at a time, and answers each", ctx do
      %{host: host, sid: sid, b: b, c: c} = ctx
      accept(ctx, ctx.a, 2, @done)
      sleeps!(ctx)
      ChatHosts.end_expired_turns()

      for id <- [b, c] do
        assert polled(host) == [id]
        # Again, as an answer to a poll may not arrive.
        assert polled(host) == [id]
        accept(ctx, id, 1, @begun)
        accept(ctx, id, 2, @done)
      end

      assert notes(sid) == []
    end

    test "still runs the turn before: its refusal is taken, and the message goes on", ctx do
      %{host: host, sid: sid, b: b, c: c} = ctx
      accept(ctx, ctx.a, 2, @done)
      sleeps!(ctx)
      assert polled(host) == [b]
      accept(ctx, b, 1, @refused)
      assert {:ok, :duplicate} = event(ctx, b, 1, @refused)
      assert [again, ^c] = open(sid)
      assert polled(host) == []
      now_due!(again)
      assert polled(host) == [again]
      assert notes(sid) == []
    end

    test "a refusal that comes after its lease ran out loses nothing", ctx do
      %{host: host, sid: sid, b: b, c: c} = ctx
      accept(ctx, ctx.a, 2, @done)
      assert polled(host) == [b]
      sleeps!(ctx)
      accept(ctx, b, 1, @refused)
      assert [again, ^c] = open(sid)
      assert lease(again).turn_command["payload"]["content"] == "b"
    end

    test "one it was handed just before, and can't begin now, ends with a line", ctx do
      %{host: host, sid: sid, b: b, c: c} = ctx
      accept(ctx, ctx.a, 2, @done)
      assert polled(host) == [b]
      sleeps!(ctx)
      # The next one does not go beside it, nor past it.
      assert polled(host) == [b]
      assert {:error, :lease_expired} = event(ctx, b, 1, @begun)
      assert notes(sid) == []
      # The host takes that as final, and closes.
      assert {:error, :lease_expired} = event(ctx, b, 1, @failed)
      assert notes(sid) == [@not_begun]
      assert polled(host) == [c]
    end

    test "the turn before is dead or not: its heartbeat tells, and nothing goes until then",
         ctx do
      %{host: host, a: a, b: b} = ctx
      sleeps!(ctx)
      refute b in polled(host)
      beat(host, [a])
      refute b in polled(host)
      accept(ctx, a, 2, @done)
      assert polled(host) == [b]

      # The other way: it does not run it any more.
      other = Map.put(ctx, :sid, chat!(host))
      a = send!(other, "a")
      assert a in polled(host)
      accept(other, a, 1, @begun)
      b = send!(other, "b")
      sleeps!(other)
      refute b in polled(host)
      beat(host, [])
      assert b in polled(host)
    end
  end

  # Every way the server ends a message that nobody began on.
  describe "a message that nobody began on ends with a line" do
    for {name, how} <- [{"the sweep", :sweep}, {"the next poll", :poll}],
        chat <- [:open, :closed] do
      @how how
      @chat chat
      test "handed over just before the computer went away, ended by #{name}, chat #{chat}",
           ctx do
        %{host: host, sid: sid} = ctx
        opened(sid)
        a = send!(ctx, "a")
        assert polled(host) == [a]
        accept(ctx, a, 1, @begun)
        accept(ctx, a, 2, says("Cut"))
        b = send!(ctx, "b")
        if @how == :poll, do: send!(ctx, "c")

        # The host no longer runs the first, and says so; the next one is given.
        set!(a, expires_at: ago(200), inserted_at: ago(300))
        Repo.update_all(where(ExecutionEvent, lease_id: ^a), set: [inserted_at: ago(300)])
        beat(host, [])
        assert polled(host) == [b]
        # Its turn is over in the chat too, with what was said, before the next begins.
        assert replies(sid) == ["Cut"]
        assert StudioChat.get_session(sid).status != "working"

        if @chat == :closed, do: closed!(sid)
        # As when a page starts the chat's process.
        {:ok, _} = StudioChat.update_status(sid, "working")
        sleeps!(ctx)
        Phoenix.PubSub.subscribe(Barkpark.PubSub, Recorder.topic(sid))

        if @how == :sweep do
          ChatHosts.end_expired_turns()
        else
          beat(host, [])
          polled(host)
        end

        assert lease(b).status == "completed"
        assert notes(sid) == [@not_begun]
        assert_received {:chat_note, @not_begun}
        assert_received {:chat_undelivered, "b"}
        assert StudioChat.get_session(sid).status != "working"
        # Said once: the chat has nothing of it left to show when it opens.
        assert ChatHosts.replay_unprojected(sid) == []
        if @chat == :closed, do: opened(sid)
        assert replies(sid) == ["Cut"]
      end
    end

    test "its computer can't receive what is attached any more", ctx do
      %{host: host, sid: sid} = ctx
      file = %{id: "f", media_type: "text/plain", byte_size: 1, name: "f.txt"}
      payload = %{cwd: "/tmp", content: "Read this", attachments: [file]}
      sender = SenderAccess.sender(ctx.who, "studio")
      b = lease!(host, sid, :send_turn, payload, sender: sender)
      assert polled(host) == []
      assert lease(b).status == "completed"
      assert [line] = notes(sid)
      assert line =~ "no longer receives this turn's attachments, so it was not sent."
    end

    test "its computer is removed: each says so, and what was begun does not", ctx do
      %{host: host, sid: sid, ws: ws} = ctx
      a = send!(ctx, "a")
      assert polled(host) == [a]
      accept(ctx, a, 1, @begun)
      send!(ctx, "b")
      send!(ctx, "c")
      {:ok, %{id: _}} = ChatHosts.revoke(ws.id, host.id)
      assert [line, line] = notes(sid)
      assert line =~ "the bot's computer was removed before it began on it."
      assert open(sid) == []
    end
  end

  test "a turn whose lease has run out does not keep the chat at work", ctx do
    a = send!(ctx, "a")
    assert polled(ctx.host) == [a]
    accept(ctx, a, 1, @begun)
    other = %{ctx | host: conversation(ctx.ws).host}
    b = send!(other, "b")
    assert polled(other.host) == [b]

    # The second ends. The first is not renewed any more, and not ended yet either.
    set!(b, expires_at: ago(200), inserted_at: ago(300))
    set!(a, expires_at: ago(5))
    {:ok, _} = StudioChat.update_status(ctx.sid, "working")
    assert ChatHosts.end_expired_turns() == 1
    assert lease(a).status == "running"
    assert StudioChat.get_session(ctx.sid).status == "exited"
  end

  test "a poll in the middle of a refusal takes nothing from the message", ctx do
    %{host: host, sid: sid} = ctx
    a = send!(ctx, "a")
    set!(a, inserted_at: ago(30))
    assert polled(host) == [a]
    was = Map.new(Transport.commands(host.id))[a]
    accept(ctx, a, 1, @refused)
    [again] = open(sid)
    # As it is when the refusal is stored and the message not on the queue again.
    Transport.complete(again)
    assert polled(host) == []
    assert Transport.commands(host.id) == []
    Transport.enqueue(host.id, again, was)
    now_due!(again)
    assert polled(host) == [again]
    assert notes(sid) == []
  end

  describe "a chat that is closed" do
    test "a question whose turn has ended does not come up, and the words before it are kept",
         ctx do
      %{host: host, sid: sid} = ctx
      a = send!(ctx, "a")
      assert polled(host) == [a]
      accept(ctx, a, 1, @begun)
      accept(ctx, a, 2, says("Before."))
      ask = %{"kind" => "approval_requested", "approval_id" => "ask-1", "tool_name" => "Bash"}
      accept(ctx, a, 3, Map.put(ask, "input", %{"command" => "ls"}))
      accept(ctx, a, 4, @failed)
      assert replies(sid) == ["Before."]

      opened(sid)
      assert %{pending_approvals: 0, status: status} = StudioChat.get_session(sid)
      assert status != "working"
      assert replies(sid) == ["Before."]
    end

    test "a refusal is no error in the chat when it is opened", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(ctx, "a")
      assert polled(host) == [a]
      accept(ctx, a, 1, @refused)
      Phoenix.PubSub.subscribe(Barkpark.PubSub, Recorder.topic(sid))
      opened(sid)
      assert ChatHosts.replay_unprojected(sid) == []
      refute_received {:studio_chat_runtime_event, %{kind: :error}}
      assert StudioChat.get_session(sid).status != "exited"
    end

    # A server and a host that both restarted leave a turn open that nobody ends.
    test "a turn left open does not hold back the answers after it", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(ctx, "a")
      assert polled(host) == [a]
      accept(ctx, a, 1, @begun)
      accept(ctx, a, 2, says("Cut"))
      sleeps!(ctx)
      beat(host, [])
      ChatHosts.end_expired_turns()

      b = send!(ctx, "b")
      assert b in polled(host)
      accept(ctx, b, 1, @begun)
      accept(ctx, b, 2, says("Whole."))
      accept(ctx, b, 3, @done)
      assert Recorder.whereis(sid) == nil
      assert "Whole." in replies(sid)

      # Nor one its host renews for ever, as it does not name the turns it runs.
      assert lease(a).status == "running"
      set!(a, expires_at: ago(-60))
      c = send!(ctx, "c")
      {:ok, _} = ChatHosts.heartbeat(host, %{})
      assert c in polled(host)
      accept(ctx, c, 1, @begun)
      accept(ctx, c, 2, says("Whole too."))
      accept(ctx, c, 3, @done)
      assert "Whole too." in replies(sid)
    end

    test "an answer that another computer is in the middle of is not written in half", ctx do
      %{host: host, sid: sid, ws: ws} = ctx
      a = send!(ctx, "a")
      assert polled(host) == [a]
      accept(ctx, a, 1, @begun)
      accept(ctx, a, 2, says("Whole "))

      other = %{ctx | host: conversation(ws).host}
      b = send!(other, "b")
      assert polled(other.host) == [b]
      accept(other, b, 1, @begun)
      accept(other, b, 2, @done)
      assert replies(sid) == []
      accept(ctx, a, 3, says("answer."))
      accept(ctx, a, 4, @done)
      # A turn of the other computer's came between, so it may be two rows, as before.
      assert Enum.join(replies(sid)) == "Whole answer."
    end

    # What a Recorder that starts reads, and what the closed chat writes, never cross.
    test "a chat that opens waits for the answer that is being written", ctx do
      %{sid: sid} = answered = answered!(ctx)
      me = self()

      {:ok, reader} =
        ClosedChat.alone(sid, fn ->
          reader = Task.async(fn -> send(me, {:read, ChatHosts.replay_unprojected(sid)}) end)
          # The one that writes reads them itself, and is still alone after it.
          assert [_begun, _text, _done] = ChatHosts.replay_unprojected(sid)
          refute_receive {:read, _}, 1_500
          {:ok, reader}
        end)

      Task.await(reader, 20_000)
      assert_received {:read, [_begun, _text, _done]}
      assert replies(answered.sid) == []
    end

    test "a chat that has opened writes the answer itself, once", ctx do
      %{sid: sid, lease: lease} = answered!(ctx)
      done = Repo.get_by!(ExecutionEvent, lease_id: lease.id, cursor: 3)

      ClosedChat.alone(sid, fn ->
        # It has not read the kept events yet.
        {:ok, _} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: true})
        ClosedChat.took(lease, done, true)
        assert replies(sid) == []
      end)

      :sys.get_state(Recorder.whereis(sid), 20_000)
      assert replies(sid) == ["Whole answer."]
      ClosedChat.took(lease, done, true)
      assert replies(sid) == ["Whole answer."]
    end
  end

  # An answered message whose events are all kept: as when the chat could not be
  # written to at the moment it ended.
  defp answered!(%{host: host} = ctx) do
    id = send!(ctx, "a")
    assert polled(host) == [id]
    accept(ctx, id, 1, @begun)
    accept(ctx, id, 2, says("Whole answer."))
    # As it was when its turn ended, with the message still on it.
    lease = lease(id)
    accept(ctx, id, 3, @done)
    Repo.delete_all(where(StudioChat.Message, session_id: ^ctx.sid, role: "assistant"))
    Repo.update_all(where(ExecutionEvent, lease_id: ^id), set: [projected_at: nil])
    Map.put(ctx, :lease, lease)
  end

  defp closed!(sid) do
    pid = Recorder.whereis(sid)
    ref = Process.monitor(pid)
    GenServer.stop(pid)
    assert_receive {:DOWN, ^ref, :process, _, _}
    unnamed!(sid)
  end

  # The registry hears of it on its own, maybe after us.
  defp unnamed!(sid, tries \\ 200) do
    cond do
      Recorder.whereis(sid) == nil -> :ok
      tries == 0 -> flunk("the chat's process is still named")
      true -> Process.sleep(10) && unnamed!(sid, tries - 1)
    end
  end

  defp opened(sid) do
    {:ok, pid} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: true})
    :sys.get_state(pid)
  end

  # ── the host ────────────────────────────────────────────────────────────────

  defp send!(%{host: host, sid: sid, who: who}, words) do
    sender = SenderAccess.sender(who, "studio")
    lease!(host, sid, :send_turn, %{cwd: "/tmp", content: words}, sender: sender)
  end

  defp beat(host, leases), do: {:ok, _} = ChatHosts.heartbeat(host, %{held_leases: leases})
  defp accept(ctx, id, n, e), do: assert({:ok, :accepted} = event(ctx, id, n, e))

  defp event(%{host: host}, id, cursor, event) do
    key = "#{id}:1:#{cursor}"
    attrs = %{lease_id: id, epoch: 1, cursor: cursor, idempotency_key: key, event: event}
    ChatHosts.accept_event(host, attrs)
  end

  defp says(words), do: %{"kind" => "text_delta", "delta" => words}

  # Ten minutes without a sign of life: all that is stored is that much older.
  defp sleeps!(%{host: host, sid: sid}) do
    leases = where(ExecutionLease, session_id: ^sid)
    ids = Repo.all(select(leases, [l], l.id))
    older!(leases, ~w(inserted_at handed_out_at expires_at)a)
    older!(where(ExecutionEvent, [e], e.lease_id in ^ids), [:inserted_at])
    older!(where(RegisteredHost, id: ^host.id), [:last_seen_at])
  end

  defp older!(query, columns) do
    set = for c <- columns, do: {c, dynamic([r], fragment("? - interval '10 min'", field(r, ^c)))}
    Repo.update_all(update(query, ^[set: set]), [])
  end

  # ── what is stored ──────────────────────────────────────────────────────────

  defp open(sid) do
    from(l in ExecutionLease,
      where: l.session_id == ^sid and l.status in ["leased", "running"],
      order_by: l.inserted_at,
      select: l.id
    )
    |> Repo.all()
  end

  defp now_due!(id), do: set!(id, turn_command: Map.delete(lease(id).turn_command, "not_before"))
  defp set!(id, set), do: Repo.update_all(where(ExecutionLease, id: ^id), set: set)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)

  defp replies(sid),
    do:
      for(
        %{role: "assistant"} = m <- StudioChat.list_messages(sid, :global),
        do: m.source_markdown
      )
end
