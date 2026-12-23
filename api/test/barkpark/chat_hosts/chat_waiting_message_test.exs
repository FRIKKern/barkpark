defmodule Barkpark.ChatHosts.ChatWaitingMessageTest do
  @moduledoc """
  A message sent while the bot answers an earlier one waits on the server and is
  given to the host when that turn has ended (`ChatHosts.WaitingMessage`,
  task-99aabf1cbf8c059d). Before, the host was handed it at once, refused it, and
  the refusal both lost the message and ended the turn that ran.

  The host's half is in `internal/chathost/chat_waiting_message_test.go`, the
  page's in `chat_waiting_message_page_test.exs`.
  """
  use Barkpark.DataCase, async: false

  @moduletag :requires_plugins

  import Ecto.Query

  alias Barkpark.Auth
  alias Barkpark.ChatHosts
  alias Barkpark.ChatHosts.{ExecutionEvent, ExecutionLease, RegisteredHost, SenderAccess}
  alias Barkpark.ChatHosts.Transport
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Runtime.Command
  alias Barkpark.Tenancy

  @done %{"kind" => "turn_completed", "terminal_state" => "completed"}
  @stopped %{"kind" => "turn_completed", "terminal_state" => "interrupted"}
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

    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "chat-waits-#{n}", name: "W"})
    {:ok, _} = Tenancy.create_project(ws, %{slug: "default", name: "P"})
    {:ok, _} = Auth.create_token("chat-waits-#{n}", "sends", "production", ~w(admin), ws.id)
    host = host!(ws)
    beat(host, [])
    %{ws: ws, host: host, sid: conversation!(host)}
  end

  describe "one at a time, in the order they were sent" do
    for {how, close} <- [finished: @done, stopped: @stopped, failed: @failed] do
      @close close
      test "the next is given when the one before it is #{how}", %{host: host, sid: sid} do
        [a, b, c] = for tag <- ~w(a b c), do: send!(host, sid, tag)

        assert polled(host) == [a]
        accept(host, a, 1, %{"kind" => "turn_started"})
        beat(host, [a])
        assert polled(host) == [a]

        accept(host, a, 2, @close)
        assert polled(host) == [b], "the oldest that waits, alone"
        accept(host, b, 1, %{"kind" => "turn_started"})
        assert polled(host) == [b]
        accept(host, b, 2, @done)
        assert polled(host) == [c]
      end
    end

    test "a Stop, an answer to an ask, and another conversation go at once", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      accept(host, a, 1, %{"kind" => "turn_started"})
      b = send!(host, sid, "b")
      stop = lease!(host, sid, :interrupt, %{})
      answer = lease!(host, sid, :answer_approval, %{decision: "allow"})
      other = send!(host, conversation!(host), "other")

      polled = polled(host)
      assert Enum.sort(polled) == Enum.sort([a, stop, answer, other])
      refute b in polled
    end

    test "a Stop pressed while a message waits is not that message's", %{host: host, sid: sid} do
      {:ok, _} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: false})
      a = send!(host, sid, "a")
      [^a] = polled(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Half"})
      b = send!(host, sid, "b")
      Recorder.note_interrupt_requested(sid)
      accept(host, a, 3, @stopped)
      [^b] = polled(host)
      accept(host, b, 1, %{"kind" => "turn_started"})
      refute :sys.get_state(Recorder.whereis(sid)).turn_interrupted?
      accept(host, b, 2, %{"kind" => "text_delta", "delta" => "Whole"})
      accept(host, b, 3, @done)

      assert [{"Half", "interrupted"}, {"Whole", nil}] =
               for(
                 %{role: "assistant"} = m <- StudioChat.list_messages(sid, :global),
                 do: {m.source_markdown, m.metadata["turn_outcome"]}
               )
    end

    test "a host that does not name its turns, and another host, are handed it at once", ctx do
      %{ws: ws, host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      accept(host, a, 1, %{"kind" => "turn_started"})

      other = host!(ws)
      beat(other, [])
      b = send!(other, sid, "b")
      assert polled(other) == [b]

      {:ok, _} = ChatHosts.heartbeat(host, %{})
      c = send!(host, sid, "c")
      assert Enum.sort(polled(host)) == Enum.sort([a, c])
    end

    test "a message sent before the first answer began goes on in its conversation", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      b = send!(host, sid, "b")
      assert [%{command: %{provider_session_id: nil}}] = ChatHosts.next_commands(host)
      {:ok, _} = StudioChat.set_provider_session_id(sid, "the-bots-own-id")
      accept(host, a, 1, %{"kind" => "turn_started"})
      accept(host, a, 2, @done)

      assert [%{lease_id: ^b, command: %{provider_session_id: "the-bots-own-id"}}] =
               ChatHosts.next_commands(host)
    end
  end

  describe "the host still runs the turn before it" do
    # It says `turn_completed` before the provider has exited.
    test "its refusal ends no turn and fails no message; the message is tried again", ctx do
      %{host: host, sid: sid} = ctx
      {:ok, _} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: false})
      Phoenix.PubSub.subscribe(Barkpark.PubSub, Recorder.topic(sid))
      a = send!(host, sid, "a")
      accept(host, a, 1, %{"kind" => "turn_started"})
      accept(host, a, 2, %{"kind" => "text_delta", "delta" => "The answer."})
      b = send!(host, sid, "b")
      c = send!(host, sid, "c")
      accept(host, a, 3, @done)

      assert [%{lease_id: ^b, command: first}] = ChatHosts.next_commands(host)
      accept(host, b, 1, @refused)
      # The host never heard that it was taken, and says it again.
      assert {:ok, :duplicate} = event(host, b, 1, @refused)

      assert polled(host) == [], "not at once, and nothing goes past it"
      assert [again] = open(sid) -- [c]
      now_due!(again)
      assert [%{lease_id: ^again, command: second}] = ChatHosts.next_commands(host)
      assert second.payload == first.payload

      accept(host, again, 1, %{"kind" => "turn_started"})
      accept(host, again, 2, @done)
      assert polled(host) == [c]

      assert StudioChat.get_session(sid).status == "active"
      refute_received {:studio_chat_runtime_event, %{kind: :error}}
      assert replies(sid) == ["The answer."]
    end

    test "a refusal while the turn is answered does not cut its answer in two", ctx do
      %{host: host, sid: sid} = ctx
      {:ok, _} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: false})
      {:ok, _} = ChatHosts.heartbeat(host, %{})
      a = send!(host, sid, "a")
      accept(host, a, 1, %{"kind" => "turn_started"})
      accept(host, a, 2, %{"kind" => "text_delta", "delta" => "First half."})
      b = send!(host, sid, "b")
      assert b in polled(host)
      accept(host, b, 1, @refused)
      accept(host, a, 3, %{"kind" => "text_delta", "delta" => " Second half."})
      accept(host, a, 4, @done)

      assert replies(sid) == ["First half. Second half."]

      # No later message goes past the refused one, on a host that names no turns.
      c = send!(host, sid, "c")
      assert polled(host) == []
      [again] = open(sid) -- [c]
      now_due!(again)
      assert polled(host) == [again]
      assert Enum.sort(polled(host)) == Enum.sort([again, c])
    end

    test "the tries are 1, 2, 4, 8 and then 15 seconds apart", %{host: host, sid: sid} do
      waits =
        Enum.map_reduce(1..6, send!(host, sid, "a"), fn _, lease ->
          assert polled(host) == [lease]
          before = DateTime.utc_now()
          accept(host, lease, 1, @refused)
          [next] = open(sid)
          {:ok, at, _} = DateTime.from_iso8601(turn(next)["not_before"])
          now_due!(next)
          {round(DateTime.diff(at, before, :millisecond) / 1000), next}
        end)

      assert elem(waits, 0) == [1, 2, 4, 8, 15, 15]
    end
  end

  describe "a turn that never ends" do
    test "a dead turn is ended when its host is heard without it, and the next is given", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      [^a] = polled(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      StudioChat.update_status(sid, "working")
      quiet!(a)
      b = send!(host, sid, "b")

      # Named no more, and not renewed: held for as long as it was before.
      expires!(a, -30)
      beat(host, [])
      assert polled(host) == [a]
      expires!(a, -100)
      beat(host, [])
      assert polled(host) == [b]
      assert Repo.get!(ExecutionLease, a).status == "completed"
    end

    test "a turn that was handed over and never begun stops being renewed", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      [^a] = polled(host)
      b = send!(host, sid, "b")
      beat(host, [])
      assert left(a) > 50, "the host may not have it yet"

      set!(a, handed_out_at: ago(120))
      expires!(a, -100)
      beat(host, [])
      assert left(a) < 0
      ChatHosts.end_expired_turns()
      assert polled(host) == [b]
      assert notes(sid) == [note(:silent)]
    end

    # The poll that finds it dead gives the next one alone. Given with it, a turn
    # that was never begun would be started after all, beside the next.
    test "a dead turn is not handed out by the poll that ends it", %{host: host} do
      # The queue has no order of its own, so each is tried some times.
      for {begun?, status} <- [{true, "working"}, {false, "working"}, {false, "active"}],
          _again <- 1..4 do
        sid = conversation!(host)
        a = send!(host, sid, "a")
        assert a in polled(host)
        if begun?, do: accept(host, a, 1, %{"kind" => "turn_started"})
        set!(a, handed_out_at: ago(120))
        quiet!(a)
        StudioChat.update_status(sid, status)
        b = send!(host, sid, "b")
        expires!(a, -100)
        beat(host, [])
        polled = polled(host)
        assert b in polled and a not in polled
        assert Repo.get!(ExecutionLease, a).status == "completed"
        accept(host, b, 1, @done)
      end
    end

    test "the sweep that ends a dead turn leaves the message that waits for it", ctx do
      %{host: host, sid: sid} = ctx
      a = send!(host, sid, "a")
      [^a] = polled(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      StudioChat.update_status(sid, "working")
      b = send!(host, sid, "b")
      for lease <- [a, b], do: expires!(lease, -100)

      assert ChatHosts.end_expired_turns() == 1
      assert open(sid) == [b]
      beat(host, [])
      assert polled(host) == [b]
      assert notes(sid) == []
    end
  end

  describe "a host that is away" do
    test "within the hour its message is given when it is back", %{host: host, sid: sid} do
      a = send!(host, sid, "a")
      expires!(a, -3_400)
      assert ChatHosts.end_expired_turns() == 0
      beat(host, [])
      assert polled(host) == [a]
    end

    test "after an hour it is not delivered, and the chat says so", %{host: host, sid: sid} do
      Phoenix.PubSub.subscribe(Barkpark.PubSub, Recorder.topic(sid))
      a = send!(host, sid, "a")
      expires!(a, -3_600)
      beat(host, [])
      assert polled(host) == []
      assert open(sid) == []
      assert notes(sid) == [note(:away)]
      text = note(:away)
      assert_received {:chat_note, ^text}

      b = send!(host, sid, "b")
      expires!(b, -3_600)
      assert ChatHosts.end_expired_turns() == 1
      assert notes(sid) == [note(:away), note(:away)]
    end

    test "there is no limit while the host is only busy", %{host: host, sid: sid} do
      a = send!(host, sid, "a")
      [^a] = polled(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      b = send!(host, sid, "b")
      for lease <- [a, b], do: set!(lease, inserted_at: ago(5 * 3600))
      set!(b, inserted_at: ago(4 * 3600))
      beat(host, [a])
      ChatHosts.end_expired_turns()
      assert polled(host) == [a]
      accept(host, a, 2, @done)
      assert polled(host) == [b]
    end

    test "a host that is removed takes its messages with it", %{ws: ws, host: host, sid: sid} do
      a = send!(host, sid, "a")
      {:ok, _} = ChatHosts.revoke(ws.id, host.id)
      assert %{status: "cancelled", turn_command: nil} = Repo.get!(ExecutionLease, a)
      assert [_line] = notes(sid)
    end
  end

  describe "a restart of the server" do
    test "the messages that waited are given, in order, as they were sent", ctx do
      %{host: host, sid: sid} = ctx
      [a, b] = for tag <- ~w(a b), do: send!(host, sid, tag)
      set!(a, inserted_at: ago(60))
      set!(b, inserted_at: ago(30))
      restart!()

      assert [%{lease_id: ^a, command: command}] = ChatHosts.next_commands(host)

      assert %{content: "a", cwd: _, attachments: [%{id: "f", media_type: "text/plain"}]} =
               command.payload

      accept(host, a, 1, %{"kind" => "turn_started"})
      accept(host, a, 2, @done)
      assert polled(host) == [b]
      assert Repo.get!(ExecutionLease, a).turn_command == nil, "kept no longer than its turn"
    end

    test "a refused message that was to be tried again is too", %{host: host, sid: sid} do
      a = send!(host, sid, "a")
      [^a] = polled(host)
      accept(host, a, 1, @refused)
      [again] = open(sid)
      set!(again, inserted_at: ago(60))
      now_due!(again)
      restart!()
      assert polled(host) == [again]
    end
  end

  # ── the host ────────────────────────────────────────────────────────────────

  defp polled(host), do: host |> ChatHosts.next_commands() |> Enum.map(& &1.lease_id)
  defp beat(host, leases), do: {:ok, _} = ChatHosts.heartbeat(host, %{held_leases: leases})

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

  defp send!(host, sid, content) do
    file = %{id: "f", media_type: "text/plain", byte_size: 1, name: "f.txt"}
    lease!(host, sid, :send_turn, %{cwd: "/tmp", content: content, attachments: [file]})
  end

  defp lease!(host, sid, operation, payload) do
    command = %Command{
      operation: operation,
      provider: "claude",
      session_id: sid,
      approval_id: if(operation == :answer_approval, do: "ask-1"),
      idempotency_key: Ecto.UUID.generate(),
      payload: payload
    }

    token = Repo.get_by!(Auth.ApiToken, workspace_id: host.workspace_id)
    sender = SenderAccess.sender(token, "api")
    {:ok, %{lease_id: id}} = ChatHosts.lease_and_enqueue(host, command, sender: sender)
    id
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

  defp turn(lease), do: Repo.get!(ExecutionLease, lease).turn_command
  defp now_due!(lease), do: set!(lease, turn_command: Map.delete(turn(lease), "not_before"))
  defp set!(lease, set), do: Repo.update_all(where(ExecutionLease, id: ^lease), set: set)
  defp ago(seconds), do: DateTime.add(DateTime.utc_now(), -seconds)
  defp expires!(lease, seconds), do: set!(lease, expires_at: ago(-seconds))

  defp left(lease),
    do: DateTime.diff(Repo.get!(ExecutionLease, lease).expires_at, DateTime.utc_now())

  # Its last event is older than a lease, so nothing renews it.
  defp quiet!(lease),
    do: Repo.update_all(where(ExecutionEvent, lease_id: ^lease), set: [inserted_at: ago(120)])

  # The queue is in the memory of the server's process.
  defp restart!, do: GenServer.stop(Transport.Server)

  defp replies(sid), do: rows(sid, "assistant")
  defp notes(sid), do: rows(sid, "system")

  defp rows(sid, role),
    do: for(%{role: ^role} = m <- StudioChat.list_messages(sid, :global), do: m.source_markdown)

  defp note(:away),
    do:
      "Your message was not delivered: the bot's computer was away for an hour. Send it again if you still need an answer."

  defp note(:silent),
    do:
      "The bot's computer went away before it began on your message. Send it again if you still need an answer."

  defp host!(ws) do
    caps = %{
      "protocol_version" => 1,
      "providers" => %{
        "claude" => %{"installed" => true, "auth_ready" => true, "attachments" => ["text/plain"]}
      }
    }

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{
        name: "laptop-#{System.unique_integer([:positive])}",
        approved_roots: [System.tmp_dir!()],
        capabilities: caps
      })

    {:ok, enrolled} = ChatHosts.enroll(issued.enrollment_token, %{capabilities: caps})
    {:ok, %RegisteredHost{} = host} = ChatHosts.authenticate(enrolled.credential)
    host
  end

  defp conversation!(host) do
    sid = Ecto.UUID.generate()

    {:ok, _} =
      StudioChat.create_session(
        %{
          id: sid,
          mode: "plan",
          provider: "claude",
          execution_target: "registered_host",
          execution_host_id: host.id
        },
        host.workspace_id
      )

    sid
  end
end
