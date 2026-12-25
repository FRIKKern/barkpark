defmodule BarkparkWeb.ChatModelExplicitTest do
  @moduledoc """
  The chat API always runs a turn on a model somebody chose or set up, and says
  which model answered (task-d0fa3f8e9d43fce5).

  Without a choice nothing named a model: the provider's program used its own
  setting, or the model the resumed conversation last ran on. The Claude adapter
  here records what a spawn was asked for; the registered host is enrolled
  through `ChatHosts` and reads its commands the way the host program does.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog

  @moduletag :requires_plugins

  alias Barkpark.Auth
  alias Barkpark.ChatHosts
  alias Barkpark.ChatHosts.RegisteredHost
  alias Barkpark.Repo
  alias Barkpark.StudioChat
  alias Barkpark.StudioChat.Recorder
  alias Barkpark.StudioChat.Runtime.Capabilities
  alias Barkpark.StudioChat.Runtime.Event
  alias Barkpark.Tenancy

  @dataset "production"
  @go_host Path.expand("../../support/fixtures/chat_host_go_capabilities.json", __DIR__)

  defmodule ClaudeProbe do
    @behaviour Barkpark.StudioChat.Runtime.Adapter

    def start(opts), do: opened(opts)
    def resume(opts), do: opened(opts)
    def send_turn(_runtime, _content), do: :ok
    def steer(_runtime, _command), do: {:ok, "steer"}
    def interrupt(_runtime), do: {:ok, "interrupt"}
    def answer_approval(_runtime, _approval_id, _decision), do: :ok
    def close(_runtime), do: :ok
    def readiness(_opts), do: %{binary: true, authed?: true}
    def capabilities, do: Capabilities.claude()
    def enabled?, do: true
    def cwd, do: "/tmp"
    defdelegate normalize_model(value), to: Barkpark.StudioChat.Runtime.Claude

    defp opened(opts) do
      if pid = Application.get_env(:barkpark, :chat_model_test_pid),
        do: send(pid, {:opened, opts.session_opts})

      {:ok, :probe}
    end
  end

  defmodule CodexProbe do
    @behaviour Barkpark.StudioChat.Runtime.Adapter

    defdelegate start(opts), to: ClaudeProbe
    defdelegate resume(opts), to: ClaudeProbe
    defdelegate send_turn(runtime, content), to: ClaudeProbe
    defdelegate steer(runtime, command), to: ClaudeProbe
    defdelegate interrupt(runtime), to: ClaudeProbe
    defdelegate answer_approval(runtime, approval_id, decision), to: ClaudeProbe
    defdelegate close(runtime), to: ClaudeProbe
    defdelegate readiness(opts), to: ClaudeProbe
    def capabilities, do: Capabilities.codex()
    def cwd, do: "/tmp"
  end

  setup do
    keys = [
      :claude_chat,
      :public_demo_studio,
      :studio_chat_runtime_adapters,
      :studio_chat,
      :chat_model_test_pid
    ]

    prev = Map.new(keys, &{&1, Application.get_env(:barkpark, &1)})
    adapters = prev.studio_chat_runtime_adapters || %{}

    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    Application.put_env(:barkpark, :public_demo_studio, false)
    Application.put_env(:barkpark, :chat_model_test_pid, self())

    Application.put_env(
      :barkpark,
      :studio_chat_runtime_adapters,
      Map.merge(adapters, %{claude: ClaudeProbe, codex: CodexProbe})
    )

    on_exit(fn ->
      reap_recorders()

      for {key, value} <- prev do
        if is_nil(value),
          do: Application.delete_env(:barkpark, key),
          else: Application.put_env(:barkpark, key, value)
      end
    end)

    # Not the shipped default (RuntimeChatDefaultModelTest pins that): these tests
    # show that the setting decides, whatever it is.
    server_default("sonnet")

    admin = "chat-model-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "chat-model", @dataset, ["read", "write", "admin"])
    %{admin: admin}
  end

  defp reap_recorders do
    if pid = Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
      for {_, child, _, _} <- DynamicSupervisor.which_children(pid), is_pid(child) do
        DynamicSupervisor.terminate_child(pid, child)
      end
    end
  catch
    :exit, _ -> :ok
  end

  defp server_default(model) do
    config = Application.get_env(:barkpark, :studio_chat, [])
    Application.put_env(:barkpark, :studio_chat, Keyword.put(config, :default_model, model))
  end

  defp json_conn(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp create!(raw, body \\ %{}) do
    json_conn(raw) |> post("/v1/chat/sessions", Jason.encode!(body)) |> json_response(201)
  end

  defp send_turn(raw, sid, content \\ "hello") do
    post(json_conn(raw), "/v1/chat/sessions/#{sid}/messages", Jason.encode!(%{content: content}))
  end

  defp show(raw, sid), do: json_conn(raw) |> get("/v1/chat/sessions/#{sid}") |> json_response(200)

  defp notices(raw, sid) do
    for %{"role" => "system", "source_markdown" => line} <- show(raw, sid)["messages"], do: line
  end

  # One Claude turn as its program reports it: `answered` wrote the answer, a
  # smaller model helped, and the result lists both.
  defp claude_turn(sid, answered) do
    recorder = Recorder.whereis(sid)

    for frame <- [
          %{"type" => "system", "subtype" => "init", "model" => answered},
          %{
            "type" => "assistant",
            "message" => %{
              "model" => answered,
              "content" => [%{"type" => "text", "text" => "An answer."}]
            }
          },
          %{
            "type" => "result",
            "subtype" => "success",
            "modelUsage" => %{
              "claude-haiku-4-5" => %{"contextWindow" => 100_000},
              answered => %{"contextWindow" => 200_000}
            }
          }
        ],
        do: send(recorder, {:claude_chat_event, frame})

    :sys.get_state(recorder)
  end

  describe "without a choice" do
    test "a new conversation runs on the server's default, and keeps it", %{admin: admin} do
      server_default("opus")
      session = create!(admin)
      assert session["model_choice"] == "opus"

      assert send_turn(admin, session["id"]).status == 202
      assert_receive {:opened, %{model: "opus", resume: false}}
      assert show(admin, session["id"])["model_choice"] == "opus"
    end

    test "an older conversation resumes on the default, and says what changed", %{admin: admin} do
      sid = older_conversation!(admin, "claude-opus-4-8")

      assert send_turn(admin, sid).status == 202
      assert_receive {:opened, %{model: "sonnet", resume: true}}
      assert show(admin, sid)["model_choice"] == "sonnet"

      assert notices(admin, sid) == [
               "No model was chosen for this chat. It now uses Sonnet, this server's default."
             ]
    end

    test "an older conversation the default already answered changes nothing", %{admin: admin} do
      sid = older_conversation!(admin, "claude-sonnet-5-6")

      assert send_turn(admin, sid).status == 202
      assert_receive {:opened, %{model: "sonnet", resume: true}}
      assert notices(admin, sid) == []
    end

    test "with no default either, the send says to choose a model and nothing starts",
         %{admin: admin} do
      none = "This server has no default model."
      unknown = "The default model set up on this server is not a name it knows."

      for {setting, why} <- [{nil, none}, {"none", none}, {"sonet", unknown}] do
        server_default(setting)
        sid = create!(admin)["id"]

        capture_log(fn ->
          error = send_turn(admin, sid) |> json_response(422) |> Map.fetch!("error")
          assert error["code"] == "chat_unsupported"
          assert error["message"] =~ "Choose a model for this chat, then send again"
          assert error["message"] =~ "haiku, sonnet, opus or fable"
          assert error["message"] =~ why
          assert error["message"] =~ "BARKPARK_CHAT_DEFAULT_MODEL"
          refute error["message"] =~ "sonet"
        end)

        refute_received {:opened, _}
        assert Recorder.whereis(sid) == nil
        assert show(admin, sid)["messages"] == []

        # Choosing one is enough.
        body = Jason.encode!(%{model_choice: "haiku"})
        assert json_conn(admin) |> patch("/v1/chat/sessions/#{sid}", body) |> json_response(200)
        assert send_turn(admin, sid).status == 202
        assert_receive {:opened, %{model: "haiku"}}
      end
    end
  end

  describe "a full model name" do
    test "set up on the server, it is what a chat runs on", %{admin: admin} do
      server_default("claude-opus-4-8")
      session = create!(admin)
      assert session["model_choice"] == "claude-opus-4-8"

      assert send_turn(admin, session["id"]).status == 202
      assert_receive {:opened, %{model: "claude-opus-4-8"}}

      claude_turn(session["id"], "claude-opus-4-8")
      assert notices(admin, session["id"]) == []
    end

    test "a new chat takes it, and runs on it", %{admin: admin} do
      session = create!(admin, %{model: "claude-opus-4-8"})
      assert session["model_choice"] == "claude-opus-4-8"

      assert send_turn(admin, session["id"]).status == 202
      assert_receive {:opened, %{model: "claude-opus-4-8"}}
    end

    test "a new chat with an unknown name is refused in plain words", %{admin: admin} do
      for name <- ["opsu", "claude-x; rm"] do
        answer = json_conn(admin) |> post("/v1/chat/sessions", Jason.encode!(%{model: name}))

        assert Jason.encode!(json_response(answer, 400)) =~
                 "unknown model. Use haiku, sonnet, opus or fable, or a full"
      end
    end

    test "chosen for a chat, it is kept; an unknown name is refused in plain words",
         %{admin: admin} do
      sid = create!(admin)["id"]

      for {name, status} <- [{"claude-sonnet-5-5", 200}, {"opsu", 400}, {"claude-x; rm", 400}] do
        body = Jason.encode!(%{model_choice: name})
        answer = json_conn(admin) |> patch("/v1/chat/sessions/#{sid}", body)
        json = json_response(answer, status)

        if status == 400 do
          assert Jason.encode!(json) =~
                   "unknown model. Use haiku, sonnet, opus or fable, or a full"
        end
      end

      assert show(admin, sid)["model_choice"] == "claude-sonnet-5-5"
      assert send_turn(admin, sid).status == 202
      assert_receive {:opened, %{model: "claude-sonnet-5-5"}}
    end
  end

  describe "a chat on this server" do
    test "shows the model that answered, not a helper's", %{admin: admin} do
      sid = create!(admin, %{model: "opus"})["id"]
      assert send_turn(admin, sid).status == 202
      claude_turn(sid, "claude-opus-4-8")

      session = show(admin, sid)
      assert {session["model_choice"], session["model"]} == {"opus", "claude-opus-4-8"}
      assert session["context_window"] == 200_000
      assert notices(admin, sid) == []
    end

    test "says once that another model answers, and keeps both names", %{admin: admin} do
      sid = create!(admin, %{model: "sonnet"})["id"]
      assert send_turn(admin, sid).status == 202
      claude_turn(sid, "claude-opus-4-8")
      claude_turn(sid, "claude-opus-4-8")

      session = show(admin, sid)
      assert {session["model_choice"], session["model"]} == {"sonnet", "claude-opus-4-8"}

      told = "This chat is set to Sonnet, but the answer comes from claude-opus-4-8."
      assert notices(admin, sid) == [told]

      claude_turn(sid, "claude-sonnet-5-6")
      assert show(admin, sid)["model"] == "claude-sonnet-5-6"
      claude_turn(sid, "claude-opus-4-8")
      assert notices(admin, sid) == [told, told]
    end

    test "Codex has no choice of model: it starts, and its own model is shown", %{admin: admin} do
      server_default(nil)
      sid = create!(admin, %{provider: "codex"})["id"]
      assert send_turn(admin, sid).status == 202
      assert_receive {:opened, %{model: nil}}

      ack = %Event{provider: "codex", kind: :runtime_acknowledged, observed_model: "gpt-5.6"}
      recorder = Recorder.whereis(sid)
      send(recorder, {:studio_chat_runtime_event, %{ack | session_id: sid}})
      :sys.get_state(recorder)

      session = show(admin, sid)
      assert {session["model_choice"], session["model"]} == {nil, "gpt-5.6"}
      assert notices(admin, sid) == []
    end
  end

  describe "a chat on a registered host" do
    setup :registered_host

    test "the turn names the default; the model the host reports is shown", ctx do
      %{raw: raw, sid: sid} = ctx
      assert send_turn(raw, sid).status == 202

      turn = last_turn(ctx)
      assert turn.command.payload.model == "sonnet"

      host_event(ctx, turn, 1, %{"kind" => "session_started", "model" => "claude-sonnet-5-6"})
      session = show(raw, sid)
      assert {session["model_choice"], session["model"]} == {"sonnet", "claude-sonnet-5-6"}
      assert notices(raw, sid) == []
    end

    test "a model changed between two turns is the one the next turn names", ctx do
      %{raw: raw, sid: sid} = ctx
      assert send_turn(raw, sid).status == 202
      assert last_turn(ctx).command.payload.model == "sonnet"

      body = Jason.encode!(%{model_choice: "haiku"})
      assert json_conn(raw) |> patch("/v1/chat/sessions/#{sid}", body) |> json_response(200)
      assert send_turn(raw, sid, "again").status == 202

      assert Enum.map(turns(ctx), & &1.command.payload.model) |> Enum.sort() ==
               ["haiku", "sonnet"]
    end

    test "says that another model answers", ctx do
      %{raw: raw, sid: sid} = ctx
      assert send_turn(raw, sid).status == 202
      turn = last_turn(ctx)
      host_event(ctx, turn, 1, %{"kind" => "session_started", "model" => "claude-opus-4-8"})
      host_event(ctx, turn, 2, %{"kind" => "turn_started"})
      host_event(ctx, turn, 3, %{"kind" => "text_delta", "delta" => "Hi."})

      host_event(ctx, turn, 4, %{
        "kind" => "turn_completed",
        "terminal_state" => "completed",
        "model" => "claude-opus-4-8"
      })

      session = show(raw, sid)
      assert {session["model_choice"], session["model"]} == {"sonnet", "claude-opus-4-8"}

      assert notices(raw, sid) == [
               "This chat is set to Sonnet, but the answer comes from claude-opus-4-8."
             ]
    end

    test "a host that names no model works as before, and none is made up", ctx do
      %{raw: raw, sid: sid} = ctx
      assert send_turn(raw, sid).status == 202
      turn = last_turn(ctx)
      host_event(ctx, turn, 1, %{"kind" => "session_started", "model" => 5})
      host_event(ctx, turn, 2, %{"kind" => "turn_started"})
      host_event(ctx, turn, 3, %{"kind" => "text_delta", "delta" => "Hi."})
      host_event(ctx, turn, 4, %{"kind" => "turn_completed", "terminal_state" => "completed"})

      session = show(raw, sid)
      assert session["model"] == nil
      assert session["model_choice"] == "sonnet"
      assert Enum.map(session["messages"], & &1["role"]) == ["user", "assistant"]
    end
  end

  defp older_conversation!(admin, answered) do
    sid = create!(admin)["id"]
    {:ok, _} = StudioChat.append_message(sid, %{role: "user", source_markdown: "before"})

    StudioChat.get_session(sid)
    |> Ecto.Changeset.change(model: answered, model_choice: nil)
    |> Repo.update!()

    sid
  end

  defp registered_host(_context) do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "cmh-#{suffix}", name: "CMH #{suffix}"})
    raw = "chat-model-member-#{suffix}"
    {:ok, _} = Auth.create_token(raw, "member", @dataset, ["read", "write", "admin"], ws.id)

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{
        name: "host-#{suffix}",
        approved_roots: [System.tmp_dir!()]
      })

    attrs = %{
      "protocol_version" => 1,
      "capabilities" => @go_host |> File.read!() |> Jason.decode!()
    }

    {:ok, %{credential: credential}} = ChatHosts.enroll(issued.enrollment_token, attrs)
    {:ok, host} = ChatHosts.authenticate(credential)
    {:ok, _} = ChatHosts.heartbeat(host, attrs)

    session =
      create!(raw, %{
        provider: "claude",
        execution_target: "registered_host",
        execution_host_id: issued.host.id
      })

    %{raw: raw, sid: session["id"], host: Repo.get!(RegisteredHost, issued.host.id)}
  end

  defp turns(%{host: host, sid: sid}) do
    host
    |> ChatHosts.next_commands()
    |> Enum.filter(&(&1.command.operation == :send_turn and &1.command.session_id == sid))
  end

  defp last_turn(ctx), do: ctx |> turns() |> List.last()

  defp host_event(%{host: host}, turn, cursor, event) do
    assert {:ok, :accepted} =
             ChatHosts.accept_event(host, %{
               lease_id: turn.lease_id,
               epoch: turn.epoch,
               cursor: cursor,
               idempotency_key: "#{turn.lease_id}-#{cursor}",
               event: event
             })
  end
end
