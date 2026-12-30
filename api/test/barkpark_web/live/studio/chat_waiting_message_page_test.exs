defmodule BarkparkWeb.Studio.ChatWaitingMessagePageTest do
  @moduledoc """
  What a person sees of a message sent while the bot still answers
  (`ChatHosts.WaitingMessage`, task-99aabf1cbf8c059d). It is queued until its own
  turn begins, stands once in the conversation, and nothing goes wrong on the
  page in between, also when the host was not done with the turn before it.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :requires_plugins

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, ChatHosts, Repo, StudioChat, Tenancy}
  alias Barkpark.ChatHosts.{ExecutionLease, Transport}
  alias Barkpark.StudioChat.{Recorder, Runtime}
  alias Barkpark.StudioChat.Runtime.Command

  @done %{"kind" => "turn_completed", "terminal_state" => "completed"}
  @refused %{
    "kind" => "terminal",
    "terminal_state" => "error",
    "error" => %{"message" => ~s(session "x" already has an active turn)}
  }

  setup %{conn: conn} do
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

    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "chat-waits-page-#{n}", name: "Waits #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "P"})
    raw = "chat-waits-#{n}"
    {:ok, token} = Auth.create_token(raw, "waits", "production", ~w(read write admin), ws.id)
    other = "chat-views-#{n}"
    {:ok, _} = Auth.create_token(other, "views", "production", ~w(read write admin), ws.id)
    host = host!(ws)
    sid = Ecto.UUID.generate()

    {:ok, _} =
      StudioChat.create_session(
        %{id: sid, mode: "plan", execution_target: "registered_host", execution_host_id: host.id},
        {:workspace, ws.id}
      )

    path = "/w/#{ws.slug}/p/#{proj.slug}/studio/chat/#{sid}"
    {:ok, page, _} = conn |> init_test_session(%{"api_token" => raw}) |> live(path)
    {:ok, viewer, _} = conn |> init_test_session(%{"api_token" => other}) |> live(path)
    beat(host, [])
    ctx = %{host: host, sid: sid, page: page, viewer: viewer, token: token, raw: raw}
    Map.put(ctx, :path, path)
  end

  test "queued until its turn begins, once in the conversation, and no error between", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "First answer."})
    say(page, "The second")
    assert render(page) =~ "⧗ queued"

    # The turn is over, and the host is not: it refuses.
    accept(host, a, 3, @done)
    [%{lease_id: b}] = ChatHosts.next_commands(host)
    accept(host, b, 1, @refused)
    assert render(page) =~ "⧗ queued"
    # A message sent while an answer is written stands above it, as in any chat.
    assert lines(page) == ["The first", "The second", "First answer."]

    again = now_due!(sid)
    [%{command: %{payload: %{content: "The second"}}}] = ChatHosts.next_commands(host)

    accept(host, again.id, 1, %{"kind" => "turn_started"})
    refute render(page) =~ "⧗ queued"
    assert :sys.get_state(page.pid).socket.assigns.status == :thinking
    accept(host, again.id, 2, %{"kind" => "text_delta", "delta" => "Second answer."})
    accept(host, again.id, 3, @done)

    said = ["The first", "The second", "First answer.", "Second answer."]
    assert lines(page) == said
    assert stored(sid) == said
  end

  # Sent from the page, and from the chat API: each door leaves who sent it, so one
  # who has access is given to the bot, and one who has lost it is not.
  for door <- [:page, :api] do
    @door door
    test "a sender (#{door}) whose access ended while it waited: told, and the text stays", ctx do
      %{host: host, sid: sid, page: page, raw: raw, viewer: viewer} = ctx
      say(page, "The first")
      [%{lease_id: a}] = ChatHosts.next_commands(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      send = fn words -> if @door == :page, do: say(page, words), else: post!(raw, sid, words) end
      send.("Given")
      assert given(host) == [a]
      if @door == :page, do: assert(render(page) =~ "⧗ queued")
      accept(host, a, 2, @done)

      assert [%{lease_id: b, command: %{payload: %{content: "Given"}}}] =
               ChatHosts.next_commands(host)

      accept(host, b, 1, %{"kind" => "turn_started"})
      send.("Not given")
      assert given(host) == [b]
      if @door == :page, do: assert(render(page) =~ "⧗ queued")

      access_ends!(ctx)
      accept(host, b, 2, @done)
      assert ChatHosts.next_commands(host) == []

      # A page is not told of a message the chat API sent; it is there on a reload.
      for page <- [page, viewer], do: not_given!(page, @door == :page)
      assert "Not given" in stored(sid)
      assert List.last(stored(sid)) =~ "“Not given”"
    end
  end

  # Nothing else ran when it was sent, so the page took it for the turn under way.
  test "a message the host refused, whose sender lost access: the page is ready again", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "Not given")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, @refused)
    assert :sys.get_state(page.pid).socket.assigns.status == :thinking
    now_due!(sid)
    access_ends!(ctx)
    assert ChatHosts.next_commands(host) == []
    not_given!(page, true)
  end

  # The computer gave the first turn up, was given the second, and went away.
  test "a message nobody began on: the page stops waiting for it, and says so", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    say(page, "The second")
    assert render(page) =~ "⧗ queued"
    gone!(a)
    beat(host, [])
    assert [b] = given(host)
    gone!(b)
    assert ChatHosts.end_expired_turns() == 1

    refute render(page) =~ "⧗ queued"
    assert :sys.get_state(page.pid).socket.assigns.status == :ready
    assert List.last(lines(page)) =~ "went away before it began on your message."
    assert List.last(stored(sid)) == List.last(lines(page))
    refute StudioChat.get_session(sid).status == "working"
  end

  describe "a turn dies while a message waits" do
    setup %{conn: conn, host: host, page: page, viewer: viewer, raw: raw, path: path} do
      say(page, "The first")
      [%{lease_id: a}] = ChatHosts.next_commands(host)
      accept(host, a, 1, %{"kind" => "turn_started"})

      open = fn ->
        {:ok, page, _} = conn |> init_test_session(%{"api_token" => raw}) |> live(path)
        page
      end

      dies = fn ->
        gone!(a)
        beat(host, [])
        ChatHosts.end_expired_turns()
      end

      answered = fn ->
        [b] = given(host)
        accept(host, b, 1, %{"kind" => "turn_started"})
        for page <- [page, viewer], do: assert(at_work?(page))
        accept(host, b, 2, %{"kind" => "text_delta", "delta" => "Whole."})
        accept(host, b, 3, @done)
      end

      %{a: a, open: open, dies: dies, answered: answered}
    end

    test "its words and the next answer are two, on both open pages as in the chat", ctx do
      %{host: host, sid: sid, page: page, viewer: viewer} = ctx
      accept(host, ctx.a, 2, %{"kind" => "text_delta", "delta" => "Half."})
      say(page, "The second")
      ctx.dies.()

      for page <- [page, viewer] do
        refute at_work?(page)
        assert ["The first", "The second", "Half.", error] = lines(page)
        assert error =~ "ended with an error"
      end

      assert render(page) =~ "⧗ queued"
      ctx.answered.()
      assert stored(sid) == ["The first", "The second", "Half.", "Whole."]

      for page <- [page, viewer] do
        refute at_work?(page)
        assert ["The first", "The second", "Half.", _error, "Whole."] = lines(page)
      end
    end

    test "with nothing written: no empty answer", ctx do
      %{sid: sid, page: page} = ctx
      say(page, "The second")
      ctx.dies.()
      refute at_work?(page)
      ctx.answered.()
      assert ["The first", "The second", _error, "Whole."] = lines(page)
      assert stored(sid) == ["The first", "The second", "Whole."]
    end

    test "a page opened in the middle does not join them either", ctx do
      %{host: host, sid: sid, page: page} = ctx
      accept(host, ctx.a, 2, %{"kind" => "text_delta", "delta" => "Hal"})
      say(page, "The second")
      again = ctx.open.()
      accept(host, ctx.a, 3, %{"kind" => "text_delta", "delta" => "f."})
      ctx.dies.()
      refute at_work?(again)
      ctx.answered.()
      # What was written before it opened comes with the next load, as before.
      assert ["The first", "The second", "f.", _error, "Whole."] = lines(again)
      said = ["The first", "The second", "Half.", "Whole."]
      assert stored(sid) == said
      assert lines(ctx.open.()) == said
    end
  end

  test "an error that is tried again ends no turn: one answer, and at work all the time", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Half"})
    error = %{"message" => "Reconnecting... 1/5", "willRetry" => true}
    accept(host, a, 3, %{"kind" => "error", "error" => error})
    assert at_work?(page)
    accept(host, a, 4, %{"kind" => "text_delta", "delta" => " and half."})
    accept(host, a, 5, @done)
    assert ["The first", retrying, "Half and half."] = lines(page)
    assert retrying =~ "is retrying"
    assert stored(sid) == ["The first", "Half and half."]
  end

  test "an answer the host refuses is an error, and the turn that goes on is not over", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Before."})
    ask = %{"kind" => "approval_requested", "approval_id" => "ask-1", "tool_name" => "Bash"}
    accept(host, a, 3, Map.put(ask, "input", %{"command" => "ls"}))
    render_click(element(page, "button[phx-click=approve][phx-value-rid=ask-1]"))
    [answer] = given(host) -- [a]
    failed = %{"kind" => "terminal", "terminal_state" => "error"}
    accept(host, answer, 1, Map.put(failed, "error", %{"message" => "no such question"}))
    assert at_work?(page)
    accept(host, a, 4, %{"kind" => "text_delta", "delta" => "After."})
    accept(host, a, 5, @done)
    refute at_work?(page)
    words = &(&1 in ["Before.", "After.", "Before.After."])
    assert Enum.filter(stored(sid), words) == ["Before.", "After."]
    assert Enum.filter(lines(page), words) == ["Before.", "After."]
  end

  # As a person sees it: the page's own word for it, and Stop.
  defp at_work?(page) do
    stop? = render(page) =~ "stop_turn"
    status = :sys.get_state(page.pid).socket.assigns.status
    assert stop? == status in [:thinking, :interrupting]
    stop?
  end

  # Its last sign of life is some minutes old.
  defp gone!(lease) do
    old = DateTime.add(DateTime.utc_now(), -300)
    set = [expires_at: old, handed_out_at: old]
    Repo.update_all(where(ExecutionLease, id: ^lease), set: set)
    events = where(Barkpark.ChatHosts.ExecutionEvent, lease_id: ^lease)
    Repo.update_all(events, set: [inserted_at: old])
  end

  # The seat alone.
  defp access_ends!(%{token: token}) do
    member = %{type: :api_token, id: token.id}
    {:ok, _} = Tenancy.Members.update_role(token.workspace_id, member, "member")
  end

  defp not_given!(page, shown?) do
    refute render(page) =~ "⧗ queued"
    if shown?, do: assert("Not given" in lines(page))
    assert List.last(lines(page)) =~ "no longer has access to this chat."
    assert :sys.get_state(page.pid).socket.assigns.status == :ready
  end

  # The bot waits for a person, who writes instead. The turn goes on, so the
  # message waits; on a host that is handed it at once, the refusal comes while
  # the card is open. Before, that hid the card and left the conversation dead.
  @question %{
    "questions" => [
      %{"question" => "Which?", "options" => [%{"label" => "Red"}, %{"label" => "Blue"}]}
    ]
  }
  for {card, tool, input, press} <- [
        {"a question", "AskUserQuestion", @question, "question-submit"},
        {"an Allow", "Bash", %{"command" => "ls"}, "approve"}
      ],
      refused? <- [false, true] do
    @card {tool, input, press}
    @refuses refused?
    test "#{card} is open and a message is sent, refused #{refused?}: the card stands", ctx do
      %{host: host, sid: sid, page: page} = ctx
      {tool, input, press} = @card
      if @refuses, do: {:ok, _} = ChatHosts.heartbeat(host, %{})
      say(page, "The first")
      [%{lease_id: a}] = ChatHosts.next_commands(host)
      accept(host, a, 1, %{"kind" => "turn_started"})
      ask = %{"kind" => "approval_requested", "approval_id" => "ask-1", "tool_name" => tool}
      accept(host, a, 2, Map.put(ask, "input", input))

      say(page, "The second")

      if @refuses do
        [b] = given(host) -- [a]
        accept(host, b, 1, @refused)
      else
        assert given(host) == [a]
      end

      assert card(sid) == "pending"

      assert %{status: "working", agent_state: "blocked", pending_approvals: 1} =
               StudioChat.get_session(sid)

      if tool == "AskUserQuestion",
        do:
          render_click(element(page, ~s(button[phx-click=question-toggle][phx-value-label=Red])))

      render_click(element(page, ~s(button[phx-click=#{press}][phx-value-rid=ask-1])))
      assert card(sid) == "allowed"

      assert [%{lease_id: answer, command: %{payload: %{asked_lease_id: ^a}}}] =
               for(
                 %{command: %{operation: :answer_approval}} = c <- ChatHosts.next_commands(host),
                 do: c
               )

      accept(host, answer, 1, %{"kind" => "control_completed", "operation" => "answer_approval"})
      accept(host, a, 3, %{"kind" => "text_delta", "delta" => "First answer."})
      accept(host, a, 4, @done)
      now_due!(sid)
      assert [%{command: %{payload: %{content: "The second"}}}] = ChatHosts.next_commands(host)
      assert "First answer." in stored(sid)
      refute Enum.any?(lines(page), &(&1 =~ "error"))
    end
  end

  # Nothing for 30 minutes: the chat closes, and the question with it, as before.
  test "a question that is closed says so, and the messages behind it are given in order, once",
       %{host: host, sid: sid, page: page} do
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    ask = %{"kind" => "approval_requested", "approval_id" => "ask-1"}
    ask = Map.merge(ask, %{"tool_name" => "AskUserQuestion", "input" => @question})
    accept(host, a, 2, ask)
    say(page, "The second")

    recorder = Recorder.whereis(sid)
    ref = Process.monitor(recorder)
    send(recorder, :idle_reap)
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    assert card(sid) == "canceled"
    line = "The bot stopped waiting for your answer after 30 quiet minutes. Write to it to go on."
    assert Enum.count(lines(page), &(&1 == line)) == 1

    assert [%{metadata: %{"notice" => "question_closed"}, source_markdown: ^line}] =
             for(%{role: "system"} = m <- StudioChat.list_messages(sid, :global), do: m)

    # The host is told to end the turn, and then gets the message.
    assert [%{lease_id: ^a}, %{lease_id: close}] =
             host |> ChatHosts.next_commands() |> Enum.sort_by(&(&1.command.operation == :close))

    accept(host, close, 1, %{"kind" => "control_completed", "operation" => "close"})
    ended = %{"message" => "claude exited before turn completion"}
    accept(host, a, 3, %{"kind" => "terminal", "terminal_state" => "error", "error" => ended})

    [%{lease_id: b, command: %{payload: %{content: "The second"}}}] =
      ChatHosts.next_commands(host)

    accept(host, b, 1, %{"kind" => "turn_started"})
    accept(host, b, 2, %{"kind" => "text_delta", "delta" => "Second "})
    accept(host, b, 3, %{"kind" => "text_delta", "delta" => "answer."})
    refute "Second answer." in stored(sid)
    accept(host, b, 4, @done)

    # The answer is in the chat and on the open page, and the chat is still closed.
    assert "Second answer." in stored(sid)
    assert "Second answer." in lines(page)
    refute Enum.any?(lines(page), &(&1 =~ "error"))
    assert Recorder.whereis(sid) == nil
    assert StudioChat.get_session(sid).status != "working"

    # The person writes: the chat opens, and nothing is written again.
    say(page, "The third")
    :sys.get_state(Recorder.whereis(sid))
    [%{lease_id: c, command: %{payload: %{content: "The third"}}}] = ChatHosts.next_commands(host)
    accept(host, c, 1, %{"kind" => "turn_started"})
    accept(host, c, 2, %{"kind" => "text_delta", "delta" => "Third answer."})
    accept(host, c, 3, @done)
    answers = ["Second answer.", "Third answer."]
    assert Enum.filter(stored(sid), &(&1 =~ "answer.")) == answers
    assert Enum.filter(lines(page), &(&1 =~ "answer.")) == answers
  end

  # A chat closes after 30 quiet minutes, also on a turn that never ended.
  test "the words of a turn that never ended are kept when the chat closes", ctx do
    %{host: host, sid: sid, page: page, viewer: viewer} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Half."})
    closes!(sid)
    assert stored(sid) == ["The first", "Half."]
    for page <- [page, viewer], do: assert(["The first", "Half.", _ended] = lines(page))
  end

  test "the words of a turn that died in a closed chat are kept when it closes again", ctx do
    %{host: host, sid: sid, page: page} = ctx
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    closes!(sid)
    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Half."})
    gone!(a)
    beat(host, [])
    ChatHosts.end_expired_turns()

    say(page, "The second")
    :sys.get_state(Recorder.whereis(sid))
    closes!(sid)
    sent = for %{command: %{operation: :send_turn}} = c <- ChatHosts.next_commands(host), do: c
    [b] = Enum.map(sent, & &1.lease_id) -- [a]
    accept(host, b, 1, %{"kind" => "turn_started"})
    accept(host, b, 2, %{"kind" => "text_delta", "delta" => "Whole."})
    accept(host, b, 3, @done)
    assert stored(sid) == ["The first", "The second", "Half.", "Whole."]
    assert Enum.filter(lines(page), &(&1 =~ ~r/Half|Whole/)) == ["Half.", "Whole."]
  end

  defp closes!(sid) do
    recorder = Recorder.whereis(sid)
    ref = Process.monitor(recorder)
    send(recorder, :idle_reap)
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    # The registry hears of it on its own, maybe after us.
    Enum.find(1..200, fn _ -> Recorder.whereis(sid) == nil or !Process.sleep(10) end)
    assert Recorder.whereis(sid) == nil
  end

  test "a question asked in a closed chat: the chat says so, and it comes up when the person writes",
       %{host: host, sid: sid, page: page} do
    say(page, "The first")
    [%{lease_id: a}] = ChatHosts.next_commands(host)
    recorder = Recorder.whereis(sid)
    ref = Process.monitor(recorder)
    GenServer.stop(recorder)
    assert_receive {:DOWN, ^ref, :process, _, _}

    accept(host, a, 1, %{"kind" => "turn_started"})
    accept(host, a, 2, %{"kind" => "text_delta", "delta" => "Before I go on:"})
    ask = %{"kind" => "approval_requested", "approval_id" => "ask-1"}
    ask = Map.merge(ask, %{"tool_name" => "AskUserQuestion", "input" => @question})
    accept(host, a, 3, ask)
    line = "The bot needs an answer from you to go on. Write to it, and its question comes up."
    assert line in stored(sid) and line in lines(page)
    assert card(sid) == nil

    {:ok, recorder} = Recorder.ensure(%{session_id: sid, mode: "plan", resume: true})
    :sys.get_state(recorder)
    assert card(sid) == "pending"
    accept(host, a, 4, %{"kind" => "text_delta", "delta" => " done."})
    accept(host, a, 5, @done)
    assert "Before I go on: done." in stored(sid)
  end

  test "after a restart the message is given as it was, without the bot's tools, and the chat says so",
       %{host: host, sid: sid, page: page} do
    say(page, "The first")
    [lease] = Repo.all(where(ExecutionLease, session_id: ^sid))
    sent = Map.new(Transport.commands(host.id))[lease.id].payload
    restart!(lease)

    assert [%{command: %{payload: given}}] = ChatHosts.next_commands(host)
    assert Map.delete(given, :task_env) == Map.delete(sent, :task_env)
    none = %Command{operation: :send_turn, provider: "claude", session_id: sid}
    assert given.task_env == Runtime.without_tools(none).payload.task_env
    refute Map.has_key?(lease.turn_command["payload"], "task_env")

    said = Enum.filter(stored(sid), &(&1 =~ "so it answers without its Barkpark tools."))
    assert [line] = said
    assert line in lines(page)
  end

  defp say(page, words) do
    render_submit(element(page, "form[phx-submit=send]"), %{"message" => words})
    render(page)
  end

  defp post!(raw, sid, words) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/chat/sessions/#{sid}/messages", Jason.encode!(%{content: words}))
    |> json_response(202)
  end

  defp given(host), do: host |> ChatHosts.next_commands() |> Enum.map(& &1.lease_id)

  defp card(sid) do
    Enum.find_value(StudioChat.list_messages(sid, :global), & &1.metadata["approval_status"])
  end

  # The one message that still waits, with its next try due.
  defp now_due!(sid) do
    waiting = where(ExecutionLease, [l], l.session_id == ^sid and l.status == "leased")
    lease = Repo.one!(where(waiting, [l], not is_nil(l.turn_command)))
    turn = Map.delete(lease.turn_command, "not_before")
    lease |> Ecto.Changeset.change(turn_command: turn) |> Repo.update!()
  end

  defp lines(page) do
    render(page)
    for m <- :sys.get_state(page.pid).socket.assigns.messages, do: m.text
  end

  defp stored(sid), do: for(m <- StudioChat.list_messages(sid, :global), do: m.source_markdown)

  defp restart!(lease) do
    ago = DateTime.add(DateTime.utc_now(), -60)
    Repo.update_all(where(ExecutionLease, id: ^lease.id), set: [inserted_at: ago])
    GenServer.stop(Transport.Server)
  end

  defp beat(host, leases), do: {:ok, _} = ChatHosts.heartbeat(host, %{held_leases: leases})

  defp accept(host, lease, cursor, event) do
    assert {:ok, :accepted} =
             ChatHosts.accept_event(host, %{
               lease_id: lease,
               epoch: 1,
               cursor: cursor,
               idempotency_key: "#{lease}:1:#{cursor}",
               event: event
             })
  end

  defp host!(ws) do
    claude = %{
      "installed" => true,
      "auth_ready" => true,
      "operations" => ~w(send_turn steer interrupt answer_approval close),
      "task_hands" => true
    }

    caps = %{"protocol_version" => 1, "providers" => %{"claude" => claude}}

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{
        name: "laptop-#{System.unique_integer([:positive])}",
        approved_roots: [System.tmp_dir!()],
        capabilities: caps
      })

    {:ok, enrolled} = ChatHosts.enroll(issued.enrollment_token, %{capabilities: caps})
    {:ok, host} = ChatHosts.authenticate(enrolled.credential)
    host
  end
end
