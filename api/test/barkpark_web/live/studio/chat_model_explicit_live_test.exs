defmodule BarkparkWeb.Studio.ChatModelExplicitLiveTest do
  @moduledoc """
  What a person sees in Studio about the model of a chat
  (task-d0fa3f8e9d43fce5): the server's default by name before the first
  message, a plain sentence when there is no model to run on, the model that
  answered, and one line when that is another model than the chosen one.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @moduletag :requires_plugins

  alias Barkpark.Auth
  alias Barkpark.ChatHosts
  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Runtime.Claude
  alias Barkpark.StudioChat.Runtime.Event
  alias Barkpark.Tenancy

  @admin_token "chat-model-explicit-admin"

  defmodule Probe do
    @behaviour Barkpark.StudioChat.Runtime.Adapter

    def start(opts), do: opened(opts)
    def resume(opts), do: opened(opts)
    def send_turn(_runtime, _content), do: :ok
    def steer(_runtime, _command), do: {:ok, "steer"}
    def interrupt(_runtime), do: {:ok, "interrupt"}
    def answer_approval(_runtime, _approval_id, _decision), do: :ok
    def close(_runtime), do: :ok
    def readiness(_opts), do: %{binary: true, authed?: true}

    defdelegate capabilities(), to: Claude
    defdelegate enabled?(), to: Claude
    defdelegate cwd(), to: Claude
    defdelegate normalize_mode(value), to: Claude
    defdelegate normalize_model(value), to: Claude
    defdelegate normalize_effort(value), to: Claude
    defdelegate auth_failure?(event), to: Claude
    defdelegate result_success?(event), to: Claude

    defp opened(opts) do
      if pid = Application.get_env(:barkpark, :chat_model_test_pid),
        do: send(pid, {:opened, opts.session_opts})

      {:ok, :probe}
    end
  end

  defmodule NullTitle do
    def post(_url, _body, _headers), do: {:error, :disabled_in_tests}
    def run(_binary, _args), do: {:error, :disabled_in_tests}
  end

  setup %{conn: conn} do
    Barkpark.ChatSessionResidue.purge!()

    {:ok, _} =
      Auth.create_token(
        @admin_token,
        "chat model admin",
        "production",
        ["read", "write", "admin"],
        Barkpark.TenancyFixtures.default_workspace_id!()
      )

    keys = [
      :claude_chat,
      :public_demo_studio,
      :studio_chat_runtime_adapters,
      :studio_chat,
      :chat_model_test_pid,
      :studio_chat_title_http_adapter,
      :studio_chat_title_cli
    ]

    prev = Map.new(keys, &{&1, Application.get_env(:barkpark, &1)})
    adapters = prev.studio_chat_runtime_adapters || %{}

    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    Application.put_env(:barkpark, :public_demo_studio, false)
    Application.put_env(:barkpark, :chat_model_test_pid, self())
    Application.put_env(:barkpark, :studio_chat_title_http_adapter, NullTitle)
    Application.put_env(:barkpark, :studio_chat_title_cli, NullTitle)

    Application.put_env(
      :barkpark,
      :studio_chat_runtime_adapters,
      Map.put(adapters, :claude, Probe)
    )

    on_exit(fn ->
      if pid = Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
        for {_, child, _, _} <- DynamicSupervisor.which_children(pid), is_pid(child) do
          DynamicSupervisor.terminate_child(pid, child)
        end
      end

      for {key, value} <- prev do
        if is_nil(value),
          do: Application.delete_env(:barkpark, key),
          else: Application.put_env(:barkpark, key, value)
      end
    end)

    # Not the shipped default (RuntimeChatDefaultModelTest pins that): these tests
    # show that the setting decides, whatever it is.
    server_default("sonnet")

    {:ok, conn: init_test_session(conn, %{"api_token" => @admin_token})}
  end

  defp server_default(model) do
    config = Application.get_env(:barkpark, :studio_chat, [])
    Application.put_env(:barkpark, :studio_chat, Keyword.put(config, :default_model, model))
  end

  defp lv_assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp submit(view, text) do
    render_submit(element(view, "form[phx-submit=send]"), %{"message" => text})
    render(view)
  end

  defp picked(view),
    do: view |> element(~s(select[name="model"] option[selected])) |> render() |> text()

  defp text(html), do: html |> String.replace(~r/<[^>]*>/, "") |> String.trim()

  defp frames(sid, frames) do
    recorder = Recorder.whereis(sid)
    for frame <- frames, do: send(recorder, {:claude_chat_event, frame})
    :sys.get_state(recorder)
  end

  defp answer(model) do
    [
      %{"type" => "system", "subtype" => "init", "model" => "claude-sonnet-5-6"},
      %{
        "type" => "assistant",
        "message" => %{"model" => model, "content" => [%{"type" => "text", "text" => "Hi."}]}
      },
      %{"type" => "result", "subtype" => "success", "modelUsage" => %{model => %{}}}
    ]
  end

  test "a new chat names the default before the first message, and keeps it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    assert picked(view) == "Default: Sonnet"

    submit(view, "hello")
    assert_receive {:opened, %{model: "sonnet", resume: false}}
    assert picked(view) == "Sonnet"
    assert StudioChat.get_session(lv_assigns(view).store_session_id).model_choice == "sonnet"
  end

  test "a model picked before the first message is stored on the chat", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "opus"})

    submit(view, "hello")
    assert_receive {:opened, %{model: "opus"}}
    assert StudioChat.get_session(lv_assigns(view).store_session_id).model_choice == "opus"
  end

  test "with no model to run on, the person is told where to choose one", %{conn: conn} do
    server_default(nil)
    before = length(StudioChat.list_sessions())
    {:ok, view, _html} = live(conn, "/studio/chat")
    assert picked(view) == "Choose a model"

    html = submit(view, "my words")

    assert html =~ "Choose a model in the menu below the message box, then send again."
    assert html =~ "Your words were kept. This server has no default model."
    refute_received {:opened, _}
    assert length(StudioChat.list_sessions()) == before
    assert %{composer_draft: "my words", status: :new} = lv_assigns(view)

    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "haiku"})
    submit(view, "my words")
    assert_receive {:opened, %{model: "haiku"}}
  end

  test "a default this server does not know is said, without its value", %{conn: conn} do
    server_default("sonet")
    {:ok, view, _html} = live(conn, "/studio/chat")
    assert picked(view) == "Choose a model"

    html = submit(view, "my words")
    assert html =~ "The default model set up on this server is not a name it knows."
    refute html =~ "sonet"
    refute_received {:opened, _}
  end

  test "an older chat with no choice resumes on the default, and says so", %{conn: conn} do
    sid = Ecto.UUID.generate()
    {:ok, session} = StudioChat.create_session(%{id: sid, mode: "plan"})
    session |> Ecto.Changeset.change(model: "claude-opus-4-8") |> Repo.update!()
    {:ok, _} = StudioChat.append_message(sid, %{role: "user", source_markdown: "before"})

    {:ok, view, _html} = live(conn, "/studio/chat/#{sid}")
    html = submit(view, "go on")

    assert_receive {:opened, %{model: "sonnet", resume: true}}
    line = "No model was chosen for this chat. It now uses Sonnet"
    assert length(String.split(html, line)) == 2
    refute html =~ "claude-opus-4-8 answered"
    assert picked(view) == "Sonnet"
  end

  test "the model that answered is shown, and told when it is another one", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")
    sid = lv_assigns(view).store_session_id

    frames(sid, answer("claude-sonnet-5-6"))
    html = render(view)
    assert has_element?(view, "form[phx-change=set-model] span", "claude-sonnet-5-6")
    refute html =~ "but the answer comes from"

    frames(sid, answer("claude-opus-4-8"))
    html = render(view)
    line = "This chat is set to Sonnet, but the answer comes from claude-opus-4-8."
    assert html =~ line
    assert has_element?(view, "form[phx-change=set-model] span", "claude-opus-4-8")

    # The same after a reload: the line and the name are stored.
    {:ok, reloaded, html} = live(conn, "/studio/chat/#{sid}")
    assert html =~ line
    assert has_element?(reloaded, "form[phx-change=set-model] span", "claude-opus-4-8")
    assert picked(reloaded) == "Sonnet"
  end

  test "the model a registered host reports is shown the same way", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")
    sid = lv_assigns(view).store_session_id
    recorder = Recorder.whereis(sid)

    # What `ChatHosts.accept_event/2` hands the Recorder for a host's event.
    event = %Event{
      provider: "claude",
      session_id: sid,
      kind: :session_started,
      observed_model: "claude-fable-5-2"
    }

    GenServer.call(recorder, {:project_runtime_event, event, Ecto.UUID.generate()})

    assert render(view) =~
             "This chat is set to Sonnet, but the answer comes from claude-fable-5-2."

    assert has_element?(view, "form[phx-change=set-model] span", "claude-fable-5-2")
  end

  # A conversation on a registered host, open in a tab of its workspace.
  defp host_chat(conn) do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "cml-#{n}", name: "CML #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "P"})
    raw = "chat-model-host-#{n}"
    {:ok, _} = Auth.create_token(raw, "host", "production", ["read", "write", "admin"], ws.id)

    claude = %{
      "installed" => true,
      "auth_ready" => true,
      "operations" => ~w(send_turn steer interrupt answer_approval close),
      "task_hands" => true
    }

    caps = %{"protocol_version" => 1, "providers" => %{"claude" => claude}}
    wish = %{name: "host-#{n}", approved_roots: [System.tmp_dir!()], capabilities: caps}
    {:ok, issued} = ChatHosts.issue_enrollment(ws.id, wish)
    {:ok, enrolled} = ChatHosts.enroll(issued.enrollment_token, %{capabilities: caps})
    {:ok, host} = ChatHosts.authenticate(enrolled.credential)
    beat = %{"protocol_version" => 1, "capabilities" => caps, "held_leases" => []}
    {:ok, _} = ChatHosts.heartbeat(host, beat)

    sid = Ecto.UUID.generate()
    row = %{id: sid, mode: "plan", execution_target: "registered_host"}
    row = Map.put(row, :execution_host_id, host.id)
    {:ok, _} = StudioChat.create_session(row, {:workspace, ws.id})

    path = "/w/#{ws.slug}/p/#{proj.slug}/studio/chat/#{sid}"
    {:ok, view, _html} = conn |> init_test_session(%{"api_token" => raw}) |> live(path)

    %{view: view, host: host}
  end

  # What the host is handed when it asks: one message at a time.
  defp handed(host) do
    for %{lease_id: id, command: %{operation: :send_turn, payload: turn}} <-
          ChatHosts.next_commands(host),
        do: {id, turn.content, turn.model}
  end

  defp host_says(host, lease, cursor, event) do
    event = %{lease_id: lease, epoch: 1, cursor: cursor, event: event}
    event = Map.put(event, :idempotency_key, "#{lease}:1:#{cursor}")
    assert {:ok, :accepted} = ChatHosts.accept_event(host, event)
  end

  defp pick(view, model),
    do: render_change(element(view, "form[phx-change=set-model]"), %{"model" => model})

  @turn_over %{"kind" => "turn_completed", "terminal_state" => "completed"}

  test "a model picked in the tab is the one a registered host's next turn names", %{conn: conn} do
    %{view: view, host: host} = host_chat(conn)
    submit(view, "first")
    pick(view, "haiku")
    submit(view, "second")

    # The second waits until the first is answered (`ChatHosts.WaitingMessage`).
    assert [{first, "first", "sonnet"}] = handed(host)
    host_says(host, first, 1, %{"kind" => "turn_started"})
    assert [{^first, "first", "sonnet"}] = handed(host)
    host_says(host, first, 2, @turn_over)
    assert [{_second, "second", "haiku"}] = handed(host)
  end

  test "a message that waited runs on the model it was sent with, and no line says otherwise",
       %{conn: conn} do
    %{view: view, host: host} = host_chat(conn)
    submit(view, "first")
    assert [{first, "first", "sonnet"}] = handed(host)
    host_says(host, first, 1, %{"kind" => "turn_started"})
    submit(view, "second")
    pick(view, "haiku")
    host_says(host, first, 2, @turn_over)

    assert [{second, "second", "sonnet"}] = handed(host)
    started = %{"kind" => "session_started", "model" => "claude-sonnet-5-6"}
    host_says(host, second, 1, started)
    html = render(view)
    assert has_element?(view, "form[phx-change=set-model] span", "claude-sonnet-5-6")
    refute html =~ "but the answer comes from"

    # Another model than the one it was sent with is still told of, on the next turn.
    host_says(host, second, 2, @turn_over)
    submit(view, "third")
    assert [{third, "third", "haiku"}] = handed(host)
    host_says(host, third, 1, started)

    assert render(view) =~
             "This chat is set to Haiku, but the answer comes from claude-sonnet-5-6."
  end

  test "a full model name set up on the server is shown whole, and kept", %{conn: conn} do
    server_default("claude-opus-4-8")
    {:ok, view, _html} = live(conn, "/studio/chat")
    assert picked(view) == "Default: claude-opus-4-8"

    submit(view, "hello")
    assert_receive {:opened, %{model: "claude-opus-4-8"}}
    assert picked(view) == "claude-opus-4-8"
    sid = lv_assigns(view).store_session_id
    assert StudioChat.get_session(sid).model_choice == "claude-opus-4-8"

    # Once in the menu, also beside another choice, so it can be chosen again.
    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "haiku"})
    assert picked(view) == "Haiku"
    assert has_element?(view, ~s(select[name="model"] option[value="claude-opus-4-8"]))
    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "claude-opus-4-8"})
    assert picked(view) == "claude-opus-4-8"
  end

  test "/model takes a full name, and says which names it takes", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "/model claude-opus-4-8")
    assert lv_assigns(view).model_choice == "claude-opus-4-8"

    assert submit(view, "/model opsu") =~ "or a full name such as claude-opus-4-8"
    assert lv_assigns(view).model_choice == "claude-opus-4-8"
  end

  # The frames Claude Code sends when it cannot use the model it was given.
  defp model_not_found do
    "../../../fixtures/claude_chat/model_not_found_stream.ndjson"
    |> Path.expand(__DIR__)
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
    |> Enum.reject(&(&1["type"] == "fixture_provenance"))
  end

  # The default here is a short name, so the chat starts whether or not full names
  # are taken: what is tested is how the failed call is read.
  test "a model Claude Code cannot use is said, and the message box stays", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")
    sid = lv_assigns(view).store_session_id

    frames(sid, model_not_found())
    html = render(view)

    refute lv_assigns(view).readiness == :not_logged_in
    refute html =~ ~s(data-readiness="not_logged_in")
    assert has_element?(view, "form[phx-submit=send]")
    assert html =~ "Claude Code could not use Sonnet, the model this chat is set to."
    assert html =~ "Choose another model in the menu below the message box, then send again."
    assert html =~ "BARKPARK_CHAT_DEFAULT_MODEL"
    refute html =~ "ended with an error"

    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "haiku"})
    assert picked(view) == "Haiku"
  end

  test "a full name Claude Code cannot use is named whole", %{conn: conn} do
    server_default("claude-opus-9-9")
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")
    assert_receive {:opened, %{model: "claude-opus-9-9"}}

    frames(lv_assigns(view).store_session_id, model_not_found())
    assert render(view) =~ "Claude Code could not use claude-opus-9-9, the model this chat is"
  end

  test "another failed call is said without a login card, and without \"success\"", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")

    frames(lv_assigns(view).store_session_id, [
      %{
        "type" => "result",
        "subtype" => "success",
        "is_error" => true,
        "api_error_status" => 529,
        "terminal_reason" => "api_error",
        "result" => "API Error: 529 Overloaded."
      }
    ])

    html = render(view)
    assert html =~ "The turn ended with an error."
    refute html =~ "(success)"
    refute lv_assigns(view).readiness == :not_logged_in
    assert has_element?(view, "form[phx-submit=send]")
  end

  test "a registered host's Claude says the same, and is not called codex", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/studio/chat")
    submit(view, "hello")
    recorder = Recorder.whereis(lv_assigns(view).store_session_id)
    result = Enum.find(model_not_found(), &(&1["type"] == "result"))

    for error <- [result, %{"message" => "claude: exit status 1"}] do
      event = %Event{
        provider: "claude",
        session_id: lv_assigns(view).store_session_id,
        kind: :error,
        error: error
      }

      GenServer.call(recorder, {:project_runtime_event, event, Ecto.UUID.generate()})
    end

    html = render(view)
    assert html =~ "Claude Code could not use Sonnet, the model this chat is set to."
    assert html =~ "The turn ended with an error — claude: exit status 1."
    refute html =~ "codex turn"
  end

  test "a new chat never takes over another conversation's model", %{conn: conn} do
    other = Ecto.UUID.generate()
    {:ok, _} = StudioChat.create_session(%{id: other, mode: "plan"})
    {:ok, _} = StudioChat.set_model_choice(other, "fable")

    {:ok, view, _html} = live(conn, "/studio/chat")
    assert picked(view) == "Default: Sonnet"

    # The model picked in this tab does follow to its next new chat.
    render_change(element(view, "form[phx-change=set-model]"), %{"model" => "haiku"})
    render_patch(view, "/studio/chat/#{other}")
    assert picked(view) == "Fable"
    render_patch(view, "/studio/chat")
    assert picked(view) == "Haiku"
  end
end
